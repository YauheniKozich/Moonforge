//
//  LRUCacheTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 19.03.26.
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

    @Test
    func testEvictsByMaxTotalCost() {
        let cache = LRUCache<String, Int>(capacity: 10, maxTotalCost: 100)
        cache.setValue(1, forKey: "A", cost: 40)
        cache.setValue(2, forKey: "B", cost: 40)
        #expect(cache.totalCost == 80)

        let evicted = cache.setValueReportingEvictions(3, forKey: "C", cost: 50)
        #expect(evicted == 1)
        #expect(cache.value(forKey: "A") == nil)
        #expect(cache.value(forKey: "B") != nil)
        #expect(cache.value(forKey: "C") != nil)
        #expect(cache.totalCost == 90)
    }

    @Test
    func testUpdatingCostAdjustsTotalCostAndEvicts() {
        let cache = LRUCache<String, Int>(capacity: 10, maxTotalCost: 100)
        cache.setValue(1, forKey: "A", cost: 30)
        cache.setValue(2, forKey: "B", cost: 30)
        #expect(cache.totalCost == 60)

        let evicted = cache.setValueReportingEvictions(20, forKey: "B", cost: 80)
        #expect(evicted == 1)
        #expect(cache.value(forKey: "A") == nil)
        #expect(cache.value(forKey: "B") == 20)
        #expect(cache.totalCost == 80)
    }

    @Test
    func testItemExceedingBudgetIsNotRetained() {
        let cache = LRUCache<String, Int>(capacity: 10, maxTotalCost: 50)
        let evicted = cache.setValueReportingEvictions(1, forKey: "Huge", cost: 60)
        #expect(evicted == 1)
        #expect(cache.isEmpty)
        #expect(cache.totalCost == 0)
    }

    @Test
    func testRemoveAndClearResetTotalCost() {
        let cache = LRUCache<String, Int>(capacity: 10, maxTotalCost: 200)
        cache.setValue(1, forKey: "A", cost: 40)
        cache.setValue(2, forKey: "B", cost: 60)
        cache.removeValue(forKey: "A")
        #expect(cache.totalCost == 60)
        cache.removeAll()
        #expect(cache.totalCost == 0)
        #expect(cache.isEmpty)
    }
}
