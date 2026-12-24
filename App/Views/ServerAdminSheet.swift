import BeamCore
import SwiftUI

/// 服务器管理房间输入栏左边的“管理”按钮弹出的底部面板（像 Telegram 机器人的菜单，用户 2026-12-16 要的：
/// 手打 `!admin token issue ...` 太麻烦）。
///
/// 邀请码直接调管理接口，结果只显示在这台设备上，不进管理房间：房间不加密、历史一直留着，
/// `token list` 的回复会把配置文件里的固定码也明文留进去（Codex 审查）。
struct ServerAdminSheet: View {
    /// 办成一件事往管理房间记一行（处置记录，见 `AdminRecord`）。
    let record: @MainActor (AdminRecord) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var tokens: [RegistrationToken]?
    /// 现在注册要什么；没读到时是 nil，不显示开关。
    @State private var policy: RegistrationPolicy?
    /// 正在开或关邀请码：开关先显示要变成的样子，没成再弹回来。
    @State private var switchingTo: Bool?
    @State private var isConfirmingOff = false
    @State private var issuing: InviteKind?
    @State private var revoking: Set<String> = []
    /// 刚发出的那个：列表里排第一、标“刚发的”。
    @State private var justIssued: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var loadFailed = false
    /// 发码、收回各加一：读列表期间有过改动，读回来的是改动前的样子，作废重读（Codex 审查）。
    @State private var mutations = 0

    /// 不是 App 默认的服务器时，分享的话里写明服务器。
    private var serverForShare: String? {
        guard let server = app.session?.userID.server, server != SignInModel.defaultServer else { return nil }
        return server
    }

