#!/usr/bin/env python3
"""核对 `xcodebuild -exportLocalizations -exportLanguage en` 导出的 xliff（Mac 上 CI 跑）。

编译器按实际类型抽出来的 key（插值变成 %@、%lld 等）和英文表对一遍：导出里没有英文译文的，
就是代码里有、表里没有（或 key 的占位符写得和编译器抽的不一样）的字。

    scripts/l10n-xliff.py <导出目录> [--strict]

只看 App 自己（Beam、BeamMac 两个目标的源码和 Localizable.strings、InfoPlist.strings）：
两个包的开发语言是英文，导出 en 时它们的“源语言”就是中文原句，xliff 里没法区分有没有翻，
包里的字由 scripts/l10n.py check 在 Linux 上核对。
"""
import glob
import os
import sys
import xml.etree.ElementTree as ET

NS = {"x": "urn:oasis:names:tc:xliff:document:1.2"}


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    strict = "--strict" in argv
    paths = glob.glob(os.path.join(argv[0], "**", "*.xliff"), recursive=True)
    if not paths:
        print("::error::没找到导出的 xliff")
        return 1
    missing, total = [], 0
    for path in paths:
        root = ET.parse(path).getroot()
        for f in root.findall("x:file", NS):
            name = f.get("original", "")
            if f.get("source-language") != "zh-Hans":
                continue  # 包（开发语言英文）跳过，见上
            for unit in f.iter("{urn:oasis:names:tc:xliff:document:1.2}trans-unit"):
                if unit.get("translate") == "no":
                    continue
                total += 1
                source = unit.findtext("x:source", default="", namespaces=NS)
                target = unit.find("x:target", NS)
                if target is None or not (target.text or "").strip():
                    missing.append((name, unit.get("id"), source))
    print(f"导出了 {total} 条 App 的字，{len(missing)} 条没有英文")
    # 一条都没导出来（App 的源语言不是 zh-Hans 了、导出的格式变了）：什么都没核对，不能算通过（第二轮审查）。
    if total == 0:
        print("::error::xliff 里没有 App 的字（source-language 是 zh-Hans 的 file），什么都没核对")
        return 1
    for name, uid, source in missing[:400]:
        print(f"  {name}\t{source}")
    if missing:
        level = "error" if strict else "warning"
        print(f"::{level}::{len(missing)} 条界面字没有英文（编译器抽出来的 key 不在 App/Resources/en.lproj 里）")
        return 1 if strict else 0
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
