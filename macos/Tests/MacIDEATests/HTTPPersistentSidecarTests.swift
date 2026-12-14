import Darwin
import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI
import Testing
@testable import MacIDEA

@Suite("ADR-9 persistent HTTP sidecar v2 (--serve)")
struct HTTPPersistentSidecarTests {
    private static func makeResourcesAndVerifyBinary(for pluginID: PluginID) async throws -> MacPluginPackageResourceService {
        let resources = await MainActor.run { MacPluginPackageResourceService(fileStorage: MacFileStorage()) }
        _ = try #require(
            resources.resolveSidecarURL(named: "macidea-http-sidecar", for: pluginID),
            "macidea-http-sidecar must be built before running ADR-9 persistent sidecar tests"
        )
        return resources
    }

    @Test
    func persistentServeReusesWorkerAcrossConcurrentRequestsAndCleansUp() async throws {
        let registry = ManagedProcessRegistry()
        let pluginID = PluginID("dev.macidea.plugin.http-client")
        let resources = try await Self.makeResourcesAndVerifyBinary(for: pluginID)

        let service = MacPluginSidecarService(
            processRunner: MacProcessRunner(),
            resources: resources,
            processRegistry: registry,
            persistentServeEnabled: true
        )

        do {
            let versionPayload = Data(#"{"command":"version"}"#.utf8)
            let first = try await service.execute(PluginSidecarRequest(
                pluginID: pluginID,
                executableName: "macidea-http-sidecar",
                standardInput: versionPayload,
                timeoutSeconds: 10,
                operationID: "http-v2-1"
            ))
            #expect(first.succeeded)
            let firstObj = try #require(try JSONSerialization.jsonObject(with: first.standardOutput) as? [String: Any])
            #expect((firstObj["ok"] as? Bool) == true)
            #expect((firstObj["protocolVersion"] as? Int) == 2)
            #expect(service.activeWorkerCount() == 1)

            let moduleID = OfficialPluginCatalog.httpClientModuleManifest.id
            let initialPIDs = registry.processIDs(for: moduleID)
            #expect(initialPIDs.count == 1)

            // Dispatch 6 concurrent parse requests over the single persistent worker.
            let parsePayload = try JSONSerialization.data(withJSONObject: [
                "command": "parseHttpFile",
                "content": "### Ping\nGET https://example.com/health\n",
            ])
            try await withThrowingTaskGroup(of: PluginSidecarResponse.self) { group in
                for idx in 0..<6 {
                    group.addTask {
                        try await service.execute(PluginSidecarRequest(
                            pluginID: pluginID,
                            executableName: "macidea-http-sidecar",
                            standardInput: parsePayload,
                            timeoutSeconds: 10,
                            operationID: "http-v2-par-\(idx)"
                        ))
                    }
                }
                var count = 0
                for try await resp in group {
                    #expect(resp.succeeded)
                    count += 1
                }
                #expect(count == 6)
            }

            // Exact same PID stayed alive across all 7 requests.
            #expect(registry.processIDs(for: moduleID) == initialPIDs)
            #expect(moduleID == .toolExtension("http-client"))
            #expect(registry.processIDs(for: ModuleID(pluginID.rawValue)).isEmpty)
            await service.resetWorkers()
            #expect(registry.processIDs(for: moduleID).isEmpty)
            #expect(service.activeWorkerCount() == 0)
            let restarted = try await service.execute(PluginSidecarRequest(
                pluginID: pluginID, executableName: "macidea-http-sidecar",
                standardInput: versionPayload, timeoutSeconds: 2, operationID: "after-reset"
            ))
            #expect(restarted.succeeded)
            #expect(registry.processIDs(for: moduleID).count == 1)

            await service.shutdownAsync()
            #expect(service.activeWorkerCount() == 0)
            #expect(registry.processIDs(for: moduleID).isEmpty)
        } catch {
            await service.shutdownAsync()
            throw error
        }
    }

    @Test
    func persistentRequestDuringResetCannotLeaveAReplacementWorker() async throws {
        let registry = ManagedProcessRegistry()
        let pluginID = OfficialPluginCatalog.httpClientPluginID
        let moduleID = OfficialPluginCatalog.httpClientModuleManifest.id
        let resources = try await Self.makeResourcesAndVerifyBinary(for: pluginID)
        let snapshotTaken = TestGate()
        let allowShutdown = TestGate()
        let service = MacPluginSidecarService(
            processRunner: MacProcessRunner(),
            resources: resources,
            processRegistry: registry,
            persistentServeEnabled: true,
            onResetSnapshot: {
                snapshotTaken.open()
                #expect(allowShutdown.waitSynchronously(timeout: 5), "Reset was never released")
            }
        )
        let request = PluginSidecarRequest(
            pluginID: pluginID, executableName: "macidea-http-sidecar",
            standardInput: Data(#"{"command":"version"}"#.utf8), timeoutSeconds: 2
        )

        do {
            let first = try await service.execute(request)
            try #require(first.succeeded)
            let originalPIDs = registry.processIDs(for: moduleID)
            try #require(originalPIDs.count == 1)

            // Hold the old process alive after detaching it from the pool.
            async let reset: Void = service.resetWorkers()
            defer { allowShutdown.open() }
            try #require(await snapshotTaken.waitUntilOpen(), "Reset did not detach the worker")
            #expect(service.activeWorkerCount() == 0)
            #expect(registry.processIDs(for: moduleID) == originalPIDs)
            await #expect(throws: PluginSidecarError.cancelled) {
                _ = try await service.execute(request)
            }
            allowShutdown.open()
            await reset
            #expect(service.activeWorkerCount() == 0)
            #expect(registry.processIDs(for: moduleID).isEmpty)
        } catch {
            await service.shutdownAsync()
            throw error
        }
        await service.shutdownAsync()
    }

    @Test
    func oneShotModeBypassesPersistentWorkerPool() async throws {
        let registry = ManagedProcessRegistry()
        let pluginID = PluginID("dev.macidea.plugin.http-client")
        let resources = try await Self.makeResourcesAndVerifyBinary(for: pluginID)

        let service = MacPluginSidecarService(
            processRunner: MacProcessRunner(),
            resources: resources,
            processRegistry: registry,
            persistentServeEnabled: false
        )
        do {
            let versionPayload = Data(#"{"command":"version"}"#.utf8)
            let resp = try await service.execute(PluginSidecarRequest(
                pluginID: pluginID,
                executableName: "macidea-http-sidecar",
                standardInput: versionPayload,
                timeoutSeconds: 10,
                operationID: "http-oneshot-1"
            ))
            #expect(resp.succeeded)
            let obj = try #require(try JSONSerialization.jsonObject(with: resp.standardOutput) as? [String: Any])
            #expect((obj["ok"] as? Bool) == true)
            #expect(service.activeWorkerCount() == 0)
            await service.shutdownAsync()
        } catch {
            await service.shutdownAsync()
            throw error
        }
    }

    @Test
    func cancelOperationIDAbortsStalledLoopbackRequestWithoutKillingWorker() async throws {
        let registry = ManagedProcessRegistry()
        let pluginID = PluginID("dev.macidea.plugin.http-client")
        let resources = try await Self.makeResourcesAndVerifyBinary(for: pluginID)

        let stalledServer = try StalledLoopbackServer()
        defer { stalledServer.stop() }

        let service = MacPluginSidecarService(
            processRunner: MacProcessRunner(),
            resources: resources,
            processRegistry: registry,
            persistentServeEnabled: true
        )
        do {
            let slowCommand: [String: Any] = [
                "command": "execute",
                "request": [
                    "request": [
                        "method": "GET",
                        "url": "http://127.0.0.1:\(stalledServer.port)/hang",
                        "headers": [] as [[String: Any]],
                        "timeoutMs": 30_000,
                    ],
                ],
            ]
            let slowPayload = try JSONSerialization.data(withJSONObject: slowCommand)

            let task = Task {
                try await service.execute(PluginSidecarRequest(
                    pluginID: pluginID,
                    executableName: "macidea-http-sidecar",
                    standardInput: slowPayload,
                    timeoutSeconds: 30,
                    operationID: "http-cancel-target"
                ))
            }
            defer { task.cancel() }

            try #require(
                await stalledServer.acceptedGate.waitUntilOpen(timeout: .seconds(3)),
                "Stalled loopback server did not accept the HTTP request before deadline"
            )
            let moduleID = OfficialPluginCatalog.httpClientModuleManifest.id
            let pidsBeforeCancel = registry.processIDs(for: moduleID)
            #expect(pidsBeforeCancel.count == 1)

            service.cancel(operationID: "http-cancel-target")
            do {
                _ = try await task.value
                Issue.record("Expected cancelled HTTP request to throw PluginSidecarError.cancelled")
            } catch let error as PluginSidecarError {
                #expect(error == .cancelled)
            }

            // The same persistent worker remains healthy and serves follow-up requests.
            let followUp = try await service.execute(PluginSidecarRequest(
                pluginID: pluginID,
                executableName: "macidea-http-sidecar",
                standardInput: Data(#"{"command":"version"}"#.utf8),
                timeoutSeconds: 10,
                operationID: "http-post-cancel"
            ))
            #expect(followUp.succeeded)
            #expect(registry.processIDs(for: moduleID) == pidsBeforeCancel)

            await service.shutdownAsync()
            #expect(registry.processIDs(for: moduleID).isEmpty)
        } catch {
            await service.shutdownAsync()
            throw error
        }
    }

    @Test
    func immediateTaskCancellationPreservesCancelAcrossSubmission() async throws {
        let registry = ManagedProcessRegistry()
        let pluginID = PluginID("dev.macidea.plugin.http-client")
        let resources = try await Self.makeResourcesAndVerifyBinary(for: pluginID)

        let service = MacPluginSidecarService(
            processRunner: MacProcessRunner(),
            resources: resources,
            processRegistry: registry,
            persistentServeEnabled: true
        )
        do {
            let startGate = TestGate()
            let task = Task {
                _ = await startGate.waitUntilOpen(timeout: .seconds(2))
                return try await service.execute(PluginSidecarRequest(
                    pluginID: pluginID,
                    executableName: "macidea-http-sidecar",
                    standardInput: Data(#"{"command":"version"}"#.utf8),
                    timeoutSeconds: 10,
                    operationID: "http-pre-cancel"
                ))
            }
            task.cancel()
            startGate.open()
            do {
                _ = try await task.value
                Issue.record("Expected pre-cancelled HTTP sidecar request to throw PluginSidecarError.cancelled")
            } catch let error as PluginSidecarError {
                #expect(error == .cancelled)
            }
            await service.shutdownAsync()
            #expect(registry.processIDs(for: OfficialPluginCatalog.httpClientModuleManifest.id).isEmpty)
        } catch {
            await service.shutdownAsync()
            throw error
        }
    }

    @Test
    func idleTimeoutEvictsUnusedPersistentWorker() async throws {
        let registry = ManagedProcessRegistry()
        let pluginID = PluginID("dev.macidea.plugin.http-client")
        let resources = try await Self.makeResourcesAndVerifyBinary(for: pluginID)

        let service = MacPluginSidecarService(
            processRunner: MacProcessRunner(),
            resources: resources,
            processRegistry: registry,
            persistentServeEnabled: true,
            idleTimeoutMilliseconds: 250
        )
        do {
            let resp = try await service.execute(PluginSidecarRequest(
                pluginID: pluginID,
                executableName: "macidea-http-sidecar",
                standardInput: Data(#"{"command":"version"}"#.utf8),
                timeoutSeconds: 10
            ))
            #expect(resp.succeeded)
            #expect(service.activeWorkerCount() == 1)

            let moduleID = OfficialPluginCatalog.httpClientModuleManifest.id
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while (service.activeWorkerCount() > 0 || !registry.processIDs(for: moduleID).isEmpty)
                && ContinuousClock.now < deadline {
                await Task.yield()
            }
            #expect(service.activeWorkerCount() == 0)
            #expect(registry.processIDs(for: moduleID).isEmpty)
            await service.shutdownAsync()
        } catch {
            await service.shutdownAsync()
            throw error
        }
    }

    @Test
    func livePIDSignatureVerificationRejectsMismatchedExecutablePath() {
        #expect(throws: PluginPackageStoreError.self) {
            try MacOfficialPluginSignatureVerifier.verifyLiveSidecarProcess(
                pid: Darwin.getpid(),
                expectedExecutableURL: URL(fileURLWithPath: "/bin/cat")
            )
        }
    }
}

private final class StalledLoopbackServer: @unchecked Sendable {
    let port: UInt16
    let acceptedGate = TestGate()
    private let listenFD: Int32
    private let lock = NSLock()
    private var clientFDs: [Int32] = []
    private var stopped = false

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }
        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &boundLen)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(fd, $0, &clientLen)
                }
            }
            guard cfd >= 0 else { return }
            var buf = [UInt8](repeating: 0, count: 1024)
            _ = Darwin.read(cfd, &buf, buf.count)
            self.lock.withLock {
                if self.stopped {
                    Darwin.close(cfd)
                } else {
                    self.clientFDs.append(cfd)
                }
            }
            self.acceptedGate.open()
        }
    }

    func stop() {
        let toClose: [Int32] = lock.withLock {
            stopped = true
            let fds = clientFDs
            clientFDs.removeAll()
            return fds
        }
        for cfd in toClose {
            Darwin.shutdown(cfd, SHUT_RDWR)
            Darwin.close(cfd)
        }
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }
}
