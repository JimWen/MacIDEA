import Foundation

struct MacIDEACommandDefinition: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let group: MacIDEAActionGroup
    let defaultBindings: [KeyboardShortcutBinding]
}

enum MacIDEACommandCatalog {
    static let commands: [MacIDEACommandDefinition] = validated([
        command("open-project", "Open Project", "Open a local project folder", .project, "o", [.option, .command]),
        command("save", "Save", "Save the active document", .project, "s", [.command]),
        command("close-project", "Close Project", "Return to the Welcome screen", .project, "w", [.shift, .command]),
        command("settings", "Settings", "Configure editor and project behavior", .project, ",", [.command]),
        command("about-macidea", "About MacIDEA", "Show version, release date, and build information", .project),
        command("toggle-language-intelligence-mode", "Toggle Lightweight / Precision LSP Mode", "Switch between fast zero-LSP Lightweight Mode and Precision LSP for this project", .project),
        command("rebuild-java-index", "Java: Rebuild Index", "Clear the current project's Java index and rebuild it on next use", .project),
        command("reveal-in-finder", "Reveal in Finder", "Show the active file in Finder", .project),

        command("run", "Run", "Run selected configuration", .run, "r", [.control]),
        command("debug", "Debug", "Start debugging", .run, "d", [.control]),
        command("stop-run", "Stop Run", "Stop the current run", .run),
        command("stop-debug", "Stop Debug", "Stop the current debug session", .run),
        command("debug-resume", "Debug: Resume", "Resume the paused debug session", .run, "f9"),
        command("debug-step-over", "Debug: Step Over", "Execute the next source line", .run, "f8"),
        command("debug-step-into", "Debug: Step Into", "Enter the next function call", .run, "f7"),
        command("debug-step-out", "Debug: Step Out", "Return from the current function", .run, "f8", [.shift]),
        command("toggle-breakpoint", "Toggle Line Breakpoint", "Add or remove a breakpoint at the caret", .run, "f8", [.command]),
        command("view-breakpoints", "View Breakpoints", "Manage all project breakpoints", .run, "f8", [.shift, .command]),

        MacIDEACommandDefinition(
            id: "search-everywhere",
            title: "Search Everywhere",
            subtitle: "Find files and actions",
            group: .navigation,
            defaultBindings: [
                .doubleTap(.shift)
            ]
        ),
        command("go-to-type", "Go to Type", "Jump to a class, struct, interface, or type", .navigation, "o", [.command]),
        command("go-to-file", "Go to File", "Jump directly to a file in the project", .navigation, "o", [.shift, .command]),
        command("recent-files", "Recent Files", "Show recently opened files and panels", .navigation, "e", [.command]),
        command("quick-switch-scheme", "Switch View or Keymap", "Quickly switch theme, appearance, view mode, language, or keymap", .navigation, "`", [.control]),
        command("file-structure-popup", "File Structure", "Show an interactive outline popup for the active file", .navigation, "f12", [.command]),
        command("navigate-back", "Back", "Navigate to the previous editor location", .navigation, "[", [.command]),
        command("navigate-forward", "Forward", "Navigate to the next editor location", .navigation, "]", [.command]),
        command("find-in-file", "Find in File", "Search within the active editor", .navigation, "f", [.command]),
        command("find-next", "Find Next", "Move to the next match in the active editor", .navigation, "g", [.command]),
        command("find-previous", "Find Previous", "Move to the previous match in the active editor", .navigation, "g", [.shift, .command]),
        command("replace-in-file", "Replace in File", "Replace within the active editor", .navigation, "r", [.command]),
        command("go-to-line", "Go to Line", "Jump to a line and column in the active editor", .navigation, "l", [.command]),
        command("go-to-definition", "Go to Definition", "Navigate to the declaration of the selected symbol", .navigation, "b", [.command]),
        command("go-to-implementation", "Go to Implementation", "Navigate to an implementation of the selected symbol", .navigation, "b", [.option, .command]),
        command("find-usages", "Find Usages", "Find references to the selected symbol", .navigation, "u", [.option, .command]),
        command("rename-symbol", "Rename Symbol", "Rename the symbol at the caret across the workspace", .navigation, "f6", [.shift]),
        command("format-document", "Format Document", "Format the active document with the language server", .navigation, "l", [.option, .command]),
        command("source-actions", "Source Actions", "Show quick fixes and refactoring actions at the caret", .navigation, "return", [.option]),
        command("refactor-this", "Refactor This", "Show refactoring and rename actions at the caret", .navigation, "t", [.control]),
        command("complete-symbol", "Complete Symbol", "Show language-server completions at the caret", .navigation, "space", [.control]),
        command("parameter-info", "Parameter Info", "Show function parameter signature help at the caret", .navigation, "p", [.command]),
        command("quick-documentation", "Quick Documentation", "Show hover documentation for the symbol at the caret", .navigation, "f1"),
        command("search-in-project", "Find in Files", "Search text across the workspace", .navigation, "f", [.shift, .command]),
        command("replace-in-project", "Replace in Files", "Replace text across the workspace", .navigation, "r", [.shift, .command]),
        command("select-in-project-view", "Select in Project View", "Reveal the active file in the Project view", .navigation, "f1", [.option]),
        command("next-error", "Next Highlighted Error", "Jump to the next diagnostic in the active file", .navigation, "f2"),
        command("previous-error", "Previous Highlighted Error", "Jump to the previous diagnostic in the active file", .navigation, "f2", [.shift]),
        command("previous-editor-tab", "Previous Tab", "Switch to the previous open editor tab", .navigation, "[", [.shift, .command]),
        command("next-editor-tab", "Next Tab", "Switch to the next open editor tab", .navigation, "]", [.shift, .command]),
        MacIDEACommandDefinition(
            id: "fold-collapse",
            title: "Collapse",
            subtitle: "Collapse the code fold at the caret",
            group: .navigation,
            defaultBindings: [
                .keyPress(key: "-", modifiers: [.command]),
                .keyPress(key: "-", modifiers: [.control])
            ]
        ),
        MacIDEACommandDefinition(
            id: "fold-expand",
            title: "Expand",
            subtitle: "Expand the code fold at the caret",
            group: .navigation,
            defaultBindings: [
                .keyPress(key: "=", modifiers: [.command]),
                .keyPress(key: "=", modifiers: [.control])
            ]
        ),
        MacIDEACommandDefinition(
            id: "fold-collapse-all",
            title: "Collapse All",
            subtitle: "Collapse all code folds in the active editor",
            group: .navigation,
            defaultBindings: [
                .keyPress(key: "-", modifiers: [.shift, .command]),
                .keyPress(key: "-", modifiers: [.control, .shift])
            ]
        ),
        MacIDEACommandDefinition(
            id: "fold-expand-all",
            title: "Expand All",
            subtitle: "Expand all code folds in the active editor",
            group: .navigation,
            defaultBindings: [
                .keyPress(key: "=", modifiers: [.shift, .command]),
                .keyPress(key: "=", modifiers: [.control, .shift])
            ]
        ),
        command("fold-collapse-recursively", "Collapse Recursively", "Collapse the current region and nested folds", .navigation, "-", [.option, .command]),
        command("fold-expand-recursively", "Expand Recursively", "Expand the current region and nested folds", .navigation, "=", [.option, .command]),
        command("fold-selection", "Fold Selection / Remove Region", "Toggle a custom fold over the selected lines", .navigation, ".", [.command]),
        command("extend-selection", "Extend Selection", "Expand selection to the enclosing syntax node", .navigation, "up", [.option]),
        command("shrink-selection", "Shrink Selection", "Shrink selection back to the previous range", .navigation, "down", [.option]),
        command("jump-to-matching-delimiter", "Move Caret to Matching Brace", "Jump between matching brackets or XML tags", .navigation, "m", [.control, .shift]),

        command("toggle-project", "Project", "Show or hide the Project tool window", .window, "1", [.command]),
        command("toggle-structure", "Structure", "Show or hide the file Structure outline", .window, "7", [.command]),
        command("toggle-commit", "Commit", "Show or hide the Commit tool window", .window, "0", [.command]),
        command("toggle-find", "Find", "Show or hide the Find tool window", .window, "3", [.command]),
        command("toggle-todo", "TODO", "Show or hide the TODO tool window", .window),
        command("toggle-database", "Database", "Show or hide the Database tool window", .window),
        command("toggle-terminal", "Toggle Terminal", "Show or hide the Terminal tool window", .window, "f12", [.option]),
        command("toggle-problems", "Toggle Problems", "Show or hide language diagnostics", .window, "6", [.command]),
        command("toggle-git-log", "Toggle Git Log", "Show or hide Git history", .window, "9", [.command]),
        command("toggle-run", "Toggle Run", "Show or hide run output", .window, "4", [.command]),
        command("toggle-tests", "Toggle Tests", "Show or hide language-neutral test runners", .window),
        command("toggle-cargo", "Cargo", "Show or hide the Cargo tool window", .window),
        command("toggle-ai-agent", "AI Agent", "Show or hide the AI Agent tool window", .window, "l", [.shift, .command]),
        command("toggle-http-client", "HTTP Client", "Show or hide the HTTP Client tool window", .window),
        command("new-ai-agent-thread", "AI Agent: New Thread", "Start a new AI Agent conversation thread", .window),
        command("ask-ai-agent", "AI Agent: Ask About Selection", "Send the active file or selection to AI Agent", .window),
        command("explain-with-ai-agent", "AI Agent: Explain Selection", "Ask AI Agent to explain the active file or selection", .window),
        command("inline-ai-edit", "Inline AI Edit", "Open inline AI streaming edit bar for the current selection or line", .window, "k", [.command]),
        command("refresh-cargo", "Cargo: Refresh", "Reload Cargo workspace metadata", .project),
        command("cancel-cargo-refresh", "Cargo: Cancel Refresh", "Stop reading Cargo workspace metadata", .project),
        command("toggle-go", "Go Tools", "Show or hide the Go Tools tool window", .window),
        command("refresh-go", "Go: Refresh", "Reload Go workspace metadata", .project),
        command("cancel-go-refresh", "Go: Cancel Refresh", "Stop reading Go workspace metadata", .project),
        command("toggle-debug", "Toggle Debug", "Show or hide the Debug tool window", .window, "5", [.command]),
        command("toggle-plugins", "Plugins", "Show or hide the Plugins manager", .window),
        command("hide-all-tool-windows", "Hide All Tool Windows", "Hide or restore all docked tool windows", .window, "f12", [.shift, .command]),
        command("toggle-soft-wrap", "Soft Wrap", "Wrap long lines in the active editor", .window),
        command("toggle-compact-mode", "Compact Mode", "Switch between default and compact UI density for toolbars, rails, tabs, and trees", .window),
        command("toggle-blame", "Annotate with Git Blame", "Show or hide Git blame annotations in the gutter", .window),

        command("local-history", "Local History", "Open history for the active file", .history),
        command("project-local-history", "Project Local History", "Open project-wide local history", .history)
    ])

