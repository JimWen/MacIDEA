import Foundation
import MacIDEACoreContracts
import Testing
@testable import MacIDEA

@Suite(.serialized)
struct SettingsPanelRedesignTests {
    @Test
    func allLegacyAndGoLandAlignedSettingsCategoriesHaveValidHierarchyAndMetadata() {
        // Legacy rawValues must remain unchanged for callers, persistence, and existing tests.
        #expect(SettingsCategory.general.rawValue == "General")
        #expect(SettingsCategory.editor.rawValue == "Editor")
        #expect(SettingsCategory.keymap.rawValue == "Keymap")
        #expect(SettingsCategory.terminal.rawValue == "Terminal")
        #expect(SettingsCategory.lsp.rawValue == "LSP")
        #expect(SettingsCategory.go.rawValue == "Go")
        #expect(SettingsCategory.rust.rawValue == "Rust")
        #expect(SettingsCategory.python.rawValue == "Python")
        #expect(SettingsCategory.ai.rawValue == "AI & Commit")
        #expect(SettingsCategory.git.rawValue == "Git")
        #expect(SettingsCategory.updates.rawValue == "Updates")
        #expect(SettingsCategory.diagnostics.rawValue == "Diagnostics")
        #expect(SettingsCategory.systemSettings.rawValue == "System Settings")
        #expect(SettingsCategory.colorScheme.rawValue == "Color Scheme")
        #expect(SettingsCategory.aiProviders.rawValue == "AI Providers & Commit")

        // GoLand-aligned sub-pages added across Appearance & Behavior, Editor, Plugins, and Tools.
        #expect(SettingsCategory.menusAndToolbars.rawValue == "Menus and Toolbars")
        #expect(SettingsCategory.fileColors.rawValue == "File Colors")
        #expect(SettingsCategory.notifications.rawValue == "Notifications")
        #expect(SettingsCategory.editorAppearance.rawValue == "Editor Appearance")
        #expect(SettingsCategory.editorCodeFolding.rawValue == "Code Folding")
        #expect(SettingsCategory.editorCodeCompletion.rawValue == "Code Completion")
        #expect(SettingsCategory.editorTabs.rawValue == "Editor Tabs")
        #expect(SettingsCategory.editorInlayHints.rawValue == "Inlay Hints")
        #expect(SettingsCategory.editorCodeEditing.rawValue == "Code Editing")
        #expect(SettingsCategory.editorFont.rawValue == "Font")
        #expect(SettingsCategory.editorCodeStyle.rawValue == "Code Style")
        #expect(SettingsCategory.editorFileEncodings.rawValue == "File Encodings")
        #expect(SettingsCategory.editorFileTypes.rawValue == "File Types")
        #expect(SettingsCategory.plugins.rawValue == "Plugins")
        #expect(SettingsCategory.actionsOnSave.rawValue == "Actions on Save")
        #expect(SettingsCategory.allCases.count == 30)

        for category in SettingsCategory.allCases {
            #expect(!category.displayTitle.isEmpty)
            #expect(!category.icon.isEmpty)
            #expect(!category.searchTerms.isEmpty)
            #expect(SettingsCategory.SectionGroup.allCases.contains(category.sectionGroup))
        }

        // Verify GoLand-style group membership and 2-level / 3-level sticky breadcrumbs.
        #expect(SettingsCategory.general.displayTitle == "Appearance")
        #expect(SettingsCategory.general.breadcrumbTrail == ["Appearance & Behavior"])
        #expect(SettingsCategory.menusAndToolbars.breadcrumbTrail == ["Appearance & Behavior"])
        #expect(SettingsCategory.systemSettings.breadcrumbTrail == ["Appearance & Behavior"])
        #expect(SettingsCategory.fileColors.breadcrumbTrail == ["Appearance & Behavior"])
        #expect(SettingsCategory.notifications.breadcrumbTrail == ["Appearance & Behavior"])

        // Top-level leaves match GoLand (Keymap and Plugins).
        #expect(SettingsCategory.keymap.breadcrumbParent == nil)
        #expect(SettingsCategory.keymap.breadcrumbTrail.isEmpty)
        #expect(!SettingsCategory.keymap.sectionGroup.isCollapsibleGroup)
        #expect(SettingsCategory.plugins.breadcrumbParent == nil)
        #expect(SettingsCategory.plugins.breadcrumbTrail.isEmpty)
        #expect(!SettingsCategory.plugins.sectionGroup.isCollapsibleGroup)

        // Editor 3-level hierarchy under General.
        #expect(SettingsCategory.editor.displayTitle == "General")
        #expect(SettingsCategory.editor.breadcrumbTrail == ["Editor"])
        #expect(SettingsCategory.editor.childCategories == [
            .editorAppearance,
            .editorCodeFolding,
            .editorCodeCompletion,
            .editorTabs,
            .editorInlayHints
        ])
        for child in SettingsCategory.editor.childCategories {
            #expect(child.parentCategory == .editor)
            #expect(child.sectionGroup == .editor)
            #expect(child.breadcrumbTrail == ["Editor", "General"])
        }

        #expect(SettingsCategory.editorCodeEditing.breadcrumbTrail == ["Editor"])
        #expect(SettingsCategory.editorFont.breadcrumbTrail == ["Editor"])
        #expect(SettingsCategory.colorScheme.breadcrumbTrail == ["Editor"])
        #expect(SettingsCategory.editorCodeStyle.breadcrumbTrail == ["Editor"])
        #expect(SettingsCategory.editorFileEncodings.breadcrumbTrail == ["Editor"])
        #expect(SettingsCategory.editorFileTypes.breadcrumbTrail == ["Editor"])

        #expect(SettingsCategory.git.breadcrumbTrail == ["Version Control"])
        #expect(SettingsCategory.actionsOnSave.breadcrumbTrail == ["Tools"])
        #expect(SettingsCategory.terminal.breadcrumbTrail == ["Tools"])
        #expect(SettingsCategory.ai.breadcrumbTrail == ["Tools"])
        #expect(SettingsCategory.aiProviders.breadcrumbTrail == ["Tools"])
        #expect(SettingsCategory.lsp.breadcrumbTrail == ["Languages & Frameworks"])
        #expect(SettingsCategory.go.languageProviderID == "go")
        #expect(SettingsCategory.rust.languageProviderID == "rust")
        #expect(SettingsCategory.python.languageProviderID == "python")
        #expect(SettingsCategory.updates.breadcrumbTrail == ["Updates & Diagnostics"])
        #expect(SettingsCategory.diagnostics.breadcrumbTrail == ["Updates & Diagnostics"])

        // New sub-pages are global workbench settings, never project-language-gated.
        let globalCategories: [SettingsCategory] = [
            .menusAndToolbars, .systemSettings, .fileColors, .notifications,
            .editorAppearance, .editorCodeFolding, .editorCodeCompletion,
            .editorTabs, .editorInlayHints, .editorCodeEditing, .editorFont,
            .colorScheme, .editorCodeStyle, .editorFileEncodings, .editorFileTypes,
            .plugins, .actionsOnSave, .aiProviders
        ]
        for category in globalCategories {
            #expect(category.languageProviderID == nil)
        }
    }

    @Test
    func bilingualSearchMatchesExactTargetCategories() {
        let all = SettingsCategory.allCases

        let cases: [(query: String, expected: SettingsCategory)] = [
            ("compact", .general),
            ("紧凑", .general),
            ("Menus and Toolbars", .menusAndToolbars),
            ("菜单和工具栏", .menusAndToolbars),
            ("file colors", .fileColors),
            ("文件颜色", .fileColors),
            ("Do Not Disturb", .notifications),
            ("勿扰模式", .notifications),
            ("line numbers", .editorAppearance),
            ("缩进参考线", .editorAppearance),
            ("Code Folding", .editorCodeFolding),
            ("代码折叠", .editorCodeFolding),
            ("Code Completion", .editorCodeCompletion),
            ("代码补全", .editorCodeCompletion),
            ("Editor Tabs", .editorTabs),
            ("Inlay Hints", .editorInlayHints),
            ("Code Editing", .editorCodeEditing),
            ("代码编辑", .editorCodeEditing),
            ("ligatures", .editorFont),
            ("启用连字", .editorFont),
            ("icls", .colorScheme),
            ("配色方案", .colorScheme),
            ("Code Style", .editorCodeStyle),
            ("代码样式", .editorCodeStyle),
            ("Use tab character", .editorCodeStyle),
            ("File Encodings", .editorFileEncodings),
            ("文件编码", .editorFileEncodings),
            ("GB18030", .editorFileEncodings),
            ("File Types", .editorFileTypes),
            ("文件类型", .editorFileTypes),
            ("Plugins", .plugins),
            ("插件", .plugins),
            ("Actions on Save", .actionsOnSave),
            ("保存时的操作", .actionsOnSave),
            ("iTerm2", .terminal),
            ("Powerline", .terminal),
            ("回滚行数", .terminal),
            ("MCP", .ai),
            ("Ghost Text", .ai),
            ("幽灵补全", .ai),
            ("Antigravity", .ai),
            ("Fetch", .git),
            ("提交身份", .git),
            ("Hidden paths", .systemSettings),
            ("auto-save", .systemSettings),
            ("自动保存", .systemSettings),
            ("PR description", .aiProviders),
            ("soft wrap", .editor),
            ("软换行", .editor),
            ("Precision LSP", .lsp),
            ("gopls", .go),
            ("rust-analyzer", .rust),
            ("basedpyright", .python)
        ]

        for testCase in cases {
            let matches = SettingsCategory.matchingCategories(
                for: testCase.query,
                among: all,
                localeID: "en"
            )
            #expect(
                matches.contains(testCase.expected),
                "Expected query \"\(testCase.query)\" to match \(testCase.expected), got \(matches)"
            )
        }

        // Focused unique-keyword queries narrow directly to the owning page.
        #expect(SettingsCategory.matchingCategories(for: "Menus and Toolbars", among: all) == [.menusAndToolbars])
        #expect(SettingsCategory.matchingCategories(for: "Do Not Disturb", among: all) == [.notifications])
        #expect(SettingsCategory.matchingCategories(for: "Code Folding", among: all) == [.editorCodeFolding])
        #expect(SettingsCategory.matchingCategories(for: "ligatures", among: all) == [.editorFont])
        #expect(SettingsCategory.matchingCategories(for: "GB18030", among: all) == [.editorFileEncodings])
        #expect(SettingsCategory.matchingCategories(for: "Use tab character", among: all) == [.editorCodeStyle])
        #expect(SettingsCategory.matchingCategories(for: "iTerm2", among: all) == [.terminal])
        #expect(SettingsCategory.matchingCategories(for: "icls", among: all) == [.colorScheme])

        // Empty query preserves available category list; unavailable language categories stay excluded.
        let withoutProjectLanguages = all.filter { $0.languageProviderID == nil }
        #expect(SettingsCategory.matchingCategories(for: "   ", among: withoutProjectLanguages) == withoutProjectLanguages)
        #expect(SettingsCategory.matchingCategories(for: "gopls", among: withoutProjectLanguages).isEmpty)
        #expect(SettingsCategory.matchingCategories(for: "zzzxxyy_nonexistent_setting", among: all).isEmpty)
    }

    @Test
    func settingsSelectAndKeymapLocalizationResolveRegisteredLanguagePack() {
        let runtime = MacIDEALocalizationRuntime()
        let testPluginID = "test.settings.redesign.langpack.zh-hans"

        runtime.registerPack(
            pluginID: testPluginID,
            locale: "zh-Hans",
            displayName: "简体中文 (Test)",
            nativeName: "简体中文",
            messages: [
                "UI Theme": "界面主题",
                "Show Project": "显示项目",
                "Appearance & Behavior": "外观与行为",
                "Menus and Toolbars": "菜单和工具栏"
            ]
        )

        runtime.setActiveLocale("zh-Hans")
        #expect(MacIDEASettingsSelect<String>.resolveLocalizedTitle("UI Theme", runtime: runtime) == "界面主题")
        #expect(MacIDEASettingsSelect<String>.resolveLocalizedTitle("Appearance & Behavior", runtime: runtime) == "外观与行为")
        #expect(MacIDEASettingsSelect<String>.resolveLocalizedTitle("Menus and Toolbars", runtime: runtime) == "菜单和工具栏")
        #expect(KeyboardShortcutSettingsView.localizedString("Show Project", language: .simplifiedChinese, runtime: runtime) == "显示项目")
        // Explicit English request must stay English even while zh-Hans is active.
        #expect(KeyboardShortcutSettingsView.localizedString("Show Project", language: .english, runtime: runtime) == "Show Project")

        runtime.setActiveLocale("en")
        #expect(MacIDEASettingsSelect<String>.resolveLocalizedTitle("UI Theme", runtime: runtime) == "UI Theme")
        #expect(KeyboardShortcutSettingsView.localizedString("Show Project", language: .english, runtime: runtime) == "Show Project")
    }

    @MainActor
    @Test
    func settingsViewStateStartsWithAllGroupsAndParentsCollapsedByDefault() {
        let defaultState = SettingsViewState(initialCategory: .general)
        #expect(defaultState.selection == .general)
        #expect(defaultState.searchQuery.isEmpty)
        #expect(defaultState.expandedGroups.isEmpty)
        #expect(defaultState.expandedParents.isEmpty)

        let deepState = SettingsViewState(initialCategory: .editorCodeFolding)
        #expect(deepState.selection == .editorCodeFolding)
        #expect(deepState.expandedGroups.isEmpty)
        #expect(deepState.expandedParents.isEmpty)

        deepState.expandedGroups.insert(.editor)
        deepState.expandedParents.insert(.editor)
        deepState.collapseAll()
        #expect(deepState.expandedGroups.isEmpty)
        #expect(deepState.expandedParents.isEmpty)
    }

    @MainActor
    @Test
    func goLandAlignedEditorAndWorkbenchSettingsPersistAndResetCleanly() {
        let store = SettingsTestKeyValueStore()
        let logProvider = StubLogDirectoryProvider()
        defer {
            LanguageSyntaxProfileRegistry.shared.setCustomFileAssociations([:])
            EditorEncodingRuntime.shared.update(defaultEncoding: .utf8, utf8BOMPolicy: .noBOM, defaultLineSeparator: .lf)
        }

        let settings = AppSettings(store: store, logDirectoryProvider: logProvider)
        settings.editorFontFamily = "Menlo-Regular"
        settings.editorFontSize = 15
        settings.editorLineHeightMultiple = 1.4
        settings.editorFontLigatures = true
        settings.editorShowLineNumbers = false
        settings.editorShowGutterIcons = false
        settings.editorShowIndentGuides = false
        settings.editorHighlightCurrentLine = false
        settings.editorShowRightMargin = true
        settings.editorRightMarginColumn = 100
        settings.editorWhitespaceVisibility = .all
        settings.editorShowFoldingOutline = false
        settings.editorFoldImportsByDefault = false
        settings.editorFoldCommentsByDefault = true
        settings.editorFoldMethodsByDefault = true
        settings.editorAutoPopupCompletion = false
        settings.editorAutoPopupCompletionDelayMs = 150
        settings.editorCompletionCaseSensitivity = .firstLetter
        settings.editorAutoShowParameterInfo = false
        settings.editorShowQuickDocOnHover = false
        settings.editorQuickDocHoverDelayMs = 700
        settings.editorUseTabCharacter = true
        settings.editorSmartEnterIndent = false
        settings.editorStripTrailingSpacesOnSave = .allLines
        settings.editorEnsureFinalNewlineOnSave = true
        settings.editorDefaultLineSeparator = .crlf
        settings.editorDefaultEncoding = .gb18030
        settings.editorUTF8BOMPolicy = .withBOM
        settings.customFileTypeAssociations = ["*.conf": "ini"]
        settings.workbenchChromeVisibility.showMainToolbar = false
        settings.workbenchChromeVisibility.showStatusBarFPSIndicator = false
        settings.notificationsShowPopups = false
        settings.notificationsMinimumPopupSeverity = .errorOnly
        settings.notificationsDurationScale = .extended

        #expect(AppThemeRuntime.shared.editorFontFamily == "Menlo-Regular")
        #expect(AppThemeRuntime.shared.editorLineHeightMultiple == 1.4)
        #expect(AppThemeRuntime.shared.editorFontLigatures == true)
        #expect(EditorEncodingRuntime.shared.defaultEncoding == .gb18030)
        #expect(EditorEncodingRuntime.shared.utf8BOMPolicy == .withBOM)
        #expect(EditorEncodingRuntime.shared.defaultLineSeparator == .crlf)

        let reloaded = AppSettings(store: store, logDirectoryProvider: logProvider)
        #expect(reloaded.editorFontFamily == "Menlo-Regular")
        #expect(reloaded.editorFontSize == 15)
        #expect(reloaded.editorLineHeightMultiple == 1.4)
        #expect(reloaded.editorFontLigatures == true)
        #expect(reloaded.editorShowLineNumbers == false)
        #expect(reloaded.editorShowGutterIcons == false)
        #expect(reloaded.editorShowIndentGuides == false)
        #expect(reloaded.editorHighlightCurrentLine == false)
        #expect(reloaded.editorShowRightMargin == true)
        #expect(reloaded.editorRightMarginColumn == 100)
        #expect(reloaded.editorWhitespaceVisibility == .all)
        #expect(reloaded.editorShowFoldingOutline == false)
        #expect(reloaded.editorFoldImportsByDefault == false)
        #expect(reloaded.editorFoldCommentsByDefault == true)
        #expect(reloaded.editorFoldMethodsByDefault == true)
        #expect(reloaded.editorAutoPopupCompletion == false)
        #expect(reloaded.editorAutoPopupCompletionDelayMs == 150)
        #expect(reloaded.editorCompletionCaseSensitivity == .firstLetter)
        #expect(reloaded.editorAutoShowParameterInfo == false)
        #expect(reloaded.editorShowQuickDocOnHover == false)
        #expect(reloaded.editorQuickDocHoverDelayMs == 700)
        #expect(reloaded.editorUseTabCharacter == true)
        #expect(reloaded.editorSmartEnterIndent == false)
        #expect(reloaded.editorStripTrailingSpacesOnSave == .allLines)
        #expect(reloaded.editorEnsureFinalNewlineOnSave == true)
        #expect(reloaded.editorDefaultLineSeparator == .crlf)
        #expect(reloaded.editorDefaultEncoding == .gb18030)
        #expect(reloaded.editorUTF8BOMPolicy == .withBOM)
        #expect(reloaded.customFileTypeAssociations == ["*.conf": "ini"])
        #expect(reloaded.workbenchChromeVisibility.showMainToolbar == false)
        #expect(reloaded.workbenchChromeVisibility.showStatusBarFPSIndicator == false)
        #expect(reloaded.notificationsShowPopups == false)
        #expect(reloaded.notificationsMinimumPopupSeverity == .errorOnly)
        #expect(reloaded.notificationsDurationScale == .extended)

        reloaded.restoreToolbarDefaults()
        #expect(reloaded.workbenchChromeVisibility == .defaults)

        reloaded.restoreDefaults()
        #expect(reloaded.editorFontFamily == nil)
        #expect(reloaded.editorLineHeightMultiple == 1.2)
        #expect(reloaded.editorFontLigatures == false)
        #expect(reloaded.editorShowLineNumbers == true)
        #expect(reloaded.editorShowFoldingOutline == true)
        #expect(reloaded.editorCompletionCaseSensitivity == .none)
        #expect(reloaded.editorUseTabCharacter == false)
        #expect(reloaded.editorDefaultEncoding == .utf8)
        #expect(reloaded.editorUTF8BOMPolicy == .noBOM)
        #expect(reloaded.customFileTypeAssociations.isEmpty)
        #expect(reloaded.notificationsShowPopups == true)
    }

    @Test
    func editorSaveNormalizerLineSeparatorsAndEncodingCodecWorkDeterministically() throws {
        // Save normalization preserves CRLF while stripping trailing spaces and appending matching EOF newline.
        let crlfInput = "hello   \r\nworld\t \r\nend  "
        let crlfNormalized = EditorSaveNormalizer.normalize(
            crlfInput,
            stripTrailingSpaces: .allLines,
            ensureFinalNewline: true,
            defaultLineSeparator: .lf
        )
        #expect(crlfNormalized == "hello\r\nworld\r\nend\r\n")

        // Already CRLF-terminated input must remain idempotent (no duplicate CRLF appended).
        let alreadyTerminatedCRLF = EditorSaveNormalizer.normalize(
            "你好  \r\nworld\t\r\n",
            stripTrailingSpaces: .allLines,
            ensureFinalNewline: true,
            defaultLineSeparator: .lf
        )
        #expect(alreadyTerminatedCRLF == "你好\r\nworld\r\n")

        let lfNormalized = EditorSaveNormalizer.normalize(
            "single line  ",
            stripTrailingSpaces: .allLines,
            ensureFinalNewline: true,
            defaultLineSeparator: .lf
        )
        #expect(lfNormalized == "single line\n")

        #expect(EditorLineSeparator.detect(in: "a\r\nb\r\n") == .crlf)
        #expect(EditorLineSeparator.detect(in: "a\nb\n") == .lf)
        #expect(EditorLineSeparator.detect(in: "single", fallback: .crlf) == .crlf)

        // Encoding round-trips: UTF-8 BOM, ISO-8859-1, GB18030, and strict UTF-8 rejection.
        let bomData = try #require(EditorFileEncoding.encode("hello", encoding: .utf8BOM))
        #expect(Array(bomData.prefix(3)) == EditorFileEncoding.utf8BOMBytes)
        let decodedBOM = try #require(EditorFileEncoding.decode(bomData, fallback: .utf8))
        #expect(decodedBOM.text == "hello")
        #expect(decodedBOM.encoding == .utf8BOM)

        let gbData = try #require(EditorFileEncoding.encode("你好世界", encoding: .gb18030))
        #expect(EditorFileEncoding.decode(gbData, fallback: .utf8) == nil)
        let decodedGB = try #require(EditorFileEncoding.decode(gbData, fallback: .gb18030))
        #expect(decodedGB.text == "你好世界")
        #expect(decodedGB.encoding == .gb18030)

        // BOM-less UTF-16LE ASCII (`A\0B\0`) must decode as UTF-16 when fallback is UTF-16,
        // never as NUL-laden UTF-8.
        let bomlessUTF16LE = Data([0x41, 0x00, 0x42, 0x00])
        let decodedUTF16 = try #require(EditorFileEncoding.decode(bomlessUTF16LE, fallback: .utf16))
        #expect(decodedUTF16.text == "AB")
        #expect(decodedUTF16.encoding == .utf16)

        // Empty buffers preserve the configured fallback encoding for first save.
        let emptyGB = try #require(EditorFileEncoding.decode(Data(), fallback: .gb18030))
        #expect(emptyGB.text.isEmpty)
        #expect(emptyGB.encoding == .gb18030)
    }

    @MainActor
    @Test
    func initialProjectAndStandaloneOpensRespectConfiguredLegacyEncodingAndEmptyNewFiles() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-encoding-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Project open of a GB18030 file succeeds and propagates `.gb18030` via AppModel's own settings.
        let gbProjectFile = tempDir.appendingPathComponent("legacy_gb.txt")
        let gbBytes = try #require(EditorFileEncoding.encode("中文配置内容", encoding: .gb18030))
        try gbBytes.write(to: gbProjectFile)

        let store = SettingsTestKeyValueStore()
        let settings = AppSettings(store: store)
        settings.editorDefaultEncoding = .gb18030
        let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
        let model = AppModel(settings: settings, services: services)
        model.openProjectDirectly(tempDir)
        defer { model.closeProject() }

        await model.documentFeature.openFileAsync(
            gbProjectFile,
            isReadOnly: false,
            displayPath: nil,
            activateWhenReady: true
        )
        let projectDoc = try #require(model.activeDocument)
        #expect(projectDoc.text == "中文配置内容")
        #expect(projectDoc.fileEncoding == .gb18030)

        // 2. Standalone open of the same GB18030 file succeeds and propagates `.gb18030`.
        let standaloneStore = SettingsTestKeyValueStore()
        let standaloneSettings = AppSettings(store: standaloneStore)
        standaloneSettings.editorDefaultEncoding = .gb18030
        let standaloneServices = MacServiceContainer(
            store: standaloneStore,
            settings: standaloneSettings,
            moduleLaunchMode: .safeMode
        ).services
        let standaloneModel = AppModel(settings: standaloneSettings, services: standaloneServices)
        standaloneModel.openStandaloneFile(gbProjectFile)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while standaloneModel.activeDocument == nil && clock.now < deadline {
            try? await clock.sleep(for: .milliseconds(5))
        }
        let standaloneDoc = try #require(standaloneModel.activeDocument)
        #expect(standaloneDoc.text == "中文配置内容")
        #expect(standaloneDoc.fileEncoding == .gb18030)

        // 3. Empty newly created file under isolated GB18030 runtime encodes first save as GB18030.
        let isolatedRuntime = EditorEncodingRuntime(
            defaultEncoding: .gb18030,
            utf8BOMPolicy: .noBOM,
            defaultLineSeparator: .lf
        )
        let fileOps = MacWorkspaceFileOperations(encodingRuntime: isolatedRuntime)
        let newEmptyFile = tempDir.appendingPathComponent("new_empty.txt")
        try fileOps.createFile(at: newEmptyFile)
        let writeOutcome = try fileOps.writeDocumentText("保存中文", to: newEmptyFile, expectedContent: "")
        if case .saved = writeOutcome {
            let writtenBytes = try Data(contentsOf: newEmptyFile)
            #expect(writtenBytes == EditorFileEncoding.encode("保存中文", encoding: .gb18030))
        } else {
            Issue.record("Expected empty newly created file write to succeed")
        }
    }

    @Test
    func completionCaseSensitivityFilteringRespectsNoneFirstLetterAndAll() {
        func makeItem(_ label: String) -> LanguageServerCompletionItem {
            LanguageServerCompletionItem(
                label: label,
                detail: nil,
                documentation: nil,
                insertText: label,
                sortText: nil,
                filterText: nil,
                kind: nil,
                textEdit: nil,
                additionalTextEdits: [],
                data: nil
            )
        }
        let items = [
            makeItem("Println"),
            makeItem("println"),
            makeItem("printLine"),
            makeItem("formatPrint")
        ]

        let noneMatches = CompletionPopupModel.filterAndRank(items: items, query: "Print", caseSensitivity: .none)
        #expect(noneMatches.map(\.label).contains("Println"))
        #expect(noneMatches.map(\.label).contains("println"))
        #expect(noneMatches.map(\.label).contains("formatPrint"))

        let firstLetterMatches = CompletionPopupModel.filterAndRank(items: items, query: "Print", caseSensitivity: .firstLetter)
        #expect(firstLetterMatches.map(\.label) == ["Println"])

        let allLettersMatches = CompletionPopupModel.filterAndRank(items: items, query: "printL", caseSensitivity: .all)
        #expect(allLettersMatches.map(\.label) == ["printLine"])
    }

    @Test
    func customFileTypeAssociationsOverrideSyntaxProfileAndFormatAdapter() {
        let registry = LanguageSyntaxProfileRegistry.shared
        defer { registry.setCustomFileAssociations([:]) }

        registry.setCustomFileAssociations([
            "*.conf": "ini",
            "makefile.custom": "python"
        ])

        #expect(registry.customLanguageID(fileName: "nginx.conf", fileExtension: "conf") == "ini")
        #expect(SyntaxHighlightingRegistry.bundled.format(fileName: "nginx.conf", fileExtension: "conf")?.adapter == .ini)

        let profile = registry.profile(forFileName: "Makefile.custom", fileExtension: "custom")
        #expect(profile.languageID == "python")
    }

    @Test
    func notificationPopupSeverityPolicyFiltersPopupsAccurately() {
        #expect(NotificationPopupSeverity.all.allowsPopup(for: .information))
        #expect(NotificationPopupSeverity.all.allowsPopup(for: .warning))
        #expect(NotificationPopupSeverity.all.allowsPopup(for: .error))

        #expect(!NotificationPopupSeverity.warningAndError.allowsPopup(for: .information))
        #expect(!NotificationPopupSeverity.warningAndError.allowsPopup(for: .success))
        #expect(NotificationPopupSeverity.warningAndError.allowsPopup(for: .warning))
        #expect(NotificationPopupSeverity.warningAndError.allowsPopup(for: .error))

        #expect(!NotificationPopupSeverity.errorOnly.allowsPopup(for: .warning))
        #expect(NotificationPopupSeverity.errorOnly.allowsPopup(for: .error))
    }
}

private final class SettingsTestKeyValueStore: KeyValueStore {
    private var storage: [String: Any] = [:]
    func data(forKey key: String) -> Data? { storage[key] as? Data }
    func object(forKey key: String) -> Any? { storage[key] }
    func string(forKey key: String) -> String? { storage[key] as? String }
    func stringArray(forKey key: String) -> [String]? { storage[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { storage[key] = value }
}

private final class StubLogDirectoryProvider: LogDirectoryProviding, @unchecked Sendable {
    var defaultLogDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("macidea-test-logs", isDirectory: true)
    }
}
