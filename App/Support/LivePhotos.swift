import BeamCore
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 实况照片：发送时从相册拿配对的视频，接收后还原成实况照片播放、存回相册。
/// 消息格式见 `LivePhotoContent`。
enum LivePhotos {
    enum PairedVideo {
        /// 不是实况照片。
        case none
        case video(URL)
        /// 是实况照片，但视频没拿到（还在 iCloud 上没下下来、空间不够等）。
        case failed
    }

    /// 相册里选的这一项是实况照片的话，把配对的视频（.mov 原文件）拷出来。
    /// 照片那一份照旧用 `PickedOriginal` 拿原文件（HEIC），两份文件里的配对标识是同一个。
    /// 不先看 `supportedContentTypes`：按原始格式（`.current`）取时，实况照片可能只报静态图的类型。
    static func pairedVideo(of item: PhotosPickerItem) async -> PairedVideo {
        guard let livePhoto = try? await item.loadTransferable(type: PHLivePhoto.self) else { return .none }
        guard
            let resource = PHAssetResource.assetResources(for: livePhoto).first(where: { $0.type == .pairedVideo }),
            let folder = try? OutgoingFiles.stagingFolder()
        else { return .failed }
        let destination = folder.appending(path: resource.originalFilename.isEmpty ? "LivePhoto.mov" : resource.originalFilename)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: destination, options: options) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            return .video(destination)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return .failed
        }
    }

    /// 照片和视频两份文件拼回一个实况照片（系统按两份文件里的配对标识认）。
    @MainActor static func load(photo: URL, video: URL) async -> PHLivePhoto? {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Unchecked<PHLivePhoto?>, Never>) in
            let once = ResumeOnce()
            PHLivePhoto.request(
                withResourceFileURLs: [photo, video], placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit
            ) { livePhoto, info in
                // 会先回调一次低质量的，等最终那次；出错或取消也只回一次。
                let degraded = (info[PHLivePhotoInfoIsDegradedKey] as? Bool) ?? false
                guard !degraded || livePhoto == nil, once.claim() else { return }
                continuation.resume(returning: Unchecked(value: livePhoto))
            }
        }
        return result.value
    }

    /// PHLivePhoto 不是 Sendable，只在回调和主线程之间递一下。
    struct Unchecked<Value>: @unchecked Sendable {
        let value: Value
    }

    /// 回调可能来好几次，只让第一次有效的那次继续。
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func claim() -> Bool {
            lock.withLock {
                guard !done else { return false }
                done = true
                return true
            }
        }
    }

    #if os(iOS)
    /// 原文件原样存进相册；有视频就和照片一起存成同一张实况照片（只要“添加到相册”的权限）。
    static func save(photo: URL, video: URL?) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ChatServiceError.failed(String(localized: "没有存到相册的权限。去“设置 → Beam → 照片”打开“仅添加”"))
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: photo, options: nil)
                if let video { request.addResource(with: .pairedVideo, fileURL: video, options: nil) }
            }
        } catch {
            throw ChatServiceError.failed(String(localized: "没存进相册，请再试一次"))
        }
    }
    #endif
}

/// 下好的一张实况照片（照片 + 视频两份文件）。
struct LivePhotoFiles: Identifiable, Equatable {
    let photo: URL
    let video: URL
    var id: URL { photo }
}

/// 点开实况照片：全屏看，打开时自动播一遍，按住再播；iPhone 上可以存回相册（还是实况照片）。
struct LivePhotoViewer: View {
    let files: LivePhotoFiles

    @Environment(\.dismiss) private var dismiss
    @State private var livePhoto: PHLivePhoto?
    @State private var failed = false
    @State private var isSaving = false
    @State private var saved = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let livePhoto {
                    LivePhotoPlayer(livePhoto: livePhoto)
                        .ignoresSafeArea(edges: .bottom)
                } else if failed {
                    ContentUnavailableView("实况照片打不开", systemImage: "livephoto.slash")
                        .foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle("实况照片")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            #endif
            .toolbar {
                // iOS 下拉就能关（规范第 14 条，不放多余的关闭按钮）；Mac 的 Sheet 没有手势，要留一个。
                #if os(macOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
                #endif
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Label(saved ? String(localized: "已存到相册") : String(localized: "存到相册"), systemImage: saved ? "checkmark" : "square.and.arrow.down")
                        }
                    }
                    .disabled(livePhoto == nil || isSaving || saved)
                }
                #endif
            }
            .alert("没成功", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") {}
            } message: {
                Text(error ?? "")
            }
        }
        .task {
            livePhoto = await LivePhotos.load(photo: files.photo, video: files.video)
            failed = livePhoto == nil
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
    }

    #if os(iOS)
    private func save() {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await LivePhotos.save(photo: files.photo, video: files.video)
                saved = true
            } catch {
                self.error = error.userMessage
            }
        }
    }
    #endif
}

/// 系统的实况照片视图：出现时播一遍，之后按住（Mac 上悬停）再播。
#if os(iOS)
private struct LivePhotoPlayer: UIViewRepresentable {
    let livePhoto: PHLivePhoto

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.livePhoto = livePhoto
        view.startPlayback(with: .full)
        return view
    }

    func updateUIView(_ view: PHLivePhotoView, context: Context) {
        if view.livePhoto !== livePhoto { view.livePhoto = livePhoto }
    }
}
#else
private struct LivePhotoPlayer: NSViewRepresentable {
    let livePhoto: PHLivePhoto

    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .aspectFit
        view.livePhoto = livePhoto
        view.startPlayback(with: .full)
        return view
    }

    func updateNSView(_ view: PHLivePhotoView, context: Context) {
        if view.livePhoto !== livePhoto { view.livePhoto = livePhoto }
    }
}
#endif

/// 气泡里照片左上角的“实况”小标。
struct LivePhotoBadge: View {
    var body: some View {
        Label("实况", systemImage: "livephoto")
            .font(.caption2.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            // 浮在照片上的小标用玻璃（硬规则 3），不用旧的磨砂材质。
            .glassEffect(.regular, in: Capsule())
            .padding(8)
            .accessibilityHidden(true)
    }
}
