import Foundation

/// Descriptor of an available UI localization option (built-in English or an
/// enabled declarative Language Pack plugin).
public struct AvailableLanguagePack: Identifiable, Equatable, Hashable, Sendable {
    public let locale: String
    public let displayName: String
    public let nativeName: String
    public let fallbackLocale: String?
    public let pluginID: String?
    public let isBuiltIn: Bool

    public var id: String { locale }

    public init(
        locale: String,
        displayName: String,
        nativeName: String,
        fallbackLocale: String? = "en",
        pluginID: String? = nil,
        isBuiltIn: Bool = false
    ) {
        self.locale = locale
        self.displayName = displayName
        self.nativeName = nativeName
        self.fallbackLocale = fallbackLocale
        self.pluginID = pluginID
        self.isBuiltIn = isBuiltIn
    }

    public static let builtInEnglish = AvailableLanguagePack(
        locale: "en",
        displayName: "English (Built-in)",
        nativeName: "English",
        fallbackLocale: nil,
        pluginID: nil,
        isBuiltIn: true
    )
}

/// Thread-safe, UI-framework-independent localization runtime shared across the
/// host, Core modules, and plugins.
///
/// The host ships English (`en`) as its sole built-in language. Optional
/// declarative Language Pack plugins register their message catalogs here at
/// startup or when hot-toggled in Plugin Management with zero restart.
public final class MacIDEALocalizationRuntime: @unchecked Sendable {
    public static let shared = MacIDEALocalizationRuntime()

    public static let didChangeNotification = Notification.Name("MacIDEALocalizationRuntimeDidChange")

    private struct LoadedPack: Equatable {
        let descriptor: AvailableLanguagePack
        let messages: [String: String]
    }

    private let lock = NSLock()
    private var activeLocaleStorage: String = "en"
    private var packsByPluginID: [String: LoadedPack] = [:]
    private var packsByLocale: [String: LoadedPack] = [:]
    private var revisionStorage: UInt64 = 0

    public init() {}

    public var activeLocaleID: String {
        lock.withLock { activeLocaleStorage }
    }

    public var revision: UInt64 {
        lock.withLock { revisionStorage }
    }

    public func setActiveLocale(_ locale: String) {
        let normalized = Self.normalizeLocale(locale)
        let changed: Bool = lock.withLock {
            let effective = (normalized == "en" || packsByLocale[normalized] != nil)
                ? normalized
                : (Self.prefixMatch(for: normalized, in: packsByLocale)?.descriptor.locale ?? "en")
            guard activeLocaleStorage != effective else { return false }
            activeLocaleStorage = effective
            revisionStorage &+= 1
            return true
        }
        if changed {
            notifyChanged()
        }
    }

    /// Sets the requested locale even before plugins finish registering, so when
    /// a persisted preference (e.g., `zh-Hans`) is loaded before startup plugins
    /// activate, registering the matching pack activates it seamlessly.
    public func restorePersistedLocale(_ locale: String) {
        let normalized = Self.normalizeLocale(locale)
        let changed: Bool = lock.withLock {
            guard activeLocaleStorage != normalized else { return false }
            activeLocaleStorage = normalized
            revisionStorage &+= 1
            return true
        }
        if changed {
            notifyChanged()
        }
    }

    public func registerPack(
        pluginID: String,
        locale: String,
        displayName: String,
        nativeName: String,
        fallbackLocale: String? = "en",
        messages: [String: String]
    ) {
        let normalized = Self.normalizeLocale(locale)
        let descriptor = AvailableLanguagePack(
            locale: normalized,
            displayName: displayName,
            nativeName: nativeName,
            fallbackLocale: fallbackLocale,
            pluginID: pluginID,
            isBuiltIn: false
        )
        let pack = LoadedPack(descriptor: descriptor, messages: messages)
        let changed: Bool = lock.withLock {
            // Re-registering an identical pack (e.g. when a new project window initializes
            // its own service container) must stay idempotent so we do not bump `revision`
            // and trigger a full SwiftUI view-tree teardown across every open window.
            if packsByPluginID[pluginID] == pack && packsByLocale[normalized] == pack {
                return false
            }
            if let old = packsByPluginID[pluginID] {
                packsByLocale.removeValue(forKey: old.descriptor.locale)
            }
            packsByPluginID[pluginID] = pack
            packsByLocale[normalized] = pack
            revisionStorage &+= 1
            return true
        }
        if changed {
            notifyChanged()
        }
    }

