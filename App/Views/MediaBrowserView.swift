import BeamCore
import QuickLook
import SwiftUI

/// 一个会话的“照片和文件”（从聊天详情推进来；“我的设备”没有详情页，点顶上的头像或名字直接到这）：按天分组、从新到旧，
/// 照片和视频排成网格，文档和语音排成列表；右上角一个筛选菜单 全部 / 照片 / 视频 / 文档（docs/DESIGN.md“照片和文件”）。
/// 数据是 SDK 只留附件的时间线（`ChatService.openMedia`），往下滑到底接着往前翻。点开和会话里一样：下载原文件再打开。
struct MediaBrowserView: View {
    /// nil：“我的设备”。
    let roomID: String?

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: ConversationModel
    @State private var lifetime = ConversationLifetime()
    @State private var filter: MediaLibrary.Filter = .all
    @State private var openAttempt = 0

    init(roomID: String?) {
        self.roomID = roomID
        let model = ConversationModel()
        model.mediaOnly = true
        _model = State(initialValue: model)
    }

    private var route: ChatRoute {
        roomID.map { .room(id: $0, name: "", isDirect: false) } ?? .myDevices
    }

    var body: some View {
        content
            .background(Color.beamChatBackground)
            .navigationTitle("照片和文件")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            // 从会话页、详情页推进来，那边已经藏了底栏，这页也要藏，不然底栏跟着冒出来。
            .hidesTabBarWithTransition()
            .onAppear { lifetime.model = model }
            .task(id: openAttempt) { await model.run(route, chat: app.chat) }
            .quickLookPreviewUnlessLocked($model.previewURL)
            #if os(iOS)
            .fullScreenCover(item: $model.viewedImage) { ImageViewer(gallery: $0) }
            #endif
            .sheet(item: $model.livePhoto) { LivePhotoViewer(files: $0) }
            .modifier(SensitiveOpenConfirmation(model: model))
            .topNotice(String(localized: "没成功"), message: $model.error)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { filterMenu }
            }
            .sensoryFeedback(.selection, trigger: filter)
    }

    @ViewBuilder private var content: some View {
        if case .failed(let message) = model.phase {
            FailedState(title: String(localized: "没打开"), systemImage: "photo.on.rectangle.angled", message: message) {
                model.prepareRetry()
                openAttempt += 1
            }
        } else {
            // 打开、取第一页是同一次等待：都由 `footer` 里的骨架顶着。
            library
        }
    }

    private var library: some View {
        // 分组标题的“今天 / 昨天”过了零点要跟着变（DayClock）。
        let sections = MediaLibrary.sections(model.messages, filter: filter, now: DayClock.shared.today)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(sections) { section in
                    sectionView(section)
                }
                footer(isEmpty: sections.isEmpty)
            }
            .padding(.bottom, 24)
            .animation(Motion.standard(reduceMotion), value: filter)
        }
        // 离底还有一屏就先翻下一页，一般滑到时已经在了。
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height < geometry.containerSize.height
        } action: { _, isNearEnd in
            if isNearEnd { model.loadOlder(automatic: true) }
        }
    }

    // MARK: 筛选

    /// 右上角一个系统菜单（硬规则 1：单选用菜单）。筛了不是“全部”时图标换成实心的，看得出现在筛着。
    private var filterMenu: some View {
        Menu {
            Picker("筛选", selection: $filter) {
                ForEach(MediaLibrary.Filter.allCases) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option)
                }
            }
        } label: {
            Label("筛选", systemImage: filter == .all
                  ? "line.3.horizontal.decrease"
                  : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityValue(filter.title)
        .accessibilityIdentifier("media-filter")
    }

    // MARK: 一天

    @ViewBuilder private func sectionView(_ section: MediaLibrary.Section) -> some View {
        Text(section.title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.beamSecondary)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 7)
        if !section.media.isEmpty {
            // 和“照片”App 一样铺满左右、格子间 2pt；手机一排 3～4 格，宽屏自动多排几格。
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 180), spacing: 2)], spacing: 2) {
                ForEach(section.media) { item in
                    MediaCell(item: item, model: model)
                }
            }
        }
        if !section.files.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(section.files.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        HairlineDivider(leading: 60)
                    }
                    FileRow(item: item, model: model)
                }
            }
            .background(Color.incomingBubble, in: .beamCard)
            .clipShape(.beamCard)
            .padding(.horizontal, 16)
            .padding(.top, section.media.isEmpty ? 0 : 8)
        }
    }

    // MARK: 底部

    private var emptyTitle: String {
        switch filter {
        case .all: String(localized: "还没有照片和文件")
        case .photos: String(localized: "还没有照片")
        case .videos: String(localized: "还没有视频")
        case .documents: String(localized: "还没有文档")
        }
    }

    /// 还没翻到头：出现在屏幕上就接着往前翻（一页没有附件也接着翻，靠 `olderPages` 重新触发）。
    /// 一张都还没有时放骨架，已经有了的放三个小点。
    @ViewBuilder private func footer(isEmpty: Bool) -> some View {
        if !model.reachedStart {
            if model.olderFailed {
                RetryNote(message: String(localized: "没加载出更早的")) { model.loadOlder() }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ZStack {
                    if isEmpty {
                        MediaSkeleton()
                    } else {
                        Delayed { WaitingDots() }
                            .foregroundStyle(.beamSecondary)
                            .padding(.vertical, 24)
                    }
                }
                .frame(maxWidth: .infinity)
                .task(id: model.olderPages) { model.loadOlder(automatic: true) }
            }
        } else if isEmpty {
            EmptyState(
                title: emptyTitle,
                message: roomID == nil
                    ? String(localized: "在“我的设备”里收发的照片、视频和文件会按日期收在这里。")
                    : String(localized: "这个聊天里收发的照片、视频和文件会按日期收在这里。"),
                art: .media
            )
            .padding(.top, 72)
        }
    }
}

