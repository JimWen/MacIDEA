import AppKit
import Foundation

/// Styled token specification for one syntax highlighting role.
struct SyntaxTokenStyle: Codable, Equatable, Sendable {
    let foreground: String
    var isBold: Bool = false
    var isItalic: Bool = false
    var isUnderlined: Bool = false
    var isStrikethrough: Bool = false

    init(
        _ foreground: String,
        bold: Bool = false,
        italic: Bool = false,
        underlined: Bool = false,
        strikethrough: Bool = false
    ) {
        self.foreground = foreground
        self.isBold = bold
        self.isItalic = italic
        self.isUnderlined = underlined
        self.isStrikethrough = strikethrough
    }
}

/// Complete chrome color set for an Editor Color Scheme.
struct EditorChromeColors: Codable, Equatable, Sendable {
    var background: String
    var gutterBackground: String
    var gutterDivider: String
    var text: String
    var caret: String
    var selection: String
    var selectionText: String
    var currentLine: String
    var executionLine: String
    var bracket: String
    var symbol: String
    var guide: String
    var activeGuide: String
    var unusedCode: String
    var link: String
    var lineNumber: String
    var foldHover: String
    var foldIndicator: String
    var foldIndicatorHover: String
    var blameText: String
    var gitAdded: String
    var gitModified: String
    var gitDeleted: String
    var diffAddedWord: String
    var diffRemovedWord: String
    var diagnosticError: String
    var diagnosticWarning: String
    var diagnosticInfo: String
    var diagnosticHint: String
}

/// Complete syntax token table covering every `SyntaxHighlightingColorRole`.
struct EditorSyntaxTokens: Codable, Equatable, Sendable {
    var text: SyntaxTokenStyle
    var keyword: SyntaxTokenStyle
    var annotation: SyntaxTokenStyle
    var type: SyntaxTokenStyle
    var property: SyntaxTokenStyle
    var boolean: SyntaxTokenStyle
    var constant: SyntaxTokenStyle
    var documentationComment: SyntaxTokenStyle
    var field: SyntaxTokenStyle
    var functionCall: SyntaxTokenStyle
    var functionDeclaration: SyntaxTokenStyle
    var null: SyntaxTokenStyle
    var number: SyntaxTokenStyle
    var `operator`: SyntaxTokenStyle
    var parameter: SyntaxTokenStyle
    var punctuation: SyntaxTokenStyle
    var string: SyntaxTokenStyle
    var comment: SyntaxTokenStyle
    var typeParameter: SyntaxTokenStyle
    var variable: SyntaxTokenStyle

    func style(for role: SyntaxHighlightingColorRole) -> SyntaxTokenStyle {
        switch role {
        case .text: text
        case .keyword: keyword
        case .annotation: annotation
        case .type: type
        case .property: property
        case .boolean: boolean
        case .constant: constant
        case .documentationComment: documentationComment
        case .field: field
        case .functionCall: functionCall
        case .functionDeclaration: functionDeclaration
        case .null: null
        case .number: number
        case .operator: `operator`
        case .parameter: parameter
        case .punctuation: punctuation
        case .string: string
        case .comment: comment
        case .typeParameter: typeParameter
        case .variable: variable
        }
    }
}

/// 16-color ANSI palette shared by Run/Build output consoles and Terminal.
struct ANSIColorPalette: Codable, Equatable, Sendable {
    var foreground: String
    var background: String
    var cursor: String
    var selectionBackground: String
    var selectionForeground: String
    /// Ordered 0..15: standard (0..7) then bright (8..15) ANSI colors.
    var colors: [String]

    func colorHex(ansiIndex: Int) -> String {
        guard !colors.isEmpty else { return foreground }
        return colors[max(0, ansiIndex) % colors.count]
    }
}

