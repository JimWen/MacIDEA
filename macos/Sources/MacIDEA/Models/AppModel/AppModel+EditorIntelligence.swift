import Foundation

struct LanguageSessionChromeSignature: Equatable {
    var features: [String: LanguageServerFeatureSet]
    var states: [String: LanguageServerSessionState]
    var infos: [String: LanguageServerInfo]
}

extension AppModel {
    func handleLanguageSessionChange() {
        refreshEditorDiagnosticsStore()
        let signature = LanguageSessionChromeSignature(
            features: languageToolingSessionsIfActive?.languageServerFeatures ?? [:],
            states: languageToolingSessionsIfActive?.languageServerStates ?? [:],
            infos: languageToolingSessionsIfActive?.languageServerInfos ?? [:]
        )
        guard signature != languageSessionChromeSignature else { return }
        languageSessionChromeSignature = signature
        scheduleObjectWillChangeRelay()
    }

    func refreshEditorDiagnosticsStore() {
        editorDiagnosticsStore.replace(
            EditorDiagnostic.fromLanguageServerDiagnostics(languageDiagnostics)
        )
    }

    func withCoalescedObjectWillChangeRelay<T>(_ body: () throws -> T) rethrows -> T {
        relayCoalesceDepth += 1
        defer {
            relayCoalesceDepth -= 1
            if relayCoalesceDepth == 0 && hasPendingCoalescedRelay {
                hasPendingCoalescedRelay = false
                scheduleObjectWillChangeRelay()
            }
        }
        return try body()
    }

    func scheduleCodeVisionRefreshIfNeeded(for document: EditorDocument) {
        let documentID = document.id
        codeVisionRefreshTasks.removeValue(forKey: documentID)?.task.cancel()
        guard javaFeature.handles(fileURL: document.url) else { return }
        let taskID = UUID()
        let task = Task { @MainActor [weak self, weak document] in
            defer {
                if self?.codeVisionRefreshTasks[documentID]?.id == taskID {
                    self?.codeVisionRefreshTasks.removeValue(forKey: documentID)
                }
            }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, let document else { return }
            guard self.javaFeature.handles(fileURL: document.url) else { return }
            await self.refreshCodeVision(for: document.url)
        }
        codeVisionRefreshTasks[documentID] = (id: taskID, task: task)
    }

    func cancelCodeVisionRefresh(for documentID: UUID) {
        codeVisionRefreshTasks.removeValue(forKey: documentID)?.task.cancel()
    }

    func cancelAllCodeVisionRefreshes() {
        for entry in codeVisionRefreshTasks.values {
            entry.task.cancel()
        }
        codeVisionRefreshTasks.removeAll()
    }

    func refreshCodeVision(for fileURL: URL) async {
        let normalizedURL = fileURL.standardizedFileURL
        guard normalizedURL.pathExtension.lowercased() == "java",
              let document = openDocuments.first(where: { $0.url.standardizedFileURL == normalizedURL }),
              !document.isReadOnly,
              let workspaceRoot = workspaceURL else { return }
        await javaFeature.refreshCodeVision(
            for: document,
            projectFiles: projectFiles,
            workspaceRoot: workspaceRoot
        )
    }

    func showBlame(for fileURL: URL) {
        toggleBlame(for: fileURL)
    }

    func toggleBlame(for fileURL: URL) {
        let normalizedURL = fileURL.standardizedFileURL
        if blameVisibleURL == normalizedURL {
            blameVisibleURL = nil
            return
        }
        if activeDocument?.url.standardizedFileURL != normalizedURL {
            openFile(normalizedURL)
        }
        blameVisibleURL = normalizedURL
        Task { @MainActor [weak self] in
            guard let self,
                  let gitFeature = await self.activateGitModule() else { return }
            let blameLines = await gitFeature.loadBlame(for: normalizedURL)
            guard self.blameVisibleURL == normalizedURL else { return }
            if blameLines.isEmpty {
                self.blameVisibleURL = nil
                self.showNotification("No Git blame annotations available for \(normalizedURL.lastPathComponent)")
            }
        }
    }

    func hideBlame() {
        blameVisibleURL = nil
    }

    func findUsages(for hint: JavaCodeVisionHint, in fileURL: URL) {
        editorCaret = EditorCaret(
            url: fileURL.standardizedFileURL,
            line: hint.line,
            utf16Column: hint.utf16Column
        )
        findReferences()
    }

    func releaseClosedDocumentCaches(for document: EditorDocument) {
        cancelCodeVisionRefresh(for: document.id)
        let normalizedURL = document.url.standardizedFileURL
        services.workspaceTextEditUndoController.handleDocumentClosed(document)
        languageToolingSessionsIfActive?.closeDocument(normalizedURL)
        gitFeatureIfActive?.clearDocumentCaches(for: normalizedURL)
        if blameVisibleURL == normalizedURL {
            blameVisibleURL = nil
        }
        virtualDocumentProviderIDs.removeValue(forKey: normalizedURL)
        if !languageEditContexts.isEmpty {
            languageEditContexts = languageEditContexts.filter { _, context in
                context.requestURL != normalizedURL
                    && context.buffers[normalizedURL] == nil
                    && context.synchronized[normalizedURL] == nil
            }
        }
        if (languageDiagnostics[normalizedURL] ?? []).isEmpty {
            editorDiagnosticsStore.replaceDiagnostics(for: normalizedURL, diagnostics: [])
        }
        if editorChrome.documentSymbolsURL == normalizedURL {
            editorChrome.updateDocumentSymbols([], for: nil)
        }
        if openDocuments.count <= 1 && openDocuments.first?.id == document.id {
            editorCaret = nil
            editorSelectedText = ""
            editorChrome.updateDocumentSymbols([], for: nil)
        }
        if javaFeature.handles(fileURL: normalizedURL) {
            javaFeature.close(document)
        }
    }

    func releaseSessionDocumentAndIndexCaches() {
        // When the search feature is active, `workspaceFeature.reset()` triggers its
        // ordered `invalidateIndex` path (awaited during `shutdownModuleRuntime()`).
        // Only fall back to direct lightweight invalidation when no search feature owns it.
        if searchFeatureIfActive == nil, let closingWorkspaceURL = workspaceURL {
            invalidateWorkspaceSearchIndexForLightweightIntelligence(
                at: closingWorkspaceURL,
                rules: settings.fileVisibilityRules
            )
        }
        workspaceFeature.reset()
        documentFeature.reset()
        mediaFeature.reset()
        services.workspaceTextEditUndoController.reset()
        editorDiagnosticsStore.reset()
        editorChrome.reset()
    }

    func resetStandaloneSessionState() {
        languageEditContexts.removeAll()
        services.workspaceTextEditUndoController.reset()
        documentFeature.reset()
        mediaFeature.reset()
        editorDiagnosticsStore.reset()
        editorChrome.reset()
    }
}
