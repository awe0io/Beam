#if os(macOS)
import BeamCore
import SwiftUI

/// Mac 主界面：左边一直是聊天列表（最上面是“文件”“我”），右边是选中的会话或页面。
struct MacMainView: View {
    @Bindable var navigator: MacNavigator
    @Environment(AppModel.self) private var app
    @State private var lock = AppLock.shared

    var body: some View {
        NavigationSplitView(columnVisibility: $navigator.columns) {
            ChatsView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 400)
        } detail: {
            NavigationStack(path: $navigator.path) {
                ZStack { detail }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationDestination(for: RoomDetailsRoute.self) { route in
                        RoomDetailsView(roomID: route.id)
                    }
            }
            .topNotice(String(localized: "没成功"), message: $navigator.notice)
            .navigationSplitViewColumnWidth(min: 400, ideal: 740)
        }
        .environment(navigator)
        .environment(\.composerFocus, navigator.composerFocus)
        .environment(\.openChat) { route in navigator.open(route) }
        .environment(\.openMeRoute) { route in navigator.path.append(route) }
        .environment(\.leftRoom) { roomID in navigator.left(roomID: roomID) }
        .focusedSceneValue(\.macNavigator, lock.isLocked ? nil : navigator)
    }

    @ViewBuilder private var detail: some View {
        switch navigator.selection {
        case .files:
            FilesView()
        case .me:
            MeView()
        case .chat(let key):
            ConversationView(route: key.route, shelf: navigator.shelf)
                .id(key)
        case nil:
            EmptyState(
                title: app.rooms.isEmpty && app.roomsSettled ? String(localized: "还没有聊天") : String(localized: "还没打开聊天"),
                message: app.rooms.isEmpty && app.roomsSettled
                    ? String(localized: "点左边上面的“+”，加个好友或建个群。") : String(localized: "在左边点一个聊天。"),
                art: .chats
            )
            .upperThird()
            .navigationTitle(Text(verbatim: "Beam"))
        }
    }
}

/// 菜单栏和快捷键。没登录、锁着时都是灰的。
struct MacCommands: Commands {
    @FocusedValue(\.macNavigator) private var navigator

    var body: some Commands {
        // ⌘N 是加好友，不是再开一个一模一样的窗口：两个主窗口会抢着处理通知和验证请求。
        CommandGroup(replacing: .newItem) {
            Button("添加好友…") { navigator?.ask(.addFriend) }
                .keyboardShortcut("n")
                .disabled(navigator == nil)
            Button("新建群聊…") { navigator?.ask(.newGroup) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(navigator == nil)
        }
        CommandGroup(before: .appSettings) {
            Button("设置…") { navigator?.show(.me) }
                .keyboardShortcut(",")
                .disabled(navigator == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("搜索聊天") { navigator?.ask(.search) }
                .keyboardShortcut("f")
                .disabled(navigator == nil)
        }
        SidebarCommands()
        CommandMenu("前往") {
            Button("我的设备") { navigator?.open(.myDevices) }
                .keyboardShortcut("1")
                .disabled(navigator == nil)
            Button("文件") { navigator?.show(.files) }
                .keyboardShortcut("2")
                .disabled(navigator == nil)
        }
    }
}
#endif
