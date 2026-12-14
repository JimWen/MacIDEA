import Foundation
import MacIDEACoreContracts
@testable import MacIDEALanguageIntelligenceModule
import MacIDEAModuleAPI
import Testing

@MainActor
@Suite("Language server push event wait pump")
struct LanguageServerEventWaitTests {
    @Test
    func failureObserverCanRestartWhilePreviousBackendIsBeingDestroyed() async throws {
        let destroying = AsyncSignal()
        let releaseDestroy = DispatchSemaphore(value: 0)
        let core = FakeWaitableLanguageServerCore { sessionID in
            guard sessionID == "session-wait-1" else { return }
            destroying.signal()
            #expect(releaseDestroy.wait(timeout: .now() + 3) == .success)
        }
        let registry = TestProcessRegistry()
        let root = URL(fileURLWithPath: "/fixture")
        let file = root.appendingPathComponent("main.go")
        let session = LanguageServerRuntimeSession(
            providerID: "go", executableURL: root.appendingPathComponent("gopls"),
            arguments: [], environment: [:], core: core, processRegistry: registry
        )
        defer {
            session.onStateChange = nil
            releaseDestroy.signal()
            core.shutdown()
        }

        let ready = AsyncSignal()
        session.onStateChange = { state in
            if case .failed = state {
                #expect(session.ownsBackend)
                #expect(session.features.isEmpty)
                #expect(session.serverInfo == nil)
                do {
                    try session.start(rootURL: root, workspaceFingerprint: nil)
                } catch {
                    Issue.record(error)
                }
            } else if state == .ready {
                ready.signal()
            }
        }
        try session.start(rootURL: root, workspaceFingerprint: nil)
        core.enqueue(.events([
            .init(type: "featuresChanged", capabilities: ["hover"]),
            .init(type: "serverInfoChanged", serverInfo: .init(name: "old", version: nil)),
            .init(type: "stateChanged", state: "failed"),
            .init(type: "stateChanged", state: "stopped"),
        ]))
        try await destroying.wait(timeout: .seconds(1))
        try #require(session.isRunning)
        #expect(registry.pids == [1, 2])
        core.enqueue(.events([
            .init(type: "featuresChanged", capabilities: ["definition"]),
            .init(type: "serverInfoChanged", serverInfo: .init(name: "new", version: nil)),
            .init(type: "stateChanged", state: "ready"),
        ]))
        try await ready.wait(timeout: .seconds(1))
        try session.synchronize(fileURL: file, text: "package main", languageID: "go")

        releaseDestroy.signal()
        try await joinTeardown(of: session)
        #expect(registry.pids == [2])
        #expect(core.destroyedSessionIDs == ["session-wait-1"])
        #expect(session.sessionIdentity == "session-wait-2")
        #expect(session.synchronizedDocumentSnapshot(for: file)?.sourceText == "package main")
        #expect(session.features == [.definition])
        #expect(session.serverInfo?.name == "new")

        session.stop()
        try await joinTeardown(of: session)
        #expect(!session.ownsBackend)
        #expect(registry.pids.isEmpty)
        #expect(core.destroyedSessionIDs == ["session-wait-1", "session-wait-2"])
    }

    private func joinTeardown(of session: LanguageServerRuntimeSession) async throws {
        let joined = AsyncSignal()
        let waiter = Task { @MainActor in
            await session.waitForTeardown()
            joined.signal()
        }
        defer { waiter.cancel() }
        try await joined.wait(timeout: .seconds(1))
    }

    @Test
    func phase2BackendRemainsOwnedUntilTerminalDeliveryAndDestroy() async throws {
        let core = FakeWaitableLanguageServerCore(deferTerminal: true)
        let session = LanguageServerRuntimeSession(
            providerID: "go", executableURL: URL(fileURLWithPath: "/fixture/gopls"),
            arguments: [], environment: [:], core: core
        )
        defer { core.shutdown() }
        try session.start(rootURL: URL(fileURLWithPath: "/fixture"), workspaceFingerprint: nil)
        session.stop()
        session.stop()
        try await core.stopRequested.wait(timeout: .seconds(1))
        #expect(session.ownsBackend)
        #expect(core.destroyedSessionIDs.isEmpty)
        let joined = AsyncSignal()
        let waiter = Task { @MainActor in
            await session.waitForTeardown()
            joined.signal()
        }
        defer { waiter.cancel() }
        core.enqueue(.events([LanguageServerRuntimeEvent(type: "stateChanged", state: "stopped")]))
        try await joined.wait(timeout: .seconds(1))
        #expect(!session.ownsBackend)
        #expect(core.destroyedSessionIDs == ["session-wait-1"])
    }

