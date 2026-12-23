import BeamCore
import Foundation
import Observation

/// 分步登录 / 注册：一次只问一项，过了校验才进下一步，做完的项收成顶部的小条，点了能回去改（硬规则 18）。
///
/// 邮箱用来登录，账户 ID 用来找人，姓名是别人看到的（用户 2026-12-22 定）。走哪几步看 `flow`：
/// 登录是邮箱 → 密码（忘了密码：验证码 → 新密码）；注册是邮箱 → 验证码 → 密码 → 姓名 →（服务器要才有）邀请码。
/// 账户 ID 不问，随机给一个，进去后能改（用户 2026-12-23 定，`assignsID`）；没有这套的服务器才多一步自己起用户名。
/// 登录和注册共用一个入口（用户 2026-12-23 定）：填了邮箱，服务器说注册过就输密码，没注册过就发验证码建新账号（`decidesByEmail`）。
/// 不会用邮箱登录的服务器（自己搭的标准 Matrix）照旧分登录、注册两个入口：用户名 → 密码，注册也不问邮箱。
/// 默认用 Beam 的服务器 beam.awe0.com，不提服务器；选“用自己的服务器”才多一步填域名：输入停下来就在后台找
/// （`.well-known` + versions），找到了出绿勾并填满光束导轨，回车即过。
@MainActor
@Observable
final class SignInModel {
    static let defaultServer = "beam.awe0.com"
    /// 默认服务器找到后的地址（`discoverHomeserver` 去掉末尾斜杠后就是这个），一开始就当作做完的第一步。
    static let defaultServerURL = URL(string: "https://beam.awe0.com")

    enum Mode: Equatable {
        case signIn, register
        /// 忘了登录密码：从登录的密码一步进来，设好新的直接登录。
        case reset
        /// 用苹果注册：不设密码、不收验证码。
        case apple
        /// 已经有 Beam 账号、还没关联苹果：输登录密码关联上，不再建一个。
        case appleLink
    }

    enum Step: String, Identifiable {
        case server, mode, email, code, password, newPassword, name, username, invite

        var id: Self { self }

        /// 读屏念气泡、输入框占位用的名字。
        var label: String {
            switch self {
            case .server: String(localized: "服务器")
            case .mode: String(localized: "方式")
            case .username: String(localized: "用户名")
            case .password: String(localized: "密码")
            case .newPassword: String(localized: "新密码")
            case .name: String(localized: "姓名")
            case .email: String(localized: "邮箱")
            case .code: String(localized: "验证码")
            case .invite: String(localized: "邀请码")
            }
        }
    }

    /// 这次要走的步骤，按先后。进退、顶部小条、换步骤的方向都按它算。
    var flow: [Step] {
        (usesOwnServer ? [.server] : []) + [.mode] + (mode.map { steps(for: $0) } ?? [])
    }

    private func steps(for mode: Mode) -> [Step] {
        switch mode {
        case .signIn: signsInByEmail ? [.email, .password] : [.username, .password]
        case .reset: steps(for: modeBeforeReset) + [.code, .newPassword]
        case .register: (verifiesEmail ? [.email, .code] : []) + [.password, .name] + ownNaming + [.invite]
        case .apple: (asksName ? [.name] : []) + ownNaming + [.invite]
        case .appleLink: appleIdentity?.emailTaken == true ? [.password] : [.email, .password]
        }
    }

    private var ownNaming: [Step] { assignsID ? [] : [.username] }

    private func position(_ step: Step) -> Int { flow.firstIndex(of: step) ?? 0 }

    /// `step` 在现在这一步前面，已经做完了。
    private func isDone(_ step: Step) -> Bool {
        flow.firstIndex(of: step).map { $0 < position(self.step) } ?? false
    }

    /// 后台找服务器的状态，只对当时的输入算数。
    enum ServerCheck: Equatable {
        case idle
        case checking
        case found(URL)
        case failed

        var isFound: Bool {
            if case .found = self { return true }
            return false
        }
    }

    /// 首屏默认用 Beam 的服务器（#39）；自己搭的从“用自己的服务器”进服务器一步。
    var step: Step = .mode {
        didSet { if step != oldValue { movedBack = position(step) < position(oldValue) } }
    }
    /// 最近一次换步骤是往回（点做完的气泡改、服务器说用户名被占又退回去）：问题直接显示，不打点。
    private(set) var movedBack = false
    var serverText = SignInModel.defaultServer
    var usernameText = ""
    var password = ""
    var newPassword = ""
    /// 重置密码时顺便让别的设备都退出。
    var signsOutOtherDevices = false
    var nameText = ""
    var emailText = ""
    var codeText = ""
    var inviteCode = ""

