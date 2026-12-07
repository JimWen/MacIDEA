import Foundation
import MacIDEACoreContracts
import Network

struct MacURLSessionTransport: AIHTTPTransport, AIHTTPStreamingTransport {
    func stream(_ request: AIHTTPRequest) async throws -> AsyncThrowingStream<Data, Error> {
        if request.url.scheme?.lowercased() == "http" && !request.allowsInsecureHTTP {
            throw AIHTTPStreamTransportError.insecureHTTPNotAllowed
        }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body
        urlRequest.timeoutInterval = request.timeout
        request.headers.forEach { key, value in
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIHTTPStreamTransportError.invalidResponse
        }
        if !(200...299).contains(httpResponse.statusCode) {
            var errorBody = Data()
            for try await byte in bytes {
                errorBody.append(byte)
                if errorBody.count >= 4096 { break }
            }
            let detail = String(decoding: errorBody, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw AIHTTPStreamTransportError.httpStatus(httpResponse.statusCode, detail)
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var chunk = Data()
                    chunk.reserveCapacity(1024)
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        chunk.append(byte)
                        if byte == 0x0A || chunk.count >= 1024 {
                            continuation.yield(chunk)
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse {
        switch request.url.scheme?.lowercased() {
        case "http":
            guard request.allowsInsecureHTTP else {
                throw AIHTTPTransportError.insecureHTTPNotAllowed
            }
            return try await MacPlainHTTPTransport(request: request).send()
        default:
            var urlRequest = URLRequest(url: request.url)
            urlRequest.httpMethod = "POST"
            urlRequest.httpBody = request.body
            urlRequest.timeoutInterval = request.timeout
            request.headers.forEach { key, value in
                urlRequest.setValue(value, forHTTPHeaderField: key)
            }

            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AIHTTPTransportError.invalidResponse
            }
            return AIHTTPResponse(statusCode: httpResponse.statusCode, body: data)
        }
    }
}

private final class MacPlainHTTPTransport: @unchecked Sendable {
    private let request: AIHTTPRequest

    init(request: AIHTTPRequest) {
        self.request = request
    }

    func send() async throws -> AIHTTPResponse {
        let connection = MacPlainHTTPConnection(request: request)
        return try await connection.send()
    }
}

private final class MacPlainHTTPConnection: @unchecked Sendable {
    private let request: AIHTTPRequest
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "dev.macidea.plain-http-connection")
    private let requestData: Data
    private let lock = NSLock()
    private var responseParser = MacPlainHTTPResponseParser()
    private var continuation: CheckedContinuation<AIHTTPResponse, Error>?
    private var timeoutWorkItem: DispatchWorkItem?
    private var hasFinished = false
    private var finishedResult: Result<AIHTTPResponse, Error>?

    init(request: AIHTTPRequest) {
        self.request = request
        let port = UInt16(request.url.port ?? 80)
        let host = request.url.host ?? ""
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .http,
            using: .tcp
        )
        requestData = Self.makeRequestData(request)
    }

    func send() async throws -> AIHTTPResponse {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                start(continuation)
            }
        }, onCancel: {
            finish(.failure(CancellationError()))
        })
    }

    private func start(_ continuation: CheckedContinuation<AIHTTPResponse, Error>) {
        lock.lock()
        if hasFinished {
            let result = finishedResult ?? .failure(CancellationError())
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        self.continuation = continuation
        let timeoutWorkItem = DispatchWorkItem { [weak self] in
            self?.finish(.failure(AIHTTPTransportError.timedOut))
        }
        self.timeoutWorkItem = timeoutWorkItem
        lock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendRequest()
            case .failed:
                self.finish(.failure(AIHTTPTransportError.connectionFailed))
            case .cancelled:
                self.finish(.failure(CancellationError()))
            default:
                break
            }
        }

        queue.asyncAfter(
            deadline: .now() + request.timeout,
            execute: timeoutWorkItem
        )
        connection.start(queue: queue)
    }

    private func sendRequest() {
        connection.send(content: requestData, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                self.finish(.failure(AIHTTPTransportError.connectionFailed))
                return
            }
            self.receiveResponse()
        })
    }

    private func receiveResponse() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let alreadyFinished: Bool = self.lock.withLock { self.hasFinished }
            guard !alreadyFinished else { return }
            if error != nil {
                self.finish(.failure(AIHTTPTransportError.connectionFailed))
                return
            }

            do {
                if let response = try self.responseParser.append(data ?? Data(), isComplete: isComplete) {
                    self.finish(.success(response))
                    return
                }
            } catch {
                self.finish(.failure(error))
                return
            }

            if isComplete {
                self.finish(.failure(AIHTTPTransportError.invalidResponse))
            } else {
                self.receiveResponse()
            }
        }
    }

    private func finish(_ result: Result<AIHTTPResponse, Error>) {
        lock.lock()
        guard !hasFinished else {
            lock.unlock()
            return
        }
        hasFinished = true
        finishedResult = result
        let continuation = self.continuation
        let timeoutWorkItem = self.timeoutWorkItem
        self.continuation = nil
        self.timeoutWorkItem = nil
        lock.unlock()

        timeoutWorkItem?.cancel()
        connection.cancel()
        continuation?.resume(with: result)
    }

    private static func makeRequestData(_ request: AIHTTPRequest) -> Data {
        let url = request.url
        let path = url.path.isEmpty ? "/" : url.path
        let target = url.query.map { "\(path)?\($0)" } ?? path
        let rawHost = url.host ?? ""
        let host = rawHost.contains(":") ? "[\(rawHost)]" : rawHost
        let hostHeader = url.port.map { "\(host):\($0)" } ?? host

        var lines = [
            "POST \(target) HTTP/1.1",
            "Host: \(hostHeader)",
            "Connection: close",
            "Content-Length: \(request.body.count)"
        ]
        for (name, value) in request.headers {
            let lowercasedName = name.lowercased()
            if lowercasedName == "host"
                || lowercasedName == "connection"
                || lowercasedName == "content-length" {
                continue
            }
            lines.append("\(name): \(value)")
        }

        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        data.append(request.body)
        return data
    }
}

