import AppKit
import SwiftUI

/// Native AppKit single-line filter input used by GoLand-style floating popups
/// (`Recent Files ⌘E`, `File Structure ⌘F12`, `Switch View or Keymap ⌃\``).
/// Synchronously completes `MacFocusHandoffCoordinator` on attach so zero
/// keystrokes ever leak back into the underlying code editor.
struct QuickPopupFilterField: NSViewRepresentable {
    let target: FocusHandoffTarget
    let placeholder: String
    @Binding var text: String
    let onKeyEvent: (NSEvent) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onKeyEvent: onKeyEvent)
    }

    func makeNSView(context: Context) -> QuickPopupFilterTextField {
        let field = QuickPopupFilterTextField(frame: .zero)
        field.focusTarget = target
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13.5)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingHead
        field.stringValue = text
        field.delegate = context.coordinator
        field.onKeyEvent = { [weak coordinator = context.coordinator] event in
            coordinator?.onKeyEvent(event) ?? false
        }
        return field
    }

    func updateNSView(_ nsView: QuickPopupFilterTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onKeyEvent = onKeyEvent
        nsView.placeholderString = placeholder
        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() {
                let end = (text as NSString).length
                editor.selectedRange = NSRange(location: end, length: 0)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onKeyEvent: (NSEvent) -> Bool

        init(text: Binding<String>, onKeyEvent: @escaping (NSEvent) -> Bool) {
            self.text = text
            self.onKeyEvent = onKeyEvent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if text.wrappedValue != field.stringValue {
                text.wrappedValue = field.stringValue
            }
        }
    }
}

final class QuickPopupFilterTextField: NSTextField {
    var focusTarget: FocusHandoffTarget = .recentFiles
    var onKeyEvent: ((NSEvent) -> Bool)?
    private var keyMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard let window else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window === NSApp.keyWindow else { return event }
            if (self.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true {
                return event
            }
            if self.onKeyEvent?(event) == true {
                return nil
            }
            return event
        }
        MacFocusHandoffCoordinator.shared.complete(
            for: focusTarget,
            responder: self,
            in: window
        ) { [weak self] events in
            guard let self else { return }
            for event in events {
                if self.onKeyEvent?(event) == true {
                    if event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76 { break }
                    continue
                }
                if let editor = self.currentEditor() ?? (self.window?.firstResponder as? NSTextView) {
                    editor.keyDown(with: event)
                }
            }
        }
    }

    private func removeMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }
}

