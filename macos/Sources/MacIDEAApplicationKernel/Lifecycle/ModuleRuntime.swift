import Foundation
import MacIDEAModuleAPI

@MainActor
public final class ModuleRuntime: ModuleCapabilityResolver, ModuleEventPublishing, ModuleContributionPublishing {
    @MainActor
    private final class ModuleTeardownRecord {
        enum Mode { case sleep, shutdown }
        enum Phase { case preparingForSleep, stoppingInstance, stoppingResources, completed }
        let generation: UInt64
        var mode: Mode
        var phase = Phase.preparingForSleep
        var hasCalledShutdown = false
        let instance: any MacIDEAModule
        let scope: ModuleResourceScope
        var teardownTask: Task<Void, Never>!
        var declined: Error?
        var finished = false

        init(generation: UInt64, mode: Mode, instance: any MacIDEAModule, scope: ModuleResourceScope) {
            self.generation = generation
            self.mode = mode
            self.instance = instance
            self.scope = scope
        }
    }

    private var inFlightTeardowns: [ModuleID: ModuleTeardownRecord] = [:]
    private var quarantinedTeardowns: [ModuleID: ModuleTeardownRecord] = [:]
    public private(set) var isShuttingDownAll = false
    private var shutdownEpoch: UInt64 = 0
    public var refreshActivityLeases: @MainActor () -> Void = {}
    private var shutdownAllTask: Task<Void, Never>?
    private let teardownTimeout: Duration
    private let terminateProcesses: @MainActor (ModuleID) -> Void

    private struct Entry {
        let factory: ModuleFactory
        var resources: ModuleResourceScope
        var isEnabled: Bool
        var isQuarantined: Bool
        let isSuppressedBySafeMode: Bool
        var state: ModuleState
        var instance: (any MacIDEAModule)?
        var generation: UInt64 = 0
    }

    @MainActor
    private final class ActivationResultBox {
        var instance: (any MacIDEAModule)?
    }

    private struct InFlightActivation {
        let id: UUID
        let generation: UInt64
        let task: Task<Void, Error>
        let result: ActivationResultBox
    }

    private var availableContributionIDs: [ModuleContributionPlacement: Set<String>] = [:]

    private func indexAvailableContributions() {
        var index: [ModuleContributionPlacement: Set<String>] = [:]
        for entry in entries.values where entry.isEnabled {
            for contribution in entry.factory.contributions {
                index[contribution.placement, default: []].insert(contribution.id)
            }
        }
        availableContributionIDs = index
    }

    public func offersContribution(_ id: String, at placement: ModuleContributionPlacement) -> Bool {
        availableContributionIDs[placement]?.contains(id) == true
    }

    private var entries: [ModuleID: Entry] = [:]
    private var activatingTasks: [ModuleID: InFlightActivation] = [:]
    private var capabilities: [ModuleCapabilityID: (provider: ModuleID, value: AnyObject)] = [:]
    private var eventObservers: [UUID: @MainActor (ModuleEvent) -> Void] = [:]
    private var moduleContributions: [ModuleID: [ModuleContribution]] = [:]
    private let workspaceURL: URL?
    private let configurationStore: (any ModuleConfigurationStore)?
    private let recoveryStore: (any ModuleRecoveryStore)?
    private let launchMode: ModuleLaunchMode

    public init(
        workspaceURL: URL? = nil,
        configurationStore: (any ModuleConfigurationStore)? = nil,
        recoveryStore: (any ModuleRecoveryStore)? = nil,
        launchMode: ModuleLaunchMode = .normal,
        teardownTimeout: Duration = .seconds(2),
        terminateProcesses: @escaping @MainActor (ModuleID) -> Void = { _ in }
    ) {
        self.teardownTimeout = teardownTimeout
        self.terminateProcesses = terminateProcesses
        self.workspaceURL = workspaceURL
        self.configurationStore = configurationStore
        self.recoveryStore = recoveryStore
        self.launchMode = launchMode
        let pendingActivations = recoveryStore?.pendingActivations() ?? []
        for pending in pendingActivations {
            recoveryStore?.setQuarantined(true, for: pending)
        }
        if !pendingActivations.isEmpty {
            recoveryStore?.setPendingActivations([])
        }
    }

