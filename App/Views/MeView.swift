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
///
/// 头像往上滚时融进灵动岛的动效移植自 stolyarenkoks/Dynamic-Island-SwiftUI-Demo（MIT，
/// 见 THIRD_PARTY_NOTICES.md）：头像跟着内容往上走、边缩小边变糊变淡；同时一个黑色圆和灵动岛形状的黑色胶囊
/// 一起模糊再按透明度截断（metaball），黑圆靠近时和岛粘成一团、钻进岛里，岛顺势鼓一下。
/// 名字和账号是吊在顶上的分组头：往上滚时名字缩小停在顶上、账号淡出；滚到一半松手自动展开或收起。
/// 灵动岛位置和原项目一样用 `UIScreen._exclusionArea` 量（写死的数对不上会露出一圈，用户 16 Pro 录屏看到过）。
/// 和原项目不同的两处：岛形不放大（放大了一定比真岛大、露边），头像变暗变糊放慢到快进岛时才完全看不见
/// （原来滚 45pt 就没了，深色模式下看不出进岛，用户 2026-12-13 反馈）。
struct MeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("autoDownload") private var autoDownload: AutoDownload = .wifi
    @State private var isEditingName = false
    @State private var isPickingAvatar = false
    @State private var pickedAvatar: PhotosPickerItem?
    @State private var isUploadingAvatar = false
    @State private var avatarError: String?
    /// 列表往上滚了多少（原位是 0，往下拉是负数）。
    @State private var offset: CGFloat = 0
    /// 切到后台时先藏起黑色的岛形，免得多任务界面的截图里露出来。
    @State private var isIslandShapeVisible = true

    private enum Metrics {
        static let avatarSize: CGFloat = 100
        static let avatarTopPadding: CGFloat = 8
        /// 滚动停在这个范围里就自动展开或收起头部。
        static let snapRange: CGFloat = 80
    }

    private static let avatarID = "avatar"
    private static let headerID = "header"

    private var displayName: String {
        app.profile.displayName ?? app.session?.userID.localpart ?? ""
    }

    var body: some View {
        GeometryReader { bounds in
            ZStack(alignment: .top) {
                #if os(iOS)
                let cutout = ScreenCutout.current
                if cutout.kind != .none, isIslandShapeVisible {
                    islandGoo(cutout: cutout, safeTop: bounds.safeAreaInsets.top)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
                #endif
                avatar
                scrollView
                #if os(iOS)
                topBar
                #endif
            }
        }
        .background(Color.beamBackground)
        #if os(iOS)
        .toolbarVisibility(.hidden, for: .navigationBar)
        #else
        .navigationTitle("我")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { editButton }
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            let isActive = phase == .active
            let duration = isActive ? 0.3 : 0
            withAnimation(.linear(duration: duration).delay(duration)) {
                isIslandShapeVisible = isActive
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

    // MARK: 滚动带动的参数（原项目 ProfileViewModel 的算法）

    /// 0…100：头部收起了多少。往下拉时是负数。
    private var percentage: CGFloat { min(offset, Metrics.avatarSize) }

    private var avatarScale: CGFloat { min(1 - percentage / 1.2 / 100, 1) }
    /// 原项目 2.2 倍、模糊最多 3.5：滚 45pt 头像就没了，离岛还远，深色模式下看着只是淡掉。
    /// 改成走到岛跟前（p≈95）才完全淡掉，越往上越糊。浅色模式下淡掉时露出下面的黑圆，等于变黑进岛。
    private var avatarOpacity: CGFloat { min(1 - percentage * 1.05 / 100, 1) }
    private var avatarBlur: CGFloat { max(0, percentage) / 100 * 10 }
    private var headerOpacity: CGFloat { min(1 - percentage / 100, 1) }
    private var titleFontSize: CGFloat { interpolate(18, 30) }
    private var subtitleFontSize: CGFloat { interpolate(13, 16) }
    private var headerBottomPadding: CGFloat { interpolate(0, 18) }

    private func interpolate(_ minValue: CGFloat, _ maxValue: CGFloat) -> CGFloat {
        let value = minValue + (maxValue - minValue) * ((100 - percentage) / 100)
        return min(max(value, minValue), maxValue)
    }

    // MARK: 头像、粘连、列表

    /// 真正的头像：在列表下面一层，跟着滚动往上走（最多走到只剩一成），边缩小边变糊变淡。
    private var avatar: some View {
        Avatar(name: displayName, image: app.profile.avatar, size: Metrics.avatarSize)
            .overlay {
                if isUploadingAvatar {
                    Circle().fill(.black.opacity(0.35))
                    ProgressView().tint(.white)
                }
            }
            .scaleEffect(avatarScale)
            .blur(radius: avatarBlur)
            .opacity(avatarOpacity)
            .offset(y: max(-offset, -Metrics.avatarSize * 0.9))
            .padding(.top, Metrics.avatarTopPadding)
            .accessibilityHidden(true)
    }

    #if os(iOS)
    /// 黑色胶囊（灵动岛 / 刘海）和黑色圆一起模糊再截断：两者靠近时连成一体。
    private func islandGoo(cutout: ScreenCutout, safeTop: CGFloat) -> some View {
        Canvas { context, size in
            context.addFilter(.alphaThreshold(min: 0.5, color: .black))
            context.addFilter(.blur(radius: 6))
            context.drawLayer { layer in
                if let island = layer.resolveSymbol(id: "island") {
                    layer.draw(island, at: CGPoint(x: size.width / 2, y: cutout.top + cutout.size.height / 2))
                }
                if let circle = layer.resolveSymbol(id: "circle") {
                    let y = safeTop + Metrics.avatarTopPadding + Metrics.avatarSize / 2
                    layer.draw(circle, at: CGPoint(x: size.width / 2, y: y))
                }
            }
        } symbols: {
            // 比真岛每边小 1pt，整个藏在真岛下面；不放大（原项目会鼓到 1.1 倍，一定露边）。
            Capsule(style: .continuous)
                .frame(width: max(0, cutout.size.width - 2), height: max(0, cutout.size.height - 2))
                .tag("island")
            Circle()
                .fill(.black)
                .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                .scaleEffect(avatarScale)
                .offset(y: max(-offset, -Metrics.avatarSize * 0.8))
                .tag("circle")
        }
    }
    #endif

    private var scrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    avatarTapArea
                        .id(Self.avatarID)
                    Section {
                        rows
                    } header: {
                        header
                            .id(Self.headerID)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, value in
                offset = value
            }
            .onScrollPhaseChange { _, phase in
                // 停在半截就自动展开或收起，不会卡在头像半大不小的样子。
                guard phase == .idle, offset > 0, offset < Metrics.snapRange else { return }
                let collapse = offset > Metrics.snapRange / 2
                withAnimation {
                    proxy.scrollTo(collapse ? Self.headerID : Self.avatarID, anchor: .top)
                }
            }
        }
        // 列表从头像上沿开始，往上滚的内容不会盖到状态栏和灵动岛那一块（那里留给头像和粘连）。
        .padding(.top, Metrics.avatarTopPadding)
    }

    /// 头像在列表下面一层，点不到；在列表里同一位置放一块透明的圆，点了换头像。
    private var avatarTapArea: some View {
        Button {
            isPickingAvatar = true
        } label: {
            Color.clear
                .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isUploadingAvatar || app.chat == nil)
        .accessibilityLabel(app.profile.avatar == nil ? "设置头像" : "更换头像")
        .frame(maxWidth: .infinity)
        .padding(.bottom, Metrics.avatarTopPadding)
    }

    /// 吊在顶上的名字和账号：往上滚时名字缩到导航栏标题大小、停在顶上，账号淡出。
    private var header: some View {
        VStack(spacing: 4) {
            Text(displayName)
                .font(.system(size: titleFontSize, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if let session = app.session {
                Text(session.userID.description)
                    .font(.system(size: subtitleFontSize))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .opacity(headerOpacity)
            }
        }
        .padding(.bottom, headerBottomPadding)
        // 停在顶上时左右让出“编辑”按钮的位置。
        .padding(.horizontal, 88)
        .frame(maxWidth: .infinity)
        .background(Color.beamBackground)
    }

    #if os(iOS)
    /// 原项目的顶栏：没有系统导航栏，右上角自己放“编辑”。
    private var topBar: some View {
        HStack {
            Spacer()
            editButton
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }
    #endif

    private var editButton: some View {
        Button("编辑") { isEditingName = true }
            #if os(iOS)
            .buttonStyle(.glass)
            #endif
            .disabled(app.chat == nil)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 20) {
            #if os(iOS)
            VStack(alignment: .leading, spacing: 8) {
                MeGroup {
                    Button {
                        isPickingAvatar = true
                    } label: {
                        MeRow {
                            Label {
                                Text(app.profile.avatar == nil ? "设置头像" : "更换头像")
                            } icon: {
                                Image(systemName: "camera").frame(width: 30)
                            }
                            .foregroundStyle(.tint)
                        } trailing: {
                            if isUploadingAvatar { ProgressView() }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isUploadingAvatar || app.chat == nil)
                }
                if let avatarError {
                    Text(avatarError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                }
            }
            #endif

            backupCard

            MeGroup {
                NavigationLink(value: MeRoute.devices) {
                    MeRow { SettingsRowLabel("已登录的设备", systemImage: "laptopcomputer.and.iphone", color: .orange) } trailing: { MeChevron() }
                }
                .buttonStyle(.plain)
                MeDivider()
                NavigationLink(value: MeRoute.recoveryKey) {
                    MeRow { SettingsRowLabel("聊天恢复密码", systemImage: "key.fill", color: .blue) } trailing: { MeChevron() }
                }
                .buttonStyle(.plain)
            }

            MeGroup {
                // 单选用系统菜单，改了就生效（硬规则 1、10）。
                MeRow {
                    SettingsRowLabel("自动下载文件", systemImage: "arrow.down.circle.fill", color: .green)
                } trailing: {
                    Picker("自动下载文件", selection: $autoDownload) {
                        ForEach(AutoDownload.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                MeDivider()
                NavigationLink(value: MeRoute.advanced) {
                    MeRow { SettingsRowLabel("高级", systemImage: "gearshape.fill", color: .gray) } trailing: { MeChevron() }
                }
                .buttonStyle(.plain)
            }

            MeGroup {
                // 先让服务器作废这台设备的令牌，再清钥匙串；等服务器时就地转圈。
                Button(role: .destructive) {
                    Task { await app.signOut() }
                } label: {
                    MeRow {
                        Text("退出登录").foregroundStyle(.red)
                    } trailing: {
                        if app.isSigningOut { ProgressView() }
                    }
                }
                .buttonStyle(.plain)
                .disabled(app.isSigningOut)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 32)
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

    private var backupCard: some View {
        let (tone, title, detail): (StatusTone, String, String) = switch app.keyBackup {
        case .enabled: (.success, "聊天记录已备份", "换手机或重装后，用聊天恢复密码就能找回。")
        case .disabled: (.danger, "聊天记录未备份", "换手机或重装后会看不到以前的消息，去设置聊天恢复密码。")
        case .unknown: (.neutral, "聊天记录备份还没接入", "接入后换手机或重装也能找回以前的消息。")
        }
        return StatusCard(tone: tone, title: title, detail: detail)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tone.color.opacity(0.12), in: .rect(cornerRadius: meGroupCornerRadius, style: .continuous))
    }
}

/// 分组卡片的圆角，和 iOS 26 系统分组列表一致。
private let meGroupCornerRadius: CGFloat = 26

/// 列表里的一组：和系统分组列表一样的圆角卡片。
private struct MeGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.beamSurface, in: .rect(cornerRadius: meGroupCornerRadius, style: .continuous))
    }
}

/// 组里的一行：左边内容，右边附件，整行可点。
private struct MeRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            leading
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(.rect)
    }
}

private struct MeDivider: View {
    var body: some View {
        Divider().padding(.leading, 58)
    }
}

private struct MeChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
    }
}

#if os(iOS)
/// 屏幕顶上的挖孔（灵动岛 / 刘海）的位置和大小。
/// 和原项目一样先用私有接口 `UIScreen._exclusionArea` 量系统报的真实位置；量不到再按顶部安全区估：
/// ≥ 51 是灵动岛，岛上沿 ≈ 安全区 − 48（16 Pro 安全区 62、岛上沿 14，用户录屏量的；14 Pro 59 → 11），
/// 44…50 是刘海，更小的没有挖孔。
struct ScreenCutout {
    enum Kind { case island, notch, none }

    let kind: Kind
    /// 挖孔上沿离屏幕顶多远、多大。
    let top: CGFloat
    let size: CGSize

    @MainActor static var current: ScreenCutout {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return none }
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        if let screen = window?.screen, let rect = systemCutoutFrame(of: screen) {
            // 灵动岛离屏幕顶有距离，刘海贴着顶。
            return ScreenCutout(kind: rect.minY > 0 ? .island : .notch, top: rect.minY, size: rect.size)
        }
        let inset = window?.safeAreaInsets.top ?? 0
        if inset >= 51 {
            return ScreenCutout(kind: .island, top: inset - 48, size: CGSize(width: 125, height: 36.67))
        }
        if inset >= 44 {
            return ScreenCutout(kind: .notch, top: 0, size: CGSize(width: 94, height: 32))
        }
        return none
    }

    private static let none = ScreenCutout(kind: .none, top: 0, size: .zero)

    /// 系统报的挖孔位置（屏幕点）。没有挖孔或系统不支持时返回 nil。
    @MainActor private static func systemCutoutFrame(of screen: UIScreen) -> CGRect? {
        let key = "_exclusionArea"
        guard
            screen.responds(to: NSSelectorFromString(key)),
            let area = screen.value(forKey: key) as? NSObject,
            area.responds(to: NSSelectorFromString("rect")),
            let rect = area.value(forKey: "rect") as? CGRect,
            !rect.isEmpty
        else { return nil }
        return rect
    }
}
#endif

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

            Section("开源致谢") {
                // 原项目许可要求注明作者并附仓库链接。
                Link(destination: URL(string: "https://github.com/stolyarenkoks/Dynamic-Island-SwiftUI-Demo")!) {
                    LabeledContent("头像融进灵动岛的动效", value: "Konstantin Stolyarenko")
                }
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
