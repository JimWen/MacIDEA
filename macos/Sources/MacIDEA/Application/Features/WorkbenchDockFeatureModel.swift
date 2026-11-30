import Combine
import Foundation

/// Owns GoLand-style tool window docking across Left/Bottom/Right edges with
/// primary + secondary split zones per edge, custom rail ordering, and
/// edge maximize/restore state. Pure Foundation/Combine with zero UI imports.
@MainActor
final class WorkbenchDockFeatureModel: ObservableObject {
    @Published private(set) var configuration: WorkbenchDockConfiguration
    @Published private(set) var activeCustomToolByZone: [WorkbenchDockZone: WorkbenchToolID] = [:]
    @Published private(set) var maximizedEdge: WorkbenchDockEdge?

    init(configuration: WorkbenchDockConfiguration = WorkbenchDockConfiguration()) {
        self.configuration = configuration
    }

    func load(_ persisted: WorkbenchDockConfiguration?) {
        configuration = persisted ?? WorkbenchDockConfiguration()
        activeCustomToolByZone.removeAll()
        maximizedEdge = nil
    }

    func resetToDefaults() {
        configuration = WorkbenchDockConfiguration()
        activeCustomToolByZone.removeAll()
        maximizedEdge = nil
    }

    func zone(for toolID: WorkbenchToolID, defaultZone: WorkbenchDockZone) -> WorkbenchDockZone {
        configuration.zoneByToolID[toolID.rawValue] ?? defaultZone
    }

    func isRelocated(_ toolID: WorkbenchToolID, defaultZone: WorkbenchDockZone) -> Bool {
        zone(for: toolID, defaultZone: defaultZone) != defaultZone
    }

    func activeCustomTool(in zone: WorkbenchDockZone) -> WorkbenchToolID? {
        activeCustomToolByZone[zone]
    }

    func setActiveCustomTool(_ toolID: WorkbenchToolID?, in zone: WorkbenchDockZone) {
        if let toolID {
            activeCustomToolByZone[zone] = toolID
        } else {
            activeCustomToolByZone.removeValue(forKey: zone)
        }
    }

    @discardableResult
    func toggleCustomTool(_ toolID: WorkbenchToolID, in zone: WorkbenchDockZone) -> Bool {
        if activeCustomToolByZone[zone] == toolID {
            activeCustomToolByZone.removeValue(forKey: zone)
            return false
        }
        activeCustomToolByZone[zone] = toolID
        return true
    }

    func hideAllCustomTools() {
        activeCustomToolByZone.removeAll()
        maximizedEdge = nil
    }

    func orderedToolIDs(
        _ candidates: [WorkbenchToolID],
        in zone: WorkbenchDockZone
    ) -> [WorkbenchToolID] {
        guard let customOrder = configuration.orderByZone[zone], !customOrder.isEmpty else {
            return candidates
        }
        var rank: [String: Int] = [:]
        for (index, rawID) in customOrder.enumerated() {
            rank[rawID] = index
        }
        return candidates.enumerated().sorted { lhs, rhs in
            let leftRank = rank[lhs.element.rawValue]
            let rightRank = rank[rhs.element.rawValue]
            switch (leftRank, rightRank) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    func moveTool(
        _ toolID: WorkbenchToolID,
        to targetZone: WorkbenchDockZone,
        defaultZone: WorkbenchDockZone,
        before targetToolID: WorkbenchToolID? = nil,
        activateInTarget: Bool = true
    ) {
        let previousZone = zone(for: toolID, defaultZone: defaultZone)
        if targetZone == defaultZone {
            configuration.zoneByToolID.removeValue(forKey: toolID.rawValue)
        } else {
            configuration.zoneByToolID[toolID.rawValue] = targetZone
        }

        // Remove from old zone custom order list.
        if var previousOrder = configuration.orderByZone[previousZone] {
            previousOrder.removeAll { $0 == toolID.rawValue }
            configuration.orderByZone[previousZone] = previousOrder.isEmpty ? nil : previousOrder
        }

        // Insert into target zone custom order list cleanly.
        var targetOrder = configuration.orderByZone[targetZone] ?? []
        targetOrder.removeAll { $0 == toolID.rawValue }
        if let targetToolID,
           let insertIndex = targetOrder.firstIndex(of: targetToolID.rawValue) {
            targetOrder.insert(toolID.rawValue, at: insertIndex)
        } else {
            targetOrder.append(toolID.rawValue)
        }
        configuration.orderByZone[targetZone] = targetOrder

        // Clear any stale active custom slot for this tool.
        for (existingZone, activeID) in activeCustomToolByZone where activeID == toolID {
            activeCustomToolByZone.removeValue(forKey: existingZone)
        }
        if activateInTarget, targetZone != defaultZone {
            activeCustomToolByZone[targetZone] = toolID
        }
    }

    func splitRatio(for edge: WorkbenchDockEdge) -> Double {
        configuration.splitRatio(for: edge)
    }

    func setSplitRatio(_ ratio: Double, for edge: WorkbenchDockEdge) {
        configuration.splitRatios[edge] = min(max(ratio, 0.2), 0.8)
    }

    func toggleMaximize(edge: WorkbenchDockEdge) {
        maximizedEdge = maximizedEdge == edge ? nil : edge
    }

    func clearMaximizeIfMatching(_ edge: WorkbenchDockEdge) {
        if maximizedEdge == edge {
            maximizedEdge = nil
        }
    }
}
