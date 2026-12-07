import Foundation
import Testing
@testable import MacIDEA
import MacIDEAModuleAPI

@Suite("Web/HTML/CSS/JS/TS editor UX and loopback preview", .serialized)
@MainActor
struct WebEditorUXAndPreviewTests {
    // MARK: - HTML / JSX / XML Smart Tag Auto-Close, Highlighting & Paired Rename

    @Test
    func autoClosingTagHandlesHTML5VoidElementsAndSkipsTypeScriptGenerics() {
        #expect(
            WebTagEditingEngine.autoClosingTagInsertion(
                in: "<div class=\"hero\">",
                caretUTF16: 18,
                fileExtension: "html"
            ) == "</div>"
        )
        // HTML5 void elements must never get closing tags.
        for voidTag in ["<br>", "<img src=\"a.png\">", "<input type=\"text\">", "<meta charset=\"utf-8\">", "<hr>"] {
            #expect(
                WebTagEditingEngine.autoClosingTagInsertion(
                    in: voidTag,
                    caretUTF16: (voidTag as NSString).length,
                    fileExtension: "html"
                ) == nil
            )
        }
        // Already closed tag or self-closing tag must not duplicate.
        #expect(
            WebTagEditingEngine.autoClosingTagInsertion(
                in: "<span></span>",
                caretUTF16: 6,
                fileExtension: "html"
            ) == nil
        )
        #expect(
            WebTagEditingEngine.autoClosingTagInsertion(
                in: "<Card />",
                caretUTF16: 8,
                fileExtension: "tsx"
            ) == nil
        )
        // TypeScript generics & arrow functions must not trigger JSX tag closure.
        let generic = "const items: Array<string>"
        #expect(
            WebTagEditingEngine.autoClosingTagInsertion(
                in: generic,
                caretUTF16: (generic as NSString).length,
                fileExtension: "tsx"
            ) == nil
        )
        let arrow = "const fn = (x) =>"
        #expect(
            WebTagEditingEngine.autoClosingTagInsertion(
                in: arrow,
                caretUTF16: (arrow as NSString).length,
                fileExtension: "tsx"
            ) == nil
        )
        // Valid JSX element still closes properly.
        let jsx = "return (<Button variant=\"primary\">"
        #expect(
            WebTagEditingEngine.autoClosingTagInsertion(
                in: jsx,
                caretUTF16: (jsx as NSString).length,
                fileExtension: "tsx"
            ) == "</Button>"
        )
        // Quoted string literals containing `<tag>` must not trigger tag auto-close or matching.
        let quotedInTSX = #"const html = "<div>""#
        #expect(
            WebTagEditingEngine.autoClosingTagInsertion(
                in: quotedInTSX,
                caretUTF16: (quotedInTSX as NSString).length - 1,
                fileExtension: "tsx"
            ) == nil
        )
        let quotedPairInTSX = #"const s = "<div></div>""#
        #expect(
            WebTagEditingEngine.matchingTagRanges(
                in: quotedPairInTSX,
                caretUTF16: 13,
                fileExtension: "tsx"
            ).isEmpty
        )
    }

    @Test
    func matchingTagRangesHighlightsNestedOpeningAndClosingPair() {
        let html = "<div class=\"outer\"><div><span>Hi</span></div></div>"
        let ranges = WebTagEditingEngine.matchingTagRanges(
            in: html,
            caretUTF16: 2, // inside outer `<div`
            fileExtension: "html"
        )
        #expect(ranges.count == 2)
        let ns = html as NSString
        #expect(ns.substring(with: ranges[0]) == "div")
        #expect(ns.substring(with: ranges[1]) == "div")
        #expect(ranges[0].location == 1)
        #expect(ranges[1].location == ns.length - 4) // outer `</div>`, NOT inner `</div>`!
    }

    @Test
    func pairedTagRenameMirrorsOpeningAndClosingTagEdits() {
        // Rename opening `<div>` -> `<section>`
        let oldHTML = "<div class=\"box\"><p>Hello</p></div>"
        let newHTML = "<section class=\"box\"><p>Hello</p></div>"
        let mirror = WebTagEditingEngine.pairedTagRenameMirrorEdit(
            oldText: oldHTML,
            newText: newHTML,
            oldEditedRange: NSRange(location: 1, length: 3),
            newEditedRange: NSRange(location: 1, length: 7),
            fileExtension: "html"
        )
        #expect(mirror != nil)
        if let mirror {
            let applied = (newHTML as NSString).replacingCharacters(in: mirror.range, with: mirror.replacement)
            #expect(applied == "<section class=\"box\"><p>Hello</p></section>")
        }

        // Rename closing `</Card>` -> `</Panel>` in TSX
        let oldTSX = "<Card><span>Hi</span></Card>"
        let newTSX = "<Card><span>Hi</span></Panel>"
        let reverseMirror = WebTagEditingEngine.pairedTagRenameMirrorEdit(
            oldText: oldTSX,
            newText: newTSX,
            oldEditedRange: NSRange(location: 23, length: 4),
            newEditedRange: NSRange(location: 23, length: 5),
            fileExtension: "tsx"
        )
        #expect(reverseMirror != nil)
        if let reverseMirror {
            let applied = (newTSX as NSString).replacingCharacters(in: reverseMirror.range, with: reverseMirror.replacement)
            #expect(applied == "<Panel><span>Hi</span></Panel>")
        }
    }

    // MARK: - Emmet-Lite Expansion

    @Test
    func emmetExpandsHTML5BoilerplateNestedTreesAndJSXClassName() {
        let doc = WebEmmetExpander.expand(in: "!", caretUTF16: 1, fileExtension: "html")
        #expect(doc != nil)
        #expect(doc?.insertion.contains("<!DOCTYPE html>") == true)
        #expect(doc?.insertion.contains("<meta charset=\"UTF-8\">") == true)

        let tree = "ul.nav>li.item*2>a[href=#]{Home}"
        let expanded = WebEmmetExpander.expand(
            in: tree,
            caretUTF16: (tree as NSString).length,
            fileExtension: "html",
            indentUnit: "  "
        )
        #expect(expanded?.insertion.contains("<ul class=\"nav\">") == true)
        #expect(expanded?.insertion.contains("<li class=\"item\">") == true)
        #expect(expanded?.insertion.contains("<a href=\"#\">Home</a>") == true)

        let jsxExpr = "div.card#hero"
        let jsxExpanded = WebEmmetExpander.expand(
            in: jsxExpr,
            caretUTF16: (jsxExpr as NSString).length,
            fileExtension: "tsx"
        )
        #expect(jsxExpanded?.insertion == #"<div id="hero" className="card"></div>"#)

        // Plain non-HTML identifier in TSX must not expand unexpectedly.
        let plainTSX = "myVariable"
        #expect(WebEmmetExpander.expand(in: plainTSX, caretUTF16: 10, fileExtension: "tsx") == nil)
    }

    // MARK: - Auto-Closing Pairs & Smart Enter

    @Test
    func autoPairsHandleInsertSkipWrapPairedBackspaceAndSmartEnter() {
        #expect(
            EditorAutoPairEngine.action(for: "(", in: "foo", selectedRange: NSRange(location: 3, length: 0))
                == .insertPair(open: "(", close: ")")
        )
        #expect(
            EditorAutoPairEngine.action(for: ")", in: "foo()", selectedRange: NSRange(location: 4, length: 0))
                == .skipClosingCharacter
        )
        #expect(
            EditorAutoPairEngine.action(for: "\"", in: "hello", selectedRange: NSRange(location: 0, length: 5))
                == .wrapSelection(open: "\"", close: "\"")
        )
        // Apostrophe inside English word must not insert stray quote.
        #expect(
            EditorAutoPairEngine.action(for: "'", in: "don", selectedRange: NSRange(location: 3, length: 0)) == nil
        )
        #expect(EditorAutoPairEngine.isBetweenEmptyPair(in: "const x = {}", caretUTF16: 11))
        #expect(!EditorAutoPairEngine.isBetweenEmptyPair(in: "const x = {a}", caretUTF16: 11))

        let tagEnter = EditorAutoPairEngine.smartNewlineInsertion(
            in: "  <div></div>",
            caretUTF16: 7,
            indentUnit: "  ",
            fileExtension: "html"
        )
        #expect(tagEnter?.insertion == "\n    \n  ")
        #expect(tagEnter?.caretOffsetUTF16 == 5)
    }

    // MARK: - Gutter Color Swatches & Format Round-Trip

    @Test
    func colorSwatchDiscoveryParsesHexRGBHSLAndPreservesFormats() {
        let css = """
        .hero {
            color: #3b82f6;
            background: rgba(16, 185, 129, 0.5);
            border-color: hsl(210, 90%, 55%);
            accent: #ff00aa80;
        }
        """
        let swatches = EditorColorSwatchDiscovery.discover(
            in: css,
            url: URL(fileURLWithPath: "/tmp/styles.css")
        )
        #expect(swatches.count == 4)
        #expect(swatches[2]?.rawText == "#3b82f6")
        #expect(swatches[2]?.format == .hex6)
        #expect(swatches[3]?.format == .rgba)
        #expect(abs((swatches[3]?.alpha ?? 0) - 0.5) < 0.01)
        #expect(swatches[4]?.format == .hsl)
        #expect(swatches[5]?.format == .hex8)

        #expect(
            EditorColorSwatchDiscovery.formatColor(red: 1, green: 0, blue: 0, alpha: 1, preserving: .hex6)
                == "#ff0000"
        )
        #expect(
            EditorColorSwatchDiscovery.formatColor(red: 1, green: 0, blue: 0, alpha: 0.5, preserving: .rgba)
                == "rgba(255, 0, 0, 0.5)"
        )
        #expect(
            EditorColorSwatchDiscovery.formatColor(red: 0, green: 0.5, blue: 1, alpha: 1, preserving: .hsl)
                .hasPrefix("hsl(")
        )
    }

    // MARK: - Cmd+Click Web/JS/TS/CSS/HTML Document Link Navigation

    @Test
    func webDocumentLinkResolverResolvesHTMLCSSJSImportsAndExternalURLs() {
        let root = URL(fileURLWithPath: "/workspace")
        let htmlDoc = root.appendingPathComponent("index.html")
        let tsDoc = root.appendingPathComponent("src/app.tsx")
        let existing: Set<String> = [
            "/workspace/styles/main.css",
            "/workspace/src/components/Button.tsx",
            "/workspace/src/utils/index.ts"
        ]
        let fileExists: (URL) -> Bool = { existing.contains($0.standardizedFileURL.path) }

        let html = #"<link rel="stylesheet" href="./styles/main.css">"#
        let hrefOffset = (html as NSString).range(of: "main.css").location
        let htmlLink = WebDocumentLinkResolver.link(
            in: html,
            atUTF16Index: hrefOffset,
            documentURL: htmlDoc,
            workspaceRootURL: root,
            fileExists: fileExists
        )
        #expect(htmlLink?.target == .localFile(URL(fileURLWithPath: "/workspace/styles/main.css")))

        let tsImport = #"import { Button } from "@/components/Button";"#
        let importOffset = (tsImport as NSString).range(of: "@/components/Button").location + 4
        let tsLink = WebDocumentLinkResolver.link(
            in: tsImport,
            atUTF16Index: importOffset,
            documentURL: tsDoc,
            workspaceRootURL: root,
            fileExists: fileExists
        )
        #expect(tsLink?.target == .localFile(URL(fileURLWithPath: "/workspace/src/components/Button.tsx")))

        let indexImport = #"import { fmt } from "./utils";"#
        let utilsOffset = (indexImport as NSString).range(of: "utils").location
        let indexLink = WebDocumentLinkResolver.link(
            in: indexImport,
            atUTF16Index: utilsOffset,
            documentURL: tsDoc,
            workspaceRootURL: root,
            fileExists: fileExists
        )
        #expect(indexLink?.target == .localFile(URL(fileURLWithPath: "/workspace/src/utils/index.ts")))

        let external = #"// Docs: https://developer.mozilla.org/en-US/docs/Web"#
        let urlOffset = (external as NSString).range(of: "developer.mozilla.org").location
        let extLink = WebDocumentLinkResolver.link(
            in: external,
            atUTF16Index: urlOffset,
            documentURL: tsDoc,
            workspaceRootURL: root,
            fileExists: fileExists
        )
        #expect(extLink?.target == .externalURL(URL(string: "https://developer.mozilla.org/en-US/docs/Web")!))
    }

    // MARK: - Deterministic Preview HTTP Handler (Zero Network Sockets)

    @Test
    func previewHTTPResponseHandlerServesLiveBuffersInjectsAllPreviewableHTMLAndRejectsTraversal() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-web-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let indexFile = tempDir.appendingPathComponent("index.html")
        let gohtmlFile = tempDir.appendingPathComponent("page.gohtml")
        let cssFile = tempDir.appendingPathComponent("app.css")
        try "<html><body><h1>Disk Version</h1></body></html>".write(to: indexFile, atomically: true, encoding: .utf8)
        try "<html><body><h1>{{.Title}}</h1></body></html>".write(to: gohtmlFile, atomically: true, encoding: .utf8)
        try "body { color: #112233; }".write(to: cssFile, atomically: true, encoding: .utf8)

        let bufferStore = WebPreviewLiveBufferStore()
        bufferStore.update(
            canonicalPath: indexFile.resolvingSymlinksInPath().standardizedFileURL.path,
            data: Data("<html><body><h1>Unsaved Live Buffer</h1></body></html>".utf8)
        )

        // 1. Serves live unsaved buffer + injects live reload hook for `.html`.
        let htmlResponse = MacLocalWebPreviewServer.buildHTTPResponse(
            method: "GET",
            rawTarget: "/index.html",
            rootURL: tempDir,
            liveReloadEnabled: true,
            liveBufferProvider: { bufferStore.data(for: $0) }
        )
        #expect(htmlResponse.status == "200 OK")
        #expect(htmlResponse.contentType.contains("text/html"))
        let htmlBody = String(decoding: htmlResponse.body, as: UTF8.self)
        #expect(htmlBody.contains("Unsaved Live Buffer"))
        #expect(htmlBody.contains(MacLocalWebPreviewServer.liveReloadPath))

        // 2. Also injects live reload hook for `.gohtml` / `.xhtml` / `.tmpl` previewable HTML files.
        let gohtmlResponse = MacLocalWebPreviewServer.buildHTTPResponse(
            method: "GET",
            rawTarget: "/page.gohtml",
            rootURL: tempDir,
            liveReloadEnabled: true,
            liveBufferProvider: { bufferStore.data(for: $0) }
        )
        #expect(gohtmlResponse.status == "200 OK")
        #expect(String(decoding: gohtmlResponse.body, as: UTF8.self).contains(MacLocalWebPreviewServer.liveReloadPath))

        // 3. `?no_reload=1` suppresses live reload injection; HEAD omits body while preserving Content-Length.
        let headResponse = MacLocalWebPreviewServer.buildHTTPResponse(
            method: "HEAD",
            rawTarget: "/index.html?no_reload=1",
            rootURL: tempDir,
            liveReloadEnabled: true,
            liveBufferProvider: { bufferStore.data(for: $0) }
        )
        #expect(headResponse.status == "200 OK")
        #expect(headResponse.body.isEmpty)
        #expect(headResponse.declaredLength > 0)

        // 4. Serves linked CSS from disk with proper MIME type.
        let cssResponse = MacLocalWebPreviewServer.buildHTTPResponse(
            method: "GET",
            rawTarget: "/app.css",
            rootURL: tempDir,
            liveReloadEnabled: true,
            liveBufferProvider: { bufferStore.data(for: $0) }
        )
        #expect(cssResponse.status == "200 OK")
        #expect(cssResponse.contentType.contains("text/css"))
        #expect(String(decoding: cssResponse.body, as: UTF8.self).contains("#112233"))

        // 5. Rejects path traversal with 403 Forbidden and non-GET/HEAD with 405.
        let traversalResponse = MacLocalWebPreviewServer.buildHTTPResponse(
            method: "GET",
            rawTarget: "/../etc/passwd",
            rootURL: tempDir,
            liveReloadEnabled: true,
            liveBufferProvider: nil
        )
        #expect(traversalResponse.status == "403 Forbidden")
        #expect(MacLocalWebPreviewServer.resolveFileURL(requestPath: "/sub/../../secret.txt", under: tempDir) == nil)

        let postResponse = MacLocalWebPreviewServer.buildHTTPResponse(
            method: "POST",
            rawTarget: "/index.html",
            rootURL: tempDir,
            liveReloadEnabled: true,
            liveBufferProvider: nil
        )
        #expect(postResponse.status == "405 Method Not Allowed")
    }

    // MARK: - Fail-Closed Plugin Gating

    @Test
    func webPreviewAndEditingGatingIsFailClosedWithoutEnabledPlugin() async {
        let store = WebUXTestKeyValueStore()
        let settings = AppSettings(store: store)
        let services = MacServiceContainer(
            store: store,
            settings: settings,
            moduleLaunchMode: .safeMode
        ).services
        let model = AppModel(settings: settings, services: services)
        // Without an installed+enabled web-support or html-support plugin (or in Safe Mode),
        // Web preview & editing assistance are strictly disabled.
        #expect(!model.isPluginEnabled(PluginID("dev.macidea.plugin.web-support")))
        #expect(!model.isPluginEnabled(PluginID("dev.macidea.plugin.html-support")))
        #expect(!model.isWebPreviewEnabled)
        #expect(!model.isWebEditingAssistanceEnabled)
        #expect(!model.isCSSColorSwatchEnabled)
        await model.services.moduleRuntime.shutdownAll()
    }

    // MARK: - JetBrains Folding Shortcuts (Cmd/Ctrl + Shift + - / +)

    @Test
    func foldCommandsBindBothMacOSAndJetBrainsCtrlShiftShortcutsAndNormalizePlusUnderscore() {
        let collapseAll = MacIDEACommandCatalog.command(id: "fold-collapse-all")
        let expandAll = MacIDEACommandCatalog.command(id: "fold-expand-all")
        let collapse = MacIDEACommandCatalog.command(id: "fold-collapse")
        let expand = MacIDEACommandCatalog.command(id: "fold-expand")

        #expect(collapseAll?.defaultBindings.contains(.keyPress(key: "-", modifiers: [.shift, .command])) == true)
        #expect(collapseAll?.defaultBindings.contains(.keyPress(key: "-", modifiers: [.control, .shift])) == true)
        #expect(expandAll?.defaultBindings.contains(.keyPress(key: "=", modifiers: [.shift, .command])) == true)
        #expect(expandAll?.defaultBindings.contains(.keyPress(key: "=", modifiers: [.control, .shift])) == true)
        #expect(collapse?.defaultBindings.contains(.keyPress(key: "-", modifiers: [.control])) == true)
        #expect(expand?.defaultBindings.contains(.keyPress(key: "=", modifiers: [.control])) == true)

        // Verify Shift+'+' and Shift+'_' and Numpad +/- normalize identically to '=' and '-'.
        let ctrlShiftPlus = MacKeyboardShortcutEventMapper.binding(
            keyCode: 24,
            charactersIgnoringModifiers: "+",
            modifierFlags: [.control, .shift]
        )
        #expect(ctrlShiftPlus == .keyPress(key: "=", modifiers: [.control, .shift]))

        let ctrlShiftMinus = MacKeyboardShortcutEventMapper.binding(
            keyCode: 27,
            charactersIgnoringModifiers: "_",
            modifierFlags: [.control, .shift]
        )
        #expect(ctrlShiftMinus == .keyPress(key: "-", modifiers: [.control, .shift]))

        let numpadPlus = MacKeyboardShortcutEventMapper.binding(
            keyCode: 69,
            charactersIgnoringModifiers: "+",
            modifierFlags: [.control, .shift]
        )
        #expect(numpadPlus == .keyPress(key: "=", modifiers: [.control, .shift]))

        let numpadMinus = MacKeyboardShortcutEventMapper.binding(
            keyCode: 78,
            charactersIgnoringModifiers: "-",
            modifierFlags: [.control, .shift]
        )
        #expect(numpadMinus == .keyPress(key: "-", modifiers: [.control, .shift]))
    }
}

private final class WebUXTestKeyValueStore: KeyValueStore, @unchecked Sendable {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