    public func register(_ factory: ModuleFactory, enabled: Bool? = nil) throws {
        let id = factory.manifest.id
        guard entries[id] == nil else { throw ModuleRuntimeError.duplicateModule(id) }
        let configuredEnabled = enabled
            ?? configurationStore?.enabledState(for: id)
            ?? (factory.manifest.defaultState == .enabled)
        let isQuarantined = !factory.manifest.isRequired
            && (recoveryStore?.isQuarantined(id) ?? false)
        if factory.manifest.isRequired, recoveryStore?.isQuarantined(id) == true {
            recoveryStore?.setQuarantined(false, for: id)
        }
        let isSuppressedBySafeMode = launchMode == .safeMode && !factory.manifest.isRequired
        let isEnabled = configuredEnabled && !isQuarantined && !isSuppressedBySafeMode
        entries[id] = Entry(
            factory: factory,
            resources: ModuleResourceScope(moduleID: id),
            isEnabled: isEnabled,
            isQuarantined: isQuarantined,
            isSuppressedBySafeMode: isSuppressedBySafeMode,
            state: isEnabled ? .inactive : .disabled,
            instance: nil
        )
        if isEnabled {
            for contribution in factory.contributions {
                availableContributionIDs[contribution.placement, default: []].insert(contribution.id)
            }
        }
        publishStateChanged(id)
    }

    public func validateGraph() throws {
        let capabilityProviders = Dictionary(grouping: entries.values.flatMap { entry in
            entry.factory.manifest.providedCapabilities.map { ($0, entry.factory.manifest.id) }
        }, by: \.0)

        for (capability, values) in capabilityProviders where values.count > 1 {
            throw ModuleRuntimeError.capabilityCollision(
                capability: capability,
                providers: values.map(\.1).sorted()
            )
        }

        for entry in entries.values {
            for dependency in entry.factory.manifest.dependencies {
                switch dependency {
                case .module(let dependencyID):
                    guard entries[dependencyID] != nil else {
                        throw ModuleRuntimeError.missingModuleDependency(
                            module: entry.factory.manifest.id,
                            dependency: dependencyID
                        )
                    }
                case .capability(let capability):
                    guard capabilityProviders[capability] != nil else {
                        throw ModuleRuntimeError.missingCapabilityDependency(
                            module: entry.factory.manifest.id,
                            capability: capability
                        )
                    }
                }
            }
        }

        var visited: Set<ModuleID> = []
        var visiting: [ModuleID] = []
        for id in entries.keys.sorted() {
            try visit(id, visited: &visited, visiting: &visiting)
        }
    }

    public func startEagerModules() async throws {
        try validateGraph()
        let eagerModuleIDs = entries.values
            .filter { $0.isEnabled && $0.factory.manifest.activationPolicy == .eager }
            .map { $0.factory.manifest.id }
            .sorted()
        for id in eagerModuleIDs {
            try await activate(id)
        }
    }

    @discardableResult
    public func activate(_ id: ModuleID) async throws -> any MacIDEAModule {
        guard !isShuttingDownAll else { throw ModuleRuntimeError.runtimeShuttingDown }
        return try await activate(id, ancestors: [])
    }

