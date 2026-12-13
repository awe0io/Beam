import SwiftUI

/// 空状态：系统的 ContentUnavailableView，放在可用空间的上三分之一处，不放正中（硬规则 11）。
struct EmptyState: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                    .frame(height: proxy.size.height * 0.12)
                ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// 功能页头部的状态卡片：和下面分组同宽，底色是状态色的浅色，
/// 第一行彩色圆点 + 状态，第二行一句说明（硬规则 15）。放在 List / Form 的第一个 Section 里。
struct StatusCard: View {
    let tone: StatusTone
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tone.color)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tone.color)
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .listRowBackground(tone.color.opacity(0.12))
    }
}

/// 还没接上的功能。用 Sheet 打开，下拉就能关；macOS 的 Sheet 不能下拉，才放一个“完成”。
struct PlaceholderSheet: View {
    let feature: PlaceholderFeature

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EmptyState(title: feature.title, systemImage: feature.systemImage, message: feature.message)
                .background(Color.beamBackground)
                .navigationTitle(feature.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(macOS)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
                #endif
        }
        #if os(iOS)
        .presentationDetents([.fraction(0.72), .large])
        #else
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }
}

/// 骨架阶段还没做的功能，各自一句人话说明。
enum PlaceholderFeature: String, Identifiable {
    case addFriend, newGroup, scanToSignIn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .addFriend: "添加好友"
        case .newGroup: "新建群聊"
        case .scanToSignIn: "扫码登录电脑"
        }
    }

    var systemImage: String {
        switch self {
        case .addFriend: "person.badge.plus"
        case .newGroup: "person.3"
        case .scanToSignIn: "qrcode.viewfinder"
        }
    }

    var message: String {
        switch self {
        case .addFriend: "按用户名找到对方，发起加密私聊。下个版本开放。"
        case .newGroup: "拉几位好友建一个加密群聊。下个版本开放。"
        case .scanToSignIn: "用手机扫电脑上的二维码，两边核对同一个两位数确认码就登录好了。之后的版本开放。"
        }
    }
}

/// 引导流程（欢迎页、登录注册）唯一的提交按钮：玻璃胶囊，居中，宽 220、高约 44。
/// 不做整宽，用户嫌整宽 50 高的按钮太大（2026-12-13）。
struct OnboardingButtonLabel: View {
    let title: String
    var isWorking = false

    var body: some View {
        ZStack {
            Text(title)
                .opacity(isWorking ? 0 : 1)
            if isWorking {
                ProgressView()
            }
        }
        .font(.body.weight(.semibold))
        .frame(width: 220)
        .padding(.vertical, 5)
    }
}
