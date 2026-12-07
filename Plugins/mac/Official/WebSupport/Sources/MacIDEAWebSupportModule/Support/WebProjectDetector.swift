import Foundation
import MacIDEACoreContracts

/// A script entry parsed from `package.json`'s `"scripts"` map.
public struct WebPackageScript: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let command: String
    public let isTestScript: Bool
    public let isBuildScript: Bool
    public let isDevScript: Bool
    public let isLintOrFormatScript: Bool

    public init(name: String, command: String) {
        self.id = "script:\(name)"
        self.name = name
        self.command = command
        let lowerName = name.lowercased()
        let lowerCmd = command.lowercased()
        self.isTestScript = lowerName == "test"
            || lowerName.hasPrefix("test:")
            || lowerName.hasSuffix(":test")
            || lowerCmd.contains("vitest")
            || lowerCmd.contains("jest")
            || lowerCmd.contains("node --test")
            || lowerCmd.contains("bun test")
        self.isBuildScript = lowerName == "build"
            || lowerName.hasPrefix("build:")
            || lowerName == "typecheck"
            || lowerName == "type-check"
        self.isDevScript = lowerName == "dev"
            || lowerName == "start"
            || lowerName == "serve"
            || lowerName.hasPrefix("dev:")
        self.isLintOrFormatScript = lowerName.contains("lint")
            || lowerName.contains("format")
            || lowerName == "fmt"
            || lowerCmd.contains("prettier")
            || lowerCmd.contains("biome")
            || lowerCmd.contains("eslint")
    }
}

/// Structured manifest parsed from `package.json`.
public struct WebPackageManifest: Equatable, Sendable {
    public let name: String?
    public let version: String?
    public let moduleType: String?
    public let packageManagerField: String?
    public let scripts: [WebPackageScript]
    public let dependencies: Set<String>
    public let devDependencies: Set<String>
    public let workspaces: [String]

    public var allDependencies: Set<String> {
        dependencies.union(devDependencies)
    }

    public init(
        name: String? = nil,
        version: String? = nil,
        moduleType: String? = nil,
        packageManagerField: String? = nil,
        scripts: [WebPackageScript] = [],
        dependencies: Set<String> = [],
        devDependencies: Set<String> = [],
        workspaces: [String] = []
    ) {
        self.name = name
        self.version = version
        self.moduleType = moduleType
        self.packageManagerField = packageManagerField
        self.scripts = scripts.sorted { $0.name < $1.name }
        self.dependencies = dependencies
        self.devDependencies = devDependencies
        self.workspaces = workspaces
    }
}

/// Summary extracted from `tsconfig.json` or `jsconfig.json`.
public struct WebTSConfigSummary: Equatable, Sendable {
    public let configFileName: String
    public let target: String?
    public let module: String?
    public let moduleResolution: String?
    public let jsx: String?
    public let strict: Bool?
    public let noEmit: Bool?
    public let rootDir: String?
    public let outDir: String?
    public let extendsPath: String?

    public var isTypeScriptProject: Bool {
        configFileName.lowercased().contains("tsconfig")
    }

    public init(
        configFileName: String,
        target: String? = nil,
        module: String? = nil,
        moduleResolution: String? = nil,
        jsx: String? = nil,
        strict: Bool? = nil,
        noEmit: Bool? = nil,
        rootDir: String? = nil,
        outDir: String? = nil,
        extendsPath: String? = nil
    ) {
        self.configFileName = configFileName
        self.target = target
        self.module = module
        self.moduleResolution = moduleResolution
        self.jsx = jsx
        self.strict = strict
        self.noEmit = noEmit
        self.rootDir = rootDir
        self.outDir = outDir
        self.extendsPath = extendsPath
    }
}

/// Executable launch descriptor for a `package.json` script.
public struct WebScriptExecutionPlan: Equatable, Identifiable, Sendable {
    public let id: String
    public let scriptName: String
    public let rawCommand: String
    public let packageManager: WebPackageManager
    public let launchPlan: LanguageRunExtensionPlan

