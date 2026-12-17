import Foundation
import Testing
@testable import BeamCore

/// 翻译表编进了 BeamCore 的资源包、两种语言都查得到（不靠测试机的系统语言，显式指定语言查）。
/// App 主程序的表由 CI 在编好的 .app 里核对（.github/workflows/apple.yml“Check localizations”）。
struct LocalizationTests {
    private func table(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"), "资源包里没有 \(language).lproj")
        return try #require(Bundle(path: path))
    }

    @Test func bothLanguagesAreBundled() throws {
        #expect(Bundle.module.developmentLocalization == "en")
        #expect(Set(Bundle.module.localizations).isSuperset(of: ["en", "zh-Hans"]))
        let key = "没有网络，连上网后再试"
        #expect(try table("en").localizedString(forKey: key, value: nil, table: nil)
            == "You're offline. Try again once you're connected.")
        #expect(try table("zh-Hans").localizedString(forKey: key, value: nil, table: nil) == key)
    }

    /// 系统语言既不是中文也不是英文时回落英文；中文（含带地区的写法）用中文表。
    @Test func fallsBackToEnglish() {
        let available = Bundle.module.localizations
        func pick(_ preferences: [String]) -> String? {
            Bundle.preferredLocalizations(from: available, forPreferences: preferences).first
        }
        #expect(pick(["zh-Hans"]) == "zh-Hans")
        #expect(pick(["zh-Hans-JP"]) == "zh-Hans")
        #expect(pick(["en-GB"]) == "en")
        #expect(pick(["ja", "zh-Hans"]) == "zh-Hans")
        // 繁体中文：只有简中和英文两份表时，系统给哪个还没定论（Codex 审查：ICU 的父链不经过简中），记下来看。
        print("zh-Hant → \(pick(["zh-Hant"]) ?? "nil")，zh-HK → \(pick(["zh-HK"]) ?? "nil")，"
            + "[zh-Hant, en] → \(pick(["zh-Hant", "en"]) ?? "nil")，ja → \(pick(["ja"]) ?? "nil")")
    }
}
