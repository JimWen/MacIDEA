import AppKit
import SwiftUI
import MacIDEADatabaseModule

struct DatabaseWorkspaceView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.databaseFeature.selectedProfile == nil {
                DatabaseDashboardView(
                    onOpenConnection: { profile in
                        Task { await model.databaseFeature.select(profile) }
                    },
                    onNewQuery: { profile in
                        Task {
                            await model.databaseFeature.select(profile)
                            guard model.databaseFeature.selectedProfileID == profile.id else { return }
                            model.databaseFeature.workspaceSection = .sql
                        }
                    }
                )
            } else if model.databaseFeature.selectedProfile?.kind == .redis {
                RedisWorkspaceView()
            } else if model.databaseFeature.selectedProfile?.kind == .nacos {
                NacosWorkspaceView()
            } else if model.databaseFeature.selectedProfile?.kind == .mongodb {
                mongoWorkspace
            } else {
                sqlWorkspace
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.editor)
    }

    private var sqlWorkspace: some View {
        VStack(spacing: 0) {
            if !model.databaseFeature.openTableTabs.isEmpty {
                DatabaseOpenTableTabsView()
            }

            workspaceSectionNavigation

            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            switch model.databaseFeature.workspaceSection {
            case .data:
                DatabaseTableView()
            case .sql:
                DatabaseSQLWorkspaceView()
            case .structure:
                DatabaseStructureView()
            case .history:
                DatabaseHistoryView()
            }
        }
    }

    private var workspaceSectionNavigation: some View {
        HStack {
            Picker(
                "Database workspace",
                selection: Binding(
                    get: { model.databaseFeature.workspaceSection },
                    set: { model.databaseFeature.workspaceSection = $0 }
                )
            ) {
                ForEach(DatabaseWorkspaceSection.allCases) { section in
                    Label(section.titleKey, systemImage: section.symbol).tag(section)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 276, height: 28)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
    }

    private var mongoWorkspace: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                if let profile = model.databaseFeature.selectedProfile {
                    DatabaseBrandIcon(kind: .mongodb, size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("MongoDB Documents").font(.system(size: 12, weight: .semibold))
                        Text(profile.database.isEmpty ? "admin" : profile.database)
                            .font(.system(size: 9.5))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                    }
                }
                Spacer()
                Text("Collection data can be edited directly in the grid.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            DatabaseTableView()
        }
    }
}

private struct DatabaseDashboardView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsConnectionEditor = false
    let onOpenConnection: (DatabaseProfile) -> Void
    let onNewQuery: (DatabaseProfile) -> Void

    private var profiles: [DatabaseProfile] { model.databaseFeature.profiles }
    private var sqlProfiles: [DatabaseProfile] { profiles.filter { $0.kind.isSQLDatabase } }
    private var databaseTypeCount: Int { Set(profiles.map(\.kind)).count }
    private var connectedCount: Int { model.databaseFeature.connectedProfileCount }
    private let dashboardColumns = [
        GridItem(.flexible(), spacing: 1),
        GridItem(.flexible(), spacing: 1)
    ]

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            metricCard(title: "Connections", value: profiles.count, symbol: "cylinder.split.1x2")
                            metricCard(title: "Connected", value: connectedCount, symbol: "checkmark.shield")
                            metricCard(title: "Database types", value: databaseTypeCount, symbol: "sparkles")
                        }

                        HStack(alignment: .top, spacing: 12) {
                            dashboardSection(title: "Quick Start", symbol: "bolt") {
                                quickStartContent
                            }

                            dashboardSection(title: "Common Actions", symbol: "wand.and.stars") {
                                LazyVGrid(columns: dashboardColumns, spacing: 1) {
                                    dashboardAction("New Connection", symbol: "plus") { showsConnectionEditor = true }
                                    dashboardAction("New Query", symbol: "doc.badge.plus", isEnabled: !sqlProfiles.isEmpty) {
                                        if let first = sqlProfiles.first { onNewQuery(first) }
                                    }
                                    dashboardAction("Browse Database", symbol: "tablecells", isEnabled: !profiles.isEmpty) {
                                        if let first = profiles.first { onOpenConnection(first) }
                                    }
                                    dashboardAction("History", symbol: "clock.arrow.circlepath") {
                                        withAnimation { proxy.scrollTo("recent-sql", anchor: .top) }
                                    }
                                }
                                .background(MacIDEATheme.divider)
                            }
                            .frame(width: 270)
                        }

                        dashboardSection(
                            title: "Recent SQL",
                            symbol: "clock.arrow.circlepath",
                            minHeight: max(160, min(320, geometry.size.height - 288))
                        ) {
                            if model.databaseFeature.sqlHistory.isEmpty {
                                dashboardEmpty("No SQL history yet.")
                            } else {
                                ForEach(Array(model.databaseFeature.sqlHistory.prefix(8))) { entry in
                                    Button { openHistoryEntry(entry) } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "terminal")
                                                .foregroundStyle(MacIDEATheme.accent)
                                            Text(entry.sql.replacingOccurrences(of: "\n", with: " "))
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .lineLimit(1)
                                            Spacer()
                                            Text(entry.executedAt, style: .relative)
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(MacIDEATheme.tertiaryText)
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(height: 36)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(profiles.first(where: { $0.id == entry.profileID })?.kind.isSQLDatabase != true)
                                    .macideaRowHover(cornerRadius: 0)
                                }
                            }
                        }
                        .id("recent-sql")
                    }
                    .padding(16)
                }
            }
        }
        .macideaWorkbenchSurface(MacIDEATheme.editor)
        .sheet(isPresented: $showsConnectionEditor) {
            DatabaseConnectionEditor(isPresented: $showsConnectionEditor)
                .environment(\.locale, model.settings.language.locale)
                .id(model.settings.language)
        }
    }

    @ViewBuilder
    private var quickStartContent: some View {
        if profiles.isEmpty {
            VStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "cylinder.split.1x2")
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                    Text("No saved connections yet.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                }
                Button { showsConnectionEditor = true } label: {
                    Label("New Connection", systemImage: "plus")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(MacIDEATheme.inputBackground)
                        .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                                .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .macideaPointer()
            }
            .frame(maxWidth: .infinity)
            .frame(height: 97)
        } else {
            let quickProfiles = profiles
            ForEach(quickProfiles) { profile in
                quickStartRow(profile)
                if profile.id != quickProfiles.last?.id || quickProfiles.count == 1 {
                    Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                }
            }
            if quickProfiles.count == 1 {
                quickStartAddConnectionRow
            }
        }
    }

    private var quickStartAddConnectionRow: some View {
        Button { showsConnectionEditor = true } label: {
            Label("New Connection", systemImage: "plus")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .padding(.horizontal, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macideaPointer()
        .macideaRowHover(cornerRadius: 0)
    }

    private func quickStartRow(_ profile: DatabaseProfile) -> some View {
        HStack(spacing: 0) {
            Button { onOpenConnection(profile) } label: {
                HStack(spacing: 10) {
                    DatabaseBrandIcon(kind: profile.kind, size: 18)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(profile.colorHex.isEmpty ? MacIDEATheme.accent : Color(hex: profile.colorHex))
                        .frame(width: 3, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(connectionSubtitle(profile))
                            .font(.system(size: 9.5))
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                    }
                    Spacer()
                }
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if profile.kind.isSQLDatabase {
                Button { onNewQuery(profile) } label: {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help("New Query")
                .accessibilityLabel("New Query")
                .padding(.trailing, 6)
            }
        }
        .macideaPointer()
        .macideaRowHover(cornerRadius: 0)
    }

    private func openHistoryEntry(_ entry: DatabaseSQLHistoryEntry) {
        guard let profile = profiles.first(where: { $0.id == entry.profileID }), profile.kind.isSQLDatabase else { return }
        Task {
            await model.databaseFeature.select(profile)
            guard model.databaseFeature.selectedProfileID == profile.id else { return }
            model.databaseFeature.workspaceSection = .sql
            model.databaseFeature.restoreSQLHistory(entry)
        }
    }

    private func metricCard(title: LocalizedStringKey, value: Int, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Text("\(value)")
                .font(.system(size: 25, weight: .semibold, design: .rounded))
                .foregroundStyle(MacIDEATheme.primaryText)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacIDEATheme.raised)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(MacIDEATheme.panelBorder, lineWidth: 1) }
    }

    private func dashboardSection<Content: View>(
        title: LocalizedStringKey,
        symbol: String,
        minHeight: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 13)
                .frame(height: 40)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .background(MacIDEATheme.raised)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(MacIDEATheme.panelBorder, lineWidth: 1) }
    }

    private func dashboardAction(
        _ title: LocalizedStringKey,
        symbol: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13)
                .frame(height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.42)
        .background(MacIDEATheme.raised)
        .macideaPointer()
        .macideaRowHover(cornerRadius: 0)
    }

    private func dashboardEmpty(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .font(.system(size: 10.5))
            .foregroundStyle(MacIDEATheme.tertiaryText)
            .padding(16)
    }

    private func connectionSubtitle(_ profile: DatabaseProfile) -> String {
        if profile.kind == .sqlite { return "SQLite · \(URL(fileURLWithPath: profile.path).lastPathComponent)" }
        return "\(profile.kind.displayName) · \(profile.host):\(profile.port)"
    }
}

