import Foundation
import os

// MARK: - Test Utilities

struct TimeoutError: Error, CustomStringConvertible, Sendable {
    let message: String
    var description: String { message }
}

func withTimeout<T: Sendable>(
    _ duration: Duration,
    message: String = "Operation timed out",
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await Task.sleep(for: duration)
            throw TimeoutError(message: "\(message) (after \(duration))")
        }

        group.addTask {
            try await operation()
        }

        guard let result = try await group.next() else {
            throw TimeoutError(message: "\(message) (after \(duration))")
        }
        group.cancelAll()
        return result
    }
}

// MARK: - TestClock Implementation

final class TestClock: Clock, Sendable {
    typealias Instant = ContinuousClock.Instant
    typealias Duration = Swift.Duration

    struct Waiter: Sendable {
        let id: Int
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    enum SlotState: Sendable {
        case pendingRegistration(deadline: Instant)
        case active(Waiter)
        case cancelled
    }

    struct RegistrationListener: Sendable {
        let id: Int
        let minId: Int
        let continuation: CheckedContinuation<Int, any Error>
    }

    struct State: Sendable {
        var now: Instant = .now
        var nextWaiterId: Int = 1
        var slots: [Int: SlotState] = [:]
        var nextListenerId: Int = 1
        var listeners: [Int: RegistrationListener] = [:]
        var delayCancellation: Bool = false
        var pendingCancellations: [CheckedContinuation<Void, any Error>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var now: Instant {
        lock.withLock { $0.now }
    }

    var minimumResolution: Duration {
        .nanoseconds(1)
    }

    var activeWaitersCount: Int {
        lock.withLock { s in
            s.slots.values.filter {
                if case .active = $0 { return true }
                return false
            }.count
        }
    }

    func isWaiterActive(id: Int) -> Bool {
        lock.withLock { s in
            if case .active = s.slots[id] { return true }
            return false
        }
    }

    private enum RegistrationOutcome {
        case resumeSuccess
        case resumeCancelled
        case registered([CheckedContinuation<Int, any Error>])
    }

    private func transitionSlotToActive(
        waiterId: Int,
        continuation: CheckedContinuation<Void, any Error>
    ) -> RegistrationOutcome {
        lock.withLock { s in
            guard let slot = s.slots[waiterId] else {
                return .resumeCancelled
            }

            switch slot {
            case .cancelled:
                s.slots.removeValue(forKey: waiterId)
                return .resumeCancelled

            case .pendingRegistration(let deadline):
                if Task.isCancelled || s.now >= deadline {
                    s.slots.removeValue(forKey: waiterId)
                    return Task.isCancelled ? .resumeCancelled : .resumeSuccess
                }

                let waiter = Waiter(id: waiterId, deadline: deadline, continuation: continuation)
                s.slots[waiterId] = .active(waiter)

                var remaining: [Int: RegistrationListener] = [:]
                var toNotify: [CheckedContinuation<Int, any Error>] = []
                for (lid, item) in s.listeners {
                    if waiterId >= item.minId {
                        toNotify.append(item.continuation)
                    } else {
                        remaining[lid] = item
                    }
                }
                s.listeners = remaining
                return .registered(toNotify)

            case .active:
                return .registered([])
            }
        }
    }

    private func cancelPendingOrActiveSlot(waiterId: Int) -> CheckedContinuation<Void, any Error>? {
        lock.withLock { s in
            guard let slot = s.slots[waiterId] else { return nil }
            switch slot {
            case .pendingRegistration:
                s.slots[waiterId] = .cancelled
                return nil

            case .active(let waiter):
                s.slots.removeValue(forKey: waiterId)
                if s.delayCancellation {
                    s.pendingCancellations.append(waiter.continuation)
                    return nil
                }
                return waiter.continuation

            case .cancelled:
                return nil
            }
        }
    }

    deinit {
        cancelAllWaiters()
    }

    func setDelayCancellation(_ delay: Bool) {
        lock.withLock { $0.delayCancellation = delay }
    }

    func resumePendingCancellations() {
        let continuations = lock.withLock { s -> [CheckedContinuation<Void, any Error>] in
            let conts = s.pendingCancellations
            s.pendingCancellations.removeAll()
            return conts
        }
        for cont in continuations {
            cont.resume(throwing: CancellationError())
        }
    }

    func cancelAllWaiters() {
        let continuations = lock.withLock { s -> [CheckedContinuation<Void, any Error>] in
            var toCancel = s.pendingCancellations
            s.pendingCancellations.removeAll()
            for (id, slot) in s.slots {
                if case .active(let waiter) = slot {
                    toCancel.append(waiter.continuation)
                }
                s.slots[id] = .cancelled
            }
            return toCancel
        }
        for cont in continuations {
            cont.resume(throwing: CancellationError())
        }
    }

    func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        try Task.checkCancellation()

        let waiterId = lock.withLock { s -> Int in
            let id = s.nextWaiterId
            s.nextWaiterId += 1
            s.slots[id] = .pendingRegistration(deadline: deadline)
            return id
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                switch transitionSlotToActive(waiterId: waiterId, continuation: continuation) {
                case .resumeSuccess:
                    continuation.resume()

                case .resumeCancelled:
                    continuation.resume(throwing: CancellationError())

                case .registered(let listeners):
                    for listener in listeners {
                        listener.resume(returning: waiterId)
                    }
                }
            }
        } onCancel: {
            cancelPendingOrActiveSlot(waiterId: waiterId)?.resume(throwing: CancellationError())
        }
    }

    @discardableResult
    func advance(by duration: Duration) -> [Int] {
        let (resumedWaiters, resumedIds) = lock.withLock { s -> ([Waiter], [Int]) in
            s.now = s.now.advanced(by: duration)
            var expired: [Waiter] = []
            var expiredIds: [Int] = []
            for (id, slot) in s.slots {
                if case .active(let waiter) = slot, waiter.deadline <= s.now {
                    expired.append(waiter)
                    expiredIds.append(id)
                    s.slots.removeValue(forKey: id)
                }
            }
            let sorted = zip(expired, expiredIds).sorted { $0.1 < $1.1 }
            return (sorted.map(\.0), sorted.map(\.1))
        }

        for waiter in resumedWaiters {
            waiter.continuation.resume()
        }
        return resumedIds
    }

    func waitForSleepRegistration(after minId: Int = 1, timeout: Duration = .seconds(2)) async throws -> Int {
        try await withTimeout(timeout, message: "Timed out waiting for sleep registration >= \(minId)") {
            try Task.checkCancellation()

            let (immediateId, listenerId) = self.lock.withLock { s -> (Int?, Int) in
                for (id, slot) in s.slots {
                    if id >= minId, case .active = slot {
                        return (id, 0)
                    }
                }
                let lid = s.nextListenerId
                s.nextListenerId += 1
                return (nil, lid)
            }

            if let immediateId {
                return immediateId
            }

            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
                    let immediateResult: Result<Int, any Error>? = self.lock.withLock { s in
                        if Task.isCancelled {
                            return .failure(CancellationError())
                        }
                        for (id, slot) in s.slots {
                            if id >= minId, case .active = slot {
                                return .success(id)
                            }
                        }
                        s.listeners[listenerId] = RegistrationListener(id: listenerId, minId: minId, continuation: continuation)
                        return nil
                    }

                    if let immediateResult {
                        continuation.resume(with: immediateResult)
                    }
                }
            } onCancel: {
                let contToResume = self.lock.withLock { s in
                    s.listeners.removeValue(forKey: listenerId)?.continuation
                }
                contToResume?.resume(throwing: CancellationError())
            }
        }
    }
}
