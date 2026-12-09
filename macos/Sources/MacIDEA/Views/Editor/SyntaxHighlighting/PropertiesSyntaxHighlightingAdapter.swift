import AppKit

/// Highlights Java properties keys, values, continuations, and line comments.
enum PropertiesSyntaxHighlightingAdapter {
    private static let numberExpression = SyntaxHighlightingLineScan.expression(
        #"(?<![A-Za-z0-9_.-])[-+]?(?:\d[\d_]*(?:\.\d[\d_]*)?)(?![A-Za-z0-9_.-])"#
    )
    private static let booleanExpression = SyntaxHighlightingLineScan.expression(
        #"(?<![A-Za-z0-9_.-])(?:true|false)(?![A-Za-z0-9_.-])"#,
        options: [.caseInsensitive]
    )

    static func apply(to storage: NSTextStorage, palette: SyntaxHighlightingPalette, range target: NSRange) {
        let source = storage.string as NSString
        let scanLimit = min(NSMaxRange(target), source.length)
        var lineStart = logicalStart(for: target.location, in: source)
        var continuation = false

        while lineStart < source.length && (lineStart < scanLimit || continuation) {
            let lineRange = source.lineRange(for: NSRange(location: lineStart, length: 0))
            let contentRange = SyntaxHighlightingLineScan.lineContentRange(in: source, lineRange: lineRange)
            let trimmed = SyntaxHighlightingLineScan.trimmedRange(in: source, range: contentRange)
            let highlightRange = NSMaxRange(lineRange) > target.location
                ? lineRange
                : NSRange(location: target.location, length: 0)
            if highlightRange.length > 0 {
                // Continuation changes can propagate past the dirty range, so
                // reset each affected line before applying its current tokens.
                storage.addAttribute(.foregroundColor, value: palette.text, range: lineRange)
            }
            guard trimmed.length > 0 else {
                continuation = false
                lineStart = NSMaxRange(lineRange)
                continue
            }

            if continuation {
                SyntaxHighlightingLineScan.addColor(palette.string, to: storage, range: trimmed, limitedTo: highlightRange)
                continuation = endsWithContinuation(in: source, range: contentRange)
                lineStart = NSMaxRange(lineRange)
                continue
            }
            let first = source.character(at: trimmed.location)
            if first == 35 || first == 33 {
                SyntaxHighlightingLineScan.addColor(palette.comment, to: storage, range: trimmed, limitedTo: highlightRange)
                lineStart = NSMaxRange(lineRange)
                continue
            }

            if let separator = separatorLocation(in: source, range: trimmed) {
                let keyRange = SyntaxHighlightingLineScan.trimmedRange(in: source, range: NSRange(location: trimmed.location, length: separator - trimmed.location))
                let valueStart = SyntaxHighlightingLineScan.valueStart(in: source, after: separator, limit: NSMaxRange(trimmed))
                let valueRange = NSRange(location: valueStart, length: NSMaxRange(trimmed) - valueStart)
                SyntaxHighlightingLineScan.addColor(palette.property, to: storage, range: keyRange, limitedTo: highlightRange)
                SyntaxHighlightingLineScan.addColor(palette.string, to: storage, range: valueRange, limitedTo: highlightRange)
                let quotedRanges = SyntaxHighlightingLineScan.quotedStringRanges(in: source, range: valueRange, escapeInSingleQuotes: true)
                SyntaxHighlightingLineScan.apply(numberExpression, color: palette.number, source: source, storage: storage, range: valueRange, excluding: quotedRanges, target: highlightRange)
                SyntaxHighlightingLineScan.apply(booleanExpression, color: palette.keyword, source: source, storage: storage, range: valueRange, excluding: quotedRanges, target: highlightRange)
                continuation = endsWithContinuation(in: source, range: contentRange)
            } else {
                SyntaxHighlightingLineScan.addColor(palette.property, to: storage, range: trimmed, limitedTo: highlightRange)
                continuation = false
            }
            lineStart = NSMaxRange(lineRange)
        }
    }

    private static func logicalStart(for location: Int, in source: NSString) -> Int {
        var lineStart = source.lineRange(
            for: NSRange(location: min(max(0, location), max(0, source.length - 1)), length: 0)
        ).location
        while lineStart > 0 {
            let previousLine = source.lineRange(for: NSRange(location: lineStart - 1, length: 0))
            let previousContent = SyntaxHighlightingLineScan.lineContentRange(in: source, lineRange: previousLine)
            guard endsWithContinuation(in: source, range: previousContent) else { break }
            lineStart = previousLine.location
        }
        return lineStart
    }

    private static func separatorLocation(in source: NSString, range: NSRange) -> Int? {
        var cursor = range.location
        var sawKeyCharacter = false
        while cursor < NSMaxRange(range) {
            let character = source.character(at: cursor)
            if character == 92, cursor + 1 < NSMaxRange(range) { cursor += 2; sawKeyCharacter = true; continue }
            if character == 61 || character == 58 { return cursor }
            if SyntaxHighlightingLineScan.isWhitespace(character), sawKeyCharacter { return cursor }
            if !SyntaxHighlightingLineScan.isWhitespace(character) { sawKeyCharacter = true }
            cursor += 1
        }
        return nil
    }

    private static func endsWithContinuation(in source: NSString, range: NSRange) -> Bool {
        var cursor = NSMaxRange(range) - 1
        guard cursor >= range.location, source.character(at: cursor) == 92 else { return false }
        var backslashes = 0
        while cursor >= range.location, source.character(at: cursor) == 92 { backslashes += 1; cursor -= 1 }
        return backslashes % 2 == 1
    }
}
