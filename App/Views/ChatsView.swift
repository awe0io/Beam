import BeamCore
import SwiftUI

enum ChatRoute: Hashable {
    /// 自己所有设备共用的私人会话，手机和电脑互传在这里。
    case myDevices
    case room(id: String, name: String, isDirect: Bool)
    /// 服务器的管理房间（“我 → 服务器管理”）：tuwunel 不许它加密，只收发文字。
    case serverConsole(id: String)

    /// 草稿按这个记（`AppModel.drafts`）：会话就是它的 ID，“我的设备”打开前不知道 ID，用固定的名字。
    var draftKey: String {
        switch self {
        case .myDevices: "myDevices"
        case .room(let id, _, _), .serverConsole(let id): id
        }
    }
}

/// 聊天列表：顶部固定“我的设备”，下面是按最近活动排的聊天，右上角“+”系统菜单。
/// Mac 上就是主窗口的侧栏：最上面多“文件”“我”两行，点一行右边换成它（`MacNavigator`）。
struct ChatsView: View {
    @Environment(AppModel.self) private var app
    @State private var isCreatingGroup = false
    @State private var isAddingFriend = false
    /// 新建私聊、接受邀请后直接进去。
    @Environment(\.openChat) private var openChat
    @State private var invite: RoomSummary?
    #if os(macOS)
    @Environment(MacNavigator.self) private var navigator
    @FocusState private var isSearchFocused: Bool
    #else
    @State private var inviteError: String?
    #endif
    /// 点了“看对方主页”的那个邀请。
    @State private var inviterShown: ContactLinkTarget?
    @State private var isShowingRecovery = false
    @State private var isReconnecting = false
    /// 左滑点了“删除”、等确认的那个聊天。
    @State private var deleting: RoomSummary?
    @State private var isScanningToSignIn = false
    @State private var isVerifyingDevice = false
    /// 提前查好有没有别的设备在线，点验证提醒时直接到对的那一步，不先等。
    @State private var otherDeviceOnline: Bool?
    /// 搜索框里的字：按聊天名字筛（消息是端到端加密的，服务器搜不了内容）。
    @State private var query = ""
    /// iPhone 上点了右上角的搜索：搜索框才出来，关掉就收起（照 Luma，平时不占顶上的地方）。
    @State private var isSearchPresented = false

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 账号开了 4S，但服务器上还没存匹配的通行密钥记录（仅在支持通行密钥的设备上提醒）。
    private var missingPasskey: Bool {
        PasskeyService.isSupported && app.recovery == .enabled && (app.passkeyState == .none || app.passkeyState == .outdated)
    }

    /// “我的设备”下面有没有提醒行（验证设备、通行密钥、没连上）。
    private var hasReminder: Bool {
        app.deviceVerification == .unverified || app.unsavedRecoveryKey != nil
            || app.recovery == .disabled || app.recovery == .needsRecoveryKey || missingPasskey || app.chatProblem != nil
    }

