import Foundation
import Testing
import WebKit
@testable import MacIDEA

@Suite("Markdown preview pipeline")
@MainActor
struct MarkdownPreviewPipelineTests {
    @Test
    func cacheEvictsLeastRecentlyUsedAndHonorsUTF8Bytes() {
        let cache = MarkdownPreviewHTMLCache(countLimit: 2, byteLimit: 6)
        let doc = UUID()
        let keys = (0..<4).map { MarkdownPreviewHTMLCache.Key(documentID: doc, revision: UInt64($0), themeKey: "light") }
        cache.store("é", for: keys[0])
        cache.store("ab", for: keys[1])
        #expect(cache.html(for: keys[0]) == "é")
        cache.store("123", for: keys[2])
        #expect(cache.html(for: keys[1]) == nil)
        cache.store("猫猫", for: keys[3])
        #expect(cache.html(for: keys[2]) == nil)
        #expect(cache.html(for: keys[0]) == nil)
        #expect(cache.html(for: keys[3]) == "猫猫")
        cache.store("猫猫猫", for: keys[3])
        #expect(cache.html(for: keys[3]) == nil)
    }

    @Test
    func externalDocumentStreamsSiblingAssetsAndRejectsWorkspaceTraversalAndSymlinks() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = root.appendingPathComponent("project", isDirectory: true)
        // A sibling with the same name prefix must count as an external document.
        let external = root.appendingPathComponent("project-notes", isDirectory: true)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: external, withIntermediateDirectories: true)
        let document = external.appendingPathComponent("guide.md")
        let sibling = external.appendingPathComponent("cover.png")
        let original = Data([1, 3, 5, 7])
        try original.write(to: sibling)
        let secret = workspace.appendingPathComponent("private.png")
        try Data([9]).write(to: secret)
        try manager.createSymbolicLink(at: external.appendingPathComponent("link.png"), withDestinationURL: secret)

        let handler = MarkdownPreviewAssetSchemeHandler()
        defer { handler.invalidate() }
        handler.update(documentURL: document, workspaceURL: workspace, generation: 9)
        let view = WKWebView()
        for (scope, path, allowed) in [
            ("document", "cover.png", true), ("workspace", "cover.png", true),
            ("document", "../project/private.png", false), ("workspace", "private.png", false),
            ("document", "link.png", false)
        ] {
            var url = URLComponents()
            url.scheme = MarkdownPreviewAssetResolver.scheme
            url.host = scope
            url.queryItems = [.init(name: "path", value: path), .init(name: "gen", value: "9")]
            let task = PreviewAssetTask(URLRequest(url: try #require(url.url)))
            handler.webView(view, start: task)
            try #require(await task.finished.waitUntilOpen(timeout: .seconds(2)))
            #expect(task.events == (allowed ? ["response", "data", "finish"] : ["failure"]))
            #expect(task.bytes == (allowed ? original : Data()))
        }
    }

    @Test
    func generationChangeReleasesFourWorkersBeforeOutstandingDeliveryRuns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("guide.md")
        let chunk = MarkdownPreviewAssetSchemeHandler.chunkBytes
        let expected = Data((0..<(chunk * 2 + 7)).map { UInt8(truncatingIfNeeded: $0) })
        try expected.write(to: root.appendingPathComponent("asset.png"))

        let delivery = PausedPreviewDelivery()
        let handler = MarkdownPreviewAssetSchemeHandler(enqueueDelivery: delivery.enqueue)
        let webView = WKWebView()
        defer {
            handler.invalidate()
            delivery.release()
        }
        func request(_ generation: UInt64) -> PreviewAssetTask {
            PreviewAssetTask(URLRequest(url: URL(string: "macidea-resource://document?path=asset.png&gen=\(generation)")!))
        }
        handler.update(documentURL: document, workspaceURL: root, generation: 1)
        let old = (0..<4).map { _ in request(1) }
        for task in old { handler.webView(webView, start: task) }
        try #require(await delivery.oldResponses.waitUntilOpen(timeout: .seconds(3)))
        delivery.advance()
        try #require(await delivery.oldChunks.waitUntilOpen(timeout: .seconds(3)))
        handler.webView(webView, stop: old[0])
        handler.update(documentURL: document, workspaceURL: root, generation: 2)
        let current = (0..<4).map { _ in request(2) }
        for task in current { handler.webView(webView, start: task) }
        // All four fresh responses must be scheduled while old data callbacks
        // are still held, proving both stop and generation replacement release slots.
        try #require(await delivery.freshResponses.waitUntilOpen(timeout: .seconds(3)))
        delivery.release()
        for task in current {
            try #require(await task.finished.waitUntilOpen(timeout: .seconds(3)))
            #expect(task.events == ["response", "data", "data", "data", "finish"])
            #expect(task.chunkSizes == [chunk, chunk, 7])
            #expect(task.bytes == expected)
        }
        #expect(old[0].events == ["response"])
        #expect(old.dropFirst().allSatisfy { $0.events == ["response", "failure"] })
    }

    @Test
    func phase3RemountRestoresPreviewOriginRatioAfterContentAndWidth() async throws {
        let probe = PreviewNavigation()
        let config = WKWebViewConfiguration()
        config.userContentController.add(probe, name: "entered")
        let web = WKWebView(frame: .zero, configuration: config)
        let coordinator = MarkdownPreviewWebView.Coordinator()
        web.navigationDelegate = probe
        defer {
            web.configuration.userContentController.removeScriptMessageHandler(forName: "entered")
            MarkdownPreviewWebView.dismantleNSView(web, coordinator: coordinator)
        }
        web.loadHTMLString("""
            <script>let width, html;
            window.MacIDEAPreview = {
                setLayoutMode(mode) { width = mode; },
                update(payload) { html = payload.html; },
                setScrollRatio(r) {
                    if (r === 0.375 && width === 'narrow' && html === '<p>Restored</p>')
                        window.webkit.messageHandlers.entered.postMessage(true);
                }
            };</script>
            """, baseURL: nil)
        try #require(await probe.ready.waitUntilOpen(timeout: .seconds(2)))
        let channel = MarkdownPreviewScrollChannel()
        channel.update(ratio: 0.375, source: .preview)
        let preference = MarkdownPreviewWidthPreference(mode: .narrow) { _ in }
        coordinator.update(.init(html: "<p>Restored</p>", documentURL: URL(fileURLWithPath: "/fixture/doc.md"),
                                 workspaceURL: nil, appearance: "light"), width: preference, channel: channel, in: web)
        coordinator.webView(web, didFinish: nil)
        #expect(await probe.entered.waitUntilOpen(timeout: .seconds(2)))
    }

    @Test
    func teardownReleasesCoordinatorWhileWebKitPromiseIsPending() async throws {
        let probe = PreviewNavigation()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(probe, name: "entered")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = probe
        defer {
            view.stopLoading()
            view.navigationDelegate = nil
            view.configuration.userContentController.removeScriptMessageHandler(forName: "entered")
        }
        view.loadHTMLString("""
            <script>window.MacIDEAPreview = {
                setLayoutMode(mode) {
                    if (mode === 'narrow') window.webkit.messageHandlers.entered.postMessage(mode);
                },
                update() {
                    window.webkit.messageHandlers.entered.postMessage(true);
                    return new Promise(() => {});
                }
            };</script>
            """, baseURL: nil)
        try #require(await probe.ready.waitUntilOpen(timeout: .seconds(8)))
        var coordinator: MarkdownPreviewWebView.Coordinator? = MarkdownPreviewWebView.Coordinator()
        weak var weakCoordinator = coordinator
        let document = URL(fileURLWithPath: "/fixture/preview.md")
        let preference = MarkdownPreviewWidthPreference(mode: .wide) { _ in }
        coordinator?.update(.init(html: "<p>Test</p>", documentURL: document,
                                  workspaceURL: nil, appearance: "dark"), width: preference, channel: nil, in: view)
        coordinator?.webView(view, didFinish: nil)
        try #require(await probe.entered.waitUntilOpen(timeout: .seconds(3)))
        preference.toggle()
        try #require(await probe.widthChanged.waitUntilOpen())
        coordinator?.teardown()
        coordinator = nil
        #expect(weakCoordinator == nil)
    }

    @Test
    func pageRewritesScopedURLsReusesBlocksAndChangesWidthWithoutRendering() async throws {
        let page = try #require(MarkdownPreviewResources.templateURL)
        let configuration = WKWebViewConfiguration()
        // Drive a viewport entry explicitly so a headless test can exercise the
        // same asynchronous diagram renderer as a visible preview.
        configuration.userContentController.addUserScript(WKUserScript(source: """
            window.IntersectionObserver = class {
                constructor(report) { this.report = report; }
                observe(target) { queueMicrotask(() => this.report([{ target, isIntersecting: true }])); }
                unobserve() {}
            };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: configuration)
        let navigation = PreviewNavigation()
        view.navigationDelegate = navigation
        defer {
            view.stopLoading()
            view.navigationDelegate = nil
        }
        view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        try #require(await navigation.ready.waitUntilOpen(timeout: .seconds(8)))
        let tested = TestGate()
        var result: Result<Any, Error>?
        view.callAsyncJavaScript("""
            const api = window.MacIDEAPreview, content = document.querySelector('#content');
            const sample = pos => '<p data-sourcepos="' + pos + '">Same text</p>' +
                '<img src="asset%20name.png"><img src="/assets/work.svg#shape">' +
                '<img src="macidea-resource://document?path=x%20y.png&amp;gen=4">' +
                '<img src="macidea-resource://bad?path=secret">';
            await api.update({html: sample('1:1'), generation: '5'});
            const node = content.firstChild, before = api.stats();
            await api.update({html: sample('2:1'), generation: '5'});
            api.setLayoutMode('narrow');
            if (document.documentElement.dataset.layout !== 'narrow' ||
                content.offsetWidth !== Math.min(920, document.documentElement.clientWidth)) return 'narrow layout';
            api.setLayoutMode('wide');
            if (document.documentElement.dataset.layout !== 'wide' ||
                content.offsetWidth !== document.documentElement.clientWidth) return 'wide layout';
            if (api.stats().mermaidRenderCount !== before.mermaidRenderCount ||
                api.stats().domPatchCount !== before.domPatchCount || content.firstChild !== node) return 'replaced DOM';
            if (document.querySelector('script[src^="vendor/"],link[href^="vendor/"]')) return 'eager dependency';
            await api.update({html: sample('3:1'), generation: '6'});
            const urls = [...content.querySelectorAll('img')].map(img => img.getAttribute('src'));
            const diagram = '<pre><code class="language-mermaid">graph LR; A-->B;</code></pre>';
            const rendered = new Promise(resolve => {
                const observer = new MutationObserver(() => {
                    if (!content.querySelector('.mermaid-shell svg,.diagram-error')) return;
                    observer.disconnect();
                    resolve();
                });
                observer.observe(content, { childList: true, subtree: true });
            });
            await api.update({html: diagram, generation: '6'});
            await rendered;
            const svg = content.querySelector('.mermaid-shell svg');
            const rich = api.stats();
            if (!svg || rich.mermaidRenderCount !== 1) return 'missing rendered diagram';
            api.setLayoutMode('narrow');
            api.setLayoutMode('wide');
            if (content.querySelector('svg') !== svg || api.stats().domPatchCount !== rich.domPatchCount ||
                api.stats().mermaidRenderCount !== rich.mermaidRenderCount) return 'width redrew diagram';
            return JSON.stringify(urls);
            """, arguments: [:], in: nil, in: .page) {
                result = $0
                tested.open()
            }
        try #require(await tested.waitUntilOpen(timeout: .seconds(5)))
        let body = try #require(try result?.get() as? String)
        #expect(body == #"["macidea-resource://document?path=asset%20name.png&gen=6","macidea-resource://workspace?path=assets%2Fwork.svg&gen=6#shape","macidea-resource://document?path=x%20y.png&gen=6",null]"#)
    }
}

private final class PausedPreviewDelivery: @unchecked Sendable {
    let oldResponses = TestGate()
    let oldChunks = TestGate()
    let freshResponses = TestGate()
    private var scheduled = 0
    private let lock = NSLock()
    private var pending: [@Sendable () -> Void] = []
    private var paused = true

    func enqueue(_ work: @escaping @Sendable () -> Void) {
        lock.withLock {
            if paused {
                pending.append(work)
                scheduled += 1
                if scheduled == 4 { oldResponses.open() }
                if scheduled == 8 { oldChunks.open() }
                if scheduled == 12 { freshResponses.open() }
            } else {
                DispatchQueue.main.async(execute: work)
            }
        }
    }

    @MainActor
    func advance() {
        drain(keepPaused: true)
    }

    @MainActor
    func release() {
        drain(keepPaused: false)
    }

    @MainActor
    private func drain(keepPaused: Bool) {
        let work = lock.withLock {
            paused = keepPaused
            let result = pending
            pending.removeAll()
            return result
        }
        for item in work { item() }
    }
}

private final class PreviewAssetTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    let finished = TestGate()
    var events: [String] = []
    var chunkSizes: [Int] = []
    var bytes = Data()
    init(_ request: URLRequest) { self.request = request }
    func didReceive(_ response: URLResponse) { events.append("response") }
    func didReceive(_ data: Data) {
        events.append("data")
        chunkSizes.append(data.count)
        bytes.append(data)
    }
    func didFailWithError(_ error: Error) { events.append("failure"); finished.open() }
    func didFinish() { events.append("finish"); finished.open() }
}

private final class PreviewNavigation: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let entered = TestGate()
    let widthChanged = TestGate()
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.body as? String == "narrow" { widthChanged.open() }
        else { entered.open() }
    }
    let ready = TestGate()
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready.open() }
}
