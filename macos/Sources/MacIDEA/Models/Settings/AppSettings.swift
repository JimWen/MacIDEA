import Combine
import Foundation
import MacIDEACoreContracts
import MacIDEAGitModule
import MacIDEATerminalModule

enum MarkdownPreviewWidthMode: String, Codable, CaseIterable, Sendable {
    case wide, narrow

    var title: String { self == .wide ? "Wide" : "Narrow" }
}

/// Only the controls and web views that use this preference observe its changes.
@MainActor
final class MarkdownPreviewWidthPreference: ObservableObject {
    @Published private(set) var mode: MarkdownPreviewWidthMode
    private let persist: (MarkdownPreviewWidthMode) -> Void

    init(mode: MarkdownPreviewWidthMode, persist: @escaping (MarkdownPreviewWidthMode) -> Void) {
        self.mode = mode
        self.persist = persist
    }

    func select(_ next: MarkdownPreviewWidthMode) {
        guard next != mode else { return }
        mode = next
        persist(next)
    }

    func toggle() { select(mode == .wide ? .narrow : .wide) }
}

@MainActor
final class AppSettings: ObservableObject {
    private enum Key {
        static let colorTheme = "settings.colorTheme"
        static let themePreference = "settings.themePreference"
        static let syncThemeWithOS = "settings.syncThemeWithOS"
        static let preferredLightUITheme = "settings.preferredLightUITheme"
        static let preferredDarkUITheme = "settings.preferredDarkUITheme"
        static let editorColorSchemeID = "settings.editorColorSchemeID"
        static let importedEditorColorSchemes = "settings.importedEditorColorSchemes"
        static let workbenchLayoutPreset = "settings.workbenchLayoutPreset"
        static let compactModeEnabled = "settings.compactModeEnabled"
        static let fileColorsEnabled = "settings.fileColorsEnabled"
        static let fileColorRules = "settings.fileColorRules"
        static let language = "settings.language"
        static let dismissedChinesePackPrompt = "settings.dismissedChinesePackPrompt"
        static let editorFontSize = "settings.editorFontSize"
        static let editorFontFamily = "settings.editorFontFamily"
        static let editorLineHeightMultiple = "settings.editorLineHeightMultiple"
        static let editorFontLigatures = "settings.editorFontLigatures"
        static let markdownPreviewWidthMode = "settings.markdownPreviewWidthMode"
        static let editorSoftWrap = "settings.editorSoftWrap"
        static let editorShowLineNumbers = "settings.editorShowLineNumbers"
        static let editorShowGutterIcons = "settings.editorShowGutterIcons"
        static let editorShowIndentGuides = "settings.editorShowIndentGuides"
        static let editorHighlightCurrentLine = "settings.editorHighlightCurrentLine"
        static let editorShowRightMargin = "settings.editorShowRightMargin"
        static let editorRightMarginColumn = "settings.editorRightMarginColumn"
        static let editorWhitespaceVisibility = "settings.editorWhitespaceVisibility"
        static let editorShowFoldingOutline = "settings.editorShowFoldingOutline"
        static let editorFoldImportsByDefault = "settings.editorFoldImportsByDefault"
        static let editorFoldCommentsByDefault = "settings.editorFoldCommentsByDefault"
        static let editorFoldMethodsByDefault = "settings.editorFoldMethodsByDefault"
        static let editorAutoPopupCompletion = "settings.editorAutoPopupCompletion"
        static let editorAutoPopupCompletionDelayMs = "settings.editorAutoPopupCompletionDelayMs"
        static let editorCompletionCaseSensitivity = "settings.editorCompletionCaseSensitivity"
        static let editorAutoShowParameterInfo = "settings.editorAutoShowParameterInfo"
        static let editorShowQuickDocOnHover = "settings.editorShowQuickDocOnHover"
        static let editorQuickDocHoverDelayMs = "settings.editorQuickDocHoverDelayMs"
        static let editorUseTabCharacter = "settings.editorUseTabCharacter"
        static let editorSmartEnterIndent = "settings.editorSmartEnterIndent"
        static let editorStripTrailingSpacesOnSave = "settings.editorStripTrailingSpacesOnSave"
        static let editorEnsureFinalNewlineOnSave = "settings.editorEnsureFinalNewlineOnSave"
        static let editorDefaultLineSeparator = "settings.editorDefaultLineSeparator"
        static let editorDefaultEncoding = "settings.editorDefaultEncoding"
        static let editorUTF8BOMPolicy = "settings.editorUTF8BOMPolicy"
        static let customFileTypeAssociations = "settings.customFileTypeAssociations"
        static let workbenchChromeVisibility = "settings.workbenchChromeVisibility"
        static let notificationsShowPopups = "settings.notificationsShowPopups"
        static let notificationsMinimumPopupSeverity = "settings.notificationsMinimumPopupSeverity"
        static let notificationsDurationScale = "settings.notificationsDurationScale"
        static let projectTreeRowHeight = "settings.projectTreeRowHeight"
        static let tabWidth = "settings.tabWidth"
        static let editorTabLayoutMode = "settings.editorTabLayoutMode"
        static let showCodeVision = "settings.showCodeVision"
        static let showInlayHints = "settings.showInlayHints"
        static let formatOnSave = "settings.formatOnSave"
        static let showHTMLBrowserPopupInEditor = "settings.showHTMLBrowserPopupInEditor"
        static let htmlPreviewLiveReloadEnabled = "settings.htmlPreviewLiveReloadEnabled"
        static let editorAutoClosePairs = "settings.editorAutoClosePairs"
        static let editorAutoRenameHTMLTags = "settings.editorAutoRenameHTMLTags"
        static let editorShowColorSwatchesInGutter = "settings.editorShowColorSwatchesInGutter"
        static let languageIntelligenceMode = "settings.languageIntelligenceMode"
        static let autoSave = "settings.autoSave"
        static let autoSaveDelay = "settings.autoSaveDelay"
        static let terminalShell = "settings.terminalShell"
        static let terminalConfiguration = "settings.terminalConfiguration"
        static let terminalDisplayConfiguration = "settings.terminalDisplayConfiguration"
        static let hiddenDirectories = "settings.hiddenDirectories"
        static let hiddenFilePatterns = "settings.hiddenFilePatterns"
        static let gitExecutable = "settings.gitExecutable"
        static let gitUseCredentialHelper = "settings.gitUseCredentialHelper"
        static let gitFetchOptions = "settings.gitFetchOptions"
        static let gitSaveChangesPolicy = "settings.gitSaveChangesPolicy"
        static let projectOpenBehavior = "settings.projectOpenBehavior"
        static let commitMessageAI = "settings.commitMessageAI"
        static let aiAgent = "settings.aiAgent"
        static let keyboardShortcutOverrides = "settings.keyboardShortcutOverrides"
        static let customLogDirectory = "settings.customLogDirectory"
        static let workbenchBackground = "settings.workbenchBackground"
    }

    private struct KeyboardShortcutOverridesPayload: Codable {
        static let currentVersion = 1

        let version: Int
        let commands: [String: [KeyboardShortcutBinding]]
    }

    private struct TerminalConfigurationPayload: Codable {
        let version: Int
        let configuration: TerminalShellConfiguration
    }

    private struct TerminalDisplayConfigurationPayload: Codable {
        let version: Int
        let configuration: TerminalDisplayConfiguration
    }

    private let defaults: any KeyValueStore
    private let logDirectoryProvider: any LogDirectoryProviding
    private let terminalFontCatalog: (any TerminalFontCatalogProviding)?
    private var localizationObserver: NSObjectProtocol?
    private var isSyncingLanguageSelection = false
    private var terminalFontsLoaded = false
    @Published private(set) var terminalFonts: [TerminalFontChoice] = []

