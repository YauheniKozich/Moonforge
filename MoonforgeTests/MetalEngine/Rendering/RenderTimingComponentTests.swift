//
//  RenderTimingComponentTests.swift
//  MoonforgeTests
//
//  Created on 20.03.26.
//

import Foundation
import QuartzCore
import Testing
@testable import Moonforge

@Suite
struct RenderTimingComponentTests {
    // MARK: - Initial State

    @Test
    func testInitialDeltaIsTargetFrameTime() {
        let timing = RenderTimingComponent()
        let deltaTime = timing.update()

        #expect(abs(deltaTime - MetalConfiguration.Performance.targetFrameTime) <= 0.001)
    }

    // MARK: - Delta Time

    @Test
    func testDeltaTimeUpdates() {
        let timing = RenderTimingComponent()
        _ = timing.update() // First call initializes

        Thread.sleep(forTimeInterval: 0.016) // ~60 FPS

        let deltaTime = timing.update()

        #expect(deltaTime >= 0.015)
        #expect(deltaTime <= 0.025)
    }

    @Test
    func testDeltaTimeCapsAtMax() {
        let timing = RenderTimingComponent()
        _ = timing.update() // First call initializes

        Thread.sleep(forTimeInterval: 0.5) // Long delay

        let deltaTime = timing.update()

        // Should be capped at 2x target frame time
        let maxDelta = MetalConfiguration.Performance.targetFrameTime * 2
        #expect(deltaTime <= maxDelta + 0.001)
    }

    // MARK: - FPS

    @Test
    func testFPSUpdates() {
        let timing = RenderTimingComponent()
        // Initial FPS should be 0
        #expect(timing.currentFPS == 0)

        // Update multiple times over 1 second with realistic frame timing
        let startTime = CACurrentMediaTime()
        while CACurrentMediaTime() - startTime < 1.1 {
            _ = timing.update()
            Thread.sleep(forTimeInterval: 0.01)
        }

        // FPS should now be updated
        let fps = timing.currentFPS
        #expect(fps > 0)
        #expect(fps <= 300) // Reasonable upper bound
    }

    @Test
    func testUpdateFrameEmitsFPSOnlyWhenIntervalElapses() {
        let timing = RenderTimingComponent()
        let initial = timing.updateFrame()
        #expect(initial.updatedFPS == nil)

        let immediate = timing.updateFrame()
        #expect(immediate.updatedFPS == nil)

        var emittedFPS: [Double] = []
        let startTime = CACurrentMediaTime()
        while CACurrentMediaTime() - startTime < 1.1 {
            let result = timing.updateFrame()
            if let fps = result.updatedFPS {
                emittedFPS.append(fps)
            }
            Thread.sleep(forTimeInterval: 0.01)
        }

        #expect(emittedFPS.count == 1)
        #expect(abs((emittedFPS.first ?? 0) - timing.currentFPS) <= 0.0001)
    }

    @Test
    func testCustomFPSUpdateIntervalEmitsMultipleRealTimeUpdates() {
        let timing = RenderTimingComponent(
            targetFrameTime: MetalConfiguration.Performance.targetFrameTime,
            fpsUpdateInterval: 0.25
        )
        _ = timing.updateFrame()

        var emittedFPS: [Double] = []
        let startTime = CACurrentMediaTime()
        while CACurrentMediaTime() - startTime < 0.6 {
            let result = timing.updateFrame()
            if let fps = result.updatedFPS {
                emittedFPS.append(fps)
            }
            Thread.sleep(forTimeInterval: 0.008)
        }

        #expect(emittedFPS.count >= 2)
        #expect(timing.currentFPS > 0)
    }

    // MARK: - Reset

    @Test
    func testReset() {
        let timing = RenderTimingComponent()
        _ = timing.update()
        Thread.sleep(forTimeInterval: 0.1)
        _ = timing.update()

        timing.reset()

        #expect(timing.deltaTime == 0)
        #expect(timing.currentFPS == 0)
    }

    @Test
    func testResetThenUpdate() {
        let timing = RenderTimingComponent()
        _ = timing.update()
        timing.reset()

        let deltaTime = timing.update()

        // After reset, first update should return target frame time
        #expect(abs(deltaTime - MetalConfiguration.Performance.targetFrameTime) <= 0.001)
    }

    // MARK: - Thread Safety

    @Test
    func testConcurrentAccess() async {
        let timing = RenderTimingComponent()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<1000 {
                group.addTask {
                    _ = timing.update()
                    _ = timing.deltaTime
                    _ = timing.currentFPS
                }
            }
        }

        // Should not crash - thread safety verified
        #expect(timing.deltaTime >= 0)
    }
}
