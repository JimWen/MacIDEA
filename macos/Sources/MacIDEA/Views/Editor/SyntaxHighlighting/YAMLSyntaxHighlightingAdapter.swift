import AppKit

/// Performs lightweight, single-pass UTF-16 YAML tokenization without a parser
/// or per-line regex bridging overhead.
enum YAMLSyntaxHighlightingAdapter {
    /// Lexer state cached after a physical line; `nil` means normal YAML content.
    private struct CachedBlockScalarState {
        let indent: Int?
    }

    private static let blockScalarStateAttribute = NSAttributedString.Key("macidea.yaml.block-scalar-state")
    private static let normalStateNumber = NSNumber(value: -1)
    private static let indentStateNumbers: [NSNumber] = (0...64).map { NSNumber(value: $0) }

    private static func internedStateNumber(_ indent: Int?) -> NSNumber {
        guard let indent else { return normalStateNumber }
        if indent >= 0 && indent < indentStateNumbers.count {
            return indentStateNumbers[indent]
        }
        return NSNumber(value: indent)
    }

    @discardableResult
    static func apply(to storage: NSTextStorage, palette: SyntaxHighlightingPalette, range target: NSRange) -> Int {
        let source = storage.mutableString
        let reader = SyntaxUTF16Reader(source)
        guard source.length > 0 else { return 0 }
        let scanStart = SyntaxHighlightingLineScan.lineRange(containing: target.location, in: source).location
        let requiredEnd = NSMaxRange(SyntaxHighlightingLineScan.lineRange(containing: max(target.location, NSMaxRange(target) - 1), in: source))
        let cachedStateBeforeTarget = cachedBlockScalarIndent(at: scanStart - 1, in: storage)
        let shouldConverge = cachedBlockScalarIndent(afterLineEndingAt: requiredEnd, in: storage) != nil
        var blockScalarIndent = cachedStateBeforeTarget?.indent
        var scannedLineCount = 0

        // Coalesce contiguous lines sharing the same exit state into a single
        // attribute run so large documents keep O(1) incremental resumes without
        // fragmenting NSTextStorage into one run per line.
        var pendingStateStart = -1
        var pendingStateEnd = -1
        var pendingStateIndent: Int?
        func flushPendingState() {
            guard pendingStateStart >= 0, pendingStateEnd > pendingStateStart else { return }
            storage.addAttribute(
                blockScalarStateAttribute,
                value: internedStateNumber(pendingStateIndent),
                range: NSRange(location: pendingStateStart, length: pendingStateEnd - pendingStateStart)
            )
            pendingStateStart = -1
            pendingStateEnd = -1
        }
        func recordLineState(_ indent: Int?, for lineRange: NSRange) {
            guard lineRange.length > 0 else { return }
            if pendingStateStart >= 0,
               pendingStateEnd == lineRange.location,
               pendingStateIndent == indent {
                pendingStateEnd = NSMaxRange(lineRange)
            } else {
                flushPendingState()
                pendingStateStart = lineRange.location
                pendingStateEnd = NSMaxRange(lineRange)
                pendingStateIndent = indent
            }
        }

        // Line-ending attributes move with NSTextStorage edits, so an unchanged
        // predecessor restores state in O(1) and rescanning stops after convergence.
        if cachedStateBeforeTarget == nil, scanStart > 0 {
            var prefixLineStart = 0
            while prefixLineStart < scanStart {
                let lineRange = source.lineRange(for: NSRange(location: prefixLineStart, length: 0))
                scanLine(
                    in: reader,
                    lineRange: lineRange,
                    blockScalarIndent: &blockScalarIndent,
                    emit: nil
                )
                recordLineState(blockScalarIndent, for: lineRange)
                prefixLineStart = NSMaxRange(lineRange)
                scannedLineCount += 1
            }
            flushPendingState()
        }

        storage.removeAttribute(
            blockScalarStateAttribute,
            range: NSRange(location: scanStart, length: max(0, requiredEnd - scanStart))
        )

        var lineStart = scanStart
        while lineStart < source.length {
            let lineRange = source.lineRange(for: NSRange(location: lineStart, length: 0))
            let cachedExitState = cachedBlockScalarIndent(after: lineRange, in: storage)
            storage.addAttribute(.foregroundColor, value: palette.text, range: lineRange)
            scanLine(in: reader, lineRange: lineRange, blockScalarIndent: &blockScalarIndent) { role, range in
                storage.addAttribute(.foregroundColor, value: palette.color(for: role), range: range)
            }
            recordLineState(blockScalarIndent, for: lineRange)
            scannedLineCount += 1
            lineStart = NSMaxRange(lineRange)
            if shouldStop(
                after: lineRange,
                requiredEnd: requiredEnd,
                shouldConverge: shouldConverge,
                cachedExitState: cachedExitState,
                blockScalarIndent: blockScalarIndent
            ) {
                break
            }
        }
        flushPendingState()
        return scannedLineCount
    }

