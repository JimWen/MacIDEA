import SwiftUI
import MacIDEAGitModule

struct GitRepositoryEmptyView: View {
    @ObservedObject var feature: GitFeatureModel
    @ObservedObject var setup: GitRepositorySetupFeatureModel
    let openSettings: () -> Void
    let openChanges: () -> Void
    var openConsole: (() -> Void)? = nil
    @State private var confirmsInitialization = false

    var body: some View {
        VStack(spacing: 12) {
            MacIDEASystemIcon(systemImage: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 27, weight: .light))
            if setup.isBusy {
                ProgressView().controlSize(.small)
                Text("Checking Git repository…")
            } else if let state = setup.state {
                if !state.isRepository {
                    Text("This project is not a Git repository")
                    Text("Initialize Git to track changes and create your first commit.").font(MacIDEATheme.smallFont)
                    Button("Initialize Git Repository…") { confirmsInitialization = true }
                        .buttonStyle(.borderedProminent).macideaPointer()
                } else if !state.hasCommits {
                    Text("This branch has no commits yet")
                    if let branch = state.branch { Text("Branch: \(branch)").font(MacIDEATheme.smallFont) }
                    Text("Stage your files in Changes, enter a commit message, and create the first commit.")
                        .font(MacIDEATheme.smallFont)
                    Button("Open Changes") { openChanges() }.buttonStyle(.borderedProminent).macideaPointer()
                } else {
                    Text("No commits match this view")
                }
                if let openConsole {
                    Button("Open Git Console", action: openConsole).macideaPointer()
                }
                if !state.isRepository {
                    Button("Open Git Settings") { openSettings() }.macideaPointer()
                }
            } else if feature.repositorySetupRoot == nil {
                Text("Open a project to use Git")
            }
            if let error = setup.errorMessage {
                Text(LocalizedStringKey(error)).font(MacIDEATheme.smallFont).foregroundStyle(MacIDEATheme.error).textSelection(.enabled)
                Button("Retry") { Task { await setup.load(at: feature.repositorySetupRoot) } }.macideaPointer()
            }
        }
        .font(MacIDEATheme.uiFont).foregroundStyle(MacIDEATheme.secondaryText)
        .multilineTextAlignment(.center).padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(feature.repositorySetupRoot?.path ?? "")|\(feature.gitCommitsVersion)") {
            await setup.load(at: feature.repositorySetupRoot)
        }
        .confirmationDialog("Initialize Git in this project folder?", isPresented: $confirmsInitialization, titleVisibility: .visible) {
            Button("Initialize Git Repository") {
                Task {
                    if await feature.initializeGitRepository() { await feature.refreshGit() }
                }
            }
        } message: {
            Text("Files will stay unchanged. Nothing will be staged or committed automatically.")
        }
    }
}
