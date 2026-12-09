import Foundation

enum MacIDEAActionGroup: String, CaseIterable, Sendable {
    case run = "Run"
    case navigation = "Navigation"
    case window = "Window"
    case project = "Project"
    case history = "History"
}

struct MacIDEAAction: Identifiable, @unchecked Sendable {
    let id: String
    let title: String
    let subtitle: String
    let group: MacIDEAActionGroup
    let keyEquivalent: String?
    let perform: @MainActor @Sendable () -> Void

    init(
        id: String,
        title: String,
        subtitle: String,
        group: MacIDEAActionGroup,
        keyEquivalent: String? = nil,
        perform: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.group = group
        self.keyEquivalent = keyEquivalent
        self.perform = perform
    }

    var searchText: String { "\(title) \(subtitle) \(group.rawValue)" }

    func matches(_ query: String) -> Bool {
        let normalizedQuery = query
            .lowercased()
            .filter { !$0.isWhitespace }
        guard !normalizedQuery.isEmpty else { return true }
        let candidates = searchText.lowercased()
        var queryIndex = normalizedQuery.startIndex
        for character in candidates {
            guard queryIndex < normalizedQuery.endIndex else { break }
            if character == normalizedQuery[queryIndex] {
                queryIndex = normalizedQuery.index(after: queryIndex)
            }
        }
        return queryIndex == normalizedQuery.endIndex
    }
}

