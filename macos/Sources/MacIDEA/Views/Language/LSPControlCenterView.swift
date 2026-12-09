import MacIDEACoreContracts
import SwiftUI

struct LSPControlCenterView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var localizationCenter = MacIDEALocalizationCenter.shared

    var body: some View {
        let _ = localizationCenter.revision
        MacIDEASettingsPageContainer(
            title: "Language Support",
            parentTitle: "Languages & Frameworks"
        ) {
            intelligenceModeSection
            projectLanguagesSection
        }
    }

    private var intelligenceModeSection: some View {
        MacIDEASettingsSection(
            "Code Intelligence Mode",
            subtitle: "Lightweight Mode is the default (zero background LSP processes; instant highlighting, folding, cross-file jump, hover, signature help, and references). Enable Precision LSP on demand for type diagnostics and safe cross-file rename."
        ) {
            MacIDEASettingsFormRow("Default mode") {
                MacIDEASettingsSegmentedControl(
                    selection: Binding(
                        get: { settings.languageIntelligenceMode },
                        set: { model.applyGlobalLanguageIntelligenceMode($0) }
                    ),
                    options: LanguageIntelligenceMode.allCases,
                    width: 280,
                    title: { mode in
                        mode == .lightweight ? "Lightweight (Default)" : "Precision LSP"
                    }
                )
            }

            if let overrideMode = model.sessionLanguageIntelligenceModeOverride {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.circle")
                        .foregroundStyle(MacIDEATheme.accent)
                    Text(verbatim: MacIDEASettingsLocalization.format(
                        "This window currently overrides the global default: %@",
                        MacIDEASettingsLocalization.localizedString(
                            overrideMode == .lsp ? "Precision LSP" : "Lightweight Mode"
                        )
                    ))
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    Spacer(minLength: 8)
                    Button("Reset") {
                        model.setSessionLanguageIntelligenceMode(settings.languageIntelligenceMode)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5, weight: .medium))
                    .macideaPointer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                        .stroke(MacIDEATheme.divider, lineWidth: 1)
                }
            }
        }
    }

    private var projectLanguagesSection: some View {
        MacIDEASettingsSection(
            verbatimTitle: model.projectName,
            subtitle: "Only languages used by this project are shown. Changes are saved automatically for this project. Turning a language off stops its server, releases its resources, and keeps it off when you reopen the project."
        ) {
            if projectLanguageServers.isEmpty {
                emptyState
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(projectLanguageServers.enumerated()), id: \.element.id) { index, descriptor in
                        languageRow(descriptor)
                        if index < projectLanguageServers.count - 1 {
                            Rectangle()
                                .fill(MacIDEATheme.divider)
                                .frame(height: 1)
                        }
                    }
                }
                .macideaRoundedControlBackground(MacIDEATheme.inputBackground.opacity(0.5))
                .overlay {
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                        .stroke(MacIDEATheme.divider, lineWidth: 1)
                }
            }

            if model.languageProviderCatalogSnapshot.isDegraded {
                degradedCatalogNotice
            }
        }
    }

    private func languageRow(_ descriptor: LanguageProviderDescriptor) -> some View {
        let status = serverStatus(for: descriptor)
        let isEnabled = !model.isLanguageServerDisabledInCurrentWorkspace(providerID: descriptor.id)

        return HStack(spacing: 10) {
            Circle()
                .fill(statusColor(status))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: descriptor.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                Text(verbatim: statusDescription(for: descriptor, status: status))
                    .font(.system(size: 11.5))
                    .foregroundStyle(status == .error ? MacIDEATheme.error : MacIDEATheme.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            MacIDEASettingsCheckbox(
                isOn: Binding(
                    get: { isEnabled },
                    set: { model.setLanguageServerEnabled($0, providerID: descriptor.id) }
                ),
                accessibilityLabel: LocalizedStringKey(
                    MacIDEASettingsLocalization.format("Enable %@ language server", descriptor.displayName)
                )
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("No configurable language servers")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)
            Text("Settings appear here when supported source languages are detected.")
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
        }
        .padding(.vertical, 6)
    }

    private var degradedCatalogNotice: some View {
        Label(
            "Language server configuration is degraded; compatibility settings are in use.",
            systemImage: "exclamationmark.triangle.fill"
        )
        .font(MacIDEATheme.smallFont)
        .foregroundStyle(MacIDEATheme.warning)
    }

    private var projectLanguageServers: [LanguageProviderDescriptor] {
        LSPControlCenterPresenter.projectLanguageServers(
            catalog: model.languageProviderCatalog,
            files: model.projectFiles
        )
    }

    private func serverStatus(for descriptor: LanguageProviderDescriptor) -> LSPServerStatus {
        LSPControlCenterPresenter.serverStatus(
            isDisabled: model.isLanguageServerDisabledInCurrentWorkspace(providerID: descriptor.id),
            sessionState: model.languageToolingSessionsIfActive?.languageServerStates[descriptor.id]
        )
    }

    private func statusDescription(
        for descriptor: LanguageProviderDescriptor,
        status: LSPServerStatus
    ) -> String {
        switch status {
        case .starting:
            return MacIDEASettingsLocalization.localizedString("Starting")
        case .initializing:
            return MacIDEASettingsLocalization.localizedString("Initializing project index")
        case .active:
            return MacIDEASettingsLocalization.localizedString("Running")
        case .stopping:
            return MacIDEASettingsLocalization.localizedString("Stopping")
        case .disabled:
            return MacIDEASettingsLocalization.localizedString("Off")
        case .stopped:
            if model.isLightweightIntelligenceMode {
                return MacIDEASettingsLocalization.localizedString("Standby (Lightweight Mode)")
            }
            return MacIDEASettingsLocalization.localizedString("Starts on demand when a matching file is opened")
        case .error:
            if descriptor.id == "java" {
                return MacIDEASettingsLocalization.localizedString("Failed to start; check the LSP runtime JDK")
            }
            return MacIDEASettingsLocalization.localizedString("Failed to start; check the language server configuration")
        }
    }

    private func statusColor(_ status: LSPServerStatus) -> Color {
        switch status {
        case .starting, .initializing: MacIDEATheme.accent
        case .active: MacIDEATheme.success
        case .stopping: MacIDEATheme.warning
        case .stopped, .disabled: MacIDEATheme.secondaryText
        case .error: MacIDEATheme.error
        }
    }
}
