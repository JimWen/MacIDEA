import Foundation

@MainActor
extension AppModel {
    func fileColorTint(for url: URL) -> FileColorTint? {
        guard settings.fileColorsEnabled, !settings.fileColorRules.isEmpty else { return nil }
        guard let relativePath = FileColorMatcher.relativePath(for: url, workspaceRoot: workspaceURL) else {
            return nil
        }
        return FileColorMatcher.tint(forRelativePath: relativePath, rules: settings.fileColorRules)
    }

    func setFileColor(for url: URL, tint: FileColorTint?) {
        guard let relativePath = FileColorMatcher.relativePath(for: url, workspaceRoot: workspaceURL),
              !relativePath.isEmpty else { return }
        settings.setFileColor(forRelativePath: relativePath, tint: tint)
        scheduleObjectWillChangeRelay()
    }

    @discardableResult
    func createAndOpenScratchFile(
        language: ScratchFileLanguage,
        store: MacScratchFileStore = .shared
    ) -> URL? {
        do {
            let url = try store.createScratchFile(language: language)
            if workspaceURL != nil {
                openFile(
                    url,
                    displayPath: "Scratches/\(url.lastPathComponent)",
                    allowExternal: true
                )
            } else {
                openStandaloneFile(url)
            }
            return url
        } catch {
            showNotification("Could not create scratch file: \(error.localizedDescription)")
            return nil
        }
    }

    func openTodoItem(_ item: TodoItem) {
        openSourceLocation(url: item.url, line: item.line, column: item.column)
    }

    func scanWorkspaceTodos() async -> TodoScanResult {
        guard let workspaceURL else {
            return TodoScanResult(items: [], scannedFileCount: 0, truncated: false)
        }
        return await MacTodoScanner.scan(workspaceURL: workspaceURL)
    }

    func todoDisplayPath(for document: EditorDocument) -> String {
        let canonicalPath = document.url.standardizedFileURL.path
        if let rootPath = workspaceURL?.standardizedFileURL.path,
           canonicalPath.hasPrefix(rootPath + "/") {
            return String(canonicalPath.dropFirst(rootPath.count + 1))
        }
        if let displayPath = document.displayPath, !displayPath.isEmpty {
            return displayPath
        }
        return (canonicalPath as NSString).abbreviatingWithTildeInPath
    }

    func scanDocumentTodos(_ document: EditorDocument) -> [TodoItem] {
        MacTodoScanner.scanContent(
            document.text,
            url: document.url,
            relativePath: todoDisplayPath(for: document)
        )
    }

    func scanOpenDocumentsTodos() -> [TodoItem] {
        openDocuments
            .flatMap { scanDocumentTodos($0) }
            .sorted { lhs, rhs in
                if lhs.relativePath != rhs.relativePath {
                    return lhs.relativePath < rhs.relativePath
                }
                if lhs.url.standardizedFileURL.path != rhs.url.standardizedFileURL.path {
                    return lhs.url.standardizedFileURL.path < rhs.url.standardizedFileURL.path
                }
                return lhs.line < rhs.line
            }
    }
}