    private func activate(
        _ id: ModuleID,
        ancestors: Set<ModuleID>
    ) async throws -> any MacIDEAModule {
        guard !isShuttingDownAll else { throw ModuleRuntimeError.runtimeShuttingDown }
        let epoch = shutdownEpoch
        while let record = inFlightTeardowns[id] {
            try await join(record, id: id)
            guard !isShuttingDownAll, epoch == shutdownEpoch else { throw ModuleRuntimeError.runtimeShuttingDown }
        }
        guard quarantinedTeardowns[id] == nil else { throw ModuleRuntimeError.moduleQuarantined(id) }
        if ancestors.contains(id) {
            throw ModuleRuntimeError.dependencyCycle([id])
        }
        guard let initialEntry = entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
        guard !initialEntry.isQuarantined else { throw ModuleRuntimeError.moduleQuarantined(id) }
        guard !initialEntry.isSuppressedBySafeMode else {
            throw ModuleRuntimeError.optionalModuleUnavailableInSafeMode(id)
        }
        guard initialEntry.isEnabled else { throw ModuleRuntimeError.moduleDisabled(id) }
        if let instance = initialEntry.instance,
           initialEntry.state == .active || initialEntry.state == .idle {
            return instance
        }
        if let inFlight = activatingTasks[id] {
            try await inFlight.task.value
            if let instance = inFlight.result.instance,
               entries[id]?.generation == inFlight.generation,
               entries[id]?.instance === instance {
                return instance
            }
            throw CancellationError()
        }

        let activationID = UUID()
        var startingEntry = initialEntry
        // Advance generation on activation start too so an in-flight shutdown
        // suspended on an older instance cannot clear this fresh activation.
        startingEntry.generation &+= 1
        let activationGeneration = startingEntry.generation
        entries[id] = startingEntry
        let resultBox = ActivationResultBox()
        let nextAncestors = ancestors.union([id])
        let task = Task<Void, Error> { @MainActor in
            defer {
                if self.activatingTasks[id]?.id == activationID {
                    self.activatingTasks.removeValue(forKey: id)
                }
            }

            let dependencies = self.entries[id]?.factory.manifest.dependencies.sorted(by: self.dependencyOrder) ?? []
            for dependency in dependencies {
                switch dependency {
                case .module(let dependencyID):
                    _ = try await self.activate(dependencyID, ancestors: nextAncestors)
                case .capability(let capabilityID):
                    guard let provider = self.providerID(for: capabilityID) else {
                        throw ModuleRuntimeError.missingCapabilityDependency(module: id, capability: capabilityID)
                    }
                    _ = try await self.activate(provider, ancestors: nextAncestors)
                }
            }

            guard var entry = self.entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
            guard !self.isShuttingDownAll, entry.generation == activationGeneration else { throw CancellationError() }
            guard !entry.isQuarantined else { throw ModuleRuntimeError.moduleQuarantined(id) }
            guard !entry.isSuppressedBySafeMode else {
                throw ModuleRuntimeError.optionalModuleUnavailableInSafeMode(id)
            }
            guard entry.isEnabled else { throw ModuleRuntimeError.moduleDisabled(id) }
            if let instance = entry.instance, entry.state == .active || entry.state == .idle {
                resultBox.instance = instance
                return
            }

            if !entry.factory.manifest.isRequired {
                self.addPendingActivation(id)
            }
            entry.state = .activating
            self.entries[id] = entry
            self.publishStateChanged(id)
            let activationResources = entry.resources
            var activatingInstance: (any MacIDEAModule)?
            var cleanedUpStale = false
            do {
                let instance = try entry.instance ?? entry.factory.makeModule()
                activatingInstance = instance
                let context = ModuleContext(
                    moduleID: id,
                    workspaceURL: self.workspaceURL,
                    capabilities: self,
                    events: self,
                    resources: activationResources,
                    leases: activationResources,
                    contributions: self
                )
                try await instance.activate(context: context)
                // Re-validate the module generation after resuming so a non-blocking
                // shutdown that ran during activation prevents stale re-installation.
                guard var latest = self.entries[id],
                      !self.isShuttingDownAll, latest.generation == activationGeneration,
                      latest.isEnabled,
                      !latest.isQuarantined,
                      !latest.isSuppressedBySafeMode else {
                    cleanedUpStale = true
                    activatingInstance = nil
                    resultBox.instance = nil
                    if self.activatingTasks[id] == nil || self.activatingTasks[id]?.id == activationID {
                        self.removePendingActivation(id)
                    }
                    await instance.shutdown()
                    await activationResources.stopAllResources()
                    activationResources.releaseStoppedResources()
                    if activationResources.resourceSnapshots().contains(where: \.isActive),
                       let currentEntry = self.entries[id] {
                        currentEntry.resources.adoptActiveResources(from: activationResources)
                    }
                    throw CancellationError()
                }
                latest.resources.recordActivity()
                latest.instance = instance
                latest.state = .active
                self.entries[id] = latest
                resultBox.instance = instance
                try self.publishCapabilities(of: instance, manifest: latest.factory.manifest)
                let instanceContributions = instance.contributions().sorted(by: self.contributionOrder)
                guard instanceContributions == latest.factory.contributions else {
                    throw ModuleRuntimeError.contributionCatalogMismatch(id)
                }
                for contribution in latest.factory.contributions {
                    self.register(contribution, for: id)
                }
                self.publish(ModuleEvent(source: id, name: "module.activated"))
                self.publishStateChanged(id)
                self.removePendingActivation(id)
            } catch {
                if cleanedUpStale {
                    throw error
                }
                if self.activatingTasks[id] == nil || self.activatingTasks[id]?.id == activationID {
                    self.removePendingActivation(id)
                }
                if let activatingInstance {
                    await activatingInstance.shutdown()
                }
                await activationResources.stopAllResources()
                if self.entries[id]?.generation != activationGeneration {
                    // Shutdown invalidated this activation while it was in flight;
                    // tear down stale resources and transfer any still-active ones
                    // back to the live entry so ownership is never leaked.
                    activationResources.releaseStoppedResources()
                    if activationResources.resourceSnapshots().contains(where: \.isActive),
                       let currentEntry = self.entries[id] {
                        currentEntry.resources.adoptActiveResources(from: activationResources)
                    }
                    resultBox.instance = nil
                    throw error
                }
                let currentEntry = self.entries[id] ?? entry
                let activeKinds = activationResources.resourceSnapshots().filter(\.isActive).map(\.kind)
                activationResources.releaseStoppedResources()
                self.removeCapabilities(providedBy: id)
                self.removeContributions(for: id)
                var failedEntry = currentEntry
                failedEntry.instance = nil
                resultBox.instance = nil
                if !activeKinds.isEmpty {
                    failedEntry.state = .failed(message: "Resources remain active after failed activation")
                    self.entries[id] = failedEntry
                    self.publishStateChanged(id)
                    throw ModuleRuntimeError.activeResourcesRemain(module: id, kinds: activeKinds)
                }
                failedEntry.resources = ModuleResourceScope(moduleID: id)
                failedEntry.state = .failed(message: error.localizedDescription)
                self.entries[id] = failedEntry
                self.publishStateChanged(id)
                throw error
            }
        }
        activatingTasks[id] = InFlightActivation(
            id: activationID,
            generation: activationGeneration,
            task: task,
            result: resultBox
        )
        try await task.value
        if let instance = resultBox.instance,
           entries[id]?.generation == activationGeneration,
           entries[id]?.instance === instance {
            return instance
        }
        throw CancellationError()
    }

