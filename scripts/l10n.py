#!/usr/bin/env python3
"""Beam 的翻译表工具（Linux 上就能跑，不用 Xcode）。

代码里照旧写中文（中文原句就是 key），英文写在各模块的 en.lproj/Localizable.strings：

    "没有网络，连上网后再试" = "You're offline. Try again once you're connected.";

zh-Hans.lproj 的表由本脚本从英文表生成（值和 key 一样），不手改：中文表必须完整存在，
否则开发语言是英文时，中文用户会掉到英文表上（见 docs/ARCHITECTURE.md“本地化”）。

    scripts/l10n.py sync              按英文表重写各模块的中文表
    scripts/l10n.py check             核对（CI 的 Plan 任务跑）：中英两表 key 一致、中文表是原样、
                                      英文非空、占位符对得上、英文复数表的 key 都在英文表里
    scripts/l10n.py check --strict    另外要求代码里每一句中文字面量都在本模块的表里，
                                      或者那一行带 `// l10n: 不翻`（存进服务器、发给别人、协议格式的字）；
                                      成段的写在 `// l10n: 不翻 开始` 和 `// l10n: 不翻 结束` 两行之间
    scripts/l10n.py missing [模块]    列出代码里还没进表的中文字面量（翻译时用）

插值 `\\(x)` 和表里的 `%@`、`%lld` 等占位符按“同一个位置有一个参数”比对，具体类型
由 Mac 上 `xcodebuild -exportLocalizations` 那一步按编译器实际抽出来的 key 再核一遍。
"""
import os
import plistlib
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# 模块：源码目录、翻译表目录。App 的表编进主程序，两个包的表编进各自的资源包（Bundle.module）。
MODULES = {
    "App": ("App", "App/Resources"),
    "BeamCore": ("BeamKit/Sources/BeamCore", "BeamKit/Sources/BeamCore/Resources"),
    "BeamMatrix": ("BeamMatrix/Sources/BeamMatrix", "BeamMatrix/Sources/BeamMatrix/Resources"),
}
LANGS = ("en", "zh-Hans")
IGNORE_MARK = "l10n: 不翻"
HAN = re.compile(r"[㐀-鿿！-～、-】—…“”]")
SPEC = re.compile(r"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[@dDiuUxXoOfFeEgGcCsSpaA]")


def strings_path(module, lang, table="Localizable"):
    return os.path.join(ROOT, MODULES[module][1], f"{lang}.lproj", f"{table}.strings")


def parse_strings(path):
    """解析 .strings（只支持本项目用到的写法："k" = "v"; 和 // /* */ 注释）。返回 [(key, value)]，key/value 保留转义。"""
    if not os.path.exists(path):
        return None
    text = open(path, encoding="utf-8").read()
    pairs = []
    i, n = 0, len(text)

    def skip():
        nonlocal i
        while i < n:
            if text[i].isspace():
                i += 1
            elif text.startswith("//", i):
                i = text.find("\n", i)
                i = n if i < 0 else i
            elif text.startswith("/*", i):
                j = text.find("*/", i + 2)
                if j < 0:
                    raise ValueError(f"{path}: 注释没闭合")
                i = j + 2
            else:
                return

    def quoted():
        nonlocal i
        if i >= n or text[i] != '"':
            raise ValueError(f"{path}: 第 {text.count(chr(10), 0, i) + 1} 行应为引号")
        j = i + 1
        while j < n and text[j] != '"':
            j += 2 if text[j] == "\\" else 1
        if j >= n:
            raise ValueError(f"{path}: 引号没闭合")
        s = text[i + 1:j]
        i = j + 1
        return s

    while True:
        skip()
        if i >= n:
            return pairs
        key = quoted()
        skip()
        if text[i:i + 1] != "=":
            raise ValueError(f"{path}: “{key}”后面应为 =")
        i += 1
        skip()
        value = quoted()
        skip()
        if text[i:i + 1] != ";":
            raise ValueError(f"{path}: “{key}”后面应为 ;")
        i += 1
        pairs.append((key, value))


def write_strings(path, pairs, header):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(header)
        for key, value in pairs:
            f.write(f'"{key}" = "{value}";\n')


def unescape(s):
    return s.replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")


def specs(s):
    """占位符按参数顺序排好：`%2$@` 这种带位置的按位置放，去掉位置只留类型。
    英文语序和中文不一样时用带位置的写法（“%1$@ (%2$@)”），比对时和中文的“%@（%@）”算一样。"""
    found = [m.group(0) for m in SPEC.finditer(s.replace("%%", ""))]
    positional = {}
    for spec in found:
        m = re.match(r"%(\d+)\$(.*)", spec)
        if not m:
            return found
        positional[int(m.group(1))] = "%" + m.group(2)
    return [positional.get(i + 1, "?") for i in range(len(positional))]


