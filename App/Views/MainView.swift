import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 两个一级页面。文件不单独占一栏（用户 2026-12-25）：每个聊天的在它的聊天详情里看，“我的设备”的点顶上的名字看。
enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case chats, me

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chats: String(localized: "聊天")
        case .me: String(localized: "我")
        }
    }

    var systemImage: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .me: "person.crop.circle"
        }
    }
}

/// 登录后的主界面。iPhone / iPad 用底栏；Mac 用侧边栏。
struct MainView: View {
    @Environment(AppModel.self) private var app
    @State private var push = PushNotifications.shared
    @State private var lock = AppLock.shared
    /// 代码里要“聊天”栏直接进的会话（快捷入口进“我的设备”、点通知进会话）。消费后清零，避免切栏重放。
    @State private var openRequest: OpenRequest?
    /// 点的通知等了一阵列表里还是没有那个会话（退出了、被踢了）：不再等，回到聊天列表。
    @State private var pendingRoomExpired = false
    #if os(iOS)
    @Environment(\.colorScheme) private var colorScheme
    @State private var tab: AppSection = .chats
    /// “我”那一格用自己的头像（选中、没选中各一张），没画好之前用系统图标。
    @State private var meIcons: (normal: UIImage, selected: UIImage)?
    @State private var quickActions = QuickActionCenter.shared
    #else
    @State private var selection: AppSection? = .chats
    #endif

    var body: some View {
        sections
            // 点了通知：解锁以后、列表里有这个会话了再进（冷启动时列表还没出来）。
            // 看的是这个会话在不在列表里，不是列表有几项（退到后台期间新加入的会话，回来同步到了才出现，Codex 审查）。
            .onChange(of: PendingRoom(
                id: push.pendingRoomID, locked: lock.isLocked, expired: pendingRoomExpired,
                listed: push.pendingRoomID.map { id in app.rooms.contains { $0.id == id } } ?? false
            ), initial: true) {
                openPendingRoom()
            }
            // 回到前台的同步要一会儿：等 30 秒还没有这个会话才算了。
            .task(id: push.pendingRoomID) {
                pendingRoomExpired = false
                guard push.pendingRoomID != nil else { return }
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { pendingRoomExpired = true }
            }
            // 自己的另一台设备发来验证请求：在哪一页都弹出来问。
            .modifier(IncomingVerificationPrompt())
            // 注册后自动开好的恢复密码：在哪一栏都弹出来让用户存（以前只在聊天页弹）。
            .modifier(RecoverySetupPrompt())
            #if os(iOS)
            // 从系统分享菜单存进来的：问发给谁。
            .modifier(SharedItemsPrompt { open($0) })
            // 通话页盖在所有页面和面板上面，收起来是一颗浮标。
            .background { CallWindow(center: CallCenter.shared, isShown: CallCenter.shared.isShown, app: app) }
            #endif
            .topNotice(String(localized: "没打成"), message: Bindable(app).callNotice)
            // 系统相机扫好友二维码进来的：弹加好友确认。
            .modifier(ContactLinkPrompt { open($0) })
    }

