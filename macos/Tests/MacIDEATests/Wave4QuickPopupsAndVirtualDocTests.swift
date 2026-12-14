import Foundation
import MacIDEACoreContracts
import Testing
@testable import MacIDEA

@Suite("Wave 4 quick popups and virtualized large-file engine")
@MainActor
struct Wave4QuickPopupsAndVirtualDocTests {
    @Test
    func virtualizedBridgeOpensReadsSearchesAndClosesThroughRustCABI() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-vdoc-swift-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var lines: [String] = []
        lines.reserveCapacity(2_000)
        for index in 0..<2_000 {
            if index == 1_234 {
                lines.append("row-\(index): SPECIAL_NEEDLE value=42")
            } else {
                lines.append("row-\(index): standard log payload abcdefghijklmnopqrstuvwxyz")
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: tempURL, atomically: true, encoding: .utf8)

        let opened = try VirtualizedDocumentBridge.open(path: tempURL.path).get()
        defer { _ = VirtualizedDocumentBridge.close(handle: opened.handle) }

        #expect(!opened.isBinary)
        #expect(opened.handle > 0)
        #expect(opened.lineCount == 2_000)

        let page = try VirtualizedDocumentBridge.readLines(
            handle: opened.handle,
            startLine: 1_233,
            lineCount: 3,
            maxCharsPerLine: 256
        ).get()
        #expect(page.lines.count == 3)
        #expect(page.lines[0].lineNumber == 1_233)
        #expect(page.lines[1].text.contains("SPECIAL_NEEDLE"))

        let found = try VirtualizedDocumentBridge.find(
            handle: opened.handle,
            query: "special_needle",
            caseSensitive: false,
            maxMatches: 10
        ).get()
        #expect(found.matches.count == 1)
        #expect(found.matches[0].line == 1_234)
        #expect(!found.truncated)

        #expect(VirtualizedDocumentBridge.close(handle: opened.handle))
        #expect(!VirtualizedDocumentBridge.close(handle: opened.handle))
    }

    @Test
    func documentTierClassifiesStandardAndFastNativeBySizeLineCountAndMaxLineLength() {
        #expect(EditorDocumentTier.classify(text: "func main() {}\n") == .standard)

        let longSingleLine = String(repeating: "a", count: EditorDocumentTier.fastNativeMaxLineLengthThreshold + 16)
        if case let .fastNative(_, lineCount, maxLineLength) = EditorDocumentTier.classify(text: longSingleLine) {
            #expect(lineCount == 1)
            #expect(maxLineLength > EditorDocumentTier.fastNativeMaxLineLengthThreshold)
        } else {
            Issue.record("Expected long single-line file to classify as .fastNative")
        }

        let manyLines = String(repeating: "x\n", count: EditorDocumentTier.fastNativeLineThreshold + 10)
        if case let .fastNative(_, lineCount, _) = EditorDocumentTier.classify(text: manyLines) {
            #expect(lineCount > EditorDocumentTier.fastNativeLineThreshold)
        } else {
            Issue.record("Expected >50k-line file to classify as .fastNative")
        }
    }

    @Test
    func quickPopupsStateTracksMRURecentFilesWithDeduplicationAndRemoval() {
        let state = QuickPopupsState()
        let first = URL(fileURLWithPath: "/tmp/a.go")
        let second = URL(fileURLWithPath: "/tmp/b.go")
        let third = URL(fileURLWithPath: "/tmp/c.go")

        var changes = 0
        let listener = state.objectWillChange.sink { changes += 1 }
        defer { listener.cancel() }
        state.recordRecentFile(first)
        state.recordRecentFile(second)
        state.recordRecentFile(third)
        state.recordRecentFile(first)

        #expect(state.recentOpenedFileURLs.map(\.lastPathComponent) == ["a.go", "c.go", "b.go"])

        #expect(changes == 0)
        state.isRecentFilesVisible = true
        state.recordRecentFile(first)
        #expect(changes == 1)
        state.removeRecentFile(third)
        #expect(changes == 2)
        #expect(state.recentOpenedFileURLs.map(\.lastPathComponent) == ["a.go", "b.go"])
    }

    @Test
    func golandEmptyEditorCommandsHaveExpectedDefaults() throws {
        let goToType = try #require(MacIDEACommandCatalog.command(id: "go-to-type"))
        let goToFile = try #require(MacIDEACommandCatalog.command(id: "go-to-file"))
        let recentFiles = try #require(MacIDEACommandCatalog.command(id: "recent-files"))
        let quickSwitch = try #require(MacIDEACommandCatalog.command(id: "quick-switch-scheme"))
        let searchEverywhere = try #require(MacIDEACommandCatalog.command(id: "search-everywhere"))
        let fileStructure = try #require(MacIDEACommandCatalog.command(id: "file-structure-popup"))

        #expect(goToType.defaultBindings == [.keyPress(key: "o", modifiers: [.command])])
        #expect(goToFile.defaultBindings == [.keyPress(key: "o", modifiers: [.shift, .command])])
        #expect(recentFiles.defaultBindings == [.keyPress(key: "e", modifiers: [.command])])
        #expect(quickSwitch.defaultBindings == [.keyPress(key: "`", modifiers: [.control])])
        #expect(searchEverywhere.defaultBindings == [.doubleTap(.shift)])
        #expect(fileStructure.defaultBindings == [.keyPress(key: "f12", modifiers: [.command])])
    }

