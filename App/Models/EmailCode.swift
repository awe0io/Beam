import BeamCore
import Foundation
import Observation

/// 往邮箱发 6 位验证码、核对。登录页、“我 → 邮箱”和登录后忘了密码共用。
@MainActor
@Observable
final class EmailCode {
    nonisolated static let length = 6

    struct Sent {
        let email: String
        let purpose: EmailCodePurpose
        fileprivate var clientSecret = UUID().uuidString
        fileprivate var attempt = 0
        fileprivate var sid: String?
        fileprivate(set) var isVerified = false

        fileprivate var proof: EmailProof? { sid.map { EmailProof(sid: $0, clientSecret: clientSecret) } }
    }

    /// 最近一次发成的。
    private(set) var sent: Sent?
    /// 什么时候能重发（存时刻不存秒数：切去邮件 App 再回来也准）。
    private(set) var resendAt: Date?

    /// 核对过的邮箱证明，注册、重置密码、换邮箱时带上。
    var proof: EmailProof? { sent?.isVerified == true ? sent?.proof : nil }

    /// 还要等几秒才能重发。
    func wait(at now: Date) -> Int {
        resendAt.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } ?? 0
    }

    func isSent(to email: String, for purpose: EmailCodePurpose) -> Bool { sent?.email == email && sent?.purpose == purpose }

    /// 换了邮箱、换了用处、或者上一次已经核对过，就从头来，发成了才换掉原来的：没发成还能接着填原来的码。
    /// 同一个邮箱重发，次数加一服务器才会再发；没发成也算一次，服务器那边已经记下了。
    func send(to email: String, for purpose: EmailCodePurpose, on server: URL, with app: AppModel) async throws {
        let resending = sent.flatMap { isSent(to: email, for: purpose) && !$0.isVerified ? $0 : nil }
        var next = resending ?? Sent(email: email, purpose: purpose)
        next.attempt += 1
        if resending != nil { sent = next }
        next.sid = try await app.matrix.sendEmailCode(
            to: email, for: purpose, clientSecret: next.clientSecret, attempt: next.attempt, on: server)
        sent = next
        resendAt = Date.now.addingTimeInterval(60)
    }

    /// 核对过的再调一次什么都不做。
    func verify(_ code: String, on server: URL, with app: AppModel) async throws {
        guard let sent, !sent.isVerified, let proof = sent.proof else { return }
        do {
            try await app.matrix.verifyEmailCode(code, proof: proof, on: server)
        } catch {
            // 过期了马上能重发，不用等。
            if error as? MatrixAccountError == .emailCodeExpired { resendAt = nil }
            throw error
        }
        self.sent?.isVerified = true
    }

    func forget() {
        sent = nil
        resendAt = nil
    }

    /// 只挡明显写错的（没有 @、域名没有点、带空格），别的交给服务器：太严会误伤 a+b@ 这类真邮箱。
    nonisolated static func email(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !text.contains(where: \.isWhitespace),
              parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return nil }
        return text
    }

    /// 只留数字；粘了整段邮件就挑出里面的 6 位码。
    nonisolated static func code(from input: String) -> String {
        let isDigit = { (c: Character) in c.isASCII && c.isNumber }
        if let whole = input.split(whereSeparator: { !isDigit($0) }).first(where: { $0.count == length }) { return String(whole) }
        return String(input.filter(isDigit).prefix(length))
    }
}
