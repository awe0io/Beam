import Foundation
import Testing
@testable import BeamCore

@Suite struct FileSizeTests {
    @Test(arguments: [
        (Int64(-5), "0 B"),
        (0, "0 B"),
        (999, "999 B"),
        (1_000, "1 KB"),
        (1_234, "1.2 KB"),
        (999_949, "999.9 KB"),
        (999_950, "1 MB"),
        (1_500_000, "1.5 MB"),
        (48_000_000, "48 MB"),
        (123_456_789, "123.5 MB"),
        (3_210_000_000, "3.2 GB"),
        (2_000_000_000_000, "2 TB"),
        (5_400_000_000_000_000, "5.4 PB"),
    ])
    func formats(bytes: Int64, expected: String) {
        #expect(FileSize.string(bytes: bytes, locale: Locale(identifier: "en_US")) == expected)
    }

    @Test func decimalSeparatorFollowsTheRegion() {
        #expect(FileSize.string(bytes: 1_234, locale: Locale(identifier: "de_DE")) == "1,2 KB")
        #expect(FileSize.string(bytes: 1_234, locale: Locale(identifier: "zh_Hans_CN")) == "1.2 KB")
        #expect(FileSize.string(bytes: 48_000_000, locale: Locale(identifier: "de_DE")) == "48 MB")
    }
}

@Suite struct RelativeDayTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func relativeWords() {
        let now = date(2026, 12, 10, 9)
        #expect(RelativeDay.title(for: date(2026, 12, 10, 0, 0), now: now, calendar: calendar, locale: .zhHans) == "今天")
        #expect(RelativeDay.title(for: date(2026, 12, 10, 23, 59), now: now, calendar: calendar, locale: .zhHans) == "今天")
        #expect(RelativeDay.title(for: date(2026, 12, 9, 23, 59), now: now, calendar: calendar, locale: .zhHans) == "昨天")
        #expect(RelativeDay.title(for: date(2026, 12, 11, 0, 1), now: now, calendar: calendar, locale: .zhHans) == "明天")
    }

    @Test func otherDaysAreMonthDayAndWeekday() {
        let now = date(2026, 12, 10)
        // 2026-12-09 是周三，但它是昨天；往前一天看月日写法。
        #expect(RelativeDay.title(for: date(2026, 12, 8), now: now, calendar: calendar, locale: .zhHans) == "12月8日 周二")
        #expect(RelativeDay.title(for: date(2026, 12, 12), now: now, calendar: calendar, locale: .zhHans) == "12月12日 周六")
        #expect(RelativeDay.title(for: date(2026, 12, 13), now: now, calendar: calendar, locale: .zhHans) == "12月13日 周日")
        #expect(RelativeDay.title(for: date(2026, 1, 1), now: now, calendar: calendar, locale: .zhHans) == "1月1日 周四")
        #expect(RelativeDay.title(for: date(2026, 12, 9), now: date(2026, 12, 20), calendar: calendar, locale: .zhHans) == "12月9日 周三")
    }

    @Test func otherYearsShowTheYear() {
        let now = date(2026, 12, 10)
        #expect(RelativeDay.title(for: date(2025, 12, 9), now: now, calendar: calendar, locale: .zhHans) == "2025年12月9日 周二")
        #expect(RelativeDay.title(for: date(2027, 1, 5), now: now, calendar: calendar, locale: .zhHans) == "2027年1月5日 周二")
        // 跨年的昨天、明天照样写字，不带年份。
        #expect(RelativeDay.title(for: date(2026, 12, 31), now: date(2027, 1, 1), calendar: calendar, locale: .zhHans) == "昨天")
    }

    @Test func acrossMonthAndYearEnds() {
        #expect(RelativeDay.title(for: date(2026, 12, 31), now: date(2027, 1, 1), calendar: calendar, locale: .zhHans) == "昨天")
        #expect(RelativeDay.title(for: date(2027, 1, 1), now: date(2026, 12, 31), calendar: calendar, locale: .zhHans) == "明天")
        #expect(RelativeDay.title(for: date(2026, 2, 28), now: date(2026, 3, 1), calendar: calendar, locale: .zhHans) == "昨天")
    }

    @Test func shortTitleForTheChatList() {
        let now = date(2026, 12, 10, 9)
        #expect(RelativeDay.shortTitle(for: date(2026, 12, 9, 23, 59), now: now, calendar: calendar, locale: .zhHans) == "昨天")
        #expect(RelativeDay.shortTitle(for: date(2026, 12, 8), now: now, calendar: calendar, locale: .zhHans) == "12月8日")
        #expect(RelativeDay.shortTitle(for: date(2025, 1, 5), now: now, calendar: calendar, locale: .zhHans) == "2025年1月5日")
        #expect(RelativeDay.shortTitle(for: date(2025, 1, 5), now: now, calendar: calendar, locale: .english) == "Jan 5, 2025")
        #expect(RelativeDay.shortTitle(for: date(2026, 12, 9), now: now, calendar: calendar, locale: .english) == "Yesterday")
        #expect(RelativeDay.shortTitle(for: date(2026, 12, 8), now: now, calendar: calendar, locale: .english) == "Dec 8")
    }

    @Test func englishUsesTheSystemDateFormat() {
        let now = date(2026, 12, 10)
        #expect(RelativeDay.title(for: date(2026, 12, 9), now: now, calendar: calendar, locale: .english) == "Yesterday")
        #expect(RelativeDay.title(for: date(2026, 12, 8), now: now, calendar: calendar, locale: .english) == "Tue, Dec 8")
        #expect(RelativeDay.title(for: date(2025, 12, 9), now: now, calendar: calendar, locale: .english) == "Tue, Dec 9, 2025")
    }

    @Test func usesTheCalendarsTimeZone() {
        // 东京 12 月 10 日 08:00 是 UTC 12 月 9 日 23:00。
        let instant = date(2026, 12, 10, 8)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = date(2026, 12, 10, 20)
        #expect(RelativeDay.title(for: instant, now: now, calendar: calendar, locale: .zhHans) == "今天")
        #expect(RelativeDay.title(for: instant, now: now, calendar: utc, locale: .zhHans) == "昨天")
    }
}