    private var visibleRooms: [RoomSummary] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // 置顶的排在前面（“我的设备”固定在它们上面）。
        let rooms = RoomSummary.pinnedFirst(app.rooms)
        guard !text.isEmpty else { return rooms }
        // 姓名、账户 ID 都能搜（不带服务器，不然搜“beam”谁都对得上）。
        let handle = text.hasPrefix("@") ? String(text.dropFirst()) : text
        return rooms.filter { room in
            room.name.localizedStandardContains(text)
                || room.directUserID.map { app.handle($0).prefix { $0 != ":" }.localizedStandardContains(handle) } == true
        }
    }

    var body: some View {
        list
            .beamChatList()
            #if os(iOS)
            // 照 Luma：左上头像 + “聊天”，右上一颗胶囊放“＋”和搜索；搜索框点了搜索才出来（平时不占地方）。
            .rootHeader(String(localized: "聊天"))
            .modifier(PresentedSearch(isPresented: $isSearchPresented, text: $query, prompt: String(localized: "搜索聊天")))
            .onChange(of: isSearchPresented) { _, presented in if !presented { query = "" } }
            #else
            .searchable(text: $query, placement: .sidebar, prompt: String(localized: "搜索聊天"))
            .searchFocused($isSearchFocused)
            // 菜单、快捷键、邀请通知要这里做的事。
            .onChange(of: navigator.request, initial: true) { _, request in
                guard let request else { return }
                navigator.request = nil
                switch request {
                case .addFriend: isAddingFriend = true
                case .newGroup: isCreatingGroup = true
                case .search: isSearchFocused = true
                case .invite(let roomID): invite = app.rooms.first { $0.id == roomID && $0.membership == .invited }
                }
            }
            #endif
            // 列表是一页页要的（200 个一页）：搜的时候把后面的页都要来，不然没加载的聊天搜不到。
            // 每到一页再要下一页，最后一页不满就停（Codex 审查）。
            .onChange(of: isSearching) { _, searching in if searching { app.loadMoreRooms() } }
            .onChange(of: app.rooms.count) { if isSearching { app.loadMoreRooms() } }
            .toolbar {
                #if os(iOS)
                ToolbarItemGroup(placement: .topBarTrailing) {
                    newMenu
                    Button("搜索", systemImage: "magnifyingglass") { isSearchPresented = true }
                        .accessibilityIdentifier("chats-search")
                }
                #else
                ToolbarItem(placement: .primaryAction) { newMenu }
                #endif
            }
            #if os(iOS)
            .navigationDestination(for: ChatRoute.self) { route in
                ConversationView(route: route)
            }
            // 会话页点顶上的头像或名字推进聊天详情（照 Luma，不再是半屏面板）。
            .navigationDestination(for: RoomDetailsRoute.self) { route in
                RoomDetailsView(roomID: route.id)
            }
            #endif
            .sheet(isPresented: $isCreatingGroup) {
                NewGroupSheet { roomID, name in
                    openChat(.room(id: roomID, name: name, isDirect: false))
                }
            }
            .sheet(isPresented: $isVerifyingDevice) {
                VerifyDeviceSheet(otherDevice: otherDeviceOnline)
            }
            .task(id: app.deviceVerification) {
                guard app.deviceVerification == .unverified else { return }
                if let found = await app.canVerifyWithOtherDevice() { otherDeviceOnline = found }
            }
            #if os(iOS)
            .sheet(isPresented: $isScanningToSignIn) {
                ScanToSignInView { roomID, name in
                    openChat(.room(id: roomID, name: name, isDirect: true))
                }
            }
            .task(id: app.chat == nil) { await app.refreshQRLoginSupport() }
            #endif
            .sheet(isPresented: $isShowingRecovery) {
                RecoveryKeySheet(isPresented: $isShowingRecovery)
            }
            .sheet(isPresented: $isAddingFriend) {
                AddFriendSheet { roomID, name in
                    openChat(.room(id: roomID, name: name, isDirect: true))
                }
            }
            .sheet(item: $inviterShown) { target in
                PersonSheet(address: target.address, canChat: false, open: openChat)
            }
            #if os(iOS)
            .topNotice(String(localized: "没成功"), message: $inviteError)
            #endif
    }

    @ViewBuilder private var list: some View {
        #if os(macOS)
        List(selection: Binding(
            get: { navigator.selection },
            set: { navigator.pick($0, byMouse: MacNavigator.isMouseEvent) }
        )) {
            if !isSearching {
                Section {
                    ForEach([AppSection.files, .me]) { section in
                        Label(section.title, systemImage: section.systemImage)
                            .tag(section == .files ? MacNavigator.Destination.files : .me)
                    }
                }
            }
            Section("聊天") { rows }
        }
        // 键盘上下键划到想看的那个，回车就能打字。
        .onKeyPress(.return) {
            guard case .chat = navigator.selection else { return .ignored }
            navigator.focusComposer()
            return .handled
        }
        // Mac 的确认框是窗口中间的一个框，不从行上弹出来；挂在行上，那一行滚走了框也跟着没。
        .modifier(RoomConfirmations(room: nil, invite: $invite, deleting: $deleting, onAnswer: answer))
        #else
        List { rows }
        #endif
    }

    /// 点了进一个会话的行：iPhone 推进去，Mac 选中它。
    @ViewBuilder private func chatLink(_ route: ChatRoute, @ViewBuilder label: () -> some View) -> some View {
        #if os(macOS)
        label().tag(MacNavigator.Destination.chat(ChatKey(route: route)))
        #else
        NavigationLink(value: route, label: label)
        #endif
    }

    @ViewBuilder private var rows: some View {
        // 搜索时只列搜到的聊天，“我的设备”和提醒先收起来。
        if !isSearching {
            chatLink(.myDevices) {
                MyDevicesRow()
            }
            .chatListRow()
            #if os(iOS)
            .listRowSeparator(.hidden, edges: .top)
            // 下面没有别的行（空状态）时不留一道孤零零的线。
            .listRowSeparator(app.rooms.isEmpty && !hasReminder ? .hidden : .visible, edges: .bottom)
            #endif
            // 这台设备还没验证：提醒去验证（可以用另一台设备，也可以输恢复密码），和恢复密码的提醒合成一条。
            if app.deviceVerification == .unverified {
                VerifyDeviceReminder(iconSize: ChatListMetrics.avatarSize) { isVerifyingDevice = true }
                    .chatListRow()
            } else if app.unsavedRecoveryKey != nil {
                // 建好备份但还没保存通行密钥：一直提醒，点了继续保存。
                RecoveryReminder(status: app.recovery, unsaved: true, iconSize: ChatListMetrics.avatarSize) { isShowingRecovery = true }
                    .chatListRow()
            } else if app.recovery == .disabled || app.recovery == .needsRecoveryKey || missingPasskey {
                // 没开通行密钥、待恢复或缺少通行密钥时提醒一下（点了打开通行密钥页）。
                RecoveryReminder(status: app.recovery, missingPasskey: missingPasskey, iconSize: ChatListMetrics.avatarSize) { isShowingRecovery = true }
                    .chatListRow()
            }
        }
        if let problem = app.chatProblem {
            // 点一下马上重连（原来是整页下拉，用户 2026-12-18 不要下拉刷新）。重连中行尾三个点，不重复点。
            Button {
                guard !isReconnecting else { return }
                isReconnecting = true
                Task {
                    await app.reconnectNow()
                    isReconnecting = false
                }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    StatusCard(tone: .danger, title: String(localized: "没连上服务器"), detail: problem)
                    Spacer(minLength: 0)
                    if isReconnecting { WaitingDots().foregroundStyle(.beamSecondary).padding(.top, 8) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("马上重新连接")
            .chatListRow()
        }
        if app.rooms.isEmpty, !app.roomsSettled {
            // 还没载入完：不说“还没有聊天”，免得冷启动先闪一下。
            SkeletonRows(count: 6, iconSize: ChatListMetrics.avatarSize)
                .chatListRow()
                .listRowSeparator(.hidden)
        } else if app.rooms.isEmpty {
            // Mac 上右边那一大块已经在说了，侧栏里不再画一遍。
            #if os(iOS)
            EmptyState(
                title: String(localized: "还没有聊天"),
                message: String(localized: "点右上角的“+”，加个好友或建个群。"),
                art: .chats
            )
            .padding(.top, 56)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            #endif
        } else {
            if isSearching, visibleRooms.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(visibleRooms) { room in
                Group {
                    if room.membership == .invited {
                        Button {
                            invite = room
                        } label: {
                            RoomRow(room: room)
                        }
                        .buttonStyle(.plain)
                    } else {
                        chatLink(.room(id: room.id, name: room.name, isDirect: room.isDirect)) {
                            RoomRow(room: room)
                        }
                    }
                }
                #if os(iOS)
                .modifier(RoomConfirmations(room: room, invite: $invite, deleting: $deleting, onAnswer: answer))
                #endif
                .chatListRow()
                #if os(iOS)
                .listRowSeparator(isSearching && room.id == visibleRooms.first?.id ? .hidden : .visible, edges: .top)
                #endif
                .modifier(RoomSwipeActions(room: room, onDelete: { deleting = room }, onError: showError))
                // 滑到最后一个了：会话很多时要下一页。
                .onAppear { if room.id == visibleRooms.last?.id { app.loadMoreRooms() } }
            }
        }
    }

    /// iPhone 在这一页顶上说；Mac 的侧栏太窄，放到右边说。
    private func showError(_ message: String) {
        #if os(macOS)
        navigator.notice = message
        #else
        inviteError = message
        #endif
    }

    private func answer(_ room: RoomSummary, _ answer: RoomConfirmations.Answer) {
        switch answer {
        case .accept: respond(to: room, accept: true)
        case .decline: respond(to: room, accept: false)
        case .declineAndBlock(let inviter): respond(to: room, accept: false, blocking: inviter)
        case .showInviter(let inviter): inviterShown = ContactLinkTarget(address: .account(inviter))
        case .delete: delete(room)
        }
    }

    /// 右上角“＋”：添加好友、新建群聊、扫一扫（扫好友加好友、扫电脑登录码）。
    private var newMenu: some View {
        Menu {
            Button("添加好友", systemImage: "person.badge.plus") { isAddingFriend = true }
            Button("新建群聊", systemImage: "person.3") { isCreatingGroup = true }
            #if os(iOS)
            Divider()
            Button("扫一扫", systemImage: "qrcode.viewfinder") { isScanningToSignIn = true }
            #endif
        } label: {
            Label("新建", systemImage: "plus")
        }
        .accessibilityIdentifier("chats-add")
    }

    private func delete(_ room: RoomSummary) {
        guard let chat = app.chat else { return }
        Task {
            do {
                try await chat.leave(roomID: room.id)
                #if os(macOS)
                navigator.left(roomID: room.id)
                #endif
            } catch {
                showError(error.userMessage)
            }
        }
    }

    private func respond(to room: RoomSummary, accept: Bool, blocking inviter: String? = nil) {
        guard let chat = app.chat else { return }
        Task {
            do {
                if let inviter { try await chat.block(userID: inviter) }
                if accept {
                    try await chat.acceptInvite(roomID: room.id)
                    // 管理房间（被提升为管理员时邀请的）不加密，要走它自己的入口，不能当普通会话打开。
                    openChat(room.isServerConsole
                        ? .serverConsole(id: room.id)
                        : .room(id: room.id, name: room.name, isDirect: room.isDirect))
                } else {
                    try await chat.declineInvite(roomID: room.id)
                }
            } catch {
                showError(error.userMessage)
            }
        }
    }
}

/// 点邀请、滑出来点“删除”接着问的那一下。挂在那一行上：iOS 26 的确认框从挂着它的地方弹出来，看得出是对哪个聊天说的。
private struct RoomConfirmations: ViewModifier {
    enum Answer {
        case accept, decline, delete
        case declineAndBlock(String)
        case showInviter(MatrixUserID)
    }

    /// 挂在哪一行上；nil：挂在整个列表上，问的是哪个就说哪个（Mac）。
    let room: RoomSummary?
    @Binding var invite: RoomSummary?
    @Binding var deleting: RoomSummary?
    let onAnswer: (RoomSummary, Answer) -> Void

    private func name(of asked: RoomSummary?) -> String { (room ?? asked)?.name ?? "" }

    private func isAsking(_ asked: RoomSummary?) -> Bool {
        guard let asked else { return false }
        return room == nil || room?.id == asked.id
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                String(localized: "\(name(of: invite)) 邀请你聊天"),
                isPresented: Binding(get: { isAsking(invite) }, set: { if !$0 { invite = nil } }),
                titleVisibility: .visible,
                presenting: room ?? invite
            ) { room in
                Button("接受") { onAnswer(room, .accept) }
                if let inviter = room.inviterID.flatMap({ MatrixUserID($0) }) {
                    Button("看对方主页") { onAnswer(room, .showInviter(inviter)) }
                }
                Button("拒绝", role: .destructive) { onAnswer(room, .decline) }
                if let inviter = room.inviterID {
                    Button("拒绝并拉黑", role: .destructive) { onAnswer(room, .declineAndBlock(inviter)) }
                }
            } message: { _ in
                // 姓名谁都能改、能重名：拿不准就去主页看账户 ID，防冒充熟人。
                Text("不认识就拒绝。姓名可以重复，拿不准是不是本人就看主页上的账户 ID。")
            }
            .confirmationDialog(
                String(localized: "删除“\(name(of: deleting))”？"),
                isPresented: Binding(get: { isAsking(deleting) }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: room ?? deleting
            ) { room in
                Button("删除并退出", role: .destructive) { onAnswer(room, .delete) }
            } message: { room in
                Text(room.isDirect
                     ? "会退出这个聊天、从列表里删掉，这台设备上的聊天记录也不留。对方那边的聊天还在。"
                     : "会退出这个群、从列表里删掉，这台设备上的聊天记录也不留。要回来得有人重新邀请你。")
            }
    }
}

/// 聊天列表的左右滑（照 Telegram，用户 2026-12-18 定）：往右滑“已读 / 未读”“置顶”，往左滑“删除”“静音”。
/// 往右滑到底直接标已读 / 未读；往左滑到底不直接删（删了回不来），点了“删除”还要确认。邀请没有滑动操作。
/// Mac 上右键菜单里是同样的几项；触控板随手一划就到底，滑到底不直接执行。
private struct RoomSwipeActions: ViewModifier {
    let room: RoomSummary
    let onDelete: () -> Void
    let onError: (String) -> Void
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        if room.membership == .joined {
            content
                .swipeActions(edge: .leading, allowsFullSwipe: Self.allowsFullSwipe) {
                    readButton.tint(.accentColor)
                    pinButton.tint(.beamSuccess)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // 不用 `role: .destructive`：系统会当这一行马上要没了先收走，挂在行上的确认框也跟着没了。
                    deleteButton.tint(.beamDanger)
                    muteButton.tint(.gray)
                }
                #if os(macOS)
                .contextMenu {
                    readButton
                    pinButton
                    muteButton
                    Divider()
                    deleteButton
                }
                #endif
        } else {
            content
        }
    }

    #if os(iOS)
    private static let allowsFullSwipe = true
    #else
    private static let allowsFullSwipe = false
    #endif

    private var readButton: some View {
        Button {
            let read = room.hasUnread
            run {
                if read { $0.markRead(upTo: room.lastActivity) } else { $0.isMarkedUnread = true }
            } send: {
                try await $0.setRead(roomID: room.id, read, publicly: ReadReceipts.sendsPublicly)
            }
        } label: {
            room.hasUnread
                ? Label("已读", systemImage: "message")
                : Label("未读", systemImage: "message.badge")
        }
    }

    private var pinButton: some View {
        Button {
            let pinned = !room.isPinned
            run { $0.isPinned = pinned } send: { try await $0.setPinned(roomID: room.id, pinned) }
        } label: {
            room.isPinned
                ? Label("取消置顶", systemImage: "pin.slash")
                : Label("置顶", systemImage: "pin")
        }
    }

    private var muteButton: some View {
        Button {
            let muted = !room.isMuted
            run { $0.isMuted = muted } send: { try await $0.setMuted(roomID: room.id, muted) }
        } label: {
            room.isMuted
                ? Label("取消静音", systemImage: "bell")
                : Label("静音", systemImage: "bell.slash")
        }
    }

    private var deleteButton: some View {
        Button(action: onDelete) {
            Label("删除", systemImage: "trash")
        }
    }

    /// 滑完马上变，后台告诉服务器；没成就变回去、说一句。
    private func run(
        _ change: @escaping (inout RoomSummary) -> Void, send: @escaping @MainActor (any ChatService) async throws -> Void
    ) {
        Task {
            do { try await app.changeRoom(room.id, change, send: send) } catch { onError(error.userMessage) }
        }
    }
}

