import Foundation
import MacIDEAModuleAPI

extension AppModel {
    enum PreviewActivity: Equatable, Sendable { case active, coolingDown, hibernated, critical }
    var suppressIdlePreviews: Bool { previewActivity == .hibernated || previewActivity == .critical }

    func suppressPreviewsForCriticalPressure() {
        guard !isProjectSessionActive else { return }
        idlePreviewTask?.cancel()
        idlePreviewTask = nil
        previewActivity = .critical
    }

    func hibernateBackgroundEditors() {
        guard !isProjectSessionActive, idlePreviewTask != nil, previewActivity != .critical else { return }
        idlePreviewTask?.cancel()
        idlePreviewTask = nil
        if GlobalWarmEditorBudgetArbiter.shared.trim(sessionID: id) {
            MacMemoryPressureCoordinator.releaseEvictedEditorMemory()
        }
        previewActivity = .hibernated
    }

    func updateEditorActivity(_ isActive: Bool) {
        services.moduleLifecycleCoordinator.setFocused(isActive)
        updateIndexFocus(isActive ? workspaceURL : nil)
        refreshActivityLeases()
        idlePreviewTask?.cancel()
        idlePreviewTask = nil
        if isActive {
            if previewActivity != .active { previewActivity = .active }
            wakeBackgroundModules()
        } else {
            // Quick switches need neither a new view update nor a WebKit
            // snapshot. Reserve the last 200 ms of the grace period for capture.
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(800))
            idlePreviewTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(until: deadline - .milliseconds(200), clock: .continuous)
                    try Task.checkCancellation()
                    self?.previewActivity = .coolingDown
                    try await Task.sleep(until: deadline, clock: .continuous)
                    try Task.checkCancellation()
                    self?.hibernateBackgroundEditors()
                } catch { return }
            }
        }
    }

    private static weak var indexFocusOwner: AppModel?

    func updateIndexFocus(_ root: URL?) {
        // Rust has one focused root. A sibling can claim it before this window resigns.
        if root != nil {
            Self.indexFocusOwner = self
        } else {
            guard Self.indexFocusOwner === self else { return }
            Self.indexFocusOwner = nil
        }
        services.updateIndexFocus(root)
    }

    func releaseActivityLeases() {
        for lease in activityLeases.values { lease.release() }
        activityLeases.removeAll()
    }

    func refreshActivityLeases() {
        var required: [ModuleID: String] = [:]
        if languageEditTask != nil || services.workspaceTextEditUndoController.isApplying
            || openDocuments.contains(where: { $0.isDirty || $0.hasMutationLease }) {
            for id in [ModuleID.workspace, .languageIntelligence, .search, .git] {
                required[id] = "Unsaved document or edit transaction"
            }
            for support in services.pluginCatalog.languageSupports.values {
                if let id = support.declaration.languageServerModuleID { required[id] = "Unsaved document" }
            }
        }
        for id in activityLeases.keys where required[id] == nil {
            activityLeases.removeValue(forKey: id)?.release()
        }
        for (id, reason) in required where activityLeases[id] == nil {
            activityLeases[id] = services.moduleRuntime.acquireLease(for: id, reason: reason)
        }
    }

    func handleModuleTeardown(_ event: ModuleEvent) {
        if event.source == .database && selectedSidebar == .database { selectedSidebar = .project }
        clearModuleBindings(for: event.source)
        // Database activation selects its workspace. Leave that to an explicit selection.
        guard event.source != .database, event.name == "module.sleeping",
              !services.moduleLifecycleCoordinator.isStopped else { return }
        sleptModules.insert(event.source)
        // Focus can change while the old instance is draining.
        if isProjectSessionActive { wakeBackgroundModules() }
    }

    func wakeBackgroundModules() {
        guard !sleptModules.isEmpty else { return }
        let sleeping = sleptModules
        sleptModules.removeAll()
        if sleeping.contains(.git) && (selectedSidebar == .changes || isGitLogVisible) {
            Task { [weak self] in _ = await self?.activateGitModule() }
        }
        if sleeping.contains(.search) && selectedSidebar == .search {
            Task { [weak self] in _ = await self?.activateSearchModule() }
        }
        if sleeping.contains(.execution) && isRunVisible {
            Task { [weak self] in _ = await self?.activateExecutionModule() }
        }
        guard sleeping.contains(.languageIntelligence) || sleeping.contains(where: {
            $0.rawValue.hasSuffix(".language-server")
        }) else { return }
        if effectiveLanguageIntelligenceMode == .lightweight {
            ensureLightweightLanguageIntelligenceActive()
            return
        }
        for document in openDocuments { _ = activateLanguageServerIfAvailable(for: document) }
    }
}
