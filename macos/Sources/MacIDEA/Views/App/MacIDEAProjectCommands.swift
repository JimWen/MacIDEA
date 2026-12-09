import SwiftUI

/// Menus observe a deduplicated, tracking-aware projection. Closures capture the
/// displayed project context, then revalidate it before dispatching an action.
struct MacIDEAProjectCommands: Commands {
    @ObservedObject var presentation: MenuPresentationCoordinator

    private var items: ProjectCommandMenuItems {
        return ProjectCommandMenuItems(snapshot: presentation.renderState, presentation: presentation)
    }

    var body: some Commands {
        MacIDEAFileCommands(items: items)
        MacIDEAFindCommands(items: items)
        MacIDEAToolCommands(items: items)
        MacIDEAViewCommands(items: items)
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { presentation.undoWorkspaceEdit() }
                .keyboardShortcut("z", modifiers: .command)
            Button("Redo") { presentation.redoWorkspaceEdit() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        MacIDEAAppMenuCommands(items: items)
        CommandGroup(after: .windowArrangement) {
            items.button("Merge All Project Windows", .mergeWindows)
            items.button("Move Project to New Window", .detachWindow)
            Divider()
            items.button("Previous Project Tab", .previousProject)
            items.button("Next Project Tab", .nextProject)
        }
        CommandMenu("Navigate") {
            Group {
                items.button("Back", .back)
                items.button("Forward", .forward)
                Divider()
                items.button("Search Everywhere…", .searchEverywhere)
                items.button("Go to Type…", .goToType)
                items.button("Go to File…", .goToFile)
                items.button("Recent Files…", .recentFiles)
                items.button("File Structure…", .fileStructurePopup)
                items.button("Go to Line…", .goToLine)
                items.button("Select in Project View", .selectInProjectView)
            }
            Group {
                Divider()
                items.button("Go to Definition", .definition)
                items.button("Go to Implementation", .implementation)
                items.button("Find Usages", .usages)
                Divider()
                items.button("Next Highlighted Error", .nextError)
                items.button("Previous Highlighted Error", .previousError)
                Divider()
                items.button("Previous Tab", .previousEditorTab)
                items.button("Next Tab", .nextEditorTab)
            }
        }
        CommandMenu("Code") {
            Group {
                items.button("Complete Symbol", .completeSymbol)
                items.button("Parameter Info", .parameterInfo)
                items.button("Quick Documentation", .quickDocumentation)
                Divider()
                items.button("Comment with Line Comment", .commentLine)
                items.button("Duplicate Line", .duplicateLine)
                items.button("Delete Line", .deleteLine)
                items.button("Move Line Up", .moveLineUp)
                items.button("Move Line Down", .moveLineDown)
                Divider()
            }
            Group {
                Menu("Folding") {
                    items.button("Expand", .foldExpand)
                    items.button("Collapse", .foldCollapse)
                    items.button("Expand Recursively", .foldExpandRecursively)
                    items.button("Collapse Recursively", .foldCollapseRecursively)
                    items.button("Fold Selection / Remove Region", .foldSelection)
                    Divider()
                    items.button("Expand All", .foldExpandAll)
                    items.button("Collapse All", .foldCollapseAll)
                }
                Divider()
                items.button("Extend Selection", .extendSelection)
                items.button("Shrink Selection", .shrinkSelection)
                items.button("Move Caret to Matching Brace", .jumpToMatchingDelimiter)
                Divider()
            }
            Group {
                items.button("Rename Symbol…", .renameSymbol)
                items.button("Refactor This…", .refactorThis)
                items.button("Format Document", .formatDocument)
                items.button("Source Actions…", .sourceActions)
                Divider()
                items.button("Toggle Lightweight / Precision LSP Mode", .toggleLanguageIntelligenceMode)
            }
        }
    }
}

private struct MacIDEAAppMenuCommands: Commands {
    let items: ProjectCommandMenuItems

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            items.button("About MacIDEA", .about)
        }
        CommandGroup(after: .appInfo) {
            items.button("Check for Updates…", .checkUpdates)
        }
        CommandGroup(replacing: .appSettings) {
            items.button("Settings…", .settings)
        }
    }
}

