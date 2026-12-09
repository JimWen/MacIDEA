import SwiftUI
import MacIDEAGitModule

struct GitIdentitySettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var feature: GitFeatureModel?

    var body: some View {
        Group {
            if let feature {
                GitIdentitySettingsPane(feature: feature, editor: feature.identitySettings)
            } else {
                MacIDEASettingsSection("Commit identity") {
                    Text("Open a project to configure Git identity.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
            }
        }
        .task(id: model.workspaceURL) {
            feature = await model.activateGitModule()
        }
    }
}

private struct GitIdentitySettingsPane: View {
    @ObservedObject var feature: GitFeatureModel
    @ObservedObject var editor: GitRepositorySetupFeatureModel
    @State private var scope = GitIdentityScope.local

    var body: some View {
        MacIDEASettingsSection(
            "Commit identity",
            subtitle: "Git records this name and email in new commits. These settings do not change existing commits."
        ) {
            MacIDEASettingsFormRow(
                "Configuration scope",
                helpText: scope == .global
                    ? LocalizedStringKey("Global identity applies to other repositories unless they override it.")
                    : LocalizedStringKey("Repository identity overrides inherited global values. Clear an override to use inherited settings.")
            ) {
                MacIDEASettingsSegmentedControl(
                    selection: $scope,
                    options: GitIdentityScope.allCases,
                    width: 320,
                    title: { $0 == .local ? "Current repository" : "Global Git configuration" }
                )
                .disabled(editor.isBusy)
            }

            if let root = feature.repositorySetupRoot {
                MacIDEASettingsFormRow("Repository") {
                    Text(verbatim: root.path)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(root.path)
                }

                if editor.state?.isRepository == false && scope == .local {
                    Label("Initialize this project from Git before saving repository-specific identity.", systemImage: "exclamationmark.triangle")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.warning)
                }

                identityField(
                    .name,
                    title: "Committer name",
                    draft: $editor.name,
                    configured: editor.state?.configuredName,
                    effective: editor.state?.effectiveName
                )
                identityField(
                    .email,
                    title: "Committer email",
                    draft: $editor.email,
                    configured: editor.state?.configuredEmail,
                    effective: editor.state?.effectiveEmail
                )

                Text("Save each field separately. Switching scope reloads the saved values.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                HStack(spacing: 10) {
                    Button("Reload Git Configuration") {
                        Task { await editor.load(at: root, scope: scope) }
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                    .disabled(editor.isBusy)

                    if editor.isBusy {
                        ProgressView().controlSize(.small)
                    }
                }
            } else {
                Text("Open a project to configure Git identity.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }

            if let error = editor.errorMessage {
                Text(error)
                    .foregroundStyle(MacIDEATheme.error)
                    .font(MacIDEATheme.smallFont)
                    .textSelection(.enabled)
            }
        }
        .task(id: "\(feature.repositorySetupRoot?.path ?? "")|\(scope.rawValue)") {
            await editor.load(at: feature.repositorySetupRoot, scope: scope)
        }
    }

    private func identityField(
        _ field: GitIdentityField,
        title: LocalizedStringKey,
        draft: Binding<String>,
        configured: String?,
        effective: String?
    ) -> some View {
        MacIDEASettingsFormRow(title) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField(title, text: draft)
                        .macideaSettingsTextField()
                    Button("Save") { save(field) }
                        .buttonStyle(MacIDEAPrimaryButtonStyle(
                            backgroundColor: MacIDEATheme.settingsPrimaryAction,
                            restingOpacity: 1
                        ))
                        .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.wrappedValue == configured)
                    Button("Clear Override") { save(field, clear: true) }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                        .disabled(configured == nil)
                }
                .disabled(editor.isBusy || editor.state == nil || (scope == .local && editor.state?.isRepository != true))

                HStack(spacing: 10) {
                    if let effective, !effective.isEmpty {
                        Text("Effective value: \(effective)")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                    } else {
                        Text("No effective value configured")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.warning)
                    }
                    if editor.savedField == field {
                        Text("Git configuration saved")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.accent)
                    }
                }
            }
        }
    }

    private func save(_ field: GitIdentityField, clear: Bool = false) {
        Task {
            await feature.saveGitIdentity(field, clear: clear)
            if editor.errorMessage == nil { await feature.refreshGitHistory() }
        }
    }
}
