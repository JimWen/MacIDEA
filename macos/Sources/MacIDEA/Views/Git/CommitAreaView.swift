import SwiftUI
import MacIDEAGitModule

struct CommitAreaView: View {
    @ObservedObject var feature: GitFeatureModel
    @EnvironmentObject private var model: AppModel
    @State private var commitMessageFocused = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Toggle(isOn: $model.amendCommit) {
                    Text("Amend") + Text(" last commit").foregroundColor(MacIDEATheme.accent)
                }
                    .toggleStyle(.checkbox)
                    .macideaPointer()
                    .font(.system(size: MacIDEATheme.Commit.amendFontSize))
                MacIDEASystemIcon(systemImage: "clock", size: MacIDEATheme.Commit.actionIconSize)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Spacer()
                Button {
                    Task { await model.generateCommitMessage() }
                } label: {
                    HStack(spacing: 4) {
                        if model.isGeneratingCommitMessage {
                            ProgressView().controlSize(.mini)
                        } else {
                            MacIDEASystemIcon(systemImage: "wand.and.stars", size: MacIDEATheme.Commit.actionIconSize)
                        }
                        Text("AI")
                    }
                }
                .buttonStyle(
                    MacIDEASecondaryButtonStyle(
                        horizontalPadding: MacIDEATheme.Commit.compactButtonPadding,
                        height: MacIDEATheme.Commit.compactButtonHeight,
                        fontSize: MacIDEATheme.Commit.compactButtonFontSize
                    )
                )
                .disabled(
                    stagedChanges.isEmpty ||
                        feature.isLoadingDiff ||
                        model.isGeneratingCommitMessage
                )
                .help("Generate a commit message from staged diffs")
                Text("\(stagedChanges.count) staged")
                    .font(.system(size: MacIDEATheme.Commit.metadataFontSize))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }

            CommitMessageEditor(text: $model.commitMessage, focused: $commitMessageFocused)
            .frame(maxWidth: .infinity, minHeight: 50, maxHeight: .infinity, alignment: .topLeading)
            .macideaRoundedControlBackground(MacIDEATheme.editor)
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .strokeBorder(
                        commitMessageFocused ? MacIDEATheme.selection : MacIDEATheme.divider,
                        lineWidth: commitMessageFocused ? 2 : 1
                    )
                    .allowsHitTesting(false)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await model.commitStagedChanges() }
                } label: {
                    HStack(spacing: 6) {
                        if feature.isCommitting {
                            ProgressView().controlSize(.mini)
                        }
                        Text("Commit")
                    }
                }
                .buttonStyle(MacIDEAPrimaryButtonStyle())
                .disabled(!canCommit)

                Button("Commit and Push…") {
                    Task { await model.commitAndPushStagedChanges() }
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
                .disabled(!canCommit)

                Spacer(minLength: 0)
                Button {
                    model.showSettings(category: .ai)
                } label: {
                    MacIDEASystemIcon(systemImage: "gearshape")
                }
                .macideaIconButton()
                .help("Open AI & Commit settings")
            }
        }
        .padding(MacIDEATheme.Commit.panelPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(model.workbenchBackgroundFeature.hasImage ? Color.clear : MacIDEATheme.toolHeader)
        .confirmationDialog(
            "Replace current commit message?",
            isPresented: Binding(
                get: { model.pendingGeneratedCommitMessage != nil },
                set: { if !$0 { model.discardPendingGeneratedCommitMessage() } }
            ),
            titleVisibility: .visible
        ) {
            Button("Replace") {
                model.applyPendingGeneratedCommitMessage()
            }
            .macideaPointer()
            Button("Keep Current", role: .cancel) {
                model.discardPendingGeneratedCommitMessage()
            }
            .macideaPointer()
        } message: {
            Text("The generated message will replace the text currently in the editor.")
        }
    }

    private var stagedChanges: [GitChange] {
        feature.activeRepositoryChanges.filter(\.isStaged)
    }

    private var canCommit: Bool {
        !stagedChanges.isEmpty &&
            !model.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !feature.isCommitting
    }

}