extension DatabaseWorkspaceSection {
    var titleKey: LocalizedStringKey {
        switch self {
        case .data: "Data"
        case .sql: "SQL"
        case .structure: "Structure"
        case .history: "History"
        }
    }
    var symbol: String {
        switch self {
        case .data: "tablecells"
        case .sql: "terminal"
        case .structure: "list.bullet.rectangle"
        case .history: "clock.arrow.circlepath"
        }
    }
}

private struct DatabaseHistoryView: View {
    @EnvironmentObject private var model: AppModel

    private var entries: [DatabaseSQLHistoryEntry] {
        guard let profileID = model.databaseFeature.selectedProfileID else { return [] }
        return model.databaseFeature.sqlHistory.filter { $0.profileID == profileID }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(MacIDEATheme.accent)
                Text("SQL History").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("\(entries.count) statements")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)

            if entries.isEmpty {
                MacIDEAUnavailableView("No query history", systemImage: "clock.arrow.circlepath")
            } else {
                List(entries) { entry in
                    Button {
                        model.databaseFeature.restoreSQLHistory(entry)
                        model.databaseFeature.workspaceSection = .sql
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "terminal").foregroundStyle(MacIDEATheme.accent)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.sql.replacingOccurrences(of: "\n", with: " "))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .lineLimit(2)
                                Text(entry.executedAt, format: .dateTime.year().month().day().hour().minute().second())
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(MacIDEATheme.tertiaryText)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(MacIDEATheme.secondaryText)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }
        }
    }
}

private extension DatabaseKind {
    var displayName: String {
        switch self {
        case .mysql: "MySQL"
        case .mariadb: "MariaDB"
        case .postgresql: "PostgreSQL"
        case .sqlite: "SQLite"
        case .sqlserver: "SQL Server"
        case .mongodb: "MongoDB"
        case .redis: "Redis"
        case .nacos: "Nacos"
        }
    }

    var symbolName: String {
        switch self {
        case .mysql: "cylinder.split.1x2"
        case .mariadb: "cylinder.split.1x2"
        case .postgresql: "cylinder.split.1x2"
        case .sqlite: "externaldrive"
        case .sqlserver: "server.rack"
        case .mongodb: "leaf"
        case .redis: "square.stack.3d.up.fill"
        case .nacos: "slider.horizontal.3"
        }
    }
}

