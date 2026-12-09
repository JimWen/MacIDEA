import AppKit

/// Highlights INI sections, assignments, scalar values, and line comments.
enum INISyntaxHighlightingAdapter {
    private static let numberExpression = SyntaxHighlightingLineScan.expression(
        #"(?<![A-Za-z0-9_.-])[-+]?(?:0x[0-9A-Fa-f_]+|0o[0-7_]+|0b[01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][-+]?\d+)?)(?![A-Za-z0-9_.-])"#
    )
    private static let booleanExpression = SyntaxHighlightingLineScan.expression(
        #"(?<![A-Za-z0-9_.-])(?:true|false|yes|no|on|off)(?![A-Za-z0-9_.-])"#,
        options: [.caseInsensitive]
    )

    static func apply(to storage: NSTextStorage, palette: SyntaxHighlightingPalette, range target: NSRange) {
        let source = storage.string as NSString
        let scanLimit = min(NSMaxRange(target), source.length)
        var lineStart = target.location

        while lineStart < scanLimit {
            let lineRange = source.lineRange(for: NSRange(location: lineStart, length: 0))
            let contentRange = SyntaxHighlightingLineScan.lineContentRange(in: source, lineRange: lineRange)
            let commentLocation = firstCommentLocation(in: source, range: contentRange)
            let bodyRange = NSRange(
                location: contentRange.location,
                length: (commentLocation ?? NSMaxRange(contentRange)) - contentRange.location
            )

            if let sectionRange = sectionNameRange(in: source, range: bodyRange) {
                SyntaxHighlightingLineScan.addColor(palette.type, to: storage, range: sectionRange, limitedTo: target)
            } else if let separator = firstAssignmentSeparator(in: source, range: bodyRange) {
                let keyRange = SyntaxHighlightingLineScan.trimmedRange(
                    in: source,
                    range: NSRange(location: bodyRange.location, length: separator - bodyRange.location)
                )
                let valueRange = SyntaxHighlightingLineScan.trimmedRange(
                    in: source,
                    range: NSRange(location: separator + 1, length: NSMaxRange(bodyRange) - separator - 1)
                )
                SyntaxHighlightingLineScan.addColor(palette.property, to: storage, range: keyRange, limitedTo: target)
                SyntaxHighlightingLineScan.addColor(palette.string, to: storage, range: valueRange, limitedTo: target)
                let quotedRanges = SyntaxHighlightingLineScan.quotedStringRanges(in: source, range: valueRange, escapeInSingleQuotes: false)
                SyntaxHighlightingLineScan.apply(
                    numberExpression,
                    color: palette.number,
                    source: source,
                    storage: storage,
                    range: valueRange,
                    excluding: quotedRanges,
                    target: target
                )
                SyntaxHighlightingLineScan.apply(
                    booleanExpression,
                    color: palette.keyword,
                    source: source,
                    storage: storage,
                    range: valueRange,
                    excluding: quotedRanges,
                    target: target
                )
            }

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

    private static func sectionNameRange(in source: NSString, range: NSRange) -> NSRange? {
        let trimmed = SyntaxHighlightingLineScan.trimmedRange(in: source, range: range)
        guard trimmed.length >= 2,
              source.character(at: trimmed.location) == 91,
              source.character(at: NSMaxRange(trimmed) - 1) == 93 else {
            return nil
        }
        return trimmed
    }

    private static func firstAssignmentSeparator(in source: NSString, range: NSRange) -> Int? {
        var cursor = range.location
        var inSingleQuote = false
        var inDoubleQuote = false
        while cursor < NSMaxRange(range) {
            let character = source.character(at: cursor)
            if character == 92, inDoubleQuote, cursor + 1 < NSMaxRange(range) {
                cursor += 2
                continue
            }
            if character == 34, !inSingleQuote {
                inDoubleQuote.toggle()
            } else if character == 39, !inDoubleQuote {
                inSingleQuote.toggle()
            } else if (character == 61 || character == 58), !inSingleQuote, !inDoubleQuote {
                return cursor
            }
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
            if character == 92, inDoubleQuote, cursor + 1 < NSMaxRange(range) {
                cursor += 2
                continue
            }
            if character == 34, !inSingleQuote {
                inDoubleQuote.toggle()
            } else if character == 39, !inDoubleQuote {
                inSingleQuote.toggle()
            } else if (character == 35 || character == 59),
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