    private(set) var mode: Mode?
    /// 从“登录或注册”进来的：是登录还是注册，交出邮箱才知道；退回来换个邮箱就重新判断。
    private(set) var decidesByEmail = false
    /// 首屏把登录和注册合成一个按钮：服务器用邮箱登录、会发验证码才行。Beam 的服务器还没问到就当它会。
    var mergesEntries: Bool {
        guard let server, let known = supports[server] else { return !usesOwnServer }
        return known.signsIn && known.sendsCodes
    }
    /// 忘了密码是从登录还是从关联苹果岔出来的：设好新密码、或者退回来，接着原来的做。
    private var modeBeforeReset: Mode = .signIn
    /// 正在起新的用户名（用密码或用苹果注册），不是登录。
    var isNamingAccount: Bool { mode == .register || mode == .apple }
    /// 服务器核对过、还没关联账号的苹果身份：退回首页再点一次不用重新确认。
    private var appleIdentity: AppleIdentity?
    /// 苹果给的是转发地址，看不出这个人以前注册过没有：问一句有没有账号，免得一个人两个账号。
    var asksAppleAccount = false
    /// 苹果给了姓名就不再问。
    private var asksName = true
    /// 现在这台服务器用邮箱登录、注册时要验证邮箱。选登录还是注册时问好的。
    private(set) var signsInByEmail = false
    private(set) var verifiesEmail = false
    /// 注册时账户 ID 随机给，不用自己起用户名。
    private(set) var assignsID = false
    /// 这次注册用的随机 ID：没成就接着用它再试，不每次换一个（上次可能其实成了，只是回应丢了）。
    @ObservationIgnored private var assignedID: String?
    /// 问过的服务器，不重复问。
    private var supports: [URL: EmailSupport] = [:]
    private(set) var server: URL? = SignInModel.defaultServerURL
    /// 选了“用自己的服务器”：多一步填域名，对话里多一条“服务器”。默认（Beam 的服务器）都不提。
    private(set) var usesOwnServer = false
    private(set) var localpart: String?
    private(set) var serverCheck: ServerCheck = .idle
    /// 注册时在后台查用户名有没有被占：查过没被占才打勾，被占了当场说。
    private(set) var nameCheck: NameCheck = .idle
    private(set) var error: String?
    /// 粘贴的邀请文字写着别的服务器：邀请码那一步下面蓝字提醒，旁边一个按钮换过去（不是出错）。
    private(set) var inviteServer: String?
    /// 从邀请文字里拆出来的邀请码和它的服务器：换到那台服务器时这个码留着，不用再粘一遍。
    @ObservationIgnored private var parsedInvite: (token: String, host: String?)?
    /// 正在等服务器（找服务器、查用户名、登录、注册），提交按钮就地转圈。
    private(set) var isWorking = false
    /// 每次校验没过加一，界面跟着晃一下、给警告触感。
    private(set) var rejections = 0
    /// 每过一步加一，界面给成功触感。
    private(set) var confirmations = 0

    /// 发到邮箱的验证码。改用户名、密码不影响；换邮箱、换服务器才作废。
    let emailCode = EmailCode()
    /// 服务器说后面还要邀请码：第一步先说一声。
    private(set) var inviteFollows = false
    /// 服务器记着“邮箱做完了”的注册会话，邀请码要接着它填。
    @ObservationIgnored private var registrationSession: String?
    /// 都填完了、注册时服务器说某一项要重来（验证过期、密码太简单）：改好那一项就直接接着注册，不从头再走。
    @ObservationIgnored private var isFixing = false
    /// 进服务器一步之前在哪：没换就退回去。
    @ObservationIgnored private var stepBeforeServer: Step = .mode
    /// 自动交过的验证码：不对的话改了再自动交，不反复交同一个。
    @ObservationIgnored private var triedCode: String?

    @ObservationIgnored private var serverTask: Task<Void, Never>?
    @ObservationIgnored private var nameTask: Task<Void, Never>?

    enum NameCheck: Equatable {
        case idle
        case checking
        /// 这台服务器上这个名字没被占。换了名字或服务器就不算数。
        case available(name: String, server: URL)
    }

    func question(for step: Step) -> String {
        switch step {
        case .server: String(localized: "你的服务器")
        case .mode: Self.modeQuestion
        case .username: isNamingAccount ? String(localized: "起个用户名") : String(localized: "你的用户名")
        case .password: mode == .register ? String(localized: "设个密码") : String(localized: "输入密码")
        case .newPassword: String(localized: "设个新密码")
        case .name: String(localized: "你的姓名")
        case .email: String(localized: "你的邮箱")
        case .code: String(localized: "输入验证码")
        case .invite: String(localized: "填邀请码")
        }
    }

    func hint(for step: Step) -> String {
        switch step {
        case .server: String(localized: "填你自己搭的 Matrix 服务器的域名")
        case .mode: Self.modeHint
        case .username: isNamingAccount
            ? String(localized: "别人靠它找到你。小写字母、数字和 . _ = - / +，注册后不能改")
            : String(localized: "不用带 @ 和服务器，例如 lin")
        case .password:
            switch mode {
            case .register: String(localized: "至少 8 位，只发给你的服务器")
            case .appleLink: appleIdentity?.emailTaken == true
                ? String(localized: "\(appleIdentity?.email ?? "") 注册过 Beam。输登录密码关联上，以后点“通过 Apple 继续”就能登录")
                : String(localized: "输登录密码关联上，以后点“通过 Apple 继续”就能登录")
            default: String(localized: "密码只发给你的服务器")
            }
        case .newPassword: String(localized: "至少 8 位。通行密钥和加密聊天不受影响")
        case .name where assignsID: String(localized: "别人在聊天里看到的名字，以后随时能改。找人用的账户 ID 先随机给一个，进去后能改")
        case .name: String(localized: "别人在聊天里看到的名字，以后随时能改；空着就先显示用户名")
        case .email:
            switch mode {
            case _ where decidesByEmail: String(localized: "注册过就直接登录，没注册过就建新账号")
            case .appleLink: String(localized: "注册 Beam 时用的邮箱")
            case .register: inviteFollows
                ? String(localized: "登录和找回密码都用它，别的用户看不到；后面还要填邀请码")
                : String(localized: "登录和找回密码都用它，别的用户看不到")
            default: String(localized: "注册时用的邮箱")
            }
        // 先说清是在建新账号：老用户多半是邮箱打错了，看得到填的是哪个。
        case .code where decidesByEmail && mode == .register: inviteFollows
            ? String(localized: "\(emailCode.sent?.email ?? "") 还没注册过，验证码已发过去，10 分钟内有效；后面还要填邀请码")
            : String(localized: "\(emailCode.sent?.email ?? "") 还没注册过，验证码已发过去，10 分钟内有效；没收到就看看垃圾邮件")
        case .code: String(localized: "已发到 \(emailCode.sent?.email ?? "")，10 分钟内有效；没收到就看看垃圾邮件")
        case .invite: String(localized: "邀请你的人会给你一串邀请码，整段消息粘贴进来也行")
        }
    }

