import Foundation
import MacIDEAAIAgentModule
import MacIDEACoreContracts
import Testing
@testable import MacIDEA

@Suite("Phase 3b: Inline AI (⌘K), @symbol/@git chips, opt-in Ghost Text, and loopback IDE MCP server")
struct InlineAIAndMCPTests {
    @Test
    func inlineAIHelpersStripCodeFencesResolveRangesAuthHeadersEndpointsAndSSE() throws {
        #expect(
            InlineAIHelpers.extractReplacementCode(from: "```go\nreturn nil\n```") == "return nil"
        )
        #expect(
            InlineAIHelpers.extractReplacementCode(from: "let x = 1") == "let x = 1"
        )

        let source = "line1\nline2\nline3"
        // Empty selection targets the current logical line (without trailing newline).
        let emptySel = InlineAIHelpers.resolveTargetRange(in: source, selection: NSRange(location: 8, length: 0))
        #expect((source as NSString).substring(with: emptySel.range) == "line2")
        #expect(emptySel.startLine == 2)
        #expect(emptySel.endLine == 2)

        // Trailing empty line after final newline remains addressable instead of collapsing onto previous line.
        let trailingSource = "a\n"
        let eofSel = InlineAIHelpers.resolveTargetRange(in: trailingSource, selection: NSRange(location: 2, length: 0))
        #expect(eofSel.range == NSRange(location: 2, length: 0))
        #expect(eofSel.startLine == 2)
        #expect(eofSel.endLine == 2)

        // Explicit selection targets exact UTF-16 range.
        let explicitSel = InlineAIHelpers.resolveTargetRange(in: source, selection: NSRange(location: 0, length: 5))
        #expect((source as NSString).substring(with: explicitSel.range) == "line1")
        #expect(explicitSel.startLine == 1)

        // Trailing slash normalization prevents duplicating /chat/completions, /responses, /messages.
        let slashOpenAI = AIProviderProfile(
            name: "OpenAI",
            endpoint: "https://api.example.com/v1/chat/completions/",
            model: "gpt-test",
            apiProtocol: .chatCompletions,
            authentication: .apiKey
        )
        #expect(InlineAIHelpers.resolvedEndpointURL(for: slashOpenAI)?.absoluteString == "https://api.example.com/v1/chat/completions")

        // Authentication parity: .apiKey + OpenAI sends Authorization: Bearer; .apiKey + Anthropic sends x-api-key.
        let openAIReq = try InlineAIHelpers.makeDirectStreamingRequest(
            provider: slashOpenAI,
            apiKey: "sk-openai",
            systemPrompt: "sys",
            userPrompt: "usr",
            maxTokens: 64
        )
        #expect(openAIReq.headers["Authorization"] == "Bearer sk-openai")
        #expect(openAIReq.headers["x-api-key"] == nil)

        let anthropicProfile = AIProviderProfile(
            name: "Anthropic",
            endpoint: "https://api.anthropic.com/v1/messages/",
            model: "claude-test",
            apiProtocol: .anthropicMessages,
            authentication: .apiKey
        )
        #expect(InlineAIHelpers.resolvedEndpointURL(for: anthropicProfile)?.absoluteString == "https://api.anthropic.com/v1/messages")
        let anthropicReq = try InlineAIHelpers.makeDirectStreamingRequest(
            provider: anthropicProfile,
            apiKey: "sk-ant",
            systemPrompt: "sys",
            userPrompt: "usr",
            maxTokens: 64
        )
        #expect(anthropicReq.headers["x-api-key"] == "sk-ant")
        #expect(anthropicReq.headers["Authorization"] == nil)

        // SSE parsing across OpenAI Chat Completions, Responses API, and Anthropic Messages.
        let chatLine = #"data: {"choices":[{"delta":{"content":"hello "}}]}"#
        let responsesLine = #"data: {"type":"response.output_text.delta","delta":"world"}"#
        let anthropicLine = #"data: {"type":"content_block_delta","delta":{"text":"!"}}"#
        #expect(InlineAIHelpers.extractSSETextDelta(from: chatLine, protocol: .chatCompletions) == "hello ")
        #expect(InlineAIHelpers.extractSSETextDelta(from: responsesLine, protocol: .responses) == "world")
        #expect(InlineAIHelpers.extractSSETextDelta(from: anthropicLine, protocol: .anthropicMessages) == "!")
        #expect(InlineAIHelpers.extractSSETextDelta(from: "data: [DONE]", protocol: .chatCompletions) == nil)

        // Diff preview counts additions/deletions accurately.
        let diff = InlineAIHelpers.previewDiffLines(original: "a\nb\nc", proposed: "a\nB1\nB2\nc")
        #expect(diff.deletions == 1)
        #expect(diff.additions == 2)
        #expect(diff.lines.contains(where: { $0.kind == .removed && $0.text == "b" }))
        #expect(diff.lines.contains(where: { $0.kind == .added && $0.text == "B2" }))
    }

    @Test
    func ghostTextWordSplitterAdvancesCleanlyAcrossTokens() {
        let (first, rem1) = CodeTextView.splitNextGhostWord(from: "  return value + 1")
        #expect(first == "  return")
        #expect(rem1 == " value + 1")

        let (second, rem2) = CodeTextView.splitNextGhostWord(from: rem1)
        #expect(second == " value")
        #expect(rem2 == " + 1")
    }

    @Test
    func mcpServerConfigValidationAndACPSessionForwarding() throws {
        let validStdio = AIAgentMCPServerConfig(name: "git-mcp", transport: .stdio, command: "npx", arguments: ["-y", "mcp-git"])
        #expect(validStdio.isValid)

        let shellInjected = AIAgentMCPServerConfig(name: "bad", transport: .stdio, command: "npx; rm -rf /")
        #expect(!shellInjected.isValid)

        let validHTTPS = AIAgentMCPServerConfig(name: "remote", transport: .httpSSE, endpointURL: "https://mcp.example.com/sse")
        #expect(validHTTPS.isValid)

        let validLoopback = AIAgentMCPServerConfig(name: "local", transport: .httpSSE, endpointURL: "http://127.0.0.1:8787/mcp")
        #expect(validLoopback.isValid)

        let disabledServer = AIAgentMCPServerConfig(name: "off", transport: .stdio, command: "node", enabled: false)
        let insecureRemote = AIAgentMCPServerConfig(name: "unsafe", transport: .httpSSE, endpointURL: "http://mcp.example.com/sse")
        #expect(!insecureRemote.isValid)

        // ACP session/new forwards only enabled & valid MCP servers.
        let payload = try ACPJSONRPCBuilder.sessionNewRequest(
            id: 7,
            cwd: "/workspace",
            mcpServers: [validStdio, shellInjected, validHTTPS, disabledServer, insecureRemote]
        )
        let json = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let params = try #require(json["params"] as? [String: Any])
        let servers = try #require(params["mcpServers"] as? [[String: Any]])
        #expect(servers.count == 2)
        #expect(servers[0]["name"] as? String == "git-mcp")
        #expect(servers[0]["command"] as? String == "npx")
        #expect(servers[1]["name"] as? String == "remote")
        #expect(servers[1]["url"] as? String == "https://mcp.example.com/sse")
    }

    @Test
    func aiAgentSettingsCodableBackwardCompatibilityDefaultsGhostTextAndMCPOff() throws {
        let legacyJSON = Data(#"{"defaultBackend":"codexCLI","customSystemInstructions":"be concise"}"#.utf8)
        let decoded = try JSONDecoder().decode(AIAgentSettings.self, from: legacyJSON)
        #expect(decoded.defaultBackend == .codexCLI)
        #expect(decoded.inlineGhostTextEnabled == false)
        #expect(decoded.inlineGhostTextDebounceMs == 350)
        #expect(decoded.ideMCPServerEnabled == false)
        #expect(decoded.mcpServers.isEmpty)
    }

    @Test
    func symbolAndGitContextAttachmentsBuildBoundedPromptsAndWorkspaceSymbolsUseOneBasedLines() async throws {
        let host = await MainActor.run { InlineAIMockWorkspaceHost() }
        let symbolChip = AIAgentContextAttachment(
            kind: .symbol(name: "computeScore", relativePath: "src/engine.go", line: 3, kind: "symbol")
        )
        let gitChip = AIAgentContextAttachment(
            kind: .git(scope: .workingDiff, summary: "")
        )
        #expect(symbolChip.displayLabel == "@computeScore:3")
        #expect(symbolChip.iconName == "fx")
        #expect(gitChip.displayLabel == "@git:diff")
        #expect(gitChip.iconName == "arrow.triangle.branch")

        let prompt = await AIAgentPromptBuilder.buildPrompt(
            userPrompt: "Optimize this function",
            attachments: [symbolChip, gitChip],
            customInstructions: "",
            permissionMode: .supervised,
            rootPath: "/workspace",
            host: host
        )
        #expect(prompt.contains("Symbol: computeScore (symbol) at src/engine.go:3"))
        #expect(prompt.contains("func computeScore() int"))
        #expect(prompt.contains("Git context (@git:diff"))
        #expect(prompt.contains("+return 42"))

        // Verify production MacServiceContainer resolves @symbol: via workspaceOperations with 1-based line numbers.
        let workspaceRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-symbol-mention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        try Data("package demo\n\nfunc ComputeMentionTarget() int {\n\treturn 7\n}\n".utf8)
            .write(to: workspaceRoot.appendingPathComponent("demo.go"))
        defer { try? FileManager.default.removeItem(at: workspaceRoot) }

        let model = await MainActor.run { () -> AppModel in
            let store = InlineAITestStore()
            let settings = AppSettings(store: store)
            let services = MacServiceContainer(store: store, settings: settings, moduleLaunchMode: .safeMode).services
            let m = AppModel(settings: settings, services: services)
            m.openProjectDirectly(workspaceRoot.standardizedFileURL)
            return m
        }
        let mentions = await model.searchAgentSymbolMentions(query: "ComputeMentionTarget", limit: 5)
        let match = try #require(mentions.first(where: { $0.name == "ComputeMentionTarget" }))
        #expect(match.relativePath == "demo.go")
        #expect(match.line == 3) // 1-based line number (line 3 of demo.go)
        await MainActor.run { model.settings.restoreDefaults() }
    }

    @Test
    func inlineAIEditStreamsPreviewAppliesWithUndoSupportsDeletionAndGuardsStaleAndForeignSelection() async throws {
        let workspaceRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-inline-ai-\(UUID().uuidString)", isDirectory: true)
        let fileURL = workspaceRoot.appendingPathComponent("main.go")
        let scratchURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macidea-inline-scratch-\(UUID().uuidString).go")
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        try Data("package main\n\nfunc answer() int {\n\treturn 1\n}\n".utf8).write(to: fileURL)
        try Data("package main\n\nvar deadCode = 123\n".utf8).write(to: scratchURL)
        defer {
            try? FileManager.default.removeItem(at: workspaceRoot)
            try? FileManager.default.removeItem(at: scratchURL)
        }

        let transport = InlineAIMockStreamingTransport(sequences: [
            // Sequence 1: normal edit (\treturn 1 -> \treturn 42)
            [
                Data("data: {\"choices\":[{\"delta\":{\"content\":\"```go\\n\\treturn \"}}]}\n".utf8),
                Data("data: {\"choices\":[{\"delta\":{\"content\":\"42\\n```\"}}]}\n".utf8),
                Data("data: [DONE]\n".utf8)
            ],
            // Sequence 2: stale-buffer conflict check
            [
                Data("data: {\"choices\":[{\"delta\":{\"content\":\"\\treturn 99\"}}]}\n".utf8),
                Data("data: [DONE]\n".utf8)
            ],
            // Sequence 3: deletion edit on external scratch file (empty code fence deletes selection)
            [
                Data("data: {\"choices\":[{\"delta\":{\"content\":\"```\\n```\"}}]}\n".utf8),
                Data("data: [DONE]\n".utf8)
            ]
        ])

        let model = await MainActor.run { () -> AppModel in
            let store = InlineAITestStore()
            let settings = AppSettings(store: store)
            let provider = AIProviderProfile(
                name: "Test Direct",
                endpoint: "https://api.example.com/v1",
                model: "test-model",
                apiProtocol: .chatCompletions,
                authentication: .bearer,
                requiresAPIKey: false
            )
            var aiSettings = CommitMessageAISettings.default
            aiSettings.providers = [provider]
            aiSettings.activeProviderID = provider.id
            settings.commitMessageAI = aiSettings
            let base = MacServiceContainer(
                store: store,
                settings: settings,
                moduleLaunchMode: .safeMode
            ).services
            let services = AppServices(
                moduleRuntime: base.moduleRuntime,
                pluginManager: base.pluginManager,
                pluginCatalog: base.pluginCatalog,
                languageProviderCatalogSource: base.languageProviderCatalogSource,
                workspaceLanguageServerPreferences: base.workspaceLanguageServerPreferences,
                languageProviderCatalogSnapshot: base.languageProviderCatalogSnapshot,
                javaTestResultServerFactory: { fatalError("unused") },
                workspaceOperations: base.workspaceOperations,
                documentLifecycleDecider: base.documentLifecycleDecider,
                lineEditing: base.lineEditing,
                javaOperations: base.javaOperations,
                markdownRenderer: base.markdownRenderer,
                markdownImageImporter: base.markdownImageImporter,
                store: base.store,
                fileStorage: base.fileStorage,
                fileOperations: base.fileOperations,
                workspaceTextEditFileOperations: base.workspaceTextEditFileOperations,
                binaryFileViewerRegistry: base.binaryFileViewerRegistry,
                projectRuntimeService: base.projectRuntimeService,
                gitWatchContextProvider: base.gitWatchContextProvider,
                githubService: base.githubService,
                secureStore: base.secureStore,
                databaseSecureStore: base.databaseSecureStore,
                credentialResolver: base.credentialResolver,
                aiConfigurationSources: base.aiConfigurationSources,
                aiAgentWorkspaceHostBuilder: base.aiAgentWorkspaceHostBuilder,
                aiStreamingTransport: transport,
                ideMCPServer: base.ideMCPServer,
                recentProjectsStore: base.recentProjectsStore,
                workspaceSessionStore: base.workspaceSessionStore,
                directoryMarkStore: base.directoryMarkStore,
                workbenchLayoutStore: base.workbenchLayoutStore,
                workbenchBackgroundPlatform: base.workbenchBackgroundPlatform,
                directoryWatcherFactory: base.directoryWatcherFactory,
                platformUI: base.platformUI,
                shortcutDetectorFactory: base.shortcutDetectorFactory,
                commandProjectionScheduler: base.commandProjectionScheduler,
                diagnosticsExportService: base.diagnosticsExportService
            )
            let model = AppModel(settings: settings, services: services)
            model.openProjectDirectly(workspaceRoot.standardizedFileURL)
            model.openFile(fileURL)
            return model
        }

        let opened = await awaitChange(on: model, timeout: .seconds(5)) {
            model.activeDocument?.url.standardizedFileURL == fileURL.standardizedFileURL
        }
        #expect(opened)

        // Selection belonging to a different document ID must NOT leak into presentInlineAIEdit().
        await MainActor.run {
            model.editorChrome.update(selectionRange: NSRange(location: 0, length: 5), documentID: UUID())
            model.presentInlineAIEdit()
        }
        let ignoredForeignSelection = await MainActor.run {
            model.inlineAIEditFeature.target?.originalSelectionText == "package main"
        }
        #expect(ignoredForeignSelection)

        await MainActor.run {
            let doc = model.activeDocument!
            let range = (doc.text as NSString).range(of: "\treturn 1")
            model.editorChrome.update(selectionRange: range, documentID: doc.id)
            model.presentInlineAIEdit()
            model.inlineAIEditFeature.instruction = "Return 42 instead"
            model.submitInlineAIEdit()
        }

        let previewReady = await awaitChange(on: model.inlineAIEditFeature, timeout: .seconds(5)) {
            model.inlineAIEditFeature.phase == .previewReady
        }
        #expect(previewReady)

        // Apply transactionally -> updates document AND registers single-step shared Undo.
        let applied = await model.applyInlineAIEditProposal()
        #expect(applied)
        #expect(await MainActor.run { model.activeDocument?.text } == "package main\n\nfunc answer() int {\n\treturn 42\n}\n")
        #expect(await MainActor.run { model.services.workspaceTextEditUndoController.canUndo })

        // Single-step Undo restores original buffer cleanly.
        await MainActor.run {
            _ = model.services.workspaceTextEditUndoController.undo()
        }
        #expect(await MainActor.run { model.activeDocument?.text } == "package main\n\nfunc answer() int {\n\treturn 1\n}\n")

        // Stale-document freshness guard: mutating the buffer while previewing refuses to overwrite user edits.
        await MainActor.run {
            let doc = model.activeDocument!
            let range = (doc.text as NSString).range(of: "\treturn 1")
            model.editorChrome.update(selectionRange: range, documentID: doc.id)
            model.presentInlineAIEdit()
            model.inlineAIEditFeature.instruction = "Return 99"
            model.submitInlineAIEdit()
        }
        let secondPreviewReady = await awaitChange(on: model.inlineAIEditFeature, timeout: .seconds(5)) {
            model.inlineAIEditFeature.phase == .previewReady
        }
        #expect(secondPreviewReady)
        await MainActor.run {
            model.activeDocument?.text = "package main\n\n// concurrent user edit\nfunc answer() int {\n\treturn 1\n}\n"
        }
        #expect(!(await model.applyInlineAIEditProposal()))
        #expect(await MainActor.run { model.activeDocument?.text.contains("// concurrent user edit") == true })

        // External/scratch file deletion edit succeeds and registers shared Undo.
        await MainActor.run {
            model.dismissInlineAIEdit()
            model.openFile(scratchURL, displayPath: "Scratches/\(scratchURL.lastPathComponent)", allowExternal: true)
        }
        let scratchOpened = await awaitChange(on: model, timeout: .seconds(5)) {
            model.activeDocument?.url.standardizedFileURL == scratchURL.standardizedFileURL
        }
        #expect(scratchOpened)
        await MainActor.run {
            let doc = model.activeDocument!
            let range = (doc.text as NSString).range(of: "var deadCode = 123")
            model.editorChrome.update(selectionRange: range, documentID: doc.id)
            model.presentInlineAIEdit()
            model.inlineAIEditFeature.instruction = "Delete this unused variable"
            model.submitInlineAIEdit()
        }
        let deletePreviewReady = await awaitChange(on: model.inlineAIEditFeature, timeout: .seconds(5)) {
            model.inlineAIEditFeature.phase == .previewReady
        }
        #expect(deletePreviewReady)
        #expect(await model.applyInlineAIEditProposal())
        #expect(await MainActor.run { model.activeDocument?.text } == "package main\n\n\n")
        await MainActor.run {
            _ = model.services.workspaceTextEditUndoController.undo()
        }
        #expect(await MainActor.run { model.activeDocument?.text } == "package main\n\nvar deadCode = 123\n")

        // Verify disabled Ghost Text triggers ZERO network calls.
        let callsBefore = transport.requestCount
        await MainActor.run {
            if let doc = model.activeDocument {
                model.scheduleGhostTextSuggestionIfNeeded(for: doc, caretUTF16: 10)
            }
            model.settings.restoreDefaults()
        }
        #expect(transport.requestCount == callsBefore)
    }

    @Test
    func loopbackIDEMCPServerEnforcesBearerNonceNotificationsLazyReadAndCleanLifecycle() async throws {
        let snapshot = IDEMCPWorkspaceSnapshot(
            workspacePath: "/tmp/demo-workspace",
            activeRelativePath: "src/main.rs",
            cursorLine: 12,
            cursorColumn: 4,
            gitBranch: "main",
            gitChangedFiles: ["src/main.rs"],
            openDocuments: [
                IDEMCPOpenDocumentSnapshot(
                    relativePath: "src/main.rs",
                    isDirty: true,
                    lineCount: 25,
                    isActive: true
                )
            ],
            diagnostics: [
                IDEMCPDiagnosticSnapshot(
                    relativePath: "src/main.rs",
                    line: 12,
                    severity: "warning",
                    message: "unused variable"
                )
            ]
        )
        let bufferText = "fn main() {\n    println!(\"hello\");\n}\n"

        // 1. Direct JSON-RPC dispatcher: initialize, notifications/initialized -> nil, lazy read_open_buffer, traversal guard.
        let initReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#.utf8)
        let initData = try #require(MacIDEMCPServer.handleJSONRPC(initReq, snapshot: snapshot))
        let initResp = try #require(JSONSerialization.jsonObject(with: initData) as? [String: Any])
        let initResult = try #require(initResp["result"] as? [String: Any])
        #expect((initResult["serverInfo"] as? [String: Any])?["name"] as? String == "macidea-ide-mcp")

        let notifReq = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        #expect(MacIDEMCPServer.handleJSONRPC(notifReq, snapshot: snapshot) == nil)

        let readReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ide_read_open_buffer","arguments":{"relative_path":"src/main.rs"}}}"#.utf8)
        let readData = try #require(MacIDEMCPServer.handleJSONRPC(readReq, snapshot: snapshot) { rel, _ in
            rel == "src/main.rs" ? bufferText : nil
        })
        let readResp = try #require(JSONSerialization.jsonObject(with: readData) as? [String: Any])
        let contentArr = try #require((readResp["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect((contentArr.first?["text"] as? String)?.contains("println!") == true)

        let traversalReq = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ide_read_open_buffer","arguments":{"relative_path":"../etc/passwd"}}}"#.utf8)
        let traversalData = try #require(MacIDEMCPServer.handleJSONRPC(traversalReq, snapshot: snapshot))
        let traversalResp = try #require(JSONSerialization.jsonObject(with: traversalData) as? [String: Any])
        #expect((traversalResp["result"] as? [String: Any])?["isError"] as? Bool == true)

        // 2. Real loopback TCP listener with deterministic awaited teardown on all exit paths.
        let server = await MainActor.run { MacIDEMCPServer() }
        do {
            let endpoint = try await server.start(
                snapshotProvider: { snapshot },
                bufferReader: { rel, _ in rel == "src/main.rs" ? bufferText : nil }
            )
            #expect(endpoint.port > 0)
            #expect(endpoint.bearerToken.count == 64)

            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.timeoutIntervalForRequest = 5
            let session = URLSession(configuration: sessionConfig)
            defer { session.invalidateAndCancel() }

            let url = try #require(URL(string: endpoint.urlString))

            // Unauthorized request (wrong token) -> 401.
            var badReq = URLRequest(url: url)
            badReq.httpMethod = "POST"
            badReq.setValue("Bearer deadbeef", forHTTPHeaderField: "Authorization")
            badReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            badReq.httpBody = Data(#"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#.utf8)
            let (_, badHTTP) = try await session.data(for: badReq)
            #expect((badHTTP as? HTTPURLResponse)?.statusCode == 401)

            // Notification (notifications/initialized) -> HTTP 202 with empty body.
            var notifHTTPReq = URLRequest(url: url)
            notifHTTPReq.httpMethod = "POST"
            notifHTTPReq.setValue("Bearer \(endpoint.bearerToken)", forHTTPHeaderField: "Authorization")
            notifHTTPReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            notifHTTPReq.httpBody = notifReq
            let (notifBody, notifHTTP) = try await session.data(for: notifHTTPReq)
            #expect((notifHTTP as? HTTPURLResponse)?.statusCode == 202)
            #expect(notifBody.isEmpty)

            // Authorized request (exact 256-bit nonce) -> 200 with 5 tools.
            var okReq = URLRequest(url: url)
            okReq.httpMethod = "POST"
            okReq.setValue("Bearer \(endpoint.bearerToken)", forHTTPHeaderField: "Authorization")
            okReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            okReq.httpBody = Data(#"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#.utf8)
            let (okData, okHTTP) = try await session.data(for: okReq)
            #expect((okHTTP as? HTTPURLResponse)?.statusCode == 200)
            let okJSON = try #require(JSONSerialization.jsonObject(with: okData) as? [String: Any])
            let tools = try #require((okJSON["result"] as? [String: Any])?["tools"] as? [[String: Any]])
            #expect(tools.count == 5)
        } catch {
            await MainActor.run { server.stop() }
            throw error
        }
        await MainActor.run { server.stop() }
        let stillRunning = await MainActor.run { server.isRunning }
        #expect(!stillRunning)

        // 3. Verify AppModel synchronizes persisted ideMCPServerEnabled and stops listener on restoreDefaults().
        let store = InlineAITestStore()
        let persistedModel = await MainActor.run { () -> AppModel in
            let s = AppSettings(store: store)
            s.aiAgent.ideMCPServerEnabled = true
            let services = MacServiceContainer(store: store, settings: s, moduleLaunchMode: .safeMode).services
            return AppModel(settings: s, services: services)
        }
        let startedFromPersisted = await awaitChange(on: persistedModel, timeout: .seconds(5)) {
            persistedModel.ideMCPServerEndpoint != nil
        }
        #expect(startedFromPersisted)
        await MainActor.run { persistedModel.settings.restoreDefaults() }
        let stoppedOnRestore = await awaitChange(on: persistedModel, timeout: .seconds(5)) {
            persistedModel.ideMCPServerEndpoint == nil
        }
        #expect(stoppedOnRestore)
    }
}

