import Combine
import Foundation
import MacIDEACoreContracts
import MacIDEASearchModule

struct AIAgentSymbolMentionSuggestion: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let relativePath: String
    let line: Int
    let kind: String
}

@MainActor
extension AppModel {
    // MARK: - ⌘K Inline Streaming Edit

    func presentInlineAIEdit() {
        guard let document = activeDocument else {
            showNotification("Open an editable file to use Inline AI Edit (⌘K).")
            return
        }
        guard !document.isReadOnly, !document.documentTier.isVirtualized else {
            showNotification("Inline AI Edit is unavailable for read-only or virtualized files.")
            return
        }

        let fullText = document.text
        let ns = fullText as NSString
        let activeSelection: NSRange
        if editorChrome.selectionDocumentID == document.id,
           let recorded = editorChrome.selectionRange,
           recorded.location >= 0,
           recorded.location + recorded.length <= ns.length {
            activeSelection = recorded
        } else if let caret = editorChrome.caret,
                  caret.url.standardizedFileURL == document.url.standardizedFileURL {
            let lineOffset = Self.utf16Offset(line: caret.line, utf16Column: caret.utf16Column, in: ns)
            activeSelection = NSRange(location: lineOffset, length: 0)
        } else {
            activeSelection = NSRange(location: 0, length: 0)
        }

        let resolved = InlineAIHelpers.resolveTargetRange(in: fullText, selection: activeSelection)
        let selectionText = ns.substring(with: resolved.range)
        let relativePath: String
        if let workspaceURL,
           let rel = workspaceRelativePath(for: document.url, root: workspaceURL) {
            relativePath = rel
        } else {
            relativePath = document.displayPath ?? document.url.lastPathComponent
        }
        let languageHint = document.url.pathExtension.isEmpty ? "text" : document.url.pathExtension.lowercased()

        let target = InlineAIEditTarget(
            documentID: document.id,
            documentURL: document.url.standardizedFileURL,
            relativePath: relativePath,
            languageHint: languageHint,
            originalFullText: fullText,
            targetUTF16Range: resolved.range,
            originalSelectionText: selectionText,
            startLineOneBased: resolved.startLine,
            endLineOneBased: resolved.endLine
        )
        inlineAIEditFeature.clearGhostText()
        inlineAIEditFeature.present(for: target)
    }

    func dismissInlineAIEdit() {
        inlineAIEditFeature.dismiss()
    }

    func submitInlineAIEdit() {
        inlineAIEditFeature.startInlineEditStream(
            aiSettings: settings.commitMessageAI,
            streamingTransport: services.aiStreamingTransport,
            credentialResolver: services.credentialResolver
        )
    }

    /// Applies the proposed `⌘K` inline edit transactionally through `WorkspaceTextEditUndoController`
    /// for BOTH workspace files and external/standalone/scratch documents so `⌘Z` cleanly undoes
    /// the entire edit in a single atomic step with document freshness protection.
    @discardableResult
    func applyInlineAIEditProposal() async -> Bool {
        guard let target = inlineAIEditFeature.target else { return false }
        let proposed = inlineAIEditFeature.proposedReplacement
        guard !proposed.isEmpty || !target.originalSelectionText.isEmpty else {
            inlineAIEditFeature.phase = .error(InlineAIEditError.emptyProposal.localizedDescription)
            return false
        }
        guard let document = openDocuments.first(where: { $0.id == target.documentID }) else {
            inlineAIEditFeature.phase = .error(InlineAIEditError.staleDocument.localizedDescription)
            return false
        }
        guard document.text == target.originalFullText else {
            inlineAIEditFeature.phase = .error(InlineAIEditError.staleDocument.localizedDescription)
            return false
        }
        guard let nextFullText = InlineAIHelpers.applyingReplacement(
            proposed,
            to: target.originalFullText,
            utf16Range: target.targetUTF16Range
        ) else {
            inlineAIEditFeature.phase = .error(InlineAIEditError.staleDocument.localizedDescription)
            return false
        }

        let effectiveRootURL: URL
        let editPath: String
        if let workspaceURL,
           let relativePath = workspaceRelativePath(for: document.url, root: workspaceURL) {
            effectiveRootURL = workspaceURL.standardizedFileURL
            editPath = relativePath
        } else {
            effectiveRootURL = document.url.standardizedFileURL.deletingLastPathComponent()
            editPath = document.url.standardizedFileURL.lastPathComponent
        }

        let edit = WorkspaceTextEdit(
            path: editPath,
            sourceText: target.originalFullText,
            replacementText: nextFullText,
            sourceIdentity: ""
        )
        let expectedBuffers: [URL: WorkspaceTextEditBufferSnapshot] = [
            document.url.standardizedFileURL: WorkspaceTextEditBufferSnapshot(document)
        ]
        let result = services.workspaceTextEditUndoController.applyOpenDocumentEdits(
            [edit],
            at: effectiveRootURL,
            expectedBuffers: expectedBuffers
        )
        guard result.state == .applied else {
            inlineAIEditFeature.phase = .error(InlineAIEditError.staleDocument.localizedDescription)
            return false
        }
        inlineAIEditFeature.dismiss()
        return true
    }

