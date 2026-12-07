import Foundation
import MacIDEAGitModule
import SwiftUI

/// Precomputes, caches, and overlays multi-span intraline word/token change
/// highlights on paired diff lines using Rust Core's `similar` diff engine.
///
/// The SwiftUI render path calls `applyCachedWordHighlights` exclusively so
/// layout and scrolling never trigger synchronous JSON/FFI calls on the main
/// thread. Background tasks populate the bounded cache via `seedCache(from:)`
/// or a single batched `precomputeBatch(pairs:)` Rust call.
enum IntralineDiffHighlighter {
    /// Maximum line pairs submitted in a single `editor.compute_intraline_batch`
    /// FFI round-trip so large diffs never allocate oversized JSON payloads.
    static let maxBatchSize = 256

    /// Maximum unique changed pairs precomputed per diff pass. Strictly below
    /// `cacheCapacity` so precomputing one diff never evicts its own entries.
    static let maxPrecomputePairsPerDiff = 2_048

    /// Maximum entries retained in the process-wide intraline cache.
    static let cacheCapacity = 4_096

    struct LinePair: Hashable, Sendable {
        let oldLine: String
        let newLine: String
    }

    private struct CacheKey: Hashable, Sendable {
        let oldLine: String
        let newLine: String
    }

    private struct CachedRanges: Sendable {
        let left: [NSRange]
        let right: [NSRange]
    }

