import AppKit
import Foundation
import SwiftUI
import MacIDEACoreContracts
import MacIDEASearchModule
import Testing
import WebKit
@testable import MacIDEA

@MainActor
@Suite("Editor memory reclamation and open latency", .serialized)
struct EditorMemoryReclamationAndOpenLatencyTests {
    @Test
    func warmSelectionUpdatesEvictionOrderWithoutRepublishingMembership() {
        let tabs = WarmEditorTabs()
        let docs = (0..<17).map {
            EditorDocument(url: URL(fileURLWithPath: "/fixture/\($0).go"), text: "x", modificationDate: nil)
        }
        let byID = Dictionary(uniqueKeysWithValues: docs.map { ($0.id, $0) })
        var publications = 0
        let listener = tabs.objectWillChange.sink { publications += 1 }
        defer { listener.cancel() }
        for doc in docs.prefix(16) { tabs.record(doc) { byID[$0] } }
        tabs.record(docs[0]) { byID[$0] }
        #expect(publications == 16)
        tabs.record(docs[16]) { byID[$0] }
        #expect(publications == 17)
        #expect(tabs.members == Set(docs.map(\.id)).subtracting([docs[1].id]))
        tabs.retain([docs[0].id])
        #expect(tabs.members == [docs[0].id])
    }

    @Test
    func workspaceGoAndMarkdownTabsRetainBothNativeEditors() async throws {
        let (model, settings, go, markdown) = nativePreviewFixture()
        let host = NSHostingView(rootView: EditorAreaView()
            .environmentObject(model).environmentObject(settings)
            .environmentObject(model.editorChrome).environmentObject(model.editorDiagnosticsStore))
        let window = nativeHostWindow(host)
        defer { window.contentView = nil; window.close(); model.documentFeature.reset() }

        func activeEditor(_ document: EditorDocument) async throws -> CodeTextView {
            try await mounted(in: host, CodeTextView.self) { $0.documentID == document.id && $0.isActiveInPane }
        }
        let originalGo = try await activeEditor(go)
        model.selectEditorDocument(markdown)
        let originalMarkdown = try await activeEditor(markdown)
        model.selectEditorDocument(go)
        let restoredGo = try await activeEditor(go)
        #expect(restoredGo === originalGo)
        model.selectEditorDocument(markdown)
        let restoredMarkdown = try await activeEditor(markdown)
        #expect(restoredMarkdown === originalMarkdown)
    }

    @Test
    func previewModesRetainOriginalNativeSourceAndWebView() async throws {
        let (model, settings, go, markdown) = nativePreviewFixture()
        let viewportStore = EditorViewportStore()
        func panes(_ document: EditorDocument, _ mode: DocumentPreviewMode) -> some View {
            DocumentPreviewPanes(document: document,
                                 kind: EditorDocumentPreviewCapability.previewKind(for: document.url, isWebPreviewEnabled: true),
                                 mode: mode, closePreview: {}) { channel, showsEditor in
                CodeEditorView(document: document, shouldFocus: false, isActiveInPane: showsEditor,
                               markdownScrollPosition: channel, viewportStore: viewportStore)
                    .id(document.id)
            }
            .environmentObject(model).environmentObject(settings)
            .environmentObject(model.editorChrome).environmentObject(model.editorDiagnosticsStore)
        }
        let host = NSHostingView(rootView: panes(markdown, .editor))
        let window = nativeHostWindow(host)
        defer { window.contentView = nil; window.close(); model.documentFeature.reset() }
        let originalEditor = try await mounted(in: host, CodeTextView.self) { $0.documentID == markdown.id && $0.isActiveInPane }

        host.rootView = panes(markdown, .split)
        let originalWeb = try await mounted(in: host, WKWebView.self) { !$0.visibleRect.isEmpty }
        #expect(try await mounted(in: host, CodeTextView.self) { $0.isActiveInPane } === originalEditor)
        host.rootView = panes(markdown, .preview)
        #expect(try await mounted(in: host, CodeTextView.self) { !$0.isActiveInPane } === originalEditor)
        #expect(try await mounted(in: host, WKWebView.self) { !$0.visibleRect.isEmpty } === originalWeb)
        host.rootView = panes(markdown, .editor)
        #expect(try await mounted(in: host, CodeTextView.self) { $0.isActiveInPane } === originalEditor)

        host.rootView = panes(go, .editor)
        _ = try await mounted(in: host, CodeTextView.self) { $0.documentID == go.id }
        host.rootView = panes(markdown, .split)
        #expect(try await mounted(in: host, WKWebView.self) { !$0.visibleRect.isEmpty } === originalWeb)
    }

