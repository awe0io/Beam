import BeamCore
import QuickLook
import SwiftUI

/// 一个会话的“照片和文件”（聊天详情里进来；文件页放“我的设备”的）：按天分组、从新到旧，
/// 照片和视频排成网格，文档和语音排成列表；顶部筛选胶囊 全部 / 照片 / 视频 / 文档（docs/DESIGN.md“文件页”）。
/// 数据是 SDK 只留附件的时间线（`ChatService.openMedia`），往下滑到底接着往前翻。点开和会话里一样：下载原文件再打开。
struct MediaBrowserView: View {
    /// nil：“我的设备”。
    let roomID: String?
    /// 筛选胶囊下面的一句说明（文件页用）。
    var note: String?

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: ConversationModel
    @State private var filter: MediaLibrary.Filter = .all
    @State private var openAttempt = 0

    init(roomID: String?, note: String? = nil) {
        self.roomID = roomID
        self.note = note
        let model = ConversationModel()
        model.mediaOnly = true
        _model = State(initialValue: model)
    }

    private var route: ChatRoute {
        roomID.map { .room(id: $0, name: "", isDirect: false) } ?? .myDevices
    }

    var body: some View {
        content
            .background(Color.beamBackground)
            .task(id: openAttempt) { await model.run(route, chat: app.chat) }
            .quickLookPreviewUnlessLocked($model.previewURL)
            #if os(iOS)
            .fullScreenCover(item: $model.viewedImage) { ImageViewer(gallery: $0) }
            #endif
            .sheet(item: $model.livePhoto) { LivePhotoViewer(files: $0) }
            .topNotice(String(localized: "没成功"), message: $model.error)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            EmptyState(title: String(localized: "没打开"), systemImage: "photo.on.rectangle.angled", message: message) {
                model.prepareRetry()
                openAttempt += 1
            }
        case .ready:
            library
        }
    }

    private var library: some View {
        // 分组标题的“今天 / 昨天”过了零点要跟着变（DayClock）。
        let sections = MediaLibrary.sections(model.messages, filter: filter, now: DayClock.shared.today)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                filterBar
                    .padding(.vertical, 3)
                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 4)
                }
                ForEach(sections) { section in
                    sectionView(section)
                }
                footer(isEmpty: sections.isEmpty)
            }
            .padding(.bottom, 24)
            .animation(Motion.standard(reduceMotion), value: filter)
        }
    }

    // MARK: 筛选

    /// 一排玻璃胶囊（docs/DESIGN.md“快捷选项”）：选中的叠一层淡强调色、字用强调色，字重不变；大字号下贴满左右边横向滚。
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(MediaLibrary.Filter.allCases) { option in
                        let selected = option == filter
                        Button {
                            filter = option
                        } label: {
                            Text(option.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(selected ? Color.accentColor : .primary)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 34)
                                .glassEffect(selected ? .regular.tint(Color.accentColor.opacity(0.22)).interactive() : .regular.interactive(),
                                             in: Capsule())
                                // 胶囊 34 高，上下各补 5 的透明边到 44 好点（第二轮审查）。在横向 ScrollView 里，
                                // 补出去的点不到，所以真占排版：外面的上下边距相应减 5，整体位置不变。
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .sensoryFeedback(.selection, trigger: filter)
    }

    // MARK: 一天

    @ViewBuilder private func sectionView(_ section: MediaLibrary.Section) -> some View {
        Text(section.title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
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
            .background(Color.beamSurface, in: .beamCard)
            .clipShape(.beamCard)
            .padding(.horizontal, 16)
            .padding(.top, section.media.isEmpty ? 0 : 8)
        }
    }

    // MARK: 底部

    /// 还没翻到头：转圈，出现在屏幕上就接着往前翻（一页没有附件也接着翻，靠 `olderPages` 重新触发）。
    private var emptyTitle: String {
        switch filter {
        case .all: String(localized: "还没有照片和文件")
        case .photos: String(localized: "还没有照片")
        case .videos: String(localized: "还没有视频")
        case .documents: String(localized: "还没有文档")
        }
    }

    @ViewBuilder private func footer(isEmpty: Bool) -> some View {
        if !model.reachedStart {
            if model.olderFailed {
                Button("没加载出更早的，点一下重试") { model.loadOlder() }
                    .font(.footnote)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .task(id: model.olderPages) { model.loadOlder() }
            }
        } else if isEmpty {
            ContentUnavailableView(
                emptyTitle,
                systemImage: "photo.on.rectangle",
                // 文件页只看“我的设备”：别说成“聊天里”的都在这儿。
                description: Text(roomID == nil
                                  ? String(localized: "在“我的设备”里收发的照片、视频和文件会按日期收在这里。")
                                  : String(localized: "这个聊天里收发的照片、视频和文件会按日期收在这里。"))
            )
            .padding(.top, 48)
        }
    }
}

/// 网格里的一格：方形缩略图，视频右下角时长、实况照片左上角标记；下载原文件时压一层进度。
private struct MediaCell: View {
    let item: MediaLibrary.Item
    let model: ConversationModel

    @State private var image: CGImage?

    private var shouldLoad: Bool { model.shouldLoadImage(item.attachment, isSending: false) }

    var body: some View {
        Button {
            model.open(item.attachment, messageID: item.messageID)
        } label: {
            Color.beamSurface
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else if !item.attachment.hasImagePreview {
                        // 没有预览小图的视频：不下原视频，点开再下。
                        Image(systemName: "video.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    } else if !shouldLoad {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if item.attachment.kind == .video {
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
                    if item.attachment.livePhotoVideo != nil { LivePhotoBadge() }
                }
                .overlay {
                    if model.downloading.contains(item.messageID) {
                        ZStack {
                            Color.black.opacity(0.3)
                            if let progress = model.downloadProgress[item.messageID] {
                                Text("\(Int(progress * 100))%")
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                            } else {
                                ProgressView().tint(.white)
                            }
                        }
                    }
                }
                .clipped()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .task(id: shouldLoad) {
            guard shouldLoad, image == nil, item.attachment.hasImagePreview else { return }
            image = await model.thumbnail(for: item.attachment)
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

/// 列表里的一个文档或语音：图标、文件名、“大小 · 谁发的 · 时间”；下载时行尾转圈。
private struct FileRow: View {
    let item: MediaLibrary.Item
    let model: ConversationModel

    var body: some View {
        Button {
            model.open(item.attachment, messageID: item.messageID)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.attachment.kind == .audio ? "waveform" : "doc.fill")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.attachment.filename)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if model.downloading.contains(item.messageID) {
                    if let progress = model.downloadProgress[item.messageID] {
                        Text("\(Int(progress * 100))%")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(StatusTone.progress.color)
                    } else {
                        ProgressView()
                    }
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
