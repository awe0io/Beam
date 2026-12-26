import SwiftUI

/// 填写页的输入框：胶囊描边，标签平时在框里，一打字就缩小、升到上面（用户 2026-12-25 定）。
struct FloatingField<Field: View, Trailing: View>: View {
    enum Tone { case idle, good, bad }

    let label: String
    /// 框里有字了。
    let isFloating: Bool
    let tone: Tone
    @ViewBuilder let field: Field
    @ViewBuilder let trailing: Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 58
    /// 标签升多高、字降多低，两行才不挨着。
    @ScaledMetric(relativeTo: .body) private var lift: CGFloat = 13
    @ScaledMetric(relativeTo: .body) private var drop: CGFloat = 9

    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                Text(label)
                    .font(.body)
                    .foregroundStyle(tone == .bad ? Color.beamDanger : Color.beamSecondary)
                    .lineLimit(1)
                    .scaleEffect(isFloating ? 0.74 : 1, anchor: .leading)
                    .offset(y: isFloating ? -lift : 0)
                    .id(label)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                field
                    .offset(y: isFloating ? drop : 0)
            }
            trailing
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .frame(minHeight: height)
        .background(Color.beamChatBackground, in: Capsule())
        .overlay { Capsule().strokeBorder(border, lineWidth: 1.5) }
        .contentShape(Capsule())
        .animation(Motion.snappy(reduceMotion), value: isFloating)
        .animation(Motion.snappy(reduceMotion), value: label)
        .animation(Motion.snappy(reduceMotion), value: tone)
    }

    private var border: Color {
        switch tone {
        case .idle: Color.primary.opacity(0.28)
        case .good: StatusTone.success.color.opacity(0.8)
        case .bad: Color.beamDanger
        }
    }
}

/// 验证码的 6 个格子。真正收字的框（`field`）盖在上面，字是透明的：系统自动填、长按粘贴照常能用。
struct CodeCells<Field: View>: View {
    let code: String
    let length: Int
    let isLocked: Bool
    let hasError: Bool
    @ViewBuilder let field: Field

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 58

    var body: some View {
        let digits = Array(code)
        HStack(spacing: 8) {
            ForEach(0..<length, id: \.self) { index in
                let digit = index < digits.count ? String(digits[index]) : nil
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.beamChatBackground)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(border(isNext: index == digits.count, isFilled: digit != nil), lineWidth: 1.5)
                    if let digit {
                        Text(verbatim: digit)
                            .font(.title2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(isLocked ? Color.beamSecondary : Color.primary)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                    }
                }
                .frame(height: height)
            }
        }
        .accessibilityHidden(true)
        .overlay { field }
        .contentShape(.rect)
        .animation(Motion.snappy(reduceMotion), value: code)
        .animation(Motion.snappy(reduceMotion), value: hasError)
    }

    private func border(isNext: Bool, isFilled: Bool) -> Color {
        if hasError { return .beamDanger }
        if isNext, !isLocked { return .primary }
        return .primary.opacity(isFilled ? 0.5 : 0.22)
    }
}

/// 输入框下面的几条说明：做到了当场打勾，报错占第一条。
struct RuleList: View {
    let rules: [SignInModel.Rule]
    let error: String?
    /// 邮箱域名像是打错了：第一条换成一颗按钮，点了替他改。
    let suggestion: String?
    let acceptSuggestion: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 三行的高度留好，规则多一条少一条、换步骤，下面的按钮都不动。
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 66

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error {
                row(text: error, state: .problem)
                    .accessibilityIdentifier("signin-error")
                    .transition(.opacity)
            } else if let suggestion {
                suggestionButton(suggestion)
                    .transition(.opacity)
            } else if let first = rules.first {
                row(text: first.text, state: first.state)
                    .id(first.id)
                    .transition(.opacity)
            }
            // 报错可能占两行，少放一条。
            ForEach(rules.dropFirst().prefix(error == nil ? 2 : 1)) { rule in
                row(text: rule.text, state: rule.state)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
        .animation(Motion.snappy(reduceMotion), value: rules)
        .animation(Motion.snappy(reduceMotion), value: error)
        .animation(Motion.snappy(reduceMotion), value: suggestion)
    }

    private func row(text: String, state: SignInModel.Rule.State) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon(state)
                .frame(width: 16)
                .contentTransition(.symbolEffect(.replace))
            Text(text)
                .foregroundStyle(state == .problem ? Color.beamDanger : state == .met ? Color.primary : Color.beamSecondary)
                .contentTransition(.opacity)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityValue(state == .met ? String(localized: "已做到") : "")
    }

    private func icon(_ state: SignInModel.Rule.State) -> some View {
        let look: (name: String, color: Color, size: CGFloat) = switch state {
        case .info: ("circle.fill", Color.beamSecondary.opacity(0.7), 5)
        case .waiting: ("circle", Color.beamSecondary, 13)
        case .met: ("checkmark.circle.fill", StatusTone.success.color, 13)
        case .problem: ("exclamationmark.circle.fill", Color.beamDanger, 13)
        }
        return Image(systemName: look.name)
            .font(.system(size: look.size, weight: .semibold))
            .foregroundStyle(look.color)
            // 小圆点对着字的中间，不贴着底线。
            .alignmentGuide(.firstTextBaseline) { state == .info ? $0[VerticalAlignment.center] + 4.5 : $0[.firstTextBaseline] }
    }

    private func suggestionButton(_ address: String) -> some View {
        Button(action: acceptSuggestion) {
            HStack(spacing: 6) {
                Text("是不是 \(address)？")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("改成它")
                    .fontWeight(.semibold)
                    .fixedSize()
            }
            .font(.footnote)
            .foregroundStyle(StatusTone.progress.color)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(StatusTone.progress.color.opacity(0.12), in: Capsule())
            .verticalHitPadding(8)
            // 占的高度和一行字一样，下面的按钮不动。
            .padding(.vertical, -5)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("signin-email-suggestion")
    }
}