    @Test
    func waitableCoreDeliversOrderedBatchesWithoutPollingAndReleasesOnStop() async throws {
        let core = FakeWaitableLanguageServerCore()
        let session = LanguageServerRuntimeSession(
            providerID: "go",
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["gopls"],
            environment: [:],
            core: core
        )
        defer { core.shutdown() }

        let readyGate = AsyncSignal()
        let diagnosticsGate = AsyncSignal()
        let stoppedGate = AsyncSignal()
        var observedOrder: [String] = []
        let targetFile = URL(fileURLWithPath: "/tmp/push-order/main.go").standardizedFileURL

        session.onStateChange = { state in
            if state == .ready {
                observedOrder.append("ready")
                readyGate.signal()
            } else if state == .stopped {
                observedOrder.append("stopped")
                stoppedGate.signal()
            }
        }
        session.onDiagnostics = { url, diagnostics in
            if url == targetFile {
                observedOrder.append("diagnostics:\(diagnostics.count)")
                diagnosticsGate.signal()
            }
        }

        try session.start(
            rootURL: URL(fileURLWithPath: "/tmp/push-order", isDirectory: true),
            workspaceFingerprint: nil
        )

        // Push batch 1: transition to ready + diagnostics in strict FIFO order.
        core.enqueue(.events([
            LanguageServerRuntimeEvent(type: "stateChanged", state: "ready"),
            LanguageServerRuntimeEvent(
                type: "diagnostics",
                uri: targetFile.absoluteString,
                diagnostics: [
                    LanguageServerDiagnostic(
                        range: LanguageServerRange(
                            start: LanguageServerPosition(line: 0, utf16Column: 0),
                            end: LanguageServerPosition(line: 0, utf16Column: 4)
                        ),
                        severity: 1,
                        message: "unused var",
                        source: "gopls",
                        code: nil
                    )
                ]
            ),
        ]))

        try await readyGate.wait(timeout: .seconds(2))
        try await diagnosticsGate.wait(timeout: .seconds(2))
        #expect(observedOrder == ["ready", "diagnostics:1"])
        #expect(core.pollCalls == 0)

        // Issue a hover request and push its completion via the wait queue.
        let hoverGate = AsyncSignal()
        var hoverMarkdown: String?
        try session.hover(
            fileURL: targetFile,
            position: LanguageServerPosition(line: 0, utf16Column: 1)
        ) { result in
            if case .success(let hover) = result {
                hoverMarkdown = hover?.contents
            }
            observedOrder.append("hover")
            hoverGate.signal()
        }
        let opID = try #require(core.lastRequestOperationID)
        core.enqueue(.events([
            LanguageServerRuntimeEvent(
                type: "requestCompleted",
                operationID: opID,
                result: .object([
                    "hover": .object([
                        "contents": .string("func main()"),
                        "isMarkdown": .bool(true),
                    ])
                ])
            )
        ]))
        try await hoverGate.wait(timeout: .seconds(2))
        #expect(hoverMarkdown == "func main()")
        #expect(observedOrder == ["ready", "diagnostics:1", "hover"])

        // Stop session: backend pushes terminal stateChanged("stopped") immediately.
        session.stop()
        try await stoppedGate.wait(timeout: .seconds(2))
        try await core.destroyed.wait(timeout: .seconds(1))
        #expect(core.destroyedSessionIDs == ["session-wait-1"])
        #expect(core.pollCalls == 0)
    }

