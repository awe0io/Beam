import BeamCore
import Foundation
import Observation

/// 分步登录 / 注册：一次只问一项，过了校验才进下一步，做完的项收成顶部的小条，点了能回去改（硬规则 18）。
///
/// （登录 / 注册）→ 用户名 → 密码 →（注册时，服务器要才有）邮箱 → 验证码 → 邀请码，默认用 Beam 的服务器 beam.awe0.com，不提服务器。
/// 选“用自己的服务器”才多一步填域名：输入停下来就在后台找服务器（`.well-known` + versions），
/// 找到了出绿勾并填满光束导轨，回车即过；做完也收进顶部小条。
@MainActor
@Observable
final class SignInModel {
    static let defaultServer = "beam.awe0.com"
    /// 默认服务器找到后的地址（`discoverHomeserver` 去掉末尾斜杠后就是这个），一开始就当作做完的第一步。
    static let defaultServerURL = URL(string: "https://beam.awe0.com")

    enum Mode: Equatable {
        case signIn, register
        /// 用苹果注册：不设密码、不收验证码，起个用户名就行（服务器要邀请码的话再填一项）。
        case apple
    }

    enum Step: Int, CaseIterable, Comparable, Identifiable {
        case server, mode, username, password, email, code, invite

        var id: Int { rawValue }

        static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }

        /// 读屏念气泡、输入框占位用的名字。
        var label: String {
            switch self {
            case .server: String(localized: "服务器")
            case .mode: String(localized: "方式")
            case .username: String(localized: "用户名")
            case .password: String(localized: "密码")
            case .email: String(localized: "邮箱")
            case .code: String(localized: "验证码")
            case .invite: String(localized: "邀请码")
            }
        }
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

    /// 首屏就是“登录还是注册”，默认用 Beam 的服务器（#39）；自己搭的从“用自己的服务器”进服务器一步。
    var step: Step = .mode {
        didSet { if step != oldValue { movedBack = step < oldValue } }
    }
    /// 最近一次换步骤是往回（点做完的气泡改、服务器说用户名被占又退回去）：问题直接显示，不打点。
    private(set) var movedBack = false
    var serverText = SignInModel.defaultServer
    var usernameText = ""
    var password = ""
    var emailText = ""
    var codeText = ""
    var inviteCode = ""

    private(set) var mode: Mode?
    /// 正在起新的用户名（用密码或用苹果注册），不是登录。
    var isNamingAccount: Bool { mode == .register || mode == .apple }
    /// 服务器核对过、还没账号的苹果身份：退回首页再点一次不用重新确认。
    @ObservationIgnored private var appleIdentity: AppleIdentity?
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

