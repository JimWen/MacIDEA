import AppKit
import Foundation
import Testing
@testable import MacIDEA

@MainActor
@Suite("GoLand decoupled UI themes and editor color schemes")
struct ThemeAndColorSchemeTests {
    @Test
    func allGoLandUIThemesExposeExpectedHierarchyAndIslandsChrome() {
        #expect(AppColorTheme.islandsDark.usesIslandsChrome)
        #expect(AppColorTheme.islandsLight.usesIslandsChrome)
        #expect(!AppColorTheme.darcula.usesIslandsChrome)
        #expect(!AppColorTheme.intellijLight.usesIslandsChrome)
        #expect(!AppColorTheme.highContrast.usesIslandsChrome)
        #expect(!AppColorTheme.macidea.usesIslandsChrome)

        #expect(AppColorTheme.islandsDark.preferredPolarity == .dark)
        #expect(AppColorTheme.darcula.preferredPolarity == .dark)
        #expect(AppColorTheme.highContrast.preferredPolarity == .dark)
        #expect(AppColorTheme.islandsLight.preferredPolarity == .light)
        #expect(AppColorTheme.intellijLight.preferredPolarity == .light)
        #expect(AppColorTheme.macidea.preferredPolarity == nil)

        let islandsDarkWindow = rgbHex(MacIDEATheme.nsColor(.window, theme: .islandsDark, isDark: true))
        let islandsDarkEditor = rgbHex(MacIDEATheme.nsColor(.editor, theme: .islandsDark, isDark: true))
        #expect(islandsDarkWindow == 0x26282c)
        #expect(islandsDarkEditor == 0x191a1c)

        let islandsLightWindow = rgbHex(MacIDEATheme.nsColor(.window, theme: .islandsLight, isDark: false))
        let islandsLightEditor = rgbHex(MacIDEATheme.nsColor(.editor, theme: .islandsLight, isDark: false))
        #expect(islandsLightWindow == 0xebecf0)
        #expect(islandsLightEditor == 0xffffff)

        let darculaEditor = rgbHex(MacIDEATheme.nsColor(.editor, theme: .darcula, isDark: true))
        #expect(darculaEditor == 0x2b2b2b)

        let hcEditor = rgbHex(MacIDEATheme.nsColor(.editor, theme: .highContrast, isDark: true))
        let hcAccent = rgbHex(MacIDEATheme.nsColor(.accent, theme: .highContrast, isDark: true))
        #expect(hcEditor == 0x000000)
        #expect(hcAccent == 0x1aebff)
    }

    @Test
    func decoupledUIThemeAndEditorColorSchemePersistAndSyncWithOS() {
        let store = ThemeTestKeyValueStore()
        let settings = AppSettings(store: store)
        defer { settings.restoreDefaults() }

        #expect(settings.editorColorSchemeID == EditorColorSchemeRegistry.followUIThemeID)
        #expect(!settings.syncThemeWithOS)

        // Pair Islands Light UI with Solarized Dark Editor Color Scheme (GoLand-style decoupling).
        settings.selectUITheme(.islandsLight)
        #expect(settings.colorTheme == .islandsLight)
        #expect(settings.themePreference == .light)

        settings.editorColorSchemeID = EditorColorSchemeRegistry.solarizedDark.id
        let resolvedLightUI = settings.resolvedEditorColorScheme(isDark: false)
        #expect(resolvedLightUI.id == "solarized-dark")
        #expect(resolvedLightUI.isDark)

        // Sync with OS dynamically maps light/dark appearance to preferred UI themes.
        settings.preferredLightUITheme = .intellijLight
        settings.preferredDarkUITheme = .darcula
        settings.syncThemeWithOS = true
        #expect(settings.themePreference == .system)
        #expect(AppThemeRuntime.shared.resolvedUITheme(isDark: false) == .intellijLight)
        #expect(AppThemeRuntime.shared.resolvedUITheme(isDark: true) == .darcula)

        // Persistence round-trip.
        let reloaded = AppSettings(store: store)
        #expect(reloaded.syncThemeWithOS)
        #expect(reloaded.preferredLightUITheme == .intellijLight)
        #expect(reloaded.preferredDarkUITheme == .darcula)
        #expect(reloaded.editorColorSchemeID == "solarized-dark")

        // Restore defaults cleanly resets theme + color scheme + sync state.
        reloaded.restoreDefaults()
        #expect(!reloaded.syncThemeWithOS)
        #expect(reloaded.colorTheme == .macidea)
        #expect(reloaded.themePreference == .dark)
        #expect(reloaded.editorColorSchemeID == EditorColorSchemeRegistry.followUIThemeID)
    }