    static func scanLine(
        in source: SyntaxUTF16Reader,
        lineRange: NSRange,
        blockScalarIndent: inout Int?,
        continuing: Bool = false,
        resume: ((Int, UInt32) -> Void)? = nil,
        emit: ((SyntaxHighlightingColorRole, NSRange) -> Void)?
    ) {
        let content = SyntaxHighlightingLineScan.lineContentRange(in: source.raw, lineRange: lineRange)
        if continuing, let indent = blockScalarIndent {
            emit?(.string, content)
            source.recordPageStates(in: content, after: content.location, state: UInt32(indent + 1), record: resume)
            return
        }
        let indentation = indentationLength(in: source, range: content)
        if let scalarIndent = blockScalarIndent {
            if indentation > scalarIndent || isBlank(in: source, range: content) {
                emit?(.string, content)
                // Once indentation exceeds the header's level the entire physical
                // line is scalar content, independent of edits to its suffix.
                if indentation > scalarIndent {
                    source.recordPageStates(in: content, after: content.location + scalarIndent + 1,
                                            state: UInt32(scalarIndent + 1), record: resume)
                }
                return
            }
            blockScalarIndent = nil
        }
        let comment = firstCommentLocation(in: source, range: content)
        let body = NSRange(location: content.location, length: (comment ?? NSMaxRange(content)) - content.location)
        if let emit {
            applyLineTokens(in: body, source: source, emit: emit)
            if let comment {
                emit(.comment, NSRange(location: comment, length: NSMaxRange(content) - comment))
            }
        }
        if isBlockScalarHeader(in: source, range: body) { blockScalarIndent = indentation }
    }

    private static func applyLineTokens(
        in range: NSRange,
        source: SyntaxUTF16Reader,
        emit: (SyntaxHighlightingColorRole, NSRange) -> Void
    ) {
        let limit = NSMaxRange(range)
        guard range.location < limit else { return }

        // Explicit mapping key: `^[ \t]*\?[ \t]+(.+?)[ \t]*$`
        var leading = range.location
        while !source.cancelled, leading < limit, SyntaxHighlightingLineScan.isWhitespace(source.character(at: leading)) {
            leading += 1
        }
        if leading + 1 < limit,
           source.character(at: leading) == 63, // '?'
           SyntaxHighlightingLineScan.isWhitespace(source.character(at: leading + 1)) {
            var keyStart = leading + 1
            while !source.cancelled, keyStart < limit, SyntaxHighlightingLineScan.isWhitespace(source.character(at: keyStart)) {
                keyStart += 1
            }
            var keyEnd = limit
            while keyEnd > keyStart, SyntaxHighlightingLineScan.isWhitespace(source.character(at: keyEnd - 1)) {
                keyEnd -= 1
            }
            if keyEnd > keyStart {
                emit(.property, NSRange(location: keyStart, length: keyEnd - keyStart))
                return
            }
        }

        var cursor = range.location
        var canStartMappingKey = true

        while !source.cancelled, cursor < limit {
            if canStartMappingKey {
                canStartMappingKey = false
                if let keyResult = matchMappingKey(in: source, from: cursor, limit: limit) {
                    emit(.property, keyResult.keyRange)
                    cursor = keyResult.afterColon
                    continue
                }
            }

            let ch = source.character(at: cursor)

            if ch == 44 || ch == 123 { // ',' or '{'
                cursor += 1
                canStartMappingKey = true
                continue
            }

            if ch == 34 || ch == 39 { // '"' or '\''
                let end = scanQuotedStringEnd(in: source, from: cursor, limit: limit, quote: ch)
                emit(.string, NSRange(location: cursor, length: end - cursor))
                cursor = end
                continue
            }

            if ch == 38 || ch == 42 { // '&' or '*'
                var end = cursor + 1
                while !source.cancelled, end < limit, isAnchorChar(source.character(at: end)) {
                    end += 1
                }
                if end > cursor + 1 {
                    emit(.annotation, NSRange(location: cursor, length: end - cursor))
                    cursor = end
                    continue
                }
            }

            if ch == 33, cursor + 1 < limit, isAsciiLetter(source.character(at: cursor + 1)) { // '!'
                var end = cursor + 2
                while !source.cancelled, end < limit, isTagChar(source.character(at: end)) {
                    end += 1
                }
                emit(.annotation, NSRange(location: cursor, length: end - cursor))
                cursor = end
                continue
            }

            let hasWordBoundaryBefore = cursor == range.location || !isScalarWordChar(source.character(at: cursor - 1))
            if hasWordBoundaryBefore {
                if let keywordEnd = matchKeywordEnd(in: source, from: cursor, limit: limit) {
                    emit(.keyword, NSRange(location: cursor, length: keywordEnd - cursor))
                    cursor = keywordEnd
                    continue
                }
                if let numberEnd = matchNumberEnd(in: source, from: cursor, limit: limit) {
                    emit(.number, NSRange(location: cursor, length: numberEnd - cursor))
                    cursor = numberEnd
                    continue
                }
            }

            cursor += 1
        }
    }

