import Foundation

// BeamCore 里给人看的字查本包的翻译表（Resources/*.lproj/Localizable.strings），中文原句就是 key。
// 做法见 docs/ARCHITECTURE.md“本地化”；英文写进 en.lproj，跑 scripts/l10n.py sync 生成中文表。

/// 查表。`locale` 为 nil 时跟界面同一种语言（系统按偏好挑的那份表）；测试里显式传，结果不随测试机的语言变。
/// 插值照写：key 里 Int 变成 %lld、String 变成 %@，英文表里的 key 要写成一样的。
func localized(_ key: String.LocalizationValue, locale: Locale? = nil) -> String {
    guard let locale else { return String(localized: key, bundle: .module) }
    return String(localized: LocalizedStringResource(key, locale: locale, bundle: .atURL(Bundle.module.bundleURL)))
}

/// 界面用的语言：传了 `locale` 用它的，否则用系统给这个包挑的那份表的语言（和界面一致）。
func interfaceLanguage(_ locale: Locale? = nil) -> Locale.Language {
    if let locale { return locale.language }
    return Locale.Language(identifier: Bundle.module.preferredLocalizations.first ?? "en")
}

/// 界面是中文吗（日期按中文的老样子拼：“12月9日 周三”）。
func isChinese(_ locale: Locale? = nil) -> Bool {
    interfaceLanguage(locale).languageCode == .chinese
}

/// 格式化日期用的 Locale：语言和界面一致（月份、星期的写法），地区、时制跟系统。
func formattingLocale(_ locale: Locale? = nil) -> Locale {
    if let locale { return locale }
    var components = Locale.Components(locale: .current)
    components.languageComponents = Locale.Language.Components(language: interfaceLanguage())
    return Locale(components: components)
}
