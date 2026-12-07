import Foundation

/// File-extension classification for Web/HTML/CSS/JS/TS productivity features.
enum WebLanguageScope {
    static let htmlPreviewExtensions: Set<String> = ["html", "htm", "xhtml", "gohtml", "tmpl"]
    static let tagEditableExtensions: Set<String> = [
        "html", "htm", "xhtml", "gohtml", "tmpl", "jsx", "tsx", "vue", "svelte", "xml", "svg"
    ]
    static let emmetExtensions: Set<String> = [
        "html", "htm", "xhtml", "gohtml", "tmpl", "jsx", "tsx", "vue", "svelte"
    ]
    static let jsxExtensions: Set<String> = ["jsx", "tsx"]
    static let colorSwatchExtensions: Set<String> = [
        "css", "scss", "sass", "less",
        "html", "htm", "xhtml", "gohtml", "tmpl", "vue", "svelte",
        "js", "jsx", "ts", "tsx", "mjs", "cjs"
    ]
    static let webLinkExtensions: Set<String> = [
        "html", "htm", "xhtml", "gohtml", "tmpl",
        "css", "scss", "sass", "less",
        "js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts",
        "vue", "svelte", "json"
    ]
    static let liveReloadTriggerExtensions: Set<String> = [
        "html", "htm", "xhtml", "gohtml", "tmpl",
        "css", "scss", "less",
        "js", "jsx", "mjs", "cjs", "ts", "tsx",
        "svg", "json"
    ]

    static func isHTMLPreviewable(_ url: URL) -> Bool {
        htmlPreviewExtensions.contains(url.pathExtension.lowercased())
    }

    static func isTagEditable(_ url: URL) -> Bool {
        tagEditableExtensions.contains(url.pathExtension.lowercased())
    }

    static func isEmmetEligible(_ url: URL) -> Bool {
        emmetExtensions.contains(url.pathExtension.lowercased())
    }

    static func isColorSwatchEligible(_ url: URL) -> Bool {
        colorSwatchExtensions.contains(url.pathExtension.lowercased())
    }

    static func isWebLinkEligible(_ url: URL) -> Bool {
        webLinkExtensions.contains(url.pathExtension.lowercased())
    }

    static func triggersLiveReload(_ url: URL) -> Bool {
        liveReloadTriggerExtensions.contains(url.pathExtension.lowercased())
    }
}

// MARK: - Smart HTML / JSX / XML Tag Editing

