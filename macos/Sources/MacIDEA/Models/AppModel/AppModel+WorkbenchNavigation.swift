import Foundation
import MacIDEACoreContracts

@MainActor
extension AppModel {
    func openFile(
        _ url: URL,
        isReadOnly: Bool = false,
        displayPath: String? = nil,
        allowExternal: Bool = false
    ) {
        if selectedSidebar == .database {
            selectedSidebar = .project
        }
        if selectedChange != nil { selectedChange = nil }
        if activeFileComparison != nil { activeFileComparison = nil }
        closeGitCommitDiff()
        closeBranchComparison()
        if editorNavigationTarget != nil { editorNavigationTarget = nil }
        terminalPlacementFeature.activateDocument()
        // SVG remains a text document so edits, saves, and previews share one buffer.
        if let mediaKind = MediaDocumentKind.from(url: url) {
            openMediaFile(url, kind: mediaKind)
            return
        }
        mediaFeature.deactivate()
        documentFeature.openFile(url, isReadOnly: isReadOnly, displayPath: displayPath, allowExternal: allowExternal)
    }

    var projectItemClipboard: ProjectItemClipboard? {
        workspaceFeature.itemClipboard
    }

    func copyProjectItem(_ url: URL) {
        workspaceFeature.copyProjectItem(url)
    }

    func cutProjectItem(_ url: URL) {
        workspaceFeature.cutProjectItem(url)
    }

    func canPasteProjectItem(into targetURL: URL) -> Bool {
        workspaceFeature.canPasteProjectItem(into: targetURL)
    }

    func pasteProjectItem(into targetURL: URL) async {
        await workspaceFeature.pasteProjectItem(into: targetURL)
    }

    func copyProjectItemReference(_ url: URL, kind: CopyReferenceKind) {
        let value: String
        let message: String
        switch kind {
        case .absolutePath:
            value = url.path
            message = "Copied path"
        case .relativePath:
            let relativeValue = relativePath(for: url)
            value = relativeValue.isEmpty ? "." : relativeValue
            message = "Copied relative path"
        case .fileName:
            value = url.lastPathComponent
            message = "Copied file name"
        case .pathWithLine(let line):
            let relativeValue = relativePath(for: url)
            let base = relativeValue.isEmpty ? url.lastPathComponent : relativeValue
            value = "\(base):\(max(1, line))"
            message = "Copied reference"
        }
        platformUI.copyToClipboard(value)
        showNotification(message)
    }

    func reloadFileFromDisk(_ url: URL) async {
        let normalized = url.standardizedFileURL
        if let document = openDocuments.first(where: { $0.url.standardizedFileURL == normalized }) {
            if document.isDirty {
                showNotification("Save or discard unsaved changes before reloading \(normalized.lastPathComponent)")
                return
            }
            do {
                try document.reloadFromDisk()
                showNotification("Reloaded \(normalized.lastPathComponent) from disk")
            } catch {
                showNotification(error.localizedDescription)
            }
            return
        }
        await refreshWorkspace()
        showNotification("Reloaded \(normalized.lastPathComponent) from disk")
    }

    func toggleSoftWrap() {
        settings.editorSoftWrapEnabled.toggle()
    }

    func increaseEditorFontSize() {
        settings.editorFontSize = min(28, settings.editorFontSize + 1)
    }

    func decreaseEditorFontSize() {
        settings.editorFontSize = max(10, settings.editorFontSize - 1)
    }

    func resetEditorFontSize() {
        settings.editorFontSize = 13
    }

    func selectAdjacentEditorTab(offset: Int) {
        let items = editorTabItems
        guard items.count > 1 else { return }
        let currentItem: EditorTabItem?
        if let terminal = activeEditorTerminalSession {
            currentItem = .terminal(terminal.id)
        } else if let media = activeMediaDocument {
            currentItem = .media(media.id)
        } else if let document = activeDocument {
            currentItem = .document(document.id)
        } else {
            currentItem = nil
        }
        guard let currentItem,
              let index = items.firstIndex(of: currentItem) else { return }
        let nextIndex = (index + offset + items.count) % items.count
        switch items[nextIndex] {
        case .document(let id):
            if let document = openDocuments.first(where: { $0.id == id }) {
                selectEditorDocument(document)
            } else if let url = deferredTabs[id] { openFile(url) }
        case .media(let id):
            if let media = openMediaDocuments.first(where: { $0.id == id }) {
                selectMediaDocument(media)
            }
        case .terminal(let id):
            if let session = editorTerminalSessions.first(where: { $0.id == id }) {
                selectEditorTerminalSession(session)
            }
        }
    }

