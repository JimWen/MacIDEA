import AppKit
import MacIDEAAIAgentModule
import MacIDEACoreContracts
import SwiftUI
import UniformTypeIdentifiers

struct AIAgentToolWindowView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let feature = model.aiAgentFeatureIfActive {
                AIAgentPanelView(feature: feature)
            } else {
                VStack(spacing: 0) {
                    MacIDEAToolWindowHeader(
                        title: "AI Agent",
                        systemImage: "sparkles",
                        onMinimize: { model.isAIAgentVisible = false }
                    ) {
                        Button {
                            model.showSettings(category: .ai)
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .macideaIconButton()
                        .help("AI Agent Settings")
                    }
                    Spacer()
                    if model.isAIAgentActivating {
                        VStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Starting AI Agent…")
                                .font(MacIDEATheme.smallFont)
                                .foregroundStyle(MacIDEATheme.secondaryText)
                        }
                    } else if let error = model.aiAgentActivationError {
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 22))
                                .foregroundStyle(MacIDEATheme.warning)
                            Text(error)
                                .font(MacIDEATheme.smallFont)
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                            Button("Retry") {
                                Task { await model.activateAIAgentModule() }
                            }
                            .buttonStyle(MacIDEASecondaryButtonStyle())
                        }
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .task { await model.activateAIAgentModule() }
                    }
                    Spacer()
                }
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.sidebar)
        .accessibilityIdentifier("ai-agent-tool-window")
    }
}