/// Incremental, strictly bounded HTTP/1.1 response parser for plain TCP connections.
///
/// Enforces explicit header and body byte caps, rejects oversized `Content-Length`
/// headers immediately before reading body bytes, and decodes chunked responses
/// incrementally in O(n) without copying or rescanning prior bytes on each packet.
struct MacPlainHTTPResponseParser: Sendable {
    static let defaultMaxHeaderBytes = 64 * 1024
    static let defaultMaxBodyBytes = 16 * 1024 * 1024
    private static let compactionThresholdBytes = 64 * 1024
    private static let maxInformationalResponses = 8

    private enum ChunkedState: Sendable {
        case readingSizeLine
        case readingChunkData(remaining: Int)
        case readingChunkCRLF
        case readingTrailers
        case complete
    }

    private enum BodyFraming: Sendable {
        case contentLength(Int)
        case chunked(ChunkedState)
        case untilClose
    }

    private struct ParsedHead: Sendable {
        let statusCode: Int
        var framing: BodyFraming
    }

    let maxHeaderBytes: Int
    let maxBodyBytes: Int

    private var pending = Data()
    private var pendingOffset = 0
    private var headerScanOffset = 0
    private var informationalResponseCount = 0
    private var head: ParsedHead?
    private var body = Data()
    private var trailerBytesRead = 0

    init(
        maxHeaderBytes: Int = defaultMaxHeaderBytes,
        maxBodyBytes: Int = defaultMaxBodyBytes
    ) {
        self.maxHeaderBytes = max(1, maxHeaderBytes)
        self.maxBodyBytes = max(0, maxBodyBytes)
    }

