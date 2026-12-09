import SwiftUI
import MacIDEATerminalModule

struct TerminalTypographySettingsView: View {
    @ObservedObject var settings: AppSettings
    let diagnostics: [String]
    let retry: () -> Void
    @State private var fallbackIDs: [UUID]

    init(settings: AppSettings, diagnostics: [String], retry: @escaping () -> Void) {
        self.settings = settings
        self.diagnostics = diagnostics
        self.retry = retry
        _fallbackIDs = State(initialValue: settings.terminalDisplayConfiguration.fallbackFontNames.map { _ in UUID() })
    }

    var body: some View {
        MacIDEASettingsSection(
            "Terminal font",
            subtitle: "Font changes apply to all open terminals without restarting their shells."
        ) {
            ForEach(messages, id: \.self) { message in
                Label {
                    Text(LocalizedStringKey(message)).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.warning)
            }

            MacIDEASettingsFormRow("Font family") {
                TerminalFontPicker(
                    selection: $settings.terminalDisplayConfiguration.fontName,
                    fonts: settings.terminalFonts,
                    includesDefault: true,
                    label: "Terminal font family"
                )
                .frame(minWidth: 200, maxWidth: .infinity, minHeight: 30)
            }

            MacIDEASettingsFormRow("Font size") {
                MacIDEASettingsStepper(
                    value: fontSizeBinding,
                    in: TerminalDisplayConfiguration.fontSizeRange,
                    step: 1,
                    width: 136,
                    accessibilityLabel: "Terminal font size",
                    title: { "\(Int($0.rounded())) pt" }
                )
            }

            MacIDEASettingsFormRow("Line height") {
                MacIDEASettingsStepper(
                    value: lineSpacingBinding,
                    in: TerminalDisplayConfiguration.lineSpacingRange,
                    step: 0.1,
                    width: 136,
                    accessibilityLabel: "Terminal line height",
                    title: { String(format: "%.1f×", $0) }
                )
            }

            MacIDEASettingsFormRow(
                "Fallback fonts",
                helpText: "Fallbacks are tried in order before the system fallback fonts."
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(fallbackIDs, id: \.self) { id in
                        HStack(spacing: 8) {
                            TerminalFontPicker(
                                selection: fallbackBinding(id),
                                fonts: settings.terminalFonts,
                                includesDefault: false,
                                label: "Fallback font"
                            )
                            .frame(minWidth: 180, maxWidth: .infinity, minHeight: 30)
                            Button { moveFallback(id, offset: -1) } label: { Image(systemName: "arrow.up") }
                                .macideaIconButton()
                                .help("Move fallback font up")
                                .accessibilityLabel("Move fallback font up")
                                .disabled(fallbackIDs.first == id)
                            Button { moveFallback(id, offset: 1) } label: { Image(systemName: "arrow.down") }
                                .macideaIconButton()
                                .help("Move fallback font down")
                                .accessibilityLabel("Move fallback font down")
                                .disabled(fallbackIDs.last == id)
                            Button { removeFallback(id) } label: { Image(systemName: "minus") }
                                .macideaIconButton()
                                .help("Remove fallback font")
                                .accessibilityLabel("Remove fallback font")
                        }
                    }

                    HStack(spacing: 8) {
                        Button("Add fallback font") {
                            fallbackIDs.append(UUID())
                            settings.terminalDisplayConfiguration.fallbackFontNames.append("")
                        }
                        .disabled(fallbackIDs.count >= TerminalDisplayConfiguration.maximumFallbacks)
                        Button("Refresh fonts") {
                            settings.refreshTerminalFonts()
                            retry()
                        }
                        if !diagnostics.isEmpty {
                            Button("Retry font settings", action: retry)
                        }
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                }
            }
        }
        .onAppear { settings.loadTerminalFontsIfNeeded() }
        .onChange(of: settings.terminalDisplayConfiguration.fallbackFontNames.count) { count in
            if fallbackIDs.count != count { fallbackIDs = (0..<count).map { _ in UUID() } }
        }
    }

    private var fontSizeBinding: Binding<Double> {
        Binding(
            get: { settings.terminalDisplayConfiguration.fontSize },
            set: { newValue in
                let clamped = min(max(newValue.rounded(), TerminalDisplayConfiguration.fontSizeRange.lowerBound),
                                  TerminalDisplayConfiguration.fontSizeRange.upperBound)
                settings.terminalDisplayConfiguration.fontSize = clamped
            }
        )
    }

    private var lineSpacingBinding: Binding<Double> {
        Binding(
            get: { settings.terminalDisplayConfiguration.lineSpacing },
            set: { newValue in
                let rounded = (newValue * 10).rounded() / 10
                let clamped = min(max(rounded, TerminalDisplayConfiguration.lineSpacingRange.lowerBound),
                                  TerminalDisplayConfiguration.lineSpacingRange.upperBound)
                settings.terminalDisplayConfiguration.lineSpacing = clamped
            }
        )
    }

    private var messages: [String] {
        let preferenceError = settings.terminalDisplayConfigurationLoadError
            ?? settings.terminalDisplayConfiguration.validationMessage
        let availability = settings.terminalFontAvailabilityDiagnostic.map { [$0] } ?? []
        return Array(Set((preferenceError.map { [$0] } ?? []) + diagnostics + availability)).sorted()
    }

    private func fallbackIndex(_ id: UUID) -> Int? {
        guard let index = fallbackIDs.firstIndex(of: id),
              settings.terminalDisplayConfiguration.fallbackFontNames.indices.contains(index) else { return nil }
        return index
    }

    private func fallbackBinding(_ id: UUID) -> Binding<String?> {
        Binding(get: {
            guard let index = fallbackIndex(id) else { return nil }
            return settings.terminalDisplayConfiguration.fallbackFontNames[index]
        }, set: { value in
            guard let index = fallbackIndex(id) else { return }
            settings.terminalDisplayConfiguration.fallbackFontNames[index] = value ?? ""
        })
    }

    private func removeFallback(_ id: UUID) {
        guard let index = fallbackIndex(id) else { return }
        fallbackIDs.remove(at: index)
        settings.terminalDisplayConfiguration.fallbackFontNames.remove(at: index)
    }

    private func moveFallback(_ id: UUID, offset: Int) {
        guard let index = fallbackIndex(id), fallbackIDs.indices.contains(index + offset) else { return }
        fallbackIDs.swapAt(index, index + offset)
        settings.terminalDisplayConfiguration.fallbackFontNames.swapAt(index, index + offset)
    }
}
