import Synchronization

/// 往账号目录里写文件的闸：写、关、作废都在同一把锁里，互相不穿插。
///
/// - `close()`（退出登录删库前）：等正在写的那一个写完才关，关了以后谁也写不进去。
/// - `invalidate()`（清附件缓存、退到后台放开 SDK）：代次加一，之前开始的下载晚到了也不落盘；之后开始的照常。
public final class FileGate: Sendable {
    private struct State {
        var isOpen = true
        var generation = 0
    }

    private let state = Mutex(State())

    public init() {}

    public var isOpen: Bool { state.withLock { $0.isOpen } }

    /// 现在的代次：开始下载时记下，落盘时交给 `write(since:)` 核对。
    public var generation: Int { state.withLock { $0.generation } }

    /// 还开着、而且从 `generation` 那时到现在没作废过。
    public func isCurrent(_ generation: Int) -> Bool {
        state.withLock { $0.isOpen && $0.generation == generation }
    }

    /// 在锁里写。已经关了、或者 `generation` 之后作废过，就不写，抛 `CancellationError`。
    public func write(since generation: Int? = nil, _ body: () throws -> Void) throws {
        try state.withLock { state in
            guard state.isOpen, generation == nil || generation == state.generation else { throw CancellationError() }
            try body()
        }
    }

    /// 之前开始的都作废；`body`（比如删缓存）在同一把锁里做，删完之前谁也写不进来。已经关了就什么都不做。
    public func invalidate(_ body: () -> Void = {}) {
        state.withLock { state in
            guard state.isOpen else { return }
            state.generation += 1
            body()
        }
    }

    public func close() {
        state.withLock { $0.isOpen = false }
    }
}
