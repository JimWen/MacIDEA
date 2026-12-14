import AppKit
import MacIDEACoreContracts

/// Single-pass lexical highlighter for source languages not handled by a
/// dedicated structured-config adapter.
///
/// Consuming strings and comments atomically in one left-to-right pass ensures
/// comment markers inside string literals (for example `"return // marker"` or
/// `"return # marker"`) stay string-colored and keywords inside comments or
/// strings are never mis-colored. Lexical profiles are supplied declaratively
/// by `LanguageSyntaxProfileRegistry` (built-in highlight-only profiles and
/// activated official language plugins). Line-ending state is cached on
/// `NSTextStorage` so incremental edits resume in O(1) and stop scanning once
/// multiline state converges.
enum GenericSyntaxHighlightingAdapter {
    enum LexerState: Equatable, Sendable {
        case normal
        case blockComment(depth: Int)
        case customBlockComment
        case backtickString
        case tripleDoubleString
        case tripleSingleString
        case rustDoubleString
        case rustRawString(hashes: Int)
        case markdownFence(length: Int, tildes: Bool)

        // First-party editable buffers are bounded at 20 MiB, leaving the low
        // 27 bits sufficient for nesting depth, raw hashes and fence length.
        var packed: UInt32 {
            switch self {
            case .normal: 0
            case .blockComment(let n): 1 << 27 | UInt32(n)
            case .customBlockComment: 2 << 27
            case .backtickString: 3 << 27
            case .tripleDoubleString: 4 << 27
            case .tripleSingleString: 5 << 27
            case .rustDoubleString: 6 << 27
            case .rustRawString(let n): 7 << 27 | UInt32(n)
            case .markdownFence(let n, let tildes): (tildes ? 9 : 8) << 27 | UInt32(n)
            }
        }

        init(packed: UInt32) {
            let count = Int(packed & ((1 << 27) - 1))
            switch packed >> 27 {
            case 1: self = .blockComment(depth: count)
            case 2: self = .customBlockComment
            case 3: self = .backtickString
            case 4: self = .tripleDoubleString
            case 5: self = .tripleSingleString
            case 6: self = .rustDoubleString
            case 7: self = .rustRawString(hashes: count)
            case 8, 9: self = .markdownFence(length: count, tildes: packed >> 27 == 9)
            default: self = .normal
            }
        }
    }

    private static let multilineStateAttribute = NSAttributedString.Key("macidea.generic.multiline-state")
    private static let internLock = NSLock()
    private nonisolated(unsafe) static var internedStateTokens: [String: NSString] = [:]

    private static func internedStateToken(profileTag: String, state: LexerState) -> NSString {
        let key = "\(profileTag)|\(state.packed)"
        internLock.lock()
        defer { internLock.unlock() }
        if let existing = internedStateTokens[key] {
            return existing
        }
        if internedStateTokens.count >= 512 {
            internedStateTokens.removeAll(keepingCapacity: true)
        }
        let token = key as NSString
        internedStateTokens[key] = token
        return token
    }