private struct MacIDEAViewCommands: Commands {
    let items: ProjectCommandMenuItems

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Menu("Tool Windows") {
                Group {
                    items.toggle("Project", .project)
                    items.toggle("Structure", .structure)
                    items.toggle("Commit", .commit)
                    items.toggle("Find", .find)
                    items.toggle("TODO", .todo)
                    items.toggle("Database", .database)
                    Divider()
                }
                Group {
                    items.toggle("Git", .git)
                    items.toggle("Terminal", .terminal)
                    items.toggle("Run", .run)
                    items.toggle("Debug", .debug)
                    items.toggle("Problems", .problems)
                    items.toggle("Tests", .tests)
                    Divider()
                }
                Group {
                    items.toggle("AI Agent", .aiAgent)
                    items.toggle("HTTP Client", .httpClient)
                    items.toggle("Go Tools", .goTools)
                    items.toggle("Cargo", .cargoTools)
                    items.button("Plugins", .plugins)
                }
            }
            Menu("Active Editor") {
                items.toggle("Soft Wrap", .toggleSoftWrap)
                items.toggle("Annotate with Git Blame", .toggleBlame)
                Divider()
                items.button("Reload from Disk", .reloadFromDisk)
            }
            Menu("Editor Tabs") {
                ForEach(EditorTabLayoutMode.allCases) { value in
                    appearanceToggle(value.title, selected: items.snapshot.editorTabLayoutMode == value,
                                     command: .editorTabLayout(value))
                }
                Divider()
                items.button("Split Right", .splitRight)
                items.button("Close Split", .closeSplit)
            }
            Menu("Appearance") {
                Group {
                    Menu("UI Theme") {
                        ForEach(AppColorTheme.allCases) { value in
                            appearanceToggle(value.title, selected: items.snapshot.colorTheme == value,
                                             command: .colorTheme(value))
                        }
                    }
                    Menu("Editor Color Scheme") {
                        ForEach(items.snapshot.editorColorSchemeOptions) { option in
                            appearanceToggle(option.title, selected: items.snapshot.editorColorSchemeID == option.id,
                                             command: .editorColorScheme(option.id))
                        }
                    }
                    Menu("Appearance mode") {
                        ForEach(AppThemePreference.allCases) { value in
                            appearanceToggle(value.title, selected: items.snapshot.themePreference == value,
                                             command: .themePreference(value))
                        }
                    }
                }
                Divider()
                Group {
                    items.button("Increase Font Size", .zoomIn)
                    items.button("Decrease Font Size", .zoomOut)
                    items.button("Reset Font Size", .resetZoom)
                    appearanceToggle("Compact Mode", selected: items.snapshot.compactModeEnabled,
                                     command: .toggleCompactMode)
                }
                Divider()
                items.button("Appearance Settings…", .appearanceSettings)
            }
            Divider()
            items.button("Switch View or Keymap…", .quickSwitchScheme)
            Divider()
            items.button("Hide All Tool Windows", .hideAllToolWindows)
            items.button("Reset Default Layout", .resetLayout)
            Divider()
        }
    }

    private func appearanceToggle(_ title: String, selected: Bool, command: AppearanceMenuCommand) -> some View {
        Toggle(LocalizedStringKey(title), isOn: Binding(
            get: { selected }, set: { _ in items.presentation.performAppearance(command) }
        ))
        .disabled(!items.snapshot.isEnabled(.appearanceSettings))
    }
}

@MainActor
private struct ProjectCommandMenuItems {
    let snapshot: ProjectMenuRenderState
    let presentation: MenuPresentationCoordinator

    func button(_ title: LocalizedStringKey, _ command: ProjectMenuCommand) -> some View {
        Button(title) { presentation.perform(command, from: snapshot) }
            .disabled(!snapshot.isEnabled(command))
            .macideaKeyboardShortcut(snapshot.project.bindings[command])
    }

    func toggle(_ title: LocalizedStringKey, _ command: ProjectMenuCommand) -> some View {
        Toggle(title, isOn: Binding(
            get: { snapshot.project.selected.contains(command) },
            set: { _ in presentation.perform(command, from: snapshot) }
        ))
        .disabled(!snapshot.isEnabled(command))
        .macideaKeyboardShortcut(snapshot.project.bindings[command])
    }

    func recentTitle(_ project: RecentProject) -> String {
        let duplicates = snapshot.project.recentProjects.filter { $0.name == project.name }
        guard duplicates.count > 1 else { return project.name }
        return "\(project.name) — \(project.url.deletingLastPathComponent().path)"
    }
}

