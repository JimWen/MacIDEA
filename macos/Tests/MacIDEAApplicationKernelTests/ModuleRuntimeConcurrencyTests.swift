import Foundation
import MacIDEAApplicationKernel
import MacIDEAModuleAPI
import Testing

@MainActor
@Suite("ModuleRuntime activation deduplication")
struct ModuleRuntimeConcurrencyTests {
    @Test
    func concurrentActivateInvokesFactoryOnlyOnceAndReturnsSameInstance() async throws {
        let gate = ActivationTestGate()
        let counter = ActivationCallCounter()
        let runtime = ModuleRuntime()

        let baseManifest = ModuleManifest(
            id: .workspace,
            displayName: "Workspace",
            scope: .workspace
        )
        let depManifest = ModuleManifest(
            id: .languageIntelligence,
            displayName: "Language Intelligence",
            scope: .workspace,
            dependencies: [.module(.workspace)],
            providedCapabilities: [.languageIntelligence]
        )

        try runtime.register(ModuleFactory(manifest: baseManifest) {
            DelayedActivationModule(manifest: baseManifest, gate: gate, counter: counter, capability: nil)
        })
        let capability = DummyCapabilityObject()
        try runtime.register(ModuleFactory(manifest: depManifest) {
            DelayedActivationModule(
                manifest: depManifest,
                gate: nil,
                counter: counter,
                capability: (.languageIntelligence, capability)
            )
        })

        var firstInstance: (any MacIDEAModule)?
        var secondInstance: (any MacIDEAModule)?
        let first = Task<Void, Error> { @MainActor in
            firstInstance = try await runtime.activate(.languageIntelligence)
        }
        let second = Task<Void, Error> { @MainActor in
            secondInstance = try await runtime.activate(.languageIntelligence)
        }
        defer {
            gate.release()
            first.cancel()
            second.cancel()
        }

        try #require(await gate.waitForEntry(timeout: .seconds(2)))
        gate.release()

        try await first.value
        try await second.value

        #expect(firstInstance != nil)
        #expect(firstInstance === secondInstance)
        #expect(counter.creations[.workspace] == 1)
        #expect(counter.creations[.languageIntelligence] == 1)
        #expect(counter.activations[.workspace] == 1)
        #expect(counter.activations[.languageIntelligence] == 1)
        #expect(runtime.capability(.languageIntelligence) === capability)
    }

    @Test
    func shutdownDoesNotDeadlockDuringGatedActivationAndAllowsCleanShutdownAfterwards() async throws {
        let gate = ActivationTestGate()
        let counter = ActivationCallCounter()
        let recoveryStore = ConcurrencyRecoveryStore()
        let runtime = ModuleRuntime(recoveryStore: recoveryStore)

        let manifest = ModuleManifest(
            id: .languageIntelligence,
            displayName: "Language Intelligence",
            scope: .workspace
        )
        try runtime.register(ModuleFactory(manifest: manifest) {
            DelayedActivationModule(manifest: manifest, gate: gate, counter: counter, capability: nil)
        })

        let activation = Task<Void, Error> { @MainActor in
            _ = try await runtime.activate(.languageIntelligence)
        }
        defer {
            gate.release()
            activation.cancel()
        }
        try #require(await gate.waitForEntry(timeout: .seconds(2)))
        #expect(recoveryStore.pendingActivations() == [.languageIntelligence])

        // Shutdown during a gated activation must return immediately without
        // blocking callers such as project-switch teardown, and must clear the
        // pending-activation crash marker so cancellation does not quarantine.
        try await runtime.shutdown(.languageIntelligence)
        #expect(recoveryStore.pendingActivations().isEmpty)

        gate.release()
        await #expect(throws: CancellationError.self) {
            try await activation.value
        }
        #expect(recoveryStore.pendingActivations().isEmpty)
        #expect(counter.creations[.languageIntelligence] == 1)

        // The stale activation must shut itself down instead of installing into
        // the already torn-down runtime.
        let snapshotAfterRelease = try runtime.snapshot(for: .languageIntelligence)
        #expect(snapshotAfterRelease.state == .inactive)
        #expect(!snapshotAfterRelease.isInstantiated)
        #expect(counter.shutdowns[.languageIntelligence] == 1)