    #if os(macOS)
    private static let modeQuestion = String(localized: "怎么登录")
    private static let modeHint = String(localized: "手机上已经登录了 Beam 就扫码；注册要是需要邀请码，找邀请你的人要")
    #else
    private static let modeQuestion = String(localized: "登录还是注册")
    private static let modeHint = String(localized: "注册要是需要邀请码，找邀请你的人要")
    #endif

    var submitTitle: String {
        switch step {
        case .password where mode == .appleLink: String(localized: "关联并登录")
        case .password where mode == .signIn: String(localized: "登录")
        case .newPassword: String(localized: "重置并登录")
        case .name where assignsID: inviteFollows ? String(localized: "继续") : String(localized: "注册")
        case .name where trimmedName.isEmpty: String(localized: "跳过")
        case .username where isNamingAccount && !inviteFollows: String(localized: "注册")
        case .invite: String(localized: "注册")
        default: String(localized: "继续")
        }
    }

    /// 这一步交出去就是登录 / 注册（键盘的回车键写“前往”，不是“下一步”）。
    var submitsForm: Bool {
        switch step {
        case .password: mode != .register
        case .username: isNamingAccount
        case .name: assignsID
        case .newPassword, .invite, .code: true
        default: false
        }
    }

    /// 当前这一步的输入现在就合格（输入框旁的勾）。服务器一步要真的找到了才算。
    var currentInputIsValid: Bool {
        switch step {
        case .server: serverCheck.isFound
        case .mode: false
        case .username: MatrixUserID.signInName(fromInput: usernameText) != nil
        case .password: mode == .register ? password.count >= Self.minPasswordLength : !password.isEmpty
        case .newPassword: newPassword.count >= Self.minPasswordLength
        case .name: !assignsID || Self.usableName(nameText) != nil
        case .email: EmailCode.email(from: emailText) != nil
        case .code: codeText.count == EmailCode.length
        case .invite: !inviteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// 输入框旁的绿勾：真的核对过才打（找到了服务器、查过用户名没被占、新密码够长）。
    /// 登录时的邮箱、用户名和密码、验证码、邀请码要交给服务器才知道对不对，不提前打勾。
    var isInputVerified: Bool {
        switch step {
        case .server: serverCheck.isFound
        case .username: isNamingAccount && isNameAvailable
        case .password: mode == .register && currentInputIsValid
        case .newPassword: currentInputIsValid
        case .mode, .name, .email, .code, .invite: false
        }
    }

    private static let minPasswordLength = 8
    static let maxNameLength = 64
    private var trimmedName: String {
        String(nameText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
    }

    /// 去掉两头的空白、截到服务器收得下；看不见的（只有空格、零宽字符）是 nil。
    static func usableName(_ text: String) -> String? {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
        let isVisible = name.unicodeScalars.contains {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
                && $0.properties.generalCategory != .control && $0.properties.generalCategory != .format && $0 != "\u{2800}"
        }
        return isVisible ? name : nil
    }

    private var isNameAvailable: Bool {
        guard let server, let name = MatrixUserID.signInName(fromInput: usernameText)?.localpart else { return false }
        return nameCheck == .available(name: name, server: server)
    }

    /// 正在后台核对当前这一项（不锁输入）。
    var isCheckingInput: Bool {
        switch step {
        case .server: serverCheck == .checking
        case .username: nameCheck == .checking
        default: false
        }
    }

    /// 输入框底部光束导轨的充能进度（0...1）：跟着输入和校验走，合格了就填满。
    var inputProgress: Double {
        // 注册的用户名格式对了还不算完，查过没被占才填满。
        if step == .username, isNamingAccount, currentInputIsValid { return isNameAvailable ? 1 : 0.6 }
        if step == .name { return trimmedName.isEmpty ? 0 : 1 }
        if currentInputIsValid { return 1 }
        switch step {
        case .server:
            let trimmed = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return 0 }
            if serverCheck == .checking { return 0.72 }
            if serverCheck == .failed { return 0.35 }
            return min(0.55, Double(trimmed.count) * 0.04)
        case .mode, .name:
            return 0
        case .username:
            let trimmed = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? 0 : 0.3
        case .password:
            if password.isEmpty { return 0 }
            return mode == .register ? min(1, Double(password.count) / Double(Self.minPasswordLength)) : 1
        case .newPassword:
            return min(1, Double(newPassword.count) / Double(Self.minPasswordLength))
        case .email:
            return emailText.isEmpty ? 0 : 0.3
        case .code:
            return min(1, Double(codeText.count) / Double(EmailCode.length))
        case .invite:
            return 0
        }
    }

    /// 已选的自建服务器域名（首屏提示和回退恢复用）。
    var activeCustomServerDisplay: String? {
        guard usesOwnServer, let server else { return nil }
        return Self.display(server)
    }

    /// 已经做完、收在顶部的步骤和它们的值。只留认得出是谁的（服务器、邮箱、用户名），多了会挤成省略号；
    /// 别的用返回键一步步退回去改。
    var completed: [CompletedStep] {
        var items: [CompletedStep] = []
        if isDone(.server), let server { items.append(CompletedStep(step: .server, value: Self.display(server))) }
        if isDone(.email), let email = EmailCode.email(from: emailText) { items.append(CompletedStep(step: .email, value: email)) }
        if isDone(.username), let localpart { items.append(CompletedStep(step: .username, value: localpart)) }
        return items
    }

    struct CompletedStep: Identifiable {
        let step: Step
        let value: String
        var id: Step { step }
    }

    private static func display(_ url: URL) -> String {
        url.absoluteString
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    // MARK: 输入

    /// 改了输入，上一次的错误提示就不再算数。
    func inputChanged() {
        error = nil
    }

    /// 邀请码框里粘了整段邀请文字：只留下邀请码；文字里写了别的服务器就提醒先换（#19 优化清单）。
    func inviteCodeChanged() {
        guard let parsed = InviteShareText.parse(inviteCode) else { return }
        inviteCode = parsed.token
        inviteServer = nil
        parsedInvite = (parsed.token, parsed.server.flatMap(HomeserverAddress.normalize)?.host())
        guard let wanted = parsed.server, let wantedURL = HomeserverAddress.normalize(wanted),
              wantedURL.host() != server?.host(), wantedURL.host() != HomeserverAddress.normalize(serverText)?.host() else { return }
        inviteServer = wanted
    }

    /// 验证码框：只留数字；粘了整段邮件就挑出里面的 6 位码。返回 true：刚凑满 6 位、这个码还没试过，可以直接交。
    func codeTextChanged() -> Bool {
        let digits = EmailCode.code(from: codeText)
        if digits != codeText { codeText = digits }
        guard step == .code, !isWorking, digits.count == EmailCode.length, digits != triedCode else { return false }
        return true
    }

    /// 服务器地址变了：停下来 0.5 秒就在后台找一次。
    func serverTextChanged(using app: AppModel) {
        error = nil
        serverTask?.cancel()
        guard HomeserverAddress.normalize(serverText) != nil else {
            serverCheck = .idle
            return
        }
        serverCheck = .checking
        let text = serverText
        serverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let result = try? await app.matrix.discoverHomeserver(text)
            guard !Task.isCancelled, let self, self.serverText == text else { return }
            self.serverCheck = result.map(ServerCheck.found) ?? .failed
            // 默认服务器一开始就当作过了：后台找到的地址悄悄换上（一般一样），不打扰已经往下走的用户。
            // 没找到（没网）也不退回，登录时连不上会照常报错。
            guard let result else { return }
            if self.step != .server { self.adopt(result) }
            // 顺手问好用不用邮箱登录，点“登录”时不用等。
            _ = try? await self.support(of: result, app)
        }
    }

    /// 注册时用户名变了：停下来 0.5 秒就在后台查一次有没有被占。
    /// 没连上之类的先不说，点“继续”时会再查一次、照常报错。
    func usernameTextChanged(using app: AppModel) {
        nameTask?.cancel()
        nameCheck = .idle
        guard step == .username, isNamingAccount, !isWorking, let server,
              let parsed = MatrixUserID.signInName(fromInput: usernameText), parsed.server == nil else { return }
        let text = usernameText
        nameCheck = .checking
        nameTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            var problem: MatrixAccountError?
            var isAvailable = false
            do {
                try await app.matrix.checkUsernameAvailable(parsed.localpart, on: server)
                isAvailable = true
            } catch {
                problem = error as? MatrixAccountError
            }
            guard !Task.isCancelled, let self else { return }
            guard self.usernameText == text, self.server == server,
                  self.step == .username, self.isNamingAccount, !self.isWorking else {
                // 查的时候退回去了：别一直停在“正在查”。
                self.nameCheck = .idle
                return
            }
            self.nameCheck = isAvailable ? .available(name: parsed.localpart, server: server) : .idle
            switch problem {
            case .usernameTaken, .usernameReserved, .invalidUsername: self.error = problem?.message
            default: break
            }
        }
    }

    /// 回去改做完的某一步。
    func edit(_ target: Step) {
        guard !isWorking, target != step, target == .server || isDone(target) else { return }
        error = nil
        if target == .server {
            stepBeforeServer = step
        } else if mode == .reset {
            mode = modeBeforeReset
        }
        step = target
        movedBack = true
    }

    /// 顶栏返回上一级：有上一步就退一步；在自建服务器页还没选好就退回默认服务器，已选好则保留原服务器退回。
    func goBack() {
        guard !isWorking else { return }
        switch step {
        case .mode:
            break
        case .server:
            guard let server, server != Self.defaultServerURL else { return useBeamServer() }
            serverTask?.cancel()
            serverText = server.scheme == "http" ? server.absoluteString : Self.display(server)
            serverCheck = .found(server)
            error = nil
            step = stepBeforeServer
            movedBack = true
        case .newPassword:
            edit(.password)
        default:
            // 核对过的验证码不用再填，退到邮箱。
            let before = flow.prefix(position(step)).filter { $0 != .code }
            edit(before.last ?? .mode)
        }
    }

    /// 不用 Beam 的服务器，自己填一个：进服务器一步，框里先空着。
    func useOwnServer() {
        guard step == .mode, !isWorking else { return }
        usesOwnServer = true
        mode = nil
        if serverText == Self.defaultServer { serverText = "" }
        error = nil
        stepBeforeServer = .mode
        step = .server
        movedBack = false
    }

    /// 改回 Beam 的服务器：收起服务器一步，回到首屏（在首屏也能直接重置回默认服务器）。
    func useBeamServer() {
        guard step == .server || step == .mode, !isWorking else { return }
        serverTask?.cancel()
        usesOwnServer = false
        serverText = Self.defaultServer
        if let url = Self.defaultServerURL {
            serverCheck = .found(url)
            adopt(url)
        }
        error = nil
        if step == .server {
            step = .mode
            movedBack = true
        }
    }

    /// 邀请码是别的服务器上的：回到服务器一步，域名替他填好（界面看到地址变了会去找），邀请码留着。
    func useInviteServer() {
        guard step == .invite, !isWorking, let inviteServer else { return }
        // 别的服务器不认这次的苹果登录，到那边照常注册。
        if mode == .apple { mode = .register }
        usesOwnServer = true
        serverText = inviteServer
        self.inviteServer = nil
        error = nil
        stepBeforeServer = step
        step = .server
    }

    /// “登录或注册”：先问邮箱，注册过没有由服务器说。
    func continueWithEmail(with app: AppModel) async {
        guard step == .mode, !isWorking else { return }
        await begin(.signIn, byEmail: true, app)
    }

    /// 登录、注册分开的服务器：选一个。先问服务器用不用邮箱、要不要邀请码，才知道走哪几步。
    func choose(_ mode: Mode, with app: AppModel) async {
        guard step == .mode, !isWorking else { return }
        await begin(mode, byEmail: false, app)
    }

    private func begin(_ mode: Mode, byEmail: Bool, _ app: AppModel) async {
        guard let server else { return edit(.server) }
        error = nil
        await working {
            let support = try await self.support(of: server, app)
            let decides = byEmail && support.signsIn && support.sendsCodes
            // 没有验证码服务的服务器不能这样问（可能一问就建了号）：要不要邀请码到注册时才知道。
            var policy: RegistrationPolicy?
            if mode == .register, !decides, support.sendsCodes { policy = try await app.matrix.registrationPolicy(on: server) }
            signsInByEmail = support.signsIn
            assignsID = support.usernames
            verifiesEmail = policy?.requiresEmail ?? false
            inviteFollows = policy?.requiresInvite ?? false
            isFixing = false
            // 换了服务器，注册过没有要重新问。
            start(decides ? .signIn : mode, decidesByEmail: decides)
        } onError: { self.fail($0) }
    }

    private func start(_ mode: Mode, decidesByEmail: Bool = false) {
        self.mode = mode
        self.decidesByEmail = decidesByEmail
        advance(to: flow[position(.mode) + 1])
    }

    private func support(of server: URL, _ app: AppModel) async throws -> EmailSupport {
        if let known = supports[server] { return known }
        let found = try await app.matrix.emailSupport(on: server)
        supports[server] = found
        return found
    }

    /// 首屏的“通过 Apple 继续”：关联过账号就直接登录；没有就看看是不是已经注册过，免得一个人两个账号。
    func continueWithApple(with app: AppModel) async {
        guard step == .mode, !usesOwnServer, !isWorking else { return }
        error = nil
        if appleIdentity == nil {
            await working {
                let identity = try await app.confirmWithApple()
                if identity.userID != nil {
                    try await app.signInWithApple(identity)
                    confirmations += 1
                } else {
                    if let server { assignsID = try await support(of: server, app).usernames }
                    appleIdentity = identity
                }
            } onError: { self.fail($0) }
        }
        guard let identity = appleIdentity else { return }
        if identity.emailTaken, let email = identity.email {
            emailText = email
            password = ""
            start(.appleLink)
        } else if identity.hidesEmail {
            asksAppleAccount = true
        } else {
            await createWithApple(app)
        }
    }

    /// 没有 Beam 账号：用苹果建一个。苹果给了姓名、账户 ID 又是随机的，就没什么要问的，当场注册。
    func createWithApple(_ app: AppModel) async {
        guard appleIdentity != nil, step == .mode, !isWorking else { return }
        if let name = app.appleName { nameText = name }
        asksName = app.appleName == nil
        inviteFollows = false
        if assignsID, !asksName {
            error = nil
            mode = .apple
            decidesByEmail = false
            return await registerWithApple(app, invite: nil)
        }
        start(.apple)
    }

    /// 已经有 Beam 账号：填邮箱和登录密码关联上。
    func linkWithApple() {
        guard appleIdentity != nil, step == .mode, !isWorking else { return }
        password = ""
        start(.appleLink)
    }

    // MARK: 提交

    /// 键盘回车或底部按钮。
    func submit(with app: AppModel) async {
        guard !isWorking else { return }
        switch step {
        case .server: await submitServer(app)
        case .mode: break
        case .name: await submitName(app)
        case .username: await submitUsername(app)
        case .password: await submitPassword(app)
        case .newPassword: await submitNewPassword(app)
        case .email: await submitEmail(app)
        case .code: await submitCode(app)
        case .invite: await submitInvite(app)
        }
    }

    private func submitServer(_ app: AppModel) async {
        guard HomeserverAddress.normalize(serverText) != nil else {
            return reject(serverText.isEmpty ? String(localized: "先填服务器地址") : String(localized: "地址不对，填服务器的域名，例如 beam.awe0.com"))
        }
        if case .found(let url) = serverCheck {
            adopt(url)
            return await leaveServer(app)
        }
        serverTask?.cancel()
        let text = serverText
        var found = false
        await working {
            let url = try await app.matrix.discoverHomeserver(text)
            guard serverText == text else { return }
            serverCheck = .found(url)
            adopt(url)
            found = true
        } onError: { error in
            if self.serverText == text { self.serverCheck = .failed }
            self.fail(error)
        }
        if found { await leaveServer(app) }
    }

    /// 填到一半回来换服务器的，按新服务器的要求重新开始；从首屏来的回首屏。
    private func leaveServer(_ app: AppModel) async {
        guard let mode, stepBeforeServer != .mode else {
            // 先问好它用不用邮箱，回到首屏时按钮就是对的；没问到（断网）就分两个按钮，点的时候再问。
            if let server { await working { _ = try await support(of: server, app) } onError: { _ in } }
            return advance(to: .mode)
        }
        await begin(mode == .register ? .register : .signIn, byEmail: decidesByEmail, app)
    }

    /// 换了一台服务器：上一台的密码和邀请码不带过去（用户名留着，多半是同一个）。
    private func adopt(_ url: URL) {
        if let server, server != url {
            password = ""
            newPassword = ""
            forgetCode()
            inviteFollows = false
            // 邀请码本来就是这台新服务器的（`useInviteServer`）才留着。和填的域名比，不和 `url` 比：
            // `.well-known` 可能指到另一个域名（example.org → matrix.example.org）。
            let host = HomeserverAddress.normalize(serverText)?.host()
            if parsedInvite?.host != host || parsedInvite?.token != inviteCode { inviteCode = "" }
        }
        server = url
    }

    private func submitName(_ app: AppModel) async {
        guard assignsID else { return advance(to: .username) }
        guard Self.usableName(nameText) != nil else { return reject(String(localized: "先填姓名，别人靠它认出你")) }
        // 先不带邀请码注册，要的才进下一步。
        if mode == .apple { return await registerWithApple(app, invite: nil) }
        await register(app, token: nil)
    }

    private func submitUsername(_ app: AppModel) async {
        guard let parsed = MatrixUserID.signInName(fromInput: usernameText) else {
            return reject(usernameText.isEmpty ? String(localized: "先填用户名") : MatrixAccountError.invalidUsername.message)
        }
        let name = parsed.localpart
        // 填了别的服务器上的完整 ID（@alice:example.org）：换到那台服务器，服务器那一行亮出来，
        // 看得到登到了哪儿。原来只取用户名，密码就发给了默认的 Beam 服务器（#118）。
        if let idServer = parsed.server,
           HomeserverAddress.normalize(idServer) != HomeserverAddress.normalize(serverText) {
            guard mode == .signIn else { return reject(String(localized: "只填用户名，不用带服务器")) }
            var switched = false
            await working {
                let url = try await app.matrix.discoverHomeserver(idServer)
                usesOwnServer = true
                serverText = idServer
                serverCheck = .found(url)
                adopt(url)
                switched = true
            } onError: { error in
                if let failure = error as? MatrixAccountError, failure == .cannotConnect || failure == .notMatrixServer {
                    self.reject(String(localized: "找不到 \(idServer) 上的 Matrix 服务器，核对一下账号"))
                } else {
                    self.fail(error)
                }
            }
            guard switched else { return }
        }
        guard let server else { return edit(.server) }
        // 后台那次查重不用等了：已经查过没被占就直接过，没查完就在这里查。
        nameTask?.cancel()
        if nameCheck == .checking { nameCheck = .idle }
        if mode == .register, nameCheck != .available(name: name, server: server) {
            // 注册前先查一下有没有被占，被占了当场说。
            var isFree = false
            await working {
                try await app.matrix.checkUsernameAvailable(name, on: server)
                isFree = true
            } onError: { self.fail($0) }
            guard isFree else { return }
        }
        localpart = name
        switch mode {
        case .apple: await registerWithApple(app, invite: nil)
        // 先不带邀请码注册：不要邀请码的服务器直接注册好；要的才进下一步。
        case .register: await register(app, token: nil)
        default: advance(to: .password)
        }
    }

    private func submitPassword(_ app: AppModel) async {
        guard !password.isEmpty else { return reject(String(localized: "先填密码")) }
        guard let server else { return edit(.server) }
        switch mode {
        case .register:
            guard password.count >= Self.minPasswordLength else { return reject(String(localized: "密码至少 8 位")) }
            if isFixing { return await register(app, token: nil) }
            advance(to: .name)
        case .appleLink:
            await linkApple(app)
        default:
            guard let account else { return edit(signsInByEmail ? .email : .username) }
            await working {
                try await app.signIn(SignInRequest(homeserver: server, account: account, password: password))
                confirmations += 1
            } onError: { self.fail($0) }
        }
    }

    private var account: SignInRequest.Account? {
        signsInByEmail ? EmailCode.email(from: emailText).map { .email($0) } : localpart.map { .username($0) }
    }

    private func linkApple(_ app: AppModel) async {
        guard let email = EmailCode.email(from: emailText), let identity = appleIdentity else { return edit(.mode) }
        await working {
            do {
                try await app.signInByLinkingApple(identity, email: email, password: password)
            } catch MatrixAccountError.appleExpired {
                // 填得太久，服务器那边过期了：再用苹果确认一次，接着关联。
                let renewed = try await app.confirmWithApple()
                appleIdentity = renewed
                try await app.signInByLinkingApple(renewed, email: email, password: password)
            }
            appleIdentity = nil
            confirmations += 1
        } onError: { self.fail($0) }
    }

    // MARK: 忘了密码

    /// 登录的密码一步能不能自己重置：服务器会发验证码、账号用邮箱登录。
    var canResetPassword: Bool {
        guard step == .password, mode == .appleLink || (mode == .signIn && signsInByEmail), let server else { return false }
        return supports[server].map { $0.sendsCodes && $0.signsIn } ?? false
    }

    func forgotPassword(with app: AppModel) async {
        guard canResetPassword, !isWorking, let email = EmailCode.email(from: emailText) else { return }
        if emailCode.isSent(to: email, for: .resetPassword) {
            // 验证过的直接设新密码；刚发过的不再发一封。
            let next: Step? = emailCode.proof != nil ? .newPassword : emailCode.wait(at: .now) > 0 ? .code : nil
            if let next {
                startReset()
                return advance(to: next)
            }
        }
        await sendCode(to: email, for: .resetPassword, app)
    }

    private func startReset() {
        if let mode, mode != .reset { modeBeforeReset = mode }
        mode = .reset
    }

    private func submitNewPassword(_ app: AppModel) async {
        guard newPassword.count >= Self.minPasswordLength else { return reject(String(localized: "新密码至少 8 位")) }
        guard let server, let proof = emailCode.proof else { return edit(.password) }
        var isReset = false
        await working {
            try await app.matrix.resetPassword(newPassword, proof: proof, signOutOtherDevices: signsOutOtherDevices, on: server)
            isReset = true
        } onError: { error in
            if error as? MatrixAccountError == .registrationExpired {
                self.forgetCode()
                self.mode = self.modeBeforeReset
                self.step = .password
                return self.reject(String(localized: "邮箱验证过期了，再点一次“忘了密码”"))
            }
            self.fail(error)
        }
        guard isReset else { return }
        // 已经改好了：后面登录没成（断网）就停在密码一步，新密码替他填着，再点一次登录就行。
        password = newPassword
        newPassword = ""
        forgetCode()
        mode = modeBeforeReset
        step = .password
        await submitPassword(app)
    }

    // MARK: 邮箱和验证码

    private func submitEmail(_ app: AppModel) async {
        guard let email = EmailCode.email(from: emailText) else {
            return reject(emailText.isEmpty ? String(localized: "先填邮箱") : MatrixAccountError.invalidEmail.message)
        }
        guard decidesByEmail || mode == .register else { return advance(to: .password) }
        if emailCode.isSent(to: email, for: .register) {
            if decidesByEmail { decide(.register) }
            // 没换邮箱：验证过的直接往下走；刚发过的不再发一封。
            if emailCode.proof != nil { return await emailVerified(app) }
            if emailCode.wait(at: .now) > 0 { return advance(to: .code) }
        }
        await sendCode(to: email, for: .register, app)
    }

    /// 服务器说了这个邮箱注册过没有。换了一头，上一头填的密码不带过去。
    private func decide(_ mode: Mode) {
        guard self.mode != mode else { return }
        self.mode = mode
        password = ""
        isFixing = false
        if mode == .register { verifiesEmail = true }
    }

    /// 验证码那一步的“重新发送”。
    func resendCode(with app: AppModel) async {
        guard step == .code, !isWorking, let sent = emailCode.sent, emailCode.wait(at: .now) == 0 else { return }
        await sendCode(to: sent.email, for: sent.purpose, app)
    }

    private func sendCode(to email: String, for purpose: EmailCodePurpose, _ app: AppModel) async {
        guard let server else { return edit(.server) }
        await working {
            try await emailCode.send(to: email, for: purpose, on: server, with: app)
            codeText = ""
            triedCode = nil
            registrationSession = nil
            if purpose == .resetPassword {
                startReset()
            } else if decidesByEmail {
                decide(.register)
                // 要不要邀请码只是提前说一声，没问到就到时候再说。
                inviteFollows = (try? await app.matrix.registrationPolicy(on: server))?.requiresInvite ?? false
            }
            advance(to: .code)
        } onError: { error in
            // 注册过的：服务器不发信，直接输密码。
            if purpose == .register, self.decidesByEmail, error as? MatrixAccountError == .emailTaken {
                self.decide(.signIn)
                return self.advance(to: .password)
            }
            self.fail(error)
        }
    }

    private func submitCode(_ app: AppModel) async {
        guard codeText.count == EmailCode.length else { return reject(String(localized: "验证码是 6 位数字")) }
        guard let server, emailCode.sent != nil else { return goBack() }
        // 核对过了、注册那一下没成（断网）：直接接着往下走。
        if emailCode.proof == nil {
            triedCode = codeText
            await working {
                try await emailCode.verify(codeText, on: server, with: app)
            } onError: { error in
                // 码没说错（断网、限流）就还能原样再交一次。
                switch error as? MatrixAccountError {
                case .wrongEmailCode, .emailCodeExpired: break
                default: self.triedCode = nil
                }
                self.fail(error)
            }
        }
        guard emailCode.proof != nil else { return }
        await emailVerified(app)
    }

    private func emailVerified(_ app: AppModel) async {
        if mode == .reset { return advance(to: .newPassword) }
        if isFixing { return await register(app, token: nil) }
        advance(to: .password)
    }

    private func forgetCode() {
        emailCode.forget()
        codeText = ""
        triedCode = nil
        registrationSession = nil
    }

    // MARK: 注册

    private func submitInvite(_ app: AppModel) async {
        let code = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return reject(String(localized: "先填邀请码")) }
        if mode == .apple { return await registerWithApple(app, invite: code) }
        await register(app, token: code)
    }