#if os(iOS)
/// 点了搜索按钮才挂上系统搜索框（挂上就进入搜索、弹键盘），取消后拿掉（搜索的字由页面清空）。
private struct PresentedSearch: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var text: String
    let prompt: String

    func body(content: Content) -> some View {
        if isPresented {
            content
                .searchable(text: $text, isPresented: $isPresented,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else {
            content
        }
    }
}
#endif

private enum ChatListMetrics {
    #if os(iOS)
    /// 照 Luma：头像 44、一行 68 高，摘要一行（用户 2026-12-18“完全复刻”）。
    static let avatarSize: CGFloat = 44
    static let previewLineLimit = 1
    #else
    /// 侧栏里小一号。
    static let avatarSize: CGFloat = 36
    static let previewLineLimit = 1
    #endif
}

private extension View {
    @ViewBuilder func chatListRow() -> some View {
        #if os(iOS)
        listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 16))
            .listRowBackground(Color.beamChatBackground)
            .listRowSeparatorTint(Color.beamSeparator)
        #else
        self
        #endif
    }
}

private struct MyDevicesRow: View {
    var body: some View {
        HStack(spacing: 12) {
            IconRow(
                systemImage: "laptopcomputer.and.iphone",
                title: String(localized: "我的设备"),
                subtitle: String(localized: "手机和电脑之间互传原文件"),
                iconSize: ChatListMetrics.avatarSize
            )
            #if os(iOS)
            Spacer(minLength: 8)
            Image(systemName: "pin.fill")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(45))
                .accessibilityHidden(true)
            #endif
        }
        .contentShape(Rectangle())
    }
}