    @Test
    func documentTierMatchesViewportLayoutLineSemanticsAtExactThreshold() {
        let exactLF = String(repeating: "\n", count: EditorDocumentTier.fastNativeLineThreshold)
        let exactCRLF = String(repeating: "\r\n", count: EditorDocumentTier.fastNativeLineThreshold)
        let overLF = String(repeating: "\n", count: EditorDocumentTier.fastNativeLineThreshold + 1)

        #expect(EditorDocumentTier.classify(text: exactLF) == .standard)
        #expect(EditorDocumentTier.classify(text: exactCRLF) == .standard)
        #expect(MacIDEATextViewportLayout.lineCount(of: exactLF) == EditorDocumentTier.fastNativeLineThreshold)
        #expect(MacIDEATextViewportLayout.lineCount(of: exactCRLF) == EditorDocumentTier.fastNativeLineThreshold)
        #expect(EditorDocumentTier.classify(text: overLF).isLargeFileMode)
    }

    @Test
    func editorDocumentReclassifiesTierOnGrowthAndShrinkAndRefreshesVirtualizedHandleOnDiskSwap() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-tier-reclassify-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }

        let doc = EditorDocument(url: url, text: "hello\n", modificationDate: nil)
        #expect(doc.documentTier == .standard)

        // Growing past max line threshold upgrades to fastNative.
        doc.text = String(repeating: "a", count: EditorDocumentTier.fastNativeMaxLineLengthThreshold + 64)
        #expect(doc.documentTier.isLargeFileMode)

        // Shrinking back downgrades to standard.
        doc.text = "small again\n"
        #expect(doc.documentTier == .standard)

        // Virtualized handle refresh on atomic-save inode replacement.
        try "version-one\nline-two\n".write(to: url, atomically: true, encoding: .utf8)
        let opened = try VirtualizedDocumentBridge.open(path: url.path).get()
        let vdoc = EditorDocument(
            url: url,
            text: "",
            modificationDate: nil,
            tier: .virtualized(handle: opened.handle, byteCount: Int64(opened.byteLength), lineCount: Int(opened.lineCount))
        )
        let initialHandle = try #require(vdoc.documentTier.virtualHandle)

        // Atomic write swaps inode on disk.
        try "version-two-updated\nline-two\nline-three\n".write(to: url, atomically: true, encoding: .utf8)
        vdoc.replaceWithDiskContent("")
        let refreshedHandle = try #require(vdoc.documentTier.virtualHandle)
        #expect(refreshedHandle != initialHandle)
        let page = try VirtualizedDocumentBridge.readLines(
            handle: refreshedHandle,
            startLine: 0,
            lineCount: 3,
            maxCharsPerLine: 256
        ).get()
        #expect(page.lines.first?.text == "version-two-updated")
        #expect(page.totalLines == 3)
    }

    @Test
    func appSettingsPreservesArbitraryLanguagePackLocaleSelection() {
        final class InMemoryStore: KeyValueStore, @unchecked Sendable {
            private var map: [String: Any] = [:]
            func data(forKey key: String) -> Data? { map[key] as? Data }
            func object(forKey key: String) -> Any? { map[key] }
            func string(forKey key: String) -> String? { map[key] as? String }
            func stringArray(forKey key: String) -> [String]? { map[key] as? [String] }
            func set(_ value: Any?, forKey key: String) { map[key] = value }
        }
        let runtime = MacIDEALocalizationRuntime.shared
        let previousLocale = runtime.activeLocaleID
        runtime.registerPack(
            pluginID: "test.langpack.ja",
            locale: "ja",
            displayName: "Japanese",
            nativeName: "日本語",
            messages: ["Settings": "設定"]
        )
        defer {
            runtime.unregisterPack(pluginID: "test.langpack.ja")
            runtime.setActiveLocale(previousLocale)
        }

        let store = InMemoryStore()
        let settings = AppSettings(store: store)
        settings.language = .simplifiedChinese
        settings.selectedLanguageID = "ja"

        #expect(settings.selectedLanguageID == "ja")
        #expect(store.string(forKey: "settings.language") == "ja")
        #expect(runtime.activeLocaleID == "ja")
    }

    @Test
    func virtualizedDocumentDisablesUnsupportedFoldingAndSelectionCommands() throws {
        final class MinimalStore: KeyValueStore, @unchecked Sendable {
            private var map: [String: Any] = [:]
            func data(forKey key: String) -> Data? { map[key] as? Data }
            func object(forKey key: String) -> Any? { map[key] }
            func string(forKey key: String) -> String? { map[key] as? String }
            func stringArray(forKey key: String) -> [String]? { map[key] as? [String] }
            func set(_ value: Any?, forKey key: String) { map[key] = value }
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-vdoc-cmd-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try "row 1\nrow 2\n".write(to: tempURL, atomically: true, encoding: .utf8)
        let opened = try VirtualizedDocumentBridge.open(path: tempURL.path).get()

        let store = MinimalStore()
        let settings = AppSettings(store: store)
        let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
        let model = AppModel(settings: settings, services: services)
        let vdoc = EditorDocument(
            url: tempURL,
            text: "",
            modificationDate: nil,
            tier: .virtualized(handle: opened.handle, byteCount: Int64(opened.byteLength), lineCount: Int(opened.lineCount))
        )
        model.documentFeature.attachDocumentForTesting(vdoc)

        let state = model.projectCommandState()
        #expect(!state.enabled.contains(.foldCollapse))
        #expect(!state.enabled.contains(.foldExpand))
        #expect(!state.enabled.contains(.extendSelection))
        #expect(!state.enabled.contains(.jumpToMatchingDelimiter))
    }
}
