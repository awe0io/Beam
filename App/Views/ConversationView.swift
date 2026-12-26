import BeamCore
import ImageIO
import Observation
import PhotosUI
import QuickLook
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 一个会话：消息从旧到新，往上滑到顶加载更早的；底部悬浮的玻璃输入栏。
struct ConversationView: View {
    let route: ChatRoute

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = ConversationModel()
    @State private var lifetime = ConversationLifetime()
    @FocusState private var inputFocused: Bool
    @State private var isAttaching = false
    /// 管理房间里点了“管理”：弹出发邀请码的面板。
    @State private var isAdministering = false
    /// 好几个人的加密身份都变了：列出每个人（名字和账号），一个个确认（#70）。
    @State private var isListingIdentityChanges = false
    /// 打开失败后点“重试”加一，`run` 重新跑。
    @State private var openAttempt = 0
    /// “我的设备”副标题用的设备列表；读不到就不写副标题。
    @State private var myDevices: [AccountDevice]?
    /// 群聊里刚拉黑了一个人：顶上提示一下。
    #if os(macOS)
    @State private var macLifecycle = MacAppLifecycle.shared
    /// Mac 上所在窗口是不是可见且未最小化（配合 `macLifecycle.isAppActive` 判断用户是不是真在看这个会话）。
    @State private var isWindowVisible = true
    #endif

    /// 这个会话是不是真的正摆在用户眼前（macOS 上切到别的 App 时 `scenePhase` 常仍为 `.active`，还要看 App 活跃和窗口未最小化）。
    private var isForegroundVisible: Bool {
        #if os(iOS)
        scenePhase == .active
        #else
        scenePhase == .active && macLifecycle.isAppActive && isWindowVisible
        #endif
    }

    /// 拉黑群聊里的一个人（Matrix 的忽略用户：服务器不再把这个人的消息、邀请发过来）。群聊不退。
    private var title: String {
        switch route {
        case .myDevices: String(localized: "我的设备")
        // 群改了名（自己或别人改的）：跟着聊天列表里的最新名字走。
        case .room(let id, let name, _): app.rooms.first { $0.id == id }?.name ?? name
        case .serverConsole: String(localized: "服务器管理")
        }
    }

    /// 副标题：断网、连不上服务器时先说这个（停在会话里也看得出来）；连上了，“我的设备”写
    /// “2 台设备 · iPhone、Mac”，正在传时“加密传送中 · 68%”（#39），别的会话不写。
    private var subtitle: String {
        if let connection = ConnectionNotice.subtitle(networkAvailable: NetworkStatus.shared.isOnline, sync: app.syncStatus) {
            return connection
        }
        guard case .myDevices = route else { return "" }
        let uploading = model.messages.lazy.compactMap { message -> Double? in
            if message.isOwn, case .sending(let progress?) = message.sendState { return progress }
            return nil
        }.first
        return MyDevicesSubtitle.text(devices: myDevices, uploadProgress: uploading) ?? ""
    }

    private var locationTitle: String {
        let count = model.locationQuestion?.count ?? 0
        return count > 1 ? String(localized: "有 \(count) 项带着拍摄位置") : String(localized: "这一项带着拍摄位置")
    }

    private var locationMessage: String {
        let base = String(localized: "对方能从照片里看到拍摄地点。去掉位置不影响画质。")
        guard let livePhotos = model.locationQuestion?.livePhotos, livePhotos > 0 else { return base }
        let live = livePhotos == 1
            ? String(localized: "这张实况照片去掉位置后只发静态照片（视频里也有位置）。")
            : String(localized: "其中 \(livePhotos) 张实况照片去掉位置后只发静态照片（视频里也有位置）。")
        return base + live
    }

    private var isServerConsole: Bool {
        if case .serverConsole = route { return true }
        return false
    }

    /// 群聊里别人的消息上面写名字；私聊和“我的设备”不写。
    private var showsSenderNames: Bool {
        if case .room(_, _, let isDirect) = route { return !isDirect }
        return false
    }

    var body: some View {
        content
            #if os(iOS)
            // 顶上正中：头像在导航栏里，名字胶囊挂在它下面（照 Luma），点了进聊天详情。
            // 用 `safeAreaBar` 不用 `safeAreaInset`：系统的滚动糊边会一直盖到胶囊下沿。原来只糊到导航栏那一条，
            // 消息在头像和胶囊之间又清楚地露出来，和名字叠在一起，中间还横着一道细线（用户 2026-12-22 录屏）。
            .safeAreaBar(edge: .top, spacing: 0) { headerPill }
            .scrollEdgeEffectStyle(.soft, for: .top)
            #endif
            .background(Color.beamChatBackground)
            .navigationTitle(title)
            #if os(macOS)
            .navigationSubtitle(subtitle)
            #endif
            .task(id: route) {
                guard case .myDevices = route else { return }
                myDevices = try? await app.devices()
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // 保留系统导航栏（右滑返回、玻璃返回键照系统的），系统标题换成正中的头像 + 下面的名字胶囊。
            // 不用 `.toolbar(removing: .title)`：它连 `.principal` 的头像一起拿掉了（build 619 头像不见）；
            // 放了 `.principal` 系统本来就不画标题。副标题在胶囊里，iOS 上不设 `navigationSubtitle`。
            .toolbar {
                ToolbarItem(placement: .principal) { headerAvatar }
                    .sharedBackgroundVisibility(.hidden)
                if case .room(let id, _, _) = route, CallCenter.shared.canPlace(in: app.rooms.first { $0.id == id }) {
                    ToolbarItem(placement: .primaryAction) { CallMenu(roomID: id) }
                }
            }
            #endif
            // 二级页面隐藏底栏，底栏跟着推入、返回的进度淡出淡入（硬规则 8）。
            .hidesTabBarWithTransition()
            #if os(macOS)
            // Mac 右上角进详情：照片和文件、对方的完整 ID、举报、拉黑、删除聊天；“我的设备”直接是照片和文件。
            .toolbar {
                if let detailsRoute {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink(value: detailsRoute) {
                            Label(detailsLabel, systemImage: detailsRoute == .myDevices ? "photo.on.rectangle" : "info.circle")
                        }
                        .accessibilityIdentifier("conversation-details")
                    }
                }
            }
            #endif
            .topNotice(String(localized: "已举报"), message: Binding(
                get: { model.reported ? (model.isGroup ? String(localized: "服务器管理员会看到。不想再收到这个人的消息，长按消息选“拉黑”。") : String(localized: "服务器管理员会看到。不想再收到对方的消息，点顶上的名字进聊天详情就能拉黑。")) : nil },
                set: { if $0 == nil { model.reported = false } }
            ), tone: .success)
            .topNotice(String(localized: "已拉黑"), message: $model.blockedNotice, tone: .success)
            // 消息里的网址在应用内浏览器里打开，看完点“完成”回到聊天。
            .opensWebLinksInApp()
            // 离开页面（切到别的栏）时 task 取消、停止接收，回来再接上；会话本身在 model 释放时关掉。
            .task(id: openAttempt) {
                if case .serverConsole = route { model.consoleServer = app.session?.userID.server }
                await model.run(route, chat: app.chat)
            }
            .onChange(of: isForegroundVisible, initial: true) { _, active in model.setSceneActive(active) }
            .onChange(of: AppLock.shared.isLocked, initial: true) { _, locked in model.setAppLocked(locked) }
            #if os(macOS)
            .background { MacWindowVisibilityProbe(isVisible: $isWindowVisible) }
            #endif
            .onAppear {
                lifetime.model = model
                model.setOnScreen(true)
                // 上次没发的字放回输入框（离开会话再回来；从详情页返回时输入框里本来就有，不动）。
                // 正在改消息时把字删光了也不放：那是收起来的草稿，不能混进正在改的字里。
                if model.editing == nil, model.draft.isEmpty, let saved = app.drafts[route.draftKey] { model.draft = saved }
            }
            .modifier(ComposerSync(model: model, draftKey: route.draftKey, inputFocused: $inputFocused))
            #if os(iOS)
            .modifier(SharedItemsReceiver(model: model, target: route.draftKey))
            #endif
            .onDisappear { model.setOnScreen(false) }
            .sheet(isPresented: $isAdministering) {
                ServerAdminSheet(record: model.record)
            }
            // 点“+”从底部弹出附件面板（像 Telegram）：相册网格直接嵌在里面，底部“发送”。
            // 不用菜单再弹选择器：菜单收起时弹出的选择器会被吞掉，之后再点也没反应。
            .sheet(isPresented: $isAttaching) {
                AttachmentSheet(
                    model: model, showsPoll: route != .myDevices,
                    onPaste: { model.sendFromClipboard() },
                    onPhotos: { model.send(photos: $0) },
                    onLibraryPhotos: { model.send(libraryPhotos: $0) },
                    onFiles: { model.send(files: $0) }
                )
            }
            .quickLookPreviewUnlessLocked($model.previewURL)
            #if os(iOS)
            .fullScreenCover(item: $model.viewedImage) { ImageViewer(gallery: $0) }
            #endif
            .sheet(item: $model.livePhoto) { files in
                LivePhotoViewer(files: files)
            }
            .modifier(SensitiveOpenConfirmation(model: model))
            .modifier(FormattedEditSheet(model: model))
            .sheet(isPresented: $isListingIdentityChanges) {
                IdentityChangesSheet(model: model)
            }
            .topNotice(String(localized: "只发了静态照片"), message: Binding(
                get: { model.error == nil ? model.notice : nil },
                set: { if $0 == nil { model.notice = nil } }
            ), tone: .progress)
            .topNotice(String(localized: "没成功"), message: $model.error)
            .modifier(UndecryptableHelp(model: model))
    }

    /// 点顶上的头像或名字进哪：聊天进详情，“我的设备”进它的照片和文件，服务器管理都没有。
    private var detailsRoute: RoomDetailsRoute? {
        switch route {
        case .room(let id, _, _): .room(id: id)
        case .myDevices: .myDevices
        case .serverConsole: nil
        }
    }

    private var detailsLabel: String {
        detailsRoute == .myDevices ? String(localized: "照片和文件") : String(localized: "聊天详情")
    }

    #if os(iOS)
    /// 导航栏正中的头像（照 Luma，46pt，下沿压住名字胶囊的上沿）：对方 / 群的头像；“我的设备”、服务器管理用图标。点了进详情。
    @ViewBuilder private var headerAvatar: some View {
        let avatar = Group {
            switch route {
            case .room(let id, let name, _):
                RoomAvatar(name: title.isEmpty ? name : title,
                           url: app.rooms.first { $0.id == id }?.avatarURL, size: Self.headerAvatarSize, colorSeed: id)
            case .myDevices:
                headerIcon("laptopcomputer.and.iphone", tint: .beamGraphite)
            case .serverConsole:
                headerIcon("server.rack", tint: .gray)
            }
        }
        .frame(width: 48, height: 48)
        .contentShape(Circle())
        if let detailsRoute {
            NavigationLink(value: detailsRoute) { avatar }
                .buttonStyle(.plain)
                .accessibilityLabel(detailsLabel)
                .accessibilityIdentifier("conversation-details")
        } else {
            avatar.accessibilityHidden(true)
        }
    }

    private static let headerAvatarSize: CGFloat = 46

