import Combine
import Foundation
import MacIDEACoreContracts

/// CR and LF are ASCII in UTF-8 and occupy one UTF-16 unit in NSTextView.
struct EditorLineEndingCounts: Equatable, Sendable {
    private(set) var lfOnlyCount = 0
    private(set) var crlfCount = 0
    private(set) var crOnlyCount = 0

    init(lf: Int, crlf: Int, cr: Int) {
        lfOnlyCount = lf
        crlfCount = crlf
        crOnlyCount = cr
    }

    init(_ text: String) {
        var previousWasCR = false
        for byte in text.utf8 {
            if byte == 13 { crOnlyCount += 1 }
            if byte == 10 {
                if previousWasCR {
                    crOnlyCount -= 1
                    crlfCount += 1
                } else { lfOnlyCount += 1 }
            }
            previousWasCR = byte == 13
        }
    }

    func replacing(_ range: NSRange, in source: NSString, with replacement: String) -> Self {
        if range.location == 0 && range.length == source.length { return Self(replacement) }
        // Only adjacent CR/LF units can change the classification across a seam.
        func boundary(at offset: Int) -> String {
            guard offset >= 0, offset < source.length else { return "" }
            switch source.character(at: offset) {
            case 13: return "\r"
            case 10: return "\n"
            default: return ""
            }
        }
        let left = boundary(at: range.location - 1)
        let right = boundary(at: NSMaxRange(range))
        let old = Self(left + source.substring(with: range) + right)
        let new = Self(left + replacement + right)
        var result = self
        result.crlfCount += new.crlfCount - old.crlfCount
        result.lfOnlyCount += new.lfOnlyCount - old.lfOnlyCount
        result.crOnlyCount += new.crOnlyCount - old.crOnlyCount
        return result
    }
}

@MainActor
final class EditorDocument: ObservableObject, Identifiable, @unchecked Sendable {
    struct MutationLease: Hashable, Sendable { fileprivate let id: UUID }
    enum DocumentError: LocalizedError {
        case readOnly
        case externalConflict
        case mutationInProgress

        var errorDescription: String? {
            switch self {
            case .mutationInProgress:
                "A workspace edit is in progress. Try again after it finishes."
            case .readOnly:
                "This document is read-only"
            case .externalConflict:
                "The file changed on disk. Choose Keep Editor Version or Load Disk Version before saving."
            }
        }
    }

    let id = UUID()
    private(set) var url: URL
    let locationDidChange = PassthroughSubject<URL, Never>()
    /// Invalidates asynchronous reads even after a rename away and back.
    private(set) var locationRevision: UInt64 = 0
    private let isProductReadOnly: Bool
    private var isFileSystemWritable: Bool
    @Published private(set) var isReadOnly: Bool {
        didSet { if oldValue != isReadOnly { saveEligibilityChanged.send() } }
    }
    let saveEligibilityChanged = PassthroughSubject<Void, Never>()
    let displayPath: String?
    /// Preview subscribers receive live edits without invalidating the editor hierarchy.
    let textDidChange = PassthroughSubject<Void, Never>()
    private(set) var openingScan: EditorBufferScan?
    private(set) var firstVirtualPage: [VirtualizedDocumentBridge.LineItem]?
    private var storedText: String {
        didSet {
            openingScan = nil
            firstVirtualPage = nil
        }
    }
    var text: String {
        get { storedText }
        set {
            guard !hasMutationLease else { return }
            guard !storedText.utf8.elementsEqual(newValue.utf8) else { return }
            pendingLanguageServerBaseText = nil
            nativeHistoryGeneration &+= 1
            replaceText(newValue, publish: true)
        }
    }
    @Published private(set) var savedText: String
    var tracksIncrementalLanguageServerDelta: Bool = true {
        didSet {
            if !tracksIncrementalLanguageServerDelta, pendingLanguageServerBaseText != nil {
                pendingLanguageServerBaseText = nil
                requiresFullLanguageServerResync = true
            }
        }
    }
    var requiresFullLanguageServerResync: Bool = false
    private var pendingLanguageServerBaseText: String?
    private(set) var nativeHistoryGeneration: UInt64 = 0
    /// Monotonic counter incremented whenever `storedText` mutates so `CodeEditorView`
    /// can skip O(N) full-buffer comparisons on cursor movement or chrome redraws.
    private(set) var bufferRevision: UInt64 = 0
    /// Performance tier (standard, fast-native large file, or Rust virtualized).
    @Published private(set) var documentTier: EditorDocumentTier = .standard
    /// Detected file encoding (defaults to UTF-8; updated on disk reads/reloads).
    @Published private(set) var fileEncoding: EditorFileEncoding = .utf8
    /// Detected dominant line separator for status bar display and save normalization.
    private(set) var lineEndingCounts: EditorLineEndingCounts
    var detectedLineSeparator: EditorLineSeparator {
        if lineEndingCounts.lfOnlyCount == 0 && lineEndingCounts.crlfCount == 0 {
            return EditorEncodingRuntime.shared.defaultLineSeparator == .crlf ? .crlf : .lf
        }
        return lineEndingCounts.crlfCount > lineEndingCounts.lfOnlyCount ? .crlf : .lf
    }
    private var ownedVirtualHandle: UInt64?
    private(set) var lifecycleState: DocumentLifecycleState {
        didSet {
            if oldValue.hasUnpersistedText != lifecycleState.hasUnpersistedText { saveEligibilityChanged.send() }
        }
    }
    private(set) var lastKnownModificationDate: Date?
    private var activeMutationLease: MutationLease?
    private(set) var acknowledgedDiskContent: String?
    private(set) var hasAcknowledgedDiskContent = false
    private(set) var externalDiskContent: String?
    private(set) var hasObservedDiskConflict = false
    var expectedDiskContent: String? { hasAcknowledgedDiskContent ? acknowledgedDiskContent : savedText }
    var externalFileMissing: Bool { hasObservedDiskConflict && externalDiskContent == nil }

