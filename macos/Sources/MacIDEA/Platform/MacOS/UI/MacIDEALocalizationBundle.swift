import Combine
import Foundation
import MacIDEACoreContracts
import ObjectiveC.runtime

/// Dynamic `Bundle` subclass installed once on `Bundle.main` so all SwiftUI
/// `LocalizedStringKey` (`Text("...")`, `Button("...")`, `Menu("...")`) and
/// AppKit localized lookups resolve cleanly through enabled declarative
/// Language Pack plugins while keeping `en.lproj` as the sole host bundle.
private final class MacIDEALocalizationBundle: Bundle, @unchecked Sendable {
    override func localizedString(
        forKey key: String,
        value: String?,
        table tableName: String?
    ) -> String {
        if (tableName == nil || tableName == "Localizable"),
           let translated = MacIDEALocalizationRuntime.shared.translateIfActive(key) {
            return translated
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}

/// Main-actor observable bridge over `MacIDEALocalizationRuntime` driving
/// instant, zero-restart UI refreshes across all open windows, Settings, and
/// plugin toggles.
@MainActor
final class MacIDEALocalizationCenter: ObservableObject {
    static let shared = MacIDEALocalizationCenter()

    @Published private(set) var revision: UInt64 = 0
    @Published private(set) var activeLocaleID: String = "en"
    @Published private(set) var availableLanguages: [AvailableLanguagePack] = [.builtInEnglish]

    private static var hasInstalledBundleOverride = false
    private var observer: NSObjectProtocol?

    private init() {
        refreshFromRuntime()
        observer = NotificationCenter.default.addObserver(
            forName: MacIDEALocalizationRuntime.didChangeNotification,
            object: MacIDEALocalizationRuntime.shared,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshFromRuntime()
            }
        }
    }

    var viewIdentity: String {
        "\(activeLocaleID)#\(revision)"
    }

    static func installMainBundleLocalizationOverride() {
        guard !hasInstalledBundleOverride else { return }
        hasInstalledBundleOverride = true
        object_setClass(Bundle.main, MacIDEALocalizationBundle.self)
    }

    func refreshFromRuntime() {
        let runtime = MacIDEALocalizationRuntime.shared
        let nextLocaleID = runtime.activeLocaleID
        let nextLanguages = runtime.availableLanguages()
        let nextRevision = runtime.revision
        if activeLocaleID != nextLocaleID {
            activeLocaleID = nextLocaleID
        }
        if availableLanguages != nextLanguages {
            availableLanguages = nextLanguages
        }
        if revision != nextRevision {
            revision = nextRevision
        }
    }
}
