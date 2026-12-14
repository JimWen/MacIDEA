import MacIDEACoreContracts
import SwiftUI

// MARK: - Editor › General

private struct MarkdownPreviewWidthRow: View {
    @ObservedObject var preference: MarkdownPreviewWidthPreference

    var body: some View {
        MacIDEASettingsFormRow("Preview width") {
            MacIDEASettingsSelect(
                selection: Binding(get: { preference.mode }, set: preference.select),
                options: MarkdownPreviewWidthMode.allCases,
                width: 200,
                accessibilityLabel: "Preview width",
                title: \MarkdownPreviewWidthMode.title
            )
        }
    }
}

struct EditorGeneralSettingsPageView: View {
    @ObservedObject var settings: AppSettings
    let onNavigate: (SettingsCategory) -> Void

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "General",
            breadcrumbTrail: SettingsCategory.editor.breadcrumbTrail
        ) {
            MacIDEASettingsSection("Soft Wraps") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorSoftWrapEnabled,
                    title: "Soft-wrap files in editor"
                )
            }

            MacIDEASettingsSection("On Save") {
                MacIDEASettingsFormRow("Remove trailing spaces on") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorStripTrailingSpacesOnSave,
                        options: EditorStripTrailingSpacesMode.allCases,
                        width: 200,
                        accessibilityLabel: "Remove trailing spaces on",
                        title: \EditorStripTrailingSpacesMode.title
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.editorEnsureFinalNewlineOnSave,
                    title: "Ensure every saved file ends with a line break"
                )

                HStack(spacing: 8) {
                    Button("Configure Actions on Save…") {
                        onNavigate(.actionsOnSave)
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                    .macideaPointer()
                    Spacer(minLength: 0)
                }
            }

            MacIDEASettingsSection("Markdown Preview") {
                MarkdownPreviewWidthRow(preference: settings.markdownPreviewWidth)
            }

            MacIDEASettingsSection("Web & HTML Preview") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.showHTMLBrowserPopupInEditor,
                    title: "Show floating browser popup in HTML editor"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.htmlPreviewLiveReloadEnabled,
                    title: "Auto-reload HTML preview on edit"
                )
            }

            MacIDEASettingsSection(
                "General Sub-Pages",
                subtitle: "Expand Editor › General in the sidebar or jump directly to a focused subsection."
            ) {
                VStack(spacing: 6) {
                    subpageLinkRow(
                        category: .editorAppearance,
                        description: "Line numbers, gutter icons, indent guides, current line, right margin, and whitespaces."
                    )
                    subpageLinkRow(
                        category: .editorCodeFolding,
                        description: "Folding outline visibility and collapse-by-default rules for imports, comments, and methods."
                    )
                    subpageLinkRow(
                        category: .editorCodeCompletion,
                        description: "Auto-popup timing, case matching, parameter info, hover docs, and Inline AI Ghost Text."
                    )
                    subpageLinkRow(
                        category: .editorTabs,
                        description: "Single-row or multi-row editor tab layout and scope colors."
                    )
                    subpageLinkRow(
                        category: .editorInlayHints,
                        description: "Inline parameter/type hints and Code Vision usage & Git author lenses."
                    )
                }
            }
        }
    }

    private func subpageLinkRow(category: SettingsCategory, description: LocalizedStringKey) -> some View {
        Button {
            onNavigate(category)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: category.icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MacIDEATheme.accent)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(category.displayTitle))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(MacIDEATheme.primaryText)
                    Text(description)
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.tertiaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MacIDEATheme.inputBackground)
            .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                    .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .macideaPointer()
    }
}

// MARK: - Editor › General › Appearance

