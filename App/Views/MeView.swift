import BeamCore
import PhotosUI
import SwiftUI
#if os(iOS)
import UIKit
// 官方预编译的 Matrix SDK 只有 iOS 版本，只有 iOS 目标链接 BeamMatrix。
import BeamMatrix
#endif

/// 自动下载别人发来的文件的时机。
enum AutoDownload: String, CaseIterable, Identifiable {
    case wifi, always, never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wifi: "仅无线局域网"
        case .always: "总是"
        case .never: "从不"
        }
    }
}

/// “我”：顶部大头像、昵称和账号（像 Telegram 的设置页，用户 2026-12-13 要的），
/// 下面是“设置头像”、聊天记录备份状态卡片和分组列表。右上角“编辑”改昵称。
struct MeView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("autoDownload") private var autoDownload: AutoDownload = .wifi
    @State private var isEditingName = false
    @State private var isPickingAvatar = false
    @State private var pickedAvatar: PhotosPickerItem?
    @State private var isUploadingAvatar = false
    @State private var avatarError: String?
    /// 头部头像占位在屏幕上的位置、列表滚了多少：用来让头像跟着滚动缩进灵动岛。
    @State private var avatarSlotMinY: CGFloat?
    @State private var scrollOffset: CGFloat = 0

    private static let avatarSize: CGFloat = 104

    private var displayName: String {
        app.profile.displayName ?? app.session?.userID.localpart ?? ""
    }

    var body: some View {
        Form {
            Section {
                header
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }

            #if os(iOS)
            Section {
                Button {
                    isPickingAvatar = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "camera")
                            .frame(width: 30)
                        Text(app.profile.avatar == nil ? "设置头像" : "更换头像")
                        Spacer()
                        if isUploadingAvatar { ProgressView() }
                    }
                }
                .disabled(isUploadingAvatar || app.chat == nil)
            } footer: {
                if let avatarError {
                    Text(avatarError).foregroundStyle(.red)
                }
            }
            #endif

            Section {
                backupCard
            }

            Section {
                NavigationLink(value: MeRoute.devices) {
                    SettingsRowLabel("已登录的设备", systemImage: "laptopcomputer.and.iphone", color: .orange)
                }
                NavigationLink(value: MeRoute.recoveryKey) {
                    SettingsRowLabel("聊天恢复密码", systemImage: "key.fill", color: .blue)
                }
            }

            Section {
                // 单选用系统菜单，改了就生效（硬规则 1、10）。
                Picker(selection: $autoDownload) {
                    ForEach(AutoDownload.allCases) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    SettingsRowLabel("自动下载文件", systemImage: "arrow.down.circle.fill", color: .green)
                }
                .pickerStyle(.menu)
                NavigationLink(value: MeRoute.advanced) {
                    SettingsRowLabel("高级", systemImage: "gearshape.fill", color: .gray)
                }
            }

            Section {
                // 先让服务器作废这台设备的令牌，再清钥匙串；等服务器时就地转圈。
                Button(role: .destructive) {
                    Task { await app.signOut() }
                } label: {
                    HStack {
                        Text("退出登录")
                        Spacer()
                        if app.isSigningOut {
                            ProgressView()
                        }
                    }
                }
                .disabled(app.isSigningOut)
            }
        }
        .formStyle(.grouped)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
            scrollOffset = offset
        }
        .overlay { islandAvatar }
        .navigationTitle("我")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            // 头部已经有大头像和名字，导航栏不写标题（用户不要名字再出现在导航栏里）。
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 1, height: 1)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("编辑") { isEditingName = true }
                    .disabled(app.chat == nil)
            }
        }
        .sheet(isPresented: $isEditingName) {
            EditNameSheet(original: displayName)
        }
        #if os(iOS)
        .photosPicker(isPresented: $isPickingAvatar, selection: $pickedAvatar, matching: .images)
        .onChange(of: pickedAvatar) { _, item in
            guard let item else { return }
            pickedAvatar = nil
            upload(item)
        }
        #endif
        .navigationDestination(for: MeRoute.self) { route in
            switch route {
            case .devices:
                MePlaceholderPage(
                    title: "已登录的设备",
                    systemImage: "laptopcomputer.and.iphone",
                    message: "登录了这个账号的手机和电脑会列在这里，可以确认是本人设备，或让丢失的设备退出。"
                )
            case .recoveryKey:
                MePlaceholderPage(
                    title: "聊天恢复密码",
                    systemImage: "key",
                    message: "换手机或重装后，用它找回以前的聊天记录。登录后会引导你保存。"
                )
            case .advanced:
                AdvancedView()
            }
        }
    }

    /// 居中的大头像（点了换头像）、昵称、账号。
    private var header: some View {
        VStack(spacing: 10) {
            // 头像本身画在整页的浮层里（能飞出列表、缩进灵动岛），这里只占位置、报告位置。
            Color.clear
                .frame(width: Self.avatarSize, height: Self.avatarSize)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { avatarSlotMinY = $0 }
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text(displayName)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                if let session = app.session {
                    Text(session.userID.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
    }

    // MARK: 头像缩进灵动岛（照 Telegram）

    /// 窗口顶部安全区（不含导航栏）。有灵动岛的机型 ≥ 51（14 Pro 起 59 / 62）。
    private var windowTopInset: CGFloat {
        #if os(iOS)
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .safeAreaInsets.top ?? 0
        #else
        0
        #endif
    }

    private var hasIsland: Bool { windowTopInset >= 51 }

    /// 灵动岛中心离屏幕顶 29.5pt（岛顶 11pt、高 37pt；用户 16 Pro 录屏量出来约 31pt）。没有岛就是屏幕顶。
    private var islandCenterY: CGFloat { hasIsland ? 29.5 : 0 }

    /// 头像中心滚到这个高度之前一直是原大小：这时头像上沿正好碰到导航栏，之后才边缩边进岛。
    private var shrinkStartY: CGFloat { islandCenterY + Self.avatarSize }

    /// 头像中心现在在屏幕上的高度（跟着列表滚动 1:1 走）。
    private var avatarCenterY: CGFloat? {
        avatarSlotMinY.map { $0 + Self.avatarSize / 2 }
    }

    /// 0：还没碰到导航栏，原大小；1：中心正好到灵动岛中心，完全融进去。
    private var islandProgress: CGFloat {
        guard let center = avatarCenterY else { return 0 }
        let span = shrinkStartY - islandCenterY
        return min(1, max(0, (shrinkStartY - center) / span))
    }

    /// 往上滚：头像先跟着内容原样往上走；上沿碰到导航栏后边缩小边往灵动岛走，最后一段变黑、变糊，
    /// 同时和灵动岛之间拉出一条黑色的“粘连”（metaball），到岛中心时整个融进去。没有岛的机型缩小淡出。
    /// 往下拉：头像稍微放大。只有在原位附近能点（点了换头像）。
    @ViewBuilder private var islandAvatar: some View {
        if let center = avatarCenterY {
            GeometryReader { proxy in
                let t = islandProgress
                let stretch = 1 + min(0.12, max(0, -scrollOffset) / 500)
                let endScale: CGFloat = 36 / Self.avatarSize
                let scale = t > 0 ? 1 - t * (1 - endScale) : stretch
                let diameter = Self.avatarSize * scale
                let originY = proxy.frame(in: .global).minY
                let localCenter = CGPoint(x: proxy.size.width / 2, y: center - originY)
                let darkness = hasIsland ? min(1, max(0, (t - 0.7) / 0.3)) : 0
                ZStack {
                    if hasIsland, t > 0.55 {
                        IslandGoo(
                            islandCenter: CGPoint(x: proxy.size.width / 2, y: islandCenterY - originY),
                            avatarCenter: localCenter,
                            avatarDiameter: diameter
                        )
                        .opacity(min(1, (t - 0.55) / 0.2))
                        .allowsHitTesting(false)
                    }
                    Button {
                        isPickingAvatar = true
                    } label: {
                        Avatar(name: displayName, image: app.profile.avatar, size: Self.avatarSize)
                            .overlay {
                                if isUploadingAvatar {
                                    Circle().fill(.black.opacity(0.35))
                                    ProgressView().tint(.white)
                                }
                            }
                            .overlay { Circle().fill(.black.opacity(darkness)) }
                            .blur(radius: hasIsland ? max(0, t - 0.8) * 20 : 0)
                    }
                    .buttonStyle(.plain)
                    .disabled(isUploadingAvatar || app.chat == nil)
                    .accessibilityLabel(app.profile.avatar == nil ? "设置头像" : "更换头像")
                    .scaleEffect(scale)
                    .opacity(t >= 1 ? 0 : (hasIsland ? 1 : 1 - t))
                    .allowsHitTesting(t < 0.1)
                    .position(localCenter)
                }
            }
            .ignoresSafeArea()
        }
    }

    #if os(iOS)
    /// 头像缩到 512 再传（头像不是互传的文件，可以压）。
    private func upload(_ item: PhotosPickerItem) {
        guard let chat = app.chat else { return }
        isUploadingAvatar = true
        avatarError = nil
        Task {
            defer { isUploadingAvatar = false }
            do {
                guard
                    let data = try await item.loadTransferable(type: Data.self),
                    let jpeg = AvatarImage.jpeg(from: data)
                else {
                    avatarError = "这张图片读不出来，换一张试试"
                    return
                }
                try await chat.setAvatar(jpeg, mimeType: "image/jpeg")
            } catch {
                avatarError = error.localizedDescription
            }
        }
    }
    #endif

    @ViewBuilder private var backupCard: some View {
        switch app.keyBackup {
        case .enabled:
            StatusCard(tone: .success, title: "聊天记录已备份", detail: "换手机或重装后，用聊天恢复密码就能找回。")
        case .disabled:
            StatusCard(tone: .danger, title: "聊天记录未备份", detail: "换手机或重装后会看不到以前的消息，去设置聊天恢复密码。")
        case .unknown:
            StatusCard(tone: .neutral, title: "聊天记录备份还没接入", detail: "接入后换手机或重装也能找回以前的消息。")
        }
    }
}

/// 设置列表的一行：系统设置那样的彩色小方块图标 + 名字。
private struct SettingsRowLabel: View {
    let title: String
    let systemImage: String
    let color: Color

    init(_ title: String, systemImage: String, color: Color) {
        self.title = title
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

/// 改昵称：改了就保存（硬规则 10），关掉 Sheet 或按键盘上的“完成”时提交。
private struct EditNameSheet: View {
    let original: String

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("昵称", text: $name)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { dismiss() }
                } footer: {
                    Text("别人在聊天里看到的名字。")
                }
            }
            .navigationTitle("昵称")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .onAppear {
            name = original
            focused = true
        }
        .onDisappear(perform: save)
        #if os(iOS)
        .presentationDetents([.medium])
        #else
        .frame(minWidth: 380, minHeight: 200)
        #endif
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != original, let chat = app.chat else { return }
        Task { try? await chat.setDisplayName(trimmed) }
    }
}

#if os(iOS)
enum AvatarImage {
    /// 读图片、缩到最长边 512、转 JPEG。读不出来返回 nil。
    static func jpeg(from data: Data, maxSide: CGFloat = 512) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}
#endif

enum MeRoute: Hashable {
    case devices, recoveryKey, advanced
}

private struct MePlaceholderPage: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        EmptyState(title: title, systemImage: systemImage, message: message)
            .background(Color.beamBackground)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .hidesTabBarWithTransition()
    }
}

