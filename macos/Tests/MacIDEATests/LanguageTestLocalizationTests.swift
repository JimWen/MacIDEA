import Foundation
import MacIDEACoreContracts
import Testing
@testable import MacIDEA

@MainActor
struct LanguageTestLocalizationTests {
    private func localization(_ language: AppLanguage) throws -> LanguageTestLocalization {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        return LanguageTestLocalization(language: language, resourceBundle: try #require(Bundle(url: resources)))
    }

    private func registerChinesePack() throws -> () -> Void {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let messagesURL = repoRoot.appendingPathComponent(
            "Plugins/mac/Official/ChineseSimplifiedLanguagePack/Resources/messages.json"
        )
        let messages = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: messagesURL))
        MacIDEALocalizationRuntime.shared.registerPack(
            pluginID: "dev.macidea.plugin.langpack-zh-hans",
            locale: "zh-Hans",
            displayName: "简体中文 (Simplified Chinese)",
            nativeName: "简体中文",
            messages: messages
        )
        return {
            MacIDEALocalizationRuntime.shared.unregisterPack(pluginID: "dev.macidea.plugin.langpack-zh-hans")
        }
    }

    @Test
    func testStatusFollowsTheSelectedAppLanguage() throws {
        let unregister = try registerChinesePack()
        defer { unregister() }
        let chinese = try localization(.simplifiedChinese)
        let english = try localization(.english)
        for (key, value) in ["Passed": "通过", "Failed": "失败", "Cancelled": "已取消"] {
            #expect(chinese.text(key) == value)
            #expect(english.text(key) == key)
        }
    }

    @Test
    func unknownDiagnosticsRemainVerbatim() throws {
        let diagnostic = "Go: fixture/main.go 100% complete"
        for language in [AppLanguage.simplifiedChinese, .english] {
            #expect(try localization(language).error(diagnostic) == diagnostic)
        }
    }
}