enum WebTagEditingEngine {
    /// HTML5 void elements that never take a closing tag.
    static let htmlVoidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img",
        "input", "link", "meta", "param", "source", "track", "wbr"
    ]

    struct TagToken: Equatable, Sendable {
        let name: String
        let nameRange: NSRange
        let fullRange: NSRange
        let isClosing: Bool
        let isSelfClosing: Bool
    }

    struct MirrorEdit: Equatable, Sendable {
        let range: NSRange
        let replacement: String
    }

    /// Computes `</tagName>` to insert immediately after the user types `>` at `caretUTF16`
    /// (pointing right after the inserted `>`). Returns `nil` for HTML void elements,
    /// self-closing tags, comments/directives, closing tags, arrow functions, comparisons,
    /// TypeScript generics, or when a matching closing tag already follows immediately.
    static func autoClosingTagInsertion(
        in text: String,
        caretUTF16: Int,
        fileExtension: String
    ) -> String? {
        let ext = fileExtension.lowercased()
        guard WebLanguageScope.tagEditableExtensions.contains(ext) else { return nil }
        let nsText = text as NSString
        guard caretUTF16 > 0, caretUTF16 <= nsText.length else { return nil }
        guard nsText.character(at: caretUTF16 - 1) == 0x3E else { return nil } // '>'

        if caretUTF16 >= 2 {
            let prev = nsText.character(at: caretUTF16 - 2)
            // Skip self-closing `/>`, processing instruction `?>`, comment `-->`, arrow `=>`, comparison `>=`.
            if prev == 0x2F || prev == 0x3F || prev == 0x3D || prev == 0x2D {
                return nil
            }
        }

        // Scan backward up to 512 UTF-16 code units for the matching `<` outside quotes.
        let scanStart = max(0, caretUTF16 - 512)
        var openIndex: Int?
        var quote: unichar?
        var idx = caretUTF16 - 2
        while idx >= scanStart {
            let ch = nsText.character(at: idx)
            if let activeQuote = quote {
                if ch == activeQuote { quote = nil }
            } else if ch == 0x22 || ch == 0x27 { // " or '
                quote = ch
            } else if ch == 0x3E { // another '>' before '<'
                return nil
            } else if ch == 0x3C { // '<'
                openIndex = idx
                break
            }
            idx -= 1
        }
        guard let ltIndex = openIndex else { return nil }
        // Ignore `<tag>` written inside a quoted string literal (e.g. `const s = "<div>"`).
        if isInsideStringLiteralOnLine(in: nsText, indexUTF16: ltIndex) {
            return nil
        }

        // In JSX/TSX, guard against TypeScript generic arguments like `Array<string>` or `useState<number>(0)`:
        // if `<` immediately follows an identifier or `)` or `]`, treat it as a generic parameter list, not JSX.
        if WebLanguageScope.jsxExtensions.contains(ext), ltIndex > 0 {
            let beforeLT = nsText.character(at: ltIndex - 1)
            if isIdentifierPart(beforeLT) || beforeLT == 0x29 || beforeLT == 0x5D {
                return nil
            }
        }

        let innerLength = (caretUTF16 - 1) - (ltIndex + 1)
        guard innerLength > 0 else { return nil }
        let inner = nsText.substring(with: NSRange(location: ltIndex + 1, length: innerLength))
        if inner.hasPrefix("/") || inner.hasPrefix("!") || inner.hasPrefix("?") {
            return nil
        }

        // In TSX/JSX, reject obvious generic syntax such as `<T, U>` or `<T extends Foo>`.
        if WebLanguageScope.jsxExtensions.contains(ext) {
            if inner.contains(",") || inner.contains(" extends ") || inner.contains("=>") {
                return nil
            }
        }

        guard let tagName = extractTagName(from: inner), !tagName.isEmpty else {
            return nil
        }

        // Respect HTML5 void elements unless strictly pure XML/SVG.
        if ext != "xml" && ext != "svg" && htmlVoidElements.contains(tagName.lowercased()) {
            return nil
        }

        let closing = "</\(tagName)>"
        let remaining = nsText.length - caretUTF16
        if remaining >= (closing as NSString).length {
            let suffix = nsText.substring(with: NSRange(location: caretUTF16, length: (closing as NSString).length))
            if suffix.caseInsensitiveCompare(closing) == .orderedSame {
                return nil
            }
        }
        return closing
    }

    /// Finds the opening and closing tag name UTF-16 ranges matching the tag enclosing `caretUTF16`.
    /// Scans within a bounded `maxScanLength` window around `caretUTF16` to keep keystroke latency O(1).
    static func matchingTagRanges(
        in text: String,
        caretUTF16: Int,
        fileExtension: String,
        maxScanLength: Int = 65_536
    ) -> [NSRange] {
        let ext = fileExtension.lowercased()
        guard WebLanguageScope.tagEditableExtensions.contains(ext) else { return [] }
        let nsText = text as NSString
        guard nsText.length > 0, caretUTF16 >= 0, caretUTF16 <= nsText.length else { return [] }

        let windowStart = max(0, caretUTF16 - maxScanLength / 2)
        let windowEnd = min(nsText.length, caretUTF16 + maxScanLength / 2)
        let tokens = scanTagTokens(in: nsText, range: NSRange(location: windowStart, length: windowEnd - windowStart), fileExtension: ext)
        guard !tokens.isEmpty else { return [] }

        // Locate token containing caret (inclusive of both edges of the tag name and inside the tag).
        guard let anchorIndex = tokens.firstIndex(where: { token in
            caretUTF16 >= token.fullRange.location && caretUTF16 <= NSMaxRange(token.fullRange)
        }) else {
            return []
        }
        let anchor = tokens[anchorIndex]
        guard !anchor.isSelfClosing else { return [] }

        let caseSensitive = (ext == "xml" || ext == "svg" || WebLanguageScope.jsxExtensions.contains(ext))
        guard let partner = findMatchingTag(for: anchorIndex, in: tokens, caseSensitive: caseSensitive) else {
            return []
        }
        return [anchor.nameRange, partner.nameRange]
    }

    /// Computes a synchronized mirror edit for the paired opening/closing tag when the user
    /// modifies a tag's name in place (e.g. `<div>` → `<section>` updates `</div>` → `</section>`).
    static func pairedTagRenameMirrorEdit(
        oldText: String,
        newText: String,
        oldEditedRange: NSRange,
        newEditedRange: NSRange,
        fileExtension: String,
        maxScanLength: Int = 65_536
    ) -> MirrorEdit? {
        let ext = fileExtension.lowercased()
        guard WebLanguageScope.tagEditableExtensions.contains(ext) else { return nil }
        // Only mirror single-line tag-name edits; never interfere with large pastes or deletes.
        let nsNew = newText as NSString
        let nsOld = oldText as NSString
        guard oldEditedRange.location != NSNotFound,
              newEditedRange.location != NSNotFound,
              NSMaxRange(oldEditedRange) <= nsOld.length,
              NSMaxRange(newEditedRange) <= nsNew.length else {
            return nil
        }
        if newEditedRange.length > 0 {
            let inserted = nsNew.substring(with: newEditedRange)
            if inserted.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "/" }) {
                return nil
            }
        }

        let oldWindowStart = max(0, oldEditedRange.location - maxScanLength / 2)
        let oldWindowEnd = min(nsOld.length, NSMaxRange(oldEditedRange) + maxScanLength / 2)
        let oldTokens = scanTagTokens(
            in: nsOld,
            range: NSRange(location: oldWindowStart, length: oldWindowEnd - oldWindowStart),
            fileExtension: ext
        )
        // Find the tag in `oldText` whose name strictly encloses `oldEditedRange`.
        guard let oldIndex = oldTokens.firstIndex(where: { token in
            !token.isSelfClosing
                && oldEditedRange.location >= token.nameRange.location
                && NSMaxRange(oldEditedRange) <= NSMaxRange(token.nameRange)
        }) else {
            return nil
        }
        let oldTag = oldTokens[oldIndex]
        let caseSensitive = (ext == "xml" || ext == "svg" || WebLanguageScope.jsxExtensions.contains(ext))
        guard let oldPartner = findMatchingTag(for: oldIndex, in: oldTokens, caseSensitive: caseSensitive) else {
            return nil
        }

        // Compute the new tag name at `oldTag.nameRange` adjusted by the edit delta.
        let delta = newEditedRange.length - oldEditedRange.length
        let newNameLength = oldTag.nameRange.length + delta
        guard newNameLength > 0,
              oldTag.nameRange.location + newNameLength <= nsNew.length else {
            return nil
        }
        let newNameRange = NSRange(location: oldTag.nameRange.location, length: newNameLength)
        let newTagName = nsNew.substring(with: newNameRange)
        guard isValidTagName(newTagName) else { return nil }
        if caseSensitive ? (newTagName == oldTag.name) : (newTagName.caseInsensitiveCompare(oldTag.name) == .orderedSame) {
            return nil
        }

        // Adjust partner's range into `newText` coordinates.
        let partnerLocation: Int
        if oldPartner.nameRange.location > oldTag.nameRange.location {
            partnerLocation = oldPartner.nameRange.location + delta
        } else {
            partnerLocation = oldPartner.nameRange.location
        }
        let adjustedPartnerRange = NSRange(location: partnerLocation, length: oldPartner.nameRange.length)
        guard adjustedPartnerRange.location >= 0,
              NSMaxRange(adjustedPartnerRange) <= nsNew.length else {
            return nil
        }
        let currentPartnerName = nsNew.substring(with: adjustedPartnerRange)
        guard caseSensitive
                ? (currentPartnerName == oldPartner.name)
                : (currentPartnerName.caseInsensitiveCompare(oldPartner.name) == .orderedSame) else {
            return nil
        }
        return MirrorEdit(range: adjustedPartnerRange, replacement: newTagName)
    }

    private static func findMatchingTag(
        for anchorIndex: Int,
        in tokens: [TagToken],
        caseSensitive: Bool
    ) -> TagToken? {
        let anchor = tokens[anchorIndex]
        let matchesName: (String, String) -> Bool = { a, b in
            caseSensitive ? (a == b) : (a.caseInsensitiveCompare(b) == .orderedSame)
        }
        if !anchor.isClosing {
            var depth = 0
            var idx = anchorIndex + 1
            while idx < tokens.count {
                let candidate = tokens[idx]
                if !candidate.isSelfClosing && matchesName(candidate.name, anchor.name) {
                    if candidate.isClosing {
                        if depth == 0 { return candidate }
                        depth -= 1
                    } else {
                        depth += 1
                    }
                }
                idx += 1
            }
        } else {
            var depth = 0
            var idx = anchorIndex - 1
            while idx >= 0 {
                let candidate = tokens[idx]
                if !candidate.isSelfClosing && matchesName(candidate.name, anchor.name) {
                    if candidate.isClosing {
                        depth += 1
                    } else {
                        if depth == 0 { return candidate }
                        depth -= 1
                    }
                }
                idx -= 1
            }
        }
        return nil
    }

    private static func isInsideStringLiteralOnLine(in nsText: NSString, indexUTF16: Int) -> Bool {
        guard indexUTF16 > 0, indexUTF16 <= nsText.length else { return false }
        let lineRange = nsText.lineRange(for: NSRange(location: indexUTF16, length: 0))
        var activeQuote: unichar?
        var idx = lineRange.location
        while idx < indexUTF16 {
            let ch = nsText.character(at: idx)
            if let q = activeQuote {
                if ch == 0x5C, idx + 1 < indexUTF16 { // backslash escape
                    idx += 2
                    continue
                }
                if ch == q {
                    activeQuote = nil
                }
            } else if ch == 0x22 || ch == 0x27 || ch == 0x60 {
                activeQuote = ch
            }
            idx += 1
        }
        return activeQuote != nil
    }

    private static func scanTagTokens(
        in nsText: NSString,
        range: NSRange,
        fileExtension: String
    ) -> [TagToken] {
        var tokens: [TagToken] = []
        let end = NSMaxRange(range)
        let respectVoidElements = fileExtension != "xml" && fileExtension != "svg"
        let skipScriptStringLiterals = WebLanguageScope.jsxExtensions.contains(fileExtension)
        var i = range.location

        while i < end {
            let ch = nsText.character(at: i)
            // In JSX/TSX, skip quoted strings and comments so `"<div></div>"` is never scanned as tags.
            if skipScriptStringLiterals {
                if ch == 0x2F, i + 1 < end {
                    let next = nsText.character(at: i + 1)
                    if next == 0x2F { // // line comment
                        i += 2
                        while i < end && nsText.character(at: i) != 0x0A { i += 1 }
                        continue
                    } else if next == 0x2A { // /* block comment */
                        let closeRange = nsText.range(of: "*/", options: [], range: NSRange(location: i + 2, length: end - (i + 2)))
                        i = closeRange.location != NSNotFound ? NSMaxRange(closeRange) : end
                        continue
                    }
                }
                if ch == 0x22 || ch == 0x27 || ch == 0x60 {
                    let quote = ch
                    i += 1
                    while i < end {
                        let c = nsText.character(at: i)
                        if c == 0x5C {
                            i += 2
                            continue
                        }
                        if c == quote {
                            i += 1
                            break
                        }
                        if quote != 0x60 && c == 0x0A {
                            break
                        }
                        i += 1
                    }
                    continue
                }
            }
            if ch != 0x3C { // '<'
                i += 1
                continue
            }
            // Skip HTML comments `<!-- ... -->`.
            if i + 3 < end,
               nsText.character(at: i + 1) == 0x21,
               nsText.character(at: i + 2) == 0x2D,
               nsText.character(at: i + 3) == 0x2D {
                let closeRange = nsText.range(of: "-->", options: [], range: NSRange(location: i + 4, length: end - (i + 4)))
                i = closeRange.location != NSNotFound ? NSMaxRange(closeRange) : end
                continue
            }
            if i + 1 >= end { break }
            let next = nsText.character(at: i + 1)
            if next == 0x21 || next == 0x3F { // <! or <?
                let closeRange = nsText.range(of: ">", options: [], range: NSRange(location: i + 2, length: end - (i + 2)))
                i = closeRange.location != NSNotFound ? NSMaxRange(closeRange) : end
                continue
            }

            let isClosing = (next == 0x2F) // '/'
            let nameStart = isClosing ? i + 2 : i + 1
            guard nameStart < end, isTagNameStart(nsText.character(at: nameStart)) else {
                i += 1
                continue
            }
            var nameEnd = nameStart + 1
            while nameEnd < end, isTagNamePart(nsText.character(at: nameEnd)) {
                nameEnd += 1
            }

            // Scan forward to matching `>` respecting quoted attribute values.
            var cursor = nameEnd
            var quote: unichar?
            var foundClose: Int?
            while cursor < end {
                let c = nsText.character(at: cursor)
                if let q = quote {
                    if c == q { quote = nil }
                } else if c == 0x22 || c == 0x27 {
                    quote = c
                } else if c == 0x3C {
                    // Malformed unclosed tag; abort this token cleanly.
                    break
                } else if c == 0x3E {
                    foundClose = cursor
                    break
                }
                cursor += 1
            }
            guard let gt = foundClose else {
                i = nameEnd
                continue
            }

            let nameRange = NSRange(location: nameStart, length: nameEnd - nameStart)
            let name = nsText.substring(with: nameRange)
            let isSelfClosing = (!isClosing && gt > nameStart && nsText.character(at: gt - 1) == 0x2F)
                || (!isClosing && respectVoidElements && htmlVoidElements.contains(name.lowercased()))
            let fullRange = NSRange(location: i, length: gt - i + 1)
            tokens.append(TagToken(
                name: name,
                nameRange: nameRange,
                fullRange: fullRange,
                isClosing: isClosing,
                isSelfClosing: isSelfClosing
            ))
            i = gt + 1
        }
        return tokens
    }

    private static func extractTagName(from inner: String) -> String? {
        var name = ""
        for scalar in inner.unicodeScalars {
            if name.isEmpty {
                guard scalar.value < 128, isTagNameStart(unichar(scalar.value)) else { return nil }
                name.unicodeScalars.append(scalar)
            } else if scalar.value < 128, isTagNamePart(unichar(scalar.value)) {
                name.unicodeScalars.append(scalar)
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "/" {
                break
            } else {
                return nil
            }
        }
        return name.isEmpty ? nil : name
    }

    private static func isValidTagName(_ name: String) -> Bool {
        guard let first = name.utf16.first, isTagNameStart(first) else { return false }
        return name.utf16.dropFirst().allSatisfy(isTagNamePart)
    }

    private static func isTagNameStart(_ ch: unichar) -> Bool {
        (ch >= 0x41 && ch <= 0x5A) || (ch >= 0x61 && ch <= 0x7A) || ch == 0x5F
    }

    private static func isTagNamePart(_ ch: unichar) -> Bool {
        isTagNameStart(ch) || (ch >= 0x30 && ch <= 0x39) || ch == 0x2D || ch == 0x3A || ch == 0x2E
    }

    private static func isIdentifierPart(_ ch: unichar) -> Bool {
        (ch >= 0x41 && ch <= 0x5A) || (ch >= 0x61 && ch <= 0x7A) || (ch >= 0x30 && ch <= 0x39) || ch == 0x5F || ch == 0x24
    }
}

