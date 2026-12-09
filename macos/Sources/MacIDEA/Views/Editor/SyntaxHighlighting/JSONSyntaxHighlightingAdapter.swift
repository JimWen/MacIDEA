import AppKit

/// Single-pass UTF-16 JSON/JSONC lexical highlighter.
/// Distinguishes object property keys from string values (even when string
/// literals contain `"key":`), supports JSONC `//` and `/* ... */` comments,
/// and avoids regex backtracking on large or minified files.
enum JSONSyntaxHighlightingAdapter {
    private enum EntryLexState {
        case normal
        case inString(escaped: Bool)
        case inLineComment
        case inBlockComment
    }

    /// Caps backward lexical-state recovery so partial highlighting near the end of
    /// a multi-megabyte minified JSON/JSONC file remains O(1) on the main thread
    /// while preserving multiline `/* ... */` comments and mid-line string state.
    static let maximumStateLookbackCharacters = 65_536

    static func apply(to storage: NSTextStorage, palette: SyntaxHighlightingPalette, range: NSRange) {
        let source = storage.string as NSString
        guard range.length > 0, range.location >= 0, NSMaxRange(range) <= source.length else { return }

        let end = NSMaxRange(range)
        var cursor = range.location

        // Recover entry lexical state from a strictly bounded lookback window so
        // partial highlights respect both earlier multiline `/* ... */` comments and
        // mid-line slices inside oversized minified JSON lines.
        if range.location > 0 {
            let scanStart = boundedStateScanStart(before: range.location, in: source)
            switch entryLexState(in: source, from: scanStart, to: range.location) {
            case .normal:
                break
            case .inLineComment:
                let start = cursor
                while cursor < end && source.character(at: cursor) != 10 && source.character(at: cursor) != 13 {
                    cursor += 1
                }
                if cursor > start {
                    storage.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: start, length: cursor - start))
                }
            case .inBlockComment:
                let start = cursor
                var closed = false
                if cursor > 0 && source.character(at: cursor - 1) == 42 && !(cursor >= 2 && source.character(at: cursor - 2) == 47) && cursor < end && source.character(at: cursor) == 47 {
                    cursor += 1
                    closed = true
                }
                if !closed && cursor > 0 && source.character(at: cursor - 1) == 47 && cursor < end && source.character(at: cursor) == 42 {
                    cursor += 1
                }
                while !closed && cursor + 1 < end {
                    if source.character(at: cursor) == 42 && source.character(at: cursor + 1) == 47 {
                        cursor += 2
                        closed = true
                        break
                    }
                    cursor += 1
                }
                if !closed {
                    cursor = end
                }
                if cursor > start {
                    storage.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: start, length: cursor - start))
                }
            case .inString(var escaped):
                let start = cursor
                while cursor < end {
                    let unit = source.character(at: cursor)
                    if escaped {
                        escaped = false
                        cursor += 1
                        continue
                    }
                    if unit == 92 { // '\'
                        escaped = true
                        cursor += 1
                        continue
                    }
                    if unit == 34 { // '"'
                        cursor += 1
                        break
                    }
                    if unit == 10 || unit == 13 {
                        break
                    }
                    cursor += 1
                }
                let tokenEnd = min(cursor, end)
                if tokenEnd > start {
                    var lookahead = tokenEnd
                    while lookahead < end {
                        let ws = source.character(at: lookahead)
                        if ws == 32 || ws == 9 || ws == 10 || ws == 13 {
                            lookahead += 1
                        } else {
                            break
                        }
                    }
                    let isPropertyKey = lookahead < end && source.character(at: lookahead) == 58 // ':'
                    storage.addAttribute(
                        .foregroundColor,
                        value: isPropertyKey ? palette.property : palette.string,
                        range: NSRange(location: start, length: tokenEnd - start)
                    )
                }
            }
        }

        while cursor < end {
            let ch = source.character(at: cursor)

            // Skip whitespace
            if ch == 32 || ch == 9 || ch == 10 || ch == 13 {
                cursor += 1
                continue
            }

            // JSONC comments: `// ...` and `/* ... */`
            if ch == 47, cursor + 1 < end {
                let next = source.character(at: cursor + 1)
                if next == 47 {
                    let start = cursor
                    cursor += 2
                    while cursor < end && source.character(at: cursor) != 10 && source.character(at: cursor) != 13 {
                        cursor += 1
                    }
                    storage.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: start, length: cursor - start))
                    continue
                }
                if next == 42 {
                    let start = cursor
                    cursor += 2
                    while cursor + 1 < end {
                        if source.character(at: cursor) == 42 && source.character(at: cursor + 1) == 47 {
                            cursor += 2
                            break
                        }
                        cursor += 1
                    }
                    if cursor < end && !(cursor >= start + 4 && source.character(at: cursor - 2) == 42 && source.character(at: cursor - 1) == 47) {
                        cursor = end
                    }
                    storage.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: start, length: cursor - start))
                    continue
                }
            }

            // String literal or property key
            if ch == 34 {
                let start = cursor
                cursor += 1
                while cursor < end {
                    let unit = source.character(at: cursor)
                    if unit == 92 { // '\'
                        cursor += 2
                        continue
                    }
                    if unit == 34 { // '"'
                        cursor += 1
                        break
                    }
                    if unit == 10 || unit == 13 {
                        break
                    }
                    cursor += 1
                }
                let tokenEnd = min(cursor, end)
                let tokenRange = NSRange(location: start, length: tokenEnd - start)
                var lookahead = tokenEnd
                while lookahead < end {
                    let ws = source.character(at: lookahead)
                    if ws == 32 || ws == 9 || ws == 10 || ws == 13 {
                        lookahead += 1
                    } else {
                        break
                    }
                }
                let isPropertyKey = lookahead < end && source.character(at: lookahead) == 58 // ':'
                storage.addAttribute(
                    .foregroundColor,
                    value: isPropertyKey ? palette.property : palette.string,
                    range: tokenRange
                )
                continue
            }

            // Number literal
            if (ch >= 48 && ch <= 57) || (ch == 45 && cursor + 1 < end && isDigit(source.character(at: cursor + 1))) {
                let start = cursor
                cursor += 1
                while cursor < end {
                    let unit = source.character(at: cursor)
                    if isDigit(unit) || unit == 46 || unit == 101 || unit == 69 || unit == 43 || unit == 45 {
                        cursor += 1
                    } else {
                        break
                    }
                }
                storage.addAttribute(.foregroundColor, value: palette.number, range: NSRange(location: start, length: cursor - start))
                continue
            }

            // Keywords: true, false, null
            if isAlpha(ch) {
                let start = cursor
                cursor += 1
                while cursor < end && isIdentPart(source.character(at: cursor)) {
                    cursor += 1
                }
                let wordRange = NSRange(location: start, length: cursor - start)
                let word = source.substring(with: wordRange)
                if word == "true" || word == "false" || word == "null" {
                    storage.addAttribute(.foregroundColor, value: palette.keyword, range: wordRange)
                }
                continue
            }

            cursor += 1
        }
    }

    @inline(__always)
    private static func isDigit(_ unit: unichar) -> Bool {
        unit >= 48 && unit <= 57
    }

    @inline(__always)
    private static func isAlpha(_ unit: unichar) -> Bool {
        (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == 95
    }

    @inline(__always)
    private static func isIdentPart(_ unit: unichar) -> Bool {
        isAlpha(unit) || isDigit(unit)
    }

    private static func boundedStateScanStart(before targetLocation: Int, in source: NSString) -> Int {
        let floorIndex = max(0, targetLocation - maximumStateLookbackCharacters)
        guard floorIndex > 0 else { return 0 }
        // Advance to the next line boundary inside the bounded window when available
        // so normal multiline files always start recovery at a clean line boundary.
        let newlineCeiling = min(targetLocation, floorIndex + 1_024)
        var cursor = floorIndex
        while cursor < newlineCeiling {
            let ch = source.character(at: cursor)
            if ch == 10 {
                return cursor + 1
            }
            if ch == 13 {
                return (cursor + 1 < targetLocation && source.character(at: cursor + 1) == 10)
                    ? cursor + 2
                    : cursor + 1
            }
            cursor += 1
        }
        return floorIndex
    }

    private static func entryLexState(in source: NSString, from scanStart: Int, to targetLocation: Int) -> EntryLexState {
        var cursor = scanStart
        var state: EntryLexState = .normal
        while cursor < targetLocation {
            let ch = source.character(at: cursor)
            switch state {
            case .normal:
                if ch == 34 { // '"'
                    state = .inString(escaped: false)
                    cursor += 1
                } else if ch == 47, cursor + 1 < source.length { // '/'
                    let next = source.character(at: cursor + 1)
                    if next == 47 {
                        state = .inLineComment
                        cursor = min(targetLocation, cursor + 2)
                    } else if next == 42 {
                        state = .inBlockComment
                        cursor = min(targetLocation, cursor + 2)
                    } else {
                        cursor += 1
                    }
                } else {
                    cursor += 1
                }
            case .inString(let escaped):
                if escaped {
                    state = .inString(escaped: false)
                } else if ch == 92 { // '\'
                    state = .inString(escaped: true)
                } else if ch == 34 || ch == 10 || ch == 13 {
                    state = .normal
                }
                cursor += 1
            case .inLineComment:
                if ch == 10 || ch == 13 {
                    state = .normal
                }
                cursor += 1
            case .inBlockComment:
                if ch == 42, cursor + 1 < targetLocation, source.character(at: cursor + 1) == 47 {
                    state = .normal
                    cursor += 2
                } else {
                    cursor += 1
                }
            }
        }
        return state
    }
}