    private func headerIcon(_ systemImage: String, tint: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: Self.headerAvatarSize, height: Self.headerAvatarSize)
            .background(tint.gradient, in: Circle())
    }

    /// 头像下面的玻璃胶囊：名字（能进详情的带“›”），第二行小字是副标题（连不上服务器、“我的设备”的设备和传送进度）。
    @ViewBuilder private var headerPill: some View {
        let label = VStack(spacing: 1) {
            HStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                if detailsRoute != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            }
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.beamSecondary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(minHeight: 38)
        .contentShape(Capsule())
        Group {
            if let detailsRoute {
                NavigationLink(value: detailsRoute) { label }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .accessibilityHint(detailsRoute == .myDevices ? String(localized: "打开照片和文件") : String(localized: "打开聊天详情"))
            } else {
                label.glassEffect(.regular, in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: 260)
        // 往上提一点塞到头像下面（照 Luma：头像下沿压住胶囊上沿几个点；导航栏在上层，头像盖着胶囊）。
        .padding(.top, -6)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
    }
    #endif

    @ViewBuilder private var content: some View {
        if case .failed(let message) = model.phase {
            // 多半是还没连上服务器、网络断了：给个重试，不用退出去再进来（#39）。
            FailedState(title: String(localized: "打不开这个聊天"), systemImage: "exclamationmark.bubble", message: message) {
                model.prepareRetry()
                openAttempt += 1
            }
        } else {
            // 输入栏在阶段切换的外面：会话还在打开就能先打字，打开后键盘和光标都不动。
            ZStack {
                if model.phase == .ready {
                    messages
                        .safeAreaInset(edge: .top, spacing: 0) { notices }
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 打开、取第一页消息是同一次等待，骨架从头到尾是同一个，不闪两次。
            .overlay {
                if isWaitingForMessages { ConversationSkeleton().transition(.opacity) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // 服务器管理不加密，要先看到顶上那条说明才给输入。
                if model.phase == .ready || !isServerConsole { inputBar.readingWidth(ReadingWidth.conversation) }
            }
        }
    }

    /// 一条消息都还没有，也还不知道是不是真的没有。
    private var isWaitingForMessages: Bool {
        model.phase == .loading || (model.messages.isEmpty && !model.reachedStart && !model.olderFailed)
    }

    /// 顶上的几条说明：先别发、这里不加密、加密身份变了。
    private var notices: some View {
        VStack(spacing: 0) {
            // 有了不该有的人：顶上红字说明，输入栏照常显示但发不出去（见 model.blockedReason）。
            if let warning = model.membershipWarning {
                FloatingStatus(tone: .danger, title: String(localized: "先别发"), detail: warning)
            } else if case .serverConsole = route {
                FloatingStatus(tone: .progress, title: String(localized: "这里不加密"), detail: String(localized: "这里的对方就是服务器自己的管理程序，加了密它就读不懂命令，所以不加密。别在这里聊别的；发邀请码点输入栏左边的按钮。"))
            }
            // 人数不对时本来就发不了：先只说那个，处理完再说身份的事。
            if model.membershipWarning == nil, !model.identityChanges.isEmpty {
                // 确认的是横条画出来的这一份（#118 第二轮）：点的时候再读 model 的话，
                // 期间对方又换了一次，认下的就是用户没看到的那次（服务里还有 round 核对兜底）。
                let shown = model.identityChanges
                IdentityChangeBanner(
                    changes: shown, isWorking: model.isAcceptingIdentity,
                    error: model.identityError,
                    confirm: {
                        if shown.count > 1 {
                            isListingIdentityChanges = true
                        } else {
                            model.acceptIdentityChanges(shown)
                        }
                    })
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Motion.standard(reduceMotion), value: model.identityChanges)
        .sensoryFeedback(.success, trigger: model.identityAccepted)
    }

    private var messages: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if !model.reachedStart {
                    if model.olderFailed {
                        // 没网等情况加载失败时不当作到头了，留一个重试入口。
                        RetryNote(message: String(localized: "没加载出更早的消息")) { model.loadOlder() }
                            .padding(.vertical, 12)
                    } else {
                        // 露出来就接着往前翻，翻完一页还露着就再翻（靠 `olderPages` 重新触发）；
                        // 平时在离顶还有一屏半时就翻好了（下面的 onScrollGeometryChange），看不到它。
                        Delayed { WaitingDots() }
                            .foregroundStyle(.beamSecondary)
                            .opacity(model.messages.isEmpty ? 0 : 1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .task(id: model.olderPages) { model.loadOlder(automatic: true) }
                    }
                }
                let receipt = receiptText
                ForEach(MessageRow.rows(for: model.messages, showsSenderNames: showsSenderNames, now: DayClock.shared.today)) { row in
                    MessageRowView(row: row, model: model, receipt: row.id == receipt?.messageID ? receipt?.text : nil)
                }
                // 最底下的这条线露出来，才算用户看到了最后一条消息（已读回执看它）。
                Color.clear
                    .frame(height: 1)
                    .onScrollVisibilityChange { model.setAtBottom($0) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .readingWidth(ReadingWidth.conversation)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        // 离最早的一条还有一屏半就先翻下一页，一般翻到时已经在了。
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top < geometry.containerSize.height * 1.5
        } action: { _, isNearStart in
            if isNearStart { model.loadOlder(automatic: true) }
        }
        // 只有末尾的变化（新消息、发送状态、表情回应）带动画；第一次填进来和往前翻到的旧消息直接到位，
        // 不然一进会话整页内容跟着动画往上跑（2026-12-18 录屏）。
        .animation(model.animatesMessageChanges ? Motion.snappy(reduceMotion) : nil, value: model.messages)
        // 空会话的说明放在上三分之一（硬规则 11）：放进滚动内容会跟着底部锚点沉到输入栏上面。
        .overlay {
            if model.messages.isEmpty, model.reachedStart {
                emptyHint
                    .upperThird()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }

    /// 自己最后一条下面的小字（照 Luma）：私聊“已读”，群聊“3 人已读”，还没人读“已发送”（Matrix 没有送达回执）。
    /// “我的设备”和服务器管理不写：都是自己的设备、机器人，读没读没意义。
    private var receiptText: (messageID: String, text: String)? {
        guard case .room(_, _, let isDirect) = route, let status = ChatMessage.readStatus(of: model.messages) else { return nil }
        let text: String = if status.readers == 0 {
            String(localized: "已发送")
        } else if isDirect {
            String(localized: "已读")
        } else {
            String(localized: "\(status.readers) 人已读")
        }
        return (status.messageID, text)
    }

    private var emptyHint: EmptyState {
        if case .myDevices = route {
            EmptyState(
                title: String(localized: "还没有互传过"),
                message: String(localized: "发到这里的照片、文件和消息，自己的每台设备都能收到，原文件不压缩。"),
                art: .devices
            )
        } else if isServerConsole {
            EmptyState(
                title: String(localized: "还没有通知"),
                message: String(localized: "新用户注册、举报这类服务器通知会发到这里。发邀请码点输入栏左边的按钮。"),
                art: .notices
            )
        } else {
            EmptyState(
                title: String(localized: "还没有消息"),
                message: String(localized: "消息端到端加密，只有你们能看到。"),
                art: .message
            )
        }
    }

    /// 悬浮的玻璃输入栏：“+”、输入框和发送按钮在同一个 GlassEffectContainer 里。
    /// 正在回复某条时，上面多一条“回复 xx：…”，右边叉掉。
    private var inputBar: some View {
        VStack(spacing: 6) {
            // 正在取原文件（iCloud 上的要先下载、大视频要拷）：不然选完面板一收，好一会儿什么都没有（#39）。
            if model.preparingCount > 0 {
                HStack(spacing: 10) {
                    WaitingDots()
                        .foregroundStyle(.beamSecondary)
                    Text("正在准备 \(model.preparingCount) 项")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                    Text("iCloud 上的要先下载")
                        .font(.footnote)
                        .foregroundStyle(.beamSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // 选错了、iCloud 太慢：叉掉就不发了，拿到一半的原文件删掉（Gemini 优化审查）。
                    Button {
                        model.cancelPreparing()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.beamSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("不发了")
                }
                .padding(.leading, 14)
                .frame(minHeight: 44)
                .noticeCard()
                .padding(.horizontal, 12)
                .accessibilityElement(children: .contain)
                .transition(.opacity)
            }
            // 发给别人的照片带拍摄位置（#20）：输入栏上方一条提示，不弹框打断（docs/DESIGN.md“原画质”；#39）。
            // 去掉位置不重新压缩，画质不变。叉掉就是这一批不发了。
            if let question = model.locationQuestion {
                locationStrip(question)
                    .transition(.opacity)
            }
            ClipboardImageBanner(isEnabled: !isServerConsole && model.canReply) {
                model.sendFromClipboard()
            }
            if let editing = model.editing {
                composerBanner(title: String(localized: "编辑消息"), preview: editing.preview, closeLabel: String(localized: "不改了")) { model.cancelEditing() }
            } else if let reply = model.replyingTo {
                composerBanner(title: reply.isOwn ? String(localized: "回复自己") : String(localized: "回复 \(reply.senderName)"), preview: reply.preview,
                               closeLabel: String(localized: "不回复了")) { model.replyingTo = nil }
            }
            inputRow
        }
        .animation(Motion.snappy(reduceMotion), value: model.replyingTo?.id)
        .animation(Motion.snappy(reduceMotion), value: model.editing?.id)
        .animation(Motion.snappy(reduceMotion), value: model.preparingCount > 0)
        .animation(Motion.snappy(reduceMotion), value: model.locationQuestion?.id)
    }

    private func locationStrip(_ question: ConversationModel.LocationQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "location.fill")
                    .font(.footnote)
                    .foregroundStyle(StatusTone.progress.color)
                    .accessibilityHidden(true)
                Text(locationTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Button {
                    model.answerLocation(removing: nil, only: question.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.beamSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -10)
                .accessibilityLabel("这一批不发了")
            }
            .frame(minHeight: 28)
            Text(locationMessage)
                .font(.footnote)
                .foregroundStyle(.beamSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                // 卡片里的按钮用普通样式，不另起一块玻璃。
                Button("去掉位置再发") { model.answerLocation(removing: true, only: question.id) }
                    .buttonStyle(.beamPrimary)
                Button("照原样发") { model.answerLocation(removing: false, only: question.id) }
                    .buttonStyle(.beamSoft)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .noticeCard()
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("location-strip")
    }

    /// 输入栏上面那一条：正在回复谁、正在改哪条。左边一道蓝线，右边叉掉。
    private func composerBanner(title: String, preview: String, closeLabel: String, onClose: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 3)
                .clipShape(Capsule())
                .padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(.beamSecondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 6)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.beamSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(closeLabel)
        }
        .frame(minHeight: 44)
        .padding(.leading, 14)
        .noticeCard()
        .padding(.horizontal, 12)
        .transition(.opacity)
    }

    private var inputRow: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                // 服务器管理不加密：只收发文字，不给发照片和文件。
                if !isServerConsole {
                    // 照 Luma：左边一颗玻璃圆，灰色的相册图标，点了弹附件面板（相册 + 文件，硬规则 24）。
                    Button {
                        inputFocused = false
                        isAttaching = true
                    } label: {
                        Image(systemName: "photo.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.beamSecondary)
                            .frame(width: 44, height: 44)
                            // .plain 按钮只认标签里画出来的像素：不加这行只有中间的图标能点，
                            // 点在圆的其他地方玻璃会亮、却不触发（用户录屏里时灵时不灵）。
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    // 会话还没打开时附件没处可发；字可以先打着。
                    .disabled(model.phase != .ready || model.recorder.isActive)
                    .accessibilityLabel("发送照片、文件、位置或投票")
                    .accessibilityIdentifier("conversation-attach")
                } else {
                    // 管理房间不发文件：同一个位置放“管理”，弹出底部面板发邀请码、收回（硬规则 24：不用贴着输入栏的菜单）。
                    Button {
                        inputFocused = false
                        isAdministering = true
                    } label: {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("管理：发邀请码")
                    .accessibilityIdentifier("conversation-admin")
                }
                if model.recorder.isActive {
                    VoiceRecordingBar(recorder: model.recorder, canSend: model.canReply, onSend: model.sendVoice)
                        .glassEffect(.regular, in: .beamInput)
                } else {
                    composer
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    /// 输入框和发送键在同一块玻璃里（照 Luma）：发送键是框里右端的小圆，没字灰、有字蓝。
    /// 没字也不在改消息时，发送键换成话筒，点一下开始录语音（服务器管理没有）。
    private var composer: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField("消息…", text: $model.draft, axis: .vertical)
                // Mac 默认的带框样式会在玻璃里再画一圈框。
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($inputFocused)
                .sendsOnReturn(model.send)
                .padding(.vertical, 11)
                .accessibilityIdentifier("conversation-input")
            if model.offersVoice, !isServerConsole {
                Button(action: model.startVoice) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.beamSecondary)
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.canReply)
                .accessibilityLabel("录语音")
                .accessibilityIdentifier("conversation-voice")
            } else {
                Button(action: model.send) {
                    Image(systemName: model.editing == nil ? "arrow.up" : "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(model.canSend ? Color.ownBubble : Color.secondary.opacity(0.25), in: Circle())
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.canSend)
                .animation(Motion.snappy(reduceMotion), value: model.canSend)
                .accessibilityLabel(model.editing == nil ? String(localized: "发送") : String(localized: "保存修改"))
                .accessibilityIdentifier("conversation-send")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        .glassEffect(.regular.interactive(), in: .beamInput)
        .contentShape(.beamInput)
        .onTapGesture { inputFocused = true }
    }
}

// MARK: - 状态

/// 页面真的关掉了（不是推入详情、切到别的栏）的信号：只有视图的 `@State` 拿着它，页面没了它就释放，
/// 顺手关掉模型。不能靠模型自己的 `deinit`：准备、发送、下载的任务都强引用着模型，要等它们做完才轮得到（#185、#186）。
@MainActor
final class ConversationLifetime {
    var model: ConversationModel?

    isolated deinit { model?.close() }
}

@MainActor
@Observable
final class ConversationModel {
    enum Phase: Equatable {
        case loading, ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var messages: [ChatMessage] = []
    /// 这次 `messages` 的变化要不要带动画：开头那条没变（只是后面加了、改了）才带。
    private(set) var animatesMessageChanges = false
    private(set) var reachedStart = false
    /// 上一次加载更早的消息失败了（等用户点重试）。
    private(set) var olderFailed = false
    /// 往前翻完一页加一（不管翻到了几条）。“照片和文件”页靠它接着翻：只看附件时一页可能一条都没有，条数不变。
    private(set) var olderPages = 0
    /// 会话打开、退到后台回来重新打开，各加一：没下成的小图跟着再下（`ThumbnailKey`）。
    private(set) var opens = 0
    /// 正在下载原文件的消息。
    private(set) var downloading: Set<String> = []
    /// 下载原文件的任务，再点一下取消。
    @ObservationIgnored private var downloadTasks: [String: Task<Void, Never>] = [:]
    /// 下载进度（0…1），按消息 ID；点了在等的那条气泡上显示百分比。
    private(set) var downloadProgress: [String: Double] = [:]
    /// 无线局域网下提前下好的视频（看“自动下载文件”设置），点开就不用等。
    @ObservationIgnored private var prefetches: [String: Task<URL, any Error>] = [:]
    /// 正在提前下的个数：最多同时下两个，划过一屏视频不一下子全开（#118）。
    @ObservationIgnored private var prefetchRunning = 0
    /// 出现在屏幕上、等空位的视频（按出现的先后）。
    @ObservationIgnored private var prefetchWaiting: [(messageID: String, attachment: Attachment)] = []
    private static let prefetchConcurrency = 2
    /// 超过这么大的视频不提前下，点了再下：提前下的都算“最近用过”，一个小时内清缓存不删，大的会把上限撑破。
    private static let prefetchSizeLimit: Int64 = 50 * 1024 * 1024
    /// 选好了、还排着没开始发的项数（正在传的那一项不算）。取消发送时问要不要连这些一起取消。
    private(set) var queuedCount = 0
    /// 正在取原文件的项数（iCloud 上的要先下载、大视频要拷一份，可能要好一会儿）：输入栏上方显示“正在准备”（#39）。
    private(set) var preparingCount = 0
    /// 正在取原文件的几批：“正在准备”条上点叉一起取消。
    private var preparingTasks: [UUID: Task<Void, Never>] = [:]

    /// 不发正在准备的了：每一批在下一项开始前停下，已经拿到的原文件删掉，什么都不发。
    /// 正在从相册取的那一项马上停；别的来源取完才停，取到的也删掉。已经开始发的不受影响。
    func cancelPreparing() {
        preparingTasks.values.forEach { $0.cancel() }
    }

    /// 记下一批准备任务，做完自己销掉。
    private func trackPreparing(_ task: Task<Void, Never>) {
        let id = UUID()
        preparingTasks[id] = task
        Task { [weak self] in
            await task.value
            self?.preparingTasks[id] = nil
        }
    }
    /// 正在一项项交给 SDK 的几批：关了会话页就不再交后面的。
    private var sendTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var isClosed = false
    /// 取消“这一项和后面的”时加一：排着的那几批看到变了就不发了。
    @ObservationIgnored private var sendGeneration = 0
    /// 每点一次取消加一。交给 SDK 期间变了：那一项“没发出去”是用户取消的，不报错。
    /// 用计数不用一个 bool：几批同时在发时，一批清掉标记不会让另一批把取消当成失败（第二轮审查）。
    @ObservationIgnored private var cancelEpoch = 0
    /// 用户点过、允许下载的图片（不受“自动下载”设置限制）。
    private(set) var allowedImages: Set<String> = []
    var draft = ""
    /// 正在录的语音。
    let recorder = VoiceRecorder()
    /// “文字格式”那一页写了、还没发的（字同时放回输入框）。输入框里的字没再动过，发送时格式照样带上。
    @ObservationIgnored private var formattedDraft: FormattedText?
    /// 正在改的带格式的消息：弹出“文字格式”那一页改，不进输入框（会丢格式）。
    var formattedEdit: FormattedEdit?
    /// 自己的投票长按选了“结束投票”，等确认。
    var endingPoll: ChatMessage?
    /// 正在回复的那条（输入栏上面显示）。
    var replyingTo: ChatMessage?
    /// 正在改的那条（输入栏上面显示“编辑消息”，输入框里是原文，发送就是改它）。
    private(set) var editing: ChatMessage?
    /// 开始改之前输入框里打了一半的字：改完、不改了都放回去。
    private var draftBeforeEdit = ""
    /// 这个会话的草稿：平时是输入框里的字，改消息时是收起来的那份。离开会话记进 `AppModel.drafts`。
    var composerDraft: String { editing == nil ? draft : draftBeforeEdit }
    /// 长按选了“举报”的那条，等选原因。
    var reporting: ChatMessage?
    /// 群聊里长按选了“拉黑”的那条（拉黑发它的人），等确认。
    var blocking: ChatMessage?
    /// 群聊（不是私聊、不是“我的设备”、不是服务器管理房间）：长按别人的消息能拉黑发消息的人。
    /// 私聊在聊天详情（点顶上的名字）里拉黑（同时删掉聊天）。
    private(set) var isGroup = false
    /// 私聊的会话 ID：点通话记录回拨用。
    private(set) var callRoomID: String?
    var error: String?
    /// 发出去了、但打了折扣（实况照片只发了静态图）：不是“没成功”，标题另说。
    var notice: String?
    /// 要发给别人的照片、视频里带拍摄位置：等用户选去不去掉（#20）。
    var locationQuestion: LocationQuestion?
    /// 上一批还在问的时候又选了一批也带位置：排着，答完上一个再问（不覆盖、不丢）。
    @ObservationIgnored private var queuedQuestions: [LocationQuestion] = []
    /// “我的设备”只有自己：照片原样发，不问位置。
    @ObservationIgnored private(set) var isMyDevices = false
    /// “照片和文件”页用：只打开这个会话里的附件（只读），见 `ChatService.openMedia`。
    @ObservationIgnored var mediaOnly = false
    /// 打开的是哪个会话（“我的设备”打开后才知道）、现在是不是正显示在前台（见 `updateVisibility`）。
    @ObservationIgnored private var openedRoomID: String?
    @ObservationIgnored private var shownRoomID: String?

    /// 会话页关了（`ConversationLifetime`）：正在准备的、等回答位置的、还没交给 SDK 的都不发了，暂存的原文件删掉；
    /// 下载也停。已经交给 SDK 的归它的发送队列管，照常发完。
    func close() {
        guard !isClosed else { return }
        isClosed = true
        isOnScreen = false
        if let shownRoomID { PushNotifications.shared.setVisible(shownRoomID, false) }
        shownRoomID = nil
        recorder.discard()
        stopOwnVoice()
        cancelPreparing()
        sendGeneration += 1
        sendTasks.values.forEach { $0.cancel() }
        prefetchWaiting.removeAll()
        prefetches.values.forEach { $0.cancel() }
        downloadTasks.values.forEach { $0.cancel() }
        downloadTasks.removeAll()
        // 还在等回答的几批照片没人能答了。
        for question in [locationQuestion].compactMap({ $0 }) + queuedQuestions {
            question.files.forEach { OutgoingFiles.discard($0.file) }
        }
        locationQuestion = nil
        queuedQuestions.removeAll()
    }

    isolated deinit { close() }

    /// 选好的文件还没全交给 SDK（在准备、在查位置、等用户答要不要去掉、在一项项交）：这时关掉会话页，剩下的就不发了。
    /// 看任务不看 `preparingCount`：它在文件拷完时就归零，后面还要查位置。
    var isHandlingFiles: Bool { !preparingTasks.isEmpty || !sendTasks.isEmpty || locationQuestion != nil }

    struct PreparedFile {
        var file: OutgoingFile
        /// 实况照片的视频没读出来，只发了静态照片。
        var lostVideo: Bool
        /// 问位置时查到的结果（带位置或读不出来的，选了“去掉位置”就一定去，不再查第二遍）。
        var location: LocationPrivacy.Check = .none
        /// 选文件时正在回复的那条：只挂在一批的第一项上，第一个发出去的带上它。
        var reply: ChatMessage?
    }

    /// 选好了要发的文件：把正在回复的那条拿走，回复条收起来。
    private func takeReply() -> ChatMessage? {
        defer { replyingTo = nil }
        return replyingTo
    }

    /// 一项都没发出去：放回回复条，不用再长按一次。已经在回别的、改别的就不动。
    private func restoreReply(_ reply: ChatMessage?) {
        guard let reply, replyingTo == nil, editing == nil else { return }
        replyingTo = reply
    }

    struct LocationQuestion: Identifiable {
        let id = UUID()
        var files: [PreparedFile]
        var count: Int
        /// 带位置的实况照片：去掉位置后只发静态照片，问的时候就说清楚。
        var livePhotos: Int
    }
    /// 下好的原文件，用系统的快速查看打开（能存相册、分享、用别的 App 打开）。
    var previewURL: URL?
    #if os(iOS)
    /// 点开的图片和同一个聊天里的其他图片（自己的查看器，左右滑，见 `ImageViewer`；别的文件用快速查看）。
    var viewedImage: ImageGallery?
    #endif
    /// 下好的实况照片（照片 + 视频），用实况照片查看器打开。
    var livePhoto: LivePhotoFiles?
    /// 点开快速查看 / 实况照片前检出敏感或没法检查：等用户确认后再打开。
    struct PendingSensitiveOpen: Identifiable {
        enum Kind {
            case quickLook(URL)
            case livePhoto(LivePhotoFiles)
        }
        let id = UUID()
        let source: String
        let verdict: SensitiveVerdict
        let kind: Kind
    }
    var pendingSensitiveOpen: PendingSensitiveOpen?
    /// 当前快速查看或实况照片页打开的是哪份附件：退后台、上锁或刚开启系统保护时核对要不要收起。
    private struct ActivePreview {
        let source: String
        let kind: ChatMessage.AttachmentKind
        let isOwn: Bool
    }
    @ObservationIgnored private var activePreview: ActivePreview?

    @ObservationIgnored private var room: (any ChatRoom)?
    @ObservationIgnored private var isLoadingOlder = false
    /// 上一次成功标成已读时看到的：别人的最后一条，和结束了的投票有几个。
    private struct ReadMark: Equatable {
        var messageID: String
        var endedPolls: Int
    }
    @ObservationIgnored private var lastRead: ReadMark?
    /// 用户看得到最后一条：滑到了底、窗口在前台、页面没被盖住或切走。都满足才发已读。
    @ObservationIgnored private var isAtBottom = false
    @ObservationIgnored private var isSceneActive = false
    @ObservationIgnored private var isOnScreen = false
    @ObservationIgnored private var isAppLocked = AppLock.shared.isLocked
    @ObservationIgnored private var isMarkingRead = false

    /// “我的设备”或私聊里有了不该有的人时的说明；有它就不让发。
    private(set) var membershipWarning: String?
    /// 加密身份变了、还没确认的人（好友换了手机或重装）。
    private(set) var identityChanges: [IdentityChange] = []
    private(set) var isAcceptingIdentity = false
    /// 确认没成功的原因，显示在横条里（不弹框）。
    private(set) var identityError: String?
    /// 确认成功一次加一（震一下）。
    private(set) var identityAccepted = 0

    /// 服务器管理房间：自己的服务器名（认机器人发的举报用）；别的会话是 nil。
    @ObservationIgnored var consoleServer: String?

    /// 机器人发来的举报（只在服务器管理房间认，格式不完全对就 nil、照原文显示）。
    func adminReport(for message: ChatMessage) -> AdminReport? {
        guard let server = consoleServer, !message.isOwn, case .text(let body) = message.kind else { return nil }
        return AdminReport.parse(body: body, sender: message.senderID, server: server)
    }

    /// 在管理房间发一条管理命令（删单条消息只能靠它，见 ReportCard）。
    func sendAdminCommand(_ text: String) async throws {
        guard let room else { throw ChatServiceError.unavailable }
        try await room.send(text: text)
    }

    /// 处置记录：管理员在 App 里处理完一件事，往管理房间发一行（见 `AdminRecord`）。
    /// 发不出去要说（#118：隐私政策说处置会记下来），事情本身已经办成了，提示里写清楚。
    func record(_ record: AdminRecord) {
        guard consoleServer != nil, let room else { return }
        Task {
            do {
                try await room.send(text: record.text)
            } catch {
                self.error = String(localized: "已经处理好了，但这条记录没写进管理房间（\(error.userMessage)）。可以手动发一句：\(record.text)")
            }
        }
    }

    /// 服务器管理房间也能回复；人数不对时不让发，也就不给回复。
    /// 有人换了加密身份还没确认也不给（#118：SDK 不拦，确认前发的会分钥匙给新身份）。
    var canReply: Bool { room != nil && membershipWarning == nil && identityChanges.isEmpty }

    var canSend: Bool {
        canReply && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 输入框空着、也不在改消息：右端是话筒。改消息时把字删光了不换，那颗还是“保存修改”。
    var offersVoice: Bool {
        editing == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 第一次先打开会话，之后一直接收消息，直到页面离开（task 取消）。
    /// 现在的会话；退到后台时放开了（room 是 nil）就等它重新打开，最多两分钟，打开失败了不等。
    private func reopenedRoom() async -> (any ChatRoom)? {
        let deadline = ContinuousClock.now + .seconds(120)
        while room == nil, ContinuousClock.now < deadline {
            if case .failed = phase { return nil }
            // 用户取消了这批（cancelPreparing）：马上不等了，不在主线程上空转到超时（Codex 审查）。
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return nil }
        }
        return Task.isCancelled ? nil : room
    }

    /// 消息流自己结束了（退到后台时聊天服务放开了 SDK，docs/M4.md）：回到前台重新打开，消息先留着旧的。
    func run(_ route: ChatRoute, chat: (any ChatService)?) async {
        if case .myDevices = route { isMyDevices = true }
        if case .room(let id, _, let isDirect) = route {
            isGroup = !isDirect
            if isDirect { callRoomID = id }
        }
        while !Task.isCancelled {
            if room == nil {
                guard let chat else {
                    phase = .failed(String(localized: "还在连接服务器，请稍后再试"))
                    return
                }
                do {
                    let roomID: String = switch route {
                    case .myDevices: try await chat.myDevicesRoom()
                    case .room(let id, _, _), .serverConsole(let id): id
                    }
                    if mediaOnly {
                        room = try await chat.openMedia(roomID: roomID)
                    } else if case .serverConsole = route {
                        room = try await chat.openServerConsole(roomID: roomID)
                    } else {
                        room = try await chat.open(roomID: roomID)
                    }
                    if !mediaOnly { openedRoomID = roomID }
                    updateVisibility()
                    phase = .ready
                    opens += 1
                    // 重新打开时，等着的翻页在 room 还是 nil 时触发过、没翻成：再触发一次，不然顶上（底部）一直等着。
                    olderPages += 1
                } catch {
                    // 页面离开时等着重新打开的那次被取消，不算失败。
                    guard !Task.isCancelled else { return }
                    phase = .failed(error.userMessage)
                    return
                }
            }
            guard let room else { return }
            await receive(from: room)
            guard !Task.isCancelled else { return }
            self.room = nil
            // 重建时间线后只会先回到最新一页：重设翻页状态，旧会话还没跑完的 loadOlder 结果也不再算数（Codex 审查）。
            roomGeneration += 1
            reachedStart = false
            olderFailed = false
            isLoadingOlder = false
        }
    }

    /// 接收消息、成员警告、身份变化，直到消息流结束（页面离开或聊天服务放开了 SDK）。
    private func receive(from room: any ChatRoom) async {
        // 成员警告另开一个任务收，返回时一起停。
        // 不用 TaskGroup：两个 @MainActor 子任务各自捕获 weak self，编译器的隔离检查认不出来。
        let warnings = room.membershipWarning()
        let warningTask = Task { [weak self] in
            for await warning in warnings {
                self?.membershipWarning = warning
            }
        }
        defer { warningTask.cancel() }
        let identities = room.identityChanges()
        let identityTask = Task { [weak self] in
            for await changes in identities {
                self?.identityChanges = changes
            }
        }
        defer { identityTask.cancel() }
        for await messages in room.messages() {
            animatesMessageChanges = !self.messages.isEmpty && self.messages.first?.id == messages.first?.id
            self.messages = messages
            stopVoiceIfGone()
            settleVotes()
            markReadIfNeeded()
        }
    }

    /// 用户确认是本人换了设备：记住新身份，都确认完了卡住的消息自动重发。
    /// 一个人时横条上直接确认；好几个人时在列表里一个个确认，不一次认下没看到的人（#70）。
    /// 传的是界面上那几条（带当时的 round），服务核对是不是用户看到的那一次。
    func acceptIdentityChanges(_ changes: [IdentityChange]) {
        let changes = changes.filter(identityChanges.contains)
        guard let room, !isAcceptingIdentity, !changes.isEmpty else { return }
        isAcceptingIdentity = true
        identityError = nil
        Task {
            defer { isAcceptingIdentity = false }
            do {
                try await room.acceptIdentityChanges(changes)
                identityAccepted += 1
            } catch {
                identityError = (error as? ChatServiceError).map(Self.text) ?? String(localized: "没确认成，请稍后再试")
            }
        }
    }

    private static func text(_ error: ChatServiceError) -> String {
        if case .failed(let message) = error { return message }
        return String(localized: "没确认成，请稍后再试")
    }

    /// 点了“无法解密这条消息”：页面看这台设备的状态决定去验证、输恢复密码还是说明一下。
    var undecryptableTapped = false
    func explainUndecryptable() { undecryptableTapped = true }

    /// 打开失败后点“重试”：回到载入中，页面重新跑一遍 `run`。
    func prepareRetry() {
        if case .failed = phase { phase = .loading }
    }

    /// 长按“编辑”：原文放进输入框改。
    func startEditing(_ message: ChatMessage) {
        guard message.canEdit, case .text(let body) = message.kind else { return }
        if let formatted = message.formatted {
            formattedEdit = FormattedEdit(message: message, text: formatted)
            return
        }
        if editing == nil { draftBeforeEdit = draft }
        replyingTo = nil
        editing = message
        draft = body
    }

    /// 长按“回复”：正在改别的那条就先不改了，不然下一次发送会把回复的字改进那条里（Codex 审查）。
    func startReplying(to message: ChatMessage) {
        cancelEditing()
        replyingTo = message
    }

    func cancelEditing() {
        guard editing != nil else { return }
        editing = nil
        draft = draftBeforeEdit
        draftBeforeEdit = ""
    }

    private func saveEdit(_ message: ChatMessage) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let room, !text.isEmpty, case .text(let old) = message.kind else { return }
        let unchanged = text == old.trimmingCharacters(in: .whitespacesAndNewlines)
        // 没改就当不改了。上次没改成的除外：气泡上已经是那次的新字（SDK 本机先换上的），原样再发一次。
        guard !unchanged || message.editFailed else { return cancelEditing() }
        cancelEditing()
        // 改之前打了一半的字这时放回了输入框；改失败时输入框还是它，就说明没在打别的。
        let restored = draft
        Task {
            do {
                if message.editFailed {
                    try await room.retryEdit(messageID: message.id, text: unchanged ? nil : FormattedText(text))
                } else {
                    try await room.edit(messageID: message.id, text: FormattedText(text))
                }
            } catch {
                // 没改成：改好的字放回去接着改，原来打了一半的字照样收着（这时又在打别的就不动，只报错）。
                if editing == nil, draft == restored {
                    draftBeforeEdit = restored
                    editing = message
                    draft = text
                }
                self.error = error.userMessage
            }
        }
    }

    /// 点表情：没点过加上，点过撤掉。
    func toggleReaction(_ key: String, on message: ChatMessage) {
        guard let room else { return }
        Task {
            do { try await room.toggleReaction(key, messageID: message.id) } catch { self.error = error.userMessage }
        }
    }

    func send() {
        if let editing { return saveEdit(editing) }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let room, !text.isEmpty, membershipWarning == nil else { return }
        // 在“文字格式”里写好、回到输入框没再改过的：格式带上。
        let formatted = formattedDraft?.trimmed()
        let content = formatted?.plain == text ? formatted ?? FormattedText(text) : FormattedText(text)
        formattedDraft = nil
        draft = ""
        lastSent = .now
        let reply = replyingTo
        replyingTo = nil
        Task {
            do {
                try await room.send(text: content, replyingTo: reply?.id)
            } catch {
                // 没进发送队列：原文放回输入框。已经在打下一条了就放在前面，两条都不丢（#70）。
                // 这时正在改别的消息：放进收起来的草稿，改完再回到输入框，不混进正在改的字（Codex 审查）。
                if editing != nil {
                    let typing = draftBeforeEdit.trimmingCharacters(in: .whitespacesAndNewlines)
                    draftBeforeEdit = typing.isEmpty ? text : text + "\n" + draftBeforeEdit
                } else {
                    let typing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft = typing.isEmpty ? text : text + "\n" + draft
                    if typing.isEmpty, !content.isPlain { formattedDraft = content }
                }
                if replyingTo == nil { replyingTo = reply }
                self.error = error.userMessage
            }
        }
    }

    // MARK: 位置、投票、文字格式、语音（docs/RICH_MESSAGES.md）

    /// 刚发完一条的时间：发送键马上变成话筒，手快多点一下别就录起来了。
    @ObservationIgnored private var lastSent: ContinuousClock.Instant?

    /// 改带格式的消息：`text` 是现在的字，没改成时换成改好的那份再打开。
    struct FormattedEdit: Identifiable {
        let id = UUID()
        let message: ChatMessage
        var text: FormattedText
    }

    /// 几页附件里发东西共用：返回 nil 是交出去了，否则是一句给人看的原因，那一页留着不关。
    private func attempt(_ work: @MainActor (any ChatRoom) async throws -> Void) async -> String? {
        if let membershipWarning { return membershipWarning }
        guard let room, canReply else { return String(localized: "现在发不了，请稍后再试") }
        do {
            try await work(room)
            return nil
        } catch {
            return error.userMessage
        }
    }

    func send(location: SharedLocation, accuracy: Double) async -> String? {
        let reply = takeReply()
        let failure = await attempt { try await $0.send(location: location, accuracy: accuracy, replyingTo: reply?.id) }
        if failure != nil { restoreReply(reply) }
        return failure
    }

    func send(poll: PollDraft) async -> String? {
        await attempt { try await $0.send(poll: poll) }
    }

    /// “文字格式”打开时的内容：上次没发的（输入框没再动过），或者输入框里打了一半的字。
    var formattedStart: FormattedText {
        if let formattedDraft, formattedDraft.plain == draft { return formattedDraft }
        return FormattedText(draft)
    }

    /// 没发就关了：字放回输入框，格式记着。
    func keepFormatted(_ text: FormattedText) {
        guard editing == nil else { return }
        draft = text.plain
        formattedDraft = text.isPlain ? nil : text
    }

    func send(formatted text: FormattedText) async -> String? {
        let reply = takeReply()
        let failure = await attempt { try await $0.send(text: text, replyingTo: reply?.id) }
        if failure == nil {
            draft = ""
            formattedDraft = nil
        } else {
            restoreReply(reply)
        }
        return failure
    }

    func save(_ edit: FormattedEdit, text: FormattedText) async -> String? {
        let message = edit.message
        let unchanged = text == edit.text.trimmed()
        guard !unchanged || message.editFailed else { return nil }
        return await attempt { room in
            if message.editFailed {
                try await room.retryEdit(messageID: message.id, text: unchanged ? nil : text)
            } else {
                try await room.edit(messageID: message.id, text: text)
            }
        }
    }

    func vote(_ optionIDs: [String], on message: ChatMessage) {
        guard canReply else { return }
        let id = message.id
        pendingVotes[id] = optionIDs
        guard !votingMessages.contains(id) else { return }
        votingMessages.insert(id)
        Task {
            defer { votingMessages.remove(id) }
            // 一次发一个：发的时候又改了，发完再发最后那次的。
            var sent: [String]?
            while let wanted = pendingVotes[id], wanted != sent {
                do {
                    guard let room else { throw ChatServiceError.unavailable }
                    try await room.vote(messageID: id, optionIDs: wanted)
                    sent = wanted
                } catch {
                    pendingVotes[id] = nil
                    self.error = error.userMessage
                    return
                }
            }
            // 服务器收下了，一般马上就同步回来（settleVotes）；一直没回来也不留着假的。
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, !self.votingMessages.contains(id), self.pendingVotes[id] == sent else { return }
                self.pendingVotes[id] = nil
            }
        }
    }

    /// 点了、还没从服务器同步回来的选择：先按它显示。
    private var pendingVotes: [String: [String]] = [:]
    @ObservationIgnored private var votingMessages: Set<String> = []

    func shown(_ poll: Poll, messageID: String) -> Poll {
        pendingVotes[messageID].map(poll.selecting) ?? poll
    }

    /// 自己的票同步回来了：不用再盖着。
    private func settleVotes() {
        guard !pendingVotes.isEmpty else { return }
        for message in messages {
            guard case .poll(let poll) = message.kind, let pending = pendingVotes[message.id],
                  poll.isEnded || poll.ownSelection == Set(pending) else { continue }
            if poll.isEnded || !votingMessages.contains(message.id) { pendingVotes[message.id] = nil }
        }
    }

    func endPoll(_ message: ChatMessage) {
        guard let room else { return }
        Task {
            do { try await room.endPoll(messageID: message.id) } catch { self.error = error.userMessage }
        }
    }

    func startVoice() {
        guard canReply else { return }
        if let lastSent, ContinuousClock.now - lastSent < .milliseconds(600) { return }
        // 点了还在下的那条，下好也不放了：录着的时候放声音，系统会把录音停掉。
        voiceWaiting = nil
        Task {
            if let message = await recorder.start() { error = message }
        }
    }

    func sendVoice() {
        guard room != nil else { return }
        if let membershipWarning { error = membershipWarning; return }
        guard let file = recorder.take() else { return }
        lastSent = .now
        var item = PreparedFile(file: file, lostVideo: false)
        item.reply = takeReply()
        trackPreparing(Task { await send([item], removingLocation: false) })
    }

    /// 语音没交出去：放回录音条，由用户再发或者删。照片、文件能重新选，录音删了就再也没有了。
    /// 页面关了、已经在录下一条的留不了。
    private func keepVoice(_ file: OutgoingFile) -> Bool {
        !isClosed && recorder.restore(file)
    }

    /// 点语音气泡：没下过先下，下好就放；正在放的暂停，正在下的取消。
    func toggleVoice(_ attachment: Attachment, messageID: String) {
        guard let room, !isClosed, !recorder.isActive else { return }
        guard !VoicePlayer.isInCall else {
            error = String(localized: "正在通话，打完再听语音。")
            return
        }
        let player = VoicePlayer.shared
        if player.messageID == messageID { return player.toggle() }
        if downloading.contains(messageID) {
            downloadTasks.removeValue(forKey: messageID)?.cancel()
            downloading.remove(messageID)
            downloadProgress[messageID] = nil
            return
        }
        player.stop()
        // 同时只等一条：又点了别的，前一条下好也不放了。
        voiceWaiting = messageID
        downloading.insert(messageID)
        downloadTasks[messageID] = Task {
            defer {
                if !Task.isCancelled {
                    downloading.remove(messageID)
                    downloadTasks[messageID] = nil
                    downloadProgress[messageID] = nil
                }
            }
            do {
                let url = try await room.download(attachment, progress: progressReporter(for: messageID))
<<<<<<< HEAD
                guard !Task.isCancelled, voiceWaiting == messageID, !recorder.isActive,
                      isOnScreen, isSceneActive, !isAppLocked else { return }
=======
                guard !Task.isCancelled, voiceWaiting == messageID, isOnScreen, isSceneActive, !isAppLocked,
                      !VoicePlayer.isInCall else { return }
>>>>>>> f43d0f0 (通话：按审查意见补五处)
                do {
                    try player.play(url, messageID: messageID)
                    playingVoice = messageID
                } catch {
                    self.error = String(localized: "这段语音的格式放不了")
                }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { self.error = error.userMessage }
            }
        }
    }

    @ObservationIgnored private var voiceWaiting: String?
    /// 这个会话里最近放的那条。
    @ObservationIgnored private var playingVoice: String?

    /// 离开会话、上锁：只停自己这个会话里的。
    private func stopOwnVoice() {
        voiceWaiting = nil
        guard let playingVoice, VoicePlayer.shared.messageID == playingVoice else { return }
        VoicePlayer.shared.stop()
    }

    /// 正在放的那条被撤回了：停下。
    private func stopVoiceIfGone() {
        guard let id = playingVoice, VoicePlayer.shared.messageID == id,
              let message = messages.last(where: { $0.id == id }) else { return }
        if case .attachment = message.kind { return }
        VoicePlayer.shared.stop()
    }

    /// 撤回自己的一条。
    func redact(_ message: ChatMessage) {
        guard let room else { return }
        Task {
            do { try await room.redact(messageID: message.id) } catch { self.error = error.userMessage }
        }
    }

    /// 举报一条。服务器看不到加密的内容，文字消息把内容写进理由里交给管理员。
    func report(_ message: ChatMessage, reason: ReportReason) {
        guard let room else { return }
        // 服务器限理由 2000 字节，长消息截断（ReportText）。附件等写固定的中文，不随界面语言变（reportContent）。
        let text = ReportText.message(reason: reason.rawValue, content: message.reportContent)
        Task {
            do {
                try await room.report(messageID: message.id, reason: text)
                reported = true
            } catch {
                self.error = error.userMessage
            }
        }
    }

    /// 群聊里拉黑发消息的人：这个人在哪儿说的话、发的邀请都不再收到，群聊还留着。
    func block(_ message: ChatMessage, chat: (any ChatService)?) {
        guard let chat else { return }
        Task {
            do {
                try await chat.block(userID: message.senderID)
                blockedNotice = String(localized: "\(message.senderName) 的消息和邀请都不会再收到了。")
            } catch {
                self.error = error.userMessage
            }
        }
    }

    /// 刚拉黑成功：顶上提示一下。
    var blockedNotice: String?

    /// 刚举报成功：顶上提示一下。
    var reported = false

    /// 相册里选的：先把原文件都拿出来；发给别人、又带拍摄位置时先问一句（#20），再按顺序一个个发。
    func send(photos items: [PhotosPickerItem]) {
        guard room != nil else { return }
        if let membershipWarning { error = membershipWarning; return }
        let reply = takeReply()
        preparingCount += items.count
        trackPreparing(Task {
            var preparing = items.count
            defer { preparingCount -= preparing }
            let limit = await room?.uploadLimit()
            var prepared: [PreparedFile] = []
            var oversized: [(filename: String, size: Int64)] = []
            for item in items {
                if Task.isCancelled { break }
                defer { preparing -= 1; preparingCount -= 1 }
                do {
                    guard let picked = try await item.loadTransferable(type: PickedOriginal.self) else {
                        error = String(localized: "有一项没读出来，跳过了")
                        continue
                    }
                    var file = await OutgoingFiles.describe(picked.url)
                    // 实况照片连配对的视频一起发；视频没拿到就只发照片，并告诉用户。
                    var lostVideo = false
                    if file.kind == .image {
                        switch await LivePhotos.pairedVideo(of: item) {
                        case .none: break
                        case .video(let url): file.livePhotoVideo = url
                        case .failed: lostVideo = true
                        }
                    }
                    if let size = Self.oversize(file, limit: limit) {
                        oversized.append((file.filename, size))
                        OutgoingFiles.discard(file)
                        continue
                    }
                    prepared.append(PreparedFile(file: file, lostVideo: lostVideo))
                } catch {
                    if Task.isCancelled { break }
                    self.error = error.userMessage
                }
            }
            if Self.discardIfCancelled(prepared) { return restoreReply(reply) }
            reportOversized(oversized, limit: limit)
            await sendAskingAboutLocation(prepared, reply: reply)
        })
    }

    /// 点了取消：已经拿到的原文件删掉，告诉调用的别发了。
    private static func discardIfCancelled(_ prepared: [PreparedFile]) -> Bool {
        guard Task.isCancelled else { return false }
        prepared.forEach { OutgoingFiles.discard($0.file) }
        return true
    }

    /// 自己画的相册网格里选的（相册的 localIdentifier）：从相册拿原文件，后面和 `send(photos:)` 一样。
    func send(libraryPhotos identifiers: [String]) {
        #if os(iOS)
        guard room != nil else { return }
        if let membershipWarning { error = membershipWarning; return }
        let reply = takeReply()
        preparingCount += identifiers.count
        trackPreparing(Task {
            var preparing = identifiers.count
            defer { preparingCount -= preparing }
            let limit = await room?.uploadLimit()
            var prepared: [PreparedFile] = []
            var oversized: [(filename: String, size: Int64)] = []
            for identifier in identifiers {
                if Task.isCancelled { break }
                defer { preparing -= 1; preparingCount -= 1 }
                do {
                    guard let exported = try await PhotoOriginals.export(localIdentifier: identifier) else {
                        error = String(localized: "有一项没读出来，跳过了")
                        continue
                    }
                    var file = await OutgoingFiles.describe(exported.url)
                    // 实况照片连配对的视频一起发；视频没拿到就只发照片，并告诉用户。
                    var lostVideo = false
                    switch exported.livePhotoVideo {
                    case .none: break
                    case .video(let url): file.livePhotoVideo = url
                    case .failed: lostVideo = true
                    }
                    if let size = Self.oversize(file, limit: limit) {
                        oversized.append((file.filename, size))
                        OutgoingFiles.discard(file)
                        continue
                    }
                    prepared.append(PreparedFile(file: file, lostVideo: lostVideo))
                } catch {
                    if Task.isCancelled { break }
                    self.error = String(localized: "有一项没从相册里拿出来（可能还在 iCloud 上没下载），跳过了")
                }
            }
            if Self.discardIfCancelled(prepared) { return restoreReply(reply) }
            reportOversized(oversized, limit: limit)
            await sendAskingAboutLocation(prepared, reply: reply)
        })
        #endif
    }

    /// 发送剪贴板里的原图（输入栏上方“发送”或附件面板里的“发送剪贴板里的图片”）。
    func sendFromClipboard() {
        guard room != nil else { return }
        if let membershipWarning { error = membershipWarning; return }
        let payloads = ClipboardImages.readPayloads()
        guard !payloads.isEmpty else {
            error = String(localized: "剪贴板里没有可发送的图片")
            return
        }
        let reply = takeReply()
        preparingCount += payloads.count
        trackPreparing(Task {
            var preparing = payloads.count
            defer { preparingCount -= preparing }
            do {
                let urls = try await Task.detached(priority: .userInitiated) {
                    try ClipboardImages.stage(payloads)
                }.value
                let limit = await room?.uploadLimit()
                var prepared: [PreparedFile] = []
                var oversized: [(filename: String, size: Int64)] = []
                for url in urls {
                    if Task.isCancelled {
                        let placeholder = OutgoingFile(
                            url: url, kind: .image, filename: url.lastPathComponent,
                            mimeType: "application/octet-stream", size: nil)
                        OutgoingFiles.discard(placeholder)
                        continue
                    }
                    defer { preparing -= 1; preparingCount -= 1 }
                    let file = await OutgoingFiles.describe(url)
                    if let size = Self.oversize(file, limit: limit) {
                        oversized.append((file.filename, size))
                        OutgoingFiles.discard(file)
                        continue
                    }
                    prepared.append(PreparedFile(file: file, lostVideo: false))
                }
                if Self.discardIfCancelled(prepared) { return restoreReply(reply) }
                reportOversized(oversized, limit: limit)
                await sendAskingAboutLocation(prepared, reply: reply)
            } catch {
                restoreReply(reply)
                if !Task.isCancelled { self.error = error.userMessage }
            }
        })
    }

    /// 超过服务器上传上限的大小（照片和配对的实况视频分开传，哪个超了都算）；没超、不知道上限时是 nil。
    /// 拿到原文件就先看，不等到位置询问、去位置、上传时才发现发不了（#39）。
    private static func oversize(_ file: OutgoingFile, limit: Int64?) -> Int64? {
        guard let limit else { return nil }
        let sizes = [file.size, file.livePhotoVideo.flatMap(OutgoingFiles.size(ofImported:))].compactMap { $0 }
        return sizes.first { $0 > limit }
    }

    /// 超过上限没发的几项一起说一次。
    private func reportOversized(_ oversized: [(filename: String, size: Int64)], limit: Int64?) {
        guard let first = oversized.first, let limit else { return }
        let cap = FileSize.string(bytes: limit)
        error = oversized.count == 1
            ? String(localized: "“\(first.filename)”有 \(FileSize.string(bytes: first.size))，超过了服务器 \(cap) 的上限，没发。")
            : String(localized: "\(Self.names(oversized.map(\.filename))) 超过了服务器 \(cap) 的上限，没发。")
    }

    /// 发给别人的照片、视频带着拍摄位置：先问要不要去掉。相册和“文件”两个入口都走这里，
    /// 只有“我的设备”（只有自己）不问。
    private func sendAskingAboutLocation(_ prepared: [PreparedFile], reply: ChatMessage?) async {
        guard !prepared.isEmpty else { return restoreReply(reply) }
        var prepared = prepared
        prepared[0].reply = reply
        if !isMyDevices {
            var withLocation = 0
            var livePhotos = 0
            for index in prepared.indices {
                if Task.isCancelled { break }
                prepared[index].location = await LocationPrivacy.check(prepared[index].file)
                guard prepared[index].location.mayHaveLocation else { continue }
                withLocation += 1
                if prepared[index].file.livePhotoVideo != nil { livePhotos += 1 }
            }
            // 查位置时另一批还在准备、点了叉，或者会话页关了：这一批也不问不发。
            if Self.discardIfCancelled(prepared) { return restoreReply(reply) }
            if withLocation > 0 {
                ask(LocationQuestion(files: prepared, count: withLocation, livePhotos: livePhotos))
                return
            }
        }
        await send(prepared, removingLocation: false)
    }

    /// 回答位置的问题：nil 是取消（都不发）。
    /// - Parameter only: 只在现在问的还是这一个时才算数。
    func answerLocation(removing: Bool?, only id: UUID? = nil) {
        guard let question = locationQuestion, id == nil || question.id == id else { return }
        locationQuestion = nil
        // 排着的下一批接着在提示条里问。
        if !queuedQuestions.isEmpty {
            locationQuestion = queuedQuestions.removeFirst()
        }
        guard let removing else {
            question.files.forEach { OutgoingFiles.discard($0.file) }
            restoreReply(question.files.first?.reply)
            return
        }
        trackPreparing(Task { await send(question.files, removingLocation: removing) })
    }

    private func ask(_ question: LocationQuestion) {
        if locationQuestion == nil {
            locationQuestion = question
        } else {
            queuedQuestions.append(question)
        }
    }

    private func send(_ prepared: [PreparedFile], removingLocation: Bool) async {
        // 准备期间退到后台、聊天服务放开了 SDK：会话回到前台重新打开前 room 是 nil，等它回来再发，
        // 不把选好的文件悄悄删掉（Codex 审查）。等不回来（页面关了、打不开了）就说一声。
        guard let room = await reopenedRoom(), !isClosed else {
            restoreReply(prepared.first?.reply)
            // 用户自己取消的不提示。
            guard !Task.isCancelled else { return prepared.forEach { OutgoingFiles.discard($0.file) } }
            if prepared.count == 1, keepVoice(prepared[0].file) {
                error = String(localized: "语音没发出去：聊天没重新连上。录音还留着，请稍后再发")
                return
            }
            prepared.forEach { OutgoingFiles.discard($0.file) }
            error = prepared.count == 1
                ? String(localized: "“\(prepared[0].file.filename)”没发出去：聊天没重新连上，请重新选择")
                : String(localized: "\(prepared.count) 个文件没发出去：聊天没重新连上，请重新选择")
            return
        }
        // 真正发送另开一个任务：点“正在准备”的叉只取消准备，不打断已经在发的这批。
        let id = UUID()
        let generation = sendGeneration
        queuedCount += prepared.count
        sendTasks[id] = Task {
            await deliver(prepared, removingLocation: removingLocation, to: room, generation: generation)
            sendTasks[id] = nil
        }
    }

    /// 按顺序一项项交给 SDK。`generation` 变了（取消了后面的、关了会话页）就停。`queuedCount` 已经加上了这批。
    private func deliver(
        _ prepared: [PreparedFile], removingLocation: Bool, to room: any ChatRoom, generation: Int
    ) async {
        // 一批里的失败和提示攒起来最后说一次，不一项盖一项（#50）。
        var failures: [(filename: String, message: String)] = []
        var stillPhotos: [String] = []
        /// 还没跟着哪一项发出去的回复：第一项没发成就由下一项带。
        var reply = prepared.first?.reply
        defer { restoreReply(reply) }
        for (index, item) in prepared.enumerated() {
            // 发到一半有了不该有的人，或者用户取消了后面的：剩下的不发了。
            if membershipWarning != nil || generation != sendGeneration {
                if let membershipWarning { failures.append((item.file.filename, membershipWarning)) }
                queuedCount -= prepared.count - index
                // 用户自己取消的不留；是人不对才没发的，录音留着。
                let isCancelled = generation != sendGeneration
                for item in prepared[index...] where isCancelled || !keepVoice(item.file) { OutgoingFiles.discard(item.file) }
                break
            }
            queuedCount -= 1
            var isKept = false
            defer { if !isKept { OutgoingFiles.discard(item.file) } }
            /// 交给 SDK 时的取消计数（去位置时失败的是 nil：那是真失败）。
            var epoch: Int?
            do {
                var file = item.file
                // 首轮查到带位置或读不出来的都去；去不掉 stripped 会报错，这一项不发。
                if removingLocation, item.location.mayHaveLocation {
                    file = try await LocationPrivacy.stripped(file)
                }
                defer { if file != item.file { OutgoingFiles.discard(file) } }
                // 去位置的时候用户点了“取消这一项和后面的”：这一项也不发了（第二轮审查：以前只在每项开头看）。
                if generation != sendGeneration { continue }
                epoch = cancelEpoch
                try await room.send(file: file, replyingTo: reply?.id)
                reply = nil
                if item.lostVideo { stillPhotos.append(file.filename) }
            } catch {
                // 用户自己取消的那一项不算失败。
                if generation != sendGeneration { continue }
                if let epoch, epoch != cancelEpoch { continue }
                failures.append((item.file.filename, error.userMessage))
                isKept = keepVoice(item.file)
            }
        }
        if let failure = failures.first {
            error = failures.count == 1
                ? failure.message
                : String(localized: "有 \(failures.count) 项没发出去：\(Self.names(failures.map(\.filename)))。\(failure.message)")
        }
        if !stillPhotos.isEmpty {
            notice = String(localized: "\(Self.names(stillPhotos)) 的实况视频没读出来（可能还在 iCloud 上没下载，或者空间不够），只发了静态照片。")
        }
    }

    /// “a.heic”“a.heic、b.mov”“a.heic、b.mov 等 5 项”。
    private static func names(_ filenames: [String]) -> String {
        let quoted = filenames.prefix(2).map { String(localized: "“\($0)”") }.joined(separator: String(localized: "、"))
        return filenames.count > 2 ? String(localized: "\(quoted) 等 \(filenames.count) 项") : quoted
    }

    /// 这一条后面、自己发的、还在发的附件：SDK 的 `join()` 排进它的发送队列就返回，所以一批文件很快就都交给了 SDK，
    /// “后面的”大多已经在 SDK 队列里，不在这边的 `queuedCount` 里（#118）。
    func queuedAttachments(after messageID: String) -> [ChatMessage] {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return [] }
        return messages[(index + 1)...].filter { message in
            guard message.isOwn, case .attachment = message.kind, case .sending = message.sendState else { return false }
            return true
        }
    }

    /// “取消这一项和后面的”里的项数：SDK 队列里排着的 + 这边还没交给 SDK 的。
    func queuedCount(after messageID: String) -> Int {
        queuedCount + queuedAttachments(after: messageID).count
    }

    /// 取消正在传的那一项；`includingQueued` 时排着的也都不发了：这边还没交出去的不再交，
    /// 已经进了 SDK 队列的一条条撤下来。撤不下来的（已经发出去了）说一声，不当成取消成功。
    func cancelSending(_ messageID: String, includingQueued: Bool) {
        guard let room else { return }
        if includingQueued { sendGeneration += 1 }
        let queued = includingQueued ? queuedAttachments(after: messageID).map(\.id) : []
        cancelEpoch += 1
        Task {
            var sent = 0
            var failure: String?
            for id in [messageID] + queued {
                do {
                    try await room.discardUnsent(messageID: id)
                } catch ChatServiceError.alreadySent {
                    sent += 1
                } catch {
                    failure = failure ?? error.userMessage
                }
            }
            if let failure {
                self.error = failure
            } else if sent > 0 {
                self.error = queued.isEmpty ? ChatServiceError.alreadySent.userMessage : String(localized: "有 \(sent) 项已经发出去了，没能取消")
            }
        }
    }

    /// “文件”里选的。先看大小，超过服务器上限的不拷；拷文件放到后台做，大文件不卡界面。
    func send(files urls: [URL]) {
        guard let room else { return }
        if let membershipWarning { error = membershipWarning; return }
        let reply = takeReply()
        preparingCount += urls.count
        trackPreparing(Task {
            var preparing = urls.count
            defer { preparingCount -= preparing }
            let limit = await room.uploadLimit()
            var prepared: [PreparedFile] = []
            for url in urls {
                if Task.isCancelled { break }
                defer { preparing -= 1; preparingCount -= 1 }
                if let membershipWarning {
                    error = membershipWarning
                    break
                }
                do {
                    if let limit, let size = OutgoingFiles.size(ofImported: url), size > limit {
                        error = String(localized: "“\(url.lastPathComponent)”有 \(FileSize.string(bytes: size))，超过了服务器 \(FileSize.string(bytes: limit)) 的上限，发不了。")
                        OutgoingFiles.discardImported(url)
                        continue
                    }
                    let staged = try await Task.detached(priority: .userInitiated) {
                        try OutgoingFiles.stageImported(url)
                    }.value
                    prepared.append(PreparedFile(file: await OutgoingFiles.describe(staged), lostVideo: false))
                } catch {
                    OutgoingFiles.discardImported(url)
                    if Task.isCancelled { break }
                    self.error = error.userMessage
                }
            }
            // 中途停下（有了不该有的人、点了取消）：没轮到的临时副本也删掉。
            for url in urls where FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                OutgoingFiles.discardImported(url)
            }
            if Self.discardIfCancelled(prepared) { return restoreReply(reply) }
            // 存在“文件”里的照片、视频一样可能带着位置（原来这条路不问，Codex 审查发现）。
            await sendAskingAboutLocation(prepared, reply: reply)
        })
    }

    /// 气泡里的图片要不要现在下载：自己正在发的、点过的、已经下过的直接显示；
    /// 其他的看“我 → 自动下载文件”（从不 / 仅无线局域网 / 总是）。
    func shouldLoadImage(_ attachment: Attachment, isSending: Bool) -> Bool {
        if isSending || allowedImages.contains(attachment.source) || ThumbnailCache.image(for: attachment) != nil { return true }
        // 有预览小图的只下几十 KB，总是显示；“自动下载”管的是原图。
        if attachment.thumbnailSource != nil { return true }
        let raw = UserDefaults.standard.string(forKey: "autoDownload") ?? AutoDownload.wifi.rawValue
        switch AutoDownload(rawValue: raw) ?? .wifi {
        case .always: return true
        case .never: return false
        case .wifi: return !NetworkStatus.shared.isExpensive
        }
    }

    func retry(_ messageID: String) {
        guard let room else { return }
        if let membershipWarning { error = membershipWarning; return }
        Task {
            do { try await room.retrySend(messageID: messageID) } catch { self.error = error.userMessage }
        }
    }

    func discard(_ messageID: String) {
        guard let room else { return }
        Task {
            do { try await room.discardUnsent(messageID: messageID) } catch { self.error = error.userMessage }
        }
    }

    /// 下载原文件，下好打开：图片用自己的查看器（iPhone），别的用快速查看。正在下的再点一下就取消（不再弹出来）。
    func open(_ attachment: Attachment, messageID: String, isOwn: Bool = false) {
        guard let room, !isClosed else { return }
        if downloading.contains(messageID) {
            downloadTasks.removeValue(forKey: messageID)?.cancel()
            // 在等的是提前下载：一起取消，不然界面说取消了、后台还在下。
            prefetches.removeValue(forKey: messageID)?.cancel()
            downloading.remove(messageID)
            downloadProgress[messageID] = nil
            return
        }
        downloading.insert(messageID)
        // 点开了：自己下，排着等提前下的不用再等（Codex 审查）。
        prefetchWaiting.removeAll { $0.messageID == messageID }
        downloadTasks[messageID] = Task {
            defer {
                if !Task.isCancelled {
                    downloading.remove(messageID)
                    downloadTasks[messageID] = nil
                    downloadProgress[messageID] = nil
                }
            }
            do {
                if let video = attachment.livePhotoVideoAttachment {
                    async let photoURL = room.download(attachment)
                    async let videoURL = room.download(video)
                    let files = LivePhotoFiles(photo: try await photoURL, video: try await videoURL)
                    guard !Task.isCancelled else { return }
                    await showDownloadedImage(attachment, at: files.photo)
                    guard !Task.isCancelled else { return }
                    if SensitiveMedia.shared.shouldCheck(kind: .image, isOwn: isOwn) {
                        let combined = await SensitiveMedia.shared.checkLivePhoto(
                            photo: files.photo, video: files.video, for: attachment.source)
                        guard !Task.isCancelled else { return }
                        let effective = SensitiveMedia.shared.effectiveVerdict(for: attachment.source) ?? combined
                        if effective != .safe, !SensitiveMedia.shared.isRevealed(attachment.source) {
                            pendingSensitiveOpen = PendingSensitiveOpen(source: attachment.source, verdict: effective, kind: .livePhoto(files))
                            return
                        }
                    }
                    activePreview = ActivePreview(source: attachment.source, kind: .image, isOwn: isOwn)
                    livePhoto = files
                    return
                }
                // 已经在提前下的：等它下完，不再下第二份。
                let url: URL
                // 提前下好的文件可能已经被“清理附件缓存”删了：不在了就当没下过。
                if let prefetch = prefetches[messageID], let done = try? await prefetch.value,
                   FileManager.default.fileExists(atPath: done.path(percentEncoded: false)) {
                    url = done
                } else {
                    // 没提前下，或者提前下失败了：现在下，进度从头算。
                    try Task.checkCancellation()
                    prefetches[messageID] = nil
                    downloadProgress[messageID] = nil
                    url = try await room.download(attachment, progress: progressReporter(for: messageID))
                }
                guard !Task.isCancelled else { return }
                if attachment.kind == .image { await showDownloadedImage(attachment, at: url) }
                // 解码小图期间又点了一下取消（或者页面关了）：不再弹出来。
                guard !Task.isCancelled else { return }
                #if os(iOS)
                if attachment.kind == .image, ImageViewer.canShow(url) {
                    viewedImage = gallery(startingAt: messageID, attachment: attachment, url: url, isOwn: isOwn)
                    return
                }
                #endif
                if SensitiveMedia.shared.shouldCheck(kind: attachment.kind, isOwn: isOwn) {
                    let verdict = attachment.kind == .video
                        ? await SensitiveMedia.shared.checkVideoFile(url, for: attachment.source)
                        : await SensitiveMedia.shared.checkImageFile(url, for: attachment.source)
                    guard !Task.isCancelled else { return }
                    let effective = SensitiveMedia.shared.effectiveVerdict(for: attachment.source) ?? verdict
                    if effective != .safe, !SensitiveMedia.shared.isRevealed(attachment.source) {
                        pendingSensitiveOpen = PendingSensitiveOpen(source: attachment.source, verdict: effective, kind: .quickLook(url))
                        return
                    }
                }
                activePreview = ActivePreview(source: attachment.source, kind: attachment.kind, isOwn: isOwn)
                previewURL = url
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { self.error = error.userMessage }
            }
        }
    }

    func confirmSensitiveOpen(_ pending: PendingSensitiveOpen) {
        pendingSensitiveOpen = nil
        SensitiveMedia.shared.reveal(pending.source)
        switch pending.kind {
        case .quickLook(let url):
            activePreview = ActivePreview(source: pending.source, kind: .video, isOwn: false)
            previewURL = url
        case .livePhoto(let files):
            activePreview = ActivePreview(source: pending.source, kind: .image, isOwn: false)
            livePhoto = files
        }
    }

    func dismissSensitivePreviewIfNeeded() {
        pendingSensitiveOpen = nil
        guard let preview = activePreview else { return }
        guard SensitiveMedia.shared.isFileCovered(source: preview.source, kind: preview.kind, isOwn: preview.isOwn) else {
            return
        }
        activePreview = nil
        previewURL = nil
        livePhoto = nil
    }

    #if os(iOS)
    /// 看图页能左右滑到的：这个聊天里已经加载的全部图片（含实况照片的照片）。会话里按时间先后，
    /// “照片和文件”里按网格的顺序（从新到旧）。
    private func gallery(startingAt messageID: String, attachment: Attachment, url: URL, isOwn: Bool) -> ImageGallery {
        var pages = messages.compactMap { message -> ImageGallery.Page? in
            guard case .attachment(let attachment) = message.kind, attachment.kind == .image else { return nil }
            return ImageGallery.Page(id: message.id, attachment: attachment, isOwn: message.isOwn)
        }
        // “照片和文件”的网格从新到旧排：往左滑要到网格里的下一格（更早的），和网格同向（第二轮审查）。
        if mediaOnly { pages.reverse() }
        // 点的那条不在列表里（下载期间被撤回、时间线重排）：只看这一张。
        if !pages.contains(where: { $0.id == messageID }) {
            pages = [ImageGallery.Page(id: messageID, attachment: attachment, isOwn: isOwn)]
        }
        return ImageGallery(
            pages: pages,
            startID: messageID,
            startURL: url,
            file: { [weak self] attachment in
                guard let self, let room = self.room else { throw ChatServiceError.unavailable }
                let file = try await room.download(attachment)
                await self.showDownloadedImage(attachment, at: file)
                return file
            },
            thumbnail: { [weak self] attachment in
                guard let self else { return nil }
                // 没有预览小图的旧图片：拿“小图”就是下整张原图，接着又要下一遍原图（Codex 审查）。
                // 只用已经在内存里的；原图下好后 showDownloadedImage 会顺手做一张。
                guard attachment.thumbnailSource != nil else {
                    return ThumbnailCache.image(for: attachment)
                }
                return await self.thumbnail(for: attachment)
            })
    }
    #endif

    /// 点开下好了的图片（含实况照片的照片）：气泡里从此显示它。没有预览小图的旧图片，
    /// 小图直接拿下好的原文件做，不再另外拉一遍原图（#66）。
    private func showDownloadedImage(_ attachment: Attachment, at url: URL) async {
        let generation = ThumbnailCache.generation
        if attachment.thumbnailSource == nil,
           ThumbnailCache.image(for: attachment) == nil,
           let image = await Self.downsample(url: url) {
            ThumbnailCache.store(image.image, for: attachment, generation: generation)
        }
        allowedImages.insert(attachment.source)
    }

    /// 进度回调：SDK 在别的线程报，转回主线程；每涨 1% 才更新一次界面。
    private func progressReporter(for messageID: String) -> @Sendable (Double) -> Void {
        { [weak self] value in
            Task { @MainActor in
                guard let self else { return }
                let old = self.downloadProgress[messageID] ?? 0
                if value - old >= 0.01 || value >= 1 { self.downloadProgress[messageID] = value }
            }
        }
    }

    /// 视频出现在屏幕上时：“自动下载文件”允许（总是，或者无线局域网下）就悄悄先下好原文件，点开不用等。
    /// 只下一次；下载失败就算了，点的时候再下。
    /// 不提前下超过 `prefetchSizeLimit` 的，同时最多下 `prefetchConcurrency` 个，滚出屏幕就取消（`cancelPrefetch`）。
    func prefetchIfAllowed(_ attachment: Attachment, messageID: String) {
        guard room != nil, !isClosed, attachment.kind == .video, prefetches[messageID] == nil,
              // 不知道多大的不提前下（第二轮审查：以前当成 0，多大的视频都会提前下）。
              let size = attachment.size, size <= Self.prefetchSizeLimit, Self.autoDownloadAllowedNow
        else { return }
        // 两个都在下：先排着，有空位了按出现的先后开始；滚出屏幕就从队里拿掉（Codex 审查）。
        guard prefetchRunning < Self.prefetchConcurrency else {
            if !prefetchWaiting.contains(where: { $0.messageID == messageID }) {
                prefetchWaiting.append((messageID, attachment))
            }
            return
        }
        startPrefetch(attachment, messageID: messageID)
    }

    private func startPrefetch(_ attachment: Attachment, messageID: String) {
        guard let room else { return }
        let reporter = progressReporter(for: messageID)
        let task = Task {
            try await room.download(attachment, progress: reporter)
        }
        prefetches[messageID] = task
        prefetchRunning += 1
        Task { [weak self] in
            let result = await task.result
            guard let self else { return }
            prefetchRunning -= 1
            // 没下成（取消了、断网）：忘掉它，下次出现在屏幕上再试；下好的留着，点开直接用。
            if case .failure = result, prefetches[messageID] == task {
                prefetches[messageID] = nil
                if !downloading.contains(messageID) { downloadProgress[messageID] = nil }
            }
            startWaitingPrefetch()
        }
    }

    /// “自动下载文件”现在允不允许：总是，或者仅无线局域网且现在不是蜂窝 / 个人热点。
    private static var autoDownloadAllowedNow: Bool {
        let raw = UserDefaults.standard.string(forKey: "autoDownload") ?? AutoDownload.wifi.rawValue
        switch AutoDownload(rawValue: raw) ?? .wifi {
        case .always: return true
        case .never: return false
        case .wifi: return !NetworkStatus.shared.isExpensive
        }
    }

    /// 空出位子了：开始排着的下一个（还在屏幕上的才会在队里）。排着期间换到了蜂窝、或者改了设置：先不开，
    /// 队列清掉，等它们再出现在屏幕上时重新判断（Codex 审查）。
    private func startWaitingPrefetch() {
        guard Self.autoDownloadAllowedNow else {
            prefetchWaiting.removeAll()
            return
        }
        while prefetchRunning < Self.prefetchConcurrency, !prefetchWaiting.isEmpty {
            let (messageID, attachment) = prefetchWaiting.removeFirst()
            guard prefetches[messageID] == nil else { continue }
            startPrefetch(attachment, messageID: messageID)
        }
    }

    /// 视频滚出屏幕：还在提前下的取消（用户点了、正在等它的不取消），排着的拿掉。
    func cancelPrefetch(_ messageID: String) {
        prefetchWaiting.removeAll { $0.messageID == messageID }
        guard !downloading.contains(messageID), let task = prefetches[messageID] else { return }
        task.cancel()
    }

    /// 气泡里显示的图片：有预览小图下小图，没有（旧消息、别的客户端发的）下原图；缩到最长边 900 像素，按方向转好，记在内存里。
    func thumbnail(for attachment: Attachment) async -> CGImage? {
        if let cached = ThumbnailCache.image(for: attachment) { return cached }
        let generation = ThumbnailCache.generation
        // 没有预览小图的视频不能当图片下：那样会把整个原视频拉下来（Codex 优化审查）。
        guard attachment.hasImagePreview, let room else { return nil }
        let image: DecodedImage?
        if attachment.kind == .image, attachment.thumbnailSource == nil {
            // 只有原图（最大 100 MiB）：下到磁盘（和点开看原图是同一份，受附件缓存上限管），再从文件缩。
            // 不整张读进内存，滚出去再滚回来也不用重下（#118）。
            guard let url = await downloadForThumbnail(attachment, from: room) else { return nil }
            image = await Self.downsample(url: url)
        } else {
            guard let data = try? await room.imageData(for: attachment) else { return nil }
            image = await Self.downsample(data: data)
        }
        guard let image else { return nil }
        ThumbnailCache.store(image.image, for: attachment, generation: generation)
        return image.image
    }

    /// 下到一半清了缓存、退到后台放开了 SDK 时这次的结果作废：气泡还在屏幕上，就等会话重新打开再下一次，
    /// 不然那张图一直空着，要滚出去再滚回来才有。
    private func downloadForThumbnail(_ attachment: Attachment, from room: any ChatRoom) async -> URL? {
        do {
            return try await room.download(attachment)
        } catch is CancellationError {
            guard !Task.isCancelled, let room = await reopenedRoom() else { return nil }
            return try? await room.download(attachment)
        } catch {
            return nil
        }
    }

    /// 解码好的小图，跨线程交回主线程（CGImage 本身不可变）。
    struct DecodedImage: @unchecked Sendable {
        let image: CGImage
    }

    /// 缩到最长边 900 像素、按方向转好。在后台线程解码，大图不卡主线程（#66）。
    nonisolated static func downsample(data: Data) async -> DecodedImage? {
        await Task.detached(priority: .userInitiated) {
            CGImageSourceCreateWithData(data as CFData, nil).flatMap(thumbnail(from:))
        }.value
    }

    nonisolated static func downsample(url: URL) async -> DecodedImage? {
        await Task.detached(priority: .userInitiated) {
            CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(thumbnail(from:))
        }.value
    }

    private nonisolated static func thumbnail(from source: CGImageSource) -> DecodedImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(DecodedImage.init)
    }

    @ObservationIgnored private var roomGeneration = 0

    /// - Parameter automatic: 滚到附近自己翻的：上次失败了就不再自动试，等用户点“重试”。
    func loadOlder(automatic: Bool = false) {
        guard let room, !isLoadingOlder, !reachedStart, !(automatic && olderFailed) else { return }
        isLoadingOlder = true
        olderFailed = false
        let generation = roomGeneration
        Task {
            defer {
                if roomGeneration == generation {
                    isLoadingOlder = false
                    olderPages += 1
                }
            }
            do {
                let reached = try await room.loadOlder()
                guard roomGeneration == generation else { return }
                reachedStart = reached
            } catch {
                guard roomGeneration == generation else { return }
                // 先停在这里不反复试，但不当作到头了：显示重试。
                olderFailed = true
            }
        }
    }

    func setAtBottom(_ atBottom: Bool) {
        isAtBottom = atBottom
        markReadIfNeeded()
    }

    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        updateVisibility()
        markReadIfNeeded()
    }

    func setOnScreen(_ onScreen: Bool) {
        isOnScreen = onScreen
        // 推进了详情页、离开了会话：录音停下留着，放着的停掉。
        if !onScreen {
            recorder.stop()
            stopOwnVoice()
        }
        updateVisibility()
        markReadIfNeeded()
    }

    func setAppLocked(_ locked: Bool) {
        isAppLocked = locked
        if locked {
            recorder.stop()
            stopOwnVoice()
        }
        updateVisibility()
        markReadIfNeeded()
    }

    /// 这个会话正显示在前台且未上锁：它来的通知不弹横幅，已经送达的收掉（docs/M4.md“主程序”）。
    private func updateVisibility() {
        let id = isOnScreen && isSceneActive && !isAppLocked ? openedRoomID : nil
        guard id != shownRoomID else { return }
        if let shownRoomID { PushNotifications.shared.setVisible(shownRoomID, false) }
        shownRoomID = id
        if let id { PushNotifications.shared.setVisible(id, true) }
    }

    /// 别人发来了新消息、用户也看得到最后一条时才发已读回执（往上翻历史或锁屏时不算看过）。
    /// 没发成（断网）不记下，下次来消息、滑到底、回到前台或解锁时再发。
    private func markReadIfNeeded() {
        guard isAtBottom, isSceneActive, isOnScreen, !isAppLocked, !isMarkingRead, let room,
              let last = messages.last(where: { !$0.isOwn }) else { return }
        // 投票结束也算一条未读，但它改的是原来那条投票，最后一条消息没变：一起看，不然看着它结束了，退出来还标着未读。
        let mark = ReadMark(messageID: last.id, endedPolls: messages.count(where: \.hasEndedPoll))
        guard mark != lastRead else { return }
        isMarkingRead = true
        Task { [weak self] in
            let marked = await room.markAsRead(publicly: ReadReceipts.sendsPublicly)
            guard let self else { return }
            isMarkingRead = false
            guard marked else { return }
            lastRead = mark
            // 发的时候又来了新消息：再看一次。
            markReadIfNeeded()
        }
    }
}

/// 点了“无法解密这条消息”：先把这台设备能做的做了（验证、输恢复密码），都做了才说是对方的事（#39）。
#if os(iOS)
/// 左滑气泡回复（像 Telegram）：只认往左、横着为主的拖动，竖着滑照常滚动列表，右滑照常返回。
/// 气泡跟着手走，右边露出回复箭头；拖过 56pt 箭头变蓝、轻震一下，这时松手就回复这条，没过就弹回去。
private struct SwipeToReply: ViewModifier {
    let isEnabled: Bool
    /// 暂时让给别的横拖（正在放的语音拖波形）。
    let isPaused: Bool
    let onReply: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var isArmed = false

    private static let threshold: CGFloat = 56

    private var progress: CGFloat { min(1, -offset / Self.threshold) }

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .offset(x: offset)
                .background(alignment: .trailing) { arrow }
                .gesture(LeftPan(isPaused: isPaused, onChange: dragged, onEnd: released))
                .sensoryFeedback(.impact(weight: .light), trigger: isArmed) { _, armed in armed }
        } else {
            content
        }
    }

    private var arrow: some View {
        Image(systemName: "arrowshape.turn.up.left.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isArmed ? Color.white : .beamSecondary)
            .frame(width: 32, height: 32)
            .background(isArmed ? Color.accentColor : Color.incomingBubble, in: Circle())
            .scaleEffect(0.6 + 0.4 * progress)
            .opacity(Double(progress))
            .padding(.trailing, 14)
            .accessibilityHidden(true)
    }

    /// 过了门槛再往左拖只走三成，最多再多 40pt，手感上像拉到头了。
    private func dragged(_ translation: CGFloat) {
        let distance = max(0, -translation)
        let extra = max(0, distance - Self.threshold)
        let shown = min(distance, Self.threshold) + min(extra * 0.3, 40)
        offset = -shown
        isArmed = distance >= Self.threshold
    }

    private func released(_ completed: Bool) {
        if completed, isArmed { onReply() }
        isArmed = false
        withAnimation(Motion.snappy(reduceMotion)) { offset = 0 }
    }
}

/// 只在往左、横向速度明显大于竖向、而且横着够快时才开始的拖动；别的方向交给列表滚动和系统返回手势。
/// 竖着滑列表时手指走弧线，刚起手那一下横向速度可能比竖向大，但很慢：加个最小横向速度挡掉（第二轮审查）。
private struct LeftPan: UIGestureRecognizerRepresentable {
    let isPaused: Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = !isPaused
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onChange(recognizer.translation(in: recognizer.view).x)
        case .ended: onEnd(true)
        case .cancelled, .failed: onEnd(false)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x < -Self.minimumSpeed && abs(velocity.x) > abs(velocity.y) * 1.5
        }

        /// 起手时最少每秒往左 120pt。有意左滑一般在几百以上，竖滑带出来的横向分量多在几十。
        static let minimumSpeed: CGFloat = 120
    }
}
#endif

/// 草稿和编辑的联动。单拿出来：会话页 body 那一串修饰符再长，编译器就在时限内检查不完了。
private struct ComposerSync: ViewModifier {
    let model: ConversationModel
    let draftKey: String
    var inputFocused: FocusState<Bool>.Binding
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            // 改消息时输入框里是那条的原文，不算草稿；草稿是改之前收起来的那份（发送失败放回的字也在里面）。
            .onChange(of: model.composerDraft) { _, text in app.setDraft(text, for: draftKey) }
            // 选了“编辑”“回复”（长按或左滑）：键盘直接起来。
            .onChange(of: model.editing?.id) { _, id in if id != nil { inputFocused.wrappedValue = true } }
            .onChange(of: model.replyingTo?.id) { _, id in if id != nil { inputFocused.wrappedValue = true } }
    }
}

private struct UndecryptableHelp: ViewModifier {
    let model: ConversationModel
    @Environment(AppModel.self) private var app
    @State private var isVerifyingDevice = false
    @State private var isShowingRecovery = false
    @State private var hint: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: model.undecryptableTapped) { _, tapped in
                guard tapped else { return }
                model.undecryptableTapped = false
                if app.deviceVerification == .unverified {
                    isVerifyingDevice = true
                } else if app.recovery == .needsRecoveryKey {
                    isShowingRecovery = true
                } else {
                    // 分不出是哪一种（SDK 不给），两种都说：重置过的旧消息以前也说“会自动补上”，是错的（用户 2026-12-22）。
                    let base = String(localized: "新消息可能是钥匙还没传过来，对方上线后一般会自动补上。登录这台设备之前的旧消息，重置过加密身份或之前没开备份的就找不回来了。")
                    hint = app.recovery == .disabled ? base + String(localized: "开启通行密钥后，换设备也能恢复以前的消息。") : base
                }
            }
            .topNotice(String(localized: "为什么解不开"), message: $hint, tone: .progress)
            .sheet(isPresented: $isVerifyingDevice) { VerifyDeviceSheet() }
            .sheet(isPresented: $isShowingRecovery) { RecoveryKeySheet(isPresented: $isShowingRecovery) }
    }
}

// MARK: - 消息行

/// 会话里的一行：日期分隔或一条消息（带“要不要写发送人”“和上一条是不是同一人”）。
struct MessageRow: Identifiable {
    enum Content {
        case day(String)
        case message(ChatMessage, senderName: String?, joinsPrevious: Bool)
        /// 连着的几条（不分谁发的、隔多久）都解不开，合成一行“N 条消息无法解密”（用户 2026-12-22）。
        case undecryptable(count: Int)
    }

    let id: String
    let content: Content
    /// 一段连着发的消息（同一人、5 分钟内）的最后一条：气泡带“冒泡”尾巴。
    /// 时间不再写在气泡下面（照 Luma，2026-12-18），隔得久了插一行“今天，16:59”，见 `timeGap`。
    var endsGroup = false
    /// 同一段里连着撤回的几条只占一行“4 条消息已撤回”，不然一串一模一样的灰框很乱（2026-12-18 录屏）。
    /// 行的 ID 用这串的第一条，后面再撤回一条时这一行不重建；显示的时间用最后一条的。
    var redactedCount = 1

    /// 和上一条隔了这么久（或者跨了天）就插一行时间分隔“今天，16:59”（照 Luma：气泡下面不写时间）。
    static let timeGap: TimeInterval = 15 * 60

    /// `now` 只用来算日期分隔写“今天”还是“昨天”，界面传 `DayClock.shared.today`，过了零点会重画。
    static func rows(for messages: [ChatMessage], showsSenderNames: Bool, now: Date = .now,
                     calendar: Calendar = .current) -> [MessageRow] {
        var rows: [MessageRow] = []
        var previous: ChatMessage?
        var lastMessageIndex: Int?
        /// 正在连着的解不开的消息：几条、第一条的时间。
        var unreadable: (count: Int, start: Date)?
        for message in messages {
            if message.kind == .undecryptable, let run = unreadable, let last = lastMessageIndex {
                // 第一条原来接在同一人的消息后面、现在并成居中的一行：前面那段到此为止，带上尾巴。
                if run.count == 1, last > 0, case .message = rows[last - 1].content { rows[last - 1].endsGroup = true }
                rows[last] = MessageRow(id: rows[last].id, content: .undecryptable(count: run.count + 1))
                unreadable = (count: run.count + 1, start: run.start)
                previous = message
                continue
            }
            // 刚过了合成的一行：上面的日期是那串第一条的，时间从那里算，跨了天、隔久了就要另写一行。
            let merged = unreadable.flatMap { $0.count > 1 ? $0 : nil }
            let anchor = merged?.start ?? previous?.date
            unreadable = message.kind == .undecryptable ? (count: 1, start: message.date) : nil
            let newDay = anchor.map { !calendar.isDate($0, inSameDayAs: message.date) } ?? true
            let gap = anchor.map { message.date.timeIntervalSince($0) } ?? .infinity
            if newDay || gap >= timeGap {
                // “今天，16:59”：日期后面带这一段第一条的钟点（照 Luma）。
                let day = RelativeDay.title(for: message.date, now: now, calendar: calendar)
                rows.append(MessageRow(id: "day-\(message.id)", content: .day(String(localized: "\(day)，\(ChatTime.clock(message.date))"))))
            }
            let sameSender = merged == nil && !newDay && previous?.senderID == message.senderID
                && message.date.timeIntervalSince(previous?.date ?? .distantPast) < 300
            let name = showsSenderNames && !message.isOwn && !sameSender ? message.senderName : nil
            if sameSender, message.kind == .redacted, let last = lastMessageIndex,
               case .message(let earlier, let earlierName, let joins) = rows[last].content, earlier.kind == .redacted {
                rows[last] = MessageRow(id: rows[last].id, content: .message(message, senderName: earlierName, joinsPrevious: joins),
                                        redactedCount: rows[last].redactedCount + 1)
                previous = message
                continue
            }
            // 这条另起一段：上一段的最后一条带尾巴。
            if !sameSender, let last = lastMessageIndex { rows[last].endsGroup = true }
            rows.append(MessageRow(id: message.id, content: .message(message, senderName: name, joinsPrevious: sameSender)))
            lastMessageIndex = rows.count - 1
            previous = message
        }
        if let last = lastMessageIndex { rows[last].endsGroup = true }
        return rows
    }
}

private struct MessageRowView: View {
    let row: MessageRow
    let model: ConversationModel
    /// 自己最后一条下面的“已读”“已发送”。
    var receipt: String?

    var body: some View {
        switch row.content {
        case .day(let title):
            Text(title)
                .font(.footnote)
                .foregroundStyle(.beamSecondary)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(.top, 16)
                .padding(.bottom, 8)
        case .message(let message, let senderName, let joinsPrevious):
            MessageBubble(message: message, senderName: senderName, endsGroup: row.endsGroup,
                          redactedCount: row.redactedCount, receipt: receipt, model: model)
                .padding(.top, joinsPrevious ? 2 : 8)
        case .undecryptable(let count):
            // 和“N 条消息已撤回”一样灰字描边；里面可能有两个人的，放中间。点了看为什么、怎么办。
            Button { model.explainUndecryptable() } label: {
                Label("\(count) 条消息无法解密", systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.subheadline)
                    .italic()
                    .foregroundStyle(.beamSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .overlay { RoundedRectangle.beamMedium.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5) }
                    .verticalHitPadding(4)
            }
            .buttonStyle(.plain)
            .accessibilityHint("看看怎么解开")
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        }
    }
}

/// 气泡：自己的靠右、强调色底白字；别人的靠左、纯色表面。文字半天没发出去才变淡，照片和文件压一圈进度；失败旁边一个红色感叹号。
/// 照片直接显示在气泡里，视频和文件是一张小卡片；点了下载原文件用快速查看打开。
private struct MessageBubble: View {
    let message: ChatMessage
    let senderName: String?
    /// 一段的最后一条：带“冒泡”尾巴。
    let endsGroup: Bool
    /// 同一人连着撤回的几条合成一行（`MessageRow.rows`），这里是条数。
    var redactedCount = 1
    /// 自己最后一条下面的“已读”“已发送”。
    var receipt: String?
    let model: ConversationModel

    @Environment(\.openURL) private var openURL

    private var isSending: Bool {
        if case .sending = message.sendState { return true }
        return false
    }

    private var uploadProgress: Double? {
        if case .sending(let progress) = message.sendState { return progress }
        return nil
    }

    private var isAttachment: Bool {
        if case .attachment = message.kind { return true }
        return false
    }

    /// 自己画卡片的（附件、位置）：引用单独放在卡片上面。
    private var isCard: Bool {
        if case .location = message.kind { return true }
        return isAttachment
    }

    private var isPoll: Bool {
        if case .poll = message.kind { return true }
        return false
    }

    /// 正在放的语音：横着拖是调进度，不是回复。
    private var isPlayingVoice: Bool {
        guard case .attachment(let attachment) = message.kind, attachment.isVoiceMessage else { return false }
        return VoicePlayer.shared.messageID == message.id
    }

    @State private var isShowingFailure = false
    @State private var isConfirmingCancel = false

    /// 点附件：自己正在传的问要不要取消；盖着敏感遮罩的先揭开；其他的下载打开（原文件展示前也会做敏感检查，
    /// 缩略图加载失败时不会卡死点不开，Codex 审查）。
    private func tapAttachment(_ attachment: Attachment) {
        if message.isOwn, isSending {
            isConfirmingCancel = true
            return
        }
        let sensitive = SensitiveMedia.shared
        if sensitive.coverVerdict(source: attachment.source, kind: attachment.kind, isOwn: message.isOwn) != nil {
            sensitive.reveal(attachment.source)
            return
        }
        model.open(attachment, messageID: message.id, isOwn: message.isOwn)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.isOwn { Spacer(minLength: 56) }
            if message.isOwn, case .failed(let reason, let canRetry) = message.sendState {
                // 点红色感叹号：看原因，重发或删掉（不处理的话 SDK 会一直卡着这个会话后面的消息）。
                Button {
                    isShowingFailure = true
                } label: {
                    // 图标 28pt，点按范围 44pt（规范：点按范围至少 44×44）。
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(Color.beamDanger)
                        .frame(width: 28, height: 28)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("发送失败，点按处理")
                .confirmationDialog("没发出去", isPresented: $isShowingFailure, titleVisibility: .visible) {
                    if canRetry {
                        Button("重发") { model.retry(message.id) }
                    }
                    Button("删除", role: .destructive) { model.discard(message.id) }
                } message: {
                    Text(reason)
                }
            }
            VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 3) {
                if let senderName {
                    Text(senderName)
                        .font(.caption)
                        .foregroundStyle(.beamSecondary)
                        .padding(.horizontal, 12)
                }
                // 附件自己占满气泡，引用单独一块放在上面。
                if isCard, let reply = message.replyTo {
                    quote(reply, onAccent: false)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.incomingBubble, in: .beamMedium)
                }
                bubble
                    .modifier(SlowSendDimming(isSending: isSending && !isAttachment))
                    .confirmationDialog("取消发送？", isPresented: $isConfirmingCancel, titleVisibility: .visible) {
                        Button("取消这一项", role: .destructive) {
                            model.cancelSending(message.id, includingQueued: false)
                        }
                        let queued = model.queuedCount(after: message.id)
                        if queued > 0 {
                            Button("取消这一项和后面的 \(queued) 项", role: .destructive) {
                                model.cancelSending(message.id, includingQueued: true)
                            }
                        }
                        Button("继续发送", role: .cancel) {}
                    }
                    .contextMenu { messageMenu }
                    .modifier(MessageAccessibilityActions(message: message, model: model))
                    .modifier(MessageConfirmations(message: message, model: model))
                if !message.reactions.isEmpty {
                    reactionsRow
                }
                if message.isEdited || message.editFailed {
                    footer
                }
                if let receipt {
                    Text(receipt)
                        .font(.caption)
                        .foregroundStyle(.beamSecondary)
                        .padding(.horizontal, 12)
                        .transition(.opacity)
                }
            }
            // 宽窗口（Mac、横屏）里一行字太长不好读。
            .cappedWidth(ReadingWidth.bubble)
            // 发送人和气泡读成一条；发送失败的感叹号单独一个元素，读屏能分别点到“处理失败”和“打开”。
            // 投票里每个选项要能单独点，不合成一条。
            .accessibilityElement(children: isPoll ? .contain : .combine)
            if !message.isOwn { Spacer(minLength: 56) }
        }
        .accessibilityElement(children: .contain)
        #if os(iOS)
        .modifier(SwipeToReply(isEnabled: canSwipeToReply, isPaused: isPlayingVoice) { model.startReplying(to: message) })
        #endif
    }

    /// 能回复的才能左滑回复：和长按菜单里的“回复”同一个条件。
    private var canSwipeToReply: Bool {
        switch message.kind {
        case .redacted, .undecryptable: false
        default: message.isOnServer && model.canReply
        }
    }

    /// 气泡下面的表情回应：一个表情一颗小胶囊，带人数；自己点过的蓝底蓝边，点一下撤掉，别的点一下加上。
    /// 气泡下面一行小字：“已编辑”或“没改成”。时间不写在这里（照 Luma，见 `MessageRow.timeGap`）。
    private var footer: some View {
        HStack(spacing: 4) {
            if message.editFailed {
                Label("没改成，长按再改一次", systemImage: "exclamationmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Color.beamDanger)
            } else if message.isEdited {
                Text("已编辑")
            }
        }
        .font(.caption)
        .foregroundStyle(.beamSecondary)
        .padding(.horizontal, 12)
    }

    private var reactionsRow: some View {
        // 表情多了折到下一行，不撑出屏幕（别的客户端能点任意表情，不只这四个；Codex 审查）。
        ReactionFlow(alignment: message.isOwn ? .trailing : .leading, spacing: 4) {
            ForEach(message.reactions) { reaction in
                ReactionCapsule(reaction: reaction, isEnabled: model.canReply) {
                    model.toggleReaction(reaction.key, on: message)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var bubble: some View {
        bubbleContent
            .onAppear {
                if case .attachment(let attachment) = message.kind, !isSending {
                    model.prefetchIfAllowed(attachment, messageID: message.id)
                }
            }
            .onDisappear { model.cancelPrefetch(message.id) }
    }

    @ViewBuilder private var bubbleContent: some View {
        switch message.kind {
        // 视频有预览小图时也像照片一样显示画面，中间一个播放标记；没有小图的（旧消息）还是文件卡片。
        case .attachment(let attachment) where attachment.hasImagePreview:
            Button {
                tapAttachment(attachment)
            } label: {
                ImageAttachmentView(attachment: attachment, isOwn: message.isOwn, model: model, isSending: isSending, progress: uploadProgress,
                                    isDownloading: model.downloading.contains(message.id),
                                    downloadProgress: model.downloadProgress[message.id],
                                    shouldLoad: model.shouldLoadImage(attachment, isSending: isSending))
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topLeading) {
                if attachment.livePhotoVideo != nil,
                   !SensitiveMedia.shared.isCovered(source: attachment.source, kind: attachment.kind, isOwn: message.isOwn) {
                    LivePhotoBadge()
                }
            }
            .accessibilityLabel(mediaLabel(attachment))
            .accessibilityValue(transferValue(uploadProgress))
        case .attachment(let attachment) where attachment.isVoiceMessage:
            VoiceBubble(messageID: message.id, attachment: attachment, isOwn: message.isOwn, isSending: isSending,
                        progress: uploadProgress, isDownloading: model.downloading.contains(message.id),
                        downloadProgress: model.downloadProgress[message.id]) {
                if message.isOwn, isSending { isConfirmingCancel = true } else { model.toggleVoice(attachment, messageID: message.id) }
            }
        case .attachment(let attachment):
            Button {
                tapAttachment(attachment)
            } label: {
                FileAttachmentView(attachment: attachment, isOwn: message.isOwn, isSending: isSending, progress: uploadProgress,
                                   isDownloading: model.downloading.contains(message.id),
                                   downloadProgress: model.downloadProgress[message.id])
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(message.isOwn ? Color.ownBubble : Color.incomingBubble,
                                in: .beamMedium)
            }
            .buttonStyle(.plain)
            // 旁白读成一句：“文件 报告.pdf，2.1 MB”，进度放在值里随时读。
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(fileLabel(attachment))
            .accessibilityValue(transferValue(uploadProgress))
            .accessibilityAddTraits(.isButton)
        case .text(let body):
            // 服务器管理房间里机器人发来的举报：画成卡片，带处理按钮（ReportCard）。
            if let report = model.adminReport(for: message) {
                ReportCard(report: report, model: model)
            } else {
                // 网址可点（只在本机认，不请求网页预览）。自己的蓝底气泡里链接用白字加下划线，看得出又看得清。
                textBubble(Group {
                    if let formatted = message.formatted {
                        FormattedTextView(text: formatted, isOwn: message.isOwn)
                    } else {
                        Text(Self.linkified(body))
                    }
                }
                .textSelection(.enabled)
                .tint(message.isOwn ? Color.white : Color.accentColor))
            }
        case .location(let location):
            // 分享的位置：只显示地点和坐标，不在本机请求地图（不把位置发给地图服务）；点了交给“地图”打开。
            Button { openURL(location.mapsURL) } label: {
                LocationCardView(location: location, isOwn: message.isOwn)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(message.isOwn ? Color.ownBubble : Color.incomingBubble,
                                in: .beamMedium)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(location.title.map { String(localized: "位置 \($0)") } ?? String(localized: "位置"))
            .accessibilityHint("在“地图”里打开")
            .accessibilityAddTraits(.isButton)
        case .poll(let poll):
            PollBubble(poll: model.shown(poll, messageID: message.id), isOwn: message.isOwn, isEnabled: message.isOnServer && model.canReply) {
                model.vote($0, on: message)
            }
        case .call(let record):
            CallRecordBubble(record: record, isOwn: message.isOwn, roomID: model.callRoomID, hasTail: endsGroup)
        case .undecryptable:
            // 点了看为什么、怎么办：这台设备没验证就去验证，没输恢复密码就去输，都好了就是对方还没把钥匙给过来（#39）。
            Button { model.explainUndecryptable() } label: {
                textBubble(Label("无法解密这条消息", systemImage: "lock.trianglebadge.exclamationmark").italic())
            }
            .buttonStyle(.plain)
            .accessibilityHint("看看怎么解开")
        case .redacted:
            hintBubble(Label(redactedCount > 1 ? String(localized: "\(redactedCount) 条消息已撤回") : String(localized: "消息已撤回"),
                             systemImage: "arrow.uturn.backward"))
        case .unsupported(let what, _):
            hintBubble(Text("\(what)（Beam 还显示不了）"))
        }
    }

    private func fileLabel(_ attachment: Attachment) -> String {
        let kind = switch attachment.kind {
        case .image: String(localized: "图片")
        case .video: String(localized: "视频")
        case .audio: String(localized: "语音")
        case .file: String(localized: "文件")
        }
        let size = attachment.size.map { String(localized: "，") + FileSize.string(bytes: $0) } ?? ""
        return "\(kind) \(attachment.filename)\(size)"
    }

    /// 上传、下载进行中读百分比（还不知道进度就只说“正在下载”），平时不读。
    private func transferValue(_ upload: Double?) -> String {
        let percent = { (value: Double) in value.formatted(.percent.precision(.fractionLength(0))) }
        if let upload { return String(localized: "正在发送，\(percent(upload))") }
        if isSending { return String(localized: "正在发送") }
        guard model.downloading.contains(message.id) else { return "" }
        if let download = model.downloadProgress[message.id] { return String(localized: "正在下载，\(percent(download))") }
        return String(localized: "正在下载")
    }

    private func mediaLabel(_ attachment: Attachment) -> String {
        if attachment.kind == .video {
            let duration = attachment.duration.map { String(localized: "，") + Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)) } ?? ""
            return String(localized: "视频 \(attachment.filename)\(duration)")
        }
        return attachment.livePhotoVideo != nil ? String(localized: "实况照片 \(attachment.filename)") : String(localized: "图片 \(attachment.filename)")
    }

    /// 文字气泡；回复别人的，上面带一小段引用。
    /// 消息文字里的网址变成可点的链接，加下划线（蓝底气泡里链接也是白字，靠下划线认出来）。
    private static func linkified(_ body: String) -> AttributedString {
        var text = MessageText.attributed(body)
        let ranges = text.runs.filter { $0.link != nil }.map(\.range)
        for range in ranges { text[range][AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = .single }
        return text
    }

    /// 引用的那条：左边一道竖线，发的人和一两行预览。
    private func quote(_ reply: ChatMessage.Reply, onAccent: Bool) -> some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(onAccent ? Color.white.opacity(0.7) : Color.accentColor)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                if !reply.senderName.isEmpty {
                    Text(reply.senderName).font(.caption.weight(.semibold))
                }
                Text(reply.preview).font(.caption).lineLimit(2)
            }
            .opacity(0.9)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("回复 \(reply.senderName)：\(reply.preview)")
    }

    private func textBubble(_ content: some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reply = message.replyTo {
                quote(reply, onAccent: message.isOwn)
            }
            content
        }
        .font(.body)
        .foregroundStyle(message.isOwn ? Color.white : Color.primary)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background { BubbleBackground(isOwn: message.isOwn, hasTail: endsGroup) }
    }

    /// 撤回了的、显示不了的：灰字、描边，不像正常消息那样有底色。
    private func hintBubble(_ content: some View) -> some View {
        content
            .font(.subheadline)
            .italic()
            .foregroundStyle(.beamSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .overlay { RoundedRectangle.beamMedium.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5) }
    }

    /// 长按菜单：拷贝、回复、撤回（自己的）、举报（别人的）、拉黑（群聊里别人的）。还在发、发失败的、已撤回的只给能做的。
    @ViewBuilder private var messageMenu: some View {
        let canAct: Bool = switch message.kind {
        case .redacted, .undecryptable: false
        default: message.isOnServer
        }
        // 最上面一排常用表情（系统菜单的调色板样式），点了就回应，再点一次撤掉。
        if canAct, model.canReply {
            ControlGroup {
                ForEach(ChatMessage.quickReactions, id: \.self) { key in
                    Button { model.toggleReaction(key, on: message) } label: { Text(key) }
                        .accessibilityLabel("回应 \(key)")
                }
            }
            .controlGroupStyle(.palette)
        }
        if case .text(let body) = message.kind {
            Button("拷贝", systemImage: "doc.on.doc") { Clipboard.copy(body) }
        }
        if canAct, message.canEdit, model.canReply {
            Button("编辑", systemImage: "pencil") { model.startEditing(message) }
        }
        if canAct, model.canReply {
            Button("回复", systemImage: "arrowshape.turn.up.left") { model.startReplying(to: message) }
        }
        if canAct, model.canReply, message.canEndPoll {
            Button("结束投票", systemImage: "checkmark.circle") { model.endingPoll = message }
        }
        if canAct, message.isOwn {
            Button("撤回", systemImage: "arrow.uturn.backward", role: .destructive) { model.redact(message) }
        }
        if canAct, !message.isOwn {
            Button("举报", systemImage: "exclamationmark.bubble") { model.reporting = message }
        }
        // 群聊里拉黑发消息的人（审核要求聊天里能拉黑；群成员不像私聊有详情页可去）。
        if !message.isOwn, model.isGroup {
            Button("拉黑 \(message.senderName)", systemImage: "hand.raised", role: .destructive) { model.blocking = message }
        }
    }
}

private extension ChatMessage {
    var hasEndedPoll: Bool {
        guard case .poll(let poll) = kind else { return false }
        return poll.isEnded
    }

    /// 自己发起、还没结束的投票。
    var canEndPoll: Bool {
        guard isOwn, case .poll(let poll) = kind else { return false }
        return !poll.isEnded
    }
}

/// 带格式的字：引用的几段左边一道竖线，别的连着写。
private struct FormattedTextView: View {
    let text: FormattedText
    let isOwn: Bool
    /// 字号跟系统设置走：改了要重画（`RichText` 里的字体是算好的）。
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if block.isQuote {
                    HStack(spacing: 8) {
                        Rectangle()
                            .fill(isOwn ? Color.white.opacity(0.7) : Color.accentColor)
                            .frame(width: 2)
                        Text(RichText.display(block.runs, isOwn: isOwn)).opacity(0.9)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(RichText.display(block.runs, isOwn: isOwn))
                }
            }
        }
        .id(dynamicTypeSize)
    }

    private struct Block {
        var isQuote: Bool
        var runs: [FormattedText.Run]
    }

    /// 按是不是引用切开；切开的地方已经换了行，头尾的空行去掉。
    private var blocks: [Block] {
        var blocks: [Block] = []
        for run in text.displayed.runs {
            let isQuote = run.style.contains(.quote)
            if blocks.last?.isQuote == isQuote {
                blocks[blocks.count - 1].runs.append(run)
            } else {
                blocks.append(Block(isQuote: isQuote, runs: [run]))
            }
        }
        return blocks.compactMap { block in
            let trimmed = FormattedText(runs: block.runs).trimmed().runs
            return trimmed.isEmpty ? nil : Block(isQuote: block.isQuote, runs: trimmed)
        }
    }
}

