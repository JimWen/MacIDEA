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

    private enum BlockCommentKind {
        case cStyle
        case html
    }

    private static let markerRegex = try! NSRegularExpression(
        pattern: #"(?://|#|/\*|--|<!--)\s*\b(TODO|FIXME|HACK|XXX|NOTE)\b(?:\([^)]*\))?[:\s-]*(.*)$"#,
        options: [.caseInsensitive]
    )

    private static let blockContinuationRegex = try! NSRegularExpression(
        pattern: #"^\s*\*?\s*\b(TODO|FIXME|HACK|XXX|NOTE)\b(?:\([^)]*\))?[:\s-]*(.*)$"#,
        options: [.caseInsensitive]
    )

    static func scan(workspaceURL: URL) async -> TodoScanResult {
        let worker = Task.detached(priority: .utility) {
            scanSync(workspaceURL: workspaceURL)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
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

            let remainingBudget = maxItems - items.count
            let scanned = scanLines(
                content: content,
                canonicalURL: url.standardizedFileURL,
                relativePath: relPath,
                maxCount: remainingBudget,
                respectCancellation: true
            )
            items.append(contentsOf: scanned.items)
            if scanned.truncated || items.count >= maxItems {
                truncated = true
                break
            }
        }

        items.sort { lhs, rhs in
            if lhs.relativePath != rhs.relativePath {
                return lhs.relativePath < rhs.relativePath
            }
            return lhs.line < rhs.line
        }
        return TodoScanResult(items: items, scannedFileCount: scannedFiles, truncated: truncated)
    }

    static func scanContent(_ content: String, url: URL, relativePath: String) -> [TodoItem] {
        guard content.utf8.count <= maxFileBytes else { return [] }
        return scanLines(
            content: content,
            canonicalURL: url.standardizedFileURL,
            relativePath: relativePath,
            maxCount: maxItems,
            respectCancellation: false
        ).items
    }

    private static func scanLines(
        content: String,
        canonicalURL: URL,
        relativePath: String,
        maxCount: Int,
        respectCancellation: Bool
    ) -> (items: [TodoItem], truncated: Bool) {
        guard maxCount > 0 else { return ([], true) }
        let canonicalPath = canonicalURL.path
        var items: [TodoItem] = []
        var truncated = false
        var lineNumber = 0
        var activeBlockComment: BlockCommentKind?

        content.enumerateLines { line, stop in
            if respectCancellation && Task.isCancelled {
                stop = true
                return
            }
            lineNumber += 1
            let outcome = parseLine(line, activeBlockComment: &activeBlockComment)
            guard let parsed = outcome else { return }
            items.append(TodoItem(
                id: "\(canonicalPath):\(lineNumber):\(parsed.column)",
                url: canonicalURL,
                relativePath: relativePath,
                line: lineNumber,
                column: parsed.column,
                kind: parsed.kind,
                text: parsed.text
            ))
            if items.count >= maxCount {
                truncated = true
                stop = true
            }
        }
        return (items, truncated)
    }

    static func parseLine(_ line: String) -> (kind: TodoMarkerKind, column: Int, text: String)? {
        var blockState: BlockCommentKind?
        return parseLine(line, activeBlockComment: &blockState)
    }

    private static func parseLine(
        _ line: String,
        activeBlockComment: inout BlockCommentKind?
    ) -> (kind: TodoMarkerKind, column: Int, text: String)? {
        let ns = line as NSString
        let length = ns.length
        guard length > 0 else { return nil }

        var index = 0
        var matchedItem: (kind: TodoMarkerKind, column: Int, text: String)?

        // Handle lines continuing inside a multiline `/* ... */` or `<!-- ... -->` comment.
        if let kind = activeBlockComment {
            let closeRange = findBlockCommentClose(kind, in: ns, from: 0, length: length)
            let commentEnd = closeRange?.location ?? length
            if let found = matchBlockContinuation(in: line, ns: ns, range: NSRange(location: 0, length: commentEnd)) {
                matchedItem = found
            }
            if let closeRange {
                activeBlockComment = nil
                index = NSMaxRange(closeRange)
            } else {
                return matchedItem
            }
        }

        while index < length {
            let unit = ns.character(at: index)

            // Skip double-quoted and backtick-quoted string literals.
            if unit == 34 || unit == 96 { // '"' or '`'
                index += 1
                while index < length {
                    let inner = ns.character(at: index)
                    if inner == 92 { // '\'
                        index += 2
                        continue
                    }
                    if inner == unit {
                        index += 1
                        break
                    }
                    index += 1
                }
                continue
            }

            // Skip single-quoted string/char literals while preserving Rust lifetimes (`&'a`, `<'a`).
            if unit == 39 { // '\''
                let prev = index > 0 ? ns.character(at: index - 1) : 0
                let isLikelyLifetime = prev == 38 || prev == 60 || prev == 43 // '&', '<', '+'
                if !isLikelyLifetime, let closing = findClosingSingleQuote(in: ns, after: index, length: length) {
                    index = closing + 1
                    continue
                }
                index += 1
                continue
            }

            let isSlashSlash = unit == 47 && index + 1 < length && ns.character(at: index + 1) == 47
            let isSlashStar = unit == 47 && index + 1 < length && ns.character(at: index + 1) == 42
            let isHash = unit == 35
            let isDoubleDash = unit == 45 && index + 1 < length && ns.character(at: index + 1) == 45
            let isHTMLComment = unit == 60 && index + 3 < length
                && ns.character(at: index + 1) == 33
                && ns.character(at: index + 2) == 45
                && ns.character(at: index + 3) == 45

            if isSlashSlash || isSlashStar || isHash || isDoubleDash || isHTMLComment {
                if matchedItem == nil {
                    let candidateRange = NSRange(location: index, length: length - index)
                    if let match = markerRegex.firstMatch(in: line, options: [.anchored], range: candidateRange),
                       match.numberOfRanges >= 3 {
                        matchedItem = extractMarker(from: match, in: ns)
                    }
                }
                if isSlashSlash {
                    return matchedItem
                }
                if isSlashStar {
                    if let closeRange = findBlockCommentClose(.cStyle, in: ns, from: index + 2, length: length) {
                        index = NSMaxRange(closeRange)
                    } else {
                        activeBlockComment = .cStyle
                        return matchedItem
                    }
                    continue
                }
                if isHTMLComment {
                    if let closeRange = findBlockCommentClose(.html, in: ns, from: index + 4, length: length) {
                        index = NSMaxRange(closeRange)
                    } else {
                        activeBlockComment = .html
                        return matchedItem
                    }
                    continue
                }
                if matchedItem != nil {
                    return matchedItem
                }
            }

            index += 1
        }
        return matchedItem
    }

    private static func matchBlockContinuation(
        in line: String,
        ns: NSString,
        range: NSRange
    ) -> (kind: TodoMarkerKind, column: Int, text: String)? {
        guard range.length > 0,
              let match = blockContinuationRegex.firstMatch(in: line, options: [.anchored], range: range),
              match.numberOfRanges >= 3 else {
            return nil
        }
        return extractMarker(from: match, in: ns)
    }

    private static func extractMarker(
        from match: NSTextCheckingResult,
        in ns: NSString
    ) -> (kind: TodoMarkerKind, column: Int, text: String)? {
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

    private static func findBlockCommentClose(
        _ kind: BlockCommentKind,
        in ns: NSString,
        from start: Int,
        length: Int
    ) -> NSRange? {
        switch kind {
        case .cStyle:
            var cursor = start
            while cursor + 1 < length {
                if ns.character(at: cursor) == 42 && ns.character(at: cursor + 1) == 47 {
                    return NSRange(location: cursor, length: 2)
                }
                cursor += 1
            }
            return nil
        case .html:
            var cursor = start
            while cursor + 2 < length {
                if ns.character(at: cursor) == 45
                    && ns.character(at: cursor + 1) == 45
                    && ns.character(at: cursor + 2) == 62 {
                    return NSRange(location: cursor, length: 3)
                }
                cursor += 1
            }
            return nil
        }
    }

    private static func findClosingSingleQuote(in source: NSString, after openIndex: Int, length: Int) -> Int? {
        var cursor = openIndex + 1
        while cursor < length {
            let ch = source.character(at: cursor)
            if ch == 92 { // '\'
                cursor += 2
                continue
            }
            if ch == 39 { // '\''
                return cursor
            }
            cursor += 1
        }
        return nil
    }
}
