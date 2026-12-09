import Combine
import SwiftUI

/// Observes `EditorDocument.textDidChange` publishers and caches per-document TODO scans
/// keyed by `(document.id, bufferRevision, displayPath)` so `Current File` and `Open Files`
/// scopes stay live without redundant full-buffer rescans on unrelated redraws or sibling edits.
@MainActor
final class TodoOpenDocumentObserver: ObservableObject {
    private struct CachedEntry {
        let bufferRevision: UInt64
        let relativePath: String
        let canonicalPath: String
        let items: [TodoItem]
    }

    @Published private(set) var editRevision: UInt64 = 0

    private var subscribedIDs: [UUID] = []
    private var cancellable: AnyCancellable?
    private var cache: [UUID: CachedEntry] = [:]
    private let debounceMilliseconds: Int

    /// Exposed for unit tests to verify cache hits avoid rescanning unchanged buffers.
    private(set) var scanInvocationCount = 0

    init(debounceMilliseconds: Int = 120) {
        self.debounceMilliseconds = debounceMilliseconds
    }

    func observe(documents: [EditorDocument]) {
        let ids = documents.map(\.id)
        guard ids != subscribedIDs else { return }
        subscribedIDs = ids
        let activeSet = Set(ids)
        cache = cache.filter { activeSet.contains($0.key) }
        cancellable = nil
        guard !documents.isEmpty else { return }
        let merged = Publishers.MergeMany(documents.map(\.textDidChange))
        if debounceMilliseconds > 0 {
            cancellable = merged
                .debounce(for: .milliseconds(debounceMilliseconds), scheduler: RunLoop.main)
                .sink { [weak self] _ in
                    self?.editRevision &+= 1
                }
        } else {
            cancellable = merged.sink { [weak self] _ in
                self?.editRevision &+= 1
            }
        }
    }

    func items(
        for documents: [EditorDocument],
        displayPath: (EditorDocument) -> String
    ) -> [TodoItem] {
        var combined: [TodoItem] = []
        for document in documents {
            let path = displayPath(document)
            let canonicalPath = document.url.standardizedFileURL.path
            let revision = document.bufferRevision
            if let entry = cache[document.id],
               entry.bufferRevision == revision,
               entry.relativePath == path,
               entry.canonicalPath == canonicalPath {
                combined.append(contentsOf: entry.items)
            } else {
                let scanned: [TodoItem]
                if document.documentTier.isVirtualized
                    || document.documentTier.isLargeFileMode
                    || document.text.utf8.count > MacTodoScanner.maxFileBytes {
                    scanned = []
                } else {
                    scanInvocationCount += 1
                    scanned = MacTodoScanner.scanContent(
                        document.text,
                        url: document.url,
                        relativePath: path
                    )
                }
                cache[document.id] = CachedEntry(
                    bufferRevision: revision,
                    relativePath: path,
                    canonicalPath: canonicalPath,
                    items: scanned
                )
                combined.append(contentsOf: scanned)
            }
        }
        if documents.count > 1 {
            combined.sort { lhs, rhs in
                if lhs.relativePath != rhs.relativePath {
                    return lhs.relativePath < rhs.relativePath
                }
                if lhs.url.standardizedFileURL.path != rhs.url.standardizedFileURL.path {
                    return lhs.url.standardizedFileURL.path < rhs.url.standardizedFileURL.path
                }
                return lhs.line < rhs.line
            }
        }
        return combined
    }

    func invalidateCache() {
        cache.removeAll()
        editRevision &+= 1
    }

    func stop() {
        subscribedIDs = []
        cancellable = nil
        cache.removeAll()
    }
}