    func navigateToError(forward: Bool) {
        guard let document = activeDocument else { return }
        let normalizedURL = document.url.standardizedFileURL
        let diagnostics = editorDiagnosticsStore.diagnostics(for: normalizedURL)
            .sorted { lhs, rhs in
                if lhs.line != rhs.line { return lhs.line < rhs.line }
                return lhs.utf16Column < rhs.utf16Column
            }
        guard !diagnostics.isEmpty else {
            showNotification("No problems in \(normalizedURL.lastPathComponent)")
            return
        }
        let currentLine = editorCaret?.url.standardizedFileURL == normalizedURL ? (editorCaret?.line ?? 1) : 1
        let currentColumn = editorCaret?.url.standardizedFileURL == normalizedURL ? (editorCaret?.utf16Column ?? 0) : 0
        let target: EditorDiagnostic
        if forward {
            target = diagnostics.first {
                $0.line > currentLine || ($0.line == currentLine && $0.utf16Column > currentColumn)
            } ?? diagnostics[0]
        } else {
            target = diagnostics.last {
                $0.line < currentLine || ($0.line == currentLine && $0.utf16Column < currentColumn)
            } ?? diagnostics[diagnostics.count - 1]
        }
        editorNavigationTarget = EditorNavigationTarget(
            url: normalizedURL,
            line: target.line,
            utf16Column: target.utf16Column,
            selectsWholeLine: false
        )
    }

    func requestEditorLineEdit(_ kind: EditorLineEditCommandKind) {
        guard let document = activeDocument, !document.isReadOnly else { return }
        editorLineEditRequest = EditorLineEditCommandRequest(documentID: document.id, kind: kind)
    }

    func consumeEditorLineEditRequest(id: UUID) -> Bool {
        guard editorLineEditRequest?.id == id else { return false }
        editorLineEditRequest = nil
        return true
    }

    func requestEditorFold(_ kind: EditorFoldCommandKind) {
        guard let document = activeDocument else { return }
        let request = EditorFoldCommandRequest(documentID: document.id, kind: kind)
        pendingFoldRequest = request
        editorFoldRequests.send(request)
    }

    func consumeEditorFoldRequest(id: UUID) -> Bool {
        guard pendingFoldRequest?.id == id else { return false }
        pendingFoldRequest = nil
        return true
    }

    func requestEditorSplit(_ kind: EditorSplitCommandKind) {
        editorSplitRequest = EditorSplitCommandRequest(kind: kind)
    }

    func hideAllToolWindows() {
        let hadVisible = isSidebarVisible || isGitLogVisible || isTerminalVisible
            || isReferencesVisible || isProblemsVisible || isRunVisible
            || isTestsVisible || isDebugVisible
            || isAIAgentToolWindowSelected || isHTTPClientToolWindowSelected || isCargoToolWindowSelected || isGoToolWindowSelected
            || !workbenchDockFeature.activeCustomToolByZone.isEmpty
        guard hadVisible else {
            isSidebarVisible = true
            return
        }
        isSidebarVisible = false
        isGitLogVisible = false
        isTerminalVisible = false
        isReferencesVisible = false
        isProblemsVisible = false
        isRunVisible = false
        isTestsVisible = false
        isDebugVisible = false
        workbenchDockFeature.hideAllCustomTools()
        if isAIAgentToolWindowSelected { toggleAIAgent() }
        if isHTTPClientToolWindowSelected { toggleHTTPClient() }
        if isCargoToolWindowSelected { toggleCargoProject() }
        if isGoToolWindowSelected { toggleGoProject() }
    }

    func resetWorkbenchLayout() {
        workbenchLayoutResetRequest &+= 1
    }

    func selectActiveFileInProjectTree() {
        guard let url = activeDocument?.url, canRevealInProjectTree(url) else { return }
        selectedSidebar = .project
        isSidebarVisible = true
        revealInProjectTree(url)
    }

    func togglePluginPanel() {
        togglePluginPanelRequest &+= 1
    }
}
