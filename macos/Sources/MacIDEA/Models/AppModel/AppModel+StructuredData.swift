import Foundation
import MacIDEACoreContracts

enum StructuredDataAction: String, Sendable {
    case format
    case minify
    case sortKeys
    case toJson
    case toYaml
    case toToml

    var displayTitle: String {
        switch self {
        case .format: "Format Document"
        case .minify: "Minify"
        case .sortKeys: "Sort Object Keys"
        case .toJson: "Convert to JSON"
        case .toYaml: "Convert to YAML"
        case .toToml: "Convert to TOML"
        }
    }
}

private struct StructuredInspectWithOptionsRequestPayload: Encodable {
    let path: String
    let source: String
    let line: Int
    let utf16Column: Int
    let includeOutline: Bool
}

extension AppModel {
    static let structuredDataExtensions: Set<String> = [
        "json", "jsonc", "json5", "jsonl", "ndjson", "arb", "geojson",
        "yaml", "yml",
        "xml", "svg", "plist", "xsd", "pom", "wsdl", "xsl", "xslt", "xaml", "xhtml", "csproj",
        "toml"
    ]

    func isStructuredDataDocument(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name == "cargo.lock" { return true }
        return Self.structuredDataExtensions.contains(url.pathExtension.lowercased())
    }

    func structuredDataFormatKind(for url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        if name == "cargo.lock" { return "toml" }
        switch url.pathExtension.lowercased() {
        case "json", "jsonc", "json5", "arb", "geojson": return "json"
        case "jsonl", "ndjson": return "jsonl"
        case "yaml", "yml": return "yaml"
        case "xml", "svg", "plist", "xsd", "pom", "wsdl", "xsl", "xslt", "xaml", "xhtml", "csproj": return "xml"
        case "toml": return "toml"
        default: return nil
        }
    }

    func inspectStructuredData(
        path: String,
        source: String,
        line: Int,
        utf16Column: Int,
        includeOutline: Bool = true
    ) async -> RustCoreBridge.StructuredInspectPayload? {
        await Task.detached(priority: .userInitiated) {
            if includeOutline {
                return RustCoreBridge().structuredInspect(
                    path: path,
                    source: source,
                    line: line,
                    utf16Column: utf16Column
                )
            }
            return try? RustCoreBridge().executeResult(
                command: "editor.structuredInspect",
                payload: StructuredInspectWithOptionsRequestPayload(
                    path: path,
                    source: source,
                    line: max(0, line),
                    utf16Column: max(0, utf16Column),
                    includeOutline: false
                )
            ).get()
        }.value
    }

    func refreshStructuredDiagnostics(for document: EditorDocument) {
        let url = document.url.standardizedFileURL
        guard isStructuredDataDocument(url) else { return }
        // Keep authoritative LSP diagnostics when a precision server is active for this file.
        if !(languageDiagnostics[url] ?? []).isEmpty { return }
        // Clear stale offline structured diagnostics when entering `.fastNative` / `.virtualized` large-file tiers.
        if document.documentTier.isLargeFileMode {
            let remaining = editorDiagnosticsStore.diagnostics(for: url).filter { !$0.id.hasPrefix("structured:") }
            editorDiagnosticsStore.replaceDiagnostics(for: url, diagnostics: remaining)
            return
        }
        let path = url.path
        let source = document.text
        let expectedRevision = document.bufferRevision
        guard source.utf8.count <= 4 * 1024 * 1024 else { return }
        Task { [weak self, weak document] in
            let payload: RustCoreBridge.StructuredInspectPayload? = await Task.detached(priority: .utility) {
                try? RustCoreBridge().executeResult(
                    command: "editor.structuredInspect",
                    payload: StructuredInspectWithOptionsRequestPayload(
                        path: path,
                        source: source,
                        line: 0,
                        utf16Column: 0,
                        includeOutline: false
                    )
                ).get()
            }.value
            await MainActor.run {
                guard let self, let document,
                      document.url.standardizedFileURL == url,
                      document.bufferRevision == expectedRevision,
                      !document.documentTier.isLargeFileMode,
                      (self.languageDiagnostics[url] ?? []).isEmpty else { return }
                let mapped: [EditorDiagnostic] = (payload?.diagnostics ?? []).enumerated().map { idx, diag in
                    EditorDiagnostic(
                        id: "structured:\(url.path):\(diag.line):\(diag.utf16Column):\(idx)",
                        fileURL: url,
                        line: diag.line,
                        utf16Column: diag.utf16Column,
                        endLine: diag.endLine,
                        endUTF16Column: diag.endUtf16Column,
                        severity: diag.severity == "warning" ? .warning : .error,
                        message: diag.message,
                        source: payload?.format.uppercased() ?? "Structured",
                        code: nil,
                        tags: [],
                        relatedInformation: []
                    )
                }
                self.editorDiagnosticsStore.replaceDiagnostics(for: url, diagnostics: mapped)
            }
        }
    }

