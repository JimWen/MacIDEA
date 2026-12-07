import AppKit
import Foundation
import MacIDEATerminalModule
import Testing
@testable import MacIDEA

@MainActor
@Suite("Terminal iTerm2 alignment and AI-first right docking")
struct TerminalITerm2AndRightDockTests {
    @Test
    func iterm2ProfileReaderParsesSeparateLightDarkPalettesFontAndFlags() throws {
        let plist: [String: Any] = [
            "Default Bookmark Guid": "GUID-MAIN",
            "New Bookmarks": [
                [
                    "Guid": "GUID-OTHER",
                    "Name": "Other",
                    "Normal Font": "Courier 11"
                ],
                [
                    "Guid": "GUID-MAIN",
                    "Name": "Work Profile",
                    "Normal Font": "Menlo-Regular 14",
                    "Use Separate Colors for Light and Dark Mode": true,
                    "Use Bright Bold": true,
                    "Draw Powerline Glyphs": true,
                    "Option Key Sends": 2,
                    "Cursor Type": 1,
                    "Blinking Cursor": false,
                    "Scrollback Lines": 10000,
                    "Terminal Type": "xterm-256color",
                    "Background Color (Dark)": [
                        "Red Component": 0.0,
                        "Green Component": 0.168627,
                        "Blue Component": 0.211765,
                        "Color Space": "sRGB"
                    ],
                    "Foreground Color (Dark)": [
                        "Red Component": 0.513725,
                        "Green Component": 0.580392,
                        "Blue Component": 0.588235,
                        "Color Space": "sRGB"
                    ],
                    "Selected Text Color (Dark)": [
                        "Red Component": 1.0,
                        "Green Component": 1.0,
                        "Blue Component": 1.0,
                        "Color Space": "sRGB"
                    ],
                    "Ansi 1 Color (Dark)": [
                        "Red Component": 0.862745,
                        "Green Component": 0.196078,
                        "Blue Component": 0.184314,
                        "Color Space": "sRGB"
                    ],
                    "Background Color (Light)": [
                        "Red Component": 0.992157,
                        "Green Component": 0.964706,
                        "Blue Component": 0.890196,
                        "Color Space": "sRGB"
                    ]
                ]
            ]
        ]

        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let parsed = try #require(MacITerm2ProfileReader.parse(plistData: data))
        #expect(parsed.profileName == "Work Profile")
        #expect(parsed.fontPostScriptName == "Menlo-Regular")
        #expect(parsed.fontSize == 14)
        #expect(parsed.usesSeparateLightAndDarkColors)
        #expect(parsed.useBrightBold)
        #expect(parsed.drawPowerlineGlyphs)
        #expect(parsed.optionKeySendsMeta)
        #expect(parsed.cursorShape == .bar)
        #expect(parsed.cursorBlink == false)
        #expect(parsed.scrollbackLines == 10000)
        #expect(parsed.termType == "xterm-256color")
        #expect(parsed.darkPalette.background == "#002B36")
        #expect(parsed.darkPalette.foreground == "#839496")
        #expect(parsed.darkPalette.selectionForeground == "#FFFFFF")
        #expect(parsed.darkPalette.colors[1] == "#DC322F")
        #expect(parsed.lightPalette.background == "#FDF6E3")

        // Missing plist returns nil cleanly.
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-iterm2-\(UUID().uuidString).plist")
        let missingReader = MacITerm2ProfileReader(plistURLProvider: { missingURL })
        #expect(missingReader.loadDefaultProfile() == nil)
    }

