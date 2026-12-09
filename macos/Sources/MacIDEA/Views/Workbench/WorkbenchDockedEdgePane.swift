import MacIDEAModuleAPI
import SwiftUI

struct WorkbenchDockToolEntry: Identifiable {
    let toolID: WorkbenchToolID
    let defaultZone: WorkbenchDockZone
    let title: String
    let systemImage: String
    let ideaAssetPath: String?
    let commandID: String?
    let isAvailable: Bool
    let isEnabled: Bool
    let isSelected: Bool
    let disabledHelp: String?
    let toggleAction: () -> Void

    var id: WorkbenchToolID { toolID }
}

@MainActor
enum WorkbenchDockCatalog {
    static func allTools(
        model: AppModel,
        moduleUIRegistry: WorkbenchModuleUIRegistry
    ) -> [WorkbenchDockToolEntry] {
        var entries: [WorkbenchDockToolEntry] = []

        for destination in model.availableSidebarDestinations {
            guard let toolID = toolID(for: destination) else { continue }
            let defaultZone = WorkbenchDockZone.leftTop
            let commandEnabled = destination.commandID.map { model.canPerformShortcutCommand(id: $0) } ?? true
            entries.append(WorkbenchDockToolEntry(
                toolID: toolID,
                defaultZone: defaultZone,
                title: destination.title,
                systemImage: destination.systemImage,
                ideaAssetPath: destination.ideaAssetPath,
                commandID: destination.commandID,
                isAvailable: true,
                isEnabled: destination.isAvailable && commandEnabled,
                isSelected: model.isDockedToolOpen(toolID, defaultZone: defaultZone),
                disabledHelp: destination.isAvailable ? nil : "Pull Requests integration is under development",
                toggleAction: {
                    model.toggleDockedTool(toolID, defaultZone: defaultZone) {
                        if let id = destination.commandID { model.performShortcutCommand(id: id) }
                        else { model.toggleSidebar(destination) }
                    }
                }
            ))
        }

        for contribution in model.activityBarContributions {
            guard let renderer = moduleUIRegistry.renderer(for: contribution),
                  renderer.isVisible(model) else { continue }
            let toolID = WorkbenchToolID(rawValue: renderer.id)
            let defaultZone = toolID == .terminal ? model.terminalDefaultDockZone : WorkbenchDockZone.bottomLeft
            let commandID = moduleUIRegistry.commandID(for: contribution)
            let isEnabled = commandID.map { model.canPerformShortcutCommand(id: $0) } ?? true
            entries.append(WorkbenchDockToolEntry(
                toolID: toolID,
                defaultZone: defaultZone,
                title: contribution.title,
                systemImage: contribution.icon ?? "square.grid.2x2",
                ideaAssetPath: renderer.ideaAssetPath,
                commandID: commandID,
                isAvailable: true,
                isEnabled: isEnabled,
                isSelected: model.isDockedToolOpen(toolID, defaultZone: defaultZone),
                disabledHelp: nil,
                toggleAction: {
                    model.toggleDockedTool(toolID, defaultZone: defaultZone) {
                        moduleUIRegistry.perform(contribution, model: model)
                    }
                }
            ))
        }

        for contribution in model.rightSidebarContributions {
            guard let renderer = moduleUIRegistry.renderer(for: contribution),
                  renderer.isVisible(model) else { continue }
            let toolID = WorkbenchToolID(rawValue: renderer.id)
            let defaultZone = WorkbenchDockZone.rightTop
            let commandID = moduleUIRegistry.commandID(for: contribution)
            let isEnabled = commandID.map { model.canPerformShortcutCommand(id: $0) } ?? true
            entries.append(WorkbenchDockToolEntry(
                toolID: toolID,
                defaultZone: defaultZone,
                title: contribution.title,
                systemImage: contribution.icon ?? "rectangle.rightthird.inset.filled",
                ideaAssetPath: renderer.ideaAssetPath,
                commandID: commandID,
                isAvailable: true,
                isEnabled: isEnabled,
                isSelected: model.isDockedToolOpen(toolID, defaultZone: defaultZone),
                disabledHelp: nil,
                toggleAction: {
                    model.toggleDockedTool(toolID, defaultZone: defaultZone) {
                        moduleUIRegistry.perform(contribution, model: model)
                    }
                }
            ))
        }

        return entries
    }

    static func tools(
        in zone: WorkbenchDockZone,
        from allTools: [WorkbenchDockToolEntry],
        dockFeature: WorkbenchDockFeatureModel
    ) -> [WorkbenchDockToolEntry] {
        let matching = allTools.filter {
            dockFeature.zone(for: $0.toolID, defaultZone: $0.defaultZone) == zone
        }
        let orderedIDs = dockFeature.orderedToolIDs(matching.map(\.toolID), in: zone)
        let byID = Dictionary(uniqueKeysWithValues: matching.map { ($0.toolID, $0) })
        return orderedIDs.compactMap { byID[$0] }
    }