    @discardableResult
    static func apply(
        to storage: NSTextStorage,
        palette: SyntaxHighlightingPalette,
        range target: NSRange,
        fileExtension: String = "",
        fileName: String? = nil
    ) -> Int {
        let source = storage.mutableString
        guard source.length > 0, target.length > 0 else { return 0 }

        let profile = LanguageSyntaxProfileRegistry.shared.profile(
            forFileName: fileName,
            fileExtension: fileExtension
        )
        let profileTag = profile.languageID
        let scanStart = SyntaxHighlightingLineScan.lineRange(containing: target.location, in: source).location
        let requiredEnd = NSMaxRange(SyntaxHighlightingLineScan.lineRange(containing: max(target.location, NSMaxRange(target) - 1), in: source))

        let enrichment = LanguageSyntaxProfileRegistry.shared.enrichment(for: profile.languageID)
        let reader = SyntaxUTF16Reader(source)
        let rules = Rules(profile: profile, enrichment: enrichment)
        let cachedBeforeTarget = cachedState(at: scanStart - 1, profileTag: profileTag, in: storage)
        let shouldConverge = cachedState(afterLineEndingAt: requiredEnd, profileTag: profileTag, in: storage) != nil
        var state = cachedBeforeTarget ?? .normal
        var scannedLineCount = 0

        // Coalesce contiguous lines sharing the same exit state into a single
        // attribute run so large files avoid per-line NSRLEArray fragmentation.
        var pendingStateStart = -1
        var pendingStateEnd = -1
        var pendingState: LexerState = .normal
        func flushPendingState() {
            guard pendingStateStart >= 0, pendingStateEnd > pendingStateStart else { return }
            storage.addAttribute(
                multilineStateAttribute,
                value: internedStateToken(profileTag: profileTag, state: pendingState),
                range: NSRange(location: pendingStateStart, length: pendingStateEnd - pendingStateStart)
            )
            pendingStateStart = -1
            pendingStateEnd = -1
        }
        func recordLineState(_ exitState: LexerState, for lineRange: NSRange) {
            guard lineRange.length > 0 else { return }
            if pendingStateStart >= 0,
               pendingStateEnd == lineRange.location,
               pendingState == exitState {
                pendingStateEnd = NSMaxRange(lineRange)
            } else {
                flushPendingState()
                pendingStateStart = lineRange.location
                pendingStateEnd = NSMaxRange(lineRange)
                pendingState = exitState
            }
        }

        if cachedBeforeTarget == nil, scanStart > 0 {
            var prefixLineStart = 0
            while prefixLineStart < scanStart {
                let range = source.lineRange(for: NSRange(location: prefixLineStart, length: 0))
                scanLine(
                    in: reader,
                    lineRange: range,
                    rules: rules,
                    emit: nil,
                    state: &state
                )
                recordLineState(state, for: range)
                prefixLineStart = NSMaxRange(range)
                scannedLineCount += 1
            }
            flushPendingState()
        }

        storage.removeAttribute(
            multilineStateAttribute,
            range: NSRange(location: scanStart, length: max(0, requiredEnd - scanStart))
        )

        var lineStart = scanStart
        while lineStart < source.length {
            let range = source.lineRange(for: NSRange(location: lineStart, length: 0))
            let cachedExit = cachedState(after: range, profileTag: profileTag, in: storage)
            storage.addAttribute(.foregroundColor, value: palette.text, range: range)
            scanLine(
                in: reader,
                lineRange: range,
                rules: rules,
                emit: { role, range in storage.addAttribute(.foregroundColor, value: palette.color(for: role), range: range) },
                state: &state
            )
            recordLineState(state, for: range)
            scannedLineCount += 1
            lineStart = NSMaxRange(range)

            if shouldStop(
                after: range,
                requiredEnd: requiredEnd,
                shouldConverge: shouldConverge,
                cachedExitState: cachedExit,
                currentState: state
            ) {
                break
            }
        }
        flushPendingState()
        return scannedLineCount
    }

    static func apply(
        _ expression: NSRegularExpression,
        color: NSColor,
        storage: NSTextStorage,
        range: NSRange
    ) {
        expression.enumerateMatches(in: storage.string, range: range) { match, _, _ in
            guard let match else { return }
            storage.addAttribute(.foregroundColor, value: color, range: match.range)
        }
    }

    struct Rules: Sendable {
        let profile: LanguageSyntaxProfile
        let enrichment: LanguageSyntaxEnrichment
        let customOpen: [UInt16]
        let customClose: [UInt16]

        init(profile: LanguageSyntaxProfile, enrichment: LanguageSyntaxEnrichment) {
            self.profile = profile
            self.enrichment = enrichment
            customOpen = profile.blockCommentStart == "/*" ? [] : Array((profile.blockCommentStart ?? "").utf16)
            customClose = Array((profile.blockCommentEnd ?? "").utf16)
        }
    }

