import MacIDEACoreContracts
import MacIDEAGitModule
import AppKit
import SwiftUI

enum ProjectFileRowActivation {
    static func performPrimary(isExecutableBinary: Bool, openFile: () -> Void) {
        guard !isExecutableBinary else { return }
        openFile()
    }

    static func performDoubleClick(isExecutableBinary: Bool, runExecutable: () -> Void) {
        guard isExecutableBinary else { return }
        runExecutable()
    }
}

struct ProjectTreeVisibleRow: Identifiable, Equatable {
    let id: String
    let node: FileNode
    let depth: Int
    let isExpanded: Bool

    static func flatten(
        root: FileNode,
        expandedDirectoryPaths: Set<String>
    ) -> [ProjectTreeVisibleRow] {
        var rows: [ProjectTreeVisibleRow] = []
        rows.reserveCapacity(64)
        func append(_ node: FileNode, depth: Int) {
            let expanded = node.isDirectory && expandedDirectoryPaths.contains(node.url.path)
            rows.append(
                ProjectTreeVisibleRow(
                    id: node.url.standardizedFileURL.path,
                    node: node,
                    depth: depth,
                    isExpanded: expanded
                )
            )
            if expanded, let children = node.children {
                for child in children {
                    append(child, depth: depth + 1)
                }
            }
        }
        append(root, depth: 0)
        return rows
    }
}

@MainActor
private final class ProjectTreeRowCache {
    private var lastRootVersion: UInt64 = 0
    private var lastRootPath: String?
    private var lastExpandedVersion: UInt64 = 0
    private var cachedRows: [ProjectTreeVisibleRow] = []

    func rows(
        for root: FileNode,
        rootVersion: UInt64,
        expandedDirectoryPaths: Set<String>,
        expandedVersion: UInt64
    ) -> [ProjectTreeVisibleRow] {
        let rootPath = root.url.standardizedFileURL.path
        if lastRootVersion == rootVersion,
           lastRootPath == rootPath,
           lastExpandedVersion == expandedVersion,
           !cachedRows.isEmpty {
            return cachedRows
        }
        let flattened = ProjectTreeVisibleRow.flatten(
            root: root,
            expandedDirectoryPaths: expandedDirectoryPaths
        )
        lastRootVersion = rootVersion
        lastRootPath = rootPath
        lastExpandedVersion = expandedVersion
        cachedRows = flattened
        return flattened
    }

    func reset() {
        lastRootPath = nil
        cachedRows = []
    }
}

struct ProjectSidebarView: View {
    @EnvironmentObject private var model: AppModel
    let rowHeight: CGFloat
    @State private var expandedDirectoryPaths: Set<String> = []
    @State private var expandedPathsVersion: UInt64 = 0
    @State private var expandedTreeRootPath: String?
    @State private var contextMenuPath: String?
    @State private var rowCache = ProjectTreeRowCache()

