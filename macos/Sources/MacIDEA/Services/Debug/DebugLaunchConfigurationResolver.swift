import Foundation
import MacIDEACoreContracts

enum DebugLaunchConfigurationResolutionError: LocalizedError, Equatable {
    case unsupportedProvider(String)
    case javaLaunchTargetUnavailable
    case invalidJavaAttachHost
    case invalidJavaAttachPort
    case noRustBinaryConfiguration
    case rustExecutableNotBuilt(URL, binary: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedProvider(let provider):
            return "The \(provider) Debug Adapter is not installed yet."
        case .javaLaunchTargetUnavailable:
            return "The Java language service could not resolve a main class for this file."
        case .invalidJavaAttachHost:
            return "Enter the host name of the running JVM."
        case .invalidJavaAttachPort:
            return "Enter a JVM debug port between 1 and 65535."
        case .noRustBinaryConfiguration:
            return "No Cargo binary run configuration matches this Rust file."
        case .rustExecutableNotBuilt(let url, let binary):
            return "Build the Rust binary first with `cargo build --bin \(binary)`. Expected executable: \(url.path)"
        }
    }
}

/// Maps an editor target and the language-neutral run model into adapter launch
/// arguments. It contains no process or UI code, so platform composition can
/// supply only the executable naming convention and file-system capability.
struct DebugLaunchConfigurationResolver {
    private static let maximumManifestBytes = 2 * 1024 * 1024
    private let fileExists: (URL) -> Bool
    private let readData: (URL) -> Data?
    private let executableSuffix: String
    private let javaTestLaunchResolver: (any JavaTestDebugLaunchResolving)?

    init(
        fileStorage: any FileStorage,
        executableSuffix: String = "",
        javaTestLaunchResolver: (any JavaTestDebugLaunchResolving)? = nil
    ) {
        self.fileExists = { fileStorage.fileExists(at: $0) }
        self.readData = { url in
            guard let metadata = fileStorage.metadata(for: url),
                  metadata.isRegularFile,
                  !metadata.isDirectory,
                  (metadata.byteCount ?? 0) <= Self.maximumManifestBytes,
                  let data = try? fileStorage.readPrefix(from: url, byteCount: Self.maximumManifestBytes + 1),
                  data.count <= Self.maximumManifestBytes else {
                return nil
            }
            return data
        }
        self.executableSuffix = executableSuffix
        self.javaTestLaunchResolver = javaTestLaunchResolver
    }

    init(
        executableSuffix: String = "",
        fileExists: @escaping (URL) -> Bool,
        readData: @escaping (URL) -> Data? = { _ in nil },
        javaTestLaunchResolver: (any JavaTestDebugLaunchResolving)? = nil
    ) {
        self.fileExists = fileExists
        self.readData = readData
        self.executableSuffix = executableSuffix
        self.javaTestLaunchResolver = javaTestLaunchResolver
    }

    @MainActor
    func resolveJavaTest(
        target: JavaTestDebugLaunchTarget,
        resultPort: UInt16
    ) throws -> DebugLaunchConfiguration {
        guard let javaTestLaunchResolver else {
            throw DebugLaunchConfigurationResolutionError.javaLaunchTargetUnavailable
        }
        return try javaTestLaunchResolver.resolveJavaTestDebugLaunch(
            target: target,
            resultPort: resultPort
        )
    }

    func resolve(
        provider: LanguageProviderDescriptor,
        documentURL: URL,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        javaTarget: JavaDebugLaunchTarget? = nil,
        preBuiltRustExecutableURL: URL? = nil,
        options: (RunConfiguration) -> RunOptions
    ) throws -> DebugLaunchConfiguration {
        switch provider.id {
        case "java":
            guard let javaTarget else {
                throw DebugLaunchConfigurationResolutionError.javaLaunchTargetUnavailable
            }
            return javaConfiguration(
                documentURL: documentURL,
                workspaceURL: workspaceURL,
                configurations: configurations,
                selectedConfiguration: selectedConfiguration,
                target: javaTarget,
                options: options
            )
        case "python":
            return pythonConfiguration(
                documentURL: documentURL,
                workspaceURL: workspaceURL,
                configurations: configurations,
                selectedConfiguration: selectedConfiguration,
                options: options
            )
        case "rust":
            return try rustConfiguration(
                documentURL: documentURL,
                workspaceURL: workspaceURL,
                configurations: configurations,
                selectedConfiguration: selectedConfiguration,
                preBuiltExecutableURL: preBuiltRustExecutableURL,
                options: options
            )
        case "go":
            return goConfiguration(
                documentURL: documentURL,
                workspaceURL: workspaceURL,
                configurations: configurations,
                selectedConfiguration: selectedConfiguration,
                options: options
            )
        case "node":
            return nodeConfiguration(
                documentURL: documentURL,
                workspaceURL: workspaceURL,
                configurations: configurations,
                selectedConfiguration: selectedConfiguration,
                options: options
            )
        default:
            throw DebugLaunchConfigurationResolutionError.unsupportedProvider(provider.displayName)
        }
    }