    static func scanLine(
        in source: SyntaxUTF16Reader,
        lineRange: NSRange,
        rules: Rules,
        continuing: Bool = false,
        resume: ((Int, UInt32) -> Void)? = nil,
        emit: ((SyntaxHighlightingColorRole, NSRange) -> Void)?,
        state: inout LexerState
    ) {
        let profile = rules.profile
        let enrichment = rules.enrichment
        let contentRange = SyntaxHighlightingLineScan.lineContentRange(in: source.raw, lineRange: lineRange)
        let contentEnd = NSMaxRange(contentRange)
        var limit: Int { source.cancelled ? 0 : contentEnd }
        var cursor = contentRange.location
        var awaitingFunctionName = false
        var awaitingTypeName = false
        var receiverParenDepth = 0
        var inGoReceiver = false
        var lastSignificantUnit: unichar = 0

        if profile.languageID == "markdown" {
            if continuing, case .markdownFence = state {
                emit?(.string, contentRange)
                source.recordPageStates(in: contentRange, after: cursor, state: state.packed, record: resume)
                return
            }
            var marker = cursor
            while marker < min(limit, cursor + 3), source.character(at: marker) == 32 { marker += 1 }
            let unit = marker < limit ? source.character(at: marker) : 0
            var end = marker
            if unit == 96 || unit == 126 {
                while end < limit, source.character(at: end) == unit { end += 1 }
            }
            if case .markdownFence(let length, let tildes) = state {
                emit?(.string, contentRange)
                if unit != (tildes ? 126 : 96) || end - marker < length {
                    source.recordPageStates(in: contentRange, after: end + 1, state: state.packed, record: resume)
                }
                if unit == (tildes ? 126 : 96), end - marker >= length,
                   (end..<limit).allSatisfy({ SyntaxHighlightingLineScan.isWhitespace(source.character(at: $0)) }) {
                    state = .normal
                }
                return
            }
            if state == .normal, end - marker >= 3 {
                emit?(.string, contentRange)
                state = .markdownFence(length: end - marker, tildes: unit == 126)
                return
            }
        }

        var markdownClosingRuns: [Int: Int]?
        while cursor < limit {
            switch state {
            case .blockComment(var depth):
                let start = cursor
                let canResume = resume != nil && !awaitingFunctionName && !awaitingTypeName && !inGoReceiver && lastSignificantUnit == 0
                while cursor < limit {
                    if canResume, cursor % SparseSyntaxIndex.stride == 0 {
                        resume?(cursor, LexerState.blockComment(depth: depth).packed)
                    }
                    let ch = source.character(at: cursor)
                    if profile.supportsNestedBlockComments,
                       ch == 47, cursor + 1 < limit, source.character(at: cursor + 1) == 42 {
                        depth += 1
                        cursor += 2
                        continue
                    }
                    if ch == 42, cursor + 1 < limit, source.character(at: cursor + 1) == 47 {
                        depth -= 1
                        cursor += 2
                        if depth == 0 {
                            state = .normal
                            break
                        }
                        continue
                    }
                    cursor += 1
                }
                if depth > 0 { state = .blockComment(depth: depth) }
                emit?(.comment, NSRange(location: start, length: cursor - start))
                continue

            case .customBlockComment:
                let start = cursor
                let closeUnits = rules.customClose
                if closeUnits.isEmpty {
                    cursor = limit
                    state = .normal
                } else {
                    let canResume = resume != nil && !awaitingFunctionName && !awaitingTypeName && !inGoReceiver && lastSignificantUnit == 0
                    while cursor < limit {
                        // An edit just past a checkpoint can complete a closer
                        // that starts before it (for example "-->" across pages).
                        if canResume, cursor % SparseSyntaxIndex.stride == 0,
                           (cursor == contentRange.location || !closeUnits.dropLast().contains(source.character(at: cursor - 1))) {
                            resume?(cursor, LexerState.customBlockComment.packed)
                        }
                        if matchesUnits(closeUnits, in: source, at: cursor, limit: limit) {
                            cursor += closeUnits.count
                            state = .normal
                            break
                        }
                        cursor += 1
                    }
                }
                emit?(.comment, NSRange(location: start, length: cursor - start))
                continue

            case .backtickString:
                let start = cursor
                while cursor < limit {
                    let ch = source.character(at: cursor)
                    if profile.backtickAllowsEscape, ch == 92, cursor + 1 < limit {
                        cursor += 2
                        continue
                    }
                    cursor += 1
                    if ch == 96 {
                        state = .normal
                        break
                    }
                }
                emit?(.string, NSRange(location: start, length: cursor - start))
                continue

            case .tripleDoubleString, .tripleSingleString:
                let quote: unichar = state == .tripleDoubleString ? 34 : 39
                let start = cursor
                while cursor < limit {
                    let ch = source.character(at: cursor)
                    if ch == 92, cursor + 1 < limit {
                        cursor += 2
                        continue
                    }
                    if ch == quote,
                       cursor + 2 < limit,
                       source.character(at: cursor + 1) == quote,
                       source.character(at: cursor + 2) == quote {
                        cursor += 3
                        state = .normal
                        break
                    }
                    cursor += 1
                }
                emit?(.string, NSRange(location: start, length: cursor - start))
                continue

            case .rustDoubleString:
                let start = cursor
                while cursor < limit {
                    let ch = source.character(at: cursor)
                    if ch == 92, cursor + 1 < limit {
                        cursor += 2
                        continue
                    }
                    cursor += 1
                    if ch == 34 {
                        state = .normal
                        break
                    }
                }
                emit?(.string, NSRange(location: start, length: cursor - start))
                continue

            case .rustRawString(let hashes):
                let start = cursor
                while cursor < limit {
                    if source.character(at: cursor) == 34,
                       matchesHashCount(hashes, in: source, at: cursor + 1, limit: limit) {
                        cursor += 1 + hashes
                        state = .normal
                        break
                    }
                    cursor += 1
                }
                emit?(.string, NSRange(location: start, length: cursor - start))
                continue

            case .normal, .markdownFence:
                break
            }

            let ch = source.character(at: cursor)

            // Custom block comment delimiters such as HTML/XML `<!-- ... -->`
            if !rules.customOpen.isEmpty, !rules.customClose.isEmpty {
                let openUnits = rules.customOpen
                if matchesUnits(openUnits, in: source, at: cursor, limit: limit) {
                    let start = cursor
                    cursor += openUnits.count
                    state = .customBlockComment
                    emit?(.comment, NSRange(location: start, length: openUnits.count))
                    continue
                }
            }

            // Line comments (`//` or `#`), compiler directives (`//go:...`), and doc comments (`///` / `//!`)
            if profile.supportsSlashComments, ch == 47, cursor + 1 < limit {
                let next = source.character(at: cursor + 1)
                if next == 47 {
                    let commentRange = NSRange(location: cursor, length: limit - cursor)
                    if emit != nil {
                        let color: SyntaxHighlightingColorRole
                        if matchesAnyPrefix(enrichment.directivePrefixes, in: source, at: cursor, limit: limit) {
                            color = .annotation
                        } else if cursor + 2 < limit,
                                  (source.character(at: cursor + 2) == 47 || source.character(at: cursor + 2) == 33),
                                  !(cursor + 3 < limit && source.character(at: cursor + 3) == 47) {
                            color = .documentationComment
                        } else {
                            color = .comment
                        }
                        emit?(color, commentRange)
                    }
                    return
                }
                if profile.supportsBlockComments, next == 42 {
                    let start = cursor
                    cursor += 2
                    state = .blockComment(depth: 1)
                    // Paint opening delimiter; loop continues immediately in .blockComment state.
                    emit?(.comment, NSRange(location: start, length: 2))
                    continue
                }
            }
            if profile.supportsHashComments, ch == 35 {
                emit?(.comment, NSRange(location: cursor, length: limit - cursor))
                return
            }
            if profile.supportsDashComments, ch == 45, cursor + 1 < limit, source.character(at: cursor + 1) == 45 {
                emit?(.comment, NSRange(location: cursor, length: limit - cursor))
                return
            }

            // Rust attributes: `#[...]` / `#![...]`
            if profile.supportsRustSyntax, ch == 35 {
                if let attrEnd = rustAttributeEnd(in: source, from: cursor, limit: limit) {
                    emit?(.annotation, NSRange(location: cursor, length: attrEnd - cursor))
                    cursor = attrEnd
                    lastSignificantUnit = 93
                    continue
                }
            }

            // `@annotation` / `@decorator`
            if profile.supportsAtAnnotations, ch == 64,
               cursor + 1 < limit, isIdentifierStart(source.character(at: cursor + 1)) {
                let start = cursor
                cursor += 2
                while cursor < limit {
                    let unit = source.character(at: cursor)
                    if isIdentifierContinue(unit) || (profile.supportsTripleQuotedStrings && unit == 46) {
                        cursor += 1
                    } else {
                        break
                    }
                }
                emit?(.annotation, NSRange(location: start, length: cursor - start))
                lastSignificantUnit = 64
                continue
            }

            // Rust raw strings: `r"..."`, `r#"..."#`, `br#"..."#`, `cr#"..."#`
            if profile.supportsRustSyntax,
               let rawStart = rustRawStringPrefix(in: source, at: cursor, lineStart: contentRange.location, limit: limit) {
                let start = cursor
                cursor = rawStart.contentStart
                state = .rustRawString(hashes: rawStart.hashes)
                emit?(.string, NSRange(location: start, length: cursor - start))
                lastSignificantUnit = 34
                continue
            }

            // Rust byte/c strings: `b"..."`, `c"..."`, `b'x'`
            if profile.supportsRustSyntax,
               (ch == 98 || ch == 99),
               !isPrecededByIdentifier(in: source, at: cursor, lineStart: contentRange.location),
               cursor + 1 < limit {
                let next = source.character(at: cursor + 1)
                if next == 34 {
                    let start = cursor
                    cursor += 2
                    state = .rustDoubleString
                    emit?(.string, NSRange(location: start, length: 2))
                    lastSignificantUnit = 34
                    continue
                }
                if ch == 98, next == 39,
                   let end = rustCharLiteralEnd(in: source, quoteAt: cursor + 1, limit: limit) {
                    emit?(.string, NSRange(location: cursor, length: end - cursor))
                    cursor = end
                    lastSignificantUnit = 39
                    continue
                }
            }

            // Python prefixed strings (`r"..."`, `f'...'`, `rb"""..."""`, etc.)
            if profile.supportsTripleQuotedStrings,
               let pyPrefix = pythonStringPrefix(in: source, at: cursor, lineStart: contentRange.location, limit: limit) {
                let start = cursor
                let quote = pyPrefix.quote
                if pyPrefix.isTriple {
                    cursor = pyPrefix.quoteStart + 3
                    state = quote == 34 ? .tripleDoubleString : .tripleSingleString
                    emit?(.string, NSRange(location: start, length: cursor - start))
                } else {
                    let end = scanSingleLineString(in: source, quote: quote, from: pyPrefix.quoteStart + 1, limit: limit, allowsEscape: true)
                    emit?(.string, NSRange(location: start, length: end - start))
                    cursor = end
                }
                lastSignificantUnit = quote
                continue
            }

            // Double-quoted strings
            if ch == 34 {
                if profile.supportsTripleQuotedStrings,
                   cursor + 2 < limit,
                   source.character(at: cursor + 1) == 34,
                   source.character(at: cursor + 2) == 34 {
                    emit?(.string, NSRange(location: cursor, length: 3))
                    cursor += 3
                    state = .tripleDoubleString
                    lastSignificantUnit = 34
                    continue
                }
                if profile.supportsRustSyntax {
                    emit?(.string, NSRange(location: cursor, length: 1))
                    cursor += 1
                    state = .rustDoubleString
                    lastSignificantUnit = 34
                    continue
                }
                let end = scanSingleLineString(in: source, quote: 34, from: cursor + 1, limit: limit, allowsEscape: true)
                emit?(.string, NSRange(location: cursor, length: end - cursor))
                cursor = end
                lastSignificantUnit = 34
                continue
            }

            // Single-quoted strings / runes / Rust char literals (without breaking Rust `'a` lifetimes)
            if ch == 39 {
                if profile.supportsRustSyntax {
                    if let end = rustCharLiteralEnd(in: source, quoteAt: cursor, limit: limit) {
                        emit?(.string, NSRange(location: cursor, length: end - cursor))
                        cursor = end
                        lastSignificantUnit = 39
                        continue
                    }
                    // Rust lifetime (`'a`, `'static`, `'_`): advance past `'` and its identifier.
                    cursor += 1
                    while cursor < limit, isIdentifierContinue(source.character(at: cursor)) {
                        cursor += 1
                    }
                    lastSignificantUnit = 39
                    continue
                }
                if profile.supportsTripleQuotedStrings,
                   cursor + 2 < limit,
                   source.character(at: cursor + 1) == 39,
                   source.character(at: cursor + 2) == 39 {
                    emit?(.string, NSRange(location: cursor, length: 3))
                    cursor += 3
                    state = .tripleSingleString
                    lastSignificantUnit = 39
                    continue
                }
                let end = scanSingleLineString(
                    in: source,
                    quote: 39,
                    from: cursor + 1,
                    limit: limit,
                    allowsEscape: profile.singleQuoteAllowsEscape
                )
                emit?(.string, NSRange(location: cursor, length: end - cursor))
                cursor = end
                lastSignificantUnit = 39
                continue
            }

            // Backtick raw / template strings (Go, JS/TS)
            if ch == 96, profile.languageID == "markdown" {
                let start = cursor
                while cursor < limit, source.character(at: cursor) == 96 { cursor += 1 }
                if markdownClosingRuns == nil {
                    // Compute the next run of equal length once; repeated unmatched
                    // inline delimiters must not repeatedly scan to the end of line.
                    var previous: [Int: Int] = [:]
                    var pairs: [Int: Int] = [:]
                    var offset = start
                    while offset < limit {
                        guard source.character(at: offset) == 96 else { offset += 1; continue }
                        let opening = offset
                        while offset < limit, source.character(at: offset) == 96 { offset += 1 }
                        let length = offset - opening
                        if let prior = previous.updateValue(opening, forKey: length) { pairs[prior] = offset }
                    }
                    markdownClosingRuns = pairs
                }
                if let end = markdownClosingRuns?[start] {
                    emit?(.string, NSRange(location: start, length: end - start))
                    cursor = end
                }
                continue
            }
            if ch == 96, profile.supportsBacktickMultilineStrings {
                emit?(.string, NSRange(location: cursor, length: 1))
                cursor += 1
                state = .backtickString
                lastSignificantUnit = 96
                continue
            }

            // Numbers (including leading-dot floats like `.5` and Go hex floats like `0x1.fp3`)
            if isAsciiDigit(ch) || (ch == 46
                && cursor + 1 < limit
                && isAsciiDigit(source.character(at: cursor + 1))
                && !isIdentifierContinue(lastSignificantUnit)
                && lastSignificantUnit != 41
                && lastSignificantUnit != 93) {
                let start = cursor
                cursor = scanNumberEnd(in: source, from: cursor, limit: limit)
                emit?(.number, NSRange(location: start, length: cursor - start))
                lastSignificantUnit = 48
                continue
            }

            // Identifiers, keywords, builtins, declarations, calls, fields, constants, and types
            if isIdentifierStart(ch) {
                let start = cursor
                let precededByDot = lastSignificantUnit == 46
                cursor += 1
                while cursor < limit, isIdentifierContinue(source.character(at: cursor)) {
                    cursor += 1
                }
                if emit != nil {
                    var wordRange = NSRange(location: start, length: cursor - start)
                    let word = source.raw.substring(with: wordRange)
                    let nextUnit = nextNonSpaceCharacter(in: source, from: cursor, limit: limit)
                    let isRustMacro = profile.supportsRustSyntax
                        && cursor < limit
                        && source.character(at: cursor) == 33
                        && !(cursor + 1 < limit && source.character(at: cursor + 1) == 61)

                    if isRustMacro {
                        cursor += 1
                        wordRange = NSRange(location: start, length: cursor - start)
                        emit?(.annotation, wordRange)
                        awaitingFunctionName = false
                        awaitingTypeName = false
                    } else if enrichment.booleanLiterals.contains(word) {
                        emit?(.boolean, wordRange)
                        awaitingFunctionName = false
                        awaitingTypeName = false
                    } else if enrichment.nullLiterals.contains(word) {
                        emit?(.null, wordRange)
                        awaitingFunctionName = false
                        awaitingTypeName = false
                    } else if profile.keywords.contains(word) {
                        emit?(.keyword, wordRange)
                        if enrichment.functionDeclarationKeywords.contains(word) {
                            awaitingFunctionName = true
                            awaitingTypeName = false
                        } else if enrichment.typeDeclarationKeywords.contains(word) {
                            awaitingTypeName = true
                            awaitingFunctionName = false
                        } else {
                            awaitingFunctionName = false
                            awaitingTypeName = false
                        }
                    } else if awaitingFunctionName && !inGoReceiver {
                        emit?(.functionDeclaration, wordRange)
                        awaitingFunctionName = false
                    } else if awaitingTypeName && !inGoReceiver {
                        emit?(.type, wordRange)
                        awaitingTypeName = false
                    } else if profile.builtinTypes.contains(word) && !precededByDot {
                        emit?(.type, wordRange)
                    } else if !precededByDot && nextUnit == 40 && enrichment.builtinFunctions.contains(word) {
                        emit?(.functionCall, wordRange)
                    } else if nextUnit == 40 {
                        emit?(.functionCall, wordRange)
                    } else if isAllCapsConstant(word) {
                        emit?(.constant, wordRange)
                    } else if isUpperCamelIdentifier(word, firstUnit: ch) {
                        emit?(.type, wordRange)
                    } else if precededByDot {
                        emit?(.field, wordRange)
                    }
                } else {
                    awaitingFunctionName = false
                    awaitingTypeName = false
                }
                lastSignificantUnit = 97
                continue
            }

            if ch == 40 { // '('
                if awaitingFunctionName && profile.languageID == "go" && !inGoReceiver {
                    inGoReceiver = true
                    receiverParenDepth = 1
                } else if inGoReceiver {
                    receiverParenDepth += 1
                } else {
                    awaitingFunctionName = false
                    awaitingTypeName = false
                }
                lastSignificantUnit = ch
            } else if ch == 41 { // ')'
                if inGoReceiver {
                    receiverParenDepth -= 1
                    if receiverParenDepth <= 0 {
                        inGoReceiver = false
                        receiverParenDepth = 0
                    }
                }
                lastSignificantUnit = ch
            } else if ch != 32 && ch != 9 {
                if !inGoReceiver && ch != 42 && ch != 38 {
                    awaitingFunctionName = false
                    awaitingTypeName = false
                }
                lastSignificantUnit = ch
            }

            cursor += 1
        }
    }

