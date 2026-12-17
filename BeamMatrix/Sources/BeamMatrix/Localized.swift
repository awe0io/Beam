import Foundation

// BeamMatrix 里给人看的字查本包的翻译表（Resources/*.lproj/Localizable.strings），中文原句就是 key。
// 做法见 docs/ARCHITECTURE.md“本地化”；英文写进 en.lproj，跑 scripts/l10n.py sync 生成中文表。

/// 查表，跟界面同一种语言。插值照写：key 里 Int 变成 %lld、String 变成 %@，英文表里的 key 要写成一样的。
func localized(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}