    public init(
        scriptName: String,
        rawCommand: String,
        packageManager: WebPackageManager,
        launchPlan: LanguageRunExtensionPlan
    ) {
        self.id = "web:script:\(scriptName)"
        self.scriptName = scriptName
        self.rawCommand = rawCommand
        self.packageManager = packageManager
        self.launchPlan = launchPlan
    }
}

/// Complete static analysis of a Web / Node.js / TypeScript workspace.
public struct WebProjectSnapshot: Equatable, Sendable {
    public let hasPackageJSON: Bool
    public let hasTSConfig: Bool
    public let hasJSConfig: Bool
    public let hasPNPMWorkspace: Bool
    public let hasViteConfig: Bool
    public let hasNextConfig: Bool
    public let hasIndexHTML: Bool
    public let packageManager: WebPackageManager
    public let testFramework: WebTestFramework
    public let detectedFormatters: [WebFormatterTool]
    public let packageManifest: WebPackageManifest?
    public let tsConfig: WebTSConfigSummary?

    public var isWebProject: Bool {
        hasPackageJSON || hasTSConfig || hasJSConfig || hasPNPMWorkspace
            || hasViteConfig || hasNextConfig || hasIndexHTML
    }

    public var isMonorepo: Bool {
        hasPNPMWorkspace || !(packageManifest?.workspaces.isEmpty ?? true)
    }

    public init(
        hasPackageJSON: Bool,
        hasTSConfig: Bool,
        hasJSConfig: Bool,
        hasPNPMWorkspace: Bool,
        hasViteConfig: Bool,
        hasNextConfig: Bool,
        hasIndexHTML: Bool,
        packageManager: WebPackageManager,
        testFramework: WebTestFramework,
        detectedFormatters: [WebFormatterTool],
        packageManifest: WebPackageManifest?,
        tsConfig: WebTSConfigSummary?
    ) {
        self.hasPackageJSON = hasPackageJSON
        self.hasTSConfig = hasTSConfig
        self.hasJSConfig = hasJSConfig
        self.hasPNPMWorkspace = hasPNPMWorkspace
        self.hasViteConfig = hasViteConfig
        self.hasNextConfig = hasNextConfig
        self.hasIndexHTML = hasIndexHTML
        self.packageManager = packageManager
        self.testFramework = testFramework
        self.detectedFormatters = detectedFormatters
        self.packageManifest = packageManifest
        self.tsConfig = tsConfig
    }

    /// Projects all `package.json` scripts into runnable plans bound to the detected package manager.
    public func scriptExecutionPlans(
        workingDirectory: String = ".",
        environment: [String: String] = [:]
    ) -> [WebScriptExecutionPlan] {
        guard let scripts = packageManifest?.scripts else { return [] }
        return scripts.map { script in
            WebScriptExecutionPlan(
                scriptName: script.name,
                rawCommand: script.command,
                packageManager: packageManager,
                launchPlan: LanguageRunExtensionPlan(
                    executable: .command(packageManager.executableName),
                    arguments: packageManager.runScriptArguments(script.name),
                    workingDirectory: workingDirectory,
                    environment: environment
                )
            )
        }
    }
}

public enum WebProjectParsingError: Error, Equatable, LocalizedError, Sendable {
    case invalidUTF8
    case invalidJSONRoot

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            "Configuration file is not valid UTF-8."
        case .invalidJSONRoot:
            "Expected a top-level JSON object."
        }
    }
}

/// Deterministic project, lockfile, script, formatter, and config detector for Web workspaces.
public enum WebProjectDetector {
    public static let recognizedProjectFileNames: [String] = [
        "index.html",
        "jsconfig.json",
        "next.config.cjs",
        "next.config.js",
        "next.config.mjs",
        "next.config.ts",
        "package.json",
        "pnpm-workspace.yaml",
        "tsconfig.json",
        "vite.config.cjs",
        "vite.config.js",
        "vite.config.mjs",
        "vite.config.mts",
        "vite.config.ts"
    ]

