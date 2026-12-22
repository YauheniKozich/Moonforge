//
//  SceneDebugServiceTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 16.10.26.
//

import Metal
import os
import Testing
@testable import Moonforge

// MARK: - SceneDebugService Tests

@Suite
@MainActor
struct SceneDebugServiceTests {
    private let provider: TestDebugInfoProvider
    private let service: TestSceneService
    private let sut: SceneDebugService

    init() {
        let provider = TestDebugInfoProvider()
        let service = TestSceneService()
        self.provider = provider
        self.service = service
        self.sut = SceneDebugService(debugInfoProvider: provider, sceneService: service)
    }

    // MARK: - Helpers

    /// Выполняет детерминированное ожидание stopPollingAndWait с ограничением по времени.
    /// В случае зависания polling-задачи фиксирует таймаут и возвращает управление,
    /// предотвращая бесконечный hang тестового раннера.
    private func stopPollingAndWait(
        _ service: SceneDebugService,
        clock: TestClock? = nil,
        timeout: Duration = .seconds(1)
    ) async {
        let waitTask = Task { @MainActor in
            await service.stopPollingAndWait()
        }
        let timeoutTask = Task {
            try await Task.sleep(for: timeout)
            waitTask.cancel()
            clock?.cancelAllWaiters()
            Issue.record("stopPollingAndWait timed out after \(timeout)")
        }
        _ = await waitTask.result
        timeoutTask.cancel()
    }

    @Test
    func testInitialStateDoesNotStartPolling() {
        #expect(!sut.isPolling)
        #expect(provider.queryCount == 0)
        #expect(sut.debugInfo == nil)
        #expect(sut.availableGeometries.isEmpty)
        #expect(sut.selectedGeometry == "")
    }

    @Test
    func testStartPollingUpdatesImmediatelyAndSetsPollingTrue() {
        defer { sut.stopPolling() }
        sut.startPolling()

        #expect(sut.isPolling)
        #expect(provider.queryCount == 1)
        #expect(sut.debugInfo?.sessionId == "test-session")
        #expect(sut.availableGeometries == ["cube", "model"])
        #expect(sut.selectedGeometry == "cube")
        #expect(sut.modelTextureEnabled)
    }

    @Test
    func testStartPollingIsIdempotent() {
        defer { sut.stopPolling() }
        sut.startPolling()
        #expect(sut.isPolling)
        #expect(provider.queryCount == 1)

        sut.startPolling()
        #expect(sut.isPolling)
        #expect(provider.queryCount == 1)
    }

    @Test
    func testStopPollingCancelsTaskAndSetsPollingFalse() {
        defer { sut.stopPolling() }
        sut.startPolling()
        #expect(sut.isPolling)

        sut.stopPolling()
        #expect(!sut.isPolling)

        sut.stopPolling()
        #expect(!sut.isPolling)
    }