    @ViewBuilder private var sections: some View {
        #if os(iOS)
        TabView(selection: $tab) {
            ForEach(AppSection.allCases) { section in
                Tab(value: section) {
                    SectionStack(section: section, openRequest: section == .chats ? $openRequest : .constant(nil))
                } label: {
                    tabLabel(section)
                }
            }
        }
        // 底栏不随滚动缩成一个小胶囊（用户 2026-12-18 定，所有项目都不要），一直完整显示。
        .tabBarMinimizeBehavior(.never)
        // 锁着时先不跳（Gemini 第二轮审查：别人长按图标点快捷入口，没解锁就把原来开着的会话换掉了），解锁后再跳。
        .onChange(of: QuickActionTrigger(token: quickActions.token, locked: lock.isLocked), initial: true) { _, trigger in
            guard !trigger.locked else { return }
            if quickActions.consumeRecent() == .sendToMyDevices {
                tab = .chats
                open(.myDevices)
            }
        }
        .background {
            TabIconPlayer(selection: tab)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        // 深浅模式切换也要重画（画出来的是图片，不会自己跟着变）。
        .task(id: TabAvatarKey(name: avatarName, userID: app.session?.userID.description, data: app.profile.avatar, colorScheme: colorScheme)) {
            meIcons = Self.renderMeIcons(name: avatarName, userID: app.session?.userID.description, data: app.profile.avatar, colorScheme: colorScheme)
        }
        #else
        NavigationSplitView {
            List(AppSection.allCases, selection: $selection) { section in
                NavigationLink(value: section) {
                    Label(section.title, systemImage: section.systemImage)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            let activeSection = selection ?? .chats
            SectionStack(section: activeSection, openRequest: activeSection == .chats ? $openRequest : .constant(nil))
                // 换一栏就回到那一栏的首页。
                .id(selection)
        }
        #endif
    }
}

/// 让某一栏直接进一个会话（`route` 是 nil：回到这一栏的首页）；`id` 每次加一，同一个会话再点一次通知也会重新进。
struct OpenRequest: Equatable {
    let route: ChatRoute?
    let id: Int
}

private struct PendingRoom: Equatable {
    let id: String?
    let locked: Bool
    let expired: Bool
    let listed: Bool
}

extension MainView {
    private func openPendingRoom() {
        guard let roomID = push.pendingRoomID, !lock.isLocked else { return }
        guard let room = app.rooms.first(where: { $0.id == roomID }) else {
            // 列表里还没有：等同步（见上面的 30 秒）；等过了还是没有（退出了、被踢了），回到聊天列表首页。
            if pendingRoomExpired {
                _ = push.consumePendingRoom()
                open(nil)
            }
            return
        }
        _ = push.consumePendingRoom()
        // 邀请：回到聊天列表首页（之前开着的会话也退出来），在列表里接受或拒绝。
        open(room.membership == .joined ? .room(id: room.id, name: room.name, isDirect: room.isDirect) : nil)
    }

    /// 切到“聊天”，进这个会话；nil 是回到聊天列表首页。
    private func open(_ route: ChatRoute?) {
        #if os(iOS)
        tab = .chats
        #else
        selection = .chats
        #endif
        openRequest = OpenRequest(route: route, id: (openRequest?.id ?? 0) + 1)
    }
}

#if os(iOS)
extension MainView {

    private var avatarName: String {
        app.pendingName ?? app.profile.displayName ?? app.session?.userID.localpart ?? ""
    }

    @ViewBuilder private func tabLabel(_ section: AppSection) -> some View {
        if section == .me, let meIcons {
            Label {
                Text(section.title)
            } icon: {
                // 底栏把图标当模板染色；照片要原样显示。
                Image(uiImage: tab == .me ? meIcons.selected : meIcons.normal)
                    .renderingMode(.original)
            }
        } else if let icon = section.motionIcon, let image = TabIconMotion.image(for: icon) {
            Label {
                Text(section.title)
            } icon: {
                Image(uiImage: image).renderingMode(.template)
            }
        } else {
            Label(section.title, systemImage: section.systemImage)
        }
    }

    /// 底栏图标的大小（和系统图标差不多高）。选中时外面加一圈强调色，像 Telegram 的。
    private static let meIconSize: CGFloat = 28

    private static func renderMeIcons(name: String, userID: String?, data: Data?, colorScheme: ColorScheme) -> (normal: UIImage, selected: UIImage)? {
        guard !name.isEmpty || data != nil else { return nil }
        func render(_ view: some View) -> UIImage? {
            // ImageRenderer 不继承界面的深浅模式，要自己传进去。
            let renderer = ImageRenderer(
                content: view.frame(width: meIconSize, height: meIconSize).environment(\.colorScheme, colorScheme))
            renderer.scale = 3
            return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
        }
        let normal = render(Avatar(name: name, image: data, size: meIconSize - 2, colorSeed: userID))
        let selected = render(
            ZStack {
                Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                Avatar(name: name, image: data, size: meIconSize - 7, colorSeed: userID)
            }
        )
        guard let normal, let selected else { return nil }
        return (normal, selected)
    }
}

private struct TabAvatarKey: Hashable {
    let name: String
    let userID: String?
    let data: Data?
    let colorScheme: ColorScheme
}

extension AppSection {
    /// 底栏里自己画的会动的图标（“我”是头像，没有）。
    var motionIcon: TabIconMotion.Icon? {
        switch self {
        case .chats: .chats
        case .me: nil
        }
    }
}

/// 换到“聊天”时播一下它的图标动画（见 `TabIconMotion`）。刚打开时不播；
/// 点的是已经选中的那格不播（选中没变，像苹果自家的 App）。
private struct TabIconPlayer: UIViewRepresentable {
    let selection: AppSection

    func makeUIView(context: Context) -> TabIconPlayerView {
        TabIconMotion.prewarm()
        return TabIconPlayerView()
    }

    func updateUIView(_ view: TabIconPlayerView, context: Context) {
        view.select(selection)
    }

    static func dismantleUIView(_ view: TabIconPlayerView, coordinator: ()) {
        view.motion.stop()
    }
}

private final class TabIconPlayerView: UIView {
    let motion = TabIconMotion()
    private var current: AppSection?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func select(_ section: AppSection) {
        guard section != current else { return }
        let isFirst = current == nil
        current = section
        motion.stop()
        guard !isFirst, let icon = section.motionIcon,
              let column = AppSection.allCases.firstIndex(of: section) else { return }
        // 等底栏换上选中态再开始。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.current == section, let window = self.window else { return }
            self.motion.play(icon, column: column, in: window)
        }
    }
}
#endif

/// 每一栏一个导航栈。代码里要进的页（新建私聊、接受邀请后直接进会话）也压进同一条路径，
/// 和点列表进去的走同一个 `navigationDestination(for:)`，不再混用 `(item:)`（混用时两条路叠在一起，返回会乱）。
private struct SectionStack: View {
    let section: AppSection
    @Binding var openRequest: OpenRequest?
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            SectionRoot(section: section)
        }
        .environment(\.openChat) { route in path.append(route) }
        .environment(\.openMeRoute) { route in path.append(route) }
        .environment(\.popToRoot) { path = NavigationPath() }
        .onChange(of: openRequest, initial: true) { _, request in
            guard let request else { return }
            path = request.route.map { NavigationPath([$0]) } ?? NavigationPath()
            openRequest = nil
        }
    }
}

