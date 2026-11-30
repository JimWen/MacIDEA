import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

public enum HTTPClientRuntimeError: Error, LocalizedError, Equatable, Sendable {
    case sidecarUnavailable
    case sidecarFailed(String)
    case invalidResponsePayload

    public var errorDescription: String? {
        switch self {
        case .sidecarUnavailable:
            "The HTTP Client sidecar service is unavailable."
        case let .sidecarFailed(message):
            message
        case .invalidResponsePayload:
            "The HTTP Client sidecar returned an invalid response."
        }
    }
}

/// Official HTTP Client plugin runtime. Delegates all network execution and
/// format conversion (`.http`, Postman v2.1, cURL) to the signed Rust
/// `macidea-http-sidecar` via host `PluginSidecarExecuting`, and persists state
/// through `PluginStorageProviding` + `PluginSecretsProviding`.
@MainActor
public final class HTTPClientRuntime: HTTPClientToolCapability {
    public static let sidecarExecutableName = "macidea-http-sidecar"
    private static let workspaceStorageKey = "workspace.json"
    private static let maxHistoryEntries = 100

    private let pluginID: PluginID
    private let sidecar: (any PluginSidecarExecuting)?
    private let storage: (any PluginStorageProviding)?
    private let secrets: (any PluginSecretsProviding)?
    private let uiFeedback: (any PluginUIFeedbackProviding)?
    private var activeOperationIDs: Set<String> = []

    public init(
        pluginID: PluginID = OfficialPluginCatalog.httpClientPluginID,
        sidecar: (any PluginSidecarExecuting)?,
        storage: (any PluginStorageProviding)?,
        secrets: (any PluginSecretsProviding)?,
        uiFeedback: (any PluginUIFeedbackProviding)? = nil
    ) {
        self.pluginID = pluginID
        self.sidecar = sidecar
        self.storage = storage
        self.secrets = secrets
        self.uiFeedback = uiFeedback
    }

    public func loadWorkspaceState(workspaceURL: URL?) -> HTTPClientWorkspaceState {
        let scope: PluginStorageScope = workspaceURL.map { .workspace($0) } ?? .global
        guard let storage,
              let data = try? storage.readData(
                  pluginID: pluginID,
                  key: Self.workspaceStorageKey,
                  scope: scope
              ),
              var decoded = try? JSONDecoder().decode(HTTPClientWorkspaceState.self, from: data) else {
            return .defaultStarter()
        }
        hydrateSecrets(into: &decoded)
        if decoded.collections.isEmpty && decoded.environments.isEmpty && decoded.history.isEmpty {
            return .defaultStarter()
        }
        return decoded
    }

    public func saveWorkspaceState(_ state: HTTPClientWorkspaceState, workspaceURL: URL?) {
        guard let storage else { return }
        var sanitized = state
        if sanitized.history.count > Self.maxHistoryEntries {
            sanitized.history = Array(sanitized.history.prefix(Self.maxHistoryEntries))
        }
        guard persistAndStripSecrets(in: &sanitized) else { return }
        redactSensitiveHistoryFields(in: &sanitized.history)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(sanitized) else { return }
        let scope: PluginStorageScope = workspaceURL.map { .workspace($0) } ?? .global
        try? storage.writeData(data, pluginID: pluginID, key: Self.workspaceStorageKey, scope: scope)
    }

    public func execute(
        request: HTTPRequestItem,
        environment: HTTPEnvironmentItem?,
        extraVariables: [String: String],
        proxyURL: String?,
        operationID: String
    ) async throws -> HTTPResponseSnapshot {
        let variables = mergedVariables(environment: environment, extra: extraVariables)
        let normalizedProxy = proxyURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = WireCommand.execute(
            request: WireExecuteRequestInput(
                request: WireRequestSpec(from: request),
                variables: variables,
                proxyUrl: (normalizedProxy?.isEmpty == false) ? normalizedProxy : nil
            )
        )
        let timeoutSeconds = max(5.0, min(TimeInterval(request.timeoutMs) / 1000.0 + 10.0, 300.0))
        let wire: WireExecuteResponseOutput = try await runSidecar(
            command: command,
            timeoutSeconds: timeoutSeconds,
            operationID: operationID
        )
        return wire.toContract()
    }

