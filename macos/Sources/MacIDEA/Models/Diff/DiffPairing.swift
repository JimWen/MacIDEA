import Foundation

/// Aligns a block of removed lines against a block of added lines by content
/// similarity instead of position.
///
/// This mirrors `pair_diff_entries` in `rust/macidea-core/src/git.rs`: git-backed
/// diffs are paired in Rust, Local History diffs here, and both need to agree or
/// the same edit renders differently depending on where it came from.
enum DiffPairing {
    /// Largest `removed.count * added.count` product we will align. Beyond this
    /// the quadratic table costs more than the pairing is worth.
    static let maximumAlignmentCells = 4_096

    /// Minimum Dice coefficient for two lines to read as a modification of each
    /// other rather than an unrelated delete plus insert.
    static let minimumPairSimilarity: Double = 0.5

    /// Line length above which bigrams are accumulated into a hash table before
    /// sorting, keeping long minified lines linear-time while preserving exact
    /// full-line Dice similarity.
    private static let hashCountThreshold = 512

    private struct CharacterBigram: Hashable, Comparable {
        let first: Character
        let second: Character

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.first == rhs.first ? lhs.second < rhs.second : lhs.first < rhs.first
        }
    }

    private struct PreparedLine {
        let trimmed: String
        let asciiBigrams: [(UInt16, Int)]?
        let unicodeBigrams: [(CharacterBigram, Int)]?
        let totalBigrams: Int

        init(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            self.trimmed = trimmed
            guard !trimmed.isEmpty else {
                asciiBigrams = nil
                unicodeBigrams = nil
                totalBigrams = 0
                return
            }
            if trimmed.utf8.allSatisfy({ $0 < 0x80 }) {
                let (counted, total) = Self.countedASCIIBigrams(for: trimmed)
                asciiBigrams = counted
                unicodeBigrams = nil
                totalBigrams = total
            } else {
                let (counted, total) = Self.countedUnicodeBigrams(for: trimmed)
                asciiBigrams = nil
                unicodeBigrams = counted
                totalBigrams = total
            }
        }

        private static func countedASCIIBigrams(for text: String) -> ([(UInt16, Int)], Int) {
            let bytes = Array(text.utf8)
            if bytes.count < 2 {
                let b = UInt16(bytes[0])
                return ([((b << 8) | b, 1)], 1)
            }
            let total = bytes.count - 1
            if bytes.count <= DiffPairing.hashCountThreshold {
                var raw: [UInt16] = []
                raw.reserveCapacity(total)
                for idx in 0..<total {
                    raw.append((UInt16(bytes[idx]) << 8) | UInt16(bytes[idx + 1]))
                }
                raw.sort()
                return (compactSorted(raw), total)
            }
            var counts: [UInt16: Int] = [:]
            for idx in 0..<total {
                let bg = (UInt16(bytes[idx]) << 8) | UInt16(bytes[idx + 1])
                counts[bg, default: 0] += 1
            }
            var counted = Array(counts)
            counted.sort { $0.0 < $1.0 }
            return (counted, total)
        }

        private static func countedUnicodeBigrams(for text: String) -> ([(CharacterBigram, Int)], Int) {
            let chars = Array(text)
            guard chars.count >= 2 else {
                return ([(CharacterBigram(first: chars[0], second: chars[0]), 1)], 1)
            }
            let total = chars.count - 1
            if chars.count <= DiffPairing.hashCountThreshold {
                var raw: [CharacterBigram] = []
                raw.reserveCapacity(total)
                for idx in 0..<total {
                    raw.append(CharacterBigram(first: chars[idx], second: chars[idx + 1]))
                }
                raw.sort()
                return (compactSorted(raw), total)
            }
            var counts: [CharacterBigram: Int] = [:]
            for idx in 0..<total {
                let bg = CharacterBigram(first: chars[idx], second: chars[idx + 1])
                counts[bg, default: 0] += 1
            }
            var counted = Array(counts)
            counted.sort { $0.0 < $1.0 }
            return (counted, total)
        }

        private static func compactSorted<T: Equatable>(_ sorted: [T]) -> [(T, Int)] {
            var compacted: [(T, Int)] = []
            compacted.reserveCapacity(sorted.count)
            for item in sorted {
                if !compacted.isEmpty && compacted[compacted.count - 1].0 == item {
                    compacted[compacted.count - 1].1 += 1
                } else {
                    compacted.append((item, 1))
                }
            }
            return compacted
        }

        func similarity(to other: PreparedLine) -> Double {
            if trimmed == other.trimmed { return 1 }
            if totalBigrams == 0 || other.totalBigrams == 0 { return 0 }
            if let left = asciiBigrams, let right = other.asciiBigrams {
                return Self.countedDice(left, totalBigrams, right, other.totalBigrams)
            }
            let left = unicodeBigrams ?? Self.asciiToUnicode(asciiBigrams ?? [])
            let right = other.unicodeBigrams ?? Self.asciiToUnicode(other.asciiBigrams ?? [])
            return Self.countedDice(left, totalBigrams, right, other.totalBigrams)
        }

        private static func asciiToUnicode(_ ascii: [(UInt16, Int)]) -> [(CharacterBigram, Int)] {
            ascii.map { bg, count in
                let first = Character(UnicodeScalar(UInt8(bg >> 8)))
                let second = Character(UnicodeScalar(UInt8(bg & 0xff)))
                return (CharacterBigram(first: first, second: second), count)
            }
        }

        private static func countedDice<T: Comparable>(
            _ left: [(T, Int)],
            _ leftTotal: Int,
            _ right: [(T, Int)],
            _ rightTotal: Int
        ) -> Double {
            let total = leftTotal + rightTotal
            guard total > 0 else { return 0 }
            var shared = 0
            var i = 0
            var j = 0
            while i < left.count && j < right.count {
                if left[i].0 == right[j].0 {
                    shared += min(left[i].1, right[j].1)
                    i += 1
                    j += 1
                } else if left[i].0 < right[j].0 {
                    i += 1
                } else {
                    j += 1
                }
            }
            return Double(2 * shared) / Double(total)
        }
    }

    /// Character-bigram Dice coefficient over the trimmed lines, in [0, 1].
    ///
    /// Bigrams tolerate the reindentation and small edits that dominate real
    /// diffs, where a prefix/suffix comparison scores a mid-line change at zero.
    static func similarity(_ left: String, _ right: String) -> Double {
        PreparedLine(left).similarity(to: PreparedLine(right))
    }

    /// Returns index pairs into `removed` and `added`. A pair with both sides set
    /// is a modification; one-sided pairs are a removal or an addition. The
    /// matching never crosses, so line numbers stay monotonic when rendered.
    static func pairs(removed: [String], added: [String]) -> [(Int?, Int?)] {
        let rows = removed.count
        let columns = added.count

        // A lone removal against a lone addition has no competing alignment, so
        // it reads as a modification however dissimilar the lines are. Applying
        // the floor here would split every single-line edit in two.
        if rows == 1, columns == 1 { return [(0, 0)] }

        if rows == 0 || columns == 0 || rows * columns > maximumAlignmentCells {
            return (0..<max(rows, columns)).map { index in
                (index < rows ? index : nil, index < columns ? index : nil)
            }
        }

        let preparedRemoved = removed.map(PreparedLine.init)
        let preparedAdded = added.map(PreparedLine.init)
        var similarities = Array(repeating: 0.0, count: rows * columns)

        // score[i][j] = best total similarity aligning removed[i...] with added[j...].
        var score = Array(
            repeating: Array(repeating: 0.0, count: columns + 1),
            count: rows + 1
        )
        for i in stride(from: rows - 1, through: 0, by: -1) {
            for j in stride(from: columns - 1, through: 0, by: -1) {
                let bestSkip = max(score[i + 1][j], score[i][j + 1])
                let value = preparedRemoved[i].similarity(to: preparedAdded[j])
                similarities[i * columns + j] = value
                let paired = value >= minimumPairSimilarity
                    ? value + score[i + 1][j + 1]
                    : -Double.infinity
                score[i][j] = max(paired, bestSkip)
            }
        }

        var result: [(Int?, Int?)] = []
        result.reserveCapacity(max(rows, columns))
        var i = 0
        var j = 0
        while i < rows, j < columns {
            let value = similarities[i * columns + j]
            let paired = value >= minimumPairSimilarity
                ? value + score[i + 1][j + 1]
                : -Double.infinity

            if paired >= score[i + 1][j], paired >= score[i][j + 1] {
                result.append((i, j))
                i += 1
                j += 1
            } else if score[i + 1][j] >= score[i][j + 1] {
                result.append((i, nil))
                i += 1
            } else {
                result.append((nil, j))
                j += 1
            }
        }
        while i < rows {
            result.append((i, nil))
            i += 1
        }
        while j < columns {
            result.append((nil, j))
            j += 1
        }

        return result
    }
}