    public func setEnabled(_ enabled: Bool, for id: ModuleID) async throws {
        guard var entry = entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
        if enabled, quarantinedTeardowns[id] != nil { throw ModuleRuntimeError.moduleQuarantined(id) }
        if enabled, entry.isSuppressedBySafeMode {
            throw ModuleRuntimeError.optionalModuleUnavailableInSafeMode(id)
        }
        if enabled, entry.isQuarantined {
            entry.isQuarantined = false
            recoveryStore?.setQuarantined(false, for: id)
        }
        guard entry.isEnabled != enabled else {
            entries[id] = entry
            return
        }
        if enabled {
            entry.isEnabled = true
            entry.state = .inactive
            entries[id] = entry
            indexAvailableContributions()
            if entry.factory.manifest.activationPolicy == .eager {
                _ = try await activate(id)
            }
        } else {
            guard !entry.factory.manifest.isRequired else {
                throw ModuleRuntimeError.requiredModuleCannotBeDisabled(id)
            }
            let dependents = enabledDependents(of: id)
            guard dependents.isEmpty else {
                throw ModuleRuntimeError.enabledDependentsPreventDisable(module: id, dependents: dependents)
            }
            entries[id] = entry
            try await shutdown(id)
            guard var stopped = entries[id] else { return }
            stopped.isEnabled = false
            stopped.state = .disabled
            entries[id] = stopped
            indexAvailableContributions()
        }
        configurationStore?.setEnabledState(enabled, for: id)
        publishStateChanged(id)
    }

    private func enabledDependents(of moduleID: ModuleID) -> [ModuleID] {
        let provided = entries[moduleID]?.factory.manifest.providedCapabilities ?? []
        return entries.values.compactMap { candidate in
            guard candidate.isEnabled, candidate.factory.manifest.id != moduleID else { return nil }
            let depends = candidate.factory.manifest.dependencies.contains { dependency in
                switch dependency {
                case .module(let id): id == moduleID
                case .capability(let capability): provided.contains(capability)
                }
            }
            return depends ? candidate.factory.manifest.id : nil
        }.sorted()
    }

