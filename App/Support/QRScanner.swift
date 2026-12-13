#if os(iOS)
import AVFoundation
import BeamCore
import CoreImage
import SwiftUI

/// 后置相机扫二维码，扫到就把二维码里的原始字节交出来。
///
/// 扫码登录的二维码是二进制（里面有公钥），系统给的字符串会把它弄坏，所以拿 `CIQRCodeDescriptor`
/// 纠错后的原始数据用 `QRPayload` 自己拆。照 Element X 的 `QRCodeScannerView`（AGPL-3.0）写的。
struct QRScannerView: UIViewControllerRepresentable {
    var isScanning: Bool
    let onScan: (Data) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        QRScannerController()
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {
        controller.onScan = onScan
        controller.setScanning(isScanning)
    }

    static func dismantleUIViewController(_ controller: QRScannerController, coordinator: ()) {
        controller.setScanning(false)
    }
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScan: ((Data) -> Void)?
    private let session = AVCaptureSession()
    /// 开关相机都排在这一条串行队列上：快速停了又开时按先后执行，最后的状态跟最后一次要求一致。
    private let sessionQueue = DispatchQueue(label: "io.awe0.beam.qr-scanner")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var isConfigured = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        previewLayer = layer
        isConfigured = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    /// 开关相机。AVCaptureSession 的开关会卡住线程，苹果建议放到主线程外的串行队列上做。
    func setScanning(_ scanning: Bool) {
        loadViewIfNeeded()
        guard isConfigured else { return }
        nonisolated(unsafe) let session = session
        sessionQueue.async {
            if scanning, !session.isRunning {
                session.startRunning()
            } else if !scanning, session.isRunning {
                session.stopRunning()
            }
        }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection
    ) {
        let payload = metadataObjects.lazy.compactMap { object -> Data? in
            guard let code = object as? AVMetadataMachineReadableCodeObject, code.type == .qr,
                  let descriptor = code.descriptor as? CIQRCodeDescriptor else { return nil }
            return QRPayload.decode(descriptor.errorCorrectedPayload, symbolVersion: descriptor.symbolVersion)
        }.first
        guard let payload else { return }
        // 代理设在主队列上。
        MainActor.assumeIsolated {
            onScan?(payload)
        }
    }
}
#endif
