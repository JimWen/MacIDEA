import Combine
import Foundation

@MainActor
final class QuickPopupsState: ObservableObject {
    @Published var searchEverywhereInitialScope: SearchEverywhereScope = .all
    @Published var isRecentFilesVisible = false
    @Published var isQuickSwitchSchemeVisible = false
    @Published var isFileStructurePopupVisible = false
    private(set) var recentOpenedFileURLs: [URL] = []

    static let maxRecentFiles = 40

    func recordRecentFile(_ url: URL) {
        let normalized = url.standardizedFileURL
        let path = normalized.path
        guard normalized.isFileURL, recentOpenedFileURLs.first?.path != path else { return }
        if isRecentFilesVisible { objectWillChange.send() }
        recentOpenedFileURLs.removeAll { $0.path == path }
        recentOpenedFileURLs.insert(normalized, at: 0)
        if recentOpenedFileURLs.count > Self.maxRecentFiles {
            recentOpenedFileURLs.removeLast(recentOpenedFileURLs.count - Self.maxRecentFiles)
        }
    }

    func removeRecentFile(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard let index = recentOpenedFileURLs.firstIndex(where: { $0.path == path }) else { return }
        if isRecentFilesVisible { objectWillChange.send() }
        recentOpenedFileURLs.remove(at: index)
    }

    func dismissAll() {
        if isRecentFilesVisible { isRecentFilesVisible = false }
        if isQuickSwitchSchemeVisible { isQuickSwitchSchemeVisible = false }
        if isFileStructurePopupVisible { isFileStructurePopupVisible = false }
    }

    func reset() {
        dismissAll()
        searchEverywhereInitialScope = .all
        recentOpenedFileURLs = []
    }
}

@MainActor
extension AppModel {
    func openSearchEverywhere(scope: SearchEverywhereScope) {
        guard workspaceURL != nil else { return }
        dismissAllQuickPopups()
        quickPopups.searchEverywhereInitialScope = scope
        if !isSearchEverywhereVisible {
            platformUI.beginFocusHandoff(to: .searchEverywhere)
            isSearchEverywhereVisible = true
        }
    }

    func toggleRecentFiles() {
        guard workspaceURL != nil else { return }
        if quickPopups.isRecentFilesVisible {
            dismissRecentFiles()
            return
        }
        dismissSearchEverywhere()
        dismissQuickSwitchScheme()
        dismissFileStructurePopup()
        platformUI.beginFocusHandoff(to: .recentFiles)
        quickPopups.isRecentFilesVisible = true
    }

    func dismissRecentFiles() {
        platformUI.cancelFocusHandoff(for: .recentFiles)
        quickPopups.isRecentFilesVisible = false
    }

    func toggleQuickSwitchScheme() {
        if quickPopups.isQuickSwitchSchemeVisible {
            dismissQuickSwitchScheme()
            return
        }
        dismissSearchEverywhere()
        dismissRecentFiles()
        dismissFileStructurePopup()
        platformUI.beginFocusHandoff(to: .quickSwitchScheme)
        quickPopups.isQuickSwitchSchemeVisible = true
    }

    func dismissQuickSwitchScheme() {
        platformUI.cancelFocusHandoff(for: .quickSwitchScheme)
        quickPopups.isQuickSwitchSchemeVisible = false
    }

    func toggleFileStructurePopup() {
        guard activeDocument != nil else { return }
        if quickPopups.isFileStructurePopupVisible {
            dismissFileStructurePopup()
            return
        }
        dismissSearchEverywhere()
        dismissRecentFiles()
        dismissQuickSwitchScheme()
        platformUI.beginFocusHandoff(to: .fileStructure)
        quickPopups.isFileStructurePopupVisible = true
    }

    func dismissFileStructurePopup() {
        platformUI.cancelFocusHandoff(for: .fileStructure)
        quickPopups.isFileStructurePopupVisible = false
    }

    func dismissAllQuickPopups() {
        dismissRecentFiles()
        dismissQuickSwitchScheme()
        dismissFileStructurePopup()
    }

    func recordRecentOpenedFile(_ url: URL) {
        quickPopups.recordRecentFile(url)
    }

    func removeRecentOpenedFile(_ url: URL) {
        quickPopups.removeRecentFile(url)
    }

    func openDroppedFiles(_ urls: [URL]) {
        let localURLs = urls
            .filter(\.isFileURL)
            .map(\.standardizedFileURL)
        guard !localURLs.isEmpty else { return }
        for url in localURLs {
            guard services.fileOperations.fileExists(at: url) else {
                continue
            }
            if services.fileOperations.isDirectory(at: url) {
                if workspaceURL == nil {
                    openProject(url)
                    return
                }
                continue
            }
            if let root = workspaceURL {
                let rootPath = root.standardizedFileURL.path
                let filePath = url.path
                let insideWorkspace = filePath == rootPath || filePath.hasPrefix(rootPath + "/")
                if insideWorkspace {
                    openFile(url)
                } else {
                    openFile(url, isReadOnly: true, displayPath: url.lastPathComponent)
                }
            } else {
                openStandaloneFile(url)
            }
        }
    }
}
