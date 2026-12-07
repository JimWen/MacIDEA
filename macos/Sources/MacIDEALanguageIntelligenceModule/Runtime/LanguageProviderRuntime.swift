import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

package enum LanguageServerRuntimeResolution: Sendable, Equatable {
    case notRequired
    case available(URL)
    case unavailable(String)
}

package enum JDTLSLaunchResourcesResolution: Sendable, Equatable {
    case notRequired
    case available(JDTLSLaunchResources)
    case unavailable(String)
}

@MainActor
package final class StdioLanguageProviderRuntime: LanguageProviderRuntime {
    package let descriptor: LanguageProviderDescriptor
    private let runtimeService: any LanguageToolRuntimePort
    private let languageServerLaunch: LanguageServerLaunchDescriptor?
    private let languageServerCore: any LanguageServerRuntimeCore
    private let languageServerExecutableResolver: ((LanguageProviderDescriptor) -> URL?)?
    private let languageServerRuntimeResolver: ((LanguageProviderDescriptor) -> LanguageServerRuntimeResolution)?
    private let jdtlsLaunchResourcesResolver: ((
        LanguageProviderDescriptor,
        URL
    ) -> JDTLSLaunchResourcesResolution)?
    private let languageServerCacheDirectory: URL?
    private weak var processRegistry: (any LanguageServerProcessRegistry)?
    private let moduleID: ModuleID
    private var runtimeUnavailableMessage: String?

    package var supportsLanguageServerSession: Bool {
        languageServerLaunch != nil
    }

    package var unavailableToolingMessage: String? {
        if let runtimeUnavailableMessage { return runtimeUnavailableMessage }
        guard let command = languageServerLaunch?.executableNames.first else { return nil }
        return runtimeService.missingLanguageToolMessage(command)
    }

    package init(
        descriptor: LanguageProviderDescriptor,
        runtimeService: any LanguageToolRuntimePort,
        languageServerLaunch: LanguageServerLaunchDescriptor? = nil,
        languageServerCore: any LanguageServerRuntimeCore,
        languageServerExecutableResolver: ((LanguageProviderDescriptor) -> URL?)? = nil,
        languageServerRuntimeResolver: ((LanguageProviderDescriptor) -> LanguageServerRuntimeResolution)? = nil,
        jdtlsLaunchResourcesResolver: ((
            LanguageProviderDescriptor,
            URL
        ) -> JDTLSLaunchResourcesResolution)? = nil,
        languageServerCacheDirectory: URL? = nil,
        processRegistry: (any LanguageServerProcessRegistry)? = nil,
        moduleID: ModuleID = .languageIntelligence
    ) {
        self.descriptor = descriptor
        self.runtimeService = runtimeService
        self.languageServerLaunch = languageServerLaunch
        self.languageServerCore = languageServerCore
        self.languageServerExecutableResolver = languageServerExecutableResolver
        self.languageServerRuntimeResolver = languageServerRuntimeResolver
        self.jdtlsLaunchResourcesResolver = jdtlsLaunchResourcesResolver
        self.languageServerCacheDirectory = languageServerCacheDirectory
        self.processRegistry = processRegistry
        self.moduleID = moduleID
    }

    package func makeLanguageServerSession() -> (any LanguageServerSession)? {
        runtimeUnavailableMessage = nil
        guard let languageServerLaunch else { return nil }
        let executableURL = if let languageServerExecutableResolver {
            languageServerExecutableResolver(descriptor)
        } else {
            languageServerLaunch.executableNames.lazy.compactMap({
                self.runtimeService.executableOnPath($0)
            }).first
        }
        guard let executableURL else { return nil }
        let runtimeExecutableURL: URL?
        switch languageServerRuntimeResolver?(descriptor) ?? .notRequired {
        case .notRequired:
            runtimeExecutableURL = nil
        case .available(let executableURL):
            runtimeExecutableURL = executableURL
        case .unavailable(let message):
            runtimeUnavailableMessage = message
            return nil
        }
        let jdtlsLaunchResources: JDTLSLaunchResources?
        switch jdtlsLaunchResourcesResolver?(descriptor, executableURL) ?? .notRequired {
        case .notRequired:
            jdtlsLaunchResources = nil
        case .available(let resources):
            jdtlsLaunchResources = resources
        case .unavailable(let message):
            runtimeUnavailableMessage = message
            return nil
        }
        let environment = LanguageServerLaunchEnvironment.enriched(
            base: runtimeService.languageToolProcessEnvironment(),
            launchEnvironment: languageServerLaunch.environment,
            executableURL: executableURL,
            providerID: descriptor.id,
            runtimeService: runtimeService
        )
        return LanguageServerRuntimeSession(
            providerID: descriptor.id,
            executableURL: executableURL,
            arguments: languageServerLaunch.arguments,
            environment: environment,
            initializationOptions: languageServerLaunch.initializationOptions,
            runtimeExecutableURL: runtimeExecutableURL,
            jdtlsLaunchResources: jdtlsLaunchResources,
            cacheDirectoryURL: languageServerCacheDirectory,
            core: languageServerCore,
            processRegistry: processRegistry,
            moduleID: moduleID
        )
    }

}

