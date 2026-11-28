import SwiftUI
import MacIDEAGitModule

/// Read-only commit diff opened from the changed-files pane of Git Log.
/// Working-tree diffs keep using DiffReviewView because they expose stage and
/// discard actions; historical commit diffs deliberately do not.
struct GitCommitDiffReviewView: View {
    @EnvironmentObject private var model: AppModel
    let context: GitCommitDiffContext

    @State private var highlightsWords = true
    @State private var selectedDifferenceIndex = 0

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                diffTab
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                toolbar(proxy: proxy)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                versionHeader
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

                if model.isLoadingDiff {
                    VStack(spacing: 9) {
                        ProgressView().controlSize(.small)
                        Text("Loading commit diff…")
                    }
                    .font(MacIDEATheme.uiFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.diffRows.isEmpty {
                    VStack(spacing: 9) {
                        Image(systemName: "doc.richtext")
                            .font(.system(size: 30, weight: .light))
                        Text("No textual diff available")
                    }
                    .font(MacIDEATheme.uiFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    diffContent(proxy: proxy)
                }
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.editor)
        .onChange(of: model.diffRows.count) { _ in
            selectedDifferenceIndex = 0
        }
    }

    private var diffTab: some View {
        HStack(spacing: 7) {
            MacIDEASystemIcon(systemImage: "doc.text", size: 14)
                .foregroundStyle(fileIconColor)
            Text((context.file.path as NSString).lastPathComponent)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .lineLimit(1)

            statusBadge

            Text("COMMIT DIFF")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(MacIDEATheme.accent)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(MacIDEATheme.accent.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 4))

            Spacer()

            Button {
                model.closeGitCommitDiff()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .macideaIconButton()
            .help("Close diff")
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(height: 34)
        .macideaWorkbenchSurface(MacIDEATheme.sidebar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MacIDEATheme.accent).frame(height: 2)
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: context.kind.symbol)
                .font(.system(size: 8, weight: .bold))
            Text(LocalizedStringKey(context.kind.title.uppercased()))
                .font(.system(size: 8.5, weight: .bold))
        }
        .foregroundStyle(changeKindColor)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(changeKindColor.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func toolbar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 4) {
            Button {
                navigateDifference(by: -1, proxy: proxy)
            } label: {
                Image(systemName: "arrow.up")
            }
            .macideaIconButton()
            .disabled(differenceStarts.isEmpty)
            .help("Previous difference")

            Button {
                navigateDifference(by: 1, proxy: proxy)
            } label: {
                Image(systemName: "arrow.down")
            }
            .macideaIconButton()
            .disabled(differenceStarts.isEmpty)
            .help("Next difference")

            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(width: 1, height: 22)
                .padding(.horizontal, 4)

            Text(context.commit.shortHash)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(MacIDEATheme.accent)
            Text(context.commit.subject)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .lineLimit(1)

            Spacer()

            Button {
                highlightsWords.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: highlightsWords ? "checkmark.square.fill" : "square")
                    Text("Highlight words")
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(MacIDEATheme.raised.opacity(0.58))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .macideaPointer()

            Text("Read-only")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .padding(.horizontal, 7)
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
    }

    private var versionHeader: some View {
        HStack(spacing: 0) {
            versionLabel("Parent version", path: context.path)
            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(width: 1)
            versionLabel("Commit version", path: context.path)
        }
        .frame(height: 34)
        .background(MacIDEATheme.window)
    }

    private func versionLabel(_ title: String, path: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "doc.text")
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Text(LocalizedStringKey(title))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
            Text(path)
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
    }