// MARK: - Emmet-Lite Abbreviation Expander

enum WebEmmetExpander {
    struct Expansion: Equatable, Sendable {
        let replaceRange: NSRange
        let insertion: String
        let caretOffsetUTF16: Int
    }

    private static let maxMultiplication = 50
    private static let commonHTMLTags: Set<String> = [
        "a", "abbr", "article", "aside", "audio", "b", "body", "br", "button",
        "canvas", "caption", "code", "col", "colgroup", "datalist", "dd", "del",
        "details", "dialog", "div", "dl", "dt", "em", "embed", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5",
        "h6", "head", "header", "hr", "html", "i", "iframe", "img", "input",
        "ins", "kbd", "label", "legend", "li", "link", "main", "map", "mark",
        "menu", "meta", "meter", "nav", "noscript", "object", "ol", "optgroup",
        "option", "output", "p", "picture", "pre", "progress", "q", "s", "script",
        "section", "select", "slot", "small", "source", "span", "strong", "style",
        "sub", "summary", "sup", "svg", "table", "tbody", "td", "template",
        "textarea", "tfoot", "th", "thead", "time", "title", "tr", "track", "u",
        "ul", "var", "video", "wbr"
    ]

    /// Expands an Emmet abbreviation immediately before `caretUTF16` (invoked on `Tab`).
    static func expand(
        in text: String,
        caretUTF16: Int,
        fileExtension: String,
        indentUnit: String = "    "
    ) -> Expansion? {
        let ext = fileExtension.lowercased()
        guard WebLanguageScope.emmetExtensions.contains(ext) else { return nil }
        let nsText = text as NSString
        guard caretUTF16 > 0, caretUTF16 <= nsText.length else { return nil }

        // Extract current line prefix up to caret.
        let lineRange = nsText.lineRange(for: NSRange(location: max(0, caretUTF16 - 1), length: 0))
        let prefixLength = caretUTF16 - lineRange.location
        guard prefixLength > 0 else { return nil }
        let linePrefix = nsText.substring(with: NSRange(location: lineRange.location, length: prefixLength))
        let baseIndent = String(linePrefix.prefix { $0 == " " || $0 == "\t" })

        // Tokenize back to whitespace or `>` (outside `{...}` / `[...]`).
        let tokenUTF16Start = findAbbreviationStart(in: nsText, lineStart: lineRange.location, caretUTF16: caretUTF16)
        guard tokenUTF16Start < caretUTF16 else { return nil }
        let abbrevRange = NSRange(location: tokenUTF16Start, length: caretUTF16 - tokenUTF16Start)
        let abbrev = nsText.substring(with: abbrevRange)
        guard !abbrev.isEmpty, abbrev.count <= 160 else { return nil }

        // Reject if inside an open HTML tag (`<div class=...`).
        let beforeToken = nsText.substring(with: NSRange(location: lineRange.location, length: tokenUTF16Start - lineRange.location))
        if let lastLT = beforeToken.lastIndex(of: "<") {
            let afterLT = beforeToken[lastLT...]
            if !afterLT.contains(">") {
                return nil
            }
        }

        // Special HTML5 boilerplate `!`
        if abbrev == "!" && !WebLanguageScope.jsxExtensions.contains(ext) {
            let doc = """
            <!DOCTYPE html>
            \(baseIndent)<html lang="en">
            \(baseIndent)<head>
            \(baseIndent)\(indentUnit)<meta charset="UTF-8">
            \(baseIndent)\(indentUnit)<meta name="viewport" content="width=device-width, initial-scale=1.0">
            \(baseIndent)\(indentUnit)<title>Document</title>
            \(baseIndent)</head>
            \(baseIndent)<body>
            \(baseIndent)\(indentUnit)
            \(baseIndent)</body>
            \(baseIndent)</html>
            """
            let marker = "\(baseIndent)<body>\n\(baseIndent)\(indentUnit)"
            let caretOffset = (doc as NSString).range(of: marker).location + (marker as NSString).length
            return Expansion(replaceRange: abbrevRange, insertion: doc, caretOffsetUTF16: caretOffset)
        }

        // Common single-token shortcuts.
        if let shortcut = expandShortcut(abbrev, isJSX: WebLanguageScope.jsxExtensions.contains(ext)) {
            return Expansion(
                replaceRange: abbrevRange,
                insertion: shortcut.text,
                caretOffsetUTF16: shortcut.caretOffsetUTF16
            )
        }

        // Parse general Emmet expression: siblings (`+`), children (`>`), multiply (`*N`), `.class`, `#id`, `[attr=val]`, `{text}`.
        let isJSX = WebLanguageScope.jsxExtensions.contains(ext)
        // Require either a known HTML tag or explicit Emmet operator (`.`, `#`, `>`, `+`, `*`, `[`, `{`)
        // so normal plain words in JS/TS/JSX aren't expanded unexpectedly.
        let hasEmmetOperator = abbrev.contains(where: { ".#>+*[{".contains($0) })
        if !hasEmmetOperator && !commonHTMLTags.contains(abbrev.lowercased()) {
            return nil
        }

        guard let nodes = parseSiblingList(abbrev), !nodes.isEmpty else {
            return nil
        }
        var firstCaretOffset: Int?
        var renderedParts: [String] = []
        for (index, node) in nodes.enumerated() {
            let prefix = index == 0 ? "" : "\n\(baseIndent)"
            let part = renderNode(
                node,
                baseIndent: baseIndent,
                indentUnit: indentUnit,
                isJSX: isJSX,
                currentOffset: renderedParts.joined().utf16.count + prefix.utf16.count,
                firstCaretOffset: &firstCaretOffset
            )
            renderedParts.append(prefix + part)
        }
        let insertion = renderedParts.joined()
        let finalCaret = firstCaretOffset ?? insertion.utf16.count
        return Expansion(replaceRange: abbrevRange, insertion: insertion, caretOffsetUTF16: finalCaret)
    }