    private func nativePreviewFixture() -> (AppModel, AppSettings, EditorDocument, EditorDocument) {
        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
        container.moduleLifecycleCoordinator.stop()
        let model = AppModel(settings: settings, services: container.services)
        let go = EditorDocument(url: URL(fileURLWithPath: "/fixture/main.go"), text: "package main", modificationDate: nil)
        let markdown = EditorDocument(url: URL(fileURLWithPath: "/fixture/README.md"), text: "# Notes", modificationDate: nil)
        model.documentFeature.attachDocumentForTesting(markdown)
        model.documentFeature.attachDocumentForTesting(go)
        model.editorTabOrderFeature.reconcileDocuments(orderedIDs: [go.id, markdown.id])
        return (model, settings, go, markdown)
    }

    private func nativeHostWindow(_ host: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 480), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return window
    }

    private func mounted<T: NSView>(in host: NSView, _ type: T.Type, where matches: (T) -> Bool) async throws -> T {
        func find(_ view: NSView) -> T? {
            if let native = view as? T, matches(native) { return native }
            for child in view.subviews {
                if let match = find(child) { return match }
            }
            return nil
        }
        // SwiftUI schedules representable updates after model notifications.
        // Drive layout until the actual mounted AppKit surface reaches the requested state.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if let view = find(host) { return view }
            await Task.yield()
        }
        return try #require(find(host), "Timed out waiting for a mounted \(type) with the requested document/presentation state")
    }

    @Test(arguments: ["go", "yaml"])
    func codeEditorDismantleReleasesDocumentStorageAndAvoidsZombieViewport(fileExtension: String) throws {
        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
        container.moduleLifecycleCoordinator.stop()
        let model = AppModel(settings: settings, services: container.services)
        let viewportStore = EditorViewportStore()
        let source = fileExtension == "go"
            ? String(repeating: "func sample(v int) int { return v + 1 }\n", count: 800)
            : String(repeating: "service:\n  host: localhost\n  port: 8080\n  enabled: true\n", count: 600)
        let url = URL(fileURLWithPath: "/tmp/macidea-reclaim-test.\(fileExtension)")

        weak var weakDocument: EditorDocument?
        weak var weakTextStorage: NSTextStorage?
        weak var weakLayoutManager: NSLayoutManager?
        weak var weakTextContainer: NSTextContainer?
        weak var weakGutter: LineNumberGutterView?
        weak var weakContainer: EditorContainerView?
        weak var weakCoordinator: CodeEditorView.Coordinator?
        let documentID: UUID = autoreleasepool {
            let document = EditorDocument(url: url, text: source, modificationDate: nil)
            let id = document.id
            weakDocument = document
            model.documentFeature.attachDocumentForTesting(document)

            let coordinator = CodeEditorView.Coordinator(
                document: document,
                model: model,
                chrome: model.editorChrome,
                isDarkAppearance: true,
                colorTheme: .macidea,
                markdownScrollPosition: nil,
                viewportStore: viewportStore
            )
            weakCoordinator = coordinator

            let container = EditorContainerView()
            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
            let gutter = LineNumberGutterView(frame: NSRect(x: 0, y: 0, width: 52, height: 600))
            let textView = CodeTextView(frame: NSRect(x: 0, y: 0, width: 848, height: 600))
            weakContainer = container
            weakGutter = gutter
            weakTextStorage = textView.textStorage
            weakLayoutManager = textView.layoutManager
            weakTextContainer = textView.textContainer
            textView.delegate = coordinator
            textView.layoutManager?.delegate = textView
            textView.string = document.text
            textView.rebuildLineIndex()
            let capturedDocumentID = document.id
            textView.onNavigateToSymbol = { [weak model, weak document] line, col in
                guard let url = document?.url else { return }
                model?.navigateToSymbol(line: line, utf16Column: col, in: url)
            }
            textView.onCompletionSelected = { [weak model, viewportStore] _, _ in
                _ = (model?.activeDocument?.id == capturedDocumentID, viewportStore)
            }
            scrollView.documentView = textView
            container.addSubview(gutter)
            container.addSubview(scrollView)
            container.scrollView = scrollView
            container.gutter = gutter
            coordinator.textView = textView
            coordinator.gutter = gutter
            coordinator.container = container
            gutter.attach(textView: textView, scrollView: scrollView)
            coordinator.attachStableNativeUndo(to: textView)
            coordinator.attachViewportTracking(to: scrollView)
            coordinator.highlight()
            coordinator.refreshRunnableMarkersIfNeeded()

            // Close the document before SwiftUI invokes dismantleNSView, matching real tab close order.
            model.requestCloseDocument(document)
            viewportStore.retain(documentIDs: Set(model.openDocuments.map(\.id)))
            CodeEditorView.dismantleNSView(container, coordinator: coordinator)

            // NSTextStorage must be detached and emptied immediately on dismantle.
            #expect(textView.string.isEmpty)
            #expect(textView.textStorage == nil)
            #expect(container.scrollView == nil)
            return id
        }

        // AppKit's NSTextView schedules a short (~0.5s) internal drag-type hysteresis block
        // that briefly retains the empty NSView shell, so teardown must immediately release
        // the heavy TextKit 1 graph, EditorDocument, Coordinator, gutter, and container.
        #expect(weakDocument == nil)
        #expect(weakTextStorage == nil)
        #expect(weakLayoutManager == nil)
        #expect(weakTextContainer == nil)
        #expect(weakGutter == nil)
        #expect(weakContainer == nil)
        #expect(weakCoordinator == nil)
        // dismantleNSView must not re-insert a closed tab back into EditorViewportStore.
        #expect(viewportStore.state(for: documentID).verticalScrollOffset == 0)
        #expect(viewportStore.state(for: documentID).selectionLocation == 0)
    }

    @Test
    func closingDocumentEvictsStructuredDiagnosticsSymbolsBlameAndOpenDocUndoSnapshots() async throws {
        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
        container.moduleLifecycleCoordinator.stop()
        let model = AppModel(settings: settings, services: container.services)
        let url = URL(fileURLWithPath: "/tmp/macidea-close-evict.yaml").standardizedFileURL

        weak var weakDocument: EditorDocument?
        do {
            let document = EditorDocument(url: url, text: "key: value\n", modificationDate: nil)
            weakDocument = document
            model.documentFeature.attachDocumentForTesting(document)

            model.editorDiagnosticsStore.replaceDiagnostics(for: url, diagnostics: [
                EditorDiagnostic(
                    id: "structured:test",
                    fileURL: url,
                    line: 0,
                    utf16Column: 0,
                    endLine: 0,
                    endUTF16Column: 3,
                    severity: .error,
                    message: "Invalid YAML",
                    source: "YAML",
                    code: nil,
                    tags: [],
                    relatedInformation: []
                )
            ])
            model.editorChrome.updateDocumentSymbols([
                LanguageServerDocumentSymbol(
                    name: "key",
                    detail: nil,
                    kind: 7,
                    range: LanguageServerRange(
                        start: LanguageServerPosition(line: 0, utf16Column: 0),
                        end: LanguageServerPosition(line: 0, utf16Column: 10)
                    ),
                    selectionRange: LanguageServerRange(
                        start: LanguageServerPosition(line: 0, utf16Column: 0),
                        end: LanguageServerPosition(line: 0, utf16Column: 3)
                    ),
                    children: []
                )
            ], for: url)
            model.blameVisibleURL = url
            model.virtualDocumentProviderIDs[url] = "yaml"

            // Register an open-document edit transition (like format-on-save / completion).
            let edit = WorkspaceTextEdit(
                path: url.lastPathComponent,
                sourceText: "key: value\n",
                replacementText: "key: updated\n",
                sourceIdentity: ""
            )
            let result = model.services.workspaceTextEditUndoController.applyOpenDocumentEdits(
                [edit],
                at: url.deletingLastPathComponent(),
                expectedBuffers: [url: WorkspaceTextEditBufferSnapshot(document)]
            )
            #expect(result.state == .applied)

            // Mark clean so requestCloseDocument closes immediately without modal confirmation.
            document.replaceWithDiskContent("key: updated\n")
            model.requestCloseDocument(document)
        }

        #expect(weakDocument == nil)
        #expect(model.editorDiagnosticsStore.diagnostics(for: url).isEmpty)
        #expect(model.editorChrome.documentSymbols.isEmpty)
        #expect(model.editorChrome.documentSymbolsURL == nil)
        #expect(model.blameVisibleURL == nil)
        #expect(model.virtualDocumentProviderIDs[url] == nil)
    }

    @Test
    func closingStandaloneFileResetsUndoAndReleasesEditorDocument() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-standalone-reclaim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sample.go").standardizedFileURL
        try "package main\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
        container.moduleLifecycleCoordinator.stop()
        let model = AppModel(settings: settings, services: container.services)

        weak var weakDocument: EditorDocument?
        do {
            model.openStandaloneFile(fileURL)
            let didOpen = await awaitChange(on: model.documentFeature) {
                model.activeDocument?.url.standardizedFileURL == fileURL
            }
            #expect(didOpen)
            let document = try #require(model.activeDocument)
            weakDocument = document

            model.services.workspaceTextEditUndoController.recordNativeEdit(
                WorkspaceTextEditUndoController.NativeTextEdit(
                    replacedRange: NSRange(location: 0, length: 0),
                    removedText: "",
                    insertedText: "// edit\n",
                    beforeSelection: NSRange(location: 0, length: 0),
                    afterSelection: NSRange(location: 8, length: 0),
                    kind: .atomic,
                    generation: document.nativeHistoryGeneration,
                    restoreSelection: { _ in }
                ),
                in: document
            )
            #expect(model.services.workspaceTextEditUndoController.canUndo)

            model.closeStandaloneFile()
            #expect(model.standaloneFileURL == nil)
        }

        #expect(weakDocument == nil)
        #expect(!model.services.workspaceTextEditUndoController.canUndo)
    }

    @Test
    func documentObservationUpdatesSameDirectoryWithoutRestartingFSEventStream() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-obs-incr-\(UUID().uuidString)")
        let subDir = tempDir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var sameDirFiles: [URL] = []
        for idx in 0..<8 {
            let file = tempDir.appendingPathComponent("file\(idx).go")
            try "package p\n".write(to: file, atomically: true, encoding: .utf8)
            sameDirFiles.append(file)
        }
        let subFile = subDir.appendingPathComponent("config.yaml")
        try "enabled: true\n".write(to: subFile, atomically: true, encoding: .utf8)

        let observation = MacDocumentObservation(urls: [sameDirFiles[0]]) { _ in }
        defer { observation.cancel() }
        observation.waitForPendingUpdatesForTesting()
        #expect(observation.debugStreamRestartCount == 1)

        // Adding and removing sibling files in the same directory must NOT restart FSEventStream.
        #expect(observation.update(urls: sameDirFiles))
        observation.waitForPendingUpdatesForTesting()
        #expect(observation.debugStreamRestartCount == 1)

        #expect(observation.update(urls: [sameDirFiles[0], sameDirFiles[1]]))
        observation.waitForPendingUpdatesForTesting()
        #expect(observation.debugStreamRestartCount == 1)

        // Adding a file from a new directory restarts the stream exactly once.
        #expect(observation.update(urls: [sameDirFiles[0], subFile]))
        observation.waitForPendingUpdatesForTesting()
        #expect(observation.debugStreamRestartCount == 2)

        // Retargeting a watched symlink to a file in another directory must refresh watched roots.
        let otherDir = tempDir.appendingPathComponent("retargeted")
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        let otherFile = otherDir.appendingPathComponent("moved.yaml")
        try "moved: true\n".write(to: otherFile, atomically: true, encoding: .utf8)
        let symlinkURL = tempDir.appendingPathComponent("link.yaml")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: sameDirFiles[0])
        #expect(observation.update(urls: [sameDirFiles[0], symlinkURL]))
        observation.waitForPendingUpdatesForTesting()
        let countBeforeRetarget = observation.debugStreamRestartCount

        try FileManager.default.removeItem(at: symlinkURL)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: otherFile)
        #expect(observation.update(urls: [sameDirFiles[0], symlinkURL]))
        observation.waitForPendingUpdatesForTesting()
        #expect(observation.debugStreamRestartCount == countBeforeRetarget + 1)
    }

    @Test
    func projectTreeVisibleRowFlattensLargeExpandedHierarchyDeterministically() {
        let rootURL = URL(fileURLWithPath: "/workspace/large-repo")
        var packages: [FileNode] = []
        for pkg in 0..<20 {
            let pkgURL = rootURL.appendingPathComponent("pkg\(pkg)")
            var children: [FileNode] = []
            for idx in 0..<100 {
                let ext = idx % 2 == 0 ? "go" : "yaml"
                let fileURL = pkgURL.appendingPathComponent("file\(idx).\(ext)")
                children.append(FileNode(url: fileURL, isDirectory: false, children: nil))
            }
            packages.append(FileNode(url: pkgURL, isDirectory: true, children: children))
        }
        let root = FileNode(url: rootURL, isDirectory: true, children: packages)

        // With only root expanded, only root + 20 package dirs are visible (not 2,000 files).
        let collapsedRows = ProjectTreeVisibleRow.flatten(
            root: root,
            expandedDirectoryPaths: [rootURL.path]
        )
        #expect(collapsedRows.count == 21)
        #expect(collapsedRows[0].depth == 0)
        #expect(collapsedRows[0].isExpanded)
        #expect(collapsedRows[1].depth == 1)
        #expect(!collapsedRows[1].isExpanded)

        // Expanding all 20 packages flattens all 2,021 visible rows with exact depths & IDs.
        let allExpanded = Set([rootURL.path] + packages.map(\.url.path))
        let expandedRows = ProjectTreeVisibleRow.flatten(
            root: root,
            expandedDirectoryPaths: allExpanded
        )
        #expect(expandedRows.count == 2_021)
        #expect(expandedRows[2].depth == 2)
        #expect(expandedRows[2].id == rootURL.appendingPathComponent("pkg0/file0.go").standardizedFileURL.path)
    }

    @Test
    func yamlAndGenericHighlightersCoalesceStateRunsInsteadOfFragmentingPerLine() {
        let palette = SyntaxHighlightingPalette(
            base: .dark,
            defaults: SyntaxHighlightingColorOverrides(),
            overrides: nil
        )

        let yamlSource = String(repeating: "key_name: 12345 # comment\n", count: 3_000)
        let yamlStorage = NSTextStorage(string: yamlSource)
        yamlStorage.beginEditing()
        YAMLSyntaxHighlightingAdapter.apply(
            to: yamlStorage,
            palette: palette,
            range: NSRange(location: 0, length: yamlStorage.length)
        )
        yamlStorage.endEditing()

        var yamlStateRuns = 0
        yamlStorage.enumerateAttribute(
            NSAttributedString.Key("macidea.yaml.block-scalar-state"),
            in: NSRange(location: 0, length: yamlStorage.length)
        ) { value, _, _ in
            if value != nil { yamlStateRuns += 1 }
        }
        #expect(yamlStateRuns == 1)

        let goSource = String(repeating: "var counter int = 42\n", count: 3_000)
        let goStorage = NSTextStorage(string: goSource)
        goStorage.beginEditing()
        GenericSyntaxHighlightingAdapter.apply(
            to: goStorage,
            palette: palette,
            range: NSRange(location: 0, length: goStorage.length),
            fileExtension: "go",
            fileName: "large.go"
        )
        goStorage.endEditing()

        var goStateRuns = 0
        goStorage.enumerateAttribute(
            NSAttributedString.Key("macidea.generic.multiline-state"),
            in: NSRange(location: 0, length: goStorage.length)
        ) { value, _, _ in
            if value != nil { goStateRuns += 1 }
        }
        #expect(goStateRuns == 1)
    }

    @Test
    func markdownPreviewWebViewDismantleDetachesScriptHandlerAndReleasesCoordinator() {
        weak var weakCoordinator: MarkdownPreviewWebView.Coordinator?
        let webView: WKWebView
        do {
            let coordinator = MarkdownPreviewWebView.Coordinator()
            weakCoordinator = coordinator
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.add(
                coordinator,
                name: MarkdownPreviewWebView.Coordinator.scrollMessageName
            )
            webView = WKWebView(frame: .zero, configuration: configuration)
            webView.navigationDelegate = coordinator

            MarkdownPreviewWebView.dismantleNSView(webView, coordinator: coordinator)
            #expect(webView.navigationDelegate == nil)
        }
        #expect(weakCoordinator == nil)
        _ = webView
    }

    @Test
    func searchFeatureInvalidateIndexCompletesEvenWhenResetRunsImmediately() async {
        let operations = InvalidationCountingSearchOperations()
        let feature = SearchFeatureModel(operations: operations)
        let workspace = URL(fileURLWithPath: "/tmp/macidea-invalidate-race")
        let rules = SearchVisibilityRules(hiddenDirectoryNames: [], hiddenFilePatterns: [])

        feature.invalidateIndex(at: workspace, visibilityRules: rules)
        // Mirrors AppModel.performCloseProject() calling searchFeatureIfActive?.reset() on the same turn,
        // followed by a fast reopen calling warmIndex on the same workspace.
        feature.reset()
        feature.warmIndex(at: workspace, visibilityRules: rules)

        let invalidated = await operations.invalidatedGate.waitUntilOpen(timeout: .seconds(3))
        let warmed = await operations.warmedGate.waitUntilOpen(timeout: .seconds(3))
        await feature.shutdownWork()
        #expect(invalidated)
        #expect(warmed)
        #expect(operations.recordedEvents == ["invalidate", "warm"])
        #expect(!feature.hasActiveModuleWork)
    }

    @Test
    func projectWindowManagerReleasesLastClosedSessionManager() async {
        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let windowManager = ProjectWindowManager(settings: settings) {
            let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
            container.moduleLifecycleCoordinator.stop()
            return AppModel(settings: settings, services: container.services)
        }
        let windowID = windowManager.initialWindowID
        weak var weakSessions: ProjectSessionManager?
        do {
            let sessions = windowManager.sessions(for: windowID)
            weakSessions = sessions
            windowManager.windowClosed(windowID)
        }
        await windowManager.stopAllSessions()
        #expect(weakSessions == nil)
        // Reading activeSessions after the last window closed must not resurrect the retired windowID.
        _ = windowManager.activeSessions
        #expect(windowManager.windowIDs.isEmpty)
        #expect(windowManager.existingSessions(for: windowID) == nil)
        await windowManager.stopAllSessions()
    }
}

