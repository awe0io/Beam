import Testing
@testable import BeamCore

@Suite struct RecentlyUsedTests {
    @Test func dropsTheLeastRecentlyUsed() {
        var cache = RecentlyUsed<Int>(limit: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        // 看过一次 a，最久没用的变成 b。
        #expect(cache.value(for: "a") == 1)
        cache.insert(3, for: "c")
        #expect(cache.keys == ["a", "c"])
        #expect(cache.value(for: "b") == nil)
    }

    @Test func replacesTheSameKey() {
        var cache = RecentlyUsed<Int>(limit: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "a")
        #expect(cache.keys == ["a"])
        #expect(cache.value(for: "a") == 2)
    }

    @Test func removes() {
        var cache = RecentlyUsed<Int>(limit: 3)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        cache.remove("a")
        #expect(cache.keys == ["b"])
        cache.removeAll()
        #expect(cache.keys.isEmpty)
    }

    /// 放开的时候真的松手：留着的会话对象要能释放（数据库连接跟着它关）。
    @Test func releasesEvictedValues() {
        final class Object {}
        var cache = RecentlyUsed<Object>(limit: 1)
        weak var first: Object?
        do {
            let object = Object()
            first = object
            cache.insert(object, for: "a")
        }
        #expect(first != nil)
        cache.insert(Object(), for: "b")
        #expect(first == nil)
    }
}
