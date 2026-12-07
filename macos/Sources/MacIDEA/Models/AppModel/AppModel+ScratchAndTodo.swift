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
}
