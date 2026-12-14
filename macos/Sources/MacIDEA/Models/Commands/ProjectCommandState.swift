import Foundation

/// A menu request belongs to one opening of one project, even when the native
/// tab group or the currently selected project changes before dispatch.
struct ProjectCommandContext: Equatable, Hashable, Sendable {
    let windowID: UUID
    let sessionID: UUID
    let workspaceGeneration: Int
    let standaloneGeneration: Int
}

enum ProjectMenuCommand: String, CaseIterable, Sendable {
    static let byShortcutID = Dictionary(allCases.compactMap { command in
        command.shortcutID.map { ($0, command) }
    }, uniquingKeysWith: { first, _ in first })

    case newProject, newFile, newDirectory, openProject, openFile, cloneRepository
    case closeProject, save, saveAll, closeEditor, synchronize, reloadFromDisk, settings, about, checkUpdates
    case project, structure, commit, find, todo, database, git, terminal, run, debug, tests, problems
    case aiAgent, httpClient, goTools, cargoTools, plugins
    case hideAllToolWindows, resetLayout, splitRight, closeSplit
    case toggleSoftWrap, toggleBlame, zoomIn, zoomOut, resetZoom
    case mergeWindows, detachWindow, previousProject, nextProject
    case back, forward, searchEverywhere, goToType, goToFile, recentFiles, quickSwitchScheme, fileStructurePopup, goToLine, definition, implementation, usages
    case selectInProjectView, nextError, previousError, previousEditorTab, nextEditorTab
    case renameSymbol, formatDocument, sourceActions, refactorThis, completeSymbol, parameterInfo, quickDocumentation
    case commentLine, duplicateLine, deleteLine, moveLineUp, moveLineDown
    case foldExpand, foldCollapse, foldExpandAll, foldCollapseAll
    case foldExpandRecursively, foldCollapseRecursively, foldSelection
    case extendSelection, shrinkSelection, jumpToMatchingDelimiter
    case toggleLanguageIntelligenceMode
    case runConfiguration, debugConfiguration, stopRun, stopDebug
    case debugResume, debugStepOver, debugStepInto, debugStepOut, toggleBreakpoint, viewBreakpoints
    case findInFile, replaceInFile, findInFiles, replaceInFiles, findNext, findPrevious, inlineAIEdit
    case editConfigurations, rescan, languageSettings, appearanceSettings, restartLanguageServers
    case fileHistory, projectHistory, showCommit, push, update, fetch, branches, newBranch, showLog
    case gitFileDiff, gitFileHistory, gitFileRollback
    case gitStashShelf, gitWorktrees, gitCreatePatch, gitApplyPatch, gitCompareWithBranch

