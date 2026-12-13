import Foundation
import Testing
@testable import BeamCore

@Suite struct ListDiffTests {
    @Test func appliesEachKindInOrder() {
        var list = [1, 2, 3]
        list.apply([
            .pushFront(0),        // 0 1 2 3
            .pushBack(4),         // 0 1 2 3 4
            .insert(2, 9),        // 0 1 9 2 3 4
            .set(0, 7),           // 7 1 9 2 3 4
            .remove(1),           // 7 9 2 3 4
            .popFront,            // 9 2 3 4
            .popBack,             // 9 2 3
            .append([5, 6]),      // 9 2 3 5 6
            .truncate(3),         // 9 2 3
        ])
        #expect(list == [9, 2, 3])
    }

    @Test func resetAndClearReplaceEverything() {
        var list = [1, 2]
        list.apply(.reset([8]))
        #expect(list == [8])
        list.apply(.clear)
        #expect(list.isEmpty)
    }

    @Test func outOfRangeIsIgnored() {
        var list = [1]
        list.apply([.set(3, 0), .remove(5), .insert(4, 0), .truncate(10), .insert(-1, 0)])
        #expect(list == [1])
        var empty: [Int] = []
        empty.apply([.popFront, .popBack])
        #expect(empty.isEmpty)
    }

    @Test func insertAtEndAppends() {
        var list = [1]
        list.apply(.insert(1, 2))
        #expect(list == [1, 2])
    }
}

@Suite struct ChatMessagePreviewTests {
    @Test func textUsesFirstLine() {
        #expect(ChatMessage.preview(of: .text("晚上见\n带上电脑")) == "晚上见")
        #expect(ChatMessage.preview(of: .text("")) == "")
    }

    @Test func attachmentsAndUndecryptable() {
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .image, filename: "IMG_0001.HEIC", source: "{}"))) == "[图片] IMG_0001.HEIC")
        #expect(ChatMessage.preview(of: .attachment(Attachment(kind: .file, filename: "合同.pdf", source: "{}"))) == "[文件] 合同.pdf")
        #expect(ChatMessage.preview(of: .undecryptable) == "无法解密的消息")
    }
}

@Suite struct ContactInputTests {
    @Test(arguments: [
        ("lin", "@lin:beam.awe0.com"),
        ("  Lin ", "@lin:beam.awe0.com"),
        ("@lin", "@lin:beam.awe0.com"),
        ("@amy:example.com", "@amy:example.com"),
        ("amy:example.com", "@amy:example.com"),
    ])
    func parses(input: String, expected: String) {
        #expect(MatrixUserID.contact(fromInput: input, defaultServer: "beam.awe0.com")?.description == expected)
    }

    @Test(arguments: ["", "@", "林", "a b", "@amy:", "amy:exa mple.com"])
    func rejects(input: String) {
        #expect(MatrixUserID.contact(fromInput: input, defaultServer: "beam.awe0.com") == nil)
    }
}

@Suite struct AttachmentTests {
    @Test func aspectRatioIsClamped() {
        #expect(Attachment(kind: .image, filename: "a", width: 4000, height: 3000, source: "").aspectRatio == 0.75)
        #expect(Attachment(kind: .image, filename: "a", width: 100, height: 1000, source: "").aspectRatio == 3)
        #expect(Attachment(kind: .image, filename: "a", width: 1000, height: 100, source: "").aspectRatio == 1.0 / 3)
        #expect(Attachment(kind: .image, filename: "a", source: "").aspectRatio == 0.75)
        #expect(Attachment(kind: .image, filename: "a", width: 0, height: 10, source: "").aspectRatio == 0.75)
    }
}
