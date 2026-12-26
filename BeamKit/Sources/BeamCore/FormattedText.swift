import Foundation

/// 带格式的一段字：粗体、斜体、下划线、删除线、等宽，和收到的消息里的引用、链接（docs/RICH_MESSAGES.md“文字格式”）。
/// 发出去写成 Matrix 的 `formatted_body`（一小部分 HTML），收到的自己解析，不用系统的 HTML 导入
///（它走 WebKit，会去加载消息里写的远程内容）。
public struct FormattedText: Sendable, Equatable, Hashable {
    public struct Style: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let bold = Style(rawValue: 1 << 0)
        public static let italic = Style(rawValue: 1 << 1)
        public static let underline = Style(rawValue: 1 << 2)
        public static let strikethrough = Style(rawValue: 1 << 3)
        public static let code = Style(rawValue: 1 << 4)
        /// 引用的一段（只会收到，Beam 自己不发）。
        public static let quote = Style(rawValue: 1 << 5)
    }

    /// 样子一样的一小段。
    public struct Run: Sendable, Equatable, Hashable {
        public var text: String
        public var style: Style
        public var link: URL?

        public init(_ text: String, style: Style = [], link: URL? = nil) {
            self.text = text
            self.style = style
            self.link = link
        }
    }

    public let runs: [Run]

    /// 空的丢掉，样子一样的相邻两段并起来。
    public init(runs: [Run]) {
        var merged: [Run] = []
        for run in runs where !run.text.isEmpty {
            if let last = merged.last, last.style == run.style, last.link == run.link {
                merged[merged.count - 1].text += run.text
            } else {
                merged.append(run)
            }
        }
        self.runs = merged
    }

    /// 没有格式的字。
    public init(_ plain: String) {
        self.init(runs: [Run(plain)])
    }

    /// 去掉格式的字（消息的 `body`，给通知、聊天列表和不认格式的客户端）。
    public var plain: String { runs.map(\.text).joined() }

    /// 一点格式都没有：照普通文字发，不带 `formatted_body`。
    public var isPlain: Bool { runs.allSatisfy { $0.style.isEmpty && $0.link == nil } }

    /// 去掉头尾的空白和换行，中间不动。
    public func trimmed() -> FormattedText {
        var runs = runs
        while let first = runs.first {
            let text = String(first.text.drop(while: \.isWhitespace))
            if text.isEmpty { runs.removeFirst(); continue }
            runs[0].text = text
            break
        }
        while let last = runs.last {
            var text = last.text
            while text.last?.isWhitespace == true { text.removeLast() }
            if text.isEmpty { runs.removeLast(); continue }
            runs[runs.count - 1].text = text
            break
        }
        return FormattedText(runs: runs)
    }
}

// MARK: - 显示

extension FormattedText {
    /// 气泡里显示的样子：没带链接的网址认成链接；链接显示的字看不出去哪（“点这里”），后面写上网站，防钓鱼。
    public var displayed: FormattedText {
        var result: [Run] = []
        var index = runs.startIndex
        while index < runs.endIndex {
            let link = runs[index].link
            let end = runs[index...].firstIndex { $0.link != link } ?? runs.endIndex
            let group = Array(runs[index..<end])
            let text = group.map(\.text).joined()
            if let link {
                result += group
                if MessageText.links(in: text).isEmpty, let host = link.host() {
                    result.append(Run(" (\(host))", style: group.last?.style.intersection(.quote) ?? []))
                }
            } else {
                result += Self.linked(group, text: text)
            }
            index = end
        }
        return FormattedText(runs: result)
    }

    /// 几段样子不同、都没带链接的字（合起来是 `text`），把里面的网址切出来带上链接。
    private static func linked(_ group: [Run], text: String) -> [Run] {
        let links = MessageText.links(in: text)
        guard !links.isEmpty else { return group }
        var result: [Run] = []
        var start = text.startIndex
        for run in group {
            let end = text.utf8.index(start, offsetBy: run.text.utf8.count)
            var position = start
            for (range, url) in links where range.lowerBound < end && range.upperBound > start {
                let lower = max(range.lowerBound, start), upper = min(range.upperBound, end)
                result.append(Run(String(text[position..<lower]), style: run.style))
                result.append(Run(String(text[lower..<upper]), style: run.style, link: url))
                position = upper
            }
            result.append(Run(String(text[position..<end]), style: run.style))
            start = end
        }
        return result
    }
}