    static func command(id: String) -> MacIDEACommandDefinition? {
        commands.first { $0.id == id }
    }

    private static func command(
        _ id: String,
        _ title: String,
        _ subtitle: String,
        _ group: MacIDEAActionGroup,
        _ key: String? = nil,
        _ modifiers: KeyboardShortcutModifiers = []
    ) -> MacIDEACommandDefinition {
        MacIDEACommandDefinition(
            id: id,
            title: title,
            subtitle: subtitle,
            group: group,
            defaultBindings: key.map { [.keyPress(key: $0, modifiers: modifiers)] } ?? []
        )
    }

    private static func validated(_ commands: [MacIDEACommandDefinition]) -> [MacIDEACommandDefinition] {
        precondition(Set(commands.map(\.id)).count == commands.count, "Duplicate MacIDEA command ID")

        var owners: [KeyboardShortcutBinding: String] = [:]
        for command in commands {
            precondition(
                Set(command.defaultBindings).count == command.defaultBindings.count,
                "Duplicate shortcut within command \(command.id)"
            )
            for binding in command.defaultBindings {
                precondition(binding.isAssignable, "Invalid shortcut for command \(command.id)")
                precondition(owners[binding] == nil, "Shortcut conflict between \(owners[binding] ?? "") and \(command.id)")
                owners[binding] = command.id
            }
        }
        return commands
    }
}