/// 长按菜单里“举报”“拉黑”接着问的那一下。挂在每条气泡上：iOS 26 的确认框从挂着它的地方弹出来，
/// 挂在整页上会浮在屏幕中间，看不出是对哪条说的。
private struct MessageConfirmations: ViewModifier {
    let message: ChatMessage
    let model: ConversationModel
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                String(localized: "举报这条消息"),
                isPresented: Binding(
                    get: { model.reporting?.id == message.id }, set: { if !$0 { model.reporting = nil } }),
                titleVisibility: .visible
            ) {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.title) { model.report(message, reason: reason) }
                }
            } message: {
                Text("消息是加密的，服务器看不到。举报时会把这条消息的文字一起交给服务器管理员。")
            }
            .confirmationDialog(
                String(localized: "结束投票？"),
                isPresented: Binding(
                    get: { model.endingPoll?.id == message.id }, set: { if !$0 { model.endingPoll = nil } }),
                titleVisibility: .visible
            ) {
                Button("结束投票") { model.endPoll(message) }
            } message: {
                Text("结束后大家不能再投，也不能重新打开。")
            }
            .confirmationDialog(
                String(localized: "拉黑 \(message.senderName)？"),
                isPresented: Binding(
                    get: { model.blocking?.id == message.id }, set: { if !$0 { model.blocking = nil } }),
                titleVisibility: .visible
            ) {
                Button("拉黑", role: .destructive) { model.block(message, chat: app.chat) }
            } message: {
                Text("对方的消息和邀请都不会再收到，这个群聊还留着。以后可以在“我 → 隐私和安全 → 已屏蔽的用户”里取消。")
            }
    }
}