    private static func scanSingleLineString(
        in source: SyntaxUTF16Reader,
        quote: unichar,
        from start: Int,
        limit: Int,
        allowsEscape: Bool
    ) -> Int {
        var cursor = start
        while !source.cancelled, cursor < limit {
            let ch = source.character(at: cursor)
            if allowsEscape, ch == 92, cursor + 1 < limit {
                cursor += 2
                continue
            }
            cursor += 1
            if ch == quote {
                return cursor
            }
        }
        return limit
    }

    private static func rustCharLiteralEnd(in source: SyntaxUTF16Reader, quoteAt start: Int, limit: Int) -> Int? {
        let next = start + 1
        guard next < limit else { return nil }
        let first = source.character(at: next)
        if first == 92 {
            // Escaped character literal (`'\n'`, `'\''`, `'\x7f'`, `'\u{1F600}'`)
            var cursor = next + 1
            let maxEnd = min(limit, start + 14)
            if cursor < maxEnd { cursor += 1 }
            while cursor < maxEnd {
                let unit = source.character(at: cursor)
                if unit == 39 { return cursor + 1 }
                if unit == 10 || unit == 13 { return nil }
                cursor += 1
            }
            return nil
        }
        if first == 39 { return nil }
        if next + 1 < limit, source.character(at: next + 1) == 39 {
            return next + 2
        }
        // Surrogate pair character literal (`'😀'`)
        if (0xD800...0xDBFF).contains(first),
           next + 2 < limit,
           (0xDC00...0xDFFF).contains(source.character(at: next + 1)),
           source.character(at: next + 2) == 39 {
            return next + 3
        }
        return nil
    }