    @Published var colorTheme: AppColorTheme {
        didSet {
            defaults.set(colorTheme.rawValue, forKey: Key.colorTheme)
            syncThemeRuntime()
        }
    }
    @Published var themePreference: AppThemePreference {
        didSet {
            defaults.set(themePreference.rawValue, forKey: Key.themePreference)
            if syncThemeWithOS, themePreference != .system {
                syncThemeWithOS = false
            } else {
                syncThemeRuntime()
            }
        }
    }
    @Published var syncThemeWithOS: Bool {
        didSet {
            defaults.set(syncThemeWithOS, forKey: Key.syncThemeWithOS)
            if syncThemeWithOS, themePreference != .system {
                themePreference = .system
            } else {
                syncThemeRuntime()
            }
        }
    }
    @Published var preferredLightUITheme: AppColorTheme {
        didSet {
            defaults.set(preferredLightUITheme.rawValue, forKey: Key.preferredLightUITheme)
            syncThemeRuntime()
        }
    }
    @Published var preferredDarkUITheme: AppColorTheme {
        didSet {
            defaults.set(preferredDarkUITheme.rawValue, forKey: Key.preferredDarkUITheme)
            syncThemeRuntime()
        }
    }
    @Published var editorColorSchemeID: String {
        didSet {
            defaults.set(editorColorSchemeID, forKey: Key.editorColorSchemeID)
            syncThemeRuntime()
        }
    }
    @Published private(set) var importedEditorColorSchemes: [EditorColorScheme] {
        didSet {
            if let data = try? JSONEncoder().encode(importedEditorColorSchemes) {
                defaults.set(data, forKey: Key.importedEditorColorSchemes)
            }
            syncThemeRuntime()
        }
    }
    @Published private(set) var themeRevision: UInt64 = 0
    @Published var workbenchLayoutPreset: WorkbenchLayoutPreset {
        didSet { defaults.set(workbenchLayoutPreset.rawValue, forKey: Key.workbenchLayoutPreset) }
    }
    @Published var compactModeEnabled: Bool {
        didSet {
            defaults.set(compactModeEnabled, forKey: Key.compactModeEnabled)
            syncThemeRuntime()
        }
    }
    @Published var fileColorsEnabled: Bool {
        didSet { defaults.set(fileColorsEnabled, forKey: Key.fileColorsEnabled) }
    }
    @Published var fileColorRules: [FileColorRule] {
        didSet {
            if let data = try? JSONEncoder().encode(fileColorRules) {
                defaults.set(data, forKey: Key.fileColorRules)
            }
        }
    }
    @Published var language: AppLanguage {
        didSet {
            guard !isSyncingLanguageSelection else { return }
            isSyncingLanguageSelection = true
            defer { isSyncingLanguageSelection = false }
            defaults.set(language.rawValue, forKey: Key.language)
            if selectedLanguageID != language.rawValue {
                selectedLanguageID = language.rawValue
            }
            MacIDEALocalizationRuntime.shared.setActiveLocale(language.rawValue)
        }
    }
    /// Dynamic BCP-47 locale identifier supporting English (`en`) and any
    /// installed declarative Language Pack plugin (e.g., `zh-Hans`, `ja`, `ko`).
    @Published var selectedLanguageID: String {
        didSet {
            guard !isSyncingLanguageSelection else { return }
            isSyncingLanguageSelection = true
            defer { isSyncingLanguageSelection = false }
            defaults.set(selectedLanguageID, forKey: Key.language)
            let mapped = AppLanguage(rawValue: selectedLanguageID) ?? .english
            if language != mapped {
                language = mapped
            }
            MacIDEALocalizationRuntime.shared.setActiveLocale(selectedLanguageID)
        }
    }
    @Published var hasDismissedChinesePackPrompt: Bool {
        didSet { defaults.set(hasDismissedChinesePackPrompt, forKey: Key.dismissedChinesePackPrompt) }
    }
    @Published var editorFontSize: Double { didSet { defaults.set(editorFontSize, forKey: Key.editorFontSize) } }
    /// PostScript font name for the code editor (`nil` uses bundled JetBrains Mono).
    @Published var editorFontFamily: String? {
        didSet {
            let trimmed = editorFontFamily?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (trimmed?.isEmpty ?? true) ? nil : trimmed
            if editorFontFamily != normalized {
                editorFontFamily = normalized
                return
            }
            defaults.set(normalized, forKey: Key.editorFontFamily)
            syncThemeRuntime()
        }
    }
    /// Line height multiplier for the code editor (`1.0...2.0`, default `1.2`).
    @Published var editorLineHeightMultiple: Double {
        didSet {
            let clamped = min(max((editorLineHeightMultiple * 10).rounded() / 10, 1.0), 2.0)
            if editorLineHeightMultiple != clamped {
                editorLineHeightMultiple = clamped
                return
            }
            defaults.set(clamped, forKey: Key.editorLineHeightMultiple)
            syncThemeRuntime()
        }
    }
    /// Enables OpenType font ligatures in the code editor (for fonts like JetBrains Mono / Fira Code).
    @Published var editorFontLigatures: Bool {
        didSet {
            defaults.set(editorFontLigatures, forKey: Key.editorFontLigatures)
            syncThemeRuntime()
        }
    }
    /// 主编辑器软换行开关。默认关闭，与 IDEA 代码编辑器一致；
    /// 折行布局对超大文件有行数阈值兜底，见 `MacIDEATextViewportLayout`。
    let markdownPreviewWidth: MarkdownPreviewWidthPreference
    var markdownPreviewWidthMode: MarkdownPreviewWidthMode {
        get { markdownPreviewWidth.mode }
        set { markdownPreviewWidth.select(newValue) }
    }

    @Published var editorSoftWrapEnabled: Bool {
        didSet { defaults.set(editorSoftWrapEnabled, forKey: Key.editorSoftWrap) }
    }
    @Published var editorShowLineNumbers: Bool {
        didSet { defaults.set(editorShowLineNumbers, forKey: Key.editorShowLineNumbers) }
    }
    @Published var editorShowGutterIcons: Bool {
        didSet { defaults.set(editorShowGutterIcons, forKey: Key.editorShowGutterIcons) }
    }
    @Published var editorShowIndentGuides: Bool {
        didSet { defaults.set(editorShowIndentGuides, forKey: Key.editorShowIndentGuides) }
    }
    @Published var editorHighlightCurrentLine: Bool {
        didSet { defaults.set(editorHighlightCurrentLine, forKey: Key.editorHighlightCurrentLine) }
    }
    @Published var editorShowRightMargin: Bool {
        didSet { defaults.set(editorShowRightMargin, forKey: Key.editorShowRightMargin) }
    }
    @Published var editorRightMarginColumn: Int {
        didSet {
            let clamped = min(max(editorRightMarginColumn, 60), 200)
            if editorRightMarginColumn != clamped {
                editorRightMarginColumn = clamped
                return
            }
            defaults.set(clamped, forKey: Key.editorRightMarginColumn)
        }
    }
    @Published var editorWhitespaceVisibility: EditorWhitespaceVisibility {
        didSet { defaults.set(editorWhitespaceVisibility.rawValue, forKey: Key.editorWhitespaceVisibility) }
    }
    @Published var editorShowFoldingOutline: Bool {
        didSet { defaults.set(editorShowFoldingOutline, forKey: Key.editorShowFoldingOutline) }
    }
    @Published var editorFoldImportsByDefault: Bool {
        didSet { defaults.set(editorFoldImportsByDefault, forKey: Key.editorFoldImportsByDefault) }
    }
    @Published var editorFoldCommentsByDefault: Bool {
        didSet { defaults.set(editorFoldCommentsByDefault, forKey: Key.editorFoldCommentsByDefault) }
    }
    @Published var editorFoldMethodsByDefault: Bool {
        didSet { defaults.set(editorFoldMethodsByDefault, forKey: Key.editorFoldMethodsByDefault) }
    }
    @Published var editorAutoPopupCompletion: Bool {
        didSet { defaults.set(editorAutoPopupCompletion, forKey: Key.editorAutoPopupCompletion) }
    }
    @Published var editorAutoPopupCompletionDelayMs: Int {
        didSet {
            let clamped = min(max(editorAutoPopupCompletionDelayMs, 0), 500)
            if editorAutoPopupCompletionDelayMs != clamped {
                editorAutoPopupCompletionDelayMs = clamped
                return
            }
            defaults.set(clamped, forKey: Key.editorAutoPopupCompletionDelayMs)
        }
    }
    @Published var editorCompletionCaseSensitivity: EditorCompletionCaseSensitivity {
        didSet { defaults.set(editorCompletionCaseSensitivity.rawValue, forKey: Key.editorCompletionCaseSensitivity) }
    }
    @Published var editorAutoShowParameterInfo: Bool {
        didSet { defaults.set(editorAutoShowParameterInfo, forKey: Key.editorAutoShowParameterInfo) }
    }
    @Published var editorShowQuickDocOnHover: Bool {
        didSet { defaults.set(editorShowQuickDocOnHover, forKey: Key.editorShowQuickDocOnHover) }
    }
    @Published var editorQuickDocHoverDelayMs: Int {
        didSet {
            let clamped = min(max(editorQuickDocHoverDelayMs, 150), 1500)
            if editorQuickDocHoverDelayMs != clamped {
                editorQuickDocHoverDelayMs = clamped
                return
            }
            defaults.set(clamped, forKey: Key.editorQuickDocHoverDelayMs)
        }
    }
    @Published var editorUseTabCharacter: Bool {
        didSet { defaults.set(editorUseTabCharacter, forKey: Key.editorUseTabCharacter) }
    }
    @Published var editorSmartEnterIndent: Bool {
        didSet { defaults.set(editorSmartEnterIndent, forKey: Key.editorSmartEnterIndent) }
    }
    @Published var editorStripTrailingSpacesOnSave: EditorStripTrailingSpacesMode {
        didSet { defaults.set(editorStripTrailingSpacesOnSave.rawValue, forKey: Key.editorStripTrailingSpacesOnSave) }
    }
    @Published var editorEnsureFinalNewlineOnSave: Bool {
        didSet { defaults.set(editorEnsureFinalNewlineOnSave, forKey: Key.editorEnsureFinalNewlineOnSave) }
    }
    @Published var editorDefaultLineSeparator: EditorLineSeparator {
        didSet {
            defaults.set(editorDefaultLineSeparator.rawValue, forKey: Key.editorDefaultLineSeparator)
            syncEncodingRuntime()
        }
    }
    @Published var editorDefaultEncoding: EditorFileEncoding {
        didSet {
            defaults.set(editorDefaultEncoding.rawValue, forKey: Key.editorDefaultEncoding)
            syncEncodingRuntime()
        }
    }
    @Published var editorUTF8BOMPolicy: EditorUTF8BOMPolicy {
        didSet {
            defaults.set(editorUTF8BOMPolicy.rawValue, forKey: Key.editorUTF8BOMPolicy)
            syncEncodingRuntime()
        }
    }
    @Published var customFileTypeAssociations: [String: String] {
        didSet {
            if let data = try? JSONEncoder().encode(customFileTypeAssociations) {
                defaults.set(data, forKey: Key.customFileTypeAssociations)
            }
            LanguageSyntaxProfileRegistry.shared.setCustomFileAssociations(customFileTypeAssociations)
        }
    }
    @Published var workbenchChromeVisibility: WorkbenchChromeVisibility {
        didSet {
            if let data = try? JSONEncoder().encode(workbenchChromeVisibility) {
                defaults.set(data, forKey: Key.workbenchChromeVisibility)
            }
        }
    }
    @Published var notificationsShowPopups: Bool {
        didSet { defaults.set(notificationsShowPopups, forKey: Key.notificationsShowPopups) }
    }
    @Published var notificationsMinimumPopupSeverity: NotificationPopupSeverity {
        didSet { defaults.set(notificationsMinimumPopupSeverity.rawValue, forKey: Key.notificationsMinimumPopupSeverity) }
    }
    @Published var notificationsDurationScale: NotificationDurationScale {
        didSet { defaults.set(notificationsDurationScale.rawValue, forKey: Key.notificationsDurationScale) }
    }
    @Published var projectTreeRowHeight: Double {
        didSet { defaults.set(projectTreeRowHeight, forKey: Key.projectTreeRowHeight) }
    }