struct EditorAppearanceSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Appearance",
            breadcrumbTrail: SettingsCategory.editorAppearance.breadcrumbTrail
        ) {
            MacIDEASettingsSection("Gutter & Line Guides") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowLineNumbers,
                    title: "Show line numbers"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowGutterIcons,
                    title: "Show gutter icons (run markers, implementations, color swatches)"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowColorSwatchesInGutter,
                    title: "Show CSS/HTML color swatches in editor gutter"
                )
                .padding(.leading, 24)
                .disabled(!settings.editorShowGutterIcons)
                .opacity(settings.editorShowGutterIcons ? 1 : 0.5)

                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowIndentGuides,
                    title: "Show indent guides"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorHighlightCurrentLine,
                    title: "Highlight current line"
                )
            }

            MacIDEASettingsSection("Visual Guides & Whitespaces") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowRightMargin,
                    title: "Show hard wrap and visual right margin guide"
                )

                if settings.editorShowRightMargin {
                    MacIDEASettingsFormRow("Right margin column") {
                        MacIDEASettingsStepper(
                            value: $settings.editorRightMarginColumn,
                            in: 60...200,
                            step: 10,
                            width: 144,
                            accessibilityLabel: "Right margin column",
                            title: { "\($0) cols" }
                        )
                    }
                }

                MacIDEASettingsFormRow(
                    "Show whitespaces",
                    helpText: "Render subtle dots for spaces and arrows for tabs."
                ) {
                    MacIDEASettingsSegmentedControl(
                        selection: $settings.editorWhitespaceVisibility,
                        options: EditorWhitespaceVisibility.allCases,
                        width: 260,
                        title: \EditorWhitespaceVisibility.title
                    )
                }
            }

            MacIDEASettingsSection("Code Vision") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.showCodeVision,
                    title: "Show usages and Git author"
                )
            }
        }
    }
}

// MARK: - Editor › General › Code Folding

struct EditorCodeFoldingSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Code Folding",
            breadcrumbTrail: SettingsCategory.editorCodeFolding.breadcrumbTrail
        ) {
            MacIDEASettingsSection("Outline") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowFoldingOutline,
                    title: "Show code folding outline"
                )
            }

            MacIDEASettingsSection(
                "Fold by default",
                subtitle: "Automatically collapse matching regions when opening a file."
            ) {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorFoldImportsByDefault,
                    title: "Imports"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorFoldCommentsByDefault,
                    title: "Documentation and block comments"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorFoldMethodsByDefault,
                    title: "Method and function bodies"
                )
            }
            .disabled(!settings.editorShowFoldingOutline)
            .opacity(settings.editorShowFoldingOutline ? 1 : 0.5)

            MacIDEASettingsSection("Shortcuts") {
                VStack(alignment: .leading, spacing: 6) {
                    shortcutHintRow("Collapse / Expand region", keys: "⌘-  /  ⌘+")
                    shortcutHintRow("Collapse All / Expand All", keys: "⇧⌘-  /  ⇧⌘+")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MacIDEATheme.inputBackground)
                .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                        .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                }
            }
        }
    }

    private func shortcutHintRow(_ title: LocalizedStringKey, keys: String) -> some View {
        HStack {
            Text(title)
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
            Spacer()
            Text(verbatim: keys)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(MacIDEATheme.primaryText)
        }
    }
}

// MARK: - Editor › General › Code Completion