/// 网格里的一格：方形缩略图，视频右下角时长、实况照片左上角标记；下载原文件时压一层进度。
private struct MediaCell: View {
    let item: MediaLibrary.Item
    let model: ConversationModel

    @Environment(AppModel.self) private var app
    @State private var image: CGImage?
    @State private var sensitive = SensitiveMedia.shared

    private var shouldLoad: Bool { model.shouldLoadImage(item.attachment, isSending: false) }
    private var needsCheck: Bool { sensitive.shouldCheck(kind: item.attachment.kind, isOwn: item.isOwn) }
    private var verdict: SensitiveVerdict? { sensitive.effectiveVerdict(for: item.attachment.source) }
    private var coverVerdict: SensitiveVerdict? {
        sensitive.coverVerdict(source: item.attachment.source, kind: item.attachment.kind, isOwn: item.isOwn)
    }
    private var canShowPixels: Bool { shown != nil && (!needsCheck || verdict != nil) }
    /// 解码过的直接从内存里拿，第一帧就有图，不先闪一下灰块。露不露出来照样要过 `canShowPixels`。
    private var shown: CGImage? { image ?? ThumbnailCache.image(for: item.attachment) }

    var body: some View {
        Button {
            if coverVerdict != nil {
                sensitive.reveal(item.attachment.source)
                return
            }
            model.open(item.attachment, messageID: item.messageID, isOwn: item.isOwn)
        } label: {
            Color.incomingBubble
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let shown, canShowPixels {
                        Image(decorative: shown, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: coverVerdict == nil ? 0 : 22)
                    } else if needsCheck, shown != nil, verdict == nil {
                        Delayed { WaitingDots() }
                            .foregroundStyle(.beamSecondary)
                    } else if !item.attachment.hasImagePreview {
                        // 没有预览小图的视频：不下原视频，点开再下。
                        Image(systemName: "video.fill")
                            .font(.title3)
                            .foregroundStyle(.beamSecondary)
                    } else if !shouldLoad {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3)
                            .foregroundStyle(.beamSecondary)
                    }
                }
                .overlay {
                    if let coverVerdict {
                        SensitiveMediaCover(verdict: coverVerdict, compact: true)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if coverVerdict == nil, item.attachment.kind == .video {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                            if let duration = item.attachment.duration, duration > 0 {
                                Text(Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                                    .monospacedDigit()
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if coverVerdict == nil, item.attachment.livePhotoVideo != nil { LivePhotoBadge() }
                }
                .overlay {
                    if model.downloading.contains(item.messageID) {
                        ZStack {
                            Color.black.opacity(0.3)
                            TransferRing(value: model.downloadProgress[item.messageID], size: 40, showsPercent: false)
                        }
                    }
                }
                .clipped()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .task(id: ThumbnailKey(shouldLoad: shouldLoad, checksSensitive: sensitive.isEnabled,
                               opens: model.opens, isOnline: app.syncStatus == .online)) {
            guard shouldLoad, item.attachment.hasImagePreview else { return }
            let loaded: CGImage?
            if let image {
                loaded = image
            } else {
                loaded = await model.thumbnail(for: item.attachment)
            }
            guard let loaded, !Task.isCancelled else { return }
            if needsCheck, sensitive.verdict(forThumbnail: item.attachment.source) == nil {
                await sensitive.checkThumbnail(loaded, for: item.attachment.source)
            }
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }

    private var label: String {
        let time = item.date.formatted(date: .omitted, time: .shortened)
        switch (item.attachment.kind == .video, item.isOwn) {
        case (true, true): return String(localized: "视频，自己发的，\(time)")
        case (true, false): return String(localized: "视频，\(item.senderName)发的，\(time)")
        case (false, true): return String(localized: "照片，自己发的，\(time)")
        case (false, false): return String(localized: "照片，\(item.senderName)发的，\(time)")
        }
    }
}

/// 列表里的一个文档或语音：图标、文件名、“大小 · 谁发的 · 时间”；下载时行尾一个进度圈，再点一下取消。
private struct FileRow: View {
    let item: MediaLibrary.Item
    let model: ConversationModel

    var body: some View {
        Button {
            model.open(item.attachment, messageID: item.messageID, isOwn: item.isOwn)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.attachment.kind == .audio ? "waveform" : "doc.fill")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(Color.beamSecondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.attachment.filename)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.beamSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if model.downloading.contains(item.messageID) {
                    TransferRing(value: model.downloadProgress[item.messageID], color: .accentColor, size: 26, showsPercent: false)
                }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 53)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        if let size = item.attachment.size { parts.append(FileSize.string(bytes: size)) }
        parts.append(item.isOwn ? String(localized: "自己") : item.senderName)
        parts.append(item.date.formatted(date: .omitted, time: .shortened))
        return parts.joined(separator: " · ")
    }
}

private extension MediaLibrary.Filter {
    var systemImage: String {
        switch self {
        case .all: "square.grid.2x2"
        case .photos: "photo"
        case .videos: "video"
        case .documents: "doc"
        }
    }
}