    var effectiveProjectTreeRowHeight: CGFloat {
        let base = CGFloat(projectTreeRowHeight)
        return compactModeEnabled ? max(18, base - 4) : base
    }
    @Published var tabWidth: Int { didSet { defaults.set(tabWidth, forKey: Key.tabWidth) } }
    @Published var editorTabLayoutMode: EditorTabLayoutMode {
        didSet { defaults.set(editorTabLayoutMode.rawValue, forKey: Key.editorTabLayoutMode) }
    }
    @Published var showCodeVision: Bool { didSet { defaults.set(showCodeVision, forKey: Key.showCodeVision) } }
    @Published var showInlayHints: Bool { didSet { defaults.set(showInlayHints, forKey: Key.showInlayHints) } }
    @Published var formatOnSave: Bool { didSet { defaults.set(formatOnSave, forKey: Key.formatOnSave) } }
    @Published var showHTMLBrowserPopupInEditor: Bool {
        didSet { defaults.set(showHTMLBrowserPopupInEditor, forKey: Key.showHTMLBrowserPopupInEditor) }
    }
    @Published var htmlPreviewLiveReloadEnabled: Bool {
        didSet { defaults.set(htmlPreviewLiveReloadEnabled, forKey: Key.htmlPreviewLiveReloadEnabled) }
    }
    @Published var editorAutoClosePairs: Bool {
        didSet { defaults.set(editorAutoClosePairs, forKey: Key.editorAutoClosePairs) }
    }
    @Published var editorAutoRenameHTMLTags: Bool {
        didSet { defaults.set(editorAutoRenameHTMLTags, forKey: Key.editorAutoRenameHTMLTags) }
    }
    @Published var editorShowColorSwatchesInGutter: Bool {
        didSet { defaults.set(editorShowColorSwatchesInGutter, forKey: Key.editorShowColorSwatchesInGutter) }
    }
    @Published var languageIntelligenceMode: LanguageIntelligenceMode {
        didSet { defaults.set(languageIntelligenceMode.rawValue, forKey: Key.languageIntelligenceMode) }
    }
    @Published var autoSave: Bool { didSet { defaults.set(autoSave, forKey: Key.autoSave) } }
    @Published var autoSaveDelay: Double { didSet { defaults.set(autoSaveDelay, forKey: Key.autoSaveDelay) } }
    @Published var terminalConfiguration: TerminalShellConfiguration {
        didSet { saveTerminalConfiguration() }
    }
    @Published private(set) var terminalConfigurationLoadError: String?
    @Published var terminalDisplayConfiguration: TerminalDisplayConfiguration {
        didSet { saveTerminalDisplayConfiguration() }
    }
    @Published private(set) var terminalDisplayConfigurationLoadError: String?
    @Published var hiddenDirectoryNames: [String] {
        didSet {
            defaults.set(hiddenDirectoryNames, forKey: Key.hiddenDirectories)
            notifyFileVisibilityRulesObservers()
        }
    }
    @Published var hiddenFilePatterns: [String] {
        didSet {
            defaults.set(hiddenFilePatterns, forKey: Key.hiddenFilePatterns)
            notifyFileVisibilityRulesObservers()
        }
    }
    let gitExecutionPreferences = GitExecutionPreferences()
    @Published var gitExecutable: String {
        didSet { defaults.set(gitExecutable, forKey: Key.gitExecutable); updateGitExecutionPreferences() }
    }
    @Published var gitUseCredentialHelper: Bool {
        didSet { defaults.set(gitUseCredentialHelper, forKey: Key.gitUseCredentialHelper); updateGitExecutionPreferences() }
    }
    private func updateGitExecutionPreferences() {
        var options = GitExecutionOptions()
        options.executable = gitExecutable.isEmpty ? nil : gitExecutable
        options.useCredentialHelper = gitUseCredentialHelper
        options.fetchDefaults = gitFetchOptions
        gitExecutionPreferences.update(options)
    }
    @Published var gitFetchOptions: GitFetchOptions {
        didSet {
            if let data = try? JSONEncoder().encode(gitFetchOptions) { defaults.set(data, forKey: Key.gitFetchOptions) }
            updateGitExecutionPreferences()
        }
    }
    @Published var gitSaveChangesPolicy: GitSaveChangesPolicy {
        didSet { defaults.set(gitSaveChangesPolicy.rawValue, forKey: Key.gitSaveChangesPolicy) }
    }
    @Published var projectOpenBehavior: ProjectOpenBehavior {
        didSet { defaults.set(projectOpenBehavior.rawValue, forKey: Key.projectOpenBehavior) }
    }
    @Published var commitMessageAI: CommitMessageAISettings {
        didSet { saveCommitMessageAI() }
    }
    @Published var aiAgent: AIAgentSettings {
        didSet { saveAIAgentSettings() }
    }
    @Published private(set) var keyboardShortcutOverrides: [String: [KeyboardShortcutBinding]]
    @Published private(set) var customLogDirectory: URL?
    @Published private(set) var workbenchBackground: WorkbenchBackgroundConfiguration
    @Published var workbenchBackgroundOpacity: Double {
        didSet {
            let normalizedOpacity = min(max(workbenchBackgroundOpacity, 0.05), 1)
            if workbenchBackgroundOpacity != normalizedOpacity {
                workbenchBackgroundOpacity = normalizedOpacity
                return
            }
            workbenchBackground.opacity = workbenchBackgroundOpacity
            saveWorkbenchBackgroundConfiguration()
        }
    }

