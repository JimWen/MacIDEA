import SwiftUI
import MacIDEATerminalModule

struct TerminalVirtualEnvironmentSettingsView: View {
    @ObservedObject var settings: AppSettings
    @State private var directoryIDs: [UUID]

    init(settings: AppSettings) {
        self.settings = settings
        _directoryIDs = State(initialValue: settings.terminalConfiguration.virtualEnvironmentDirectories.map { _ in UUID() })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Python virtual environments").fontWeight(.medium)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            }
            MacIDEASettingsCheckbox(isOn: $settings.terminalConfiguration.detectVirtualEnvironment,
                                  title: "Automatically activate virtual environments")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(directoryIDs, id: \.self) { id in
                    HStack(spacing: 8) {
                        TextField("Virtual environment directory", text: directoryBinding(id))
                            .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 30)
                            .background(MacIDEATheme.settingsControlBackground)
                            .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                            .overlay(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                .stroke(MacIDEATheme.inputBorder, lineWidth: 1))
                            .accessibilityLabel("Virtual environment directory")
                        Button {
                            guard let index = directoryIDs.firstIndex(of: id),
                                  settings.terminalConfiguration.virtualEnvironmentDirectories.indices.contains(index) else { return }
                            directoryIDs.remove(at: index)
                            settings.terminalConfiguration.virtualEnvironmentDirectories.remove(at: index)
                        } label: { Image(systemName: "minus") }
                            .macideaIconButton().help("Remove virtual environment directory")
                            .accessibilityLabel("Remove virtual environment directory")
                    }
                }
                Button("Add virtual environment directory") {
                    directoryIDs.append(UUID())
                    settings.terminalConfiguration.virtualEnvironmentDirectories.append("")
                }.buttonStyle(MacIDEASecondaryButtonStyle())
                    .disabled(directoryIDs.count >= TerminalShellConfiguration.maximumVirtualEnvironmentDirectories)
            }.disabled(!settings.terminalConfiguration.detectVirtualEnvironment)
            Text("Directories are checked in order, relative to the terminal working directory. Existing shell environments are preserved.")
                .font(MacIDEATheme.smallFont).foregroundStyle(MacIDEATheme.secondaryText)
            Text("Available for interactive zsh and bash. Use deactivate to leave the environment. Restart keeps the original selection.")
                .font(MacIDEATheme.smallFont).foregroundStyle(MacIDEATheme.secondaryText)
        }
        .onChange(of: settings.terminalConfiguration.virtualEnvironmentDirectories.count) { count in
            if directoryIDs.count != count { directoryIDs = (0..<count).map { _ in UUID() } }
        }
    }

    private func directoryBinding(_ id: UUID) -> Binding<String> {
        Binding(get: {
            guard let index = directoryIDs.firstIndex(of: id),
                  settings.terminalConfiguration.virtualEnvironmentDirectories.indices.contains(index) else { return "" }
            return settings.terminalConfiguration.virtualEnvironmentDirectories[index]
        }, set: { value in
            guard let index = directoryIDs.firstIndex(of: id),
                  settings.terminalConfiguration.virtualEnvironmentDirectories.indices.contains(index) else { return }
            settings.terminalConfiguration.virtualEnvironmentDirectories[index] = value
        })
    }
}
