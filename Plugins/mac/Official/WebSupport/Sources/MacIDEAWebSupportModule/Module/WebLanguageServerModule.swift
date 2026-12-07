import MacIDEACoreContracts
import MacIDEAModuleAPI

@MainActor
public final class WebLanguageServerModule: MacIDEAModule {
    public static let moduleManifest = OfficialPluginCatalog.moduleManifestV2(
        for: .languageServerExtension(webLanguageID)
    )!

    public let manifest = moduleManifest
    private var capability: WebLanguageServerCapability?

    public init() {}

    public func activate(context: ModuleContext) async throws {
        let lifecycle = WebLanguageServerLifecycle()
        context.resources.register(WebLanguageServerResource(lifecycle: lifecycle))
        capability = WebLanguageServerCapability(lifecycle: lifecycle)
    }

    public func prepareForSleep() async throws {}
    public func sleep() async { releaseCapability() }
    public func shutdown() async { releaseCapability() }

    public func exportedCapabilities() -> [ModuleCapabilityID: AnyObject] {
        capability.map { [.languageServerExtension(webLanguageID): $0] } ?? [:]
    }

    private func releaseCapability() {
        capability?.lifecycle.stop()
        capability = nil
    }
}

@MainActor
private final class WebLanguageServerResource: ModuleResource {
    let moduleResourceKind = "language-server-session"
    private let lifecycle: any LanguageServerExtensionLifecycle

    init(lifecycle: any LanguageServerExtensionLifecycle) {
        self.lifecycle = lifecycle
    }

    var isModuleResourceActive: Bool { lifecycle.isRunning }

    func stopModuleResource() async {
        lifecycle.stop()
        await lifecycle.waitUntilStopped()
    }
}
