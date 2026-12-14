import Combine
import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

package enum LanguageTestRunState: Equatable, Sendable {
    case idle
    case running
    case passed
    case failed(exitCode: Int32)
    case cancelled
}

@MainActor
package final class LanguageTestService: ObservableObject {
    @Published package private(set) var itemsByProviderID: [String: [LanguageTestItem]] = [:]
    @Published package private(set) var state: LanguageTestRunState = .idle
    @Published package private(set) var activePlan: LanguageTestPlan?
    @Published package private(set) var output = ""
    @Published package private(set) var errorMessage: String?

    private let catalog: LanguageProviderCatalog
    private let registry: LanguageTestProviderRegistry
    private let executableResolver: any RunExecutableResolving
    private let processFactory: () -> any StreamingProcess
    private let extensionRequiredLanguageIDs: Set<String>
    private let manifestFileReader: (URL, Int) -> Data?
    private var process: (any StreamingProcess)?
    private var extensionSession: (any LanguageExecutionSession)?
    private var languageTestExtensions: [String: RegisteredLanguageTestExtension] = [:]
    private var activeOperationID: String?
    private let maximumOutputCharacters = 400_000
    private let maximumManifestFileBytes = 2 * 1024 * 1024

    package init(
        catalog: LanguageProviderCatalog = .compatibilityFallback,
        registry: LanguageTestProviderRegistry? = nil,
        executableResolver: any RunExecutableResolving,
        processFactory: @escaping () -> any StreamingProcess,
        extensionRequiredLanguageIDs: Set<String> = [],
        manifestFileReader: @escaping (URL, Int) -> Data? = { _, _ in nil }
    ) {
        self.catalog = catalog
        self.registry = registry ?? .standard(catalog: catalog)
        self.executableResolver = executableResolver
        self.processFactory = processFactory
        self.extensionRequiredLanguageIDs = extensionRequiredLanguageIDs
        self.manifestFileReader = manifestFileReader
    }

    package var isRunning: Bool { state == .running }

    @discardableResult
    package func registerLanguageTestExtension(
        _ provider: any LanguageTestExtensionProviding,
        support: LanguageSupportDeclaration
    ) -> Bool {
        guard provider.languageID == support.id,
              support.testingModuleID != nil else { return false }
        cancelDiscovery()
        languageTestExtensions[support.id] = RegisteredLanguageTestExtension(
            support: support,
            provider: provider
        )
        return true
    }

    package func unregisterLanguageTestExtension(languageID: String) {
        if activePlan?.providerID == languageID { stop() }
        cancelDiscovery()
        languageTestExtensions[languageID] = nil
        itemsByProviderID[languageID] = nil
    }

    private var discoveryTask: Task<Void, Never>?
    private var discoveryGeneration: UInt64 = 0

    package func cancelDiscovery() {
        discoveryGeneration &+= 1
        discoveryTask?.cancel()
        discoveryTask = nil
    }

    deinit { discoveryTask?.cancel() }

    /// Only collect provider references on the main actor. Automatic refresh
    /// does not delay run readiness. Explicit refresh can join the returned task.
    @discardableResult
    package func discover(workspaceURL: URL, files: [URL]) -> Task<Void, Never> {
        cancelDiscovery()
        let generation = discoveryGeneration
        typealias Discover = @Sendable (LanguageTestContext, [String]) async throws -> [LanguageTestItem]
        var providers: [(String, Discover)] = []
        var needsPaths = false
        for descriptor in catalog.descriptors where descriptor.capabilities.contains(.testing) {
            let id = descriptor.id
            if let registration = languageTestExtensions[id], let provider = registration.provider {
                let background = provider as? any BackgroundLanguageTestDiscovering
                needsPaths = true
                let discover: Discover = { context, paths in
                    let request = LanguageTestExtensionDiscoveryRequest(relativeProjectFilePaths: paths)
                    let items: [LanguageTestExtensionItem]
                    if let background {
                        items = try background.discoverTests(for: request, projectFileNames: context.projectFileNames)
                    } else {
                        items = try await MainActor.run {
                            try Task.checkCancellation()
                            return try registration.provider?.discoverTests(for: request) ?? []
                        }
                    }
                    return items.compactMap {
                        Self.testItem(from: $0, providerID: id, workspaceURL: context.workspaceURL)
                    }
                }
                providers.append((id, discover))
            } else if !extensionRequiredLanguageIDs.contains(id), let provider = registry.provider(id: id) {
                let discover: Discover = { context, _ in provider.discoverTests(context: context) }
                providers.append((id, discover))
            }
        }
        let task = Task.detached(priority: .utility) { [weak self, providers, needsPaths] in
            var result: [String: [LanguageTestItem]] = [:]
            var failure: String?
            if !providers.isEmpty {
                let context = LanguageTestContext(workspaceURL: workspaceURL, projectFiles: files)
                guard !Task.isCancelled else { return }
                let paths = needsPaths ? Self.relativeProjectPaths(context.projectFiles, workspaceURL: workspaceURL) : []
                for (id, discover) in providers {
                    guard !Task.isCancelled else { return }
                    do {
                        let items = try await discover(context, paths)
                        if !items.isEmpty { result[id] = items }
                    } catch {
                        failure = error.localizedDescription
                    }
                }
            }
            await MainActor.run { [weak self, result, failure] in
                guard let self, !Task.isCancelled, self.discoveryGeneration == generation else { return }
                self.discoveryTask = nil
                if self.itemsByProviderID != result { self.itemsByProviderID = result }
                if let failure { self.errorMessage = failure }
            }
        }
        discoveryTask = task
        return task
    }

    package func replaceDiscoveredItems(
        _ items: [LanguageTestItem],
        providerID: String
    ) {
        if items.isEmpty {
            itemsByProviderID[providerID] = nil
        } else {
            itemsByProviderID[providerID] = items
        }
    }

    @discardableResult
    package func run(
        providerID: String,
        scope: LanguageTestScope,
        workspaceURL: URL,
        projectFiles: [URL] = [],
        options: RunOptions = RunOptions()
    ) -> Bool {
        stop(markCancelled: false)
        output = ""
        errorMessage = nil
        let root = workspaceURL.standardizedFileURL
        do {
            let plan: LanguageTestPlan
            let extensionProvider = languageTestExtensions[providerID]?.provider
            if extensionRequiredLanguageIDs.contains(providerID), extensionProvider == nil {
                throw LanguageTestPlanError.extensionNotActive(providerID)
            }
            if let extensionProvider {
                let request = LanguageTestExtensionRequest(
                    scope: try extensionScope(scope, workspaceURL: root),
                    relativeProjectFilePaths: Self.relativeProjectPaths(
                        projectFiles,
                        workspaceURL: root
                    )
                )
                let extensionPlan: LanguageTestExtensionPlan
                if let manifestAware = extensionProvider as? any LanguageTestManifestAwareExtensionProviding {
                    var manifestFiles: [String: Data] = [:]
                    for relativeManifestPath in Self.manifestRelativePaths(
                        fileNames: manifestAware.testManifestFileNames,
                        scope: request.scope
                    ) {
                        let manifestURL = root.appendingPathComponent(relativeManifestPath).standardizedFileURL
                        guard manifestURL.path.hasPrefix(root.path + "/") else { continue }
                        if let data = manifestFileReader(manifestURL, maximumManifestFileBytes),
                           data.count <= maximumManifestFileBytes {
                            manifestFiles[relativeManifestPath] = data
                        }
                    }
                    extensionPlan = try manifestAware.testPlan(for: request, manifestFiles: manifestFiles)
                } else {
                    extensionPlan = try extensionProvider.testPlan(for: request)
                }
                plan = LanguageTestPlan(
                    providerID: providerID,
                    label: extensionPlan.label,
                    frameworkID: extensionPlan.frameworkID,
                    launchPlan: Self.sharedLaunchPlan(from: extensionPlan.launchPlan)
                )
            } else {
                guard let provider = registry.provider(id: providerID) else {
                    throw LanguageTestPlanError.unsupportedProvider(providerID)
                }
                plan = try provider.testPlan(
                    scope: scope,
                    context: LanguageTestContext(
                        workspaceURL: root,
                        projectFiles: projectFiles
                    )
                )
            }
            let resolved = try executableResolver.resolve(
                plan.launchPlan,
                projectURL: root,
                options: options
            )
            let workingDirectory = try resolvedWorkingDirectory(
                plan.launchPlan.workingDirectory,
                workspaceURL: root
            )
            let operationID = UUID().uuidString
            activeOperationID = operationID
            activePlan = plan
            state = .running
            append("$ \(resolved.executableURL.lastPathComponent) \(plan.launchPlan.arguments.joined(separator: " "))\n\n")
            if let extensionProvider {
                let session = extensionProvider.makeTestExecutionSession()
                configureExtensionSession(session, operationID: operationID)
                extensionSession = session
                try session.start(LanguageExecutionProcessRequest(
                    operationID: operationID,
                    executablePath: resolved.executableURL.path,
                    arguments: plan.launchPlan.arguments,
                    workingDirectory: workingDirectory.path,
                    environment: resolved.environment
                ))
            } else {
                let process = processFactory()
                configureProcess(process, operationID: operationID)
                self.process = process
                try process.start(ProcessRequest(
                    operationID: operationID,
                    executablePath: resolved.executableURL.path,
                    arguments: plan.launchPlan.arguments,
                    workingDirectory: workingDirectory.path,
                    environment: resolved.environment
                ))
            }
            return true
        } catch {
            process?.stop()
            process = nil
            extensionSession?.stop()
            extensionSession = nil
            activeOperationID = nil
            activePlan = nil
            state = .failed(exitCode: -1)
            errorMessage = error.localizedDescription
            append(error.localizedDescription + "\n")
            return false
        }
    }

    package func stop() { stop(markCancelled: true) }

    package func reset() {
        cancelDiscovery()
        stop(markCancelled: false)
        itemsByProviderID = [:]
        activePlan = nil
        output = ""
        errorMessage = nil
        state = .idle
    }

    package func clearOutput() { output = "" }

    private func stop(markCancelled: Bool) {
        let wasRunning = state == .running
        activeOperationID = nil
        process?.stop()
        process = nil
        extensionSession?.stop()
        extensionSession = nil
        if wasRunning && markCancelled { state = .cancelled }
        else if !markCancelled { state = .idle }
    }

    private func resolvedWorkingDirectory(
        _ value: String,
        workspaceURL: URL
    ) throws -> URL {
        let candidate: URL
        if value.isEmpty || value == "." {
            candidate = workspaceURL
        } else if value.hasPrefix("/") {
            candidate = URL(fileURLWithPath: value, isDirectory: true).standardizedFileURL
        } else {
            candidate = workspaceURL.appendingPathComponent(value, isDirectory: true).standardizedFileURL
        }
        guard candidate.path == workspaceURL.path || candidate.path.hasPrefix(workspaceURL.path + "/") else {
            throw LanguageTestPlanError.fileOutsideWorkspace(candidate)
        }
        return candidate
    }

    private func append(_ text: String) {
        output += text
        if output.count > maximumOutputCharacters {
            output.removeFirst(output.count - maximumOutputCharacters)
        }
    }

    private func configureProcess(_ process: any StreamingProcess, operationID: String) {
        process.onOutput = { [weak self] chunk in
            Task { @MainActor [weak self] in
                guard self?.activeOperationID == operationID else { return }
                self?.append(chunk)
            }
        }
        process.onTermination = { [weak self] exitCode in
            Task { @MainActor [weak self] in
                self?.finish(operationID: operationID, exitCode: exitCode)
            }
        }
    }

    private func configureExtensionSession(
        _ session: any LanguageExecutionSession,
        operationID: String
    ) {
        session.onOutput = { [weak self] chunk in
            Task { @MainActor [weak self] in
                guard self?.activeOperationID == operationID else { return }
                self?.append(chunk)
            }
        }
        session.onTermination = { [weak self] exitCode in
            Task { @MainActor [weak self] in
                self?.finish(operationID: operationID, exitCode: exitCode)
            }
        }
        session.onStateChange = { [weak self] event in
            guard event.operationID == operationID,
                  event.state == .failed else { return }
            Task { @MainActor [weak self] in
                guard let self, self.activeOperationID == operationID else { return }
                if let message = event.message, !message.isEmpty {
                    self.errorMessage = message
                    self.append(message + "\n")
                }
                self.finish(operationID: operationID, exitCode: event.exitCode ?? 1)
            }
        }
    }

    private func finish(operationID: String, exitCode: Int32) {
        guard activeOperationID == operationID else { return }
        state = exitCode == 0 ? .passed : .failed(exitCode: exitCode)
        activeOperationID = nil
        process = nil
        extensionSession = nil
    }

    nonisolated private static func relativeProjectPaths(_ files: [URL], workspaceURL: URL) -> [String] {
        let root = workspaceURL.standardizedFileURL.path
        let prefix = root == "/" ? "/" : root + "/"
        let prefixLength = prefix.count
        return files.compactMap { url -> String? in
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { return nil }
            return String(path.dropFirst(prefixLength))
        }.sorted()
    }

    private func relativePath(_ fileURL: URL, workspaceURL: URL) -> String? {
        let filePath = fileURL.standardizedFileURL.path
        let rootPath = workspaceURL.standardizedFileURL.path
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard filePath.hasPrefix(prefix) else { return nil }
        return String(filePath.dropFirst(prefix.count))
    }

    nonisolated private static func testItem(
        from item: LanguageTestExtensionItem,
        providerID: String,
        workspaceURL: URL
    ) -> LanguageTestItem? {
        let kind: LanguageTestItemKind
        switch item.kind {
        case .workspace: kind = .workspace
        case .file: kind = .file
        case .testCase: kind = .testCase
        }
        let fileURL: URL?
        if let path = item.relativeFilePath {
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
            fileURL = workspaceURL.appendingPathComponent(path).standardizedFileURL
        } else {
            fileURL = nil
        }
        return LanguageTestItem(
            id: item.id,
            providerID: providerID,
            label: item.label,
            kind: kind,
            fileURL: fileURL
        )
    }

    private func extensionScope(
        _ scope: LanguageTestScope,
        workspaceURL: URL
    ) throws -> LanguageTestExtensionScope {
        switch scope {
        case .workspace:
            return .workspace
        case .file(let fileURL):
            guard let path = relativePath(fileURL, workspaceURL: workspaceURL) else {
                throw LanguageTestPlanError.fileOutsideWorkspace(fileURL)
            }
            return .file(relativePath: path)
        case .testCase(let identifier, let fileURL):
            let path: String?
            if let fileURL {
                guard let relative = relativePath(fileURL, workspaceURL: workspaceURL) else {
                    throw LanguageTestPlanError.fileOutsideWorkspace(fileURL)
                }
                path = relative
            } else {
                path = nil
            }
            return .testCase(identifier: identifier, relativeFilePath: path)
        }
    }

    private static func manifestRelativePaths(
        fileNames: [String],
        scope: LanguageTestExtensionScope
    ) -> [String] {
        let validFileNames = fileNames.compactMap { raw -> String? in
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty,
                  !normalized.contains("/"),
                  !normalized.contains("\\"),
                  !normalized.contains("\0"),
                  normalized != ".",
                  normalized != ".." else {
                return nil
            }
            return normalized
        }
        guard !validFileNames.isEmpty else { return [] }

        var ancestorDirectories: [String] = []
        let targetRelativePath: String?
        switch scope {
        case .workspace:
            targetRelativePath = nil
        case .file(let path):
            targetRelativePath = path
        case .testCase(_, let path):
            targetRelativePath = path
        }
        if let targetRelativePath {
            let components = targetRelativePath.split(separator: "/").map(String.init)
            if components.count > 1 {
                for depth in stride(from: components.count - 1, through: 1, by: -1) {
                    let prefix = components.prefix(depth)
                    guard !prefix.contains(".."), !prefix.contains(".") else { continue }
                    ancestorDirectories.append(prefix.joined(separator: "/"))
                }
            }
        }
        ancestorDirectories.append("")

        var result: [String] = []
        var seen = Set<String>()
        for directory in ancestorDirectories {
            for fileName in validFileNames {
                let relative = directory.isEmpty ? fileName : "\(directory)/\(fileName)"
                if seen.insert(relative).inserted {
                    result.append(relative)
                }
            }
        }
        return result
    }

    private static func sharedLaunchPlan(
        from plan: LanguageRunExtensionPlan
    ) -> SharedLaunchPlan {
        let executable: SharedLaunchPlan.Executable
        switch plan.executable {
        case .toolchain(let id): executable = .toolchain(id)
        case .command(let command): executable = .command(command)
        }
        return SharedLaunchPlan(
            executable: executable,
            arguments: plan.arguments,
            workingDirectory: plan.workingDirectory,
            environment: plan.environment
        )
    }
}

@MainActor
private final class RegisteredLanguageTestExtension {
    let support: LanguageSupportDeclaration
    weak var provider: (any LanguageTestExtensionProviding)?

    init(
        support: LanguageSupportDeclaration,
        provider: any LanguageTestExtensionProviding
    ) {
        self.support = support
        self.provider = provider
    }
}
