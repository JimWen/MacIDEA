import Foundation
import MacIDEACoreContracts
import MacIDEAWorkspaceModule

extension AppModel {
    // Deferred tabs have no editor buffer. They cannot shadow disk text in search or LSP.
    var sessionDocumentStates: [WorkspaceDocumentState] {
        let loaded = Dictionary(uniqueKeysWithValues: openDocuments.map { ($0.id, $0) })
        return editorTabOrderFeature.documentIDs.compactMap { id in
            if let document = loaded[id] { return WorkspaceDocumentState(url: document.url, isDirty: document.isDirty) }
            return deferredTabs[id].map { WorkspaceDocumentState(url: $0, isDirty: false) }
        }
    }

    func restoreEditorTabs(_ session: WorkspaceSession, availableFiles: [URL]) async {
        let available = Set(availableFiles.map { $0.standardizedFileURL.path })
        let sidebar = SidebarDestination(rawValue: session.selectedSidebar) ?? .project
        selectedSidebar = sidebar.isAvailable ? sidebar : .project
        var seen = Set<String>()
        let paths = session.openPaths.filter { available.contains($0) && seen.insert($0).inserted }
        guard let active = session.activePath.flatMap({ paths.contains($0) ? $0 : nil }) ?? paths.last else { return }
        let loaded = Dictionary(openDocuments.map { ($0.url.standardizedFileURL.path, $0.id) },
                                uniquingKeysWith: { first, _ in first })
        let ids = paths.map { path -> UUID in
            if let id = loaded[path] { return id }
            let id = UUID()
            deferredTabs[id] = URL(fileURLWithPath: path)
            return id
        }
        let restored = Set(ids)
        editorTabOrderFeature.restoreDocuments(ids + openDocuments.map(\.id).filter { !restored.contains($0) })
        await documentFeature.openFileAsync(URL(fileURLWithPath: active), isReadOnly: false,
                                            displayPath: nil, activateWhenReady: true)
    }

    func reconcileEditorTabs(_ documents: [EditorDocument]) {
        guard !deferredTabs.isEmpty else {
            editorTabOrderFeature.reconcileDocuments(orderedIDs: documents.map(\.id))
            return
        }
        let loaded = Dictionary(documents.map { ($0.url.standardizedFileURL, $0.id) },
                                uniquingKeysWith: { first, _ in first })
        var ordered = editorTabOrderFeature.documentIDs
        let live = Set(documents.map(\.id))
        for (index, id) in ordered.enumerated() {
            if let url = deferredTabs[id], let replacement = loaded[url] {
                deferredTabs[id] = nil
                editorTabOrderFeature.replaceDocument(id, with: replacement)
                ordered[index] = replacement
            }
        }
        ordered.removeAll { !live.contains($0) && deferredTabs[$0] == nil }
        let represented = Set(ordered)
        ordered.append(contentsOf: documents.map(\.id).filter { !represented.contains($0) })
        editorTabOrderFeature.reconcileDocuments(orderedIDs: ordered)
    }

    func closeDeferredTab(_ id: UUID) {
        guard let url = deferredTabs.removeValue(forKey: id) else { return }
        documentFeature.cancelPendingFileOpen(url)
        editorTabOrderFeature.remove(.document(id))
        workspaceFeature.scheduleWorkspaceSessionPersistence()
    }
}
