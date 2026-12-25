import MetalKit
import SwiftUI

/// 登录页背后的粒子画布和界面之间的传话：标志该在哪、手指在哪、在不在等。
/// 坐标都按整个窗口（`.global`）说，这里换成画布自己的。
@MainActor
final class DustField {
    private let arrival: DustArrival
    /// 没有显卡时是 nil，登录首屏画普通标志。用到才建：`@State` 的初值每次重算上一层都会再建一遍这个对象。
    private(set) lazy var canvas: DustCanvas? = DustKit.shared
        .flatMap { DustSimulation(kit: $0, arrival: arrival) }
        .map { DustCanvas(simulation: $0) }
    private var origin = CGPoint.zero

    init(arrival: DustArrival) { self.arrival = arrival }

    func canvasMoved(to frame: CGRect) { origin = frame.origin }

    func aim(at frame: CGRect, side: CGFloat) {
        guard frame.width > 0 else { return }
        canvas?.simulation.aim(at: local(CGPoint(x: frame.midX, y: frame.midY)), side: side)
        canvas?.redrawIfStill()
    }

    func keepClear(name: CGRect? = nil, legal: CGRect? = nil) {
        if let name { canvas?.simulation.nameBox = name.offsetBy(dx: -origin.x, dy: -origin.y) }
        if let legal { canvas?.simulation.legalBox = legal.offsetBy(dx: -origin.x, dy: -origin.y) }
        canvas?.redrawIfStill()
    }

    func press(_ point: CGPoint) { canvas?.simulation.press(local(point)) }
    func drag(_ point: CGPoint) { canvas?.simulation.drag(local(point)) }
    func lift() { canvas?.simulation.lift() }

    var isBusy: Bool {
        get { canvas?.simulation.isBusy ?? false }
        set { canvas?.simulation.isBusy = newValue }
    }

    /// 拼成哪个图形。
    func show(_ form: DustForm) {
        guard let canvas else { return }
        Task {
            await canvas.simulation.show(form)
            canvas.redrawIfStill()
        }
    }

    func nudge() { canvas?.simulation.nudge() }
    func alarm() { canvas?.simulation.alarm() }

    private func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - origin.x, y: point.y - origin.y) }
}

/// 粒子画布。不透明，底色就是页面底色。
final class DustCanvas: MTKView {
    let simulation: DustSimulation
    private var lastFrame: CFTimeInterval?
    /// 退到后台了：不许再用显卡，等回来再说（系统这时会拍两种外观的截图，会触发 `update`）。
    private var isInBackground = false

    init(simulation: DustSimulation) {
        self.simulation = simulation
        super.init(frame: .zero, device: simulation.kit.device)
        colorPixelFormat = DustKit.pixelFormat
        framebufferOnly = true
        preferredFramesPerSecond = 60
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(enteredBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(leftBackground), name: UIApplication.willEnterForegroundNotification, object: nil)
        #endif
    }

    @objc private func enteredBackground() {
        isInBackground = true
        isPaused = true
    }

    @objc private func leftBackground() {
        isInBackground = false
        wake()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    func update(background: Color.Resolved, isDark: Bool, isStill: Bool) {
        clearColor = MTLClearColor(
            red: Double(background.red), green: Double(background.green), blue: Double(background.blue), alpha: 1)
        simulation.isDark = isDark
        simulation.isStill = isStill
        wake()
    }

    /// 重新动起来（或者静止时重画一次）。
    func wake() {
        guard !isInBackground else { return }
        if simulation.isStill {
            isPaused = true
            enableSetNeedsDisplay = true
            redrawIfStill()
        } else if isPaused {
            enableSetNeedsDisplay = false
            isPaused = false
            lastFrame = nil
        }
    }

    func redrawIfStill() {
        guard simulation.isStill, !isInBackground else { return }
        #if os(iOS)
        setNeedsDisplay()
        #else
        needsDisplay = true
        #endif
    }

    override func draw(_ rect: CGRect) {
        guard !isInBackground, bounds.width > 0, bounds.height > 0,
              let commands = simulation.kit.queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let elapsed = lastFrame.map { now - $0 } ?? 1 / 60
        lastFrame = now
        simulation.size = bounds.size
        simulation.advance(
            by: Float(elapsed), pixelsPerPoint: Float(drawableSize.width / bounds.width),
            palette: DustPalette(), into: commands)
        if let pass = currentRenderPassDescriptor, let encoder = commands.makeRenderCommandEncoder(descriptor: pass) {
            simulation.draw(with: encoder)
            encoder.endEncoding()
            if let currentDrawable { commands.present(currentDrawable) }
        }
        commands.commit()

        guard !simulation.isStill else { return }
        // 一阵子没人碰，省一半电。
        let rate = simulation.clock - simulation.lastTouch > 20 ? 30 : 60
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
    }
}

/// 把画布放进界面。底色取登录页的底色，跟着深浅色变。
struct DustView {
    let canvas: DustCanvas

    @MainActor
    private func update(_ environment: EnvironmentValues) {
        canvas.update(
            background: Color.beamChatBackground.resolve(in: environment),
            isDark: environment.colorScheme == .dark,
            isStill: environment.accessibilityReduceMotion)
    }
}

#if os(iOS)
extension DustView: UIViewRepresentable {
    func makeUIView(context: Context) -> DustCanvas { canvas }
    func updateUIView(_ view: DustCanvas, context: Context) { update(context.environment) }
}
#else
extension DustView: NSViewRepresentable {
    func makeNSView(context: Context) -> DustCanvas { canvas }
    func updateNSView(_ view: DustCanvas, context: Context) { update(context.environment) }
}
#endif

/// 垫在首屏内容底下接手指：按下、拖动、松开都告诉粒子；Mac 上鼠标划过也算。
/// 不套在按钮外面：按钮（尤其系统画的苹果按钮）的点按不能被拖动手势抢走。
/// 单独一层：手指每动一下只重算这里，不重算整页。
struct DustTouchSurface: View {
    let field: DustField
    /// 只是点了一下，没有拖。
    var onTap: () -> Void = {}

    @GestureState private var finger: CGPoint?
    @State private var presses = 0

    var body: some View {
        Color.clear
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($finger) { value, finger, _ in finger = value.location }
                    .onEnded { value in
                        if hypot(value.translation.width, value.translation.height) < 8 { onTap() }
                    }
            )
            // 手势被系统打断时没有“结束”，但 finger 一样会清空。
            .onChange(of: finger) { old, new in
                guard let new else { return field.lift() }
                if old == nil {
                    field.press(new)
                    presses += 1
                } else {
                    field.drag(new)
                }
            }
            #if os(macOS)
            .onContinuousHover(coordinateSpace: .global) { phase in
                guard finger == nil else { return }
                switch phase {
                case .active(let point): field.drag(point)
                case .ended: field.lift()
                }
            }
            #endif
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: presses)
            .accessibilityHidden(true)
    }
}
