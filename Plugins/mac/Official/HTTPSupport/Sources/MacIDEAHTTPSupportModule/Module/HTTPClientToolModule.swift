import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

@MainActor
public final class HTTPClientToolModule: MacIDEAModule {
    public static let moduleManifest = OfficialPluginCatalog.httpClientModuleManifest
    public static let moduleContributions = OfficialPluginCatalog.httpClientContributions

    public let manifest = HTTPClientToolModule.moduleManifest

    private let sidecar: (any PluginSidecarExecuting)?
    private let storage: (any PluginStorageProviding)?
    private let secrets: (any PluginSecretsProviding)?
    private let uiFeedback: (any PluginUIFeedbackProviding)?
    private var runtime: HTTPClientRuntime?

    public init(
        sidecar: (any PluginSidecarExecuting)?,
        storage: (any PluginStorageProviding)?,
        secrets: (any PluginSecretsProviding)?,
        uiFeedback: (any PluginUIFeedbackProviding)? = nil
    ) {
        self.sidecar = sidecar
        self.storage = storage
        self.secrets = secrets
        self.uiFeedback = uiFeedback
    }

    public func activate(context: ModuleContext) async throws {
        if runtime == nil {
            runtime = HTTPClientRuntime(
                pluginID: OfficialPluginCatalog.httpClientPluginID,
                sidecar: sidecar,
                storage: storage,
                secrets: secrets,
                uiFeedback: uiFeedback
            )
        }
    }

    public func prepareForSleep() async throws {}

    public func sleep() async {
        runtime?.cancelAllOperations()
        await (sidecar as? any PluginSidecarWorkerResetting)?.resetWorkers()
    }

    public func shutdown() async {
        runtime?.cancelAllOperations()
        await (sidecar as? any PluginSidecarWorkerResetting)?.resetWorkers()
        runtime = nil
    }

    public func exportedCapabilities() -> [ModuleCapabilityID: AnyObject] {
        guard let runtime else { return [:] }
        return [.httpClientTool: runtime]
    }

    public func contributions() -> [ModuleContribution] {
        Self.moduleContributions
    }
}