    private func instantiatedDependents(of moduleID: ModuleID) -> [ModuleID] {
        let provided = entries[moduleID]?.factory.manifest.providedCapabilities ?? []
        return entries.values.compactMap { candidate in
            guard candidate.instance != nil || activatingTasks[candidate.factory.manifest.id] != nil || inFlightTeardowns[candidate.factory.manifest.id] != nil || quarantinedTeardowns[candidate.factory.manifest.id] != nil, candidate.factory.manifest.id != moduleID else { return nil }
            let depends = candidate.factory.manifest.dependencies.contains { dependency in
                switch dependency {
                case .module(let id): id == moduleID
                case .capability(let capability): provided.contains(capability)
                }
            }
            return depends ? candidate.factory.manifest.id : nil
        }.sorted()
    }

    public func markIdle(_ id: ModuleID) throws {
        guard var entry = entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
        guard entry.instance != nil else { return }
        entry.state = .idle
        entry.resources.recordActivity()
        entries[id] = entry
        publishStateChanged(id)
    }

    public func sleep(_ id: ModuleID) async throws {
        guard !isShuttingDownAll else { throw ModuleRuntimeError.runtimeShuttingDown }
        guard quarantinedTeardowns[id] == nil else { throw ModuleRuntimeError.moduleQuarantined(id) }
        guard inFlightTeardowns[id] == nil, activatingTasks[id] == nil else {
            throw ModuleRuntimeError.teardownInProgress(id)
        }
        refreshActivityLeases()
        guard var entry = entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
        let dependents = instantiatedDependents(of: id)
        guard dependents.isEmpty else {
            let reason = "Active dependents: \(dependents.map(\.rawValue).joined(separator: ", "))"
            entry.state = .sleepBlocked(reason: reason)
            entries[id] = entry
            publishStateChanged(id)
            throw ModuleRuntimeError.activeDependentsPreventSleep(module: id, dependents: dependents)
        }
        guard let instance = entry.instance else {
            if entry.isEnabled { entry.state = .sleeping }
            entries[id] = entry
            publishStateChanged(id)
            return
        }
        let reasons = entry.resources.activeLeaseReasons
        guard reasons.isEmpty else {
            entry.state = .sleepBlocked(reason: reasons.joined(separator: ", "))
            entries[id] = entry
            publishStateChanged(id)
            throw ModuleRuntimeError.activeLeasesPreventSleep(module: id, reasons: reasons)
        }

        let record = detach(id, instance: instance, mode: .sleep)
        try await join(record, id: id)
        if let error = record.declined { throw error }
    }

    private func detach(
        _ id: ModuleID, instance: any MacIDEAModule, mode: ModuleTeardownRecord.Mode
    ) -> ModuleTeardownRecord {
        var entry = entries[id]!
        entry.generation &+= 1
        let record = ModuleTeardownRecord(
            generation: entry.generation, mode: mode, instance: instance, scope: entry.resources
        )
        entry.resources = ModuleResourceScope(moduleID: id)
        entry.instance = nil
        entry.state = .preparingToSleep
        entries[id] = entry
        removeCapabilities(providedBy: id)
        removeContributions(for: id)
        inFlightTeardowns[id] = record
        record.teardownTask = Task { @MainActor in await runTeardown(record, id: id) }
        Task { @MainActor in
            await record.teardownTask.value
            finish(record, id: id)
        }
        publishStateChanged(id)
        return record
    }

    private func upgrade(_ record: ModuleTeardownRecord, id: ModuleID) {
        guard record.mode == .sleep else { return }
        record.mode = .shutdown
        entries[id]?.generation &+= 1
    }

