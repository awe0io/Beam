import BeamCore
import Foundation

/// 填写页输入框下面的几条说明（用户 2026-12-25：原来只有一行灰字，“介绍规则很空”）。
/// 能边打边看的排第一条，写着还差什么，做到了当场打勾；其余是这一步该知道的事。
/// 最多三条、每条一行：这块的高度是留好的，下面的按钮不跟着跳。报错时第一条换成报错。
extension SignInModel {
    struct Rule: Identifiable, Equatable {
        enum State {
            /// 只是说明。
            case info
            /// 还没做到。
            case waiting
            case met
            /// 这样写肯定不对。
            case problem
        }

        let id: String
        let text: String
        var state = State.info
    }

    var rules: [Rule] {
        switch step {
        case .mode: []
        case .server: serverRules
        case .email: emailRules
        case .code: codeRules
        case .password: passwordRules
        case .newPassword: [
            lengthRule(of: newPassword),
            Rule(id: "safe", text: String(localized: "通行密钥和加密聊天不受影响")),
            Rule(id: "where", text: Self.passwordStaysText),
        ]
        case .name: nameRules
        case .username: usernameRules
        case .invite: [
            Rule(id: "who", text: String(localized: "邀请你的人会给你一串邀请码")),
            Rule(id: "paste", text: String(localized: "整段消息粘贴进来也行，会自己挑出邀请码")),
        ]
        }
    }

    /// 标题下面那一行。做完的小条在那儿时不显示。
    var subtitle: String? {
        switch step {
        case .server: String(localized: "自己搭的、朋友搭的都行")
        case .email where decidesByEmail: String(localized: "注册过就登录，没注册过就建新账号")
        case .email where mode == .appleLink: String(localized: "用注册 Beam 时的邮箱")
        case .password where appleIdentity?.emailTaken == true && mode == .appleLink:
            String(localized: "\(appleIdentity?.email ?? "") 注册过 Beam")
        default: nil
        }
    }

    // MARK: 每一步

    private var serverRules: [Rule] {
        let text = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        let look: Rule = switch serverCheck {
        case .found(let url): Rule(id: "found", text: String(localized: "找到了 \(Self.display(url))"), state: .met)
        case .checking: Rule(id: "found", text: String(localized: "正在找这台服务器"), state: .waiting)
        case .failed: Rule(id: "found", text: String(localized: "没找到，看看域名有没有写错"), state: .problem)
        case .idle where text.isEmpty: Rule(id: "found", text: String(localized: "填它的域名，例如 matrix.example.com"), state: .waiting)
        case .idle: Rule(id: "found", text: String(localized: "还不是完整的域名"), state: .waiting)
        }
        return [
            look,
            Rule(id: "kind", text: String(localized: "要是 Matrix 服务器")),
            Rule(id: "where", text: String(localized: "账号和加密后的聊天都存在那台服务器上")),
        ]
    }

    /// 域名像是打错了，多半想写的是这个：框下面给一颗按钮，点了替他改。
    var emailSuggestion: String? {
        guard step == .email, case .complete(_, let suggestion) = EmailDraft(emailText) else { return nil }
        return suggestion
    }

    func acceptEmailSuggestion() {
        guard !isWorking, let emailSuggestion else { return }
        emailText = emailSuggestion
    }

    private var emailRules: [Rule] {
        func shape(_ text: String, _ state: Rule.State) -> Rule { Rule(id: "shape", text: text, state: state) }
        let look: Rule = switch EmailDraft(emailText) {
        case .missing(.everything): shape(String(localized: "填完整的邮箱，例如 name@example.com"), .waiting)
        case .missing(.name): shape(String(localized: "@ 前面还没写"), .waiting)
        case .missing(.at): shape(String(localized: "还差 @ 和后面的部分"), .waiting)
        case .missing(.domain): shape(String(localized: "@ 后面写完整，例如 gmail.com"), .waiting)
        case .problem(.space): shape(String(localized: "邮箱中间不能有空格"), .problem)
        case .problem(.severalAts): shape(String(localized: "只能有一个 @"), .problem)
        case .problem(.chinesePunctuation): shape(String(localized: "有中文标点，切到英文再打"), .problem)
        case .complete: shape(String(localized: "邮箱格式没问题"), .met)
        }
        var rules = [look]
        if mode != .appleLink { rules.append(Rule(id: "use", text: String(localized: "登录和找回密码都用它"))) }
        rules.append(Rule(id: "private", text: String(localized: "别的用户看不到你的邮箱")))
        if inviteFollows { rules[rules.count - 1] = Self.inviteRule }
        return rules
    }

