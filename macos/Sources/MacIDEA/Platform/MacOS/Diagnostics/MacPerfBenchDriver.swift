import AppKit
import Darwin
import MacIDEADatabaseModule
import QuartzCore
import os.signpost

/// A single, explicitly requested GUI run. All observation is pull-based so ordinary
/// windows install no listeners, timers, signposts, or per-frame instrumentation.
@MainActor
final class MacPerfBenchDriver {
    typealias Failure = PerfBenchConfiguration.Invalid
    let config: PerfBenchConfiguration
    let manager: ProjectWindowManager
    let presentation: ProjectWindowPresentation
    private(set) var projectIDs: [UUID] = []

    init(config: PerfBenchConfiguration, manager: ProjectWindowManager, presentation: ProjectWindowPresentation) {
        self.config = config
        self.manager = manager
        self.presentation = presentation
    }

    static func launchConfiguration() -> PerfBenchConfiguration? {
        let env = ProcessInfo.processInfo.environment
        do {
            guard let home = env["HOME"], home.hasPrefix("/"), home == env["CFFIXED_USER_HOME"],
                  let accountHome = getpwuid(getuid())?.pointee.pw_dir,
                  URL(fileURLWithPath: home).resolvingSymlinksInPath().standardizedFileURL.path !=
                    URL(fileURLWithPath: String(cString: accountHome)).resolvingSymlinksInPath().standardizedFileURL.path
            else { throw Failure("Benchmark requires an isolated HOME and CFFIXED_USER_HOME") }
            return try PerfBenchConfiguration.load(environment: env)
        } catch {
            event("error \(error.localizedDescription)")
            exit(EXIT_FAILURE)
        }
    }

    static func event(_ message: String) {
        FileHandle.standardError.write(Data("MACIDEA_E2E_BENCH_EVENT \(message)\n".utf8))
    }