    private var fileVisibilityRulesObservers: [UUID: () -> Void] = [:]
    private var logDirectoryObservers: [UUID: (URL) -> Void] = [:]
    private let workbenchBackgroundSourceDidChange = PassthroughSubject<Void, Never>()

    init(
        store: any KeyValueStore,
        logDirectoryProvider: any LogDirectoryProviding,
        terminalFontCatalog: (any TerminalFontCatalogProviding)? = nil
    ) {
        self.defaults = store
        self.logDirectoryProvider = logDirectoryProvider
        self.terminalFontCatalog = terminalFontCatalog
        colorTheme = AppColorTheme(
            rawValue: defaults.string(forKey: Key.colorTheme) ?? ""
        ) ?? .macidea
        themePreference = AppThemePreference(
            rawValue: defaults.string(forKey: Key.themePreference) ?? ""
        ) ?? .dark
        syncThemeWithOS = defaults.object(forKey: Key.syncThemeWithOS) as? Bool ?? false
        preferredLightUITheme = AppColorTheme(
            rawValue: defaults.string(forKey: Key.preferredLightUITheme) ?? ""
        ) ?? .islandsLight
        preferredDarkUITheme = AppColorTheme(
            rawValue: defaults.string(forKey: Key.preferredDarkUITheme) ?? ""
        ) ?? .islandsDark
        editorColorSchemeID = defaults.string(forKey: Key.editorColorSchemeID)
            ?? EditorColorSchemeRegistry.followUIThemeID
        if let data = defaults.data(forKey: Key.importedEditorColorSchemes),
           let decoded = try? JSONDecoder().decode([EditorColorScheme].self, from: data) {
            importedEditorColorSchemes = decoded
        } else {
            importedEditorColorSchemes = []
        }
        workbenchLayoutPreset = WorkbenchLayoutPreset(
            rawValue: defaults.string(forKey: Key.workbenchLayoutPreset) ?? ""
        ) ?? .aiCodingRightTerminal
        compactModeEnabled = defaults.object(forKey: Key.compactModeEnabled) as? Bool ?? false
        fileColorsEnabled = defaults.object(forKey: Key.fileColorsEnabled) as? Bool ?? true
        if let data = defaults.data(forKey: Key.fileColorRules),
           let decoded = try? JSONDecoder().decode([FileColorRule].self, from: data) {
            fileColorRules = decoded
        } else {
            fileColorRules = []
        }
        let savedLanguageRaw = defaults.string(forKey: Key.language) ?? AppLanguage.english.rawValue
        let normalizedLanguageID = savedLanguageRaw.isEmpty ? AppLanguage.english.rawValue : savedLanguageRaw
        language = AppLanguage(rawValue: normalizedLanguageID) ?? .english
        selectedLanguageID = normalizedLanguageID
        hasDismissedChinesePackPrompt = defaults.object(forKey: Key.dismissedChinesePackPrompt) as? Bool ?? false
        MacIDEALocalizationRuntime.shared.restorePersistedLocale(normalizedLanguageID)
        editorFontSize = defaults.object(forKey: Key.editorFontSize) as? Double ?? 13
        let rawFontFamily = defaults.string(forKey: Key.editorFontFamily)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        editorFontFamily = (rawFontFamily?.isEmpty ?? true) ? nil : rawFontFamily
        let savedLineHeight = defaults.object(forKey: Key.editorLineHeightMultiple) as? Double ?? 1.2
        editorLineHeightMultiple = min(max((savedLineHeight * 10).rounded() / 10, 1.0), 2.0)
        editorFontLigatures = defaults.object(forKey: Key.editorFontLigatures) as? Bool ?? false
        markdownPreviewWidth = MarkdownPreviewWidthPreference(
            mode: store.string(forKey: Key.markdownPreviewWidthMode).flatMap(MarkdownPreviewWidthMode.init(rawValue:)) ?? .wide
        ) { store.set($0.rawValue, forKey: Key.markdownPreviewWidthMode) }
        editorSoftWrapEnabled = defaults.object(forKey: Key.editorSoftWrap) as? Bool ?? false
        editorShowLineNumbers = defaults.object(forKey: Key.editorShowLineNumbers) as? Bool ?? true
        editorShowGutterIcons = defaults.object(forKey: Key.editorShowGutterIcons) as? Bool ?? true
        editorShowIndentGuides = defaults.object(forKey: Key.editorShowIndentGuides) as? Bool ?? true
        editorHighlightCurrentLine = defaults.object(forKey: Key.editorHighlightCurrentLine) as? Bool ?? true
        editorShowRightMargin = defaults.object(forKey: Key.editorShowRightMargin) as? Bool ?? false
        editorRightMarginColumn = min(max(defaults.object(forKey: Key.editorRightMarginColumn) as? Int ?? 120, 60), 200)
        editorWhitespaceVisibility = EditorWhitespaceVisibility(
            rawValue: defaults.string(forKey: Key.editorWhitespaceVisibility) ?? ""
        ) ?? .none
        editorShowFoldingOutline = defaults.object(forKey: Key.editorShowFoldingOutline) as? Bool ?? true
        editorFoldImportsByDefault = defaults.object(forKey: Key.editorFoldImportsByDefault) as? Bool ?? true
        editorFoldCommentsByDefault = defaults.object(forKey: Key.editorFoldCommentsByDefault) as? Bool ?? false
        editorFoldMethodsByDefault = defaults.object(forKey: Key.editorFoldMethodsByDefault) as? Bool ?? false
        editorAutoPopupCompletion = defaults.object(forKey: Key.editorAutoPopupCompletion) as? Bool ?? true
        editorAutoPopupCompletionDelayMs = min(max(defaults.object(forKey: Key.editorAutoPopupCompletionDelayMs) as? Int ?? 85, 0), 500)
        editorCompletionCaseSensitivity = EditorCompletionCaseSensitivity(
            rawValue: defaults.string(forKey: Key.editorCompletionCaseSensitivity) ?? ""
        ) ?? .none
        editorAutoShowParameterInfo = defaults.object(forKey: Key.editorAutoShowParameterInfo) as? Bool ?? true
        editorShowQuickDocOnHover = defaults.object(forKey: Key.editorShowQuickDocOnHover) as? Bool ?? true
        editorQuickDocHoverDelayMs = min(max(defaults.object(forKey: Key.editorQuickDocHoverDelayMs) as? Int ?? 450, 150), 1500)
        editorUseTabCharacter = defaults.object(forKey: Key.editorUseTabCharacter) as? Bool ?? false
        editorSmartEnterIndent = defaults.object(forKey: Key.editorSmartEnterIndent) as? Bool ?? true
        editorStripTrailingSpacesOnSave = EditorStripTrailingSpacesMode(
            rawValue: defaults.string(forKey: Key.editorStripTrailingSpacesOnSave) ?? ""
        ) ?? .none
        editorEnsureFinalNewlineOnSave = defaults.object(forKey: Key.editorEnsureFinalNewlineOnSave) as? Bool ?? false
        editorDefaultLineSeparator = EditorLineSeparator(
            rawValue: defaults.string(forKey: Key.editorDefaultLineSeparator) ?? ""
        ) ?? .lf
        editorDefaultEncoding = EditorFileEncoding(
            rawValue: defaults.string(forKey: Key.editorDefaultEncoding) ?? ""
        ) ?? .utf8
        editorUTF8BOMPolicy = EditorUTF8BOMPolicy(
            rawValue: defaults.string(forKey: Key.editorUTF8BOMPolicy) ?? ""
        ) ?? .noBOM
        if let data = defaults.data(forKey: Key.customFileTypeAssociations),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            customFileTypeAssociations = decoded
        } else {
            customFileTypeAssociations = [:]
        }
        if let data = defaults.data(forKey: Key.workbenchChromeVisibility),
           let decoded = try? JSONDecoder().decode(WorkbenchChromeVisibility.self, from: data) {
            workbenchChromeVisibility = decoded
        } else {
            workbenchChromeVisibility = .defaults
        }
        notificationsShowPopups = defaults.object(forKey: Key.notificationsShowPopups) as? Bool ?? true
        notificationsMinimumPopupSeverity = NotificationPopupSeverity(
            rawValue: defaults.string(forKey: Key.notificationsMinimumPopupSeverity) ?? ""
        ) ?? .all
        notificationsDurationScale = NotificationDurationScale(
            rawValue: defaults.string(forKey: Key.notificationsDurationScale) ?? ""
        ) ?? .standard
        projectTreeRowHeight = defaults.object(forKey: Key.projectTreeRowHeight) as? Double ?? 24
        tabWidth = defaults.object(forKey: Key.tabWidth) as? Int ?? 4
        editorTabLayoutMode = EditorTabLayoutMode(
            rawValue: defaults.string(forKey: Key.editorTabLayoutMode) ?? ""
        ) ?? .singleLine
        showCodeVision = defaults.object(forKey: Key.showCodeVision) as? Bool ?? true
        showInlayHints = defaults.object(forKey: Key.showInlayHints) as? Bool ?? true
        formatOnSave = defaults.object(forKey: Key.formatOnSave) as? Bool ?? false
        showHTMLBrowserPopupInEditor = defaults.object(forKey: Key.showHTMLBrowserPopupInEditor) as? Bool ?? true
        htmlPreviewLiveReloadEnabled = defaults.object(forKey: Key.htmlPreviewLiveReloadEnabled) as? Bool ?? true
        editorAutoClosePairs = defaults.object(forKey: Key.editorAutoClosePairs) as? Bool ?? true
        editorAutoRenameHTMLTags = defaults.object(forKey: Key.editorAutoRenameHTMLTags) as? Bool ?? true
        editorShowColorSwatchesInGutter = defaults.object(forKey: Key.editorShowColorSwatchesInGutter) as? Bool ?? true
        languageIntelligenceMode = LanguageIntelligenceMode(
            rawValue: defaults.string(forKey: Key.languageIntelligenceMode) ?? ""
        ) ?? .lightweight
        autoSave = defaults.object(forKey: Key.autoSave) as? Bool ?? true
        autoSaveDelay = defaults.object(forKey: Key.autoSaveDelay) as? Double ?? 1.5
        let terminal = Self.loadTerminalConfiguration(from: defaults)
        terminalConfiguration = terminal.configuration
        terminalConfigurationLoadError = terminal.error
        let display = Self.loadTerminalDisplayConfiguration(from: defaults)
        terminalDisplayConfiguration = display.configuration
        terminalDisplayConfigurationLoadError = display.error
        hiddenDirectoryNames = defaults.stringArray(forKey: Key.hiddenDirectories)
            ?? FileVisibilityRules.default.hiddenDirectoryNames
        hiddenFilePatterns = defaults.stringArray(forKey: Key.hiddenFilePatterns)
            ?? FileVisibilityRules.default.hiddenFilePatterns
        gitExecutable = defaults.string(forKey: Key.gitExecutable) ?? ""
        gitUseCredentialHelper = defaults.object(forKey: Key.gitUseCredentialHelper) as? Bool ?? true
        var savedFetchOptions = defaults.data(forKey: Key.gitFetchOptions)
            .flatMap { try? JSONDecoder().decode(GitFetchOptions.self, from: $0) } ?? GitFetchOptions()
        savedFetchOptions.remote = nil
        gitFetchOptions = savedFetchOptions
        gitSaveChangesPolicy = GitSaveChangesPolicy(
            rawValue: defaults.string(forKey: Key.gitSaveChangesPolicy) ?? ""
        ) ?? .stash
        projectOpenBehavior = ProjectOpenBehavior(
            rawValue: defaults.string(forKey: Key.projectOpenBehavior) ?? ""
        ) ?? .thisWindow
        keyboardShortcutOverrides = Self.loadKeyboardShortcutOverrides(from: defaults)
        customLogDirectory = defaults.string(forKey: Key.customLogDirectory).flatMap { path in
            guard !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        let backgroundConfiguration = Self.loadWorkbenchBackgroundConfiguration(from: defaults)
        workbenchBackground = backgroundConfiguration
        workbenchBackgroundOpacity = backgroundConfiguration.opacity
        if let data = defaults.data(forKey: Key.commitMessageAI),
           let saved = try? JSONDecoder().decode(CommitMessageAISettings.self, from: data) {
            commitMessageAI = saved
        } else {
            commitMessageAI = .default
        }
        if let data = defaults.data(forKey: Key.aiAgent),
           let saved = try? JSONDecoder().decode(AIAgentSettings.self, from: data) {
            aiAgent = saved
        } else {
            aiAgent = .default
        }
        syncThemeRuntime(postNotification: false)
        syncEncodingRuntime()
        LanguageSyntaxProfileRegistry.shared.setCustomFileAssociations(customFileTypeAssociations)
        updateGitExecutionPreferences()
        localizationObserver = NotificationCenter.default.addObserver(
            forName: MacIDEALocalizationRuntime.didChangeNotification,
            object: MacIDEALocalizationRuntime.shared,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let runtimeLocale = MacIDEALocalizationRuntime.shared.activeLocaleID
                if self.selectedLanguageID != runtimeLocale,
                   !MacIDEALocalizationRuntime.shared.hasPack(for: self.selectedLanguageID) {
                    self.selectedLanguageID = runtimeLocale
                }
            }
        }
    }

    deinit {
        if let localizationObserver {
            NotificationCenter.default.removeObserver(localizationObserver)
        }
    }

    var terminalShell: TerminalShell {
        get { terminalConfiguration.shell }
        set { terminalConfiguration.shell = newValue }
    }

    var terminalShellPath: String? { terminalConfiguration.specifiedShellPath }

    func loadTerminalFontsIfNeeded() {
        guard !terminalFontsLoaded else { return }
        refreshTerminalFonts()
    }

    func refreshTerminalFonts() {
        let fonts = terminalFontCatalog?.availableFonts() ?? []
        terminalFontsLoaded = true
        terminalFonts = fonts
    }

    var terminalFontAvailabilityDiagnostic: String? {
        guard terminalFontsLoaded, terminalFontCatalog != nil,
              terminalDisplayConfiguration.validationMessage == nil else { return nil }
        let available = Set(terminalFonts.map(\.id))
        let requested = (terminalDisplayConfiguration.fontName.map { [$0] } ?? [])
            + terminalDisplayConfiguration.fallbackFontNames
        guard requested.contains(where: { !available.contains($0) }) else { return nil }
        return "Terminal font settings were not applied because a font is unavailable. Choose installed fonts and retry."
    }

    private func saveTerminalDisplayConfiguration() {
        if let error = terminalDisplayConfiguration.validationMessage {
            terminalDisplayConfigurationLoadError = error
            return
        }
        do {
            let data = try JSONEncoder().encode(TerminalDisplayConfigurationPayload(version: 1, configuration: terminalDisplayConfiguration))
            defaults.set(data, forKey: Key.terminalDisplayConfiguration)
            terminalDisplayConfigurationLoadError = nil
        } catch {
            terminalDisplayConfigurationLoadError = "Terminal display settings could not be saved."
        }
    }

    private static func loadTerminalDisplayConfiguration(from store: any KeyValueStore) -> (configuration: TerminalDisplayConfiguration, error: String?) {
        guard let stored = store.object(forKey: Key.terminalDisplayConfiguration) else { return (.init(), nil) }
        guard let data = stored as? Data,
              let payload = try? JSONDecoder().decode(TerminalDisplayConfigurationPayload.self, from: data),
              payload.version == 1, payload.configuration.validationMessage == nil else {
            // Keep unreadable settings for recovery. Default display settings
            // still allow new and existing shells to run.
            return (.init(), "Terminal display settings could not be read. Default fonts are in use; edit the settings or restore defaults.")
        }
        return (payload.configuration, nil)
    }

    private func saveTerminalConfiguration() {
        do {
            let data = try JSONEncoder().encode(TerminalConfigurationPayload(version: 1, configuration: terminalConfiguration))
            defaults.set(data, forKey: Key.terminalConfiguration)
            defaults.set(terminalConfiguration.shell.rawValue, forKey: Key.terminalShell)
            terminalConfigurationLoadError = nil
        } catch {
            terminalConfigurationLoadError = "Terminal settings could not be saved."
        }
    }

    private static func loadTerminalConfiguration(from store: any KeyValueStore) -> (configuration: TerminalShellConfiguration, error: String?) {
        var legacy = TerminalShellConfiguration()
        legacy.shell = TerminalShellSelection(rawValue: store.string(forKey: Key.terminalShell) ?? "") ?? .system
        guard let stored = store.object(forKey: Key.terminalConfiguration) else { return (legacy, nil) }
        guard let data = stored as? Data,
              let payload = try? JSONDecoder().decode(TerminalConfigurationPayload.self, from: data),
              payload.version == 1 else {
            // Preserve unreadable/future data. Only a deliberate edit or reset
            // replaces it; new launches remain blocked while this is shown.
            return (legacy, "Terminal settings could not be read. Edit them or restore defaults before opening a new terminal.")
        }
        return (payload.configuration, nil)
    }

    var defaultLogDirectory: URL {
        logDirectoryProvider.defaultLogDirectory
    }

    var logDirectory: URL { customLogDirectory ?? defaultLogDirectory }

    func setCustomLogDirectory(_ url: URL?) {
        customLogDirectory = url?.standardizedFileURL
        defaults.set(customLogDirectory?.path, forKey: Key.customLogDirectory)
        for observer in logDirectoryObservers.values {
            observer(logDirectory)
        }
    }

    var hasConfiguredWorkbenchBackground: Bool {
        workbenchBackground.source.isCustom || workbenchBackgroundPreset != nil
    }

    var workbenchBackgroundPreset: WorkbenchBackgroundPreset? {
        guard let slot = workbenchBackground.source.bundledSlot else {
            return nil
        }
        return WorkbenchBackgroundPreset(bundledSlot: slot)
    }

    func setWorkbenchBackgroundCustomImage() {
        updateWorkbenchBackground(.custom(opacity: workbenchBackgroundOpacity))
    }

    func setWorkbenchBackgroundPreset(_ preset: WorkbenchBackgroundPreset) {
        updateWorkbenchBackground(.bundled(slot: preset.bundledImageSlot, opacity: workbenchBackgroundOpacity))
    }

    func clearWorkbenchBackground() {
        updateWorkbenchBackground(.none(opacity: workbenchBackgroundOpacity))
    }

    var workbenchBackgroundSourceChanges: AnyPublisher<Void, Never> {
        workbenchBackgroundSourceDidChange.eraseToAnyPublisher()
    }

    @discardableResult
    func addLogDirectoryObserver(_ observer: @escaping (URL) -> Void) -> UUID {
        let id = UUID()
        logDirectoryObservers[id] = observer
        return id
    }

    var fileVisibilityRules: FileVisibilityRules {
        FileVisibilityRules(
            hiddenDirectoryNames: hiddenDirectoryNames,
            hiddenFilePatterns: hiddenFilePatterns
        )
    }

    @discardableResult
    func addFileVisibilityRulesObserver(_ observer: @escaping () -> Void) -> UUID {
        let id = UUID()
        fileVisibilityRulesObservers[id] = observer
        return id
    }

    func removeFileVisibilityRulesObserver(_ id: UUID) {
        fileVisibilityRulesObservers[id] = nil
    }

    private func notifyFileVisibilityRulesObservers() {
        for observer in fileVisibilityRulesObservers.values {
            observer()
        }
    }

    func restoreDefaults() {
        syncThemeWithOS = false
        preferredLightUITheme = .islandsLight
        preferredDarkUITheme = .islandsDark
        colorTheme = .macidea
        themePreference = .dark
        editorColorSchemeID = EditorColorSchemeRegistry.followUIThemeID
        workbenchLayoutPreset = .aiCodingRightTerminal
        compactModeEnabled = false
        fileColorsEnabled = true
        fileColorRules = []
        language = .english
        editorFontSize = 13
        editorFontFamily = nil
        editorLineHeightMultiple = 1.2
        editorFontLigatures = false
        markdownPreviewWidthMode = .wide
        editorSoftWrapEnabled = false
        editorShowLineNumbers = true
        editorShowGutterIcons = true
        editorShowIndentGuides = true
        editorHighlightCurrentLine = true
        editorShowRightMargin = false
        editorRightMarginColumn = 120
        editorWhitespaceVisibility = .none
        editorShowFoldingOutline = true
        editorFoldImportsByDefault = true
        editorFoldCommentsByDefault = false
        editorFoldMethodsByDefault = false
        editorAutoPopupCompletion = true
        editorAutoPopupCompletionDelayMs = 85
        editorCompletionCaseSensitivity = .none
        editorAutoShowParameterInfo = true
        editorShowQuickDocOnHover = true
        editorQuickDocHoverDelayMs = 450
        editorUseTabCharacter = false
        editorSmartEnterIndent = true
        editorStripTrailingSpacesOnSave = .none
        editorEnsureFinalNewlineOnSave = false
        editorDefaultLineSeparator = .lf
        editorDefaultEncoding = .utf8
        editorUTF8BOMPolicy = .noBOM
        customFileTypeAssociations = [:]
        workbenchChromeVisibility = .defaults
        notificationsShowPopups = true
        notificationsMinimumPopupSeverity = .all
        notificationsDurationScale = .standard
        projectTreeRowHeight = 24
        tabWidth = 4
        editorTabLayoutMode = .singleLine
        showCodeVision = true
        showInlayHints = true
        formatOnSave = false
        showHTMLBrowserPopupInEditor = true
        htmlPreviewLiveReloadEnabled = true
        editorAutoClosePairs = true
        editorAutoRenameHTMLTags = true
        editorShowColorSwatchesInGutter = true
        languageIntelligenceMode = .lightweight
        autoSave = true
        autoSaveDelay = 1.5
        terminalConfiguration = TerminalShellConfiguration()
        terminalDisplayConfiguration = TerminalDisplayConfiguration()
        hiddenDirectoryNames = FileVisibilityRules.default.hiddenDirectoryNames
        hiddenFilePatterns = FileVisibilityRules.default.hiddenFilePatterns
        gitFetchOptions = GitFetchOptions()
        gitExecutable = ""
        gitUseCredentialHelper = true
        gitSaveChangesPolicy = .stash
        projectOpenBehavior = .thisWindow
        commitMessageAI = .default
        aiAgent = .default
        setCustomLogDirectory(nil)
        clearWorkbenchBackground()
        workbenchBackgroundOpacity = 0.22
        setKeyboardShortcutOverrides([:])
    }

    var availableEditorColorSchemeOptions: [EditorColorSchemeOption] {
        EditorColorSchemeRegistry.options(including: importedEditorColorSchemes)
    }

    var activeEditorColorSchemeTitle: String {
        availableEditorColorSchemeOptions.first(where: { $0.id == editorColorSchemeID })?.title
            ?? "Follow UI Theme"
    }

    /// Selects a UI theme from user-facing controls and aligns appearance polarity
    /// for fixed-polarity presets (for example, choosing `Islands Light` switches to Light).
    func selectUITheme(_ theme: AppColorTheme) {
        if syncThemeWithOS {
            syncThemeWithOS = false
        }
        colorTheme = theme
        if let polarity = theme.preferredPolarity {
            themePreference = polarity
        }
    }

    @discardableResult
    func importEditorColorScheme(from url: URL) throws -> EditorColorScheme {
        let imported = try JetBrainsThemeImporter.importScheme(from: url)
        var updated = importedEditorColorSchemes
        updated.removeAll { $0.id == imported.id }
        updated.append(imported)
        importedEditorColorSchemes = updated
        editorColorSchemeID = imported.id
        return imported
    }

    func removeImportedEditorColorScheme(id: String) {
        importedEditorColorSchemes.removeAll { $0.id == id }
        if editorColorSchemeID == id {
            editorColorSchemeID = EditorColorSchemeRegistry.followUIThemeID
        }
    }

    func resolvedEditorColorScheme(isDark: Bool) -> EditorColorScheme {
        let effectiveTheme = AppThemeRuntime.shared.resolvedUITheme(isDark: isDark)
        return EditorColorSchemeRegistry.resolve(
            schemeID: editorColorSchemeID,
            uiTheme: effectiveTheme,
            isDark: isDark,
            imported: importedEditorColorSchemes
        )
    }

    func setFileColor(forRelativePath path: String, tint: FileColorTint?) {
        let normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalized.isEmpty else { return }
        var updated = fileColorRules
        updated.removeAll { $0.pattern == normalized }
        if let tint {
            updated.append(FileColorRule(pattern: normalized, tint: tint))
        }
        fileColorRules = updated
    }

    func applyRecommendedFileColorPresets() {
        var updated = fileColorRules
        for preset in FileColorRule.recommendedPresets {
            if !updated.contains(where: { $0.pattern == preset.pattern }) {
                updated.append(preset)
            }
        }
        fileColorsEnabled = true
        fileColorRules = updated
    }

    private func syncThemeRuntime(postNotification: Bool = true) {
        let nextRevision = AppThemeRuntime.shared.update(
            theme: colorTheme,
            syncWithOS: syncThemeWithOS,
            preferredLightTheme: preferredLightUITheme,
            preferredDarkTheme: preferredDarkUITheme,
            editorColorSchemeID: editorColorSchemeID,
            importedSchemes: importedEditorColorSchemes,
            compactModeEnabled: compactModeEnabled,
            editorFontFamily: editorFontFamily,
            editorLineHeightMultiple: editorLineHeightMultiple,
            editorFontLigatures: editorFontLigatures,
            postNotification: postNotification
        )
        themeRevision = nextRevision
    }

    private func syncEncodingRuntime() {
        EditorEncodingRuntime.shared.update(
            defaultEncoding: editorDefaultEncoding,
            utf8BOMPolicy: editorUTF8BOMPolicy,
            defaultLineSeparator: editorDefaultLineSeparator
        )
    }

    func restoreToolbarDefaults() {
        workbenchChromeVisibility = .defaults
    }

    func setKeyboardShortcutOverrides(_ value: [String: [KeyboardShortcutBinding]]) {
        keyboardShortcutOverrides = value
        saveKeyboardShortcutOverrides()
    }

    var activeCommitMessageProvider: AIProviderProfile? {
        commitMessageAI.activeProvider
    }

    func updateActiveCommitMessageProvider(_ update: (inout AIProviderProfile) -> Void) {
        var value = commitMessageAI
        value.updateActiveProvider(update)
        commitMessageAI = value
    }

    func selectCommitMessageProvider(_ id: UUID?) {
        var value = commitMessageAI
        value.selectProvider(id)
        commitMessageAI = value
    }

    func addCommitMessageProvider() {
        var value = commitMessageAI
        _ = value.addProvider()
        value.codexImportCompleted = true
        commitMessageAI = value
    }

    func removeActiveCommitMessageProvider() {
        var value = commitMessageAI
        value.removeActiveProvider()
        commitMessageAI = value
    }

    @discardableResult
    func importAIConfiguration(
        _ snapshot: AIConfigurationSnapshot
    ) -> AIProviderProfile {
        let importedKeyIdentifier = "macidea.\(snapshot.source.rawValue).imported.apiKey"
        let credentialSource = snapshot.source.credentialSource
        let existing = commitMessageAI.providers.first {
            $0.apiKeyIdentifier == importedKeyIdentifier || $0.credentialSource == credentialSource
        }
        let provider = AIProviderProfile(
            id: existing?.id ?? UUID(),
            name: snapshot.providerName.isEmpty
                ? "\(snapshot.source.title) (imported)"
                : "\(snapshot.source.title) · \(snapshot.providerName)",
            endpoint: snapshot.endpoint,
            model: snapshot.model,
            apiProtocol: snapshot.apiProtocol,
            authentication: snapshot.authentication,
            allowsInsecureHTTP: existing?.allowsInsecureHTTP ?? false,
            apiKeyIdentifier: importedKeyIdentifier,
            requiresAPIKey: snapshot.requiresAPIKey,
            credentialSource: credentialSource
        )

        var value = commitMessageAI
        value.providers.removeAll {
            $0.apiKeyIdentifier == importedKeyIdentifier || $0.credentialSource == credentialSource
        }
        value.providers.insert(provider, at: 0)
        value.activeProviderID = provider.id
        value.codexImportCompleted = true

        // Codex's reasoning setting is useful as a source hint, but commit
        // messages default to low effort because this is a latency-sensitive
        // one-shot task. Users can select any supported effort in Settings.
        if let importedEffort = snapshot.reasoningEffort,
           importedEffort != .max,
           value.reasoningEffort == .low {
            value.reasoningEffort = importedEffort
        }
        commitMessageAI = value
        return provider
    }

    @discardableResult
    func importCodexConfiguration(
        _ snapshot: CodexConfigurationSnapshot
    ) -> AIProviderProfile {
        importAIConfiguration(snapshot)
    }

    private func saveCommitMessageAI() {
        guard let data = try? JSONEncoder().encode(commitMessageAI) else { return }
        defaults.set(data, forKey: Key.commitMessageAI)
    }

    private func saveAIAgentSettings() {
        guard let data = try? JSONEncoder().encode(aiAgent) else { return }
        defaults.set(data, forKey: Key.aiAgent)
    }

    private func saveKeyboardShortcutOverrides() {
        let payload = KeyboardShortcutOverridesPayload(
            version: KeyboardShortcutOverridesPayload.currentVersion,
            commands: keyboardShortcutOverrides
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        defaults.set(data, forKey: Key.keyboardShortcutOverrides)
    }

    private static func loadKeyboardShortcutOverrides(
        from defaults: any KeyValueStore
    ) -> [String: [KeyboardShortcutBinding]] {
        guard let data = defaults.data(forKey: Key.keyboardShortcutOverrides),
              let payload = try? JSONDecoder().decode(KeyboardShortcutOverridesPayload.self, from: data),
              payload.version == KeyboardShortcutOverridesPayload.currentVersion else {
            return [:]
        }

        let knownCommandIDs = Set(MacIDEACommandCatalog.commands.map(\.id))
        return payload.commands.filter { commandID, bindings in
            knownCommandIDs.contains(commandID)
                && bindings.allSatisfy(\.isAssignable)
                && Set(bindings).count == bindings.count
        }
    }

    private func saveWorkbenchBackgroundConfiguration() {
        guard let data = try? JSONEncoder().encode(workbenchBackground.normalized) else { return }
        defaults.set(data, forKey: Key.workbenchBackground)
    }

    private func updateWorkbenchBackground(_ configuration: WorkbenchBackgroundConfiguration) {
        let sourceChanged = workbenchBackground.source != configuration.source
        workbenchBackground = configuration
        saveWorkbenchBackgroundConfiguration()
        if sourceChanged { workbenchBackgroundSourceDidChange.send() }
    }

    private static func loadWorkbenchBackgroundConfiguration(
        from defaults: any KeyValueStore
    ) -> WorkbenchBackgroundConfiguration {
        if let data = defaults.data(forKey: Key.workbenchBackground),
           let configuration = try? JSONDecoder().decode(WorkbenchBackgroundConfiguration.self, from: data) {
            return configuration.normalized
        }
        return .none()
    }
}