private struct MacIDEAFileCommands: Commands {
    let items: ProjectCommandMenuItems

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Menu("New") {
                items.button("Project from Existing Folder…", .newProject)
                items.button("File…", .newFile)
                items.button("Directory…", .newDirectory)
                Divider()
                Menu("Scratch File") {
                    ForEach(ScratchFileLanguage.allCases) { language in
                        Button(LocalizedStringKey(language.title)) {
                            items.presentation.performAppearance(.newScratchFile(language))
                        }
                    }
                }
            }
            items.button("Open…", .openProject)
            items.button("Open File…", .openFile)
            Menu("Recent Projects") {
                if items.snapshot.project.recentProjects.isEmpty {
                    Text("No recent projects")
                }
                ForEach(items.snapshot.project.recentProjects) { project in
                    Button(items.recentTitle(project)) {
                        items.presentation.openRecent(project.url)
                    }
                    .help(project.url.path)
                    .disabled(!items.snapshot.isEnabled(.openProject)
                        || items.snapshot.access[project.url.standardizedFileURL] == .missing)
                }
            }
            items.button("Clone Repository…", .cloneRepository)
            Divider()
            items.button("Close Project", .closeProject)
        }
        CommandGroup(replacing: .saveItem) {
            items.button("Save", .save)
            items.button("Save All", .saveAll)
            items.button("Close Editor Tab", .closeEditor)
            Divider()
            items.button("Reload from Disk", .reloadFromDisk)
            items.button("Synchronize", .synchronize)
        }
    }
}

private struct MacIDEAFindCommands: Commands {
    let items: ProjectCommandMenuItems

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            items.button("Inline AI Edit…", .inlineAIEdit)
            Menu("Find") {
                items.button("Find…", .findInFile)
                items.button("Replace…", .replaceInFile)
                Divider()
                items.button("Find in Files…", .findInFiles)
                items.button("Replace in Files…", .replaceInFiles)
                Divider()
                items.button("Find Next", .findNext)
                items.button("Find Previous", .findPrevious)
                items.button("Find Usages", .usages)
            }
        }
    }
}

private struct MacIDEAToolCommands: Commands {
    let items: ProjectCommandMenuItems

    var body: some Commands {
        CommandMenu("Run") {
            Group {
                items.button("Run", .runConfiguration)
                items.button("Debug", .debugConfiguration)
                items.button("Stop Run", .stopRun)
                items.button("Stop Debug", .stopDebug)
                Divider()
            }
            Group {
                items.button("Debug: Resume", .debugResume)
                items.button("Debug: Step Over", .debugStepOver)
                items.button("Debug: Step Into", .debugStepInto)
                items.button("Debug: Step Out", .debugStepOut)
                Divider()
                items.button("Toggle Line Breakpoint", .toggleBreakpoint)
                items.button("View Breakpoints…", .viewBreakpoints)
            }
        }
        CommandMenu("Tools") {
            items.button("Terminal", .terminal)
            items.button("HTTP Client", .httpClient)
            items.button("Edit Configurations…", .editConfigurations)
            items.button("Identify / Rescan Project…", .rescan)
            Divider()
            items.button("Language Support…", .languageSettings)
            items.button("Restart Language Servers", .restartLanguageServers)
            Divider()
            Menu("Local History") {
                items.button("Show File History…", .fileHistory)
                items.button("Show Project History…", .projectHistory)
            }
        }
        CommandMenu("Git") {
            Group {
                items.button("Commit…", .showCommit)
                items.button("Push…", .push)
                items.button("Update Project…", .update)
                items.button("Fetch", .fetch)
                Divider()
                items.button("Branches…", .branches)
                items.button("New Branch…", .newBranch)
                items.button("Compare with Current Branch", .gitCompareWithBranch)
                items.button("Show Log", .showLog)
                Divider()
            }
            Group {
                Menu("Current File") {
                    items.button("Show Git Diff", .gitFileDiff)
                    items.button("Show History", .gitFileHistory)
                    items.toggle("Annotate with Git Blame", .toggleBlame)
                    Divider()
                    items.button("Rollback…", .gitFileRollback)
                }
                Divider()
                items.button("Stash / Shelve Changes…", .gitStashShelf)
                items.button("Manage Worktrees…", .gitWorktrees)
                Divider()
                items.button("Create Patch…", .gitCreatePatch)
                items.button("Apply Patch…", .gitApplyPatch)
            }
        }
    }
}
