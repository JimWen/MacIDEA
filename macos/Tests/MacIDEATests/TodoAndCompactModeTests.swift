import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MacIDEA

@Suite("TODO tool window & Compact Mode", .serialized)
@MainActor
struct TodoAndCompactModeTests {
    @Test
    func todoIsRegisteredAsFirstClassLeftRailToolWindowAndCommand() {
        #expect(SidebarDestination.allCases.contains(.todo))
        #expect(SidebarDestination.todo.title == "TODO")
        #expect(SidebarDestination.todo.commandID == "toggle-todo")
        #expect(SidebarDestination.todo.ideaAssetPath == "toolwindows/toolWindowTodo.svg")
        #expect(WorkbenchDockCatalog.toolID(for: .todo) == .todo)
        #expect(ProjectMenuCommand.todo.shortcutID == "toggle-todo")
        #expect(MacIDEACommandCatalog.command(id: "toggle-todo") != nil)

        // Verify bundled SVG icon exists on disk in macos/Resources/IDEAIcons/toolwindows/.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let svgURL = repoRoot.appendingPathComponent("Resources/IDEAIcons/toolwindows/toolWindowTodo.svg")
        #expect(FileManager.default.fileExists(atPath: svgURL.path))
    }

    @Test
    func macTodoScannerScansInMemoryDocumentContentDeterministically() {
        let url = URL(fileURLWithPath: "/tmp/demo/main.go")
        let source = """
        package main
        // TODO: handle timeout cleanly
        func main() {
            // FIXME(auth): validate token expiry
            // HACK: temporary fallback
            // NOTE: keep order deterministic
        }
        """
        let items = MacTodoScanner.scanContent(source, url: url, relativePath: "main.go")
        #expect(items.count == 4)
        #expect(items.map(\.kind) == [.todo, .fixme, .hack, .note])
        #expect(items.map(\.line) == [2, 4, 5, 6])
        #expect(items[0].text == "handle timeout cleanly")
    }

    @Test
    func compactModeCommandIsRegisteredAndScalesWorkbenchMetricsLive() {
        let command = MacIDEACommandCatalog.command(id: "toggle-compact-mode")
        #expect(command != nil)
        #expect(command?.title == "Compact Mode")

        let previous = AppThemeRuntime.shared.compactModeEnabled
        let settings = AppSettings(store: CompactModeTestKeyValueStore())
        defer { settings.compactModeEnabled = previous }

        settings.compactModeEnabled = false
        let initialRevision = settings.themeRevision
        let normalToolbarHeight = MacIDEATheme.Metrics.toolbarHeight
        let normalRailWidth = MacIDEATheme.Metrics.railWidth
        let normalHeaderHeight = MacIDEATheme.Metrics.toolWindowHeaderHeight
        let normalProjectTabHeight = MacIDEATheme.Metrics.projectTabHeight

        settings.compactModeEnabled = true
        #expect(settings.themeRevision > initialRevision)
        #expect(MacIDEATheme.Metrics.toolbarHeight < normalToolbarHeight)
        #expect(MacIDEATheme.Metrics.railWidth < normalRailWidth)
        #expect(MacIDEATheme.Metrics.toolWindowHeaderHeight < normalHeaderHeight)
        #expect(MacIDEATheme.Metrics.projectTabHeight < normalProjectTabHeight)
        #expect(WorkbenchLayoutMetrics.rightActivityBarWidth == MacIDEATheme.Metrics.railWidth)

        // Verify WorkbenchTitlebar updates host height when Compact Mode toggles without window resize.
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 1200, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let coordinator = WorkbenchTitlebar<AnyView>.Coordinator(content: AnyView(Color.clear))
        defer {
            coordinator.attach(to: nil)
            window.close()
        }
        settings.compactModeEnabled = false
        coordinator.attach(to: window)
        // AppKit sizes the accessory on installation. The coordinator requests
        // the exact theme heights on subsequent updates without a window resize.
        let installedHeight = coordinator.host.frame.height
        #expect(window.titlebarAccessoryViewControllers.contains { $0.view === coordinator.host })
        #expect(installedHeight <= normalToolbarHeight)

        settings.compactModeEnabled = true
        coordinator.update(content: AnyView(Color.clear))
        #expect(coordinator.host.frame.height == MacIDEATheme.Metrics.toolbarHeight)
        #expect(coordinator.host.frame.height < installedHeight)

        settings.compactModeEnabled = false
        coordinator.update(content: AnyView(Color.clear))
        #expect(coordinator.host.frame.height == normalToolbarHeight)
    }

