import Combine
import Foundation
import MacIDEACoreContracts

/// Compact preview diff line for the floating `⌘K` inline AI edit bar.
struct InlineAIDiffLine: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case context
        case removed
        case added
    }

    let id: Int
    let kind: Kind
    let text: String
}

/// Captures the exact buffer snapshot and UTF-16 range targeted by a `⌘K` inline edit.
struct InlineAIEditTarget: Equatable, Sendable {
    let documentID: UUID
    let documentURL: URL
    let relativePath: String
    let languageHint: String
    let originalFullText: String
    let targetUTF16Range: NSRange
    let originalSelectionText: String
    let startLineOneBased: Int
    let endLineOneBased: Int
}

/// Active state of the floating `⌘K` inline streaming edit session.
enum InlineAIEditPhase: Equatable, Sendable {
    case idle
    case streaming
    case previewReady
    case error(String)
}

/// Pure, deterministic prompt builder, SSE response extractor, and preview differ for
/// `⌘K` inline streaming edits and opt-in Ghost Text inline completions.
enum InlineAIHelpers {
    /// Extracts clean replacement code from a model response that may be wrapped in
    /// Markdown fenced code blocks (` ```lang ... ``` `).
    static func extractReplacementCode(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return raw }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let firstFence = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) else {
            return raw
        }
        let remainder = lines[(firstFence + 1)...]
        if let lastFence = remainder.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) {
            return remainder[..<lastFence].joined(separator: "\n")
        }
        return remainder.joined(separator: "\n")
    }

    /// Computes the replacement full document text given a UTF-16 range and proposed replacement.
    static func applyingReplacement(
        _ replacement: String,
        to originalFullText: String,
        utf16Range: NSRange
    ) -> String? {
        let ns = originalFullText as NSString
        guard utf16Range.location >= 0,
              utf16Range.length >= 0,
              utf16Range.location + utf16Range.length <= ns.length else {
            return nil
        }
        return ns.replacingCharacters(in: utf16Range, with: replacement)
    }

    /// Resolves the target UTF-16 range for `⌘K`:
    /// - If the user has a non-empty selection, targets that exact selection.
    /// - Otherwise targets the logical line containing the caret.
    static func resolveTargetRange(in fullText: String, selection: NSRange) -> (range: NSRange, startLine: Int, endLine: Int) {
        let ns = fullText as NSString
        let safeLoc = min(max(0, selection.location), ns.length)
        let safeLen = min(max(0, selection.length), ns.length - safeLoc)
        let clamped = NSRange(location: safeLoc, length: safeLen)

        let target: NSRange
        if clamped.length > 0 {
            target = clamped
        } else if ns.length == 0 {
            target = NSRange(location: 0, length: 0)
        } else if clamped.location == ns.length, ns.character(at: ns.length - 1) == 0x0A {
            // Caret sits on the trailing empty line after a final newline: target that empty line.
            target = NSRange(location: ns.length, length: 0)
        } else {
            let probeLoc = min(clamped.location, max(0, ns.length - 1))
            var lineRange = ns.lineRange(for: NSRange(location: probeLoc, length: 0))
            // Keep trailing newline out of the replaced range so replacing a line preserves file newline structure.
            if lineRange.length > 0, ns.character(at: NSMaxRange(lineRange) - 1) == 0x0A {
                lineRange.length -= 1
                if lineRange.length > 0, ns.character(at: NSMaxRange(lineRange) - 1) == 0x0D {
                    lineRange.length -= 1
                }
            }
            target = lineRange
        }

        let startLine = countNewlines(in: ns, upTo: target.location) + 1
        let endProbe = target.length > 0 ? max(target.location, NSMaxRange(target) - 1) : target.location
        let endLine = countNewlines(in: ns, upTo: endProbe) + 1
        return (target, startLine, endLine)
    }

    private static func countNewlines(in ns: NSString, upTo utf16Offset: Int) -> Int {
        let limit = min(max(0, utf16Offset), ns.length)
        var count = 0
        for idx in 0..<limit where ns.character(at: idx) == 0x0A {
            count += 1
        }
        return count
    }

    /// Produces a compact bounded line-level diff preview between original and proposed snippets.
    static func previewDiffLines(original: String, proposed: String, maxLines: Int = 80) -> (lines: [InlineAIDiffLine], additions: Int, deletions: Int) {
        let oldLines = original.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = proposed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        // Trim shared prefix and suffix for crisp compact inline preview.
        var prefix = 0
        while prefix < oldLines.count, prefix < newLines.count, oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var oldEnd = oldLines.count
        var newEnd = newLines.count
        while oldEnd > prefix, newEnd > prefix, oldLines[oldEnd - 1] == newLines[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }

        var output: [InlineAIDiffLine] = []
        var nextID = 0
        if prefix > 0 {
            let contextStart = max(0, prefix - 1)
            for idx in contextStart..<prefix {
                output.append(InlineAIDiffLine(id: nextID, kind: .context, text: oldLines[idx]))
                nextID += 1
            }
        }
        let deletions = oldEnd - prefix
        for idx in prefix..<oldEnd where output.count < maxLines {
            output.append(InlineAIDiffLine(id: nextID, kind: .removed, text: oldLines[idx]))
            nextID += 1
        }
        let additions = newEnd - prefix
        for idx in prefix..<newEnd where output.count < maxLines {
            output.append(InlineAIDiffLine(id: nextID, kind: .added, text: newLines[idx]))
            nextID += 1
        }
        if oldEnd < oldLines.count, output.count < maxLines {
            output.append(InlineAIDiffLine(id: nextID, kind: .context, text: oldLines[oldEnd]))
        }
        return (output, additions, deletions)
    }

    /// Builds a direct-API streaming HTTP request for inline edit or ghost text completion.
    static func makeDirectStreamingRequest(
        provider: AIProviderProfile,
        apiKey: String?,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int,
        temperature: Double? = nil
    ) throws -> AIHTTPRequest {
        guard let url = resolvedEndpointURL(for: provider) else {
            throw InlineAIEditError.invalidEndpoint(provider.endpoint)
        }
        var headers: [String: String] = [
            "Accept": "text/event-stream",
            "Content-Type": "application/json"
        ]
        if let apiKey, !apiKey.isEmpty {
            switch provider.authentication {
            case .bearer:
                headers["Authorization"] = "Bearer \(apiKey)"
            case .apiKey:
                if provider.apiProtocol == .anthropicMessages {
                    headers["x-api-key"] = apiKey
                } else {
                    headers["Authorization"] = "Bearer \(apiKey)"
                }
            }
        }
        var payload: [String: Any]
        switch provider.apiProtocol {
        case .chatCompletions:
            payload = [
                "model": provider.model,
                "stream": true,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPrompt]
                ]
            ]
            if let temperature { payload["temperature"] = temperature }
        case .responses:
            payload = [
                "model": provider.model,
                "stream": true,
                "max_output_tokens": maxTokens,
                "instructions": systemPrompt,
                "input": userPrompt
            ]
        case .anthropicMessages:
            headers["anthropic-version"] = "2023-06-01"
            payload = [
                "model": provider.model,
                "stream": true,
                "max_tokens": maxTokens,
                "system": systemPrompt,
                "messages": [
                    ["role": "user", "content": userPrompt]
                ]
            ]
            if let temperature { payload["temperature"] = temperature }
        }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [])
        return AIHTTPRequest(
            url: url,
            headers: headers,
            body: body,
            timeout: 45,
            allowsInsecureHTTP: provider.allowsInsecureHTTP
        )
    }

    static func resolvedEndpointURL(for provider: AIProviderProfile) -> URL? {
        let trimmed = provider.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URL(string: trimmed),
              let scheme = base.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && provider.allowsInsecureHTTP) else {
            return nil
        }
        var normalizedPath = base.path
        while normalizedPath.count > 1 && normalizedPath.hasSuffix("/") {
            normalizedPath.removeLast()
        }
        let lowerPath = normalizedPath.lowercased()
        let requiredSuffix: String = switch provider.apiProtocol {
        case .chatCompletions: "/chat/completions"
        case .responses: "/responses"
        case .anthropicMessages: "/messages"
        }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        if lowerPath.hasSuffix(requiredSuffix) {
            components?.path = normalizedPath
            return components?.url ?? base
        }
        let prefixPath = normalizedPath == "/" ? "" : normalizedPath
        components?.path = prefixPath + requiredSuffix
        return components?.url ?? base.appendingPathComponent(String(requiredSuffix.dropFirst()))
    }

    /// Parses a single SSE `data:` line into incremental text delta across OpenAI Chat/Responses & Anthropic Messages.
    static func extractSSETextDelta(from line: String, protocol apiProtocol: CommitMessageAPIProtocol) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payloadString = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payloadString.isEmpty || payloadString == "[DONE]" { return nil }
        guard let data = payloadString.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        switch apiProtocol {
        case .chatCompletions:
            if let choices = json["choices"] as? [[String: Any]],
               let first = choices.first,
               let delta = first["delta"] as? [String: Any],
               let content = delta["content"] as? String {
                return content
            }
            return nil
        case .responses:
            if (json["type"] as? String) == "response.output_text.delta",
               let delta = json["delta"] as? String {
                return delta
            }
            return nil
        case .anthropicMessages:
            if (json["type"] as? String) == "content_block_delta",
               let delta = json["delta"] as? [String: Any],
               let text = delta["text"] as? String {
                return text
            }
            return nil
        }
    }

    /// Builds prefix/suffix context prompts for `⌘K` inline editing.
    static func makeInlineEditPrompts(
        target: InlineAIEditTarget,
        instruction: String
    ) -> (system: String, user: String) {
        let ns = target.originalFullText as NSString
        let beforeStart = max(0, target.targetUTF16Range.location - 2_000)
        let beforeSnippet = ns.substring(with: NSRange(location: beforeStart, length: target.targetUTF16Range.location - beforeStart))
        let afterStart = NSMaxRange(target.targetUTF16Range)
        let afterLen = min(2_000, max(0, ns.length - afterStart))
        let afterSnippet = ns.substring(with: NSRange(location: afterStart, length: afterLen))

        let system = """
        You are an expert inline code editor inside MacIDEA.
        Return ONLY the exact replacement code for the <selected_code> section.
        Do not include explanations, prose, or markdown code fences. Preserve surrounding indentation and conventions.
        """
        let user = """
        File: \(target.relativePath) (language: \(target.languageHint), lines \(target.startLineOneBased)-\(target.endLineOneBased))
        Instruction: \(instruction)

        <prefix_context>
        \(beforeSnippet)
        </prefix_context>

        <selected_code>
        \(target.originalSelectionText)
        </selected_code>

        <suffix_context>
        \(afterSnippet)
        </suffix_context>
        """
        return (system, user)
    }

    /// Builds concise prefix/suffix prompts for opt-in Ghost Text completion.
    static func makeGhostTextPrompts(
        relativePath: String,
        languageHint: String,
        fullText: String,
        utf16Caret: Int
    ) -> (system: String, user: String) {
        let ns = fullText as NSString
        let safeCaret = min(max(0, utf16Caret), ns.length)
        let prefixStart = max(0, safeCaret - 1_500)
        let prefix = ns.substring(with: NSRange(location: prefixStart, length: safeCaret - prefixStart))
        let suffixLen = min(500, max(0, ns.length - safeCaret))
        let suffix = ns.substring(with: NSRange(location: safeCaret, length: suffixLen))

        let system = """
        You are an inline code completion engine. Complete ONLY the text that immediately follows <CURSOR>.
        Return raw code continuation only (1 to 3 lines max). No markdown fences, no commentary, do not repeat prefix.
        """
        let user = """
        File: \(relativePath) (\(languageHint))
        \(prefix)<CURSOR>\(suffix)
        """
        return (system, user)
    }
}

