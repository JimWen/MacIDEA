import AppKit
import MacIDEACoreContracts

/// Applies the adapter selected by the bundled file-format mapping.
enum SyntaxHighlighter {
    static func semanticTokenRole(
        for tokenType: String,
        modifiers: [String]
    ) -> SyntaxHighlightingColorRole? {
        switch tokenType {
        case "namespace", "module", "package":
            return .type
        case "type", "class", "enum", "interface", "struct", "builtinType":
            return .type
        case "typeParameter":
            return .typeParameter
        case "parameter":
            return .parameter
        case "variable":
            if modifiers.contains("readonly") || modifiers.contains("constant") || modifiers.contains("defaultLibrary") {
                return .constant
            }
            return .variable
        case "property", "field":
            return .property
        case "enumMember":
            return .constant
        case "function", "method":
            return modifiers.contains("declaration") || modifiers.contains("definition")
                ? .functionDeclaration
                : .functionCall
        case "macro", "decorator", "attribute":
            return .annotation
        case "keyword", "modifier":
            return .keyword
        case "comment":
            return modifiers.contains("documentation") ? .documentationComment : .comment
        case "string", "regexp":
            return .string
        case "number":
            return .number
        case "operator":
            return .operator
        case "label":
            return .annotation
        default:
            return nil
        }
    }

