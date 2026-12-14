import Combine
import Foundation

enum StandaloneFileOpenFailure: Error, Equatable {
    case unavailable
    case directory
    case tooLarge
    case notText
    case readFailed

    var title: String {
        switch self {
        case .unavailable: "File is not available"
        case .directory: "Folders cannot be opened as text"
        case .tooLarge: "File is too large to open"
        case .notText: "This file cannot be displayed as text"
        case .readFailed: "Could not read this file"
        }
    }

    var detail: String {
        switch self {
        case .unavailable:
            "The file no longer exists or MacIDEA does not have access to it."
        case .directory:
            "Open a text file instead of a folder."
        case .tooLarge:
            "Standalone text files are limited to 32 MB."
        case .notText:
            "Only UTF-8 text files are supported in the standalone editor."
        case .readFailed:
            "The file could not be read. Check its permissions and try again."
        }
    }
}

enum StandaloneFileLoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(StandaloneFileOpenFailure)
}

/// Owns editor document lifecycle and persistence-facing state. Language services,
/// local history, and UI notifications are supplied as callbacks by AppModel.
@MainActor
final class DocumentFeatureModel: ObservableObject {
    @Published private(set) var openDocuments: [EditorDocument] = [] {
        didSet {
            indexOpenDocuments()
            onActiveDocumentChanged?(activeDocument)
            updateDocumentObservation()
        }
    }
    private var documentsByID: [UUID: EditorDocument] = [:]
    func document(withID id: UUID) -> EditorDocument? { documentsByID[id] }
    private var dirtyDocumentIDs = Set<UUID>()
    private var eligibilityObservations: [UUID: AnyCancellable] = [:]
    var hasWritableDirtyDocument: Bool { !dirtyDocumentIDs.isEmpty }

    private func indexOpenDocuments() {
        documentsByID = Dictionary(uniqueKeysWithValues: openDocuments.map { ($0.id, $0) })
        eligibilityObservations = eligibilityObservations.filter { documentsByID[$0.key] != nil }
        dirtyDocumentIDs = dirtyDocumentIDs.filter { documentsByID[$0] != nil }
        for document in openDocuments where eligibilityObservations[document.id] == nil {
            updateSaveEligibility(document)
            eligibilityObservations[document.id] = document.saveEligibilityChanged.sink { [weak self, weak document] in
                guard let self, let document else { return }
                self.updateSaveEligibility(document)
                self.objectWillChange.send()
            }
        }
    }

    private func updateSaveEligibility(_ document: EditorDocument) {
        if document.isDirty && !document.isReadOnly { dirtyDocumentIDs.insert(document.id) }
        else { dirtyDocumentIDs.remove(document.id) }
    }

    var onActiveDocumentChanged: ((EditorDocument?) -> Void)?
    @Published var activeDocumentID: UUID? {
        didSet { if oldValue != activeDocumentID { onActiveDocumentChanged?(activeDocument) } }
    }
    @Published private(set) var standaloneFileLoadState: StandaloneFileLoadState = .idle
    @Published private(set) var pendingCloseDocument: EditorDocument? {
        didSet { pendingCloseConfirmationID = pendingCloseDocument.map { _ in UUID() } }
    }
    private(set) var pendingCloseConfirmationID: UUID?
    private var closeRequestID = UUID()
    private var pendingCloseTask: Task<Void, Never>?
    var hasPendingDocumentClose: Bool { pendingCloseDocument != nil || pendingCloseTask != nil }
    @Published private(set) var isPendingProjectClose = false
    @Published private(set) var projectTreeRevealRequest: ProjectTreeRevealRequest?

    enum SaveProgress: LocalizedError {
        case newerRevisionPending
        var errorDescription: String? { "Newer edits are still unsaved. Save again before continuing." }
    }
    private var persistenceGeneration = UUID()
    private var saveTasks: [UUID: Task<Bool, Error>] = [:]
    private var externalChangeTasks: [UUID: Task<Void, Never>] = [:]
    private var externalChangeIDs: [UUID: UUID] = [:]
    private var manualSaveTasks: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private var documentObservation: (any DocumentFileObservation)?
    private var observedDocumentPaths: [String] = []
    private var watcherGeneration: UInt64 = 0

    func refreshObservationAfterActivation() { documentObservation?.refreshAfterActivation() }

    private func updateDocumentObservation() {
        let urls = observedDocuments.filter { $0.url.isFileURL }.map(\.url).sorted { $0.path < $1.path }
        let paths = urls.map(\.path)
        guard paths != observedDocumentPaths else { return }
        observedDocumentPaths = paths
        guard !urls.isEmpty else {
            watcherGeneration &+= 1
            documentObservation?.cancel()
            documentObservation = nil
            return
        }
        if let existing = documentObservation, existing.update(urls: urls) {
            return
        }
        watcherGeneration &+= 1
        let eventGeneration = watcherGeneration
        documentObservation?.cancel()
        documentObservation = fileOperations.observeDocuments(at: urls) { [weak self] changes in
            Task { @MainActor [weak self] in
                guard let self, self.watcherGeneration == eventGeneration else { return }
                self.processExternalChanges(changes)
            }
        }
    }

    deinit {
        documentObservation?.cancel()
        for task in saveTasks.values { task.cancel() }
        for task in externalChangeTasks.values { task.cancel() }
        for entry in manualSaveTasks.values { entry.task.cancel() }
        pendingCloseTask?.cancel()
        for entry in autoSaveTasks.values { entry.task.cancel() }
    }

    /// Clean previews stay outside the tab collection until opened or edited.
    func previewDocument(at url: URL) async -> EditorDocument? {
        let generation = previewGeneration
        await openFileAsync(url, isReadOnly: false, displayPath: nil, activateWhenReady: false, asPreview: true)
        guard !Task.isCancelled, generation == previewGeneration else { return nil }
        return openDocuments.first { $0.url.standardizedFileURL == url.standardizedFileURL }
            ?? previewDocuments[url.standardizedFileURL.path]
    }

    func promotePreviewDocument(_ document: EditorDocument) {
        let path = document.url.standardizedFileURL.path
        guard previewDocuments[path] === document else { return }
        openDocuments.append(document)
        previewDocuments[path] = nil
        processExternalChanges([document.url])
        onDocumentCollectionChanged?()
        onDocumentOpened?(document)
    }

    func discardPreviewDocuments() {
        // A closed dialog must not retain clean buffers or accept its late reads.
        previewGeneration &+= 1
        for document in previewDocuments.values {
            externalChangeTasks.removeValue(forKey: document.id)?.cancel()
            externalChangeIDs.removeValue(forKey: document.id)
        }
        previewDocuments.removeAll()
        let paths = pendingFileOpenRequests.filter { $0.value.isPreview }.map(\.key)
        for path in paths { pendingFileOpenRequests.removeValue(forKey: path)?.task.cancel() }
    }

