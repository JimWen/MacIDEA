import Foundation
import MacIDEACoreContracts
import MacIDEALanguageIntelligenceModule

struct LanguageSyncReceipt: Sendable {
    let revision: UInt64
    let sessionID: String?
    let generation: UInt64
    let needsForce: Bool

    @MainActor
    func apply(
        _ result: Result<LanguageServerDocumentSync, LanguageServerRuntimeFailure>,
        to document: EditorDocument, currentID: String?, currentGeneration: UInt64
    ) {
        guard needsForce, case .success(let sync) = result, sync.wireApplied,
              document.bufferRevision == revision, let sessionID, currentID == sessionID,
              currentGeneration == generation else { return }
        document.requiresFullLanguageServerResync = false
        document.tracksIncrementalLanguageServerDelta = true
    }
}

extension AppModel {
    func updateDeltaTracking(_ document: EditorDocument) {
        let active = languageToolingSessionsIfActive?.languageServerSession(for: document.url)?.isRunning == true
        if effectiveLanguageIntelligenceMode == .lightweight && !active {
            document.tracksIncrementalLanguageServerDelta = false
        } else if !document.requiresFullLanguageServerResync {
            document.tracksIncrementalLanguageServerDelta = true
        }
    }

    // Initial activation and provider-ready replay both enter here.
    func synchronizeSnapshot(
        _ document: EditorDocument, in sessions: LanguageToolingSessionManager, root: URL
    ) throws {
        let session = sessions.languageServerSession(for: document.url) as? LanguageServerRuntimeSession
        let receipt = LanguageSyncReceipt(
            revision: document.bufferRevision, sessionID: session?.sessionIdentity,
            generation: session?.sessionGeneration ?? 0, needsForce: document.requiresFullLanguageServerResync
        )
        let url = document.url
        try sessions.synchronizeLanguageServer(
            for: url, text: document.text, rootURL: root,
            changes: document.takePendingLanguageServerChanges(), forceFullSync: receipt.needsForce
        ) { [weak self, weak document] result in
            guard let self, let document, document.url == url, self.workspaceURL == root,
                  let current = self.languageToolingSessionsIfActive?.languageServerSession(for: url)
                    as? LanguageServerRuntimeSession else { return }
            receipt.apply(result, to: document, currentID: current.sessionIdentity,
                          currentGeneration: current.sessionGeneration)
        }
    }
}