enum InlineAIEditError: LocalizedError, Sendable {
    case noProviderConfigured
    case missingAPIKey(String)
    case invalidEndpoint(String)
    case streamingUnavailable
    case emptyProposal
    case staleDocument

    var errorDescription: String? {
        switch self {
        case .noProviderConfigured:
            "Configure an AI API provider in Settings → AI & Agent to use Inline Edit (⌘K)."
        case .missingAPIKey(let name):
            "No API key is configured for provider '\(name)'."
        case .invalidEndpoint(let endpoint):
            "Invalid AI endpoint URL: \(endpoint)"
        case .streamingUnavailable:
            "AI streaming transport is unavailable in this session."
        case .emptyProposal:
            "The model returned an empty inline edit proposal."
        case .staleDocument:
            "The document changed while streaming. Review or re-run Inline Edit to avoid overwriting edits."
        }
    }
}

/// Platform-neutral state model for `⌘K` inline streaming edit and opt-in Ghost Text.
@MainActor
final class InlineAIEditFeatureModel: ObservableObject {
    @Published var isPresented: Bool = false
    @Published var instruction: String = ""
    @Published var target: InlineAIEditTarget?
    @Published var phase: InlineAIEditPhase = .idle
    @Published var streamedRawOutput: String = ""
    @Published var proposedReplacement: String = ""
    @Published var diffLines: [InlineAIDiffLine] = []
    @Published var additions: Int = 0
    @Published var deletions: Int = 0

