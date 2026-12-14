import Foundation
import MacIDEARustCore

/// Safe Swift wrapper around the handle-based Rust `memmap2` + `ropey` + `memchr`
/// virtualized large-file C ABI (`macidea_vdoc_*`).
enum VirtualizedDocumentBridge {
    static let pageSize = 128
    struct OpenInfo: Decodable, Sendable, Equatable {
        let handle: UInt64
        let byteLength: UInt64
        let lineCount: UInt64
        let maxSampledLineBytes: UInt64
        let isReadOnly: Bool
        let isBinary: Bool
    }

    struct LineItem: Decodable, Sendable, Equatable {
        let lineNumber: UInt64
        let text: String
        let fullByteLength: UInt64
        let truncated: Bool
    }

    struct LinesPage: Decodable, Sendable, Equatable {
        let startLine: UInt64
        let totalLines: UInt64
        let lines: [LineItem]
    }

    struct FindMatch: Decodable, Sendable, Equatable, Identifiable {
        let byteOffset: UInt64
        let line: UInt64
        let column: UInt64
        let matchByteLength: UInt64?
        let preview: String

        var id: UInt64 { byteOffset }
    }

    struct FindResult: Decodable, Sendable, Equatable {
        let matches: [FindMatch]
        let truncated: Bool
    }

    private struct Envelope<DataPayload: Decodable>: Decodable {
        let ok: Bool
        let data: DataPayload?
        let error: String?
    }

    static func open(path: String) -> Result<OpenInfo, Error> {
        let raw = path.withCString { cPath in
            takeOwnedString(macidea_bridge_vdoc_open(cPath))
        }
        return decode(raw)
    }

    static func readLines(
        handle: UInt64,
        startLine: UInt64,
        lineCount: UInt64,
        maxCharsPerLine: UInt64 = 2_048
    ) -> Result<LinesPage, Error> {
        let raw = takeOwnedString(
            macidea_bridge_vdoc_read_lines(handle, startLine, lineCount, maxCharsPerLine)
        )
        return decode(raw)
    }

    static func find(
        handle: UInt64,
        query: String,
        caseSensitive: Bool = false,
        maxMatches: UInt64 = 1_000,
        startOffset: UInt64 = 0
    ) -> Result<FindResult, Error> {
        let raw = query.withCString { cQuery in
            takeOwnedString(
                macidea_bridge_vdoc_find(handle, cQuery, caseSensitive ? 1 : 0, maxMatches, startOffset)
            )
        }
        return decode(raw)
    }

    @discardableResult
    static func close(handle: UInt64) -> Bool {
        guard handle != 0 else { return false }
        return macidea_bridge_vdoc_close(handle) != 0
    }

    private static func takeOwnedString(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
        guard let pointer else { return #"{"ok":false,"error":"Null C ABI response"}"# }
        defer { macidea_bridge_free_string(pointer) }
        return String(cString: pointer)
    }

    private static func decode<T: Decodable>(_ raw: String) -> Result<T, Error> {
        guard let data = raw.data(using: .utf8) else {
            return .failure(NSError(
                domain: "MacIDEA.VirtualizedDocument",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 payload from virtual document engine"]
            ))
        }
        do {
            let envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
            if envelope.ok, let payload = envelope.data {
                return .success(payload)
            }
            return .failure(NSError(
                domain: "MacIDEA.VirtualizedDocument",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: envelope.error ?? "Virtual document error"]
            ))
        } catch {
            return .failure(error)
        }
    }
}
