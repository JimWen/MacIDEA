import AppKit
import Foundation

enum JetBrainsThemeImportError: LocalizedError, Equatable {
    case unsupportedFormat
    case invalidXML(String)
    case invalidJSON(String)
    case emptyScheme

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            "Select a JetBrains .icls, .xml, or .theme.json file."
        case .invalidXML(let detail):
            "Could not parse JetBrains color scheme XML: \(detail)"
        case .invalidJSON(let detail):
            "Could not parse JetBrains theme JSON: \(detail)"
        case .emptyScheme:
            "The imported file did not contain any recognized color entries."
        }
    }
}

/// Imports JetBrains `.icls` / `.xml` Editor Color Schemes and `.theme.json` files
/// into MacIDEA's `EditorColorScheme` format without external dependencies.
enum JetBrainsThemeImporter {
    static func importScheme(from url: URL) throws -> EditorColorScheme {
        let data = try Data(contentsOf: url)
        return try importScheme(data: data, fileName: url.lastPathComponent)
    }

    static func importScheme(data: Data, fileName: String) throws -> EditorColorScheme {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".icls") || lower.hasSuffix(".xml") {
            return try parseICLS(data: data, fallbackName: baseName(from: fileName))
        }
        if lower.hasSuffix(".json") {
            return try parseThemeJSON(data: data, fallbackName: baseName(from: fileName))
        }
        // Sniff leading non-whitespace byte for files renamed without extension.
        if let first = String(data: data.prefix(64), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .first {
            if first == "<" {
                return try parseICLS(data: data, fallbackName: baseName(from: fileName))
            }
            if first == "{" {
                return try parseThemeJSON(data: data, fallbackName: baseName(from: fileName))
            }
        }
        throw JetBrainsThemeImportError.unsupportedFormat
    }

    // MARK: - JetBrains `.icls` / `.xml`

    private final class ICLSParserDelegate: NSObject, XMLParserDelegate {
        var schemeName: String?
        var parentScheme: String?
        var colors: [String: String] = [:]
        var attributes: [String: [String: String]] = [:]

        private var inColors = false
        private var inAttributes = false
        private var currentAttributeName: String?
        private var currentAttributeOptions: [String: String] = [:]
        private var inAttributeValue = false

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            switch elementName {
            case "scheme":
                if let name = attributeDict["name"], !name.isEmpty {
                    schemeName = name
                }
                if let parent = attributeDict["parent_scheme"], !parent.isEmpty {
                    parentScheme = parent
                }
            case "colors":
                inColors = true
            case "attributes":
                inAttributes = true
            case "value":
                if currentAttributeName != nil {
                    inAttributeValue = true
                }
            case "option":
                guard let name = attributeDict["name"] else { return }
                let value = attributeDict["value"]
                if inColors, let value, !value.isEmpty {
                    colors[name] = value
                } else if inAttributes {
                    if inAttributeValue, let value, !value.isEmpty {
                        currentAttributeOptions[name] = value
                    } else if currentAttributeName == nil {
                        currentAttributeName = name
                        currentAttributeOptions = [:]
                    }
                }
            default:
                break
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            switch elementName {
            case "colors":
                inColors = false
            case "attributes":
                inAttributes = false
            case "value":
                inAttributeValue = false
            case "option":
                if inAttributes, !inAttributeValue, let attrName = currentAttributeName {
                    if !currentAttributeOptions.isEmpty {
                        attributes[attrName] = currentAttributeOptions
                    }
                    currentAttributeName = nil
                    currentAttributeOptions = [:]
                }
            default:
                break
            }
        }
    }

    private static func parseICLS(data: Data, fallbackName: String) throws -> EditorColorScheme {
        let delegate = ICLSParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "Malformed XML"
            throw JetBrainsThemeImportError.invalidXML(reason)
        }
        guard !delegate.colors.isEmpty || !delegate.attributes.isEmpty else {
            throw JetBrainsThemeImportError.emptyScheme
        }

