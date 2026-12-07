import MacIDEAGitModule
import SwiftUI

private struct FileComparisonDerivedCache {
    var sessionID: UUID?
    var collapsesUnchanged = true
    var expandedRegionIDs: Set<String> = []
    var searchQuery = ""
    var rowKinds: [DiffRowKind] = []
    var differenceStarts: [DiffRowID] = []
    var searchMatchIDs: [DiffRowID] = []
    var searchMatchIDSet: Set<DiffRowID> = []
    var displayRows: [DiffDisplayRow] = []
    var estimatedContentWidth: CGFloat = 600

    mutating func rebuild(
        session: FileComparisonSession,
        collapsesUnchanged: Bool,
        expandedRegionIDs: Set<String>,
        searchQuery: String
    ) {
        let sessionChanged = self.sessionID != session.id
        if sessionChanged {
            self.sessionID = session.id
            var starts: [DiffRowID] = []
            var previousChanged = false
            var longestLine = 0
            for row in session.rows {
                let isChanged = row.kind != .context
                if isChanged && !previousChanged {
                    starts.append(row.id)
                }
                previousChanged = isChanged
                longestLine = max(longestLine, row.left?.count ?? 0, row.rightText?.count ?? 0)
            }
            self.differenceStarts = starts
            self.estimatedContentWidth = CGFloat(longestLine) * 8.2 * 2 + 180
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if sessionChanged || self.searchQuery != trimmedQuery {
            self.searchQuery = trimmedQuery
            if trimmedQuery.isEmpty {
                self.searchMatchIDs = []
                self.searchMatchIDSet = []
            } else {
                let matches = session.rows.compactMap { row -> DiffRowID? in
                    let leftMatches = row.left?.localizedCaseInsensitiveContains(trimmedQuery) == true
                    let rightMatches = row.rightText?.localizedCaseInsensitiveContains(trimmedQuery) == true
                    return (leftMatches || rightMatches) ? row.id : nil
                }
                self.searchMatchIDs = matches
                self.searchMatchIDSet = Set(matches)
            }
        }

        if sessionChanged
            || self.collapsesUnchanged != collapsesUnchanged
            || self.expandedRegionIDs != expandedRegionIDs
            || !trimmedQuery.isEmpty {
            self.collapsesUnchanged = collapsesUnchanged
            self.expandedRegionIDs = expandedRegionIDs
            if collapsesUnchanged {
                self.displayRows = DiffCollapse.plan(
                    rows: session.rows,
                    expandedRegionIDs: expandedRegionIDs,
                    pinnedRowIDs: searchMatchIDSet
                )
            } else {
                self.displayRows = session.rows.enumerated().map {
                    DiffDisplayRow.row($0.element, index: $0.offset)
                }
            }
            self.rowKinds = self.displayRows.map { displayRow in
                switch displayRow {
                case let .row(row, _): row.kind
                case .collapsed: DiffRowKind.information
                }
            }
        }
    }
}

struct FileComparisonView: View {
    @EnvironmentObject private var model: AppModel
    let session: FileComparisonSession

    @State private var highlightsWords = true
    @State private var collapsesUnchangedRegions = true
    @State private var expandedCollapseRegionIDs: Set<String> = []
    @State private var selectedDifferenceIndex = 0
    @State private var diffSearchQuery = ""
    @State private var selectedDiffSearchIndex = 0
    @State private var cache = FileComparisonDerivedCache()
    @FocusState private var diffSearchFocused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                headerTab
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                toolbar(proxy: proxy)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                sideHeaders
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