    static func applyLspSemanticTokens(
        _ tokens: [LanguageServerSemanticToken],
        to storage: NSTextStorage,
        lineOffset: (Int) -> Int,
        fileName: String?,
        fileExtension: String,
        isDark: Bool,
        lineRange: ClosedRange<Int>? = nil
    ) {
        guard storage.length > 0, !tokens.isEmpty else { return }
        let basePalette = CodeEditorPalette(
            isDark: isDark,
            theme: MacIDEATheme.resolvedUITheme(isDark: isDark),
            schemeID: AppThemeRuntime.shared.editorColorSchemeID
        )
        let format = SyntaxHighlightingRegistry.bundled.format(
            fileName: fileName,
            fileExtension: fileExtension
        )
        let palette = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: format?.id,
            base: basePalette
        )
        let baseFont = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let totalLength = storage.length
        storage.beginEditing()
        for token in tokens {
            if let lineRange {
                if token.line < lineRange.lowerBound { continue }
                if token.line > lineRange.upperBound { break }
            }
            guard token.line >= 0, token.utf16Column >= 0, token.length > 0,
                  let role = semanticTokenRole(for: token.tokenType, modifiers: token.tokenModifiers) else {
                continue
            }
            let start = lineOffset(token.line) + token.utf16Column
            guard start >= 0, start + token.length <= totalLength else { continue }
            let range = NSRange(location: start, length: token.length)
            storage.addAttribute(.foregroundColor, value: palette.color(for: role), range: range)
            if let style = palette.tokenStyle(for: role) {
                applyTokenDecorations(style, baseFont: baseFont, to: storage, range: range)
            }
        }
        storage.endEditing()
    }

    static func applyJavaSemanticHighlights(
        _ highlights: [JavaSyntaxHighlight],
        to storage: NSTextStorage,
        isDark: Bool
    ) {
        guard storage.length > 0, !highlights.isEmpty else { return }
        let basePalette = CodeEditorPalette(
            isDark: isDark,
            theme: MacIDEATheme.resolvedUITheme(isDark: isDark),
            schemeID: AppThemeRuntime.shared.editorColorSchemeID
        )
        let palette = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: SyntaxHighlightingRegistry.bundled.format(
                fileName: nil,
                fileExtension: "java"
            )?.id,
            base: basePalette
        )
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        for highlight in highlights {
            guard let role = SyntaxHighlightingColorRole(rawValue: highlight.role) else { continue }
            let range = NSIntersectionRange(highlight.range, fullRange)
            guard range.length == highlight.range.length else { continue }
            storage.addAttribute(.foregroundColor, value: palette.color(for: role), range: range)
        }
        storage.endEditing()
    }

    static func apply(
        to storage: NSTextStorage,
        font: NSFont,
        fileName: String? = nil,
        fileExtension: String,
        isDark: Bool,
        range: NSRange? = nil
    ) {
        let fullRange = NSRange(location: 0, length: storage.length)
        guard fullRange.length > 0 else { return }
        let target = targetRange(for: range, in: storage.mutableString, limit: fullRange)
        applyExact(
            to: storage,
            font: font,
            fileName: fileName,
            fileExtension: fileExtension,
            isDark: isDark,
            range: target
        )
    }

    static func applyExact(
        to storage: NSTextStorage,
        font: NSFont,
        fileName: String? = nil,
        fileExtension: String,
        isDark: Bool,
        range target: NSRange,
        indexedColors: ((SyntaxHighlightingPalette) -> Void)? = nil
    ) {
        guard target.length > 0 else { return }
        let basePalette = CodeEditorPalette(
            isDark: isDark,
            theme: MacIDEATheme.resolvedUITheme(isDark: isDark),
            schemeID: AppThemeRuntime.shared.editorColorSchemeID
        )
        let format = SyntaxHighlightingRegistry.bundled.format(
            fileName: fileName,
            fileExtension: fileExtension
        )
        let palette = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: format?.id,
            base: basePalette
        )
        let adapter = format?.adapter ?? .generic

        storage.beginEditing()
        storage.setAttributes([
            .font: font,
            .paragraphStyle: MacIDEATheme.editorParagraphStyle,
            .ligature: MacIDEATheme.editorLigatureAttribute,
            .foregroundColor: palette.text
        ], range: target)

        if LanguageSyntaxProfileRegistry.shared.isFileDisabled(fileName: fileName, fileExtension: fileExtension)
            || (format.map { LanguageSyntaxProfileRegistry.shared.isLanguageDisabled($0.id) } ?? false) {
            storage.endEditing()
            return
        }

        if let indexedColors {
            indexedColors(palette)
            applySchemeFontTraits(palette: palette, baseFont: font, to: storage, range: target)
            storage.endEditing()
            return
        }

        switch adapter {
        case .config:
            ConfigSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        case .envFile:
            EnvSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        case .generic:
            GenericSyntaxHighlightingAdapter.apply(
                to: storage,
                palette: palette,
                range: target,
                fileExtension: fileExtension,
                fileName: fileName
            )
        case .ini:
            INISyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        case .json:
            JSONSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        case .properties:
            PropertiesSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        case .toml:
            TOMLSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        case .xml:
            XMLSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        case .yaml:
            YAMLSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: target)
        }
        applySchemeFontTraits(palette: palette, baseFont: font, to: storage, range: target)
        storage.endEditing()
    }

    private static func applyTokenDecorations(
        _ style: SyntaxTokenStyle,
        baseFont: NSFont?,
        to storage: NSTextStorage,
        range: NSRange
    ) {
        if let baseFont, style.isBold || style.isItalic {
            var traits: NSFontTraitMask = []
            if style.isBold { traits.insert(.boldFontMask) }
            if style.isItalic { traits.insert(.italicFontMask) }
            let styledFont = NSFontManager.shared.convert(baseFont, toHaveTrait: traits)
            storage.addAttribute(.font, value: styledFont, range: range)
        }
        if style.isUnderlined {
            storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        if style.isStrikethrough {
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
    }

    /// Applies scheme-level font traits and text decorations (bold, italic,
    /// underline, strikethrough) across all syntax roles configured on the active
    /// `EditorColorScheme` in a single attribute pass.
    private static func applySchemeFontTraits(
        palette: SyntaxHighlightingPalette,
        baseFont: NSFont,
        to storage: NSTextStorage,
        range: NSRange
    ) {
        guard let styles = palette.tokenStyles else { return }
        var decoratedRoles: [(color: NSColor, style: SyntaxTokenStyle)] = []
        for role in SyntaxHighlightingColorRole.allCases {
            let style = styles.style(for: role)
            if style.isBold || style.isItalic || style.isUnderlined || style.isStrikethrough {
                decoratedRoles.append((palette.color(for: role), style))
            }
        }
        guard !decoratedRoles.isEmpty else { return }
        var fontCache: [UInt8: NSFont] = [:]
        func resolvedFont(bold: Bool, italic: Bool) -> NSFont {
            let key: UInt8 = (bold ? 1 : 0) | (italic ? 2 : 0)
            if let cached = fontCache[key] { return cached }
            var traits: NSFontTraitMask = []
            if bold { traits.insert(.boldFontMask) }
            if italic { traits.insert(.italicFontMask) }
            let font = NSFontManager.shared.convert(baseFont, toHaveTrait: traits)
            fontCache[key] = font
            return font
        }
        storage.enumerateAttribute(.foregroundColor, in: range, options: []) { value, subRange, _ in
            guard let color = value as? NSColor,
                  let match = decoratedRoles.first(where: { $0.color == color }) else { return }
            let style = match.style
            if style.isBold || style.isItalic {
                storage.addAttribute(
                    .font,
                    value: resolvedFont(bold: style.isBold, italic: style.isItalic),
                    range: subRange
                )
            }
            if style.isUnderlined {
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: subRange)
            }
            if style.isStrikethrough {
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: subRange)
            }
        }
    }

    /// Caps line expansion in `targetRange` so huge single-line minified files
    /// (e.g. minified JSON) never blow up a viewport-sized highlight pass into
    /// a multi-megabyte synchronous lex.
    static let maximumLineExpansionCharacters = 16_384
    private static let maximumOversizedPadCharacters = 1_024

    /// Re-color the edited lines plus a small bounded pad so a token that crosses
    /// the caret or a nearby comment is not left half-styled, without ever scanning
    /// an entire multi-megabyte single line.
    static func targetRange(for range: NSRange?, in source: NSString, limit: NSRange) -> NSRange {
        guard let range else { return limit }
        let safe = NSIntersectionRange(range, limit)
        guard source.length > 0 else { return safe }
        let halfWindow = maximumLineExpansionCharacters / 2
        let lower = boundedLineStart(from: safe.location, maxLookback: halfWindow, in: source)
        let upperAnchor = min(source.length, max(safe.location, NSMaxRange(safe)))
        var upper = boundedLineEnd(from: upperAnchor, maxLookahead: halfWindow, in: source)

        var start = lower
        if start > 0 {
            let prev = source.character(at: start - 1)
            if prev == 10 || prev == 13 {
                let prevLineAnchor = (prev == 10 && start >= 2 && source.character(at: start - 2) == 13)
                    ? start - 2
                    : start - 1
                start = boundedLineStart(
                    from: prevLineAnchor,
                    maxLookback: max(0, maximumOversizedPadCharacters - (start - prevLineAnchor)),
                    in: source
                )
            } else {
                start = boundedLineStart(from: start, maxLookback: maximumOversizedPadCharacters, in: source)
            }
        }
        if upper < source.length {
            upper = boundedLineEnd(from: upper, maxLookahead: maximumOversizedPadCharacters, in: source)
        }
        return NSIntersectionRange(NSRange(location: start, length: max(0, upper - start)), limit)
    }

    private static func boundedLineStart(
        from location: Int,
        maxLookback: Int,
        in source: NSString
    ) -> Int {
        let clamped = min(max(0, location), source.length)
        let floorIndex = max(0, clamped - maxLookback)
        var cursor = clamped
        while cursor > floorIndex {
            let prev = source.character(at: cursor - 1)
            if prev == 10 || prev == 13 {
                return cursor
            }
            cursor -= 1
        }
        return floorIndex
    }

    private static func boundedLineEnd(
        from location: Int,
        maxLookahead: Int,
        in source: NSString
    ) -> Int {
        let clamped = min(max(0, location), source.length)
        let ceiling = min(source.length, clamped + maxLookahead)
        var cursor = clamped
        while cursor < ceiling {
            let ch = source.character(at: cursor)
            if ch == 10 {
                return cursor + 1
            }
            if ch == 13 {
                if cursor + 1 < source.length && source.character(at: cursor + 1) == 10 {
                    return cursor + 2
                }
                return cursor + 1
            }
            cursor += 1
        }
        return ceiling
    }
}

