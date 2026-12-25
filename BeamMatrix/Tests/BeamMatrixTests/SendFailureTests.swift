import MatrixRustSDK
import Testing
@testable import BeamMatrix

/// 没发出去的消息给不给“重发”：服务器嫌太大的重发多少次都一样，还会一直堵着后面的消息，只给“删除”。
struct SendFailureTests {
    /// 两句都是实际拿到的：tuwunel 回的，和前面的 nginx 自己拦下的。
    @Test(arguments: [
        "the server returned an error: [413 / M_TOO_LARGE] M_TOO_LARGE: PDU exceeds 65535 bytes",
        "the server returned an error: [413] <non-json bytes>",
    ])
    func tooLargeCanOnlyBeDeleted(message: String) {
        #expect(!MessageMapping.canRetry(.genericApiError(msg: message)))
        #expect(MessageMapping.reason(.genericApiError(msg: message)) != MessageMapping.reason(.genericApiError(msg: "")))
    }

    @Test func otherErrorsCanBeRetried() {
        #expect(MessageMapping.canRetry(.genericApiError(msg: "the server returned an error: [502] <non-json bytes>")))
        #expect(MessageMapping.canRetry(.genericApiError(msg: "error sending request for url (https://example.com/413)")))
        #expect(!MessageMapping.canRetry(.missingMediaContent))
    }
}
