import Foundation
import CryptoKit
import Combine
import Testing
@testable import MacIDEA

@Suite("macOS stable rollback")
struct StableRollbackTests {
    @Test
    func stableDistributionUsesPackagedPublisherForBothChannels() throws {
        for channel in ["stable", "preview"] {
            let distribution = try #require(StableRollbackDistribution(info: [
                "MacIDEAUpdateChannel": channel,
                "MacIDEAUpdateStableManifestURL": "https://example.invalid/fork/latest-macos.json",
                "MacIDEAUpdateStableReleaseURL": "https://example.invalid/fork/releases",
                "SUFeedURL": "https://another.invalid/overridden-feed.xml"
            ]))
            #expect(distribution.manifestURL.absoluteString == "https://example.invalid/fork/latest-macos.json")
            #expect(distribution.releaseURL.absoluteString == "https://example.invalid/fork/releases")
        }
    }

    @Test
    func stableDistributionRejectsMissingAndUnsafeEndpointsWithoutUpstreamFallback() {
        #expect(StableRollbackDistribution(info: [:]) == nil)
        for invalid in ["", "/relative.json", "http://example.invalid/manifest.json",
                        "https://user:password@example.invalid/manifest.json", "https://example.invalid/#fragment"] {
            for invalidKey in ["MacIDEAUpdateStableManifestURL", "MacIDEAUpdateStableReleaseURL"] {
                var info = ["MacIDEAUpdateStableManifestURL": "https://example.invalid/manifest.json",
                            "MacIDEAUpdateStableReleaseURL": "https://example.invalid/releases"]
                info[invalidKey] = invalid
                #expect(StableRollbackDistribution(info: info) == nil)
            }
        }
    }

    @Test @MainActor
    func preparationFailureReachesTheExportedApplicationLog() async throws {
        let fixture = try RollbackFixture()
        defer { fixture.remove() }
        let writer = MacApplicationLogWriter()
        try writer.redirect(to: fixture.root)
        let finished = TestGate()
        let rollback = MacStableRollback(diagnosticSink: { message in
            do { try writer.append(message) }
            catch { Issue.record("Could not append fixture diagnostic: \(error)") }
        }, loadPackage: { _, _ in
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result<StableRollbackPackage, Error> {
                        try StableRollbackPackage.run("/usr/bin/codesign", ["--verify", fixture.target.path])
                        throw StableRollbackFailure.invalidBundle
                    })
                }
            }
        })
        let observation = rollback.$state.sink { if case .failed = $0 { finished.open() } }
        defer { observation.cancel() }
        rollback.download(bundle: .main)
        #expect(await finished.waitUntilOpen())
        // This is the same applicationLogFileURL contract used by the export service.
        let provider = RollbackLogDirectory(defaultLogDirectory: fixture.root)
        let contents = try String(contentsOf: provider.applicationLogFileURL, encoding: .utf8)
        #expect(contents.contains("stage=codesign"))
        #expect(contents.contains("exit=1"))
        #expect(!contents.contains(fixture.root.path))
    }

    @Test @MainActor
    func cancelledExitKeepsPreparedPackageAndDoesNotLaunchHelper() async throws {
        let fixture = try RollbackFixture()
        defer { fixture.remove() }
        let package = StableRollbackPackage(root: fixture.stage, target: fixture.target, version: "0.2.0")
        let ready = TestGate()
        let rollback = MacStableRollback(loadPackage: { _, preparing in
            await preparing()
            return package
        })
        let observation = rollback.$state.sink { state in
            if case .ready = state { ready.open() }
        }
        defer { observation.cancel() }
        var requests = 0
        rollback.requestTermination = { requests += 1 }
        rollback.download(bundle: .main)
        #expect(await ready.waitUntilOpen())
        rollback.install()
        #expect(rollback.state == .requestingTermination)
        rollback.terminationCancelled()
        #expect(rollback.state == .ready("0.2.0"))
        rollback.install()
        rollback.terminationCancelled()
        #expect(requests == 2)
        #expect(!FileManager.default.fileExists(atPath: fixture.stage.appendingPathComponent("replace.sh").path))
        let cleanup = TestGate()
        let cleanupObservation = rollback.$state.sink { if $0 == .idle { cleanup.open() } }
        defer { cleanupObservation.cancel() }
        rollback.cancel()
        #expect(await cleanup.waitUntilOpen())
        #expect(!FileManager.default.fileExists(atPath: fixture.stage.path))
    }

    @Test @MainActor
    func cancelledDownloadDiscardsLatePreparedPackage() async throws {
        let fixture = try RollbackFixture()
        defer { fixture.remove() }
        let started = TestGate()
        let release = TestGate()
        let finished = TestGate()
        let package = StableRollbackPackage(root: fixture.stage, target: fixture.target, version: "0.2.0")
        let rollback = MacStableRollback(loadPackage: { _, _ in
            started.open()
            _ = await release.waitUntilOpen()
            return package
        })
        defer { release.open() }
        rollback.download(bundle: .main)
        #expect(await started.waitUntilOpen())
        let observation = rollback.$state.sink { if $0 == .idle { finished.open() } }
        defer { observation.cancel() }
        rollback.cancel()
        release.open()
        #expect(await finished.waitUntilOpen())
        #expect(!FileManager.default.fileExists(atPath: fixture.stage.path))
    }

    @Test
    func fullSignedDiskImageStagesWithoutChangingInstalledApp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rollback-dmg-\(UUID().uuidString)")
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let app = root.appendingPathComponent("payload/MacIDEA.app")
        try await createSignedFixtureApp(at: app, root: root)
        let archive = root.appendingPathComponent("stable.dmg")
        let archiveData = Data("macidea-signed-rollback-fixture-v0.2.0".utf8)
        try archiveData.write(to: archive)
        let checksum = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        let publisher = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 1, count: 32))
        let publicKey = publisher.publicKey.rawRepresentation.base64EncodedString()
        let signature = try publisher.signature(for: archiveData).base64EncodedString()
        let target = root.appendingPathComponent("Installed.app")
        try manager.createDirectory(at: target, withIntermediateDirectories: false)
        let extractAttempts = LockedCounter()
        let extractFixtureBundle: StableRollbackPackage.BundleExtractor = { _, destination, _ in
            extractAttempts.increment()
            try StableRollbackPackage.run("/usr/bin/ditto", [app.path, destination.path])
        }
        // Valid checksum and ad-hoc signature cannot substitute for publisher
        // authentication, even if the attacker controls the entire manifest.
        for invalidSignature: String? in [nil, "invalid", Data(repeating: 0, count: 64).base64EncodedString()] {
            do {
                _ = try await StableRollbackPackage.prepare(download: archive,
                    asset: UpdateManifestAsset(url: URL(string: "https://example.com/stable.dmg")!, sha256: checksum, edSignature: invalidSignature),
                    version: "0.2.0", target: target, identifier: "example.macidea",
                    architecture: try #require(UpdateArchitecture.current), publicKey: publicKey,
                    extractBundle: extractFixtureBundle)
                Issue.record("Missing or forged publisher signatures must fail before mounting")
            } catch let failure as StableRollbackFailure {
                guard case .invalidPublisherSignature = failure else { throw failure }
            }
        }
        #expect(extractAttempts.value == 0, "Invalid publisher signatures must never reach archive extraction")
        let package = try await StableRollbackPackage.prepare(download: archive,
            asset: UpdateManifestAsset(url: URL(string: "https://example.com/stable.dmg")!, sha256: checksum, edSignature: signature),
            version: "0.2.0", target: target, identifier: "example.macidea", architecture: try #require(UpdateArchitecture.current),
            publicKey: publicKey, extractBundle: extractFixtureBundle)
        #expect(extractAttempts.value == 1)
        #expect(package.version == "0.2.0")
        #expect(manager.fileExists(atPath: package.root.appendingPathComponent("new.app/Contents/MacOS/MacIDEA").path))
        #expect(try manager.contentsOfDirectory(atPath: target.path).isEmpty)
        try await package.discard()
        #expect(!manager.fileExists(atPath: package.root.path))
    }

    @Test
    func extractionFailureCleansUpStagingDirectoryWithoutTouchingInstalledApp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rollback-extract-fail-\(UUID().uuidString)")
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let archive = root.appendingPathComponent("stable.dmg")
        let archiveData = Data("macidea-signed-rollback-extract-failure".utf8)
        try archiveData.write(to: archive)
        let checksum = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        let publisher = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 2, count: 32))
        let publicKey = publisher.publicKey.rawRepresentation.base64EncodedString()
        let signature = try publisher.signature(for: archiveData).base64EncodedString()
        let target = root.appendingPathComponent("Installed.app")
        try manager.createDirectory(at: target, withIntermediateDirectories: false)

        do {
            _ = try await StableRollbackPackage.prepare(download: archive,
                asset: UpdateManifestAsset(url: URL(string: "https://example.com/stable.dmg")!, sha256: checksum, edSignature: signature),
                version: "0.2.0", target: target, identifier: "example.macidea",
                architecture: try #require(UpdateArchitecture.current), publicKey: publicKey,
                extractBundle: { _, _, _ in throw UpdateCheckError.toolFailed("/usr/bin/hdiutil") })
            Issue.record("Extraction failure must propagate and abort staging")
        } catch let error as UpdateCheckError {
            #expect(error == .toolFailed("/usr/bin/hdiutil"))
        }
        let remaining = try manager.contentsOfDirectory(atPath: root.path)
        #expect(!remaining.contains(where: { $0.hasPrefix(".macidea-stable-") }))
        #expect(try manager.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["MACIDEA_RUN_HDIUTIL_TESTS"] == "1",
        "Set MACIDEA_RUN_HDIUTIL_TESTS=1 to exercise real /usr/bin/hdiutil DMG creation and mounting."
    ))
    func realDiskImageMountStagesWithoutChangingInstalledApp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rollback-real-dmg-\(UUID().uuidString)")
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let app = root.appendingPathComponent("payload/MacIDEA.app")
        try await createSignedFixtureApp(at: app, root: root)
        let dmg = root.appendingPathComponent("stable.dmg")
        try await runFixtureTool("/usr/bin/hdiutil", ["create", "-srcfolder", root.appendingPathComponent("payload").path,
                                                   "-format", "UDRW", dmg.path], timeoutMilliseconds: 60_000)
        let archiveData = try Data(contentsOf: dmg)
        let checksum = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        let publisher = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 1, count: 32))
        let publicKey = publisher.publicKey.rawRepresentation.base64EncodedString()
        let signature = try publisher.signature(for: archiveData).base64EncodedString()
        let target = root.appendingPathComponent("Installed.app")
        try manager.createDirectory(at: target, withIntermediateDirectories: false)
        let package = try await StableRollbackPackage.prepare(download: dmg,
            asset: UpdateManifestAsset(url: URL(string: "https://example.com/stable.dmg")!, sha256: checksum, edSignature: signature),
            version: "0.2.0", target: target, identifier: "example.macidea",
            architecture: try #require(UpdateArchitecture.current), publicKey: publicKey)
        #expect(package.version == "0.2.0")
        #expect(manager.fileExists(atPath: package.root.appendingPathComponent("new.app/Contents/MacOS/MacIDEA").path))
        #expect(try manager.contentsOfDirectory(atPath: target.path).isEmpty)
        try await package.discard()
        #expect(!manager.fileExists(atPath: package.root.path))
    }

    @Test
    func acceptsOlderStableButRejectsPreviewAndMismatchedPackages() throws {
        let info: [String: Any] = ["CFBundleIdentifier": "example.macidea", "CFBundleShortVersionString": "0.2.0",
                                   "CFBundleExecutable": "MacIDEA", "MacIDEAUpdateChannel": "stable"]
        try StableRollbackPackage.validateBundle(info, identifier: "example.macidea", version: "0.2.0")
        for (key, value) in [("CFBundleIdentifier", "example.other"), ("CFBundleShortVersionString", "0.3.0"),
                             ("MacIDEAUpdateChannel", "preview"), ("MacIDEAUpdateChannel", "unknown"),
                             ("LSMinimumSystemVersion", "999.0.0")] {
            var invalid = info
            invalid[key] = value
            #expect(throws: StableRollbackFailure.self) {
                try StableRollbackPackage.validateBundle(invalid, identifier: "example.macidea", version: "0.2.0")
            }
        }
    }

    @Test
    func checksumFailureNeverStagesOrReplacesTheApp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let download = root.appendingPathComponent("corrupt.dmg")
        try Data("corrupted".utf8).write(to: download)
        do {
            _ = try await StableRollbackPackage.prepare(download: download,
                asset: UpdateManifestAsset(url: URL(string: "https://example.com/stable.dmg")!, sha256: String(repeating: "0", count: 64)),
                version: "0.2.0", target: root.appendingPathComponent("MacIDEA.app"), identifier: "example.macidea", architecture: .arm64, publicKey: "invalid")
            Issue.record("A corrupted full download must never reach installation")
        } catch let error as UpdateCheckError {
            #expect(error == .checksumMismatch)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["corrupt.dmg"])
    }

    @Test(arguments: [true, false])
    func helperInstallsOrRestoresWithoutLaunchingFixtureApps(launchSucceeds: Bool) throws {
        let fixture = try RollbackFixture()
        defer { fixture.remove() }
        let result = fixture.run(pid: Int32.max, opener: launchSucceeds ? "/usr/bin/true" : "/usr/bin/false")
        #expect(result.succeeded == launchSucceeds)
        #expect(try String(contentsOf: fixture.target.appendingPathComponent("identity"), encoding: .utf8)
                == (launchSucceeds ? "stable" : "preview"))
        if launchSucceeds {
            #expect(try String(contentsOf: fixture.stage.appendingPathComponent("previous.app/identity"), encoding: .utf8) == "preview")
        }
    }

    @Test
    func preparationDiagnosticsPreserveFailureWithoutLocalPaths() throws {
        let fixture = try RollbackFixture()
        defer { fixture.remove() }
        let result = MacProcessRunner().run(ProcessRequest(executablePath: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", fixture.target.path], timeoutMilliseconds: 3000))
        #expect(!result.succeeded)
        let diagnostic = StableRollbackPackage.preparationDiagnostic(executable: "/usr/bin/codesign",
            arguments: [fixture.target.path], exitCode: result.exitCode, output: result.output + String(repeating: "x", count: 3000))
        #expect(diagnostic.contains("stage=codesign"))
        #expect(diagnostic.contains("exit=\(result.exitCode)"))
        #expect(!diagnostic.contains(fixture.root.path))
        #expect(!diagnostic.contains(NSHomeDirectory()))
        #expect(diagnostic.count < 2200)
        #expect(diagnostic.contains("<path>"))
    }

    @Test
    func helperNeverReplacesOrKillsARunningApp() throws {
        let fixture = try RollbackFixture()
        defer { fixture.remove() }
        let result = fixture.run(pid: ProcessInfo.processInfo.processIdentifier, opener: "/usr/bin/true")
        #expect(!result.succeeded)
        #expect(try String(contentsOf: fixture.target.appendingPathComponent("identity"), encoding: .utf8) == "preview")
        #expect(!FileManager.default.fileExists(atPath: fixture.stage.appendingPathComponent("previous.app").path))
    }

    @Test @MainActor
    func unpreparedRollbackCannotRequestExitOrLaunchAHelper() {
        let rollback = MacStableRollback()
        var requested = false
        rollback.requestTermination = { requested = true }
        rollback.install()
        rollback.terminationCancelled()
        #expect(!requested)
        #expect(rollback.state == .idle)
        #expect(rollback.prepareConfirmedTermination())
    }
}

private func createSignedFixtureApp(at app: URL, root: URL) async throws {
    let manager = FileManager.default
    try manager.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    // System executables can be arm64e-only, which is not the product's
    // arm64 distribution. Build a tiny fixture with the actual target arch.
    let source = root.appendingPathComponent("main.c")
    try "int main(void) { return 0; }".write(to: source, atomically: true, encoding: .utf8)
    try await runFixtureTool("/usr/bin/clang", ["-arch", try #require(UpdateArchitecture.current).rawValue,
        source.path, "-o", app.appendingPathComponent("Contents/MacOS/MacIDEA").path])
    let info = ["CFBundleIdentifier": "example.macidea", "CFBundleShortVersionString": "0.2.0",
                "CFBundleVersion": "1", "CFBundleExecutable": "MacIDEA", "CFBundlePackageType": "APPL",
                "MacIDEAUpdateChannel": "stable"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
    try await runFixtureTool("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

private func runFixtureTool(_ executable: String, _ arguments: [String], timeoutMilliseconds: Int = 10_000) async throws {
    let result: ProcessResult = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            continuation.resume(returning: MacProcessRunner().run(ProcessRequest(executablePath: executable,
                arguments: arguments, timeoutMilliseconds: timeoutMilliseconds)))
        }
    }
    #expect(result.succeeded, "\(result.output)")
    guard result.succeeded else { throw UpdateCheckError.toolFailed(executable) }
}

private struct RollbackFixture {
    let root: URL
    let stage: URL
    let target: URL
    let script: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("rollback space '\(UUID().uuidString)")
        stage = root.appendingPathComponent("stage")
        target = root.appendingPathComponent("MacIDEA.app")
        script = root.appendingPathComponent("replace.sh")
        do {
            try FileManager.default.createDirectory(at: stage.appendingPathComponent("new.app"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try "preview".write(to: target.appendingPathComponent("identity"), atomically: true, encoding: .utf8)
            try "stable".write(to: stage.appendingPathComponent("new.app/identity"), atomically: true, encoding: .utf8)
            try StableRollbackPackage.replacementScript.write(to: script, atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func run(pid: Int32, opener: String) -> ProcessResult {
        MacProcessRunner().run(ProcessRequest(executablePath: "/bin/sh",
            arguments: [script.path, String(pid), stage.path, target.path, opener, "0"], timeoutMilliseconds: 3000))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private struct RollbackLogDirectory: LogDirectoryProviding {
    let defaultLogDirectory: URL
}
