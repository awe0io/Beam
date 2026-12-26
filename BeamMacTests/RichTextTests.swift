import BeamCore
import SwiftUI
import Testing
@testable import Beam

/// “文字格式”里的字换成界面用的样子再换回来，格式一样不少：发送时靠这一步认粗体、斜体。
@MainActor struct RichTextTests {
    private let context = EnvironmentValues().fontResolutionContext

    @Test(arguments: [
        [], .bold, .italic, .underline, .strikethrough, .code, [.bold, .italic], [.bold, .code], [.italic, .code],
        [.bold, .italic, .underline, .strikethrough, .code],
    ] as [FormattedText.Style])
    func stylesSurviveEditing(style: FormattedText.Style) {
        let text = FormattedText(runs: [.init("普通 plain "), .init("格式 styled", style: style)])
        #expect(RichText.formatted(RichText.editable(text), in: context) == text)
    }

    @Test func toolbarSeesWhatItApplied() {
        for style in [.bold, .italic, .code, [.bold, .italic]] as [FormattedText.Style] {
            var attributes = AttributeContainer()
            RichText.apply(style, to: &attributes)
            #expect(RichText.style(of: attributes, in: context) == style)
        }
    }
}