    @Test
    func terminalTransportInjectsUTF8LocaleAndAppliesFullPaletteWithReadableDarkSelection() throws {
        let transport = MacTerminalTransport(
            linkActivation: MacTerminalLinkActivation(),
            inheritedEnvironment: { ["PATH": "/usr/bin:/bin"] },
            loginShellEnvironment: { ["PATH": "/opt/homebrew/bin:/usr/bin:/Users/dev/.cargo/bin", "GOPATH": "/Users/dev/go"] }
        )
        let env = transport.defaultEnvironment()
        #expect(env["LANG"] == "en_US.UTF-8")
        #expect(env["COLORTERM"] == "truecolor")
        #expect(env["TERM_PROGRAM"] == "MacIDEA")
        #expect(env["PATH"] == "/usr/bin:/bin:/opt/homebrew/bin:/Users/dev/.cargo/bin")
        #expect(env["GOPATH"] == "/Users/dev/go")

        let view = try #require(transport.nativeView as? MacIDEATerminalView)
        view.appearance = NSAppearance(named: .darkAqua)
        view.applyThemeColors()

        // Dark-mode selectedTextForegroundColor must NEVER stay pure black.
        let selFg = try #require(view.selectedTextForegroundColor.usingColorSpace(.sRGB))
        let luminance = 0.2126 * selFg.redComponent + 0.7152 * selFg.greenComponent + 0.0722 * selFg.blueComponent
        #expect(luminance > 0.5)

        // Switching to iTerm2 sync with a custom plist applies its Solarized Dark background
        // and syncITerm2Typography takes precedence even when an explicit fontName was saved.
        let plistURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-iterm2-test-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: plistURL) }
        let plist: [String: Any] = [
            "Default Bookmark Guid": "G1",
            "New Bookmarks": [[
                "Guid": "G1",
                "Name": "Solarized",
                "Normal Font": "Menlo-Regular 15",
                "Background Color": [
                    "Red Component": 0.0,
                    "Green Component": 0.168627,
                    "Blue Component": 0.211765
                ]
            ]]
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: plistURL)
        view.iterm2ProfileReader = MacITerm2ProfileReader(plistURLProvider: { plistURL })

        var display = TerminalDisplayConfiguration()
        display.fontName = "Courier"
        display.fontSize = 12
        display.syncITerm2Typography = true
        display.colorSource = .syncITerm2
        display.useBrightBold = false
        let diagnostics = transport.applyDisplayConfiguration(display)
        #expect(diagnostics.isEmpty)
        #expect(view.useBrightColors == false)
        #expect(view.font.fontName == "Menlo-Regular")
        #expect(view.font.pointSize == 15)
        #expect(EditorColorHex.hexString(from: view.nativeBackgroundColor) == "#002B36")
    }

    @Test
    func aiFirstRightDockedTerminalPreservesBottomToolsHandlesFocusAndSwitchesPresets() {
        let store = TerminalDockTestKeyValueStore()
        let settings = AppSettings(store: store)
        let focusUI = TerminalDockTestPlatformUI()
        let model = AppModel(
            settings: settings,
            services: MacServiceContainer(
                store: store,
                settings: settings,
                moduleLaunchMode: .safeMode,
                platformUI: focusUI
            ).services
        )

        // Default layout preset places Terminal on the Right (.rightBottom) for AI coding.
        #expect(settings.workbenchLayoutPreset == .aiCodingRightTerminal)
        #expect(model.terminalDefaultDockZone == .rightBottom)
        #expect(model.terminalActiveDockZone == .rightBottom)

        // Opening Terminal on the right keeps bottom tools (Git Log / Run) open!
        model.isGitLogVisible = true
        model.isRunVisible = true
        model.toggleTerminal()
        #expect(model.isTerminalVisible)
        #expect(model.isGitLogVisible)
        #expect(model.isRunVisible)
        #expect(focusUI.focusHandoffTargets == [.terminal])

        // Bottom tools switching do not hide a Right-docked Terminal.
        model.hideBottomDockedTerminalIfNeeded()
        #expect(model.isTerminalVisible)

        // Minimizing via closeDockedTool closes Terminal cleanly.
        model.closeDockedTool(.terminal, defaultZone: model.terminalDefaultDockZone)
        #expect(!model.isTerminalVisible)

        // Relocating Terminal to .rightTop and toggling triggers focus handoff & closeDockedTool clears it + cancels handoff.
        model.moveDockedTool(.terminal, to: .rightTop, defaultZone: model.terminalDefaultDockZone)
        #expect(model.terminalActiveDockZone == .rightTop)
        #expect(model.workbenchDockFeature.activeCustomTool(in: .rightTop) == .terminal)
        focusUI.cancelledTargets.removeAll()
        model.closeDockedTool(.terminal, defaultZone: model.terminalDefaultDockZone)
        #expect(model.workbenchDockFeature.activeCustomTool(in: .rightTop) == nil)
        #expect(focusUI.cancelledTargets == [.terminal])

        focusUI.focusHandoffTargets.removeAll()
        model.toggleDockedTool(.terminal, defaultZone: model.terminalDefaultDockZone) {
            model.toggleTerminal()
        }
        #expect(model.workbenchDockFeature.activeCustomTool(in: .rightTop) == .terminal)
        #expect(focusUI.focusHandoffTargets == [.terminal])

        // Moving Terminal manually to .bottomLeft under AI-right preset, verifying command selection,
        // then switching to Classic Bottom preset must clear the stale custom slot and keep Terminal open.
        model.moveDockedTool(.terminal, to: .bottomLeft, defaultZone: model.terminalDefaultDockZone)
        #expect(model.workbenchDockFeature.activeCustomTool(in: .bottomLeft) == .terminal)
        #expect(model.isDockedToolOpen(.terminal, defaultZone: model.terminalDefaultDockZone))
        model.applyWorkbenchLayoutPreset(.classicBottomTerminal)
        #expect(settings.workbenchLayoutPreset == .classicBottomTerminal)
        #expect(model.terminalDefaultDockZone == .bottomLeft)
        #expect(model.terminalActiveDockZone == .bottomLeft)
        #expect(model.workbenchDockFeature.activeCustomTool(in: .bottomLeft) == nil)
        #expect(model.workbenchDockFeature.configuration.zoneByToolID[WorkbenchToolID.terminal.rawValue] == nil)
        #expect(model.isTerminalVisible)
        #expect(!model.isGitLogVisible)
        #expect(!model.isRunVisible)
        model.closeDockedTool(.terminal, defaultZone: model.terminalDefaultDockZone)
        #expect(!model.isTerminalVisible)
    }
}

private final class TerminalDockTestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@MainActor
private final class TerminalDockTestPlatformUI: PlatformUI {
    var focusHandoffTargets: [FocusHandoffTarget] = []
    var cancelledTargets: [FocusHandoffTarget] = []

    func chooseDirectory(title: String, prompt: String) -> URL? { nil }
    func chooseFile(title: String, prompt: String) -> URL? { nil }
    func revealInFileBrowser(_ url: URL) {}
    func open(_ url: URL) {}
    func openInBrowser(_ url: URL) {}
    func copyToClipboard(_ value: String) {}
    func readClipboardString() -> String? { nil }
    func markdownImageFromClipboard() -> MarkdownImageSource? { nil }
    func presentCommandFailure(_ message: String) {}
    func activateApplication() {}
    func beginFocusHandoff(to target: FocusHandoffTarget) { focusHandoffTargets.append(target) }
    func cancelFocusHandoff(for target: FocusHandoffTarget) { cancelledTargets.append(target) }
}
