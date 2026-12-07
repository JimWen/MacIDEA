import Foundation

/// Package manager used by a JavaScript / TypeScript / Web workspace.
public enum WebPackageManager: String, CaseIterable, Codable, Equatable, Sendable {
    case pnpm
    case yarn
    case bun
    case npm

    public var executableName: String { rawValue }

    /// Arguments to invoke a named script from `package.json`.
    public func runScriptArguments(_ scriptName: String, extraArguments: [String] = []) -> [String] {
        switch self {
        case .npm:
            if extraArguments.isEmpty {
                return ["run", scriptName]
            }
            return ["run", scriptName, "--"] + extraArguments
        case .pnpm:
            return ["run", scriptName] + extraArguments
        case .yarn:
            return [scriptName] + extraArguments
        case .bun:
            return ["run", scriptName] + extraArguments
        }
    }

    /// Executable and leading arguments to run a locally installed binary (e.g. `vitest`, `jest`, `tsc`, `prettier`).
    /// Never delegates to `npx` or `bunx`, which can query the package registry and execute unpinned external code.
    public func execBinaryCommand(_ binary: String, arguments: [String] = []) -> (executable: String, arguments: [String]) {
        switch self {
        case .pnpm:
            return ("pnpm", ["exec", binary] + arguments)
        case .yarn:
            return ("yarn", [binary] + arguments)
        case .bun, .npm:
            return (binary, arguments)
        }
    }

    /// Arguments to execute the project's configured `package.json` `test` script.
    /// Bun uses `bun run test` because bare `bun test` invokes Bun's built-in test runner
    /// and bypasses `package.json`'s `"scripts.test"`.
    public func defaultTestArguments(relativeFilePath: String? = nil) -> [String] {
        guard let relativeFilePath, !relativeFilePath.isEmpty else {
            return self == .bun ? ["run", "test"] : ["test"]
        }
        switch self {
        case .npm:
            return ["test", "--", relativeFilePath]
        case .pnpm, .yarn:
            return ["test", relativeFilePath]
        case .bun:
            return ["run", "test", relativeFilePath]
        }
    }
}

/// Formatter / linter detected in a Web workspace.
public enum WebFormatterTool: String, CaseIterable, Codable, Equatable, Sendable {
    case biome
    case prettier
    case eslint

    public var executableName: String { rawValue }

    public func checkArguments(paths: [String] = ["."]) -> [String] {
        let targets = paths.isEmpty ? ["."] : paths
        switch self {
        case .biome:
            return ["check"] + targets
        case .prettier:
            return ["--check"] + targets
        case .eslint:
            return targets
        }
    }

    public func formatArguments(paths: [String] = ["."]) -> [String] {
        let targets = paths.isEmpty ? ["."] : paths
        switch self {
        case .biome:
            return ["check", "--write"] + targets
        case .prettier:
            return ["--write"] + targets
        case .eslint:
            return ["--fix"] + targets
        }
    }
}

/// Test framework resolved for a Web / Node.js / TypeScript workspace.
public enum WebTestFramework: String, CaseIterable, Codable, Equatable, Sendable {
    case vitest
    case jest
    case bunTest = "bun"
    case nodeTest = "node-test"
    case packageScript = "package-script"
}

/// Discovery source classification for resolved Web toolchain executables.
public enum WebToolSource: String, Codable, Equatable, Sendable {
    case projectLocal
    case path
    case nvm
    case fnm
    case volta
    case bun
    case homebrew
    case system
}

/// A discovered Web/Node/TypeScript executable candidate.
public struct WebToolCandidate: Equatable, Sendable {
    public let tool: String
    public let executablePath: String
    public let source: WebToolSource
    public let versionHint: String?

    public init(
        tool: String,
        executablePath: String,
        source: WebToolSource,
        versionHint: String? = nil
    ) {
        self.tool = tool
        self.executablePath = executablePath
        self.source = source
        self.versionHint = versionHint
    }
}

/// Summary of discovered Web stack binaries for a workspace and environment.
public struct WebToolchainSnapshot: Equatable, Sendable {
    public let node: WebToolCandidate?
    public let npm: WebToolCandidate?
    public let pnpm: WebToolCandidate?
    public let yarn: WebToolCandidate?
    public let bun: WebToolCandidate?
    public let npx: WebToolCandidate?
    public let tsc: WebToolCandidate?
    public let tsx: WebToolCandidate?
    public let tsNode: WebToolCandidate?
    public let typescriptLanguageServer: WebToolCandidate?
    public let htmlLanguageServer: WebToolCandidate?
    public let cssLanguageServer: WebToolCandidate?
    public let formatters: [WebFormatterTool: WebToolCandidate]

