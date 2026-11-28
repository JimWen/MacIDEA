import SwiftUI
import MacIDEALocalHistoryModule

struct LocalHistoryView: View {
    @EnvironmentObject private var model: AppModel
    let request: LocalHistoryRequest
    @State private var isRestoreConfirmationPresented = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            HStack(spacing: 0) {
                historyList
                    .frame(width: 290)
                Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
                comparison
            }
        }
        .frame(minWidth: 980, minHeight: 620)
        .background(MacIDEATheme.window)
        .confirmationDialog(
            "Restore this version?",
            isPresented: $isRestoreConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Restore") {
                Task { await model.restoreSelectedLocalHistoryEntry() }
            }
            .macideaPointer()
            Button("Cancel", role: .cancel) {}
                .macideaPointer()
        } message: {
            Text("The current file will be saved to Local History before it is replaced.")
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(MacIDEATheme.accent)
            Text("Local History")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)
            Text(request.fileURL.lastPathComponent)
                .font(.system(size: 12))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Spacer()
            Button {
                Task { await model.refreshLocalHistory() }
            } label: {
                MacIDEASystemIcon(systemImage: "arrow.clockwise")
            }
            .macideaIconButton()
            .help("Refresh local history")
            Button("Restore") {
                isRestoreConfirmationPresented = true
            }
            .buttonStyle(.borderedProminent)
            .macideaPointer()
            .tint(MacIDEATheme.accent)
            .controlSize(.small)
            .disabled(model.selectedLocalHistoryEntry == nil)
            Button {
                model.localHistoryRequest = nil
            } label: {
                Image(systemName: "xmark")
            }
            .macideaIconButton()
            .help("Close")
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(MacIDEATheme.toolHeader)
    }

    private var historyList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Changes")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                Spacer()
                Text("\(model.localHistoryEntries.count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(MacIDEATheme.sidebar)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if model.isLoadingLocalHistory, model.localHistoryEntries.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.localHistoryEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.system(size: 28, weight: .light))
                    Text("No history recorded yet")
                }
                .font(MacIDEATheme.uiFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.localHistoryEntries) { entry in
                            Button {
                                model.selectLocalHistoryEntry(entry)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(LocalizedStringKey(entry.reason.title))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(MacIDEATheme.primaryText)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(entry.byteCount), countStyle: .file))
                                    }
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                .background(
                                    model.selectedLocalHistoryEntry?.id == entry.id
                                        ? MacIDEATheme.selection
                                        : Color.clear
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .macideaPointer()
                        }
                    }
                }
            }
        }
        .background(MacIDEATheme.sidebar)
    }

    private var comparison: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                versionHeader("Historical version", icon: "clock")
                Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
                versionHeader("Current version", icon: "doc.text")
            }
            .frame(height: 34)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if model.isLoadingLocalHistory {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.selectedLocalHistoryEntry == nil {
                Text("Select a history entry")
                    .font(MacIDEATheme.uiFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DiffPaneView(
                    rows: model.localHistoryDiffRows,
                    fileExtension: request.fileURL.pathExtension,
                    minimumWidth: 860
                )
            }
        }
        .background(MacIDEATheme.editor)
    }

    private func versionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Text(LocalizedStringKey(title))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .background(MacIDEATheme.window)
    }
}
