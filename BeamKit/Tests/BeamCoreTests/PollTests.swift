import Foundation
import Testing
@testable import BeamCore

@Suite struct PollTests {
    private func poll(votes: [String: [String]], max: Int = 1, early: Bool = true, ended: Bool = false) -> Poll {
        Poll(question: "吃什么", answers: [(id: "1", text: "面"), (id: "2", text: "饭"), (id: "3", text: "粥")], votes: votes,
             ownUserID: "@me:x", maxSelections: max, showsResultsEarly: early, isEnded: ended)
    }

    @Test func countsVotesAndVoters() {
        let poll = poll(votes: ["1": ["@me:x", "@a:x"], "2": ["@a:x"], "没有这一项": ["@b:x"]], max: 2)
        #expect(poll.options.map(\.votes) == [2, 1, 0])
        #expect(poll.options.map(\.isMine) == [true, false, false])
        #expect(poll.voters == 2)
        #expect(poll.share(of: poll.options[1]) == 0.5)
        #expect(self.poll(votes: [:]).share(of: poll.options[2]) == 0)
    }

    @Test func singleChoiceSwitchesAndUndoes() {
        let poll = poll(votes: ["1": ["@me:x"]])
        #expect(poll.selection(tapping: "2") == ["2"])
        #expect(poll.selection(tapping: "1") == [])
        #expect(poll.selection(tapping: "没有这一项") == nil)
        #expect(self.poll(votes: [:], ended: true).selection(tapping: "1") == nil)
    }

    @Test func multipleChoiceStopsAtTheLimit() {
        #expect(poll(votes: ["3": ["@me:x"]], max: 2).selection(tapping: "1") == ["1", "3"])
        #expect(poll(votes: ["1": ["@me:x"], "3": ["@me:x"]], max: 2).selection(tapping: "2") == nil)
        #expect(poll(votes: ["1": ["@me:x"], "3": ["@me:x"]], max: 2).selection(tapping: "3") == ["1"])
    }

    @Test func selectingShowsTheChangeRightAway() {
        let before = poll(votes: ["1": ["@me:x", "@a:x"], "2": ["@b:x"]])
        let switched = before.selecting(["2"])
        #expect(switched.options.map(\.votes) == [1, 2, 0])
        #expect(switched.ownSelection == ["2"])
        #expect(switched.voters == 3)
        #expect(before.selecting([]).voters == 2)
        #expect(before.selecting(["1"]) == before)
        #expect(poll(votes: [:]).selecting(["3"]).voters == 1)
    }

    @Test func resultsAndWinners() {
        #expect(!poll(votes: [:], early: false).showsResults)
        #expect(poll(votes: [:], early: false, ended: true).showsResults)
        #expect(poll(votes: ["1": ["@a:x"], "2": ["@b:x"]], ended: true).winners == ["1", "2"])
        #expect(poll(votes: ["1": ["@a:x"]]).winners.isEmpty)
        #expect(poll(votes: [:], ended: true).winners.isEmpty)
    }

    @Test func draftNeedsAQuestionAndTwoDifferentOptions() {
        var draft = PollDraft(question: " 吃什么 ", options: ["面", " "])
        #expect(!draft.canSend)
        draft.options = ["面", "", " 饭 "]
        #expect(draft.canSend)
        #expect(draft.cleanOptions == ["面", "饭"])
        draft.options = ["面", "面 "]
        #expect(draft.hasDuplicates)
        #expect(!draft.canSend)
        draft = PollDraft(question: "", options: ["面", "饭"])
        #expect(!draft.canSend)
        #expect(PollDraft().isEmpty)
        #expect(!PollDraft(question: "问", options: (0...PollDraft.maxOptions).map(String.init)).canSend)
    }

    @Test func previewAndReport() {
        let poll = poll(votes: [:])
        #expect(ChatMessage.preview(of: .poll(poll), locale: .zhHans) == "[投票] 吃什么")
        #expect(ChatMessage.preview(of: .poll(poll), locale: .english) == "[Poll] 吃什么")
        let message = ChatMessage(id: "$1", senderID: "@a:x", senderName: "A", isOwn: false, kind: .poll(poll), date: .now)
        #expect(message.reportContent == "[投票] 吃什么：面、饭、粥")
    }
}

@Suite struct VoiceNoteTests {
    @Test func levelsFromDecibels() {
        #expect(VoiceNote.level(decibels: 0) == 1)
        #expect(VoiceNote.level(decibels: -25) == 0.5)
        #expect(VoiceNote.level(decibels: -160) == 0)
        #expect(VoiceNote.level(decibels: .nan) == 0)
    }

    @Test func waveformKeepsPeaks() {
        #expect(VoiceNote.waveform([0.1, 0.2]) == [0.1, 0.2])
        #expect(VoiceNote.waveform([0, 1, 0, 0, 0.5, 0], count: 3) == [1, 0, 0.5])
        #expect(VoiceNote.waveform([Float](repeating: 0.3, count: 1000)).count == VoiceNote.waveformSamples)
    }

    @Test func barsAlwaysFillTheWidth() {
        #expect(VoiceNote.bars([], count: 3) == [0, 0, 0])
        #expect(VoiceNote.bars([0.2, 0.8], count: 4) == [0.2, 0.2, 0.8, 0.8])
        #expect(VoiceNote.bars([Float](repeating: 1, count: 90), count: 30).count == 30)
    }

    @Test func timeText() {
        #expect(VoiceNote.timeText(0) == "0:00")
        #expect(VoiceNote.timeText(7.9) == "0:07")
        #expect(VoiceNote.timeText(750) == "12:30")
        #expect(VoiceNote.timeText(3723) == "1:02:03")
        #expect(VoiceNote.timeText(.infinity) == "0:00")
    }

    /// 语音消息不进“照片和文件”，普通音频文件照样在文档里。
    @Test func voiceStaysOutOfTheMediaLibrary() {
        func message(_ id: String, waveform: [Float]?) -> ChatMessage {
            ChatMessage(id: id, senderID: "@a:x", senderName: "A", isOwn: false,
                        kind: .attachment(Attachment(kind: .audio, filename: "a.m4a", source: "{}", waveform: waveform)), date: .now)
        }
        let sections = MediaLibrary.sections([message("1", waveform: []), message("2", waveform: nil)], filter: .all)
        #expect(sections.flatMap(\.files).map(\.id) == ["2"])
    }
}

@Suite struct GeoURITests {
    @Test func writesCoordinatesAndAccuracy() {
        let location = SharedLocation(latitude: 35.681236, longitude: 139.767125)
        #expect(location.geoURI() == "geo:35.681236,139.767125")
        #expect(location.geoURI(accuracy: 12.3) == "geo:35.681236,139.767125;u=13")
        #expect(location.geoURI(accuracy: -1) == "geo:35.681236,139.767125")
        #expect(SharedLocation(geoURI: location.geoURI(accuracy: 5)) == location)
    }
}
