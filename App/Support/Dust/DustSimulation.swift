import Metal
import SwiftUI

/// 粒子从哪儿来。
enum DustArrival {
    /// 从四周聚过来。
    case sky
    /// 屏幕正中一颗这么大的标志（开屏、中途跳过的欢迎页）化开。
    case mark(CGFloat)
    /// 玻璃写的字（整个窗口的坐标）化开。
    case word(Path)
}

/// 着色器、队列这些建一次就够的东西。拿不到显卡时是 nil，登录首屏退回画出来的标志。
/// 里面都是苹果说明能跨线程用的 Metal 对象，建好以后不再改。
struct DustKit: @unchecked Sendable {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let move: any MTLComputePipelineState
    /// 深色底上越叠越亮，浅色底上照常盖上去。
    let drawOnDark: any MTLRenderPipelineState
    let drawOnLight: any MTLRenderPipelineState
    let grains: [DustGrain]

    static let pixelFormat = MTLPixelFormat.bgra8Unorm

    /// 第一次用要编译管线、撒粒子，放欢迎页的时候先在后台碰一下（`warmUp`）。
    static let shared = DustKit()

    static func warmUp() {
        Task.detached(priority: .utility) { _ = DustForms.shared }
    }

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let move = library.makeFunction(name: "dustMove"),
              let vertex = library.makeFunction(name: "dustVertex"),
              let fragment = library.makeFunction(name: "dustFragment")
        else { return nil }

        func drawing(adds: Bool) throws -> any MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            if let color = descriptor.colorAttachments[0] {
                color.pixelFormat = Self.pixelFormat
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = adds ? .one : .oneMinusSourceAlpha
                color.sourceAlphaBlendFactor = .zero
                color.destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        guard let movePipeline = try? device.makeComputePipelineState(function: move),
              let dark = try? drawing(adds: true),
              let light = try? drawing(adds: false)
        else { return nil }
        self.device = device
        self.queue = queue
        self.move = movePipeline
        drawOnDark = dark
        drawOnLight = light
        grains = DustFigure.grains()
        guard !grains.isEmpty else { return nil }
    }
}

/// 每个图形一份粒子的位置，只读，建好一直用。比 `DustKit` 慢（一共几百毫秒），单独建，首屏不等它；
/// 换图形时在后台拿（`DustSimulation.show`），不卡界面。
struct DustForms: @unchecked Sendable {
    let buffers: [DustForm: any MTLBuffer]

    static let shared = DustForms()

    private init() {
        guard let kit = DustKit.shared else { buffers = [:]; return }
        let stars = Array(kit.grains.suffix(DustFigure.stars)).map { DustSpot(home: $0.home, look: $0.look) }
        buffers = DustForm.allCases.reduce(into: [:]) { buffers, form in
            guard form != .mark else { return }
            buffers[form] = Self.buffer(DustFigure.spots(form, stars: stars), on: kit.device)
        }
    }

    static func buffer(_ spots: [DustSpot], on device: any MTLDevice) -> (any MTLBuffer)? {
        guard spots.count == DustFigure.count else { return nil }
        return device.makeBuffer(bytes: spots, length: MemoryLayout<DustSpot>.stride * spots.count, options: .storageModeShared)
    }
}

/// 每帧给着色器的数，和 `DustShaders.metal` 的 `Stage` 逐个字段对应。
struct DustStage {
    typealias Three = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)

    var page = SIMD4<Float>(), figure = SIMD4<Float>(), turn = SIMD4<Float>(), hand = SIMD4<Float>()
    var grip = SIMD4<Float>(), name = SIMD4<Float>(), legal = SIMD4<Float>(), flags = SIMD4<Float>()
    var waves: Three = (SIMD4(), SIMD4(), SIMD4())
    var force: Three = (SIMD4(), SIMD4(), SIMD4())
    var deep = SIMD4<Float>(), mid = SIMD4<Float>(), ray = SIMD4<Float>()
}

/// 粒子的物理：每颗是一根弹簧，位置和速度一直留在显存里，标志挪位置、被手指带走、弹回来都是同一套算法。
/// 这里只管时间、手指、波纹和标志在哪，逐颗的计算在着色器里。
@MainActor
final class DustSimulation {
    private struct Wave {
        let center: SIMD2<Float>
        let power: Float
        var inner: Float = 0, radius: Float = 0, age: Float = 0
    }

    let kit: DustKit
    let grains: any MTLBuffer
    /// 标志的那份位置，和现在照着走的那份。
    private let mark: any MTLBuffer
    private var spots: any MTLBuffer
    /// 要拼成的图形；`spots` 可能还在后台准备。
    private(set) var form = DustForm.mark
    private(set) var clock: Float = 0
    private(set) var stage = DustStage()

    /// 画布大小（pt）。
    var size = CGSize.zero
    /// 静止：不动，直接拼好（减弱动态效果）。
    var isStill = false
    /// 在等服务器：光一趟接一趟地跑。
    var isBusy = false
    var isDark = true
    /// 字占的地方，后面不放星星。
    var nameBox: CGRect?, legalBox: CGRect?

