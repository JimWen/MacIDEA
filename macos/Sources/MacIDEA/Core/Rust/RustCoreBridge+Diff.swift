import Foundation

extension RustCoreBridge {
    /// Half-open UTF-16 code-unit range `[start, end)` marking one changed
    /// intraline token span inside a diff line.
    struct ComputedIntralineRange: Decodable, Equatable, Sendable {
        let start: Int
        let end: Int

        var nsRange: NSRange {
            NSRange(location: start, length: max(0, end - start))
        }
    }

    /// One side-by-side diff row produced by `editor.compute_diff`.
    struct ComputedDiffRowPayload: Decodable, Equatable, Sendable {
        let oldLine: Int?
        let newLine: Int?
        let left: String?
        let right: String?
        let kind: String
        let hunkId: String?
        let leftChanges: [ComputedIntralineRange]?
        let rightChanges: [ComputedIntralineRange]?
    }

    /// Summary metadata for one contiguous Histogram diff hunk.
    struct ComputedDiffHunkPayload: Decodable, Equatable, Sendable {
        let id: String
        let oldStart: Int
        let oldCount: Int
        let newStart: Int
        let newCount: Int
        let rowStart: Int
        let rowCount: Int
    }

    /// Complete response returned by `editor.compute_diff`.
    struct ComputedDiffPayload: Decodable, Equatable, Sendable {
        let rows: [ComputedDiffRowPayload]
        let hunks: [ComputedDiffHunkPayload]
        let truncated: Bool
    }

    /// One line pair submitted to `editor.compute_intraline_batch`.
    struct IntralinePairInput: Encodable, Hashable, Sendable {
        let oldLine: String
        let newLine: String
    }

    /// Intraline ranges computed for one pair in `editor.compute_intraline_batch`.
    struct ComputedIntralinePairPayload: Decodable, Equatable, Sendable {
        let leftChanges: [ComputedIntralineRange]
        let rightChanges: [ComputedIntralineRange]
    }

    private struct EditorComputeDiffRequest: Encodable {
        let oldText: String
        let newText: String
        let includeIntraline: Bool
        let maxLines: Int?
    }

    private struct EditorComputeIntralineBatchRequest: Encodable {
        let pairs: [IntralinePairInput]
    }

    private struct EditorComputeIntralineBatchPayload: Decodable {
        let results: [ComputedIntralinePairPayload]
    }

    /// Computes a Histogram line diff with similarity-aligned modification rows
    /// and optional multi-span UTF-16 intraline word change ranges via Rust Core.
    func computeDiff(
        oldText: String,
        newText: String,
        includeIntraline: Bool = true,
        maxLines: Int? = nil
    ) -> ComputedDiffPayload? {
        let call: Result<ComputedDiffPayload, CoreCallError> = executeResult(
            command: "editor.compute_diff",
            payload: EditorComputeDiffRequest(
                oldText: oldText,
                newText: newText,
                includeIntraline: includeIntraline,
                maxLines: maxLines
            )
        )
        switch call {
        case .success(let payload):
            return payload
        case .failure(let error):
            NSLog("Editor diff failed [%@]: %@", error.code, error.message)
            return nil
        }
    }

    /// Computes multi-span UTF-16 intraline word change ranges for a batch of
    /// paired lines in a single Rust Core round-trip.
    func computeIntralineBatch(
        pairs: [IntralinePairInput]
    ) -> [ComputedIntralinePairPayload]? {
        guard !pairs.isEmpty else { return [] }
        let call: Result<EditorComputeIntralineBatchPayload, CoreCallError> = executeResult(
            command: "editor.compute_intraline_batch",
            payload: EditorComputeIntralineBatchRequest(pairs: pairs)
        )
        switch call {
        case .success(let payload):
            return payload.results
        case .failure(let error):
            NSLog("Editor intraline batch failed [%@]: %@", error.code, error.message)
            return nil
        }
    }
}