    var body: some View {
        VStack(spacing: 0) {
            sidebarHeader

            if model.isLoadingWorkspace {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Reading project…")
                }
                .font(MacIDEATheme.uiFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let root = model.rootNode {
                let visibleRows = rowCache.rows(
                    for: root,
                    rootVersion: model.rootNodeVersion,
                    expandedDirectoryPaths: expandedDirectoryPaths,
                    expandedVersion: expandedPathsVersion
                )
                let activeDocumentPath = model.activeDocument?.url.standardizedFileURL.path
                let gitStatus = ProjectGitStatusSnapshot(
                    repositoryRoot: model.gitRepositoryRoot,
                    projection: model.gitTreeStatusProjection
                )
                let directoryMarks = model.projectDirectoryMarks
                let treeActions = ProjectTreeActions(model: model)
                let rootURL = root.url
                GeometryReader { geometry in
                    ScrollViewReader { proxy in
                        ScrollView([.vertical, .horizontal]) {
                            // Flattened rows live directly inside LazyVStack so AppKit only
                            // materializes rows near the viewport instead of every expanded node.
                            LazyVStack(
                                alignment: .leading,
                                spacing: MacIDEATheme.Metrics.projectTreeRowSpacing
                            ) {
                                ForEach(visibleRows) { row in
                                    let rowNode = row.node
                                    let rowMark: WorkspaceDirectoryMark? = rowNode.isDirectory
                                        ? Self.directoryMark(for: rowNode.url, rootURL: rootURL, marks: directoryMarks)
                                        : nil
                                    let rowDirectoryIcon: MacIDEAIconKind = rowNode.isDirectory
                                        ? Self.directoryIconKind(
                                            for: rowNode,
                                            rootURL: rootURL,
                                            marks: directoryMarks,
                                            currentMark: rowMark
                                        )
                                        : rowNode.iconKind
                                    FileNodeRow(
                                        row: row,
                                        availableWidth: geometry.size.width,
                                        rowHeight: rowHeight,
                                        isSelected: !rowNode.isDirectory && activeDocumentPath == row.id,
                                        isContextMenuActive: contextMenuPath == row.id,
                                        gitChange: rowNode.isDirectory ? nil : gitStatus.change(for: rowNode.url),
                                        gitChangeKind: gitStatus.kind(for: rowNode.url, isDirectory: rowNode.isDirectory),
                                        hasGitRepository: gitStatus.repositoryRoot != nil,
                                        directoryIconKind: rowDirectoryIcon,
                                        currentDirectoryMark: rowMark,
                                        fileColorTint: model.fileColorTint(for: rowNode.url),
                                        actions: treeActions,
                                        onToggleDirectory: { node, currentlyExpanded in
                                            toggleDirectory(node, isCurrentlyExpanded: currentlyExpanded)
                                        },
                                        onContextMenuPathChange: { nextPath in
                                            contextMenuPath = nextPath
                                        }
                                    )
                                    .equatable()
                                    .id(row.id)
                                }

                                ExternalLibrariesSidebarSection(
                                    availableWidth: geometry.size.width,
                                    rowHeight: rowHeight
                                )
                            }
                            .padding(.vertical, MacIDEATheme.Metrics.projectTreeContentVerticalInset)
                            .frame(
                                minWidth: geometry.size.width,
                                minHeight: geometry.size.height,
                                alignment: .topLeading
                            )
                        }
                        .scrollContentBackground(.hidden)
                        .macideaScrollViewChrome(usesCompactScrollers: true)
                        .task(
                            id: ProjectTreeTaskID(
                                rootPath: root.url.standardizedFileURL.path,
                                revealRequestID: model.projectTreeRevealRequest?.id
                            )
                        ) {
                            let rootPath = root.url.standardizedFileURL.path
                            let revealRequest = model.projectTreeRevealRequest
                            let shouldRefreshGit = expandedTreeRootPath != rootPath
                            if shouldRefreshGit {
                                expandedTreeRootPath = rootPath
                                expandedDirectoryPaths = [rootPath]
                                expandedPathsVersion &+= 1
                            }
                            if let request = revealRequest {
                                expandedDirectoryPaths.formUnion(
                                    ProjectTreeLocator.expandedDirectoryPaths(
                                        for: request.fileURL,
                                        rootURL: root.url,
                                        includeItem: request.isDirectory
                                    )
                                )
                                expandedPathsVersion &+= 1
                                await Task.yield()
                                proxy.scrollTo(
                                    request.fileURL.standardizedFileURL.path,
                                    anchor: .center
                                )
                            }
                            if shouldRefreshGit {
                                await model.refreshGit()
                            }
                            if let request = revealRequest {
                                model.consumeProjectTreeRevealRequest(id: request.id)
                            }
                        }
                    }
                }
            } else if let error = model.workspaceLoadErrorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "folder.badge.questionmark")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(MacIDEATheme.warning)
                    Text("Could not load project")
                        .font(.system(size: 12, weight: .semibold))
                    Text(LocalizedStringKey(error))
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 250)
                    Button("Retry") {
                        Task { await model.refreshWorkspace() }
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("No project loaded")
                    .font(MacIDEATheme.uiFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: model.rootNodeVersion) { _ in
            if model.rootNode == nil {
                rowCache.reset()
            }
        }
        .onDisappear {
            rowCache.reset()
        }
        .sheet(item: renameRequest) { request in
            ProjectItemNameDialog(request: request) { name in
                Task { await model.performProjectItemEdit(named: name) }
            } onCancel: {
                model.cancelProjectItemEdit()
            }
        }
        .overlay {
            ProjectItemNameDialogPresenter()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .confirmationDialog(
            "Move '\(model.pendingProjectItemDeletion?.url.lastPathComponent ?? "")' to Trash?",
            isPresented: Binding(
                get: { model.pendingProjectItemDeletion != nil },
                set: { if !$0 { model.cancelProjectItemDeletion() } }
            ),
            titleVisibility: .visible,
            presenting: model.pendingProjectItemDeletion
        ) { request in
            Button("Move to Trash", role: .destructive) {
                Task { await model.confirmProjectItemDeletion(request) }
            }
            .macideaPointer()
            Button("Cancel", role: .cancel) {
                model.cancelProjectItemDeletion()
            }
            .macideaPointer()
        } message: { _ in
            Text("The item can be recovered from the macOS Trash.")
        }
    }

    private var sidebarHeader: some View {
        HStack(spacing: 8) {
            Text("Project")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Spacer()
            if let activeURL = model.activeDocument?.url,
               model.canRevealInProjectTree(activeURL) {
                Button {
                    model.revealInProjectTree(activeURL)
                } label: {
                    MacIDEASystemIcon(systemImage: "scope")
                }
                .macideaIconButton()
                .help("Reveal Active File in Project Tree")
            }
            if model.isRefreshingWorkspace {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 28, height: 28)
                    .help("Refreshing project")
            } else {
                Button {
                    Task { await model.refreshWorkspace() }
                } label: {
                    MacIDEASystemIcon(systemImage: "arrow.clockwise")
                }
                .macideaIconButton()
                .help("Refresh")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: MacIDEATheme.Metrics.toolWindowHeaderHeight)
    }

    private func toggleDirectory(_ node: FileNode, isCurrentlyExpanded: Bool) {
        contextMenuPath = nil
        if isCurrentlyExpanded {
            expandedDirectoryPaths.remove(node.url.path)
            node.collapsedAncestorPaths.forEach { expandedDirectoryPaths.remove($0) }
        } else {
            expandedDirectoryPaths.insert(node.url.path)
            // 被压缩掉的中间包也要标记为展开，否则再次折叠时状态残留。
            node.collapsedAncestorPaths.forEach { expandedDirectoryPaths.insert($0) }
        }
        expandedPathsVersion &+= 1
    }

    private static func relativeDirectoryPath(for url: URL, rootURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        guard targetPath != rootPath else { return "." }
        return String(targetPath.dropFirst(rootPath.count + 1))
    }

    private static func directoryMark(
        for url: URL,
        rootURL: URL,
        marks: [String: WorkspaceDirectoryMark]
    ) -> WorkspaceDirectoryMark? {
        marks[relativeDirectoryPath(for: url, rootURL: rootURL)]
    }

    private static func directoryIconKind(
        for node: FileNode,
        rootURL: URL,
        marks: [String: WorkspaceDirectoryMark],
        currentMark: WorkspaceDirectoryMark?
    ) -> MacIDEAIconKind {
        if let currentMark {
            return MacIDEAIcons.kind(for: currentMark)
        }
        var ancestor = node.url.deletingLastPathComponent()
        let rootPath = rootURL.standardizedFileURL.path
        while ancestor.standardizedFileURL.path.hasPrefix(rootPath) {
            if let mark = marks[relativeDirectoryPath(for: ancestor, rootURL: rootURL)] {
                if mark == .sources, MacIDEAIcons.isValidPackageName(node.url.lastPathComponent) {
                    return .packageFolder
                }
                break
            }
            guard ancestor.standardizedFileURL.path != rootPath else { break }
            ancestor.deleteLastPathComponent()
        }
        return node.iconKind
    }

    private var renameRequest: Binding<ProjectItemEditRequest?> {
        Binding(
            get: {
                guard let request = model.projectItemEditRequest,
                      request.kind == .rename else { return nil }
                return request
            },
            set: { request in
                guard request == nil, model.projectItemEditRequest?.kind == .rename else { return }
                model.cancelProjectItemEdit()
            }
        )
    }
}

private struct ProjectTreeTaskID: Equatable {
    let rootPath: String
    let revealRequestID: UUID?
}

private struct ProjectGitStatusSnapshot: Equatable {
    let repositoryRoot: URL?
    let projection: GitTreeStatusProjection

    func kind(for url: URL, isDirectory: Bool) -> GitChangeKind? {
        return projection.kind(relativePath: url.standardizedFileURL.path, isDirectory: isDirectory)
    }

    func change(for url: URL) -> GitChange? {
        return projection.change(relativePath: url.standardizedFileURL.path)
    }

    private static func relativePath(for url: URL, root: URL) -> String? {
        let normalizedRoot = root.standardizedFileURL.path
        let normalizedPath = url.standardizedFileURL.path
        guard normalizedPath.hasPrefix(normalizedRoot + "/") else { return nil }
        return String(normalizedPath.dropFirst(normalizedRoot.count + 1))
    }
}

private final class ProjectTreeActions: @unchecked Sendable {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    // Button and context-menu closures are not MainActor-isolated under the
    // Swift 6 test/release check. Keep these methods synchronous and hop.
    nonisolated func openFile(_ url: URL) {
        MainActor.assumeIsolated {
            if NSApp.currentEvent?.clickCount == 2 {
                if model.documentFeature.isLoadingForActivation(url) { return }
                if let document = model.activeDocument, document.url.standardizedFileURL == url.standardizedFileURL,
                   model.activeMediaDocumentID == nil, model.activeEditorTerminalSession == nil,
                   let window = NSApp.keyWindow, let content = window.contentView {
                    @MainActor func editor(in view: NSView) -> CodeTextView? {
                        guard !view.isHidden, view.alphaValue > 0 else { return nil }
                        if let text = view as? CodeTextView, text.documentID == document.id { return text }
                        for child in view.subviews {
                            if let text = editor(in: child) { return text }
                        }
                        return nil
                    }
                    if let text = editor(in: content) {
                        window.makeFirstResponder(text)
                        return
                    }
                }
            }
            model.openFile(url)
        }
    }
    nonisolated func runExecutable(_ url: URL) {
        Task { @MainActor in self.model.runExecutable(url) }
    }
    nonisolated func requestCreateFile(_ url: URL, template: ProjectFileTemplate = .plain) {
        Task { @MainActor in self.model.requestCreateFile(in: url, template: template) }
    }
    nonisolated func requestCreateDirectory(_ url: URL) {
        Task { @MainActor in self.model.requestCreateDirectory(in: url) }
    }
    nonisolated func copyItem(_ url: URL) {
        Task { @MainActor in self.model.copyProjectItem(url) }
    }
    nonisolated func cutItem(_ url: URL) {
        Task { @MainActor in self.model.cutProjectItem(url) }
    }
    nonisolated func canPaste(into url: URL) -> Bool {
        MainActor.assumeIsolated { self.model.canPasteProjectItem(into: url) }
    }
    nonisolated func paste(into url: URL) {
        Task { await self.model.pasteProjectItem(into: url) }
    }
    nonisolated func revealInFinder(_ url: URL) {
        Task { @MainActor in self.model.revealProjectItemInFinder(url) }
    }
    nonisolated func openInTerminal(_ url: URL) {
        Task { @MainActor in self.model.openTerminal(at: url) }
    }
    nonisolated func copyPath(_ url: URL, relative: Bool) {
        Task { @MainActor in self.model.copyProjectItemPath(url, relative: relative) }
    }
    nonisolated func copyReference(_ url: URL, kind: CopyReferenceKind) {
        Task { @MainActor in self.model.copyProjectItemReference(url, kind: kind) }
    }
    nonisolated func duplicate(_ url: URL) {
        Task { await self.model.duplicateProjectItem(at: url) }
    }
    nonisolated func requestRename(_ url: URL) {
        Task { @MainActor in self.model.requestRenameProjectItem(at: url) }
    }
    nonisolated func requestDelete(_ url: URL, _ isDirectory: Bool) {
        Task { @MainActor in
            self.model.requestDeleteProjectItem(at: url, isDirectory: isDirectory)
        }
    }
    nonisolated func reloadFromDisk(_ url: URL) {
        Task { await self.model.reloadFileFromDisk(url) }
    }
    nonisolated func refreshWorkspace() {
        Task { await self.model.refreshWorkspace() }
    }
    nonisolated func findInFolder(_ url: URL) {
        Task { @MainActor in self.model.openProjectSearch(in: url) }
    }
    nonisolated func replaceInFolder(_ url: URL) {
        Task { @MainActor in self.model.openProjectReplace(in: url) }
    }
    nonisolated func pendingCompareFileURL() -> URL? {
        MainActor.assumeIsolated { self.model.pendingCompareFileURL }
    }
    nonisolated func selectForCompare(_ url: URL) {
        Task { @MainActor in self.model.selectFileForCompare(url) }
    }
    nonisolated func compareWithSelected(_ url: URL) {
        Task { await self.model.compareWithSelectedFile(url) }
    }
    nonisolated func compareWithClipboard(_ url: URL) {
        Task { await self.model.compareFileWithClipboard(url) }
    }
    nonisolated func compareWithFile(_ url: URL) {
        Task { await self.model.compareFileWithChosenFile(url) }
    }
    nonisolated func markDirectory(_ url: URL, as mark: WorkspaceDirectoryMark) {
        Task { await self.model.markProjectDirectory(url, as: mark) }
    }
    nonisolated func showGitDirectoryDiff(_ url: URL) {
        Task { await self.model.showGitDirectoryDiff(for: url) }
    }
    nonisolated func selectChange(_ change: GitChange) {
        Task { @MainActor in self.model.selectChange(change) }
    }
    nonisolated func showGitHistory(_ url: URL) {
        Task { await self.model.showGitHistory(for: url) }
    }
    nonisolated func toggleBlame(_ url: URL) {
        Task { @MainActor in self.model.toggleBlame(for: url) }
    }
    nonisolated func isBlameVisible(for url: URL) -> Bool {
        MainActor.assumeIsolated { self.model.blameVisibleURL == url.standardizedFileURL }
    }
    nonisolated func stageItem(_ url: URL) {
        Task { await self.model.stageProjectItem(url) }
    }
    nonisolated func unstageItem(_ url: URL) {
        Task { await self.model.unstageProjectItem(url) }
    }
    nonisolated func requestRollback(_ url: URL) {
        Task { @MainActor in self.model.requestRollbackProjectItem(url) }
    }
    nonisolated func commitItem(_ url: URL) {
        Task { await self.model.commitProjectItem(url) }
    }
    nonisolated func addToGitignore(_ url: URL) {
        Task { await self.model.addProjectItemToGitignore(url) }
    }
    nonisolated func showLocalHistory(_ url: URL) {
        Task { @MainActor in self.model.showLocalHistory(for: url) }
    }
    nonisolated func showProjectLocalHistory() {
        Task { @MainActor in self.model.showProjectLocalHistory() }
    }
    nonisolated func setFileColor(_ url: URL, tint: FileColorTint?) {
        Task { @MainActor in self.model.setFileColor(for: url, tint: tint) }
    }
    func javaIconKind(_ url: URL) async -> MacIDEAIconKind? {
        await model.javaIconKind(for: url)
    }
    func fileIcon(_ url: URL, suggested: MacIDEAIconKind) async -> (kind: MacIDEAIconKind, isExecutable: Bool) {
        await WorkspaceFileIconResolver.resolve(
            for: url,
            suggested: suggested,
            storage: model.services.fileStorage
        )
    }
}

private struct FileNodeRow: View, Equatable {
    let row: ProjectTreeVisibleRow
    let availableWidth: CGFloat
    let rowHeight: CGFloat
    let isSelected: Bool
    let isContextMenuActive: Bool
    let gitChange: GitChange?
    let gitChangeKind: GitChangeKind?
    let hasGitRepository: Bool
    let directoryIconKind: MacIDEAIconKind
    let currentDirectoryMark: WorkspaceDirectoryMark?
    let fileColorTint: FileColorTint?
    let actions: ProjectTreeActions
    let onToggleDirectory: (FileNode, Bool) -> Void
    let onContextMenuPathChange: (String?) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var resolvedJavaIconKind: MacIDEAIconKind?
    @State private var resolvedFileIconKind: MacIDEAIconKind?
    @State private var isExecutableFile = false

    private var node: FileNode { row.node }
    private var depth: Int { row.depth }
    private var isExpanded: Bool { row.isExpanded }

    static func == (lhs: FileNodeRow, rhs: FileNodeRow) -> Bool {
        lhs.row.id == rhs.row.id
            && lhs.row.depth == rhs.row.depth
            && lhs.row.isExpanded == rhs.row.isExpanded
            && lhs.row.node.name == rhs.row.node.name
            && lhs.row.node.isDirectory == rhs.row.node.isDirectory
            && lhs.row.node.iconKind == rhs.row.node.iconKind
            && lhs.row.node.collapsedAncestorPaths == rhs.row.node.collapsedAncestorPaths
            && lhs.availableWidth == rhs.availableWidth
            && lhs.rowHeight == rhs.rowHeight
            && lhs.isSelected == rhs.isSelected
            && lhs.isContextMenuActive == rhs.isContextMenuActive
            && lhs.gitChange == rhs.gitChange
            && lhs.gitChangeKind == rhs.gitChangeKind
            && lhs.hasGitRepository == rhs.hasGitRepository
            && lhs.directoryIconKind == rhs.directoryIconKind
            && lhs.currentDirectoryMark == rhs.currentDirectoryMark
            && lhs.fileColorTint == rhs.fileColorTint
    }

    private var rowWidth: CGFloat {
        max(
            availableWidth - (MacIDEATheme.Metrics.projectTreeContentHorizontalInset * 2),
            CGFloat(depth * 14 + 8 + 180)
        )
    }

    private var needsAsyncIconProbe: Bool {
        node.iconKind == .generic
            || node.iconKind == .binary
            || node.url.pathExtension.lowercased() == "java"
    }

    var body: some View {
        if node.isDirectory {
            directoryRow
        } else {
            fileRow
        }
    }

    private var directoryRow: some View {
        Button {
            onToggleDirectory(node, isExpanded)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 10)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                MacIDEAIcon(kind: directoryIconKind, size: MacIDEATheme.Metrics.treeIconSize)
                    .frame(width: MacIDEATheme.Metrics.treeIconSize, height: MacIDEATheme.Metrics.treeIconSize)
                Text(node.name)
                    .font(.system(size: MacIDEATheme.Metrics.treeFontSize, weight: depth == 0 ? .semibold : .regular))
                    .foregroundStyle(gitStatusColor ?? MacIDEATheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth * 14 + 8))
            .padding(.trailing, 8)
            .frame(width: rowWidth, alignment: .leading)
            .frame(height: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.projectTreeSelectionCornerRadius)
                    .fill(fileColorTint?.backgroundColor(isDark: colorScheme == .dark) ?? Color.clear)
            )
            .contentShape(Rectangle())
            .macideaRowHover(
                isActive: isContextMenuActive,
                cornerRadius: MacIDEATheme.Metrics.projectTreeSelectionCornerRadius,
                activeBackground: MacIDEATheme.subtleSelection,
                animation: nil
            )
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .macideaPointer()
        .padding(.horizontal, MacIDEATheme.Metrics.projectTreeContentHorizontalInset)
        .macideaContextMenu(
            items: { directoryContextMenuItems },
            onRightClick: { onContextMenuPathChange(row.id) }
        )
    }

