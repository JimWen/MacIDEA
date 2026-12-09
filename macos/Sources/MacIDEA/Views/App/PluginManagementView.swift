import SwiftUI
import MacIDEAModuleAPI

struct PluginManagementView: View {
    @EnvironmentObject private var model: AppModel
    var embeddedInSettings: Bool = false
    @State private var searchText = ""
    @State private var selectedPluginID: PluginID?
    @State private var hoveredPluginID: PluginID?
    @State private var pendingEnabledStates: [PluginID: Bool] = [:]
    @State private var isApplyingChanges = false
    @State private var isLanguageExtensionsExpanded = false

    private var filteredPlugins: [PluginManagementSnapshot] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return model.pluginSnapshots }
        return model.pluginSnapshots.filter {
            $0.manifest.displayName.lowercased().contains(query) ||
                $0.manifest.vendor.displayName.lowercased().contains(query)
        }
    }

    private var selectedPlugin: PluginManagementSnapshot? {
        filteredPlugins.first { $0.id == selectedPluginID } ?? filteredPlugins.first
    }

    private var listContent: PluginManagementListContent {
        PluginManagementListContent(plugins: filteredPlugins)
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsLanguageExtensions: Bool {
        isLanguageExtensionsExpanded || isSearching
    }

    private var enabledPluginCount: Int {
        model.pluginSnapshots.filter { effectiveEnabledState(for: $0) }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            if embeddedInSettings {
                embeddedHeader
            } else {
                header
            }
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(MacIDEATheme.divider).frame(width: 1)
                detail
            }
            if !embeddedInSettings || !pendingEnabledStates.isEmpty || isApplyingChanges {
                footer
            }
        }
        .frame(
            minWidth: embeddedInSettings ? nil : 820,
            minHeight: embeddedInSettings ? nil : 560
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .macideaWorkbenchSurface(embeddedInSettings ? MacIDEATheme.settingsSurface : MacIDEATheme.window)
        .onAppear {
            let initialContent = PluginManagementListContent(plugins: model.pluginSnapshots)
            selectedPluginID = initialContent.standalonePlugins.first?.id
                ?? initialContent.installedLanguagePlugins.first?.id
                ?? initialContent.languageExtensions.first?.id
        }
        .onChange(of: searchText) { newValue in
            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isLanguageExtensionsExpanded = true
            }
        }
    }

    private var embeddedHeader: some View {
        MacIDEASettingsPageHeader(title: "Plugins") {
            HStack(spacing: 8) {
                Text("\(enabledPluginCount)/\(model.pluginSnapshots.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MacIDEATheme.settingsControlBackground)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(MacIDEATheme.inputBorder, lineWidth: 1))
                Button("Install from Disk…") {
                    model.installPluginPackage()
                }
                .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 10, height: 26, fontSize: 12))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 24) {
            Text(LocalizedStringKey("Plugins")).font(.system(size: 17, weight: .semibold))
            Spacer()
            Text(LocalizedStringKey("Marketplace")).foregroundStyle(MacIDEATheme.secondaryText)
            HStack(spacing: 7) {
                Text(LocalizedStringKey("Installed"))
                Text("\(model.pluginSnapshots.count)")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 20, height: 20)
                    .background(MacIDEATheme.selection)
                    .clipShape(Circle())
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(MacIDEATheme.selection.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            Image(systemName: "gearshape").foregroundStyle(MacIDEATheme.secondaryText)
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(MacIDEATheme.secondaryText)
                TextField(LocalizedStringKey("Type / to see options"), text: $searchText)
                    .textFieldStyle(.plain)
                Image(systemName: "ellipsis").foregroundStyle(MacIDEATheme.secondaryText)
            }
            .padding(.horizontal, 14).frame(height: 48)
            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            HStack {
                Text(LocalizedStringKey("Downloaded (\(model.pluginSnapshots.count) of \(enabledPluginCount) enabled)"))
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Button(LocalizedStringKey("Install")) { model.installPluginPackage() }
                    .buttonStyle(.borderless).foregroundStyle(MacIDEATheme.accent)
            }
            .padding(.horizontal, 14).frame(height: 38).background(MacIDEATheme.raised)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(listContent.standalonePlugins) { plugin in
                        pluginRow(plugin)
                    }
                    if !listContent.languagePacks.isEmpty {
                        sectionHeader(
                            title: "Language Packs",
                            count: listContent.languagePacks.count
                        )
                        ForEach(listContent.languagePacks) { plugin in
                            pluginRow(plugin)
                        }
                    }
                    if !listContent.officialLanguageBundles.isEmpty {
                        sectionHeader(
                            title: "Official Language Bundles",
                            count: listContent.officialLanguageBundles.count
                        )
                        ForEach(listContent.officialLanguageBundles) { plugin in
                            pluginRow(plugin)
                        }
                    }
                    ForEach(listContent.declarativeLanguageSections) { section in
                        sectionHeader(title: section.title, count: section.plugins.count)
                        ForEach(section.plugins) { plugin in
                            pluginRow(plugin)
                        }
                    }
                    if !listContent.languageExtensions.isEmpty {
                        languageExtensionsDisclosure
                        if showsLanguageExtensions {
                            ForEach(listContent.languageExtensions) { plugin in
                                pluginRow(plugin, isNested: true)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 320)
        .macideaWorkbenchSurface(MacIDEATheme.sidebar)
    }

    private func sectionHeader(title: String, count: Int) -> some View {
        HStack {
            Text(LocalizedStringKey(title))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MacIDEATheme.secondaryText)
            Spacer()
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(MacIDEATheme.tertiaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(MacIDEATheme.raised.opacity(0.55))
    }

    private var languageExtensionsDisclosure: some View {
        let plugins = listContent.languageExtensions
        let enabledCount = plugins.filter { effectiveEnabledState(for: $0) }.count
        return Button {
            toggleLanguageExtensions()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: showsLanguageExtensions ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .frame(width: 14)
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.accent)
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey("More Language Support"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(LocalizedStringKey("\(plugins.count) languages · \(enabledCount) enabled"))
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
                Spacer()
                Text("\(plugins.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(MacIDEATheme.raised)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsLanguageExtensions ? Text("Expanded") : Text("Collapsed"))
        .macideaPointer()
    }

    private func toggleLanguageExtensions() {
        guard !isSearching else { return }
        if isLanguageExtensionsExpanded,
           let selectedPluginID,
           listContent.languageExtensions.contains(where: { $0.id == selectedPluginID }) {
            self.selectedPluginID = listContent.standalonePlugins.first?.id
        }
        isLanguageExtensionsExpanded.toggle()
    }

    private func pluginRow(_ plugin: PluginManagementSnapshot, isNested: Bool = false) -> some View {
        let presentation = presentation(for: plugin)
        let isSelected = selectedPlugin?.id == plugin.id
        let isHovered = hoveredPluginID == plugin.id
        return HStack(spacing: 10) {
            Image(systemName: presentation.systemImage)
                .font(.system(size: 22)).foregroundStyle(presentation.tint)
                .frame(width: 42, height: 42)
                .scaleEffect(isHovered && !isSelected ? 1.06 : 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(LocalizedStringKey(plugin.manifest.displayName)).lineLimit(1)
                        .font(.system(size: 13, weight: .semibold))
                    if let badge = entrypointBadge(for: plugin.manifest.entrypoint.kind) {
                        Text(badge)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(MacIDEATheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(MacIDEATheme.accent.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }
                Text(verbatim: "\(plugin.manifest.version)  \(plugin.manifest.vendor.displayName)")
                    .font(MacIDEATheme.smallFont).foregroundStyle(MacIDEATheme.secondaryText)
            }
            Spacer()
            Image(systemName: effectiveEnabledState(for: plugin) ? "checkmark.square.fill" : "square")
                .foregroundStyle(effectiveEnabledState(for: plugin) ? MacIDEATheme.accent : MacIDEATheme.secondaryText)
        }
        .padding(.leading, isNested ? 32 : 14)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected
                ? MacIDEATheme.selection
                : (isHovered ? MacIDEATheme.raised : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 1) {
            selectedPluginID = plugin.id
        }
        .onHover { hovering in
            if hovering {
                hoveredPluginID = plugin.id
            } else if hoveredPluginID == plugin.id {
                hoveredPluginID = nil
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .macideaPointer()
    }

    @ViewBuilder private var detail: some View {
        if let plugin = selectedPlugin {
            let presentation = presentation(for: plugin)
            let isEnabled = effectiveEnabledState(for: plugin)
            let hasPendingChange = pendingEnabledStates[plugin.id] != nil
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: presentation.systemImage)
                        .font(.system(size: 38)).foregroundStyle(presentation.tint)
                        .frame(width: 50, height: 50)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(LocalizedStringKey(plugin.manifest.displayName)).font(.system(size: 22, weight: .bold))
                        Text("MacIDEA · \(plugin.manifest.vendor.displayName)").foregroundStyle(MacIDEATheme.secondaryText)
                    }
                    Spacer()
                }
                .padding(24)
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                HStack(spacing: 10) {
                    Button(LocalizedStringKey(isEnabled ? "Disable" : "Enable")) {
                        stageEnabledState(!isEnabled, for: plugin)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MacIDEATheme.accent)
                    .disabled(isApplyingChanges || plugin.isRequired)
                    if plugin.origin == .marketplace {
                        Button(LocalizedStringKey("Uninstall"), role: .destructive) { model.uninstallPlugin(plugin.id) }
                            .buttonStyle(.bordered)
                            .disabled(isApplyingChanges)
                    }
                }.padding(24)
                Text(LocalizedStringKey("Overview")).font(.system(size: 15, weight: .semibold)).padding(.horizontal, 24)
                VStack(alignment: .leading, spacing: 12) {
                    Text(LocalizedStringKey(presentation.summary))
                        .foregroundStyle(MacIDEATheme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if let supports = plugin.manifest.languageSupports, !supports.isEmpty {
                        pluginLanguageBoundaryDetails(manifest: plugin.manifest, supports: supports)
                    }
                    Label(
                        LocalizedStringKey(hasPendingChange ? "Pending confirmation" : plugin.statusMessage),
                        systemImage: hasPendingChange ? "clock.badge.exclamationmark" : (isEnabled ? "checkmark.circle.fill" : "pause.circle")
                    )
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(hasPendingChange ? MacIDEATheme.warning : (isEnabled ? MacIDEATheme.success : MacIDEATheme.secondaryText))
                }
                .padding(24)
                Spacer()
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 30))
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Text(LocalizedStringKey("No Plugins"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            if !pendingEnabledStates.isEmpty || isApplyingChanges {
                Text(LocalizedStringKey("Pending plugin changes: \(pendingEnabledStates.count)"))
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Button(LocalizedStringKey("Cancel")) {
                    pendingEnabledStates.removeAll()
                }
                .buttonStyle(.bordered)
                .disabled(isApplyingChanges)
                Button {
                    applyPendingChanges()
                } label: {
                    if isApplyingChanges {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(LocalizedStringKey("Confirm"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(MacIDEATheme.accent)
                .disabled(isApplyingChanges)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .macideaWorkbenchSurface(MacIDEATheme.toolHeader)
        .animation(.easeOut(duration: 0.15), value: pendingEnabledStates.isEmpty)
    }

    private func effectiveEnabledState(for plugin: PluginManagementSnapshot) -> Bool {
        pendingEnabledStates[plugin.id] ?? plugin.isEnabled
    }

    private func stageEnabledState(_ enabled: Bool, for plugin: PluginManagementSnapshot) {
        if enabled == plugin.isEnabled {
            pendingEnabledStates.removeValue(forKey: plugin.id)
        } else {
            pendingEnabledStates[plugin.id] = enabled
        }
    }

    private func applyPendingChanges() {
        let changes = pendingEnabledStates
        guard !changes.isEmpty, !isApplyingChanges else { return }
        isApplyingChanges = true
        Task { @MainActor in
            let appliedPluginIDs = await model.applyPluginEnabledChanges(changes)
            for pluginID in appliedPluginIDs {
                pendingEnabledStates.removeValue(forKey: pluginID)
            }
            isApplyingChanges = false
        }
    }

    private func entrypointBadge(for kind: PluginEntrypointKind) -> String? {
        switch kind {
        case .nativeBundle: "Bundle"
        case .declarative: "Config"
        case .builtIn: nil
        }
    }

    private func pluginLanguageBoundaryDetails(
        manifest: PluginManifest,
        supports: [LanguageSupportDeclaration]
    ) -> some View {
        let extensions = supports.flatMap(\.fileExtensions).map { ".\($0)" }.joined(separator: ", ")
        let markers = supports.flatMap(\.projectFileNames).joined(separator: ", ")
        let capabilities = declaredCapabilityLabels(manifest: manifest, supports: supports)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(LocalizedStringKey("Package Type:"))
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Text(manifest.entrypoint.kind == .nativeBundle
                     ? "Independent Native Bundle"
                     : (manifest.entrypoint.kind == .declarative ? "Declarative Config Plugin" : "Built-in Language Support"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacIDEATheme.primaryText)
            }
            if !capabilities.isEmpty {
                HStack(spacing: 5) {
                    ForEach(capabilities, id: \.self) { label in
                        Text(label)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(MacIDEATheme.raised)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
            if !extensions.isEmpty {
                Text("Files: \(extensions)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
            if !markers.isEmpty {
                Text("Project markers: \(markers)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.secondaryText)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacIDEATheme.inputBackground.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MacIDEATheme.divider, lineWidth: 1))
    }

    private func declaredCapabilityLabels(
        manifest: PluginManifest,
        supports: [LanguageSupportDeclaration]
    ) -> [String] {
        var labels: [String] = []
        let allCapabilities = Set(manifest.modules.flatMap(\.manifest.providedCapabilities))
        if supports.contains(where: { $0.syntaxProfilePath != nil }) { labels.append("Syntax JSON") }
        if supports.contains(where: { $0.languageServerModuleID != nil }) { labels.append("LSP") }
        if supports.contains(where: { $0.executionModuleID != nil }) { labels.append("Run") }
        if supports.contains(where: { $0.testingModuleID != nil }) { labels.append("Test") }
        if supports.contains(where: { $0.debugModuleID != nil }) { labels.append("Debug") }
        if supports.contains(where: { allCapabilities.contains(.languageProjectTools($0.id)) }) {
            labels.append("Project Tools")
        }
        return labels
    }

    private func presentation(for plugin: PluginManagementSnapshot) -> PluginPresentation {
        let id = plugin.id.rawValue
        let languageID = plugin.manifest.languageSupports?.first?.id ?? ""
        if let meta = plugin.manifest.metadata,
           let summary = meta.summary, !summary.isEmpty {
            let icon = meta.iconSystemName ?? "puzzlepiece.extension.fill"
            let tint: Color = switch languageID {
            case "go": MacIDEATheme.accent
            case "rust": Color.orange
            case "python": MacIDEATheme.warning
            default: MacIDEATheme.accent
            }
            return PluginPresentation(systemImage: icon, tint: tint, summary: summary)
        }
        if id == "dev.macidea.plugin.database" {
            return PluginPresentation(
                systemImage: "cylinder.split.1x2",
                tint: MacIDEATheme.warning,
                summary: "Connect to databases, browse schemas, edit data, run SQL, and manage backups from the Database workspace."
            )
        }

        let supportsExecution = plugin.manifest.modules.contains {
            $0.manifest.providedCapabilities.contains(.languageExecutionExtension(languageID))
        }
        let summary: String
        if plugin.manifest.entrypoint.kind == .declarative {
            summary = "Declarative language configuration providing syntax highlighting and offline keyword completion."
        } else if supportsExecution {
            summary = "Adds language-server integration, formatting, running, and test support."
        } else {
            summary = "Adds language-server integration and formatting support."
        }

        switch languageID {
        case "go": return .init(systemImage: "g.circle.fill", tint: MacIDEATheme.accent, summary: summary)
        case "python": return .init(systemImage: "chevron.left.forwardslash.chevron.right", tint: MacIDEATheme.warning, summary: summary)
        case "node": return .init(systemImage: "hexagon.fill", tint: MacIDEATheme.success, summary: summary)
        case "rust": return .init(systemImage: "gearshape.2.fill", tint: Color.orange, summary: summary)
        case "swift": return .init(systemImage: "swift", tint: Color.orange, summary: summary)
        case "clangd", "csharp", "fsharp", "kotlin", "scala", "groovy", "zig", "solidity":
            return .init(systemImage: "chevron.left.forwardslash.chevron.right", tint: MacIDEATheme.accent, summary: summary)
        case "html", "css", "vue", "svelte", "astro", "php":
            return .init(systemImage: "globe", tint: MacIDEATheme.success, summary: summary)
        case "json", "yaml", "xml", "toml", "graphql", "protobuf", "prisma":
            return .init(systemImage: "curlybraces.square.fill", tint: Color.cyan, summary: summary)
        case "markdown": return .init(systemImage: "doc.richtext.fill", tint: MacIDEATheme.secondaryText, summary: summary)
        case "sql": return .init(systemImage: "cylinder.fill", tint: MacIDEATheme.warning, summary: summary)
        case "dockerfile": return .init(systemImage: "shippingbox.fill", tint: Color.cyan, summary: summary)
        case "terraform": return .init(systemImage: "square.3.layers.3d", tint: Color.indigo, summary: summary)
        case "shell", "powershell", "make", "cmake":
            return .init(systemImage: "terminal.fill", tint: MacIDEATheme.secondaryText, summary: summary)
        default: return .init(systemImage: "puzzlepiece.extension.fill", tint: MacIDEATheme.accent, summary: summary)
        }
    }
}

struct PluginManagementCategorySection: Identifiable {
    let id: String
    let title: String
    let plugins: [PluginManagementSnapshot]
}

struct PluginManagementListContent {
    let standalonePlugins: [PluginManagementSnapshot]
    let languagePacks: [PluginManagementSnapshot]
    let installedLanguagePlugins: [PluginManagementSnapshot]
    let officialLanguageBundles: [PluginManagementSnapshot]
    let declarativeLanguageSections: [PluginManagementCategorySection]
    let languageExtensions: [PluginManagementSnapshot]

    init(plugins: [PluginManagementSnapshot]) {
        languagePacks = plugins.filter { $0.manifest.isLanguagePackPlugin }
        standalonePlugins = plugins.filter { plugin in
            plugin.manifest.languageSupports?.isEmpty != false && !plugin.manifest.isLanguagePackPlugin
        }
        installedLanguagePlugins = plugins.filter { plugin in
            plugin.manifest.languageSupports?.isEmpty == false
                && (plugin.manifest.entrypoint.kind == .nativeBundle
                    || plugin.manifest.entrypoint.kind == .declarative)
        }
        officialLanguageBundles = installedLanguagePlugins.filter {
            $0.manifest.entrypoint.kind == .nativeBundle
        }
        let declarative = installedLanguagePlugins.filter {
            $0.manifest.entrypoint.kind == .declarative
        }
        let orderedCategories: [(id: String, title: String)] = [
            ("web-language", "Web & Frontend"),
            ("config-language", "Config & Markup"),
            ("devops-language", "Data & DevOps"),
            ("language-pack", "Language Packs")
        ]
        var sections: [PluginManagementCategorySection] = []
        var consumedIDs: Set<PluginID> = []
        for category in orderedCategories {
            let matching = declarative.filter { $0.manifest.metadata?.category == category.id }
            if !matching.isEmpty {
                sections.append(PluginManagementCategorySection(
                    id: category.id,
                    title: category.title,
                    plugins: matching
                ))
                consumedIDs.formUnion(matching.map(\.id))
            }
        }
        let otherDeclarative = declarative.filter { !consumedIDs.contains($0.id) }
        if !otherDeclarative.isEmpty {
            sections.append(PluginManagementCategorySection(
                id: "other-declarative",
                title: "Declarative Languages",
                plugins: otherDeclarative
            ))
        }
        declarativeLanguageSections = sections
        languageExtensions = plugins.filter { plugin in
            plugin.manifest.languageSupports?.isEmpty == false
                && plugin.manifest.entrypoint.kind == .builtIn
        }
    }
}

private struct PluginPresentation {
    let systemImage: String
    let tint: Color
    let summary: String
}
