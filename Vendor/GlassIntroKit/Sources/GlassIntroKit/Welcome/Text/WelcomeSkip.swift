// Added by Beam; not part of GlassIntroKit. Licensed under the same terms.

import SwiftUI

/// Where the buttons sit, the same on every page. Measured from the bottom of
/// the window, home indicator included.
enum WelcomeBottom {
    static let buttonHeight: CGFloat = 48
    /// Beneath Skip: clear of the home indicator.
    static let skipPadding: CGFloat = 34
    static let skipHeight: CGFloat = 44
    /// Beneath the page's button.
    static let padding = skipPadding + skipHeight + 8
}

/// What Skip says and does. The app gives it, so that it can leave the
/// welcome its own way.
struct GlassIntroSkip {
    let label: Text
    let action: @MainActor () -> Void
}

extension EnvironmentValues {
    @Entry var glassIntroSkip: GlassIntroSkip?
}

extension View {
    /// Shows a Skip button beneath the welcome's own, within the thumb's
    /// reach, until the last page.
    public func glassIntroSkip(_ label: Text, action: @escaping @MainActor () -> Void) -> some View {
        environment(\.glassIntroSkip, GlassIntroSkip(label: label, action: action))
    }
}

/// Plain text, quieter than the button above it, with a full-size target.
struct WelcomeSkipButton: View {
    let skip: GlassIntroSkip
    let isRevealed: Bool

    var body: some View {
        Button(action: skip.action) {
            skip.label
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(minWidth: 120, minHeight: WelcomeBottom.skipHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isRevealed ? 1 : 0)
        .allowsHitTesting(isRevealed)
        .disabled(!isRevealed)
        .accessibilityHidden(!isRevealed)
        .accessibilityIdentifier("welcome-skip")
    }
}
