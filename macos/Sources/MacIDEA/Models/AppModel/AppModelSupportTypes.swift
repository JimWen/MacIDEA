import Foundation
import MacIDEACoreContracts
import MacIDEADebugModule

enum SettingsCategory: String, CaseIterable, Identifiable {
    enum SectionGroup: String, CaseIterable, Identifiable {
        case appearanceAndBehavior = "Appearance & Behavior"
        case keymap = "Keymap"
        case editor = "Editor"
        case plugins = "Plugins"
        case versionControl = "Version Control"
        case languagesAndFrameworks = "Languages & Frameworks"
        case tools = "Tools"
        case updatesAndDiagnostics = "Updates & Diagnostics"

        var id: String { rawValue }

        /// Whether this group renders as a collapsible parent node with child items
        /// in the left settings tree (`false` for top-level leaf entries `Keymap` and `Plugins`).
        var isCollapsibleGroup: Bool {
            self != .keymap && self != .plugins
        }

        var icon: String {
            switch self {
            case .appearanceAndBehavior: "paintbrush"
            case .keymap: "keyboard"
            case .editor: "doc.text"
            case .plugins: "puzzlepiece.extension"
            case .versionControl: "arrow.triangle.branch"
            case .languagesAndFrameworks: "chevron.left.forwardslash.chevron.right"
            case .tools: "wrench.and.screwdriver"
            case .updatesAndDiagnostics: "gearshape.2"
            }
        }
    }

    // Appearance & Behavior
    case general = "General"
    case menusAndToolbars = "Menus and Toolbars"
    case systemSettings = "System Settings"
    case fileColors = "File Colors"
    case notifications = "Notifications"

    // Keymap (top-level leaf)
    case keymap = "Keymap"

    // Editor (GoLand-aligned 3-level hierarchy under General + sibling pages)
    case editor = "Editor"
    case editorAppearance = "Editor Appearance"
    case editorCodeFolding = "Code Folding"
    case editorCodeCompletion = "Code Completion"
    case editorTabs = "Editor Tabs"
    case editorInlayHints = "Inlay Hints"
    case editorCodeEditing = "Code Editing"
    case editorFont = "Font"
    case colorScheme = "Color Scheme"
    case editorCodeStyle = "Code Style"
    case editorFileEncodings = "File Encodings"
    case editorFileTypes = "File Types"

    // Plugins (top-level leaf)
    case plugins = "Plugins"

    // Version Control
    case git = "Git"

    // Languages & Frameworks
    case lsp = "LSP"
    case go = "Go"
    case rust = "Rust"
    case python = "Python"

    // Tools
    case actionsOnSave = "Actions on Save"
    case terminal = "Terminal"
    case ai = "AI & Commit"
    case aiProviders = "AI Providers & Commit"

    // Updates & Diagnostics
    case updates = "Updates"
    case diagnostics = "Diagnostics"

    var id: String { rawValue }

    /// Display label shown in the left tree and page header while keeping
    /// `rawValue` stable for existing callers, persistence, and tests.
    var displayTitle: String {
        switch self {
        case .general: "Appearance"
        case .menusAndToolbars: "Menus and Toolbars"
        case .systemSettings: "System Settings"
        case .fileColors: "File Colors"
        case .notifications: "Notifications"
        case .keymap: "Keymap"
        case .editor: "General"
        case .editorAppearance: "Appearance"
        case .editorCodeFolding: "Code Folding"
        case .editorCodeCompletion: "Code Completion"
        case .editorTabs: "Editor Tabs"
        case .editorInlayHints: "Inlay Hints"
        case .editorCodeEditing: "Code Editing"
        case .editorFont: "Font"
        case .colorScheme: "Color Scheme"
        case .editorCodeStyle: "Code Style"
        case .editorFileEncodings: "File Encodings"
        case .editorFileTypes: "File Types"
        case .plugins: "Plugins"
        case .git: "Git"
        case .lsp: "Language Support"
        case .go: "Go"
        case .rust: "Rust"
        case .python: "Python"
        case .actionsOnSave: "Actions on Save"
        case .terminal: "Terminal"
        case .ai: "AI Agent & MCP"
        case .aiProviders: "AI Providers & Commit"
        case .updates: "Updates"
        case .diagnostics: "Diagnostics"
        }
    }

