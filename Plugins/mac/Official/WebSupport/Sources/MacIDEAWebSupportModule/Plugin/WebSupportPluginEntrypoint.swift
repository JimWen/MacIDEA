import Foundation
import MacIDEACoreContracts
import MacIDEAModuleAPI

@MainActor
@objc(MacIDEAWebSupportPluginEntrypoint)
public final class WebSupportPluginEntrypoint: NSObject, MacIDEAPluginEntrypoint {
    public override init() { super.init() }

    public func moduleFactories(context: PluginHostContext) throws -> [ModuleFactory] {
        let executionHost = context.service(.languageExecution) as? any LanguageExecutionHostProviding
        return [
            ModuleFactory(manifest: WebExecutionModule.moduleManifest) {
                WebExecutionModule(executionHost: executionHost)
            },
            ModuleFactory(manifest: WebLanguageServerModule.moduleManifest) {
                WebLanguageServerModule()
            }
        ]
    }
}
