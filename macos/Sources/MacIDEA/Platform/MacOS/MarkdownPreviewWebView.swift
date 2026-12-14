import AppKit
import Combine
import Darwin
import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum MarkdownPreviewResources {
    private static var resourceBundle: Bundle {
        let packagedURL = Bundle.main.resourceURL?
            .appendingPathComponent("MacIDEA_MacIDEA.bundle", isDirectory: true)
        let adjacentURL = Bundle.main.bundleURL
            .appendingPathComponent("MacIDEA_MacIDEA.bundle", isDirectory: true)
        if let packagedURL, let bundle = Bundle(url: packagedURL) {
            return bundle
        }
        if let bundle = Bundle(url: adjacentURL) {
            return bundle
        }
        return Bundle.module
    }

    static var directoryURL: URL? {
        resourceBundle.resourceURL?.appendingPathComponent("MarkdownPreview", isDirectory: true)
    }

    static var templateURL: URL? {
        directoryURL?.appendingPathComponent("index.html", isDirectory: false)
    }
}

enum MarkdownPreviewAssetResolver {
    static let scheme = "macidea-resource"

    static func extractGeneration(from requestURL: URL) -> UInt64? {
        let values = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?
            .queryItems?.filter { $0.name == "gen" }
        guard values?.count == 1, let value = values?.first?.value else { return nil }
        return UInt64(value)
    }

    static func resolve(requestURL: URL, expectedGeneration: UInt64, documentURL: URL, workspaceURL: URL) -> URL? {
        guard extractGeneration(from: requestURL) == expectedGeneration else { return nil }
        return resolve(requestURL: requestURL, documentURL: documentURL, workspaceURL: workspaceURL)
    }

    static func resolve(
        requestURL: URL,
        documentURL: URL,
        workspaceURL: URL
    ) -> URL? {
        guard documentURL.isFileURL, workspaceURL.isFileURL, requestURL.scheme == scheme,
              requestURL.user == nil, requestURL.password == nil, requestURL.port == nil,
              requestURL.path.isEmpty || requestURL.path == "/",
              let scope = requestURL.host,
              scope == "document" || scope == "workspace",
              let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
              let pathItems = components.queryItems?.filter({ $0.name == "path" }), pathItems.count == 1,
              let requestedPath = pathItems.first?.value,
              !requestedPath.isEmpty,
              !requestedPath.hasPrefix("/"),
              !requestedPath.contains("\0") else {
            return nil
        }

        let root = workspaceURL.standardizedFileURL.resolvingSymlinksInPath()
        let base = scope == "workspace"
            ? root
            : documentURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        let candidate = base
            .appendingPathComponent(requestedPath, isDirectory: false)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let rootPath = root.path
        let candidatePath = candidate.path
        guard candidatePath == rootPath || candidatePath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else {
            return nil
        }
        return candidate
    }
}

final class MarkdownPreviewAssetSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    private struct Scope {
        let documentURL: URL
        let workspaceURL: URL
        let generation: UInt64
    }

    private final class AssetTaskState: @unchecked Sendable {
        let task: any WKURLSchemeTask
        let generation: UInt64
        let ackSemaphore = DispatchSemaphore(value: 0)
        // Protected by the handler lock. WebKit callbacks run exclusively on main.
        var isCancelled = false

        init(task: any WKURLSchemeTask, generation: UInt64) {
            self.task = task
            self.generation = generation
        }
    }

    static let chunkBytes = 64 * 1_024
    private static let maxAssetBytes = 100 * 1_024 * 1_024
    private let lock = NSLock()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "macidea.markdown.assets"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()
    private let enqueueDelivery: (@escaping @Sendable () -> Void) -> Void
    private var scope: Scope?
    private var taskStates: [ObjectIdentifier: AssetTaskState] = [:]

    init(enqueueDelivery: @escaping (@escaping @Sendable () -> Void) -> Void = {
        DispatchQueue.main.async(execute: $0)
    }) {
        self.enqueueDelivery = enqueueDelivery
    }

    @MainActor
    func update(documentURL: URL, workspaceURL: URL?, generation: UInt64) {
        let document = documentURL.resolvingSymlinksInPath().standardizedFileURL
        var assetRoot = document.deletingLastPathComponent()
        if let workspace = workspaceURL?.resolvingSymlinksInPath().standardizedFileURL {
            let prefix = workspace.path.hasSuffix("/") ? workspace.path : workspace.path + "/"
            // Externally opened documents have the same asset boundary as a
            // standalone file, even while a different workspace is active.
            if document.path.hasPrefix(prefix) { assetRoot = workspace }
        }
        let next = Scope(documentURL: document, workspaceURL: assetRoot, generation: generation)
        replaceScope(next)
    }

    @MainActor
    func invalidate() { replaceScope(nil) }

    @MainActor
    private func replaceScope(_ next: Scope?) {
        let obsolete = lock.withLock {
            scope = next
            let obsolete = taskStates.values.filter { $0.generation != next?.generation }
            for state in obsolete {
                state.isCancelled = true
                state.ackSemaphore.signal()
            }
            return obsolete
        }
        for state in obsolete {
            // A failure callback can synchronously stop a sibling task.
            if remove(state) { state.task.didFailWithError(URLError(.cancelled)) }
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let request = urlSchemeTask.request.url,
              let generation = MarkdownPreviewAssetResolver.extractGeneration(from: request) else {
            urlSchemeTask.didFailWithError(CocoaError(.fileReadNoPermission))
            return
        }
        let state = AssetTaskState(task: urlSchemeTask, generation: generation)
        let snapshot = lock.withLock { () -> Scope? in
            guard let scope, scope.generation == generation else { return nil }
            taskStates[ObjectIdentifier(urlSchemeTask)] = state
            return scope
        }
        guard let snapshot else {
            urlSchemeTask.didFailWithError(CocoaError(.fileReadNoPermission))
            return
        }
        queue.addOperation { [self] in
            guard active(state) else { return }
            do {
                try stream(request, scope: snapshot, state: state)
                finish(state, error: nil)
            } catch {
                finish(state, error: error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        lock.withLock {
            if let state = taskStates.removeValue(forKey: ObjectIdentifier(urlSchemeTask)) {
                state.isCancelled = true
                state.ackSemaphore.signal()
            }
        }
    }

    private func active(_ state: AssetTaskState) -> Bool {
        lock.withLock { !state.isCancelled }
    }

    private func remove(_ state: AssetTaskState) -> Bool {
        lock.withLock {
            let id = ObjectIdentifier(state.task)
            guard taskStates[id] === state else { return false }
            taskStates.removeValue(forKey: id)
            return true
        }
    }

    private func stream(_ request: URL, scope: Scope, state: AssetTaskState) throws {
        guard let url = MarkdownPreviewAssetResolver.resolve(
            requestURL: request, expectedGeneration: scope.generation,
            documentURL: scope.documentURL, workspaceURL: scope.workspaceURL
        ) else { throw CocoaError(.fileReadNoPermission) }
        let values = try url.resourceValues(forKeys: [.contentTypeKey])
        guard let type = values.contentType,
              type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .audio) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        // Validate the opened object. A directory or file may have been replaced
        // after resolution; a FIFO must never stall one of the four I/O workers.
        var metadata = stat()
        var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fstat(descriptor, &metadata) == 0, fcntl(descriptor, F_GETPATH, &bytes) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let actualPath = URL(fileURLWithPath: String(cString: bytes)).standardizedFileURL.path
        let rootPath = scope.workspaceURL.path
        guard actualPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else {
            throw CocoaError(.fileReadNoPermission)
        }
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size >= 0, metadata.st_size <= Self.maxAssetBytes else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let size = Int(metadata.st_size)
        let response = URLResponse(url: request, mimeType: type.preferredMIMEType,
                                   expectedContentLength: size, textEncodingName: nil)
        guard deliver(state, { $0.didReceive(response) }) else { return }
        var remaining = size
        while remaining > 0, active(state) {
            // Bound reads to the approved size even if another process appends to the file.
            let delivered = try autoreleasepool {
                guard let data = try file.read(upToCount: min(Self.chunkBytes, remaining)), !data.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                remaining -= data.count
                return deliver(state) { $0.didReceive(data) }
            }
            if !delivered { return }
        }
    }

    private func deliver(_ state: AssetTaskState, _ send: @escaping (any WKURLSchemeTask) -> Void) -> Bool {
        guard active(state) else { return false }
        enqueueDelivery { [self] in
            defer { state.ackSemaphore.signal() }
            if active(state) { send(state.task) }
        }
        // Only the dedicated I/O worker waits. Stop, scope replacement and teardown
        // all signal the same acknowledgment, including before this wait starts.
        state.ackSemaphore.wait()
        return active(state)
    }

    private func finish(_ state: AssetTaskState, error: Error?) {
        DispatchQueue.main.async { [self] in
            guard remove(state) else { return }
            if let error { state.task.didFailWithError(error) }
            else { state.task.didFinish() }
        }
    }
}

/// One bounded still per pane. Snapshot completion never owns the live renderer.
@MainActor
final class MarkdownPreviewSurface: ObservableObject {
    weak var webView: WKWebView?
    @Published private(set) var frozen: NSImage?
    private(set) var documentID: UUID?
    private var generation = 0

    func capture(_ id: UUID) {
        guard let webView, !webView.bounds.isEmpty else { return }
        generation &+= 1
        documentID = id
        let config = WKSnapshotConfiguration()
        let size = webView.bounds.size
        let scale = webView.window?.backingScaleFactor ?? 2
        let factor = min(1, 1024 / (max(size.width, size.height) * scale))
        config.snapshotWidth = NSNumber(value: Double(size.width * factor))
        webView.takeSnapshot(with: config) { [weak self, generation] image, _ in
            guard let self, self.generation == generation else { return }
            self.frozen = image
        }
    }

    func clear() {
        generation &+= 1
        documentID = nil
        if frozen != nil { frozen = nil }
    }
}

struct MarkdownPreviewWebView: NSViewRepresentable {
    struct Payload: Equatable {
        let html: String
        let documentID: UUID?
        let documentURL: URL
        let workspaceURL: URL?
        let appearance: String
        let themeKey: String
        let cssVariables: [String: String]

        init(
            html: String,
            documentID: UUID? = nil,
            documentURL: URL,
            workspaceURL: URL?,
            appearance: String,
            themeKey: String = "",
            cssVariables: [String: String] = [:]
        ) {
            self.html = html
            self.documentID = documentID
            self.documentURL = documentURL
            self.workspaceURL = workspaceURL
            self.appearance = appearance
            self.themeKey = themeKey
            self.cssVariables = cssVariables
        }

        var javaScriptValue: [String: Any] {
            [
                "html": html,
                "documentURL": documentURL.absoluteString,
                "workspaceURL": workspaceURL?.absoluteString ?? "",
                "appearance": appearance,
                "themeKey": themeKey,
                "cssVariables": cssVariables
            ]
        }
    }

    let payload: Payload
    let widthPreference: MarkdownPreviewWidthPreference
    var scrollChannel: MarkdownPreviewScrollChannel?
    var surface: MarkdownPreviewSurface? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(
            context.coordinator.assetHandler,
            forURLScheme: MarkdownPreviewAssetResolver.scheme
        )
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(
            context.coordinator,
            name: Coordinator.scrollMessageName
        )
        let pagePreferences = WKWebpagePreferences()
        pagePreferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = pagePreferences

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        surface?.webView = webView
        context.coordinator.loadTemplate(in: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(payload, width: widthPreference, channel: scrollChannel, in: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.scrollMessageName
        )
        coordinator.teardown()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let scrollMessageName = "markdownScrollSync"

        let assetHandler = MarkdownPreviewAssetSchemeHandler()
        private var channel: MarkdownPreviewScrollChannel?
        private var subscription: AnyCancellable?
        private var isReady = false
        private var lastPayload: Payload?
        private var pendingPayload: Payload?
        private weak var widthPreference: MarkdownPreviewWidthPreference?
        private var widthSubscription: AnyCancellable?
        private var pendingRatio: Double?
        private var generation: UInt64 = 0
        private var dispatchSlot: DispatchWorkItem?

        func teardown() {
            isReady = false
            dispatchSlot?.cancel()
            dispatchSlot = nil
            widthSubscription = nil
            widthPreference = nil
            subscription = nil
            channel = nil
            lastPayload = nil
            pendingPayload = nil
            assetHandler.invalidate()
        }

        func loadTemplate(in webView: WKWebView) {
            guard let templateURL = MarkdownPreviewResources.templateURL,
                  let directoryURL = MarkdownPreviewResources.directoryURL else {
                webView.loadHTMLString(
                    "<p style='font:13px -apple-system;color:#888'>Markdown preview resources are missing.</p>",
                    baseURL: nil
                )
                return
            }
            webView.loadFileURL(templateURL, allowingReadAccessTo: directoryURL)
        }

        func update(_ payload: Payload, width: MarkdownPreviewWidthPreference,
                    channel: MarkdownPreviewScrollChannel?, in webView: WKWebView) {
            if payload.documentID != lastPayload?.documentID || payload.documentURL != lastPayload?.documentURL
                || payload.workspaceURL != lastPayload?.workspaceURL {
                generation &+= 1
                assetHandler.update(documentURL: payload.documentURL, workspaceURL: payload.workspaceURL,
                                    generation: generation)
                pendingRatio = nil
            }
            if lastPayload != payload {
                lastPayload = payload
                pendingPayload = payload
            }
            if widthPreference !== width {
                widthPreference = width
                widthSubscription = width.$mode.sink { [weak self, weak webView] mode in
                    guard let self, let webView, self.isReady else { return }
                    self.sendWidth(mode, in: webView)
                }
            }
            if self.channel !== channel {
                self.channel = channel
                pendingRatio = channel?.position.source == nil ? nil : channel?.position.ratio
                subscription = channel?.changes
                    .throttle(for: .milliseconds(16), scheduler: RunLoop.main, latest: true)
                    .sink { [weak self, weak webView, weak channel] position in
                        guard let self, let webView, self.channel === channel, position.source == .editor,
                              position.revision == channel?.position.revision else { return }
                        self.pendingRatio = position.ratio
                        self.dispatchPending(in: webView)
                    }
            }
            dispatchPending(in: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
            pendingPayload = lastPayload
            if let widthPreference { sendWidth(widthPreference.mode, in: webView) }
            dispatchPending(in: webView)
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == Self.scrollMessageName, message.frameInfo.isMainFrame,
                  let report = message.body as? [String: Any], report["generation"] as? String == String(generation),
                  let ratio = report["ratio"] as? NSNumber else { return }
            channel?.update(ratio: ratio.doubleValue, source: .preview)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                if url.isFileURL,
                   url.fragment != nil,
                   let currentURL = webView.url,
                   currentURL.isFileURL,
                   url.standardizedFileURL.path == currentURL.standardizedFileURL.path {
                    decisionHandler(.allow)
                    return
                }
                if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
                return
            }
            if url.isFileURL,
               let directory = MarkdownPreviewResources.directoryURL?.standardizedFileURL.path,
               url.standardizedFileURL.path.hasPrefix(directory + "/") {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        // Layout has no dependency on a pending Mermaid or document update.
        private func sendWidth(_ mode: MarkdownPreviewWidthMode, in webView: WKWebView) {
            webView.callAsyncJavaScript("window.MacIDEAPreview.setLayoutMode(mode)",
                                        arguments: ["mode": mode.rawValue], in: nil, in: .page) { result in
                if case let .failure(error) = result {
                    NSLog("Markdown preview layout failed: %@", error.localizedDescription)
                }
            }
        }

        private func dispatchPending(in webView: WKWebView) {
            guard isReady, dispatchSlot == nil,
                  pendingPayload != nil || (pendingRatio != nil && lastPayload?.html.isEmpty == false) else { return }
            let work = DispatchWorkItem { [weak self, weak webView] in
                guard let self, let webView, self.isReady else { return }
                self.sendPending(in: webView)
            }
            dispatchSlot = work
            DispatchQueue.main.async(execute: work)
        }

        private func sendPending(in webView: WKWebView) {
            var args: [String: Any] = [:]
            if let payload = pendingPayload {
                var value = payload.javaScriptValue
                value["generation"] = String(generation)
                args["payload"] = value
                pendingPayload = nil
            }
            if let ratio = pendingRatio, lastPayload?.html.isEmpty == false {
                args["ratio"] = ratio
                pendingRatio = nil
            }
            // WebKit can leave a promise pending after the view is detached.
            // Its completion must never retain the coordinator, web view or slot.
            webView.callAsyncJavaScript("""
                const api = window.MacIDEAPreview;
                if (change.payload) await api.update(change.payload);
                if (change.ratio !== undefined) api.setScrollRatio(change.ratio);
                return true;
                """, arguments: ["change": args], in: nil, in: .page) { [weak self, weak webView] result in
                guard let self, let webView, self.isReady else { return }
                if case let .failure(error) = result {
                    NSLog("Markdown preview update failed: %@", error.localizedDescription)
                }
                self.dispatchSlot = nil
                self.dispatchPending(in: webView)
            }
        }
    }
}
