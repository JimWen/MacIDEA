import Foundation

public struct HTTPKeyValueItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String
    public var enabled: Bool
    public var isFile: Bool

    public init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        enabled: Bool = true,
        isFile: Bool = false
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.enabled = enabled
        self.isFile = isFile
    }
}

public enum HTTPAuthConfig: Equatable, Codable, Sendable {
    case none
    case bearer(token: String)
    case basic(username: String, password: String)
    case apiKey(key: String, value: String, inQuery: Bool)

    public var kindTitle: String {
        switch self {
        case .none: "No Auth"
        case .bearer: "Bearer Token"
        case .basic: "Basic Auth"
        case .apiKey: "API Key"
        }
    }
}

public enum HTTPBodyConfig: Equatable, Codable, Sendable {
    case none
    case json(text: String)
    case raw(text: String, contentType: String)
    case formUrlEncoded(fields: [HTTPKeyValueItem])
    case multipart(fields: [HTTPKeyValueItem])
    case graphql(query: String, variables: String)

    public var kindTitle: String {
        switch self {
        case .none: "None"
        case .json: "JSON"
        case .raw: "Raw"
        case .formUrlEncoded: "Form URL-Encoded"
        case .multipart: "Multipart"
        case .graphql: "GraphQL"
        }
    }
}

public enum HTTPAssertionKind: String, CaseIterable, Equatable, Codable, Sendable, Identifiable {
    case statusEquals
    case status2xx
    case headerContains
    case bodyContains
    case jsonPathExists
    case jsonPathEquals
    case responseTimeUnderMs

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .statusEquals: "Status =="
        case .status2xx: "Status is 2xx"
        case .headerContains: "Header contains"
        case .bodyContains: "Body contains"
        case .jsonPathExists: "JSONPath exists"
        case .jsonPathEquals: "JSONPath =="
        case .responseTimeUnderMs: "Latency < ms"
        }
    }
}

public struct HTTPAssertionRule: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var kind: HTTPAssertionKind
    public var target: String
    public var expected: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        kind: HTTPAssertionKind = .status2xx,
        target: String = "",
        expected: String = "200",
        enabled: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.target = target
        self.expected = expected
        self.enabled = enabled
    }
}

public enum HTTPExtractionSource: String, CaseIterable, Equatable, Codable, Sendable, Identifiable {
    case jsonPath
    case header
    case status

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .jsonPath: "JSONPath"
        case .header: "Header"
        case .status: "Status Code"
        }
    }
}

public struct HTTPExtractionRule: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var variableName: String
    public var source: HTTPExtractionSource
    public var path: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        variableName: String = "",
        source: HTTPExtractionSource = .jsonPath,
        path: String = "",
        enabled: Bool = true
    ) {
        self.id = id
        self.variableName = variableName
        self.source = source
        self.path = path
        self.enabled = enabled
    }
}

public struct HTTPRequestItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var method: String
    public var url: String
    public var queryParams: [HTTPKeyValueItem]
    public var headers: [HTTPKeyValueItem]
    public var auth: HTTPAuthConfig
    public var body: HTTPBodyConfig
    public var assertions: [HTTPAssertionRule]
    public var extractions: [HTTPExtractionRule]
    public var timeoutMs: Int
    public var followRedirects: Bool
    public var verifyTLS: Bool

    public init(
        id: UUID = UUID(),
        name: String = "New Request",
        method: String = "GET",
        url: String = "https://httpbin.org/get",
        queryParams: [HTTPKeyValueItem] = [],
        headers: [HTTPKeyValueItem] = [],
        auth: HTTPAuthConfig = .none,
        body: HTTPBodyConfig = .none,
        assertions: [HTTPAssertionRule] = [],
        extractions: [HTTPExtractionRule] = [],
        timeoutMs: Int = 30_000,
        followRedirects: Bool = true,
        verifyTLS: Bool = true
    ) {
        self.id = id
        self.name = name
        self.method = method
        self.url = url
        self.queryParams = queryParams
        self.headers = headers
        self.auth = auth
        self.body = body
        self.assertions = assertions
        self.extractions = extractions
        self.timeoutMs = timeoutMs
        self.followRedirects = followRedirects
        self.verifyTLS = verifyTLS
    }
}

public struct HTTPCollectionItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var requests: [HTTPRequestItem]

    public init(id: UUID = UUID(), name: String, requests: [HTTPRequestItem] = []) {
        self.id = id
        self.name = name
        self.requests = requests
    }
}

public struct HTTPEnvironmentVariable: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String
    public var isSecret: Bool
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        isSecret: Bool = false,
        enabled: Bool = true
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.isSecret = isSecret
        self.enabled = enabled
    }
}

public struct HTTPEnvironmentItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var variables: [HTTPEnvironmentVariable]

    public init(id: UUID = UUID(), name: String, variables: [HTTPEnvironmentVariable] = []) {
        self.id = id
        self.name = name
        self.variables = variables
    }
}

public struct HTTPCookieItem: Identifiable, Equatable, Codable, Sendable {
    public var id: String { "\(name)|\(domain ?? "")|\(path ?? "")" }
    public let name: String
    public let value: String
    public let domain: String?
    public let path: String?

    public init(name: String, value: String, domain: String?, path: String?) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
    }
}

public struct HTTPTimingBreakdown: Equatable, Codable, Sendable {
    public let totalMs: Int
    public let ttfbMs: Int
    public let downloadMs: Int

    public init(totalMs: Int, ttfbMs: Int, downloadMs: Int) {
        self.totalMs = totalMs
        self.ttfbMs = ttfbMs
        self.downloadMs = downloadMs
    }
}

