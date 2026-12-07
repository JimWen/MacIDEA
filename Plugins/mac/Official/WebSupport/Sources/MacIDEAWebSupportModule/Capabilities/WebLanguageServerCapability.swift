import Foundation
import MacIDEACoreContracts

/// Web stack language server roles supported by `WebSupport`.
public enum WebLanguageServerRole: String, CaseIterable, Equatable, Sendable {
    case typeScript
    case html
    case css
}

/// Resolution result for probing a Web language server executable with clean fallback
/// when the server is not yet installed.
public enum WebLanguageServerResolution: Equatable, Sendable {
    case available(
        configuration: LanguageServerExtensionConfiguration,
        executablePath: String,
        source: WebToolSource
    )
    case unavailable(
        configuration: LanguageServerExtensionConfiguration,
        installHint: String
    )

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

@MainActor
public final class WebLanguageServerCapability: NSObject,
    LanguageServerExtensionProviding,
    LanguageServerInitializationOptionsProviding,
    LanguageServerDocumentLanguageIdentifiersProviding,
    LanguageSyntaxExtensionProviding {
    public nonisolated static let typeScriptConfiguration = LanguageServerExtensionConfiguration(
        languageID: webLanguageID,
        displayName: "TypeScript / JavaScript",
        executableNames: ["typescript-language-server", "vtsls"],
        arguments: ["--stdio"],
        validationArguments: ["--version"],
        languageIdentifier: "javascript"
    )

    public nonisolated static let documentLanguageIdentifiersByExtension: [String: String] = [
        "cjs": "javascript",
        "cts": "typescript",
        "js": "javascript",
        "jsx": "javascriptreact",
        "mjs": "javascript",
        "mts": "typescript",
        "ts": "typescript",
        "tsx": "typescriptreact"
    ]

    public nonisolated static let htmlConfiguration = LanguageServerExtensionConfiguration(
        languageID: "html",
        displayName: "HTML Language Server",
        executableNames: ["vscode-html-language-server"],
        arguments: ["--stdio"],
        validationArguments: ["--version"],
        languageIdentifier: "html"
    )

    public nonisolated static let cssConfiguration = LanguageServerExtensionConfiguration(
        languageID: "css",
        displayName: "CSS Language Server",
        executableNames: ["vscode-css-language-server"],
        arguments: ["--stdio"],
        validationArguments: ["--version"],
        languageIdentifier: "css"
    )

    public nonisolated static let companionConfigurations: [LanguageServerExtensionConfiguration] = [
        htmlConfiguration,
        cssConfiguration
    ]

    public let configuration = typeScriptConfiguration
    public let languageIdentifiersByExtension = documentLanguageIdentifiersByExtension
    public let syntaxProfile = WebSyntaxProfiles.node
    public let initializationOptions: ToolingJSONValue? = .object([
        "hostInfo": .string("MacIDEA"),
        "preferences": .object([
            "includeInlayParameterNameHints": .string("literals"),
            "includeInlayFunctionLikeReturnTypeHints": .bool(true),
            "includeCompletionsForModuleExports": .bool(true)
        ])
    ])
    public let lifecycle: any LanguageServerExtensionLifecycle

    init(lifecycle: any LanguageServerExtensionLifecycle) {
        self.lifecycle = lifecycle
    }

    /// Resolves the appropriate LSP configuration and executable path for the given Web role,
    /// returning an `.unavailable` descriptor with installation guidance when missing.
    public nonisolated static func resolveServer(
        role: WebLanguageServerRole,
        discovery: WebToolchainDiscovery,
        workspacePath: String? = nil
    ) -> WebLanguageServerResolution {
        let config: LanguageServerExtensionConfiguration
        let installHint: String
        switch role {
        case .typeScript:
            config = typeScriptConfiguration
            installHint = "Install with `npm install -g typescript-language-server typescript` or `@vtsls/language-server`."
        case .html:
            config = htmlConfiguration
            installHint = "Install with `npm install -g vscode-langservers-extracted`."
        case .css:
            config = cssConfiguration
            installHint = "Install with `npm install -g vscode-langservers-extracted`."
        }

        if let candidate = discovery.resolveFirst(
            among: config.executableNames,
            workspacePath: workspacePath
        ) {
            return .available(
                configuration: config,
                executablePath: candidate.executablePath,
                source: candidate.source
            )
        }
        return .unavailable(configuration: config, installHint: installHint)
    }

    /// Resolves LSP `initializationOptions` enriched with project-local `tsserver` path
    /// or `tsconfig.json` awareness when available.
    public nonisolated static func initializationOptions(
        tsConfig: WebTSConfigSummary?,
        tsServerPath: String? = nil
    ) -> ToolingJSONValue {
        var preferences: [String: ToolingJSONValue] = [
            "includeInlayParameterNameHints": .string("literals"),
            "includeInlayFunctionLikeReturnTypeHints": .bool(true),
            "includeCompletionsForModuleExports": .bool(true)
        ]
        if let moduleResolution = tsConfig?.moduleResolution, !moduleResolution.isEmpty {
            preferences["importModuleSpecifierPreference"] = .string(
                moduleResolution.lowercased().contains("node") ? "non-relative" : "shortest"
            )
        }
        var root: [String: ToolingJSONValue] = [
            "hostInfo": .string("MacIDEA"),
            "preferences": .object(preferences)
        ]
        if let tsServerPath, !tsServerPath.isEmpty {
            root["tsserver"] = .object(["path": .string(tsServerPath)])
        }
        return .object(root)
    }
}

@MainActor
final class WebLanguageServerLifecycle: LanguageServerExtensionLifecycle {
    private var running: @MainActor () -> Bool = { false }
    private var stopAction: @MainActor () -> Void = {}

    var isRunning: Bool { running() }

    func attach(
        isRunning: @escaping @MainActor () -> Bool,
        stop: @escaping @MainActor () -> Void
    ) {
        running = isRunning
        stopAction = stop
    }

    func stop() {
        stopAction()
    }
}