    var sectionGroup: SectionGroup {
        switch self {
        case .general, .menusAndToolbars, .systemSettings, .fileColors, .notifications:
            .appearanceAndBehavior
        case .keymap:
            .keymap
        case .editor, .editorAppearance, .editorCodeFolding, .editorCodeCompletion,
             .editorTabs, .editorInlayHints, .editorCodeEditing, .editorFont,
             .colorScheme, .editorCodeStyle, .editorFileEncodings, .editorFileTypes:
            .editor
        case .plugins:
            .plugins
        case .git:
            .versionControl
        case .lsp, .go, .rust, .python:
            .languagesAndFrameworks
        case .actionsOnSave, .terminal, .ai, .aiProviders:
            .tools
        case .updates, .diagnostics:
            .updatesAndDiagnostics
        }
    }

    /// Optional parent category for 3-level GoLand hierarchy (e.g. `Editor › General › Code Folding`).
    var parentCategory: SettingsCategory? {
        switch self {
        case .editorAppearance, .editorCodeFolding, .editorCodeCompletion, .editorTabs, .editorInlayHints:
            .editor
        default:
            nil
        }
    }

    /// Child sub-pages nested directly under this category in the left navigation tree.
    var childCategories: [SettingsCategory] {
        switch self {
        case .editor:
            [.editorAppearance, .editorCodeFolding, .editorCodeCompletion, .editorTabs, .editorInlayHints]
        default:
            []
        }
    }

    var breadcrumbParent: String? {
        sectionGroup.isCollapsibleGroup ? sectionGroup.rawValue : nil
    }

    /// Full ancestor breadcrumb segments preceding `displayTitle` in the sticky page header.
    var breadcrumbTrail: [String] {
        guard sectionGroup.isCollapsibleGroup else { return [] }
        if let parentCategory {
            return [sectionGroup.rawValue, parentCategory.displayTitle]
        }
        return [sectionGroup.rawValue]
    }

    var icon: String {
        switch self {
        case .general: "paintbrush"
        case .menusAndToolbars: "menubar.rectangle"
        case .systemSettings: "gearshape"
        case .fileColors: "swatchpalette"
        case .notifications: "bell.badge"
        case .keymap: "keyboard"
        case .editor: "doc.plaintext"
        case .editorAppearance: "eye"
        case .editorCodeFolding: "chevron.down.square"
        case .editorCodeCompletion: "text.badge.checkmark"
        case .editorTabs: "rectangle.topthird.inset.filled"
        case .editorInlayHints: "text.bubble"
        case .editorCodeEditing: "pencil.and.outline"
        case .editorFont: "textformat"
        case .colorScheme: "paintpalette"
        case .editorCodeStyle: "text.alignleft"
        case .editorFileEncodings: "globe"
        case .editorFileTypes: "doc.badge.gearshape"
        case .plugins: "puzzlepiece.extension"
        case .git: "arrow.triangle.branch"
        case .lsp: "server.rack"
        case .go, .rust, .python: "chevron.left.forwardslash.chevron.right"
        case .actionsOnSave: "checkmark.seal"
        case .terminal: "terminal"
        case .ai: "wand.and.stars"
        case .aiProviders: "sparkles.rectangle.stack"
        case .updates: "arrow.down.circle"
        case .diagnostics: "stethoscope"
        }
    }

    var languageProviderID: String? {
        switch self {
        case .go: "go"
        case .rust: "rust"
        case .python: "python"
        default: nil
        }
    }

    var runtimeCommand: String? {
        switch self {
        case .go: "go"
        case .rust: "cargo"
        case .python: "python3"
        default: nil
        }
    }
}

/// Product-level availability switches for integrations that require external
/// credentials or services. Keeping these switches in one place lets the UI
/// and application model disable an integration consistently without removing
/// its implementation, tests, or shared contracts.
enum MacIDEAFeatureAvailability {
    /// Pull request support is temporarily hidden while the macOS credential
    /// and signing story is being redesigned for preview and contributor builds.
    static let githubPullRequests = false
}