    func resolveLanguageTest(
        provider: LanguageProviderDescriptor,
        scope: LanguageTestScope,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        preBuiltRustTestExecutableURL: URL? = nil,
        options: (RunConfiguration) -> RunOptions
    ) throws -> DebugLaunchConfiguration {
        let normalizedWorkspace = workspaceURL.standardizedFileURL
        let fileURL: URL
        let testIdentifier: String?
        switch scope {
        case .workspace:
            fileURL = normalizedWorkspace
            testIdentifier = nil
        case .file(let url):
            fileURL = url.standardizedFileURL
            testIdentifier = nil
        case .testCase(let identifier, let url):
            fileURL = (url ?? normalizedWorkspace).standardizedFileURL
            testIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        switch provider.id {
        case "go":
            let packageDir = (fileURL.hasDirectoryPath ? fileURL : fileURL.deletingLastPathComponent())
                .resolvingSymlinksInPath()
                .standardizedFileURL
            var args: [String] = []
            if let testIdentifier, !testIdentifier.isEmpty {
                let escaped = NSRegularExpression.escapedPattern(for: testIdentifier)
                if testIdentifier.hasPrefix("Benchmark") {
                    args = ["-test.run", "^$", "-test.bench", "^\(escaped)$", "-test.benchmem"]
                } else {
                    args = ["-test.run", "^\(escaped)$"]
                }
            }
            var launchArgs: [String: ToolingJSONValue] = [
                "mode": .string("test"),
                "program": .string(packageDir.path),
                "cwd": .string(packageDir.path),
                "stopOnEntry": .bool(false)
            ]
            if !args.isEmpty {
                launchArgs["args"] = .array(args.map(ToolingJSONValue.string))
            }
            return DebugLaunchConfiguration(
                name: testIdentifier ?? fileURL.lastPathComponent,
                request: .launch,
                arguments: launchArgs
            )
        case "python":
            let relativePath: String
            if fileURL.path.hasPrefix(normalizedWorkspace.path + "/") {
                relativePath = String(fileURL.path.dropFirst(normalizedWorkspace.path.count + 1))
            } else {
                relativePath = fileURL.path
            }
            let targetNode: String
            if let testIdentifier, !testIdentifier.isEmpty {
                targetNode = "\(relativePath)::\(testIdentifier)"
            } else {
                targetNode = relativePath
            }
            let launchArgs: [String: ToolingJSONValue] = [
                "module": .string("pytest"),
                "args": .array([.string(targetNode), .string("-s")]),
                "cwd": .string(normalizedWorkspace.path),
                "console": .string("internalConsole"),
                "justMyCode": .bool(true)
            ]
            return DebugLaunchConfiguration(
                name: testIdentifier ?? fileURL.lastPathComponent,
                request: .launch,
                arguments: launchArgs
            )
        case "rust":
            guard let executableURL = preBuiltRustTestExecutableURL?.standardizedFileURL,
                  fileExists(executableURL) else {
                throw DebugLaunchConfigurationResolutionError.rustExecutableNotBuilt(
                    preBuiltRustTestExecutableURL ?? normalizedWorkspace.appendingPathComponent("target/debug"),
                    binary: testIdentifier ?? fileURL.lastPathComponent
                )
            }
            let rustConfigurations = configurations.filter { $0.kind.providerID == "cargo" }
            let moduleConfig = rustConfigurations
                .filter { contains(fileURL, inModule: $0.modulePath, workspaceURL: normalizedWorkspace) }
                .max { moduleDepth($0.modulePath) < moduleDepth($1.modulePath) }
            let moduleURL = normalizedWorkspace
                .appendingPathComponent(moduleConfig?.modulePath ?? "", isDirectory: true)
                .standardizedFileURL
            let runOptions = moduleConfig.map(options) ?? selectedConfiguration.map(options)
            let workingDirectory = resolvedWorkingDirectory(
                runOptions: runOptions,
                fallback: moduleURL,
                workspaceURL: normalizedWorkspace
            )
            var testArgs: [String] = []
            if let testIdentifier, !testIdentifier.isEmpty {
                testArgs = [testIdentifier, "--exact", "--nocapture"]
            } else {
                testArgs = ["--nocapture"]
            }
            var launchArgs: [String: ToolingJSONValue] = [
                "program": .string(executableURL.path),
                "cwd": .string(workingDirectory.path),
                "args": .array(testArgs.map(ToolingJSONValue.string)),
                "stopOnEntry": .bool(false)
            ]
            if let runOptions, !runOptions.environment.isEmpty {
                launchArgs["env"] = .object(runOptions.environment.mapValues(ToolingJSONValue.string))
            }
            return DebugLaunchConfiguration(
                name: testIdentifier ?? fileURL.lastPathComponent,
                request: .launch,
                arguments: launchArgs
            )
        case "node":
            return nodeTestConfiguration(
                scope: scope,
                fileURL: fileURL,
                rawTestIdentifier: testIdentifier,
                workspaceURL: normalizedWorkspace,
                configurations: configurations,
                selectedConfiguration: selectedConfiguration,
                options: options
            )
        default:
            throw DebugLaunchConfigurationResolutionError.unsupportedProvider(provider.displayName)
        }
    }

    func resolveJavaAttach(host: String, port: Int) throws -> DebugLaunchConfiguration {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedHost.isEmpty else {
            throw DebugLaunchConfigurationResolutionError.invalidJavaAttachHost
        }
        guard (1...65_535).contains(port) else {
            throw DebugLaunchConfigurationResolutionError.invalidJavaAttachPort
        }
        return DebugLaunchConfiguration(
            name: "\(normalizedHost):\(port)",
            request: .attach,
            arguments: [
                "hostName": .string(normalizedHost),
                "port": .integer(port)
            ]
        )
    }

    private func javaConfiguration(
        documentURL: URL,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        target: JavaDebugLaunchTarget,
        options: (RunConfiguration) -> RunOptions
    ) -> DebugLaunchConfiguration {
        // Debug is a second execution mode for the selected Run configuration.
        // Keep every Java configuration eligible here so its JDK,
        // working-directory, VM/program arguments, profiles, and environment
        // overrides are carried over unchanged.
        let configuration = selectedConfiguration.flatMap { selected in
            selected.kind.providerID == "java" ? selected : nil
        }
        let runOptions = configuration.map(options)
        let mainClass = configuration?.mainClass ?? target.mainClass
        let configuredWorkingDirectory = runOptions?.workingDirectoryPath
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let workingDirectory: String
        if configuredWorkingDirectory.isEmpty {
            workingDirectory = workspaceURL.standardizedFileURL.path
        } else {
            workingDirectory = URL(
                fileURLWithPath: configuredWorkingDirectory,
                relativeTo: workspaceURL
            ).standardizedFileURL.path
        }
        var arguments: [String: ToolingJSONValue] = [
            "mainClass": .string(mainClass),
            "cwd": .string(workingDirectory),
            "console": .string("integratedTerminal")
        ]
        if let projectName = target.projectName {
            arguments["projectName"] = .string(projectName)
        }
        if !target.modulePaths.isEmpty {
            arguments["modulePaths"] = .array(target.modulePaths.map(ToolingJSONValue.string))
        }
        if !target.classPaths.isEmpty {
            arguments["classPaths"] = .array(target.classPaths.map(ToolingJSONValue.string))
        }
        if let runOptions {
            let programArguments = runOptions.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            if !programArguments.isEmpty {
                arguments["args"] = .string(programArguments)
            }
            if !runOptions.environment.isEmpty {
                arguments["env"] = .object(runOptions.environment.mapValues(ToolingJSONValue.string))
            }
            let vmArguments = runOptions.vmArguments.trimmingCharacters(in: .whitespacesAndNewlines)
            if !vmArguments.isEmpty {
                arguments["vmArgs"] = .string(vmArguments)
            }
        }
        return DebugLaunchConfiguration(
            name: configuration?.name ?? documentURL.lastPathComponent,
            request: .launch,
            arguments: arguments
        )
    }

    private func nodeConfiguration(
        documentURL: URL,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        options: (RunConfiguration) -> RunOptions
    ) -> DebugLaunchConfiguration {
        let nodeConfigurations = configurations.filter {
            $0.kind.providerID == "npm"
        }
        let configuration: RunConfiguration?
        if let selectedConfiguration, selectedConfiguration.kind.providerID == "npm" {
            configuration = selectedConfiguration
        } else {
            configuration = nodeConfigurations
                .filter { contains(documentURL, inModule: $0.modulePath, workspaceURL: workspaceURL) }
                .max { moduleDepth($0.modulePath) < moduleDepth($1.modulePath) }
        }
        let moduleURL = workspaceURL
            .appendingPathComponent(configuration?.modulePath ?? "", isDirectory: true)
            .standardizedFileURL
        var arguments: [String: ToolingJSONValue] = [
            "type": .string("pwa-node"),
            "cwd": .string(moduleURL.path),
            "console": .string("internalConsole"),
            "skipFiles": .array([.string("<node_internals>/**")])
        ]
        if let configuration {
            let runOptions = options(configuration)
            let manager = resolveNodePackageManager(
                packageDirectory: moduleURL,
                workspaceURL: workspaceURL.standardizedFileURL
            )
            let scriptName = resolvedScriptName(
                for: configuration,
                packageDirectory: moduleURL
            )
            arguments["runtimeExecutable"] = .string(manager)
            let runtimeArgs: [String] = manager == "yarn"
                ? [scriptName]
                : ["run", scriptName]
            arguments["runtimeArgs"] = .array(runtimeArgs.map(ToolingJSONValue.string))
            let programArguments = RunArgumentParser.parse(runOptions.arguments)
            if !programArguments.isEmpty {
                arguments["args"] = .array(programArguments.map(ToolingJSONValue.string))
            }
            if !runOptions.environment.isEmpty {
                arguments["env"] = .object(runOptions.environment.mapValues(ToolingJSONValue.string))
            }
        } else {
            arguments["program"] = .string(documentURL.standardizedFileURL.path)
        }
        return DebugLaunchConfiguration(
            name: configuration?.name ?? documentURL.lastPathComponent,
            request: .launch,
            arguments: arguments
        )
    }

    private func nodeTestConfiguration(
        scope: LanguageTestScope,
        fileURL: URL,
        rawTestIdentifier: String?,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        options: (RunConfiguration) -> RunOptions
    ) -> DebugLaunchConfiguration {
        let packageDir = enclosingNodePackageDirectory(for: fileURL, workspaceURL: workspaceURL)
        let manager = resolveNodePackageManager(packageDirectory: packageDir, workspaceURL: workspaceURL)
        let relativeFile: String?
        switch scope {
        case .workspace:
            relativeFile = nil
        case .file, .testCase:
            if fileURL.path.hasPrefix(packageDir.path + "/") {
                relativeFile = String(fileURL.path.dropFirst(packageDir.path.count + 1))
            } else if fileURL.path != packageDir.path {
                relativeFile = fileURL.lastPathComponent
            } else {
                relativeFile = nil
            }
        }

        let isBenchmark: Bool
        let testName: String?
        if let raw = rawTestIdentifier, raw.hasPrefix("bench:") {
            let stripped = String(raw.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            isBenchmark = true
            testName = stripped.isEmpty ? nil : stripped
        } else {
            isBenchmark = relativeFile?.lowercased().contains(".bench.") == true
            testName = rawTestIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        }

        let framework = detectNodeTestFramework(
            packageDirectory: packageDir,
            workspaceURL: workspaceURL,
            packageManager: manager
        )
        let runtimeExecutable: String
        let runtimeArgs: [String]
        switch framework {
        case "vitest":
            var args = isBenchmark ? ["bench", "--run"] : ["run"]
            if let relativeFile { args.append(relativeFile) }
            if let testName { args.append(contentsOf: ["-t", testName]) }
            (runtimeExecutable, runtimeArgs) = localNodeBinaryCommand(
                "vitest",
                arguments: args,
                packageManager: manager,
                packageDirectory: packageDir,
                workspaceURL: workspaceURL
            )
        case "jest":
            var args = ["--runInBand"]
            if let relativeFile { args.append(relativeFile) }
            if let testName { args.append(contentsOf: ["-t", testName]) }
            (runtimeExecutable, runtimeArgs) = localNodeBinaryCommand(
                "jest",
                arguments: args,
                packageManager: manager,
                packageDirectory: packageDir,
                workspaceURL: workspaceURL
            )
        case "bun":
            var args = ["test"]
            if let relativeFile { args.append(relativeFile) }
            if let testName { args.append(contentsOf: ["-t", testName]) }
            runtimeExecutable = "bun"
            runtimeArgs = args
        case "package-script":
            var args = manager == "bun" ? ["run", "test"] : ["test"]
            if let relativeFile {
                if manager == "npm" { args.append("--") }
                args.append(relativeFile)
            }
            if let testName {
                if manager == "npm" && relativeFile == nil { args.append("--") }
                args.append(contentsOf: ["-t", testName])
            }
            runtimeExecutable = manager
            runtimeArgs = args
        default:
            var args = ["--test"]
            if let testName {
                args.append(contentsOf: ["--test-name-pattern", testName])
            }
            if let relativeFile { args.append(relativeFile) }
            let lowerFile = (relativeFile ?? "").lowercased()
            let needsTranspile = lowerFile.hasSuffix(".ts")
                || lowerFile.hasSuffix(".tsx")
                || lowerFile.hasSuffix(".mts")
                || lowerFile.hasSuffix(".cts")
                || lowerFile.hasSuffix(".jsx")
            runtimeExecutable = needsTranspile
                ? localNodeBinaryPath("tsx", packageDirectory: packageDir, workspaceURL: workspaceURL)
                : "node"
            runtimeArgs = args
        }

        var arguments: [String: ToolingJSONValue] = [
            "type": .string("pwa-node"),
            "cwd": .string(packageDir.path),
            "console": .string("internalConsole"),
            "skipFiles": .array([.string("<node_internals>/**")]),
            "runtimeExecutable": .string(runtimeExecutable),
            "runtimeArgs": .array(runtimeArgs.map(ToolingJSONValue.string))
        ]
        let matchingConfig = configurations
            .filter { $0.kind.providerID == "npm" && contains(fileURL, inModule: $0.modulePath, workspaceURL: workspaceURL) }
            .max { moduleDepth($0.modulePath) < moduleDepth($1.modulePath) }
            ?? selectedConfiguration
        if let runOptions = matchingConfig.map(options), !runOptions.environment.isEmpty {
            arguments["env"] = .object(runOptions.environment.mapValues(ToolingJSONValue.string))
        }
        return DebugLaunchConfiguration(
            name: testName ?? relativeFile ?? fileURL.lastPathComponent,
            request: .launch,
            arguments: arguments
        )
    }

    private func enclosingNodePackageDirectory(for fileURL: URL, workspaceURL: URL) -> URL {
        let root = workspaceURL.standardizedFileURL
        let start = (fileURL.hasDirectoryPath ? fileURL : fileURL.deletingLastPathComponent()).standardizedFileURL
        guard start.path == root.path || start.path.hasPrefix(root.path + "/") else {
            return root
        }
        var current = start
        var remaining = 32
        while remaining > 0 {
            remaining -= 1
            if fileExists(current.appendingPathComponent("package.json")) {
                return current
            }
            if current.path == root.path { break }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path || (!parent.path.hasPrefix(root.path + "/") && parent.path != root.path) {
                break
            }
            current = parent
        }
        return root
    }

    /// Resolves the Node package manager using the exact same precedence as Rust Core's
    /// `detectors/npm.rs` `manager_for`: explicit `packageManager` field first, then
    /// nearest ancestor lockfile in `bun` -> `pnpm` -> `yarn` -> `npm` order.
    private func resolveNodePackageManager(packageDirectory: URL, workspaceURL: URL) -> String {
        let root = workspaceURL.standardizedFileURL
        let pkgDir = packageDirectory.standardizedFileURL
        if let field = parsedPackageManagerField(in: pkgDir) {
            return field
        }
        if let lockManager = lockfileManager(in: pkgDir) {
            return lockManager
        }
        if pkgDir.path != root.path {
            var current = pkgDir.deletingLastPathComponent().standardizedFileURL
            var remaining = 32
            while remaining > 0 && (current.path == root.path || current.path.hasPrefix(root.path + "/")) {
                remaining -= 1
                if let field = parsedPackageManagerField(in: current) {
                    return field
                }
                if let lockManager = lockfileManager(in: current) {
                    return lockManager
                }
                if current.path == root.path { break }
                let parent = current.deletingLastPathComponent().standardizedFileURL
                if parent.path == current.path { break }
                current = parent
            }
        }
        if fileExists(root.appendingPathComponent("pnpm-workspace.yaml")) {
            return "pnpm"
        }
        return "npm"
    }

    private func parsedPackageManagerField(in directory: URL) -> String? {
        guard let root = parsedPackageJSON(in: directory),
              let raw = root["packageManager"] as? String else {
            return nil
        }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "@", maxSplits: 1)
            .first
            .map { String($0).lowercased() } ?? ""
        switch name {
        case "npm", "pnpm", "yarn", "bun":
            return name
        default:
            return nil
        }
    }

    private func lockfileManager(in directory: URL) -> String? {
        let lockfiles: [(String, String)] = [
            ("bun.lockb", "bun"),
            ("bun.lock", "bun"),
            ("pnpm-lock.yaml", "pnpm"),
            ("yarn.lock", "yarn"),
            ("package-lock.json", "npm"),
            ("npm-shrinkwrap.json", "npm")
        ]
        for (fileName, manager) in lockfiles where fileExists(directory.appendingPathComponent(fileName)) {
            return manager
        }
        return nil
    }

    private func parsedPackageJSON(in directory: URL) -> [String: Any]? {
        let url = directory.appendingPathComponent("package.json")
        guard let data = readData(url),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }
        return object
    }

