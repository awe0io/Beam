import BeamCore
import CoreText
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 带格式的字（BeamCore 的 `FormattedText`）和界面用的 `AttributedString` 互相换。
@MainActor
enum RichText {
    typealias Style = FormattedText.Style
    private typealias FontKey = AttributeScopes.SwiftUIAttributes.FontAttribute
    private typealias UnderlineKey = AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute
    private typealias StrikethroughKey = AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute
    private typealias BackgroundKey = AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute

    /// 斜体用斜切的系统字体：中文字体没有斜体，系统的 `.italic()` 对汉字没有变化。
    static func font(_ style: Style) -> Font {
        #if os(iOS)
        let size = UIFont.preferredFont(forTextStyle: .body).pointSize
        let base = style.contains(.code)
            ? UIFont.monospacedSystemFont(ofSize: size * 0.92, weight: style.contains(.bold) ? .semibold : .regular)
            : UIFont.systemFont(ofSize: size, weight: style.contains(.bold) ? .semibold : .regular)
        guard style.contains(.italic) else { return Font(base as CTFont) }
        let slanted = base.fontDescriptor.withMatrix(CGAffineTransform(a: 1, b: 0, c: slant, d: 1, tx: 0, ty: 0))
        return Font(UIFont(descriptor: slanted, size: base.pointSize) as CTFont)
        #else
        let size = NSFont.preferredFont(forTextStyle: .body).pointSize
        let base = style.contains(.code)
            ? NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: style.contains(.bold) ? .semibold : .regular)
            : NSFont.systemFont(ofSize: size, weight: style.contains(.bold) ? .semibold : .regular)
        guard style.contains(.italic) else { return Font(base as CTFont) }
        let slanted = base.fontDescriptor.withMatrix(AffineTransform(m11: 1, m12: 0, m21: slant, m22: 1, tX: 0, tY: 0))
        return Font((NSFont(descriptor: slanted, size: base.pointSize) ?? base) as CTFont)
        #endif
    }

    private static let slant: CGFloat = 0.22

    // MARK: 显示

    /// 气泡里的字：链接加下划线（蓝底气泡里链接也是白字，靠下划线认出来），等宽的垫一层浅底。
    static func display(_ runs: [FormattedText.Run], isOwn: Bool) -> AttributedString {
        runs.reduce(into: AttributedString()) { result, run in
            var piece = styled(run)
            if run.link != nil { piece[UnderlineKey.self] = .single }
            if run.style.contains(.code) {
                piece[BackgroundKey.self] = isOwn ? Color.white.opacity(0.18) : Color.primary.opacity(0.08)
            }
            result += piece
        }
    }

    private static func styled(_ run: FormattedText.Run) -> AttributedString {
        var piece = AttributedString(run.text)
        piece[FontKey.self] = font(run.style)
        if run.style.contains(.underline) { piece[UnderlineKey.self] = .single }
        if run.style.contains(.strikethrough) { piece[StrikethroughKey.self] = .single }
        piece.link = run.link
        return piece
    }

    // MARK: 编辑

    static func editable(_ text: FormattedText) -> AttributedString {
        text.runs.reduce(into: AttributedString()) { $0 += styled($1) }
    }

    /// 编辑框里的字换回来。粘贴进来的别的样式（颜色、字号）不要。
    static func formatted(_ text: AttributedString, in context: Font.Context) -> FormattedText {
        FormattedText(runs: text.runs.map { run in
            FormattedText.Run(
                String(text[run.range].characters),
                style: style(font: run[FontKey.self], underline: run[UnderlineKey.self],
                             strikethrough: run[StrikethroughKey.self], in: context),
                link: run.link)
        })
    }

    static func style(of attributes: AttributeContainer, in context: Font.Context) -> Style {
        style(font: attributes[FontKey.self], underline: attributes[UnderlineKey.self],
              strikethrough: attributes[StrikethroughKey.self], in: context)
    }

    static func apply(_ style: Style, to attributes: inout AttributeContainer) {
        attributes[FontKey.self] = font(style)
        attributes[UnderlineKey.self] = style.contains(.underline) ? .single : nil
        attributes[StrikethroughKey.self] = style.contains(.strikethrough) ? .single : nil
    }

    private static func style(font: Font?, underline: Text.LineStyle?, strikethrough: Text.LineStyle?, in context: Font.Context) -> Style {
        var style: Style = []
        if underline != nil { style.insert(.underline) }
        if strikethrough != nil { style.insert(.strikethrough) }
        guard let font else { return style }
        let resolved = font.resolve(in: context)
        if resolved.isBold { style.insert(.bold) }
        if resolved.isMonospaced { style.insert(.code) }
        if resolved.isItalic || CTFontGetMatrix(resolved.ctFont).c != 0 { style.insert(.italic) }
        return style
    }
}
