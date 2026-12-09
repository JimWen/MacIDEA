import Foundation
import MacIDEARustCore

enum RustCoreV2Error: Error, Equatable, Sendable {
    case unavailable
    case invalidArgument(String)
    case invalidUTF8(String)
    case unknownHandle(String)
    case staleRevision(String)
    case outOfRange(String)
    case cancelled(String)
    case limitExceeded(String)
    case internalPanic(String)
    case unknown(status: Int32, message: String)

    static func from(status: Int32, message: String) -> RustCoreV2Error {
        switch status {
        case Int32(MACIDEA_V2_ERR_INVALID_ARG.rawValue): return .invalidArgument(message)
        case Int32(MACIDEA_V2_ERR_INVALID_UTF8.rawValue): return .invalidUTF8(message)
        case Int32(MACIDEA_V2_ERR_UNKNOWN_HANDLE.rawValue): return .unknownHandle(message)
        case Int32(MACIDEA_V2_ERR_STALE_REVISION.rawValue): return .staleRevision(message)
        case Int32(MACIDEA_V2_ERR_OUT_OF_RANGE.rawValue): return .outOfRange(message)
        case Int32(MACIDEA_V2_ERR_CANCELLED.rawValue): return .cancelled(message)
        case Int32(MACIDEA_V2_ERR_LIMIT_EXCEEDED.rawValue): return .limitExceeded(message)
        case Int32(MACIDEA_V2_ERR_PANIC.rawValue): return .internalPanic(message)
        default: return .unknown(status: status, message: message)
        }
    }
}

struct RustCoreV2TextEdit: Equatable, Sendable {
    let startUTF16: UInt64
    let endUTF16: UInt64
    let text: String
}

struct RustCoreV2FoldRegion: Equatable, Sendable {
    let startLine: UInt32
    let endLine: UInt32
    let kind: UInt8
    let flags: UInt8
}

struct RustCoreV2DiffHunk: Equatable, Sendable {
    let oldStartLine: UInt32
    let oldLineCount: UInt32
    let newStartLine: UInt32
    let newLineCount: UInt32
    let textByteOffset: UInt32
    let textByteLen: UInt32
}

struct RustCoreV2DiffResult: Equatable, Sendable {
    let hunks: [RustCoreV2DiffHunk]
    let textBlob: Data
    let truncated: Bool
}

struct RustCoreV2FoldRegionsResult: Equatable, Sendable {
    let regions: [RustCoreV2FoldRegion]
    let truncated: Bool
}

/// Safe Swift facade over the additive binary C ABI v2 (`macidea_core_v2_*`).
enum RustCoreV2Bridge {
    static func abiInfo() -> MacIdeaV2AbiInfo {
        macidea_bridge_v2_abi_info()
    }

    /// Evaluates whether an ABI descriptor matches the supported v2 major version
    /// and advertises every required capability bit.
    static func isCompatible(
        abiInfo info: MacIdeaV2AbiInfo,
        requiredCapabilities: UInt64
    ) -> Bool {
        info.abi_major == MACIDEA_CORE_V2_ABI_MAJOR
            && (info.capability_flags & requiredCapabilities) == requiredCapabilities
    }

    static var isAvailable: Bool {
        isCompatible(abiInfo: abiInfo(), requiredCapabilities: 0)
    }

    static var supportsStatelessBinary: Bool {
        isCompatible(
            abiInfo: abiInfo(),
            requiredCapabilities: UInt64(MACIDEA_V2_CAP_STATELESS_BIN)
        )
    }

    static var supportsDocHandle: Bool {
        isCompatible(
            abiInfo: abiInfo(),
            requiredCapabilities: UInt64(MACIDEA_V2_CAP_DOC_HANDLE)
        )
    }

    static var supportsIncrementalDiff: Bool {
        isCompatible(
            abiInfo: abiInfo(),
            requiredCapabilities: UInt64(MACIDEA_V2_CAP_DOC_HANDLE)
                | UInt64(MACIDEA_V2_CAP_INCREMENTAL_DIFF)
        )
    }

