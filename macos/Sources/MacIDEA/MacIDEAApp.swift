import AppKit
import Combine
import MacIDEACoreContracts
import SwiftUI

private let macideaProcessLaunchDate = Date()

@MainActor
protocol UnsavedDocumentHandling: AnyObject {
    var hasUnsavedDocuments: Bool { get }
    var unsavedDocumentNames: [String] { get }

    @discardableResult
    func saveAllDocuments() async -> Bool
}

enum UnsavedDocumentsConfirmationContext {
    case applicationTermination
    case projectWindowClose

    var messageText: String {
        switch self {
        case .applicationTermination:
            "Save changes before quitting?"
        case .projectWindowClose:
            "Save changes before closing this window?"
        }
    }
}

@MainActor
final class MacIDEAAppDelegate: NSObject, NSApplicationDelegate {
    private enum TerminationCleanupState {
        case idle
        case cleaning
        case approved
    }

    /// Upper bound for module/session teardown during in-app update replacement.
    /// A hung language server or plugin must not leave the installer spinner forever.
    private static let updateTerminationCleanupTimeoutNanoseconds: UInt64 = 5_000_000_000
    /// Hard ceiling after unsaved documents have been confirmed for update termination.
    private static let updateTerminationForceExitNanoseconds: UInt64 = 8_000_000_000