    public func cancel(operationID: String) {
        activeOperationIDs.remove(operationID)
        sidecar?.cancel(operationID: operationID)
    }

    public func cancelAllOperations() {
        let ids = activeOperationIDs
        activeOperationIDs.removeAll()
        for id in ids {
            sidecar?.cancel(operationID: id)
        }
    }

    public func parseHTTPFile(content: String) async throws -> HTTPParsedDocument {
        let wire: WireParsedHttpFileOutput = try await runSidecar(
            command: .parseHttpFile(content: content),
            timeoutSeconds: 15,
            operationID: "http-parse-\(UUID().uuidString)"
        )
        return HTTPParsedDocument(
            variables: wire.variables,
            requests: wire.requests.map { $0.toContract() }
        )
    }

    public func importPostmanCollection(json: String) async throws -> HTTPImportedCollection {
        let wire: WireImportedCollectionOutput = try await runSidecar(
            command: .importPostman(json: json),
            timeoutSeconds: 15,
            operationID: "http-import-postman-\(UUID().uuidString)"
        )
        return HTTPImportedCollection(
            name: wire.name,
            variables: wire.variables,
            requests: wire.requests.map { $0.toContract() }
        )
    }

    public func exportPostmanCollection(name: String, requests: [HTTPRequestItem]) async throws -> String {
        let wire: WireExportPostmanOutput = try await runSidecar(
            command: .exportPostman(collection: WirePostmanExportInput(
                name: name,
                requests: requests.map(WireRequestSpec.init(from:))
            )),
            timeoutSeconds: 15,
            operationID: "http-export-postman-\(UUID().uuidString)"
        )
        return wire.json
    }

    public func importCURL(command: String) async throws -> HTTPRequestItem {
        let wire: WireRequestSpec = try await runSidecar(
            command: .importCurl(curl: command),
            timeoutSeconds: 15,
            operationID: "http-import-curl-\(UUID().uuidString)"
        )
        return wire.toContract()
    }

    public func exportCURL(request: HTTPRequestItem, environment: HTTPEnvironmentItem?) async throws -> String {
        // Never expand secret environment variables or emit literal auth/header credentials
        // into plaintext clipboard cURL; preserve {{var}} placeholders and redact literals.
        let variables = mergedVariables(environment: environment, extra: [:], includeSecrets: false)
        let sanitizedRequest = redactedRequestForExport(request)
        let wire: WireExportCurlOutput = try await runSidecar(
            command: .exportCurl(request: WireRequestSpec(from: sanitizedRequest), variables: variables),
            timeoutSeconds: 15,
            operationID: "http-export-curl-\(UUID().uuidString)"
        )
        return wire.command
    }

    private func redactedRequestForExport(_ request: HTTPRequestItem) -> HTTPRequestItem {
        var copy = request
        switch copy.auth {
        case .bearer(let token) where !token.isEmpty && !Self.isTemplatePlaceholder(token):
            copy.auth = .bearer(token: "<REDACTED>")
        case .basic(let user, let pass) where !pass.isEmpty && !Self.isTemplatePlaceholder(pass):
            copy.auth = .basic(username: user, password: "<REDACTED>")
        case .apiKey(let k, let val, let inQuery) where !val.isEmpty && !Self.isTemplatePlaceholder(val):
            copy.auth = .apiKey(key: k, value: "<REDACTED>", inQuery: inQuery)
        default:
            break
        }
        let sensitiveHeaderNames: Set<String> = [
            "authorization", "proxy-authorization", "x-api-key", "cookie", "set-cookie"
        ]
        for idx in copy.headers.indices {
            let headerKey = copy.headers[idx].key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let headerVal = copy.headers[idx].value
            if sensitiveHeaderNames.contains(headerKey),
               !headerVal.isEmpty,
               !Self.isTemplatePlaceholder(headerVal) {
                copy.headers[idx].value = "<REDACTED>"
            }
        }
        return copy
    }

    // MARK: - Private Helpers

