import CryptoKit
import Foundation
import MacIDEACoreContracts

/// Persists AI Agent threads per workspace under Application Support using atomic writes.
final class MacAIAgentThreadStore: AIAgentThreadStoring, @unchecked Sendable {
    private let fileStorage: any FileStorage
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let errorHandler: @Sendable (String) -> Void
    private let lock = NSLock()
    private var _lastErrorMessage: String?

    var lastErrorMessage: String? {
        lock.withLock { _lastErrorMessage }
    }

    init(
        fileStorage: any FileStorage,
        errorHandler: @escaping @Sendable (String) -> Void = { message in
            NSLog("MacIDEA AI Agent thread store error: %@", message)
        }
    ) {
        self.fileStorage = fileStorage
        self.errorHandler = errorHandler
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func loadThreads(for workspacePath: String) -> [AIAgentThread] {
        let fileURL = storageURL(for: workspacePath)
        guard fileStorage.fileExists(at: fileURL) else {
            return []
        }
        let data: Data
        do {
            data = try fileStorage.readData(from: fileURL, options: [])
        } catch {
            recordError(
                "Failed to read AI Agent threads from '\(fileURL.lastPathComponent)': \(error.localizedDescription)"
            )
            return []
        }
        do {
            let decoded = try decoder.decode([AIAgentThread].self, from: data)
            clearLastError()
            return decoded
        } catch {
            recordError(
                "Failed to decode AI Agent threads from '\(fileURL.lastPathComponent)': \(error.localizedDescription)"
            )
            return []
        }
    }

    func saveThreads(_ threads: [AIAgentThread], for workspacePath: String) {
        let directory = baseDirectoryURL()
        let fileURL = storageURL(for: workspacePath)
        do {
            try fileStorage.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(threads)
            try fileStorage.writeData(data, to: fileURL, options: .atomic)
            clearLastError()
        } catch {
            // Preserve non-crashing fallback during an active turn while surfacing diagnostics.
            recordError(
                "Failed to save AI Agent threads to '\(fileURL.lastPathComponent)': \(error.localizedDescription)"
            )
        }
    }

    private func recordError(_ message: String) {
        lock.withLock { _lastErrorMessage = message }
        errorHandler(message)
    }

    private func clearLastError() {
        lock.withLock { _lastErrorMessage = nil }
    }

    private func baseDirectoryURL() -> URL {
        fileStorage.applicationSupportDirectory()
            .appendingPathComponent("MacIDEA", isDirectory: true)
            .appendingPathComponent("ai-agent", isDirectory: true)
    }

    private func storageURL(for workspacePath: String) -> URL {
        let normalized = URL(fileURLWithPath: workspacePath).standardizedFileURL.path
        let digest = SHA256.hash(data: Data(normalized.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return baseDirectoryURL().appendingPathComponent("threads-\(hex.prefix(24)).json")
    }
}
