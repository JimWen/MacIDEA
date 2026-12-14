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

/// Runs signed plugin sidecars via persistent `--serve` v2 NDJSON workers (for
/// `macidea-http-sidecar`) or one-shot `MacProcessRunner`, with live pre-spawn
/// `SecStaticCodeCheckValidity` and post-spawn `SecCodeCopyGuestWithAttributes`
/// (PID) zero-TOCTOU verification.
final class MacPluginSidecarService: PluginSidecarExecuting, PluginSidecarWorkerResetting, @unchecked Sendable {
    private static let persistentCapableSidecars: Set<String> = ["macidea-http-sidecar"]

    private let processRunner: any ProcessRunner
    private let resources: MacPluginPackageResourceService
    private let processRegistry: ManagedProcessRegistry?
    private let persistentServeEnabled: Bool
    private let idleTimeoutMilliseconds: Int
    private let onResetSnapshot: (@Sendable () -> Void)?
    private let stateLock = NSLock()
    private let drainLock = NSLock()
    private var resettingDepth: Int = 0
    private var resetGeneration: UInt64 = 0
    private var workersByKey: [String: MacPersistentSidecarWorker] = [:]
    private var operationToWorkerKey: [String: (workerKey: String, wireRequestID: String)] = [:]
    private var isShutDown = false

    init(
        processRunner: any ProcessRunner,
        resources: MacPluginPackageResourceService,
        processRegistry: ManagedProcessRegistry? = nil,
        persistentServeEnabled: Bool? = nil,
        idleTimeoutMilliseconds: Int = 60_000,
        onResetSnapshot: (@Sendable () -> Void)? = nil
    ) {
        self.processRunner = processRunner
        self.resources = resources
        self.processRegistry = processRegistry
        if let persistentServeEnabled {
            self.persistentServeEnabled = persistentServeEnabled
        } else {
            let envMode = ProcessInfo.processInfo.environment["MACIDEA_HTTP_SIDECAR_MODE"]?.lowercased()
            self.persistentServeEnabled = !(envMode == "oneshot" || envMode == "one_shot")
        }
        self.idleTimeoutMilliseconds = max(200, idleTimeoutMilliseconds)
        self.onResetSnapshot = onResetSnapshot
    }

    deinit {
        shutdown()
    }

    func shutdown() {
        drainWorkers(permanently: true)
    }

