import Foundation
import MacIDEAApplicationKernel
import MacIDEACoreContracts
import MacIDEAModuleAPI
import Security

protocol PluginPackageSignatureVerifying: Sendable {
    func verify(packageAt packageURL: URL, manifest: PluginManifest) throws
    /// Verifies a bundled official plugin during host startup. Defaults to full
    /// `verify(packageAt:manifest:)`; implementations may defer sidecar Mach-O
    /// signature checks until lazy sidecar spawn while still validating `sidecars.json`
    /// schema, path containment, and executable existence plus live bundle signatures.
    func verifyBundledStartup(packageAt packageURL: URL, manifest: PluginManifest) throws
}

extension PluginPackageSignatureVerifying {
    func verifyBundledStartup(packageAt packageURL: URL, manifest: PluginManifest) throws {
        try verify(packageAt: packageURL, manifest: manifest)
    }
}

enum PluginPackageStoreError: Error, Equatable, LocalizedError {
    case retiredPlugin(PluginID)
    case invalidPackageDirectory
    case unsafeIdentifier(String)
    case manifestDoesNotMatchInstallation
    case versionAlreadyInstalled(PluginVersion)
    case missingInstallation(PluginID)
    case rollbackUnavailable(PluginID)
    case requiredPluginCannotBeUninstalled(PluginID)
    case unsupportedEntrypoint(PluginID)
    case invalidBundlePath(PluginID)
    case invalidSyntaxProfile(PluginID, String)
    case unsignedCode(URL)
    case invalidCodeSignature(URL)
    case signingTeamMismatch
    case invalidInstalledPlugin(PluginID?, String)

    var errorDescription: String? {
        switch self {
        case .retiredPlugin(let id): "Plugin \(id) is no longer supported by this product."
        case .invalidPackageDirectory: "The plugin package directory is invalid."
        case .unsafeIdentifier(let value): "Plugin package identifier is unsafe: \(value)."
        case .manifestDoesNotMatchInstallation: "Plugin manifest does not match its installation record."
        case .versionAlreadyInstalled(let version): "Plugin version \(version) is already installed."
        case .missingInstallation(let id): "Plugin \(id) is not installed."
        case .rollbackUnavailable(let id): "Plugin \(id) has no previous version to restore."
        case .requiredPluginCannotBeUninstalled(let id): "Required plugin \(id) cannot be uninstalled."
        case .unsupportedEntrypoint(let id): "Plugin \(id) is not an installable native bundle or declarative package."
        case .invalidBundlePath(let id): "Plugin \(id) has an invalid bundle path."
        case .invalidSyntaxProfile(let id, let detail): "Plugin \(id) has an invalid syntax profile: \(detail)"
        case .unsignedCode(let url): "Plugin code is not signed: \(url.lastPathComponent)."
        case .invalidCodeSignature(let url): "Plugin signature is invalid: \(url.lastPathComponent)."
        case .signingTeamMismatch: "Plugin and host application signing teams do not match."
        case .invalidInstalledPlugin(let id, let message):
            if let id {
                "Installed plugin \(id) is invalid: \(message)"
            } else {
                "An installed plugin is invalid: \(message)"
            }
        }
    }
}

struct InstalledPluginPackage: Equatable {
    let manifest: PluginManifest
    let installation: PluginInstallationRecord
    let packageURL: URL
}

struct PluginPackageScanIssue: Equatable {
    let pluginID: PluginID?
    let message: String
}

struct PluginPackageScanResult: Equatable {
    let packages: [InstalledPluginPackage]
    let issues: [PluginPackageScanIssue]
}

/// Cache only the pure decode step, keyed by the exact bytes read this time.
/// Path checks, live signature validation and per-window factories stay outside.
final class PluginJSONCache<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Data: Value] = [:]
    private var byteCount = 0
    private let limit = 2 * 1024 * 1024

    func value(for data: Data, decode: () throws -> Value) rethrows -> Value {
        guard data.count <= limit else { return try decode() }
        return try lock.withLock {
            if let value = values[data] { return value }
            let value = try decode()
            if byteCount + data.count > limit || values.count >= 64 {
                values.removeAll()
                byteCount = 0
            }
            values[data] = value
            byteCount += data.count
            return value
        }
    }
}

