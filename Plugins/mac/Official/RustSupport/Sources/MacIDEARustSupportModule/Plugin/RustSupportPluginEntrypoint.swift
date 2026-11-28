import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

@MainActor
@objc(MacIDEARustSupportPluginEntrypoint)
public final class RustSupportPluginEntrypoint: NSObject, MacIDEAPluginEntrypoint {
    public override init() { super.init() }

    public func moduleFactories(context: PluginHostContext) throws -> [ModuleFactory] {
        let executionHost = context.service(.languageExecution) as? any LanguageExecutionHostProviding
        let projectToolHost = context.service(.languageProjectTools) as? any LanguageProjectToolHostProviding
        return [
            ModuleFactory(
                manifest: RustExecutionModule.moduleManifest,
                contributions: RustExecutionModule.moduleContributions
            ) {
                RustExecutionModule(executionHost: executionHost, projectToolHost: projectToolHost)
            },
            ModuleFactory(manifest: RustLanguageServerModule.moduleManifest) {
                RustLanguageServerModule()
            }
        ]
    }
}
