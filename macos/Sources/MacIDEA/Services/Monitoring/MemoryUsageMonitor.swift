import Combine
import Foundation
import MacIDEAModuleAPI

enum ManagedProcessCategory: String, Sendable {
    case languageServer
    case service
}

final class ManagedProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private let parent: ManagedProcessRegistry?
    typealias Termination = @Sendable () -> Void
    private let identity: @Sendable (Int32) -> Termination?

    init(parent: ManagedProcessRegistry? = nil, identity: @escaping @Sendable (Int32) -> Termination? = { _ in nil }) {
        self.parent = parent
        self.identity = identity
    }

    func terminateOwnedProcesses(for id: ModuleID) {
        let actions = lock.withLock {
            ownedProcesses.values.filter { $0.moduleID == id }.compactMap(\.terminate)
                + Array((moduleActions[id] ?? [:]).values)
        }
        for action in actions { DispatchQueue.global(qos: .utility).async(execute: action) }
    }

    private var entries: [ManagedProcessCategory: Set<Int32>] = [:]
    private var moduleActions: [ModuleID: [Int32: Termination]] = [:]
    private var moduleEntries: [ModuleID: Set<Int32>] = [:]
    private struct OwnedProcess {
        let pid: Int32
        let category: ManagedProcessCategory
        let moduleID: ModuleID
        let terminate: Termination?
    }
    private var ownedProcesses: [UUID: OwnedProcess] = [:]

    /// Capture monitoring uses an owner token so an old root's delayed removal
    /// cannot unregister another session after the operating system reuses a PID.
    func registerOwnedProcess(pid: Int32, category: ManagedProcessCategory, moduleID: ModuleID) -> UUID {
        let action = identity(pid)
        let token = parent?.registerOwnedProcess(pid: pid, category: category, moduleID: moduleID) ?? UUID()
        return lock.withLock {
            ownedProcesses[token] = OwnedProcess(pid: pid, category: category, moduleID: moduleID, terminate: action)
            return token
        }
    }

    func unregisterOwnedProcess(_ token: UUID) {
        parent?.unregisterOwnedProcess(token)
        _ = lock.withLock { ownedProcesses.removeValue(forKey: token) }
    }

    func register(pid: Int32, category: ManagedProcessCategory) {
        register(pid: pid, category: category, moduleID: nil)
    }

    func register(pid: Int32, category: ManagedProcessCategory, moduleID: ModuleID?) {
        parent?.register(pid: pid, category: category, moduleID: moduleID)
        guard pid > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        entries[category, default: []].insert(pid)
        if let moduleID {
            moduleEntries[moduleID, default: []].insert(pid)
            moduleActions[moduleID, default: [:]][pid] = identity(pid)
        }
    }

    func unregister(pid: Int32, category: ManagedProcessCategory) {
        unregister(pid: pid, category: category, moduleID: nil)
    }

    func unregister(pid: Int32, category: ManagedProcessCategory, moduleID: ModuleID?) {
        lock.lock(); defer { lock.unlock() }
        parent?.unregister(pid: pid, category: category, moduleID: moduleID)
        entries[category]?.remove(pid)
        if let moduleID {
            moduleEntries[moduleID]?.remove(pid)
            moduleActions[moduleID]?[pid] = nil
        } else {
            for id in moduleEntries.keys { moduleEntries[id]?.remove(pid); moduleActions[id]?[pid] = nil }
        }
    }

    func processIDs(for category: ManagedProcessCategory) -> Set<Int32> {
        lock.lock(); defer { lock.unlock() }
        return (entries[category] ?? []).union(ownedProcesses.values.filter { $0.category == category }.map(\.pid))
    }

    func processIDs(for moduleID: ModuleID) -> Set<Int32> {
        lock.lock(); defer { lock.unlock() }
        return (moduleEntries[moduleID] ?? []).union(ownedProcesses.values.filter { $0.moduleID == moduleID }.map(\.pid))
    }

    func processCount(for moduleID: ModuleID) -> Int {
        processIDs(for: moduleID).count
    }
}