/// Shared line-scanning and attribute helpers used across declarative config
/// syntax highlighting adapters (Config, Env, INI, Properties, TOML, YAML, Generic).
enum SyntaxHighlightingLineScan {
    static func lineRange(containing location: Int, in source: NSString) -> NSRange {
        source.lineRange(
            for: NSRange(location: min(max(0, location), max(0, source.length - 1)), length: 0)
        )
    }

    static func lineContentRange(in source: NSString, lineRange: NSRange) -> NSRange {
        var end = NSMaxRange(lineRange)
        while end > lineRange.location {
            let character = source.character(at: end - 1)
            guard character == 10 || character == 13 else { break }
            end -= 1
        }
        return NSRange(location: lineRange.location, length: end - lineRange.location)
    }

    static func trimmedRange(in source: NSString, range: NSRange) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        while start < end, isWhitespace(source.character(at: start)) { start += 1 }
        while end > start, isWhitespace(source.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    static func isWhitespace(_ character: unichar) -> Bool {
        character == 32 || character == 9
    }

    static func addColor(
        _ color: NSColor,
        to storage: NSTextStorage,
        range: NSRange,
        limitedTo target: NSRange
    ) {
        let affectedRange = NSIntersectionRange(range, target)
        guard affectedRange.length > 0 else { return }
        storage.addAttribute(.foregroundColor, value: color, range: affectedRange)
    }

    static func apply(
        _ expression: NSRegularExpression,
        color: NSColor,
        source: NSString,
        storage: NSTextStorage,
        range: NSRange,
        excluding excludedRanges: [NSRange] = [],
        target: NSRange
    ) {
        guard range.length > 0 else { return }
        expression.enumerateMatches(in: source as String, range: range) { match, _, _ in
            guard let match,
                  !excludedRanges.contains(where: { NSIntersectionRange(match.range, $0).length > 0 }) else {
                return
            }
            addColor(color, to: storage, range: match.range, limitedTo: target)
        }
    }

    static func quotedStringRanges(
        in source: NSString,
        range: NSRange,
        escapeInSingleQuotes: Bool
    ) -> [NSRange] {
        var ranges: [NSRange] = []
        var cursor = range.location
        while cursor < NSMaxRange(range) {
            let quote = source.character(at: cursor)
            guard quote == 34 || quote == 39 else {
                cursor += 1
                continue
            }
            let start = cursor
            cursor += 1
            while cursor < NSMaxRange(range) {
                let character = source.character(at: cursor)
                if character == 92,
                   (escapeInSingleQuotes || quote == 34),
                   cursor + 1 < NSMaxRange(range) {
                    cursor += 2
                    continue
                }
                cursor += 1
                if character == quote { break }
            }
            ranges.append(NSRange(location: start, length: cursor - start))
        }
        return ranges
    }

    static func valueStart(in source: NSString, after separator: Int, limit: Int) -> Int {
        var cursor = separator
        if cursor < limit, source.character(at: cursor) == 61 || source.character(at: cursor) == 58 {
            cursor += 1
        }
        while cursor < limit, isWhitespace(source.character(at: cursor)) { cursor += 1 }
        if cursor < limit, source.character(at: cursor) == 61 || source.character(at: cursor) == 58 {
            cursor += 1
        }
        while cursor < limit, isWhitespace(source.character(at: cursor)) { cursor += 1 }
        return cursor
    }

    static func expression(
        _ pattern: String,
        options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }
}