struct EditorCodeCompletionSettingsPageView: View {
    @ObservedObject var settings: AppSettings
    let onNavigate: (SettingsCategory) -> Void

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Code Completion",
            breadcrumbTrail: SettingsCategory.editorCodeCompletion.breadcrumbTrail
        ) {
            MacIDEASettingsSection("Basic Completion") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorAutoPopupCompletion,
                    title: "Show suggestions as you type"
                )

                if settings.editorAutoPopupCompletion {
                    MacIDEASettingsFormRow("Auto-popup delay") {
                        MacIDEASettingsStepper(
                            value: $settings.editorAutoPopupCompletionDelayMs,
                            in: 0...500,
                            step: 25,
                            width: 144,
                            accessibilityLabel: "Auto-popup delay",
                            title: { "\($0) ms" }
                        )
                    }
                }

                MacIDEASettingsFormRow("Match case") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorCompletionCaseSensitivity,
                        options: EditorCompletionCaseSensitivity.allCases,
                        width: 220,
                        accessibilityLabel: "Match case",
                        title: \EditorCompletionCaseSensitivity.title
                    )
                }
            }

            MacIDEASettingsSection("Parameter Info & Quick Documentation") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorAutoShowParameterInfo,
                    title: "Show parameter info popup automatically on '(' and ','"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowQuickDocOnHover,
                    title: "Show quick documentation on mouse hover"
                )
                if settings.editorShowQuickDocOnHover {
                    MacIDEASettingsFormRow("Hover delay") {
                        MacIDEASettingsStepper(
                            value: $settings.editorQuickDocHoverDelayMs,
                            in: 150...1500,
                            step: 50,
                            width: 144,
                            accessibilityLabel: "Hover delay",
                            title: { "\($0) ms" }
                        )
                    }
                }
            }

            MacIDEASettingsSection(
                "Inline AI Completion (Ghost Text)",
                subtitle: "Uses your configured AI provider to suggest multi-token inline completions."
            ) {
                MacIDEASettingsCheckbox(
                    isOn: $settings.aiAgent.inlineGhostTextEnabled,
                    title: "Enable Inline AI Ghost Text completion"
                )

                if settings.aiAgent.inlineGhostTextEnabled {
                    MacIDEASettingsFormRow("Debounce delay") {
                        MacIDEASettingsStepper(
                            value: $settings.aiAgent.inlineGhostTextDebounceMs,
                            in: 150...2000,
                            step: 50,
                            width: 144,
                            accessibilityLabel: "Debounce delay",
                            title: { "\($0) ms" }
                        )
                    }
                }

                HStack {
                    Button("Configure AI Agent & Provider…") {
                        onNavigate(.ai)
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                    .macideaPointer()
                    Spacer()
                }
            }
        }
    }
}

// MARK: - Editor › General › Editor Tabs

struct EditorTabsSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Editor Tabs",
            breadcrumbTrail: SettingsCategory.editorTabs.breadcrumbTrail
        ) {
            MacIDEASettingsSection("Appearance") {
                MacIDEASettingsFormRow("Tab layout") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorTabLayoutMode,
                        options: EditorTabLayoutMode.allCases,
                        width: 220,
                        accessibilityLabel: "Tab layout",
                        title: \EditorTabLayoutMode.title
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.fileColorsEnabled,
                    title: "Show File Colors in editor tabs"
                )

                MacIDEASettingsCheckbox(
                    isOn: $settings.compactModeEnabled,
                    title: "Compact mode (tighter toolbars, tabs, and tree rows)"
                )
            }
        }
    }
}

// MARK: - Editor › General › Inlay Hints

struct EditorInlayHintsSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Inlay Hints",
            breadcrumbTrail: SettingsCategory.editorInlayHints.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Inline Hints & Code Vision",
                subtitle: "Displays parameter names, inferred types, references, and Git author lenses supplied by active language servers."
            ) {
                MacIDEASettingsCheckbox(
                    isOn: $settings.showInlayHints,
                    title: "Show inlay hints"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.showCodeVision,
                    title: "Show usages and Git author"
                )
            }
        }
    }
}

// MARK: - Editor › Code Editing

struct EditorCodeEditingSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Code Editing",
            breadcrumbTrail: SettingsCategory.editorCodeEditing.breadcrumbTrail
        ) {
            MacIDEASettingsSection("Smart Keys") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorAutoClosePairs,
                    title: "Auto-close brackets, quotes, and HTML/JSX tags"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorAutoRenameHTMLTags,
                    title: "Auto-rename paired HTML/JSX tags"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorSmartEnterIndent,
                    title: "Smart indent and pair expansion on Enter"
                )
            }

            MacIDEASettingsSection("Quick Documentation") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowQuickDocOnHover,
                    title: "Show quick documentation on mouse hover"
                )
                if settings.editorShowQuickDocOnHover {
                    MacIDEASettingsFormRow("Hover delay") {
                        MacIDEASettingsStepper(
                            value: $settings.editorQuickDocHoverDelayMs,
                            in: 150...1500,
                            step: 50,
                            width: 144,
                            accessibilityLabel: "Hover delay",
                            title: { "\($0) ms" }
                        )
                    }
                }
            }

            MacIDEASettingsSection("Formatting") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.formatOnSave,
                    title: "Format document on save"
                )
            }
        }
    }
}

// MARK: - Editor › Font