    // MARK: - Opt-In Non-Blocking Ghost Text

    func scheduleGhostTextSuggestionIfNeeded(for document: EditorDocument, caretUTF16: Int) {
        guard settings.aiAgent.inlineGhostTextEnabled,
              !document.isReadOnly,
              !document.documentTier.isVirtualized,
              !inlineAIEditFeature.isPresented else {
            inlineAIEditFeature.clearGhostText()
            return
        }
        let docID = document.id
        let capturedRevision = document.bufferRevision
        let relativePath: String
        if let workspaceURL,
           let rel = workspaceRelativePath(for: document.url, root: workspaceURL) {
            relativePath = rel
        } else {
            relativePath = document.url.lastPathComponent
        }
        let languageHint = document.url.pathExtension.isEmpty ? "text" : document.url.pathExtension.lowercased()

        inlineAIEditFeature.scheduleGhostTextIfEnabled(
            enabled: settings.aiAgent.inlineGhostTextEnabled,
            debounceMs: settings.aiAgent.inlineGhostTextDebounceMs,
            documentID: docID,
            relativePath: relativePath,
            languageHint: languageHint,
            fullText: document.text,
            caretUTF16: caretUTF16,
            aiSettings: settings.commitMessageAI,
            streamingTransport: services.aiStreamingTransport,
            credentialResolver: services.credentialResolver,
            isStillFresh: { [weak self] in
                guard let self,
                      self.settings.aiAgent.inlineGhostTextEnabled,
                      !self.inlineAIEditFeature.isPresented,
                      let current = self.activeDocument,
                      current.id == docID,
                      current.bufferRevision == capturedRevision else {
                    return false
                }
                if self.editorChrome.selectionDocumentID == docID,
                   let range = self.editorChrome.selectionRange {
                    return range.length == 0 && range.location == caretUTF16
                }
                return true
            }
        )
    }

    // MARK: - @symbol / @git Context Chip Resolution

    /// Searches indexed workspace symbols off the main actor via Rust Core (`workspaceOperations`)
    /// for `@symbol:` composer chips, converting 0-based `IndexedSymbol.line` to 1-based user lines.
    func searchAgentSymbolMentions(query: String, limit: Int = 8) async -> [AIAgentSymbolMentionSuggestion] {
        guard let workspaceURL,
              let searchOps = services.workspaceOperations as? any SearchOperations else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rules = settings.fileVisibilityRules.searchRules
        let rootURL = workspaceURL.standardizedFileURL
        guard let results: SearchEverywhereResults = await Task.detached(priority: .userInitiated, operation: {
            searchOps.searchEverywhere(
                at: rootURL,
                query: trimmed,
                options: .default,
                visibilityRules: rules,
                includeContent: false
            )
        }).value else { return [] }

        let combined = results.classMatches + results.symbolMatches
        var seen = Set<String>()
        var suggestions: [AIAgentSymbolMentionSuggestion] = []
        for match in combined {
            let name = match.symbolName ?? match.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            guard let rel = workspaceRelativePath(for: match.url, root: rootURL) else { continue }
            // Rust Core `IndexedSymbol.line` is already 1-based; clamp to >= 1 defensively.
            let line = max(1, match.line ?? 1)
            let dedupeKey = "\(name)|\(rel)|\(line)"
            guard seen.insert(dedupeKey).inserted else { continue }
            let kind = match.kind == .type ? "type" : "symbol"
            suggestions.append(AIAgentSymbolMentionSuggestion(
                id: dedupeKey,
                name: name,
                relativePath: rel,
                line: line,
                kind: kind
            ))
            if suggestions.count >= limit { break }
        }
        return suggestions
    }