    // Opt-in Ghost Text state (nil when idle or disabled -> zero editor draw cost).
    @Published var activeGhostDocumentID: UUID?
    @Published var activeGhostAnchorUTF16: Int?
    @Published var activeGhostSuggestion: String?

    private var streamTask: Task<Void, Never>?
    private var ghostTask: Task<Void, Never>?

    func present(for target: InlineAIEditTarget) {
        cancelStreaming()
        self.target = target
        self.instruction = ""
        self.phase = .idle
        self.streamedRawOutput = ""
        self.proposedReplacement = ""
        self.diffLines = []
        self.additions = 0
        self.deletions = 0
        self.isPresented = true
    }

    func dismiss() {
        cancelStreaming()
        isPresented = false
        target = nil
        phase = .idle
        streamedRawOutput = ""
        proposedReplacement = ""
        diffLines = []
        additions = 0
        deletions = 0
    }

    func cancelStreaming() {
        streamTask?.cancel()
        streamTask = nil
        if case .streaming = phase {
            phase = proposedReplacement.isEmpty ? .idle : .previewReady
        }
    }

    func clearGhostText() {
        ghostTask?.cancel()
        ghostTask = nil
        if activeGhostSuggestion != nil || activeGhostDocumentID != nil || activeGhostAnchorUTF16 != nil {
            activeGhostDocumentID = nil
            activeGhostAnchorUTF16 = nil
            activeGhostSuggestion = nil
        }
    }