        let textAttr = delegate.attributes["TEXT"]
        let backgroundHex = normalizedHex(textAttr?["BACKGROUND"])
            ?? normalizedHex(delegate.colors["GUTTER_BACKGROUND"])
        let isDark: Bool
        if let bgHex = backgroundHex, let bgColor = NSColor.fromHex(bgHex) {
            isDark = isColorDark(bgColor)
        } else if let parent = delegate.parentScheme?.lowercased() {
            isDark = parent.contains("darcula") || parent.contains("dark") || parent.contains("contrast")
        } else {
            isDark = true
        }

        let base = isDark ? EditorColorSchemeRegistry.islandsDark : EditorColorSchemeRegistry.islandsLight
        var chrome = base.chrome
        var syntax = base.syntax
        var ansi = base.ansi

        if let bg = normalizedHex(textAttr?["BACKGROUND"]) {
            chrome.background = bg
            chrome.gutterBackground = bg
            ansi.background = bg
        }
        if let fg = normalizedHex(textAttr?["FOREGROUND"]) {
            chrome.text = fg
            syntax.text = SyntaxTokenStyle(fg)
            syntax.variable = SyntaxTokenStyle(fg)
            syntax.punctuation = SyntaxTokenStyle(fg)
            ansi.foreground = fg
        }
        if let gutter = normalizedHex(delegate.colors["GUTTER_BACKGROUND"]) { chrome.gutterBackground = gutter }
        if let caret = normalizedHex(delegate.colors["CARET_COLOR"]) { chrome.caret = caret; ansi.cursor = caret }
        if let caretRow = normalizedHex(delegate.colors["CARET_ROW_COLOR"]) { chrome.currentLine = caretRow }
        if let selBg = normalizedHex(delegate.colors["SELECTION_BACKGROUND"]) {
            chrome.selection = selBg
            ansi.selectionBackground = selBg
        }
        if let selFg = normalizedHex(delegate.colors["SELECTION_FOREGROUND"]) {
            chrome.selectionText = selFg
            ansi.selectionForeground = selFg
        }
        if let lineNum = normalizedHex(delegate.colors["LINE_NUMBERS_COLOR"]) { chrome.lineNumber = lineNum }
        if let guide = normalizedHex(delegate.colors["INDENT_GUIDE"]) { chrome.guide = guide }
        if let activeGuide = normalizedHex(delegate.colors["SELECTED_INDENT_GUIDE"]) { chrome.activeGuide = activeGuide }
        if let added = normalizedHex(delegate.colors["ADDED_LINES_COLOR"]) { chrome.gitAdded = added }
        if let mod = normalizedHex(delegate.colors["MODIFIED_LINES_COLOR"]) { chrome.gitModified = mod }
        if let del = normalizedHex(delegate.colors["DELETED_LINES_COLOR"]) { chrome.gitDeleted = del }

        func tokenStyle(_ keys: [String], fallback: SyntaxTokenStyle) -> SyntaxTokenStyle {
            for key in keys {
                guard let map = delegate.attributes[key],
                      let fg = normalizedHex(map["FOREGROUND"]) else { continue }
                let fontType = Int(map["FONT_TYPE"] ?? "") ?? 0
                let effectType = Int(map["EFFECT_TYPE"] ?? "") ?? 0
                return SyntaxTokenStyle(
                    fg,
                    bold: (fontType & 1) != 0,
                    italic: (fontType & 2) != 0,
                    underlined: effectType == 1,
                    strikethrough: effectType == 3
                )
            }
            return fallback
        }

