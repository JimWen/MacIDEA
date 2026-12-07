import SwiftUI
import MacIDEACoreContracts
import MacIDEAGitModule
import MacIDEAModuleAPI

@MainActor
final class SettingsViewState: ObservableObject {
    @Published var selection: SettingsCategory
    @Published var searchQuery = ""
    @Published var hiddenDirectoriesDraft = ""
    @Published var hiddenFilePatternsDraft = ""
    @Published var aiAPIKeyDraft = ""
    @Published var isFormatPickerPresented = false
    @Published var detectedTerminalShells: [String] = []
    @Published var colorSchemeImportFeedback: String?
    @Published var colorSchemeImportIsError = false

    init(initialCategory: SettingsCategory) {
        selection = initialCategory
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var updateChecker: UpdateChecker
    @ObservedObject var settings: AppSettings
    @ObservedObject var viewState: SettingsViewState
    @ObservedObject private var localizationCenter = MacIDEALocalizationCenter.shared
    let initialCategory: SettingsCategory
    private let onDismiss: (() -> Void)?
    private static let footerActionLabelWidth: CGFloat = 40

    init(
        settings: AppSettings,
        viewState: SettingsViewState,
        initialCategory: SettingsCategory = .general,
        onDismiss: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.viewState = viewState
        self.initialCategory = initialCategory
        self.onDismiss = onDismiss
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                categories
                Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
                content
            }
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            footer
        }
        .frame(minWidth: 800, minHeight: 560)
        .background {
            MacIDEATheme.settingsSurface
                .ignoresSafeArea()
        }
        .onAppear {
            syncVisibilityDrafts()
            model.refreshAIConfigurations()
            syncAIProviderDraft()
        }
        .onChange(of: settings.hiddenDirectoryNames) { _ in syncVisibilityDrafts() }
        .onChange(of: settings.hiddenFilePatterns) { _ in syncVisibilityDrafts() }
        .onChange(of: settings.commitMessageAI.activeProviderID) { _ in syncAIProviderDraft() }
        .onChange(of: initialCategory) { category in
            viewState.searchQuery = ""
            viewState.selection = category
        }
        .onChange(of: viewState.searchQuery) { _ in
            guard !filteredCategories.contains(viewState.selection),
                  let firstMatch = filteredCategories.first else { return }
            viewState.selection = firstMatch
        }
        .onChange(of: model.availableSettingsCategories) { categories in
            if !categories.contains(viewState.selection) { viewState.selection = .general }
        }
        .environment(\.locale, settings.language.locale)
    }

    private var categories: some View {
        VStack(spacing: 0) {
            settingsSearchField
                .padding(.horizontal, 8)
                .padding(.vertical, 10)

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    let workbenchCategories = filteredCategories.filter { $0.languageProviderID == nil }
                    let projectLanguageCategories = filteredCategories.filter { $0.languageProviderID != nil }

                    ForEach(workbenchCategories) { category in
                        categoryButton(category)
                    }

                    if !projectLanguageCategories.isEmpty {
                        HStack(spacing: 6) {
                            Text("Project Languages")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(MacIDEATheme.tertiaryText)
                            Rectangle()
                                .fill(MacIDEATheme.divider)
                                .frame(height: 1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                        .padding(.bottom, 4)

                        ForEach(projectLanguageCategories) { category in
                            categoryButton(category, showsProjectBadge: true)
                        }
                    }

                    if filteredCategories.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 18, weight: .light))
                            Text("No settings found")
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                    }
                }
                .padding(8)
            }
            .macideaScrollViewChrome(alwaysShowVertical: true, usesCompactScrollers: true)
        }
        .frame(width: 248)
        .frame(maxHeight: .infinity)
        .background(MacIDEATheme.settingsSurface)
    }

    private var settingsSearchField: some View {
        MacIDEASettingsSearchField("Search settings", text: $viewState.searchQuery)
    }

    private func categoryButton(_ category: SettingsCategory, showsProjectBadge: Bool = false) -> some View {
        let isSelected = viewState.selection == category
        return Button {
            viewState.selection = category
        } label: {
            HStack(spacing: 10) {
                Image(systemName: category.icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 18)
                Text(LocalizedStringKey(category.rawValue))
                    .font(.system(size: 12.5, weight: .regular))
                Spacer(minLength: 8)
                if showsProjectBadge {
                    Circle()
                        .fill(isSelected ? Color.white.opacity(0.85) : MacIDEATheme.accent)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: MacIDEATheme.Metrics.treeRowHeight)
            .background(isSelected ? MacIDEATheme.settingsSelection : .clear)
            .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.cornerRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(MacIDEATreeRowButtonStyle())
        .foregroundStyle(isSelected ? Color.white : MacIDEATheme.primaryText)
    }

    private var filteredCategories: [SettingsCategory] {
        let query = viewState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.availableSettingsCategories }

        return model.availableSettingsCategories.filter { category in
            searchTerms(for: category).contains { term in
                localizedSearchValue(term).localizedCaseInsensitiveContains(query)
                    || term.localizedCaseInsensitiveContains(query)
            }
        }
    }

    private func searchTerms(for category: SettingsCategory) -> [String] {
        switch category {
        case .general:
            ["General", "Appearance", "Color theme", "UI Theme", "Islands Dark", "Islands Light", "Darcula", "IntelliJ Light", "High Contrast", "Sync with OS", "Appearance mode", "Language", "Projects", "Files", "Version control", "Logs", "Log directory"]
        case .editor:
            ["Editor", "Color Scheme", "Syntax", "Import", "icls", "Display", "Editor tabs", "Font size", "File tree row height", "Indentation", "Tab width", "Inlay hints", "Format on save", "Code vision"]
        case .keymap:
            ["Keymap", "Keyboard shortcuts", "Shortcuts", "Actions"]
        case .terminal:
            ["Terminal", "Shell", "Default shell", "Terminal font", "Font family", "Font size", "Line height", "Fallback fonts", "History", "Cursor", "Input and scrolling", "Selection and links", "Copy on selection", "Detect links", "Arguments", "Working directory", "Environment variables"]
        case .lsp:
            ["LSP", "Language server", "Language Support", "Lightweight", "Precision LSP", "Code Intelligence"]
        case .go:
            ["Go", "GOROOT", "GOPATH", "GOMODCACHE", "GOPROXY", "GOPRIVATE", "go.mod", "SDK", "gopls", "Toolchain", "External Libraries"]
        case .rust:
            ["Rust", "Cargo", "rustc", "rustup", "CARGO_HOME", "RUSTUP_TOOLCHAIN", "sysroot", "rust-src", "Cargo.toml", "rust-analyzer", "Toolchain", "External Libraries"]
        case .python:
            ["Python", "Interpreter", "Virtual environment", "venv", "site-packages", "PYTHONPATH", "pyproject.toml", "requirements.txt", "basedpyright", "Language server", "External Libraries"]
        case .ai:
            ["AI & Commit", "AI Agent", "Codex", "Claude", "Worktree", "Permission", "Supervised", "Plan", "AI provider", "Model", "API key", "Commit message"]
        case .git:
            ["Git", "Fetch", "Tags", "Submodules", "Prune", "Commit identity", "Committer name", "Committer email", "Configuration scope", "user.name", "user.email"]
        case .updates:
            ["Updates", "Application version", "Update status", "Check for Updates"]
        case .diagnostics:
            ["Diagnostics", "Diagnostics bundle", "Export logs", "Bug report"]
        }
    }

    private func localizedSearchValue(_ key: String) -> String {
        MacIDEALocalizationRuntime.shared.translate(key, locale: settings.selectedLanguageID)
    }

    @ViewBuilder
    private var content: some View {
        if filteredCategories.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                Text("No settings found")
                    .font(.system(size: 15, weight: .medium))
                Text("Try a different search term.")
                    .font(MacIDEATheme.smallFont)
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewState.selection.languageProviderID != nil {
            ScrollView {
                ProjectLanguageSettingsView(category: viewState.selection) {
                    closeSettings()
                    model.showRunConfigurationEditor()
                }
                .id(viewState.selection)
                .frame(maxWidth: .infinity)
            }
            .macideaScrollViewChrome(alwaysShowVertical: true, usesCompactScrollers: true)
        } else if viewState.selection == .lsp {
            LSPControlCenterView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewState.selection == .keymap {
            KeyboardShortcutSettingsView(
                feature: model.keyboardShortcutFeature,
                language: settings.language
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(viewState.selection.rawValue))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .padding(.bottom, 8)

                    switch viewState.selection {
                    case .general: generalSettings
                    case .editor: editorSettings
                    case .keymap: EmptyView()
                    case .terminal:
                        TerminalSettingsView(settings: settings,
                                             displayDiagnostics: model.terminalFeature?.displayDiagnostics ?? [],
                                             retryDisplay: model.retryTerminalDisplayConfiguration)
                    case .lsp, .go, .rust, .python: EmptyView()
                    case .ai: aiSettings
                    case .git:
                        VStack(alignment: .leading, spacing: 14) {
                            GitExecutionSettingsView(settings: settings)
                            GitFetchSettingsView(options: $settings.gitFetchOptions)
                            GitIdentitySettingsView()
                        }
                        .frame(maxWidth: 760, alignment: .leading)
                    case .updates: updatesSettings
                    case .diagnostics: diagnosticsSettings
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .macideaScrollViewChrome(alwaysShowVertical: true, usesCompactScrollers: true)
        }
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            group("Appearance") {
                let uiThemeSelection = Binding<AppColorTheme>(
                    get: { settings.colorTheme },
                    set: { settings.selectUITheme($0) }
                )

                row("UI Theme") {
                    MacIDEASettingsSelect(
                        selection: uiThemeSelection,
                        options: AppColorTheme.allCases,
                        width: 200,
                        accessibilityLabel: "UI Theme",
                        title: \AppColorTheme.title
                    )
                }

                uiThemeSwatchGrid

                MacIDEASettingsCheckbox(
                    isOn: $settings.syncThemeWithOS,
                    title: "Sync theme with OS"
                )

                if settings.syncThemeWithOS {
                    row("Preferred light theme") {
                        MacIDEASettingsSelect(
                            selection: $settings.preferredLightUITheme,
                            options: AppColorTheme.lightCapableThemes,
                            width: 200,
                            accessibilityLabel: "Preferred light theme",
                            title: \AppColorTheme.title
                        )
                    }
                    row("Preferred dark theme") {
                        MacIDEASettingsSelect(
                            selection: $settings.preferredDarkUITheme,
                            options: AppColorTheme.darkCapableThemes,
                            width: 200,
                            accessibilityLabel: "Preferred dark theme",
                            title: \AppColorTheme.title
                        )
                    }
                } else {
                    row("Appearance mode") {
                        MacIDEASettingsSegmentedControl(
                            selection: $settings.themePreference,
                            options: AppThemePreference.allCases,
                            width: 260,
                            title: \AppThemePreference.title
                        )
                    }
                }

                Text("Choose an IDE UI theme independently from your Editor Color Scheme, or sync a light/dark pair with macOS.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                Divider().padding(.vertical, 2)

                let layoutSelection = Binding<WorkbenchLayoutPreset>(
                    get: { settings.workbenchLayoutPreset },
                    set: { model.applyWorkbenchLayoutPreset($0) }
                )
                row("Workspace layout") {
                    MacIDEASettingsSelect(
                        selection: layoutSelection,
                        options: WorkbenchLayoutPreset.allCases,
                        width: 260,
                        accessibilityLabel: "Workspace layout",
                        title: \WorkbenchLayoutPreset.title
                    )
                }

                MacIDEASettingsCheckbox(
                    isOn: $settings.compactModeEnabled,
                    title: "Compact mode (tighter toolbars, tabs, and tree rows)"
                )

                Divider().padding(.vertical, 2)

                MacIDEASettingsCheckbox(
                    isOn: $settings.fileColorsEnabled,
                    title: "Show File Colors in Project tree and editor tabs"
                )

                HStack(spacing: 8) {
                    Button("Apply Recommended Scope Colors") {
                        settings.applyRecommendedFileColorPresets()
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 12, height: 26, fontSize: 12))

                    if !settings.fileColorRules.isEmpty {
                        Button("Clear All") {
                            settings.fileColorRules = []
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(MacIDEATheme.error)
                        .macideaPointer()
                    }

                    Spacer()
                    Text("\(settings.fileColorRules.count) rule(s)")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }

                Divider().padding(.vertical, 2)

                Text("Workbench background")
                    .font(.system(size: 11.5, weight: .medium))

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.workbenchBackgroundFeature.displayName ?? "No background image selected")
                            .lineLimit(1)
                        Text("Shown across the entire workbench, including toolbars, project tree, editor, tabs, terminals, and status bar.")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                    }

                    Spacer(minLength: 8)

                    Button("Choose Image…") {
                        model.workbenchBackgroundFeature.chooseCustomImage()
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())

                    if settings.hasConfiguredWorkbenchBackground {
                        Button("Remove") {
                            model.workbenchBackgroundFeature.clear()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(MacIDEATheme.accent)
                        .macideaPointer()
                    }
                }

                if let error = model.workbenchBackgroundFeature.imageError {
                    Label {
                        Text(LocalizedStringKey(error))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.warning)
                    .fixedSize(horizontal: false, vertical: true)

                    Button("Retry") {
                        model.workbenchBackgroundFeature.retry()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MacIDEATheme.accent)
                    .macideaPointer()
                }

                if settings.hasConfiguredWorkbenchBackground {
                    row("Workbench background opacity") {
                        Slider(value: $settings.workbenchBackgroundOpacity, in: 0.05...1.0, step: 0.01)
                            .frame(width: 180)
                        Text("\(Int((settings.workbenchBackgroundOpacity * 100).rounded()))%")
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

            group("Language") {
                let packs = localizationCenter.availableLanguages
                let effectiveSelection = Binding<String>(
                    get: {
                        if packs.contains(where: { $0.locale == settings.selectedLanguageID }) {
                            return settings.selectedLanguageID
                        }
                        return AvailableLanguagePack.builtInEnglish.locale
                    },
                    set: { newValue in
                        settings.selectedLanguageID = newValue
                    }
                )
                row("Language") {
                    MacIDEASettingsSelect(
                        selection: effectiveSelection,
                        options: packs.map(\.locale),
                        width: 240,
                        accessibilityLabel: "Language",
                        title: { locale in
                            packs.first(where: { $0.locale == locale })?.displayName ?? locale
                        }
                    )
                    Button("Manage Language Packs…") {
                        dismiss()
                        model.togglePluginPanel()
                    }
                    .buttonStyle(.link)
                    .font(MacIDEATheme.smallFont)
                }

                Text("The interface language changes immediately. English is the default.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                if packs.count <= 1 {
                    Text("No language pack plugins enabled. Install or enable a language pack in Plugins to switch UI language.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
            }

            group("Projects") {
                row("Open projects in") {
                    MacIDEASettingsSelect(
                        selection: $settings.projectOpenBehavior,
                        options: ProjectOpenBehavior.allCases,
                        width: 220,
                        accessibilityLabel: "Open projects in",
                        title: \ProjectOpenBehavior.title
                    )
                }

                Text("New projects open as tabs by default. Drag a project tab out to create a separate window, or use Window → Merge All Project Windows to combine them again.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }

            group("Files") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.autoSave,
                    title: "Save changed files automatically"
                )
                if settings.autoSave {
                    row("Save after") {
                        MacIDEASettingsSelect(
                            selection: $settings.autoSaveDelay,
                            options: [0.5, 1.5, 3.0],
                            width: 150,
                            accessibilityLabel: "Save after",
                            title: autoSaveDelayTitle
                        )
                    }
                }
            }

            group("Git") {
                row("Save local changes with") {
                    MacIDEASettingsSelect(
                        selection: $settings.gitSaveChangesPolicy,
                        options: GitSaveChangesPolicy.allCases,
                        width: 180,
                        accessibilityLabel: "Save local changes with",
                        title: \GitSaveChangesPolicy.title
                    )
                }

                Text(LocalizedStringKey(settings.gitSaveChangesPolicy.description))
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            group("Hidden paths") {
                Text("One entry per line. Directory names hide matching folders; file entries support * and ?.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                Text("Directories")
                    .font(.system(size: 11.5, weight: .medium))
                TextEditor(text: $viewState.hiddenDirectoriesDraft)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 66)
                    .padding(5)
                    .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                    }

                Text("File patterns")
                    .font(.system(size: 11.5, weight: .medium))
                TextEditor(text: $viewState.hiddenFilePatternsDraft)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 52)
                    .padding(5)
                    .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                    }

                HStack {
                    Spacer()
                    Button("Apply") { applyVisibilityDrafts() }
                        .buttonStyle(MacIDEAPrimaryButtonStyle(
                            backgroundColor: MacIDEATheme.settingsPrimaryAction,
                            restingOpacity: 1
                        ))
                }
            }

            group("Logs") {
                Text("Log directory")
                    .font(.system(size: 11.5, weight: .medium))

                HStack(spacing: 10) {
                    Text(settings.logDirectory.path)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(settings.logDirectory.path)

                    Spacer(minLength: 8)

                    Button {
                        guard let directory = model.platformUI.chooseDirectory(
                            title: "Choose Log Directory",
                            prompt: "Choose"
                        ) else { return }
                        settings.setCustomLogDirectory(directory)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 16, weight: .regular))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .contentShape(Rectangle())
                    .macideaPointer()
                    .help("Choose Directory")
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46)
                .background(MacIDEATheme.inputBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                }

                HStack(spacing: 6) {
                    Text("Default directory")
                        .foregroundStyle(MacIDEATheme.secondaryText)
                    Text(settings.defaultLogDirectory.path)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(settings.defaultLogDirectory.path)

                    Spacer(minLength: 8)

                    if settings.customLogDirectory != nil {
                        Button {
                            settings.setCustomLogDirectory(nil)
                        } label: {
                            Text("Restore Default")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(MacIDEATheme.accent)
                        .macideaPointer()
                    }
                }
                .font(MacIDEATheme.smallFont)
            }
        }
    }

    private func autoSaveDelayTitle(_ delay: Double) -> String {
        switch delay {
        case 0.5: "0.5 seconds"
        case 1.5: "1.5 seconds"
        default: "3 seconds"
        }
    }

    private var uiThemeSwatchGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 112), spacing: 8)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(AppColorTheme.allCases) { theme in
                let isSelected = !settings.syncThemeWithOS && settings.colorTheme == theme
                let previewDark = theme.preferredPolarity.map { $0 == .dark } ?? (colorScheme == .dark)
                let frameColor = Color(nsColor: MacIDEATheme.nsColor(.window, theme: theme, isDark: previewDark))
                let canvasColor = Color(nsColor: MacIDEATheme.nsColor(.editor, theme: theme, isDark: previewDark))
                let accentColor = Color(nsColor: MacIDEATheme.nsColor(.accent, theme: theme, isDark: previewDark))
                Button {
                    settings.selectUITheme(theme)
                } label: {
                    HStack(spacing: 7) {
                        ZStack(alignment: .bottomTrailing) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(frameColor)
                                .frame(width: 22, height: 16)
                                .overlay {
                                    RoundedRectangle(cornerRadius: theme.usesIslandsChrome ? 3 : 1)
                                        .fill(canvasColor)
                                        .padding(theme.usesIslandsChrome ? 2.5 : 1)
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(MacIDEATheme.panelBorder, lineWidth: 0.75)
                                }
                            Circle()
                                .fill(accentColor)
                                .frame(width: 5, height: 5)
                                .padding(2)
                        }
                        Text(theme.title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .fill(isSelected ? MacIDEATheme.subtleSelection : MacIDEATheme.settingsControlBackground)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(isSelected ? MacIDEATheme.accent : MacIDEATheme.inputBorder, lineWidth: isSelected ? 1.5 : 1)
                    }
                }
                .buttonStyle(.plain)
                .macideaPointer()
            }
        }
    }

    private var editorSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            editorColorSchemeSettingsGroup
            group("Display") {
                row("Font size") {
                    MacIDEASettingsStepper(
                        value: $settings.editorFontSize,
                        in: 10...22,
                        step: 1,
                        width: 126,
                        accessibilityLabel: "Font size",
                        title: { "\(Int($0)) pt" }
                    )
                }
                row("File tree row height") {
                    MacIDEASettingsStepper(
                        value: $settings.projectTreeRowHeight,
                        in: 20...32,
                        step: 1,
                        width: 126,
                        accessibilityLabel: "File tree row height",
                        title: { "\(Int($0)) pt" }
                    )
                }
                MacIDEASettingsCheckbox(
                    isOn: $settings.showCodeVision,
                    title: "Show usages and Git author"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.showInlayHints,
                    title: "Show inlay hints"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.formatOnSave,
                    title: "Format document on save"
                )
            }
            group("Web & Smart Editing") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.showHTMLBrowserPopupInEditor,
                    title: "Show floating browser popup in HTML editor"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.htmlPreviewLiveReloadEnabled,
                    title: "Auto-reload HTML preview on edit"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorAutoClosePairs,
                    title: "Auto-close brackets, quotes, and HTML/JSX tags"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorAutoRenameHTMLTags,
                    title: "Auto-rename paired HTML/JSX tags"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.editorShowColorSwatchesInGutter,
                    title: "Show CSS/HTML color swatches in editor gutter"
                )
            }
            group("Editor tabs") {
                row("Layout") {
                    MacIDEASettingsSelect(
                        selection: $settings.editorTabLayoutMode,
                        options: EditorTabLayoutMode.allCases,
                        width: 180,
                        accessibilityLabel: "Layout",
                        title: \EditorTabLayoutMode.title
                    )
                }
            }
            group("Indentation") {
                row("Tab width") {
                    MacIDEASettingsSelect(
                        selection: $settings.tabWidth,
                        options: [2, 4, 8],
                        width: 130,
                        accessibilityLabel: "Tab width",
                        title: { "\($0) spaces" }
                    )
                }
            }
        }
    }

    private var editorColorSchemeSettingsGroup: some View {
        let options = settings.availableEditorColorSchemeOptions
        let optionIDs = options.map(\.id)
        let titleByID = Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0.title) })
        let activeScheme = settings.resolvedEditorColorScheme(isDark: colorScheme == .dark)
        let isSelectedImported = !activeScheme.isBuiltIn && settings.editorColorSchemeID == activeScheme.id

        return group("Color Scheme") {
            row("Editor color scheme") {
                MacIDEASettingsSelect(
                    selection: $settings.editorColorSchemeID,
                    options: optionIDs,
                    width: 240,
                    accessibilityLabel: "Editor color scheme",
                    title: { titleByID[$0] ?? $0 }
                )
            }

            HStack(spacing: 8) {
                Button("Import .icls / .theme.json…") {
                    importJetBrainsColorScheme()
                }
                .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 12, height: 26, fontSize: 12))

                if isSelectedImported {
                    Button("Remove") {
                        settings.removeImportedEditorColorScheme(id: activeScheme.id)
                        viewState.colorSchemeImportFeedback = nil
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(MacIDEATheme.error)
                    .macideaPointer()
                }

                Spacer()

                Text(activeScheme.isDark ? "Dark scheme" : "Light scheme")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }

            if let feedback = viewState.colorSchemeImportFeedback {
                Text(feedback)
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(viewState.colorSchemeImportIsError ? MacIDEATheme.error : MacIDEATheme.success)
                    .fixedSize(horizontal: false, vertical: true)
            }

            EditorColorSchemePreviewCard(scheme: activeScheme)

            Text("Pair any Editor Color Scheme with any UI Theme, or choose Follow UI Theme to match automatically.")
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
        }
    }

    private func importJetBrainsColorScheme() {
        guard let url = model.platformUI.chooseFile(
            title: "Import JetBrains Color Scheme",
            prompt: "Import"
        ) else { return }
        do {
            let imported = try settings.importEditorColorScheme(from: url)
            viewState.colorSchemeImportIsError = false
            viewState.colorSchemeImportFeedback = "Imported \"\(imported.name)\"."
        } catch {
            viewState.colorSchemeImportIsError = true
            viewState.colorSchemeImportFeedback = error.localizedDescription
        }
    }

    private var aiSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            AIAgentSettingsSectionView(settings: settings)
            group("AI provider") {
                if settings.commitMessageAI.providers.isEmpty {
                    Text("No AI provider is configured yet.")
                        .foregroundStyle(MacIDEATheme.secondaryText)
                } else {
                    row("Profile") {
                        MacIDEASettingsSelect(
                            selection: Binding(
                                get: { settings.commitMessageAI.activeProviderID ?? settings.commitMessageAI.providers[0].id },
                                set: { settings.selectCommitMessageProvider($0) }
                            ),
                            options: settings.commitMessageAI.providers.map(\.id),
                            width: 240,
                            accessibilityLabel: "Profile",
                            title: providerTitle
                        )
                    }

                    HStack(spacing: 8) {
                        Button("Add Provider") {
                            settings.addCommitMessageProvider()
                            syncAIProviderDraft()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())

                        Button("Remove") {
                            settings.removeActiveCommitMessageProvider()
                            syncAIProviderDraft()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                        .disabled(settings.activeCommitMessageProvider == nil)
                    }
                }

                if settings.activeCommitMessageProvider != nil {
                    TextField("Provider name", text: activeProviderTextBinding(\.name))
                        .macideaSettingsTextField()
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                    row("API protocol") {
                        MacIDEASettingsSelect(
                            selection: activeProviderProtocolBinding(),
                            options: CommitMessageAPIProtocol.allCases,
                            width: 240,
                            accessibilityLabel: "API protocol",
                            title: \CommitMessageAPIProtocol.title
                        )
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                    }
                    TextField("API URL", text: activeProviderTextBinding(\.endpoint))
                        .macideaSettingsTextField()
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                    if settings.activeCommitMessageProvider?.usesInsecureHTTP == true {
                        MacIDEASettingsCheckbox(
                            isOn: activeProviderBoolBinding(\.allowsInsecureHTTP),
                            title: "Allow insecure HTTP"
                        )
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                        Label(
                            settings.activeCommitMessageProvider?.allowsInsecureHTTP == true
                                ? "HTTP sends the API credential without encryption. Use only a trusted endpoint."
                                : "HTTP is blocked until you explicitly allow it for this provider.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.warning)
                    }
                    TextField("Model", text: activeProviderTextBinding(\.model))
                        .macideaSettingsTextField()
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)

                    HStack(spacing: 8) {
                        SecureField("API key or token", text: $viewState.aiAPIKeyDraft)
                            .macideaSettingsTextField()
                            .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                        Button("Save Key") {
                            model.saveActiveCommitMessageAPIKey(viewState.aiAPIKeyDraft)
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)
                    }

                    MacIDEASettingsCheckbox(
                        isOn: activeProviderBoolBinding(\.requiresAPIKey),
                        title: "Provider requires an API key"
                    )
                        .disabled(model.activeCommitMessageCredentialIsConfigurationManaged)

                    if model.activeCommitMessageCredentialIsConfigurationManaged,
                       let description = model.activeCommitMessageConfigurationSourceDescription {
                        Text(LocalizedStringKey(description))
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                    }
                }

                if !model.detectedAIConfigurations.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.detectedAIConfigurations) { configuration in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(MacIDEATheme.success)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(LocalizedStringKey(configuration.source.detectedTitle))
                                        .font(.system(size: 12, weight: .medium))
                                    Text("\(configuration.model) · \(configuration.endpoint)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                        .lineLimit(2)
                                    Text(LocalizedStringKey(
                                        configuration.hasCredential
                                            ? configuration.source.credentialAvailableTitle
                                            : configuration.source.noCredentialTitle
                                    ))
                                    .font(MacIDEATheme.smallFont)
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                Spacer()
                                Button(LocalizedStringKey(configuration.source.importTitle)) {
                                    if model.importAIConfiguration(configuration) {
                                        syncAIProviderDraft()
                                    }
                                }
                                .buttonStyle(MacIDEAPrimaryButtonStyle(
                                    backgroundColor: MacIDEATheme.settingsPrimaryAction,
                                    restingOpacity: 1
                                ))
                            }
                            .padding(10)
                            .background(MacIDEATheme.inputBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        }

                        HStack {
                            Spacer()
                            Button {
                                reloadAIConfigurations()
                            } label: {
                                Label("Reload AI configurations", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(MacIDEASecondaryButtonStyle())
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("MacIDEA looks for Codex and Claude configuration files on this Mac.")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Button {
                            reloadAIConfigurations()
                        } label: {
                            Label("Reload AI configurations", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                }

                if !model.activeCommitMessageCredentialIsConfigurationManaged {
                    Text("API keys are stored in MacIDEA's local application data and are never written to MacIDEA settings.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
            }

            group("Commit message generation") {
                row("Reasoning effort") {
                    MacIDEASettingsSelect(
                        selection: $settings.commitMessageAI.reasoningEffort,
                        options: CommitMessageReasoningEffort.allCases,
                        width: 230,
                        accessibilityLabel: "Reasoning effort",
                        title: \CommitMessageReasoningEffort.title
                    )
                }

                row("Output language") {
                    MacIDEASettingsSelect(
                        selection: $settings.commitMessageAI.language,
                        options: CommitMessageLanguage.allCases,
                        width: 230,
                        accessibilityLabel: "Output language",
                        title: \CommitMessageLanguage.title
                    )
                }

                formatPicker

                MacIDEASettingsCheckbox(
                    isOn: $settings.commitMessageAI.includeBody,
                    title: "Include a short body when useful"
                )

                row("Subject maximum length") {
                    MacIDEASettingsStepper(
                        value: $settings.commitMessageAI.subjectMaximumLength,
                        in: 40...120,
                        step: 4,
                        width: 146,
                        accessibilityLabel: "Subject maximum length",
                        title: { "\($0) chars" }
                    )
                }

                row("Diff character limit") {
                    MacIDEASettingsStepper(
                        value: $settings.commitMessageAI.maximumDiffCharacters,
                        in: 8_000...120_000,
                        step: 4_000,
                        width: 146,
                        accessibilityLabel: "Diff character limit",
                        title: { "\($0)" }
                    )
                }

                if settings.commitMessageAI.format == .custom {
                    Text("Custom instructions")
                        .font(.system(size: 11.5, weight: .medium))
                    TextEditor(text: $settings.commitMessageAI.customInstructions)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 92)
                        .padding(5)
                        .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                        .overlay {
                            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                        }
                }

                Text("Low effort and a small output limit are recommended for fast commit-message generation.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }

            group("Pull request description generation") {
                Picker("Description format", selection: $settings.commitMessageAI.pullRequestFormat) {
                    ForEach(PullRequestDescriptionFormat.allCases) { format in
                        Text(LocalizedStringKey(format.title)).tag(format)
                    }
                }
                .frame(maxWidth: 260, alignment: .leading)
                .macideaPointer()

                if settings.commitMessageAI.pullRequestFormat == .custom {
                    HStack {
                        Text("Markdown template")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Button("Restore Default Template") {
                            settings.commitMessageAI.pullRequestCustomTemplate =
                                CommitMessageAISettings.defaultPullRequestTemplate
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .macideaPointer()
                    }

                    TextEditor(text: $settings.commitMessageAI.pullRequestCustomTemplate)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 150)
                        .padding(5)
                        .background(MacIDEATheme.inputBackground)
                        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                        }

                    Text("Supported placeholders: {summary}, {changes}, {testing}, {risks}.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }

                Text("Pull request generation uses the selected provider, language, reasoning effort, and diff limit above.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                Label(
                    "The selected branch diff is sent to the active AI provider when you generate.",
                    systemImage: "lock.shield"
                )
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
            }
        }
    }

    private var formatPicker: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("Format")
                .foregroundStyle(MacIDEATheme.secondaryText)
                .frame(width: 118, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    toggleFormatPicker()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: settings.commitMessageAI.format.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.accent)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(settings.commitMessageAI.format.title))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(MacIDEATheme.primaryText)
                            Text(LocalizedStringKey(settings.commitMessageAI.format.description))
                                .font(MacIDEATheme.smallFont)
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .rotationEffect(.degrees(viewState.isFormatPickerPresented ? 180 : 0))
                            .animation(formatPickerAnimation, value: viewState.isFormatPickerPresented)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(viewState.isFormatPickerPresented ? MacIDEATheme.inputBackground.opacity(0.9) : MacIDEATheme.inputBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(
                                viewState.isFormatPickerPresented ? MacIDEATheme.inputFocusBorder : MacIDEATheme.inputBorder,
                                lineWidth: 1
                            )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .popover(isPresented: $viewState.isFormatPickerPresented, arrowEdge: .bottom) {
                    formatPickerPopover
                }

                formatExample
            }
            .frame(maxWidth: 420, alignment: .leading)
        }
    }

    private var formatPickerPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose a commit format")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MacIDEATheme.primaryText)
                    Text("Each built-in preset includes a preview of the generated message.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }

                Spacer(minLength: 8)

                Button {
                    viewState.isFormatPickerPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .macideaIconButton()
                .help("Close")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Rectangle()
                .fill(MacIDEATheme.divider)
                .frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(CommitMessageFormat.builtInCases) { format in
                        formatOption(format)
                    }

                    Rectangle()
                        .fill(MacIDEATheme.divider)
                        .frame(height: 1)
                        .padding(.vertical, 4)

                    formatOption(.custom)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
        }
        .frame(width: 430)
        .macideaPopupChrome(cornerRadius: 8)
    }

    private func formatOption(_ format: CommitMessageFormat) -> some View {
        let isSelected = settings.commitMessageAI.format == format

        return Button {
            selectFormat(format)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: format.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(LocalizedStringKey(format.title))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacIDEATheme.primaryText)
                        Spacer(minLength: 0)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(MacIDEATheme.accent)
                        }
                    }

                    Text(LocalizedStringKey(format.description))
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)

                    if format != .custom {
                        Text(LocalizedStringKey(format.example))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                            .lineLimit(format == .descriptive ? 3 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .macideaRowHover(
            isActive: isSelected,
            cornerRadius: 5,
            activeBackground: MacIDEATheme.subtleSelection
        )
        .macideaPointer()
    }

    @ViewBuilder
    private var formatExample: some View {
        if settings.commitMessageAI.format != .custom {
            VStack(alignment: .leading, spacing: 5) {
                Text("Example")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(MacIDEATheme.secondaryText)

                Text(LocalizedStringKey(settings.commitMessageAI.format.example))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .lineLimit(settings.commitMessageAI.format == .descriptive ? 4 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MacIDEATheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                    }
                    .id(settings.commitMessageAI.format)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .animation(formatPickerAnimation, value: settings.commitMessageAI.format)
            }
        }
    }

    private var formatPickerAnimation: Animation? {
        accessibilityReduceMotion ? nil : .easeOut(duration: 0.18)
    }

    private func toggleFormatPicker() {
        withAnimation(formatPickerAnimation) {
            viewState.isFormatPickerPresented.toggle()
        }
    }

    private func selectFormat(_ format: CommitMessageFormat) {
        withAnimation(formatPickerAnimation) {
            settings.commitMessageAI.format = format
            viewState.isFormatPickerPresented = false
        }
    }

    private var updatesSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            group("Application version") {
                row("Current version") {
                    Text(updateChecker.versionDescription)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .monospacedDigit()
                }
                Text("MacIDEA checks GitHub Releases for published updates.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }

            group("Update status") {
                updateStatusDescription
                StableRollbackControl()

                HStack(spacing: 10) {
                    Button {
                        Task { await updateChecker.checkForUpdates(manual: true) }
                    } label: {
                        Label(
                            updateChecker.isChecking ? "Checking for updates…" : "Check for Updates",
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .buttonStyle(MacIDEAPrimaryButtonStyle(
                        backgroundColor: MacIDEATheme.settingsPrimaryAction,
                        restingOpacity: 1
                    ))
                    .disabled(updateChecker.isBusy)

                    if case .waitingForTermination = updateChecker.status {
                        Button {
                            Task { await updateChecker.retryInstallation() }
                        } label: {
                            Label("Continue Installation", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                    if case .available(let version, _) = updateChecker.status {
                        Button {
                            Task { await updateChecker.installAvailableUpdate() }
                        } label: {
                            if updateChecker.isPreview {
                                Label("Install Preview", systemImage: "arrow.down.circle.fill")
                            } else {
                                Label("Update \(version)", systemImage: "arrow.down.circle.fill")
                            }
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                        .disabled(updateChecker.isBusy)
                    }
                }
            }
        }
    }

    private var diagnosticsSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            group("Diagnostic bundle") {
                Text("Package the redacted application log with an environment and performance snapshot into a zip you can attach to a bug report. Credentials, tokens, and home-directory paths are removed automatically, and you can review the file list before anything is written.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                Button {
                    model.diagnosticsFeature.presentExport()
                } label: {
                    Label("Export Diagnostics Bundle…", systemImage: "stethoscope")
                }
                .buttonStyle(MacIDEAPrimaryButtonStyle(
                    backgroundColor: MacIDEATheme.settingsPrimaryAction,
                    restingOpacity: 1
                ))
            }
        }
        .sheet(isPresented: Binding(
            get: { model.diagnosticsFeature.isPresented },
            set: { if !$0 { model.diagnosticsFeature.dismiss() } }
        )) {
            DiagnosticsExportSheet(feature: model.diagnosticsFeature)
        }
    }

    @ViewBuilder
    private var updateStatusDescription: some View {
        switch updateChecker.status {
        case .idle:
            Text("No update check has been performed yet.")
                .foregroundStyle(MacIDEATheme.secondaryText)
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking GitHub Releases…")
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
        case .available(let version, _):
            Label("Version \(version) is available.", systemImage: "arrow.down.circle.fill")
                .foregroundStyle(MacIDEATheme.accent)
        case .downloading(let version, let progress):
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    if let fractionCompleted = progress.fractionCompleted {
                        ProgressView(value: fractionCompleted)
                            .frame(maxWidth: .infinity)
                        Text("\(progress.percentage ?? 0)%")
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                        Text("Preparing…")
                            .frame(width: 58, alignment: .trailing)
                    }
                }
                Text("Downloading update \(version)…")
                    .font(MacIDEATheme.smallFont)
                if progress.downloadedBytes > 0 {
                    Text(progress.byteCountDescription)
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
        case .waitingForTermination:
            Text("Waiting to quit to complete the update.")
                .foregroundStyle(MacIDEATheme.secondaryText)
        case .installing(let version):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing update \(version)…")
            }
            .foregroundStyle(MacIDEATheme.secondaryText)
        case .upToDate(let version):
            Label("MacIDEA is up to date at version \(version).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(MacIDEATheme.success)
        case .failed(_, let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(MacIDEATheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(title))
                    .font(.system(size: 13, weight: .medium))
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            }
            content()
        }
        .font(.system(size: 13))
        .foregroundStyle(MacIDEATheme.primaryText)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(LocalizedStringKey(title))
                .frame(width: 170, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 28)
    }

    private func syncAIProviderDraft() {
        viewState.aiAPIKeyDraft = model.activeCommitMessageAPIKey
    }

    private func providerTitle(_ id: UUID) -> String {
        guard let provider = settings.commitMessageAI.providers.first(where: { $0.id == id }) else {
            return "Unnamed provider"
        }
        return provider.name.isEmpty ? "Unnamed provider" : provider.name
    }

    private func reloadAIConfigurations() {
        model.refreshAIConfigurations()
        syncAIProviderDraft()
    }

    private func activeProviderTextBinding(
        _ keyPath: WritableKeyPath<AIProviderProfile, String>
    ) -> Binding<String> {
        Binding(
            get: { settings.activeCommitMessageProvider?[keyPath: keyPath] ?? "" },
            set: { value in
                settings.updateActiveCommitMessageProvider { provider in
                    provider[keyPath: keyPath] = value
                }
            }
        )
    }

    private func activeProviderProtocolBinding() -> Binding<CommitMessageAPIProtocol> {
        Binding(
            get: { settings.activeCommitMessageProvider?.apiProtocol ?? .responses },
            set: { value in
                settings.updateActiveCommitMessageProvider { provider in
                    provider.apiProtocol = value
                }
            }
        )
    }

    private func activeProviderBoolBinding(
        _ keyPath: WritableKeyPath<AIProviderProfile, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { settings.activeCommitMessageProvider?[keyPath: keyPath] ?? true },
            set: { value in
                settings.updateActiveCommitMessageProvider { provider in
                    provider[keyPath: keyPath] = value
                }
            }
        )
    }


    private var footer: some View {
        HStack {
            Button("Restore Defaults") {
                // Commit native field editors before resetting so an old draft
                // cannot be submitted later when the settings window closes.
                NSApp.keyWindow?.makeFirstResponder(nil)
                settings.restoreDefaults()
            }
                .buttonStyle(MacIDEASecondaryButtonStyle())
            Spacer()
            HStack(spacing: 10) {
                Button { closeSettings() } label: {
                    Text("Cancel")
                        .frame(minWidth: Self.footerActionLabelWidth)
                }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button { closeSettings() } label: {
                    Text("OK")
                        .frame(minWidth: Self.footerActionLabelWidth)
                }
                    .buttonStyle(MacIDEAPrimaryButtonStyle(
                        backgroundColor: MacIDEATheme.settingsPrimaryAction,
                        restingOpacity: 1
                    ))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(MacIDEATheme.settingsSurface)
    }

    private func syncVisibilityDrafts() {
        viewState.hiddenDirectoriesDraft = settings.hiddenDirectoryNames.joined(separator: "\n")
        viewState.hiddenFilePatternsDraft = settings.hiddenFilePatterns.joined(separator: "\n")
    }

    private func applyVisibilityDrafts() {
        settings.hiddenDirectoryNames = entries(from: viewState.hiddenDirectoriesDraft)
        settings.hiddenFilePatterns = entries(from: viewState.hiddenFilePatternsDraft)
    }

    private func entries(from text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func closeSettings() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}