extension EnvironmentValues {
    /// 从代码里打开一个会话（压进当前栏的导航路径）。
    @Entry var openChat: (ChatRoute) -> Void = { _ in }
    /// 从代码里推进“我”页的一页（搜设置选中的那项）。
    @Entry var openMeRoute: (MeRoute) -> Void = { _ in }
    /// 退回这一栏的首页（聊天详情里删了聊天、拉黑后，会话页也不用留）。
    @Entry var popToRoot: () -> Void = {}
}

private struct SectionRoot: View {
    let section: AppSection

    var body: some View {
        switch section {
        case .chats: ChatsView()
        case .me: MeView()
        }
    }
}

/// 新账号注册后引导开启通行密钥：在哪一栏都弹出来，点“稍后”收起。
private struct RecoverySetupPrompt: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var isShowing = false

    private struct NotificationAsk: Equatable {
        let isReady: Bool
        let hasChats: Bool
    }

    private var canAskForNotifications: Bool {
        app.roomsSettled && !isShowing && !app.presentsRecoverySetup
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: app.presentsRecoverySetup, initial: true) { _, presents in
                guard presents else { return }
                isShowing = true
                app.recoverySetupPresented()
            }
            .sheet(isPresented: $isShowing, onDismiss: { app.dismissRecoverySetup() }) {
                RecoveryKeySheet(isPresented: $isShowing)
            }
            // 通知权限：有了第一个聊天（或收到第一个邀请）才问，这时才看得出通知有什么用；不和开启通行密钥的面板
            // 撞在一起（docs/M4.md）。把账户 ID 给了别人、等人来加的，在“我的二维码”“添加好友”收起时问。
            .task(id: NotificationAsk(isReady: canAskForNotifications, hasChats: !app.rooms.isEmpty)) {
                guard canAskForNotifications else { return }
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, canAskForNotifications else { return }
                if app.rooms.isEmpty {
                    // 还没有聊天先不问；以前给过权限的照样要 token。
                    await PushNotifications.shared.refreshAuthorization()
                } else {
                    await PushNotifications.shared.requestAuthorizationIfNeeded()
                }
            }
    }
}

#if os(iOS)
/// 快捷入口的触发和锁的状态一起看：锁着时来的，解锁后再处理。
private struct QuickActionTrigger: Equatable {
    let token: Int
    let locked: Bool
}
#endif
