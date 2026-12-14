import AppKit
import Foundation
import SwiftUI
import MacIDEACoreContracts
import MacIDEAModuleAPI
import MacIDEADatabaseModule
import MacIDEASearchModule
import Testing
import WebKit
@testable import MacIDEA

@MainActor
@Suite("Editor memory reclamation and open latency", .serialized)
struct EditorMemoryReclamationAndOpenLatencyTests {
    @Test
    func phase3PreviewGracePressureAndFocusRemount() async throws {
        let (model, settings, _, markdown) = nativePreviewFixture()
        settings.markdownPreviewWidth.select(.narrow)
        let panes = DocumentPreviewPanes(document: markdown, kind: .markdown, mode: .preview,
                                          closePreview: {}) { _, _ in Color.clear }
            .environmentObject(model).environmentObject(settings)
        let host = NSHostingView(rootView: panes)
        let window = nativeHostWindow(host)
        defer { window.contentView = nil; window.close(); model.documentFeature.reset() }
        let original = try await mounted(in: host, WKWebView.self) { !$0.visibleRect.isEmpty }
        model.setProjectSessionActive(false)
        #expect(model.previewActivity == .active && model.idlePreviewTask != nil)
        model.setProjectSessionActive(true)
        model.hibernateBackgroundEditors()
        #expect(!model.suppressIdlePreviews && original.superview != nil)
        model.setProjectSessionActive(false)
        model.hibernateBackgroundEditors()
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while original.navigationDelegate != nil && ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        try #require(original.navigationDelegate == nil, "Background preview remained mounted")
        let pressure = MacMemoryPressureCoordinator(sessions: { [model] }, budget: .shared, trimCore: { _ in })
        pressure.trigger(.critical)
        model.setProjectSessionActive(false)
        model.hibernateBackgroundEditors()
        #expect(model.previewActivity == .critical)
        model.setProjectSessionActive(true)
        let restored = try await mounted(in: host, WKWebView.self) { !$0.visibleRect.isEmpty }
        #expect(restored !== original)
        #expect(settings.markdownPreviewWidth.mode == .narrow)
        #expect(!model.suppressIdlePreviews)
    }

