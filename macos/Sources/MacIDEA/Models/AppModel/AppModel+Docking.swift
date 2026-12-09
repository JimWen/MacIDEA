import Foundation

@MainActor
extension AppModel {
    var terminalDefaultDockZone: WorkbenchDockZone {
        settings.workbenchLayoutPreset.terminalDefaultZone
    }

    var terminalActiveDockZone: WorkbenchDockZone {
        dockZone(for: .terminal, defaultZone: terminalDefaultDockZone)
    }

    func applyWorkbenchLayoutPreset(_ preset: WorkbenchLayoutPreset) {
        let wasTerminalOpen = isDockedToolOpen(.terminal, defaultZone: terminalDefaultDockZone)
        settings.workbenchLayoutPreset = preset
        let nextDefaultZone = preset.terminalDefaultZone

        // Always normalize any custom relocation override and custom active slot for Terminal
        // so switching into a preset whose default zone matches the previous custom slot never
        // leaves a stale custom slot stuck open while `isTerminalVisible` stays false.
        workbenchDockFeature.moveTool(
            .terminal,
            to: nextDefaultZone,
            defaultZone: nextDefaultZone,
            activateInTarget: false
        )
        isTerminalVisible = wasTerminalOpen
        if wasTerminalOpen, nextDefaultZone == .bottomLeft {
            isTestsVisible = false
            isGitLogVisible = false
            isReferencesVisible = false
            isProblemsVisible = false
            isRunVisible = false
            isDebugVisible = false
        }
        scheduleObjectWillChangeRelay()
    }

    func hideBottomDockedTerminalIfNeeded() {
        if terminalActiveDockZone == .bottomLeft {
            closeDockedTool(.terminal, defaultZone: terminalDefaultDockZone)
        }
    }

    func openDockedTool(_ toolID: WorkbenchToolID, defaultZone: WorkbenchDockZone) {
        let currentZone = workbenchDockFeature.zone(for: toolID, defaultZone: defaultZone)
        if currentZone == defaultZone {
            if workbenchDockFeature.activeCustomTool(in: currentZone) != nil {
                workbenchDockFeature.setActiveCustomTool(nil, in: currentZone)
            }
            if !isDefaultDockedToolOpen(toolID) {
                setDefaultDockedToolOpen(toolID, visible: true)
            }
        } else {
            if workbenchDockFeature.activeCustomTool(in: currentZone) != toolID {
                workbenchDockFeature.setActiveCustomTool(toolID, in: currentZone)
            }
            if !currentZone.isSecondary {
                clearDefaultToolsInPrimaryZone(currentZone)
            }
            activateBackingModuleIfNeeded(for: toolID)
            scheduleObjectWillChangeRelay()
        }
    }

    func dockZone(for toolID: WorkbenchToolID, defaultZone: WorkbenchDockZone) -> WorkbenchDockZone {
        workbenchDockFeature.zone(for: toolID, defaultZone: defaultZone)
    }

    func isDockedToolOpen(_ toolID: WorkbenchToolID, defaultZone: WorkbenchDockZone) -> Bool {
        let currentZone = workbenchDockFeature.zone(for: toolID, defaultZone: defaultZone)
        if currentZone != defaultZone {
            return workbenchDockFeature.activeCustomTool(in: currentZone) == toolID
        }
        return isDefaultDockedToolOpen(toolID)
    }

    func moveDockedTool(
        _ toolID: WorkbenchToolID,
        to targetZone: WorkbenchDockZone,
        defaultZone: WorkbenchDockZone
    ) {
        let previousZone = workbenchDockFeature.zone(for: toolID, defaultZone: defaultZone)
        guard previousZone != targetZone else { return }

        // If leaving the default zone, clear its legacy visibility flag so it does not render twice.
        if previousZone == defaultZone {
            setDefaultDockedToolOpen(toolID, visible: false)
        }

        workbenchDockFeature.moveTool(
            toolID,
            to: targetZone,
            defaultZone: defaultZone,
            activateInTarget: true
        )

        if targetZone == defaultZone {
            setDefaultDockedToolOpen(toolID, visible: true)
        } else {
            activateBackingModuleIfNeeded(for: toolID)
        }
        scheduleObjectWillChangeRelay()
    }

    func toggleDockedTool(
        _ toolID: WorkbenchToolID,
        defaultZone: WorkbenchDockZone,
        defaultAction: () -> Void
    ) {
        let currentZone = workbenchDockFeature.zone(for: toolID, defaultZone: defaultZone)
        if currentZone == defaultZone {
            // If another custom tool was occupying this primary zone, clear it cleanly.
            if workbenchDockFeature.activeCustomTool(in: currentZone) != nil {
                workbenchDockFeature.setActiveCustomTool(nil, in: currentZone)
            }
            defaultAction()
        } else {
            let nowOpen = workbenchDockFeature.toggleCustomTool(toolID, in: currentZone)
            if nowOpen {
                // If opening a custom tool in a primary zone, clear legacy default tools in that zone.
                if !currentZone.isSecondary {
                    clearDefaultToolsInPrimaryZone(currentZone)
                }
                if toolID == .terminal {
                    platformUI.beginFocusHandoff(to: .terminal)
                    if terminalCapability == nil || activeTerminalSession == nil {
                        _ = createTerminalSession()
                    } else {
                        activeTerminalSession?.focus()
                    }
                } else {
                    activateBackingModuleIfNeeded(for: toolID)
                }
            } else if toolID == .terminal {
                platformUI.cancelFocusHandoff(for: .terminal)
            }
            scheduleObjectWillChangeRelay()
        }
    }