        syntax.keyword = tokenStyle(["DEFAULT_KEYWORD", "GO_KEYWORD", "RUST_KEYWORD", "PY.KEYWORD"], fallback: syntax.keyword)
        syntax.boolean = syntax.keyword
        syntax.null = syntax.keyword
        syntax.string = tokenStyle(["DEFAULT_STRING", "GO_STRING", "RUST_STRING", "PY.STRING"], fallback: syntax.string)
        syntax.number = tokenStyle(["DEFAULT_NUMBER", "GO_NUMBER", "RUST_NUMBER", "PY.NUMBER"], fallback: syntax.number)
        syntax.comment = tokenStyle(["DEFAULT_LINE_COMMENT", "DEFAULT_BLOCK_COMMENT", "GO_LINE_COMMENT"], fallback: syntax.comment)
        syntax.documentationComment = tokenStyle(["DEFAULT_DOC_COMMENT", "GO_DOC_COMMENT"], fallback: syntax.documentationComment)
        syntax.functionDeclaration = tokenStyle(["DEFAULT_FUNCTION_DECLARATION", "GO_EXPORTED_FUNCTION", "GO_LOCAL_FUNCTION"], fallback: syntax.functionDeclaration)
        syntax.functionCall = tokenStyle(["DEFAULT_FUNCTION_CALL", "GO_EXPORTED_FUNCTION_CALL", "GO_LOCAL_FUNCTION_CALL"], fallback: syntax.functionDeclaration)
        syntax.type = tokenStyle(["DEFAULT_CLASS_NAME", "DEFAULT_INTERFACE_NAME", "GO_TYPE_REFERENCE", "GO_BUILTIN_TYPE_REFERENCE"], fallback: syntax.type)
        syntax.typeParameter = tokenStyle(["TYPE_PARAMETER_NAME_ATTRIBUTES", "GO_TYPE_PARAMETER"], fallback: syntax.type)
        syntax.property = tokenStyle(["DEFAULT_INSTANCE_FIELD", "DEFAULT_STATIC_FIELD", "GO_STRUCT_EXPORTED_MEMBER"], fallback: syntax.property)
        syntax.field = syntax.property
        syntax.constant = tokenStyle(["DEFAULT_CONSTANT", "GO_BUILTIN_CONSTANT", "GO_PACKAGE_EXPORTED_CONSTANT"], fallback: syntax.constant)
        syntax.parameter = tokenStyle(["DEFAULT_PARAMETER", "GO_FUNCTION_PARAMETER"], fallback: syntax.parameter)
        syntax.annotation = tokenStyle(["DEFAULT_METADATA", "ANNOTATION_NAME_ATTRIBUTES", "PY.DECORATOR"], fallback: syntax.annotation)
        syntax.operator = tokenStyle(["DEFAULT_OPERATION_SIGN", "GO_OPERATOR"], fallback: syntax.operator)
        syntax.variable = tokenStyle(["DEFAULT_LOCAL_VARIABLE", "GO_LOCAL_VARIABLE", "DEFAULT_IDENTIFIER"], fallback: syntax.variable)

        let ansiKeys = [
            "CONSOLE_BLACK_OUTPUT", "CONSOLE_RED_OUTPUT", "CONSOLE_GREEN_OUTPUT", "CONSOLE_YELLOW_OUTPUT",
            "CONSOLE_BLUE_OUTPUT", "CONSOLE_MAGENTA_OUTPUT", "CONSOLE_CYAN_OUTPUT", "CONSOLE_GRAY_OUTPUT",
            "CONSOLE_DARKGRAY_OUTPUT", "CONSOLE_RED_BRIGHT_OUTPUT", "CONSOLE_GREEN_BRIGHT_OUTPUT", "CONSOLE_YELLOW_BRIGHT_OUTPUT",
            "CONSOLE_BLUE_BRIGHT_OUTPUT", "CONSOLE_MAGENTA_BRIGHT_OUTPUT", "CONSOLE_CYAN_BRIGHT_OUTPUT", "CONSOLE_WHITE_OUTPUT"
        ]
        var ansiColors = ansi.colors
        for (index, key) in ansiKeys.enumerated() where index < ansiColors.count {
            if let hex = normalizedHex(delegate.attributes[key]?["FOREGROUND"]) {
                ansiColors[index] = hex
            }
        }
        ansi.colors = ansiColors