/// 聊天列表的一行：头像（有图用图，没图按聊天分配颜色和首字）、名字、最后一条（群聊带发送者，最多 2 行）、时间、未读数（蓝色）。
private struct RoomRow: View {
    let room: RoomSummary
    @Environment(AppModel.self) private var app
    /// Mac 侧栏里选中的那行是强调色底：固定颜色的字、角标要换成白的才看得清。
    @Environment(\.backgroundProminence) private var prominence

    private var isOnAccent: Bool { prominence == .increased }
    private var secondary: Color { isOnAccent ? .white.opacity(0.85) : .beamSecondary }
    private var accent: Color { isOnAccent ? .white : .accentColor }
    private var badge: Color {
        if room.isMuted { return isOnAccent ? .white.opacity(0.35) : .gray }
        return accent
    }

    private var hasSecondLine: Bool {
        room.preview != nil || room.membership == .invited || app.drafts[room.id] != nil
            || room.unreadCount > 0 || room.isMarkedUnread || room.isPinned
    }

    private var senderPrefix: String? {
        guard !room.isDirect, room.membership == .joined, room.preview != nil else { return nil }
        if room.lastMessageIsOwn { return String(localized: "你") }
        guard let name = room.lastSenderName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        return name
    }

    var body: some View {
        HStack(spacing: 12) {
            RoomAvatar(name: room.name, url: room.avatarURL, size: ChatListMetrics.avatarSize, colorSeed: room.id)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(room.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    if room.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("已静音")
                    }
                    Spacer(minLength: 8)
                    if let date = room.lastActivity {
                        // 今天的写钟点、昨天的写“昨天”：过了零点要跟着变（DayClock）。
                        Text(ChatTime.listLabel(for: date, now: max(DayClock.shared.today, .now)))
                            .font(.subheadline)
                            .foregroundStyle(secondary)
                            .monospacedDigit()
                    }
                    #if os(iOS)
                    // 时间后面一个淡灰小箭头（照 Luma）。
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    #endif
                }
                // 没有摘要（消息都解不开、刚建的聊天）时不留一行空白，名字和头像居中对齐。
                if hasSecondLine {
                    HStack(alignment: .top, spacing: 8) {
                        previewText
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // 静音了的未读数是灰的（还在，但不催你）；手动标成未读的是一个没有数字的圆点。
                        if room.unreadCount > 0 {
                            Text(room.unreadCount > 99 ? "99+" : "\(room.unreadCount)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(isOnAccent && !room.isMuted ? Color.accentColor : .white)
                                .padding(.horizontal, 7)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(badge, in: Capsule())
                                .padding(.top, 1)
                                .accessibilityLabel("\(room.unreadCount) 条未读")
                        } else if room.isMarkedUnread {
                            Circle()
                                .fill(badge)
                                .frame(width: 20, height: 20)
                                .padding(.top, 1)
                                .accessibilityLabel("标为未读")
                        } else if room.isPinned {
                            // 和“我的设备”那行一样的斜图钉。
                            Image(systemName: "pin.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(45))
                                .padding(.top, 4)
                                .accessibilityLabel("已置顶")
                        }
                    }
                }
            }
            // 分隔线从文字左边缘开始，头像下方保持留白（同系统“信息”、Telegram）。
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        #if os(macOS)
        .padding(.vertical, 2)
        #endif
        .contentShape(Rectangle())
        // 旁白一行读一次：名字、时间、最后一条、未读，不要一块一块停。
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var previewText: some View {
        // 有没发出去的字：先写蓝色“草稿：”，再写草稿（像 Telegram），离开会话也看得出来。
        if room.membership == .joined, let draft = app.drafts[room.id] {
            Text("\(Text("草稿：").foregroundStyle(accent))\(draft.replacingOccurrences(of: "\n", with: " "))")
                .font(.subheadline)
                .foregroundStyle(secondary)
                .lineLimit(ChatListMetrics.previewLineLimit)
        } else if room.membership == .invited {
            Text("邀请你聊天，点一下接受")
                .font(.subheadline)
                .foregroundStyle(accent)
                .lineLimit(ChatListMetrics.previewLineLimit)
        } else if let sender = senderPrefix, let preview = room.preview {
            Text("\(Text(sender).foregroundStyle(.primary))：\(preview)")
                .font(.subheadline)
                .foregroundStyle(secondary)
                .lineLimit(ChatListMetrics.previewLineLimit)
        } else {
            Text(room.preview ?? " ")
                .font(.subheadline)
                .foregroundStyle(secondary)
                .lineLimit(ChatListMetrics.previewLineLimit)
        }
    }
}

/// 聊天里的时间写法。
enum ChatTime {
    /// 列表里：今天写“14:05”（跟系统的 12 / 24 小时制，和会话里一样），昨天写“昨天”，更早写“12月9日”，往年的带年份。
    static func listLabel(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return clock(date) }
        return RelativeDay.shortTitle(for: date, now: now, calendar: calendar)
    }

    static func clock(_ date: Date) -> String {
        // 以前写死两位小时、不带上下午：12 小时制的人看到“03:15”分不清上午下午（第二轮审查）。
        date.formatted(.dateTime.hour().minute())
    }
}

/// 添加好友：填对方的账户 ID（同一台服务器的），开一个加密私聊。
/// 提交按钮贴在底部（键盘升起时紧挨键盘上方，和登录页一样），打完字大拇指顺手就能点。
private struct AddFriendSheet: View {
    let onOpened: (_ roomID: String, _ name: String) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var input = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var copied = 0
    /// 拷过自己的账户 ID：接下来就是等人来加，收起时问通知权限。
    @State private var handedOutID = false
    @State private var isShowingQRCode = false
    @FocusState private var focused: Bool

