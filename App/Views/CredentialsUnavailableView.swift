import SwiftUI

/// 启动时钥匙串读不出来（不等于没登录，比如系统钥匙串暂时出错）：不直接进登录页，
/// 因为重新登录会盖掉钥匙串里本机聊天库的密钥，以前的消息就打不开了。
/// 先让用户“再试一次”；确定不要了才去登录。
struct CredentialsUnavailableView: View {
    @Environment(AppModel.self) private var app
    @State private var isRetrying = false
    @State private var isConfirmingDiscard = false

    var body: some View {
        ContentUnavailableView {
            Label("读不出登录信息", systemImage: "key.slash")
        } description: {
            Text(app.restoreRetryFailed > 0
                 ? String(localized: "还是读不出来。可以重启手机后再打开 Beam 试试。")
                 : String(localized: "系统钥匙串暂时读不出来。再试一次一般就好了；直接重新登录的话，这台设备上以前的聊天记录会打不开。"))
        } actions: {
            VStack(spacing: 12) {
                Button(action: retry) {
                    OnboardingButtonLabel(title: String(localized: "再试一次"), isWorking: isRetrying)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(isRetrying)
                Button { isConfirmingDiscard = true } label: {
                    OnboardingButtonLabel(title: String(localized: "重新登录"))
                }
                .secondaryCapsule()
                .disabled(isRetrying)
                .confirmationDialog("重新登录？", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
                    Button("重新登录", role: .destructive) {
                        Task { await app.discardUnreadableCredentials() }
                    }
                } message: {
                    Text("这台设备上以前的聊天记录会打不开。开启过通行密钥的话，登录后用通行密钥还能恢复以前的消息。")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.beamBackground)
        .sensoryFeedback(.error, trigger: app.restoreRetryFailed)
    }

    private func retry() {
        guard !isRetrying else { return }
        isRetrying = true
        Task {
            defer { isRetrying = false }
            await app.retryRestore()
        }
    }
}