    static func activeTool(
        in zone: WorkbenchDockZone,
        from allTools: [WorkbenchDockToolEntry],
        model: AppModel
    ) -> WorkbenchToolID? {
        if let custom = model.workbenchDockFeature.activeCustomTool(in: zone),
           allTools.contains(where: { $0.toolID == custom }) {
            return custom
        }
        if zone == .bottomLeft, model.isReferencesVisible {
            return .references
        }
        return allTools.first { entry in
            model.dockZone(for: entry.toolID, defaultZone: entry.defaultZone) == zone
                && entry.isSelected
        }?.toolID
    }

    static func toolContent(
        for toolID: WorkbenchToolID,
        model: AppModel,
        moduleUIRegistry: WorkbenchModuleUIRegistry,
        projectTreeRowHeight: CGFloat
    ) -> ModuleToolContent {
        let appearanceKey = AnyHashable(model.settings.themeRevision)
        switch toolID {
        case .project:
            return ModuleToolContent(
                rendererID: toolID.rawValue,
                contentIdentity: AnyHashable([AnyHashable(projectTreeRowHeight), appearanceKey]),
                content: AnyView(ProjectSidebarView(rowHeight: projectTreeRowHeight))
            )
        case .structure:
            return ModuleToolContent(
                rendererID: toolID.rawValue,
                contentIdentity: appearanceKey,
                content: AnyView(StructureSidebarView())
            )
        case .commit:
            return ModuleToolContent(
                rendererID: toolID.rawValue,
                contentIdentity: appearanceKey,
                content: AnyView(ChangesSidebarView())
            )
        case .find:
            return ModuleToolContent(
                rendererID: toolID.rawValue,
                contentIdentity: appearanceKey,
                content: AnyView(SearchSidebarView())
            )
        case .todo:
            return ModuleToolContent(
                rendererID: toolID.rawValue,
                contentIdentity: appearanceKey,
                content: AnyView(TodoToolWindowView())
            )
        case .database:
            return ModuleToolContent(
                rendererID: toolID.rawValue,
                contentIdentity: AnyHashable([AnyHashable(model.isDatabaseModuleActive), appearanceKey]),
                content: AnyView(Group {
                    if model.isDatabaseModuleActive {
                        DatabaseSidebarView()
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .task { await model.activateDatabaseModule() }
                    }
                })
            )
        case .references:
            return ModuleToolContent(
                rendererID: toolID.rawValue,
                contentIdentity: appearanceKey,
                content: AnyView(LanguageReferencesView())
            )
        default:
            let allContributions = model.activityBarContributions + model.rightSidebarContributions
            for contribution in allContributions {
                guard let renderer = moduleUIRegistry.renderer(for: contribution),
                      renderer.id == toolID.rawValue else { continue }
                return ModuleToolContent(
                    rendererID: renderer.id,
                    contentIdentity: AnyHashable([renderer.contentIdentity(model), appearanceKey]),
                    content: renderer.content(model)
                )
            }
            return ModuleToolContent(
                rendererID: "workbench.empty",
                contentIdentity: 0,
                content: AnyView(Color.clear)
            )
        }
    }

    static func toolID(for destination: SidebarDestination) -> WorkbenchToolID? {
        switch destination {
        case .project: .project
        case .structure: .structure
        case .changes: .commit
        case .search: .find
        case .todo: .todo
        case .database: .database
        case .pullRequests: nil
        }
    }
}

/// Renders one dock edge (Left, Bottom, or Right), automatically splitting via
/// `MacIDEASplitPaneView` only when both primary and secondary zones are active.
struct WorkbenchDockedEdgePane: View {
    let edge: WorkbenchDockEdge
    let primaryTool: ModuleToolContent?
    let secondaryTool: ModuleToolContent?
    let splitRatio: Double
    let onSplitRatioCommitted: (Double) -> Void

    var body: some View {
        switch (primaryTool, secondaryTool) {
        case let (primary?, secondary?):
            GeometryReader { geometry in
                let axis: MacIDEASplitAxis = edge == .bottom ? .horizontal : .vertical
                let totalSpan = axis == .horizontal ? geometry.size.width : geometry.size.height
                let divider = SplitHandleView.thickness
                let available = max(0, totalSpan - divider)
                let minimumPane = min(140, available * 0.35)
                let maximumPane = max(minimumPane, available - minimumPane)
                MacIDEASplitPaneView(
                    axis: axis,
                    placement: .leading,
                    defaultSize: available * CGFloat(splitRatio),
                    minimum: minimumPane,
                    maximum: maximumPane,
                    showsIdleDivider: true,
                    isSizedPaneVisible: true,
                    onCommit: { finalSize in
                        guard available > 0 else { return }
                        onSplitRatioCommitted(Double(finalSize / available))
                    },
                    sized: {
                        primary.equatable()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    },
                    flexible: {
                        secondary.equatable()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                )
            }
        case let (primary?, nil):
            primary.equatable()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let (nil, secondary?):
            secondary.equatable()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case (nil, nil):
            Color.clear
        }
    }
}
