import Foundation
import Testing
@testable import MacIDEA

@Suite("OpenIDEA UX features: compact mode, file colors, scratch files, and TODO scanner")
struct OpenIDEAUXFeaturesTests {
    @MainActor
    @Test
    func compactModeTogglesMetricsPersistentlyAndRestoresDefaults() {
        let store = UXFeatureTestStore()
        let settings = AppSettings(store: store)
        defer { settings.restoreDefaults() }

        #expect(!settings.compactModeEnabled)
        #expect(MacIDEATheme.Metrics.tabHeight == 40)
        #expect(MacIDEATheme.Metrics.toolbarHeight == 40)
        #expect(MacIDEATheme.Metrics.statusBarHeight == 28)
        #expect(settings.effectiveProjectTreeRowHeight == 24)

        settings.compactModeEnabled = true
        #expect(AppThemeRuntime.shared.compactModeEnabled)
        #expect(MacIDEATheme.Metrics.tabHeight == 32)
        #expect(MacIDEATheme.Metrics.toolbarHeight == 34)
        #expect(MacIDEATheme.Metrics.statusBarHeight == 24)
        #expect(MacIDEATheme.Metrics.treeRowHeight == 22)
        #expect(settings.effectiveProjectTreeRowHeight == 20)

        let reloaded = AppSettings(store: store)
        #expect(reloaded.compactModeEnabled)
        #expect(reloaded.effectiveProjectTreeRowHeight == 20)

        reloaded.restoreDefaults()
        #expect(!reloaded.compactModeEnabled)
        #expect(MacIDEATheme.Metrics.tabHeight == 40)
        #expect(reloaded.effectiveProjectTreeRowHeight == 24)
    }

    @MainActor
    @Test
    func fileColorRulesMatchLongestPrefixWildcardsAndPersist() {
        let store = UXFeatureTestStore()
        let settings = AppSettings(store: store)
        defer { settings.restoreDefaults() }

        settings.applyRecommendedFileColorPresets()
        #expect(settings.fileColorsEnabled)
        #expect(!settings.fileColorRules.isEmpty)

        #expect(FileColorMatcher.tint(forRelativePath: "docs/README.md", rules: settings.fileColorRules) == .blue)
        #expect(FileColorMatcher.tint(forRelativePath: "pkg/foo_test.go", rules: settings.fileColorRules) == .green)
        #expect(FileColorMatcher.tint(forRelativePath: "scripts/build.sh", rules: settings.fileColorRules) == .amber)
        #expect(FileColorMatcher.tint(forRelativePath: "cmd/main.go", rules: settings.fileColorRules) == nil)

        // Longer nested directory prefix overrides parent directory rule.
        settings.setFileColor(forRelativePath: "docs/internal", tint: .rose)
        #expect(FileColorMatcher.tint(forRelativePath: "docs/internal/spec.md", rules: settings.fileColorRules) == .rose)
        #expect(FileColorMatcher.tint(forRelativePath: "docs/guide.md", rules: settings.fileColorRules) == .blue)

        // Persistence & clear.
        let reloaded = AppSettings(store: store)
        #expect(FileColorMatcher.tint(forRelativePath: "docs/internal/spec.md", rules: reloaded.fileColorRules) == .rose)
        reloaded.setFileColor(forRelativePath: "docs/internal", tint: nil)
        #expect(FileColorMatcher.tint(forRelativePath: "docs/internal/spec.md", rules: reloaded.fileColorRules) == .blue)
    }