                if session.rows.isEmpty {
                    emptyState
                } else {
                    contentView
                }
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.editor)
        .onAppear { rebuildCache() }
        .onChange(of: session.id) { _ in
            expandedCollapseRegionIDs.removeAll()
            selectedDifferenceIndex = 0
            selectedDiffSearchIndex = 0
            rebuildCache()
        }
        .onChange(of: diffSearchQuery) { _ in
            selectedDiffSearchIndex = 0
            rebuildCache()
        }
        .onChange(of: collapsesUnchangedRegions) { _ in rebuildCache() }
        .onChange(of: expandedCollapseRegionIDs) { _ in rebuildCache() }
    }

    private func rebuildCache() {
        cache.rebuild(
            session: session,
            collapsesUnchanged: collapsesUnchangedRegions,
            expandedRegionIDs: expandedCollapseRegionIDs,
            searchQuery: diffSearchQuery
        )
    }

    private var headerTab: some View {
        HStack(spacing: 7) {
            MacIDEASystemIcon(systemImage: "arrow.left.arrow.right")
                .font(.system(size: 11.5))
                .foregroundStyle(MacIDEATheme.accent)
            Text(session.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .lineLimit(1)
            Text("COMPARE")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(MacIDEATheme.accent)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(MacIDEATheme.accent.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            if cache.differenceStarts.isEmpty {
                Text("IDENTICAL")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(MacIDEATheme.success)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(MacIDEATheme.success.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            Spacer()
            Button {
                model.closeFileComparison()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .macideaIconButton()
            .help("Close comparison")
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(height: 34)
        .macideaWorkbenchSurface(MacIDEATheme.sidebar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MacIDEATheme.accent).frame(height: 2)
        }
    }

    private func toolbar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 6) {
            Button {
                navigateDifference(by: -1, proxy: proxy)
            } label: {
                Image(systemName: "arrow.up")
            }
            .macideaIconButton()
            .disabled(cache.differenceStarts.isEmpty)
            .help("Previous difference")

            Button {
                navigateDifference(by: 1, proxy: proxy)
            } label: {
                Image(systemName: "arrow.down")
            }
            .macideaIconButton()
            .disabled(cache.differenceStarts.isEmpty)
            .help("Next difference")

            Rectangle().fill(MacIDEATheme.divider).frame(width: 1, height: 14)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                TextField("Find in diff", text: $diffSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .frame(width: 140)
                    .focused($diffSearchFocused)
                    .onSubmit { navigateSearch(by: 1, proxy: proxy) }
                if !diffSearchQuery.isEmpty {
                    Text(cache.searchMatchIDs.isEmpty ? "0/0" : "\(selectedDiffSearchIndex + 1)/\(cache.searchMatchIDs.count)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                    Button { diffSearchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .macideaPointer()
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(MacIDEATheme.raised)
            .clipShape(RoundedRectangle(cornerRadius: 5))

            Rectangle().fill(MacIDEATheme.divider).frame(width: 1, height: 14)

            Button {
                highlightsWords.toggle()
            } label: {
                Label("Highlight words", systemImage: "text.magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(highlightsWords ? MacIDEATheme.subtleSelection : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .macideaPointer()

            Button {
                collapsesUnchangedRegions.toggle()
            } label: {
                Label("Collapse unchanged", systemImage: "rectangle.compress.vertical")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(collapsesUnchangedRegions ? MacIDEATheme.subtleSelection : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .macideaPointer()

            Spacer()

            Text("\(cache.differenceStarts.count) differences")
                .font(.system(size: 11.5))
                .foregroundStyle(MacIDEATheme.secondaryText)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
    }

    private var sideHeaders: some View {
        HStack(spacing: 0) {
            Text(session.leftTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
            Text(session.rightTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 26)
        .macideaWorkbenchSurface(MacIDEATheme.raised)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 24))
                .foregroundStyle(MacIDEATheme.success)
            Text("Files are identical")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var contentView: some View {
        GeometryReader { geometry in
            let viewportWidth = max(geometry.size.width, 1)
            let contentWidth = max(viewportWidth, cache.estimatedContentWidth)
            DiffSplitPaneView(
                displayRows: cache.displayRows,
                kinds: cache.rowKinds,
                fileExtension: session.fileExtension,
                contentWidth: contentWidth,
                viewportWidth: viewportWidth,
                minimumHeight: geometry.size.height,
                highlightsWords: highlightsWords,
                selectedRowIDs: [],
                searchMatchIDs: cache.searchMatchIDSet,
                currentSearchMatchID: currentSearchMatchID,
                onExpand: { region in
                    expandedCollapseRegionIDs.insert(region.id)
                },
                rowOverlay: { _, _ in EmptyView() }
            )
        }
    }

    private var currentSearchMatchID: DiffRowID? {
        guard !cache.searchMatchIDs.isEmpty else { return nil }
        return cache.searchMatchIDs[min(selectedDiffSearchIndex, cache.searchMatchIDs.count - 1)]
    }

    private func navigateDifference(by delta: Int, proxy: ScrollViewProxy) {
        guard !cache.differenceStarts.isEmpty else { return }
        let count = cache.differenceStarts.count
        selectedDifferenceIndex = (selectedDifferenceIndex + delta + count) % count
        proxy.scrollTo(cache.differenceStarts[selectedDifferenceIndex], anchor: .center)
    }

    private func navigateSearch(by delta: Int, proxy: ScrollViewProxy) {
        guard !cache.searchMatchIDs.isEmpty else { return }
        let count = cache.searchMatchIDs.count
        selectedDiffSearchIndex = (selectedDiffSearchIndex + delta + count) % count
        proxy.scrollTo(cache.searchMatchIDs[selectedDiffSearchIndex], anchor: .center)
    }
}
