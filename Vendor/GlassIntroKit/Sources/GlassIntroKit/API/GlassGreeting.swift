// Added by Beam; not part of GlassIntroKit. Licensed under the same terms.

import SwiftUI

/// The welcome's first picture on its own: the mark, in colour where the
/// launch leaves it, gathers into the point of a pen and writes "hello" in
/// glass, then goes on by itself.
///
/// The view starts clear, over whatever the app shows, and is dark from then
/// on. What was written is handed to `onFinish`, placed in this view, so the
/// app's next picture can grow out of it. A Skip button sits at the bottom.
public struct GlassGreeting: View {
    /// How long the mark rests before the dark closes in: the launch screen
    /// above it is still clearing.
    private static let rest = 0.8
    /// The part of the motion's own rest that is left out.
    private static let lead = GreetingPlan.launchRest - 0.35
    /// How long the finished word stays.
    private static let hold = 0.4
    private static let end = GreetingPlan.launchRest + GreetingPlan.approachDelay + GreetingPlan.approachDuration
        + GreetingPlan.writingDuration + GreetingPlan.tipFadeDuration

    private let content: WelcomeContent
    private let label: Text
    private let skip: Text
    private let onFinish: @MainActor (Path) -> Void

    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @State private var canvasSize = CGSize.zero
    /// When the mark began to gather.
    @State private var began: Date?
    @State private var isDark = false
    @State private var isLit = false
    @State private var isFinished = false

    /// - Parameter label: What VoiceOver says in place of the picture.
    public init(mark: GlassIntroMark, label: Text, skip: Text, onFinish: @escaping @MainActor (Path) -> Void) {
        content = WelcomeContent(GlassIntro(appName: "", mark: mark, pages: [.greeting("", message: "")]))
        self.label = label
        self.skip = skip
        self.onFinish = onFinish
    }

    public var body: some View {
        ZStack {
            Color.black
                .opacity(isDark ? 1 : 0)

            WelcomeBackdrop(
                styles: [BackdropStyle(.automatic, picture: .page(.greeting))],
                reducesMotion: reducesMotion,
                reducesTransparency: reducesTransparency
            )
            .scaleEffect(isLit || reducesMotion ? 1 : 1.08)
            .blur(radius: isLit || reducesMotion ? 0 : 24)
            .opacity(isLit ? 1 : 0)

            picture

            Color.clear
                .accessibilityElement()
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)

            // There from the start and only faded, as in the full welcome.
            WelcomeSkipButton(skip: GlassIntroSkip(label: skip, action: finish), isRevealed: isDark)
                .padding(.bottom, WelcomeBottom.skipPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
        // A container, or the action is merged into Skip, which then reports
        // the whole stage's frame.
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, finish)
        #if os(macOS)
        .onExitCommand(perform: finish)
        #endif
        #if os(iOS)
        // In light mode the status bar is black text, unreadable on the dark.
        .statusBarHidden(isDark && !isFinished)
        #endif
        .task { await play() }
    }

    @ViewBuilder
    private var picture: some View {
        if canvasSize.width > 1, canvasSize.height > 1 {
            let motion = self.motion
            TimelineView(.animation(paused: began == nil || isFinished || reducesMotion)) { context in
                IntroFrameView(
                    frame: motion.frame(at: time(at: context.date), interaction: interaction),
                    canvasSize: canvasSize,
                    content: content
                )
            }
            // With Reduce Motion the word is simply there, once it is dark.
            .opacity(reducesMotion && !isDark ? 0 : 1)
            .allowsHitTesting(false)
        }
    }

    private var interaction: IntroInteraction {
        IntroInteraction(reducesMotion: reducesMotion)
    }

    private var motion: GreetingMotion {
        let canvas = IntroCanvas(size: canvasSize, bodyDiameterRatio: content.mark.bodyDiameterRatio)
        return GreetingMotion(
            entry: .handoff(.launch),
            context: content.context(page: 0, canvas: canvas, outlines: [:], textTop: nil)
        )
    }

    /// The motion's clock at `date`.
    private func time(at date: Date) -> Double {
        guard !reducesMotion else {
            return Self.end
        }
        guard let began else {
            return 0
        }
        return max(date.timeIntervalSince(began), 0) + Self.lead
    }

    private func play() async {
        do {
            try await Task.sleep(for: .seconds(reducesMotion ? 0.3 : Self.rest))
            withAnimation(.easeInOut(duration: reducesMotion ? 0.35 : 0.6)) {
                isDark = true
            }
            guard !reducesMotion else {
                withAnimation(.easeOut(duration: 0.35)) {
                    isLit = true
                }
                try await Task.sleep(for: .seconds(1.8))
                finish()
                return
            }
            began = .now
            // The light rises out of the black as the word is written.
            try await Task.sleep(for: .seconds(1))
            withAnimation(.easeInOut(duration: 3)) {
                isLit = true
            }
            try await Task.sleep(for: .seconds(Self.end - Self.lead - 1 + Self.hold))
            finish()
        } catch {
            return
        }
    }

    private func finish() {
        guard !isFinished else {
            return
        }
        isFinished = true
        guard canvasSize.width > 1, canvasSize.height > 1 else {
            onFinish(Path())
            return
        }
        let frame = motion.frame(at: time(at: .now), interaction: interaction)
        onFinish(frame.glass.first?.path ?? Path())
    }
}