struct WorkbenchBackgroundConfiguration: Codable, Equatable {
    static let version = 1

    var version: Int
    var source: WorkbenchBackgroundSource
    var opacity: Double

    static func none(opacity: Double = 0.22) -> Self {
        Self(version: version, source: .none, opacity: opacity)
    }

    static func bundled(slot: String, opacity: Double) -> Self {
        Self(version: version, source: .bundled(bundledSlot: slot), opacity: opacity)
    }

    static func custom(opacity: Double) -> Self {
        Self(version: version, source: .custom, opacity: opacity)
    }

    var normalized: Self {
        let normalizedOpacity = min(max(opacity, 0.05), 1)
        guard version == Self.version else { return .none(opacity: normalizedOpacity) }
        switch source {
        case .none, .custom:
            return Self(version: Self.version, source: source, opacity: normalizedOpacity)
        case let .bundled(bundledSlot) where WorkbenchBackgroundPreset.validBundledSlots.contains(bundledSlot):
            return Self(version: Self.version, source: source, opacity: normalizedOpacity)
        case .bundled:
            return .none(opacity: normalizedOpacity)
        }
    }
}

enum WorkbenchBackgroundSource: Codable, Equatable {
    case none
    case bundled(bundledSlot: String)
    case custom

    private enum CodingKeys: String, CodingKey { case kind, bundledSlot }
    private enum Kind: String, Codable { case none, bundled, custom }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .none:
            self = .none
        case .custom:
            self = .custom
        case .bundled:
            self = .bundled(bundledSlot: try container.decode(String.self, forKey: .bundledSlot))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode(Kind.none, forKey: .kind)
        case .custom:
            try container.encode(Kind.custom, forKey: .kind)
        case let .bundled(bundledSlot):
            try container.encode(Kind.bundled, forKey: .kind)
            try container.encode(bundledSlot, forKey: .bundledSlot)
        }
    }

    var isCustom: Bool {
        switch self {
        case .custom: true
        case .none, .bundled: false
        }
    }

    var bundledSlot: String? {
        guard case let .bundled(slot) = self else { return nil }
        return slot
    }
}

