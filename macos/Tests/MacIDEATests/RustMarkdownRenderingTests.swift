import Foundation
import os
import Testing
@testable import MacIDEA

@Suite("Cancellable Rust Markdown rendering")
struct RustMarkdownRenderingTests {
    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func taskCancelledAtWorkerHandoffReachesTheRealCoreBeforeRegistration() async throws {
        let bridge = RustCoreBridge()
        try #require(bridge.isAvailable)
        let handle = OSAllocatedUnfairLock<Task<MarkdownRenderedContent, Error>?>(initialState: nil)
        let probe = MarkdownCoreProbe(bridge: bridge) {
            let task = handle.withLock { $0 }
            task?.cancel()
        }
        let renderer = RustMarkdownRendering(core: probe)
        let task = Task { @MainActor in try await renderer.render("# Preview") }
        handle.withLock { $0 = task }
        defer { handle.withLock { $0 = nil } }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(probe.renderCalls.withLock { $0 } == 1)
        #expect(probe.coreFailure.withLock { $0 } == "cancelled")
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func alreadyCancelledWorkerSkipsCoreSubmission() async {
        let probe = MarkdownCoreProbe(bridge: RustCoreBridge()) {}
        let renderer = RustMarkdownRendering(core: probe)
        let task = Task { @MainActor in try await renderer.render("# Preview") }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(probe.renderCalls.withLock { $0 } == 0)
    }
}

private struct MarkdownCoreProbe: MarkdownRenderCore {
    let bridge: RustCoreBridge
    let onSubmit: @Sendable () -> Void
    let renderCalls = OSAllocatedUnfairLock(initialState: 0)
    let coreFailure = OSAllocatedUnfairLock<String?>(initialState: nil)

    func markdownRender(
        _ source: String, operationID: String?
    ) -> Result<RustCoreBridge.MarkdownRenderPayload, RustCoreBridge.CoreCallError> {
        renderCalls.withLock { $0 += 1 }
        onSubmit()
        let result = bridge.markdownRender(source, operationID: operationID)
        if case .failure(let error) = result {
            coreFailure.withLock { $0 = error.code }
        }
        return result
    }

    func cancel(operationID: String) -> Bool { bridge.cancel(operationID: operationID) }
}
