import Foundation
import Network

/// Strict loopback (`127.0.0.1`) HTTP/1.1 static & live-buffer web preview server
/// with optional Server-Sent Events (`/__macidea_live_reload`) live reload for
/// both built-in WKWebView preview and external browsers (Chrome/Safari/Firefox/Edge/Arc).
@MainActor
final class MacLocalWebPreviewServer: WebPreviewServing {
    private nonisolated static let maxRequestBytes = 64 * 1024
    private nonisolated static let maxResponseFileBytes = 32 * 1024 * 1024
    private nonisolated static let maxSSEClients = 16
    nonisolated static let liveReloadPath = "/__macidea_live_reload"

    private final class ServerState: @unchecked Sendable {
        private let lock = NSLock()
        private var listener: NWListener?
        private var connections: [ObjectIdentifier: NWConnection] = [:]
        private var sseClients: [ObjectIdentifier: NWConnection] = [:]
        private var rootURL: URL?
        private var liveReloadEnabled = true
        private var liveBufferProvider: (@Sendable (URL) -> Data?)?
        private var reloadRevision: UInt64 = 0

        func configure(
            rootURL: URL,
            liveReloadEnabled: Bool,
            liveBufferProvider: @escaping @Sendable (URL) -> Data?
        ) {
            lock.lock()
            self.rootURL = rootURL.resolvingSymlinksInPath().standardizedFileURL
            self.liveReloadEnabled = liveReloadEnabled
            self.liveBufferProvider = liveBufferProvider
            lock.unlock()
        }

        func setLiveReloadEnabled(_ enabled: Bool) {
            lock.lock()
            self.liveReloadEnabled = enabled
            lock.unlock()
        }

        func snapshotConfig() -> (rootURL: URL?, liveReloadEnabled: Bool, provider: (@Sendable (URL) -> Data?)?) {
            lock.lock()
            defer { lock.unlock() }
            return (rootURL, liveReloadEnabled, liveBufferProvider)
        }

        func setListener(_ newListener: NWListener?) {
            lock.lock()
            let previous = listener
            listener = newListener
            lock.unlock()
            previous?.cancel()
        }

        var hasListener: Bool {
            lock.lock()
            defer { lock.unlock() }
            return listener != nil
        }

        func insertConnection(_ connection: NWConnection) {
            lock.lock()
            connections[ObjectIdentifier(connection)] = connection
            lock.unlock()
        }

        func removeConnection(_ id: ObjectIdentifier) {
            lock.lock()
            connections.removeValue(forKey: id)
            sseClients.removeValue(forKey: id)
            lock.unlock()
        }

        func registerSSEClient(_ connection: NWConnection) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if sseClients.count >= MacLocalWebPreviewServer.maxSSEClients {
                return false
            }
            sseClients[ObjectIdentifier(connection)] = connection
            return true
        }

        func broadcastReloadPayload() -> ([NWConnection], Data) {
            lock.lock()
            reloadRevision &+= 1
            let revision = reloadRevision
            let targets = Array(sseClients.values)
            lock.unlock()
            let payload = Data("event: reload\ndata: \(revision)\n\n".utf8)
            return (targets, payload)
        }