struct EditorFontSettingsPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var settings: AppSettings

    var body: some View {
        let isDark = colorScheme == .dark
        let resolvedScheme = settings.resolvedEditorColorScheme(isDark: isDark)

        MacIDEASettingsPageContainer(
            title: "Font",
            breadcrumbTrail: SettingsCategory.editorFont.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Typography",
                subtitle: "Applies immediately across all open editors, virtualized large files, and diff panes."
            ) {
                MacIDEASettingsFormRow("Font") {
                    HStack(spacing: 8) {
                        TerminalFontPicker(
                            selection: $settings.editorFontFamily,
                            fonts: settings.terminalFonts,
                            includesDefault: true,
                            label: "Editor font family",
                            defaultTitleKey: "Default editor font (JetBrains Mono)"
                        )
                        .frame(minWidth: 220, maxWidth: 320, minHeight: 30)

                        Button("Refresh fonts") {
                            settings.refreshTerminalFonts()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 10, height: 30, fontSize: 12))
                    }
                }

                MacIDEASettingsFormRow("Size") {
                    MacIDEASettingsStepper(
                        value: $settings.editorFontSize,
                        in: 10...24,
                        step: 1,
                        width: 136,
                        accessibilityLabel: "Size",
                        title: { "\(Int($0.rounded())) pt" }
                    )
                }

                MacIDEASettingsFormRow("Line height") {
                    MacIDEASettingsStepper(
                        value: $settings.editorLineHeightMultiple,
                        in: 1.0...2.0,
                        step: 0.1,
                        width: 136,
                        accessibilityLabel: "Line height",
                        title: { String(format: "%.1f", $0) }
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.editorFontLigatures,
                    title: "Enable ligatures"
                )
            }

            MacIDEASettingsSection("Preview") {
                EditorColorSchemePreviewCard(
                    scheme: resolvedScheme,
                    fontFamily: settings.editorFontFamily,
                    fontSize: CGFloat(settings.editorFontSize),
                    lineHeightMultiple: settings.editorLineHeightMultiple,
                    enableLigatures: settings.editorFontLigatures,
                    showLigatureSample: true
                )
                .id("\(settings.themeRevision)-\(settings.editorFontSize)-\(settings.editorLineHeightMultiple)-\(settings.editorFontLigatures)-\(settings.editorFontFamily ?? "")-\(isDark)")
            }
        }
        .onAppear {
            settings.loadTerminalFontsIfNeeded()
        }
    }
}

// MARK: - Editor › Code Style

struct EditorCodeStyleSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Code Style",
            breadcrumbTrail: SettingsCategory.editorCodeStyle.breadcrumbTrail
        ) {
            MacIDEASettingsSection("Tabs and Indents") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorUseTabCharacter,
                    title: "Use tab character"
                )

                MacIDEASettingsFormRow("Tab size / Indent") {
                    MacIDEASettingsSelect(
                        selection: $settings.tabWidth,
                        options: [2, 4, 8],
                        width: 140,
                        accessibilityLabel: "Tab size / Indent",
                        title: { "\($0) spaces" }
                    )
                }

                indentationPreviewStrip
            }

            MacIDEASettingsSection("Wrapping and Guides") {
                MacIDEASettingsFormRow("Hard wrap at") {
                    MacIDEASettingsStepper(
                        value: $settings.editorRightMarginColumn,
                        in: 60...200,
                        step: 10,
                        width: 144,
                        accessibilityLabel: "Hard wrap at",
                        title: { "\($0) cols" }
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowRightMargin,
                    title: "Show hard wrap and visual right margin guide"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorSoftWrapEnabled,
                    title: "Soft-wrap files in editor"
                )
            }

            MacIDEASettingsSection(
                "Formatting",
                subtitle: "Language formatters (gofmt/gopls, rustfmt, ruff/black, prettier) honor project-level configuration files when active."
            ) {
                MacIDEASettingsCheckbox(
                    isOn: $settings.formatOnSave,
                    title: "Format document on save"
                )
            }
        }
    }

    private var indentationPreviewStrip: some View {
        let marker = settings.editorUseTabCharacter
            ? "→" + String(repeating: " ", count: max(1, settings.tabWidth - 1))
            : String(repeating: "·", count: settings.tabWidth)
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "func handleRequest(ctx Context) {")
            Text(verbatim: "\(marker)if ctx.IsValid() {")
            Text(verbatim: "\(marker)\(marker)return respondOK()")
            Text(verbatim: "\(marker)}")
            Text(verbatim: "}")
        }
        .font(MacIDEATheme.editorSwiftUIFont(size: 11.5))
        .foregroundStyle(MacIDEATheme.secondaryText)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacIDEATheme.inputBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
        }
    }
}

