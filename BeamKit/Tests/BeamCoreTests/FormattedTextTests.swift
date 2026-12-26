import Foundation
import Testing
@testable import BeamCore

@Suite struct FormattedTextTests {
    private typealias Run = FormattedText.Run

    private func parse(_ html: String) -> [FormattedText.Run] { FormattedText(html: html)?.runs ?? [] }
    private func plain(_ html: String) -> String { FormattedText(html: html)?.plain ?? "" }

    @Test func plainTextHasNoFormatting() {
        let text = FormattedText("2*3*4 <b>")
        #expect(text.isPlain)
        #expect(text.plain == "2*3*4 <b>")
        #expect(text.html == "2*3*4 &lt;b&gt;")
    }

    @Test func writesTheSmallSetOfTags() {
        let text = FormattedText(runs: [
            Run("粗", style: .bold), Run("斜", style: .italic), Run("线", style: .underline),
            Run("删", style: .strikethrough), Run("a<b", style: .code), Run("全", style: [.bold, .italic]),
        ])
        #expect(text.html == "<strong>粗</strong><em>斜</em><u>线</u><del>删</del><code>a&lt;b</code><strong><em>全</em></strong>")
        #expect(text.plain == "粗斜线删a<b全")
    }

    /// 发出去再读回来还是一样：换行、连着的空格、行首的空格、尖括号、引号都不丢。
    @Test func roundTrips() {
        let texts = [
            FormattedText(runs: [Run("第一行\n\n"), Run("  缩进  两格", style: .bold), Run("\n尾 & \"引\" <x>")]),
            FormattedText(runs: [Run("let a = 1", style: .code), Run(" 看 "), Run("网站", link: URL(string: "https://example.com/?a=1&b=2"))]),
            FormattedText(runs: [Run("a", style: .bold), Run(" ", style: []), Run("b", style: [.italic, .underline])]),
        ]
        for text in texts { #expect(FormattedText(html: text.html) == text, "\(text.html)") }
    }

    @Test func mergesAndTrims() {
        #expect(FormattedText(runs: [Run("a"), Run(""), Run("b")]).runs == [Run("ab")])
        #expect(FormattedText(runs: [Run(" \n"), Run(" 你好 ", style: .bold), Run("\n")]).trimmed().runs == [Run("你好", style: .bold)])
        #expect(FormattedText(runs: [Run(" \n ")]).trimmed().runs.isEmpty)
    }

    @Test func readsInlineTags() {
        #expect(parse("<b>粗</b> 和 <i>斜</i>") == [Run("粗", style: .bold), Run(" 和 "), Run("斜", style: .italic)])
        #expect(parse("<strong><em>都有</em></strong>") == [Run("都有", style: [.bold, .italic])])
        #expect(parse("<S>大写</S>") == [Run("大写", style: .strikethrough)])
        // 不认识的标签只留里面的字。
        #expect(parse("<font color='red'>红</font><span data-mx-color=\"#fff\">白</span>") == [Run("红白")])
    }

    @Test func collapsesWhitespaceLikeABrowser() {
        #expect(plain("a\n   b\t c") == "a b c")
        #expect(plain("<p> a </p>\n<p> b </p>") == "a\n\nb")
        #expect(plain("a<br>b<br/>\n<br />c") == "a\nb\n\nc")
        #expect(plain("<b>a</b> <i>b</i>") == "a b")
    }

    @Test func readsBlocks() {
        #expect(plain("<h1>标题</h1><p>正文</p>") == "标题\n\n正文")
        #expect(plain("<ul><li>一</li><li>二</li></ul>") == "• 一\n• 二")
        #expect(plain("<ol><li><p>一</p></li><li>二</li></ol>完") == "1. 一\n2. 二\n完")
        #expect(plain("<ul><li>一<ul><li>里</li></ul></li></ul>") == "• 一\n    • 里")
        #expect(parse("<pre><code>a\n  b\n</code></pre>") == [Run("a\n  b", style: .code)])
        #expect(parse("<blockquote>引</blockquote>答") == [Run("引", style: .quote), Run("\n\n答")])
    }

    @Test func dropsWhatShouldNotShow() {
        #expect(plain("<mx-reply><blockquote>旧</blockquote></mx-reply>新") == "新")
        #expect(plain("<script>alert('<b>')</script>好<style>p{}</style>") == "好")
        #expect(plain("好<!-- 注释 <b> -->的") == "好的")
        #expect(FormattedText(html: "<p>  </p>") == nil)
        #expect(FormattedText(html: "<script>没收尾") == nil)
    }

    @Test func entitiesAndStrayAngleBrackets() {
        #expect(plain("1 &lt; 2 &amp;&amp; &#x4F60;&#22909; &unknown; &") == "1 < 2 && 你好 &unknown; &")
        #expect(plain("3 < 5 > 1") == "3 < 5 > 1")
        #expect(plain("半个标签 <b") == "半个标签 <b")
    }

    /// 只认 http / https；显示的字是一个网址、却指向别的网站，不用它给的地址。
    @Test func links() {
        #expect(parse("<a href=\"https://example.com/a?x=1&amp;y=2\">看</a>") == [Run("看", link: URL(string: "https://example.com/a?x=1&y=2"))])
        #expect(parse("<a href=\"javascript:alert(1)\">点</a>") == [Run("点")])
        #expect(parse("<a href='https://evil.example.net'>https://bank.example.com</a>") == [Run("https://bank.example.com")])
        #expect(parse("<a href='https://www.example.com/long'>example.com</a>").first?.link?.absoluteString == "https://www.example.com/long")
        #expect(parse("前<a href='https://example.com'>中</a>后").map(\.link) == [nil, URL(string: "https://example.com"), nil])
    }

    @Test func displayedShowsWhereLinksGo() {
        let named = FormattedText(runs: [Run("看"), Run("这里", link: URL(string: "https://example.com/x"))]).displayed
        #expect(named.plain == "看这里 (example.com)")
        // 网址跨着两种样子也认得出，两段都能点。
        let split = FormattedText(runs: [Run("去 https://exam"), Run("ple.com", style: .bold), Run(" 吧")]).displayed
        #expect(split.plain == "去 https://example.com 吧")
        #expect(split.runs.filter { $0.link != nil }.map(\.text) == ["https://exam", "ple.com"])
        #expect(split.runs.compactMap(\.link).allSatisfy { $0.absoluteString == "https://example.com" })
    }

    /// 嵌套再深也不爆栈，太长的不读。
    @Test func survivesHostileInput() {
        let deep = String(repeating: "<b>", count: 10_000) + "深"
        #expect(plain(deep) == "深")
        #expect(FormattedText(html: String(repeating: "a", count: 80_000)) == nil)
    }

    @Test func formattedTextCountsBothCopies() {
        let bold = FormattedText(runs: [Run(String(repeating: "a", count: 22_490), style: .bold)])
        #expect(MessageText.fits(bold))
        #expect(!MessageText.fits(bold, editing: true))
        #expect(!MessageText.fits(FormattedText(runs: [Run(String(repeating: "a", count: 23_000), style: .bold)])))
    }
}
