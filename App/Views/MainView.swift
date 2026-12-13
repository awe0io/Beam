import SwiftUI

/// 三个一级页面。
enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case chats, files, me

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chats: "聊天"
        case .files: "文件"
        case .me: "我"
        }
    }

    var systemImage: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .files: "folder"
        case .me: "person.crop.circle"
        }
    }
}

/// 登录后的主界面。iPhone / iPad 用底栏，随滚动收放；Mac 用侧边栏。
struct MainView: View {
    #if os(iOS)
    @State private var tab: AppSection = .chats
    #else
    @State private var selection: AppSection? = .chats
    #endif

    var body: some View {
        sections
            // 自己的另一台设备发来验证请求：在哪一页都弹出来问。
            .modifier(IncomingVerificationPrompt())
    }

    @ViewBuilder private var sections: some View {
        #if os(iOS)
        TabView(selection: $tab) {
            ForEach(AppSection.allCases) { section in
                Tab(section.title, systemImage: section.systemImage, value: section) {
                    NavigationStack {
                        SectionRoot(section: section)
                    }
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        #else
        NavigationSplitView {
            List(AppSection.allCases, selection: $selection) { section in
                NavigationLink(value: section) {
                    Label(section.title, systemImage: section.systemImage)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            NavigationStack {
                SectionRoot(section: selection ?? .chats)
            }
            // 换一栏就回到那一栏的首页。
            .id(selection)
        }
        #endif
    }
}

private struct SectionRoot: View {
    let section: AppSection

    var body: some View {
        switch section {
        case .chats: ChatsView()
        case .files: FilesView()
        case .me: MeView()
        }
    }
}
