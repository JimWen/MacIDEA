import Foundation
import MacIDEAModuleAPI

@MainActor
extension AppModel {
    func refreshShortcutDetector() {
        shortcutDetector?.update(registrations: keyboardShortcutFeature.registrations.filter {
            !usesApplicationCommandRouter || !["open-project", "settings"].contains($0.commandID)
        })
    }

    func configureCommandInput(
        permits: @escaping @MainActor (String) -> Bool,
        generation: @escaping @MainActor () -> Int
    ) {
        usesApplicationCommandRouter = true
        shortcutDetector?.setCommandEligibility(permits, generation: generation)
        refreshShortcutDetector()
    }

    var commandStateFeature: ProjectCommandStateFeatureModel {
        if let cached = commandStateFeatureStorage { return cached }
        let feature = ProjectCommandStateFeatureModel(
            scheduler: services.commandProjectionScheduler,
            project: { [weak self] in self?.projectCommandState() ?? ProjectCommandState() },
            sources: [objectWillChange, documentFeature.objectWillChange,
                      editorChrome.objectWillChange, keyboardShortcutFeature.objectWillChange,
                      settings.objectWillChange, workspaceFeature.objectWillChange,
                      workbenchDockFeature.objectWillChange, navigationHistoryFeature.objectWillChange,
                      terminalPlacementFeature.objectWillChange, mediaFeature.objectWillChange,
                      editorTabOrderFeature.objectWillChange, languageToolingFeature.objectWillChange]
        )
        feature.observeModule(.git, changes: gitFeatureIfActive?.objectWillChange)
        feature.observeModule(.debug, changes: genericDebugFeatureIfActive?.objectWillChange)
        commandStateFeatureStorage = feature
        return feature
    }

    func commandContext(windowID: UUID) -> ProjectCommandContext {
        ProjectCommandContext(
            windowID: windowID, sessionID: id,
            workspaceGeneration: workspaceFeature.workspaceGeneration,
            standaloneGeneration: standaloneCommandGeneration
        )
    }

