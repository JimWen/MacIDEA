import SwiftUI
import MacIDEAGitModule

struct GitFetchSettingsView: View {
    @Binding var options: GitFetchOptions

    var body: some View {
        MacIDEASettingsSection(
            "Fetch defaults",
            subtitle: "Set the defaults used by ordinary Fetch in every project."
        ) {
            GitFetchPolicyControls(options: $options)
            Text("Credentials use your existing Git helper and SSH configuration.")
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
            Button("Reset Fetch defaults") { options = GitFetchOptions() }
                .buttonStyle(MacIDEASecondaryButtonStyle())
        }
    }
}

struct GitFetchPolicyControls: View {
    @Binding var options: GitFetchOptions

    var body: some View {
        VStack(alignment: .leading, spacing: MacIDEASettingsLayout.sectionBodySpacing) {
            MacIDEASettingsFormRow("Prune") {
                MacIDEASettingsCheckbox(
                    isOn: $options.prune,
                    title: "Prune stale remote-tracking references"
                )
            }

            MacIDEASettingsFormRow("Fetch submodules") {
                MacIDEASettingsSelect(
                    selection: $options.submodules,
                    options: GitFetchSubmodules.allCases,
                    width: 280,
                    accessibilityLabel: "Fetch submodules",
                    title: \GitFetchSubmodules.settingsTitle
                )
            }

            MacIDEASettingsFormRow("Fetch tags") {
                MacIDEASettingsSelect(
                    selection: $options.tags,
                    options: GitFetchTags.allCases,
                    width: 280,
                    accessibilityLabel: "Fetch tags",
                    title: \GitFetchTags.settingsTitle
                )
            }
        }
        .onChange(of: options.tags) { tags in
            if tags == .prune { options.prune = true }
        }
        .onChange(of: options.prune) { prune in
            if !prune && options.tags == .prune { options.tags = .inherit }
        }
    }
}

private extension GitFetchSubmodules {
    var settingsTitle: String {
        switch self {
        case .inherit: "Use Git configuration"
        case .no: "Do not fetch submodules"
        case .onDemand: "Fetch submodules on demand"
        case .yes: "Fetch all submodules"
        }
    }
}

private extension GitFetchTags {
    var settingsTitle: String {
        switch self {
        case .inherit: "Use Git configuration"
        case .all: "Fetch all tags"
        case .none: "Do not fetch tags"
        case .prune: "Synchronize tags and remove local tags missing from the remote"
        }
    }
}