    public static func detect(
        relativeProjectFilePaths: [String],
        packageJSONData: Data? = nil,
        tsConfigData: Data? = nil,
        tsConfigFileName: String = "tsconfig.json"
    ) -> WebProjectSnapshot {
        let normalizedNames = Set(relativeProjectFilePaths.map { path in
            path.split(separator: "/").last.map { String($0).lowercased() } ?? ""
        })
        let rootFileNames = Set(relativeProjectFilePaths.compactMap { path -> String? in
            let parts = path.split(separator: "/")
            guard parts.count == 1 else { return nil }
            return String(parts[0]).lowercased()
        })

        let manifest = packageJSONData.flatMap { try? parsePackageJSON($0) }
        let tsConfig = tsConfigData.flatMap { try? parseTSConfig($0, fileName: tsConfigFileName) }

        let hasPackageJSON = normalizedNames.contains("package.json") || manifest != nil
        let hasTSConfig = normalizedNames.contains("tsconfig.json") || (tsConfig?.isTypeScriptProject == true)
        let hasJSConfig = normalizedNames.contains("jsconfig.json")
        let hasPNPMWorkspace = normalizedNames.contains("pnpm-workspace.yaml")
        let hasViteConfig = normalizedNames.contains { $0.hasPrefix("vite.config.") }
        let hasNextConfig = normalizedNames.contains { $0.hasPrefix("next.config.") }
        let hasIndexHTML = normalizedNames.contains("index.html")

        let packageManager = detectPackageManager(
            rootFileNames: rootFileNames,
            allFileNames: normalizedNames,
            packageManifest: manifest
        )
        let testFramework = detectTestFramework(
            allFileNames: normalizedNames,
            packageManager: packageManager,
            packageManifest: manifest
        )
        let formatters = detectFormatters(
            allFileNames: normalizedNames,
            packageManifest: manifest
        )

        return WebProjectSnapshot(
            hasPackageJSON: hasPackageJSON,
            hasTSConfig: hasTSConfig,
            hasJSConfig: hasJSConfig,
            hasPNPMWorkspace: hasPNPMWorkspace,
            hasViteConfig: hasViteConfig,
            hasNextConfig: hasNextConfig,
            hasIndexHTML: hasIndexHTML,
            packageManager: packageManager,
            testFramework: testFramework,
            detectedFormatters: formatters,
            packageManifest: manifest,
            tsConfig: tsConfig
        )
    }

    /// Selects package manager deterministically from lockfiles first, then `packageManager` field,
    /// then workspace config, defaulting to `npm`.
    public static func detectPackageManager(
        relativeProjectFilePaths: [String],
        packageManifest: WebPackageManifest? = nil
    ) -> WebPackageManager {
        let allFileNames = Set(relativeProjectFilePaths.map { path in
            path.split(separator: "/").last.map { String($0).lowercased() } ?? ""
        })
        let rootFileNames = Set(relativeProjectFilePaths.compactMap { path -> String? in
            let parts = path.split(separator: "/")
            guard parts.count == 1 else { return nil }
            return String(parts[0]).lowercased()
        })
        return detectPackageManager(
            rootFileNames: rootFileNames,
            allFileNames: allFileNames,
            packageManifest: packageManifest
        )
    }