    private func mergedVariables(
        environment: HTTPEnvironmentItem?,
        extra: [String: String],
        includeSecrets: Bool = true
    ) -> [String: String] {
        var result: [String: String] = [:]
        if let environment {
            for variable in environment.variables where variable.enabled {
                if variable.isSecret && !includeSecrets { continue }
                let key = variable.key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                result[key] = variable.value
            }
        }
        for (key, value) in extra {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            result[trimmed] = value
        }
        return result
    }

    private func secretKey(environmentID: UUID, variableID: UUID) -> String {
        "env.\(environmentID.uuidString).\(variableID.uuidString)"
    }

    private func requestAuthSecretKey(requestID: UUID) -> String {
        "req.\(requestID.uuidString).auth"
    }

    private static func isTemplatePlaceholder(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("{{") && trimmed.hasSuffix("}}")
    }

    private func hydrateSecrets(into state: inout HTTPClientWorkspaceState) {
        guard let secrets else { return }
        for envIndex in state.environments.indices {
            let envID = state.environments[envIndex].id
            for varIndex in state.environments[envIndex].variables.indices {
                guard state.environments[envIndex].variables[varIndex].isSecret else { continue }
                let varID = state.environments[envIndex].variables[varIndex].id
                if let value = try? secrets.readSecret(
                    pluginID: pluginID,
                    key: secretKey(environmentID: envID, variableID: varID)
                ) {
                    state.environments[envIndex].variables[varIndex].value = value
                }
            }
        }
        for colIndex in state.collections.indices {
            for reqIndex in state.collections[colIndex].requests.indices {
                let req = state.collections[colIndex].requests[reqIndex]
                guard let stored = try? secrets.readSecret(
                    pluginID: pluginID,
                    key: requestAuthSecretKey(requestID: req.id)
                ) else { continue }
                switch req.auth {
                case .bearer(let token) where token.isEmpty:
                    state.collections[colIndex].requests[reqIndex].auth = .bearer(token: stored)
                case .basic(let user, let pass) where pass.isEmpty:
                    state.collections[colIndex].requests[reqIndex].auth = .basic(username: user, password: stored)
                case .apiKey(let key, let value, let inQuery) where value.isEmpty:
                    state.collections[colIndex].requests[reqIndex].auth = .apiKey(key: key, value: stored, inQuery: inQuery)
                default:
                    break
                }
            }
        }
    }

    /// Persists secrets into `PluginSecretsProviding` and strips them from the
    /// JSON state before writing to disk. Returns `false` if secret persistence
    /// fails so existing on-disk state is not overwritten with blanked secrets.
    private func persistAndStripSecrets(in state: inout HTTPClientWorkspaceState) -> Bool {
        for envIndex in state.environments.indices {
            let envID = state.environments[envIndex].id
            for varIndex in state.environments[envIndex].variables.indices {
                let variable = state.environments[envIndex].variables[varIndex]
                let key = secretKey(environmentID: envID, variableID: variable.id)
                if variable.isSecret {
                    if !variable.value.isEmpty {
                        guard let secrets else {
                            // Never write plaintext secrets to workspace.json when secret store is absent.
                            state.environments[envIndex].variables[varIndex].value = ""
                            continue
                        }
                        do {
                            try secrets.writeSecret(variable.value, pluginID: pluginID, key: key)
                        } catch {
                            return false
                        }
                    } else if let secrets {
                        try? secrets.deleteSecret(pluginID: pluginID, key: key)
                    }
                    state.environments[envIndex].variables[varIndex].value = ""
                } else if let secrets {
                    try? secrets.deleteSecret(pluginID: pluginID, key: key)
                }
            }
        }
        for colIndex in state.collections.indices {
            for reqIndex in state.collections[colIndex].requests.indices {
                let req = state.collections[colIndex].requests[reqIndex]
                let key = requestAuthSecretKey(requestID: req.id)
                switch req.auth {
                case .none:
                    try? secrets?.deleteSecret(pluginID: pluginID, key: key)
                case .bearer(let token) where !token.isEmpty && !Self.isTemplatePlaceholder(token):
                    if let secrets {
                        do { try secrets.writeSecret(token, pluginID: pluginID, key: key) } catch { return false }
                    }
                    state.collections[colIndex].requests[reqIndex].auth = .bearer(token: "")
                case .basic(let user, let pass) where !pass.isEmpty && !Self.isTemplatePlaceholder(pass):
                    if let secrets {
                        do { try secrets.writeSecret(pass, pluginID: pluginID, key: key) } catch { return false }
                    }
                    state.collections[colIndex].requests[reqIndex].auth = .basic(username: user, password: "")
                case .apiKey(let k, let value, let inQuery) where !value.isEmpty && !Self.isTemplatePlaceholder(value):
                    if let secrets {
                        do { try secrets.writeSecret(value, pluginID: pluginID, key: key) } catch { return false }
                    }
                    state.collections[colIndex].requests[reqIndex].auth = .apiKey(key: k, value: "", inQuery: inQuery)
                default:
                    break
                }
            }
        }
        return true
    }