final class MacPluginPackageStore {
    private static let syntaxCache = PluginJSONCache<LoadedSyntaxDefinition>()
    private static let messagesCache = PluginJSONCache<[String: String]>()
    // Keep old installations on disk, but never register or load retired code.
    static let retiredPluginIDs: Set<PluginID> = [PluginID("dev.macidea.plugin.linux-do-support")]

    private let rootURL: URL
    private let bundledRootURL: URL?
    private let hostVersion: PluginVersion
    private let verifier: any PluginPackageSignatureVerifying
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    init(
        rootURL: URL,
        bundledRootURL: URL? = nil,
        hostVersion: PluginVersion = BuiltInPluginCatalog.hostVersion,
        verifier: any PluginPackageSignatureVerifying = MacOfficialPluginSignatureVerifier(),
        fileManager: FileManager = .default
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.bundledRootURL = bundledRootURL?.standardizedFileURL
        self.hostVersion = hostVersion
        self.verifier = verifier
        self.fileManager = fileManager
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    }

    convenience init(fileStorage: any FileStorage) {
        self.init(
            rootURL: fileStorage.applicationSupportDirectory()
                .appendingPathComponent("MacIDEA/Plugins", isDirectory: true),
            bundledRootURL: Bundle.main.resourceURL?
                .appendingPathComponent("OfficialPlugins", isDirectory: true)
        )
    }

    /// Completes operations that were deferred because the previous process
    /// could still have the plugin bundle mapped in memory.
    func prepareForLaunch() throws {
        guard fileManager.fileExists(atPath: rootURL.path) else { return }
        let pluginDirectories = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }

        for pluginDirectory in pluginDirectories.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let record = try? installationRecord(at: pluginDirectory) else { continue }
            switch record.status {
            case .installed:
                continue
            case .updateStaged:
                try write(PluginInstallationRecord(
                    pluginID: record.pluginID,
                    activeVersion: record.activeVersion,
                    previousVersion: record.previousVersion,
                    origin: record.origin,
                    status: .installed
                ), to: pluginDirectory.appendingPathComponent("installation.json"))
            case .uninstallPending:
                try fileManager.removeItem(at: pluginDirectory)
            }
        }
    }

    func installedPlugins() throws -> [InstalledPluginPackage] {
        let result = try scanInstalledPlugins()
        if let issue = result.issues.first {
            throw PluginPackageStoreError.invalidInstalledPlugin(issue.pluginID, issue.message)
        }
        return result.packages
    }

    /// Reads and verifies every package independently so one damaged optional
    /// plugin cannot prevent the host from starting or managing the others.
    func scanInstalledPlugins() throws -> PluginPackageScanResult {
        var installed: [InstalledPluginPackage] = []
        var issues: [PluginPackageScanIssue] = []
        if let bundledRootURL, fileManager.fileExists(atPath: bundledRootURL.path) {
            let bundled = scanBundledPlugins(at: bundledRootURL)
            installed = bundled.packages
            issues = bundled.issues
        }
        guard fileManager.fileExists(atPath: rootURL.path) else {
            return PluginPackageScanResult(packages: installed, issues: issues)
        }
        let pluginDirectories = try pluginDirectories(at: rootURL)

        for pluginDirectory in pluginDirectories.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var issuePluginID: PluginID?
            do {
                let record = try decode(
                    PluginInstallationRecord.self,
                    at: pluginDirectory.appendingPathComponent("installation.json")
                )
                guard !Self.retiredPluginIDs.contains(record.pluginID) else { continue }
                issuePluginID = record.pluginID
                try validatePathComponent(record.pluginID.rawValue)
                guard pluginDirectory.lastPathComponent == record.pluginID.rawValue else {
                    throw PluginPackageStoreError.manifestDoesNotMatchInstallation
                }
                let packageURL = versionDirectory(
                    pluginDirectory: pluginDirectory,
                    version: record.activeVersion
                )
                let manifest = try loadManifest(at: packageURL)
                guard manifest.id == record.pluginID,
                      manifest.version == record.activeVersion else {
                    throw PluginPackageStoreError.manifestDoesNotMatchInstallation
                }
                _ = try ValidatedPluginCatalog(manifests: [manifest], hostVersion: hostVersion)
                try verifier.verify(packageAt: packageURL, manifest: manifest)
                let candidate = InstalledPluginPackage(
                    manifest: manifest,
                    installation: record,
                    packageURL: packageURL
                )
                let packagesWithoutBundledVersion = installed.filter {
                    $0.manifest.id != candidate.manifest.id
                }
                _ = try ValidatedPluginCatalog(
                    manifests: packagesWithoutBundledVersion.map(\.manifest) + [manifest],
                    hostVersion: hostVersion
                )
                installed = packagesWithoutBundledVersion + [candidate]
            } catch {
                issues.append(PluginPackageScanIssue(
                    pluginID: issuePluginID,
                    message: error.localizedDescription
                ))
            }
        }
        return PluginPackageScanResult(
            packages: installed.sorted { $0.manifest.id < $1.manifest.id },
            issues: issues
        )
    }

    private func scanBundledPlugins(at bundledRootURL: URL) -> PluginPackageScanResult {
        var issues: [PluginPackageScanIssue] = []
        let directories: [URL]
        do {
            directories = try pluginDirectories(at: bundledRootURL)
        } catch {
            return PluginPackageScanResult(
                packages: [],
                issues: [PluginPackageScanIssue(pluginID: nil, message: error.localizedDescription)]
            )
        }

        // Phase 1 (sequential, deterministic): parse manifests and check per-package schema/version
        // in sorted order before dispatching live signature checks across cores.
        var candidates: [(packageURL: URL, manifest: PluginManifest)] = []
        for packageURL in directories.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var issuePluginID: PluginID?
            do {
                let manifest = try loadManifest(at: packageURL)
                guard !Self.retiredPluginIDs.contains(manifest.id) else { continue }
                issuePluginID = manifest.id
                try validatePathComponent(manifest.id.rawValue)
                guard packageURL.lastPathComponent == manifest.id.rawValue else {
                    throw PluginPackageStoreError.manifestDoesNotMatchInstallation
                }
                _ = try ValidatedPluginCatalog(manifests: [manifest], hostVersion: hostVersion)
                candidates.append((packageURL, manifest))
            } catch {
                issues.append(PluginPackageScanIssue(
                    pluginID: issuePluginID,
                    message: error.localizedDescription
                ))
            }
        }

        guard !candidates.isEmpty else {
            return PluginPackageScanResult(packages: [], issues: issues)
        }

        // Phase 2 (parallel, zero signature cache / zero TOCTOU): run live SecStaticCodeCheckValidity
        // across all bundled plugin packages concurrently while preserving deterministic output order.
        let verifier = self.verifier
        let lock = NSLock()
        var verifiedPackages = [InstalledPluginPackage?](repeating: nil, count: candidates.count)
        var verifiedIssues = [PluginPackageScanIssue?](repeating: nil, count: candidates.count)

        if candidates.count == 1 {
            let candidate = candidates[0]
            do {
                try verifier.verifyBundledStartup(packageAt: candidate.packageURL, manifest: candidate.manifest)
                verifiedPackages[0] = InstalledPluginPackage(
                    manifest: candidate.manifest,
                    installation: PluginInstallationRecord(
                        pluginID: candidate.manifest.id,
                        activeVersion: candidate.manifest.version,
                        origin: .bundled
                    ),
                    packageURL: candidate.packageURL
                )
            } catch {
                verifiedIssues[0] = PluginPackageScanIssue(
                    pluginID: candidate.manifest.id,
                    message: error.localizedDescription
                )
            }
        } else {
            DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
                let candidate = candidates[index]
                do {
                    try verifier.verifyBundledStartup(packageAt: candidate.packageURL, manifest: candidate.manifest)
                    let package = InstalledPluginPackage(
                        manifest: candidate.manifest,
                        installation: PluginInstallationRecord(
                            pluginID: candidate.manifest.id,
                            activeVersion: candidate.manifest.version,
                            origin: .bundled
                        ),
                        packageURL: candidate.packageURL
                    )
                    lock.withLock { verifiedPackages[index] = package }
                } catch {
                    let issue = PluginPackageScanIssue(
                        pluginID: candidate.manifest.id,
                        message: error.localizedDescription
                    )
                    lock.withLock { verifiedIssues[index] = issue }
                }
            }
        }

        // Phase 3 (sequential, deterministic): enforce cumulative catalog collision rules only
        // against packages that passed verification, matching sequential scan semantics exactly.
        var installed: [InstalledPluginPackage] = []
        for index in 0..<candidates.count {
            if let issue = verifiedIssues[index] {
                issues.append(issue)
                continue
            }
            guard let candidate = verifiedPackages[index] else { continue }
            do {
                _ = try ValidatedPluginCatalog(
                    manifests: installed.map(\.manifest) + [candidate.manifest],
                    hostVersion: hostVersion
                )
                installed.append(candidate)
            } catch {
                issues.append(PluginPackageScanIssue(
                    pluginID: candidate.manifest.id,
                    message: error.localizedDescription
                ))
            }
        }
        return PluginPackageScanResult(packages: installed, issues: issues)
    }

    private func pluginDirectories(at directory: URL) throws -> [URL] {
        try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    @discardableResult
    func installPackage(
        from sourceURL: URL,
        deferActivationUntilRestart: Bool = false
    ) throws -> InstalledPluginPackage {
        let sourceManifest = try loadManifest(at: sourceURL)
        guard !Self.retiredPluginIDs.contains(sourceManifest.id) else {
            throw PluginPackageStoreError.retiredPlugin(sourceManifest.id)
        }
        _ = try ValidatedPluginCatalog(manifests: [sourceManifest], hostVersion: hostVersion)
        try validatePathComponent(sourceManifest.id.rawValue)

        let stagingRoot = rootURL.appendingPathComponent(".staging", isDirectory: true)
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stagedURL = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.copyItem(at: sourceURL, to: stagedURL)
        var shouldRemoveStaging = true
        defer { if shouldRemoveStaging { try? fileManager.removeItem(at: stagedURL) } }

        let manifest = try loadManifest(at: stagedURL)
        guard manifest == sourceManifest else {
            throw PluginPackageStoreError.manifestDoesNotMatchInstallation
        }
        try verifier.verify(packageAt: stagedURL, manifest: manifest)

        let pluginDirectory = rootURL.appendingPathComponent(manifest.id.rawValue, isDirectory: true)
        let versionsDirectory = pluginDirectory.appendingPathComponent("versions", isDirectory: true)
        try fileManager.createDirectory(at: versionsDirectory, withIntermediateDirectories: true)
        let destination = versionDirectory(
            pluginDirectory: pluginDirectory,
            version: manifest.version
        )
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw PluginPackageStoreError.versionAlreadyInstalled(manifest.version)
        }

        let existingRecord = try? installationRecord(at: pluginDirectory)
        try fileManager.moveItem(at: stagedURL, to: destination)
        shouldRemoveStaging = false
        do {
            let record = PluginInstallationRecord(
                pluginID: manifest.id,
                activeVersion: manifest.version,
                previousVersion: existingRecord?.activeVersion,
                origin: .marketplace,
                status: deferActivationUntilRestart ? .updateStaged : .installed
            )
            try write(record, to: pluginDirectory.appendingPathComponent("installation.json"))
            return InstalledPluginPackage(
                manifest: manifest,
                installation: record,
                packageURL: destination
            )
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    @discardableResult
    func rollback(
        _ pluginID: PluginID,
        deferActivationUntilRestart: Bool = false
    ) throws -> InstalledPluginPackage {
        try validatePathComponent(pluginID.rawValue)
        let pluginDirectory = rootURL.appendingPathComponent(pluginID.rawValue, isDirectory: true)
        let record = try installationRecord(at: pluginDirectory)
        guard let previousVersion = record.previousVersion else {
            throw PluginPackageStoreError.rollbackUnavailable(pluginID)
        }
        let previousPackageURL = versionDirectory(
            pluginDirectory: pluginDirectory,
            version: previousVersion
        )
        let manifest = try loadManifest(at: previousPackageURL)
        guard manifest.id == pluginID, manifest.version == previousVersion else {
            throw PluginPackageStoreError.manifestDoesNotMatchInstallation
        }
        let restored = PluginInstallationRecord(
            pluginID: pluginID,
            activeVersion: previousVersion,
            previousVersion: record.activeVersion,
            origin: record.origin,
            status: deferActivationUntilRestart ? .updateStaged : .installed
        )
        try write(restored, to: pluginDirectory.appendingPathComponent("installation.json"))
        return InstalledPluginPackage(
            manifest: manifest,
            installation: restored,
            packageURL: previousPackageURL
        )
    }

    func uninstall(_ pluginID: PluginID) throws {
        try validatePathComponent(pluginID.rawValue)
        let pluginDirectory = rootURL.appendingPathComponent(pluginID.rawValue, isDirectory: true)
        guard fileManager.fileExists(atPath: pluginDirectory.path) else {
            throw PluginPackageStoreError.missingInstallation(pluginID)
        }
        let record = try installationRecord(at: pluginDirectory)
        let manifest = try loadManifest(at: versionDirectory(
            pluginDirectory: pluginDirectory,
            version: record.activeVersion
        ))
        guard !manifest.modules.contains(where: { $0.manifest.isRequired }) else {
            throw PluginPackageStoreError.requiredPluginCannotBeUninstalled(pluginID)
        }
        try fileManager.removeItem(at: pluginDirectory)
    }

    func stageUninstall(_ pluginID: PluginID) throws {
        try validatePathComponent(pluginID.rawValue)
        let pluginDirectory = rootURL.appendingPathComponent(pluginID.rawValue, isDirectory: true)
        let record = try installationRecord(at: pluginDirectory)
        let manifest = try loadManifest(at: versionDirectory(
            pluginDirectory: pluginDirectory,
            version: record.activeVersion
        ))
        guard !manifest.modules.contains(where: { $0.manifest.isRequired }) else {
            throw PluginPackageStoreError.requiredPluginCannotBeUninstalled(pluginID)
        }
        try write(PluginInstallationRecord(
            pluginID: record.pluginID,
            activeVersion: record.activeVersion,
            previousVersion: record.previousVersion,
            origin: record.origin,
            status: .uninstallPending
        ), to: pluginDirectory.appendingPathComponent("installation.json"))
    }

    /// Recovery path for an unreadable active package. The installation
    /// record is deliberately sufficient to schedule removal without opening
    /// the plugin manifest or loading any plugin code.
    func stageInvalidPackageUninstall(_ pluginID: PluginID) throws {
        try validatePathComponent(pluginID.rawValue)
        let pluginDirectory = rootURL.appendingPathComponent(pluginID.rawValue, isDirectory: true)
        let record = try installationRecord(at: pluginDirectory)
        try write(PluginInstallationRecord(
            pluginID: record.pluginID,
            activeVersion: record.activeVersion,
            previousVersion: record.previousVersion,
            origin: record.origin,
            status: .uninstallPending
        ), to: pluginDirectory.appendingPathComponent("installation.json"))
    }

    func loadManifest(at packageURL: URL) throws -> PluginManifest {
        let values = try packageURL.resourceValues(forKeys: [.isDirectoryKey])
        guard values.isDirectory == true else {
            throw PluginPackageStoreError.invalidPackageDirectory
        }
        return try decode(
            PluginManifest.self,
            at: packageURL.appendingPathComponent("plugin.json")
        )
    }

    func rollbackTargetManifest(for pluginID: PluginID) throws -> PluginManifest {
        try validatePathComponent(pluginID.rawValue)
        let pluginDirectory = rootURL.appendingPathComponent(pluginID.rawValue, isDirectory: true)
        let record = try installationRecord(at: pluginDirectory)
        guard let previousVersion = record.previousVersion else {
            throw PluginPackageStoreError.rollbackUnavailable(pluginID)
        }
        return try loadManifest(at: versionDirectory(
            pluginDirectory: pluginDirectory,
            version: previousVersion
        ))
    }

    private func installationRecord(at pluginDirectory: URL) throws -> PluginInstallationRecord {
        let url = pluginDirectory.appendingPathComponent("installation.json")
        guard fileManager.fileExists(atPath: url.path) else {
            throw PluginPackageStoreError.missingInstallation(
                PluginID(pluginDirectory.lastPathComponent)
            )
        }
        return try decode(PluginInstallationRecord.self, at: url)
    }

    private func versionDirectory(pluginDirectory: URL, version: PluginVersion) -> URL {
        pluginDirectory
            .appendingPathComponent("versions", isDirectory: true)
            .appendingPathComponent(version.description, isDirectory: true)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, at url: URL) throws -> Value {
        try decoder.decode(type, from: Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }

    private func validatePathComponent(_ value: String) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard !value.isEmpty,
              value != ".",
              value != "..",
              value.unicodeScalars.allSatisfy(allowed.contains) else {
            throw PluginPackageStoreError.unsafeIdentifier(value)
        }
    }
    struct LoadedSyntaxDefinition: Equatable, Sendable {
        let profile: LanguageSyntaxProfile
        let enrichment: LanguageSyntaxEnrichment
    }

    static func loadSyntaxDefinitions(
        at packageURL: URL,
        manifest: PluginManifest
    ) throws -> [LoadedSyntaxDefinition] {
        let canonicalPackageRoot = packageURL.resolvingSymlinksInPath().standardizedFileURL
        let packageRoot = canonicalPackageRoot.path + "/"
        let decoder = JSONDecoder()
        var definitions: [LoadedSyntaxDefinition] = []
        for support in manifest.languageSupports ?? [] {
            guard let relativePath = support.syntaxProfilePath else { continue }
            guard !relativePath.isEmpty,
                  !relativePath.hasPrefix("/"),
                  !relativePath.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
                throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, relativePath)
            }
            let fileURL = canonicalPackageRoot
                .appendingPathComponent(relativePath)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            guard fileURL.path.hasPrefix(packageRoot) else {
                throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, relativePath)
            }
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch {
                throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, error.localizedDescription)
            }
            let definition: LoadedSyntaxDefinition
            do {
                definition = try syntaxCache.value(for: data) {
                    LoadedSyntaxDefinition(
                        profile: try decoder.decode(LanguageSyntaxProfile.self, from: data),
                        enrichment: try decoder.decode(LanguageSyntaxEnrichment.self, from: data)
                    )
                }
            } catch {
                throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, error.localizedDescription)
            }
            let profile = definition.profile
            guard profile.languageID == support.id else {
                throw PluginPackageStoreError.invalidSyntaxProfile(
                    manifest.id,
                    "syntax profile languageID '\(profile.languageID)' does not match '\(support.id)'"
                )
            }
            definitions.append(definition)
        }
        return definitions
    }

    static func loadSyntaxProfiles(
        at packageURL: URL,
        manifest: PluginManifest
    ) throws -> [LanguageSyntaxProfile] {
        try loadSyntaxDefinitions(at: packageURL, manifest: manifest).map(\.profile)
    }

    struct LoadedLocalizationPack: Sendable {
        let declaration: LocalizationPackDeclaration
        let messages: [String: String]
    }

    static func loadLocalizationPack(
        at packageURL: URL,
        manifest: PluginManifest
    ) throws -> LoadedLocalizationPack? {
        guard manifest.isLanguagePackPlugin else { return nil }
        let manifestURL = packageURL.appendingPathComponent("plugin.json")
        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, error.localizedDescription)
        }
        let envelope = try JSONDecoder().decode(PluginLanguagePackEnvelope.self, from: manifestData)
        guard let pack = envelope.languagePack,
              !pack.locale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pack.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pack.nativeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, "Missing or invalid languagePack metadata")
        }
        let relativePath = pack.messagesPath
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, relativePath)
        }
        let canonicalPackageRoot = packageURL.resolvingSymlinksInPath().standardizedFileURL
        let packageRoot = canonicalPackageRoot.path + "/"
        let fileURL = canonicalPackageRoot
            .appendingPathComponent(relativePath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard fileURL.path.hasPrefix(packageRoot) else {
            throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, relativePath)
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, error.localizedDescription)
        }
        let messages: [String: String]
        do {
            messages = try messagesCache.value(for: data) {
                try JSONDecoder().decode([String: String].self, from: data)
            }
        } catch {
            throw PluginPackageStoreError.invalidSyntaxProfile(manifest.id, error.localizedDescription)
        }
        return LoadedLocalizationPack(declaration: pack, messages: messages)
    }
}