/// GoLand-aligned `Recent Files (⌘E)` two-column floating popup:
/// left column lists docked tool windows with live shortcuts; right column lists
/// recently opened files in MRU order with filter, "Show edited only", and Backspace removal.
struct RecentFilesPopoverView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var quickPopups: QuickPopupsState

    private enum Column {
        case toolWindows
        case files
    }

    private struct ToolWindowEntry: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        let commandID: String
    }

    @State private var query = ""
    @State private var showEditedOnly = false
    @State private var activeColumn: Column = .files
    @State private var selectedFileIndex = 0
    @State private var selectedToolIndex = 0

    private var toolWindows: [ToolWindowEntry] {
        var entries: [ToolWindowEntry] = [
            ToolWindowEntry(id: "project", title: "Project", systemImage: "folder", commandID: "toggle-project"),
            ToolWindowEntry(id: "commit", title: "Commit", systemImage: "checkmark.circle", commandID: "toggle-commit"),
            ToolWindowEntry(id: "find", title: "Find", systemImage: "magnifyingglass", commandID: "toggle-find"),
            ToolWindowEntry(id: "structure", title: "Structure", systemImage: "list.bullet.indent", commandID: "toggle-structure"),
            ToolWindowEntry(id: "run", title: "Run", systemImage: "play.fill", commandID: "toggle-run"),
            ToolWindowEntry(id: "debug", title: "Debug", systemImage: "ladybug.fill", commandID: "toggle-debug"),
            ToolWindowEntry(id: "problems", title: "Problems", systemImage: "exclamationmark.triangle", commandID: "toggle-problems"),
            ToolWindowEntry(id: "git", title: "Git", systemImage: "arrow.triangle.branch", commandID: "toggle-git-log"),
            ToolWindowEntry(id: "terminal", title: "Terminal", systemImage: "terminal", commandID: "toggle-terminal"),
            ToolWindowEntry(id: "database", title: "Database", systemImage: "cylinder", commandID: "toggle-database")
        ]
        if model.isAIAgentAvailable {
            entries.append(ToolWindowEntry(id: "ai-agent", title: "AI Agent", systemImage: "sparkles", commandID: "toggle-ai-agent"))
        }
        if model.isHTTPClientAvailable {
            entries.append(ToolWindowEntry(id: "http", title: "HTTP Client", systemImage: "network", commandID: "toggle-http-client"))
        }
        entries.append(ToolWindowEntry(id: "plugins", title: "Plugins", systemImage: "puzzlepiece.extension", commandID: "toggle-plugins"))
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return entries }
        return entries.filter { $0.title.lowercased().contains(needle) }
    }

    private var recentFileURLs: [URL] {
        var ordered: [URL] = []
        var seen = Set<String>()
        func appendUnique(_ url: URL) {
            let norm = url.standardizedFileURL
            if seen.insert(norm.path).inserted {
                ordered.append(norm)
            }
        }
        for url in quickPopups.recentOpenedFileURLs {
            appendUnique(url)
        }
        for doc in model.openDocuments {
            appendUnique(doc.url)
        }
        let dirtyPaths = Set(model.openDocuments.filter(\.isDirty).map { $0.url.standardizedFileURL.path })
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ordered.filter { url in
            let path = url.standardizedFileURL.path
            if showEditedOnly {
                let isDirty = dirtyPaths.contains(path)
                let hasGitChange = model.gitTreeStatusProjection.change(relativePath: path) != nil
                if !isDirty && !hasGitChange { return false }
            }
            if !needle.isEmpty {
                let name = url.lastPathComponent.lowercased()
                let rel = relativeDisplayPath(for: url).lowercased()
                return name.contains(needle) || rel.contains(needle)
            }
            return true
        }
    }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { model.dismissRecentFiles() }

            VStack(spacing: 0) {
                headerBar
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                HStack(spacing: 0) {
                    toolWindowsColumn
                        .frame(width: 224)
                    Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
                    filesColumn
                        .frame(maxWidth: .infinity)
                }
                .frame(height: 360)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                footerBar
            }
            .frame(width: 680)
            .macideaPopupChrome()
            .padding(.top, 84)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            selectedFileIndex = recentFileURLs.count > 1 ? 1 : 0
            selectedToolIndex = 0
            activeColumn = recentFileURLs.isEmpty ? .toolWindows : .files
        }
        .onChange(of: query) { _ in
            selectedFileIndex = 0
            selectedToolIndex = 0
        }
        .onChange(of: showEditedOnly) { _ in
            selectedFileIndex = 0
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text("Recent Files")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacIDEATheme.primaryText)

            QuickPopupFilterField(
                target: .recentFiles,
                placeholder: "Type to filter…",
                text: $query,
                onKeyEvent: handleKeyEvent
            )
            .frame(height: 20)

            Toggle(isOn: $showEditedOnly) {
                Text("Show edited only")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var toolWindowsColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                Text("Tool Windows")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 2)

                let entries = toolWindows
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    let isSelected = activeColumn == .toolWindows && index == selectedToolIndex
                    HStack(spacing: 8) {
                        Image(systemName: entry.systemImage)
                            .font(.system(size: 12))
                            .foregroundStyle(isSelected ? Color.white : MacIDEATheme.secondaryText)
                            .frame(width: 16)
                        Text(entry.title)
                            .font(.system(size: 12.5))
                            .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let shortcut = model.keyboardShortcutFeature.displayText(for: entry.commandID) {
                            Text(shortcut)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : MacIDEATheme.tertiaryText)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(isSelected ? MacIDEATheme.accent : Color.clear)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        activateToolWindow(entry)
                    }
                }
            }
            .padding(6)
        }
    }

    private var filesColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                Text("Files")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 2)

                let urls = recentFileURLs
                if urls.isEmpty {
                    Text(showEditedOnly ? "No edited files" : "No recent files")
                        .font(MacIDEATheme.uiFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 20)
                } else {
                    ForEach(urls.indices, id: \.self) { index in
                        let url = urls[index]
                        let isSelected = activeColumn == .files && index == selectedFileIndex
                        let isOpen = model.openDocuments.contains { $0.url.standardizedFileURL.path == url.path }
                        HStack(spacing: 8) {
                            MacIDEAIcon(
                                kind: MacIDEAIcons.kind(for: url, isDirectory: false),
                                size: 14
                            )
                            Text(url.lastPathComponent)
                                .font(.system(size: 12.5, weight: isOpen ? .medium : .regular))
                                .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(relativeDisplayPath(for: url))
                                .font(.system(size: 11))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.8) : MacIDEATheme.tertiaryText)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isSelected ? MacIDEATheme.accent : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            openSelectedFile(url)
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    private var footerBar: some View {
        HStack {
            if activeColumn == .files,
               recentFileURLs.indices.contains(selectedFileIndex) {
                Text(recentFileURLs[selectedFileIndex].path)
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Tab switches columns · ⌫ removes file · ↩ opens · Esc closes")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(MacIDEATheme.sidebar.opacity(0.45))
    }

    private func relativeDisplayPath(for url: URL) -> String {
        guard let root = model.workspaceURL?.standardizedFileURL.path else {
            return url.deletingLastPathComponent().lastPathComponent
        }
        let path = url.standardizedFileURL.path
        if path.hasPrefix(root + "/") {
            let rel = String(path.dropFirst(root.count + 1))
            let parent = (rel as NSString).deletingLastPathComponent
            return parent.isEmpty ? "." : parent
        }
        return url.deletingLastPathComponent().path
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // Escape
            model.dismissRecentFiles()
            return true
        case 48: // Tab
            activeColumn = activeColumn == .files ? .toolWindows : .files
            return true
        case 123: // Left arrow
            if query.isEmpty {
                activeColumn = .toolWindows
                return true
            }
            return false
        case 124: // Right arrow
            if query.isEmpty {
                activeColumn = .files
                return true
            }
            return false
        case 125: // Down arrow
            moveSelection(delta: 1)
            return true
        case 126: // Up arrow
            moveSelection(delta: -1)
            return true
        case 36, 76: // Return / Enter
            confirmSelection()
            return true
        case 51: // Delete / Backspace removes item from recent list when query is empty
            if query.isEmpty, activeColumn == .files, recentFileURLs.indices.contains(selectedFileIndex) {
                let target = recentFileURLs[selectedFileIndex]
                model.removeRecentOpenedFile(target)
                let newCount = recentFileURLs.count
                if newCount == 0 {
                    selectedFileIndex = 0
                } else {
                    selectedFileIndex = min(selectedFileIndex, newCount - 1)
                }
                return true
            }
            return false
        default:
            return false
        }
    }

    private func moveSelection(delta: Int) {
        switch activeColumn {
        case .files:
            let count = recentFileURLs.count
            guard count > 0 else { return }
            selectedFileIndex = (selectedFileIndex + delta + count) % count
        case .toolWindows:
            let count = toolWindows.count
            guard count > 0 else { return }
            selectedToolIndex = (selectedToolIndex + delta + count) % count
        }
    }

    private func confirmSelection() {
        switch activeColumn {
        case .files:
            let urls = recentFileURLs
            guard urls.indices.contains(selectedFileIndex) else { return }
            openSelectedFile(urls[selectedFileIndex])
        case .toolWindows:
            let tools = toolWindows
            guard tools.indices.contains(selectedToolIndex) else { return }
            activateToolWindow(tools[selectedToolIndex])
        }
    }

    private func openSelectedFile(_ url: URL) {
        model.dismissRecentFiles()
        model.openFile(url)
    }

    private func activateToolWindow(_ entry: ToolWindowEntry) {
        model.dismissRecentFiles()
        model.performShortcutCommand(id: entry.commandID)
    }
}
