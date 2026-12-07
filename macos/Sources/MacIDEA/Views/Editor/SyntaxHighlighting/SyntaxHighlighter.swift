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
        let target = targetRange(for: range, in: storage.string as NSString, limit: fullRange)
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
        range target: NSRange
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
            .ligature: 0,
            .foregroundColor: palette.text
        ], range: target)

        if LanguageSyntaxProfileRegistry.shared.isFileDisabled(fileName: fileName, fileExtension: fileExtension)
            || (format.map { LanguageSyntaxProfileRegistry.shared.isLanguageDisabled($0.id) } ?? false) {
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

    /// Re-color the edited lines plus a small pad so a token that crosses the
    /// caret, or a nearby block comment, is not left half-styled.
    static func targetRange(for range: NSRange?, in source: NSString, limit: NSRange) -> NSRange {
        guard let range else { return limit }
        let safe = NSIntersectionRange(range, limit)
        guard source.length > 0 else { return safe }
        let startLine = source.lineRange(for: NSRange(location: safe.location, length: 0))
        let endIndex = max(safe.location, NSMaxRange(safe) > 0 ? NSMaxRange(safe) - 1 : 0)
        let endLine = source.lineRange(for: NSRange(location: min(endIndex, source.length - 1), length: 0))
        var combined = NSUnionRange(startLine, endLine)
        if combined.location > 0 {
            combined = NSUnionRange(
                source.lineRange(for: NSRange(location: combined.location - 1, length: 0)),
                combined
            )
        }
        if NSMaxRange(combined) < source.length {
            combined = NSUnionRange(
                combined,
                source.lineRange(for: NSRange(location: NSMaxRange(combined), length: 0))
            )
        }
        return NSIntersectionRange(combined, limit)
    }
}
