import Foundation

/// 登录 / 注册那段“聊天”里从上到下有哪些东西。全由 `SignInModel` 的状态推出来，不另存聊天记录：
/// 回去改某一步，后面的问答自然就没了。
enum SignInTranscript {
    typealias Step = SignInModel.Step

    /// 刚发出去、还在等服务器的那条回答。
    struct Pending: Equatable {
        let step: Step
        let value: String
    }

    enum Item: Equatable, Identifiable {
        /// 被服务器退出之类的一句提醒，在最上面。
        case notice(String)
        /// Beam 的问题。当前这一步带说明，没过时说明换成哪里不对；问过的只留一句。
        case question(Step, isCurrent: Bool, error: String?)
        /// 当前这一步问题下面的东西：选登录还是注册、条款、忘了密码怎么办。
        case extras(Step)
        /// 自己的回答。`isLatest`：最后一条做完的，下面写“轻点可修改”。
        case answer(Step, value: String, isPending: Bool, isLatest: Bool)
        /// Beam 正在输入：真的在等服务器时才有，不演戏。
        case typing

        /// 回答从“在等”变成“做完”是同一条，不重新出场。
        var id: String {
            switch self {
            case .notice: "notice"
            case .question(let step, _, _): "question-\(step.rawValue)"
            case .extras(let step): "extras-\(step.rawValue)"
            case .answer(let step, _, _, _): "answer-\(step.rawValue)"
            case .typing: "typing"
            }
        }
    }

    /// 密码不管多长都显示 8 个点，不让人数出位数。
    static let maskedPassword = String(repeating: "•", count: 8)

    /// 气泡里写什么。
    static func value(for step: Step, text: String) -> String {
        step == .password ? maskedPassword : text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func items(
        notice: String?, completed: [SignInModel.CompletedStep], step: Step,
        pending: Pending?, error: String?
    ) -> [Item] {
        var items: [Item] = []
        if let notice { items.append(.notice(notice)) }
        // 请求做完、步骤已经换了的那一刻，发出去的那条就在 `completed` 里了。
        let waiting = pending.flatMap { $0.step == step ? $0 : nil }
        for done in completed {
            items.append(.question(done.step, isCurrent: false, error: nil))
            items.append(.answer(
                done.step, value: value(for: done.step, text: done.value), isPending: false,
                isLatest: waiting == nil && done.step == completed.last?.step))
        }
        items.append(.question(step, isCurrent: true, error: waiting == nil ? error : nil))
        if hasExtras(step) { items.append(.extras(step)) }
        if let waiting {
            items.append(.answer(step, value: waiting.value, isPending: true, isLatest: false))
            items.append(.typing)
        }
        return items
    }

    private static func hasExtras(_ step: Step) -> Bool { step != .username }
}
