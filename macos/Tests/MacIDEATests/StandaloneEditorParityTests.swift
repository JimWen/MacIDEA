import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
@testable import MacIDEA

@Suite("Standalone editor parity with project workbench", .serialized)
@MainActor
struct StandaloneEditorParityTests {
    @Test
    func previewCapabilitiesAndDefaultModesMatchAcrossMarkdownHTMLSVGAndCode() {
        for ext in ["md", "markdown", "MD"] {
            let url = URL(fileURLWithPath: "/tmp/doc.\(ext)")
            #expect(EditorDocumentPreviewCapability.previewKind(for: url, isWebPreviewEnabled: true) == .markdown)
            #expect(EditorDocumentPreviewCapability.previewKind(for: url, isWebPreviewEnabled: false) == .markdown)
            #expect(EditorDocumentPreviewCapability.defaultMode(for: .markdown) == .editor)
        }

        let svgURL = URL(fileURLWithPath: "/tmp/diagram.svg")
        #expect(EditorDocumentPreviewCapability.previewKind(for: svgURL, isWebPreviewEnabled: true) == .svg)
        #expect(EditorDocumentPreviewCapability.previewKind(for: svgURL, isWebPreviewEnabled: false) == .svg)
        #expect(EditorDocumentPreviewCapability.defaultMode(for: .svg) == .split)

        for ext in ["html", "htm", "xhtml", "gohtml", "tmpl"] {
            let url = URL(fileURLWithPath: "/tmp/page.\(ext)")
            #expect(EditorDocumentPreviewCapability.previewKind(for: url, isWebPreviewEnabled: true) == .html)
            #expect(EditorDocumentPreviewCapability.previewKind(for: url, isWebPreviewEnabled: false) == nil)
        }
        // HTML defaults to editor (matching EditorAreaView), never auto-expanding preview.
        #expect(EditorDocumentPreviewCapability.defaultMode(for: .html) == .editor)

        for ext in ["json", "toml", "yaml", "sql", "go", "rs", "py", "ts", "txt", "http"] {
            let url = URL(fileURLWithPath: "/tmp/file.\(ext)")
            #expect(EditorDocumentPreviewCapability.previewKind(for: url, isWebPreviewEnabled: true) == nil)
        }
    }

