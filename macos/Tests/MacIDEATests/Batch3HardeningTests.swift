import Foundation
import MacIDEAAIAgentModule
import MacIDEACoreContracts
import MacIDEAModuleAPI
import Testing
@testable import MacIDEA

@Suite("Batch 3 Hardening", .serialized)
struct Batch3HardeningTests {
    // MARK: - MacStreamingProcess (P1 + P2)

    @Test
    func streamingProcessRetainsRegistryTokenUntilTerminationCompletes() async throws {
        let registry = ManagedProcessRegistry()
        let session = MacStreamingProcess(
            processRegistry: registry,
            category: .service,
            moduleID: .execution
        )
        let readyGate = TestGate()
        let stateRecorder = ThreadSafeFlagBox()

        session.onOutput = { chunk in
            if chunk.contains("READY") {
                readyGate.open()
            }
        }
        session.onStateChange = { event in
            if event.state == .stopping {
                // Inside stopProcessGroup() after terminate() has started, the PID
                // must STILL remain registered until termination actually finishes.
                stateRecorder.record(!registry.processIDs(for: .execution).isEmpty)
            }
        }

        try session.start(ProcessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "trap '' TERM; echo READY; while read _; do :; done"],
            keepsStandardInputOpen: true
        ))
        let ready = await readyGate.waitUntilOpen(timeout: .seconds(2))
        #expect(ready)
        #expect(!registry.processIDs(for: .execution).isEmpty)

        let stopped = await session.stopAndWait()
        #expect(stopped)
        #expect(stateRecorder.sawTrue)
        #expect(registry.processIDs(for: .execution).isEmpty)
    }

    @Test
    func streamingProcessSendThrowsBeforeStartWithoutStdinAndAfterTeardown() async throws {
        let session = MacStreamingProcess()

        #expect(throws: MacStreamingProcessError.notRunning) {
            try session.send(Data("before-start\n".utf8))
        }

        // Running without an open stdin pipe must reject writes explicitly.
        let noStdinReady = TestGate()
        session.onOutput = { chunk in
            if chunk.contains("NO_STDIN") {
                noStdinReady.open()
            }
        }
        try session.start(ProcessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo NO_STDIN; sleep 5"],
            keepsStandardInputOpen: false
        ))
        #expect(await noStdinReady.waitUntilOpen(timeout: .seconds(2)))
        #expect(throws: MacStreamingProcessError.standardInputUnavailable) {
            try session.send(Data("blocked\n".utf8))
        }
        #expect(await session.stopAndWait())

        // Running with stdin open allows writes while alive and throws after teardown.
        let echoGate = TestGate()
        session.onOutput = { chunk in
            if chunk.contains("ping") {
                echoGate.open()
            }
        }
        try session.start(ProcessRequest(
            executablePath: "/bin/cat",
            keepsStandardInputOpen: true
        ))
        try session.send(Data("ping\n".utf8))
        #expect(await echoGate.waitUntilOpen(timeout: .seconds(2)))
        #expect(await session.stopAndWait())

        #expect(throws: MacStreamingProcessError.notRunning) {
            try session.send(Data("after-stop\n".utf8))
        }
    }

    // MARK: - MacPlainHTTPResponseParser (P1)

    @Test
    func plainHTTPParserRejectsOversizedContentLengthAndHeadersImmediately() throws {
        // Oversized Content-Length must fail immediately on the header packet with zero body bytes.
        var lengthParser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 1024)
        let oversizedHeader = Data("HTTP/1.1 200 OK\r\nContent-Length: 4096\r\n\r\n".utf8)
        #expect(throws: AIHTTPTransportError.responseTooLarge) {
            _ = try lengthParser.append(oversizedHeader, isComplete: false)
        }

        // Unterminated headers exceeding maxHeaderBytes must fail immediately.
        var headerParser = MacPlainHTTPResponseParser(maxHeaderBytes: 32, maxBodyBytes: 1024)
        let hugeHeaderChunk = Data(("HTTP/1.1 200 OK\r\nX-Pad: " + String(repeating: "a", count: 64)).utf8)
        #expect(throws: AIHTTPTransportError.responseTooLarge) {
            _ = try headerParser.append(hugeHeaderChunk, isComplete: false)
        }

        // Negative or conflicting Content-Length headers must fail as malformed.
        var negativeParser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 1024)
        #expect(throws: AIHTTPTransportError.malformedResponse) {
            _ = try negativeParser.append(
                Data("HTTP/1.1 200 OK\r\nContent-Length: -5\r\n\r\n".utf8),
                isComplete: false
            )
        }
        var duplicateParser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 1024)
        #expect(throws: AIHTTPTransportError.malformedResponse) {
            _ = try duplicateParser.append(
                Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 9\r\n\r\n".utf8),
                isComplete: false
            )
        }
    }

    @Test
    func plainHTTPParserDecodesChunkedStreamIncrementallyAndEnforcesBodyCap() throws {
        let raw = Data(
            (
                "HTTP/1.1 200 OK\r\n" +
                "Transfer-Encoding: chunked\r\n" +
                "\r\n" +
                "5;ext=1\r\n" +
                "Hello\r\n" +
                "7\r\n" +
                ", world\r\n" +
                "0\r\n" +
                "X-Trailer: ok\r\n" +
                "\r\n"
            ).utf8
        )

        // Feed one byte per call to stress every split boundary incrementally.
        var parser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 64)
        var parsed: AIHTTPResponse?
        for index in raw.indices {
            let singleByte = Data([raw[index]])
            let result = try parser.append(singleByte, isComplete: index == raw.index(before: raw.endIndex))
            if let result {
                parsed = result
                break
            }
        }
        let response = try #require(parsed)
        #expect(response.statusCode == 200)
        #expect(String(decoding: response.body, as: UTF8.self) == "Hello, world")

        // Chunk declaring more bytes than maxBodyBytes must fail immediately on the size line.
        var capParser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 8)
        #expect(throws: AIHTTPTransportError.responseTooLarge) {
            _ = try capParser.append(
                Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10\r\n".utf8),
                isComplete: false
            )
        }

        // Close-delimited responses must also enforce maxBodyBytes incrementally.
        var closeParser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 5)
        #expect(try closeParser.append(Data("HTTP/1.1 200 OK\r\n\r\nabc".utf8), isComplete: false) == nil)
        #expect(throws: AIHTTPTransportError.responseTooLarge) {
            _ = try closeParser.append(Data("def".utf8), isComplete: false)
        }

        // Truncated Content-Length on EOF must reject as invalidResponse.
        var truncatedParser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 64)
        #expect(throws: AIHTTPTransportError.invalidResponse) {
            _ = try truncatedParser.append(
                Data("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc".utf8),
                isComplete: true
            )
        }

        // Headers and chunk-size lines that exactly equal maxHeaderBytes must succeed
        // even when their CRLF terminator is split across network packets.
        let exactHeader = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked"
        let exactChunkLine = "5;" + String(repeating: "x", count: exactHeader.utf8.count - 2)
        var exactLimitParser = MacPlainHTTPResponseParser(
            maxHeaderBytes: exactHeader.utf8.count,
            maxBodyBytes: 64
        )
        #expect(try exactLimitParser.append(Data((exactHeader + "\r\n\r").utf8), isComplete: false) == nil)
        #expect(try exactLimitParser.append(Data(("\n" + exactChunkLine + "\r").utf8), isComplete: false) == nil)
        let exactResponse = try #require(
            try exactLimitParser.append(Data("\nhello\r\n0\r\n\r\n".utf8), isComplete: true)
        )
        #expect(exactResponse.statusCode == 200)
        #expect(String(decoding: exactResponse.body, as: UTF8.self) == "hello")

        // Interim 1xx informational responses (e.g. 100 Continue) must be skipped
        // so the final HTTP response status and body are returned.
        var continueParser = MacPlainHTTPResponseParser(maxHeaderBytes: 256, maxBodyBytes: 64)
        #expect(try continueParser.append(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), isComplete: false) == nil)
        let finalResponse = try #require(
            try continueParser.append(
                Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8),
                isComplete: true
            )
        )
        #expect(finalResponse.statusCode == 200)
        #expect(String(decoding: finalResponse.body, as: UTF8.self) == "ok")
    }

    // MARK: - MacAIAgentProcessSession (P2)

    @Test
    func aiAgentProcessSessionThrowsOnStdinWriteBeforeStartAfterCloseAndAfterStop() async throws {
        let registry = ManagedProcessRegistry()
        let session = MacAIAgentProcessSession(processRegistry: registry)

        #expect(throws: MacAIAgentProcessSessionError.notRunning) {
            try session.writeStandardInput(Data("before\n".utf8))
        }

        let readyGate = TestGate()
        try session.start(
            AIAgentProcessLaunchRequest(
                executablePath: "/bin/sh",
                arguments: ["-c", "echo READY; while read line; do echo \"GOT:$line\"; done"],
                workingDirectory: FileManager.default.temporaryDirectory.path,
                environment: ProcessInfo.processInfo.environment
            )
        ) { event in
            if case .stdout(let data) = event,
               String(decoding: data, as: UTF8.self).contains("READY") {
                readyGate.open()
            }
        }
        #expect(await readyGate.waitUntilOpen(timeout: .seconds(2)))

        try session.writeStandardInput(Data("hello\n".utf8))
        session.closeStandardInput()
        do {
            try session.writeStandardInput(Data("after-close\n".utf8))
            Issue.record("writeStandardInput must throw after closeStandardInput()")
        } catch let error as MacAIAgentProcessSessionError {
            #expect(error == .standardInputClosed || error == .notRunning)
        }

        #expect(await session.stopAndWait())
        #expect(throws: MacAIAgentProcessSessionError.notRunning) {
            try session.writeStandardInput(Data("after-stop\n".utf8))
        }
    }

    // MARK: - Bounded Prefix Read & Prompt Attachment (P2)

    @MainActor
    @Test
    func workspaceBridgeAndPromptBuilderReadBoundedPrefixWithoutCorruptingUTF8() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-batch3-prefix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create a multi-megabyte UTF-8 file containing 4-byte emoji at the cut boundary.
        let utf8Pattern = "abc😀" // 7 UTF-8 bytes
        let largeContent = String(repeating: utf8Pattern, count: 60_000) // ~420 KB, 240,000 chars
        let fileURL = tempDir.appendingPathComponent("huge.txt")
        try largeContent.write(to: fileURL, atomically: true, encoding: .utf8)

        let runtimeService = ProjectRuntimeService(
            runtimeLocator: MacRuntimeLocator(),
            store: Batch3TestKeyValueStore(),
            toolDiscovery: MacRuntimeToolDiscovery(),
            fileStorage: MacFileStorage()
        )
        let bridge = MacAIAgentWorkspaceBridge(
            callbacks: AIAgentHostCallbacks(
                workspacePath: { tempDir.path },
                agentSettings: { .default },
                commitMessageAISettings: { .default },
                readOpenDocumentText: { _ in nil },
                applyWorkspaceTextEdit: { _, _, _, _, _ in false },
                generateAICommitMessage: { _ in nil },
                openFile: { _ in },
                openDiffForRelativePath: { _, _ in },
                refreshWorkspaceAndGit: {},
                notify: { _ in }
            ),
            processRunner: MacProcessRunner(),
            runtimeService: runtimeService,
            fileStorage: MacFileStorage()
        )

        // Cut right inside the 4-byte emoji (offset 5 of "abc😀").
        let (prefix, wasTruncated) = try await bridge.readFilePrefix(
            relativePath: "huge.txt",
            rootPath: tempDir.path,
            maxBytes: 5
        )
        #expect(wasTruncated)
        #expect(prefix == "abc")
        #expect(!prefix.contains("\u{FFFD}"))

        let prompt = await AIAgentPromptBuilder.buildPrompt(
            userPrompt: "Summarize",
            attachments: [AIAgentContextAttachment(kind: .file(relativePath: "huge.txt"))],
            customInstructions: "",
            permissionMode: .supervised,
            rootPath: tempDir.path,
            host: bridge
        )
        #expect(prompt.contains("File: huge.txt"))
        #expect(prompt.contains("... [truncated]"))
        #expect(prompt.count < 30_000)
    }

    // MARK: - MacAIAgentThreadStore Diagnostics (P2)

    @Test
    func aiAgentThreadStoreLogsAndSurfacesDecodeAndPersistenceErrorsWhilePreservingFallback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-batch3-threadstore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let errors = ThreadSafeMessagesBox()
        let backing = TempRootFileStorage(supportRoot: tempDir)
        let store = MacAIAgentThreadStore(fileStorage: backing) { message in
            errors.append(message)
        }
        let workspacePath = tempDir.appendingPathComponent("workspace").path

        // Write a valid thread first to discover the exact storage file, then corrupt it.
        let thread = AIAgentThread(
            id: UUID(),
            title: "Initial",
            workspacePath: workspacePath,
            backend: .codexCLI,
            model: "gpt-5",
            permissionMode: .supervised,
            turns: []
        )
        store.saveThreads([thread], for: workspacePath)
        #expect(store.lastErrorMessage == nil)
        #expect(store.loadThreads(for: workspacePath).count == 1)

        let aiAgentDir = tempDir
            .appendingPathComponent("MacIDEA", isDirectory: true)
            .appendingPathComponent("ai-agent", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: aiAgentDir, includingPropertiesForKeys: nil)
        let storedFile = try #require(files.first)
        try Data("{not valid json".utf8).write(to: storedFile, options: .atomic)

        let loadedAfterCorrupt = store.loadThreads(for: workspacePath)
        #expect(loadedAfterCorrupt.isEmpty)
        #expect(store.lastErrorMessage?.contains("decode") == true)
        #expect(errors.snapshot.count == 1)

        // Write failures must also surface diagnostics without crashing.
        let failingErrors = ThreadSafeMessagesBox()
        let failingStore = MacAIAgentThreadStore(fileStorage: UnavailableFileStorage()) { message in
            failingErrors.append(message)
        }
        failingStore.saveThreads([thread], for: workspacePath)
        #expect(failingStore.lastErrorMessage?.contains("save") == true)
        #expect(failingErrors.snapshot.count == 1)
    }
}