    private func runTeardown(_ record: ModuleTeardownRecord, id: ModuleID) async {
        if record.mode == .sleep {
            do {
                try await record.instance.prepareForSleep()
            } catch {
                if record.mode == .sleep, entries[id]?.generation == record.generation, !isShuttingDownAll {
                    record.declined = error
                    entries[id]?.instance = record.instance
                    entries[id]?.resources = record.scope
                    entries[id]?.state = .sleepBlocked(reason: error.localizedDescription)
                    try? publishCapabilities(of: record.instance, manifest: record.instance.manifest)
                    moduleContributions[id] = entries[id]?.factory.contributions
                    inFlightTeardowns[id] = nil
                    record.phase = .completed
                    publishStateChanged(id)
                    return
                }
            }
        }
        record.phase = .stoppingInstance
        if record.mode == .sleep { await record.instance.sleep() }
        await shutdownIfNeeded(record)
        record.phase = .stoppingResources
        await record.scope.stopAllResources(timeoutPerResource: teardownTimeout)
        // Keep the sole owner available for a shutdown upgrade even after a caller timed out.
        while let stop = record.scope.inFlightStops.values.first { await stop.value }
        if !record.scope.drained { upgrade(record, id: id) }
        await shutdownIfNeeded(record)
        record.phase = .completed
    }

    private func shutdownIfNeeded(_ record: ModuleTeardownRecord) async {
        guard record.mode == .shutdown, !record.hasCalledShutdown else { return }
        record.hasCalledShutdown = true
        await record.instance.shutdown()
    }

    private func join(_ record: ModuleTeardownRecord, id: ModuleID) async throws {
        if await joinModuleTask(record.teardownTask, timeout: teardownTimeout) {
            finish(record, id: id)
        } else if inFlightTeardowns[id] === record {
            quarantine(record, id: id)
        }
        if quarantinedTeardowns[id] === record {
            let kinds = record.scope.resourceSnapshots().filter(\.isActive).map(\.kind)
            if record.finished && !kinds.isEmpty {
                throw ModuleRuntimeError.activeResourcesRemain(module: id, kinds: kinds)
            }
            throw ModuleRuntimeError.moduleQuarantined(id)
        }
    }

    private func quarantine(_ record: ModuleTeardownRecord, id: ModuleID) {
        guard inFlightTeardowns[id] === record else { return }
        upgrade(record, id: id)
        inFlightTeardowns[id] = nil
        quarantinedTeardowns[id] = record
        entries[id]?.isQuarantined = true
        entries[id]?.state = .failed(message: "Module teardown did not drain")
        terminateProcesses(id)
        publishStateChanged(id)
    }

    private func finish(_ record: ModuleTeardownRecord, id: ModuleID) {
        guard inFlightTeardowns[id] === record || quarantinedTeardowns[id] === record else { return }
        record.finished = true
        guard record.scope.drained else {
            record.scope.onDrain = { [weak self, weak record] in
                if let record { self?.finish(record, id: id) }
            }
            quarantine(record, id: id)
            return
        }
        record.scope.onDrain = nil
        inFlightTeardowns[id] = nil
        quarantinedTeardowns[id] = nil
        entries[id]?.isQuarantined = false
        let sleeping = record.mode == .sleep
        let enabled = entries[id]?.isEnabled == true
        entries[id]?.state = sleeping ? .sleeping : (enabled ? .inactive : .disabled)
        publish(ModuleEvent(source: id, name: sleeping ? "module.sleeping" : "module.shutdown"))
        publishStateChanged(id)
    }

    public func shutdown(_ id: ModuleID) async throws {
        guard var entry = entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
        if let record = inFlightTeardowns[id] ?? quarantinedTeardowns[id] {
            upgrade(record, id: id)
            if record.finished && !record.scope.drained {
                await record.scope.stopAllResources(timeoutPerResource: teardownTimeout)
            }
            try await join(record, id: id)
            return
        }
        if let instance = entry.instance {
            let record = detach(id, instance: instance, mode: .shutdown)
            try await join(record, id: id)
            return
        }
        // A suspended activation owns its eventual instance. Never wait for its gate.
        entry.generation &+= 1
        let scope = entry.resources
        scope.seal()
        entry.resources = ModuleResourceScope(moduleID: id)
        entry.state = entry.isEnabled ? .inactive : .disabled
        entries[id] = entry
        if let activation = activatingTasks.removeValue(forKey: id) {
            activation.task.cancel()
            removePendingActivation(id)
        }
        if !scope.drained {
            await scope.stopAllResources(timeoutPerResource: teardownTimeout)
            entries[id]?.resources.adoptActiveResources(from: scope)
        }
        publishStateChanged(id)
    }