enum WorkbenchBackgroundPreset: String, CaseIterable, Identifiable {
    case builtIn01
    case builtIn02
    case builtIn03
    case builtIn04
    case builtIn05
    case builtIn06
    case builtIn07
    case builtIn08
    case builtIn09
    case builtIn10

    var id: String { rawValue }

    static let validBundledSlots = Set(allCases.map(\.bundledImageSlot))

    init?(bundledSlot: String) {
        self.init(rawValue: "builtIn\(bundledSlot)")
    }

    var title: String {
        switch self {
        case .builtIn01: "01"
        case .builtIn02: "02"
        case .builtIn03: "03"
        case .builtIn04: "04"
        case .builtIn05: "05"
        case .builtIn06: "06"
        case .builtIn07: "07"
        case .builtIn08: "08"
        case .builtIn09: "09"
        case .builtIn10: "10"
        }
    }

    var bundledImageSlot: String {
        switch self {
        case .builtIn01: "01"
        case .builtIn02: "02"
        case .builtIn03: "03"
        case .builtIn04: "04"
        case .builtIn05: "05"
        case .builtIn06: "06"
        case .builtIn07: "07"
        case .builtIn08: "08"
        case .builtIn09: "09"
        case .builtIn10: "10"
        }
    }
}

enum AppColorTheme: String, CaseIterable, Identifiable {
    case macidea
    case islandsDark
    case islandsLight
    case darcula
    case intellijLight
    case highContrast
    case codex
    case linear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .macidea: "MacIDEA"
        case .islandsDark: "Islands Dark"
        case .islandsLight: "Islands Light"
        case .darcula: "Darcula"
        case .intellijLight: "IntelliJ Light"
        case .highContrast: "High Contrast"
        case .codex: "Codex"
        case .linear: "Linear"
        }
    }

    /// Fixed polarity hint applied when chosen interactively from theme pickers.
    /// Adaptive themes (`macidea`, `codex`, `linear`) return `nil`.
    var preferredPolarity: AppThemePreference? {
        switch self {
        case .islandsDark, .darcula, .highContrast: .dark
        case .islandsLight, .intellijLight: .light
        case .macidea, .codex, .linear: nil
        }
    }

    /// Enables JetBrains Islands-style inset rounded panes separated by the window frame.
    var usesIslandsChrome: Bool {
        switch self {
        case .islandsDark, .islandsLight: true
        default: false
        }
    }

    static var lightCapableThemes: [AppColorTheme] {
        [.islandsLight, .intellijLight, .macidea, .codex, .linear]
    }

    static var darkCapableThemes: [AppColorTheme] {
        [.islandsDark, .darcula, .highContrast, .macidea, .codex, .linear]
    }
}