    func observeDiskConflict(_ content: String?) {
        objectWillChange.send()
        externalDiskContent = content
        hasObservedDiskConflict = true
    }

    func acknowledgeObservedDiskContent() {
        guard hasObservedDiskConflict else { return }
        acknowledgedDiskContent = externalDiskContent
        hasAcknowledgedDiskContent = true
        hasObservedDiskConflict = false
    }


    init(
        url: URL,
        text: String,
        modificationDate: Date?,
        isReadOnly: Bool = false,
        isFileWritable: Bool = true,
        displayPath: String? = nil,
        tier: EditorDocumentTier? = nil,
        fileEncoding: EditorFileEncoding = .utf8,
        openingScan: EditorBufferScan? = nil,
        firstVirtualPage: [VirtualizedDocumentBridge.LineItem]? = nil
    ) {
        self.url = url
        self.isProductReadOnly = isReadOnly
        self.isFileSystemWritable = isFileWritable
        let resolvedTier = tier ?? EditorDocumentTier.classify(text: text)
        self.documentTier = resolvedTier
        self.fileEncoding = fileEncoding
        self.ownedVirtualHandle = resolvedTier.virtualHandle
        self.isReadOnly = isReadOnly || !isFileWritable || resolvedTier.isVirtualized
        self.displayPath = displayPath
        self.openingScan = openingScan
        self.firstVirtualPage = firstVirtualPage
        self.lineEndingCounts = openingScan?.endings ?? EditorLineEndingCounts(text)
        self.storedText = text
        self.savedText = text
        self.lifecycleState = .clean(revision: 0)
        self.lastKnownModificationDate = modificationDate
    }

    deinit {
        if let handle = ownedVirtualHandle, handle != 0 {
            VirtualizedDocumentBridge.close(handle: handle)
        }
    }

    func updateFileSystemWritable(_ isWritable: Bool) {
        isFileSystemWritable = isWritable
        let next = isProductReadOnly || !isWritable || documentTier.isVirtualized
        guard isReadOnly != next else { return }
        isReadOnly = next
    }

    var displayName: String {
        displayPath?.split(separator: "/").last.map(String.init) ?? url.lastPathComponent
    }

    var isDirty: Bool { lifecycleState.hasUnpersistedText }
    var hasExternalConflict: Bool { lifecycleState.status == .conflict }

    /// Reserves this buffer for a coordinated multi-file edit. Callers must
    /// release the exact token; a second lease is rejected deterministically.
    func acquireMutationLease() -> MutationLease? {
        // A native write owns its captured bytes until completion. Workspace
        // transactions must not overlap that write or its disk reconciliation.
        guard lifecycleState.status != .saving else { return nil }
        return acquireSynchronousBufferMutationLease()
    }

    /// Reserves live buffers for a synchronous, no-I/O editor action. Release
    /// before yielding the main actor. An in-flight save still owns its captured
    /// bytes, exactly as when native typing or Undo advances the live revision.
    func acquireSynchronousBufferMutationLease() -> MutationLease? {
        guard !isReadOnly, activeMutationLease == nil else { return nil }
        let lease = MutationLease(id: UUID())
        activeMutationLease = lease
        return lease
    }

