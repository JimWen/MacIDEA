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
                Text("Open a project to configure Git identity.").foregroundStyle(MacIDEATheme.secondaryText)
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
        VStack(alignment: .leading, spacing: 18) {
            Text("Commit identity").font(.system(size: 15, weight: .semibold))
            Text("Git records this name and email in new commits. These settings do not change existing commits.")
                .font(MacIDEATheme.smallFont).foregroundStyle(MacIDEATheme.secondaryText)
            Picker("Configuration scope", selection: $scope) {
                Text("Current repository").tag(GitIdentityScope.local)
                Text("Global Git configuration").tag(GitIdentityScope.global)
            }.pickerStyle(.segmented).disabled(editor.isBusy)
            Text(scope == .global
                 ? LocalizedStringKey("Global identity applies to other repositories unless they override it.")
                 : LocalizedStringKey("Repository identity overrides inherited global values. Clear an override to use inherited settings."))
                .font(MacIDEATheme.smallFont).foregroundStyle(MacIDEATheme.secondaryText)
            if let root = feature.repositorySetupRoot {
                Text(root.path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                if editor.state?.isRepository == false && scope == .local {
                    Text("Initialize this project from Git before saving repository-specific identity.")
                        .foregroundStyle(MacIDEATheme.warning).font(MacIDEATheme.smallFont)
                }
                identityField(.name, title: "Committer name", draft: $editor.name,
                              configured: editor.state?.configuredName, effective: editor.state?.effectiveName)
                identityField(.email, title: "Committer email", draft: $editor.email,
                              configured: editor.state?.configuredEmail, effective: editor.state?.effectiveEmail)
                Text("Save each field separately. Switching scope reloads the saved values.")
                    .font(MacIDEATheme.smallFont).foregroundStyle(MacIDEATheme.secondaryText)
                Button("Reload Git Configuration") { Task { await editor.load(at: root, scope: scope) } }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                    .disabled(editor.isBusy)
            } else {
                Text("Open a project to configure Git identity.").foregroundStyle(MacIDEATheme.secondaryText)
            }
            if editor.isBusy { ProgressView().controlSize(.small) }
            if let error = editor.errorMessage {
                Text(error).foregroundStyle(MacIDEATheme.error).font(MacIDEATheme.smallFont).textSelection(.enabled)
            }
        }
        .task(id: "\(feature.repositorySetupRoot?.path ?? "")|\(scope.rawValue)") {
            await editor.load(at: feature.repositorySetupRoot, scope: scope)
        }
    }

    private func identityField(_ field: GitIdentityField, title: LocalizedStringKey,
                               draft: Binding<String>, configured: String?, effective: String?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12, weight: .medium))
            HStack {
                TextField(title, text: draft).textFieldStyle(.roundedBorder)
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
            if let effective, !effective.isEmpty {
                Text("Effective value: \(effective)").font(.system(size: 11)).foregroundStyle(MacIDEATheme.secondaryText)
            } else {
                Text("No effective value configured").font(.system(size: 11)).foregroundStyle(MacIDEATheme.warning)
            }
            if editor.savedField == field {
                Text("Git configuration saved").font(.system(size: 11)).foregroundStyle(MacIDEATheme.accent)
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
