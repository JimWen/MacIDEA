import AppKit
import Foundation
import SwiftUI

/// Subtle semantic tints inspired by OpenIDEA / JetBrains File Colors.
enum FileColorTint: String, Codable, CaseIterable, Identifiable, Sendable {
    case blue
    case green
    case amber
    case rose
    case violet
    case teal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blue: "Blue"
        case .green: "Green"
        case .amber: "Amber"
        case .rose: "Rose"
        case .violet: "Violet"
        case .teal: "Teal"
        }
    }

    var dotColor: Color {
        switch self {
        case .blue: Color(red: 0.25, green: 0.54, blue: 0.96)
        case .green: Color(red: 0.24, green: 0.72, blue: 0.42)
        case .amber: Color(red: 0.90, green: 0.64, blue: 0.16)
        case .rose: Color(red: 0.90, green: 0.34, blue: 0.44)
        case .violet: Color(red: 0.64, green: 0.44, blue: 0.94)
        case .teal: Color(red: 0.16, green: 0.70, blue: 0.72)
        }
    }

    func backgroundColor(isDark: Bool) -> Color {
        dotColor.opacity(isDark ? 0.14 : 0.12)
    }
}

/// Associates a workspace-relative directory prefix or filename pattern with a `FileColorTint`.
struct FileColorRule: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var pattern: String
    var tint: FileColorTint

    init(id: UUID = UUID(), pattern: String, tint: FileColorTint) {
        self.id = id
        self.pattern = pattern
        self.tint = tint
    }

    static let recommendedPresets: [FileColorRule] = [
        FileColorRule(pattern: "tests", tint: .green),
        FileColorRule(pattern: "Tests", tint: .green),
        FileColorRule(pattern: "*_test.go", tint: .green),
        FileColorRule(pattern: "*.test.*", tint: .green),
        FileColorRule(pattern: "docs", tint: .blue),
        FileColorRule(pattern: "scripts", tint: .amber)
    ]
}

/// Pure deterministic matcher mapping a workspace-relative path to its highest-priority `FileColorTint`.
enum FileColorMatcher {
    static func tint(
        forRelativePath rawPath: String,
        rules: [FileColorRule]
    ) -> FileColorTint? {
        guard !rules.isEmpty else { return nil }
        let normalized = normalizePath(rawPath)
        guard !normalized.isEmpty else { return nil }
        let fileName = (normalized as NSString).lastPathComponent

        var bestMatch: (score: Int, tint: FileColorTint)?
        for rule in rules {
            let pattern = normalizePath(rule.pattern)
            guard !pattern.isEmpty else { continue }
            if pattern.contains("*") {
                if matchesWildcard(fileName, pattern: pattern)
                    || matchesWildcard(normalized, pattern: pattern) {
                    let score = pattern.count
                    if bestMatch == nil || score > bestMatch!.score {
                        bestMatch = (score, rule.tint)
                    }
                }
            } else {
                if normalized == pattern || normalized.hasPrefix(pattern + "/") {
                    // Exact or longer prefix wins cleanly over shorter parent prefixes.
                    let score = 1_000 + pattern.count
                    if bestMatch == nil || score > bestMatch!.score {
                        bestMatch = (score, rule.tint)
                    }
                }
            }
        }
        return bestMatch?.tint
    }

    static func relativePath(for url: URL, workspaceRoot: URL?) -> String? {
        guard let workspaceRoot else { return nil }
        let root = workspaceRoot.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == root { return "" }
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1))
    }

    private static func normalizePath(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func matchesWildcard(_ text: String, pattern: String) -> Bool {
        let parts = pattern.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return text.caseInsensitiveCompare(pattern) == .orderedSame }
        let loweredText = text.lowercased()
        let loweredParts = parts.map { $0.lowercased() }
        var searchStart = loweredText.startIndex
        for (index, part) in loweredParts.enumerated() {
            if part.isEmpty { continue }
            if index == 0 {
                guard loweredText.hasPrefix(part) else { return false }
                searchStart = loweredText.index(loweredText.startIndex, offsetBy: part.count)
            } else if index == loweredParts.count - 1 {
                guard loweredText[searchStart...].hasSuffix(part) else { return false }
            } else {
                guard let found = loweredText.range(of: part, range: searchStart..<loweredText.endIndex) else {
                    return false
                }
                searchStart = found.upperBound
            }
        }
        return true
    }
}