/// Decoupled Editor Color Scheme matching GoLand's UI Theme / Color Scheme split.
struct EditorColorScheme: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let name: String
    let isDark: Bool
    let isBuiltIn: Bool
    let chrome: EditorChromeColors
    let syntax: EditorSyntaxTokens
    let ansi: ANSIColorPalette

    /// CSS custom property overrides consumed by `MarkdownPreviewWebView`.
    /// Derives code-block and preview surfaces from the selected scheme whenever
    /// the scheme's polarity differs from the surrounding UI theme so contrast is
    /// always preserved (for example, Solarized Dark paired with Islands Light).
    func markdownCSSVariables(
        uiTheme: AppColorTheme,
        isDarkAppearance: Bool
    ) -> [String: String] {
        let samePolarity = (isDark == isDarkAppearance)
        let pageColor = NSColor.fromHex(chrome.background)
            ?? MacIDEATheme.nsColor(.editor, theme: uiTheme, isDark: isDark)
        let pageHex = EditorColorHex.hexString(from: pageColor)
        let textHex = EditorColorHex.hexString(
            from: NSColor.fromHex(chrome.text)
                ?? MacIDEATheme.nsColor(.primaryText, theme: uiTheme, isDark: isDark)
        )
        let accentHex = EditorColorHex.hexString(
            from: NSColor.fromHex(chrome.link)
                ?? MacIDEATheme.nsColor(.accent, theme: uiTheme, isDark: isDark)
        )

        let surfaceColor: NSColor
        let codeHeaderColor: NSColor
        let mutedColor: NSColor
        let borderColor: NSColor
        let subtleBorderColor: NSColor

        if samePolarity {
            surfaceColor = MacIDEATheme.nsColor(.raised, theme: uiTheme, isDark: isDarkAppearance)
            codeHeaderColor = MacIDEATheme.nsColor(.titlebar, theme: uiTheme, isDark: isDarkAppearance)
            mutedColor = MacIDEATheme.nsColor(.secondaryText, theme: uiTheme, isDark: isDarkAppearance)
            borderColor = MacIDEATheme.nsColor(.panelBorder, theme: uiTheme, isDark: isDarkAppearance)
            subtleBorderColor = MacIDEATheme.nsColor(.divider, theme: uiTheme, isDark: isDarkAppearance)
        } else {
            let tintTarget: NSColor = isDark ? .white : .black
            let fallbackSurface = pageColor.blended(withFraction: isDark ? 0.06 : 0.04, of: tintTarget) ?? pageColor
            let fallbackHeader = pageColor.blended(withFraction: isDark ? 0.11 : 0.07, of: tintTarget) ?? fallbackSurface
            let currentLineColor = NSColor.fromHex(chrome.currentLine)
            surfaceColor = (currentLineColor?.alphaComponent ?? 0) >= 0.9 ? (currentLineColor ?? fallbackSurface) : fallbackSurface
            let gutterColor = NSColor.fromHex(chrome.gutterBackground)
            codeHeaderColor = (gutterColor != nil && gutterColor != pageColor) ? gutterColor! : fallbackHeader
            mutedColor = NSColor.fromHex(chrome.unusedCode)
                ?? MacIDEATheme.nsColor(.secondaryText, theme: uiTheme, isDark: isDark)
            borderColor = NSColor.fromHex(chrome.gutterDivider)
                ?? MacIDEATheme.nsColor(.panelBorder, theme: uiTheme, isDark: isDark)
            subtleBorderColor = borderColor
        }

        let surfaceHex = EditorColorHex.hexString(from: surfaceColor)
        let codeHeaderHex = EditorColorHex.hexString(from: codeHeaderColor)
        let mutedHex = EditorColorHex.hexString(from: mutedColor)
        let borderHex = EditorColorHex.hexString(from: borderColor)
        let subtleBorderHex = EditorColorHex.hexString(from: subtleBorderColor)

        return [
            "--page": pageHex,
            "--surface": surfaceHex,
            "--text": textHex,
            "--muted": mutedHex,
            "--border": borderHex,
            "--border-subtle": subtleBorderHex,
            "--accent": accentHex,
            "--code": syntax.text.foreground,
            "--code-bg": surfaceHex,
            "--code-header": codeHeaderHex,
            "--syn-comment": syntax.comment.foreground,
            "--syn-keyword": syntax.keyword.foreground,
            "--syn-storage": syntax.keyword.foreground,
            "--syn-string": syntax.string.foreground,
            "--syn-constant": syntax.constant.foreground,
            "--syn-number": syntax.number.foreground,
            "--syn-function": syntax.functionDeclaration.foreground,
            "--syn-type": syntax.type.foreground,
            "--syn-variable": syntax.variable.foreground,
            "--syn-tag": syntax.annotation.foreground,
            "--syn-attr": syntax.property.foreground,
            "--syn-operator": syntax.operator.foreground,
            "--syn-inserted": chrome.gitAdded,
            "--syn-deleted": chrome.gitDeleted
        ]
    }
}

