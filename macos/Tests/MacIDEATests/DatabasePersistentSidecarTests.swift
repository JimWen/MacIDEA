import Foundation
import MacIDEADatabaseModule
import MacIDEAModuleAPI
import Testing
@testable import MacIDEA

@Suite("ADR-8 persistent database sidecar (--serve)")
struct DatabasePersistentSidecarTests {
    @Test
    func persistentWorkerReusesSingleSessionAndCleansUpOnShutdown() throws {
        let runner = MockPersistentDBProcessRunner()
        let service = DatabaseSidecarService(
            processRunner: runner,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/macidea-db-sidecar"),
            mode: .persistent
        )

        #expect(service.workerState == .idle)
        let cap1 = try service.capabilities()
        let cap2 = try service.capabilities()
        let cap3 = try service.capabilities()

        #expect(cap1.protocolVersion == 1)
        #expect(cap2.protocolVersion == 1)
        #expect(cap3.protocolVersion == 1)
        #expect(runner.startCount == 1)
        #expect(runner.oneShotCount == 0)
        #expect(service.workerState == .ready)

        service.shutdown()
        #expect(service.workerState == .terminated)
        #expect(runner.lastSession?.terminated == true)
        #expect(runner.lastSession?.receivedMethods.contains("shutdown") == true)

        // Requests arriving after shutdown/draining must fail terminally instead of falling back to one-shot.
        do {
            _ = try service.capabilities()
            Issue.record("Expected terminated database service to reject requests")
        } catch let DatabaseSidecarError.requestFailed(code, _) {
            #expect(code == "service_terminated")
        }
        #expect(runner.oneShotCount == 0)
        #expect(runner.startCount == 1)
    }

    @Test
    func oneShotModeBypassesPersistentWorker() throws {
        let runner = MockPersistentDBProcessRunner()
        let service = DatabaseSidecarService(
            processRunner: runner,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/macidea-db-sidecar"),
            mode: .oneShot
        )

        let cap = try service.capabilities()
        #expect(cap.protocolVersion == 1)
        #expect(runner.startCount == 0)
        #expect(runner.oneShotCount == 1)
    }

    @Test
    func idleWorkerDeathBeforeWriteRespawnsOnceTransparently() throws {
        let runner = MockPersistentDBProcessRunner()
        let service = DatabaseSidecarService(
            processRunner: runner,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/macidea-db-sidecar"),
            mode: .persistent
        )

        _ = try service.capabilities()
        #expect(runner.startCount == 1)

        // Simulate idle worker dying before the next writeLine arrives.
        runner.lastSession?.failNextWriteWithClosed = true
        let cap = try service.capabilities()
        #expect(cap.protocolVersion == 1)
        #expect(runner.startCount == 2)
        #expect(service.workerState == .ready)
        service.shutdown()
    }

    @Test
    func timeoutSendsCooperativeCancelAndRecoversWorker() throws {
        let runner = MockPersistentDBProcessRunner()
        let service = DatabaseSidecarService(
            processRunner: runner,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/macidea-db-sidecar"),
            mode: .persistent
        )

        _ = try service.capabilities()
        runner.lastSession?.failNextReadWithTimeoutAndAckCancel = true

        #expect(throws: DatabaseSidecarError.self) {
            _ = try service.capabilities()
        }
        #expect(runner.lastSession?.receivedMethods.contains("cancel") == true)
        #expect(service.workerState == .ready)