        func cancelAll() {
            lock.lock()
            let currentListener = listener
            listener = nil
            let activeConnections = Array(connections.values)
            connections.removeAll()
            sseClients.removeAll()
            liveBufferProvider = nil
            lock.unlock()
            currentListener?.cancel()
            for connection in activeConnections {
                connection.cancel()
            }
        }
    }

    private final class SinglePortContinuation: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?

        init(_ continuation: CheckedContinuation<UInt16, Error>) {
            self.continuation = continuation
        }

        func resume(returning port: UInt16) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: port)
        }

        func resume(throwing error: Error) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(throwing: error)
        }
    }

    private let state = ServerState()
    private let queue = DispatchQueue(label: "dev.macidea.local-web-preview-server", qos: .utility)
    private(set) var endpoint: WebPreviewServerEndpoint?

    deinit {
        state.cancelAll()
    }

    func ensureRunning(
        rootURL: URL,
        liveReloadEnabled: Bool,
        liveBufferProvider: @escaping @Sendable (URL) -> Data?
    ) async throws -> WebPreviewServerEndpoint {
        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        state.configure(
            rootURL: canonicalRoot,
            liveReloadEnabled: liveReloadEnabled,
            liveBufferProvider: liveBufferProvider
        )
        if let existing = endpoint, state.hasListener {
            let updated = WebPreviewServerEndpoint(port: existing.port, rootURL: canonicalRoot)
            endpoint = updated
            return updated
        }

        stop()
        state.configure(
            rootURL: canonicalRoot,
            liveReloadEnabled: liveReloadEnabled,
            liveBufferProvider: liveBufferProvider
        )

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: .any
        )

        let listener = try NWListener(using: parameters)
        state.setListener(listener)

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let gate = SinglePortContinuation(continuation)
            let serverState = self.state
            let serverQueue = self.queue

            listener.stateUpdateHandler = { [weak listener] newState in
                switch newState {
                case .ready:
                    if let port = listener?.port?.rawValue, port > 0 {
                        gate.resume(returning: port)
                    } else {
                        gate.resume(throwing: CocoaError(.fileReadUnknown))
                    }
                case .failed(let error):
                    gate.resume(throwing: error)
                case .cancelled:
                    gate.resume(throwing: CancellationError())
                default:
                    break
                }
            }

            listener.newConnectionHandler = { connection in
                Self.acceptConnection(connection, state: serverState, queue: serverQueue)
            }
            listener.start(queue: serverQueue)
        }

        let created = WebPreviewServerEndpoint(port: boundPort, rootURL: canonicalRoot)
        endpoint = created
        return created
    }

    func setLiveReloadEnabled(_ enabled: Bool) {
        state.setLiveReloadEnabled(enabled)
    }

    func previewURL(for documentURL: URL) -> URL? {
        guard let endpoint else { return nil }
        let canonicalRoot = endpoint.rootURL.resolvingSymlinksInPath().standardizedFileURL
        let canonicalDoc = documentURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard canonicalDoc.path.hasPrefix(rootPrefix) else { return nil }
        let relativePath = String(canonicalDoc.path.dropFirst(rootPrefix.count))
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(endpoint.port)
        let encodedSegments = relativePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { segment in
                String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(segment)
            }
            .joined(separator: "/")
        components.percentEncodedPath = "/" + encodedSegments
        return components.url
    }

    func notifyContentChanged(for documentURL: URL?) {
        let (_, liveReloadEnabled, _) = state.snapshotConfig()
        guard liveReloadEnabled else { return }
        let (clients, payload) = state.broadcastReloadPayload()
        guard !clients.isEmpty else { return }
        for client in clients {
            let clientID = ObjectIdentifier(client)
            client.send(content: payload, completion: .contentProcessed { [state] error in
                if error != nil {
                    state.removeConnection(clientID)
                    client.cancel()
                }
            })
        }
    }

    func stop() {
        state.cancelAll()
        endpoint = nil
    }

    // MARK: - Connection & HTTP/1.1 Handling

    private nonisolated static func acceptConnection(
        _ connection: NWConnection,
        state: ServerState,
        queue: DispatchQueue
    ) {
        let id = ObjectIdentifier(connection)
        state.insertConnection(connection)
        connection.stateUpdateHandler = { connState in
            switch connState {
            case .failed, .cancelled:
                state.removeConnection(id)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(on: connection, id: id, buffer: Data(), state: state, queue: queue)
    }

    private nonisolated static func receiveRequest(
        on connection: NWConnection,
        id: ObjectIdentifier,
        buffer: Data,
        state: ServerState,
        queue: DispatchQueue
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { chunk, _, isComplete, error in
            if error != nil {
                state.removeConnection(id)
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let chunk, !chunk.isEmpty {
                accumulated.append(chunk)
            }
            if accumulated.count > maxRequestBytes {
                sendResponse(
                    status: "413 Payload Too Large",
                    contentType: "text/plain; charset=utf-8",
                    body: Data("Request too large".utf8),
                    on: connection,
                    id: id,
                    state: state
                )
                return
            }
            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                handleRequest(
                    headerData: accumulated[..<headerEnd.lowerBound],
                    on: connection,
                    id: id,
                    state: state
                )
                return
            }
            if isComplete {
                state.removeConnection(id)
                connection.cancel()
                return
            }
            receiveRequest(on: connection, id: id, buffer: accumulated, state: state, queue: queue)
        }
    }

    struct HTTPResponsePayload: Equatable, Sendable {
        let status: String
        let contentType: String
        let body: Data
        let declaredLength: Int
    }

    /// Pure deterministic HTTP response builder for local static + live-buffer preview requests.
    nonisolated static func buildHTTPResponse(
        method: String,
        rawTarget: String,
        rootURL: URL?,
        liveReloadEnabled: Bool,
        liveBufferProvider: (@Sendable (URL) -> Data?)?
    ) -> HTTPResponsePayload {
        let upperMethod = method.uppercased()
        guard upperMethod == "GET" || upperMethod == "HEAD" else {
            let body = Data("Method Not Allowed".utf8)
            return HTTPResponsePayload(
                status: "405 Method Not Allowed",
                contentType: "text/plain; charset=utf-8",
                body: body,
                declaredLength: body.count
            )
        }

        let targetComponents = URLComponents(string: "http://127.0.0.1" + rawTarget)
        let requestPath = targetComponents?.path ?? "/"
        let noReload = targetComponents?.queryItems?.contains(where: { $0.name == "no_reload" && $0.value == "1" }) == true

        guard let rootURL else {
            let body = Data("Preview root unavailable".utf8)
            return HTTPResponsePayload(
                status: "503 Service Unavailable",
                contentType: "text/plain; charset=utf-8",
                body: body,
                declaredLength: body.count
            )
        }

        guard let resolvedFile = resolveFileURL(requestPath: requestPath, under: rootURL) else {
            let body = Data("Forbidden".utf8)
            return HTTPResponsePayload(
                status: "403 Forbidden",
                contentType: "text/plain; charset=utf-8",
                body: body,
                declaredLength: body.count
            )
        }

        // Prefer live unsaved editor buffer when available, otherwise read from disk.
        let fileData: Data
        if let liveData = liveBufferProvider?(resolvedFile) {
            fileData = liveData
        } else {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedFile.path),
                  let fileType = attrs[.type] as? FileAttributeType,
                  fileType == .typeRegular else {
                let body = Data("Not Found".utf8)
                return HTTPResponsePayload(
                    status: "404 Not Found",
                    contentType: "text/plain; charset=utf-8",
                    body: body,
                    declaredLength: body.count
                )
            }
            let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if fileSize > maxResponseFileBytes {
                let body = Data("Asset exceeds 32 MiB preview limit".utf8)
                return HTTPResponsePayload(
                    status: "413 Payload Too Large",
                    contentType: "text/plain; charset=utf-8",
                    body: body,
                    declaredLength: body.count
                )
            }
            guard let diskData = try? Data(contentsOf: resolvedFile) else {
                let body = Data("Not Found".utf8)
                return HTTPResponsePayload(
                    status: "404 Not Found",
                    contentType: "text/plain; charset=utf-8",
                    body: body,
                    declaredLength: body.count
                )
            }
            fileData = diskData
        }

        let ext = resolvedFile.pathExtension.lowercased()
        let contentType = mimeType(for: ext)
        var bodyData = fileData
        if liveReloadEnabled && !noReload && WebLanguageScope.htmlPreviewExtensions.contains(ext),
           let html = String(data: fileData, encoding: .utf8) {
            bodyData = Data(injectLiveReloadScript(into: html).utf8)
        }

        return HTTPResponsePayload(
            status: "200 OK",
            contentType: contentType,
            body: upperMethod == "HEAD" ? Data() : bodyData,
            declaredLength: bodyData.count
        )
    }

    private nonisolated static func handleRequest(
        headerData: Data,
        on connection: NWConnection,
        id: ObjectIdentifier,
        state: ServerState
    ) {
        guard let headerText = String(data: headerData, encoding: .utf8),
              let requestLine = headerText.split(separator: "\r\n", maxSplits: 1).first else {
            sendResponse(
                status: "400 Bad Request",
                contentType: "text/plain; charset=utf-8",
                body: Data("Bad Request".utf8),
                on: connection,
                id: id,
                state: state
            )
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(
                status: "400 Bad Request",
                contentType: "text/plain; charset=utf-8",
                body: Data("Bad Request".utf8),
                on: connection,
                id: id,
                state: state
            )
            return
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let targetComponents = URLComponents(string: "http://127.0.0.1" + rawTarget)
        let requestPath = targetComponents?.path ?? "/"

        if (method == "GET" || method == "HEAD") && requestPath == liveReloadPath {
            guard state.registerSSEClient(connection) else {
                sendResponse(
                    status: "503 Service Unavailable",
                    contentType: "text/plain; charset=utf-8",
                    body: Data("Too many live reload clients".utf8),
                    on: connection,
                    id: id,
                    state: state
                )
                return
            }
            let sseHeader = [
                "HTTP/1.1 200 OK",
                "Content-Type: text/event-stream; charset=utf-8",
                "Cache-Control: no-store",
                "Connection: keep-alive",
                "X-Content-Type-Options: nosniff",
                "",
                ": connected\n\n"
            ].joined(separator: "\r\n")
            connection.send(content: Data(sseHeader.utf8), completion: .contentProcessed { error in
                if error != nil {
                    state.removeConnection(id)
                    connection.cancel()
                }
            })
            return
        }

        let (rootURL, liveReloadEnabled, liveBufferProvider) = state.snapshotConfig()
        let response = buildHTTPResponse(
            method: method,
            rawTarget: rawTarget,
            rootURL: rootURL,
            liveReloadEnabled: liveReloadEnabled,
            liveBufferProvider: liveBufferProvider
        )
        sendResponse(
            status: response.status,
            contentType: response.contentType,
            body: response.body,
            declaredLength: response.declaredLength,
            on: connection,
            id: id,
            state: state
        )
    }

    /// Resolves `requestPath` strictly inside `rootURL` after canonicalizing symlinks.
    /// Rejects any `..` escape, null byte, or symlink target outside `rootURL`.
    nonisolated static func resolveFileURL(requestPath: String, under rootURL: URL) -> URL? {
        guard !requestPath.contains("\0") else { return nil }
        let trimmed = requestPath.hasPrefix("/") ? String(requestPath.dropFirst()) : requestPath
        let rawSegments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        for segment in rawSegments {
            if segment == ".." {
                return nil
            }
        }
        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = canonicalRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        var candidate = canonicalRoot
        if !trimmed.isEmpty {
            candidate = canonicalRoot.appendingPathComponent(trimmed).standardizedFileURL
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
            candidate = candidate.appendingPathComponent("index.html").standardizedFileURL
        }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(rootPrefix) else {
            return nil
        }
        return resolved
    }

    nonisolated static func injectLiveReloadScript(into html: String) -> String {
        let snippet = """
        <script>(function(){if(window.__macideaLiveReload)return;window.__macideaLiveReload=true;try{var es=new EventSource('\(liveReloadPath)');es.addEventListener('reload',function(){window.location.reload();});}catch(_){}})();</script>
        """
        if let bodyRange = html.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
            var copy = html
            copy.insert(contentsOf: snippet, at: bodyRange.lowerBound)
            return copy
        }
        return html + snippet
    }

    nonisolated static func mimeType(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "html", "htm", "gohtml", "tmpl": return "text/html; charset=utf-8"
        case "xhtml": return "application/xhtml+xml; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs", "cjs": return "application/javascript; charset=utf-8"
        case "ts", "tsx", "jsx", "mts", "cts": return "text/plain; charset=utf-8"
        case "json", "map": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ico": return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "wasm": return "application/wasm"
        case "xml": return "application/xml; charset=utf-8"
        case "txt", "md": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    private nonisolated static func sendResponse(
        status: String,
        contentType: String,
        body: Data,
        declaredLength: Int? = nil,
        on connection: NWConnection,
        id: ObjectIdentifier,
        state: ServerState
    ) {
        let length = declaredLength ?? body.count
        var payload = Data(
            [
                "HTTP/1.1 \(status)",
                "Content-Type: \(contentType)",
                "Content-Length: \(length)",
                "Cache-Control: no-store",
                "X-Content-Type-Options: nosniff",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n").utf8
        )
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            state.removeConnection(id)
            connection.cancel()
        })
    }
}