extension Notification.Name {
    static let macideaThemeDidChange = Notification.Name("dev.macidea.themeDidChange")
}

final class AppThemeRuntime: @unchecked Sendable {
    static let shared = AppThemeRuntime()

    private let lock = NSLock()
    private var value: AppColorTheme = .macidea
    private var syncWithOSValue = false
    private var preferredLightValue: AppColorTheme = .islandsLight
    private var preferredDarkValue: AppColorTheme = .islandsDark
    private var schemeIDValue: String = EditorColorSchemeRegistry.followUIThemeID
    private var importedSchemesValue: [EditorColorScheme] = []
    private var compactModeValue = false
    private var editorFontFamilyValue: String?
    private var editorLineHeightMultipleValue: Double = 1.2
    private var editorFontLigaturesValue = false
    private var revisionValue: UInt64 = 0

    private init() {}

    func activate(_ theme: AppColorTheme) {
        _ = update(
            theme: theme,
            syncWithOS: syncWithOS,
            preferredLightTheme: preferredLightTheme,
            preferredDarkTheme: preferredDarkTheme,
            editorColorSchemeID: editorColorSchemeID,
            importedSchemes: importedSchemes,
            compactModeEnabled: compactModeEnabled,
            editorFontFamily: editorFontFamily,
            editorLineHeightMultiple: editorLineHeightMultiple,
            editorFontLigatures: editorFontLigatures,
            postNotification: true
        )
    }