enum WorkbenchNotificationSeverity: Equatable {
    case information
    case success
    case warning
    case error
}

enum WorkbenchNotificationAction: Equatable {
    case installLanguageServer(providerID: String)
    case enablePrecisionLSP
    case identifyRunConfiguration
    case configureGoRuntime
    case configureRustRuntime
    case configurePythonRuntime

    var title: String {
        switch self {
        case .installLanguageServer: "Install"
        case .enablePrecisionLSP: "Enable Precision LSP"
        case .identifyRunConfiguration: "Configure"
        case .configureGoRuntime: "Configure Go"
        case .configureRustRuntime: "Configure Rust"
        case .configurePythonRuntime: "Configure Python"
        }
    }
}

struct WorkbenchNotification: Identifiable, Equatable {
    let id: UUID
    let message: String
    let title: String?
    let severity: WorkbenchNotificationSeverity
    let action: WorkbenchNotificationAction?
    let createdAt: Date
    var isRead: Bool

    init(
        id: UUID = UUID(),
        message: String,
        title: String? = nil,
        severity: WorkbenchNotificationSeverity = .information,
        action: WorkbenchNotificationAction? = nil,
        createdAt: Date = Date(),
        isRead: Bool = false
    ) {
        self.id = id
        self.message = message
        self.title = title
        self.severity = severity
        self.action = action
        self.createdAt = createdAt
        self.isRead = isRead
    }
}

struct DebugBreakpointPresentationState {
    var isManagerPresented = false
    var pendingEditor: GenericDebugBreakpoint?

    mutating func reset() {
        isManagerPresented = false
        pendingEditor = nil
    }
}

enum SidebarDestination: String, CaseIterable, Identifiable {
    case project
    case structure
    case changes
    case pullRequests
    case search
    case todo
    case database

    var id: String { rawValue }
    var title: String {
        switch self {
        case .project: "Project"
        case .structure: "Structure"
        case .changes: "Commit"
        case .pullRequests: "Pull Requests"
        case .search: "Find"
        case .todo: "TODO"
        case .database: "Database"
        }
    }
    var systemImage: String {
        switch self {
        case .project: "folder"
        case .structure: "list.bullet.indent"
        case .changes: "slider.horizontal.3"
        case .pullRequests: "arrow.triangle.pull"
        case .search: "magnifyingglass"
        case .todo: "checklist"
        case .database: "cylinder.split.1x2"
        }
    }
    var commandID: String? {
        switch self {
        case .project: "toggle-project"
        case .structure: "toggle-structure"
        case .changes: "toggle-commit"
        case .search: "toggle-find"
        case .todo: "toggle-todo"
        default: nil
        }
    }
    var ideaAssetPath: String? {
        switch self {
        case .project: "toolwindows/toolWindowProject.svg"
        case .structure: "toolwindows/toolWindowStructure.svg"
        case .changes: "toolwindows/toolWindowCommit.svg"
        case .pullRequests: "toolwindows/toolWindowPullRequests.svg"
        case .search: "toolwindows/toolWindowFind.svg"
        case .todo: "toolwindows/toolWindowTodo.svg"
        case .database: "toolwindows/toolWindowDatabase.svg"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .pullRequests:
            MacIDEAFeatureAvailability.githubPullRequests
        case .project, .structure, .changes, .search, .todo, .database:
            true
        }
    }
}

typealias ProjectItemEditKind = MacIDEACoreContracts.ProjectItemEditKind
typealias ProjectFileTemplate = MacIDEACoreContracts.ProjectFileTemplate
typealias ProjectItemClipboard = MacIDEACoreContracts.ProjectItemClipboard
typealias ProjectItemEditRequest = MacIDEACoreContracts.ProjectItemEditRequest
typealias ProjectItemDeletionRequest = MacIDEACoreContracts.ProjectItemDeletionRequest

enum CopyReferenceKind: Equatable, Sendable {
    case absolutePath
    case relativePath
    case fileName
    case pathWithLine(Int)
}