    private func redactSensitiveHistoryFields(in history: inout [HTTPHistoryEntry]) {
        let sensitiveHeaderNames: Set<String> = [
            "authorization", "proxy-authorization", "x-api-key", "cookie", "set-cookie"
        ]
        for idx in history.indices {
            var req = history[idx].request
            switch req.auth {
            case .bearer(let token) where !token.isEmpty && !Self.isTemplatePlaceholder(token):
                req.auth = .bearer(token: "•••")
            case .basic(let user, let pass) where !pass.isEmpty && !Self.isTemplatePlaceholder(pass):
                req.auth = .basic(username: user, password: "•••")
            case .apiKey(let k, let val, let inQuery) where !val.isEmpty && !Self.isTemplatePlaceholder(val):
                req.auth = .apiKey(key: k, value: "•••", inQuery: inQuery)
            default:
                break
            }
            for hIdx in req.headers.indices {
                let headerKey = req.headers[hIdx].key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let headerVal = req.headers[hIdx].value
                if sensitiveHeaderNames.contains(headerKey),
                   !headerVal.isEmpty,
                   !Self.isTemplatePlaceholder(headerVal) {
                    req.headers[hIdx].value = "•••"
                }
            }
            history[idx] = HTTPHistoryEntry(
                id: history[idx].id,
                timestamp: history[idx].timestamp,
                request: req,
                status: history[idx].status,
                totalMs: history[idx].totalMs,
                errorMessage: history[idx].errorMessage
            )
        }
    }

    private func runSidecar<ResponsePayload: Decodable>(
        command: WireCommand,
        timeoutSeconds: TimeInterval,
        operationID: String
    ) async throws -> ResponsePayload {
        guard let sidecar else {
            throw HTTPClientRuntimeError.sidecarUnavailable
        }
        let inputData = try JSONEncoder().encode(command)
        let request = PluginSidecarRequest(
            pluginID: pluginID,
            executableName: Self.sidecarExecutableName,
            standardInput: inputData,
            timeoutSeconds: timeoutSeconds,
            operationID: operationID
        )
        activeOperationIDs.insert(operationID)
        defer { activeOperationIDs.remove(operationID) }

        let response = try await sidecar.execute(request)
        let trimmedOutput = extractJSONLine(from: response.standardOutput)
        guard !trimmedOutput.isEmpty,
              let envelope = try? JSONDecoder().decode(WireEnvelope<ResponsePayload>.self, from: trimmedOutput) else {
            let rawText = String(data: response.standardOutput, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !rawText.isEmpty {
                throw HTTPClientRuntimeError.sidecarFailed(rawText)
            }
            if !response.succeeded {
                throw HTTPClientRuntimeError.sidecarFailed(
                    "HTTP Client sidecar exited with status \(response.exitCode)."
                )
            }
            throw HTTPClientRuntimeError.invalidResponsePayload
        }
        if envelope.ok, let payload = envelope.payload {
            return payload
        }
        throw HTTPClientRuntimeError.sidecarFailed(envelope.error ?? "HTTP request failed.")
    }

    private func extractJSONLine(from data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        for line in text.split(whereSeparator: \.isNewline).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
                return Data(trimmed.utf8)
            }
        }
        return Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }
}

// MARK: - Rust Sidecar Wire Protocol (matches rust/macidea-http-sidecar/src/models.rs)