    private func resolvedScriptName(for configuration: RunConfiguration, packageDirectory: URL) -> String {
        let scripts = (parsedPackageJSON(in: packageDirectory)?["scripts"] as? [String: Any]) ?? [:]
        if scripts[configuration.name] != nil {
            return configuration.name
        }
        if let separator = configuration.name.range(of: ": ") {
            let candidate = String(configuration.name[separator.upperBound...])
            if !candidate.isEmpty, scripts.isEmpty || scripts[candidate] != nil {
                return candidate
            }
        }
        return configuration.name
    }

    private func detectNodeTestFramework(
        packageDirectory: URL,
        workspaceURL: URL,
        packageManager: String
    ) -> String {
        let pkg = parsedPackageJSON(in: packageDirectory)
        if let explicit = explicitNodeTestFramework(in: packageDirectory, manifest: pkg) {
            return explicit
        }
        if packageDirectory.standardizedFileURL.path != workspaceURL.standardizedFileURL.path {
            let rootPkg = parsedPackageJSON(in: workspaceURL)
            if let hoisted = explicitNodeTestFramework(in: workspaceURL, manifest: rootPkg),
               hoisted == "vitest" || hoisted == "jest" || hoisted == "bun" {
                return hoisted
            }
        }
        return packageManager == "bun" ? "bun" : "node-test"
    }

