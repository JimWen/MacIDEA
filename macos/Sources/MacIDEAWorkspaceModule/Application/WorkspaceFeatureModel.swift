import Combine
import Foundation
import MacIDEACoreContracts

package enum WorkspaceRebuildResult: Sendable {
    case loaded(WorkspaceSnapshot)
    case unavailable
    case stale
}

/// Owns the workspace snapshot and delegates scanning and text reads to Core.
@MainActor
package final class WorkspaceFeatureModel: ObservableObject {
    package private(set) var projectFilePathSet = Set<String>()
    package private(set) var hasJavaSourceFiles = false
    private var canonicalRootPath: String?
    private var treeURLsByPath: [String: URL] = [:]

    package func matchingTreeURL(for url: URL) -> URL? {
        guard let canonicalRootPath else { return nil }
        return ProjectTreeLocator.matchingURL(for: url, canonicalRootPath: canonicalRootPath, treeURLsByPath: treeURLsByPath)
    }

    package private(set) var workspaceGeneration = 0
    package private(set) var appliedSnapshot: WorkspaceSnapshot?
    package private(set) var rootNodeVersion: UInt64 = 0
    @Published package private(set) var rootNode: FileNode? {
        didSet { rootNodeVersion &+= 1 }
    }
    @Published package private(set) var projectFiles: [URL] = []
    @Published package private(set) var isLoadingWorkspace = false
    @Published package private(set) var isRefreshingWorkspace = false
    @Published package private(set) var loadErrorMessage: String?
    @Published package private(set) var directoryMarks: [String: WorkspaceDirectoryMark] = [:]
    @Published package var projectItemEditRequest: ProjectItemEditRequest?
    @Published package var pendingProjectItemDeletion: ProjectItemDeletionRequest?
    @Published package private(set) var itemClipboard: ProjectItemClipboard?
    @Published package private(set) var isPerformingProjectItemOperation = false
    package private(set) var gitOperationFreezeDepth = 0

    private let operations: any WorkspaceOperations
    private let fileOperations: any WorkspaceFileOperations
    private let gitWatchContextProvider: any GitWatchContextProviding
    private let directoryWatcherFactory: any DirectoryWatcherFactory
    private let workspaceSessionStore: any WorkspaceSessionStoring
    private let directoryMarkStore: any WorkspaceDirectoryMarkStoring
    private let directoryMarkPersistence: WorkspaceDirectoryMarkPersistence
    private var workspaceURL: URL?
    private var visibilityRules = FileVisibilityRules.default
    private var directoryMarkRevision = 0
    private var watchConfiguration: DirectoryWatchConfiguration?
    private var watcherGeneration: UInt64 = 0
    private var directoryWatcher: (any DirectoryChangeSource)?
    private var refreshTask: Task<Void, Never>?
    private var gitRefreshTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var visibilityRulesRefreshTask: Task<Void, Never>?
    private var pendingExternalPaths: Set<String> = []
    private var pendingGitRefresh = false
    private var pendingFullRescan = false
    private var pendingWatchRootsChanged = false
    private var isGitRefreshRunning = false
    private var externalRefreshGeneration = 0
    private var gitRefreshGeneration = 0
    private var workspaceSessionPersistenceTask: Task<Void, Never>?
    private var hasRestoredWorkspaceSession = false

    private var documentsProvider: (@MainActor () -> [WorkspaceDocumentState])?
    private var activeDocumentProvider: (@MainActor () -> WorkspaceDocumentState?)?
    private var selectedSidebarProvider: (@MainActor () -> String)?
    private var setSelectedSidebar: (@MainActor (String) -> Void)?
    private var restoreSession: (@MainActor (WorkspaceSession, [URL]) async -> Void)?
    private var openFile: (@MainActor (URL) -> Void)?
    private var notify: (@MainActor (String) -> Void)?
    private var recordHistory: (@MainActor (URL, LocalHistoryReason) async -> Void)?
    private var relocateHistory: (@MainActor (URL, URL) async -> Void)?
    private var relocateOpenDocuments: (@MainActor (URL, URL) -> Void)?
    private var closeDocuments: (@MainActor (URL) -> Void)?
    private var processExternalChanges: (@MainActor ([URL]) -> Bool)?
    private var notifyWorkspaceFileChanges: (@MainActor ([WorkspaceFileChange]) -> Void)?
    private var reloadProjectServices: (@MainActor () async -> Void)?
    private var refreshGit: (@MainActor () async -> Void)?
    private var updateHistoryVisibilityRules: (@MainActor (FileVisibilityRules) async -> Void)?
    private var onSnapshotLoaded: (@MainActor (WorkspaceSnapshot, Bool) async -> Void)?
    private var warmSearchIndex: (@MainActor (URL, FileVisibilityRules) -> Void)?
    private var updateSearchIndex: (@MainActor (URL, [String], FileVisibilityRules) async -> Void)?
    private var invalidateSearchIndex: (@MainActor (URL, FileVisibilityRules) -> Void)?

    package init(
        operations: any WorkspaceOperations,
        fileOperations: any WorkspaceFileOperations,
        gitWatchContextProvider: any GitWatchContextProviding,
        directoryWatcherFactory: any DirectoryWatcherFactory,
        workspaceSessionStore: any WorkspaceSessionStoring,
        directoryMarkStore: any WorkspaceDirectoryMarkStoring = EmptyWorkspaceDirectoryMarkStore()
    ) {
        self.operations = operations
        self.fileOperations = fileOperations
        self.gitWatchContextProvider = gitWatchContextProvider
        self.directoryWatcherFactory = directoryWatcherFactory
        self.workspaceSessionStore = workspaceSessionStore
        self.directoryMarkStore = directoryMarkStore
        self.directoryMarkPersistence = WorkspaceDirectoryMarkPersistence(store: directoryMarkStore)
    }

    package func configureProjection(
        documentsProvider: @escaping @MainActor () -> [WorkspaceDocumentState],
        activeDocumentProvider: @escaping @MainActor () -> WorkspaceDocumentState?,
        selectedSidebarProvider: @escaping @MainActor () -> String,
        setSelectedSidebar: @escaping @MainActor (String) -> Void,
        restoreSession: @escaping @MainActor (WorkspaceSession, [URL]) async -> Void,
        openFile: @escaping @MainActor (URL) -> Void,
        notify: @escaping @MainActor (String) -> Void,
        recordHistory: @escaping @MainActor (URL, LocalHistoryReason) async -> Void,
        relocateHistory: @escaping @MainActor (URL, URL) async -> Void,
        relocateOpenDocuments: @escaping @MainActor (URL, URL) -> Void,
        closeDocuments: @escaping @MainActor (URL) -> Void,
        processExternalChanges: @escaping @MainActor ([URL]) -> Bool,
        notifyWorkspaceFileChanges: @escaping @MainActor ([WorkspaceFileChange]) -> Void = { _ in },
        reloadProjectServices: @escaping @MainActor () async -> Void,
        refreshGit: @escaping @MainActor () async -> Void,
        updateHistoryVisibilityRules: @escaping @MainActor (FileVisibilityRules) async -> Void,
        onSnapshotLoaded: @escaping @MainActor (WorkspaceSnapshot, Bool) async -> Void,
        warmSearchIndex: @escaping @MainActor (URL, FileVisibilityRules) -> Void,
        updateSearchIndex: @escaping @MainActor (URL, [String], FileVisibilityRules) async -> Void,
        invalidateSearchIndex: @escaping @MainActor (URL, FileVisibilityRules) -> Void
    ) {
        self.documentsProvider = documentsProvider
        self.activeDocumentProvider = activeDocumentProvider
        self.selectedSidebarProvider = selectedSidebarProvider
        self.setSelectedSidebar = setSelectedSidebar
        self.restoreSession = restoreSession
        self.openFile = openFile
        self.notify = notify
        self.recordHistory = recordHistory
        self.relocateHistory = relocateHistory
        self.relocateOpenDocuments = relocateOpenDocuments
        self.closeDocuments = closeDocuments
        self.processExternalChanges = processExternalChanges
        self.notifyWorkspaceFileChanges = notifyWorkspaceFileChanges
        self.reloadProjectServices = reloadProjectServices
        self.refreshGit = refreshGit
        self.updateHistoryVisibilityRules = updateHistoryVisibilityRules
        self.onSnapshotLoaded = onSnapshotLoaded
        self.warmSearchIndex = warmSearchIndex
        self.updateSearchIndex = updateSearchIndex
        self.invalidateSearchIndex = invalidateSearchIndex
    }

    package var hasSnapshot: Bool {
        rootNode != nil || !projectFiles.isEmpty
    }

    package var hasActiveModuleResources: Bool {
        directoryWatcher != nil
            || refreshTask != nil
            || gitRefreshTask != nil
            || recoveryTask != nil
            || visibilityRulesRefreshTask != nil
            || workspaceSessionPersistenceTask != nil
    }

    package func prepareForModuleRelease() {
        watcherGeneration &+= 1
        directoryWatcher?.stop()
        directoryWatcher = nil
        watchConfiguration = nil
        refreshTask?.cancel()
        refreshTask = nil
        gitRefreshTask?.cancel()
        gitRefreshTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        visibilityRulesRefreshTask?.cancel()
        visibilityRulesRefreshTask = nil
        workspaceSessionPersistenceTask?.cancel()
        workspaceSessionPersistenceTask = nil
        pendingExternalPaths.removeAll()
        pendingGitRefresh = false
        pendingFullRescan = false
        pendingWatchRootsChanged = false
        isGitRefreshRunning = false
        externalRefreshGeneration += 1
        gitRefreshGeneration += 1
        gitOperationFreezeDepth = 0
    }

    package func reset() {
        workspaceGeneration &+= 1
        directoryMarkRevision &+= 1
        if let workspaceURL {
            scheduleSearchIndexInvalidation(at: workspaceURL, rules: visibilityRules)
        }
        watcherGeneration &+= 1
        directoryWatcher?.stop()
        directoryWatcher = nil
        watchConfiguration = nil
        refreshTask?.cancel()
        gitRefreshTask?.cancel()
        recoveryTask?.cancel()
        visibilityRulesRefreshTask?.cancel()
        workspaceSessionPersistenceTask?.cancel()
        pendingExternalPaths.removeAll()
        pendingGitRefresh = false
        pendingFullRescan = false
        pendingWatchRootsChanged = false
        isGitRefreshRunning = false
        externalRefreshGeneration += 1
        gitRefreshGeneration += 1
        gitOperationFreezeDepth = 0
        canonicalRootPath = nil
        workspaceURL = nil
        hasRestoredWorkspaceSession = false
        rootNode = nil
        directoryMarks = [:]
        projectFiles = []
        projectFilePathSet.removeAll()
        treeURLsByPath.removeAll()
        hasJavaSourceFiles = false
        appliedSnapshot = nil
        isLoadingWorkspace = false
        isRefreshingWorkspace = false
        loadErrorMessage = nil
        projectItemEditRequest = nil
        pendingProjectItemDeletion = nil
        itemClipboard = nil
        isPerformingProjectItemOperation = false
    }

    deinit {
        directoryWatcher?.stop()
        refreshTask?.cancel()
        gitRefreshTask?.cancel()
        recoveryTask?.cancel()
        visibilityRulesRefreshTask?.cancel()
        workspaceSessionPersistenceTask?.cancel()
    }

    package func beginWorkspace(at url: URL, visibilityRules: FileVisibilityRules) {
        workspaceGeneration &+= 1
        directoryMarkRevision &+= 1
        workspaceURL = url.standardizedFileURL
        canonicalRootPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        do {
            directoryMarks = try directoryMarkStore.loadDirectoryMarks(for: url)
        } catch {
            directoryMarks = [:]
            notify?("Could not read directory marks: \(error.localizedDescription)")
        }
        self.visibilityRules = visibilityRules
        hasRestoredWorkspaceSession = false
        pendingExternalPaths.removeAll()
        pendingGitRefresh = false
        pendingFullRescan = false
        pendingWatchRootsChanged = false
        externalRefreshGeneration += 1
        gitRefreshGeneration += 1
        startWatching(
            DirectoryWatchConfiguration(workspaceRoot: url, gitContext: nil),
            visibilityRules: visibilityRules
        )
    }

    /// Temporarily prevents FSEvents callbacks from making the workspace observe
    /// Git's intermediate index/worktree states. Nested calls are supported so a
    /// high-level workflow can contain several Git commands safely.
    package func beginGitOperationFreeze() {
        gitOperationFreezeDepth += 1
        refreshTask?.cancel()
        refreshTask = nil
        gitRefreshTask?.cancel()
        gitRefreshTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        externalRefreshGeneration += 1
        gitRefreshGeneration += 1
    }

    /// Flushes accumulated workspace and Git events after the outermost Git operation.
    package func endGitOperationFreeze() async {
        guard gitOperationFreezeDepth > 0 else { return }
        gitOperationFreezeDepth -= 1
        guard gitOperationFreezeDepth == 0, let workspaceURL else { return }

        if pendingWatchRootsChanged || pendingFullRescan {
            await applyPendingRecovery(at: workspaceURL)
            return
        }
        if !pendingExternalPaths.isEmpty {
            let changedPaths = Array(pendingExternalPaths)
            pendingExternalPaths.removeAll()
            externalRefreshGeneration += 1
            await applyExternalRefresh(changedPaths, at: workspaceURL)
            return
        }
        if pendingGitRefresh {
            await drainGitRefreshes()
        }
    }

    package func rebuild(
        at workspaceURL: URL,
        rules: FileVisibilityRules,
        isCurrent: @escaping @MainActor () -> Bool
    ) async -> WorkspaceRebuildResult {
        let isInitialLoad = !hasSnapshot
        if isInitialLoad {
            isLoadingWorkspace = true
            loadErrorMessage = nil
        } else {
            isRefreshingWorkspace = true
        }

        let operations = self.operations
        let snapshot = await Task.detached(priority: .userInitiated) {
            let physicalRoot = workspaceURL.resolvingSymlinksInPath().standardizedFileURL.path
            return operations.snapshot(at: workspaceURL, visibilityRules: rules, canonicalRootPath: physicalRoot)
        }.value

        guard isCurrent() else {
            if isInitialLoad {
                isLoadingWorkspace = false
            } else {
                isRefreshingWorkspace = false
            }
            return .stale
        }
        guard let snapshot else {
            if isInitialLoad {
                isLoadingWorkspace = false
            } else {
                isRefreshingWorkspace = false
            }
            if isInitialLoad {
                loadErrorMessage = "Could not read the project folder. Check that it still exists and that MacIDEA has permission to access it."
            }
            return .unavailable
        }
        loadErrorMessage = nil
        rootNode = snapshot.root
        projectFiles = snapshot.files
        canonicalRootPath = snapshot.canonicalRootPath
        projectFilePathSet = snapshot.projectFilePathSet
        treeURLsByPath = snapshot.treeURLsByPath
        hasJavaSourceFiles = snapshot.hasJavaSourceFiles
        appliedSnapshot = snapshot
        scheduleSearchIndexWarm(at: workspaceURL, rules: rules)

        // The tree is usable as soon as the shared snapshot is ready. Service
        // preparation below may involve Git, Java, and local history work.
        if isInitialLoad {
            isLoadingWorkspace = false
        } else {
            isRefreshingWorkspace = false
        }

        if !hasRestoredWorkspaceSession {
            if let restoreSession, let session = workspaceSessionStore.load(for: workspaceURL) {
                await restoreSession(session, snapshot.files)
            }
            guard isCurrent() else { return .stale }
            hasRestoredWorkspaceSession = true
        }
        guard isCurrent() else { return .stale }
        if await updateWatchConfiguration() {
            // The alias moved during the scan. Queue another pass against the new watch root.
            pendingFullRescan = true
        }
        guard isCurrent() else { return .stale }
        await onSnapshotLoaded?(snapshot, isInitialLoad)
        guard isCurrent() else { return .stale }
        await requestGitRefreshNow()
        if pendingFullRescan || pendingWatchRootsChanged {
            scheduleRecovery()
        }
        return .loaded(snapshot)
    }

    package func refreshCurrent() async {
        guard workspaceURL != nil, !isLoadingWorkspace, !isRefreshingWorkspace else { return }
        refreshTask?.cancel()
        pendingExternalPaths.removeAll()
        externalRefreshGeneration += 1
        await refreshCurrentSnapshot()
    }

    /// Watcher-driven refreshes must not cancel the task that is applying their
    /// batch: cancellation would also abort Git context discovery during rebuild.
    private func refreshCurrentSnapshot() async {
        guard let workspaceURL, !isLoadingWorkspace, !isRefreshingWorkspace else { return }
        let generation = workspaceGeneration
        _ = await rebuild(
            at: workspaceURL,
            rules: visibilityRules,
            isCurrent: { [weak self] in
                self?.workspaceURL == workspaceURL && self?.workspaceGeneration == generation
            }
        )
    }

    package func markDirectory(_ url: URL, as mark: WorkspaceDirectoryMark) async {
        guard !isPerformingProjectItemOperation,
              let workspaceURL,
              let relativePath = Self.relativePath(for: url, in: workspaceURL) else { return }
        let workspaceGeneration = self.workspaceGeneration
        let previousMarks = directoryMarks
        var updatedMarks = directoryMarks
        updatedMarks[relativePath] = mark
        guard updatedMarks != previousMarks else { return }

        directoryMarkRevision &+= 1
        let revision = directoryMarkRevision
        directoryMarks = updatedMarks

        let saveError = await directoryMarkPersistence.save(updatedMarks, for: workspaceURL)
        guard self.workspaceURL == workspaceURL,
              self.workspaceGeneration == workspaceGeneration else { return }
        if let saveError {
            if directoryMarkRevision == revision {
                directoryMarks = previousMarks
            }
            notify?("Could not update directory mark: \(saveError)")
        }
    }

    private static func relativePath(for url: URL, in workspaceURL: URL) -> String? {
        let rootPath = workspaceURL.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        if targetPath == rootPath { return "." }
        guard targetPath.hasPrefix(rootPath + "/") else { return nil }
        return String(targetPath.dropFirst(rootPath.count + 1))
    }

    package func startWatchingCurrent() {
        guard let workspaceURL else { return }
        startWatching(
            watchConfiguration ?? DirectoryWatchConfiguration(workspaceRoot: workspaceURL, gitContext: nil),
            visibilityRules: visibilityRules
        )
    }

    package func resumeObservationAfterActivation() async {
        guard let workspaceURL, !Task.isCancelled else { return }
        let generation = workspaceGeneration
        let rootMoved = await updateWatchConfiguration(forceRebuild: true)
        guard workspaceGeneration == generation, !Task.isCancelled else { return }
        if rootMoved {
            pendingFullRescan = true
            await applyPendingRecovery(at: workspaceURL)
        } else {
            await requestGitRefreshNow()
        }
    }

    package func contains(_ url: URL) -> Bool {
        isWorkspaceURL(url)
    }

    package func fileExists(at url: URL) -> Bool {
        fileOperations.fileExists(at: url)
    }

    package func updateVisibilityRules(_ rules: FileVisibilityRules) {
        visibilityRulesRefreshTask?.cancel()
        refreshTask?.cancel()
        guard let workspaceURL else { return }
        visibilityRules = rules
        visibilityRulesRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while self.isLoadingWorkspace, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, self.workspaceURL == workspaceURL else { return }
            await self.updateHistoryVisibilityRules?(rules)
            _ = await self.rebuild(
                at: workspaceURL,
                rules: rules,
                isCurrent: { [weak self] in self?.workspaceURL == workspaceURL }
            )
        }
    }

    package func persistWorkspaceSession(for explicitWorkspaceURL: URL? = nil) {
        guard let targetURL = explicitWorkspaceURL ?? workspaceURL,
              let documentsProvider,
              let activeDocumentProvider,
              let selectedSidebarProvider else { return }
        workspaceSessionStore.save(
            WorkspaceSession(
                openPaths: documentsProvider()
                    .filter { $0.url.isFileURL }
                    .map { $0.url.standardizedFileURL.path },
                activePath: activeDocumentProvider().flatMap {
                    $0.url.isFileURL ? $0.url.standardizedFileURL.path : nil
                },
                selectedSidebar: selectedSidebarProvider()
            ),
            for: targetURL
        )
    }

    package func scheduleWorkspaceSessionPersistence() {
        workspaceSessionPersistenceTask?.cancel()
        workspaceSessionPersistenceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.persistWorkspaceSession()
        }
    }

    package func requestCreateFile(in directory: URL, template: ProjectFileTemplate = .plain) {
        let targetDirectory = fileOperations.isDirectory(at: directory)
            ? directory
            : directory.deletingLastPathComponent()
        guard !isPerformingProjectItemOperation, isWorkspaceURL(targetDirectory) else { return }
        projectItemEditRequest = ProjectItemEditRequest(
            kind: .createFile,
            targetURL: targetDirectory,
            template: template
        )
    }

    package func requestCreateDirectory(in directory: URL) {
        let targetDirectory = fileOperations.isDirectory(at: directory)
            ? directory
            : directory.deletingLastPathComponent()
        guard !isPerformingProjectItemOperation, isWorkspaceURL(targetDirectory) else { return }
        projectItemEditRequest = ProjectItemEditRequest(kind: .createDirectory, targetURL: targetDirectory)
    }

    package func requestRenameProjectItem(at url: URL) {
        guard !isPerformingProjectItemOperation,
              isWorkspaceURL(url),
              url.standardizedFileURL != workspaceURL?.standardizedFileURL else { return }
        projectItemEditRequest = ProjectItemEditRequest(kind: .rename, targetURL: url)
    }

    package func cancelProjectItemEdit() {
        projectItemEditRequest = nil
    }

    package func performProjectItemEdit(named rawName: String) async {
        guard let request = projectItemEditRequest else { return }
        guard let operationWorkspaceURL = workspaceURL else { return }
        let operationWorkspaceGeneration = workspaceGeneration
        let operationDirectoryMarks = directoryMarks
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = request.kind == .createFile
            ? request.template.normalizedFileName(from: trimmedName)
            : trimmedName
        guard isValidProjectItemName(name) else {
            notify?("Use a valid file or directory name")
            return
        }
        projectItemEditRequest = nil
        isPerformingProjectItemOperation = true
        let destination: URL
        switch request.kind {
        case .createFile, .createDirectory:
            destination = request.targetURL.appendingPathComponent(name)
        case .rename:
            destination = request.targetURL.deletingLastPathComponent().appendingPathComponent(name)
        }

        var relocatedHistoryFiles: [(URL, URL)] = []
        if request.kind == .rename {
            let sourcePath = request.targetURL.standardizedFileURL.path
            await recordHistory?(request.targetURL, .beforeRename)
            relocatedHistoryFiles = projectFiles
                .filter { urlContains(request.targetURL, child: $0) }
                .map { source in
                    let suffix = String(source.standardizedFileURL.path.dropFirst(sourcePath.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    return (source, suffix.isEmpty ? destination : destination.appendingPathComponent(suffix))
                }
        }

        let initialContent = request.kind == .createFile
            ? request.template.initialContent(
                fileName: name,
                directoryName: request.targetURL.lastPathComponent
            )
            : nil
        let fileOperations = self.fileOperations
        let errorMessage = await Task.detached(priority: .userInitiated) { () -> String? in
            guard !fileOperations.fileExists(at: destination) else {
                return "An item named '\(name)' already exists"
            }
            do {
                switch request.kind {
                case .createFile:
                    if let initialContent {
                        try fileOperations.writeText(initialContent, to: destination)
                    } else {
                        try fileOperations.createFile(at: destination)
                    }
                case .createDirectory:
                    try fileOperations.createDirectory(at: destination, withIntermediateDirectories: false)
                case .rename:
                    try fileOperations.moveItem(at: request.targetURL, to: destination)
                }
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value

        isPerformingProjectItemOperation = false
        if let errorMessage {
            notify?(errorMessage)
            return
        }
        if request.kind == .rename {
            let marksToMigrate: [String: WorkspaceDirectoryMark]
            if workspaceURL == operationWorkspaceURL,
               workspaceGeneration == operationWorkspaceGeneration {
                marksToMigrate = directoryMarks
            } else {
                marksToMigrate = operationDirectoryMarks
            }
            let migratedMarks = Self.directoryMarks(
                marksToMigrate,
                moving: request.targetURL,
                to: destination,
                in: operationWorkspaceURL
            )
            await persistDirectoryMarksAfterFileOperation(
                migratedMarks,
                previousMarks: marksToMigrate,
                workspaceURL: operationWorkspaceURL,
                workspaceGeneration: operationWorkspaceGeneration
            )
            guard workspaceURL == operationWorkspaceURL,
                  workspaceGeneration == operationWorkspaceGeneration else { return }
            for (source, destination) in relocatedHistoryFiles {
                await relocateHistory?(source, destination)
            }
            relocateOpenDocuments?(request.targetURL, destination)
            notify?("Renamed to \(name)")
        } else if request.kind == .createFile {
            guard workspaceURL == operationWorkspaceURL,
                  workspaceGeneration == operationWorkspaceGeneration else { return }
            notify?("Created \(name)")
        } else {
            guard workspaceURL == operationWorkspaceURL,
                  workspaceGeneration == operationWorkspaceGeneration else { return }
            notify?("Created directory \(name)")
        }
        await refreshCurrent()
        if request.kind == .createFile { openFile?(destination) }
    }

    package func duplicateProjectItem(at sourceURL: URL) async {
        guard !isPerformingProjectItemOperation,
              isWorkspaceURL(sourceURL),
              sourceURL.standardizedFileURL != workspaceURL?.standardizedFileURL else { return }
        isPerformingProjectItemOperation = true
        let destination = availableDuplicateURL(for: sourceURL)
        let fileOperations = self.fileOperations
        let errorMessage = await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                try fileOperations.copyItem(at: sourceURL, to: destination)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        isPerformingProjectItemOperation = false
        if let errorMessage {
            notify?(errorMessage)
        } else {
            notify?("Duplicated \(sourceURL.lastPathComponent)")
            await refreshCurrent()
        }
    }

    package func copyProjectItem(_ url: URL) {
        let normalized = url.standardizedFileURL
        guard isWorkspaceURL(normalized),
              normalized != workspaceURL?.standardizedFileURL else { return }
        itemClipboard = ProjectItemClipboard(url: normalized, operation: .copy)
        notify?("Copied \(normalized.lastPathComponent)")
    }

    package func cutProjectItem(_ url: URL) {
        let normalized = url.standardizedFileURL
        guard isWorkspaceURL(normalized),
              normalized != workspaceURL?.standardizedFileURL else { return }
        itemClipboard = ProjectItemClipboard(url: normalized, operation: .cut)
        notify?("Cut \(normalized.lastPathComponent)")
    }

    package func clearProjectItemClipboard() {
        itemClipboard = nil
    }

    package func canPasteProjectItem(into targetURL: URL) -> Bool {
        guard !isPerformingProjectItemOperation,
              let clipboard = itemClipboard,
              fileOperations.fileExists(at: clipboard.url) else { return false }
        let directory = fileOperations.isDirectory(at: targetURL)
            ? targetURL.standardizedFileURL
            : targetURL.deletingLastPathComponent().standardizedFileURL
        guard isWorkspaceURL(directory) else { return false }
        // Prevent copying or moving a directory into itself or any of its descendants.
        if fileOperations.isDirectory(at: clipboard.url),
           urlContains(clipboard.url, child: directory) {
            return false
        }
        return true
    }

    package func pasteProjectItem(into targetURL: URL) async {
        guard !isPerformingProjectItemOperation,
              let operationWorkspaceURL = workspaceURL,
              let clipboard = itemClipboard else { return }
        let operationWorkspaceGeneration = workspaceGeneration
        let operationDirectoryMarks = directoryMarks
        let sourceURL = clipboard.url.standardizedFileURL
        let destinationDirectory = fileOperations.isDirectory(at: targetURL)
            ? targetURL.standardizedFileURL
            : targetURL.deletingLastPathComponent().standardizedFileURL
        guard isWorkspaceURL(sourceURL),
              isWorkspaceURL(destinationDirectory),
              fileOperations.fileExists(at: sourceURL) else {
            itemClipboard = nil
            notify?("The clipboard item is no longer available")
            return
        }
        if fileOperations.isDirectory(at: sourceURL),
           urlContains(sourceURL, child: destinationDirectory) {
            notify?("Cannot paste a folder inside itself")
            return
        }

        let desiredDestination = destinationDirectory.appendingPathComponent(sourceURL.lastPathComponent).standardizedFileURL
        if clipboard.operation == .cut && desiredDestination == sourceURL {
            itemClipboard = nil
            return
        }
        let destination: URL
        if fileOperations.fileExists(at: desiredDestination) {
            if clipboard.operation == .cut {
                notify?("An item named '\(sourceURL.lastPathComponent)' already exists")
                return
            }
            destination = availablePasteURL(for: sourceURL, in: destinationDirectory)
        } else {
            destination = desiredDestination
        }

        var relocatedHistoryFiles: [(URL, URL)] = []
        if clipboard.operation == .cut {
            if documentsProvider?().contains(where: { $0.isDirty && urlContains(sourceURL, child: $0.url) }) == true {
                notify?("Save or discard unsaved files before moving this item")
                return
            }
            let sourcePath = sourceURL.path
            await recordHistory?(sourceURL, .beforeRename)
            relocatedHistoryFiles = projectFiles
                .filter { urlContains(sourceURL, child: $0) }
                .map { source in
                    let suffix = String(source.standardizedFileURL.path.dropFirst(sourcePath.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    return (source, suffix.isEmpty ? destination : destination.appendingPathComponent(suffix))
                }
        }

        isPerformingProjectItemOperation = true
        let fileOperations = self.fileOperations
        let operation = clipboard.operation
        let errorMessage = await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                switch operation {
                case .copy:
                    try fileOperations.copyItem(at: sourceURL, to: destination)
                case .cut:
                    try fileOperations.moveItem(at: sourceURL, to: destination)
                }
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        isPerformingProjectItemOperation = false

        if let errorMessage {
            notify?(errorMessage)
            return
        }

        if operation == .cut {
            itemClipboard = nil
            let marksToMigrate: [String: WorkspaceDirectoryMark]
            if workspaceURL == operationWorkspaceURL,
               workspaceGeneration == operationWorkspaceGeneration {
                marksToMigrate = directoryMarks
            } else {
                marksToMigrate = operationDirectoryMarks
            }
            let migratedMarks = Self.directoryMarks(
                marksToMigrate,
                moving: sourceURL,
                to: destination,
                in: operationWorkspaceURL
            )
            await persistDirectoryMarksAfterFileOperation(
                migratedMarks,
                previousMarks: marksToMigrate,
                workspaceURL: operationWorkspaceURL,
                workspaceGeneration: operationWorkspaceGeneration
            )
            guard workspaceURL == operationWorkspaceURL,
                  workspaceGeneration == operationWorkspaceGeneration else { return }
            for (source, dest) in relocatedHistoryFiles {
                await relocateHistory?(source, dest)
            }
            relocateOpenDocuments?(sourceURL, destination)
            notify?("Moved \(sourceURL.lastPathComponent)")
        } else {
            guard workspaceURL == operationWorkspaceURL,
                  workspaceGeneration == operationWorkspaceGeneration else { return }
            notify?("Pasted \(destination.lastPathComponent)")
        }
        await refreshCurrent()
    }

    package func requestDeleteProjectItem(at url: URL, isDirectory: Bool) {
        guard !isPerformingProjectItemOperation,
              isWorkspaceURL(url),
              url.standardizedFileURL != workspaceURL?.standardizedFileURL else { return }
        if documentsProvider?().contains(where: { $0.isDirty && urlContains(url, child: $0.url) }) == true {
            notify?("Save or discard unsaved files before deleting this item")
            return
        }
        pendingProjectItemDeletion = ProjectItemDeletionRequest(url: url, isDirectory: isDirectory)
    }

    package func cancelProjectItemDeletion() {
        pendingProjectItemDeletion = nil
    }

    package func confirmProjectItemDeletion(_ request: ProjectItemDeletionRequest) async {
        if pendingProjectItemDeletion?.id == request.id {
            pendingProjectItemDeletion = nil
        }
        guard !isPerformingProjectItemOperation,
              isWorkspaceURL(request.url),
              request.url.standardizedFileURL != workspaceURL?.standardizedFileURL else { return }
        guard let operationWorkspaceURL = workspaceURL else { return }
        let operationWorkspaceGeneration = workspaceGeneration
        let operationDirectoryMarks = directoryMarks
        isPerformingProjectItemOperation = true
        // Update the visible tree before waiting for the native Trash operation.
        // A failed operation reloads the disk snapshot below to restore the item.
        removeProjectItemFromSnapshot(request.url)
        // The system Trash is the recovery boundary. Recording every descendant
        // first would make deleting a directory scale with its entire file tree.
        let fileOperations = self.fileOperations
        let errorMessage = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let errorMessage: String?
                do {
                    try fileOperations.trashItem(at: request.url)
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
                continuation.resume(returning: errorMessage)
            }
        }
        isPerformingProjectItemOperation = false
        if let errorMessage {
            notify?(errorMessage)
            await refreshCurrent()
            return
        }
        if request.isDirectory {
            let marksToRemoveFrom: [String: WorkspaceDirectoryMark]
            if workspaceURL == operationWorkspaceURL,
               workspaceGeneration == operationWorkspaceGeneration {
                marksToRemoveFrom = directoryMarks
            } else {
                marksToRemoveFrom = operationDirectoryMarks
            }
            let remainingMarks = Self.directoryMarks(
                marksToRemoveFrom,
                removing: request.url,
                in: operationWorkspaceURL
            )
            await persistDirectoryMarksAfterFileOperation(
                remainingMarks,
                previousMarks: marksToRemoveFrom,
                workspaceURL: operationWorkspaceURL,
                workspaceGeneration: operationWorkspaceGeneration
            )
        }
        guard workspaceURL == operationWorkspaceURL,
              workspaceGeneration == operationWorkspaceGeneration else { return }
        closeDocuments?(request.url)
        notify?("Moved \(request.url.lastPathComponent) to Trash")
        await refreshCurrent()
    }

    package func readFile(at workspaceURL: URL, relativePath: String) async -> String? {
        let operations = self.operations
        return await Task.detached(priority: .userInitiated) {
            operations.readFile(at: workspaceURL, relativePath: relativePath)
        }.value
    }

    private func persistDirectoryMarksAfterFileOperation(
        _ updatedMarks: [String: WorkspaceDirectoryMark],
        previousMarks: [String: WorkspaceDirectoryMark],
        workspaceURL: URL,
        workspaceGeneration: Int
    ) async {
        guard updatedMarks != previousMarks else { return }
        let isCurrentWorkspace = self.workspaceURL == workspaceURL
            && self.workspaceGeneration == workspaceGeneration
        if isCurrentWorkspace {
            directoryMarkRevision &+= 1
            directoryMarks = updatedMarks
        }

        let saveError = await directoryMarkPersistence.save(updatedMarks, for: workspaceURL)
        guard let saveError,
              self.workspaceURL == workspaceURL,
              self.workspaceGeneration == workspaceGeneration else { return }
        // The filesystem operation has already succeeded, so rolling the UI back
        // would restore paths that no longer exist. Keep the in-memory state and
        // surface that only preference persistence failed.
        notify?("Could not update directory marks after the file operation: \(saveError)")
    }

    private static func directoryMarks(
        _ marks: [String: WorkspaceDirectoryMark],
        moving sourceURL: URL,
        to destinationURL: URL,
        in workspaceURL: URL
    ) -> [String: WorkspaceDirectoryMark] {
        guard let sourcePath = relativePath(for: sourceURL, in: workspaceURL),
              let destinationPath = relativePath(for: destinationURL, in: workspaceURL) else {
            return marks
        }
        let sourcePrefix = sourcePath + "/"
        var updatedMarks = marks.filter { key, _ in
            key != sourcePath && !key.hasPrefix(sourcePrefix)
        }
        for (key, mark) in marks where key == sourcePath || key.hasPrefix(sourcePrefix) {
            let suffix = String(key.dropFirst(sourcePath.count))
            updatedMarks[destinationPath + suffix] = mark
        }
        return updatedMarks
    }

    private static func directoryMarks(
        _ marks: [String: WorkspaceDirectoryMark],
        removing targetURL: URL,
        in workspaceURL: URL
    ) -> [String: WorkspaceDirectoryMark] {
        guard let targetPath = relativePath(for: targetURL, in: workspaceURL) else { return marks }
        let targetPrefix = targetPath + "/"
        return marks.filter { key, _ in
            key != targetPath && !key.hasPrefix(targetPrefix)
        }
    }

    private func startWatching(
        _ configuration: DirectoryWatchConfiguration,
        visibilityRules: FileVisibilityRules
    ) {
        watcherGeneration &+= 1
        directoryWatcher?.stop()
        watchConfiguration = configuration
        let eventGeneration = watcherGeneration
        directoryWatcher = directoryWatcherFactory.make(
            configuration: configuration,
            visibilityRules: visibilityRules
        ) { [weak self] batch in
            Task { @MainActor [weak self] in
                guard let self, self.watcherGeneration == eventGeneration else { return }
                self.scheduleDirectoryChange(batch)
            }
        }
        directoryWatcher?.start()
    }

    /// Returns whether the new physical watch root differs from the applied inventory.
    private func updateWatchConfiguration(forceRebuild: Bool = false) async -> Bool {
        guard let workspaceURL else { return false }
        let generation = workspaceGeneration
        let context = await gitWatchContextProvider.watchContext(for: workspaceURL)
        guard self.workspaceURL == workspaceURL,
              self.workspaceGeneration == generation, !Task.isCancelled else { return false }
        let configuration = DirectoryWatchConfiguration(
            workspaceRoot: workspaceURL,
            gitContext: context
        )
        if forceRebuild || configuration != watchConfiguration || directoryWatcher == nil {
            startWatching(configuration, visibilityRules: visibilityRules)
        }
        return canonicalRootPath != configuration.workspaceRoot.path
    }

    private func scheduleDirectoryChange(_ batch: DirectoryChangeBatch) {
        guard !batch.isEmpty else { return }
        if !batch.workspacePaths.isEmpty {
            pendingExternalPaths.formUnion(batch.workspacePaths)
            externalRefreshGeneration += 1
        }
        if batch.watchRootsChanged || batch.requiresFullRescan {
            pendingWatchRootsChanged = pendingWatchRootsChanged || batch.watchRootsChanged
            pendingFullRescan = pendingFullRescan || batch.requiresFullRescan
            pendingGitRefresh = true
            refreshTask?.cancel()
            refreshTask = nil
            gitRefreshTask?.cancel()
            gitRefreshTask = nil
            scheduleRecovery()
            return
        }

        if !batch.workspacePaths.isEmpty {
            if batch.gitStateMayHaveChanged { pendingGitRefresh = true }
            schedulePendingExternalRefresh()
        } else if batch.gitStateMayHaveChanged {
            scheduleGitRefresh()
        }
    }

    private func scheduleRecovery() {
        guard gitOperationFreezeDepth == 0 else {
            recoveryTask?.cancel()
            recoveryTask = nil
            return
        }
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let workspaceURL = self.workspaceURL else { return }
            await self.applyPendingRecovery(at: workspaceURL)
        }
    }

    private func applyPendingRecovery(at workspaceURL: URL) async {
        guard self.workspaceURL == workspaceURL else { return }
        guard gitOperationFreezeDepth == 0 else { return }
        if isLoadingWorkspace || isRefreshingWorkspace {
            scheduleRecovery()
            return
        }

        let rootsChanged = pendingWatchRootsChanged
        let fullRescan = pendingFullRescan
        pendingWatchRootsChanged = false
        pendingFullRescan = false
        let generation = workspaceGeneration
        let rootMoved = rootsChanged ? await updateWatchConfiguration(forceRebuild: true) : false
        guard workspaceGeneration == generation else { return }
        if fullRescan || rootMoved {
            await refreshCurrent()
        } else if !pendingExternalPaths.isEmpty {
            let changedPaths = Array(pendingExternalPaths)
            pendingExternalPaths.removeAll()
            externalRefreshGeneration += 1
            refreshTask?.cancel()
            refreshTask = nil
            await applyExternalRefresh(changedPaths, at: workspaceURL)
        }
        if pendingGitRefresh {
            await drainGitRefreshes()
        }
    }

    private func scheduleExternalRefresh(paths: [String]) {
        guard !paths.isEmpty else { return }
        pendingExternalPaths.formUnion(paths)
        externalRefreshGeneration += 1
        schedulePendingExternalRefresh()
    }

    private func schedulePendingExternalRefresh() {
        guard !pendingExternalPaths.isEmpty else { return }
        guard gitOperationFreezeDepth == 0 else {
            refreshTask?.cancel()
            refreshTask = nil
            return
        }
        let generation = externalRefreshGeneration
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled,
                  let self,
                  self.externalRefreshGeneration == generation,
                  let workspaceURL = self.workspaceURL else { return }
            let changedPaths = Array(self.pendingExternalPaths)
            self.pendingExternalPaths.removeAll()
            await self.applyExternalRefresh(changedPaths, at: workspaceURL)
        }
    }

    private func scheduleGitRefresh() {
        pendingGitRefresh = true
        gitRefreshGeneration += 1
        guard gitOperationFreezeDepth == 0, !isGitRefreshRunning else { return }
        let generation = gitRefreshGeneration
        gitRefreshTask?.cancel()
        gitRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled,
                  let self,
                  self.gitRefreshGeneration == generation else { return }
            await self.drainGitRefreshes()
        }
    }

    private func requestGitRefreshNow() async {
        pendingGitRefresh = true
        gitRefreshGeneration += 1
        gitRefreshTask?.cancel()
        gitRefreshTask = nil
        await drainGitRefreshes()
    }

    private func drainGitRefreshes() async {
        guard gitOperationFreezeDepth == 0, !isGitRefreshRunning else { return }
        isGitRefreshRunning = true
        while pendingGitRefresh, gitOperationFreezeDepth == 0 {
            pendingGitRefresh = false
            await refreshGit?()
        }
        isGitRefreshRunning = false
    }

    private func applyExternalRefresh(_ paths: [String], at workspaceURL: URL) async {
        guard self.workspaceURL == workspaceURL else { return }
        guard gitOperationFreezeDepth == 0 else {
            pendingExternalPaths.formUnion(paths)
            pendingGitRefresh = true
            return
        }
        if isLoadingWorkspace || isRefreshingWorkspace {
            scheduleExternalRefresh(paths: paths)
            return
        }
        guard let root = canonicalRootPath else { return }
        let prefix = root == "/" ? "/" : root + "/"
        var seenURLs: Set<URL> = []
        let changes = paths.compactMap { path -> (url: URL, physicalPath: String)? in
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard seenURLs.insert(url).inserted else { return nil }
            let physicalPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard physicalPath == root || physicalPath.hasPrefix(prefix) else { return nil }
            return (url, physicalPath)
        }.sorted { $0.url.path < $1.url.path }
        let changedURLs = changes.map(\.url)
        let conflictDetected = processExternalChanges?(changedURLs) ?? false
        if conflictDetected { notify?("External edits conflict with unsaved changes") }

        var addedJava = false
        var removedJava = Set<String>()
        var fileChanges: [WorkspaceFileChange] = []
        fileChanges.reserveCapacity(changedURLs.count)
        var requiresWorkspaceSnapshot = false
        for (url, physicalPath) in changes {
            let wasKnown = projectFilePathSet.contains(physicalPath)
            let java = url.pathExtension.lowercased() == "java"
            if fileOperations.fileExists(at: url) {
                if java && !wasKnown && !fileOperations.isDirectory(at: url) { addedJava = true }
                fileChanges.append(WorkspaceFileChange(
                    fileURL: url,
                    kind: wasKnown ? .changed : .created
                ))
                if !requiresWorkspaceSnapshot {
                    if !wasKnown || fileOperations.isDirectory(at: url) {
                        requiresWorkspaceSnapshot = true
                    }
                }
            } else if wasKnown {
                if java { removedJava.insert(physicalPath) }
                fileChanges.append(WorkspaceFileChange(fileURL: url, kind: .deleted))
                requiresWorkspaceSnapshot = true
            } else if treeURLsByPath[physicalPath] != nil {
                // A directory removal can be reported without individual descendant events.
                requiresWorkspaceSnapshot = true
            }
        }
        if addedJava { hasJavaSourceFiles = true }
        else if !removedJava.isEmpty {
            hasJavaSourceFiles = projectFilePathSet.contains { !removedJava.contains($0) && $0.lowercased().hasSuffix(".java") }
        }
        if !fileChanges.isEmpty {
            notifyWorkspaceFileChanges?(fileChanges)
        }

        if requiresWorkspaceSnapshot {
            await refreshCurrentSnapshot()
            return
        }
        await updateSearchIndex(
            at: workspaceURL,
            changedPaths: changedURLs.map(\.path),
            rules: visibilityRules
        )
        let requiresProjectServiceReload = changedURLs.contains { url in
            let name = url.lastPathComponent.lowercased()
            let isMacIDEAConfiguration = url.pathExtension.lowercased() == "json"
                && url.path.hasPrefix(workspaceURL.appendingPathComponent(".macidea").path + "/")
            return isMacIDEAConfiguration
                || name == "build.gradle" || name == "build.gradle.kts"
        }
        if requiresProjectServiceReload { await reloadProjectServices?() }
        await requestGitRefreshNow()
    }

    private func scheduleSearchIndexWarm(at workspaceURL: URL, rules: FileVisibilityRules) {
        warmSearchIndex?(workspaceURL, rules)
    }

    private func scheduleSearchIndexInvalidation(at workspaceURL: URL, rules: FileVisibilityRules) {
        invalidateSearchIndex?(workspaceURL, rules)
    }

    private func updateSearchIndex(
        at workspaceURL: URL,
        changedPaths: [String],
        rules: FileVisibilityRules
    ) async {
        guard !changedPaths.isEmpty else { return }
        await updateSearchIndex?(workspaceURL, changedPaths, rules)
    }

    private func isWorkspaceURL(_ url: URL) -> Bool {
        guard let root = canonicalRootPath, url.isFileURL else { return false }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    private func urlContains(_ parent: URL, child: URL) -> Bool {
        let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
        let childPath = child.resolvingSymlinksInPath().standardizedFileURL.path
        return childPath == parentPath || childPath.hasPrefix(parentPath + "/")
    }

    private func removeProjectItemFromSnapshot(_ targetURL: URL) {
        let target = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = target + "/"
        let row = treeURLsByPath[target]?.path ?? targetURL.path
        let rowPrefix = row + "/"
        projectFilePathSet = projectFilePathSet.filter { $0 != target && !$0.hasPrefix(prefix) }
        treeURLsByPath = treeURLsByPath.filter { path, value in
            path != target && !path.hasPrefix(prefix) && value.path != row && !value.path.hasPrefix(rowPrefix)
        }
        projectFiles.removeAll { $0.path == row || $0.path.hasPrefix(rowPrefix) }
        hasJavaSourceFiles = projectFiles.contains { $0.pathExtension.lowercased() == "java" }
        rootNode = rootNode.flatMap { removingProjectItem(targetURL, from: $0) }
    }

    private func removingProjectItem(_ targetURL: URL, from node: FileNode) -> FileNode? {
        guard node.url.standardizedFileURL != targetURL.standardizedFileURL else { return nil }
        guard let children = node.children else { return node }
        return FileNode(
            url: node.url,
            isDirectory: node.isDirectory,
            children: children.compactMap { removingProjectItem(targetURL, from: $0) },
            collapsedAncestorPaths: node.collapsedAncestorPaths,
            isInsideSourceRoot: node.isInsideSourceRoot,
            canonicalPath: node.canonicalPath
        )
    }

    private func availableDuplicateURL(for sourceURL: URL) -> URL {
        availablePasteURL(for: sourceURL, in: sourceURL.deletingLastPathComponent())
    }

    private func availablePasteURL(for sourceURL: URL, in parent: URL) -> URL {
        let fileExtension = sourceURL.pathExtension
        let baseName = fileExtension.isEmpty
            ? sourceURL.lastPathComponent
            : sourceURL.deletingPathExtension().lastPathComponent
        var index = 1
        while true {
            let suffix = index == 1 ? " copy" : " copy \(index)"
            let name = fileExtension.isEmpty
                ? "\(baseName)\(suffix)"
                : "\(baseName)\(suffix).\(fileExtension)"
            let candidate = parent.appendingPathComponent(name)
            if !fileOperations.fileExists(at: candidate) { return candidate }
            index += 1
        }
    }

    private func isValidProjectItemName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":")
    }
}

/// Serializes preference writes without blocking the cooperative executor.
private final class WorkspaceDirectoryMarkPersistence: @unchecked Sendable {
    private let store: any WorkspaceDirectoryMarkStoring
    private let queue = DispatchQueue(label: "dev.macidea.workspace-directory-marks")

    init(store: any WorkspaceDirectoryMarkStoring) {
        self.store = store
    }

    func save(
        _ marks: [String: WorkspaceDirectoryMark],
        for workspaceURL: URL
    ) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { [store] in
                do {
                    try store.saveDirectoryMarks(marks, for: workspaceURL)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }
    }
}