    static func encodeLineEditOperation(
        _ operation: EditorLineEditOperation
    ) -> (kind: UInt32, commentToken: String) {
        switch operation {
        case .toggleLineComment(let token): return (0, token)
        case .duplicateLine: return (1, "")
        case .deleteLine: return (2, "")
        case .moveLineUp: return (3, "")
        case .moveLineDown: return (4, "")
        case .copyLineUp: return (5, "")
        case .copyLineDown: return (6, "")
        }
    }

    static func statelessLineEdit(
        _ operation: EditorLineEditOperation,
        source: String,
        selection: NSRange
    ) throws -> EditorLineEditResult? {
        guard supportsStatelessBinary else { throw RustCoreV2Error.unavailable }
        let encoded = encodeLineEditOperation(operation)
        var outResult = MacIdeaV2LineEditResult()
        var outError = MacIdeaV2Error()
        defer {
            macidea_bridge_v2_free_bytes(outResult.replacement_utf8)
            macidea_bridge_v2_free_error(&outError)
        }

        let status: Int32 = withUTF8Slice(source) { srcSlice in
            withUTF8Slice(encoded.commentToken) { tokSlice in
                macidea_bridge_v2_stateless_line_edit(
                    srcSlice,
                    encoded.kind,
                    UInt64(max(0, selection.location)),
                    UInt64(max(0, selection.length)),
                    tokSlice,
                    &outResult,
                    &outError
                )
            }
        }
        guard status == Int32(MACIDEA_V2_OK.rawValue) else {
            throw RustCoreV2Error.from(status: status, message: readErrorMessage(outError))
        }
        return decodeLineEditResult(outResult)
    }

    static func statelessDiff(
        oldText: String,
        newText: String,
        maxHunks: UInt32 = 0
    ) throws -> RustCoreV2DiffResult {
        guard supportsStatelessBinary else { throw RustCoreV2Error.unavailable }
        var packedHunks = MacIdeaV2OwnedBytes()
        var hunkBlob = MacIdeaV2OwnedBytes()
        var flags: UInt32 = 0
        var outError = MacIdeaV2Error()
        defer {
            macidea_bridge_v2_free_bytes(packedHunks)
            macidea_bridge_v2_free_bytes(hunkBlob)
            macidea_bridge_v2_free_error(&outError)
        }

        let status: Int32 = withUTF8Slice(oldText) { oldSlice in
            withUTF8Slice(newText) { newSlice in
                macidea_bridge_v2_stateless_diff(
                    oldSlice,
                    newSlice,
                    maxHunks,
                    &packedHunks,
                    &hunkBlob,
                    &flags,
                    &outError
                )
            }
        }
        guard status == Int32(MACIDEA_V2_OK.rawValue) else {
            throw RustCoreV2Error.from(status: status, message: readErrorMessage(outError))
        }
        return RustCoreV2DiffResult(
            hunks: unpackDiffHunks(packedHunks),
            textBlob: readOwnedBytes(hunkBlob),
            truncated: (flags & UInt32(MACIDEA_V2_FLAG_TRUNCATED)) != 0
        )
    }

    static func openDocument(
        initialText: String,
        path: String
    ) throws -> RustCoreV2DocumentHandle {
        guard supportsDocHandle else { throw RustCoreV2Error.unavailable }
        var handle: UInt64 = 0
        var revision: UInt64 = 0
        var outError = MacIdeaV2Error()
        defer { macidea_bridge_v2_free_error(&outError) }

        let status: Int32 = withUTF8Slice(initialText) { textSlice in
            withUTF8Slice(path) { pathSlice in
                macidea_bridge_v2_doc_open(
                    textSlice,
                    pathSlice,
                    &handle,
                    &revision,
                    &outError
                )
            }
        }
        guard status == Int32(MACIDEA_V2_OK.rawValue), handle != 0 else {
            throw RustCoreV2Error.from(status: status, message: readErrorMessage(outError))
        }
        return RustCoreV2DocumentHandle(rawHandle: handle, initialRevision: revision)
    }