    private var contact: ContactAddress? {
        MatrixUserID.contact(fromInput: input, defaultServer: app.session?.userID.server ?? "")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        TextField("账户 ID", text: $input)
                            .textFieldStyle(.plain)
                            .focused($focused)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.asciiCapable)
                            #endif
                            .submitLabel(.go)
                            .onSubmit(start)
                            .disabled(isWorking)
                            .accessibilityIdentifier("add-friend-username")
                        if contact != nil {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(StatusTone.success.color)
                                .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.body)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 53)
                    .background(Color.beamSurface, in: .beamCard)
                    .overlay {
                        RoundedRectangle.beamCard
                            .strokeBorder(Color.beamDanger.opacity(error == nil ? 0 : 1), lineWidth: 1)
                    }
                    .animation(Motion.snappy(reduceMotion), value: contact != nil)

                    if let error {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.beamDanger)
                            .padding(.horizontal, 20)
                            .transition(.opacity)
                    } else if let server = app.session?.userID.server {
                        Text(server == MatrixUserID.beamServer
                             ? "填对方的账户 ID，或者粘贴对方发来的好友链接。"
                             : "填对方在 \(server) 上的账户 ID。别的服务器上的人填完整 ID（比如 @amy:example.com），两边服务器都开了互通才找得到。")
                            .font(.footnote)
                            .foregroundStyle(.beamSecondary)
                            .padding(.horizontal, 20)
                    }
                    myAccountID
                        .padding(.top, 12)
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(Motion.snappy(reduceMotion), value: error)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.beamBackground)
            .navigationTitle("添加好友")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .toolbar {
                // Mac 的面板不能往下拉关：给一个“取消”（#67）。
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            #endif
            .safeAreaInset(edge: .bottom) {
                Button(action: start) {
                    OnboardingButtonLabel(title: String(localized: "开始聊天"), isWorking: isWorking)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(contact == nil || isWorking)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: input) {
                error = inputProblem
            }
        }
        // 一打开就弹键盘（2026-12-18 录屏：没弹键盘时半屏里只有一个输入框，“开始聊天”孤零零沉在底下）。
        // 键盘升起后面板跟着上移，按钮紧挨键盘上方。
        .onAppear { focused = true }
        .onDisappear {
            if handedOutID { Task { await PushNotifications.shared.requestAuthorizationIfNeeded() } }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }

    /// 打的字明显不对时说为什么；还没打完的（`@`、打到一半的完整 ID 和链接）不催。
    private var inputProblem: String? {
        if MatrixUserID.looksLikeEmail(input) { return String(localized: "加好友填对方的账户 ID，不是邮箱") }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard contact == nil, !text.isEmpty, text != "@", !text.contains(":") else { return nil }
        return String(localized: "账户 ID 里只有字母、数字和下划线，看看是不是多打了什么")
    }

    /// 反过来让对方加你：点一下拷贝自己的账户 ID，右边打开二维码。
    @ViewBuilder private var myAccountID: some View {
        if let session = app.session {
            let handle = app.handle(session.userID.description)
            HStack(spacing: 0) {
                Button {
                    Clipboard.copy(app.accountIDs.address(session.userID.description))
                    copied += 1
                    handedOutID = true
                } label: {
                    MeRow {
                        Text("我的账户 ID").foregroundStyle(Color.primary)
                    } trailing: {
                        Text(copied > 0 ? String(localized: "已拷贝") : handle)
                            .foregroundStyle(copied > 0 ? StatusTone.success.color : .beamSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .copiedFeedback($copied)
                .accessibilityLabel("我的账户 ID \(handle)")
                .accessibilityHint("拷贝账户 ID")
                #if os(iOS)
                Button { isShowingQRCode = true } label: {
                    Image(systemName: "qrcode")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.primary)
                        .frame(width: 53, height: 53)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("我的二维码")
                .sheet(isPresented: $isShowingQRCode) {
                    MyQRCodeSheet(
                        userID: session.userID,
                        name: app.pendingName ?? app.profile.displayName ?? session.userID.localpart,
                        avatar: app.profile.avatar)
                }
                #endif
            }
            .background(Color.beamSurface, in: .beamCard)
            .clipShape(.beamCard)
        }
    }

    private func start() {
        guard let contact, let chat = app.chat, !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let user = try await app.accountIDs.find(contact)
                let roomID = try await chat.directChat(with: user)
                dismiss()
                onOpened(roomID, app.name(of: user, in: roomID))
            } catch {
                self.error = error.userMessage
            }
        }
    }
}

/// 通行密钥设置与恢复的 Sheet：聊天页顶部提醒、注册引导和扫码前恢复都用它。
struct RecoveryKeySheet: View {
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            RecoveryKeyView()
                .toolbar {
                    // 下拉关不掉的时候给一个“稍后”（规范第 14 条的例外：没有手势能关）。
                    if app.unsavedRecoveryKey != nil {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("稍后") { isPresented = false }
                                .accessibilityHint("先不保存，聊天页顶上会一直提醒")
                        }
                    }
                    // iOS 下拉就能关，不放多余的关闭按钮（规范第 14 条）；Mac 的 Sheet 没有手势，要留一个。
                    #if os(macOS)
                    if app.unsavedRecoveryKey == nil {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { isPresented = false }
                        }
                    }
                    #endif
                }
        }
        .interactiveDismissDisabled(app.unsavedRecoveryKey != nil || app.isChangingRecovery)
        // 刚保存完通行密钥：自动收起面板。
        .onChange(of: app.unsavedRecoveryKey) { old, new in
            if old != nil, new == nil { isPresented = false }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }
}
