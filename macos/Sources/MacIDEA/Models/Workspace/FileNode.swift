import MacIDEACoreContracts

typealias FileNode = MacIDEACoreContracts.FileNode
typealias WorkspaceSnapshot = MacIDEACoreContracts.WorkspaceSnapshot

extension FileNode {
    var iconKind: MacIDEAIconKind {
        MacIDEAIcons.kind(for: url, isDirectory: isDirectory, isInsideSourceRoot: isInsideSourceRoot)
    }
}