    mutating func append(_ chunk: Data, isComplete: Bool) throws -> AIHTTPResponse? {
        if !chunk.isEmpty {
            pending.append(chunk)
        }

        while head == nil {
            guard try parseHeadersIfReady(isComplete: isComplete) else {
                return nil
            }
        }

        guard var parsedHead = head else { return nil }
        switch parsedHead.framing {
        case .contentLength(let expectedLength):
            let response = try consumeContentLength(
                statusCode: parsedHead.statusCode,
                expectedLength: expectedLength,
                isComplete: isComplete
            )
            return response

        case .chunked(var chunkedState):
            let response = try consumeChunked(
                statusCode: parsedHead.statusCode,
                state: &chunkedState,
                isComplete: isComplete
            )
            parsedHead.framing = .chunked(chunkedState)
            head = parsedHead
            return response

        case .untilClose:
            return try consumeUntilClose(
                statusCode: parsedHead.statusCode,
                isComplete: isComplete
            )
        }
    }

    private mutating func parseHeadersIfReady(isComplete: Bool) throws -> Bool {
        let searchStart = max(pendingOffset, headerScanOffset - 3)
        guard let delimiterRange = Self.firstCRLFCRLF(in: pending, from: searchStart) else {
            let unreadHeaderBytes = pending.count - pendingOffset
            headerScanOffset = pending.count
            // Allow up to 3 trailing bytes of a split `\r\n\r\n` delimiter so headers
            // that exactly meet `maxHeaderBytes` are never rejected due to packet splits.
            if unreadHeaderBytes > maxHeaderBytes + 3 {
                throw AIHTTPTransportError.responseTooLarge
            }
            if isComplete {
                throw AIHTTPTransportError.invalidResponse
            }
            return false
        }

        let headerByteCount = delimiterRange.lowerBound - pendingOffset
        if headerByteCount > maxHeaderBytes {
            throw AIHTTPTransportError.responseTooLarge
        }

        let base = pending.startIndex
        let headerSlice = pending[(base + pendingOffset)..<(base + delimiterRange.lowerBound)]
        let headerText = String(decoding: headerSlice, as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first,
              statusLine.hasPrefix("HTTP/"),
              let statusCodeToken = statusLine.split(separator: " ").dropFirst().first,
              statusCodeToken.count == 3,
              statusCodeToken.allSatisfy(\.isASCII),
              statusCodeToken.allSatisfy(\.isNumber),
              let status = Int(statusCodeToken),
              (100...599).contains(status) else {
            throw AIHTTPTransportError.malformedResponse
        }

        // Consume interim 1xx informational responses (such as `100 Continue`)
        // and continue parsing until the final response head arrives.
        if (100...199).contains(status), status != 101 {
            informationalResponseCount += 1
            if informationalResponseCount > Self.maxInformationalResponses {
                throw AIHTTPTransportError.malformedResponse
            }
            pendingOffset = delimiterRange.upperBound
            compactPendingIfNeeded()
            headerScanOffset = pendingOffset
            return true
        }

        var headers: [String: String] = [:]
        var transferEncodingValues: [String] = []
        var contentLengthValue: String?
        for line in lines.dropFirst() where !line.isEmpty {
            guard let separator = line.firstIndex(of: ":") else {
                throw AIHTTPTransportError.malformedResponse
            }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if name == "transfer-encoding" {
                transferEncodingValues.append(value)
            } else if name == "content-length" {
                if let existing = contentLengthValue, existing != value {
                    throw AIHTTPTransportError.malformedResponse
                }
                contentLengthValue = value
            }
            headers[name] = value
        }

        let isChunked = transferEncodingValues
            .joined(separator: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .contains("chunked")

        let framing: BodyFraming
        if isChunked {
            framing = .chunked(.readingSizeLine)
        } else if let rawLength = contentLengthValue {
            guard !rawLength.isEmpty,
                  rawLength.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                throw AIHTTPTransportError.malformedResponse
            }
            guard let expectedLength = Int(rawLength), expectedLength <= maxBodyBytes else {
                throw AIHTTPTransportError.responseTooLarge
            }
            if expectedLength > 0 {
                body.reserveCapacity(min(expectedLength, 64 * 1024))
            }
            framing = .contentLength(expectedLength)
        } else {
            framing = .untilClose
        }

        pendingOffset = delimiterRange.upperBound
        compactPendingIfNeeded()
        head = ParsedHead(statusCode: status, framing: framing)
        return true
    }

    private mutating func consumeContentLength(
        statusCode: Int,
        expectedLength: Int,
        isComplete: Bool
    ) throws -> AIHTTPResponse? {
        let available = pending.count - pendingOffset
        let remaining = expectedLength - body.count
        let take = min(available, remaining)
        if take > 0 {
            let base = pending.startIndex
            body.append(pending[(base + pendingOffset)..<(base + pendingOffset + take)])
            pendingOffset += take
            compactPendingIfNeeded()
        }
        if body.count == expectedLength {
            return AIHTTPResponse(statusCode: statusCode, body: body)
        }
        if isComplete {
            throw AIHTTPTransportError.invalidResponse
        }
        return nil
    }

    private mutating func consumeChunked(
        statusCode: Int,
        state: inout ChunkedState,
        isComplete: Bool
    ) throws -> AIHTTPResponse? {
        while true {
            switch state {
            case .readingSizeLine:
                guard let lineEnd = Self.firstCRLF(in: pending, from: pendingOffset) else {
                    // Allow 1 trailing `\r` byte when a chunk-size line of exact length
                    // `maxHeaderBytes` is split across the `\r\n` terminator.
                    if (pending.count - pendingOffset) > maxHeaderBytes + 1 {
                        throw AIHTTPTransportError.responseTooLarge
                    }
                    if isComplete {
                        throw AIHTTPTransportError.invalidResponse
                    }
                    compactPendingIfNeeded()
                    return nil
                }
                let lineLength = lineEnd.lowerBound - pendingOffset
                if lineLength > maxHeaderBytes {
                    throw AIHTTPTransportError.responseTooLarge
                }
                let base = pending.startIndex
                let rawLine = String(
                    decoding: pending[(base + pendingOffset)..<(base + lineEnd.lowerBound)],
                    as: UTF8.self
                )
                let sizeToken = rawLine
                    .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
                    .first?
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t")) ?? ""
                guard !sizeToken.isEmpty,
                      sizeToken.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                    throw AIHTTPTransportError.malformedResponse
                }
                guard let chunkSize = Int(sizeToken, radix: 16) else {
                    throw AIHTTPTransportError.responseTooLarge
                }
                pendingOffset = lineEnd.upperBound
                if chunkSize == 0 {
                    state = .readingTrailers
                } else {
                    guard chunkSize <= maxBodyBytes - body.count else {
                        throw AIHTTPTransportError.responseTooLarge
                    }
                    state = .readingChunkData(remaining: chunkSize)
                }

            case .readingChunkData(let remaining):
                let available = pending.count - pendingOffset
                if available == 0 {
                    if isComplete {
                        throw AIHTTPTransportError.invalidResponse
                    }
                    compactPendingIfNeeded()
                    return nil
                }
                let take = min(remaining, available)
                let base = pending.startIndex
                body.append(pending[(base + pendingOffset)..<(base + pendingOffset + take)])
                pendingOffset += take
                if take == remaining {
                    state = .readingChunkCRLF
                } else {
                    state = .readingChunkData(remaining: remaining - take)
                }

            case .readingChunkCRLF:
                let available = pending.count - pendingOffset
                if available < 2 {
                    if isComplete {
                        throw AIHTTPTransportError.invalidResponse
                    }
                    compactPendingIfNeeded()
                    return nil
                }
                let base = pending.startIndex
                guard pending[base + pendingOffset] == 0x0D,
                      pending[base + pendingOffset + 1] == 0x0A else {
                    throw AIHTTPTransportError.malformedResponse
                }
                pendingOffset += 2
                state = .readingSizeLine

            case .readingTrailers:
                guard let lineEnd = Self.firstCRLF(in: pending, from: pendingOffset) else {
                    if trailerBytesRead + (pending.count - pendingOffset) > maxHeaderBytes {
                        throw AIHTTPTransportError.responseTooLarge
                    }
                    if isComplete {
                        throw AIHTTPTransportError.invalidResponse
                    }
                    compactPendingIfNeeded()
                    return nil
                }
                let lineLength = lineEnd.lowerBound - pendingOffset
                trailerBytesRead += lineLength + 2
                if trailerBytesRead > maxHeaderBytes {
                    throw AIHTTPTransportError.responseTooLarge
                }
                pendingOffset = lineEnd.upperBound
                if lineLength == 0 {
                    state = .complete
                    compactPendingIfNeeded()
                    return AIHTTPResponse(statusCode: statusCode, body: body)
                }

            case .complete:
                return AIHTTPResponse(statusCode: statusCode, body: body)
            }
            compactPendingIfNeeded()
        }
    }

