import Combine
import Foundation

/// Owns project sessions across native windows. Window tabbing changes only
/// presentation; it never recreates documents, terminals, or module sessions.
@MainActor
final class ProjectWindowManager: ObservableObject, UnsavedDocumentHandling {
    let initialWindowID = UUID()
    @Published private(set) var activeWindowID: UUID
    @Published private(set) var windowIDs: [UUID] = []
    var presentWindow: ((UUID) -> Void)?
    var isWindowPresented: ((UUID) -> Bool)?
    var focusWindow: ((UUID) -> Void)?
    var closeWindow: ((UUID) -> Void)?

    private let settings: AppSettings
    private let modelFactory: () -> AppModel
    private var managers: [UUID: ProjectSessionManager] = [:]
    private var managerObservations: [UUID: AnyCancellable] = [:]
    private var mostRecentSessions: ProjectSessionManager?
    private var dormantFallbackSessions: ProjectSessionManager?
    private var pendingTabParents: [UUID: UUID] = [:]
    private var pendingFocusWindowIDs: Set<UUID> = []
    private var hasClaimedInitialWindow = false
    private var retiredWindowIDs: Set<UUID> = []
    private var closingWindows: [UUID: Task<Void, Never>] = [:]

    var hasFinishedClosingWindows: Bool { closingWindows.isEmpty }

    func installDefaultWindowPresenter(_ presenter: @escaping (UUID) -> Void) {
        if presentWindow == nil {
            presentWindow = presenter
        }
    }

    func consumePendingFocus(for id: UUID) -> Bool {
        pendingFocusWindowIDs.remove(id) != nil
    }

    init(settings: AppSettings, modelFactory: @escaping () -> AppModel) {
        self.settings = settings
        self.modelFactory = modelFactory
        activeWindowID = initialWindowID
        mostRecentSessions = sessions(for: initialWindowID)
    }

    var activeSessions: ProjectSessionManager {
        if let manager = managers[activeWindowID] { return manager }
        if let recent = mostRecentSessions { return recent }
        if !retiredWindowIDs.contains(initialWindowID), closingWindows[initialWindowID] == nil {
            return sessions(for: initialWindowID)
        }
        if let fallback = dormantFallbackSessions { return fallback }
        let fallback = ProjectSessionManager(
            settings: settings,
            modelFactory: modelFactory,
            newWindowOpener: { [weak self] url in
                _ = self?.openProjectFromApplication(url)
            },
            openProjectsProvider: { [weak self] in
                guard let self else { return [] }
                return self.windowIDs.flatMap { self.managers[$0]?.openProjects ?? [] }
            }
        )
        fallback.setWindowActive(false)
        dormantFallbackSessions = fallback
        return fallback
    }

    /// Command lookup must never manufacture a replacement session or return
    /// a closing model merely because it was the most recently active one.
    func existingSessions(for id: UUID) -> ProjectSessionManager? {
        guard windowIDs.contains(id), closingWindows[id] == nil else { return nil }
        return managers[id]
    }

    /// WindowGroup may restore a prior process's UUID without calling its
    /// default-value factory. Accept that identity once, but never revive a
    /// window this process has closed or cancelled, even after teardown ends.
    @discardableResult
    func acceptRestoredScene(_ id: UUID) -> ProjectSessionManager? {
        guard !retiredWindowIDs.contains(id), closingWindows[id] == nil else { return nil }
        return sessions(for: id)
    }

    func commandModel(for context: ProjectCommandContext) -> AppModel? {
        guard let sessions = existingSessions(for: context.windowID),
              sessions.activeSessionID == context.sessionID,
              let model = sessions.sessions.first(where: { $0.id == context.sessionID }),
              model.commandContext(windowID: context.windowID) == context else { return nil }
        return model
    }

    func existingCommandHost(in presentedWindowIDs: Set<UUID>) -> (windowID: UUID, model: AppModel)? {
        let ordered = [activeWindowID] + windowIDs.filter { $0 != activeWindowID }
        for id in ordered {
            guard presentedWindowIDs.contains(id) else { continue }
            if let manager = existingSessions(for: id) { return (id, manager.activeModel) }
        }
        return nil
    }

    @discardableResult
    func openProjectFromApplication(_ url: URL) -> UUID? {
        if let existing = windowID(containing: url) {
            activate(existing)
            ensurePresentedAndFocused(existing)
            return existing
        }
        guard let presentWindow else { return nil }
        let id = UUID()
        sessions(for: id).openStartupProject(url)
        pendingFocusWindowIDs.insert(id)
        presentWindow(id)
        return id
    }

