import SwiftUI
import MacIDEATerminalModule

struct TerminalInteractionSettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: MacIDEASettingsLayout.sectionSpacing) {
            MacIDEASettingsSection("History") {
                MacIDEASettingsFormRow(
                    "Scrollback lines",
                    helpText: "Reducing history removes older lines and clears the selection. Zero keeps no history."
                ) {
                    MacIDEASettingsStepper(
                        value: $settings.terminalDisplayConfiguration.scrollback,
                        in: TerminalDisplayConfiguration.scrollbackRange,
                        step: 500,
                        width: 156,
                        accessibilityLabel: "Terminal history lines",
                        title: { "\($0)" }
                    )
                }
            }

            MacIDEASettingsSection("Cursor") {
                MacIDEASettingsFormRow(
                    "Cursor shape",
                    helpText: "Terminal applications can override the cursor style while running."
                ) {
                    MacIDEASettingsSelect(
                        selection: $settings.terminalDisplayConfiguration.cursorShape,
                        options: TerminalDisplayConfiguration.CursorShape.allCases,
                        width: 180,
                        accessibilityLabel: "Terminal cursor shape",
                        title: \.title
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.terminalDisplayConfiguration.cursorBlink,
                    title: "Blink cursor"
                )
            }

            MacIDEASettingsSection("Input and scrolling") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.terminalDisplayConfiguration.optionAsMeta,
                    title: "Use Option as Meta"
                )

                MacIDEASettingsFormRow("Scroll sensitivity") {
                    MacIDEASettingsStepper(
                        value: scrollSensitivityBinding,
                        in: TerminalDisplayConfiguration.scrollSensitivityRange,
                        step: 0.05,
                        width: 136,
                        accessibilityLabel: "Terminal scroll sensitivity",
                        title: { String(format: "%.2f", $0) }
                    )
                }
            }

            MacIDEASettingsSection("Selection and links") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.terminalDisplayConfiguration.copyOnSelect,
                    title: "Copy on selection"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.terminalDisplayConfiguration.keepSelectionOnCopy,
                    title: "Keep selection after manual copy"
                )
                Text("Copy on selection keeps the selection. Applications that capture the mouse handle their own clicks.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                MacIDEASettingsFormRow("Detect links") {
                    MacIDEASettingsSelect(
                        selection: $settings.terminalDisplayConfiguration.linkDetection,
                        options: TerminalDisplayConfiguration.LinkDetection.allCases,
                        width: 240,
                        accessibilityLabel: "Terminal link detection",
                        title: \.title
                    )
                }

                MacIDEASettingsFormRow(
                    "Open links with",
                    helpText: "Drag or double-click to select link text. Command-click opens immediately."
                ) {
                    MacIDEASettingsSelect(
                        selection: $settings.terminalDisplayConfiguration.linkModifier,
                        options: TerminalDisplayConfiguration.LinkModifier.allCases,
                        width: 240,
                        accessibilityLabel: "Terminal link modifier",
                        title: \.title
                    )
                    .disabled(settings.terminalDisplayConfiguration.linkDetection == .disabled)
                }
            }
        }
    }

    private var scrollSensitivityBinding: Binding<Double> {
        Binding(
            get: { settings.terminalDisplayConfiguration.scrollSensitivity },
            set: { newValue in
                let rounded = (newValue * 100).rounded() / 100
                let clamped = min(max(rounded, TerminalDisplayConfiguration.scrollSensitivityRange.lowerBound),
                                  TerminalDisplayConfiguration.scrollSensitivityRange.upperBound)
                settings.terminalDisplayConfiguration.scrollSensitivity = clamped
            }
        )
    }
}

private extension TerminalDisplayConfiguration.CursorShape {
    var title: String {
        switch self { case .block: "Block"; case .underline: "Underline"; case .bar: "Bar" }
    }
}

private extension TerminalDisplayConfiguration.LinkDetection {
    var title: String {
        switch self { case .automatic: "Automatic"; case .explicit: "Explicit hyperlinks only"; case .disabled: "Disabled" }
    }
}

private extension TerminalDisplayConfiguration.LinkModifier {
    var title: String {
        switch self { case .command: "Command-click"; case .none: "Click" }
    }
}