    private struct EmmetNode {
        let tag: String
        let id: String?
        let classes: [String]
        let attributes: [(String, String)]
        let text: String?
        let count: Int
        let children: [EmmetNode]
    }

    private static func findAbbreviationStart(in nsText: NSString, lineStart: Int, caretUTF16: Int) -> Int {
        var idx = caretUTF16 - 1
        var braceDepth = 0
        var bracketDepth = 0
        while idx >= lineStart {
            let ch = nsText.character(at: idx)
            if ch == 0x7D { braceDepth += 1 } // '}'
            else if ch == 0x7B && braceDepth > 0 { braceDepth -= 1 } // '{'
            else if ch == 0x5D { bracketDepth += 1 } // ']'
            else if ch == 0x5B && bracketDepth > 0 { bracketDepth -= 1 } // '['
            else if braceDepth == 0 && bracketDepth == 0 {
                if ch == 0x20 || ch == 0x09 || ch == 0x3C || ch == 0x28 || ch == 0x29 || ch == 0x3B || ch == 0x2C {
                    return idx + 1
                }
                // Stop before closing `>` of a preceding HTML tag, unless part of Emmet `parent>child` chain.
                if ch == 0x3E {
                    // Check if there is an opening `<` on the same line closer than whitespace.
                    var probe = idx - 1
                    var looksLikeTagClose = false
                    while probe >= lineStart {
                        let p = nsText.character(at: probe)
                        if p == 0x3C { looksLikeTagClose = true; break }
                        if p == 0x3E { break }
                        probe -= 1
                    }
                    if looksLikeTagClose {
                        return idx + 1
                    }
                }
            }
            idx -= 1
        }
        return lineStart
    }

