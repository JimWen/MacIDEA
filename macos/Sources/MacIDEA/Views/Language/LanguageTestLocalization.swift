import Foundation
import MacIDEACoreContracts

/// Localizes presentation using the app selection without changing diagnostic output.
struct LanguageTestLocalization {
    private let language: AppLanguage
    private let bundle: Bundle

    init(language: AppLanguage, resourceBundle: Bundle = .main) {
        self.language = language
        bundle = resourceBundle.url(forResource: language.rawValue, withExtension: "lproj")
            .flatMap(Bundle.init(url:))
            ?? resourceBundle.url(forResource: "en", withExtension: "lproj")
                .flatMap(Bundle.init(url:))
            ?? resourceBundle
    }

    func text(_ key: String) -> String {
        let baseValue = bundle.localizedString(forKey: key, value: key, table: nil)
        return MacIDEALocalizationRuntime.shared.translate(
            key,
            locale: language.rawValue,
            fallback: baseValue
        )
    }

    func error(_ message: String) -> String {
        text(message)
    }
}