    private var arrival: DustArrival
    private var isPlaced = false
    /// 聚拢了多久；从字、从标志来的先停一下再动身。
    private var age: Float
    private var center = SIMD2<Float>(), side: Float = 0
    private var kick: Float = 0
    /// 出错时染红多少，慢慢退到 0。
    private var redness: Float = 0
    private var isHeld = false
    private var hand = SIMD2<Float>(), previousHand = SIMD2<Float>()
    private var pull: Float = 0
    private var tilt = SIMD2<Float>()
    private var waves: [Wave] = []
    private(set) var lastTouch: Float = 0

    init?(kit: DustKit, arrival: DustArrival) {
        let length = MemoryLayout<DustGrain>.stride * kit.grains.count
        guard let buffer = kit.device.makeBuffer(bytes: kit.grains, length: length, options: .storageModeShared),
              let mark = DustForms.buffer(kit.grains.map { DustSpot(home: $0.home, look: $0.look) }, on: kit.device)
        else { return nil }
        self.kit = kit
        self.arrival = arrival
        grains = buffer
        self.mark = mark
        spots = mark
        age = switch arrival {
        case .sky: 0
        case .mark: -0.12
        case .word: -0.35
        }
    }

    var count: Int { kit.grains.count }

    // MARK: 界面告诉它的

    /// 标志放在哪、方框多大。挪得远时先散一下，再流到新的位置聚起来。
    func aim(at center: CGPoint, side: CGFloat) {
        let new = SIMD2(Float(center.x), Float(center.y))
        let moved = new - self.center
        if self.side > 0, (moved * moved).sum() > 40 * 40 { kick = 260 }
        self.center = new
        self.side = Float(side)
    }

    /// 换成另一个图形：散一下，再各自流到新的位置。
    func show(_ form: DustForm) async {
        guard form != self.form else { return }
        self.form = form
        let next: (any MTLBuffer)?
        if form == .mark {
            next = mark
        } else {
            next = await Task.detached(priority: .userInitiated) { DustForms.shared }.value.buffers[form]
        }
        // 等的时候可能又换了一个。
        guard self.form == form, let next else { return }
        spots = next
        kick = max(kick, 240)
        lastTouch = clock
    }

    /// 打了一个字：轻轻抖一下。
    func nudge() {
        kick = max(kick, 45)
        lastTouch = clock
    }

    /// 没过校验：红一下、散一下，很快回来。
    func alarm() {
        guard !isStill else { return }
        redness = 1
        kick = max(kick, 130)
        lastTouch = clock
    }

    func press(_ point: CGPoint) {
        let at = SIMD2(Float(point.x), Float(point.y))
        hold(at, from: at)
        waves = Array(([Wave(center: at, power: 620)] + waves).prefix(3))
    }

    func drag(_ point: CGPoint) {
        let at = SIMD2(Float(point.x), Float(point.y))
        hold(at, from: isHeld ? nil : at)
    }

    func lift() { isHeld = false }

    private func hold(_ at: SIMD2<Float>, from start: SIMD2<Float>?) {
        if let start { previousHand = start }
        hand = at
        isHeld = true
        lastTouch = clock
    }

    // MARK: 一帧

    /// 把这一帧的计算排进 `commands`。第一帧先把粒子摆到出发的位置。
    func advance(by elapsed: Float, pixelsPerPoint: Float, palette: DustPalette, into commands: any MTLCommandBuffer) {
        guard size.width > 0, size.height > 0, side > 0 else { return }
        place()
        let dt = min(max(elapsed, 0.0001), 1 / 24)
        clock += dt
        age += dt

        let (width, height) = (Float(size.width), Float(size.height))
        pull += ((isHeld ? 1 : 0) - pull) * (1 - exp(-8 * dt))
        var speed = (hand - previousHand) / dt
        let length = (speed * speed).sum().squareRoot()
        if length > 1500 { speed *= 1500 / length }
        let lean = isHeld ? hand / SIMD2(width, height) * 2 - 1 : SIMD2()
        tilt += (lean - tilt) * (1 - exp(-3 * dt))

        waves = waves.filter { $0.radius < 900 }
        for index in waves.indices {
            waves[index].inner = waves[index].radius
            waves[index].radius += (260 + 620 * exp(-waves[index].age * 2.2)) * dt
            waves[index].age += dt
        }

        let lap: Float = isBusy ? 1.3 : 5.5
        let sweep = clock.truncatingRemainder(dividingBy: lap) / 1.1 * 1.5 - 0.25
        let yaw = isStill ? 0 : 0.16 * sin(clock * 0.5) + 0.3 * tilt.x
        let pitch = isStill ? 0 : 0.08 * cos(clock * 0.4) - 0.2 * tilt.y
        let appearing: Float = if case .sky = arrival, !isStill { min(1, age * 2.5) } else { 1 }

        stage.page = SIMD4(width, height, pixelsPerPoint, isStill ? 20 : clock)
        stage.figure = SIMD4(center.x, center.y, side, dt)
        stage.turn = SIMD4(yaw, pitch, age, sweep)
        stage.hand = SIMD4(previousHand.x, previousHand.y, hand.x, hand.y)
        stage.grip = SIMD4(isStill ? 0 : pull, speed.x, speed.y, appearing)
        stage.name = Self.box(nameBox)
        stage.legal = Self.box(legalBox)
        stage.flags = SIMD4(isStill ? 1 : 0, kick, tilt.x, Float(count))
        let drawn = isStill ? [] : waves
        func wave(_ index: Int) -> SIMD4<Float> {
            guard index < drawn.count else { return SIMD4() }
            return SIMD4(drawn[index].center.x, drawn[index].center.y, drawn[index].inner, drawn[index].radius)
        }
        func force(_ index: Int) -> SIMD4<Float> {
            guard index < drawn.count else { return SIMD4(0, 0, tilt.y, 0) }
            return SIMD4(drawn[index].power, drawn[index].age, tilt.y, 0)
        }
        stage.waves = (wave(0), wave(1), wave(2))
        stage.force = (force(0), force(1), force(2))
        (stage.deep, stage.mid, stage.ray) = palette.colors(isDark: isDark, redness: min(1, redness * 1.6))
        redness = redness < 0.01 ? 0 : redness * exp(-1.8 * dt)
        previousHand = hand
        kick = 0

        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(kit.move)
        encoder.setBuffer(grains, offset: 0, index: 0)
        encoder.setBytes(&stage, length: MemoryLayout<DustStage>.stride, index: 1)
        encoder.setBuffer(spots, offset: 0, index: 2)
        let group = kit.move.threadExecutionWidth
        encoder.dispatchThreadgroups(
            MTLSize(width: (count + group - 1) / group, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: group, height: 1, depth: 1))
        encoder.endEncoding()
    }