        // A subsequent shutdown remains an idempotent no-op.
        try await runtime.shutdown(.languageIntelligence)
        let snapshot = try runtime.snapshot(for: .languageIntelligence)
        #expect(snapshot.state == .inactive)
        #expect(!snapshot.isInstantiated)
        #expect(counter.shutdowns[.languageIntelligence] == 1)
    }

    @Test
    func staleActivationDoesNotClobberCapabilitiesResourcesOrFreshGenerationAfterShutdown() async throws {
        let staleGate = ActivationTestGate()
        let counter = ActivationCallCounter()
        let runtime = ModuleRuntime()
        let staleCapability = DummyCapabilityObject()
        let freshCapability = DummyCapabilityObject()
        let staleResource = TrackedConcurrencyResource()
        let freshResource = TrackedConcurrencyResource()

        let manifest = ModuleManifest(
            id: .languageIntelligence,
            displayName: "Language Intelligence",
            scope: .workspace,
            providedCapabilities: [.languageIntelligence]
        )
        var buildIndex = 0
        try runtime.register(ModuleFactory(manifest: manifest) {
            buildIndex += 1
            if buildIndex == 1 {
                return DelayedActivationModule(
                    manifest: manifest,
                    gate: staleGate,
                    counter: counter,
                    capability: (.languageIntelligence, staleCapability),
                    resource: staleResource
                )
            }
            return DelayedActivationModule(
                manifest: manifest,
                gate: nil,
                counter: counter,
                capability: (.languageIntelligence, freshCapability),
                resource: freshResource
            )
        })

        // 1. Start generation 0 activation and hold it at the explicit gate.
        let staleActivation = Task<Void, Error> { @MainActor in
            _ = try await runtime.activate(.languageIntelligence)
        }
        defer {
            staleGate.release()
            staleActivation.cancel()
        }
        try #require(await staleGate.waitForEntry(timeout: .seconds(2)))

        // 2. Non-blocking shutdown advances the generation without awaiting staleActivation.
        try await runtime.shutdown(.languageIntelligence)
        #expect(runtime.capability(.languageIntelligence) == nil)
        #expect(try !runtime.snapshot(for: .languageIntelligence).isInstantiated)

        // 3. Activate a brand-new generation while the stale activation is still suspended.
        let freshInstance = try await runtime.activate(.languageIntelligence)
        #expect(runtime.capability(.languageIntelligence) === freshCapability)
        #expect(freshResource.isModuleResourceActive)

        // 4. Release the stale activation: it must cleanly shut down only itself and
        //    its own resources, leaving the fresh generation completely intact.
        staleGate.release()
        await #expect(throws: CancellationError.self) {
            try await staleActivation.value
        }

        #expect(counter.creations[.languageIntelligence] == 2)
        #expect(counter.shutdowns[.languageIntelligence] == 1)
        #expect(!staleResource.isModuleResourceActive)
        #expect(staleResource.stopCount >= 1)
        #expect(freshResource.isModuleResourceActive)
        #expect(freshResource.stopCount == 0)
        #expect(runtime.capability(.languageIntelligence) === freshCapability)
        let snapshot = try runtime.snapshot(for: .languageIntelligence)
        #expect(snapshot.state == .active)
        #expect(snapshot.isInstantiated)
        #expect(try await runtime.activate(.languageIntelligence) === freshInstance)
    }

    @Test
    func suspendedShutdownCompletionDoesNotClearConcurrentFreshActivation() async throws {
        let shutdownGate = ActivationTestGate()
        let counter = ActivationCallCounter()
        let runtime = ModuleRuntime()
        let oldCapability = DummyCapabilityObject()
        let freshCapability = DummyCapabilityObject()
        let oldResource = TrackedConcurrencyResource()
        let freshResource = TrackedConcurrencyResource()

        let manifest = ModuleManifest(
            id: .languageIntelligence,
            displayName: "Language Intelligence",
            scope: .workspace,
            providedCapabilities: [.languageIntelligence]
        )
        var buildIndex = 0
        try runtime.register(ModuleFactory(manifest: manifest) {
            buildIndex += 1
            if buildIndex == 1 {
                return DelayedActivationModule(
                    manifest: manifest,
                    gate: nil,
                    shutdownGate: shutdownGate,
                    counter: counter,
                    capability: (.languageIntelligence, oldCapability),
                    resource: oldResource
                )
            }
            return DelayedActivationModule(
                manifest: manifest,
                gate: nil,
                shutdownGate: nil,
                counter: counter,
                capability: (.languageIntelligence, freshCapability),
                resource: freshResource
            )
        })

        // 1. Activate initial generation.
        _ = try await runtime.activate(.languageIntelligence)
        #expect(runtime.capability(.languageIntelligence) === oldCapability)

        // 2. Begin shutdown and pause it inside the old instance's shutdown().
        let shutdownTask = Task<Void, Error> { @MainActor in
            try await runtime.shutdown(.languageIntelligence)
        }
        defer {
            shutdownGate.release()
            shutdownTask.cancel()
        }
        try #require(await shutdownGate.waitForEntry(timeout: .seconds(2)))

        // 3. Concurrently activate a brand-new generation while shutdown is suspended.
        let freshInstance = try await runtime.activate(.languageIntelligence)
        #expect(runtime.capability(.languageIntelligence) === freshCapability)
        #expect(freshResource.isModuleResourceActive)

        // 4. Resume and finish the older shutdown: it must NOT clear the fresh instance,
        //    its capability, its resources, or its .active state.
        shutdownGate.release()
        try await shutdownTask.value

        #expect(counter.creations[.languageIntelligence] == 2)
        #expect(counter.shutdowns[.languageIntelligence] == 1)
        #expect(!oldResource.isModuleResourceActive)
        #expect(freshResource.isModuleResourceActive)
        #expect(freshResource.stopCount == 0)
        #expect(runtime.capability(.languageIntelligence) === freshCapability)
        let snapshot = try runtime.snapshot(for: .languageIntelligence)
        #expect(snapshot.state == .active)
        #expect(snapshot.isInstantiated)
        #expect(try await runtime.activate(.languageIntelligence) === freshInstance)
    }

    @Test
    func failedShutdownResourceRemainsOwnedAfterConcurrentFreshActivation() async throws {
        let shutdownGate = ActivationTestGate()
        let counter = ActivationCallCounter()
        let runtime = ModuleRuntime()
        let stickyResource = TrackedConcurrencyResource(refuseFirstStop: true)
        let freshResource = TrackedConcurrencyResource()

        let manifest = ModuleManifest(
            id: .languageIntelligence,
            displayName: "Language Intelligence",
            scope: .workspace
        )
        var buildIndex = 0
        try runtime.register(ModuleFactory(manifest: manifest) {
            buildIndex += 1
            if buildIndex == 1 {
                return DelayedActivationModule(
                    manifest: manifest,
                    gate: nil,
                    shutdownGate: shutdownGate,
                    counter: counter,
                    capability: nil,
                    resource: stickyResource
                )
            }
            return DelayedActivationModule(
                manifest: manifest,
                gate: nil,
                shutdownGate: nil,
                counter: counter,
                capability: nil,
                resource: freshResource
            )
        })

        _ = try await runtime.activate(.languageIntelligence)
        let shutdownTask = Task<Void, Error> { @MainActor in
            try await runtime.shutdown(.languageIntelligence)
        }
        defer {
            shutdownGate.release()
            shutdownTask.cancel()
        }
        try #require(await shutdownGate.waitForEntry(timeout: .seconds(2)))

        // Fresh generation activates while shutdown is suspended.
        _ = try await runtime.activate(.languageIntelligence)

        // Release shutdown: stickyResource refuses its first stop, so shutdown throws
        // activeResourcesRemain and must transfer stickyResource into the current scope.
        shutdownGate.release()
        await #expect(throws: ModuleRuntimeError.activeResourcesRemain(
            module: .languageIntelligence,
            kinds: ["concurrency-test-resource"]
        )) {
            try await shutdownTask.value
        }

        // Subsequent shutdown must retry and stop BOTH stickyResource and freshResource.
        try await runtime.shutdown(.languageIntelligence)
        #expect(!stickyResource.isModuleResourceActive)
        #expect(stickyResource.stopCount == 2)
        #expect(!freshResource.isModuleResourceActive)
        #expect(freshResource.stopCount == 1)
    }
}

