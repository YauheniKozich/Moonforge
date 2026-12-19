//
//  RenderTimingComponentTests.swift
//  MoonforgeTests
//
//  Created on 20.03.26.
//

import Foundation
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
        _ = timing.updateFrame(at: 0)
        #expect(timing.updateFrame(at: 0.016).deltaTime == 0.016)
    }

    @Test
    func testDeltaTimeCapsAtMax() {
        let timing = RenderTimingComponent()
        _ = timing.updateFrame(at: 0)
        #expect(timing.updateFrame(at: 0.5).deltaTime == MetalConfiguration.Performance.targetFrameTime * 2)
    }

    // MARK: - FPS

    @Test
    func testFPSUpdates() {
        let timing = RenderTimingComponent()
        #expect(timing.currentFPS == 0)
        for frame in 0...60 {
            _ = timing.updateFrame(at: Double(frame) / 60)
        }
        #expect(timing.currentFPS == 60)
    }

    @Test
    func testUpdateFrameEmitsFPSOnlyWhenIntervalElapses() {
        let timing = RenderTimingComponent()
        #expect(timing.updateFrame(at: 0).updatedFPS == nil)
        #expect(timing.updateFrame(at: 0.999).updatedFPS == nil)
        #expect(timing.updateFrame(at: 1).updatedFPS == 2)
        #expect(timing.updateFrame(at: 1.001).updatedFPS == nil)
        #expect(timing.currentFPS == 2)
    }

    @Test
    func testCustomFPSUpdateIntervalEmitsMultipleUpdates() {
        let timing = RenderTimingComponent(fpsUpdateInterval: 0.25)
        _ = timing.updateFrame(at: 0)
        #expect(timing.updateFrame(at: 0.125).updatedFPS == nil)
        #expect(timing.updateFrame(at: 0.25).updatedFPS == 8)
        #expect(timing.updateFrame(at: 0.5).updatedFPS == 4)
        #expect(timing.currentFPS == 4)
    }

    // MARK: - Reset

    @Test
    func testReset() {
        let timing = RenderTimingComponent()
        _ = timing.updateFrame(at: 0)
        _ = timing.updateFrame(at: 1)
        #expect(timing.currentFPS == 1)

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