    func isProjectCommandEnabled(_ command: ProjectMenuCommand) -> Bool {
        var workspace: Bool { workspaceURL != nil }
        var document: EditorDocument? { activeDocument }
        var writable: Bool { document.map { !$0.isReadOnly } ?? false }
        func available(_ id: ModuleID) -> Bool { services.moduleRuntime.isCommandAvailable(for: id) }
        var git: Bool { workspace && available(.git) }
        var repository: Bool { git && gitRepositoryRoot != nil }
        var branch: Bool { repository && currentGitReference != nil && !isPerformingBranchOperation }
        var search: Bool { workspace && available(.search) }
        var execution: Bool { workspace && available(.execution) }
        var language: Bool { available(.languageIntelligence) }
        var history: Bool { available(.localHistory) }
        var canEscalatePrecisionLSP: Bool {
            isLightweightIntelligenceMode && workspace &&
                languageToolingFeature.activeProviderOffersLanguageServer
        }
        var hasActiveFileGitChange: Bool {
            document.flatMap { gitTreeStatusProjection.change(relativePath: $0.url.standardizedFileURL.path) } != nil
        }
        var debugPaused: Bool { genericDebugFeatureIfActive?.state == .paused }
        switch command {
        case .newProject, .openProject, .openFile, .cloneRepository, .settings,
             .about, .languageSettings, .appearanceSettings, .checkUpdates: return true
        case .newFile, .newDirectory, .closeProject, .synchronize, .project, .structure, .todo,
             .database, .plugins, .hideAllToolWindows, .resetLayout,
             .toggleSoftWrap, .zoomIn, .zoomOut, .resetZoom, .toggleLanguageIntelligenceMode:
            return workspace
        case .aiAgent: return workspace && isAIAgentAvailable
        case .httpClient: return workspace && isHTTPClientAvailable
        case .goTools: return workspace && isGoAvailable
        case .cargoTools: return workspace && isCargoAvailable
        case .splitRight: return openDocuments.count >= 2
        case .closeSplit: return openDocuments.count >= 2
        case .reloadFromDisk: return document != nil
        case .save, .replaceInFile, .commentLine, .duplicateLine, .deleteLine, .moveLineUp, .moveLineDown:
            return writable
        case .foldExpand, .foldCollapse, .foldExpandAll, .foldCollapseAll,
             .foldExpandRecursively, .foldCollapseRecursively, .foldSelection,
             .extendSelection, .shrinkSelection, .jumpToMatchingDelimiter:
            return document != nil && document?.documentTier.isVirtualized != true
        case .saveAll: return documentFeature.hasWritableDirtyDocument
        case .closeEditor:
            return document != nil || activeMediaDocumentID != nil
                || terminalPlacementFeature.activeEditorSessionID != nil || standaloneFileURL != nil
        case .commit, .git, .showCommit, .showLog:
            // A sleeping module has no live repository projection. Its
            // tool-window command must remain able to wake the module.
            return git
        case .find, .searchEverywhere, .goToType, .goToFile, .findInFiles, .replaceInFiles: return search
        case .recentFiles: return workspace
        case .quickSwitchScheme: return true
        case .fileStructurePopup: return document != nil
        case .terminal: return workspace && available(.terminal)
        case .run, .tests, .editConfigurations, .rescan, .runConfiguration, .stopRun: return execution
        case .debug, .debugConfiguration, .stopDebug, .viewBreakpoints: return execution && available(.debug)
        case .toggleBreakpoint: return document != nil && execution && available(.debug)
        case .debugResume, .debugStepOver, .debugStepInto, .debugStepOut: return debugPaused
        case .problems: return workspace && language
        case .back: return canNavigateBack
        case .forward: return canNavigateForward
        case .selectInProjectView: return document.map { canRevealInProjectTree($0.url) } ?? false
        case .nextError, .previousError: return document != nil
        case .previousEditorTab, .nextEditorTab: return editorTabItems.count > 1
        case .goToLine, .findInFile: return document != nil
        case .inlineAIEdit: return writable && !(document?.documentTier.isVirtualized ?? false)
        case .definition: return language && supportsLanguageServerFeature(.definition)
        case .implementation:
            return language && (supportsLanguageServerFeature(.implementation) || canEscalatePrecisionLSP)
        case .usages: return language && supportsLanguageServerFeature(.references)
        case .renameSymbol:
            return language && writable && (supportsLanguageServerFeature(.rename) || canEscalatePrecisionLSP)
        case .formatDocument:
            let structuredWritable = writable && (document.map { isStructuredDataDocument($0.url) } ?? false)
            return structuredWritable || (language && writable && (supportsLanguageServerFeature(.formatting) || canEscalatePrecisionLSP))
        case .sourceActions:
            return language && writable && (supportsLanguageServerFeature(.codeActions) || canEscalatePrecisionLSP)
        case .refactorThis:
            return language && writable && (supportsLanguageServerFeature(.rename) || supportsLanguageServerFeature(.codeActions) || canEscalatePrecisionLSP)
        case .completeSymbol: return language && writable && supportsLanguageServerFeature(.completion)
        case .parameterInfo: return language && supportsLanguageServerFeature(.signatureHelp)
        case .quickDocumentation: return language && supportsLanguageServerFeature(.hover)
        case .findNext, .findPrevious: return isFindBarVisible && findMatchCount > 0
        case .restartLanguageServers: return workspace && language
        case .fileHistory: return document != nil && history
        case .projectHistory: return workspace && history
        case .push, .update, .newBranch, .gitCompareWithBranch: return branch
        case .fetch: return repository && !isPerformingBranchOperation
        case .branches, .gitStashShelf, .gitWorktrees, .gitCreatePatch, .gitApplyPatch: return repository
        case .toggleBlame, .gitFileHistory: return repository && document != nil
        case .gitFileDiff, .gitFileRollback: return repository && hasActiveFileGitChange
        case .mergeWindows, .detachWindow, .previousProject, .nextProject:
            return workspace // The native window projection narrows this.
        }
    }

