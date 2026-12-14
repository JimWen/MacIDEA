import SwiftUI

enum EditorDocumentPreviewKind: Equatable, Sendable {
    case markdown
    case svg
    case html
}

/// Single source of truth for previewable document types and default view modes
/// shared between project workspaces (`EditorAreaView`) and standalone files (`StandaloneEditorView`).
enum EditorDocumentPreviewCapability {
    static func isMarkdownFile(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    static func isSVGFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "svg"
    }

    static func isHTMLFile(_ url: URL) -> Bool {
        WebLanguageScope.isHTMLPreviewable(url)
    }

    static func previewKind(for url: URL, isWebPreviewEnabled: Bool) -> EditorDocumentPreviewKind? {
        if isSVGFile(url) {
            return .svg
        }
        if isMarkdownFile(url) {
            return .markdown
        }
        if isHTMLFile(url) && isWebPreviewEnabled {
            return .html
        }
        return nil
    }

    static func defaultMode(for kind: EditorDocumentPreviewKind) -> DocumentPreviewMode {
        switch kind {
        case .svg:
            return .split
        case .markdown, .html:
            return .editor
        }
    }
}

/// GoLand-style three-button Editor / Editor and Preview / Preview switcher
/// anchored on the top-right edge of the editor tab bar.
struct DocumentPreviewModePicker: View {
    let selectedMode: DocumentPreviewMode
    let onSelect: (DocumentPreviewMode) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DocumentPreviewMode.allCases) { mode in
                let isSelected = selectedMode == mode
                Button {
                    onSelect(mode)
                } label: {
                    Image(systemName: mode.symbolName)
                        .font(.system(size: MacIDEATheme.Metrics.toolbarIconSize))
                        .foregroundStyle(isSelected ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                        .frame(width: 24, height: 24)
                        .macideaRowHover(
                            isActive: isSelected,
                            cornerRadius: 4,
                            activeBackground: MacIDEATheme.hoverBackground
                        )
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help(LocalizedStringKey(mode.title))
                .accessibilityLabel(LocalizedStringKey(mode.title))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background {
            if PerfBenchPreviewPicker.enabled { PerfBenchPreviewPicker(select: onSelect) }
        }
        .padding(.horizontal, 6)
        .frame(height: MacIDEATheme.Metrics.tabHeight)
    }
}

struct MarkdownPreviewWidthToggle: View {
    @ObservedObject var preference: MarkdownPreviewWidthPreference

    var body: some View {
        Button(action: preference.toggle) {
            Image(systemName: preference.mode == .wide
                  ? "arrow.left.and.right" : "arrow.right.and.left")
        }
        .macideaIconButton()
        .help(Text(preference.mode == .wide ? "Use narrow preview" : "Use wide preview"))
        .accessibilityLabel(Text("Preview width"))
        .accessibilityValue(Text(LocalizedStringKey(preference.mode.title)))
        .background {
            if PerfBenchPreviewPicker.enabled { PerfBenchWidthToggle(toggle: preference.toggle) }
        }
    }
}

struct PerfBenchWidthToggle: NSViewRepresentable {
    let toggle: () -> Void
    final class Target: NSView { var toggle: (() -> Void)? }
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.toggle = toggle }
}

/// Exposes the mounted picker's normal action to the isolated GUI benchmark.
struct PerfBenchPreviewPicker: NSViewRepresentable {
    static let enabled = getenv("MACIDEA_PERF_BENCH_SCENARIO") != nil
    let select: (DocumentPreviewMode) -> Void

    final class Target: NSView {
        var select: ((DocumentPreviewMode) -> Void)?
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.select = select }
}

/// Observes `EditorChromeModel` directly so Find/Replace (`⌘F` / `⌘R`) and Inline AI Edit (`⌘K`)
/// stay reactive in both project and standalone editors without requiring `AppModel.objectWillChange`.
struct EditorFindAndAIOverlay: View {
    @EnvironmentObject private var chrome: EditorChromeModel
    let inlineAIEditFeature: InlineAIEditFeatureModel

    var body: some View {
        VStack(spacing: 0) {
            if chrome.isFindBarVisible {
                FindBarView()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            InlineAIEditOverlay(feature: inlineAIEditFeature)
        }
    }
}

struct EditorExternalConflictBanner: View {
    let document: EditorDocument
    let onKeepEditor: () -> Void
    let onLoadDisk: () -> Void

    var body: some View {
        if document.hasExternalConflict {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MacIDEATheme.warning)
                Text(
                    LocalizedStringKey(
                        document.externalFileMissing
                            ? "This file was deleted outside MacIDEA. Your editor content is preserved."
                            : "This file changed outside MacIDEA while you had unsaved edits."
                    )
                )
                .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Button(
                    LocalizedStringKey(
                        document.externalFileMissing ? "Allow Recreating File" : "Keep Editor"
                    ),
                    action: onKeepEditor
                )
                .buttonStyle(.bordered)
                .macideaPointer()
                .controlSize(.small)
                Button("Load Disk Version", action: onLoadDisk)
                    .disabled(document.externalFileMissing)
                    .buttonStyle(.borderedProminent)
                    .macideaPointer()
                    .tint(MacIDEATheme.warning)
                    .controlSize(.small)
            }
            .foregroundStyle(MacIDEATheme.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Color.orange.opacity(0.10))
            Rectangle().fill(MacIDEATheme.warning.opacity(0.35)).frame(height: 1)
        }
    }
}

struct EditorFastLargeFileBanner: View {
    let byteCount: Int
    let lineCount: Int
    let maxLineLength: Int
    let onDismiss: () -> Void

    var body: some View {
        let sizeMB = Double(byteCount) / (1024.0 * 1024.0)
        HStack(spacing: 8) {
            Image(systemName: "gauge.with.needle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.orange)
            Text(
                String(
                    format: "Fast Large-File Mode (%.1f MB, %d lines, max line %d B) — LSP, folding, and soft wrap paused for responsiveness.",
                    sizeMB,
                    lineCount,
                    maxLineLength
                )
            )
            .font(.system(size: 11.5))
            .foregroundStyle(MacIDEATheme.primaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .buttonStyle(.plain)
            .macideaPointer()
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.11))
        .overlay(alignment: .bottom) {
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
        }
    }
}
