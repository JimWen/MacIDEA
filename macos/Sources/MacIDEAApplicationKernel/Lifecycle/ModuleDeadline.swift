import Foundation

/// A task group would wait for its losing child even after cancellation.
private final class ModuleDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func finish(_ completed: Bool) {
        let target = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        target?.resume(returning: completed)
    }
}

func joinModuleTask(_ task: Task<Void, Never>, timeout: Duration) async -> Bool {
    let parts = timeout.components
    let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    return await withCheckedContinuation { continuation in
        let race = ModuleDeadline(continuation)
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0, seconds)) {
            race.finish(false)
        }
        Task {
            await task.value
            race.finish(true)
        }
    }
}
