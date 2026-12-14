import AppKit
import WebKit

extension MacPerfBenchDriver {
    func switchMode(_ mode: DocumentPreviewMode, model: AppModel, window: NSWindow,
                    editorReady: (() -> Void)? = nil) async throws {
        guard let document = model.activeDocument else { throw Failure("Missing active Markdown document") }
        var picker: PerfBenchPreviewPicker.Target?
        try await wait("mounted Markdown picker") {
            picker = self.visibleView(PerfBenchPreviewPicker.Target.self, in: window.contentView)
            return picker?.select != nil
        }
        picker?.select?(mode)
        if mode == .editor || mode == .split {
            try await waitForEditor(document.url, in: model, window: window)
            if mode == .split {
                // The pooled editor may still be visible while SwiftUI schedules the
                // mode change. Require its actual replacement in the split hierarchy.
                try await wait("mounted split editor and preview") {
                    self.visibleView(WKWebView.self, in: window.contentView) != nil &&
                        self.editor(window, document: document) != nil
                }
                commitFrame(window)
                editorReady?()
            }
        }
        if mode == .editor {
            try await wait("editor-only presentation") {
                self.visibleView(WKWebView.self, in: window.contentView) == nil
            }
        } else {
            if mode == .preview {
                try await wait("preview-only presentation") { self.editor(window, document: document) == nil }
            }
            do { _ = try await readyPreview(window) }
            catch { throw Failure("\(mode.title): \(error.localizedDescription)") }
        }
        commitFrame(window)
    }

    func readyPreview(_ window: NSWindow) async throws -> WKWebView {
        // SwiftUI may replace the split WebView during navigation. Follow the currently
        // mounted view on each observation. buildTOC() runs after Mermaid rendering.
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var state = "waiting for template"
        while ContinuousClock.now < deadline {
            if let view = visibleView(WKWebView.self, in: window.contentView),
               !view.isLoading, view.url?.lastPathComponent == "index.html" {
                state = try await evaluate("""
                    if (!document.querySelector('#toc-list a')) return 'waiting for rendered headings';
                    if (![...document.querySelectorAll('#content img')].every(img => img.complete)) return 'waiting for images';
                    return 'ready';
                    """, in: view) as? String ?? "unknown DOM state"
                if state == "ready", view.window === window {
                    commitFrame(window)
                    return view
                }
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        throw Failure("Markdown preview timed out: \(state)")
    }

    private func evaluate(_ script: String, in view: WKWebView,
                          arguments: [String: Any] = [:]) async throws -> Any {
        // A stopped WebContent process may never resolve a page's Promise.
        // The callback and our main-actor deadline have independent lifetimes.
        var response: Result<Any, Error>?
        view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) {
            response = $0
        }
        try await wait("WebKit JavaScript completion") { response != nil }
        guard let response else { throw Failure("Missing JavaScript result") }
        return try response.get()
    }

    func widthCapability(_ webView: WKWebView) async throws -> Bool {
        try await evaluate("""
            return typeof window.MacIDEAPreview?.setLayoutMode === 'function'
                && typeof window.MacIDEAPreview?.stats === 'function';
            """, in: webView) as? Bool == true
    }

    func widthTransition(narrow: Bool, in webView: WKWebView) async throws -> (Double, Int, Int) {
        var deltas: [String: Int]?
        let ms = try await measure("markdown_width_mode_switch") {
            let result = try await evaluate("""
                const api = window.MacIDEAPreview;
                const {mermaidRenderCount: m, domPatchCount: d} = api.stats();
                await api.setLayoutMode(mode);
                await new Promise(requestAnimationFrame);
                const after = api.stats();
                const mermaid = after.mermaidRenderCount - m, patch = after.domPatchCount - d;
                if (![mermaid, patch].every(Number.isSafeInteger)) throw Error('Unavailable preview counters');
                return { mermaid, patch };
                """, in: webView, arguments: ["mode": narrow ? "narrow" : "wide"])
            deltas = result as? [String: Int]
        }
        guard let mermaid = deltas?["mermaid"], let patch = deltas?["patch"] else {
            throw Failure("Incomplete preview render statistics")
        }
        return (ms, mermaid, patch)
    }
}
