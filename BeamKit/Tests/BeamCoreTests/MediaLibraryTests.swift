import Foundation
import Testing
@testable import BeamCore

@Suite struct MediaLibraryTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private func message(_ id: String, _ kind: ChatMessage.AttachmentKind, at date: Date,
                         state: ChatMessage.SendState = .sent) -> ChatMessage {
        ChatMessage(id: id, senderID: "@a:x", senderName: "A", isOwn: false,
                    kind: .attachment(BeamCore.Attachment(kind: kind, filename: id, source: "{}")), date: date, sendState: state)
    }

    @Test func groupsByDayNewestFirstAndSplitsFiles() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15)))
        let yesterday = now.addingTimeInterval(-86_400)
        let messages = [
            message("old-photo", .image, at: yesterday),
            ChatMessage(id: "text", senderID: "@a:x", senderName: "A", isOwn: false, kind: .text("hi"), date: now),
            message("doc", .file, at: now.addingTimeInterval(-60)),
            message("video", .video, at: now.addingTimeInterval(-30)),
            message("sending", .image, at: now, state: .sending(progress: 0.5)),
        ]
        let sections = MediaLibrary.sections(messages, filter: .all, now: now, calendar: calendar, locale: .zhHans)
        #expect(sections.map(\.title) == ["今天", "昨天"])
        #expect(sections[0].media.map(\.id) == ["video"])
        #expect(sections[0].files.map(\.id) == ["doc"])
        #expect(sections[1].media.map(\.id) == ["old-photo"])
    }

    @Test func filters() throws {
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15)))
        let messages = [message("p", .image, at: now), message("v", .video, at: now),
                        message("f", .file, at: now), message("a", .audio, at: now)]
        func ids(_ filter: MediaLibrary.Filter) -> [String] {
            MediaLibrary.sections(messages, filter: filter, now: now, calendar: calendar).flatMap { $0.media + $0.files }.map(\.id)
        }
        #expect(ids(.photos) == ["p"])
        #expect(ids(.videos) == ["v"])
        #expect(ids(.documents) == ["a", "f"])
    }
}
