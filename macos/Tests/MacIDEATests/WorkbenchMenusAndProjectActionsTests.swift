import AppKit
import Foundation
import MacIDEACoreContracts
import MacIDEAGitModule
import MacIDEALocalHistoryModule
import Testing
@testable import MacIDEA

@Suite("Workbench menus and project actions")
@MainActor
struct WorkbenchMenusAndProjectActionsTests {
    @Test
    func projectFileTemplatesNormalizeExtensionsAndStarterContent() {
        #expect(ProjectFileTemplate.goFile.normalizedFileName(from: "handler") == "handler.go")
        #expect(ProjectFileTemplate.goFile.normalizedFileName(from: "handler_test.go") == "handler_test.go")
        #expect(ProjectFileTemplate.rustFile.normalizedFileName(from: "router") == "router.rs")
        #expect(ProjectFileTemplate.pythonFile.normalizedFileName(from: "worker") == "worker.py")
        #expect(ProjectFileTemplate.markdownFile.normalizedFileName(from: "notes") == "notes.md")

        #expect(
            ProjectFileTemplate.goFile.initialContent(fileName: "handler.go", directoryName: "http-server")
                == "package httpserver\n\n"
        )
        #expect(
            ProjectFileTemplate.goFile.initialContent(fileName: "a.go", directoryName: "123pkg")
                == "package pkg_123pkg\n\n"
        )
        #expect(
            ProjectFileTemplate.markdownFile.initialContent(fileName: "design.md", directoryName: "docs")
                == "# design\n\n"
        )
    }

    @Test
    func lineEditingShortcutRecognizesDeleteLineAndExistingChords() {
        #expect(
            CodeTextView.lineEditingShortcut(modifiers: .command, character: "/", keyCode: 44)
                == .toggleLineComment
        )
        #expect(
            CodeTextView.lineEditingShortcut(modifiers: .command, character: "d", keyCode: 2)
                == .duplicate
        )
        #expect(
            CodeTextView.lineEditingShortcut(modifiers: .command, character: "\u{7f}", keyCode: 51)
                == .deleteLine
        )
        #expect(
            CodeTextView.lineEditingShortcut(modifiers: [.option, .shift], character: nil, keyCode: 126)
                == .moveUp
        )
        #expect(
            CodeTextView.lineEditingShortcut(modifiers: [.option, .shift], character: nil, keyCode: 125)
                == .moveDown
        )
    }

    @Test
    func everyProjectMenuShortcutIDExistsInCommandCatalog() {
        let catalogIDs = Set(MacIDEACommandCatalog.commands.map(\.id))
        for command in ProjectMenuCommand.allCases {
            if let shortcutID = command.shortcutID {
                #expect(catalogIDs.contains(shortcutID), "Missing command catalog entry for \(shortcutID)")
            }
        }
    }

    @Test
    func workspaceClipboardSupportsCopyCutPasteAndBlocksSelfContainment() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-clipboard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dirA = tempRoot.appendingPathComponent("dirA", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("dirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let sourceFile = dirA.appendingPathComponent("sample.go")
        try "package dirA\n".write(to: sourceFile, atomically: true, encoding: .utf8)

        let store = InMemoryMenuTestStore()
        let settings = AppSettings(store: store)
        let ui = TestClipboardPlatformUI()
        let services = MacServiceContainer(
            store: store,
            settings: settings,
            moduleLaunchMode: .safeMode,
            platformUI: ui
        ).services
        let appModel = AppModel(settings: settings, services: services)
        appModel.openProjectDirectly(tempRoot)
        defer { appModel.closeProject() }

        // Copy + paste into same directory generates conflict-free " copy" file.
        appModel.copyProjectItem(sourceFile)
        #expect(appModel.canPasteProjectItem(into: dirA))
        await appModel.pasteProjectItem(into: dirA)
        let copiedURL = dirA.appendingPathComponent("sample copy.go")
        #expect(FileManager.default.fileExists(atPath: copiedURL.path))

        // Cut + paste into sibling directory moves the file and clears clipboard.
        appModel.cutProjectItem(copiedURL)
        #expect(appModel.canPasteProjectItem(into: dirB))
        await appModel.pasteProjectItem(into: dirB)
        #expect(!FileManager.default.fileExists(atPath: copiedURL.path))
        #expect(FileManager.default.fileExists(atPath: dirB.appendingPathComponent("sample copy.go").path))
        #expect(appModel.projectItemClipboard == nil)

        // Cannot paste a directory inside itself.
        appModel.copyProjectItem(dirA)
        #expect(!appModel.canPasteProjectItem(into: dirA))
    }

    @Test
    func fileComparisonAgainstClipboardBuildsDiffSession() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-compare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileURL = tempRoot.appendingPathComponent("main.go")
        try "package main\n\nfunc main() {\n    println(\"new\")\n}\n"
            .write(to: fileURL, atomically: true, encoding: .utf8)

        let store = InMemoryMenuTestStore()
        let settings = AppSettings(store: store)
        let ui = TestClipboardPlatformUI()
        ui.clipboard = "package main\n\nfunc main() {\n    println(\"old\")\n}\n"
        let services = MacServiceContainer(
            store: store,
            settings: settings,
            moduleLaunchMode: .safeMode,
            platformUI: ui
        ).services
        let appModel = AppModel(settings: settings, services: services)
        appModel.openProjectDirectly(tempRoot)
        defer { appModel.closeProject() }

        await appModel.compareFileWithClipboard(fileURL)
        let session = try #require(appModel.activeFileComparison)
        #expect(session.leftTitle == "Clipboard")
        #expect(session.fileExtension == "go")
        #expect(session.rows.contains { $0.kind != DiffRowKind.context })
    }

    @Test
    func aboutInfoIncludesVersionReleaseDateBuildTimestampAndCommit() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let info = MacIDEAAboutInfo(
            info: [
                "CFBundleDisplayName": "MacIDEA",
                "CFBundleShortVersionString": "0.2.0",
                "CFBundleVersion": "2",
                "MacIDEAReleaseDate": "2026-12-01",
                "MacIDEABuildTimestamp": "2026-12-01T01:30:00Z",
                "MacIDEABuildGitRevision": "24fea96e2da5dde63caa8dad539d75689dfa640e",
                "MacIDEABuildGitDirty": false
            ],
            operatingSystemVersion: "15.4",
            architecture: "Apple Silicon (arm64)",
            timeZone: utc
        )

        #expect(info.version == "0.2.0")
        #expect(info.buildNumber == "2")
        #expect(info.releaseDate == "2026-12-01")
        #expect(info.formattedBuildTimestamp == "2026-12-01 01:30 GMT")
        #expect(info.commitSummary == "24fea96e2da5")
        #expect(info.releaseNotesURL.absoluteString == "https://github.com/JimWen/MacIDEA/releases/tag/v0.2.0")
        #expect(info.copyableSummary.contains("MacIDEA 0.2.0 (Build 2)"))
        #expect(info.copyableSummary.contains("Release Date: 2026-12-01"))
        #expect(info.copyableSummary.contains("Commit: 24fea96e2da5"))

        // Falls back to the ISO-8601 build date when MacIDEAReleaseDate is absent.
        let fallback = MacIDEAAboutInfo(
            info: [
                "CFBundleShortVersionString": "0.2.0",
                "CFBundleVersion": "2",
                "MacIDEABuildTimestamp": "2026-12-01T09:15:00Z"
            ],
            operatingSystemVersion: "15.4",
            architecture: "Apple Silicon (arm64)",
            timeZone: utc
        )
        #expect(fallback.releaseDate == "2026-12-01")

        #expect(ProjectMenuCommand.about.isApplicationCommand)
        #expect(ProjectMenuCommand.about.shortcutID == "about-macidea")
        #expect(MacIDEACommandCatalog.command(id: "about-macidea")?.title == "About MacIDEA")
    }
}

@MainActor
private final class TestClipboardPlatformUI: PlatformUI {
    var clipboard: String?
    func chooseDirectory(title: String, prompt: String) -> URL? { nil }
    func chooseFile(title: String, prompt: String) -> URL? { nil }
    func revealInFileBrowser(_ url: URL) {}
    func open(_ url: URL) {}
    func openInBrowser(_ url: URL) {}
    func copyToClipboard(_ value: String) { clipboard = value }
    func readClipboardString() -> String? { clipboard }
    func markdownImageFromClipboard() -> MarkdownImageSource? { nil }
    func presentCommandFailure(_ message: String) {}
}

private final class InMemoryMenuTestStore: KeyValueStore {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