def shape(s):
    """比对用：占位符和插值都换成同一个记号。"""
    return SPEC.sub("\x00", s.replace("%%", "%"))


def swift_literals(path):
    """找出 Swift 文件里带中文的单行字符串字面量。返回 [(行号, 原文（保留转义，插值换成记号）, 整行)]。
    跳过注释；多行字符串（三引号）整段跳过并单独报告。"""
    out, multiline = [], []
    lines = open(path, encoding="utf-8").read().split("\n")
    in_block = False
    in_multi = False
    for no, line in enumerate(lines, 1):
        i, n = 0, len(line)
        while i < n:
            if in_block:
                j = line.find("*/", i)
                if j < 0:
                    i = n
                    break
                in_block = False
                i = j + 2
                continue
            if in_multi:
                j = line.find('"""', i)
                if j < 0:
                    i = n
                    break
                in_multi = False
                i = j + 3
                continue
            c = line[i]
            if line.startswith("//", i):
                break
            if line.startswith("/*", i):
                in_block = True
                i += 2
                continue
            if line.startswith('"""', i):
                if HAN.search(line[i:]) or any(HAN.search(l) for l in lines[no:no + 40]):
                    multiline.append(no)
                in_multi = True
                i += 3
                continue
            if c == '"':
                j, buf, depth = i + 1, [], 0
                while j < n:
                    ch = line[j]
                    if ch == "\\" and line.startswith("\\(", j):
                        # 插值：跳到配对的右括号（里面可能还有字符串）
                        k, depth = j + 2, 1
                        while k < n and depth:
                            if line[k] == '"':
                                # 插值里面的字面量（`Text("\\(Text("草稿：")…)")`）也要查：它自己就是一个 key。
                                start = k + 1
                                k += 1
                                while k < n and line[k] != '"':
                                    k += 2 if line[k] == "\\" else 1
                                inner = line[start:k]
                                if HAN.search(inner):
                                    out.append((no, inner, line))
                            elif line[k] == "(":
                                depth += 1
                            elif line[k] == ")":
                                depth -= 1
                            k += 1
                        buf.append("\x00")
                        j = k
                        continue
                    if ch == "\\":
                        buf.append(line[j:j + 2])
                        j += 2
                        continue
                    if ch == '"':
                        break
                    buf.append(ch)
                    j += 1
                s = "".join(buf)
                if HAN.search(s):
                    out.append((no, s, line))
                i = j + 1
                continue
            i += 1
    return out, multiline


def code_literals(module):
    src = os.path.join(ROOT, MODULES[module][0])
    found = []
    for base, dirs, files in os.walk(src):
        dirs[:] = [d for d in dirs if d != "Resources"]
        for name in sorted(files):
            if name.endswith(".swift"):
                path = os.path.join(base, name)
                lits, multi = swift_literals(path)
                rel = os.path.relpath(path, ROOT)
                ignored_lines, inside = set(), False
                for no, line in enumerate(open(path, encoding="utf-8").read().split("\n"), 1):
                    if IGNORE_MARK + " 开始" in line:
                        inside = True
                    elif IGNORE_MARK + " 结束" in line:
                        inside = False
                    if inside:
                        ignored_lines.add(no)
                for no, s, line in lits:
                    found.append((rel, no, s, IGNORE_MARK in line or no in ignored_lines))
                for no in multi:
                    found.append((rel, no, '"""多行字符串"""', False))
    return found


def load(module, table="Localizable"):
    return {lang: parse_strings(strings_path(module, lang, table)) for lang in LANGS}


HEADER = {
    "en": "// 英文译文。key 是代码里的中文原句；改了中文要同时改这里的 key。改完跑 scripts/l10n.py sync。\n",
    "zh-Hans": "// 自动生成（scripts/l10n.py sync），别手改：中文表必须完整，否则中文用户会掉到英文表上。\n",
}


def cmd_sync():
    for module in MODULES:
        en = parse_strings(strings_path(module, "en"))
        if en is None:
            continue
        write_strings(strings_path(module, "zh-Hans"), [(k, k) for k, _ in en], HEADER["zh-Hans"])
        print(f"{module}: {len(en)} 条")
    return 0