struct MacOfficialPluginSignatureVerifier: PluginPackageSignatureVerifying {
    private struct HostSigningIdentity: Sendable {
        let teamID: String?
        let bundlePathPrefix: String
    }

    /// Reads the host app's immutable signing Team ID and canonical bundle path once per process.
    /// Plugin bundles and sidecar executables are ALWAYS verified live via `SecStaticCodeCheckValidity`
    /// (zero disk signature caching, zero TOCTOU bypass).
    private static let cachedHostSigningIdentity: Result<HostSigningIdentity, Error> = {
        do {
            let hostCode = try staticCode(at: Bundle.main.bundleURL)
            let hostTeam = try teamIdentifier(for: hostCode)
            let hostBundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            return .success(HostSigningIdentity(teamID: hostTeam, bundlePathPrefix: hostBundlePath))
        } catch {
            return .failure(error)
        }
    }()

    func verify(packageAt packageURL: URL, manifest: PluginManifest) throws {
        try verify(packageAt: packageURL, manifest: manifest, verifySidecarSignatures: true)
    }

    func verifyBundledStartup(packageAt packageURL: URL, manifest: PluginManifest) throws {
        // Bundled official sidecars (e.g. `macidea-http-sidecar`) are always verified live
        // in `MacPluginSidecarService.execute` prior to spawning, so startup validates the
        // manifest schema, path containment, and executable existence without blocking
        // cold startup on an unused 5+ MiB sidecar binary.
        try verify(packageAt: packageURL, manifest: manifest, verifySidecarSignatures: false)
    }