    private var fileRow: some View {
        Button {
            onContextMenuPathChange(nil)
            ProjectFileRowActivation.performPrimary(isExecutableBinary: isExecutableFile) {
                actions.openFile(node.url)
            }
        } label: {
            HStack(spacing: 6) {
                Color.clear.frame(width: 10)
                MacIDEAIcon(kind: resolvedJavaIconKind ?? resolvedFileIconKind ?? node.iconKind, size: MacIDEATheme.Metrics.treeIconSize)
                    .frame(width: MacIDEATheme.Metrics.treeIconSize)
                Text(node.name)
                    .font(.system(size: MacIDEATheme.Metrics.treeFontSize))
                    .foregroundStyle(gitStatusColor ?? MacIDEATheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if let status = gitChange {
                    Text(status.displayStatus)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(gitStatusColor ?? MacIDEATheme.secondaryText)
                        .accessibilityLabel(status.kind.title)
                }
            }
            .padding(.leading, CGFloat(depth * 14 + 8))
            .padding(.trailing, 8)
            .frame(width: rowWidth, alignment: .leading)
            .frame(height: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.projectTreeSelectionCornerRadius)
                    .fill(fileColorTint?.backgroundColor(isDark: colorScheme == .dark) ?? Color.clear)
            )
            .contentShape(Rectangle())
            .macideaRowHover(
                isActive: isSelected || isContextMenuActive,
                cornerRadius: MacIDEATheme.Metrics.projectTreeSelectionCornerRadius,
                activeBackground: MacIDEATheme.subtleSelection,
                animation: nil
            )
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .macideaPointer()
        .padding(.horizontal, MacIDEATheme.Metrics.projectTreeContentHorizontalInset)
        .macideaContextMenu(
            items: { fileContextMenuItems },
            onRightClick: { onContextMenuPathChange(row.id) }
        )
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                ProjectFileRowActivation.performDoubleClick(isExecutableBinary: isExecutableFile) {
                    actions.runExecutable(node.url)
                }
            }
        )
        .task(id: row.id) {
            resolvedFileIconKind = nil
            resolvedJavaIconKind = nil
            isExecutableFile = false
            // Known non-binary source extensions (Go, YAML, Rust, Python, JSON, etc.)
            // never render as executable binaries, so skip per-row stat() syscalls.
            guard needsAsyncIconProbe else { return }
            let resolved = await actions.fileIcon(node.url, suggested: node.iconKind)
            guard !Task.isCancelled else { return }
            resolvedFileIconKind = resolved.kind
            isExecutableFile = resolved.isExecutable && resolved.kind == .binary
            if node.url.pathExtension.lowercased() == "java" {
                let javaIcon = await actions.javaIconKind(node.url)
                guard !Task.isCancelled else { return }
                resolvedJavaIconKind = javaIcon
            }
        }
    }

    private func newItemSubmenu(targetDirectory: URL) -> MacIDEAContextMenuItem {
        .submenu("New", items: [
            .action("File…", systemImage: "doc") {
                actions.requestCreateFile(targetDirectory, template: .plain)
            },
            .action("Directory…", systemImage: "folder") {
                actions.requestCreateDirectory(targetDirectory)
            },
            .separator,
            .action("Go File…", systemImage: "chevron.left.forwardslash.chevron.right") {
                actions.requestCreateFile(targetDirectory, template: .goFile)
            },
            .action("Rust File…", systemImage: "chevron.left.forwardslash.chevron.right") {
                actions.requestCreateFile(targetDirectory, template: .rustFile)
            },
            .action("Python File…", systemImage: "chevron.left.forwardslash.chevron.right") {
                actions.requestCreateFile(targetDirectory, template: .pythonFile)
            },
            .action("Markdown File…", systemImage: "doc.richtext") {
                actions.requestCreateFile(targetDirectory, template: .markdownFile)
            }
        ])
    }

    private func copyPathSubmenu(for url: URL) -> MacIDEAContextMenuItem {
        .submenu("Copy Path / Reference", items: [
            .action("Absolute Path", systemImage: "doc.on.doc") {
                actions.copyReference(url, kind: .absolutePath)
            },
            .action("Path From Content Root") {
                actions.copyReference(url, kind: .relativePath)
            },
            .action("File Name") {
                actions.copyReference(url, kind: .fileName)
            }
        ])
    }

    private func fileColorSubmenu(for url: URL) -> MacIDEAContextMenuItem {
        var colorItems: [MacIDEAContextMenuItem] = FileColorTint.allCases.map { tint in
            .action(
                tint.title,
                systemImage: "circle.fill",
                shortcut: fileColorTint == tint ? "✓" : nil
            ) {
                actions.setFileColor(url, tint: tint)
            }
        }
        colorItems.append(.separator)
        colorItems.append(
            .action("Clear Color", systemImage: "xmark.circle") {
                actions.setFileColor(url, tint: nil)
            }
        )
        return .submenu("File Color", items: colorItems)
    }

    private func openInSubmenu(for url: URL) -> MacIDEAContextMenuItem {
        .submenu("Open In", items: [
            .action("Finder", systemImage: "folder") {
                actions.revealInFinder(url)
            },
            .action("Terminal", systemImage: "terminal") {
                actions.openInTerminal(url)
            }
        ])
    }

    private var directoryContextMenuItems: [MacIDEAContextMenuItem] {
        var items: [MacIDEAContextMenuItem] = [
            newItemSubmenu(targetDirectory: node.url),
            .separator
        ]

        if depth > 0 {
            items += [
                .action("Cut", systemImage: "scissors") {
                    actions.cutItem(node.url)
                },
                .action("Copy", systemImage: "doc.on.doc") {
                    actions.copyItem(node.url)
                }
            ]
        }
        items.append(
            .action("Paste", systemImage: "doc.on.clipboard", isEnabled: actions.canPaste(into: node.url)) {
                actions.paste(into: node.url)
            }
        )
        items += [
            copyPathSubmenu(for: node.url),
            .separator,
            .action("Find in Folder…", systemImage: "magnifyingglass") {
                actions.findInFolder(node.url)
            },
            .action("Replace in Folder…", systemImage: "arrow.left.arrow.right") {
                actions.replaceInFolder(node.url)
            }
        ]

        if depth > 0 {
            items += [
                .separator,
                .action("Duplicate") {
                    actions.duplicate(node.url)
                },
                .action("Rename…") {
                    actions.requestRename(node.url)
                },
                .action("Move to Trash", systemImage: "trash", role: .destructive) {
                    actions.requestDelete(node.url, true)
                }
            ]
        }

        if hasGitRepository {
            let hasDirectoryChange = gitChangeKind != nil
            var gitItems: [MacIDEAContextMenuItem] = [
                .action("Commit…", systemImage: "checkmark.circle") {
                    actions.commitItem(node.url)
                }
            ]
            if hasDirectoryChange {
                gitItems.append(
                    .action("Show Git Diff", systemImage: "arrow.triangle.branch") {
                        actions.showGitDirectoryDiff(node.url)
                    }
                )
            }
            gitItems.append(
                .action("Show History", systemImage: "clock") {
                    actions.showGitHistory(node.url)
                }
            )
            if hasDirectoryChange {
                gitItems += [
                    .separator,
                    .action("Stage", systemImage: "plus.circle") {
                        actions.stageItem(node.url)
                    },
                    .action("Unstage", systemImage: "minus.circle") {
                        actions.unstageItem(node.url)
                    }
                ]
            }
            if depth > 0 {
                gitItems += [
                    .separator,
                    .action("Add to .gitignore", systemImage: "eye.slash") {
                        actions.addToGitignore(node.url)
                    }
                ]
            }
            items += [.separator, .submenu("Git", items: gitItems)]
        }

        items += [
            .separator,
            .submenu("Local History", items: [
                .action("Show Project Local History…", systemImage: "clock.arrow.circlepath") {
                    actions.showProjectLocalHistory()
                }
            ]),
            .submenu("Mark Directory As", items: directoryMarkMenuItems)
        ]
        if depth > 0 {
            items.append(fileColorSubmenu(for: node.url))
        }
        items += [
            openInSubmenu(for: node.url),
            .separator,
            .action("Reload from Disk", systemImage: "arrow.clockwise") {
                actions.refreshWorkspace()
            }
        ]
        return items
    }

    private var directoryMarkMenuItems: [MacIDEAContextMenuItem] {
        WorkspaceDirectoryMark.allCases.map { mark in
            .action(
                directoryMarkTitle(mark),
                iconKind: MacIDEAIcons.kind(for: mark),
                shortcut: currentDirectoryMark == mark ? "✓" : nil
            ) {
                actions.markDirectory(node.url, as: mark)
            }
        }
    }

    private func directoryMarkTitle(_ mark: WorkspaceDirectoryMark) -> String {
        switch mark {
        case .plain: "Normal Folder"
        case .sources: "Sources Root"
        case .resources: "Resources Root"
        case .excluded: "Excluded"
        case .module: "Module Root"
        case .package: "Package"
        }
    }

    private var fileContextMenuItems: [MacIDEAContextMenuItem] {
        let parentDirectory = node.url.deletingLastPathComponent()
        let change = gitChange
        var items: [MacIDEAContextMenuItem] = [
            .action("Open") {
                actions.openFile(node.url)
            },
            newItemSubmenu(targetDirectory: parentDirectory),
            .separator,
            .action("Cut", systemImage: "scissors") {
                actions.cutItem(node.url)
            },
            .action("Copy", systemImage: "doc.on.doc") {
                actions.copyItem(node.url)
            },
            .action("Paste", systemImage: "doc.on.clipboard", isEnabled: actions.canPaste(into: parentDirectory)) {
                actions.paste(into: parentDirectory)
            },
            copyPathSubmenu(for: node.url),
            .separator,
            .action("Duplicate") {
                actions.duplicate(node.url)
            },
            .action("Rename…") {
                actions.requestRename(node.url)
            },
            .action("Move to Trash", systemImage: "trash", role: .destructive) {
                actions.requestDelete(node.url, false)
            }
        ]

        var compareItems: [MacIDEAContextMenuItem] = [
            .action("Compare With Clipboard", systemImage: "doc.on.clipboard") {
                actions.compareWithClipboard(node.url)
            },
            .action("Compare With…", systemImage: "arrow.left.arrow.right") {
                actions.compareWithFile(node.url)
            }
        ]
        if let selectedForCompare = actions.pendingCompareFileURL(),
           selectedForCompare != node.url.standardizedFileURL {
            compareItems.append(
                .action("Compare with '\(selectedForCompare.lastPathComponent)'", systemImage: "square.split.2x1") {
                    actions.compareWithSelected(node.url)
                }
            )
        }
        compareItems.append(
            .action("Select for Compare", systemImage: "pin") {
                actions.selectForCompare(node.url)
            }
        )
        items += [.separator, .submenu("Compare", items: compareItems)]

        if hasGitRepository {
            var gitItems: [MacIDEAContextMenuItem] = [
                .action("Commit…", systemImage: "checkmark.circle") {
                    actions.commitItem(node.url)
                }
            ]
            if let change {
                gitItems.append(
                    .action("Show Git Diff", systemImage: "arrow.triangle.branch") {
                        actions.selectChange(change)
                    }
                )
            }
            gitItems += [
                .action("Show History", systemImage: "clock") {
                    actions.showGitHistory(node.url)
                },
                .action(
                    "Annotate with Git Blame",
                    systemImage: "person.text.rectangle",
                    shortcut: actions.isBlameVisible(for: node.url) ? "✓" : nil
                ) {
                    actions.toggleBlame(node.url)
                }
            ]
            if let change {
                gitItems.append(.separator)
                if !change.isStaged {
                    gitItems.append(
                        .action("Stage", systemImage: "plus.circle") {
                            actions.stageItem(node.url)
                        }
                    )
                } else {
                    gitItems.append(
                        .action("Unstage", systemImage: "minus.circle") {
                            actions.unstageItem(node.url)
                        }
                    )
                }
                gitItems.append(
                    .action("Rollback…", systemImage: "arrow.uturn.backward", role: .destructive) {
                        actions.requestRollback(node.url)
                    }
                )
            }
            gitItems += [
                .separator,
                .action("Add to .gitignore", systemImage: "eye.slash") {
                    actions.addToGitignore(node.url)
                }
            ]
            items += [.submenu("Git", items: gitItems)]
        }

        items += [
            .submenu("Local History", items: [
                .action("Show History…", systemImage: "clock.arrow.circlepath") {
                    actions.showLocalHistory(node.url)
                }
            ]),
            fileColorSubmenu(for: node.url),
            openInSubmenu(for: node.url),
            .separator,
            .action("Reload from Disk", systemImage: "arrow.clockwise") {
                actions.reloadFromDisk(node.url)
            }
        ]
        return items
    }

    private var gitStatusColor: Color? {
        guard let kind = gitChangeKind else {
            return nil
        }
        switch kind {
        case .modified: return MacIDEATheme.accent
        case .added, .copied: return MacIDEATheme.success
        case .deleted: return MacIDEATheme.error
        case .moved: return MacIDEATheme.skill
        case .conflicted: return MacIDEATheme.warning
        }
    }

}

