import Testing
@testable import BeamCore

/// 下载落盘和清缓存、放开 SDK、退出登录的先后（#185）。
struct FileGateTests {
    @Test("清缓存之前开始的下载不落盘，之后开始的照常")
    func invalidated() throws {
        let gate = FileGate()
        let old = gate.generation
        var cleared = false
        gate.invalidate { cleared = true }
        #expect(cleared)
        #expect(!gate.isCurrent(old))
        var written = 0
        #expect(throws: CancellationError.self) { try gate.write(since: old) { written += 1 } }
        #expect(written == 0)
        try gate.write(since: gate.generation) { written += 1 }
        #expect(written == 1)
    }

    @Test("关了以后谁也写不进去，也不再清")
    func closed() {
        let gate = FileGate()
        let generation = gate.generation
        gate.close()
        #expect(!gate.isOpen)
        #expect(!gate.isCurrent(generation))
        #expect(throws: CancellationError.self) { try gate.write(since: generation) {} }
        #expect(throws: CancellationError.self) { try gate.write {} }
        var cleared = false
        gate.invalidate { cleared = true }
        #expect(!cleared)
    }

    @Test("写的时候出的错原样抛出，闸还能用")
    func bodyThrows() throws {
        struct Failure: Error {}
        let gate = FileGate()
        #expect(throws: Failure.self) { try gate.write { throw Failure() } }
        try gate.write {}
    }
}
