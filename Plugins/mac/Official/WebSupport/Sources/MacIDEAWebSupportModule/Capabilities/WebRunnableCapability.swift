import Foundation
import MacIDEACoreContracts

/// Deterministic syntax-only runnable discovery for Web / Node.js / TypeScript documents.
///
/// Discovers:
/// 1. Named scripts inside `package.json` (`"scripts": { ... }`) on their exact declaration line.
/// 2. Test & benchmark cases (`describe`, `it`, `test`, `bench`) inside JS/TS test files.
/// 3. Runnable JS/TS entry points (Node/TSX/Bun shebang, `main()` function, or standard entry files).
@MainActor
public final class WebRunnableCapability: NSObject, DocumentRunnableProviding {
    public override init() {}

    public func runnables(
        documentURL: URL,
        text: String,
        revision: Int,
        completion: @escaping (Result<DocumentRunnableSet, Error>) -> Void
    ) {
        let discovered = discoverRunnables(documentURL: documentURL, text: text)
        completion(.success(DocumentRunnableSet(
            documentID: documentURL.standardizedFileURL.path,
            documentRevision: revision,
            runnables: discovered
        )))
    }

    public func discoverRunnables(documentURL: URL, text: String) -> [DocumentRunnable] {
        let fileName = documentURL.lastPathComponent.lowercased()
        if fileName == "package.json" {
            return discoverPackageJSONScripts(in: text)
        }
        let path = documentURL.path
        guard WebExecutionCapability.isTypeScriptFile(path)
            || WebExecutionCapability.isJavaScriptFile(path) else {
            return []
        }
        if WebExecutionCapability.isTestFile(path) {
            return discoverTestRunnables(in: text)
        }
        return discoverEntryRunnables(fileName: fileName, text: text)
    }

    private func discoverPackageJSONScripts(in text: String) -> [DocumentRunnable] {
        guard let manifest = try? WebProjectDetector.parsePackageJSON(Data(text.utf8)),
              !manifest.scripts.isEmpty else {
            return []
        }
        let scriptLines = Self.locatePackageJSONScriptLines(in: text)

        return manifest.scripts.compactMap { script in
            let line = scriptLines[script.name] ?? 1
            let position = LanguageServerPosition(line: max(0, line - 1), utf16Column: 0)
            let kind: DocumentRunnable.Kind = script.isTestScript ? .test : .application
            return DocumentRunnable(
                id: "web:script:\(script.name):\(line)",
                configurationID: "npm:\(script.name)",
                displayName: script.name,
                kind: kind,
                line: line,
                symbolRange: LanguageServerRange(start: position, end: position)
            )
        }
    }

