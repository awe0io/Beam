import SwiftUI

// 等待时显示的东西都在这里，全 App 不用转圈的 `ProgressView()`（docs/DESIGN.md 硬规则 27）：
// - 页面第一次载入：`Delayed` + 骨架（`Skeleton…`），等超过 0.3 秒才淡入；
// - 按钮、行尾、一小块地方：`WaitingDots` 三个小点；
// - 上传、下载：`TransferRing` 进度圈，能再点一下取消。

/// 等一会儿才淡入：0.3 秒内就好的等待什么都不画，不闪一下。
struct Delayed<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var isShown = false

    var body: some View {
        content
            .opacity(isShown ? 1 : 0)
            .task {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                withAnimation(.easeOut(duration: 0.22)) { isShown = true }
            }
    }
}

/// 整块一起缓慢地明暗呼吸（一次 2.8 秒），表示还在等。按钟点算，几块同时出现也步调一致。减弱动态效果时不动。
private struct Breathing: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate / 2.8 * 2 * .pi
            content.opacity(reduceMotion ? 0.8 : 0.75 + 0.25 * cos(phase))
        }
    }
}

/// 三个小点依次亮起来：按钮、行尾、一小块地方在等服务器。颜色跟着外面的 `foregroundStyle`；只变明暗，不上下跳。
struct WaitingDots: View {
    var size: CGFloat = 5.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: size * 0.75) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = 0.5 + 0.5 * sin((time / 1.2 - Double(index) / 6) * 2 * .pi)
                    Circle()
                        .frame(width: size, height: size)
                        .opacity(reduceMotion ? 1 - 0.3 * Double(index) : 0.28 + 0.72 * wave)
                }
            }
        }
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel("正在处理")
    }
}

/// 上传、下载的进度圈：一点就出现，中间百分比（小的只放取消的小叉），再点一下能取消。
/// 还不知道进度时是一圈慢慢呼吸的底环，不写 0%（有的下载从头到尾都不报进度，写 0% 像卡住了）。
struct TransferRing: View {
    enum Kind { case upload, download }

    let value: Double?
    var kind = Kind.download
    var color: Color = .white
    var size: CGFloat = 48
    var showsPercent = true

    private var percent: String? {
        value?.formatted(.percent.precision(.fractionLength(0)))
    }

    var body: some View {
        ZStack {
            if let value {
                Circle().stroke(color.opacity(0.3), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(value, 0.02))
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: value)
            } else {
                Circle().stroke(color.opacity(0.6), lineWidth: 3)
                    .modifier(Breathing())
            }
            VStack(spacing: 1) {
                if showsPercent, let percent {
                    Text(percent)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(kind == .upload ? String(localized: "正在发送") : String(localized: "正在下载"))
        .accessibilityValue(percent ?? "")
    }
}

// MARK: - 骨架

/// 一条灰块，圆角按高度走。
private struct SkeletonBar: View {
    var width: CGFloat?
    var height: CGFloat = 12

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.08))
            .frame(width: width, height: height)
    }
}

private extension View {
    /// 骨架整块只读一句“正在加载”，不一块一块读。
    func skeleton() -> some View {
        modifier(Breathing())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载")
    }
}

/// 图标 / 头像 + 两行字的几行：聊天列表、设备、成员。
struct SkeletonRows: View {
    var count = 3
    var iconSize: CGFloat = 24
    /// 两行内容之间的空，加起来和真的行一样高。
    var spacing: CGFloat = 24

    private static let widths: [(CGFloat, CGFloat)] = [(120, 200), (88, 164), (144, 216), (104, 148), (128, 184), (96, 204)]

    var body: some View {
        Delayed {
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(0..<count, id: \.self) { index in
                    let (title, detail) = Self.widths[index % Self.widths.count]
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: iconSize, height: iconSize)
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBar(width: title, height: 13)
                            SkeletonBar(width: detail, height: 11)
                        }
                    }
                    .frame(minHeight: iconSize)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .skeleton()
        }
    }
}

/// 会话第一次打开：几条贴着底的气泡，左右错开。
struct ConversationSkeleton: View {
    private static let bubbles: [(isOwn: Bool, width: CGFloat, height: CGFloat)] = [
        (false, 188, 36), (false, 132, 36), (true, 164, 36), (false, 224, 58), (true, 108, 36), (true, 196, 36),
    ]

    var body: some View {
        Delayed {
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                ForEach(Self.bubbles.indices, id: \.self) { index in
                    let bubble = Self.bubbles[index]
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.incomingBubble)
                        .frame(width: bubble.width, height: bubble.height)
                        .frame(maxWidth: .infinity, alignment: bubble.isOwn ? .trailing : .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .skeleton()
        }
        .allowsHitTesting(false)
    }
}

/// “照片和文件”第一次打开：日期 + 几排方格，和真的网格同样的列宽、间距。
struct MediaSkeleton: View {
    var body: some View {
        Delayed {
            VStack(alignment: .leading, spacing: 0) {
                SkeletonBar(width: 56, height: 12)
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 9)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 180), spacing: 2)], spacing: 2) {
                    ForEach(0..<12, id: \.self) { _ in
                        Rectangle()
                            .fill(Color.incomingBubble)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
            }
            .skeleton()
        }
        .allowsHitTesting(false)
    }
}
