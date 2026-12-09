import Darwin
import Foundation
import MacIDEAModuleAPI

enum MacPersistentNDJSONSessionError: Error, Equatable, Sendable {
    case launchFailed(String)
    case postSpawnVerificationFailed(String)
    case timedOut
    case closed
    case payloadTooLarge
    case writeFailed(String)
}

/// Manages a long-lived child process communicating via newline-delimited JSON
/// over stdin/stdout pipes.
///
/// Safety & lifecycle invariants:
/// - Launches in an atomic process group via `MacManagedProcess` (`posix_spawn`).
/// - Registers PID in `ManagedProcessRegistry` on launch and unregisters only
///   after asynchronous process-group teardown completes in `terminationHandler`.
/// - Sets `F_SETNOSIGPIPE` and `O_NONBLOCK` on pipe FDs so broken pipes or
///   stalled children can never terminate MacIDEA or block indefinitely.
/// - Drains `stderr` asynchronously into a bounded 64 KiB buffer so diagnostic
///   output never deadlocks the child.
/// - Uses an internal wake pipe so `terminate()` wakes blocked `poll()` calls
///   immediately without closing FDs under an in-flight read/write.
private final class OwnedProcessTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private let registry: ManagedProcessRegistry?
    private var token: UUID?

    init(registry: ManagedProcessRegistry?) {
        self.registry = registry
    }

    func register(pid: pid_t, category: ManagedProcessCategory, moduleID: ModuleID) {
        guard let registry else { return }
        let newToken = registry.registerOwnedProcess(pid: pid, category: category, moduleID: moduleID)
        lock.withLock { token = newToken }
    }

    func unregisterOnce() {
        let existing = lock.withLock { () -> UUID? in
            let current = token
            token = nil
            return current
        }
        if let existing {
            registry?.unregisterOwnedProcess(existing)
        }
    }
}

final class MacPersistentNDJSONSession: @unchecked Sendable {
    static let maxStderrBytes = 64 * 1024

    private let process: MacManagedProcess
    private let inputPipe: Pipe
    private let outputPipe: Pipe
    private let stderrPipe: Pipe
    private let wakePipe: Pipe
    private let tokenBox: OwnedProcessTokenBox
    private let moduleID: ModuleID

    private let stateLock = NSLock()
    private let writeLock = NSLock()
    private let readLock = NSLock()
    private var terminated = false
    private var handlesClosed = false
    private var readBuffer = Data()
    private var stderrBuffer = Data()

    init(
        executableURL: URL,
        arguments: [String],
        workingDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        processRegistry: ManagedProcessRegistry? = nil,
        moduleID: ModuleID,
        postSpawnVerifier: (@Sendable (pid_t) throws -> Void)? = nil
    ) throws {
        self.inputPipe = Pipe()
        self.outputPipe = Pipe()
        self.stderrPipe = Pipe()
        self.wakePipe = Pipe()
        let tokenBox = OwnedProcessTokenBox(registry: processRegistry)
        self.tokenBox = tokenBox
        self.moduleID = moduleID
        self.process = MacManagedProcess(
            executableURL: executableURL,
            arguments: arguments,
            currentDirectoryURL: workingDirectoryURL,
            environment: environment,
            standardInput: inputPipe.fileHandleForReading,
            standardOutput: outputPipe.fileHandleForWriting,
            standardError: stderrPipe.fileHandleForWriting
        )

        let stdinWriteFD = inputPipe.fileHandleForWriting.fileDescriptor
        let stdoutReadFD = outputPipe.fileHandleForReading.fileDescriptor
        let wakeReadFD = wakePipe.fileHandleForReading.fileDescriptor
        let wakeWriteFD = wakePipe.fileHandleForWriting.fileDescriptor

        _ = Darwin.fcntl(stdinWriteFD, F_SETNOSIGPIPE, 1)
        _ = Darwin.fcntl(wakeWriteFD, F_SETNOSIGPIPE, 1)
        Self.setNonBlocking(stdinWriteFD)
        Self.setNonBlocking(stdoutReadFD)
        Self.setNonBlocking(wakeReadFD)
        Self.setNonBlocking(wakeWriteFD)

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else { return }
            self.stateLock.withLock {
                if self.stderrBuffer.count < Self.maxStderrBytes {
                    let remaining = Self.maxStderrBytes - self.stderrBuffer.count
                    self.stderrBuffer.append(chunk.prefix(remaining))
                }
            }
        }

        // Capture `tokenBox` strongly so even if this session is deallocated while
        // asynchronous process-group cleanup is still running, the registry token
        // remains held until cleanup finishes and is always unregistered once done.
        let modID = moduleID
        process.terminationHandler = { [weak self, tokenBox] _ in
            tokenBox.unregisterOnce()
            self?.signalWakePipe()
        }