// MARK: - Editor › File Encodings

struct EditorFileEncodingsSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "File Encodings",
            breadcrumbTrail: SettingsCategory.editorFileEncodings.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Encoding",
                subtitle: "Valid UTF-8 and BOM-prefixed files are detected automatically. Global Encoding is used as fallback for legacy files and for newly created documents."
            ) {
                MacIDEASettingsFormRow("Global Encoding") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorDefaultEncoding,
                        options: EditorFileEncoding.allCases,
                        width: 220,
                        accessibilityLabel: "Global Encoding",
                        title: \EditorFileEncoding.title
                    )
                }

                MacIDEASettingsFormRow("Create UTF-8 files") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorUTF8BOMPolicy,
                        options: EditorUTF8BOMPolicy.allCases,
                        width: 220,
                        accessibilityLabel: "Create UTF-8 files",
                        title: \EditorUTF8BOMPolicy.title
                    )
                }
            }

            MacIDEASettingsSection("Line Separators") {
                MacIDEASettingsFormRow("Line separator") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorDefaultLineSeparator,
                        options: EditorLineSeparator.allCases,
                        width: 240,
                        accessibilityLabel: "Line separator",
                        title: \EditorLineSeparator.title
                    )
                }
            }

            MacIDEASettingsSection("On Save") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorEnsureFinalNewlineOnSave,
                    title: "Ensure every saved file ends with a line break"
                )

                MacIDEASettingsFormRow("Remove trailing spaces on") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorStripTrailingSpacesOnSave,
                        options: EditorStripTrailingSpacesMode.allCases,
                        width: 200,
                        accessibilityLabel: "Remove trailing spaces on",
                        title: \EditorStripTrailingSpacesMode.title
                    )
                }
            }
        }
    }
}

// MARK: - Editor › File Types

struct EditorFileTypesSettingsPageView: View {
    @ObservedObject var settings: AppSettings
    let onNavigate: (SettingsCategory) -> Void
    @State private var newPattern = ""
    @State private var selectedLanguageID = "json"

    private var availableLanguageIDs: [String] {
        var ids = Set(LanguageSyntaxProfileRegistry.shared.allProfiles.map(\.languageID))
        for format in SyntaxHighlightingRegistry.bundled.formats {
            ids.insert(format.id)
        }
        return ids.sorted()
    }

    private var sortedCustomAssociations: [(pattern: String, languageID: String)] {
        settings.customFileTypeAssociations
            .map { (pattern: $0.key, languageID: $0.value) }
            .sorted { $0.pattern < $1.pattern }
    }