@MainActor
package final class StdioLanguageProviderRuntimeFactory: LanguageProviderRuntimeFactory {
    private let runtimeService: any LanguageToolRuntimePort
    private let languageServerCore: any LanguageServerRuntimeCore
    private let languageServerExecutableResolver: ((LanguageProviderDescriptor) -> URL?)?
    private let languageServerRuntimeResolver: ((LanguageProviderDescriptor) -> LanguageServerRuntimeResolution)?
    private let jdtlsLaunchResourcesResolver: ((
        LanguageProviderDescriptor,
        URL
    ) -> JDTLSLaunchResourcesResolution)?
    private let languageServerCacheDirectory: URL?
    private weak var processRegistry: (any LanguageServerProcessRegistry)?
    private let moduleID: ModuleID

    package init(
        runtimeService: any LanguageToolRuntimePort,
        languageServerCore: any LanguageServerRuntimeCore,
        languageServerExecutableResolver: ((LanguageProviderDescriptor) -> URL?)? = nil,
        languageServerRuntimeResolver: ((LanguageProviderDescriptor) -> LanguageServerRuntimeResolution)? = nil,
        jdtlsLaunchResourcesResolver: ((
            LanguageProviderDescriptor,
            URL
        ) -> JDTLSLaunchResourcesResolution)? = nil,
        languageServerCacheDirectory: URL? = nil,
        processRegistry: (any LanguageServerProcessRegistry)? = nil,
        moduleID: ModuleID = .languageIntelligence
    ) {
        self.runtimeService = runtimeService
        self.languageServerCore = languageServerCore
        self.languageServerExecutableResolver = languageServerExecutableResolver
        self.languageServerRuntimeResolver = languageServerRuntimeResolver
        self.jdtlsLaunchResourcesResolver = jdtlsLaunchResourcesResolver
        self.languageServerCacheDirectory = languageServerCacheDirectory
        self.processRegistry = processRegistry
        self.moduleID = moduleID
    }

    package func makeRuntime(
        for descriptor: LanguageProviderDescriptor
    ) -> (any LanguageProviderRuntime)? {
        let languageServerLaunch = descriptor.capabilities.contains(.languageServer)
            ? descriptor.languageServerLaunch
            : nil
        guard languageServerLaunch != nil else { return nil }
        return StdioLanguageProviderRuntime(
            descriptor: descriptor,
            runtimeService: runtimeService,
            languageServerLaunch: languageServerLaunch,
            languageServerCore: languageServerCore,
            languageServerExecutableResolver: languageServerExecutableResolver,
            languageServerRuntimeResolver: languageServerRuntimeResolver,
            jdtlsLaunchResourcesResolver: jdtlsLaunchResourcesResolver,
            languageServerCacheDirectory: languageServerCacheDirectory,
            processRegistry: processRegistry,
            moduleID: moduleID
        )
    }

    package func makeRuntime(
        for descriptor: LanguageProviderDescriptor,
        languageServerLaunch: LanguageServerLaunchDescriptor,
        ownerModuleID: ModuleID
    ) -> (any LanguageProviderRuntime)? {
        StdioLanguageProviderRuntime(
            descriptor: descriptor,
            runtimeService: runtimeService,
            languageServerLaunch: languageServerLaunch,
            languageServerCore: languageServerCore,
            languageServerExecutableResolver: languageServerExecutableResolver,
            languageServerRuntimeResolver: languageServerRuntimeResolver,
            jdtlsLaunchResourcesResolver: jdtlsLaunchResourcesResolver,
            languageServerCacheDirectory: languageServerCacheDirectory,
            processRegistry: processRegistry,
            moduleID: ownerModuleID
        )
    }
}

/// Shared launch & validation environment enrichment for stdio language servers so
/// both `--version` probing and server startup resolve wrapper runtimes consistently.
@MainActor
package enum LanguageServerLaunchEnvironment {
    package static func enriched(
        base: [String: String],
        launchEnvironment: [String: String] = [:],
        executableURL: URL,
        providerID: String,
        runtimeService: any LanguageToolRuntimePort
    ) -> [String: String] {
        var environment = base
        environment.merge(launchEnvironment) { _, configured in configured }
        let executableDirectory = executableURL.standardizedFileURL.deletingLastPathComponent().path
        let existingPathEntries = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var seenPathEntries = Set(existingPathEntries)
        var pathPrefix: [String] = []
        if !executableDirectory.isEmpty && seenPathEntries.insert(executableDirectory).inserted {
            pathPrefix.append(executableDirectory)
        }
        // Append the discovered `node` runtime directory only as a fallback when no
        // sibling `node` exists beside the selected wrapper and the directory is not
        // already in `PATH`, so a fallback manager never overrides a user-selected Node.
        var pathSuffix: [String] = []
        if providerID == "node" || providerID == "html" || providerID == "css" {
            let siblingNodePath = executableURL.standardizedFileURL
                .deletingLastPathComponent()
                .appendingPathComponent("node")
                .path
            let hasSiblingNode = runtimeService.executableURL(at: siblingNodePath) != nil
            if !hasSiblingNode, let nodeURL = runtimeService.executableOnPath("node") {
                let nodeDirectory = nodeURL.standardizedFileURL.deletingLastPathComponent().path
                if !nodeDirectory.isEmpty && seenPathEntries.insert(nodeDirectory).inserted {
                    pathSuffix.append(nodeDirectory)
                }
            }
        }
        if !pathPrefix.isEmpty || !pathSuffix.isEmpty {
            environment["PATH"] = (pathPrefix + existingPathEntries + pathSuffix).joined(separator: ":")
        }
        return environment
    }
}
