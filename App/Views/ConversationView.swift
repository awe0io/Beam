import BeamCore
import ImageIO
import Observation
import PhotosUI
import QuickLook
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 一个会话：消息从旧到新，往上滑到顶加载更早的；底部悬浮的玻璃输入栏。
struct ConversationView: View {
    let route: ChatRoute

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = ConversationModel()
    @FocusState private var inputFocused: Bool
    @State private var isAttaching = false

    private var title: String {
        switch route {
        case .myDevices: "我的设备"
        case .room(_, let name, _): name
        case .serverConsole: "服务器管理"
        }
    }

    private var locationTitle: String {
        let count = model.locationQuestion?.count ?? 0
        return count > 1 ? "有 \(count) 项带着拍摄位置" : "这一项带着拍摄位置"
    }

    private var isServerConsole: Bool {
        if case .serverConsole = route { return true }
        return false
    }

    /// 群聊里别人的消息上面写名字；私聊和“我的设备”不写。
    private var showsSenderNames: Bool {
        if case .room(_, _, let isDirect) = route { return !isDirect }
        return false
    }

    var body: some View {
        content
            .background(Color.beamBackground)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            // 二级页面隐藏底栏，底栏跟着推入、返回的进度淡出淡入（硬规则 8）。
            .hidesTabBarWithTransition()
            // 离开页面（切到别的栏）时 task 取消、停止接收，回来再接上；会话本身在 model 释放时关掉。
            .task { await model.run(route, chat: app.chat) }
            .onChange(of: scenePhase, initial: true) { _, phase in model.setSceneActive(phase == .active) }
            .onAppear { model.setOnScreen(true) }
            .onDisappear { model.setOnScreen(false) }
            // 点“+”从底部弹出附件面板（像 Telegram）：系统相册网格直接嵌在里面，右上角“发送”。
            // 不用菜单再弹选择器：菜单收起时弹出的选择器会被吞掉，之后再点也没反应。
            .sheet(isPresented: $isAttaching) {
                AttachmentSheet(
                    onPhotos: { model.send(photos: $0) },
                    onFiles: { model.send(files: $0) }
                )
            }
            .quickLookPreview($model.previewURL)
            .sheet(item: $model.livePhoto) { files in
                LivePhotoViewer(files: files)
            }
            // 发给别人的照片带拍摄位置（#20）：去掉位置不重新压缩，画质不变。
            .confirmationDialog(
                locationTitle,
                // 点了按钮也会走到这里（先于还是后于按钮不一定）：放到下一轮，按钮先处理完，这里就什么也不做；
                // 只有点空白处关掉时才当作取消。
                isPresented: Binding(
                    get: { model.locationQuestion != nil },
                    // 只取消当时弹着的那一个：排着的下一个可能已经接着弹出来了。
                    set: { presented in
                        guard !presented, let id = model.locationQuestion?.id else { return }
                        Task { @MainActor in model.answerLocation(removing: nil, only: id) }
                    }
                ),
                titleVisibility: .visible
            ) {
                Button("去掉位置再发") { model.answerLocation(removing: true) }
                Button("照原样发") { model.answerLocation(removing: false) }
                Button("取消", role: .cancel) { model.answerLocation(removing: nil) }
            } message: {
                Text("对方能从照片里看到拍摄地点。去掉位置只删这一项信息，画质不变。")
            }
            .alert("没成功", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("好") {}
            } message: {
                Text(model.error ?? "")
            }
            .alert("只发了静态照片", isPresented: Binding(get: { model.notice != nil && model.error == nil }, set: { if !$0 { model.notice = nil } })) {
                Button("好") {}
            } message: {
                Text(model.notice ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            EmptyState(title: "打不开这个聊天", systemImage: "exclamationmark.bubble", message: message)
        case .ready:
            messages
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        // 有了不该有的人：顶上红字说明，输入栏照常显示但发不出去（见 model.blockedReason）。
                        if let warning = model.membershipWarning {
                            FloatingStatus(tone: .danger, title: "先别发", detail: warning)
                        } else if case .serverConsole = route {
                            FloatingStatus(tone: .progress, title: "这里不加密", detail: "服务器能看到这里的内容。只用来看服务器通知、输入管理命令，别在这里聊天。")
                        }
                        // 人数不对时本来就发不了：先只说那个，处理完再说身份的事。
                        if model.membershipWarning == nil, !model.identityChanges.isEmpty {
                            IdentityChangeBanner(
                                changes: model.identityChanges, isWorking: model.isAcceptingIdentity,
                                error: model.identityError, confirm: model.acceptIdentityChanges)
                            .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(Motion.standard(reduceMotion), value: model.identityChanges)
                    .sensoryFeedback(.success, trigger: model.identityAccepted)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        }
    }

    private var messages: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if !model.reachedStart {
                    if model.olderFailed {
                        // 没网等情况加载失败时不当作到头了，留一个重试入口。
                        // 按钮要有边界（规范第 2 条）：胶囊底色，不做光秃秃的文字。
                        Button("没加载出更早的消息，点一下重试") { model.loadOlder() }
                            .font(.footnote)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .padding(.vertical, 12)
                    } else {
                        ProgressView()
                            .padding(.vertical, 12)
                            .onAppear { model.loadOlder() }
                    }
                }
                if model.messages.isEmpty, model.reachedStart {
                    emptyHint
                }
                ForEach(MessageRow.rows(for: model.messages, showsSenderNames: showsSenderNames)) { row in
                    MessageRowView(row: row, model: model)
                }
                // 最底下的这条线露出来，才算用户看到了最后一条消息（已读回执看它）。
                Color.clear
                    .frame(height: 1)
                    .onScrollVisibilityChange { model.setAtBottom($0) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .animation(Motion.snappy(reduceMotion), value: model.messages)
    }

    @ViewBuilder private var emptyHint: some View {
        if case .myDevices = route {
            ContentUnavailableView(
                "还没有互传过",
                systemImage: "arrow.left.arrow.right",
                description: Text("发到这里的照片、文件和消息，自己的每台设备都能收到，原文件不压缩。")
            )
            .padding(.top, 40)
        } else if isServerConsole {
            ContentUnavailableView(
                "还没有通知",
                systemImage: "server.rack",
                description: Text("新用户注册这类服务器通知会发到这里。")
            )
            .padding(.top, 40)
        } else {
            ContentUnavailableView(
                "还没有消息",
                systemImage: "lock.fill",
                description: Text("消息端到端加密，只有你们能看到。")
            )
            .padding(.top, 40)
        }
    }

    /// 悬浮的玻璃输入栏：“+”、输入框和发送按钮在同一个 GlassEffectContainer 里。
    private var inputBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                // 服务器管理不加密：只收发文字，不给发照片和文件。
                if !isServerConsole {
                    Button {
                        inputFocused = false
                        isAttaching = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            // .plain 按钮只认标签里画出来的像素：不加这行只有中间的“+”字形能点，
                            // 点在圆的其他地方玻璃会亮、却不触发（用户录屏里时灵时不灵）。
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("发送照片或文件")
                    .accessibilityIdentifier("conversation-attach")
                }
                TextField("消息", text: $model.draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .glassEffect(.regular.interactive(), in: .beamCard)
                    .accessibilityIdentifier("conversation-input")
                Button(action: model.send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(model.canSend ? .white : .secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(model.canSend ? .regular.tint(.accentColor).interactive() : .regular, in: Circle())
                .disabled(!model.canSend)
                .accessibilityLabel("发送")
                .accessibilityIdentifier("conversation-send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

// MARK: - 状态

@MainActor
@Observable
final class ConversationModel {
    enum Phase: Equatable {
        case loading, ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var messages: [ChatMessage] = []
    private(set) var reachedStart = false
    /// 上一次加载更早的消息失败了（等用户点重试）。
    private(set) var olderFailed = false
    /// 正在下载原文件的消息。
    private(set) var downloading: Set<String> = []
    /// 用户点过、允许下载的图片（不受“自动下载”设置限制）。
    private(set) var allowedImages: Set<String> = []
    var draft = ""
    var error: String?
    /// 发出去了、但打了折扣（实况照片只发了静态图）：不是“没成功”，标题另说。
    var notice: String?
    /// 要发给别人的照片、视频里带拍摄位置：等用户选去不去掉（#20）。
    var locationQuestion: LocationQuestion?
    /// 上一批还在问的时候又选了一批也带位置：排着，答完上一个再问（不覆盖、不丢）。
    @ObservationIgnored private var queuedQuestions: [LocationQuestion] = []
    /// “我的设备”只有自己：照片原样发，不问位置。
    @ObservationIgnored private var isMyDevices = false

    /// 会话页关了（准备照片的任务结束后模型才释放）：还在等回答的几批照片没人能答了，暂存的原文件删掉。
    isolated deinit {
        for question in [locationQuestion].compactMap({ $0 }) + queuedQuestions {
            question.files.forEach { OutgoingFiles.discard($0.file) }
        }
    }

    struct PreparedFile {
        var file: OutgoingFile
        /// 实况照片的视频没读出来，只发了静态照片。
        var lostVideo: Bool
    }

    struct LocationQuestion: Identifiable {
        let id = UUID()
        var files: [PreparedFile]
        var count: Int
    }
    /// 下好的原文件，用系统的快速查看打开（能存相册、分享、用别的 App 打开）。
    var previewURL: URL?
    /// 下好的实况照片（照片 + 视频），用实况照片查看器打开。
    var livePhoto: LivePhotoFiles?

    @ObservationIgnored private var room: (any ChatRoom)?
    @ObservationIgnored private var isLoadingOlder = false
    /// 上一次成功标成已读的那条（别人发的最后一条）。
    @ObservationIgnored private var lastReadID: String?
    /// 用户看得到最后一条：滑到了底、窗口在前台、页面没被盖住或切走。都满足才发已读。
    @ObservationIgnored private var isAtBottom = false
    @ObservationIgnored private var isSceneActive = false
    @ObservationIgnored private var isOnScreen = false
    @ObservationIgnored private var isMarkingRead = false
    /// 解码好的缩略图，最多留 60 张（图多的聊天往上翻不会一直涨内存），内存紧时系统也会清。
    @ObservationIgnored private let thumbnails: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 60
        return cache
    }()

    /// “我的设备”或私聊里有了不该有的人时的说明；有它就不让发。
    private(set) var membershipWarning: String?
    /// 加密身份变了、还没确认的人（好友换了手机或重装）。
    private(set) var identityChanges: [IdentityChange] = []
    private(set) var isAcceptingIdentity = false
    /// 确认没成功的原因，显示在横条里（不弹框）。
    private(set) var identityError: String?
    /// 确认成功一次加一（震一下）。
    private(set) var identityAccepted = 0

    var canSend: Bool {
        room != nil && membershipWarning == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 第一次先打开会话，之后一直接收消息，直到页面离开（task 取消）。
    func run(_ route: ChatRoute, chat: (any ChatService)?) async {
        if case .myDevices = route { isMyDevices = true }
        if room == nil {
            guard let chat else {
                phase = .failed("还在连接服务器，请稍后再试")
                return
            }
            do {
                let roomID: String = switch route {
                case .myDevices: try await chat.myDevicesRoom()
                case .room(let id, _, _), .serverConsole(let id): id
                }
                if case .serverConsole = route {
                    room = try await chat.openServerConsole(roomID: roomID)
                } else {
                    room = try await chat.open(roomID: roomID)
                }
                phase = .ready
            } catch {
                phase = .failed(error.localizedDescription)
                return
            }
        }
        guard let room else { return }
        // 成员警告另开一个任务收，页面离开（这个函数返回）时一起停。
        // 不用 TaskGroup：两个 @MainActor 子任务各自捕获 weak self，编译器的隔离检查认不出来。
        let warnings = room.membershipWarning()
        let warningTask = Task { [weak self] in
            for await warning in warnings {
                self?.membershipWarning = warning
            }
        }
        defer { warningTask.cancel() }
        let identities = room.identityChanges()
        let identityTask = Task { [weak self] in
            for await changes in identities {
                self?.identityChanges = changes
            }
        }
        defer { identityTask.cancel() }
        for await messages in room.messages() {
            self.messages = messages
            markReadIfNeeded()
        }
    }

    /// 用户确认是本人换了设备（横条上的人一起确认）：记住新身份，卡住的消息自动重发。
    func acceptIdentityChanges() {
        guard let room, !isAcceptingIdentity, !identityChanges.isEmpty else { return }
        let userIDs = identityChanges.map(\.userID)
        isAcceptingIdentity = true
        identityError = nil
        Task {
            defer { isAcceptingIdentity = false }
            do {
                try await room.acceptIdentityChanges(userIDs: userIDs)
                identityAccepted += 1
            } catch {
                identityError = (error as? ChatServiceError).map(Self.text) ?? "没确认成，请稍后再试"
            }
        }
    }

    private static func text(_ error: ChatServiceError) -> String {
        if case .failed(let message) = error { return message }
        return "没确认成，请稍后再试"
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let room, !text.isEmpty, membershipWarning == nil else { return }
        draft = ""
        Task {
            do {
                try await room.send(text: text)
            } catch {
                if draft.isEmpty { draft = text }
                self.error = error.localizedDescription
            }
        }
    }

    /// 相册里选的：先把原文件都拿出来；发给别人、又带拍摄位置时先问一句（#20），再按顺序一个个发。
    func send(photos items: [PhotosPickerItem]) {
        guard room != nil else { return }
        if let membershipWarning { error = membershipWarning; return }
        Task {
            var prepared: [PreparedFile] = []
            for item in items {
                do {
                    guard let picked = try await item.loadTransferable(type: PickedOriginal.self) else {
                        error = "有一项没读出来，跳过了"
                        continue
                    }
                    var file = await OutgoingFiles.describe(picked.url)
                    // 实况照片连配对的视频一起发；视频没拿到就只发照片，并告诉用户。
                    var lostVideo = false
                    if file.kind == .image {
                        switch await LivePhotos.pairedVideo(of: item) {
                        case .none: break
                        case .video(let url): file.livePhotoVideo = url
                        case .failed: lostVideo = true
                        }
                    }
                    prepared.append(PreparedFile(file: file, lostVideo: lostVideo))
                } catch {
                    self.error = error.localizedDescription
                }
            }
            await sendAskingAboutLocation(prepared)
        }
    }

    /// 发给别人的照片、视频带着拍摄位置：先问要不要去掉。相册和“文件”两个入口都走这里，
    /// 只有“我的设备”（只有自己）不问。
    private func sendAskingAboutLocation(_ prepared: [PreparedFile]) async {
        if !isMyDevices {
            var withLocation = 0
            for item in prepared {
                if await LocationPrivacy.hasLocation(item.file) { withLocation += 1 }
            }
            if withLocation > 0 {
                ask(LocationQuestion(files: prepared, count: withLocation))
                return
            }
        }
        await send(prepared, removingLocation: false)
    }

    /// 回答位置的问题：nil 是取消（都不发）。
    /// - Parameter only: 只在现在问的还是这一个时才算数。
    func answerLocation(removing: Bool?, only id: UUID? = nil) {
        guard let question = locationQuestion, id == nil || question.id == id else { return }
        locationQuestion = nil
        if !queuedQuestions.isEmpty {
            // 等这个对话框收起来，再弹下一个。
            Task { @MainActor in
                guard self.locationQuestion == nil, !self.queuedQuestions.isEmpty else { return }
                self.locationQuestion = self.queuedQuestions.removeFirst()
            }
        }
        guard let removing else {
            question.files.forEach { OutgoingFiles.discard($0.file) }
            return
        }
        Task { await send(question.files, removingLocation: removing) }
    }

    private func ask(_ question: LocationQuestion) {
        if locationQuestion == nil {
            locationQuestion = question
        } else {
            queuedQuestions.append(question)
        }
    }

    private func send(_ prepared: [PreparedFile], removingLocation: Bool) async {
        guard let room else {
            prepared.forEach { OutgoingFiles.discard($0.file) }
            return
        }
        for (index, item) in prepared.enumerated() {
            // 发到一半有了不该有的人：剩下的不发了。
            if let membershipWarning {
                error = membershipWarning
                prepared[index...].forEach { OutgoingFiles.discard($0.file) }
                break
            }
            defer { OutgoingFiles.discard(item.file) }
            do {
                var file = item.file
                var droppedVideo = false
                if removingLocation, await LocationPrivacy.hasLocation(file) {
                    droppedVideo = file.livePhotoVideo != nil
                    file = try await LocationPrivacy.stripped(file)
                }
                defer { if file != item.file { OutgoingFiles.discard(file) } }
                try await room.send(file: file)
                if item.lostVideo {
                    notice = "“\(file.filename)”的实况视频没读出来（可能还在 iCloud 上没下载，或者空间不够），只发了静态照片。"
                } else if droppedVideo {
                    notice = "“\(file.filename)”是实况照片，视频里也带着位置，去掉位置后只发了静态照片。"
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// “文件”里选的。先看大小，超过服务器上限的不拷；拷文件放到后台做，大文件不卡界面。
    func send(files urls: [URL]) {
        guard let room else { return }
        if let membershipWarning { error = membershipWarning; return }
        Task {
            let limit = await room.uploadLimit()
            var prepared: [PreparedFile] = []
            for url in urls {
                if let membershipWarning { error = membershipWarning; break }
                do {
                    if let limit, let size = OutgoingFiles.size(ofImported: url), size > limit {
                        error = "“\(url.lastPathComponent)”有 \(FileSize.string(bytes: size))，超过了服务器 \(FileSize.string(bytes: limit)) 的上限。大文件直连传输下个阶段开放。"
                        continue
                    }
                    let staged = try await Task.detached(priority: .userInitiated) {
                        try OutgoingFiles.stageImported(url)
                    }.value
                    prepared.append(PreparedFile(file: await OutgoingFiles.describe(staged), lostVideo: false))
                } catch {
                    self.error = error.localizedDescription
                }
            }
            // 存在“文件”里的照片、视频一样可能带着位置（原来这条路不问，Codex 审查发现）。
            await sendAskingAboutLocation(prepared)
        }
    }

    /// 气泡里的图片要不要现在下载：自己正在发的、点过的、已经下过的直接显示；
    /// 其他的看“我 → 自动下载文件”（从不 / 仅无线局域网 / 总是）。
    func shouldLoadImage(_ attachment: Attachment, isSending: Bool) -> Bool {
        if isSending || allowedImages.contains(attachment.source) || thumbnails.object(forKey: attachment.source as NSString) != nil { return true }
        let raw = UserDefaults.standard.string(forKey: "autoDownload") ?? AutoDownload.wifi.rawValue
        switch AutoDownload(rawValue: raw) ?? .wifi {
        case .always: return true
        case .never: return false
        case .wifi: return !NetworkStatus.shared.isExpensive
        }
    }

    func retry(_ messageID: String) {
        guard let room else { return }
        if let membershipWarning { error = membershipWarning; return }
        Task {
            do { try await room.retrySend(messageID: messageID) } catch { self.error = error.localizedDescription }
        }
    }

    func discard(_ messageID: String) {
        guard let room else { return }
        Task {
            do { try await room.discardUnsent(messageID: messageID) } catch { self.error = error.localizedDescription }
        }
    }

    /// 下载原文件，下好用快速查看打开。
    func open(_ attachment: Attachment, messageID: String) {
        guard let room, !downloading.contains(messageID) else { return }
        if attachment.kind == .image { allowedImages.insert(attachment.source) }
        downloading.insert(messageID)
        Task {
            defer { downloading.remove(messageID) }
            do {
                if let video = attachment.livePhotoVideoAttachment {
                    async let photoURL = room.download(attachment)
                    async let videoURL = room.download(video)
                    livePhoto = LivePhotoFiles(photo: try await photoURL, video: try await videoURL)
                    return
                }
                previewURL = try await room.download(attachment)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// 气泡里显示的图片：下载后缩到最长边 900 像素，按方向转好，记在内存里。
    func thumbnail(for attachment: Attachment) async -> CGImage? {
        if let cached = thumbnails.object(forKey: attachment.source as NSString) { return cached }
        guard let room, let data = try? await room.imageData(for: attachment) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
        ]
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        thumbnails.setObject(image, forKey: attachment.source as NSString)
        return image
    }

    func loadOlder() {
        guard let room, !isLoadingOlder, !reachedStart else { return }
        isLoadingOlder = true
        olderFailed = false
        Task {
            defer { isLoadingOlder = false }
            do {
                reachedStart = try await room.loadOlder()
            } catch {
                // 先停在这里不反复转圈，但不当作到头了：显示重试。
                olderFailed = true
            }
        }
    }

    func setAtBottom(_ atBottom: Bool) {
        isAtBottom = atBottom
        markReadIfNeeded()
    }

    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        markReadIfNeeded()
    }

    func setOnScreen(_ onScreen: Bool) {
        isOnScreen = onScreen
        markReadIfNeeded()
    }

    /// 别人发来了新消息、用户也看得到最后一条时才发已读回执（往上翻历史时不算看过）。
    /// 没发成（断网）不记下，下次来消息、滑到底、回到前台时再发。
    private func markReadIfNeeded() {
        guard isAtBottom, isSceneActive, isOnScreen, !isMarkingRead, let room,
              let last = messages.last(where: { !$0.isOwn }), last.id != lastReadID else { return }
        isMarkingRead = true
        Task { [weak self] in
            let marked = await room.markAsRead()
            guard let self else { return }
            isMarkingRead = false
            guard marked else { return }
            lastReadID = last.id
            // 发的时候又来了新消息：再看一次。
            markReadIfNeeded()
        }
    }
}

// MARK: - 消息行

/// 会话里的一行：日期分隔或一条消息（带“要不要写发送人”“和上一条是不是同一人”）。
struct MessageRow: Identifiable {
    enum Content {
        case day(String)
        case message(ChatMessage, senderName: String?, joinsPrevious: Bool)
    }

    let id: String
    let content: Content

    static func rows(for messages: [ChatMessage], showsSenderNames: Bool, calendar: Calendar = .current) -> [MessageRow] {
        var rows: [MessageRow] = []
        var previous: ChatMessage?
        for message in messages {
            let newDay = previous.map { !calendar.isDate($0.date, inSameDayAs: message.date) } ?? true
            if newDay {
                rows.append(MessageRow(id: "day-\(message.id)", content: .day(RelativeDay.title(for: message.date, calendar: calendar))))
            }
            let sameSender = !newDay && previous?.senderID == message.senderID
                && message.date.timeIntervalSince(previous?.date ?? .distantPast) < 300
            let name = showsSenderNames && !message.isOwn && !sameSender ? message.senderName : nil
            rows.append(MessageRow(id: message.id, content: .message(message, senderName: name, joinsPrevious: sameSender)))
            previous = message
        }
        return rows
    }
}

private struct MessageRowView: View {
    let row: MessageRow
    let model: ConversationModel

    var body: some View {
        switch row.content {
        case .day(let title):
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 16)
                .padding(.bottom, 8)
        case .message(let message, let senderName, let joinsPrevious):
            MessageBubble(message: message, senderName: senderName, model: model)
                .padding(.top, joinsPrevious ? 2 : 8)
        }
    }
}

/// 气泡：自己的靠右、强调色底白字；别人的靠左、纯色表面。发送中半透明，失败旁边一个红色感叹号。
/// 照片直接显示在气泡里，视频和文件是一张小卡片；点了下载原文件用快速查看打开。
private struct MessageBubble: View {
    let message: ChatMessage
    let senderName: String?
    let model: ConversationModel

    private var isSending: Bool {
        if case .sending = message.sendState { return true }
        return false
    }

    private var uploadProgress: Double? {
        if case .sending(let progress) = message.sendState { return progress }
        return nil
    }

    @State private var isShowingFailure = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.isOwn { Spacer(minLength: 56) }
            if message.isOwn, case .failed(let reason, let canRetry) = message.sendState {
                // 点红色感叹号：看原因，重发或删掉（不处理的话 SDK 会一直卡着这个会话后面的消息）。
                Button {
                    isShowingFailure = true
                } label: {
                    // 图标 28pt，点按范围 44pt（规范：点按范围至少 44×44）。
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .frame(width: 28, height: 28)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("发送失败，点按处理")
                .confirmationDialog("没发出去", isPresented: $isShowingFailure, titleVisibility: .visible) {
                    if canRetry {
                        Button("重发") { model.retry(message.id) }
                    }
                    Button("删除", role: .destructive) { model.discard(message.id) }
                } message: {
                    Text(reason)
                }
            }
            VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 3) {
                if let senderName {
                    Text(senderName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                }
                bubble
                    .opacity(isSending && uploadProgress == nil ? 0.6 : 1)
            }
            if !message.isOwn { Spacer(minLength: 56) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var bubble: some View {
        switch message.kind {
        case .attachment(let attachment) where attachment.kind == .image:
            Button {
                model.open(attachment, messageID: message.id)
            } label: {
                ImageAttachmentView(attachment: attachment, model: model, progress: uploadProgress,
                                    isDownloading: model.downloading.contains(message.id),
                                    shouldLoad: model.shouldLoadImage(attachment, isSending: isSending))
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topLeading) {
                if attachment.livePhotoVideo != nil { LivePhotoBadge() }
            }
            .accessibilityLabel(attachment.livePhotoVideo != nil ? "实况照片 \(attachment.filename)" : "图片 \(attachment.filename)")
        case .attachment(let attachment):
            Button {
                model.open(attachment, messageID: message.id)
            } label: {
                FileAttachmentView(attachment: attachment, isOwn: message.isOwn, progress: uploadProgress,
                                   isDownloading: model.downloading.contains(message.id))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(message.isOwn ? Color.accentColor : Color.beamSurface,
                                in: .beamMedium)
            }
            .buttonStyle(.plain)
        case .text(let body):
            textBubble(Text(body).textSelection(.enabled))
        case .undecryptable:
            textBubble(Label("无法解密这条消息", systemImage: "lock.trianglebadge.exclamationmark").italic())
        }
    }

    private func textBubble(_ content: some View) -> some View {
        content
            .font(.body)
            .foregroundStyle(message.isOwn ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(message.isOwn ? Color.accentColor : Color.beamSurface,
                        in: .beamMedium)
    }
}

/// 气泡里的照片：宽 240，按原图比例；没加载出来先显示占位色块。上传中压一圈进度。
private struct ImageAttachmentView: View {
    let attachment: Attachment
    let model: ConversationModel
    let progress: Double?
    let isDownloading: Bool
    /// 按“自动下载”设置现在能不能下；不能就显示下载图标和大小，点了再下。
    let shouldLoad: Bool

    @State private var image: CGImage?

    var body: some View {
        let shape = RoundedRectangle.beamMedium
        // 竖长的图（比如截图）最高到宽的 4/3，多出来的裁掉，点开看原图；不让一张图占满一屏。
        Color.beamSurface
            .frame(width: 240, height: 240 * min(attachment.aspectRatio, 4.0 / 3))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                }
            }
            .overlay {
                if let progress {
                    ZStack {
                        Color.black.opacity(0.3)
                        ProgressView(value: progress)
                            .progressViewStyle(.circular)
                            .tint(.white)
                    }
                } else if isDownloading {
                    ZStack {
                        Color.black.opacity(0.2)
                        ProgressView().tint(.white)
                    }
                } else if image == nil, !shouldLoad {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 28, weight: .regular))
                        if let size = attachment.size {
                            Text(FileSize.string(bytes: size))
                                .font(.caption)
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .clipShape(shape)
            // 一圈细边，深色截图放在深色背景上也看得出是一张图、不是界面的一部分。
            .overlay { shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
            .contentShape(shape)
            .task(id: shouldLoad) {
                guard shouldLoad, image == nil else { return }
                image = await model.thumbnail(for: attachment)
            }
    }
}

/// 视频、文件、语音的小卡片：图标（下载时转圈）、文件名、大小；上传中下面一条进度。
private struct FileAttachmentView: View {
    let attachment: Attachment
    let isOwn: Bool
    let progress: Double?
    let isDownloading: Bool

    private var detail: String {
        var parts: [String] = []
        if let size = attachment.size { parts.append(FileSize.string(bytes: size)) }
        if let duration = attachment.duration, duration > 0 {
            parts.append(Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(isOwn ? Color.white.opacity(0.2) : Color.accentColor.opacity(0.15))
                if isDownloading {
                    ProgressView().tint(isOwn ? .white : .accentColor)
                } else {
                    Image(systemName: attachment.kind.systemImage)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isOwn ? Color.white : Color.accentColor)
                }
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.filename)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let progress {
                    ProgressView(value: progress)
                        .tint(isOwn ? .white : .accentColor)
                        .frame(width: 140)
                } else if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(isOwn ? Color.white.opacity(0.8) : .secondary)
                        .monospacedDigit()
                }
            }
        }
        .foregroundStyle(isOwn ? Color.white : Color.primary)
        .frame(maxWidth: 260, alignment: .leading)
    }
}

private extension ChatMessage.AttachmentKind {
    var systemImage: String {
        switch self {
        case .image: "photo"
        case .video: "play.fill"
        case .audio: "waveform"
        case .file: "doc.fill"
        }
    }
}

/// 附件面板：系统相册网格（不用申请相册权限，按原始格式取），多选后右上角“发送”；
/// 左上角“文件”从“文件”App 里选。中等高度，往上拉看更多。
///
/// 相册网格是系统另一个进程画的，尺寸一变它要停下来重排、再交叉淡入：半屏 ↔ 全屏时面板半路卡住
/// 约 230ms（2026-12-14 用户录屏逐帧量出来的，展开和收回都卡）。所以 iPhone 竖屏时整个面板内容
/// 固定成拉满时的大小，顶端对齐，半屏只露上半截，拉动时只是面板边缘在动，网格不改尺寸。
private struct AttachmentSheet: View {
    let onPhotos: ([PhotosPickerItem]) -> Void
    let onFiles: ([URL]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: [PhotosPickerItem] = []
    @State private var isImportingFiles = false
    #if os(iOS)
    /// 拉满时的内容尺寸；还不知道（或横屏、iPad）时为 nil，跟着面板走。
    /// 第二次打开起一开始就有值，网格从头到尾不改尺寸。
    @State private var fullSize: CGSize? = Self.currentFullSize()
    #endif

    /// 诊断用（diag/sheet-stutter，不合并）：在面板顶上切换几种写法，分别录屏对比。
    @AppStorage("diag.attachmentSheet") private var diagRaw = DiagSheetMode.fixedPicker.rawValue
    private var diagMode: DiagSheetMode { DiagSheetMode(rawValue: diagRaw) ?? .fixedPicker }

    var body: some View {
        #if os(iOS)
        if diagMode.isFixed {
            fixedBody
        } else {
            content
                .presentationDetents([.medium, .large])
        }
        #else
        content
            .frame(minWidth: 560, minHeight: 480)
        #endif
    }

    #if os(iOS)
    private var fixedBody: some View {
        content
            .frame(width: fullSize?.width, height: fullSize?.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // 固定尺寸比半屏的面板长，伸到面板下面的部分不能算进底部安全区，不然里面的布局还是会跟着变。
            .ignoresSafeArea(.container, edges: fullSize == nil ? [] : .bottom)
            // 面板尺寸变了（转屏）就重新算；拉动时算出来的一样，不会动。
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                let size = Self.currentFullSize()
                if size != fullSize { fullSize = size }
            }
            .presentationDetents([.medium, .custom(FullSheetDetent.self)])
    }
    #endif

    /// 不是系统相册，自己画的一格格色块（和相册网格差不多密），看面板本身拉动卡不卡。
    private var plainGrid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                ForEach(0..<150, id: \.self) { index in
                    Rectangle()
                        .fill(Color(hue: Double(index % 30) / 30, saturation: 0.5, brightness: 0.85))
                        .aspectRatio(1, contentMode: .fill)
                        .overlay { Text("\(index)").font(.caption).foregroundStyle(.white) }
                }
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var picker: some View {
        // 照片按原始格式取（HEIC、ProRes 原样），不让系统转成 JPEG / H.264。
        PhotosPicker(
            selection: $selection, maxSelectionCount: 20, selectionBehavior: .continuousAndOrdered,
            matching: .any(of: [.images, .videos]), preferredItemEncoding: .current
        ) {
            Text("选择照片和视频")
        }
        .photosPickerStyle(.inline)
        .photosPickerDisabledCapabilities(.selectionActions)
        .photosPickerAccessoryVisibility(.hidden, edges: .all)
        .ignoresSafeArea(edges: .bottom)
    }

    #if os(iOS)
    /// 只在 iPhone 竖屏固定：拉满时面板和窗口一样宽、高度是系统给的最大高度。
    /// 横屏和 iPad 上面板不是这个形状，照旧跟着面板走。
    private static func currentFullSize() -> CGSize? {
        guard UIDevice.current.userInterfaceIdiom == .phone, let height = FullSheetDetent.lastHeight,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow),
              window.traitCollection.verticalSizeClass == .regular
        else { return nil }
        return CGSize(width: window.bounds.width, height: height)
    }
    #endif

    private var content: some View {
        NavigationStack {
            Group {
                if diagMode.isPlain { plainGrid } else { picker }
            }
            .navigationTitle(selection.isEmpty ? "照片和视频" : "已选 \(selection.count) 项")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Menu {
                        Picker("诊断", selection: $diagRaw) {
                            ForEach(DiagSheetMode.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                    } label: {
                        Text(diagMode.title).font(.headline)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("文件", systemImage: "folder") { isImportingFiles = true }
                        .labelStyle(.titleAndIcon)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        onPhotos(selection)
                        dismiss()
                    }
                    .disabled(selection.isEmpty)
                }
            }
            .fileImporter(isPresented: $isImportingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result, !urls.isEmpty {
                    onFiles(urls)
                    dismiss()
                }
            }
        }
    }
}

/// 诊断用的几种写法（diag/sheet-stutter，不合并）。
private enum DiagSheetMode: String, CaseIterable, Identifiable {
    case fixedPicker, followPicker, fixedPlain, followPlain
    var id: String { rawValue }
    var isFixed: Bool { self == .fixedPicker || self == .fixedPlain }
    var isPlain: Bool { self == .fixedPlain || self == .followPlain }
    var title: String {
        switch self {
        case .fixedPicker: "A 相册·固定尺寸"
        case .followPicker: "B 相册·跟着面板"
        case .fixedPlain: "C 色块·固定尺寸"
        case .followPlain: "D 色块·跟着面板"
        }
    }
}

#if os(iOS)
/// 和 `.large` 一样高（系统给的最大高度），顺手记下这个高度给附件面板定尺寸。
/// 面板先按档位定高度再排里面的内容，所以内容第一次排版时这里已经有值了。
private struct FullSheetDetent: CustomPresentationDetent {
    nonisolated(unsafe) static var lastHeight: CGFloat?

    static func height(in context: Context) -> CGFloat? {
        lastHeight = context.maxDetentValue
        return context.maxDetentValue
    }
}
#endif

/// 会话顶上浮在消息上面的状态：玻璃托底（硬规则 3：悬浮在滚动内容上的才用玻璃），不然字和气泡叠在一起。
private struct FloatingStatus: View {
    let tone: StatusTone
    let title: String
    let detail: String

    var body: some View {
        StatusCard(tone: tone, title: title, detail: detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .beamCard)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
    }
}

/// 会话顶上：有人的加密身份变了（docs/M2.md §2.3）。浮在消息上面，玻璃托底；
/// 左边红字标题 + 一句说明（没成功时换成红字原因），右边一个小按钮确认。几个人一起变了就一起确认。
private struct IdentityChangeBanner: View {
    let changes: [IdentityChange]
    let isWorking: Bool
    let error: String?
    let confirm: () -> Void

    private var title: String {
        guard let first = changes.first else { return "" }
        return changes.count == 1 ? "\(first.name) 的加密身份变了" : "\(first.name) 等 \(changes.count) 人的加密身份变了"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StatusTone.danger.color)
                Group {
                    if let error {
                        Text(error).foregroundStyle(StatusTone.danger.color)
                    } else {
                        Text("可能是换了手机或重装。拿不准就先问一句再确认。").foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            // 不用玻璃按钮：外面已经是玻璃了，不叠两层（硬规则 3）。
            Button(action: confirm) {
                ZStack {
                    Text(error == nil ? "确认继续" : "重试").opacity(isWorking ? 0 : 1)
                    if isWorking { ProgressView().controlSize(.small) }
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .disabled(isWorking)
            .contentShape(Rectangle().inset(by: -8))
            .accessibilityIdentifier("identity-change-confirm")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .beamCard)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