    private func discoverTestRunnables(in text: String) -> [DocumentRunnable] {
        let lines = splitLines(text)
        var runnables: [DocumentRunnable] = []

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("/*"), !trimmed.hasPrefix("*") else {
                continue
            }
            guard let match = Self.matchTestCall(in: trimmed) else { continue }
            let line = index + 1
            let position = LanguageServerPosition(line: index, utf16Column: 0)
            runnables.append(DocumentRunnable(
                id: "web:\(match.kind.rawValue):\(match.name):\(line)",
                configurationID: nil,
                displayName: match.name,
                kind: match.kind,
                line: line,
                symbolRange: LanguageServerRange(start: position, end: position)
            ))
        }
        return runnables
    }

    private func discoverEntryRunnables(fileName: String, text: String) -> [DocumentRunnable] {
        let lines = splitLines(text)
        var runnables: [DocumentRunnable] = []

        if let first = lines.first?.trimmingCharacters(in: .whitespaces),
           first.hasPrefix("#!"),
           (first.contains("node") || first.contains("tsx") || first.contains("ts-node") || first.contains("bun")) {
            let pos = LanguageServerPosition(line: 0, utf16Column: 0)
            runnables.append(DocumentRunnable(
                id: "web:application:shebang:1",
                configurationID: nil,
                displayName: fileName,
                kind: .application,
                line: 1,
                symbolRange: LanguageServerRange(start: pos, end: pos)
            ))
            return runnables
        }

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("/*") else { continue }
            if Self.isMainDeclaration(trimmed) {
                let line = index + 1
                let pos = LanguageServerPosition(line: index, utf16Column: 0)
                runnables.append(DocumentRunnable(
                    id: "web:application:main:\(line)",
                    configurationID: nil,
                    displayName: "main",
                    kind: .application,
                    line: line,
                    symbolRange: LanguageServerRange(start: pos, end: pos)
                ))
            }
        }

        if runnables.isEmpty {
            let stem = (fileName as NSString).deletingPathExtension
            let standardEntryStems: Set<String> = ["index", "main", "server", "app", "cli"]
            let hasExecutableContent = lines.contains { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty && !trimmed.hasPrefix("//") && !trimmed.hasPrefix("/*")
            }
            if standardEntryStems.contains(stem) && hasExecutableContent {
                let pos = LanguageServerPosition(line: 0, utf16Column: 0)
                runnables.append(DocumentRunnable(
                    id: "web:application:entry:1",
                    configurationID: nil,
                    displayName: fileName,
                    kind: .application,
                    line: 1,
                    symbolRange: LanguageServerRange(start: pos, end: pos)
                ))
            }
        }
        return runnables
    }

    private func splitLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private static func isMainDeclaration(_ trimmed: String) -> Bool {
        let prefixes = [
            "function main(",
            "async function main(",
            "export function main(",
            "export async function main(",
            "export default function main(",
            "export default async function main(",
            "const main =",
            "const main=",
            "export const main =",
            "export const main="
        ]
        return prefixes.contains { trimmed.hasPrefix($0) }
    }

    private struct MatchedTestCall {
        let name: String
        let kind: DocumentRunnable.Kind
    }

    private static func matchTestCall(in trimmed: String) -> MatchedTestCall? {
        let candidates: [(prefix: String, kind: DocumentRunnable.Kind)] = [
            ("describe", .test),
            ("it", .test),
            ("test", .test),
            ("bench", .benchmark)
        ]

        var normalized = trimmed
        if normalized.hasPrefix("await ") {
            normalized = String(normalized.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        }
        if normalized.hasPrefix("Deno.test") {
            normalized = String(normalized.dropFirst(5))
        }

        for candidate in candidates {
            guard normalized.hasPrefix(candidate.prefix) else { continue }
            var rest = normalized.dropFirst(candidate.prefix.count)
            // Skip optional modifiers like `.only`, `.skip`, `.concurrent`, `.todo`
            while rest.hasPrefix(".") {
                rest = rest.dropFirst()
                while let first = rest.first, first.isLetter || first == "_" {
                    rest = rest.dropFirst()
                }
            }
            rest = rest.drop(while: { $0.isWhitespace })
            guard rest.hasPrefix("(") else { continue }
            let afterParen = rest.dropFirst().drop(while: { $0.isWhitespace })
            guard let name = extractQuotedLiteral(from: afterParen), !name.isEmpty else { continue }
            return MatchedTestCall(name: name, kind: candidate.kind)
        }
        return nil
    }

    private static func extractQuotedLiteral(from slice: Substring) -> String? {
        guard let quote = slice.first, quote == "\"" || quote == "'" || quote == "`" else {
            return nil
        }
        var result = ""
        var escaped = false
        for ch in slice.dropFirst() {
            if escaped {
                result.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == quote {
                return result
            }
            result.append(ch)
        }
        return nil
    }

    /// Single-pass JSON scanner locating 1-based declaration lines for every key inside
    /// top-level `"scripts": { ... }`, including inline and minified `package.json` objects.
    private static func locatePackageJSONScriptLines(in text: String) -> [String: Int] {
        var result: [String: Int] = [:]
        let chars = Array(text)
        let count = chars.count
        var index = 0
        var line = 1
        var depth = 0
        var awaitingScriptsBrace = false
        var inScriptsObject = false
        var scriptsDepth = 0

        func skipWhitespace(from start: Int) -> Int {
            var cursor = start
            while cursor < count, chars[cursor].isWhitespace {
                cursor += 1
            }
            return cursor
        }

        while index < count {
            let ch = chars[index]
            if ch == "\n" {
                line += 1
                index += 1
                continue
            }
            if ch == "\"" {
                awaitingScriptsBrace = false
                let startLine = line
                var token = ""
                var escaped = false
                index += 1
                while index < count {
                    let c = chars[index]
                    if c == "\n" { line += 1 }
                    if escaped {
                        token.append(c)
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "\"" {
                        index += 1
                        break
                    } else {
                        token.append(c)
                    }
                    index += 1
                }
                let nextNonWhitespace = skipWhitespace(from: index)
                let isObjectKey = nextNonWhitespace < count && chars[nextNonWhitespace] == ":"
                if isObjectKey {
                    if !inScriptsObject, depth == 1, token == "scripts" {
                        awaitingScriptsBrace = true
                    } else if inScriptsObject, depth == scriptsDepth, result[token] == nil {
                        result[token] = startLine
                    }
                }
                continue
            }

            if ch == "{" {
                depth += 1
                if awaitingScriptsBrace {
                    inScriptsObject = true
                    scriptsDepth = depth
                    awaitingScriptsBrace = false
                }
            } else if ch == "}" {
                depth -= 1
                if inScriptsObject, depth < scriptsDepth {
                    break
                }
            } else if awaitingScriptsBrace, !ch.isWhitespace, ch != ":" {
                // Top-level `"scripts"` value was not an object (e.g. null or array).
                awaitingScriptsBrace = false
            }
            index += 1
        }
        return result
    }
}