    func draw(with encoder: any MTLRenderCommandEncoder) {
        guard isPlaced else { return }
        encoder.setRenderPipelineState(isDark ? kit.drawOnDark : kit.drawOnLight)
        encoder.setVertexBuffer(grains, offset: 0, index: 0)
        encoder.setVertexBytes(&stage, length: MemoryLayout<DustStage>.stride, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
    }

    private static func box(_ rect: CGRect?) -> SIMD4<Float> {
        guard let rect else { return SIMD4(-10_000, -10_000, -9_999, -9_999) }
        return SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.maxX), Float(rect.maxY))
    }

    /// 摆到出发的位置。只在显卡第一次用这块内存之前做，之后只有着色器写它。
    private func place() {
        guard !isPlaced else { return }
        isPlaced = true
        let count = count
        let all = grains.contents().bindMemory(to: DustGrain.self, capacity: count)
        let middle = SIMD2(Float(size.width) / 2, Float(size.height) / 2)
        var starts: [SIMD2<Float>] = []
        if case .word(let path) = arrival {
            starts = DustFigure.points(in: path, count: count)
            if starts.isEmpty { arrival = .sky }
        }
        let reach = Float(max(size.width, size.height)) * 0.6
        for index in 0..<count where all[index].home.w != DustGrain.Kind.star.rawValue {
            let home = SIMD2(all[index].home.x, all[index].home.y)
            switch arrival {
            case .word:
                let at = starts[index]
                all[index].motion = SIMD4(at.x, at.y, 0, 0)
            case .mark(let side):
                let at = middle + home * Float(side)
                all[index].motion = SIMD4(at.x, at.y, 0, 0)
            case .sky:
                let angle = Float.random(in: 0...(2 * .pi)), distance = reach * .random(in: 0.3...0.85)
                all[index].motion = SIMD4(
                    center.x + cos(angle) * distance, center.y + sin(angle) * distance,
                    -sin(angle) * 240, cos(angle) * 240)
            }
        }
    }
}

/// 粒子的颜色：深处、亮处、光束。深色底上叠加发光，浅色底上要深一点才看得清。
struct DustPalette {
    typealias Tones = (deep: SIMD4<Float>, mid: SIMD4<Float>, ray: SIMD4<Float>)

    /// `redness`：没过校验时往红里偏多少。
    func colors(isDark: Bool, redness: Float = 0) -> Tones {
        let calm: Tones = isDark
            ? (Self.color(0x1266FF), Self.color(0x46B0FF), Self.color(0xF2FBFF))
            : (Self.color(0x0050E0), Self.color(0x0A78FF), Self.color(0x20B4FF))
        guard redness > 0 else { return calm }
        let red: Tones = isDark
            ? (Self.color(0xD81E1E), Self.color(0xFF5A4A), Self.color(0xFFE9E4))
            : (Self.color(0xB3150F), Self.color(0xE8382C), Self.color(0xFF7A5C))
        func mix(_ from: SIMD4<Float>, _ to: SIMD4<Float>) -> SIMD4<Float> { from + (to - from) * redness }
        return (mix(calm.deep, red.deep), mix(calm.mid, red.mid), mix(calm.ray, red.ray))
    }

    private static func color(_ hex: UInt32) -> SIMD4<Float> {
        SIMD4(Float(hex >> 16 & 0xFF) / 255, Float(hex >> 8 & 0xFF) / 255, Float(hex & 0xFF) / 255, 1)
    }
}