private enum WireCommand: Encodable {
    case execute(request: WireExecuteRequestInput)
    case parseHttpFile(content: String)
    case importPostman(json: String)
    case exportPostman(collection: WirePostmanExportInput)
    case importCurl(curl: String)
    case exportCurl(request: WireRequestSpec, variables: [String: String])

    private enum CodingKeys: String, CodingKey {
        case command
        case request
        case content
        case json
        case collection
        case curl
        case variables
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .execute(request):
            try container.encode("execute", forKey: .command)
            try container.encode(request, forKey: .request)
        case let .parseHttpFile(content):
            try container.encode("parseHttpFile", forKey: .command)
            try container.encode(content, forKey: .content)
        case let .importPostman(json):
            try container.encode("importPostman", forKey: .command)
            try container.encode(json, forKey: .json)
        case let .exportPostman(collection):
            try container.encode("exportPostman", forKey: .command)
            try container.encode(collection, forKey: .collection)
        case let .importCurl(curl):
            try container.encode("importCurl", forKey: .command)
            try container.encode(curl, forKey: .curl)
        case let .exportCurl(request, variables):
            try container.encode("exportCurl", forKey: .command)
            try container.encode(request, forKey: .request)
            try container.encode(variables, forKey: .variables)
        }
    }
}

private struct WireEnvelope<Payload: Decodable>: Decodable {
    let ok: Bool
    let payload: Payload?
    let error: String?
}

private struct WireKeyValueEntry: Codable {
    let key: String
    let value: String
    let enabled: Bool
    let isFile: Bool

    init(from item: HTTPKeyValueItem) {
        self.key = item.key
        self.value = item.value
        self.enabled = item.enabled
        self.isFile = item.isFile
    }

    func toContract() -> HTTPKeyValueItem {
        HTTPKeyValueItem(key: key, value: value, enabled: enabled, isFile: isFile)
    }
}

private enum WireAuthSpec: Codable {
    case none
    case bearer(token: String)
    case basic(username: String, password: String)
    case apiKey(key: String, value: String, inQuery: Bool)

    private enum CodingKeys: String, CodingKey {
        case kind, token, username, password, key, value, inQuery
    }

    init(from auth: HTTPAuthConfig) {
        switch auth {
        case .none: self = .none
        case let .bearer(token): self = .bearer(token: token)
        case let .basic(username, password): self = .basic(username: username, password: password)
        case let .apiKey(key, value, inQuery): self = .apiKey(key: key, value: value, inQuery: inQuery)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "none"
        switch kind {
        case "bearer":
            self = .bearer(token: try container.decodeIfPresent(String.self, forKey: .token) ?? "")
        case "basic":
            self = .basic(
                username: try container.decodeIfPresent(String.self, forKey: .username) ?? "",
                password: try container.decodeIfPresent(String.self, forKey: .password) ?? ""
            )
        case "apiKey":
            self = .apiKey(
                key: try container.decodeIfPresent(String.self, forKey: .key) ?? "",
                value: try container.decodeIfPresent(String.self, forKey: .value) ?? "",
                inQuery: try container.decodeIfPresent(Bool.self, forKey: .inQuery) ?? false
            )
        default:
            self = .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode("none", forKey: .kind)
        case let .bearer(token):
            try container.encode("bearer", forKey: .kind)
            try container.encode(token, forKey: .token)
        case let .basic(username, password):
            try container.encode("basic", forKey: .kind)
            try container.encode(username, forKey: .username)
            try container.encode(password, forKey: .password)
        case let .apiKey(key, value, inQuery):
            try container.encode("apiKey", forKey: .kind)
            try container.encode(key, forKey: .key)
            try container.encode(value, forKey: .value)
            try container.encode(inQuery, forKey: .inQuery)
        }
    }

    func toContract() -> HTTPAuthConfig {
        switch self {
        case .none: .none
        case let .bearer(token): .bearer(token: token)
        case let .basic(username, password): .basic(username: username, password: password)
        case let .apiKey(key, value, inQuery): .apiKey(key: key, value: value, inQuery: inQuery)
        }
    }
}

private enum WireBodySpec: Codable {
    case none
    case json(text: String)
    case raw(text: String, contentType: String)
    case formUrlEncoded(fields: [WireKeyValueEntry])
    case multipart(fields: [WireKeyValueEntry])
    case graphql(query: String, variables: String)