    private let operations: any WorkspaceOperations
    private let documentLifecycleDecider: any DocumentLifecycleDeciding
    private let fileOperations: any WorkspaceFileOperations
    private let fileStorage: any FileStorage
    private let binaryFileViewerRegistry: BinaryFileViewerRegistry
    private var workspaceURLProvider: (@MainActor () -> URL?)?
    private var autoSaveEnabledProvider: (@MainActor () -> Bool)?
    private var autoSaveDelayProvider: (@MainActor () -> TimeInterval)?
    private var encodingPolicyProvider: (@MainActor () -> (defaultEncoding: EditorFileEncoding, effectiveNewFileEncoding: EditorFileEncoding))?
    private var notify: (@MainActor (String) -> Void)?
    private var notifyFailure: (@MainActor (String, String) -> Void)?
    private var onDocumentOpened: (@MainActor (EditorDocument) -> Void)?
    private var onDocumentChanged: (@MainActor (EditorDocument) -> Void)?
    private var onDocumentClosed: (@MainActor (EditorDocument) -> Void)?
    private var onRecordSave: (@MainActor (EditorDocument, String) -> Void)?
    private var onRecordDiscard: (@MainActor (EditorDocument) -> Void)?
    private var onRecordExternalChanges: (@MainActor ([URL]) -> Void)?
    private var onDocumentCollectionChanged: (@MainActor () -> Void)?
    private var onProjectCloseReady: (@MainActor () -> Void)?
    private var beforeSaveDocument: (@MainActor (EditorDocument) async -> Void)?
    private var deferredExternalChanges: Set<URL> = []
    private var previewGeneration: UInt64 = 0
    private var onCloseFailed: (@MainActor () -> Void)?
    private var autoSaveTasks: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private let autoSaveDelay: @Sendable (Duration) async throws -> Void
    private var pendingFileOpenRequests: [String: (id: UUID, task: Task<Void, Never>, isPreview: Bool)] = [:]
    private var previewDocuments: [String: EditorDocument] = [:] {
        didSet { updateDocumentObservation() }
    }

    private var observedDocuments: [EditorDocument] {
        let openIDs = Set(openDocuments.map(\.id))
        return openDocuments + previewDocuments.values.filter { !openIDs.contains($0.id) }
            .sorted { $0.url.path < $1.url.path }
    }
    private var latestFileOpenRequestID: UUID?
    private var pendingCloseQueue: [EditorDocument] = []
    private var pendingClosePreferredDocumentID: UUID?
    private var standaloneOpenRequestID: UUID?
    private var standaloneOpenTask: Task<Void, Never>?

    init(
        operations: any WorkspaceOperations,
        documentLifecycleDecider: any DocumentLifecycleDeciding,
        fileOperations: any WorkspaceFileOperations,
        fileStorage: any FileStorage,
        binaryFileViewerRegistry: BinaryFileViewerRegistry,
        autoSaveDelay: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.operations = operations
        self.documentLifecycleDecider = documentLifecycleDecider
        self.fileOperations = fileOperations
        self.fileStorage = fileStorage
        self.binaryFileViewerRegistry = binaryFileViewerRegistry
        self.autoSaveDelay = autoSaveDelay
    }

    func configure(
        workspaceURLProvider: @escaping @MainActor () -> URL?,
        autoSaveEnabledProvider: @escaping @MainActor () -> Bool,
        autoSaveDelayProvider: @escaping @MainActor () -> TimeInterval,
        notify: @escaping @MainActor (String) -> Void,
        onDocumentOpened: @escaping @MainActor (EditorDocument) -> Void,
        onDocumentChanged: @escaping @MainActor (EditorDocument) -> Void,
        onDocumentClosed: @escaping @MainActor (EditorDocument) -> Void,
        onRecordSave: @escaping @MainActor (EditorDocument, String) -> Void,
        onRecordDiscard: @escaping @MainActor (EditorDocument) -> Void,
        onRecordExternalChanges: @escaping @MainActor ([URL]) -> Void,
        onDocumentCollectionChanged: @escaping @MainActor () -> Void,
        onProjectCloseReady: @escaping @MainActor () -> Void,
        notifyFailure: (@MainActor (String, String) -> Void)? = nil,
        onCloseFailed: @escaping @MainActor () -> Void = {},
        beforeSaveDocument: (@MainActor (EditorDocument) async -> Void)? = nil,
        encodingPolicyProvider: (@MainActor () -> (defaultEncoding: EditorFileEncoding, effectiveNewFileEncoding: EditorFileEncoding))? = nil
    ) {
        self.workspaceURLProvider = workspaceURLProvider
        self.autoSaveEnabledProvider = autoSaveEnabledProvider
        self.autoSaveDelayProvider = autoSaveDelayProvider
        self.notify = notify
        self.notifyFailure = notifyFailure
        self.onDocumentOpened = onDocumentOpened
        self.onDocumentChanged = onDocumentChanged
        self.onDocumentClosed = onDocumentClosed
        self.onRecordSave = onRecordSave
        self.onRecordDiscard = onRecordDiscard
        self.onRecordExternalChanges = onRecordExternalChanges
        self.onDocumentCollectionChanged = onDocumentCollectionChanged
        self.onProjectCloseReady = onProjectCloseReady
        self.onCloseFailed = onCloseFailed
        self.beforeSaveDocument = beforeSaveDocument
        self.encodingPolicyProvider = encodingPolicyProvider
    }

    private func resolvedEncodingPolicy() -> (defaultEncoding: EditorFileEncoding, effectiveNewFileEncoding: EditorFileEncoding) {
        encodingPolicyProvider?() ?? (
            EditorEncodingRuntime.shared.defaultEncoding,
            EditorEncodingRuntime.shared.effectiveNewFileEncoding
        )
    }

    var activeDocument: EditorDocument? {
        guard let activeDocumentID else { return nil }
        return documentsByID[activeDocumentID]
    }

    var hasUnsavedDocuments: Bool {
        openDocuments.contains(where: \.isDirty)
    }

    func reset() {
        cancelPendingClose()
        persistenceGeneration = UUID()
        for task in saveTasks.values { task.cancel() }
        saveTasks.removeAll()
        for task in externalChangeTasks.values { task.cancel() }
        externalChangeTasks.removeAll()
        externalChangeIDs.removeAll()
        for entry in manualSaveTasks.values { entry.task.cancel() }
        manualSaveTasks.removeAll()
        standaloneOpenTask?.cancel()
        standaloneOpenTask = nil
        standaloneOpenRequestID = nil
        autoSaveTasks.values.forEach { $0.task.cancel() }
        autoSaveTasks.removeAll()
        deferredExternalChanges.removeAll()
        pendingFileOpenRequests.values.forEach { $0.task.cancel() }
        pendingFileOpenRequests.removeAll()
        previewGeneration &+= 1
        previewDocuments.removeAll()
        latestFileOpenRequestID = nil
        pendingCloseDocument = nil
        projectTreeRevealRequest = nil
        pendingCloseQueue = []
        pendingClosePreferredDocumentID = nil
        isPendingProjectClose = false
        openDocuments = []
        activeDocumentID = nil
        standaloneFileLoadState = .idle
    }

    func cancelPendingFileOpen(_ url: URL) {
        guard let pending = pendingFileOpenRequests.removeValue(forKey: url.standardizedFileURL.path) else { return }
        pending.task.cancel()
        if latestFileOpenRequestID == pending.id { latestFileOpenRequestID = nil }
    }

    func isLoadingForActivation(_ url: URL) -> Bool {
        guard let pending = pendingFileOpenRequests[url.standardizedFileURL.path] else { return false }
        return pending.id == latestFileOpenRequestID && !pending.isPreview
    }