protocol ManagedProcessMemorySampling: Sendable {
    func currentProcessResidentMemoryBytes() -> UInt64?
    func residentMemoryBytes(for processIDs: Set<Int32>) -> UInt64
}

private struct ManagedProcessSample: Sendable {
    var languageServerBytes: UInt64 = 0
    var serviceBytes: UInt64 = 0
    var languageServerCount = 0
    var serviceCount = 0
}

/// Tracks the current process's resident memory from application launch.
@MainActor
final class MemoryUsageMonitor: ObservableObject {
    private(set) var currentBytes: UInt64?
    private(set) var averageBytes: UInt64?
    private(set) var peakBytes: UInt64?

    /// Runtime is derived on read instead of being stored, so a sample that
    /// leaves every byte count unchanged publishes nothing at all.
    var elapsedTime: TimeInterval { max(0, Date().timeIntervalSince(startedAt)) }

    private let sampleInterval: TimeInterval
    private let startedAt: Date
    private let logsPerformanceBaseline: Bool
    private let baselineReporter: (String) -> Void
    private let processRegistry: ManagedProcessRegistry
    private let memorySampler: any ManagedProcessMemorySampling
    private var sampleTimer: Timer?
    private var sampleCount: UInt64 = 0
    private var totalSampledBytes: UInt64 = 0
    private var displayedSnapshot: DisplayedSnapshot?
    private var isDetailedUsageVisible = false

    private struct DisplayedSnapshot: Equatable {
        let macidea: String
        let lsp: String
        let service: String
        let total: String
        let peak: String
        let languageServerCount: Int
        let serviceCount: Int
    }

    init(
        sampleInterval: TimeInterval = 5.0,
        startedAt: Date = Date(),
        baselineReporter: @escaping (String) -> Void = { _ in },
        logsPerformanceBaseline: Bool = false,
        processRegistry: ManagedProcessRegistry = ManagedProcessRegistry(),
        memorySampler: any ManagedProcessMemorySampling
    ) {
        self.sampleInterval = sampleInterval
        self.startedAt = startedAt
        self.baselineReporter = baselineReporter
        self.processRegistry = processRegistry
        self.memorySampler = memorySampler
        self.logsPerformanceBaseline = logsPerformanceBaseline
    }

    deinit {
        sampleTimer?.invalidate()
    }

