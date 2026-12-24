import SwiftUI
import Testing
@testable import Beam

extension AppTests {
    /// Mac 主窗口：左边选谁、右边开什么。
    @Suite @MainActor struct MacNavigation {
        private func room(_ id: String, name: String = "小林") -> ChatRoute { .room(id: id, name: name, isDirect: true) }
        private func chat(_ route: ChatRoute) -> MacNavigator.Destination { .chat(ChatKey(route: route)) }

        /// 点的进输入框，键盘划的不抢焦点，回车再进。
        @Test func onlyClicksFocusTheComposer() {
            let navigator = MacNavigator()
            navigator.pick(chat(room("a")), byMouse: true)
            let first = navigator.composerFocus
            #expect(first > 0)
            navigator.pick(chat(room("b")), byMouse: false)
            #expect(navigator.composerFocus == 0)
            navigator.focusComposer()
            #expect(navigator.composerFocus > first)
            navigator.pick(.files, byMouse: true)
            #expect(navigator.composerFocus == 0)
        }

        /// 对方改了名还是同一个：不重新打开；系统给的 nil 不理。
        @Test func renamingKeepsTheSelection() {
            let navigator = MacNavigator()
            navigator.open(room("a"))
            navigator.path.append(RoomDetailsRoute(id: "a"))
            navigator.pick(chat(room("a", name: "林先生")), byMouse: true)
            navigator.pick(nil, byMouse: true)
            #expect(navigator.selection == chat(room("a")))
            #expect(navigator.path.count == 1)
        }

        /// 换聊天、再打开同一个（点通知）：右边都回到会话本身。
        @Test func openingGoesBackToTheConversation() {
            let navigator = MacNavigator()
            navigator.open(room("a"))
            navigator.path.append(RoomDetailsRoute(id: "a"))
            navigator.open(room("a"))
            #expect(navigator.path.isEmpty)
            navigator.path.append(RoomDetailsRoute(id: "a"))
            navigator.open(room("b"))
            #expect(navigator.path.isEmpty)
            #expect(navigator.selection == chat(room("b")))
        }

        /// 删聊天要等服务器：等的时候已经去看别的了，不能把别的关掉。
        @Test func leavingOnlyClosesThatChat() {
            let navigator = MacNavigator()
            navigator.open(room("b"))
            navigator.left(roomID: "a")
            #expect(navigator.selection == chat(room("b")))
            navigator.left(roomID: "b")
            #expect(navigator.selection == nil)
        }

        /// 管理房间不在列表里：走“我”。
        @Test func theServerConsoleOpensUnderMe() {
            let navigator = MacNavigator()
            navigator.open(.serverConsole(id: "admin"))
            #expect(navigator.selection == .me)
            #expect(navigator.path.count == 1)
        }

        /// 侧栏收着时要它做事：先展开。
        @Test func askingOpensTheSidebar() {
            let navigator = MacNavigator()
            navigator.columns = .detailOnly
            navigator.ask(.search)
            #expect(navigator.columns == .all)
            #expect(navigator.request == .search)
        }
    }
}
