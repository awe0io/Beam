import SwiftUI
#if os(iOS)
import Symbols
import UIKit
#endif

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
    @Environment(AppModel.self) private var app
    @State private var tab: AppSection = .chats
    /// “我”那一格用自己的头像（选中、没选中各一张），没画好之前用系统图标。
    @State private var meIcons: (normal: UIImage, selected: UIImage)?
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
                Tab(value: section) {
                    NavigationStack {
                        SectionRoot(section: section)
                    }
                } label: {
                    tabLabel(section)
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .background {
            TabSymbolBounce(selection: tab)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .task(id: TabAvatarKey(name: avatarName, data: app.profile.avatar)) {
            meIcons = Self.renderMeIcons(name: avatarName, data: app.profile.avatar)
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
            NavigationStack {
                SectionRoot(section: selection ?? .chats)
            }
            // 换一栏就回到那一栏的首页。
            .id(selection)
        }
        #endif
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
        } else {
            Label(section.title, systemImage: section.systemImage)
        }
    }

    /// 底栏图标的大小（和系统图标差不多高）。选中时外面加一圈强调色，像 Telegram 的。
    private static let meIconSize: CGFloat = 28

    private static func renderMeIcons(name: String, data: Data?) -> (normal: UIImage, selected: UIImage)? {
        guard !name.isEmpty || data != nil else { return nil }
        func render(_ view: some View) -> UIImage? {
            let renderer = ImageRenderer(content: view.frame(width: meIconSize, height: meIconSize))
            renderer.scale = 3
            return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
        }
        let normal = render(Avatar(name: name, image: data, size: meIconSize - 2))
        let selected = render(
            ZStack {
                Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                Avatar(name: name, image: data, size: meIconSize - 7)
            }
        )
        guard let normal, let selected else { return nil }
        return (normal, selected)
    }
}

private struct TabAvatarKey: Hashable {
    let name: String
    let data: Data?
}

/// 底栏“聊天”“文件”被选中时图标弹一下（SF Symbols 的 bounce，矢量动画）。
///
/// SwiftUI 的 `Tab` 图标不吃 `.symbolEffect`（苹果开发者论坛 thread/822936），底栏是 UIKit 画的：
/// 这里在窗口里找到 UITabBar，把它里面的符号图标按横向位置分成一格一格，给选中那格的 UIImageView
/// 加 `addSymbolEffect(.bounce)`。只用公开接口；找不到（系统改了底栏结构）就什么都不做。
private struct TabSymbolBounce: UIViewRepresentable {
    let selection: AppSection

    func makeUIView(context: Context) -> TabSymbolBounceView { TabSymbolBounceView() }

    func updateUIView(_ view: TabSymbolBounceView, context: Context) {
        view.select(selection)
    }
}

private final class TabSymbolBounceView: UIView {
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
        // 刚打开时不弹；“我”是头像（不是符号），也不弹。
        guard !isFirst, !UIAccessibility.isReduceMotionEnabled,
              let index = [AppSection.chats, .files].firstIndex(of: section) else { return }
        // 等底栏换上选中态的图标再弹。
        DispatchQueue.main.async { [weak self] in self?.bounce(item: index) }
    }

    private func bounce(item index: Int) {
        guard let window, let tabBar = Self.tabBar(in: window) else { return }
        var columns: [(x: CGFloat, views: [UIImageView])] = []
        for view in Self.symbolImageViews(in: tabBar) {
            let x = view.convert(view.bounds, to: tabBar).midX
            if let column = columns.firstIndex(where: { abs($0.x - x) < 12 }) {
                columns[column].views.append(view)
            } else {
                columns.append((x, [view]))
            }
        }
        columns.sort { $0.x < $1.x }
        guard index < columns.count else { return }
        for view in columns[index].views {
            view.addSymbolEffect(.bounce)
        }
    }

    private static func tabBar(in view: UIView) -> UITabBar? {
        if let tabBar = view as? UITabBar, !tabBar.isHidden { return tabBar }
        for subview in view.subviews {
            if let found = tabBar(in: subview) { return found }
        }
        return nil
    }

    private static func symbolImageViews(in view: UIView) -> [UIImageView] {
        var found: [UIImageView] = []
        if let imageView = view as? UIImageView, imageView.image?.isSymbolImage == true { found.append(imageView) }
        for subview in view.subviews { found += symbolImageViews(in: subview) }
        return found
    }
}
#endif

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
