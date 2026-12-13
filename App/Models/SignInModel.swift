import BeamCore
import Foundation
import Observation

/// 分步登录：一次只问一项（服务器 → 用户名 → 密码），过了校验才进下一步，
/// 做完的项收成顶部的小条，点了能回去改（硬规则 18）。还不连网络：最后一步交给
/// AppModel，现在是占位实现。
@MainActor
@Observable
final class SignInModel {
    enum Step: Int, CaseIterable, Comparable, Identifiable {
        case server, username, password

        var id: Int { rawValue }

        static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }

        /// 收成小条时的名字。
        var label: String {
            switch self {
            case .server: "服务器"
            case .username: "用户名"
            case .password: "密码"
            }
        }

        var question: String {
            switch self {
            case .server: "你的服务器地址"
            case .username: "你的用户名"
            case .password: "输入密码"
            }
        }

        var hint: String {
            switch self {
            case .server: "邀请你的人会告诉你，例如 matrix.example.com"
            case .username: "不用带 @ 和服务器，例如 lin"
            case .password: "密码只发给你的服务器"
            }
        }
    }

    var step: Step = .server
    var serverText = ""
    var usernameText = ""
    var password = ""

    private(set) var server: URL?
    private(set) var localpart: String?
    private(set) var error: String?
    private(set) var isSigningIn = false
    /// 每次校验没过加一，界面跟着晃一下、给警告触感。
    private(set) var rejections = 0
    /// 每过一步加一，界面给成功触感。
    private(set) var confirmations = 0

    /// 当前这一步的输入现在就合格（输入框旁的勾）。
    var currentInputIsValid: Bool {
        switch step {
        case .server: HomeserverAddress.normalize(serverText) != nil
        case .username: MatrixUserID.localpart(fromInput: usernameText) != nil
        case .password: !password.isEmpty
        }
    }

    /// 已经做完、收在顶部的步骤和它们的值。
    var completed: [CompletedStep] {
        var items: [CompletedStep] = []
        if step > .server, let server {
            items.append(CompletedStep(step: .server, value: server.absoluteString.replacingOccurrences(of: "https://", with: "")))
        }
        if step > .username, let localpart {
            items.append(CompletedStep(step: .username, value: localpart))
        }
        return items
    }

    struct CompletedStep: Identifiable {
        let step: Step
        let value: String
        var id: Step { step }
    }

    /// 改了输入，上一次的错误提示就不再算数。
    func inputChanged() {
        error = nil
    }

    /// 回去改做完的某一步。
    func edit(_ target: Step) {
        guard target < step, !isSigningIn else { return }
        error = nil
        step = target
    }

    /// 键盘回车或“继续”。
    func submit(with app: AppModel) async {
        guard !isSigningIn else { return }
        switch step {
        case .server:
            guard let url = HomeserverAddress.normalize(serverText) else {
                return reject("地址不对，填服务器的域名，例如 matrix.example.com")
            }
            server = url
            advance(to: .username)
        case .username:
            guard let name = MatrixUserID.localpart(fromInput: usernameText) else {
                return reject(usernameText.isEmpty ? "先填用户名" : "用户名只能有小写字母、数字和 . _ = - / +")
            }
            localpart = name
            advance(to: .password)
        case .password:
            guard !password.isEmpty else { return reject("先填密码") }
            guard let server, let localpart else { return edit(.server) }
            isSigningIn = true
            defer { isSigningIn = false }
            do {
                try await app.signIn(SignInRequest(homeserver: server, localpart: localpart, password: password))
                confirmations += 1
            } catch {
                reject("登录没成功，检查一下用户名和密码")
            }
        }
    }

    private func advance(to next: Step) {
        error = nil
        confirmations += 1
        step = next
    }

    private func reject(_ message: String) {
        error = message
        rejections += 1
    }
}