private struct ProjectItemNameDialogPresenter: NSViewRepresentable {
    @EnvironmentObject private var model: AppModel

    func makeCoordinator() -> ProjectItemNameDialogPanelCoordinator {
        ProjectItemNameDialogPanelCoordinator(model: model)
    }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // Wait for the anchor to join its owning window, without nesting AppKit's event loop.
        DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
            guard let view else { return }
            coordinator?.update(parent: view.window)
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: ProjectItemNameDialogPanelCoordinator) {
        coordinator.close()
    }
}

private final class ProjectItemNameDialogPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
private final class ProjectItemNameDialogPanelCoordinator: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var panel: NSPanel?
    private var requestID: UUID?
    private var parentObservers: [NSObjectProtocol] = []

    init(model: AppModel) {
        self.model = model
    }

    func update(parent: NSWindow?) {
        guard let request = model.projectItemEditRequest, request.kind != .rename,
              let parent else {
            close()
            return
        }
        guard requestID != request.id else { return }
        close()
        requestID = request.id
        let panel = ProjectItemNameDialogPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 78),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel
        panel.appearance = model.settings.themePreference.windowAppearance
        panel.animationBehavior = .none
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self
        panel.contentViewController = NSHostingController(
            rootView: ProjectItemNameDialogContent(request: request, coordinator: self)
        )
        parent.addChildWindow(panel, ordered: .above)
        center()
        for notification in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            parentObservers.append(NotificationCenter.default.addObserver(
                forName: notification, object: parent, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.center() }
            })
        }
        parentObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: parent, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        })
        panel.makeKeyAndOrderFront(nil)
        center()
    }

    private func center() {
        guard let panel, let parent = panel.parent else { return }
        panel.setFrameOrigin(NSPoint(
            x: parent.frame.midX - panel.frame.width / 2,
            y: parent.frame.midY - panel.frame.height / 2
        ))
    }

    func close() {
        parentObservers.forEach(NotificationCenter.default.removeObserver)
        parentObservers.removeAll()
        let previousPanel = panel
        panel = nil
        requestID = nil
        previousPanel?.delegate = nil
        if let previousPanel {
            previousPanel.parent?.removeChildWindow(previousPanel)
            previousPanel.close()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        cancel()
    }

    func windowDidResize(_ notification: Notification) {
        // Hosting content can settle its size after the first placement.
        // Keep the final panel frame centered on the whole owning window.
        center()
    }

    func submit(_ name: String) {
        guard let requestID, model.projectItemEditRequest?.id == requestID,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { @MainActor in
            guard model.projectItemEditRequest?.id == requestID else { return }
            await model.performProjectItemEdit(named: name)
            update(parent: panel?.parent)
        }
    }

    func cancel() {
        if model.projectItemEditRequest?.id == requestID {
            model.cancelProjectItemEdit()
        }
        close()
    }
}

