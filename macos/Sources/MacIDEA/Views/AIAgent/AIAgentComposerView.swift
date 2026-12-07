import MacIDEAAIAgentModule
import MacIDEACoreContracts
import SwiftUI

struct AIAgentComposerView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var feature: AIAgentFeatureModel
    @State private var isCustomModelPopoverPresented = false
    @State private var customModelDraft = ""
    @State private var selectedAutocompleteIndex = 0
    @State private var symbolMentionSuggestions: [AIAgentSymbolMentionSuggestion] = []
    @State private var symbolMentionTask: Task<Void, Never>?

    private enum ComposerAtSuggestion: Identifiable {
        case file(String)
        case symbol(AIAgentSymbolMentionSuggestion)
        case git(AIAgentGitContextScope)

        var id: String {
            switch self {
            case .file(let path): "file:\(path)"
            case .symbol(let sym): "sym:\(sym.id)"
            case .git(let scope): "git:\(scope.rawValue)"
            }
        }

        var iconName: String {
            switch self {
            case .file: "doc.text"
            case .symbol: "fx"
            case .git: "arrow.triangle.branch"
            }
        }

        var title: String {
            switch self {
            case .file(let path): path
            case .symbol(let sym): "@\(sym.name)"
            case .git(let scope): "@git:\(scope.shortLabel)"
            }
        }

        var subtitle: String? {
            switch self {
            case .file: nil
            case .symbol(let sym): "\(sym.relativePath):\(sym.line)"
            case .git(let scope): scope.title
            }
        }
    }

    private static let supportedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]
    private var activeThread: AIAgentThread? { feature.selectedThread }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let suggestions = activeSlashSuggestions, !suggestions.isEmpty {
                slashAutocompleteCard(suggestions)
            } else if let atSuggestions = activeAtSuggestions, !atSuggestions.isEmpty {
                atMentionAutocompleteCard(atSuggestions)
            }

            contextChipsRow

            ZStack(alignment: .topLeading) {
                if feature.composerDraft.isEmpty {
                    Text(feature.isSelectedThreadRunning
                        ? "Queue a follow-up prompt… (⌘↩ to queue)"
                        : "Ask AI Agent… (@file, @symbol:, @git:, /plan, ⌘↩)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacIDEATheme.tertiaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $feature.composerDraft)
                    .font(.system(size: 12.5))
                    .foregroundStyle(MacIDEATheme.primaryText)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 54, maxHeight: 132)
                    .padding(4)
            }
            .background(MacIDEATheme.inputBackground)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(MacIDEATheme.inputBorder, lineWidth: 1))

            bottomControlsRow
        }
        .padding(10)
        .background(MacIDEATheme.sidebar)
        .onChange(of: feature.composerDraft) { _ in
            selectedAutocompleteIndex = 0
            refreshSymbolMentionSuggestionsIfNeeded()
        }
        .onDisappear {
            symbolMentionTask?.cancel()
            symbolMentionTask = nil
        }
    }

    private var contextChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                if let document = model.activeDocument {
                    let hasSelection = !model.editorSelectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        model.attachActiveEditorContextToAgent()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 9, weight: .bold))
                            Text(hasSelection ? "Selection" : document.url.lastPathComponent)
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(MacIDEATheme.secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(MacIDEATheme.raised.opacity(0.65))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(MacIDEATheme.divider, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .macideaPointer()
                    .help("Attach active editor file or selection as context")
                }

                Button {
                    attachImageFromPanel()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 9.5, weight: .medium))
                        Text("Image")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(MacIDEATheme.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(MacIDEATheme.raised.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(MacIDEATheme.divider, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help("Attach a screenshot or image for Antigravity / Codex / Direct API")

                ForEach(feature.attachedContexts) { attachment in
                    HStack(spacing: 4) {
                        Image(systemName: attachment.iconName)
                            .font(.system(size: 9.5))
                            .foregroundStyle(MacIDEATheme.accent)
                        Text(attachment.displayLabel)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                        Button {
                            feature.removeAttachment(id: attachment.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(MacIDEATheme.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .macideaPointer()
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(MacIDEATheme.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                }
            }
        }
    }

    private func attachImageFromPanel() {
        guard let url = model.platformUI.chooseFile(title: "Attach Image to AI Agent", prompt: "Attach") else {
            return
        }
        let ext = url.pathExtension.lowercased()
        guard Self.supportedImageExtensions.contains(ext) else {
            model.showNotification("Supported image formats: PNG, JPEG, WebP, GIF")
            return
        }
        feature.addAttachment(AIAgentContextAttachment(
            kind: .image(path: url.standardizedFileURL.path, displayName: url.lastPathComponent)
        ))
    }

    private var bottomControlsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                backendPill
                modelPill(compact: false)
                effortPill
                modePill(compact: false)
                Spacer(minLength: 4)
                submitControls
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    backendPill
                    modelPill(compact: true)
                    effortPill
                    Spacer(minLength: 0)
                }
                HStack(spacing: 5) {
                    modePill(compact: true)
                    Spacer(minLength: 4)
                    submitControls
                }
            }
        }
    }

    @ViewBuilder
    private var submitControls: some View {
        HStack(spacing: 5) {
            if feature.isSelectedThreadRunning {
                Button {
                    feature.stopActiveTurn()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 24, height: 24)
                        .background(MacIDEATheme.error)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .macideaPointer()
                .help("Stop active turn")
            }

            let canSubmit = !feature.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button {
                feature.submitComposerPrompt()
            } label: {
                Image(systemName: feature.isSelectedThreadRunning ? "text.badge.plus" : "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 26, height: 24)
                    .background(canSubmit ? MacIDEATheme.accent : MacIDEATheme.tertiaryText.opacity(0.4))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .macideaPointer()
            .keyboardShortcut(.return, modifiers: [.command])
            .help(feature.isSelectedThreadRunning ? "Queue follow-up (⌘↩)" : "Send prompt (⌘↩)")
        }
        .fixedSize()
    }

    private var backendPill: some View {
        let current = activeThread?.backend ?? model.settings.aiAgent.defaultBackend
        return Menu {
            ForEach(AIAgentBackendKind.allCases) { backend in
                let available = feature.detection(for: backend)?.isAvailable ?? true
                Button {
                    feature.updateSelectedThreadBackend(backend)
                } label: {
                    HStack {
                        Text(available ? backend.title : "\(backend.title) (not detected)")
                        if backend == current {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            pillLabel(icon: current.iconName, text: current.shortTitle, tint: MacIDEATheme.primaryText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .macideaPointer()
        .help("Select AI Agent provider")
    }

    private func modelPill(compact: Bool) -> some View {
        let backend = activeThread?.backend ?? model.settings.aiAgent.defaultBackend
        let activeModel = activeThread?.model ?? ""
        let labelText = AIAgentModelCatalog.displayLabel(
            for: activeModel,
            backend: backend,
            compact: compact
        )
        let families = AIAgentModelCatalog.families(for: backend)
        let activeDescriptor = AIAgentModelCatalog.descriptor(for: activeModel, backend: backend)
        return Menu {
            Button {
                feature.updateSelectedThreadModel("")
            } label: {
                HStack {
                    Text("Backend Default")
                    if activeModel.isEmpty {
                        Image(systemName: "checkmark")
                    }
                }
            }
            if !families.isEmpty {
                Divider()
                ForEach(families) { family in
                    Button {
                        feature.updateSelectedThreadModel(family.id)
                    } label: {
                        HStack {
                            Text(family.supportedEfforts.isEmpty
                                 ? "\(family.displayName) (Fixed)"
                                 : family.displayName)
                            if activeDescriptor?.id == family.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Custom Model…") {
                customModelDraft = activeModel
                isCustomModelPopoverPresented = true
            }
        } label: {
            pillLabel(
                icon: "cpu",
                text: labelText,
                tint: MacIDEATheme.secondaryText,
                flexible: compact
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .layoutPriority(compact ? -1 : 0)
        .macideaPointer()
        .help("Select model family for this thread (\(activeModel.isEmpty ? "Backend Default" : activeModel))")
        .popover(isPresented: $isCustomModelPopoverPresented, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Custom Model")
                    .font(.system(size: 12, weight: .semibold))
                TextField("e.g. gemini-4-neon, gpt-5.4, sonnet", text: $customModelDraft)
                    .macideaSettingsTextField()
                HStack {
                    Spacer()
                    Button("Apply") {
                        feature.updateSelectedThreadModel(customModelDraft)
                        isCustomModelPopoverPresented = false
                    }
                    .buttonStyle(MacIDEAPrimaryButtonStyle(
                        backgroundColor: MacIDEATheme.settingsPrimaryAction,
                        restingOpacity: 1,
                        horizontalPadding: 12,
                        height: 26,
                        fontSize: 11.5
                    ))
                }
            }
            .padding(12)
            .frame(width: 240)
            .background(MacIDEATheme.raised)
        }
    }

    @ViewBuilder
    private var effortPill: some View {
        let backend = activeThread?.backend ?? model.settings.aiAgent.defaultBackend
        let activeModel = activeThread?.model ?? ""
        let supported = AIAgentModelCatalog.supportedEfforts(for: activeModel, backend: backend)
        if !supported.isEmpty {
            let current = AIAgentModelCatalog.clampEffort(
                activeThread?.reasoningEffort ?? .medium,
                supported: supported
            )
            Menu {
                ForEach(supported) { effort in
                    Button {
                        feature.updateSelectedThreadEffort(effort)
                    } label: {
                        HStack {
                            Text(effort.title)
                            if effort == current {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                pillLabel(icon: "dial.medium", text: current.title, tint: MacIDEATheme.secondaryText)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .macideaPointer()
            .help("Reasoning effort")
        }
    }

    private func modePill(compact: Bool) -> some View {
        let current = activeThread?.permissionMode ?? .supervised
        let tint: Color = {
            switch current {
            case .plan: MacIDEATheme.accent
            case .supervised: MacIDEATheme.success
            case .autoEdit: MacIDEATheme.warning
            case .fullAuto: MacIDEATheme.error
            }
        }()
        return Menu {
            ForEach(AIAgentPermissionMode.allCases) { mode in
                Button {
                    feature.updateSelectedThreadPermissionMode(mode)
                } label: {
                    HStack {
                        Text("\(mode.title) — \(mode.summary)")
                        if mode == current {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            pillLabel(
                icon: current.iconName,
                text: current.title,
                tint: tint,
                flexible: false
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .macideaPointer()
        .help(current.summary)
    }

    private func pillLabel(
        icon: String,
        text: String,
        tint: Color,
        flexible: Bool = false
    ) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .medium))
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .frame(height: 22)
        .frame(minWidth: flexible ? 44 : nil, maxWidth: flexible ? 140 : nil, alignment: .leading)
        .background(MacIDEATheme.raised.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(MacIDEATheme.divider, lineWidth: 1))
    }

    // MARK: - Slash & @file Autocomplete

    private var activeSlashSuggestions: [AIAgentSlashCommand]? {
        let trimmed = feature.composerDraft.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/"), !trimmed.contains(" ") else { return nil }
        let query = trimmed.lowercased()
        return AIAgentSlashCommand.builtIn.filter {
            $0.command.hasPrefix(query) || $0.title.lowercased().contains(String(query.dropFirst()))
        }
    }

    private var activeAtSuggestions: [ComposerAtSuggestion]? {
        guard let range = trailingAtQueryRange(in: feature.composerDraft),
              let workspaceURL = model.workspaceURL else { return nil }
        let rawQuery = String(feature.composerDraft[range].dropFirst())
        let lowerQuery = rawQuery.lowercased()

        // 1. Explicit `@git` or `@git:<scope>` prefix -> show matching Git context chips first.
        if lowerQuery == "git" || lowerQuery.hasPrefix("git:") {
            let scopeQuery = lowerQuery.hasPrefix("git:") ? String(lowerQuery.dropFirst(4)) : ""
            let scopes = AIAgentGitContextScope.allCases.filter {
                scopeQuery.isEmpty || $0.shortLabel.contains(scopeQuery) || $0.title.lowercased().contains(scopeQuery)
            }
            return scopes.map { .git($0) }
        }

        // 2. Explicit `@symbol:<query>` / `@sym:<query>` -> show Rust Core workspace symbol matches.
        if lowerQuery.hasPrefix("symbol:") || lowerQuery.hasPrefix("sym:") {
            return symbolMentionSuggestions.map { .symbol($0) }
        }

        // 3. General `@<query>` -> show matching Git scopes (when empty or prefix matches), symbols, and files.
        var results: [ComposerAtSuggestion] = []
        if lowerQuery.isEmpty {
            results.append(.git(.workingDiff))
            results.append(.git(.currentBranch))
        } else if "git".hasPrefix(lowerQuery) {
            results.append(contentsOf: AIAgentGitContextScope.allCases.map { .git($0) })
        }

        if !symbolMentionSuggestions.isEmpty && !lowerQuery.isEmpty {
            results.append(contentsOf: symbolMentionSuggestions.prefix(4).map { .symbol($0) })
        }

        let rootPrefix = workspaceURL.standardizedFileURL.path.hasSuffix("/")
            ? workspaceURL.standardizedFileURL.path
            : workspaceURL.standardizedFileURL.path + "/"
        let relativeFiles = model.projectFiles.compactMap { url -> String? in
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPrefix) else { return nil }
            return String(path.dropFirst(rootPrefix.count))
        }
        let fileMatches = relativeFiles.filter { path in
            lowerQuery.isEmpty || path.lowercased().contains(lowerQuery)
        }
        let remainingSlots = max(0, 8 - results.count)
        results.append(contentsOf: fileMatches.prefix(remainingSlots).map { .file($0) })
        return results.isEmpty ? nil : results
    }

    private func refreshSymbolMentionSuggestionsIfNeeded() {
        symbolMentionTask?.cancel()
        guard let range = trailingAtQueryRange(in: feature.composerDraft) else {
            if !symbolMentionSuggestions.isEmpty { symbolMentionSuggestions = [] }
            return
        }
        let rawQuery = String(feature.composerDraft[range].dropFirst())
        let lowerQuery = rawQuery.lowercased()
        let symbolQuery: String
        if lowerQuery.hasPrefix("symbol:") {
            symbolQuery = String(rawQuery.dropFirst(7))
        } else if lowerQuery.hasPrefix("sym:") {
            symbolQuery = String(rawQuery.dropFirst(4))
        } else if rawQuery.count >= 2 && !lowerQuery.hasPrefix("git") {
            symbolQuery = rawQuery
        } else {
            if !symbolMentionSuggestions.isEmpty { symbolMentionSuggestions = [] }
            return
        }
        guard !symbolQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            symbolMentionSuggestions = []
            return
        }
        symbolMentionTask = Task {
            let matches = await model.searchAgentSymbolMentions(query: symbolQuery, limit: 8)
            guard !Task.isCancelled else { return }
            symbolMentionSuggestions = matches
        }
    }

    private func slashAutocompleteCard(_ commands: [AIAgentSlashCommand]) -> some View {
        let visible = Array(commands.prefix(6))
        let clampedIndex = min(max(0, selectedAutocompleteIndex), max(0, visible.count - 1))
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, cmd in
                Button {
                    applySlashSuggestion(cmd)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: cmd.iconName)
                            .font(.system(size: 11))
                            .foregroundStyle(MacIDEATheme.accent)
                            .frame(width: 14)
                        Text(cmd.command)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                        Text(cmd.subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(MacIDEATheme.secondaryText)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(index == clampedIndex ? MacIDEATheme.subtleSelection : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .macideaPointer()
            }
        }
        .padding(4)
        .background(MacIDEATheme.raised)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(MacIDEATheme.panelBorder, lineWidth: 1))
        .background(
            autocompleteKeyboardShortcuts(
                count: visible.count,
                onAccept: {
                    if clampedIndex < visible.count {
                        applySlashSuggestion(visible[clampedIndex])
                    }
                }
            )
        )
    }

    private func atMentionAutocompleteCard(_ suggestions: [ComposerAtSuggestion]) -> some View {
        let clampedIndex = min(max(0, selectedAutocompleteIndex), max(0, suggestions.count - 1))
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button {
                    applyAtSuggestion(suggestion)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: suggestion.iconName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(MacIDEATheme.accent)
                            .frame(width: 14)
                        Text(verbatim: suggestion.title)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(MacIDEATheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let subtitle = suggestion.subtitle {
                            Text(verbatim: subtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(MacIDEATheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(index == clampedIndex ? MacIDEATheme.subtleSelection : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .macideaPointer()
            }
        }
        .padding(4)
        .background(MacIDEATheme.raised)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(MacIDEATheme.panelBorder, lineWidth: 1))
        .background(
            autocompleteKeyboardShortcuts(
                count: suggestions.count,
                onAccept: {
                    if clampedIndex < suggestions.count {
                        applyAtSuggestion(suggestions[clampedIndex])
                    }
                }
            )
        )
    }

    private func applySlashSuggestion(_ cmd: AIAgentSlashCommand) {
        feature.composerDraft = cmd.command == "/model" ? "/model " : ""
        if cmd.command != "/model" {
            feature.sendPrompt(cmd.command, attachments: feature.attachedContexts)
        }
    }

    private func applyAtSuggestion(_ suggestion: ComposerAtSuggestion) {
        switch suggestion {
        case .file(let path):
            feature.addAttachment(AIAgentContextAttachment(kind: .file(relativePath: path)))
        case .symbol(let sym):
            feature.addAttachment(AIAgentContextAttachment(kind: .symbol(
                name: sym.name,
                relativePath: sym.relativePath,
                line: sym.line,
                kind: sym.kind
            )))
        case .git(let scope):
            feature.addAttachment(model.makeGitContextAttachment(scope: scope))
        }
        if let range = trailingAtQueryRange(in: feature.composerDraft) {
            feature.composerDraft.removeSubrange(range)
        }
        symbolMentionSuggestions = []
    }

    private func autocompleteKeyboardShortcuts(count: Int, onAccept: @escaping () -> Void) -> some View {
        Group {
            Button("") {
                guard count > 0 else { return }
                selectedAutocompleteIndex = (selectedAutocompleteIndex + 1) % count
            }
            .keyboardShortcut(.downArrow, modifiers: [])
            Button("") {
                guard count > 0 else { return }
                selectedAutocompleteIndex = (selectedAutocompleteIndex - 1 + count) % count
            }
            .keyboardShortcut(.upArrow, modifiers: [])
            Button("") {
                onAccept()
            }
            .keyboardShortcut(.tab, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }

    private func trailingAtQueryRange(in text: String) -> Range<String.Index>? {
        guard let atIndex = text.lastIndex(of: "@") else { return nil }
        if atIndex > text.startIndex {
            let prev = text[text.index(before: atIndex)]
            guard prev.isWhitespace else { return nil }
        }
        let suffix = text[atIndex...]
        guard !suffix.contains(where: \.isWhitespace) else { return nil }
        return atIndex..<text.endIndex
    }
}