def cmd_check(strict):
    errors, warnings = [], []
    for module in MODULES:
        for table in ("Localizable", "InfoPlist"):
            t = load(module, table)
            if t["en"] is None and t["zh-Hans"] is None:
                if table == "Localizable":
                    errors.append(f"{module}: 没有翻译表 {strings_path(module, 'en')}")
                continue
            for lang in LANGS:
                if t[lang] is None:
                    errors.append(f"{module}: 缺 {lang}.lproj/{table}.strings")
            if None in t.values():
                continue
            en, zh = t["en"], t["zh-Hans"]
            seen = set()
            for k, _ in en:
                if k in seen:
                    errors.append(f"{module}/{table}: 英文表里“{k}”重复")
                seen.add(k)
            if [k for k, _ in en] != [k for k, _ in zh] and table == "Localizable":
                errors.append(f"{module}: 中文表和英文表的 key 不一致，跑 scripts/l10n.py sync")
            if table == "InfoPlist" and {k for k, _ in en} != {k for k, _ in zh}:
                errors.append(f"{module}/InfoPlist: 中英两表的 key 不一致")
            for k, v in en:
                if not v.strip():
                    errors.append(f"{module}/{table}: “{k}”没有英文")
                if table == "Localizable" and specs(k) != specs(v):
                    errors.append(f"{module}: “{k}”和英文“{v}”的占位符对不上：{specs(k)} / {specs(v)}")
            if table == "Localizable":
                for k, v in zh:
                    if k != v:
                        errors.append(f"{module}: 中文表里“{k}”的值被改过，跑 scripts/l10n.py sync")
            else:
                # 中文的权限说明、快捷入口标题要和 project.yml 里写的一样（Info.plist 里的原文）。
                yml = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
                for k, v in zh:
                    if re.fullmatch(r"[A-Za-z]+", k):
                        m = re.search(rf"^\s*{re.escape(k)}:\s*(.+?)\s*$", yml, re.M)
                        if not m or m.group(1) != unescape(v):
                            errors.append(f"{module}/InfoPlist: {k} 和 project.yml 里写的不一样")
                    elif not re.search(rf"UIApplicationShortcutItemTitle:\s*{re.escape(k)}\s*$", yml, re.M):
                        errors.append(f"{module}/InfoPlist: project.yml 里没有快捷入口“{k}”")
                for m in re.finditer(r"^\s*(NS\w+UsageDescription):", yml, re.M):
                    if m.group(1) not in dict(en):
                        errors.append(f"{module}/InfoPlist: {m.group(1)} 没有英文")
        dict_path = os.path.join(ROOT, MODULES[module][1], "en.lproj", "Localizable.stringsdict")
        if os.path.exists(dict_path):
            en_keys = {unescape(k) for k, _ in (parse_strings(strings_path(module, "en")) or [])}
            for k in plistlib.load(open(dict_path, "rb")):
                if k not in en_keys:
                    errors.append(f"{module}: 复数表里的“{k}”不在英文表里（英文表要有一条兜底）")
        # 代码里的中文
        keys = {shape(k) for k, _ in (parse_strings(strings_path(module, "en")) or [])}
        missing = [(f, no, s) for f, no, s, ignored in code_literals(module) if not ignored and shape(s) not in keys]
        if missing:
            msg = f"{module}: {len(missing)} 句中文还没进翻译表（scripts/l10n.py missing {module} 看是哪些）"
            (errors if strict else warnings).append(msg)
    for w in warnings:
        print(f"::warning::{w}" if os.environ.get("GITHUB_ACTIONS") else f"提醒：{w}")
    for e in errors:
        print(f"::error::{e}" if os.environ.get("GITHUB_ACTIONS") else f"错误：{e}")
    if not errors:
        print("翻译表检查通过")
    return 1 if errors else 0


def cmd_missing(only):
    total = 0
    for module in MODULES:
        if only and module != only:
            continue
        keys = {shape(k) for k, _ in (parse_strings(strings_path(module, "en")) or [])}
        for f, no, s, ignored in code_literals(module):
            if not ignored and shape(s) not in keys:
                print(f"{f}:{no}\t{s.replace(chr(0), '%@')}")
                total += 1
    print(f"共 {total} 句", file=sys.stderr)
    return 0


def main(argv):
    if not argv or argv[0] not in ("sync", "check", "missing"):
        print(__doc__)
        return 2
    try:
        if argv[0] == "sync":
            return cmd_sync()
        if argv[0] == "check":
            return cmd_check("--strict" in argv[1:])
        return cmd_missing(argv[1] if len(argv) > 1 else None)
    except ValueError as e:
        print(f"错误：{e}")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