    @Test
    func waitableCoreCleansUpPendingOperationsWhenStreamEndsWithoutTerminalEvent() async throws {
        let core = FakeWaitableLanguageServerCore()
        let session = LanguageServerRuntimeSession(
            providerID: "rust",
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["rust-analyzer"],
            environment: [:],
            core: core
        )
        defer { core.shutdown() }

        let readyGate = AsyncSignal()
        let stoppedGate = AsyncSignal()
        let hoverFailedGate = AsyncSignal()
        var hoverError: Error?

        session.onStateChange = { state in
            if state == .ready { readyGate.signal() }
            if state == .stopped { stoppedGate.signal() }
        }

        try session.start(
            rootURL: URL(fileURLWithPath: "/tmp/push-ended", isDirectory: true),
            workspaceFingerprint: nil
        )
        core.enqueue(.events([LanguageServerRuntimeEvent(type: "stateChanged", state: "ready")]))
        try await readyGate.wait(timeout: .seconds(2))

        try session.hover(
            fileURL: URL(fileURLWithPath: "/tmp/push-ended/lib.rs"),
            position: LanguageServerPosition(line: 0, utf16Column: 0)
        ) { result in
            if case .failure(let error) = result {
                hoverError = error
            }
            hoverFailedGate.signal()
        }

        // Simulate abrupt session end without an explicit stateChanged event.
        core.enqueue(.sessionEnded)
        try await stoppedGate.wait(timeout: .seconds(2))
        try await hoverFailedGate.wait(timeout: .seconds(2))

        #expect(hoverError != nil)
        #expect(!session.isRunning)
        try await core.destroyed.wait(timeout: .seconds(1))
        #expect(core.destroyedSessionIDs == ["session-wait-1"])
    }

    @Test
    func waitableCoreAppliesDemandDrivenBackpressureAcrossEventBursts() async throws {
        let core = FakeWaitableLanguageServerCore()
        let session = LanguageServerRuntimeSession(
            providerID: "go",
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["gopls"],
            environment: [:],
            core: core
        )
        defer { core.shutdown() }

        let targetFile = URL(fileURLWithPath: "/tmp/push-burst/main.go").standardizedFileURL
        let stoppedGate = AsyncSignal()
        var waitCallsObservedDuringBatch1: Int?
        var diagnosticsDelivered = 0

        // Pre-enqueue 3 batches before starting so any unbounded eager producer
        // would drain all 3 before `@MainActor` finishes processing batch 1.
        core.enqueue(.events([
            LanguageServerRuntimeEvent(
                type: "diagnostics",
                uri: targetFile.absoluteString,
                diagnostics: []
            )
        ]))
        core.enqueue(.events([
            LanguageServerRuntimeEvent(
                type: "diagnostics",
                uri: targetFile.absoluteString,
                diagnostics: []
            )
        ]))
        core.enqueue(.events([
            LanguageServerRuntimeEvent(type: "stateChanged", state: "stopped")
        ]))

        session.onDiagnostics = { _, _ in
            diagnosticsDelivered += 1
            if diagnosticsDelivered == 1 {
                waitCallsObservedDuringBatch1 = core.waitCalls
            }
        }
        session.onStateChange = { state in
            if state == .stopped { stoppedGate.signal() }
        }

        try session.start(
            rootURL: URL(fileURLWithPath: "/tmp/push-burst", isDirectory: true),
            workspaceFingerprint: nil
        )
        try await stoppedGate.wait(timeout: .seconds(2))

        #expect(diagnosticsDelivered == 2)
        // Strict demand-driven backpressure: only batch 1 was drained before
        // `@MainActor` finished handling batch 1.
        #expect(waitCallsObservedDuringBatch1 == 1)
        #expect(core.waitCalls == 3)
        try await core.destroyed.wait(timeout: .seconds(1))
        #expect(core.destroyedSessionIDs == ["session-wait-1"])
    }

