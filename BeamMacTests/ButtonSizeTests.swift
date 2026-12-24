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
