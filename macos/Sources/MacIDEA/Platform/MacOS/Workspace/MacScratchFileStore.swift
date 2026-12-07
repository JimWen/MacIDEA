import Foundation

enum ScratchFileLanguage: String, CaseIterable, Identifiable, Sendable {
    case go
    case rust
    case python
    case typescript
    case sql
    case json
    case yaml
    case markdown
    case shell
    case text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .go: "Go"
        case .rust: "Rust"
        case .python: "Python"
        case .typescript: "TypeScript"
        case .sql: "SQL"
        case .json: "JSON"
        case .yaml: "YAML"
        case .markdown: "Markdown"
        case .shell: "Shell Script"
        case .text: "Plain Text"
        }
    }

    var fileExtension: String {
        switch self {
        case .go: "go"
        case .rust: "rs"
        case .python: "py"
        case .typescript: "ts"
        case .sql: "sql"
        case .json: "json"
        case .yaml: "yaml"
        case .markdown: "md"
        case .shell: "sh"
        case .text: "txt"
        }
    }

    var starterContent: String {
        switch self {
        case .go: "package main\n\nimport \"fmt\"\n\nfunc main() {\n\tfmt.Println(\"hello\")\n}\n"
        case .rust: "fn main() {\n    println!(\"hello\");\n}\n"
        case .python: "def main() -> None:\n    print(\"hello\")\n\n\nif __name__ == \"__main__\":\n    main()\n"
        case .typescript: "export function main(): void {\n  console.log(\"hello\");\n}\n"
        case .sql: "-- Scratch SQL\nSELECT 1;\n"
        case .json: "{\n  \n}\n"
        case .yaml: "# Scratch YAML\n"
        case .markdown: "# Scratch Notes\n\n"
        case .shell: "#!/usr/bin/env bash\nset -euo pipefail\n\n"
        case .text: ""
        }
    }
}

/// Manages persistent scratch files stored under Application Support without
/// polluting the active Git workspace.
final class MacScratchFileStore: @unchecked Sendable {
    static let shared = MacScratchFileStore()

    private let directoryProvider: @Sendable () -> URL

    init(directoryProvider: @escaping @Sendable () -> URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("MacIDEA/Scratches", isDirectory: true)
    }) {
        self.directoryProvider = directoryProvider
    }

    func scratchesDirectory() -> URL {
        directoryProvider().standardizedFileURL
    }

    func createScratchFile(language: ScratchFileLanguage) throws -> URL {
        let directory = scratchesDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var index = 1
        while index < 10_000 {
            let name = "scratch_\(index).\(language.fileExtension)"
            let candidate = directory.appendingPathComponent(name).standardizedFileURL
            if !FileManager.default.fileExists(atPath: candidate.path) {
                try Data(language.starterContent.utf8).write(to: candidate, options: .atomic)
                return candidate
            }
            index += 1
        }
        let fallback = directory.appendingPathComponent(
            "scratch_\(UUID().uuidString.prefix(8)).\(language.fileExtension)"
        ).standardizedFileURL
        try Data(language.starterContent.utf8).write(to: fallback, options: .atomic)
        return fallback
    }

    func listScratchFiles() -> [URL] {
        let directory = scratchesDirectory()
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate > rDate
            }
    }
}