    private enum CodingKeys: String, CodingKey {
        case kind, text, contentType, fields, query, variables
    }

    init(from body: HTTPBodyConfig) {
        switch body {
        case .none: self = .none
        case let .json(text): self = .json(text: text)
        case let .raw(text, contentType): self = .raw(text: text, contentType: contentType)
        case let .formUrlEncoded(fields): self = .formUrlEncoded(fields: fields.map(WireKeyValueEntry.init(from:)))
        case let .multipart(fields): self = .multipart(fields: fields.map(WireKeyValueEntry.init(from:)))
        case let .graphql(query, variables): self = .graphql(query: query, variables: variables)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "none"
        switch kind {
        case "json":
            self = .json(text: try container.decodeIfPresent(String.self, forKey: .text) ?? "")
        case "raw":
            self = .raw(
                text: try container.decodeIfPresent(String.self, forKey: .text) ?? "",
                contentType: try container.decodeIfPresent(String.self, forKey: .contentType) ?? "text/plain"
            )
        case "formUrlEncoded":
            self = .formUrlEncoded(fields: try container.decodeIfPresent([WireKeyValueEntry].self, forKey: .fields) ?? [])
        case "multipart":
            self = .multipart(fields: try container.decodeIfPresent([WireKeyValueEntry].self, forKey: .fields) ?? [])
        case "graphql":
            self = .graphql(
                query: try container.decodeIfPresent(String.self, forKey: .query) ?? "",
                variables: try container.decodeIfPresent(String.self, forKey: .variables) ?? ""
            )
        default:
            self = .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode("none", forKey: .kind)
        case let .json(text):
            try container.encode("json", forKey: .kind)
            try container.encode(text, forKey: .text)
        case let .raw(text, contentType):
            try container.encode("raw", forKey: .kind)
            try container.encode(text, forKey: .text)
            try container.encode(contentType, forKey: .contentType)
        case let .formUrlEncoded(fields):
            try container.encode("formUrlEncoded", forKey: .kind)
            try container.encode(fields, forKey: .fields)
        case let .multipart(fields):
            try container.encode("multipart", forKey: .kind)
            try container.encode(fields, forKey: .fields)
        case let .graphql(query, variables):
            try container.encode("graphql", forKey: .kind)
            try container.encode(query, forKey: .query)
            try container.encode(variables, forKey: .variables)
        }
    }

    func toContract() -> HTTPBodyConfig {
        switch self {
        case .none: .none
        case let .json(text): .json(text: text)
        case let .raw(text, contentType): .raw(text: text, contentType: contentType)
        case let .formUrlEncoded(fields): .formUrlEncoded(fields: fields.map { $0.toContract() })
        case let .multipart(fields): .multipart(fields: fields.map { $0.toContract() })
        case let .graphql(query, variables): .graphql(query: query, variables: variables)
        }
    }
}

private struct WireAssertionRule: Codable {
    let id: String
    let kind: String
    let target: String
    let expected: String
    let enabled: Bool

    init(from rule: HTTPAssertionRule) {
        self.id = rule.id
        self.kind = rule.kind.rawValue
        self.target = rule.target
        self.expected = rule.expected
        self.enabled = rule.enabled
    }

    func toContract() -> HTTPAssertionRule {
        HTTPAssertionRule(
            id: id,
            kind: HTTPAssertionKind(rawValue: kind) ?? .status2xx,
            target: target,
            expected: expected,
            enabled: enabled
        )
    }
}

private struct WireExtractionRule: Codable {
    let id: String
    let variableName: String
    let source: String
    let path: String
    let enabled: Bool

    init(from rule: HTTPExtractionRule) {
        self.id = rule.id
        self.variableName = rule.variableName
        self.source = rule.source.rawValue
        self.path = rule.path
        self.enabled = rule.enabled
    }