private struct ProjectItemNameDialogContent: View {
    let request: ProjectItemEditRequest
    let coordinator: ProjectItemNameDialogPanelCoordinator
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            Text(LocalizedStringKey(title))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)

            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 8)
                .frame(height: 30)
                .foregroundStyle(MacIDEATheme.primaryText)
                .focused($nameFocused)
                .onSubmit { coordinator.submit(name) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(width: 340, height: 78)
        .macideaContextMenuSurface()
        .task {
            await Task.yield()
            nameFocused = true
        }
        .onExitCommand { coordinator.cancel() }
    }

    private var title: String {
        request.kind == .createDirectory ? "New Directory" : request.template.dialogTitle
    }
}

private struct ProjectItemNameDialog: View {
    @Environment(\.dismiss) private var dismiss
    let request: ProjectItemEditRequest
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @FocusState private var nameFieldFocused: Bool

    init(
        request: ProjectItemEditRequest,
        onSubmit: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.request = request
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        _name = State(initialValue: request.kind == .rename ? request.targetURL.lastPathComponent : "")
    }

    var body: some View {
        standardNameDialog
    }

    private var standardNameDialog: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(LocalizedStringKey(title))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.primaryText)
                Text(LocalizedStringKey(message))
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }

            TextField(LocalizedStringKey(placeholder), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFieldFocused)
                .onSubmit(submit)

            HStack {
                Spacer()
                Button("Cancel") {
                    onCancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .macideaPointer()

                Button(actionTitle, action: submit)
                    .buttonStyle(.borderedProminent)
                    .macideaPointer()
                    .tint(MacIDEATheme.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 430)
        .background(MacIDEATheme.raised)
        .onAppear { nameFieldFocused = true }
    }

    private var title: String {
        switch request.kind {
        case .createFile: request.template.dialogTitle
        case .createDirectory: "New Directory"
        case .rename: "Rename"
        }
    }

    private var message: String {
        switch request.kind {
        case .createFile: "Create a file in '\(request.targetURL.lastPathComponent)'."
        case .createDirectory: "Create a directory in '\(request.targetURL.lastPathComponent)'."
        case .rename: "Rename '\(request.targetURL.lastPathComponent)'."
        }
    }

    private var placeholder: String {
        switch request.kind {
        case .createFile: "File name"
        case .createDirectory: "Directory name"
        case .rename: "New name"
        }
    }

    private var actionTitle: String {
        request.kind == .rename ? "Rename" : "Create"
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit() {
        guard !trimmedName.isEmpty else { return }
        onSubmit(trimmedName)
    }
}