private final class DummyCapabilityObject: NSObject {}

private final class ConcurrencyRecoveryStore: ModuleRecoveryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [ModuleID] = []
    private var quarantined: Set<ModuleID> = []

    func pendingActivation() -> ModuleID? { lock.withLock { pending.first } }
    func setPendingActivation(_ moduleID: ModuleID?) { lock.withLock { pending = moduleID.map { [$0] } ?? [] } }
    func pendingActivations() -> [ModuleID] { lock.withLock { pending } }
    func setPendingActivations(_ moduleIDs: [ModuleID]) { lock.withLock { pending = moduleIDs } }
    func isQuarantined(_ moduleID: ModuleID) -> Bool { lock.withLock { quarantined.contains(moduleID) } }
    func setQuarantined(_ isQuarantined: Bool, for moduleID: ModuleID) {
        lock.withLock {
            if isQuarantined {
                quarantined.insert(moduleID)
            } else {
                quarantined.remove(moduleID)
            }
        }
    }
}

@MainActor
private final class TrackedConcurrencyResource: ModuleResource {
    let moduleResourceKind = "concurrency-test-resource"
    private(set) var isModuleResourceActive = true
    private(set) var stopCount = 0
    private var refuseFirstStop: Bool

    init(refuseFirstStop: Bool = false) {
        self.refuseFirstStop = refuseFirstStop
    }

