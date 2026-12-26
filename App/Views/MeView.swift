import BeamCore
import PhotosUI
import SwiftUI
import BeamMatrix
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// 自动下载别人发来的文件的时机。
/// “我 → 高级 → 发送已读回执”：只存这台设备（和“自动下载文件”一样），默认发。
enum ReadReceipts {
    static let key = "sendsReadReceipts"

    static var sendsPublicly: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}

enum AutoDownload: String, CaseIterable, Identifiable {
    case wifi, always, never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wifi: String(localized: "仅无线局域网")
        case .always: String(localized: "总是")
        case .never: String(localized: "从不")
        }
    }
}

/// “我”：顶部大头像、姓名和账号（像 Telegram 的设置页，用户 2026-12-13 要的），
/// 下面是“设置头像”、聊天记录备份状态卡片和分组列表。右上角“编辑”进编辑资料（姓名、账户 ID）。
///
/// 头像往上滚时被吸进灵动岛的动效移植自 Innei/Yohaku（它照 Telegram 的遮罩动画做的，见 `IslandAvatarView`）：
/// 不画假的灵动岛，头像本身被裁成吸进岛下沿的形状、变黑变糊，最后藏到真岛下面（用户 2026-12-13 定的）。
/// 页面结构沿用 stolyarenkoks/Dynamic-Island-SwiftUI-Demo（MIT）：没有系统导航栏，名字和账号是吊在顶上的分组头，
/// 往上滚时名字缩小停在顶上、账号淡出；滚到一半松手自动展开或收起。见 THIRD_PARTY_NOTICES.md。
struct MeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage("autoDownload") private var autoDownload: AutoDownload = .wifi
    @State private var isPickingAvatar = false
    @State private var pickedAvatar: PhotosPickerItem?
    @State private var isUploadingAvatar = false
    @State private var avatarError: String?
    @State private var isCheckingSignOut = false
    @State private var isScanningToSignIn = false
    /// 下载过的附件占的空间；nil 是还没算出来。
    @State private var attachmentCacheSize: Int64?
    @State private var isConfirmingCacheClear = false
    @State private var copiedAccount = 0
    @State private var isSearchingSettings = false
    @State private var isShowingQRCode = false
    /// 从搜索跳过来、要滚到并闪一下的那一行。
    @State private var scrollTarget: String?
    @State private var highlightedRow: String?
    @Environment(\.openChat) private var openChat
    @Environment(\.openMeRoute) private var openMeRoute
    /// 列表往上滚了多少（原位是 0，往下拉是负数）。
    @State private var offset: CGFloat = 0
    /// 列表能看到的高度（去掉状态栏、底栏）。
    @State private var visibleHeight: CGFloat = 0
    #if os(iOS)
    /// 交给 UIKit 画的头像图（照片或首字母），头像或姓名变了才重画。
    @State private var avatarImage: UIImage?
    #endif

    private enum Metrics {
        static let avatarSize: CGFloat = 100
        static let avatarTopPadding: CGFloat = 8
        /// 头像上面再空出的高度。Telegram 的遮罩是一个固定在屏幕上、中心离顶 126pt 的圆，头像得从它下面滚上来，
        /// 正好对齐时才开始吸。原来头像中心只有 120pt（16 Pro：安全区 62 + 8 + 50），一滚遮罩就把头像上沿切掉一截
        /// （用户反馈“上半部分一帧缩小”）。加 14 后 16 Pro 是 134、14 Pro 是 131，都在遮罩下面。
        static let avatarExtraTop: CGFloat = 14
        /// 滚动停在这个范围里就自动展开或收起头部：覆盖头像那一整段，过一半收起，不到一半展开。
        /// （原来只到 80，停在 80～122 之间不吸，没有灵动岛的机型头像还半透明地停着。）
        static let snapRange: CGFloat = collapseDistance
        /// 头像那一段的高度：往上滚这么多，名字正好吊到顶上（完全收起）。
        static let collapseDistance: CGFloat = avatarExtraTop + avatarSize + avatarTopPadding
    }

    private static let avatarID = "avatar"
    private static let headerID = "header"

    private var displayName: String {
        app.pendingName ?? app.profile.displayName ?? app.session?.userID.localpart ?? ""
    }

    var body: some View {
        ZStack(alignment: .top) {
            scrollView
                #if os(iOS)
                // 系统导航栏留着（推入、返回的转场照系统的），内容却照旧从状态栏下面开始排，不让到导航栏下面：
                // 屏幕上的位置和原来藏着导航栏时一样，灵动岛头像吸附、名字停在两边按钮中间都不变。
                .padding(.top, ScreenInsets.top)
                .ignoresSafeArea(.container, edges: .top)
                #endif
        }
        .background(Color.beamBackground)
        #if os(iOS)
        // 标题留着给返回菜单和旁白用，显示上拿掉（名字在页面里，往上滚时停在顶上）。
        .navigationTitle("我")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar { toolbar }
        .sheet(isPresented: $isSearchingSettings) {
            SettingsSearchSheet(items: searchItems) { openSearchResult($0) }
        }
        .sheet(isPresented: $isShowingQRCode) {
            if let session = app.session {
                MyQRCodeSheet(userID: session.userID, name: displayName, avatar: app.profile.avatar)
            }
        }
        #else
        .navigationTitle("我")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { editButton }
        }
        #endif
        #if os(iOS)
        // 深浅模式切换也要重画；ImageRenderer 不继承界面的深浅模式，要自己传进去。
        .task(id: AvatarKey(name: displayName, userID: app.session?.userID.description, data: app.profile.avatar, colorScheme: colorScheme)) {
            let renderer = ImageRenderer(
                content: Avatar(name: displayName, image: app.profile.avatar, size: Metrics.avatarSize, colorSeed: app.session?.userID.description)
                    .environment(\.colorScheme, colorScheme))
            renderer.scale = 3
            avatarImage = renderer.uiImage
        }
        #endif
        // 每次回到“我”页重新算一次（看过的附件会变多）。
        .task(id: app.chat == nil) { attachmentCacheSize = await app.chat?.attachmentCacheSize() }
        .onAppear { Task { attachmentCacheSize = await app.chat?.attachmentCacheSize() } }
        #if os(iOS)
        .sheet(isPresented: $isScanningToSignIn) {
            ScanToSignInView { roomID, name in
                openChat(.room(id: roomID, name: name, isDirect: true))
            }
        }
        .task(id: app.chat == nil) { await app.refreshQRLoginSupport() }
        #endif
        // 进“我”页顺手再问一次管理房间（断网时没问成、刚被设成管理员）。
        .task(id: app.chat == nil) { await app.checkServerConsole() }
        .task(id: app.session?.userID) { await app.refreshAppleLink() }
        .task(id: app.session?.userID) { await app.refreshEmail() }
        #if os(iOS)
        .photosPicker(isPresented: $isPickingAvatar, selection: $pickedAvatar, matching: .images)
        .onChange(of: pickedAvatar) { _, item in
            guard let item else { return }
            pickedAvatar = nil
            upload(item)
        }
        #endif
        // “我 → 服务器管理”打开的管理房间。
        .navigationDestination(for: ChatRoute.self) { route in
            ConversationView(route: route)
        }
        .navigationDestination(for: MeRoute.self) { route in
            switch route {
            case .profile:
                ProfileEditView()
            case .accountID:
                AccountIDView()
            case .privacyAndSecurity:
                PrivacyAndSecurityView()
            case .appLock:
                PrivacyAndSecurityView(highlightAppLock: true)
            case .blockedUsers:
                BlockedUsersView()
            case .devices:
                DevicesView()
            case .password:
                ChangePasswordView()
            case .email:
                EmailAccountView()
            case .apple:
                #if os(iOS)
                AppleAccountView()
                #else
                EmptyView()
                #endif
            case .recoveryKey:
                RecoveryKeyView()
                    .hidesTabBarWithTransition()
            case .advanced:
                AdvancedView()
            case .acknowledgements:
                AcknowledgementsView()
            case .deactivate:
                DeactivateAccountView()
            }
        }
    }

    // MARK: 滚动带动的参数（原项目 ProfileViewModel 的算法）

    @ScaledMetric(relativeTo: .headline) private var collapsedTitleMetric: CGFloat = 18
    @ScaledMetric(relativeTo: .title) private var expandedTitleMetric: CGFloat = 30
    @ScaledMetric(relativeTo: .footnote) private var collapsedSubtitleMetric: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var expandedSubtitleMetric: CGFloat = 16

    /// 0…100：头部收起了多少。往下拉时是负数。
    private var percentage: CGFloat { min(offset, Metrics.avatarSize) }

    private var headerOpacity: CGFloat { min(1 - percentage / 100, 1) }
    private var titleFontSize: CGFloat {
        let lo = min(collapsedTitleMetric, 22)
        let hi = max(lo, min(expandedTitleMetric, 40))
        return interpolate(lo, hi)
    }
    private var subtitleFontSize: CGFloat {
        let lo = min(collapsedSubtitleMetric, 17)
        let hi = max(lo, min(expandedSubtitleMetric, 22))
        return interpolate(lo, hi)
    }
    private var headerBottomPadding: CGFloat { interpolate(0, 18) }
    /// 展开 16（和页面边距一样），收起 88（让出右上角“编辑”）。
    #if os(iOS)
    private static let reservedTopWidth = MeToolbar.reservedWidth
    #else
    private static let reservedTopWidth: CGFloat = 88
    #endif
    private var headerHorizontalPadding: CGFloat { 16 + Self.reservedTopWidth - interpolate(16, Self.reservedTopWidth) }

    private func interpolate(_ minValue: CGFloat, _ maxValue: CGFloat) -> CGFloat {
        let value = minValue + (maxValue - minValue) * ((100 - percentage) / 100)
        return min(max(value, minValue), maxValue)
    }

    // MARK: 列表

    private var scrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    avatarTapArea
                        .id(Self.avatarID)
                    Section {
                        rows
                    } header: {
                        header
                            .id(Self.headerID)
                    }
                }
                // 内容不够长时也要能完全收起：至少比可见高度多出头像那一段。不然最多只能往上滚一点，
                // 停下来正好落在“自动收起”的范围里，收起要滚到的位置又够不着，就卡在头像吸了一半、
                // 上下都滑不动的样子（用户 2026-12-14 录屏：停在约 45pt，内容只比屏幕长这么多）。
                .frame(minHeight: visibleHeight + Metrics.collapseDistance, alignment: .top)
            }
            .scrollIndicators(.hidden)
            #if os(iOS)
            // 导航栏底下不糊：停在顶上的名字就在导航栏那一条里，糊了看不清。
            .scrollEdgeEffectHidden(true, for: .top)
            #endif
            // 可见高度和滚动位置一起读。上一版单独读可见高度，补高度没生效（用户第二段录屏：往上滚到底
            // 还是只能停在约 45pt，然后慢慢弹回展开）；可见高度本身不变，回调很可能一次都没来。
            // 和滚动位置放在一起，滚动一变就一起送来。
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    visibleHeight: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
                )
            } action: { _, metrics in
                offset = metrics.offset
                if metrics.visibleHeight != visibleHeight { visibleHeight = metrics.visibleHeight }
            }
            // 第一次滚动之前也要有：按列表自己的尺寸先算一个（比真实可见高度大一点也没关系，只是底下多空一点）。
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if visibleHeight == 0 { visibleHeight = height }
            }
            // 搜设置选了首页的一行：滚过去，闪一下再淡掉。
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(target, anchor: .center) }
                highlightedRow = target
                scrollTarget = nil
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    if highlightedRow == target { highlightedRow = nil }
                }
            }
            .onScrollPhaseChange { _, phase in
                // 停在半截就自动展开或收起，不会卡在头像半大不小的样子。
                guard phase == .idle, offset > 0, offset < Metrics.snapRange else { return }
                let collapse = offset > Metrics.snapRange / 2
                withAnimation(reduceMotion ? nil : .default) {
                    proxy.scrollTo(collapse ? Self.headerID : Self.avatarID, anchor: .top)
                }
            }
        }
        #if os(iOS)
        // 往上滚的内容到列表上沿就裁掉。导航栏留着以后系统不再替我们裁，卡片会从停在顶上的名字上面冒出来，
        // 叠在状态栏的时间上（用户 2026-12-22 录屏，build 625）。头像挂在整页最上层，不受影响。
        .clipShape(TopEdgeClip())
        #endif
        // 列表从头像上沿开始，往上滚的内容不会盖到状态栏和灵动岛那一块（那里留给头像和粘连）。
        .padding(.top, Metrics.avatarTopPadding)
    }

    /// 列表最上面的头像，点了换头像。头像图由 `IslandAvatarView` 挂在页面最上层画，往上滚时吸进灵动岛。
    @ViewBuilder private var avatarTapArea: some View {
        Group {
            #if os(iOS)
            IslandAvatar(image: avatarImage)
            #else
            Avatar(name: displayName, image: app.profile.avatar, size: Metrics.avatarSize, colorSeed: app.session?.userID.description)
            #endif
        }
        .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
        .contentShape(Circle())
        // 换头像目前只有 iPhone / iPad 有（Mac 上还没接选图），Mac 上点了不做事，也不当按钮读。
        #if os(iOS)
        .onTapGesture {
            guard !isUploadingAvatar, app.chat != nil else { return }
            isPickingAvatar = true
        }
        .accessibilityElement()
        .accessibilityLabel(app.profile.avatar == nil ? String(localized: "设置头像") : String(localized: "更换头像"))
        .accessibilityAddTraits(.isButton)
        #else
        .accessibilityElement()
        .accessibilityLabel("头像")
        #endif
        .frame(maxWidth: .infinity)
        .padding(.top, Metrics.avatarExtraTop)
        .padding(.bottom, Metrics.avatarTopPadding)
    }

    /// 吊在顶上的名字和账号：往上滚时名字缩到导航栏标题大小、停在顶上，账号淡出。
    private var header: some View {
        VStack(spacing: 4) {
            Text(displayName)
                .font(.system(size: titleFontSize, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if let session = app.session {
                // 点一下拷贝账号（加好友时发给对方）；长按还能分享。
                Button {
                    Clipboard.copy(app.accountIDs.address(session.userID.description))
                    copiedAccount += 1
                } label: {
                    Text(copiedAccount > 0 ? String(localized: "已拷贝账户 ID") : app.handle(session.userID.description))
                        .font(.system(size: subtitleFontSize))
                        .foregroundStyle(copiedAccount > 0 ? StatusTone.success.color : .beamSecondary)
                        .lineLimit(1)
                        // 一行小字只有十几点高：上下补到 44 好点（第二轮审查），排版不变。
                        .verticalHitPadding(14)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("拷贝账户 ID", systemImage: "doc.on.doc") { Clipboard.copy(app.accountIDs.address(session.userID.description)) }
                    ShareLink(item: app.accountIDs.address(session.userID.description)) { Label("分享账户 ID", systemImage: "square.and.arrow.up") }
                    Button("修改账户 ID", systemImage: "pencil") { openMeRoute(.accountID) }
                }
                .opacity(headerOpacity)
                .accessibilityLabel("账户 ID \(app.handle(session.userID.description))")
                .accessibilityHint("拷贝账户 ID")
                .copiedFeedback($copiedAccount)
            }
            // 新姓名没传到服务器：连上网后会自动重试，点“重试”马上再来一次。
            if app.nameSyncFailed {
                RetryNote(message: String(localized: "新姓名还没同步")) { Task { await app.pushPendingName() } }
                    .opacity(headerOpacity)
            }
        }
        .padding(.bottom, headerBottomPadding)
        // 停在顶上时左右让出“编辑”按钮的位置；展开时头部在按钮下面，账号不用挤在中间那一小段（#39）。
        .padding(.horizontal, headerHorizontalPadding)
        .frame(maxWidth: .infinity)
        .background(Color.beamBackground)
    }

    #if os(iOS)
    /// 顶栏：系统导航栏里左边搜设置，右边一颗胶囊放“我的二维码”和“编辑”（参考 WhatsApp）。
    private var toolbar: some ToolbarContent {
        MeToolbar(isEnabled: app.chat != nil && app.session != nil) {
            isSearchingSettings = true
        } onShowQRCode: {
            isShowingQRCode = true
        } onEdit: {
            openMeRoute(.profile)
        }
    }

    /// 能搜到的设置：首页上的每一行，加上“隐私和安全”“高级”里的几项。条件和首页一致（没有的行不列）。
    private var searchItems: [SettingsSearchItem] {
        let privacy = String(localized: "隐私和安全")
        var items: [SettingsSearchItem] = [
            SettingsSearchItem(id: "avatar", title: String(localized: "更换头像"), systemImage: "camera",
                               keywords: [String(localized: "头像")], target: .row("avatar")),
            SettingsSearchItem(id: "name", title: String(localized: "姓名"), parent: String(localized: "编辑资料"), systemImage: "person",
                               keywords: [String(localized: "改名"), String(localized: "昵称"), String(localized: "用户名")],
                               target: .route(.profile)),
            SettingsSearchItem(id: "accountID", title: String(localized: "账户 ID"), parent: String(localized: "编辑资料"), systemImage: "at",
                               keywords: [String(localized: "用户名"), String(localized: "改名")], target: .route(.accountID)),
            SettingsSearchItem(id: "privacyAndSecurity", title: privacy, systemImage: "lock.shield",
                               keywords: [String(localized: "安全"), String(localized: "隐私")], target: .route(.privacyAndSecurity)),
            SettingsSearchItem(id: "blocked", title: String(localized: "已屏蔽的用户"), parent: privacy, systemImage: "nosign",
                               keywords: [String(localized: "拉黑"), String(localized: "屏蔽")], target: .route(.blockedUsers)),
            SettingsSearchItem(id: "appLock", title: AppLock.method.lockTitle, parent: privacy, systemImage: AppLock.method.systemImage,
                               keywords: [String(localized: "锁"), String(localized: "应用锁")], target: .route(.appLock)),
            SettingsSearchItem(id: "recovery", title: String(localized: "通行密钥"), parent: privacy, systemImage: "key",
                               keywords: [String(localized: "恢复"), String(localized: "备份"), String(localized: "恢复密码")],
                               target: .route(.recoveryKey)),
            SettingsSearchItem(id: "password", title: String(localized: "登录密码"), parent: privacy, systemImage: "lock.rotation",
                               keywords: [String(localized: "密码")], target: .route(.password)),
        ]
        if app.boundEmail != nil {
            items.append(SettingsSearchItem(id: "email", title: String(localized: "邮箱登录"), parent: privacy, systemImage: "envelope",
                                            keywords: [String(localized: "换邮箱"), String(localized: "邮箱"), "Email"], target: .route(.email)))
        }
        if showsApple {
            items.append(SettingsSearchItem(id: "apple", title: String(localized: "Apple 登录"), parent: privacy, systemImage: "apple.logo",
                                            keywords: [String(localized: "苹果"), "Apple ID"], target: .route(.apple)))
        }
        items.append(SettingsSearchItem(id: "devices", title: String(localized: "已登录的设备"), systemImage: "laptopcomputer.and.iphone",
                                        keywords: [String(localized: "设备")], target: .route(.devices)))
        items.append(SettingsSearchItem(id: "scan", title: String(localized: "扫一扫"), systemImage: "qrcode.viewfinder",
                                        keywords: [String(localized: "电脑"), String(localized: "扫码"), String(localized: "加好友")],
                                        target: .scanToSignIn))
        if PushNotifications.isSupported {
            items.append(SettingsSearchItem(id: "notifications", title: String(localized: "通知"), systemImage: "bell",
                                            keywords: [String(localized: "推送")], target: .row("notifications")))
        }
        items += [
            SettingsSearchItem(id: "appearance", title: String(localized: "外观"), systemImage: "circle.lefthalf.filled",
                               keywords: [String(localized: "深色"), String(localized: "浅色")], target: .row("appearance")),
            SettingsSearchItem(id: "autoDownload", title: String(localized: "自动下载文件"), systemImage: "arrow.down.circle",
                               keywords: [String(localized: "下载")], target: .row("autoDownload")),
            SettingsSearchItem(id: "cache", title: String(localized: "附件缓存"), systemImage: "internaldrive",
                               keywords: [String(localized: "缓存"), String(localized: "空间")], target: .row("attachmentCache")),
        ]
        if let console = app.serverConsole {
            items.append(SettingsSearchItem(id: "console", title: String(localized: "服务器管理"), systemImage: "server.rack",
                                            keywords: [String(localized: "邀请码")], target: .serverConsole(id: console.id)))
        }
        let advanced = String(localized: "高级")
        items += [
            SettingsSearchItem(id: "advanced", title: advanced, systemImage: "gearshape", target: .route(.advanced)),
            SettingsSearchItem(id: "receipts", title: String(localized: "发送已读回执"), parent: advanced, systemImage: "checkmark.message",
                               keywords: [String(localized: "已读")], target: .route(.advanced)),
            SettingsSearchItem(id: "privacy", title: String(localized: "隐私政策"), parent: advanced, systemImage: "hand.raised.square",
                               target: .route(.advanced)),
            SettingsSearchItem(id: "terms", title: String(localized: "用户协议"), parent: advanced, systemImage: "doc.text",
                               target: .route(.advanced)),
            SettingsSearchItem(id: "acknowledgements", title: String(localized: "开源致谢"), parent: advanced, systemImage: "heart",
                               target: .route(.acknowledgements)),
            SettingsSearchItem(id: "signOut", title: String(localized: "退出登录"), systemImage: "rectangle.portrait.and.arrow.right",
                               target: .row("signOut")),
            SettingsSearchItem(id: "deactivate", title: String(localized: "注销账号"), systemImage: "person.crop.circle.badge.xmark",
                               keywords: [String(localized: "删除账号")], target: .route(.deactivate)),
        ]
        return items
    }

    private func openSearchResult(_ target: SettingsSearchTarget) {
        // 等搜索面板收起再走，推页和滚动都不跟面板的收起动画抢。
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            switch target {
            case .route(let route): openMeRoute(route)
            case .row(let id): scrollTarget = id
            case .scanToSignIn: isScanningToSignIn = true
            case .serverConsole(let id): openChat(.serverConsole(id: id))
            }
        }
    }
    #endif

    private var editButton: some View {
        Button("编辑") { openMeRoute(.profile) }
            #if os(iOS)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            #endif
            .disabled(app.chat == nil)
    }

    private var attachmentCacheLabel: some View {
        SettingsRowLabel(String(localized: "附件缓存"), systemImage: "internaldrive")
    }

    private var rows: some View {
        // 分组之间空 24（docs/DESIGN.md“间距、布局、圆角”）。
        VStack(alignment: .leading, spacing: 24) {
            #if os(iOS)
            VStack(alignment: .leading, spacing: 8) {
                MeGroup {
                    Button {
                        isPickingAvatar = true
                    } label: {
                        MeRow {
                            Label {
                                Text(app.profile.avatar == nil ? String(localized: "设置头像") : String(localized: "更换头像"))
                            } icon: {
                                Image(systemName: "camera").frame(width: 28)
                            }
                            .foregroundStyle(.tint)
                        } trailing: {
                            if isUploadingAvatar { WaitingDots().foregroundStyle(.beamSecondary) }
                        }
                    }
                    .buttonStyle(MeRowButtonStyle())
                    .disabled(isUploadingAvatar || app.chat == nil)
                    .searchHighlight("avatar", highlightedRow)
                }
                if let avatarError {
                    Text(avatarError)
                        .font(.footnote)
                        .foregroundStyle(Color.beamDanger)
                        .padding(.horizontal, 16)
                }
            }
            #endif

            // 按用途分组：隐私和安全、设备与扫码、日常设置、其他（参考 Telegram 设置页层级）。
            MeGroup {
                NavigationLink(value: MeRoute.privacyAndSecurity) {
                    MeRow { SettingsRowLabel(String(localized: "隐私和安全"), systemImage: "lock.shield") } trailing: {
                        privacyAlertBadge
                        MeChevron()
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .accessibilityIdentifier("me-privacy-and-security")
                MeDivider()
                NavigationLink(value: MeRoute.devices) {
                    MeRow { SettingsRowLabel(String(localized: "已登录的设备"), systemImage: "laptopcomputer.and.iphone") } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
                #if os(iOS)
                MeDivider()
                // 扫一扫：好友的二维码加好友；电脑登录码要服务器支持（自己 GET auth_metadata 探测，见 docs/M2.md §1.2）。
                Button { isScanningToSignIn = true } label: {
                    MeRow { SettingsRowLabel(String(localized: "扫一扫"), systemImage: "qrcode.viewfinder") } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
                .accessibilityIdentifier("me-scan-to-sign-in")
                #endif
            }

            MeGroup {
                // iPhone 上只有签名包有（免签包没有 App Group，收不到）；Mac 上走本地通知。
                if PushNotifications.isSupported {
                    NotificationsRow()
                        .searchHighlight("notifications", highlightedRow)
                    MeDivider()
                }
                // 常用设置放在“我”首页，单选用系统菜单、改了立即生效（硬规则 1、5、10）。
                MeMenuRow(
                    title: String(localized: "外观"), systemImage: "circle.lefthalf.filled", value: appearance.title,
                    selection: $appearance
                ) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .accessibilityIdentifier("me-appearance")
                .searchHighlight("appearance", highlightedRow)
                MeDivider()
                MeMenuRow(
                    title: String(localized: "自动下载文件"), systemImage: "arrow.down.circle", value: autoDownload.title,
                    selection: $autoDownload
                ) {
                    ForEach(AutoDownload.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .searchHighlight("autoDownload", highlightedRow)
                MeDivider()
                // 没东西可清（还没算出来的 nil 也算，不先弹出“清理”确认框，#67）时是一行普通的字，不能点；
                // 不用 .disabled：那样整行连图标一起变灰，像坏了（2026-12-18 录屏）。
                Group {
                    if app.chat != nil, let attachmentCacheSize, attachmentCacheSize > 0 {
                        Button { isConfirmingCacheClear = true } label: {
                            MeRow { attachmentCacheLabel } trailing: {
                                Text(FileSize.string(bytes: attachmentCacheSize))
                                    .foregroundStyle(.beamSecondary)
                                    .monospacedDigit()
                            }
                        }
                        .buttonStyle(MeRowButtonStyle())
                        .accessibilityHint("清理下载过的原文件")
                        .confirmationDialog("清理附件缓存？", isPresented: $isConfirmingCacheClear, titleVisibility: .visible) {
                            Button("清理", role: .destructive) {
                                Task {
                                    await app.chat?.clearAttachmentCache()
                                    self.attachmentCacheSize = await app.chat?.attachmentCacheSize()
                                }
                            }
                        } message: {
                            Text("删掉下载过的原文件，聊天记录不受影响，再点开会重新下。")
                        }
                    } else {
                        MeRow { attachmentCacheLabel } trailing: {
                            if attachmentCacheSize == 0 {
                                Text("空").foregroundStyle(.beamSecondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .searchHighlight("attachmentCache", highlightedRow)
            }

            MeGroup {
                if let console = app.serverConsole {
                    NavigationLink(value: ChatRoute.serverConsole(id: console.id)) {
                        MeRow {
                            SettingsRowLabel(String(localized: "服务器管理"), systemImage: "server.rack")
                        } trailing: {
                            if console.unreadCount > 0 {
                                Text("\(console.unreadCount) 条新通知")
                                    .monospacedDigit()
                                    .foregroundStyle(Color.accentColor)
                            }
                            MeChevron()
                        }
                    }
                    .buttonStyle(MeRowButtonStyle())
                    .accessibilityIdentifier("me-server-console")
                    MeDivider()
                }
                NavigationLink(value: MeRoute.advanced) {
                    MeRow { SettingsRowLabel(String(localized: "高级"), systemImage: "gearshape") } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
            }

            MeGroup {
                // 先让服务器作废这台设备的令牌，再清钥匙串；等服务器时行尾三个小点。
                // 先看退出会不会丢聊天记录（最后一台设备又没开恢复密码），会丢就红字确认。
                Button(role: .destructive) {
                    isCheckingSignOut = true
                } label: {
                    MeRow {
                        Text("退出登录").foregroundStyle(Color.beamDanger)
                    } trailing: {
                        if app.isSigningOut || isCheckingSignOut || app.isChangingRecovery { WaitingDots().foregroundStyle(.beamSecondary) }
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .searchHighlight("signOut", highlightedRow)
                // 正在换恢复密码时不能退：服务器换好了旧的就作废，新的还没交到用户手上（#69）。
                .disabled(app.isSigningOut || isCheckingSignOut || app.isChangingRecovery)
                .signOut($isCheckingSignOut)
                MeDivider(inset: 20)
                // 上架要求 App 内能注销（#49）。放在退出登录下面，同样红字。
                NavigationLink(value: MeRoute.deactivate) {
                    MeRow { Text("注销账号").foregroundStyle(Color.beamDanger) } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
                .disabled(app.isSigningOut || app.isChangingRecovery)
                .accessibilityIdentifier("me-deactivate")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 32)
        .readingWidth(ReadingWidth.page)
    }

    #if os(iOS)
    /// 头像缩到 512 再传（头像不是互传的文件，可以压）。
    private func upload(_ item: PhotosPickerItem) {
        guard let chat = app.chat else { return }
        isUploadingAvatar = true
        avatarError = nil
        Task {
            defer { isUploadingAvatar = false }
            do {
                guard
                    let data = try await item.loadTransferable(type: Data.self),
                    let jpeg = await AvatarImage.jpeg(from: data)
                else {
                    avatarError = String(localized: "这张图片读不出来，换一张试试")
                    return
                }
                try await chat.setAvatar(jpeg, mimeType: "image/jpeg")
            } catch {
                avatarError = error.userMessage
            }
        }
    }
    #endif

    /// 服务器开了苹果登录、这个包签上了才有这一行。
    private var showsApple: Bool { AppleSignIn.isSupported && app.appleLinked != nil }

    /// 只有在通行密钥未开启、待保存或待恢复时在“隐私和安全”行尾给一句简短提醒；正常时不啰嗦。
    @ViewBuilder private var privacyAlertBadge: some View {
        if app.unsavedRecoveryKey != nil {
            Text("待保存").foregroundStyle(Color.beamDanger)
        } else if PasskeyService.isSupported && app.recovery == .enabled && app.passkeyState == .outdated {
            Text("通行密钥已过期").foregroundStyle(Color.beamDanger)
        } else if app.recovery == .needsRecoveryKey {
            Text("待恢复").foregroundStyle(StatusTone.progress.color)
        } else if app.recovery == .disabled
                    || (PasskeyService.isSupported && app.recovery == .enabled && app.passkeyState == .none) {
            Text("未设通行密钥").foregroundStyle(StatusTone.progress.color)
        }
    }
}

extension View {
    /// 退出登录：`isRequested` 变成 true 就先看退出会不会丢聊天记录（看的时候一直是 true，行尾能放三个小点），
    /// 不会丢直接退，会丢就从这一行弹出来红字确认。
    func signOut(_ isRequested: Binding<Bool>) -> some View {
        modifier(SignOutFlow(isRequested: isRequested))
    }
}

private struct SignOutFlow: ViewModifier {
    @Binding var isRequested: Bool
    @Environment(AppModel.self) private var app
    @State private var warning: SignOutRisk?

    func body(content: Content) -> some View {
        content
            .onChange(of: isRequested) { _, requested in
                guard requested else { return }
                Task {
                    let risk = await app.signOutRisk()
                    isRequested = false
                    if risk == .none {
                        await app.signOut()
                    } else {
                        warning = risk
                    }
                }
            }
            .confirmationDialog(
                String(localized: "退出登录？"),
                isPresented: Binding(get: { warning != nil }, set: { if !$0 { warning = nil } }),
                titleVisibility: .visible,
                presenting: warning
            ) { _ in
                Button("仍然退出", role: .destructive) { Task { await app.signOut() } }
            } message: { risk in
                Text(Self.message(risk))
            }
    }

    private static func message(_ risk: SignOutRisk) -> String {
        switch risk {
        case .losesHistory: String(localized: "这是你最后一台登录着的设备，又还没开启通行密钥。退出后以前的消息将无法恢复。")
        case .noRecovery: String(localized: "你还没用通行密钥保存聊天备份。别的设备不一定有这台的所有消息钥匙，退出后部分历史记录可能看不到了。先去“隐私和安全 → 通行密钥”开启再退更稳妥。")
        case .unsavedRecoveryKey: String(localized: "通行密钥还没保存完成。退出后换设备将无法恢复以前的消息，先去“隐私和安全 → 通行密钥”完成保存再退出。")
        case .backupNotUploaded: String(localized: "这台设备上还有一些聊天钥匙没传到服务器（可能是没网）。现在退出，最近的一些消息以后可能解不开。连上网等一会儿再退更稳妥。")
        case .unknown, .none: String(localized: "现在连不上服务器，不确定通行密钥和其他设备的状态。没开启通行密钥的话，退出后可能看不到以前的消息。")
        }
    }
}

/// 列表滚到哪、能看到多高。
private struct ScrollMetrics: Equatable {
    var offset: CGFloat
    var visibleHeight: CGFloat
}

/// “我 → 通知”：系统设置里给没给通知权限。没问过就点一下问；关着就去系统设置里开。
private struct NotificationsRow: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var push = PushNotifications.shared
    #if os(macOS)
    @State private var macLifecycle = MacAppLifecycle.shared
    #endif

    private var refreshKey: Bool {
        #if os(iOS)
        scenePhase == .active
        #else
        macLifecycle.isAppActive
        #endif
    }

    var body: some View {
        Button(action: open) {
            MeRow { SettingsRowLabel("通知", systemImage: "bell.badge") } trailing: {
                Text(push.isAllowed ? "已开启" : "未开启")
                    .foregroundStyle(push.isAllowed ? Color.beamSuccess : Color.accentColor)
                MeChevron()
            }
        }
        .buttonStyle(MeRowButtonStyle())
        .accessibilityIdentifier("me-notifications")
        // 从系统设置回来时状态可能变了。
        .task(id: refreshKey) {
            guard refreshKey else { return }
            await push.refreshAuthorization()
            push.registerIfAllowed()
        }
    }

    private func open() {
        if push.authorization == .notDetermined {
            Task { await push.requestAuthorizationIfNeeded() }
        } else {
            #if os(iOS)
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                openURL(url)
            }
            #else
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                openURL(url)
            }
            #endif
        }
    }
}

/// 头像图重画的依据。
private struct AvatarKey: Hashable {
    let name: String
    let userID: String?
    let data: Data?
    let colorScheme: ColorScheme
}

#if os(iOS)
enum AvatarImage {
    /// 读图片、缩到最长边 512（按拍摄方向转好）、转 JPEG。读不出来、宽高是 0 的返回 nil。
    /// 在后台线程用 ImageIO 直接解码成小图，不把整张原图（4800 万像素）解进内存，也不卡主线程（#67）。
    nonisolated static func jpeg(from data: Data, maxSide: Int = 512) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  image.width > 0, image.height > 0 else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            return CGImageDestinationFinalize(destination) ? output as Data : nil
        }.value
    }
}
#endif

enum MeRoute: Hashable {
    case profile, accountID, privacyAndSecurity, appLock, blockedUsers, devices, email, password, apple, recoveryKey, advanced, acknowledgements, deactivate
}

/// “开源致谢”列的项目，和仓库里的 THIRD_PARTY_NOTICES.md 对应（有的许可要求注明作者并附链接）。
private struct Acknowledgement: Identifiable {
    let what: String
    let who: String
    let license: String
    let url: URL
    var id: String { what }

    static let all = [
        Acknowledgement(what: String(localized: "聊天和加密"), who: "matrix-rust-sdk", license: "Apache-2.0",
                        url: URL(string: "https://github.com/matrix-org/matrix-rust-sdk")!),
        Acknowledgement(what: String(localized: "matrix-rust-sdk 的 Swift 包"), who: "matrix-rust-components-swift", license: "Apache-2.0",
                        url: URL(string: "https://github.com/awe0io/matrix-rust-components-swift")!),
        Acknowledgement(what: String(localized: "语音和视频通话"), who: "WebRTC", license: "BSD-3-Clause",
                        url: URL(string: "https://github.com/stasel/WebRTC")!),
        Acknowledgement(what: String(localized: "验证表情的中文名"), who: String(localized: "Matrix 规范"), license: "Apache-2.0",
                        url: URL(string: "https://github.com/matrix-org/matrix-spec")!),
        Acknowledgement(what: String(localized: "欢迎页的玻璃开场"), who: "Jiaxu Li / GlassIntroKit", license: "Apache-2.0",
                        url: URL(string: "https://github.com/Jiaxu-Li/GlassIntroKit")!),
        Acknowledgement(what: String(localized: "头像吸进灵动岛"), who: "Innei / Yohaku", license: String(localized: "参照 Telegram iOS"),
                        url: URL(string: "https://github.com/Innei/Yohaku")!),
        Acknowledgement(what: String(localized: "“我”页头部结构"), who: "Konstantin Stolyarenko", license: "MIT",
                        url: URL(string: "https://github.com/stolyarenkoks/Dynamic-Island-SwiftUI-Demo")!),
        Acknowledgement(what: String(localized: "扫码读取的做法"), who: "Element X iOS", license: String(localized: "参考做法"),
                        url: URL(string: "https://github.com/element-hq/element-x-ios")!),
    ]
}

/// 服务器地址、版本这类懂的人才看的东西。
private struct AdvancedView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(ReadReceipts.key) private var sendsReadReceipts = true

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return String(localized: "\(version)（\(build)）")
    }

    var body: some View {
        MePage(String(localized: "高级")) {
            MeSection {
                MeRow { SettingsRowLabel(String(localized: "发送已读回执"), systemImage: "checkmark.message") } trailing: {
                    Toggle("发送已读回执", isOn: $sendsReadReceipts).labelsHidden()
                }
            } footer: {
                Text("关掉后，别人不知道你读没读过他的消息；你自己的几台设备照样同步哪些读过了。")
            }

            MeSection {
                NavigationLink {
                    LegalDocumentView(document: .privacy)
                        .hidesTabBarWithTransition()
                } label: {
                    MeRow { SettingsRowLabel(String(localized: "隐私政策"), systemImage: "hand.raised.square") } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
                MeDivider()
                NavigationLink {
                    LegalDocumentView(document: .terms)
                        .hidesTabBarWithTransition()
                } label: {
                    MeRow { SettingsRowLabel(String(localized: "用户协议"), systemImage: "doc.text") } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
                MeDivider()
                NavigationLink(value: MeRoute.acknowledgements) {
                    MeRow { SettingsRowLabel(String(localized: "开源致谢"), systemImage: "heart") } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
            }

            MeSection {
                if let session = app.session {
                    valueRow(String(localized: "服务器"), session.homeserver.absoluteString, systemImage: "server.rack")
                    MeDivider()
                }
                valueRow(String(localized: "版本"), appVersion, systemImage: "info.circle")
                MeDivider()
                valueRow("Matrix SDK", String(MatrixSDKInfo.gitSHA.prefix(7)), systemImage: "shippingbox")
            }
        }
    }

    /// 行尾只是一个值、点不了的行，值能长按选中拷贝。
    private func valueRow(_ title: String, _ value: String, systemImage: String) -> some View {
        MeRow { SettingsRowLabel(title, systemImage: systemImage) } trailing: {
            Text(value)
                .foregroundStyle(.beamSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

/// “高级 → 开源致谢”：用到、参考过的开源项目，点一行打开它的仓库。
private struct AcknowledgementsView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        MePage(String(localized: "开源致谢")) {
            MeSection {
                ForEach(Acknowledgement.all) { item in
                    if item.id != Acknowledgement.all.first?.id { MeDivider(inset: 20) }
                    Button { openURL(item.url) } label: {
                        MeRow {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.what)
                                Text(verbatim: "\(item.who) · \(item.license)")
                                    .font(.footnote)
                                    .foregroundStyle(.beamSecondary)
                            }
                        } trailing: {
                            MeChevron()
                        }
                    }
                    .buttonStyle(MeRowButtonStyle())
                    .accessibilityAddTraits(.isLink)
                }
            } footer: {
                Text("Beam 以 GPL-3.0 开源。完整声明见仓库里的 THIRD_PARTY_NOTICES.md。")
            }

            MeSection {
                NavigationLink {
                    LicenseTextView()
                        .hidesTabBarWithTransition()
                } label: {
                    MeRow { Text("许可全文") } trailing: { MeChevron() }
                }
                .buttonStyle(MeRowButtonStyle())
            }
        }
    }
}

/// Apache-2.0、WebRTC 的许可全文和各家的 NOTICE（许可要求随 App 一起给到用户，只放链接不够）。
private struct LicenseTextView: View {
    private static let text: String = {
        guard let url = Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "txt") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()

    var body: some View {
        ScrollView {
            Text(verbatim: Self.text)
                .font(.footnote)
                .textSelection(.enabled)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .background(Color.beamBackground)
        .navigationTitle("许可全文")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// 已屏蔽的用户，可以取消屏蔽。
struct BlockedUsersView: View {
    @Environment(AppModel.self) private var app
    @State private var users: [String]?
    /// 正在取消屏蔽的人：等服务器确认了才从列表里去掉。
    @State private var unblocking: Set<String> = []
    /// 姓名（问不到的先写账户 ID）。
    @State private var names: [String: String] = [:]
    /// 点了名字，看他的主页。
    @State private var shown: ContactLinkTarget?
    /// 名单没读到（断网、服务器没回）：说清楚、给重试，不当成“没有屏蔽任何用户”。
    @State private var loadError: String?
    @State private var error: String?

    var body: some View {
        MePage(String(localized: "已屏蔽的用户")) {
            if let users, users.isEmpty {
                ContentUnavailableView(
                    String(localized: "没有屏蔽任何用户"), systemImage: "nosign",
                    description: Text("在聊天详情里能拉黑对方，之后收不到这个人的消息和邀请。"))
                    .padding(.top, 48)
            } else if users == nil, let loadError {
                failed(loadError)
            } else {
                list
            }
        }
        .task { await load() }
        .sheet(item: $shown) { target in
            PersonSheet(address: target.address, canChat: false, open: { _ in })
        }
        .topNotice(String(localized: "没成功"), message: $error)
    }

    @ViewBuilder private var list: some View {
        if let users {
            MeSection {
                ForEach(users, id: \.self) { user in
                    if user != users.first { MeDivider(inset: 20) }
                    MeRow {
                        Button {
                            shown = MatrixUserID(user).map { ContactLinkTarget(address: .account($0)) }
                        } label: {
                            Text(names[user] ?? app.handle(user))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .verticalHitPadding(12)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("看对方主页")
                    } trailing: {
                        Button { unblock(user) } label: {
                            ZStack {
                                Text("取消屏蔽").opacity(unblocking.contains(user) ? 0 : 1)
                                if unblocking.contains(user) { WaitingDots(size: 4.5) }
                            }
                        }
                        .buttonStyle(.beamSoft)
                        .controlSize(.small)
                        .disabled(unblocking.contains(user))
                        .accessibilityLabel("取消屏蔽 \(names[user] ?? app.handle(user))")
                    }
                }
            } footer: {
                Text("取消屏蔽后，对方可以再给你发消息和邀请。以前的消息不会回来。")
            }
        } else {
            MeSection {
                SkeletonRows(count: 2)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        MeSection {
            MeRow { StatusCard(tone: .danger, title: String(localized: "没读到屏蔽名单"), detail: message) } trailing: { EmptyView() }
            MeDivider(inset: 20)
            Button {
                loadError = nil
                Task { await load() }
            } label: {
                MeRow { Text("重试").foregroundStyle(Color.accentColor) } trailing: { EmptyView() }
            }
            .buttonStyle(MeRowButtonStyle())
        }
    }

    private func load() async {
        do {
            guard let chat = app.chat else { throw ChatServiceError.unavailable }
            let blocked = try await chat.blockedUsers()
            users = blocked
            loadError = nil
            for id in blocked {
                guard !Task.isCancelled, let user = MatrixUserID(id) else { continue }
                if let name = try? await chat.displayName(of: user) { names[id] = name }
            }
        } catch is CancellationError {
        } catch {
            loadError = error.userMessage
        }
    }

    private func unblock(_ user: String) {
        guard let chat = app.chat, !unblocking.contains(user) else { return }
        unblocking.insert(user)
        Task {
            defer { unblocking.remove(user) }
            do {
                try await chat.unblock(userID: user)
                users?.removeAll { $0 == user }
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