/// GoLand-style standalone TODO tool window docked in the workbench rail.
/// Supports Project / Current File / Open Files scopes, marker filters, live search,
/// and collapsible Group-by-File tree presentation.
struct TodoToolWindowView: View {
    enum Scope: String, CaseIterable, Identifiable {
        case project
        case currentFile
        case openFiles

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .project: "Project"
            case .currentFile: "Current File"
            case .openFiles: "Open Files"
            }
        }
    }

    private struct FileTodoGroup: Identifiable {
        let fileKey: String
        let relativePath: String
        let items: [TodoItem]
        var id: String { fileKey }
    }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings

    @StateObject private var documentObserver = TodoOpenDocumentObserver()
    @State private var scope: Scope = .project
    @State private var projectItems: [TodoItem] = []
    @State private var scannedFiles = 0
    @State private var truncated = false
    @State private var isScanning = false
    @State private var scanGeneration: UInt64 = 0
    @State private var filterKind: TodoMarkerKind?
    @State private var query = ""
    @State private var groupByFile = true
    @State private var collapsedFiles: Set<String> = []
    @State private var scanTask: Task<Void, Never>?

    var body: some View {
        let _ = settings.compactModeEnabled
        let _ = documentObserver.editRevision
        let scopeItems = resolveActiveScopeItems()
        let matches = filterItems(scopeItems)
        let groups = groupItems(matches)
        VStack(spacing: 0) {
            header(totalCount: matches.count, groups: groups)
            scopeBar
            filterBar
            markerBar(items: scopeItems)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if scope == .project, truncated {
                truncationBanner
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            }

            resultBody(matches: matches, groups: groups)
        }
        .background(MacIDEATheme.sidebar)
        .onAppear {
            syncObservedDocuments()
            if projectItems.isEmpty, !isScanning {
                refreshProjectTodos()
            }
        }
        .onChange(of: scope) { _ in
            syncObservedDocuments()
        }
        .onChange(of: model.activeDocumentID) { _ in
            syncObservedDocuments()
        }
        .onChange(of: model.openDocuments.map(\.id)) { _ in
            syncObservedDocuments()
        }
        .onChange(of: model.workspaceURL) { _ in
            projectItems = []
            collapsedFiles = []
            documentObserver.invalidateCache()
            refreshProjectTodos()
        }
        .onDisappear {
            cancelActiveScan()
            documentObserver.stop()
        }
    }

    private func syncObservedDocuments() {
        switch scope {
        case .project:
            documentObserver.stop()
        case .currentFile:
            documentObserver.observe(documents: model.activeDocument.map { [$0] } ?? [])
        case .openFiles:
            documentObserver.observe(documents: model.openDocuments)
        }
    }

    private func cancelActiveScan() {
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    private func resolveActiveScopeItems() -> [TodoItem] {
        switch scope {
        case .project:
            return projectItems
        case .currentFile:
            guard let document = model.activeDocument else { return [] }
            return documentObserver.items(for: [document]) { model.todoDisplayPath(for: $0) }
        case .openFiles:
            return documentObserver.items(for: model.openDocuments) { model.todoDisplayPath(for: $0) }
        }
    }

    private func filterItems(_ items: [TodoItem]) -> [TodoItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            if let filterKind, item.kind != filterKind { return false }
            if !trimmed.isEmpty {
                return item.text.localizedCaseInsensitiveContains(trimmed)
                    || item.relativePath.localizedCaseInsensitiveContains(trimmed)
            }
            return true
        }
    }

    private func groupItems(_ matches: [TodoItem]) -> [FileTodoGroup] {
        var groups: [FileTodoGroup] = []
        var indexByFileKey: [String: Int] = [:]
        for item in matches {
            let fileKey = item.url.standardizedFileURL.path
            if let existing = indexByFileKey[fileKey] {
                var current = groups[existing].items
                current.append(item)
                groups[existing] = FileTodoGroup(
                    fileKey: fileKey,
                    relativePath: groups[existing].relativePath,
                    items: current
                )
            } else {
                indexByFileKey[fileKey] = groups.count
                groups.append(FileTodoGroup(
                    fileKey: fileKey,
                    relativePath: item.relativePath,
                    items: [item]
                ))
            }
        }
        return groups
    }

    private func rescanActiveScope() {
        switch scope {
        case .project:
            refreshProjectTodos()
        case .currentFile, .openFiles:
            documentObserver.invalidateCache()
        }
    }

    private func header(totalCount: Int, groups: [FileTodoGroup]) -> some View {
        HStack(spacing: 6) {
            Text("TODO")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)

            Text(verbatim: "\(totalCount)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(MacIDEATheme.badgeBackground)
                .clipShape(Capsule())

            Spacer(minLength: 4)

            if isScanning, scope == .project, !projectItems.isEmpty {
                ProgressView().controlSize(.mini)
            }

            Button {
                groupByFile.toggle()
            } label: {
                Image(systemName: groupByFile ? "list.bullet.indent" : "list.bullet")
                    .foregroundStyle(groupByFile ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
            }
            .macideaIconButton()
            .help("Group TODOs by file")

            if groupByFile, !groups.isEmpty {
                let allCollapsed = collapsedFiles.count >= groups.count
                Button {
                    if allCollapsed {
                        collapsedFiles.removeAll()
                    } else {
                        collapsedFiles = Set(groups.map(\.fileKey))
                    }
                } label: {
                    Image(systemName: allCollapsed ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                }
                .macideaIconButton()
                .help(allCollapsed ? "Expand All" : "Collapse All")
            }

            Button {
                rescanActiveScope()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .macideaIconButton()
            .help("Rescan TODOs")
        }
        .padding(.horizontal, 12)
        .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)
    }

    private var scopeBar: some View {
        HStack(spacing: 4) {
            ForEach(Scope.allCases) { candidate in
                let isSelected = scope == candidate
                Button {
                    scope = candidate
                    if candidate == .project, projectItems.isEmpty, !isScanning {
                        refreshProjectTodos()
                    }
                } label: {
                    Text(candidate.title)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, MacIDEATheme.Metrics.isCompact ? 3 : 4)
                        .background(
                            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius)
                                .fill(isSelected ? MacIDEATheme.subtleSelection : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .macideaPointer()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            MacIDEASystemIcon(systemImage: "magnifyingglass")
                .foregroundStyle(MacIDEATheme.secondaryText)
            TextField("Filter TODOs", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .macideaIconButton()
                .foregroundStyle(MacIDEATheme.secondaryText)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: MacIDEATheme.Metrics.isCompact ? 26 : 28)
        .background(MacIDEATheme.inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private func markerBar(items: [TodoItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                markerPill("All", count: items.count, kind: nil)
                ForEach(TodoMarkerKind.allCases) { kind in
                    let count = items.filter { $0.kind == kind }.count
                    markerPill(kind.rawValue, count: count, kind: kind)
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.bottom, 7)
    }

    private var truncationBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 10.5))
                .foregroundStyle(MacIDEATheme.warning)
            Text("TODO scan truncated after \(scannedFiles) files (\(projectItems.count) items shown)")
                .font(.system(size: 11))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(MacIDEATheme.warning.opacity(0.08))
    }

    @ViewBuilder
    private func resultBody(matches: [TodoItem], groups: [FileTodoGroup]) -> some View {
        if isScanning && scope == .project && projectItems.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if matches.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 24, weight: .light))
                Text("No TODO items found")
            }
            .font(MacIDEATheme.uiFont)
            .foregroundStyle(MacIDEATheme.secondaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if groupByFile {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups) { group in
                        let isCollapsed = collapsedFiles.contains(group.fileKey)
                        fileGroupHeader(group, isCollapsed: isCollapsed)
                        if !isCollapsed {
                            ForEach(group.items) { item in
                                todoRow(item, showFilePath: false)
                            }
                        }
                    }
                }
            }
            .macideaScrollViewChrome(usesCompactScrollers: true)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { item in
                        todoRow(item, showFilePath: true)
                    }
                }
            }
            .macideaScrollViewChrome(usesCompactScrollers: true)
        }
    }

    private func fileGroupHeader(_ group: FileTodoGroup, isCollapsed: Bool) -> some View {
        Button {
            if isCollapsed {
                collapsedFiles.remove(group.fileKey)
            } else {
                collapsedFiles.insert(group.fileKey)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .frame(width: 12)
                Image(systemName: "doc.text")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Text(verbatim: group.relativePath)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: "\(group.items.count)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
            }
            .padding(.horizontal, 10)
            .frame(height: MacIDEATheme.Metrics.rowHeight + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .macideaRowHover(cornerRadius: 0)
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .macideaPointer()
    }

    private func todoRow(_ item: TodoItem, showFilePath: Bool) -> some View {
        Button {
            model.openTodoItem(item)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.kind.rawValue)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(todoKindColor(item.kind))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(todoKindColor(item.kind).opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                    if showFilePath {
                        Text(verbatim: item.relativePath)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text(verbatim: item.text)
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Text(verbatim: ":\(item.line)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
                if showFilePath {
                    Text(verbatim: item.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .lineLimit(2)
                }
            }
            .padding(.leading, showFilePath ? 12 : 28)
            .padding(.trailing, 12)
            .padding(.vertical, MacIDEATheme.Metrics.isCompact ? 3 : 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .macideaRowHover(cornerRadius: 0)
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .macideaPointer()
    }

    private func markerPill(_ title: String, count: Int, kind: TodoMarkerKind?) -> some View {
        let isSelected = filterKind == kind
        return Button {
            filterKind = kind
        } label: {
            Text(verbatim: "\(title) (\(count))")
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : MacIDEATheme.secondaryText)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isSelected ? MacIDEATheme.accent : MacIDEATheme.badgeBackground)
                )
        }
        .buttonStyle(.plain)
        .macideaPointer()
    }

    private func todoKindColor(_ kind: TodoMarkerKind) -> Color {
        switch kind {
        case .todo: MacIDEATheme.accent
        case .fixme: MacIDEATheme.error
        case .hack: MacIDEATheme.warning
        case .note: MacIDEATheme.success
        }
    }

    private func refreshProjectTodos() {
        scanGeneration &+= 1
        let generation = scanGeneration
        scanTask?.cancel()
        scanTask = nil
        guard model.workspaceURL != nil else {
            projectItems = []
            scannedFiles = 0
            truncated = false
            isScanning = false
            return
        }
        isScanning = true
        scanTask = Task {
            let result = await model.scanWorkspaceTodos()
            guard generation == scanGeneration else { return }
            if Task.isCancelled {
                isScanning = false
                scanTask = nil
                return
            }
            projectItems = result.items
            scannedFiles = result.scannedFileCount
            truncated = result.truncated
            isScanning = false
            scanTask = nil
        }
    }
}