    @Test
    func testRepeatedStartStopCycles() {
        defer { sut.stopPolling() }
        for _ in 0..<5 {
            sut.startPolling()
            #expect(sut.isPolling)
            sut.stopPolling()
            #expect(!sut.isPolling)
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSceneViewModelDebugPollingLifecycle() throws {
        let viewModel = try makeSceneViewModelForTests()
        defer { viewModel.stopDebugPolling() }
        #expect(!viewModel.isDebugPolling)

        viewModel.startDebugPolling()
        #expect(viewModel.isDebugPolling)

        viewModel.stopDebugPolling()
        #expect(!viewModel.isDebugPolling)
    }

    // MARK: - Deterministic Async Polling Tests

    @Test
    func testSinglePollingTickPerformsExactlyOneUpdate() async throws {
        let clock = TestClock()
        let customSut = SceneDebugService(
            debugInfoProvider: provider,
            sceneService: service,
            clock: clock
        )
        defer { customSut.stopPolling() }

        customSut.startPolling()
        #expect(provider.queryCount == 1) // Немедленное обновление при старте

        // Явное ожидание регистрации sleep
        let waiterId = try await clock.waitForSleepRegistration()
        #expect(waiterId == 1)

        // Продвигаем время ровно на один интервал
        let resumed = clock.advance(by: .milliseconds(500))
        #expect(resumed == [1])

        // Явное детерминированное ожидание выполнения тика обновления
        try await provider.waitForQueryCount(2)
        #expect(provider.queryCount == 2)

        // Задача перешла к следующему сну (waiter ID 2)
        let nextWaiterId = try await clock.waitForSleepRegistration(after: 2)
        #expect(nextWaiterId == 2)
        #expect(provider.queryCount == 2)

        await stopPollingAndWait(customSut, clock: clock)
    }

    @Test
    func testAfterStopPollingCancelledLoopDoesNotQueryProvider() async throws {
        let clock = TestClock()
        let customSut = SceneDebugService(
            debugInfoProvider: provider,
            sceneService: service,
            clock: clock
        )
        defer { customSut.stopPolling() }

        customSut.startPolling()
        let waiterId = try await clock.waitForSleepRegistration()
        #expect(waiterId == 1)
        #expect(provider.queryCount == 1)

        // Гарантированно останавливаем и дожидаемся полного завершения фонового цикла
        await stopPollingAndWait(customSut, clock: clock)
        #expect(!customSut.isPolling)
        #expect(!clock.isWaiterActive(id: waiterId))

        // Продвигаем время на 10 секунд вперед
        let resumed = clock.advance(by: .seconds(10))
        #expect(resumed.isEmpty) // Ни один waiter не был пробужден

        // Старый цикл полностью завершен и больше не обращается к provider
        #expect(provider.queryCount == 1)
        #expect(clock.activeWaitersCount == 0)
    }

    @Test
    func testAfterStopAndRestartWakingOldTaskDoesNotUpdateData() async throws {
        let clock = TestClock()
        let customSut = SceneDebugService(
            debugInfoProvider: provider,
            sceneService: service,
            clock: clock
        )
        defer { customSut.stopPolling() }

        // 1. Запуск первой задачи
        customSut.startPolling()
        let waiter1 = try await clock.waitForSleepRegistration()
        #expect(waiter1 == 1)
        #expect(provider.queryCount == 1)

        // 2. Остановка первой задачи и гарантированное ожидание её завершения
        await stopPollingAndWait(customSut, clock: clock)
        #expect(!customSut.isPolling)
        #expect(!clock.isWaiterActive(id: 1))

        // 3. Немедленный старт новой задачи
        customSut.startPolling()
        #expect(customSut.isPolling)
        #expect(provider.queryCount == 2) // Немедленное обновление новой задачи

        // 4. Ожидание регистрации сна второй задачи (waiter ID 2)
        let waiter2 = try await clock.waitForSleepRegistration(after: 2)
        #expect(waiter2 == 2)
        #expect(clock.isWaiterActive(id: 2))

        // 5. Продвигаем время на один интервал
        let resumed = clock.advance(by: .milliseconds(500))
        // Пробуждена ровно вторая задача
        #expect(resumed == [2])

        // 6. Ожидание фактического выполнения тика второй задачи
        try await provider.waitForQueryCount(3)
        #expect(provider.queryCount == 3)

        // 7. Вторая задача заснула на 3-й waiter
        let waiter3 = try await clock.waitForSleepRegistration(after: 3)
        #expect(waiter3 == 3)
        #expect(provider.queryCount == 3)

        await stopPollingAndWait(customSut, clock: clock)
    }

    @Test
    func testDuplicateStartPollingDoesNotCreateSecondActiveLoop() async throws {
        let clock = TestClock()
        let customSut = SceneDebugService(
            debugInfoProvider: provider,
            sceneService: service,
            clock: clock
        )
        defer { customSut.stopPolling() }

        customSut.startPolling()
        customSut.startPolling() // Повторный вызов не должен создавать вторую задачу
        #expect(provider.queryCount == 1)

        let waiterId = try await clock.waitForSleepRegistration()
        #expect(waiterId == 1)
        #expect(clock.activeWaitersCount == 1)

        // Продвигаем время на один интервал
        let resumed = clock.advance(by: .milliseconds(500))
        #expect(resumed == [1])

        try await provider.waitForQueryCount(2)
        #expect(provider.queryCount == 2)

        let nextWaiter = try await clock.waitForSleepRegistration(after: 2)
        #expect(nextWaiter == 2)
        #expect(clock.activeWaitersCount == 1)

        await stopPollingAndWait(customSut, clock: clock)
    }

    @Test
    func testCancellationAfterSuccessfulSleepExitsViaPostAwaitGuard() async throws {
        let clock = TestClock()
        let customSut = SceneDebugService(
            debugInfoProvider: provider,
            sceneService: service,
            clock: clock
        )
        defer { customSut.stopPolling() }

        // 1. Старт polling
        customSut.startPolling()
        #expect(provider.queryCount == 1)

        // 2. Ожидание регистрации сна
        let waiterId = try await clock.waitForSleepRegistration()
        #expect(waiterId == 1)

        // 3. clock.advance завершает sleep УСПЕШНО без ошибки CancellationError
        let resumed = clock.advance(by: .milliseconds(500))
        #expect(resumed == [1])

        // 4. Отменяем задачу и гарантированно дожидаемся её завершения с таймаутом.
        // sleep уже успешно завершен advance'ом, но Task.isCancelled выставлен в true до продолжения цикла.
        customSut.stopPolling()
        await stopPollingAndWait(customSut, clock: clock)
        #expect(!customSut.isPolling)

        // 5. Продвигаем время на 10 секунд вперёд на случай несанкционированного продолжения
        let laterResumed = clock.advance(by: .seconds(10))
        #expect(laterResumed.isEmpty)

        // 6. Проверяем, что provider НЕ вызывался повторно:
        // пост-await guard (guard let self, !Task.isCancelled else { break })
        // обязан прервать цикл БЕЗ вызова updateDebugInfo()
        #expect(provider.queryCount == 1)
        #expect(clock.activeWaitersCount == 0)
    }

    @Test
    func testStopPollingFollowedByStartPollingDoesNotCancelNewTask() async throws {
        let clock = TestClock()
        let customSut = SceneDebugService(
            debugInfoProvider: provider,
            sceneService: service,
            clock: clock
        )
        defer { customSut.stopPolling() }

        // 1. Старт задачи 1
        customSut.startPolling()
        let waiter1 = try await clock.waitForSleepRegistration()
        #expect(waiter1 == 1)

        // 2. Вызываем stopPollingAndWait для старой задачи, затем стартуем новую задачу
        await stopPollingAndWait(customSut, clock: clock)
        #expect(!customSut.isPolling)

        customSut.startPolling()
        #expect(customSut.isPolling)
        #expect(provider.queryCount == 2)

        // 3. Ждём регистрацию сна второй задачи (waiter 2)
        let waiter2 = try await clock.waitForSleepRegistration(after: 2)
        #expect(waiter2 == 2)
        #expect(clock.isWaiterActive(id: 2))
        #expect(!clock.isWaiterActive(id: 1))

        await stopPollingAndWait(customSut, clock: clock)
        #expect(!customSut.isPolling)
    }

    @Test
    func testInterleavedStopPollingAndWaitPreservesNewTaskIdentity() async throws {
        let clock = TestClock()
        let customSut = SceneDebugService(
            debugInfoProvider: provider,
            sceneService: service,
            clock: clock
        )
        defer { customSut.stopPolling() }

        // 1. Старт задачи 1
        customSut.startPolling()
        let waiter1 = try await clock.waitForSleepRegistration()
        #expect(waiter1 == 1)
        #expect(provider.queryCount == 1)

        // 2. Включаем задержку отмены в TestClock, чтобы задача 1 оставалась на паузе в sleep
        clock.setDelayCancellation(true)

        // 3. Запускаем stopPollingAndWait для задачи 1 в отдельном таске.
        // Он вызывает stopPolling(), отменяет задачу 1 и приостанавливается на await task1.result.
        let joinOldTask = Task { @MainActor in
            await customSut.stopPollingAndWait()
        }

        // Даём joinOldTask запуститься на MainActor и войти в stopPollingAndWait
        await Task.yield()

        // 4. Пока старый stopPollingAndWait приостановлен в ожидании завершения задачи 1,
        // запускаем НОВУЮ задачу 2
        customSut.startPolling()
        #expect(customSut.isPolling)
        #expect(provider.queryCount == 2)

        // 5. Ожидаем регистрации сна новой задачи (waiter ID 2)
        let waiter2 = try await clock.waitForSleepRegistration(after: 2)
        #expect(waiter2 == 2)
        #expect(clock.isWaiterActive(id: 2))

        // 6. Отключаем задержку отмены и возобновляем отложенную отмену задачи 1.
        // Задача 1 завершается с CancellationError.
        clock.setDelayCancellation(false)
        clock.resumePendingCancellations()

        // 7. Старый stopPollingAndWait просыпается, видит что lastRunningTask != task1 (уже task 2),
        // и НЕ затирает lastRunningTask в nil!
        _ = await joinOldTask.result

        // 8. Проверяем, что задача 2 НЕ была отменена или затёрта:
        #expect(customSut.isPolling)
        #expect(clock.isWaiterActive(id: 2))

        // Продвигаем время — задача 2 продолжает нормальную работу и обновляет debug info
        let resumed = clock.advance(by: .milliseconds(500))
        #expect(resumed == [2])
        try await provider.waitForQueryCount(3)
        #expect(provider.queryCount == 3)

        // 9. Корректно завершаем задачу 2
        await stopPollingAndWait(customSut, clock: clock)
        #expect(!customSut.isPolling)
    }

    // MARK: - TestClock Concurrency & Cancellation Tests

    @Test
    func testTestClockCancellationBeforeRegistration() async throws {
        let clock = TestClock()
        let task = Task {
            try await clock.sleep(until: clock.now.advanced(by: .seconds(1)))
        }
        task.cancel()

        do {
            try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Корректно
        }
        #expect(clock.activeWaitersCount == 0)
    }

    @Test
    func testTestClockCancellationAfterRegistration() async throws {
        let clock = TestClock()
        let task = Task {
            try await clock.sleep(until: clock.now.advanced(by: .seconds(1)))
        }

        let waiterId = try await clock.waitForSleepRegistration()
        #expect(waiterId == 1)
        #expect(clock.isWaiterActive(id: 1))

        task.cancel()

        do {
            try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Корректно
        }
        #expect(!clock.isWaiterActive(id: 1))
        #expect(clock.activeWaitersCount == 0)
    }

    @Test
    func testTestClockConcurrentCancellationRaceAndNoDoubleResume() async throws {
        let clock = TestClock()

        // 50 итераций реальной конкурентной гонки между advance и cancel
        for _ in 0..<50 {
            let task = Task {
                try await clock.sleep(until: clock.now.advanced(by: .milliseconds(20)))
            }

            _ = try await clock.waitForSleepRegistration(after: 1)

            // Параллельно продвигаем время и отменяем задачу
            let advanceTask = Task {
                clock.advance(by: .milliseconds(20))
            }
            let cancelTask = Task {
                task.cancel()
            }

            _ = await advanceTask.result
            _ = await cancelTask.result

            do {
                try await task.value
                // Задача успела проснуться до отмены
            } catch is CancellationError {
                // Задача была отменена
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }

        #expect(clock.activeWaitersCount == 0)
    }

    @Test
    func testWaitForSleepRegistrationTimesOutWithoutHanging() async throws {
        let clock = TestClock()
        let start = ContinuousClock.now

        do {
            _ = try await clock.waitForSleepRegistration(after: 1, timeout: .milliseconds(50))
            Issue.record("Expected TimeoutError")
        } catch is TimeoutError {
            // Корректно: timeout сработал детерминированно, child task отменен без зависания
            let elapsed = ContinuousClock.now - start
            #expect(elapsed < .seconds(1))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

// MARK: - TestDebugInfoProvider Implementation

@MainActor
private final class TestDebugInfoProvider: RenderDebugInfoProvider {
    private(set) var queryCount = 0
    private var queryContinuations: [(target: Int, continuation: CheckedContinuation<Void, any Error>)] = []

    var sampleInfo = RenderDebugInfo(
        sessionId: "test-session",
        geometryName: "cube",
        pipelineCacheCount: 1,
        snapshotReady: true,
        textureReady: true,
        modelStatus: .ok,
        modelTextureEnabled: true,
        cameraDistance: 2.5,
        submeshCount: 1,
        texturedSubmeshCount: 1
    )

    var debugInfo: RenderDebugInfo {
        queryCount += 1
        let currentCount = queryCount
        var remaining: [(target: Int, continuation: CheckedContinuation<Void, any Error>)] = []
        for waiter in queryContinuations {
            if currentCount >= waiter.target {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        queryContinuations = remaining
        return sampleInfo
    }

    func waitForQueryCount(_ target: Int, timeout: Duration = .seconds(2)) async throws {
        if queryCount >= target { return }

        try await withTimeout(timeout, message: "Timed out waiting for queryCount >= \(target)") {
            try await self.waitUntilQueryCount(target)
        }
    }

    private func waitUntilQueryCount(_ target: Int) async throws {
        if queryCount >= target { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if self.queryCount >= target {
                    continuation.resume()
                } else {
                    self.queryContinuations.append((target: target, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiters(for: target)
            }
        }
    }

    private func cancelWaiters(for target: Int) {
        var remaining: [(target: Int, continuation: CheckedContinuation<Void, any Error>)] = []
        for waiter in queryContinuations {
            if waiter.target == target {
                waiter.continuation.resume(throwing: CancellationError())
            } else {
                remaining.append(waiter)
            }
        }
        queryContinuations = remaining
    }
}

@MainActor
private final class TestSceneService: SceneServiceProtocol {
    var availableGeometries = ["cube", "model"]
    var currentGeometry = "cube"
    var isTextureEnabled = true

    func switchGeometry(to name: String) async throws {
        currentGeometry = name
    }

    func toggleModelTexture() async {
        isTextureEnabled.toggle()
    }

    func getAvailableGeometries() -> [String] {
        availableGeometries
    }

    func getCurrentGeometry() -> String {
        currentGeometry
    }

    func isModelTextureEnabled() -> Bool {
        isTextureEnabled
    }

    func updateMoon(azimuth: Float, elevation: Float) {}
}
