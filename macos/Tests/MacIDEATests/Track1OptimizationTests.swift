import Combine
import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI
import Testing
@testable import MacIDEA

@Suite("Track 1 safe measured optimizations")
struct Track1OptimizationTests {
    @Test
    func parallelBundledPluginScanPreservesDeterministicOrderAndIsolatesFailures() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-track1-plugins-\(UUID().uuidString)", isDirectory: true)
        let bundledRoot = tempRoot.appendingPathComponent("OfficialPlugins", isDirectory: true)
        let userRoot = tempRoot.appendingPathComponent("UserPlugins", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let ids = ["dev.macidea.plugin.alpha", "dev.macidea.plugin.beta", "dev.macidea.plugin.gamma"]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for id in ids {
            let pkgDir = bundledRoot.appendingPathComponent(id, isDirectory: true)
            let resDir = pkgDir.appendingPathComponent("Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resDir, withIntermediateDirectories: true)
            let shortName = String(id.split(separator: ".").last ?? "x")
            let profile = LanguageSyntaxProfile(
                languageID: "\(id).lang",
                displayName: id,
                fileExtensions: [shortName]
            )
            try encoder.encode(profile).write(
                to: resDir.appendingPathComponent("syntax.json"),
                options: .atomic
            )
            let manifest = PluginManifest(
                id: PluginID(id),
                displayName: id,
                version: PluginVersion(major: 1, minor: 0, patch: 0),
                hostCompatibility: PluginHostCompatibility(
                    minimum: PluginVersion(major: 0, minor: 1, patch: 0),
                    maximumExclusive: PluginVersion(major: 99, minor: 0, patch: 0)
                ),
                vendor: PluginVendor(
                    id: "dev.macidea",
                    displayName: "MacIDEA",
                    signatureRequirement: .sameTeamAsHost
                ),
                entrypoint: PluginEntrypoint(kind: .declarative),
                modules: [],
                languageSupports: [
                    LanguageSupportDeclaration(
                        id: "\(id).lang",
                        displayName: id,
                        fileExtensions: [shortName],
                        syntaxProfilePath: "Resources/syntax.json"
                    ),
                ]
            )
            try encoder.encode(manifest).write(
                to: pkgDir.appendingPathComponent("plugin.json"),
                options: .atomic
            )
        }

        final class CountingVerifier: PluginPackageSignatureVerifying, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var startupCalls: [PluginID] = []
            private(set) var fullCalls: [PluginID] = []

            func verify(packageAt packageURL: URL, manifest: PluginManifest) throws {
                lock.withLock { fullCalls.append(manifest.id) }
            }

            func verifyBundledStartup(packageAt packageURL: URL, manifest: PluginManifest) throws {
                lock.withLock { startupCalls.append(manifest.id) }
                if manifest.id.rawValue == "dev.macidea.plugin.beta" {
                    throw PluginPackageStoreError.invalidCodeSignature(packageURL)
                }
            }
        }

        let verifier = CountingVerifier()
        let store = MacPluginPackageStore(
            rootURL: userRoot,
            bundledRootURL: bundledRoot,
            verifier: verifier
        )
        let result = try store.scanInstalledPlugins()

        // Deterministic sorted order preserved; failing beta package isolated without dropping alpha/gamma.
        #expect(result.packages.map(\.manifest.id.rawValue) == [
            "dev.macidea.plugin.alpha",
            "dev.macidea.plugin.gamma",
        ])
        #expect(result.issues.count == 1)
        #expect(result.issues.first?.pluginID?.rawValue == "dev.macidea.plugin.beta")
        #expect(Set(verifier.startupCalls.map(\.rawValue)) == Set(ids))
        #expect(verifier.fullCalls.isEmpty)
    }

    @Test
    func bundledStartupSidecarValidationChecksSchemaContainmentAndExecutableBit() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-track1-sidecars-\(UUID().uuidString)", isDirectory: true)
        let pkgRoot = tempRoot.appendingPathComponent("pkg", isDirectory: true)
        let binDir = pkgRoot.appendingPathComponent("bin", isDirectory: true)
        let outsideFile = tempRoot.appendingPathComponent("outside-bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try "#!/bin/sh\nexit 0\n".write(to: outsideFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outsideFile.path)

        let manifest = PluginManifest(
            id: PluginID("dev.macidea.plugin.sidecar-test"),
            displayName: "Sidecar Test",
            version: PluginVersion(major: 1, minor: 0, patch: 0),
            hostCompatibility: PluginHostCompatibility(
                minimum: PluginVersion(major: 0, minor: 1, patch: 0),
                maximumExclusive: PluginVersion(major: 99, minor: 0, patch: 0)
            ),
            vendor: PluginVendor(
                id: "dev.macidea",
                displayName: "MacIDEA",
                signatureRequirement: .sameTeamAsHost
            ),
            entrypoint: PluginEntrypoint(kind: .declarative),
            modules: []
        )
        let canonicalRoot = pkgRoot.resolvingSymlinksInPath().standardizedFileURL

        // 1. Valid executable inside bin/ passes startup validation without touching SecStaticCode.
        let validBin = binDir.appendingPathComponent("helper")
        try "#!/bin/sh\nexit 0\n".write(to: validBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: validBin.path)
        try #"{"sidecars":[{"executable":"helper"}]}"#.write(
            to: pkgRoot.appendingPathComponent("sidecars.json"),
            atomically: true,
            encoding: .utf8
        )
        try MacOfficialPluginSignatureVerifier.verifyDeclaredSidecars(
            in: canonicalRoot,
            manifest: manifest,
            verifySignatures: false
        )

        // 2. Path traversal entry rejected.
        try #"{"sidecars":[{"executable":"../outside-bin"}]}"#.write(
            to: pkgRoot.appendingPathComponent("sidecars.json"),
            atomically: true,
            encoding: .utf8
        )
        #expect(throws: PluginPackageStoreError.self) {
            try MacOfficialPluginSignatureVerifier.verifyDeclaredSidecars(
                in: canonicalRoot,
                manifest: manifest,
                verifySignatures: false
            )
        }

        // 3. Symlink escaping bin/ rejected.
        let escapeLink = binDir.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideFile)
        try #"{"sidecars":[{"executable":"escape"}]}"#.write(
            to: pkgRoot.appendingPathComponent("sidecars.json"),
            atomically: true,
            encoding: .utf8
        )
        #expect(throws: PluginPackageStoreError.self) {
            try MacOfficialPluginSignatureVerifier.verifyDeclaredSidecars(
                in: canonicalRoot,
                manifest: manifest,
                verifySignatures: false
            )
        }

        // 4. Missing executable rejected.
        try #"{"sidecars":[{"executable":"missing-bin"}]}"#.write(
            to: pkgRoot.appendingPathComponent("sidecars.json"),
            atomically: true,
            encoding: .utf8
        )
        #expect(throws: PluginPackageStoreError.self) {
            try MacOfficialPluginSignatureVerifier.verifyDeclaredSidecars(
                in: canonicalRoot,
                manifest: manifest,
                verifySignatures: false
            )
        }
    }

    @Test
    @MainActor
    func codeVisionRefreshSkipsNonJavaFilesAndCancelsPreviousPendingTaskDeterministically() throws {
        let store = Track1TestKeyValueStore()
        let settings = AppSettings(store: store)
        let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
        let model = AppModel(settings: settings, services: services)

        let goDoc = EditorDocument(
            url: URL(fileURLWithPath: "/tmp/track1-main.go"),
            text: "package main\n",
            modificationDate: nil
        )
        model.scheduleCodeVisionRefreshIfNeeded(for: goDoc)
        #expect(model.codeVisionRefreshTasks.isEmpty)

        let javaDoc = EditorDocument(
            url: URL(fileURLWithPath: "/tmp/Track1Main.java"),
            text: "class Track1Main {}\n",
            modificationDate: nil
        )
        model.scheduleCodeVisionRefreshIfNeeded(for: javaDoc)
        let firstEntry = try #require(model.codeVisionRefreshTasks[javaDoc.id])
        #expect(!firstEntry.task.isCancelled)

        model.scheduleCodeVisionRefreshIfNeeded(for: javaDoc)
        let secondEntry = try #require(model.codeVisionRefreshTasks[javaDoc.id])
        #expect(firstEntry.task.isCancelled)
        #expect(firstEntry.id != secondEntry.id)
        #expect(!secondEntry.task.isCancelled)

        model.cancelCodeVisionRefresh(for: javaDoc.id)
        #expect(secondEntry.task.isCancelled)
        #expect(model.codeVisionRefreshTasks.isEmpty)
    }

    @Test
    @MainActor
    func coalescedRelayBatchesNestedSchedulesIntoSingleEmission() async {
        let store = Track1TestKeyValueStore()
        let settings = AppSettings(store: store)
        let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
        let model = AppModel(settings: settings, services: services)

        // Settle any asynchronous startup module/relay tasks before measuring our own coalesced batch.
        await services.moduleRuntime.shutdownAll()
        for _ in 0..<5 {
            await Task.yield()
        }

        var emissions = 0
        let firstEmissionGate = TestGate()
        let cancellable = model.objectWillChange.sink { _ in
            emissions += 1
            firstEmissionGate.open()
        }
        defer { cancellable.cancel() }

        let baselineEmissions = emissions
        model.withCoalescedObjectWillChangeRelay {
            for _ in 0..<10 {
                model.scheduleObjectWillChangeRelay()
            }
            #expect(emissions == baselineEmissions)
            #expect(model.hasPendingCoalescedRelay)
        }
        #expect(!model.hasPendingCoalescedRelay)

        #expect(await firstEmissionGate.waitUntilOpen(timeout: .seconds(2)))
        await Task.yield()
        #expect(emissions - baselineEmissions == 1)
    }
}

private final class Track1TestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]
    func object(forKey key: String) -> Any? { lock.withLock { storage[key] } }
    func string(forKey key: String) -> String? { object(forKey: key) as? String }
    func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    func set(_ value: Any?, forKey key: String) { lock.withLock { storage[key] = value } }
}