    func projectCommandState() -> ProjectCommandState {
        var result = ProjectCommandState()
        result.activeDocumentID = activeDocument?.id
        if let terminal = activeEditorTerminalSession { result.activeEditorItem = .terminal(terminal.id) }
        else if let document = activeDocument { result.activeEditorItem = .document(document.id) }
        else if let media = activeMediaDocument { result.activeEditorItem = .media(media.id) }
        result.currentReferenceID = currentGitReference?.id
        let document = activeDocument
        for command in ProjectMenuCommand.allCases {
            if isProjectCommandEnabled(command) { result.enabled.insert(command) }
            if let id = command.shortcutID,
               let binding = keyboardShortcutFeature.primaryKeyPress(for: id) {
                result.bindings[command] = binding
            }
        }
        if isDockedToolOpen(.project, defaultZone: .leftTop) { result.selected.insert(.project) }
        if isDockedToolOpen(.structure, defaultZone: .leftTop) { result.selected.insert(.structure) }
        if isDockedToolOpen(.commit, defaultZone: .leftTop) { result.selected.insert(.commit) }
        if isDockedToolOpen(.find, defaultZone: .leftTop) { result.selected.insert(.find) }
        if isDockedToolOpen(.todo, defaultZone: .leftTop) { result.selected.insert(.todo) }
        if isDockedToolOpen(.database, defaultZone: .leftTop) { result.selected.insert(.database) }
        if isDockedToolOpen(.git, defaultZone: .bottomLeft) { result.selected.insert(.git) }
        if isDockedToolOpen(.terminal, defaultZone: terminalDefaultDockZone) { result.selected.insert(.terminal) }
        if isDockedToolOpen(.run, defaultZone: .bottomLeft) { result.selected.insert(.run) }
        if isDockedToolOpen(.debug, defaultZone: .bottomLeft) { result.selected.insert(.debug) }
        if isDockedToolOpen(.tests, defaultZone: .bottomLeft) { result.selected.insert(.tests) }
        if isDockedToolOpen(.problems, defaultZone: .bottomLeft) { result.selected.insert(.problems) }
        if isDockedToolOpen(.aiAgent, defaultZone: .rightTop) { result.selected.insert(.aiAgent) }
        if isDockedToolOpen(.httpClient, defaultZone: .rightTop) { result.selected.insert(.httpClient) }
        if isDockedToolOpen(.goTools, defaultZone: .rightTop) { result.selected.insert(.goTools) }
        if isDockedToolOpen(.cargoTools, defaultZone: .rightTop) { result.selected.insert(.cargoTools) }
        if settings.editorSoftWrapEnabled { result.selected.insert(.toggleSoftWrap) }
        if let activeURL = document?.url.standardizedFileURL, blameVisibleURL == activeURL {
            result.selected.insert(.toggleBlame)
        }
        result.recentProjects = recentProjects
        return result
    }