/// 文字气泡的底（照 Luma）：圆角 18，单行是两头全圆的胶囊；一段的最后一条带“冒泡”的尾巴：
/// 气泡下角鼓出一个小圆，外面再跟一个小圆点。自己的在右下，对方的在左下。
struct BubbleBackground: View {
    let isOwn: Bool
    let hasTail: Bool

    var body: some View {
        let color = isOwn ? Color.ownBubble : Color.incomingBubble
        RoundedRectangle.beamBubble
            .fill(color)
            .overlay(alignment: isOwn ? .bottomTrailing : .bottomLeading) {
                if hasTail {
                    ZStack {
                        Circle()
                            .fill(color)
                            .frame(width: 10, height: 10)
                            .offset(x: isOwn ? 1 : -1, y: -1)
                        Circle()
                            .fill(color)
                            .frame(width: 4.5, height: 4.5)
                            .offset(x: isOwn ? 7.5 : -7.5, y: 2.5)
                    }
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// 把长按菜单里的操作挂进旁白转轮（VoiceOver 自定义动作），读屏用户不用长按也能回复、编辑、回应、撤回、举报。
private struct MessageAccessibilityActions: ViewModifier {
    let message: ChatMessage
    let model: ConversationModel

    private var canAct: Bool {
        switch message.kind {
        case .redacted, .undecryptable: false
        default: message.isOnServer
        }
    }

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if canAct, model.canReply {
                Button("回复") { model.startReplying(to: message) }
            }
            if canAct, message.canEdit, model.canReply {
                Button("编辑") { model.startEditing(message) }
            }
            if case .text(let body) = message.kind {
                Button("拷贝") { Clipboard.copy(body) }
            }
            if canAct, model.canReply {
                ForEach(ChatMessage.quickReactions, id: \.self) { key in
                    let hasMine = message.reactions.contains { $0.key == key && $0.includesMe }
                    Button(hasMine ? String(localized: "撤掉回应 \(key)") : String(localized: "回应 \(key)")) {
                        model.toggleReaction(key, on: message)
                    }
                }
            }
            if canAct, model.canReply, message.canEndPoll {
                Button("结束投票") { model.endingPoll = message }
            }
            if canAct, message.isOwn {
                Button("撤回") { model.redact(message) }
            }
            if canAct, !message.isOwn {
                Button("举报") { model.reporting = message }
            }
            if !message.isOwn, model.isGroup {
                Button("拉黑 \(message.senderName)") { model.blocking = message }
            }
        }
    }
}

/// 小图什么时候（重新）载入，气泡和“照片和文件”共用。后两项管没下成的：下到一半切到后台（SDK 关了库，下完也报错）、
/// 断网时，不再下一次就一直是灰块，要滚出去再滚回来才有。
struct ThumbnailKey: Equatable {
    let shouldLoad: Bool
    /// “敏感内容警告”开着没有。
    let checksSensitive: Bool
    let opens: Int
    let isOnline: Bool
}

/// 气泡里的照片（和有预览小图的视频）：宽 240，按原图比例；没加载出来先显示占位色块。上传中压一圈进度。
private struct ImageAttachmentView: View {
    let attachment: Attachment
    let isOwn: Bool
    let model: ConversationModel
    /// 正在上传；`progress` 还不知道时是 nil。
    let isSending: Bool
    let progress: Double?
    let isDownloading: Bool
    /// 点了在等的下载进度（0…1），还不知道是 nil。
    let downloadProgress: Double?
    /// 按“自动下载”设置现在能不能下；不能就显示下载图标和大小，点了再下。
    let shouldLoad: Bool

    @Environment(AppModel.self) private var app
    @State private var image: CGImage?
    @State private var sensitive = SensitiveMedia.shared

    private var needsCheck: Bool { sensitive.shouldCheck(kind: attachment.kind, isOwn: isOwn) }
    private var verdict: SensitiveVerdict? { sensitive.effectiveVerdict(for: attachment.source) }
    private var coverVerdict: SensitiveVerdict? { sensitive.coverVerdict(source: attachment.source, kind: attachment.kind, isOwn: isOwn) }
    /// 判断完之前只显示占位，不先闪原图（docs/APPLE_SERVICES.md 第 3 项）。
    private var canShowPixels: Bool { shown != nil && (!needsCheck || verdict != nil) }
    /// 解码过的直接从内存里拿，第一帧就有图，不先闪一下灰块。露不露出来照样要过 `canShowPixels`。
    private var shown: CGImage? { image ?? ThumbnailCache.image(for: attachment) }

    var body: some View {
        let shape = RoundedRectangle.beamMedium
        // 竖长的图（比如截图）最高到宽的 4/3，多出来的裁掉，点开看原图；不让一张图占满一屏。
        Color.incomingBubble
            .frame(width: 240, height: 240 * min(attachment.aspectRatio, 4.0 / 3))
            .overlay {
                if let shown, canShowPixels {
                    Image(decorative: shown, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: coverVerdict == nil ? 0 : 28)
                }
            }
            .overlay {
                if let coverVerdict {
                    SensitiveMediaCover(verdict: coverVerdict, compact: false, showsRevealHint: true)
                } else if isSending {
                    ZStack {
                        Color.black.opacity(0.3)
                        TransferRing(value: progress, kind: .upload)
                    }
                } else if isDownloading {
                    ZStack {
                        Color.black.opacity(0.2)
                        TransferRing(value: downloadProgress)
                    }
                } else if needsCheck, shown != nil, verdict == nil {
                    Delayed { WaitingDots(size: 7) }
                        .foregroundStyle(.beamSecondary)
                } else if attachment.kind == .video {
                    // 视频：中间一个播放标记，右下角时长。
                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(.black.opacity(0.4), in: Circle())
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let duration = attachment.duration, duration > 0 {
                            Text(Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.4), in: Capsule())
                                .padding(8)
                        }
                    }
                } else if image == nil, !shouldLoad {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 28, weight: .regular))
                        if let size = attachment.size {
                            Text(FileSize.string(bytes: size))
                                .font(.caption)
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(.beamSecondary)
                }
            }
            // “我的设备”里右上角写原画质规格（“HEIC · 2.4 MB”“MOV · 4K · 1.2 GB”）：一眼看出传的是原文件（#39）。
            // 和别人聊天时不写，照片上干净些。
            // 传输中盖着进度或敏感遮罩时不放，免得挤；左上角留给实况照片标记。
            .overlay(alignment: .topTrailing) {
                if model.isMyDevices, coverVerdict == nil, !isSending, !isDownloading, let spec = attachment.specLabel {
                    Text(spec)
                        .font(.caption2.weight(.medium).monospaced())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.4), in: Capsule())
                        .padding(8)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(shape)
            // 一圈细边，深色截图放在深色背景上也看得出是一张图、不是界面的一部分。
            .overlay { shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
            .contentShape(shape)
            .task(id: ThumbnailKey(shouldLoad: shouldLoad, checksSensitive: sensitive.isEnabled,
                                   opens: model.opens, isOnline: app.syncStatus == .online)) {
                guard shouldLoad else { return }
                let loaded: CGImage?
                if let image {
                    loaded = image
                } else {
                    loaded = await model.thumbnail(for: attachment)
                }
                guard let loaded, !Task.isCancelled else { return }
                if needsCheck, sensitive.verdict(forThumbnail: attachment.source) == nil {
                    await sensitive.checkThumbnail(loaded, for: attachment.source)
                }
                guard !Task.isCancelled else { return }
                image = loaded
            }
    }
}