@MainActor
enum MacIDEAActionRegistry {
    static func actions(for model: AppModel) -> [MacIDEAAction] {
        [
            action("run", model: model) { model.runSelectedConfiguration() },
            action("debug", model: model) { model.startDebugging() },
            action("stop-run", model: model) { model.stopSelectedRun() },
            action("stop-debug", model: model) { model.stopDebugging() },
            action("debug-resume", model: model) { model.resumeDebugging() },
            action("debug-step-over", model: model) { model.stepOverDebugging() },
            action("debug-step-into", model: model) { model.stepIntoDebugging() },
            action("debug-step-out", model: model) { model.stepOutDebugging() },
            action("toggle-breakpoint", model: model) { model.toggleDebugBreakpointAtCaret() },
            action("view-breakpoints", model: model) { model.showDebugBreakpointManager() },
            action("open-project", model: model) { model.chooseProject() },
            action("close-project", model: model) { model.closeProject() },
            action("settings", model: model) { model.showSettings() },
            action("about-macidea", model: model) { model.showAboutWindow() },
            action("toggle-language-intelligence-mode", model: model) { model.toggleSessionLanguageIntelligenceMode() },
            action("rebuild-java-index", model: model) { model.rebuildJavaIndex() },
            action("save", model: model) { model.saveActiveDocument() },
            action("search-everywhere", model: model) { model.toggleSearchEverywhere() },
            action("go-to-type", model: model) { model.openSearchEverywhere(scope: .classes) },
            action("go-to-file", model: model) { model.openSearchEverywhere(scope: .files) },
            action("recent-files", model: model) { model.toggleRecentFiles() },
            action("quick-switch-scheme", model: model) { model.toggleQuickSwitchScheme() },
            action("file-structure-popup", model: model) { model.toggleFileStructurePopup() },
            action("navigate-back", model: model) { model.navigateBack() },
            action("navigate-forward", model: model) { model.navigateForward() },
            action("find-next", model: model) { model.navigateFind(offset: 1) },
            action("find-previous", model: model) { model.navigateFind(offset: -1) },
            action("go-to-implementation", model: model) { model.goToImplementation() },
            action("toggle-project", model: model) {
                model.toggleDockedTool(.project, defaultZone: .leftTop) { model.toggleSidebar(.project) }
            },
            action("toggle-structure", model: model) {
                model.toggleDockedTool(.structure, defaultZone: .leftTop) { model.toggleSidebar(.structure) }
            },
            action("toggle-commit", model: model) {
                model.toggleDockedTool(.commit, defaultZone: .leftTop) { model.toggleSidebar(.changes) }
            },
            action("toggle-find", model: model) {
                model.toggleDockedTool(.find, defaultZone: .leftTop) { model.toggleSidebar(.search) }
            },
            action("toggle-todo", model: model) {
                model.toggleDockedTool(.todo, defaultZone: .leftTop) { model.toggleSidebar(.todo) }
            },
            action("toggle-database", model: model) {
                model.toggleDockedTool(.database, defaultZone: .leftTop) { model.toggleSidebar(.database) }
            },
            action("toggle-terminal", model: model) {
                model.toggleDockedTool(.terminal, defaultZone: model.terminalDefaultDockZone) { model.toggleTerminal() }
            },
            action("toggle-problems", model: model) {
                model.toggleDockedTool(.problems, defaultZone: .bottomLeft) { model.toggleProblems() }
            },
            action("toggle-git-log", model: model) {
                model.toggleDockedTool(.git, defaultZone: .bottomLeft) { Task { await model.toggleGitLog() } }
            },
            action("toggle-run", model: model) {
                model.toggleDockedTool(.run, defaultZone: .bottomLeft) { model.toggleRun() }
            },
            action("toggle-tests", model: model) {
                model.toggleDockedTool(.tests, defaultZone: .bottomLeft) { model.toggleTests() }
            },
            action("toggle-cargo", model: model) {
                model.toggleDockedTool(.cargoTools, defaultZone: .rightTop) { model.toggleCargoProject() }
            },
            action("toggle-ai-agent", model: model) {
                model.toggleDockedTool(.aiAgent, defaultZone: .rightTop) { model.toggleAIAgent() }
            },
            action("toggle-http-client", model: model) {
                model.toggleDockedTool(.httpClient, defaultZone: .rightTop) { model.toggleHTTPClient() }
            },
            action("new-ai-agent-thread", model: model) { model.openNewAIAgentThread() },
            action("ask-ai-agent", model: model) { model.askAIAgentFromEditor(presetPrompt: nil) },
            action("explain-with-ai-agent", model: model) {
                model.askAIAgentFromEditor(presetPrompt: "Explain the attached code, its control flow, and any subtle edge cases.")
            },
            action("inline-ai-edit", model: model) { model.presentInlineAIEdit() },
            action("refresh-cargo", model: model) { model.refreshCargoProject() },
            action("cancel-cargo-refresh", model: model) { model.cancelCargoRefresh() },
            action("toggle-go", model: model) {
                model.toggleDockedTool(.goTools, defaultZone: .rightTop) { model.toggleGoProject() }
            },
            action("refresh-go", model: model) { model.refreshGoProject() },
            action("cancel-go-refresh", model: model) { model.cancelGoRefresh() },
            action("toggle-debug", model: model) {
                model.toggleDockedTool(.debug, defaultZone: .bottomLeft) { model.toggleDebug() }
            },
            action("toggle-plugins", model: model) { model.togglePluginPanel() },
            action("hide-all-tool-windows", model: model) { model.hideAllToolWindows() },
            action("toggle-soft-wrap", model: model) { model.toggleSoftWrap() },
            action("toggle-compact-mode", model: model) { model.settings.compactModeEnabled.toggle() },
            action("toggle-blame", model: model) {
                if let url = model.activeDocument?.url { model.toggleBlame(for: url) }
            },
            action("select-in-project-view", model: model) { model.selectActiveFileInProjectTree() },
            action("next-error", model: model) { model.navigateToError(forward: true) },
            action("previous-error", model: model) { model.navigateToError(forward: false) },
            action("previous-editor-tab", model: model) { model.selectAdjacentEditorTab(offset: -1) },
            action("next-editor-tab", model: model) { model.selectAdjacentEditorTab(offset: 1) },
            action("fold-collapse", model: model) { model.requestEditorFold(.collapseCurrent) },
            action("fold-expand", model: model) { model.requestEditorFold(.expandCurrent) },
            action("fold-collapse-all", model: model) { model.requestEditorFold(.collapseAll) },
            action("fold-expand-all", model: model) { model.requestEditorFold(.expandAll) },
            action("fold-collapse-recursively", model: model) { model.requestEditorFold(.collapseRecursively) },
            action("fold-expand-recursively", model: model) { model.requestEditorFold(.expandRecursively) },
            action("fold-selection", model: model) { model.requestEditorFold(.foldSelection) },
            action("extend-selection", model: model) { model.requestEditorFold(.extendSelection) },
            action("shrink-selection", model: model) { model.requestEditorFold(.shrinkSelection) },
            action("jump-to-matching-delimiter", model: model) { model.requestEditorFold(.jumpToMatchingDelimiter) },
            action("search-in-project", model: model) { model.openProjectSearch() },
            action("replace-in-project", model: model) { model.openProjectReplace() },
            action("find-in-file", model: model) { model.showFindBar() },
            action("replace-in-file", model: model) { model.showReplaceBar() },
            action("go-to-line", model: model) { model.showGoToLine() },
            action("go-to-definition", model: model) { model.goToDefinition() },
            action("find-usages", model: model) { model.findReferences() },
            action("rename-symbol", model: model) { model.triggerRenameSymbol() },
            action("format-document", model: model) { model.triggerFormatDocument() },
            action("source-actions", model: model) { model.triggerSourceActions() },
            action("refactor-this", model: model) { model.triggerRefactorThis() },
            action("complete-symbol", model: model) { model.triggerCompleteSymbol() },
            action("parameter-info", model: model) { model.triggerParameterInfo() },
            action("quick-documentation", model: model) { model.triggerQuickDocumentation() },
            action("local-history", model: model) {
                if let url = model.activeDocument?.url { model.showLocalHistory(for: url) }
            },
            action("project-local-history", model: model) { model.showProjectLocalHistory() },
            action("reveal-in-finder", model: model) {
                if let url = model.activeDocument?.url { model.revealProjectItemInFinder(url) }
            }
        ]
    }

    private static func action(
        _ id: String,
        model: AppModel,
        perform: @escaping @MainActor @Sendable () -> Void
    ) -> MacIDEAAction {
        guard let definition = MacIDEACommandCatalog.command(id: id) else {
            preconditionFailure("Missing MacIDEA command definition for \(id)")
        }
        return MacIDEAAction(
            id: definition.id,
            title: definition.title,
            subtitle: definition.subtitle,
            group: definition.group,
            keyEquivalent: model.keyboardShortcutFeature.displayText(for: id),
            perform: {
                guard model.canPerformShortcutCommand(id: id) else { return }
                perform()
            }
        )
    }
}