enum EditorLineEditCommandKind: Equatable, Sendable {
    case toggleLineComment
    case duplicateLine
    case deleteLine
    case moveLineUp
    case moveLineDown
}

struct EditorLineEditCommandRequest: Equatable, Sendable {
    let id = UUID()
    let documentID: UUID
    let kind: EditorLineEditCommandKind
}

enum SearchEverywhereScope: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case classes = "Classes"
    case files = "Files"
    case symbols = "Symbols"
    case actions = "Actions"
    case text = "Text"

    var id: String { rawValue }
}

enum EditorFoldCommandKind: Equatable, Sendable {
    case toggleCurrent
    case expandCurrent
    case collapseCurrent
    case expandAll
    case collapseAll
    case expandRecursively
    case collapseRecursively
    case foldSelection
    case extendSelection
    case shrinkSelection
    case jumpToMatchingDelimiter
}

struct EditorFoldCommandRequest: Equatable, Sendable {
    let id = UUID()
    let documentID: UUID
    let kind: EditorFoldCommandKind
}

enum EditorSplitCommandKind: Equatable, Sendable {
    case splitRight
    case closeSplit
}

struct EditorSplitCommandRequest: Equatable, Sendable {
    let id = UUID()
    let kind: EditorSplitCommandKind
}

struct GitLogPathFilterRequest: Equatable, Sendable {
    let id = UUID()
    let path: String
}

enum GitToolTabKind: Equatable, Sendable {
    case log
    case worktrees
}

struct GitToolTabRequest: Equatable, Sendable {
    let id = UUID()
    let tab: GitToolTabKind
}

enum CommitSidebarTabKind: Equatable, Sendable {
    case commit
    case shelf
}

struct CommitSidebarTabRequest: Equatable, Sendable {
    let id = UUID()
    let tab: CommitSidebarTabKind
}

enum FindNotificationKeys {
    static let query = "query"
    static let direction = "direction"
    static let matchCase = "matchCase"
    static let wholeWords = "wholeWords"
    static let regularExpression = "regularExpression"
    static let replacement = "replacement"
    /// 替换通知的目标文档标识；接收编辑器必须与之匹配才执行替换。
    static let documentID = "documentID"
}

extension Notification.Name {
    static let macideaFindQueryChanged = Notification.Name("macideaFindQueryChanged")
    static let macideaFindNavigate = Notification.Name("macideaFindNavigate")
    static let macideaFindDismiss = Notification.Name("macideaFindDismiss")
    static let macideaFindReplaceNext = Notification.Name("macideaFindReplaceNext")
    static let macideaFindReplaceAll = Notification.Name("macideaFindReplaceAll")
}

struct ProjectTreeRevealRequest: Equatable {
    let id = UUID()
    let fileURL: URL
    let isDirectory: Bool
}

enum ProjectTreeLocator {
    static func matchingURL(for url: URL, among projectFiles: [URL]) -> URL? {
        let standardizedPath = url.standardizedFileURL.path
        return projectFiles.first(where: {
            $0.standardizedFileURL.path == standardizedPath
        })
    }

    static func matchingURL(for url: URL, in node: FileNode) -> URL? {
        let standardizedPath = url.standardizedFileURL.path
        if node.url.standardizedFileURL.path == standardizedPath {
            return node.url
        }
        if node.collapsedAncestorPaths.contains(where: {
            URL(fileURLWithPath: $0).standardizedFileURL.path == standardizedPath
        }) {
            return node.url
        }
        for child in node.children ?? [] {
            if let match = matchingURL(for: url, in: child) {
                return match
            }
        }
        return nil
    }

    static func expandedDirectoryPaths(
        for itemURL: URL,
        rootURL: URL,
        includeItem: Bool = false
    ) -> Set<String> {
        let root = rootURL.standardizedFileURL
        let item = itemURL.standardizedFileURL
        var directory = includeItem ? item : item.deletingLastPathComponent()
        var paths = Set([root.path])
        while directory.path != root.path, directory.path.hasPrefix(root.path + "/") {
            paths.insert(directory.path)
            directory.deleteLastPathComponent()
        }
        return paths
    }
}
