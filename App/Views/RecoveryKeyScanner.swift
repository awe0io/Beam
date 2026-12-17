#if os(iOS)
import BeamCore
import SwiftUI
import VisionKit

/// 用相机扫纸上（或另一台设备屏幕上）的聊天恢复密码（#38）。
///
/// 认字用系统的 `DataScannerViewController`；认出来的一行行字按位置排好交给 `RecoveryKeyFormat.fromScan`，
/// 校验位对了才算（认错一个字就接着扫，不拿错的去试）。样子照“扫码登录电脑”：Sheet、往下拉就关、
/// 深色，底部一张玻璃卡片说要扫什么。
struct RecoveryKeyScanner: View {
    let onFound: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var unavailable = false
    @State private var found = false

    /// 这台设备能不能用（模拟器、没有神经网络引擎的老设备不行）：不能就不放“扫描”按钮。
    static var isSupported: Bool { DataScannerViewController.isSupported }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if unavailable {
                ContentUnavailableView {
                    Label("没有相机权限", systemImage: "camera")
                } description: {
                    Text("在设置里允许 Beam 使用相机，才能扫恢复密码。")
                } actions: {
                    Button("去设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                }
            } else {
                TextScanner(
                    onLines: { lines in
                        guard !found, let key = RecoveryKeyFormat.fromScan(lines) else { return }
                        found = true
                        onFound(key)
                        dismiss()
                    },
                    onUnavailable: { unavailable = true }
                )
                .ignoresSafeArea()
                .accessibilityLabel("相机取景框")
                chrome
            }
        }
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.success, trigger: found) { _, new in new }
    }

    /// 上面标题，下面玻璃卡片。是 Sheet，往下拉就关，不放 ×（界面规范第 14 条）。
    private var chrome: some View {
        VStack(spacing: 0) {
            Text("扫描恢复密码")
                .font(.headline)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 6)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 28)
            Spacer()
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text("把恢复密码放进取景框")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("认出完整的 48 位就自动填好，打印的、写在纸上的、别的设备屏幕上的都行。")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .glassEffect(.regular, in: .beamCard)
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
        }
    }
}

/// 系统的认字相机。每次认出的字有变化，就把画面里所有的字按从上到下、从左到右排好交出去。
private struct TextScanner: UIViewControllerRepresentable {
    let onLines: ([String]) -> Void
    let onUnavailable: () -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.text()],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.parent = self
        guard !scanner.isScanning, !context.coordinator.failed else { return }
        do {
            // 第一次用相机时系统在这里问权限；拒绝过、被限制就抛错。
            try scanner.startScanning()
        } catch {
            context.coordinator.failed = true
            onUnavailable()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: TextScanner
        var failed = false

        init(parent: TextScanner) { self.parent = parent }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            report(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            report(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            failed = true
            parent.onUnavailable()
        }

        /// 按行排：按竖直中线从上往下排，中线落在当前这一行高度一半以内的算同一行
        /// （同一行被认成几段时上下会差几个点，固定分格会把它们切到两行），同一行从左到右。
        private func report(_ items: [RecognizedItem]) {
            let texts = items.compactMap { item -> (midY: CGFloat, height: CGFloat, x: CGFloat, text: String)? in
                guard case .text(let text) = item else { return nil }
                let bounds = text.bounds
                let top = min(bounds.topLeft.y, bounds.topRight.y)
                let bottom = max(bounds.bottomLeft.y, bounds.bottomRight.y)
                return ((top + bottom) / 2, max(bottom - top, 1), bounds.topLeft.x, text.transcript)
            }
            var rows: [(midY: CGFloat, height: CGFloat, items: [(x: CGFloat, text: String)])] = []
            for text in texts.sorted(by: { $0.midY < $1.midY }) {
                if let last = rows.indices.last,
                   abs(text.midY - rows[last].midY) <= max(rows[last].height, text.height) / 2 {
                    rows[last].items.append((text.x, text.text))
                } else {
                    rows.append((text.midY, text.height, [(text.x, text.text)]))
                }
            }
            let lines = rows
                .flatMap { $0.items.sorted { $0.x < $1.x } }
                .flatMap { $0.text.components(separatedBy: .newlines) }
            parent.onLines(lines)
        }
    }
}
#endif
