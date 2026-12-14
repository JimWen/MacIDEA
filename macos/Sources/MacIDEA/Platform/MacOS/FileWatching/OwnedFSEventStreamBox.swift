import CoreServices
import Foundation
import os

/// The queue owns the stream, including release after its Swift owner goes away.
final class OwnedFSEventStreamBox: @unchecked Sendable {
    final class Generation: Sendable {
        private let cancelled = OSAllocatedUnfairLock(initialState: false)
        var isCancelled: Bool { cancelled.withLock { $0 } }
        func cancel() { cancelled.withLock { $0 = true } }

        func deliver(_ action: @escaping @MainActor @Sendable () -> Void) {
            DispatchQueue.main.async {
                guard !self.isCancelled else { return }
                action()
            }
        }
    }

    let queue: DispatchQueue
    private(set) var stream: FSEventStreamRef?

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    @discardableResult
    func start(_ newStream: FSEventStreamRef) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        stopAndRelease()
        FSEventStreamSetDispatchQueue(newStream, queue)
        guard FSEventStreamStart(newStream) else {
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
            return false
        }
        stream = newStream
        return true
    }

    func stopAndRelease() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    func drain() async {
        await withCheckedContinuation { continuation in
            queue.async {
                // Main delivery queued before the stop must finish before a drain returns.
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
}