/// 文字发送中：0.4 秒内发出去的不变样，还没出去才变淡一点，不然每发一条都闪一下。
private struct SlowSendDimming: ViewModifier {
    let isSending: Bool
    @State private var isSlow = false

    func body(content: Content) -> some View {
        content
            .opacity(isSending && isSlow ? 0.65 : 1)
            .animation(.easeOut(duration: 0.2), value: isSending && isSlow)
            .task(id: isSending) {
                isSlow = false
                guard isSending else { return }
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                isSlow = true
            }
    }
}

/// 视频、文件、语音的小卡片：图标（上传、下载时换成进度圈）、文件名、大小。
private struct FileAttachmentView: View {
    let attachment: Attachment
    let isOwn: Bool
    /// 正在上传；`progress` 还不知道时是 nil。
    let isSending: Bool
    let progress: Double?
    let isDownloading: Bool
    let downloadProgress: Double?

    private var detail: String {
        var parts: [String] = []
        if let size = attachment.size { parts.append(FileSize.string(bytes: size)) }
        if let duration = attachment.duration, duration > 0 {
            parts.append(Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(isOwn ? Color.white.opacity(0.2) : Color.primary.opacity(0.08))
                if isSending || isDownloading {
                    TransferRing(value: isSending ? progress : downloadProgress, kind: isSending ? .upload : .download,
                                 color: isOwn ? .white : .accentColor, size: 34, showsPercent: false)
                } else {
                    Image(systemName: attachment.kind.systemImage)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isOwn ? Color.white : Color.primary)
                }
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.filename)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(isOwn ? Color.white.opacity(0.88) : .beamSecondary)
                        .monospacedDigit()
                }
            }
        }
        .foregroundStyle(isOwn ? Color.white : Color.primary)
        .frame(maxWidth: 260, alignment: .leading)
    }
}

