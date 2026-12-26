#if os(iOS)
import Photos
import SwiftUI

/// 附件面板里的相册网格（自己画的，原因见 `PhotoGridModel`）：三列方格，新的在前；
/// 点一下选中、再点取消，右上角圆圈里是选的顺序（最多 `limit` 个）；视频右下角标时长。
/// 只给了部分照片时顶上一行提示，能去多选几张；没给权限时说明一下，能去设置或改用系统的选择器。
struct PhotoGrid: View {
    let model: PhotoGridModel
    @Binding var selection: [String]
    let limit: Int
    /// 没给相册权限时，改用系统的照片选择器。
    let useSystemPicker: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var width: CGFloat = 0

    private static let columns = 3
    private static let spacing: CGFloat = 2

    var body: some View {
        Group {
            switch model.access {
            case .unknown:
                // 系统正弹着授权框，后面不放动画。
                Color.clear
            case .denied:
                denied
            case .full, .limited:
                grid
            }
        }
        .task { await model.start() }
        // 从“设置”里打开了权限再回来：重新看权限、读相册（start 会重新取，不会重复登记监听）。
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.start() } }
        }
        .onDisappear { model.stop() }
        // 照片被删了、“部分照片”范围改小了：已选的里面不在了的去掉，不然“已选 N 项”虚高、发的时候报错（#67）。
        .onChange(of: model.revision) {
            let remaining = model.existing(selection)
            if remaining != selection { selection = remaining }
        }
    }

    private var side: CGFloat {
        let columns = CGFloat(Self.columns)
        return max((width - Self.spacing * (columns - 1)) / columns, 0)
    }

    private var grid: some View {
        ScrollView {
            if model.access == .limited {
                limitedNotice
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns),
                spacing: Self.spacing
            ) {
                if let assets = model.assets {
                    ForEach(0..<assets.count, id: \.self) { index in
                        let asset = assets.object(at: index)
                        // 按照片定身份：相册变了（加了、删了照片）同一个位置换成别的照片时，
                        // 格子连同已经显示的小图一起换掉，不会显示旧图、点了却选中新的那张。
                        cell(asset)
                            .id(asset.localIdentifier)
                    }
                }
            }
        }
        // 选了以后底部浮着“发送”：最后一排也能滑到它上面。
        .contentMargins(.bottom, selection.isEmpty ? 0 : 100, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay {
            if let assets = model.assets, assets.count == 0 {
                EmptyState(
                    title: model.access == .limited ? String(localized: "还没有选照片") : String(localized: "相册是空的"),
                    message: model.access == .limited ? String(localized: "点上面的“选照片”，选几张给 Beam。") : String(localized: "拍了照片、录了视频后会出现在这里。"),
                    art: .media
                )
                .upperThird()
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private func cell(_ asset: PHAsset) -> some View {
        let id = asset.localIdentifier
        let order = selection.firstIndex(of: id).map { $0 + 1 }
        let full = selection.count >= limit
        return PhotoCell(
            model: model,
            asset: asset,
            pixelSide: side * displayScale,
            order: order,
            dimmed: order == nil && full
        ) {
            if let index = selection.firstIndex(of: id) {
                selection.remove(at: index)
            } else if !full {
                selection.append(id)
            }
        }
    }

    private var limitedNotice: some View {
        HStack(spacing: 12) {
            Text("Beam 只能看到你选的部分照片")
                .font(.footnote)
                .foregroundStyle(.beamSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("选照片") { model.manageLimitedSelection() }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var denied: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                String(localized: "没有相册权限"),
                systemImage: "photo.on.rectangle",
                description: Text("在“设置 → Beam → 照片”里打开，就能在这里直接选。也可以先用系统的照片选择器。")
            )
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("去设置").frame(maxWidth: .infinity)
                }
                .secondaryCapsule()
                Button(action: useSystemPicker) {
                    Text("系统相册").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
            }
            .frame(width: 232)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 一格：方形小图，右上角选择圆圈，视频右下角时长，实况照片左上角标记。
private struct PhotoCell: View {
    let model: PhotoGridModel
    let asset: PHAsset
    let pixelSide: CGFloat
    let order: Int?
    let dimmed: Bool
    let toggle: () -> Void

    @State private var image: UIImage?

    var body: some View {
        Button(action: toggle) {
            Color(.secondarySystemFill)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .clipped()
                .overlay {
                    // 选中的压暗一点，选满了没选的也淡下去。
                    if order != nil {
                        Color.black.opacity(0.18)
                    } else if dimmed {
                        Color(.systemBackground).opacity(0.5)
                    }
                }
                .overlay(alignment: .bottom) { badges }
                .overlay(alignment: .topTrailing) { SelectionMark(order: order).padding(6) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 带上修改时间：照片编辑、裁剪或复原后小图跟着换，和发出去的那份一致（#67）。
        .task(id: TaskKey(id: asset.localIdentifier, modified: asset.modificationDate, side: pixelSide)) {
            guard pixelSide > 0 else { return }
            for await thumbnail in model.thumbnails(for: asset, side: pixelSide) {
                image = thumbnail
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(order.map { String(localized: "已选，第 \($0) 个") } ?? "")
        .accessibilityAddTraits(order != nil ? .isSelected : [])
    }

    private struct TaskKey: Hashable {
        let id: String
        let modified: Date?
        let side: CGFloat
    }

    @ViewBuilder private var badges: some View {
        let isVideo = asset.mediaType == .video
        let isLive = asset.mediaSubtypes.contains(.photoLive)
        if isVideo || isLive {
            HStack {
                if isLive {
                    Image(systemName: "livephoto")
                }
                Spacer(minLength: 0)
                if isVideo {
                    Text(Duration.seconds(asset.duration.rounded()).formatted(.time(pattern: .minuteSecond)))
                        .monospacedDigit()
                }
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private var accessibilityLabel: String {
        let kind = asset.mediaType == .video ? String(localized: "视频") : (asset.mediaSubtypes.contains(.photoLive) ? String(localized: "实况照片") : String(localized: "照片"))
        guard let date = asset.creationDate else { return kind }
        return String(localized: "\(kind)，\(date.formatted(date: .abbreviated, time: .shortened))")
    }
}

/// 右上角的选择圆圈：没选是白圈，选了是蓝底白字的顺序号（蓝色表示选中，硬规则 21）。
private struct SelectionMark: View {
    let order: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let order {
                Circle().fill(Color.accentColor)
                Text("\(order)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            } else {
                Circle().fill(.black.opacity(0.15))
                Circle().strokeBorder(.white, lineWidth: 1.5)
            }
        }
        .frame(width: 24, height: 24)
        .shadow(color: .black.opacity(0.2), radius: 1)
        .animation(Motion.snappy(reduceMotion), value: order)
    }
}
#endif