// MARK: - 写成 HTML

extension FormattedText {
    /// 发出去的 `formatted_body`：只用各家客户端都认的几个标签。
    public var html: String {
        runs.map { run in
            var html = Self.escape(run.text)
            if run.style.contains(.code) { html = "<code>\(html)</code>" }
            if run.style.contains(.strikethrough) { html = "<del>\(html)</del>" }
            if run.style.contains(.underline) { html = "<u>\(html)</u>" }
            if run.style.contains(.italic) { html = "<em>\(html)</em>" }
            if run.style.contains(.bold) { html = "<strong>\(html)</strong>" }
            if let link = run.link { html = "<a href=\"\(Self.escape(link.absoluteString))\">\(html)</a>" }
            return html
        }.joined()
    }

    /// 转义，换行写成 `<br>`；HTML 会把连着的空格并成一个，第二个起写成 `&nbsp;`，行首的也是。
    private static func escape(_ text: String) -> String {
        var result = ""
        var keepsSpace = true
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "\n", "\r\n", "\r": result += "<br>"
            case " ": result += keepsSpace ? "&nbsp;" : " "
            default: result.append(character)
            }
            keepsSpace = character == " " || character.isNewline
        }
        return result
    }
}

// MARK: - 读 HTML

extension FormattedText {
    /// 一条消息的 HTML 最多认这么长，再长的按纯文字显示（Matrix 一个事件最多 64 KB）。
    private static let maxHTMLLength = 70_000

    /// 读收到的 `formatted_body`。认不出的标签只留里面的字；一个字都没有是 nil。
    public init?(html: String) {
        guard html.utf8.count <= Self.maxHTMLLength else { return nil }
        var reader = HTMLReader(html)
        let text = FormattedText(runs: reader.read()).trimmed()
        guard !text.runs.isEmpty else { return nil }
        self = text
    }
}

/// 从头到尾扫一遍，用一个栈记着开着的标签：不递归，再深的嵌套也不会爆栈。
private struct HTMLReader {
    private typealias Run = FormattedText.Run
    private typealias Style = FormattedText.Style

    private struct Element {
        var name: String
        var style: Style = []
        /// `<a>`：指向哪，和从第几段字开始是它的。
        var link: URL?
        var firstRun = 0
        /// `<ol>` 数到第几个；`<ul>` 是 nil。
        var counter: Int?
    }

