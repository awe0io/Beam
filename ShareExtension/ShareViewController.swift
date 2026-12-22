import BeamCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// 系统分享菜单里的 Beam（docs/APPLE_SERVICES.md 第 2 项）：把分享来的东西原样存进 App Group 的收件箱
/// （`ShareInbox`），发给谁由主程序问。这里不登录、不开聊天库、不联网：扩展内存小。
///
/// 不从这里拉起主程序（系统没给分享扩展这个口子）：存好后写明“打开 Beam 继续”，顺手发一条本机通知，点了就进 Beam。
final class ShareViewController: UIViewController {
    private let model = ShareModel()
    private var work: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in self?.close() })
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        work = Task { [model] in await model.save(providers) }
    }

    /// 往下拉关掉：没存完的不要了。
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        work?.cancel()
    }

    private func close() {
        work?.cancel()
        extensionContext?.completeRequest(returningItems: nil)
    }
}

@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        case saving, saved
        case failed(String)
    }

    private(set) var phase: Phase = .saving

    func save(_ providers: [NSItemProvider]) async {
        do {
            guard let inbox = ShareInbox.shared else { throw ShareInbox.Failure.signedOut }
            let draft = try inbox.begin()
            do {
                try await fill(draft, from: providers, inbox: inbox)
            } catch {
                draft.discard()
                throw error
            }
            phase = .saved
            await remind()
        } catch is CancellationError {
            // 用户关掉了。
        } catch {
            phase = .failed((error as? ShareInbox.Failure)?.errorDescription ?? ShareText.unreadable)
        }
    }

    private func fill(_ draft: ShareInbox.Draft, from providers: [NSItemProvider], inbox: ShareInbox) async throws {
        var texts: [String] = []
        var total: Int64 = 0
        var stillPhotos = 0
        guard providers.count <= ShareInbox.maxItems else { throw ShareInbox.Failure.tooMuch }
        for (index, provider) in providers.enumerated() {
            try Task.checkCancellation()
            if let type = Self.fileType(of: provider) {
                total += try await Self.copy(provider, type: type, into: draft, index: index)
                guard total <= ShareInbox.maxTotalSize else { throw ShareInbox.Failure.tooMuch }
                if provider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier) { stillPhotos += 1 }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                // 只给了文件地址、没说是什么类型的。
                total += try await Self.copyFileURL(provider, into: draft, index: index)
                guard total <= ShareInbox.maxTotalSize else { throw ShareInbox.Failure.tooMuch }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                texts.append(try await Self.url(provider))
            } else if provider.canLoadObject(ofClass: NSString.self) {
                texts.append(try await Self.text(provider))
            }
        }
        try Task.checkCancellation()
        try inbox.publish(draft, text: texts.joined(separator: "\n"), stillPhotos: stillPhotos)
    }

    /// 当文件拿的话拿哪一种：对方登记的第一种能当文件给的（系统约定保真度最高的排最前），不转码。
    /// 网址和纯文字（不是文本文件）当文字发，返回 nil。
    private static func fileType(of provider: NSItemProvider) -> String? {
        let isFile = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        return provider.registeredTypeIdentifiers.first { identifier in
            guard let type = UTType(identifier), !type.conforms(to: .url), !type.conforms(to: .livePhoto) else { return false }
            // 选中的一段字（纯文字、网页、富文本）当文字发；联系人名片这类虽然也算文本，照文件发。
            if !isFile, [UTType.plainText, .html, .rtf].contains(where: type.conforms(to:)) { return false }
            return type.conforms(to: .data)
        }
    }

    private static func copy(
        _ provider: NSItemProvider, type: String, into draft: ShareInbox.Draft, index: Int
    ) async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            // 给的文件只在回调里有效，当场拷走。
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { @Sendable url, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    return try draft.add(copying: url, index: index)
                })
            }
        }
    }

    private static func copyFileURL(
        _ provider: NSItemProvider, into draft: ShareInbox.Draft, index: Int
    ) async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { @Sendable url, error in
                continuation.resume(with: Result {
                    guard let url, url.isFileURL else { throw error ?? CocoaError(.fileReadUnknown) }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try draft.add(copying: url, index: index)
                })
            }
        }
    }

    private static func url(_ provider: NSItemProvider) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { @Sendable url, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    return url.absoluteString
                })
            }
        }
    }

    private static func text(_ provider: NSItemProvider) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { @Sendable text, error in
                continuation.resume(with: Result {
                    guard let text else { throw error ?? CocoaError(.fileReadUnknown) }
                    return text
                })
            }
        }
    }

    /// 没给通知权限时系统不显示，不影响存好的东西。
    private func remind() async {
        let content = UNMutableNotificationContent()
        content.title = ShareText.notificationTitle
        content.body = ShareText.notificationBody
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: ShareText.notificationID, content: content, trigger: nil))
    }
}

private struct ShareView: View {
    let model: ShareModel
    let close: () -> Void

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .padding(.top, proxy.size.height * 0.12)
            }
            .navigationTitle(Text(verbatim: "Beam"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: model.phase == .saving ? .cancellationAction : .confirmationAction) {
                    Button(model.phase == .saving ? ShareText.cancel : ShareText.done, action: close)
                }
            }
        }
        .sensoryFeedback(trigger: model.phase) { _, phase in
            switch phase {
            case .saving: nil
            case .saved: .success
            case .failed: .warning
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .saving:
            VStack(spacing: 12) {
                ProgressView()
                Text(verbatim: ShareText.preparing)
                    .foregroundStyle(.secondary)
            }
        case .saved:
            ContentUnavailableView(
                ShareText.saved, systemImage: "checkmark.circle", description: Text(verbatim: ShareText.savedHint))
        case .failed(let message):
            ContentUnavailableView(
                ShareText.failed, systemImage: "exclamationmark.circle", description: Text(verbatim: message))
        }
    }
}
