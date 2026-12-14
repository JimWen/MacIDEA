import AppKit
import SwiftUI

enum MacIDEAWindowID {
    static let workspace = "workspace"
    static let settings = "settings"
}

struct RootView: View {
    var windowID: UUID?
    var windowPresentation: ProjectWindowPresentation?
    @EnvironmentObject private var projectSessions: ProjectSessionManager
    @EnvironmentObject private var updateChecker: UpdateChecker
    @State private var didStartAutomaticUpdateCheck = false

    var body: some View {
        ZStack {
            ForEach(projectSessions.sessions) { session in
                ProjectSessionContent(
                    session: session,
                    layout: session.standaloneFileURL != nil ? .standalone : (session.workspaceURL == nil ? .welcome : .workspace),
                    isActive: session.id == projectSessions.activeSessionID
                )
            }
            ActiveSessionChrome(windowID: windowID, windowPresentation: windowPresentation)
        }
        .frame(
            minWidth: windowLayout.minimumContentSize.width,
            minHeight: windowLayout.minimumContentSize.height
        )
        .background(MacIDEATheme.window)
        .overlay(alignment: .bottomTrailing) {
            WorkbenchNotificationStack()
                .environmentObject(projectSessions.activeModel)
        }
        .sheet(item: $projectSessions.pendingProjectOpen) { request in
            OpenProjectLocationDialog(request: request) { placement, doNotAskAgain in
                projectSessions.resolvePendingOpen(
                    request,
                    placement: placement,
                    doNotAskAgain: doNotAskAgain
                )
            }
        }
        .alert(item: $updateChecker.notice) { notice in
            switch notice.action {
            case .open(let url):
                return Alert(
                    title: Text(LocalizedStringKey(notice.title)),
                    message: Text(LocalizedStringKey(notice.message)),
                    primaryButton: .default(Text("Open Release Page")) {
                        updateChecker.openRelease(url)
                    },
                    secondaryButton: .cancel()
                )
            case .dismiss:
                return Alert(
                    title: Text(LocalizedStringKey(notice.title)),
                    message: Text(LocalizedStringKey(notice.message)),
                    dismissButton: .default(Text("OK"))
                )
            }
        }
        .task {
            guard !didStartAutomaticUpdateCheck else { return }
            didStartAutomaticUpdateCheck = true
            guard !MacIDEAPerformanceBaseline.isEnabled else { return }
            await updateChecker.checkForUpdates()
        }
    }

    private var windowLayout: MacIDEAWindowLayout {
        let activeModel = projectSessions.activeModel
        if activeModel.standaloneFileURL != nil { return .standalone }
        return activeModel.workspaceURL == nil ? .welcome : .workspace
    }

}

private struct ProjectSessionContent: View {
    let session: AppModel
    let layout: MacIDEAWindowLayout
    let isActive: Bool

    var body: some View {
        Group {
            switch layout {
            case .standalone: StandaloneEditorView()
            case .welcome: WelcomeView()
            case .workspace: WorkbenchView()
            }
        }
        .environmentObject(session)
        .environmentObject(session.editorChrome)
        .environmentObject(session.editorDiagnosticsStore)
        .opacity(isActive ? 1 : 0)
        .allowsHitTesting(isActive)
        .accessibilityHidden(!isActive)
        .zIndex(isActive ? 1 : 0)
    }
}

private struct ActiveSessionChrome: View {
    let windowID: UUID?
    let windowPresentation: ProjectWindowPresentation?
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var projectSessions: ProjectSessionManager

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .background(
                WindowCloseGuard(
                    projectSessions: projectSessions,
                    layout: windowLayout,
                    title: windowTitle,
                    windowID: windowID,
                    windowPresentation: windowPresentation
                )
            )
            .navigationTitle(windowTitle ?? "MacIDEA")
            .onReceive(model.$isSettingsPresented) { isPresented in
                guard isPresented else { return }
                openWindow(id: MacIDEAWindowID.settings)
            }
            .sheet(isPresented: $model.isCloneRepositoryPresented) {
                CloneRepositoryView()
                    .environmentObject(model)
            }
            .sheet(item: $model.localHistoryRequest) { request in
                LocalHistoryView(request: request)
                    .environmentObject(model)
            }
            .sheet(item: $model.projectLocalHistoryRequest) { request in
                ProjectLocalHistoryView(request: request)
                    .environmentObject(model)
            }
            .confirmationDialog(
                "Close Running Terminal?",
                isPresented: terminalCloseConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Close Terminal", role: .destructive) {
                    model.confirmTerminalClose()
                }
                Button("Cancel", role: .cancel) {
                    model.cancelTerminalClose()
                }
            } message: {
                Text("Closing this terminal will stop its shell and any running command.")
            }
    }

    private var windowLayout: MacIDEAWindowLayout {
        let activeModel = projectSessions.activeModel
        if activeModel.standaloneFileURL != nil { return .standalone }
        return activeModel.workspaceURL == nil ? .welcome : .workspace
    }

    private var terminalCloseConfirmationPresented: Binding<Bool> {
        Binding(
            get: { model.pendingTerminalCloseSessionID != nil },
            set: { isPresented in
                if !isPresented {
                    model.cancelTerminalClose()
                }
            }
        )
    }

    private var windowTitle: String? {
        if windowLayout == .standalone {
            return projectSessions.activeModel.standaloneFileURL?.lastPathComponent ?? "MacIDEA"
        }
        if windowLayout == .workspace {
            let project = model.workspaceURL?.lastPathComponent ?? "MacIDEA"
            if let document = model.activeDocument { return "\(project) – \(document.displayName)" }
            return project
        }
        return String(
            localized: "Welcome to MacIDEA",
            bundle: .main,
            locale: model.settings.language.locale
        )
    }
}