    /// Native focus and request identity are checked by the command router;
    /// this second check protects against facts changing while a menu is open.
    func performProjectMenuCommand(
        _ request: ProjectCommandRequest,
        canBegin: @escaping @MainActor () -> Bool
    ) {
        let command = request.command
        guard !command.isApplicationCommand,
              commandContext(windowID: request.context.windowID) == request.context,
              request.matches(projectCommandState()), canBegin(),
              isProjectCommandEnabled(command) else { return }
        switch command {
        case .newFile:
            if let root = workspaceURL { requestCreateFile(in: root) }
        case .newDirectory:
            if let root = workspaceURL { requestCreateDirectory(in: root) }
        case .save: saveActiveDocument()
        case .saveAll: scheduleMenuCommand(request, canBegin: canBegin) { model in _ = await model.saveAllDocuments() }
        case .closeEditor: _ = requestCloseActiveWorkbenchItem()
        case .synchronize: scheduleMenuCommand(request, canBegin: canBegin) { model in await model.refreshWorkspace() }
        case .reloadFromDisk:
            if let url = activeDocument?.url {
                scheduleMenuCommand(request, canBegin: canBegin) { model in await model.reloadFileFromDisk(url) }
            }
        case .project, .structure, .commit, .find, .todo, .database, .terminal, .run, .debug, .tests, .problems,
             .aiAgent, .httpClient, .goTools, .cargoTools, .plugins, .hideAllToolWindows, .toggleSoftWrap, .toggleBlame,
             .selectInProjectView, .nextError, .previousError, .previousEditorTab, .nextEditorTab,
             .toggleLanguageIntelligenceMode,
             .runConfiguration, .debugConfiguration, .stopRun, .stopDebug,
             .debugResume, .debugStepOver, .debugStepInto, .debugStepOut, .toggleBreakpoint, .viewBreakpoints:
            if let id = command.shortcutID { performShortcutCommand(id: id) }
        case .resetLayout: resetWorkbenchLayout()
        case .splitRight: requestEditorSplit(.splitRight)
        case .closeSplit: requestEditorSplit(.closeSplit)
        case .zoomIn: increaseEditorFontSize()
        case .zoomOut: decreaseEditorFontSize()
        case .resetZoom: resetEditorFontSize()
        case .git:
            scheduleMenuCommand(request, canBegin: canBegin) { model in
                if model.dockZone(for: .git, defaultZone: .bottomLeft) == .bottomLeft {
                    await model.toggleGitLog()
                } else {
                    model.toggleDockedTool(.git, defaultZone: .bottomLeft) {}
                }
            }
        case .back: navigateBack()
        case .forward: navigateForward()
        case .searchEverywhere: toggleSearchEverywhere()
        case .goToType: openSearchEverywhere(scope: .classes)
        case .goToFile: openSearchEverywhere(scope: .files)
        case .recentFiles: toggleRecentFiles()
        case .quickSwitchScheme: toggleQuickSwitchScheme()
        case .fileStructurePopup: toggleFileStructurePopup()
        case .goToLine: showGoToLine()
        case .definition: goToDefinition()
        case .implementation: goToImplementation()
        case .usages: findReferences()
        case .renameSymbol: triggerRenameSymbol()
        case .formatDocument: triggerFormatDocument()
        case .sourceActions: triggerSourceActions()
        case .refactorThis: triggerRefactorThis()
        case .completeSymbol: triggerCompleteSymbol()
        case .parameterInfo: triggerParameterInfo()
        case .quickDocumentation: triggerQuickDocumentation()
        case .commentLine: requestEditorLineEdit(.toggleLineComment)
        case .duplicateLine: requestEditorLineEdit(.duplicateLine)
        case .deleteLine: requestEditorLineEdit(.deleteLine)
        case .moveLineUp: requestEditorLineEdit(.moveLineUp)
        case .moveLineDown: requestEditorLineEdit(.moveLineDown)
        case .foldExpand: requestEditorFold(.expandCurrent)
        case .foldCollapse: requestEditorFold(.collapseCurrent)
        case .foldExpandAll: requestEditorFold(.expandAll)
        case .foldCollapseAll: requestEditorFold(.collapseAll)
        case .foldExpandRecursively: requestEditorFold(.expandRecursively)
        case .foldCollapseRecursively: requestEditorFold(.collapseRecursively)
        case .foldSelection: requestEditorFold(.foldSelection)
        case .extendSelection: requestEditorFold(.extendSelection)
        case .shrinkSelection: requestEditorFold(.shrinkSelection)
        case .jumpToMatchingDelimiter: requestEditorFold(.jumpToMatchingDelimiter)
        case .findInFile: showFindBar()
        case .replaceInFile: showReplaceBar()
        case .findInFiles: openProjectSearch()
        case .replaceInFiles: openProjectReplace()
        case .findNext: navigateFind(offset: 1)
        case .findPrevious: navigateFind(offset: -1)
        case .inlineAIEdit: presentInlineAIEdit()
        case .editConfigurations: showRunConfigurationEditor()
        case .rescan: requestRunConfigurationRescan()
        case .restartLanguageServers: restartLanguageServers()
        case .fileHistory:
            if let url = activeDocument?.url { showLocalHistory(for: url) }
        case .projectHistory: showProjectLocalHistory()
        case .showCommit: showCommitToolWindow(request, canBegin: canBegin)
        case .push: pendingGitPushReference = currentGitReference
        case .update:
            if let reference = currentGitReference {
                scheduleMenuCommand(request, canBegin: canBegin) { model in await model.updateCurrentBranch(reference) }
            }
        case .fetch: scheduleMenuCommand(request, canBegin: canBegin) { model in await model.fetchGit() }
        case .branches: branchSwitcherRequest += 1
        case .newBranch: pendingNewBranchReference = currentGitReference
        case .showLog:
            scheduleMenuCommand(request, canBegin: canBegin) { model in
                guard await model.activateGitModule() != nil, model.isMenuRequestCurrent(request) else { return }
                if !model.isGitLogVisible { await model.toggleGitLog() }
            }
        case .gitFileDiff:
            if let url = activeDocument?.url,
               let change = gitTreeStatusProjection.change(relativePath: url.standardizedFileURL.path) {
                selectChange(change)
            }
        case .gitFileHistory:
            if let url = activeDocument?.url {
                scheduleMenuCommand(request, canBegin: canBegin) { model in await model.showGitHistory(for: url) }
            }
        case .gitFileRollback:
            if let url = activeDocument?.url { requestRollbackProjectItem(url) }
        case .gitStashShelf:
            scheduleMenuCommand(request, canBegin: canBegin) { model in await model.showGitShelfTab() }
        case .gitWorktrees:
            scheduleMenuCommand(request, canBegin: canBegin) { model in await model.showGitWorktreesTab() }
        case .gitCreatePatch:
            scheduleMenuCommand(request, canBegin: canBegin) { model in await model.requestCreateGitPatch() }
        case .gitApplyPatch:
            scheduleMenuCommand(request, canBegin: canBegin) { model in await model.requestApplyGitPatch() }
        case .gitCompareWithBranch:
            scheduleMenuCommand(request, canBegin: canBegin) { model in await model.compareWithCurrentBranch() }
        case .closeProject, .mergeWindows, .detachWindow, .previousProject, .nextProject:
            break // The native router owns window operations and close confirmation.
        case .newProject, .openProject, .openFile, .cloneRepository, .settings,
             .about, .languageSettings, .appearanceSettings, .checkUpdates:
            break // Application requests never inherit project execution eligibility.
        }
    }

    func showAboutWindow() {
        NotificationCenter.default.post(name: .macideaShowAboutWindow, object: nil)
    }

    private func showCommitToolWindow(_ request: ProjectCommandRequest, canBegin: @escaping @MainActor () -> Bool) {
        scheduleMenuCommand(request, canBegin: canBegin) { model in
            guard await model.activateGitModule() != nil, model.isMenuRequestCurrent(request) else { return }
            model.selectedSidebar = .changes
            model.isSidebarVisible = true
            await model.refreshGit()
        }
    }

    private func isMenuRequestCurrent(_ request: ProjectCommandRequest) -> Bool {
        !Task.isCancelled && commandContext(windowID: request.context.windowID) == request.context
            && request.matches(projectCommandState())
            && isProjectCommandEnabled(request.command)
    }

    private func scheduleMenuCommand(
        _ request: ProjectCommandRequest,
        canBegin: @escaping @MainActor () -> Bool,
        action: @escaping @MainActor (AppModel) async -> Void
    ) {
        let id = UUID()
        menuCommandTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.menuCommandTasks[id] = nil }
            guard self.isMenuRequestCurrent(request), canBegin() else { return }
            await action(self)
        }
    }
}
