import BeamCore
import Foundation
import MatrixRustSDK
import Synchronization
import Testing
@testable import BeamMatrix

/// 扫码让电脑登录：审批页地址是对面那台电脑传来的，不是自己服务器的就停下，不打开、不往下走（#181、#190）。
@Suite struct QRGrantTests {
    /// 数取消了几次（Mutex 不能被逃逸闭包直接捕获，包一层类）。
    private final class Counter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    private let issuer = "https://beam.example.com/"

    private func makeProgress() -> (GrantProgress, AsyncStream<QRGrantStep>) {
        let (steps, continuation) = AsyncStream.makeStream(of: QRGrantStep.self)
        return (GrantProgress(continuation, issuer: issuer), steps)
    }

    private func waitingForAuth(_ uri: String) -> GrantQrLoginProgress {
        .waitingForAuth(verificationUri: uri, continuationSender: ContinuationMessageSender(noHandle: .init()))
    }

    private func collect(_ steps: AsyncStream<QRGrantStep>) async -> [QRGrantStep] {
        var all: [QRGrantStep] = []
        for await step in steps { all.append(step) }
        return all
    }

    @Test func ownServerPageIsOpened() async throws {
        let (progress, steps) = makeProgress()
        let cancelled = Counter()
        progress.onUntrustedPage { cancelled.add() }
        progress.onUpdate(state: waitingForAuth("https://beam.example.com/device?code=AB12"))
        progress.continuation.finish()
        #expect(await collect(steps) == [.approveInBrowser(try #require(URL(string: "https://beam.example.com/device?code=AB12")))])
        #expect(!progress.hasUntrustedPage)
        #expect(cancelled.value == 0)
        #expect(progress.continuationSender.withLock { $0 != nil })
    }

    @Test(arguments: [
        "https://evil.example.com/device?code=AB12",
        "http://beam.example.com/device",
        "https://beam.example.com:8443/device",
        "https://beam.example.com@evil.example.com/device",
        "javascript:alert(1)",
        "",
    ], [true, false])
    func foreignPageStopsTheGrant(uri: String, reportedBeforeHook: Bool) async {
        let (progress, steps) = makeProgress()
        let cancelled = Counter()
        // SDK 的进度可能比 `onUntrustedPage` 登记得还早，两种先后都要停下。
        if reportedBeforeHook { progress.onUpdate(state: waitingForAuth(uri)) }
        progress.onUntrustedPage { cancelled.add() }
        if !reportedBeforeHook { progress.onUpdate(state: waitingForAuth(uri)) }
        progress.continuation.finish()
        #expect(await collect(steps).isEmpty)
        #expect(progress.hasUntrustedPage)
        #expect(cancelled.value == 1)
        // 没留下继续用的 sender，走不到传密钥那一步。
        #expect(progress.continuationSender.withLock { $0 == nil })
    }
}
