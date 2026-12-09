import AppKit
import Combine
import Foundation
import Testing
@testable import MacIDEA

@Suite("JSON folding & expand performance")
struct JSONFoldingPerformanceTests {
    @Test
    func foldVisibilitySnapshotHandles40kLineNestedSwaggerJSONWithinBudget() throws {
        // Synthetic 40,005-line / 10,002-region nested Swagger-like JSON fixture
        // (2,500 endpoints x 16 lines and 4 nested folds each, plus root + paths).
        let pathCount = 2_500
        var lines: [String] = []
        lines.reserveCapacity(pathCount * 16 + 8)
        lines.append("{")
        lines.append("  \"openapi\": \"3.0.3\",")
        lines.append("  \"paths\": {")
        for index in 0..<pathCount {
            let comma = index + 1 < pathCount ? "," : ""
            lines.append("    \"/v1/resource/\(index)\": {")
            lines.append("      \"get\": {")
            lines.append("        \"summary\": \"Fetch resource \(index)\",")
            lines.append("        \"operationId\": \"getResource\(index)\",")
            lines.append("        \"tags\": [")
            lines.append("          \"core\",")
            lines.append("          \"v1\"")
            lines.append("        ],")
            lines.append("        \"responses\": {")
            lines.append("          \"200\": \"ok\",")
            lines.append("          \"400\": \"bad\",")
            lines.append("          \"404\": \"missing\",")
            lines.append("          \"500\": \"error\"")
            lines.append("        }")
            lines.append("      }")
            lines.append("    }\(comma)")
        }
        lines.append("  }")
        lines.append("}")
        let source = (lines.joined(separator: "\n") + "\n") as NSString
        let lineIndex = TextLineIndex(source: source)
        let totalLines = lineIndex.lineCount
        #expect(totalLines == 40_005)

        func makeRegion(_ kind: JavaFoldKind, startLine: Int, endLine: Int, summary: String) -> JavaFoldRegion {
            let hiddenStart = lineIndex.characterOffset(forLine: startLine + 1)
            let hiddenEnd = lineIndex.characterOffset(forLine: endLine)
            return JavaFoldRegion(
                kind: kind,
                startLine: startLine,
                endLine: endLine,
                hiddenRange: NSRange(location: hiddenStart, length: hiddenEnd - hiddenStart),
                summary: summary
            )
        }

        var regions: [JavaFoldRegion] = []
        regions.reserveCapacity(pathCount * 4 + 2)
        let rootRegion = makeRegion(.object, startLine: 0, endLine: totalLines - 1, summary: "{ 2 keys }")
        let pathsRegion = makeRegion(.object, startLine: 2, endLine: totalLines - 2, summary: "{ \(pathCount) keys }")
        regions.append(rootRegion)
        regions.append(pathsRegion)
        for index in 0..<pathCount {
            let base = 3 + index * 16
            regions.append(makeRegion(.object, startLine: base, endLine: base + 15, summary: "{ 1 key }"))
            regions.append(makeRegion(.object, startLine: base + 1, endLine: base + 14, summary: "{ 4 keys }"))
            regions.append(makeRegion(.array, startLine: base + 4, endLine: base + 7, summary: "[ 2 items ]"))
            regions.append(makeRegion(.object, startLine: base + 8, endLine: base + 13, summary: "{ 4 keys }"))
        }
        #expect(regions.count == 10_002)

        // Verify stored `id` stays deterministic and matches expected format.
        #expect(rootRegion.id == "object:0:\(totalLines - 1)")

        let allIDs = Set(regions.map(\.id))
        let singleEndpoint = regions[2 + 12 * 4] // endpoint #12

        let initialSnapshot = FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: [],
            lineIndex: lineIndex
        )
        let collapseAllSnapshot = FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: allIDs,
            lineIndex: lineIndex
        )
        let singleToggleSnapshot = FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: [singleEndpoint.id],
            lineIndex: lineIndex
        )
        let expandAllSnapshot = FoldVisibilitySnapshot.build(
            regions: regions,
            collapsedIDs: [],
            lineIndex: lineIndex
        )

        // Initial & Expand All: every region visible, zero hidden lines.
        #expect(initialSnapshot.visibleFoldRegions.count == 10_002)
        #expect(initialSnapshot.visibleCollapsedRegions.isEmpty)
        #expect(initialSnapshot.mergedHiddenLineRanges.isEmpty)
        #expect(expandAllSnapshot == initialSnapshot)

        // Collapse All: only the outermost root fold remains visible and merged into 1 range.
        #expect(collapseAllSnapshot.visibleFoldRegions.count == 1)
        #expect(collapseAllSnapshot.visibleFoldRegions.first?.id == rootRegion.id)
        #expect(collapseAllSnapshot.visibleCollapsedRegions.count == 1)
        #expect(collapseAllSnapshot.visibleCollapsedRegions.first?.id == rootRegion.id)
        #expect(collapseAllSnapshot.mergedCollapsedCharRanges.count == 1)
        #expect(collapseAllSnapshot.mergedHiddenLineRanges == [1...(totalLines - 2)])
        #expect(!collapseAllSnapshot.isLineHidden(0))
        #expect(collapseAllSnapshot.isLineHidden(1))
        #expect(collapseAllSnapshot.isLineHidden(totalLines - 2))
        #expect(!collapseAllSnapshot.isLineHidden(totalLines - 1))
        #expect(collapseAllSnapshot.nextVisibleLine(from: 1) == totalLines - 1)
        #expect(collapseAllSnapshot.previousVisibleLine(from: totalLines - 2) == 0)
        #expect(collapseAllSnapshot.visibleFoldByStartLine[0]?.id == rootRegion.id)

        // Single nested toggle: hides only its 3 inner child folds and interior lines.
        #expect(singleToggleSnapshot.visibleCollapsedRegions.count == 1)
        #expect(singleToggleSnapshot.visibleFoldRegions.count == regions.count - 3)
        #expect(!singleToggleSnapshot.isLineHidden(singleEndpoint.startLine))
        #expect(singleToggleSnapshot.isLineHidden(singleEndpoint.startLine + 1))
        #expect(singleToggleSnapshot.isLineHidden(singleEndpoint.endLine - 1))
        #expect(!singleToggleSnapshot.isLineHidden(singleEndpoint.endLine))
        #expect(singleToggleSnapshot.nextVisibleLine(from: singleEndpoint.startLine + 1) == singleEndpoint.endLine)
    }

    @Test
    func textLineIndexChunkedScanMatchesTerminatorsAcross4096ChunkBoundary() {
        // Place CRLF straddling 4095/4096, standalone CR straddling 8191/8192, and trailing CR at EOF.
        let padA = String(repeating: "a", count: 4_095)
        let padB = String(repeating: "b", count: 4_094) // 4095 + 2 ("\r\n") + 4094 = 8191
        let text = padA + "\r\n" + padB + "\r" + "tail\nlast\r"
        let ns = text as NSString
        let index = TextLineIndex(source: ns)

        // Line 0: [0, 4097) (4095 'a' + "\r\n")
        // Line 1: [4097, 8192) (4094 'b' + "\r")
        // Line 2: [8192, 8197) ("tail\n")
        // Line 3: [8197, 8202) ("last\r")
        #expect(index.lineCount == 4)
        #expect(index.characterOffset(forLine: 0) == 0)
        #expect(index.characterOffset(forLine: 1) == 4_097)
        #expect(index.characterOffset(forLine: 2) == 8_192)
        #expect(index.characterOffset(forLine: 3) == 8_197)
        #expect(index.lineNumber(at: 4_095) == 0)
        #expect(index.lineNumber(at: 4_096) == 0)
        #expect(index.lineNumber(at: 4_097) == 1)
        #expect(index.lineNumber(at: 8_191) == 1)
        #expect(index.lineNumber(at: 8_192) == 2)
        #expect(index.lineNumber(at: 8_197) == 3)
    }

    @MainActor
    @Test
    func nullGlyphFoldingCollapsesAndExpandsRootAndNestedJSONAndKeepsHitTargetsAccurate() throws {
        let json = """
        {
          "server": {
            "host": "127.0.0.1",
            "ports": [
              8080,
              8443
            ]
          },
          "enabled": true
        }
        """ + "\n"

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        let textView = CodeTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.layoutManager?.delegate = textView
        textView.string = json
        textView.rebuildLineIndex()
        scrollView.documentView = textView

        let defaultGutterLayout = EditorGutterLayout(lineNumberTextWidth: 0)
        let gutter = LineNumberGutterView(frame: NSRect(x: 0, y: 0, width: defaultGutterLayout.width, height: 320))
        gutter.attach(textView: textView, scrollView: scrollView)
        defer {
            gutter.teardown()
            textView.teardown()
        }

        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        layoutManager.ensureLayout(for: textContainer)

        let lineIndex = textView.currentLineIndex
        func fold(_ kind: JavaFoldKind, start: Int, end: Int, summary: String) -> JavaFoldRegion {
            let hiddenStart = lineIndex.characterOffset(forLine: start + 1)
            let hiddenEnd = lineIndex.characterOffset(forLine: end)
            return JavaFoldRegion(
                kind: kind,
                startLine: start,
                endLine: end,
                hiddenRange: NSRange(location: hiddenStart, length: hiddenEnd - hiddenStart),
                summary: summary
            )
        }

        // Lines:
        // 0: {
        // 1:   "server": {
        // 2:     "host": "127.0.0.1",
        // 3:     "ports": [
        // 4:       8080,
        // 5:       8443
        // 6:     ]
        // 7:   },
        // 8:   "enabled": true
        // 9: }
        let rootFold = fold(.object, start: 0, end: 9, summary: "{ 2 keys }")
        let serverFold = fold(.object, start: 1, end: 7, summary: "{ 2 keys }")
        let portsFold = fold(.array, start: 3, end: 6, summary: "[ 2 items ]")
        let regions = [rootFold, serverFold, portsFold]

        let rootCloseOffset = lineIndex.characterOffset(forLine: 9)
        let serverCloseOffset = lineIndex.characterOffset(forLine: 7)
        let unfoldedRootCloseY = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: rootCloseOffset),
            effectiveRange: nil
        ).minY
        let unfoldedServerCloseY = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: serverCloseOffset),
            effectiveRange: nil
        ).minY

        func apply(collapsed: Set<String>) {
            let snapshot = FoldVisibilitySnapshot.build(
                regions: regions,
                collapsedIDs: collapsed,
                lineIndex: lineIndex
            )
            textView.updateFolds(regions: regions, collapsedIDs: collapsed, snapshot: snapshot, onToggle: { _ in })
            gutter.updateFoldRegions(regions, collapsedIDs: collapsed, snapshot: snapshot, onToggle: { _ in })
        }

        // 1. Collapse nested `server` object.
        apply(collapsed: [serverFold.id])
        let hostOffset = lineIndex.characterOffset(forLine: 2)
        let hostGlyph = layoutManager.glyphIndexForCharacter(at: hostOffset)
        #expect(layoutManager.propertyForGlyph(at: hostGlyph).contains(.null))
        #expect(layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: hostOffset, effectiveRange: nil) as? NSColor == .clear)

        let serverCloseRect = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: serverCloseOffset),
            effectiveRange: nil
        )
        #expect(serverCloseRect.height > 0)
        #expect(serverCloseRect.minY < unfoldedServerCloseY)

        // Summary pill & gutter fold chevron hit-testing on the collapsed `server` line.
        let serverPillRect = try #require(textView.foldSummaryRect(for: serverFold))
        let serverPillCenter = NSPoint(x: serverPillRect.midX, y: serverPillRect.midY)
        #expect(textView.foldSummaryRegion(at: serverPillCenter)?.id == serverFold.id)

        let serverLineRect = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: lineIndex.characterOffset(forLine: 1)),
            effectiveRange: nil
        )
        let foldLaneMidX = (defaultGutterLayout.foldRange.lowerBound + defaultGutterLayout.foldRange.upperBound) / 2
        let serverChevronPoint = NSPoint(
            x: foldLaneMidX,
            y: serverLineRect.midY + textView.textContainerOrigin.y - scrollView.documentVisibleRect.minY
        )
        #expect(gutter.foldRegion(at: serverChevronPoint)?.id == serverFold.id)

        // Visible uncollapsed character ranges must exclude the collapsed interior.
        let uncollapsedWhileServerFolded = textView.visibleUncollapsedCharacterRanges()
        #expect(!uncollapsedWhileServerFolded.contains { NSLocationInRange(hostOffset, $0) })

        // 2. Collapse All (root + nested + array).
        apply(collapsed: Set(regions.map(\.id)))
        let rootLineRect = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: 0),
            effectiveRange: nil
        )
        let rootCloseCollapsedRect = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: rootCloseOffset),
            effectiveRange: nil
        )
        #expect(rootCloseCollapsedRect.height > 0)
        #expect(rootCloseCollapsedRect.minY == rootLineRect.maxY)
        #expect(rootCloseCollapsedRect.minY < unfoldedRootCloseY)

        let rootPillRect = try #require(textView.foldSummaryRect(for: rootFold))
        #expect(textView.foldSummaryRegion(at: NSPoint(x: rootPillRect.midX, y: rootPillRect.midY))?.id == rootFold.id)
        let rootChevronPoint = NSPoint(
            x: foldLaneMidX,
            y: rootLineRect.midY + textView.textContainerOrigin.y - scrollView.documentVisibleRect.minY
        )
        #expect(gutter.foldRegion(at: rootChevronPoint)?.id == rootFold.id)

        // 3. Expand root while keeping nested `server` collapsed — boundary newline must regenerate cleanly.
        apply(collapsed: [serverFold.id])
        let enabledOffset = lineIndex.characterOffset(forLine: 8)
        let enabledRect = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: enabledOffset),
            effectiveRange: nil
        )
        let serverCloseAfterRootExpand = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: serverCloseOffset),
            effectiveRange: nil
        )
        #expect(serverCloseAfterRootExpand.height > 0)
        #expect(enabledRect.height > 0)
        #expect(enabledRect.minY >= serverCloseAfterRootExpand.maxY)

        // 4. Expand All — restores all glyphs, clears temporary attributes, restores geometry.
        apply(collapsed: [])
        #expect(!layoutManager.propertyForGlyph(at: layoutManager.glyphIndexForCharacter(at: hostOffset)).contains(.null))
        #expect(layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: hostOffset, effectiveRange: nil) == nil)
        let restoredRootCloseY = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: rootCloseOffset),
            effectiveRange: nil
        ).minY
        #expect(restoredRootCloseY == unfoldedRootCloseY)
    }

    @Test
    func syntaxHighlighterTargetRangeCapsOversizedSingleLineMinifiedJSON() {
        let minified = "{\"items\":[" + String(repeating: "{\"k\":1},", count: 25_000) + "{\"k\":2}]}"
        let ns = minified as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let viewport = NSRange(location: 50_000, length: 256)

        let target = SyntaxHighlighter.targetRange(for: viewport, in: ns, limit: fullRange)

        #expect(target.location <= viewport.location)
        #expect(NSMaxRange(target) >= NSMaxRange(viewport))
        #expect(target.length <= SyntaxHighlighter.maximumLineExpansionCharacters + viewport.length + 2_048)
        #expect(target.length < ns.length / 4)
    }

    @Test
    func subtractRangesHandlesDisjointPartialAndAdjacentIntervals() {
        let result = CodeTextView.subtractRanges(
            [NSRange(location: 0, length: 100)],
            minus: [
                NSRange(location: 10, length: 20),
                NSRange(location: 50, length: 15),
                NSRange(location: 90, length: 20)
            ]
        )
        #expect(result == [
            NSRange(location: 0, length: 10),
            NSRange(location: 30, length: 20),
            NSRange(location: 65, length: 25)
        ])
        #expect(CodeTextView.subtractRanges([NSRange(location: 10, length: 20)], minus: [NSRange(location: 0, length: 50)]).isEmpty)
    }

    @MainActor
    @Test
    func foldRequestDispatchUsesPassthroughSubjectWithoutPublishingAppModelObjectWillChange() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-fold-dispatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appendingPathComponent("sample.json")
        let source = "{\n  \"a\": 1,\n  \"b\": 2\n}\n"
        try source.write(to: fileURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONFoldingPerfKeyValueStore()
        let settings = AppSettings(store: store)
        let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
        let model = AppModel(settings: settings, services: services)
        model.openProjectDirectly(tempDir)
        defer { model.closeProject() }

        await model.documentFeature.openFileAsync(
            fileURL,
            isReadOnly: false,
            displayPath: nil,
            activateWhenReady: true
        )
        let document = try #require(model.activeDocument)

        let textView = CodeTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.layoutManager?.delegate = textView
        textView.string = source
        textView.rebuildLineIndex()
        defer { textView.teardown() }

        let coordinator = CodeEditorView.Coordinator(
            document: document,
            model: model,
            markdownScrollPosition: nil,
            viewportStore: EditorViewportStore()
        )
        defer { coordinator.cancelBackgroundWorkForDeactivation() }
        coordinator.textView = textView
        let rootFold = JavaFoldRegion(
            kind: .object,
            startLine: 0,
            endLine: 3,
            hiddenRange: NSRange(location: 2, length: (source as NSString).length - 4),
            summary: "{ 2 keys }"
        )
        coordinator.foldRegions = [rootFold]
        coordinator.bindFoldRequestsIfNeeded(model: model)

        var objectWillChangeCount = 0
        let cancellable = model.objectWillChange.sink { _ in
            objectWillChangeCount += 1
        }
        defer { cancellable.cancel() }

        model.requestEditorFold(.collapseAll)
        #expect(coordinator.collapsedFoldIDs == [rootFold.id])
        #expect(objectWillChangeCount == 0)

        model.requestEditorFold(.expandAll)
        #expect(coordinator.collapsedFoldIDs.isEmpty)
        #expect(objectWillChangeCount == 0)
    }

    @Test
    func delimitedFoldClosingLineKeepsSubsequentFoldVisible() {
        let source = """
        if flag {
          step1()
          if inner {
            step2()
          }
        } else {
          step3()
        }
        """ + "\n"
        let ns = source as NSString
        let lineIndex = TextLineIndex(source: ns)

        func makeDelimitedFold(start: Int, end: Int, summary: String) -> JavaFoldRegion {
            let hiddenStart = lineIndex.characterOffset(forLine: start + 1)
            let hiddenEnd = lineIndex.characterOffset(forLine: end)
            return JavaFoldRegion(
                kind: .block,
                startLine: start,
                endLine: end,
                hiddenRange: NSRange(location: hiddenStart, length: hiddenEnd - hiddenStart),
                summary: summary
            )
        }

        // Line 0..5 (`if flag { ... }`), nested line 2..4 (`if inner { ... }`), sibling line 5..7 (`} else { ... }`)
        let firstIf = makeDelimitedFold(start: 0, end: 5, summary: "{ ... }")
        let innerIf = makeDelimitedFold(start: 2, end: 4, summary: "{ ... }")
        let elseBlock = makeDelimitedFold(start: 5, end: 7, summary: "{ ... }")

        let snapshot = FoldVisibilitySnapshot.build(
            regions: [firstIf, innerIf, elseBlock],
            collapsedIDs: [firstIf.id],
            lineIndex: lineIndex
        )

        #expect(snapshot.isLineHidden(1))
        #expect(snapshot.isLineHidden(4))
        #expect(!snapshot.isLineHidden(5))
        #expect(snapshot.visibleFoldByStartLine[0]?.id == firstIf.id)
        #expect(snapshot.visibleFoldByStartLine[2] == nil)
        #expect(snapshot.visibleFoldByStartLine[5]?.id == elseBlock.id)
        #expect(snapshot.visibleFoldRegions.map(\.id) == [firstIf.id, elseBlock.id])
    }

    @MainActor
    @Test
    func pendingFoldRequestReplaysWhenCoordinatorBindsAfterDispatch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-fold-replay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appendingPathComponent("sample.json")
        let source = "{\n  \"a\": 1,\n  \"b\": 2\n}\n"
        try source.write(to: fileURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONFoldingPerfKeyValueStore()
        let settings = AppSettings(store: store)
        let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
        let model = AppModel(settings: settings, services: services)
        model.openProjectDirectly(tempDir)
        defer { model.closeProject() }

        await model.documentFeature.openFileAsync(
            fileURL,
            isReadOnly: false,
            displayPath: nil,
            activateWhenReady: true
        )
        let document = try #require(model.activeDocument)

        let textView = CodeTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.layoutManager?.delegate = textView
        textView.string = source
        textView.rebuildLineIndex()
        defer { textView.teardown() }

        let coordinator = CodeEditorView.Coordinator(
            document: document,
            model: model,
            markdownScrollPosition: nil,
            viewportStore: EditorViewportStore()
        )
        defer { coordinator.cancelBackgroundWorkForDeactivation() }
        coordinator.textView = textView
        let rootFold = JavaFoldRegion(
            kind: .object,
            startLine: 0,
            endLine: 3,
            hiddenRange: NSRange(location: 2, length: (source as NSString).length - 4),
            summary: "{ 2 keys }"
        )
        coordinator.foldRegions = [rootFold]

        // Dispatch before any coordinator subscribes; binding afterwards must replay and consume it.
        model.requestEditorFold(.collapseAll)
        #expect(model.pendingFoldRequest?.kind == .collapseAll)

        coordinator.bindFoldRequestsIfNeeded(model: model)
        #expect(coordinator.collapsedFoldIDs == [rootFold.id])
        #expect(model.pendingFoldRequest == nil)
    }

    @MainActor
    @Test
    func refreshStructuredDiagnosticsClearsStaleOfflineDiagnosticsInLargeFileTierAndPreservesLSP() {
        let store = JSONFoldingPerfKeyValueStore()
        let settings = AppSettings(store: store)
        let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
        let model = AppModel(settings: settings, services: services)

        let url = URL(fileURLWithPath: "/tmp/macidea-large-\(UUID().uuidString).json").standardizedFileURL
        let staleDiagnostic = EditorDiagnostic(
            id: "structured:\(url.path):0:0:0",
            fileURL: url,
            line: 0,
            utf16Column: 0,
            endLine: 0,
            endUTF16Column: 1,
            severity: .error,
            message: "Stale JSON error",
            source: "JSON",
            code: nil,
            tags: [],
            relatedInformation: []
        )
        model.editorDiagnosticsStore.replaceDiagnostics(for: url, diagnostics: [staleDiagnostic])

        let largeDoc = EditorDocument(
            url: url,
            text: "{}",
            modificationDate: nil,
            tier: .fastNative(byteCount: 2 * 1024 * 1024, lineCount: 60_000, maxLineLength: 120)
        )
        let nonStructuredDiagnostic = EditorDiagnostic(
            id: "lsp:\(url.path):0:0:0",
            fileURL: url,
            line: 0,
            utf16Column: 0,
            endLine: 0,
            endUTF16Column: 2,
            severity: .warning,
            message: "Schema mismatch",
            source: "jsonls",
            code: nil,
            tags: [],
            relatedInformation: []
        )
        model.editorDiagnosticsStore.replaceDiagnostics(for: url, diagnostics: [staleDiagnostic, nonStructuredDiagnostic])
        model.refreshStructuredDiagnostics(for: largeDoc)
        #expect(model.editorDiagnosticsStore.diagnostics(for: url) == [nonStructuredDiagnostic])
    }

    @Test
    func jsonSyntaxAdapterPreservesLexicalStateAcrossOversizedLineSliceAndCacheInvalidation() {
        let palette = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: "json",
            base: CodeEditorPalette(isDark: true, theme: MacIDEATheme.resolvedUITheme(isDark: true), schemeID: AppThemeRuntime.shared.editorColorSchemeID)
        )
        // Build a single line where the bounded slice starts inside an open string and later inside a block comment.
        let prefix = "{\"msg\": \"" + String(repeating: "a", count: 64)
        let suffix = "still_in_string\", /* comment_start "
        let tail = "still_in_comment */ \"num\": 42}"
        let fullText = prefix + suffix + tail
        let storage = NSTextStorage(string: fullText)
        let ns = fullText as NSString

        let stringSliceStart = (prefix as NSString).length
        let stringSlice = NSRange(location: stringSliceStart, length: ns.length - stringSliceStart)
        JSONSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: stringSlice)
        let colorAtStringMid = storage.attribute(.foregroundColor, at: stringSliceStart, effectiveRange: nil) as? NSColor
        #expect(colorAtStringMid == palette.string)

        let commentSliceStart = ((prefix + suffix) as NSString).length
        let commentSlice = NSRange(location: commentSliceStart, length: ns.length - commentSliceStart)
        storage.setAttributes([.foregroundColor: palette.text], range: commentSlice)
        JSONSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: commentSlice)
        let colorAtCommentMid = storage.attribute(.foregroundColor, at: commentSliceStart, effectiveRange: nil) as? NSColor
        let numLoc = ns.range(of: "42").location
        let colorAtNum = storage.attribute(.foregroundColor, at: numLoc, effectiveRange: nil) as? NSColor
        #expect(colorAtCommentMid == palette.comment)
        #expect(colorAtNum == palette.number)

        // Verify HighlightedRangeCache.invalidate trims/removes tail coverage beyond a capped edit slice.
        var cache = HighlightedRangeCache()
        cache.insert(NSRange(location: 0, length: 50_000))
        cache.invalidate(NSRange(location: 16_384, length: 33_616))
        #expect(cache.ranges == [NSRange(location: 0, length: 16_384)])
        #expect(cache.uncoveredRanges(in: NSRange(location: 20_000, length: 1_000)) == [NSRange(location: 20_000, length: 1_000)])
    }

    @Test
    func jsonSyntaxAdapterPreservesMultilineBlockCommentAcrossPartialHighlight() {
        let palette = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: "json",
            base: CodeEditorPalette(isDark: true, theme: MacIDEATheme.resolvedUITheme(isDark: true), schemeID: AppThemeRuntime.shared.editorColorSchemeID)
        )
        let line0 = "{\n"
        let line1 = "  /* opening multiline comment\n"
        let line2 = "  \"commentedKey\": true\n"
        let line3 = "  */\n"
        let line4 = "  \"real\": 99\n}\n"
        let fullText = line0 + line1 + line2 + line3 + line4
        let ns = fullText as NSString
        let storage = NSTextStorage(string: fullText)

        // Highlight only starting on line 2 (`"commentedKey": true`), after the `/*` line.
        let partialStart = ((line0 + line1) as NSString).length
        let partialRange = NSRange(location: partialStart, length: ns.length - partialStart)
        storage.setAttributes([.foregroundColor: palette.text], range: partialRange)
        JSONSyntaxHighlightingAdapter.apply(to: storage, palette: palette, range: partialRange)

        let commentedKeyLoc = ns.range(of: "\"commentedKey\"").location
        let commentedBoolLoc = ns.range(of: "true").location
        let realNumLoc = ns.range(of: "99").location
        #expect(storage.attribute(.foregroundColor, at: commentedKeyLoc, effectiveRange: nil) as? NSColor == palette.comment)
        #expect(storage.attribute(.foregroundColor, at: commentedBoolLoc, effectiveRange: nil) as? NSColor == palette.comment)
        #expect(storage.attribute(.foregroundColor, at: realNumLoc, effectiveRange: nil) as? NSColor == palette.number)
    }
}

private final class JSONFoldingPerfKeyValueStore: KeyValueStore, @unchecked Sendable {
    private var values: [String: Any] = [:]

    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