    private func explicitNodeTestFramework(in directory: URL, manifest: [String: Any]?) -> String? {
        let deps = Set(((manifest?["dependencies"] as? [String: Any]).map { Array($0.keys) } ?? [])
            + ((manifest?["devDependencies"] as? [String: Any]).map { Array($0.keys) } ?? []))
        let testScript = ((manifest?["scripts"] as? [String: Any])?["test"] as? String)?.lowercased() ?? ""
        let vitestConfigs = ["vitest.config.ts", "vitest.config.mts", "vitest.config.js", "vitest.config.mjs", "vitest.config.cjs"]
        if deps.contains("vitest")
            || vitestConfigs.contains(where: { fileExists(directory.appendingPathComponent($0)) })
            || testScript.contains("vitest") {
            return "vitest"
        }
        let jestConfigs = ["jest.config.ts", "jest.config.mts", "jest.config.js", "jest.config.mjs", "jest.config.cjs", "jest.config.json"]
        if deps.contains("jest")
            || jestConfigs.contains(where: { fileExists(directory.appendingPathComponent($0)) })
            || testScript.contains("jest") {
            return "jest"
        }
        if testScript.contains("bun test") {
            return "bun"
        }
        if testScript.contains("node --test") {
            return "node-test"
        }
        if !testScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "package-script"
        }
        return nil
    }

    private func localNodeBinaryCommand(
        _ binary: String,
        arguments: [String],
        packageManager: String,
        packageDirectory: URL,
        workspaceURL: URL
    ) -> (String, [String]) {
        switch packageManager {
        case "pnpm":
            return ("pnpm", ["exec", binary] + arguments)
        case "yarn":
            return ("yarn", [binary] + arguments)
        default:
            let resolved = localNodeBinaryPath(
                binary,
                packageDirectory: packageDirectory,
                workspaceURL: workspaceURL
            )
            return (resolved, arguments)
        }
    }

    /// Resolves `<packageDir>/node_modules/.bin/<binary>` walking up to `workspaceURL`
    /// so `pwa-node` launches find locally installed `vitest`/`jest`/`tsx` without
    /// requiring global installation or invoking registry-fetching `npx`/`bunx`.
    private func localNodeBinaryPath(
        _ binary: String,
        packageDirectory: URL,
        workspaceURL: URL
    ) -> String {
        let root = workspaceURL.standardizedFileURL
        var current = packageDirectory.standardizedFileURL
        var remaining = 32
        while remaining > 0 && (current.path == root.path || current.path.hasPrefix(root.path + "/")) {
            remaining -= 1
            let candidate = current.appendingPathComponent("node_modules/.bin/\(binary)").standardizedFileURL
            if fileExists(candidate) {
                return candidate.path
            }
            if current.path == root.path { break }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
        return binary
    }

    private func pythonConfiguration(
        documentURL: URL,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        options: (RunConfiguration) -> RunOptions
    ) -> DebugLaunchConfiguration {
        let pythonConfigurations = configurations.filter {
            $0.kind.providerID == "python"
        }
        let configuration: RunConfiguration?
        if let selectedConfiguration, selectedConfiguration.kind.providerID == "python" {
            configuration = selectedConfiguration
        } else {
            configuration = pythonConfigurations
                .filter { contains(documentURL, inModule: $0.modulePath, workspaceURL: workspaceURL) }
                .max { moduleDepth($0.modulePath) < moduleDepth($1.modulePath) }
        }
        let runOptions = configuration.map(options) ?? selectedConfiguration.map(options)
        let workingDirectory = resolvedWorkingDirectory(
            runOptions: runOptions,
            fallback: configuration?.modulePath.flatMap { path in
                path.isEmpty ? nil : workspaceURL.appendingPathComponent(path, isDirectory: true)
            } ?? workspaceURL,
            workspaceURL: workspaceURL
        )
        var arguments: [String: ToolingJSONValue] = [
            "program": .string(documentURL.standardizedFileURL.path),
            "cwd": .string(workingDirectory.path),
            "console": .string("internalConsole"),
            "justMyCode": .bool(true)
        ]
        if let runOptions {
            let programArguments = RunArgumentParser.parse(runOptions.arguments)
            if !programArguments.isEmpty {
                arguments["args"] = .array(programArguments.map(ToolingJSONValue.string))
            }
            if !runOptions.environment.isEmpty {
                arguments["env"] = .object(runOptions.environment.mapValues(ToolingJSONValue.string))
            }
        }
        return DebugLaunchConfiguration(
            name: configuration?.name ?? documentURL.lastPathComponent,
            request: .launch,
            arguments: arguments
        )
    }

    private func goConfiguration(
        documentURL: URL,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        options: (RunConfiguration) -> RunOptions
    ) -> DebugLaunchConfiguration {
        let goConfigurations = configurations.filter {
            $0.kind.providerID == "go" && $0.execution == .application
        }
        let configuration: RunConfiguration?
        if let selectedConfiguration,
           selectedConfiguration.kind.providerID == "go",
           selectedConfiguration.execution == .application {
            configuration = selectedConfiguration
        } else {
            configuration = goConfigurations
                .filter { contains(documentURL, inModule: $0.modulePath, workspaceURL: workspaceURL) }
                .max { moduleDepth($0.modulePath) < moduleDepth($1.modulePath) }
        }
        let programURL: URL
        if let modulePath = configuration?.modulePath, !modulePath.isEmpty {
            programURL = workspaceURL.appendingPathComponent(modulePath, isDirectory: true)
        } else {
            programURL = documentURL.deletingLastPathComponent()
        }
        let normalizedProgram = programURL.resolvingSymlinksInPath().standardizedFileURL
        let runOptions = configuration.map(options) ?? selectedConfiguration.map(options)
        let workingDirectory = resolvedWorkingDirectory(
            runOptions: runOptions,
            fallback: normalizedProgram,
            workspaceURL: workspaceURL
        ).resolvingSymlinksInPath().standardizedFileURL
        var arguments: [String: ToolingJSONValue] = [
            "mode": .string("debug"),
            "program": .string(normalizedProgram.path),
            "cwd": .string(workingDirectory.path),
            "stopOnEntry": .bool(false)
        ]
        if let runOptions {
            let programArguments = RunArgumentParser.parse(runOptions.arguments)
            if !programArguments.isEmpty {
                arguments["args"] = .array(programArguments.map(ToolingJSONValue.string))
            }
            if !runOptions.environment.isEmpty {
                arguments["env"] = .object(runOptions.environment.mapValues(ToolingJSONValue.string))
            }
        }
        return DebugLaunchConfiguration(
            name: configuration?.name ?? documentURL.lastPathComponent,
            request: .launch,
            arguments: arguments
        )
    }

    func rustBinaryTarget(
        documentURL: URL,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        options: (RunConfiguration) -> RunOptions
    ) -> (configuration: RunConfiguration, moduleURL: URL, runOptions: RunOptions)? {
        let cargoConfigurations = configurations.filter {
            $0.kind.providerID == "cargo" && $0.execution == .application
        }
        let configuration: RunConfiguration?
        if let selectedConfiguration,
           selectedConfiguration.kind.providerID == "cargo",
           selectedConfiguration.execution == .application {
            configuration = selectedConfiguration
        } else {
            configuration = cargoConfigurations
                .filter { contains(documentURL, inModule: $0.modulePath, workspaceURL: workspaceURL) }
                .max { moduleDepth($0.modulePath) < moduleDepth($1.modulePath) }
                ?? cargoConfigurations.first
        }
        guard let configuration else { return nil }
        let moduleURL = workspaceURL
            .appendingPathComponent(configuration.modulePath ?? "", isDirectory: true)
            .standardizedFileURL
        return (configuration, moduleURL, options(configuration))
    }

    private func rustConfiguration(
        documentURL: URL,
        workspaceURL: URL,
        configurations: [RunConfiguration],
        selectedConfiguration: RunConfiguration?,
        preBuiltExecutableURL: URL?,
        options: (RunConfiguration) -> RunOptions
    ) throws -> DebugLaunchConfiguration {
        guard let target = rustBinaryTarget(
            documentURL: documentURL,
            workspaceURL: workspaceURL,
            configurations: configurations,
            selectedConfiguration: selectedConfiguration,
            options: options
        ) else {
            throw DebugLaunchConfigurationResolutionError.noRustBinaryConfiguration
        }
        let configuration = target.configuration
        let moduleURL = target.moduleURL
        let runOptions = target.runOptions

        let executableURL: URL
        if let preBuiltExecutableURL, fileExists(preBuiltExecutableURL.standardizedFileURL) {
            executableURL = preBuiltExecutableURL.standardizedFileURL
        } else {
            let targetRoot: URL
            if let configured = runOptions.environment["CARGO_TARGET_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !configured.isEmpty {
                if configured.hasPrefix("/") {
                    targetRoot = URL(fileURLWithPath: configured, isDirectory: true)
                } else {
                    targetRoot = moduleURL.appendingPathComponent(configured, isDirectory: true)
                }
            } else {
                targetRoot = moduleURL.appendingPathComponent("target", isDirectory: true)
            }
            let primaryCandidate = targetRoot
                .appendingPathComponent("debug", isDirectory: true)
                .appendingPathComponent(configuration.name + executableSuffix)
                .standardizedFileURL
            let workspaceCandidate = workspaceURL
                .appendingPathComponent("target", isDirectory: true)
                .appendingPathComponent("debug", isDirectory: true)
                .appendingPathComponent(configuration.name + executableSuffix)
                .standardizedFileURL
            if fileExists(primaryCandidate) {
                executableURL = primaryCandidate
            } else if fileExists(workspaceCandidate) {
                executableURL = workspaceCandidate
            } else {
                throw DebugLaunchConfigurationResolutionError.rustExecutableNotBuilt(
                    primaryCandidate,
                    binary: configuration.name
                )
            }
        }

        let workingDirectory = resolvedWorkingDirectory(
            runOptions: runOptions,
            fallback: moduleURL,
            workspaceURL: workspaceURL
        )
        var arguments: [String: ToolingJSONValue] = [
            "program": .string(executableURL.path),
            "cwd": .string(workingDirectory.path),
            "stopOnEntry": .bool(false)
        ]
        let programArguments = RunArgumentParser.parse(runOptions.arguments)
        if !programArguments.isEmpty {
            arguments["args"] = .array(programArguments.map(ToolingJSONValue.string))
        }
        if !runOptions.environment.isEmpty {
            arguments["env"] = .object(runOptions.environment.mapValues(ToolingJSONValue.string))
        }
        return DebugLaunchConfiguration(
            name: configuration.name,
            request: .launch,
            arguments: arguments
        )
    }

    private func resolvedWorkingDirectory(
        runOptions: RunOptions?,
        fallback: URL,
        workspaceURL: URL
    ) -> URL {
        let configured = runOptions?.workingDirectoryPath
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !configured.isEmpty else { return fallback.standardizedFileURL }
        return URL(
            fileURLWithPath: configured,
            relativeTo: workspaceURL
        ).standardizedFileURL
    }

    private func contains(_ fileURL: URL, inModule modulePath: String?, workspaceURL: URL) -> Bool {
        let moduleURL = workspaceURL
            .appendingPathComponent(modulePath ?? "", isDirectory: true)
            .standardizedFileURL
        let filePath = fileURL.standardizedFileURL.path
        return filePath == moduleURL.path || filePath.hasPrefix(moduleURL.path + "/")
    }

    private func moduleDepth(_ modulePath: String?) -> Int {
        (modulePath ?? "").split(separator: "/").count
    }

}