    private static func rustRawStringPrefix(
        in source: SyntaxUTF16Reader,
        at start: Int,
        lineStart: Int,
        limit: Int
    ) -> (hashes: Int, contentStart: Int)? {
        guard !isPrecededByIdentifier(in: source, at: start, lineStart: lineStart) else { return nil }
        let ch = source.character(at: start)
        var cursor = start
        if ch == 114 { // 'r'
            cursor += 1
        } else if (ch == 98 || ch == 99), cursor + 1 < limit, source.character(at: cursor + 1) == 114 { // "br" / "cr"
            cursor += 2
        } else {
            return nil
        }
        var hashes = 0
        while !source.cancelled, cursor < limit, source.character(at: cursor) == 35 {
            hashes += 1
            cursor += 1
        }
        guard cursor < limit, source.character(at: cursor) == 34 else { return nil }
        return (hashes, cursor + 1)
    }

    private static func rustAttributeEnd(in source: SyntaxUTF16Reader, from start: Int, limit: Int) -> Int? {
        var cursor = start + 1
        if cursor < limit, source.character(at: cursor) == 33 { cursor += 1 }
        guard cursor < limit, source.character(at: cursor) == 91 else { return nil }
        var depth = 0
        while !source.cancelled, cursor < limit {
            let unit = source.character(at: cursor)
            if unit == 34 {
                cursor = scanSingleLineString(in: source, quote: 34, from: cursor + 1, limit: limit, allowsEscape: true)
                continue
            }
            if unit == 91 { depth += 1 }
            else if unit == 93 {
                depth -= 1
                if depth == 0 { return cursor + 1 }
            }
            cursor += 1
        }
        return limit
    }