    private func verify(
        packageAt packageURL: URL,
        manifest: PluginManifest,
        verifySidecarSignatures: Bool
    ) throws {
        _ = try MacPluginPackageStore.loadSyntaxProfiles(at: packageURL, manifest: manifest)
        if manifest.entrypoint.kind == .declarative {
            let loadedPack = try MacPluginPackageStore.loadLocalizationPack(at: packageURL, manifest: manifest)
            guard manifest.modules.isEmpty,
                  manifest.languageSupports?.isEmpty == false || loadedPack != nil else {
                throw PluginPackageStoreError.unsupportedEntrypoint(manifest.id)
            }
            return
        }
        guard manifest.entrypoint.kind == .nativeBundle else {
            throw PluginPackageStoreError.unsupportedEntrypoint(manifest.id)
        }
        guard let relativePath = manifest.entrypoint.bundlePath,
              !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            throw PluginPackageStoreError.invalidBundlePath(manifest.id)
        }
        let canonicalPackageRoot = packageURL.resolvingSymlinksInPath().standardizedFileURL
        let pluginBundleURL = canonicalPackageRoot
            .appendingPathComponent(relativePath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard pluginBundleURL.path.hasPrefix(canonicalPackageRoot.path + "/") else {
            throw PluginPackageStoreError.invalidBundlePath(manifest.id)
        }
        try Self.verifyCodeObject(at: pluginBundleURL)
        try Self.verifyDeclaredSidecars(
            in: canonicalPackageRoot,
            manifest: manifest,
            verifySignatures: verifySidecarSignatures
        )
    }

