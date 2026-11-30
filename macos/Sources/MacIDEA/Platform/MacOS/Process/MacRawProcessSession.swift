import Darwin
import Foundation
import MacIDEAModuleAPI

final class MacRawProcessSession: RawProcessSession, @unchecked Sendable {
    private static let forcedTerminationDelay: Duration = .milliseconds(200)

    private let lock = NSRecursiveLock()
    private var _onOutput: (@Sendable (Data) -> Void)?
    private var _onError: (@Sendable (Data) -> Void)?
    private var _onTermination: (@Sendable (Int32) -> Void)?
    private var _onStateChange: (@Sendable (ProcessLifecycleEvent) -> Void)?

    var isRunning: Bool {
        lock.withLock { process?.isRunning == true }
    }
    var onOutput: (@Sendable (Data) -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }
    var onError: (@Sendable (Data) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }
    var onTermination: (@Sendable (Int32) -> Void)? {
        get { lock.withLock { _onTermination } }
        set { lock.withLock { _onTermination = newValue } }
    }
    var onStateChange: (@Sendable (ProcessLifecycleEvent) -> Void)? {
        get { lock.withLock { _onStateChange } }
        set { lock.withLock { _onStateChange = newValue } }
    }

    private let processRegistry: ManagedProcessRegistry?
    private let ownerModuleID: ModuleID?
    private var registryToken: UUID?
    private var process: MacManagedProcess?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var errorPipe: Pipe?
    private var timeoutTask: Task<Void, Never>?
    private var activeOperationID: String?
    // A stop followed immediately by a new start can leave the old
    // termination callback queued on the process-source queue. Keep a
    // generation token so that callback cannot clear or report the new run.
    private var processGeneration = UUID()

    init(
        processRegistry: ManagedProcessRegistry? = nil,
        ownerModuleID: ModuleID? = nil
    ) {
        self.processRegistry = processRegistry
        self.ownerModuleID = ownerModuleID
    }

    func start(_ request: ProcessRequest) throws {
        stop()
        let currentGeneration = UUID()
        let stateCallback = lock.withLock { () -> (@Sendable (ProcessLifecycleEvent) -> Void)? in
            processGeneration = currentGeneration
            activeOperationID = request.operationID
            return _onStateChange
        }
        stateCallback?(ProcessLifecycleEvent(
            operationID: request.operationID,
            state: .starting,
            exitCode: nil,
            message: nil
        ))

        let inputPipe = (request.standardInput != nil || request.keepsStandardInputOpen)
            ? Pipe()
            : nil
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        let process = MacManagedProcess(
            executableURL: URL(fileURLWithPath: request.executablePath),
            arguments: request.arguments,
            currentDirectoryURL: request.workingDirectory.map(URL.init(fileURLWithPath:)),
            environment: request.environment,
            standardInput: inputPipe?.fileHandleForReading ?? FileHandle.nullDevice,
            standardOutput: outputPipe.fileHandleForWriting,
            standardError: errorPipe.fileHandleForWriting
        )
        if let inputPipe {
            // A timed-out child can close stdin while a write is in flight.
            // Convert SIGPIPE into a write error instead of terminating MacIDEA.
            _ = Darwin.fcntl(
                inputPipe.fileHandleForWriting.fileDescriptor,
                F_SETNOSIGPIPE,
                1
            )
        }

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self, let process else { return }
            let callback: (@Sendable (Data) -> Void)? = self.lock.withLock {
                guard self.process === process else { return nil }
                return self._onOutput
            }
            callback?(data)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self, let process else { return }
            let callback: (@Sendable (Data) -> Void)? = self.lock.withLock {
                guard self.process === process else { return nil }
                return self._onError
            }
            callback?(data)
        }
        process.terminationHandler = { [weak self] terminatedProcess in
            guard let self else { return }
            let callbacks: (
                state: (@Sendable (ProcessLifecycleEvent) -> Void)?,
                term: (@Sendable (Int32) -> Void)?,
                token: UUID?
            )? = self.lock.withLock {
                guard self.process === terminatedProcess,
                      self.processGeneration == currentGeneration else { return nil }
                let token = self.registryToken
                self.registryToken = nil
                self.outputPipe?.fileHandleForReading.readabilityHandler = nil
                self.errorPipe?.fileHandleForReading.readabilityHandler = nil
                self.process = nil
                self.inputPipe = nil
                self.outputPipe = nil
                self.errorPipe = nil
                self.timeoutTask?.cancel()
                self.timeoutTask = nil
                self.activeOperationID = nil
                return (self._onStateChange, self._onTermination, token)
            }
            guard let callbacks else { return }
            if let token = callbacks.token {
                self.processRegistry?.unregisterOwnedProcess(token)
            }
            callbacks.state?(ProcessLifecycleEvent(
                operationID: request.operationID,
                state: .finished,
                exitCode: terminatedProcess.terminationStatus,
                message: nil
            ))
            callbacks.term?(terminatedProcess.terminationStatus)
        }