    private static func pythonStringPrefix(
        in source: SyntaxUTF16Reader,
        at start: Int,
        lineStart: Int,
        limit: Int
    ) -> (quote: unichar, quoteStart: Int, isTriple: Bool)? {
        guard !isPrecededByIdentifier(in: source, at: start, lineStart: lineStart) else { return nil }
        guard isPythonPrefixChar(source.character(at: start)) else { return nil }
        var quoteStart = start + 1
        if quoteStart < limit, isPythonPrefixChar(source.character(at: quoteStart)) {
            quoteStart += 1
        }
        guard quoteStart < limit else { return nil }
        let quote = source.character(at: quoteStart)
        guard quote == 34 || quote == 39 else { return nil }
        let isTriple = quoteStart + 2 < limit
            && source.character(at: quoteStart + 1) == quote
            && source.character(at: quoteStart + 2) == quote
        return (quote, quoteStart, isTriple)
    }

    private static func isPythonPrefixChar(_ unit: unichar) -> Bool {
        switch unit {
        case 82, 114, 85, 117, 66, 98, 70, 102: true // R/r, U/u, B/b, F/f
        default: false
        }
    }

    private static func matchesHashCount(_ count: Int, in source: SyntaxUTF16Reader, at start: Int, limit: Int) -> Bool {
        guard start + count <= limit else { return false }
        for offset in 0..<count where source.character(at: start + offset) != 35 {
            return false
        }
        return true
    }