    static func verifySidecarExecutable(at executableURL: URL) throws {
        try verifyCodeObject(at: executableURL.resolvingSymlinksInPath().standardizedFileURL)
    }

    /// Post-spawn zero-TOCTOU verification of a live sidecar child PID using
    /// `SecCodeCopyGuestWithAttributes(kSecGuestAttributePid)`. Verifies that the
    /// running kernel process's code signature, executable path, and Team ID match
    /// the host before any request or secret is written to its stdin.
    static func verifyLiveSidecarProcess(pid: pid_t, expectedExecutableURL: URL) throws {
        let canonicalExpected = expectedExecutableURL.resolvingSymlinksInPath().standardizedFileURL
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        var guestCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guestCode) == errSecSuccess,
              let guestCode else {
            throw PluginPackageStoreError.unsignedCode(canonicalExpected)
        }
        let dynamicFlags = SecCSFlags(rawValue: UInt32(kSecCSStrictValidate))
        guard SecCodeCheckValidity(guestCode, dynamicFlags, nil) == errSecSuccess else {
            throw PluginPackageStoreError.invalidCodeSignature(canonicalExpected)
        }
        var staticCodeObj: SecStaticCode?
        guard SecCodeCopyStaticCode(guestCode, [], &staticCodeObj) == errSecSuccess,
              let staticCodeObj else {
            throw PluginPackageStoreError.unsignedCode(canonicalExpected)
        }
        var cfPath: CFURL?
        guard SecCodeCopyPath(staticCodeObj, [], &cfPath) == errSecSuccess,
              let runningURL = cfPath as URL? else {
            throw PluginPackageStoreError.invalidCodeSignature(canonicalExpected)
        }
        let canonicalRunning = runningURL.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalRunning == canonicalExpected else {
            throw PluginPackageStoreError.invalidCodeSignature(canonicalExpected)
        }
        let hostIdentity = try cachedHostSigningIdentity.get()
        let guestTeam = try teamIdentifier(for: staticCodeObj)
        let hostTeam = hostIdentity.teamID
        if let guestTeam, let hostTeam {
            guard guestTeam == hostTeam else {
                throw PluginPackageStoreError.signingTeamMismatch
            }
            return
        }
        guard guestTeam == nil,
              hostTeam == nil,
              canonicalRunning.path.hasPrefix(hostIdentity.bundlePathPrefix) else {
            throw PluginPackageStoreError.signingTeamMismatch
        }
    }

    static func verifyDeclaredSidecars(
        in canonicalPackageRoot: URL,
        manifest: PluginManifest,
        verifySignatures: Bool
    ) throws {
        let sidecarsManifestURL = canonicalPackageRoot
            .appendingPathComponent("sidecars.json")
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard FileManager.default.fileExists(atPath: sidecarsManifestURL.path) else { return }
        guard sidecarsManifestURL.path.hasPrefix(canonicalPackageRoot.path + "/") else {
            throw PluginPackageStoreError.invalidBundlePath(manifest.id)
        }
        struct SidecarList: Decodable {
            struct Entry: Decodable { let executable: String }
            let sidecars: [Entry]
        }
        let data = try Data(contentsOf: sidecarsManifestURL)
        let decoded = try JSONDecoder().decode(SidecarList.self, from: data)
        for entry in decoded.sidecars {
            let name = entry.executable
            guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), name != ".", name != ".." else {
                throw PluginPackageStoreError.invalidBundlePath(manifest.id)
            }
            let executableURL = canonicalPackageRoot
                .appendingPathComponent("bin/\(name)")
                .resolvingSymlinksInPath()
                .standardizedFileURL
            guard executableURL.path.hasPrefix(canonicalPackageRoot.path + "/bin/"),
                  FileManager.default.isExecutableFile(atPath: executableURL.path) else {
                throw PluginPackageStoreError.invalidBundlePath(manifest.id)
            }
            if verifySignatures {
                try Self.verifyCodeObject(at: executableURL)
            }
        }
    }

    private static func verifyCodeObject(at targetURL: URL) throws {
        let pluginCode = try staticCode(at: targetURL)
        let hostIdentity = try cachedHostSigningIdentity.get()
        let validationFlags = SecCSFlags(
            rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        )
        guard SecStaticCodeCheckValidity(pluginCode, validationFlags, nil) == errSecSuccess else {
            throw PluginPackageStoreError.invalidCodeSignature(targetURL)
        }
        let pluginTeam = try teamIdentifier(for: pluginCode)
        let hostTeam = hostIdentity.teamID
        if let pluginTeam, let hostTeam {
            guard pluginTeam == hostTeam else {
                throw PluginPackageStoreError.signingTeamMismatch
            }
            return
        }
        guard pluginTeam == nil,
              hostTeam == nil,
              targetURL.path.hasPrefix(hostIdentity.bundlePathPrefix) else {
            throw PluginPackageStoreError.signingTeamMismatch
        }
    }

    private static func staticCode(at url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code else {
            throw PluginPackageStoreError.unsignedCode(url)
        }
        return code
    }

    private static func teamIdentifier(for code: SecStaticCode) throws -> String? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &information) == errSecSuccess,
              let values = information as? [CFString: Any] else {
            throw PluginPackageStoreError.signingTeamMismatch
        }
        guard let teamID = values[kSecCodeInfoTeamIdentifier] as? String,
              !teamID.isEmpty else { return nil }
        return teamID
    }
}
