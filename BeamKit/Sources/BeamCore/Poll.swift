import Foundation

/// 聊天里的投票（MSC3381，docs/RICH_MESSAGES.md“投票”）。
public struct Poll: Sendable, Equatable, Hashable {
    public struct Option: Sendable, Equatable, Hashable, Identifiable {
        public var id: String
        public var text: String
        /// 几个人选了它。
        public var votes: Int
        public var isMine: Bool

        public init(id: String, text: String, votes: Int = 0, isMine: Bool = false) {
            self.id = id
            self.text = text
            self.votes = votes
            self.isMine = isMine
        }
    }

    public var question: String
    public var options: [Option]
    /// 一个人最多选几项。
    public var maxSelections: Int
    /// 结束以前也显示结果。
    public var showsResultsEarly: Bool
    public var isEnded: Bool
    /// 一共几个人投了（多选时一个人算一次）。
    public var voters: Int

    public init(question: String, options: [Option] = [], maxSelections: Int = 1, showsResultsEarly: Bool = true,
                isEnded: Bool = false, voters: Int = 0) {
        self.question = question
        self.options = options
        self.maxSelections = max(1, maxSelections)
        self.showsResultsEarly = showsResultsEarly
        self.isEnded = isEnded
        self.voters = voters
    }

    /// 从 SDK 给的数据算：`votes` 是每个选项的 ID → 选了它的人。
    public init(question: String, answers: [(id: String, text: String)], votes: [String: [String]], ownUserID: String,
                maxSelections: Int, showsResultsEarly: Bool, isEnded: Bool) {
        let options = answers.map { answer in
            let people = Set(votes[answer.id] ?? [])
            return Option(id: answer.id, text: answer.text, votes: people.count, isMine: people.contains(ownUserID))
        }
        let known = Set(answers.map(\.id))
        let voters = votes.filter { known.contains($0.key) }.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        self.init(question: question, options: options, maxSelections: maxSelections,
                  showsResultsEarly: showsResultsEarly, isEnded: isEnded, voters: voters.count)
    }

    public var allowsMultiple: Bool { maxSelections > 1 }

    /// 票数现在能不能看：没结束的、说好结束后才显示的先不显示。
    public var showsResults: Bool { isEnded || showsResultsEarly }

    /// 占几成（投了的人里），没人投是 0。
    public func share(of option: Option) -> Double {
        voters > 0 ? min(1, Double(option.votes) / Double(voters)) : 0
    }

    /// 结束以后票最多的（并列的都算），没人投就没有。
    public var winners: Set<String> {
        guard isEnded, let most = options.map(\.votes).max(), most > 0 else { return [] }
        return Set(options.filter { $0.votes == most }.map(\.id))
    }

    /// 自己现在选着的。
    public var ownSelection: Set<String> { Set(options.filter(\.isMine).map(\.id)) }

    /// 自己改选成这几项以后的样子：点了马上变，不等服务器。
    public func selecting(_ ids: [String]) -> Poll {
        let new = Set(ids)
        var poll = self
        for index in poll.options.indices {
            let isMine = new.contains(options[index].id)
            guard isMine != options[index].isMine else { continue }
            poll.options[index].isMine = isMine
            poll.options[index].votes = max(0, options[index].votes + (isMine ? 1 : -1))
        }
        let voted = !poll.ownSelection.isEmpty, hadVoted = !ownSelection.isEmpty
        if voted != hadVoted { poll.voters = max(0, voters + (voted ? 1 : -1)) }
        return poll
    }

    /// 点了一项以后自己选的是哪几项。单选换成它，再点同一项撤掉；多选满了就不能再加，返回 nil。
    public func selection(tapping id: String) -> [String]? {
        guard !isEnded, options.contains(where: { $0.id == id }) else { return nil }
        let mine = options.filter(\.isMine).map(\.id)
        if mine.contains(id) { return mine.filter { $0 != id } }
        guard allowsMultiple else { return [id] }
        guard mine.count < maxSelections else { return nil }
        return options.map(\.id).filter { mine.contains($0) || $0 == id }
    }
}

/// 正在新建的投票。
public struct PollDraft: Sendable, Equatable {
    /// 协议最多 20 项，太多一条消息就占满屏，Beam 只让填 10 项（收到的照样全显示）。
    public static let maxOptions = 10
    public static let minOptions = 2

    public var question: String
    public var options: [String]
    public var allowsMultiple: Bool

    public init(question: String = "", options: [String] = ["", ""], allowsMultiple: Bool = false) {
        self.question = question
        self.options = options
        self.allowsMultiple = allowsMultiple
    }

    public var cleanQuestion: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 空着的不算。
    public var cleanOptions: [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// 有两项写得一样：投的时候分不清。
    public var hasDuplicates: Bool { Set(cleanOptions).count < cleanOptions.count }

    public var isEmpty: Bool { cleanQuestion.isEmpty && cleanOptions.isEmpty }

    public var canSend: Bool {
        !cleanQuestion.isEmpty && (Self.minOptions...Self.maxOptions).contains(cleanOptions.count) && !hasDuplicates
    }

    /// 整个投票一条消息装不装得下。问题和选项会写两遍（另有一份给不认投票的客户端看的纯文字）。
    public var fits: Bool { MessageText.fits(([cleanQuestion] + cleanOptions).joined(separator: "\n"), editing: true) }
}
