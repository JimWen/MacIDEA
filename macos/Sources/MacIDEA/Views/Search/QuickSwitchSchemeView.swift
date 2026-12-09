import AppKit
import SwiftUI

/// GoLand-aligned `Switch View or Keymap (⌃\`)` floating quick-switch popup.
/// Supports instant digit selection, arrow navigation with live theme/scheme
/// preview, submenu drill-down, Backspace/Left to revert & go back, Enter to
/// commit, and Esc to revert & dismiss.
struct QuickSwitchSchemeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings

    private enum Submenu {
        case root
        case uiTheme
        case editorColorScheme
        case appearance
        case viewMode
        case scratchFile
        case language
        case fontSize
    }

    private struct PreviewSnapshot {
        let colorTheme: AppColorTheme
        let themePreference: AppThemePreference
        let syncThemeWithOS: Bool
        let editorColorSchemeID: String
    }

    private struct SwitchRow: Identifiable {
        let id: String
        let number: Int
        let title: String
        let subtitle: String?
        let isActive: Bool
        let hasSubmenu: Bool
        let onPreview: (() -> Void)?
        let action: () -> Void
    }

    @State private var submenu: Submenu = .root
    @State private var selectedIndex = 0
    @State private var hiddenQuery = ""
    @State private var previewSnapshot: PreviewSnapshot?

    private var titleText: String {
        switch submenu {
        case .root: "Switch…"
        case .uiTheme: "UI Theme"
        case .editorColorScheme: "Editor Color Scheme"
        case .appearance: "Appearance"
        case .viewMode: "View Mode"
        case .scratchFile: "New Scratch File"
        case .language: "Language"
        case .fontSize: "Editor Font Size"
        }
    }

    private var rows: [SwitchRow] {
        switch submenu {
        case .root:
            return [
                SwitchRow(
                    id: "theme", number: 1, title: "UI Theme",
                    subtitle: settings.syncThemeWithOS ? "Sync with OS" : settings.colorTheme.title,
                    isActive: false, hasSubmenu: true, onPreview: nil
                ) { enterSubmenu(.uiTheme, initialIndex: AppColorTheme.allCases.firstIndex(of: settings.colorTheme) ?? 0) },
                SwitchRow(
                    id: "color-scheme", number: 2, title: "Editor Color Scheme",
                    subtitle: settings.activeEditorColorSchemeTitle,
                    isActive: false, hasSubmenu: true, onPreview: nil
                ) {
                    let options = settings.availableEditorColorSchemeOptions
                    let idx = options.firstIndex(where: { $0.id == settings.editorColorSchemeID }) ?? 0
                    enterSubmenu(.editorColorScheme, initialIndex: idx)
                },
                SwitchRow(
                    id: "appearance", number: 3, title: "Appearance",
                    subtitle: settings.themePreference.title,
                    isActive: false, hasSubmenu: true, onPreview: nil
                ) { enterSubmenu(.appearance, initialIndex: AppThemePreference.allCases.firstIndex(of: settings.themePreference) ?? 0) },
                SwitchRow(
                    id: "keymap", number: 4, title: "Keymap & Shortcuts",
                    subtitle: "Customize shortcuts", isActive: false, hasSubmenu: false, onPreview: nil
                ) {
                    previewSnapshot = nil
                    model.dismissQuickSwitchScheme()
                    model.showSettings(category: .keymap)
                },
                SwitchRow(
                    id: "view-mode", number: 5, title: "View Mode",
                    subtitle: settings.compactModeEnabled
                        ? "Compact Mode On"
                        : (settings.editorSoftWrapEnabled ? "Soft Wrap On" : "Default Density"),
                    isActive: false, hasSubmenu: true, onPreview: nil
                ) { submenu = .viewMode; selectedIndex = 0 },
                SwitchRow(
                    id: "language", number: 6, title: "Language",
                    subtitle: settings.language.title, isActive: false, hasSubmenu: true, onPreview: nil
                ) { submenu = .language; selectedIndex = 0 },
                SwitchRow(
                    id: "font-size", number: 7, title: "Editor Font Size",
                    subtitle: "\(Int(settings.editorFontSize)) pt", isActive: false, hasSubmenu: true, onPreview: nil
                ) { submenu = .fontSize; selectedIndex = 0 },
                SwitchRow(
                    id: "scratch-file", number: 8, title: "New Scratch File…",
                    subtitle: "Go / Rust / Python / TS / SQL", isActive: false, hasSubmenu: true, onPreview: nil
                ) { submenu = .scratchFile; selectedIndex = 0 }
            ]
        case .uiTheme:
            return AppColorTheme.allCases.enumerated().map { idx, theme in
                SwitchRow(
                    id: "theme:\(theme.rawValue)",
                    number: idx + 1,
                    title: theme.title,
                    subtitle: theme.usesIslandsChrome ? "Islands" : nil,
                    isActive: !settings.syncThemeWithOS && settings.colorTheme == theme,
                    hasSubmenu: false,
                    onPreview: { settings.selectUITheme(theme) }
                ) {
                    settings.selectUITheme(theme)
                    previewSnapshot = nil
                    model.dismissQuickSwitchScheme()
                }
            }
        case .editorColorScheme:
            let options = settings.availableEditorColorSchemeOptions
            return options.enumerated().map { idx, option in
                SwitchRow(
                    id: "scheme:\(option.id)",
                    number: idx + 1,
                    title: option.title,
                    subtitle: option.isImported ? "Imported" : (option.isDark.map { $0 ? "Dark" : "Light" }),
                    isActive: settings.editorColorSchemeID == option.id,
                    hasSubmenu: false,
                    onPreview: { settings.editorColorSchemeID = option.id }
                ) {
                    settings.editorColorSchemeID = option.id
                    previewSnapshot = nil
                    model.dismissQuickSwitchScheme()
                }
            }
        case .appearance:
            return AppThemePreference.allCases.enumerated().map { idx, pref in
                SwitchRow(
                    id: "pref:\(pref.rawValue)",
                    number: idx + 1,
                    title: pref.title,
                    subtitle: nil,
                    isActive: settings.themePreference == pref,
                    hasSubmenu: false,
                    onPreview: { settings.themePreference = pref }
                ) {
                    settings.themePreference = pref
                    previewSnapshot = nil
                    model.dismissQuickSwitchScheme()
                }
            }
        case .viewMode:
            return [
                SwitchRow(
                    id: "soft-wrap", number: 1, title: "Soft Wrap",
                    subtitle: settings.editorSoftWrapEnabled ? "Enabled" : "Disabled",
                    isActive: settings.editorSoftWrapEnabled, hasSubmenu: false, onPreview: nil
                ) {
                    model.toggleSoftWrap()
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "blame", number: 2, title: "Annotate with Git Blame",
                    subtitle: nil, isActive: model.blameVisibleURL != nil, hasSubmenu: false, onPreview: nil
                ) {
                    if let url = model.activeDocument?.url { model.toggleBlame(for: url) }
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "hide-tools", number: 3, title: "Hide All Tool Windows",
                    subtitle: model.keyboardShortcutFeature.displayText(for: "hide-all-tool-windows"),
                    isActive: false, hasSubmenu: false, onPreview: nil
                ) {
                    model.hideAllToolWindows()
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "layout-preset", number: 4,
                    title: settings.workbenchLayoutPreset == .aiCodingRightTerminal
                        ? "Switch to Classic Bottom Terminal"
                        : "Switch to AI Right Terminal",
                    subtitle: settings.workbenchLayoutPreset == .aiCodingRightTerminal ? "Right" : "Bottom",
                    isActive: false, hasSubmenu: false, onPreview: nil
                ) {
                    let next: WorkbenchLayoutPreset = settings.workbenchLayoutPreset == .aiCodingRightTerminal
                        ? .classicBottomTerminal
                        : .aiCodingRightTerminal
                    model.applyWorkbenchLayoutPreset(next)
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "compact-mode", number: 5,
                    title: "Compact Mode",
                    subtitle: settings.compactModeEnabled ? "Enabled" : "Disabled",
                    isActive: settings.compactModeEnabled, hasSubmenu: false, onPreview: nil
                ) {
                    settings.compactModeEnabled.toggle()
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "reset-layout", number: 6, title: "Reset Default Layout",
                    subtitle: nil, isActive: false, hasSubmenu: false, onPreview: nil
                ) {
                    model.resetWorkbenchLayout()
                    model.dismissQuickSwitchScheme()
                }
            ]
        case .scratchFile:
            return ScratchFileLanguage.allCases.enumerated().map { idx, lang in
                SwitchRow(
                    id: "scratch:\(lang.rawValue)",
                    number: idx + 1,
                    title: lang.title,
                    subtitle: ".\(lang.fileExtension)",
                    isActive: false,
                    hasSubmenu: false,
                    onPreview: nil
                ) {
                    model.createAndOpenScratchFile(language: lang)
                    model.dismissQuickSwitchScheme()
                }
            }
        case .language:
            let available = MacIDEALocalizationCenter.shared.availableLanguages
            return available.enumerated().map { idx, pack in
                SwitchRow(
                    id: "lang:\(pack.locale)",
                    number: idx + 1,
                    title: pack.nativeName,
                    subtitle: pack.isBuiltIn ? "Built-in" : pack.locale,
                    isActive: settings.selectedLanguageID == pack.locale,
                    hasSubmenu: false, onPreview: nil
                ) {
                    settings.selectedLanguageID = pack.locale
                    model.dismissQuickSwitchScheme()
                }
            }
        case .fontSize:
            return [
                SwitchRow(
                    id: "zoom-in", number: 1, title: "Increase Font Size",
                    subtitle: "\(Int(settings.editorFontSize + 1)) pt", isActive: false, hasSubmenu: false, onPreview: nil
                ) {
                    model.increaseEditorFontSize()
                },
                SwitchRow(
                    id: "zoom-out", number: 2, title: "Decrease Font Size",
                    subtitle: "\(Int(max(9, settings.editorFontSize - 1))) pt", isActive: false, hasSubmenu: false, onPreview: nil
                ) {
                    model.decreaseEditorFontSize()
                },
                SwitchRow(
                    id: "zoom-reset", number: 3, title: "Reset Font Size",
                    subtitle: "13 pt", isActive: Int(settings.editorFontSize) == 13, hasSubmenu: false, onPreview: nil
                ) {
                    model.resetEditorFontSize()
                    model.dismissQuickSwitchScheme()
                }
            ]
        }
    }

    private func enterSubmenu(_ next: Submenu, initialIndex: Int) {
        if previewSnapshot == nil {
            previewSnapshot = PreviewSnapshot(
                colorTheme: settings.colorTheme,
                themePreference: settings.themePreference,
                syncThemeWithOS: settings.syncThemeWithOS,
                editorColorSchemeID: settings.editorColorSchemeID
            )
        }
        submenu = next
        selectedIndex = initialIndex
    }

    private func revertPreviewIfNeeded() {
        guard let snapshot = previewSnapshot else { return }
        previewSnapshot = nil
        settings.syncThemeWithOS = snapshot.syncThemeWithOS
        settings.colorTheme = snapshot.colorTheme
        settings.themePreference = snapshot.themePreference
        settings.editorColorSchemeID = snapshot.editorColorSchemeID
    }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    revertPreviewIfNeeded()
                    model.dismissQuickSwitchScheme()
                }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if submenu != .root {
                        Button(action: {
                            revertPreviewIfNeeded()
                            submenu = .root
                            selectedIndex = 0
                        }) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                    }
                    Text(LocalizedStringKey(titleText))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                    Spacer()
                    Text("⌃`")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    QuickPopupFilterField(
                        target: .quickSwitchScheme,
                        placeholder: "",
                        text: $hiddenQuery,
                        onKeyEvent: handleKeyEvent
                    )
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                )

                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        let currentRows = rows
                        ForEach(Array(currentRows.enumerated()), id: \.element.id) { index, row in
                            let isSelected = index == selectedIndex
                            HStack(spacing: 8) {
                                Text(row.number <= 9 ? "\(row.number)." : "·")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : MacIDEATheme.tertiaryText)
                                    .frame(width: 18, alignment: .trailing)

                                Text(LocalizedStringKey(row.title))
                                    .font(.system(size: 12.5, weight: row.isActive ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)

                                Spacer(minLength: 8)

                                if let subtitle = row.subtitle {
                                    Text(LocalizedStringKey(subtitle))
                                        .font(.system(size: 11))
                                        .foregroundStyle(isSelected ? Color.white.opacity(0.82) : MacIDEATheme.secondaryText)
                                }
                                if row.isActive {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(isSelected ? Color.white : MacIDEATheme.accent)
                                } else if row.hasSubmenu {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : MacIDEATheme.tertiaryText)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(isSelected ? MacIDEATheme.accent : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering, selectedIndex != index {
                                    selectedIndex = index
                                    row.onPreview?()
                                }
                            }
                            .onTapGesture { row.action() }
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 380)
            }
            .frame(width: 360)
            .macideaPopupChrome()
            .padding(.top, 96)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let currentRows = rows
        switch event.keyCode {
        case 53: // Escape
            if submenu != .root {
                revertPreviewIfNeeded()
                submenu = .root
                selectedIndex = 0
            } else {
                revertPreviewIfNeeded()
                model.dismissQuickSwitchScheme()
            }
            return true
        case 51, 123: // Backspace / Left
            if submenu != .root {
                revertPreviewIfNeeded()
                submenu = .root
                selectedIndex = 0
                return true
            }
            return true
        case 125: // Down
            guard !currentRows.isEmpty else { return true }
            selectedIndex = (selectedIndex + 1) % currentRows.count
            currentRows[selectedIndex].onPreview?()
            return true
        case 126: // Up
            guard !currentRows.isEmpty else { return true }
            selectedIndex = (selectedIndex - 1 + currentRows.count) % currentRows.count
            currentRows[selectedIndex].onPreview?()
            return true
        case 36, 76, 124: // Return / Enter / Right
            if currentRows.indices.contains(selectedIndex) {
                currentRows[selectedIndex].action()
            }
            return true
        default:
            if let chars = event.charactersIgnoringModifiers,
               chars.count == 1,
               let digit = Int(chars),
               digit >= 1,
               digit <= min(9, currentRows.count) {
                currentRows[digit - 1].action()
                return true
            }
            return false
        }
    }
}