    @Test
    func standaloneMarkdownAssetResolutionAllowsDocumentDirectoryAndBlocksTraversal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-standalone-md-assets-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        let assetsDir = docsDir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mdURL = docsDir.appendingPathComponent("README.md")
        let localImg = assetsDir.appendingPathComponent("diagram.png")
        let parentSecret = root.appendingPathComponent("secret.png")
        try "# Hello\n".write(to: mdURL, atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: localImg)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: parentSecret)

        func makeResourceURL(scope: String, path: String) -> URL {
            var components = URLComponents()
            components.scheme = MarkdownPreviewAssetResolver.scheme
            components.host = scope
            components.queryItems = [URLQueryItem(name: "path", value: path)]
            return components.url!
        }

        // Standalone Markdown uses the document's parent directory as its effective root.
        let standaloneRoot = mdURL.deletingLastPathComponent()
        let unversioned = makeResourceURL(scope: "document", path: "assets/diagram.png")
        let tagged = unversioned.appending(queryItems: [URLQueryItem(name: "gen", value: "17")])
        #expect(MarkdownPreviewAssetResolver.resolve(requestURL: tagged, expectedGeneration: 17,
            documentURL: mdURL, workspaceURL: standaloneRoot) == localImg.resolvingSymlinksInPath().standardizedFileURL)
        #expect(MarkdownPreviewAssetResolver.resolve(requestURL: tagged, expectedGeneration: 18,
            documentURL: mdURL, workspaceURL: standaloneRoot) == nil)
        #expect(MarkdownPreviewAssetResolver.resolve(requestURL: unversioned, expectedGeneration: 17,
            documentURL: mdURL, workspaceURL: standaloneRoot) == nil)
        let resolved = MarkdownPreviewAssetResolver.resolve(
            requestURL: makeResourceURL(scope: "document", path: "assets/diagram.png"),
            documentURL: mdURL,
            workspaceURL: standaloneRoot
        )
        #expect(resolved == localImg.resolvingSymlinksInPath().standardizedFileURL)

        let escaped = MarkdownPreviewAssetResolver.resolve(
            requestURL: makeResourceURL(scope: "document", path: "../secret.png"),
            documentURL: mdURL,
            workspaceURL: standaloneRoot
        )
        #expect(escaped == nil)
    }

    @Test
    func projectSessionManagerNotifiesWindowChromeWhenWelcomeTransitionsToStandalone() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-standalone-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let mdURL = tempDir.appendingPathComponent("notes.md")
        try "# Standalone Notes\n".write(to: mdURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = StandaloneParityKeyValueStore()
        let settings = AppSettings(store: store)
        let manager = ProjectSessionManager(
            settings: settings,
            modelFactory: {
                let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
                container.moduleLifecycleCoordinator.stop()
                return AppModel(settings: settings, services: container.services)
            },
            newWindowOpener: { _ in }
        )

        var notifications = 0
        let cancellable = manager.objectWillChange.sink { _ in
            notifications += 1
        }
        defer { cancellable.cancel() }

        #expect(manager.activeModel.workspaceURL == nil)
        #expect(manager.activeModel.standaloneFileURL == nil)

        manager.openStandaloneFile(mdURL)
        #expect(manager.activeModel.standaloneFileURL == mdURL.standardizedFileURL)
        #expect(notifications >= 1)

        manager.activeModel.closeStandaloneFile()
        #expect(manager.activeModel.standaloneFileURL == nil)
        await manager.stopAllSessions()
    }

    @Test
    func projectWindowManagerColdLaunchPresentsUnmountedWindowForFinderFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-cold-finder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let mdURL = tempDir.appendingPathComponent("cold.md")
        try "# Cold Launch\n".write(to: mdURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = StandaloneParityKeyValueStore()
        let settings = AppSettings(store: store)
        let manager = ProjectWindowManager(
            settings: settings,
            modelFactory: {
                let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
                container.moduleLifecycleCoordinator.stop()
                return AppModel(settings: settings, services: container.services)
            }
        )

        var presented: [UUID] = []
        var focused: [UUID] = []
        var mountedWindows: Set<UUID> = []
        manager.isWindowPresented = { mountedWindows.contains($0) }
        manager.presentWindow = { id in
            presented.append(id)
            mountedWindows.insert(id)
        }
        manager.focusWindow = { focused.append($0) }

        // Cold launch: no NSWindow has mounted yet (`mountedWindows` is empty).
        // Opening a file from Finder must explicitly present and focus `initialWindowID`.
        manager.openStandaloneFile(mdURL)
        #expect(presented == [manager.initialWindowID])
        #expect(focused == [manager.initialWindowID])
        #expect(manager.consumePendingFocus(for: manager.initialWindowID))
        #expect(manager.sessions(for: manager.initialWindowID).activeModel.standaloneFileURL == mdURL.standardizedFileURL)

        await manager.stopAllSessions()
    }

    @Test
    func projectWindowManagerRoutesFinderFilesIntoOpenProjectSubTabAndUsesStandaloneOnlyWhenNoProjectIsOpen() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-standalone-window-\(UUID().uuidString)", isDirectory: true)
        let projectAlpha = tempDir.appendingPathComponent("alpha", isDirectory: true)
        let projectBeta = tempDir.appendingPathComponent("beta", isDirectory: true)
        try FileManager.default.createDirectory(at: projectAlpha, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectBeta, withIntermediateDirectories: true)
        let alphaInsideMD = projectAlpha.appendingPathComponent("INSIDE.md")
        let externalMD = tempDir.appendingPathComponent("external.md")
        let htmlURL = tempDir.appendingPathComponent("index.html")
        let standaloneMD = tempDir.appendingPathComponent("guide.md")
        try "# Inside Alpha\n".write(to: alphaInsideMD, atomically: true, encoding: .utf8)
        try "# External Note\n".write(to: externalMD, atomically: true, encoding: .utf8)
        try "<!doctype html><h1>Hi</h1>".write(to: htmlURL, atomically: true, encoding: .utf8)
        try "# Guide\n".write(to: standaloneMD, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = StandaloneParityKeyValueStore()
        let settings = AppSettings(store: store)
        let manager = ProjectWindowManager(
            settings: settings,
            modelFactory: {
                let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
                container.moduleLifecycleCoordinator.stop()
                return AppModel(settings: settings, services: container.services)
            }
        )

        var presented: [UUID] = []
        var focused: [UUID] = []
        var mountedWindows: Set<UUID> = [manager.initialWindowID]
        manager.isWindowPresented = { mountedWindows.contains($0) }
        manager.presentWindow = { id in
            presented.append(id)
            mountedWindows.insert(id)
        }
        manager.focusWindow = { focused.append($0) }

        // 1. No project open: empty Welcome window is reused for a standalone file.
        let initialID = manager.initialWindowID
        manager.openStandaloneFile(standaloneMD)
        #expect(manager.windowIDs == [initialID])
        #expect(manager.sessions(for: initialID).activeModel.standaloneFileURL == standaloneMD.standardizedFileURL)
        #expect(presented.isEmpty)

        // 2. No project open: second standalone file opens a dedicated window instead of burying the first.
        manager.openStandaloneFile(htmlURL)
        #expect(presented.count == 1)
        let htmlWindowID = try #require(presented.first)
        #expect(manager.sessions(for: htmlWindowID).activeModel.standaloneFileURL == htmlURL.standardizedFileURL)
        #expect(manager.sessions(for: initialID).activeModel.standaloneFileURL == standaloneMD.standardizedFileURL)

        // 3. Reopening the same standalone HTML focuses its existing window without duplicating it.
        focused.removeAll()
        manager.openStandaloneFile(htmlURL)
        #expect(presented.count == 1)
        #expect(focused == [htmlWindowID])

        // 4. GoLand behavior: once project(s) are open, Finder-opening an external `.md` file
        //    opens it as an editor sub-tab inside the active open project window!
        let alphaWindowID = try #require(manager.openProjectFromApplication(projectAlpha))
        let betaWindowID = try #require(manager.openProjectFromApplication(projectBeta))
        manager.activate(betaWindowID)
        let presentedBeforeExternal = presented.count
        focused.removeAll()

        func waitUntil(
            timeout: Duration = .seconds(5),
            condition: @MainActor () -> Bool
        ) async -> Bool {
            let clock = ContinuousClock()
            let deadline = clock.now + timeout
            while !condition() {
                if clock.now >= deadline { return false }
                try? await clock.sleep(for: .milliseconds(5))
            }
            return true
        }

        manager.openStandaloneFile(externalMD)
        let betaModel = manager.sessions(for: betaWindowID).activeModel
        let externalLoaded = await waitUntil {
            betaModel.activeDocument?.url.standardizedFileURL == externalMD.standardizedFileURL
        }
        #expect(externalLoaded, "Timed out waiting for external .md file to open in active project tab")
        #expect(presented.count == presentedBeforeExternal)
        #expect(focused.last == betaWindowID)
        #expect(betaModel.workspaceURL == projectBeta.standardizedFileURL)
        #expect(betaModel.standaloneFileURL == nil)
        #expect(betaModel.activeDocument?.url.standardizedFileURL == externalMD.standardizedFileURL)

        // 5. Opening a file located inside Project Alpha while Project Beta is active routes to
        //    Project Alpha's window and opens it as an editor tab there.
        focused.removeAll()
        manager.openStandaloneFile(alphaInsideMD)
        let alphaModel = manager.sessions(for: alphaWindowID).activeModel
        let alphaLoaded = await waitUntil {
            alphaModel.activeDocument?.url.standardizedFileURL == alphaInsideMD.standardizedFileURL
        }
        #expect(alphaLoaded, "Timed out waiting for project-owned .md file to open in Alpha tab")
        #expect(manager.activeWindowID == alphaWindowID)
        #expect(focused.last == alphaWindowID)
        #expect(alphaModel.activeDocument?.url.standardizedFileURL == alphaInsideMD.standardizedFileURL)

        await manager.stopAllSessions()
    }

    @Test
    func standaloneEditorViewMountsAndClosesMarkdownHTMLAndJSONWithoutCrashing() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-standalone-render-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let mdURL = tempDir.appendingPathComponent("README.md")
        try "# Title\n\nSome content.\n".write(to: mdURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = StandaloneParityKeyValueStore()
        let settings = AppSettings(store: store)
        let container = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode)
        container.moduleLifecycleCoordinator.stop()
        let model = AppModel(settings: settings, services: container.services)
        let memoryMonitor = MemoryUsageMonitor(
            startedAt: Date(),
            processRegistry: ManagedProcessRegistry(),
            memorySampler: MacProcessMemorySampler()
        )
        let frameRateMonitor = FrameRateMonitor()

        model.openStandaloneFile(mdURL)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while model.standaloneFileLoadState == .loading && clock.now < deadline {
            try? await clock.sleep(for: .milliseconds(5))
        }
        #expect(model.standaloneFileLoadState == .loaded, "Timed out waiting for standalone Markdown load")
        #expect(model.activeDocument?.url.standardizedFileURL == mdURL.standardizedFileURL)

        let rootView = StandaloneEditorView()
            .environmentObject(model)
            .environmentObject(settings)
            .environmentObject(model.editorChrome)
            .environmentObject(model.editorDiagnosticsStore)
            .environmentObject(memoryMonitor)
            .environmentObject(frameRateMonitor)
            .frame(width: 1000, height: 640)

        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.size == NSSize(width: 1000, height: 640))

        model.closeStandaloneFile()
        #expect(model.standaloneFileURL == nil)
        #expect(model.activeDocument == nil)
    }
}

private final class StandaloneParityKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    func object(forKey key: String) -> Any? { lock.withLock { storage[key] } }
    func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    func string(forKey key: String) -> String? { object(forKey: key) as? String }
    func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    func set(_ value: Any?, forKey key: String) { lock.withLock { storage[key] = value } }
}
