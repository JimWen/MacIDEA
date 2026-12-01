import AppKit
import SwiftUI

/// GoLand-aligned `Switch View or Keymap (⌃\`)` floating quick-switch popup.
/// Supports instant digit selection (`1`–`6`), arrow navigation, submenu drill-down,
/// Backspace/Left to go back, Enter to apply, and Esc to dismiss.
struct QuickSwitchSchemeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings

    private enum Submenu {
        case root
        case colorTheme
        case appearance
        case viewMode
        case language
        case fontSize
    }

    private struct SwitchRow: Identifiable {
        let id: String
        let number: Int
        let title: String
        let subtitle: String?
        let isActive: Bool
        let hasSubmenu: Bool
        let action: () -> Void
    }

    @State private var submenu: Submenu = .root
    @State private var selectedIndex = 0
    @State private var hiddenQuery = ""

    private var titleText: String {
        switch submenu {
        case .root: "Switch…"
        case .colorTheme: "Color Theme"
        case .appearance: "Appearance"
        case .viewMode: "View Mode"
        case .language: "Language"
        case .fontSize: "Editor Font Size"
        }
    }

    private var rows: [SwitchRow] {
        switch submenu {
        case .root:
            return [
                SwitchRow(
                    id: "theme", number: 1, title: "Color Theme",
                    subtitle: settings.colorTheme.title, isActive: false, hasSubmenu: true
                ) { submenu = .colorTheme; selectedIndex = 0 },
                SwitchRow(
                    id: "appearance", number: 2, title: "Appearance",
                    subtitle: settings.themePreference.title, isActive: false, hasSubmenu: true
                ) { submenu = .appearance; selectedIndex = 0 },
                SwitchRow(
                    id: "keymap", number: 3, title: "Keymap & Shortcuts",
                    subtitle: "Customize shortcuts", isActive: false, hasSubmenu: false
                ) {
                    model.dismissQuickSwitchScheme()
                    model.showSettings(category: .keymap)
                },
                SwitchRow(
                    id: "view-mode", number: 4, title: "View Mode",
                    subtitle: settings.editorSoftWrapEnabled ? "Soft Wrap On" : "Soft Wrap Off",
                    isActive: false, hasSubmenu: true
                ) { submenu = .viewMode; selectedIndex = 0 },
                SwitchRow(
                    id: "language", number: 5, title: "Language",
                    subtitle: settings.language.title, isActive: false, hasSubmenu: true
                ) { submenu = .language; selectedIndex = 0 },
                SwitchRow(
                    id: "font-size", number: 6, title: "Editor Font Size",
                    subtitle: "\(Int(settings.editorFontSize)) pt", isActive: false, hasSubmenu: true
                ) { submenu = .fontSize; selectedIndex = 0 }
            ]
        case .colorTheme:
            return AppColorTheme.allCases.enumerated().map { idx, theme in
                SwitchRow(
                    id: "theme:\(theme.rawValue)",
                    number: idx + 1,
                    title: theme.title,
                    subtitle: nil,
                    isActive: settings.colorTheme == theme,
                    hasSubmenu: false
                ) {
                    settings.colorTheme = theme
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
                    hasSubmenu: false
                ) {
                    settings.themePreference = pref
                    model.dismissQuickSwitchScheme()
                }
            }
        case .viewMode:
            return [
                SwitchRow(
                    id: "soft-wrap", number: 1, title: "Soft Wrap",
                    subtitle: settings.editorSoftWrapEnabled ? "Enabled" : "Disabled",
                    isActive: settings.editorSoftWrapEnabled, hasSubmenu: false
                ) {
                    model.toggleSoftWrap()
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "blame", number: 2, title: "Annotate with Git Blame",
                    subtitle: nil, isActive: model.blameVisibleURL != nil, hasSubmenu: false
                ) {
                    if let url = model.activeDocument?.url { model.toggleBlame(for: url) }
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "hide-tools", number: 3, title: "Hide All Tool Windows",
                    subtitle: model.keyboardShortcutFeature.displayText(for: "hide-all-tool-windows"),
                    isActive: false, hasSubmenu: false
                ) {
                    model.hideAllToolWindows()
                    model.dismissQuickSwitchScheme()
                },
                SwitchRow(
                    id: "reset-layout", number: 4, title: "Reset Default Layout",
                    subtitle: nil, isActive: false, hasSubmenu: false
                ) {
                    model.resetWorkbenchLayout()
                    model.dismissQuickSwitchScheme()
                }
            ]
        case .language:
            let available = MacIDEALocalizationCenter.shared.availableLanguages
            return available.enumerated().map { idx, pack in
                SwitchRow(
                    id: "lang:\(pack.locale)",
                    number: idx + 1,
                    title: pack.nativeName,
                    subtitle: pack.isBuiltIn ? "Built-in" : pack.locale,
                    isActive: settings.selectedLanguageID == pack.locale,
                    hasSubmenu: false
                ) {
                    settings.selectedLanguageID = pack.locale
                    model.dismissQuickSwitchScheme()
                }
            }
        case .fontSize:
            return [
                SwitchRow(
                    id: "zoom-in", number: 1, title: "Increase Font Size",
                    subtitle: "\(Int(settings.editorFontSize + 1)) pt", isActive: false, hasSubmenu: false
                ) {
                    model.increaseEditorFontSize()
                },
                SwitchRow(
                    id: "zoom-out", number: 2, title: "Decrease Font Size",
                    subtitle: "\(Int(max(9, settings.editorFontSize - 1))) pt", isActive: false, hasSubmenu: false
                ) {
                    model.decreaseEditorFontSize()
                },
                SwitchRow(
                    id: "zoom-reset", number: 3, title: "Reset Font Size",
                    subtitle: "13 pt", isActive: Int(settings.editorFontSize) == 13, hasSubmenu: false
                ) {
                    model.resetEditorFontSize()
                    model.dismissQuickSwitchScheme()
                }
            ]
        }
    }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { model.dismissQuickSwitchScheme() }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if submenu != .root {
                        Button(action: { submenu = .root; selectedIndex = 0 }) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                    }
                    Text(titleText)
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

                VStack(alignment: .leading, spacing: 2) {
                    let currentRows = rows
                    ForEach(Array(currentRows.enumerated()), id: \.element.id) { index, row in
                        let isSelected = index == selectedIndex
                        HStack(spacing: 8) {
                            Text("\(row.number).")
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : MacIDEATheme.tertiaryText)
                                .frame(width: 18, alignment: .trailing)

                            Text(row.title)
                                .font(.system(size: 12.5, weight: row.isActive ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)

                            Spacer(minLength: 8)

                            if let subtitle = row.subtitle {
                                Text(subtitle)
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
                        .onTapGesture { row.action() }
                    }
                }
                .padding(8)
            }
            .frame(width: 340)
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
                submenu = .root
                selectedIndex = 0
            } else {
                model.dismissQuickSwitchScheme()
            }
            return true
        case 51, 123: // Backspace / Left
            if submenu != .root {
                submenu = .root
                selectedIndex = 0
                return true
            }
            return true
        case 125: // Down
            guard !currentRows.isEmpty else { return true }
            selectedIndex = (selectedIndex + 1) % currentRows.count
            return true
        case 126: // Up
            guard !currentRows.isEmpty else { return true }
            selectedIndex = (selectedIndex - 1 + currentRows.count) % currentRows.count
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
               digit <= currentRows.count {
                currentRows[digit - 1].action()
                return true
            }
            return false
        }
    }
}