    func resetWorkers() async {
        stateLock.withLock {
            resettingDepth += 1
            resetGeneration += 1
        }
        defer { stateLock.withLock { resettingDepth -= 1 } }
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [self] in
                drainWorkers(permanently: false)
                continuation.resume()
            }
        }
    }

    private func drainWorkers(permanently: Bool) {
        // A second reset must wait for workers already removed by the first.
        // Keep process teardown outside stateLock so requests can cancel promptly.
        drainLock.lock()
        defer { drainLock.unlock() }
        let workers: [MacPersistentSidecarWorker] = stateLock.withLock {
            if permanently { isShutDown = true }
            let all = Array(workersByKey.values)
            workersByKey.removeAll()
            operationToWorkerKey.removeAll()
            return all
        }
        if !permanently { onResetSnapshot?() }
        for worker in workers {
            worker.shutdown()
        }
    }

    func shutdownAsync() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async { [self] in
                self.shutdown()
                continuation.resume()
            }
        }
    }

    func activeWorkerCount() -> Int {
        stateLock.withLock {
            workersByKey.values.filter(\.isSessionAlive).count
        }
    }

    func execute(_ request: PluginSidecarRequest) async throws -> PluginSidecarResponse {
        guard !Task.isCancelled else { throw PluginSidecarError.cancelled }
        // Resolution and JSON parsing can span an entire reset. One-shot requests
        // do not need a worker and remain available during a temporary reset.
        let requestGeneration: UInt64? = try stateLock.withLock {
            guard !isShutDown else { throw PluginSidecarError.cancelled }
            return resettingDepth == 0 ? resetGeneration : nil
        }
        guard let resolved = resources.resolveSidecarURL(
            named: request.executableName,
            for: request.pluginID
        ) else {
            throw PluginSidecarError.executableNotFound(
                pluginID: request.pluginID,
                executableName: request.executableName
            )
        }

        let eligibleForPersistent = persistentServeEnabled
            && request.pluginID == OfficialPluginCatalog.httpClientPluginID
            && Self.persistentCapableSidecars.contains(request.executableName)
            && request.arguments.isEmpty
            && request.workingDirectory == nil
            && request.environment == nil

        if eligibleForPersistent,
           let inputData = request.standardInput,
           let commandObj = try? JSONSerialization.jsonObject(with: inputData) {
            let workerKey = "\(request.pluginID.rawValue)::\(resolved.url.path)"
            guard let requestGeneration, let worker = workerFor(
                key: workerKey,
                generation: requestGeneration,
                pluginID: request.pluginID,
                executableURL: resolved.url,
                requiresCodeSignatureVerification: !resolved.isDevelopmentFallback
            ) else {
                throw PluginSidecarError.cancelled
            }
            if !worker.isInRestartBackoff {
                let wireRequestID = UUID().uuidString
                let operationID = request.operationID
                if let operationID {
                    try stateLock.withLock {
                        guard workersByKey[workerKey] === worker else { throw PluginSidecarError.cancelled }
                        operationToWorkerKey[operationID] = (workerKey: workerKey, wireRequestID: wireRequestID)
                    }
                }
                defer {
                    if let operationID {
                        stateLock.withLock {
                            if operationToWorkerKey[operationID]?.wireRequestID == wireRequestID {
                                operationToWorkerKey.removeValue(forKey: operationID)
                            }
                        }
                    }
                }
                do {
                    return try await withTaskCancellationHandler {
                        try await worker.execute(
                            requestID: wireRequestID,
                            commandObject: commandObj,
                            timeoutSeconds: request.timeoutSeconds
                        )
                    } onCancel: {
                        worker.cancel(requestID: wireRequestID)
                    }
                } catch let error as PluginSidecarError {
                    throw error
                } catch MacPersistentSidecarWorkerError.fallbackToOneShot {
                    // Worker entered bounded restart backoff; fall through to one-shot below.
                } catch {
                    throw error
                }
            }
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
        return try await executeOneShot(request: request, executableURL: resolved.url)
    }

    func cancel(operationID: String) {
        let target: (worker: MacPersistentSidecarWorker, wireRequestID: String)? = stateLock.withLock {
            guard let mapping = operationToWorkerKey[operationID],
                  let worker = workersByKey[mapping.workerKey] else { return nil }
            return (worker: worker, wireRequestID: mapping.wireRequestID)
        }
        if let target {
            target.worker.cancel(requestID: target.wireRequestID)
        }
        processRunner.cancel(operationID: operationID)
    }

    private func workerFor(
        key: String,
        generation: UInt64,
        pluginID: PluginID,
        executableURL: URL,
        requiresCodeSignatureVerification: Bool
    ) -> MacPersistentSidecarWorker? {
        stateLock.withLock {
            guard !isShutDown, resettingDepth == 0, generation == resetGeneration else { return nil }
            if let existing = workersByKey[key] {
                return existing
            }
            let worker = MacPersistentSidecarWorker(
                pluginID: pluginID,
                executableURL: executableURL,
                requiresCodeSignatureVerification: requiresCodeSignatureVerification,
                processRegistry: processRegistry,
                idleTimeoutMilliseconds: idleTimeoutMilliseconds
            )
            workersByKey[key] = worker
            return worker
        }
    }

    private func executeOneShot(
        request: PluginSidecarRequest,
        executableURL: URL
    ) async throws -> PluginSidecarResponse {
        let processRequest = ProcessRequest(
            operationID: request.operationID,
            executablePath: executableURL.path,
            arguments: request.arguments,
            workingDirectory: request.workingDirectory?.standardizedFileURL.path,
            environment: request.environment,
            standardInput: request.standardInput,
            timeoutMilliseconds: Int(request.timeoutSeconds * 1000)
        )
        let runner = processRunner
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<PluginSidecarResponse, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = runner.run(processRequest)
                    continuation.resume(returning: PluginSidecarResponse(
                        exitCode: result.exitCode,
                        standardOutput: Data(result.output.utf8),
                        standardError: Data()
                    ))
                }
            }
        } onCancel: {
            if let operationID = request.operationID {
                runner.cancel(operationID: operationID)
            }
        }
    }
}

private enum MacPersistentSidecarWorkerError: Error {
    case fallbackToOneShot
}