    public init(
        node: WebToolCandidate? = nil,
        npm: WebToolCandidate? = nil,
        pnpm: WebToolCandidate? = nil,
        yarn: WebToolCandidate? = nil,
        bun: WebToolCandidate? = nil,
        npx: WebToolCandidate? = nil,
        tsc: WebToolCandidate? = nil,
        tsx: WebToolCandidate? = nil,
        tsNode: WebToolCandidate? = nil,
        typescriptLanguageServer: WebToolCandidate? = nil,
        htmlLanguageServer: WebToolCandidate? = nil,
        cssLanguageServer: WebToolCandidate? = nil,
        formatters: [WebFormatterTool: WebToolCandidate] = [:]
    ) {
        self.node = node
        self.npm = npm
        self.pnpm = pnpm
        self.yarn = yarn
        self.bun = bun
        self.npx = npx
        self.tsc = tsc
        self.tsx = tsx
        self.tsNode = tsNode
        self.typescriptLanguageServer = typescriptLanguageServer
        self.htmlLanguageServer = htmlLanguageServer
        self.cssLanguageServer = cssLanguageServer
        self.formatters = formatters
    }

    public func candidate(for packageManager: WebPackageManager) -> WebToolCandidate? {
        switch packageManager {
        case .npm: npm
        case .pnpm: pnpm
        case .yarn: yarn
        case .bun: bun
        }
    }
}

/// Pure, injectable Node.js / TypeScript / Package Manager / LSP / Formatter discovery.
///
/// Never performs direct filesystem or subprocess calls inside the plugin target:
/// callers (the host runtime adapter or deterministic unit tests) inject environment,
/// home directory, executable checks, and directory listing closures.
public struct WebToolchainDiscovery: Sendable {
    public static let knownWebTools: [String] = [
        "node", "npm", "pnpm", "yarn", "bun", "bunx", "npx", "tsc", "tsx", "ts-node",
        "vitest", "jest", "js-debug-dap",
        "typescript-language-server", "vtsls",
        "vscode-html-language-server", "vscode-css-language-server",
        "prettier", "biome", "eslint"
    ]

    private let environment: [String: String]
    private let homeDirectoryPath: String
    private let isExecutable: @Sendable (String) -> Bool
    private let directoryEntries: @Sendable (String) -> [String]

    public init(
        environment: [String: String] = [:],
        homeDirectoryPath: String = "",
        isExecutable: @escaping @Sendable (String) -> Bool,
        directoryEntries: @escaping @Sendable (String) -> [String] = { _ in [] }
    ) {
        self.environment = environment
        self.homeDirectoryPath = Self.trimTrailingSlashes(homeDirectoryPath)
        self.isExecutable = isExecutable
        self.directoryEntries = directoryEntries
    }

