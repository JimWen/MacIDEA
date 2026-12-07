import Foundation
import MacIDEAApplicationKernel
import MacIDEACoreContracts
import MacIDEAModuleAPI
import MacIDEAWebSupportModule
import Testing

@MainActor
struct WebSupportModuleTests {
    @Test
    func manifestMatchesOfficialCatalogAndEntrypointCreatesLazyFactories() throws {
        let packageURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(contentsOf: packageURL.appendingPathComponent("plugin.json"))
        )
        #expect(OfficialPluginCatalog.manifests.contains(manifest))
        let factories = try WebSupportPluginEntrypoint().moduleFactories(context: .empty)
        #expect(factories.map(\.manifest) == manifest.modules.map(\.manifest))
        #expect(factories.map(\.contributions) == manifest.modules.map(\.contributions))
    }

    @Test
    func lspExecutionTestAndDebugActivateAndReleaseCleanly() async throws {
        let runtime = ModuleRuntime()
        let workspace = BuiltInModuleCatalog.manifest(for: .workspace)!
        try runtime.register(ModuleFactory(manifest: workspace) {
            WebTestWorkspaceModule(manifest: workspace)
        })
        let resolver = WebTestServiceResolver()
        for factory in try WebSupportPluginEntrypoint().moduleFactories(context: PluginHostContext(resolver: resolver)) {
            try runtime.register(factory)
        }
        try runtime.validateGraph()

        do {
            let lsp = try #require(
                try await runtime.activateCapability(.languageServerExtension(webLanguageID))
                    as? any LanguageServerExtensionProviding
            )
            #expect(lsp.configuration.executableNames == ["typescript-language-server", "vtsls"])
            #expect(lsp.configuration.arguments == ["--stdio"])
            let initOptions = try #require(lsp as? any LanguageServerInitializationOptionsProviding)
            #expect(initOptions.initializationOptions != nil)
            let syntax = try #require(lsp as? any LanguageSyntaxExtensionProviding)
            #expect(syntax.syntaxProfile == WebSyntaxProfiles.node)

            let run = try #require(
                try await runtime.activateCapability(.languageExecutionExtension(webLanguageID))
                    as? any LanguageRunExtensionProviding
            )
            let test = try #require(
                try await runtime.activateCapability(.languageTestingExtension(webLanguageID))
                    as? any LanguageTestExtensionProviding
            )
            let debug = try #require(
                try await runtime.activateCapability(.languageDebugExtension(webLanguageID))
                    as? any LanguageDebugExtensionProviding
            )

            let tsLaunch = try run.launchPlan(for: LanguageRunExtensionRequest(
                relativeFilePath: "src/server.ts",
                arguments: ["--port", "3000"]
            ))
            #expect(tsLaunch.executable == .toolchain("project-tsx"))
            #expect(tsLaunch.arguments == ["src/server.ts", "--port", "3000"])

            let jsLaunch = try run.launchPlan(for: LanguageRunExtensionRequest(
                relativeFilePath: "scripts/migrate.mjs"
            ))
            #expect(jsLaunch.executable == .toolchain("project-node"))
            #expect(jsLaunch.arguments == ["scripts/migrate.mjs"])

            let casePlan = try test.testPlan(for: LanguageTestExtensionRequest(
                scope: .testCase(identifier: "adds numbers", relativeFilePath: "src/math.test.ts"),
                relativeProjectFilePaths: ["package.json", "yarn.lock", "jest.config.ts", "src/math.test.ts"]
            ))
            #expect(casePlan.frameworkID == "jest")
            #expect(casePlan.launchPlan.executable == .command("yarn"))
            #expect(casePlan.launchPlan.arguments == ["jest", "src/math.test.ts", "-t", "adds numbers"])

            #expect(debug.debugAdapterLaunch.adapterID == "pwa-node")
            #expect(debug.debugAdapterLaunch.transport == .nodeServer)
            #expect(debug.debugAdapterLaunch.executableNames == ["node"])

            let session = run.makeExecutionSession()
            try session.start(LanguageExecutionProcessRequest(
                operationID: "web-run",
                executablePath: "/fixture/node",
                arguments: ["index.js"]
            ))
            await #expect(throws: ModuleRuntimeError.activeLeasesPreventSleep(
                module: .languageExecutionExtension(webLanguageID),
                reasons: ["Language execution web-run"]
            )) {
                try await runtime.sleep(.languageExecutionExtension(webLanguageID))
            }

            try await runtime.setEnabled(false, for: .languageExecutionExtension(webLanguageID))
            #expect(!session.isRunning)
            #expect(try runtime.snapshot(for: .languageExecutionExtension(webLanguageID)).activity.activeResourceCount == 0)
            #expect(try runtime.snapshot(for: .languageExecutionExtension(webLanguageID)).activity.activeLeaseCount == 0)
        } catch {
            await runtime.shutdownAll()
            throw error
        }
        await runtime.shutdownAll()
    }
}

@MainActor
private final class WebTestServiceResolver: PluginHostServiceResolving {
    let execution = WebTestExecutionHost()
    func service(_ id: PluginHostServiceID) -> AnyObject? {
        id == .languageExecution ? execution : nil
    }
}

@MainActor
private final class WebTestExecutionHost: LanguageExecutionHostProviding {
    func makeSession(ownerModuleID _: ModuleID) -> any LanguageExecutionSession {
        WebTestExecutionSession()
    }
}

@MainActor
private final class WebTestExecutionSession: LanguageExecutionSession {
    var isRunning = false
    var onOutput: (@Sendable (String) -> Void)?
    var onTermination: (@Sendable (Int32) -> Void)?
    var onStateChange: (@Sendable (LanguageExecutionLifecycleEvent) -> Void)?
    func start(_ request: LanguageExecutionProcessRequest) throws { isRunning = true }
    func stop() { isRunning = false }
    func stopAndWait() async -> Bool { stop(); return true }
}

@MainActor
private final class WebTestWorkspaceModule: MacIDEAModule {
    let manifest: ModuleManifest
    init(manifest: ModuleManifest) { self.manifest = manifest }
    func activate(context _: ModuleContext) async throws {}
    func prepareForSleep() async throws {}
    func sleep() async {}
    func shutdown() async {}
    func exportedCapabilities() -> [ModuleCapabilityID: AnyObject] { [.workspaceFoundation: self] }
}