    /// Builds a bounded `@git:` context attachment from the active workspace Git state.
    func makeGitContextAttachment(scope: AIAgentGitContextScope) -> AIAgentContextAttachment {
        let branch = currentBranch
        let changes = gitChanges
        let summary: String
        switch scope {
        case .currentBranch:
            let lines = changes.prefix(30).map { "[\($0.kind.rawValue)] \($0.path)\($0.isStaged ? " (staged)" : "")" }
            summary = "Branch: \(branch)\nModified files (\(changes.count)):\n" + lines.joined(separator: "\n")
        case .stagedDiff:
            let staged = changes.filter(\.isStaged)
            // Leave empty when staged files exist so `AIAgentPromptBuilder` pulls the actual unified patch
            // via `host.workingTreeDiff(in:)` instead of only passing filenames.
            summary = staged.isEmpty ? "Branch: \(branch)\nNo staged changes." : ""
        case .recentCommits:
            let commits = gitFeatureIfActive?.gitCommits.prefix(10) ?? []
            if commits.isEmpty {
                summary = "Branch: \(branch)\n(Open Git Log to load recent commit history)"
            } else {
                summary = commits.map { "\($0.shortHash) \($0.subject) — \($0.authorName)" }.joined(separator: "\n")
            }
        case .workingDiff:
            // Empty summary tells AIAgentPromptBuilder to fetch fresh unified diff via host.workingTreeDiff.
            summary = ""
        }
        return AIAgentContextAttachment(kind: .git(scope: scope, summary: summary))
    }

    // MARK: - Loopback IDE MCP Server Lifecycle