    var body: some View {
        let languageIDs = availableLanguageIDs

        MacIDEASettingsPageContainer(
            title: "File Types",
            breadcrumbTrail: SettingsCategory.editorFileTypes.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Custom File Name Patterns",
                subtitle: "Map custom extensions or wildcard patterns (such as *.conf, *.tpl, or Makefile.local) to a syntax language."
            ) {
                HStack(spacing: 8) {
                    TextField("Pattern (e.g. *.conf, .envrc)", text: $newPattern)
                        .macideaSettingsTextField()
                        .frame(maxWidth: 240)
                        .onSubmit { addAssociation() }

                    MacIDEASettingsSelect(
                        selection: $selectedLanguageID,
                        options: languageIDs.isEmpty ? ["json"] : languageIDs,
                        width: 160,
                        accessibilityLabel: "Language",
                        title: { $0 }
                    )

                    Button("Add") {
                        addAssociation()
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 12, height: 30, fontSize: 12))
                    .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Spacer(minLength: 0)
                }

                if sortedCustomAssociations.isEmpty {
                    Text("No custom file type associations defined.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(sortedCustomAssociations.enumerated()), id: \.element.pattern) { index, entry in
                            if index > 0 {
                                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                            }
                            HStack(spacing: 10) {
                                Text(verbatim: entry.pattern)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.primaryText)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10))
                                    .foregroundStyle(MacIDEATheme.tertiaryText)
                                Text(verbatim: entry.languageID)
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(MacIDEATheme.subtleSelection)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                Spacer()
                                Button {
                                    settings.customFileTypeAssociations.removeValue(forKey: entry.pattern)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                .macideaIconButton()
                                .help("Remove")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                        }
                    }
                    .background(MacIDEATheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                    }
                }
            }

            MacIDEASettingsSection(
                "Recognized File Types",
                subtitle: "Built-in and active plugin syntax profiles."
            ) {
                VStack(spacing: 0) {
                    let profiles = LanguageSyntaxProfileRegistry.shared.allProfiles
                    ForEach(Array(profiles.enumerated()), id: \.element.languageID) { index, profile in
                        if index > 0 {
                            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                        }
                        let patterns = (profile.fileExtensions.sorted().map { "*.\($0)" } + profile.fileNames.sorted())
                            .joined(separator: ", ")
                        HStack(spacing: 10) {
                            Text(verbatim: profile.languageID)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.primaryText)
                                .frame(width: 116, alignment: .leading)
                            Text(verbatim: patterns.isEmpty ? "—" : patterns)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                }
                .background(MacIDEATheme.inputBackground)
                .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                        .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                }
            }

            MacIDEASettingsSection("Ignored Files and Folders") {
                HStack(spacing: 10) {
                    Text("\(settings.hiddenDirectoryNames.count) hidden directories, \(settings.hiddenFilePatterns.count) file patterns")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                    Spacer(minLength: 8)
                    Button("Edit in System Settings…") {
                        onNavigate(.systemSettings)
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                    .macideaPointer()
                }
            }
        }
        .onAppear {
            if !languageIDs.contains(selectedLanguageID), let first = languageIDs.first {
                selectedLanguageID = first
            }
        }
    }

    private func addAssociation() {
        let pattern = newPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !pattern.isEmpty, !selectedLanguageID.isEmpty else { return }
        settings.customFileTypeAssociations[pattern] = selectedLanguageID
        newPattern = ""
    }
}

// MARK: - Tools › Actions on Save

struct ActionsOnSaveSettingsPageView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        MacIDEASettingsPageContainer(
            title: "Actions on Save",
            breadcrumbTrail: SettingsCategory.actionsOnSave.breadcrumbTrail
        ) {
            MacIDEASettingsSection(
                "Document Actions",
                subtitle: "Automatically applied whenever a document is saved manually or by Autosave."
            ) {
                MacIDEASettingsCheckbox(
                    isOn: $settings.formatOnSave,
                    title: "Reformat code (via active language server)"
                )

                MacIDEASettingsFormRow("Remove trailing spaces on") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorStripTrailingSpacesOnSave,
                        options: EditorStripTrailingSpacesMode.allCases,
                        width: 200,
                        accessibilityLabel: "Remove trailing spaces on",
                        title: \EditorStripTrailingSpacesMode.title
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.editorEnsureFinalNewlineOnSave,
                    title: "Ensure every saved file ends with a line break"
                )
            }

            MacIDEASettingsSection("Autosave") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.autoSave,
                    title: "Save changed files automatically"
                )
                if settings.autoSave {
                    MacIDEASettingsFormRow("Save after") {
                        MacIDEASettingsSelect(
                            selection: $settings.autoSaveDelay,
                            options: [0.5, 1.5, 3.0],
                            width: 160,
                            accessibilityLabel: "Save after",
                            title: { seconds in
                                seconds == 1
                                    ? MacIDEASettingsLocalization.localizedString("1 second")
                                    : MacIDEASettingsLocalization.format("%.1f seconds", seconds)
                            }
                        )
                    }
                }
            }
        }
    }
}
