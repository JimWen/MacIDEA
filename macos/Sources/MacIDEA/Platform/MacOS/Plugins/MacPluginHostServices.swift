import Foundation
import Security
import MacIDEACoreContracts
import MacIDEAModuleAPI

private final class PluginPackageURLStore: @unchecked Sendable {
    private let lock = NSLock()
    private var packageURLsByID: [PluginID: URL] = [:]

    func set(_ url: URL, for pluginID: PluginID) {
        lock.withLock {
            packageURLsByID[pluginID] = url.resolvingSymlinksInPath().standardizedFileURL
        }
    }

    func url(for pluginID: PluginID) -> URL? {
        lock.withLock { packageURLsByID[pluginID] }
    }
}

/// Tracks installed plugin package roots and resolves resources/sidecar binaries
/// strictly inside each package (plus DEBUG-only development fallbacks).
@MainActor
final class MacPluginPackageResourceService: PluginPackageResourceProviding {
    private let fileStorage: any FileStorage
    private let packageURLStore = PluginPackageURLStore()

    init(fileStorage: any FileStorage) {
        self.fileStorage = fileStorage
    }

    func register(packageURL: URL, for pluginID: PluginID) {
        packageURLStore.set(packageURL, for: pluginID)
    }

    func packageURL(for pluginID: PluginID) -> URL? {
        packageURLStore.url(for: pluginID)
    }

    func resourceURL(relativePath: String, for pluginID: PluginID) -> URL? {
        guard Self.isSafeRelativePath(relativePath),
              let root = packageURL(for: pluginID) else { return nil }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let candidate = canonicalRoot
            .appendingPathComponent(relativePath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard candidate.path.hasPrefix(canonicalRoot.path + "/") else { return nil }
        return fileStorage.fileExists(at: candidate) ? candidate : nil
    }

    func sidecarExecutableURL(named executableName: String, for pluginID: PluginID) -> URL? {
        resolveSidecarURL(named: executableName, for: pluginID)?.url
    }

    struct ResolvedSidecar: Sendable {
        let url: URL
        let isDevelopmentFallback: Bool
    }

    nonisolated func resolveSidecarURL(named executableName: String, for pluginID: PluginID) -> ResolvedSidecar? {
        guard Self.isSafeExecutableName(executableName) else { return nil }
        let fm = FileManager.default

        // 1. Installed package-owned bin/ or Resources/bin/ (strictly symlink-contained inside package root).
        if let packageRoot = packageURLStore.url(for: pluginID) {
            let canonicalRoot = packageRoot.resolvingSymlinksInPath().standardizedFileURL
            for relative in ["bin/\(executableName)", "Resources/bin/\(executableName)"] {
                let candidate = canonicalRoot
                    .appendingPathComponent(relative)
                    .resolvingSymlinksInPath()
                    .standardizedFileURL
                if candidate.path.hasPrefix(canonicalRoot.path + "/"),
                   fm.isExecutableFile(atPath: candidate.path) {
                    return ResolvedSidecar(url: candidate, isDevelopmentFallback: false)
                }
            }
        }

        // 2. Host app bundle's signed OfficialPlugins / Helpers / Sidecars locations.
        let hostBundleRoot = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        var hostCandidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            hostCandidates.append(resourceURL.appendingPathComponent("OfficialPlugins/\(pluginID.rawValue)/bin/\(executableName)"))
            hostCandidates.append(resourceURL.appendingPathComponent("Sidecars/\(executableName)"))
        }
        if let executableDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            hostCandidates.append(executableDir.appendingPathComponent(executableName))
        }
        for rawCandidate in hostCandidates {
            let candidate = rawCandidate.resolvingSymlinksInPath().standardizedFileURL
            if candidate.path.hasPrefix(hostBundleRoot.path + "/"),
               fm.isExecutableFile(atPath: candidate.path) {
                return ResolvedSidecar(url: candidate, isDevelopmentFallback: false)
            }
        }