    private static func scanNumberEnd(in source: SyntaxUTF16Reader, from start: Int, limit: Int) -> Int {
        var cursor = start
        if source.character(at: start) == 46 {
            cursor += 1
        } else {
            cursor += 1
            if source.character(at: start) == 48, cursor < limit {
                let prefix = source.character(at: cursor)
                if prefix == 120 || prefix == 88 || prefix == 98 || prefix == 66 || prefix == 111 || prefix == 79 {
                    let isHex = prefix == 120 || prefix == 88
                    cursor += 1
                    while !source.cancelled, cursor < limit, isHexOrUnderscore(source.character(at: cursor)) {
                        cursor += 1
                    }
                    if isHex, cursor < limit, source.character(at: cursor) == 46 {
                        cursor += 1
                        while !source.cancelled, cursor < limit, isHexOrUnderscore(source.character(at: cursor)) {
                            cursor += 1
                        }
                    }
                    if isHex, cursor < limit,
                       (source.character(at: cursor) == 112 || source.character(at: cursor) == 80) {
                        cursor += 1
                        if cursor < limit,
                           (source.character(at: cursor) == 43 || source.character(at: cursor) == 45) {
                            cursor += 1
                        }
                        while !source.cancelled, cursor < limit, isAsciiDigit(source.character(at: cursor)) || source.character(at: cursor) == 95 {
                            cursor += 1
                        }
                    }
                    while !source.cancelled, cursor < limit, isIdentifierContinue(source.character(at: cursor)) {
                        cursor += 1
                    }
                    return cursor
                }
            }
        }
        var seenDot = source.character(at: start) == 46
        while !source.cancelled, cursor < limit {
            let unit = source.character(at: cursor)
            if isAsciiDigit(unit) || unit == 95 {
                cursor += 1
            } else if unit == 46, !seenDot {
                if cursor + 1 < limit, isAsciiDigit(source.character(at: cursor + 1)) {
                    seenDot = true
                    cursor += 2
                } else if cursor + 1 == limit
                            || (!isIdentifierStart(source.character(at: cursor + 1))
                                && source.character(at: cursor + 1) != 46) {
                    seenDot = true
                    cursor += 1
                } else {
                    break
                }
            } else if unit == 101 || unit == 69 {
                let next = cursor + 1
                if next < limit, (source.character(at: next) == 43 || source.character(at: next) == 45) {
                    cursor += 2
                } else {
                    cursor += 1
                }
            } else if isIdentifierStart(unit) {
                // Numeric suffixes such as Rust `10u64` / `1.0f32` or Go `1i`.
                cursor += 1
                while !source.cancelled, cursor < limit, isIdentifierContinue(source.character(at: cursor)) {
                    cursor += 1
                }
                break
            } else {
                break
            }
        }
        return cursor
    }

