import AppKit

/// Highlights dotenv assignments, interpolations, scalar values, and comments.
enum EnvSyntaxHighlightingAdapter {
    private static let numberExpression = SyntaxHighlightingLineScan.expression(
        #"(?<![A-Za-z0-9_.-])[-+]?(?:\d[\d_]*(?:\.\d[\d_]*)?)(?![A-Za-z0-9_.-])"#
    )
    private static let booleanExpression = SyntaxHighlightingLineScan.expression(
        #"(?<![A-Za-z0-9_.-])(?:true|false)(?![A-Za-z0-9_.-])"#,
        options: [.caseInsensitive]
    )
    private static let variableExpression = SyntaxHighlightingLineScan.expression(
        #"\$(?:\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*)"#
    )

    static func apply(to storage: NSTextStorage, palette: SyntaxHighlightingPalette, range target: NSRange) {
        let source = storage.string as NSString
        let scanLimit = min(NSMaxRange(target), source.length)
        var lineStart = target.location

        while lineStart < scanLimit {
            let lineRange = source.lineRange(for: NSRange(location: lineStart, length: 0))
            let contentRange = SyntaxHighlightingLineScan.lineContentRange(in: source, lineRange: lineRange)
            let trimmed = SyntaxHighlightingLineScan.trimmedRange(in: source, range: contentRange)
            guard trimmed.length > 0 else {
                lineStart = NSMaxRange(lineRange)
                continue
            }

            if source.character(at: trimmed.location) == 35 {
                SyntaxHighlightingLineScan.addColor(palette.comment, to: storage, range: trimmed, limitedTo: target)
                lineStart = NSMaxRange(lineRange)
                continue
            }

            let assignmentStart = assignmentStart(in: source, range: trimmed)
            guard let separator = firstAssignmentSeparator(in: source, from: assignmentStart, range: trimmed) else {
                SyntaxHighlightingLineScan.addColor(palette.property, to: storage, range: trimmed, limitedTo: target)
                lineStart = NSMaxRange(lineRange)
                continue
            }

            let keyRange = SyntaxHighlightingLineScan.trimmedRange(
                in: source,
                range: NSRange(location: assignmentStart, length: separator - assignmentStart)
            )
            let valueRange = SyntaxHighlightingLineScan.trimmedRange(
                in: source,
                range: NSRange(location: separator + 1, length: NSMaxRange(trimmed) - separator - 1)
            )
            SyntaxHighlightingLineScan.addColor(palette.property, to: storage, range: keyRange, limitedTo: target)

            let commentLocation = firstCommentLocation(in: source, range: valueRange)
            let valueBody = NSRange(
                location: valueRange.location,
                length: (commentLocation ?? NSMaxRange(valueRange)) - valueRange.location
            )
            SyntaxHighlightingLineScan.addColor(palette.string, to: storage, range: valueBody, limitedTo: target)
            let quotedRanges = SyntaxHighlightingLineScan.quotedStringRanges(in: source, range: valueBody, escapeInSingleQuotes: true)
            SyntaxHighlightingLineScan.apply(numberExpression, color: palette.number, source: source, storage: storage, range: valueBody, excluding: quotedRanges, target: target)
            SyntaxHighlightingLineScan.apply(booleanExpression, color: palette.keyword, source: source, storage: storage, range: valueBody, excluding: quotedRanges, target: target)
            SyntaxHighlightingLineScan.apply(variableExpression, color: palette.annotation, source: source, storage: storage, range: valueBody, target: target)
            if let commentLocation {
                SyntaxHighlightingLineScan.addColor(
                    palette.comment,
                    to: storage,
                    range: NSRange(location: commentLocation, length: NSMaxRange(contentRange) - commentLocation),
                    limitedTo: target
                )
            }
            lineStart = NSMaxRange(lineRange)
        }
    }

    private static func assignmentStart(in source: NSString, range: NSRange) -> Int {
        let exportPrefix = "export " as NSString
        guard range.length >= exportPrefix.length,
              source.substring(with: NSRange(location: range.location, length: exportPrefix.length)) == exportPrefix as String else {
            return range.location
        }
        return range.location + exportPrefix.length
    }

    private static func firstAssignmentSeparator(in source: NSString, from start: Int, range: NSRange) -> Int? {
        var cursor = start
        while cursor < NSMaxRange(range) {
            if source.character(at: cursor) == 61 { return cursor }
            cursor += 1
        }
        return nil
    }

    private static func firstCommentLocation(in source: NSString, range: NSRange) -> Int? {
        var cursor = range.location
        var inSingleQuote = false
        var inDoubleQuote = false
        while cursor < NSMaxRange(range) {
            let character = source.character(at: cursor)
            if character == 92, cursor + 1 < NSMaxRange(range) {
                cursor += 2
                continue
            }
            if character == 34, !inSingleQuote { inDoubleQuote.toggle() }
            else if character == 39, !inDoubleQuote { inSingleQuote.toggle() }
            else if character == 35,
                    !inSingleQuote,
                    !inDoubleQuote,
                    (cursor == range.location || SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor - 1))) {
                return cursor
            }
            cursor += 1
        }
        return nil
    }
}
