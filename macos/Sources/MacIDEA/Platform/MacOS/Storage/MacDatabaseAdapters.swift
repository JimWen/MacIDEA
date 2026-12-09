import Foundation
import MacIDEADatabaseModule
import MacIDEAModuleAPI

final class MacDatabasePersistentSession: DatabasePersistentSession, @unchecked Sendable {
    private let session: MacPersistentNDJSONSession

    init(session: MacPersistentNDJSONSession) {
        self.session = session
    }

    var isAlive: Bool { session.isAlive }

    func writeLine(_ payload: Data, timeoutMilliseconds: Int) throws {
        do {
            try session.writeLine(payload, timeoutMilliseconds: timeoutMilliseconds)
        } catch let error as MacPersistentNDJSONSessionError {
            throw Self.mapError(error)
        }
    }

    func readLine(timeoutMilliseconds: Int, maxBytes: Int) throws -> Data {
        do {
            return try session.readLine(timeoutMilliseconds: timeoutMilliseconds, maxBytes: maxBytes)
        } catch let error as MacPersistentNDJSONSessionError {
            throw Self.mapError(error)
        }
    }

    func terminate() {
        session.terminate()
    }

    private static func mapError(_ error: MacPersistentNDJSONSessionError) -> DatabasePersistentSessionError {
        switch error {
        case let .launchFailed(msg), let .postSpawnVerificationFailed(msg):
            return .launchFailed(msg)
        case .timedOut:
            return .timedOut
        case .closed:
            return .closed
        case .payloadTooLarge:
            return .payloadTooLarge
        case let .writeFailed(msg):
            return .writeFailed(msg)
        }
    }
}

final class MacDatabaseProcessRunner: DatabaseProcessRunning, @unchecked Sendable {
    private let runner: MacProcessRunner
    private let processRegistry: ManagedProcessRegistry?

    init(runner: MacProcessRunner, processRegistry: ManagedProcessRegistry? = nil) {
        self.runner = runner
        self.processRegistry = processRegistry
    }

    func runDatabaseProcess(_ request: DatabaseProcessRequest) -> DatabaseProcessResult {
        runner.runDatabaseProcess(request)
    }

    func startPersistentDatabaseSession(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?
    ) throws -> (any DatabasePersistentSession)? {
        do {
            let session = try MacPersistentNDJSONSession(
                executableURL: URL(fileURLWithPath: executablePath),
                arguments: arguments,
                environment: environment,
                processRegistry: processRegistry,
                moduleID: .database
            )
            return MacDatabasePersistentSession(session: session)
        } catch let error as MacPersistentNDJSONSessionError {
            switch error {
            case let .launchFailed(msg), let .postSpawnVerificationFailed(msg):
                throw DatabasePersistentSessionError.launchFailed(msg)
            case .timedOut:
                throw DatabasePersistentSessionError.timedOut
            case .closed:
                throw DatabasePersistentSessionError.closed
            case .payloadTooLarge:
                throw DatabasePersistentSessionError.payloadTooLarge
            case let .writeFailed(msg):
                throw DatabasePersistentSessionError.writeFailed(msg)
            }
        }
    }
}

extension MacProcessRunner: DatabaseProcessRunning {
    func runDatabaseProcess(_ request: DatabaseProcessRequest) -> DatabaseProcessResult {
        let result = run(ProcessRequest(
            executablePath: request.executablePath,
            environment: request.environment,
            standardInput: request.standardInput,
            timeoutMilliseconds: request.timeoutMilliseconds
        ))
        return DatabaseProcessResult(output: result.output, exitCode: result.exitCode)
    }

    func startPersistentDatabaseSession(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?
    ) throws -> (any DatabasePersistentSession)? {
        try MacDatabaseProcessRunner(runner: self, processRegistry: nil)
            .startPersistentDatabaseSession(
                executablePath: executablePath,
                arguments: arguments,
                environment: environment
            )
    }
}

extension MacKeychainSecureStore: DatabaseSecureStore {}

struct MacDatabasePreferenceStore: DatabasePreferenceStore, @unchecked Sendable {
    let store: any KeyValueStore
    func data(forKey key: String) -> Data? { store.data(forKey: key) }
    func set(_ value: Any?, forKey key: String) { store.set(value, forKey: key) }
}

extension MacFileStorage: DatabaseFileStorage {
    func readData(from url: URL) throws -> Data { try readData(from: url, options: []) }
}