    func closeDockedTool(_ toolID: WorkbenchToolID, defaultZone: WorkbenchDockZone) {
        let currentZone = workbenchDockFeature.zone(for: toolID, defaultZone: defaultZone)
        if currentZone == defaultZone {
            setDefaultDockedToolOpen(toolID, visible: false)
        } else if workbenchDockFeature.activeCustomTool(in: currentZone) == toolID {
            workbenchDockFeature.setActiveCustomTool(nil, in: currentZone)
            if toolID == .terminal {
                platformUI.cancelFocusHandoff(for: .terminal)
            }
            scheduleObjectWillChangeRelay()
        }
    }

    func toggleMaximizeDockEdge(_ edge: WorkbenchDockEdge) {
        workbenchDockFeature.toggleMaximize(edge: edge)
        scheduleObjectWillChangeRelay()
    }

    private func isDefaultDockedToolOpen(_ toolID: WorkbenchToolID) -> Bool {
        switch toolID {
        case .project: isSidebarVisible && selectedSidebar == .project
        case .structure: isSidebarVisible && selectedSidebar == .structure
        case .commit: isSidebarVisible && selectedSidebar == .changes
        case .find: isSidebarVisible && selectedSidebar == .search
        case .todo: isSidebarVisible && selectedSidebar == .todo
        case .database: isSidebarVisible && selectedSidebar == .database
        case .git: isGitLogVisible
        case .terminal: isTerminalVisible
        case .run: isRunVisible
        case .debug: isDebugVisible
        case .problems: isProblemsVisible
        case .tests: isTestsVisible
        case .references: isReferencesVisible
        case .aiAgent: isAIAgentToolWindowSelected
        case .httpClient: isHTTPClientToolWindowSelected
        case .goTools: isGoToolWindowSelected
        case .cargoTools: isCargoToolWindowSelected
        default: false
        }
    }

    private func setDefaultDockedToolOpen(_ toolID: WorkbenchToolID, visible: Bool) {
        switch toolID {
        case .project:
            if visible { selectedSidebar = .project; isSidebarVisible = true }
            else if selectedSidebar == .project { isSidebarVisible = false }
        case .structure:
            if visible { selectedSidebar = .structure; isSidebarVisible = true }
            else if selectedSidebar == .structure { isSidebarVisible = false }
        case .commit:
            if visible { selectedSidebar = .changes; isSidebarVisible = true }
            else if selectedSidebar == .changes { isSidebarVisible = false }
        case .find:
            if visible { selectedSidebar = .search; isSidebarVisible = true }
            else if selectedSidebar == .search { isSidebarVisible = false }
        case .todo:
            if visible { selectedSidebar = .todo; isSidebarVisible = true }
            else if selectedSidebar == .todo { isSidebarVisible = false }
        case .database:
            if visible { selectedSidebar = .database; isSidebarVisible = true }
            else if selectedSidebar == .database { isSidebarVisible = false }
        case .git:
            if visible != isGitLogVisible { Task { await toggleGitLog() } }
        case .terminal:
            if visible != isTerminalVisible { toggleTerminal() }
        case .run:
            if visible != isRunVisible { toggleRun() }
        case .debug:
            if visible != isDebugVisible { toggleDebug() }
        case .problems:
            if visible != isProblemsVisible { toggleProblems() }
        case .tests:
            if visible != isTestsVisible { toggleTests() }
        case .references:
            isReferencesVisible = visible
        case .aiAgent:
            if visible != isAIAgentToolWindowSelected { toggleAIAgent() }
        case .httpClient:
            if visible != isHTTPClientToolWindowSelected { toggleHTTPClient() }
        case .goTools:
            if visible != isGoToolWindowSelected { toggleGoProject() }
        case .cargoTools:
            if visible != isCargoToolWindowSelected { toggleCargoProject() }
        default:
            break
        }
    }

    private func clearDefaultToolsInPrimaryZone(_ zone: WorkbenchDockZone) {
        switch zone {
        case .leftTop:
            isSidebarVisible = false
        case .bottomLeft:
            isGitLogVisible = false
            if terminalActiveDockZone == .bottomLeft {
                isTerminalVisible = false
            }
            isRunVisible = false
            isDebugVisible = false
            isProblemsVisible = false
            isTestsVisible = false
            isReferencesVisible = false
        case .rightTop:
            if isAIAgentToolWindowSelected { toggleAIAgent() }
            if isHTTPClientToolWindowSelected { toggleHTTPClient() }
            if isGoToolWindowSelected { toggleGoProject() }
            if isCargoToolWindowSelected { toggleCargoProject() }
        default:
            break
        }
    }

    private func activateBackingModuleIfNeeded(for toolID: WorkbenchToolID) {
        switch toolID {
        case .git:
            Task { _ = await activateGitModule() }
        case .terminal:
            if terminalCapability == nil || activeTerminalSession == nil {
                _ = createTerminalSession()
            }
        case .run:
            Task { _ = await activateExecutionModule() }
        case .debug:
            Task { _ = await activateDebugModule() }
        case .database:
            Task { await activateDatabaseModule() }
        case .aiAgent:
            Task { _ = await activateAIAgentModule() }
        case .httpClient:
            Task { _ = await activateHTTPClientModule() }
        case .goTools:
            prewarmGoProject()
        case .cargoTools:
            prewarmCargoProject()
        default:
            break
        }
    }
}