private final class InlineAITestStore: KeyValueStore, @unchecked Sendable {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

private final class InlineAIMockStreamingTransport: AIHTTPStreamingTransport, @unchecked Sendable {
    private let sequences: [[Data]]
    private let lock = NSLock()
    private var _requestCount = 0

    var requestCount: Int {
        lock.withLock { _requestCount }
    }

    init(sequences: [[Data]]) {
        self.sequences = sequences
    }

    func stream(_ request: AIHTTPRequest) async throws -> AsyncThrowingStream<Data, Error> {
        let chunks: [Data] = lock.withLock {
            let idx = min(_requestCount, max(0, sequences.count - 1))
            _requestCount += 1
            return sequences.isEmpty ? [] : sequences[idx]
        }
        return AsyncThrowingStream { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
    }
}

@MainActor
private final class InlineAIMockWorkspaceHost: AIAgentWorkspaceHost {
    var workspacePath: String? = "/workspace"
    var agentSettings: AIAgentSettings = .default
    var commitMessageAISettings: CommitMessageAISettings = .default

    func projectRelativeFiles(in rootPath: String) -> [String] { ["src/engine.go"] }
    func readFile(relativePath: String, rootPath: String) async throws -> String {
        "package engine\n\nfunc computeScore() int {\n\treturn 42\n}\n"
    }
    func writeFile(relativePath: String, content: String, expectedSourceText: String?, rootPath: String) async throws {}
    func deleteFile(relativePath: String, rootPath: String) async throws {}
    func fileExists(relativePath: String, rootPath: String) -> Bool { true }
    func searchFiles(query: String, rootPath: String, maxResults: Int) async -> [String] { [] }
    func runShellCommand(_ command: String, rootPath: String) async -> (exitCode: Int32, output: String) { (0, "") }
    func workingTreeDiff(in rootPath: String) async -> AIAgentWorkingTreeDiff {
        AIAgentWorkingTreeDiff(
            rootPath: rootPath,
            branchName: "main",
            files: [AIAgentFileChangeSummary(path: "src/engine.go", kind: .modified, additions: 1, deletions: 1)],
            unifiedPatch: "@@ -3 +3 @@\n-return 1\n+return 42"
        )
    }
    func createIsolatedWorktree(branchName: String, from workspaceRoot: String) async throws -> AIAgentWorktreeInfo {
        AIAgentWorktreeInfo(path: workspaceRoot, branchName: branchName)
    }
    func removeIsolatedWorktree(path: String, from workspaceRoot: String) async throws {}
    func commitChanges(message: String, in rootPath: String) async throws -> String { "" }
    func pushCurrentBranch(in rootPath: String) async throws -> String { "" }
    func openFile(relativePath: String, rootPath: String) {}
    func openDiff(relativePath: String, rootPath: String) {}
    func refreshWorkspaceAndGit() async {}
    func notify(_ message: String) {}
}
