import BeamCore
import SwiftUI

/// 文件页：默认看“我的设备”里收发的照片和文件（自己设备之间互传的都在这）。
/// 只有两个入口（用户 2026-12-18 嫌原来的一排胶囊、一句说明、右上角聊天菜单太杂）：
/// 点标题“文件 ⌄”换一个聊天看（小标题写现在看的是哪个），右上角一个筛选菜单（`MediaBrowserView` 自己放）。
struct FilesView: View {
    @Environment(AppModel.self) private var app
    /// 现在看的聊天；nil 是“我的设备”。
    @State private var roomID: String?

    /// 能看照片和文件的聊天：已加入的，不含服务器管理房间（不加密，也不收发文件）。
    private var rooms: [RoomSummary] {
        app.rooms.filter { $0.membership == .joined && !$0.isServerConsole }
    }

    private var currentName: String {
        roomID.flatMap { id in rooms.first { $0.id == id }?.name } ?? String(localized: "我的设备")
    }

    var body: some View {
        MediaBrowserView(roomID: roomID)
            // 换聊天就重开一份（各自的附件时间线、筛选从“全部”开始）。
            .id(roomID ?? "my-devices")
            .navigationTitle("文件")
            .navigationSubtitle(currentName)
            // 和“聊天”一样的大标题，左右切栏时标题高度不跳（硬规则 4）。
            .beamLargeTitle()
            .toolbarTitleMenu {
                Picker("看哪个聊天", selection: $roomID) {
                    Label("我的设备", systemImage: "laptopcomputer.and.iphone").tag(String?.none)
                    ForEach(rooms) { room in
                        Text(room.name).tag(Optional(room.id))
                    }
                }
            }
            // 看的那个聊天没了（退出、被删）：回到“我的设备”。
            .onChange(of: rooms.map(\.id)) { _, ids in
                if let roomID, !ids.contains(roomID) { self.roomID = nil }
            }
            .sensoryFeedback(.selection, trigger: roomID)
    }
}
