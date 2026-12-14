import Foundation
import MacIDEAModuleAPI

@MainActor
public final class ModuleResourceScope: ModuleResourceManaging, ModuleLeaseManaging {
    private struct RegisteredResource {
        let value: any ModuleResource
        let kind: String
    }

    public let moduleID: ModuleID
    private var resources: [UUID: RegisteredResource] = [:]
    private var isSealed = false
    private var retiring: [UUID: RegisteredResource] = [:]
    private(set) var inFlightStops: [ObjectIdentifier: ModuleTask] = [:]
    private var drainCheck: Task<Void, Never>?
    var onDrain: (() -> Void)? {
        didSet {
            drainCheck?.cancel()
            drainCheck = nil
            if onDrain != nil { checkDrain() }
        }
    }

    // A stop can return at its own deadline before a terminal event arrives.
    // Some resources do not unregister explicitly. Observe only quarantined
    // scopes, without retaining them or issuing a second stop.
    private func checkDrain(after delay: Duration = .milliseconds(50)) {
        guard inFlightStops.isEmpty else { return }
        retiring = retiring.filter { $0.value.value.isModuleResourceActive }
        guard let onDrain else { return }
        if drained {
            self.onDrain = nil
            onDrain()
        } else if drainCheck == nil {
            drainCheck = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                self?.drainCheck = nil
                self?.checkDrain(after: min(delay * 2, .seconds(1)))
            }
        }
    }
    public var activeResourceCount: Int {
        resources.values.filter { $0.value.isModuleResourceActive }.count
            + retiring.values.filter { $0.value.isModuleResourceActive }.count
    }
    var drained: Bool { inFlightStops.isEmpty && activeResourceCount == 0 }
    public func seal() { isSealed = true }

    private var leases: [UUID: String] = [:]
    public private(set) var lastActivityAt: Date?

    public init(moduleID: ModuleID) {
        self.moduleID = moduleID
    }

    @discardableResult
    public func register(_ resource: any ModuleResource) -> UUID {
        let id = UUID()
        let entry = RegisteredResource(value: resource, kind: resource.moduleResourceKind)
        if isSealed {
            if let existing = retiring.first(where: { $0.value.value === resource }) { return existing.key }
            retiring[id] = entry
            startStop(entry)
        } else {
            resources[id] = entry
        }
        touch()
        return id
    }

    public func unregisterResource(id: UUID) {
        guard let resource = resources[id] ?? retiring[id] else { return }
        guard !resource.value.isModuleResourceActive else {
            touch()
            return
        }
        resources.removeValue(forKey: id)
        if retiring.removeValue(forKey: id) != nil { checkDrain() }
        touch()
    }

    public func resourceSnapshots() -> [ModuleResourceSnapshot] {
        return resources.merging(retiring) { first, _ in first }.map { id, resource in
            ModuleResourceSnapshot(
                id: id,
                kind: resource.kind,
                isActive: resource.value.isModuleResourceActive
            )
        }.sorted { lhs, rhs in
            if lhs.kind == rhs.kind { return lhs.id.uuidString < rhs.id.uuidString }
            return lhs.kind < rhs.kind
        }
    }

    public func acquireLease(reason: String) -> ModuleLease {
        let leaseID = UUID()
        leases[leaseID] = reason
        touch()
        return ModuleLease(id: leaseID, reason: reason) { [weak self] id in
            self?.releaseLease(id: id)
        }
    }

    public var activeLeaseReasons: [String] {
        leases.values.sorted()
    }

    public var activity: ModuleActivity {
        ModuleActivity(
            activeLeaseCount: leases.count,
            activeResourceCount: resourceSnapshots().filter(\.isActive).count,
            lastActivityAt: lastActivityAt
        )
    }

    public func recordActivity(at date: Date = Date()) {
        lastActivityAt = date
    }

    private func startStop(_ entry: RegisteredResource) {
        let key = ObjectIdentifier(entry.value)
        guard inFlightStops[key] == nil else { return }
        inFlightStops[key] = ModuleTask { [self] in
            await entry.value.stopModuleResource()
            inFlightStops[key] = nil
            checkDrain()
        }
    }

    public func stopAllResources(timeoutPerResource: Duration = .seconds(2)) async {
        seal()
        let deadline = ContinuousClock.now.advanced(by: timeoutPerResource)
        let batch = resources.merging(retiring) { first, _ in first }
        resources.removeAll()
        retiring = batch.filter { $0.value.value.isModuleResourceActive }
        for entry in retiring.values { startStop(entry) }
        while let stop = inFlightStops.values.first {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero, await stop.join(timeout: remaining) else { break }
        }
        // A resource which explicitly refused to stop stays visible for a later retry.
        releaseStoppedResources()
    }

    public func releaseStoppedResources() {
        retiring = retiring.filter { $0.value.value.isModuleResourceActive }
        resources = resources.filter { $0.value.value.isModuleResourceActive }
        touch()
    }

    public func adoptActiveResources(from other: ModuleResourceScope) {
        var adopted = false
        for (id, entry) in other.resources.merging(other.retiring, uniquingKeysWith: { first, _ in first }) where entry.value.isModuleResourceActive {
            if resources[id] == nil {
                resources[id] = entry
                adopted = true
            }
        }
        if adopted {
            touch()
        }
    }

    private func releaseLease(id: UUID) {
        leases.removeValue(forKey: id)
        touch()
    }

    private func touch() {
        recordActivity()
    }
}