    fileprivate static func withUTF8Slice<R>(
        _ string: String,
        _ body: (MacIdeaV2ByteSlice) -> R
    ) -> R {
        var copy = string
        return copy.withUTF8 { buffer in
            let slice = MacIdeaV2ByteSlice(
                ptr: buffer.isEmpty ? nil : buffer.baseAddress,
                len: buffer.count
            )
            return body(slice)
        }
    }

    fileprivate static func readOwnedBytes(_ owned: MacIdeaV2OwnedBytes) -> Data {
        guard let ptr = owned.ptr, owned.len > 0 else { return Data() }
        return Data(bytes: ptr, count: owned.len)
    }

    fileprivate static func readErrorMessage(_ error: MacIdeaV2Error) -> String {
        String(decoding: readOwnedBytes(error.message), as: UTF8.self)
    }

    fileprivate static func decodeLineEditResult(_ result: MacIdeaV2LineEditResult) -> EditorLineEditResult? {
        guard (result.flags & UInt32(MACIDEA_V2_FLAG_APPLIED)) != 0 else {
            return nil
        }
        let text = String(decoding: readOwnedBytes(result.replacement_utf8), as: UTF8.self)
        return EditorLineEditResult(
            text: text,
            replacedRange: NSRange(
                location: Int(result.replaced_start_utf16),
                length: Int(result.replaced_len_utf16)
            ),
            selection: NSRange(
                location: Int(result.selection_start_utf16),
                length: Int(result.selection_len_utf16)
            )
        )
    }

    fileprivate static func unpackFoldRegions(_ owned: MacIdeaV2OwnedBytes) -> [RustCoreV2FoldRegion] {
        let stride = MemoryLayout<MacIdeaV2FoldRegion>.stride
        guard let ptr = owned.ptr, owned.len >= stride, owned.len % stride == 0 else { return [] }
        let count = owned.len / stride
        var out: [RustCoreV2FoldRegion] = []
        out.reserveCapacity(count)
        let raw = UnsafeRawBufferPointer(start: ptr, count: owned.len)
        for i in 0..<count {
            let offset = i * stride
            let startLine = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            let endLine = raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
            let kind = raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt8.self)
            let flags = raw.loadUnaligned(fromByteOffset: offset + 9, as: UInt8.self)
            out.append(RustCoreV2FoldRegion(startLine: startLine, endLine: endLine, kind: kind, flags: flags))
        }
        return out
    }

    fileprivate static func unpackDiffHunks(_ owned: MacIdeaV2OwnedBytes) -> [RustCoreV2DiffHunk] {
        let stride = MemoryLayout<MacIdeaV2DiffHunk>.stride
        guard let ptr = owned.ptr, owned.len >= stride, owned.len % stride == 0 else { return [] }
        let count = owned.len / stride
        var out: [RustCoreV2DiffHunk] = []
        out.reserveCapacity(count)
        let raw = UnsafeRawBufferPointer(start: ptr, count: owned.len)
        for i in 0..<count {
            let offset = i * stride
            out.append(RustCoreV2DiffHunk(
                oldStartLine: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self),
                oldLineCount: raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self),
                newStartLine: raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self),
                newLineCount: raw.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self),
                textByteOffset: raw.loadUnaligned(fromByteOffset: offset + 16, as: UInt32.self),
                textByteLen: raw.loadUnaligned(fromByteOffset: offset + 20, as: UInt32.self)
            ))
        }
        return out
    }
}

