//
//  LRUCache.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 19.03.26.
//

import Foundation
import os

// MARK: - LRU Cache

/// Потокобезопасный LRU кэш на основе словаря и двунаправленного списка
final class LRUCache<Key: Hashable, Value> {
    private final class Node {
        let key: Key
        var value: Value
        var cost: Int
        // Узлы удерживаются словарём и связью next; слабая prev исключает цикл удержания.
        weak var prev: Node?
        var next: Node?

        init(key: Key, value: Value, cost: Int) {
            self.key = key
            self.value = value
            self.cost = cost
        }
    }

    private struct State {
        var storage: [Key: Node] = [:]
        var head: Node?
        var tail: Node?
        var totalCost: Int = 0
    }

    private let _capacity: Int
    private let _maxTotalCost: Int?
    var capacity: Int { _capacity }
    var maxTotalCost: Int? { _maxTotalCost }
    private let lock = OSAllocatedUnfairLock<State>(uncheckedState: State())

    init(capacity: Int, maxTotalCost: Int? = nil) {
        precondition(capacity > 0, "LRUCache capacity must be greater than 0")
        if let maxTotalCost {
            precondition(maxTotalCost > 0, "LRUCache maxTotalCost must be greater than 0")
        }
        self._capacity = capacity
        self._maxTotalCost = maxTotalCost
    }

    var count: Int {
        lock.withLockUnchecked { $0.storage.count }
    }

    var totalCost: Int {
        lock.withLockUnchecked { $0.totalCost }
    }

    var isEmpty: Bool {
        lock.withLockUnchecked { $0.storage.isEmpty }
    }

    func value(forKey key: Key) -> Value? {
        lock.withLockUnchecked { state in
            guard let node = state.storage[key] else { return nil }
            moveToHead(node, state: &state)
            return node.value
        }
    }

    func setValue(_ value: Value, forKey key: Key, cost: Int = 0) {
        _ = setValueReportingEvictions(value, forKey: key, cost: cost)
    }

    /// Inserts or updates a value and reports how many entries were evicted to stay within limits.
    func setValueReportingEvictions(_ value: Value, forKey key: Key, cost: Int = 0) -> Int {
        let sanitizedCost = max(0, cost)
        return lock.withLockUnchecked { state in
            if let node = state.storage[key] {
                node.value = value
                state.totalCost += sanitizedCost - node.cost
                node.cost = sanitizedCost
                moveToHead(node, state: &state)
            } else {
                let node = Node(key: key, value: value, cost: sanitizedCost)
                state.storage[key] = node
                state.totalCost += sanitizedCost
                insertAtHead(node, state: &state)
            }

            var evicted = 0
            while state.tail != nil,
                  state.storage.count > capacity || exceedsCostLimit(state.totalCost) {
                removeTail(state: &state)
                evicted += 1
            }
            return evicted
        }
    }

    private func exceedsCostLimit(_ totalCost: Int) -> Bool {
        guard let maxTotalCost else { return false }
        return totalCost > maxTotalCost
    }

    func removeValue(forKey key: Key) {
        lock.withLockUnchecked { state in
            removeValue(forKey: key, state: &state)
        }
    }

    /// Удаляет элементы, ключи которых удовлетворяют предикату.
    ///
    /// Семантика конкурентности:
    /// - Снимок ключей: на момент вызова создаётся снимок существующих ключей под замком.
    /// - Вычисление предиката: предикат выполняется вне лока, что исключает взаимные блокировки
    ///   при повторном обращении (reentrancy) к методам кэша (`count`, `value(forKey:)`).
    /// - Удаление: совпавшие ключи удаляются атомарно под замком. Если ключ был удалён или вытеснен
    ///   параллельным потоком между снимком и удалением, операция безопасно пропускает его.
    ///   Если значение для ключа было конкурентно обновлено, удаление подчиняется естественному
    ///   порядку линеаризации (обновление -> последующее удаление).
    func removeValues(where shouldRemove: (Key) -> Bool) {
        let keysToEvaluate = lock.withLockUnchecked { Array($0.storage.keys) }
        let keysToRemove = keysToEvaluate.filter(shouldRemove)
        guard !keysToRemove.isEmpty else { return }
        lock.withLockUnchecked { state in
            for key in keysToRemove {
                removeValue(forKey: key, state: &state)
            }
        }
    }

    private func removeValue(forKey key: Key, state: inout State) {
        guard let node = state.storage[key] else { return }

        let prev = node.prev
        let next = node.next
        prev?.next = next
        next?.prev = prev

        if state.tail === node {
            state.tail = prev
        }
        if state.head === node {
            state.head = next
        }

        state.storage[key] = nil
        state.totalCost -= node.cost
    }

    func removeAll() {
        lock.withLockUnchecked { state in
            state.storage.removeAll()
            state.head = nil
            state.tail = nil
            state.totalCost = 0
        }
    }

    // MARK: - Linked List Helpers

    private func insertAtHead(_ node: Node, state: inout State) {
        node.prev = nil
        node.next = state.head
        state.head?.prev = node
        state.head = node
        if state.tail == nil {
            state.tail = node
        }
    }

    private func moveToHead(_ node: Node, state: inout State) {
        guard state.head !== node else { return }

        let prev = node.prev
        let next = node.next
        prev?.next = next
        next?.prev = prev

        if state.tail === node {
            state.tail = prev
        }

        node.prev = nil
        node.next = state.head
        state.head?.prev = node
        state.head = node
    }

    private func removeTail(state: inout State) {
        guard let tail = state.tail else { return }
        state.storage[tail.key] = nil
        state.totalCost -= tail.cost
        let prev = tail.prev
        prev?.next = nil
        state.tail = prev
        if state.tail == nil {
            state.head = nil
        }
        tail.prev = nil
        tail.next = nil
    }
}

// MARK: - Sendable Conformance

extension LRUCache: @unchecked Sendable where Key: Sendable, Value: Sendable {}
