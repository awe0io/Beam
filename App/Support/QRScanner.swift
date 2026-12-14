#if os(iOS)
import AVFoundation
import BeamCore
import CoreImage
import SwiftUI

/// 后置相机扫二维码，扫到就把二维码里的原始字节交出来。铺满整个 Sheet，取景框外压暗，四个角标出框。
///
/// 扫码登录的二维码是二进制（里面有公钥），系统给的字符串会把它弄坏，所以拿 `CIQRCodeDescriptor`
/// 纠错后的原始数据用 `QRPayload` 自己拆。照 Element X 的 `QRCodeScannerView`（AGPL-3.0）写的；
/// 取景框、手电筒、等相机真正开起来再淡入画面，照用户自己的 Tempo（`TempoPairingScanner.swift`）。
struct QRScannerView: UIViewControllerRepresentable {
    var isScanning: Bool
    /// 扫到的码能用：框变蓝。
    var isConfirmed: Bool
    var torchOn: Bool
    /// 手电筒没开成（设备不让）：界面把按钮改回去。
    let onTorchFailed: () -> Void
    /// 相机没开起来（配置失败、运行中出错）：界面换成错误页，不停在黑屏。
    let onCameraFailed: () -> Void
    let onScan: (Data) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        QRScannerController()
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {
        controller.onScan = onScan
        controller.onTorchFailed = onTorchFailed
        controller.onCameraFailed = onCameraFailed
        controller.setScanning(isScanning)
        controller.setTorch(torchOn && isScanning)
        controller.setConfirmed(isConfirmed)
    }

    static func dismantleUIViewController(_ controller: QRScannerController, coordinator: ()) {
        controller.setTorch(false)
        controller.setScanning(false)
    }
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScan: ((Data) -> Void)?
    var onTorchFailed: (() -> Void)?
    var onCameraFailed: (() -> Void)?
    private let session = AVCaptureSession()
    /// 开关相机、手电筒都排在这一条串行队列上：快速停了又开时按先后执行，最后的状态跟最后一次要求一致。
    private let sessionQueue = DispatchQueue(label: "io.awe0.beam.qr-scanner")
    private let viewfinder = QRViewfinder()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var codeOutput: AVCaptureMetadataOutput?
    private var camera: AVCaptureDevice?
    private var isConfigured = false
    private var torchRequested = false
    private var torchRequest = 0
    private var revealed = false
    private var runningObserver: NSObjectProtocol?
    private var errorObserver: NSObjectProtocol?
    private var reportedFailure = false