/// Manages one persistent `--serve` v2 NDJSON worker process for a plugin sidecar.
/// Blocking pipe I/O and process cleanup run exclusively on dedicated native
/// dispatch queues so Swift's cooperative executor is never blocked.
private final class MacPersistentSidecarWorker: @unchecked Sendable {
    private static let protocolVersion = 2
    private static let maxRequestLineBytes = 16 * 1024 * 1024
    private static let maxResponseLineBytes = MacProcessRunner.maxOutputBytes
    private static let crashWindowSeconds: Double = 5.0
    private static let maxCrashesInWindow = 3
    private static let restartBackoffSeconds: Double = 2.0

    private final class PendingRequest {
        let sessionGeneration: UInt64
        let continuation: CheckedContinuation<PluginSidecarResponse, Error>
        var timeoutTimer: DispatchSourceTimer?

        init(
            sessionGeneration: UInt64,
            continuation: CheckedContinuation<PluginSidecarResponse, Error>
        ) {
            self.sessionGeneration = sessionGeneration
            self.continuation = continuation
        }
    }

    private let pluginID: PluginID
    private let executableURL: URL
    private let requiresCodeSignatureVerification: Bool
    private let processRegistry: ManagedProcessRegistry?
    private let idleTimeoutMilliseconds: Int

    private let controlQueue = DispatchQueue(
        label: "dev.macidea.plugin-sidecar.control",
        qos: .userInitiated
    )
    private let readerQueue = DispatchQueue(
        label: "dev.macidea.plugin-sidecar.reader",
        qos: .userInitiated
    )
    private let stateLock = NSLock()
    private var session: MacPersistentNDJSONSession?
    private var sessionGeneration: UInt64 = 0
    private var pending: [String: PendingRequest] = [:]
    private var inFlightSubmissionIDs: Set<String> = []
    private var preCancelledRequestIDs: Set<String> = []
    private var recentCrashInstants: [ContinuousClock.Instant] = []
    private var backoffUntil: ContinuousClock.Instant?
    private var isShutDown = false

    init(
        pluginID: PluginID,
        executableURL: URL,
        requiresCodeSignatureVerification: Bool,
        processRegistry: ManagedProcessRegistry?,
        idleTimeoutMilliseconds: Int
    ) {
        self.pluginID = pluginID
        self.executableURL = executableURL
        self.requiresCodeSignatureVerification = requiresCodeSignatureVerification
        self.processRegistry = processRegistry
        self.idleTimeoutMilliseconds = idleTimeoutMilliseconds
    }

    var isSessionAlive: Bool {
        stateLock.withLock { session?.isAlive == true }
    }

    var isInRestartBackoff: Bool {
        stateLock.withLock {
            guard let backoffUntil else { return false }
            if ContinuousClock.now < backoffUntil {
                return true
            }
            self.backoffUntil = nil
            recentCrashInstants.removeAll()
            return false
        }
    }

    func execute(
        requestID: String,
        commandObject: Any,
        timeoutSeconds: TimeInterval
    ) async throws -> PluginSidecarResponse {
        let frameObj: [String: Any] = [
            "protocolVersion": Self.protocolVersion,
            "requestId": requestID,
            "kind": "request",
            "command": commandObject,
        ]
        let frameData = try JSONSerialization.data(withJSONObject: frameObj)
        if frameData.count > Self.maxRequestLineBytes {
            stateLock.withLock { _ = preCancelledRequestIDs.remove(requestID) }
            let errorPayload = #"{"protocolVersion":2,"requestId":"\#(requestID)","ok":false,"error":"Sidecar request exceeded maximum size of \#(Self.maxRequestLineBytes) bytes"}"#
            return PluginSidecarResponse(
                exitCode: 1,
                standardOutput: Data(errorPayload.utf8),
                standardError: Data()
            )
        }
        let timeoutMs = max(500, Int(timeoutSeconds * 1000))
        stateLock.withLock {
            _ = inFlightSubmissionIDs.insert(requestID)
        }
        defer {
            stateLock.withLock {
                inFlightSubmissionIDs.remove(requestID)
                preCancelledRequestIDs.remove(requestID)
            }
        }

        return try await withCheckedThrowingContinuation { continuation in
            controlQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: PluginSidecarError.cancelled)
                    return
                }
                let gateResult: Result<Bool, Error> = self.stateLock.withLock {
                    if self.isShutDown || self.preCancelledRequestIDs.remove(requestID) != nil {
                        return .failure(PluginSidecarError.cancelled)
                    }
                    if let backoffUntil = self.backoffUntil {
                        if ContinuousClock.now < backoffUntil {
                            return .failure(MacPersistentSidecarWorkerError.fallbackToOneShot)
                        }
                        self.backoffUntil = nil
                        self.recentCrashInstants.removeAll()
                    }
                    return .success(true)
                }
                if case let .failure(error) = gateResult {
                    continuation.resume(throwing: error)
                    return
                }

