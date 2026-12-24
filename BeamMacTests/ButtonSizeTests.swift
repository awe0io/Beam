import AppKit
import SwiftUI
import Testing
@testable import Beam

/// 主次两颗按钮放在一起时要一样大（docs/DESIGN.md 硬规则 30）。
@MainActor @Suite struct ButtonSizeTests {
    private func size(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }

    @Test func secondaryMatchesPrimary() {
        let primary = size(Button {} label: { OnboardingButtonLabel(title: "重新检查") }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule))
        let secondary = size(Button {} label: { OnboardingButtonLabel(title: "退出登录") }.secondaryCapsule())
        #expect(primary == secondary)
    }
}

/// 气泡限宽：长的停在上限，短的照自己的宽度，不撑开。
@MainActor @Suite struct CappedWidthTests {
    private func width(_ view: some View) -> CGFloat { NSHostingView(rootView: view).fittingSize.width }

    @Test func shortContentKeepsItsWidth() {
        #expect(width(Color.red.frame(width: 80, height: 10).cappedWidth(200)) == 80)
    }

    @Test func longTextStopsAtTheCap() {
        let text = Text(verbatim: String(repeating: "很长的一句话", count: 40))
        #expect(width(text.cappedWidth(200)) <= 200)
    }
}
