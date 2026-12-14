import Foundation
import MacIDEACoreContracts

/// Parsed Node.js semantic version used to gate runtime-specific flags such as
/// `--experimental-strip-types` (introduced in Node.js 22.6.0).
public struct WebNodeVersion: Equatable, Comparable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func parse(_ raw: String) -> WebNodeVersion? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        let core = cleaned.split(separator: "-", maxSplits: 1).first.map(String.init) ?? cleaned
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        return WebNodeVersion(
            major: parts[0],
            minor: parts[1],
            patch: parts.indices.contains(2) ? parts[2] : 0
        )
    }

    public var supportsExperimentalStripTypes: Bool {
        major > 22 || (major == 22 && minor >= 6)
    }

    public static func < (lhs: WebNodeVersion, rhs: WebNodeVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Runtime selection for executing standalone TypeScript or JavaScript files.
public enum WebFileExecutionRuntime: String, CaseIterable, Equatable, Sendable {
    /// Automatic selection: `project-tsx` for `.ts/.tsx/.mts/.cts/.jsx`, `project-node` for `.js/.mjs/.cjs`.
    case automatic
    case node
    /// Node.js native TypeScript execution (`node --experimental-strip-types`, Node 22.6+, non-JSX/TSX only).
    case nodeStripTypes
    case tsx
    case tsNode
    case bun
}

@MainActor
public final class WebExecutionCapability: NSObject,
    ProjectToolActionProviding,
    DocumentRunnableProviding,
    LanguageTestExtensionProviding,
    BackgroundLanguageTestDiscovering,
    LanguageTestManifestAwareExtensionProviding,
    LanguageDebugExtensionProviding {
    public nonisolated let languageID = webLanguageID
    public let testManifestFileNames: [String] = ["package.json"]
    public let debugAdapterLaunch = LanguageDebugAdapterLaunch(
        adapterID: "pwa-node",
        transport: .nodeServer,
        executableNames: ["node"],
        arguments: []
    )

    private let sessionFactory: @MainActor () -> any LanguageExecutionSession
    private let runnableCapability = WebRunnableCapability()

    public init(executionSession: any LanguageExecutionSession) {
        sessionFactory = { executionSession }
    }

    init(sessionFactory: @escaping @MainActor () -> any LanguageExecutionSession) {
        self.sessionFactory = sessionFactory
    }

    public func toolPlan(for request: ProjectToolActionRequest) throws -> ProjectToolTaskPlan {
        try WebToolActionCapability().plan(for: request)
    }

    public func runnables(
        documentURL: URL,
        text: String,
        revision: Int,
        completion: @escaping (Result<DocumentRunnableSet, Error>) -> Void
    ) {
        runnableCapability.runnables(
            documentURL: documentURL,
            text: text,
            revision: revision,
            completion: completion
        )
    }

    public func makeExecutionSession() -> any LanguageExecutionSession {
        sessionFactory()
    }

    public func makeTestExecutionSession() -> any LanguageExecutionSession {
        sessionFactory()
    }

    public func launchPlan(
        for request: LanguageRunExtensionRequest
    ) throws -> LanguageRunExtensionPlan {
        try launchPlan(for: request, runtime: .automatic)
    }

    /// Builds an execution plan for a single JS/TS/JSX/TSX file using the chosen runtime strategy.
    public func launchPlan(
        for request: LanguageRunExtensionRequest,
        runtime: WebFileExecutionRuntime,
        nodeVersion: WebNodeVersion? = nil
    ) throws -> LanguageRunExtensionPlan {
        let path = try Self.checkedRelativePath(request.relativeFilePath)
        let needsTranspilation = Self.requiresTranspilation(path)

        switch runtime {
        case .automatic:
            let toolchain = needsTranspilation ? "project-tsx" : "project-node"
            return LanguageRunExtensionPlan(
                executable: .toolchain(toolchain),
                arguments: [path] + request.arguments,
                environment: request.environment
            )
        case .node:
            return LanguageRunExtensionPlan(
                executable: .toolchain("project-node"),
                arguments: [path] + request.arguments,
                environment: request.environment
            )
        case .nodeStripTypes:
            // Native Node type stripping requires verified Node >= 22.6 and does not support
            // JSX/TSX syntax; fall back to `project-tsx` whenever transpilation is needed
            // without verified native strip-types support.
            if needsTranspilation {
                guard Self.canUseNativeTypeStripping(forPath: path, nodeVersion: nodeVersion) else {
                    return LanguageRunExtensionPlan(
                        executable: .toolchain("project-tsx"),
                        arguments: [path] + request.arguments,
                        environment: request.environment
                    )
                }
                return LanguageRunExtensionPlan(
                    executable: .toolchain("project-node"),
                    arguments: ["--experimental-strip-types", path] + request.arguments,
                    environment: request.environment
                )
            }
            return LanguageRunExtensionPlan(
                executable: .toolchain("project-node"),
                arguments: [path] + request.arguments,
                environment: request.environment
            )
        case .tsx:
            return LanguageRunExtensionPlan(
                executable: .toolchain("project-tsx"),
                arguments: [path] + request.arguments,
                environment: request.environment
            )
        case .tsNode:
            return LanguageRunExtensionPlan(
                executable: .command("ts-node"),
                arguments: [path] + request.arguments,
                environment: request.environment
            )
        case .bun:
            return LanguageRunExtensionPlan(
                executable: .command("bun"),
                arguments: ["run", path] + request.arguments,
                environment: request.environment
            )
        }
    }

    /// Builds a launch plan to invoke a named `package.json` script via the selected package manager.
    public func scriptLaunchPlan(
        scriptName: String,
        packageManager: WebPackageManager,
        arguments: [String] = [],
        workingDirectory: String = ".",
        environment: [String: String] = [:]
    ) throws -> LanguageRunExtensionPlan {
        let trimmed = scriptName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\n"),
              !trimmed.contains("\r"),
              !trimmed.contains("\0") else {
            throw LanguageTestExtensionError.invalidTestIdentifier
        }
        let checkedDir = workingDirectory == "." ? "." : try Self.checkedRelativePath(workingDirectory)
        return LanguageRunExtensionPlan(
            executable: .command(packageManager.executableName),
            arguments: packageManager.runScriptArguments(trimmed, extraArguments: arguments),
            workingDirectory: checkedDir,
            environment: environment
        )
    }

    public func discoverTests(
        for request: LanguageTestExtensionDiscoveryRequest
    ) throws -> [LanguageTestExtensionItem] {
        try discoverTests(for: request, projectFileNames: nil)
    }

    public nonisolated func discoverTests(
        for request: LanguageTestExtensionDiscoveryRequest, projectFileNames: Set<String>?
    ) throws -> [LanguageTestExtensionItem] {
        let paths = try request.relativeProjectFilePaths.map(Self.checkedRelativePath)
        guard Self.isWebTestProject(paths, names: projectFileNames) else { return [] }
        let files = paths
            .filter(Self.isTestFile)
            .sorted()
            .map { path in
                LanguageTestExtensionItem(
                    id: "\(languageID):file:\(path)",
                    label: path,
                    kind: .file,
                    relativeFilePath: path
                )
            }
        return [LanguageTestExtensionItem(
            id: "\(languageID):workspace",
            label: "All Web / JS / TS Tests",
            kind: .workspace
        )] + files
    }

    public func testPlan(
        for request: LanguageTestExtensionRequest
    ) throws -> LanguageTestExtensionPlan {
        try testPlan(for: request, packageJSONData: nil, nodeVersion: nil)
    }

    public func testPlan(
        for request: LanguageTestExtensionRequest,
        manifestFiles: [String: Data]
    ) throws -> LanguageTestExtensionPlan {
        try testPlan(for: request, manifestFiles: manifestFiles, nodeVersion: nil)
    }

    /// Resolves a test launch plan with optional `package.json` content and resolved Node.js
    /// version for precise Vitest / Jest / Bun / `node --test` / `tsx --test` selection.
    public func testPlan(
        for request: LanguageTestExtensionRequest,
        packageJSONData: Data?,
        nodeVersion: WebNodeVersion? = nil
    ) throws -> LanguageTestExtensionPlan {
        var manifests: [String: Data] = [:]
        if let packageJSONData {
            manifests["package.json"] = packageJSONData
        }
        return try testPlan(for: request, manifestFiles: manifests, nodeVersion: nodeVersion)
    }

    public func testPlan(
        for request: LanguageTestExtensionRequest,
        manifestFiles: [String: Data],
        nodeVersion: WebNodeVersion?
    ) throws -> LanguageTestExtensionPlan {
        let projectPaths = try request.relativeProjectFilePaths.map(Self.checkedRelativePath)
        guard Self.isWebTestProject(projectPaths) else {
            throw LanguageTestExtensionError.unsupportedProject(languageID: languageID)
        }

        let workspaceSelectedFile: String?
        let testIdentifier: String?
        let isBenchmarkRequest: Bool
        let label: String
        switch request.scope {
        case .workspace:
            workspaceSelectedFile = nil
            testIdentifier = nil
            isBenchmarkRequest = false
            label = "All Web / JS / TS Tests"
        case .file(let relativePath):
            let path = try Self.checkedRelativePath(relativePath)
            workspaceSelectedFile = path
            testIdentifier = nil
            isBenchmarkRequest = Self.isBenchmarkFile(path)
            label = path.split(separator: "/").last.map(String.init) ?? path
        case .testCase(let identifier, let relativeFilePath):
            let rawName = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawName.isEmpty, !rawName.contains("\n"), !rawName.contains("\r"), !rawName.contains("\0") else {
                throw LanguageTestExtensionError.invalidTestIdentifier
            }
            let filePath = try relativeFilePath.map(Self.checkedRelativePath)
            workspaceSelectedFile = filePath
            if rawName.hasPrefix("bench:") {
                let stripped = String(rawName.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stripped.isEmpty else {
                    throw LanguageTestExtensionError.invalidTestIdentifier
                }
                testIdentifier = stripped
                isBenchmarkRequest = true
                label = stripped
            } else {
                testIdentifier = rawName
                isBenchmarkRequest = filePath.map(Self.isBenchmarkFile) ?? false
                label = rawName
            }
        }

        let resolvedScope = Self.resolveTestScopeContext(
            selectedFile: workspaceSelectedFile,
            projectPaths: projectPaths,
            manifestFiles: manifestFiles
        )
        let workingDirectory = resolvedScope.workingDirectory
        let selectedFile = resolvedScope.selectedFile
        let packageManager = resolvedScope.packageManager
        let testFramework = resolvedScope.testFramework

        switch testFramework {
        case .vitest:
            var args = isBenchmarkRequest ? ["bench", "--run"] : ["run"]
            if let selectedFile { args.append(selectedFile) }
            if let testIdentifier { args.append(contentsOf: ["-t", testIdentifier]) }
            let cmd = packageManager.execBinaryCommand("vitest", arguments: args)
            return LanguageTestExtensionPlan(
                label: label,
                frameworkID: "vitest",
                launchPlan: LanguageRunExtensionPlan(
                    executable: .command(cmd.executable),
                    arguments: cmd.arguments,
                    workingDirectory: workingDirectory
                )
            )
        case .jest:
            var args: [String] = []
            if let selectedFile { args.append(selectedFile) }
            if let testIdentifier { args.append(contentsOf: ["-t", testIdentifier]) }
            let cmd = packageManager.execBinaryCommand("jest", arguments: args)
            return LanguageTestExtensionPlan(
                label: label,
                frameworkID: "jest",
                launchPlan: LanguageRunExtensionPlan(
                    executable: .command(cmd.executable),
                    arguments: cmd.arguments,
                    workingDirectory: workingDirectory
                )
            )
        case .bunTest:
            var args = ["test"]
            if let selectedFile { args.append(selectedFile) }
            if let testIdentifier { args.append(contentsOf: ["-t", testIdentifier]) }
            return LanguageTestExtensionPlan(
                label: label,
                frameworkID: "bun",
                launchPlan: LanguageRunExtensionPlan(
                    executable: .command("bun"),
                    arguments: args,
                    workingDirectory: workingDirectory
                )
            )
        case .nodeTest:
            var args = ["--test"]
            if let testIdentifier {
                args.append(contentsOf: ["--test-name-pattern", testIdentifier])
            }
            if let selectedFile {
                if Self.requiresTranspilation(selectedFile) {
                    if Self.canUseNativeTypeStripping(forPath: selectedFile, nodeVersion: nodeVersion) {
                        args.insert("--experimental-strip-types", at: 0)
                        args.append(selectedFile)
                        return LanguageTestExtensionPlan(
                            label: label,
                            frameworkID: "node-test",
                            launchPlan: LanguageRunExtensionPlan(
                                executable: .toolchain("project-node"),
                                arguments: args,
                                workingDirectory: workingDirectory
                            )
                        )
                    }
                    // Older Node versions (<22.6) reject `--experimental-strip-types`, and
                    // native Node does not parse `.jsx`/`.tsx`. Route through `tsx --test`.
                    args.append(selectedFile)
                    return LanguageTestExtensionPlan(
                        label: label,
                        frameworkID: "node-test",
                        launchPlan: LanguageRunExtensionPlan(
                            executable: .toolchain("project-tsx"),
                            arguments: args,
                            workingDirectory: workingDirectory
                        )
                    )
                }
                args.append(selectedFile)
            }
            return LanguageTestExtensionPlan(
                label: label,
                frameworkID: "node-test",
                launchPlan: LanguageRunExtensionPlan(
                    executable: .toolchain("project-node"),
                    arguments: args,
                    workingDirectory: workingDirectory
                )
            )
        case .packageScript:
            var args = packageManager.defaultTestArguments(relativeFilePath: selectedFile)
            if let testIdentifier {
                if packageManager == .npm && selectedFile == nil {
                    args.append(contentsOf: ["--", "-t", testIdentifier])
                } else {
                    args.append(contentsOf: ["-t", testIdentifier])
                }
            }
            return LanguageTestExtensionPlan(
                label: label,
                frameworkID: packageManager.rawValue,
                launchPlan: LanguageRunExtensionPlan(
                    executable: .command(packageManager.executableName),
                    arguments: args,
                    workingDirectory: workingDirectory
                )
            )
        }
    }

    public nonisolated static func isTypeScriptFile(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".ts")
            || lower.hasSuffix(".tsx")
            || lower.hasSuffix(".mts")
            || lower.hasSuffix(".cts")
    }

    public static func isTSXFile(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".tsx")
    }

    public static func isJSXOrTSXFile(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".jsx") || lower.hasSuffix(".tsx")
    }

    /// True for files whose syntax requires transpilation (`tsx`/`bun`) rather than plain `node`.
    public static func requiresTranspilation(_ path: String) -> Bool {
        isTypeScriptFile(path) || path.lowercased().hasSuffix(".jsx")
    }

    /// True only when the file is non-JSX TypeScript (`.ts`, `.mts`, `.cts`) and the
    /// resolved Node.js version is >= 22.6.0.
    public static func canUseNativeTypeStripping(
        forPath path: String,
        nodeVersion: WebNodeVersion?
    ) -> Bool {
        guard let nodeVersion, nodeVersion.supportsExperimentalStripTypes else {
            return false
        }
        return isTypeScriptFile(path) && !isJSXOrTSXFile(path)
    }

    public nonisolated static func isJavaScriptFile(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".js")
            || lower.hasSuffix(".jsx")
            || lower.hasSuffix(".mjs")
            || lower.hasSuffix(".cjs")
    }

    public static func isBenchmarkFile(_ path: String) -> Bool {
        let normalized = path.lowercased()
        guard isTypeScriptFile(normalized) || isJavaScriptFile(normalized) else {
            return false
        }
        guard let name = normalized.split(separator: "/").last else { return false }
        return name.contains(".bench.")
    }

    public nonisolated static func isTestFile(_ path: String) -> Bool {
        let normalized = path.lowercased()
        guard isTypeScriptFile(normalized) || isJavaScriptFile(normalized) else {
            return false
        }
        let parts = normalized.split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        if name.contains(".test.") || name.contains(".spec.") || name.contains(".bench.") {
            return true
        }
        return parts.dropLast().contains("__tests__")
    }

    private nonisolated static func isWebTestProject(_ paths: [String], names: Set<String>? = nil) -> Bool {
        let names = names ?? Set(paths.map { $0.split(separator: "/").last.map(String.init)?.lowercased() ?? "" })
        if !names.isDisjoint(with: [
            "package.json", "tsconfig.json", "jsconfig.json", "pnpm-workspace.yaml"
        ]) {
            return true
        }
        if names.contains(where: {
            $0.hasPrefix("vitest.config.") || $0.hasPrefix("jest.config.")
                || $0.hasPrefix("vite.config.") || $0.hasPrefix("next.config.")
        }) {
            return true
        }
        return paths.contains(where: isTestFile)
    }

    private struct ResolvedTestScopeContext {
        let workingDirectory: String
        let selectedFile: String?
        let packageManager: WebPackageManager
        let testFramework: WebTestFramework
    }

    private static func resolveTestScopeContext(
        selectedFile: String?,
        projectPaths: [String],
        manifestFiles: [String: Data]
    ) -> ResolvedTestScopeContext {
        guard let packageDir = enclosingPackageDirectory(
            for: selectedFile,
            projectPaths: projectPaths,
            manifestFiles: manifestFiles
        ) else {
            let rootManifestData = manifestData(at: "package.json", in: manifestFiles)
            let snapshot = WebProjectDetector.detect(
                relativeProjectFilePaths: projectPaths,
                packageJSONData: rootManifestData
            )
            return ResolvedTestScopeContext(
                workingDirectory: ".",
                selectedFile: selectedFile,
                packageManager: snapshot.packageManager,
                testFramework: snapshot.testFramework
            )
        }

        let prefix = packageDir + "/"
        let packageRelativePaths = projectPaths.compactMap { path -> String? in
            guard path.hasPrefix(prefix) else { return nil }
            return String(path.dropFirst(prefix.count))
        }
        let packageFileNames = Set(packageRelativePaths.map { path in
            path.split(separator: "/").last.map { String($0).lowercased() } ?? ""
        })
        let packageRootFileNames = Set(packageRelativePaths.compactMap { path -> String? in
            let parts = path.split(separator: "/")
            guard parts.count == 1 else { return nil }
            return String(parts[0]).lowercased()
        })
        let workspaceRootFileNames = Set(projectPaths.compactMap { path -> String? in
            let parts = path.split(separator: "/")
            guard parts.count == 1 else { return nil }
            return String(parts[0]).lowercased()
        })

        let packageManifest = manifestData(at: "\(packageDir)/package.json", in: manifestFiles)
            .flatMap { try? WebProjectDetector.parsePackageJSON($0) }
        let rootManifest = manifestData(at: "package.json", in: manifestFiles)
            .flatMap { try? WebProjectDetector.parsePackageJSON($0) }

        // Package-manager precedence matches Rust Core's `detectors/npm.rs` `manager_for`:
        // package `packageManager` field -> package lockfile -> root `packageManager` field
        // -> root lockfile -> nested lockfile -> pnpm-workspace.yaml -> npm.
        let packageManager = packageManagerFromField(packageManifest?.packageManagerField)
            ?? packageManagerFromLockfiles(packageRootFileNames)
            ?? packageManagerFromField(rootManifest?.packageManagerField)
            ?? packageManagerFromLockfiles(workspaceRootFileNames)
            ?? packageManagerFromLockfiles(packageFileNames)
            ?? (workspaceRootFileNames.contains("pnpm-workspace.yaml") ? .pnpm : .npm)

        let packageFramework = WebProjectDetector.detectTestFramework(
            allFileNames: packageFileNames,
            packageManager: packageManager,
            packageManifest: packageManifest
        )
        let packageHasExplicitTestScript = packageManifest?.scripts.contains(where: {
            $0.name == "test" && !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) == true

        let testFramework: WebTestFramework
        if packageFramework != .nodeTest || packageHasExplicitTestScript {
            testFramework = packageFramework
        } else {
            let rootFramework = WebProjectDetector.detectTestFramework(
                allFileNames: workspaceRootFileNames,
                packageManager: packageManager,
                packageManifest: rootManifest
            )
            switch rootFramework {
            case .vitest, .jest, .bunTest:
                testFramework = rootFramework
            case .nodeTest, .packageScript:
                testFramework = .nodeTest
            }
        }

        let scopedSelectedFile = selectedFile.map { path in
            path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        }
        return ResolvedTestScopeContext(
            workingDirectory: packageDir,
            selectedFile: scopedSelectedFile,
            packageManager: packageManager,
            testFramework: testFramework
        )
    }

    private static func enclosingPackageDirectory(
        for selectedFile: String?,
        projectPaths: [String],
        manifestFiles: [String: Data]
    ) -> String? {
        guard let selectedFile else { return nil }
        let components = selectedFile.split(separator: "/").map(String.init)
        guard components.count > 1 else { return nil }

        let projectPathsLower = Set(projectPaths.map { $0.lowercased() })
        let manifestKeysLower = Set(manifestFiles.keys.map { $0.lowercased() })
        for depth in stride(from: components.count - 1, through: 1, by: -1) {
            let dir = components.prefix(depth).joined(separator: "/")
            let manifestKey = "\(dir)/package.json".lowercased()
            if manifestKeysLower.contains(manifestKey) || projectPathsLower.contains(manifestKey) {
                return dir
            }
        }
        return nil
    }

    private static func manifestData(at relativePath: String, in manifestFiles: [String: Data]) -> Data? {
        if let exact = manifestFiles[relativePath] {
            return exact
        }
        let lower = relativePath.lowercased()
        return manifestFiles.first(where: { $0.key.lowercased() == lower })?.value
    }

    private static func packageManagerFromLockfiles(_ names: Set<String>) -> WebPackageManager? {
        if names.contains("bun.lockb") || names.contains("bun.lock") { return .bun }
        if names.contains("pnpm-lock.yaml") { return .pnpm }
        if names.contains("yarn.lock") { return .yarn }
        if names.contains("package-lock.json") || names.contains("npm-shrinkwrap.json") { return .npm }
        return nil
    }

    private static func packageManagerFromField(_ raw: String?) -> WebPackageManager? {
        guard let field = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !field.isEmpty else {
            return nil
        }
        if field.hasPrefix("pnpm@") || field == "pnpm" { return .pnpm }
        if field.hasPrefix("yarn@") || field == "yarn" { return .yarn }
        if field.hasPrefix("bun@") || field == "bun" { return .bun }
        if field.hasPrefix("npm@") || field == "npm" { return .npm }
        return nil
    }

    private nonisolated static func checkedRelativePath(_ value: String) throws -> String {
        let path = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\0"),
              !path.contains("\\"),
              !path.split(separator: "/").contains("..") else {
            throw LanguageTestExtensionError.invalidRelativePath
        }
        return path
    }
}