    public func unregisterPack(pluginID: String) {
        let removed: Bool = lock.withLock {
            guard let existing = packsByPluginID.removeValue(forKey: pluginID) else {
                return false
            }
            if packsByLocale[existing.descriptor.locale]?.descriptor.pluginID == pluginID {
                packsByLocale.removeValue(forKey: existing.descriptor.locale)
            }
            if activeLocaleStorage == existing.descriptor.locale {
                activeLocaleStorage = "en"
            }
            revisionStorage &+= 1
            return true
        }
        if removed {
            notifyChanged()
        }
    }

    public func clearAllPacks() {
        lock.withLock {
            packsByPluginID.removeAll()
            packsByLocale.removeAll()
            activeLocaleStorage = "en"
            revisionStorage &+= 1
        }
        notifyChanged()
    }

    public func hasPack(for locale: String) -> Bool {
        let normalized = Self.normalizeLocale(locale)
        if normalized == "en" { return true }
        return lock.withLock {
            packsByLocale[normalized] != nil || Self.prefixMatch(for: normalized, in: packsByLocale) != nil
        }
    }

    public func availableLanguages() -> [AvailableLanguagePack] {
        lock.withLock {
            let extras = packsByLocale.values
                .map(\.descriptor)
                .sorted { $0.locale < $1.locale }
            return [.builtInEnglish] + extras
        }
    }

    /// Returns a plugin-provided translation if a non-English pack is active and
    /// owns `key`; returns `nil` for English or when the key falls back to base.
    public func translateIfActive(_ key: String) -> String? {
        lock.withLock {
            let active = activeLocaleStorage
            guard active != "en" else { return nil }
            if let direct = packsByLocale[active]?.messages[key] {
                return direct
            }
            if let prefixPack = Self.prefixMatch(for: active, in: packsByLocale),
               let value = prefixPack.messages[key] {
                return value
            }
            return nil
        }
    }

    public func translate(_ key: String, locale: String? = nil, fallback: String? = nil) -> String {
        let target = locale.map(Self.normalizeLocale) ?? activeLocaleID
        if target != "en" {
            let hit: String? = lock.withLock {
                if let value = packsByLocale[target]?.messages[key] {
                    return value
                }
                if let prefixPack = Self.prefixMatch(for: target, in: packsByLocale),
                   let value = prefixPack.messages[key] {
                    return value
                }
                return nil
            }
            if let hit { return hit }
        }
        return fallback ?? key
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private static func normalizeLocale(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        if trimmed.isEmpty { return "en" }
        let lower = trimmed.lowercased()
        if lower == "en" || lower.hasPrefix("en-") { return "en" }
        if lower == "zh-hans" || lower == "zh-cn" || lower == "zh-sg" { return "zh-Hans" }
        if lower == "zh-hant" || lower == "zh-tw" || lower == "zh-hk" { return "zh-Hant" }
        return trimmed
    }

    private static func prefixMatch(
        for locale: String,
        in table: [String: LoadedPack]
    ) -> LoadedPack? {
        guard let prefix = locale.split(separator: "-").first.map(String.init), !prefix.isEmpty else {
            return nil
        }
        return table.values.first { $0.descriptor.locale.lowercased().hasPrefix(prefix.lowercased()) }
    }
}

/// Concise localization lookup helper backed by `MacIDEALocalizationRuntime.shared`.
public enum L10n {
    public static func string(_ key: String, fallback: String? = nil) -> String {
        MacIDEALocalizationRuntime.shared.translate(key, fallback: fallback)
    }

    public static func format(_ key: String, _ arguments: CVarArg...) -> String {
        let template = MacIDEALocalizationRuntime.shared.translate(key)
        return String(format: template, arguments: arguments)
    }
}