    private func register(_ app: AppModel, token: String?) async {
        guard let server, assignsID || localpart != nil else { return edit(.server) }
        await working {
            try await withAccountID { id in
                do {
                    try await app.register(RegisterRequest(
                        homeserver: server, localpart: id, password: password, registrationToken: token,
                        email: emailCode.proof, session: registrationSession), name: trimmedName)
                } catch MatrixAccountError.usernameTaken where assignsID && signsInByEmail {
                    // 占着的多半就是自己：上次注册成了、回应丢了。
                    guard let email = emailCode.sent?.email, try await app.finishLostRegistration(
                        email: email, password: password, on: server, name: trimmedName) else { throw MatrixAccountError.usernameTaken }
                }
            }
            confirmations += 1
        } onError: { self.registrationFailed($0) }
    }

    /// 拿这次的 Matrix ID 去注册。随机的撞上了别人的就换一个再来，最多三次；自己起的撞上了由他自己换。
    private func withAccountID(_ register: @MainActor (String) async throws -> Void) async throws {
        guard assignsID else { return try await register(localpart ?? "") }
        for attempt in 1...3 {
            let id = assignedID ?? Username.randomAccountID()
            assignedID = id
            do {
                try await register(id)
                assignedID = nil
                return
            } catch MatrixAccountError.usernameTaken {
                assignedID = nil
                if attempt == 3 { throw MatrixAccountError.usernameTaken }
            }
        }
    }