    private static func matchMappingKey(
        in source: SyntaxUTF16Reader,
        from start: Int,
        limit: Int
    ) -> (keyRange: NSRange, afterColon: Int)? {
        var cursor = start
        while !source.cancelled, cursor < limit, SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor)) {
            cursor += 1
        }
        guard cursor < limit else { return nil }
        // Optional sequence dash prefix: `- key:`
        if source.character(at: cursor) == 45, // '-'
           cursor + 1 < limit,
           SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor + 1)) {
            cursor += 2
            while !source.cancelled, cursor < limit, SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor)) {
                cursor += 1
            }
            guard cursor < limit else { return nil }
        }

        let first = source.character(at: cursor)
        if first == 34 || first == 39 { // Quoted mapping key
            let end = scanQuotedStringEnd(in: source, from: cursor, limit: limit, quote: first)
            guard end > cursor + 1, source.character(at: end - 1) == first else { return nil }
            var colon = end
            while !source.cancelled, colon < limit, SyntaxHighlightingLineScan.isWhitespace(source.character(at: colon)) {
                colon += 1
            }
            guard colon < limit,
                  source.character(at: colon) == 58, // ':'
                  (colon + 1 == limit || SyntaxHighlightingLineScan.isWhitespace(source.character(at: colon + 1))) else {
                return nil
            }
            return (NSRange(location: cursor, length: end - cursor), colon + 1)
        }

        // Unquoted mapping key: cannot begin with whitespace or disallowed punctuation
        guard !isDisallowedKeyChar(first) else { return nil }
        var scan = cursor + 1
        while !source.cancelled, scan < limit {
            let ch = source.character(at: scan)
            if ch == 58 { // ':'
                if scan + 1 == limit || SyntaxHighlightingLineScan.isWhitespace(source.character(at: scan + 1)) {
                    var keyEnd = scan
                    while keyEnd > cursor, SyntaxHighlightingLineScan.isWhitespace(source.character(at: keyEnd - 1)) {
                        keyEnd -= 1
                    }
                    guard keyEnd > cursor else { return nil }
                    return (NSRange(location: cursor, length: keyEnd - cursor), scan + 1)
                }
                return nil
            }
            if isDisallowedKeyChar(ch) {
                return nil
            }
            scan += 1
        }
        return nil
    }

    private static func scanQuotedStringEnd(
        in source: SyntaxUTF16Reader,
        from start: Int,
        limit: Int,
        quote: unichar
    ) -> Int {
        var cursor = start + 1
        while !source.cancelled, cursor < limit {
            let ch = source.character(at: cursor)
            if quote == 34 {
                if ch == 92, cursor + 1 < limit { // '\\'
                    cursor += 2
                    continue
                }
                if ch == 34 { return cursor + 1 }
            } else {
                if ch == 39 {
                    if cursor + 1 < limit, source.character(at: cursor + 1) == 39 {
                        cursor += 2
                        continue
                    }
                    return cursor + 1
                }
            }
            cursor += 1
        }
        return limit
    }

    private static func matchKeywordEnd(in source: SyntaxUTF16Reader, from start: Int, limit: Int) -> Int? {
        let ch = source.character(at: start)
        let candidateEnd: Int?
        switch ch {
        case 126: // '~'
            candidateEnd = start + 1
        case 45: // '---'
            candidateEnd = matchesAscii(source, at: start, limit: limit, literal: "---") ? start + 3 : nil
        case 46: // '...'
            candidateEnd = matchesAscii(source, at: start, limit: limit, literal: "...") ? start + 3 : nil
        case 37: // '%YAML' or '%TAG'
            if matchesAsciiCaseInsensitive(source, at: start, limit: limit, lowerLiteral: "%yaml") {
                candidateEnd = start + 5
            } else if matchesAsciiCaseInsensitive(source, at: start, limit: limit, lowerLiteral: "%tag") {
                candidateEnd = start + 4
            } else {
                candidateEnd = nil
            }
        case 84, 116: // 'true'
            candidateEnd = matchesAsciiCaseInsensitive(source, at: start, limit: limit, lowerLiteral: "true") ? start + 4 : nil
        case 70, 102: // 'false'
            candidateEnd = matchesAsciiCaseInsensitive(source, at: start, limit: limit, lowerLiteral: "false") ? start + 5 : nil
        case 78, 110: // 'null'
            candidateEnd = matchesAsciiCaseInsensitive(source, at: start, limit: limit, lowerLiteral: "null") ? start + 4 : nil
        default:
            candidateEnd = nil
        }
        guard let end = candidateEnd else { return nil }
        guard end == limit || !isScalarWordChar(source.character(at: end)) else { return nil }
        return end
    }

    private static func matchNumberEnd(in source: SyntaxUTF16Reader, from start: Int, limit: Int) -> Int? {
        var cursor = start
        let first = source.character(at: cursor)
        if first == 43 || first == 45 { // '+' or '-'
            cursor += 1
            guard cursor < limit else { return nil }
        }
        let digitStart = cursor
        let ch = source.character(at: cursor)
        guard isAsciiDigit(ch) else { return nil }

        // Check 0x / 0o / 0b prefixed integers
        if ch == 48, cursor + 2 < limit {
            let prefix = source.character(at: cursor + 1)
            if prefix == 120 { // 'x'
                var end = cursor + 2
                while !source.cancelled, end < limit, isHexOrUnderscore(source.character(at: end)) { end += 1 }
                if end > cursor + 2, end == limit || !isScalarWordChar(source.character(at: end)) {
                    return end
                }
                return nil
            } else if prefix == 111 { // 'o'
                var end = cursor + 2
                while !source.cancelled, end < limit, isOctalOrUnderscore(source.character(at: end)) { end += 1 }
                if end > cursor + 2, end == limit || !isScalarWordChar(source.character(at: end)) {
                    return end
                }
                return nil
            } else if prefix == 98 { // 'b'
                var end = cursor + 2
                while !source.cancelled, end < limit, isBinaryOrUnderscore(source.character(at: end)) { end += 1 }
                if end > cursor + 2, end == limit || !isScalarWordChar(source.character(at: end)) {
                    return end
                }
                return nil
            }
        }

        cursor = digitStart + 1
        while !source.cancelled, cursor < limit, isDigitOrUnderscore(source.character(at: cursor)) {
            cursor += 1
        }
        if cursor + 1 < limit,
           source.character(at: cursor) == 46, // '.'
           isAsciiDigit(source.character(at: cursor + 1)) {
            cursor += 2
            while !source.cancelled, cursor < limit, isDigitOrUnderscore(source.character(at: cursor)) {
                cursor += 1
            }
        }
        if cursor < limit {
            let exp = source.character(at: cursor)
            if exp == 101 || exp == 69 { // 'e' or 'E'
                var expCursor = cursor + 1
                if expCursor < limit {
                    let sign = source.character(at: expCursor)
                    if sign == 43 || sign == 45 { expCursor += 1 }
                }
                if expCursor < limit, isAsciiDigit(source.character(at: expCursor)) {
                    expCursor += 1
                    while !source.cancelled, expCursor < limit, isAsciiDigit(source.character(at: expCursor)) {
                        expCursor += 1
                    }
                    cursor = expCursor
                }
            }
        }
        guard cursor == limit || !isScalarWordChar(source.character(at: cursor)) else { return nil }
        return cursor
    }

    private static func matchesAscii(_ source: SyntaxUTF16Reader, at start: Int, limit: Int, literal: StaticString) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard start + count <= limit else { return false }
        return literal.withUTF8Buffer { bytes in
            for i in 0..<count {
                if source.character(at: start + i) != unichar(bytes[i]) {
                    return false
                }
            }
            return true
        }
    }

    private static func matchesAsciiCaseInsensitive(
        _ source: SyntaxUTF16Reader,
        at start: Int,
        limit: Int,
        lowerLiteral: StaticString
    ) -> Bool {
        let count = lowerLiteral.utf8CodeUnitCount
        guard start + count <= limit else { return false }
        return lowerLiteral.withUTF8Buffer { bytes in
            for i in 0..<count {
                var unit = source.character(at: start + i)
                if unit >= 65 && unit <= 90 { unit += 32 }
                if unit != unichar(bytes[i]) {
                    return false
                }
            }
            return true
        }
    }

    private static func isAsciiLetter(_ ch: unichar) -> Bool {
        (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122)
    }

    private static func isAsciiDigit(_ ch: unichar) -> Bool {
        ch >= 48 && ch <= 57
    }

    private static func isDigitOrUnderscore(_ ch: unichar) -> Bool {
        isAsciiDigit(ch) || ch == 95
    }

    private static func isHexOrUnderscore(_ ch: unichar) -> Bool {
        isAsciiDigit(ch) || (ch >= 65 && ch <= 70) || (ch >= 97 && ch <= 102) || ch == 95
    }

    private static func isOctalOrUnderscore(_ ch: unichar) -> Bool {
        (ch >= 48 && ch <= 55) || ch == 95
    }

    private static func isBinaryOrUnderscore(_ ch: unichar) -> Bool {
        ch == 48 || ch == 49 || ch == 95
    }

    private static func isScalarWordChar(_ ch: unichar) -> Bool {
        isAsciiLetter(ch) || isAsciiDigit(ch) || ch == 95 || ch == 46 || ch == 45
    }

    private static func isAnchorChar(_ ch: unichar) -> Bool {
        isAsciiLetter(ch) || isAsciiDigit(ch) || ch == 95 || ch == 45
    }

    private static func isTagChar(_ ch: unichar) -> Bool {
        isAsciiLetter(ch) || isAsciiDigit(ch) || ch == 33 || ch == 58 || ch == 95 || ch == 45
    }

    private static func isDisallowedKeyChar(_ ch: unichar) -> Bool {
        ch == 58 || ch == 34 || ch == 39 || ch == 35 || ch == 44 || ch == 91 || ch == 93 || ch == 123 || ch == 125
    }

    private static func cachedBlockScalarIndent(
        at location: Int,
        in storage: NSTextStorage
    ) -> CachedBlockScalarState? {
        guard location >= 0, location < storage.length,
              let value = storage.attribute(
                  blockScalarStateAttribute,
                  at: location,
                  effectiveRange: nil
              ) as? NSNumber else {
            return nil
        }
        return CachedBlockScalarState(indent: value.intValue >= 0 ? value.intValue : nil)
    }

    private static func cachedBlockScalarIndent(
        after lineRange: NSRange,
        in storage: NSTextStorage
    ) -> CachedBlockScalarState? {
        cachedBlockScalarIndent(at: NSMaxRange(lineRange) - 1, in: storage)
    }

    private static func cachedBlockScalarIndent(
        afterLineEndingAt location: Int,
        in storage: NSTextStorage
    ) -> CachedBlockScalarState? {
        guard location < storage.length else { return nil }
        let source = storage.mutableString
        let nextLine = source.lineRange(for: NSRange(location: location, length: 0))
        return cachedBlockScalarIndent(after: nextLine, in: storage)
    }

    private static func shouldStop(
        after lineRange: NSRange,
        requiredEnd: Int,
        shouldConverge: Bool,
        cachedExitState: CachedBlockScalarState?,
        blockScalarIndent: Int?
    ) -> Bool {
        let lineEnd = NSMaxRange(lineRange)
        guard lineEnd >= requiredEnd else { return false }
        guard shouldConverge else { return true }
        guard lineRange.location >= requiredEnd else { return false }
        guard let cachedExitState else { return true }
        return cachedExitState.indent == blockScalarIndent
    }



    private static func firstCommentLocation(in source: SyntaxUTF16Reader, range: NSRange) -> Int? {
        var cursor = range.location
        var inSingleQuote = false
        var inDoubleQuote = false
        while !source.cancelled, cursor < NSMaxRange(range) {
            let character = source.character(at: cursor)
            if character == 92, inDoubleQuote, cursor + 1 < NSMaxRange(range) {
                cursor += 2
                continue
            }
            if character == 34, !inSingleQuote {
                inDoubleQuote.toggle()
            } else if character == 39, !inDoubleQuote {
                inSingleQuote.toggle()
            } else if character == 35,
                      !inSingleQuote,
                      !inDoubleQuote,
                      (cursor == range.location || SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor - 1))) {
                return cursor
            }
            cursor += 1
        }
        return nil
    }

    private static func isBlockScalarHeader(in source: SyntaxUTF16Reader, range: NSRange) -> Bool {
        if let separator = firstUnquotedColon(in: source, range: range) {
            var cursor = separator + 1
            while !source.cancelled, cursor < NSMaxRange(range), SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor)) {
                cursor += 1
            }
            if cursor < NSMaxRange(range) {
                let marker = source.character(at: cursor)
                if marker == 124 || marker == 62 {
                    return true
                }
            }
        }
        // Also detect sequence-item block scalars such as `- |`, `- |-`, `- >+`.
        var cursor = range.location
        while !source.cancelled, cursor < NSMaxRange(range), SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor)) {
            cursor += 1
        }
        guard cursor + 1 < NSMaxRange(range),
              source.character(at: cursor) == 45, // '-'
              SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor + 1)) else {
            return false
        }
        cursor += 2
        while !source.cancelled, cursor < NSMaxRange(range), SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor)) {
            cursor += 1
        }
        guard cursor < NSMaxRange(range) else { return false }
        let marker = source.character(at: cursor)
        return marker == 124 || marker == 62
    }

    private static func firstUnquotedColon(in source: SyntaxUTF16Reader, range: NSRange) -> Int? {
        var cursor = range.location
        var inSingleQuote = false
        var inDoubleQuote = false
        while !source.cancelled, cursor < NSMaxRange(range) {
            let character = source.character(at: cursor)
            if character == 92, inDoubleQuote, cursor + 1 < NSMaxRange(range) {
                cursor += 2
                continue
            }
            if character == 34, !inSingleQuote {
                inDoubleQuote.toggle()
            } else if character == 39, !inDoubleQuote {
                inSingleQuote.toggle()
            } else if character == 58, !inSingleQuote, !inDoubleQuote {
                return cursor
            }
            cursor += 1
        }
        return nil
    }


    private static func indentationLength(in source: SyntaxUTF16Reader, range: NSRange) -> Int {
        var cursor = range.location
        while !source.cancelled, cursor < NSMaxRange(range), SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor)) {
            cursor += 1
        }
        return cursor - range.location
    }

    private static func isBlank(in source: SyntaxUTF16Reader, range: NSRange) -> Bool {
        var cursor = range.location
        while !source.cancelled, cursor < NSMaxRange(range) {
            guard SyntaxHighlightingLineScan.isWhitespace(source.character(at: cursor)) else { return false }
            cursor += 1
        }
        return true
    }

}
