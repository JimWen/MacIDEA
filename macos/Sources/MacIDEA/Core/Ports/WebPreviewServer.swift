import Foundation

/// Active endpoint metadata for MacIDEA's local loopback web preview server.
struct WebPreviewServerEndpoint: Equatable, Sendable {
    let port: UInt16
    let rootURL: URL

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)/")!
    }
}

/// Platform-neutral port for serving workspace HTML/CSS/JS/TS assets over
/// loopback `127.0.0.1` with live unsaved-buffer resolution and SSE live reload.
@MainActor
protocol WebPreviewServing: AnyObject {
    var endpoint: WebPreviewServerEndpoint? { get }

    /// Ensures the loopback server is running for `rootURL` and serving unsaved
    /// buffers supplied by `liveBufferProvider`.
    func ensureRunning(
        rootURL: URL,
        liveReloadEnabled: Bool,
        liveBufferProvider: @escaping @Sendable (URL) -> Data?
    ) async throws -> WebPreviewServerEndpoint

    /// Updates whether HTML responses include the lightweight SSE live-reload hook.
    func setLiveReloadEnabled(_ enabled: Bool)

    /// Computes the loopback HTTP preview URL for a file under the active root.
    func previewURL(for documentURL: URL) -> URL?

    /// Broadcasts a reload event to connected SSE preview clients.
    func notifyContentChanged(for documentURL: URL?)

    /// Stops the listener and tears down all active connections.
    func stop()
}
