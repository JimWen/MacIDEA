import Foundation

enum WorkbenchDockEdge: String, CaseIterable, Codable, Hashable, Sendable {
    case left
    case bottom
    case right

    var primaryZone: WorkbenchDockZone {
        switch self {
        case .left: .leftTop
        case .bottom: .bottomLeft
        case .right: .rightTop
        }
    }

    var secondaryZone: WorkbenchDockZone {
        switch self {
        case .left: .leftBottom
        case .bottom: .bottomRight
        case .right: .rightBottom
        }
    }
}

enum WorkbenchDockZone: String, CaseIterable, Codable, Hashable, Sendable {
    case leftTop
    case leftBottom
    case bottomLeft
    case bottomRight
    case rightTop
    case rightBottom

    var edge: WorkbenchDockEdge {
        switch self {
        case .leftTop, .leftBottom: .left
        case .bottomLeft, .bottomRight: .bottom
        case .rightTop, .rightBottom: .right
        }
    }

    var isSecondary: Bool {
        switch self {
        case .leftBottom, .bottomRight, .rightBottom: true
        case .leftTop, .bottomLeft, .rightTop: false
        }
    }

    var title: String {
        switch self {
        case .leftTop: "Left Top"
        case .leftBottom: "Left Bottom"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        case .rightTop: "Right Top"
        case .rightBottom: "Right Bottom"
        }
    }
}

struct WorkbenchToolID: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    let rawValue: String
    var id: String { rawValue }

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let project = Self(rawValue: "sidebar.project")
    static let structure = Self(rawValue: "sidebar.structure")
    static let commit = Self(rawValue: "sidebar.commit")
    static let find = Self(rawValue: "sidebar.find")
    static let todo = Self(rawValue: "sidebar.todo")
    static let database = Self(rawValue: "sidebar.database")
    static let git = Self(rawValue: "git.log")
    static let terminal = Self(rawValue: "terminal.sessions")
    static let run = Self(rawValue: "execution.run")
    static let debug = Self(rawValue: "debug.session")
    static let problems = Self(rawValue: "language.problems")
    static let tests = Self(rawValue: "execution.tests")
    static let references = Self(rawValue: "language.references")
    static let aiAgent = Self(rawValue: "aiAgent.panel")
    static let httpClient = Self(rawValue: "httpClient.workbench")
    static let goTools = Self(rawValue: "go.project")
    static let cargoTools = Self(rawValue: "cargo.project")
}

struct WorkbenchDockConfiguration: Codable, Equatable, Sendable {
    var zoneByToolID: [String: WorkbenchDockZone]
    var orderByZone: [WorkbenchDockZone: [String]]
    var splitRatios: [WorkbenchDockEdge: Double]

    init(
        zoneByToolID: [String: WorkbenchDockZone] = [:],
        orderByZone: [WorkbenchDockZone: [String]] = [:],
        splitRatios: [WorkbenchDockEdge: Double] = [:]
    ) {
        self.zoneByToolID = zoneByToolID
        self.orderByZone = orderByZone
        self.splitRatios = splitRatios
    }

    func splitRatio(for edge: WorkbenchDockEdge) -> Double {
        let raw = splitRatios[edge] ?? 0.5
        return min(max(raw, 0.2), 0.8)
    }
}

struct WorkbenchLayout: Codable, Equatable, Sendable {
    let sidebarWidth: Double
    let topPaneHeight: Double?
    let rightSidebarWidth: Double?
    let dockConfiguration: WorkbenchDockConfiguration?

    init(
        sidebarWidth: Double,
        topPaneHeight: Double?,
        rightSidebarWidth: Double? = nil,
        dockConfiguration: WorkbenchDockConfiguration? = nil
    ) {
        self.sidebarWidth = sidebarWidth
        self.topPaneHeight = topPaneHeight
        self.rightSidebarWidth = rightSidebarWidth
        self.dockConfiguration = dockConfiguration
    }
}

struct WorkbenchLayoutStore {
    private static let keyPrefix = "macidea.workbench-layout."
    private static let defaultLayout = WorkbenchLayout(sidebarWidth: 320, topPaneHeight: nil, rightSidebarWidth: 420)
    private let store: any KeyValueStore

    init(store: any KeyValueStore) {
        self.store = store
    }

    func load(for workspaceURL: URL) -> WorkbenchLayout {
        guard let data = store.data(forKey: key(for: workspaceURL)),
              let layout = try? JSONDecoder().decode(WorkbenchLayout.self, from: data),
              layout.sidebarWidth >= 220,
              layout.sidebarWidth <= 520 else {
            return Self.defaultLayout
        }
        let clampedRight = layout.rightSidebarWidth.map { min(max($0, 240), 760) }
        return WorkbenchLayout(
            sidebarWidth: layout.sidebarWidth,
            topPaneHeight: layout.topPaneHeight,
            rightSidebarWidth: clampedRight,
            dockConfiguration: layout.dockConfiguration
        )
    }

    func save(_ layout: WorkbenchLayout, for workspaceURL: URL) {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        store.set(data, forKey: key(for: workspaceURL))
    }

    private func key(for workspaceURL: URL) -> String {
        Self.keyPrefix + workspaceURL.standardizedFileURL.path
    }
}