private struct WindowCloseGuard: NSViewRepresentable {
    let projectSessions: ProjectSessionManager
    let layout: MacIDEAWindowLayout
    let title: String?
    let windowID: UUID?
    let windowPresentation: ProjectWindowPresentation?

    func makeCoordinator() -> MacIDEAWindowCoordinator {
        MacIDEAWindowCoordinator(
            projectSessions: projectSessions,
            windowID: windowID,
            windowPresentation: windowPresentation
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window, layout: layout, title: title)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.projectSessions = projectSessions
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window, layout: layout, title: title)
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: MacIDEAWindowCoordinator) {
        coordinator.detach()
    }
}

enum MacIDEAWindowLayout: Equatable {
    case welcome
    case workspace
    case standalone

    static let welcomeContentSize = NSSize(width: 900, height: 620)
    static let workspaceContentSize = NSSize(width: 1440, height: 900)
    static let standaloneContentSize = NSSize(width: 1200, height: 760)
    static let standaloneMinimumContentSize = NSSize(width: 760, height: 480)
    static let standaloneMaximumContentSize = NSSize(width: 1200, height: 820)
    static let screenMargin: CGFloat = 12

    var contentSize: NSSize {
        switch self {
        case .welcome: Self.welcomeContentSize
        case .workspace: Self.workspaceContentSize
        case .standalone: Self.standaloneContentSize
        }
    }

    var minimumContentSize: NSSize {
        switch self {
        case .welcome: NSSize(width: 820, height: 560)
        case .workspace: NSSize(width: 980, height: 640)
        case .standalone: Self.standaloneMinimumContentSize
        }
    }

    static func standaloneContentSize(fitting visibleFrame: NSRect) -> NSSize {
        NSSize(
            width: min(
                max(visibleFrame.width * 0.65, standaloneMinimumContentSize.width),
                standaloneMaximumContentSize.width
            ),
            height: min(
                max(visibleFrame.height * 0.72, standaloneMinimumContentSize.height),
                standaloneMaximumContentSize.height
            )
        )
    }
    static func frame(_ targetFrame: NSRect, fitting visibleFrame: NSRect) -> NSRect {
        let availableFrame = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        var fittedFrame = targetFrame
        fittedFrame.size.width = min(fittedFrame.width, availableFrame.width)
        fittedFrame.size.height = min(fittedFrame.height, availableFrame.height)
        fittedFrame.origin.x = min(
            max(fittedFrame.origin.x, availableFrame.minX),
            availableFrame.maxX - fittedFrame.width
        )
        fittedFrame.origin.y = min(
            max(fittedFrame.origin.y, availableFrame.minY),
            availableFrame.maxY - fittedFrame.height
        )
        return fittedFrame
    }
}

@MainActor
protocol ProjectWindowSessionHandling: UnsavedDocumentHandling {
    var hasActiveProject: Bool { get }
    var hasActiveStandaloneFile: Bool { get }
    func closeActiveProject()
    func requestCloseActiveWorkbenchItem() -> Bool
    func requestCloseActiveSession() -> Bool
    func resetForProjectWindowClose() async
    func stopAllSessions() async
}

extension ProjectSessionManager: ProjectWindowSessionHandling {
    var hasActiveProject: Bool {
        activeModel.workspaceURL != nil
    }

    var hasActiveStandaloneFile: Bool {
        activeModel.standaloneFileURL != nil
    }
}

@MainActor
final class MacIDEAWindowCoordinator: NSObject, NSWindowDelegate {
    private enum NativeWindowCloseIntent {
        case commandW
        case projectCleanupCompleted
    }