    @Test
    func todoOpenDocumentObserverTracksLiveEditsOnAlreadyDirtyBuffers() {
        let docA = EditorDocument(
            url: URL(fileURLWithPath: "/tmp/todo-live-a.swift"),
            text: "// TODO: initial\n",
            modificationDate: nil
        )
        let docB = EditorDocument(
            url: URL(fileURLWithPath: "/tmp/todo-live-b.swift"),
            text: "let x = 1\n",
            modificationDate: nil
        )
        let observer = TodoOpenDocumentObserver(debounceMilliseconds: 0)
        observer.observe(documents: [docA, docB])
        #expect(observer.editRevision == 0)

        docA.text = "// TODO: first edit\n"
        #expect(docA.isDirty)
        #expect(observer.editRevision == 1)

        // Second edit on an already-dirty buffer must still bump editRevision.
        docA.text = "// TODO: first edit\n// FIXME: second edit\n"
        #expect(observer.editRevision == 2)

        docB.text = "// NOTE: added in sibling tab\n"
        #expect(observer.editRevision == 3)

        observer.stop()
        docA.text = "// TODO: ignored after stop\n"
        #expect(observer.editRevision == 3)
    }

    @Test
    func macTodoScannerRespectsCancellationCleanly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-todo-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        for index in 0..<24 {
            let fileURL = tempDir.appendingPathComponent("file_\(index).swift")
            try "// TODO: marker \(index)\nlet value = \(index)\n".write(to: fileURL, atomically: true, encoding: .utf8)
        }

