import Foundation

/// Awaiting Task.value ignores cancellation. Subscribe to completion instead so a
/// timed-out join leaves no suspended waiter attached to a stuck teardown.
@MainActor
final class ModuleTask {
    nonisolated let task: Task<Void, Never>
    private let completion = Completion()

    init(_ operation: @escaping @MainActor () async -> Void) {
        task = Task { @MainActor [completion] in
            await operation()
            completion.finish()
        }
    }

    func join(timeout: Duration) async -> Bool {
        await completion.join(timeout: timeout)
    }

    @MainActor private final class Completion {
        private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
        private var completed = false

        func finish() {
            completed = true
            let pending = waiters.values
            waiters.removeAll()
            for waiter in pending { waiter.resume(returning: true) }
        }

        func join(timeout: Duration) async -> Bool {
            if completed { return true }
            let id = UUID()
            let timer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: timeout) } catch { return }
                self?.waiters.removeValue(forKey: id)?.resume(returning: false)
            }
            defer { timer.cancel() }
            return await withCheckedContinuation { waiters[id] = $0 }
        }
    }
}
