#if os(macOS)
import AppKit
import SwiftUI

/// Mac 主窗口的导航：左边选中了什么、右边推进到哪、菜单和快捷键要侧栏做的事（docs/DESIGN.md“Mac”）。每个主窗口一份。
@MainActor @Observable
final class MacNavigator {
    enum Destination: Hashable {
        case files, me
        case chat(ChatKey)
    }

    /// 要侧栏里做的事：面板、确认框、搜索框都挂在侧栏上。
    enum SidebarRequest: Equatable {
        case addFriend, newGroup, search
        /// 点了邀请通知：问接不接受。
        case invite(roomID: String)
    }

    private(set) var selection: Destination?
    /// 右边推进去的页（聊天详情、“我”的二级页）。
    var path = NavigationPath()
    /// 大于 0：这次是点开的，光标直接进输入框；每次要都不一样。键盘上下键划过来的是 0，焦点留在列表里接着划。
    private(set) var composerFocus = 0
    var columns: NavigationSplitViewVisibility = .all
    var request: SidebarRequest?
    /// 侧栏里的操作没成：说明显示在右边（侧栏太窄，会盖住搜索框）。
    var notice: String?
    let shelf = ConversationShelf()

    @ObservationIgnored private var focusRequests = 0

    /// 在列表里选了一行。列表重排、搜索把选中的那行筛掉时系统可能给 nil：不理，右边不变。
    func pick(_ destination: Destination?, byMouse: Bool) {
        guard let destination, destination != selection else { return }
        show(destination, focusesComposer: byMouse)
    }

    /// 从代码里打开一个会话（新建私聊、接受邀请、点通知、好友链接）。已经开着就退回到会话本身。
    func open(_ route: ChatRoute) {
        if case .serverConsole = route {
            // 管理房间不在聊天列表里，从“我 → 服务器管理”进，这里走同一条路。
            show(.me, focusesComposer: false)
            path.append(route)
        } else {
            show(.chat(ChatKey(route: route)), focusesComposer: true)
        }
    }

    func show(_ destination: Destination, focusesComposer: Bool = false) {
        // 选中和路径一起改：晚一拍会先闪一下上一个聊天的详情页。
        path = NavigationPath()
        selection = destination
        if focusesComposer { focusComposer() } else { composerFocus = 0 }
    }

    /// 列表里按了回车：光标进输入框。
    func focusComposer() {
        guard case .chat = selection else { return }
        focusRequests += 1
        composerFocus = focusRequests
    }

    /// 退出、删掉了一个聊天。删的时候可能已经去看别的了：只有还开着它才清空右边。
    func left(roomID: String) {
        shelf.discard(key: roomID)
        guard case .chat(let key) = selection, key.route.draftKey == roomID else { return }
        path = NavigationPath()
        selection = nil
        composerFocus = 0
    }

    func ask(_ request: SidebarRequest) {
        columns = .all
        self.request = request
    }

    static var isMouseEvent: Bool {
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .leftMouseUp: true
        default: false
        }
    }
}

/// 认会话只看是哪一个，不看名字：对方改了名，选中的那行不丢，右边也不重建。
struct ChatKey: Hashable {
    let route: ChatRoute

    static func == (a: ChatKey, b: ChatKey) -> Bool { a.route.draftKey == b.route.draftKey }
    func hash(into hasher: inout Hasher) { hasher.combine(route.draftKey) }
}

extension EnvironmentValues {
    /// 见 `MacNavigator.composerFocus`。
    @Entry var composerFocus = 0
}

extension FocusedValues {
    /// 最前面那个主窗口的导航；没登录、锁着时没有，菜单跟着变灰。
    @Entry var macNavigator: MacNavigator?
}
#endif