    var projectSessions: any ProjectWindowSessionHandling
    weak var window: NSWindow?
    private var layout: MacIDEAWindowLayout?
    private var restoredWorkspaceFrame: NSRect?
    private var closeCommandMonitor: Any?
    private var pendingNativeWindowCloseIntent: NativeWindowCloseIntent?
    private var nativeWindowCloseTask: Task<Void, Never>?
    private let confirmUnsavedDocuments: @MainActor (any UnsavedDocumentHandling) async -> Bool
    private var isDetached = false
    private let windowID: UUID?
    private let windowPresentation: ProjectWindowPresentation?

    init(
        projectSessions: any ProjectWindowSessionHandling,
        windowID: UUID? = nil,
        windowPresentation: ProjectWindowPresentation? = nil,
        confirmUnsavedDocuments: @escaping @MainActor (any UnsavedDocumentHandling) async -> Bool = {
            await MacIDEAAppDelegate.confirmUnsavedDocuments(
                for: $0,
                context: .projectWindowClose
            )
        }
    ) {
        self.projectSessions = projectSessions
        self.windowID = windowID
        self.windowPresentation = windowPresentation
        self.confirmUnsavedDocuments = confirmUnsavedDocuments
    }

    func attach(to window: NSWindow?, layout: MacIDEAWindowLayout, title: String? = nil) {
        guard !isDetached, let window else { return }
        if self.window !== window {
            stopMonitoringCloseCommand()
            self.window = window
            window.delegate = self
            self.layout = nil
            restoredWorkspaceFrame = nil
            startMonitoringCloseCommand()
        }
        applyChrome(layout, title: title, to: window)
        let attachment = windowID.flatMap { windowPresentation?.attach(window, id: $0, layout: layout) }
        if attachment?.wasClosed == true { return }
        applyFrameIfNeeded(for: layout, to: window, attachment: attachment)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let windowID { windowPresentation?.activate(windowID) }
    }

    func windowWillClose(_ notification: Notification) {
        if let windowID { windowPresentation?.closed(windowID) }
        stopMonitoringCloseCommand()
    }

    func toggleWorkspaceZoom() {
        guard let visibleFrame = (window?.screen ?? NSScreen.main)?.visibleFrame else { return }
        toggleWorkspaceZoom(fitting: visibleFrame)
    }

    func toggleWorkspaceZoom(fitting visibleFrame: NSRect) {
        guard layout == .workspace, let window else { return }

        let targetFrame: NSRect
        if Self.framesMatch(window.frame, visibleFrame) {
            targetFrame = restoredWorkspaceFrame.map {
                MacIDEAWindowLayout.frame($0, fitting: visibleFrame)
            } ?? defaultWorkspaceFrame(for: window, fitting: visibleFrame)
            restoredWorkspaceFrame = nil
        } else {
            restoredWorkspaceFrame = window.frame
            targetFrame = visibleFrame
        }
        window.setFrame(targetFrame, display: true, animate: window.isVisible)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if case .projectCleanupCompleted? = pendingNativeWindowCloseIntent {
            pendingNativeWindowCloseIntent = nil
            return true
        }
        guard nativeWindowCloseTask == nil else { return false }
        if case .commandW? = pendingNativeWindowCloseIntent {
            pendingNativeWindowCloseIntent = nil
            closeWindowAfterProjectCleanup(sender)
            return false
        }
        if projectSessions.hasActiveProject || projectSessions.hasActiveStandaloneFile {
            if windowPresentation != nil {
                closeWindowAfterProjectCleanup(sender)
                return false
            }
            return projectSessions.requestCloseActiveSession()
        }
        return true
    }

    func performCloseCommand() {
        guard let window else { return }
        guard nativeWindowCloseTask == nil else { return }
        guard !projectSessions.requestCloseActiveWorkbenchItem() else { return }
        pendingNativeWindowCloseIntent = .commandW
        defer { pendingNativeWindowCloseIntent = nil }
        window.performClose(nil)
    }

    private func closeWindowAfterProjectCleanup(_ sender: NSWindow) {
        guard nativeWindowCloseTask == nil else { return }
        let projectSessions = projectSessions
        let preservesNativeTabGroup = windowPresentation != nil
        nativeWindowCloseTask = Task { @MainActor [weak self, weak sender] in
            guard let self else { return }
            defer { self.nativeWindowCloseTask = nil }
            guard await self.confirmUnsavedDocuments(projectSessions), !self.isDetached else { return }
            if preservesNativeTabGroup {
                // Keep the scene identity until AppKit selects the remaining native tab.
                await projectSessions.stopAllSessions()
            } else {
                await projectSessions.resetForProjectWindowClose()
            }
            guard !self.isDetached,
                  let sender,
                  self.window === sender else { return }
            self.pendingNativeWindowCloseIntent = .projectCleanupCompleted
            defer { self.pendingNativeWindowCloseIntent = nil }
            sender.performClose(nil)
        }
    }

