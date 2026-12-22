import BeamCore
import CoreGraphics
import Observation
import SensitiveContentAnalysis
import SwiftUI

/// 本机敏感图片 / 视频识别结果（只存内存，不上报、不写服务器，docs/APPLE_SERVICES.md 第 3 项）。
/// 判断失败和“不敏感”严格分开：失败照样盖上，提示“没法检查”。
enum SensitiveVerdict: Equatable, Sendable {
    case safe
    case sensitive
    case failed
}

/// 敏感内容检测底层：真机用 Apple 的 `SensitiveContentAnalysis`，测试注入桩。
protocol SensitiveContentBackend: Sendable {
    var isEnabled: Bool { get }
    func analyze(image: CGImage) async throws -> Bool
    func analyze(imageFile: URL) async throws -> Bool
    func analyze(videoFile: URL) async throws -> Bool
}

struct AppleSensitiveContentBackend: SensitiveContentBackend {
    var isEnabled: Bool {
        SCSensitivityAnalyzer().analysisPolicy != .disabled
    }

    func analyze(image: CGImage) async throws -> Bool {
        try await SCSensitivityAnalyzer().analyzeImage(image).isSensitive
    }

    func analyze(imageFile: URL) async throws -> Bool {
        try await SCSensitivityAnalyzer().analyzeImage(at: imageFile).isSensitive
    }

    func analyze(videoFile: URL) async throws -> Bool {
        let handler = SCSensitivityAnalyzer().videoAnalysis(forFileAt: videoFile)
        return try await handler.hasSensitiveContent().isSensitive
    }
}

/// 别人发来的图片、视频在本机的敏感内容检查与遮盖状态（全 App 共用一份内存缓存）。
///
/// - 只有系统“敏感内容警告”开启（且包签有 `com.apple.developer.sensitivecontentanalysis.client`）时运行，Beam 不另设开关。
/// - 只检查别人发来的（`!isOwn`）图片和视频；自己发的和“我的设备”里的不检查。
/// - 退到后台或应用锁上锁时重新盖上全部已点开的项；退出登录清空全部内存结果。
@MainActor
@Observable
final class SensitiveMedia {
    static let shared = SensitiveMedia()

    /// 系统是否开启了敏感内容警告（免签包、Mac 或用户关着系统开关时都是 false）。
    private(set) var isEnabled: Bool
    /// 内存里的检查结果：`"thumb:<source>"` 和 `"file:<source>"`。
    private(set) var verdicts: [String: SensitiveVerdict] = [:]
    /// 本次前台已经由用户主动点开查看的附件 `source`；退后台、上锁就清空。
    private(set) var revealed: Set<String> = []
    /// 每次重新盖上或清空时加一，让开着的快速查看 / 实况照片页收起敏感内容。
    private(set) var revealGeneration = 0

    @ObservationIgnored private let backend: any SensitiveContentBackend
    @ObservationIgnored private var inFlight: [String: Task<SensitiveVerdict, Never>] = [:]
    @ObservationIgnored private var cacheGeneration = 0

    init(backend: any SensitiveContentBackend = AppleSensitiveContentBackend()) {
        self.backend = backend
        self.isEnabled = backend.isEnabled
    }