private final class ReclamationTestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    func data(forKey key: String) -> Data? { lock.withLock { values[key] as? Data } }
    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    func string(forKey key: String) -> String? { lock.withLock { values[key] as? String } }
    func stringArray(forKey key: String) -> [String]? { lock.withLock { values[key] as? [String] } }
    func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
}

private final class InvalidationCountingSearchOperations: SearchOperations, @unchecked Sendable {
    let invalidatedGate = TestGate()
    let warmedGate = TestGate()
    private let lock = NSLock()
    private var events: [String] = []

    var recordedEvents: [String] {
        lock.withLock { events }
    }

    func warmSearchIndex(at rootURL: URL, visibilityRules: SearchVisibilityRules) {
        lock.withLock { events.append("warm") }
        warmedGate.open()
    }

    func invalidateSearchIndex(at rootURL: URL, visibilityRules: SearchVisibilityRules) {
        lock.withLock { events.append("invalidate") }
        invalidatedGate.open()
    }

    func search(
        at rootURL: URL,
        query: String,
        options: ProjectSearchOptions,
        visibilityRules: SearchVisibilityRules
    ) -> [FileSearchResult]? { [] }

    func searchEverywhere(
        at rootURL: URL,
        query: String,
        options: ProjectSearchOptions,
        visibilityRules: SearchVisibilityRules
    ) -> SearchEverywhereResults? {
        SearchEverywhereResults(fileMatches: [], contentMatches: [])
    }

    func previewReplacement(
        at rootURL: URL,
        query: String,
        replacement: String,
        options: ProjectSearchOptions,
        paths: [String],
        textOverrides: [String: String],
        visibilityRules: SearchVisibilityRules
    ) -> [ProjectReplacementFile]? { [] }

    func readFile(at rootURL: URL, relativePath: String) -> String? { nil }
    func writeFile(_ text: String, at rootURL: URL, relativePath: String) -> Bool { false }
    func cancelTextPreview(operationID: String) {}
    func textPreview(_ request: ProjectTextPreviewRequest) -> Result<ProjectTextPreview, ProjectSearchFailure> {
        .failure(ProjectSearchFailure(code: "cancelled", message: "cancelled"))
    }
}