    var body: some View {
        NavigationStack {
            BeamForm {
                if policy != nil { inviteSwitchSection }
                // 关着时发一个码就等于又打开了，所以整组收起来。
                if invitesOn {
                    issueSection
                    tokensSection
                }
                ResetPasswordSection(onError: { error = $0 }, onCopied: { notice = $0 }, record: record)
            }
            .formStyle(.grouped)
            .navigationTitle("服务器管理")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                #endif
            }
        }
        .task { await load() }
        .sensoryFeedback(.success, trigger: justIssued)
        .sensoryFeedback(.success, trigger: policy?.requiresInvite) { old, new in old != nil && new != nil }
        .topNotice(String(localized: "没办成"), message: $error)
        .topNotice(String(localized: "已拷贝"), message: $notice, tone: .success)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 440, minHeight: 460)
        #endif
    }

    // MARK: 注册要不要邀请码

    private var invitesOn: Bool { switchingTo ?? policy?.requiresInvite ?? true }

    private var inviteSwitchSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { invitesOn },
                set: { on in
                    if on { setInviteRequired(true) } else { isConfirmingOff = true }
                }
            )) {
                HStack {
                    Text("注册要邀请码")
                    Spacer(minLength: 8)
                    if switchingTo != nil { WaitingDots().foregroundStyle(.beamSecondary) }
                }
            }
            .disabled(switchingTo != nil || issuing != nil || (invitesOn && policy?.requiresEmail == false))
            .accessibilityIdentifier("admin-invite-required")
            .confirmationDialog("关掉邀请码？", isPresented: $isConfirmingOff, titleVisibility: .visible) {
                Button("关掉并收回邀请码", role: .destructive) { setInviteRequired(false) }
            } message: {
                Text("关掉后，有邮箱就能注册。发出去还没用的邀请码会全部作废，再打开也不会恢复。")
            }
        } footer: {
            if policy?.requiresEmail == false {
                Text("这台服务器注册不验证邮箱，邀请码不能关。")
            } else if invitesOn {
                Text("注册要先验证邮箱，再填邀请码。")
            } else {
                Text("现在验证了邮箱就能注册，不用邀请码。")
            }
        }
    }

    private func setInviteRequired(_ required: Bool) {
        guard switchingTo == nil else { return }
        withAnimation { switchingTo = required }
        Task {
            do {
                let result = try await app.setInviteRequired(required)
                mutations += 1
                withAnimation {
                    policy = result
                    switchingTo = nil
                }
                if result.requiresInvite == required {
                    record(.inviteRequired(required))
                } else {
                    // 同时有别的管理员在发码：以服务器为准。
                    error = String(localized: "没关掉：服务器上又有了新的邀请码，再试一次")
                }
                justIssued = nil
            } catch {
                mutations += 1
                withAnimation { switchingTo = nil }
                self.error = error.userMessage
            }
            await load()
        }
    }

    // MARK: 发邀请码

    private var issueSection: some View {
        Section {
            ForEach(InviteKind.allCases) { kind in
                Button {
                    issue(kind)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(of: kind)).foregroundStyle(.primary)
                            Text(detail(of: kind)).font(.footnote).foregroundStyle(.beamSecondary)
                        }
                        Spacer(minLength: 8)
                        if issuing == kind { WaitingDots().foregroundStyle(.beamSecondary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(issuing != nil)
                .accessibilityIdentifier("admin-issue-\(kind.rawValue)")
            }
        } header: {
            Text("发邀请码")
        } footer: {
            Text("发出来的邀请码会自动拷贝好，直接粘贴给对方，也可以在下面分享。")
        }
    }

    private func title(of kind: InviteKind) -> String {
        switch kind {
        case .single: String(localized: "给一个人")
        case .group: String(localized: "给一群人")
        }
    }

    private func detail(of kind: InviteKind) -> String {
        kind.usesAllowed == 1
            ? String(localized: "只能用一次，\(kind.validDays) 天内有效")
            : String(localized: "最多 \(kind.usesAllowed) 个人用，\(kind.validDays) 天内有效")
    }

    // MARK: 还能用的邀请码

    /// Beam 发的码都带次数和期限：不限次数也不过期的（含配置文件里的固定码，接口里分不出来）不列。
    private var activeTokens: [RegistrationToken] {
        let now = Date.now
        let active = (tokens ?? []).filter { !$0.isUnlimited && $0.status(now: now) == .active }
        // 刚发的排第一，其余按到期时间，快到期的在前。
        return active.sorted { lhs, rhs in
            if lhs.token == justIssued { return true }
            if rhs.token == justIssued { return false }
            return (lhs.expiry ?? .distantFuture) < (rhs.expiry ?? .distantFuture)
        }
    }

    private var unlimitedCount: Int {
        (tokens ?? []).filter { $0.isUnlimited && !$0.isKeeper }.count
    }

    @ViewBuilder private var tokensSection: some View {
        Section {
            if tokens == nil {
                if loadFailed {
                    RetryNote(message: String(localized: "没读到邀请码")) { Task { await load() } }
                } else {
                    SkeletonRows(count: 2)
                        .padding(.vertical, 6)
                }
            } else if activeTokens.isEmpty {
                Text("没有还能用的邀请码")
                    .foregroundStyle(.beamSecondary)
            } else {
                ForEach(activeTokens) { token in
                    TokenRow(token: token, server: serverForShare, isNew: token.token == justIssued, isRevoking: revoking.contains(token.token),
                             copy: { copy(token) }, revoke: { revoke(token) })
                }
            }
        } header: {
            Text("还能用的邀请码")
        } footer: {
            Text(tokensFooter)
        }
    }

    private var tokensFooter: String {
        #if os(iOS)
        var text = String(localized: "左滑收回，收回后马上不能再用。用完和过期的不显示。")
        #else
        var text = String(localized: "右键收回，收回后马上不能再用。用完和过期的不显示。")
        #endif
        if unlimitedCount > 0 {
            text += String(localized: "另有 \(unlimitedCount) 个不限次数、不过期的（含服务器配置里的固定码），这里不显示。")
        }
        return text
    }

    // MARK: 动作

    private func load() async {
        loadFailed = false
        do {
            let started = mutations
            let fresh = try await app.registrationTokens()
            let current = try? await app.registrationPolicy()
            guard mutations == started else { return await load() }
            tokens = fresh
            if let current { policy = current }
        } catch {
            if tokens == nil { loadFailed = true }
            self.error = error.userMessage
        }
    }

    private func issue(_ kind: InviteKind) {
        guard issuing == nil else { return }
        issuing = kind
        Task {
            defer { issuing = nil }
            do {
                // 要验证邮箱的服务器可以关邀请码，开着就得有常驻码顶着，不然这个码用完就等于关了。
                if policy?.requiresEmail == true, tokens?.contains(where: \.isKeeper) != true {
                    policy = try await app.setInviteRequired(true)
                }
                let token = try await app.issueRegistrationToken(kind)
                mutations += 1
                record(.issuedInvite(kind))
                tokens = (tokens ?? []).filter { $0.token != token.token } + [token]
                justIssued = token.token
                Clipboard.copySecret(InviteShareText.text(for: token, server: serverForShare), lifetime: .seconds(600))
                notice = String(localized: "邀请码 \(token.token) 和说明已经拷贝好，10 分钟内粘贴给对方。")
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func copy(_ token: RegistrationToken) {
        Clipboard.copySecret(InviteShareText.text(for: token, server: serverForShare), lifetime: .seconds(600))
        notice = String(localized: "邀请码 \(token.token) 和说明已经拷贝好，10 分钟内有效。")
    }

    /// 收回不用确认（规范：撤销代替确认；收错了再发一个就是）。
    private func revoke(_ token: RegistrationToken) {
        guard !revoking.contains(token.token) else { return }
        revoking.insert(token.token)
        Task {
            defer { revoking.remove(token.token) }
            do {
                try await app.revokeRegistrationToken(token.token)
                mutations += 1
                record(.revokedInvite)
                tokens?.removeAll { $0.token == token.token }
                if justIssued == token.token { justIssued = nil }
            } catch {
                self.error = error.userMessage
            }
        }
    }
}

/// 一个邀请码：码（等宽）、用了几次、到什么时候；行尾分享，左滑收回，长按拷贝 / 分享 / 收回。
private struct TokenRow: View {
    let token: RegistrationToken
    /// 不是默认服务器时写进分享的话里。
    let server: String?
    let isNew: Bool
    let isRevoking: Bool
    let copy: () -> Void
    let revoke: () -> Void

    private var shareText: String { InviteShareText.text(for: token, server: server) }

    private var usage: String {
        var parts: [String] = []
        if let uses = token.usesAllowed { parts.append(String(localized: "用了 \(token.completed)/\(uses) 次")) }
        if let expiry = token.expiry { parts.append(String(localized: "\(InviteShareText.deadline(expiry))前有效")) }
        if isNew { parts.insert(String(localized: "刚发的"), at: 0) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(token.token)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Text(usage)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(isNew ? Color.accentColor : .beamSecondary)
            }
            Spacer(minLength: 8)
            if isRevoking {
                WaitingDots()
                    .foregroundStyle(.beamSecondary)
                    .frame(height: 44)
            } else {
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("分享邀请码 \(token.token)")
            }
        }
        .swipeActions(edge: .trailing) {
            Button("收回", role: .destructive, action: revoke)
        }
        .contextMenu {
            Button("拷贝", systemImage: "doc.on.doc", action: copy)
            ShareLink(item: shareText) { Label("分享", systemImage: "square.and.arrow.up") }
            Button("收回", systemImage: "xmark.circle", role: .destructive, action: revoke)
        }
    }
}

/// “帮人重置密码”：还没有自助找回，忘了密码只能找管理员（登录页就是这么说的）。
/// 新密码在本机随机生成、直接调管理接口设上，只显示在这台设备上，不经过不加密的管理房间
/// （`!admin users reset-password` 会把新密码明文留在房间历史里）。
private struct ResetPasswordSection: View {
    let onError: (String) -> Void
    let onCopied: (String) -> Void
    let record: @MainActor (AdminRecord) -> Void

    @Environment(AppModel.self) private var app
    @State private var username = ""
    @State private var isWorking = false
    /// 核对过、等选怎么重置的那个人。
    @State private var confirming: Target?
    /// 重置好了：谁、新密码（只在这里显示这一次）。
    @State private var result: (name: String, password: String)?

    private struct Target: Equatable {
        var userID: String
        var name: String
    }

    var body: some View {
        Section {
            if let result {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(result.name) 的新密码")
                            .font(.footnote)
                            .foregroundStyle(.beamSecondary)
                        Text(result.password)
                            .font(.title3.monospaced())
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 8)
                    Button {
                        Clipboard.copySecret(TemporaryPassword.shareText(result.password), lifetime: .seconds(600))
                        onCopied(String(localized: "新密码和说明已经拷贝好，10 分钟内转交给他。"))
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("拷贝新密码")
                    ShareLink(item: TemporaryPassword.shareText(result.password)) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("分享新密码")
                }
            }
            TextField("忘了密码的人的账户 ID", text: $username)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                #endif
                .autocorrectionDisabled()
                .disabled(isWorking)
                .onSubmit(check)
                .onChange(of: username) { if result != nil { result = nil } }
                .accessibilityIdentifier("admin-reset-username")
            Button(action: check) {
                HStack {
                    Text("重置密码")
                    Spacer()
                    if isWorking { WaitingDots().foregroundStyle(.beamSecondary) }
                }
                .contentShape(Rectangle())
            }
            .disabled(isWorking || username.trimmingCharacters(in: .whitespaces).isEmpty)
            .confirmationDialog(
                String(localized: "重置 \(confirming?.name ?? "") 的密码？"), isPresented: Binding(
                    get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                titleVisibility: .visible, presenting: confirming
            ) { target in
                Button("重置，已登录的设备不动") { reset(target, logoutDevices: false) }
                Button("重置，并让他所有设备退出", role: .destructive) { reset(target, logoutDevices: true) }
            } message: { target in
                Text("\(target.userID) 的旧密码马上失效。怀疑账号被别人用了，就让所有设备退出；退出后没开通行密钥的话，以前的加密消息可能看不到。")
            }
        } header: {
            Text("帮人重置密码")
        } footer: {
            Text("生成一个新密码，只显示在这台设备上，不经过管理房间。转交给他，让他登录后在“我 → 登录密码”换掉。")
        }
    }

    /// 先问服务器有没有这个人、能不能重置，再让选怎么重置。
    private func check() {
        guard !isWorking, let me = app.session?.userID else { return }
        guard let address = MatrixUserID.contact(fromInput: username, defaultServer: me.server) else {
            return onError(String(localized: "账户 ID 不对，里面只有小写字母、数字和下划线"))
        }
        guard address.server == me.server else { return onError(String(localized: "只能重置这台服务器上的账号")) }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let user = try await app.accountIDs.find(address)
                guard user != me else { return onError(String(localized: "自己的密码在“我 → 登录密码”里改")) }
                guard let status = try await app.adminUserStatus(user.description) else {
                    return onError(MatrixAccountError.userNotFound.message)
                }
                guard !status.deactivated else { return onError(String(localized: "这个账号已经停用了，重置不了")) }
                let name = status.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? app.handle(user.description)
                confirming = Target(userID: user.description, name: name)
            } catch {
                onError(error.userMessage)
            }
        }
    }

    private func reset(_ target: Target, logoutDevices: Bool) {
        guard !isWorking else { return }
        isWorking = true
        let password = TemporaryPassword.make()
        Task {
            defer { isWorking = false }
            do {
                try await app.resetUserPassword(target.userID, newPassword: password, logoutDevices: logoutDevices)
                result = (target.name, password)
                record(.passwordReset(target.userID, loggedOutDevices: logoutDevices))
            } catch {
                onError(error.userMessage)
            }
        }
    }
}
