import MacIDEACoreContracts
import SwiftUI

/// T3-Code-aligned AI Agent configuration section inside Settings → AI & Commit.
struct AIAgentSettingsSectionView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var settings: AppSettings
    @State private var newMCPName = ""
    @State private var newMCPTransport: AIAgentMCPTransport = .stdio
    @State private var newMCPCommandOrURL = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionGroup("AI Agent Harness") {
                Text("Run Antigravity CLI (ACP), Codex CLI, Claude Code CLI, or a Direct HTTP API provider directly in MacIDEA's right sidebar with multi-thread history, diff review, checkpoints, and isolated Git worktrees.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                settingsRow("Default backend") {
                    MacIDEASettingsSelect(
                        selection: $settings.aiAgent.defaultBackend,
                        options: AIAgentBackendKind.allCases,
                        width: 220,
                        accessibilityLabel: "Default backend",
                        title: \AIAgentBackendKind.title
                    )
                }

                settingsRow("Permission mode") {
                    MacIDEASettingsSelect(
                        selection: $settings.aiAgent.defaultPermissionMode,
                        options: AIAgentPermissionMode.allCases,
                        width: 220,
                        accessibilityLabel: "Permission mode",
                        title: \AIAgentPermissionMode.title
                    )
                }

                Text(settings.aiAgent.defaultPermissionMode.summary)
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(
                        settings.aiAgent.defaultPermissionMode == .fullAuto
                            ? MacIDEATheme.warning
                            : MacIDEATheme.secondaryText
                    )
                    .padding(.leading, 182)

                settingsRow("Reasoning effort") {
                    MacIDEASettingsSelect(
                        selection: $settings.aiAgent.defaultReasoningEffort,
                        options: AIAgentReasoningEffort.allCases,
                        width: 220,
                        accessibilityLabel: "Agent reasoning effort",
                        title: \AIAgentReasoningEffort.title
                    )
                }

                settingsRow("Antigravity CLI path") {
                    HStack(spacing: 6) {
                        TextField("Auto-detect (`agy` on PATH / ~/.local/bin)", text: $settings.aiAgent.antigravityCLIPath)
                            .macideaSettingsTextField()
                        Button("Choose…") {
                            if let url = model.platformUI.chooseFile(title: "Choose Antigravity CLI (agy)", prompt: "Choose") {
                                settings.aiAgent.antigravityCLIPath = url.path
                            }
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                }

                settingsRow("Default Antigravity model") {
                    HStack(spacing: 6) {
                        TextField("e.g. gemini-4-neon (blank uses agy default)", text: $settings.aiAgent.defaultAntigravityModel)
                            .macideaSettingsTextField()
                        modelFamilyPickerMenu(
                            backend: .antigravityCLI,
                            selection: $settings.aiAgent.defaultAntigravityModel
                        )
                    }
                }

                settingsRow("Codex CLI path") {
                    HStack(spacing: 6) {
                        TextField("Auto-detect (`codex` on PATH)", text: $settings.aiAgent.codexCLIPath)
                            .macideaSettingsTextField()
                        Button("Choose…") {
                            if let url = model.platformUI.chooseFile(title: "Choose Codex CLI", prompt: "Choose") {
                                settings.aiAgent.codexCLIPath = url.path
                            }
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                }

                settingsRow("Default Codex model") {
                    HStack(spacing: 6) {
                        TextField("Leave blank to use ~/.codex/config.toml default", text: $settings.aiAgent.defaultCodexModel)
                            .macideaSettingsTextField()
                        modelFamilyPickerMenu(
                            backend: .codexCLI,
                            selection: $settings.aiAgent.defaultCodexModel
                        )
                    }
                }

                settingsRow("Claude CLI path") {
                    HStack(spacing: 6) {
                        TextField("Auto-detect (`claude` on PATH)", text: $settings.aiAgent.claudeCLIPath)
                            .macideaSettingsTextField()
                        Button("Choose…") {
                            if let url = model.platformUI.chooseFile(title: "Choose Claude CLI", prompt: "Choose") {
                                settings.aiAgent.claudeCLIPath = url.path
                            }
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                }

                settingsRow("Default Claude model") {
                    HStack(spacing: 6) {
                        TextField("e.g. sonnet, opus (blank uses Claude default)", text: $settings.aiAgent.defaultClaudeModel)
                            .macideaSettingsTextField()
                        modelFamilyPickerMenu(
                            backend: .claudeCLI,
                            selection: $settings.aiAgent.defaultClaudeModel
                        )
                    }
                }

                if let activeProvider = settings.commitMessageAI.activeProvider {
                    HStack(spacing: 8) {
                        Image(systemName: "network")
                            .foregroundStyle(MacIDEATheme.accent)
                        Text("Direct API profile:")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.secondaryText)
                        Text("\(activeProvider.name) · \(activeProvider.model)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(MacIDEATheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    Text("Configure an AI provider profile below to enable Direct API streaming mode and AI commit message generation.")
                        .font(MacIDEATheme.smallFont)
                        .foregroundStyle(MacIDEATheme.secondaryText)
                }

                if let feature = model.aiAgentFeatureIfActive, !feature.detectedCLIs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(feature.detectedCLIs) { item in
                            HStack(spacing: 8) {
                                Image(systemName: item.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.isAvailable ? MacIDEATheme.success : MacIDEATheme.warning)
                                Text(item.backend.title)
                                    .font(.system(size: 12, weight: .medium))
                                Text(item.statusDetail)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                    .lineLimit(1)
                                Spacer()
                                if let path = item.executablePath {
                                    Text(path)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(MacIDEATheme.tertiaryText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(MacIDEATheme.inputBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        Task {
                            if let feature = await model.activateAIAgentModule() {
                                await feature.refreshCLIDetection()
                            }
                        }
                    } label: {
                        Label("Detect Agent CLIs", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(MacIDEASecondaryButtonStyle())

                    if model.isAIAgentAvailable {
                        Button("Open AI Agent Panel") {
                            if !model.isAIAgentVisible {
                                model.toggleAIAgent()
                            }
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                }

                Divider().padding(.vertical, 2)

                MacIDEASettingsCheckbox(
                    isOn: $settings.aiAgent.preferIsolatedWorktree,
                    title: "Prefer isolated Git worktrees for new agent tasks"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.aiAgent.autoOpenDiffOnChanges,
                    title: "Automatically open Diff Review when a turn modifies files"
                )
                MacIDEASettingsCheckbox(
                    isOn: $settings.aiAgent.includeActiveFileContextByDefault,
                    title: "Suggest attaching active editor file/selection in composer"
                )

                Text("Custom agent instructions")
                    .font(.system(size: 11.5, weight: .medium))
                TextEditor(text: $settings.aiAgent.customSystemInstructions)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 68)
                    .padding(5)
                    .macideaRoundedControlBackground(MacIDEATheme.inputBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                            .stroke(MacIDEATheme.inputBorder, lineWidth: 1)
                    }
            }

            sectionGroup("Inline AI & Ghost Text") {
                Text("Use ⌘K in any editable buffer for streaming inline diff edits backed by transactional Undo/Redo. Inline Ghost Text is opt-in (off by default) for zero idle network or CPU overhead.")
                    .font(MacIDEATheme.smallFont)
                    .foregroundStyle(MacIDEATheme.secondaryText)

                MacIDEASettingsCheckbox(
                    isOn: $settings.aiAgent.inlineGhostTextEnabled,
                    title: "Enable opt-in non-blocking inline Ghost Text suggestions (Tab accepts, Esc dismisses)"
                )

                if settings.aiAgent.inlineGhostTextEnabled {
                    settingsRow("Ghost Text debounce") {
                        HStack(spacing: 8) {
                            Slider(
                                value: Binding(
                                    get: { Double(settings.aiAgent.inlineGhostTextDebounceMs) },
                                    set: { settings.aiAgent.inlineGhostTextDebounceMs = Int($0.rounded()) }
                                ),
                                in: 150...1500,
                                step: 50
                            )
                            .frame(width: 180)
                            Text(verbatim: "\(settings.aiAgent.inlineGhostTextDebounceMs) ms")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .frame(width: 56, alignment: .trailing)
                        }
                    }
                }
            }

            sectionGroup("MCP Server & External MCP Clients") {
                MacIDEASettingsCheckbox(
                    isOn: $settings.aiAgent.ideMCPServerEnabled,
                    title: "Expose loopback read-only IDE MCP Server (127.0.0.1 + 256-bit Bearer nonce)"
                )

                if let endpoint = model.ideMCPServerEndpoint {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(MacIDEATheme.success)
                        Text(verbatim: endpoint.urlString)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        Button("Copy Bearer Token") {
                            model.platformUI.copyToClipboard(endpoint.bearerToken)
                            model.showNotification("Copied IDE MCP bearer token to clipboard.")
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(MacIDEATheme.inputBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Configured external MCP servers")
                        .font(.system(size: 11.5, weight: .medium))

                    if settings.aiAgent.mcpServers.isEmpty {
                        Text("No external MCP servers configured.")
                            .font(MacIDEATheme.smallFont)
                            .foregroundStyle(MacIDEATheme.tertiaryText)
                    } else {
                        ForEach(settings.aiAgent.mcpServers) { server in
                            HStack(spacing: 8) {
                                Button {
                                    toggleMCPServerEnabled(id: server.id)
                                } label: {
                                    Image(systemName: server.enabled ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(server.enabled ? MacIDEATheme.success : MacIDEATheme.tertiaryText)
                                }
                                .buttonStyle(.plain)
                                .macideaPointer()

                                Text(verbatim: server.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(MacIDEATheme.primaryText)
                                Text(verbatim: server.transport == .stdio ? server.command : server.endpointURL)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(MacIDEATheme.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button {
                                    removeMCPServer(id: server.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(MacIDEATheme.secondaryText)
                                }
                                .buttonStyle(.plain)
                                .macideaPointer()
                                .help("Remove MCP server")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(MacIDEATheme.inputBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                    }

                    HStack(spacing: 6) {
                        TextField("Server name", text: $newMCPName)
                            .macideaSettingsTextField()
                            .frame(width: 120)
                        MacIDEASettingsSelect(
                            selection: $newMCPTransport,
                            options: AIAgentMCPTransport.allCases,
                            width: 96,
                            accessibilityLabel: "MCP transport",
                            title: \AIAgentMCPTransport.title
                        )
                        TextField(
                            newMCPTransport == .stdio ? "Command (e.g. npx @modelcontextprotocol/server)" : "https://… or http://127.0.0.1:…",
                            text: $newMCPCommandOrURL
                        )
                        .macideaSettingsTextField()
                        Button("Add") {
                            addMCPServerFromDraft()
                        }
                        .buttonStyle(MacIDEASecondaryButtonStyle())
                    }
                }
            }
        }
        .task {
            await autoProbeCLIsIfNeeded()
        }
    }

    private func toggleMCPServerEnabled(id: UUID) {
        guard let idx = settings.aiAgent.mcpServers.firstIndex(where: { $0.id == id }) else { return }
        settings.aiAgent.mcpServers[idx].enabled.toggle()
    }

    private func removeMCPServer(id: UUID) {
        settings.aiAgent.mcpServers.removeAll { $0.id == id }
    }

    private func addMCPServerFromDraft() {
        let trimmedName = newMCPName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = newMCPCommandOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let config: AIAgentMCPServerConfig
        switch newMCPTransport {
        case .stdio:
            let parts = trimmedTarget.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            config = AIAgentMCPServerConfig(
                name: trimmedName,
                transport: .stdio,
                command: parts.first ?? "",
                arguments: Array(parts.dropFirst()),
                endpointURL: "",
                enabled: true
            )
        case .httpSSE:
            config = AIAgentMCPServerConfig(
                name: trimmedName,
                transport: .httpSSE,
                command: "",
                arguments: [],
                endpointURL: trimmedTarget,
                enabled: true
            )
        }
        guard config.isValid else {
            model.showNotification("Invalid MCP server configuration. Provide a name and valid command or HTTPS/loopback URL.")
            return
        }
        settings.aiAgent.mcpServers.append(config)
        newMCPName = ""
        newMCPCommandOrURL = ""
    }

    private func sectionGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(title))
                    .font(.system(size: 13, weight: .medium))
                Rectangle().fill(MacIDEATheme.divider).frame(height: 1)
            }
            content()
        }
        .font(.system(size: 13))
        .foregroundStyle(MacIDEATheme.primaryText)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func autoProbeCLIsIfNeeded() async {
        guard model.isAIAgentAvailable else { return }
        if let feature = model.aiAgentFeatureIfActive {
            if feature.detectedCLIs.isEmpty && !feature.isDetectingCLIs {
                await feature.refreshCLIDetection()
            }
        } else if let feature = await model.activateAIAgentModule() {
            await feature.refreshCLIDetection()
        }
    }

    private func modelFamilyPickerMenu(
        backend: AIAgentBackendKind,
        selection: Binding<String>
    ) -> some View {
        let families = AIAgentModelCatalog.families(for: backend)
        return Menu {
            Button("Backend Default") {
                selection.wrappedValue = ""
            }
            Divider()
            ForEach(families) { family in
                Button {
                    selection.wrappedValue = family.id
                } label: {
                    HStack {
                        Text(family.supportedEfforts.isEmpty
                             ? "\(family.displayName) (Fixed)"
                             : family.displayName)
                        if AIAgentModelCatalog.descriptor(for: selection.wrappedValue, backend: backend)?.id == family.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Text("Presets")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MacIDEATheme.primaryText)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(MacIDEATheme.raised.opacity(0.75))
                .clipShape(RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: MacIDEATheme.Metrics.controlCornerRadius)
                        .stroke(MacIDEATheme.panelBorder, lineWidth: 1)
                }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .macideaPointer()
    }

    private func settingsRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(LocalizedStringKey(title))
                .frame(width: 170, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 28)
    }
}
