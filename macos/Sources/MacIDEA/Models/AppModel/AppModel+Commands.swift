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
                      settings.objectWillChange]
        )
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

    func projectCommandState() -> ProjectCommandState {
        var result = ProjectCommandState()
        result.activeDocumentID = activeDocument?.id
        if let terminal = activeEditorTerminalSession { result.activeEditorItem = .terminal(terminal.id) }
        else if let document = activeDocument { result.activeEditorItem = .document(document.id) }
        else if let media = activeMediaDocument { result.activeEditorItem = .media(media.id) }
        result.currentReferenceID = currentGitReference?.id
        let workspace = workspaceURL != nil
        let document = activeDocument
        let writable = document.map { !$0.isReadOnly } ?? false
        let modules = Dictionary(uniqueKeysWithValues: moduleSnapshots.map { ($0.manifest.id, $0) })
        func available(_ id: ModuleID) -> Bool {
            guard let snapshot = modules[id], !snapshot.isQuarantined,
                  !snapshot.isSuppressedBySafeMode else { return false }
            switch snapshot.state {
            case .disabled, .failed: return false
            default: return true
            }
        }
        let git = workspace && available(.git)
        let repository = git && gitRepositoryRoot != nil
        let branch = repository && currentGitReference != nil && !isPerformingBranchOperation
        let search = workspace && available(.search)
        let execution = workspace && available(.execution)
        let language = available(.languageIntelligence)
        let history = available(.localHistory)
        let canEscalatePrecisionLSP = isLightweightIntelligenceMode
            && workspace
            && document.map { languageProviderCatalog.provider(for: $0.url)?.capabilities.contains(.languageServer) == true } == true
        let activeFileGitChange = document.flatMap {
            gitTreeStatusProjection.change(relativePath: $0.url.standardizedFileURL.path)
        }
        let debugPaused = genericDebugFeatureIfActive?.state == .paused
        for command in ProjectMenuCommand.allCases {
            let enabled: Bool
            switch command {
            case .newProject, .openProject, .openFile, .cloneRepository, .settings,
                 .about, .languageSettings, .appearanceSettings, .checkUpdates: enabled = true
            case .newFile, .newDirectory, .closeProject, .synchronize, .project, .structure, .todo,
                 .database, .plugins, .hideAllToolWindows, .resetLayout,
                 .toggleSoftWrap, .zoomIn, .zoomOut, .resetZoom, .toggleLanguageIntelligenceMode:
                enabled = workspace
            case .aiAgent: enabled = workspace && isAIAgentAvailable
            case .httpClient: enabled = workspace && isHTTPClientAvailable
            case .goTools: enabled = workspace && isGoAvailable
            case .cargoTools: enabled = workspace && isCargoAvailable
            case .splitRight: enabled = openDocuments.count >= 2
            case .closeSplit: enabled = openDocuments.count >= 2
            case .reloadFromDisk: enabled = document != nil
            case .save, .replaceInFile, .commentLine, .duplicateLine, .deleteLine, .moveLineUp, .moveLineDown:
                enabled = writable
            case .foldExpand, .foldCollapse, .foldExpandAll, .foldCollapseAll,
                 .foldExpandRecursively, .foldCollapseRecursively, .foldSelection,
                 .extendSelection, .shrinkSelection, .jumpToMatchingDelimiter:
                enabled = document != nil && document?.documentTier.isVirtualized != true
            case .saveAll: enabled = openDocuments.contains { $0.isDirty && !$0.isReadOnly }
            case .closeEditor:
                enabled = document != nil || activeMediaDocument != nil
                    || activeEditorTerminalSession != nil || standaloneFileURL != nil
            case .commit, .git, .showCommit, .showLog:
                // A sleeping module has no live repository projection. Its
                // tool-window command must remain able to wake the module.
                enabled = git
            case .find, .searchEverywhere, .goToType, .goToFile, .findInFiles, .replaceInFiles: enabled = search
            case .recentFiles: enabled = workspace
            case .quickSwitchScheme: enabled = true
            case .fileStructurePopup: enabled = document != nil
            case .terminal: enabled = workspace && available(.terminal)
            case .run, .tests, .editConfigurations, .rescan, .runConfiguration, .stopRun: enabled = execution
            case .debug, .debugConfiguration, .stopDebug, .viewBreakpoints: enabled = execution && available(.debug)
            case .toggleBreakpoint: enabled = document != nil && execution && available(.debug)
            case .debugResume, .debugStepOver, .debugStepInto, .debugStepOut: enabled = debugPaused
            case .problems: enabled = workspace && language
            case .back: enabled = canNavigateBack
            case .forward: enabled = canNavigateForward
            case .selectInProjectView: enabled = document.map { canRevealInProjectTree($0.url) } ?? false
            case .nextError, .previousError: enabled = document != nil
            case .previousEditorTab, .nextEditorTab: enabled = editorTabItems.count > 1
            case .goToLine, .findInFile: enabled = document != nil
            case .inlineAIEdit: enabled = writable && !(document?.documentTier.isVirtualized ?? false)
            case .definition: enabled = language && supportsLanguageServerFeature(.definition)
            case .implementation:
                enabled = language && (supportsLanguageServerFeature(.implementation) || canEscalatePrecisionLSP)
            case .usages: enabled = language && supportsLanguageServerFeature(.references)
            case .renameSymbol:
                enabled = language && writable && (supportsLanguageServerFeature(.rename) || canEscalatePrecisionLSP)
            case .formatDocument:
                let structuredWritable = writable && (document.map { isStructuredDataDocument($0.url) } ?? false)
                enabled = structuredWritable || (language && writable && (supportsLanguageServerFeature(.formatting) || canEscalatePrecisionLSP))
            case .sourceActions:
                enabled = language && writable && (supportsLanguageServerFeature(.codeActions) || canEscalatePrecisionLSP)
            case .refactorThis:
                enabled = language && writable && (supportsLanguageServerFeature(.rename) || supportsLanguageServerFeature(.codeActions) || canEscalatePrecisionLSP)
            case .completeSymbol: enabled = language && writable && supportsLanguageServerFeature(.completion)
            case .parameterInfo: enabled = language && supportsLanguageServerFeature(.signatureHelp)
            case .quickDocumentation: enabled = language && supportsLanguageServerFeature(.hover)
            case .findNext, .findPrevious: enabled = isFindBarVisible && findMatchCount > 0
            case .restartLanguageServers: enabled = workspace && language
            case .fileHistory: enabled = document != nil && history
            case .projectHistory: enabled = workspace && history
            case .push, .update, .newBranch, .gitCompareWithBranch: enabled = branch
            case .fetch: enabled = repository && !isPerformingBranchOperation
            case .branches, .gitStashShelf, .gitWorktrees, .gitCreatePatch, .gitApplyPatch: enabled = repository
            case .toggleBlame, .gitFileHistory: enabled = repository && document != nil
            case .gitFileDiff, .gitFileRollback: enabled = repository && activeFileGitChange != nil
            case .mergeWindows, .detachWindow, .previousProject, .nextProject:
                enabled = workspace // The native window projection narrows this.
            }
            if enabled { result.enabled.insert(command) }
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
              projectCommandState().enabled.contains(command) else { return }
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
            && projectCommandState().enabled.contains(request.command)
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