public struct HTTPAssertionResult: Identifiable, Equatable, Codable, Sendable {
    public var id: String { ruleID }
    public let ruleID: String
    public let passed: Bool
    public let actual: String
    public let message: String

    public init(ruleID: String, passed: Bool, actual: String, message: String) {
        self.ruleID = ruleID
        self.passed = passed
        self.actual = actual
        self.message = message
    }
}

public struct HTTPResponseSnapshot: Equatable, Codable, Sendable {
    public let status: Int
    public let statusText: String
    public let httpVersion: String
    public let finalURL: String
    public let headers: [HTTPKeyValueItem]
    public let cookies: [HTTPCookieItem]
    public let body: String
    public let prettyBody: String?
    public let contentType: String
    public let isBinary: Bool
    public let truncated: Bool
    public let sizeBytes: Int
    public let timing: HTTPTimingBreakdown
    public let assertionResults: [HTTPAssertionResult]
    public let extractedVariables: [String: String]

    public init(
        status: Int,
        statusText: String,
        httpVersion: String,
        finalURL: String,
        headers: [HTTPKeyValueItem],
        cookies: [HTTPCookieItem],
        body: String,
        prettyBody: String?,
        contentType: String,
        isBinary: Bool,
        truncated: Bool,
        sizeBytes: Int,
        timing: HTTPTimingBreakdown,
        assertionResults: [HTTPAssertionResult],
        extractedVariables: [String: String]
    ) {
        self.status = status
        self.statusText = statusText
        self.httpVersion = httpVersion
        self.finalURL = finalURL
        self.headers = headers
        self.cookies = cookies
        self.body = body
        self.prettyBody = prettyBody
        self.contentType = contentType
        self.isBinary = isBinary
        self.truncated = truncated
        self.sizeBytes = sizeBytes
        self.timing = timing
        self.assertionResults = assertionResults
        self.extractedVariables = extractedVariables
    }
}

public struct HTTPHistoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let request: HTTPRequestItem
    public let status: Int?
    public let totalMs: Int?
    public let errorMessage: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        request: HTTPRequestItem,
        status: Int? = nil,
        totalMs: Int? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.request = request
        self.status = status
        self.totalMs = totalMs
        self.errorMessage = errorMessage
    }
}

public struct HTTPClientWorkspaceState: Equatable, Codable, Sendable {
    public var collections: [HTTPCollectionItem]
    public var environments: [HTTPEnvironmentItem]
    public var activeEnvironmentID: UUID?
    public var history: [HTTPHistoryEntry]
    public var proxyURL: String

    public init(
        collections: [HTTPCollectionItem] = [],
        environments: [HTTPEnvironmentItem] = [],
        activeEnvironmentID: UUID? = nil,
        history: [HTTPHistoryEntry] = [],
        proxyURL: String = ""
    ) {
        self.collections = collections
        self.environments = environments
        self.activeEnvironmentID = activeEnvironmentID
        self.history = history
        self.proxyURL = proxyURL
    }

    public static func defaultStarter() -> HTTPClientWorkspaceState {
        let starterRequest = HTTPRequestItem(
            name: "Health Check",
            method: "GET",
            url: "{{baseUrl}}/get",
            headers: [HTTPKeyValueItem(key: "Accept", value: "application/json")],
            assertions: [HTTPAssertionRule(kind: .status2xx, target: "", expected: "200")]
        )
        let collection = HTTPCollectionItem(name: "Default Collection", requests: [starterRequest])
        let localEnv = HTTPEnvironmentItem(
            name: "Local",
            variables: [HTTPEnvironmentVariable(key: "baseUrl", value: "https://httpbin.org")]
        )
        return HTTPClientWorkspaceState(
            collections: [collection],
            environments: [localEnv],
            activeEnvironmentID: localEnv.id
        )
    }
}

public struct HTTPParsedDocument: Equatable, Sendable {
    public let variables: [String: String]
    public let requests: [HTTPRequestItem]

    public init(variables: [String: String], requests: [HTTPRequestItem]) {
        self.variables = variables
        self.requests = requests
    }
}

public struct HTTPImportedCollection: Equatable, Sendable {
    public let name: String
    public let variables: [String: String]
    public let requests: [HTTPRequestItem]

    public init(name: String, variables: [String: String], requests: [HTTPRequestItem]) {
        self.name = name
        self.variables = variables
        self.requests = requests
    }
}

/// Capability exported by the official `HTTPSupport.bundle` plugin so host UI
/// renders Postman-grade request workflows without linking the plugin directly.
@MainActor
public protocol HTTPClientToolCapability: AnyObject {
    func loadWorkspaceState(workspaceURL: URL?) -> HTTPClientWorkspaceState
    func saveWorkspaceState(_ state: HTTPClientWorkspaceState, workspaceURL: URL?)
    func execute(
        request: HTTPRequestItem,
        environment: HTTPEnvironmentItem?,
        extraVariables: [String: String],
        proxyURL: String?,
        operationID: String
    ) async throws -> HTTPResponseSnapshot
    func cancel(operationID: String)
    func parseHTTPFile(content: String) async throws -> HTTPParsedDocument
    func importPostmanCollection(json: String) async throws -> HTTPImportedCollection
    func exportPostmanCollection(name: String, requests: [HTTPRequestItem]) async throws -> String
    func importCURL(command: String) async throws -> HTTPRequestItem
    func exportCURL(request: HTTPRequestItem, environment: HTTPEnvironmentItem?) async throws -> String
}