    func openFile(
        _ url: URL,
        isReadOnly: Bool = false,
        displayPath: String? = nil,
        allowExternal: Bool = false
    ) {
        let normalizedURL = url.standardizedFileURL
        let filePath = normalizedURL.path

        // Switching to an already-open document does not require file I/O.
        // Apply that state change synchronously so repeated tree clicks feel immediate.
        if let existing = openDocuments.first(where: {
            $0.url.standardizedFileURL.path == filePath
        }) ?? previewDocuments[filePath] {
            let wasPreview = previewDocuments[filePath] === existing
            promotePreviewDocument(existing)
            latestFileOpenRequestID = UUID()
            guard activeDocumentID != existing.id || wasPreview else { return }
            activeDocumentID = existing.id
            if !isReadOnly && !wasPreview {
                onDocumentOpened?(existing)
            }
            return
        }

        Task { await openFileAsync(
            normalizedURL,
            isReadOnly: isReadOnly,
            displayPath: displayPath,
            activateWhenReady: true,
            allowExternal: allowExternal
        ) }
    }

    func openStandaloneFile(_ url: URL) {
        let normalizedURL = url.standardizedFileURL
        if let existing = openDocuments.first(where: { $0.url == normalizedURL }) {
            activeDocumentID = existing.id
            standaloneFileLoadState = .loaded
            return
        }

        standaloneOpenTask?.cancel()
        let requestID = UUID()
        standaloneOpenRequestID = requestID
        standaloneFileLoadState = .loading
        openDocuments = []
        activeDocumentID = nil
        let fileStorage = self.fileStorage
        let encodingPolicy = resolvedEncodingPolicy()
        standaloneOpenTask = Task { [weak self] in
            guard let self else { return }
            let metadata = await Task.detached(priority: .userInitiated) {
                fileStorage.metadata(for: normalizedURL)
            }.value
            if let metadata,
               metadata.isRegularFile,
               !metadata.isDirectory,
               let byteCount = metadata.byteCount,
               byteCount > EditorDocumentTier.virtualizedThresholdBytes {
                let opened = await Task.detached(priority: .userInitiated) {
                    VirtualizedDocumentBridge.open(path: normalizedURL.path)
                }.value
                guard self.standaloneOpenRequestID == requestID else {
                    if case let .success(info) = opened, info.handle != 0 {
                        VirtualizedDocumentBridge.close(handle: info.handle)
                    }
                    return
                }
                self.standaloneOpenTask = nil
                switch opened {
                case .success(let info) where !info.isBinary && info.handle != 0:
                    let document = EditorDocument(
                        url: normalizedURL,
                        text: "",
                        modificationDate: EditorDocument.modificationDate(for: normalizedURL),
                        isReadOnly: true,
                        isFileWritable: false,
                        tier: .virtualized(
                            handle: info.handle,
                            byteCount: Int64(info.byteLength),
                            lineCount: Int(info.lineCount)
                        )
                    )
                    self.openDocuments = [document]
                    self.activeDocumentID = document.id
                    self.standaloneFileLoadState = .loaded
                    self.onDocumentCollectionChanged?()
                    return
                case .success:
                    self.standaloneFileLoadState = .failed(.notText)
                    return
                case .failure:
                    self.standaloneFileLoadState = .failed(.tooLarge)
                    return
                }
            }

            let result = await Task.detached(priority: .userInitiated) {
                Self.readStandaloneFile(
                    at: normalizedURL,
                    using: fileStorage,
                    defaultEncoding: encodingPolicy.defaultEncoding,
                    effectiveNewFileEncoding: encodingPolicy.effectiveNewFileEncoding
                )
            }.value

            guard self.standaloneOpenRequestID == requestID else { return }
            self.standaloneOpenTask = nil

            guard case let .success(decoded) = result else {
                if case let .failure(failure) = result {
                    self.standaloneFileLoadState = .failed(failure)
                }
                return
            }

            let document = EditorDocument(
                url: normalizedURL,
                text: decoded.text,
                modificationDate: EditorDocument.modificationDate(for: normalizedURL),
                isReadOnly: false,
                isFileWritable: fileStorage.metadata(for: normalizedURL)?.isWritable ?? true,
                tier: decoded.tier, fileEncoding: decoded.encoding, lineEndingCounts: decoded.counts
            )
            self.openDocuments = [document]
            self.activeDocumentID = document.id
            self.standaloneFileLoadState = .loaded
            self.onDocumentCollectionChanged?()
            self.onDocumentOpened?(document)
        }
    }

    nonisolated private static func readStandaloneFile(
        at url: URL,
        using fileStorage: any FileStorage,
        defaultEncoding: EditorFileEncoding,
        effectiveNewFileEncoding: EditorFileEncoding
    ) -> Result<(text: String, encoding: EditorFileEncoding, tier: EditorDocumentTier, counts: EditorLineEndingCounts), StandaloneFileOpenFailure> {
        guard let metadata = fileStorage.metadata(for: url) else {
            return .failure(.unavailable)
        }
        guard !metadata.isDirectory else { return .failure(.directory) }
        guard metadata.isRegularFile else { return .failure(.unavailable) }
        if let byteCount = metadata.byteCount,
           byteCount > WorkspaceTextFilePolicy.standaloneFileByteLimit {
            return .failure(.tooLarge)
        }

        let data: Data
        do {
            data = try fileStorage.readData(from: url, options: [])
        } catch {
            return .failure(.readFailed)
        }
        guard data.count <= WorkspaceTextFilePolicy.standaloneFileByteLimit else {
            return .failure(.tooLarge)
        }
        let fallbackEncoding = data.isEmpty ? effectiveNewFileEncoding : defaultEncoding
        guard let decoded = EditorFileEncoding.decode(data, fallback: fallbackEncoding),
              WorkspaceTextFilePolicy.isPlainText(decoded.text) else {
            return .failure(.notText)
        }
        return .success((decoded.text, decoded.encoding, EditorDocumentTier.classify(text: decoded.text), EditorLineEndingCounts(decoded.text)))
    }

    func openFileAsync(
        _ url: URL,
        isReadOnly: Bool,
        displayPath: String?,
        activateWhenReady: Bool,
        asPreview: Bool = false,
        allowExternal: Bool = false
    ) async {
        let normalizedURL = url.standardizedFileURL
        let filePath = normalizedURL.path

        if let existing = openDocuments.first(where: {
            $0.url.standardizedFileURL.path == filePath
        }) ?? previewDocuments[filePath] {
            let wasPreview = previewDocuments[filePath] === existing
            if wasPreview && asPreview {
                await reconcileExternalChanges([existing.url])
            }
            if !asPreview { promotePreviewDocument(existing) }
            if activateWhenReady {
                let requestID = UUID()
                latestFileOpenRequestID = requestID
                activeDocumentID = existing.id
            }
            if !isReadOnly && !asPreview && !wasPreview {
                onDocumentOpened?(existing)
            }
            return
        }

        if let pending = pendingFileOpenRequests[filePath] {
            if !asPreview { pendingFileOpenRequests[filePath]?.isPreview = false }
            if activateWhenReady {
                latestFileOpenRequestID = pending.id
            }
            await pending.task.value
            return
        }
        let requestID = UUID()
        if activateWhenReady {
            latestFileOpenRequestID = requestID
        }
        // One owned load serves every caller; cancelling a preview must not cancel another caller's load.
        let task = Task { @MainActor in
            await loadFile(normalizedURL, isReadOnly: isReadOnly, displayPath: displayPath,
                           activateWhenReady: activateWhenReady, allowExternal: allowExternal, requestID: requestID)
        }
        pendingFileOpenRequests[filePath] = (requestID, task, asPreview)
        await task.value
    }