    func startInlineEditStream(
        aiSettings: CommitMessageAISettings,
        streamingTransport: (any AIHTTPStreamingTransport)?,
        credentialResolver: any AIProviderCredentialResolver
    ) {
        guard let target else { return }
        let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInstruction.isEmpty else { return }
        guard let provider = aiSettings.activeProvider ?? aiSettings.providers.first else {
            phase = .error(InlineAIEditError.noProviderConfigured.localizedDescription)
            return
        }
        guard let streamingTransport else {
            phase = .error(InlineAIEditError.streamingUnavailable.localizedDescription)
            return
        }
        let apiKey = credentialResolver.readAPIKey(for: provider)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.requiresAPIKey && (apiKey?.isEmpty ?? true) {
            phase = .error(InlineAIEditError.missingAPIKey(provider.name).localizedDescription)
            return
        }

        let prompts = InlineAIHelpers.makeInlineEditPrompts(target: target, instruction: trimmedInstruction)
        let request: AIHTTPRequest
        do {
            request = try InlineAIHelpers.makeDirectStreamingRequest(
                provider: provider,
                apiKey: apiKey,
                systemPrompt: prompts.system,
                userPrompt: prompts.user,
                maxTokens: 2_048,
                temperature: 0.1
            )
        } catch {
            phase = .error(error.localizedDescription)
            return
        }

        cancelStreaming()
        phase = .streaming
        streamedRawOutput = ""
        proposedReplacement = ""
        diffLines = []
        additions = 0
        deletions = 0

        let apiProtocol = provider.apiProtocol
        let originalSelection = target.originalSelectionText

        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var lineCarry = Data()
            var receivedAnySSELine = false
            do {
                let byteStream = try await streamingTransport.stream(request)
                for try await chunk in byteStream {
                    try Task.checkCancellation()
                    lineCarry.append(chunk)
                    while let nl = lineCarry.firstIndex(of: 0x0A) {
                        let lineData = lineCarry[..<nl]
                        lineCarry.removeSubrange(...nl)
                        if let line = String(data: lineData, encoding: .utf8) {
                            if line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("data:") {
                                receivedAnySSELine = true
                            }
                            if let delta = InlineAIHelpers.extractSSETextDelta(from: line, protocol: apiProtocol),
                               !delta.isEmpty {
                                self.appendStreamDelta(delta, originalSelection: originalSelection)
                            }
                        }
                    }
                }
                if !lineCarry.isEmpty,
                   let tail = String(data: lineCarry, encoding: .utf8) {
                    if tail.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("data:") {
                        receivedAnySSELine = true
                    }
                    if let delta = InlineAIHelpers.extractSSETextDelta(from: tail, protocol: apiProtocol),
                       !delta.isEmpty {
                        self.appendStreamDelta(delta, originalSelection: originalSelection)
                    }
                }
                guard !Task.isCancelled else { return }
                let finalCode = InlineAIHelpers.extractReplacementCode(from: self.streamedRawOutput)
                // Allow an empty replacement when deleting a non-empty selection; only reject
                // when both the original selection and the model output are empty or no stream events arrived.
                let isDeletion = !originalSelection.isEmpty && receivedAnySSELine
                guard !finalCode.isEmpty || isDeletion else {
                    self.phase = .error(InlineAIEditError.emptyProposal.localizedDescription)
                    return
                }
                self.proposedReplacement = finalCode
                let diff = InlineAIHelpers.previewDiffLines(original: originalSelection, proposed: finalCode)
                self.diffLines = diff.lines
                self.additions = diff.additions
                self.deletions = diff.deletions
                self.phase = .previewReady
            } catch is CancellationError {
                return
            } catch {
                self.phase = .error(error.localizedDescription)
            }
        }
    }

    private func appendStreamDelta(_ delta: String, originalSelection: String) {
        streamedRawOutput += delta
        let extracted = InlineAIHelpers.extractReplacementCode(from: streamedRawOutput)
        proposedReplacement = extracted
        let diff = InlineAIHelpers.previewDiffLines(original: originalSelection, proposed: extracted)
        diffLines = diff.lines
        additions = diff.additions
        deletions = diff.deletions
    }

    /// Schedules a debounced non-blocking Ghost Text request ONLY when enabled.
    func scheduleGhostTextIfEnabled(
        enabled: Bool,
        debounceMs: Int,
        documentID: UUID,
        relativePath: String,
        languageHint: String,
        fullText: String,
        caretUTF16: Int,
        aiSettings: CommitMessageAISettings,
        streamingTransport: (any AIHTTPStreamingTransport)?,
        credentialResolver: any AIProviderCredentialResolver,
        isStillFresh: @escaping @MainActor () -> Bool
    ) {
        clearGhostText()
        guard enabled,
              let streamingTransport,
              let provider = aiSettings.activeProvider ?? aiSettings.providers.first else {
            return
        }
        let apiKey = credentialResolver.readAPIKey(for: provider)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.requiresAPIKey && (apiKey?.isEmpty ?? true) {
            return
        }
        let clampedMs = UInt64(min(max(debounceMs, 150), 2000))
        let prompts = InlineAIHelpers.makeGhostTextPrompts(
            relativePath: relativePath,
            languageHint: languageHint,
            fullText: fullText,
            utf16Caret: caretUTF16
        )
        guard let request = try? InlineAIHelpers.makeDirectStreamingRequest(
            provider: provider,
            apiKey: apiKey,
            systemPrompt: prompts.system,
            userPrompt: prompts.user,
            maxTokens: 96,
            temperature: 0.1
        ) else { return }

        let apiProtocol = provider.apiProtocol
        ghostTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: clampedMs * 1_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, isStillFresh() else { return }
            var collected = ""
            var lineCarry = Data()
            do {
                let stream = try await streamingTransport.stream(request)
                for try await chunk in stream {
                    try Task.checkCancellation()
                    lineCarry.append(chunk)
                    while let nl = lineCarry.firstIndex(of: 0x0A) {
                        let lineData = lineCarry[..<nl]
                        lineCarry.removeSubrange(...nl)
                        if let line = String(data: lineData, encoding: .utf8),
                           let delta = InlineAIHelpers.extractSSETextDelta(from: line, protocol: apiProtocol) {
                            collected += delta
                            if collected.count > 240 { break }
                        }
                    }
                    if collected.count > 240 { break }
                }
                guard !Task.isCancelled, isStillFresh() else { return }
                let cleaned = InlineAIHelpers.extractReplacementCode(from: collected)
                    .replacingOccurrences(of: "\r\n", with: "\n")
                guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                self.activeGhostDocumentID = documentID
                self.activeGhostAnchorUTF16 = caretUTF16
                self.activeGhostSuggestion = String(cleaned.prefix(240))
            } catch {
                // Ghost text is strictly best-effort and never interrupts typing.
            }
        }
    }
}
