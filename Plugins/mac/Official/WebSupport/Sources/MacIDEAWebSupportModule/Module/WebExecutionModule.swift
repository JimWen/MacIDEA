import Foundation
import MacIDEACoreContracts
import MacIDEALanguageExtensionSupport
import MacIDEAModuleAPI

@MainActor
public final class WebExecutionModule: MacIDEAModule {
    public static let moduleManifest = OfficialPluginCatalog.moduleManifestV2(
        for: .languageExecutionExtension(webLanguageID)
    )!

    public let manifest = moduleManifest
    private let executionHost: (any LanguageExecutionHostProviding)?
    private var capability: WebExecutionCapability?
    private var executionResource: LanguageExecutionResource?

    public init(executionHost: (any LanguageExecutionHostProviding)? = nil) {
        self.executionHost = executionHost
    }

    public func activate(context: ModuleContext) async throws {
        guard let executionHost else {
            throw LanguageExtensionHostError.missingExecutionHost(languageID: webLanguageID)
        }
        await releaseCapabilities()
        guard executionResource == nil else {
            throw LanguageExecutionLifecycleError.cleanupIncomplete(displayName: "Web")
        }
        let sessions = try LanguageExecutionResource.register(
            executionHost: executionHost,
            displayName: "Web",
            context: context
        )
        executionResource = sessions
        capability = WebExecutionCapability(sessionFactory: { sessions.makeSession() })
    }

    public func prepareForSleep() async throws {}
    public func sleep() async { await releaseCapabilities() }
    public func shutdown() async { await releaseCapabilities() }

    public func exportedCapabilities() -> [ModuleCapabilityID: AnyObject] {
        var values: [ModuleCapabilityID: AnyObject] = [:]
        if let capability {
            values[.languageExecutionExtension(webLanguageID)] = capability
            values[.languageTestingExtension(webLanguageID)] = capability
            values[.languageDebugExtension(webLanguageID)] = capability
        }
        return values
    }

    private func releaseCapabilities() async {
        executionResource?.retire()
        capability = nil
        if let resource = executionResource {
            await resource.stopModuleResource()
            if executionResource === resource, !resource.isModuleResourceActive {
                executionResource = nil
            }
        }
    }
}