    func releaseMutationLease(_ lease: MutationLease) {
        guard activeMutationLease == lease else { return }
        activeMutationLease = nil
    }

    var hasMutationLease: Bool { activeMutationLease != nil }

    func commitMutationText(_ text: String, lease: MutationLease) {
        guard activeMutationLease == lease else { return }
        pendingLanguageServerBaseText = nil
        replaceText(text, publish: true)
    }

    /// Replays one validated native editor history entry directly into the
    /// live buffer. A save already in flight owns its captured snapshot, so a
    /// synchronous Undo/Redo may advance the current revision without taking
    /// the multi-file mutation lease or changing the native-history generation.
    @discardableResult
    func applyNativeHistoryText(_ text: String) -> Bool {
        guard !isReadOnly, !hasMutationLease else { return false }
        pendingLanguageServerBaseText = nil
        replaceText(text, publish: true)
        return true
    }

    /// Keep the live NSTextView buffer in sync without waking SwiftUI on every
    /// already-dirty keystroke. The first edit still publishes so the tab dirty
    /// mark can appear.
    func applyLiveEditorText(_ newText: String) {
        guard !isReadOnly, !hasMutationLease else { return }
        pendingLanguageServerBaseText = nil
        applyLiveEditorSnapshot(newText)
    }

    private func applyLiveEditorSnapshot(_ newText: String, counts: EditorLineEndingCounts? = nil) {
        let remainsUnpersisted = lifecycleState.status == .saving
            || lifecycleState.status == .conflict
            || !newText.utf8.elementsEqual(savedText.utf8)
        replaceText(newText, publish: isDirty != remainsUnpersisted, counts: counts)
    }

    /// Applies the editor's latest change without asking the NSTextView for a
    /// full document snapshot. The editor and document model stay in lockstep
    /// through the same UTF-16 range used by NSTextView.
    @discardableResult
    func applyLiveEditorEdit(replacedRange: NSRange, replacement: String) -> Bool {
        guard !isReadOnly, !hasMutationLease else { return false }
        let source = storedText as NSString
        guard replacedRange.location != NSNotFound,
              replacedRange.location >= 0,
              replacedRange.length >= 0,
              replacedRange.location <= source.length,
              replacedRange.length <= source.length - replacedRange.location else {
            return false
        }
        func splitsSurrogate(_ offset: Int) -> Bool {
            offset > 0 && offset < source.length && (0xDC00...0xDFFF).contains(source.character(at: offset))
        }
        guard !splitsSurrogate(replacedRange.location), !splitsSurrogate(NSMaxRange(replacedRange)) else { return false }
        if !tracksIncrementalLanguageServerDelta {
            requiresFullLanguageServerResync = true
        } else if !requiresFullLanguageServerResync, pendingLanguageServerBaseText == nil {
            pendingLanguageServerBaseText = storedText
        }
        let nextText = source.replacingCharacters(in: replacedRange, with: replacement)
        applyLiveEditorSnapshot(nextText, counts: lineEndingCounts.replacing(replacedRange, in: source, with: replacement))
        return true
    }

    /// The Rust batch contract uses ranges in one pre-change snapshot. Merge
    /// sequential keystrokes into one replacement, rather than forwarding
    /// coordinates from several different document revisions.
    func takePendingLanguageServerChanges() -> [LanguageServerDocumentChange] {
        guard let base = pendingLanguageServerBaseText else { return [] }
        pendingLanguageServerBaseText = nil
        let source = base as NSString
        let target = storedText as NSString
        var start = 0
        let commonLength = min(source.length, target.length)
        while start < commonLength, source.character(at: start) == target.character(at: start) {
            start += 1
        }
        if start == source.length && start == target.length { return [] }
        // A shared UTF-16 prefix/suffix may end inside an emoji surrogate pair.
        if start > 0, (0xD800...0xDBFF).contains(source.character(at: start - 1)) { start -= 1 }
        var suffix = 0
        while suffix < source.length - start, suffix < target.length - start,
              source.character(at: source.length - suffix - 1) == target.character(at: target.length - suffix - 1) {
            suffix += 1
        }
        if suffix > 0, (0xDC00...0xDFFF).contains(source.character(at: source.length - suffix)) { suffix -= 1 }
        return [LanguageServerDocumentChange(
            start: Self.position(at: start, in: source),
            end: Self.position(at: source.length - suffix, in: source),
            text: target.substring(with: NSRange(location: start, length: target.length - suffix - start))
        )]
    }

    /// A successful full synchronization covers earlier native deltas only
    /// when the server's accepted bytes still equal the live buffer.
    func acknowledgeLanguageServerSnapshot(_ acceptedText: String) {
        guard storedText.utf8.elementsEqual(acceptedText.utf8) else { return }
        pendingLanguageServerBaseText = nil
    }

