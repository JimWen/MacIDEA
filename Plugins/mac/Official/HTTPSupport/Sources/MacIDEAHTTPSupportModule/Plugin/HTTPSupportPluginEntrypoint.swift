import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

@MainActor
@objc(MacIDEAHTTPSupportPluginEntrypoint)
public final class HTTPSupportPluginEntrypoint: NSObject, MacIDEAPluginEntrypoint {
    public override init() { super.init() }

    public func moduleFactories(context: PluginHostContext) throws -> [ModuleFactory] {
        let sidecar = context.service(.sidecarV1) as? any PluginSidecarExecuting
        let storage = context.service(.storageV1) as? any PluginStorageProviding
        let secrets = context.service(.secretsV1) as? any PluginSecretsProviding
        let uiFeedback = context.service(.uiFeedbackV1) as? any PluginUIFeedbackProviding
        return [
            ModuleFactory(
                manifest: HTTPClientToolModule.moduleManifest,
                contributions: HTTPClientToolModule.moduleContributions
            ) {
                HTTPClientToolModule(
                    sidecar: sidecar,
                    storage: storage,
                    secrets: secrets,
                    uiFeedback: uiFeedback
                )
            }
        ]
    }
}
