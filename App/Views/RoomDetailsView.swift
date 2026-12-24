import BeamCore
import SwiftUI

/// 推进聊天详情用的路径值（会话页顶上点头像或名字）。
struct RoomDetailsRoute: Hashable {
    let id: String
}

/// 聊天详情（会话页点顶上的头像或名字推进来，照 Luma，用户 2026-12-18“完全复刻”）：浅灰底，顶上大头像和名字，
/// 下面一张张白卡片：照片和文件、成员、加密与验证、静音、置顶、拉黑 / 举报、删除。往上滚过名字，导航栏正中才出名字。
/// 拉黑或退出后直接回到聊天列表（会话页也不留）。
struct RoomDetailsView: View {
    let roomID: String

    @Environment(AppModel.self) private var app
    @Environment(\.leftRoom) private var leftRoom
    @Environment(\.openChat) private var openChat
    @State private var details: RoomDetails?
    @State private var loadError: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var isWorking = false
    @State private var isConfirmingLeave = false
    @State private var isConfirmingBlock = false
    /// 点开主页的那个成员；在主页里点了“拉黑”的先记着，等主页收起。
    @State private var shownMember: RoomDetails.Member?
    @State private var memberToBlock: RoomDetails.Member?
    #if os(macOS)
    /// 成员主页里点了“开始聊天”，等它收起来再去。
    @State private var chatToOpen: ChatRoute?
    #endif
    /// 群聊成员里点了“拉黑”的那个人，等确认。
    @State private var blockingMember: RoomDetails.Member?
    @State private var isChoosingReportReason = false
    @State private var copied = 0
    @State private var isInviting = false
    @State private var noticeTitle = String(localized: "已举报")
    @State private var isRenaming = false
    @State private var newName = ""
    /// 改了还没等到服务器回话的群名：先显示它。`details` 里只放服务器确认过的，没改成就露出原来那个。
    @State private var pendingName: String?
    /// 最后排上的那次改名，后面的等它发完再发。
    @State private var renaming: Task<Void, Never>?
    @State private var renameCount = 0
    @State private var verifyingPeer: RoomDetails.Member?
    /// 名字滚出去了：导航栏正中显示名字（照 Luma）。
    @State private var showsTitle = false

    private var summary: RoomSummary? { app.rooms.first { $0.id == roomID } }
    private var name: String { pendingName ?? details?.name ?? summary?.name ?? "" }

