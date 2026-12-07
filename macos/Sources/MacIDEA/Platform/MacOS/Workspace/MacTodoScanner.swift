import Foundation

enum TodoMarkerKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case todo = "TODO"
    case fixme = "FIXME"
    case hack = "HACK"
    case note = "NOTE"

    var id: String { rawValue }
}

struct TodoItem: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let relativePath: String
    let line: Int
    let column: Int
    let kind: TodoMarkerKind
    let text: String
}

struct TodoScanResult: Equatable, Sendable {
    let items: [TodoItem]
    let scannedFileCount: Int
    let truncated: Bool
}

/// Bounded off-MainActor workspace scanner for `TODO` / `FIXME` / `HACK` / `NOTE` comments.
enum MacTodoScanner {
    static let maxFiles = 5_000
    static let maxItems = 2_000
    static let maxFileBytes = 1_048_576

    private static let skippedDirectories: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", "target", ".build", ".swiftpm",
        "dist", "build", "vendor", ".venv", "venv", "__pycache__", ".idea",
        ".vscode", ".next", ".nuxt", ".artifacts", "DerivedData"
    ]

    private static let markerRegex = try! NSRegularExpression(
        pattern: #"(?://|#|/\*|--|<!--)\s*\b(TODO|FIXME|HACK|XXX|NOTE)\b(?:\([^)]*\))?[:\s-]*(.*)$"#,
        options: [.caseInsensitive]
    )

    static func scan(workspaceURL: URL) async -> TodoScanResult {
        await Task.detached(priority: .utility) {
            scanSync(workspaceURL: workspaceURL)
        }.value
    }

    static func scanSync(workspaceURL: URL) -> TodoScanResult {
        let root = workspaceURL.standardizedFileURL
        let rootPath = root.path
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else {
            return TodoScanResult(items: [], scannedFileCount: 0, truncated: false)
        }

        var items: [TodoItem] = []
        var scannedFiles = 0
        var truncated = false

        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isDirectory == true {
                if skippedDirectories.contains(name) || name.hasPrefix(".") {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            if let size = values.fileSize, size <= 0 || size > maxFileBytes {
                continue
            }

            if scannedFiles >= maxFiles {
                truncated = true
                break
            }
            scannedFiles += 1

            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { continue }
            // Skip binary files quickly by checking for NUL in leading 4 KiB.
            if data.prefix(4096).contains(0) { continue }
            guard let content = String(data: data, encoding: .utf8) else { continue }

            let fullPath = url.standardizedFileURL.path
            let relPath = fullPath.hasPrefix(rootPath + "/")
                ? String(fullPath.dropFirst(rootPath.count + 1))
                : url.lastPathComponent

            var lineNumber = 0
            content.enumerateLines { line, stop in
                lineNumber += 1
                guard let parsed = parseLine(line) else { return }
                let id = "\(relPath):\(lineNumber):\(parsed.column)"
                items.append(TodoItem(
                    id: id,
                    url: url.standardizedFileURL,
                    relativePath: relPath,
                    line: lineNumber,
                    column: parsed.column,
                    kind: parsed.kind,
                    text: parsed.text
                ))
                if items.count >= maxItems {
                    truncated = true
                    stop = true
                }
            }
            if truncated { break }
        }

        items.sort { lhs, rhs in
            if lhs.relativePath != rhs.relativePath {
                return lhs.relativePath < rhs.relativePath
            }
            return lhs.line < rhs.line
        }
        return TodoScanResult(items: items, scannedFileCount: scannedFiles, truncated: truncated)
    }

    static func parseLine(_ line: String) -> (kind: TodoMarkerKind, column: Int, text: String)? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = markerRegex.firstMatch(in: line, range: range),
              match.numberOfRanges >= 3 else {
            return nil
        }
        let tagRange = match.range(at: 1)
        guard tagRange.location != NSNotFound else { return nil }
        let rawTag = ns.substring(with: tagRange).uppercased()
        let kind: TodoMarkerKind = switch rawTag {
        case "FIXME", "XXX": .fixme
        case "HACK": .hack
        case "NOTE": .note
        default: .todo
        }
        let bodyRange = match.range(at: 2)
        let rawBody = bodyRange.location != NSNotFound ? ns.substring(with: bodyRange) : ""
        let trimmed = rawBody
            .replacingOccurrences(of: "*/", with: "")
            .replacingOccurrences(of: "-->", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (kind, tagRange.location + 1, trimmed.isEmpty ? rawTag : trimmed)
    }
}
