import AppKit
import MacIDEACoreContracts
import SwiftUI

/// Dedicated non-modal About MacIDEA window showing version, release date,
/// build timestamp, Git revision, runtime architecture, and quick actions.
@MainActor
final class MacIDEAAboutWindowController: NSObject, NSWindowDelegate {
    static let shared = MacIDEAAboutWindowController()

    private var window: NSWindow?

    func present(
        settings: AppSettings,
        updates: UpdateChecker,
        localization: MacIDEALocalizationCenter? = nil,
        info: MacIDEAAboutInfo = .current
    ) {
        let localization = localization ?? .shared
        let targetWindow: NSWindow
        if let existing = window {
            targetWindow = existing
        } else {
            let panel = AboutKeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 384),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.isMovableByWindowBackground = true
            panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
            panel.standardWindowButton(.zoomButton)?.isHidden = true
            panel.collectionBehavior.insert(.moveToActiveSpace)
            panel.delegate = self
            window = panel
            targetWindow = panel
        }

        let rootView = AboutMacIDEAView(
            info: info,
            settings: settings,
            updates: updates,
            localization: localization,
            onClose: { [weak targetWindow] in
                targetWindow?.performClose(nil)
            }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 520, height: 384)
        targetWindow.contentView = hostingView
        targetWindow.setContentSize(NSSize(width: 520, height: 384))
        targetWindow.title = L10n.string("About MacIDEA")
        targetWindow.appearance = settings.themePreference.windowAppearance

        position(targetWindow)
        targetWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.performClose(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === window {
            window = nil
        }
    }

    private func position(_ targetWindow: NSWindow) {
        let anchorWindow = NSApp.orderedWindows.first {
            $0 !== targetWindow && $0.isVisible && !$0.isMiniaturized && $0.level == .normal
        }
        if let anchorWindow, let screen = anchorWindow.screen {
            var frame = targetWindow.frame
            frame.origin = NSPoint(
                x: anchorWindow.frame.midX - frame.width / 2,
                y: anchorWindow.frame.midY - frame.height / 2
            )
            targetWindow.setFrame(
                MacIDEAWindowLayout.frame(frame, fitting: screen.visibleFrame),
                display: false
            )
        } else {
            targetWindow.center()
        }
    }
}

private final class AboutKeyWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

struct AboutMacIDEAView: View {
    let info: MacIDEAAboutInfo
    @ObservedObject var settings: AppSettings
    @ObservedObject var updates: UpdateChecker
    @ObservedObject var localization: MacIDEALocalizationCenter
    let onClose: () -> Void

    @State private var copiedVersionInfo = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection
            metadataCard
            attributionFooter
            Spacer(minLength: 0)
            actionBar
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 18)
        .frame(width: 520, height: 384, alignment: .topLeading)
        .background(MacIDEATheme.editor)
        .preferredColorScheme(settings.themePreference.preferredColorScheme)
        .environment(\.locale, Locale(identifier: localization.activeLocaleID))
        .id(localization.viewIdentity)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 16) {
            MacIDEAIcons.appLogo(size: 64)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(info.appName)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                    Text("v\(info.version)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(MacIDEATheme.accent.opacity(0.14))
                        .clipShape(Capsule())
                }
                Text(L10n.string("Lightweight Native macOS IDE for AI Agent Collaboration"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private var metadataCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            metadataRow(
                label: L10n.string("Version"),
                value: "\(info.version) (\(L10n.string("Build")) \(info.buildNumber))"
            )
            if let releaseDate = info.releaseDate {
                metadataRow(
                    label: L10n.string("Release Date"),
                    value: releaseDate
                )
            }
            if let built = info.formattedBuildTimestamp ?? info.buildTimestampRaw {
                metadataRow(
                    label: L10n.string("Build Time"),
                    value: built
                )
            }
            if let commit = info.commitSummary {
                metadataRow(
                    label: L10n.string("Build Commit"),
                    value: commit,
                    monospaced: true
                )
            }
            metadataRow(
                label: L10n.string("Runtime"),
                value: "macOS \(info.macOSVersion) · \(info.architecture)"
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacIDEATheme.raised.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
        )
    }

    private func metadataRow(
        label: String,
        value: String,
        monospaced: Bool = false
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(monospaced ? .system(size: 12, design: .monospaced) : .system(size: 12))
                .foregroundStyle(MacIDEATheme.primaryText)
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    private var attributionFooter: some View {
        Text(L10n.string("Open-source under Apache-2.0 · Built on native AppKit & Rust Core · Acknowledging Lithe-IDEA & DBX"))
            .font(.system(size: 11))
            .foregroundStyle(MacIDEATheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            Button {
                copyVersionInfo()
            } label: {
                Label(
                    copiedVersionInfo
                        ? L10n.string("Copied")
                        : L10n.string("Copy Version Info"),
                    systemImage: copiedVersionInfo ? "checkmark" : "doc.on.doc"
                )
                .font(.system(size: 12))
            }
            .buttonStyle(MacIDEASecondaryButtonStyle())

            Button(L10n.string("Release Notes")) {
                NSWorkspace.shared.open(info.releaseNotesURL)
            }
            .buttonStyle(MacIDEASecondaryButtonStyle())

            Button("GitHub") {
                NSWorkspace.shared.open(info.homepageURL)
            }
            .buttonStyle(MacIDEASecondaryButtonStyle())

            Spacer(minLength: 0)

            Button(L10n.string("Check for Updates…")) {
                guard !updates.isChecking else { return }
                Task { await updates.checkForUpdates(manual: true) }
            }
            .buttonStyle(MacIDEAPrimaryButtonStyle())
            .disabled(updates.isChecking)
        }
    }

    private func copyVersionInfo() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info.copyableSummary, forType: .string)
        copiedVersionInfo = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            copiedVersionInfo = false
        }
    }
}