    private static func expandShortcut(_ abbrev: String, isJSX: Bool) -> (text: String, caretOffsetUTF16: Int)? {
        switch abbrev {
        case "link:css":
            let text = isJSX ? #"<link rel="stylesheet" href="" />"# : #"<link rel="stylesheet" href="">"#
            let offset = (text as NSString).range(of: #"href=""#).location + 6
            return (text, offset)
        case "script:src":
            let text = #"<script src=""></script>"#
            let offset = (text as NSString).range(of: #"src=""#).location + 5
            return (text, offset)
        case "a:link":
            let text = #"<a href="https://"></a>"#
            let offset = (text as NSString).range(of: #"https://"#).location + 8
            return (text, offset)
        case "img":
            let text = isJSX ? #"<img src="" alt="" />"# : #"<img src="" alt="">"#
            let offset = (text as NSString).range(of: #"src=""#).location + 5
            return (text, offset)
        default:
            if abbrev.hasPrefix("input:"), abbrev.count > 6 {
                let inputType = String(abbrev.dropFirst(6))
                guard inputType.allSatisfy({ $0.isLetter || $0 == "-" }) else { return nil }
                let text = isJSX ? #"<input type="\#(inputType)" />"# : #"<input type="\#(inputType)">"#
                return (text, text.utf16.count)
            }
            return nil
        }
    }

    private static func parseSiblingList(_ expr: String) -> [EmmetNode]? {
        let parts = splitTopLevel(expr, by: "+")
        var nodes: [EmmetNode] = []
        for part in parts {
            guard !part.isEmpty, let node = parseChildChain(part) else { return nil }
            nodes.append(node)
        }
        return nodes
    }

    private static func parseChildChain(_ expr: String) -> EmmetNode? {
        let segments = splitTopLevel(expr, by: ">")
        guard !segments.isEmpty else { return nil }
        var childNodes: [EmmetNode] = []
        for segment in segments.reversed() {
            guard !segment.isEmpty, let parsed = parseSingleNode(segment, children: childNodes) else {
                return nil
            }
            childNodes = [parsed]
        }
        return childNodes.first
    }

    private static func parseSingleNode(_ segment: String, children: [EmmetNode]) -> EmmetNode? {
        var remaining = segment
        var count = 1
        // Parse trailing `*N` outside `{}` / `[]`.
        if let starIdx = findTopLevelCharacter("*", in: remaining) {
            let countStr = String(remaining[remaining.index(after: starIdx)...])
            guard let parsedCount = Int(countStr), parsedCount >= 1, parsedCount <= maxMultiplication else {
                return nil
            }
            count = parsedCount
            remaining = String(remaining[..<starIdx])
        }

        // Extract `{text}`
        var textContent: String?
        if let openBrace = remaining.firstIndex(of: "{"),
           let closeBrace = remaining.lastIndex(of: "}"),
           closeBrace > openBrace {
            textContent = String(remaining[remaining.index(after: openBrace)..<closeBrace])
            remaining.removeSubrange(openBrace...closeBrace)
        }

        // Extract `[attr=val ...]`
        var attributes: [(String, String)] = []
        while let openBracket = remaining.firstIndex(of: "["),
              let closeBracket = remaining[openBracket...].firstIndex(of: "]") {
            let inside = String(remaining[remaining.index(after: openBracket)..<closeBracket])
            for token in inside.split(separator: " ") {
                let pair = token.split(separator: "=", maxSplits: 1)
                let key = String(pair[0])
                guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ":" }) else {
                    return nil
                }
                let rawVal = pair.count == 2 ? String(pair[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) : ""
                attributes.append((key, rawVal))
            }
            remaining.removeSubrange(openBracket...closeBracket)
        }

        // Parse tag, `#id`, `.class`
        var tag = ""
        var idValue: String?
        var classes: [String] = []
        enum Mode { case tag, id, cls }
        var mode: Mode = .tag
        var buffer = ""

        func flush() -> Bool {
            guard !buffer.isEmpty else { return mode == .tag }
            guard buffer.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
                return false
            }
            switch mode {
            case .tag: tag = buffer
            case .id: idValue = buffer
            case .cls: classes.append(buffer)
            }
            buffer = ""
            return true
        }

        for ch in remaining {
            if ch == "#" {
                guard flush() else { return nil }
                mode = .id
            } else if ch == "." {
                guard flush() else { return nil }
                mode = .cls
            } else {
                buffer.append(ch)
            }
        }
        guard flush() else { return nil }

        if tag.isEmpty {
            guard idValue != nil || !classes.isEmpty else { return nil }
            tag = "div"
        }
        guard let firstChar = tag.first, firstChar.isLetter else { return nil }
        return EmmetNode(
            tag: tag,
            id: idValue,
            classes: classes,
            attributes: attributes,
            text: textContent,
            count: count,
            children: children
        )
    }

    private static func renderNode(
        _ node: EmmetNode,
        baseIndent: String,
        indentUnit: String,
        isJSX: Bool,
        currentOffset: Int,
        firstCaretOffset: inout Int?
    ) -> String {
        var items: [String] = []
        var runningOffset = currentOffset
        let isVoid = !isJSX && WebTagEditingEngine.htmlVoidElements.contains(node.tag.lowercased())

        for idx in 0..<node.count {
            let prefix = idx == 0 ? "" : "\n\(baseIndent)"
            runningOffset += prefix.utf16.count

            var attrs = ""
            if let id = node.id {
                attrs += #" id="\#(id)""#
            }
            if !node.classes.isEmpty {
                let attrName = isJSX ? "className" : "class"
                attrs += #" \#(attrName)="\#(node.classes.joined(separator: " "))""#
            }
            for (k, v) in node.attributes {
                attrs += #" \#(k)="\#(v)""#
            }

            if isVoid {
                let rendered = "<\(node.tag)\(attrs)>"
                if firstCaretOffset == nil {
                    firstCaretOffset = runningOffset + rendered.utf16.count
                }
                items.append(prefix + rendered)
                runningOffset += rendered.utf16.count
            } else if node.children.isEmpty {
                let openTag = "<\(node.tag)\(attrs)>"
                let body = node.text ?? ""
                let closeTag = "</\(node.tag)>"
                if firstCaretOffset == nil {
                    firstCaretOffset = runningOffset + openTag.utf16.count + body.utf16.count
                }
                let rendered = openTag + body + closeTag
                items.append(prefix + rendered)
                runningOffset += rendered.utf16.count
            } else {
                let openTag = "<\(node.tag)\(attrs)>\n\(baseIndent)\(indentUnit)"
                runningOffset += openTag.utf16.count
                let childRendered = node.children.enumerated().map { childIdx, child -> String in
                    let childPrefix = childIdx == 0 ? "" : "\n\(baseIndent)\(indentUnit)"
                    runningOffset += childPrefix.utf16.count
                    let text = renderNode(
                        child,
                        baseIndent: baseIndent + indentUnit,
                        indentUnit: indentUnit,
                        isJSX: isJSX,
                        currentOffset: runningOffset,
                        firstCaretOffset: &firstCaretOffset
                    )
                    runningOffset += text.utf16.count
                    return childPrefix + text
                }.joined()
                let closeTag = "\n\(baseIndent)</\(node.tag)>"
                runningOffset += closeTag.utf16.count
                items.append(prefix + openTag + childRendered + closeTag)
            }
        }
        return items.joined()
    }

    private static func splitTopLevel(_ value: String, by separator: Character) -> [String] {
        var result: [String] = []
        var current = ""
        var braceDepth = 0
        var bracketDepth = 0
        for ch in value {
            if ch == "{" { braceDepth += 1 }
            else if ch == "}" && braceDepth > 0 { braceDepth -= 1 }
            else if ch == "[" { bracketDepth += 1 }
            else if ch == "]" && bracketDepth > 0 { bracketDepth -= 1 }
            else if ch == separator && braceDepth == 0 && bracketDepth == 0 {
                result.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        result.append(current)
        return result
    }

    private static func findTopLevelCharacter(_ target: Character, in value: String) -> String.Index? {
        var braceDepth = 0
        var bracketDepth = 0
        var idx = value.startIndex
        while idx < value.endIndex {
            let ch = value[idx]
            if ch == "{" { braceDepth += 1 }
            else if ch == "}" && braceDepth > 0 { braceDepth -= 1 }
            else if ch == "[" { bracketDepth += 1 }
            else if ch == "]" && bracketDepth > 0 { bracketDepth -= 1 }
            else if ch == target && braceDepth == 0 && bracketDepth == 0 {
                return idx
            }
            idx = value.index(after: idx)
        }
        return nil
    }
}

// MARK: - Smart Auto-Closing Pairs & Smart Enter

enum EditorAutoPairEngine {
    enum Action: Equatable, Sendable {
        case wrapSelection(open: String, close: String)
        case insertPair(open: String, close: String)
        case skipClosingCharacter
    }

    private static let pairMap: [String: String] = [
        "(": ")",
        "[": "]",
        "{": "}",
        "\"": "\"",
        "'": "'",
        "`": "`"
    ]

    private static let closingDelimiters: Set<String> = [")", "]", "}", "\"", "'", "`"]

    /// Decides whether typing `inserted` (single character) should wrap selection, skip over an
    /// existing closing delimiter, auto-insert a matching closing delimiter, or pass through.
    static func action(
        for inserted: String,
        in text: String,
        selectedRange: NSRange
    ) -> Action? {
        guard inserted.utf16.count == 1 else { return nil }
        let nsText = text as NSString
        guard selectedRange.location != NSNotFound,
              NSMaxRange(selectedRange) <= nsText.length else {
            return nil
        }

        // 1. Wrap non-empty selection when typing an opening bracket or quote.
        if selectedRange.length > 0, let close = pairMap[inserted] {
            return .wrapSelection(open: inserted, close: close)
        }

        guard selectedRange.length == 0 else { return nil }
        let caret = selectedRange.location
        let nextChar: unichar? = caret < nsText.length ? nsText.character(at: caret) : nil
        let prevChar: unichar? = caret > 0 ? nsText.character(at: caret - 1) : nil

        // 2. Skip-over when typing a closing delimiter that already sits immediately after caret.
        if closingDelimiters.contains(inserted),
           let nextChar,
           let insertedScalar = inserted.utf16.first,
           nextChar == insertedScalar {
            // Do not skip an escaped quote (`\"`).
            if prevChar != 0x5C {
                return .skipClosingCharacter
            }
        }

        // 3. Auto-insert matching closing delimiter when caret is not immediately before a word character.
        guard let close = pairMap[inserted] else { return nil }
        let isQuote = (inserted == "\"" || inserted == "'" || inserted == "`")
        if isQuote {
            // Avoid stray quote after an identifier/apostrophe (e.g. `don't`) or escape (`\"`).
            if let prevChar, isWordOrQuote(prevChar) || prevChar == 0x5C {
                return nil
            }
            if let nextChar, isWordOrQuote(nextChar) {
                return nil
            }
        } else if let nextChar, isWordChar(nextChar) {
            return nil
        }

        return .insertPair(open: inserted, close: close)
    }

    /// Returns `true` when `caretUTF16` sits inside an empty auto-closed pair such as `(|)` or `"|"`.
    static func isBetweenEmptyPair(in text: String, caretUTF16: Int) -> Bool {
        let nsText = text as NSString
        guard caretUTF16 > 0, caretUTF16 < nsText.length else { return false }
        let prev = nsText.substring(with: NSRange(location: caretUTF16 - 1, length: 1))
        let next = nsText.substring(with: NSRange(location: caretUTF16, length: 1))
        return pairMap[prev] == next
    }

    /// Computes a 3-line indented expansion when pressing Enter inside `<div>|</div>`, `{|}`, `[|]`, or `(|)`.
    static func smartNewlineInsertion(
        in text: String,
        caretUTF16: Int,
        indentUnit: String = "    ",
        fileExtension: String
    ) -> (insertion: String, caretOffsetUTF16: Int)? {
        let nsText = text as NSString
        guard caretUTF16 > 0, caretUTF16 < nsText.length else { return nil }
        let lineRange = nsText.lineRange(for: NSRange(location: caretUTF16 - 1, length: 0))
        let linePrefix = nsText.substring(with: NSRange(location: lineRange.location, length: caretUTF16 - lineRange.location))
        let baseIndent = String(linePrefix.prefix { $0 == " " || $0 == "\t" })

        let prev = nsText.character(at: caretUTF16 - 1)
        let next = nsText.character(at: caretUTF16)

        let isBracketPair = (prev == 0x7B && next == 0x7D) // { }
            || (prev == 0x5B && next == 0x5D)              // [ ]
            || (prev == 0x28 && next == 0x29)              // ( )

        let isHTMLTagPair: Bool = {
            guard WebLanguageScope.tagEditableExtensions.contains(fileExtension.lowercased()),
                  prev == 0x3E, // '>'
                  caretUTF16 + 2 <= nsText.length,
                  next == 0x3C, // '<'
                  nsText.character(at: caretUTF16 + 1) == 0x2F // '/'
            else { return false }
            return true
        }()

        guard isBracketPair || isHTMLTagPair else { return nil }
        let middleLine = "\n\(baseIndent)\(indentUnit)"
        let insertion = "\(middleLine)\n\(baseIndent)"
        return (insertion, middleLine.utf16.count)
    }

    private static func isWordChar(_ ch: unichar) -> Bool {
        (ch >= 0x41 && ch <= 0x5A) || (ch >= 0x61 && ch <= 0x7A) || (ch >= 0x30 && ch <= 0x39) || ch == 0x5F
    }

    private static func isWordOrQuote(_ ch: unichar) -> Bool {
        isWordChar(ch) || ch == 0x22 || ch == 0x27 || ch == 0x60
    }
}

// MARK: - CSS / HTML / JS / TS Gutter Color Swatches

enum ColorLiteralFormat: Equatable, Sendable {
    case hex3
    case hex4
    case hex6
    case hex8
    case rgb
    case rgba
    case hsl
    case hsla
}

struct EditorColorSwatch: Identifiable, Equatable, Sendable {
    let line: Int
    let utf16Range: NSRange
    let rawText: String
    let format: ColorLiteralFormat
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    var id: String { "\(line):\(utf16Range.location):\(utf16Range.length)" }
}

enum EditorColorSwatchDiscovery {
    private static let colorRegex: NSRegularExpression = {
        let pattern = #"(?:(?<![A-Za-z0-9_])#(?:[0-9A-Fa-f]{8}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{3})(?![0-9A-Za-z_]))|(?:\brgba?\(\s*\d{1,3}%?\s*[,\s]\s*\d{1,3}%?\s*[,\s]\s*\d{1,3}%?(?:\s*[,/]\s*(?:\d*\.?\d+%?))?\s*\))|(?:\bhsla?\(\s*\d{1,3}(?:\.\d+)?(?:deg|rad|turn)?\s*[,\s]\s*\d{1,3}(?:\.\d+)?%\s*[,\s]\s*\d{1,3}(?:\.\d+)?%(?:\s*[,/]\s*(?:\d*\.?\d+%?))?\s*\))"#
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    /// Discovers color literals keyed by 1-based line number (first swatch per line for gutter display).
    static func discover(
        in text: String,
        url: URL,
        maxBytes: Int = 512 * 1024,
        maxSwatches: Int = 500
    ) -> [Int: EditorColorSwatch] {
        guard WebLanguageScope.isColorSwatchEligible(url),
              text.utf8.count <= maxBytes,
              !text.isEmpty else {
            return [:]
        }
        let nsText = text as NSString
        let matches = colorRegex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return [:] }

        var swatchesByLine: [Int: EditorColorSwatch] = [:]
        var currentLine = 1
        var scanOffset = 0

        for match in matches {
            if swatchesByLine.count >= maxSwatches { break }
            let range = match.range
            while scanOffset < range.location {
                if nsText.character(at: scanOffset) == 0x0A {
                    currentLine += 1
                }
                scanOffset += 1
            }
            if swatchesByLine[currentLine] != nil {
                continue
            }
            let raw = nsText.substring(with: range)
            guard let parsed = parseColorLiteral(raw) else { continue }
            swatchesByLine[currentLine] = EditorColorSwatch(
                line: currentLine,
                utf16Range: range,
                rawText: raw,
                format: parsed.format,
                red: parsed.red,
                green: parsed.green,
                blue: parsed.blue,
                alpha: parsed.alpha
            )
        }
        return swatchesByLine
    }

    static func parseColorLiteral(
        _ raw: String
    ) -> (format: ColorLiteralFormat, red: Double, green: Double, blue: Double, alpha: Double)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            switch hex.count {
            case 3:
                guard let v = UInt32(hex, radix: 16) else { return nil }
                let r = Double((v >> 8) & 0xF) / 15.0
                let g = Double((v >> 4) & 0xF) / 15.0
                let b = Double(v & 0xF) / 15.0
                return (.hex3, r, g, b, 1.0)
            case 4:
                guard let v = UInt32(hex, radix: 16) else { return nil }
                let r = Double((v >> 12) & 0xF) / 15.0
                let g = Double((v >> 8) & 0xF) / 15.0
                let b = Double((v >> 4) & 0xF) / 15.0
                let a = Double(v & 0xF) / 15.0
                return (.hex4, r, g, b, a)
            case 6:
                guard let v = UInt32(hex, radix: 16) else { return nil }
                let r = Double((v >> 16) & 0xFF) / 255.0
                let g = Double((v >> 8) & 0xFF) / 255.0
                let b = Double(v & 0xFF) / 255.0
                return (.hex6, r, g, b, 1.0)
            case 8:
                guard let v = UInt32(hex, radix: 16) else { return nil }
                let r = Double((v >> 24) & 0xFF) / 255.0
                let g = Double((v >> 16) & 0xFF) / 255.0
                let b = Double((v >> 8) & 0xFF) / 255.0
                let a = Double(v & 0xFF) / 255.0
                return (.hex8, r, g, b, a)
            default:
                return nil
            }
        }

        let lower = trimmed.lowercased()
        guard let open = lower.firstIndex(of: "("), lower.hasSuffix(")") else { return nil }
        let fn = String(lower[..<open])
        let inner = String(lower[lower.index(after: open)..<lower.index(before: lower.endIndex)])
        let tokens = inner
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard tokens.count == 3 || tokens.count == 4 else { return nil }

        let alpha: Double
        if tokens.count == 4 {
            guard let parsedAlpha = parseAlphaComponent(tokens[3]) else { return nil }
            alpha = parsedAlpha
        } else {
            alpha = 1.0
        }

        if fn == "rgb" || fn == "rgba" {
            guard let r = parseRGBChannel(tokens[0]),
                  let g = parseRGBChannel(tokens[1]),
                  let b = parseRGBChannel(tokens[2]) else { return nil }
            let format: ColorLiteralFormat = (fn == "rgba" || tokens.count == 4) ? .rgba : .rgb
            return (format, r, g, b, alpha)
        }

        if fn == "hsl" || fn == "hsla" {
            guard let h = parseHueDegrees(tokens[0]),
                  let s = parsePercent(tokens[1]),
                  let l = parsePercent(tokens[2]) else { return nil }
            let (r, g, b) = hslToRGB(h: h, s: s, l: l)
            let format: ColorLiteralFormat = (fn == "hsla" || tokens.count == 4) ? .hsla : .hsl
            return (format, r, g, b, alpha)
        }
        return nil
    }

    /// Formats an RGBA color back to source text while respecting the original literal syntax.
    static func formatColor(
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double,
        preserving format: ColorLiteralFormat
    ) -> String {
        let r = min(max(red, 0), 1)
        let g = min(max(green, 0), 1)
        let b = min(max(blue, 0), 1)
        let a = min(max(alpha, 0), 1)
        let ri = Int((r * 255.0).rounded())
        let gi = Int((g * 255.0).rounded())
        let bi = Int((b * 255.0).rounded())
        let ai = Int((a * 255.0).rounded())

        switch format {
        case .hex3, .hex6:
            if ai < 255 {
                return String(format: "#%02x%02x%02x%02x", ri, gi, bi, ai)
            }
            return String(format: "#%02x%02x%02x", ri, gi, bi)
        case .hex4, .hex8:
            return String(format: "#%02x%02x%02x%02x", ri, gi, bi, ai)
        case .rgb:
            if ai < 255 {
                return "rgba(\(ri), \(gi), \(bi), \(formatAlpha(a)))"
            }
            return "rgb(\(ri), \(gi), \(bi))"
        case .rgba:
            return "rgba(\(ri), \(gi), \(bi), \(formatAlpha(a)))"
        case .hsl:
            let (h, s, l) = rgbToHSL(r: r, g: g, b: b)
            if ai < 255 {
                return "hsla(\(h), \(s)%, \(l)%, \(formatAlpha(a)))"
            }
            return "hsl(\(h), \(s)%, \(l)%)"
        case .hsla:
            let (h, s, l) = rgbToHSL(r: r, g: g, b: b)
            return "hsla(\(h), \(s)%, \(l)%, \(formatAlpha(a)))"
        }
    }

    private static func formatAlpha(_ a: Double) -> String {
        let rounded = (a * 100.0).rounded() / 100.0
        if rounded == 1.0 { return "1" }
        if rounded == 0.0 { return "0" }
        var text = String(format: "%.2f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private static func parseRGBChannel(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let pct = Double(token.dropLast()), pct >= 0, pct <= 100 else { return nil }
            return pct / 100.0
        }
        guard let v = Double(token), v >= 0, v <= 255 else { return nil }
        return v / 255.0
    }

    private static func parseAlphaComponent(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let pct = Double(token.dropLast()), pct >= 0, pct <= 100 else { return nil }
            return pct / 100.0
        }
        guard let v = Double(token), v >= 0, v <= 1 else { return nil }
        return v
    }

    private static func parsePercent(_ token: String) -> Double? {
        guard token.hasSuffix("%"), let v = Double(token.dropLast()), v >= 0, v <= 100 else { return nil }
        return v / 100.0
    }

    private static func parseHueDegrees(_ token: String) -> Double? {
        if token.hasSuffix("deg") {
            return Double(token.dropLast(3)).map { $0.truncatingRemainder(dividingBy: 360.0) }
        }
        if token.hasSuffix("turn") {
            return Double(token.dropLast(4)).map { ($0 * 360.0).truncatingRemainder(dividingBy: 360.0) }
        }
        if token.hasSuffix("rad") {
            return Double(token.dropLast(3)).map { ($0 * 180.0 / .pi).truncatingRemainder(dividingBy: 360.0) }
        }
        return Double(token).map { $0.truncatingRemainder(dividingBy: 360.0) }
    }

    private static func hslToRGB(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
        let hue = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let x = c * (1.0 - abs((hue / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - c / 2.0
        let (r1, g1, b1): (Double, Double, Double)
        switch hue {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }

    private static func rgbToHSL(r: Double, g: Double, b: Double) -> (Int, Int, Int) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0
        let s: Double = delta == 0 ? 0 : delta / (1.0 - abs(2.0 * l - 1.0))
        var h: Double = 0
        if delta != 0 {
            if maxC == r {
                h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                h = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                h = 60.0 * (((r - g) / delta) + 4.0)
            }
        }
        if h < 0 { h += 360.0 }
        return (Int(h.rounded()) % 360, Int((s * 100.0).rounded()), Int((l * 100.0).rounded()))
    }
}

// MARK: - Cmd+Click Web / JS / TS / CSS / HTML Document Link Resolver

enum WebDocumentLinkResolver {
    enum Target: Equatable, Sendable {
        case localFile(URL)
        case externalURL(URL)
    }

    struct ResolvedLink: Equatable, Sendable {
        let utf16Range: NSRange
        let target: Target
    }

    private static let jsModuleProbeExtensions = [
        "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "json", "css", "scss", "vue", "svelte"
    ]
    private static let jsIndexCandidates = [
        "index.ts", "index.tsx", "index.js", "index.jsx", "index.mjs", "index.cjs"
    ]

    /// Resolves a `Cmd+Click`-able path or URL at `utf16Index` in HTML/CSS/JS/TS source files.
    static func link(
        in text: String,
        atUTF16Index utf16Index: Int,
        documentURL: URL,
        workspaceRootURL: URL?,
        fileExists: (URL) -> Bool
    ) -> ResolvedLink? {
        guard WebLanguageScope.isWebLinkEligible(documentURL) else { return nil }
        let nsText = text as NSString
        guard utf16Index >= 0, utf16Index < nsText.length else { return nil }

        let lineRange = nsText.lineRange(for: NSRange(location: utf16Index, length: 0))
        let line = nsText.substring(with: lineRange)
        let localOffset = utf16Index - lineRange.location

        // 1. Check quoted string or CSS url(...) literal containing the pointer.
        if let candidate = extractQuotedOrCSSURLCandidate(in: line, localUTF16Offset: localOffset) {
            let fullRange = NSRange(location: lineRange.location + candidate.range.location, length: candidate.range.length)
            if let target = resolveTarget(
                specifier: candidate.value,
                documentURL: documentURL,
                workspaceRootURL: workspaceRootURL,
                fileExists: fileExists
            ) {
                return ResolvedLink(utf16Range: fullRange, target: target)
            }
        }

        // 2. Check bare http(s):// URL under the pointer (e.g. inside comments or HTML text).
        if let bareURL = extractBareHTTPURL(in: line, localUTF16Offset: localOffset),
           let parsed = URL(string: bareURL.value) {
            let fullRange = NSRange(location: lineRange.location + bareURL.range.location, length: bareURL.range.length)
            return ResolvedLink(utf16Range: fullRange, target: .externalURL(parsed))
        }

        return nil
    }

    private static func extractQuotedOrCSSURLCandidate(
        in line: String,
        localUTF16Offset: Int
    ) -> (range: NSRange, value: String)? {
        let nsLine = line as NSString
        guard localUTF16Offset >= 0, localUTF16Offset < nsLine.length else { return nil }

        // Check quoted string `'...'`, `"..."`, or `` `...` `` around `localUTF16Offset`.
        for quoteChar: unichar in [0x22, 0x27, 0x60] {
            var left = localUTF16Offset
            while left >= 0 {
                if nsLine.character(at: left) == quoteChar { break }
                left -= 1
            }
            guard left >= 0 else { continue }
            var right = localUTF16Offset
            while right < nsLine.length {
                if right > left && nsLine.character(at: right) == quoteChar { break }
                right += 1
            }
            if right < nsLine.length, left < localUTF16Offset, localUTF16Offset < right {
                let innerRange = NSRange(location: left + 1, length: right - left - 1)
                let raw = nsLine.substring(with: innerRange).trimmingCharacters(in: .whitespaces)
                if !raw.isEmpty {
                    return (innerRange, raw)
                }
            }
        }

        // Check unquoted CSS `url(path/to/asset.png)`.
        let urlPattern = try? NSRegularExpression(pattern: #"url\(\s*([^"'()\s]+)\s*\)"#, options: [.caseInsensitive])
        if let matches = urlPattern?.matches(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)) {
            for match in matches {
                let groupRange = match.range(at: 1)
                if localUTF16Offset >= groupRange.location && localUTF16Offset < NSMaxRange(groupRange) {
                    return (groupRange, nsLine.substring(with: groupRange))
                }
            }
        }
        return nil
    }

    private static func extractBareHTTPURL(
        in line: String,
        localUTF16Offset: Int
    ) -> (range: NSRange, value: String)? {
        let nsLine = line as NSString
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s"'<>()\]`]+"#, options: [.caseInsensitive]) else {
            return nil
        }
        for match in regex.matches(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)) {
            var range = match.range
            if localUTF16Offset >= range.location && localUTF16Offset < NSMaxRange(range) {
                var raw = nsLine.substring(with: range)
                while let last = raw.last, [".", ",", ";", ":"].contains(last) {
                    raw.removeLast()
                    range.length -= 1
                }
                return (range, raw)
            }
        }
        return nil
    }

    private static func resolveTarget(
        specifier: String,
        documentURL: URL,
        workspaceRootURL: URL?,
        fileExists: (URL) -> Bool
    ) -> Target? {
        let trimmed = specifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("data:"), !trimmed.hasPrefix("javascript:") else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return URL(string: trimmed).map(Target.externalURL)
        }

        // Strip query string and fragment before filesystem probing (e.g. `./app.css?v=2#top`).
        let cleanPath = trimmed
            .split(separator: "#", maxSplits: 1).first
            .flatMap { $0.split(separator: "?", maxSplits: 1).first }
            .map(String.init) ?? trimmed
        guard !cleanPath.isEmpty else { return nil }

        let baseDir = documentURL.deletingLastPathComponent()
        var candidateBases: [URL] = []

        if cleanPath.hasPrefix("/") {
            if let root = workspaceRootURL {
                let rel = String(cleanPath.dropFirst())
                candidateBases.append(root.appendingPathComponent(rel))
                candidateBases.append(root.appendingPathComponent("public").appendingPathComponent(rel))
            }
        } else if cleanPath.hasPrefix("@/"), let root = workspaceRootURL {
            let rel = String(cleanPath.dropFirst(2))
            candidateBases.append(root.appendingPathComponent("src").appendingPathComponent(rel))
            candidateBases.append(root.appendingPathComponent(rel))
        } else if cleanPath.hasPrefix("./") || cleanPath.hasPrefix("../") || cleanPath.contains("/") || cleanPath.contains(".") {
            candidateBases.append(baseDir.appendingPathComponent(cleanPath))
            if let root = workspaceRootURL, !cleanPath.hasPrefix(".") {
                candidateBases.append(root.appendingPathComponent(cleanPath))
            }
        } else {
            return nil
        }

        for rawCandidate in candidateBases {
            let candidate = rawCandidate.standardizedFileURL
            if fileExists(candidate) {
                return .localFile(candidate)
            }
            // Probe TS/JS/CSS module extensions for extensionless imports (e.g. `import { x } from './utils'`).
            if candidate.pathExtension.isEmpty {
                for ext in jsModuleProbeExtensions {
                    let withExt = candidate.appendingPathExtension(ext)
                    if fileExists(withExt) {
                        return .localFile(withExt)
                    }
                }
                for idxName in jsIndexCandidates {
                    let indexFile = candidate.appendingPathComponent(idxName)
                    if fileExists(indexFile) {
                        return .localFile(indexFile)
                    }
                }
            } else if candidate.pathExtension.lowercased() == "js" || candidate.pathExtension.lowercased() == "mjs" {
                // TypeScript ESM projects often import `./foo.js` while the source file on disk is `./foo.ts` or `./foo.tsx`.
                let stem = candidate.deletingPathExtension()
                for tsExt in ["ts", "tsx", "mts"] {
                    let tsFile = stem.appendingPathExtension(tsExt)
                    if fileExists(tsFile) {
                        return .localFile(tsFile)
                    }
                }
            }
        }

        return nil
    }
}
