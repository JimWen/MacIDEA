import Foundation
import MacIDEACoreContracts
import Network
import Security

/// Strict loopback (`127.0.0.1`) read-only IDE MCP JSON-RPC 2.0 server secured by an
/// ephemeral 256-bit cryptographically random Bearer token per session.
@MainActor
final class MacIDEMCPServer: IDEMCPServing {
    private nonisolated static let maxRequestBytes = 256 * 1024
    private nonisolated static let maxBufferReadBytes = 64 * 1024

    private final class ConnectionHandles: @unchecked Sendable {
        private let lock = NSLock()
        private var listener: NWListener?
        private var connections: [ObjectIdentifier: NWConnection] = [:]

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

        func insert(_ connection: NWConnection) {
            lock.lock()
            connections[ObjectIdentifier(connection)] = connection
            lock.unlock()
        }

        func remove(_ id: ObjectIdentifier) {
            lock.lock()
            connections.removeValue(forKey: id)
            lock.unlock()
        }

        func cancelAll() {
            lock.lock()
            let currentListener = listener
            listener = nil
            let currentConnections = Array(connections.values)
            connections.removeAll()
            lock.unlock()
            currentListener?.cancel()
            for connection in currentConnections {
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

    private let handles = ConnectionHandles()
    private let queue = DispatchQueue(label: "dev.macidea.ide-mcp-server", qos: .utility)
    private var snapshotProvider: (@MainActor () -> IDEMCPWorkspaceSnapshot)?
    private var bufferReader: (@MainActor (_ relativePath: String, _ maxBytes: Int) -> String?)?

    private(set) var endpoint: IDEMCPServerEndpoint?
    var isRunning: Bool { handles.hasListener && endpoint != nil }

    deinit {
        handles.cancelAll()
    }

    func start(
        snapshotProvider: @escaping @MainActor () -> IDEMCPWorkspaceSnapshot,
        bufferReader: @escaping @MainActor (_ relativePath: String, _ maxBytes: Int) -> String?
    ) async throws -> IDEMCPServerEndpoint {
        self.snapshotProvider = snapshotProvider
        self.bufferReader = bufferReader
        if let existing = endpoint, handles.hasListener {
            return existing
        }
        stop()

        let token = Self.generateNonce256Hex()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: .any
        )

        let newListener = try NWListener(using: parameters)
        handles.setListener(newListener)

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let guardBox = SinglePortContinuation(continuation)
            newListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = newListener.port?.rawValue {
                        guardBox.resume(returning: port)
                    } else {
                        guardBox.resume(throwing: MacIDEMCPServerError.portUnavailable)
                    }
                case .failed(let error):
                    guardBox.resume(throwing: error)
                case .cancelled:
                    guardBox.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.acceptConnection(connection, expectedToken: token)
                }
            }
            newListener.start(queue: queue)
        }

