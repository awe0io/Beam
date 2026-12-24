import BeamCore
import SwiftUI

#if os(iOS)
/// “我 → Apple 登录”：看关联了没有；没关联的输登录密码、用 Apple 确认后关联上。
struct AppleAccountView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        MePage(String(localized: "Apple 登录")) {
            if app.appleLinked == true {
                MeSection {
                    MeRow {
                        StatusCard(
                            tone: .success,
                            title: String(localized: "已关联 Apple 账号"),
                            detail: String(localized: "登录时可以点“通过 Apple 继续”，也能用它设登录密码、确认注销账号。")
                        )
                    } trailing: { EmptyView() }
                }
            } else {
                linkSections
            }
        }
        .animation(Motion.snappy(reduceMotion), value: app.appleLinked)
        .task { await app.refreshAppleLink() }
    }

    @ViewBuilder private var linkSections: some View {
        MeSection {
            MeFieldRow { focused = true } field: {
                SecureField("登录密码", text: $password)
                    .textContentType(.password)
                    .focused($focused)
                    .submitLabel(.done)
                    .onChange(of: password) { error = nil }
                    .accessibilityIdentifier("apple-link-password")
            }
        } footer: {
            if let error {
                Text(error).foregroundStyle(Color.beamDanger)
            } else {
                Text("关联后，登录时点“通过 Apple 继续”就行。先输登录密码，确认这个账号是你的。")
            }
        }
        AppleContinueButton(action: link)
            .overlay { if isWorking { WaitingDots().foregroundStyle(.beamSecondary).offset(x: 134) } }
            .disabled(isWorking || password.isEmpty)
            .frame(maxWidth: .infinity)
    }

    private func link() {
        guard !isWorking, !password.isEmpty else { return }
        focused = false
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.linkApple(password: password)
                password = ""
            } catch is CancellationError {
            } catch MatrixAccountError.wrongCredentials {
                error = String(localized: "登录密码不对")
                focused = true
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
#endif
