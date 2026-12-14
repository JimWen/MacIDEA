import AppKit
import Combine
import SwiftUI
import MacIDEAGitModule
import MacIDEADebugModule

struct CodeEditorPalette: Equatable {
    private static let propertyRGB: (red: CGFloat, green: CGFloat, blue: CGFloat) = (79, 148, 250)

    let isDark: Bool
    let theme: AppColorTheme
    let schemeID: String
    let resolvedScheme: EditorColorScheme

    init(
        isDark: Bool,
        theme: AppColorTheme,
        schemeID: String = EditorColorSchemeRegistry.followUIThemeID,
        importedSchemes: [EditorColorScheme] = AppThemeRuntime.shared.importedSchemes
    ) {
        self.isDark = isDark
        self.theme = theme
        self.schemeID = schemeID
        self.resolvedScheme = EditorColorSchemeRegistry.resolve(
            schemeID: schemeID,
            uiTheme: theme,
            isDark: isDark,
            imported: importedSchemes
        )
    }

    static let dark = CodeEditorPalette(isDark: true, theme: .macidea)

    /// True when the user explicitly decoupled the Editor Color Scheme from the UI Theme.
    var usesDecoupledCanvas: Bool {
        schemeID != EditorColorSchemeRegistry.followUIThemeID
    }

    /// True when syntax colors should be sourced from `resolvedScheme` instead of `macidea` defaults.
    var usesCustomSchemeSyntax: Bool {
        schemeID != EditorColorSchemeRegistry.followUIThemeID || theme != .macidea
    }

    var effectiveIsDark: Bool {
        usesDecoupledCanvas ? resolvedScheme.isDark : isDark
    }

    var background: NSColor {
        if usesDecoupledCanvas, let c = NSColor.fromHex(resolvedScheme.chrome.background) { return c }
        return themeColor(.editor)
    }
    var gutterBackground: NSColor {
        if usesDecoupledCanvas, let c = NSColor.fromHex(resolvedScheme.chrome.gutterBackground) { return c }
        if theme != .macidea, let c = NSColor.fromHex(resolvedScheme.chrome.gutterBackground) { return c }
        return themeColor(.editor)
    }
    var gutterDivider: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.gutterDivider) { return c }
        return color(
            light: (0.78, 0.79, 0.81, 1),
            dark: (0.204, 0.212, 0.231, 1)
        )
    }
    var text: NSColor {
        if usesDecoupledCanvas, let c = NSColor.fromHex(resolvedScheme.chrome.text) { return c }
        if theme != .macidea {
            if theme == .codex || theme == .linear { return themeColor(.primaryText) }
            if let c = NSColor.fromHex(resolvedScheme.chrome.text) { return c }
            return themeColor(.primaryText)
        }
        if !isDark { return themeColor(.primaryText) }
        return color(
            light: (0.122, 0.137, 0.161, 1),
            dark: (0.737, 0.745, 0.769, 1)
        )
    }
    var caret: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.caret) { return c }
        return themeColor(.primaryText)
    }
    var selection: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.selection) { return c }
        return themeColor(.accent).withAlphaComponent(isDark ? 0.42 : 0.24)
    }
    var selectionText: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.selectionText) { return c }
        return themeColor(.primaryText)
    }
    var currentLine: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.currentLine) { return c }
        return color(light: (0, 0, 0, 0.035), dark: (1, 1, 1, 0.035))
    }
    var executionLine: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.executionLine) { return c }
        return color(
            light: (0.22, 0.52, 0.91, 0.24),
            dark: (0.18, 0.43, 0.78, 0.72)
        )
    }
    var bracket: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.bracket) { return c }
        return color(light: (0.18, 0.43, 0.79, 0.19), dark: (0.72, 0.72, 0.72, 0.22))
    }
    var symbol: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.symbol) { return c }
        return color(light: (0.18, 0.43, 0.79, 0.11), dark: (0.68, 0.68, 0.68, 0.14))
    }
    var guide: NSColor {
        if usesDecoupledCanvas, let c = NSColor.fromHex(resolvedScheme.chrome.guide) { return c }
        return themeColor(.guide)
    }
    var activeGuide: NSColor {
        if usesDecoupledCanvas, let c = NSColor.fromHex(resolvedScheme.chrome.activeGuide) { return c }
        return themeColor(.activeGuide)
    }
    var unusedCode: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.unusedCode) { return c }
        return color(light: (0.48, 0.49, 0.52, 1), dark: (0.48, 0.48, 0.48, 1))
    }
    var link: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.link) { return c }
        return themeColor(.accent)
    }
    var lineNumber: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.lineNumber) { return c }
        return color(light: (0.43, 0.45, 0.49, 1), dark: (0.34, 0.34, 0.34, 1))
    }
    var foldHover: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.foldHover) { return c }
        return color(light: (0, 0, 0, 0.07), dark: (1, 1, 1, 0.07))
    }
    var foldIndicator: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.foldIndicator) { return c }
        return color(light: (0.28, 0.30, 0.34, 0.58), dark: (0.62, 0.62, 0.62, 0.46))
    }
    var foldIndicatorHover: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.foldIndicatorHover) { return c }
        return color(light: (0.12, 0.14, 0.17, 0.90), dark: (0.86, 0.86, 0.86, 0.96))
    }
    var blameText: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.blameText) { return c }
        return color(light: (0.42, 0.44, 0.48, 1), dark: (0.46, 0.46, 0.46, 1))
    }
    var gitAdded: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.gitAdded) { return c }
        return color(light: (0.15, 0.62, 0.31, 1), dark: (0.31, 0.78, 0.45, 1))
    }
    var gitModified: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.gitModified) { return c }
        return color(light: (0.16, 0.48, 0.86, 1), dark: (0.31, 0.64, 0.96, 1))
    }
    var gitDeleted: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.chrome.gitDeleted) { return c }
        return color(light: (0.82, 0.22, 0.25, 1), dark: (0.94, 0.34, 0.37, 1))
    }
    var diagnosticError: NSColor {
        NSColor.fromHex(resolvedScheme.chrome.diagnosticError) ?? themeColor(.error)
    }
    var diagnosticWarning: NSColor {
        NSColor.fromHex(resolvedScheme.chrome.diagnosticWarning) ?? themeColor(.warning)
    }
    var diagnosticInfo: NSColor {
        NSColor.fromHex(resolvedScheme.chrome.diagnosticInfo) ?? themeColor(.accent)
    }
    var diagnosticHint: NSColor {
        NSColor.fromHex(resolvedScheme.chrome.diagnosticHint) ?? unusedCode
    }

    var keyword: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.syntax.keyword.foreground) { return c }
        return themeColor(.skill)
    }
    var annotation: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.syntax.annotation.foreground) { return c }
        return themeColor(.warning)
    }
    var type: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.syntax.type.foreground) { return c }
        return themeColor(.accent)
    }
    var property: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.syntax.property.foreground) { return c }
        return color(Self.propertyRGB)
    }
    var number: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.syntax.number.foreground) { return c }
        return themeColor(.warning)
    }
    var string: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.syntax.string.foreground) { return c }
        return themeColor(.success)
    }
    var comment: NSColor {
        if usesCustomSchemeSyntax, let c = NSColor.fromHex(resolvedScheme.syntax.comment.foreground) { return c }
        return themeColor(.secondaryText)
    }

    private func themeColor(_ token: MacIDEATheme.ResolvedColorToken) -> NSColor {
        MacIDEATheme.nsColor(token, theme: theme, isDark: isDark)
    }

    private func color(_ rgb: (red: CGFloat, green: CGFloat, blue: CGFloat)) -> NSColor {
        NSColor(
            srgbRed: rgb.red / 255,
            green: rgb.green / 255,
            blue: rgb.blue / 255,
            alpha: 1
        )
    }

    private func color(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> NSColor {
        let components = isDark ? dark : light
        return NSColor(
            srgbRed: components.0,
            green: components.1,
            blue: components.2,
            alpha: components.3
        )
    }
}

enum EditorLayoutMetrics {
    static let standardGutterWidth = EditorGutterLayout.standardWidth
    static let blameMetadataWidth: CGFloat = 140
    static let blameGutterWidth = blameMetadataWidth + standardGutterWidth
    static let leadingInset: CGFloat = 4
    static let lineFragmentPadding: CGFloat = 4
    static let caretWidth: CGFloat = 2
    static let currentLineHorizontalInset: CGFloat = 1

    static func showsBlameMetadata(
        line: Int,
        firstVisibleLine: Int,
        commitHash: String,
        previousCommitHash: String?
    ) -> Bool {
        line == firstVisibleLine || previousCommitHash != commitHash
    }
}

/// Container-local insertion geometry for caret decorations and scrolling.
/// Matches NSTextView's end-of-line and end-of-document placement, including
/// the extra line fragment after a trailing newline. AppKit owns caret drawing.
enum EditorCaretGeometry {
    static func rect(
        at location: Int,
        sourceLength: Int,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        caretWidth: CGFloat = EditorLayoutMetrics.caretWidth,
        fallbackLineHeight: CGFloat
    ) -> NSRect {
        let safeLocation = min(max(0, location), max(0, sourceLength))

        if layoutManager.numberOfGlyphs == 0 {
            return emptyDocumentRect(
                layoutManager: layoutManager,
                textContainer: textContainer,
                caretWidth: caretWidth,
                fallbackLineHeight: fallbackLineHeight
            )
        }

        if safeLocation >= sourceLength {
            let tailStart = max(0, sourceLength - 1)
            layoutManager.ensureLayout(
                forCharacterRange: NSRange(location: tailStart, length: sourceLength - tailStart)
            )
            return documentEndRect(
                sourceLength: sourceLength,
                layoutManager: layoutManager,
                textContainer: textContainer,
                caretWidth: caretWidth,
                fallbackLineHeight: fallbackLineHeight
            )
        }

        let probeLocation = min(safeLocation, max(0, sourceLength - 1))
        layoutManager.ensureLayout(
            forCharacterRange: NSRange(location: probeLocation, length: sourceLength > 0 ? 1 : 0)
        )

        let source = (layoutManager.textStorage?.string as NSString?) ?? ("" as NSString)
        if source.length > safeLocation {
            let character = source.character(at: safeLocation)
            if character == 10 || character == 13 {
                return lineEndingRect(
                    at: safeLocation,
                    source: source,
                    layoutManager: layoutManager,
                    textContainer: textContainer,
                    caretWidth: caretWidth,
                    fallbackLineHeight: fallbackLineHeight
                )
            }
        }

        return leadingEdgeRect(
            at: safeLocation,
            layoutManager: layoutManager,
            textContainer: textContainer,
            caretWidth: caretWidth,
            fallbackLineHeight: fallbackLineHeight
        )
    }

    private static func emptyDocumentRect(
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        caretWidth: CGFloat,
        fallbackLineHeight: CGFloat
    ) -> NSRect {
        if layoutManager.extraLineFragmentTextContainer === textContainer {
            let extra = layoutManager.extraLineFragmentUsedRect
            if extra.height > 0 {
                return NSRect(
                    x: extra.minX,
                    y: extra.minY,
                    width: caretWidth,
                    height: max(extra.height, fallbackLineHeight)
                )
            }
        }
        return NSRect(x: 0, y: 0, width: caretWidth, height: fallbackLineHeight)
    }

    private static func documentEndRect(
        sourceLength: Int,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        caretWidth: CGFloat,
        fallbackLineHeight: CGFloat
    ) -> NSRect {
        if layoutManager.extraLineFragmentTextContainer === textContainer {
            let extra = layoutManager.extraLineFragmentUsedRect
            if extra.height > 0 {
                return NSRect(
                    x: extra.minX,
                    y: extra.minY,
                    width: caretWidth,
                    height: max(extra.height, fallbackLineHeight)
                )
            }
        }

        guard sourceLength > 0, layoutManager.numberOfGlyphs > 0 else {
            return emptyDocumentRect(
                layoutManager: layoutManager,
                textContainer: textContainer,
                caretWidth: caretWidth,
                fallbackLineHeight: fallbackLineHeight
            )
        }

        let lastCharacter = sourceLength - 1
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: lastCharacter)
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        return NSRect(
            x: glyphRect.maxX,
            y: lineRect.minY,
            width: caretWidth,
            height: max(lineRect.height, fallbackLineHeight)
        )
    }

    private static func lineEndingRect(
        at location: Int,
        source: NSString,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        caretWidth: CGFloat,
        fallbackLineHeight: CGFloat
    ) -> NSRect {
        // Prefer the trailing edge of the last visible character on this line so
        // the caret sits after the content rather than on the newline glyph.
        if let contentIndex = lastVisibleCharacterIndexBeforeLineEnding(
            at: location,
            in: source
        ) {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: contentIndex)
            let glyphRect = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyphIndex, length: 1),
                in: textContainer
            )
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            return NSRect(
                x: glyphRect.maxX,
                y: lineRect.minY,
                width: caretWidth,
                height: max(lineRect.height, fallbackLineHeight)
            )
        }

        let glyphIndex = layoutManager.glyphIndexForCharacter(at: location)
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let usedRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let x = usedRect.height > 0 ? usedRect.minX : lineRect.minX
        return NSRect(
            x: x,
            y: lineRect.minY,
            width: caretWidth,
            height: max(lineRect.height, fallbackLineHeight)
        )
    }

    /// Keeps the anchor on this logical line, treating CRLF as one separator.
    private static func lastVisibleCharacterIndexBeforeLineEnding(
        at location: Int,
        in source: NSString
    ) -> Int? {
        var index = location - 1
        while index >= 0 {
            let character = source.character(at: index)
            if character == 10 || character == 13 {
                // CRLF is one logical line ending. When the caret location is
                // the LF code unit, skip its paired CR and keep the visible
                // content anchor; a preceding standalone line ending marks an
                // empty line and must stop the scan.
                if character == 13, index + 1 == location,
                   index + 1 < source.length, source.character(at: index + 1) == 10 {
                    index -= 1
                    continue
                }
                // Stop at the previous line ending. For an empty line, using
                // content from the preceding line places the caret one line
                // too high when clicking that line.
                return nil
            }
            return index
        }
        return nil
    }

    private static func leadingEdgeRect(
        at location: Int,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        caretWidth: CGFloat,
        fallbackLineHeight: CGFloat
    ) -> NSRect {
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: location)
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        return NSRect(
            x: glyphRect.minX,
            y: lineRect.minY,
            width: caretWidth,
            height: max(lineRect.height, fallbackLineHeight)
        )
    }
}

enum EditorGutterHitTarget: Equatable {
    case breakpoint
    case implementation
    case lineNumber
    case fold
    case gitChange
}

struct EditorDebugBreakpointState: Equatable {
    let enabled: Bool
    let verified: Bool
}

enum EditorDebugBreakpointAppearance {
    static let markerSize: CGFloat = 14
    static let enabledColor = NSColor(
        srgbRed: 229.0 / 255.0,
        green: 87.0 / 255.0,
        blue: 101.0 / 255.0,
        alpha: 1
    )
    static let verifiedCheckColor = NSColor(
        srgbRed: 108.0 / 255.0,
        green: 112.0 / 255.0,
        blue: 126.0 / 255.0,
        alpha: 1
    )
}

struct EditorInlineDebugValue: Equatable {
    let name: String
    let value: String
}

enum EditorInlineDebugValueProjection {
    static let maximumVisibleValues = 4
    static let maximumValueCharacters = 80

    static func values(
        forLine line: Int,
        in source: NSString,
        variables: [EditorInlineDebugValue]
    ) -> [EditorInlineDebugValue] {
        guard let lineRange = lineRange(for: line, in: source) else { return [] }
        let lineSource = source.substring(with: lineRange) as NSString
        let candidates = Dictionary(
            variables.map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var matched: [(location: Int, value: EditorInlineDebugValue)] = []
        for (name, variable) in candidates {
            guard isIdentifier(name) else { continue }
            var searchLocation = 0
            while searchLocation < lineSource.length {
                let range = lineSource.range(
                    of: name,
                    options: [],
                    range: NSRange(
                        location: searchLocation,
                        length: lineSource.length - searchLocation
                    )
                )
                guard range.location != NSNotFound else { break }
                if hasIdentifierBoundaries(range: range, in: lineSource) {
                    matched.append((range.location, normalized(variable)))
                    break
                }
                searchLocation = NSMaxRange(range)
            }
        }
        return matched
            .sorted { ($0.location, $0.value.name) < ($1.location, $1.value.name) }
            .prefix(maximumVisibleValues)
            .map(\.value)
    }

    private static func normalized(_ value: EditorInlineDebugValue) -> EditorInlineDebugValue {
        let singleLine = value.value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        guard singleLine.count > maximumValueCharacters else {
            return EditorInlineDebugValue(name: value.name, value: singleLine)
        }
        return EditorInlineDebugValue(
            name: value.name,
            value: String(singleLine.prefix(maximumValueCharacters - 1)) + "…"
        )
    }

    private static func isIdentifier(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first,
              CharacterSet.letters.union(CharacterSet(charactersIn: "_$")).contains(first)
        else { return false }
        let characters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_$"))
        return value.unicodeScalars.dropFirst().allSatisfy(characters.contains)
    }

    private static func hasIdentifierBoundaries(range: NSRange, in source: NSString) -> Bool {
        let characters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_$"))
        func isIdentifierCharacter(at location: Int) -> Bool {
            guard location >= 0,
                  location < source.length,
                  let scalar = UnicodeScalar(source.character(at: location)) else { return false }
            return characters.contains(scalar)
        }
        return !isIdentifierCharacter(at: range.location - 1)
            && !isIdentifierCharacter(at: NSMaxRange(range))
    }

    private static func lineRange(for line: Int, in source: NSString) -> NSRange? {
        guard line >= 0, source.length > 0 else { return nil }
        var location = 0
        var currentLine = 0
        while currentLine < line, location < source.length {
            let range = source.lineRange(for: NSRange(location: location, length: 0))
            let next = NSMaxRange(range)
            guard next > location else { return nil }
            location = next
            currentLine += 1
        }
        guard currentLine == line, location < source.length else { return nil }
        return source.lineRange(for: NSRange(location: location, length: 0))
    }
}

enum EditorDebugBreakpointLocation {
    static func productLine(forEditorLine line: Int) -> Int { line + 1 }
}

enum DebugHoverExpressionResolver {
    static func expression(at location: Int, in source: NSString) -> (String, NSRange)? {
        guard source.length > 0 else { return nil }
        let characters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_$"))
        let position = min(max(0, location), source.length - 1)
        guard let scalar = UnicodeScalar(source.character(at: position)),
              characters.contains(scalar) else { return nil }
        var start = position
        var end = position + 1
        while start > 0,
              let scalar = UnicodeScalar(source.character(at: start - 1)),
              characters.contains(scalar) { start -= 1 }
        while end < source.length,
              let scalar = UnicodeScalar(source.character(at: end)),
              characters.contains(scalar) { end += 1 }
        let range = NSRange(location: start, length: end - start)
        let value = source.substring(with: range)
        guard value.first?.isLetter == true || value.first == "_" || value.first == "$" else {
            return nil
        }
        return (value, range)
    }
}

struct EditorLanguageFeatureTransition: Equatable {
    let refreshImplementationMarkers: Bool
    let clearImplementationMarkers: Bool

    init(
        previous: LanguageServerFeatureSet?,
        current: LanguageServerFeatureSet
    ) {
        let previouslySupportedImplementation = previous?.contains(.implementation) == true
        let currentlySupportsImplementation = current.contains(.implementation)
        refreshImplementationMarkers = !previouslySupportedImplementation
            && currentlySupportsImplementation
        clearImplementationMarkers = previouslySupportedImplementation
            && !currentlySupportsImplementation
    }
}

struct EditorGutterLayout: Equatable {
    static let previewSpacing: CGFloat = 12
    static let lineNumberTrailingPadding: CGFloat = 3
    static let minimumLineNumberWidth: CGFloat = 28
    static let standardWidth = EditorGutterLayout(lineNumberTextWidth: 0).width

    let isSearchPreview: Bool
    var numberTrailingPadding: CGFloat { isSearchPreview ? Self.previewSpacing : Self.lineNumberTrailingPadding }
    let breakpointRange: Range<CGFloat>
    let implementationRange: Range<CGFloat>
    let lineNumberRange: Range<CGFloat>
    let foldRange: Range<CGFloat>
    let gitChangeRange: Range<CGFloat>
    let width: CGFloat

    /// IDEA treats the line-number column and the adjacent breakpoint marker
    /// column as one forgiving interaction target. The marker is still drawn
    /// in `breakpointRange`, but users do not need to hit that narrow strip.
    var breakpointInteractionRange: Range<CGFloat> {
        isSearchPreview ? 0..<0 : lineNumberRange.lowerBound..<breakpointRange.upperBound
    }

    init(lineNumberTextWidth: CGFloat, isSearchPreview: Bool = false) {
        self.isSearchPreview = isSearchPreview
        let padding = isSearchPreview ? Self.previewSpacing : Self.lineNumberTrailingPadding
        let leading = isSearchPreview ? Self.previewSpacing : 0
        let requiredLineNumberWidth = max(
            Self.minimumLineNumberWidth,
            ceil(lineNumberTextWidth) + padding
        )
        lineNumberRange = leading..<(leading + requiredLineNumberWidth)
        breakpointRange = lineNumberRange.upperBound..<(lineNumberRange.upperBound + (isSearchPreview ? 0 : 14))
        implementationRange = breakpointRange.upperBound..<(breakpointRange.upperBound + (isSearchPreview ? 0 : 20))
        foldRange = implementationRange.upperBound..<(implementationRange.upperBound + (isSearchPreview ? Self.previewSpacing : 15))
        gitChangeRange = foldRange.upperBound..<(foldRange.upperBound + (isSearchPreview ? 0 : 3))
        width = gitChangeRange.upperBound
    }

    static func width(of range: Range<CGFloat>) -> CGFloat {
        range.upperBound - range.lowerBound
    }

    static func lineNumberFont(for editorFont: NSFont) -> NSFont {
        MacIDEATheme.editorFont(
            size: max(8, editorFont.pointSize - 1),
            weight: .regular
        )
    }

    func hitTarget(at x: CGFloat, hasGitChange: Bool) -> EditorGutterHitTarget? {
        guard x >= 0, x < width else { return nil }
        if hasGitChange, gitChangeRange.contains(x) { return .gitChange }
        if foldRange.contains(x) { return .fold }
        if implementationRange.contains(x) { return .implementation }
        if breakpointRange.contains(x) { return .breakpoint }
        if lineNumberRange.contains(x) { return .lineNumber }
        return nil
    }
}

/// Precomputed fold-visibility snapshot built once per fold state transition in
/// O(R log R) time and shared by `CodeTextView`, `LineNumberGutterView`, and
/// editor overlays so draw/hover/scroll hot paths run in O(visible) or O(log C).
struct FoldVisibilitySnapshot: Equatable {
    static let empty = FoldVisibilitySnapshot(
        mergedCollapsedCharRanges: [],
        mergedHiddenLineRanges: [],
        visibleFoldRegions: [],
        visibleCollapsedRegions: [],
        visibleFoldByStartLine: [:],
        visibleCollapsedByStartLine: [:]
    )

    /// Merged disjoint UTF-16 character ranges hidden by collapsed folds, sorted ascending.
    let mergedCollapsedCharRanges: [NSRange]
    /// Merged disjoint 0-based line ranges hidden by collapsed folds, sorted ascending.
    let mergedHiddenLineRanges: [ClosedRange<Int>]
    /// Fold regions whose `startLine` is not hidden inside a collapsed outer fold, sorted by `startLine` ascending.
    let visibleFoldRegions: [JavaFoldRegion]
    /// Collapsed fold regions whose `startLine` is not hidden inside a collapsed outer fold, sorted by `startLine` ascending.
    let visibleCollapsedRegions: [JavaFoldRegion]
    /// O(1) lookup of the primary visible fold region starting on a 0-based line.
    let visibleFoldByStartLine: [Int: JavaFoldRegion]
    /// O(1) lookup of the primary visible collapsed fold region starting on a 0-based line.
    let visibleCollapsedByStartLine: [Int: JavaFoldRegion]

    static func build(
        regions: [JavaFoldRegion],
        collapsedIDs: Set<String>,
        lineIndex: TextLineIndex
    ) -> FoldVisibilitySnapshot {
        guard !regions.isEmpty else { return .empty }

        // Avoid copying and sorting when the provider already delivered regions
        // in canonical (startLine ASC, endLine DESC) order.
        var isAlreadySorted = true
        if regions.count > 1 {
            for index in 1..<regions.count {
                let prev = regions[index - 1]
                let curr = regions[index]
                if prev.startLine > curr.startLine
                    || (prev.startLine == curr.startLine && prev.endLine < curr.endLine) {
                    isAlreadySorted = false
                    break
                }
            }
        }
        let sorted = isAlreadySorted ? regions : regions.sorted { lhs, rhs in
            if lhs.startLine != rhs.startLine {
                return lhs.startLine < rhs.startLine
            }
            if lhs.endLine != rhs.endLine {
                return lhs.endLine > rhs.endLine
            }
            return lhs.id < rhs.id
        }

        let hasCollapsed = !collapsedIDs.isEmpty
        var visibleFolds: [JavaFoldRegion] = []
        visibleFolds.reserveCapacity(hasCollapsed ? min(sorted.count, 256) : sorted.count)
        var visibleCollapsed: [JavaFoldRegion] = []
        var visibleFoldByStartLine: [Int: JavaFoldRegion] = [:]
        visibleFoldByStartLine.reserveCapacity(hasCollapsed ? min(sorted.count, 256) : sorted.count)
        var visibleCollapsedByStartLine: [Int: JavaFoldRegion] = [:]

        var rawCollapsedCharRanges: [NSRange] = []
        var rawHiddenLineRanges: [ClosedRange<Int>] = []

        let textLength = lineIndex.textLength
        var previousStartLine = Int.min
        var maxCollapsedEndLineBeforeCurrentStart = Int.min
        var pendingMaxCollapsedEndLineAtCurrentStart = Int.min
        // Track the widest active enclosing collapsed span so nested collapsed regions
        // strictly contained inside it skip redundant binary searches and range merges.
        var coveringStartLine = Int.max
        var coveringEndLine = Int.min
        var coveringCharStart = Int.max
        var coveringCharEnd = Int.min

        for region in sorted {
            if region.startLine != previousStartLine {
                if pendingMaxCollapsedEndLineAtCurrentStart > maxCollapsedEndLineBeforeCurrentStart {
                    maxCollapsedEndLineBeforeCurrentStart = pendingMaxCollapsedEndLineAtCurrentStart
                }
                pendingMaxCollapsedEndLineAtCurrentStart = Int.min
                previousStartLine = region.startLine
            }

            let isCollapsed = hasCollapsed && collapsedIDs.contains(region.id)
            let isStartHidden = region.startLine <= maxCollapsedEndLineBeforeCurrentStart

            if !isStartHidden {
                visibleFolds.append(region)
                if visibleFoldByStartLine[region.startLine] == nil {
                    visibleFoldByStartLine[region.startLine] = region
                } else if isCollapsed,
                          let existing = visibleFoldByStartLine[region.startLine],
                          !collapsedIDs.contains(existing.id) {
                    // Prefer a collapsed region when multiple visible folds share a startLine
                    // so clicking the gutter chevron always expands the collapsed block.
                    visibleFoldByStartLine[region.startLine] = region
                }
                if isCollapsed {
                    visibleCollapsed.append(region)
                    if visibleCollapsedByStartLine[region.startLine] == nil {
                        visibleCollapsedByStartLine[region.startLine] = region
                    }
                }
            }

            if isCollapsed {
                let hiddenRange = region.hiddenRange
                let hiddenEnd = NSMaxRange(hiddenRange)
                var actualHiddenEndLine: Int?
                if hiddenRange.location >= 0,
                   hiddenRange.length > 0,
                   hiddenEnd <= textLength {
                    let isCoveredByOuter = region.startLine >= coveringStartLine
                        && region.endLine <= coveringEndLine
                        && hiddenRange.location >= coveringCharStart
                        && hiddenEnd <= coveringCharEnd
                    if !isCoveredByOuter {
                        rawCollapsedCharRanges.append(hiddenRange)
                        let rangeStartLine = lineIndex.lineNumber(at: hiddenRange.location)
                        let firstCandidateLine = lineIndex.characterOffset(forLine: rangeStartLine) < hiddenRange.location
                            ? rangeStartLine + 1
                            : rangeStartLine
                        let firstHiddenLine = max(region.startLine + 1, firstCandidateLine)
                        let lastCharLine = lineIndex.lineNumber(at: hiddenEnd - 1)
                        let lastHiddenLine = min(region.endLine, lastCharLine)
                        if firstHiddenLine <= lastHiddenLine {
                            rawHiddenLineRanges.append(firstHiddenLine...lastHiddenLine)
                            actualHiddenEndLine = lastHiddenLine
                        }
                        if hiddenEnd > coveringCharEnd {
                            coveringStartLine = region.startLine
                            coveringEndLine = lastHiddenLine
                            coveringCharStart = hiddenRange.location
                            coveringCharEnd = hiddenEnd
                        }
                    } else if coveringEndLine >= region.startLine + 1 {
                        actualHiddenEndLine = coveringEndLine
                    }
                }
                if let actualHiddenEndLine, actualHiddenEndLine > pendingMaxCollapsedEndLineAtCurrentStart {
                    pendingMaxCollapsedEndLineAtCurrentStart = actualHiddenEndLine
                }
            }
        }

        let mergedChars = hasCollapsed ? CodeTextView.mergeCollapsedRanges(rawCollapsedCharRanges) : []
        let mergedLines = hasCollapsed ? mergeLineRanges(rawHiddenLineRanges) : []

        return FoldVisibilitySnapshot(
            mergedCollapsedCharRanges: mergedChars,
            mergedHiddenLineRanges: mergedLines,
            visibleFoldRegions: visibleFolds,
            visibleCollapsedRegions: visibleCollapsed,
            visibleFoldByStartLine: visibleFoldByStartLine,
            visibleCollapsedByStartLine: visibleCollapsedByStartLine
        )
    }

    static func mergeLineRanges(_ ranges: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
        guard ranges.count > 1 else { return ranges }
        let sorted = ranges.sorted { lhs, rhs in
            lhs.lowerBound != rhs.lowerBound
                ? lhs.lowerBound < rhs.lowerBound
                : lhs.upperBound < rhs.upperBound
        }
        var merged: [ClosedRange<Int>] = [sorted[0]]
        merged.reserveCapacity(sorted.count)
        for next in sorted.dropFirst() {
            let last = merged[merged.count - 1]
            if next.lowerBound <= last.upperBound + 1 {
                if next.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound...next.upperBound
                }
            } else {
                merged.append(next)
            }
        }
        return merged
    }

    func isLineHidden(_ line: Int) -> Bool {
        var low = 0
        var high = mergedHiddenLineRanges.count
        while low < high {
            let mid = (low + high) / 2
            let range = mergedHiddenLineRanges[mid]
            if line < range.lowerBound {
                high = mid
            } else if line > range.upperBound {
                low = mid + 1
            } else {
                return true
            }
        }
        return false
    }

    /// Returns `line` when visible, or the first visible 0-based line strictly
    /// after the merged collapsed interval containing `line`.
    func nextVisibleLine(from line: Int) -> Int {
        var low = 0
        var high = mergedHiddenLineRanges.count
        while low < high {
            let mid = (low + high) / 2
            let range = mergedHiddenLineRanges[mid]
            if line < range.lowerBound {
                high = mid
            } else if line > range.upperBound {
                low = mid + 1
            } else {
                return range.upperBound + 1
            }
        }
        return line
    }

    /// Returns `line` when visible, or the first visible 0-based line strictly
    /// before the merged collapsed interval containing `line`.
    func previousVisibleLine(from line: Int) -> Int {
        var low = 0
        var high = mergedHiddenLineRanges.count
        while low < high {
            let mid = (low + high) / 2
            let range = mergedHiddenLineRanges[mid]
            if line < range.lowerBound {
                high = mid
            } else if line > range.upperBound {
                low = mid + 1
            } else {
                return range.lowerBound - 1
            }
        }
        return line
    }

    func visibleCollapsedRegions(in lineRange: ClosedRange<Int>) -> ArraySlice<JavaFoldRegion> {
        guard !visibleCollapsedRegions.isEmpty else { return [] }
        var low = 0
        var high = visibleCollapsedRegions.count
        while low < high {
            let mid = (low + high) / 2
            if visibleCollapsedRegions[mid].startLine < lineRange.lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let start = low
        low = start
        high = visibleCollapsedRegions.count
        while low < high {
            let mid = (low + high) / 2
            if visibleCollapsedRegions[mid].startLine <= lineRange.upperBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return visibleCollapsedRegions[start..<low]
    }

    /// Finds the outermost visible collapsed fold whose span strictly hides `line`.
    func enclosingVisibleCollapsedRegion(hidingLine line: Int) -> JavaFoldRegion? {
        guard !visibleCollapsedRegions.isEmpty else { return nil }
        // Binary search for the last visible collapsed region with startLine < line.
        var low = 0
        var high = visibleCollapsedRegions.count
        while low < high {
            let mid = (low + high) / 2
            if visibleCollapsedRegions[mid].startLine < line {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var index = low - 1
        while index >= 0 {
            let candidate = visibleCollapsedRegions[index]
            if candidate.startLine < line && line <= candidate.endLine {
                return candidate
            }
            if candidate.endLine < line {
                break
            }
            index -= 1
        }
        return nil
    }
}

enum EditorFoldVisibility {
    static func hiddenLines(
        in source: NSString,
        regions: [JavaFoldRegion],
        collapsedIDs: Set<String>
    ) -> Set<Int> {
        guard !collapsedIDs.isEmpty, !regions.isEmpty else { return [] }
        let snapshot = FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: collapsedIDs,
            lineIndex: TextLineIndex(source: source)
        )
        var hiddenLines: Set<Int> = []
        for range in snapshot.mergedHiddenLineRanges {
            for line in range {
                hiddenLines.insert(line)
            }
        }
        return hiddenLines
    }

    static func isLineHidden(
        _ line: Int,
        in source: NSString,
        regions: [JavaFoldRegion],
        collapsedIDs: Set<String>
    ) -> Bool {
        guard !collapsedIDs.isEmpty, !regions.isEmpty else { return false }
        let snapshot = FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: collapsedIDs,
            lineIndex: TextLineIndex(source: source)
        )
        return snapshot.isLineHidden(line)
    }

    static func visibleCodeVisionHints(
        _ hints: [JavaCodeVisionHint],
        in source: NSString,
        regions: [JavaFoldRegion],
        collapsedIDs: Set<String>
    ) -> [JavaCodeVisionHint] {
        guard !hints.isEmpty, !collapsedIDs.isEmpty, !regions.isEmpty else { return hints }
        let snapshot = FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: collapsedIDs,
            lineIndex: TextLineIndex(source: source)
        )
        return visibleCodeVisionHints(hints, snapshot: snapshot)
    }

    static func visibleCodeVisionHints(
        _ hints: [JavaCodeVisionHint],
        snapshot: FoldVisibilitySnapshot
    ) -> [JavaCodeVisionHint] {
        guard !hints.isEmpty, !snapshot.mergedHiddenLineRanges.isEmpty else { return hints }
        return hints.filter { hint in
            !snapshot.isLineHidden(hint.line)
        }
    }
}

enum EditorOverlayLayout {
    static func centeredFontOriginY(
        textContainerOriginY: CGFloat,
        lineOriginY: CGFloat,
        lineHeight: CGFloat,
        overlayBaselineOffset: CGFloat,
        overlayAscender: CGFloat,
        overlayDescender: CGFloat
    ) -> CGFloat {
        let overlayFontCenterFromTop = overlayBaselineOffset
            - (overlayAscender + overlayDescender) / 2
        return textContainerOriginY
            + lineOriginY
            + lineHeight / 2
            - overlayFontCenterFromTop
    }

    static func codeVisionAnchorCharacterOffset(
        lineStart: Int,
        contentEnd: Int,
        utf16Column: Int
    ) -> Int? {
        guard contentEnd > lineStart else { return nil }
        return min(max(lineStart + utf16Column, lineStart), contentEnd - 1)
    }

    static func requiresRelayout(previousWidth: CGFloat, newWidth: CGFloat) -> Bool {
        previousWidth != newWidth
    }
}

struct EditorViewportState: Equatable {
    var selectionLocation = 0
    var selectionLength = 0
    var selectionRestorationRevision: UInt64 = 0
    var verticalScrollOffset: CGFloat = 0
}

@MainActor
final class EditorViewportStore {
    private var states: [UUID: EditorViewportState] = [:]

    func state(for documentID: UUID) -> EditorViewportState {
        states[documentID] ?? EditorViewportState()
    }

    func updateSelection(_ selection: NSRange, for documentID: UUID) {
        guard selection.location != NSNotFound else { return }
        var state = state(for: documentID)
        state.selectionLocation = selection.location
        state.selectionLength = selection.length
        states[documentID] = state
    }

    func restoreSelection(_ selection: NSRange, for documentID: UUID) {
        guard selection.location != NSNotFound else { return }
        var state = state(for: documentID)
        state.selectionLocation = selection.location
        state.selectionLength = selection.length
        state.selectionRestorationRevision &+= 1
        states[documentID] = state
    }

    func updateScrollOffset(_ offset: CGFloat, for documentID: UUID) {
        var state = state(for: documentID)
        state.verticalScrollOffset = offset
        states[documentID] = state
    }

    func retain(documentIDs: Set<UUID>) {
        states = states.filter { documentIDs.contains($0.key) }
    }
}

struct CodeEditorView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var chrome: EditorChromeModel
    @EnvironmentObject private var diagnosticsStore: EditorDiagnosticsStore
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var document: EditorDocument
    var shouldFocus = true
    var isActiveInPane = true
    var previewLine: Int? = nil
    var markdownScrollPosition: MarkdownPreviewScrollChannel? = nil
    let viewportStore: EditorViewportStore
    var warmPool: WarmEditorTabs? = nil

    // Preview commands must not target the workbench's active document.
    private var languageFeatures: LanguageServerFeatureSet {
        previewLine == nil ? model.languageToolingSessionsIfActive?.features(for: document.url) ?? [] : []
    }

    private var hasActivePrecisionLanguageServer: Bool {
        guard previewLine == nil,
              let providerID = model.languageProviderCatalog.provider(for: document.url)?.id else {
            return false
        }
        return model.languageToolingSessionsIfActive?.activeLanguageServerIDs.contains(providerID) == true
    }

    func makeCoordinator() -> Coordinator {
        let isDark = colorScheme == .dark
        return Coordinator(
            document: document,
            model: model,
            chrome: chrome,
            isDarkAppearance: isDark,
            colorTheme: MacIDEATheme.resolvedUITheme(isDark: isDark),
            editorColorSchemeID: settings.editorColorSchemeID,
            themeRevision: settings.themeRevision,
            markdownScrollPosition: markdownScrollPosition,
            viewportStore: viewportStore
        )
    }

    static func dismantleNSView(_ nsView: EditorContainerView, coordinator: Coordinator) {
        coordinator.teardown(container: nsView)
        coordinator.warmDisposal?()
        coordinator.warmDisposal = nil
    }

    func makeNSView(context: Context) -> EditorContainerView {
        if let warmPool {
            let id = document.id
            warmPool.mountedEditor(id)
            context.coordinator.warmDisposal = { warmPool.dismantledEditor(id) }
        }
        let isDark = colorScheme == .dark
        let resolvedTheme = MacIDEATheme.resolvedUITheme(isDark: isDark)
        let palette = CodeEditorPalette(
            isDark: isDark,
            theme: resolvedTheme,
            schemeID: settings.editorColorSchemeID,
            importedSchemes: settings.importedEditorColorSchemes
        )
        let isTransparent = model.workbenchBackgroundFeature.hasImage || !palette.usesDecoupledCanvas
        let container = EditorContainerView()
        container.displaysTransparentBackground = isTransparent
        let scrollView = NSScrollView(frame: .zero)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = !isTransparent
        scrollView.backgroundColor = isTransparent ? .clear : palette.background
        scrollView.contentView.drawsBackground = !isTransparent
        scrollView.contentView.backgroundColor = isTransparent ? .clear : palette.background
        scrollView.wantsLayer = true
        scrollView.layer?.masksToBounds = true

        let gutter = LineNumberGutterView(frame: .zero)
        gutter.isSearchPreview = previewLine != nil
        gutter.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(gutter)
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            gutter.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            gutter.topAnchor.constraint(equalTo: container.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        let gutterWidthConstraint = gutter.widthAnchor.constraint(
            equalToConstant: EditorLayoutMetrics.standardGutterWidth
        )
        gutterWidthConstraint.isActive = true

        let textView = CodeTextView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        textView.externalUndoManager = model.services.workspaceTextEditUndoController.sharedUndoManager
        context.coordinator.attachStableNativeUndo(to: textView)
        textView.isExternalEditSuspended = { [weak model] in
            model?.services.workspaceTextEditUndoController.isApplying == true
                || model?.isSearchEverywhereVisible == true
        }
        if previewLine != nil {
            // The preview has its own query and must not consume another editor's broadcasts.
            for name in [Notification.Name.macideaFindQueryChanged, .macideaFindNavigate,
                         .macideaFindDismiss, .macideaFindReplaceNext, .macideaFindReplaceAll] {
                NotificationCenter.default.removeObserver(textView, name: name, object: nil)
            }
        }
        textView.delegate = context.coordinator
        textView.layoutManager?.delegate = textView
        textView.string = document.text
        textView.rebuildLineIndex()
        textView.isRichText = false
        textView.importsGraphics = false
        // 软换行按 AppSettings 全局开关应用；超大文件超出行数阈值时退回
        // 不换行几何，避免拖分栏时整文件 rewrap 卡顿。makeNSView 的缓冲
        // 区就是本次待显示内容，无需 incoming 修正。
        let initialMetrics = MacIDEATextViewportLayout.metrics(of: document.text)
        let softWrapResolution = MacIDEATextViewportLayout.resolveSoftWrap(
            enabled: settings.editorSoftWrapEnabled,
            bufferedLineCount: textView.lineCount(),
            incomingLineCount: initialMetrics.lineCount,
            utf8ByteCount: initialMetrics.utf8ByteCount,
            maxLineLength: initialMetrics.maxLineLength
        )
        let softWrapAvailable = softWrapResolution.isAvailable
        let softWrapEffective = softWrapResolution.isEffective
        MacIDEATextViewportLayout.apply(
            to: textView,
            in: scrollView,
            softWrap: softWrapEffective
        )
        context.coordinator.appliedViewportWidth = scrollView.contentSize.width
        context.coordinator.appliedSoftWrap = softWrapEffective
        textView.seedSoftWrapMetrics(initialMetrics)
        context.coordinator.seedAppliedDocumentBuffer(
            id: document.id,
            bufferRevision: document.bufferRevision
        )
        if previewLine == nil, model.activeDocumentID == document.id {
            model.editorChrome.updateSoftWrapAvailability(softWrapAvailable)
        }
        textView.textContainerInset = NSSize(width: EditorLayoutMetrics.leadingInset, height: 0)
        textView.textContainer?.lineFragmentPadding = EditorLayoutMetrics.lineFragmentPadding
        let editorFont = MacIDEATheme.editorFont(size: settings.editorFontSize)
        let editorParagraphStyle = MacIDEATheme.editorParagraphStyle
        let editorLigature = MacIDEATheme.editorLigatureAttribute
        textView.font = editorFont
        textView.defaultParagraphStyle = editorParagraphStyle
        textView.typingAttributes = [
            .font: editorFont,
            .paragraphStyle: editorParagraphStyle,
            .foregroundColor: palette.text,
            .ligature: editorLigature
        ]
        if let storage = textView.textStorage, storage.length > 0 {
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.addAttributes([
                .font: editorFont,
                .paragraphStyle: editorParagraphStyle,
                .foregroundColor: palette.text,
                .ligature: editorLigature
            ], range: fullRange)
            storage.endEditing()
        }
        textView.indentationWidth = settings.tabWidth
        textView.useTabCharacter = settings.editorUseTabCharacter
        textView.smartEnterEnabled = settings.editorSmartEnterIndent
        textView.showIndentGuides = settings.editorShowIndentGuides
        textView.highlightCurrentLine = settings.editorHighlightCurrentLine
        textView.showRightMargin = settings.editorShowRightMargin
        textView.rightMarginColumn = settings.editorRightMarginColumn
        textView.whitespaceVisibility = settings.editorWhitespaceVisibility
        textView.autoPopupCompletion = settings.editorAutoPopupCompletion
        textView.autoPopupCompletionDelayMs = settings.editorAutoPopupCompletionDelayMs
        textView.completionCaseSensitivity = settings.editorCompletionCaseSensitivity
        textView.autoShowParameterInfo = settings.editorAutoShowParameterInfo
        textView.showQuickDocOnHover = settings.editorShowQuickDocOnHover
        textView.quickDocHoverDelayMs = settings.editorQuickDocHoverDelayMs
        gutter.showLineNumbers = settings.editorShowLineNumbers
        gutter.showGutterIcons = settings.editorShowGutterIcons
        gutter.showFoldingOutline = settings.editorShowFoldingOutline
        gutter.highlightCurrentLine = settings.editorHighlightCurrentLine
        textView.applyAppearance(palette, isTransparent: isTransparent)
        let viewportState = viewportStore.state(for: document.id)
        let textLength = (textView.string as NSString).length
        let selectionLocation = min(viewportState.selectionLocation, textLength)
        let selectionLength = min(viewportState.selectionLength, textLength - selectionLocation)
        textView.setSelectedRange(
            NSRange(location: selectionLocation, length: selectionLength)
        )
        context.coordinator.appliedSelectionRestorationRevision = viewportState.selectionRestorationRevision
        textView.isEditable = !document.isReadOnly
        textView.isActiveInPane = isActiveInPane
        container.isHidden = !isActiveInPane
        context.coordinator.isActiveInPane = isActiveInPane
        context.coordinator.seedAppliedChrome(
            fontSize: settings.editorFontSize,
            fontFamily: settings.editorFontFamily,
            lineHeightMultiple: settings.editorLineHeightMultiple,
            fontLigatures: settings.editorFontLigatures,
            tabWidth: settings.tabWidth,
            showFoldingOutline: settings.editorShowFoldingOutline,
            languageProfileRevision: LanguageSyntaxProfileRegistry.shared.revision,
            languageFeatures: languageFeatures,
            isReadOnly: document.isReadOnly
        )
        // 注释符在动作触发时经 Rust Core 解析，文档改名后无需失效缓存
        textView.onLineEditingAction = { [weak coordinator = context.coordinator] action in
            coordinator?.performLineEditing(action)
        }
        textView.isSoftWrapAvailable = softWrapAvailable
        textView.isSoftWrapEnabled = softWrapEffective
        textView.onToggleSoftWrap = { [weak settings] in
            settings?.editorSoftWrapEnabled.toggle()
        }
        textView.isSelectable = true
        textView.onWindowAttached = { [weak coordinator = context.coordinator] in
            coordinator?.requestInitialFocusIfNeeded()
        }
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.languageServerFeatures = languageFeatures
        textView.hasActivePrecisionLanguageServer = hasActivePrecisionLanguageServer
        textView.documentFileURL = document.url
        textView.isLanguageNavigationEnabled = !textView.languageServerFeatures.intersection([
            .definition, .references, .implementation
        ]).isEmpty
        textView.isLanguageIntelligenceEnabled = !textView.languageServerFeatures.intersection([
            .hover, .completion, .rename, .formatting, .codeActions, .signatureHelp
        ]).isEmpty
        textView.onFindStateChange = { [weak coordinator = context.coordinator] index, count in
            coordinator?.scheduleFindStateUpdate(currentIndex: index, count: count)
        }
        if previewLine == nil {
            let capturedDocumentID = document.id
            textView.onNavigateToSymbol = { [weak model, weak document] line, utf16Column in
                guard let url = document?.url else { return }
                model?.navigateToSymbol(line: line, utf16Column: utf16Column, in: url)
            }
            textView.onGoToDefinition = { [weak model] in model?.goToDefinition() }
            textView.onGoToImplementation = { [weak model] in model?.goToImplementation() }
            textView.onFindUsages = { [weak model] in model?.findReferences() }
            textView.onFindRequested = { [weak model] in model?.showFindBar() }
            textView.onGoToLineRequested = { [weak model] in model?.showGoToLine() }
            textView.onFindNextRequested = { [weak model] in model?.navigateFind(offset: 1) }
            textView.onFindPreviousRequested = { [weak model] in model?.navigateFind(offset: -1) }
            textView.onRunToCursor = { [weak model, weak document] line, column in
                guard let url = document?.url else { return }
                model?.runToCursor(
                    fileURL: url,
                    line: line + 1,
                    column: column + 1
                )
            }
            textView.onDebugHover = { [weak model] expression, completion in
                model?.requestDebugHover(expression: expression, completion: completion)
            }
            textView.onQuickDocumentation = { [weak model, weak textView] line, column in
                model?.requestLanguageHover(line: line, utf16Column: column) { [weak textView] hover in
                    guard let textView else { return }
                    if let hover {
                        textView.presentLanguageHover(hover)
                    } else {
                        model?.showNotification("No documentation is available for this symbol")
                    }
                }
            }
            textView.onHoverDwell = { [weak model] line, column, completion in
                model?.requestLanguageHover(line: line, utf16Column: column, completion: completion)
            }
            textView.onCompletionRequested = { [weak model, weak textView] line, column in
                guard let textView, !textView.hasMarkedText() else { return }
                let selection = textView.selectedRange()
                model?.requestLanguageCompletions(line: line, utf16Column: column) { [weak textView] items in
                    guard let textView, !textView.hasMarkedText(), textView.selectedRange() == selection else { return }
                    textView.presentLanguageCompletions(items)
                }
            }
            textView.onCompletionSelected = { [weak model, weak textView, viewportStore] item, range in
                guard let textView, !textView.hasMarkedText() else { return }
                let selection = textView.selectedRange()
                model?.applyLanguageCompletion(item, fallbackRange: range, beforeSelection: selection,
                    canApply: { [weak textView, weak model] in
                        guard let textView else { return false }
                        return !textView.hasMarkedText() && textView.selectedRange() == selection && model?.activeDocument?.id == capturedDocumentID
                    }, restoreSelection: { [documentID = capturedDocumentID] selection in
                        viewportStore.restoreSelection(selection, for: documentID)
                    })
            }
            textView.onCompletionPreviewResolveRequested = { [weak model] item, completion in
                model?.resolveLanguageCompletionPreview(item, completion: completion)
            }
            textView.onPrepareRenameRequested = { [weak model] line, column, completion in
                model?.requestLanguagePrepareRename(line: line, utf16Column: column, completion: completion)
            }
            textView.onRenameRequested = { [weak model] line, column, newName in
                model?.requestLanguageRename(line: line, utf16Column: column, newName: newName)
            }
            textView.onLanguageActionMessage = { [weak model] message in
                model?.showNotification(message)
            }
            textView.onFormatRequested = { [weak model] in model?.requestLanguageFormatting() }
            textView.structuredDataFormatKind = model.structuredDataFormatKind(for: document.url)
            textView.autoClosePairsEnabled = settings.editorAutoClosePairs
            textView.autoRenameHTMLTagsEnabled = settings.editorAutoRenameHTMLTags
            textView.isWebEditingAssistanceEnabled = model.isWebEditingAssistanceEnabled
            textView.workspaceRootURL = model.workspaceURL
            textView.onOpenWebDocumentLink = { [weak model] target in
                guard let model else { return }
                switch target {
                case .localFile(let fileURL):
                    model.openFile(fileURL, allowExternal: true)
                case .externalURL(let externalURL):
                    model.platformUI.openInBrowser(externalURL)
                }
            }
            textView.onCopyStructuredPath = { [weak model] line, column in
                model?.copyStructuredPathAtCursor(line: line, utf16Column: column)
            }
            textView.onStructuredDataTransform = { [weak model] action in
                model?.applyStructuredDataTransform(action: action)
            }
            textView.onAskAIAgent = { [weak model] presetPrompt in
                model?.askAIAgentFromEditor(presetPrompt: presetPrompt)
            }
            textView.onCodeActionsRequested = { [weak model, weak textView] range in
                model?.requestLanguageCodeActions(range: range) { [weak textView, weak model] actions in
                    textView?.presentLanguageCodeActions(actions) { action in model?.applyLanguageCodeAction(action) }
                }
            }
            textView.onSignatureHelpRequested = { [weak model, weak document] line, column, completion in
                guard let model, let document else {
                    completion(nil)
                    return
                }
                model.requestLanguageSignatureHelp(
                    for: document,
                    line: line,
                    utf16Column: column,
                    completion: completion
                )
            }
            textView.onRefactorCodeActionsRequested = { [weak model] range, completion in
                guard let model else {
                    completion([])
                    return
                }
                model.requestLanguageCodeActions(range: range, completion: completion)
            }
            textView.onRefactorCodeActionSelected = { [weak model] action in
                model?.applyLanguageCodeAction(action)
            }
        }
        textView.onPasteImage = { [weak coordinator = context.coordinator] in
            coordinator?.pasteMarkdownImage() ?? false
        }
        textView.onLayoutGeometryChanged = { [weak coordinator = context.coordinator] in
            coordinator?.scheduleEditorOverlayRelayout()
        }

        scrollView.documentView = textView
        container.scrollView = scrollView
        container.gutter = gutter
        container.gutterWidthConstraint = gutterWidthConstraint
        context.coordinator.textView = textView
        context.coordinator.gutter = gutter
        context.coordinator.container = container
        gutter.onStandardWidthChange = { [weak coordinator = context.coordinator] width in
            coordinator?.updateStandardGutterWidth(width)
        }
        gutter.attach(textView: textView, scrollView: scrollView)
        gutter.applyAppearance(palette, isTransparent: isTransparent)
        context.coordinator.attachMarkdownScrollSync(to: scrollView)
        context.coordinator.attachViewportTracking(to: scrollView)
        if document.url.pathExtension.lowercased() == "java",
           let initialImportFold = JavaInitialImportFold.region(in: document.text as NSString) {
            context.coordinator.primeJavaImportFold(initialImportFold)
        }

        textView.onCaretPresentationChanged = { [weak gutter] in
            gutter?.needsDisplay = true
        }
        context.coordinator.attachMarkdownImagePasteMonitor(to: scrollView)
        context.coordinator.codeVisionOverlay = CodeVisionOverlayController(textView: textView)
        context.coordinator.debugInlineValueOverlay = DebugInlineValueOverlayController(
            textView: textView
        )
        context.coordinator.inlayHintOverlay = InlayHintOverlayController(textView: textView)
        context.coordinator.isDarkAppearance = palette.isDark
        context.coordinator.colorTheme = resolvedTheme
        context.coordinator.editorColorSchemeID = settings.editorColorSchemeID
        context.coordinator.themeRevision = settings.themeRevision
        context.coordinator.highlight()
        textView.updateCaretDecorations()
        context.coordinator.scheduleFoldRefresh(useDefaultImportFold: true)
        context.coordinator.scheduleCaretUpdate()
        context.coordinator.updateCodeVisionAndBlame()
        context.coordinator.updateGitLineChanges()
        context.coordinator.updateDiagnostics()
        model.refreshStructuredDiagnostics(for: document)
        context.coordinator.refreshRunnableMarkersIfNeeded()
        context.coordinator.refreshColorSwatchesIfNeeded()
        context.coordinator.scheduleDocumentSymbolRefresh()
        context.coordinator.scheduleSemanticTokensRefresh()
        context.coordinator.scheduleInlayHintRefresh()
        context.coordinator.shouldFocus = shouldFocus
        context.coordinator.requestInitialFocusIfNeeded()
        let debugFeature = model.genericDebugFeatureIfActive
        textView.isRunToCursorEnabled = debugFeature?.state == .paused
            && debugFeature?.capabilities.supportsGotoTargetsRequest == true
        textView.isDebugHoverEnabled = debugFeature?.state == .paused
        context.coordinator.bindFoldRequestsIfNeeded(model: model)
        context.coordinator.restoreViewportWhenReady()
        return container
    }

    func updateNSView(_ container: EditorContainerView, context: Context) {
        guard let textView = container.scrollView?.documentView as? NSTextView else { return }
        let wasActive = context.coordinator.isActiveInPane
        context.coordinator.markdownScrollPosition = markdownScrollPosition
        if wasActive && !isActiveInPane {
            context.coordinator.breakUndoCoalescingForDeactivation()
            context.coordinator.persistViewport()
            context.coordinator.resetFocusRequestForReactivation()
            context.coordinator.cancelBackgroundWorkForDeactivation()
            context.coordinator.isActiveInPane = false
            (textView as? CodeTextView)?.dismissFloatingPanels()
            (textView as? CodeTextView)?.isActiveInPane = false
            container.isHidden = true
            return
        }
        if !isActiveInPane {
            container.isHidden = true
            (textView as? CodeTextView)?.isActiveInPane = false
            return
        }
        let didReactivate = !wasActive && isActiveInPane
        if didReactivate {
            container.isHidden = false
            (textView as? CodeTextView)?.isActiveInPane = true
            context.coordinator.isActiveInPane = true

        }

        let isDark = colorScheme == .dark
        let resolvedTheme = MacIDEATheme.resolvedUITheme(isDark: isDark)
        let palette = CodeEditorPalette(
            isDark: isDark,
            theme: resolvedTheme,
            schemeID: settings.editorColorSchemeID,
            importedSchemes: settings.importedEditorColorSchemes
        )
        let isTransparent = model.workbenchBackgroundFeature.hasImage || !palette.usesDecoupledCanvas
        let appearanceChanged = context.coordinator.isDarkAppearance != palette.isDark
            || context.coordinator.colorTheme != resolvedTheme
            || context.coordinator.editorColorSchemeID != settings.editorColorSchemeID
            || context.coordinator.themeRevision != settings.themeRevision
        let fileIdentityChanged = context.coordinator.updateFileIdentityIfNeeded(for: document.url)
        let currentSyntaxRevision = LanguageSyntaxProfileRegistry.shared.revision
        let syntaxRegistryChanged = context.coordinator.appliedSyntaxRegistryRevision != currentSyntaxRevision
        if syntaxRegistryChanged {
            context.coordinator.appliedSyntaxRegistryRevision = currentSyntaxRevision
        }
        context.coordinator.document = document
        context.coordinator.model = model
        context.coordinator.chrome = chrome
        context.coordinator.shouldFocus = shouldFocus
        container.displaysTransparentBackground = isTransparent
        if let scrollView = container.scrollView {
            scrollView.drawsBackground = !isTransparent
            scrollView.backgroundColor = isTransparent ? .clear : palette.background
            scrollView.contentView.drawsBackground = !isTransparent
            scrollView.contentView.backgroundColor = isTransparent ? .clear : palette.background
            context.coordinator.attachMarkdownScrollSync(to: scrollView)
            context.coordinator.attachMarkdownImagePasteMonitor(to: scrollView)
            context.coordinator.attachViewportTracking(to: scrollView)
        }
        context.coordinator.isDarkAppearance = palette.isDark
        context.coordinator.colorTheme = resolvedTheme
        context.coordinator.editorColorSchemeID = settings.editorColorSchemeID
        context.coordinator.themeRevision = settings.themeRevision
        context.coordinator.requestInitialFocusIfNeeded()

        if let codeTextView = textView as? CodeTextView {
            codeTextView.refreshLanguageHoverAppearance()
            let debugFeature = model.genericDebugFeatureIfActive
            codeTextView.isRunToCursorEnabled = debugFeature?.state == .paused
                && debugFeature?.capabilities.supportsGotoTargetsRequest == true
            codeTextView.isDebugHoverEnabled = debugFeature?.state == .paused
        }

        let fontSize = settings.editorFontSize
        let tabWidth = settings.tabWidth
        // Keep IME marked text (for example, an active Chinese pinyin
        // composition) in the NSTextView until the input method commits it.
        // 待替换判定必须先于 chrome 应用：软换行可用性要按本次即将显示
        // 的内容判定——外部重载在 chrome 之后才替换缓冲区，若仍按旧缓冲
        // 区行数判定，大文件会先进入折行布局、绕过重排保护；反向缩回
        // 阈值内也会滞留旧的禁用状态。
        let bufferChanged = context.coordinator.appliedDocumentID != document.id
            || context.coordinator.appliedDocumentBufferRevision != document.bufferRevision
        let textChanged = bufferChanged
            && !textView.hasMarkedText()
            && !context.coordinator.isApplyingEditorChange
            && !textView.string.utf8.elementsEqual(document.text.utf8)
        if bufferChanged, !textChanged, !textView.hasMarkedText(), !context.coordinator.isApplyingEditorChange {
            context.coordinator.seedAppliedDocumentBuffer(
                id: document.id,
                bufferRevision: document.bufferRevision
            )
        }
        let incomingSoftWrapMetrics = textChanged
            ? MacIDEATextViewportLayout.metrics(of: document.text)
            : nil
        if let codeTextView = textView as? CodeTextView {
            codeTextView.hasActivePrecisionLanguageServer = hasActivePrecisionLanguageServer
            codeTextView.documentFileURL = document.url
            codeTextView.structuredDataFormatKind = model.structuredDataFormatKind(for: document.url)
            codeTextView.autoClosePairsEnabled = settings.editorAutoClosePairs
            codeTextView.autoRenameHTMLTagsEnabled = settings.editorAutoRenameHTMLTags
            codeTextView.useTabCharacter = settings.editorUseTabCharacter
            codeTextView.smartEnterEnabled = settings.editorSmartEnterIndent
            codeTextView.autoPopupCompletion = settings.editorAutoPopupCompletion
            codeTextView.autoPopupCompletionDelayMs = settings.editorAutoPopupCompletionDelayMs
            codeTextView.completionCaseSensitivity = settings.editorCompletionCaseSensitivity
            codeTextView.autoShowParameterInfo = settings.editorAutoShowParameterInfo
            codeTextView.showQuickDocOnHover = settings.editorShowQuickDocOnHover
            codeTextView.quickDocHoverDelayMs = settings.editorQuickDocHoverDelayMs
            codeTextView.applyVisualDisplayOptions(
                showIndentGuides: settings.editorShowIndentGuides,
                highlightCurrentLine: settings.editorHighlightCurrentLine,
                showRightMargin: settings.editorShowRightMargin,
                rightMarginColumn: settings.editorRightMarginColumn,
                whitespaceVisibility: settings.editorWhitespaceVisibility
            )
            codeTextView.isWebEditingAssistanceEnabled = model.isWebEditingAssistanceEnabled
            codeTextView.workspaceRootURL = model.workspaceURL
        }
        container.gutter?.applyDisplayOptions(
            showLineNumbers: settings.editorShowLineNumbers,
            showGutterIcons: settings.editorShowGutterIcons,
            showFoldingOutline: settings.editorShowFoldingOutline,
            highlightCurrentLine: settings.editorHighlightCurrentLine
        )
        let chromeChanged = context.coordinator.applyEditorChromeIfNeeded(
            fontSize: fontSize,
            fontFamily: settings.editorFontFamily,
            lineHeightMultiple: settings.editorLineHeightMultiple,
            fontLigatures: settings.editorFontLigatures,
            tabWidth: tabWidth,
            softWrapEnabled: settings.editorSoftWrapEnabled,
            showFoldingOutline: settings.editorShowFoldingOutline,
            languageProfileRevision: LanguageSyntaxProfileRegistry.shared.revision,
            incomingSoftWrapMetrics: incomingSoftWrapMetrics,
            languageFeatures: languageFeatures,
            isReadOnly: document.isReadOnly,
            isTransparent: isTransparent,
            palette: palette,
            textView: textView,
            gutter: container.gutter
        )

        let viewportState = viewportStore.state(for: document.id)
        let needsSelectionRestoration = context.coordinator.appliedSelectionRestorationRevision
            != viewportState.selectionRestorationRevision
        if textChanged || needsSelectionRestoration {
            let selection = textView.selectedRange()
            context.coordinator.isApplyingEditorChange = true
            if textChanged {
                textView.string = document.text
                context.coordinator.seedAppliedDocumentBuffer(
                    id: document.id,
                    bufferRevision: document.bufferRevision
                )
                context.coordinator.bumpTextRevision()
                (textView as? CodeTextView)?.markFoldAttributesDirtyAfterTextReplacement()
                (textView as? CodeTextView)?.rebuildLineIndex()
                container.gutter?.refreshLineNumberLayout()
                context.coordinator.resetHighlightCache()
                context.coordinator.invalidateSemanticIntelligence()
                context.coordinator.highlight()
                (textView as? CodeTextView)?.updateEditorDecorations()
                context.coordinator.scheduleFoldRefresh()
                context.coordinator.scheduleDocumentSymbolRefresh()
                context.coordinator.scheduleSemanticTokensRefresh()
                context.coordinator.scheduleInlayHintRefresh()
                container.gutter?.needsDisplay = true
            }
            let textLength = (textView.string as NSString).length
            let location = needsSelectionRestoration
                ? min(viewportState.selectionLocation, textLength)
                : min(selection.location, textLength)
            let length = needsSelectionRestoration
                ? min(viewportState.selectionLength, textLength - location)
                : 0
            textView.setSelectedRange(NSRange(location: location, length: length))
            if needsSelectionRestoration {
                context.coordinator.appliedSelectionRestorationRevision = viewportState.selectionRestorationRevision
            }
            context.coordinator.isApplyingEditorChange = false
        }
        if (appearanceChanged || fileIdentityChanged || syntaxRegistryChanged), !textChanged {
            context.coordinator.resetHighlightCache()
            context.coordinator.highlight()
            context.coordinator.reapplyCachedSemanticTokens()
            (textView as? CodeTextView)?.updateEditorDecorations()
        } else if chromeChanged, !textChanged {
            (textView as? CodeTextView)?.updateEditorDecorations()
        }
        if didReactivate && !textChanged {
            context.coordinator.highlight()
            context.coordinator.scheduleCaretUpdate()
            context.coordinator.scheduleDocumentSymbolRefresh()
        }
        context.coordinator.updateCodeVisionAndBlame()
        context.coordinator.updateGitLineChanges()
        context.coordinator.updateDiagnostics()
        if let previewLine {
            context.coordinator.applyPreviewLine(previewLine)
        } else {
            context.coordinator.applyNavigationTargetIfNeeded()
        }
        if let codeTextView = textView as? CodeTextView {
            codeTextView.documentID = document.id
            if textChanged || fileIdentityChanged || didReactivate {
                codeTextView.clearGhostSuggestion(notifyHost: false)
            }
            context.coordinator.bindGhostTextIfNeeded(codeTextView: codeTextView, model: model)
            context.coordinator.bindFoldRequestsIfNeeded(model: model)
            let findVisible = chrome.isFindBarVisible
            let findQuery = chrome.findBarQuery
            let findOptions = chrome.findOptions
            if textChanged || didReactivate || context.coordinator.lastFindVisible != findVisible
                || context.coordinator.lastFindQuery != findQuery
                || context.coordinator.lastFindOptions != findOptions {
                context.coordinator.lastFindVisible = findVisible
                context.coordinator.lastFindQuery = findQuery
                context.coordinator.lastFindOptions = findOptions
                codeTextView.syncFindState(isVisible: findVisible, query: findQuery, options: findOptions)
            }
            if let actionRequest = chrome.languageActionRequest,
               actionRequest.documentID == document.id,
               context.coordinator.handledLanguageActionRequestID != actionRequest.id {
                context.coordinator.handledLanguageActionRequestID = actionRequest.id
                Task { @MainActor [weak chrome, weak codeTextView] in
                    chrome?.consumeLanguageActionRequest(id: actionRequest.id)
                    codeTextView?.triggerLanguageAction(actionRequest.kind)
                }
            }
            if let lineEditRequest = model.editorLineEditRequest,
               lineEditRequest.documentID == document.id,
               context.coordinator.handledLineEditRequestID != lineEditRequest.id {
                let isFocusedEditor = codeTextView.window?.firstResponder === codeTextView
                let anotherEditorHasFocus = (codeTextView.window?.firstResponder as? CodeTextView) != nil && !isFocusedEditor
                if isFocusedEditor || !anotherEditorHasFocus {
                    context.coordinator.handledLineEditRequestID = lineEditRequest.id
                    Task { @MainActor [weak model, weak codeTextView] in
                        guard model?.consumeEditorLineEditRequest(id: lineEditRequest.id) == true else { return }
                        let action: CodeTextView.LineEditingAction = switch lineEditRequest.kind {
                        case .toggleLineComment: .toggleLineComment
                        case .duplicateLine: .duplicate
                        case .deleteLine: .deleteLine
                        case .moveLineUp: .moveUp
                        case .moveLineDown: .moveDown
                        }
                        _ = codeTextView?.triggerLineEditingAction(action)
                    }
                }
            }
        }
        context.coordinator.refreshRunnableMarkersIfNeeded()
        context.coordinator.refreshColorSwatchesIfNeeded()
        context.coordinator.applySynchronizedMarkdownScrollIfNeeded(to: container.scrollView)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var warmDisposal: (@MainActor () -> Void)?
        weak var document: EditorDocument?
        weak var model: AppModel?
        weak var chrome: EditorChromeModel?
        var fileName: String
        var fileExtension: String
        var isActiveInPane = true
        private var textRevision: UInt64 = 0
        var appliedSyntaxRegistryRevision: UInt64 = LanguageSyntaxProfileRegistry.shared.revision
        private var lastRunnableRevision: UInt64?
        private var lastRunnableURL: URL?
        private var lastRunnableLanguageEnabled: Bool?
        private var runnableRefreshTask: Task<Void, Never>?
        private var lastColorSwatchRevision: UInt64?
        private var lastColorSwatchURL: URL?
        private var lastColorSwatchEnabled: Bool?
        private var colorSwatchRefreshTask: Task<Void, Never>?
        private var webPreviewReloadTask: Task<Void, Never>?
        private let colorSwatchPicker = EditorColorSwatchPickerController()
        weak var textView: NSTextView?
        weak var gutter: LineNumberGutterView?
        weak var container: EditorContainerView?
        var codeVisionOverlay: CodeVisionOverlayController?
        var debugInlineValueOverlay: DebugInlineValueOverlayController?
        var inlayHintOverlay: InlayHintOverlayController?
        var isApplyingEditorChange = false
        var isDarkAppearance = true
        var colorTheme: AppColorTheme = .macidea
        var editorColorSchemeID: String = EditorColorSchemeRegistry.followUIThemeID
        var themeRevision: UInt64 = 0
        var shouldFocus = true
        var markdownScrollPosition: MarkdownPreviewScrollChannel? {
            didSet {
                guard oldValue !== markdownScrollPosition else { return }
                markdownScrollSubscription?.cancel()
                markdownScrollSubscription = nil
                lastObservedMarkdownScrollRevision = nil
                if markdownScrollPosition == nil, let observer = markdownScrollObserver {
                    NotificationCenter.default.removeObserver(observer)
                    markdownScrollObserver = nil
                }
            }
        }
        private struct CodeVisionInputKey: Equatable {
            let textHash: Int
            let hintCount: Int
            let foldStateRevision: UInt64
            let enabled: Bool
        }

        private var appliedPreviewLine: Int?
        var appliedNavigationTargetID: UUID?
        var handledLanguageActionRequestID: UUID?
        var handledLineEditRequestID: UUID?
        var handledFoldRequestID: UUID?
        var foldRegions: [JavaFoldRegion] = []
        var collapsedFoldIDs: Set<String> = []
        private var foldVisibilitySnapshot: FoldVisibilitySnapshot = .empty
        private var foldStateRevision: UInt64 = 0
        var implementationMarkers: [JavaImplementationMarker] = []
        var lastFindVisible = false
        var lastFindQuery = ""
        var lastFindOptions = FindInFileOptions()
        private var pendingHighlightRange: NSRange?
        private var pendingReplacedRange: NSRange?
        private var pendingReplacement: String?
        private var pendingBeforeSelection: NSRange?
        private var pendingEditNeedsReconciliation = false
        private var usesStableNativeUndo = false
        private struct CapturedNativeEdit {
            let range: NSRange
            let removedText: String
            let insertedText: String
            let beforeSelection: NSRange
            let generation: UInt64
        }
        private struct NativeCompositionState {
            let source: String
            let selection: NSRange
            let generation: UInt64
        }
        private var isInsideNativeEditScope = false
        private var nativeEditScopeForcesAtomic = false
        private var nativeEditScopeSource: String?
        private var nativeEditScopeSelection: NSRange?
        private var nativeEditScopeGeneration: UInt64?
        private var scopedNativeEdit: CapturedNativeEdit?
        private var nativeCompositionState: NativeCompositionState?
        private var selectionProducedByNativeEdit: NSRange?
        private var foldRefreshTask: Task<Void, Never>?
        private var javaMarkerRefreshTask: Task<Void, Never>?
        private var decorationRefreshTask: Task<Void, Never>?
        private var documentChangeTask: Task<Void, Never>?
        private var caretUpdateTask: Task<Void, Never>?
        private var findStateUpdateTask: Task<Void, Never>?
        private var inlayHintRefreshTask: Task<Void, Never>?
        private var documentHighlightRefreshTask: Task<Void, Never>?
        private var documentSymbolRefreshTask: Task<Void, Never>?
        private var semanticTokensRefreshTask: Task<Void, Never>?
        private var cachedInlayHints: [LanguageServerInlayHint] = []
        private var lastInlayHintLineRange: ClosedRange<Int>?
        private var cachedSemanticTokens: [LanguageServerSemanticToken] = []
        private var ghostTextCancellable: AnyCancellable?
        private var foldRequestCancellable: AnyCancellable?
        private weak var boundFoldRequestModel: AppModel?

        func bindFoldRequestsIfNeeded(model: AppModel) {
            if foldRequestCancellable == nil || boundFoldRequestModel !== model {
                boundFoldRequestModel = model
                foldRequestCancellable = model.editorFoldRequests.sink { [weak self, weak model] request in
                    guard let self, let model else { return }
                    self.handleFoldRequest(request, model: model)
                }
            }
            // Replay any unconsumed fold request that arrived while the editor view
            // was being recreated or transitioning between tabs/panes.
            if let pending = model.pendingFoldRequest {
                handleFoldRequest(pending, model: model)
            }
        }

        private func handleFoldRequest(_ request: EditorFoldCommandRequest, model: AppModel) {
            guard isActiveInPane,
                  let document,
                  request.documentID == document.id,
                  handledFoldRequestID != request.id,
                  let codeTextView = textView as? CodeTextView else { return }
            let isFocusedEditor = codeTextView.window?.firstResponder === codeTextView
            let anotherEditorHasFocus = (codeTextView.window?.firstResponder as? CodeTextView) != nil && !isFocusedEditor
            guard isFocusedEditor || !anotherEditorHasFocus else { return }
            guard model.consumeEditorFoldRequest(id: request.id) else { return }
            handledFoldRequestID = request.id
            performFoldCommand(request.kind)
        }

        func bindGhostTextIfNeeded(codeTextView: CodeTextView, model: AppModel) {
            codeTextView.onGhostTextDismissed = { [weak model] in
                model?.inlineAIEditFeature.clearGhostText()
            }
            codeTextView.onTextEditedForGhostText = { [weak self, weak model] caretUTF16 in
                guard let self, let model, let doc = self.document else { return }
                model.scheduleGhostTextSuggestionIfNeeded(for: doc, caretUTF16: caretUTF16)
            }
            guard ghostTextCancellable == nil else { return }
            let inlineFeature = model.inlineAIEditFeature
            ghostTextCancellable = Publishers.CombineLatest3(
                inlineFeature.$activeGhostSuggestion,
                inlineFeature.$activeGhostDocumentID,
                inlineFeature.$activeGhostAnchorUTF16
            )
            .sink { [weak self, weak codeTextView] suggestion, ghostDocID, anchor in
                guard let self, let codeTextView else { return }
                if let docID = self.document?.id,
                   ghostDocID == docID,
                   let suggestion,
                   !suggestion.isEmpty,
                   let anchor {
                    codeTextView.updateGhostSuggestion(text: suggestion, anchorUTF16: anchor)
                } else {
                    codeTextView.updateGhostSuggestion(text: nil, anchorUTF16: nil)
                }
            }
        }
        private var selectionExpansionHistory: [NSRange] = []
        private var customFoldRegions: [JavaFoldRegion] = []
        private var appliedShowInlayHints = true
        private var highlightedRanges = HighlightedRangeCache()
        private var sparseRules: SparseSyntaxRules?
        private var syntaxIndex = SparseSyntaxIndex()
        private var syntaxIndexID: EditorSyntaxSnapshotID?
        private var indexingID: EditorSyntaxSnapshotID?
        private var indexingTask: Task<Void, Never>?
        private var earliestSyntaxEdit: Int?
        private var rebuildWhenIndexingStops = false

        func hasHighlightedViewport(_ range: NSRange) -> Bool {
            range.length > 0 && highlightedRanges.uncoveredRanges(in: range).isEmpty
        }
        private var appliedFontSize: CGFloat?
        private var appliedFontFamily: String?
        private var appliedLineHeightMultiple: Double?
        private var appliedFontLigatures: Bool?
        private var appliedTabWidth: Int?
        private var appliedShowFoldingOutline = true
        private var appliedLanguageProfileRevision: UInt64 = 0
        var appliedSelectionRestorationRevision: UInt64 = 0
        fileprivate var appliedDocumentID: UUID?
        fileprivate var appliedDocumentBufferRevision: UInt64 = 0
        fileprivate var appliedViewportWidth: CGFloat?
        fileprivate var appliedSoftWrap = false

        fileprivate func seedAppliedDocumentBuffer(id: UUID, bufferRevision: UInt64) {
            appliedDocumentID = id
            appliedDocumentBufferRevision = bufferRevision
        }
        private var appliedLanguageFeatures: LanguageServerFeatureSet?
        private var appliedReadOnly: Bool?
        private var appliedCodeVisionHints: [JavaCodeVisionHint]?
        private var codeVisionInputKey: CodeVisionInputKey?
        private var appliedInlineDebugLine: Int?
        private var appliedInlineDebugValues: [EditorInlineDebugValue] = []
        private var requestedAutomaticDebugFrameID: Int?
        private var requestedAutomaticDebugExpressions: [String] = []
        private var editorOverlayLayoutRevision = 0
        private var appliedEditorOverlayLayoutRevision = -1
        private var editorOverlayRelayoutTask: Task<Void, Never>?
        private var standardGutterWidth = EditorLayoutMetrics.standardGutterWidth
        private var appliedBlameVisible = false
        private var appliedBlameLines: [GitBlameLine] = []
        private var appliedDebugBreakpointLines = Set<Int>()
        // `nil` forces the first editor refresh to install gutter callbacks,
        // even when the document starts with no breakpoints.
        private var appliedDebugBreakpointStates: [Int: EditorDebugBreakpointState]?
        private var appliedDebugBreakpointMessages: [Int: String] = [:]
        private var appliedRunToCursorEnabled = false
        private var appliedBreakpointsMuted = false
        private var appliedCurrentExecutionLine: Int?
        private var appliedGitMarkers: [GitLineChangeMarker]?
        private var appliedDiagnostics: [EditorDiagnostic] = []
        private var markdownImagePasteMonitor: Any?
        private weak var markdownScrollView: NSScrollView?
        private var markdownScrollSubscription: AnyCancellable?
        private var markdownScrollObserver: NSObjectProtocol?
        private var visibleHighlightTask: Task<Void, Never>?
        private var viewportScrollObserver: NSObjectProtocol?
        private var isApplyingSynchronizedMarkdownScroll = false
        private var isRestoringViewport = true
        private var lastObservedMarkdownScrollRevision: UInt64?
        private var isLoadingGitLineChanges = false
        private let viewportStore: EditorViewportStore

        init(
            document: EditorDocument,
            model: AppModel,
            chrome: EditorChromeModel? = nil,
            isDarkAppearance: Bool = true,
            colorTheme: AppColorTheme = .macidea,
            editorColorSchemeID: String = EditorColorSchemeRegistry.followUIThemeID,
            themeRevision: UInt64 = 0,
            markdownScrollPosition: MarkdownPreviewScrollChannel?,
            viewportStore: EditorViewportStore
        ) {
            self.document = document
            self.model = model
            self.chrome = chrome ?? model.editorChrome
            self.isDarkAppearance = isDarkAppearance
            self.colorTheme = colorTheme
            self.editorColorSchemeID = editorColorSchemeID
            self.themeRevision = themeRevision
            self.markdownScrollPosition = markdownScrollPosition
            self.viewportStore = viewportStore
            fileName = document.url.lastPathComponent
            fileExtension = document.url.pathExtension
        }

        deinit {
            indexingTask?.cancel()
            foldRefreshTask?.cancel()
            javaMarkerRefreshTask?.cancel()
            runnableRefreshTask?.cancel()
            colorSwatchRefreshTask?.cancel()
            webPreviewReloadTask?.cancel()
            decorationRefreshTask?.cancel()
            documentChangeTask?.cancel()
            caretUpdateTask?.cancel()
            findStateUpdateTask?.cancel()
            inlayHintRefreshTask?.cancel()
            documentHighlightRefreshTask?.cancel()
            documentSymbolRefreshTask?.cancel()
            semanticTokensRefreshTask?.cancel()
            editorOverlayRelayoutTask?.cancel()
            visibleHighlightTask?.cancel()
            if let markdownImagePasteMonitor {
                NSEvent.removeMonitor(markdownImagePasteMonitor)
            }
            if let markdownScrollObserver {
                NotificationCenter.default.removeObserver(markdownScrollObserver)
            }
            if let viewportScrollObserver {
                NotificationCenter.default.removeObserver(viewportScrollObserver)
            }
        }

        func cancelBackgroundWorkForDeactivation() {
            cancelSyntaxIndexing()
            visibleHighlightTask?.cancel()
            visibleHighlightTask = nil
            documentHighlightRefreshTask?.cancel()
            documentHighlightRefreshTask = nil
            inlayHintRefreshTask?.cancel()
            inlayHintRefreshTask = nil
            editorOverlayRelayoutTask?.cancel()
            editorOverlayRelayoutTask = nil
            colorSwatchRefreshTask?.cancel()
            colorSwatchRefreshTask = nil
            webPreviewReloadTask?.cancel()
            webPreviewReloadTask = nil
            colorSwatchPicker.dismiss()
        }

        func teardown(container nsView: EditorContainerView) {
            cancelSyntaxIndexing()
            let documentStillOpen: Bool = {
                guard let document, let model else { return false }
                return model.openDocuments.contains(where: { $0.id == document.id })
            }()
            if documentStillOpen {
                persistViewport()
            }
            detachStableNativeUndo()

            foldRefreshTask?.cancel()
            foldRefreshTask = nil
            javaMarkerRefreshTask?.cancel()
            javaMarkerRefreshTask = nil
            runnableRefreshTask?.cancel()
            runnableRefreshTask = nil
            colorSwatchRefreshTask?.cancel()
            colorSwatchRefreshTask = nil
            webPreviewReloadTask?.cancel()
            webPreviewReloadTask = nil
            colorSwatchPicker.dismiss()
            decorationRefreshTask?.cancel()
            decorationRefreshTask = nil
            documentChangeTask?.cancel()
            documentChangeTask = nil
            caretUpdateTask?.cancel()
            caretUpdateTask = nil
            findStateUpdateTask?.cancel()
            findStateUpdateTask = nil
            inlayHintRefreshTask?.cancel()
            inlayHintRefreshTask = nil
            documentHighlightRefreshTask?.cancel()
            documentHighlightRefreshTask = nil
            documentSymbolRefreshTask?.cancel()
            documentSymbolRefreshTask = nil
            semanticTokensRefreshTask?.cancel()
            semanticTokensRefreshTask = nil
            editorOverlayRelayoutTask?.cancel()
            editorOverlayRelayoutTask = nil
            visibleHighlightTask?.cancel()
            visibleHighlightTask = nil

            if let markdownImagePasteMonitor {
                NSEvent.removeMonitor(markdownImagePasteMonitor)
                self.markdownImagePasteMonitor = nil
            }
            if let markdownScrollObserver {
                NotificationCenter.default.removeObserver(markdownScrollObserver)
                self.markdownScrollObserver = nil
            }
            if let viewportScrollObserver {
                NotificationCenter.default.removeObserver(viewportScrollObserver)
                self.viewportScrollObserver = nil
            }

            codeVisionOverlay?.clear()
            codeVisionOverlay = nil
            debugInlineValueOverlay?.clear()
            debugInlineValueOverlay = nil
            inlayHintOverlay?.clear()
            inlayHintOverlay = nil

            foldRegions = []
            collapsedFoldIDs = []
            foldVisibilitySnapshot = .empty
            foldRequestCancellable?.cancel()
            foldRequestCancellable = nil
            boundFoldRequestModel = nil
            ghostTextCancellable?.cancel()
            ghostTextCancellable = nil
            implementationMarkers = []
            cachedInlayHints = []
            lastInlayHintLineRange = nil
            cachedSemanticTokens = []
            selectionExpansionHistory = []
            customFoldRegions = []
            highlightedRanges.removeAll()
            appliedCodeVisionHints = nil
            appliedInlineDebugValues = []
            requestedAutomaticDebugExpressions = []
            appliedBlameLines = []
            appliedDebugBreakpointLines = []
            appliedDebugBreakpointStates = nil
            appliedDebugBreakpointMessages = [:]
            appliedGitMarkers = nil
            appliedDiagnostics = []
            nativeEditScopeSource = nil
            scopedNativeEdit = nil
            nativeCompositionState = nil
            markdownScrollPosition = nil

            let attachedGutter = gutter ?? nsView.gutter
            attachedGutter?.teardown()
            if let codeTextView = (textView ?? nsView.scrollView?.documentView as? NSTextView) as? CodeTextView {
                codeTextView.teardown()
            } else if let plainTextView = textView ?? nsView.scrollView?.documentView as? NSTextView {
                plainTextView.delegate = nil
                plainTextView.layoutManager?.delegate = nil
                plainTextView.string = ""
            }
            nsView.scrollView?.documentView = nil
            nsView.scrollView = nil
            nsView.gutter = nil
            nsView.gutterWidthConstraint = nil
            textView = nil
            gutter = nil
            container = nil
            markdownScrollView = nil
            document = nil
            model = nil
            chrome = nil
        }

        func attachStableNativeUndo(to textView: CodeTextView) {
            usesStableNativeUndo = true
            textView.enableStableNativeUndoBridge()
            textView.allowsUndo = false
            textView.canPerformSharedUndoRedo = { [weak self] isRedo in
                guard let controller = self?.model?.services.workspaceTextEditUndoController else { return false }
                return isRedo ? controller.canRedo : controller.canUndo
            }
            textView.onPerformSharedUndoRedo = { [weak self] isRedo in
                guard let self,
                      let controller = self.model?.services.workspaceTextEditUndoController else { return false }
                // A responder command can arrive inside interpretKeyEvents.
                // History traversal must never become a new native edit when
                // that enclosing input scope finishes.
                self.nativeEditScopeSource = nil
                self.scopedNativeEdit = nil
                let performed = isRedo ? controller.redo() : controller.undo()
                if performed { self.synchronizeNativeUndoPresentation() }
                return performed
            }
            textView.onNativeEditScopeBegan = { [weak self] in
                self?.beginNativeEditScope()
            }
            textView.onNativeEditScopeForcedAtomic = { [weak self] in
                self?.forceAtomicNativeEditScope()
            }
            textView.onNativeEditScopeEnded = { [weak self] in
                self?.endNativeEditScope()
            }
            textView.onNativeCompositionBegan = { [weak self] in
                self?.beginNativeComposition()
            }
            textView.onNativeCompositionEnded = { [weak self] in
                self?.endNativeComposition()
            }
        }

        func breakUndoCoalescingForDeactivation() {
            textView?.breakUndoCoalescing()
            if let document {
                model?.services.workspaceTextEditUndoController.breakNativeEditCoalescing(for: document)
            }
        }

        func detachStableNativeUndo() {
            guard usesStableNativeUndo else { return }
            (textView as? CodeTextView)?.canPerformSharedUndoRedo = nil
            (textView as? CodeTextView)?.onPerformSharedUndoRedo = nil
            (textView as? CodeTextView)?.onNativeEditScopeBegan = nil
            (textView as? CodeTextView)?.onNativeEditScopeForcedAtomic = nil
            (textView as? CodeTextView)?.onNativeEditScopeEnded = nil
            (textView as? CodeTextView)?.onNativeCompositionBegan = nil
            (textView as? CodeTextView)?.onNativeCompositionEnded = nil
            if let document {
                model?.services.workspaceTextEditUndoController.breakNativeEditCoalescing(for: document)
            }
            usesStableNativeUndo = false
        }

        private func synchronizeNativeUndoPresentation() {
            guard usesStableNativeUndo,
                  let textView = textView as? CodeTextView,
                  let document else { return }
            let viewportState = viewportStore.state(for: document.id)
            isApplyingEditorChange = true
            if !textView.string.utf8.elementsEqual(document.text.utf8) {
                textView.string = document.text
                seedAppliedDocumentBuffer(id: document.id, bufferRevision: document.bufferRevision)
                bumpTextRevision()
                textView.markFoldAttributesDirtyAfterTextReplacement()
                textView.rebuildLineIndex()
                if let model { applySoftWrapIfNeeded(enabled: model.settings.editorSoftWrapEnabled) }
                gutter?.refreshLineNumberLayout()
                resetHighlightCache()
                highlight()
                textView.updateEditorDecorations()
                textView.syncFindState(isVisible: lastFindVisible, query: lastFindQuery, options: lastFindOptions)
                scheduleFoldRefresh()
            }
            let textLength = (textView.string as NSString).length
            let location = min(viewportState.selectionLocation, textLength)
            let length = min(viewportState.selectionLength, textLength - location)
            textView.setSelectedRange(NSRange(location: location, length: length))
            appliedSelectionRestorationRevision = viewportState.selectionRestorationRevision
            isApplyingEditorChange = false
            textView.updateCaretDecorations()
            gutter?.needsDisplay = true
            scheduleCaretUpdate()
        }

        private func beginNativeEditScope() {
            guard usesStableNativeUndo,
                  !isInsideNativeEditScope,
                  let document,
                  let textView else { return }
            isInsideNativeEditScope = true
            nativeEditScopeForcesAtomic = false
            nativeEditScopeSource = document.text
            nativeEditScopeSelection = textView.selectedRange()
            nativeEditScopeGeneration = document.nativeHistoryGeneration
            scopedNativeEdit = nil
        }

        private func forceAtomicNativeEditScope() {
            guard usesStableNativeUndo else { return }
            nativeEditScopeForcesAtomic = true
            if let document {
                model?.services.workspaceTextEditUndoController.breakNativeEditCoalescing(for: document)
            }
        }

        private func endNativeEditScope() {
            guard usesStableNativeUndo, isInsideNativeEditScope else { return }
            defer {
                isInsideNativeEditScope = false
                nativeEditScopeForcesAtomic = false
                nativeEditScopeSource = nil
                nativeEditScopeSelection = nil
                nativeEditScopeGeneration = nil
                scopedNativeEdit = nil
            }
            guard nativeCompositionState == nil else { return }
            var completedEdit = scopedNativeEdit
            if completedEdit == nil,
               let source = nativeEditScopeSource,
               let selection = nativeEditScopeSelection,
               let generation = nativeEditScopeGeneration,
               let textView {
                completedEdit = reconciledNativeEdit(
                    previousSource: source,
                    currentSource: textView.string,
                    beforeSelection: selection,
                    generation: generation
                )
            }
            if let completedEdit, let textView {
                recordNativeEdit(
                    completedEdit,
                    afterSelection: textView.selectedRange(),
                    forcedKind: nativeEditScopeForcesAtomic ? .atomic : nil
                )
            } else if let document {
                model?.services.workspaceTextEditUndoController.breakNativeEditCoalescing(for: document)
            }
        }

        private func beginNativeComposition() {
            guard usesStableNativeUndo,
                  nativeCompositionState == nil,
                  let document,
                  let textView else { return }
            model?.services.workspaceTextEditUndoController.breakNativeEditCoalescing(for: document)
            nativeCompositionState = NativeCompositionState(
                source: document.text,
                selection: textView.selectedRange(),
                generation: document.nativeHistoryGeneration
            )
        }

        private func endNativeComposition() {
            guard usesStableNativeUndo,
                  let composition = nativeCompositionState,
                  let textView else { return }
            nativeCompositionState = nil
            let edit = reconciledNativeEdit(
                previousSource: composition.source,
                currentSource: textView.string,
                beforeSelection: composition.selection,
                generation: composition.generation
            )
            if isInsideNativeEditScope {
                // IME may commit from inside keyDown/paste. Transfer its full
                // baseline to that outer scope so it records exactly once and
                // includes any remaining edits and the final caret position.
                nativeEditScopeSource = composition.source
                nativeEditScopeSelection = composition.selection
                nativeEditScopeGeneration = composition.generation
                nativeEditScopeForcesAtomic = true
                scopedNativeEdit = edit
                return
            }
            guard let edit else { return }
            recordNativeEdit(edit, afterSelection: textView.selectedRange(), forcedKind: .atomic)
        }

        private func recordNativeEdit(
            _ edit: CapturedNativeEdit,
            afterSelection: NSRange,
            forcedKind: WorkspaceTextEditUndoController.NativeTextEditKind?
        ) {
            guard let document, let model else { return }
            let kind = forcedKind ?? nativeEditKind(
                range: edit.range,
                removedText: edit.removedText,
                insertedText: edit.insertedText,
                beforeSelection: edit.beforeSelection
            )
            model.services.workspaceTextEditUndoController.recordNativeEdit(
                WorkspaceTextEditUndoController.NativeTextEdit(
                    replacedRange: edit.range,
                    removedText: edit.removedText,
                    insertedText: edit.insertedText,
                    beforeSelection: edit.beforeSelection,
                    afterSelection: afterSelection,
                    kind: kind,
                    generation: edit.generation,
                    restoreSelection: { [viewportStore, documentID = document.id] selection in
                        viewportStore.restoreSelection(selection, for: documentID)
                    }
                ),
                in: document
            )
            selectionProducedByNativeEdit = afterSelection
        }

        /// 经 Rust Core 的行级编辑端口解析编辑结果；注释符在触发时按当前
        /// 文档扩展名解析，文档重命名后天然使用新值。
        func performLineEditing(_ action: CodeTextView.LineEditingAction) -> EditorLineEditResult? {
            guard let textView, let document, let model else { return nil }
            let operation: EditorLineEditOperation
            switch action {
            case .toggleLineComment:
                guard let token = Self.lineCommentToken(
                    for: document,
                    using: model.services.lineEditing
                ) else { return nil }
                operation = .toggleLineComment(token: token)
            case .duplicate:
                operation = .duplicateLine
            case .deleteLine:
                operation = .deleteLine
            case .moveUp:
                operation = .moveLineUp
            case .moveDown:
                operation = .moveLineDown
            }
            return model.services.lineEditing.lineEdit(
                operation,
                source: textView.string,
                selection: textView.selectedRange()
            )
        }

        /// Resolves the comment token at action time from the document's
        /// current name. The token must never be cached: relocate(to:)
        /// renames a document in place while the editor keeps reusing the
        /// same document id, so a cached token would go stale. The full
        /// last path component is passed so dotfiles such as `.env` (whose
        /// pathExtension is empty) resolve through their basename.
        static func lineCommentToken(
            for document: EditorDocument,
            using lineEditing: any EditorLineEditing
        ) -> String? {
            lineEditing.lineCommentToken(forIdentifier: document.url.lastPathComponent)
        }

        func attachViewportTracking(to scrollView: NSScrollView) {
            guard viewportScrollObserver == nil else { return }
            scrollView.contentView.postsBoundsChangedNotifications = true
            viewportScrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scheduleVisibleRangeHighlight()
                    guard let scrollView, !self.isRestoringViewport,
                          let document = self.document else { return }
                    self.viewportStore.updateScrollOffset(
                        scrollView.contentView.bounds.minY,
                        for: document.id
                    )
                }
            }
        }

        private func scheduleVisibleRangeHighlight() {
            visibleHighlightTask?.cancel()
            visibleHighlightTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(24))
                guard !Task.isCancelled else { return }
                self?.highlight()
                self?.scheduleViewportInlayHintRefreshIfNeeded()
            }
        }

        func restoreViewportWhenReady() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let document, let textView,
                      let scrollView = textView.enclosingScrollView else { return }
                if self.appliedPreviewLine != nil {
                    textView.scrollRangeToVisible(textView.selectedRange())
                    self.isRestoringViewport = false
                    self.persistViewport()
                    return
                }
                if let target = self.model?.editorNavigationTarget,
                   target.url.standardizedFileURL == document.url.standardizedFileURL,
                   self.appliedNavigationTargetID == target.id {
                    self.isRestoringViewport = false
                    self.persistViewport()
                    return
                }
                let state = self.viewportStore.state(for: document.id)
                let textLength = (textView.string as NSString).length
                let location = min(state.selectionLocation, textLength)
                let length = min(state.selectionLength, textLength - location)
                textView.setSelectedRange(NSRange(location: location, length: length))
                let maximumOffset = max(
                    0,
                    (scrollView.documentView?.frame.height ?? 0)
                        - scrollView.contentView.bounds.height
                )
                scrollView.contentView.scroll(
                    to: NSPoint(
                        x: scrollView.contentView.bounds.minX,
                        y: min(max(0, state.verticalScrollOffset), maximumOffset)
                    )
                )
                scrollView.reflectScrolledClipView(scrollView.contentView)
                self.isRestoringViewport = false
                self.scheduleVisibleRangeHighlight()
                self.scheduleCaretUpdate()
            }
        }

        func persistViewport() {
            guard let document, let textView else { return }
            viewportStore.updateSelection(textView.selectedRange(), for: document.id)
            if let scrollView = textView.enclosingScrollView {
                viewportStore.updateScrollOffset(
                    scrollView.contentView.bounds.minY,
                    for: document.id
                )
            }
        }

        func attachMarkdownImagePasteMonitor(to scrollView: NSScrollView) {
            guard markdownImagePasteMonitor == nil,
                  ["md", "markdown"].contains(fileExtension.lowercased()) else { return }
            markdownImagePasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
                [weak self, weak scrollView] event in
                let shouldConsume = MainActor.assumeIsolated {
                    guard let self,
                          let scrollView,
                          CodeTextView.isStandardPasteShortcut(event),
                          event.window === scrollView.window,
                          self.model?.activeDocumentID == self.document?.id else {
                        return false
                    }

                    let editorHasFocus = scrollView.window?.firstResponder === self.textView
                    let mouseLocation = scrollView.convert(
                        scrollView.window?.mouseLocationOutsideOfEventStream ?? .zero,
                        from: nil
                    )
                    guard editorHasFocus || scrollView.bounds.contains(mouseLocation) else {
                        return false
                    }
                    return self.pasteMarkdownImage()
                }
                return shouldConsume ? nil : event
            }
        }

        func attachMarkdownScrollSync(to scrollView: NSScrollView) {
            guard let markdownScrollPosition else { return }
            if markdownScrollSubscription == nil {
                markdownScrollSubscription = markdownScrollPosition.changes.sink { [weak self, weak scrollView] _ in
                    self?.applySynchronizedMarkdownScrollIfNeeded(to: scrollView)
                }
            }
            guard markdownScrollObserver == nil else { return }
            markdownScrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            markdownScrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reportMarkdownEditorScroll()
                }
            }
        }

        func applySynchronizedMarkdownScrollIfNeeded(to scrollView: NSScrollView?) {
            guard let position = markdownScrollPosition?.position,
                  position.revision != lastObservedMarkdownScrollRevision else { return }
            lastObservedMarkdownScrollRevision = position.revision
            guard position.source == .preview, let scrollView else { return }

            let contentHeight = Double(scrollView.documentView?.frame.height ?? 0)
            let viewportHeight = Double(scrollView.contentView.bounds.height)
            let y = MarkdownScrollMetrics.offset(
                ratio: position.ratio,
                contentHeight: contentHeight,
                viewportHeight: viewportHeight
            )
            isApplyingSynchronizedMarkdownScroll = true
            scrollView.contentView.scroll(
                to: NSPoint(x: scrollView.contentView.bounds.minX, y: y)
            )
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isApplyingSynchronizedMarkdownScroll = false
        }

        private func reportMarkdownEditorScroll() {
            guard !isApplyingSynchronizedMarkdownScroll,
                  let scrollView = markdownScrollView,
                  isActiveInPane, let markdownScrollPosition else { return }
            let ratio = MarkdownScrollMetrics.ratio(
                offset: Double(scrollView.contentView.bounds.minY),
                contentHeight: Double(scrollView.documentView?.frame.height ?? 0),
                viewportHeight: Double(scrollView.contentView.bounds.height)
            )
            markdownScrollPosition.update(ratio: ratio, source: .editor)
        }

        func requestInitialFocusIfNeeded() {
            guard shouldFocus,
                  let textView,
                  let document,
                  let model,
                  model.activeDocumentID == document.id,
                  !hasRequestedInitialFocus else { return }
            guard let window = textView.window else { return }

            hasRequestedInitialFocus = true
            DispatchQueue.main.async { [weak self, weak textView, weak window] in
                guard let self,
                      let textView,
                      let window,
                      self.shouldFocus,
                      self.model?.activeDocumentID == self.document?.id else { return }
                window.makeFirstResponder(textView)
            }
        }

        private var hasRequestedInitialFocus = false

        func resetFocusRequestForReactivation() {
            hasRequestedInitialFocus = false
        }

        func bumpTextRevision() {
            textRevision &+= 1
        }

        func updateFileIdentityIfNeeded(for url: URL) -> Bool {
            let nextName = url.lastPathComponent
            let nextExt = url.pathExtension
            guard nextName != fileName || nextExt != fileExtension else { return false }
            fileName = nextName
            fileExtension = nextExt
            return true
        }

        func seedAppliedChrome(
            fontSize: CGFloat,
            fontFamily: String?,
            lineHeightMultiple: Double,
            fontLigatures: Bool,
            tabWidth: Int,
            showFoldingOutline: Bool,
            languageProfileRevision: UInt64,
            languageFeatures: LanguageServerFeatureSet,
            isReadOnly: Bool
        ) {
            appliedFontSize = fontSize
            appliedFontFamily = fontFamily
            appliedLineHeightMultiple = lineHeightMultiple
            appliedFontLigatures = fontLigatures
            appliedTabWidth = tabWidth
            appliedShowFoldingOutline = showFoldingOutline
            appliedLanguageProfileRevision = languageProfileRevision
            appliedLanguageFeatures = languageFeatures
            appliedReadOnly = isReadOnly
        }

        func pasteMarkdownImage() -> Bool {
            guard let document, let model, let textView,
                  let source = model.markdownImageFromClipboard() else { return false }
            guard ["md", "markdown"].contains(document.url.pathExtension.lowercased()) else {
                model.showNotification("Images can only be pasted into Markdown documents")
                return true
            }
            guard !document.isReadOnly, textView.isEditable else {
                model.showNotification("This Markdown document is read-only")
                return true
            }

            let originalText = textView.string
            let originalSelection = textView.selectedRange()
            Task { @MainActor [weak self, weak document, weak model] in
                guard let self, let document, let model else { return }
                do {
                    let result = try await model.importMarkdownImage(source, for: document)
                    guard self.document?.id == document.id,
                          let textView = self.textView,
                          textView.isEditable else { return }
                    let currentLength = (textView.string as NSString).length
                    let replacementRange: NSRange
                    if textView.string == originalText,
                       originalSelection.location != NSNotFound,
                       NSMaxRange(originalSelection) <= currentLength {
                        replacementRange = originalSelection
                    } else {
                        let selection = textView.selectedRange()
                        replacementRange = selection.location == NSNotFound
                            ? NSRange(location: currentLength, length: 0)
                            : selection
                    }
                    let insertion = MarkdownImageInsertion.blockText(
                        reference: result.markdownReference,
                        in: textView.string,
                        replacing: replacementRange
                    )
                    textView.insertText(insertion, replacementRange: replacementRange)
                    textView.scrollRangeToVisible(textView.selectedRange())
                    textView.window?.makeFirstResponder(textView)
                    model.showNotification("Saved image to \(result.relativePath)")
                } catch {
                    model.showNotification(error.localizedDescription, severity: .error, title: "Could not paste image")
                }
            }
            return true
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard document?.isReadOnly != true, document?.hasMutationLease != true,
                  (textView as? CodeTextView)?.isExternalEditSuspended?() != true else { return false }
            // Marked-text updates can produce several proposals without a
            // textDidChange notification. The final range then refers to the
            // temporary IME buffer, not to the still-unmodified document.
            pendingEditNeedsReconciliation = pendingEditNeedsReconciliation
                || pendingReplacement != nil || textView.hasMarkedText()
            let inserted = replacementString ?? ""
            if pendingBeforeSelection == nil {
                pendingBeforeSelection = textView.selectedRange()
            }
            pendingReplacement = inserted
            pendingReplacedRange = affectedCharRange
            pendingHighlightRange = NSRange(location: affectedCharRange.location, length: (inserted as NSString).length)
            return true
        }

        func textDidChange(_ notification: Notification) {
            let signpost = MacIDEASignpost.begin("editor.input")
            defer { MacIDEASignpost.end("editor.input", signpost) }
            guard let textView else { return }
            guard !isApplyingEditorChange else { return }
            guard document?.isReadOnly != true, document?.hasMutationLease != true else { return }
            bumpTextRevision()
            let codeTextView = textView as? CodeTextView
            let previousSource = document?.text
            if pendingEditNeedsReconciliation, let previousSource {
                reconcilePendingEdit(previousSource: previousSource, currentSource: textView.string)
            }
            let nativeEdit: CapturedNativeEdit? = {
                guard usesStableNativeUndo,
                      let document,
                      let previousSource,
                      let range = pendingReplacedRange,
                      let insertedText = pendingReplacement,
                      let beforeSelection = pendingBeforeSelection,
                      range.location != NSNotFound,
                      range.location >= 0,
                      range.length >= 0 else { return nil }
                let source = previousSource as NSString
                guard range.location <= source.length,
                      range.length <= source.length - range.location,
                      Range(range, in: previousSource) != nil else { return nil }
                return CapturedNativeEdit(
                    range: range,
                    removedText: source.substring(with: range),
                    insertedText: insertedText,
                    beforeSelection: beforeSelection,
                    generation: document.nativeHistoryGeneration
                )
            }()
            let replacesWholeText = pendingReplacedRange == nil || pendingReplacement == nil
                || (pendingReplacedRange?.location == 0 && pendingReplacedRange?.length == previousSource?.utf16.count)
            if replacesWholeText {
                codeTextView?.rebuildLineIndex()
                // Programmatic and whole-buffer edits cannot reuse lexical ranges
                // painted for the previous text, even when its length is unchanged.
                resetHighlightCache()
            } else if let replacedRange = pendingReplacedRange, let replacement = pendingReplacement {
                let removedUTF8Bytes: Int = {
                    if let removedText = nativeEdit?.removedText {
                        return removedText.utf8.count
                    }
                    guard let previousSource else { return replacedRange.length }
                    let nsSource = previousSource as NSString
                    guard replacedRange.location >= 0,
                          replacedRange.length >= 0,
                          NSMaxRange(replacedRange) <= nsSource.length else {
                        return replacedRange.length
                    }
                    return nsSource.substring(with: replacedRange).utf8.count
                }()
                codeTextView?.applyLineIndexEdit(
                    replacedRange: replacedRange,
                    replacement: replacement,
                    removedUTF8ByteCount: removedUTF8Bytes
                )
            }
            gutter?.refreshLineNumberLayout()
            isApplyingEditorChange = true
            if let model {
                applySoftWrapIfNeeded(enabled: model.settings.editorSoftWrapEnabled)
            }
            if let document,
               let replacedRange = pendingReplacedRange,
               let replacement = pendingReplacement {
                if !document.applyLiveEditorEdit(replacedRange: replacedRange, replacement: replacement) {
                    document.applyLiveEditorText(textView.string)
                }
                seedAppliedDocumentBuffer(id: document.id, bufferRevision: document.bufferRevision)
            } else {
                // Programmatic edits may not provide shouldChangeTextIn
                // metadata. Keep this recovery path for those edits only.
                document?.applyLiveEditorText(textView.string)
                if let document {
                    seedAppliedDocumentBuffer(id: document.id, bufferRevision: document.bufferRevision)
                }
            }
            if let document,
               let previousSource,
               let replacedRange = pendingReplacedRange,
               let replacement = pendingReplacement {
                model?.applyDebugSourceEdit(
                    fileURL: document.url,
                    previousSource: previousSource,
                    replacedRange: replacedRange,
                    replacement: replacement
                )
            }
            if let document {
                scheduleDocumentChange(document)
                invalidateSemanticIntelligence()
                scheduleDocumentSymbolRefresh()
                scheduleSemanticTokensRefresh()
                scheduleInlayHintRefresh()
            }
            if nativeCompositionState == nil, let nativeEdit {
                if isInsideNativeEditScope {
                    if scopedNativeEdit == nil {
                        scopedNativeEdit = nativeEdit
                    } else if let source = nativeEditScopeSource,
                              let selection = nativeEditScopeSelection,
                              let generation = nativeEditScopeGeneration {
                        scopedNativeEdit = reconciledNativeEdit(
                            previousSource: source,
                            currentSource: textView.string,
                            beforeSelection: selection,
                            generation: generation
                        )
                    }
                } else {
                    recordNativeEdit(
                        nativeEdit,
                        afterSelection: textView.selectedRange(),
                        forcedKind: .atomic
                    )
                }
            }
            let findReplacedRange = pendingReplacedRange
            let findInsertedLength = pendingHighlightRange?.length ?? 0
            highlight(
                in: pendingHighlightRange,
                replacedLength: pendingReplacedRange?.length
            )
            pendingHighlightRange = nil
            pendingReplacedRange = nil
            pendingReplacement = nil
            pendingBeforeSelection = nil
            pendingEditNeedsReconciliation = false
            if let codeTextView,
               let findReplacedRange,
               lastFindVisible,
               !lastFindQuery.isEmpty {
                codeTextView.applyFindEdit(
                    replacedRange: findReplacedRange,
                    insertedLength: findInsertedLength,
                    query: lastFindQuery
                )
                codeTextView.updateCaretDecorations()
            } else if lastFindVisible, !lastFindQuery.isEmpty {
                scheduleDecorationRefresh()
            } else {
                codeTextView?.updateCaretDecorations()
                scheduleDecorationRefresh()
            }
            scheduleFoldRefresh()
            gutter?.needsDisplay = true
            isApplyingEditorChange = false
            scheduleCaretUpdate()
        }

        private func nativeEditKind(
            range: NSRange,
            removedText: String,
            insertedText: String,
            beforeSelection: NSRange
        ) -> WorkspaceTextEditUndoController.NativeTextEditKind {
            if removedText.isEmpty,
               beforeSelection.length == 0,
               insertedText.count == 1,
               !insertedText.contains("\n"),
               !insertedText.contains("\r") {
                return .typing
            }
            if insertedText.isEmpty, !removedText.isEmpty, beforeSelection.length == 0 {
                return range.location < beforeSelection.location ? .backwardDelete : .forwardDelete
            }
            return .atomic
        }

        private func reconciledNativeEdit(
            previousSource: String,
            currentSource: String,
            beforeSelection: NSRange,
            generation: UInt64
        ) -> CapturedNativeEdit? {
            guard !previousSource.utf8.elementsEqual(currentSource.utf8) else { return nil }
            let previous = previousSource.unicodeScalars
            let current = currentSource.unicodeScalars
            var previousStart = previous.startIndex
            var currentStart = current.startIndex
            while previousStart != previous.endIndex, currentStart != current.endIndex,
                  previous[previousStart] == current[currentStart] {
                previous.formIndex(after: &previousStart)
                current.formIndex(after: &currentStart)
            }
            var previousEnd = previous.endIndex
            var currentEnd = current.endIndex
            while previousEnd != previousStart, currentEnd != currentStart {
                let previousLast = previous.index(before: previousEnd)
                let currentLast = current.index(before: currentEnd)
                guard previous[previousLast] == current[currentLast] else { break }
                previousEnd = previousLast
                currentEnd = currentLast
            }
            let range = NSRange(previousStart..<previousEnd, in: previousSource)
            guard range.location != NSNotFound else { return nil }
            return CapturedNativeEdit(
                range: range,
                removedText: String(previousSource[previousStart..<previousEnd]),
                insertedText: String(currentSource[currentStart..<currentEnd]),
                beforeSelection: beforeSelection,
                generation: generation
            )
        }

        private func reconcilePendingEdit(previousSource: String, currentSource: String) {
            // Only coalesced/IME edits need a snapshot comparison. Keep normal
            // keystrokes on the existing incremental path. Scalar boundaries
            // avoid splitting UTF-16 surrogate pairs in the resulting range.
            let previous = previousSource.unicodeScalars
            let current = currentSource.unicodeScalars
            var previousStart = previous.startIndex
            var currentStart = current.startIndex
            while previousStart != previous.endIndex, currentStart != current.endIndex,
                  previous[previousStart] == current[currentStart] {
                previous.formIndex(after: &previousStart)
                current.formIndex(after: &currentStart)
            }
            var previousEnd = previous.endIndex
            var currentEnd = current.endIndex
            while previousEnd != previousStart, currentEnd != currentStart {
                let previousLast = previous.index(before: previousEnd)
                let currentLast = current.index(before: currentEnd)
                guard previous[previousLast] == current[currentLast] else { break }
                previousEnd = previousLast
                currentEnd = currentLast
            }
            let range = NSRange(previousStart..<previousEnd, in: previousSource)
            let replacement = String(currentSource[currentStart..<currentEnd])
            pendingReplacedRange = range
            pendingReplacement = replacement
            pendingHighlightRange = NSRange(location: range.location, length: replacement.utf16.count)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            // Typing already refreshed caret chrome in textDidChange. A second
            // full pass here is what dropped the frame rate into the 30s.
            guard !isApplyingEditorChange else { return }
            if !isRestoringViewport, let document, let textView {
                let selection = textView.selectedRange()
                viewportStore.updateSelection(
                    selection,
                    for: document.id
                )
                if usesStableNativeUndo,
                   !isInsideNativeEditScope,
                   nativeCompositionState == nil {
                    if selectionProducedByNativeEdit == selection {
                        selectionProducedByNativeEdit = nil
                    } else {
                        selectionProducedByNativeEdit = nil
                        model?.services.workspaceTextEditUndoController.breakNativeEditCoalescing(
                            for: document
                        )
                    }
                }
            }
            (textView as? CodeTextView)?.handleSelectionDidChange()
            (textView as? CodeTextView)?.updateCaretDecorations()
            textView?.needsDisplay = true
            gutter?.needsDisplay = true
            scheduleCaretUpdate()
            scheduleDocumentHighlightRefresh()
        }

        fileprivate func applyEditorChromeIfNeeded(
            fontSize: CGFloat,
            fontFamily: String?,
            lineHeightMultiple: Double,
            fontLigatures: Bool,
            tabWidth: Int,
            softWrapEnabled: Bool,
            showFoldingOutline: Bool,
            languageProfileRevision: UInt64,
            incomingSoftWrapMetrics: MacIDEATextViewportLayout.TextWrapMetrics?,
            languageFeatures: LanguageServerFeatureSet,
            isReadOnly: Bool,
            isTransparent: Bool,
            palette: CodeEditorPalette,
            textView: NSTextView,
            gutter: LineNumberGutterView?
        ) -> Bool {
            var changed = false
            let typographyChanged = appliedFontSize != fontSize
                || appliedFontFamily != fontFamily
                || appliedLineHeightMultiple != lineHeightMultiple
                || appliedFontLigatures != fontLigatures
            if typographyChanged {
                let resolvedFont = MacIDEATheme.editorFont(size: fontSize, fontNameOverride: fontFamily)
                let resolvedParagraph = MacIDEATheme.editorParagraphStyle(lineHeightMultiple: CGFloat(lineHeightMultiple))
                let resolvedLigature = fontLigatures ? 1 : 0
                textView.font = resolvedFont
                textView.defaultParagraphStyle = resolvedParagraph
                var typing = textView.typingAttributes
                typing[.font] = resolvedFont
                typing[.paragraphStyle] = resolvedParagraph
                typing[.ligature] = resolvedLigature
                textView.typingAttributes = typing
                if let textStorage = textView.textStorage, textStorage.length > 0 {
                    textStorage.beginEditing()
                    textStorage.addAttributes(
                        [
                            .font: resolvedFont,
                            .paragraphStyle: resolvedParagraph,
                            .ligature: resolvedLigature
                        ],
                        range: NSRange(location: 0, length: textStorage.length)
                    )
                    textStorage.endEditing()
                }
                textView.layoutManager?.invalidateLayout(
                    forCharacterRange: NSRange(location: 0, length: textView.string.utf16.count),
                    actualCharacterRange: nil
                )
                gutter?.refreshLineNumberLayout()
                appliedFontSize = fontSize
                appliedFontFamily = fontFamily
                appliedLineHeightMultiple = lineHeightMultiple
                appliedFontLigatures = fontLigatures
                editorOverlayLayoutRevision &+= 1
                changed = true
            }
            if appliedShowFoldingOutline != showFoldingOutline {
                appliedShowFoldingOutline = showFoldingOutline
                if !showFoldingOutline, !collapsedFoldIDs.isEmpty {
                    collapsedFoldIDs.removeAll()
                    applyFoldState()
                }
                changed = true
            }
            if appliedLanguageProfileRevision != languageProfileRevision {
                appliedLanguageProfileRevision = languageProfileRevision
                resetHighlightCache()
                changed = true
            }
            if let codeTextView = textView as? CodeTextView {
                codeTextView.applyAppearance(palette, isTransparent: isTransparent)
                if appliedTabWidth != tabWidth {
                    codeTextView.indentationWidth = tabWidth
                    appliedTabWidth = tabWidth
                    changed = true
                }
                if applySoftWrapIfNeeded(
                    enabled: softWrapEnabled,
                    incomingMetrics: incomingSoftWrapMetrics
                ) { changed = true }
                if appliedLanguageFeatures != languageFeatures {
                    let featureTransition = EditorLanguageFeatureTransition(
                        previous: appliedLanguageFeatures,
                        current: languageFeatures
                    )
                    codeTextView.languageServerFeatures = languageFeatures
                    codeTextView.isLanguageNavigationEnabled = !languageFeatures.intersection([
                        .definition, .references, .implementation
                    ]).isEmpty
                    codeTextView.isLanguageIntelligenceEnabled = !languageFeatures.intersection([
                        .hover, .completion, .rename, .formatting, .codeActions, .signatureHelp
                    ]).isEmpty
                    let previousFeatures = appliedLanguageFeatures ?? []
                    appliedLanguageFeatures = languageFeatures
                    if featureTransition.refreshImplementationMarkers {
                        scheduleJavaNavigationMarkerRefresh()
                    } else if featureTransition.clearImplementationMarkers,
                              !implementationMarkers.isEmpty {
                        implementationMarkers = []
                        applyFoldState()
                    }
                    if !previousFeatures.contains(.inlayHints), languageFeatures.contains(.inlayHints) {
                        scheduleInlayHintRefresh()
                    } else if previousFeatures.contains(.inlayHints), !languageFeatures.contains(.inlayHints) {
                        cachedInlayHints = []
                        lastInlayHintLineRange = nil
                        inlayHintOverlay?.clear()
                    }
                    if !previousFeatures.contains(.documentSymbol), languageFeatures.contains(.documentSymbol) {
                        scheduleDocumentSymbolRefresh()
                    }
                    if !previousFeatures.contains(.semanticTokens), languageFeatures.contains(.semanticTokens) {
                        scheduleSemanticTokensRefresh()
                    } else if previousFeatures.contains(.semanticTokens), !languageFeatures.contains(.semanticTokens) {
                        cachedSemanticTokens = []
                    }
                    if !previousFeatures.contains(.documentHighlight), languageFeatures.contains(.documentHighlight) {
                        scheduleDocumentHighlightRefresh()
                    } else if previousFeatures.contains(.documentHighlight), !languageFeatures.contains(.documentHighlight) {
                        codeTextView.clearSemanticDocumentHighlights()
                    }
                    changed = true
                }
            }
            gutter?.applyAppearance(palette, isTransparent: isTransparent)
            if appliedReadOnly != isReadOnly {
                textView.isEditable = !isReadOnly
                textView.isSelectable = true
                appliedReadOnly = isReadOnly
                changed = true
            }
            return changed
        }

        @discardableResult
        func applySoftWrapIfNeeded(
            enabled: Bool,
            incomingMetrics: MacIDEATextViewportLayout.TextWrapMetrics? = nil
        ) -> Bool {
            guard let textView = textView as? CodeTextView else { return false }
            let metrics = incomingMetrics ?? textView.softWrapMetrics()
            let resolution = MacIDEATextViewportLayout.resolveSoftWrap(
                enabled: enabled,
                bufferedLineCount: textView.lineCount(),
                incomingLineCount: incomingMetrics?.lineCount,
                utf8ByteCount: metrics.utf8ByteCount,
                maxLineLength: metrics.maxLineLength
            )
            textView.isSoftWrapAvailable = resolution.isAvailable
            textView.isSoftWrapEnabled = resolution.isEffective
            if chrome === model?.editorChrome, model?.activeDocumentID == document?.id {
                chrome?.updateSoftWrapAvailability(resolution.isAvailable)
            }
            guard let scrollView = textView.enclosingScrollView else { return false }
            let width = scrollView.contentSize.width
            guard appliedSoftWrap != resolution.isEffective || appliedViewportWidth.map({ abs($0 - width) > 0.5 }) != false else {
                return false
            }
            appliedViewportWidth = width
            MacIDEATextViewportLayout.apply(to: textView, in: scrollView, softWrap: resolution.isEffective)
            appliedSoftWrap = resolution.isEffective
            gutter?.refreshLineNumberLayout()
            gutter?.needsDisplay = true
            editorOverlayLayoutRevision &+= 1
            return true
        }

        private func cancelSyntaxIndexing() {
            indexingTask?.cancel()
            indexingID = nil
            rebuildWhenIndexingStops = false
        }

        private func prepareSyntaxIndex(for storage: NSTextStorage, editedRange: NSRange?) {
            guard storage.length > SparseSyntaxIndex.stride, let document else {
                if sparseRules != nil { resetHighlightCache() }
                return
            }
            if sparseRules == nil { sparseRules = SparseSyntaxRules(fileName: fileName, fileExtension: fileExtension) }
            guard let rules = sparseRules else { return }
            let id = EditorSyntaxSnapshotID(documentID: document.id, bufferRevision: document.bufferRevision, textLength: storage.length)
            if let editedRange {
                cancelSyntaxIndexing()
                earliestSyntaxEdit = min(earliestSyntaxEdit ?? editedRange.location, editedRange.location)
                syntaxIndexID = nil
                // A delimiter edit can change the interpretation of every subsequent visible line.
                highlightedRanges.removeAll()
            }
            guard syntaxIndexID != id, indexingID != id else { return }
            if indexingTask != nil {
                cancelSyntaxIndexing()
                rebuildWhenIndexingStops = true
                return
            }
            if syntaxIndexID != nil { syntaxIndex = SparseSyntaxIndex() }
            let seed = syntaxIndex
            let edit = earliestSyntaxEdit
            let snapshot = storage.string
            indexingID = id
            indexingTask = Task.detached(priority: .utility) { [weak self] in
                var result = seed
                if let edit { result.invalidate(from: edit) }
                let completed: SparseSyntaxIndex?
                do {
                    try result.build(source: snapshot as NSString, rules: rules)
                    completed = result
                } catch {
                    completed = nil
                }
                // Resolve the weak reference after the main-actor hop. Optional
                // chaining on the awaited method would retain a closed editor
                // while the result waits in the main actor's delivery queue.
                await MainActor.run { [weak self] in
                    self?.finishSyntaxIndex(completed, id: id)
                }
            }
        }

        private func finishSyntaxIndex(_ result: SparseSyntaxIndex?, id: EditorSyntaxSnapshotID) {
            indexingTask = nil
            if let result, commitSyntaxIndex(result, id: id) { return }
            indexingID = nil
            // Serializing replacements keeps a burst of edits from retaining a
            // separate full snapshot or running a long-line scanner per keystroke.
            if rebuildWhenIndexingStops, isActiveInPane {
                rebuildWhenIndexingStops = false
                highlight()
            }
        }

        @discardableResult
        func commitSyntaxIndex(_ index: SparseSyntaxIndex, id: EditorSyntaxSnapshotID) -> Bool {
            guard !Task.isCancelled, indexingID == id,
                  let document, let storage = textView?.textStorage, isActiveInPane,
                  id == EditorSyntaxSnapshotID(documentID: document.id, bufferRevision: document.bufferRevision, textLength: storage.length)
            else { return false }
            syntaxIndex = index
            syntaxIndexID = id
            indexingID = nil
            earliestSyntaxEdit = nil
            rebuildWhenIndexingStops = false
            highlightedRanges.removeAll()
            highlight()
            return true
        }

        private func applyLexicalColors(to storage: NSTextStorage, font: NSFont, range: NSRange) {
            guard let rules = sparseRules else {
                SyntaxHighlighter.applyExact(to: storage, font: font, fileName: fileName, fileExtension: fileExtension, isDark: isDarkAppearance, range: range)
                return
            }
            let source = storage.mutableString
            SyntaxHighlighter.applyExact(to: storage, font: font, fileName: fileName, fileExtension: fileExtension,
                                         isDark: isDarkAppearance, range: range) { palette in
                let paint: (SyntaxHighlightingColorRole, NSRange) -> Void = { role, run in
                    storage.addAttribute(.foregroundColor, value: palette.color(for: role), range: run)
                }
                if self.syntaxIndexID != nil {
                    self.syntaxIndex.tokens(in: range, source: source, rules: rules, emit: paint)
                } else {
                    // A cold jump uses at most 64 KiB of UTF-16. The worker will
                    // replace provisional colors using exact multiline state.
                    let window = source.substring(with: range) as NSString
                    let reader = SyntaxUTF16Reader(window)
                    var offset = 0
                    var state: UInt32 = 0
                    while offset < window.length {
                        let line = window.lineRange(for: NSRange(location: offset, length: 0))
                        rules.scan(line, in: reader, state: &state) { role, subrange in
                            paint(role, NSRange(location: range.location + subrange.location, length: subrange.length))
                        }
                        offset = NSMaxRange(line)
                    }
                }
            }
        }

        private func highlightRange(_ range: NSRange, source: NSString, limit: NSRange) -> NSRange {
            guard sparseRules != nil else {
                return SyntaxHighlighter.targetRange(for: range, in: source, limit: limit)
            }
            // Indexed tokens already encode their context. Scrolling a long
            // line must not run the legacy line-expansion scan before lookup.
            let clipped = NSIntersectionRange(range, limit)
            guard syntaxIndexID == nil else { return clipped }
            return NSRange(location: clipped.location, length: min(clipped.length, SparseSyntaxIndex.firstFrameLimit))
        }

        func highlight(in editedRange: NSRange? = nil, replacedLength: Int? = nil) {
            guard isActiveInPane, let textView, let textStorage = textView.textStorage else { return }
            prepareSyntaxIndex(for: textStorage, editedRange: editedRange)
            let fullRange = NSRange(location: 0, length: textStorage.length)
            let font = textView.font ?? MacIDEATheme.editorFont(size: 13)
            if let editedRange {
                highlightedRanges.applyEdit(
                    replacedRange: NSRange(
                        location: editedRange.location,
                        length: replacedLength ?? editedRange.length
                    ),
                    replacementLength: editedRange.length
                )
                let source = textStorage.mutableString
                let target = highlightRange(editedRange, source: source, limit: fullRange)
                // If an edit ends inside a capped oversized line (target stopped before newline)
                // or could affect downstream multiline comment state, invalidate any cached
                // coverage past `targetEnd` in O(cached ranges) without scanning `source`.
                let targetEnd = NSMaxRange(target)
                if targetEnd < source.length,
                   let maxCachedEnd = highlightedRanges.ranges.last.map(NSMaxRange),
                   maxCachedEnd > targetEnd {
                    let endedAtNewline = targetEnd > 0
                        && (source.character(at: targetEnd - 1) == 10 || source.character(at: targetEnd - 1) == 13)
                    if !endedAtNewline {
                        highlightedRanges.invalidate(NSRange(location: targetEnd, length: maxCachedEnd - targetEnd))
                    }
                }
                applyLexicalColors(to: textStorage, font: font, range: target)
                highlightedRanges.insert(target)
                return
            }
            let source = textStorage.mutableString
            let codeTextView = textView as? CodeTextView
            let visibleSpans: [NSRange]
            if let codeTextView,
               let currentVisible = codeTextView.visibleCharacterRange() {
                visibleSpans = codeTextView.subtractCollapsedRanges(from: currentVisible)
            } else {
                let anchor = textView.selectedRange().location
                let start = max(0, min(anchor, textStorage.length) - 4_096)
                let length = min(textStorage.length - start, 12_288)
                visibleSpans = length > 0 ? [NSRange(location: start, length: length)] : []
            }
            for span in visibleSpans where span.length > 0 {
                let bounded = highlightRange(span, source: source, limit: fullRange)
                let targetSpans = codeTextView?.subtractCollapsedRanges(from: bounded) ?? [bounded]
                for target in targetSpans where target.length > 0 {
                    for range in highlightedRanges.uncoveredRanges(in: target) {
                        applyLexicalColors(to: textStorage, font: font, range: range)
                        highlightedRanges.insert(range)
                        if !cachedSemanticTokens.isEmpty, let codeTextView, range.length > 0 {
                            let startLine = codeTextView.lineNumber(at: range.location, in: source)
                            let endOffset = min(source.length, max(range.location, NSMaxRange(range) - 1))
                            let endLine = codeTextView.lineNumber(at: endOffset, in: source)
                            reapplyCachedSemanticTokens(in: startLine...max(startLine, endLine))
                        }
                    }
                }
            }
        }

        func resetHighlightCache() {
            cancelSyntaxIndexing()
            earliestSyntaxEdit = nil
            sparseRules = nil
            syntaxIndex = SparseSyntaxIndex()
            syntaxIndexID = nil
            highlightedRanges.removeAll()
        }

        func primeJavaImportFold(_ region: JavaFoldRegion) {
            guard fileExtension.lowercased() == "java",
                  model?.settings.editorShowFoldingOutline ?? true,
                  model?.settings.editorFoldImportsByDefault ?? true else { return }
            foldRegions = [region]
            collapsedFoldIDs = [region.id]
            applyFoldState()
        }

        private func defaultCollapsedFoldIDs(for regions: [JavaFoldRegion]) -> Set<String> {
            guard let settings = model?.settings, settings.editorShowFoldingOutline else {
                return []
            }
            var ids: Set<String> = []
            for region in regions {
                switch region.kind {
                case .imports where settings.editorFoldImportsByDefault:
                    ids.insert(region.id)
                case .comment where settings.editorFoldCommentsByDefault:
                    ids.insert(region.id)
                case .method where settings.editorFoldMethodsByDefault:
                    ids.insert(region.id)
                default:
                    break
                }
            }
            return ids
        }

        func scheduleFoldRefresh(useDefaultImportFold: Bool = false) {
            foldRefreshTask?.cancel()
            if document?.documentTier.isLargeFileMode == true {
                clearJavaStructure()
                return
            }
            let ext = fileExtension.lowercased()
            if ext == "java" {
                scheduleJavaNavigationMarkerRefresh()
                foldRefreshTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled,
                          let self,
                          let document = self.document,
                          let textView = self.textView as? CodeTextView else { return }
                    guard self.fileExtension.lowercased() == "java", let model = self.model else {
                        self.clearJavaStructure()
                        return
                    }
                    let documentID = document.id
                    let expectedRevision = self.textRevision
                    let source = textView.string
                    let structure = await model.javaStructure(source: source)
                    guard !Task.isCancelled,
                          self.document?.id == documentID,
                          self.textView != nil,
                          self.textRevision == expectedRevision else { return }
                    self.applyJavaStructure(structure, useDefaultImportFold: useDefaultImportFold)
                }
                return
            }

            javaMarkerRefreshTask?.cancel()
            guard RustEditorLanguageSupport.supportsFolds(fileName) else {
                clearJavaStructure()
                return
            }
            implementationMarkers = []
            foldRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled,
                      let self,
                      let document = self.document,
                      let textView = self.textView as? CodeTextView,
                      let model = self.model else { return }
                let documentID = document.id
                let expectedRevision = self.textRevision
                let source = textView.string
                let path = document.url.lastPathComponent
                let regions = await model.editorFoldRegions(path: path, source: source)
                guard !Task.isCancelled,
                      self.document?.id == documentID,
                      self.textView != nil,
                      self.textRevision == expectedRevision else { return }
                self.foldRegions = regions
                if !self.collapsedFoldIDs.isEmpty {
                    let availableIDs = Set(regions.map(\.id))
                    self.collapsedFoldIDs.formIntersection(availableIDs)
                }
                if useDefaultImportFold {
                    self.collapsedFoldIDs.formUnion(self.defaultCollapsedFoldIDs(for: regions))
                }
                self.applyFoldState()
            }
        }

        private func scheduleJavaNavigationMarkerRefresh() {
            javaMarkerRefreshTask?.cancel()
            javaMarkerRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled,
                      let self,
                      let document = self.document,
                      self.textView is CodeTextView,
                      self.fileExtension.lowercased() == "java",
                      let model = self.model else { return }
                let documentID = document.id
                let expectedRevision = self.textRevision
                let markers = await model.javaNavigationMarkers(for: document)
                guard !Task.isCancelled,
                      self.document?.id == documentID,
                      self.textView != nil,
                      self.textRevision == expectedRevision else { return }
                self.implementationMarkers = markers
                self.applyFoldState()
            }
        }

        func scheduleDecorationRefresh() {
            decorationRefreshTask?.cancel()
            decorationRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, let textView = self.textView as? CodeTextView else { return }
                if self.lastFindVisible, !self.lastFindQuery.isEmpty {
                    textView.updateFindMatches(query: self.lastFindQuery, options: self.lastFindOptions)
                } else {
                    textView.updateEditorDecorations()
                }
            }
        }

        func scheduleDocumentChange(_ document: EditorDocument) {
            customFoldRegions.removeAll()
            selectionExpansionHistory.removeAll()
            documentChangeTask?.cancel()
            documentChangeTask = Task { @MainActor [weak self, weak document] in
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let document else { return }
                self?.model?.documentDidChange(document)
                self?.model?.refreshStructuredDiagnostics(for: document)
            }
        }

        func invalidateSemanticIntelligence() {
            cachedInlayHints = []
            lastInlayHintLineRange = nil
            cachedSemanticTokens = []
            inlayHintOverlay?.clear()
            (textView as? CodeTextView)?.clearSemanticDocumentHighlights()
        }

        func reapplyCachedSemanticTokens(in lineRange: ClosedRange<Int>? = nil) {
            guard !cachedSemanticTokens.isEmpty,
                  let codeTextView = textView as? CodeTextView,
                  let textStorage = codeTextView.textStorage else { return }
            SyntaxHighlighter.applyLspSemanticTokens(
                cachedSemanticTokens,
                to: textStorage,
                lineOffset: { codeTextView.characterOffset(forLine: $0, in: codeTextView.string as NSString) },
                fileName: fileName,
                fileExtension: fileExtension,
                isDark: isDarkAppearance,
                lineRange: lineRange
            )
        }

        private func scheduleViewportInlayHintRefreshIfNeeded() {
            guard let model,
                  model.settings.showInlayHints,
                  let codeTextView = textView as? CodeTextView,
                  codeTextView.languageServerFeatures.contains(.inlayHints),
                  let visible = codeTextView.visibleCharacterRange() else { return }
            let source = codeTextView.string as NSString
            let visibleStart = codeTextView.lineNumber(at: visible.location, in: source)
            let visibleEnd = codeTextView.lineNumber(at: min(source.length, NSMaxRange(visible)), in: source)
            if let covered = lastInlayHintLineRange,
               visibleStart >= covered.lowerBound,
               visibleEnd <= covered.upperBound {
                return
            }
            scheduleInlayHintRefresh()
        }

        func scheduleInlayHintRefresh() {
            inlayHintRefreshTask?.cancel()
            guard let model, model.settings.showInlayHints,
                  document?.documentTier.isLargeFileMode != true else {
                cachedInlayHints = []
                lastInlayHintLineRange = nil
                inlayHintOverlay?.clear()
                return
            }
            inlayHintRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled,
                      let self,
                      let model = self.model,
                      model.settings.showInlayHints,
                      let document = self.document,
                      let codeTextView = self.textView as? CodeTextView,
                      codeTextView.languageServerFeatures.contains(.inlayHints) else { return }
                let expectedDocumentID = document.id
                let expectedRevision = self.textRevision
                let source = codeTextView.string as NSString
                let visible = codeTextView.visibleCharacterRange()
                    ?? NSRange(location: 0, length: min(8_192, source.length))
                let lastLine = codeTextView.lineNumber(at: source.length, in: source)
                let lastLineStart = source.length > 0
                    ? source.lineRange(for: NSRange(location: source.length, length: 0)).location
                    : 0
                let lastLineEndColumn = max(0, source.length - lastLineStart)
                let startLine = max(0, min(lastLine, codeTextView.lineNumber(at: visible.location, in: source) - 20))
                let endLocation = min(source.length, NSMaxRange(visible))
                let paddedEndLine = codeTextView.lineNumber(at: endLocation, in: source) + 40
                let endLine = min(lastLine, max(startLine, paddedEndLine))
                let endColumn = (endLine == lastLine) ? lastLineEndColumn : 0
                let fetchedRange = startLine...max(startLine, endLine)
                let range = LanguageServerRange(
                    start: LanguageServerPosition(line: startLine, utf16Column: 0),
                    end: LanguageServerPosition(line: endLine, utf16Column: endColumn)
                )
                model.requestLanguageInlayHints(for: document, range: range) { [weak self] hints in
                    guard let self,
                          self.document?.id == expectedDocumentID,
                          self.textView != nil,
                          self.textRevision == expectedRevision,
                          self.model?.settings.showInlayHints == true else { return }
                    self.lastInlayHintLineRange = fetchedRange
                    self.cachedInlayHints = hints
                    self.renderInlayHintsOverlay()
                }
            }
        }

        private func renderInlayHintsOverlay() {
            guard let model, model.settings.showInlayHints, !cachedInlayHints.isEmpty else {
                inlayHintOverlay?.clear()
                return
            }
            let visibleHints: [LanguageServerInlayHint]
            if foldVisibilitySnapshot.mergedHiddenLineRanges.isEmpty {
                visibleHints = cachedInlayHints
            } else {
                visibleHints = cachedInlayHints.filter { !foldVisibilitySnapshot.isLineHidden($0.position.line) }
            }
            inlayHintOverlay?.update(
                hints: visibleHints,
                collapsedLineSet: [],
                isDark: isDarkAppearance
            )
        }

        func scheduleDocumentHighlightRefresh() {
            documentHighlightRefreshTask?.cancel()
            documentHighlightRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled,
                      let self,
                      let model = self.model,
                      let document = self.document,
                      let codeTextView = self.textView as? CodeTextView,
                      !codeTextView.hasMarkedText(),
                      codeTextView.languageServerFeatures.contains(.documentHighlight) else { return }
                let selection = codeTextView.selectedRange()
                let expectedDocumentID = document.id
                let expectedLength = (codeTextView.string as NSString).length
                let pos = codeTextView.currentLanguageServerPosition(at: selection.location)
                model.requestLanguageDocumentHighlight(
                    for: document,
                    line: pos.line,
                    utf16Column: pos.utf16Column
                ) { [weak self] highlights in
                    guard let self,
                          self.document?.id == expectedDocumentID,
                          let codeTextView = self.textView as? CodeTextView,
                          codeTextView.selectedRange() == selection,
                          (codeTextView.string as NSString).length == expectedLength else { return }
                    codeTextView.updateSemanticDocumentHighlights(
                        highlights,
                        expectedTextLength: expectedLength
                    )
                }
            }
        }

        func scheduleDocumentSymbolRefresh() {
            documentSymbolRefreshTask?.cancel()
            guard document?.documentTier.isLargeFileMode != true else { return }
            documentSymbolRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled,
                      let self,
                      let model = self.model,
                      let document = self.document,
                      model.activeDocumentID == document.id else { return }
                model.refreshDocumentSymbols(for: document)
            }
        }

        func scheduleSemanticTokensRefresh() {
            semanticTokensRefreshTask?.cancel()
            guard document?.documentTier.isLargeFileMode != true else { return }
            semanticTokensRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled,
                      let self,
                      let model = self.model,
                      let document = self.document,
                      let codeTextView = self.textView as? CodeTextView,
                      codeTextView.languageServerFeatures.contains(.semanticTokens) else { return }
                let expectedDocumentID = document.id
                let expectedRevision = self.textRevision
                model.requestLanguageSemanticTokens(for: document) { [weak self] tokens in
                    guard let self,
                          self.document?.id == expectedDocumentID,
                          self.textView != nil,
                          self.textRevision == expectedRevision else { return }
                    self.cachedSemanticTokens = tokens
                    self.reapplyCachedSemanticTokens()
                }
            }
        }

        private func applyJavaStructure(
            _ structure: JavaStructureResult?,
            useDefaultImportFold: Bool
        ) {
            guard let structure else {
                clearJavaStructure()
                return
            }
            foldRegions = structure.foldRegions
            let availableIDs = Set(foldRegions.map(\.id))
            collapsedFoldIDs.formIntersection(availableIDs)
            if useDefaultImportFold {
                collapsedFoldIDs.formUnion(defaultCollapsedFoldIDs(for: foldRegions))
            }
            if let textStorage = textView?.textStorage {
                SyntaxHighlighter.applyJavaSemanticHighlights(
                    structure.syntaxHighlights,
                    to: textStorage,
                    isDark: isDarkAppearance
                )
            }
            applyFoldState()
        }

        private func clearJavaStructure() {
            if !foldRegions.isEmpty || !collapsedFoldIDs.isEmpty || !implementationMarkers.isEmpty {
                foldRegions = []
                collapsedFoldIDs = []
                implementationMarkers = []
                applyFoldState()
            }
        }

        func toggleFold(_ region: JavaFoldRegion) {
            let didCollapse: Bool
            if collapsedFoldIDs.contains(region.id) {
                collapsedFoldIDs.remove(region.id)
                didCollapse = false
            } else {
                collapsedFoldIDs.insert(region.id)
                didCollapse = true
            }
            applyFoldState()
            if didCollapse {
                relocateCaretOutOfCollapsedFolds()
            }
        }

        private func relocateCaretOutOfCollapsedFolds() {
            guard let codeTextView = textView as? CodeTextView else { return }
            let caretLine = currentEditorZeroBasedLine()
            guard foldVisibilitySnapshot.isLineHidden(caretLine),
                  let enclosing = foldVisibilitySnapshot.enclosingVisibleCollapsedRegion(hidingLine: caretLine) else {
                return
            }
            let source = codeTextView.string as NSString
            let lineRange = codeTextView.lineRange(forLine: enclosing.startLine, in: source)
            guard lineRange.location >= 0, lineRange.location <= source.length else { return }
            var lineEnd = min(NSMaxRange(lineRange), source.length)
            while lineEnd > lineRange.location,
                  [10, 13].contains(source.character(at: lineEnd - 1)) {
                lineEnd -= 1
            }
            codeTextView.setSelectedRange(NSRange(location: lineEnd, length: 0))
            codeTextView.scrollRangeToVisible(NSRange(location: lineEnd, length: 0))
        }

        func performFoldCommand(_ kind: EditorFoldCommandKind) {
            switch kind {
            case .extendSelection:
                performExtendSelection()
                return
            case .shrinkSelection:
                performShrinkSelection()
                return
            case .jumpToMatchingDelimiter:
                performJumpToMatchingDelimiter()
                return
            case .foldSelection:
                performFoldSelection()
                return
            default:
                break
            }
            guard appliedShowFoldingOutline else {
                if kind == .expandAll, !collapsedFoldIDs.isEmpty {
                    collapsedFoldIDs.removeAll()
                    applyFoldState()
                }
                return
            }
            guard !foldRegions.isEmpty else { return }
            switch kind {
            case .expandAll:
                guard !collapsedFoldIDs.isEmpty else { return }
                collapsedFoldIDs.removeAll()
                applyFoldState()
            case .collapseAll:
                let allIDs = Set(foldRegions.map(\.id))
                guard collapsedFoldIDs != allIDs else { return }
                collapsedFoldIDs = allIDs
                applyFoldState()
                relocateCaretOutOfCollapsedFolds()
            case .toggleCurrent, .expandCurrent, .collapseCurrent,
                 .expandRecursively, .collapseRecursively:
                let currentLine = currentEditorZeroBasedLine()
                // Prefer the narrowest region covering the caret line.
                let target = foldRegions
                    .filter { $0.startLine <= currentLine && currentLine <= $0.endLine }
                    .min { ($0.endLine - $0.startLine) < ($1.endLine - $1.startLine) }
                guard let target else { return }
                switch kind {
                case .toggleCurrent:
                    toggleFold(target)
                case .expandCurrent:
                    if collapsedFoldIDs.remove(target.id) != nil {
                        applyFoldState()
                    }
                case .collapseCurrent:
                    if collapsedFoldIDs.insert(target.id).inserted {
                        applyFoldState()
                        relocateCaretOutOfCollapsedFolds()
                    }
                case .expandRecursively:
                    let nestedIDs = foldRegions
                        .filter { $0.startLine >= target.startLine && $0.endLine <= target.endLine }
                        .map(\.id)
                    let before = collapsedFoldIDs
                    for id in nestedIDs { collapsedFoldIDs.remove(id) }
                    if collapsedFoldIDs != before { applyFoldState() }
                case .collapseRecursively:
                    let nestedIDs = foldRegions
                        .filter { $0.startLine >= target.startLine && $0.endLine <= target.endLine }
                        .map(\.id)
                    let before = collapsedFoldIDs
                    for id in nestedIDs { collapsedFoldIDs.insert(id) }
                    if collapsedFoldIDs != before {
                        applyFoldState()
                        relocateCaretOutOfCollapsedFolds()
                    }
                default:
                    break
                }
            case .foldSelection, .extendSelection, .shrinkSelection, .jumpToMatchingDelimiter:
                break
            }
        }

        private func performFoldSelection() {
            guard let codeTextView = textView as? CodeTextView else { return }
            let selection = codeTextView.selectedRange()
            guard selection.length > 0 else {
                performFoldCommand(.toggleCurrent)
                return
            }
            let source = codeTextView.string as NSString
            let startLine = codeTextView.lineNumber(at: selection.location, in: source)
            let endOffset = max(selection.location, NSMaxRange(selection) - 1)
            let endLine = codeTextView.lineNumber(at: endOffset, in: source)
            guard endLine > startLine else {
                performFoldCommand(.toggleCurrent)
                return
            }
            if let existing = foldRegions.first(where: { $0.startLine == startLine && $0.endLine == endLine }) {
                toggleFold(existing)
                return
            }
            let firstLineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
            let lastLineOffset = codeTextView.characterOffset(forLine: endLine, in: source)
            let lastLineRange = source.lineRange(for: NSRange(location: min(lastLineOffset, source.length), length: 0))
            let hiddenStart = NSMaxRange(firstLineRange)
            let hiddenEnd = NSMaxRange(lastLineRange)
            guard hiddenEnd > hiddenStart, hiddenEnd <= source.length else { return }
            let region = JavaFoldRegion(
                kind: .block,
                startLine: startLine,
                endLine: endLine,
                hiddenRange: NSRange(location: hiddenStart, length: hiddenEnd - hiddenStart),
                summary: "… \(endLine - startLine + 1) lines"
            )
            customFoldRegions.removeAll { $0.id == region.id }
            customFoldRegions.append(region)
            if !foldRegions.contains(where: { $0.id == region.id }) {
                foldRegions.append(region)
            }
            collapsedFoldIDs.insert(region.id)
            applyFoldState()
        }

        private func performExtendSelection() {
            guard let codeTextView = textView as? CodeTextView,
                  let document, let model else { return }
            let source = codeTextView.string as NSString
            let current = codeTextView.selectedRange()
            if selectionExpansionHistory.last != current {
                selectionExpansionHistory.append(current)
                if selectionExpansionHistory.count > 64 {
                    selectionExpansionHistory.removeFirst(selectionExpansionHistory.count - 64)
                }
            }
            if model.isStructuredDataDocument(document.url), source.length <= 2_000_000 {
                let pos = codeTextView.currentLanguageServerPosition(at: current.location)
                let path = document.url.path
                let text = codeTextView.string
                let expectedDocID = document.id
                let expectedLen = source.length
                Task { @MainActor [weak self] in
                    let payload = await model.inspectStructuredData(
                        path: path,
                        source: text,
                        line: pos.line,
                        utf16Column: pos.utf16Column,
                        includeOutline: false
                    )
                    guard let self,
                          self.document?.id == expectedDocID,
                          let tv = self.textView as? CodeTextView,
                          (tv.string as NSString).length == expectedLen,
                          tv.selectedRange() == current else { return }
                    if let stack = payload?.selectionStack {
                        for range in stack {
                            let nsRange = NSRange(location: range.start, length: max(0, range.length))
                            if NSMaxRange(nsRange) <= expectedLen,
                               nsRange.location <= current.location,
                               NSMaxRange(nsRange) >= NSMaxRange(current),
                               nsRange.length > current.length {
                                tv.setSelectedRange(nsRange)
                                tv.scrollRangeToVisible(nsRange)
                                return
                            }
                        }
                    }
                    self.applyFallbackExtendSelection(in: tv, from: current)
                }
                return
            }
            applyFallbackExtendSelection(in: codeTextView, from: current)
        }

        private func applyFallbackExtendSelection(in codeTextView: CodeTextView, from current: NSRange) {
            let source = codeTextView.string as NSString
            guard source.length > 0 else { return }
            let safeLocation = min(current.location, source.length)
            // 1. Word range
            if current.length == 0 {
                let wordRange = codeTextView.selectionRange(forProposedRange: current, granularity: .selectByWord)
                if wordRange.length > 0 {
                    codeTextView.setSelectedRange(wordRange)
                    return
                }
            }
            // 2. Enclosing line content (without trailing newline)
            let lineRange = source.lineRange(for: current)
            var trimmedEnd = NSMaxRange(lineRange)
            while trimmedEnd > lineRange.location,
                  [10, 13].contains(source.character(at: trimmedEnd - 1)) {
                trimmedEnd -= 1
            }
            let contentLineRange = NSRange(location: lineRange.location, length: max(0, trimmedEnd - lineRange.location))
            if contentLineRange.length > current.length,
               contentLineRange.location <= current.location,
               NSMaxRange(contentLineRange) >= NSMaxRange(current) {
                codeTextView.setSelectedRange(contentLineRange)
                return
            }
            // 3. Narrowest enclosing fold region
            let startLine = codeTextView.lineNumber(at: safeLocation, in: source)
            let endLine = codeTextView.lineNumber(at: max(safeLocation, NSMaxRange(current) - 1), in: source)
            let enclosingFolds = foldRegions
                .filter { $0.startLine <= startLine && $0.endLine >= endLine }
                .sorted { ($0.endLine - $0.startLine) < ($1.endLine - $1.startLine) }
            for fold in enclosingFolds {
                let startOff = codeTextView.characterOffset(forLine: fold.startLine, in: source)
                let endOff = codeTextView.characterOffset(forLine: fold.endLine, in: source)
                let endLineRange = source.lineRange(for: NSRange(location: min(endOff, source.length), length: 0))
                let foldRange = NSRange(location: startOff, length: max(0, NSMaxRange(endLineRange) - startOff))
                if foldRange.length > current.length,
                   foldRange.location <= current.location,
                   NSMaxRange(foldRange) >= NSMaxRange(current) {
                    codeTextView.setSelectedRange(foldRange)
                    return
                }
            }
            // 4. Full document
            let fullRange = NSRange(location: 0, length: source.length)
            if fullRange.length > current.length {
                codeTextView.setSelectedRange(fullRange)
            }
        }

        private func performShrinkSelection() {
            guard let codeTextView = textView as? CodeTextView else { return }
            let sourceLength = (codeTextView.string as NSString).length
            let current = codeTextView.selectedRange()
            while let previous = selectionExpansionHistory.popLast() {
                if previous != current, NSMaxRange(previous) <= sourceLength {
                    codeTextView.setSelectedRange(previous)
                    codeTextView.scrollRangeToVisible(previous)
                    return
                }
            }
        }

        private func performJumpToMatchingDelimiter() {
            guard let codeTextView = textView as? CodeTextView,
                  let document, let model else { return }
            let source = codeTextView.string as NSString
            let caret = min(codeTextView.selectedRange().location, source.length)
            if model.structuredDataFormatKind(for: document.url) == "xml", source.length <= 2_000_000 {
                let pos = codeTextView.currentLanguageServerPosition(at: caret)
                let path = document.url.path
                let text = codeTextView.string
                let expectedDocID = document.id
                let expectedLen = source.length
                Task { @MainActor [weak self] in
                    let payload = await model.inspectStructuredData(
                        path: path,
                        source: text,
                        line: pos.line,
                        utf16Column: pos.utf16Column,
                        includeOutline: false
                    )
                    guard let self,
                          self.document?.id == expectedDocID,
                          let tv = self.textView as? CodeTextView,
                          (tv.string as NSString).length == expectedLen else { return }
                    if let matching = payload?.matchingTagRange,
                       matching.start >= 0, matching.start <= expectedLen {
                        let target = NSRange(location: matching.start, length: 0)
                        tv.setSelectedRange(target)
                        tv.scrollRangeToVisible(target)
                        return
                    }
                    if let targetOffset = tv.matchingBracketTarget(at: caret) {
                        let target = NSRange(location: targetOffset, length: 0)
                        tv.setSelectedRange(target)
                        tv.scrollRangeToVisible(target)
                    }
                }
                return
            }
            if let targetOffset = codeTextView.matchingBracketTarget(at: caret) {
                let target = NSRange(location: targetOffset, length: 0)
                codeTextView.setSelectedRange(target)
                codeTextView.scrollRangeToVisible(target)
            }
        }

        private func currentEditorZeroBasedLine() -> Int {
            guard let textView = textView as? CodeTextView else { return 0 }
            let location = textView.selectedRange().location
            return textView.lineNumber(at: location, in: textView.string as NSString)
        }

        private func applyFoldState() {
            guard let document else { return }
            let previousCollapsedRanges = foldVisibilitySnapshot.mergedCollapsedCharRanges
            let snapshot: FoldVisibilitySnapshot
            if let codeTextView = textView as? CodeTextView {
                codeTextView.syncLineIndexIfNeeded()
                snapshot = FoldVisibilitySnapshot.build(
                    regions: foldRegions,
                    collapsedIDs: collapsedFoldIDs,
                    lineIndex: codeTextView.currentLineIndex
                )
            } else {
                snapshot = FoldVisibilitySnapshot.build(
                    regions: foldRegions,
                    collapsedIDs: collapsedFoldIDs,
                    lineIndex: TextLineIndex(source: (textView?.string ?? "") as NSString)
                )
            }
            foldVisibilitySnapshot = snapshot
            foldStateRevision &+= 1
            (textView as? CodeTextView)?.updateFolds(
                regions: foldRegions,
                collapsedIDs: collapsedFoldIDs,
                snapshot: snapshot,
                onToggle: { [weak self] region in self?.toggleFold(region) }
            )
            gutter?.updateFoldRegions(
                foldRegions,
                collapsedIDs: collapsedFoldIDs,
                snapshot: snapshot,
                onToggle: { [weak self] region in self?.toggleFold(region) }
            )
            gutter?.updateImplementationMarkers(implementationMarkers) { [weak model, weak document] marker in
                guard let document else { return }
                model?.resolveJavaNavigation(marker, in: document.url)
            }
            refreshRunnableMarkersIfNeeded()
            refreshColorSwatchesIfNeeded()
            scheduleWebPreviewLiveReloadIfNeeded()
            scheduleEditorOverlayRelayout()
            if previousCollapsedRanges != snapshot.mergedCollapsedCharRanges {
                scheduleVisibleRangeHighlight()
            }
        }

        private func scheduleWebPreviewLiveReloadIfNeeded() {
            guard let model,
                  let document,
                  model.activeWebPreviewEndpoint != nil,
                  WebLanguageScope.triggersLiveReload(document.url) else {
                return
            }
            // Delegates to AppModel's single coalesced live-reload scheduler so edits
            // never broadcast duplicate SSE reloads alongside `HTMLPreviewContent`.
            model.scheduleWebPreviewLiveReload(for: document.url)
        }

        func refreshColorSwatchesIfNeeded() {
            guard let document else { return }
            if document.documentTier.isLargeFileMode {
                colorSwatchRefreshTask?.cancel()
                colorSwatchRefreshTask = nil
                lastColorSwatchRevision = nil
                lastColorSwatchURL = nil
                lastColorSwatchEnabled = nil
                gutter?.updateColorSwatches([:], onSelect: { _, _ in })
                return
            }
            let url = document.url.standardizedFileURL
            let enabled = (model?.isCSSColorSwatchEnabled ?? false)
                && (model?.settings.editorShowColorSwatchesInGutter ?? true)
                && WebLanguageScope.isColorSwatchEligible(document.url)
            guard lastColorSwatchRevision != textRevision
                || lastColorSwatchURL != url
                || lastColorSwatchEnabled != enabled else { return }
            lastColorSwatchRevision = textRevision
            lastColorSwatchURL = url
            lastColorSwatchEnabled = enabled
            colorSwatchRefreshTask?.cancel()
            colorSwatchRefreshTask = nil
            guard enabled else {
                gutter?.updateColorSwatches([:], onSelect: { _, _ in })
                return
            }
            let text = textView?.string ?? ""
            let documentURL = document.url
            let expectedDocumentID = document.id
            let expectedRevision = textRevision
            colorSwatchRefreshTask = Task { @MainActor [weak self] in
                let swatches = await Task.detached(priority: .utility) {
                    EditorColorSwatchDiscovery.discover(in: text, url: documentURL)
                }.value
                guard !Task.isCancelled,
                      let self,
                      let document = self.document,
                      document.id == expectedDocumentID,
                      self.textRevision == expectedRevision,
                      document.url.standardizedFileURL == url else { return }
                self.gutter?.updateColorSwatches(swatches) { [weak self] swatch, rect in
                    guard let self,
                          let gutter = self.gutter,
                          let codeTextView = self.textView as? CodeTextView else { return }
                    self.colorSwatchPicker.present(
                        swatch: swatch,
                        relativeTo: rect,
                        of: gutter,
                        textView: codeTextView
                    )
                }
            }
        }

        private func isRunnableLanguageEnabled(for url: URL) -> Bool {
            guard let languageID = DocumentRunnableDiscovery.languageID(for: url) else { return true }
            return model?.isLanguageSupportEnabled(languageID: languageID) ?? true
        }

        func refreshRunnableMarkersIfNeeded() {
            guard let document else { return }
            if document.documentTier.isLargeFileMode {
                runnableRefreshTask?.cancel()
                runnableRefreshTask = nil
                lastRunnableRevision = nil
                lastRunnableURL = nil
                lastRunnableLanguageEnabled = nil
                gutter?.updateRunnableMarkers([], onRun: { _ in }, onDebug: { _ in }, onModify: { _ in })
                return
            }
            let url = document.url.standardizedFileURL
            let languageID = DocumentRunnableDiscovery.languageID(for: document.url)
            let languageEnabled = languageID.map { model?.isLanguageSupportEnabled(languageID: $0) ?? true } ?? false
            guard lastRunnableRevision != textRevision
                || lastRunnableURL != url
                || lastRunnableLanguageEnabled != languageEnabled else { return }
            lastRunnableRevision = textRevision
            lastRunnableURL = url
            lastRunnableLanguageEnabled = languageEnabled
            runnableRefreshTask?.cancel()
            runnableRefreshTask = nil
            guard languageID != nil, languageEnabled else {
                gutter?.updateRunnableMarkers([], onRun: { _ in }, onDebug: { _ in }, onModify: { _ in })
                return
            }
            let text = textView?.string ?? ""
            let documentURL = document.url
            let expectedDocumentID = document.id
            let expectedRevision = textRevision
            runnableRefreshTask = Task { @MainActor [weak self] in
                let runnableMarkers = await Task.detached(priority: .userInitiated) {
                    DocumentRunnableDiscovery.discover(in: text, url: documentURL)
                }.value
                guard !Task.isCancelled,
                      let self,
                      let document = self.document,
                      document.id == expectedDocumentID,
                      self.textRevision == expectedRevision,
                      document.url.standardizedFileURL == url else { return }
                self.gutter?.updateRunnableMarkers(
                    runnableMarkers,
                    onRun: { [weak model = self.model, weak document] runnable in
                        guard let model, let document else { return }
                        model.runDocumentRunnable(runnable, in: document.url, debug: false)
                    },
                    onDebug: { [weak model = self.model, weak document] runnable in
                        guard let model, let document else { return }
                        model.runDocumentRunnable(runnable, in: document.url, debug: true)
                    },
                    onModify: { [weak model = self.model, weak document] runnable in
                        guard let model, let document else { return }
                        model.modifyDocumentRunnable(runnable, in: document.url)
                    }
                )
            }
        }

        func updateCodeVisionAndBlame() {
            guard let document, let model else { return }
            let url = document.url.standardizedFileURL
            let hints = model.settings.showCodeVision ? model.javaCodeVisionHints[url] ?? [] : []
            let overlayLayoutChanged = appliedEditorOverlayLayoutRevision != editorOverlayLayoutRevision
            // Use O(1) revision counters instead of hashing strings or fold-ID sets.
            let inputKey = CodeVisionInputKey(
                textHash: Int(truncatingIfNeeded: textRevision),
                hintCount: hints.count,
                foldStateRevision: foldStateRevision,
                enabled: model.settings.showCodeVision
            )
            if codeVisionInputKey != inputKey || overlayLayoutChanged {
                let visibleCodeVisionHints = hints.isEmpty
                    ? []
                    : EditorFoldVisibility.visibleCodeVisionHints(
                        hints,
                        snapshot: foldVisibilitySnapshot
                    )
                let shouldUpdateOverlay = overlayLayoutChanged
                    || !visibleCodeVisionHints.isEmpty
                    || !(appliedCodeVisionHints?.isEmpty ?? true)
                codeVisionInputKey = inputKey
                appliedCodeVisionHints = visibleCodeVisionHints
                if shouldUpdateOverlay {
                    codeVisionOverlay?.update(
                        hints: visibleCodeVisionHints,
                        onUsages: { [weak model] hint in model?.findUsages(for: hint, in: url) },
                        onImplementations: { [weak model] hint in
                            model?.findJavaImplementations(
                                line: hint.line,
                                utf16Column: hint.utf16Column,
                                in: url
                            )
                        },
                        onAuthor: { [weak model] in model?.showBlame(for: url) }
                    )
                }
            }
            let inlineDebugLine: Int?
            let inlineDebugValues: [EditorInlineDebugValue]
            if let feature = model.genericDebugFeatureIfActive,
               feature.state == .paused,
               feature.selectedFrame?.sourceURL?.standardizedFileURL == url,
               let frame = feature.selectedFrame {
                inlineDebugLine = max(0, frame.line - 1)
                let source = (textView?.string ?? "") as NSString
                let automaticExpressions = feature.providerID == "java"
                    ? DebugAutomaticExpressionProjection.javaExpressions(
                        forLine: inlineDebugLine ?? 0,
                        in: source
                    )
                    : []
                if requestedAutomaticDebugFrameID != frame.id
                    || requestedAutomaticDebugExpressions != automaticExpressions {
                    requestedAutomaticDebugFrameID = frame.id
                    requestedAutomaticDebugExpressions = automaticExpressions
                    Task { @MainActor [weak feature] in
                        guard feature?.selectedFrameID == frame.id else { return }
                        feature?.requestAutomaticVariables(automaticExpressions)
                    }
                }
                inlineDebugValues = EditorInlineDebugValueProjection.values(
                    forLine: inlineDebugLine ?? 0,
                    in: source,
                    variables: feature.presentedVariables.map {
                        EditorInlineDebugValue(name: $0.name, value: $0.value)
                    }
                )
            } else {
                inlineDebugLine = nil
                inlineDebugValues = []
                requestedAutomaticDebugFrameID = nil
                requestedAutomaticDebugExpressions = []
            }
            if appliedInlineDebugLine != inlineDebugLine
                || appliedInlineDebugValues != inlineDebugValues
                || overlayLayoutChanged {
                appliedInlineDebugLine = inlineDebugLine
                appliedInlineDebugValues = inlineDebugValues
                debugInlineValueOverlay?.update(
                    line: inlineDebugLine,
                    values: inlineDebugValues
                )
            }
            let showInlayHints = model.settings.showInlayHints
            if appliedShowInlayHints != showInlayHints {
                appliedShowInlayHints = showInlayHints
                if showInlayHints {
                    scheduleInlayHintRefresh()
                } else {
                    cachedInlayHints = []
                    lastInlayHintLineRange = nil
                    inlayHintOverlay?.clear()
                }
            } else if overlayLayoutChanged, showInlayHints, !cachedInlayHints.isEmpty {
                renderInlayHintsOverlay()
            }
            appliedEditorOverlayLayoutRevision = editorOverlayLayoutRevision

            let isBlameVisible = model.blameVisibleURL == url
            let blameLines = model.gitBlameLines[url] ?? []
            let genericBreakpointLines = (model.genericDebugFeatureIfActive?.breakpoints ?? []).filter {
                $0.fileURL.standardizedFileURL == url
            }.map(\.line)
            let debugBreakpointLines = Set(genericBreakpointLines)
            let debugBreakpointStates = (model.genericDebugFeatureIfActive?.breakpoints ?? [])
                .filter { $0.fileURL.standardizedFileURL == url }
                .reduce(into: [Int: EditorDebugBreakpointState]()) { states, breakpoint in
                    // A source line can carry multiple column breakpoints;
                    // show it as confirmed when any adapter location is confirmed.
                    let previous = states[breakpoint.line]
                    states[breakpoint.line] = EditorDebugBreakpointState(
                        enabled: previous?.enabled == true || breakpoint.enabled,
                        verified: previous?.verified == true || breakpoint.verified
                    )
                }
            let debugFeature = model.genericDebugFeatureIfActive
            let hasDebugLocationContext = debugFeature.map {
                !$0.breakpoints.isEmpty || $0.selectedFrame != nil
            } ?? false
            let resolvedDocumentURL = hasDebugLocationContext
                ? url.resolvingSymlinksInPath().standardizedFileURL
                : url
            let debugBreakpointMessages = Dictionary(
                debugFeature?.breakpoints
                    .filter { $0.fileURL.resolvingSymlinksInPath().standardizedFileURL == resolvedDocumentURL }
                    .compactMap { breakpoint in
                        breakpoint.message.map { (breakpoint.line, $0) }
                    } ?? [],
                uniquingKeysWith: { first, _ in first }
            )
            let currentExecutionLine: Int? = {
                guard let frame = debugFeature?.selectedFrame,
                      frame.sourceURL?.resolvingSymlinksInPath().standardizedFileURL == resolvedDocumentURL else { return nil }
                return frame.line
            }()
            let isRunToCursorEnabled = model.genericDebugFeatureIfActive?.state == .paused
                && model.genericDebugFeatureIfActive?.capabilities.supportsGotoTargetsRequest == true
            let areBreakpointsMuted = model.genericDebugFeatureIfActive?.areBreakpointsMuted ?? false
            if appliedBlameVisible != isBlameVisible
                || appliedBlameLines != blameLines
                || appliedDebugBreakpointLines != debugBreakpointLines
                || appliedDebugBreakpointStates != debugBreakpointStates
                || appliedDebugBreakpointMessages != debugBreakpointMessages
                || appliedRunToCursorEnabled != isRunToCursorEnabled
                || appliedBreakpointsMuted != areBreakpointsMuted
                || appliedCurrentExecutionLine != currentExecutionLine {
                appliedBlameVisible = isBlameVisible
                appliedBlameLines = blameLines
                appliedDebugBreakpointLines = debugBreakpointLines
                appliedDebugBreakpointStates = debugBreakpointStates
                appliedDebugBreakpointMessages = debugBreakpointMessages
                appliedRunToCursorEnabled = isRunToCursorEnabled
                appliedBreakpointsMuted = areBreakpointsMuted
                appliedCurrentExecutionLine = currentExecutionLine
                container?.gutterWidthConstraint?.constant = isBlameVisible
                    ? EditorLayoutMetrics.blameMetadataWidth + standardGutterWidth
                    : standardGutterWidth
                gutter?.update(blameLines: blameLines, isVisible: isBlameVisible) { [weak model] blame in
                    Task { await model?.showGitCommit(blame.commitHash) }
                }
                gutter?.updateDebugBreakpointLines(
                    debugBreakpointStates,
                    onToggle: { [weak model] line in
                        model?.toggleDebugBreakpoint(
                            fileURL: url,
                            line: EditorDebugBreakpointLocation.productLine(forEditorLine: line)
                        )
                    },
                    canAdd: { [weak model, weak textView, fileExtension] line in
                        guard let model,
                              model.canSetDebugBreakpoint(in: url),
                              let textView else { return false }
                        return DebugBreakpointLocationValidator.isCandidateLine(
                            source: textView.string,
                            line: EditorDebugBreakpointLocation.productLine(forEditorLine: line),
                            languageID: model.languageProviderID(for: url) ?? fileExtension
                        )
                    },
                    onEdit: { [weak model] line in
                        model?.editDebugBreakpoint(
                            fileURL: url,
                            line: EditorDebugBreakpointLocation.productLine(forEditorLine: line)
                        )
                    },
                    onRemove: { [weak model] line in
                        let productLine = EditorDebugBreakpointLocation.productLine(
                            forEditorLine: line
                        )
                        guard let feature = model?.genericDebugFeatureIfActive,
                              let breakpoint = feature.breakpoints.first(where: {
                                  $0.fileURL.standardizedFileURL == url && $0.line == productLine
                              }) else { return }
                        feature.removeBreakpoint(breakpoint)
                    },
                    onSetEnabled: { [weak model] line, enabled in
                        let productLine = EditorDebugBreakpointLocation.productLine(
                            forEditorLine: line
                        )
                        guard let feature = model?.genericDebugFeatureIfActive,
                              let breakpoint = feature.breakpoints.first(where: {
                                  $0.fileURL.standardizedFileURL == url && $0.line == productLine
                              }) else { return }
                        feature.setBreakpointEnabled(breakpoint, enabled: enabled)
                    },
                    onToggleAll: { [weak model] in
                        model?.genericDebugFeatureIfActive?.toggleBreakpointMute()
                    },
                    onRunToCursor: { [weak model] line in
                        model?.runToCursor(
                            fileURL: url,
                            line: EditorDebugBreakpointLocation.productLine(forEditorLine: line),
                            column: 1
                        )
                    },
                    isRunToCursorEnabled: isRunToCursorEnabled,
                    areBreakpointsMuted: areBreakpointsMuted
                )
                gutter?.updateDebugBreakpointMessages(debugBreakpointMessages)
                gutter?.updateCurrentExecutionLine(currentExecutionLine)
                (textView as? CodeTextView)?.updateCurrentExecutionLine(currentExecutionLine)
            }
            gutter?.canToggleBlame = model.gitRepositoryRoot != nil
            gutter?.onToggleBlame = { [weak model] in
                model?.toggleBlame(for: url)
            }
            gutter?.onCopyLineReference = { [weak model] line in
                model?.copyProjectItemReference(url, kind: .pathWithLine(line + 1))
            }
        }

        func scheduleEditorOverlayRelayout() {
            editorOverlayRelayoutTask?.cancel()
            editorOverlayRelayoutTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled, let self else { return }
                self.editorOverlayLayoutRevision &+= 1
                self.updateCodeVisionAndBlame()
            }
        }

        func updateStandardGutterWidth(_ width: CGFloat) {
            guard standardGutterWidth != width else { return }
            standardGutterWidth = width
            container?.gutterWidthConstraint?.constant = appliedBlameVisible
                ? EditorLayoutMetrics.blameMetadataWidth + width
                : width
        }

        func updateGitLineChanges() {
            guard let document, let model, let gutter else { return }
            let url = document.url.standardizedFileURL
            if let markers = model.gitLineChangeMarkers(for: url) {
                isLoadingGitLineChanges = false
                guard appliedGitMarkers != markers else { return }
                appliedGitMarkers = markers
                let change = model.gitChange(for: url)
                gutter.updateGitLineChanges(
                    markers,
                    onShow: { [weak model] marker in
                        Task { await model?.showGitLineChange(marker, for: url) }
                    },
                    onStage: change?.hasWorkingTreeChange == true ? { [weak model] marker in
                        Task { await model?.stageGitLineChange(marker, for: url) }
                    } : nil,
                    onUnstage: change?.isStaged == true && change?.hasWorkingTreeChange == false
                        ? { [weak model] marker in
                            Task { await model?.unstageGitLineChange(marker, for: url) }
                        }
                        : nil,
                    onDiscard: change?.hasWorkingTreeChange == true ? { [weak model] marker in
                        Task { await model?.requestDiscardGitLineChange(marker, for: url) }
                    } : nil
                )
                return
            }

            if appliedGitMarkers != [] {
                appliedGitMarkers = []
                gutter.updateGitLineChanges([], onShow: { _ in })
            }
            guard model.workspaceURL != nil else { return }
            // Avoid activating Git or broadcasting empty marker maps for clean/untracked files.
            if let gitFeature = model.gitFeatureIfActive {
                guard let change = gitFeature.gitChanges.first(where: {
                    $0.url.standardizedFileURL == url
                }), change.kind != .added else {
                    return
                }
            }
            guard !isLoadingGitLineChanges else { return }
            isLoadingGitLineChanges = true
            Task { @MainActor [weak self, weak model] in
                await model?.loadGitLineChanges(for: url)
                self?.isLoadingGitLineChanges = false
            }
        }

        func updateDiagnostics() {
            guard let document,
                  let textView = textView as? CodeTextView else { return }
            let diagnostics = model?.editorDiagnosticsStore.diagnostics(for: document.url) ?? []
            guard appliedDiagnostics != diagnostics else { return }
            appliedDiagnostics = diagnostics
            textView.updateDiagnostics(diagnostics)
        }

        /// Search-result navigation should not steal focus from the query field.
        func applyPreviewLine(_ line: Int) {
            guard appliedPreviewLine != line, let textView else { return }
            appliedPreviewLine = line
            let range = GoToLineSelection.targetRange(
                line: max(0, line - 1), utf16Column: 0,
                selectsWholeLine: false, in: textView.string as NSString
            )
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
        }

        func applyNavigationTargetIfNeeded() {
            guard let textView, let document, let target = model?.editorNavigationTarget,
                  target.url.standardizedFileURL == document.url.standardizedFileURL,
                  appliedNavigationTargetID != target.id else { return }
            appliedNavigationTargetID = target.id

            let text = textView.string as NSString
            let selection = GoToLineSelection.targetRange(
                line: target.line,
                utf16Column: target.utf16Column,
                selectsWholeLine: target.selectsWholeLine,
                in: text
            )
            textView.setSelectedRange(selection)
            textView.scrollRangeToVisible(selection)
            textView.window?.makeFirstResponder(textView)
            scheduleCaretUpdate()
        }

        func scheduleCaretUpdate() {
            guard chrome === model?.editorChrome, let textView, let document else { return }
            let text = textView.string as NSString
            let selection = textView.selectedRange()
            let selectedText = selectedText(in: text, range: selection)
            let location = min(selection.location, text.length)
            let line: Int
            let lineStart: Int
            if let codeTextView = textView as? CodeTextView {
                line = codeTextView.lineNumber(at: location, in: text)
                lineStart = codeTextView.characterOffset(forLine: line, in: text)
            } else {
                let prefix = text.substring(to: location) as NSString
                var scannedLine = 0
                var scannedStart = 0
                for index in 0..<prefix.length where prefix.character(at: index) == 10 {
                    scannedLine += 1
                    scannedStart = index + 1
                }
                line = scannedLine
                lineStart = scannedStart
            }
            let caret = EditorCaret(
                url: document.url.standardizedFileURL,
                line: line,
                utf16Column: location - lineStart
            )
            let documentID = document.id
            caretUpdateTask?.cancel()
            caretUpdateTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled,
                      let self,
                      self.document?.id == documentID,
                      let textView = self.textView,
                      self.model?.activeDocumentID == documentID
                        || textView.window?.firstResponder === textView else { return }
                self.model?.editorSelectedText = selectedText
                self.model?.editorChrome.update(selectionRange: selection, documentID: documentID)
                self.model?.editorCaret = caret
                if let inlineAI = self.model?.inlineAIEditFeature,
                   inlineAI.activeGhostSuggestion != nil,
                   (selection.length != 0 || inlineAI.activeGhostAnchorUTF16 != selection.location) {
                    inlineAI.clearGhostText()
                }
            }
        }

        func scheduleFindStateUpdate(currentIndex: Int, count: Int) {
            guard let document else { return }
            let documentID = document.id
            findStateUpdateTask?.cancel()
            findStateUpdateTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled,
                      let self,
                      self.document?.id == documentID,
                      let textView = self.textView,
                      self.chrome !== self.model?.editorChrome
                        || self.model?.activeDocumentID == documentID
                        || textView.window?.firstResponder === textView else { return }
                self.chrome?.updateFindState(currentIndex: currentIndex, count: count)
            }
        }

        /// 只取单行、非空白的选区作为预填词；跨行选择在 IDEA 里也不会填进查询框。
        private func selectedText(in text: NSString, range: NSRange) -> String {
            guard range.length > 0, NSMaxRange(range) <= text.length else {
                return ""
            }
            let selected = text.substring(with: range)
            guard !selected.contains("\n"),
                  !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ""
            }
            return selected
        }
    }
}

/// 编辑器逻辑行索引：行终止符为 `\n` 或独立 `\r`（CRLF 只算一次），
/// 结尾换行不产生新行。模块内可见供 `MacIDEATextViewportLayout` 复用
/// 同一套行数语义。
struct TextLineIndex {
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

final class CodeTextView: NSTextView, NSLayoutManagerDelegate {
    var externalUndoManager: UndoManager?
    var isExternalEditSuspended: (() -> Bool)?
    var canPerformSharedUndoRedo: ((Bool) -> Bool)?
    var onPerformSharedUndoRedo: ((Bool) -> Bool)?
    var onNativeEditScopeBegan: (() -> Void)?
    var onNativeEditScopeForcedAtomic: (() -> Void)?
    var onNativeEditScopeEnded: (() -> Void)?
    var onNativeCompositionBegan: (() -> Void)?
    var onNativeCompositionEnded: (() -> Void)?
    private var usesStableNativeUndoBridge = false
    private var nativeEditScopeDepth = 0
    private var isCommittingMarkedTextViaInsert = false
    override var undoManager: UndoManager? {
        usesStableNativeUndoBridge ? nil : (externalUndoManager ?? super.undoManager)
    }

    func enableStableNativeUndoBridge() {
        usesStableNativeUndoBridge = true
    }

    override func keyDown(with event: NSEvent) {
        guard isExternalEditSuspended?() != true else { return }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers == "z" {
            if performUndoRedo(isRedo: false) { return }
        }
        if modifiers == [.command, .shift], event.charactersIgnoringModifiers == "z" {
            if performUndoRedo(isRedo: true) { return }
        }
        beginNativeEditScope(forceAtomic: false)
        defer { endNativeEditScope() }
        // AppKit routes arrow chords through keyDown rather than only through
        // performKeyEquivalent. Keep the shared undo and suspension checks above.
        if completionPopup.isVisible, !hasMarkedText() {
            switch event.keyCode {
            case 125: // Down arrow
                completionPopup.moveSelection(delta: 1)
                return
            case 126: // Up arrow
                completionPopup.moveSelection(delta: -1)
                return
            case 36, 76, 48: // Return, Enter, Tab
                if completionPopup.acceptSelected() { return }
            case 53: // Escape
                dismissCompletionPopup()
                return
            default:
                break
            }
        }
        if event.keyCode == 53, signatureHelpPanel.isVisible {
            signatureHelpPanel.dismiss()
            return
        }
        if !hasMarkedText(),
           isEditable,
           let ghost = ghostSuggestionText,
           !ghost.isEmpty,
           let anchor = ghostSuggestionAnchorOffset,
           selectedRange().length == 0,
           selectedRange().location == anchor {
            let cleanMods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 48 && cleanMods.isEmpty { // Tab: accept inline ghost text
                clearGhostSuggestion(notifyHost: true)
                insertText(ghost, replacementRange: selectedRange())
                return
            }
            if event.keyCode == 53 && cleanMods.isEmpty { // Esc: dismiss inline ghost text
                clearGhostSuggestion(notifyHost: true)
                return
            }
            if event.keyCode == 124 && cleanMods == .option { // Option+Right: accept next word
                let (accepted, remainder) = Self.splitNextGhostWord(from: ghost)
                if !accepted.isEmpty {
                    let nextAnchor = anchor + (accepted as NSString).length
                    if remainder.isEmpty {
                        clearGhostSuggestion(notifyHost: true)
                    } else {
                        updateGhostSuggestion(text: remainder, anchorUTF16: nextAnchor)
                    }
                    insertText(accepted, replacementRange: selectedRange())
                    return
                }
            }
        }
        if isEditable, handleLineEditingShortcut(
            modifiers: event.modifierFlags,
            character: event.charactersIgnoringModifiers,
            keyCode: event.keyCode
        ) { return }
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        if usesStableNativeUndoBridge, selector == NSSelectorFromString("undo:") {
            _ = performUndoRedo(isRedo: false)
            return
        }
        if usesStableNativeUndoBridge, selector == NSSelectorFromString("redo:") {
            _ = performUndoRedo(isRedo: true)
            return
        }
        super.doCommand(by: selector)
    }

    private func canPerformUndoRedo(isRedo: Bool) -> Bool {
        if let canPerformSharedUndoRedo { return canPerformSharedUndoRedo(isRedo) }
        if usesStableNativeUndoBridge { return false }
        if let externalUndoManager {
            return isRedo ? externalUndoManager.canRedo : externalUndoManager.canUndo
        }
        guard let manager = super.undoManager else { return false }
        return isRedo ? manager.canRedo : manager.canUndo
    }

    /// Returns whether the command was consumed. A stable shared-history bridge
    /// consumes Cmd-Z while a short-lived mutation lease is active so AppKit
    /// cannot pop and lose the action before the buffer is available again.
    private func performUndoRedo(isRedo: Bool) -> Bool {
        if let onPerformSharedUndoRedo {
            _ = onPerformSharedUndoRedo(isRedo)
            return true
        }
        if usesStableNativeUndoBridge { return true }
        guard canPerformUndoRedo(isRedo: isRedo) else { return false }
        let manager = externalUndoManager ?? super.undoManager
        if isRedo {
            manager?.redo()
        } else {
            manager?.undo()
        }
        return true
    }

    private func beginNativeEditScope(forceAtomic: Bool) {
        if nativeEditScopeDepth == 0 { onNativeEditScopeBegan?() }
        nativeEditScopeDepth += 1
        if forceAtomic { onNativeEditScopeForcedAtomic?() }
    }

    private func endNativeEditScope() {
        guard nativeEditScopeDepth > 0 else { return }
        nativeEditScopeDepth -= 1
        if nativeEditScopeDepth == 0 { onNativeEditScopeEnded?() }
    }

    override var isOpaque: Bool { false }
    var onCaretPresentationChanged: (() -> Void)?
    var onLayoutGeometryChanged: (() -> Void)?
    var indentationWidth = 4
    var useTabCharacter = false
    var smartEnterEnabled = true
    var showIndentGuides = true
    var highlightCurrentLine = true
    var showRightMargin = false
    var rightMarginColumn = 120
    var whitespaceVisibility: EditorWhitespaceVisibility = .none
    var autoPopupCompletion = true
    var autoPopupCompletionDelayMs = 85
    var completionCaseSensitivity: EditorCompletionCaseSensitivity = .none {
        didSet {
            completionPopup.caseSensitivity = completionCaseSensitivity
        }
    }
    var autoShowParameterInfo = true
    var showQuickDocOnHover = true
    var quickDocHoverDelayMs = 450

    var indentUnit: String {
        useTabCharacter ? "\t" : String(repeating: " ", count: max(1, indentationWidth))
    }

    func applyVisualDisplayOptions(
        showIndentGuides: Bool,
        highlightCurrentLine: Bool,
        showRightMargin: Bool,
        rightMarginColumn: Int,
        whitespaceVisibility: EditorWhitespaceVisibility
    ) {
        let changed = self.showIndentGuides != showIndentGuides
            || self.highlightCurrentLine != highlightCurrentLine
            || self.showRightMargin != showRightMargin
            || self.rightMarginColumn != rightMarginColumn
            || self.whitespaceVisibility != whitespaceVisibility
        guard changed else { return }
        self.showIndentGuides = showIndentGuides
        self.highlightCurrentLine = highlightCurrentLine
        self.showRightMargin = showRightMargin
        self.rightMarginColumn = rightMarginColumn
        self.whitespaceVisibility = whitespaceVisibility
        needsDisplay = true
    }
    var isLanguageNavigationEnabled = false
    var isLanguageIntelligenceEnabled = false
    var hasActivePrecisionLanguageServer = false
    var documentFileURL: URL?
    var languageServerFeatures: LanguageServerFeatureSet = []
    var onWindowAttached: (() -> Void)?
    var onNavigateToSymbol: ((Int, Int) -> Void)?
    var onGoToDefinition: (() -> Void)?
    var onGoToImplementation: (() -> Void)?
    var onFindUsages: (() -> Void)?
    var onFindRequested: (() -> Void)?
    var onGoToLineRequested: (() -> Void)?
    var onFindNextRequested: (() -> Void)?
    var onFindPreviousRequested: (() -> Void)?
    var onFindStateChange: ((Int, Int) -> Void)?
    var onQuickDocumentation: ((Int, Int) -> Void)?
    var onHoverDwell: ((Int, Int, @escaping (LanguageServerHover?) -> Void) -> Void)?
    var onCompletionRequested: ((Int, Int) -> Void)?
    var onCompletionSelected: ((LanguageServerCompletionItem, LanguageServerRange) -> Void)?
    var onCompletionPreviewResolveRequested: ((LanguageServerCompletionItem, @escaping (LanguageServerCompletionItem?) -> Void) -> Void)?
    private let completionPopup = CompletionPopupController()
    private(set) var ghostSuggestionText: String?
    private(set) var ghostSuggestionAnchorOffset: Int?
    var onGhostTextDismissed: (() -> Void)?
    var onTextEditedForGhostText: ((Int) -> Void)?

    func updateGhostSuggestion(text: String?, anchorUTF16: Int?) {
        guard ghostSuggestionText != text || ghostSuggestionAnchorOffset != anchorUTF16 else { return }
        ghostSuggestionText = text
        ghostSuggestionAnchorOffset = anchorUTF16
        needsDisplay = true
    }

    func clearGhostSuggestion(notifyHost: Bool) {
        let hadGhost = ghostSuggestionText != nil || ghostSuggestionAnchorOffset != nil
        ghostSuggestionText = nil
        ghostSuggestionAnchorOffset = nil
        if hadGhost {
            needsDisplay = true
            if notifyHost {
                onGhostTextDismissed?()
            }
        }
    }

    nonisolated static func splitNextGhostWord(from text: String) -> (accepted: String, remainder: String) {
        guard !text.isEmpty else { return ("", "") }
        var idx = text.startIndex
        // Include leading whitespace, then consume one identifier/word or single punctuation token.
        while idx < text.endIndex, text[idx].isWhitespace && text[idx] != "\n" {
            idx = text.index(after: idx)
        }
        if idx < text.endIndex {
            let first = text[idx]
            if first == "\n" {
                idx = text.index(after: idx)
            } else if first.isLetter || first.isNumber || first == "_" {
                while idx < text.endIndex,
                      text[idx].isLetter || text[idx].isNumber || text[idx] == "_" {
                    idx = text.index(after: idx)
                }
            } else {
                idx = text.index(after: idx)
            }
        }
        return (String(text[..<idx]), String(text[idx...]))
    }
    private var autoCompletionTask: Task<Void, Never>?
    private var completionTextRevision: UInt64 = 0
    private var completionPopupFetchedRevision: UInt64 = 0
    private var completionAnchorStart: Int?
    private var completionAnchorLine: Int?
    var onPrepareRenameRequested: ((Int, Int, @escaping (Result<LanguageServerPrepareRenameResult?, Error>) -> Void) -> Void)?
    var onRenameRequested: ((Int, Int, String) -> Void)?
    var onLanguageActionMessage: ((String) -> Void)?
    var onFormatRequested: (() -> Void)?
    var structuredDataFormatKind: String?
    var autoClosePairsEnabled = true
    var autoRenameHTMLTagsEnabled = true
    var isWebEditingAssistanceEnabled = false
    var workspaceRootURL: URL?
    var onOpenWebDocumentLink: ((WebDocumentLinkResolver.Target) -> Void)?
    private var activeWebLinkTarget: WebDocumentLinkResolver.Target?
    private var isApplyingPairedTagRename = false
    var onCopyStructuredPath: ((Int, Int) -> Void)?
    var onStructuredDataTransform: ((StructuredDataAction) -> Void)?
    var onAskAIAgent: ((String?) -> Void)?
    var onCodeActionsRequested: ((LanguageServerRange) -> Void)?
    var onSignatureHelpRequested: ((Int, Int, @escaping (LanguageServerSignatureHelp?) -> Void) -> Void)?
    var onRefactorCodeActionsRequested: ((LanguageServerRange, @escaping ([LanguageServerCodeAction]) -> Void) -> Void)?
    var onRefactorCodeActionSelected: ((LanguageServerCodeAction) -> Void)?
    private let signatureHelpPanel = SignatureHelpPanelController()
    private let inlineRenamePanel = InlineRenamePanelController()
    private var signatureHelpGeneration = 0
    private var semanticDocumentHighlights: [LanguageServerDocumentHighlight] = []
    private var semanticDocumentHighlightTextLength = -1
    var onRunToCursor: ((Int, Int) -> Void)?
    var isRunToCursorEnabled = false
    var onDebugHover: ((String, @escaping (String?) -> Void) -> Void)?
    var isDebugHoverEnabled = false {
        didSet {
            if !isDebugHoverEnabled { clearDebugHover() }
        }
    }
    var onPasteImage: (() -> Bool)?
    /// 行级编辑动作交给 coordinator 经 Rust Core 解析；返回 nil 表示
    /// 空操作（未知注释类型、边界拒绝），按键交回默认处理
    var onLineEditingAction: ((LineEditingAction) -> EditorLineEditResult?)?
    /// Effective per-editor wrap state used by rendering and the context menu.
    /// The coordinator resolves layout during model refresh and native edits;
    /// the toggle writes the global preference through AppSettings.
    var isSoftWrapEnabled = false
    var isSoftWrapAvailable = true
    var onToggleSoftWrap: (() -> Void)?

    enum LineEditingAction: Equatable {
        case toggleLineComment
        case duplicate
        case deleteLine
        case moveUp
        case moveDown
    }

    private var findMatchRanges: [NSRange] = []
    private var currentFindMatchIndex = 0
    private var lastReportedFindState: (index: Int, count: Int)?
    private var findMatcher = FindInFileMatcher(query: "", options: .default)
    /// 本视图绑定的文档标识；替换通知只在与之匹配时生效，防止分栏误伤。
    var documentID: UUID?
    private var lastCaretBackgroundRanges: [NSRange] = []
    private var completionItemsByID: [String: LanguageServerCompletionItem] = [:]
    private var completionMenuSelection: NSRange?
    private var completionMenuFallbackRange: NSRange?
    private var languageHoverPopover: NSPopover?
    private weak var languageHoverTextView: NSTextView?
    private weak var languageHoverScrollView: NSScrollView?
    private var languageHoverWorkItem: DispatchWorkItem?
    private var pendingLanguageHoverRange: NSRange?
    private var debugHoverPopover: NSPopover?
    private var debugHoverWorkItem: DispatchWorkItem?
    private var pendingDebugHover: (expression: String, range: NSRange)?
    private var collapsedHiddenRanges: [NSRange] = []

    private var currentLineColor = CodeEditorPalette.dark.currentLine
    private var executionLineColor = CodeEditorPalette.dark.executionLine
    private var currentExecutionLine: Int?
    private var bracketColor = CodeEditorPalette.dark.bracket
    private var symbolColor = CodeEditorPalette.dark.symbol
    private var guideColor = CodeEditorPalette.dark.guide
    private var activeGuideColor = CodeEditorPalette.dark.activeGuide
    private var unusedCodeColor = CodeEditorPalette.dark.unusedCode
    private var linkColor = CodeEditorPalette.dark.link
    private var appliedDarkAppearance: Bool?
    private var appliedColorTheme: AppColorTheme?
    private var appliedSchemeID: String?
    private var appliedPalette = CodeEditorPalette.dark
    private var foldRegions: [JavaFoldRegion] = []
    private var collapsedFoldIDs: Set<String> = []
    private var foldVisibilitySnapshot: FoldVisibilitySnapshot = .empty
    private var cachedSoftWrapMetricsRevision: Int = -1
    private var cachedSoftWrapMetrics = MacIDEATextViewportLayout.TextWrapMetrics(
        lineCount: 1,
        utf8ByteCount: 0,
        maxLineLength: 0
    )
    private var lineIndexEditRevision: Int = 0
    private var onToggleFold: ((JavaFoldRegion) -> Void)?
    private var diagnostics: [EditorDiagnostic] = []
    private var fadedCodeRanges: [NSRange] = []
    private var linkRange: NSRange?
    private var trackingArea: NSTrackingArea?
    private var hoveredFoldID: String?
    private var lineIndex = TextLineIndex(source: "" as NSString)
    var isActiveInPane = true

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshLanguageHoverAppearance()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let previousWidth = frame.width
        super.setFrameSize(newSize)
        guard !isHiddenOrHasHiddenAncestor else { return }
        if EditorOverlayLayout.requiresRelayout(
            previousWidth: previousWidth,
            newWidth: newSize.width
        ) {
            onLayoutGeometryChanged?()
        }
    }

    fileprivate func applyAppearance(_ palette: CodeEditorPalette, isTransparent: Bool = false) {
        let expectedDrawsBackground = !isTransparent
        guard appliedDarkAppearance != palette.isDark
            || appliedColorTheme != palette.theme
            || appliedSchemeID != palette.schemeID
            || appliedPalette != palette
            || drawsBackground != expectedDrawsBackground
            || (isTransparent ? backgroundColor != .clear : backgroundColor != palette.background) else { return }
        appliedDarkAppearance = palette.isDark
        appliedColorTheme = palette.theme
        appliedSchemeID = palette.schemeID
        appliedPalette = palette
        drawsBackground = expectedDrawsBackground
        backgroundColor = isTransparent ? .clear : palette.background
        textColor = palette.text
        insertionPointColor = palette.caret
        selectedTextAttributes = [
            .backgroundColor: palette.selection,
            .foregroundColor: palette.selectionText
        ]
        currentLineColor = palette.currentLine
        executionLineColor = palette.executionLine
        bracketColor = palette.bracket
        symbolColor = palette.symbol
        guideColor = palette.guide
        activeGuideColor = palette.activeGuide
        unusedCodeColor = palette.unusedCode
        linkColor = palette.link
        needsDisplay = true
    }

    override func paste(_ sender: Any?) {
        beginNativeEditScope(forceAtomic: true)
        defer { endNativeEditScope() }
        if onPasteImage?() == true { return }
        super.paste(sender)
    }

    override func cut(_ sender: Any?) {
        beginNativeEditScope(forceAtomic: true)
        defer { endNativeEditScope() }
        super.cut(sender)
    }

    /// Atomically replaces a UTF-16 range (used by the gutter color swatch picker)
    /// through AppKit's native edit & undo pipeline.
    func replaceLiteralAtomically(in range: NSRange, with replacement: String) {
        guard isEditable else { return }
        let nsLength = (string as NSString).length
        guard range.location != NSNotFound,
              range.location >= 0,
              NSMaxRange(range) <= nsLength else { return }
        beginNativeEditScope(forceAtomic: true)
        defer { endNativeEditScope() }
        if shouldChangeText(in: range, replacementString: replacement) {
            replaceCharacters(in: range, with: replacement)
            didChangeText()
            completionTextRevision &+= 1
        }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let wasComposing = hasMarkedText()
        if wasComposing { isCommittingMarkedTextViaInsert = true }
        beginNativeEditScope(forceAtomic: nativeEditScopeDepth == 0)
        defer {
            endNativeEditScope()
            if wasComposing {
                isCommittingMarkedTextViaInsert = false
                if !hasMarkedText() { onNativeCompositionEnded?() }
            }
        }

        let insertedString = (insertString as? String) ?? (insertString as? NSAttributedString)?.string
        let fileExt = documentFileURL?.pathExtension.lowercased() ?? ""
        let shouldAttemptPairedTagRename = !wasComposing
            && isEditable
            && autoRenameHTMLTagsEnabled
            && !isApplyingPairedTagRename
            && (isWebEditingAssistanceEnabled || structuredDataFormatKind == "xml")
            && WebLanguageScope.tagEditableExtensions.contains(fileExt)
            && (string as NSString).length <= 512 * 1024
        let oldTextForTagRename: String? = shouldAttemptPairedTagRename ? string : nil
        let oldSelectionForTagRename: NSRange = replacementRange.location != NSNotFound
            ? replacementRange
            : selectedRange()

        // Smart auto-closing pairs (wrap selection, skip-over closing delimiter, insert matching pair).
        if !wasComposing,
           isEditable,
           autoClosePairsEnabled,
           replacementRange.location == NSNotFound,
           let inserted = insertedString,
           let pairAction = EditorAutoPairEngine.action(
               for: inserted,
               in: string,
               selectedRange: selectedRange()
           ) {
            let currentSelection = selectedRange()
            switch pairAction {
            case .wrapSelection(let open, let close):
                let selectedText = (string as NSString).substring(with: currentSelection)
                let wrapped = open + selectedText + close
                super.insertText(wrapped, replacementRange: currentSelection)
                setSelectedRange(NSRange(location: currentSelection.location + open.utf16.count, length: currentSelection.length))
                completionTextRevision &+= 1
                return
            case .skipClosingCharacter:
                setSelectedRange(NSRange(location: currentSelection.location + 1, length: 0))
                return
            case .insertPair(let open, let close):
                let pair = open + close
                super.insertText(pair, replacementRange: currentSelection)
                setSelectedRange(NSRange(location: currentSelection.location + open.utf16.count, length: 0))
                completionTextRevision &+= 1
                if open == "(" && autoShowParameterInfo && languageServerFeatures.contains(.signatureHelp) {
                    requestSignatureHelp()
                }
                onTextEditedForGhostText?(selectedRange().location)
                return
            }
        }

        super.insertText(insertString, replacementRange: replacementRange)
        completionTextRevision &+= 1
        if !hasMarkedText(),
           let inserted = insertedString {
            if inserted == "(" || inserted == "," {
                if autoShowParameterInfo && languageServerFeatures.contains(.signatureHelp) {
                    requestSignatureHelp()
                }
            } else if inserted == ")" || inserted.contains("\n") {
                signatureHelpPanel.dismiss()
            } else if inserted == ">",
                      isEditable,
                      autoClosePairsEnabled,
                      (structuredDataFormatKind == "xml"
                          || (isWebEditingAssistanceEnabled && WebLanguageScope.tagEditableExtensions.contains(fileExt))) {
                autoCloseWebOrXMLTagIfNeeded(fileExtension: fileExt.isEmpty ? "xml" : fileExt)
            } else if let oldText = oldTextForTagRename {
                let insertedLen = (inserted as NSString).length
                let newEditedRange = NSRange(location: oldSelectionForTagRename.location, length: insertedLen)
                applyPairedTagRenameIfNeeded(
                    oldText: oldText,
                    oldEditedRange: oldSelectionForTagRename,
                    newEditedRange: newEditedRange,
                    fileExtension: fileExt
                )
            }
            handlePostInsertCompletionTrigger(inserted: inserted)
            onTextEditedForGhostText?(selectedRange().location)
        } else if hasMarkedText() {
            clearGhostSuggestion(notifyHost: true)
        }
    }

    private func autoCloseWebOrXMLTagIfNeeded(fileExtension: String) {
        let caret = selectedRange().location
        guard let closing = WebTagEditingEngine.autoClosingTagInsertion(
            in: string,
            caretUTF16: caret,
            fileExtension: fileExtension
        ) else { return }
        super.insertText(closing, replacementRange: NSRange(location: caret, length: 0))
        setSelectedRange(NSRange(location: caret, length: 0))
    }

    private func applyPairedTagRenameIfNeeded(
        oldText: String,
        oldEditedRange: NSRange,
        newEditedRange: NSRange,
        fileExtension: String
    ) {
        guard !isApplyingPairedTagRename,
              let mirror = WebTagEditingEngine.pairedTagRenameMirrorEdit(
                  oldText: oldText,
                  newText: string,
                  oldEditedRange: oldEditedRange,
                  newEditedRange: newEditedRange,
                  fileExtension: fileExtension
              ) else {
            return
        }
        let savedSelection = selectedRange()
        let delta = (mirror.replacement as NSString).length - mirror.range.length
        isApplyingPairedTagRename = true
        defer { isApplyingPairedTagRename = false }
        super.insertText(mirror.replacement, replacementRange: mirror.range)
        let restoredLocation: Int
        if mirror.range.location < savedSelection.location {
            restoredLocation = max(0, savedSelection.location + delta)
        } else {
            restoredLocation = savedSelection.location
        }
        let maxLen = (string as NSString).length
        setSelectedRange(NSRange(location: min(restoredLocation, maxLen), length: 0))
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        let fileExt = documentFileURL?.pathExtension.lowercased() ?? ""

        // Paired empty bracket/quote deletion: Backspace between `(|)` removes both.
        if !hasMarkedText(),
           isEditable,
           autoClosePairsEnabled,
           selection.length == 0,
           EditorAutoPairEngine.isBetweenEmptyPair(in: string, caretUTF16: selection.location) {
            beginNativeEditScope(forceAtomic: true)
            defer { endNativeEditScope() }
            let pairRange = NSRange(location: selection.location - 1, length: 2)
            if shouldChangeText(in: pairRange, replacementString: "") {
                replaceCharacters(in: pairRange, with: "")
                didChangeText()
                setSelectedRange(NSRange(location: pairRange.location, length: 0))
            }
            completionTextRevision &+= 1
            cancelLanguageDwellHover()
            languageHoverPopover?.close()
            return
        }

        let shouldAttemptPairedTagRename = !hasMarkedText()
            && isEditable
            && autoRenameHTMLTagsEnabled
            && !isApplyingPairedTagRename
            && (isWebEditingAssistanceEnabled || structuredDataFormatKind == "xml")
            && WebLanguageScope.tagEditableExtensions.contains(fileExt)
            && (string as NSString).length <= 512 * 1024
        let oldTextForTagRename: String? = shouldAttemptPairedTagRename ? string : nil
        let oldDeletedRange: NSRange = selection.length > 0
            ? selection
            : NSRange(location: max(0, selection.location - 1), length: selection.location > 0 ? 1 : 0)

        beginNativeEditScope(forceAtomic: nativeEditScopeDepth == 0)
        defer { endNativeEditScope() }
        super.deleteBackward(sender)
        if let oldText = oldTextForTagRename, oldDeletedRange.length > 0 {
            let newEditedRange = NSRange(location: oldDeletedRange.location, length: 0)
            applyPairedTagRenameIfNeeded(
                oldText: oldText,
                oldEditedRange: oldDeletedRange,
                newEditedRange: newEditedRange,
                fileExtension: fileExt
            )
        }
        completionTextRevision &+= 1
        cancelLanguageDwellHover()
        languageHoverPopover?.close()
        if completionPopup.isVisible {
            refreshLiveCompletionPopupFilter()
            if completionPopup.isVisible,
               autoPopupCompletion,
               !hasMarkedText(),
               languageServerFeatures.contains(.completion) {
                let queryLength = currentCompletionWordRangeAndQuery().query.utf16.count
                if hasActivePrecisionLanguageServer || queryLength >= 2 {
                    scheduleAutoCompletion(delayMilliseconds: autoPopupCompletionDelayMs)
                }
            }
        }
    }

    override func setMarkedText(
        _ string: Any,
        selectedRange: NSRange,
        replacementRange: NSRange
    ) {
        let wasComposing = hasMarkedText()
        let beginsComposition = !wasComposing
        if beginsComposition {
            autoCompletionTask?.cancel()
            if completionPopup.isVisible {
                dismissCompletionPopup()
            }
            onNativeCompositionBegan?()
        }
        super.setMarkedText(
            string,
            selectedRange: selectedRange,
            replacementRange: replacementRange
        )
        if (beginsComposition || wasComposing), !hasMarkedText() { onNativeCompositionEnded?() }
    }

    override func unmarkText() {
        let wasComposing = hasMarkedText()
        super.unmarkText()
        if wasComposing, !isCommittingMarkedTextViaInsert { onNativeCompositionEnded?() }
    }

    override func insertNewline(_ sender: Any?) {
        beginNativeEditScope(forceAtomic: true)
        defer { endNativeEditScope() }
        if !hasMarkedText(),
           isEditable,
           smartEnterEnabled,
           selectedRange().length == 0,
           let fileExt = documentFileURL?.pathExtension.lowercased(),
           let smart = EditorAutoPairEngine.smartNewlineInsertion(
               in: string,
               caretUTF16: selectedRange().location,
               indentUnit: indentUnit,
               fileExtension: fileExt
           ) {
            let caretStart = selectedRange().location
            super.insertText(smart.insertion, replacementRange: NSRange(location: caretStart, length: 0))
            setSelectedRange(NSRange(location: caretStart + smart.caretOffsetUTF16, length: 0))
        } else {
            super.insertNewline(sender)
        }
        guard isEditable else { return }
        // Resolve only the local character range around the insertion point so
        // non-contiguous layout stays lazy on multi-megabyte documents.
        let sourceLength = (string as NSString).length
        if sourceLength > 0 {
            let caretLocation = min(selectedRange().location, sourceLength)
            let localStart = max(0, caretLocation - 1)
            let localLength = min(2, sourceLength - localStart)
            layoutManager?.ensureLayout(
                forCharacterRange: NSRange(location: localStart, length: localLength)
            )
        }
        synchronizeCaretPresentation()
        guard let caret = insertionPointRect() else { return }
        if isVerticallyResizable, frame.height < caret.maxY {
            setFrameSize(NSSize(width: frame.width, height: caret.maxY + textContainerInset.height))
        }
        // A zero-length range at EOF can reveal the preceding glyph instead
        // of the extra line. Reveal the complete insertion line instead.
        scrollToVisible(caret)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isTerminalTabDrag(sender) else { return [] }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isTerminalTabDrag(sender) else { return [] }
        return super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !isTerminalTabDrag(sender) else { return false }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !isTerminalTabDrag(sender) else { return false }
        return super.performDragOperation(sender)
    }

    private func isTerminalTabDrag(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.availableType(
            from: [TerminalTabDragPayload.pasteboardType]
        ) != nil
    }

    override func setSelectedRange(_ charRange: NSRange) {
        super.setSelectedRange(charRange)
        synchronizeCaretPresentation()
    }

    override func setSelectedRange(
        _ charRange: NSRange,
        affinity: NSSelectionAffinity,
        stillSelecting flag: Bool
    ) {
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: flag)
        synchronizeCaretPresentation()
    }

    private func synchronizeCaretPresentation() {
        updateCaretDecorations()
        needsDisplay = true
        onCaretPresentationChanged?()
        updateInsertionPointStateAndRestartTimer(true)
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn: Bool) {
        // Keep AppKit's selection geometry, invalidation, and blink lifecycle.
        // Painting from draw(_:) bypasses those updates when Return moves the
        // insertion point to a newly laid-out line.
        var caret = rect
        caret.size.width = EditorLayoutMetrics.caretWidth
        super.drawInsertionPoint(in: caret, color: color, turnedOn: turnedOn)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isStandardPasteShortcut(event), onPasteImage?() == true {
            return true
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let character = event.charactersIgnoringModifiers
        if modifiers.contains(.command), event.keyCode == 6 {
            guard isExternalEditSuspended?() != true else { return true }
            return performUndoRedo(isRedo: modifiers.contains(.shift))
        }
        if languageServerFeatures.contains(.completion),
           (modifiers == .control && character == " "
            || modifiers == .option && character == "\u{1B}") {
            requestLanguageCompletions()
            return true
        }
        if isEditable,
           handleLineEditingShortcut(
               modifiers: event.modifierFlags,
               character: character,
               keyCode: event.keyCode
           ) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// 行级编辑快捷键：Cmd+/ 切换行注释、Cmd+D 复制行/选区、
    /// Option+Shift+↑/↓ 上下移动行。只有在 Rust Core 真正产出编辑时才
    /// 消费按键；空操作（如空文档复制）交回默认处理。
    private func handleLineEditingShortcut(
        modifiers: NSEvent.ModifierFlags,
        character: String?,
        keyCode: UInt16
    ) -> Bool {
        guard isEditable,
              let action = Self.lineEditingShortcut(
                  modifiers: modifiers,
                  character: character,
                  keyCode: keyCode
              ) else { return false }
        guard isExternalEditSuspended?() != true else { return true }
        guard !hasMarkedText(), let result = onLineEditingAction?(action) else { return false }
        return performLineEditingOperation(result)
    }

    @discardableResult
    func triggerLineEditingAction(_ action: LineEditingAction) -> Bool {
        guard isEditable,
              isExternalEditSuspended?() != true,
              !hasMarkedText(),
              let result = onLineEditingAction?(action) else { return false }
        return performLineEditingOperation(result)
    }

    /// 判断按键组合对应的行级编辑操作；不匹配返回 nil。
    static func lineEditingShortcut(
        modifiers: NSEvent.ModifierFlags,
        character: String?,
        keyCode: UInt16
    ) -> LineEditingAction? {
        // 功能键事件会附带 .function（数字小键盘键还有 .numericPad），
        // Caps Lock 开启时还有 .capsLock；与快捷键探测器一致，只提取
        // 四个快捷键修饰键后再比较。
        let raw = modifiers.intersection(.deviceIndependentFlagsMask)
        var modifiers: NSEvent.ModifierFlags = []
        if raw.contains(.command) { modifiers.insert(.command) }
        if raw.contains(.control) { modifiers.insert(.control) }
        if raw.contains(.option) { modifiers.insert(.option) }
        if raw.contains(.shift) { modifiers.insert(.shift) }
        if modifiers == .command {
            if character == "/" { return .toggleLineComment }
            if character?.lowercased() == "d" { return .duplicate }
            if keyCode == Self.deleteKeyCode { return .deleteLine }
            return nil
        }
        // 方向键用 keyCode 判断，与键盘布局无关
        guard modifiers == [.option, .shift] else { return nil }
        if keyCode == Self.upArrowKeyCode { return .moveUp }
        if keyCode == Self.downArrowKeyCode { return .moveDown }
        return nil
    }

    private static let deleteKeyCode: UInt16 = 51
    private static let upArrowKeyCode: UInt16 = 126
    private static let downArrowKeyCode: UInt16 = 125

    /// Applies the Rust Core result through the standard AppKit editing
    /// pipeline: one shouldChangeText + didChangeText round trip forms a
    /// single undo step and reuses document sync, line indexing, highlight,
    /// and fold refresh.
    private func performLineEditingOperation(_ result: EditorLineEditResult) -> Bool {
        guard isEditable, isExternalEditSuspended?() != true else { return false }
        beginNativeEditScope(forceAtomic: true)
        defer { endNativeEditScope() }
        guard shouldChangeText(in: result.replacedRange, replacementString: result.text) else { return false }
        textStorage?.replaceCharacters(in: result.replacedRange, with: result.text)
        didChangeText()
        setSelectedRange(result.selection)
        scrollRangeToVisible(result.selection)
        return true
    }

    static func isStandardPasteShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return event.type == .keyDown
            && modifiers == .command
            && event.charactersIgnoringModifiers?.lowercased() == "v"
    }

    var currentLineIndex: TextLineIndex { lineIndex }

    func syncLineIndexIfNeeded() {
        let currentLength = (string as NSString).length
        if lineIndex.textLength != currentLength {
            rebuildLineIndex()
        }
    }

    func rebuildLineIndex() {
        lineIndex = TextLineIndex(source: string as NSString)
        lineIndexEditRevision &+= 1
    }

    func applyLineIndexEdit(
        replacedRange: NSRange,
        replacement: String,
        removedUTF8ByteCount: Int = 0
    ) {
        let hadValidMetrics = cachedSoftWrapMetricsRevision == lineIndexEditRevision
        let previousMetrics = cachedSoftWrapMetrics
        if replacement.contains("\n") || replacement.contains("\r")
            || !lineIndex.applySingleLineEdit(replacedRange: replacedRange, insertedLength: (replacement as NSString).length) {
            rebuildLineIndex()
            if hadValidMetrics {
                let nextBytes = max(0, previousMetrics.utf8ByteCount - removedUTF8ByteCount + replacement.utf8.count)
                // If wrapping is already disabled by byte or line count after the edit,
                // keep metrics updated in O(1) without rescanning the whole buffer.
                if nextBytes > MacIDEATextViewportLayout.softWrapMaximumUTF8Bytes
                    || lineIndex.lineCount > MacIDEATextViewportLayout.softWrapMaximumLineCount {
                    cachedSoftWrapMetrics = MacIDEATextViewportLayout.TextWrapMetrics(
                        lineCount: lineIndex.lineCount,
                        utf8ByteCount: nextBytes,
                        maxLineLength: previousMetrics.maxLineLength
                    )
                    cachedSoftWrapMetricsRevision = lineIndexEditRevision
                }
            }
        } else {
            lineIndexEditRevision &+= 1
            if hadValidMetrics {
                let nextBytes = max(0, previousMetrics.utf8ByteCount - removedUTF8ByteCount + replacement.utf8.count)
                let nsText = string as NSString
                let editedLine = lineIndex.lineNumber(at: min(replacedRange.location, nsText.length))
                let editedLineRange = lineIndex.lineRange(forLine: editedLine)
                let editedLineBytes = (editedLineRange.length > 0 && NSMaxRange(editedLineRange) <= nsText.length)
                    ? nsText.substring(with: editedLineRange).utf8.count
                    : 0
                let wrappingAlreadyDisabled = nextBytes > MacIDEATextViewportLayout.softWrapMaximumUTF8Bytes
                    || lineIndex.lineCount > MacIDEATextViewportLayout.softWrapMaximumLineCount
                let canKeepMaxWithoutFullScan = editedLineBytes >= previousMetrics.maxLineLength
                    || previousMetrics.maxLineLength <= MacIDEATextViewportLayout.softWrapMaximumLineLength
                    || wrappingAlreadyDisabled
                if canKeepMaxWithoutFullScan {
                    cachedSoftWrapMetrics = MacIDEATextViewportLayout.TextWrapMetrics(
                        lineCount: lineIndex.lineCount,
                        utf8ByteCount: nextBytes,
                        maxLineLength: max(previousMetrics.maxLineLength, editedLineBytes)
                    )
                    cachedSoftWrapMetricsRevision = lineIndexEditRevision
                }
            }
        }
    }

    func seedSoftWrapMetrics(_ metrics: MacIDEATextViewportLayout.TextWrapMetrics) {
        cachedSoftWrapMetrics = metrics
        cachedSoftWrapMetricsRevision = lineIndexEditRevision
    }

    func softWrapMetrics() -> MacIDEATextViewportLayout.TextWrapMetrics {
        if cachedSoftWrapMetricsRevision != lineIndexEditRevision {
            cachedSoftWrapMetrics = MacIDEATextViewportLayout.metrics(of: string)
            cachedSoftWrapMetricsRevision = lineIndexEditRevision
        }
        return cachedSoftWrapMetrics
    }

    func visibleCharacterRange() -> NSRange? {
        guard let layoutManager,
              let textContainer,
              let scrollView = enclosingScrollView else { return nil }
        let visibleRect = scrollView.documentVisibleRect
        let textContainerVisibleRect = NSRect(
            x: visibleRect.minX - textContainerOrigin.x,
            y: visibleRect.minY - textContainerOrigin.y,
            width: visibleRect.width,
            height: visibleRect.height
        )
        let glyphRange = layoutManager.glyphRange(
            forBoundingRect: textContainerVisibleRect,
            in: textContainer
        )
        guard glyphRange.length > 0 else { return nil }
        return layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
    }

    func subtractCollapsedRanges(from range: NSRange) -> [NSRange] {
        guard range.length > 0 else { return [] }
        guard !collapsedHiddenRanges.isEmpty else { return [range] }
        return Self.subtractRanges([range], minus: collapsedHiddenRanges)
    }

    func visibleUncollapsedCharacterRanges() -> [NSRange] {
        guard let visible = visibleCharacterRange() else { return [] }
        return subtractCollapsedRanges(from: visible)
    }

    #if DEBUG
    var currentFindMatchCountForTesting: Int { findMatchRanges.count }
    var findMatchLocationsForTesting: [Int] { findMatchRanges.map(\.location) }
    #endif

    func applyFindEdit(replacedRange: NSRange, insertedLength: Int, query: String) {
        guard !query.isEmpty else {
            clearFindHighlights()
            return
        }
        let matcher = query == findMatcher.query
            ? findMatcher
            : FindInFileMatcher(query: query, options: findMatcher.options)
        findMatcher = matcher
        if matcher.options.regularExpression {
            // 正则可能产生跨行匹配，编辑行附近的增量窗口覆盖不了，
            // 直接整篇重算，避免无关位置编辑后丢失跨行匹配。
            updateFindMatches(query: query, options: matcher.options)
            return
        }
        let source = string as NSString
        let delta = insertedLength - replacedRange.length
        let replacedEnd = NSMaxRange(replacedRange)
        findMatchRanges = findMatchRanges.compactMap { range in
            if NSMaxRange(range) <= replacedRange.location { return range }
            if range.location >= replacedEnd {
                return NSRange(location: range.location + delta, length: range.length)
            }
            return nil
        }
        // 重算窗口 = 编辑所在行向两侧各扩一个字符：行边界处全词匹配的
        // 边界字符可能落在相邻行，只有窗口覆盖该字符才能正确移除并重算。
        let safeLocation = min(replacedRange.location, max(0, source.length - 1))
        let lineRange = source.length == 0
            ? NSRange(location: 0, length: 0)
            : source.lineRange(for: NSRange(location: safeLocation, length: 0))
        let windowLocation = max(0, lineRange.location - 1)
        let windowEnd = min(source.length, NSMaxRange(lineRange) + 1)
        let searchRange = NSRange(
            location: windowLocation,
            length: max(0, windowEnd - windowLocation)
        )
        findMatchRanges.removeAll { range in
            NSIntersectionRange(range, searchRange).length > 0
                || (range.location >= searchRange.location && range.location < NSMaxRange(searchRange))
        }
        for found in matcher.matchRanges(in: source, range: searchRange) {
            findMatchRanges.append(found)
        }
        findMatchRanges.sort { $0.location < $1.location }
        currentFindMatchIndex = min(currentFindMatchIndex, max(0, findMatchRanges.count - 1))
        applyFindHighlights()
        reportFindState(
            index: findMatchRanges.isEmpty ? -1 : currentFindMatchIndex,
            count: findMatchRanges.count
        )
    }

    func characterOffset(forLine targetLine: Int, in _: NSString) -> Int {
        lineIndex.characterOffset(forLine: targetLine)
    }

    func lineNumber(at location: Int, in _: NSString) -> Int {
        lineIndex.lineNumber(at: location)
    }

    func lineRange(forLine line: Int, in _: NSString) -> NSRange {
        lineIndex.lineRange(forLine: line)
    }

    func updateDiagnostics(_ diagnostics: [EditorDiagnostic]) {
        self.diagnostics = diagnostics
        updateEditorDecorations()
    }

    func updateSemanticDocumentHighlights(
        _ highlights: [LanguageServerDocumentHighlight],
        expectedTextLength: Int
    ) {
        guard (string as NSString).length == expectedTextLength else { return }
        semanticDocumentHighlights = highlights
        semanticDocumentHighlightTextLength = expectedTextLength
        updateCaretDecorations()
    }

    func clearSemanticDocumentHighlights() {
        guard !semanticDocumentHighlights.isEmpty else { return }
        semanticDocumentHighlights = []
        semanticDocumentHighlightTextLength = -1
        updateCaretDecorations()
    }

    func currentLanguageServerPosition(at location: Int) -> (line: Int, utf16Column: Int) {
        languageServerPosition(at: location)
    }

    private func applySymbolHighlights(in source: NSString, caret: Int, layoutManager: NSLayoutManager) {
        if !semanticDocumentHighlights.isEmpty,
           semanticDocumentHighlightTextLength == source.length {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let writeColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.24 : 0.18)
            for highlight in semanticDocumentHighlights {
                guard let range = characterRange(for: highlight.range, in: source) else { continue }
                let color = highlight.kind == .write ? writeColor : symbolColor
                layoutManager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range)
                lastCaretBackgroundRanges.append(range)
            }
            return
        }
        guard let symbol = identifier(at: caret, in: source),
              symbol.text.utf16.count >= 2 else { return }
        if let profile = documentFileURL.flatMap({
            LanguageSyntaxProfileRegistry.shared.profile(forLanguageID: nil, fileURL: $0)
        }), profile.keywords.contains(symbol.text) {
            return
        }
        let targetUnits = Array(symbol.text.utf16)
        let targetLen = targetUnits.count
        let totalLen = source.length
        let windowStart = max(0, caret - 8_000)
        let windowEnd = min(totalLen, caret + 8_000)
        guard windowEnd > windowStart else { return }

        let lineCommentKind: Int = {
            let ext = documentFileURL?.pathExtension.lowercased() ?? ""
            if ["py", "pyi", "pyw", "sh", "bash", "zsh", "yaml", "yml", "toml", "rb"].contains(ext) {
                return 1 // '#'
            }
            return 2 // '//'
        }()

        @inline(__always)
        func isWordUnit(_ unit: unichar) -> Bool {
            (unit >= 65 && unit <= 90)
                || (unit >= 97 && unit <= 122)
                || (unit >= 48 && unit <= 57)
                || unit == 95
                || unit == 36
        }

        // Fast zero-regex UTF-16 whole-word scan over the active context window.
        var matches: [NSRange] = []
        matches.reserveCapacity(16)
        var cursor = windowStart
        var inLineComment = false
        var activeQuote: unichar = 0
        // Align comment/quote state cleanly at line start of `windowStart`, capped
        // so multi-megabyte single-line minified files never scan backward to 0.
        var lineOrigin = windowStart
        let minimumLineOrigin = max(0, windowStart - 4_096)
        while lineOrigin > minimumLineOrigin && source.character(at: lineOrigin - 1) != 10 {
            lineOrigin -= 1
        }
        cursor = lineOrigin

        while cursor < windowEnd && matches.count < 200 {
            let unit = source.character(at: cursor)
            if unit == 10 {
                inLineComment = false
                activeQuote = 0
                cursor += 1
                continue
            }
            if inLineComment {
                cursor += 1
                continue
            }
            if activeQuote != 0 {
                if unit == 92 && cursor + 1 < windowEnd {
                    cursor += 2
                    continue
                }
                if unit == activeQuote {
                    activeQuote = 0
                }
                cursor += 1
                continue
            }
            if lineCommentKind == 1 && unit == 35 {
                inLineComment = true
                cursor += 1
                continue
            }
            if lineCommentKind == 2 && unit == 47 && cursor + 1 < windowEnd && source.character(at: cursor + 1) == 47 {
                inLineComment = true
                cursor += 2
                continue
            }
            if unit == 34 || unit == 96 {
                activeQuote = unit
                cursor += 1
                continue
            }
            if unit == targetUnits[0], cursor + targetLen <= windowEnd {
                let leftBoundary = cursor == 0 || !isWordUnit(source.character(at: cursor - 1))
                let rightBoundary = (cursor + targetLen == totalLen) || !isWordUnit(source.character(at: cursor + targetLen))
                if leftBoundary && rightBoundary {
                    var equal = true
                    var offset = 1
                    while offset < targetLen {
                        if source.character(at: cursor + offset) != targetUnits[offset] {
                            equal = false
                            break
                        }
                        offset += 1
                    }
                    if equal {
                        matches.append(NSRange(location: cursor, length: targetLen))
                        cursor += targetLen
                        continue
                    }
                }
            }
            cursor += 1
        }

        // Only highlight when at least one occurrence exists (skip single-occurrence noise only if desired?
        // Matching IDEA/Zed: highlight when >= 2 occurrences OR always highlight the identifier at caret).
        guard matches.count >= 2 else { return }
        for range in matches {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: symbolColor, forCharacterRange: range)
            lastCaretBackgroundRanges.append(range)
        }
    }

    private func characterRange(for range: LanguageServerRange, in source: NSString) -> NSRange? {
        let start = lineIndex.characterOffset(forLine: max(0, range.start.line)) + max(0, range.start.utf16Column)
        let end = lineIndex.characterOffset(forLine: max(0, range.end.line)) + max(0, range.end.utf16Column)
        guard start >= 0, end > start, end <= source.length else { return nil }
        return NSRange(location: start, length: end - start)
    }

    func updateCaretDecorations() {
        guard let layoutManager else { return }
        let fullLength = (string as NSString).length
        for range in lastCaretBackgroundRanges where NSMaxRange(range) <= fullLength {
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
        lastCaretBackgroundRanges = []
        guard fullLength > 0 else { return }

        let source = string as NSString
        let caret = min(selectedRange().location, source.length)

        for range in matchingBracketRanges(in: source, caret: caret) {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: bracketColor, forCharacterRange: range)
            lastCaretBackgroundRanges.append(range)
        }
        if isWebEditingAssistanceEnabled || structuredDataFormatKind == "xml",
           let fileExt = documentFileURL?.pathExtension.lowercased(),
           WebLanguageScope.tagEditableExtensions.contains(fileExt) {
            for range in WebTagEditingEngine.matchingTagRanges(in: string, caretUTF16: caret, fileExtension: fileExt)
            where NSMaxRange(range) <= source.length {
                layoutManager.addTemporaryAttribute(.backgroundColor, value: bracketColor, forCharacterRange: range)
                lastCaretBackgroundRanges.append(range)
            }
        }

        applySymbolHighlights(in: source, caret: caret, layoutManager: layoutManager)

        if !findMatchRanges.isEmpty {
            applyFindHighlights()
        }
        applyLinkHighlight()
    }

    func updateEditorDecorations() {
        guard let layoutManager else { return }
        let fullRange = NSRange(location: 0, length: string.utf16.count)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: fullRange)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: fullRange)
        layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: fullRange)
        layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: fullRange)
        removeUnusedCodeFade()
        fadedCodeRanges = []
        guard fullRange.length > 0 else {
            linkRange = nil
            return
        }

        lastCaretBackgroundRanges = []
        let source = string as NSString
        let caret = min(selectedRange().location, source.length)

        for range in matchingBracketRanges(in: source, caret: caret) {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: bracketColor, forCharacterRange: range)
            lastCaretBackgroundRanges.append(range)
        }
        if isWebEditingAssistanceEnabled || structuredDataFormatKind == "xml",
           let fileExt = documentFileURL?.pathExtension.lowercased(),
           WebLanguageScope.tagEditableExtensions.contains(fileExt) {
            for range in WebTagEditingEngine.matchingTagRanges(in: string, caretUTF16: caret, fileExtension: fileExt)
            where NSMaxRange(range) <= source.length {
                layoutManager.addTemporaryAttribute(.backgroundColor, value: bracketColor, forCharacterRange: range)
                lastCaretBackgroundRanges.append(range)
            }
        }

        applySymbolHighlights(in: source, caret: caret, layoutManager: layoutManager)

        for diagnostic in diagnostics {
            guard let range = diagnosticRange(for: diagnostic, in: source) else { continue }
            layoutManager.addTemporaryAttribute(
                .underlineStyle,
                value: NSUnderlineStyle.single.rawValue,
                forCharacterRange: range
            )
            layoutManager.addTemporaryAttribute(
                .underlineColor,
                value: diagnosticColor(for: diagnostic.severity),
                forCharacterRange: range
            )
        }

        fadedCodeRanges = diagnostics.compactMap { diagnostic in
            guard diagnostic.isUnnecessary else { return nil }
            return diagnosticRange(for: diagnostic, in: source)
        }
        applyUnusedCodeFade()
        applyCollapsedFoldForeground()

        if !findMatchRanges.isEmpty {
            // 文本可能已变化，过滤越界 range 后再应用，避免无效 range 异常
            let validRanges = findMatchRanges.filter {
                $0.location >= 0 && NSMaxRange($0) <= fullRange.length
            }
            if validRanges.count != findMatchRanges.count {
                findMatchRanges = validRanges
                currentFindMatchIndex = min(currentFindMatchIndex, max(0, validRanges.count - 1))
            }
            if !findMatchRanges.isEmpty {
                applyFindHighlights()
            }
        }
        applyLinkHighlight()
    }

    // MARK: - Find in file

    /// 重新计算匹配范围并刷新高亮，用于 Find Bar 查询或选项变化。
    /// 通过 updateEditorDecorations 统一重画，避免旧查询高亮残留。
    func updateFindMatches(query: String, options: FindInFileOptions) {
        let matcher = FindInFileMatcher(query: query, options: options)
        findMatcher = matcher
        let source = string as NSString
        let newRanges = matcher.matchRanges(in: source)
        let needsRefresh = !findMatchRanges.isEmpty || !newRanges.isEmpty
        let previousIndex = currentFindMatchIndex
        let previousRanges = findMatchRanges
        findMatchRanges = newRanges
        currentFindMatchIndex = 0
        if !newRanges.isEmpty, newRanges == previousRanges {
            // 匹配列表未变（如光标移动触发的重算），保留当前匹配位置
            currentFindMatchIndex = min(previousIndex, newRanges.count - 1)
        }
        if needsRefresh {
            updateEditorDecorations()
        }
        reportFindState(
            index: findMatchRanges.isEmpty ? -1 : currentFindMatchIndex,
            count: findMatchRanges.count
        )
    }

    /// 跳转到下一个/上一个匹配并选中。
    func navigateFind(offset: Int) {
        guard !findMatchRanges.isEmpty else { return }
        let total = findMatchRanges.count
        currentFindMatchIndex = (currentFindMatchIndex + offset + total) % total
        applyFindHighlights()
        let range = findMatchRanges[currentFindMatchIndex]
        scrollRangeToVisible(range)
        setSelectedRange(range)
        reportFindState(index: currentFindMatchIndex, count: total)
    }

    /// 替换当前匹配并自动跳到下一处：通过 insertText 进入标准输入管线，
    /// 撤销、委托回调与装饰刷新同手工编辑一致。
    func replaceNextFindMatch(replacement: String) {
        guard isEditable,
              !findMatchRanges.isEmpty,
              currentFindMatchIndex < findMatchRanges.count else { return }
        beginNativeEditScope(forceAtomic: true)
        defer { endNativeEditScope() }
        let matchRange = findMatchRanges[currentFindMatchIndex]
        let expanded = findMatcher.replacement(
            for: string as NSString,
            matchRange: matchRange,
            template: replacement
        )
        let replacedRange = NSRange(location: matchRange.location, length: (expanded as NSString).length)
        insertText(expanded, replacementRange: matchRange)
        // 跳过替换文本自身新产生的匹配，避免与替换结果死循环
        selectFindMatch(after: replacedRange)
    }

    /// 一次性替换全部匹配：shouldChangeText + NSTextStorage 批量替换 +
    /// didChangeText 一步完成，形成单个撤销步骤；之后整篇重算匹配。
    func replaceAllFindMatches(replacement: String) {
        guard isEditable, !findMatchRanges.isEmpty else { return }
        beginNativeEditScope(forceAtomic: true)
        defer { endNativeEditScope() }
        let source = string as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        let rebuilt = rebuiltTextByReplacingMatches(with: replacement, in: source)
        guard shouldChangeText(in: fullRange, replacementString: rebuilt) else { return }
        textStorage?.replaceCharacters(in: fullRange, with: rebuilt)
        didChangeText()
        let length = (string as NSString).length
        setSelectedRange(NSRange(location: min(selectedRange().location, length), length: 0))
        updateFindMatches(query: findMatcher.query, options: findMatcher.options)
    }

    private func rebuiltTextByReplacingMatches(with template: String, in source: NSString) -> String {
        let rebuilt = NSMutableString()
        var cursor = 0
        for range in findMatchRanges {
            guard range.location >= cursor else { continue }
            rebuilt.append(source.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            rebuilt.append(findMatcher.replacement(for: source, matchRange: range, template: template))
            cursor = NSMaxRange(range)
        }
        if cursor < source.length {
            rebuilt.append(source.substring(with: NSRange(location: cursor, length: source.length - cursor)))
        }
        return rebuilt as String
    }

    /// 选中替换区之后的第一个匹配；没有更靠后的匹配时从文档开头回绕，
    /// 两种情况都跳过与替换区重叠的匹配。
    private func selectFindMatch(after replacedRange: NSRange) {
        if let next = findMatchRanges.firstIndex(where: { $0.location >= NSMaxRange(replacedRange) }) {
            selectFindMatch(at: next)
            return
        }
        if let wrapped = findMatchRanges.firstIndex(where: { !Self.overlapsFindRange($0, replacedRange) }) {
            selectFindMatch(at: wrapped)
        }
    }

    private static func overlapsFindRange(_ range: NSRange, _ other: NSRange) -> Bool {
        NSIntersectionRange(range, other).length > 0
            || (range.location >= other.location && range.location < NSMaxRange(other))
    }

    private func selectFindMatch(at index: Int) {
        currentFindMatchIndex = index
        applyFindHighlights()
        let range = findMatchRanges[index]
        scrollRangeToVisible(range)
        setSelectedRange(range)
        reportFindState(index: index, count: findMatchRanges.count)
    }

    /// Publishes only meaningful find-state transitions so SwiftUI updates do
    /// not create a feedback loop through `updateNSView`.
    private func reportFindState(index: Int, count: Int) {
        if let lastReportedFindState,
           lastReportedFindState.index == index,
           lastReportedFindState.count == count {
            return
        }
        lastReportedFindState = (index, count)
        onFindStateChange?(index, count)
    }

    /// 清除匹配高亮（Find Bar 关闭时调用）。
    func clearFindHighlights() {
        findMatchRanges = []
        currentFindMatchIndex = 0
        updateEditorDecorations()
    }

    /// 文档或查询变化时同步 Find Bar 状态；Find Bar 关闭时仅清理已有高亮。
    func syncFindState(isVisible: Bool, query: String, options: FindInFileOptions) {
        if isVisible {
            updateFindMatches(query: query, options: options)
        } else if !findMatchRanges.isEmpty {
            clearFindHighlights()
        }
    }

    private func applyFindHighlights() {
        guard let layoutManager else { return }
        let matchColor = NSColor.systemYellow.withAlphaComponent(0.32)
        let currentColor = NSColor.systemOrange.withAlphaComponent(0.55)
        for (index, range) in findMatchRanges.enumerated() {
            layoutManager.addTemporaryAttribute(
                .backgroundColor,
                value: index == currentFindMatchIndex ? currentColor : matchColor,
                forCharacterRange: range
            )
        }
    }

    override func performFindPanelAction(_ sender: Any?) {
        // 系统 Edit ▸ Find 子菜单（若存在）共享此 action，靠 tag 区分：
        // 1 = Find…(⌘F)、2 = Find Next(⌘G)、3 = Find Previous(⇧⌘G)
        switch (sender as? NSMenuItem)?.tag {
        case 1:
            onFindRequested?()
        case 2:
            onFindNextRequested?()
        case 3:
            onFindPreviousRequested?()
        default:
            break
        }
    }

    private var foldAttributesDirtyAfterTextReplacement = false

    func markFoldAttributesDirtyAfterTextReplacement() {
        foldAttributesDirtyAfterTextReplacement = true
    }

    private static let foldSummaryFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
    private static let foldSummaryMeasureAttributes: [NSAttributedString.Key: Any] = [
        .font: foldSummaryFont
    ]
    private static let foldSummaryParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return style
    }()

    func updateFolds(
        regions: [JavaFoldRegion],
        collapsedIDs: Set<String>,
        snapshot: FoldVisibilitySnapshot? = nil,
        onToggle: @escaping (JavaFoldRegion) -> Void
    ) {
        syncLineIndexIfNeeded()
        let resolvedSnapshot = snapshot ?? FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: collapsedIDs,
            lineIndex: lineIndex
        )
        let previousCollapsedRanges = collapsedHiddenRanges
        foldRegions = regions
        collapsedFoldIDs = collapsedIDs
        foldVisibilitySnapshot = resolvedSnapshot
        collapsedHiddenRanges = resolvedSnapshot.mergedCollapsedCharRanges
        onToggleFold = onToggle
        if let hoveredFoldID,
           !collapsedIDs.contains(hoveredFoldID) {
            self.hoveredFoldID = nil
        }
        // Reapply temporary fold attributes whenever collapsed ranges change OR a full buffer
        // replacement (external reload / Undo) cleared AppKit's temporary layout attributes.
        let needsReapplyAfterBufferReplace = foldAttributesDirtyAfterTextReplacement
            && !collapsedHiddenRanges.isEmpty
        foldAttributesDirtyAfterTextReplacement = false
        guard previousCollapsedRanges != collapsedHiddenRanges || needsReapplyAfterBufferReplace else {
            return
        }
        guard let layoutManager else { return }
        let fullLength = string.utf16.count
        let clampedPrevious = Self.clampRanges(previousCollapsedRanges, toLength: fullLength)
        let removedRanges: [NSRange]
        let addedRanges: [NSRange]
        if needsReapplyAfterBufferReplace {
            removedRanges = clampedPrevious
            addedRanges = collapsedHiddenRanges
        } else {
            removedRanges = Self.subtractRanges(clampedPrevious, minus: collapsedHiddenRanges)
            addedRanges = Self.subtractRanges(collapsedHiddenRanges, minus: clampedPrevious)
        }
        applyFoldAttributes(removedRanges: removedRanges, addedRanges: addedRanges, fullLength: fullLength)
        if !removedRanges.isEmpty, !fadedCodeRanges.isEmpty {
            applyUnusedCodeFade()
            applyCollapsedFoldForeground()
        }

        // Expand each changed range by 1 UTF-16 unit on both ends when invalidating glyphs
        // so boundary newlines adjacent to an unchanged inner collapsed range regenerate cleanly.
        let rawDiffs = removedRanges + addedRanges
        let invalidationSources = rawDiffs.isEmpty && needsReapplyAfterBufferReplace
            ? collapsedHiddenRanges
            : rawDiffs
        let invalidationRanges = Self.mergeCollapsedRanges(
            invalidationSources.compactMap { Self.expandedRange($0, by: 1, limit: fullLength) }
        )
        for range in invalidationRanges {
            layoutManager.invalidateGlyphs(
                forCharacterRange: range,
                changeInLength: 0,
                actualCharacterRange: nil
            )
            layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        if let textContainer {
            let targetRect = enclosingScrollView?.documentVisibleRect ?? visibleRect
            if !targetRect.isEmpty {
                layoutManager.ensureLayout(forBoundingRect: targetRect, in: textContainer)
            } else {
                layoutManager.ensureLayout(
                    forCharacterRange: NSRange(location: 0, length: min(fullLength, 8_192))
                )
            }
        }
        needsDisplay = true
    }

    private func applyFoldAttributes(
        removedRanges: [NSRange],
        addedRanges: [NSRange],
        fullLength: Int
    ) {
        guard let layoutManager else { return }
        for range in removedRanges where range.location >= 0 && NSMaxRange(range) <= fullLength {
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        }
        for range in addedRanges where range.location >= 0 && NSMaxRange(range) <= fullLength {
            layoutManager.addTemporaryAttribute(
                .foregroundColor,
                value: NSColor.clear,
                forCharacterRange: range
            )
        }
    }

    private func applyCollapsedFoldForeground() {
        guard let layoutManager, !collapsedHiddenRanges.isEmpty else { return }
        let fullLength = string.utf16.count
        for range in collapsedHiddenRanges {
            guard range.location >= 0,
                  NSMaxRange(range) <= fullLength else { continue }
            layoutManager.addTemporaryAttribute(
                .foregroundColor,
                value: NSColor.clear,
                forCharacterRange: range
            )
        }
    }

    private func applyUnusedCodeFade() {
        guard let layoutManager else { return }
        for range in fadedCodeRanges {
            guard range.location >= 0,
                  NSMaxRange(range) <= string.utf16.count else { continue }
            layoutManager.addTemporaryAttribute(
                .foregroundColor,
                value: unusedCodeColor,
                forCharacterRange: range
            )
        }
    }

    private func removeUnusedCodeFade() {
        guard let layoutManager else { return }
        let fullLength = string.utf16.count
        for range in fadedCodeRanges {
            guard range.location >= 0,
                  NSMaxRange(range) <= fullLength else { continue }
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        }
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes charIndexes: UnsafePointer<Int>,
        font aFont: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        let count = glyphRange.length
        guard count > 0, !collapsedHiddenRanges.isEmpty else { return 0 }
        let firstChar = charIndexes[0]
        let lastChar = charIndexes[count - 1]

        // Binary search for the first collapsed range whose end exceeds `firstChar`.
        var low = 0
        var high = collapsedHiddenRanges.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(collapsedHiddenRanges[mid]) <= firstChar {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < collapsedHiddenRanges.count,
              collapsedHiddenRanges[low].location <= lastChar else {
            return 0
        }

        let mutableSource = textStorage?.mutableString
        let sourceLength = mutableSource?.length ?? 0

        return withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: count) { modGlyphs in
            withUnsafeTemporaryAllocation(of: NSLayoutManager.GlyphProperty.self, capacity: count) { modProps in
                guard let glyphPtr = modGlyphs.baseAddress,
                      let propPtr = modProps.baseAddress else { return 0 }
                glyphPtr.initialize(from: glyphs, count: count)
                propPtr.initialize(from: props, count: count)
                defer {
                    glyphPtr.deinitialize(count: count)
                    propPtr.deinitialize(count: count)
                }

                var rangeIndex = low
                var changed = false
                // Track the start of the current line deterministically from `lineIndex` so
                // periodic newline breaks inside a collapsed range stay stateless across
                // arbitrary AppKit `shouldGenerateGlyphs` chunk boundaries. Keeping every
                // collapsed line fragment <= ~2,048 UTF-16 units prevents `NSATSTypesetter`
                // from overflowing its internal `NSRunStorage` (~24k glyph limit).
                let firstLine = lineIndex.lineNumber(at: firstChar)
                var currentLineStart = lineIndex.characterOffset(forLine: firstLine)
                for index in 0..<count {
                    let ch = charIndexes[index]
                    let isLineTerminator: Bool
                    if props[index].contains(.controlCharacter),
                       let mutableSource,
                       ch >= 0 && ch < sourceLength {
                        let unit = mutableSource.character(at: ch)
                        isLineTerminator = (unit == 10 || unit == 13)
                    } else {
                        isLineTerminator = false
                    }

                    while rangeIndex < collapsedHiddenRanges.count
                        && NSMaxRange(collapsedHiddenRanges[rangeIndex]) <= ch {
                        rangeIndex += 1
                    }
                    if rangeIndex < collapsedHiddenRanges.count {
                        let hidden = collapsedHiddenRanges[rangeIndex]
                        let hiddenEnd = NSMaxRange(hidden)
                        if ch >= hidden.location && ch < hiddenEnd {
                            let keepLineBreak: Bool
                            if isLineTerminator {
                                if ch == hiddenEnd - 1 {
                                    keepLineBreak = true
                                } else {
                                    let clampedLineStart = max(hidden.location, currentLineStart)
                                    let startBucket = (clampedLineStart - hidden.location) >> 11
                                    let endBucket = (ch - hidden.location) >> 11
                                    keepLineBreak = endBucket > startBucket
                                }
                            } else {
                                keepLineBreak = false
                            }
                            if !keepLineBreak {
                                glyphPtr[index] = 0
                                propPtr[index] = .null
                                changed = true
                            }
                        }
                    }

                    if isLineTerminator {
                        currentLineStart = ch + 1
                    }
                }
                guard changed else { return 0 }
                layoutManager.setGlyphs(
                    glyphPtr,
                    properties: propPtr,
                    characterIndexes: charIndexes,
                    font: aFont,
                    forGlyphRange: glyphRange
                )
                return count
            }
        }
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        let characterRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        // Crush a line fragment to zero height only when its ENTIRE character range
        // lies inside a collapsed span, so a visible closing-brace line is never hidden.
        let isCollapsedLine = isRangeFullyCollapsed(characterRange)

        if isCollapsedLine {
            lineFragmentRect.pointee.size.height = 0
            lineFragmentUsedRect.pointee.size.height = 0
            baselineOffset.pointee = 0
        } else {
            baselineOffset.pointee -= MacIDEATheme.editorBaselineLift
        }
        return true
    }

    /// Merges overlapping or adjacent hidden fold ranges into sorted disjoint intervals
    /// so binary search stays exact even when nested outer + inner folds are both collapsed.
    nonisolated static func mergeCollapsedRanges(_ ranges: [NSRange]) -> [NSRange] {
        let nonEmpty = ranges.filter { $0.length > 0 }
        guard nonEmpty.count > 1 else { return nonEmpty }
        let sorted = nonEmpty.sorted { lhs, rhs in
            lhs.location != rhs.location ? lhs.location < rhs.location : lhs.length < rhs.length
        }
        var merged: [NSRange] = [sorted[0]]
        merged.reserveCapacity(sorted.count)
        for next in sorted.dropFirst() {
            var last = merged[merged.count - 1]
            let lastEnd = NSMaxRange(last)
            if next.location <= lastEnd {
                let combinedEnd = max(lastEnd, NSMaxRange(next))
                last.length = combinedEnd - last.location
                merged[merged.count - 1] = last
            } else {
                merged.append(next)
            }
        }
        return merged
    }

    /// Returns the sorted disjoint parts of `source` not covered by `subtracted`.
    /// Both inputs must be sorted disjoint non-empty ranges.
    nonisolated static func subtractRanges(_ source: [NSRange], minus subtracted: [NSRange]) -> [NSRange] {
        guard !source.isEmpty else { return [] }
        guard !subtracted.isEmpty else { return source }
        var result: [NSRange] = []
        var subIndex = 0
        for range in source where range.length > 0 {
            var cursor = range.location
            let rangeEnd = NSMaxRange(range)
            while subIndex < subtracted.count && NSMaxRange(subtracted[subIndex]) <= cursor {
                subIndex += 1
            }
            var probe = subIndex
            while probe < subtracted.count && subtracted[probe].location < rangeEnd {
                let cut = subtracted[probe]
                if cut.location > cursor {
                    result.append(NSRange(location: cursor, length: cut.location - cursor))
                }
                cursor = max(cursor, min(NSMaxRange(cut), rangeEnd))
                if cursor >= rangeEnd { break }
                probe += 1
            }
            if cursor < rangeEnd {
                result.append(NSRange(location: cursor, length: rangeEnd - cursor))
            }
        }
        return result
    }

    private static func clampRanges(_ ranges: [NSRange], toLength limit: Int) -> [NSRange] {
        guard limit > 0, !ranges.isEmpty else { return [] }
        return ranges.compactMap { range in
            let start = max(0, min(range.location, limit))
            let end = max(start, min(NSMaxRange(range), limit))
            return end > start ? NSRange(location: start, length: end - start) : nil
        }
    }

    private static func expandedRange(_ range: NSRange, by padding: Int, limit: Int) -> NSRange? {
        guard limit > 0, range.length > 0 else { return nil }
        let start = max(0, range.location - padding)
        let end = min(limit, NSMaxRange(range) + padding)
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    nonisolated static func containsLocation(_ location: Int, inMergedRanges ranges: [NSRange]) -> Bool {
        var low = 0
        var high = ranges.count
        while low < high {
            let mid = (low + high) / 2
            let range = ranges[mid]
            if location < range.location {
                high = mid
            } else if location >= NSMaxRange(range) {
                low = mid + 1
            } else {
                return true
            }
        }
        return false
    }

    private func isRangeFullyCollapsed(_ range: NSRange) -> Bool {
        guard range.length > 0, !collapsedHiddenRanges.isEmpty else { return false }
        let location = range.location
        let end = NSMaxRange(range)
        var low = 0
        var high = collapsedHiddenRanges.count
        while low < high {
            let mid = (low + high) / 2
            let hidden = collapsedHiddenRanges[mid]
            if location < hidden.location {
                high = mid
            } else if location >= NSMaxRange(hidden) {
                low = mid + 1
            } else {
                return end <= NSMaxRange(hidden)
            }
        }
        return false
    }

    /// Draws IDEA-style indentation guides for every text file. Guides are
    /// calculated from visible lines plus a bounded context window so large
    /// files do not trigger a full-document scan on every redraw.
    private func drawIndentGuides(in dirtyRect: NSRect) {
        guard showIndentGuides,
              let layoutManager,
              let textContainer,
              layoutManager.numberOfGlyphs > 0 else { return }

        guard let source = textStorage?.mutableString else { return }
        let font = self.font ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let width = max(1, indentationWidth)
        guard spaceWidth > 0 else { return }

        let containerDirtyRect = dirtyRect.offsetBy(
            dx: -textContainerOrigin.x,
            dy: -textContainerOrigin.y
        )
        let glyphRange = layoutManager.glyphRange(
            forBoundingRect: containerDirtyRect,
            in: textContainer
        )
        let firstVisibleCharacter = layoutManager.characterIndexForGlyph(at: glyphRange.location)
        let lastVisibleGlyph = min(
            max(glyphRange.location, NSMaxRange(glyphRange) - 1),
            layoutManager.numberOfGlyphs - 1
        )
        let lastVisibleCharacter = layoutManager.characterIndexForGlyph(at: lastVisibleGlyph)
        let firstVisibleLine = lineNumber(at: firstVisibleCharacter, in: source)
        let lastVisibleLine = lineNumber(at: lastVisibleCharacter, in: source)
        let maxLineIndex = max(0, lineIndex.lineCount - 1)
        let snapshot = foldVisibilitySnapshot

        // Walk backward up to 60 visible lines and forward through the viewport
        // + 60 visible lines, jumping directly past collapsed intervals in O(log C).
        var contextStartLine = min(max(0, firstVisibleLine), maxLineIndex)
        if snapshot.isLineHidden(contextStartLine) {
            contextStartLine = max(0, snapshot.previousVisibleLine(from: contextStartLine))
        }
        var backRemaining = 60
        while backRemaining > 0 && contextStartLine > 0 {
            let prev = snapshot.previousVisibleLine(from: contextStartLine - 1)
            guard prev >= 0 else { break }
            contextStartLine = prev
            backRemaining -= 1
        }

        var visibleLines: [Int] = []
        visibleLines.reserveCapacity(min(256, maxLineIndex - contextStartLine + 1))
        var probe = contextStartLine
        var trailingAfterVisible = 0
        while probe <= maxLineIndex && visibleLines.count < 512 {
            if snapshot.isLineHidden(probe) {
                probe = snapshot.nextVisibleLine(from: probe)
                continue
            }
            visibleLines.append(probe)
            if probe > lastVisibleLine {
                trailingAfterVisible += 1
                if trailingAfterVisible >= 60 { break }
            }
            probe += 1
        }
        guard !visibleLines.isEmpty else { return }

        var indentations = [Int](repeating: 0, count: visibleLines.count)
        var blankFlags = [Bool](repeating: false, count: visibleLines.count)
        for index in 0..<visibleLines.count {
            let line = visibleLines[index]
            indentations[index] = leadingIndentationColumns(forLine: line, in: source)
            blankFlags[index] = lineIsBlank(line, in: source)
        }

        // Blank lines inherit the nearest contiguous non-empty visible line's indentation,
        // resetting across collapsed gaps so guides never bridge a folded block.
        var previousNonEmpty: Int?
        for index in 0..<visibleLines.count {
            if index > 0 && visibleLines[index] != visibleLines[index - 1] + 1 {
                previousNonEmpty = nil
            }
            if blankFlags[index] {
                if let previousNonEmpty {
                    indentations[index] = indentations[previousNonEmpty]
                }
            } else {
                previousNonEmpty = index
            }
        }
        var nextNonEmpty: Int?
        for index in stride(from: visibleLines.count - 1, through: 0, by: -1) {
            if index + 1 < visibleLines.count && visibleLines[index + 1] != visibleLines[index] + 1 {
                nextNonEmpty = nil
            }
            if blankFlags[index] {
                if indentations[index] == 0, let nextNonEmpty {
                    indentations[index] = indentations[nextNonEmpty]
                }
            } else {
                nextNonEmpty = index
            }
        }

        let maximumIndentation = indentations.max() ?? 0
        guard maximumIndentation >= width else { return }
        let caretLine = lineNumber(at: min(selectedRange().location, source.length), in: source)
        let caretIndentation = leadingIndentationColumns(forLine: caretLine, in: source)

        for level in stride(from: width, through: maximumIndentation, by: width) {
            var segmentStartIndex: Int?
            for index in 0..<visibleLines.count {
                if let startIndex = segmentStartIndex,
                   index > 0 && visibleLines[index] != visibleLines[index - 1] + 1 {
                    drawIndentGuide(
                        level: level,
                        startLine: visibleLines[startIndex],
                        endLine: visibleLines[index - 1],
                        source: source,
                        spaceWidth: spaceWidth,
                        isActive: caretIndentation >= level,
                        dirtyRect: dirtyRect,
                        layoutManager: layoutManager
                    )
                    segmentStartIndex = nil
                }
                let qualifies = indentations[index] >= level
                if qualifies, segmentStartIndex == nil {
                    segmentStartIndex = index
                }
                let isLast = index == visibleLines.count - 1
                if !qualifies || isLast {
                    guard let startIndex = segmentStartIndex else { continue }
                    let endIndex = qualifies && isLast ? index : index - 1
                    drawIndentGuide(
                        level: level,
                        startLine: visibleLines[startIndex],
                        endLine: visibleLines[endIndex],
                        source: source,
                        spaceWidth: spaceWidth,
                        isActive: caretIndentation >= level,
                        dirtyRect: dirtyRect,
                        layoutManager: layoutManager
                    )
                    segmentStartIndex = nil
                }
            }
        }
    }

    private func drawIndentGuide(
        level: Int,
        startLine: Int,
        endLine: Int,
        source: NSString,
        spaceWidth: CGFloat,
        isActive: Bool,
        dirtyRect: NSRect,
        layoutManager: NSLayoutManager
    ) {
        guard startLine <= endLine,
              let firstRect = lineFragmentRect(forLine: startLine, in: source, layoutManager: layoutManager),
              let lastRect = lineFragmentRect(forLine: endLine, in: source, layoutManager: layoutManager) else { return }
        let x = textContainerOrigin.x + CGFloat(level) * spaceWidth
        let y1 = textContainerOrigin.y + firstRect.minY + 2
        let y2 = textContainerOrigin.y + lastRect.maxY - 2
        let guideRect = NSRect(x: x - 1, y: y1, width: 2, height: max(0, y2 - y1))
        guard guideRect.intersects(dirtyRect.insetBy(dx: -2, dy: -2)) else { return }

        (isActive ? activeGuideColor : guideColor).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        path.move(to: NSPoint(x: x, y: y1))
        path.line(to: NSPoint(x: x, y: y2))
        path.stroke()
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawExecutionLineBackground(in: rect)
        drawCurrentLineBackground(in: rect)
        drawIndentGuides(in: rect)
        drawRightMarginGuide(in: rect)
    }

    private func drawRightMarginGuide(in rect: NSRect) {
        guard showRightMargin, rightMarginColumn > 0 else { return }
        let editorFont = self.font ?? MacIDEATheme.editorFont(size: 13)
        let advance = (" " as NSString).size(withAttributes: [.font: editorFont]).width
        guard advance > 0 else { return }
        let padding = textContainer?.lineFragmentPadding ?? EditorLayoutMetrics.lineFragmentPadding
        let x = floor(textContainerOrigin.x + padding + CGFloat(rightMarginColumn) * advance) + 0.5
        guard x >= rect.minX - 1, x <= rect.maxX + 1 else { return }
        appliedPalette.gutterDivider.withAlphaComponent(0.75).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        path.move(to: NSPoint(x: x, y: rect.minY))
        path.line(to: NSPoint(x: x, y: rect.maxY))
        path.stroke()
    }

    func updateCurrentExecutionLine(_ line: Int?) {
        let normalizedLine = line.map { max(0, $0 - 1) }
        guard currentExecutionLine != normalizedLine else { return }
        currentExecutionLine = normalizedLine
        needsDisplay = true
    }

    private func drawExecutionLineBackground(in rect: NSRect) {
        guard let currentExecutionLine,
              let layoutManager,
              layoutManager.numberOfGlyphs > 0,
              let lineRect = lineFragmentRect(
                  forLine: currentExecutionLine,
                  in: textStorage?.mutableString ?? "",
                  layoutManager: layoutManager
              ) else { return }
        let executionRect = NSRect(
            x: 0,
            y: textContainerOrigin.y + lineRect.minY,
            width: bounds.width,
            height: lineRect.height
        )
        guard executionRect.intersects(rect) else { return }
        executionLineColor.setFill()
        executionRect.intersection(rect).fill()
    }

    private func drawCurrentLineBackground(in rect: NSRect) {
        guard highlightCurrentLine else { return }
        let visibleEditorRect = enclosingScrollView.map {
            convert($0.contentView.bounds, from: $0.contentView).intersection(bounds)
        } ?? bounds
        func paint(_ fragment: NSRect) {
            let inset = EditorLayoutMetrics.currentLineHorizontalInset
            let highlight = NSRect(x: visibleEditorRect.minX + inset, y: fragment.minY,
                                   width: max(0, visibleEditorRect.width - inset * 2), height: fragment.height)
            guard highlight.intersects(rect) else { return }
            currentLineColor.setFill()
            highlight.intersection(rect).fill()
        }
        guard isSoftWrapEnabled, let layoutManager, layoutManager.numberOfGlyphs > 0 else {
            if let fragment = insertionPointRect() { paint(fragment) }
            return
        }
        guard let source = textStorage?.mutableString else { return }
        let location = min(selectedRange().location, source.length)
        let lineRange = source.lineRange(for: NSRange(location: location, length: 0))
        let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
        guard glyphRange.length > 0, glyphRange.location < layoutManager.numberOfGlyphs else {
            if let fragment = insertionPointRect() { paint(fragment) }
            return
        }
        var glyphIndex = glyphRange.location
        while glyphIndex < NSMaxRange(glyphRange) {
            var fragmentGlyphRange = NSRange()
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &fragmentGlyphRange)
            paint(fragment.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y))
            let next = NSMaxRange(fragmentGlyphRange)
            guard next > glyphIndex else { break }
            glyphIndex = next
        }
    }

    private func lineFragmentRect(
        forLine line: Int,
        in source: NSString,
        layoutManager: NSLayoutManager
    ) -> NSRect? {
        guard layoutManager.numberOfGlyphs > 0, source.length > 0 else { return nil }
        let offset = min(max(0, characterOffset(forLine: line, in: source)), source.length - 1)
        let glyphIndex = min(layoutManager.glyphIndexForCharacter(at: offset), layoutManager.numberOfGlyphs - 1)
        return layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
    }

    private func leadingIndentationColumns(forLine line: Int, in source: NSString) -> Int {
        let lineRange = lineIndex.lineRange(forLine: line)
        var columns = 0
        for index in lineRange.location..<NSMaxRange(lineRange) {
            switch source.character(at: index) {
            case 32:
                columns += 1
            case 9:
                let width = max(1, indentationWidth)
                columns += width - (columns % width)
            default:
                return columns
            }
        }
        return columns
    }

    private func foldSummaryLabel(for region: JavaFoldRegion) -> String {
        guard let raw = region.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return "..."
        }
        if raw.count <= 36 { return raw }
        return String(raw.prefix(35)) + "…"
    }

    func foldSummaryRect(for region: JavaFoldRegion) -> NSRect? {
        guard let layoutManager, let textContainer, layoutManager.numberOfGlyphs > 0 else { return nil }
        let source = string as NSString
        guard source.length > 0 else { return nil }
        let lineRange = lineIndex.lineRange(forLine: region.startLine)
        guard lineRange.location < source.length else { return nil }
        var contentEnd = min(NSMaxRange(lineRange), source.length)
        while contentEnd > lineRange.location,
              [10, 13].contains(source.character(at: contentEnd - 1)) { contentEnd -= 1 }
        guard contentEnd > lineRange.location else { return nil }
        let contentRange = NSRange(location: lineRange.location, length: contentEnd - lineRange.location)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: contentRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }
        let contentRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        let lastGlyph = min(max(glyphRange.location, NSMaxRange(glyphRange) - 1), layoutManager.numberOfGlyphs - 1)
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
        guard lineRect.height > 0 else { return nil }
        let label = foldSummaryLabel(for: region) as NSString
        let measuredWidth = ceil(label.size(withAttributes: Self.foldSummaryMeasureAttributes).width)
        let pillWidth = min(max(28, measuredWidth + 12), 184)
        let originX = min(max(4, bounds.width - pillWidth - 6), textContainerOrigin.x + contentRect.maxX + 7)
        return NSRect(
            x: originX,
            y: textContainerOrigin.y + lineRect.minY,
            width: pillWidth,
            height: lineRect.height
        )
    }

    func collapsedFoldSummaryMaxX(forLine line: Int) -> CGFloat? {
        foldVisibilitySnapshot.visibleCollapsedRegions(in: line...line).compactMap { region -> CGFloat? in
            foldSummaryRect(for: region)?.maxX
        }.max()
    }

    private func visibleLineRange(forDirtyRect dirtyRect: NSRect) -> ClosedRange<Int>? {
        guard let layoutManager,
              let textContainer,
              layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerDirtyRect = dirtyRect.offsetBy(
            dx: -textContainerOrigin.x,
            dy: -textContainerOrigin.y
        )
        let glyphRange = layoutManager.glyphRange(
            forBoundingRect: containerDirtyRect,
            in: textContainer
        )
        guard glyphRange.length > 0 else { return nil }
        let firstGlyph = min(glyphRange.location, layoutManager.numberOfGlyphs - 1)
        let lastGlyph = min(NSMaxRange(glyphRange) - 1, layoutManager.numberOfGlyphs - 1)
        let firstLine = lineIndex.lineNumber(at: layoutManager.characterIndexForGlyph(at: firstGlyph))
        let lastLine = lineIndex.lineNumber(at: layoutManager.characterIndexForGlyph(at: lastGlyph))
        return min(firstLine, lastLine)...max(firstLine, lastLine)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let palette = appliedPalette
        if whitespaceVisibility != .none {
            drawWhitespaceMarkers(in: dirtyRect, palette: palette)
        }
        if !foldVisibilitySnapshot.visibleCollapsedRegions.isEmpty,
           let visibleLines = visibleLineRange(forDirtyRect: dirtyRect) {
            let visibleCollapsed = foldVisibilitySnapshot.visibleCollapsedRegions(in: visibleLines)
            if !visibleCollapsed.isEmpty {
                let normalFill = palette.foldHover.withAlphaComponent(palette.effectiveIsDark ? 0.28 : 0.20)
                let hoveredFill = palette.selection.withAlphaComponent(palette.effectiveIsDark ? 0.55 : 0.40)
                let normalStroke = palette.gutterDivider.withAlphaComponent(0.85)
                let hoveredStroke = palette.link.withAlphaComponent(0.65)
                let normalAttributes: [NSAttributedString.Key: Any] = [
                    .font: Self.foldSummaryFont,
                    .foregroundColor: palette.unusedCode,
                    .paragraphStyle: Self.foldSummaryParagraphStyle
                ]
                let hoveredAttributes: [NSAttributedString.Key: Any] = [
                    .font: Self.foldSummaryFont,
                    .foregroundColor: palette.text,
                    .paragraphStyle: Self.foldSummaryParagraphStyle
                ]
                for region in visibleCollapsed {
                    guard let rect = foldSummaryRect(for: region), rect.intersects(dirtyRect) else { continue }
                    let pillRect = rect.insetBy(dx: 0, dy: 1)
                    let path = NSBezierPath(roundedRect: pillRect, xRadius: 3.5, yRadius: 3.5)
                    let isHovered = hoveredFoldID == region.id
                    (isHovered ? hoveredFill : normalFill).setFill()
                    path.fill()
                    (isHovered ? hoveredStroke : normalStroke).setStroke()
                    path.lineWidth = 0.75
                    path.stroke()
                    let label = foldSummaryLabel(for: region) as NSString
                    let attributes = isHovered ? hoveredAttributes : normalAttributes
                    let labelHeight = label.size(withAttributes: attributes).height
                    label.draw(
                        in: NSRect(
                            x: pillRect.minX + 3,
                            y: pillRect.midY - labelHeight / 2,
                            width: max(1, pillRect.width - 6),
                            height: labelHeight
                        ),
                        withAttributes: attributes
                    )
                }
            }
        }
        if let ghost = ghostSuggestionText,
           !ghost.isEmpty,
           !hasMarkedText(),
           !completionPopup.isVisible,
           let anchor = ghostSuggestionAnchorOffset,
           selectedRange().length == 0,
           selectedRange().location == anchor,
           let caretRect = insertionPointRect() {
            let firstLine = ghost.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            if !firstLine.isEmpty {
                let ghostFont = font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
                let ghostAttributes: [NSAttributedString.Key: Any] = [
                    .font: ghostFont,
                    .foregroundColor: palette.unusedCode.withAlphaComponent(palette.effectiveIsDark ? 0.72 : 0.65)
                ]
                let drawPoint = NSPoint(x: caretRect.maxX + 1, y: caretRect.minY)
                (firstLine as NSString).draw(at: drawPoint, withAttributes: ghostAttributes)
            }
        }
    }

    private func insertionPointRect() -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }

        let sourceLength = string.utf16.count
        let location = min(selectedRange().location, sourceLength)
        let fallbackLineHeight = layoutManager.defaultLineHeight(
            for: font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        )
        let containerRect = EditorCaretGeometry.rect(
            at: location,
            sourceLength: sourceLength,
            layoutManager: layoutManager,
            textContainer: textContainer,
            fallbackLineHeight: fallbackLineHeight
        )
        return containerRect.offsetBy(
            dx: textContainerOrigin.x,
            dy: textContainerOrigin.y
        )
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let region = foldSummaryRegion(at: point) {
            onToggleFold?(region)
            return
        }

        if hasNavigationModifier(event.modifierFlags) {
            updateLinkHighlight(at: point)
            if let linkRange,
               let characterIndex = characterIndex(at: point),
               NSLocationInRange(characterIndex, linkRange) {
                if let webTarget = activeWebLinkTarget {
                    onOpenWebDocumentLink?(webTarget)
                    return
                }
                let (line, column) = lineAndColumn(for: linkRange.location)
                onNavigateToSymbol?(line, column)
                return
            }
        }
        super.mouseDown(with: event)
    }

    // MARK: - Cmd/Ctrl symbol navigation

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [
                .mouseMoved,
                .mouseEnteredAndExited,
                .cursorUpdate,
                .activeAlways,
                .inVisibleRect
            ],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowFocusDidChange), name: name, object: window
                )
            }
        }
        windowFocusDidChange()
        updateTrackingAreas()
        onWindowAttached?()
    }

    @objc private func windowFocusDidChange() {
        if window?.isKeyWindow != true { clearLinkHighlight() }
        // AppKit owns caret timing and selection geometry. Repaint on native
        // focus changes even when the editor receives no new text or layout.
        updateInsertionPointStateAndRestartTimer(true)
        needsDisplay = true
    }

    private var isAnyNavigationEnabled: Bool {
        isLanguageNavigationEnabled
            || (isWebEditingAssistanceEnabled && documentFileURL.map(WebLanguageScope.isWebLinkEligible) == true)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window,
              isEditorHitTarget(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) else {
            return
        }
        guard isAnyNavigationEnabled, hasNavigationModifier(event.modifierFlags) else {
            clearLinkHighlight()
            NSCursor.iBeam.set()
            return
        }
        updateLinkHighlight(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        let point = convert(event.locationInWindow, from: nil)
        guard isEditorHitTarget(at: point) else {
            return
        }
        let summaryRegion = foldSummaryRegion(at: point)
        updateFoldHover(to: summaryRegion?.id)
        if summaryRegion != nil {
            NSCursor.pointingHand.set()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isEditorHitTarget(at: point) else {
            return
        }
        let summaryRegion = foldSummaryRegion(at: point)
        updateFoldHover(to: summaryRegion?.id)
        if summaryRegion != nil {
            clearDebugHover()
            cancelLanguageDwellHover()
            NSCursor.pointingHand.set()
            return
        }
        if hitTest(point) is CodeVisionLinkButton {
            clearDebugHover()
            cancelLanguageDwellHover()
            NSCursor.pointingHand.set()
            return
        }
        if isAnyNavigationEnabled,
           hasNavigationModifier(event.modifierFlags) {
            updateLinkHighlight(at: point)
            if linkRange != nil {
                clearDebugHover()
                cancelLanguageDwellHover()
                return
            }
        }
        if isDebugHoverEnabled {
            cancelLanguageDwellHover()
            updateDebugHover(at: point)
        } else {
            clearDebugHover()
            updateLanguageDwellHover(at: point)
        }
        NSCursor.iBeam.set()
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard isEditorHitTarget(at: point) else {
            return
        }
        if foldSummaryRegion(at: point) != nil {
            NSCursor.pointingHand.set()
            return
        }
        if hitTest(point) is CodeVisionLinkButton {
            NSCursor.pointingHand.set()
            return
        }
        NSCursor.iBeam.set()
    }

    private func isEditorHitTarget(at point: NSPoint) -> Bool {
        guard let contentView = window?.contentView,
              let hitView = contentView.hitTest(convert(point, to: contentView)) else {
            return false
        }
        return hitView === self || hitView.isDescendant(of: self)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        updateFoldHover(to: nil)
        clearLinkHighlight()
        clearDebugHover()
        cancelLanguageDwellHover()
    }

    override func resignFirstResponder() -> Bool {
        updateFoldHover(to: nil)
        clearLinkHighlight()
        clearDebugHover()
        cancelLanguageDwellHover()
        completionPopup.dismiss()
        signatureHelpPanel.dismiss()
        autoCompletionTask?.cancel()
        let resigned = super.resignFirstResponder()
        if resigned {
            needsDisplay = true
        }
        return resigned
    }

    override func becomeFirstResponder() -> Bool {
        let becameFirstResponder = super.becomeFirstResponder()
        if becameFirstResponder {
            updateInsertionPointStateAndRestartTimer(true)
            needsDisplay = true
        }
        return becameFirstResponder
    }

    func foldSummaryRegion(at point: NSPoint) -> JavaFoldRegion? {
        guard !foldVisibilitySnapshot.visibleCollapsedRegions.isEmpty,
              let layoutManager,
              let textContainer,
              layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerY = point.y - textContainerOrigin.y
        let stripRect = NSRect(
            x: 0,
            y: max(0, containerY - 1),
            width: max(1, textContainer.containerSize.width),
            height: 2
        )
        let glyphRange = layoutManager.glyphRange(forBoundingRect: stripRect, in: textContainer)
        guard glyphRange.length > 0 else { return nil }
        let firstGlyph = min(glyphRange.location, layoutManager.numberOfGlyphs - 1)
        let lastGlyph = min(NSMaxRange(glyphRange) - 1, layoutManager.numberOfGlyphs - 1)
        let firstLine = lineIndex.lineNumber(at: layoutManager.characterIndexForGlyph(at: firstGlyph))
        let lastLine = lineIndex.lineNumber(at: layoutManager.characterIndexForGlyph(at: lastGlyph))
        let lineSpan = min(firstLine, lastLine)...max(firstLine, lastLine)
        for region in foldVisibilitySnapshot.visibleCollapsedRegions(in: lineSpan) {
            if foldSummaryRect(for: region)?.contains(point) == true {
                return region
            }
        }
        return nil
    }

    private func updateFoldHover(to nextID: String?) {
        guard hoveredFoldID != nextID else { return }
        hoveredFoldID = nextID
        needsDisplay = true
    }

    private func updateLinkHighlight(at point: NSPoint) {
        guard isAnyNavigationEnabled,
              let resolved = resolveLinkAtPoint(point) else {
            activeWebLinkTarget = nil
            clearLinkHighlight()
            NSCursor.iBeam.set()
            return
        }
        activeWebLinkTarget = resolved.webTarget
        guard linkRange != resolved.range else {
            NSCursor.pointingHand.set()
            return
        }
        linkRange = resolved.range
        updateEditorDecorations()
        NSCursor.pointingHand.set()
    }

    private func clearLinkHighlight() {
        // Cleanup also runs after the pointer leaves or the window loses focus.
        // Only pointer handlers that still own the hit target may change its cursor.
        activeWebLinkTarget = nil
        guard linkRange != nil else { return }
        linkRange = nil
        updateEditorDecorations()
    }

    private func applyLinkHighlight() {
        guard isAnyNavigationEnabled,
              let linkRange,
              linkRange.location >= 0,
              NSMaxRange(linkRange) <= string.utf16.count,
              let layoutManager else { return }
        layoutManager.addTemporaryAttribute(
            .foregroundColor,
            value: linkColor,
            forCharacterRange: linkRange
        )
        layoutManager.addTemporaryAttribute(
            .underlineStyle,
            value: NSUnderlineStyle.single.rawValue,
            forCharacterRange: linkRange
        )
        layoutManager.addTemporaryAttribute(
            .underlineColor,
            value: linkColor,
            forCharacterRange: linkRange
        )
    }

    private func resolveLinkAtPoint(_ point: NSPoint) -> (range: NSRange, webTarget: WebDocumentLinkResolver.Target?)? {
        guard let characterIndex = characterIndex(at: point),
              let layoutManager,
              let textContainer else { return nil }
        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        if isWebEditingAssistanceEnabled,
           let documentFileURL,
           let webLink = WebDocumentLinkResolver.link(
               in: string,
               atUTF16Index: characterIndex,
               documentURL: documentFileURL,
               workspaceRootURL: workspaceRootURL,
               fileExists: { FileManager.default.fileExists(atPath: $0.path) }
           ) {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: webLink.utf16Range, actualCharacterRange: nil)
            let glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            if glyphRect.insetBy(dx: -2, dy: -2).contains(containerPoint) {
                return (webLink.utf16Range, webLink.target)
            }
        }
        guard isLanguageNavigationEnabled else { return nil }
        let source = string as NSString
        guard let identifier = identifier(at: characterIndex, in: source) else { return nil }
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: identifier.range,
            actualCharacterRange: nil
        )
        let glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        guard glyphRect.insetBy(dx: -2, dy: -2).contains(containerPoint) else { return nil }
        return (identifier.range, nil)
    }

    private func characterIndex(at point: NSPoint) -> Int? {
        guard let layoutManager,
              let textContainer,
              layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        guard glyphIndex >= 0, glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyphIndex)
    }

    private func hasNavigationModifier(_ flags: NSEvent.ModifierFlags) -> Bool {
        let mask = flags.intersection(.deviceIndependentFlagsMask)
        return mask.contains(.command) || mask.contains(.control)
    }

    private func lineAndColumn(for location: Int) -> (line: Int, column: Int) {
        let source = string as NSString
        let safeLocation = min(max(0, location), source.length)
        let line = lineIndex.lineNumber(at: safeLocation)
        let lineStart = lineIndex.characterOffset(forLine: line)
        return (line, safeLocation - lineStart)
    }

    private func lineIsBlank(_ line: Int, in source: NSString) -> Bool {
        let range = lineIndex.lineRange(forLine: line)
        for index in range.location..<NSMaxRange(range) {
            let character = source.character(at: index)
            if character != 9, character != 10, character != 13, character != 32 {
                return false
            }
        }
        return true
    }

    private func diagnosticRange(for diagnostic: EditorDiagnostic, in source: NSString) -> NSRange? {
        guard source.length > 0 else { return nil }
        let lastLine = max(0, lineIndex.lineCount - 1)
        let startLine = min(max(0, diagnostic.line), lastLine)
        let endLine = min(max(startLine, diagnostic.endLine), lastLine)
        let start = characterOffset(forLine: startLine, column: diagnostic.utf16Column, in: source)
        var end = characterOffset(forLine: endLine, column: diagnostic.endUTF16Column, in: source)
        if end <= start { end = min(source.length, start + 1) }
        guard start < source.length, end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private func characterOffset(forLine line: Int, column: Int, in source: NSString) -> Int {
        let lineStart = characterOffset(forLine: line, in: source)
        let lineRange = lineIndex.lineRange(forLine: line)
        return min(NSMaxRange(lineRange), lineStart + max(0, column))
    }

    func lineCount() -> Int {
        lineIndex.lineCount
    }

    private func diagnosticColor(for severity: DiagnosticSeverity) -> NSColor {
        switch severity {
        case .unknown: appliedPalette.diagnosticHint
        case .error: appliedPalette.diagnosticError
        case .warning: appliedPalette.diagnosticWarning
        case .information: appliedPalette.diagnosticInfo
        case .hint: appliedPalette.diagnosticHint
        }
    }

    private func matchingBracketRanges(in source: NSString, caret: Int) -> [NSRange] {
        let candidates = [caret, caret - 1].filter { $0 >= 0 && $0 < source.length }
        let pairs: [unichar: (unichar, Int)] = [
            40: (41, 1), 91: (93, 1), 123: (125, 1),
            41: (40, -1), 93: (91, -1), 125: (123, -1)
        ]
        for position in candidates {
            let character = source.character(at: position)
            guard let (match, direction) = pairs[character] else { continue }
            var depth = 0
            var index = position
            var steps = 0
            let maxScanSteps = 65_536
            while steps < maxScanSteps {
                steps += 1
                index += direction
                guard index >= 0, index < source.length else { break }
                let next = source.character(at: index)
                if next == character { depth += 1 }
                if next == match {
                    if depth == 0 {
                        return [NSRange(location: position, length: 1), NSRange(location: index, length: 1)]
                    }
                    depth -= 1
                }
            }
        }
        return []
    }

    func matchingBracketTarget(at caret: Int) -> Int? {
        let source = string as NSString
        let matches = matchingBracketRanges(in: source, caret: caret)
        guard matches.count == 2 else { return nil }
        let first = matches[0].location
        let second = matches[1].location
        if caret == first || caret == first + 1 {
            return second
        }
        return first
    }

    private func identifier(at caret: Int, in source: NSString) -> (text: String, range: NSRange)? {
        guard source.length > 0 else { return nil }
        let characterSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_$"))
        var location = min(caret, source.length - 1)
        // NSString offsets address UTF-16 code units. A surrogate beside the
        // caret is not an independent scalar and must not be force-unwrapped.
        if UnicodeScalar(source.character(at: location)).map(characterSet.contains) != true, location > 0 {
            location -= 1
        }
        guard let scalar = UnicodeScalar(source.character(at: location)),
              characterSet.contains(scalar) else { return nil }
        var start = location
        var end = location + 1
        while start > 0,
              let scalar = UnicodeScalar(source.character(at: start - 1)),
              characterSet.contains(scalar) { start -= 1 }
        while end < source.length,
              let scalar = UnicodeScalar(source.character(at: end)),
              characterSet.contains(scalar) { end += 1 }
        let range = NSRange(location: start, length: end - start)
        let text = source.substring(with: range)
        guard text.first?.isLetter == true || text.first == "_" || text.first == "$" else { return nil }
        return (text, range)
    }

    private func updateDebugHover(at point: NSPoint) {
        guard isDebugHoverEnabled,
              let characterIndex = characterIndex(at: point),
              let resolved = DebugHoverExpressionResolver.expression(
                  at: characterIndex,
                  in: string as NSString
              ),
              let layoutManager,
              let textContainer else {
            clearDebugHover()
            return
        }
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: resolved.1,
            actualCharacterRange: nil
        )
        let glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        guard glyphRect.insetBy(dx: -2, dy: -2).contains(containerPoint) else {
            clearDebugHover()
            return
        }
        if pendingDebugHover?.expression == resolved.0,
           pendingDebugHover?.range == resolved.1 { return }
        debugHoverWorkItem?.cancel()
        debugHoverPopover?.close()
        pendingDebugHover = (resolved.0, resolved.1)
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.pendingDebugHover?.expression == resolved.0,
                  self.pendingDebugHover?.range == resolved.1 else { return }
            self.onDebugHover?(resolved.0) { [weak self] value in
                guard let self,
                      let value,
                      self.pendingDebugHover?.expression == resolved.0,
                      self.pendingDebugHover?.range == resolved.1 else { return }
                self.presentDebugHover(value, range: resolved.1)
            }
        }
        debugHoverWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: workItem)
    }

    private func presentDebugHover(_ value: String, range: NSRange) {
        guard let layoutManager, let textContainer else { return }
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: range,
            actualCharacterRange: nil
        )
        var anchor = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        anchor.origin.x += textContainerOrigin.x
        anchor.origin.y += textContainerOrigin.y
        let isDark = appliedDarkAppearance ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.textColor = MacIDEATheme.nsColor(.primaryText, isDark: isDark)
        label.maximumNumberOfLines = 6
        label.preferredMaxLayoutWidth = 420
        let controller = NSViewController()
        let container = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])
        container.wantsLayer = true
        container.layer?.backgroundColor = MacIDEATheme.nsColor(.popupBackground, isDark: isDark).cgColor
        controller.view = container
        let fittingSize = label.fittingSize
        controller.preferredContentSize = NSSize(
            width: min(440, fittingSize.width + 20),
            height: min(140, fittingSize.height + 16)
        )
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = controller
        popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
        debugHoverPopover = popover
    }

    private func clearDebugHover() {
        debugHoverWorkItem?.cancel()
        debugHoverWorkItem = nil
        pendingDebugHover = nil
        debugHoverPopover?.close()
        debugHoverPopover = nil
    }

    private func drawWhitespaceMarkers(in dirtyRect: NSRect, palette: CodeEditorPalette) {
        guard whitespaceVisibility != .none,
              let layoutManager,
              layoutManager.numberOfGlyphs > 0 else { return }
        let selection = selectedRange()
        if whitespaceVisibility == .selection, selection.length == 0 {
            return
        }
        guard let visibleLines = visibleLineRange(forDirtyRect: dirtyRect) else { return }
        guard let source = textStorage?.mutableString else { return }
        guard source.length > 0 else { return }
        let markerColor = palette.unusedCode.withAlphaComponent(palette.effectiveIsDark ? 0.45 : 0.42)
        markerColor.setFill()
        markerColor.setStroke()
        let selectionEnd = NSMaxRange(selection)
        let maxCharsPerLine = 512

        for line in visibleLines {
            if foldVisibilitySnapshot.isLineHidden(line) { continue }
            let lineRange = lineIndex.lineRange(forLine: line)
            guard lineRange.location < source.length, lineRange.length > 0 else { continue }
            let scanStart: Int
            let scanEnd: Int
            if whitespaceVisibility == .selection {
                scanStart = max(lineRange.location, selection.location)
                scanEnd = min(NSMaxRange(lineRange), selectionEnd)
                guard scanStart < scanEnd else { continue }
            } else {
                scanStart = lineRange.location
                scanEnd = min(NSMaxRange(lineRange), lineRange.location + maxCharsPerLine)
            }
            for charIndex in scanStart..<scanEnd {
                let unit = source.character(at: charIndex)
                guard unit == 32 || unit == 9 else { continue }
                let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
                guard glyphIndex < layoutManager.numberOfGlyphs else { continue }
                if layoutManager.propertyForGlyph(at: glyphIndex).contains(.null) { continue }
                let lineFragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let glyphLocation = layoutManager.location(forGlyphAt: glyphIndex)
                let x = textContainerOrigin.x + lineFragment.minX + glyphLocation.x
                let midY = textContainerOrigin.y + lineFragment.midY
                guard midY >= dirtyRect.minY - 6 && midY <= dirtyRect.maxY + 6 else { continue }
                if unit == 32 {
                    let dotX = x + max(1.5, ((self.font?.pointSize ?? 13) * 0.28))
                    NSBezierPath(ovalIn: NSRect(x: dotX, y: midY - 1, width: 2, height: 2)).fill()
                } else {
                    let arrowPath = NSBezierPath()
                    arrowPath.lineWidth = 1
                    let startX = x + 2
                    let endX = x + max(7, (self.font?.pointSize ?? 13) * 0.75)
                    arrowPath.move(to: NSPoint(x: startX, y: midY))
                    arrowPath.line(to: NSPoint(x: endX, y: midY))
                    arrowPath.move(to: NSPoint(x: endX - 2.5, y: midY - 2.5))
                    arrowPath.line(to: NSPoint(x: endX, y: midY))
                    arrowPath.line(to: NSPoint(x: endX - 2.5, y: midY + 2.5))
                    arrowPath.stroke()
                }
            }
        }
    }

    private func updateLanguageDwellHover(at point: NSPoint) {
        guard showQuickDocOnHover,
              languageServerFeatures.contains(.hover),
              !hasMarkedText(),
              !completionPopup.isVisible,
              !inlineRenamePanel.isVisible,
              let onHoverDwell,
              let characterIndex = characterIndex(at: point),
              let ident = identifier(at: characterIndex, in: string as NSString),
              let layoutManager,
              let textContainer else {
            cancelLanguageDwellHover()
            return
        }
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: ident.range,
            actualCharacterRange: nil
        )
        let glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        guard glyphRect.insetBy(dx: -2, dy: -2).contains(containerPoint) else {
            cancelLanguageDwellHover()
            return
        }
        if pendingLanguageHoverRange == ident.range { return }
        cancelLanguageDwellHover()
        pendingLanguageHoverRange = ident.range
        let expectedTextRevision = completionTextRevision
        let position = languageServerPosition(at: ident.range.location)
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.pendingLanguageHoverRange == ident.range,
                  self.completionTextRevision == expectedTextRevision,
                  !self.completionPopup.isVisible,
                  !self.inlineRenamePanel.isVisible,
                  !self.hasMarkedText() else { return }
            onHoverDwell(position.line, position.utf16Column) { [weak self] hover in
                guard let self,
                      let hover,
                      self.pendingLanguageHoverRange == ident.range,
                      self.completionTextRevision == expectedTextRevision else { return }
                let trimmed = hover.contents.trimmingCharacters(in: .whitespacesAndNewlines)
                // Suppress bare `` `identifier` `` fallback stubs on passive mouse dwell;
                // explicit Quick Documentation (F1) continues to display them.
                guard !trimmed.isEmpty, trimmed != "`\(ident.text)`" else { return }
                let anchor = self.rectForCharacterRange(ident.range)
                self.presentLanguageHover(hover, anchorRect: anchor)
            }
        }
        languageHoverWorkItem = workItem
        let delaySeconds = max(0.15, Double(quickDocHoverDelayMs) / 1000.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: workItem)
    }

    private func cancelLanguageDwellHover() {
        languageHoverWorkItem?.cancel()
        languageHoverWorkItem = nil
        pendingLanguageHoverRange = nil
    }

    private func enclosingCodeScope(at caret: Int, in source: NSString) -> NSRange? {
        var start: Int?
        var depth = 0
        if caret > 0 {
            for index in stride(from: min(caret - 1, source.length - 1), through: 0, by: -1) {
                let character = source.character(at: index)
                if character == 125 { depth += 1 }
                if character == 123 {
                    if depth == 0 {
                        start = index
                        break
                    }
                    depth -= 1
                }
            }
        }
        guard let start else { return nil }
        depth = 0
        for index in start..<source.length {
            let character = source.character(at: index)
            if character == 123 { depth += 1 }
            if character == 125 {
                depth -= 1
                if depth == 0 {
                    return NSRange(location: start, length: index - start + 1)
                }
            }
        }
        return nil
    }

    override func insertTab(_ sender: Any?) {
        if !hasMarkedText(),
           isEditable,
           !completionPopup.isVisible,
           selectedRange().length == 0,
           isWebEditingAssistanceEnabled,
           let fileExt = documentFileURL?.pathExtension.lowercased(),
           let expansion = WebEmmetExpander.expand(
               in: string,
               caretUTF16: selectedRange().location,
               fileExtension: fileExt,
               indentUnit: indentUnit
           ) {
            beginNativeEditScope(forceAtomic: true)
            defer { endNativeEditScope() }
            super.insertText(expansion.insertion, replacementRange: expansion.replaceRange)
            setSelectedRange(NSRange(location: expansion.replaceRange.location + expansion.caretOffsetUTF16, length: 0))
            completionTextRevision &+= 1
            return
        }
        insertText(indentUnit, replacementRange: selectedRange())
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if let layoutManager, let textContainer {
            let point = convert(event.locationInWindow, from: nil)
            let containerPoint = NSPoint(
                x: point.x - textContainerOrigin.x,
                y: point.y - textContainerOrigin.y
            )
            let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
            let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
            if characterIndex <= string.utf16.count {
                setSelectedRange(NSRange(location: characterIndex, length: 0))
            }
        }

        guard let window else { return super.menu(for: event) }
        MacIDEAContextMenuPresenter.shared.show(
            items: editorContextMenuItems(),
            at: window.convertPoint(toScreen: event.locationInWindow),
            appearance: effectiveAppearance,
            locale: Locale.current
        )
        return nil
    }

    private func editorContextMenuItems() -> [MacIDEAContextMenuItem] {
        var items: [MacIDEAContextMenuItem] = []
        func addLanguageItem(
            _ feature: LanguageServerFeatureSet,
            _ title: String,
            _ systemImage: String,
            _ action: @escaping () -> Void
        ) {
            guard languageServerFeatures.contains(feature) else { return }
            items.append(.action(title, systemImage: systemImage, action: action))
        }

        addLanguageItem(.implementation, "Go to Implementation", "arrow.turn.up.right", onGoToImplementation ?? {})
        addLanguageItem(.definition, "Go to Definition", "arrow.up.right", onGoToDefinition ?? {})
        addLanguageItem(.references, "Find Usages", "magnifyingglass", onFindUsages ?? {})
        addLanguageItem(.hover, "Quick Documentation", "questionmark.circle", {
            let position = self.languageServerPosition(at: self.selectedRange().location)
            self.onQuickDocumentation?(position.line, position.utf16Column)
        })
        addLanguageItem(.completion, "Complete Symbol", "text.cursor", {
            self.requestLanguageCompletions()
        })
        addLanguageItem(.rename, "Rename Symbol", "pencil", {
            self.renameSymbolFromMenu()
        })
        addLanguageItem(.formatting, "Format Document", "text.alignleft", onFormatRequested ?? {})
        if !languageServerFeatures.contains(.formatting),
           structuredDataFormatKind != nil,
           isEditable,
           let onFormatRequested {
            items.append(.action("Format Document", systemImage: "text.alignleft", action: onFormatRequested))
        }
        addLanguageItem(.codeActions, "Source Actions…", "wand.and.stars", {
            self.codeActionsFromMenu()
        })

        if let formatKind = structuredDataFormatKind {
            var structuredItems: [MacIDEAContextMenuItem] = []
            let copyPathTitle: String = switch formatKind {
            case "json": "Copy JSONPath"
            case "yaml": "Copy YAML Path"
            case "xml": "Copy XPath"
            case "toml": "Copy TOML Key"
            default: "Copy Path"
            }
            structuredItems.append(.action(copyPathTitle, systemImage: "doc.on.doc", action: {
                let pos = self.languageServerPosition(at: self.selectedRange().location)
                self.onCopyStructuredPath?(pos.line, pos.utf16Column)
            }))
            if isEditable, let onStructuredDataTransform {
                structuredItems.append(.separator)
                structuredItems.append(.action("Format Document", systemImage: "text.alignleft", action: {
                    onStructuredDataTransform(.format)
                }))
                if formatKind == "json" || formatKind == "xml" {
                    structuredItems.append(.action("Minify", systemImage: "arrow.right.and.line.vertical.and.arrow.left", action: {
                        onStructuredDataTransform(.minify)
                    }))
                }
                if formatKind == "json" || formatKind == "yaml" || formatKind == "toml" {
                    structuredItems.append(.action("Sort Object Keys", systemImage: "arrow.up.arrow.down", action: {
                        onStructuredDataTransform(.sortKeys)
                    }))
                    structuredItems.append(.separator)
                    if formatKind != "json" {
                        structuredItems.append(.action("Convert to JSON", systemImage: "curlybraces", action: {
                            onStructuredDataTransform(.toJson)
                        }))
                    }
                    if formatKind != "yaml" {
                        structuredItems.append(.action("Convert to YAML", systemImage: "list.bullet.indent", action: {
                            onStructuredDataTransform(.toYaml)
                        }))
                    }
                    if formatKind != "toml" {
                        structuredItems.append(.action("Convert to TOML", systemImage: "doc.plaintext", action: {
                            onStructuredDataTransform(.toToml)
                        }))
                    }
                }
            }
            items.append(.submenu("Structured Data", systemImage: "curlybraces.square", items: structuredItems))
        }

        if onRunToCursor != nil {
            items.append(.action("Run to Cursor", systemImage: "arrow.right.to.line", isEnabled: isRunToCursorEnabled, action: {
                let position = self.languageServerPosition(at: self.selectedRange().location)
                self.onRunToCursor?(position.line, position.utf16Column)
            }))
        }
        if onGoToLineRequested != nil {
            items.append(.action("Go to Line…", systemImage: "text.line.first.and.arrowtriangle.forward", action: {
                self.onGoToLineRequested?()
            }))
        }
        if let onAskAIAgent {
            if !items.isEmpty { items.append(.separator) }
            items.append(.action("Ask AI Agent…", systemImage: "sparkles", action: {
                onAskAIAgent(nil)
            }))
            items.append(.action("Explain with AI Agent", systemImage: "text.bubble", action: {
                onAskAIAgent("Explain the attached code, its control flow, and any subtle edge cases.")
            }))
            items.append(.action("Review & Fix with AI Agent", systemImage: "wrench.and.screwdriver", action: {
                onAskAIAgent("Review the attached code for bugs, concurrency issues, or improvements, and propose or apply a clean fix.")
            }))
        }
        if !items.isEmpty { items.append(.separator) }
        let selectionLength = selectedRange().length
        items += [
            .action("Undo", systemImage: "arrow.uturn.backward", isEnabled: canPerformUndoRedo(isRedo: false), action: {
                _ = self.performUndoRedo(isRedo: false)
            }),
            .action("Redo", systemImage: "arrow.uturn.forward", isEnabled: canPerformUndoRedo(isRedo: true), action: {
                _ = self.performUndoRedo(isRedo: true)
            }),
            .separator,
            .action("Cut", systemImage: "scissors", isEnabled: isEditable && selectionLength > 0, action: {
                self.cut(nil)
            }),
            .action("Copy", systemImage: "doc.on.doc", isEnabled: selectionLength > 0, action: {
                self.copy(nil)
            }),
            .action("Paste", systemImage: "doc.on.clipboard", isEnabled: isEditable, action: {
                self.paste(nil)
            }),
            .action("Select All", systemImage: "selection.pin.in.out", isEnabled: !string.isEmpty, action: {
                self.selectAll(nil)
            })
        ]
        if isSoftWrapAvailable, let onToggleSoftWrap {
            items.append(.separator)
            items.append(
                .action(
                    isSoftWrapEnabled ? "Disable soft wraps" : "Use soft wraps",
                    systemImage: "arrow.turn.down.left",
                    action: onToggleSoftWrap
                )
            )
        }
        return items
    }

    func languageContextMenuItems() -> [NSMenuItem] {
        var languageItems: [NSMenuItem] = []
        func add(_ feature: LanguageServerFeatureSet, _ title: String, _ action: Selector) {
            guard languageServerFeatures.contains(feature) else { return }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            languageItems.append(item)
        }
        add(.implementation, "Go to Implementation", #selector(goToImplementationFromMenu))
        add(.definition, "Go to Definition", #selector(goToDefinitionFromMenu))
        add(.references, "Find Usages", #selector(findUsagesFromMenu))
        add(.hover, "Quick Documentation", #selector(showQuickDocumentationFromMenu))
        add(.completion, "Complete Symbol", #selector(completeSymbolFromMenu))
        add(.rename, "Rename Symbol", #selector(renameSymbolFromMenu))
        add(.formatting, "Format Document", #selector(formatDocumentFromMenu))
        add(.codeActions, "Source Actions…", #selector(codeActionsFromMenu))
        return languageItems
    }

    @objc private func runToCursorFromMenu() {
        let position = languageServerPosition(at: selectedRange().location)
        onRunToCursor?(position.line, position.utf16Column)
    }

    @objc private func goToDefinitionFromMenu() {
        onGoToDefinition?()
    }

    @objc private func goToLineFromMenu() {
        onGoToLineRequested?()
    }

    @objc private func showQuickDocumentationFromMenu() {
        let position = languageServerPosition(at: selectedRange().location)
        onQuickDocumentation?(position.line, position.utf16Column)
    }

    @objc private func completeSymbolFromMenu() {
        requestLanguageCompletions()
    }

    func triggerLanguageAction(_ kind: EditorLanguageActionKind) {
        guard !hasMarkedText() else { return }
        switch kind {
        case .renameSymbol:
            guard languageServerFeatures.contains(.rename) else { return }
            renameSymbolFromMenu()
        case .sourceActions:
            guard languageServerFeatures.contains(.codeActions) else { return }
            codeActionsFromMenu()
        case .completeSymbol:
            guard languageServerFeatures.contains(.completion) else { return }
            requestLanguageCompletions()
        case .quickDocumentation:
            guard languageServerFeatures.contains(.hover) else { return }
            showQuickDocumentationFromMenu()
        case .parameterInfo:
            guard languageServerFeatures.contains(.signatureHelp) else { return }
            requestSignatureHelp()
        case .refactorThis:
            refactorThisFromMenu()
        }
    }

    func requestSignatureHelp() {
        guard !hasMarkedText(),
              languageServerFeatures.contains(.signatureHelp),
              let onSignatureHelpRequested else { return }
        let selection = selectedRange()
        let position = languageServerPosition(at: selection.location)
        signatureHelpGeneration &+= 1
        let expectedGeneration = signatureHelpGeneration
        let expectedDocumentID = documentID
        let expectedLength = (string as NSString).length
        onSignatureHelpRequested(position.line, position.utf16Column) { [weak self] help in
            guard let self,
                  self.signatureHelpGeneration == expectedGeneration,
                  self.documentID == expectedDocumentID,
                  !self.hasMarkedText(),
                  (self.string as NSString).length == expectedLength else { return }
            if let help, help.currentSignature != nil {
                self.signatureHelpPanel.show(help, anchoredTo: self.caretAnchorRect(), in: self)
            } else {
                self.signatureHelpPanel.dismiss()
            }
        }
    }

    private func refactorThisFromMenu() {
        guard !hasMarkedText(), window != nil else { return }
        let canRename = languageServerFeatures.contains(.rename)
        guard languageServerFeatures.contains(.codeActions),
              let onRefactorCodeActionsRequested else {
            if canRename { renameSymbolFromMenu() }
            return
        }
        let range = selectedLanguageServerRange()
        onRefactorCodeActionsRequested(range) { [weak self] actions in
            guard let self, self.window != nil else { return }
            let refactorActions = actions.filter { action in
                guard let kind = action.kind?.lowercased() else { return false }
                return kind.hasPrefix("refactor") || kind.hasPrefix("source")
            }
            let displayed = refactorActions.isEmpty ? actions : refactorActions
            guard canRename || !displayed.isEmpty else {
                self.onLanguageActionMessage?(String(localized: "No refactoring actions are available here"))
                return
            }
            var items: [MacIDEAContextMenuItem] = []
            if canRename {
                items.append(.action("Rename Symbol…", systemImage: "pencil") { [weak self] in
                    self?.renameSymbolFromMenu()
                })
            }
            if canRename && !displayed.isEmpty {
                items.append(.separator)
            }
            for action in displayed.prefix(30) {
                items.append(.action(action.title, systemImage: "wand.and.stars") { [weak self] in
                    self?.onRefactorCodeActionSelected?(action)
                })
            }
            if let window = self.window {
                let pointInWindow = self.convert(self.caretMenuPoint(), to: nil)
                MacIDEAContextMenuPresenter.shared.show(
                    items: items,
                    at: window.convertPoint(toScreen: pointInWindow),
                    appearance: self.effectiveAppearance,
                    locale: Locale.current
                )
            }
        }
    }

    @objc private func renameSymbolFromMenu() {
        guard !hasMarkedText() else { return }
        let selection = selectedRange()
        let position = languageServerPosition(at: selection.location)
        let fallbackPrefill = identifier(at: min(selection.location, (string as NSString).length), in: string as NSString)?.text ?? ""

        guard languageServerFeatures.contains(.prepareRename),
              let onPrepareRenameRequested else {
            let fallbackRange = identifier(at: min(selection.location, (string as NSString).length), in: string as NSString)?.range
            presentRenamePrompt(
                line: position.line,
                utf16Column: position.utf16Column,
                initialName: fallbackPrefill,
                anchorNSRange: fallbackRange
            )
            return
        }
        renameRequestGeneration &+= 1
        let expectedGeneration = renameRequestGeneration
        let expectedDocumentID = documentID
        let expectedTextCount = (string as NSString).length
        onPrepareRenameRequested(position.line, position.utf16Column) { [weak self] result in
            guard let self,
                  self.renameRequestGeneration == expectedGeneration,
                  self.documentID == expectedDocumentID,
                  !self.hasMarkedText(),
                  self.selectedRange() == selection,
                  (self.string as NSString).length == expectedTextCount else { return }
            switch result {
            case .failure(let error):
                self.onLanguageActionMessage?(error.localizedDescription)
            case .success(nil):
                self.onLanguageActionMessage?(String(localized: "This symbol cannot be renamed"))
            case .success(let prepared?):
                let prefill = prepared.placeholder
                    ?? prepared.range.flatMap { self.substring(for: $0) }
                    ?? fallbackPrefill
                let anchorNSRange = prepared.range.flatMap { self.characterRange(for: $0, in: self.string as NSString) }
                    ?? self.identifier(at: min(selection.location, (self.string as NSString).length), in: self.string as NSString)?.range
                self.presentRenamePrompt(
                    line: position.line,
                    utf16Column: position.utf16Column,
                    initialName: prefill,
                    anchorNSRange: anchorNSRange
                )
            }
        }
    }

    private func presentRenamePrompt(
        line: Int,
        utf16Column: Int,
        initialName: String,
        anchorNSRange: NSRange?
    ) {
        completionPopup.dismiss()
        signatureHelpPanel.dismiss()
        if window != nil {
            let anchorRect = anchorNSRange.flatMap { rectForCharacterRange($0) } ?? caretAnchorRect()
            inlineRenamePanel.show(
                initialName: initialName,
                anchoredTo: anchorRect,
                in: self,
                onCommit: { [weak self] newName in
                    self?.onRenameRequested?(line, utf16Column, newName)
                }
            )
            return
        }
        let alert = NSAlert()
        alert.messageText = "Rename Symbol"
        alert.informativeText = "Enter the new symbol name."
        let field = NSTextField(string: initialName)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        field.selectText(nil)
        guard alert.runModal() == .alertFirstButtonReturn,
              !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onRenameRequested?(line, utf16Column, field.stringValue)
    }

    private func rectForCharacterRange(_ range: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer,
              range.location >= 0, NSMaxRange(range) <= (string as NSString).length else {
            return nil
        }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    @objc private func formatDocumentFromMenu() { onFormatRequested?() }

    @objc private func codeActionsFromMenu() {
        guard !hasMarkedText() else { return }
        onCodeActionsRequested?(selectedLanguageServerRange())
    }

    func selectedLanguageServerRange() -> LanguageServerRange {
        let sourceLength = (string as NSString).length
        let selection = selectedRange()
        let startLocation = min(max(0, selection.location), sourceLength)
        let endLocation = min(max(startLocation, NSMaxRange(selection)), sourceLength)
        let start = languageServerPosition(at: startLocation)
        let end = languageServerPosition(at: endLocation)
        return LanguageServerRange(
            start: LanguageServerPosition(line: start.line, utf16Column: start.utf16Column),
            end: LanguageServerPosition(line: end.line, utf16Column: end.utf16Column)
        )
    }

    private func substring(for range: LanguageServerRange) -> String? {
        let source = string as NSString
        let startOffset = min(
            source.length,
            lineIndex.characterOffset(forLine: max(0, range.start.line)) + max(0, range.start.utf16Column)
        )
        let endOffset = min(
            source.length,
            lineIndex.characterOffset(forLine: max(0, range.end.line)) + max(0, range.end.utf16Column)
        )
        guard endOffset > startOffset else { return nil }
        return source.substring(with: NSRange(location: startOffset, length: endOffset - startOffset))
    }

    private func requestLanguageCompletions() {
        autoCompletionTask?.cancel()
        let position = languageServerPosition(at: selectedRange().location)
        onCompletionRequested?(position.line, position.utf16Column)
    }

    private func handlePostInsertCompletionTrigger(inserted: String) {
        cancelLanguageDwellHover()
        languageHoverPopover?.close()
        guard isEditable,
              !hasMarkedText(),
              languageServerFeatures.contains(.completion),
              inserted.count == 1,
              let scalar = inserted.unicodeScalars.first else {
            if completionPopup.isVisible {
                completionPopup.dismiss()
            }
            return
        }
        let isTriggerPunctuation = inserted == "." || inserted == ":"
        let isIdentifierChar = CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        if !autoPopupCompletion && !completionPopup.isVisible {
            return
        }
        let punctuationDelay = min(45, autoPopupCompletionDelayMs)
        let identifierDelay = autoPopupCompletionDelayMs
        if isTriggerPunctuation {
            if autoPopupCompletion && hasActivePrecisionLanguageServer {
                scheduleAutoCompletion(delayMilliseconds: punctuationDelay)
            } else {
                autoCompletionTask?.cancel()
                completionPopup.dismiss()
            }
        } else if isIdentifierChar {
            if completionPopup.isVisible {
                refreshLiveCompletionPopupFilter()
                if autoPopupCompletion {
                    scheduleAutoCompletion(delayMilliseconds: identifierDelay)
                }
            } else if autoPopupCompletion && (hasActivePrecisionLanguageServer || currentCompletionWordRangeAndQuery().query.utf16.count >= 2) {
                scheduleAutoCompletion(delayMilliseconds: identifierDelay)
            }
        } else {
            autoCompletionTask?.cancel()
            completionPopup.dismiss()
        }
    }

    private func scheduleAutoCompletion(delayMilliseconds: Int) {
        autoCompletionTask?.cancel()
        let expectedRevision = completionTextRevision
        let expectedSelection = selectedRange()
        autoCompletionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard !Task.isCancelled,
                  let self,
                  self.window != nil,
                  !self.hasMarkedText(),
                  self.completionTextRevision == expectedRevision,
                  self.selectedRange() == expectedSelection else { return }
            let position = self.languageServerPosition(at: expectedSelection.location)
            self.onCompletionRequested?(position.line, position.utf16Column)
        }
    }

    private func currentCompletionWordRangeAndQuery() -> (range: NSRange, query: String) {
        let source = string as NSString
        let caret = min(selectedRange().location, source.length)
        var start = caret
        while start > 0 {
            let unit = source.character(at: start - 1)
            let isIdent = (unit >= 65 && unit <= 90)
                || (unit >= 97 && unit <= 122)
                || (unit >= 48 && unit <= 57)
                || unit == 95
            guard isIdent else { break }
            start -= 1
        }
        let range = NSRange(location: start, length: max(0, caret - start))
        let query = range.length > 0 ? source.substring(with: range) : ""
        return (range, query)
    }

    private func refreshLiveCompletionPopupFilter() {
        let current = currentCompletionWordRangeAndQuery()
        if current.query.isEmpty {
            completionPopup.dismiss()
            return
        }
        completionPopup.updateQuery(
            current.query,
            fallbackRange: current.range,
            anchoredTo: caretAnchorRect(),
            in: self
        )
    }

    private func dismissCompletionPopup() {
        completionAnchorStart = nil
        completionAnchorLine = nil
        completionPopup.dismiss()
    }

    func handleSelectionDidChange() {
        guard completionPopup.isVisible else { return }
        let selection = selectedRange()
        guard selection.length == 0,
              let anchorStart = completionAnchorStart,
              let anchorLine = completionAnchorLine else {
            dismissCompletionPopup()
            return
        }
        let source = string as NSString
        let currentLine = lineNumber(at: min(selection.location, source.length), in: source)
        guard currentLine == anchorLine, selection.location >= anchorStart else {
            dismissCompletionPopup()
            return
        }
        // If the user clicked or arrowed past a separator/whitespace after the completion anchor, dismiss.
        let word = currentCompletionWordRangeAndQuery()
        if word.range.location != anchorStart && selection.location != anchorStart {
            dismissCompletionPopup()
        }
    }

    func presentLanguageCompletions(_ items: [LanguageServerCompletionItem]) {
        guard !items.isEmpty, window != nil, !hasMarkedText() else {
            dismissCompletionPopup()
            return
        }
        completionPopupFetchedRevision = completionTextRevision
        let word = currentCompletionWordRangeAndQuery()
        let fallbackRange = word.range.length > 0 ? word.range : selectedRange()
        completionAnchorStart = fallbackRange.location
        completionAnchorLine = lineNumber(at: min(fallbackRange.location, (string as NSString).length), in: string as NSString)
        completionPopup.onRequestResolve = { [weak self] item, completion in
            self?.onCompletionPreviewResolveRequested?(item, completion)
        }
        completionPopup.onAccept = { [weak self] item, acceptedRange in
            self?.applySelectedCompletion(item, fallbackRange: acceptedRange)
        }
        completionPopup.show(
            items: items,
            query: word.query,
            fallbackRange: fallbackRange,
            anchoredTo: caretAnchorRect(),
            in: self
        )
    }

    private func applySelectedCompletion(_ item: LanguageServerCompletionItem, fallbackRange: NSRange) {
        let savedAnchorStart = completionAnchorStart
        let savedAnchorLine = completionAnchorLine
        completionAnchorStart = nil
        completionAnchorLine = nil
        guard !hasMarkedText() else { return }
        let source = string as NSString
        let selection = selectedRange()
        guard selection.length == 0,
              fallbackRange.location >= 0,
              NSMaxRange(fallbackRange) <= source.length else { return }
        if let savedAnchorStart, let savedAnchorLine {
            let currentLine = lineNumber(at: min(selection.location, source.length), in: source)
            guard currentLine == savedAnchorLine, selection.location >= savedAnchorStart else { return }
        }
        var effectiveItem = item
        // If the user typed extra prefix characters after this popup snapshot was
        // fetched and the item has no server-side additional edits/resolve payload,
        // re-bind as a live local edit over the current prefix range so insertion succeeds.
        if completionPopupFetchedRevision != completionTextRevision,
           effectiveItem.additionalTextEdits.isEmpty,
           effectiveItem.data == nil {
            effectiveItem = LanguageServerCompletionItem(
                label: effectiveItem.label,
                detail: effectiveItem.detail,
                documentation: effectiveItem.documentation,
                insertText: effectiveItem.insertText,
                sortText: effectiveItem.sortText,
                filterText: effectiveItem.filterText,
                kind: effectiveItem.kind,
                textEdit: nil,
                additionalTextEdits: [],
                data: nil,
                insertTextFormat: effectiveItem.insertTextFormat,
                preselect: effectiveItem.preselect
            )
        }
        let start = languageServerPosition(at: fallbackRange.location)
        let end = languageServerPosition(at: NSMaxRange(fallbackRange))
        let languageRange = LanguageServerRange(
            start: LanguageServerPosition(line: start.line, utf16Column: start.utf16Column),
            end: LanguageServerPosition(line: end.line, utf16Column: end.utf16Column)
        )
        if let onCompletionSelected {
            onCompletionSelected(effectiveItem, languageRange)
        } else {
            let expanded = effectiveItem.insertTextFormat == 1
                ? LanguageServerSnippet.Expanded(
                    text: effectiveItem.insertText,
                    selectionUTF16Range: NSRange(location: effectiveItem.insertText.utf16.count, length: 0)
                )
                : LanguageServerSnippet.expand(effectiveItem.insertText)
            insertText(expanded.text, replacementRange: fallbackRange)
            let target = NSRange(
                location: fallbackRange.location + expanded.selectionUTF16Range.location,
                length: expanded.selectionUTF16Range.length
            )
            if NSMaxRange(target) <= (string as NSString).length {
                setSelectedRange(target)
            }
        }
    }

    func presentLanguageCodeActions(
        _ actions: [LanguageServerCodeAction],
        onSelect: @escaping (LanguageServerCodeAction) -> Void
    ) {
        guard !actions.isEmpty, window != nil else { return }
        let menu = NSMenu(title: "Source Actions")
        for action in actions.prefix(50) {
            let item = NSMenuItem(title: action.title, action: #selector(selectLanguageCodeAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            menu.addItem(item)
        }
        languageCodeActionHandler = onSelect
        menu.popUp(positioning: nil, at: caretMenuPoint(), in: self)
    }

    private var languageCodeActionHandler: ((LanguageServerCodeAction) -> Void)?
    private var renameRequestGeneration = 0

    @objc private func selectLanguageCodeAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? LanguageServerCodeAction else { return }
        languageCodeActionHandler?(action)
        languageCodeActionHandler = nil
    }

    func presentLanguageHover(_ hover: LanguageServerHover, anchorRect: NSRect? = nil) {
        languageHoverPopover?.close()
        let lineCount = max(2, hover.contents.split(separator: "\n", omittingEmptySubsequences: false).count)
        let preferredHeight = min(240, max(72, CGFloat(lineCount) * 18 + 26))
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: preferredHeight))
        textView.string = hover.contents
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 9)
        let scrollView = NSScrollView(frame: textView.frame)
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        languageHoverTextView = textView
        languageHoverScrollView = scrollView
        refreshLanguageHoverAppearance()
        let controller = NSViewController()
        controller.view = scrollView
        controller.preferredContentSize = NSSize(width: 480, height: preferredHeight)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = controller
        popover.show(relativeTo: anchorRect ?? caretAnchorRect(), of: self, preferredEdge: .maxY)
        languageHoverPopover = popover
    }

    fileprivate func refreshLanguageHoverAppearance() {
        guard let textView = languageHoverTextView,
              let scrollView = languageHoverScrollView else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        textView.textColor = MacIDEATheme.nsColor(.primaryText, isDark: isDark)
        scrollView.backgroundColor = MacIDEATheme.nsColor(.editor, isDark: isDark)
        textView.needsDisplay = true
        scrollView.needsDisplay = true
    }

    @objc private func insertLanguageCompletion(_ sender: NSMenuItem) {
        guard !hasMarkedText(), selectedRange() == completionMenuSelection,
              let fallbackRange = completionMenuFallbackRange,
              let id = sender.representedObject as? String,
              let item = completionItemsByID[id] else { return }
        let start = languageServerPosition(at: fallbackRange.location)
        let end = languageServerPosition(at: NSMaxRange(fallbackRange))
        let languageRange = LanguageServerRange(
            start: LanguageServerPosition(line: start.line, utf16Column: start.utf16Column),
            end: LanguageServerPosition(line: end.line, utf16Column: end.utf16Column)
        )
        if let onCompletionSelected {
            onCompletionSelected(item, languageRange)
        } else {
            insertText(LanguageServerSnippet.plainText(item.insertText), replacementRange: fallbackRange)
        }
        completionItemsByID = [:]
    }

    private func languageServerPosition(at location: Int) -> (line: Int, utf16Column: Int) {
        let line = lineIndex.lineNumber(at: location)
        let start = lineIndex.characterOffset(forLine: line)
        return (line, max(0, location - start))
    }

    private func caretAnchorRect() -> NSRect {
        guard let layoutManager, let textContainer else {
            return NSRect(x: textContainerInset.width, y: textContainerInset.height, width: 1, height: 18)
        }
        let length = string.utf16.count
        let location = min(selectedRange().location, length)
        let fallbackLineHeight = layoutManager.defaultLineHeight(
            for: font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        )
        var rect = EditorCaretGeometry.rect(
            at: location,
            sourceLength: length,
            layoutManager: layoutManager,
            textContainer: textContainer,
            caretWidth: max(1, EditorLayoutMetrics.caretWidth),
            fallbackLineHeight: fallbackLineHeight
        )
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        rect.size.height = max(18, rect.height)
        return rect
    }

    private func caretMenuPoint() -> NSPoint {
        let rect = caretAnchorRect()
        return NSPoint(x: rect.minX, y: rect.maxY)
    }

    @objc private func goToImplementationFromMenu() {
        onGoToImplementation?()
    }

    @objc private func findUsagesFromMenu() {
        onFindUsages?()
    }

    override init(frame frameRect: NSRect) {
        // Build the TextKit 1 object graph explicitly. Calling NSTextView's
        // convenience init(frame:) makes AppKit create the text system through
        // its newer TextKit path; on current macOS releases that can trap while
        // initializing an NSTextView subclass. The editor relies on
        // NSLayoutManager for folding and temporary decorations, so the
        // explicit graph is also the intended compatibility mode.
        let textContainer = NSTextContainer(
            containerSize: NSSize(
                width: max(frameRect.width, 1),
                height: CGFloat.greatestFiniteMagnitude
            )
        )
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.addTextContainer(textContainer)
        let textStorage = NSTextStorage()
        textStorage.addLayoutManager(layoutManager)
        super.init(frame: frameRect, textContainer: textContainer)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFindQueryChanged(_:)),
            name: .macideaFindQueryChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFindNavigate(_:)),
            name: .macideaFindNavigate,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFindDismiss(_:)),
            name: .macideaFindDismiss,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFindReplaceNext(_:)),
            name: .macideaFindReplaceNext,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFindReplaceAll(_:)),
            name: .macideaFindReplaceAll,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func dismissFloatingPanels() {
        autoCompletionTask?.cancel()
        autoCompletionTask = nil
        completionPopup.dismiss()
        signatureHelpPanel.dismiss()
        inlineRenamePanel.dismiss(restoreFocus: false)
        cancelLanguageDwellHover()
        languageHoverPopover?.close()
        languageHoverPopover = nil
        clearDebugHover()
    }

    /// Explicitly breaks AppKit TextKit 1, delegate, closure, observer, and
    /// floating-panel references when SwiftUI dismantles this editor view so
    /// `NSTextStorage` and `EditorDocument` release immediately.
    func teardown() {
        isActiveInPane = false
        autoCompletionTask?.cancel()
        autoCompletionTask = nil
        completionPopup.teardown()
        signatureHelpPanel.teardown()
        inlineRenamePanel.teardown()
        cancelLanguageDwellHover()
        languageHoverPopover?.close()
        languageHoverPopover = nil
        clearDebugHover()

        NotificationCenter.default.removeObserver(self)
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        if window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }

        delegate = nil
        externalUndoManager = nil
        isExternalEditSuspended = nil
        canPerformSharedUndoRedo = nil
        onPerformSharedUndoRedo = nil
        onNativeEditScopeBegan = nil
        onNativeEditScopeForcedAtomic = nil
        onNativeEditScopeEnded = nil
        onNativeCompositionBegan = nil
        onNativeCompositionEnded = nil
        onCaretPresentationChanged = nil
        onLayoutGeometryChanged = nil
        onWindowAttached = nil
        onNavigateToSymbol = nil
        onOpenWebDocumentLink = nil
        activeWebLinkTarget = nil
        onGoToDefinition = nil
        onGoToImplementation = nil
        onFindUsages = nil
        onFindRequested = nil
        onGoToLineRequested = nil
        onFindNextRequested = nil
        onFindPreviousRequested = nil
        onFindStateChange = nil
        onQuickDocumentation = nil
        onHoverDwell = nil
        onCompletionRequested = nil
        onCompletionSelected = nil
        onCompletionPreviewResolveRequested = nil
        onPrepareRenameRequested = nil
        onRenameRequested = nil
        onLanguageActionMessage = nil
        onFormatRequested = nil
        onCopyStructuredPath = nil
        onStructuredDataTransform = nil
        onAskAIAgent = nil
        onCodeActionsRequested = nil
        onSignatureHelpRequested = nil
        onRefactorCodeActionsRequested = nil
        onRefactorCodeActionSelected = nil
        onRunToCursor = nil
        onDebugHover = nil
        onPasteImage = nil
        onLineEditingAction = nil
        onToggleSoftWrap = nil
        onToggleFold = nil

        findMatchRanges = []
        lastCaretBackgroundRanges = []
        completionItemsByID = [:]
        semanticDocumentHighlights = []
        collapsedHiddenRanges = []
        foldRegions = []
        collapsedFoldIDs = []
        foldVisibilitySnapshot = .empty
        diagnostics = []
        fadedCodeRanges = []
        lineIndex = TextLineIndex(source: "" as NSString)

        let storage = textStorage
        let manager = layoutManager
        let container = textContainer
        manager?.delegate = nil
        if let storage, storage.length > 0 {
            string = ""
        }
        container?.textView = nil
        if let storage, let manager {
            storage.removeLayoutManager(manager)
        }
        if let manager, let container,
           let index = manager.textContainers.firstIndex(of: container) {
            manager.removeTextContainer(at: index)
        }
    }

    @objc private func handleFindQueryChanged(_ notification: Notification) {
        guard isActiveInPane, !isHiddenOrHasHiddenAncestor else { return }
        let query = notification.userInfo?[FindNotificationKeys.query] as? String ?? ""
        let options = FindInFileOptions(
            matchCase: notification.userInfo?[FindNotificationKeys.matchCase] as? Bool ?? false,
            wholeWords: notification.userInfo?[FindNotificationKeys.wholeWords] as? Bool ?? false,
            regularExpression: notification.userInfo?[FindNotificationKeys.regularExpression] as? Bool ?? false
        )
        updateFindMatches(query: query, options: options)
    }

    @objc private func handleFindReplaceNext(_ notification: Notification) {
        guard isActiveInPane, !isHiddenOrHasHiddenAncestor, isReplaceNotificationTarget(notification) else { return }
        replaceNextFindMatch(
            replacement: notification.userInfo?[FindNotificationKeys.replacement] as? String ?? ""
        )
    }

    @objc private func handleFindReplaceAll(_ notification: Notification) {
        guard isActiveInPane, !isHiddenOrHasHiddenAncestor, isReplaceNotificationTarget(notification) else { return }
        replaceAllFindMatches(
            replacement: notification.userInfo?[FindNotificationKeys.replacement] as? String ?? ""
        )
    }

    /// 替换通知只在绑定同一文档的编辑器上执行，避免分栏时误伤其他编辑器。
    private func isReplaceNotificationTarget(_ notification: Notification) -> Bool {
        guard let targetID = notification.userInfo?[FindNotificationKeys.documentID] as? UUID
        else { return false }
        return targetID == documentID
    }

    @objc private func handleFindNavigate(_ notification: Notification) {
        guard isActiveInPane, !isHiddenOrHasHiddenAncestor else { return }
        let direction = notification.userInfo?[FindNotificationKeys.direction] as? Int ?? 1
        navigateFind(offset: direction)
    }

    @objc private func handleFindDismiss(_ notification: Notification) {
        guard isActiveInPane, !isHiddenOrHasHiddenAncestor else { return }
        clearFindHighlights()
        window?.makeFirstResponder(self)
    }
}

private enum JavaInitialImportFold {
    private static let pattern = #"(?m)^[ \t]*import[ \t]+[^;]+;[ \t]*$"#

    static func region(in source: NSString) -> JavaFoldRegion? {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = expression.matches(
            in: source as String,
            range: NSRange(location: 0, length: source.length)
        )
        guard matches.count >= 2,
              let first = matches.first,
              let last = matches.last else { return nil }

        let firstLine = source.lineRange(for: NSRange(location: first.range.location, length: 0))
        let lastLine = source.lineRange(for: NSRange(location: last.range.location, length: 0))
        let hiddenStart = NSMaxRange(firstLine)
        let hiddenEnd = NSMaxRange(lastLine)
        return JavaFoldRegion(
            kind: .imports,
            startLine: lineNumber(in: source, at: first.range.location),
            endLine: lineNumber(in: source, at: last.range.location),
            hiddenRange: NSRange(location: hiddenStart, length: hiddenEnd - hiddenStart)
        )
    }

    private static func lineNumber(in source: NSString, at location: Int) -> Int {
        source.substring(to: min(location, source.length)).reduce(into: 0) { count, character in
            if character == "\n" { count += 1 }
        }
    }
}

@MainActor
final class EditorContainerView: NSView {
    weak var scrollView: NSScrollView?
    weak var gutter: LineNumberGutterView?
    var gutterWidthConstraint: NSLayoutConstraint?
    var displaysTransparentBackground = false {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { !displaysTransparentBackground }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
final class LineNumberGutterView: NSView {
    var isSearchPreview = false {
        didSet { if oldValue != isSearchPreview { refreshLineNumberLayout() } }
    }
    private var displaysTransparentBackground = false
    override var isOpaque: Bool { !displaysTransparentBackground }
    var onStandardWidthChange: ((CGFloat) -> Void)?
    private weak var textView: NSTextView?
    private weak var scrollView: NSScrollView?
    nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?
    private var blameByLine: [Int: GitBlameLine] = [:]
    private var isBlameVisible = false
    private var onSelectBlame: ((GitBlameLine) -> Void)?
    private var activeBlameButtons: [Int: ClosureButton] = [:]
    private var blameButtonPool: [ClosureButton] = []
    private var foldRegions: [JavaFoldRegion] = []
    private var collapsedFoldIDs: Set<String> = []
    private var foldVisibilitySnapshot: FoldVisibilitySnapshot = .empty
    private var onToggleFold: ((JavaFoldRegion) -> Void)?
    private var implementationMarkers: [JavaImplementationMarker] = []
    private var implementationMarkersByLine: [Int: [JavaImplementationMarker]] = [:]
    private var runnableMarkers: [DocumentRunnable] = []
    private var runnableMarkersByLine: [Int: [DocumentRunnable]] = [:]
    private var colorSwatchesByLine: [Int: EditorColorSwatch] = [:]
    private var onSelectColorSwatch: ((EditorColorSwatch, NSRect) -> Void)?
    private var onRunRunnable: ((DocumentRunnable) -> Void)?
    private var onDebugRunnable: ((DocumentRunnable) -> Void)?
    private var onModifyRunnable: ((DocumentRunnable) -> Void)?
    private var onSelectImplementation: ((JavaImplementationMarker) -> Void)?
    private var debugBreakpointLines: Set<Int> = []
    private var debugBreakpointStatesByLine: [Int: EditorDebugBreakpointState] = [:]
    private var debugBreakpointMessagesByLine: [Int: String] = [:]
    private var currentExecutionLine: Int?
    private var onToggleDebugBreakpoint: ((Int) -> Void)?
    private var onEditDebugBreakpoint: ((Int) -> Void)?
    private var onRemoveDebugBreakpoint: ((Int) -> Void)?
    private var onSetDebugBreakpointEnabled: ((Int, Bool) -> Void)?
    private var onToggleAllDebugBreakpoints: (() -> Void)?
    private var onRunToCursor: ((Int) -> Void)?
    var canToggleBlame = false
    var onToggleBlame: (() -> Void)?
    var onCopyLineReference: ((Int) -> Void)?
    private var canAddDebugBreakpoint: ((Int) -> Bool)?
    private var isRunToCursorEnabled = false
    private var areBreakpointsMuted = false
    private var scrollRefreshScheduled = false
    private var hoveredFoldID: String?
    private var isPointerInGutter = false
    private var foldIndicatorOpacities: [String: CGFloat] = [:]
    private var foldIndicatorAnimationTimer: Timer?
    private var trackingArea: NSTrackingArea?
    private var hoveredDebugBreakpointLine: Int?
    private var palette = CodeEditorPalette.dark
    private var gitLineChangeMarkersByLine: [Int: GitLineChangeMarker] = [:]
    private var onShowGitLineChange: ((GitLineChangeMarker) -> Void)?
    private var onStageGitLineChange: ((GitLineChangeMarker) -> Void)?
    private var onUnstageGitLineChange: ((GitLineChangeMarker) -> Void)?
    private var onDiscardGitLineChange: ((GitLineChangeMarker) -> Void)?
    private var contextGitLineChange: GitLineChangeMarker?
    private var gutterLayout = EditorGutterLayout(lineNumberTextWidth: 0)
    var showLineNumbers = true
    var showGutterIcons = true
    var showFoldingOutline = true
    var highlightCurrentLine = true

    func applyDisplayOptions(
        showLineNumbers: Bool,
        showGutterIcons: Bool,
        showFoldingOutline: Bool,
        highlightCurrentLine: Bool
    ) {
        let changed = self.showLineNumbers != showLineNumbers
            || self.showGutterIcons != showGutterIcons
            || self.showFoldingOutline != showFoldingOutline
            || self.highlightCurrentLine != highlightCurrentLine
        guard changed else { return }
        self.showLineNumbers = showLineNumbers
        self.showGutterIcons = showGutterIcons
        self.showFoldingOutline = showFoldingOutline
        self.highlightCurrentLine = highlightCurrentLine
        needsDisplay = true
    }

    private var editorGutterOriginX: CGFloat {
        isBlameVisible ? EditorLayoutMetrics.blameMetadataWidth : 0
    }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [
                .mouseMoved,
                .mouseEnteredAndExited,
                .cursorUpdate,
                .activeAlways,
                .inVisibleRect
            ],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    func attach(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        self.scrollView = scrollView
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        refreshLineNumberLayout()
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleScrollRefresh()
            }
        }
    }

    func refreshLineNumberLayout() {
        guard let textView else { return }
        let maximumLineNumber = max(1, (textView as? CodeTextView)?.lineCount() ?? 1)
        let editorFont = textView.font ?? MacIDEATheme.editorFont(size: 13)
        let lineNumberFont = EditorGutterLayout.lineNumberFont(for: editorFont)
        let textWidth = (String(maximumLineNumber) as NSString).size(
            withAttributes: [.font: lineNumberFont]
        ).width
        let nextLayout = EditorGutterLayout(lineNumberTextWidth: textWidth, isSearchPreview: isSearchPreview)
        guard gutterLayout != nextLayout else { return }
        gutterLayout = nextLayout
        onStandardWidthChange?(nextLayout.width)
        needsDisplay = true
    }

    fileprivate func applyAppearance(_ palette: CodeEditorPalette, isTransparent: Bool = false) {
        guard self.palette != palette
            || displaysTransparentBackground != isTransparent else { return }
        self.palette = palette
        displaysTransparentBackground = isTransparent
        layer?.backgroundColor = (isTransparent ? NSColor.clear : palette.gutterBackground).cgColor
        needsDisplay = true
    }

    private func scheduleScrollRefresh() {
        guard !scrollRefreshScheduled else { return }
        scrollRefreshScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.scrollRefreshScheduled = false
            self.needsDisplay = true
            self.layoutBlameButtons()
        }
    }

    func update(
        blameLines: [GitBlameLine],
        isVisible: Bool,
        onSelect: @escaping (GitBlameLine) -> Void
    ) {
        blameByLine = Dictionary(blameLines.map { ($0.line, $0) }, uniquingKeysWith: { _, latest in latest })
        isBlameVisible = isVisible
        onSelectBlame = onSelect
        hideAllBlameButtons()
        layoutBlameButtons()
        needsDisplay = true
    }

    func updateFoldRegions(
        _ regions: [JavaFoldRegion],
        collapsedIDs: Set<String>,
        snapshot: FoldVisibilitySnapshot? = nil,
        onToggle: @escaping (JavaFoldRegion) -> Void
    ) {
        foldRegions = regions
        collapsedFoldIDs = collapsedIDs
        onToggleFold = onToggle
        let resolvedSnapshot: FoldVisibilitySnapshot
        if let snapshot {
            resolvedSnapshot = snapshot
        } else if let codeTextView = textView as? CodeTextView {
            codeTextView.syncLineIndexIfNeeded()
            resolvedSnapshot = FoldVisibilitySnapshot.build(
                regions: regions,
                collapsedIDs: collapsedIDs,
                lineIndex: codeTextView.currentLineIndex
            )
        } else {
            resolvedSnapshot = FoldVisibilitySnapshot.build(
                regions: regions,
                collapsedIDs: collapsedIDs,
                lineIndex: TextLineIndex(source: (textView?.string ?? "") as NSString)
            )
        }
        foldVisibilitySnapshot = resolvedSnapshot
        // Only track active hover fade-outs (0–5 IDs). Collapsed regions always render at
        // opacity 1.0 in `foldIndicatorOpacity(for:)` and never belong in `foldIndicatorOpacities`.
        if !foldIndicatorOpacities.isEmpty {
            let availableIDs = Set(regions.map(\.id))
            foldIndicatorOpacities = foldIndicatorOpacities.filter { id, _ in
                availableIDs.contains(id) && !collapsedIDs.contains(id)
            }
        }
        if let hoveredFoldID,
           !resolvedSnapshot.visibleFoldRegions.contains(where: { $0.id == hoveredFoldID }) {
            self.hoveredFoldID = nil
        }
        if foldIndicatorOpacities.isEmpty,
           hoveredFoldID == nil || collapsedIDs.contains(hoveredFoldID!) {
            foldIndicatorAnimationTimer?.invalidate()
            foldIndicatorAnimationTimer = nil
        }
        layoutBlameButtons()
        needsDisplay = true
    }

    func updateImplementationMarkers(
        _ markers: [JavaImplementationMarker],
        onSelect: @escaping (JavaImplementationMarker) -> Void
    ) {
        implementationMarkers = markers
        implementationMarkersByLine = Dictionary(grouping: markers, by: \.line)
        onSelectImplementation = onSelect
        needsDisplay = true
    }

    func updateRunnableMarkers(
        _ markers: [DocumentRunnable],
        onRun: @escaping (DocumentRunnable) -> Void,
        onDebug: @escaping (DocumentRunnable) -> Void,
        onModify: @escaping (DocumentRunnable) -> Void
    ) {
        runnableMarkers = markers
        runnableMarkersByLine = Dictionary(grouping: markers, by: \.line)
        onRunRunnable = onRun
        onDebugRunnable = onDebug
        onModifyRunnable = onModify
        needsDisplay = true
    }

    func updateColorSwatches(
        _ swatches: [Int: EditorColorSwatch],
        onSelect: @escaping (EditorColorSwatch, NSRect) -> Void
    ) {
        guard colorSwatchesByLine != swatches else {
            onSelectColorSwatch = onSelect
            return
        }
        colorSwatchesByLine = swatches
        onSelectColorSwatch = onSelect
        needsDisplay = true
    }

    func updateDebugBreakpointLines(
        _ states: [Int: EditorDebugBreakpointState],
        onToggle: @escaping (Int) -> Void,
        canAdd: ((Int) -> Bool)? = nil,
        onEdit: ((Int) -> Void)? = nil,
        onRemove: ((Int) -> Void)? = nil,
        onSetEnabled: ((Int, Bool) -> Void)? = nil,
        onToggleAll: (() -> Void)? = nil,
        onRunToCursor: ((Int) -> Void)? = nil,
        isRunToCursorEnabled: Bool = false,
        areBreakpointsMuted: Bool = false
    ) {
        debugBreakpointLines = Set(states.keys.map { max(0, $0 - 1) })
        debugBreakpointStatesByLine = Dictionary(
            uniqueKeysWithValues: states.map { (max(0, $0.key - 1), $0.value) }
        )
        onToggleDebugBreakpoint = onToggle
        canAddDebugBreakpoint = canAdd
        onEditDebugBreakpoint = onEdit
        onRemoveDebugBreakpoint = onRemove
        onSetDebugBreakpointEnabled = onSetEnabled
        onToggleAllDebugBreakpoints = onToggleAll
        self.onRunToCursor = onRunToCursor
        self.isRunToCursorEnabled = isRunToCursorEnabled
        self.areBreakpointsMuted = areBreakpointsMuted
        needsDisplay = true
    }

    func updateCurrentExecutionLine(_ line: Int?) {
        currentExecutionLine = line.map { max(0, $0 - 1) }
        needsDisplay = true
    }

    func updateDebugBreakpointMessages(_ messages: [Int: String]) {
        debugBreakpointMessagesByLine = messages.reduce(into: [:]) {
            $0[max(0, $1.key - 1)] = $1.value
        }
    }

    func updateGitLineChanges(
        _ markers: [GitLineChangeMarker],
        onShow: @escaping (GitLineChangeMarker) -> Void,
        onStage: ((GitLineChangeMarker) -> Void)? = nil,
        onUnstage: ((GitLineChangeMarker) -> Void)? = nil,
        onDiscard: ((GitLineChangeMarker) -> Void)? = nil
    ) {
        gitLineChangeMarkersByLine = Dictionary(uniqueKeysWithValues: markers.map { ($0.line, $0) })
        onShowGitLineChange = onShow
        onStageGitLineChange = onStage
        onUnstageGitLineChange = onUnstage
        onDiscardGitLineChange = onDiscard
        needsDisplay = true
    }

    private func dequeueBlameButton(for blame: GitBlameLine) -> ClosureButton {
        let button: ClosureButton
        if let recycled = blameButtonPool.popLast() {
            button = recycled
        } else {
            button = ClosureButton(title: "") {}
            button.isBordered = false
            button.setAccessibilityElement(true)
            button.setAccessibilityRole(.button)
            addSubview(button)
        }
        let selectHandler = onSelectBlame
        button.handler = { selectHandler?(blame) }
        button.setAccessibilityLabel(
            "Line \(blame.line + 1): \(blame.date), \(blame.authorName)"
        )
        button.toolTip = "\(blame.authorName) · \(blame.date) · \(blame.commitHash.prefix(8))"
        return button
    }

    private func layoutBlameButtons() {
        guard isBlameVisible,
              let textView,
              let scrollView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            hideAllBlameButtons()
            return
        }
        let source = textView.string as NSString
        let visibleRect = scrollView.documentVisibleRect
        guard let visibleLines = visibleLineRange(
            source: source,
            visibleRect: visibleRect,
            layoutManager: layoutManager,
            textContainer: textContainer,
            textView: textView
        ) else {
            hideAllBlameButtons()
            return
        }
        let firstVisibleLine = visibleLines.lowerBound
        let snapshot = foldVisibilitySnapshot
        var nextActiveButtons: [Int: ClosureButton] = [:]
        var accessibilityButtons: [NSButton] = []
        var line = visibleLines.lowerBound
        while line <= visibleLines.upperBound {
            if snapshot.isLineHidden(line) {
                line = snapshot.nextVisibleLine(from: line)
                continue
            }
            defer { line += 1 }
            guard let blame = blameByLine[line],
                  showsBlameMetadata(line: line, firstVisibleLine: firstVisibleLine) else { continue }
            let characterIndex = characterOffset(forLine: line, in: source)
            guard characterIndex < source.length else { continue }
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: characterIndex)
            guard glyphIndex < layoutManager.numberOfGlyphs else { continue }
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let y = lineRect.minY + textView.textContainerOrigin.y - visibleRect.minY
            let frame = NSRect(
                x: 0,
                y: y,
                width: EditorLayoutMetrics.blameMetadataWidth,
                height: max(16, lineRect.height)
            )
            guard frame.intersects(bounds) else { continue }
            let button = activeBlameButtons.removeValue(forKey: line) ?? dequeueBlameButton(for: blame)
            let selectHandler = onSelectBlame
            button.handler = { selectHandler?(blame) }
            button.frame = frame
            button.isHidden = false
            nextActiveButtons[line] = button
            accessibilityButtons.append(button)
        }
        for (_, unused) in activeBlameButtons {
            unused.isHidden = true
            blameButtonPool.append(unused)
        }
        activeBlameButtons = nextActiveButtons
        setAccessibilityChildren(accessibilityButtons.sorted { $0.frame.minY < $1.frame.minY })
    }

    private func hideAllBlameButtons() {
        for (_, button) in activeBlameButtons {
            button.isHidden = true
            blameButtonPool.append(button)
        }
        activeBlameButtons.removeAll(keepingCapacity: true)
        setAccessibilityChildren([])
    }

    private func visibleLineRange(
        source: NSString,
        visibleRect: NSRect,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        textView: NSTextView
    ) -> ClosedRange<Int>? {
        guard layoutManager.numberOfGlyphs > 0 else { return nil }
        let textContainerVisibleRect = NSRect(
            x: visibleRect.minX - textView.textContainerOrigin.x,
            y: visibleRect.minY - textView.textContainerOrigin.y,
            width: visibleRect.width,
            height: visibleRect.height
        )
        let glyphRange = layoutManager.glyphRange(
            forBoundingRect: textContainerVisibleRect,
            in: textContainer
        )
        guard glyphRange.length > 0 else { return nil }
        let firstGlyph = min(glyphRange.location, layoutManager.numberOfGlyphs - 1)
        let lastGlyph = min(NSMaxRange(glyphRange) - 1, layoutManager.numberOfGlyphs - 1)
        let firstCharacter = layoutManager.characterIndexForGlyph(at: firstGlyph)
        let lastCharacter = layoutManager.characterIndexForGlyph(at: lastGlyph)
        let codeTextView = textView as? CodeTextView
        let firstLine = codeTextView?.lineNumber(at: firstCharacter, in: source)
            ?? source.substring(to: min(source.length, firstCharacter))
                .reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        let lastLine = codeTextView?.lineNumber(at: lastCharacter, in: source)
            ?? source.substring(to: min(source.length, lastCharacter))
                .reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        return firstLine...max(firstLine, lastLine)
    }

    private func showsBlameMetadata(line: Int, firstVisibleLine: Int) -> Bool {
        guard let blame = blameByLine[line] else { return false }
        return EditorLayoutMetrics.showsBlameMetadata(
            line: line,
            firstVisibleLine: firstVisibleLine,
            commitHash: blame.commitHash,
            previousCommitHash: blameByLine[line - 1]?.commitHash
        )
    }

    private func characterOffset(forLine targetLine: Int, in source: NSString) -> Int {
        if let codeTextView = textView as? CodeTextView {
            return codeTextView.characterOffset(forLine: targetLine, in: source)
        }
        var line = 0
        var offset = 0
        while line < targetLine, offset < source.length {
            offset = NSMaxRange(source.lineRange(for: NSRange(location: offset, length: 0)))
            line += 1
        }
        return offset
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if !displaysTransparentBackground {
            palette.gutterBackground.setFill()
            dirtyRect.fill()
        }
        guard let textView,
              let scrollView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        let visibleRect = scrollView.documentVisibleRect
        let textContainerVisibleRect = NSRect(
            x: visibleRect.minX - textView.textContainerOrigin.x,
            y: visibleRect.minY - textView.textContainerOrigin.y,
            width: visibleRect.width,
            height: visibleRect.height
        )
        let glyphRange = layoutManager.glyphRange(
            forBoundingRect: textContainerVisibleRect,
            in: textContainer
        )
        guard layoutManager.numberOfGlyphs > 0 else {
            let lineHeight = max(
                18,
                layoutManager.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: 13))
            )
            if showLineNumbers {
                drawLineNumber(1, y: textView.textContainerInset.height, height: lineHeight)
            }
            drawEditorDivider(in: dirtyRect)
            return
        }

        guard let text = textView.textStorage?.mutableString else { return }
        let codeTextView = textView as? CodeTextView
        let caret = min(textView.selectedRange().location, text.length)
        let currentLine = codeTextView?.lineNumber(at: caret, in: text)
            ?? text.substring(to: caret).reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        var glyphIndex = min(glyphRange.location, layoutManager.numberOfGlyphs - 1)
        let firstCharacter = layoutManager.characterIndexForGlyph(at: glyphIndex)
        let firstLine = codeTextView?.lineNumber(at: firstCharacter, in: text)
            ?? text.substring(to: min(text.length, firstCharacter))
                .reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        let maxGlyph = min(NSMaxRange(glyphRange), layoutManager.numberOfGlyphs)
        let snapshot = foldVisibilitySnapshot
        let totalLineCount = codeTextView?.lineCount() ?? Int.max
        var currentZeroBasedLine = firstLine
        var lastVisibleLine = firstLine

        while glyphIndex < maxGlyph, currentZeroBasedLine < totalLineCount {
            if snapshot.isLineHidden(currentZeroBasedLine) {
                let nextVisible = snapshot.nextVisibleLine(from: currentZeroBasedLine)
                guard nextVisible < totalLineCount else { break }
                let nextCharOffset = characterOffset(forLine: nextVisible, in: text)
                guard nextCharOffset < text.length else { break }
                let nextGlyph = layoutManager.glyphIndexForCharacter(at: nextCharOffset)
                currentZeroBasedLine = nextVisible
                glyphIndex = max(glyphIndex + 1, nextGlyph)
                continue
            }
            let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
            let lineRange = codeTextView?.lineRange(forLine: currentZeroBasedLine, in: text)
                ?? text.lineRange(for: NSRange(location: characterIndex, length: 0))
            guard lineRange.location < text.length else { break }
            let lineGlyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            // Anchor numbers, runnable markers and breakpoints to the logical
            // line's first visual fragment when the viewport starts mid-wrap.
            let lineRect = layoutManager.lineFragmentRect(
                forGlyphAt: min(lineGlyphRange.location, layoutManager.numberOfGlyphs - 1),
                effectiveRange: nil
            )
            let y = lineRect.minY + textView.textContainerOrigin.y - visibleRect.minY
            let lineNumber = currentZeroBasedLine + 1
            lastVisibleLine = currentZeroBasedLine
            if highlightCurrentLine, currentZeroBasedLine == currentLine {
                palette.currentLine.setFill()
                NSRect(
                    x: bounds.minX + EditorLayoutMetrics.currentLineHorizontalInset,
                    y: y,
                    width: max(0, bounds.width - EditorLayoutMetrics.currentLineHorizontalInset * 2),
                    height: lineRect.height
                ).fill()
            }
            if !isBlameVisible,
               hoveredDebugBreakpointLine == currentZeroBasedLine {
                // Keep the hover affordance attached to the forgiving IDEA-style
                // breakpoint hit target, not only to the 14 px marker column.
                palette.foldHover.withAlphaComponent(0.7).setFill()
                NSRect(
                    x: editorGutterOriginX + gutterLayout.breakpointInteractionRange.lowerBound,
                    y: y,
                    width: EditorGutterLayout.width(of: gutterLayout.breakpointInteractionRange),
                    height: lineRect.height
                ).fill()
            }
            if currentExecutionLine == currentZeroBasedLine {
                palette.executionLine.setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: lineRect.height).fill()
            }
            if isBlameVisible,
               let blame = blameByLine[currentZeroBasedLine],
               showsBlameMetadata(line: currentZeroBasedLine, firstVisibleLine: firstLine) {
                drawBlame(blame, y: y, height: lineRect.height)
            }
            if !isSearchPreview {
                if !isBlameVisible, let state = debugBreakpointStatesByLine[currentZeroBasedLine] {
                    drawDebugBreakpoint(y: y, height: lineRect.height, state: state)
                } else if !isBlameVisible,
                          hoveredDebugBreakpointLine == currentZeroBasedLine,
                          canAddDebugBreakpoint?(currentZeroBasedLine) == true {
                    drawDebugBreakpointHover(y: y, height: lineRect.height)
                } else if showGutterIcons {
                    if let lineRunnables = runnableMarkersByLine[lineNumber], !lineRunnables.isEmpty {
                        drawRunnableMarker(y: y, height: lineRect.height)
                    } else if let swatch = colorSwatchesByLine[lineNumber] {
                        drawColorSwatch(swatch, y: y, height: lineRect.height)
                    }
                    let markers = implementationMarkersByLine[currentZeroBasedLine] ?? []
                    for marker in markers {
                        drawImplementationMarker(
                            marker,
                            sharesLine: markers.count > 1,
                            y: y,
                            height: lineRect.height
                        )
                    }
                }
                // Draw the current execution marker after the breakpoint marker so
                // a stopped frame remains visually dominant when both share a line.
                if currentExecutionLine == currentZeroBasedLine {
                    drawCurrentExecutionLine(y: y, height: lineRect.height)
                }
                if let marker = gitLineChangeMarkersByLine[currentZeroBasedLine] {
                    // A changed logical line can occupy several visual fragments.
                    let lastLineRect = layoutManager.lineFragmentRect(
                        forGlyphAt: min(max(0, NSMaxRange(lineGlyphRange) - 1), layoutManager.numberOfGlyphs - 1),
                        effectiveRange: nil
                    )
                    drawGitLineChange(
                        marker, y: y,
                        height: marker.kind == .deleted ? lineRect.height : lastLineRect.maxY - lineRect.minY,
                        snapshot: snapshot
                    )
                }
            }
            if showLineNumbers {
                drawLineNumber(lineNumber, y: y, height: lineRect.height)
            }

            let nextGlyph = NSMaxRange(lineGlyphRange)
            glyphIndex = nextGlyph > glyphIndex ? nextGlyph : glyphIndex + 1
            currentZeroBasedLine += 1
        }

        if showFoldingOutline {
            drawFoldIndicators(
                visibleLineRange: firstLine...max(firstLine, lastVisibleLine),
                source: text,
                visibleRect: visibleRect,
                layoutManager: layoutManager
            )
        }
        drawEditorDivider(in: dirtyRect)
    }

    private func drawEditorDivider(in dirtyRect: NSRect) {
        palette.gutterDivider.setFill()
        if isBlameVisible {
            NSRect(
                x: EditorLayoutMetrics.blameMetadataWidth,
                y: dirtyRect.minY,
                width: 1,
                height: dirtyRect.height
            ).fill()
        }
        if isSearchPreview {
            NSRect(x: gutterLayout.lineNumberRange.upperBound - 1,
                   y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        }
        NSRect(
            x: bounds.width - 1,
            y: dirtyRect.minY,
            width: 1,
            height: dirtyRect.height
        ).fill()
    }

    private func drawFoldIndicators(
        visibleLineRange: ClosedRange<Int>,
        source: NSString,
        visibleRect: NSRect,
        layoutManager: NSLayoutManager
    ) {
        let regions = foldVisibilitySnapshot.visibleFoldRegions
        guard !regions.isEmpty else { return }
        // Binary-search the first fold region whose startLine >= visibleLineRange.lowerBound
        // so non-contiguous layout is never forced past the visible viewport.
        var low = 0
        var high = regions.count
        while low < high {
            let mid = (low + high) / 2
            if regions[mid].startLine < visibleLineRange.lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var index = low
        while index < regions.count {
            let region = regions[index]
            if region.startLine > visibleLineRange.upperBound {
                break
            }
            index += 1
            let characterIndex = characterOffset(forLine: region.startLine, in: source)
            guard characterIndex < source.length else { continue }
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: characterIndex)
            guard glyphIndex < layoutManager.numberOfGlyphs else { continue }
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let y = lineRect.minY + (textView?.textContainerOrigin.y ?? 0) - visibleRect.minY
            guard y + lineRect.height >= 0, y <= bounds.height else { continue }
            if hoveredFoldID == region.id && !collapsedFoldIDs.contains(region.id) {
                drawHoveredFoldScopeGuide(
                    for: region,
                    startY: y,
                    startHeight: max(lineRect.height, 16),
                    visibleLineRange: visibleLineRange,
                    source: source,
                    visibleRect: visibleRect,
                    layoutManager: layoutManager
                )
            }
            drawFoldIndicator(region, y: y, height: max(lineRect.height, 16))
        }
    }

    /// Draws JetBrains-style vertical fold scope guide along the fold gutter lane
    /// when hovering an expanded fold chevron so the user sees the exact block scope.
    private func drawHoveredFoldScopeGuide(
        for region: JavaFoldRegion,
        startY: CGFloat,
        startHeight: CGFloat,
        visibleLineRange: ClosedRange<Int>,
        source: NSString,
        visibleRect: NSRect,
        layoutManager: NSLayoutManager
    ) {
        let centerX = editorGutterOriginX + gutterLayout.foldRange.lowerBound
            + EditorGutterLayout.width(of: gutterLayout.foldRange) / 2
        let guideStartY = startY + startHeight / 2 + 5
        var guideEndY = bounds.height
        var hasBottomCap = false

        // Only query the closing line's layout rect when `region.endLine` is already
        // within the visible viewport; otherwise draw to the bottom of the viewport
        // without forcing full-document layout of tens of thousands of off-screen lines.
        if region.endLine <= visibleLineRange.upperBound {
            let endCharOffset = characterOffset(forLine: region.endLine, in: source)
            if endCharOffset < source.length {
                let endGlyphIndex = layoutManager.glyphIndexForCharacter(at: endCharOffset)
                if endGlyphIndex < layoutManager.numberOfGlyphs {
                    let endLineRect = layoutManager.lineFragmentRect(forGlyphAt: endGlyphIndex, effectiveRange: nil)
                    let endY = endLineRect.minY + (textView?.textContainerOrigin.y ?? 0) - visibleRect.minY
                    let cappedEnd = endY + max(endLineRect.height, 16) / 2
                    if cappedEnd <= bounds.height + 2 {
                        guideEndY = cappedEnd
                        hasBottomCap = true
                    }
                }
            }
        }
        guard guideEndY > guideStartY else { return }

        let laneX = editorGutterOriginX + gutterLayout.foldRange.lowerBound
        let laneWidth = EditorGutterLayout.width(of: gutterLayout.foldRange)
        palette.foldHover.withAlphaComponent(palette.effectiveIsDark ? 0.16 : 0.12).setFill()
        NSRect(
            x: laneX + 1,
            y: startY,
            width: max(2, laneWidth - 2),
            height: max(startHeight, guideEndY - startY + 6)
        ).fill()

        let guide = NSBezierPath()
        guide.move(to: NSPoint(x: centerX, y: guideStartY))
        guide.line(to: NSPoint(x: centerX, y: guideEndY))
        if hasBottomCap {
            guide.move(to: NSPoint(x: centerX - 3, y: guideEndY))
            guide.line(to: NSPoint(x: centerX + 3, y: guideEndY))
        }
        palette.foldIndicatorHover.withAlphaComponent(0.75).setStroke()
        guide.lineWidth = 1.2
        guide.lineCapStyle = .round
        guide.stroke()
    }

    private func drawLineNumber(_ number: Int, y: CGFloat, height: CGFloat) {
        let label = String(number) as NSString
        let editorFont = textView?.font ?? MacIDEATheme.editorFont(size: 13)
        let isExecutionLine = currentExecutionLine == number - 1
        let isBreakpointLine = debugBreakpointStatesByLine[number - 1] != nil
        let attributes: [NSAttributedString.Key: Any] = [
            .font: isExecutionLine
                ? MacIDEATheme.editorFont(
                    size: max(8, editorFont.pointSize - 1),
                    weight: .semibold
                )
                : EditorGutterLayout.lineNumberFont(for: editorFont),
            .foregroundColor: isExecutionLine
                ? palette.link
                : (isBreakpointLine ? palette.text : palette.lineNumber)
        ]
        let size = label.size(withAttributes: attributes)
        let centeredY = y + max(0, (height - size.height) / 2)
        label.draw(
            at: NSPoint(
                x: editorGutterOriginX + max(
                    gutterLayout.lineNumberRange.lowerBound,
                    gutterLayout.lineNumberRange.upperBound
                        - size.width
                        - gutterLayout.numberTrailingPadding
                ),
                y: centeredY
            ),
            withAttributes: attributes
        )
    }

    private func drawFoldIndicator(_ region: JavaFoldRegion, y: CGFloat, height: CGFloat) {
        let opacity = foldIndicatorOpacity(for: region)
        guard opacity > 0.01 else { return }
        let centerY = y + height / 2
        let editorFont = textView?.font ?? MacIDEATheme.editorFont(size: 13)
        let lineNumberFont = EditorGutterLayout.lineNumberFont(for: editorFont)
        // Match the line number's visual glyph height while preserving the
        // narrower chevron geometry chosen for the gutter.
        let symbolSize = max(6, lineNumberFont.capHeight - 1)
        let symbolWidth = symbolSize * 0.55
        let leftX = editorGutterOriginX + gutterLayout.foldRange.lowerBound
            + (EditorGutterLayout.width(of: gutterLayout.foldRange) - symbolWidth) / 2
        let rightX = leftX + symbolWidth
        let path = NSBezierPath()
        if collapsedFoldIDs.contains(region.id) {
            path.move(to: NSPoint(x: leftX, y: centerY - symbolSize / 2))
            path.line(to: NSPoint(x: rightX, y: centerY))
            path.line(to: NSPoint(x: leftX, y: centerY + symbolSize / 2))
        } else {
            let centerX = leftX + symbolWidth / 2
            path.move(to: NSPoint(x: centerX - symbolSize / 2, y: centerY - symbolWidth / 2))
            path.line(to: NSPoint(x: centerX, y: centerY + symbolWidth / 2))
            path.line(to: NSPoint(x: centerX + symbolSize / 2, y: centerY - symbolWidth / 2))
        }
        let isCollapsed = collapsedFoldIDs.contains(region.id)
        let isHovered = hoveredFoldID == region.id
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(opacity)
        (isCollapsed || isHovered ? palette.foldIndicatorHover : palette.foldIndicator).setStroke()
        path.lineWidth = (isCollapsed || isHovered) ? 1.5 : 1.3
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawImplementationMarker(
        _ marker: JavaImplementationMarker,
        sharesLine: Bool,
        y: CGFloat,
        height: CGFloat
    ) {
        let markerSize: CGFloat = sharesLine ? 10 : 15
        let horizontalPosition: CGFloat
        if sharesLine {
            horizontalPosition = marker.direction == .up
                ? gutterLayout.implementationRange.lowerBound
                : gutterLayout.implementationRange.upperBound - markerSize
        } else {
            horizontalPosition = gutterLayout.implementationRange.lowerBound
                + (EditorGutterLayout.width(of: gutterLayout.implementationRange) - markerSize) / 2
        }
        let rect = NSRect(
            x: editorGutterOriginX + horizontalPosition,
            y: y + max(0, (height - markerSize) / 2),
            width: markerSize,
            height: markerSize
        )
        if let image = MacIDEAIcons.implementationMarkerImage(
            isInterface: marker.relation == .interface,
            pointingDown: marker.direction == .down,
            size: markerSize
        ) {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return
        }

        NSColor(red: 0.31, green: 0.67, blue: 0.43, alpha: 0.92).setStroke()
        let path = NSBezierPath(ovalIn: rect)
        path.lineWidth = 1.2
        path.stroke()
    }

    private func drawRunnableMarker(y: CGFloat, height: CGFloat) {
        let size: CGFloat = 13
        let rect = NSRect(x: editorGutterOriginX + gutterLayout.implementationRange.lowerBound
            + (EditorGutterLayout.width(of: gutterLayout.implementationRange) - size) / 2,
            y: y + max(0, (height - size) / 2), width: size, height: size)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX + 3, y: rect.minY + 2))
        path.line(to: NSPoint(x: rect.maxX - 2, y: rect.midY))
        path.line(to: NSPoint(x: rect.minX + 3, y: rect.maxY - 2))
        path.close()
        NSColor.systemGreen.setFill()
        path.fill()
    }

    private func colorSwatchRect(y: CGFloat, height: CGFloat) -> NSRect {
        let size: CGFloat = 11
        return NSRect(
            x: editorGutterOriginX + gutterLayout.implementationRange.lowerBound
                + (EditorGutterLayout.width(of: gutterLayout.implementationRange) - size) / 2,
            y: y + max(0, (height - size) / 2),
            width: size,
            height: size
        )
    }

    private func drawColorSwatch(_ swatch: EditorColorSwatch, y: CGFloat, height: CGFloat) {
        let rect = colorSwatchRect(y: y, height: height)
        let clipPath = NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5)
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        // Subtle 2x2 checkerboard backing so translucent RGBA/HSLA swatches remain legible.
        if swatch.alpha < 0.99 {
            NSColor.white.setFill()
            rect.fill()
            NSColor(white: 0.78, alpha: 1.0).setFill()
            let halfW = rect.width / 2
            let halfH = rect.height / 2
            NSRect(x: rect.minX, y: rect.minY, width: halfW, height: halfH).fill()
            NSRect(x: rect.minX + halfW, y: rect.minY + halfH, width: halfW, height: halfH).fill()
        }
        NSColor(
            srgbRed: CGFloat(swatch.red),
            green: CGFloat(swatch.green),
            blue: CGFloat(swatch.blue),
            alpha: CGFloat(swatch.alpha)
        ).setFill()
        rect.fill()
        NSGraphicsContext.restoreGraphicsState()

        let strokeColor: NSColor = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.38)
            : NSColor.black.withAlphaComponent(0.28)
        strokeColor.setStroke()
        clipPath.lineWidth = 1
        clipPath.stroke()
    }

    private func drawDebugBreakpoint(
        y: CGFloat,
        height: CGFloat,
        state: EditorDebugBreakpointState
    ) {
        let markerSize = EditorDebugBreakpointAppearance.markerSize
        let rect = NSRect(
            x: editorGutterOriginX + gutterLayout.breakpointRange.lowerBound
                + (EditorGutterLayout.width(of: gutterLayout.breakpointRange) - markerSize) / 2,
            y: y + max(0, (height - markerSize) / 2),
            width: markerSize,
            height: markerSize
        )
        let breakpointAsset = MacIDEAIcons.debuggerBreakpointAssetPath(
            enabled: state.enabled,
            verified: state.verified,
            muted: areBreakpointsMuted
        )
        let themedAsset = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? MacIDEAIcons.darkIdeaAssetPath(for: breakpointAsset)
            : breakpointAsset
        if let image = MacIDEAIcons.ideaImage(resourcePath: themedAsset)
            ?? MacIDEAIcons.ideaImage(resourcePath: breakpointAsset) {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return
        }

        // Keep a local fallback for an unbundled preview or a damaged asset.
        let path = NSBezierPath(ovalIn: rect)
        let isInactive = areBreakpointsMuted || !state.enabled
        EditorDebugBreakpointAppearance.enabledColor
            .withAlphaComponent(isInactive ? 0.42 : 1)
            .setFill()
        path.fill()
    }

    private func drawDebugBreakpointHover(y: CGFloat, height: CGFloat) {
        let markerSize = EditorDebugBreakpointAppearance.markerSize
        let rect = NSRect(
            x: editorGutterOriginX + gutterLayout.breakpointRange.lowerBound
                + (EditorGutterLayout.width(of: gutterLayout.breakpointRange) - markerSize) / 2,
            y: y + max(0, (height - markerSize) / 2),
            width: markerSize,
            height: markerSize
        )
        let breakpointAsset = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? MacIDEAIcons.darkIdeaAssetPath(for: "debugger/db_set_breakpoint.svg")
            : "debugger/db_set_breakpoint.svg"
        if let image = MacIDEAIcons.ideaImage(resourcePath: breakpointAsset)
            ?? MacIDEAIcons.ideaImage(resourcePath: "debugger/db_set_breakpoint.svg") {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.82)
        } else {
            EditorDebugBreakpointAppearance.enabledColor.withAlphaComponent(0.82).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
    }

    private func drawCurrentExecutionLine(y: CGFloat, height: CGFloat) {
        let markerSize: CGFloat = 14
        let rect = NSRect(
            // Keep the execution arrow in the right edge of the line-number
            // column so a breakpoint on the same line remains visible. IDEA
            // uses two distinct gutter signals for these states.
            x: editorGutterOriginX + gutterLayout.lineNumberRange.upperBound - markerSize,
            y: y + max(0, (height - markerSize) / 2),
            width: markerSize,
            height: markerSize
        )
        if let image = MacIDEAIcons.ideaImage(resourcePath: "debugger/threadCurrent.svg") {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return
        }
        let centerY = y + height / 2
        let left = rect.minX + 2
        let path = NSBezierPath()
        path.move(to: NSPoint(x: left, y: centerY))
        path.line(to: NSPoint(x: left + 10, y: centerY - 5))
        path.line(to: NSPoint(x: left + 10, y: centerY + 5))
        path.close()
        NSColor(calibratedRed: 0.32, green: 0.64, blue: 1, alpha: 1).setFill()
        path.fill()
    }

    private func drawGitLineChange(
        _ marker: GitLineChangeMarker,
        y: CGFloat,
        height: CGFloat,
        snapshot: FoldVisibilitySnapshot
    ) {
        let color: NSColor
        switch marker.kind {
        case .added: color = palette.gitAdded
        case .modified: color = palette.gitModified
        case .deleted: color = palette.gitDeleted
        }
        color.setFill()
        let joinsPrevious = joinsGitLineChange(marker, at: marker.line - 1, snapshot: snapshot)
        let joinsNext = joinsGitLineChange(marker, at: marker.line + 1, snapshot: snapshot)
        let topInset: CGFloat = joinsPrevious ? 0 : 1
        let bottomInset: CGFloat = joinsNext ? 0 : 1
        let markerHeight = marker.kind == .deleted ? 3 : max(4, height - topInset - bottomInset)
        let rect = NSRect(
            x: editorGutterOriginX + gutterLayout.gitChangeRange.lowerBound,
            y: marker.kind == .deleted ? y + max(1, (height - markerHeight) / 2) : y + topInset,
            width: EditorGutterLayout.width(of: gutterLayout.gitChangeRange),
            height: markerHeight
        )
        let radius: CGFloat = 1.5
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        // Round only the ends of a change block; adjacent lines share a solid edge.
        if joinsPrevious {
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: radius).fill()
        }
        if joinsNext {
            NSRect(x: rect.minX, y: rect.maxY - radius, width: rect.width, height: radius).fill()
        }
    }

    private func joinsGitLineChange(
        _ marker: GitLineChangeMarker,
        at line: Int,
        snapshot: FoldVisibilitySnapshot
    ) -> Bool {
        guard marker.kind != .deleted, !snapshot.isLineHidden(line),
              let adjacent = gitLineChangeMarkersByLine[line] else { return false }
        return adjacent.kind == marker.kind && adjacent.hunkID == marker.hunkID
    }

    private var centeredParagraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return style
    }

    private func drawBlame(_ blame: GitBlameLine, y: CGFloat, height: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let font = textView?.font ?? MacIDEATheme.editorFont(size: 13)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: palette.blameText,
            .paragraphStyle: style
        ]
        let label = "\(blame.authorName) · \(blame.date)" as NSString
        let labelHeight = label.size(withAttributes: attributes).height
        label.draw(
            in: NSRect(
                x: 6,
                y: y + max(0, (height - labelHeight) / 2) - MacIDEATheme.editorBaselineLift,
                width: EditorLayoutMetrics.blameMetadataWidth - 12,
                height: height
            ),
            withAttributes: attributes
        )
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if !isPointerInGutter {
            isPointerInGutter = true
            needsDisplay = true
        }
        let point = convert(event.locationInWindow, from: nil)
        updateFoldHover(at: point)
        updateBreakpointHover(at: point)
        updateBreakpointToolTip(at: point)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if !isPointerInGutter {
            isPointerInGutter = true
            needsDisplay = true
        }
        let point = convert(event.locationInWindow, from: nil)
        updateFoldHover(at: point)
        updateBreakpointHover(at: point)
        updateBreakpointToolTip(at: point)
        if let swatch = colorSwatch(at: point) {
            toolTip = String(format: NSLocalizedString("Color %@ — Click to edit", comment: ""), swatch.rawText)
            NSCursor.pointingHand.set()
        } else if let region = foldRegion(at: point) {
            let lineSpan = max(1, region.endLine - region.startLine + 1)
            let isCollapsed = collapsedFoldIDs.contains(region.id)
            let label = region.summary ?? "\(lineSpan) lines"
            toolTip = isCollapsed
                ? "Expand \(label) (⌘+ / ⌃+)"
                : "Collapse \(label) (⌘- / ⌃-)"
            NSCursor.pointingHand.set()
        } else if isBreakpointTarget(at: point) {
            NSCursor.pointingHand.set()
        } else {
            // Tracking events do not always trigger `cursorUpdate` when the
            // pointer moves between gutter columns. Reset explicitly so a
            // stale pointing-hand cursor cannot leak into the editor.
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if colorSwatch(at: point) != nil {
            NSCursor.pointingHand.set()
            return
        }
        if foldRegion(at: point) != nil {
            NSCursor.pointingHand.set()
            return
        }
        if isBreakpointTarget(at: point) {
            NSCursor.pointingHand.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    private func colorSwatch(at point: NSPoint) -> EditorColorSwatch? {
        let localX = point.x - editorGutterOriginX
        guard gutterLayout.implementationRange.contains(localX),
              let line = editorLine(at: point),
              runnableMarkersByLine[line + 1]?.isEmpty ?? true else {
            return nil
        }
        return colorSwatchesByLine[line + 1]
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if isPointerInGutter {
            isPointerInGutter = false
            needsDisplay = true
        }
        updateFoldHover(at: nil)
        updateBreakpointHover(at: nil)
        toolTip = nil
    }

    private func updateBreakpointHover(at point: NSPoint?) {
        let nextLine = point.flatMap { point -> Int? in
            guard !isBlameVisible,
                  isBreakpointTarget(at: point),
                  let line = editorLine(at: point),
                  canAddDebugBreakpoint?(line) == true else { return nil }
            return line
        }
        guard hoveredDebugBreakpointLine != nextLine else { return }
        hoveredDebugBreakpointLine = nextLine
        needsDisplay = true
    }

    private func isBreakpointTarget(at point: NSPoint) -> Bool {
        let localX = point.x - editorGutterOriginX
        guard gutterLayout.breakpointInteractionRange.contains(localX),
              let line = editorLine(at: point) else { return false }
        if debugBreakpointStatesByLine[line] != nil { return true }
        return canAddDebugBreakpoint?(line) == true
    }

    private func updateBreakpointToolTip(at point: NSPoint) {
        let localX = point.x - editorGutterOriginX
        guard gutterLayout.breakpointInteractionRange.contains(localX),
              let line = editorLine(at: point) else {
            toolTip = nil
            return
        }
        if let state = debugBreakpointStatesByLine[line] {
            let stateLabel: String
            if !state.enabled {
                stateLabel = "Breakpoint disabled"
            } else {
                stateLabel = state.verified ? "Breakpoint verified" : "Breakpoint not verified"
            }
            let detail = debugBreakpointMessagesByLine[line].map { " — \($0)" } ?? ""
            toolTip = "Line \(line + 1): \(stateLabel)\(detail)"
            return
        }
        guard canAddDebugBreakpoint?(line) == true else {
            // A tooltip here is intentional: it explains why the same gutter
            // gesture works on an executable line but not on a comment or brace.
            toolTip = "Line \(line + 1): Cannot set a breakpoint here"
            return
        }
        toolTip = "Line \(line + 1): Click to set breakpoint"
    }

    private func updateFoldHover(at point: NSPoint?) {
        let nextID = point.flatMap { foldRegion(at: $0)?.id }
        guard hoveredFoldID != nextID else { return }
        hoveredFoldID = nextID
        if foldIndicatorOpacities.isEmpty,
           nextID == nil || collapsedFoldIDs.contains(nextID!) {
            needsDisplay = true
            return
        }
        animateFoldIndicators()
    }

    private func foldIndicatorOpacity(for region: JavaFoldRegion) -> CGFloat {
        if collapsedFoldIDs.contains(region.id) || hoveredFoldID == region.id { return 1 }
        let floor: CGFloat = isPointerInGutter ? 0.82 : 0.46
        return max(floor, foldIndicatorOpacities[region.id] ?? floor)
    }

    private func animateFoldIndicators() {
        guard foldIndicatorAnimationTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.advanceFoldIndicatorAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        foldIndicatorAnimationTimer = timer
    }

    private func advanceFoldIndicatorAnimation() {
        var activeIDs = Set(foldIndicatorOpacities.keys)
        if let hoveredFoldID, !collapsedFoldIDs.contains(hoveredFoldID) {
            activeIDs.insert(hoveredFoldID)
        }
        var hasAnimation = false
        for id in activeIDs {
            if collapsedFoldIDs.contains(id) {
                foldIndicatorOpacities.removeValue(forKey: id)
                continue
            }
            let target: CGFloat = hoveredFoldID == id ? 1 : 0
            let current = foldIndicatorOpacities[id] ?? 0
            let next = current + (target - current) * 0.3
            if abs(next - target) < 0.02 {
                if target == 0 {
                    foldIndicatorOpacities.removeValue(forKey: id)
                } else {
                    foldIndicatorOpacities[id] = target
                }
            } else {
                foldIndicatorOpacities[id] = next
                hasAnimation = true
            }
        }
        needsDisplay = true
        guard !hasAnimation else { return }
        foldIndicatorAnimationTimer?.invalidate()
        foldIndicatorAnimationTimer = nil
    }

    private func resolvedVisibleLine(
        forGlyphIndex glyphIndex: Int,
        layoutManager: NSLayoutManager,
        source: NSString,
        textView: NSTextView
    ) -> Int {
        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        let rawLine = (textView as? CodeTextView)?.lineNumber(at: characterIndex, in: source)
            ?? source.substring(to: min(characterIndex, source.length)).reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        guard foldVisibilitySnapshot.isLineHidden(rawLine) else { return rawLine }
        // Defensive safeguard when a fragment mixes leading null glyphs with a visible line:
        // map to the first visible line in the same fragment, or fall back to next visible line.
        var fragmentRange = NSRange()
        _ = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &fragmentRange)
        if fragmentRange.length > 0 {
            let lastGlyph = min(NSMaxRange(fragmentRange) - 1, layoutManager.numberOfGlyphs - 1)
            let lastChar = layoutManager.characterIndexForGlyph(at: lastGlyph)
            let endLine = (textView as? CodeTextView)?.lineNumber(at: lastChar, in: source) ?? rawLine
            if !foldVisibilitySnapshot.isLineHidden(endLine) {
                return endLine
            }
        }
        return foldVisibilitySnapshot.nextVisibleLine(from: rawLine)
    }

    func foldRegion(at point: NSPoint) -> JavaFoldRegion? {
        guard showFoldingOutline else { return nil }
        let localX = point.x - editorGutterOriginX
        guard gutterLayout.foldRange.contains(localX),
              let line = editorLine(at: point) else { return nil }
        return foldVisibilitySnapshot.visibleFoldByStartLine[line]
    }

    override func mouseDown(with event: NSEvent) {
        guard let textView,
              let scrollView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              layoutManager.numberOfGlyphs > 0 else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let documentY = point.y + scrollView.documentVisibleRect.minY - textView.textContainerOrigin.y
        let glyphIndex = layoutManager.glyphIndex(
            for: NSPoint(x: textView.textContainerInset.width, y: documentY),
            in: textContainer
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else {
            super.mouseDown(with: event)
            return
        }
        let source = textView.string as NSString
        let line = resolvedVisibleLine(
            forGlyphIndex: glyphIndex,
            layoutManager: layoutManager,
            source: source,
            textView: textView
        )
        let characterIndex = (textView as? CodeTextView)?.characterOffset(forLine: line, in: source)
            ?? layoutManager.characterIndexForGlyph(at: glyphIndex)
        if isBlameVisible, point.x < EditorLayoutMetrics.blameMetadataWidth {
            if let blame = blameByLine[line] {
                onSelectBlame?(blame)
            }
            return
        }
        if !isBlameVisible, isBreakpointTarget(at: point) {
            onToggleDebugBreakpoint?(line)
            return
        }
        let gitMarker = gitLineChangeMarkersByLine[line]
        let localX = point.x - editorGutterOriginX
        switch gutterLayout.hitTarget(at: localX, hasGitChange: gitMarker != nil) {
        case .gitChange:
            guard let marker = gitMarker else { return }
            onShowGitLineChange?(marker)
        case .fold:
            guard showFoldingOutline,
                  let region = foldVisibilitySnapshot.visibleFoldByStartLine[line] else { return }
            onToggleFold?(region)
        case .implementation:
            if let runnable = runnableMarkers.first(where: { $0.line == line + 1 }) {
                presentRunnableMenu(runnable, event: event)
                return
            }
            if let swatch = colorSwatchesByLine[line + 1] {
                let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let y = lineRect.minY + textView.textContainerOrigin.y - scrollView.documentVisibleRect.minY
                let rect = colorSwatchRect(y: y, height: lineRect.height)
                onSelectColorSwatch?(swatch, rect)
                return
            }
            let markers = implementationMarkers.filter { $0.line == line }
            let preferredDirection: JavaImplementationDirection = localX
                < gutterLayout.implementationRange.lowerBound
                    + EditorGutterLayout.width(of: gutterLayout.implementationRange) / 2
                ? .up
                : .down
            guard let marker = markers.first(where: { $0.direction == preferredDirection })
                ?? markers.first else { return }
            onSelectImplementation?(marker)
        case .lineNumber, .breakpoint, nil:
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: characterIndex, length: 0))
        }
    }

    /// AppKit dispatches a secondary click to this gutter view without asking
    /// its `menu(for:)` override. Route it through the same shared presenter
    /// used by the left-click runnable marker so right-click Run/Debug/config
    /// actions are available on the actual entry icon.
    override func rightMouseDown(with event: NSEvent) {
        if let nativeMenu = menu(for: event) {
            NSMenu.popUpContextMenu(nativeMenu, with: event, for: self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let localX = point.x - editorGutterOriginX
        if gutterLayout.implementationRange.contains(localX),
           let line = editorLine(at: point),
           let runnable = runnableMarkers.first(where: { $0.line == line + 1 }) {
            presentRunnableMenu(runnable, event: event)
            return nil
        }
        if gutterLayout.breakpointInteractionRange.contains(localX),
           let line = editorLine(at: point) {
            guard let window else { return nil }
            MacIDEAContextMenuPresenter.shared.show(
                items: debugBreakpointContextMenuItems(forLine: line),
                at: window.convertPoint(toScreen: event.locationInWindow),
                appearance: effectiveAppearance,
                locale: .current
            )
            return nil
        }
        if gutterLayout.lineNumberRange.contains(localX),
           let line = editorLine(at: point) {
            guard let window else { return nil }
            var items: [MacIDEAContextMenuItem] = []
            if canToggleBlame, let onToggleBlame {
                items.append(
                    .action(
                        "Annotate with Git Blame",
                        systemImage: "person.text.rectangle",
                        shortcut: isBlameVisible ? "✓" : nil,
                        action: onToggleBlame
                    )
                )
            }
            if let onCopyLineReference {
                items.append(
                    .action("Copy Reference", systemImage: "doc.on.doc") {
                        onCopyLineReference(line)
                    }
                )
            }
            if onRunToCursor != nil {
                if !items.isEmpty { items.append(.separator) }
                items.append(
                    .action("Run to Cursor", isEnabled: isRunToCursorEnabled) { [weak self] in
                        self?.onRunToCursor?(line)
                    }
                )
            }
            guard !items.isEmpty else { return super.menu(for: event) }
            MacIDEAContextMenuPresenter.shared.show(
                items: items,
                at: window.convertPoint(toScreen: event.locationInWindow),
                appearance: effectiveAppearance,
                locale: .current
            )
            return nil
        }
        guard gutterLayout.gitChangeRange.contains(localX),
              let line = editorLine(at: point),
              let marker = gitLineChangeMarkersByLine[line] else {
            return super.menu(for: event)
        }
        contextGitLineChange = marker
        guard let window else { return nil }
        var items: [MacIDEAContextMenuItem] = [
            .action("Show Git Diff", systemImage: "doc.text.magnifyingglass", action: { [weak self] in
                self?.showGitLineChangeFromMenu()
            })
        ]
        if onStageGitLineChange != nil {
            items.append(.action("Stage Change Block", systemImage: "plus.square", action: { [weak self] in
                self?.stageGitLineChangeFromMenu()
            }))
        }
        if onUnstageGitLineChange != nil {
            items.append(.action("Unstage Change Block", systemImage: "arrow.uturn.backward", action: { [weak self] in
                self?.unstageGitLineChangeFromMenu()
            }))
        }
        if onDiscardGitLineChange != nil {
            items += [
                .separator,
                .action("Discard Change Block…", systemImage: "trash", role: .destructive, action: { [weak self] in
                    self?.discardGitLineChangeFromMenu()
                })
            ]
        }
        MacIDEAContextMenuPresenter.shared.show(
            items: items,
            at: window.convertPoint(toScreen: event.locationInWindow),
            appearance: effectiveAppearance,
            locale: Locale.current
        )
        return nil
    }

    private func presentRunnableMenu(_ runnable: DocumentRunnable, event: NSEvent) {
        guard let window else { return }
        MacIDEAContextMenuPresenter.shared.show(
            items: runnableContextMenuItems(for: runnable),
            at: window.convertPoint(toScreen: event.locationInWindow),
            appearance: effectiveAppearance,
            locale: .current
        )
    }

    func runnableContextMenuItems(for runnable: DocumentRunnable) -> [MacIDEAContextMenuItem] {
        // Freeze both the clicked entry and its document-owned callbacks. A
        // marker refresh while the menu is open must not retarget the action.
        let run = onRunRunnable
        let debug = onDebugRunnable
        let modify = onModifyRunnable
        return [
            .action("Run ‘\(runnable.displayName)’", systemImage: "play.fill", isEnabled: run != nil) { run?(runnable) },
            .action("Debug ‘\(runnable.displayName)’", systemImage: "ladybug", isEnabled: debug != nil) { debug?(runnable) },
            .separator,
            .action("Modify Run Configuration…", isEnabled: modify != nil) { modify?(runnable) }
        ]
    }

    func debugBreakpointContextMenuItems(forLine line: Int) -> [MacIDEAContextMenuItem] {
        guard let state = debugBreakpointStatesByLine[line] else {
            guard canAddDebugBreakpoint?(line) == true else { return [] }
            return [.action("Set Breakpoint") { [weak self] in self?.onToggleDebugBreakpoint?(line) }]
        }
        var items: [MacIDEAContextMenuItem] = []
        if onEditDebugBreakpoint != nil {
            items.append(.action("Edit Breakpoint…") { [weak self] in self?.onEditDebugBreakpoint?(line) })
        }
        items.append(.action(state.enabled ? "Disable Breakpoint" : "Enable Breakpoint") { [weak self] in
            self?.onSetDebugBreakpointEnabled?(line, !state.enabled)
        })
        items.append(.action("Remove Breakpoint", role: .destructive) { [weak self] in
            self?.onRemoveDebugBreakpoint?(line)
        })
        if onToggleAllDebugBreakpoints != nil {
            items.append(.separator)
            items.append(.action(areBreakpointsMuted ? "Unmute All Breakpoints" : "Mute All Breakpoints") { [weak self] in
                self?.onToggleAllDebugBreakpoints?()
            })
        }
        return items
    }

    private func editorLine(at point: NSPoint) -> Int? {
        guard let textView,
              let scrollView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              layoutManager.numberOfGlyphs > 0 else { return nil }
        let documentY = point.y + scrollView.documentVisibleRect.minY - textView.textContainerOrigin.y
        let glyphIndex = layoutManager.glyphIndex(
            for: NSPoint(x: textView.textContainerInset.width, y: documentY),
            in: textContainer
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let source = textView.string as NSString
        return resolvedVisibleLine(
            forGlyphIndex: glyphIndex,
            layoutManager: layoutManager,
            source: source,
            textView: textView
        )
    }

    @objc private func showGitLineChangeFromMenu() {
        if let contextGitLineChange { onShowGitLineChange?(contextGitLineChange) }
    }

    @objc private func stageGitLineChangeFromMenu() {
        if let contextGitLineChange { onStageGitLineChange?(contextGitLineChange) }
    }

    @objc private func unstageGitLineChangeFromMenu() {
        if let contextGitLineChange { onUnstageGitLineChange?(contextGitLineChange) }
    }

    @objc private func discardGitLineChangeFromMenu() {
        if let contextGitLineChange { onDiscardGitLineChange?(contextGitLineChange) }
    }

    func teardown() {
        foldIndicatorAnimationTimer?.invalidate()
        foldIndicatorAnimationTimer = nil
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
            self.boundsObserver = nil
        }
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        for button in activeBlameButtons.values {
            button.removeFromSuperview()
        }
        activeBlameButtons = [:]
        for button in blameButtonPool {
            button.removeFromSuperview()
        }
        blameButtonPool = []
        blameByLine = [:]
        foldRegions = []
        collapsedFoldIDs = []
        foldVisibilitySnapshot = .empty
        foldIndicatorOpacities = [:]
        implementationMarkers = []
        implementationMarkersByLine = [:]
        runnableMarkers = []
        runnableMarkersByLine = [:]
        debugBreakpointLines = []
        debugBreakpointStatesByLine = [:]
        debugBreakpointMessagesByLine = [:]
        gitLineChangeMarkersByLine = [:]
        contextGitLineChange = nil

        onStandardWidthChange = nil
        onSelectBlame = nil
        onToggleFold = nil
        onRunRunnable = nil
        onDebugRunnable = nil
        onModifyRunnable = nil
        onSelectImplementation = nil
        onToggleDebugBreakpoint = nil
        onEditDebugBreakpoint = nil
        onRemoveDebugBreakpoint = nil
        onSetDebugBreakpointEnabled = nil
        onToggleAllDebugBreakpoints = nil
        onRunToCursor = nil
        onToggleBlame = nil
        onCopyLineReference = nil
        canAddDebugBreakpoint = nil
        onShowGitLineChange = nil
        onStageGitLineChange = nil
        onUnstageGitLineChange = nil
        onDiscardGitLineChange = nil
        textView = nil
        scrollView = nil
    }

    deinit {
        foldIndicatorAnimationTimer?.invalidate()
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
    }
}

@MainActor
final class CodeVisionOverlayController {
    private static let itemSpacing: CGFloat = 4
    private static let buttonHeight: CGFloat = 18

    private weak var textView: NSTextView?
    private var buttons: [NSButton] = []
    private var currentHints: [JavaCodeVisionHint] = []

    init(textView: NSTextView) {
        self.textView = textView
    }

    func clear() {
        currentHints = []
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        textView?.setAccessibilityChildren([])
    }

    func update(
        hints: [JavaCodeVisionHint],
        onUsages: @escaping (JavaCodeVisionHint) -> Void,
        onImplementations: @escaping (JavaCodeVisionHint) -> Void,
        onAuthor: @escaping () -> Void
    ) {
        currentHints = hints
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        guard !hints.isEmpty,
              let textView, let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }
        let source = textView.string as NSString

        for hint in hints {
            let lineStart = characterOffset(forLine: hint.line, in: source)
            let lineRange = source.lineRange(for: NSRange(location: min(lineStart, source.length), length: 0))
            guard lineRange.length > 0 else { continue }
            layoutManager.ensureLayout(forCharacterRange: lineRange)
            var contentEnd = NSMaxRange(lineRange)
            while contentEnd > lineRange.location {
                let character = source.character(at: contentEnd - 1)
                guard character == 10 || character == 13 else { break }
                contentEnd -= 1
            }
            guard contentEnd > lineRange.location else { continue }
            let contentRange = NSRange(
                location: lineRange.location,
                length: contentEnd - lineRange.location
            )
            let contentGlyphRange = layoutManager.glyphRange(
                forCharacterRange: contentRange,
                actualCharacterRange: nil
            )
            guard contentGlyphRange.length > 0,
                  let anchorCharacter = EditorOverlayLayout.codeVisionAnchorCharacterOffset(
                    lineStart: lineRange.location,
                    contentEnd: contentEnd,
                    utf16Column: hint.utf16Column
                  ) else { continue }
            let anchorGlyph = layoutManager.glyphIndexForCharacter(at: anchorCharacter)
            var anchorVisualLineGlyphRange = NSRange()
            let lineRect = layoutManager.lineFragmentRect(
                forGlyphAt: anchorGlyph,
                effectiveRange: &anchorVisualLineGlyphRange
            )
            let anchorContentGlyphRange = NSIntersectionRange(
                contentGlyphRange,
                anchorVisualLineGlyphRange
            )
            guard anchorContentGlyphRange.length > 0 else { continue }
            let contentRect = layoutManager.boundingRect(
                forGlyphRange: anchorContentGlyphRange,
                in: textContainer
            )
            var x = textView.textContainerOrigin.x + contentRect.maxX + 8
            if let foldSummaryMaxX = (textView as? CodeTextView)?
                .collapsedFoldSummaryMaxX(forLine: hint.line) {
                x = max(x, foldSummaryMaxX + Self.itemSpacing)
            }

            var items: [NSButton] = []
            if hint.usageCount > 0 {
                let usageButton = makeButton(
                    title: "\(hint.usageCount) usage\(hint.usageCount == 1 ? "" : "s")",
                    hoverUnderlineStyle: .afterFirstSpace
                ) {
                    onUsages(hint)
                }
                items.append(usageButton)
            }

            if hint.implementationCount > 0 {
                let title = "\(hint.implementationCount) implementation\(hint.implementationCount == 1 ? "" : "s")"
                let implementationButton = makeButton(
                    title: title,
                    hoverUnderlineStyle: .afterFirstSpace
                ) {
                    onImplementations(hint)
                }
                items.append(implementationButton)
            }

            if let authorName = hint.authorName, !authorName.isEmpty {
                let authorButton = makeButton(
                    title: authorName,
                    systemImage: "person",
                    hoverUnderlineStyle: .all
                ) {
                    onAuthor()
                }
                items.append(authorButton)
            }

            guard let alignmentButton = items.first else { continue }
            let widths = items.map(buttonWidth)
            let requiredWidth = widths.reduce(0, +)
                + CGFloat(max(0, items.count - 1)) * Self.itemSpacing
            guard x + requiredWidth <= textView.bounds.maxX - 8 else { continue }
            alignmentButton.frame = NSRect(
                x: 0,
                y: 0,
                width: widths[0],
                height: Self.buttonHeight
            )
            alignmentButton.layoutSubtreeIfNeeded()
            let overlayFont = alignmentButton.font ?? .systemFont(ofSize: 10.5, weight: .medium)
            let y = EditorOverlayLayout.centeredFontOriginY(
                textContainerOriginY: textView.textContainerOrigin.y,
                lineOriginY: lineRect.minY,
                lineHeight: lineRect.height,
                overlayBaselineOffset: alignmentButton.firstBaselineOffsetFromTop,
                overlayAscender: overlayFont.ascender,
                overlayDescender: overlayFont.descender
            )

            var nextX = x
            for (index, item) in items.enumerated() {
                let width = widths[index]
                item.frame = NSRect(x: nextX, y: y, width: width, height: Self.buttonHeight)
                textView.addSubview(item)
                buttons.append(item)
                nextX += width + Self.itemSpacing
            }
        }
        textView.setAccessibilityChildren(buttons)
    }

    private func characterOffset(forLine targetLine: Int, in source: NSString) -> Int {
        if let codeTextView = textView as? CodeTextView {
            return codeTextView.characterOffset(forLine: targetLine, in: source)
        }
        var line = 0
        var offset = 0
        while line < targetLine, offset < source.length {
            offset = NSMaxRange(source.lineRange(for: NSRange(location: offset, length: 0)))
            line += 1
        }
        return offset
    }

    private func makeButton(
        title: String,
        systemImage: String? = nil,
        hoverUnderlineStyle: CodeVisionHoverUnderlineStyle = .none,
        action: @escaping () -> Void
    ) -> NSButton {
        let isDark = textView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let visionColor = CodeEditorPalette(
            isDark: isDark,
            theme: MacIDEATheme.resolvedUITheme(isDark: isDark),
            schemeID: AppThemeRuntime.shared.editorColorSchemeID
        ).unusedCode
        let button = CodeVisionLinkButton(
            title: title,
            systemImage: systemImage,
            hoverUnderlineStyle: hoverUnderlineStyle,
            font: .systemFont(ofSize: 10.5, weight: .medium),
            textColor: visionColor,
            action: action
        )
        button.isBordered = false
        button.font = .systemFont(ofSize: 10.5, weight: .medium)
        button.contentTintColor = visionColor
        button.alignment = .center
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel(title)
        return button
    }

    private func buttonWidth(_ button: NSButton) -> CGFloat {
        button.sizeToFit()
        return ceil(button.frame.width)
    }
}

@MainActor
final class DebugInlineValueOverlayController {
    private weak var textView: NSTextView?
    private var label: NSTextField?
    private(set) var renderedText: String?
    private(set) var renderedFrame: NSRect?

    init(textView: NSTextView) {
        self.textView = textView
    }

    func clear() {
        label?.removeFromSuperview()
        label = nil
        renderedText = nil
        renderedFrame = nil
    }

    func update(line: Int?, values: [EditorInlineDebugValue]) {
        label?.removeFromSuperview()
        label = nil
        renderedText = nil
        renderedFrame = nil
        guard let line,
              !values.isEmpty,
              let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }
        let source = textView.string as NSString
        let lineStart = characterOffset(forLine: line, in: source)
        guard lineStart < source.length else { return }
        let lineRange = source.lineRange(for: NSRange(location: lineStart, length: 0))
        layoutManager.ensureLayout(forCharacterRange: lineRange)
        var contentEnd = NSMaxRange(lineRange)
        while contentEnd > lineRange.location {
            let character = source.character(at: contentEnd - 1)
            guard character == 10 || character == 13 else { break }
            contentEnd -= 1
        }
        guard contentEnd > lineRange.location else { return }
        let lastCharacter = max(lineRange.location, contentEnd - 1)
        let lastGlyph = layoutManager.glyphIndexForCharacter(at: lastCharacter)
        var visualLineGlyphRange = NSRange()
        let lineRect = layoutManager.lineFragmentRect(
            forGlyphAt: lastGlyph,
            effectiveRange: &visualLineGlyphRange
        )
        let contentGlyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(
                location: lineRange.location,
                length: contentEnd - lineRange.location
            ),
            actualCharacterRange: nil
        )
        let visibleContentRange = NSIntersectionRange(contentGlyphRange, visualLineGlyphRange)
        guard visibleContentRange.length > 0 else { return }
        let contentRect = layoutManager.boundingRect(
            forGlyphRange: visibleContentRange,
            in: textContainer
        )
        let text = values.map { "\($0.name) = \($0.value)" }.joined(separator: "   ")
        let label = DebugInlineValueLabel(labelWithString: text)
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = NSColor.secondaryLabelColor.withAlphaComponent(0.82)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.toolTip = text
        label.sizeToFit()
        let originX = textView.textContainerOrigin.x + contentRect.maxX + 12
        let availableWidth = max(0, textView.bounds.width - originX - 12)
        guard availableWidth >= 24 else { return }
        let height = max(16, label.fittingSize.height)
        label.frame = NSRect(
            x: originX,
            y: textView.textContainerOrigin.y + lineRect.midY - height / 2,
            width: min(label.fittingSize.width, availableWidth),
            height: height
        )
        label.isSelectable = false
        label.isEditable = false
        textView.addSubview(label)
        self.label = label
        renderedText = text
        renderedFrame = label.frame
    }

    private func characterOffset(forLine line: Int, in source: NSString) -> Int {
        if let codeTextView = textView as? CodeTextView {
            return codeTextView.characterOffset(forLine: line, in: source)
        }
        var currentLine = 0
        var location = 0
        while currentLine < line, location < source.length {
            location = NSMaxRange(source.lineRange(for: NSRange(location: location, length: 0)))
            currentLine += 1
        }
        return location
    }
}

private final class DebugInlineValueLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class ClosureButton: NSButton {
    var handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(frame: .zero)
        self.title = title
        target = self
        self.action = #selector(invoke)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    @objc private func invoke() {
        handler()
    }
}

@MainActor
private enum CodeVisionHoverUnderlineStyle {
    case none
    case all
    case afterFirstSpace
}

@MainActor
private final class CodeVisionLinkButton: NSButton {
    private let handler: () -> Void
    private let linkTitle: String
    private let systemImageName: String?
    private let hoverUnderlineStyle: CodeVisionHoverUnderlineStyle
    private let linkFont: NSFont
    private let linkColor: NSColor
    private var hoverTrackingArea: NSTrackingArea?

    init(
        title: String,
        systemImage: String?,
        hoverUnderlineStyle: CodeVisionHoverUnderlineStyle,
        font: NSFont,
        textColor: NSColor,
        action: @escaping () -> Void
    ) {
        handler = action
        linkTitle = title
        systemImageName = systemImage
        self.hoverUnderlineStyle = hoverUnderlineStyle
        linkFont = font
        linkColor = textColor
        super.init(frame: .zero)
        attributedTitle = styledTitle(isHovered: false)
        target = self
        self.action = #selector(invoke)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [
                .mouseMoved,
                .mouseEnteredAndExited,
                .activeAlways,
                .inVisibleRect
            ],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        attributedTitle = styledTitle(isHovered: true)
        NSCursor.pointingHand.set()
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        attributedTitle = styledTitle(isHovered: false)
    }

    private func styledTitle(isHovered: Bool) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: linkFont,
            .foregroundColor: linkColor
        ]
        let hasInlineIcon = systemImageName != nil
        if hasInlineIcon {
            // Keep the author label on the same visual baseline as the
            // text-only usage link. NSTextAttachment otherwise lowers the
            // adjacent title when AppKit vertically centers the button.
            attributes[.baselineOffset] = 1
        }
        let result = NSMutableAttributedString()
        if let systemImageName,
           let image = NSImage(
               systemSymbolName: systemImageName,
               accessibilityDescription: nil
           )?.withSymbolConfiguration(
               NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
           ) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: 1, width: 10, height: 10)
            result.append(NSAttributedString(attachment: attachment))
            result.append(NSAttributedString(string: " "))
        }
        if isHovered,
           hoverUnderlineStyle == .afterFirstSpace,
           let separator = linkTitle.firstIndex(of: " ") {
            let prefix = String(linkTitle[..<separator])
            let suffix = String(linkTitle[linkTitle.index(after: separator)...])
            result.append(NSAttributedString(string: prefix, attributes: attributes))
            result.append(NSAttributedString(string: " ", attributes: attributes))
            var underlinedAttributes = attributes
            underlinedAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            underlinedAttributes[.underlineColor] = linkColor
            result.append(NSAttributedString(string: suffix, attributes: underlinedAttributes))
        } else {
            var titleAttributes = attributes
            if isHovered, hoverUnderlineStyle == .all {
                titleAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                titleAttributes[.underlineColor] = linkColor
            }
            result.append(NSAttributedString(string: linkTitle, attributes: titleAttributes))
        }
        return result
    }

    @objc private func invoke() {
        handler()
    }
}

struct HighlightedRangeCache {
    private(set) var ranges: [NSRange] = []

    mutating func insert(_ range: NSRange) {
        guard range.length > 0 else { return }
        var merged = range
        var result: [NSRange] = []
        var didInsert = false

        for existing in ranges {
            if NSMaxRange(existing) < merged.location {
                result.append(existing)
            } else if NSMaxRange(merged) < existing.location {
                if !didInsert {
                    result.append(merged)
                    didInsert = true
                }
                result.append(existing)
            } else {
                merged = NSUnionRange(merged, existing)
            }
        }
        if !didInsert {
            result.append(merged)
        }
        ranges = result
    }

    func uncoveredRanges(in target: NSRange) -> [NSRange] {
        guard target.length > 0 else { return [] }
        let targetEnd = NSMaxRange(target)
        var cursor = target.location
        var uncovered: [NSRange] = []

        for existing in ranges {
            if NSMaxRange(existing) <= cursor { continue }
            if existing.location >= targetEnd { break }
            if existing.location > cursor {
                uncovered.append(NSRange(
                    location: cursor,
                    length: min(existing.location, targetEnd) - cursor
                ))
            }
            cursor = max(cursor, min(NSMaxRange(existing), targetEnd))
            if cursor >= targetEnd { break }
        }
        if cursor < targetEnd {
            uncovered.append(NSRange(location: cursor, length: targetEnd - cursor))
        }
        return uncovered
    }

    mutating func removeAll() {
        ranges.removeAll(keepingCapacity: true)
    }

    mutating func invalidate(_ invalidRange: NSRange) {
        guard invalidRange.length > 0, !ranges.isEmpty else { return }
        let invalidStart = invalidRange.location
        let invalidEnd = NSMaxRange(invalidRange)
        var updated: [NSRange] = []
        updated.reserveCapacity(ranges.count)
        for existing in ranges {
            let existingEnd = NSMaxRange(existing)
            if existingEnd <= invalidStart || existing.location >= invalidEnd {
                updated.append(existing)
                continue
            }
            if existing.location < invalidStart {
                updated.append(NSRange(location: existing.location, length: invalidStart - existing.location))
            }
            if existingEnd > invalidEnd {
                updated.append(NSRange(location: invalidEnd, length: existingEnd - invalidEnd))
            }
        }
        ranges = updated
    }

    /// Keeps cached ranges valid after NSTextStorage applies an edit. Ranges
    /// crossing the edit are discarded; ranges after it are shifted by the
    /// UTF-16 length delta.
    mutating func applyEdit(replacedRange: NSRange, replacementLength: Int) {
        guard replacedRange.location != NSNotFound,
              replacedRange.location >= 0,
              replacedRange.length >= 0,
              replacementLength >= 0 else {
            removeAll()
            return
        }

        let editEnd = NSMaxRange(replacedRange)
        let delta = replacementLength - replacedRange.length
        ranges = ranges.compactMap { range in
            if NSMaxRange(range) > replacedRange.location && range.location < editEnd {
                return nil
            }
            if range.location >= editEnd {
                return NSRange(location: range.location + delta, length: range.length)
            }
            return range
        }
    }
}