/// RAII owner of a stateful `Rope`-backed Rust Core ABI v2 document handle.
/// Automatically releases the handle in `deinit` to guarantee zero handle leaks.
final class RustCoreV2DocumentHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var rawHandle: UInt64
    private var currentRevision: UInt64

    fileprivate init(rawHandle: UInt64, initialRevision: UInt64) {
        self.rawHandle = rawHandle
        self.currentRevision = initialRevision
    }

    deinit {
        close()
    }

    var isOpen: Bool {
        lock.withLock { rawHandle != 0 }
    }

    var revision: UInt64 {
        lock.withLock { currentRevision }
    }

    func close() {
        let handleToClose: UInt64 = lock.withLock {
            let existing = rawHandle
            rawHandle = 0
            return existing
        }
        if handleToClose != 0 {
            _ = macidea_bridge_v2_doc_close(handleToClose)
        }
    }

    @discardableResult
    func applyEdits(
        _ edits: [RustCoreV2TextEdit],
        expectedRevision: UInt64? = nil
    ) throws -> UInt64 {
        let snapshot: (handle: UInt64, rev: UInt64) = lock.withLock {
            (rawHandle, expectedRevision ?? currentRevision)
        }
        guard snapshot.handle != 0 else {
            throw RustCoreV2Error.unknownHandle("Document handle already closed")
        }

        var outNewRevision: UInt64 = snapshot.rev
        var outError = MacIdeaV2Error()
        defer { macidea_bridge_v2_free_error(&outError) }

        // Pack every edit's UTF-8 payload into one contiguous flat buffer so every
        // `MacIdeaV2ByteSlice` points into a single pinned `UnsafeBufferPointer` for
        // the entire duration of the C FFI call (O(1) stack depth, zero dangling pointers).
        var flatUTF8: [UInt8] = []
        flatUTF8.reserveCapacity(edits.reduce(0) { $0 + $1.text.utf8.count })
        var sliceSpans: [(offset: Int, length: Int)] = []
        sliceSpans.reserveCapacity(edits.count)
        for edit in edits {
            let offset = flatUTF8.count
            flatUTF8.append(contentsOf: edit.text.utf8)
            sliceSpans.append((offset: offset, length: flatUTF8.count - offset))
        }

        let status: Int32 = flatUTF8.withUnsafeBufferPointer { flatBuf in
            var cEdits: [MacIdeaV2TextEdit] = []
            cEdits.reserveCapacity(edits.count)
            let basePtr = flatBuf.baseAddress
            for idx in edits.indices {
                let span = sliceSpans[idx]
                let ptr: UnsafePointer<UInt8>? = (span.length > 0 && basePtr != nil)
                    ? basePtr!.advanced(by: span.offset)
                    : nil
                cEdits.append(MacIdeaV2TextEdit(
                    start_utf16: edits[idx].startUTF16,
                    end_utf16: edits[idx].endUTF16,
                    utf8_text: MacIdeaV2ByteSlice(ptr: ptr, len: span.length)
                ))
            }
            return cEdits.withUnsafeBufferPointer { editBuf in
                macidea_bridge_v2_doc_apply_edits(
                    snapshot.handle,
                    snapshot.rev,
                    editBuf.isEmpty ? nil : editBuf.baseAddress,
                    editBuf.count,
                    &outNewRevision,
                    &outError
                )
            }
        }

        guard status == Int32(MACIDEA_V2_OK.rawValue) else {
            throw RustCoreV2Error.from(status: status, message: RustCoreV2Bridge.readErrorMessage(outError))
        }
        lock.withLock {
            if rawHandle == snapshot.handle {
                currentRevision = outNewRevision
            }
        }
        return outNewRevision
    }

    func lineEdit(
        _ operation: EditorLineEditOperation,
        selection: NSRange,
        expectedRevision: UInt64? = nil
    ) throws -> EditorLineEditResult? {
        let snapshot: (handle: UInt64, rev: UInt64) = lock.withLock {
            (rawHandle, expectedRevision ?? currentRevision)
        }
        guard snapshot.handle != 0 else {
            throw RustCoreV2Error.unknownHandle("Document handle already closed")
        }
        let encoded = RustCoreV2Bridge.encodeLineEditOperation(operation)
        var outResult = MacIdeaV2LineEditResult()
        var outError = MacIdeaV2Error()
        defer {
            macidea_bridge_v2_free_bytes(outResult.replacement_utf8)
            macidea_bridge_v2_free_error(&outError)
        }

        let status: Int32 = RustCoreV2Bridge.withUTF8Slice(encoded.commentToken) { tokSlice in
            macidea_bridge_v2_doc_line_edit(
                snapshot.handle,
                snapshot.rev,
                encoded.kind,
                UInt64(max(0, selection.location)),
                UInt64(max(0, selection.length)),
                tokSlice,
                &outResult,
                &outError
            )
        }
        guard status == Int32(MACIDEA_V2_OK.rawValue) else {
            throw RustCoreV2Error.from(status: status, message: RustCoreV2Bridge.readErrorMessage(outError))
        }
        return RustCoreV2Bridge.decodeLineEditResult(outResult)
    }

    func foldRegions(
        maxRegions: UInt32 = 0,
        expectedRevision: UInt64? = nil
    ) throws -> RustCoreV2FoldRegionsResult {
        let snapshot: (handle: UInt64, rev: UInt64) = lock.withLock {
            (rawHandle, expectedRevision ?? currentRevision)
        }
        guard snapshot.handle != 0 else {
            throw RustCoreV2Error.unknownHandle("Document handle already closed")
        }
        var packed = MacIdeaV2OwnedBytes()
        var flags: UInt32 = 0
        var outError = MacIdeaV2Error()
        defer {
            macidea_bridge_v2_free_bytes(packed)
            macidea_bridge_v2_free_error(&outError)
        }

        let status = macidea_bridge_v2_doc_fold_regions(
            snapshot.handle,
            snapshot.rev,
            maxRegions,
            &packed,
            &flags,
            &outError
        )
        guard status == Int32(MACIDEA_V2_OK.rawValue) else {
            throw RustCoreV2Error.from(status: status, message: RustCoreV2Bridge.readErrorMessage(outError))
        }
        return RustCoreV2FoldRegionsResult(
            regions: RustCoreV2Bridge.unpackFoldRegions(packed),
            truncated: (flags & UInt32(MACIDEA_V2_FLAG_TRUNCATED)) != 0
        )
    }

    func diffAgainstBase(
        _ base: RustCoreV2DocumentHandle,
        maxHunks: UInt32 = 0
    ) throws -> RustCoreV2DiffResult {
        guard RustCoreV2Bridge.supportsIncrementalDiff else {
            throw RustCoreV2Error.unavailable
        }
        let targetHandle = lock.withLock { rawHandle }
        let baseHandle = base.lock.withLock { base.rawHandle }
        guard targetHandle != 0, baseHandle != 0 else {
            throw RustCoreV2Error.unknownHandle("Document handle already closed")
        }
        var packedHunks = MacIdeaV2OwnedBytes()
        var hunkBlob = MacIdeaV2OwnedBytes()
        var flags: UInt32 = 0
        var outError = MacIdeaV2Error()
        defer {
            macidea_bridge_v2_free_bytes(packedHunks)
            macidea_bridge_v2_free_bytes(hunkBlob)
            macidea_bridge_v2_free_error(&outError)
        }

        let status = macidea_bridge_v2_doc_diff_against_base(
            targetHandle,
            baseHandle,
            maxHunks,
            &packedHunks,
            &hunkBlob,
            &flags,
            &outError
        )
        guard status == Int32(MACIDEA_V2_OK.rawValue) else {
            throw RustCoreV2Error.from(status: status, message: RustCoreV2Bridge.readErrorMessage(outError))
        }
        return RustCoreV2DiffResult(
            hunks: RustCoreV2Bridge.unpackDiffHunks(packedHunks),
            textBlob: RustCoreV2Bridge.readOwnedBytes(hunkBlob),
            truncated: (flags & UInt32(MACIDEA_V2_FLAG_TRUNCATED)) != 0
        )
    }
}
