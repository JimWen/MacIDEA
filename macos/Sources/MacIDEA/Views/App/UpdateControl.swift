import SwiftUI

struct UpdateControl: View {
    let compact: Bool

    @EnvironmentObject private var updateChecker: UpdateChecker
    @State private var isDetailsPresented = false

    init(compact: Bool = false) {
        self.compact = compact
    }

    var body: some View {
        Group {
            switch updateChecker.status {
            case .available(let version, _):
                Button {
                    isDetailsPresented = true
                } label: {
                    if updateChecker.isPreview {
                        Label("Preview Update", systemImage: "arrow.down.circle.fill")
                    } else {
                        Label(compact ? "Update \(version)" : "Update to \(version)",
                              systemImage: "arrow.down.circle.fill")
                    }
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
            case .checking:
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking for updates…")
                }
                .foregroundStyle(MacIDEATheme.secondaryText)
            case .downloading(let version, let progress):
                HStack(spacing: 6) {
                    if let fractionCompleted = progress.fractionCompleted {
                        ProgressView(value: fractionCompleted)
                            .frame(width: compact ? 64 : 92)
                        Text("\(progress.percentage ?? 0)%")
                            .monospacedDigit()
                    } else {
                        ProgressView()
                            .controlSize(.small)
                        Text("Preparing…")
                    }
                    if !compact {
                        Text("Downloading \(version)…")
                    }
                }
                .foregroundStyle(MacIDEATheme.secondaryText)
            case .waitingForTermination:
                Button {
                    Task { await updateChecker.retryInstallation() }
                } label: {
                    Label("Continue Installation", systemImage: "arrow.clockwise")
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
            case .installing(let version):
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                    Text(compact ? "Installing…" : "Installing update \(version)…")
                }
                .foregroundStyle(MacIDEATheme.secondaryText)
            case .failed(_, let message):
                Button {
                    if updateChecker.updateInfo != nil {
                        isDetailsPresented = true
                    } else {
                        checkForUpdates()
                    }
                } label: {
                    Label(compact ? "Update failed" : "Retry update", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(MacIDEATheme.warning)
                .help(message)
            case .idle, .upToDate:
                Button {
                    checkForUpdates()
                } label: {
                    Label("Check for Updates", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .foregroundStyle(MacIDEATheme.secondaryText)
            }
        }
        .font(.system(size: compact ? 11.5 : 10.5, weight: .medium))
        .macideaPointer()
        .sheet(isPresented: $isDetailsPresented) {
            UpdateDetailsView()
                .environmentObject(updateChecker)
        }
    }

    private func checkForUpdates() {
        Task { await updateChecker.checkForUpdates(manual: true) }
    }
}

private struct UpdateDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var updateChecker: UpdateChecker

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(updateChecker.isPreview ? "Preview Update" : "Software Update"))
                        .font(.system(size: 16, weight: .semibold))
                    if let updateInfo = updateChecker.updateInfo {
                        if updateInfo.isPreview {
                            Text("Build \(updateInfo.currentBuild ?? "") → \(updateInfo.targetBuild ?? "")")
                                .font(MacIDEATheme.smallFont)
                                .foregroundStyle(MacIDEATheme.secondaryText)
                        } else {
                            Text("MacIDEA \(updateInfo.currentVersion) → \(updateInfo.targetVersion)")
                                .font(MacIDEATheme.smallFont)
                                .foregroundStyle(MacIDEATheme.secondaryText)
                        }
                        if let releaseDate = updateInfo.releaseDate {
                            Group {
                                if updateInfo.isPreview {
                                    Text("Built \(formattedDate(releaseDate))")
                                } else {
                                    Text("Released \(formattedDate(releaseDate))")
                                }
                            }
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                        }
                    }
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .macideaIconButton()
                .help("Close")
            }
            .padding(16)

            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let updateInfo = updateChecker.updateInfo {
                        if updateInfo.isPreview {
                            Text("This preview contains changes that have not been officially released and may be unstable.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            let releaseNotes = updateInfo.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            Text("Release notes")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                            Text(releaseNotes.isEmpty ? "Release notes are not included with this update." : releaseNotes)
                                .font(.system(size: 12.5))
                                .foregroundStyle(MacIDEATheme.primaryText)
                                .textSelection(.enabled)
                        }

                        statusContent()
                    }
                }
                .padding(16)
            }
            .frame(minHeight: updateChecker.isPreview ? 64 : 180, maxHeight: updateChecker.isPreview ? 100 : 360)

            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                Button("Open Release Page") {
                    updateChecker.openRelease(updateChecker.updateInfo?.releaseURL)
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())

                HStack(spacing: 10) {
                    Spacer()
                    if case .available = updateChecker.status {
                        Button("Later") {
                            updateChecker.remindLater()
                            dismiss()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                        Button(LocalizedStringKey(updateChecker.isPreview ? "Skip Build" : "Skip Version")) {
                            updateChecker.skipVersion()
                            dismiss()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                        Button(LocalizedStringKey(updateChecker.isPreview ? "Install Preview" : "Install")) {
                            dismiss()
                            Task { await updateChecker.installAvailableUpdate() }
                        }
                        .buttonStyle(MacIDEAPrimaryButtonStyle())
                    } else if case .failed = updateChecker.status {
                        Button("Retry") {
                            dismiss()
                            Task { await updateChecker.retryInstallation() }
                        }
                        .buttonStyle(MacIDEAPrimaryButtonStyle())
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 560)
        .background(MacIDEATheme.popupBackground)
    }

    private func formattedDate(_ value: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: value) else { return value }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private func statusContent() -> some View {
        switch updateChecker.status {
        case .downloading(_, let progress):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fractionCompleted ?? 0)
                Text("Downloading update… \(progress.byteCountDescription)")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
        case .waitingForTermination:
            Button("Continue Installation") {
                dismiss()
                Task { await updateChecker.retryInstallation() }
            }
            .buttonStyle(MacIDEASecondaryButtonStyle())
        case .installing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing update…")
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
        case .failed(_, let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(MacIDEATheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }
}