        lock.withLock {
            self.process = process
            self.inputPipe = inputPipe
            self.outputPipe = outputPipe
            self.errorPipe = errorPipe
        }
        do {
            try process.run()
            if let processRegistry, process.processIdentifier > 0 {
                let token = processRegistry.registerOwnedProcess(
                    pid: process.processIdentifier,
                    category: .service,
                    moduleID: ownerModuleID ?? .debug
                )
                let shouldUnregisterImmediately: Bool = lock.withLock {
                    guard self.process === process, self.processGeneration == currentGeneration else {
                        return true
                    }
                    self.registryToken = token
                    return false
                }
                if shouldUnregisterImmediately {
                    processRegistry.unregisterOwnedProcess(token)
                }
            }
            try? inputPipe?.fileHandleForReading.close()
            try? outputPipe.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()
        } catch {
            let failCallback: (@Sendable (ProcessLifecycleEvent) -> Void)? = lock.withLock {
                closePipesLocked()
                self.process = nil
                self.activeOperationID = nil
                return self._onStateChange
            }
            failCallback?(ProcessLifecycleEvent(
                operationID: request.operationID,
                state: .failed,
                exitCode: nil,
                message: error.localizedDescription
            ))
            throw error
        }
        scheduleTimeout(request.timeoutMilliseconds, for: process, operationID: request.operationID)
        if let input = request.standardInput, let inputPipe {
            try inputPipe.fileHandleForWriting.write(contentsOf: input)
            if !request.keepsStandardInputOpen {
                try inputPipe.fileHandleForWriting.close()
            }
        }
        let runningCallback = lock.withLock { _onStateChange }
        runningCallback?(ProcessLifecycleEvent(
            operationID: request.operationID,
            state: .running,
            exitCode: nil,
            message: nil
        ))
    }

    func send(_ input: Data) throws {
        let pipe: Pipe = try lock.withLock {
            guard process?.isRunning == true else {
                throw RawProcessSessionError.notRunning
            }
            guard let inputPipe else {
                throw RawProcessSessionError.standardInputUnavailable
            }
            return inputPipe
        }
        try pipe.fileHandleForWriting.write(contentsOf: input)
    }

    func stop() {
        let snapshot: (
            process: MacManagedProcess?,
            operationID: String?,
            stateCallback: (@Sendable (ProcessLifecycleEvent) -> Void)?,
            token: UUID?
        ) = lock.withLock {
            timeoutTask?.cancel()
            timeoutTask = nil
            outputPipe?.fileHandleForReading.readabilityHandler = nil
            errorPipe?.fileHandleForReading.readabilityHandler = nil
            let activeProcess = process
            let operationID = activeOperationID
            let token = registryToken
            registryToken = nil
            closePipesLocked()
            process = nil
            activeOperationID = nil
            // Invalidate callbacks that may still be queued for the stopped run.
            processGeneration = UUID()
            return (activeProcess, operationID, _onStateChange, token)
        }
        if let activeProcess = snapshot.process, activeProcess.isRunning {
            snapshot.stateCallback?(ProcessLifecycleEvent(
                operationID: snapshot.operationID,
                state: .stopping,
                exitCode: nil,
                message: "Process stopped"
            ))
            let cleanupTask = activeProcess.terminate()
            if let token = snapshot.token {
                if let cleanupTask {
                    // Keep the process registered until asynchronous SIGTERM/SIGKILL
                    // cleanup finishes so teardown can still discover and reap it.
                    let registry = processRegistry
                    Task {
                        _ = await cleanupTask.value
                        registry?.unregisterOwnedProcess(token)
                    }
                } else {
                    processRegistry?.unregisterOwnedProcess(token)
                }
            }
        } else if let token = snapshot.token {
            processRegistry?.unregisterOwnedProcess(token)
        }
    }

    func stopAndWait() async -> Bool {
        let snapshot: (
            process: MacManagedProcess?,
            operationID: String?,
            stateCallback: (@Sendable (ProcessLifecycleEvent) -> Void)?,
            token: UUID?
        ) = lock.withLock {
            timeoutTask?.cancel()
            timeoutTask = nil
            outputPipe?.fileHandleForReading.readabilityHandler = nil
            errorPipe?.fileHandleForReading.readabilityHandler = nil
            let activeProcess = process
            let operationID = activeOperationID
            let token = registryToken
            registryToken = nil
            closePipesLocked()
            process = nil
            activeOperationID = nil
            processGeneration = UUID()
            return (activeProcess, operationID, _onStateChange, token)
        }
        guard let activeProcess = snapshot.process, activeProcess.isRunning else {
            if let token = snapshot.token {
                processRegistry?.unregisterOwnedProcess(token)
            }
            return true
        }
        snapshot.stateCallback?(ProcessLifecycleEvent(
            operationID: snapshot.operationID,
            state: .stopping,
            exitCode: nil,
            message: "Process stopped"
        ))
        let exited = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let terminated = activeProcess.terminateAndWait(
                    gracePeriod: 0.2,
                    forcedTerminationTimeout: 1.0
                )
                continuation.resume(returning: terminated)
            }
        }
        if let token = snapshot.token {
            processRegistry?.unregisterOwnedProcess(token)
        }
        return exited
    }

    private func closePipesLocked() {
        try? inputPipe?.fileHandleForReading.close()
        try? inputPipe?.fileHandleForWriting.close()
        try? outputPipe?.fileHandleForReading.close()
        try? outputPipe?.fileHandleForWriting.close()
        try? errorPipe?.fileHandleForReading.close()
        try? errorPipe?.fileHandleForWriting.close()
        inputPipe = nil
        outputPipe = nil
        errorPipe = nil
    }

    private func scheduleTimeout(
        _ milliseconds: Int?,
        for process: MacManagedProcess,
        operationID: String?
    ) {
        guard let milliseconds, milliseconds > 0 else { return }
        let task = Task { [weak self, weak process] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled,
                  let self,
                  let process else { return }
            let stateCallback: (@Sendable (ProcessLifecycleEvent) -> Void)? = self.lock.withLock {
                guard self.process === process, process.isRunning else { return nil }
                return self._onStateChange
            }
            guard self.lock.withLock({ self.process === process && process.isRunning }) else { return }
            stateCallback?(ProcessLifecycleEvent(
                operationID: operationID,
                state: .stopping,
                exitCode: nil,
                message: "Process timed out"
            ))
            _ = process.terminate(gracePeriod: Self.forcedTerminationDelay)
        }
        lock.withLock {
            if self.process === process {
                timeoutTask = task
            } else {
                task.cancel()
            }
        }
    }
}
