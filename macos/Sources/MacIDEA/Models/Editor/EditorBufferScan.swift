import Foundation

struct EditorTextWrapMetrics: Sendable, Equatable {
    let lineCount: Int
    let utf8ByteCount: Int
    let maxLineLength: Int
}

/// The decoder validates UTF-8 or transcodes the configured legacy encoding.
/// Traverse the resulting bytes once, keeping AppKit offsets in UTF-16.
struct EditorBufferScan: Sendable {
    let metrics: EditorTextWrapMetrics
    let endings: EditorLineEndingCounts
    let lineIndex: TextLineIndex
    var tier: EditorDocumentTier { EditorDocumentTier.classify(metrics: metrics) }

    init?(text: String) {
        var source = text
        var starts = [0]
        var units = 0, longest = 0, lf = 0, crlf = 0, cr = 0
        let valid = source.withUTF8 { bytes in
            var start = 0, offset = 0
            while offset < bytes.count {
                let byte = bytes[offset]
                offset += 1
                if byte >= 0x80 {
                    // A leading byte contributes one or two UTF-16 units.
                    if byte >= 0xc0 { units += byte >= 0xf0 ? 2 : 1 }
                    continue
                }
                units += 1
                if byte == 10 || byte == 13 {
                    longest = max(longest, offset - start - 1)
                    if byte == 10 {
                        lf += 1
                    } else if offset < bytes.count && bytes[offset] == 10 {
                        crlf += 1
                        offset += 1
                        units += 1
                    } else {
                        cr += 1
                    }
                    start = offset
                    starts.append(units)
                } else if byte == 127 || (byte < 32 && !(9...13).contains(byte)) {
                    return false
                }
            }
            longest = max(longest, bytes.count - start)
            return true
        }
        guard valid else { return nil }
        lineIndex = TextLineIndex(textLength: units, starts: starts)
        endings = EditorLineEndingCounts(lf: lf, crlf: crlf, cr: cr)
        metrics = EditorTextWrapMetrics(lineCount: lineIndex.lineCount, utf8ByteCount: source.utf8.count,
                                        maxLineLength: longest)
    }
}

/// 编辑器逻辑行索引：行终止符为 `\n` 或独立 `\r`（CRLF 只算一次），
/// 结尾换行不产生新行。模块内可见供 `MacIDEATextViewportLayout` 复用
/// 同一套行数语义。
struct TextLineIndex: Sendable {
    init(textLength: Int, starts: [Int]) {
        self.textLength = textLength
        self.starts = starts
    }

    var textLength: Int
    var starts: [Int]

    init(source: NSString) {
        let length = source.length
        textLength = length
        var starts: [Int] = []
        starts.reserveCapacity(max(16, length / 32 + 2))
        starts.append(0)
        if length > 0 {
            let chunkSize = 4_096
            withUnsafeTemporaryAllocation(of: unichar.self, capacity: chunkSize) { buffer in
                guard let base = buffer.baseAddress else { return }
                var offset = 0
                var pendingCR = false
                while offset < length {
                    let count = min(chunkSize, length - offset)
                    source.getCharacters(base, range: NSRange(location: offset, length: count))
                    var index = 0
                    if pendingCR {
                        if base[0] == 10 {
                            starts.append(offset + 1)
                            index = 1
                        } else {
                            starts.append(offset)
                        }
                        pendingCR = false
                    }
                    while index < count {
                        let unit = base[index]
                        if unit == 10 {
                            starts.append(offset + index + 1)
                            index += 1
                        } else if unit == 13 {
                            if index + 1 < count {
                                if base[index + 1] == 10 {
                                    starts.append(offset + index + 2)
                                    index += 2
                                } else {
                                    starts.append(offset + index + 1)
                                    index += 1
                                }
                            } else {
                                pendingCR = true
                                index += 1
                            }
                        } else {
                            index += 1
                        }
                    }
                    offset += count
                }
                if pendingCR {
                    starts.append(length)
                }
            }
        }
        self.starts = starts
    }

    /// Shift line starts after a single-line insert/delete. Returns false when
    /// the replaced range crossed a line break and the index must be rebuilt.
    mutating func applySingleLineEdit(replacedRange: NSRange, insertedLength: Int) -> Bool {
        let replacedEnd = NSMaxRange(replacedRange)
        if starts.contains(where: { $0 > replacedRange.location && $0 <= replacedEnd }) {
            return false
        }
        let delta = insertedLength - replacedRange.length
        guard delta != 0 else { return true }
        textLength = max(0, textLength + delta)
        for index in starts.indices where starts[index] > replacedRange.location {
            starts[index] += delta
        }
        return true
    }

    var lineCount: Int {
        guard textLength > 0, starts.last == textLength else { return starts.count }
        return max(1, starts.count - 1)
    }

    func characterOffset(forLine line: Int) -> Int {
        starts[min(max(0, line), starts.count - 1)]
    }

    func lineNumber(at location: Int) -> Int {
        let safeLocation = min(max(0, location), textLength)
        var lowerBound = 0
        var upperBound = starts.count
        while lowerBound < upperBound {
            let midpoint = (lowerBound + upperBound) / 2
            if starts[midpoint] <= safeLocation {
                lowerBound = midpoint + 1
            } else {
                upperBound = midpoint
            }
        }
        return max(0, lowerBound - 1)
    }

    func lineRange(forLine line: Int) -> NSRange {
        let safeLine = min(max(0, line), starts.count - 1)
        let start = starts[safeLine]
        let end = safeLine + 1 < starts.count ? starts[safeLine + 1] : textLength
        return NSRange(location: start, length: max(0, end - start))
    }
}
