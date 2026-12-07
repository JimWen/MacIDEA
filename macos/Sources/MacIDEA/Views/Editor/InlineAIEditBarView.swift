import MacIDEACoreContracts
import SwiftUI

/// Floating `⌘K` inline AI edit overlay mounted alongside `FindBarOverlay` in `EditorAreaView`.
/// Zero layout or render overhead when `feature.isPresented == false`.
struct InlineAIEditOverlay: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var feature: InlineAIEditFeatureModel

    var body: some View {
        if feature.isPresented {
            InlineAIEditBarView(feature: feature)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct InlineAIEditBarView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var feature: InlineAIEditFeatureModel
    @FocusState private var isPromptFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            promptInputRow
            if case .error(let message) = feature.phase {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(MacIDEATheme.error)
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacIDEATheme.error)
                        .lineLimit(3)
                }
            }
            if !feature.diffLines.isEmpty {
                diffPreviewSection
            }
            footerRow
        }
        .padding(10)
        .frame(maxWidth: 640)
        .background(MacIDEATheme.raised)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
        .padding(.top, 10)
        .padding(.horizontal, 16)
        .onAppear {
            isPromptFocused = true
        }
        .onExitCommand {
            model.dismissInlineAIEdit()
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(MacIDEATheme.accent)
            Text("Inline AI Edit")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)
            if let target = feature.target {
                Text(verbatim: "\(target.relativePath):\(target.startLineOneBased)-\(target.endLineOneBased)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if feature.phase == .streaming {
                ProgressView()
                    .controlSize(.small)
                Text("Streaming…")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            Button {
                model.dismissInlineAIEdit()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .buttonStyle(.plain)
            .macideaPointer()
            .help("Dismiss (Esc)")
        }
    }

    private var promptInputRow: some View {
        HStack(spacing: 6) {
            TextField("Describe the edit… (e.g., add error handling, refactor to helper)", text: $feature.instruction)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(MacIDEATheme.primaryText)
                .focused($isPromptFocused)
                .onSubmit {
                    if feature.phase == .previewReady {
                        Task { await model.applyInlineAIEditProposal() }
                    } else {
                        model.submitInlineAIEdit()
                    }
                }

            if feature.phase == .streaming {
                Button {
                    feature.cancelStreaming()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 24, height: 22)
                        .background(MacIDEATheme.error)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help("Stop streaming")
            } else {
                let canRun = !feature.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    model.submitInlineAIEdit()
                } label: {
                    Text("Generate")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(canRun ? MacIDEATheme.accent : MacIDEATheme.tertiaryText.opacity(0.4))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .disabled(!canRun)
                .macideaPointer()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(MacIDEATheme.inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        )
    }

    private var diffPreviewSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Preview Diff")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                if feature.additions > 0 {
                    Text(verbatim: "+\(feature.additions)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.success)
                }
                if feature.deletions > 0 {
                    Text(verbatim: "-\(feature.deletions)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.error)
                }
                Spacer()
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(feature.diffLines) { line in
                        HStack(spacing: 6) {
                            Text(verbatim: prefixSymbol(for: line.kind))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(prefixColor(for: line.kind))
                                .frame(width: 12, alignment: .center)
                            Text(verbatim: line.text)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.primaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(rowBackground(for: line.kind))
                    }
                }
            }
            .frame(maxHeight: 200)
            .background(MacIDEATheme.editor)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(MacIDEATheme.divider, lineWidth: 1)
            )
        }
    }

    private var footerRow: some View {
        HStack(spacing: 8) {
            Text("⌘K inline edit · ⌘Z undoes applied change")
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.tertiaryText)
            Spacer(minLength: 4)
            if feature.phase == .previewReady {
                Button("Discard") {
                    model.dismissInlineAIEdit()
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())

                Button("Apply Edit") {
                    Task { await model.applyInlineAIEditProposal() }
                }
                .buttonStyle(MacIDEAPrimaryButtonStyle(
                    backgroundColor: MacIDEATheme.settingsPrimaryAction,
                    restingOpacity: 1,
                    horizontalPadding: 11,
                    height: 24,
                    fontSize: 11.5
                ))
                .keyboardShortcut(.return, modifiers: [.command])
            }
        }
    }

    private func prefixSymbol(for kind: InlineAIDiffLine.Kind) -> String {
        switch kind {
        case .context: " "
        case .removed: "-"
        case .added: "+"
        }
    }

    private func prefixColor(for kind: InlineAIDiffLine.Kind) -> Color {
        switch kind {
        case .context: MacIDEATheme.tertiaryText
        case .removed: MacIDEATheme.error
        case .added: MacIDEATheme.success
        }
    }

    private func rowBackground(for kind: InlineAIDiffLine.Kind) -> Color {
        switch kind {
        case .context: Color.clear
        case .removed: MacIDEATheme.error.opacity(0.14)
        case .added: MacIDEATheme.success.opacity(0.14)
        }
    }
}
