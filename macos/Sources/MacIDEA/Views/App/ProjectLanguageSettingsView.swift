import AppKit
import SwiftUI

/// JetBrains-aligned (GoLand / RustRover / PyCharm) project-aware language configuration
/// page. Surfaces SDK/toolchain selection, language environment & library paths,
/// manifest dependency overview, and opt-in Precision LSP configuration without bloated
/// boilerplate options.
struct ProjectLanguageSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var localizationCenter = MacIDEALocalizationCenter.shared
    let category: SettingsCategory
    let editConfigurations: () -> Void

    @State private var executableDraft = ""
    @State private var envDrafts: [String: String] = [:]
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isRefreshingEnv = false
    @State private var showLSPSetupDetails = false

    private var command: String { category.runtimeCommand ?? "" }
    private var providerID: String { category.languageProviderID ?? "" }

    private var candidates: [RuntimeToolCandidate] {
        if category == .python {
            let py3 = model.runtimeFeature.executableCandidates("python3")
            let py = model.runtimeFeature.executableCandidates("python")
            var seen = Set<String>()
            return (py3 + py).filter { seen.insert($0.executableURL.standardizedFileURL.path).inserted }
        }
        return model.runtimeFeature.executableCandidates(command)
    }

    private var goSnapshot: GoProjectEnvironmentSnapshot? { model.projectEnvironmentSnapshot.go }
    private var rustSnapshot: RustProjectEnvironmentSnapshot? { model.projectEnvironmentSnapshot.rust }
    private var pythonSnapshot: PythonProjectEnvironmentSnapshot? { model.projectEnvironmentSnapshot.python }

    private var activeVersionBadge: String? {
        switch category {
        case .go: return goSnapshot?.version
        case .rust: return rustSnapshot?.rustcVersion ?? rustSnapshot?.activeToolchain
        case .python:
            guard let py = pythonSnapshot else { return nil }
            let base = py.version.map { "Python \($0)" }
            if let venv = py.virtualEnvName {
                return [base, "(\(venv))"].compactMap { $0 }.joined(separator: " ")
            }
            return base
        default: return nil
        }
    }

    private var isToolchainDetected: Bool {
        !candidates.isEmpty || !(executableDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var toolchainSectionTitle: LocalizedStringKey {
        switch category {
        case .go: "Go SDK (GOROOT)"
        case .rust: "Rust Toolchain"
        case .python: "Python Interpreter"
        default: "Project Toolchain"
        }
    }

    private var executablePlaceholder: LocalizedStringKey {
        switch category {
        case .go: "Auto-detect Go SDK"
        case .rust: "Auto-detect Cargo"
        case .python: "Auto-detect .venv or system Python"
        default: "Auto-detect"
        }
    }

    private var editableEnvKeys: [String] {
        switch category {
        case .go: ["GOPATH", "GOMODCACHE", "GOPROXY", "GOPRIVATE"]
        case .rust: ["CARGO_HOME", "RUSTUP_TOOLCHAIN", "RUSTFLAGS"]
        case .python: ["PYTHONPATH"]
        default: []
        }
    }

    var body: some View {
        let _ = localizationCenter.revision
        MacIDEASettingsPageContainer(
            title: LocalizedStringKey(category.displayTitle),
            parentTitle: "Languages & Frameworks"
        ) {
            headerTrailingControls
        } content: {
            Text("Project-aware SDK, environment, library paths, and dependencies saved in .macidea/runtime.json and shared across Run, Debug, Terminal, and Precision LSP.")
                .font(MacIDEATheme.smallFont)
                .foregroundStyle(MacIDEATheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            toolchainSection
            environmentPathsSection
            dependenciesSection
            lspAndRunSection
        }
        .task(id: "\(model.id)-\(providerID)") {
            loadDrafts()
            await model.prepareLanguageSettings()
            await refreshEnvironmentSnapshot()
        }
    }

    // MARK: - Header Trailing Controls

    private var headerTrailingControls: some View {
        HStack(spacing: 8) {
            Text(verbatim: model.projectName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.secondaryText)
                .lineLimit(1)

            if let badge = activeVersionBadge {
                HStack(spacing: 4) {
                    Circle()
                        .fill(MacIDEATheme.success)
                        .frame(width: 6, height: 6)
                    Text(verbatim: badge)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(MacIDEATheme.raised))
            } else if !isToolchainDetected {
                HStack(spacing: 4) {
                    Circle()
                        .fill(MacIDEATheme.warning)
                        .frame(width: 6, height: 6)
                    Text("Toolchain not found")
                        .font(.system(size: 11))
                        .foregroundStyle(MacIDEATheme.warning)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(MacIDEATheme.warning.opacity(0.12)))
            }

            Button {
                Task { await refreshEnvironmentSnapshot() }
            } label: {
                if isRefreshingEnv {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(MacIDEASecondaryButtonStyle(horizontalPadding: 12, height: 26, fontSize: 12))
            .disabled(isRefreshingEnv)
        }
    }

    // MARK: - Section 1: SDK / Toolchain / Interpreter

    private var toolchainSection: some View {
        MacIDEASettingsSection(toolchainSectionTitle) {
            MacIDEASettingsFormRow("Executable") {
                HStack(spacing: 8) {
                    TextField(executablePlaceholder, text: $executableDraft)
                        .macideaSettingsTextField()
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit(saveExecutable)
                        .accessibilityLabel("Project executable")

                    Button {
                        if let url = model.chooseProjectExecutable(language: category.rawValue) {
                            executableDraft = url.path
                            saveExecutable()
                        }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .macideaIconButton()
                    .help("Choose executable")

                    if !candidates.isEmpty {
                        Menu("Detected") {
                            ForEach(candidates) { candidate in
                                Button {
                                    executableDraft = candidate.executableURL.path
                                    saveExecutable()
                                } label: {
                                    Text(verbatim: "\(candidate.source.displayName): \(candidate.executableURL.path)")
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .macideaPointer()
                    }

                    Button("Apply", action: saveExecutable)
                        .buttonStyle(MacIDEAPrimaryButtonStyle(
                            backgroundColor: MacIDEATheme.settingsPrimaryAction,
                            restingOpacity: 1
                        ))
                    Button("Auto-detect") {
                        executableDraft = ""
                        saveExecutable()
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                }
            }

            if let candidate = candidates.first {
                MacIDEASettingsFormRow("Effective") {
                    HStack(spacing: 8) {
                        Text(verbatim: candidate.executableURL.path)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(verbatim: candidate.source.displayName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(MacIDEATheme.raised))
                    }
                }
            } else {
                Text(verbatim: model.runtimeFeature.toolGuidance(command).message)
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .foregroundStyle(MacIDEATheme.error)
                    .font(MacIDEATheme.smallFont)
            } else if let statusMessage {
                Text(verbatim: statusMessage)
                    .foregroundStyle(MacIDEATheme.accent)
                    .font(MacIDEATheme.smallFont)
            }
        }
    }

    // MARK: - Section 2: Environment & Library Paths

    private var environmentPathsSection: some View {
        MacIDEASettingsSection("Environment & Library Paths") {
            switch category {
            case .go:
                goEnvironmentBody
            case .rust:
                rustEnvironmentBody
            case .python:
                pythonEnvironmentBody
            default:
                EmptyView()
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Reset Overrides") {
                    resetEnvironmentOverrides()
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
                .disabled(!hasAnyEnvOverride)

                Button("Save Environment") {
                    saveEnvironmentOverrides()
                }
                .buttonStyle(MacIDEAPrimaryButtonStyle(
                    backgroundColor: MacIDEATheme.settingsPrimaryAction,
                    restingOpacity: 1
                ))
            }
        }
    }

    @ViewBuilder
    private var goEnvironmentBody: some View {
        readOnlyPathRow(
            verbatimLabel: "GOROOT",
            isMonospaced: true,
            value: goSnapshot?.goRoot,
            missingKey: "GOROOT not detected"
        )
        editableEnvRow(
            key: "GOPATH",
            placeholder: goSnapshot?.goPath ?? "~/go",
            supportsDirectoryPicker: true
        )
        editableEnvRow(
            key: "GOMODCACHE",
            placeholder: goSnapshot?.goModCache ?? "~/go/pkg/mod",
            supportsDirectoryPicker: true
        )
        editableEnvRow(
            key: "GOPROXY",
            placeholder: goSnapshot?.goProxy ?? "https://proxy.golang.org,direct",
            supportsDirectoryPicker: false
        )
        editableEnvRow(
            key: "GOPRIVATE",
            placeholder: goSnapshot?.goPrivate ?? MacIDEASettingsLocalization.localizedString("e.g. git.corp.com/*"),
            supportsDirectoryPicker: false
        )
    }

    @ViewBuilder
    private var rustEnvironmentBody: some View {
        readOnlyPathRow(
            verbatimLabel: "Sysroot",
            isMonospaced: false,
            value: rustSnapshot?.sysrootPath,
            missingKey: "rustc sysroot not detected"
        )
        readOnlyLocalizedPathRow(
            label: "Standard Library",
            value: rustSnapshot?.stdLibURL?.path,
            missingKey: "rust-src not installed (run `rustup component add rust-src` to browse stdlib source)"
        )
        editableEnvRow(
            key: "CARGO_HOME",
            placeholder: rustSnapshot?.cargoHome ?? "~/.cargo",
            supportsDirectoryPicker: true
        )
        editableEnvRow(
            key: "RUSTUP_TOOLCHAIN",
            placeholder: rustSnapshot?.activeToolchain ?? "stable",
            supportsDirectoryPicker: false
        )
        editableEnvRow(
            key: "RUSTFLAGS",
            placeholder: MacIDEASettingsLocalization.localizedString("Optional compiler flags"),
            supportsDirectoryPicker: false
        )
    }

    @ViewBuilder
    private var pythonEnvironmentBody: some View {
        if pythonSnapshot?.isVirtualEnvironment == true {
            readOnlyLocalizedPathRow(
                label: "Virtual Env (prefix)",
                value: pythonSnapshot?.prefixPath,
                missingKey: "Python prefix not detected"
            )
        } else {
            readOnlyPathRow(
                verbatimLabel: "sys.prefix",
                isMonospaced: true,
                value: pythonSnapshot?.prefixPath,
                missingKey: "Python prefix not detected"
            )
        }
        readOnlyPathRow(
            verbatimLabel: "stdlib",
            isMonospaced: true,
            value: pythonSnapshot?.stdLibURL?.path,
            missingKey: "stdlib path not detected"
        )
        if let sitePackages = pythonSnapshot?.sitePackagesURLs, !sitePackages.isEmpty {
            ForEach(Array(sitePackages.enumerated()), id: \.offset) { index, url in
                readOnlyPathRow(
                    verbatimLabel: index == 0 ? "site-packages" : "site-packages #\(index + 1)",
                    isMonospaced: true,
                    value: url.path,
                    missingKey: ""
                )
            }
        } else {
            readOnlyPathRow(
                verbatimLabel: "site-packages",
                isMonospaced: true,
                value: nil,
                missingKey: "site-packages directory not detected"
            )
        }
        editableEnvRow(
            key: "PYTHONPATH",
            placeholder: pythonSnapshot?.pythonPath ?? MacIDEASettingsLocalization.localizedString("Extra module search paths (: separated)"),
            supportsDirectoryPicker: true
        )
    }

    // MARK: - Section 3: Dependencies & External Libraries Overview

    private var dependenciesSection: some View {
        let deps = activeDependencies
        let manifestURL = activeManifestURL

        return MacIDEASettingsSection(
            "Dependencies & External Libraries",
            subtitle: "Browse the full read-only SDK and dependency source tree under External Libraries in the Project sidebar."
        ) {
            HStack(spacing: 8) {
                Text(verbatim: dependencySummaryTitle)
                    .font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 8)
                if let manifestURL {
                    Button(MacIDEASettingsLocalization.format("Open %@", manifestURL.lastPathComponent)) {
                        model.openFile(manifestURL)
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                }
                if category == .go && model.isGoAvailable {
                    Button("Open Go Tools") {
                        model.isGoVisible = true
                        if model.goProjectFeatureIfActive?.snapshot == nil { model.refreshGoProject() }
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                } else if category == .rust && model.isCargoAvailable {
                    Button("Open Cargo") {
                        model.isCargoVisible = true
                        if model.cargoProjectFeatureIfActive?.snapshot == nil { model.refreshCargoProject() }
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())
                }
            }

            if !deps.isEmpty {
                VStack(spacing: 0) {
                    let preview = Array(deps.prefix(8))
                    ForEach(Array(preview.enumerated()), id: \.element.id) { index, dep in
                        HStack(spacing: 8) {
                            Image(systemName: dep.isDirect ? "shippingbox" : "shippingbox.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(dep.isDirect ? MacIDEATheme.accent : MacIDEATheme.tertiaryText)
                            Text(verbatim: dep.name)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                            if !dep.isDirect {
                                Text("indirect")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(MacIDEATheme.tertiaryText)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(MacIDEATheme.raised))
                            }
                            Spacer(minLength: 6)
                            Text(verbatim: dep.displaySubtitle)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .lineLimit(1)
                            if let srcURL = dep.sourceDirectoryURL {
                                Button {
                                    model.revealProjectItemInFinder(srcURL)
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.system(size: 11))
                                }
                                .macideaIconButton()
                                .help("Reveal cached source in Finder")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        if index < preview.count - 1 {
                            Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
                        }
                    }
                }
                .macideaRoundedControlBackground(MacIDEATheme.inputBackground.opacity(0.6))
                .overlay {
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                        .stroke(MacIDEATheme.divider, lineWidth: 1)
                }

                if deps.count > 8 {
                    Text(verbatim: MacIDEASettingsLocalization.format(
                        "%d more dependencies available under Project → External Libraries.",
                        deps.count - 8
                    ))
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                }
            }
        }
    }

    // MARK: - Section 4: Precision LSP & Run Configurations

    private var lspAndRunSection: some View {
        MacIDEASettingsSection("Precision LSP & Run Configurations") {
            HStack(spacing: 10) {
                MacIDEASettingsCheckbox(
                    isOn: Binding(
                        get: { !model.isLanguageServerDisabledInCurrentWorkspace(providerID: providerID) },
                        set: { model.setLanguageServerEnabled($0, providerID: providerID) }
                    ),
                    title: LocalizedStringKey(
                        MacIDEASettingsLocalization.format(
                            "Enable %@ language server in Precision LSP mode",
                            category.rawValue
                        )
                    )
                )
                Spacer(minLength: 8)
                Button("Edit Configurations…", action: editConfigurations)
                    .buttonStyle(MacIDEASecondaryButtonStyle())
            }

            HStack(spacing: 8) {
                Image(systemName: model.isLightweightIntelligenceMode ? "bolt" : "sparkles")
                    .font(.system(size: 11))
                    .foregroundStyle(MacIDEATheme.accent)
                Text(model.isLightweightIntelligenceMode
                     ? LocalizedStringKey("This window is in Lightweight Mode (zero LSP processes). Enable Precision LSP on demand when needed.")
                     : LocalizedStringKey("Precision LSP mode is active for this window."))
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)
                Spacer(minLength: 8)
                Button(model.isLightweightIntelligenceMode
                       ? LocalizedStringKey("Enable Precision LSP")
                       : LocalizedStringKey("Switch to Lightweight")) {
                    model.toggleSessionLanguageIntelligenceMode()
                }
                .buttonStyle(MacIDEASecondaryButtonStyle())
            }

            DisclosureGroup(
                "Language Server Executable & Installation",
                isExpanded: $showLSPSetupDetails
            ) {
                if let tools = model.languageServerToolsIfActive {
                    LanguageServerSetupView(
                        tools: tools,
                        providers: model.languageProviderCatalog.descriptors.filter { $0.id == providerID },
                        initialProviderID: providerID,
                        language: settings.language,
                        chooseExecutable: { model.chooseLanguageServerExecutable(providerName: $0.displayName) },
                        openOfficialDownload: model.openLanguageServerDownload,
                        configurationChanged: model.languageServerToolConfigurationDidChange,
                        isEmbedded: true
                    )
                    .macideaRoundedControlBackground(MacIDEATheme.settingsSurface)
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.divider, lineWidth: 1)
                    }
                    .padding(.top, 8)
                } else {
                    ProgressView("Loading language settings…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
            }
            .font(.system(size: 12.5, weight: .medium))
        }
    }

    // MARK: - Helpers

    private var activeDependencies: [ProjectDependencyItem] {
        switch category {
        case .go: return goSnapshot?.dependencies ?? []
        case .rust: return rustSnapshot?.dependencies ?? []
        case .python: return pythonSnapshot?.dependencies ?? []
        default: return []
        }
    }

    private var activeManifestURL: URL? {
        switch category {
        case .go: return goSnapshot?.manifestURL ?? model.goManifestURL
        case .rust: return rustSnapshot?.manifestURL ?? model.cargoManifestURL
        case .python: return pythonSnapshot?.manifestURL ?? model.pythonManifestURLs.first
        default: return nil
        }
    }

    private var dependencySummaryTitle: String {
        switch category {
        case .go:
            let mod = goSnapshot?.moduleName ?? "go.mod"
            let directive = goSnapshot?.goDirective.map { " · go \($0)" } ?? ""
            let direct = goSnapshot?.directDependencies.count ?? 0
            let total = goSnapshot?.dependencies.count ?? 0
            return MacIDEASettingsLocalization.format("%@%@ (%d direct / %d total)", mod, directive, direct, total)
        case .rust:
            let crate = rustSnapshot?.crateName ?? "Cargo.toml"
            let count = rustSnapshot?.dependencies.count ?? 0
            return MacIDEASettingsLocalization.format("%@ (%d dependencies)", crate, count)
        case .python:
            let count = pythonSnapshot?.dependencies.count ?? 0
            let spCount = pythonSnapshot?.sitePackagesURLs.count ?? 0
            return MacIDEASettingsLocalization.format("%d declared dependencies · %d site-packages locations", count, spCount)
        default:
            return ""
        }
    }

    private var hasAnyEnvOverride: Bool {
        editableEnvKeys.contains { key in
            !(model.runtimeFeature.customEnvironmentValue(for: key) ?? "").isEmpty
        }
    }

    private func readOnlyPathRow(
        verbatimLabel: String,
        isMonospaced: Bool,
        value: String?,
        missingKey: LocalizedStringKey
    ) -> some View {
        MacIDEASettingsFormRow(verbatimLabel: verbatimLabel, isMonospaced: isMonospaced) {
            readOnlyPathValue(value: value, missingKey: missingKey)
        }
    }

    private func readOnlyLocalizedPathRow(
        label: LocalizedStringKey,
        value: String?,
        missingKey: LocalizedStringKey
    ) -> some View {
        MacIDEASettingsFormRow(label) {
            readOnlyPathValue(value: value, missingKey: missingKey)
        }
    }

    @ViewBuilder
    private func readOnlyPathValue(value: String?, missingKey: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            if let value, !value.isEmpty {
                Text(verbatim: value)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(value)
                Spacer(minLength: 4)
                Button {
                    copyToPasteboard(value)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                }
                .macideaIconButton()
                .help("Copy path")
                Button {
                    model.revealProjectItemInFinder(URL(fileURLWithPath: value))
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                }
                .macideaIconButton()
                .help("Reveal in Finder")
            } else {
                Text(missingKey)
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func editableEnvRow(
        key: String,
        placeholder: String,
        supportsDirectoryPicker: Bool
    ) -> some View {
        MacIDEASettingsFormRow(verbatimLabel: key, isMonospaced: true) {
            HStack(spacing: 8) {
                TextField(placeholder, text: Binding(
                    get: { envDrafts[key] ?? "" },
                    set: { envDrafts[key] = $0 }
                ))
                .macideaSettingsTextField()
                .font(.system(size: 12, design: .monospaced))
                .onSubmit(saveEnvironmentOverrides)

                if supportsDirectoryPicker {
                    Button {
                        let promptTitle = MacIDEASettingsLocalization.format("Choose %@ Directory", key)
                        if let dir = model.chooseProjectDirectory(title: promptTitle) {
                            envDrafts[key] = dir.path
                        }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .macideaIconButton()
                    .help("Choose directory")
                }
            }
        }
    }

    private func loadDrafts() {
        executableDraft = model.runtimeFeature.customExecutablePath(for: command) ?? ""
        var next: [String: String] = [:]
        for key in editableEnvKeys {
            next[key] = model.runtimeFeature.customEnvironmentValue(for: key) ?? ""
        }
        envDrafts = next
        errorMessage = nil
        statusMessage = nil
    }

    private func saveExecutable() {
        do {
            try model.runtimeFeature.setCustomExecutablePath(executableDraft, for: command)
            if command == "go" { model.goToolchainDidChange() }
            executableDraft = model.runtimeFeature.customExecutablePath(for: command) ?? ""
            errorMessage = nil
            statusMessage = MacIDEASettingsLocalization.localizedString("Saved project toolchain setting.")
            Task { await refreshEnvironmentSnapshot() }
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private func saveEnvironmentOverrides() {
        do {
            for key in editableEnvKeys {
                try model.runtimeFeature.setCustomEnvironmentValue(envDrafts[key] ?? "", for: key)
            }
            if category == .go { model.goToolchainDidChange() }
            errorMessage = nil
            statusMessage = MacIDEASettingsLocalization.localizedString("Saved project environment overrides.")
            Task { await refreshEnvironmentSnapshot() }
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private func resetEnvironmentOverrides() {
        do {
            for key in editableEnvKeys {
                envDrafts[key] = ""
                try model.runtimeFeature.setCustomEnvironmentValue("", for: key)
            }
            if category == .go { model.goToolchainDidChange() }
            errorMessage = nil
            statusMessage = MacIDEASettingsLocalization.localizedString("Reset environment overrides to auto-detect.")
            Task { await refreshEnvironmentSnapshot() }
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private func refreshEnvironmentSnapshot() async {
        isRefreshingEnv = true
        defer { isRefreshingEnv = false }
        await model.refreshProjectEnvironmentSnapshot()?.value
    }

    private func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