    func openDirectoryFromSystem(_ url: URL) {
        let normalized = url.standardizedFileURL
        if let existing = windowID(containing: normalized) {
            activate(existing)
            ensurePresentedAndFocused(existing)
            return
        }
        if let activeModel = managers[activeWindowID]?.activeModel,
           activeModel.workspaceURL == nil,
           activeModel.standaloneFileURL == nil {
            if activeWindowID == initialWindowID {
                hasClaimedInitialWindow = true
            }
            activeSessions.openStartupProject(normalized)
            ensurePresentedAndFocused(activeWindowID)
            return
        }
        _ = openProjectFromApplication(normalized)
    }

    @discardableResult
    func openFileFromApplication(_ url: URL) -> UUID? {
        guard let presentWindow else { return nil }
        let id = UUID()
        sessions(for: id).openStandaloneFile(url)
        pendingFocusWindowIDs.insert(id)
        presentWindow(id)
        return id
    }

    @discardableResult
    func presentWelcomeWindow(id: UUID = UUID()) -> UUID? {
        guard let presentWindow else { return nil }
        _ = sessions(for: id)
        presentWindow(id)
        return id
    }

    var hasUnsavedDocuments: Bool {
        managers.values.contains(where: \.hasUnsavedDocuments)
    }

    var unsavedDocumentNames: [String] {
        windowIDs.flatMap { managers[$0]?.unsavedDocumentNames ?? [] }
    }

    func defaultWindowID() -> UUID {
        guard hasClaimedInitialWindow else {
            hasClaimedInitialWindow = true
            return initialWindowID
        }
        let id = UUID()
        _ = sessions(for: id)
        return id
    }

    func sessions(for id: UUID) -> ProjectSessionManager {
        if let manager = managers[id] { return manager }
        let manager = ProjectSessionManager(
            settings: settings,
            modelFactory: modelFactory,
            newWindowOpener: { [weak self] url in
                self?.openProject(url, from: id, asTab: false)
            },
            tabOpener: { [weak self] url in
                self?.openProject(url, from: id, asTab: true)
            },
            windowCloser: { [weak self] in self?.closeWindow?(id) },
            activateExistingProject: { [weak self] url in
                self?.activateProject(url, excluding: id) ?? false
            },
            openProjectsProvider: { [weak self] in
                guard let self else { return [] }
                return self.windowIDs.flatMap { self.managers[$0]?.openProjects ?? [] }
            }
        )
        manager.setWindowActive(id == activeWindowID)
        managers[id] = manager
        dormantFallbackSessions = nil
        managerObservations[id] = manager.objectWillChange.sink { [weak self] in
            guard let self, self.activeWindowID == id else { return }
            self.objectWillChange.send()
        }
        windowIDs.append(id)
        return manager
    }

    @discardableResult
    func openProject(_ url: URL, from source: UUID, asTab: Bool) -> UUID {
        if let existing = windowID(containing: url) {
            activate(existing)
            focusWindow?(existing)
            return existing
        }
        let id = UUID()
        let manager = sessions(for: id)
        manager.openStartupProject(url)
        if asTab, managers[source]?.activeModel.workspaceURL != nil {
            pendingTabParents[id] = source
        }
        presentWindow?(id)
        return id
    }

    func takeTabParent(for id: UUID) -> UUID? {
        pendingTabParents.removeValue(forKey: id)
    }

    func activate(_ id: UUID) {
        guard let manager = managers[id], closingWindows[id] == nil else { return }
        if id == activeWindowID {
            manager.activeModel.refreshObservationIfNeeded()
            return
        }
        // Shortcut detectors install application-wide AppKit event monitors.
        // Only the focused project's detector may consume editor commands.
        managers[activeWindowID]?.setWindowActive(false)
        manager.setWindowActive(true)
        mostRecentSessions = manager
        activeWindowID = id
    }

    /// Opens a file delivered by the OS (Finder "Open With", Dock drop, `open -a`):
    /// - Matching GoLand: if any project window is already open, opens the file as an
    ///   editor tab inside the containing project (or the active/most recent project).
    /// - When no project is open, opens a standalone LightEdit window and ensures it is
    ///   presented and brought to the front even on cold launch when zero windows exist yet.
    func openStandaloneFile(_ url: URL) {
        let normalized = url.standardizedFileURL

        if let target = preferredOpenProjectTarget(forFile: normalized) {
            target.manager.activateSession(target.model.id)
            activate(target.windowID)
            target.model.openFile(normalized, allowExternal: true)
            ensurePresentedAndFocused(target.windowID)
            return
        }

        if let existing = windowID(containingStandaloneFile: normalized) {
            activate(existing)
            ensurePresentedAndFocused(existing)
            return
        }

        if let activeModel = managers[activeWindowID]?.activeModel,
           activeModel.workspaceURL == nil,
           activeModel.standaloneFileURL == nil {
            if activeWindowID == initialWindowID {
                hasClaimedInitialWindow = true
            }
            activeSessions.openStandaloneFile(normalized)
            ensurePresentedAndFocused(activeWindowID)
            return
        }

        if presentWindow != nil {
            _ = openFileFromApplication(normalized)
            return
        }

        activeSessions.openStandaloneFile(normalized)
        focusWindow?(activeWindowID)
    }