struct DatabaseSQLWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pendingRisk: DatabaseSQLAnalysis?
    @State private var pendingScope: DatabaseSQLExecutionScope = .all
    @State private var pendingTabID: UUID?
    @State private var showsRiskConfirmation = false
    @State private var sqlSelection = ""

    var body: some View {
        VStack(spacing: 0) {
            queryTabs
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            commandBar
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            editor
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            results
        }
        .macideaWorkbenchSurface(MacIDEATheme.editor)
        .alert("Confirm database change", isPresented: $showsRiskConfirmation, presenting: pendingRisk) { analysis in
            Button("Cancel", role: .cancel) {
                pendingRisk = nil
                pendingTabID = nil
            }
            Button(analysis.statementCount > 1 ? "Run batch" : "Run statement", role: .destructive) {
                if let tabID = pendingTabID {
                    Task { await model.databaseFeature.runSQL(in: tabID, scope: pendingScope, confirmedRisk: true) }
                }
                pendingRisk = nil
                pendingTabID = nil
            }
        } message: { analysis in
            DatabaseLocalization.text(analysis.warning ?? "This statement can change the database.")
        }
        .onChange(of: model.databaseFeature.selectedSQLTabID) { _ in
            sqlSelection = ""
        }
    }

    private var queryTabs: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(model.databaseFeature.sqlTabs) { tab in
                        HStack(spacing: 2) {
                            Button { model.databaseFeature.selectedSQLTabID = tab.id } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: tab.isRunning ? "arrow.triangle.2.circlepath" : "terminal")
                                        .font(.system(size: 10))
                                    DatabaseLocalization.queryTabTitle(tab.title).lineLimit(1)
                                }
                                .font(.system(size: 11.5))
                                .foregroundStyle(model.databaseFeature.selectedSQLTabID == tab.id ? MacIDEATheme.primaryText : MacIDEATheme.secondaryText)
                                .padding(.leading, 10)
                                .frame(height: 31)
                            }
                            .buttonStyle(.plain)

                            Button { model.databaseFeature.closeSQLTab(tab.id) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .macideaIconButton()
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .padding(.trailing, 5)
                            .help("Close query tab")
                        }
                        .background(model.databaseFeature.selectedSQLTabID == tab.id ? MacIDEATheme.activeTabBackground : MacIDEATheme.inactiveTabBackground)
                        .overlay(alignment: .bottom) {
                            if model.databaseFeature.selectedSQLTabID == tab.id {
                                Rectangle().fill(MacIDEATheme.accent).frame(height: 2)
                            }
                        }
                    }
                }
            }
            Button { model.databaseFeature.addSQLTab() } label: { Image(systemName: "plus") }
                .macideaIconButton()
                .help("New query tab")
                .padding(.horizontal, 5)
        }
        .frame(height: 32)
        .macideaWorkbenchSurface(MacIDEATheme.sidebar)
    }

    private var commandBar: some View {
        HStack(spacing: 5) {
            Button(action: runSelectedQuery) {
                Label("Run", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(model.databaseFeature.selectedSQLTab?.isRunning == true || model.databaseFeature.selectedProfile == nil)
            .help(hasSQLSelection ? "Run selected SQL (Command-Return)" : "Run all SQL (Command-Return)")

            Menu {
                Button { runAllQuery() } label: {
                    Label("Run All", systemImage: "play.fill")
                }
                Button { runSelectionQuery() } label: {
                    Label("Run Selection", systemImage: "text.cursor")
                }
                .disabled(!hasSQLSelection)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .frame(width: 18)
            .disabled(model.databaseFeature.selectedSQLTab?.isRunning == true || model.databaseFeature.selectedProfile == nil)
            .help("Choose SQL execution scope")

            Button { if let id = model.databaseFeature.selectedSQLTabID { model.databaseFeature.formatSQL(in: id) } } label: {
                Image(systemName: "text.alignleft")
            }
            .macideaIconButton()
            .disabled(model.databaseFeature.selectedSQLTab?.sql.isEmpty != false)
            .help("Format SQL")

            Menu {
                let history = historyForSelectedProfile
                if history.isEmpty {
                    Text("No query history")
                } else {
                    ForEach(history) { entry in
                        Button(historyLabel(entry)) { model.databaseFeature.restoreSQLHistory(entry) }
                    }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)
            .help("Query history")

            if let execution = model.databaseFeature.selectedSQLTab?.execution {
                executionLabel(execution)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            Spacer()
            if let profile = model.databaseFeature.selectedProfile {
                Text(profile.database.isEmpty ? (profile.path.isEmpty ? profile.name : profile.path) : profile.database)
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            } else {
                Text("No connection")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.warning)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 37)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
    }

    @ViewBuilder
    private var editor: some View {
        if let tab = model.databaseFeature.selectedSQLTab {
            SQLSyntaxEditor(
                text: Binding(
                    get: { model.databaseFeature.selectedSQLTab?.sql ?? "" },
                    set: { model.databaseFeature.updateSQL($0, in: tab.id) }
                ),
                completions: model.databaseFeature.sqlCompletionItems,
                onRun: runSelectedQuery,
                onSelectionChange: { sqlSelection = $0 }
            )
            .id(tab.id)
            .frame(minHeight: 180, idealHeight: 240, maxHeight: 320)
            .overlay(alignment: .bottomLeading) {
                if let error = tab.errorMessage {
                    Label {
                        DatabaseLocalization.error(error)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                        .font(.system(size: 11))
                        .foregroundStyle(MacIDEATheme.error)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MacIDEATheme.toolHeader)
                }
            }
        } else {
            MacIDEAUnavailableView("No Query Tab", systemImage: "terminal")
        }
    }

    @ViewBuilder
    private var results: some View {
        if let tab = model.databaseFeature.selectedSQLTab,
           let result = tab.result {
            let executionStamp = tab.execution?.startedAt.timeIntervalSinceReferenceDate ?? 0
            let resultIdentity = "\(tab.id.uuidString):\(executionStamp)"
            DatabaseQueryResultGrid(
                resultIdentity: resultIdentity,
                columns: tab.resultColumns,
                rows: result.rows
            )
                .overlay(alignment: .topTrailing) {
                    if result.truncated {
                        Text("Limited to 10,000 rows")
                            .font(.system(size: 10.5))
                            .foregroundStyle(MacIDEATheme.warning)
                            .padding(8)
                    }
                }
        } else if let affected = model.databaseFeature.selectedSQLTab?.rowsAffected {
            let count = model.databaseFeature.selectedSQLTab.map { model.databaseFeature.analysis(forSQLTab: $0.id).statementCount } ?? 1
            MacIDEAUnavailableView(count > 1 ? "Statements completed" : "Statement completed", systemImage: "checkmark.circle", description: Text("Rows affected: \(affected)"))
                .foregroundStyle(MacIDEATheme.secondaryText)
        } else {
            MacIDEAUnavailableView("Query Results", systemImage: "tablecells", description: Text("Run a SELECT, SHOW, DESCRIBE, or EXPLAIN statement to inspect results."))
                .foregroundStyle(MacIDEATheme.secondaryText)
        }
    }

    private var historyForSelectedProfile: [DatabaseSQLHistoryEntry] {
        guard let profileID = model.databaseFeature.selectedProfileID else { return [] }
        return model.databaseFeature.sqlHistory.filter { $0.profileID == profileID }
    }

    private func runSelectedQuery() {
        if hasSQLSelection {
            run(scope: .selection(sqlSelection))
        } else {
            runAllQuery()
        }
    }

    private func runAllQuery() {
        run(scope: .all)
    }

    private func runSelectionQuery() {
        guard hasSQLSelection else { return }
        run(scope: .selection(sqlSelection))
    }

    private func run(scope: DatabaseSQLExecutionScope) {
        guard let tabID = model.databaseFeature.selectedSQLTabID else { return }
        let analysis = model.databaseFeature.analysis(forSQLTab: tabID, scope: scope)
        if analysis.requiresConfirmation {
            pendingRisk = analysis
            pendingScope = scope
            pendingTabID = tabID
            showsRiskConfirmation = true
        } else {
            Task { await model.databaseFeature.runSQL(in: tabID, scope: scope) }
        }
    }

    private var hasSQLSelection: Bool {
        !sqlSelection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func executionLabel(_ execution: DatabaseSQLExecution) -> Text {
        if let rows = execution.rowsReturned, let affected = execution.rowsAffected {
            return Text("\(rows) rows, \(affected) affected  \(execution.durationMilliseconds) ms")
        }
        if let rows = execution.rowsReturned { return Text("\(rows) rows  \(execution.durationMilliseconds) ms") }
        if let affected = execution.rowsAffected { return Text("\(affected) affected  \(execution.durationMilliseconds) ms") }
        return Text("\(execution.durationMilliseconds) ms")
    }

    private func historyLabel(_ entry: DatabaseSQLHistoryEntry) -> String {
        let singleLine = entry.sql.replacingOccurrences(of: "\n", with: " ")
        return singleLine.count > 72 ? "\(singleLine.prefix(72))..." : singleLine
    }
}

/// Pure sorting and source-row selection mapper for `DatabaseQueryResultGrid`
/// so sorting keeps selections attached to their underlying records and new
/// query results never inherit stale positional selection indices.
struct DatabaseQueryResultSelectionModel {
    static func orderedSourceIndices(
        rows: [DatabaseRow],
        columns: [String],
        sortColumn: String?,
        sortAscending: Bool
    ) -> [Int] {
        guard let sortColumn, columns.contains(sortColumn) else {
            return Array(rows.indices)
        }
        return rows.indices.sorted { lhsIndex, rhsIndex in
            compareValues(
                rows[lhsIndex][sortColumn],
                rows[rhsIndex][sortColumn],
                ascending: sortAscending,
                lhsFallbackIndex: lhsIndex,
                rhsFallbackIndex: rhsIndex
            )
        }
    }

    static func visualSelection(
        fromSourceSelection selectedSourceRows: Set<Int>,
        orderedSourceIndices: [Int]
    ) -> Set<Int> {
        var visual: Set<Int> = []
        for (visualIndex, sourceIndex) in orderedSourceIndices.enumerated() {
            if selectedSourceRows.contains(sourceIndex) {
                visual.insert(visualIndex)
            }
        }
        return visual
    }

    static func sourceSelection(
        fromVisualSelection visualSelection: Set<Int>,
        orderedSourceIndices: [Int]
    ) -> Set<Int> {
        var source: Set<Int> = []
        for visualIndex in visualSelection where orderedSourceIndices.indices.contains(visualIndex) {
            source.insert(orderedSourceIndices[visualIndex])
        }
        return source
    }

    private static func compareValues(
        _ lhs: DatabaseValue?,
        _ rhs: DatabaseValue?,
        ascending: Bool,
        lhsFallbackIndex: Int,
        rhsFallbackIndex: Int
    ) -> Bool {
        let leftNull = lhs == nil || lhs == .null
        let rightNull = rhs == nil || rhs == .null
        if leftNull != rightNull {
            return ascending ? !leftNull : leftNull
        }
        if leftNull && rightNull {
            return lhsFallbackIndex < rhsFallbackIndex
        }

        if let leftNum = numericValue(lhs), let rightNum = numericValue(rhs), leftNum != rightNum {
            return ascending ? leftNum < rightNum : leftNum > rightNum
        }
        let leftText = lhs?.displayText ?? ""
        let rightText = rhs?.displayText ?? ""
        let comparison = leftText.localizedStandardCompare(rightText)
        if comparison == .orderedSame {
            return lhsFallbackIndex < rhsFallbackIndex
        }
        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
    }

    private static func numericValue(_ value: DatabaseValue?) -> Double? {
        switch value {
        case .integer(let intVal): Double(intVal)
        case .number(let doubleVal): doubleVal
        case .decimal(let text): Double(text)
        default: nil
        }
    }
}

private struct DatabaseQueryResultGrid: View {
    var resultIdentity: String = ""
    let columns: [String]
    let rows: [DatabaseRow]

    @State private var activeResultIdentity: String = ""
    @State private var sortColumn: String?
    @State private var sortAscending = true
    @State private var selectedSourceRows: Set<Int> = []

    var body: some View {
        let isSameResult = activeResultIdentity == resultIdentity
        let effectiveSortColumn = isSameResult ? sortColumn : nil
        let effectiveSortAscending = isSameResult ? sortAscending : true
        let effectiveSourceSelection = isSameResult ? selectedSourceRows : []

        let orderedIndices = DatabaseQueryResultSelectionModel.orderedSourceIndices(
            rows: rows,
            columns: columns,
            sortColumn: effectiveSortColumn,
            sortAscending: effectiveSortAscending
        )
        let visualSelection = DatabaseQueryResultSelectionModel.visualSelection(
            fromSourceSelection: effectiveSourceSelection,
            orderedSourceIndices: orderedIndices
        )
        let gridRows = buildGridRows(orderedSourceIndices: orderedIndices)

        return MacIDEADataTableView(
            columns: columns,
            rows: gridRows,
            isEditable: false,
            sortColumn: effectiveSortColumn,
            sortAscending: effectiveSortAscending,
            selectedRows: visualSelection,
            onSelectionChange: { updatedVisualSelection in
                activeResultIdentity = resultIdentity
                selectedSourceRows = DatabaseQueryResultSelectionModel.sourceSelection(
                    fromVisualSelection: updatedVisualSelection,
                    orderedSourceIndices: orderedIndices
                )
            },
            onSortColumn: { column, ascending in
                activeResultIdentity = resultIdentity
                sortColumn = column
                sortAscending = ascending
            }
        )
        .onAppear {
            activeResultIdentity = resultIdentity
        }
        .onChange(of: resultIdentity) { newIdentity in
            activeResultIdentity = newIdentity
            sortColumn = nil
            sortAscending = true
            selectedSourceRows = []
        }
        .onChange(of: columns) { _ in
            sortColumn = nil
            sortAscending = true
            selectedSourceRows = []
        }
        .onChange(of: rows) { _ in
            selectedSourceRows = []
        }
    }

    private func buildGridRows(orderedSourceIndices: [Int]) -> [MacIDEADataGridRow] {
        orderedSourceIndices.enumerated().map { visualIndex, sourceIndex in
            let row = rows[sourceIndex]
            let cells: [MacIDEADataGridCell] = columns.map { column in
                guard let value = row[column] else { return .null() }
                if case .null = value { return .null() }
                return MacIDEADataGridCell(text: value.displayText)
            }
            return MacIDEADataGridRow(
                rowIndex: visualIndex,
                rowNumberLabel: "\(visualIndex + 1)",
                kind: .existing,
                cells: cells
            )
        }
    }
}

private struct DatabaseStructureView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editor: DatabaseSchemaEditorKind?
    @State private var pendingChange: DatabaseSchemaChange?
    @State private var showsDestructiveConfirmation = false

    var body: some View {
        if let table = model.databaseFeature.selectedTable {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Text(table).font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button { editor = .column } label: { Image(systemName: "plus") }.macideaIconButton().help("Add column")
                    Button { editor = .index } label: { Image(systemName: "plus.square.on.square") }.macideaIconButton().help("Add index")
                    Button { editor = .foreignKey } label: { Image(systemName: "link.badge.plus") }.macideaIconButton().help("Add foreign key")
                    Button { Task { await model.databaseFeature.openTable(table) } } label: { Image(systemName: "arrow.clockwise") }.macideaIconButton().help("Refresh structure")
                }
                .padding(.horizontal, 10).frame(height: 36).background(MacIDEATheme.toolHeader)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                List {
                    Section("Columns") {
                        ForEach(model.databaseFeature.columns, id: \.self) { column in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(column)
                                    Text(model.databaseFeature.columnTypes[column] ?? "")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                Spacer()
                                HStack(spacing: 2) {
                                    Button {
                                        editor = .renameColumn(column)
                                    } label: {
                                        Image(systemName: "pencil")
                                    }
                                    .macideaIconButton()
                                    .help("Rename Column…")

                                    Button(role: .destructive) {
                                        pendingChange = DatabaseSchemaChange(operation: "dropColumn", table: table, name: column)
                                        showsDestructiveConfirmation = true
                                    } label: {
                                        Image(systemName: "trash")
                                            .foregroundStyle(MacIDEATheme.error)
                                    }
                                    .macideaIconButton()
                                    .help("Drop Column")
                                }
                            }
                        }
                    }
                    Section("Indexes") {
                        if model.databaseFeature.indexes.isEmpty { Text("No indexes").foregroundStyle(MacIDEATheme.secondaryText) }
                        ForEach(Array(model.databaseFeature.indexes.enumerated()), id: \.offset) { _, row in
                            Text(metadata(row))
                        }
                    }
                    Section("Foreign Keys") {
                        if model.databaseFeature.foreignKeys.isEmpty { Text("No foreign keys").foregroundStyle(MacIDEATheme.secondaryText) }
                        ForEach(Array(model.databaseFeature.foreignKeys.enumerated()), id: \.offset) { _, row in
                            Text(metadata(row))
                        }
                    }
                }
                .listStyle(.inset)
            }
            .sheet(item: $editor) { editor in
                DatabaseSchemaEditorView(
                    kind: editor,
                    table: table,
                    columns: model.databaseFeature.columns,
                    onSave: { change in
                        self.editor = nil
                        Task { _ = await model.databaseFeature.applySchemaChange(change, confirmed: false) }
                    }
                )
                .environment(\.locale, model.settings.language.locale)
                .id(model.settings.language)
            }
            .alert("Drop database object?", isPresented: $showsDestructiveConfirmation, presenting: pendingChange) { change in
                Button("Cancel", role: .cancel) { pendingChange = nil }
                Button("Drop", role: .destructive) {
                    Task { _ = await model.databaseFeature.applySchemaChange(change, confirmed: true) }
                    pendingChange = nil
                }
            } message: { change in
                Text("Dropping \(change.name) cannot be undone by the table editor. A recovery snapshot should be taken before this operation.")
            }
        } else {
            MacIDEAUnavailableView("No Table Selected", systemImage: "list.bullet.rectangle", description: Text("Choose a table to inspect its columns, indexes, and foreign keys."))
                .foregroundStyle(MacIDEATheme.secondaryText)
        }
    }

    private func metadata(_ row: DatabaseRow) -> String {
        row.keys.sorted().compactMap { key in
            guard let value = row[key] else { return nil }
            return "\(key): \(display(value))"
        }.joined(separator: "  ")
    }

    private func display(_ value: DatabaseValue) -> String {
        value.displayText
    }
}

private enum DatabaseSchemaEditorKind: Identifiable {
    case column
    case renameColumn(String)
    case index
    case foreignKey

    var id: String {
        switch self {
        case .column: "column"
        case let .renameColumn(name): "rename-\(name)"
        case .index: "index"
        case .foreignKey: "foreign-key"
        }
    }
}

private struct DatabaseSchemaEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let kind: DatabaseSchemaEditorKind
    let table: String
    let columns: [String]
    let onSave: (DatabaseSchemaChange) -> Void
    @State private var name = ""
    @State private var oldName = ""
    @State private var dataType = "TEXT"
    @State private var nullable = true
    @State private var defaultValue = ""
    @State private var indexName = ""
    @State private var indexColumns: Set<String> = []
    @State private var constraintName = ""
    @State private var referencedTable = ""
    @State private var referencedColumns = ""

    var body: some View {
        VStack(spacing: 0) {
            Text(LocalizedStringKey(title)).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(16)
            Form {
                switch kind {
                case .column:
                    TextField("Column name", text: $name)
                    TextField("SQL type", text: $dataType)
                    Toggle("Allow NULL", isOn: $nullable)
                    TextField("Default expression (optional)", text: $defaultValue)
                case let .renameColumn(column):
                    TextField("Current name", text: Binding(get: { column }, set: { oldName = $0 })).disabled(true)
                    TextField("New name", text: $name)
                case .index:
                    TextField("Index name", text: $indexName)
                    ForEach(columns, id: \.self) { column in
                        Toggle(column, isOn: Binding(get: { indexColumns.contains(column) }, set: { value in if value { indexColumns.insert(column) } else { indexColumns.remove(column) } }))
                    }
                case .foreignKey:
                    TextField("Constraint name", text: $constraintName)
                    TextField("Referenced table", text: $referencedTable)
                    TextField("Referenced columns (comma separated)", text: $referencedColumns)
                    ForEach(columns, id: \.self) { column in
                        Toggle(column, isOn: Binding(get: { indexColumns.contains(column) }, set: { value in if value { indexColumns.insert(column) } else { indexColumns.remove(column) } }))
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Apply") { onSave(makeChange()); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
            }
            .padding(16)
        }
        .frame(width: 480, height: editorHeight)
        .onAppear {
            if case let .renameColumn(column) = kind { oldName = column }
        }
    }

    private var title: String {
        switch kind {
        case .column: "Add Column"
        case .renameColumn: "Rename Column"
        case .index: "Add Index"
        case .foreignKey: "Add Foreign Key"
        }
    }

    private var editorHeight: CGFloat {
        if case .foreignKey = kind { return 430 }
        return 330
    }

    private var isValid: Bool {
        switch kind {
        case .column: !name.isEmpty && !dataType.isEmpty
        case .renameColumn: !oldName.isEmpty && !name.isEmpty
        case .index: !indexName.isEmpty && !indexColumns.isEmpty
        case .foreignKey: !constraintName.isEmpty && !referencedTable.isEmpty && !indexColumns.isEmpty && !referencedColumns.isEmpty
        }
    }

    private func makeChange() -> DatabaseSchemaChange {
        switch kind {
        case .column:
            return DatabaseSchemaChange(operation: "addColumn", table: table, name: name, dataType: dataType, nullable: nullable, defaultValue: defaultValue)
        case .renameColumn:
            return DatabaseSchemaChange(operation: "renameColumn", table: table, name: name, oldName: oldName)
        case .index:
            return DatabaseSchemaChange(operation: "createIndex", table: table, indexName: indexName, indexColumns: columns.filter { indexColumns.contains($0) })
        case .foreignKey:
            return DatabaseSchemaChange(operation: "addForeignKey", table: table, indexColumns: columns.filter { indexColumns.contains($0) }, constraintName: constraintName, referencedTable: referencedTable, referencedColumns: referencedColumns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        }
    }
}

private struct DatabaseDiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var diagnosticKind = "tableSize"
    @State private var pendingRollback: DatabaseRecoveryPoint?
    @State private var showsRollbackConfirmation = false
    @State private var showsBackupSchedule = false

    var body: some View {
        let tab = model.databaseFeature.selectedSQLTab
        let analysis = tab.map { model.databaseFeature.analysis(forSQLTab: $0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("Diagnostic", selection: $diagnosticKind) {
                    Text("Table size").tag("tableSize")
                    Text("Locks").tag("locks")
                    Text("Slow queries").tag("slowQueries")
                    Text("Indexes").tag("indexes")
                    Text("Data quality").tag("dataQuality")
                    Text("Schema impact").tag("schemaImpact")
                }
                .frame(width: 170)
                Button { loadDiagnostics() } label: { Image(systemName: "arrow.clockwise") }.macideaIconButton().help("Run diagnostic")
                Button { if let profileID = model.databaseFeature.selectedProfileID { Task { _ = await model.databaseFeature.createBackup(profileID: profileID) } } } label: { Image(systemName: "archivebox") }.macideaIconButton().help("Create database backup")
                Button { showsBackupSchedule = true } label: { Image(systemName: "calendar.badge.clock") }.macideaIconButton().help("Configure backup schedule")
                if let progress = model.databaseFeature.backupProgress {
                    ProgressView(value: progress)
                        .frame(width: 90)
                        .help("Backing up database")
                }
                Spacer()
            }
            .padding(.horizontal, 10).frame(height: 36).background(MacIDEATheme.toolHeader)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            List {
                Section("SQL safety") {
                    LabeledContent("Selected statement") { DatabaseLocalization.statementKind(analysis?.kind) }
                    LabeledContent("Statements") { Text("\(analysis?.statementCount ?? 0)") }
                    if let warning = analysis?.warning {
                        Label {
                            DatabaseLocalization.text(warning)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                            .foregroundStyle(MacIDEATheme.warning)
                    } else {
                        Label("No destructive pattern detected", systemImage: "checkmark.shield")
                            .foregroundStyle(MacIDEATheme.success)
                    }
                }
                Section("Execution log") {
                    let events = model.databaseFeature.executionEvents
                        .filter { $0.profileID == model.databaseFeature.selectedProfileID }
                        .prefix(20)
                    if events.isEmpty {
                        Text("No execution events yet").foregroundStyle(MacIDEATheme.secondaryText)
                    } else {
                        ForEach(events) { event in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: event.status == .succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(event.status == .succeeded ? MacIDEATheme.success : MacIDEATheme.error)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text("\(event.source.rawValue.uppercased()) · \(event.operation)")
                                            .font(.system(size: 11, weight: .medium))
                                        Spacer()
                                        Text("\(event.durationMilliseconds) ms")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(MacIDEATheme.secondaryText)
                                    }
                                    if let error = event.errorMessage {
                                        Text(error)
                                            .font(.system(size: 10))
                                            .foregroundStyle(MacIDEATheme.error)
                                            .lineLimit(2)
                                    } else if let rows = event.rowsReturned {
                                        Text("\(rows) rows returned")
                                            .font(.system(size: 10))
                                            .foregroundStyle(MacIDEATheme.secondaryText)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("Recent executions") {
                    let entries = model.databaseFeature.sqlHistory
                        .filter { $0.profileID == model.databaseFeature.selectedProfileID }
                        .prefix(10)
                    if entries.isEmpty {
                        Text("No executed SQL yet").foregroundStyle(MacIDEATheme.secondaryText)
                    } else {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    DatabaseLocalization.statementKind(entry.kind)
                                    Spacer()
                                    Text("\(entry.durationMilliseconds) ms")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                Text(entry.sql.replacingOccurrences(of: "\n", with: " "))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                    .lineLimit(1)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                Section("Recovery points") {
                    let points = model.databaseFeature.recoveryPoints.prefix(10)
                    if points.isEmpty { Text("No recovery point yet").foregroundStyle(MacIDEATheme.secondaryText) }
                    ForEach(points) { point in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                DatabaseLocalization.text(point.reason)
                                Text("\(point.byteCount) bytes")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                            }
                            Spacer()
                            Button { pendingRollback = point; showsRollbackConfirmation = true } label: { Image(systemName: "arrow.uturn.backward") }
                                .macideaIconButton().help("Restore recovery point")
                        }
                    }
                }
                Section("Audit") {
                    let entries = model.databaseFeature.auditEntries
                        .filter { $0.profileID == model.databaseFeature.selectedProfileID }
                        .prefix(10)
                    if entries.isEmpty {
                        Text("No audit entries yet").foregroundStyle(MacIDEATheme.secondaryText)
                    }
                    ForEach(entries) { entry in
                        HStack {
                            Image(systemName: entry.succeeded ? "checkmark.circle" : "xmark.circle")
                                .foregroundStyle(entry.succeeded ? MacIDEATheme.success : MacIDEATheme.error)
                            DatabaseLocalization.text(entry.summary)
                            Spacer()
                            DatabaseLocalization.auditAction(entry.action).foregroundStyle(MacIDEATheme.secondaryText)
                        }
                    }
                }
            }
            .listStyle(.inset)
            if let result = model.databaseFeature.lastDiagnostics {
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                let columns = result.columns ?? result.rows.reduce(into: [String]()) { columns, row in
                    for key in row.keys where !columns.contains(key) { columns.append(key) }
                }
                DatabaseQueryResultGrid(columns: columns, rows: result.rows)
                    .frame(minHeight: 170)
            }
        }
        .alert("Restore recovery point?", isPresented: $showsRollbackConfirmation, presenting: pendingRollback) { point in
            Button("Cancel", role: .cancel) { pendingRollback = nil }
            Button("Restore", role: .destructive) {
                Task { _ = await model.databaseFeature.rollback(to: point) }
                pendingRollback = nil
            }
        } message: { point in
            Text("This will restore the saved SQL snapshot from \(point.reason). Current data may be overwritten.")
        }
        .sheet(isPresented: $showsBackupSchedule) {
            if let profile = model.databaseFeature.selectedProfile {
                DatabaseBackupScheduleEditor(profile: profile)
                    .environment(\.locale, model.settings.language.locale)
                    .id(model.settings.language)
            }
        }
    }

    private func loadDiagnostics() {
        Task {
            _ = await model.databaseFeature.loadDiagnostics(DatabaseDiagnosticsRequest(kind: diagnosticKind, schema: "", table: model.databaseFeature.selectedTable ?? ""))
        }
    }
}

private struct DatabaseBackupScheduleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    let profile: DatabaseProfile
    @State private var enabled = true
    @State private var intervalHours = 24
    @State private var retentionCount = 14

    var body: some View {
        VStack(spacing: 0) {
            Text("Backup Schedule").font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(16)
            Form {
                LabeledContent("Connection") { Text(profile.name) }
                Toggle("Enable scheduled backups", isOn: $enabled)
                Stepper(value: $intervalHours, in: 1...720) {
                    Text("Backup interval: \(intervalHours) hours")
                }
                Stepper("Keep \(retentionCount) recovery points", value: $retentionCount, in: 1...365)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    model.databaseFeature.configureBackupSchedule(profileID: profile.id, isEnabled: enabled, intervalHours: intervalHours, retentionCount: retentionCount)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 420, height: 280)
        .onAppear {
            if let schedule = model.databaseFeature.backupSchedules.first(where: { $0.profileID == profile.id }) {
                enabled = schedule.isEnabled
                intervalHours = schedule.intervalHours
                retentionCount = schedule.retentionCount
            }
        }
    }
}

private struct SQLSyntaxEditor: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: AppSettings
    @Binding var text: String
    let completions: [String]
    let onRun: () -> Void
    let onSelectionChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, completions: completions, onRun: onRun, onSelectionChange: onSelectionChange) }

    func makeNSView(context: Context) -> NSScrollView {
        let isDark = colorScheme == .dark
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true

        let textView = SQLTextView(frame: NSRect(x: 0, y: 0, width: 900, height: 240))
        textView.delegate = context.coordinator
        textView.string = text
        textView.font = MacIDEATheme.editorFont(size: CGFloat(settings.editorFontSize))
        applyAppearance(to: textView, in: scrollView, isDark: isDark)
        textView.textContainerInset = NSSize(width: 11, height: 9)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.completionItems = completions
        textView.onRun = onRun
        context.coordinator.onSelectionChange = onSelectionChange
        context.coordinator.textView = textView
        context.coordinator.isDarkAppearance = isDark
        context.coordinator.themeRevision = settings.themeRevision
        context.coordinator.fontSize = settings.editorFontSize
        context.coordinator.highlight()
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? SQLTextView else { return }
        let isDark = colorScheme == .dark
        let appearanceChanged = context.coordinator.isDarkAppearance != isDark
            || context.coordinator.themeRevision != settings.themeRevision
            || context.coordinator.fontSize != settings.editorFontSize
        context.coordinator.isDarkAppearance = isDark
        context.coordinator.themeRevision = settings.themeRevision
        context.coordinator.fontSize = settings.editorFontSize
        context.coordinator.completions = completions
        context.coordinator.onSelectionChange = onSelectionChange
        textView.completionItems = completions
        textView.onRun = onRun
        if appearanceChanged {
            textView.font = MacIDEATheme.editorFont(size: CGFloat(settings.editorFontSize))
            applyAppearance(to: textView, in: scrollView, isDark: isDark)
            context.coordinator.highlight()
        }
        if textView.string != text, !textView.hasMarkedText(), !context.coordinator.isApplyingChange {
            let selection = textView.selectedRange()
            textView.string = text
            let location = min(selection.location, text.utf16.count)
            let length = min(selection.length, text.utf16.count - location)
            textView.setSelectedRange(NSRange(location: location, length: length))
            context.coordinator.highlight()
        }
    }

    private func applyAppearance(to textView: NSTextView, in scrollView: NSScrollView, isDark: Bool) {
        let palette = CodeEditorPalette(
            isDark: isDark,
            theme: MacIDEATheme.resolvedUITheme(isDark: isDark),
            schemeID: settings.editorColorSchemeID,
            importedSchemes: settings.importedEditorColorSchemes
        )
        scrollView.backgroundColor = palette.background
        textView.backgroundColor = palette.background
        textView.textColor = palette.text
        textView.insertionPointColor = palette.caret
        textView.selectedTextAttributes = [
            .backgroundColor: palette.selection,
            .foregroundColor: palette.selectionText
        ]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private var text: Binding<String>
        var completions: [String]
        let onRun: () -> Void
        var onSelectionChange: (String) -> Void
        weak var textView: SQLTextView?
        var isApplyingChange = false
        var isDarkAppearance = true
        var themeRevision: UInt64 = 0
        var fontSize: Double = 13

        init(text: Binding<String>, completions: [String], onRun: @escaping () -> Void, onSelectionChange: @escaping (String) -> Void) {
            self.text = text
            self.completions = completions
            self.onRun = onRun
            self.onSelectionChange = onSelectionChange
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            isApplyingChange = true
            text.wrappedValue = textView.string
            highlight()
            isApplyingChange = false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            let range = textView.selectedRange()
            guard range.length > 0, range.location + range.length <= textView.string.utf16.count else {
                onSelectionChange("")
                return
            }
            onSelectionChange((textView.string as NSString).substring(with: range))
        }

        func textView(
            _ textView: NSTextView,
            completions words: [String],
            forPartialWordRange charRange: NSRange,
            indexOfSelectedItem index: UnsafeMutablePointer<Int>?
        ) -> [String] {
            let prefix = (textView.string as NSString).substring(with: charRange).lowercased()
            let matches = completions.filter { $0.lowercased().hasPrefix(prefix) }
            if let index { index.pointee = 0 }
            return matches
        }

        func highlight() {
            guard let storage = textView?.textStorage else { return }
            SQLSyntaxHighlighter.apply(to: storage, isDark: isDarkAppearance, fontSize: CGFloat(fontSize))
        }
    }
}

private final class SQLTextView: NSTextView {
    var completionItems: [String] = []
    var onRun: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if (modifiers == .command && event.keyCode == 36) || (modifiers == .command && event.keyCode == 76) {
            onRun?()
            return
        }
        if modifiers == .control, event.keyCode == 49 {
            complete(nil)
            return
        }
        super.keyDown(with: event)
    }
}

enum SQLSyntaxHighlighter {
    private static let keywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "DELETE",
        "MERGE", "REPLACE", "CREATE", "ALTER", "DROP", "TRUNCATE", "TABLE", "VIEW",
        "INDEX", "DATABASE", "SCHEMA", "TRIGGER", "PROCEDURE", "FUNCTION", "JOIN",
        "LEFT", "RIGHT", "INNER", "OUTER", "ON", "AS", "AND", "OR", "NOT", "NULL",
        "IS", "IN", "EXISTS", "BETWEEN", "LIKE", "DISTINCT", "GROUP", "BY", "ORDER",
        "HAVING", "LIMIT", "OFFSET", "UNION", "ALL", "WITH", "RETURNING", "SET",
        "SHOW", "DESCRIBE", "DESC", "EXPLAIN", "PRAGMA", "BEGIN", "COMMIT",
        "ROLLBACK", "GRANT", "REVOKE", "CASE", "WHEN", "THEN", "ELSE", "END"
    ]

    static func apply(to storage: NSTextStorage, isDark: Bool, fontSize: CGFloat = 13) {
        let range = NSRange(location: 0, length: storage.length)
        let basePalette = CodeEditorPalette(
            isDark: isDark,
            theme: MacIDEATheme.resolvedUITheme(isDark: isDark),
            schemeID: AppThemeRuntime.shared.editorColorSchemeID
        )
        let syntaxPalette = SyntaxHighlightingColorConfiguration.bundled.palette(
            formatID: nil,
            base: basePalette
        )
        let textColor = syntaxPalette.text
        let keywordColor = syntaxPalette.keyword
        let numberColor = syntaxPalette.number
        let stringColor = syntaxPalette.string
        let commentColor = syntaxPalette.comment

        storage.beginEditing()
        storage.setAttributes([
            .font: MacIDEATheme.editorFont(size: fontSize),
            .foregroundColor: textColor
        ], range: range)

        let source = storage.string as NSString
        let limit = source.length
        var cursor = 0
        while cursor < limit {
            let ch = source.character(at: cursor)

            // Line comment: `-- ...`
            if ch == 45, cursor + 1 < limit, source.character(at: cursor + 1) == 45 {
                let start = cursor
                cursor += 2
                while cursor < limit, source.character(at: cursor) != 10 {
                    cursor += 1
                }
                storage.addAttribute(.foregroundColor, value: commentColor, range: NSRange(location: start, length: cursor - start))
                continue
            }

            // Block comment: `/* ... */`
            if ch == 47, cursor + 1 < limit, source.character(at: cursor + 1) == 42 {
                let start = cursor
                cursor += 2
                while cursor < limit {
                    if source.character(at: cursor) == 42,
                       cursor + 1 < limit,
                       source.character(at: cursor + 1) == 47 {
                        cursor += 2
                        break
                    }
                    cursor += 1
                }
                storage.addAttribute(.foregroundColor, value: commentColor, range: NSRange(location: start, length: cursor - start))
                continue
            }

            // Quoted strings and quoted identifiers (`'...'`, `"..."`, `` `...` ``)
            if ch == 39 || ch == 34 || ch == 96 {
                let start = cursor
                cursor += 1
                while cursor < limit {
                    if source.character(at: cursor) == ch {
                        if cursor + 1 < limit, source.character(at: cursor + 1) == ch {
                            cursor += 2
                            continue
                        }
                        cursor += 1
                        break
                    }
                    cursor += 1
                }
                storage.addAttribute(.foregroundColor, value: stringColor, range: NSRange(location: start, length: cursor - start))
                continue
            }

            // Numbers
            if ch >= 48 && ch <= 57 {
                let start = cursor
                cursor += 1
                var seenDot = false
                while cursor < limit {
                    let unit = source.character(at: cursor)
                    if unit >= 48 && unit <= 57 {
                        cursor += 1
                    } else if unit == 46, !seenDot, cursor + 1 < limit,
                              source.character(at: cursor + 1) >= 48,
                              source.character(at: cursor + 1) <= 57 {
                        seenDot = true
                        cursor += 2
                    } else {
                        break
                    }
                }
                storage.addAttribute(.foregroundColor, value: numberColor, range: NSRange(location: start, length: cursor - start))
                continue
            }

            // Identifiers & SQL keywords
            if (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || ch == 95 {
                let start = cursor
                cursor += 1
                while cursor < limit {
                    let unit = source.character(at: cursor)
                    if (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122)
                        || (unit >= 48 && unit <= 57) || unit == 95 {
                        cursor += 1
                    } else {
                        break
                    }
                }
                let wordRange = NSRange(location: start, length: cursor - start)
                if keywords.contains(source.substring(with: wordRange).uppercased()) {
                    storage.addAttribute(.foregroundColor, value: keywordColor, range: wordRange)
                }
                continue
            }

            cursor += 1
        }
        storage.endEditing()
    }
}