    private func loadFile(
        _ normalizedURL: URL, isReadOnly: Bool, displayPath: String?,
        activateWhenReady: Bool, allowExternal: Bool, requestID: UUID
    ) async {
        let filePath = normalizedURL.path
        defer {
            if pendingFileOpenRequests[filePath]?.id == requestID {
                pendingFileOpenRequests[filePath] = nil
            }
        }

        guard let workspaceURLProvider,
              let openingWorkspaceURL = workspaceURLProvider() else {
            notify?("This file is outside the current workspace")
            return
        }

        // Perform metadata probing, file reading, and document-tier classification off
        // the MainActor in a single hop so opening files never triggers redundant stat()
        // syscalls or full-buffer scans on the UI thread.
        let relativePath = workspaceRelativePath(for: normalizedURL, root: openingWorkspaceURL)
        guard relativePath != nil || isReadOnly || allowExternal else {
            notify?("This file is outside the current workspace")
            return
        }

        enum BackgroundFileLoadOutcome: Sendable {
            case virtualized(VirtualizedDocumentBridge.OpenInfo, FileMetadata?)
            case text(String, EditorFileEncoding, EditorDocumentTier, EditorLineEndingCounts, FileMetadata?)
            case standaloneFailure(StandaloneFileOpenFailure)
            case unreadableText
        }

        let fileStorage = self.fileStorage
        let operations = self.operations
        let encodingPolicy = resolvedEncodingPolicy()
        let backgroundOutcome: BackgroundFileLoadOutcome = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let probedMeta = fileStorage.metadata(for: normalizedURL)
                if let probedMeta,
                   probedMeta.isRegularFile,
                   !probedMeta.isDirectory,
                   let byteCount = probedMeta.byteCount,
                   byteCount > EditorDocumentTier.virtualizedThresholdBytes {
                    let opened = VirtualizedDocumentBridge.open(path: normalizedURL.path)
                    if case let .success(info) = opened, !info.isBinary, info.handle != 0 {
                        continuation.resume(returning: .virtualized(info, probedMeta))
                        return
                    }
                    if case let .success(info) = opened, info.handle != 0 {
                        VirtualizedDocumentBridge.close(handle: info.handle)
                    }
                }
                let configuredDefault = encodingPolicy.defaultEncoding
                let effectiveNew = encodingPolicy.effectiveNewFileEncoding
                if let relativePath {
                    if let content = operations.readFile(at: openingWorkspaceURL, relativePath: relativePath) {
                        // Re-decode raw bytes when BOM / empty / non-UTF-8 fallback may refine encoding or BOM-less UTF-16.
                        if (configuredDefault != .utf8 || content.isEmpty || content.hasPrefix("\u{FEFF}") || content.utf8.contains(0)),
                           let rawBytes = try? fileStorage.readData(from: normalizedURL, options: []),
                           rawBytes.count <= WorkspaceTextFilePolicy.standaloneFileByteLimit,
                           let decoded = EditorFileEncoding.decode(
                               rawBytes,
                               fallback: rawBytes.isEmpty ? effectiveNew : configuredDefault
                           ),
                           WorkspaceTextFilePolicy.isPlainText(decoded.text) {
                            let tier = EditorDocumentTier.classify(text: decoded.text)
                            continuation.resume(returning: .text(decoded.text, decoded.encoding, tier, EditorLineEndingCounts(decoded.text), probedMeta))
                            return
                        }
                        let fallbackForEmpty = content.isEmpty ? effectiveNew : .utf8
                        let tier = EditorDocumentTier.classify(text: content)
                        continuation.resume(returning: .text(content, fallbackForEmpty, tier, EditorLineEndingCounts(content), probedMeta))
                        return
                    }
                    // Rust `file.read` strictly requires UTF-8. Fall back to encoding-aware decode
                    // within canonical workspace containment for UTF-16 / GB18030 / ISO-8859-1 / BOM files.
                    let canonicalRoot = openingWorkspaceURL.resolvingSymlinksInPath().standardizedFileURL.path
                    let canonicalFile = normalizedURL.resolvingSymlinksInPath().standardizedFileURL.path
                    let isContained = canonicalFile.hasPrefix(canonicalRoot + "/")
                    if isContained,
                       let probedMeta,
                       probedMeta.isRegularFile,
                       !probedMeta.isDirectory,
                       (probedMeta.byteCount ?? 0) <= WorkspaceTextFilePolicy.standaloneFileByteLimit,
                       let rawBytes = try? fileStorage.readData(from: normalizedURL, options: []),
                       rawBytes.count <= WorkspaceTextFilePolicy.standaloneFileByteLimit,
                       let decoded = EditorFileEncoding.decode(
                           rawBytes,
                           fallback: rawBytes.isEmpty ? effectiveNew : configuredDefault
                       ),
                       WorkspaceTextFilePolicy.isPlainText(decoded.text) {
                        let tier = EditorDocumentTier.classify(text: decoded.text)
                        continuation.resume(returning: .text(decoded.text, decoded.encoding, tier, EditorLineEndingCounts(decoded.text), probedMeta))
                        return
                    }
                    continuation.resume(returning: .unreadableText)
                    return
                }
                switch Self.readStandaloneFile(
                    at: normalizedURL,
                    using: fileStorage,
                    defaultEncoding: configuredDefault,
                    effectiveNewFileEncoding: effectiveNew
                ) {
                case .success(let decoded):
                    continuation.resume(returning: .text(decoded.text, decoded.encoding, decoded.tier, decoded.counts, probedMeta))
                case .failure(let failure):
                    continuation.resume(returning: .standaloneFailure(failure))
                }
            }
        }

        guard !Task.isCancelled, workspaceURLProvider() == openingWorkspaceURL,
              pendingFileOpenRequests[filePath]?.id == requestID else {
            if case let .virtualized(info, _) = backgroundOutcome, info.handle != 0 {
                VirtualizedDocumentBridge.close(handle: info.handle)
            }
            return
        }

        switch backgroundOutcome {
        case let .virtualized(info, probedMeta):
            let document = EditorDocument(
                url: normalizedURL,
                text: "",
                modificationDate: probedMeta?.modificationDate ?? EditorDocument.modificationDate(for: normalizedURL),
                isReadOnly: true,
                isFileWritable: false,
                displayPath: displayPath,
                tier: .virtualized(
                    handle: info.handle,
                    byteCount: Int64(info.byteLength),
                    lineCount: Int(info.lineCount)
                )
            )
            guard !openDocuments.contains(where: {
                $0.url.standardizedFileURL.path == filePath
            }) else { return }
            if pendingFileOpenRequests[filePath]?.isPreview == true {
                previewDocuments[filePath] = document
                return
            }
            openDocuments.append(document)
            if latestFileOpenRequestID == requestID {
                activeDocumentID = document.id
            }
            onDocumentCollectionChanged?()
            return

        case .standaloneFailure(let failure):
            if pendingFileOpenRequests[filePath]?.isPreview != true {
                notify?(failure.localizedDescription)
            }
            return

        case .unreadableText:
            if pendingFileOpenRequests[filePath]?.isPreview == true { return }
            // `file.read` accepts plain text regardless of suffix and rejects
            // binary content. Only after that path fails do we probe a small
            // header for an explicitly registered binary viewer. With the
            // default empty registry this falls through to the rejection below.
            let header = await Task.detached(priority: .userInitiated) {
                try? fileStorage.readPrefix(
                    from: normalizedURL,
                    byteCount: BinaryFileViewerRegistry.headerByteCount
                )
            }.value
            guard workspaceURLProvider() == openingWorkspaceURL,
                  pendingFileOpenRequests[filePath]?.id == requestID else { return }
            let shouldActivate = activateWhenReady && latestFileOpenRequestID == requestID
            if let header,
               await binaryFileViewerRegistry.openIfSupported(
                   url: normalizedURL,
                   header: header,
                   activateWhenReady: shouldActivate
               ) {
                return
            }
            notify?("This file cannot be displayed as text")
            return

        case let .text(text, resolvedEncoding, resolvedTier, counts, probedMeta):
            let document = EditorDocument(
                url: normalizedURL,
                text: text,
                modificationDate: probedMeta?.modificationDate ?? EditorDocument.modificationDate(for: normalizedURL),
                isReadOnly: isReadOnly,
                isFileWritable: probedMeta?.isWritable ?? true,
                displayPath: displayPath,
                tier: resolvedTier,
                fileEncoding: resolvedEncoding,
                lineEndingCounts: counts
            )
            guard !openDocuments.contains(where: {
                $0.url.standardizedFileURL.path == filePath
            }) else { return }
            if pendingFileOpenRequests[filePath]?.isPreview == true {
                previewDocuments[filePath] = document
                return
            }
            openDocuments.append(document)
            if latestFileOpenRequestID == requestID {
                activeDocumentID = document.id
            }
            onDocumentCollectionChanged?()
            onDocumentOpened?(document)
        }
    }

    func requestProjectTreeReveal(for fileURL: URL, isDirectory: Bool = false) {
        projectTreeRevealRequest = ProjectTreeRevealRequest(
            fileURL: fileURL,
            isDirectory: isDirectory
        )
    }

    func consumeProjectTreeRevealRequest(id: UUID) {
        guard projectTreeRevealRequest?.id == id else { return }
        projectTreeRevealRequest = nil
    }

    func openVirtualDocument(
        _ url: URL,
        text: String,
        displayPath: String?
    ) {
        guard !url.isFileURL else { return }
        if let existing = openDocuments.first(where: { $0.url == url }) {
            activeDocumentID = existing.id
            return
        }
        let document = EditorDocument(
            url: url,
            text: text,
            modificationDate: nil,
            isReadOnly: true,
            displayPath: displayPath
        )
        openDocuments.append(document)
        activeDocumentID = document.id
        onDocumentCollectionChanged?()
        onDocumentOpened?(document)
    }

    #if DEBUG
    func attachDocumentForTesting(_ document: EditorDocument) {
        openDocuments.append(document)
        activeDocumentID = document.id
    }
    #endif

    func moveDocument(_ documentID: UUID, before targetDocumentID: UUID) {
        guard documentID != targetDocumentID,
              let sourceIndex = openDocuments.firstIndex(where: { $0.id == documentID }),
              openDocuments.contains(where: { $0.id == targetDocumentID }) else { return }
        var next = openDocuments
        let document = next.remove(at: sourceIndex)
        guard let targetIndex = next.firstIndex(where: { $0.id == targetDocumentID }) else { return }
        next.insert(document, at: targetIndex)
        guard next.map(\.id) != openDocuments.map(\.id) else { return }
        openDocuments = next
        onDocumentCollectionChanged?()
    }

    func moveDocument(_ documentID: UUID, after targetDocumentID: UUID) {
        guard documentID != targetDocumentID,
              let sourceIndex = openDocuments.firstIndex(where: { $0.id == documentID }),
              openDocuments.contains(where: { $0.id == targetDocumentID }) else { return }
        var next = openDocuments
        let document = next.remove(at: sourceIndex)
        guard let targetIndex = next.firstIndex(where: { $0.id == targetDocumentID }) else { return }
        next.insert(document, at: targetIndex + 1)
        guard next.map(\.id) != openDocuments.map(\.id) else { return }
        openDocuments = next
        onDocumentCollectionChanged?()
    }

    func reorderDocuments(orderedPaths: [String]) {
        let order = Dictionary(uniqueKeysWithValues: orderedPaths.enumerated().map { ($1, $0) })
        let next = openDocuments.sorted { left, right in
            let leftIndex = order[left.url.standardizedFileURL.path] ?? Int.max
            let rightIndex = order[right.url.standardizedFileURL.path] ?? Int.max
            return leftIndex < rightIndex
        }
        guard next.map(\.id) != openDocuments.map(\.id) else { return }
        openDocuments = next
        onDocumentCollectionChanged?()
    }

    func reorderDocuments(orderedIDs: [UUID]) {
        let documentsByID = Dictionary(uniqueKeysWithValues: openDocuments.map { ($0.id, $0) })
        var includedIDs: Set<UUID> = []
        var next = orderedIDs.compactMap { id -> EditorDocument? in
            guard includedIDs.insert(id).inserted else { return nil }
            return documentsByID[id]
        }
        next.append(contentsOf: openDocuments.filter { !includedIDs.contains($0.id) })
        guard next.map(\.id) != openDocuments.map(\.id) else { return }
        openDocuments = next
        onDocumentCollectionChanged?()
    }

    func requestCloseDocument(_ document: EditorDocument) {
        cancelPendingClose()
        isPendingProjectClose = false
        pendingCloseQueue = []
        pendingClosePreferredDocumentID = nil
        if document.isDirty {
            pendingCloseDocument = document
        } else {
            closeDocument(document)
        }
    }

    func requestCloseDocuments(
        _ documents: [EditorDocument],
        preferredDocumentID: UUID? = nil
    ) {
        let openIDs = Set(openDocuments.map(\.id))
        let targets = documents.filter { openIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        cancelPendingClose()

        isPendingProjectClose = false
        pendingCloseDocument = nil
        pendingCloseQueue = []
        pendingClosePreferredDocumentID = preferredDocumentID
        let dirtyDocuments = targets.filter(\.isDirty)
        targets.filter { !$0.isDirty }.forEach(closeDocument)

        if let firstDirty = dirtyDocuments.first {
            pendingCloseQueue = Array(dirtyDocuments.dropFirst())
            pendingCloseDocument = firstDirty
        } else {
            activatePreferredDocumentIfPossible()
        }
    }

    /// Returns true when the caller must wait for the save/discard dialog.
    @discardableResult
    func beginProjectClose() -> Bool {
        if isPendingProjectClose { return true }
        cancelPendingClose()
        guard !openDocuments.filter(\.isDirty).isEmpty else { return false }
        isPendingProjectClose = true
        pendingCloseQueue = Array(openDocuments.filter(\.isDirty).dropFirst())
        pendingClosePreferredDocumentID = nil
        pendingCloseDocument = openDocuments.first(where: \.isDirty)
        return true
    }

    /// Claim the choice before SwiftUI dismisses its dialog. The save owns a
    /// request token independently of the next visible confirmation.
    @discardableResult
    func closePendingDocument(discardingChanges: Bool) -> Task<Void, Never>? {
        guard pendingCloseTask == nil, let document = pendingCloseDocument else { return nil }
        let requestID = closeRequestID
        pendingCloseDocument = nil
        let task = Task { [weak self] in
            guard let self, self.closeRequestID == requestID, !Task.isCancelled else { return }
            defer {
                if self.closeRequestID == requestID { self.pendingCloseTask = nil }
            }
            if discardingChanges {
                self.onRecordDiscard?(document)
            } else if document.isDirty {
                do {
                    let previousText = document.savedText
                    let wrote = try await self.saveDocument(document)
                    guard self.closeRequestID == requestID, !Task.isCancelled else { return }
                    if wrote { self.onRecordSave?(document, previousText) }
                } catch {
                    guard self.closeRequestID == requestID, !Task.isCancelled else { return }
                    self.cancelPendingClose()
                    self.onCloseFailed?()
                    self.reportSaveFailure(document, error: error)
                    return
                }
            }

            guard self.closeRequestID == requestID,
                  self.openDocuments.contains(where: { $0.id == document.id }),
                  discardingChanges || !document.isDirty else { return }
            self.closeDocument(document)
            self.pendingCloseQueue.removeAll { queued in
                !self.openDocuments.contains(where: { $0.id == queued.id })
            }
            if let nextDocument = self.pendingCloseQueue.first {
                self.pendingCloseQueue.removeFirst()
                self.pendingCloseDocument = nextDocument
            } else if self.isPendingProjectClose {
                // Input or a newly opened document may have arrived during saving.
                self.isPendingProjectClose = false
                self.pendingClosePreferredDocumentID = nil
                if !self.beginProjectClose() { self.onProjectCloseReady?() }
            } else {
                self.activatePreferredDocumentIfPossible()
            }
        }
        pendingCloseTask = task
        return task
    }

    /// A late dismissal from an accepted dialog must not cancel the next one.
    func dismissPendingCloseConfirmation(_ confirmationID: UUID?) {
        guard let confirmationID, confirmationID == pendingCloseConfirmationID else { return }
        cancelPendingClose()
    }

    func cancelPendingClose() {
        closeRequestID = UUID()
        pendingCloseTask?.cancel()
        pendingCloseTask = nil
        pendingCloseDocument = nil
        pendingCloseQueue = []
        pendingClosePreferredDocumentID = nil
        isPendingProjectClose = false
    }

    @discardableResult
    func saveAllDocuments() async -> Bool {
        for document in openDocuments where document.isDirty {
            do {
                let previousText = document.savedText
                if try await saveDocument(document) {
                    onRecordSave?(document, previousText)
                }
            } catch {
                reportSaveFailure(document, error: error)
                return false
            }
        }
        return !hasUnsavedDocuments
    }

    @discardableResult
    func saveActiveDocument() -> Task<Void, Never>? {
        guard let document = activeDocument else { return nil }
        if let pending = manualSaveTasks[document.id] { return pending.task }
        let generation = persistenceGeneration
        let requestID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.persistenceGeneration == generation,
                   self.manualSaveTasks[document.id]?.id == requestID {
                    self.manualSaveTasks.removeValue(forKey: document.id)
                }
            }
            guard self.persistenceGeneration == generation, !Task.isCancelled else { return }
            do {
                let previousText = document.savedText
                let wrote = try await self.saveDocument(document)
                guard self.persistenceGeneration == generation, !Task.isCancelled else { return }
                if wrote { self.onRecordSave?(document, previousText) }
            } catch {
                if self.persistenceGeneration == generation, !Task.isCancelled {
                    self.reportSaveFailure(document, error: error)
                }
            }
        }
        manualSaveTasks[document.id] = (requestID, task)
        return task
    }

    @discardableResult
    func save(_ document: EditorDocument) async throws -> Bool {
        try await saveDocument(document)
    }

    func beginBufferMutation(_ documents: [EditorDocument]) {
        for document in documents {
            autoSaveTasks.removeValue(forKey: document.id)?.task.cancel()
        }
    }

    func endBufferMutation(_ documents: [EditorDocument]) {
        let retained = documents.filter { document in openDocuments.contains { $0 === document } }
        let urls = Set(retained.map { $0.url.standardizedFileURL })
        let pending = deferredExternalChanges.intersection(urls)
        deferredExternalChanges.subtract(pending)
        // Reconcile watcher events before resuming autosave so an external
        // writer becomes a visible conflict instead of being overwritten.
        if !pending.isEmpty { processExternalChanges(Array(pending)) }
        for document in retained { documentDidChange(document) }
    }

    @discardableResult
    func documentDidChange(_ document: EditorDocument) -> Task<Void, Never>? {
        guard !document.hasMutationLease else { return nil }
        onDocumentChanged?(document)
        autoSaveTasks[document.id]?.task.cancel()
        guard autoSaveEnabledProvider?() == true, !document.hasExternalConflict else {
            autoSaveTasks.removeValue(forKey: document.id)
            return nil
        }
        let delay = autoSaveDelayProvider?() ?? 0
        let id = UUID()
        let wait = autoSaveDelay
        let task = Task { [weak self, weak document] in
            try? await wait(.seconds(delay))
            guard let self, let document else { return }
            defer {
                if self.autoSaveTasks[document.id]?.id == id {
                    self.autoSaveTasks.removeValue(forKey: document.id)
                }
            }
            // Transaction completion schedules reconciliation before autosave.
            // Wait for that owned read (and any replacement read) before entering
            // `.saving`, which otherwise makes the observer skip its snapshot.
            await self.waitForExternalChanges([document.url])
            guard !Task.isCancelled, self.autoSaveEnabledProvider?() == true,
                  document.isDirty, !document.hasMutationLease, !document.hasExternalConflict else { return }
            while !Task.isCancelled, self.autoSaveTasks[document.id]?.id == id,
                  self.autoSaveEnabledProvider?() == true, document.isDirty, !document.hasMutationLease {
                do {
                    let previousText = document.savedText
                    let wrote = try await self.saveDocument(document)
                    if wrote, !Task.isCancelled { self.onRecordSave?(document, previousText) }
                    return
                } catch SaveProgress.newerRevisionPending {
                    // Only a completed write with newer local input may continue.
                    // Conflicts and I/O failures must never become automatic retries.
                    guard self.openDocuments.contains(where: { $0 === document }) else { return }
                } catch {
                    if !Task.isCancelled { self.reportSaveFailure(document, error: error, automatic: true) }
                    return
                }
            }
        }
        autoSaveTasks[document.id] = (id, task)
        return task
    }

    func loadExternalVersion(of document: EditorDocument) {
        guard !document.hasMutationLease, document.lifecycleState.status != .saving else { return }
        externalChangeTasks[document.id]?.cancel()
        let id = UUID()
        externalChangeIDs[document.id] = id
        let url = document.url
        let locationRevision = document.locationRevision
        let revision = document.lifecycleState.revision
        externalChangeTasks[document.id] = Task { [weak self, weak document] in
            guard let self, let document else { return }
            defer {
                if self.externalChangeIDs[document.id] == id {
                    self.externalChangeTasks.removeValue(forKey: document.id)
                    self.externalChangeIDs.removeValue(forKey: document.id)
                }
            }
            do {
                if document.documentTier.isVirtualized {
                    let metadata = self.fileStorage.metadata(for: url)
                    if let size = metadata?.byteCount, size > EditorDocumentTier.virtualizedThresholdBytes {
                        let openOutcome = await Task.detached(priority: .userInitiated) {
                            VirtualizedDocumentBridge.open(path: url.path)
                        }.value
                        if case let .success(info) = openOutcome {
                            guard !Task.isCancelled, !document.hasMutationLease,
                                  document.lifecycleState.status != .saving, document.url == url,
                                  document.locationRevision == locationRevision,
                                  self.observedDocuments.contains(where: { $0.id == document.id }) else {
                                VirtualizedDocumentBridge.close(handle: info.handle)
                                return
                            }
                            if !info.isBinary {
                                document.replaceVirtualizedHandle(openInfo: info)
                                self.onDocumentChanged?(document)
                                self.notify?("Loaded file-system version")
                                return
                            } else {
                                VirtualizedDocumentBridge.close(handle: info.handle)
                            }
                        }
                    }
                }
                guard let content = try await self.fileOperations.readDocumentTextAsync(from: url),
                      !Task.isCancelled, !document.hasMutationLease, document.lifecycleState.status != .saving, document.url == url,
                      document.locationRevision == locationRevision,
                      document.lifecycleState.revision == revision,
                      self.observedDocuments.contains(where: { $0.id == document.id }) else { return }
                let decision = try self.documentLifecycleDecider.decide(
                    state: document.lifecycleState, event: .loadDisk, operationID: id.uuidString)
                guard decision.action == .reloadFromDisk else { return }
                if document.isDirty { self.onRecordDiscard?(document) }
                document.replaceWithDiskContent(content)
                self.onDocumentChanged?(document)
                self.notify?("Loaded file-system version")
            } catch {
                if !Task.isCancelled { self.notify?("Could not reload \(url.lastPathComponent)") }
            }
        }
    }

    func keepEditorVersion(of document: EditorDocument) {
        guard !document.hasMutationLease else { return }
        guard document.hasObservedDiskConflict else { return }
        let operationID = UUID().uuidString
        do {
            let decision = try documentLifecycleDecider.decide(
                state: document.lifecycleState,
                event: .keepEditor,
                operationID: operationID
            )
            document.applyLifecycleState(decision.state)
            document.acknowledgeObservedDiskContent()
            notify?("Kept editor version")
        } catch {
            notify?("Could not resolve the external file change")
        }
    }

    /// Callers reopening a preview can wait for the same guarded reconciliation
    /// used by watcher notifications without blocking the main actor on disk I/O.
    func reconcileExternalChanges(_ urls: [URL]) async {
        processExternalChanges(urls)
        await waitForExternalChanges(urls)
    }

    private func waitForExternalChanges(_ urls: [URL]) async {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        // Native events may replace a read while it is suspended. Follow its
        // successor too, but bound the wait during a continuous event burst.
        for _ in 0..<4 {
            let tasks = observedDocuments.filter { paths.contains($0.url.standardizedFileURL.path) }
                .compactMap { externalChangeTasks[$0.id] }
            guard !tasks.isEmpty, !Task.isCancelled else { return }
            for task in tasks { await task.value }
        }
    }

    @discardableResult
    func processExternalChanges(_ urls: [URL]) -> Bool {
        let leasedURLs = Set(observedDocuments.filter(\.hasMutationLease).map { $0.url.standardizedFileURL })
        deferredExternalChanges.formUnion(urls.map(\.standardizedFileURL).filter { leasedURLs.contains($0) })
        let readyURLs = urls.filter { !leasedURLs.contains($0.standardizedFileURL) }
        let changedPaths = Set(readyURLs.map { $0.standardizedFileURL.path })
        for document in observedDocuments where changedPaths.contains(document.url.standardizedFileURL.path) {
            if let metadata = fileStorage.metadata(for: document.url) {
                document.updateFileSystemWritable(metadata.isWritable)
            }
            externalChangeTasks[document.id]?.cancel()
            let id = UUID()
            externalChangeIDs[document.id] = id
            externalChangeTasks[document.id] = Task { [weak self, weak document] in
                guard let self, let document else { return }
                defer {
                    if self.externalChangeIDs[document.id] == id {
                        self.externalChangeIDs.removeValue(forKey: document.id)
                        self.externalChangeTasks.removeValue(forKey: document.id)
                    }
                }
                guard !document.hasMutationLease, document.lifecycleState.status != .saving else { return }
                let url = document.url
                let locationRevision = document.locationRevision
                let revision = document.lifecycleState.revision
                let baseline = document.expectedDiskContent
                do {
                    if document.documentTier.isVirtualized {
                        let metadata = self.fileStorage.metadata(for: url)
                        if let size = metadata?.byteCount, size > EditorDocumentTier.virtualizedThresholdBytes {
                            let openOutcome = await Task.detached(priority: .userInitiated) {
                                VirtualizedDocumentBridge.open(path: url.path)
                            }.value
                            if case let .success(info) = openOutcome {
                                guard !Task.isCancelled, document.url == url,
                                      document.locationRevision == locationRevision,
                                      !document.hasMutationLease,
                                      self.observedDocuments.contains(where: { $0.id == document.id }) else {
                                    VirtualizedDocumentBridge.close(handle: info.handle)
                                    return
                                }
                                if !info.isBinary {
                                    document.replaceVirtualizedHandle(openInfo: info)
                                    if self.openDocuments.contains(where: { $0 === document }) {
                                        self.onDocumentChanged?(document)
                                    }
                                    return
                                } else {
                                    VirtualizedDocumentBridge.close(handle: info.handle)
                                }
                            }
                        }
                    }
                    let content = try await self.fileOperations.readDocumentTextAsync(from: url)
                    guard !Task.isCancelled, document.url == url, document.locationRevision == locationRevision,
                          self.observedDocuments.contains(where: { $0.id == document.id }) else { return }
                    if document.hasMutationLease {
                        self.deferredExternalChanges.insert(url.standardizedFileURL)
                        return
                    }
                    if document.lifecycleState.status == .saving { return }
                    let currentBaseline = document.expectedDiskContent
                    let baselineUnchanged: Bool = switch (baseline, currentBaseline) {
                    case (.none, .none): true
                    case (.some(let a), .some(let b)): a.utf8.elementsEqual(b.utf8)
                    default: false
                    }
                    guard baselineUnchanged else {
                        self.processExternalChanges([url]); return
                    }
                    let contentMatchesBaseline: Bool = switch (content, baseline) {
                    case (.none, .none): true
                    case (.some(let a), .some(let b)): a.utf8.elementsEqual(b.utf8)
                    default: false
                    }
                    if contentMatchesBaseline { return }
                    // New local input stays owned by the editor. The reducer sees its latest state.
                    let decision = try self.documentLifecycleDecider.decide(state: document.lifecycleState,
                        event: content == nil ? .diskConflict : .externalChanged, operationID: id.uuidString)
                    if decision.action == .reloadFromDisk, document.lifecycleState.revision != revision {
                        self.processExternalChanges([url]); return
                    }
                    document.applyLifecycleState(decision.state)
                    switch decision.action {
                    case .reloadFromDisk:
                        if let content { document.replaceWithDiskContent(content) }
                    case .showConflict:
                        document.observeDiskConflict(content)
                        self.autoSaveTasks.removeValue(forKey: document.id)?.task.cancel()
                    default: break
                    }
                    if self.openDocuments.contains(where: { $0 === document }) {
                        self.onDocumentChanged?(document)
                    }
                } catch {
                    if !Task.isCancelled { self.notify?("Could not process an external change to \(url.lastPathComponent)") }
                }
            }
        }
        onRecordExternalChanges?(readyURLs)
        return false
    }

    func closeDocuments(containedIn url: URL) {
        // Closing/deleting a subtree invalidates its clean previews and late opens.
        discardTransientDocuments(containedIn: url)
        let documents = openDocuments.filter { urlContains(url, child: $0.url) }
        for document in documents {
            closeDocument(document)
        }
    }

    func relocateOpenDocuments(from sourceURL: URL, to destinationURL: URL) {
        discardTransientDocuments(containedIn: sourceURL)
        let sourcePath = sourceURL.standardizedFileURL.path
        for document in openDocuments where urlContains(sourceURL, child: document.url) {
            let documentPath = document.url.standardizedFileURL.path
            let suffix = String(documentPath.dropFirst(sourcePath.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let relocatedURL = suffix.isEmpty
                ? destinationURL
                : destinationURL.appendingPathComponent(suffix)
            document.relocate(to: relocatedURL)
            if let metadata = fileStorage.metadata(for: relocatedURL) {
                document.updateFileSystemWritable(metadata.isWritable)
            }
        }
        updateDocumentObservation()
        onDocumentCollectionChanged?()
    }

    private func discardTransientDocuments(containedIn url: URL) {
        previewDocuments = previewDocuments.filter { !urlContains(url, child: $0.value.url) }
        let paths = pendingFileOpenRequests.keys.filter { urlContains(url, child: URL(fileURLWithPath: $0)) }
        for path in paths { pendingFileOpenRequests.removeValue(forKey: path)?.task.cancel() }
    }

    private func closeDocument(_ document: EditorDocument) {
        guard !document.hasMutationLease else { return }
        guard let index = openDocuments.firstIndex(where: { $0.id == document.id }) else { return }
        manualSaveTasks.removeValue(forKey: document.id)?.task.cancel()
        externalChangeTasks.removeValue(forKey: document.id)?.cancel()
        externalChangeIDs.removeValue(forKey: document.id)
        autoSaveTasks[document.id]?.task.cancel()
        autoSaveTasks[document.id] = nil
        onDocumentClosed?(document)
        let wasActive = activeDocumentID == document.id
        openDocuments.remove(at: index)
        if wasActive {
            if openDocuments.indices.contains(index) {
                activeDocumentID = openDocuments[index].id
            } else {
                activeDocumentID = openDocuments.last?.id
            }
        }
        onDocumentCollectionChanged?()
    }

    private func activatePreferredDocumentIfPossible() {
        defer { pendingClosePreferredDocumentID = nil }
        guard let preferredDocumentID = pendingClosePreferredDocumentID,
              openDocuments.contains(where: { $0.id == preferredDocumentID }) else { return }
        activeDocumentID = preferredDocumentID
    }

    private func saveDocument(_ document: EditorDocument) async throws -> Bool {
        try Task.checkCancellation()
        guard !document.hasMutationLease else { throw EditorDocument.DocumentError.mutationInProgress }
        if let task = saveTasks[document.id] {
            _ = try await task.value
            guard !document.isDirty else { throw SaveProgress.newerRevisionPending }
            return false
        }
        let generation = persistenceGeneration
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            defer {
                if self.persistenceGeneration == generation {
                    self.saveTasks.removeValue(forKey: document.id)
                    self.processExternalChanges([document.url])
                }
            }
            try Task.checkCancellation()
            guard self.persistenceGeneration == generation else { throw CancellationError() }
            if !document.isReadOnly, !document.hasMutationLease, document.isDirty,
               let beforeSaveDocument = self.beforeSaveDocument {
                await beforeSaveDocument(document)
                try Task.checkCancellation()
                guard self.persistenceGeneration == generation else { throw CancellationError() }
            }
            return try await self.performDocumentSave(document, generation: generation)
        }
        saveTasks[document.id] = task
        let wrote = try await task.value
        guard persistenceGeneration == generation else { throw CancellationError() }
        guard !document.isDirty else { throw SaveProgress.newerRevisionPending }
        return wrote
    }

    private func performDocumentSave(_ document: EditorDocument, generation: UUID) async throws -> Bool {
        guard !document.hasMutationLease else { throw EditorDocument.DocumentError.mutationInProgress }
        guard !document.isReadOnly else { throw EditorDocument.DocumentError.readOnly }
        let operationID = UUID().uuidString
        let saving = try documentLifecycleDecider.decide(
            state: document.lifecycleState,
            event: .saveStarted(operationID: operationID),
            operationID: operationID
        )
        document.applyLifecycleState(saving.state)
        switch saving.action {
        case .writeToDisk:
            break
        case .none where saving.state.status == .clean || saving.state.status == .saving:
            // A repeated Save after auto-save is successful without another write.
            // An in-flight save retains ownership of its completion and history.
            return false
        case .showConflict:
            throw EditorDocument.DocumentError.externalConflict
        default:
            throw CocoaError(.userCancelled)
        }
        let content = document.text
        let url = document.url
        let locationRevision = document.locationRevision
        let expectedContent = document.expectedDiskContent

        do {
            let result = try await fileOperations.writeDocumentTextAsync(content, to: url, expectedContent: expectedContent)
            guard persistenceGeneration == generation, document.url == url, document.locationRevision == locationRevision else { throw CancellationError() }
            switch result {
            case .saved:
                try completeSave(document, operationID: operationID, savedContent: content)
                guard !document.isDirty else { throw SaveProgress.newerRevisionPending }
                return true
            case .conflict(let content):
                let conflict = try documentLifecycleDecider.decide(state: document.lifecycleState, event: .diskConflict, operationID: operationID)
                document.observeDiskConflict(content)
                document.applyLifecycleState(conflict.state)
                autoSaveTasks.removeValue(forKey: document.id)?.task.cancel()
                onDocumentChanged?(document)
                throw CocoaError(.userCancelled)
            }
        } catch SaveProgress.newerRevisionPending {
            throw SaveProgress.newerRevisionPending
        } catch let saveError {
            guard persistenceGeneration == generation else { throw saveError }
            do {
                let failed = try documentLifecycleDecider.decide(
                    state: document.lifecycleState,
                    event: .saveFailed(operationID: operationID),
                    operationID: operationID
                )
                document.applyLifecycleState(failed.state)
            } catch let recoveryError {
                NSLog(
                    "[document.lifecycle] outcome=failed stage=save-state-recovery operationID=%@ documentID=%@ error=%@",
                    operationID,
                    document.id.uuidString,
                    recoveryError.localizedDescription
                )
            }
            throw saveError
        }
    }

    private func reportSaveFailure(_ document: EditorDocument, error: Error, automatic: Bool = false) {
        let title = automatic
            ? "Could not auto-save \(document.displayName)"
            : "Could not save \(document.displayName)"
        if let notifyFailure {
            notifyFailure(title, error.localizedDescription)
        } else {
            notify?("\(title): \(error.localizedDescription)")
        }
    }

    private func completeSave(_ document: EditorDocument, operationID: String, savedContent: String) throws {
        let completed = try documentLifecycleDecider.decide(
            state: document.lifecycleState,
            event: .saveSucceeded(operationID: operationID),
            operationID: operationID
        )
        document.markSavedWithoutWriting(state: completed.state, savedContent: savedContent)
    }

    private func workspaceRelativePath(for url: URL, root: URL) -> String? {
        let normalizedRoot = root.standardizedFileURL.path
        let normalizedPath = url.standardizedFileURL.path
        guard normalizedPath.hasPrefix(normalizedRoot + "/") else { return nil }
        return String(normalizedPath.dropFirst(normalizedRoot.count + 1))
    }

    private func urlContains(_ parent: URL, child: URL) -> Bool {
        let parentPath = parent.standardizedFileURL.path
        let childPath = child.standardizedFileURL.path
        return childPath == parentPath || childPath.hasPrefix(parentPath + "/")
    }
}
