#if os(iOS)
import AVFoundation
import BeamCore
import CoreImage
import SwiftUI

/// 相机扫码采集引擎：由 `ScanToSignInModel` 持有，在面容验证期间就可以在后台串行队列提前配好采集管线
/// （不启动镜头、不和面容抢硬件），面容一通过立刻在后台启动镜头，不等 SwiftUI 挂上取景视图。
@MainActor
final class QRScannerEngine {
    /// 这台手机的后置相机有没有手电筒（缓存一次，不在每次刷新视图时查硬件）。
    static let hasTorch: Bool = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)?.hasTorch ?? false

    var onScan: ((Data) -> Void)?
    var onTorchFailed: (() -> Void)?
    var onCameraFailed: (() -> Void)?

    private let pipeline = CapturePipeline()
    private var errorObserver: NSObjectProtocol?
    private var isAcceptingScans = false
    private var reportedFailure = false
    private var torchRequested = false
    private var torchRequest = 0

    var session: AVCaptureSession { pipeline.session }

    init() {
        pipeline.setHandlers(
            onScan: { [weak self] payload in
                Task { @MainActor [weak self] in
                    guard let self, self.isAcceptingScans else { return }
                    self.onScan?(payload)
                }
            },
            onCameraFailed: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.reportFailure()
                }
            }
        )
        // 提前监听运行时错误：面容通过后在视图挂上前就启动了会话，早期的启动错误也不能漏掉。
        errorObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError, object: pipeline.session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportFailure() }
        }
    }

    isolated deinit {
        if let errorObserver { NotificationCenter.default.removeObserver(errorObserver) }
    }

    /// 视图卸载或取消时清掉视图层回调，避免 `model → engine → callback → model` 循环引用。
    func clearViewCallbacks() {
        onScan = nil
        onTorchFailed = nil
    }

    /// 提前在后台配置输入输出和 720p 预设，还不启动镜头。
    func prepare() {
        pipeline.prepare()
    }

    /// 开关相机。AVCaptureSession 的配置和开关都会阻塞线程，全部放在后台串行队列上按顺序执行。
    func setScanning(_ scanning: Bool) {
        guard scanning != isAcceptingScans else { return }
        isAcceptingScans = scanning
        if scanning {
            reportedFailure = false
        } else {
            setTorch(false)
        }
        pipeline.setRunning(scanning)
    }

    /// 只认框里的码。
    func setRectOfInterest(_ rect: CGRect) {
        pipeline.setRectOfInterest(rect)
    }

    /// 开关手电筒。锁相机要等会话，所以也放到串行队列上；没开成就告诉界面把按钮改回去。
    /// 每次要求编个号，只有最后一次的结果能改界面（开、关、开时，第一次的失败不能把第三次改回去）。
    func setTorch(_ on: Bool) {
        guard on != torchRequested else { return }
        torchRequested = on
        torchRequest += 1
        let request = torchRequest
        guard Self.hasTorch else {
            if on { onTorchFailed?() }
            return
        }
        pipeline.setTorch(on) { [weak self] isOn in
            Task { @MainActor [weak self] in
                guard let self, request == self.torchRequest, isOn != on else { return }
                self.torchRequested = isOn
                if !isOn { self.onTorchFailed?() }
            }
        }
    }

    func reportFailure() {
        guard !reportedFailure else { return }
        reportedFailure = true
        onCameraFailed?()
    }
}

/// 相机底层管线：所有对 `AVCaptureSession` / `AVCaptureDevice` / `AVCaptureMetadataOutput` 的访问
/// 全部串行运行在 `queue` 上，不阻塞主线程。
private final class CapturePipeline: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private enum Configuration { case unconfigured, ready, failed }

    let session = AVCaptureSession()
    /// 开关相机、手电筒都排在这一条高优先级串行队列上：快速停了又开时按先后执行，最后的状态跟最后一次要求一致。
    private let queue = DispatchQueue(label: "io.awe0.beam.qr-scanner", qos: .userInitiated)
    private var configuration: Configuration = .unconfigured
    private var camera: AVCaptureDevice?
    private var codeOutput: AVCaptureMetadataOutput?
    private var onScan: (@Sendable (Data) -> Void)?
    private var onCameraFailed: (@Sendable () -> Void)?

    func setHandlers(onScan: @escaping @Sendable (Data) -> Void, onCameraFailed: @escaping @Sendable () -> Void) {
        queue.async {
            self.onScan = onScan
            self.onCameraFailed = onCameraFailed
        }
    }

    func prepare() {
        queue.async {
            self.configureIfNeeded()
        }
    }

    func setRunning(_ running: Bool) {
        queue.async {
            if running {
                self.configureIfNeeded()
                guard self.configuration == .ready else {
                    self.onCameraFailed?()
                    return
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            } else if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func setRectOfInterest(_ rect: CGRect) {
        queue.async {
            guard let codeOutput = self.codeOutput, self.session.isRunning else { return }
            codeOutput.rectOfInterest = rect
        }
    }

    func setTorch(_ on: Bool, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            self.configureIfNeeded()
            guard let device = self.camera, device.hasTorch else {
                completion(false)
                return
            }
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
            completion(device.torchMode == .on)
        }
    }

    private func configureIfNeeded() {
        guard configuration != .ready else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // 上次失败后重试时先清掉可能残留的输入输出。
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        camera = nil
        codeOutput = nil
        // 扫二维码不需要默认最高分辨率，720p 初始化摄像头管线更快。
        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            configuration = .failed
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            configuration = .failed
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: queue)
        output.metadataObjectTypes = [.qr]
        camera = device
        codeOutput = output
        configuration = .ready
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection
    ) {
        let payload = metadataObjects.lazy.compactMap { object -> Data? in
            guard let code = object as? AVMetadataMachineReadableCodeObject, code.type == .qr else { return nil }
            if let descriptor = code.descriptor as? CIQRCodeDescriptor,
               let payload = QRPayload.decode(descriptor.errorCorrectedPayload, symbolVersion: descriptor.symbolVersion) {
                return payload
            }
            // 自己拆不开的用系统读出来的字，总得有个说法（“认不出这个二维码”），不能对着它一声不吭。
            return code.stringValue.map { Data($0.utf8) }
        }.first
        guard let payload else { return }
        onScan?(payload)
    }
}