    private final class BoundedRangeCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [CacheKey: CachedRanges] = [:]
        private let capacity = IntralineDiffHighlighter.cacheCapacity

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return entries.count
        }

        func value(for key: CacheKey) -> CachedRanges? {
            lock.lock()
            defer { lock.unlock() }
            return entries[key]
        }

        func insert(_ value: CachedRanges, for key: CacheKey) {
            lock.lock()
            defer { lock.unlock() }
            if entries.count >= capacity {
                entries.removeAll(keepingCapacity: true)
            }
            entries[key] = value
        }

        func insertBatch(_ batch: [(CacheKey, CachedRanges)]) {
            guard !batch.isEmpty else { return }
            let bounded = batch.prefix(capacity)
            lock.lock()
            defer { lock.unlock() }
            if entries.count + bounded.count > capacity {
                entries.removeAll(keepingCapacity: true)
            }
            for (key, value) in bounded {
                if entries.count >= capacity && entries[key] == nil {
                    break
                }
                entries[key] = value
            }
        }

        func clear() {
            lock.lock()
            defer { lock.unlock() }
            entries.removeAll(keepingCapacity: false)
        }
    }

    private static let cache = BoundedRangeCache()

    /// Current entry count in the bounded intraline cache (intended for tests).
    static var cachedEntryCount: Int {
        cache.count
    }

    /// Clears the in-memory intraline highlight cache (intended for tests).
    static func clearCache() {
        cache.clear()
    }

    /// Seeds the intraline cache directly from a background `editor.compute_diff`
    /// response so File Comparison views require zero follow-up FFI work.
    static func seedCache(from computed: RustCoreBridge.ComputedDiffPayload) {
        var batch: [(CacheKey, CachedRanges)] = []
        batch.reserveCapacity(min(computed.rows.count, maxPrecomputePairsPerDiff))
        for row in computed.rows where row.kind == "changed" {
            guard batch.count < maxPrecomputePairsPerDiff else { break }
            guard let left = row.left, let right = row.right, left != right else { continue }
            let leftRanges = (row.leftChanges ?? []).map(\.nsRange).filter { $0.length > 0 }
            let rightRanges = (row.rightChanges ?? []).map(\.nsRange).filter { $0.length > 0 }
            batch.append((
                CacheKey(oldLine: left, newLine: right),
                CachedRanges(left: leftRanges, right: rightRanges)
            ))
        }
        cache.insertBatch(batch)
    }

    /// Returns the first changed `(oldLine, newLine)` pair within the first
    /// `maxPrecomputePairsPerDiff` unique changed rows that is not yet cached,
    /// or `nil` once that bounded budget is populated.
    static func firstUncachedChangedPair(
        in displayRows: [DiffDisplayRow],
        kinds: [DiffRowKind]
    ) -> LinePair? {
        var seen: Set<CacheKey> = []
        for (displayIndex, displayRow) in displayRows.enumerated() {
            guard case let .row(row, _) = displayRow else { continue }
            let kind = (kinds.count == displayRows.count) ? kinds[displayIndex] : row.kind
            guard kind == .changed,
                  let left = row.left,
                  let right = row.rightText,
                  left != right,
                  !left.isEmpty,
                  !right.isEmpty else {
                continue
            }
            let key = CacheKey(oldLine: left, newLine: right)
            guard seen.insert(key).inserted else { continue }
            if cache.value(for: key) == nil {
                return LinePair(oldLine: left, newLine: right)
            }
            if seen.count >= maxPrecomputePairsPerDiff {
                break
            }
        }
        return nil
    }

    /// Collects up to `maxPrecomputePairsPerDiff` unique changed
    /// `(oldLine, newLine)` pairs from `displayRows` not yet present in cache.
    static func uncachedChangedPairs(
        in displayRows: [DiffDisplayRow],
        kinds: [DiffRowKind]
    ) -> [LinePair] {
        var seen: Set<CacheKey> = []
        var missing: [LinePair] = []
        for (displayIndex, displayRow) in displayRows.enumerated() {
            guard case let .row(row, _) = displayRow else { continue }
            let kind = (kinds.count == displayRows.count) ? kinds[displayIndex] : row.kind
            guard kind == .changed,
                  let left = row.left,
                  let right = row.rightText,
                  left != right,
                  !left.isEmpty,
                  !right.isEmpty else {
                continue
            }
            let key = CacheKey(oldLine: left, newLine: right)
            guard seen.insert(key).inserted else { continue }
            if cache.value(for: key) == nil {
                missing.append(LinePair(oldLine: left, newLine: right))
            }
            if seen.count >= maxPrecomputePairsPerDiff {
                break
            }
        }
        return missing
    }

    /// Precomputes multi-span intraline word ranges for up to
    /// `maxPrecomputePairsPerDiff` unique uncached `pairs` using chunked
    /// `maxBatchSize` Rust Core round-trips off the main thread.
    /// Returns `true` when at least one new entry was cached.
    @discardableResult
    static func precomputeBatch(
        pairs: [LinePair]
    ) -> Bool {
        guard !pairs.isEmpty else { return false }
        var seen: Set<CacheKey> = []
        var uncached: [LinePair] = []
        uncached.reserveCapacity(min(pairs.count, maxPrecomputePairsPerDiff))
        for pair in pairs {
            guard uncached.count < maxPrecomputePairsPerDiff else { break }
            guard pair.oldLine != pair.newLine, !pair.oldLine.isEmpty, !pair.newLine.isEmpty else {
                continue
            }
            let key = CacheKey(oldLine: pair.oldLine, newLine: pair.newLine)
            guard seen.insert(key).inserted else { continue }
            if cache.value(for: key) == nil {
                uncached.append(pair)
            }
        }
        guard !uncached.isEmpty else { return false }

        let bridge = RustCoreBridge()
        var startIndex = 0
        while startIndex < uncached.count {
            let endIndex = min(startIndex + maxBatchSize, uncached.count)
            let chunk = Array(uncached[startIndex..<endIndex])
            let bridgePairs = chunk.map {
                RustCoreBridge.IntralinePairInput(oldLine: $0.oldLine, newLine: $0.newLine)
            }
            let batchResults = bridge.computeIntralineBatch(pairs: bridgePairs)
            var entries: [(CacheKey, CachedRanges)] = []
            entries.reserveCapacity(chunk.count)
            if let batchResults, batchResults.count == chunk.count {
                for (pair, result) in zip(chunk, batchResults) {
                    let leftRanges = result.leftChanges.map(\.nsRange).filter { $0.length > 0 }
                    let rightRanges = result.rightChanges.map(\.nsRange).filter { $0.length > 0 }
                    entries.append((
                        CacheKey(oldLine: pair.oldLine, newLine: pair.newLine),
                        CachedRanges(left: leftRanges, right: rightRanges)
                    ))
                }
            } else {
                for pair in chunk {
                    let fallback = fallbackPrefixSuffixRanges(oldLine: pair.oldLine, newLine: pair.newLine)
                    entries.append((
                        CacheKey(oldLine: pair.oldLine, newLine: pair.newLine),
                        CachedRanges(left: fallback.left, right: fallback.right)
                    ))
                }
            }
            cache.insertBatch(entries)
            startIndex = endIndex
        }
        return true
    }

    /// O(1) cache-only lookup for the UI render path. Never invokes Rust FFI.
    static func cachedUTF16Ranges(
        oldLine: String,
        newLine: String
    ) -> (left: [NSRange], right: [NSRange])? {
        if oldLine == newLine {
            return ([], [])
        }
        if oldLine.isEmpty {
            let rightLen = newLine.utf16.count
            return ([], rightLen > 0 ? [NSRange(location: 0, length: rightLen)] : [])
        }
        if newLine.isEmpty {
            let leftLen = oldLine.utf16.count
            return (leftLen > 0 ? [NSRange(location: 0, length: leftLen)] : [], [])
        }
        guard let cached = cache.value(for: CacheKey(oldLine: oldLine, newLine: newLine)) else {
            return nil
        }
        return (cached.left, cached.right)
    }

    /// Computes (if uncached) and returns exact UTF-16 changed token spans for
    /// both `oldLine` and `newLine`. Intended for off-main-thread callers and
    /// tests — UI views must use `applyCachedWordHighlights`.
    static func changedUTF16Ranges(
        oldLine: String,
        newLine: String
    ) -> (left: [NSRange], right: [NSRange]) {
        if let hit = cachedUTF16Ranges(oldLine: oldLine, newLine: newLine) {
            return hit
        }
        _ = precomputeBatch(pairs: [LinePair(oldLine: oldLine, newLine: newLine)])
        return cachedUTF16Ranges(oldLine: oldLine, newLine: newLine) ?? ([], [])
    }

    /// Applies cached multi-span intraline word-change highlight backgrounds
    /// onto an already syntax-highlighted `AttributedString` without performing
    /// any synchronous FFI/JSON work on the render thread.
    static func applyCachedWordHighlights(
        to base: AttributedString,
        text: String,
        comparing otherText: String?,
        side: DiffSide
    ) -> AttributedString {
        guard let otherText else { return base }
        let pair: (left: [NSRange], right: [NSRange])?
        switch side {
        case .left:
            pair = cachedUTF16Ranges(oldLine: text, newLine: otherText)
        case .right:
            pair = cachedUTF16Ranges(oldLine: otherText, newLine: text)
        }
        guard let pair else { return base }
        let ranges = side == .left ? pair.left : pair.right
        return applyRanges(ranges, to: base, text: text, side: side)
    }

    /// Computes (if needed) and applies multi-span intraline word highlights.
    /// Prefer `precomputeBatch` + `applyCachedWordHighlights` in SwiftUI views.
    static func applyWordHighlights(
        to base: AttributedString,
        text: String,
        comparing otherText: String?,
        side: DiffSide
    ) -> AttributedString {
        guard let otherText else { return base }
        let ranges: [NSRange]
        switch side {
        case .left:
            ranges = changedUTF16Ranges(oldLine: text, newLine: otherText).left
        case .right:
            ranges = changedUTF16Ranges(oldLine: otherText, newLine: text).right
        }
        return applyRanges(ranges, to: base, text: text, side: side)
    }

    private static func applyRanges(
        _ ranges: [NSRange],
        to base: AttributedString,
        text: String,
        side: DiffSide
    ) -> AttributedString {
        guard !ranges.isEmpty else { return base }

        let highlightColor = side == .left
            ? Color.red.opacity(0.38)
            : Color.green.opacity(0.34)
        var result = base
        let utf16Length = text.utf16.count

        for nsRange in ranges {
            guard nsRange.location >= 0,
                  nsRange.length > 0,
                  nsRange.location + nsRange.length <= utf16Length,
                  let stringRange = Range(nsRange, in: text),
                  let start = AttributedString.Index(stringRange.lowerBound, within: result),
                  let end = AttributedString.Index(stringRange.upperBound, within: result),
                  start < end else {
                continue
            }
            result[start..<end].backgroundColor = highlightColor
        }

        return result
    }

    private static func fallbackPrefixSuffixRanges(
        oldLine: String,
        newLine: String
    ) -> (left: [NSRange], right: [NSRange]) {
        let oldScalars = Array(oldLine.unicodeScalars)
        let newScalars = Array(newLine.unicodeScalars)
        let shared = min(oldScalars.count, newScalars.count)
        var prefix = 0
        while prefix < shared, oldScalars[prefix] == newScalars[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < shared - prefix,
              oldScalars[oldScalars.count - 1 - suffix] == newScalars[newScalars.count - 1 - suffix] {
            suffix += 1
        }

        let prefixUTF16 = oldScalars[..<prefix].reduce(0) { $0 + $1.utf16.count }
        let oldEndUTF16 = oldScalars[..<(oldScalars.count - suffix)].reduce(0) { $0 + $1.utf16.count }
        let newEndUTF16 = newScalars[..<(newScalars.count - suffix)].reduce(0) { $0 + $1.utf16.count }

        let left = prefixUTF16 < oldEndUTF16
            ? [NSRange(location: prefixUTF16, length: oldEndUTF16 - prefixUTF16)]
            : []
        let right = prefixUTF16 < newEndUTF16
            ? [NSRange(location: prefixUTF16, length: newEndUTF16 - prefixUTF16)]
            : []
        return (left, right)
    }
}
