import AppKit
import SwiftUI

/// Caches native macOS application icons for discovered web browsers to avoid
/// per-frame `NSWorkspace` filesystem lookups during editor scrolling or hover.
@MainActor
enum WebBrowserIconCache {
    private static var iconsByPath: [String: NSImage] = [:]

    static func icon(for applicationURL: URL) -> NSImage {
        let key = applicationURL.standardizedFileURL.path
        if let cached = iconsByPath[key] {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: key)
        image.size = NSSize(width: 16, height: 16)
        iconsByPath[key] = image
        return image
    }
}

/// GoLand / WebStorm-style floating browser popup anchored at the top-right corner
/// of HTML editors whenever the Web Support or HTML Support plugin is enabled.
/// Offers one-click launch into any installed macOS browser (via the local live
/// HTTP preview server), a Built-in Live Preview split toggle, and Copy Local URL.
struct HTMLBrowserFloatingBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var chrome: EditorChromeModel

    let document: EditorDocument
    let previewMode: DocumentPreviewMode
    let onToggleBuiltInPreview: () -> Void

    @State private var isBarHovered = false
    @State private var hoveredItemID: String?
    @State private var copiedURLFeedback = false
    @State private var cachedBrowsers: [InstalledWebBrowser] = []

    private var isVisible: Bool {
        !chrome.isFindBarVisible
            && model.isWebPreviewEnabled
            && settings.showHTMLBrowserPopupInEditor
            && WebLanguageScope.isHTMLPreviewable(document.url)
    }

    var body: some View {
        if isVisible {
            barContent
                .opacity(isBarHovered ? 1.0 : 0.88)
                .animation(.easeOut(duration: 0.14), value: isBarHovered)
                .onHover { hovering in
                    isBarHovered = hovering
                }
                .onAppear {
                    refreshBrowsersIfNeeded()
                }
                .onChange(of: document.id) { _ in
                    copiedURLFeedback = false
                }
        }
    }

    private var barContent: some View {
        HStack(spacing: 3) {
            if cachedBrowsers.isEmpty {
                browserFallbackButton
            } else {
                ForEach(cachedBrowsers.prefix(6)) { browser in
                    browserButton(browser)
                }
            }

            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)

            builtInPreviewButton
            copyPreviewURLButton
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(MacIDEATheme.toolHeader.opacity(0.95))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(MacIDEATheme.divider, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.14), radius: 5, x: 0, y: 2)
    }

    private func browserButton(_ browser: InstalledWebBrowser) -> some View {
        let itemID = "browser:\(browser.bundleIdentifier)"
        let isHovered = hoveredItemID == itemID
        return Button {
            model.openDocumentInWebBrowser(document, bundleIdentifier: browser.bundleIdentifier)
        } label: {
            Image(nsImage: WebBrowserIconCache.icon(for: browser.applicationURL))
                .interpolation(.high)
                .resizable()
                .frame(width: 16, height: 16)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isHovered ? MacIDEATheme.hoverBackground : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .onHover { hovering in
            hoveredItemID = hovering ? itemID : (hoveredItemID == itemID ? nil : hoveredItemID)
        }
        .help(String(format: NSLocalizedString("Open in %@", comment: ""), browser.displayName))
        .accessibilityLabel(String(format: NSLocalizedString("Open in %@", comment: ""), browser.displayName))
    }

    private var browserFallbackButton: some View {
        let itemID = "browser:default"
        let isHovered = hoveredItemID == itemID
        return Button {
            model.openDocumentInWebBrowser(document, bundleIdentifier: nil)
        } label: {
            Image(systemName: "globe")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isHovered ? MacIDEATheme.hoverBackground : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .onHover { hovering in
            hoveredItemID = hovering ? itemID : (hoveredItemID == itemID ? nil : hoveredItemID)
        }
        .help("Open in Browser")
        .accessibilityLabel("Open in Browser")
    }

    private var builtInPreviewButton: some View {
        let itemID = "builtin-preview"
        let isHovered = hoveredItemID == itemID
        let isPreviewOpen = previewMode != .editor
        return Button {
            onToggleBuiltInPreview()
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isPreviewOpen ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(
                            isPreviewOpen
                                ? MacIDEATheme.accent.opacity(0.14)
                                : (isHovered ? MacIDEATheme.hoverBackground : Color.clear)
                        )
                )
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .onHover { hovering in
            hoveredItemID = hovering ? itemID : (hoveredItemID == itemID ? nil : hoveredItemID)
        }
        .help(isPreviewOpen ? "Hide Built-in HTML Preview" : "Open Built-in HTML Preview")
        .accessibilityLabel(isPreviewOpen ? "Hide Built-in HTML Preview" : "Open Built-in HTML Preview")
    }

    private var copyPreviewURLButton: some View {
        let itemID = "copy-url"
        let isHovered = hoveredItemID == itemID
        return Button {
            model.copyWebPreviewURL(for: document)
            copiedURLFeedback = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                copiedURLFeedback = false
            }
        } label: {
            Image(systemName: copiedURLFeedback ? "checkmark" : "link")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(copiedURLFeedback ? Color.green : MacIDEATheme.secondaryText)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isHovered ? MacIDEATheme.hoverBackground : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .onHover { hovering in
            hoveredItemID = hovering ? itemID : (hoveredItemID == itemID ? nil : hoveredItemID)
        }
        .help("Copy Local Preview URL")
        .accessibilityLabel("Copy Local Preview URL")
    }

    private func refreshBrowsersIfNeeded() {
        if cachedBrowsers.isEmpty {
            cachedBrowsers = model.installedWebBrowsers
        }
    }
}
