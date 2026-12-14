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
                // Require both rendered surfaces after the mode action.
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
        // Follow the visible view and wait for rich content in the initial viewport.
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var state = "waiting for template"
        while ContinuousClock.now < deadline {
            if let view = visibleView(WKWebView.self, in: window.contentView),
               !view.isLoading, view.url?.lastPathComponent == "index.html" {
                state = try await evaluate("""
                    if (!document.querySelector('#toc-list a')) return 'waiting for rendered headings';
                    if (![...document.querySelectorAll('#content img')].every(img => img.complete)) return 'waiting for images';
                    if ([...document.querySelectorAll('pre > code.language-mermaid')].some(code => {
                        const rect = code.getBoundingClientRect();
                        return rect.bottom >= -128 && rect.top <= innerHeight + 128;
                    })) return 'waiting for a visible diagram';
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
        guard let toggle = visibleView(PerfBenchWidthToggle.Target.self, in: webView.window?.contentView)?.toggle else {
            throw Failure("Missing mounted Markdown width toggle")
        }
        // Arm the observer before clicking. The measured action follows the same
        // preference change and WebKit bridge as the toolbar.
        _ = try await evaluate("""
            const root = document.documentElement;
            if (root.dataset.layout === mode) throw Error('Width transition must change layout');
            const before = window.MacIDEAPreview.stats();
            window.macideaBenchWidth = new Promise((resolve, reject) => {
                const observer = new MutationObserver(() => {
                    if (root.dataset.layout !== mode) return;
                    observer.disconnect();
                    requestAnimationFrame(() => {
                        clearTimeout(timeout);
                        const after = window.MacIDEAPreview.stats();
                        resolve({ mermaid: after.mermaidRenderCount - before.mermaidRenderCount,
                                  patch: after.domPatchCount - before.domPatchCount });
                    });
                });
                const timeout = setTimeout(() => {
                    observer.disconnect();
                    reject(Error('Width action did not reach a frame'));
                }, 5000);
                observer.observe(root, { attributes: true, attributeFilter: ['data-layout'] });
            });
            return true;
            """, in: webView, arguments: ["mode": narrow ? "narrow" : "wide"])
        var deltas: [String: Int]?
        let ms = try await measure("markdown_width_mode_switch") {
            toggle()
            deltas = try await evaluate("return await window.macideaBenchWidth", in: webView) as? [String: Int]
        }
        guard let mermaid = deltas?["mermaid"], let patch = deltas?["patch"] else {
            throw Failure("Incomplete preview render statistics")
        }
        return (ms, mermaid, patch)
    }
}
