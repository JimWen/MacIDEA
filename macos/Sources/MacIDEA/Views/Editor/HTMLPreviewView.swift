import Combine
import SwiftUI

enum HTMLPreviewViewportPreset: String, CaseIterable, Identifiable {
    case responsive
    case tablet
    case mobile

    var id: String { rawValue }

    var maxWidth: CGFloat? {
        switch self {
        case .responsive: return nil
        case .tablet: return 768
        case .mobile: return 390
        }
    }

    var symbolName: String {
        switch self {
        case .responsive: return "macwindow"
        case .tablet: return "ipad"
        case .mobile: return "iphone"
        }
    }

    var title: String {
        switch self {
        case .responsive: return "Responsive"
        case .tablet: return "Tablet (768px)"
        case .mobile: return "Mobile (390px)"
        }
    }
}

struct HTMLPreviewView: View {
    let document: EditorDocument
    var onClosePreview: (() -> Void)? = nil

    var body: some View {
        // A document switch replaces both the content subscription and WebKit
        // owner together. Split sizing remains in the surrounding container.
        HTMLPreviewDocumentView(document: document, onClosePreview: onClosePreview)
            .id(document.id)
    }
}

private struct HTMLPreviewDocumentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var document: EditorDocument
    let onClosePreview: (() -> Void)?
    @StateObject private var content: HTMLPreviewContent
    @State private var viewportPreset: HTMLPreviewViewportPreset = .responsive
    @State private var liveServerURL: URL?
    @State private var reloadRevision = 0
    @State private var cachedBrowsers: [InstalledWebBrowser] = []
    @State private var launchingBrowserID: String?
    @State private var launchPulseTask: Task<Void, Never>?

    init(document: EditorDocument, onClosePreview: (() -> Void)? = nil) {
        self.document = document
        self.onClosePreview = onClosePreview
        _content = StateObject(wrappedValue: HTMLPreviewContent(document: document))
    }

    var body: some View {
        VStack(spacing: 0) {
            previewToolbar
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            GeometryReader { geometry in
                let targetWidth = viewportPreset.maxWidth.map { min($0, max(240, geometry.size.width - 24)) }
                ZStack {
                    if targetWidth != nil {
                        MacIDEATheme.sidebar.opacity(0.6)
                    }
                    HTMLPreviewWebView(
                        payload: .init(
                            html: content.html,
                            documentURL: document.url,
                            liveServerURL: liveServerURL,
                            reloadRevision: reloadRevision
                        )
                    )
                    .frame(width: targetWidth)
                    .frame(maxWidth: targetWidth == nil ? .infinity : nil, maxHeight: .infinity)
                    .overlay {
                        if targetWidth != nil {
                            Rectangle()
                                .stroke(MacIDEATheme.divider, lineWidth: 1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(MacIDEATheme.editor)
        .onAppear {
            let appModel = model
            cachedBrowsers = appModel.installedWebBrowsers
            content.observe(document) { [weak appModel] changedURL in
                appModel?.scheduleWebPreviewLiveReload(for: changedURL)
            }
            Task { @MainActor in
                let resolved = await appModel.ensureWebPreviewURL(for: document)
                if resolved.scheme == "http" {
                    liveServerURL = resolved
                }
            }
        }
        .onChange(of: document.url) { _ in
            resetLaunchPulse()
            let appModel = model
            content.observe(document) { [weak appModel] changedURL in
                appModel?.scheduleWebPreviewLiveReload(for: changedURL)
            }
            Task { @MainActor in
                let resolved = await appModel.ensureWebPreviewURL(for: document)
                liveServerURL = resolved.scheme == "http" ? resolved : nil
            }
        }
        .onChange(of: settings.htmlPreviewLiveReloadEnabled) { enabled in
            model.services.webPreviewServer?.setLiveReloadEnabled(enabled)
            if enabled {
                model.syncSingleWebPreviewLiveBuffer(for: document.url)
                reloadRevision &+= 1
            }
        }
        .onDisappear {
            resetLaunchPulse()
            content.stopObserving()
        }
    }

    private var previewToolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(HTMLPreviewViewportPreset.allCases) { preset in
                    let isSelected = viewportPreset == preset
                    Button {
                        viewportPreset = preset
                    } label: {
                        Image(systemName: preset.symbolName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isSelected ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(isSelected ? MacIDEATheme.accent.opacity(0.14) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .macideaPointer()
                    .help(LocalizedStringKey(preset.title))
                    .accessibilityLabel(LocalizedStringKey(preset.title))
                }
            }

            Button {
                model.syncWebPreviewLiveBuffers()
                reloadRevision &+= 1
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .macideaPointer()
            .help("Reload Preview")
            .accessibilityLabel("Reload Preview")

            if let liveServerURL {
                Button {
                    model.copyWebPreviewURL(for: document)
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(settings.htmlPreviewLiveReloadEnabled ? Color.green : MacIDEATheme.secondaryText)
                            .frame(width: 6, height: 6)
                        Text(liveServerURL.absoluteString.replacingOccurrences(of: "http://", with: ""))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(MacIDEATheme.editor.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(MacIDEATheme.divider, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help("Copy Local Preview URL")
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                if cachedBrowsers.isEmpty {
                    let itemID = "browser:default"
                    Button {
                        triggerBrowserLaunch(id: itemID, bundleIdentifier: nil)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(
                        HTMLFloatingBarButtonStyle(
                            isHighlighted: launchingBrowserID == itemID,
                            buttonSize: 24,
                            cornerRadius: 5,
                            activeForegroundColor: MacIDEATheme.accent
                        )
                    )
                    .help("Open in Browser")
                    .accessibilityLabel("Open in Browser")
                } else {
                    ForEach(cachedBrowsers.prefix(4)) { browser in
                        let itemID = "browser:\(browser.bundleIdentifier)"
                        let tooltip = HTMLBrowserFloatingBar.browserTooltip(for: browser)
                        Button {
                            triggerBrowserLaunch(id: itemID, bundleIdentifier: browser.bundleIdentifier)
                        } label: {
                            WebBrowserIconView(browser: browser, pointSize: 14)
                        }
                        .buttonStyle(
                            HTMLFloatingBarButtonStyle(
                                isHighlighted: launchingBrowserID == itemID,
                                isBrandIcon: true,
                                buttonSize: 24,
                                cornerRadius: 5
                            )
                        )
                        .help(tooltip)
                        .accessibilityLabel(tooltip)
                    }
                }
            }

            if let onClosePreview {
                Rectangle()
                    .fill(MacIDEATheme.divider)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)

                Button(action: onClosePreview) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(
                    HTMLFloatingBarButtonStyle(
                        buttonSize: 22,
                        cornerRadius: 4
                    )
                )
                .help("Close Preview")
                .accessibilityLabel("Close Preview")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(MacIDEATheme.toolHeader)
    }

    private func triggerBrowserLaunch(id: String, bundleIdentifier: String?) {
        model.openDocumentInWebBrowser(document, bundleIdentifier: bundleIdentifier)
        launchPulseTask?.cancel()
        launchingBrowserID = id
        launchPulseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            if launchingBrowserID == id {
                launchingBrowserID = nil
            }
        }
    }

    private func resetLaunchPulse() {
        launchPulseTask?.cancel()
        launchPulseTask = nil
        launchingBrowserID = nil
    }
}

/// Debounces live editor changes before updating the WebKit document and
/// notifying connected SSE live-reload preview clients.
@MainActor
private final class HTMLPreviewContent: ObservableObject {
    @Published private(set) var html: String
    private var changes: AnyCancellable?

    init(document: EditorDocument) {
        html = document.text
    }

    func observe(_ document: EditorDocument, onLiveChange: ((URL) -> Void)? = nil) {
        stopObserving()
        update(document)
        changes = document.textDidChange
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self, weak document] _ in
                guard let document else { return }
                self?.update(document)
                onLiveChange?(document.url)
            }
    }

    func stopObserving() {
        changes?.cancel()
        changes = nil
    }

    private func update(_ document: EditorDocument) {
        html = document.text
    }
}