        // 3. Development / test fallback strictly limited to DEBUG builds so Release
        // never resolves executables from an untrusted current working directory.
        #if DEBUG
        let repoRoot = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        #if arch(x86_64)
        let hostRustTarget = "x86_64-apple-darwin"
        #else
        let hostRustTarget = "aarch64-apple-darwin"
        #endif
        for subPath in [
            "rust/target/\(hostRustTarget)/release/\(executableName)",
            "rust/target/\(hostRustTarget)/debug/\(executableName)",
            "rust/target/macos/\(hostRustTarget)/release/\(executableName)",
            "rust/target/macos/\(hostRustTarget)/debug/\(executableName)",
            "rust/target/release/\(executableName)",
            "rust/target/debug/\(executableName)"
        ] {
            let candidate = repoRoot.appendingPathComponent(subPath).resolvingSymlinksInPath().standardizedFileURL
            if candidate.path.hasPrefix(repoRoot.path + "/"),
               fm.isExecutableFile(atPath: candidate.path) {
                return ResolvedSidecar(url: candidate, isDevelopmentFallback: true)
            }
        }
        #endif

        return nil
    }

    private nonisolated static func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty
            && !path.hasPrefix("/")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private nonisolated static func isSafeExecutableName(_ name: String) -> Bool {
        !name.isEmpty
            && !name.contains("/")
            && !name.contains("\\")
            && name != "."
            && name != ".."
    }
}

/// Runs signed plugin sidecars through `MacProcessRunner` (managed process group,
/// bounded timeout, bounded output cap, clean cancellation, and code-signature verification).
final class MacPluginSidecarService: PluginSidecarExecuting, @unchecked Sendable {
    private let processRunner: any ProcessRunner
    private let resources: MacPluginPackageResourceService

    init(
        processRunner: any ProcessRunner,
        resources: MacPluginPackageResourceService
    ) {
        self.processRunner = processRunner
        self.resources = resources
    }

    func execute(_ request: PluginSidecarRequest) async throws -> PluginSidecarResponse {
        guard !Task.isCancelled else { throw PluginSidecarError.cancelled }
        guard let resolved = resources.resolveSidecarURL(
            named: request.executableName,
            for: request.pluginID
        ) else {
            throw PluginSidecarError.executableNotFound(
                pluginID: request.pluginID,
                executableName: request.executableName
            )
        }
        if !resolved.isDevelopmentFallback {
            do {
                try MacOfficialPluginSignatureVerifier.verifySidecarExecutable(at: resolved.url)
            } catch {
                throw PluginSidecarError.invalidExecutablePath(
                    pluginID: request.pluginID,
                    executableName: request.executableName
                )
            }
        }
        let processRequest = ProcessRequest(
            operationID: request.operationID,
            executablePath: resolved.url.path,
            arguments: request.arguments,
            workingDirectory: request.workingDirectory?.standardizedFileURL.path,
            environment: request.environment,
            standardInput: request.standardInput,
            timeoutMilliseconds: Int(request.timeoutSeconds * 1000)
        )
        let runner = processRunner
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                let result = runner.run(processRequest)
                return PluginSidecarResponse(
                    exitCode: result.exitCode,
                    standardOutput: Data(result.output.utf8),
                    standardError: Data()
                )
            }.value
        } onCancel: {
            if let operationID = request.operationID {
                runner.cancel(operationID: operationID)
            }
        }
    }

    func cancel(operationID: String) {
        processRunner.cancel(operationID: operationID)
    }
}

/// Persists plugin data atomically inside scoped host directories with symlink containment.
final class MacPluginStorageService: PluginStorageProviding, @unchecked Sendable {
    private let fileStorage: any FileStorage

    init(fileStorage: any FileStorage) {
        self.fileStorage = fileStorage
    }

    func readData(pluginID: PluginID, key: String, scope: PluginStorageScope) throws -> Data? {
        let url = try storageURL(pluginID: pluginID, key: key, scope: scope)
        guard fileStorage.fileExists(at: url) else { return nil }
        return try fileStorage.readData(from: url, options: [])
    }

    func writeData(_ data: Data, pluginID: PluginID, key: String, scope: PluginStorageScope) throws {
        let url = try storageURL(pluginID: pluginID, key: key, scope: scope)
        try fileStorage.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try verifyCanonicalContainment(url: url, pluginID: pluginID, scope: scope)
        try fileStorage.writeData(data, to: url, options: .atomic)
    }

    func deleteData(pluginID: PluginID, key: String, scope: PluginStorageScope) throws {
        let url = try storageURL(pluginID: pluginID, key: key, scope: scope)
        guard fileStorage.fileExists(at: url) else { return }
        try fileStorage.removeItem(at: url)
    }