    func run() async {
        Self.event("start \(config.scenario)")
        var result: [String: Any]
        do {
            try await wait("first SwiftUI project window", timeout: .seconds(60)) {
                self.presentation.presentedWindow(for: self.manager.activeWindowID)?.isVisible == true
            }
            if config.scenario == "latency" {
                result = try await latency()
            } else {
                result = try await memory()
            }
        } catch {
            result = ["error": error.localizedDescription]
            Self.event("error \(error.localizedDescription)")
        }
        result["scenario"] = config.scenario
        #if DEBUG
        result["releaseBuild"] = false
        #else
        result["releaseBuild"] = true
        #endif
        do {
            try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                .write(to: config.outputURL, options: .atomic)
        } catch {
            Self.event("output error \(error.localizedDescription)")
        }
        // A failed Undo probe may leave a dirty transient buffer. Teardown our own
        // isolated sessions directly to avoid showing an interactive save sheet.
        await manager.stopAllSessions()
        await MacTerminalProcessSession.waitForPendingStops()
        Self.event("finished \(config.scenario)")
        exit(result["error"] == nil ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    func wait(_ description: String, timeout: Duration = .seconds(30),
              interval: Duration = .milliseconds(1), until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for \(description)") }
            try await Task.sleep(for: interval)
        }
    }

    func openNextProject() async throws {
        let index = projectIDs.count
        let root = config.projects[index]
        let id: UUID
        if index == 0 {
            id = manager.activeWindowID
            manager.openDirectoryFromSystem(root)
        } else {
            guard let opened = manager.openProjectFromApplication(root) else {
                throw Failure("Missing SwiftUI window presenter")
            }
            id = opened
        }
        try await wait("workspace snapshot and window for \(root.lastPathComponent)", timeout: .seconds(120),
                       interval: .milliseconds(10)) {
            guard let model = self.manager.existingSessions(for: id)?.activeModel else { return false }
            return self.presentation.presentedWindow(for: id)?.isVisible == true &&
                model.workspaceURL?.path == root.path && model.rootNode != nil && !model.isLoadingWorkspace
        }
        projectIDs.append(id)
        try await focus(index)
    }

    func workspace(_ index: Int) throws -> (AppModel, NSWindow) {
        let id = projectIDs[index]
        guard let model = manager.existingSessions(for: id)?.activeModel,
              let window = presentation.presentedWindow(for: id) else { throw Failure("Project window closed") }
        return (model, window)
    }

    func focus(_ index: Int) async throws {
        let id = projectIDs[index]
        let (_, window) = try workspace(index)
        manager.focusWindow?(id)
        try await wait("focused window \(config.projects[index].lastPathComponent)") {
            window.isKeyWindow && self.manager.activeWindowID == id
        }
        commitFrame(window)
    }

    func commitFrame(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    func visibleView<T: NSView>(_ type: T.Type, in view: NSView?, matching: (T) -> Bool = { _ in true }) -> T? {
        guard let view, !view.isHidden, view.alphaValue > 0 else { return nil }
        if let typed = view as? T, !typed.visibleRect.isEmpty, matching(typed) { return typed }
        for child in view.subviews {
            if let found = visibleView(type, in: child, matching: matching) { return found }
        }
        return nil
    }

    func editor(_ window: NSWindow, document: EditorDocument) -> CodeTextView? {
        visibleView(CodeTextView.self, in: window.contentView) { view in
            view.documentID == document.id && view.isActiveInPane && view.isEditable &&
                view.selectedRange().location != NSNotFound
        }
    }

    @discardableResult
    func waitForEditor(_ url: URL, in model: AppModel, window: NSWindow,
                       highlighted: Bool = false) async throws -> CodeTextView {
        var ready: CodeTextView?
        do {
            try await wait("editor viewport \(url.lastPathComponent)") {
                guard let doc = model.activeDocument, doc.url.path == url.path,
                      let view = self.editor(window, document: doc),
                      let range = view.visibleCharacterRange(), range.length > 0 else { return false }
                if highlighted, (view.delegate as? CodeEditorView.Coordinator)?.hasHighlightedViewport(range) != true {
                    return false
                }
                ready = view
                return true
            }
        } catch {
            throw Failure("\(error.localizedDescription); active=\(model.activeDocument?.url.lastPathComponent ?? "nil") tabs=\(model.openDocuments.count) windowKey=\(window.isKeyWindow) visibleEditor=\(visibleView(CodeTextView.self, in: window.contentView)?.documentID?.uuidString ?? "nil")")
        }
        commitFrame(window)
        guard let ready else { throw Failure("Lost editor viewport") }
        return ready
    }

    func open(_ url: URL, in model: AppModel, window: NSWindow) async throws {
        model.openFile(url)
        try await waitForEditor(url, in: model, window: window)
    }

    func measure(_ name: String, _ operation: () async throws -> Void) async rethrows -> Double {
        let log = OSLog(subsystem: "app.macidea.performance", category: .pointsOfInterest)
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: "GUI benchmark", signpostID: id, "%{public}@", name as NSString)
        defer { os_signpost(.end, log: log, name: "GUI benchmark", signpostID: id) }
        let start = ContinuousClock.now
        try await operation()
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
    }

    func handoff(_ stage: String, projects: Int, previews: Int) async throws {
        try await wait("settled workspace snapshots") {
            self.manager.windowIDs.count == projects && self.manager.windowIDs.allSatisfy {
                guard let model = self.manager.existingSessions(for: $0)?.activeModel else { return false }
                return model.openDocuments.count == 8 && !model.isLoadingWorkspace && !model.isRefreshingWorkspace
            }
        }
        // Give WebKit's asynchronous process exit and allocator reclamation the
        // same grace period at every footprint capture, including after close.
        try await Task.sleep(for: .seconds(2))
        let directory = config.handoffDirectory
        let payload = ["projects": projects, "tabs": projects * 8, "previews": previews, "pid": Int(getpid())]
        try JSONSerialization.data(withJSONObject: payload).write(
            to: directory.appendingPathComponent(stage + ".ready"), options: .atomic)
        Self.event("ready \(stage)")
        let ack = directory.appendingPathComponent(stage + ".ack").path
        try await wait("\(stage).ack", timeout: .seconds(60), interval: .milliseconds(20)) {
            FileManager.default.fileExists(atPath: ack)
        }
    }

    private func memory() async throws -> [String: Any] {
        let stageNames = ["stage0_one", "stage0_two", "stage0_three", "stage0_four", "stage1_one_preview"]
        for index in config.projects.indices {
            try await openNextProject()
            let (model, window) = try workspace(index)
            for url in config.tabs[index] { try await open(url, in: model, window: window) }
            if index == 0 {
                try await showPreview(index)
            } else {
                // Each marginal sample must include the same rendered preview.
                // A source-only foreground window would hibernate the sole renderer.
                try await focus(0)
                _ = try await readyPreview(workspace(0).1)
            }
            try await handoff(stageNames[index], projects: index + 1, previews: 1)
        }
        for index in 1..<config.previews.count { try await showPreview(index) }
        try await focus(0)
        _ = try await readyPreview(workspace(0).1)
        try await handoff("stage1_steady", projects: 5, previews: 3)
        let budget = GlobalWarmEditorBudgetArbiter.shared
        let stats = try await Task.detached(priority: .utility) {
            try RustCoreBridge().indexPolicy().get()
        }.value
        let policy = ["warmEditorBytes": budget.warmEditorBytes, "warmEditorViews": budget.warmEditorViews,
                      "indexCacheBytes": stats.indexCacheBytes, "evictedStrongReferences": stats.evictedStrongReferences]
        let tools = try await openMixedWorkload()
        try await focus(0)
        _ = try await readyPreview(workspace(0).1)
        try await handoff("stage1_mixed_tools", projects: 5, previews: 3)
        if config.measurePrecisionIdle {
            guard tools["goplsReady"] as? Bool == true, tools["sqlite"] as? Bool == true else {
                throw Failure("Precision idle needs a ready Go server and a connected SQLite worker")
            }
            let (background, _) = try workspace(3)
            guard !background.isProjectSessionActive else { throw Failure("Mixed project still focused") }
            background.stopTerminalSessions()
            await MacTerminalProcessSession.waitForPendingStops()
            let coordinator = background.services.moduleLifecycleCoordinator
            defer { coordinator.idleIntervalOverride = nil }
            coordinator.idleIntervalOverride = 0
            await coordinator.evaluate()
            try await wait("idle database and provider modules", timeout: .seconds(10)) {
                !background.isDatabaseModuleActive
                    && (background.languageToolingSessionsIfActive?.activeLanguageServerIDs.isEmpty ?? true)
                    && !background.moduleSnapshots.contains { $0.isQuarantined }
            }
            try await handoff("stage3_precision_idle", projects: 5, previews: 3)
        }
        for id in projectIDs.dropFirst().reversed() { manager.closeWindow?(id) }
        try await wait("four windows and their module teardown", timeout: .seconds(120), interval: .milliseconds(20)) {
            self.manager.windowIDs == [self.projectIDs[0]] && self.manager.hasFinishedClosingWindows
        }
        try await handoff("stage2_after_close", projects: 1, previews: 1)
        return ["projects": 5, "tabs": 40, "previews": 3, "mixedTools": tools,
                "policy": policy, "precisionIdleVerified": config.measurePrecisionIdle,
                "precisionIdleStatus": config.measurePrecisionIdle ? "modules_drained" : "not_requested"]
    }

    /// Keep real workers in a background service project for H-5, after
    /// measuring the lightweight footprint. Closing that project owns teardown.
    private func openMixedWorkload() async throws -> [String: Any] {
        let index = 3
        try await focus(index)
        let (model, window) = try workspace(index)
        try await open(config.tabs[index][0], in: model, window: window)
        await model.toggleGitLog()
        try await wait("Git log of the fixture") { !model.gitCommits.isEmpty }
        guard await model.activateTerminalModule(),
              let terminal = model.createTerminalSession(shellPath: "/bin/sh", workingDirectory: config.projects[index])
        else { throw Failure("Could not start the benchmark terminal") }
        try await wait("fixture terminal") { terminal.isRunning }
        // Read-only, line-oriented Git plumbing keeps a genuine repository reader
        // alive in the PTY during footprint capture. Window close reaps both.
        terminal.send("/usr/bin/git cat-file --batch")
        terminal.send("HEAD")
        try await model.services.moduleRuntime.setEnabled(true, for: .database)
        await model.activateDatabaseModule()
        guard model.isDatabaseModuleActive else { throw Failure("Database module unavailable") }
        let db = config.handoffDirectory.appendingPathComponent("benchmark.sqlite")
        try Data().write(to: db, options: .withoutOverwriting)
        let profile = DatabaseProfile(name: "Benchmark SQLite", kind: .sqlite, path: db.path)
        // A nil password leaves the credential store untouched.
        guard await model.databaseFeature.update(profile, password: nil) else {
            throw Failure(model.databaseFeature.errorMessage ?? "SQLite connection failed")
        }
        // The measured workspace keeps its eight editor tabs mounted while the
        // connected SQLite worker stays live in the background.
        model.toggleSidebar(.project)
        try await waitForEditor(config.tabs[index][0], in: model, window: window)
        var lspReady = false
        if let executable = ProcessInfo.processInfo.environment["MACIDEA_BENCH_GOPLS"] {
            guard let descriptor = model.languageProviderCatalog.provider(for: config.tabs[index][0]),
                  let tooling = model.languageServerToolsIfActive else { throw Failure("Go provider unavailable") }
            try await tooling.setCustomExecutablePath(executable, for: descriptor)
            model.setSessionLanguageIntelligenceMode(.lsp)
            try await wait("Go language server ready", timeout: .seconds(60), interval: .milliseconds(25)) {
                model.languageToolingSessionsIfActive?.languageServerStates[descriptor.id] == .ready
            }
            lspReady = true
        }
        let database = model.databaseFeature
        let connected = database.selectedProfileID == profile.id && database.connectionStatus(for: profile) == .connected
        return ["projectIndex": index, "terminal": terminal.isRunning, "gitHistory": !model.gitCommits.isEmpty,
                "sqlite": connected, "goplsReady": lspReady]
    }

    private func showPreview(_ index: Int) async throws {
        try await focus(index)
        let (model, window) = try workspace(index)
        let url = config.previews[index]
        try await open(url, in: model, window: window)
        try await switchMode(.preview, model: model, window: window)
    }
}
