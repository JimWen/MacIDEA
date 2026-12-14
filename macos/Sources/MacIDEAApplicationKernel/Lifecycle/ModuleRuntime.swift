import Foundation
import MacIDEAModuleAPI

@MainActor
public final class ModuleRuntime: ModuleCapabilityResolver, ModuleEventPublishing, ModuleContributionPublishing {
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
        launchMode: ModuleLaunchMode = .normal
    ) {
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
        try await activate(id, ancestors: [])
    }

    private func activate(
        _ id: ModuleID,
        ancestors: Set<ModuleID>
    ) async throws -> any MacIDEAModule {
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
            guard entry.generation == activationGeneration else { throw CancellationError() }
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
                      latest.generation == activationGeneration,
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
            guard candidate.instance != nil, candidate.factory.manifest.id != moduleID else { return nil }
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

        entry.state = .preparingToSleep
        entries[id] = entry
        publishStateChanged(id)
        do {
            try await instance.prepareForSleep()
            await instance.sleep()
            await entry.resources.stopAllResources()
            let activeKinds = entry.resources.resourceSnapshots().filter(\.isActive).map(\.kind)
            guard activeKinds.isEmpty else {
                entry.state = .sleepBlocked(reason: "Resources remain active")
                entries[id] = entry
                publishStateChanged(id)
                throw ModuleRuntimeError.activeResourcesRemain(module: id, kinds: activeKinds)
            }
            entry.resources.releaseStoppedResources()
            removeCapabilities(providedBy: id)
            removeContributions(for: id)
            entry.instance = nil
            entry.state = .sleeping
            entries[id] = entry
            publish(ModuleEvent(source: id, name: "module.sleeping"))
            publishStateChanged(id)
        } catch {
            if case ModuleRuntimeError.activeResourcesRemain = error { throw error }
            entry.state = .sleepBlocked(reason: error.localizedDescription)
            entries[id] = entry
            publishStateChanged(id)
            throw error
        }
    }

    public func shutdown(_ id: ModuleID) async throws {
        guard var entry = entries[id] else { throw ModuleRuntimeError.unknownModule(id) }
        // Advance the generation immediately and detach old instance, resources,
        // capabilities, and contributions before suspending so neither a stale
        // activation nor a concurrent fresh activation can interfere with each other.
        entry.generation &+= 1
        let shutdownGeneration = entry.generation
        let instanceToStop = entry.instance
        let resourcesToStop = entry.resources
        entry.instance = nil
        entry.resources = ModuleResourceScope(moduleID: id)
        entries[id] = entry
        removeCapabilities(providedBy: id)
        removeContributions(for: id)
        if let inFlight = activatingTasks.removeValue(forKey: id) {
            inFlight.task.cancel()
            removePendingActivation(id)
        }
        if let instanceToStop {
            await instanceToStop.shutdown()
        }
        await resourcesToStop.stopAllResources()
        let activeKinds = resourcesToStop.resourceSnapshots().filter(\.isActive).map(\.kind)
        guard activeKinds.isEmpty else {
            if var current = entries[id] {
                if current.generation == shutdownGeneration {
                    current.resources = resourcesToStop
                    current.state = .failed(message: "Resources remain active after shutdown")
                    entries[id] = current
                    publishStateChanged(id)
                } else {
                    // A newer generation started while shutdown was suspended; transfer any
                    // still-active resources into the current scope so ownership is preserved.
                    current.resources.adoptActiveResources(from: resourcesToStop)
                    entries[id] = current
                }
            }
            throw ModuleRuntimeError.activeResourcesRemain(module: id, kinds: activeKinds)
        }
        resourcesToStop.releaseStoppedResources()
        guard var current = entries[id], current.generation == shutdownGeneration else { return }
        current.instance = nil
        current.state = current.isEnabled ? .inactive : .disabled
        entries[id] = current
        publish(ModuleEvent(source: id, name: "module.shutdown"))
        publishStateChanged(id)
    }

    public func shutdownAll() async {
        for id in entries.keys.sorted().reversed() {
            try? await shutdown(id)
        }
    }

    public func evaluateIdleModules(now: Date = Date()) async {
        for id in entries.keys.sorted() {
            guard let entry = entries[id],
                  entry.state == .idle,
                  let interval = entry.factory.manifest.sleepPolicy.idleInterval,
                  entry.resources.activeLeaseReasons.isEmpty,
                  let lastActivity = entry.resources.lastActivityAt,
                  now.timeIntervalSince(lastActivity) >= interval else { continue }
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
        return ModuleSnapshot(
            manifest: entry.factory.manifest,
            state: entry.state,
            activity: entry.resources.activity,
            isInstantiated: entry.instance != nil,
            resources: entry.resources.resourceSnapshots(),
            activeLeaseReasons: entry.resources.activeLeaseReasons,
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