        // Subsequent request succeeds on the same recovered worker.
        let cap = try service.capabilities()
        #expect(cap.protocolVersion == 1)
        #expect(runner.startCount == 1)
        service.shutdown()
    }

    @Test
    func repeatedCrashesEnterRestartBackoffAndFallbackToOneShot() throws {
        let runner = MockPersistentDBProcessRunner()
        runner.failEveryReadWithClosed = true
        let service = DatabaseSidecarService(
            processRunner: runner,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/macidea-db-sidecar"),
            mode: .persistent
        )

        for _ in 0..<3 {
            #expect(throws: DatabaseSidecarError.self) {
                _ = try service.capabilities()
            }
        }
        #expect(service.workerState == .restartBackoff)

        // During backoff window, requests cleanly fall back to one-shot instead of fork-looping.
        let cap = try service.capabilities()
        #expect(cap.protocolVersion == 1)
        #expect(runner.oneShotCount == 1)
        service.shutdown()
    }

    @Test
    func realDatabaseSidecarDualModeSQLiteRoundTripAndZeroOrphanCleanup() throws {
        guard let sidecarURL = Self.locateRealDatabaseSidecar() else {
            // Skip gracefully only if no local binary was built yet.
            return
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-adr8-sqlite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("test.sqlite").path
        FileManager.default.createFile(atPath: dbPath, contents: Data())
        let conn = DatabaseConnection(kind: .sqlite, path: dbPath)
        let registry = ManagedProcessRegistry()
        let runner = MacDatabaseProcessRunner(runner: MacProcessRunner(), processRegistry: registry)

        // 1. Persistent --serve mode
        let persistentService = DatabaseSidecarService(
            processRunner: runner,
            executableURL: sidecarURL,
            mode: .persistent
        )
        defer { persistentService.shutdown() }

        let caps = try persistentService.capabilities()
        #expect(caps.features.contains("ndjsonServe"))
        #expect(!registry.processIDs(for: .database).isEmpty)

        _ = try persistentService.execute(
            connection: conn,
            sql: "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)",
            values: [],
            confirmed: true,
            allowWrite: true
        )
        _ = try persistentService.execute(
            connection: conn,
            sql: "INSERT INTO items (name) VALUES ('alpha'), ('beta')",
            values: [],
            confirmed: true,
            allowWrite: true
        )
        let queryResult = try persistentService.query(
            connection: conn,
            sql: "SELECT id, name FROM items ORDER BY id",
            values: [],
            limit: 20
        )
        #expect(queryResult.rows.count == 2)

        persistentService.shutdown()
        #expect(persistentService.workerState == .terminated)
        #expect(registry.processIDs(for: .database).isEmpty)

        // 2. One-shot fallback mode reads the exact same persisted rows
        let oneShotService = DatabaseSidecarService(
            processRunner: runner,
            executableURL: sidecarURL,
            mode: .oneShot
        )
        let oneShotResult = try oneShotService.query(
            connection: conn,
            sql: "SELECT COUNT(*) AS cnt FROM items",
            values: [],
            limit: 10
        )
        #expect(oneShotResult.rows.count == 1)
    }

    @Test
    func shutdownRacingSessionStartupTerminatesLateChildAndSerializesCleanly() async throws {
        let enteredStart = TestGate()
        let releaseStart = TestGate()
        let shutdownFinished = TestGate()
        let runner = MockPersistentDBProcessRunner()
        runner.onStartHook = {
            enteredStart.open()
            _ = releaseStart.waitSynchronously(timeout: 2)
        }
        let service = DatabaseSidecarService(
            processRunner: runner,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/macidea-db-sidecar"),
            mode: .persistent
        )

        let requestTask = Task.detached { () -> Error? in
            do {
                _ = try service.capabilities()
                return nil
            } catch {
                return error
            }
        }

        // Wait until the worker is blocked inside startPersistentDatabaseSession before activeSession exists.
        #expect(await enteredStart.waitUntilOpen(timeout: .seconds(2)))
        let shutdownTask = Task.detached {
            service.shutdown()
            shutdownFinished.open()
        }
        let drainDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while service.workerState != .draining
            && service.workerState != .terminated
            && ContinuousClock.now < drainDeadline {
            await Task.yield()
        }
        #expect(service.workerState == .draining || service.workerState == .terminated)
        releaseStart.open()

        #expect(await shutdownFinished.waitUntilOpen(timeout: .seconds(2)))
        _ = await shutdownTask.value
        let requestError = await requestTask.value

        #expect(requestError != nil)
        #expect(service.workerState == .terminated)
        #expect(runner.lastSession?.terminated == true)
        #expect(runner.oneShotCount == 0)
    }

    @Test
    func postSpawnVerifierFailureTerminatesAndReapsChildImmediately() throws {
        struct VerificationRejected: Error {}
        let registry = ManagedProcessRegistry()
        #expect(throws: MacPersistentNDJSONSessionError.self) {
            _ = try MacPersistentNDJSONSession(
                executableURL: URL(fileURLWithPath: "/bin/cat"),
                arguments: [],
                processRegistry: registry,
                moduleID: .database,
                postSpawnVerifier: { _ in throw VerificationRejected() }
            )
        }
        #expect(registry.processIDs(for: .database).isEmpty)
    }

    private static func locateRealDatabaseSidecar() -> URL? {
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let candidates = [
            "rust/target/release/macidea-db-sidecar",
            "rust/target/debug/macidea-db-sidecar",
            "rust/target/aarch64-apple-darwin/release/macidea-db-sidecar",
            "rust/target/aarch64-apple-darwin/debug/macidea-db-sidecar",
        ]
        for relative in candidates {
            let url = cwd.appendingPathComponent(relative)
            if fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }
}