    func start() {
        guard sampleTimer == nil else { return }

        sample()
        let timer = Timer(timeInterval: sampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.sampleOffMainThread()
            }
        }
        // Sampling is a status-bar refresh, so it must never extend a scroll or
        // resize run loop pass to keep its cadence.
        timer.tolerance = sampleInterval / 2
        RunLoop.main.add(timer, forMode: .default)
        sampleTimer = timer
    }

    var currentText: String {
        formatted(currentBytes)
    }

    var averageText: String {
        formatted(averageBytes)
    }

    var peakText: String {
        formatted(peakBytes)
    }

    var runtimeText: String {
        let totalSeconds = max(0, Int(elapsedTime.rounded(.down)))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }
        return "\(seconds)s"
    }

    var samplingIntervalText: String {
        if sampleInterval.rounded() == sampleInterval {
            return "\(Int(sampleInterval))s"
        }
        return String(format: "%.1fs", sampleInterval)
    }

    private(set) var macideaBytes: UInt64?
    private(set) var lspBytes: UInt64 = 0
    private(set) var serviceBytes: UInt64 = 0
    private(set) var languageServerProcessCount = 0
    private(set) var serviceProcessCount = 0
    var totalManagedBytes: UInt64 { currentBytes ?? 0 }
    var macideaText: String { formatted(macideaBytes) }
    var lspText: String { formatted(lspBytes) }
    var serviceText: String { formatted(serviceBytes) }
    var totalText: String { formatted(totalManagedBytes) }

    /// Set while the detailed usage popover is on screen. The popover displays the
    /// running average and runtime, which change on every sample, so it opts back
    /// into per-sample updates that the status bar does not need.
    func setDetailedUsageVisible(_ isVisible: Bool) {
        guard isDetailedUsageVisible != isVisible else { return }
        isDetailedUsageVisible = isVisible
    }

    #if DEBUG
    func sampleForTesting() { sample() }
    #endif

    private func sample() {
        guard let bytes = memorySampler.currentProcessResidentMemoryBytes() else { return }
        let sampler = memorySampler
        apply(
            macideaBytes: bytes,
            managed: Self.managedSample(
                languageServerProcessIDs: processRegistry.processIDs(for: .languageServer),
                serviceProcessIDs: processRegistry.processIDs(for: .service),
                sampler: sampler
            )
        )
    }

    /// Walking the process table costs two `proc_pidinfo` calls for every process
    /// on the machine, which is far too much work to run on the main thread while
    /// the user is scrolling.
    private func sampleOffMainThread() async {
        guard let bytes = memorySampler.currentProcessResidentMemoryBytes() else { return }
        let languageServerProcessIDs = processRegistry.processIDs(for: .languageServer)
        let serviceProcessIDs = processRegistry.processIDs(for: .service)
        let sampler = memorySampler
        let managed = await Task.detached(priority: .utility) {
            Self.managedSample(
                languageServerProcessIDs: languageServerProcessIDs,
                serviceProcessIDs: serviceProcessIDs,
                sampler: sampler
            )
        }.value
        apply(macideaBytes: bytes, managed: managed)
    }

    private nonisolated static func managedSample(
        languageServerProcessIDs: Set<Int32>,
        serviceProcessIDs: Set<Int32>,
        sampler: any ManagedProcessMemorySampling
    ) -> ManagedProcessSample {
        ManagedProcessSample(
            languageServerBytes: sampler.residentMemoryBytes(for: languageServerProcessIDs),
            serviceBytes: sampler.residentMemoryBytes(for: serviceProcessIDs),
            languageServerCount: languageServerProcessIDs.count,
            serviceCount: serviceProcessIDs.count
        )
    }

    private func apply(macideaBytes bytes: UInt64, managed: ManagedProcessSample) {
        let total = bytes + managed.languageServerBytes + managed.serviceBytes
        sampleCount += 1
        totalSampledBytes += total
        let average = totalSampledBytes / sampleCount
        let peak = max(total, peakBytes ?? 0)

        if logsPerformanceBaseline, sampleCount == 1 {
            let milliseconds = Int((elapsedTime * 1_000).rounded())
            baselineReporter("MACIDEA_BASELINE_READY elapsed_ms=\(milliseconds) resident_bytes=\(total)")
        }

        macideaBytes = bytes
        lspBytes = managed.languageServerBytes
        serviceBytes = managed.serviceBytes
        languageServerProcessCount = managed.languageServerCount
        serviceProcessCount = managed.serviceCount
        currentBytes = total
        averageBytes = average
        peakBytes = peak

        // Comparing rendered text rather than raw byte counts means the workbench
        // view tree is only woken when the user can actually see a difference.
        // The running average and runtime are deliberately excluded: both change
        // on every single sample by construction, and both are popover-only.
        let snapshot = DisplayedSnapshot(
            macidea: macideaText,
            lsp: lspText,
            service: serviceText,
            total: totalText,
            peak: peakText,
            languageServerCount: managed.languageServerCount,
            serviceCount: managed.serviceCount
        )
        let isVisibleChange = snapshot != displayedSnapshot
        displayedSnapshot = snapshot

        // The popover shows the average and runtime, so it needs every sample
        // while it is on screen.
        guard isVisibleChange || isDetailedUsageVisible else { return }
        objectWillChange.send()
    }

    private func formatted(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        return ByteCountFormatter.string(
            fromByteCount: Int64(min(bytes, UInt64(Int64.max))),
            countStyle: .memory
        )
    }

}