    @discardableResult
    func update(
        theme: AppColorTheme,
        syncWithOS: Bool,
        preferredLightTheme: AppColorTheme,
        preferredDarkTheme: AppColorTheme,
        editorColorSchemeID: String,
        importedSchemes: [EditorColorScheme],
        compactModeEnabled: Bool = false,
        editorFontFamily: String? = nil,
        editorLineHeightMultiple: Double = 1.2,
        editorFontLigatures: Bool = false,
        postNotification: Bool = true
    ) -> UInt64 {
        lock.lock()
        value = theme
        syncWithOSValue = syncWithOS
        preferredLightValue = preferredLightTheme
        preferredDarkValue = preferredDarkTheme
        schemeIDValue = editorColorSchemeID
        importedSchemesValue = importedSchemes
        compactModeValue = compactModeEnabled
        editorFontFamilyValue = editorFontFamily
        editorLineHeightMultipleValue = editorLineHeightMultiple
        editorFontLigaturesValue = editorFontLigatures
        revisionValue &+= 1
        let revision = revisionValue
        lock.unlock()

        if postNotification {
            if Thread.isMainThread {
                NotificationCenter.default.post(name: .macideaThemeDidChange, object: self)
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .macideaThemeDidChange, object: self)
                }
            }
        }
        return revision
    }

    var activeTheme: AppColorTheme {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var syncWithOS: Bool {
        lock.lock()
        defer { lock.unlock() }
        return syncWithOSValue
    }

    var preferredLightTheme: AppColorTheme {
        lock.lock()
        defer { lock.unlock() }
        return preferredLightValue
    }

    var preferredDarkTheme: AppColorTheme {
        lock.lock()
        defer { lock.unlock() }
        return preferredDarkValue
    }

    var editorColorSchemeID: String {
        lock.lock()
        defer { lock.unlock() }
        return schemeIDValue
    }

    var importedSchemes: [EditorColorScheme] {
        lock.lock()
        defer { lock.unlock() }
        return importedSchemesValue
    }

    var compactModeEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return compactModeValue
    }

    var editorFontFamily: String? {
        lock.lock()
        defer { lock.unlock() }
        return editorFontFamilyValue
    }

    var editorLineHeightMultiple: Double {
        lock.lock()
        defer { lock.unlock() }
        return editorLineHeightMultipleValue
    }

    var editorFontLigatures: Bool {
        lock.lock()
        defer { lock.unlock() }
        return editorFontLigaturesValue
    }

    var revision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return revisionValue
    }

    func resolvedUITheme(isDark: Bool) -> AppColorTheme {
        lock.lock()
        defer { lock.unlock() }
        if syncWithOSValue {
            return isDark ? preferredDarkValue : preferredLightValue
        }
        return value
    }

    func resolvedEditorColorScheme(
        isDark: Bool,
        theme: AppColorTheme? = nil,
        schemeID: String? = nil
    ) -> EditorColorScheme {
        lock.lock()
        let effectiveTheme = theme ?? (syncWithOSValue ? (isDark ? preferredDarkValue : preferredLightValue) : value)
        let effectiveSchemeID = schemeID ?? schemeIDValue
        let imported = importedSchemesValue
        lock.unlock()
        return EditorColorSchemeRegistry.resolve(
            schemeID: effectiveSchemeID,
            uiTheme: effectiveTheme,
            isDark: isDark,
            imported: imported
        )
    }
}

enum AppThemePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

enum WorkbenchLayoutPreset: String, CaseIterable, Identifiable {
    case aiCodingRightTerminal
    case classicBottomTerminal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aiCodingRightTerminal: "AI Coding (Right Terminal)"
        case .classicBottomTerminal: "Classic GoLand (Bottom Terminal)"
        }
    }

    var terminalDefaultZone: WorkbenchDockZone {
        switch self {
        case .aiCodingRightTerminal: .rightBottom
        case .classicBottomTerminal: .bottomLeft
        }
    }
}

enum EditorTabLayoutMode: String, CaseIterable, Identifiable {
    case singleLine
    case multipleRows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .singleLine: "Single row"
        case .multipleRows: "Wrap into rows"
        }
    }

}

enum ProjectOpenBehavior: String, CaseIterable, Identifiable {
    case thisWindow
    case newWindow
    case ask

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: "Ask every time"
        case .thisWindow: "Merge into project tabs"
        case .newWindow: "Separate windows"
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    var locale: Locale {
        Locale(identifier: rawValue)
    }
}

typealias TerminalShell = TerminalShellSelection

extension TerminalShellSelection {
    var title: String {
        switch self {
        case .system: "System default"
        case .zsh: "zsh"
        case .bash: "bash"
        case .custom: "Custom program"
        }
    }

    var path: String? {
        switch self {
        case .system: nil
        case .zsh: "/bin/zsh"
        case .bash: "/bin/bash"
        case .custom: nil
        }
    }
}
