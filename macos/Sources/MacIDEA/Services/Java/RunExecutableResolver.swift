import Foundation

@MainActor
final class RunExecutableResolver: RunExecutableResolving {
    private let runtimeService: ProjectRuntimeService
    private let toolchainRegistry: RunToolchainRegistry
    private let metadataResolver: (any RunToolchainMetadataResolving)?
    private var metadataByProject: [String: [String: RunToolchainMetadata]] = [:]

    init(
        runtimeService: ProjectRuntimeService,
        toolchainRegistry: RunToolchainRegistry? = nil,
        metadataResolver: (any RunToolchainMetadataResolving)? = nil
    ) {
        self.runtimeService = runtimeService
        self.toolchainRegistry = toolchainRegistry ?? .standard()
        self.metadataResolver = metadataResolver
    }

    func resolve(
        _ plan: SharedLaunchPlan,
        projectURL: URL,
        options: RunOptions
    ) throws -> ResolvedRunExecutable {
        let planEnvironment = plan.environment.merging(options.environment) { _, userValue in userValue }
        let normalizedProjectURL = projectURL.standardizedFileURL
        let searchDirectoryURL = Self.preferredToolSearchDirectory(
            for: plan,
            projectURL: normalizedProjectURL
        )

        switch plan.executable {
        case .toolchain(let id):
            let resolved = try toolchainRegistry.resolve(
                identifier: id,
                projectURL: normalizedProjectURL,
                searchDirectoryURL: searchDirectoryURL,
                options: options,
                runtimeService: runtimeService
            )
            return ResolvedRunExecutable(
                executableURL: resolved.executableURL,
                environment: resolved.environment.merging(planEnvironment) { _, override in override }
            )

        case .command(let command):
            guard let executable = runtimeService.executableOnPath(
                command,
                projectURL: normalizedProjectURL,
                searchDirectoryURL: searchDirectoryURL
            ) else {
                throw RunExecutableResolutionError(
                    message: runtimeService.missingToolMessage(command)
                )
            }
            return ResolvedRunExecutable(
                executableURL: executable,
                environment: runtimeService.processEnvironment(
                    forExecutable: executable,
                    companionCommands: Self.isNodeHostedCommand(command) ? ["node"] : [],
                    projectURL: normalizedProjectURL,
                    searchDirectoryURL: searchDirectoryURL,
                    overrides: planEnvironment
                )
            )
        }
    }

    private static func preferredToolSearchDirectory(
        for plan: SharedLaunchPlan,
        projectURL: URL
    ) -> URL {
        let root = projectURL.standardizedFileURL
        let workingDir = plan.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        var baseDirectory = root
        if !workingDir.isEmpty, workingDir != ".", !workingDir.hasPrefix("/") {
            let candidate = root.appendingPathComponent(workingDir, isDirectory: true).standardizedFileURL
            if candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") {
                baseDirectory = candidate
            }
        }

        let valueFlags: Set<String> = [
            "-t", "--test-name-pattern", "-p", "--project", "-c", "--config",
            "-r", "--require", "--import", "--loader", "--conditions", "--cwd"
        ]
        var skipNext = false
        for argument in plan.arguments {
            if skipNext {
                skipNext = false
                continue
            }
            if argument == "--" {
                continue
            }
            if argument.hasPrefix("-") {
                if valueFlags.contains(argument) {
                    skipNext = true
                }
                continue
            }
            guard Self.looksLikeRelativeWebFilePath(argument) else { continue }
            let fileURL = baseDirectory.appendingPathComponent(argument).standardizedFileURL
            guard fileURL.path.hasPrefix(root.path + "/") else { continue }
            let directory = fileURL.deletingLastPathComponent().standardizedFileURL
            if directory.path == root.path || directory.path.hasPrefix(root.path + "/") {
                return directory
            }
        }
        return baseDirectory
    }

    private static func looksLikeRelativeWebFilePath(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains("\0"),
              !trimmed.contains("\\"),
              !trimmed.split(separator: "/").contains("..") else {
            return false
        }
        let lower = trimmed.lowercased()
        return lower.hasSuffix(".ts")
            || lower.hasSuffix(".tsx")
            || lower.hasSuffix(".mts")
            || lower.hasSuffix(".cts")
            || lower.hasSuffix(".js")
            || lower.hasSuffix(".jsx")
            || lower.hasSuffix(".mjs")
            || lower.hasSuffix(".cjs")
    }

    private static func isNodeHostedCommand(_ command: String) -> Bool {
        switch command {
        case "node", "npm", "pnpm", "yarn", "bun", "bunx", "npx", "tsc", "tsx", "ts-node",
             "vitest", "jest", "prettier", "biome", "eslint":
            return true
        default:
            return false
        }
    }

    func refreshCandidates(projectURL: URL) async {
        guard let metadataResolver else { return }
        let discoveries = toolchainRegistry.discoveries(
            projectURL: projectURL,
            runtimeService: runtimeService,
            excludingTypes: ["java"]
        )
        let metadata = await Task.detached(priority: .utility) {
            var probeCache: [String: RunToolchainMetadata] = [:]
            var result: [String: RunToolchainMetadata] = [:]
            for discovery in discoveries {
                let key = discovery.candidate.type + "\u{0}" + discovery.executableURL.standardizedFileURL.path
                let value: RunToolchainMetadata
                if let cached = probeCache[key] {
                    value = cached
                } else {
                    value = metadataResolver.metadata(
                        for: discovery.executableURL,
                        toolchainType: discovery.candidate.type
                    )
                    probeCache[key] = value
                }
                result[discovery.candidate.id] = value
            }
            return result
        }.value
        guard !Task.isCancelled else { return }
        metadataByProject[projectURL.standardizedFileURL.path] = metadata
    }

    func candidates(projectURL: URL) -> [ProjectToolchainCandidate] {
        let metadata = metadataByProject[projectURL.standardizedFileURL.path] ?? [:]
        return toolchainRegistry
            .candidates(
                projectURL: projectURL,
                runtimeService: runtimeService,
                excludingTypes: ["java"]
            )
            .map { candidate in
                guard let value = metadata[candidate.id] else { return candidate }
                return ProjectToolchainCandidate(
                    id: candidate.id,
                    type: candidate.type,
                    version: value.version,
                    vendor: value.vendor
                )
            }
    }
}
