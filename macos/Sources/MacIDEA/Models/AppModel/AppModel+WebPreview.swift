import Foundation

/// Thread-safe snapshot of open editor document UTF-8 bytes served by the local
/// web preview loopback server so unsaved HTML/CSS/JS edits preview immediately.
final class WebPreviewLiveBufferStore: @unchecked Sendable {
    private let lock = NSLock()
    private var buffersByCanonicalPath: [String: Data] = [:]

    func replace(with entries: [String: Data]) {
        lock.lock()
        buffersByCanonicalPath = entries
        lock.unlock()
    }

    func update(canonicalPath: String, data: Data?) {
        lock.lock()
        if let data {
            buffersByCanonicalPath[canonicalPath] = data
        } else {
            buffersByCanonicalPath.removeValue(forKey: canonicalPath)
        }
        lock.unlock()
    }

    func data(for fileURL: URL) -> Data? {
        let key = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return buffersByCanonicalPath[key]
    }

    func clear() {
        lock.lock()
        buffersByCanonicalPath.removeAll()
        lock.unlock()
    }
}

@MainActor
private final class WebPreviewReloadCoalescer {
    var pendingTask: Task<Void, Never>?

    deinit {
        pendingTask?.cancel()
    }

    func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
    }
}

extension AppModel {
    private static let sharedWebPreviewBuffers = NSMapTable<AppModel, WebPreviewLiveBufferStore>.weakToStrongObjects()
    private static let sharedWebPreviewCoalescers = NSMapTable<AppModel, WebPreviewReloadCoalescer>.weakToStrongObjects()
    private static let maxLiveBufferBytes = 16 * 1024 * 1024

    private var webPreviewLiveBufferStore: WebPreviewLiveBufferStore {
        if let existing = Self.sharedWebPreviewBuffers.object(forKey: self) {
            return existing
        }
        let created = WebPreviewLiveBufferStore()
        Self.sharedWebPreviewBuffers.setObject(created, forKey: self)
        return created
    }

    private var webPreviewReloadCoalescer: WebPreviewReloadCoalescer {
        if let existing = Self.sharedWebPreviewCoalescers.object(forKey: self) {
            return existing
        }
        let created = WebPreviewReloadCoalescer()
        Self.sharedWebPreviewCoalescers.setObject(created, forKey: self)
        return created
    }

    /// Installed web browsers discovered via `PlatformUI` (default browser ordered first).
    var installedWebBrowsers: [InstalledWebBrowser] {
        platformUI.installedWebBrowsers()
    }

    var activeWebPreviewEndpoint: WebPreviewServerEndpoint? {
        services.webPreviewServer?.endpoint
    }

    /// Ensures the local loopback HTTP preview server is running for the active
    /// workspace (or document's parent directory) and returns a preview URL for
    /// `document`, falling back cleanly to `document.url` if unavailable.
    func ensureWebPreviewURL(for document: EditorDocument) async -> URL {
        syncWebPreviewLiveBuffers()
        guard let server = services.webPreviewServer else {
            return document.url
        }
        let canonicalDoc = document.url.resolvingSymlinksInPath().standardizedFileURL
        let preferredRoot: URL
        if let workspaceRoot = workspaceURL?.resolvingSymlinksInPath().standardizedFileURL {
            let prefix = workspaceRoot.path.hasSuffix("/") ? workspaceRoot.path : workspaceRoot.path + "/"
            preferredRoot = canonicalDoc.path.hasPrefix(prefix)
                ? workspaceRoot
                : canonicalDoc.deletingLastPathComponent()
        } else {
            preferredRoot = canonicalDoc.deletingLastPathComponent()
        }

        let bufferStore = webPreviewLiveBufferStore
        do {
            _ = try await server.ensureRunning(
                rootURL: preferredRoot,
                liveReloadEnabled: settings.htmlPreviewLiveReloadEnabled,
                liveBufferProvider: { url in
                    bufferStore.data(for: url)
                }
            )
            return server.previewURL(for: canonicalDoc) ?? document.url
        } catch {
            return document.url
        }
    }

    /// Opens `document` in a specific installed browser (or system default browser
    /// when `bundleIdentifier == nil`) via MacIDEA's loopback live preview server.
    func openDocumentInWebBrowser(_ document: EditorDocument, bundleIdentifier: String? = nil) {
        Task { [weak self] in
            guard let self else { return }
            let url = await ensureWebPreviewURL(for: document)
            platformUI.openInBrowser(url, bundleIdentifier: bundleIdentifier)
        }
    }

    /// Copies the loopback HTTP preview URL for `document` to the system clipboard.
    func copyWebPreviewURL(for document: EditorDocument) {
        Task { [weak self] in
            guard let self else { return }
            let url = await ensureWebPreviewURL(for: document)
            platformUI.copyToClipboard(url.absoluteString)
            showNotification(
                String(localized: "Copied preview URL: \(url.absoluteString)"),
                severity: .information,
                title: String(localized: "Web Preview")
            )
        }
    }

    /// Coalesced single-entry live buffer refresh + debounced SSE reload broadcast.
    /// Avoids copying all open buffers on a single edit and coalesces notifications
    /// from both `CodeEditorView` and `HTMLPreviewView` into one SSE reload event.
    func scheduleWebPreviewLiveReload(for changedURL: URL) {
        guard let server = services.webPreviewServer, server.endpoint != nil else { return }
        guard WebLanguageScope.triggersLiveReload(changedURL) else { return }
        let coalescer = webPreviewReloadCoalescer
        coalescer.cancel()
        coalescer.pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self else { return }
            self.syncWebPreviewLiveBuffersAndNotify(changedURL: changedURL)
        }
    }

    /// Refreshes ONLY `changedURL`'s live buffer when specified (or all open web
    /// buffers when `changedURL == nil`) and broadcasts one SSE reload event.
    func syncWebPreviewLiveBuffersAndNotify(changedURL: URL? = nil) {
        if let changedURL {
            syncSingleWebPreviewLiveBuffer(for: changedURL)
        } else {
            syncWebPreviewLiveBuffers()
        }
        guard let server = services.webPreviewServer, server.endpoint != nil else { return }
        server.setLiveReloadEnabled(settings.htmlPreviewLiveReloadEnabled)
        if let changedURL, !WebLanguageScope.triggersLiveReload(changedURL) {
            return
        }
        server.notifyContentChanged(for: changedURL)
    }

    func syncSingleWebPreviewLiveBuffer(for url: URL) {
        let canonicalPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        if let doc = openDocuments.first(where: {
            $0.url.resolvingSymlinksInPath().standardizedFileURL.path == canonicalPath
        }), !doc.documentTier.isVirtualized, doc.text.utf8.count <= Self.maxLiveBufferBytes {
            webPreviewLiveBufferStore.update(canonicalPath: canonicalPath, data: Data(doc.text.utf8))
        } else {
            webPreviewLiveBufferStore.update(canonicalPath: canonicalPath, data: nil)
        }
    }

    func syncWebPreviewLiveBuffers() {
        var entries: [String: Data] = [:]
        for doc in openDocuments {
            guard !doc.documentTier.isVirtualized, doc.text.utf8.count <= Self.maxLiveBufferBytes else {
                continue
            }
            let key = doc.url.resolvingSymlinksInPath().standardizedFileURL.path
            entries[key] = Data(doc.text.utf8)
        }
        webPreviewLiveBufferStore.replace(with: entries)
    }

    func stopWebPreviewServer() {
        webPreviewReloadCoalescer.cancel()
        webPreviewLiveBufferStore.clear()
        services.webPreviewServer?.stop()
    }
}
