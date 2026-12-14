import Foundation

package struct FileNode: Identifiable, Hashable, Sendable {
    package let canonicalPath: String
    package let url: URL
    package let isDirectory: Bool
    package let children: [FileNode]?
    /// 被压缩的中间包所对应的目录（不含本节点自身）。展开/折叠时需要
    /// 一并处理，否则父目录的展开状态会和显示的行对不上。
    package let collapsedAncestorPaths: [String]
    /// 该目录是否位于源码根之下，决定用包图标还是普通文件夹图标。
    package let isInsideSourceRoot: Bool

    package init(
        url: URL,
        isDirectory: Bool,
        children: [FileNode]?,
        collapsedAncestorPaths: [String] = [],
        isInsideSourceRoot: Bool = false,
        canonicalPath: String? = nil
    ) {
        self.canonicalPath = canonicalPath ?? url.path
        self.url = url
        self.isDirectory = isDirectory
        self.children = children
        self.collapsedAncestorPaths = collapsedAncestorPaths
        self.isInsideSourceRoot = isInsideSourceRoot
    }

    package var id: String { url.path }

    /// 压缩中间包后显示的名字，例如 com.alibaba.nacos.ai。
    package var name: String {
        guard !collapsedAncestorPaths.isEmpty else { return url.lastPathComponent }
        let names = collapsedAncestorPaths.map { ($0 as NSString).lastPathComponent }
        return (names + [url.lastPathComponent]).joined(separator: ".")
    }

}

package struct WorkspaceSnapshot: Sendable {
    package let id: UUID
    package let root: FileNode
    package let files: [URL]
    package let canonicalRootPath: String
    package let projectFilePathSet: Set<String>
    package let hasGoManifest: Bool
    package let hasCargoManifest: Bool
    package let treeURLsByPath: [String: URL]
    package let hasJavaSourceFiles: Bool

    package init(root: FileNode, files: [URL], id: UUID = UUID(), canonicalRootPath: String? = nil, hasJavaSourceFiles: Bool? = nil) {
        let logicalRoot = root.url.path
        let physicalRoot = canonicalRootPath ?? root.url.resolvingSymlinksInPath().standardizedFileURL.path
        self.canonicalRootPath = physicalRoot
        let logicalPrefix = logicalRoot == "/" ? "/" : logicalRoot + "/"
        let physicalPrefix = physicalRoot == "/" ? "/" : physicalRoot + "/"
        func canonical(_ path: String) -> String {
            if path == logicalRoot { return physicalRoot }
            guard path.hasPrefix(logicalPrefix) else { return path }
            return physicalPrefix + path.dropFirst(logicalPrefix.count)
        }
        var paths = Set<String>()
        paths.reserveCapacity(files.count)
        var treeURLs: [String: URL] = [:]
        treeURLs.reserveCapacity(files.count)
        var java = false
        var go = false
        var cargo = false
        for file in files {
            let path = file.path
            guard path.hasPrefix(logicalPrefix) else { continue }
            let key = canonical(path)
            paths.insert(key)
            treeURLs[key] = file
            if path.hasSuffix("/go.mod") { go = true }
            if path.hasSuffix("/Cargo.toml") { cargo = true }
            if hasJavaSourceFiles == nil && !java { java = file.pathExtension.lowercased() == "java" }
        }
        self.projectFilePathSet = paths
        self.hasJavaSourceFiles = hasJavaSourceFiles ?? java
        self.hasGoManifest = go
        self.hasCargoManifest = cargo
        func index(_ node: FileNode) {
            guard node.isDirectory else { return }
            treeURLs[canonical(node.url.path)] = node.url
            for path in node.collapsedAncestorPaths { treeURLs[canonical(path)] = node.url }
            for child in node.children ?? [] { index(child) }
        }
        index(root)
        self.treeURLsByPath = treeURLs
        self.id = id
        self.root = root
        self.files = files
    }
}

package enum ProjectTreeLocator {
    package static func matchingURL(for url: URL, canonicalRootPath root: String, treeURLsByPath: [String: URL]) -> URL? {
        guard url.isFileURL else { return nil }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard path == root || path.hasPrefix(root == "/" ? "/" : root + "/") else { return nil }
        return treeURLsByPath[path]
    }
}