        let newEndpoint = IDEMCPServerEndpoint(port: boundPort, bearerToken: token)
        self.endpoint = newEndpoint
        return newEndpoint
    }

    func stop() {
        handles.cancelAll()
        endpoint = nil
    }

    private func acceptConnection(_ connection: NWConnection, expectedToken: String) {
        let id = ObjectIdentifier(connection)
        handles.insert(connection)
        let handlesRef = handles
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                handlesRef.remove(id)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data(), expectedToken: expectedToken)
    }

    private nonisolated func receiveRequest(
        on connection: NWConnection,
        buffer: Data,
        expectedToken: String
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data { accumulated.append(data) }
            if accumulated.count > Self.maxRequestBytes {
                self.sendHTTPResponse(
                    on: connection,
                    status: "413 Payload Too Large",
                    body: Data(#"{"error":"payload too large"}"#.utf8)
                )
                return
            }
            switch Self.parseHTTPRequest(from: accumulated) {
            case .complete(let parsed):
                Task { @MainActor [weak self] in
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    let (status, responseBody) = self.handleHTTPRequest(parsed, expectedToken: expectedToken)
                    self.sendHTTPResponse(on: connection, status: status, body: responseBody)
                }
                return
            case .invalid(let status):
                self.sendHTTPResponse(
                    on: connection,
                    status: status,
                    body: Data(#"{"error":"invalid HTTP request"}"#.utf8)
                )
                return
            case .incomplete:
                break
            }
            if isComplete {
                self.sendHTTPResponse(
                    on: connection,
                    status: "400 Bad Request",
                    body: Data(#"{"error":"incomplete HTTP request"}"#.utf8)
                )
                return
            }
            self.receiveRequest(on: connection, buffer: accumulated, expectedToken: expectedToken)
        }
    }

    private nonisolated func sendHTTPResponse(on connection: NWConnection, status: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private enum HTTPParseOutcome: Sendable {
        case incomplete
        case invalid(String)
        case complete(ParsedHTTPRequest)
    }

    private nonisolated static func parseHTTPRequest(from data: Data) -> HTTPParseOutcome {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let headerEnd = data.range(of: separator) else { return .incomplete }
        guard let headerString = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid("400 Bad Request")
        }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .invalid("400 Bad Request") }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return .invalid("400 Bad Request") }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[name] = value
            }
        }
        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0 else {
                return .invalid("400 Bad Request")
            }
            if parsed > maxRequestBytes {
                return .invalid("413 Payload Too Large")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        let bodyStart = headerEnd.upperBound
        guard data.count - bodyStart >= contentLength else { return .incomplete }
        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        return .complete(ParsedHTTPRequest(method: method, path: path, headers: headers, body: body))
    }

    private func handleHTTPRequest(
        _ request: ParsedHTTPRequest,
        expectedToken: String
    ) -> (status: String, body: Data) {
        guard request.method == "POST", request.path == "/mcp" else {
            return ("405 Method Not Allowed", Data(#"{"error":"POST /mcp required"}"#.utf8))
        }
        let authHeader = request.headers["authorization"] ?? ""
        let expectedHeader = "Bearer \(expectedToken)"
        guard Self.constantTimeEquals(authHeader, expectedHeader) else {
            return ("401 Unauthorized", Data(#"{"error":"invalid or missing bearer token"}"#.utf8))
        }
        let snapshot = snapshotProvider?() ?? IDEMCPWorkspaceSnapshot()
        let reader = bufferReader
        guard let response = Self.handleJSONRPC(
            request.body,
            snapshot: snapshot,
            bufferReader: { relPath, maxBytes in
                reader?(relPath, maxBytes)
            }
        ) else {
            return ("202 Accepted", Data())
        }
        return ("200 OK", response)
    }

    /// Pure deterministic MCP JSON-RPC 2.0 dispatcher (testable directly without sockets).
    /// Returns `nil` for JSON-RPC notifications (e.g. `notifications/initialized` or messages without `id`)
    /// so strict MCP clients never receive an unsolicited response payload.
    nonisolated static func handleJSONRPC(
        _ data: Data,
        snapshot: IDEMCPWorkspaceSnapshot,
        bufferReader: ((_ relativePath: String, _ maxBytes: Int) -> String?)? = nil
    ) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String else {
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Invalid JSON-RPC payload"]
            ])
        }
        let hasID = json["id"] != nil && !(json["id"] is NSNull)
        if method.hasPrefix("notifications/") || !hasID {
            return nil
        }
        let id: Any = json["id"] ?? NSNull()
        let params = json["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "protocolVersion": "2024-11-05",
                    "serverInfo": ["name": "macidea-ide-mcp", "version": "0.4.0"],
                    "capabilities": ["tools": [:]]
                ]
            ])
        case "ping":
            return encodeJSON(["jsonrpc": "2.0", "id": id, "result": [:]])
        case "tools/list":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id,
                "result": ["tools": Self.toolDefinitions]
            ])
        case "tools/call":
            let toolName = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            return handleToolCall(
                id: id,
                name: toolName,
                arguments: arguments,
                snapshot: snapshot,
                bufferReader: bufferReader
            )
        default:
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": -32601, "message": "Method not found: \(method)"]
            ])
        }
    }

    private nonisolated static var toolDefinitions: [[String: Any]] {
        [
        [
            "name": "ide_workspace_info",
            "description": "Returns active workspace path, active file, cursor position, and open tab count.",
            "inputSchema": ["type": "object", "properties": [:]]
        ],
        [
            "name": "ide_open_documents",
            "description": "Lists currently open editor documents with dirty flags and line counts.",
            "inputSchema": ["type": "object", "properties": [:]]
        ],
        [
            "name": "ide_read_open_buffer",
            "description": "Reads the live unsaved/saved editor buffer for an open workspace file (capped at 64 KiB).",
            "inputSchema": [
                "type": "object",
                "properties": ["relative_path": ["type": "string"]],
                "required": ["relative_path"]
            ]
        ],
        [
            "name": "ide_diagnostics",
            "description": "Returns current IDE diagnostics and problems (capped at 100 entries).",
            "inputSchema": ["type": "object", "properties": [:]]
        ],
        [
            "name": "ide_git_status",
            "description": "Returns the current Git branch and modified files in the active workspace.",
            "inputSchema": ["type": "object", "properties": [:]]
        ]
        ]
    }

    private nonisolated static func handleToolCall(
        id: Any,
        name: String,
        arguments: [String: Any],
        snapshot: IDEMCPWorkspaceSnapshot,
        bufferReader: ((_ relativePath: String, _ maxBytes: Int) -> String?)?
    ) -> Data {
        let textResult: String
        switch name {
        case "ide_workspace_info":
            let payload: [String: Any] = [
                "workspacePath": snapshot.workspacePath ?? "",
                "activeRelativePath": snapshot.activeRelativePath ?? "",
                "cursorLine": snapshot.cursorLine ?? 0,
                "cursorColumn": snapshot.cursorColumn ?? 0,
                "openDocumentCount": snapshot.openDocuments.count
            ]
            textResult = String(data: encodeJSON(payload), encoding: .utf8) ?? "{}"
        case "ide_open_documents":
            let docs: [[String: Any]] = snapshot.openDocuments.map { doc in
                [
                    "relativePath": doc.relativePath,
                    "isDirty": doc.isDirty,
                    "lineCount": doc.lineCount,
                    "isActive": doc.isActive
                ]
            }
            textResult = String(data: encodeJSON(["documents": docs]), encoding: .utf8) ?? "{}"
        case "ide_read_open_buffer":
            let relPath = (arguments["relative_path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !relPath.isEmpty,
                  !relPath.contains(".."),
                  snapshot.openDocuments.contains(where: { $0.relativePath == relPath }),
                  let boundedText = bufferReader?(relPath, maxBufferReadBytes) else {
                return encodeJSON([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "isError": true,
                        "content": [["type": "text", "text": "Open buffer not found: \(relPath)"]]
                    ]
                ])
            }
            textResult = boundedText
        case "ide_diagnostics":
            let items: [[String: Any]] = snapshot.diagnostics.prefix(100).map { diag in
                [
                    "relativePath": diag.relativePath,
                    "line": diag.line,
                    "severity": diag.severity,
                    "message": diag.message
                ]
            }
            textResult = String(data: encodeJSON(["diagnostics": items]), encoding: .utf8) ?? "{}"
        case "ide_git_status":
            let payload: [String: Any] = [
                "branch": snapshot.gitBranch ?? "",
                "changedFiles": Array(snapshot.gitChangedFiles.prefix(200))
            ]
            textResult = String(data: encodeJSON(payload), encoding: .utf8) ?? "{}"
        default:
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": -32602, "message": "Unknown tool: \(name)"]
            ])
        }
        return encodeJSON([
            "jsonrpc": "2.0",
            "id": id,
            "result": [
                "content": [["type": "text", "text": textResult]]
            ]
        ])
    }

    private nonisolated static func encodeJSON(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
            ?? Data("{}".utf8)
    }

    static func generateNonce256Hex() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for idx in bytes.indices {
                bytes[idx] = UInt8.random(in: 0...255)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for idx in a.indices {
            diff |= a[idx] ^ b[idx]
        }
        return diff == 0
    }
}

enum MacIDEMCPServerError: LocalizedError {
    case portUnavailable

    var errorDescription: String? {
        "Unable to bind loopback port for MacIDEA IDE MCP server."
    }
}