/// 后置相机扫二维码，扫到就把二维码里的原始字节交出来。铺满整个 Sheet，取景框外压暗，四个角标出框。
///
/// 扫码登录的二维码是二进制（里面有公钥），系统给的字符串会把它弄坏，所以拿 `CIQRCodeDescriptor`
/// 纠错后的原始数据用 `QRPayload` 自己拆。照 Element X 的 `QRCodeScannerView`（AGPL-3.0）写的；
/// 取景框、手电筒、等相机真正开起来再淡入画面，照用户自己的 Tempo（`TempoPairingScanner.swift`）。
struct QRScannerView: UIViewControllerRepresentable {
    let engine: QRScannerEngine
    var isScanning: Bool
    /// 扫到的码能用：框变蓝。
    var isConfirmed: Bool
    var torchOn: Bool
    /// 手电筒没开成（设备不让）：界面把按钮改回去。
    let onTorchFailed: () -> Void
    let onScan: (Data) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        QRScannerController(engine: engine)
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {
        engine.onScan = onScan
        engine.onTorchFailed = onTorchFailed
        engine.setScanning(isScanning)
        engine.setTorch(torchOn && isScanning)
        controller.setConfirmed(isConfirmed)
    }

    static func dismantleUIViewController(_ controller: QRScannerController, coordinator: ()) {
        controller.engine.setScanning(false)
        controller.engine.clearViewCallbacks()
    }
}

final class QRScannerController: UIViewController {
    let engine: QRScannerEngine
    private let viewfinder = QRViewfinder()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var revealed = false
    private var runningObserver: NSObjectProtocol?

    init(engine: QRScannerEngine) {
        self.engine = engine
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: engine.session)
        layer.videoGravity = .resizeAspectFill
        // 相机真正开起来再淡入：不然头几帧是定住的。如果提前启动已经跑起来了就直接显示。
        layer.opacity = 0
        view.layer.addSublayer(layer)
        previewLayer = layer

        viewfinder.frame = view.bounds
        viewfinder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(viewfinder)

        runningObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionDidStartRunning, object: engine.session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateScanArea()
                self?.reveal(animated: true)
            }
        }
        if engine.session.isRunning {
            updateScanArea()
            reveal(animated: false)
        }
    }

    isolated deinit {
        if let runningObserver { NotificationCenter.default.removeObserver(runningObserver) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        updateScanArea()
    }

    /// 只认框里的码。换算要在相机开着时才准，所以开起来后再算一次。
    private func updateScanArea() {
        guard let previewLayer, engine.session.isRunning else { return }
        let area = viewfinder.scanArea(in: view.bounds)
        guard !area.isEmpty else { return }
        let rect = previewLayer.metadataOutputRectConverted(fromLayerRect: area)
        engine.setRectOfInterest(rect)
    }

    private func reveal(animated: Bool) {
        guard !revealed, let previewLayer else { return }
        revealed = true
        if animated, !UIAccessibility.isReduceMotionEnabled {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.12
            previewLayer.opacity = 1
            previewLayer.add(fade, forKey: "reveal")
        } else {
            previewLayer.opacity = 1
        }
    }

    func setConfirmed(_ confirmed: Bool) {
        viewfinder.setConfirmed(confirmed)
    }
}

/// 取景框：框外压暗，四个角画白色圆角线，扫到能用的码变蓝。不接触摸。照 Tempo 的 `PairingViewfinder`。
private final class QRViewfinder: UIView {
    private let dim = CAShapeLayer()
    private let corners = CAShapeLayer()
    /// 只露出四个角：白线描的是和镂空同一个连续曲率的圆角矩形，用遮罩留下每个角的一段。
    private let cornersMask = CAShapeLayer()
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
        corners.mask = cornersMask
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
        // 和镂空用同一条路径（UIBezierPath 的圆角矩形是连续曲率），四个角的白线不会和镂空错开。
        corners.path = UIBezierPath(roundedRect: square, cornerRadius: radius).cgPath
        cornersMask.frame = bounds
        cornersMask.path = Self.cornerMask(square, arm: 40, lineWidth: corners.lineWidth).cgPath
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

    /// 四个角各一块方形区域（从角往里 `arm`），描边只在这里面露出来。
    private static func cornerMask(_ square: CGRect, arm: CGFloat, lineWidth: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        let outset = lineWidth
        let side = arm + outset
        for (x, y) in [(square.minX - outset, square.minY - outset), (square.maxX - arm, square.minY - outset),
                       (square.maxX - arm, square.maxY - arm), (square.minX - outset, square.maxY - arm)] {
            path.append(UIBezierPath(rect: CGRect(x: x, y: y, width: side, height: side)))
        }
        return path
    }
}
#endif