    private func baseDirectoryURL(pluginID: PluginID, scope: PluginStorageScope) -> URL {
        switch scope {
        case .global:
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            return appSupport
                .appendingPathComponent("MacIDEA/Plugins/State/\(pluginID.rawValue)", isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
        case .workspace(let workspaceURL):
            return workspaceURL
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .appendingPathComponent(".macidea/plugins/\(pluginID.rawValue)", isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
        }
    }

    private func storageURL(
        pluginID: PluginID,
        key: String,
        scope: PluginStorageScope
    ) throws -> URL {
        let safeKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeKey.isEmpty,
              !safeKey.hasPrefix("/"),
              !safeKey.contains(".."),
              !safeKey.contains("\\") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let baseDirectory = baseDirectoryURL(pluginID: pluginID, scope: scope)
        let resolved = baseDirectory
            .appendingPathComponent(safeKey)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard resolved.path.hasPrefix(baseDirectory.path + "/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return resolved
    }

    private func verifyCanonicalContainment(
        url: URL,
        pluginID: PluginID,
        scope: PluginStorageScope
    ) throws {
        let baseDirectory = baseDirectoryURL(pluginID: pluginID, scope: scope)
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        guard canonical.path.hasPrefix(baseDirectory.path + "/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
    }
}

/// Namespaced secret storage backed by MacIDEA's Keychain + atomic `0o600` local store.
final class MacPluginSecretsService: PluginSecretsProviding, @unchecked Sendable {
    private let secureStore: any SecureStore

    init(secureStore: any SecureStore) {
        self.secureStore = secureStore
    }

    func readSecret(pluginID: PluginID, key: String) throws -> String? {
        secureStore.read(key: scopedKey(pluginID: pluginID, key: key))
    }

    func writeSecret(_ value: String, pluginID: PluginID, key: String) throws {
        try secureStore.write(value, key: scopedKey(pluginID: pluginID, key: key))
    }

    func deleteSecret(pluginID: PluginID, key: String) throws {
        try secureStore.delete(key: scopedKey(pluginID: pluginID, key: key))
    }

    private func scopedKey(pluginID: PluginID, key: String) -> String {
        "plugin.\(pluginID.rawValue).\(key)"
    }
}

@MainActor
final class MacPluginUIFeedbackService: PluginUIFeedbackProviding {
    private let platformUI: any PlatformUI
    var onNotify: (@MainActor (String) -> Void)?

    init(platformUI: any PlatformUI) {
        self.platformUI = platformUI
    }

    func copyToClipboard(_ value: String) {
        platformUI.copyToClipboard(value)
    }

    func showNotification(_ message: String) {
        onNotify?(message)
    }
}

// MARK: - Per-Plugin Isolated Host Service Wrappers

/// Enforces strict per-plugin isolation: a loaded native bundle receives a
/// `PluginHostContext` whose `.packageResourcesV1`, `.sidecarV1`, `.storageV1`,
/// and `.secretsV1` services are pinned to its own verified `PluginID`.
@MainActor
final class ScopedPluginHostServiceResolver: PluginHostServiceResolving {
    private let boundPluginID: PluginID
    private let base: PluginHostContext
    private var scopedCache: [PluginHostServiceID: AnyObject] = [:]

    init(pluginID: PluginID, base: PluginHostContext) {
        self.boundPluginID = pluginID
        self.base = base
    }

    func service(_ id: PluginHostServiceID) -> AnyObject? {
        if let cached = scopedCache[id] { return cached }
        guard let raw = base.service(id) else { return nil }
        let wrapped: AnyObject
        switch id {
        case .packageResourcesV1:
            guard let target = raw as? any PluginPackageResourceProviding else { return raw }
            wrapped = ScopedPluginPackageResourceService(boundPluginID: boundPluginID, target: target)
        case .sidecarV1:
            guard let target = raw as? any PluginSidecarExecuting else { return raw }
            wrapped = ScopedPluginSidecarService(boundPluginID: boundPluginID, target: target)
        case .storageV1:
            guard let target = raw as? any PluginStorageProviding else { return raw }
            wrapped = ScopedPluginStorageService(boundPluginID: boundPluginID, target: target)
        case .secretsV1:
            guard let target = raw as? any PluginSecretsProviding else { return raw }
            wrapped = ScopedPluginSecretsService(boundPluginID: boundPluginID, target: target)
        default:
            return raw
        }
        scopedCache[id] = wrapped
        return wrapped
    }
}

@MainActor
private final class ScopedPluginPackageResourceService: PluginPackageResourceProviding {
    private let boundPluginID: PluginID
    private let target: any PluginPackageResourceProviding

    init(boundPluginID: PluginID, target: any PluginPackageResourceProviding) {
        self.boundPluginID = boundPluginID
        self.target = target
    }

    func packageURL(for pluginID: PluginID) -> URL? {
        guard pluginID == boundPluginID else { return nil }
        return target.packageURL(for: boundPluginID)
    }

    func resourceURL(relativePath: String, for pluginID: PluginID) -> URL? {
        guard pluginID == boundPluginID else { return nil }
        return target.resourceURL(relativePath: relativePath, for: boundPluginID)
    }

    func sidecarExecutableURL(named executableName: String, for pluginID: PluginID) -> URL? {
        guard pluginID == boundPluginID else { return nil }
        return target.sidecarExecutableURL(named: executableName, for: boundPluginID)
    }
}

private final class ScopedPluginSidecarService: PluginSidecarExecuting, @unchecked Sendable {
    private let boundPluginID: PluginID
    private let target: any PluginSidecarExecuting

    init(boundPluginID: PluginID, target: any PluginSidecarExecuting) {
        self.boundPluginID = boundPluginID
        self.target = target
    }

    func execute(_ request: PluginSidecarRequest) async throws -> PluginSidecarResponse {
        guard request.pluginID == boundPluginID else {
            throw PluginSidecarError.invalidExecutablePath(
                pluginID: request.pluginID,
                executableName: request.executableName
            )
        }
        let scopedRequest = PluginSidecarRequest(
            pluginID: boundPluginID,
            executableName: request.executableName,
            arguments: request.arguments,
            workingDirectory: request.workingDirectory,
            environment: request.environment,
            standardInput: request.standardInput,
            timeoutSeconds: request.timeoutSeconds,
            operationID: request.operationID.map { "\(boundPluginID.rawValue).\($0)" }
        )
        return try await target.execute(scopedRequest)
    }

    func cancel(operationID: String) {
        target.cancel(operationID: "\(boundPluginID.rawValue).\(operationID)")
    }
}

private final class ScopedPluginStorageService: PluginStorageProviding, @unchecked Sendable {
    private let boundPluginID: PluginID
    private let target: any PluginStorageProviding

    init(boundPluginID: PluginID, target: any PluginStorageProviding) {
        self.boundPluginID = boundPluginID
        self.target = target
    }

    func readData(pluginID: PluginID, key: String, scope: PluginStorageScope) throws -> Data? {
        guard pluginID == boundPluginID else { throw CocoaError(.fileReadNoPermission) }
        return try target.readData(pluginID: boundPluginID, key: key, scope: scope)
    }

    func writeData(_ data: Data, pluginID: PluginID, key: String, scope: PluginStorageScope) throws {
        guard pluginID == boundPluginID else { throw CocoaError(.fileWriteNoPermission) }
        try target.writeData(data, pluginID: boundPluginID, key: key, scope: scope)
    }

    func deleteData(pluginID: PluginID, key: String, scope: PluginStorageScope) throws {
        guard pluginID == boundPluginID else { throw CocoaError(.fileWriteNoPermission) }
        try target.deleteData(pluginID: boundPluginID, key: key, scope: scope)
    }
}

private final class ScopedPluginSecretsService: PluginSecretsProviding, @unchecked Sendable {
    private let boundPluginID: PluginID
    private let target: any PluginSecretsProviding

    init(boundPluginID: PluginID, target: any PluginSecretsProviding) {
        self.boundPluginID = boundPluginID
        self.target = target
    }

    func readSecret(pluginID: PluginID, key: String) throws -> String? {
        guard pluginID == boundPluginID else { throw CocoaError(.fileReadNoPermission) }
        return try target.readSecret(pluginID: boundPluginID, key: key)
    }

    func writeSecret(_ value: String, pluginID: PluginID, key: String) throws {
        guard pluginID == boundPluginID else { throw CocoaError(.fileWriteNoPermission) }
        try target.writeSecret(value, pluginID: boundPluginID, key: key)
    }

    func deleteSecret(pluginID: PluginID, key: String) throws {
        guard pluginID == boundPluginID else { throw CocoaError(.fileWriteNoPermission) }
        try target.deleteSecret(pluginID: boundPluginID, key: key)
    }
}
