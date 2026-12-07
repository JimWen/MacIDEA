import Foundation
import MacIDEAModuleAPI

extension AppModel {
    var pluginSnapshots: [PluginManagementSnapshot] {
        services.pluginManager.snapshots
    }

    var pluginManagementIssues: [PluginManagementIssue] {
        services.pluginManager.issues
    }

    /// Fail-closed check for whether a specific plugin ID is installed, enabled,
    /// and not suppressed by Safe Mode.
    func isPluginEnabled(_ pluginID: PluginID) -> Bool {
        guard let snapshot = pluginSnapshots.first(where: { $0.id == pluginID }) else {
            return false
        }
        return snapshot.isEnabled && !snapshot.isSuppressedBySafeMode
    }

    /// Whether HTML floating browser bar and built-in live preview are active.
    /// Strictly gated on Web Support or HTML Support being enabled.
    var isWebPreviewEnabled: Bool {
        isPluginEnabled(PluginID("dev.macidea.plugin.web-support"))
            || isPluginEnabled(PluginID("dev.macidea.plugin.html-support"))
    }

    /// Whether HTML/CSS/JS/TS smart tag editing, Emmet-lite, and Web Cmd+Click links are active.
    var isWebEditingAssistanceEnabled: Bool {
        isWebPreviewEnabled
            || isPluginEnabled(PluginID("dev.macidea.plugin.css-support"))
    }

    /// Whether CSS/HTML/JS/TS gutter color swatches are active.
    var isCSSColorSwatchEnabled: Bool {
        isPluginEnabled(PluginID("dev.macidea.plugin.css-support"))
            || isWebPreviewEnabled
    }

    /// Returns whether a language's owning plugin is currently enabled.
    /// When an official or installed language bundle owns `languageID`, disabling
    /// or quarantining it cleanly suppresses host environment probes, Settings
    /// pages, External Libraries, and runnable gutter markers for that language.
    func isLanguageSupportEnabled(languageID: String) -> Bool {
        let normalized = languageID.lowercased()
        if let snapshot = pluginSnapshots.first(where: {
            $0.manifest.languageSupports?.contains(where: { $0.id == normalized }) == true
        }) {
            return snapshot.isEnabled && !snapshot.isSuppressedBySafeMode
        }
        return true
    }

    func applyPluginEnabledChanges(_ changes: [PluginID: Bool]) async -> Set<PluginID> {
        let snapshotsByID = Dictionary(uniqueKeysWithValues: pluginSnapshots.map { ($0.id, $0) })
        let closesDatabase = changes.contains { pluginID, enabled in
            !enabled && snapshotsByID[pluginID]?.manifest.modules.contains {
                $0.manifest.id == .database
            } == true
        }
        if closesDatabase, selectedSidebar == .database {
            selectedSidebar = .project
            await Task.yield()
        }

        var appliedPluginIDs: Set<PluginID> = []
        for pluginID in changes.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let enabled = changes[pluginID] else { continue }
            do {
                try await services.pluginManager.setEnabled(enabled, for: pluginID)
                appliedPluginIDs.insert(pluginID)
            } catch {
                showNotification(error.localizedDescription)
            }
        }
        objectWillChange.send()
        if !isWebPreviewEnabled {
            stopWebPreviewServer()
        }
        if !appliedPluginIDs.isEmpty {
            _ = refreshProjectEnvironmentSnapshot()
        }
        return appliedPluginIDs
    }

    func installPluginPackage() {
        guard let packageURL = platformUI.chooseDirectory(
            title: "Install Plugin Package",
            prompt: "Install"
        ) else { return }
        do {
            try services.pluginManager.installPackage(at: packageURL)
            objectWillChange.send()
        } catch {
            showNotification(error.localizedDescription)
        }
    }

    func rollbackPlugin(_ pluginID: PluginID) {
        do {
            try services.pluginManager.rollback(pluginID)
            objectWillChange.send()
        } catch {
            showNotification(error.localizedDescription)
        }
    }

    func uninstallPlugin(_ pluginID: PluginID) {
        Task { @MainActor in
            do {
                try await services.pluginManager.uninstall(pluginID)
                objectWillChange.send()
            } catch {
                showNotification(error.localizedDescription)
            }
        }
    }
}