private final class ThreadSafeFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func record(_ value: Bool) {
        lock.withLock {
            if value { flag = true }
        }
    }

    var sawTrue: Bool {
        lock.withLock { flag }
    }
}

private final class ThreadSafeMessagesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []

    func append(_ message: String) {
        lock.withLock { messages.append(message) }
    }

    var snapshot: [String] {
        lock.withLock { messages }
    }
}

private final class Batch3TestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    func string(forKey key: String) -> String? { lock.withLock { values[key] as? String } }
    func bool(forKey key: String) -> Bool { lock.withLock { (values[key] as? Bool) ?? false } }
    func double(forKey key: String) -> Double { lock.withLock { (values[key] as? Double) ?? 0 } }
    func integer(forKey key: String) -> Int { lock.withLock { (values[key] as? Int) ?? 0 } }
    func stringArray(forKey key: String) -> [String]? { lock.withLock { values[key] as? [String] } }
    func data(forKey key: String) -> Data? { lock.withLock { values[key] as? Data } }
    func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    func removeObject(forKey key: String) { _ = lock.withLock { values.removeValue(forKey: key) } }
}

private struct TempRootFileStorage: FileStorage {
    let supportRoot: URL
    private let inner = MacFileStorage()

    func homeDirectory() -> URL { supportRoot }
    func cacheDirectory() -> URL { supportRoot }
    func applicationSupportDirectory() -> URL { supportRoot }
    func temporaryDirectory() -> URL { supportRoot }
    func metadata(for url: URL) -> FileMetadata? { inner.metadata(for: url) }
    func fileExists(at url: URL) -> Bool { inner.fileExists(at: url) }
    func isExecutable(at url: URL) -> Bool { inner.isExecutable(at: url) }
    func listDirectory(at url: URL) -> [URL] { inner.listDirectory(at: url) }
    func readPrefix(from url: URL, byteCount: Int) throws -> Data { try inner.readPrefix(from: url, byteCount: byteCount) }
    func readData(from url: URL, options: Data.ReadingOptions) throws -> Data { try inner.readData(from: url, options: options) }
    func writeData(_ data: Data, to url: URL, options: Data.WritingOptions) throws { try inner.writeData(data, to: url, options: options) }
    func createDirectory(at url: URL, withIntermediateDirectories: Bool) throws { try inner.createDirectory(at: url, withIntermediateDirectories: withIntermediateDirectories) }
    func removeItem(at url: URL) throws { try inner.removeItem(at: url) }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws { try inner.moveItem(at: sourceURL, to: destinationURL) }
    func copyItem(at sourceURL: URL, to destinationURL: URL) throws { try inner.copyItem(at: sourceURL, to: destinationURL) }
}