    var shortcutID: String? {
        switch self {
        case .openProject: "open-project"
        case .closeProject: "close-project"
        case .save: "save"
        case .settings: "settings"
        case .about: "about-macidea"
        case .project: "toggle-project"
        case .structure: "toggle-structure"
        case .commit: "toggle-commit"
        case .find: "toggle-find"
        case .todo: "toggle-todo"
        case .database: "toggle-database"
        case .git: "toggle-git-log"
        case .terminal: "toggle-terminal"
        case .run: "toggle-run"
        case .debug: "toggle-debug"
        case .tests: "toggle-tests"
        case .problems: "toggle-problems"
        case .aiAgent: "toggle-ai-agent"
        case .httpClient: "toggle-http-client"
        case .goTools: "toggle-go"
        case .cargoTools: "toggle-cargo"
        case .plugins: "toggle-plugins"
        case .hideAllToolWindows: "hide-all-tool-windows"
        case .toggleSoftWrap: "toggle-soft-wrap"
        case .toggleBlame: "toggle-blame"
        case .back: "navigate-back"
        case .forward: "navigate-forward"
        case .searchEverywhere: "search-everywhere"
        case .goToType: "go-to-type"
        case .goToFile: "go-to-file"
        case .recentFiles: "recent-files"
        case .quickSwitchScheme: "quick-switch-scheme"
        case .fileStructurePopup: "file-structure-popup"
        case .goToLine: "go-to-line"
        case .definition: "go-to-definition"
        case .implementation: "go-to-implementation"
        case .usages: "find-usages"
        case .selectInProjectView: "select-in-project-view"
        case .nextError: "next-error"
        case .previousError: "previous-error"
        case .previousEditorTab: "previous-editor-tab"
        case .nextEditorTab: "next-editor-tab"
        case .foldCollapse: "fold-collapse"
        case .foldExpand: "fold-expand"
        case .foldCollapseAll: "fold-collapse-all"
        case .foldExpandAll: "fold-expand-all"
        case .foldCollapseRecursively: "fold-collapse-recursively"
        case .foldExpandRecursively: "fold-expand-recursively"
        case .foldSelection: "fold-selection"
        case .extendSelection: "extend-selection"
        case .shrinkSelection: "shrink-selection"
        case .jumpToMatchingDelimiter: "jump-to-matching-delimiter"
        case .renameSymbol: "rename-symbol"
        case .formatDocument: "format-document"
        case .sourceActions: "source-actions"
        case .refactorThis: "refactor-this"
        case .completeSymbol: "complete-symbol"
        case .parameterInfo: "parameter-info"
        case .quickDocumentation: "quick-documentation"
        case .toggleLanguageIntelligenceMode: "toggle-language-intelligence-mode"
        case .runConfiguration: "run"
        case .debugConfiguration: "debug"
        case .stopRun: "stop-run"
        case .stopDebug: "stop-debug"
        case .debugResume: "debug-resume"
        case .debugStepOver: "debug-step-over"
        case .debugStepInto: "debug-step-into"
        case .debugStepOut: "debug-step-out"
        case .toggleBreakpoint: "toggle-breakpoint"
        case .viewBreakpoints: "view-breakpoints"
        case .findInFile: "find-in-file"
        case .replaceInFile: "replace-in-file"
        case .findInFiles: "search-in-project"
        case .replaceInFiles: "replace-in-project"
        case .findNext: "find-next"
        case .findPrevious: "find-previous"
        case .inlineAIEdit: "inline-ai-edit"
        case .fileHistory: "local-history"
        case .projectHistory: "project-local-history"
        default: nil
        }
    }

    var isApplicationCommand: Bool {
        switch self {
        case .newProject, .openProject, .openFile, .cloneRepository, .settings,
             .about, .checkUpdates, .languageSettings, .appearanceSettings: true
        default: false
        }
    }
}

/// Only facts affecting menu presentation are projected. Editor text, caret
/// movement, terminal output and Git progress never become menu payloads.
struct ProjectCommandState: Equatable {
    var activeDocumentID: UUID?
    var activeEditorItem: EditorTabItem?
    var currentReferenceID: String?
    var enabled: Set<ProjectMenuCommand> = []
    var selected: Set<ProjectMenuCommand> = []
    var bindings: [ProjectMenuCommand: KeyboardShortcutBinding] = [:]
    var recentProjects: [RecentProject] = []
}

struct ProjectCommandRequest: Equatable {
    let command: ProjectMenuCommand
    let context: ProjectCommandContext
    let documentID: UUID?
    let editorItem: EditorTabItem?
    let referenceID: String?

    func matches(_ state: ProjectCommandState) -> Bool {
        switch command {
        case .closeEditor: return state.activeEditorItem == editorItem
        case .save, .reloadFromDisk, .findInFile, .replaceInFile, .goToLine, .definition,
             .implementation, .usages, .renameSymbol, .formatDocument,
             .sourceActions, .refactorThis, .completeSymbol, .parameterInfo, .quickDocumentation,
             .commentLine, .duplicateLine, .deleteLine, .moveLineUp, .moveLineDown,
             .foldExpand, .foldCollapse, .foldExpandAll, .foldCollapseAll,
             .foldExpandRecursively, .foldCollapseRecursively, .foldSelection,
             .extendSelection, .shrinkSelection, .jumpToMatchingDelimiter,
             .toggleBlame, .gitFileDiff, .gitFileHistory, .gitFileRollback,
             .selectInProjectView, .nextError, .previousError,
             .fileHistory, .findNext, .findPrevious:
            return state.activeDocumentID == documentID
        case .push, .update, .newBranch, .gitCompareWithBranch:
            return state.currentReferenceID == referenceID
        default: return true
        }
    }
}