    @Test
    func scratchFileStoreCreatesNumberedTemplatesWithoutWorkspacePollution() throws {
        let scratchRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-scratch-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratchRoot) }

        let store = MacScratchFileStore(directoryProvider: { scratchRoot })
        let firstGo = try store.createScratchFile(language: .go)
        let secondGo = try store.createScratchFile(language: .go)
        let firstSQL = try store.createScratchFile(language: .sql)

        #expect(firstGo.lastPathComponent == "scratch_1.go")
        #expect(secondGo.lastPathComponent == "scratch_2.go")
        #expect(firstSQL.lastPathComponent == "scratch_1.sql")
        #expect(try String(contentsOf: firstGo, encoding: .utf8).contains("package main"))
        #expect(try String(contentsOf: firstSQL, encoding: .utf8).contains("SELECT 1;"))
        #expect(store.listScratchFiles().count == 3)
    }

    @Test
    func scratchFileOpensInWorkspaceAndStandaloneSessions() async throws {
        let scratchRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-scratch-open-test-\(UUID().uuidString)", isDirectory: true)
        let workspaceRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-scratch-ws-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: scratchRoot)
            try? FileManager.default.removeItem(at: workspaceRoot)
        }

        let scratchStore = MacScratchFileStore(directoryProvider: { scratchRoot })

        // 1. No workspace open -> routes to standalone session.
        let standaloneModel = await MainActor.run { () -> AppModel in
            let store = UXFeatureTestStore()
            let settings = AppSettings(store: store)
            let services = MacServiceContainer(
                store: store,
                settings: settings,
                moduleLaunchMode: .safeMode
            ).services
            return AppModel(settings: settings, services: services)
        }
        let standaloneURL = try #require(await MainActor.run {
            standaloneModel.createAndOpenScratchFile(language: .go, store: scratchStore)
        })
        let standaloneOpened = await awaitChange(on: standaloneModel, timeout: .seconds(5)) {
            standaloneModel.activeDocument?.url.standardizedFileURL == standaloneURL.standardizedFileURL
        }
        #expect(standaloneOpened)

        // 2. Active workspace open -> routes through allowExternal without rejecting outside-workspace file.
        let workspaceModel = await MainActor.run { () -> AppModel in
            let store = UXFeatureTestStore()
            let settings = AppSettings(store: store)
            let services = MacServiceContainer(
                store: store,
                settings: settings,
                moduleLaunchMode: .safeMode
            ).services
            let model = AppModel(settings: settings, services: services)
            model.openProjectDirectly(workspaceRoot.standardizedFileURL)
            return model
        }
        let workspaceScratchURL = try #require(await MainActor.run {
            workspaceModel.createAndOpenScratchFile(language: .sql, store: scratchStore)
        })
        let didOpenInWorkspace = await awaitChange(on: workspaceModel, timeout: .seconds(5)) {
            workspaceModel.activeDocument?.url.standardizedFileURL == workspaceScratchURL.standardizedFileURL
        }
        #expect(didOpenInWorkspace)
        let displayPath = await MainActor.run { workspaceModel.activeDocument?.displayPath }
        #expect(displayPath == "Scratches/\(workspaceScratchURL.lastPathComponent)")
        await MainActor.run {
            standaloneModel.settings.restoreDefaults()
            workspaceModel.settings.restoreDefaults()
        }
    }

    @Test
    func todoScannerExtractsMarkersAndSkipsIgnoredDirectoriesAndBinaryFiles() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-todo-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let fm = FileManager.default
        try fm.createDirectory(at: workspace.appendingPathComponent("src"), withIntermediateDirectories: true)
        try fm.createDirectory(at: workspace.appendingPathComponent("node_modules/pkg"), withIntermediateDirectories: true)

        try Data("""
        package main
        // TODO(auth): refresh session token
        // FIXME: handle timeout cleanly
        /* HACK: temporary bridge */
        # NOTE: keep deterministic ordering
        """.utf8).write(to: workspace.appendingPathComponent("src/main.go"))

        // Ignored directory must not be scanned.
        try Data("// TODO: inside node_modules\n".utf8)
            .write(to: workspace.appendingPathComponent("node_modules/pkg/index.js"))

        // Binary file with NUL bytes must be skipped cleanly.
        try Data([0x00, 0x01, 0x02] + Array("// TODO: binary\n".utf8))
            .write(to: workspace.appendingPathComponent("src/blob.bin"))

        let result = MacTodoScanner.scanSync(workspaceURL: workspace)
        #expect(!result.truncated)
        #expect(result.items.count == 4)
        #expect(result.items.map(\.kind) == [.todo, .fixme, .hack, .note])
        #expect(result.items[0].relativePath == "src/main.go")
        #expect(result.items[0].line == 2)
        #expect(result.items[0].text == "refresh session token")
        #expect(result.items[2].text == "temporary bridge")
    }
}

private final class UXFeatureTestStore: KeyValueStore, @unchecked Sendable {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