    private func ensurePresentedAndFocused(_ id: UUID) {
        pendingFocusWindowIDs.insert(id)
        let presented = isWindowPresented?(id) ?? true
        if !presented {
            presentWindow?(id)
        }
        focusWindow?(id)
    }

    private func preferredOpenProjectTarget(
        forFile fileURL: URL
    ) -> (windowID: UUID, manager: ProjectSessionManager, model: AppModel)? {
        let filePath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        var bestContainingMatch: (depth: Int, windowID: UUID, manager: ProjectSessionManager, model: AppModel)?

        for id in windowIDs {
            guard closingWindows[id] == nil, let manager = managers[id] else { continue }
            for model in manager.openProjects {
                guard let workspaceURL = model.workspaceURL?.resolvingSymlinksInPath().standardizedFileURL else {
                    continue
                }
                let rootPath = workspaceURL.path
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                if filePath == rootPath || filePath.hasPrefix(prefix) {
                    if bestContainingMatch == nil || rootPath.count > bestContainingMatch!.depth {
                        bestContainingMatch = (rootPath.count, id, manager, model)
                    }
                }
            }
        }
        if let bestContainingMatch {
            return (bestContainingMatch.windowID, bestContainingMatch.manager, bestContainingMatch.model)
        }

        // Prefer the active window's open project when the file is outside all open projects.
        if closingWindows[activeWindowID] == nil,
           let activeManager = managers[activeWindowID],
           activeManager.activeModel.workspaceURL != nil {
            return (activeWindowID, activeManager, activeManager.activeModel)
        }

        // Otherwise fall back to the most recent open project window.
        for id in windowIDs.reversed() {
            guard closingWindows[id] == nil, let manager = managers[id] else { continue }
            if manager.activeModel.workspaceURL != nil {
                return (id, manager, manager.activeModel)
            }
            if let project = manager.openProjects.last {
                return (id, manager, project)
            }
        }
        return nil
    }

    @discardableResult
    func saveAllDocuments() async -> Bool {
        await DocumentSaveBatch.save { windowIDs.compactMap { managers[$0] } }
    }

    func windowClosed(_ id: UUID) {
        retiredWindowIDs.insert(id)
        pendingFocusWindowIDs.remove(id)
        guard let manager = managers[id], closingWindows[id] == nil else { return }
        pendingTabParents[id] = nil
        windowIDs.removeAll { $0 == id }
        if activeWindowID == id, let next = windowIDs.last { activate(next) }
        // Retain a closing manager until teardown finishes so application quit
        // can also await cleanup for windows that have just disappeared.
        closingWindows[id] = Task { @MainActor [weak self, manager] in
            await manager.stopAllSessions()
            self?.managers[id] = nil
            self?.managerObservations[id] = nil
            if self?.mostRecentSessions === manager {
                self?.mostRecentSessions = self?.windowIDs.last.flatMap { self?.managers[$0] }
            }
            self?.closingWindows[id] = nil
        }
    }

    func stopAllSessions() async {
        for id in windowIDs {
            await managers[id]?.stopAllSessions()
        }
        let pending = Array(closingWindows.values)
        for task in pending { await task.value }
        if let fallback = dormantFallbackSessions {
            await fallback.stopAllSessions()
            dormantFallbackSessions = nil
        }
    }

    func applicationDidBecomeActive(focusedWindowID: UUID?) {
        for id in windowIDs {
            guard let manager = managers[id] else { continue }
            for model in manager.sessions { model.needsActivationRefresh = true }
        }
        if let focusedWindowID { activate(focusedWindowID) }
    }

    private func windowID(containing url: URL) -> UUID? {
        let normalized = url.standardizedFileURL
        return windowIDs.first { id in
            managers[id]?.openProjects.contains {
                $0.workspaceURL?.standardizedFileURL == normalized
            } == true
        }
    }

    private func windowID(containingStandaloneFile url: URL) -> UUID? {
        let normalized = url.standardizedFileURL
        return windowIDs.first { id in
            managers[id]?.sessions.contains {
                $0.workspaceURL == nil && $0.standaloneFileURL?.standardizedFileURL == normalized
            } == true
        }
    }

    private func activateProject(_ url: URL, excluding source: UUID) -> Bool {
        guard let id = windowID(containing: url), id != source,
              let manager = managers[id],
              let model = manager.openProjects.first(where: {
                  $0.workspaceURL?.standardizedFileURL == url.standardizedFileURL
              }) else { return false }
        manager.activateSession(model.id)
        activate(id)
        focusWindow?(id)
        return true
    }
}