    /// 验证码发到了哪个邮箱、什么时候能重发（存时刻不存秒数：切去邮件 App 再回来也准）。
    private(set) var sentTo: String?
    private(set) var resendAt: Date?
    /// 服务器说邮箱后面还要邀请码：邮箱那一步先说一声。
    private(set) var inviteFollows = false
    private struct Verification {
        var clientSecret = UUID().uuidString
        var attempt = 0
        var sid: String?
    }
    @ObservationIgnored private var verification: Verification?
    /// 核对过的邮箱。改用户名、密码不影响；换邮箱、换服务器才作废。
    @ObservationIgnored private var emailProof: EmailProof?
    /// 服务器记着“邮箱做完了”的注册会话，邀请码要接着它填。
    @ObservationIgnored private var registrationSession: String?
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
        case .email: String(localized: "你的邮箱")
        case .code: String(localized: "输入验证码")
        case .invite: String(localized: "填邀请码")
        }
    }

    func hint(for step: Step) -> String {
        switch step {
        case .server: String(localized: "填你自己搭的 Matrix 服务器的域名")
        case .mode: Self.modeHint
        case .username: isNamingAccount ? String(localized: "小写字母、数字和 . _ = - / +，注册后不能改") : String(localized: "不用带 @ 和服务器，例如 lin")
        case .password: mode == .register ? String(localized: "至少 8 位，只发给你的服务器") : String(localized: "密码只发给你的服务器")
        case .email: inviteFollows ? String(localized: "用来收验证码，别的用户看不到；后面还要填邀请码") : String(localized: "用来收验证码，别的用户看不到")
        case .code: String(localized: "已发到 \(sentTo ?? "")，10 分钟内有效；没收到就看看垃圾邮件")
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
        case .password: mode == .signIn ? String(localized: "登录") : String(localized: "注册")
        case .username where mode == .apple: String(localized: "注册")
        case .invite: String(localized: "注册")
        case .code where !inviteFollows: String(localized: "注册")
        default: String(localized: "继续")
        }
    }

    /// 这一步交出去就是登录 / 注册（键盘的回车键写“前往”，不是“下一步”）。
    var submitsForm: Bool {
        switch step {
        case .password, .invite, .code: true
        case .username: mode == .apple
        default: false
        }
    }

    /// 当前这一步的输入现在就合格（输入框旁的勾）。服务器一步要真的找到了才算。
    var currentInputIsValid: Bool {
        switch step {
        case .server: serverCheck.isFound
        case .mode: false
        case .username: MatrixUserID.signInName(fromInput: usernameText) != nil
        case .password: mode == .register ? password.count >= 8 : !password.isEmpty
        case .email: Self.email(from: emailText) != nil
        case .code: codeText.count == Self.codeLength
        case .invite: !inviteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// 输入框旁的绿勾：真的核对过才打（找到了服务器、查过用户名没被占、新密码够长）。
    /// 登录时的用户名和密码、邮箱、验证码、邀请码要交给服务器才知道对不对，不提前打勾。
    var isInputVerified: Bool {
        switch step {
        case .server: serverCheck.isFound
        case .username: isNamingAccount && isNameAvailable
        case .password: mode == .register && password.count >= 8
        case .mode, .email, .code, .invite: false
        }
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
        if currentInputIsValid { return 1 }
        switch step {
        case .server:
            let trimmed = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return 0 }
            if serverCheck == .checking { return 0.72 }
            if serverCheck == .failed { return 0.35 }
            return min(0.55, Double(trimmed.count) * 0.04)
        case .mode:
            return 0
        case .username:
            let trimmed = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? 0 : 0.3
        case .password:
            if password.isEmpty { return 0 }
            return mode == .register ? min(1, Double(password.count) / 8) : 1
        case .email:
            return emailText.isEmpty ? 0 : 0.3
        case .code:
            return min(1, Double(codeText.count) / Double(Self.codeLength))
        case .invite:
            return 0
        }
    }

    /// 已选的自建服务器域名（首屏提示和回退恢复用）。
    var activeCustomServerDisplay: String? {
        guard usesOwnServer, let server else { return nil }
        return Self.display(server)
    }

    /// 已经做完、收在顶部的步骤和它们的值。登录还是注册不占一条：标题和按钮已经写着，返回键能退回去换。
    var completed: [CompletedStep] {
        var items: [CompletedStep] = []
        if usesOwnServer, step > .server, let server {
            items.append(CompletedStep(step: .server, value: Self.display(server)))
        }
        if step > .username, let localpart {
            items.append(CompletedStep(step: .username, value: localpart))
        }
        // 小条多了会挤成省略号：过了邮箱就不留密码那条（返回键能一步步退回去改）。
        if step > .email, let sentTo {
            items.append(CompletedStep(step: .email, value: sentTo))
        } else if step > .password, mode != .apple {
            items.append(CompletedStep(step: .password, value: String(localized: "已填好")))
        }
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

    nonisolated static let codeLength = 6

    /// 只挡明显写错的（没有 @、域名没有点、带空格），别的交给服务器：太严会误伤 a+b@ 这类真邮箱。
    nonisolated static func email(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !text.contains(where: \.isWhitespace),
              parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return nil }
        return text
    }

    /// 验证码框：只留数字；粘了整段邮件就挑出里面的 6 位码。返回 true：刚凑满 6 位、这个码还没试过，可以直接交。
    func codeTextChanged() -> Bool {
        let digits = Self.code(from: codeText)
        if digits != codeText { codeText = digits }
        guard step == .code, !isWorking, digits.count == Self.codeLength, digits != triedCode else { return false }
        return true
    }

    nonisolated static func code(from input: String) -> String {
        let isDigit = { (c: Character) in c.isASCII && c.isNumber }
        if let whole = input.split(whereSeparator: { !isDigit($0) }).first(where: { $0.count == codeLength }) { return String(whole) }
        return String(input.filter(isDigit).prefix(codeLength))
    }

    /// 还要等几秒才能重发。
    func resendWait(at now: Date) -> Int {
        resendAt.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } ?? 0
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
            if self.step > .server, let result { self.adopt(result) }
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
        guard target < step, !isWorking else { return }
        error = nil
        step = target
    }

    /// 顶栏返回上一级：有上一步就退一步；在自建服务器页还没选好就退回默认服务器，已选好则保留原服务器退回。
    func goBack() {
        guard !isWorking else { return }
        switch step {
        case .invite:
            edit(mode == .apple ? .username : emailProof == nil ? .password : .email)
        case .code:
            edit(.email)
        case .email:
            edit(.password)
        case .password:
            edit(.username)
        case .username:
            edit(.mode)
        case .server:
            if let server, server != Self.defaultServerURL {
                serverTask?.cancel()
                serverText = server.scheme == "http" ? server.absoluteString : Self.display(server)
                serverCheck = .found(server)
                error = nil
                step = mode == nil ? .mode : .username
                movedBack = true
            } else {
                useBeamServer()
            }
        case .mode:
            break
        }
    }

    /// 不用 Beam 的服务器，自己填一个：进服务器一步，框里先空着。
    func useOwnServer() {
        guard step == .mode, !isWorking else { return }
        usesOwnServer = true
        // 别的服务器不认苹果登录：回首屏重新选登录还是注册，不能拿苹果的身份注册到 Beam 的服务器上去。
        if mode == .apple { mode = nil }
        if serverText == Self.defaultServer { serverText = "" }
        error = nil
        step = .server
        movedBack = false
    }

    /// 改回 Beam 的服务器：收起服务器一步，回到刚才那一步（在首屏也能直接重置回默认服务器）。
    func useBeamServer() {
        guard (step == .server || step == .mode), !isWorking else { return }
        serverTask?.cancel()
        usesOwnServer = false
        serverText = Self.defaultServer
        if let url = Self.defaultServerURL {
            serverCheck = .found(url)
            adopt(url)
        }
        error = nil
        if step == .server {
            step = mode == nil ? .mode : .username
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
        step = .server
    }

    /// 选登录还是注册。
    func choose(_ mode: Mode) {
        guard step == .mode, !isWorking else { return }
        self.mode = mode
        advance(to: .username)
    }

    /// 首屏的“通过 Apple 继续”：关联过账号就直接登录，没有就去起用户名。
    func continueWithApple(with app: AppModel) async {
        guard step == .mode, !usesOwnServer, !isWorking else { return }
        if appleIdentity != nil { return choose(.apple) }
        error = nil
        await working {
            let identity = try await app.confirmWithApple()
            guard identity.userID != nil else {
                appleIdentity = identity
                mode = .apple
                return advance(to: .username)
            }
            try await app.signInWithApple(identity)
            confirmations += 1
        } onError: { self.fail($0) }
    }

    // MARK: 提交

    /// 键盘回车或底部按钮。
    func submit(with app: AppModel) async {
        guard !isWorking else { return }
        switch step {
        case .server: await submitServer(app)
        case .mode: break
        case .username: await submitUsername(app)
        case .password: await submitPassword(app)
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
            return advance(to: mode == nil ? .mode : .username)
        }
        serverTask?.cancel()
        let text = serverText
        await working {
            let url = try await app.matrix.discoverHomeserver(text)
            guard serverText == text else { return }
            serverCheck = .found(url)
            adopt(url)
            advance(to: mode == nil ? .mode : .username)
        } onError: { error in
            if self.serverText == text { self.serverCheck = .failed }
            self.fail(error)
        }
    }

    /// 换了一台服务器：上一台的密码和邀请码不带过去（用户名留着，多半是同一个）。
    private func adopt(_ url: URL) {
        if let server, server != url {
            password = ""
            forgetEmailProof()
            sentTo = nil
            resendAt = nil
            verification = nil
            inviteFollows = false
            // 邀请码本来就是这台新服务器的（`useInviteServer`）才留着。和填的域名比，不和 `url` 比：
            // `.well-known` 可能指到另一个域名（example.org → matrix.example.org）。
            let host = HomeserverAddress.normalize(serverText)?.host()
            if parsedInvite?.host != host || parsedInvite?.token != inviteCode { inviteCode = "" }
        }
        server = url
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
            guard mode != .apple else { return reject(String(localized: "用 Apple 注册只填用户名，不用带服务器")) }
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
        if mode == .apple {
            localpart = name
            return await registerWithApple(app, invite: nil)
        }
        if mode == .register, nameCheck != .available(name: name, server: server) {
            // 注册前先查一下有没有被占，被占了当场说，不等到最后一步。
            await working {
                try await app.matrix.checkUsernameAvailable(name, on: server)
                localpart = name
                advance(to: .password)
            } onError: { self.fail($0) }
        } else {
            localpart = name
            advance(to: .password)
        }
    }

    private func submitPassword(_ app: AppModel) async {
        guard !password.isEmpty else { return reject(String(localized: "先填密码")) }
        if mode == .register {
            guard password.count >= 8 else { return reject(String(localized: "密码至少 8 位")) }
            // 先不带邀请码注册：开放注册的服务器（自建的常这样）直接注册好；要邀请码的才进下一步。
            return await register(app, token: nil)
        }
        guard let server, let localpart else { return edit(.server) }
        await working {
            try await app.signIn(SignInRequest(homeserver: server, localpart: localpart, password: password))
            confirmations += 1
        } onError: { self.fail($0) }
    }

    private func submitEmail(_ app: AppModel) async {
        guard let email = Self.email(from: emailText) else {
            return reject(emailText.isEmpty ? String(localized: "先填邮箱") : MatrixAccountError.invalidEmail.message)
        }
        if email == sentTo {
            // 没换邮箱：验证过的直接往下走；刚发过的不再发一封。
            if emailProof != nil { return await register(app, token: nil) }
            if resendWait(at: .now) > 0 { return advance(to: .code) }
        }
        await sendCode(to: email, app)
    }

    /// 验证码那一步的“重新发送”。
    func resendCode(with app: AppModel) async {
        guard step == .code, !isWorking, let sentTo, resendWait(at: .now) == 0 else { return }
        await sendCode(to: sentTo, app)
    }

    private func sendCode(to email: String, _ app: AppModel) async {
        guard let server else { return edit(.server) }
        // 换了邮箱、或者上一次已经核对过，就从头来，发成了才换掉原来的：没发成还能退回原来的邮箱接着填码。
        // 同一个邮箱重发，次数加一服务器才会再发；没发成也算一次，服务器那边已经记下了。
        let resending = email == sentTo && emailProof == nil && verification != nil
        var next = (resending ? verification : nil) ?? Verification()
        next.attempt += 1
        if resending { verification = next }
        let started = next
        await working {
            var sent = started
            sent.sid = try await app.matrix.sendEmailCode(
                to: email, clientSecret: started.clientSecret, attempt: started.attempt, on: server)
            forgetEmailProof()
            verification = sent
            sentTo = email
            resendAt = Date.now.addingTimeInterval(60)
            codeText = ""
            triedCode = nil
            advance(to: .code)
        } onError: { self.fail($0) }
    }

    private func submitCode(_ app: AppModel) async {
        guard codeText.count == Self.codeLength else { return reject(String(localized: "验证码是 6 位数字")) }
        guard let server, let verification, let sid = verification.sid else { return edit(.email) }
        // 核对过了、注册那一下没成（断网）：直接接着注册。
        if emailProof == nil {
            let proof = EmailProof(sid: sid, clientSecret: verification.clientSecret)
            triedCode = codeText
            await working {
                try await app.matrix.verifyEmailCode(codeText, proof: proof, on: server)
                emailProof = proof
            } onError: { error in
                // 码没说错（断网、限流）就还能原样再交一次。
                switch error as? MatrixAccountError {
                case .wrongEmailCode: break
                case .emailCodeExpired: self.resendAt = nil
                default: self.triedCode = nil
                }
                self.fail(error)
            }
        }
        guard emailProof != nil else { return }
        await register(app, token: nil)
    }

    private func forgetEmailProof() {
        emailProof = nil
        registrationSession = nil
    }

    private func submitInvite(_ app: AppModel) async {
        let code = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return reject(String(localized: "先填邀请码")) }
        if mode == .apple { return await registerWithApple(app, invite: code) }
        await register(app, token: code)
    }

    private func register(_ app: AppModel, token: String?) async {
        guard let server, let localpart else { return edit(.server) }
        await working {
            try await app.register(RegisterRequest(
                homeserver: server, localpart: localpart, password: password, registrationToken: token,
                email: emailProof, session: registrationSession))
            confirmations += 1
        } onError: { self.registrationFailed($0) }
    }

    private func registerWithApple(_ app: AppModel, invite: String?) async {
        guard let localpart, let identity = appleIdentity else { return edit(.mode) }
        await working {
            do {
                try await app.registerWithApple(identity, username: localpart, invite: invite)
            } catch MatrixAccountError.appleExpired {
                // 填得太久，服务器那边过期了：再用苹果确认一次，接着注册。
                let renewed = try await app.confirmWithApple()
                appleIdentity = renewed
                try await app.registerWithApple(renewed, username: localpart, invite: invite)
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
                self.inviteFollows = inviteFollows
                return self.advance(to: .email)
            case .invite:
                if self.mode == .register { self.registrationSession = paused.session }
                return self.advance(to: .invite)
            }
        }
        // 用户名、密码的问题退回那一步说，邀请码不对就留在这一步。
        self.nameCheck = .idle
        switch error as? MatrixAccountError {
        case .usernameTaken, .invalidUsername, .usernameReserved, .appleEmailTaken, .appleNoEmail: self.step = .username
        case .weakPassword: self.step = .password
        case .registrationExpired:
            self.forgetEmailProof()
            self.verification = nil
            self.resendAt = nil
            self.sentTo = nil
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