private final class MockPersistentSession: DatabasePersistentSession, @unchecked Sendable {
    private let lock = NSLock()
    var isAliveValue = true
    var terminated = false
    var receivedMethods: [String] = []
    var failNextWriteWithClosed = false
    var failNextReadWithTimeoutAndAckCancel = false
    var failEveryReadWithClosed = false
    private var queuedResponses: [Data] = []
    private var lastRequestID: String = ""

    var isAlive: Bool { lock.withLock { isAliveValue && !terminated } }

    func writeLine(_ payload: Data, timeoutMilliseconds: Int) throws {
        try lock.withLock {
            if failNextWriteWithClosed {
                failNextWriteWithClosed = false
                isAliveValue = false
                throw DatabasePersistentSessionError.closed
            }
            guard isAliveValue && !terminated else {
                throw DatabasePersistentSessionError.closed
            }
            guard let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let id = json["id"] as? String,
                  let method = json["method"] as? String else {
                throw DatabasePersistentSessionError.writeFailed("Malformed JSON")
            }
            receivedMethods.append(method)
            lastRequestID = id
            if method == "shutdown" {
                let resp = #"{"id":"\#(id)","ok":true,"result":{"shutdown":true}}"#
                queuedResponses.append(Data(resp.utf8))
            } else if method == "cancel" {
                let cancelAck = #"{"id":"\#(id)","ok":true,"result":{"cancelled":true}}"#
                queuedResponses.append(Data(cancelAck.utf8))
            } else {
                let resp = #"{"id":"\#(id)","ok":true,"result":{"protocolVersion":1,"databaseTypes":["sqlite"],"features":["ndjsonServe"]}}"#
                queuedResponses.append(Data(resp.utf8))
            }
        }
    }

    func readLine(timeoutMilliseconds: Int, maxBytes: Int) throws -> Data {
        try lock.withLock {
            if failEveryReadWithClosed {
                isAliveValue = false
                throw DatabasePersistentSessionError.closed
            }
            if failNextReadWithTimeoutAndAckCancel {
                failNextReadWithTimeoutAndAckCancel = false
                queuedResponses.removeAll()
                throw DatabasePersistentSessionError.timedOut
            }
            guard !queuedResponses.isEmpty else {
                throw DatabasePersistentSessionError.closed
            }
            return queuedResponses.removeFirst()
        }
    }

    func terminate() {
        lock.withLock {
            terminated = true
            isAliveValue = false
            queuedResponses.removeAll()
        }
    }
}

private final class MockPersistentDBProcessRunner: DatabaseProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var startCount = 0
    private(set) var oneShotCount = 0
    private(set) var lastSession: MockPersistentSession?
    var failEveryReadWithClosed = false
    var onStartHook: (@Sendable () -> Void)?

    func runDatabaseProcess(_ request: DatabaseProcessRequest) -> DatabaseProcessResult {
        lock.withLock { oneShotCount += 1 }
        var id = "unknown"
        if let input = request.standardInput,
           let obj = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
           let parsedID = obj["id"] as? String {
            id = parsedID
        }
        let resp = #"{"id":"\#(id)","ok":true,"result":{"protocolVersion":1,"databaseTypes":["sqlite"],"features":["ndjsonServe"]}}"#
        return DatabaseProcessResult(output: resp, exitCode: 0)
    }

    func startPersistentDatabaseSession(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?
    ) throws -> (any DatabasePersistentSession)? {
        onStartHook?()
        let session = MockPersistentSession()
        session.failEveryReadWithClosed = failEveryReadWithClosed
        lock.withLock {
            startCount += 1
            lastSession = session
        }
        return session
    }
}