    private static func matchesAnyPrefix(
        _ prefixes: [String],
        in source: SyntaxUTF16Reader,
        at index: Int,
        limit: Int
    ) -> Bool {
        guard !prefixes.isEmpty else { return false }
        let available = limit - index
        for prefix in prefixes {
            let prefixLength = (prefix as NSString).length
            guard prefixLength > 0, prefixLength <= available else { continue }
            if source.raw.compare(
                prefix,
                options: [],
                range: NSRange(location: index, length: prefixLength)
            ) == .orderedSame {
                return true
            }
        }
        return false
    }

    private static func nextNonSpaceCharacter(in source: SyntaxUTF16Reader, from index: Int, limit: Int) -> unichar? {
        var cursor = index
        while !source.cancelled, cursor < limit {
            let unit = source.character(at: cursor)
            if unit != 32 && unit != 9 {
                return unit
            }
            cursor += 1
        }
        return nil
    }

    private static func isAllCapsConstant(_ word: String) -> Bool {
        guard word.count >= 2 else { return false }
        var hasUppercase = false
        var hasSeparatorOrDigit = false
        for scalar in word.unicodeScalars {
            let value = scalar.value
            if value >= 65 && value <= 90 {
                hasUppercase = true
            } else if value == 95 || (value >= 48 && value <= 57) {
                hasSeparatorOrDigit = true
            } else {
                return false
            }
        }
        return hasUppercase && (hasSeparatorOrDigit || word.count >= 3)
    }

    private static func isPrecededByIdentifier(in source: SyntaxUTF16Reader, at index: Int, lineStart: Int) -> Bool {
        index > lineStart && isIdentifierContinue(source.character(at: index - 1))
    }

    private static func isAsciiDigit(_ unit: unichar) -> Bool {
        unit >= 48 && unit <= 57
    }

    private static func isHexOrUnderscore(_ unit: unichar) -> Bool {
        isAsciiDigit(unit) || (unit >= 65 && unit <= 70) || (unit >= 97 && unit <= 102) || unit == 95
    }

    private static func isIdentifierStart(_ unit: unichar) -> Bool {
        (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == 95
    }

    private static func isIdentifierContinue(_ unit: unichar) -> Bool {
        isIdentifierStart(unit) || isAsciiDigit(unit)
    }

    private static func isUpperCamelIdentifier(_ word: String, firstUnit: unichar) -> Bool {
        firstUnit >= 65 && firstUnit <= 90 && word.count >= 2
    }

    private static func cachedState(
        at location: Int,
        profileTag: String,
        in storage: NSTextStorage
    ) -> LexerState? {
        guard location >= 0, location < storage.length,
              let value = storage.attribute(multilineStateAttribute, at: location, effectiveRange: nil) as? String else {
            return nil
        }
        let prefix = "\(profileTag)|"
        guard value.hasPrefix(prefix) else { return nil }
        return UInt32(String(value.dropFirst(prefix.count))).map(LexerState.init(packed:))
    }

    private static func cachedState(
        after lineRange: NSRange,
        profileTag: String,
        in storage: NSTextStorage
    ) -> LexerState? {
        cachedState(at: NSMaxRange(lineRange) - 1, profileTag: profileTag, in: storage)
    }

    private static func cachedState(
        afterLineEndingAt location: Int,
        profileTag: String,
        in storage: NSTextStorage
    ) -> LexerState? {
        guard location < storage.length else { return nil }
        let source = storage.mutableString
        let nextLine = source.lineRange(for: NSRange(location: location, length: 0))
        return cachedState(after: nextLine, profileTag: profileTag, in: storage)
    }

    private static func shouldStop(
        after lineRange: NSRange,
        requiredEnd: Int,
        shouldConverge: Bool,
        cachedExitState: LexerState?,
        currentState: LexerState
    ) -> Bool {
        let lineEnd = NSMaxRange(lineRange)
        guard lineEnd >= requiredEnd else { return false }
        guard shouldConverge else { return true }
        guard lineRange.location >= requiredEnd else { return false }
        guard let cachedExitState else { return true }
        return cachedExitState == currentState
    }

    private static func matchesUnits(
        _ units: [unichar],
        in source: SyntaxUTF16Reader,
        at offset: Int,
        limit: Int
    ) -> Bool {
        guard !units.isEmpty, offset + units.count <= limit else { return false }
        for idx in 0..<units.count {
            if source.character(at: offset + idx) != units[idx] {
                return false
            }
        }
        return true
    }
}