        let name = (delegate.schemeName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName
        return EditorColorScheme(
            id: makeImportedID(name: name),
            name: name,
            isDark: isDark,
            isBuiltIn: false,
            chrome: chrome,
            syntax: syntax,
            ansi: ansi
        )
    }

    // MARK: - JetBrains `.theme.json`

    private static func parseThemeJSON(data: Data, fallbackName: String) throws -> EditorColorScheme {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw JetBrainsThemeImportError.invalidJSON(error.localizedDescription)
        }
        guard let root = jsonObject as? [String: Any] else {
            throw JetBrainsThemeImportError.invalidJSON("Root object must be a JSON dictionary.")
        }

        let rawName = (root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false ? rawName : nil) ?? fallbackName
        let isDark = (root["dark"] as? Bool) ?? true
        let namedColors = root["colors"] as? [String: String] ?? [:]
        let ui = root["ui"] as? [String: Any] ?? [:]

        func resolveJSONColor(_ raw: Any?) -> String? {
            guard let string = raw as? String else { return nil }
            if let aliased = namedColors[string] {
                return normalizedHex(aliased)
            }
            return normalizedHex(string)
        }

        func uiColor(_ section: String, _ key: String) -> String? {
            if let dict = ui[section] as? [String: Any], let found = resolveJSONColor(dict[key]) {
                return found
            }
            if let wildcard = ui["*"] as? [String: Any], let found = resolveJSONColor(wildcard[key]) {
                return found
            }
            return nil
        }

        guard !namedColors.isEmpty || !ui.isEmpty else {
            throw JetBrainsThemeImportError.emptyScheme
        }

        let base = isDark ? EditorColorSchemeRegistry.islandsDark : EditorColorSchemeRegistry.islandsLight
        var chrome = base.chrome
        var ansi = base.ansi

        if let bg = uiColor("Editor", "background") ?? uiColor("Panel", "background") {
            chrome.background = bg
            chrome.gutterBackground = bg
            ansi.background = bg
        }
        if let fg = uiColor("Editor", "foreground") ?? uiColor("Label", "foreground") {
            chrome.text = fg
            ansi.foreground = fg
        }
        if let sel = uiColor("Tree", "selectionBackground") ?? uiColor("List", "selectionBackground") {
            chrome.selection = sel
            ansi.selectionBackground = sel
        }
        if let focus = uiColor("Component", "focusColor") ?? uiColor("Link", "activeForeground") {
            chrome.link = focus
        }
        if let sep = uiColor("Borders", "color") ?? uiColor("Separator", "separatorColor") {
            chrome.gutterDivider = sep
        }

        var syntax = base.syntax
        syntax.text = SyntaxTokenStyle(chrome.text)
        syntax.variable = SyntaxTokenStyle(chrome.text)

        return EditorColorScheme(
            id: makeImportedID(name: name),
            name: name,
            isDark: isDark,
            isBuiltIn: false,
            chrome: chrome,
            syntax: syntax,
            ansi: ansi
        )
    }

    // MARK: - Helpers

    static func normalizedHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard stripped.count == 6 || stripped.count == 8 || stripped.count == 3 else { return nil }
        let normalized = EditorColorHex.normalize(stripped)
        guard SyntaxHighlightingPalette.hexComponents(for: normalized) != nil else { return nil }
        return normalized
    }

    private static func isColorDark(_ color: NSColor) -> Bool {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let luminance = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return luminance < 0.5
    }

    private static func baseName(from fileName: String) -> String {
        var name = fileName
        for suffix in [".theme.json", ".icls", ".xml", ".json"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
            break
        }
        let cleaned = name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Imported Scheme" : cleaned
    }

    private static func makeImportedID(name: String) -> String {
        let slug = name.lowercased().map { char -> Character in
            (char.isLetter || char.isNumber) ? char : "-"
        }
        let collapsed = String(slug)
            .split(separator: "-")
            .joined(separator: "-")
        return "imported.\(collapsed.isEmpty ? "scheme" : collapsed)"
    }
}
