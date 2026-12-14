import Foundation
import MacIDEAModuleAPI

@MainActor
public final class ModuleLifecycleCoordinator {
    private let runtime: ModuleRuntime
    private let evaluationInterval: Duration
    private var activeTask: Task<Void, Never>?
    private var restartRequested = false
    public private(set) var isStopped = true
    public private(set) var isFocused = true
    public var idleIntervalOverride: TimeInterval?
    public var refreshLeases: @MainActor () -> Void {
        get { runtime.refreshActivityLeases }
        set { runtime.refreshActivityLeases = newValue }
    }

    public init(runtime: ModuleRuntime, evaluationInterval: Duration = .seconds(30)) {
        self.runtime = runtime
        self.evaluationInterval = evaluationInterval
    }

    public func setFocused(_ focused: Bool, at date: Date = Date()) {
        isFocused = focused
        runtime.recordActivity(at: date)
    }

    public func evaluate(now: Date = Date()) async {
        guard !isStopped else { return }
        refreshLeases()
        guard !isFocused else { runtime.recordActivity(at: now); return }
        let override = idleIntervalOverride
        await runtime.evaluateIdleModules(now: now, policy: { id, configured in
            switch id {
            case .git, .search, .execution, .database: return override ?? 300
            case .languageIntelligence, .debug: return override ?? 600
            default:
                if id.rawValue.hasSuffix(".language-server") { return override ?? 600 }
                if id.rawValue.hasSuffix(".execution") { return override ?? 300 }
                return nil
            }
        }, canSleep: {
            return !self.isStopped && !self.isFocused
        })
    }

    public func start() {
        if activeTask != nil { restartRequested = isStopped; return }
        isStopped = false
        let interval = evaluationInterval
        activeTask = Task { @MainActor [weak self] in
            defer {
                self?.activeTask = nil
                if self?.restartRequested == true {
                    self?.restartRequested = false
                    self?.start()
                }
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                await self.evaluate()
            }
        }
    }

    public func stop() {
        isStopped = true
        restartRequested = false
        activeTask?.cancel()
    }

    @discardableResult
    public func stopAndJoin(timeout: Duration = .seconds(2)) async -> Bool {
        stop()
        guard let activeTask else { return true }
        return await joinModuleTask(activeTask, timeout: timeout)
    }

    deinit { activeTask?.cancel() }
}
