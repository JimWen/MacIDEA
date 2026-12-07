import Foundation

/// macOS-only tool discovery.  It is deliberately a read-only adapter: it
/// checks known locations and environment variables but never invokes a
/// package manager or installs anything on the user's behalf.
struct MacRuntimeToolDiscovery: RuntimeToolDiscovery {
    private let homeDirectoryURL: URL
    private let resourceDirectoryURL: URL?
    private let isExecutable: @Sendable (URL) -> Bool

    init(
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        resourceDirectoryURL: URL? = Bundle.main.resourceURL,
        isExecutable: @escaping @Sendable (URL) -> Bool = {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    ) {
        self.homeDirectoryURL = homeDirectoryURL.standardizedFileURL
        self.resourceDirectoryURL = resourceDirectoryURL?.standardizedFileURL
        self.isExecutable = isExecutable
    }

    func candidates(
        for command: String,
        projectURL: URL?,
        environment: [String: String]
    ) -> [RuntimeToolCandidate] {
        candidates(
            for: command,
            projectURL: projectURL,
            searchDirectoryURL: nil,
            environment: environment
        )
    }

    func candidates(
        for command: String,
        projectURL: URL?,
        searchDirectoryURL: URL?,
        environment: [String: String]
    ) -> [RuntimeToolCandidate] {
        guard !command.isEmpty, !command.contains("/") else { return [] }
        var result: [RuntimeToolCandidate] = []
        var seen = Set<String>()

        func add(_ url: URL, source: RuntimeToolSource, detail: String? = nil) {
            let normalized = url.standardizedFileURL
            guard isExecutable(normalized),
                  seen.insert(normalized.path).inserted else { return }
            result.append(RuntimeToolCandidate(
                command: command,
                executableURL: normalized,
                source: source,
                detail: detail
            ))
        }

        if command == "jdtls", let resourceDirectoryURL {
            add(
                resourceDirectoryURL.appendingPathComponent("LanguageServers/jdtls/bin/jdtls"),
                source: .bundled,
                detail: "Bundled with MacIDEA"
            )
        }

        // Project-local toolchains are preferred because they are reproducible
        // and do not alter the user's global environment.
        if let projectURL {
            let root = projectURL.standardizedFileURL
            for relativePath in [
                ".macidea/toolchains/bin/\(command)",
                ".macidea/toolchains/\(command)",
                ".macidea/bin/\(command)"
            ] {
                add(root.appendingPathComponent(relativePath), source: .project, detail: relativePath)
            }
            if shouldSearchPythonVirtualEnvironment(for: command) {
                for relativeVenv in [".venv", "venv", ".env", "env"] {
                    add(
                        root.appendingPathComponent("\(relativeVenv)/bin/\(command)"),
                        source: .project,
                        detail: "\(relativeVenv)/bin/\(command)"
                    )
                }
            }
            if shouldSearchNodeUserBin(for: command) {
                for directory in nodeProjectSearchDirectories(
                    projectRoot: root,
                    searchDirectoryURL: searchDirectoryURL
                ) {
                    let relativeDir = relativePath(of: directory, inside: root)
                    let detail = relativeDir.isEmpty
                        ? "node_modules/.bin/\(command)"
                        : "\(relativeDir)/node_modules/.bin/\(command)"
                    add(
                        directory.appendingPathComponent("node_modules/.bin/\(command)"),
                        source: .project,
                        detail: detail
                    )
                }
            }
        }
        if shouldSearchPythonVirtualEnvironment(for: command),
           let virtualEnv = environment["VIRTUAL_ENV"],
           !virtualEnv.isEmpty {
            add(
                URL(fileURLWithPath: virtualEnv).appendingPathComponent("bin/\(command)"),
                source: .environment,
                detail: "VIRTUAL_ENV"
            )
        }

        // Go's own environment is authoritative when it is available.  Keep
        // the `go env`-derived GOROOT ahead of PATH so a project opened from
        // Finder resolves the same toolchain as a terminal session.
        if command == "go", let goRoot = environment["GOROOT"], !goRoot.isEmpty {
            add(
                URL(fileURLWithPath: goRoot).appendingPathComponent("bin/go"),
                source: .environment,
                detail: "go env GOROOT"
            )
        }
        if command == "go" {
            add(homeDirectoryURL.appendingPathComponent(".g/go/bin/go"), source: .environment, detail: "Go version manager")
            add(URL(fileURLWithPath: "/usr/local/go/bin/go"), source: .environment, detail: "Go SDK")
            let versions = homeDirectoryURL.appendingPathComponent(".g/versions")
            for root in (try? FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)) ?? [] {
                add(root.appendingPathComponent("bin/go"), source: .environment, detail: "Go \(root.lastPathComponent)")
            }
            let goPaths = (environment["GOPATH"] ?? homeDirectoryURL.appendingPathComponent("go").path).split(separator: ":")
            for path in goPaths {
                let cache = URL(fileURLWithPath: String(path)).appendingPathComponent("pkg/mod/golang.org")
                for root in (try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? [] where root.lastPathComponent.hasPrefix("toolchain@") {
                    add(root.appendingPathComponent("bin/go"), source: .environment, detail: "Go toolchain cache")
                }
            }
        }

        // An explicit per-tool override is useful for adapters distributed as
        // an archive or a standalone script.  It is still only inspected.
        for key in environmentKeys(for: command) {
            if let configured = environment[key],
               let url = configuredURL(configured, projectURL: projectURL) {
                add(url, source: .custom, detail: key)
            }
        }

        for directory in (environment["PATH"] ?? "").split(separator: ":") where !directory.isEmpty {
            let path = String(directory)
            let source: RuntimeToolSource = isHomebrewPath(path) ? .homebrew : .path
            add(
                URL(fileURLWithPath: path).appendingPathComponent(command),
                source: source,
                detail: source == .homebrew ? "PATH/Homebrew: \(path)" : "PATH: \(path)"
            )
        }

        if shouldSearchGoUserBin(for: command) {
            for directory in goUserBinDirectories(environment: environment) {
                add(
                    directory.appendingPathComponent(command),
                    source: .environment,
                    detail: "Go user bin: \(directory.path)"
                )
            }
        }

        if shouldSearchRustUserBin(for: command) {
            for directory in rustUserBinDirectories(environment: environment) {
                add(
                    directory.appendingPathComponent(command),
                    source: .environment,
                    detail: "Cargo user bin: \(directory.path)"
                )
            }
        }

        if shouldSearchNodeUserBin(for: command) {
            for entry in nodeManagerBinDirectories(environment: environment) {
                add(
                    entry.directory.appendingPathComponent(command),
                    source: .environment,
                    detail: entry.detail
                )
            }
        }

        let standardUserBin = homeDirectoryURL.appendingPathComponent(".local/bin")
        add(
            standardUserBin.appendingPathComponent(command),
            source: .environment,
            detail: "User local bin: \(standardUserBin.path)"
        )

        let homebrewRoots = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/opt/homebrew/opt/\(homebrewFormula(for: command))/bin",
            "/usr/local/opt/\(homebrewFormula(for: command))/bin"
        ]
        for root in homebrewRoots {
            add(
                URL(fileURLWithPath: root).appendingPathComponent(command),
                source: .homebrew,
                detail: root
            )
        }

        // Xcode and Command Line Tools may expose lldb-dap through xcrun even
        // when the GUI application's PATH does not include Developer/bin.
        if command == "lldb-dap" {
            add(
                homeDirectoryURL.appendingPathComponent(".swiftly/bin/lldb-dap"),
                source: .environment,
                detail: "Swiftly toolchain"
            )
            for url in [
                "/usr/bin/lldb-dap",
                "/Library/Developer/CommandLineTools/usr/bin/lldb-dap",
                "/Applications/Xcode.app/Contents/Developer/usr/bin/lldb-dap"
            ].map(URL.init(fileURLWithPath:)) {
                add(url, source: .xcode, detail: "Xcode toolchain")
            }
        }
        if command == "xcrun" {
            add(URL(fileURLWithPath: "/usr/bin/xcrun"), source: .xcode, detail: "Xcode toolchain lookup")
        }

        for directory in ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
            add(
                URL(fileURLWithPath: directory).appendingPathComponent(command),
                source: .system,
                detail: directory
            )
        }
        return result
    }

    func guidance(
        for command: String,
        projectURL: URL?,
        environment: [String: String]
    ) -> RuntimeToolGuidance {
        switch command {
        case "go", "dlv":
            return RuntimeToolGuidance(
                command: command,
                displayName: "Go toolchain",
                summary: "Go tooling (\(command)) was not found.",
                recovery: "Install Go, then install the missing tool with `go install` or add its bin directory to PATH."
            )
        case "python", "python3":
            return RuntimeToolGuidance(
                command: command,
                displayName: "Python toolchain",
                summary: "Python tooling (\(command)) was not found.",
                recovery: "Select a Python interpreter or virtual environment, install the provider there, and ensure its bin directory is on PATH."
            )
        case "node", "npm", "pnpm", "yarn", "bun", "bunx", "npx", "tsc", "tsx", "ts-node",
             "vitest", "jest", "js-debug-dap",
             "typescript-language-server", "vtsls",
             "vscode-html-language-server", "vscode-css-language-server",
             "prettier", "biome", "eslint":
            return RuntimeToolGuidance(
                command: command,
                displayName: "Node.js / Web toolchain",
                summary: "Node.js / Web tooling (\(command)) was not found.",
                recovery: "Install Node.js (or NVM/fnm/Volta/Bun) and the required package, then restart MacIDEA or add its bin directory to PATH."
            )
        case "cargo", "rustc", "lldb-dap":
            return RuntimeToolGuidance(
                command: command,
                displayName: "Rust/Xcode toolchain",
                summary: "Rust or debugger tooling (\(command)) was not found.",
                recovery: command == "lldb-dap"
                    ? "Install or select Xcode Command Line Tools, or configure an lldb-dap path explicitly."
                    : "Install Rust with rustup and ensure Cargo's bin directory is on PATH."
            )
        case "java-debug-adapter", "java-debug":
            return RuntimeToolGuidance(
                command: command,
                displayName: "Java Debug Adapter",
                summary: "A Java DAP adapter was not found.",
                recovery: "Reinstall MacIDEA's bundled Java language and Debug Adapter resources."
            )
        default:
            return RuntimeToolGuidance(
                command: command,
                summary: "\(command) was not found in the configured toolchain.",
                recovery: "Add its executable directory to PATH or configure a project-local toolchain."
            )
        }
    }

    private func configuredURL(_ value: String, projectURL: URL?) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        }
        return projectURL?.appendingPathComponent(trimmed)
    }

    private func environmentKeys(for command: String) -> [String] {
        let normalized = command
            .uppercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let suffix = String(normalized)
        return ["MACIDEA_\(suffix)_PATH", "MACIDEA_TOOL_\(suffix)_PATH"]
    }

    private func homebrewFormula(for command: String) -> String {
        switch command {
        case "dlv": "delve"
        case "tsx": "tsx"
        case "ts-node": "ts-node"
        case "cargo", "rustc": "rust"
        case "clangd": "llvm"
        case "lldb-dap": "llvm"
        default: command
        }
    }

    private func isHomebrewPath(_ path: String) -> Bool {
        path == "/opt/homebrew/bin"
            || path == "/usr/local/bin"
            || path.hasPrefix("/opt/homebrew/opt/")
            || path.hasPrefix("/usr/local/opt/")
    }

    private func goUserBinDirectories(environment: [String: String]) -> [URL] {
        var directories: [URL] = []
        if let goBin = configuredURL(environment["GOBIN"] ?? "", projectURL: nil) {
            directories.append(goBin)
        }
        for goPath in (environment["GOPATH"] ?? "").split(separator: ":") where !goPath.isEmpty {
            directories.append(URL(fileURLWithPath: String(goPath)).appendingPathComponent("bin"))
        }
        directories.append(homeDirectoryURL.appendingPathComponent("go/bin"))
        directories.append(homeDirectoryURL.appendingPathComponent(".go/bin"))
        return directories
    }

    private func shouldSearchGoUserBin(for command: String) -> Bool {
        switch command {
        case "dlv", "gofumpt", "goimports", "gomodifytags", "gopls", "staticcheck":
            return true
        default:
            return false
        }
    }

    private func shouldSearchRustUserBin(for command: String) -> Bool {
        switch command {
        case "cargo", "rustc", "rustup":
            return true
        default:
            return false
        }
    }

    private func shouldSearchPythonVirtualEnvironment(for command: String) -> Bool {
        switch command {
        case "python", "python3", "pytest", "basedpyright-langserver", "pyright-langserver":
            return true
        default:
            return false
        }
    }

    private func shouldSearchNodeUserBin(for command: String) -> Bool {
        switch command {
        case "node", "npm", "pnpm", "yarn", "bun", "bunx", "npx", "tsc", "tsx", "ts-node",
             "vitest", "jest", "js-debug-dap",
             "typescript-language-server", "vtsls",
             "vscode-html-language-server", "vscode-css-language-server",
             "prettier", "biome", "eslint":
            return true
        default:
            return false
        }
    }

    /// Node version managers (NVM, fnm, Volta, Bun) install binaries outside launchd's
    /// default GUI PATH. Enumerate them deterministically with newest semver first.
    private func nodeManagerBinDirectories(
        environment: [String: String]
    ) -> [(directory: URL, detail: String)] {
        var directories: [(URL, String)] = []
        let nvmRoot: URL
        if let configuredNVM = configuredURL(environment["NVM_DIR"] ?? "", projectURL: nil) {
            nvmRoot = configuredNVM.appendingPathComponent("versions/node", isDirectory: true)
        } else {
            nvmRoot = homeDirectoryURL.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        }
        for versionURL in sortedVersionDirectories(at: nvmRoot) {
            directories.append((
                versionURL.appendingPathComponent("bin", isDirectory: true),
                "NVM \(versionURL.lastPathComponent)"
            ))
        }

        var fnmRoots: [URL] = []
        if let configuredFNM = configuredURL(environment["FNM_DIR"] ?? "", projectURL: nil) {
            fnmRoots.append(configuredFNM.appendingPathComponent("node-versions", isDirectory: true))
        }
        fnmRoots.append(homeDirectoryURL.appendingPathComponent(".fnm/node-versions", isDirectory: true))
        fnmRoots.append(homeDirectoryURL.appendingPathComponent(".local/share/fnm/node-versions", isDirectory: true))
        fnmRoots.append(homeDirectoryURL.appendingPathComponent("Library/Application Support/fnm/node-versions", isDirectory: true))
        for fnmRoot in fnmRoots {
            for versionURL in sortedVersionDirectories(at: fnmRoot) {
                directories.append((
                    versionURL.appendingPathComponent("installation/bin", isDirectory: true),
                    "fnm \(versionURL.lastPathComponent)"
                ))
            }
        }

        let voltaRoot = configuredURL(environment["VOLTA_HOME"] ?? "", projectURL: nil)
            ?? homeDirectoryURL.appendingPathComponent(".volta", isDirectory: true)
        directories.append((voltaRoot.appendingPathComponent("bin", isDirectory: true), "Volta"))

        let bunRoot = configuredURL(environment["BUN_INSTALL"] ?? "", projectURL: nil)
            ?? homeDirectoryURL.appendingPathComponent(".bun", isDirectory: true)
        directories.append((bunRoot.appendingPathComponent("bin", isDirectory: true), "Bun"))

        return directories
    }

    private func sortedVersionDirectories(at root: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return entries.sorted { lhs, rhs in
            let left = parseSemver(lhs.lastPathComponent)
            let right = parseSemver(rhs.lastPathComponent)
            if left != right { return left > right }
            return lhs.lastPathComponent > rhs.lastPathComponent
        }
    }

    private func parseSemver(_ name: String) -> (Int, Int, Int) {
        let stripped = name.hasPrefix("v") || name.hasPrefix("V") ? String(name.dropFirst()) : name
        let core = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
        let parts = core.split(separator: ".").compactMap { Int($0) }
        return (
            parts.indices.contains(0) ? parts[0] : -1,
            parts.indices.contains(1) ? parts[1] : -1,
            parts.indices.contains(2) ? parts[2] : -1
        )
    }

    /// Walks ancestor directories from `searchDirectoryURL` up to `projectRoot`
    /// without escaping the workspace, so monorepo packages (e.g. `packages/foo`)
    /// resolve their own `node_modules/.bin` before workspace-root or global tools.
    /// When no `searchDirectoryURL` is provided (for example workspace-level LSP
    /// discovery), checks `projectRoot` first and then performs a bounded depth-2
    /// scan of non-hidden workspace subdirectories.
    private func nodeProjectSearchDirectories(
        projectRoot: URL,
        searchDirectoryURL: URL?
    ) -> [URL] {
        let root = projectRoot.standardizedFileURL
        guard let searchDirectoryURL else {
            return [root] + boundedNestedPackageDirectories(under: root)
        }

        let candidate = searchDirectoryURL.standardizedFileURL
        let effectiveRoot: URL
        var current: URL
        if candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") {
            effectiveRoot = root
            current = candidate
        } else {
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
            let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedCandidate.path == resolvedRoot.path
                || resolvedCandidate.path.hasPrefix(resolvedRoot.path + "/") else {
                return [root] + boundedNestedPackageDirectories(under: root)
            }
            effectiveRoot = resolvedRoot
            current = resolvedCandidate
        }

        var directories: [URL] = []
        var seen = Set<String>()
        var remainingSteps = 64
        while remainingSteps > 0 {
            remainingSteps -= 1
            if seen.insert(current.path).inserted {
                directories.append(current)
            }
            if current.path == effectiveRoot.path {
                break
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path || (!parent.path.hasPrefix(effectiveRoot.path + "/") && parent.path != effectiveRoot.path) {
                break
            }
            current = parent
        }
        if seen.insert(effectiveRoot.path).inserted {
            directories.append(effectiveRoot)
        }
        return directories
    }

    private func boundedNestedPackageDirectories(under projectRoot: URL) -> [URL] {
        let skippedNames: Set<String> = [
            "node_modules", ".git", ".build", ".swiftpm", "build", "dist", "out",
            "target", "vendor", "Pods", "DerivedData", "coverage", "__pycache__"
        ]
        let maxDirectories = 64
        var result: [URL] = []

        func childDirectories(of directory: URL) -> [URL] {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            return entries
                .filter { url in
                    let name = url.lastPathComponent
                    guard !name.hasPrefix("."), !skippedNames.contains(name) else { return false }
                    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                          values.isDirectory == true,
                          values.isSymbolicLink != true else {
                        return false
                    }
                    return true
                }
                .map(\.standardizedFileURL)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }

        let depthOne = childDirectories(of: projectRoot)
        for first in depthOne {
            guard result.count < maxDirectories else { return result }
            result.append(first)
        }
        for first in depthOne {
            guard result.count < maxDirectories else { return result }
            for second in childDirectories(of: first) {
                guard result.count < maxDirectories else { return result }
                result.append(second)
            }
        }
        return result
    }

    private func relativePath(of directory: URL, inside root: URL) -> String {
        let dirPath = directory.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        if dirPath == rootPath { return "" }
        if dirPath.hasPrefix(rootPath + "/") {
            return String(dirPath.dropFirst(rootPath.count + 1))
        }
        let resolvedDirPath = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedRootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedDirPath == resolvedRootPath { return "" }
        if resolvedDirPath.hasPrefix(resolvedRootPath + "/") {
            return String(resolvedDirPath.dropFirst(resolvedRootPath.count + 1))
        }
        return ""
    }

    /// rustup installs its proxies into `$CARGO_HOME/bin`, which defaults to
    /// `~/.cargo/bin`. GUI applications inherit launchd's PATH, which does not
    /// include that directory even when the user's interactive shell does.
    private func rustUserBinDirectories(environment: [String: String]) -> [URL] {
        var directories: [URL] = []
        if let cargoHome = configuredURL(environment["CARGO_HOME"] ?? "", projectURL: nil) {
            directories.append(cargoHome.appendingPathComponent("bin"))
        }
        directories.append(homeDirectoryURL.appendingPathComponent(".cargo/bin"))
        return directories
    }
}