    func stopModuleResource() async {
        stopCount += 1
        if refuseFirstStop {
            refuseFirstStop = false
            return
        }
        isModuleResourceActive = false
    }
}

@MainActor
private final class ActivationCallCounter {
    var creations: [ModuleID: Int] = [:]
    var activations: [ModuleID: Int] = [:]
    var shutdowns: [ModuleID: Int] = [:]
}

@MainActor
private final class DelayedActivationModule: MacIDEAModule {
    let manifest: ModuleManifest
    private let gate: ActivationTestGate?
    private let shutdownGate: ActivationTestGate?
    private let counter: ActivationCallCounter
    private let capability: (ModuleCapabilityID, AnyObject)?
    private let resource: TrackedConcurrencyResource?

    init(
        manifest: ModuleManifest,
        gate: ActivationTestGate?,
        shutdownGate: ActivationTestGate? = nil,
        counter: ActivationCallCounter,
        capability: (ModuleCapabilityID, AnyObject)?,
        resource: TrackedConcurrencyResource? = nil
    ) {
        self.manifest = manifest
        self.gate = gate
        self.shutdownGate = shutdownGate
        self.counter = counter
        self.capability = capability
        self.resource = resource
        counter.creations[manifest.id, default: 0] += 1
    }

    func activate(context: ModuleContext) async throws {
        counter.activations[manifest.id, default: 0] += 1
        if let gate {
            await gate.enterAndWait()
        }
        if let resource {
            _ = context.resources.register(resource)
        }
    }

    func prepareForSleep() async throws {}
    func sleep() async {}
    func shutdown() async {
        counter.shutdowns[manifest.id, default: 0] += 1
        if let shutdownGate {
            await shutdownGate.enterAndWait()
        }
    }

    func exportedCapabilities() -> [ModuleCapabilityID: AnyObject] {
        guard let capability else { return [:] }
        return [capability.0: capability.1]
    }
}

@MainActor
private final class ActivationTestGate {
    private var entered = false
    private var released = false
    private var entryWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        let waiters = Array(entryWaiters.values)
        let tasks = Array(timeoutTasks.values)
        entryWaiters.removeAll()
        timeoutTasks.removeAll()
        tasks.forEach { $0.cancel() }
        for waiter in waiters { waiter.resume(returning: true) }
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitForEntry(timeout: Duration) async -> Bool {
        if entered { return true }
        let waiterID = UUID()
        return await withCheckedContinuation { continuation in
            entryWaiters[waiterID] = continuation
            timeoutTasks[waiterID] = Task { @MainActor [weak self] in
                // test-stability: allow(swift-real-sleep) reason: the gate deadline bounds a failed asynchronous test while successful signaling remains continuation-driven.
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, let self,
                      let waiter = self.entryWaiters.removeValue(forKey: waiterID) else { return }
                self.timeoutTasks.removeValue(forKey: waiterID)
                waiter.resume(returning: false)
            }
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
