import Foundation
import Testing
@testable import BeamCore

extension Locale {
    /// 测试里显式指定语言，结果不随测试机的系统语言变。
    static let zhHans = Locale(identifier: "zh-Hans")
    static let english = Locale(identifier: "en_US")
}

/// 翻译表编进了 BeamCore 的资源包、两种语言都查得到（不靠测试机的系统语言，显式指定语言查）。
/// App 主程序的表由 CI 在编好的 .app 里核对（.github/workflows/apple.yml“Check localizations”）。
///
/// `swift test` 编的资源包里目录是小写的 `zh-hans.lproj`（SwiftPM 的做法），Xcode 编进 App 的是 `zh-Hans.lproj`；
/// 系统挑语言时不分大小写，所以这里也不分。
struct LocalizationTests {
    private func table(_ language: String) throws -> Bundle {
        let path = Bundle.module.path(forResource: language, ofType: "lproj")
            ?? Bundle.module.path(forResource: language.lowercased(), ofType: "lproj")
        return try #require(path.flatMap(Bundle.init(path:)), "资源包里没有 \(language).lproj")
    }

    @Test func bothLanguagesAreBundled() throws {
        #expect(Bundle.module.developmentLocalization == "en")
        #expect(Set(Bundle.module.localizations.map { $0.lowercased() }).isSuperset(of: ["en", "zh-hans"]))
        let key = "没有网络，连上网后再试"
        #expect(try table("en").localizedString(forKey: key, value: nil, table: nil)
            == "You're offline. Try again once you're connected.")
        #expect(try table("zh-Hans").localizedString(forKey: key, value: nil, table: nil) == key)
    }

    /// 系统语言既不是中文也不是英文时回落英文；简体中文（含带地区的写法）用中文表。
    @Test func fallsBackToEnglish() {
        let available = Bundle.module.localizations
        func pick(_ preferences: [String]) -> String? {
            Bundle.preferredLocalizations(from: available, forPreferences: preferences).first?.lowercased()
        }
        #expect(pick(["zh-Hans"]) == "zh-hans")
        #expect(pick(["zh-Hans-JP"]) == "zh-hans")
        #expect(pick(["en-GB"]) == "en")
        #expect(pick(["ja"]) == "en")
        #expect(pick(["ja", "zh-Hans"]) == "zh-hans")
        // 繁体中文落到英文，不落到简中（2026-12-17 在 macOS 26 上实测；要照顾港台再加一份 zh-Hant）。
        #expect(pick(["zh-Hant"]) == "en")
        #expect(pick(["zh-HK"]) == "en")
    }
}
