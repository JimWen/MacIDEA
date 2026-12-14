import Foundation
import os

/// Synchronous Core boundary used by the Markdown worker and its cancellation handler.
protocol MarkdownRenderCore: Sendable {
    func markdownRender(_ source: String, operationID: String?) -> Result<RustCoreBridge.MarkdownRenderPayload, RustCoreBridge.CoreCallError>
    @discardableResult func cancel(operationID: String) -> Bool
}

extension RustCoreBridge: MarkdownRenderCore {}

struct RustMarkdownRendering: MarkdownRendering {
    private static let sequence = OSAllocatedUnfairLock(initialState: UInt64.zero)
    private static let workers = DispatchQueue(
        label: "dev.macidea.markdown.render", qos: .userInitiated, attributes: .concurrent
    )
    let core: any MarkdownRenderCore

    func render(_ source: String) async throws -> MarkdownRenderedContent {
        let next = Self.sequence.withLock { sequence in
            sequence += 1
            return sequence
        }
        let internalOpID = "macidea-op-\(next)-\(UUID().uuidString)"
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result: MarkdownRenderedContent = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.workers.async {
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let response = core.markdownRender(source, operationID: internalOpID)
                    if cancelled.withLock({ $0 }) {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(with: response.map { MarkdownRenderedContent(html: $0.html) })
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            core.cancel(operationID: internalOpID)
        }
        try Task.checkCancellation()
        return result
    }
}