    /// 整段丢掉的：脚本、样式、引用原消息的旧写法（回复另有结构化的字段）。
    private static let dropped: Set<String> = ["script", "style", "mx-reply", "head", "title", "template"]
    private static let void: Set<String> = ["br", "hr", "img", "input", "meta", "link", "wbr", "col"]
    /// 前后各空一行 / 各起一行的块。
    private static let paragraphs: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "table"]
    private static let lines: Set<String> = ["div", "ul", "ol", "li", "tr", "details", "summary", "caption"]

    private let source: [Unicode.Scalar]
    private var position = 0
    private var open: [Element] = []
    private var runs: [Run] = []
    /// 下一个字之前要补的换行数、空格。
    private var pendingBreaks = 0
    private var pendingSpace: Style?
    /// 列表的小圆点刚写完：后面紧跟的块（`<li><p>`）不另起一行。
    private var isAfterBullet = false
    /// 后面再也没有完整的标签了（有一个 `<…` 找到底都没有 `>`）：不再一个个从头找，不然一串 `<b<b<b` 要找平方次。
    private var isOutOfTags = false
    /// 最多嵌套这么深，再深的标签不认（字照样留着）。
    private static let maxDepth = 100
    /// `<pre>` 刚开：紧跟的第一个换行不算内容。
    private var isAtPreStart = false

    init(_ html: String) { source = Array(html.unicodeScalars) }

    private var style: Style { open.reduce(into: Style()) { $0.formUnion($1.style) } }
    private var isPreformatted: Bool { open.contains { $0.name == "pre" } }

    mutating func read() -> [FormattedText.Run] {
        var text = String.UnicodeScalarView()
        while position < source.count {
            let scalar = source[position]
            if scalar == "<", let tag = readTag() {
                flush(&text)
                handle(tag)
            } else if scalar == "&", let entity = readEntity() {
                // 不换行空格不并：先把前面的写出去，再原样写一个空格。
                if entity == "\u{A0}" {
                    flush(&text)
                    write(" ")
                } else {
                    // 实体写的换行、空格按普通空白算。
                    text.append(entity)
                }
            } else {
                text.append(scalar)
                position += 1
            }
        }
        flush(&text)
        closeLinks(from: 0)
        return runs
    }

    // MARK: 标签

    private struct Tag {
        var name: String
        var isClosing: Bool
        var href: String?
        var alt: String?
    }

    /// 从 `<` 开始读一个标签，读完停在 `>` 后面。不像标签的（“3 < 5”、没有收尾）返回 nil，当普通的字。
    private mutating func readTag() -> Tag? {
        var index = position + 1
        guard !isOutOfTags, index < source.count else { return nil }
        if source[index] == "!" {
            // 注释、DOCTYPE：跳过。没收尾的注释把后面全丢掉。
            if index + 2 < source.count, source[index + 1] == "-", source[index + 2] == "-" {
                var end = index + 3
                while end < source.count, !(source[end] == ">" && source[end - 1] == "-" && source[end - 2] == "-") { end += 1 }
                position = min(end + 1, source.count)
            } else {
                while index < source.count, source[index] != ">" { index += 1 }
                position = min(index + 1, source.count)
            }
            return Tag(name: "", isClosing: false)
        }
        let isClosing = source[index] == "/"
        if isClosing { index += 1 }
        guard index < source.count, Self.isLetter(source[index]) else { return nil }
        var name = ""
        while index < source.count, Self.isNamePart(source[index]) {
            name.unicodeScalars.append(source[index])
            index += 1
        }
        var tag = Tag(name: name.lowercased(), isClosing: isClosing)
        while index < source.count, source[index] != ">" {
            guard Self.isLetter(source[index]) else { index += 1; continue }
            var key = ""
            while index < source.count, Self.isNamePart(source[index]) {
                key.unicodeScalars.append(source[index])
                index += 1
            }
            while index < source.count, Self.isSpace(source[index]) { index += 1 }
            guard index < source.count, source[index] == "=" else { continue }
            index += 1
            while index < source.count, Self.isSpace(source[index]) { index += 1 }
            var value = String.UnicodeScalarView()
            if index < source.count, source[index] == "\"" || source[index] == "'" {
                let quote = source[index]
                index += 1
                while index < source.count, source[index] != quote {
                    value.append(source[index])
                    index += 1
                }
                index += 1
            } else {
                while index < source.count, source[index] != ">", !Self.isSpace(source[index]) {
                    value.append(source[index])
                    index += 1
                }
            }
            switch key.lowercased() {
            case "href": tag.href = tag.href ?? Self.unescape(String(value))
            case "alt": tag.alt = tag.alt ?? Self.unescape(String(value))
            default: break
            }
        }
        guard index < source.count else {
            isOutOfTags = true
            return nil
        }
        position = index + 1
        return tag
    }

    private mutating func handle(_ tag: Tag) {
        guard !tag.name.isEmpty else { return }
        if tag.isClosing { return close(tag.name) }
        if Self.dropped.contains(tag.name) { return skip(tag.name) }
        guard open.count < Self.maxDepth || Self.void.contains(tag.name) else { return }
        switch tag.name {
        case "br":
            newline()
        case "hr":
            requestBreaks(1)
        case "img":
            // 图片不加载，有说明就写说明。
            if let alt = tag.alt { writeCollapsing(alt.unicodeScalars) }
        case "td", "th":
            if pendingBreaks == 0, !runs.isEmpty { pendingSpace = pendingSpace ?? [] }
            open.append(Element(name: tag.name, style: tag.name == "th" ? .bold : []))
        default:
            guard !Self.void.contains(tag.name) else { return }
            requestBreaks(before: tag.name)
            // 链接按段记：前面欠着的换行、空格先写出去，不算进链接里。
            if tag.name == "a" { writePending() }
            var element = Element(name: tag.name, style: Self.style(of: tag.name), firstRun: runs.count)
            if tag.name == "a" {
                closeLinks(from: open.firstIndex { $0.name == "a" } ?? open.count)
                element.link = tag.href.flatMap(Self.webLink)
            }
            if tag.name == "ol" { element.counter = 0 }
            open.append(element)
            if tag.name == "li" { writeBullet() }
            if tag.name == "pre" { isAtPreStart = true }
        }
    }

    private static func style(of name: String) -> Style {
        switch name {
        case "strong", "b", "h1", "h2", "h3", "h4", "h5", "h6": .bold
        case "em", "i": .italic
        case "u", "ins": .underline
        case "del", "s", "strike": .strikethrough
        case "code", "pre", "tt", "kbd": .code
        case "blockquote": .quote
        default: []
        }
    }

    /// 关掉最近的那个同名标签，夹在中间没关的一起关；没开过的不理。
    private mutating func close(_ name: String) {
        guard let index = open.lastIndex(where: { $0.name == name }) else { return }
        closeLinks(from: index)
        open.removeSubrange(index...)
        requestBreaks(before: name)
    }

    private mutating func skip(_ name: String) {
        while position < source.count {
            if source[position] == "<", let tag = readTag() {
                if tag.isClosing, tag.name == name { return }
            } else {
                position += 1
            }
        }
    }

    /// 链接关上时才知道它显示的是什么字：字本身就是网址、又和指向的不是同一个网站（钓鱼），就不要它给的地址，
    /// 界面按显示的字认网址。
    private mutating func closeLinks(from index: Int) {
        guard index < open.count else { return }
        for position in index..<open.count {
            guard let link = open[position].link else { continue }
            let range = open[position].firstRun..<max(open[position].firstRun, runs.count)
            let shown = runs[range].map(\.text).joined()
            open[position].link = nil
            guard !MessageText.links(in: shown).contains(where: { !Self.isSameSite($0.url, link) }) else { continue }
            for run in range { runs[run].link = link }
        }
    }

    private static func isSameSite(_ a: URL, _ b: URL) -> Bool {
        func host(_ url: URL) -> String? {
            guard let host = url.host()?.lowercased() else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return host(a) == host(b)
    }

    /// 只认 http / https，别的（`javascript:`、自定义网址）都当没有链接。
    private static func webLink(_ href: String) -> URL? {
        guard let url = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil
        else { return nil }
        return url
    }

    // MARK: 换行和空白

    private mutating func requestBreaks(before name: String) {
        if Self.paragraphs.contains(name) {
            requestBreaks(open.contains { $0.name == "li" } ? 1 : 2)
        } else if Self.lines.contains(name) {
            requestBreaks(1)
        }
    }

    private mutating func requestBreaks(_ count: Int) {
        guard !runs.isEmpty, !isAfterBullet else { return }
        pendingBreaks = max(pendingBreaks, count)
        pendingSpace = nil
    }

    /// `<br>`：一定换一行。
    private mutating func newline() {
        pendingSpace = nil
        guard !runs.isEmpty else { return }
        applyBreaks()
        append("\n", style: style)
    }

    private mutating func writeBullet() {
        let lists = open.indices.filter { open[$0].name == "ul" || open[$0].name == "ol" }
        var bullet = "• "
        if let list = lists.last, let counter = open[list].counter {
            open[list].counter = counter + 1
            bullet = "\(counter + 1). "
        }
        applyBreaks()
        append(String(repeating: "    ", count: max(0, lists.count - 1)) + bullet, style: style)
        isAfterBullet = true
    }

    private mutating func applyBreaks() {
        guard pendingBreaks > 0 else { return }
        // 已经用 `<br>` 换过的不重复换。
        let existing = runs.last?.text.reversed().prefix { $0 == "\n" }.count ?? 0
        if existing < pendingBreaks {
            append(String(repeating: "\n", count: pendingBreaks - existing), style: [])
        }
        pendingBreaks = 0
    }

    private mutating func flush(_ text: inout String.UnicodeScalarView) {
        guard !text.isEmpty else { return }
        defer { text = String.UnicodeScalarView() }
        guard isPreformatted else { return writeCollapsing(text) }
        var content = String(text).replacingOccurrences(of: "\r\n", with: "\n")
        if isAtPreStart, content.hasPrefix("\n") { content.removeFirst() }
        isAtPreStart = false
        write(content)
    }

    /// 普通的字：连着的空白并成一个空格，行首行尾的不要。
    private mutating func writeCollapsing(_ text: String.UnicodeScalarView) {
        var word = String.UnicodeScalarView()
        for scalar in text {
            if Self.isSpace(scalar) {
                if !word.isEmpty {
                    write(String(word))
                    word = String.UnicodeScalarView()
                }
                if !runs.isEmpty, pendingBreaks == 0, !isAfterBullet, runs.last?.text.last != "\n" {
                    pendingSpace = pendingSpace ?? style
                }
            } else {
                word.append(scalar)
            }
        }
        if !word.isEmpty { write(String(word)) }
    }

    private mutating func write(_ text: String) {
        guard !text.isEmpty else { return }
        writePending()
        isAfterBullet = false
        append(text, style: style)
    }

    private mutating func writePending() {
        applyBreaks()
        if let space = pendingSpace { append(" ", style: space) }
        pendingSpace = nil
    }

    /// 链接按段记（`Element.firstRun`），所以链接开头不能并进前一段。
    private mutating func append(_ text: String, style: Style) {
        if let last = runs.last, last.style == style, last.link == nil, !open.contains(where: { $0.link != nil && $0.firstRun == runs.count }) {
            runs[runs.count - 1].text += text
        } else {
            runs.append(Run(text, style: style))
        }
    }

    // MARK: 字符

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isNamePart(_ scalar: Unicode.Scalar) -> Bool {
        isLetter(scalar) || ("0"..."9").contains(scalar) || scalar == "-" || scalar == ":" || scalar == "_"
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" || scalar == "\u{0C}"
    }

    private static let entities: [String: Unicode.Scalar] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "hellip": "…", "mdash": "—", "ndash": "–", "middot": "·", "copy": "©", "reg": "®", // l10n: 不翻
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "bull": "•", "times": "×", // l10n: 不翻
    ]

    /// 从 `&` 开始读一个实体，读完停在 `;` 后面。认不出的返回 nil，照原样显示。
    private mutating func readEntity() -> Unicode.Scalar? {
        var end = position + 1
        while end < source.count, end - position <= 10, source[end] != ";" { end += 1 }
        guard end < source.count, source[end] == ";" else { return nil }
        var name = String.UnicodeScalarView()
        name.append(contentsOf: source[(position + 1)..<end])
        guard let scalar = Self.entity(String(name)) else { return nil }
        position = end + 1
        return scalar
    }

    private static func entity(_ name: String) -> Unicode.Scalar? {
        if let known = entities[name] { return known }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        guard let value, value != 0 else { return nil }
        return Unicode.Scalar(value)
    }

    /// 属性值里的实体（网址里常见 `&amp;`）。
    private static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var reader = HTMLReader(text)
        var result = String.UnicodeScalarView()
        while reader.position < reader.source.count {
            if reader.source[reader.position] == "&", let scalar = reader.readEntity() {
                result.append(scalar)
            } else {
                result.append(reader.source[reader.position])
                reader.position += 1
            }
        }
        return String(result)
    }
}