/// 服务器地址、版本这类懂的人才看的东西。
private struct AdvancedView: View {
    @Environment(AppModel.self) private var app

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version)（\(build)）"
    }

    var body: some View {
        Form {
            Section {
                if let session = app.session {
                    LabeledContent("服务器", value: session.homeserver.absoluteString)
                        .textSelection(.enabled)
                }
                LabeledContent("版本", value: appVersion)
                    .monospacedDigit()
                #if os(iOS)
                LabeledContent("Matrix SDK", value: String(MatrixSDKInfo.gitSHA.prefix(7)))
                    .monospaced()
                #endif
            }
        }
        .formStyle(.grouped)
        .navigationTitle("高级")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .hidesTabBarWithTransition()
    }
}

/// 头像和灵动岛之间的黑色粘连：岛形胶囊和头像大小的圆一起模糊再按透明度截断，靠近时自然连成一体。
private struct IslandGoo: View {
    let islandCenter: CGPoint
    let avatarCenter: CGPoint
    let avatarDiameter: CGFloat

    var body: some View {
        Canvas { context, _ in
            context.addFilter(.alphaThreshold(min: 0.5, color: .black))
            context.addFilter(.blur(radius: 7))
            context.drawLayer { layer in
                let island = CGRect(x: islandCenter.x - 63, y: islandCenter.y - 18.5, width: 126, height: 37)
                layer.fill(Path(roundedRect: island, cornerRadius: 18.5), with: .color(.black))
                let circle = CGRect(
                    x: avatarCenter.x - avatarDiameter / 2, y: avatarCenter.y - avatarDiameter / 2,
                    width: avatarDiameter, height: avatarDiameter)
                layer.fill(Path(ellipseIn: circle), with: .color(.black))
            }
        }
    }
}