/// 位置卡片：和文件卡片同一个样子，左边圆里一个定位针，右边地点名（没有就写“位置”）和坐标。
private struct LocationCardView: View {
    let location: SharedLocation
    let isOwn: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(isOwn ? Color.white.opacity(0.2) : Color.primary.opacity(0.08))
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isOwn ? Color.white : Color.primary)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(location.title ?? String(localized: "位置"))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text(location.coordinateText)
                    .font(.caption)
                    .foregroundStyle(isOwn ? Color.white.opacity(0.88) : .beamSecondary)
                    .monospacedDigit()
            }
        }
        .foregroundStyle(isOwn ? Color.white : Color.primary)
        .frame(maxWidth: 260, alignment: .leading)
    }
}

private extension ChatMessage.AttachmentKind {
    var systemImage: String {
        switch self {
        case .image: "photo"
        case .video: "play.fill"
        case .audio: "waveform"
        case .file: "doc.fill"
        }
    }
}

/// 附件面板：最上面一排文件、位置、投票、文字格式；下面嵌着相册网格，选了以后“发送”出现在底部，拇指够得着。
/// 中等高度，往上拉看更多；半屏时网格直接能滑、能选（拉面板顶部的横条或标题栏展开）。
///
/// iPhone 上的网格是自己画的（`PhotoGrid`）：系统的内嵌相册是另一个进程画的，半屏 ↔ 全屏时会卡住
/// （2026-12-15 诊断包 #59 对比证实）。没给相册权限时改用系统的照片选择器（全屏弹出）。
/// Mac 上没有这个问题，照旧用系统的内嵌相册。照片都按原始格式取（HEIC、ProRes 原样），不转码。
private struct AttachmentSheet: View {
    let model: ConversationModel
    let showsPoll: Bool
    let onPaste: () -> Void
    /// 系统选择器选的（Mac 的内嵌相册、iPhone 没权限时的全屏选择器）。
    let onPhotos: ([PhotosPickerItem]) -> Void
    /// 自己画的网格选的（相册里的 localIdentifier，按选的顺序）。
    let onLibraryPhotos: ([String]) -> Void
    let onFiles: ([URL]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: [PhotosPickerItem] = []
    @State private var isImportingFiles = false
    @State private var hasClipboardImage = false
    @State private var page: AttachmentPage?
    @State private var detent: PresentationDetent = .medium
    #if os(iOS)
    @State private var library = PhotoGridModel()
    @State private var picked: [String] = []
    @State private var isUsingSystemPicker = false
    #endif

    private static let limit = 20

    var body: some View {
        NavigationStack {
            photos
                .navigationTitle(count == 0 ? String(localized: "照片和视频") : String(localized: "已选 \(count) 项"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .navigationDestination(item: $page) { page in
                    destination(page)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    #if os(macOS)
                    ToolbarItem(placement: .confirmationAction) {
                        Button("发送", action: send)
                            .disabled(count == 0)
                    }
                    #endif
                }
                #if os(iOS)
                .overlay(alignment: .bottom) {
                    if count > 0 {
                        Button(action: send) { OnboardingButtonLabel(title: String(localized: "发送")) }
                            .buttonStyle(.beamPrimary)
                            .padding(.bottom, 8)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                            .accessibilityIdentifier("attachment-send")
                    }
                }
                .animation(Motion.snappy(reduceMotion), value: count > 0)
                #endif
                #if os(macOS)
                .fileImporter(isPresented: $isImportingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                    if case .success(let urls) = result, !urls.isEmpty {
                        onFiles(urls)
                        dismiss()
                    }
                }
                #endif
        }
        #if os(iOS)
        .photosPicker(
            isPresented: $isUsingSystemPicker, selection: $selection, maxSelectionCount: Self.limit,
            selectionBehavior: .ordered, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current
        )
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            onPhotos(items)
            dismiss()
        }
        .presentationDetents([.medium, .large], selection: $detent)
        // 位置、投票、文字格式要地方：点进去拉满，退回来还是半屏。
        .onChange(of: page) { _, page in detent = page == nil ? .medium : .large }
        // 半屏时手指在网格上滑就是滑网格（和以前的系统相册一样），不是把面板拉高。
        .presentationContentInteraction(.scrolls)
        #else
        .frame(minWidth: 560, minHeight: 480)
        #endif
    }

    private var count: Int {
        #if os(iOS)
        return picked.count
        #else
        return selection.count
        #endif
    }

    @ViewBuilder private func destination(_ page: AttachmentPage) -> some View {
        switch page {
        case .location:
            LocationShareView(onSend: { await model.send(location: $0, accuracy: $1) }, onDone: { dismiss() })
        case .poll:
            PollComposer(onSend: { await model.send(poll: $0) }, onDone: { dismiss() })
        case .formatted:
            FormattedComposer(initial: model.formattedStart, onSend: { await model.send(formatted: $0) },
                              onLeave: { model.keepFormatted($0) }, onDone: { dismiss() })
        }
    }

    @ViewBuilder private var photos: some View {
        VStack(spacing: 0) {
            AttachmentActions(showsPoll: showsPoll, onFiles: pickFiles) { chosen in
                // 正在改别的消息：先不改了，不然改的字会当成新消息发出去。
                if chosen == .formatted { model.cancelEditing() }
                page = chosen
            }
            if hasClipboardImage {
                Button {
                    onPaste()
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.on.clipboard")
                        Text("发送剪贴板里的图片")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title3)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("attachment-paste-image")
                HairlineDivider(leading: 16)
            }
            #if os(iOS)
            PhotoGrid(model: library, selection: $picked, limit: Self.limit) { isUsingSystemPicker = true }
            #else
            PhotosPicker(
                selection: $selection, maxSelectionCount: Self.limit, selectionBehavior: .continuousAndOrdered,
                matching: .any(of: [.images, .videos]), preferredItemEncoding: .current
            ) {
                Text("选择照片和视频")
            }
            .photosPickerStyle(.inline)
            .photosPickerDisabledCapabilities(.selectionActions)
            .photosPickerAccessoryVisibility(.hidden, edges: .all)
            #endif
        }
        .onAppear { hasClipboardImage = ClipboardImages.hasImage }
    }

    /// iPhone 上用 UIKit 的选择器：SwiftUI 的 `.fileImporter` 在真机上选好点“打开”没反应（见 `DocumentPicker`）。
    private func pickFiles() {
        #if os(iOS)
        DocumentPicker.present { urls in
            onFiles(urls)
            dismiss()
        }
        #else
        isImportingFiles = true
        #endif
    }

    private func send() {
        #if os(iOS)
        onLibraryPhotos(picked)
        #else
        onPhotos(selection)
        #endif
        dismiss()
    }
}

/// 改带格式的消息：弹出“文字格式”那一页。
private struct FormattedEditSheet: ViewModifier {
    @Bindable var model: ConversationModel

    func body(content: Content) -> some View {
        content.sheet(item: $model.formattedEdit) { edit in
            NavigationStack {
                FormattedComposer(initial: edit.text, isEditing: true, onSend: { await model.save(edit, text: $0) },
                                  onLeave: { _ in }, onDone: { model.formattedEdit = nil })
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { model.formattedEdit = nil }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 480, minHeight: 320)
            #endif
        }
    }
}

/// 会话顶上浮在消息上面的状态：纯色卡片托底（硬规则 29：长说明不用玻璃），不然字和气泡叠在一起。
private struct FloatingStatus: View {
    let tone: StatusTone
    let title: String
    let detail: String

    var body: some View {
        StatusCard(tone: tone, title: title, detail: detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .noticeCard()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
    }
}

/// 会话顶上：有人的加密身份变了（docs/M2.md §2.3）。浮在消息上面，纯色卡片托底；
/// 左边红字标题 + 一句说明（没成功时换成红字原因），右边一个小按钮确认。几个人一起变了就一起确认。
/// 好几个人的加密身份变了：每人一行，分别确认。都确认完自己收起。
private struct IdentityChangesSheet: View {
    let model: ConversationModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BeamForm {
                Section {
                    ForEach(model.identityChanges) { change in
                        HStack(spacing: 12) {
                            Text(change.name)
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("确认") { model.acceptIdentityChanges([change]) }
                                .buttonStyle(.beamSoft)
                                .disabled(model.isAcceptingIdentity)
                                .accessibilityLabel("确认 \(change.name) 的新身份")
                        }
                    }
                } footer: {
                    if let error = model.identityError {
                        Text(error).foregroundStyle(StatusTone.danger.color)
                    } else {
                        Text("可能是换了手机或重装。确认前这里先不发，拿不准是不是本人就当面或打电话问一句。都确认完，没发出去的消息会自动重发。")
                    }
                }
            }
            .navigationTitle("加密身份变了")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .overlay {
                if model.isAcceptingIdentity { WaitingDots(size: 9).foregroundStyle(.beamSecondary) }
            }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: model.identityChanges.isEmpty) { _, empty in
            if empty { dismiss() }
        }
    }
}

private struct IdentityChangeBanner: View {
    let changes: [IdentityChange]
    let isWorking: Bool
    let error: String?
    let confirm: () -> Void