    /// Returns all executable candidates for `tool` in deterministic priority order:
    /// project `node_modules/.bin`, PATH, NVM, FNM, Volta, Bun, Homebrew, and system directories.
    public func candidates(
        for tool: String,
        workspacePath: String? = nil
    ) -> [WebToolCandidate] {
        let normalizedTool = tool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTool.isEmpty,
              !normalizedTool.contains("/"),
              !normalizedTool.contains("\\"),
              !normalizedTool.contains("\0") else {
            return []
        }

        var results: [WebToolCandidate] = []
        var seen = Set<String>()

        func appendIfExecutable(_ rawPath: String, source: WebToolSource, versionHint: String? = nil) {
            let normalized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard isExecutable(normalized), seen.insert(normalized).inserted else { return }
            results.append(WebToolCandidate(
                tool: normalizedTool,
                executablePath: normalized,
                source: source,
                versionHint: versionHint
            ))
        }

        // 1. Project-local node_modules/.bin has highest reproducibility priority.
        if let workspacePath, !workspacePath.isEmpty {
            let root = Self.trimTrailingSlashes(workspacePath)
            appendIfExecutable("\(root)/node_modules/.bin/\(normalizedTool)", source: .projectLocal)
        }

        // 2. PATH entries in configured order.
        for entry in (environment["PATH"] ?? "").split(separator: ":") where !entry.isEmpty {
            let dir = Self.trimTrailingSlashes(String(entry))
            let source = Self.classifyPathDirectory(dir)
            appendIfExecutable("\(dir)/\(normalizedTool)", source: source)
        }

        // 3. Version managers relative to the caller-supplied home directory (no hardcoded user paths).
        if !homeDirectoryPath.isEmpty {
            let nvmRoot: String
            if let nvmDir = environment["NVM_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !nvmDir.isEmpty {
                nvmRoot = "\(Self.trimTrailingSlashes(nvmDir))/versions/node"
            } else {
                nvmRoot = "\(homeDirectoryPath)/.nvm/versions/node"
            }
            for version in Self.sortedVersionNames(directoryEntries(nvmRoot)) {
                appendIfExecutable("\(nvmRoot)/\(version)/bin/\(normalizedTool)", source: .nvm, versionHint: version)
            }

            let fnmRoots = Self.fnmVersionRoots(
                environment: environment,
                homeDirectoryPath: homeDirectoryPath
            )
            for fnmRoot in fnmRoots {
                for version in Self.sortedVersionNames(directoryEntries(fnmRoot)) {
                    appendIfExecutable(
                        "\(fnmRoot)/\(version)/installation/bin/\(normalizedTool)",
                        source: .fnm,
                        versionHint: version
                    )
                }
            }

            let voltaHome = environment["VOLTA_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let voltaBin = (voltaHome?.isEmpty == false ? Self.trimTrailingSlashes(voltaHome!) : "\(homeDirectoryPath)/.volta") + "/bin"
            appendIfExecutable("\(voltaBin)/\(normalizedTool)", source: .volta)

            let bunInstall = environment["BUN_INSTALL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let bunBin = (bunInstall?.isEmpty == false ? Self.trimTrailingSlashes(bunInstall!) : "\(homeDirectoryPath)/.bun") + "/bin"
            appendIfExecutable("\(bunBin)/\(normalizedTool)", source: .bun)
        }

        // 4. Homebrew prefixes (Apple Silicon and Intel).
        for homebrewBin in ["/opt/homebrew/bin", "/usr/local/bin"] {
            appendIfExecutable("\(homebrewBin)/\(normalizedTool)", source: .homebrew)
        }

        // 5. System bin fallback.
        appendIfExecutable("/usr/bin/\(normalizedTool)", source: .system)

        return results
    }

    public func resolveFirst(
        among tools: [String],
        workspacePath: String? = nil
    ) -> WebToolCandidate? {
        for tool in tools {
            if let match = candidates(for: tool, workspacePath: workspacePath).first {
                return match
            }
        }
        return nil
    }

    public func discoverSnapshot(workspacePath: String? = nil) -> WebToolchainSnapshot {
        var formatters: [WebFormatterTool: WebToolCandidate] = [:]
        for tool in WebFormatterTool.allCases {
            if let candidate = candidates(for: tool.executableName, workspacePath: workspacePath).first {
                formatters[tool] = candidate
            }
        }
        return WebToolchainSnapshot(
            node: candidates(for: "node", workspacePath: workspacePath).first,
            npm: candidates(for: "npm", workspacePath: workspacePath).first,
            pnpm: candidates(for: "pnpm", workspacePath: workspacePath).first,
            yarn: candidates(for: "yarn", workspacePath: workspacePath).first,
            bun: candidates(for: "bun", workspacePath: workspacePath).first,
            npx: candidates(for: "npx", workspacePath: workspacePath).first,
            tsc: candidates(for: "tsc", workspacePath: workspacePath).first,
            tsx: candidates(for: "tsx", workspacePath: workspacePath).first,
            tsNode: candidates(for: "ts-node", workspacePath: workspacePath).first,
            typescriptLanguageServer: resolveFirst(
                among: ["typescript-language-server", "vtsls"],
                workspacePath: workspacePath
            ),
            htmlLanguageServer: candidates(for: "vscode-html-language-server", workspacePath: workspacePath).first,
            cssLanguageServer: candidates(for: "vscode-css-language-server", workspacePath: workspacePath).first,
            formatters: formatters
        )
    }

    /// Parses semantic version tuples (e.g. `v22.17.1` -> `(22, 17, 1)`) and sorts descending
    /// so the newest installed Node runtime is selected ahead of older versions.
    public static func sortedVersionNames(_ names: [String]) -> [String] {
        names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix(".") }
            .sorted { lhs, rhs in
                let left = parseSemverTuple(lhs)
                let right = parseSemverTuple(rhs)
                if left != right {
                    return left > right
                }
                return lhs > rhs
            }
    }

    private static func parseSemverTuple(_ value: String) -> (Int, Int, Int) {
        let cleaned = value.hasPrefix("v") || value.hasPrefix("V") ? String(value.dropFirst()) : value
        let core = cleaned.split(separator: "-", maxSplits: 1).first.map(String.init) ?? cleaned
        let parts = core.split(separator: ".").compactMap { Int($0) }
        return (
            parts.indices.contains(0) ? parts[0] : -1,
            parts.indices.contains(1) ? parts[1] : -1,
            parts.indices.contains(2) ? parts[2] : -1
        )
    }

    private static func fnmVersionRoots(
        environment: [String: String],
        homeDirectoryPath: String
    ) -> [String] {
        var roots: [String] = []
        if let fnmDir = environment["FNM_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fnmDir.isEmpty {
            roots.append("\(trimTrailingSlashes(fnmDir))/node-versions")
        }
        roots.append("\(homeDirectoryPath)/.fnm/node-versions")
        roots.append("\(homeDirectoryPath)/.local/share/fnm/node-versions")
        roots.append("\(homeDirectoryPath)/Library/Application Support/fnm/node-versions")
        return roots
    }

    private static func classifyPathDirectory(_ dir: String) -> WebToolSource {
        if dir == "/opt/homebrew/bin" || dir == "/usr/local/bin"
            || dir.hasPrefix("/opt/homebrew/opt/") || dir.hasPrefix("/usr/local/opt/") {
            return .homebrew
        }
        if dir.contains("/.nvm/") { return .nvm }
        if dir.contains("/fnm/") || dir.contains("/.fnm/") { return .fnm }
        if dir.contains("/.volta/") { return .volta }
        if dir.contains("/.bun/") { return .bun }
        return .path
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}