    public func shutdownAll() async {
        if let shutdownAllTask { await shutdownAllTask.value; return }
        isShuttingDownAll = true
        shutdownEpoch &+= 1
        defer { shutdownAllTask = nil; isShuttingDownAll = false }
        for (id, record) in inFlightTeardowns { upgrade(record, id: id) }
        let task = Task { @MainActor in
            for id in entries.keys.sorted().reversed() { try? await shutdown(id) }
        }
        shutdownAllTask = task
        await task.value
    }

    public func recordActivity(at now: Date = Date()) {
        for entry in entries.values where entry.instance != nil { entry.resources.recordActivity(at: now) }
    }

    public func acquireLease(for id: ModuleID, reason: String) -> ModuleLease? {
        entries[id]?.resources.acquireLease(reason: reason)
    }

    public func evaluateIdleModules(
        now: Date = Date(), policy: ((ModuleID, TimeInterval) -> TimeInterval?)? = nil,
        canSleep: () -> Bool = { true }
    ) async {
        for id in entries.keys.sorted() {
            guard !Task.isCancelled, !isShuttingDownAll, canSleep() else { return }
            guard let entry = entries[id], entry.instance != nil,
                  let configured = entry.factory.manifest.sleepPolicy.idleInterval,
                  entry.resources.activeLeaseReasons.isEmpty,
                  instantiatedDependents(of: id).isEmpty,
                  let lastActivity = entry.resources.lastActivityAt else { continue }
            if let policy {
                guard let interval = policy(id, configured),
                      now.timeIntervalSince(lastActivity) >= interval else { continue }
            } else {
                guard entry.state == .idle, now.timeIntervalSince(lastActivity) >= configured else { continue }
            }
            try? await sleep(id)
        }
    }

    /// Menu validation reads only lifecycle flags and never materializes resource snapshots.
    public func isCommandAvailable(for id: ModuleID) -> Bool {
        guard let entry = entries[id], !entry.isQuarantined, !entry.isSuppressedBySafeMode else { return false }
        switch entry.state {
        case .disabled, .failed: return false
        default: return true
        }
    }

    public func snapshot(for id: ModuleID) throws -> ModuleSnapshot {
        guard let entry = entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
        let scope = (quarantinedTeardowns[id] ?? inFlightTeardowns[id])?.scope ?? entry.resources
        return ModuleSnapshot(
            manifest: entry.factory.manifest,
            state: entry.state,
            activity: scope.activity,
            isInstantiated: entry.instance != nil,
            resources: scope.resourceSnapshots(),
            activeLeaseReasons: scope.activeLeaseReasons,
            isQuarantined: entry.isQuarantined,
            isSuppressedBySafeMode: entry.isSuppressedBySafeMode
        )
    }

    public func snapshots() -> [ModuleSnapshot] {
        entries.keys.sorted().compactMap { try? snapshot(for: $0) }
    }

    public func capability(_ id: ModuleCapabilityID) -> AnyObject? {
        capabilities[id]?.value
    }

    public func activateCapability(_ id: ModuleCapabilityID) async throws -> AnyObject {
        guard let provider = providerID(for: id) else {
            throw ModuleRuntimeError.missingCapabilityDependency(
                module: ModuleID("dev.macidea.capability-client"),
                capability: id
            )
        }
        _ = try await activate(provider)
        guard let value = capability(id) else {
            throw ModuleRuntimeError.missingCapabilityDependency(module: provider, capability: id)
        }
        return value
    }

    @discardableResult
    public func observeEvents(_ observer: @escaping @MainActor (ModuleEvent) -> Void) -> UUID {
        let id = UUID()
        eventObservers[id] = observer
        return id
    }

    public func removeEventObserver(_ id: UUID) {
        eventObservers.removeValue(forKey: id)
    }

    public func publish(_ event: ModuleEvent) {
        applyActivityEvent(event)
        for observer in eventObservers.values { observer(event) }
    }

    private func applyActivityEvent(_ event: ModuleEvent) {
        guard event.name == ModuleEvent.activityStartedName
                || event.name == ModuleEvent.activityEndedName,
              var entry = entries[event.source],
              entry.instance != nil else { return }
        entry.resources.recordActivity()
        entry.state = event.name == ModuleEvent.activityStartedName ? .active : .idle
        entries[event.source] = entry
        publishStateChanged(event.source)
    }