    private static func position(
        at offset: Int,
        in source: NSString
    ) -> LanguageServerDocumentPosition {
        let safeOffset = min(max(offset, 0), source.length)
        var line = 0
        var lineStart = 0
        var index = 0
        // LSP counts CR, LF and CRLF as line separators, including native CRLF documents.
        while index < safeOffset {
            let unit = source.character(at: index)
            index += 1
            if unit == 13 {
                if index < safeOffset, source.character(at: index) == 10 { index += 1 }
                line += 1
                lineStart = index
            } else if unit == 10 {
                line += 1
                lineStart = index
            }
        }
        return LanguageServerDocumentPosition(line: line, utf16Column: safeOffset - lineStart)
    }

    private func replaceText(_ newText: String, publish: Bool, counts: EditorLineEndingCounts? = nil) {
        // Canonically equivalent Unicode strings can still be different file
        // bytes. Document revision and dirty state must track the actual buffer.
        guard !storedText.utf8.elementsEqual(newText.utf8) else { return }
        let nextRevision = lifecycleState.revision + 1
        let nextLifecycle: DocumentLifecycleState
        switch lifecycleState.status {
        case .saving, .conflict:
            nextLifecycle = DocumentLifecycleState(
                status: lifecycleState.status,
                revision: nextRevision,
                savedRevision: lifecycleState.savedRevision,
                saveRevision: lifecycleState.saveRevision,
                operationId: lifecycleState.operationId
            )
        case .clean, .dirty:
            if newText.utf8.elementsEqual(savedText.utf8) {
                nextLifecycle = .clean(revision: nextRevision)
            } else {
                nextLifecycle = .dirty(
                    revision: nextRevision,
                    savedRevision: lifecycleState.savedRevision ?? lifecycleState.revision
                )
            }
        }
        if publish {
            objectWillChange.send()
        }
        lineEndingCounts = counts ?? EditorLineEndingCounts(newText)
        storedText = newText
        bufferRevision &+= 1
        lifecycleState = nextLifecycle
        reclassifyNativeTierIfNeeded(for: newText, forceScan: publish)
        textDidChange.send()
    }

    private func reclassifyNativeTierIfNeeded(for text: String, forceScan: Bool) {
        guard !documentTier.isVirtualized else { return }
        let byteCount = text.utf8.count
        if !forceScan {
            // Avoid O(N) full-buffer scanning on every live keystroke inside an
            // already large buffer (> 2 MiB): keep fast-native byteCount updated in O(1).
            if byteCount > EditorDocumentTier.fastNativeByteThreshold {
                if case let .fastNative(_, lines, maxLen) = documentTier {
                    documentTier = .fastNative(
                        byteCount: byteCount,
                        lineCount: lines,
                        maxLineLength: maxLen
                    )
                    return
                }
            } else if documentTier == .standard && byteCount < 4_096 {
                // Under 4 KiB cannot exceed 2 MiB, 50,000 lines, or 4,096 chars/line.
                return
            }
        }
        let nextTier = EditorDocumentTier.classify(text: text)
        if nextTier != documentTier {
            documentTier = nextTier
        }
    }

    func save() throws {
        guard !hasMutationLease, lifecycleState.status != .saving else { throw DocumentError.mutationInProgress }
        guard !hasExternalConflict else { throw DocumentError.externalConflict }
        guard !isReadOnly else { throw DocumentError.readOnly }
        let targetEncoding = fileEncoding
        guard let encoded = EditorFileEncoding.encode(text, encoding: targetEncoding) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try encoded.write(to: url, options: .atomic)
        markSavedWithoutWriting()
    }

    func reloadFromDisk() throws {
        guard !hasMutationLease else { throw DocumentError.mutationInProgress }
        if documentTier.isVirtualized {
            let info = try VirtualizedDocumentBridge.open(path: url.path).get()
            if info.byteLength > UInt64(EditorDocumentTier.virtualizedThresholdBytes) {
                replaceVirtualizedHandle(openInfo: info)
                return
            }
            VirtualizedDocumentBridge.close(handle: info.handle)
        }
        let bytes = try Data(contentsOf: url)
        let fallbackEncoding = bytes.isEmpty
            ? EditorEncodingRuntime.shared.effectiveNewFileEncoding
            : EditorEncodingRuntime.shared.defaultEncoding
        guard let decoded = EditorFileEncoding.decode(
            bytes,
            fallback: fallbackEncoding
        ) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        fileEncoding = decoded.encoding
        replaceWithDiskContent(decoded.text)
    }

