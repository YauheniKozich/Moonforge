//
//  RotationStateManagerTests.swift
//  MoonforgeTests
//
//  Created on 20.03.26.
//

import Testing
import simd
@testable import Moonforge

@Suite
struct RotationStateManagerTests {
    @Test
    func testInitialStateIsCentered() {
        let rotationManager = RotationStateManager()
        let snapshot = rotationManager.getSnapshot()

        #expect(abs(snapshot.x) <= 0.001)
        #expect(abs(snapshot.y) <= 0.001)
        #expect(abs(snapshot.z) <= 0.001)
        #expect(!rotationManager.isMoving)
    }

    @Test
    func testApplyInputRotatesObjectAroundXYAxes() {
        let rotationManager = RotationStateManager()
        rotationManager.applyInput(x: 0.1, y: 0.2)

        let snapshot = rotationManager.getSnapshot()

        #expect(abs(snapshot.x - 0.1) <= 0.001)
        #expect(abs(snapshot.y - 0.2) <= 0.001)
        #expect(abs(snapshot.z) <= 0.001)
        #expect(rotationManager.isMoving)
    }

    @Test
    func testUpdateDoesNotAddAutoRotationOrInertia() {
        let rotationManager = RotationStateManager()
        rotationManager.applyInput(x: 0.25, y: -0.5)
        let snapshotBeforeUpdate = rotationManager.getSnapshot()

        rotationManager.update(deltaTime: 0.5)

        let snapshotAfterUpdate = rotationManager.getSnapshot()

        #expect(abs(snapshotAfterUpdate.x - snapshotBeforeUpdate.x) <= 0.001)
        #expect(abs(snapshotAfterUpdate.y - snapshotBeforeUpdate.y) <= 0.001)
        #expect(abs(snapshotAfterUpdate.z - snapshotBeforeUpdate.z) <= 0.001)
    }

    @Test
    func testResetReturnsObjectToCenteredOrientation() {
        let rotationManager = RotationStateManager()
        rotationManager.applyInput(x: 0.3, y: 0.4)
        rotationManager.reset()

        let snapshot = rotationManager.getSnapshot()

        #expect(abs(snapshot.x) <= 0.001)
        #expect(abs(snapshot.y) <= 0.001)
        #expect(abs(snapshot.z) <= 0.001)
        #expect(!rotationManager.isMoving)
    }

    @Test
    func testConcurrentAccessRemainsSafe() async {
        let rotationManager = RotationStateManager()

        await withTaskGroup(of: Void.self) { group in
            for iteration in 0..<1000 {
                group.addTask {
                    rotationManager.applyInput(x: Float(iteration) * 0.0001, y: 0.01)
                    rotationManager.update(deltaTime: 0.016)
                    _ = rotationManager.getSnapshot()
                    _ = rotationManager.isMoving
                }
            }
        }

        let snapshot = rotationManager.getSnapshot()
        #expect(snapshot.x.isFinite)
        #expect(snapshot.y.isFinite)
        #expect(snapshot.z.isFinite)
    }
}