    @Test
    func waitableCoreSurfacesNonCancellationWaitFailureToStateAndLogs() async throws {
        let core = FakeWaitableLanguageServerCore()
        let session = LanguageServerRuntimeSession(
            providerID: "go",
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["gopls"],
            environment: [:],
            core: core
        )
        defer { core.shutdown() }

        let readyGate = AsyncSignal()
        let failedGate = AsyncSignal()
        var recordedFailure: LanguageServerSessionFailure?
        var errorLogs: [String] = []

        session.onStateChange = { state in
            if state == .ready { readyGate.signal() }
            if case .failed(let failure) = state {
                recordedFailure = failure
                failedGate.signal()
            }
        }
        session.onLog = { level, message, detail, _ in
            if level == .error {
                errorLogs.append("\(message): \(detail ?? "")")
            }
        }

        try session.start(
            rootURL: URL(fileURLWithPath: "/tmp/push-fail", isDirectory: true),
            workspaceFingerprint: nil
        )
        core.enqueue(.events([LanguageServerRuntimeEvent(type: "stateChanged", state: "ready")]))
        try await readyGate.wait(timeout: .seconds(2))

        core.enqueue(.failed(LanguageServerRuntimeFailure(
            code: "unknown",
            message: "Language-server event wait lock was poisoned.",
            details: "poisoned"
        )))
        try await failedGate.wait(timeout: .seconds(2))

        #expect(recordedFailure?.code == "unknown")
        #expect(recordedFailure?.stage == "eventWait")
        #expect(recordedFailure?.message?.contains("poisoned") == true)
        #expect(errorLogs.contains { $0.contains("poisoned") })
        #expect(!session.isRunning)
        try await core.destroyed.wait(timeout: .seconds(1))
        #expect(core.destroyedSessionIDs == ["session-wait-1"])
    }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    func signal() {
        let pending: [CheckedContinuation<Void, Error>] = lock.withLock {
            guard !signaled else { return [] }
            signaled = true
            let all = Array(waiters.values)
            waiters.removeAll()
            return all
        }
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait(timeout: Duration) async throws {
        let alreadySignaled: Bool = lock.withLock { signaled }
        if alreadySignaled { return }
        let waiterID = UUID()
        let timeoutTask = Task {
            // test-stability: allow(swift-real-sleep) reason: this watchdog bounds a failed continuation wait while successful synchronization remains event-driven.
            try? await Task.sleep(for: timeout)
            let timedOut: CheckedContinuation<Void, Error>? = self.lock.withLock {
                self.waiters.removeValue(forKey: waiterID)
            }
            timedOut?.resume(throwing: CancellationError())
        }
        defer { timeoutTask.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            let resumeImmediately: Bool = lock.withLock {
                if signaled { return true }
                waiters[waiterID] = continuation
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }
}

@MainActor
private final class TestProcessRegistry: LanguageServerProcessRegistry {
    private(set) var pids: Set<Int32> = []

    func registerLanguageServerProcess(pid: Int32, moduleID: ModuleID) {
        pids.insert(pid)
    }

    func unregisterLanguageServerProcess(pid: Int32, moduleID: ModuleID) {
        pids.remove(pid)
    }
}

private final class FakeWaitableLanguageServerCore: WaitableLanguageServerRuntimeCore, @unchecked Sendable {
    let destroyed = AsyncSignal()
    let stopRequested = AsyncSignal()
    private let deferTerminal: Bool

    private let beforeDestroy: @Sendable (String) -> Void
    private var nextSessionNumber: Int32 = 0

    init(deferTerminal: Bool = false, beforeDestroy: @escaping @Sendable (String) -> Void = { _ in }) {
        self.deferTerminal = deferTerminal
        self.beforeDestroy = beforeDestroy
    }

    private let condition = NSCondition()
    private var queue: [LanguageServerWaitEventsOutcome] = []
    private var closed = false
    private var _pollCalls = 0
    private var _waitCalls = 0
    private var _destroyedSessionIDs: [String] = []
    private var _cancelledOperationIDs: [String] = []
    private var _lastRequestOperationID: String?
    private var nextOpNumber = 0

    var pollCalls: Int {
        condition.lock()
        defer { condition.unlock() }
        return _pollCalls
    }

    var waitCalls: Int {
        condition.lock()
        defer { condition.unlock() }
        return _waitCalls
    }

    var destroyedSessionIDs: [String] {
        condition.lock()
        defer { condition.unlock() }
        return _destroyedSessionIDs
    }

    var lastRequestOperationID: String? {
        condition.lock()
        defer { condition.unlock() }
        return _lastRequestOperationID
    }

    func enqueue(_ outcome: LanguageServerWaitEventsOutcome) {
        condition.lock()
        queue.append(outcome)
        condition.broadcast()
        condition.unlock()
    }

    func shutdown() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }

    func startLanguageServer(
        providerID _: String,
        executableURL _: URL,
        arguments _: [String],
        environment _: [String: String],
        rootURL _: URL,
        workingDirectoryURL _: URL,
        initializationOptions _: ToolingJSONValue?,
        runtimeExecutableURL _: URL?,
        jdtlsLaunchResources _: JDTLSLaunchResources?,
        cacheDirectoryURL _: URL?,
        workspaceFingerprint _: String?,
        initializeTimeout _: TimeInterval,
        requestTimeout _: TimeInterval,
        shutdownTimeout _: TimeInterval
    ) -> Result<LanguageServerRuntimeStart, LanguageServerRuntimeFailure> {
        condition.lock()
        defer { condition.unlock() }
        nextSessionNumber += 1
        return .success(LanguageServerRuntimeStart(
            sessionID: "session-wait-\(nextSessionNumber)", state: "initializing", processID: nextSessionNumber
        ))
    }

    func stopLanguageServer(sessionID _: String) {
        stopRequested.signal()
        guard !deferTerminal else { return }
        enqueue(.events([LanguageServerRuntimeEvent(type: "stateChanged", state: "stopped")]))
    }

    func syncLanguageServerDocument(
        sessionID _: String,
        fileURL _: URL,
        languageID _: String,
        text _: String
    ) -> Result<LanguageServerDocumentSync, LanguageServerRuntimeFailure> {
        .success(LanguageServerDocumentSync(documentVersion: 1, changed: true))
    }

    func closeLanguageServerDocument(sessionID _: String, fileURL _: URL) {}

    func requestLanguageServerOperation(
        sessionID _: String,
        operation _: LanguageServerOperation,
        fileURL _: URL?,
        virtualURI _: String?,
        position _: LanguageServerPosition?,
        newName _: String?,
        range _: LanguageServerRange?,
        diagnostics _: [LanguageServerDiagnostic],
        completionItem _: LanguageServerCompletionItem?,
        codeAction _: LanguageServerCodeAction?,
        command _: LanguageServerCommand?
    ) -> Result<LanguageServerRuntimeOperation, LanguageServerRuntimeFailure> {
        condition.lock()
        nextOpNumber += 1
        let id = "op-\(nextOpNumber)"
        _lastRequestOperationID = id
        condition.unlock()
        return .success(LanguageServerRuntimeOperation(operationID: id))
    }

    func cancelLanguageServerOperation(sessionID _: String, operationID _: String) {}

    func pollLanguageServerEvents(sessionID _: String) -> [LanguageServerRuntimeEvent] {
        condition.lock()
        _pollCalls += 1
        condition.unlock()
        return []
    }

    func waitLanguageServerEvents(
        sessionID _: String,
        timeoutMilliseconds: Int,
        operationID: String
    ) -> LanguageServerWaitEventsOutcome {
        condition.lock()
        defer { condition.unlock() }
        _waitCalls += 1
        let deadline = Date(timeIntervalSinceNow: Double(max(10, timeoutMilliseconds)) / 1000.0)
        while queue.isEmpty && !closed && !_cancelledOperationIDs.contains(operationID) {
            if !condition.wait(until: deadline) {
                return .events([])
            }
        }
        if !queue.isEmpty {
            return queue.removeFirst()
        }
        return closed ? .sessionEnded : .events([])
    }

    func cancelLanguageServerCoreOperation(operationID: String) {
        condition.lock()
        _cancelledOperationIDs.append(operationID)
        condition.broadcast()
        condition.unlock()
    }

    func destroyLanguageServer(sessionID: String) {
        beforeDestroy(sessionID)
        defer { destroyed.signal() }
        condition.lock()
        _destroyedSessionIDs.append(sessionID)
        condition.broadcast()
        condition.unlock()
    }
}