    /// 回到前台时重新读一次系统开关（用户可能刚在系统设置里打开或关闭）。
    /// 从关闭变成开启时推进 `revealGeneration`，让已经打开的未检查视频 / 实况照片收起（Codex 审查）。
    func refreshPolicy() {
        let enabled = backend.isEnabled
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            revealGeneration += 1
        }
    }

    /// 只有系统开启且是别人发来的图片或视频才需要检查。
    func shouldCheck(kind: ChatMessage.AttachmentKind, isOwn: Bool) -> Bool {
        isEnabled && !isOwn && (kind == .image || kind == .video)
    }

    func verdict(forThumbnail source: String) -> SensitiveVerdict? {
        verdicts[Self.thumbKey(source)]
    }

    func verdict(forFile source: String) -> SensitiveVerdict? {
        verdicts[Self.fileKey(source)]
    }

    /// 综合该附件的缩略图和原文件结果：任一敏感即敏感，原文件结果优先于缩略图。
    func effectiveVerdict(for source: String) -> SensitiveVerdict? {
        let thumb = verdicts[Self.thumbKey(source)]
        let file = verdicts[Self.fileKey(source)]
        if thumb == .sensitive || file == .sensitive { return .sensitive }
        if let file { return file }
        return thumb
    }

    func isRevealed(_ source: String) -> Bool {
        revealed.contains(source)
    }

    /// 当前是否处于“应盖住且已有明确警告结果”（敏感或没法检查），nil 表示不需要盖或还在检查中。
    func coverVerdict(source: String, kind: ChatMessage.AttachmentKind, isOwn: Bool) -> SensitiveVerdict? {
        guard shouldCheck(kind: kind, isOwn: isOwn), !revealed.contains(source) else { return nil }
        guard let verdict = effectiveVerdict(for: source), verdict != .safe else { return nil }
        return verdict
    }

    /// 正在检查或有警告且未点开时，都不能露出原图（判断完之前只显示占位）。
    func isCovered(source: String, kind: ChatMessage.AttachmentKind, isOwn: Bool) -> Bool {
        guard shouldCheck(kind: kind, isOwn: isOwn), !revealed.contains(source) else { return false }
        guard let verdict = effectiveVerdict(for: source) else { return true }
        return verdict != .safe
    }

    /// 原文件是否还没通过检查（导出、分享或快速查看用）：要求原文件已检完，且综合缩略图和原文件都安全（Codex 审查）。
    func isFileCovered(source: String, kind: ChatMessage.AttachmentKind, isOwn: Bool) -> Bool {
        guard shouldCheck(kind: kind, isOwn: isOwn), !revealed.contains(source) else { return false }
        guard verdict(forFile: source) != nil, let effective = effectiveVerdict(for: source) else { return true }
        return effective != .safe
    }

    func reveal(_ source: String) {
        revealed.insert(source)
    }

    /// 退到后台或上锁：把之前点开的敏感内容重新盖上。
    func hideAllRevealed() {
        revealed.removeAll()
        revealGeneration += 1
    }

    /// 退出登录、令牌失效、注销：清空全部内存结果和在跑的任务。
    func clear() {
        cacheGeneration += 1
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        verdicts.removeAll()
        revealed.removeAll()
        revealGeneration += 1
    }

    @discardableResult
    func checkThumbnail(_ image: CGImage, for source: String) async -> SensitiveVerdict {
        await analyze(key: Self.thumbKey(source)) { [backend] in
            try await backend.analyze(image: image)
        }
    }

    @discardableResult
    func checkImageFile(_ url: URL, for source: String) async -> SensitiveVerdict {
        await analyze(key: Self.fileKey(source)) { [backend] in
            try await backend.analyze(imageFile: url)
        }
    }

    @discardableResult
    func checkVideoFile(_ url: URL, for source: String) async -> SensitiveVerdict {
        await analyze(key: Self.fileKey(source)) { [backend] in
            try await backend.analyze(videoFile: url)
        }
    }

    /// 实况照片同时检查静态图和配套视频，并把合并结果记到该附件的 `file` 结果里（视频敏感也会让气泡一起盖上）。
    @discardableResult
    func checkLivePhoto(photo: URL, video: URL, for source: String) async -> SensitiveVerdict {
        guard isEnabled else { return .safe }
        let generation = cacheGeneration
        async let photoVerdict = checkImageFile(photo, for: source)
        async let videoVerdict = analyze(key: Self.liveVideoKey(source)) { [backend] in
            try await backend.analyze(videoFile: video)
        }
        let combined = Self.combine(await photoVerdict, await videoVerdict)
        if cacheGeneration == generation, combined != .safe {
            verdicts[Self.fileKey(source)] = combined
        }
        return combined
    }

    /// 实况照片同时检查静态图和视频，两者合并为一个结论（任一敏感即敏感，任一失败即失败）。
    static func combine(_ a: SensitiveVerdict, _ b: SensitiveVerdict) -> SensitiveVerdict {
        if a == .sensitive || b == .sensitive { return .sensitive }
        if a == .failed || b == .failed { return .failed }
        return .safe
    }

    private static func thumbKey(_ source: String) -> String { "thumb:\(source)" }
    private static func fileKey(_ source: String) -> String { "file:\(source)" }
    private static func liveVideoKey(_ source: String) -> String { "livevideo:\(source)" }

    private func analyze(key: String, work: @escaping @Sendable () async throws -> Bool) async -> SensitiveVerdict {
        guard isEnabled else { return .safe }
        if let cached = verdicts[key] { return cached }
        let task: Task<SensitiveVerdict, Never>
        if let existing = inFlight[key] {
            task = existing
        } else {
            let generation = cacheGeneration
            task = Task { [weak self] in
                let verdict: SensitiveVerdict
                do {
                    verdict = try await work() ? .sensitive : .safe
                } catch is CancellationError {
                    return .failed
                } catch {
                    verdict = .failed
                }
                if let self, self.cacheGeneration == generation, !Task.isCancelled {
                    self.verdicts[key] = verdict
                    self.inFlight[key] = nil
                }
                return verdict
            }
            inFlight[key] = task
        }
        return await task.value
    }
}

