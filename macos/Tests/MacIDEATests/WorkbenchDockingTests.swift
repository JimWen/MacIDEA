import Foundation
import Testing
@testable import MacIDEA

@Suite("Workbench tool window docking")
@MainActor
struct WorkbenchDockingTests {
    @Test
    func movingToolBetweenZonesUpdatesActiveAndOrderAndSupportsReset() {
        let feature = WorkbenchDockFeatureModel()
        #expect(feature.zone(for: .terminal, defaultZone: .bottomLeft) == .bottomLeft)
        #expect(feature.zone(for: .aiAgent, defaultZone: .rightTop) == .rightTop)

        // Move Terminal from bottomLeft to bottomRight (split bottom dock!)
        feature.moveTool(.terminal, to: .bottomRight, defaultZone: .bottomLeft)
        #expect(feature.zone(for: .terminal, defaultZone: .bottomLeft) == .bottomRight)
        #expect(feature.activeCustomTool(in: .bottomRight) == .terminal)

        // Move AI Agent from rightTop to rightBottom
        feature.moveTool(.aiAgent, to: .rightBottom, defaultZone: .rightTop)
        #expect(feature.zone(for: .aiAgent, defaultZone: .rightTop) == .rightBottom)
        #expect(feature.activeCustomTool(in: .rightBottom) == .aiAgent)

        // Move Terminal back to default zone clears override cleanly
        feature.moveTool(.terminal, to: .bottomLeft, defaultZone: .bottomLeft)
        #expect(feature.zone(for: .terminal, defaultZone: .bottomLeft) == .bottomLeft)
        #expect(feature.configuration.zoneByToolID[WorkbenchToolID.terminal.rawValue] == nil)
        #expect(feature.activeCustomTool(in: .bottomRight) == nil)

        // Split ratios clamp to [0.2, 0.8]
        feature.setSplitRatio(0.05, for: .bottom)
        #expect(feature.splitRatio(for: .bottom) == 0.2)
        feature.setSplitRatio(0.95, for: .right)
        #expect(feature.splitRatio(for: .right) == 0.8)

        // Maximize toggles cleanly
        feature.toggleMaximize(edge: .bottom)
        #expect(feature.maximizedEdge == .bottom)
        feature.toggleMaximize(edge: .bottom)
        #expect(feature.maximizedEdge == nil)

        // Reset restores defaults
        feature.resetToDefaults()
        #expect(feature.configuration == WorkbenchDockConfiguration())
        #expect(feature.activeCustomToolByZone.isEmpty)
    }

    @Test
    func layoutStorePreservesBackwardCompatibilityAndPersistsDockConfiguration() throws {
        let store = InMemoryDockTestStore()
        let layoutStore = WorkbenchLayoutStore(store: store)
        let workspaceURL = URL(fileURLWithPath: "/tmp/macidea-dock-test")

        // Legacy v1 JSON (no dockConfiguration field) decodes cleanly and uses 240pt right clamp.
        let legacyJSON = #"{"sidebarWidth":300,"topPaneHeight":420,"rightSidebarWidth":245}"#
        store.set(Data(legacyJSON.utf8), forKey: "macidea.workbench-layout.\(workspaceURL.standardizedFileURL.path)")
        let loadedLegacy = layoutStore.load(for: workspaceURL)
        #expect(loadedLegacy.sidebarWidth == 300)
        #expect(loadedLegacy.topPaneHeight == 420)
        #expect(loadedLegacy.rightSidebarWidth == 245)
        #expect(loadedLegacy.dockConfiguration == nil)

        // Save v2 layout with dock configuration and reload.
        var dock = WorkbenchDockConfiguration()
        dock.zoneByToolID[WorkbenchToolID.terminal.rawValue] = .rightBottom
        dock.splitRatios[.right] = 0.62
        layoutStore.save(
            WorkbenchLayout(sidebarWidth: 340, topPaneHeight: 500, rightSidebarWidth: 460, dockConfiguration: dock),
            for: workspaceURL
        )
        let loadedV2 = layoutStore.load(for: workspaceURL)
        #expect(loadedV2.dockConfiguration?.zoneByToolID[WorkbenchToolID.terminal.rawValue] == .rightBottom)
        #expect(loadedV2.dockConfiguration?.splitRatio(for: .right) == 0.62)
    }

    @Test
    func resolveDropZoneMapsWindowRegionsToAllSixZones() {
        let size = NSSize(width: 1200, height: 800)
        #expect(WorkbenchToolDragState.resolveDropZone(windowPoint: NSPoint(x: 100, y: 600), in: size) == .leftTop)
        #expect(WorkbenchToolDragState.resolveDropZone(windowPoint: NSPoint(x: 100, y: 120), in: size) == .leftBottom)
        #expect(WorkbenchToolDragState.resolveDropZone(windowPoint: NSPoint(x: 480, y: 150), in: size) == .bottomLeft)
        #expect(WorkbenchToolDragState.resolveDropZone(windowPoint: NSPoint(x: 720, y: 150), in: size) == .bottomRight)
        #expect(WorkbenchToolDragState.resolveDropZone(windowPoint: NSPoint(x: 1050, y: 600), in: size) == .rightTop)
        #expect(WorkbenchToolDragState.resolveDropZone(windowPoint: NSPoint(x: 1050, y: 180), in: size) == .rightBottom)
    }
}

private final class InMemoryDockTestStore: KeyValueStore {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
