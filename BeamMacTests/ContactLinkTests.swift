import BeamCore
import Foundation
import Testing
@testable import Beam

@MainActor
@Suite struct ContactLinkTests {
    @Test func validUniversalLinkPresentsWhenReady() throws {
        let links = IncomingContactLinks()
        let url = try #require(URL(string: "https://beam.awe0.com/u/Amy"))

        #expect(links.handle(url))
        #expect(links.asking == nil)
        #expect(links.token == 1)

        links.consumeIfReady()
        #expect(links.asking?.address == .username("amy", server: "beam.awe0.com"))

        // 消费过一次就不再重复弹。
        let firstID = links.asking?.id
        links.consumeIfReady()
        #expect(links.asking?.id == firstID)
    }

    /// 聊天里点到的好友链接：同一个人点两次，两次都弹。
    @Test func tappedLinkPresentsEveryTime() throws {
        let links = IncomingContactLinks()
        let address = try #require(MatrixUserID.fromQRCode("https://matrix.to/#/@amy:example.com"))

        links.handle(address)
        links.consumeIfReady()
        let first = links.asking
        #expect(first?.address == address)

        links.handle(address)
        links.consumeIfReady()
        #expect(links.token == 2)
        #expect(links.asking?.address == address)
        #expect(links.asking?.id != first?.id)
    }

    @Test func invalidURLIsIgnored() throws {
        let links = IncomingContactLinks()
        let url = try #require(URL(string: "https://example.com/u/amy"))

        #expect(!links.handle(url))
        #expect(links.token == 0)
        links.consumeIfReady()
        #expect(links.asking == nil)
    }

    @Test func expiredLinkIsDropped() throws {
        var clock = ContinuousClock.now
        let links = IncomingContactLinks(expiry: .seconds(60)) { clock }
        let url = try #require(URL(string: "https://beam.awe0.com/u/amy"))

        #expect(links.handle(url))
        clock = clock.advanced(by: .seconds(61))
        links.consumeIfReady()
        #expect(links.asking == nil)
    }

    @Test func clearDropsPendingAndAsking() throws {
        let links = IncomingContactLinks()
        let url = try #require(URL(string: "https://beam.awe0.com/u/amy"))

        #expect(links.handle(url))
        links.consumeIfReady()
        #expect(links.asking != nil)

        #expect(links.handle(url))
        links.clear()
        #expect(links.asking == nil)
        links.consumeIfReady()
        #expect(links.asking == nil)
    }
}
