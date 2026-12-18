import BeamCore
import CoreImage.CIFilterBuiltins
import SwiftUI

#if os(iOS)
/// “我”页顶栏（参考 WhatsApp 的“自己”页，用户 2026-12-18 定）：左边一颗玻璃圆按钮搜设置，
/// 右边一颗玻璃胶囊里放“我的二维码”和“编辑”。都悬浮在内容上面，不占地方（硬规则 3、4）。
struct MeTopBar: View {
    let isEnabled: Bool
    let onSearch: () -> Void
    let onShowQRCode: () -> Void
    let onEdit: () -> Void

    var body: some View {
        HStack {
            Button(action: onSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel("搜索设置")
            .accessibilityIdentifier("me-search")
            Spacer()
            HStack(spacing: 0) {
                Button(action: onShowQRCode) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 48, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("我的二维码")
                .accessibilityIdentifier("me-qr-code")
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 48, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("编辑昵称")
                .accessibilityIdentifier("me-edit")
            }
            .glassEffect(.regular.interactive(), in: Capsule())
            .disabled(!isEnabled)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    /// 停在顶上的名字左右要让出的宽度：右边胶囊 96 + 边距 16。
    static let reservedWidth: CGFloat = 112
}

// MARK: - 我的二维码

/// 我的二维码：别人用相机扫了打开 matrix.to 的页面看到我的账号（别的 Matrix 客户端也认），
/// 在 Beam 里“添加好友”填这个账号就能找我聊。下面两个小号玻璃胶囊：分享链接、拷贝账号（硬规则 19）。
struct MyQRCodeSheet: View {
    let userID: MatrixUserID
    let name: String
    let avatar: Data?

    @State private var copied = 0

    /// `https://matrix.to/#/@amy:example.com`：Matrix 通用的“找这个人”链接。
    private var link: URL {
        URL(string: "https://matrix.to/#/\(userID.description)")!
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 12) {
                        Avatar(name: name, image: avatar, size: 64)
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
                                .accessibilityLabel("我的账号二维码")
                        }
                        Text(userID.description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                    .background(Color.beamSurface, in: .beamCard)

                    Text("别人用相机扫一扫就能看到你的账号；在 Beam 里点“添加好友”填这个账号，就能和你开始加密聊天。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)

                    HStack(spacing: 12) {
                        ShareLink(item: link) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            Clipboard.copy(userID.description)
                            copied += 1
                        } label: {
                            Label(copied > 0 ? "已拷贝" : "拷贝账号", systemImage: copied > 0 ? "checkmark" : "doc.on.doc")
                        }
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .sensoryFeedback(.success, trigger: copied)
                }
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .background(Color.beamBackground)
            .navigationTitle("我的二维码")
            .navigationBarTitleDisplayMode(.inline)
        }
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
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).foregroundStyle(.primary)
                                        if let parent = item.parent {
                                            Text(parent).font(.footnote).foregroundStyle(.secondary)
                                        }
                                    }
                                } icon: {
                                    Image(systemName: item.systemImage).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("搜索设置")
            .navigationBarTitleDisplayMode(.inline)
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
