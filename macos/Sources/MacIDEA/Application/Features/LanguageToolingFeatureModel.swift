import Combine
import Foundation
import MacIDEALanguageIntelligenceModule

/// Owns language-provider selection and workspace-scoped language-server UI state.
/// Protocol/session ownership remains in LanguageToolingSessionManager; this model
/// coordinates the feature without exposing that workflow to views.
@MainActor
final class LanguageToolingFeatureModel: ObservableObject {
    @Published private(set) var catalog: LanguageProviderCatalog {
        didSet { updateCommandProvider() }
    }
    private var commandDocument: EditorDocument?
    private var locationObservation: AnyCancellable?
    private var syntaxObservation: AnyCancellable?
    private var commandProvider: LanguageProviderDescriptor?
    private var syntaxRevision: UInt64 = 0
    private var localCommandFeatures: LanguageServerFeatureSet = []
    var activeProviderOffersLanguageServer: Bool {
        commandProvider?.capabilities.contains(.languageServer) == true
    }

    var activeCommandFeatures: LanguageServerFeatureSet {
        // Plugin/settings writes refresh synchronously on the main actor. Cover registry writes
        // from a worker before their main-actor notification has been delivered.
        if syntaxRevision != LanguageSyntaxProfileRegistry.shared.revision { updateLocalCommandFeatures() }
        guard let sessions = sessionsProvider() else { return [] }
        let negotiated = commandProvider.flatMap { sessions.languageServerFeatures[$0.id] } ?? []
        return negotiated.union(localCommandFeatures)
    }