    /// Replaces the backing Rust virtualized handle after an external disk change
    /// (including atomic-save inode swaps) so `VirtualizedCodeView` never shows stale mmap bytes.
    func replaceVirtualizedHandle(openInfo: VirtualizedDocumentBridge.OpenInfo) {
        guard !hasMutationLease else {
            VirtualizedDocumentBridge.close(handle: openInfo.handle)
            return
        }
        let previousHandle = ownedVirtualHandle
        pendingLanguageServerBaseText = nil
        nativeHistoryGeneration &+= 1
        lineEndingCounts = EditorLineEndingCounts("")
        storedText = ""
        savedText = ""
        ownedVirtualHandle = openInfo.handle
        documentTier = .virtualized(
            handle: openInfo.handle,
            byteCount: Int64(openInfo.byteLength),
            lineCount: Int(openInfo.lineCount)
        )
        isReadOnly = true
        bufferRevision &+= 1
        hasAcknowledgedDiskContent = false
        hasObservedDiskConflict = false
        lifecycleState = .clean(revision: lifecycleState.revision + 1)
        lastKnownModificationDate = Self.modificationDate(for: url)
        if let previousHandle, previousHandle != 0, previousHandle != openInfo.handle {
            VirtualizedDocumentBridge.close(handle: previousHandle)
        }
        textDidChange.send()
    }

    func replaceWithDiskContent(_ contents: String) {
        guard !hasMutationLease else { return }
        if let previousHandle = ownedVirtualHandle, previousHandle != 0 {
            if contents.isEmpty || contents.utf8.count > EditorDocumentTier.virtualizedThresholdBytes,
               case let .success(info) = VirtualizedDocumentBridge.open(path: url.path),
               !info.isBinary {
                replaceVirtualizedHandle(openInfo: info)
                return
            }
            // File shrank into native text range (or caller provided full native text):
            // release the stale mmap handle and reclassify into native tier.
            VirtualizedDocumentBridge.close(handle: previousHandle)
            ownedVirtualHandle = nil
        }
        pendingLanguageServerBaseText = nil
        nativeHistoryGeneration &+= 1
        lineEndingCounts = EditorLineEndingCounts(contents)
        storedText = contents
        bufferRevision &+= 1
        savedText = contents
        hasAcknowledgedDiskContent = false
        hasObservedDiskConflict = false
        lifecycleState = .clean(revision: lifecycleState.revision + 1)
        lastKnownModificationDate = Self.modificationDate(for: url)
        let nextTier = EditorDocumentTier.classify(text: contents)
        if documentTier != nextTier {
            documentTier = nextTier
        }
        let nextReadOnly = isProductReadOnly || !isFileSystemWritable || nextTier.isVirtualized
        if isReadOnly != nextReadOnly {
            isReadOnly = nextReadOnly
        }
        textDidChange.send()
    }

    func keepEditorVersion() {
        acknowledgeExternalModification()
        lifecycleState = .dirty(
            revision: lifecycleState.revision,
            savedRevision: lifecycleState.savedRevision ?? 0
        )
        objectWillChange.send()
    }

    func acknowledgeExternalModification() {
        lastKnownModificationDate = Self.modificationDate(for: url)
    }

    func hasPossibleExternalChange() -> Bool {
        let currentDate = Self.modificationDate(for: url)
        return currentDate != lastKnownModificationDate
    }

    func applyLifecycleState(_ state: DocumentLifecycleState) {
        let statusChanged = lifecycleState.status != state.status
        if statusChanged {
            objectWillChange.send()
        }
        lifecycleState = state
    }

    func markSavedWithoutWriting(state: DocumentLifecycleState? = nil, savedContent: String? = nil) {
        savedText = savedContent ?? text
        hasAcknowledgedDiskContent = false
        hasObservedDiskConflict = false
        lifecycleState = state ?? .clean(revision: lifecycleState.revision)
        lastKnownModificationDate = Self.modificationDate(for: url)
    }

    func relocate(to newURL: URL) {
        pendingLanguageServerBaseText = nil
        objectWillChange.send()
        let destination = newURL.standardizedFileURL
        if url != destination {
            locationRevision &+= 1
            url = destination
            locationDidChange.send(destination)
        }
        lastKnownModificationDate = Self.modificationDate(for: newURL)
    }

    static func modificationDate(for url: URL) -> Date? {
        // URL caches resource values. Reusing the open document's URL after an
        // atomic replacement must query the current file, not its cached mtime.
        var currentURL = url
        currentURL.removeCachedResourceValue(forKey: .contentModificationDateKey)
        return try? currentURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