    func toContract() -> HTTPExtractionRule {
        HTTPExtractionRule(
            id: id,
            variableName: variableName,
            source: HTTPExtractionSource(rawValue: source) ?? .jsonPath,
            path: path,
            enabled: enabled
        )
    }
}

private struct WireRequestSpec: Codable {
    let name: String
    let method: String
    let url: String
    let queryParams: [WireKeyValueEntry]
    let headers: [WireKeyValueEntry]
    let auth: WireAuthSpec
    let body: WireBodySpec
    let assertions: [WireAssertionRule]
    let extractions: [WireExtractionRule]
    let timeoutMs: Int
    let followRedirects: Bool
    let verifyTls: Bool

    init(from item: HTTPRequestItem) {
        self.name = item.name
        self.method = item.method
        self.url = item.url
        self.queryParams = item.queryParams.map(WireKeyValueEntry.init(from:))
        self.headers = item.headers.map(WireKeyValueEntry.init(from:))
        self.auth = WireAuthSpec(from: item.auth)
        self.body = WireBodySpec(from: item.body)
        self.assertions = item.assertions.map(WireAssertionRule.init(from:))
        self.extractions = item.extractions.map(WireExtractionRule.init(from:))
        self.timeoutMs = item.timeoutMs
        self.followRedirects = item.followRedirects
        self.verifyTls = item.verifyTLS
    }

    func toContract() -> HTTPRequestItem {
        HTTPRequestItem(
            name: name.isEmpty ? "Imported Request" : name,
            method: method.isEmpty ? "GET" : method,
            url: url,
            queryParams: queryParams.map { $0.toContract() },
            headers: headers.map { $0.toContract() },
            auth: auth.toContract(),
            body: body.toContract(),
            assertions: assertions.map { $0.toContract() },
            extractions: extractions.map { $0.toContract() },
            timeoutMs: timeoutMs,
            followRedirects: followRedirects,
            verifyTLS: verifyTls
        )
    }
}

private struct WireExecuteRequestInput: Encodable {
    let request: WireRequestSpec
    let variables: [String: String]
    let proxyUrl: String?
}

private struct WireCookieEntry: Decodable {
    let name: String
    let value: String
    let domain: String?
    let path: String?
}

private struct WireTimingBreakdown: Decodable {
    let totalMs: Int
    let ttfbMs: Int
    let downloadMs: Int
}

private struct WireAssertionResult: Decodable {
    let ruleId: String
    let passed: Bool
    let actual: String
    let message: String
}

private struct WireExecuteResponseOutput: Decodable {
    let status: Int
    let statusText: String
    let httpVersion: String
    let finalUrl: String
    let headers: [WireKeyValueEntry]
    let cookies: [WireCookieEntry]
    let body: String
    let prettyBody: String?
    let contentType: String
    let isBinary: Bool
    let truncated: Bool
    let sizeBytes: Int
    let timing: WireTimingBreakdown
    let assertionResults: [WireAssertionResult]
    let extractedVariables: [String: String]

    func toContract() -> HTTPResponseSnapshot {
        HTTPResponseSnapshot(
            status: status,
            statusText: statusText,
            httpVersion: httpVersion,
            finalURL: finalUrl,
            headers: headers.map { $0.toContract() },
            cookies: cookies.map { HTTPCookieItem(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path) },
            body: body,
            prettyBody: prettyBody,
            contentType: contentType,
            isBinary: isBinary,
            truncated: truncated,
            sizeBytes: sizeBytes,
            timing: HTTPTimingBreakdown(
                totalMs: timing.totalMs,
                ttfbMs: timing.ttfbMs,
                downloadMs: timing.downloadMs
            ),
            assertionResults: assertionResults.map {
                HTTPAssertionResult(ruleID: $0.ruleId, passed: $0.passed, actual: $0.actual, message: $0.message)
            },
            extractedVariables: extractedVariables
        )
    }
}

private struct WireParsedHttpFileOutput: Decodable {
    let variables: [String: String]
    let requests: [WireRequestSpec]
}

private struct WirePostmanExportInput: Encodable {
    let name: String
    let requests: [WireRequestSpec]
}

private struct WireImportedCollectionOutput: Decodable {
    let name: String
    let variables: [String: String]
    let requests: [WireRequestSpec]
}

private struct WireExportPostmanOutput: Decodable {
    let json: String
}

private struct WireExportCurlOutput: Decodable {
    let command: String
}