    private var title: String {
        guard let first = changes.first else { return "" }
        return changes.count == 1 ? String(localized: "\(first.name) 的加密身份变了") : String(localized: "\(first.name) 等 \(changes.count) 人的加密身份变了")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StatusTone.danger.color)
                Group {
                    if let error {
                        Text(error).foregroundStyle(StatusTone.danger.color)
                    } else {
                        Text("可能是换了手机或重装。确认前这里先不发，拿不准就当面或打电话问一句。").foregroundStyle(.beamSecondary)
                    }
                }
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            // 卡片里的按钮用普通样式，不另起一块玻璃。
            Button(action: confirm) {
                ZStack {
                    Text(changes.count > 1 ? String(localized: "逐个确认") : error == nil ? String(localized: "确认继续") : String(localized: "重试")).opacity(isWorking ? 0 : 1)
                    if isWorking { WaitingDots(size: 4.5) }
                }
            }
            .buttonStyle(.beamSoft)
            .controlSize(.small)
            .disabled(isWorking)
            .contentShape(Rectangle().inset(by: -8))
            .accessibilityIdentifier("identity-change-confirm")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .noticeCard()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// 气泡下面的一颗表情胶囊：表情 + 人数（多于一人才写）；自己点过的蓝底蓝边。
private struct ReactionCapsule: View {
    let reaction: ChatMessage.Reaction
    let isEnabled: Bool
    let action: () -> Void

