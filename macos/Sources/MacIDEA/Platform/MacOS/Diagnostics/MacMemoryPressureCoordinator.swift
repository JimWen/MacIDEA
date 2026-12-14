import Darwin
import Foundation
import MacIDEAGitModule

@MainActor
final class MacMemoryPressureCoordinator {
    private nonisolated static let worker = DispatchQueue(label: "app.macidea.memory-policy", qos: .utility)
    private var source: DispatchSourceMemoryPressure?
    private let sessions: () -> [AppModel]
    private let trimCore: (Bool) -> Void
    private let budget: GlobalWarmEditorBudgetArbiter

    convenience init(windows: ProjectWindowManager) {
        self.init(sessions: { [weak windows] in
            guard let windows else { return [] }
            return windows.windowIDs.flatMap { windows.existingSessions(for: $0)?.sessions ?? [] }
        }, budget: .shared, trimCore: { critical in
            Self.worker.async {
                if case .failure(let error) = RustCoreBridge().indexPolicy(trim: true, critical: critical) {
                    NSLog("Index trim failed: %@", error.message)
                }
            }
        })
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            guard let self, let level = self.source?.data else { return }
            self.trigger(level)
        }
        source = pressure
        pressure.resume()
    }

    init(sessions: @escaping () -> [AppModel], budget: GlobalWarmEditorBudgetArbiter,
         trimCore: @escaping (Bool) -> Void) {
        self.sessions = sessions
        self.budget = budget
        self.trimCore = trimCore
    }

    /// Give SwiftUI a turn to dismantle the evicted views before asking malloc
    /// to return free pages. Avoid trimming live search indexes on ordinary blur.
    nonisolated static func releaseEvictedEditorMemory() {
        worker.asyncAfter(deadline: .now() + .milliseconds(100)) {
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    nonisolated static func setFocus(_ url: URL?) {
        worker.async {
            if case .failure(let error) = RustCoreBridge().indexPolicy(focusedRoot: url?.path ?? "") {
                NSLog("Index focus update failed: %@", error.message)
            }
        }
    }

    func trigger(_ level: DispatchSource.MemoryPressureEvent) {
        let critical = level.contains(.critical)
        guard critical || level.contains(.warning) else { return }
        IntralineDiffHighlighter.clearCache()
        for model in sessions() {
            model.gitFeatureIfActive?.clearCommitFilesCache()
            guard !model.isProjectSessionActive else { continue }
            budget.trim(sessionID: model.id)
            if critical { model.suppressPreviewsForCriticalPressure() }
        }
        trimCore(critical)
    }

    deinit { source?.cancel() }
}