    /// 这台手机的后置相机有没有手电筒。
    static var hasTorch: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)?.hasTorch ?? false
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        viewfinder.frame = view.bounds
        viewfinder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        defer { view.addSubview(viewfinder) }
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
        // 相机真正开起来再淡入：不然头几帧是定住的。
        layer.opacity = 0
        view.layer.addSublayer(layer)
        previewLayer = layer
        codeOutput = output
        camera = device
        isConfigured = true
        runningObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionDidStartRunning, object: session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateScanArea()
                self?.reveal()
            }
        }
        errorObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError, object: session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportFailure() }
        }
    }

    /// 只报一次，放到下一轮主循环：界面状态不在 SwiftUI 更新视图的当中改。
    private func reportFailure() {
        guard !reportedFailure else { return }
        reportedFailure = true
        DispatchQueue.main.async { [weak self] in self?.onCameraFailed?() }
    }

    isolated deinit {
        if let runningObserver { NotificationCenter.default.removeObserver(runningObserver) }
        if let errorObserver { NotificationCenter.default.removeObserver(errorObserver) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updateScanArea()
    }

    /// 只认框里的码。换算要在相机开着时才准，所以开起来后再算一次。
    private func updateScanArea() {
        guard let previewLayer, let codeOutput, session.isRunning else { return }
        let area = viewfinder.scanArea(in: view.bounds)
        guard !area.isEmpty else { return }
        codeOutput.rectOfInterest = previewLayer.metadataOutputRectConverted(fromLayerRect: area)
    }

    private func reveal() {
        guard !revealed, let previewLayer else { return }
        revealed = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.25
        previewLayer.opacity = 1
        previewLayer.add(fade, forKey: "reveal")
    }

    /// 开关相机。AVCaptureSession 的开关会卡住线程，苹果建议放到主线程外的串行队列上做。
    func setScanning(_ scanning: Bool) {
        loadViewIfNeeded()
        guard isConfigured else {
            // 相机没配置成（被占用、不可用）：告诉界面，别一直黑着。
            if scanning { reportFailure() }
            return
        }
        nonisolated(unsafe) let session = session
        sessionQueue.async {
            if scanning, !session.isRunning {
                session.startRunning()
            } else if !scanning, session.isRunning {
                session.stopRunning()
            }
        }
    }

    /// 开关手电筒。锁相机要等会话，所以也放到串行队列上；没开成就告诉界面把按钮改回去。
    /// 每次要求编个号，只有最后一次的结果能改界面（开、关、开时，第一次的失败不能把第三次改回去）。
    func setTorch(_ on: Bool) {
        guard on != torchRequested else { return }
        torchRequested = on
        torchRequest += 1
        let request = torchRequest
        guard let camera, camera.hasTorch else {
            if on { onTorchFailed?() }
            return
        }
        nonisolated(unsafe) let device = camera
        sessionQueue.async { [weak self] in
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if on {
                    try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
                } else {
                    device.torchMode = .off
                }
            } catch {}
            // 按相机实际的状态说话，不按有没有抛错猜。
            let isOn = device.torchMode == .on
            Task { @MainActor in
                guard let self, request == self.torchRequest, isOn != on else { return }
                self.torchRequested = isOn
                if !isOn { self.onTorchFailed?() }
            }
        }
    }

    func setConfirmed(_ confirmed: Bool) {
        viewfinder.setConfirmed(confirmed)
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

/// 取景框：框外压暗，四个角画白色圆角线，扫到能用的码变蓝。不接触摸。照 Tempo 的 `PairingViewfinder`。
private final class QRViewfinder: UIView {
    private let dim = CAShapeLayer()
    private let corners = CAShapeLayer()
    private var confirmed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        dim.fillRule = .evenOdd
        dim.fillColor = UIColor.black.withAlphaComponent(0.5).cgColor
        corners.fillColor = UIColor.clear.cgColor
        corners.strokeColor = UIColor.white.cgColor
        corners.lineWidth = 5
        corners.lineCap = .round
        corners.lineJoin = .round
        layer.addSublayer(dim)
        layer.addSublayer(corners)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 框比正中稍高一点，给下面的说明卡片让出地方。
    func scanArea(in bounds: CGRect) -> CGRect {
        let side = min(bounds.width - 96, 280)
        guard side > 0 else { return .zero }
        return CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2 - 40, width: side, height: side)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let square = scanArea(in: bounds)
        let radius = Radius.card
        let path = UIBezierPath(rect: bounds)
        path.append(UIBezierPath(roundedRect: square, cornerRadius: radius))
        dim.frame = bounds
        dim.path = path.cgPath
        corners.frame = bounds
        corners.path = Self.cornerPath(square, radius: radius, arm: 40).cgPath
    }

    func setConfirmed(_ confirmed: Bool) {
        guard confirmed != self.confirmed else { return }
        self.confirmed = confirmed
        let color = (confirmed ? UIColor.systemBlue : UIColor.white).cgColor
        let change = CABasicAnimation(keyPath: "strokeColor")
        change.fromValue = corners.strokeColor
        change.toValue = color
        change.duration = 0.18
        corners.strokeColor = color
        corners.add(change, forKey: "confirm")
    }

    /// 左上、右上、右下、左下：每个角两条短边加中间的圆角。
    private static func cornerPath(_ square: CGRect, radius: CGFloat, arm: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        let (minX, minY, maxX, maxY) = (square.minX, square.minY, square.maxX, square.maxY)
        path.move(to: CGPoint(x: minX, y: minY + arm))
        path.addLine(to: CGPoint(x: minX, y: minY + radius))
        path.addArc(withCenter: CGPoint(x: minX + radius, y: minY + radius), radius: radius, startAngle: .pi, endAngle: .pi * 1.5, clockwise: true)
        path.addLine(to: CGPoint(x: minX + arm, y: minY))
        path.move(to: CGPoint(x: maxX - arm, y: minY))
        path.addLine(to: CGPoint(x: maxX - radius, y: minY))
        path.addArc(withCenter: CGPoint(x: maxX - radius, y: minY + radius), radius: radius, startAngle: .pi * 1.5, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: maxX, y: minY + arm))
        path.move(to: CGPoint(x: maxX, y: maxY - arm))
        path.addLine(to: CGPoint(x: maxX, y: maxY - radius))
        path.addArc(withCenter: CGPoint(x: maxX - radius, y: maxY - radius), radius: radius, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: maxX - arm, y: maxY))
        path.move(to: CGPoint(x: minX + arm, y: maxY))
        path.addLine(to: CGPoint(x: minX + radius, y: maxY))
        path.addArc(withCenter: CGPoint(x: minX + radius, y: maxY - radius), radius: radius, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: minX, y: maxY - arm))
        return path
    }
}
#endif