    private var fill: Color { reaction.includesMe ? Color.accentColor.opacity(0.15) : Color.incomingBubble }
    private var border: Color { reaction.includesMe ? Color.accentColor : Color.primary.opacity(0.1) }
    private var countColor: Color { reaction.includesMe ? Color.accentColor : .beamSecondary }
    private var shortKey: String {
        reaction.key.count > 8 ? String(reaction.key.prefix(8)) + "…" : reaction.key // l10n: 不翻
    }
    private var label: String {
        reaction.includesMe
            ? String(localized: "\(reaction.key) \(reaction.count) 人，包括你")
            : String(localized: "\(reaction.key) \(reaction.count) 人")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                // 别的客户端能发任意长的文字当回应：只显示前 8 个字、一行，不把气泡撑出屏幕（Gemini 第二轮审查）。
                // 在字符串上截（按字符，不会把 emoji 截成半个）：ReactionFlow 按不限宽量尺寸，靠 frame 截不住。
                Text(shortKey)
                    .lineLimit(1)
                if reaction.count > 1 {
                    Text(String(reaction.count))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(countColor)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background(fill, in: Capsule())
            .overlay { Capsule().strokeBorder(border, lineWidth: 1) }
            // 胶囊 28 高：上下各补 8 到 44 好点（第二轮审查），看着、排版都不变。
            .verticalHitPadding(8)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
        .accessibilityHint(reaction.includesMe ? String(localized: "撤掉你的回应") : String(localized: "也回应这个"))
    }
}

/// 表情回应的折行排布：一行放不下就换行，每行按 `alignment` 靠左或靠右（自己的消息靠右）。
private struct ReactionFlow: Layout {
    var alignment: HorizontalAlignment
    var spacing: CGFloat

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(_ subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size: CGSize = subviews[index].sizeThatFits(.unspecified)
            let gap: CGFloat = current.items.isEmpty ? 0 : spacing
            if !current.items.isEmpty, current.width + gap + size.width > maxWidth {
                rows.append(current)
                current = Row()
            }
            let added: CGFloat = current.items.isEmpty ? size.width : spacing + size.width
            current.items.append((index, size))
            current.width += added
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let all = rows(subviews, maxWidth: proposal.width ?? .infinity)
        var width: CGFloat = 0
        var height: CGFloat = 0
        for (i, row) in all.enumerated() {
            width = max(width, row.width)
            height += row.height
            if i > 0 { height += spacing }
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y: CGFloat = bounds.minY
        for row in rows(subviews, maxWidth: bounds.width) {
            var x: CGFloat = alignment == .trailing ? bounds.maxX - row.width : bounds.minX
            for item in row.items {
                let top: CGFloat = y + (row.height - item.size.height) / 2
                subviews[item.index].place(at: CGPoint(x: x, y: top), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }
}