private struct AIAgentPanelView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var feature: AIAgentFeatureModel
    @State private var isThreadDrawerPresented = false
    @State private var isNewWorktreeSheetPresented = false
    @State private var newWorktreeBranchDraft = ""
    @State private var renamingThreadID: UUID?
    @State private var renameDraft = ""
    @State private var isDropTargeted = false

    private static let supportedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]
    private var activeThread: AIAgentThread? { feature.selectedThread }

    private var runningThreadCount: Int {
        feature.threads.filter(\.isRunning).count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            contextStrip
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if let banner = feature.statusBannerMessage {
                statusBanner(banner)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            }

            if feature.isDiffPanelVisible {
                AIAgentDiffReviewPanel(feature: feature)
            } else {
                AIAgentTimelineView(feature: feature)
            }

            if let queued = activeThread?.queuedPrompts, !queued.isEmpty {
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                queuedPromptsBar(queued)
            }

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            AIAgentComposerView(feature: feature)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(MacIDEATheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFileProviders(providers)
        }
        .sheet(isPresented: $isNewWorktreeSheetPresented) {
            newWorktreeDialog
        }
        .task(id: model.workspaceURL?.standardizedFileURL.path) {
            if let path = model.workspaceURL?.standardizedFileURL.path {
                feature.loadWorkspace(at: path)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 4) {
            Button {
                isThreadDrawerPresented.toggle()
            } label: {
                HStack(spacing: 5) {
                    statusDot(for: activeThread)
                    Text(activeThread?.title ?? "AI Agent")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
                .padding(.horizontal, 6)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .frame(height: 24)
                .background(MacIDEATheme.raised.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .layoutPriority(-1)
            .macideaPointer()
            .help("Switch or manage AI Agent threads")
            .popover(isPresented: $isThreadDrawerPresented, arrowEdge: .bottom) {
                threadDrawerPopover
            }

            if runningThreadCount > 0 && !(activeThread?.isRunning ?? false) {
                Text("\(runningThreadCount)")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(MacIDEATheme.accent.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
                    .help("\(runningThreadCount) background AI Agent thread(s) running")
            }

            Button {
                _ = feature.createThread()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 12, weight: .medium))
            }
            .macideaIconButton()
            .help("New Thread")

            diffToggleButton

            Button {
                model.showSettings(category: .ai)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
            }
            .macideaIconButton()
            .help("AI Agent Settings")

            Button {
                model.isAIAgentVisible = false
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
            }
            .macideaIconButton()
            .help("Hide AI Agent")
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(MacIDEATheme.toolHeader)
    }

    private var diffToggleButton: some View {
        let count = feature.workingTreeDiff.files.count
        let adds = feature.workingTreeDiff.totalAdditions
        let dels = feature.workingTreeDiff.totalDeletions
        return Button {
            feature.isDiffPanelVisible.toggle()
            if feature.isDiffPanelVisible {
                Task { await feature.refreshWorkingTreeDiff() }
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        if adds > 0 {
                            Text("+\(adds)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.success)
                        }
                        if dels > 0 {
                            Text("-\(dels)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.error)
                        }
                    }
                }
                .fixedSize()

                HStack(spacing: 3) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    }
                }
                .fixedSize()
            }
            .foregroundStyle(feature.isDiffPanelVisible ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
            .padding(.horizontal, 5)
            .frame(height: 22)
            .background(
                feature.isDiffPanelVisible
                    ? MacIDEATheme.accent.opacity(0.14)
                    : MacIDEATheme.raised.opacity(0.55)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .help(count > 0 ? "Toggle Diff Review (\(count) files, +\(adds)/-\(dels))" : "Toggle Diff Review & Commit")
    }

    private var contextStrip: some View {
        HStack(spacing: 6) {
            Menu {
                if let branch = activeThread?.worktreeBranch {
                    Text("Isolated worktree: \(branch)")
                    Button("Open Worktree in New Tab/Window") {
                        if let path = activeThread?.worktreePath {
                            model.openProject(URL(fileURLWithPath: path, isDirectory: true))
                        }
                    }
                    Button("Remove Worktree & Return to Workspace", role: .destructive) {
                        if let id = activeThread?.id {
                            Task { await feature.removeWorktree(for: id) }
                        }
                    }
                } else {
                    Button("Isolate Thread in New Git Worktree…") {
                        newWorktreeBranchDraft = ""
                        isNewWorktreeSheetPresented = true
                    }
                    Button("New Isolated Worktree Thread") {
                        Task { await feature.createIsolatedWorktreeThread() }
                    }
                }
                Divider()
                Button("Fork Thread") {
                    if let id = activeThread?.id {
                        _ = feature.forkThread(id)
                    }
                }
                Button("Copy Transcript as Markdown") {
                    if let id = activeThread?.id {
                        let md = feature.exportThreadMarkdown(id)
                        if !md.isEmpty {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(md, forType: .string)
                            model.showNotification("Copied AI Agent transcript as Markdown")
                        }
                    }
                }
                Button("Refresh Git Diff") {
                    Task { await feature.refreshWorkingTreeDiff() }
                }
                Button("Clear Thread History") {
                    Task { await feature.clearSelectedThreadHistory() }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: activeThread?.worktreeBranch != nil ? "arrow.triangle.branch" : "folder")
                        .font(.system(size: 10))
                        .foregroundStyle(activeThread?.worktreeBranch != nil ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                    Text(activeThread?.worktreeBranch ?? (feature.workingTreeDiff.branchName.isEmpty ? model.projectName : feature.workingTreeDiff.branchName))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if activeThread?.worktreeBranch != nil {
                        Text("WT")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(MacIDEATheme.accent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(MacIDEATheme.accent.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .layoutPriority(-1)
            .macideaPointer()

            Spacer(minLength: 4)

            if let usage = activeThread?.totalUsage, usage.totalTokens > 0 {
                HStack(spacing: 4) {
                    Text(Self.formatTokenCount(usage.totalTokens))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                    if let cost = usage.costUSD, cost > 0 {
                        Text(String(format: "$%.3f", cost))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                    }
                }
                .fixedSize()
            }

            if let sessionID = activeThread?.providerSessionID, !sessionID.isEmpty {
                Text("#\(sessionID.prefix(6))")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .fixedSize()
                    .help("Provider session: \(sessionID)")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(MacIDEATheme.sidebar)
    }

    private func statusBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(MacIDEATheme.accent)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(MacIDEATheme.primaryText)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MacIDEATheme.accent.opacity(0.08))
    }

    private func queuedPromptsBar(_ queued: [AIAgentQueuedPrompt]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    .font(.system(size: 10))
                    .foregroundStyle(MacIDEATheme.warning)
                Text("Queued follow-ups (\(queued.count))")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Spacer()
            }
            ForEach(queued) { item in
                HStack(spacing: 6) {
                    Text(item.prompt)
                        .font(.system(size: 11))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button("Steer") {
                        feature.steerWithQueuedPrompt(id: item.id)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(MacIDEATheme.accent)
                    .macideaPointer()
                    .help("Interrupt current turn and run this prompt immediately")

                    Button {
                        feature.removeQueuedPrompt(id: item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .macideaPointer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(MacIDEATheme.inputBackground)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MacIDEATheme.raised.opacity(0.45))
    }

    // MARK: - Thread Drawer Popover

    private var threadDrawerPopover: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                TextField("Search threads…", text: $feature.threadSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !feature.threadSearchQuery.isEmpty {
                    Button {
                        feature.threadSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(MacIDEATheme.inputBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(MacIDEATheme.inputBorder, lineWidth: 1))
            .padding(10)

            HStack(spacing: 6) {
                Button {
                    _ = feature.createThread()
                    isThreadDrawerPresented = false
                } label: {
                    Label("New Thread", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())

                Button {
                    isThreadDrawerPresented = false
                    Task { await feature.createIsolatedWorktreeThread() }
                } label: {
                    Label("Worktree", systemImage: "arrow.triangle.branch")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(feature.filteredThreads) { thread in
                        threadRow(thread)
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 300)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            HStack {
                Toggle("Show archived", isOn: $feature.showArchivedThreads)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Spacer()
                Text("\(feature.threads.count) threads")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .frame(width: 310)
        .background(MacIDEATheme.raised)
    }

    private func threadRow(_ thread: AIAgentThread) -> some View {
        let isSelected = thread.id == feature.selectedThreadID
        return HStack(spacing: 7) {
            statusDot(for: thread)
            VStack(alignment: .leading, spacing: 2) {
                if renamingThreadID == thread.id {
                    TextField("Thread title", text: $renameDraft, onCommit: {
                        feature.renameThread(thread.id, to: renameDraft)
                        renamingThreadID = nil
                    })
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                } else {
                    HStack(spacing: 4) {
                        if thread.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(MacIDEATheme.accent)
                        }
                        Text(thread.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 6) {
                    Text(thread.backend.shortTitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                    if let wt = thread.worktreeBranch {
                        Label(wt, systemImage: "arrow.triangle.branch")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.accent)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("\(thread.turns.count) turns")
                        .font(.system(size: 10))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(isSelected ? MacIDEATheme.subtleSelection : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture {
            feature.selectThread(thread.id)
            isThreadDrawerPresented = false
        }
        .macideaContextMenu {
            [
                .action(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin") {
                    feature.togglePinThread(thread.id)
                },
                .action("Fork Thread", systemImage: "arrow.triangle.branch") {
                    _ = feature.forkThread(thread.id)
                    isThreadDrawerPresented = false
                },
                .action("Copy Markdown", systemImage: "doc.on.doc") {
                    let md = feature.exportThreadMarkdown(thread.id)
                    if !md.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(md, forType: .string)
                        model.showNotification("Copied AI Agent transcript as Markdown")
                    }
                },
                .action("Rename…", systemImage: "pencil") {
                    renameDraft = thread.title
                    renamingThreadID = thread.id
                },
                .action(thread.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox") {
                    feature.toggleArchiveThread(thread.id)
                },
                .separator,
                .action("Delete", systemImage: "trash", role: .destructive) {
                    Task { await feature.deleteThread(thread.id) }
                }
            ]
        }
    }

    private func handleDroppedFileProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let droppedURL: URL?
                if let data = item as? Data {
                    droppedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    droppedURL = url
                } else if let str = item as? String {
                    droppedURL = URL(string: str)
                } else {
                    droppedURL = nil
                }
                guard let url = droppedURL?.standardizedFileURL else { return }
                Task { @MainActor in
                    attachDroppedURL(url)
                }
            }
        }
        return accepted
    }

    private func attachDroppedURL(_ url: URL) {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard !isDir else {
            model.showNotification("Drop individual workspace files or images to attach.")
            return
        }
        let ext = url.pathExtension.lowercased()
        if Self.supportedImageExtensions.contains(ext) {
            feature.addAttachment(AIAgentContextAttachment(
                kind: .image(path: url.path, displayName: url.lastPathComponent)
            ))
            return
        }
        let rootPath = activeThread?.effectiveRootPath ?? model.workspaceURL?.standardizedFileURL.path
        if let rootPath {
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
            let canonicalDropped = url.resolvingSymlinksInPath().standardizedFileURL
            let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
            if canonicalDropped.path.hasPrefix(rootPrefix) {
                let relative = String(canonicalDropped.path.dropFirst(rootPrefix.count))
                feature.addAttachment(AIAgentContextAttachment(kind: .file(relativePath: relative)))
                return
            }
        }
        model.showNotification("Drop files from inside the active workspace or an image file to attach.")
    }

    private var newWorktreeDialog: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Isolate Thread in Git Worktree")
                .font(.system(size: 14, weight: .semibold))
            Text("Create a sibling Git worktree branch so the agent can edit and run tests without touching your current checkout.")
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
            TextField("Branch name (optional, e.g. agent/fix-auth)", text: $newWorktreeBranchDraft)
                .macideaSettingsTextField()
            HStack {
                Spacer()
                Button("Cancel") {
                    isNewWorktreeSheetPresented = false
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
                Button("Create Worktree") {
                    let branch = newWorktreeBranchDraft
                    isNewWorktreeSheetPresented = false
                    Task { await feature.attachWorktreeToSelectedThread(branchName: branch) }
                }
                .buttonStyle(MacIDEAPrimaryButtonStyle(
                    backgroundColor: MacIDEATheme.settingsPrimaryAction,
                    restingOpacity: 1
                ))
            }
        }
        .padding(16)
        .frame(width: 380)
        .background(MacIDEATheme.settingsSurface)
    }

    @ViewBuilder
    private func statusDot(for thread: AIAgentThread?) -> some View {
        let color: Color = {
            guard let thread else { return MacIDEATheme.tertiaryText }
            if thread.hasPendingApproval { return MacIDEATheme.warning }
            if thread.isRunning { return MacIDEATheme.accent }
            if thread.turns.last?.status == .failed { return MacIDEATheme.error }
            if !thread.turns.isEmpty { return MacIDEATheme.success }
            return MacIDEATheme.tertiaryText
        }()
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
    }

    private static func formatTokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM tok", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fk tok", Double(count) / 1_000.0)
        }
        return "\(count) tok"
    }
}