                let liveSession: MacPersistentNDJSONSession
                let activeGeneration: UInt64
                do {
                    let ensured = try self.ensureSessionOnControlQueue()
                    liveSession = ensured.session
                    activeGeneration = ensured.generation
                } catch {
                    self.stateLock.withLock { _ = self.preCancelledRequestIDs.remove(requestID) }
                    continuation.resume(throwing: error)
                    return
                }

                let entry = PendingRequest(
                    sessionGeneration: activeGeneration,
                    continuation: continuation
                )
                let timer = DispatchSource.makeTimerSource(queue: self.controlQueue)
                timer.schedule(deadline: .now() + .milliseconds(timeoutMs))
                timer.setEventHandler { [weak self] in
                    self?.handleTimeoutOnControlQueue(requestID: requestID, timeoutMs: timeoutMs)
                }
                entry.timeoutTimer = timer

                let inserted: Bool = self.stateLock.withLock {
                    guard !self.isShutDown,
                          self.preCancelledRequestIDs.remove(requestID) == nil else {
                        return false
                    }
                    self.pending[requestID] = entry
                    return true
                }
                guard inserted else {
                    timer.cancel()
                    continuation.resume(throwing: PluginSidecarError.cancelled)
                    return
                }
                timer.resume()

                do {
                    try liveSession.writeLine(frameData, timeoutMilliseconds: min(timeoutMs, 5_000))
                } catch {
                    if let removed = self.takePending(requestID: requestID) {
                        removed.timeoutTimer?.cancel()
                        self.handleSessionDropOnControlQueue(
                            liveSession,
                            generation: activeGeneration,
                            recordCrash: true
                        )
                        removed.continuation.resume(returning: PluginSidecarResponse(
                            exitCode: 1,
                            standardOutput: Data(),
                            standardError: Data("Persistent HTTP sidecar write failed".utf8)
                        ))
                    }
                }
            }
        }
    }

    func cancel(requestID: String) {
        // Record pre-submission cancellation ONLY for requests currently in flight
        // so late cancel/completion races can never grow `preCancelledRequestIDs` unboundedly.
        let removed: PendingRequest? = stateLock.withLock {
            if let existing = pending.removeValue(forKey: requestID) {
                return existing
            }
            if !isShutDown && inFlightSubmissionIDs.contains(requestID) {
                preCancelledRequestIDs.insert(requestID)
            }
            return nil
        }
        if let removed {
            removed.timeoutTimer?.cancel()
            removed.continuation.resume(throwing: PluginSidecarError.cancelled)
        }
        let targetGeneration = removed?.sessionGeneration
        controlQueue.async { [weak self] in
            guard let self else { return }
            let liveSession: MacPersistentNDJSONSession? = self.stateLock.withLock {
                guard let current = self.session, current.isAlive else { return nil }
                if let targetGeneration, self.sessionGeneration != targetGeneration {
                    return nil
                }
                return current
            }
            guard let liveSession else { return }
            let cancelFrame: [String: Any] = [
                "protocolVersion": Self.protocolVersion,
                "requestId": "cancel-\(UUID().uuidString)",
                "kind": "cancel",
                "targetRequestId": requestID,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: cancelFrame) {
                try? liveSession.writeLine(data, timeoutMilliseconds: 200)
            }
        }
    }

    func shutdown() {
        // Wake any blocked reader immediately and then serialize full teardown on controlQueue.
        let initialSession: MacPersistentNDJSONSession? = stateLock.withLock {
            isShutDown = true
            inFlightSubmissionIDs.removeAll()
            preCancelledRequestIDs.removeAll()
            return session
        }
        initialSession?.terminate()

        controlQueue.sync {
            let active = self.stateLock.withLock { () -> MacPersistentNDJSONSession? in
                let existing = self.session
                self.session = nil
                return existing
            }
            if let active {
                if active.isAlive {
                    let bye = Data("{\"protocolVersion\":2,\"requestId\":\"shutdown-\(UUID().uuidString)\",\"kind\":\"shutdown\"}".utf8)
                    try? active.writeLine(bye, timeoutMilliseconds: 150)
                }
                active.terminate()
            }
            let waiters = self.drainAllPending()
            for waiter in waiters {
                waiter.timeoutTimer?.cancel()
                waiter.continuation.resume(throwing: PluginSidecarError.cancelled)
            }
        }
    }

    private func ensureSessionOnControlQueue() throws -> (session: MacPersistentNDJSONSession, generation: UInt64) {
        let current: (session: MacPersistentNDJSONSession?, generation: UInt64) = stateLock.withLock {
            (session, sessionGeneration)
        }
        if let existing = current.session, existing.isAlive {
            return (existing, current.generation)
        }
        if let stale = current.session {
            // Drain every pending waiter bound to the dead generation BEFORE spawning a replacement.
            handleSessionDropOnControlQueue(stale, generation: current.generation, recordCrash: true)
        }
        if stateLock.withLock({ isShutDown }) {
            throw PluginSidecarError.cancelled
        }

        if requiresCodeSignatureVerification {
            do {
                try MacOfficialPluginSignatureVerifier.verifySidecarExecutable(at: executableURL)
            } catch {
                throw PluginSidecarError.invalidExecutablePath(
                    pluginID: pluginID,
                    executableName: executableURL.lastPathComponent
                )
            }
        }

        let expectedURL = executableURL
        let verifier: (@Sendable (pid_t) throws -> Void)?
        if requiresCodeSignatureVerification {
            verifier = { pid in
                try MacOfficialPluginSignatureVerifier.verifyLiveSidecarProcess(
                    pid: pid,
                    expectedExecutableURL: expectedURL
                )
            }
        } else {
            verifier = nil
        }
        let launched: MacPersistentNDJSONSession
        do {
            launched = try MacPersistentNDJSONSession(
                executableURL: executableURL,
                arguments: ["--serve"],
                processRegistry: processRegistry,
                moduleID: pluginID == OfficialPluginCatalog.httpClientPluginID
                    ? OfficialPluginCatalog.httpClientModuleManifest.id : ModuleID(pluginID.rawValue),
                postSpawnVerifier: verifier
            )
        } catch MacPersistentNDJSONSessionError.postSpawnVerificationFailed {
            throw PluginSidecarError.invalidExecutablePath(
                pluginID: pluginID,
                executableName: executableURL.lastPathComponent
            )
        } catch {
            recordCrash()
            throw error
        }

        let installedGeneration: UInt64? = stateLock.withLock {
            guard !isShutDown else { return nil }
            sessionGeneration &+= 1
            session = launched
            return sessionGeneration
        }
        guard let installedGeneration else {
            launched.terminate()
            throw PluginSidecarError.cancelled
        }

        startReaderLoop(for: launched, generation: installedGeneration)
        return (launched, installedGeneration)
    }

    private func startReaderLoop(for targetSession: MacPersistentNDJSONSession, generation: UInt64) {
        readerQueue.async { [weak self] in
            guard let self else {
                targetSession.terminate()
                return
            }
            var evictedIdle = false
            while true {
                do {
                    let lineData = try targetSession.readLine(
                        timeoutMilliseconds: self.idleTimeoutMilliseconds,
                        maxBytes: Self.maxResponseLineBytes
                    )
                    guard !lineData.isEmpty else { continue }
                    self.dispatchResponseLine(lineData)
                } catch MacPersistentNDJSONSessionError.timedOut {
                    let evicted = self.controlQueue.sync { () -> Bool in
                        let stillIdle = self.stateLock.withLock {
                            self.pending.isEmpty && self.session === targetSession
                        }
                        guard stillIdle else { return false }
                        let bye = Data("{\"protocolVersion\":2,\"requestId\":\"idle-shutdown\",\"kind\":\"shutdown\"}".utf8)
                        try? targetSession.writeLine(bye, timeoutMilliseconds: 150)
                        self.handleSessionDropOnControlQueue(
                            targetSession,
                            generation: generation,
                            recordCrash: false
                        )
                        return true
                    }
                    if evicted {
                        evictedIdle = true
                        break
                    }
                } catch {
                    break
                }
            }
            if !evictedIdle {
                self.controlQueue.async { [weak self] in
                    self?.handleSessionDropOnControlQueue(
                        targetSession,
                        generation: generation,
                        recordCrash: true
                    )
                }
            }
        }
    }

    private func dispatchResponseLine(_ lineData: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              (obj["protocolVersion"] as? Int) == Self.protocolVersion,
              let requestID = obj["requestId"] as? String else {
            return
        }
        guard let entry = takePending(requestID: requestID) else {
            return
        }
        entry.timeoutTimer?.cancel()
        let ok = (obj["ok"] as? Bool) ?? false
        entry.continuation.resume(returning: PluginSidecarResponse(
            exitCode: ok ? 0 : 1,
            standardOutput: lineData,
            standardError: Data()
        ))
    }

    private func handleTimeoutOnControlQueue(requestID: String, timeoutMs: Int) {
        guard let entry = takePending(requestID: requestID) else { return }
        entry.timeoutTimer?.cancel()
        let liveSession: MacPersistentNDJSONSession? = stateLock.withLock {
            guard let current = session, current.isAlive, sessionGeneration == entry.sessionGeneration else {
                return nil
            }
            return current
        }
        if let liveSession {
            let cancelFrame: [String: Any] = [
                "protocolVersion": Self.protocolVersion,
                "requestId": "timeout-cancel-\(UUID().uuidString)",
                "kind": "cancel",
                "targetRequestId": requestID,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: cancelFrame) {
                try? liveSession.writeLine(data, timeoutMilliseconds: 200)
            }
        }
        let errorPayload = #"{"ok":false,"error":"HTTP sidecar request timed out after \#(timeoutMs)ms"}"#
        entry.continuation.resume(returning: PluginSidecarResponse(
            exitCode: 124,
            standardOutput: Data(errorPayload.utf8),
            standardError: Data()
        ))
    }

    private func handleSessionDropOnControlQueue(
        _ droppedSession: MacPersistentNDJSONSession,
        generation: UInt64,
        recordCrash: Bool
    ) {
        let wasCurrent: Bool = stateLock.withLock {
            guard session === droppedSession else { return false }
            session = nil
            return true
        }
        droppedSession.terminate()
        if wasCurrent && recordCrash {
            self.recordCrash()
        }
        // Always drain waiters tied to `generation` even if a replacement session already launched.
        let waiters = drainPending(forGeneration: generation)
        for waiter in waiters {
            waiter.timeoutTimer?.cancel()
            waiter.continuation.resume(returning: PluginSidecarResponse(
                exitCode: 1,
                standardOutput: Data(),
                standardError: Data("Persistent HTTP sidecar terminated unexpectedly".utf8)
            ))
        }
    }

    private func drainPending(forGeneration generation: UInt64) -> [PendingRequest] {
        stateLock.withLock {
            let matchingKeys = pending.compactMap { key, value in
                value.sessionGeneration == generation ? key : nil
            }
            var drained: [PendingRequest] = []
            drained.reserveCapacity(matchingKeys.count)
            for key in matchingKeys {
                if let entry = pending.removeValue(forKey: key) {
                    drained.append(entry)
                }
            }
            return drained
        }
    }

    private func recordCrash() {
        let now = ContinuousClock.now
        stateLock.withLock {
            guard !isShutDown else { return }
            recentCrashInstants = recentCrashInstants.filter {
                $0.duration(to: now) < .seconds(Self.crashWindowSeconds)
            }
            recentCrashInstants.append(now)
            if recentCrashInstants.count >= Self.maxCrashesInWindow {
                backoffUntil = now.advanced(by: .seconds(Self.restartBackoffSeconds))
            }
        }
    }

    private func takePending(requestID: String) -> PendingRequest? {
        stateLock.withLock { pending.removeValue(forKey: requestID) }
    }

    private func drainAllPending() -> [PendingRequest] {
        stateLock.withLock {
            let all = Array(pending.values)
            pending.removeAll()
            return all
        }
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

private final class ScopedPluginSidecarService: PluginSidecarExecuting, PluginSidecarWorkerResetting, @unchecked Sendable {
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

    func resetWorkers() async {
        guard boundPluginID == OfficialPluginCatalog.httpClientPluginID else { return }
        await (target as? any PluginSidecarWorkerResetting)?.resetWorkers()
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
