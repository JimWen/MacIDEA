import Foundation
import SwiftUI

enum MarkdownPreviewDebounce {
    static func nanoseconds(forByteCount byteCount: Int) -> UInt64 {
        switch byteCount {
        case ..<16_384:
            120_000_000
        case ..<131_072:
            220_000_000
        default:
            360_000_000
        }
    }
}

/// Retains completed render results across preview and tab lifetimes.
@MainActor
final class MarkdownPreviewHTMLCache {
    struct Key: Hashable {
        let documentID: UUID
        let revision: UInt64
        let themeKey: String
    }

    static let shared = MarkdownPreviewHTMLCache()
    private let countLimit: Int
    private let byteLimit: Int
    private var entries: [(key: Key, html: String, bytes: Int)] = []
    private var bytes = 0

    init(countLimit: Int = 8, byteLimit: Int = 4 * 1_024 * 1_024) {
        self.countLimit = countLimit
        self.byteLimit = byteLimit
    }

    func html(for key: Key) -> String? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.html
    }

    func store(_ html: String, for key: Key) {
        if let index = entries.firstIndex(where: { $0.key == key }) {
            bytes -= entries.remove(at: index).bytes
        }
        let size = html.utf8.count
        guard size <= byteLimit, countLimit > 0 else { return }
        while entries.count >= countLimit || bytes + size > byteLimit {
            bytes -= entries.removeFirst().bytes
        }
        entries.append((key, html, size))
        bytes += size
    }
}

struct MarkdownPreviewView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var document: EditorDocument
    let workspaceURL: URL?
    let renderer: any MarkdownRendering
    var scrollChannel: MarkdownPreviewScrollChannel? = nil
    var isVisible = true
    var surface: MarkdownPreviewSurface? = nil
    @State private var html = ""
    @State private var renderedDocumentID: UUID?
    @State private var errorMessage: String?
    @State private var observedRevision: UInt64 = 0
    @State private var retry = 0

    private struct Request: Equatable {
        let key: MarkdownPreviewHTMLCache.Key
        let retry: Int
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let resolvedTheme = MacIDEATheme.resolvedUITheme(isDark: isDark)
        let resolvedScheme = settings.resolvedEditorColorScheme(isDark: isDark)
        let cssVariables = resolvedScheme.markdownCSSVariables(
            uiTheme: resolvedTheme,
            isDarkAppearance: isDark
        )
        let themeKey = "\(resolvedTheme.rawValue)|\(resolvedScheme.id)|\(settings.themeRevision)|\(isDark ? "dark" : "light")"
        let key = MarkdownPreviewHTMLCache.Key(documentID: document.id,
            revision: document.bufferRevision, themeKey: themeKey)
        // Reading this state invalidates the body only for edits to this document.
        let _ = observedRevision
        ZStack {
            MarkdownPreviewWebView(
                payload: .init(
                    html: renderedDocumentID == document.id ? html : "",
                    documentID: document.id,
                    documentURL: document.url,
                    workspaceURL: workspaceURL,
                    appearance: resolvedScheme.isDark ? "dark" : "light",
                    themeKey: themeKey,
                    cssVariables: cssVariables
                ),
                widthPreference: settings.markdownPreviewWidth,
                scrollChannel: isVisible ? scrollChannel : nil,
                surface: surface
            )

            if renderedDocumentID != document.id {
                ProgressView()
                    .controlSize(.small)
                    .padding(12)
                    .background(MacIDEATheme.editor.opacity(0.92))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if let errorMessage {
                VStack(spacing: 9) {
                    Text("Preview unavailable")
                        .font(.system(size: 13, weight: .semibold))
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                    Button("Retry") {
                        retry &+= 1
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                }
                .padding(16)
                .frame(maxWidth: 360)
                .background(MacIDEATheme.editor.opacity(0.96))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(MacIDEATheme.divider, lineWidth: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
        }
        .background(MacIDEATheme.editor)
        .onReceive(document.textDidChange) {
            observedRevision = document.bufferRevision
        }
        .task(id: isVisible ? Request(key: key, retry: retry) : nil) {
            guard isVisible else { return }
            if let cached = MarkdownPreviewHTMLCache.shared.html(for: key) {
                html = cached
                renderedDocumentID = document.id
                errorMessage = nil
                return
            }
            do {
                let source = document.text
                if renderedDocumentID == document.id && errorMessage == nil {
                    try await Task.sleep(nanoseconds: MarkdownPreviewDebounce.nanoseconds(forByteCount: source.utf8.count))
                }
                try Task.checkCancellation()
                let rendered = try await renderer.render(source)
                try Task.checkCancellation()
                guard document.bufferRevision == key.revision else { return }
                MarkdownPreviewHTMLCache.shared.store(rendered.html, for: key)
                html = rendered.html
                errorMessage = nil
                renderedDocumentID = document.id
            } catch {
                guard !Task.isCancelled, document.bufferRevision == key.revision else { return }
                if renderedDocumentID != document.id { html = "" }
                errorMessage = error.localizedDescription
                renderedDocumentID = document.id
            }
        }
    }
}