    private func diffContent(proxy: ScrollViewProxy) -> some View {
        GeometryReader { geometry in
            let usesSinglePane = context.kind == .added || context.kind == .deleted
            let contentWidth = DiffLayoutMetrics.contentWidth(
                rows: model.diffRows,
                viewportWidth: geometry.size.width,
                minimumWidth: usesSinglePane ? 680 : 980,
                paneCount: usesSinglePane ? 1 : 2
            )

            let kinds = model.diffRows.map(\.kind)
            if usesSinglePane {
                ScrollView(.horizontal) {
                    ScrollView(.vertical) {
                        let contentHeight = max(
                            DiffLayoutMetrics.contentHeight(rows: model.diffRows, kinds: kinds),
                            geometry.size.height
                        )
                        LazyVStack(spacing: 0) {
                            ForEach(model.diffRows, id: \.id) { row in
                                diffRowView(for: row, contentWidth: contentWidth)
                            }
                        }
                        .textSelection(.enabled)
                        .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
                    }
                    .frame(width: contentWidth, height: geometry.size.height, alignment: .topLeading)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .background(MacIDEATheme.editor)
            } else {
                let displayRows = model.diffRows.enumerated().map {
                    DiffDisplayRow.row($0.element, index: $0.offset)
                }
                DiffSplitPaneView(
                    displayRows: displayRows,
                    kinds: kinds,
                    fileExtension: context.url.pathExtension,
                    contentWidth: contentWidth,
                    viewportWidth: geometry.size.width,
                    minimumHeight: geometry.size.height,
                    highlightsWords: highlightsWords,
                    selectedRowIDs: Set(differenceIndexByRow.compactMap { entry in
                        entry.value == selectedDifferenceIndex ? entry.key : nil
                    }),
                    onExpand: { _ in }
                )
                .frame(width: geometry.size.width, height: geometry.size.height)
                .background(MacIDEATheme.editor)
            }
        }
    }

    @ViewBuilder
    private func diffRowView(for row: DiffRow, contentWidth: CGFloat) -> some View {
        let differenceIndex = differenceIndexByRow[row.id]
        if context.kind == .added || context.kind == .deleted {
            SingleFileDiffRowView(
                row: row,
                changeKind: context.kind,
                fileExtension: context.url.pathExtension,
                isSelectedDifference: differenceIndex == selectedDifferenceIndex
            )
            .id(row.id)
        }
    }

    private var differenceStarts: [DiffRowID] {
        var result: [DiffRowID] = []
        var insideDifference = false
        for row in model.diffRows {
            let isDifference = row.kind.isCommitDifference
            if isDifference && !insideDifference {
                result.append(row.id)
            }
            insideDifference = isDifference
        }
        return result
    }

    private var differenceIndexByRow: [DiffRowID: Int] {
        var result: [DiffRowID: Int] = [:]
        var currentIndex = -1
        var insideDifference = false
        for row in model.diffRows {
            let isDifference = row.kind.isCommitDifference
            if isDifference && !insideDifference {
                currentIndex += 1
            }
            if isDifference {
                result[row.id] = currentIndex
            }
            insideDifference = isDifference
        }
        return result
    }

    private func navigateDifference(by offset: Int, proxy: ScrollViewProxy) {
        let starts = differenceStarts
        guard !starts.isEmpty else { return }
        let current = min(max(selectedDifferenceIndex, 0), starts.count - 1)
        let next = (current + offset + starts.count) % starts.count
        selectedDifferenceIndex = next
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo(starts[next], anchor: .center)
        }
    }

    private var changeKindColor: Color {
        switch context.kind {
        case .added: MacIDEATheme.success
        case .modified: MacIDEATheme.warning
        case .deleted: .red.opacity(0.86)
        case .moved: MacIDEATheme.accent
        case .copied: Color(red: 0.46, green: 0.72, blue: 0.92)
        case .conflicted: .red
        }
    }

    private var fileIconColor: Color {
        switch context.url.pathExtension.lowercased() {
        case "swift": .orange
        case "java", "kt", "kts": Color(red: 0.42, green: 0.66, blue: 0.95)
        case "js", "jsx", "ts", "tsx": .yellow
        default: MacIDEATheme.accent
        }
    }
}

private extension DiffRowKind {
    var isCommitDifference: Bool {
        switch self {
        case .changed, .addition, .removal: true
        case .context, .information: false
        }
    }
}