        var postSpawnError: Error?
        do {
            try process.run { launchedPID in
                tokenBox.register(pid: launchedPID, category: .service, moduleID: modID)
                if let postSpawnVerifier {
                    do {
                        try postSpawnVerifier(launchedPID)
                    } catch {
                        postSpawnError = error
                    }
                }
            }
        } catch {
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            tokenBox.unregisterOnce()
            closeChildPipeEnds()
            closeParentPipeEndsLocked()
            throw MacPersistentNDJSONSessionError.launchFailed(error.localizedDescription)
        }

        closeChildPipeEnds()

        if let postSpawnError {
            terminate()
            throw MacPersistentNDJSONSessionError.postSpawnVerificationFailed(postSpawnError.localizedDescription)
        }
    }

    deinit {
        terminate()
    }

    var processIdentifier: pid_t {
        process.processIdentifier
    }

    var isAlive: Bool {
        let isTerminated = stateLock.withLock { terminated }
        return !isTerminated && process.isRunning
    }

    var recentStderr: String {
        stateLock.withLock { String(decoding: stderrBuffer, as: UTF8.self) }
    }

    func writeLine(_ payload: Data, timeoutMilliseconds: Int) throws {
        var framed = Data()
        framed.reserveCapacity(payload.count + 1)
        framed.append(payload)
        framed.append(0x0A) // '\n'

        try writeLock.withLock {
            guard !isTerminatedOrClosed() else {
                throw MacPersistentNDJSONSessionError.closed
            }
            let writeFD = inputPipe.fileHandleForWriting.fileDescriptor
            let wakeFD = wakePipe.fileHandleForReading.fileDescriptor
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(max(1, timeoutMilliseconds)))

            var offset = 0
            try framed.withUnsafeBytes { rawBuffer in
                guard let basePtr = rawBuffer.baseAddress else { return }
                while offset < framed.count {
                    if isTerminatedOrClosed() {
                        throw MacPersistentNDJSONSessionError.closed
                    }
                    let remaining = framed.count - offset
                    let written = Darwin.write(writeFD, basePtr.advanced(by: offset), remaining)
                    if written > 0 {
                        offset += written
                        continue
                    }
                    if written < 0 {
                        let err = errno
                        if err == EINTR { continue }
                        if err == EPIPE || err == EBADF {
                            throw MacPersistentNDJSONSessionError.closed
                        }
                        if err != EAGAIN && err != EWOULDBLOCK {
                            throw MacPersistentNDJSONSessionError.writeFailed(String(cString: strerror(err)))
                        }
                    }

                    let waitMs = Self.remainingMilliseconds(until: deadline)
                    if waitMs <= 0 {
                        throw MacPersistentNDJSONSessionError.timedOut
                    }
                    var fds = [
                        pollfd(fd: writeFD, events: Int16(POLLOUT), revents: 0),
                        pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0),
                    ]
                    let ready = Darwin.poll(&fds, 2, Int32(min(waitMs, Int64(Int32.max))))
                    if ready < 0 {
                        if errno == EINTR { continue }
                        throw MacPersistentNDJSONSessionError.writeFailed(String(cString: strerror(errno)))
                    }
                    if ready == 0 {
                        throw MacPersistentNDJSONSessionError.timedOut
                    }
                    if (fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 || isTerminatedOrClosed() {
                        throw MacPersistentNDJSONSessionError.closed
                    }
                    if (fds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                        throw MacPersistentNDJSONSessionError.closed
                    }
                }
            }
        }
    }

    func readLine(timeoutMilliseconds: Int, maxBytes: Int = 32 * 1024 * 1024) throws -> Data {
        try readLock.withLock {
            if let existing = try popLineFromBuffer(maxBytes: maxBytes) {
                return existing
            }
            guard !isTerminatedOrClosed() else {
                throw MacPersistentNDJSONSessionError.closed
            }

            let readFD = outputPipe.fileHandleForReading.fileDescriptor
            let wakeFD = wakePipe.fileHandleForReading.fileDescriptor
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(max(1, timeoutMilliseconds)))
            var chunk = [UInt8](repeating: 0, count: 16_384)

            while true {
                if isTerminatedOrClosed() {
                    throw MacPersistentNDJSONSessionError.closed
                }
                let waitMs = Self.remainingMilliseconds(until: deadline)
                if waitMs <= 0 {
                    throw MacPersistentNDJSONSessionError.timedOut
                }
                var fds = [
                    pollfd(fd: readFD, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0),
                ]
                let ready = Darwin.poll(&fds, 2, Int32(min(waitMs, Int64(Int32.max))))
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw MacPersistentNDJSONSessionError.closed
                }
                if ready == 0 {
                    throw MacPersistentNDJSONSessionError.timedOut
                }
                if (fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 || isTerminatedOrClosed() {
                    throw MacPersistentNDJSONSessionError.closed
                }
                if (fds[0].revents & Int16(POLLNVAL)) != 0 {
                    throw MacPersistentNDJSONSessionError.closed
                }

                // Drain all currently available bytes before checking line boundaries.
                var reachedEOF = false
                while true {
                    let count = chunk.withUnsafeMutableBytes { buf in
                        Darwin.read(readFD, buf.baseAddress!, buf.count)
                    }
                    if count > 0 {
                        readBuffer.append(contentsOf: chunk[0..<count])
                        if let line = try popLineFromBuffer(maxBytes: maxBytes) {
                            return line
                        }
                        if readBuffer.count > maxBytes {
                            readBuffer.removeAll(keepingCapacity: false)
                            throw MacPersistentNDJSONSessionError.payloadTooLarge
                        }
                        continue
                    }
                    if count == 0 {
                        reachedEOF = true
                        break
                    }
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { break }
                    reachedEOF = true
                    break
                }

                if let line = try popLineFromBuffer(maxBytes: maxBytes) {
                    return line
                }
                if reachedEOF {
                    if !readBuffer.isEmpty {
                        let tail = readBuffer
                        readBuffer.removeAll(keepingCapacity: false)
                        return Self.stripTrailingCR(tail)
                    }
                    throw MacPersistentNDJSONSessionError.closed
                }
            }
        }
    }

    func terminate() {
        let shouldTerminate = stateLock.withLock { () -> Bool in
            guard !terminated else { return false }
            terminated = true
            return true
        }
        if shouldTerminate {
            signalWakePipe()
            if process.isRunning || process.hasOwnedProcesses {
                process.terminateAndWait(gracePeriod: 0.2, forcedTerminationTimeout: 1.0)
            }
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            writeLock.withLock {
                readLock.withLock {
                    closeParentPipeEndsLocked()
                }
            }
            // If the process already finished cleanup synchronously, unregister now;
            // otherwise `terminationHandler` strongly retains `tokenBox` and will
            // unregister once asynchronous process-group cleanup completes.
            if !process.hasOwnedProcesses {
                tokenBox.unregisterOnce()
            }
        }
    }

    private func isTerminatedOrClosed() -> Bool {
        stateLock.withLock { terminated || handlesClosed }
    }

    private func popLineFromBuffer(maxBytes: Int) throws -> Data? {
        guard let newlineIndex = readBuffer.firstIndex(of: 0x0A) else {
            if readBuffer.count > maxBytes {
                readBuffer.removeAll(keepingCapacity: false)
                throw MacPersistentNDJSONSessionError.payloadTooLarge
            }
            return nil
        }
        let lineLength = newlineIndex - readBuffer.startIndex
        if lineLength > maxBytes {
            readBuffer.removeAll(keepingCapacity: false)
            throw MacPersistentNDJSONSessionError.payloadTooLarge
        }
        let line = Data(readBuffer[readBuffer.startIndex..<newlineIndex])
        let nextStart = readBuffer.index(after: newlineIndex)
        readBuffer.removeSubrange(readBuffer.startIndex..<nextStart)
        return Self.stripTrailingCR(line)
    }

    private static func stripTrailingCR(_ data: Data) -> Data {
        if data.last == 0x0D {
            return data.dropLast()
        }
        return data
    }

    private func signalWakePipe() {
        stateLock.withLock {
            guard !handlesClosed else { return }
            var byte: UInt8 = 1
            // wakeWriteFD is O_NONBLOCK + F_SETNOSIGPIPE so writing 1 byte never blocks,
            // and holding stateLock guarantees wakePipe cannot be closed/reused mid-write.
            _ = Darwin.write(wakePipe.fileHandleForWriting.fileDescriptor, &byte, 1)
        }
    }

    private func closeChildPipeEnds() {
        try? inputPipe.fileHandleForReading.close()
        try? outputPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()
    }

    private func closeParentPipeEndsLocked() {
        let shouldClose = stateLock.withLock { () -> Bool in
            guard !handlesClosed else { return false }
            handlesClosed = true
            try? wakePipe.fileHandleForWriting.close()
            try? wakePipe.fileHandleForReading.close()
            return true
        }
        guard shouldClose else { return }
        try? inputPipe.fileHandleForWriting.close()
        try? outputPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()
        readBuffer.removeAll(keepingCapacity: false)
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = Darwin.fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func remainingMilliseconds(until deadline: ContinuousClock.Instant) -> Int64 {
        let remaining = ContinuousClock.now.duration(to: deadline)
        let components = remaining.components
        let ms = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
        return ms
    }
}