    @Test
    func decoupledSchemeSyntaxTraitsAndCanvasApplyWithoutBreakingMacIDEADefaults() {
        let solarizedPalette = CodeEditorPalette(
            isDark: false,
            theme: .islandsLight,
            schemeID: EditorColorSchemeRegistry.solarizedDark.id
        )
        #expect(solarizedPalette.usesDecoupledCanvas)
        #expect(rgbHex(solarizedPalette.background) == 0x002b36)

        let solarizedSyntax = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: "go",
            base: solarizedPalette
        )
        #expect(rgbHex(solarizedSyntax.keyword) == 0x859900)
        #expect(rgbHex(solarizedSyntax.string) == 0x2aa198)
        #expect(solarizedSyntax.tokenStyle(for: .comment)?.isItalic == true)

        let hcPalette = CodeEditorPalette(
            isDark: true,
            theme: .highContrast,
            schemeID: EditorColorSchemeRegistry.highContrast.id
        )
        let hcSyntax = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: "go",
            base: hcPalette
        )
        #expect(hcSyntax.tokenStyle(for: .keyword)?.isBold == true)

        // Built-in MacIDEA follow-ui defaults stay identical to shared fixtures.
        let macideaPalette = CodeEditorPalette(
            isDark: true,
            theme: .macidea,
            schemeID: EditorColorSchemeRegistry.followUIThemeID
        )
        #expect(!macideaPalette.usesDecoupledCanvas)
        #expect(!macideaPalette.usesCustomSchemeSyntax)
    }

    @Test
    func jetBrainsICLSAndThemeJSONImportersParseAndValidateInputs() throws {
        let icls = #"""
        <scheme name="Custom GoLand Night" version="142" parent_scheme="Darcula">
          <colors>
            <option name="CARET_ROW_COLOR" value="23262e" />
            <option name="GUTTER_BACKGROUND" value="181a1f" />
            <option name="SELECTION_BACKGROUND" value="2c4f7c" />
          </colors>
          <attributes>
            <option name="TEXT">
              <value>
                <option name="FOREGROUND" value="d8dee9" />
                <option name="BACKGROUND" value="1a1c22" />
              </value>
            </option>
            <option name="DEFAULT_KEYWORD">
              <value>
                <option name="FOREGROUND" value="ff79c6" />
                <option name="FONT_TYPE" value="1" />
              </value>
            </option>
            <option name="DEFAULT_LINE_COMMENT">
              <value>
                <option name="FOREGROUND" value="6272a4" />
                <option name="FONT_TYPE" value="2" />
              </value>
            </option>
            <option name="CONSOLE_RED_OUTPUT">
              <value>
                <option name="FOREGROUND" value="ff5555" />
              </value>
            </option>
          </attributes>
        </scheme>
        """#
        let parsedICLS = try JetBrainsThemeImporter.importScheme(
            data: Data(icls.utf8),
            fileName: "Custom_GoLand_Night.icls"
        )
        #expect(parsedICLS.name == "Custom GoLand Night")
        #expect(parsedICLS.isDark)
        #expect(!parsedICLS.isBuiltIn)
        #expect(parsedICLS.chrome.background == "#1A1C22")
        #expect(parsedICLS.chrome.currentLine == "#23262E")
        #expect(parsedICLS.syntax.keyword.foreground == "#FF79C6")
        #expect(parsedICLS.syntax.keyword.isBold)
        #expect(parsedICLS.syntax.comment.foreground == "#6272A4")
        #expect(parsedICLS.syntax.comment.isItalic)
        #expect(parsedICLS.ansi.colors[1] == "#FF5555")

        let themeJSON = #"""
        {
          "name": "Nordic Daylight",
          "dark": false,
          "colors": {
            "bg": "#F4F6FA",
            "fg": "#1D2433",
            "accent": "#2E6BE6"
          },
          "ui": {
            "Editor": {
              "background": "bg",
              "foreground": "fg"
            },
            "Component": {
              "focusColor": "accent"
            }
          }
        }
        """#
        let parsedJSON = try JetBrainsThemeImporter.importScheme(
            data: Data(themeJSON.utf8),
            fileName: "nordic.theme.json"
        )
        #expect(parsedJSON.name == "Nordic Daylight")
        #expect(!parsedJSON.isDark)
        #expect(parsedJSON.chrome.background == "#F4F6FA")
        #expect(parsedJSON.chrome.text == "#1D2433")
        #expect(parsedJSON.chrome.link == "#2E6BE6")

        #expect(throws: JetBrainsThemeImportError.emptyScheme) {
            try JetBrainsThemeImporter.importScheme(
                data: Data("<scheme name=\"Empty\"></scheme>".utf8),
                fileName: "empty.icls"
            )
        }
        #expect(throws: JetBrainsThemeImportError.unsupportedFormat) {
            try JetBrainsThemeImporter.importScheme(
                data: Data("plain text".utf8),
                fileName: "notes.txt"
            )
        }
    }

    @Test
    func ansiOutputRendererAndMarkdownPreviewUseActiveColorSchemePalette() {
        let darkANSI = EditorColorSchemeRegistry.islandsDark.ansi
        let parsed = ANSIOutputRenderer.parse(
            "\u{001B}[30mdim\u{001B}[0m \u{001B}[31merr\u{001B}[0m",
            defaultForeground: .white,
            ansiPalette: darkANSI
        )
        #expect(parsed.cleanText == "dim err")
        #expect(parsed.segments.count == 3)
        // ANSI 30 ("black") in dark mode uses readable slate (#4E5157), never invisible #000000.
        #expect(rgbHex(parsed.segments[0].foreground) == 0x4e5157)
        #expect(rgbHex(parsed.segments[2].foreground) == 0xf75464)

        let vars = EditorColorSchemeRegistry.tokyoNight.markdownCSSVariables(
            uiTheme: .islandsDark,
            isDarkAppearance: true
        )
        #expect(vars["--page"] == "#1A1B26")
        #expect(vars["--syn-keyword"] == "#BB9AF7")
        #expect(vars["--syn-string"] == "#9ECE6A")

        // Cross-polarity pairing (dark Solarized scheme inside Islands Light UI) must keep dark code surfaces.
        let crossVars = EditorColorSchemeRegistry.solarizedDark.markdownCSSVariables(
            uiTheme: .islandsLight,
            isDarkAppearance: false
        )
        #expect(crossVars["--page"] == "#002B36")
        #expect(crossVars["--code-bg"] == "#073642")
        #expect(crossVars["--code-header"] == "#073642")
    }

    @Test
    func importedUnderlineAndStrikethroughDecorationsApplyDuringStaticHighlighting() throws {
        let icls = #"""
        <scheme name="Decorated Scheme" version="142" parent_scheme="Darcula">
          <attributes>
            <option name="TEXT">
              <value>
                <option name="FOREGROUND" value="d8dee9" />
                <option name="BACKGROUND" value="1a1c22" />
              </value>
            </option>
            <option name="DEFAULT_KEYWORD">
              <value>
                <option name="FOREGROUND" value="ff79c6" />
                <option name="FONT_TYPE" value="1" />
                <option name="EFFECT_TYPE" value="1" />
              </value>
            </option>
            <option name="DEFAULT_STRING">
              <value>
                <option name="FOREGROUND" value="50fa7b" />
                <option name="EFFECT_TYPE" value="3" />
              </value>
            </option>
          </attributes>
        </scheme>
        """#
        let scheme = try JetBrainsThemeImporter.importScheme(
            data: Data(icls.utf8),
            fileName: "Decorated.icls"
        )
        let store = ThemeTestKeyValueStore()
        let settings = AppSettings(store: store)
        defer { settings.restoreDefaults() }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-decorated-\(UUID().uuidString).icls")
        try Data(icls.utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let imported = try settings.importEditorColorScheme(from: tempURL)
        #expect(imported.id == scheme.id)

        let storage = NSTextStorage(string: "return \"ok\"\n")
        SyntaxHighlighter.apply(
            to: storage,
            font: MacIDEATheme.editorFont(size: 13),
            fileName: "main.go",
            fileExtension: "go",
            isDark: true
        )
        let underline = storage.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int
        let strike = storage.attribute(.strikethroughStyle, at: 8, effectiveRange: nil) as? Int
        #expect(underline == NSUnderlineStyle.single.rawValue)
        #expect(strike == NSUnderlineStyle.single.rawValue)
    }

    private func rgbHex(_ color: NSColor) -> UInt32? {
        guard let converted = color.usingColorSpace(.sRGB) else { return nil }
        let r = UInt32((converted.redComponent * 255).rounded())
        let g = UInt32((converted.greenComponent * 255).rounded())
        let b = UInt32((converted.blueComponent * 255).rounded())
        return (r << 16) | (g << 8) | b
    }
}

private final class ThemeTestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private var values: [String: Any] = [:]

    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
