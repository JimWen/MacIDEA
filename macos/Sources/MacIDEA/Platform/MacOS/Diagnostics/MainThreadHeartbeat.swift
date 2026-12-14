import Foundation

/// Measures main-queue dispatch delay with at most one unacknowledged probe.
final class MainThreadHeartbeat: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MacIDEA.performance.heartbeat", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var measurement = Measurement()

    struct Measurement {
        private var sentAt: UInt64?
        private(set) var maximumMilliseconds: Double = 0

        mutating func send(at time: UInt64) -> Bool {
            guard sentAt == nil else { return false }
            sentAt = time
            return true
        }

        mutating func acknowledge(at time: UInt64) {
            guard let sentAt else { return }
            maximumMilliseconds = max(maximumMilliseconds, Double(time - sentAt) / 1_000_000)
            self.sentAt = nil
        }
    }

    @MainActor
    func start() {
        queue.sync {
            guard timer == nil else { return }
            measurement = Measurement()
            let source = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            source.schedule(deadline: .now() + .milliseconds(4), repeating: .milliseconds(4))
            source.setEventHandler { [weak self] in self?.probe() }
            timer = source
            probe()
            source.resume()
        }
    }

    private func probe() {
        guard timer != nil, measurement.send(at: DispatchTime.now().uptimeNanoseconds) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let received = DispatchTime.now().uptimeNanoseconds
            self.queue.async { self.measurement.acknowledge(at: received) }
        }
    }

    @MainActor
    func finish() async -> Double {
        // Drain already dispatched main probes before taking the last measurement.
        await withCheckedContinuation { continuation in
            queue.async {
                self.timer?.cancel()
                self.timer = nil
                DispatchQueue.main.async {
                    let received = DispatchTime.now().uptimeNanoseconds
                    self.queue.async {
                        self.measurement.acknowledge(at: received)
                        continuation.resume(returning: self.measurement.maximumMilliseconds)
                    }
                }
            }
        }
    }

    deinit { timer?.cancel() }
}