    private func registerWithApple(_ app: AppModel, invite: String?) async {
        guard assignsID || localpart != nil, appleIdentity != nil else { return edit(.mode) }
        await working {
            try await withAccountID { id in
                guard let identity = appleIdentity else { return }
                do {
                    try await app.registerWithApple(identity, username: id, invite: invite, name: trimmedName)
                } catch MatrixAccountError.appleExpired {
                    // 填得太久，服务器那边过期了：再用苹果确认一次，接着注册。
                    let renewed = try await app.confirmWithApple()
                    appleIdentity = renewed
                    try await app.registerWithApple(renewed, username: id, invite: invite, name: trimmedName)
                }
            }
            appleIdentity = nil
            confirmations += 1
        } onError: { self.registrationFailed($0) }
    }

    private func registrationFailed(_ error: any Error) {
        // 还要邮箱或邀请码：进那一步（不算出错）。
        if let paused = error as? RegistrationPaused {
            switch paused.need {
            case .email(let inviteFollows):
                // 开头问的时候还不要邮箱（管理员刚打开）。
                self.verifiesEmail = true
                self.inviteFollows = inviteFollows
                self.isFixing = true
                return self.advance(to: .email)
            case .invite:
                if self.mode == .register { self.registrationSession = paused.session }
                return self.advance(to: .invite)
            }
        }
        // 用户名、密码的问题退回那一步说，邀请码不对就留在这一步。
        self.nameCheck = .idle
        switch error as? MatrixAccountError {
        case .usernameTaken, .invalidUsername, .usernameReserved, .appleEmailTaken, .appleNoEmail:
            // 不自己起名字的没有这一步：留在原地说。
            if !self.assignsID { self.step = .username }
        case .weakPassword:
            self.isFixing = true
            self.step = .password
        case .registrationExpired:
            self.forgetCode()
            self.isFixing = true
            self.step = .email
        default: break
        }
        self.fail(error)
    }

    private func working(_ body: () async throws -> Void, onError: (any Error) -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await body()
        } catch is CancellationError {
        } catch {
            onError(error)
        }
    }

    private func advance(to next: Step) {
        error = nil
        inviteServer = nil
        confirmations += 1
        step = next
    }

    private func fail(_ error: any Error) {
        reject((error as? MatrixAccountError)?.message ?? (error as? AppleSignInError)?.errorDescription ?? String(localized: "没成功，稍后再试"))
    }

    private func reject(_ message: String) {
        error = message
        rejections += 1
    }
}