    var body: some View {
        ScrollView {
            // 卡片之间空 20、左右 20（照 Luma 实测）。
            VStack(spacing: 20) {
                header
                // 已经知道的先画出来（照片和文件、静音、置顶），成员和加密状态读到了再填；
                // 安全状态不拿旧的充数，读到之前只放灰块。
                mediaCard
                if let details {
                    if !details.isDirect { members(details) }
                    encryption(details)
                } else if let loadError {
                    VStack(spacing: 12) {
                        Text(loadError)
                            .foregroundStyle(Color.beamDanger)
                        Button("重试") {
                            self.loadError = nil
                            Task { await load() }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    MeGroup {
                        SkeletonRows(count: 2, iconSize: 28)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                    }
                }
                toggles
                if let details { actions(details) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
            .readingWidth(ReadingWidth.page)
        }
        .background(Color.beamBackground)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            // 名字（头像 80 + 上下间距）滚过导航栏下沿。
            geometry.contentOffset.y + geometry.contentInsets.top > 120
        } action: { _, scrolled in
            showsTitle = scrolled
        }
        .navigationTitle(name.isEmpty ? String(localized: "聊天详情") : name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // `.principal` 压过系统标题：顶上已经大大地写了名字，滚走了再在导航栏里出（硬规则 15 的例外）。
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(name)
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(showsTitle ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: showsTitle)
                    .accessibilityHidden(!showsTitle)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        #endif
        // 二级页面隐藏底栏，跟着转场淡入淡出（硬规则 8）。
        .hidesTabBarWithTransition()
        .disabled(isWorking)
        // 群聊右上角“+”邀请成员（硬规则 17：“添加”放导航栏右上角，不占整行）。私聊不能加人。
        .toolbar {
            if let details, !details.isDirect {
                ToolbarItem(placement: .primaryAction) {
                    Button("邀请成员", systemImage: "person.badge.plus") { isInviting = true }
                        .accessibilityIdentifier("room-invite")
                }
            }
        }
        .alert("修改群名", isPresented: $isRenaming) {
            TextField("群名", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") { if let details { rename(details) } }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("群里的人都会看到新名字。")
        }
        .sheet(isPresented: $isInviting) {
            InviteMembersSheet(roomID: roomID, existing: Set(details?.members.map(\.id) ?? [])) {
                noticeTitle = String(localized: "已邀请")
                notice = String(localized: "邀请发出去了，对方接受后就会出现在成员里。")
            }
        }
        .sheet(item: $verifyingPeer, onDismiss: { Task { await load() } }) { peer in
            VerifyPeerSheet(userID: peer.id, name: peer.name)
        }
        .task { await load() }
        .topNotice(noticeTitle, message: Binding(get: { error == nil ? notice : nil }, set: { if $0 == nil { notice = nil } }), tone: .success)
        .topNotice(String(localized: "没成功"), message: $error)
    }

    // MARK: 顶上

    /// 大头像（80pt）、名字（22pt 粗体；能改群名的带“›”，点了改名）、下面一行小字（私聊是对方的账户 ID，点了拷贝；
    /// 群是人数）。照 Luma，不放卡片。
    private var header: some View {
        VStack(spacing: 4) {
            RoomAvatar(name: name, url: summary?.avatarURL, size: 80, colorSeed: roomID)
                .padding(.bottom, 8)
            if let details, details.canRename {
                Button {
                    newName = name
                    isRenaming = true
                } label: {
                    HStack(spacing: 4) {
                        nameText
                        Image(systemName: "chevron.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("修改群名")
                .accessibilityIdentifier("room-rename")
            } else {
                nameText
            }
            if let details {
                if let other = details.otherUser {
                    // 姓名谁都能改、能重名，账户 ID 只有一个人有：点一下拷贝。只在对方主页（这里和 `PersonSheet`）上写。
                    Button {
                        Clipboard.copy(app.accountIDs.address(other.id))
                        copied += 1
                    } label: {
                        Text(copied > 0 ? String(localized: "已拷贝") : app.handle(other.id))
                            .font(.subheadline)
                            .foregroundStyle(copied > 0 ? StatusTone.success.color : .beamSecondary)
                            .multilineTextAlignment(.center)
                            .verticalHitPadding(12)
                    }
                    .buttonStyle(.plain)
                    .copiedFeedback($copied)
                    .accessibilityLabel(app.handle(other.id))
                    .accessibilityHint("拷贝账户 ID")
                } else {
                    Text("\(details.members.count) 位成员")
                        .font(.subheadline)
                        .foregroundStyle(.beamSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private var nameText: some View {
        Text(name)
            .font(.system(size: 22, weight: .bold))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: 卡片

    /// 这个聊天里收发过的照片、视频、文件，按日期排（#39 文件页轻量版）。
    private var mediaCard: some View {
        MeGroup {
            NavigationLink {
                MediaBrowserView(roomID: roomID)
                    .navigationTitle("照片和文件")
                    // 详情页已经藏了底栏，推进来的这页也要藏，不然底栏跟着冒出来。
                    .hidesTabBarWithTransition()
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            } label: {
                MeRow { SettingsRowLabel(String(localized: "照片和文件"), systemImage: "photo.on.rectangle") } trailing: { MeChevron() }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("room-media")
        }
    }

    /// 静音、置顶：点了马上变，没成再变回去（`AppModel.changeRoom`）。
    @ViewBuilder private var toggles: some View {
        if let summary {
            MeGroup {
                toggleRow(String(localized: "静音"), systemImage: "bell.slash",
                          isOn: summary.isMuted) { muted in
                    run { $0.isMuted = muted } send: { try await $0.setMuted(roomID: roomID, muted) }
                }
            }
            MeGroup {
                toggleRow(String(localized: "置顶"), systemImage: "pin",
                          isOn: summary.isPinned) { pinned in
                    run { $0.isPinned = pinned } send: { try await $0.setPinned(roomID: roomID, pinned) }
                }
            }
        }
    }

    @ViewBuilder private func actions(_ details: RoomDetails) -> some View {
        MeGroup {
            if let other = details.otherUser {
                Button { isConfirmingBlock = true } label: {
                    MeRow { SettingsRowLabel(String(localized: "拉黑 \(other.name)"), systemImage: "nosign") } trailing: { EmptyView() }
                }
                .buttonStyle(MeRowButtonStyle())
                .accessibilityIdentifier("room-block")
                .confirmationDialog("拉黑 \(other.name)？", isPresented: $isConfirmingBlock, titleVisibility: .visible) {
                    Button("拉黑并删除聊天", role: .destructive) { block(other.id) }
                } message: {
                    Text("对方的消息和邀请都不会再收到，这个聊天也会删掉。以后可以在“我 → 隐私和安全 → 已屏蔽的用户”里取消。")
                }
                MeDivider()
            }
            Button { isChoosingReportReason = true } label: {
                MeRow { dangerLabel(String(localized: "举报"), systemImage: "flag") } trailing: { EmptyView() }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("room-report")
            .confirmationDialog("举报的原因", isPresented: $isChoosingReportReason, titleVisibility: .visible) {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.title) { report(details, reason: reason) }
                }
            } message: {
                Text("举报会发给服务器管理员。要举报某一条消息，在消息上长按。")
            }
        }

        MeGroup {
            Button { isConfirmingLeave = true } label: {
                MeRow {
                    dangerLabel(details.isDirect ? String(localized: "删除聊天") : String(localized: "退出群聊"),
                                systemImage: details.isDirect ? "trash" : "rectangle.portrait.and.arrow.right")
                } trailing: { EmptyView() }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("room-leave")
            .confirmationDialog(details.isDirect ? String(localized: "删除这个聊天？") : String(localized: "退出这个群聊？"),
                                isPresented: $isConfirmingLeave, titleVisibility: .visible) {
                Button(details.isDirect ? String(localized: "删除") : String(localized: "退出"), role: .destructive) { leave() }
            } message: {
                Text("聊天记录会从你的设备上删掉，对方那边还在。")
            }
        }
    }

    /// 群成员：卡片顶上一行小字“成员（n）”（照 Luma 卡片里的“关于”），每人一行头像、名字。
    /// 点别人那一行进他的主页：看账户 ID、开始聊天、拉黑（审核要求聊天里能拉黑，群聊没有私聊那样的详情页）。
    private func members(_ details: RoomDetails) -> some View {
        MeGroup {
            cardCaption(String(localized: "成员（\(details.members.count)）"))
            ForEach(details.members) { member in
                MeDivider(inset: member.id == details.members.first?.id ? 20 : 64)
                if member.id == app.session?.userID.description {
                    memberRow(member, isMe: true)
                } else {
                    Button { shownMember = member } label: { memberRow(member, isMe: false) }
                        .buttonStyle(MeRowButtonStyle())
                        .accessibilityHint("看对方主页")
                        .confirmationDialog(
                            String(localized: "拉黑 \(member.name)？"),
                            isPresented: Binding(
                                get: { blockingMember?.id == member.id }, set: { if !$0 { blockingMember = nil } }),
                            titleVisibility: .visible
                        ) {
                            Button("拉黑", role: .destructive) { blockInGroup(member) }
                        } message: {
                            Text("对方的消息和邀请都不会再收到，这个群聊还留着。以后可以在“我 → 隐私和安全 → 已屏蔽的用户”里取消。")
                        }
                }
            }
        }
        .sheet(item: $shownMember, onDismiss: {
            // 主页收起来了再问，不和它的收起动画抢。
            blockingMember = memberToBlock
            memberToBlock = nil
            #if os(macOS)
            if let chatToOpen { openChat(chatToOpen) }
            chatToOpen = nil
            #endif
        }) { member in
            if let user = MatrixUserID(member.id) {
                PersonSheet(address: .account(user), knownName: member.name, onBlock: { memberToBlock = member }) { route in
                    #if os(macOS)
                    // Mac 上换聊天会把这一页换掉：等主页收完再换，不在收到一半时拆掉它挂着的地方。
                    chatToOpen = route
                    #else
                    openChat(route)
                    #endif
                }
            }
        }
    }

    private func memberRow(_ member: RoomDetails.Member, isMe: Bool) -> some View {
        MeRow {
            HStack(spacing: 12) {
                Avatar(name: member.name, size: 32, colorSeed: member.id)
                Text(member.name).lineLimit(1)
            }
        } trailing: {
            if !isMe { MeChevron() }
        }
        .accessibilityElement(children: .combine)
    }

    /// 加密：一行加密状态（绿 / 红），私聊再一行“对方身份”（没验证、身份变了点了去验证）；下面一句小字说明。
    private func encryption(_ details: RoomDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MeGroup {
                MeRow {
                    SettingsRowLabel(details.isEncrypted ? String(localized: "端到端加密") : String(localized: "没有加密"),
                                     systemImage: details.isEncrypted ? "lock" : "lock.open",
                                     color: details.isEncrypted ? StatusTone.success.color : Color.beamDanger)
                } trailing: { EmptyView() }
                .accessibilityElement(children: .combine)
                if details.isEncrypted, let other = details.otherUser {
                    MeDivider()
                    let status: (String, StatusTone) = switch details.peerVerification {
                    case .verified: (String(localized: "已验证"), .success)
                    case .violation: (String(localized: "身份已变化"), .danger)
                    case .unverified: (String(localized: "未验证"), .neutral)
                    }
                    let row = MeRow { SettingsRowLabel(String(localized: "对方身份"), systemImage: "checkmark.shield") } trailing: {
                        Text(status.0)
                            .foregroundStyle(status.1.color)
                        if details.peerVerification != .verified { MeChevron() }
                    }
                    if details.peerVerification == .verified {
                        row.accessibilityElement(children: .combine)
                    } else {
                        Button { verifyingPeer = other } label: { row }
                            .buttonStyle(MeRowButtonStyle())
                            .accessibilityHint(details.peerVerification == .violation ? "重新验证对方身份" : "验证对方身份")
                            .accessibilityIdentifier("room-verify-peer")
                    }
                }
            }
            Group {
                if !details.isEncrypted {
                    Text("服务器能看到这里的内容。")
                } else if let other = details.otherUser {
                    Text(details.peerVerification == .verified
                         ? String(localized: "消息和文件只有你们能看到。你们已核对过表情，以后对方的加密身份要是变了会立刻提醒你。")
                         : String(localized: "消息和文件只有你们能看到。当面或语音比对一次 7 个表情，就能确认对面是 \(other.name) 本人。"))
                } else {
                    Text("消息和文件只有这个聊天里的人能看到，服务器也看不到。")
                }
            }
            .font(.footnote)
            .foregroundStyle(.beamSecondary)
            .padding(.horizontal, 20)
        }
    }

    private func toggleRow(_ title: String, systemImage: String, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        MeRow { SettingsRowLabel(title, systemImage: systemImage) } trailing: {
            Toggle(title, isOn: Binding(get: { isOn }, set: set))
                .labelsHidden()
        }
    }

    /// 卡片顶上的一行小字（照 Luma 卡片里的“关于”）。
    private func cardCaption(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.beamSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    /// 红色的一行（举报、删除）：图标和字都用 `beamDanger`。
    private func dangerLabel(_ title: String, systemImage: String) -> some View {
        SettingsRowLabel(title, systemImage: systemImage, color: .beamDanger)
            .foregroundStyle(Color.beamDanger)
    }

    /// 静音、置顶：失败了开关退回去，说一句。
    private func run(
        _ change: @escaping (inout RoomSummary) -> Void, send: @escaping @MainActor (any ChatService) async throws -> Void
    ) {
        Task {
            do {
                try await app.changeRoom(roomID, change, send: send)
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func load() async {
        guard let chat = app.chat else { return }
        do {
            details = try await chat.roomDetails(roomID: roomID)
            if let other = details?.otherUser { await app.accountIDs.load([other.id]) }
        } catch {
            loadError = error.userMessage
        }
    }

    private func rename(_ details: RoomDetails) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chat = app.chat, !name.isEmpty, name != self.name else { return }
        // 名字先换上，不冻住整页等服务器。连着改几次就按先后一个个发。
        pendingName = name
        renameCount += 1
        let turn = renameCount
        let previous = renaming
        renaming = Task {
            await previous?.value
            var failure: String?
            do {
                try await chat.renameRoom(roomID: details.id, to: name)
                self.details?.name = name
            } catch {
                failure = error.userMessage
            }
            // 等的时候又改了一次：还显示更新的那个，成没成由它来说。
            guard turn == renameCount else { return }
            pendingName = nil
            if let failure {
                self.error = failure
            } else {
                noticeTitle = String(localized: "已改名")
                notice = String(localized: "群里的人会看到新名字“\(name)”。")
            }
        }
    }

    private func report(_ details: RoomDetails, reason: ReportReason) {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                if let other = details.otherUser {
                    try await chat.report(userID: other.id, reason: reason.rawValue)
                } else {
                    try await chat.report(roomID: details.id, reason: reason.rawValue)
                }
                noticeTitle = String(localized: "已举报")
                notice = String(localized: "服务器管理员会看到。需要的话也可以拉黑对方。")
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func block(_ userID: String) {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.block(userID: userID)
                // 拉黑成了、退出没成：不当全部成功（#118），留在这里说清楚，可以再点一次。
                do {
                    try await chat.leave(roomID: roomID)
                } catch {
                    self.error = String(localized: "已拉黑对方，但没能删掉这个聊天：\(error.userMessage)")
                    return
                }
                leftRoom(roomID)
            } catch {
                self.error = error.userMessage
            }
        }
    }

    /// 拉黑群里的一个人：不退群，提示一下。
    private func blockInGroup(_ member: RoomDetails.Member) {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.block(userID: member.id)
                noticeTitle = String(localized: "已拉黑")
                notice = String(localized: "\(member.name) 的消息和邀请都不会再收到了。")
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func leave() {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.leave(roomID: roomID)
                leftRoom(roomID)
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