    func copyStructuredPathAtCursor(line: Int? = nil, utf16Column: Int? = nil) {
        guard let document = activeDocument, isStructuredDataDocument(document.url) else { return }
        let caretLine = max(0, line ?? (editorCaret?.line ?? 0))
        let caretCol = max(0, utf16Column ?? (editorCaret?.utf16Column ?? 0))
        let path = document.url.path
        let source = document.text
        Task { [weak self] in
            guard let self else { return }
            let result = await self.inspectStructuredData(
                path: path,
                source: source,
                line: caretLine,
                utf16Column: caretCol,
                includeOutline: false
            )
            guard let cursorPath = result?.pathAtCursor, !cursorPath.isEmpty else {
                self.showNotification("No structured path found at cursor")
                return
            }
            self.platformUI.copyToClipboard(cursorPath)
            self.showNotification("Copied path: \(cursorPath)")
        }
    }

    func applyStructuredDataTransform(action: StructuredDataAction) {
        guard let document = activeDocument,
              !document.isReadOnly,
              isStructuredDataDocument(document.url) else { return }
        let path = document.url.path
        let source = document.text
        let expectedRevision = document.bufferRevision
        let indentWidth = max(1, min(8, settings.tabWidth))
        Task { [weak self, weak document] in
            let outcome = await Task.detached(priority: .userInitiated) {
                RustCoreBridge().structuredTransform(
                    path: path,
                    source: source,
                    action: action.rawValue,
                    indentWidth: indentWidth
                )
            }.value
            await MainActor.run {
                guard let self, let document,
                      document.bufferRevision == expectedRevision else { return }
                switch outcome {
                case .success(let payload):
                    if let targetExtension = payload.targetExtension?.lowercased(),
                       !targetExtension.isEmpty,
                       targetExtension != document.url.pathExtension.lowercased() {
                        let targetURL = self.nonCollidingConvertedURL(
                            from: document.url,
                            targetExtension: targetExtension
                        )
                        do {
                            try self.services.fileStorage.writeData(
                                Data(payload.text.utf8),
                                to: targetURL,
                                options: .atomic
                            )
                            self.openFile(targetURL)
                            Task { [weak self] in
                                await self?.refreshWorkspace()
                            }
                            self.showNotification("\(action.displayTitle): \(targetURL.lastPathComponent)")
                        } catch {
                            self.showNotification(
                                "Failed to write \(targetURL.lastPathComponent): \(error.localizedDescription)",
                                severity: .error
                            )
                        }
                        return
                    }
                    if !document.text.utf8.elementsEqual(payload.text.utf8) {
                        document.text = payload.text
                        self.refreshStructuredDiagnostics(for: document)
                    }
                    self.showNotification("\(action.displayTitle) completed")
                case .failure(let error):
                    self.showNotification(error.message, severity: .error)
                }
            }
        }
    }

    private func nonCollidingConvertedURL(from sourceURL: URL, targetExtension: String) -> URL {
        let directory = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let primary = directory.appendingPathComponent("\(stem).\(targetExtension)")
        if !services.fileStorage.fileExists(at: primary) {
            return primary
        }
        for suffix in 1...999 {
            let tag = suffix == 1 ? "-converted" : "-converted-\(suffix)"
            let candidate = directory.appendingPathComponent("\(stem)\(tag).\(targetExtension)")
            if !services.fileStorage.fileExists(at: candidate) {
                return candidate
            }
        }
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).\(targetExtension)")
    }
}
