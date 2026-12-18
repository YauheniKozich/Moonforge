//
//  LRUCacheTests.swift
//  MoonforgeTests
//
//  Created by Codex on 19.03.26.
//

import Testing
@testable import Moonforge

@Suite
struct LRUCacheTests {
    @Test
    func testEvictsLeastRecentlyUsed() {
        let cache = LRUCache<String, Int>(capacity: 2)
        cache.setValue(1, forKey: "A")
        cache.setValue(2, forKey: "B")

        _ = cache.value(forKey: "A") // A becomes most recently used
        cache.setValue(3, forKey: "C") // should evict B

        #expect(cache.value(forKey: "A") != nil)
        #expect(cache.value(forKey: "B") == nil)
        #expect(cache.value(forKey: "C") != nil)
    }

    @Test
    func testReadUpdatesRecency() {
        let cache = LRUCache<String, Int>(capacity: 2)
        cache.setValue(10, forKey: "X")
        cache.setValue(20, forKey: "Y")

        _ = cache.value(forKey: "X")
        cache.setValue(30, forKey: "Z")

        #expect(cache.value(forKey: "X") != nil)
        #expect(cache.value(forKey: "Y") == nil)
    }

    @Test
    func testRemoveValuesReentrancy() {
        let cache = LRUCache<String, Int>(capacity: 5)
        cache.setValue(1, forKey: "A")
        cache.setValue(2, forKey: "B")
        cache.setValue(3, forKey: "C")

        #expect(cache.count == 3)

        cache.removeValues { key in
            _ = cache.count
            _ = cache.value(forKey: "A")
            return key == "B"
        }

        #expect(cache.count == 2)
        #expect(cache.value(forKey: "B") == nil)
        #expect(cache.value(forKey: "A") != nil)
        #expect(cache.value(forKey: "C") != nil)
    }
}
