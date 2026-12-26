import BeamCore
import CoreImage.CIFilterBuiltins
import SwiftUI

#if os(iOS)
/// “我”页顶栏（参考 WhatsApp 的“自己”页，用户 2026-12-18 定）：左上一颗玻璃圆按钮搜设置，
/// 右上一颗玻璃胶囊里放“我的二维码”和“编辑”。放进系统导航栏（不自己画、不藏导航栏）：
/// 藏着导航栏时推入二级页、右滑返回，返回键和标题会先往左跳一下再跟着页面走（2026-12-18 录屏逐帧看到的）。
struct MeToolbar: ToolbarContent {
    let isEnabled: Bool
    let onSearch: () -> Void
    let onShowQRCode: () -> Void
    let onEdit: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("搜索设置", systemImage: "magnifyingglass", action: onSearch)
                .accessibilityIdentifier("me-search")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("我的二维码", systemImage: "qrcode", action: onShowQRCode)
                .accessibilityIdentifier("me-qr-code")
                .disabled(!isEnabled)
            Button("编辑资料", systemImage: "pencil", action: onEdit)
                .accessibilityIdentifier("me-edit")
                .disabled(!isEnabled)
        }
    }

    /// 停在顶上的名字左右要让出的宽度：右边胶囊约 96 + 边距 16。
    static let reservedWidth: CGFloat = 112
}

/// 只裁上沿：左右和下面放开，内容照旧能滚到底栏下面。
struct TopEdgeClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - 1000, y: rect.minY, width: rect.width + 2000, height: rect.height + 1000))
    }
}

enum ScreenInsets {
    /// 窗口顶上的安全区（状态栏 / 灵动岛那一条，不含导航栏）。“我”页内容从这里开始排，
    /// 和原来藏着导航栏时屏幕上的位置一样，灵动岛头像的吸附位置就不用改。
    @MainActor static var top: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .safeAreaInsets.top
            ?? UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.windows.first?.safeAreaInsets.top }
                .first
            ?? 0
    }
}

// MARK: - 我的二维码

/// 我的二维码：beam.awe0.com 账号是通用链接（系统相机一扫直接进 Beam，没装的看到说明页），
/// 自托管账号是 matrix.to 链接（别的 Matrix 客户端也认）。下面两个小号玻璃胶囊：分享链接、拷贝账户 ID（硬规则 19）。
struct MyQRCodeSheet: View {
    let userID: MatrixUserID
    let name: String
    let avatar: Data?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var copied = 0

    /// 里面是现在的账户 ID：改了以后，以前发出去的就失效。
    private var link: URL { app.contactLink ?? userID.contactLink(username: nil) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 12) {
                        Avatar(name: name, image: avatar, size: 64, colorSeed: userID.description)
                        Text(name)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                        if let image = Self.qrImage(link.absoluteString) {
                            Image(decorative: image, scale: 1)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 200, height: 200)
                                .padding(12)
                                .background(Color.white, in: .rect(cornerRadius: Radius.small, style: .continuous))
                                .accessibilityLabel("我的二维码")
                        }
                        Text(app.handle(userID.description))
                            .font(.subheadline)
                            .foregroundStyle(.beamSecondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                    .background(Color.beamSurface, in: .beamCard)

                    Text(userID.isBeamServer
                         ? "别人用手机相机或 Beam 里的“扫一扫”扫它，就能和你开始加密聊天。"
                         : "别人在 Beam 里点“扫一扫”扫它，或者“添加好友”填你的账户 ID，就能和你开始加密聊天。")
                        .font(.footnote)
                        .foregroundStyle(.beamSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)

                    HStack(spacing: 12) {
                        ShareLink(item: link) { Text("分享") }
                        Button {
                            Clipboard.copy(app.accountIDs.address(userID.description))
                            copied += 1
                        } label: {
                            Text(copied > 0 ? "已拷贝" : "拷贝")
                        }
                        .accessibilityLabel(copied > 0 ? "已拷贝" : "拷贝账户 ID")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .copiedFeedback($copied)
                }
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .background(Color.beamBackground)
            .navigationTitle("我的二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        // 可能刚在另一台设备上改过：打开时再问一次，问到了二维码跟着换。
        .task { try? await app.accountIDs.refreshOwn() }
        // 刚把二维码给人看过，接下来就是等人来加：这时问通知权限，看得出有什么用。
        .onDisappear { Task { await PushNotifications.shared.requestAuthorizationIfNeeded() } }
        .presentationDetents([.large])
    }

    /// 放大时不插值，边缘保持清楚。
    private static func qrImage(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

#endif

// MARK: - 搜索设置

/// 搜到的一项设置点了去哪：推进一页、在“我”页里滚到那一行并闪一下、或者直接做那件事。
enum SettingsSearchTarget: Hashable {
    case route(MeRoute)
    case row(String)
    case scanToSignIn
    case serverConsole(id: String)
}

struct SettingsSearchItem: Identifiable, Hashable {
    let id: String
    let title: String
    /// 在哪一页里（“高级”里的写“高级”），首页的为 nil。
    var parent: String? = nil
    let systemImage: String
    /// 别的叫法，搜这些也能找到（比如“密码”找到“登录密码”）。
    var keywords: [String] = []
    let target: SettingsSearchTarget

    func matches(_ query: String) -> Bool {
        ([title] + keywords).contains { $0.localizedStandardContains(query) }
    }
}

#if os(iOS)
/// 搜设置：一打开就弹键盘；没输字时列出全部（像 WhatsApp），输了字只留对得上的。点一项先收起再去。
struct SettingsSearchSheet: View {
    let items: [SettingsSearchItem]
    let onSelect: (SettingsSearchTarget) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    private var results: [SettingsSearchItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? items : items.filter { $0.matches(text) }
    }

    var body: some View {
        NavigationStack {
            BeamForm {
                if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(results) { item in
                            Button {
                                dismiss()
                                onSelect(item.target)
                            } label: {
                                SettingsRowLabel(item.title, detail: item.parent, systemImage: item.systemImage)
                                    .foregroundStyle(Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            // 不用 .plain：系统的行按下会变灰，和首页一样。
                        }
                    }
                }
            }
            .navigationTitle("搜索设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("搜索"))
            .searchFocused($focused)
            .onAppear { focused = true }
        }
        .presentationDetents([.large])
    }
}

#endif

/// 从搜索跳过来的那一行闪一下淡蓝（蓝色表示选中、提醒，硬规则 21），1 秒后淡掉。
struct SearchHighlight: ViewModifier {
    let id: String
    let highlighted: String?

    func body(content: Content) -> some View {
        content
            .id(id)
            .background(highlighted == id ? Color.accentColor.opacity(0.18) : .clear)
            .animation(.easeInOut(duration: 0.3), value: highlighted)
    }
}

extension View {
    func searchHighlight(_ id: String, _ highlighted: String?) -> some View {
        modifier(SearchHighlight(id: id, highlighted: highlighted))
    }
}
