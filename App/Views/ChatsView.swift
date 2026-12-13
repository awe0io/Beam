import SwiftUI

enum ChatRoute: Hashable {
    /// 自己所有设备共用的私人会话，手机和电脑互传在这里。
    case myDevices
}

/// 聊天列表：顶部固定“我的设备”，右上角“+”系统菜单。
struct ChatsView: View {
    @State private var placeholder: PlaceholderFeature?

    var body: some View {
        List {
            Section {
                NavigationLink(value: ChatRoute.myDevices) {
                    MyDevicesRow()
                }
            }
            Section {
                ContentUnavailableView(
                    "还没有聊天",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("点右上角的 + 添加好友或新建群聊")
                )
                .listRowBackground(Color.clear)
            }
        }
        .beamGroupedList()
        .navigationTitle("聊天")
        .beamLargeTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("添加好友", systemImage: PlaceholderFeature.addFriend.systemImage) { placeholder = .addFriend }
                    Button("新建群聊", systemImage: PlaceholderFeature.newGroup.systemImage) { placeholder = .newGroup }
                    Divider()
                    Button("扫码登录电脑", systemImage: PlaceholderFeature.scanToSignIn.systemImage) { placeholder = .scanToSignIn }
                } label: {
                    Label("新建", systemImage: "plus")
                }
                .accessibilityIdentifier("chats-add")
            }
        }
        .navigationDestination(for: ChatRoute.self) { route in
            switch route {
            case .myDevices: MyDevicesConversationView()
            }
        }
        .sheet(item: $placeholder) { feature in
            PlaceholderSheet(feature: feature)
        }
    }
}

private struct MyDevicesRow: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.accentColor, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("我的设备")
                    .font(.body.weight(.semibold))
                Text("在自己的手机和电脑之间互传，原文件不压缩")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

/// “我的设备”会话。收发在 M1 接上，现在只有空状态。
private struct MyDevicesConversationView: View {
    var body: some View {
        EmptyState(
            title: "还没有互传过文件",
            systemImage: "arrow.left.arrow.right",
            message: "发到这里的照片和文件，自己的每台设备都能收到。收发功能下个版本开放。"
        )
        .background(Color.beamBackground)
        .navigationTitle("我的设备")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // 二级页面不显示底栏，系统跟着返回手势淡入淡出（硬规则 8）。
        .toolbarVisibility(.hidden, for: .tabBar)
        #endif
    }
}