@Suite struct HomeserverAddressTests {
    @Test(arguments: [
        ("matrix.example.com", "https://matrix.example.com"),
        ("  Matrix.Example.COM  ", "https://matrix.example.com"),
        ("https://matrix.example.com/", "https://matrix.example.com"),
        ("HTTPS://beam.example.org:8448", "https://beam.example.org:8448"),
        ("http://127.0.0.1:18990", "http://127.0.0.1:18990"),
        ("http://localhost:18990/", "http://localhost:18990"),
        ("localhost", "https://localhost"),
        ("http://192.168.1.20:8008", "http://192.168.1.20:8008"),
        ("http://nas.local", "http://nas.local"),
    ])
    func accepts(input: String, expected: String) {
        #expect(HomeserverAddress.normalize(input)?.absoluteString == expected)
    }

    @Test(arguments: [
        "",
        "   ",
        "example",
        "matrix example.com",
        "ftp://matrix.example.com",
        "https://matrix.example.com/path",
        "https://matrix.example.com?x=1",
        "https://user:pw@matrix.example.com",
        "-bad.example.com",
        "bad-.example.com",
        "matrix..example.com",
        "mat_rix.example.com",
        "https://",
        // 公网只认 https。
        "http://matrix.example.com",
        "http://8.8.8.8",
        "http://172.32.0.1",
    ])
    func rejects(input: String) {
        #expect(HomeserverAddress.normalize(input) == nil)
    }

    @Test func localHosts() {
        for host in ["localhost", "127.0.0.1", "10.0.0.5", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.1.1", "nas.local"] {
            #expect(HomeserverAddress.isLocal(host: host), "\(host)")
        }
        for host in ["example.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "1.2.3", "256.1.1.1", "localhost.example.com"] {
            #expect(!HomeserverAddress.isLocal(host: host), "\(host)")
        }
    }
}

@Suite struct MatrixUserIDTests {
    @Test func parsesFullIDs() {
        let id = MatrixUserID("@alice:example.com")
        #expect(id == MatrixUserID(localpart: "alice", server: "example.com"))
        #expect(id?.description == "@alice:example.com")
        #expect(MatrixUserID("@bob:localhost:18990")?.server == "localhost:18990")
        #expect(MatrixUserID("alice:example.com") == nil)
        #expect(MatrixUserID("@Alice:example.com") == nil)
        #expect(MatrixUserID("@alice:") == nil)
    }

    @Test func localpartRules() {
        #expect(MatrixUserID.isValidLocalpart("alice.w_1=2-3/4+5"))
        #expect(!MatrixUserID.isValidLocalpart(""))
        #expect(!MatrixUserID.isValidLocalpart("Alice"))
        #expect(!MatrixUserID.isValidLocalpart("林晓"))
        #expect(!MatrixUserID.isValidLocalpart("a b"))
        #expect(!MatrixUserID.isValidLocalpart(String(repeating: "a", count: 256)))
    }

    @Test func localpartFromInput() {
        #expect(MatrixUserID.localpart(fromInput: "  Alice ") == "alice")
        #expect(MatrixUserID.localpart(fromInput: "@alice") == "alice")
        #expect(MatrixUserID.localpart(fromInput: "@Alice:example.com") == "alice")
        #expect(MatrixUserID.localpart(fromInput: "") == nil)
        #expect(MatrixUserID.localpart(fromInput: "@") == nil)
        #expect(MatrixUserID.localpart(fromInput: "a b") == nil)
        #expect(MatrixUserID.signInName(fromInput: " Alice ")! == ("alice", nil))
        #expect(MatrixUserID.signInName(fromInput: "@Alice:Example.org")! == ("alice", "example.org"))
        #expect(MatrixUserID.signInName(fromInput: "alice:matrix.example.org:8448")! == ("alice", "matrix.example.org:8448"))
        #expect(MatrixUserID.signInName(fromInput: "@alice:") == nil)
        #expect(MatrixUserID.signInName(fromInput: "@alice:not a server") == nil)
    }
}

@Suite struct LooksLikeEmailTests {
    @Test func tellsEmailsFromUserIDs() {
        for email in ["lin@example.com", " a@b "] { #expect(MatrixUserID.looksLikeEmail(email), "\(email)") }
        for id in ["", "lin", "@lin", "@lin:example.com", "lin:example.com"] { #expect(!MatrixUserID.looksLikeEmail(id), "\(id)") }
    }
}