/// Hex parsing & formatting helpers used by themes, color schemes, and importers.
enum EditorColorHex {
    static func nsColor(_ hex: String) -> NSColor? {
        guard let components = SyntaxHighlightingPalette.hexComponents(for: normalize(hex)) else {
            return nil
        }
        return NSColor(
            srgbRed: components.red,
            green: components.green,
            blue: components.blue,
            alpha: components.alpha
        )
    }

    static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        if stripped.count == 3 {
            let expanded = stripped.map { "\($0)\($0)" }.joined()
            return "#\(expanded.uppercased())"
        }
        return "#\(stripped.uppercased())"
    }

    static func hexString(from color: NSColor) -> String {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let r = Int((min(max(srgb.redComponent, 0), 1) * 255).rounded())
        let g = Int((min(max(srgb.greenComponent, 0), 1) * 255).rounded())
        let b = Int((min(max(srgb.blueComponent, 0), 1) * 255).rounded())
        let a = Int((min(max(srgb.alphaComponent, 0), 1) * 255).rounded())
        if a < 255 {
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

extension NSColor {
    static func fromHex(_ hex: String) -> NSColor? {
        EditorColorHex.nsColor(hex)
    }
}

/// Choice item for pickers and quick-switch menus (`Follow UI Theme` + all schemes).
struct EditorColorSchemeOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let isDark: Bool?
    let isImported: Bool
}

/// Central catalog of curated GoLand/JetBrains/developer editor color schemes.
enum EditorColorSchemeRegistry {
    static let followUIThemeID = "follow-ui"

    static let islandsDark = makeScheme(
        id: "islands-dark",
        name: "Islands Dark (GoLand)",
        isDark: true,
        bg: "#191A1C", gutter: "#191A1C", divider: "#2B2D30",
        text: "#BCBEC4", caret: "#CED0D6", selection: "#214283", selectionText: "#FFFFFF",
        currentLine: "#26282E", executionLine: "#2D4F8E99", bracket: "#3B514D", symbol: "#344134",
        guide: "#2B2D30", activeGuide: "#4E5157", unused: "#7A7E85", link: "#548AF7", lineNum: "#4B5059",
        gitAdded: "#549159", gitMod: "#375FAD", gitDel: "#F75464",
        keyword: "#CF8E6D", annotation: "#B3AE60", type: "#4EC9B0", property: "#C77DBB",
        constant: "#C77DBB", fnDecl: "#56A8F5", fnCall: "#56A8F5", number: "#2AACB8",
        op: "#9AA7B0", param: "#BCBEC4", string: "#6AAB73", comment: "#7A7E85", docComment: "#5F826B",
        ansi: [
            "#4E5157", "#F75464", "#6AAB73", "#E0BB65", "#56A8F5", "#C77DBB", "#2AACB8", "#BCBEC4",
            "#7A7E85", "#FF7884", "#84C78D", "#F2D180", "#7EC2FF", "#DF9BE0", "#56D4DF", "#FFFFFF"
        ]
    )

    static let islandsLight = makeScheme(
        id: "islands-light",
        name: "Islands Light (GoLand)",
        isDark: false,
        bg: "#FFFFFF", gutter: "#FFFFFF", divider: "#EBECF0",
        text: "#080808", caret: "#080808", selection: "#A6D2FF", selectionText: "#080808",
        currentLine: "#F5F8FE", executionLine: "#CBE0FF99", bracket: "#93D9D988", symbol: "#D4E2FF88",
        guide: "#EBECF0", activeGuide: "#B4B8BF", unused: "#8C8C8C", link: "#006DCC", lineNum: "#AEB3C2",
        gitAdded: "#2B8A3E", gitMod: "#2D6FE8", gitDel: "#D6333F",
        keyword: "#0033B3", annotation: "#9E880D", type: "#007E8A", property: "#871094",
        constant: "#871094", fnDecl: "#00627A", fnCall: "#00627A", number: "#1750EB",
        op: "#3D4450", param: "#080808", string: "#067D17", comment: "#8C8C8C", docComment: "#5A7E5E",
        ansi: [
            "#080808", "#D6333F", "#067D17", "#9E6C00", "#0033B3", "#871094", "#00627A", "#6C707E",
            "#5A5D6B", "#F04754", "#1D9B32", "#C48A00", "#1E66F5", "#AE3EC9", "#008B9A", "#C9CCD6"
        ]
    )

    static let darcula = makeScheme(
        id: "darcula",
        name: "Darcula (Classic)",
        isDark: true,
        bg: "#2B2B2B", gutter: "#313335", divider: "#3C3F41",
        text: "#A9B7C6", caret: "#BBBBBB", selection: "#214283", selectionText: "#FFFFFF",
        currentLine: "#323232", executionLine: "#2D4F8E99", bracket: "#3B514D", symbol: "#344134",
        guide: "#373737", activeGuide: "#555555", unused: "#72737A", link: "#589DF6", lineNum: "#606366",
        gitAdded: "#629755", gitMod: "#6897BB", gitDel: "#CC666E",
        keyword: "#CC7832", annotation: "#BBB529", type: "#A9B7C6", property: "#9876AA",
        constant: "#9876AA", fnDecl: "#FFC66D", fnCall: "#FFC66D", number: "#6897BB",
        op: "#A9B7C6", param: "#A9B7C6", string: "#6A8759", comment: "#808080", docComment: "#629755",
        ansi: [
            "#555555", "#FF6B68", "#A8C023", "#D6BF55", "#5394EC", "#AE8ABE", "#299999", "#BBBBBB",
            "#787878", "#FF8785", "#B8D033", "#E8D36B", "#6EB0FF", "#C6A4D6", "#45B8B8", "#FFFFFF"
        ]
    )

    static let intellijLight = makeScheme(
        id: "intellij-light",
        name: "IntelliJ Light",
        isDark: false,
        bg: "#FFFFFF", gutter: "#F2F2F2", divider: "#D9D9D9",
        text: "#000000", caret: "#000000", selection: "#A6D2FF", selectionText: "#000000",
        currentLine: "#FCFAED", executionLine: "#D2E4FF99", bracket: "#99CCBB88", symbol: "#D7E8FF88",
        guide: "#E6E6E6", activeGuide: "#B8B8B8", unused: "#808080", link: "#006DCC", lineNum: "#999999",
        gitAdded: "#008000", gitMod: "#1658B3", gitDel: "#C81E1E",
        keyword: "#000080", annotation: "#808000", type: "#00627A", property: "#660E7A",
        constant: "#660E7A", fnDecl: "#00627A", fnCall: "#00627A", number: "#0000FF",
        op: "#333333", param: "#000000", string: "#008000", comment: "#808080", docComment: "#629755",
        ansi: [
            "#000000", "#CD3131", "#008000", "#949800", "#0451A5", "#BC05BC", "#0598BC", "#555555",
            "#666666", "#E5484D", "#14CE14", "#B5BA00", "#3B8EEA", "#D670D6", "#29B8DB", "#A5A5A5"
        ]
    )

    static let highContrast = makeScheme(
        id: "high-contrast",
        name: "High Contrast",
        isDark: true,
        bg: "#000000", gutter: "#000000", divider: "#666666",
        text: "#FFFFFF", caret: "#FFFFFF", selection: "#1B5E8A", selectionText: "#FFFFFF",
        currentLine: "#161B22", executionLine: "#1B5E8ACC", bracket: "#4D8A3F", symbol: "#2A4E6E",
        guide: "#4D4D4D", activeGuide: "#999999", unused: "#A6A6A6", link: "#1AEBFF", lineNum: "#B3B3B3",
        gitAdded: "#54B33E", gitMod: "#33CCFF", gitDel: "#FF6B6B",
        keyword: "#ED864A", annotation: "#E9F567", type: "#37CCCC", property: "#FF96FF",
        constant: "#FF96FF", fnDecl: "#FFD566", fnCall: "#FFD566", number: "#33CCFF",
        op: "#FFFFFF", param: "#FFFFFF", string: "#54B33E", comment: "#7CA668", docComment: "#7CA668",
        keywordBold: true,
        ansi: [
            "#666666", "#FF6B6B", "#54B33E", "#FFD566", "#33CCFF", "#FF96FF", "#37CCCC", "#FFFFFF",
            "#999999", "#FF8E8E", "#7CE063", "#FFE58F", "#70DDFF", "#FFB8FF", "#70ECEC", "#FFFFFF"
        ]
    )

    static let macideaDark = makeScheme(
        id: "macidea-dark",
        name: "MacIDEA Dark",
        isDark: true,
        bg: "#1C1D1F", gutter: "#1C1D1F", divider: "#34363B",
        text: "#DFE1E5", caret: "#DFE1E5", selection: "#4F94FA6B", selectionText: "#DFE1E5",
        currentLine: "#FFFFFF09", executionLine: "#2E6EC7B8", bracket: "#B8B8B838", symbol: "#ADADAD24",
        guide: "#FFFFFF16", activeGuide: "#FFFFFF3D", unused: "#7A7A7A", link: "#4F94FA", lineNum: "#575757",
        gitAdded: "#4FC773", gitMod: "#4FA3F5", gitDel: "#F0575E",
        keyword: "#CF8E6D", annotation: "#B3AE60", type: "#4EC9B0", property: "#C77DBB",
        constant: "#C77DBB", fnDecl: "#56A8F5", fnCall: "#56A8F5", number: "#2AACB8",
        op: "#9AA7B0", param: "#BCBEC4", string: "#6AAB73", comment: "#7A7E85", docComment: "#7A7E85",
        ansi: [
            "#545862", "#EB5454", "#47B863", "#E8A133", "#4F94FA", "#CC7AC4", "#2AACB8", "#DFE1E5",
            "#7A7E85", "#FF7878", "#6BD184", "#F5BC5E", "#7CB2FF", "#E29BDD", "#55D3DE", "#FFFFFF"
        ]
    )

    static let macideaLight = makeScheme(
        id: "macidea-light",
        name: "MacIDEA Light",
        isDark: false,
        bg: "#FFFFFF", gutter: "#FFFFFF", divider: "#C7C9CF",
        text: "#1F2328", caret: "#1F2329", selection: "#3574F03D", selectionText: "#1F2329",
        currentLine: "#00000009", executionLine: "#3885E83D", bracket: "#2E6EC930", symbol: "#2E6EC91C",
        guide: "#E6E8EB", activeGuide: "#AEB4BE", unused: "#7A7D85", link: "#3574F0", lineNum: "#6E737D",
        gitAdded: "#269E4F", gitMod: "#297ADB", gitDel: "#D13840",
        keyword: "#B83280", annotation: "#A15C00", type: "#4169A8", property: "#075E9E",
        constant: "#075E9E", fnDecl: "#4169A8", fnCall: "#4169A8", number: "#A15C00",
        op: "#1F2328", param: "#1F2328", string: "#287D3C", comment: "#68717D", docComment: "#68717D",
        ansi: [
            "#1F2328", "#C72D2D", "#1B8B3C", "#B06809", "#3574F0", "#8C2EA3", "#075E9E", "#5F6570",
            "#68717D", "#E04545", "#28A34E", "#CC7E14", "#548AF7", "#AD4DC4", "#0C7AC7", "#A3AAB5"
        ]
    )

    static let solarizedDark = makeScheme(
        id: "solarized-dark",
        name: "Solarized Dark",
        isDark: true,
        bg: "#002B36", gutter: "#073642", divider: "#094352",
        text: "#839496", caret: "#93A1A1", selection: "#073642", selectionText: "#EEE8D5",
        currentLine: "#073642", executionLine: "#268BD255", bracket: "#2AA19855", symbol: "#073642CC",
        guide: "#094352", activeGuide: "#586E75", unused: "#586E75", link: "#268BD2", lineNum: "#586E75",
        gitAdded: "#859900", gitMod: "#268BD2", gitDel: "#DC322F",
        keyword: "#859900", annotation: "#CB4B16", type: "#B58900", property: "#268BD2",
        constant: "#2AA198", fnDecl: "#268BD2", fnCall: "#268BD2", number: "#D33682",
        op: "#93A1A1", param: "#839496", string: "#2AA198", comment: "#586E75", docComment: "#657B83",
        ansi: [
            "#073642", "#DC322F", "#859900", "#B58900", "#268BD2", "#D33682", "#2AA198", "#EEE8D5",
            "#586E75", "#CB4B16", "#586E75", "#657B83", "#839496", "#6C71C4", "#93A1A1", "#FDF6E3"
        ]
    )

    static let solarizedLight = makeScheme(
        id: "solarized-light",
        name: "Solarized Light",
        isDark: false,
        bg: "#FDF6E3", gutter: "#EEE8D5", divider: "#DDD6C1",
        text: "#657B83", caret: "#586E75", selection: "#EEE8D5", selectionText: "#073642",
        currentLine: "#EEE8D5", executionLine: "#268BD233", bracket: "#2AA19844", symbol: "#EEE8D5CC",
        guide: "#E5DEC9", activeGuide: "#93A1A1", unused: "#93A1A1", link: "#268BD2", lineNum: "#93A1A1",
        gitAdded: "#859900", gitMod: "#268BD2", gitDel: "#DC322F",
        keyword: "#859900", annotation: "#CB4B16", type: "#B58900", property: "#268BD2",
        constant: "#2AA198", fnDecl: "#268BD2", fnCall: "#268BD2", number: "#D33682",
        op: "#586E75", param: "#657B83", string: "#2AA198", comment: "#93A1A1", docComment: "#839496",
        ansi: [
            "#073642", "#DC322F", "#859900", "#B58900", "#268BD2", "#D33682", "#2AA198", "#657B83",
            "#002B36", "#CB4B16", "#586E75", "#657B83", "#839496", "#6C71C4", "#93A1A1", "#EEE8D5"
        ]
    )

    static let oneDark = makeScheme(
        id: "one-dark",
        name: "One Dark",
        isDark: true,
        bg: "#282C34", gutter: "#282C34", divider: "#353B45",
        text: "#ABB2BF", caret: "#528BFF", selection: "#3E4451", selectionText: "#FFFFFF",
        currentLine: "#2C313C", executionLine: "#3B599877", bracket: "#528BFF44", symbol: "#3E4451AA",
        guide: "#3B4048", activeGuide: "#636D83", unused: "#5C6370", link: "#61AFEF", lineNum: "#4B5263",
        gitAdded: "#98C379", gitMod: "#61AFEF", gitDel: "#E06C75",
        keyword: "#C678DD", annotation: "#E5C07B", type: "#E5C07B", property: "#E06C75",
        constant: "#D19A66", fnDecl: "#61AFEF", fnCall: "#61AFEF", number: "#D19A66",
        op: "#56B6C2", param: "#D19A66", string: "#98C379", comment: "#5C6370", docComment: "#7F848E",
        ansi: [
            "#4B5263", "#E06C75", "#98C379", "#E5C07B", "#61AFEF", "#C678DD", "#56B6C2", "#ABB2BF",
            "#5C6370", "#F0808A", "#B5E095", "#F2D194", "#82C3FF", "#DC97F0", "#76D1DC", "#FFFFFF"
        ]
    )

    static let tokyoNight = makeScheme(
        id: "tokyo-night",
        name: "Tokyo Night",
        isDark: true,
        bg: "#1A1B26", gutter: "#1A1B26", divider: "#292E42",
        text: "#C0CAF5", caret: "#C0CAF5", selection: "#283457", selectionText: "#FFFFFF",
        currentLine: "#24283B", executionLine: "#364A82AA", bracket: "#3D59A177", symbol: "#292E42CC",
        guide: "#292E42", activeGuide: "#565F89", unused: "#565F89", link: "#7AA2F7", lineNum: "#3B4261",
        gitAdded: "#9ECE6A", gitMod: "#7AA2F7", gitDel: "#F7768E",
        keyword: "#BB9AF7", annotation: "#E0AF68", type: "#2AC3DE", property: "#73DACA",
        constant: "#FF9E64", fnDecl: "#7AA2F7", fnCall: "#7AA2F7", number: "#FF9E64",
        op: "#89DDFF", param: "#E0AF68", string: "#9ECE6A", comment: "#565F89", docComment: "#6B75A3",
        ansi: [
            "#414868", "#F7768E", "#9ECE6A", "#E0AF68", "#7AA2F7", "#BB9AF7", "#7DCFFF", "#C0CAF5",
            "#565F89", "#FF8FA3", "#B9E388", "#F0C585", "#99BAFF", "#D0B5FF", "#A1E0FF", "#FFFFFF"
        ]
    )

    static let catppuccinMocha = makeScheme(
        id: "catppuccin-mocha",
        name: "Catppuccin Mocha",
        isDark: true,
        bg: "#1E1E2E", gutter: "#1E1E2E", divider: "#313244",
        text: "#CDD6F4", caret: "#F5E0DC", selection: "#45475A", selectionText: "#CDD6F4",
        currentLine: "#26263A", executionLine: "#45475ACC", bracket: "#89B4FA44", symbol: "#313244CC",
        guide: "#313244", activeGuide: "#585B70", unused: "#6C7086", link: "#89B4FA", lineNum: "#585B70",
        gitAdded: "#A6E3A1", gitMod: "#89B4FA", gitDel: "#F38BA8",
        keyword: "#CBA6F7", annotation: "#F9E2AF", type: "#F9E2AF", property: "#89DCEB",
        constant: "#FAB387", fnDecl: "#89B4FA", fnCall: "#89B4FA", number: "#FAB387",
        op: "#89DCEB", param: "#EBA0AC", string: "#A6E3A1", comment: "#6C7086", docComment: "#7F849C",
        ansi: [
            "#45475A", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#BAC2DE",
            "#585B70", "#F6A5BC", "#C0F0BC", "#FBECC7", "#A9C9FC", "#F9D6F0", "#B0EDE3", "#CDD6F4"
        ]
    )

    static let catppuccinLatte = makeScheme(
        id: "catppuccin-latte",
        name: "Catppuccin Latte",
        isDark: false,
        bg: "#EFF1F5", gutter: "#E6E9EF", divider: "#CCD0DA",
        text: "#4C4F69", caret: "#DC8A78", selection: "#CCD0DA", selectionText: "#4C4F69",
        currentLine: "#E6E9EF", executionLine: "#1E66F533", bracket: "#1E66F533", symbol: "#DCE0E8",
        guide: "#DCE0E8", activeGuide: "#9CA0B0", unused: "#8C8FA1", link: "#1E66F5", lineNum: "#8C8FA1",
        gitAdded: "#40A02B", gitMod: "#1E66F5", gitDel: "#D20F39",
        keyword: "#8839EF", annotation: "#DF8E1D", type: "#DF8E1D", property: "#179299",
        constant: "#FE640B", fnDecl: "#1E66F5", fnCall: "#1E66F5", number: "#FE640B",
        op: "#04A5E5", param: "#E64553", string: "#40A02B", comment: "#8C8FA1", docComment: "#7C7F93",
        ansi: [
            "#5C5F77", "#D20F39", "#40A02B", "#DF8E1D", "#1E66F5", "#EA76CB", "#179299", "#6C6F85",
            "#6C6F85", "#E64553", "#56B842", "#F0A43A", "#3F82FF", "#F299DC", "#2BB0B8", "#BCC0CC"
        ]
    )

    static let nord = makeScheme(
        id: "nord",
        name: "Nord",
        isDark: true,
        bg: "#2E3440", gutter: "#2E3440", divider: "#3B4252",
        text: "#D8DEE9", caret: "#D8DEE9", selection: "#434C5E", selectionText: "#ECEFF4",
        currentLine: "#3B4252", executionLine: "#5E81AC88", bracket: "#88C0D044", symbol: "#434C5EAA",
        guide: "#3B4252", activeGuide: "#4C566A", unused: "#616E88", link: "#88C0D0", lineNum: "#4C566A",
        gitAdded: "#A3BE8C", gitMod: "#81A1C1", gitDel: "#BF616A",
        keyword: "#81A1C1", annotation: "#EBCB8B", type: "#8FBCBB", property: "#88C0D0",
        constant: "#B48EAD", fnDecl: "#88C0D0", fnCall: "#88C0D0", number: "#B48EAD",
        op: "#81A1C1", param: "#D8DEE9", string: "#A3BE8C", comment: "#616E88", docComment: "#7B88A1",
        ansi: [
            "#3B4252", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#88C0D0", "#E5E9F0",
            "#4C566A", "#D07780", "#B7D1A2", "#F5DBA6", "#9AB7D4", "#C9A5C2", "#9FD3E2", "#ECEFF4"
        ]
    )

    static let builtInSchemes: [EditorColorScheme] = [
        islandsDark,
        islandsLight,
        darcula,
        intellijLight,
        highContrast,
        macideaDark,
        macideaLight,
        solarizedDark,
        solarizedLight,
        oneDark,
        tokyoNight,
        catppuccinMocha,
        catppuccinLatte,
        nord
    ]

    static func allSchemes(including imported: [EditorColorScheme]) -> [EditorColorScheme] {
        builtInSchemes + imported
    }

    static func options(including imported: [EditorColorScheme]) -> [EditorColorSchemeOption] {
        var result: [EditorColorSchemeOption] = [
            EditorColorSchemeOption(
                id: followUIThemeID,
                title: "Follow UI Theme",
                isDark: nil,
                isImported: false
            )
        ]
        result.append(contentsOf: builtInSchemes.map {
            EditorColorSchemeOption(id: $0.id, title: $0.name, isDark: $0.isDark, isImported: false)
        })
        result.append(contentsOf: imported.map {
            EditorColorSchemeOption(id: $0.id, title: $0.name, isDark: $0.isDark, isImported: true)
        })
        return result
    }

    static func pairedScheme(for theme: AppColorTheme, isDark: Bool) -> EditorColorScheme {
        switch theme {
        case .macidea:
            return isDark ? macideaDark : macideaLight
        case .islandsDark, .islandsLight:
            return isDark ? islandsDark : islandsLight
        case .darcula, .intellijLight:
            return isDark ? darcula : intellijLight
        case .highContrast:
            return highContrast
        case .codex:
            return isDark ? islandsDark : islandsLight
        case .linear:
            return isDark ? tokyoNight : islandsLight
        }
    }

    static func resolve(
        schemeID: String,
        uiTheme: AppColorTheme,
        isDark: Bool,
        imported: [EditorColorScheme]
    ) -> EditorColorScheme {
        if schemeID == followUIThemeID {
            return pairedScheme(for: uiTheme, isDark: isDark)
        }
        if let found = builtInSchemes.first(where: { $0.id == schemeID }) {
            return found
        }
        if let found = imported.first(where: { $0.id == schemeID }) {
            return found
        }
        return pairedScheme(for: uiTheme, isDark: isDark)
    }

    private static func makeScheme(
        id: String,
        name: String,
        isDark: Bool,
        bg: String,
        gutter: String,
        divider: String,
        text: String,
        caret: String,
        selection: String,
        selectionText: String,
        currentLine: String,
        executionLine: String,
        bracket: String,
        symbol: String,
        guide: String,
        activeGuide: String,
        unused: String,
        link: String,
        lineNum: String,
        gitAdded: String,
        gitMod: String,
        gitDel: String,
        keyword: String,
        annotation: String,
        type: String,
        property: String,
        constant: String,
        fnDecl: String,
        fnCall: String,
        number: String,
        op: String,
        param: String,
        string: String,
        comment: String,
        docComment: String,
        keywordBold: Bool = false,
        ansi: [String]
    ) -> EditorColorScheme {
        EditorColorScheme(
            id: id,
            name: name,
            isDark: isDark,
            isBuiltIn: true,
            chrome: EditorChromeColors(
                background: bg,
                gutterBackground: gutter,
                gutterDivider: divider,
                text: text,
                caret: caret,
                selection: selection,
                selectionText: selectionText,
                currentLine: currentLine,
                executionLine: executionLine,
                bracket: bracket,
                symbol: symbol,
                guide: guide,
                activeGuide: activeGuide,
                unusedCode: unused,
                link: link,
                lineNumber: lineNum,
                foldHover: isDark ? "#FFFFFF12" : "#00000012",
                foldIndicator: isDark ? "#9E9E9E75" : "#474D5794",
                foldIndicatorHover: isDark ? "#DBDBDBF5" : "#1F232BE6",
                blameText: unused,
                gitAdded: gitAdded,
                gitModified: gitMod,
                gitDeleted: gitDel,
                diffAddedWord: isDark ? "#2EA04358" : "#28A74542",
                diffRemovedWord: isDark ? "#F851495E" : "#D73A4945",
                diagnosticError: gitDel,
                diagnosticWarning: annotation,
                diagnosticInfo: link,
                diagnosticHint: unused
            ),
            syntax: EditorSyntaxTokens(
                text: SyntaxTokenStyle(text),
                keyword: SyntaxTokenStyle(keyword, bold: keywordBold),
                annotation: SyntaxTokenStyle(annotation),
                type: SyntaxTokenStyle(type),
                property: SyntaxTokenStyle(property),
                boolean: SyntaxTokenStyle(keyword, bold: keywordBold),
                constant: SyntaxTokenStyle(constant),
                documentationComment: SyntaxTokenStyle(docComment, italic: true),
                field: SyntaxTokenStyle(property),
                functionCall: SyntaxTokenStyle(fnCall),
                functionDeclaration: SyntaxTokenStyle(fnDecl),
                null: SyntaxTokenStyle(keyword, bold: keywordBold),
                number: SyntaxTokenStyle(number),
                operator: SyntaxTokenStyle(op),
                parameter: SyntaxTokenStyle(param),
                punctuation: SyntaxTokenStyle(text),
                string: SyntaxTokenStyle(string),
                comment: SyntaxTokenStyle(comment, italic: true),
                typeParameter: SyntaxTokenStyle(type),
                variable: SyntaxTokenStyle(text)
            ),
            ansi: ANSIColorPalette(
                foreground: text,
                background: bg,
                cursor: caret,
                selectionBackground: selection,
                selectionForeground: selectionText,
                colors: ansi
            )
        )
    }
}