    private var pendingFileURLs: [URL] = []
    private var didFinishLaunching = false
    private var terminationCleanupTask: Task<Void, Never>?
    private var terminationCleanupState: TerminationCleanupState = .idle
    private var isUpdateInstallTermination = false
    private var updateForceExitTask: Task<Void, Never>?
    weak var projectWindows: ProjectWindowManager? {
        didSet {
            flushPendingFileURLsIfReady()
        }
    }
    var focusedProjectWindowID: (() -> UUID?)?
    var recordCleanPluginShutdown: (() -> Void)?
    var stopCommandPresentation: (() -> Void)?
    var prepareStableRollbackTermination: (() -> Bool)?
    var cancelStableRollbackTermination: (() -> Bool)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // SwiftUI normally forwards this event to the delegate methods below,
        // but older Finder/AppKit launch paths can bypass that forwarding.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleOpenDocuments(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        // Defer one main-queue turn so SwiftUI's Scene/WindowGroup host has
        // installed `openWindow` before presenting windows for launch-time URLs.
        DispatchQueue.main.async { [weak self] in
            self?.flushPendingFileURLsIfReady()
        }
    }

    func prepareForUpdateRelaunch() {
        isUpdateInstallTermination = true
    }

    func finishUpdateCycle() {
        if terminationCleanupState == .idle {
            isUpdateInstallTermination = false
        }
    }

    private func boundUpdateTermination() {
        updateForceExitTask?.cancel()
        updateForceExitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.updateTerminationForceExitNanoseconds)
            guard let self, self.isUpdateInstallTermination, !Task.isCancelled else { return }
            // Sparkle's installer is waiting, and the user has confirmed unsaved work.
            Foundation.exit(EXIT_SUCCESS)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let projectWindows else {
            return (prepareStableRollbackTermination?() ?? true) ? .terminateNow : .terminateCancel
        }

        // AppKit may ask more than once while a previous asynchronous reply is
        // pending. Do not show another confirmation dialog or start a second
        // module shutdown graph in that interval. Once the cleanup reply has
        // been approved, allow AppKit's follow-up request to finish normally.
        switch terminationCleanupState {
        case .cleaning:
            return .terminateLater
        case .approved:
            return .terminateNow
        case .idle:
            break
        }

        terminationCleanupState = .cleaning
        terminationCleanupTask = Task { @MainActor [weak self] in
            guard let self else { sender.reply(toApplicationShouldTerminate: false); return }
            guard await Self.confirmUnsavedDocuments(for: projectWindows, context: .applicationTermination) else {
                if self.isUpdateInstallTermination, self.cancelStableRollbackTermination?() == true { self.isUpdateInstallTermination = false }
                self.terminationCleanupState = .idle
                self.terminationCleanupTask = nil
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            if self.isUpdateInstallTermination {
                guard self.prepareStableRollbackTermination?() ?? true else {
                    self.isUpdateInstallTermination = false
                    self.terminationCleanupState = .idle
                    self.terminationCleanupTask = nil
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                self.boundUpdateTermination()
            }
            _ = self.beginTerminationCleanup(for: projectWindows, sender: sender,
                timeoutNanoseconds: self.isUpdateInstallTermination ? Self.updateTerminationCleanupTimeoutNanoseconds : nil)
        }
        return .terminateLater
    }

    private func beginTerminationCleanup(
        for projectWindows: ProjectWindowManager,
        sender: NSApplication,
        timeoutNanoseconds: UInt64? = nil
    ) -> NSApplication.TerminateReply {
        // Confirmation already succeeded. Stop accepting new commands before
        // session teardown yields, so Open cannot create an unowned late session.
        stopCommandPresentation?()
        terminationCleanupState = .cleaning
        terminationCleanupTask = Task { @MainActor [weak self, projectWindows, sender] in
            if let timeoutNanoseconds {
                await Self.stopSessions(
                    projectWindows,
                    timingOutAfterNanoseconds: timeoutNanoseconds
                )
            } else {
                await projectWindows.stopAllSessions()
            }
            await MacTerminalProcessSession.waitForPendingStops()
            guard let self, self.terminationCleanupState == .cleaning else { return }
            self.terminationCleanupTask = nil
            self.terminationCleanupState = .approved
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private static func stopSessions(
        _ projectWindows: ProjectWindowManager,
        timingOutAfterNanoseconds timeoutNanoseconds: UInt64
    ) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                await projectWindows.stopAllSessions()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            }
            await group.next()
            group.cancelAll()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopCommandPresentation?()
        isUpdateInstallTermination = false
        updateForceExitTask?.cancel()
        updateForceExitTask = nil
        NSAppleEventManager.shared().removeEventHandler(
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
        recordCleanPluginShutdown?()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        projectWindows?.applicationDidBecomeActive(focusedWindowID: focusedProjectWindowID?())
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        handleOpenedURLs(urls)
    }

    // Finder can deliver document-open Apple Events through these older
    // delegate methods, depending on whether the app was already running.
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        handleOpenedURLs([URL(fileURLWithPath: filename)])
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        handleOpenedURLs(filenames.map(URL.init(fileURLWithPath:)))
        sender.reply(toOpenOrPrint: .success)
    }

    @objc private func handleOpenDocuments(
        _ event: NSAppleEventDescriptor,
        withReplyEvent replyEvent: NSAppleEventDescriptor?
    ) {
        guard let fileList = event.paramDescriptor(forKeyword: keyDirectObject) else { return }

        var urls: [URL] = []
        guard fileList.numberOfItems > 0 else { return }
        for index in 1...fileList.numberOfItems {
            guard let aliasDescriptor = fileList.atIndex(index),
                  let fileURLDescriptor = aliasDescriptor.coerce(toDescriptorType: typeFileURL),
                  let url = URL(dataRepresentation: fileURLDescriptor.data, relativeTo: nil) else {
                continue
            }
            urls.append(url)
        }

        handleOpenedURLs(urls)
    }

    private func handleOpenedURLs(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        guard !fileURLs.isEmpty else { return }
        if didFinishLaunching, let projectWindows {
            openIncomingFileURLs(fileURLs, in: projectWindows)
        } else {
            for url in fileURLs where !pendingFileURLs.contains(url) {
                pendingFileURLs.append(url)
            }
        }
    }

    private func flushPendingFileURLsIfReady() {
        guard didFinishLaunching, let projectWindows, !pendingFileURLs.isEmpty else { return }
        let urls = pendingFileURLs
        pendingFileURLs.removeAll()
        openIncomingFileURLs(urls, in: projectWindows)
    }

    private func openIncomingFileURLs(_ urls: [URL], in projectWindows: ProjectWindowManager) {
        for url in urls {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory {
                projectWindows.openDirectoryFromSystem(url)
            } else {
                projectWindows.openStandaloneFile(url)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func confirmUnsavedDocuments(
        for documentOwner: any UnsavedDocumentHandling,
        context: UnsavedDocumentsConfirmationContext
    ) async -> Bool {
        guard documentOwner.hasUnsavedDocuments else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = context.messageText
        alert.informativeText = documentOwner.unsavedDocumentNames.joined(separator: ", ")
        alert.addButton(withTitle: "Save All")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return await documentOwner.saveAllDocuments()
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }
}

struct MacIDEAApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(MacIDEAAppDelegate.self) private var appDelegate
    @StateObject private var settings: AppSettings
    private let projectWindows: ProjectWindowManager
    private let pressureCoordinator: MacMemoryPressureCoordinator
    @StateObject private var windowPresentation: ProjectWindowPresentation
    // Keep monitor identity stable without observing frequent samples at the
    // app root: rebuilding Scene commands interrupts native submenu tracking.
    // Status-bar views subscribe through their environment objects instead.
    @State private var memoryUsageMonitor: MemoryUsageMonitor
    @State private var frameRateMonitor = FrameRateMonitor()
    @StateObject private var updateChecker: UpdateChecker
    @StateObject private var menuPresentation: MenuPresentationCoordinator
    @ObservedObject private var localizationCenter = MacIDEALocalizationCenter.shared
    private let commandEnvironmentObserver: MacCommandEnvironmentObserver
    private let applicationLogWriter: MacApplicationLogWriter
    private let appDefaults: UserDefaults

    init() {
        let benchmark = getenv("MACIDEA_PERF_BENCH_SCENARIO") != nil
            ? MacPerfBenchDriver.launchConfiguration() : nil
        MacIDEALocalizationCenter.installMainBundleLocalizationOverride()
        MacLoginShellEnvironmentCache.shared.warmUpIfNeeded()
        if let benchmark {
            // cfprefsd can route the standard domain to the account's actual preferences even with a private HOME.
            let domain = benchmark.outputURL.deletingLastPathComponent().appendingPathComponent("preferences").path
            guard let isolated = UserDefaults(suiteName: domain) else { exit(EXIT_FAILURE) }
            appDefaults = isolated
        } else {
            appDefaults = .standard
        }
        let store = MacUserDefaultsStore(defaults: appDefaults)
        if MacIDEAPerformanceBaseline.isEnabled {
            MacIDEASignpost.configureBaselineOutput { line in
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
        let settings = AppSettings(
            store: store,
            logDirectoryProvider: MacServiceContainer.makeLogDirectoryProvider(),
            terminalFontCatalog: MacServiceContainer.makeTerminalFontCatalog()
        )
        let applicationLogWriter = MacServiceContainer.makeApplicationLogWriter()
        if !Self.redirectApplicationLogs(applicationLogWriter, to: settings.logDirectory),
           settings.customLogDirectory != nil {
            settings.setCustomLogDirectory(nil)
            _ = Self.redirectApplicationLogs(applicationLogWriter, to: settings.defaultLogDirectory)
        }
        settings.addLogDirectoryObserver { [weak settings] directory in
            guard !Self.redirectApplicationLogs(applicationLogWriter, to: directory),
                  settings?.customLogDirectory != nil else { return }
            settings?.setCustomLogDirectory(nil)
        }
        self.applicationLogWriter = applicationLogWriter
        let gitPerformanceLogger = MacGitPerformanceLogger(writer: applicationLogWriter)
        MacBundledFontRegistry.registerFonts { message in
            Self.appendApplicationLog(applicationLogWriter, message: message)
        }
        let processRegistry = ManagedProcessRegistry()
        let moduleStore = MacModuleConfigurationStore(store: store)
        let pluginRuntimeRecovery = MacPluginRuntimeRecoveryCoordinator()
        pluginRuntimeRecovery.recoverPreviousSession(using: moduleStore)
        _settings = StateObject(wrappedValue: settings)
        let projectWindows = ProjectWindowManager(
            settings: settings,
            modelFactory: {
                AppModel(
                    settings: settings,
                    services: MacServiceContainer(
                        store: store,
                        settings: settings,
                        processRegistry: processRegistry,
                        moduleLaunchMode: CommandLine.arguments.contains("--safe-mode")
                            ? .safeMode
                            : .normal,
                        moduleStore: moduleStore,
                        pluginRuntimeRecovery: pluginRuntimeRecovery,
                        gitPerformanceLogger: gitPerformanceLogger
                    ).services
                )
            }
        )
        if let startupProjectURL = Self.startupProjectURL {
            projectWindows.activeSessions.openStartupProject(startupProjectURL)
        }
        self.projectWindows = projectWindows
        pressureCoordinator = MacMemoryPressureCoordinator(windows: projectWindows)
        let windowPresentation = ProjectWindowPresentation(manager: projectWindows)
        _windowPresentation = StateObject(wrappedValue: windowPresentation)
        NSWindow.allowsAutomaticWindowTabbing = false
        _memoryUsageMonitor = State(initialValue: MemoryUsageMonitor(
            startedAt: macideaProcessLaunchDate,
            baselineReporter: { marker in
                Self.appendApplicationLog(applicationLogWriter, message: marker + "\n")
                Self.emitPerformanceBaselineMarker(marker)
            },
            logsPerformanceBaseline: ProcessInfo.processInfo.environment["MACIDEA_PERFORMANCE_BASELINE"] == "1",
            processRegistry: processRegistry,
            memorySampler: MacProcessMemorySampler()
        ))
        Self.emitPerformanceBaselineMarker(MacIDEAPerformanceBaseline.configurationMarker())
        let updateChecker = UpdateChecker(diagnosticSink: { message in
            Self.appendApplicationLog(applicationLogWriter, message: message)
        })
        _updateChecker = StateObject(wrappedValue: updateChecker)
        let commandEnvironmentObserver = MacServiceContainer.makeCommandEnvironmentObserver()
        self.commandEnvironmentObserver = commandEnvironmentObserver
        let commandServices = projectWindows.activeSessions.activeModel.services
        let menuPresentation = MenuPresentationCoordinator(
            windows: projectWindows, presentation: windowPresentation,
            environment: commandEnvironmentObserver.feature, settings: settings,
            updates: updateChecker, platformUI: commandServices.platformUI,
            scheduler: commandServices.commandProjectionScheduler,
            accessChecker: MacServiceContainer.makeRecentProjectAccessChecker(),
            shortcutFactory: commandServices.shortcutDetectorFactory,
            refreshNativeFocus: { [weak commandEnvironmentObserver] in commandEnvironmentObserver?.refresh() }
        )
        _menuPresentation = StateObject(wrappedValue: menuPresentation)
        windowPresentation.onCommandWindowAttached = { [weak projectWindows, weak menuPresentation, weak commandEnvironmentObserver] window, id in
            commandEnvironmentObserver?.register(window, id: id) { [weak projectWindows] in
                projectWindows?.existingSessions(for: id)?.activeModel.commandContext(windowID: id)
            }
            menuPresentation?.windowAttached(id)
        }
        windowPresentation.onCommandWindowClosed = { [weak menuPresentation, weak commandEnvironmentObserver] id in
            commandEnvironmentObserver?.unregister(id)
            menuPresentation?.windowClosed(id)
        }
        commandEnvironmentObserver.start()
        appDelegate.focusedProjectWindowID = { [weak windowPresentation] in
            windowPresentation?.keyProjectWindowID
        }
        appDelegate.projectWindows = projectWindows
        appDelegate.stopCommandPresentation = { [weak menuPresentation, weak commandEnvironmentObserver] in
            menuPresentation?.stop()
            commandEnvironmentObserver?.stop()
        }
        appDelegate.recordCleanPluginShutdown = {
            pluginRuntimeRecovery.recordCleanShutdown(using: moduleStore)
        }
        let appDelegate = appDelegate
        updateChecker.willRelaunchForUpdate = { [weak appDelegate] in
            appDelegate?.prepareForUpdateRelaunch()
        }
        updateChecker.didFinishUpdateCycle = { [weak appDelegate] in
            appDelegate?.finishUpdateCycle()
        }
        updateChecker.stableRollback.requestTermination = { [weak appDelegate] in
            appDelegate?.prepareForUpdateRelaunch()
            NSApp.terminate(nil)
        }
        appDelegate.prepareStableRollbackTermination = { [weak updateChecker] in
            updateChecker?.stableRollback.prepareConfirmedTermination() ?? true
        }
        appDelegate.cancelStableRollbackTermination = { [weak updateChecker] in
            updateChecker?.stableRollback.terminationCancelled() ?? false
        }
        if let benchmark {
            Task { @MainActor in
                await MacPerfBenchDriver(config: benchmark, manager: projectWindows, presentation: windowPresentation).run()
            }
        }
    }

    private static func redirectApplicationLogs(
        _ writer: MacApplicationLogWriter,
        to directory: URL
    ) -> Bool {
        do {
            try writer.redirect(to: directory)
            return true
        } catch {
            let message = "Could not redirect MacIDEA logs to \(directory.path): \(error.localizedDescription)\n"
            if let data = message.data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
            return false
        }
    }

    nonisolated private static func appendApplicationLog(
        _ writer: MacApplicationLogWriter,
        message: String
    ) {
        do {
            try writer.append(message)
        } catch {
            let fallback = "Could not write MacIDEA log: \(error.localizedDescription)\n"
            if let data = fallback.data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
        }
    }

    private var model: AppModel { projectWindows.activeSessions.activeModel }

    private static func emitPerformanceBaselineMarker(_ marker: String) {
        guard MacIDEAPerformanceBaseline.isEnabled else { return }
        FileHandle.standardOutput.write(Data((marker + "\n").utf8))
    }

    private func installRootWindowPresenter() {
        let workspaceWindowOpener = openWindow
        projectWindows.installDefaultWindowPresenter { id in
            workspaceWindowOpener(id: MacIDEAWindowID.workspace, value: id)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        let _ = installRootWindowPresenter()
        WindowGroup("MacIDEA", id: MacIDEAWindowID.workspace, for: UUID.self) { windowID in
            ProjectWindowScene(
                windows: projectWindows,
                presentation: windowPresentation,
                windowID: windowID.wrappedValue
            )
                .environmentObject(settings)
                .environmentObject(memoryUsageMonitor)
                .environmentObject(frameRateMonitor)
                .defaultAppStorage(appDefaults)
                .environmentObject(updateChecker)
                .environment(\.commandInputEnvironment, commandEnvironmentObserver.feature)
                .environment(\.locale, Locale(identifier: localizationCenter.activeLocaleID))
                // SwiftUI does not consistently re-resolve every existing
                // LocalizedStringKey when only the locale environment value
                // changes. Re-identify the root so a language selection or
                // hot-toggled Language Pack plugin takes effect immediately.
                .id(localizationCenter.viewIdentity)
                .preferredColorScheme(settings.themePreference.preferredColorScheme)
                .task {
                    memoryUsageMonitor.start()
                    if !MacIDEAPerformanceBaseline.isEnabled, NSApp.isActive {
                        frameRateMonitor.start()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if !MacIDEAPerformanceBaseline.isEnabled {
                        frameRateMonitor.start()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    frameRateMonitor.stop()
                }
        } defaultValue: {
            projectWindows.defaultWindowID()
        }
        .defaultSize(
            width: MacIDEAWindowLayout.welcomeContentSize.width,
            height: MacIDEAWindowLayout.welcomeContentSize.height
        )
        .windowStyle(.hiddenTitleBar)
        .commands {
            MacIDEAProjectCommands(presentation: menuPresentation)
        }

        Window(settingsWindowTitle(for: settings.language), id: MacIDEAWindowID.settings) {
            ProjectSettingsWindow(windows: projectWindows, settings: settings)
            .defaultAppStorage(appDefaults)
            .environmentObject(settings)
            .environmentObject(updateChecker)
            .environment(\.locale, Locale(identifier: localizationCenter.activeLocaleID))
            .id(localizationCenter.viewIdentity)
            .environment(\.commandInputEnvironment, commandEnvironmentObserver.feature)
        }
        .defaultSize(width: 980, height: 720)
        .windowResizability(.contentMinSize)
    }

    private static var startupProjectURL: URL? {
        guard let flagIndex = CommandLine.arguments.firstIndex(of: "--open-project"),
              CommandLine.arguments.indices.contains(flagIndex + 1) else { return nil }
        let url = URL(fileURLWithPath: CommandLine.arguments[flagIndex + 1]).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return url
    }


}

struct ProjectSettingsWindow: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var windows: ProjectWindowManager
    @ObservedObject var settings: AppSettings

    var body: some View {
        SettingsWindow(model: windows.activeSessions.activeModel, settings: settings)
            .onAppear {
                windows.presentWindow = { id in
                    openWindow(id: MacIDEAWindowID.workspace, value: id)
                }
            }
    }
}

private struct SettingsWindow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @StateObject private var windowReference = SettingsWindowReference()
    @StateObject private var viewState: SettingsViewState

    init(model: AppModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        _viewState = StateObject(wrappedValue: SettingsViewState(
            initialCategory: model.requestedSettingsCategory
        ))
    }

    var body: some View {
        SettingsAppearanceContainer(themePreference: settings.themePreference) {
            SettingsView(
                settings: settings,
                viewState: viewState,
                initialCategory: model.requestedSettingsCategory,
                onDismiss: close
            )
            .environmentObject(model)
        }
        .background(
            SettingsWindowAccessor(
                reference: windowReference,
                title: settingsWindowTitle(for: settings.language),
                themePreference: settings.themePreference,
                themeRevision: settings.themeRevision
            )
        )
        .onDisappear {
            model.isSettingsPresented = false
            viewState.collapseAll()
        }
        .onReceive(model.$isSettingsPresented) { isPresented in
            // Switching projects recreates this view, including in a hidden
            // Settings scene. Only an explicit request should raise its window.
            if isPresented {
                // A retained settings window may show a manually selected category
                // even when the requested category has not changed since last open.
                viewState.searchQuery = ""
                viewState.selection = model.requestedSettingsCategory
                windowReference.requestPresentation()
            }
        }
    }

    private func close() {
        model.isSettingsPresented = false
        windowReference.window?.performClose(nil)
    }
}

struct SettingsAppearanceContainer<Content: View>: View {
    let themePreference: AppThemePreference
    let content: Content

    init(
        themePreference: AppThemePreference,
        @ViewBuilder content: () -> Content
    ) {
        self.themePreference = themePreference
        self.content = content()
    }

    var body: some View {
        content.preferredColorScheme(themePreference.preferredColorScheme)
    }
}

@MainActor
private final class SettingsWindowReference: ObservableObject {
    weak var window: NSWindow?
    private var presentationRequested = false

    func requestPresentation() {
        presentationRequested = true
        presentIfRequested()
    }

    func presentIfRequested() {
        guard presentationRequested, let window else { return }
        presentationRequested = false
        // A retained Settings window may belong to another display or Space.
        // Open it beside the requesting project instead of leaving it hidden.
        let projectWindow = NSApp.orderedWindows.first {
            $0 !== window && $0.isVisible && !$0.isMiniaturized && $0.level == .normal
        }
        window.collectionBehavior.insert(.moveToActiveSpace)
        if let projectWindow, let screen = projectWindow.screen {
            var frame = window.frame
            frame.origin = NSPoint(x: projectWindow.frame.midX - frame.width / 2,
                                   y: projectWindow.frame.midY - frame.height / 2)
            window.setFrame(MacIDEAWindowLayout.frame(frame, fitting: screen.visibleFrame), display: false)
        }
        window.makeKeyAndOrderFront(nil)
    }
}

private final class SettingsTitlebarBackgroundView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SettingsWindowProbe: NSView {
    var onEffectiveAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?()
    }
}

private struct SettingsWindowAccessor: NSViewRepresentable {
    let reference: SettingsWindowReference
    let title: String
    let themePreference: AppThemePreference
    let themeRevision: UInt64

    func makeNSView(context: Context) -> SettingsWindowProbe {
        let view = SettingsWindowProbe(frame: .zero)
        bindAppearanceUpdates(to: view)
        configureWindow(for: view)
        return view
    }

    func updateNSView(_ view: SettingsWindowProbe, context: Context) {
        _ = themeRevision
        bindAppearanceUpdates(to: view)
        configureWindow(for: view)
    }

    private func bindAppearanceUpdates(to view: SettingsWindowProbe) {
        view.onEffectiveAppearanceChange = { [weak view] in
            guard let view else { return }
            configureWindow(for: view)
        }
    }

    private func configureWindow(for view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            reference.window = window
            window.title = title
            window.level = .floating
            let windowAppearance = themePreference.windowAppearance
            if window.appearance?.name != windowAppearance?.name {
                window.appearance = windowAppearance
            }
            if window.contentView?.appearance?.name != windowAppearance?.name {
                window.contentView?.appearance = windowAppearance
            }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .visible
            window.titlebarSeparatorStyle = .none
            window.isOpaque = true
            let settingsSurface = MacIDEATheme.settingsSurfaceNSColor(
                for: window.effectiveAppearance
            )
            window.backgroundColor = settingsSurface
            applySettingsSurface(toTitlebarOf: window, color: settingsSurface)
            window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
            window.standardWindowButton(.zoomButton)?.isEnabled = true
            reference.presentIfRequested()
        }
    }

    private func applySettingsSurface(toTitlebarOf window: NSWindow, color: NSColor) {
        // AppKit places the titlebar in multiple nested views. Styling only
        // the close-button's immediate superview leaves the opaque theme
        // frame above it untouched, which is the extra strip seen in the
        // settings window. Apply the same surface to each titlebar ancestor.
        var view = window.standardWindowButton(.closeButton)?.superview
        var titlebarHost: NSView?
        while let current = view, current !== window.contentView {
            current.wantsLayer = true
            current.layer?.backgroundColor = color.cgColor
            if current.bounds.width >= window.frame.width * 0.8,
               current.bounds.height <= 100 {
                titlebarHost = current
            }
            view = current.superview
        }

        guard let titlebarHost else { return }
        let backgroundView: SettingsTitlebarBackgroundView
        if let existing = titlebarHost.subviews.first(where: {
            $0 is SettingsTitlebarBackgroundView
        }) as? SettingsTitlebarBackgroundView {
            backgroundView = existing
        } else {
            backgroundView = SettingsTitlebarBackgroundView(frame: titlebarHost.bounds)
            titlebarHost.addSubview(backgroundView, positioned: .below, relativeTo: nil)
        }
        backgroundView.frame = titlebarHost.bounds
        backgroundView.autoresizingMask = [.width, .height]
        backgroundView.wantsLayer = true
        backgroundView.layer?.backgroundColor = color.cgColor
    }
}

private func settingsWindowTitle(for language: AppLanguage) -> String {
    MacIDEALocalizationRuntime.shared.translate("Settings", locale: language.rawValue)
}

extension AppThemePreference {
    /// NSAppearance applied to app windows for the selected theme; `nil`
    /// means follow the system appearance. Shared by every presenting
    /// window, including the Go to Line dialog.
    var windowAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