    @Test
    func phase3BackgroundTrimKeepsCurrentAndFocusedEditorsWithDirtyUndo() async throws {
        let (model, _, go, markdown) = nativePreviewFixture()
        let (focused, _, other, readme) = nativePreviewFixture()
        let left = WarmEditorTabs(), right = WarmEditorTabs()
        left.bind(model.id)
        right.bind(focused.id)
        defer { left.retain([]); right.retain([]) }
        let undo = model.services.workspaceTextEditUndoController.sharedUndoManager
        let original = go.text
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: go) { $0.text = original }
        undo.endUndoGrouping()
        go.text = "unsaved"
        for doc in [go, markdown] { left.record(doc, lookup: model.documentFeature.document(withID:)) }
        for doc in [other, readme] { right.record(doc, lookup: focused.documentFeature.document(withID:)) }
        model.setProjectSessionActive(false)
        model.hibernateBackgroundEditors()
        #expect(left.members == [markdown.id])
        #expect(right.members == [readme.id, other.id])
        #expect(go.isDirty && go.text == "unsaved")
        #expect(!focused.services.workspaceTextEditUndoController.sharedUndoManager.canUndo)
        undo.undo()
        #expect(go.text == original)
        await model.shutdownProjectSession()
        await focused.shutdownProjectSession()
    }

    @Test
    func phase3InitialPlainTextHasUniformTextKitAttributes() throws {
        #expect(SparseSyntaxRules(fileName: "notes.txt", fileExtension: "txt") == nil)
        #expect(SparseSyntaxRules(fileName: "CMakeLists.txt", fileExtension: "txt") != nil)
        let source = String(repeating: "if a != b { print(a) }\r\n", count: 800)
        let doc = EditorDocument(url: URL(fileURLWithPath: "/fixture/large.txt"), text: source, modificationDate: nil,
                                 openingScan: EditorBufferScan(text: source))
        let editor = CodeTextView(frame: .zero)
        let font = MacIDEATheme.editorFont(size: 13)
        let palette = CodeEditorPalette.dark
        editor.installInitialBuffer(doc, editorFont: font, palette: palette, isTransparent: false)
        let storage = try #require(editor.textStorage)
        #expect(storage.length == source.utf16.count)
        let range = NSRange(location: 0, length: storage.length)
        var runs = 0
        storage.enumerateAttributes(in: range) { attributes, _, _ in
            runs += 1
            #expect(attributes[.font] as? NSFont == font)
            #expect(attributes[.paragraphStyle] as? NSParagraphStyle == MacIDEATheme.editorParagraphStyle)
            #expect(attributes[.foregroundColor] as? NSColor == palette.text)
            #expect(attributes[.ligature] as? Int == MacIDEATheme.editorLigatureAttribute)
        }
        #expect(runs > 0)
        #expect(editor.currentLineIndex.starts == TextLineIndex(source: source as NSString).starts)
    }

    @Test
    func phase3FusedScanMatchesReferenceAndRejectsBinary() throws {
        for text in ["", "\r", "\n", "a\r\nb\rc\n", "😀\t中\r\n🤝\n", String(repeating: "é", count: 2049)] {
            let scan = try #require(EditorBufferScan(text: text))
            #expect(scan.metrics == MacIDEATextViewportLayout.metrics(of: text))
            #expect(scan.tier == EditorDocumentTier.classify(text: text))
            #expect(scan.endings == EditorLineEndingCounts(text))
            #expect(scan.lineIndex.starts == TextLineIndex(source: text as NSString).starts)
            #expect(scan.lineIndex.textLength == text.utf16.count)
        }
        for value in 0...127 {
            let text = String(UnicodeScalar(value)!)
            #expect((EditorBufferScan(text: text) != nil) == WorkspaceTextFilePolicy.isPlainText(text))
        }
    }

    @Test
    func phase3WorkspaceReadChecksCanonicalTargetBeforeDecodingAndPrefetch() async throws {
        let (model, settings, _, _) = nativePreviewFixture()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = dir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        model.openProjectDirectly(root)
        await model.awaitModuleRuntimeShutdown()
        func open(_ url: URL) async {
            await model.documentFeature.openFileAsync(url, isReadOnly: false, displayPath: nil, activateWhenReady: true)
        }
        let source = "北京\r\n大海\n"
        for encoding in [EditorFileEncoding.utf8, .utf8BOM, .utf16, .gb18030] {
            settings.editorDefaultEncoding = encoding == .gb18030 ? .gb18030 : .utf8
            let url = root.appendingPathComponent(encoding.rawValue + ".txt")
            try #require(EditorFileEncoding.encode(source, encoding: encoding)).write(to: url)
            await open(url)
            let doc = try #require(model.openDocuments.first { $0.url == url })
            #expect(doc.text == source && doc.fileEncoding == encoding)
            #expect(doc.openingScan?.endings == EditorLineEndingCounts(source))
            doc.text += "x"
            #expect(doc.openingScan == nil)
        }
        settings.editorDefaultEncoding = .utf8
        let invalid = root.appendingPathComponent("binary.txt")
        try Data([65, 0, 66]).write(to: invalid)
        await open(invalid)
        #expect(!model.openDocuments.contains { $0.url == invalid })
        let large = root.appendingPathComponent("large.txt")
        let line = String(repeating: "x", count: 1023) + "\n"
        let data = Data(String(repeating: line, count: 20 * 1024 + 1).utf8)
        try await Task.detached { try data.write(to: large) }.value
        let outside = dir.appendingPathComponent("repo-other.txt")
        try FileManager.default.linkItem(at: large, to: outside)
        let escape = root.appendingPathComponent("escape.txt")
        try FileManager.default.createSymbolicLink(at: escape, withDestinationURL: outside)
        await open(escape)
        #expect(!model.openDocuments.contains { $0.url == escape })
        let host = NSHostingView(rootView: EditorAreaView()
            .environmentObject(model).environmentObject(settings)
            .environmentObject(model.editorChrome).environmentObject(model.editorDiagnosticsStore))
        let window = nativeHostWindow(host)
        defer { window.contentView = nil; window.close() }
        let native = try await mounted(in: host, CodeTextView.self) { $0.isActiveInPane }
        await open(large)
        let virtual = try #require(model.activeDocument)
        let handle = try #require(virtual.documentTier.virtualHandle)
        #expect(virtual.firstVirtualPage?.count == VirtualizedDocumentBridge.pageSize)
        _ = try await mounted(in: host, VirtualizedDocumentNSView.self) { $0.hasFirstPage(handle: handle, minimumLines: 60) }
        #expect(native.window === window)
        #expect(!native.isActiveInPane)
        await model.shutdownProjectSession()
    }

    @Test
    func phase3SnapshotDefersToolchainAndSwitchResetsWorkers() async throws {
        let (model, _, _, _) = nativePreviewFixture()
        let reset = TestGate()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["go.mod", "Cargo.toml"].map { root.appendingPathComponent($0) }
        for file in files { try Data().write(to: file) }
        model.openProjectDirectly(root)
        await model.awaitModuleRuntimeShutdown()
        await model.loadProjectServices(at: root, files: files, snapshotID: UUID())
        #expect(model.goRefreshTask == nil && model.cargoRefreshTask == nil)
        #expect(!model.isGoActivating && !model.isCargoActivating)
        model.services.resetPluginWorkers = { reset.open() }
        let next = root.appendingPathComponent("next", isDirectory: true)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: true)
        model.openProjectDirectly(next)
        await model.awaitModuleRuntimeShutdown()
        #expect(reset.isOpen)
        await model.shutdownProjectSession()
    }

    @Test
    func phase3SnapshotUsesTreeURLsAndPreservesWireOrder() throws {
        let payload = """
        {"root":{"name":"repo","path":"","isDirectory":true,"children":[
          {"name":"go.mod","path":"go.mod","isDirectory":false},
          {"name":"Cargo.toml","path":"Cargo.toml","isDirectory":false}
        ]},"files":["go.mod","Cargo.toml"]}
        """
        let root = URL(fileURLWithPath: "/repo", isDirectory: true)
        let wire = try JSONDecoder().decode(RustCoreBridge.WorkspaceSnapshotPayload.self, from: Data(payload.utf8))
        let snapshot = wire.makeSnapshot(at: root, canonicalRootPath: "/physical")
        let children = try #require(snapshot.root.children)
        #expect(snapshot.files == children.map(\.url))
        #expect(snapshot.hasGoManifest && snapshot.hasCargoManifest)
        #expect(snapshot.treeURLsByPath["/physical/go.mod"] == children.first?.url)
    }

    @Test
    func phase2ReservationsKeepEvictingBytesAndViewsCharged() throws {
        let budget = GlobalWarmEditorBudgetArbiter()
        let first = UUID(), second = UUID()
        let bytes = 24 * 1024 * 1024 / 16
        for _ in 0..<16 {
            let id = UUID()
            #expect(budget.reserve(sessionID: first, documentID: id, utf8Bytes: bytes).isEmpty)
            #expect(budget.commit(sessionID: first, documentID: id))
        }
        let candidate = UUID()
        let victim = try #require(budget.reserve(sessionID: second, documentID: candidate, utf8Bytes: bytes).first)
        #expect(budget.warmEditorBytes == 24 * 1024 * 1024)
        #expect(budget.warmEditorViews == 16)
        #expect(!budget.commit(sessionID: second, documentID: candidate))
        let competing = UUID()
        _ = budget.reserve(sessionID: first, documentID: competing, utf8Bytes: 1)
        #expect(!budget.commit(sessionID: first, documentID: competing))
        budget.acknowledgeEviction(victim)
        _ = budget.reserve(sessionID: second, documentID: candidate, utf8Bytes: bytes)
        #expect(budget.warmEditorViews == 16)
        budget.cancelReservation(sessionID: second, documentID: candidate)
        #expect(budget.warmEditorViews == 15)
        #expect(budget.warmEditorBytes == 15 * bytes)
    }

    @Test
    func phase2DelayedNativeDisposalRetriesOnlyTheCurrentDocument() async throws {
        let budget = GlobalWarmEditorBudgetArbiter(byteLimit: 8, viewLimit: 2)
        let first = WarmEditorTabs(budget: budget)
        let second = WarmEditorTabs(budget: budget)
        let docs = (0..<4).map {
            EditorDocument(url: URL(fileURLWithPath: "/fixture/\($0).txt"), text: "abcd", modificationDate: nil)
        }
        first.record(docs[0]) { _ in nil }
        first.mountedEditor(docs[0].id)
        first.record(docs[1]) { _ in nil }
        second.record(docs[2]) { _ in nil }
        second.record(docs[3]) { _ in nil }
        #expect(budget.warmEditorBytes == 8 && budget.warmEditorViews == 2)
        #expect(second.members.isEmpty)
        first.dismantledEditor(docs[0].id)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while second.members.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(second.members == [docs[3].id])
        #expect(first.members == [docs[1].id])
        #expect(budget.warmEditorBytes == 8 && budget.warmEditorViews == 2)
    }

    @Test
    func phase2PressureTrimsOnlyBackgroundAndPreservesWindowUndoOwnership() async {
        let (first, _, go, markdown) = nativePreviewFixture()
        let (second, _, otherGo, otherMarkdown) = nativePreviewFixture()
        let budget = GlobalWarmEditorBudgetArbiter(viewLimit: 3)
        let left = WarmEditorTabs(budget: budget), right = WarmEditorTabs(budget: budget)
        left.bind(first.id)
        right.bind(second.id)
        for doc in [go, markdown] { left.record(doc, lookup: first.documentFeature.document(withID:)) }
        for doc in [otherGo, otherMarkdown] { right.record(doc, lookup: second.documentFeature.document(withID:)) }
        #expect(left.members == [markdown.id])
        #expect(right.members.count == 2)
        #expect(first.services.workspaceTextEditUndoController.sharedUndoManager !==
            second.services.workspaceTextEditUndoController.sharedUndoManager)
        var trims: [Bool] = []
        second.setProjectSessionActive(false)
        let pressure = MacMemoryPressureCoordinator(sessions: { [first, second] }, budget: budget,
                                                    trimCore: { trims.append($0) })
        pressure.trigger(.warning)
        #expect(right.members == [otherMarkdown.id])
        #expect(!second.suppressIdlePreviews)
        pressure.trigger(.critical)
        #expect(trims == [false, true])
        #expect(!first.suppressIdlePreviews && second.suppressIdlePreviews)
        second.setProjectSessionActive(true)
        #expect(!second.suppressIdlePreviews)
        await second.shutdownProjectSession()
        await first.shutdownProjectSession()
    }

    @Test
    func phase2IdleDatabaseStaysAsleepWhenProjectRegainsFocus() async throws {
        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let model = AppModel(settings: settings, services: MacServiceContainer(store: store, settings: settings).services)
        let runtime = model.services.moduleRuntime
        let lifecycle = model.services.moduleLifecycleCoordinator
        try await runtime.setEnabled(true, for: .database)
        await model.activateDatabaseModule()
        #expect(model.isDatabaseModuleActive && model.selectedSidebar == .database)

        lifecycle.start()
        model.setProjectSessionActive(false)
        await lifecycle.evaluate(now: .distantFuture)
        #expect(try runtime.snapshot(for: .database).state == .sleeping)
        #expect(model.selectedSidebar == .project)
        // Check the wake queue before focus can dispatch any asynchronous activation.
        #expect(!model.sleptModules.contains(.database))
        model.setProjectSessionActive(true)
        #expect(model.selectedSidebar == .project && !model.isDatabaseModuleActive)
        #expect(try runtime.snapshot(for: .database).state == .sleeping)

        await model.activateDatabaseModule()
        #expect(model.isDatabaseModuleActive && model.selectedSidebar == .database)
        await model.shutdownProjectSession()
    }

    @Test
    func phase2IndexFocusClearsOnBlurAndSurvivesLateSiblingBlur() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let left = root.appendingPathComponent("left", isDirectory: true)
        let right = root.appendingPathComponent("right", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for url in [left, right] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let (first, _, _, _) = nativePreviewFixture()
        let (second, _, _, _) = nativePreviewFixture()
        var updates: [URL?] = []
        first.services.updateIndexFocus = { updates.append($0) }
        second.services.updateIndexFocus = { updates.append($0) }
        second.setProjectSessionActive(false)
        first.openProjectDirectly(left)
        second.openProjectDirectly(right)
        first.setProjectSessionActive(false)
        #expect(updates == [left, nil])

        first.setProjectSessionActive(true)
        second.setProjectSessionActive(true)
        first.setProjectSessionActive(false)
        #expect(updates == [left, nil, left, right])
        second.setProjectSessionActive(false)
        #expect(updates == [left, nil, left, right, nil])
        await first.shutdownProjectSession()
        await second.shutdownProjectSession()
    }

    @Test
    func phase2VisibleDatabaseShutdownKeepsOutgoingViewReadable() async throws {
        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let model = AppModel(settings: settings, services: MacServiceContainer(store: store, settings: settings).services)
        try await model.services.moduleRuntime.setEnabled(true, for: .database)
        await model.activateDatabaseModule()
        try #require(model.isDatabaseModuleActive && model.selectedSidebar == .database)
        let outgoing = model.databaseFeature
        let host = NSHostingView(rootView: DatabaseWorkspaceView().environmentObject(model).environmentObject(settings))
        let window = nativeHostWindow(host)
        defer { window.contentView = nil; window.close() }
        await model.shutdownProjectSession()
        host.layoutSubtreeIfNeeded()
        #expect(!model.isDatabaseModuleActive)
        #expect(model.databaseFeature === outgoing)
        #expect(!outgoing.hasActiveModuleWork)
        #expect(model.services.moduleLifecycleCoordinator.isStopped)
    }

    @Test
    func phase2OnlyMatchingWireAcknowledgementClearsLightweightResync() throws {
        let document = EditorDocument(url: URL(fileURLWithPath: "/fixture/main.go"), text: "a", modificationDate: nil)
        document.tracksIncrementalLanguageServerDelta = false
        #expect(document.applyLiveEditorEdit(replacedRange: NSRange(location: 1, length: 0), replacement: "b"))
        #expect(document.takePendingLanguageServerChanges().isEmpty)
        let receipt = LanguageSyncReceipt(revision: document.bufferRevision, sessionID: "current", generation: 2,
                                          needsForce: document.requiresFullLanguageServerResync)
        let sent = LanguageServerDocumentSync(documentVersion: 2, changed: true)
        receipt.apply(.success(.init(documentVersion: 1, changed: true, wireApplied: false)),
                      to: document, currentID: "current", currentGeneration: 2)
        #expect(document.requiresFullLanguageServerResync)
        receipt.apply(.success(sent), to: document, currentID: "new", currentGeneration: 2)
        receipt.apply(.success(sent), to: document, currentID: "current", currentGeneration: 3)
        #expect(document.requiresFullLanguageServerResync && !document.tracksIncrementalLanguageServerDelta)
        receipt.apply(.success(sent), to: document, currentID: "current", currentGeneration: 2)
        #expect(!document.requiresFullLanguageServerResync && document.tracksIncrementalLanguageServerDelta)
        document.tracksIncrementalLanguageServerDelta = false
        _ = document.applyLiveEditorEdit(replacedRange: NSRange(location: 0, length: 1), replacement: "c")
        receipt.apply(.success(sent), to: document, currentID: "current", currentGeneration: 2)
        #expect(document.requiresFullLanguageServerResync)
        let old = try JSONDecoder().decode(RustCoreBridge.LspSyncDocumentPayload.self,
            from: Data(#"{"documentVersion":1,"changed":true}"#.utf8))
        #expect(old.wireApplied)
    }

    @Test
    func phase2WorkspaceSnapshotCapAndMutationLease() async throws {
        let (model, _, document, _) = nativePreviewFixture()
        #expect(WorkspaceTextEditUndoController.snapshotByteLimit == 32 * 1024 * 1024)
        let undo = UndoManager()
        undo.groupsByEvent = false
        let controller = WorkspaceTextEditUndoController(undoManager: undo,
            coordinator: model.services.workspaceTextEditCoordinator,
            operations: model.services.workspaceTextEditFileOperations, snapshotByteLimit: 350)
        controller.configure(documents: { [document] }, willMutate: { _ in }, didMutate: { _ in },
                             notifyFailure: { Issue.record(Comment(rawValue: $0)) })
        let lease = try #require(document.acquireSynchronousBufferMutationLease())
        model.setProjectSessionActive(false)
        #expect(try model.services.moduleRuntime.snapshot(for: .search).activity.activeLeaseCount > 0)
        document.releaseMutationLease(lease)
        let text = String(repeating: "x", count: 100)
        for suffix in ["a", "b", "c"] {
            let edit = WorkspaceTextEdit(path: "main.go", sourceText: document.text,
                                         replacementText: text + suffix, sourceIdentity: "")
            let result = controller.applyOpenDocumentEdits([edit], at: document.url.deletingLastPathComponent(),
                expectedBuffers: [document.url: WorkspaceTextEditBufferSnapshot(document)])
            #expect(result.state == .applied)
            #expect(controller.snapshotBytes <= 350)
        }
        #expect(controller.snapshotBytes == 303)
        #expect(controller.undo())
        #expect(document.text == text + "b")
        #expect(!controller.canUndo)
        controller.reset()
        #expect(controller.snapshotBytes == 0)
        await model.shutdownProjectSession()
    }

    @Test
    func phase2RestoreOnlyReadsSelectedTabAndKeepsPaths() async throws {
        let store = ReclamationTestKeyValueStore()
        let settings = AppSettings(store: store)
        let model = AppModel(settings: settings, services:
            MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["one.txt", "two.txt"].map { root.appendingPathComponent($0) }
        try "selected".write(to: files[1], atomically: true, encoding: .utf8)
        model.openProjectDirectly(root)
        await model.awaitModuleRuntimeShutdown()
        await model.restoreEditorTabs(WorkspaceSession(openPaths: files.map(\.path),
            activePath: files[1].path, selectedSidebar: "project"), availableFiles: files)
        #expect(model.openDocuments.count == 1)
        #expect(model.activeDocument?.text == "selected")
        #expect(model.sessionDocumentStates.map(\.url) == files)
        try "loaded later".write(to: files[0], atomically: true, encoding: .utf8)
        await model.documentFeature.openFileAsync(files[0], isReadOnly: false, displayPath: nil, activateWhenReady: true)
        #expect(model.activeDocument?.text == "loaded later")
        #expect(model.deferredTabs.isEmpty)
        #expect(model.editorTabItems.count == 2)
        await model.shutdownProjectSession()
    }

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
