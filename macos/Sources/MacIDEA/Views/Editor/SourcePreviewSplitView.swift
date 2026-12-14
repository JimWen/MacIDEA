import SwiftUI

/// Keeps source/preview resizing local while both panes retain their minimum usable width.
struct SourcePreviewSplitView<Editor: View, Preview: View>: View {
    let editor: Editor
    let preview: Preview

    var mode: DocumentPreviewMode = .split

    var body: some View {
        GeometryReader { geometry in
            let available = max(0, geometry.size.width - SplitHandleView.thickness)
            let minimum = min(200, available / 2)
            MacIDEASplitPaneView(
                axis: .horizontal,
                placement: .trailing,
                defaultSize: available / 2,
                minimum: mode == .preview ? geometry.size.width : minimum,
                maximum: mode == .preview ? geometry.size.width : max(minimum, available - minimum),
                flexibleMinimum: mode == .split ? minimum : 0,
                isSizedPaneVisible: mode != .editor,
                showsHandle: mode == .split,
                sized: { preview },
                flexible: { editor.clipped().allowsHitTesting(mode != .preview).accessibilityHidden(mode == .preview) }
            )
        }
    }
}

/// Keeps the native source view and the last Markdown web view at fixed structural
/// positions. Hidden Markdown work is paused, and closing its tab releases the surface.
struct DocumentPreviewPanes<Editor: View>: View {
    @EnvironmentObject private var model: AppModel
    @State private var lastMarkdownID: UUID?
    @State private var channels = ScrollChannels()
    let document: EditorDocument
    let kind: EditorDocumentPreviewKind?
    let mode: DocumentPreviewMode
    let closePreview: () -> Void
    @ViewBuilder let editor: (MarkdownPreviewScrollChannel?, Bool) -> Editor

    @MainActor
    private final class ScrollChannels {
        private var channels: [UUID: MarkdownPreviewScrollChannel] = [:]

        func channel(for id: UUID) -> MarkdownPreviewScrollChannel {
            if let existing = channels[id] { return existing }
            let channel = MarkdownPreviewScrollChannel()
            channels[id] = channel
            return channel
        }

        func retain(_ ids: Set<UUID>) {
            channels = channels.filter { ids.contains($0.key) }
        }
    }

    var body: some View {
        let showMarkdown = kind == .markdown && mode != .editor
        let markdown = showMarkdown ? document : model.openDocuments.first { $0.id == lastMarkdownID }
        let sync = showMarkdown && mode == .split ? channels.channel(for: document.id) : nil
        SourcePreviewSplitView(
            editor: editor(sync, mode != .preview),
            preview: ZStack {
                if let markdown, !model.suppressIdlePreviews {
                    MarkdownPreviewView(
                        document: markdown,
                        workspaceURL: model.workspaceURL,
                        renderer: model.services.markdownRenderer,
                        scrollChannel: sync,
                        isVisible: showMarkdown
                    )
                    .opacity(showMarkdown ? 1 : 0)
                    .allowsHitTesting(showMarkdown)
                    .accessibilityHidden(!showMarkdown)
                }
                if mode != .editor && !model.suppressIdlePreviews {
                    switch kind {
                    case .html: HTMLPreviewView(document: document, onClosePreview: closePreview)
                    case .svg: SVGPreviewView(document: document, onClosePreview: closePreview)
                    default: EmptyView()
                    }
                }
            },
            mode: mode
        )
        .onAppear { if showMarkdown { lastMarkdownID = document.id } }
        .onChange(of: showMarkdown ? document.id : nil) { id in
            if let id { lastMarkdownID = id }
        }
        .onChange(of: model.openDocuments.map(\.id)) { ids in
            channels.retain(Set(ids))
            if let lastMarkdownID, !ids.contains(lastMarkdownID) { self.lastMarkdownID = nil }
        }
    }
}
