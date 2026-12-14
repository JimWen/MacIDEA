import Foundation
import Testing
@testable import MacIDEA

@MainActor
struct PhaseOneWorkspaceTests {
    @Test func incrementalCountsMatchFullScanAcrossEveryCRLFSeam() {
        let url = URL(fileURLWithPath: "/fixture/text")
        for original in ["", "\r", "\n", "\r\n", "\n\r\r\n\n", "a\r\nX\n\r\nb"] {
            let source = original as NSString
            for start in 0...source.length {
                for end in start...source.length {
                    for replacement in ["", "X", "\r", "\n", "\r\n", "😀\r"] {
                        let document = EditorDocument(url: url, text: original, modificationDate: nil)
                        let range = NSRange(location: start, length: end - start)
                        #expect(document.applyLiveEditorEdit(replacedRange: range, replacement: replacement))
                        let result = source.replacingCharacters(in: range, with: replacement)
                        #expect(document.lineEndingCounts == EditorLineEndingCounts(result))
                        #expect(document.detectedLineSeparator == EditorLineSeparator.detect(
                            in: result, fallback: EditorEncodingRuntime.shared.defaultLineSeparator
                        ))
                        document.text = "\r\r\n\n"
                        #expect(document.lineEndingCounts.lfOnlyCount == 1)
                        #expect(document.lineEndingCounts.crlfCount == 1)
                        #expect(document.lineEndingCounts.crOnlyCount == 1)
                    }
                }
            }
        }
    }

    @Test func oldWorkspacePayloadDerivesJavaPresenceAndCanonicalFileIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = root.appendingPathComponent("real")
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        let payload = Data(#"{"root":{"path":"","name":"fixture","isDirectory":true,"children":[{"path":"Test.JAVA","name":"Test.JAVA","isDirectory":false}]},"files":["Test.JAVA"]}"#.utf8)
        let snapshot = try JSONDecoder().decode(RustCoreBridge.WorkspaceSnapshotPayload.self, from: payload).makeSnapshot(at: alias, canonicalRootPath: target.resolvingSymlinksInPath().standardizedFileURL.path)
        let path = target.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent("Test.JAVA").path
        #expect(snapshot.hasJavaSourceFiles)
        #expect(snapshot.root.children?.first?.canonicalPath == path)
        #expect(snapshot.projectFilePathSet == [path])
        #expect(snapshot.treeURLsByPath[path] == alias.appendingPathComponent("Test.JAVA"))
    }

    @Test func documentCancellationDiscardsQueuedMainDeliveryAndDrainsStream() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let delivered = TestGate()
        let watch = MacDocumentObservation(urls: [url]) { _ in delivered.open() }
        defer { watch.cancel() }
        let started = TestGate()
        DispatchQueue.global(qos: .userInitiated).async {
            watch.waitForPendingUpdatesForTesting()
            started.open()
        }
        try #require(await started.waitUntilOpen())
        try Data([1, 2]).write(to: url)
        watch.refreshAfterActivation()
        // Both possible worker orderings must discard this change during cancellation.
        watch.cancel()
        let drained = TestGate()
        let stop = Task {
            await watch.stopAndDrain()
            DispatchQueue.main.async { drained.open() }
        }
        defer { stop.cancel() }
        #expect(await drained.waitUntilOpen())
        #expect(!delivered.isOpen)
    }

    @Test func queuedDirectoryDeliveryIsFencedAndRestartCanDrain() async throws {
        let fired = TestGate()
        let generation = OwnedFSEventStreamBox.Generation()
        generation.deliver { fired.open() }
        generation.cancel()
        let watcher = MacDirectoryWatcher(configuration: DirectoryWatchConfiguration(
            workspaceRoot: FileManager.default.temporaryDirectory, gitContext: nil
        )) { _ in fired.open() }
        defer { watcher.stop() }
        watcher.start()
        watcher.stop()
        watcher.start()
        watcher.stop()
        let drained = TestGate()
        let stop = Task {
            await watcher.stopAndDrain()
            drained.open()
        }
        defer { stop.cancel() }
        try #require(await drained.waitUntilOpen())
        #expect(!fired.isOpen)
    }
}