    func makeIDEMCPServerSettingObservation() -> AnyCancellable {
        settings.$aiAgent
            .map(\.ideMCPServerEnabled)
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.syncIDEMCPServerState()
                }
            }
    }

    func resetInlineAIForProjectOpen() {
        inlineAIEditFeature.dismiss()
        inlineAIEditFeature.clearGhostText()
        if settings.aiAgent.ideMCPServerEnabled {
            Task { @MainActor [weak self] in
                await self?.syncIDEMCPServerState()
            }
        }
    }

    func teardownInlineAIForSessionShutdown() {
        inlineAIEditFeature.dismiss()
        inlineAIEditFeature.clearGhostText()
        stopIDEMCPServer()
    }

    var ideMCPServerEndpoint: IDEMCPServerEndpoint? {
        services.ideMCPServer?.endpoint
    }

    func syncIDEMCPServerState() async {
        guard let server = services.ideMCPServer else { return }
        if settings.aiAgent.ideMCPServerEnabled {
            if !server.isRunning {
                do {
                    _ = try await server.start(
                        snapshotProvider: { [weak self] in
                            self?.makeIDEMCPWorkspaceSnapshot() ?? IDEMCPWorkspaceSnapshot()
                        },
                        bufferReader: { [weak self] relativePath, maxBytes in
                            self?.readOpenDocumentBufferForMCP(relativePath: relativePath, maxBytes: maxBytes)
                        }
                    )
                    scheduleObjectWillChangeRelay()
                } catch {
                    showNotification("Failed to start IDE MCP server: \(error.localizedDescription)")
                }
            }
        } else if server.isRunning {
            server.stop()
            scheduleObjectWillChangeRelay()
        }
    }

    func stopIDEMCPServer() {
        services.ideMCPServer?.stop()
    }

    /// Lightweight metadata-only snapshot for MCP requests — never copies or scans full open-document
    /// text on `tools/list`, `ide_workspace_info`, or `ide_open_documents`.
    func makeIDEMCPWorkspaceSnapshot() -> IDEMCPWorkspaceSnapshot {
        let rootURL = workspaceURL?.standardizedFileURL
        let activeRel: String? = {
            guard let doc = activeDocument else { return nil }
            if let rootURL, let rel = workspaceRelativePath(for: doc.url, root: rootURL) {
                return rel
            }
            return doc.url.lastPathComponent
        }()

        let docs: [IDEMCPOpenDocumentSnapshot] = openDocuments.prefix(64).map { doc in
            let rel: String
            if let rootURL, let r = workspaceRelativePath(for: doc.url, root: rootURL) {
                rel = r
            } else {
                rel = doc.url.lastPathComponent
            }
            let lineCount: Int
            if case let .virtualized(_, _, virtualLines) = doc.documentTier {
                lineCount = virtualLines
            } else if case let .fastNative(_, fastLines, _) = doc.documentTier {
                lineCount = fastLines
            } else {
                // Fast bounded newline scan over UTF-8 bytes without splitting into substrings.
                lineCount = Self.fastLineCount(in: doc.text, byteCap: 256 * 1024)
            }
            return IDEMCPOpenDocumentSnapshot(
                relativePath: rel,
                isDirty: doc.isDirty,
                lineCount: lineCount,
                isActive: doc.id == activeDocument?.id
            )
        }

        var diagSnapshots: [IDEMCPDiagnosticSnapshot] = []
        for (url, list) in editorDiagnosticsStore.diagnosticsByURL {
            let rel: String
            if let rootURL, let r = workspaceRelativePath(for: url, root: rootURL) {
                rel = r
            } else {
                rel = url.lastPathComponent
            }
            for diag in list {
                diagSnapshots.append(IDEMCPDiagnosticSnapshot(
                    relativePath: rel,
                    line: diag.line + 1,
                    severity: diag.severity.title.lowercased(),
                    message: diag.message
                ))
                if diagSnapshots.count >= 100 { break }
            }
            if diagSnapshots.count >= 100 { break }
        }

        return IDEMCPWorkspaceSnapshot(
            workspacePath: rootURL?.path,
            activeRelativePath: activeRel,
            cursorLine: editorChrome.caret.map { $0.line + 1 },
            cursorColumn: editorChrome.caret.map { $0.utf16Column + 1 },
            gitBranch: gitFeatureIfActive?.currentBranch,
            gitChangedFiles: Array(gitChanges.prefix(200).map(\.path)),
            openDocuments: docs,
            diagnostics: diagSnapshots
        )
    }

    /// Reads at most `maxBytes` UTF-8 bytes from a single open non-virtualized buffer on demand.
    func readOpenDocumentBufferForMCP(relativePath: String, maxBytes: Int) -> String? {
        let rootURL = workspaceURL?.standardizedFileURL
        guard let doc = openDocuments.first(where: { candidate in
            let rel = rootURL.flatMap { workspaceRelativePath(for: candidate.url, root: $0) }
                ?? candidate.url.lastPathComponent
            return rel == relativePath
        }) else { return nil }
        guard !doc.documentTier.isVirtualized else { return nil }
        let utf8 = doc.text.utf8
        if utf8.count <= maxBytes {
            return doc.text
        }
        // Walk back to a valid UTF-8 scalar boundary without copying the entire buffer first.
        var endIndex = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while endIndex > utf8.startIndex && (utf8[endIndex] & 0xC0) == 0x80 {
            endIndex = utf8.index(before: endIndex)
        }
        let prefixString = String(decoding: utf8[..<endIndex], as: UTF8.self)
        return prefixString + "\n... [truncated]"
    }

    private static func fastLineCount(in text: String, byteCap: Int) -> Int {
        var count = 1
        var scanned = 0
        for byte in text.utf8 {
            if byte == 0x0A { count += 1 }
            scanned += 1
            if scanned >= byteCap { break }
        }
        return count
    }

    private static func utf16Offset(line: Int, utf16Column: Int, in text: NSString) -> Int {
        var offset = 0
        var currentLine = 0
        while currentLine < line, offset < text.length {
            let range = text.lineRange(for: NSRange(location: offset, length: 0))
            offset = NSMaxRange(range)
            currentLine += 1
        }
        return min(text.length, offset + max(0, utf16Column))
    }
}
