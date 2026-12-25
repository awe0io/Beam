import Foundation

/// 正在填的邮箱现在缺什么：边打边看，填写页据此说“还差什么”。只看写法，不联网，也不说这个邮箱存不存在。
/// 只挡明显写错的，别的交给服务器：太严会误伤 `a+b@` 这类真邮箱。
public enum EmailDraft: Equatable, Sendable {
    /// 还没写完，接着打就行，不算错。
    public enum Missing: Equatable, Sendable {
        /// 什么都没填。
        case everything
        /// `@` 前面是空的。
        case name
        /// 还没打 `@`。
        case at
        /// `@` 后面还不完整（空的、没有点、点后面没写完）。
        case domain
    }

    /// 接着打也不会对的。
    public enum Problem: Equatable, Sendable {
        case space
        case severalAts
        /// 输入法没切，打成了中文的 ＠ 。 ，。
        case chinesePunctuation
    }

    case missing(Missing)
    case problem(Problem)
    /// 写法没问题。`suggestion`：域名像是打错了，多半想写的是这个。
    case complete(address: String, suggestion: String?)

    public init(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { self = .missing(.everything); return }
        guard !text.contains(where: \.isWhitespace) else { self = .problem(.space); return }
        guard !text.contains(where: { Self.chinesePunctuation.contains($0) }) else { self = .problem(.chinesePunctuation); return }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { self = .problem(.severalAts); return }
        guard parts.count == 2 else { self = .missing(.at); return }
        guard !parts[0].isEmpty else { self = .missing(.name); return }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        // 没有一个字母的顶级域名。
        guard labels.count > 1, labels.allSatisfy({ !$0.isEmpty }), (labels.last?.count ?? 0) > 1 else {
            self = .missing(.domain)
            return
        }
        let better = Self.corrected(domain: parts[1].lowercased())
        self = .complete(address: text, suggestion: better.map { "\(parts[0])@\($0)" })
    }

    /// 写法没问题时的邮箱（去掉了两头的空白）。
    public var address: String? {
        if case .complete(let address, _) = self { return address }
        return nil
    }

    private static let chinesePunctuation: Set<Character> = ["＠", "。", "．", "，", "、"] // l10n: 不翻

    /// 只收真的不会是别家的写法。`mail.com`、`ymail.com` 是真有的邮箱，不提；
    /// `gmail.co` 正打到一半就是这样，也不提。
    private static func corrected(domain: String) -> String? {
        if let known = misspelled[domain] { return known }
        // .con、.cmo 不是真有的后缀。
        for wrong in [".con", ".cmo", ".ocm", ".vom", ".xom"] where domain.hasSuffix(wrong) {
            let fixed = domain.dropLast(wrong.count) + ".com"
            return misspelled[String(fixed)] ?? String(fixed)
        }
        return nil
    }

    private static let misspelled: [String: String] = {
        let wrong = [
            "gmail.com": ["gmial", "gmai", "gmal", "gamil", "gnail", "gmaill", "gmali", "gmil", "gmaul", "gimail", "ggmail"],
            "outlook.com": ["outlok", "outloook", "outlock", "outllook", "oulook", "outook", "outlool"],
            "hotmail.com": ["hotmial", "hotmal", "hotmai", "hotmil", "hotamil", "homail"],
            "icloud.com": ["iclod", "icoud", "iclould", "icluod", "iclud", "icolud"],
            "foxmail.com": ["foxmial", "foxmal", "foxmai", "foxamil"],
            "yahoo.com": ["yaho", "yahooo", "yhaoo", "yahho"],
        ]
        return wrong.reduce(into: [:]) { table, entry in
            for name in entry.value { table[name + ".com"] = entry.key }
        }
    }()
}