    public func register(_ contribution: ModuleContribution, for moduleID: ModuleID) {
        moduleContributions[moduleID, default: []].append(contribution)
        moduleContributions[moduleID]?.sort { $0.id < $1.id }
    }

    public func removeContributions(for moduleID: ModuleID) {
        moduleContributions.removeValue(forKey: moduleID)
    }

    public func contributions() -> [ModuleID: [ModuleContribution]] { moduleContributions }

    /// Declarative UI metadata for enabled modules. Reading this catalog never
    /// invokes a module factory, so an inactive module can expose the action
    /// that activates it without constructing any service or resource.
    public func availableContributions() -> [ModuleID: [ModuleContribution]] {
        Dictionary(uniqueKeysWithValues: entries.values.compactMap { entry in
            guard entry.isEnabled, !entry.factory.contributions.isEmpty else { return nil }
            return (entry.factory.manifest.id, entry.factory.contributions)
        })
    }

    private func providerID(for capability: ModuleCapabilityID) -> ModuleID? {
        entries.values.first { $0.factory.manifest.providedCapabilities.contains(capability) }?
            .factory.manifest.id
    }

    private func publishCapabilities(of module: any MacIDEAModule, manifest: ModuleManifest) throws {
        let values = module.exportedCapabilities()
        if let missing = manifest.providedCapabilities.subtracting(values.keys).sorted().first {
            throw ModuleRuntimeError.missingExportedCapability(
                module: manifest.id,
                capability: missing
            )
        }
        if let undeclared = Set(values.keys).subtracting(manifest.providedCapabilities).sorted().first {
            throw ModuleRuntimeError.undeclaredExportedCapability(
                module: manifest.id,
                capability: undeclared
            )
        }
        for capabilityID in manifest.providedCapabilities {
            if let existing = capabilities[capabilityID], existing.provider != manifest.id {
                throw ModuleRuntimeError.capabilityCollision(
                    capability: capabilityID,
                    providers: [existing.provider, manifest.id].sorted()
                )
            }
        }
        for capabilityID in manifest.providedCapabilities {
            capabilities[capabilityID] = (manifest.id, values[capabilityID]!)
        }
    }

    private func removeCapabilities(providedBy id: ModuleID) {
        capabilities = capabilities.filter { $0.value.provider != id }
    }

    private func visit(
        _ id: ModuleID,
        visited: inout Set<ModuleID>,
        visiting: inout [ModuleID]
    ) throws {
        if visited.contains(id) { return }
        if let cycleStart = visiting.firstIndex(of: id) {
            throw ModuleRuntimeError.dependencyCycle(Array(visiting[cycleStart...]) + [id])
        }
        visiting.append(id)
        let dependencies = entries[id]?.factory.manifest.dependencies.compactMap { dependency -> ModuleID? in
            switch dependency {
            case .module(let dependencyID): dependencyID
            case .capability(let capability): providerID(for: capability)
            }
        }.sorted() ?? []
        for dependency in dependencies {
            try visit(dependency, visited: &visited, visiting: &visiting)
        }
        _ = visiting.popLast()
        visited.insert(id)
    }

    private func dependencyOrder(_ lhs: ModuleDependency, _ rhs: ModuleDependency) -> Bool {
        String(describing: lhs) < String(describing: rhs)
    }

    private func publishStateChanged(_ id: ModuleID) {
        publish(ModuleEvent(source: id, name: ModuleEvent.stateChangedName))
    }

    private func addPendingActivation(_ id: ModuleID) {
        guard let recoveryStore else { return }
        var pending = Set(recoveryStore.pendingActivations())
        pending.insert(id)
        recoveryStore.setPendingActivations(pending.sorted())
    }

    private func removePendingActivation(_ id: ModuleID) {
        guard let recoveryStore else { return }
        var pending = Set(recoveryStore.pendingActivations())
        pending.remove(id)
        recoveryStore.setPendingActivations(pending.sorted())
    }

    private func contributionOrder(_ lhs: ModuleContribution, _ rhs: ModuleContribution) -> Bool {
        (lhs.placement.rawValue, lhs.order, lhs.id)
            < (rhs.placement.rawValue, rhs.order, rhs.id)
    }
}