    private func startMonitoringCloseCommand() {
        guard closeCommandMonitor == nil else { return }
        closeCommandMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            guard let self, Self.isCloseCommand(event, for: self.window) else { return event }
            self.performCloseCommand()
            return nil
        }
    }

    func stopMonitoringCloseCommand() {
        guard let closeCommandMonitor else { return }
        NSEvent.removeMonitor(closeCommandMonitor)
        self.closeCommandMonitor = nil
    }

    func detach() {
        isDetached = true
        stopMonitoringCloseCommand()
        window = nil
    }

    static func isCloseCommand(_ event: NSEvent, for window: NSWindow?) -> Bool {
        guard event.type == .keyDown,
              !event.isARepeat,
              event.window === window,
              event.charactersIgnoringModifiers?.lowercased() == "w" else {
            return false
        }
        let closeModifiers = event.modifierFlags.intersection([
            .command, .control, .option, .shift
        ])
        return closeModifiers == .command
    }

    deinit {
        if let closeCommandMonitor {
            NSEvent.removeMonitor(closeCommandMonitor)
        }
    }

    private func applyChrome(_ layout: MacIDEAWindowLayout, title: String?, to window: NSWindow) {
        if window.contentMinSize != layout.minimumContentSize {
            window.contentMinSize = layout.minimumContentSize
        }
        if let title {
            if window.title != title { window.title = title }
            // SwiftUI can reset the scene title when focus changes. Give AppKit's
            // project tab its own title and let AppKit resolve selected text colors.
            // Assign once even if AppKit's default mirrors window.title: this
            // establishes an independent project-tab title before SwiftUI resets it.
            if self.layout != layout || window.tab.title != title { window.tab.title = title }
            if layout == .workspace {
                let attributedTitle = NSAttributedString(string: title, attributes: [
                    .font: NSFont.systemFont(ofSize: MacIDEATheme.Metrics.projectTabFontSize)
                ])
                if window.tab.attributedTitle != attributedTitle {
                    window.tab.attributedTitle = attributedTitle
                }
            } else if window.tab.attributedTitle != nil {
                window.tab.attributedTitle = nil
            }
            // Keep SwiftUI's full-size titlebar hosting hierarchy stable when
            // the scene changes appearance or joins a native tab group.
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            let visibility: NSWindow.TitleVisibility = layout == .workspace ? .hidden : .visible
            if window.titleVisibility != visibility { window.titleVisibility = visibility }
        } else {
            if !window.title.isEmpty { window.title = "" }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        }
    }

    private func applyFrameIfNeeded(
        for layout: MacIDEAWindowLayout,
        to window: NSWindow,
        attachment: ProjectWindowPresentation.AttachmentResult?
    ) {
        guard self.layout != layout else { return }

        let shouldAnimate = self.layout != nil && window.isVisible
        self.layout = layout

        // Preserve user-enlarged / zoomed frames when:
        // 1. SwiftUI recreated the view/coordinator for a window that already applied this layout
        //    (e.g., language hot-switching);
        // 2. A newly opened project tab joined a parent window's tab group; or
        // 3. The window already belongs to a multi-tab group whose shared frame must stay intact.
        if attachment?.previousLayout == layout
            || attachment?.joinedParentTabGroup == true
            || (window.tabbedWindows?.count ?? 0) > 1 {
            return
        }

        restoredWorkspaceFrame = nil

        let currentFrame = window.frame
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame
        let targetContentSize: NSSize
        if layout == .standalone, let visibleFrame {
            targetContentSize = MacIDEAWindowLayout.standaloneContentSize(fitting: visibleFrame)
        } else {
            targetContentSize = layout.contentSize
        }
        let targetContentRect = NSRect(origin: .zero, size: targetContentSize)
        var targetFrame = window.frameRect(forContentRect: targetContentRect)
        targetFrame.origin = NSPoint(
            x: currentFrame.midX - targetFrame.width / 2,
            y: currentFrame.midY - targetFrame.height / 2
        )
        if let visibleFrame {
            targetFrame = MacIDEAWindowLayout.frame(targetFrame, fitting: visibleFrame)
        }
        window.setFrame(targetFrame, display: true, animate: shouldAnimate)
    }

    private func defaultWorkspaceFrame(for window: NSWindow, fitting visibleFrame: NSRect) -> NSRect {
        let targetContentRect = NSRect(origin: .zero, size: MacIDEAWindowLayout.workspace.contentSize)
        var targetFrame = window.frameRect(forContentRect: targetContentRect)
        targetFrame.origin = NSPoint(
            x: visibleFrame.midX - targetFrame.width / 2,
            y: visibleFrame.midY - targetFrame.height / 2
        )
        return MacIDEAWindowLayout.frame(targetFrame, fitting: visibleFrame)
    }

    private static func framesMatch(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        let tolerance: CGFloat = 1
        return abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }
}
