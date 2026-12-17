import BeamCore
import SwiftUI

/// 某个会话的“照片和文件”页（压进文件页的导航路径）。
struct MediaRoute: Hashable {
    let roomID: String
    let name: String
}

/// 文件页：先放“我的设备”里收发的照片和文件（自己设备之间互传的都在这）；
/// 别的聊天的在各自聊天详情的“照片和文件”里，右上角也能挑一个聊天直接看（#39 轻量版）。
struct FilesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openMedia) private var openMedia

    /// 能看照片和文件的聊天：已加入的，不含服务器管理房间（不加密，也不收发文件）。
    private var rooms: [RoomSummary] {
        app.rooms.filter { $0.membership == .joined && !$0.isServerConsole }
    }

    var body: some View {
        // 右上角的“挑一个聊天”只在有别的聊天时才有：没有时不提它（用户截图里说了右上角却什么也没有）。
        MediaBrowserView(roomID: nil, note: rooms.isEmpty
                         ? String(localized: "“我的设备”里收发的照片和文件。")
                         : String(localized: "“我的设备”里收发的。别的聊天的照片和文件，在右上角挑一个聊天看。"))
            .navigationTitle("文件")
            .beamLargeTitle()
            .toolbar {
                if !rooms.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            ForEach(rooms) { room in
                                Button(room.name) { openMedia(MediaRoute(roomID: room.id, name: room.name)) }
                            }
                        } label: {
                            Label("其他聊天的照片和文件", systemImage: "bubble.left.and.bubble.right")
                        }
                        .accessibilityIdentifier("files-other-chats")
                    }
                }
            }
            .navigationDestination(for: MediaRoute.self) { route in
                MediaBrowserView(roomID: route.roomID)
                    .navigationTitle(route.name)
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .hidesTabBarWithTransition()
            }
    }
}
