import Foundation
import MacIDEAModuleAPI

/// Additive versioned host service identifiers introduced for v1.x official
/// native plugins without mutating frozen v1 plugin manifest or ABI structs.
public extension PluginHostServiceID {
    /// Resolves installed plugin package directories and signed sidecar binaries.
    static let packageResourcesV1 = Self("dev.macidea.host.package-resources.v1")
    /// Runs plugin-owned signed sidecar executables under host process management.
    static let sidecarV1 = Self("dev.macidea.host.sidecar.v1")
    /// Persists scoped plugin state under workspace or application support storage.
    static let storageV1 = Self("dev.macidea.host.storage.v1")
    /// Stores sensitive plugin tokens/credentials via host secure storage.
    static let secretsV1 = Self("dev.macidea.host.secrets.v1")
    /// Exposes narrow host UI feedback helpers (clipboard, notifications).
    static let uiFeedbackV1 = Self("dev.macidea.host.ui-feedback.v1")
}

/// Resolves files and signed sidecar executables inside an installed plugin package.
@MainActor
public protocol PluginPackageResourceProviding: AnyObject {
    func packageURL(for pluginID: PluginID) -> URL?
    func resourceURL(relativePath: String, for pluginID: PluginID) -> URL?
    func sidecarExecutableURL(named executableName: String, for pluginID: PluginID) -> URL?
}

public struct PluginSidecarRequest: Equatable, Sendable {
    public let pluginID: PluginID
    public let executableName: String
    public let arguments: [String]
    public let workingDirectory: URL?
    public let environment: [String: String]?
    public let standardInput: Data?
    public let timeoutSeconds: TimeInterval
    public let operationID: String?

    public init(
        pluginID: PluginID,
        executableName: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        standardInput: Data? = nil,
        timeoutSeconds: TimeInterval = 30,
        operationID: String? = nil
    ) {
        self.pluginID = pluginID
        self.executableName = executableName
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.standardInput = standardInput
        self.timeoutSeconds = max(0.5, min(timeoutSeconds, 300))
        self.operationID = operationID
    }
}

public struct PluginSidecarResponse: Equatable, Sendable {
    public let exitCode: Int32
    public let standardOutput: Data
    public let standardError: Data

    public init(exitCode: Int32, standardOutput: Data, standardError: Data = Data()) {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
    }

    public var succeeded: Bool { exitCode == 0 }
}

public enum PluginSidecarError: Error, LocalizedError, Equatable, Sendable {
    case executableNotFound(pluginID: PluginID, executableName: String)
    case invalidExecutablePath(pluginID: PluginID, executableName: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .executableNotFound(pluginID, name):
            "Sidecar executable '\(name)' was not found for plugin \(pluginID)."
        case let .invalidExecutablePath(pluginID, name):
            "Sidecar executable path '\(name)' is invalid for plugin \(pluginID)."
        case .cancelled:
            "The sidecar request was cancelled."
        }
    }
}

/// Runs signed plugin sidecars asynchronously with bounded timeout, output cap,
/// and managed process teardown so plugins never spawn raw processes directly.
public protocol PluginSidecarExecuting: AnyObject, Sendable {
    func execute(_ request: PluginSidecarRequest) async throws -> PluginSidecarResponse
    func cancel(operationID: String)
}

/// Optional lifecycle hook for hosts with reusable sidecar processes.
public protocol PluginSidecarWorkerResetting: Sendable {
    func resetWorkers() async
}

public enum PluginStorageScope: Equatable, Sendable {
    case global
    case workspace(URL)
}

/// Sandboxed key-value / JSON blob storage scoped per plugin ID.
public protocol PluginStorageProviding: AnyObject, Sendable {
    func readData(pluginID: PluginID, key: String, scope: PluginStorageScope) throws -> Data?
    func writeData(_ data: Data, pluginID: PluginID, key: String, scope: PluginStorageScope) throws
    func deleteData(pluginID: PluginID, key: String, scope: PluginStorageScope) throws
}

/// Sandboxed secret storage scoped per plugin ID (Keychain or atomic 0o600 file).
public protocol PluginSecretsProviding: AnyObject, Sendable {
    func readSecret(pluginID: PluginID, key: String) throws -> String?
    func writeSecret(_ value: String, pluginID: PluginID, key: String) throws
    func deleteSecret(pluginID: PluginID, key: String) throws
}

@MainActor
public protocol PluginUIFeedbackProviding: AnyObject {
    func copyToClipboard(_ value: String)
    func showNotification(_ message: String)
}