    private var codeRules: [Rule] {
        let why: Rule = if mode == .reset {
            Rule(id: "why", text: String(localized: "填对了就能设新密码"))
        } else if decidesByEmail {
            // 先说清是在建新账号：老用户多半是邮箱打错了，上面的小条看得到填的是哪个。
            Rule(id: "new", text: String(localized: "这个邮箱还没注册过，填对了就建新账号"))
        } else {
            Rule(id: "why", text: String(localized: "填满 6 位自动核对，不用点按钮"))
        }
        return [
            why,
            Rule(id: "spam", text: String(localized: "10 分钟内有效，没收到就看看垃圾邮件")),
            inviteFollows && mode == .register ? Self.inviteRule
                : Rule(id: "one", text: String(localized: "重新发送后，前一封里的就不能用了")),
        ]
    }

    private var passwordRules: [Rule] {
        let stays = Rule(id: "where", text: Self.passwordStaysText)
        switch mode {
        case .register:
            return [
                lengthRule(of: password),
                Rule(id: "unique", text: String(localized: "别和其他网站用同一个")),
                inviteFollows ? Self.inviteRule : stays,
            ]
        case .appleLink:
            return [
                Rule(id: "link", text: String(localized: "输登录密码，把苹果登录关联到这个账号")),
                Rule(id: "next", text: String(localized: "以后点“通过 Apple 继续”就能登录")),
                stays,
            ]
        default:
            return [
                Rule(id: "known", text: String(localized: "输注册时设的登录密码")),
                stays,
                canResetPassword
                    ? Rule(id: "forgot", text: String(localized: "忘了就收一封验证码，重新设一个"))
                    : Rule(id: "forgot", text: String(localized: "忘了要请这台服务器的管理员重置")),
            ]
        }
    }

    private var nameRules: [Rule] {
        let name = Self.usableName(nameText)
        let later = Rule(id: "later", text: String(localized: "可以和别人重名，以后随时能改"))
        guard assignsID else {
            return [
                Rule(id: "seen", text: name.map { Self.seenText($0) } ?? String(localized: "空着就先显示用户名"), state: name == nil ? .info : .met),
                later,
            ]
        }
        return [
            Rule(id: "seen", text: name.map { Self.seenText($0) } ?? String(localized: "别人在聊天里看到的就是它"), state: name == nil ? .waiting : .met),
            later,
            Rule(id: "id", text: String(localized: "找人用的账户 ID 先随机给，进去后能改")),
        ]
    }

    private var usernameRules: [Rule] {
        guard isNamingAccount else {
            return [
                Rule(id: "shape", text: String(localized: "不用带 @ 和服务器，例如 lin")),
                Rule(id: "other", text: String(localized: "账号在别的服务器上，就填完整的 @lin:example.org")),
            ]
        }
        let isEmpty = usernameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isValid = MatrixUserID.signInName(fromInput: usernameText) != nil
        let free: Rule = if isNameAvailable {
            Rule(id: "free", text: String(localized: "没人用，可以注册"), state: .met)
        } else if nameCheck == .checking {
            Rule(id: "free", text: String(localized: "正在查有没有人用"), state: .waiting)
        } else {
            Rule(id: "free", text: String(localized: "没被别人用过"), state: .waiting)
        }
        return [
            Rule(
                id: "shape", text: String(localized: "只用小写字母、数字和 . _ = - / +"),
                state: isEmpty ? .waiting : isValid ? .met : .problem),
            free,
            Rule(id: "fixed", text: String(localized: "别人靠它找到你，注册后不能改")),
        ]
    }

    // MARK: 几处共用的

    private func lengthRule(of password: String) -> Rule {
        let missing = Self.minPasswordLength - password.count
        if missing <= 0 { return Rule(id: "length", text: String(localized: "够 8 位了"), state: .met) }
        return Rule(
            id: "length",
            text: password.isEmpty ? String(localized: "至少 8 位") : String(localized: "至少 8 位，还差 \(missing) 位"),
            state: .waiting)
    }

    /// 名字太长就截短，只占一行。
    private static func seenText(_ name: String) -> String {
        let short = name.count > 14 ? String(name.prefix(13)) + "…" : name // l10n: 不翻
        return String(localized: "别人会看到“\(short)”")
    }

    private static var passwordStaysText: String { String(localized: "只发给你的服务器，手机上不存") }

    private static var inviteRule: Rule { Rule(id: "invite", text: String(localized: "后面还要填邀请码")) }
}