    func selectCommandDocument(_ document: EditorDocument?) {
        guard commandDocument !== document else { return }
        commandDocument = document
        locationObservation = document?.locationDidChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.updateCommandProvider()
        }
        updateCommandProvider()
    }

    private func updateCommandProvider() {
        commandProvider = commandDocument.flatMap { catalog.provider(for: $0.url) }
        updateLocalCommandFeatures()
    }

    private func updateLocalCommandFeatures() {
        syntaxRevision = LanguageSyntaxProfileRegistry.shared.revision
        guard let url = commandDocument?.url else { localCommandFeatures = []; return }
        localCommandFeatures = sessionsProvider()?.localCommandFeatures(
            for: url, languageID: commandProvider?.languageIdentifier(for: url)
        ) ?? []
    }
    @Published private(set) var catalogSnapshot: LanguageProviderCatalogSnapshot
    @Published private(set) var disabledProviderIDs: Set<String> = []
    private(set) var startupFailures: [String: String] = [:]
    private var providersAwaitingCandidates: Set<String> = []

    private let catalogSource: any LanguageProviderCatalogSource
    private let preferences: any WorkspaceLanguageServerPreferencesStoring
    private var workspaceURL: URL?
    private var sourceSnapshot: LanguageProviderCatalogSnapshot
    private var sessionsProvider: @MainActor () -> LanguageToolingSessionManager?
    private var documentsProvider: (@MainActor () -> [EditorDocument])?
    private var activateDocument: (@MainActor (EditorDocument) -> Bool)?
    private var notify: (@MainActor (String) -> Void)?

    init(
        catalogSource: any LanguageProviderCatalogSource,
        catalogSnapshot: LanguageProviderCatalogSnapshot,
        preferences: any WorkspaceLanguageServerPreferencesStoring,
        sessionsProvider: @escaping @MainActor () -> LanguageToolingSessionManager?
    ) {
        self.catalogSource = catalogSource
        self.preferences = preferences
        self.sourceSnapshot = catalogSnapshot
        self.catalogSnapshot = catalogSnapshot
        catalog = catalogSnapshot.catalog
        self.sessionsProvider = sessionsProvider
        syntaxObservation = NotificationCenter.default.publisher(
            for: LanguageSyntaxProfileRegistry.didChangeNotification, object: LanguageSyntaxProfileRegistry.shared
        ).sink { @Sendable [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.syntaxProfilesDidChange() }
            } else {
                Task { @MainActor [weak self] in self?.syntaxProfilesDidChange() }
            }
        }
    }

    private func syntaxProfilesDidChange() {
        guard commandDocument != nil else { return }
        objectWillChange.send()
        updateLocalCommandFeatures()
    }

    func configure(
        documentsProvider: @escaping @MainActor () -> [EditorDocument],
        activateDocument: @escaping @MainActor (EditorDocument) -> Bool,
        notify: @escaping @MainActor (String) -> Void
    ) {
        self.documentsProvider = documentsProvider
        self.activateDocument = activateDocument
        self.notify = notify
    }

    func configureSessions(
        provider: @escaping @MainActor () -> LanguageToolingSessionManager?
    ) {
        sessionsProvider = provider
        updateLocalCommandFeatures()
    }

    func resetWorkspaceState() {
        startupFailures.removeAll()
        providersAwaitingCandidates.removeAll()
    }

    func reloadCatalog(for workspaceURL: URL?) {
        self.workspaceURL = workspaceURL?.standardizedFileURL
        // Restore the workspace choice before document or plugin activation.
        // Runtime resets must not erase explicit user preferences.
        disabledProviderIDs = self.workspaceURL.map { preferences.disabledProviderIDs(for: $0) } ?? []
        resetWorkspaceState()
        let snapshot = catalogSource.load(workspaceURL: workspaceURL)
        sourceSnapshot = snapshot
        sessionsProvider()?.updateCatalog(snapshot.catalog)
        updateSessionCatalog(sessionsProvider()?.catalogSnapshot)
    }

    func updateSessionCatalog(_ sessionCatalog: LanguageProviderCatalog?) {
        catalog = sessionCatalog ?? sourceSnapshot.catalog
        catalogSnapshot = LanguageProviderCatalogSnapshot(
            catalog: catalog,
            schemaVersion: sourceSnapshot.schemaVersion,
            origin: sourceSnapshot.origin,
            issues: sourceSnapshot.issues
        )
    }

    func isDisabled(_ providerID: String) -> Bool {
        disabledProviderIDs.contains(providerID)
    }

    func setEnabled(_ enabled: Bool, providerID: String) {
        guard let workspaceURL else { return }
        if enabled {
            disabledProviderIDs.remove(providerID)
        } else {
            disabledProviderIDs.insert(providerID)
        }
        preferences.saveDisabledProviderIDs(disabledProviderIDs, for: workspaceURL)
        if enabled {
            synchronizeOpenDocuments(providerID: providerID)
        } else {
            providersAwaitingCandidates.remove(providerID)
            sessionsProvider()?.recordLanguageServerLog(
                providerID: providerID,
                level: .warning,
                message: "Language server disabled in this workspace",
                detail: "Manual stop"
            )
            sessionsProvider()?.stopLanguageServer(providerID: providerID)
        }
    }

    func toolConfigurationDidChange(providerID: String) {
        startupFailures[providerID] = nil
        sessionsProvider()?.stopLanguageServer(providerID: providerID)
        sessionsProvider()?.recordLanguageServerLog(
            providerID: providerID,
            level: .info,
            message: "Language server tool configuration changed",
            detail: "Workspace language server preference preserved"
        )
    }

    func markActivationSucceeded(providerID: String) {
        startupFailures[providerID] = nil
        providersAwaitingCandidates.remove(providerID)
    }

    func awaitCandidates(providerID: String) {
        providersAwaitingCandidates.insert(providerID)
    }

    func markActivationFailed(providerID: String, descriptor: LanguageProviderDescriptor, error: Error) {
        providersAwaitingCandidates.remove(providerID)
        let message = error.localizedDescription
        guard startupFailures[providerID] != message else { return }
        startupFailures[providerID] = message
        sessionsProvider()?.recordLanguageServerLog(
            providerID: providerID,
            level: .error,
            message: "Language server activation failed",
            detail: message
        )
        notify?("Could not start \(descriptor.displayName) language server: \(message)")
    }

    func shouldRetryCandidate(providerID: String) -> Bool {
        startupFailures[providerID] != nil || providersAwaitingCandidates.contains(providerID)
    }

    private func synchronizeOpenDocuments(providerID: String) {
        for document in documentsProvider?() ?? [] where catalog.provider(for: document.url)?.id == providerID {
            _ = activateDocument?(document)
        }
    }
}