    private mutating func consumeUntilClose(
        statusCode: Int,
        isComplete: Bool
    ) throws -> AIHTTPResponse? {
        let available = pending.count - pendingOffset
        if available > 0 {
            guard available <= maxBodyBytes - body.count else {
                throw AIHTTPTransportError.responseTooLarge
            }
            let base = pending.startIndex
            body.append(pending[(base + pendingOffset)..<(base + pending.count)])
            pending.removeAll(keepingCapacity: true)
            pendingOffset = 0
        }
        guard isComplete else { return nil }
        return AIHTTPResponse(statusCode: statusCode, body: body)
    }

    private mutating func compactPendingIfNeeded() {
        if pendingOffset == pending.count {
            pending.removeAll(keepingCapacity: true)
            pendingOffset = 0
        } else if pendingOffset >= Self.compactionThresholdBytes {
            let base = pending.startIndex
            pending = Data(pending[(base + pendingOffset)...])
            pendingOffset = 0
        }
    }

    private static func firstCRLF(in data: Data, from offset: Int) -> Range<Int>? {
        let count = data.count
        guard count >= 2, offset <= count - 2 else { return nil }
        let base = data.startIndex
        var index = offset
        let last = count - 2
        while index <= last {
            if data[base + index] == 0x0D && data[base + index + 1] == 0x0A {
                return index..<(index + 2)
            }
            index += 1
        }
        return nil
    }

    private static func firstCRLFCRLF(in data: Data, from offset: Int) -> Range<Int>? {
        let count = data.count
        guard count >= 4, offset <= count - 4 else { return nil }
        let base = data.startIndex
        var index = offset
        let last = count - 4
        while index <= last {
            if data[base + index] == 0x0D
                && data[base + index + 1] == 0x0A
                && data[base + index + 2] == 0x0D
                && data[base + index + 3] == 0x0A {
                return index..<(index + 4)
            }
            index += 1
        }
        return nil
    }
}

enum AIHTTPTransportError: LocalizedError, Equatable, Sendable {
    case invalidResponse
    case insecureHTTPNotAllowed
    case connectionFailed
    case timedOut
    case malformedResponse
    case responseTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The AI service returned an invalid HTTP response."
        case .insecureHTTPNotAllowed:
            return "HTTP requests are disabled for this AI provider."
        case .connectionFailed:
            return "The AI service connection failed."
        case .timedOut:
            return "The AI service request timed out."
        case .malformedResponse:
            return "The AI service returned a malformed HTTP response."
        case .responseTooLarge:
            return "The AI service response exceeded the maximum allowed size."
        }
    }
}