    private static func detectPackageManager(
        rootFileNames: Set<String>,
        allFileNames: Set<String>,
        packageManifest: WebPackageManifest?
    ) -> WebPackageManager {
        // Explicit `package.json` `packageManager` field takes strict precedence
        // (matching Corepack and Rust Core's `detectors/npm.rs` `manager_for`).
        if let field = packageManifest?.packageManagerField?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if field.hasPrefix("pnpm@") || field == "pnpm" { return .pnpm }
            if field.hasPrefix("yarn@") || field == "yarn" { return .yarn }
            if field.hasPrefix("bun@") || field == "bun" { return .bun }
            if field.hasPrefix("npm@") || field == "npm" { return .npm }
        }
        if let rootPM = packageManagerFromLockfiles(rootFileNames) {
            return rootPM
        }
        if let anyPM = packageManagerFromLockfiles(allFileNames) {
            return anyPM
        }
        if allFileNames.contains("pnpm-workspace.yaml") {
            return .pnpm
        }
        return .npm
    }

    /// Lockfile precedence matching Rust Core's `detectors/npm.rs` `MANAGERS` table:
    /// Bun (`bun.lockb`/`bun.lock`) -> pnpm -> yarn -> npm.
    private static func packageManagerFromLockfiles(_ names: Set<String>) -> WebPackageManager? {
        if names.contains("bun.lockb") || names.contains("bun.lock") { return .bun }
        if names.contains("pnpm-lock.yaml") { return .pnpm }
        if names.contains("yarn.lock") { return .yarn }
        if names.contains("package-lock.json") || names.contains("npm-shrinkwrap.json") { return .npm }
        return nil
    }

    public static func detectTestFramework(
        allFileNames: Set<String>,
        packageManager: WebPackageManager,
        packageManifest: WebPackageManifest?
    ) -> WebTestFramework {
        let deps = packageManifest?.allDependencies ?? []
        let testScriptCommand = packageManifest?.scripts
            .first(where: { $0.name == "test" })?.command.lowercased() ?? ""

        if deps.contains("vitest")
            || allFileNames.contains(where: { $0.hasPrefix("vitest.config.") })
            || testScriptCommand.contains("vitest") {
            return .vitest
        }
        if deps.contains("jest")
            || allFileNames.contains(where: { $0.hasPrefix("jest.config.") })
            || testScriptCommand.contains("jest") {
            return .jest
        }
        if testScriptCommand.contains("bun test") {
            return .bunTest
        }
        if testScriptCommand.contains("node --test") {
            return .nodeTest
        }
        if !testScriptCommand.isEmpty {
            return .packageScript
        }
        if packageManager == .bun {
            return .bunTest
        }
        return .nodeTest
    }

    public static func detectFormatters(
        allFileNames: Set<String>,
        packageManifest: WebPackageManifest?
    ) -> [WebFormatterTool] {
        let deps = packageManifest?.allDependencies ?? []
        var found: [WebFormatterTool] = []

        if deps.contains("@biomejs/biome")
            || allFileNames.contains("biome.json")
            || allFileNames.contains("biome.jsonc") {
            found.append(.biome)
        }
        if deps.contains("prettier")
            || allFileNames.contains(where: { $0.hasPrefix(".prettierrc") || $0.hasPrefix("prettier.config.") }) {
            found.append(.prettier)
        }
        if deps.contains("eslint")
            || allFileNames.contains(where: { $0.hasPrefix("eslint.config.") || $0.hasPrefix(".eslintrc") }) {
            found.append(.eslint)
        }
        return found
    }

    public static func parsePackageJSON(_ data: Data) throws -> WebPackageManifest {
        let rawObject = try JSONSerialization.jsonObject(with: data, options: [])
        guard let root = rawObject as? [String: Any] else {
            throw WebProjectParsingError.invalidJSONRoot
        }

        let name = root["name"] as? String
        let version = root["version"] as? String
        let moduleType = root["type"] as? String
        let packageManagerField = root["packageManager"] as? String

        var scripts: [WebPackageScript] = []
        if let rawScripts = root["scripts"] as? [String: Any] {
            for (scriptName, value) in rawScripts {
                guard let command = value as? String,
                      !scriptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                scripts.append(WebPackageScript(name: scriptName, command: command))
            }
        }

        let dependencies = Set((root["dependencies"] as? [String: Any]).map { Array($0.keys) } ?? [])
        let devDependencies = Set((root["devDependencies"] as? [String: Any]).map { Array($0.keys) } ?? [])

        var workspaces: [String] = []
        if let array = root["workspaces"] as? [String] {
            workspaces = array
        } else if let obj = root["workspaces"] as? [String: Any],
                  let packages = obj["packages"] as? [String] {
            workspaces = packages
        }

        return WebPackageManifest(
            name: name,
            version: version,
            moduleType: moduleType,
            packageManagerField: packageManagerField,
            scripts: scripts,
            dependencies: dependencies,
            devDependencies: devDependencies,
            workspaces: workspaces
        )
    }

    public static func parseTSConfig(
        _ data: Data,
        fileName: String = "tsconfig.json"
    ) throws -> WebTSConfigSummary {
        guard let text = String(data: data, encoding: .utf8) else {
            throw WebProjectParsingError.invalidUTF8
        }
        let cleaned = stripJSONCCommentsAndTrailingCommas(text)
        let rawObject = try JSONSerialization.jsonObject(with: Data(cleaned.utf8), options: [])
        guard let root = rawObject as? [String: Any] else {
            throw WebProjectParsingError.invalidJSONRoot
        }

        let compilerOptions = root["compilerOptions"] as? [String: Any] ?? [:]
        return WebTSConfigSummary(
            configFileName: fileName,
            target: compilerOptions["target"] as? String,
            module: compilerOptions["module"] as? String,
            moduleResolution: compilerOptions["moduleResolution"] as? String,
            jsx: compilerOptions["jsx"] as? String,
            strict: compilerOptions["strict"] as? Bool,
            noEmit: compilerOptions["noEmit"] as? Bool,
            rootDir: compilerOptions["rootDir"] as? String,
            outDir: compilerOptions["outDir"] as? String,
            extendsPath: root["extends"] as? String
        )
    }

    /// Strips `//` line comments, `/* ... */` block comments, and trailing commas
    /// while preserving string literals intact.
    public static func stripJSONCCommentsAndTrailingCommas(_ text: String) -> String {
        let chars = Array(text)
        let count = chars.count
        var withoutComments: [Character] = []
        withoutComments.reserveCapacity(count)

        var i = 0
        var inString = false
        var escaped = false

        while i < count {
            let ch = chars[i]
            if inString {
                withoutComments.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if ch == "\"" {
                inString = true
                withoutComments.append(ch)
                i += 1
                continue
            }

            if ch == "/", i + 1 < count {
                let next = chars[i + 1]
                if next == "/" {
                    i += 2
                    while i < count && chars[i] != "\n" && chars[i] != "\r" {
                        i += 1
                    }
                    continue
                }
                if next == "*" {
                    i += 2
                    while i + 1 < count && !(chars[i] == "*" && chars[i + 1] == "/") {
                        if chars[i] == "\n" { withoutComments.append("\n") }
                        i += 1
                    }
                    i = min(count, i + 2)
                    continue
                }
            }

            withoutComments.append(ch)
            i += 1
        }

        // Second pass: remove trailing commas before `}` or `]` outside strings.
        var output: [Character] = []
        output.reserveCapacity(withoutComments.count)
        let n = withoutComments.count
        var j = 0
        inString = false
        escaped = false

        while j < n {
            let ch = withoutComments[j]
            if inString {
                output.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                j += 1
                continue
            }
            if ch == "\"" {
                inString = true
                output.append(ch)
                j += 1
                continue
            }
            if ch == "," {
                var lookahead = j + 1
                while lookahead < n && withoutComments[lookahead].isWhitespace {
                    lookahead += 1
                }
                if lookahead < n && (withoutComments[lookahead] == "}" || withoutComments[lookahead] == "]") {
                    j += 1
                    continue
                }
            }
            output.append(ch)
            j += 1
        }

        return String(output)
    }
}