/// 盖在敏感或检查失败图片上的遮罩：模糊底 + 图标 + 简短说明。
/// 气泡里外层本身是按钮，用 `showsRevealHint` 画视觉胶囊；看图页里没有外层按钮，传 `onReveal` 画可点按钮。
struct SensitiveMediaCover: View {
    let verdict: SensitiveVerdict
    var compact = false
    var showsRevealHint = false
    var onReveal: (() -> Void)? = nil

    private var title: String {
        switch (verdict, compact) {
        case (.sensitive, true): String(localized: "敏感内容")
        case (.sensitive, false): String(localized: "可能是敏感内容")
        case (.failed, _): String(localized: "没法检查")
        case (.safe, _): ""
        }
    }

    private var symbol: String {
        verdict == .failed ? "exclamationmark.triangle.fill" : "eye.slash.fill"
    }

    var body: some View {
        VStack(spacing: compact ? 4 : 8) {
            Image(systemName: symbol)
                .font(compact ? .body.weight(.semibold) : .title2.weight(.semibold))
            Text(title)
                .font(compact ? .caption2.weight(.medium) : .subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if !compact, let onReveal {
                Button("查看", action: onReveal)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .padding(.top, 2)
            } else if !compact, showsRevealHint {
                Text("查看")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 2)
            }
        }
        .foregroundStyle(.white)
        .padding(compact ? 6 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.38))
    }
}

/// 点开快速查看 / 实况照片前查出敏感或没法检查：弹系统确认，由用户决定要不要打开；
/// 退后台或上锁后把已打开的敏感预览收起。
struct SensitiveOpenConfirmation: ViewModifier {
    @Bindable var model: ConversationModel
    @State private var sensitive = SensitiveMedia.shared

    func body(content: Content) -> some View {
        content
            .alert(
                model.pendingSensitiveOpen?.verdict == .failed
                    ? String(localized: "没法检查是否包含敏感内容")
                    : String(localized: "可能是敏感内容"),
                isPresented: Binding(
                    get: { model.pendingSensitiveOpen != nil },
                    set: { if !$0 { model.pendingSensitiveOpen = nil } }
                ),
                presenting: model.pendingSensitiveOpen
            ) { pending in
                Button("仍然查看") { model.confirmSensitiveOpen(pending) }
                Button("取消", role: .cancel) { model.pendingSensitiveOpen = nil }
            } message: { pending in
                Text(pending.verdict == .failed
                     ? String(localized: "本机没能完成敏感内容检查，你可以决定是否查看。")
                     : String(localized: "这份内容可能包含裸露等敏感画面。"))
            }
            .onChange(of: sensitive.revealGeneration) {
                model.dismissSensitivePreviewIfNeeded()
            }
    }
}