        let task = Task {
            await MacTodoScanner.scan(workspaceURL: tempDir)
        }
        task.cancel()
        let result = await task.value
        #expect(result.scannedFileCount <= 24)
    }

    @Test
    func macTodoScannerIgnoresStringLiteralsAndPreservesRustLifetimes() {
        let url = URL(fileURLWithPath: "/tmp/demo/sample.rs")
        let source = """
        let url = "http://TODO: fake inside double quotes";
        let single = '// FIXME: fake inside single quotes';
        let templ = `// HACK: fake inside template string`;
        let mixed = "http://TODO: fake" // TODO: real trailing comment
        #define MAX_RETRY 3 // FIXME: real after preprocessor
        fn borrow<'a>(x: &'a str) -> &'a str { // NOTE: real after lifetimes
            x
        }
        """
        let items = MacTodoScanner.scanContent(source, url: url, relativePath: "sample.rs")
        #expect(items.count == 3)
        #expect(items.map(\.kind) == [.todo, .fixme, .note])
        #expect(items.map(\.line) == [4, 5, 6])
        #expect(items.map(\.text) == ["real trailing comment", "real after preprocessor", "real after lifetimes"])
    }

    @Test
    func todoObserverCachesPerDocumentScansAndKeepsDuplicateBasenameExternalIDsUnique() {
        let docA = EditorDocument(
            url: URL(fileURLWithPath: "/tmp/ext-a/main.go"),
            text: "// TODO: alpha task\n",
            modificationDate: nil
        )
        let docB = EditorDocument(
            url: URL(fileURLWithPath: "/tmp/ext-b/main.go"),
            text: "// TODO: beta task\n",
            modificationDate: nil
        )
        let observer = TodoOpenDocumentObserver(debounceMilliseconds: 0)
        observer.observe(documents: [docA, docB])

        let first = observer.items(for: [docA, docB]) { $0.url.standardizedFileURL.path }
        #expect(first.count == 2)
        #expect(Set(first.map(\.id)).count == 2)
        #expect(observer.scanInvocationCount == 2)

        // Repeated queries with unchanged bufferRevision must hit cache (0 rescans).
        let second = observer.items(for: [docA, docB]) { $0.url.standardizedFileURL.path }
        #expect(second == first)
        #expect(observer.scanInvocationCount == 2)

        // Editing only docA rescans only docA (total scans: 2 -> 3).
        docA.text = "// TODO: alpha updated\n"
        let third = observer.items(for: [docA, docB]) { $0.url.standardizedFileURL.path }
        #expect(third.contains(where: { $0.text == "alpha updated" }))
        #expect(observer.scanInvocationCount == 3)

        // Manual rescan via invalidateCache forces fresh scan for active open documents.
        observer.invalidateCache()
        _ = observer.items(for: [docA, docB]) { $0.url.standardizedFileURL.path }
        #expect(observer.scanInvocationCount == 5)
    }

    @Test
    func macTodoScannerCarriesMultilineBlockCommentsAndBoundsOversizedBuffers() {
        let url = URL(fileURLWithPath: "/tmp/demo/multiline.js")
        let source = """
        /*
         * TODO: handle multiline block comment
         * plain description line
         */
        <!--
          FIXME: multiline html comment
        -->
        const ok = 1;
        """
        let items = MacTodoScanner.scanContent(source, url: url, relativePath: "multiline.js")
        #expect(items.count == 2)
        #expect(items.map(\.kind) == [.todo, .fixme])
        #expect(items.map(\.line) == [2, 6])
        #expect(items.map(\.text) == ["handle multiline block comment", "multiline html comment"])

        // Oversized (> 1 MiB) buffers and large-file tiers must be bounded and skipped cleanly.
        let oversized = String(repeating: "// TODO: skipped\n", count: 70_000)
        #expect(oversized.utf8.count > MacTodoScanner.maxFileBytes)
        #expect(MacTodoScanner.scanContent(oversized, url: url, relativePath: "huge.js").isEmpty)

        let hugeDoc = EditorDocument(
            url: URL(fileURLWithPath: "/tmp/demo/huge.json"),
            text: "// TODO: fast-native skipped\n",
            modificationDate: nil,
            tier: .fastNative(byteCount: 2 * 1024 * 1024, lineCount: 40_000, maxLineLength: 120)
        )
        let observer = TodoOpenDocumentObserver(debounceMilliseconds: 0)
        let result = observer.items(for: [hugeDoc]) { $0.displayName }
        #expect(result.isEmpty)
        #expect(observer.scanInvocationCount == 0)
    }

    @Test
    func toggleTodoReopensHiddenLeftSidebar() {
        let store = CompactModeTestKeyValueStore()
        let settings = AppSettings(store: store)
        let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
        container.moduleLifecycleCoordinator.stop()
        let model = AppModel(settings: settings, services: container.services)

        model.isSidebarVisible = false
        model.selectedSidebar = .project
        model.toggleDockedTool(.todo, defaultZone: .leftTop) { model.toggleSidebar(.todo) }
        #expect(model.selectedSidebar == .todo)
        #expect(model.isSidebarVisible == true)

        // Toggling again collapses the left sidebar cleanly; toggling a third time reopens it.
        model.toggleDockedTool(.todo, defaultZone: .leftTop) { model.toggleSidebar(.todo) }
        #expect(model.isSidebarVisible == false)
        model.toggleDockedTool(.todo, defaultZone: .leftTop) { model.toggleSidebar(.todo) }
        #expect(model.selectedSidebar == .todo)
        #expect(model.isSidebarVisible == true)
    }
}

private final class CompactModeTestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    func object(forKey key: String) -> Any? {
        lock.withLock { storage[key] }
    }

    func data(forKey key: String) -> Data? {
        object(forKey: key) as? Data
    }

    func string(forKey key: String) -> String? {
        object(forKey: key) as? String
    }

    func stringArray(forKey key: String) -> [String]? {
        object(forKey: key) as? [String]
    }

    func set(_ value: Any?, forKey key: String) {
        lock.withLock { storage[key] = value }
    }
}
