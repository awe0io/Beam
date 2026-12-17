import SwiftUI

/// 账号被服务器管理员锁定了（M_USER_LOCKED）：不弹“输入密码”（输了也登不进），整页说清楚。
/// 本机的聊天记录都留着，管理员解锁后点“再检查一次”接着用；不想等就退出。
struct AccountLockedView: View {
    @Environment(AppModel.self) private var app
    @State private var isChecking = false
    @State private var isConfirmingSignOut = false

    var body: some View {
        ContentUnavailableView {
            Label("账号被锁定了", systemImage: "lock.trianglebadge.exclamationmark")
        } description: {
            Text(app.lockCheckFailed > 0
                 ? String(localized: "还是锁着的。服务器管理员解锁后再试。")
                 : String(localized: "服务器管理员锁定了这个账号，暂时不能收发消息。这台设备上的聊天记录都还在，解锁后就能接着用。"))
        } actions: {
            VStack(spacing: 12) {
                Button(action: recheck) {
                    OnboardingButtonLabel(title: String(localized: "再检查一次"), isWorking: isChecking)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(isChecking || app.isSigningOut)
                .accessibilityIdentifier("account-locked-recheck")
                Button { isConfirmingSignOut = true } label: {
                    OnboardingButtonLabel(title: String(localized: "退出登录"))
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .disabled(isChecking || app.isSigningOut)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.beamBackground)
        .sensoryFeedback(.error, trigger: app.lockCheckFailed)
        .confirmationDialog("退出登录？", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
            Button("退出并删除本机记录", role: .destructive) { Task { await app.signOut() } }
        } message: {
            Text("这台设备上的聊天记录会删掉。开启过聊天恢复密码的话，解锁后重新登录输入它还能找回以前的消息。")
        }
    }

    private func recheck() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            defer { isChecking = false }
            await app.recheckLockedAccount()
        }
    }
}
