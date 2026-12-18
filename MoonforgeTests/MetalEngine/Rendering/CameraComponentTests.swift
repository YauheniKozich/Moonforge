//
//  CameraComponentTests.swift
//  MoonforgeTests
//
//  Created on 20.03.26.
//

import Testing
import simd
@testable import Moonforge

@Suite
struct CameraComponentTests {
    // MARK: - Initial State

    @Test
    func testInitialState() {
        let camera = CameraComponent()
        let state = camera.getStateSnapshot()

        #expect(state.yaw == 0)
        #expect(state.pitch == 0)
        #expect(state.distance == MetalConfiguration.Geometry.cameraDistance)
        #expect(state.pan == .zero)
    }

    // MARK: - Orbit

    @Test
    func testOrbit() {
        let camera = CameraComponent()
        camera.orbit(deltaX: 10, deltaY: 5)

        let state = camera.getStateSnapshot()
        #expect(abs(state.yaw - 10 * MetalConfiguration.Camera.orbitSensitivity) <= 0.001)
        #expect(abs(state.pitch - -5 * MetalConfiguration.Camera.orbitSensitivity) <= 0.001)
    }

    @Test
    func testOrbitClampsPitch() {
        let camera = CameraComponent()
        let maxPitch = MetalConfiguration.Camera.maxPitch
        let largeDelta = (maxPitch * 2) / MetalConfiguration.Camera.orbitSensitivity

        camera.orbit(deltaX: 0, deltaY: largeDelta)

        let state = camera.getStateSnapshot()
        #expect(abs(state.pitch - -maxPitch) <= 0.001)
    }

    @Test
    func testOrbitClampsNegativePitch() {
        let camera = CameraComponent()
        let maxPitch = MetalConfiguration.Camera.maxPitch
        let largeDelta = -(maxPitch * 2) / MetalConfiguration.Camera.orbitSensitivity

        camera.orbit(deltaX: 0, deltaY: largeDelta)

        let state = camera.getStateSnapshot()
        #expect(abs(state.pitch - maxPitch) <= 0.001)
    }

    @Test
    func testMinimumHeightBlocksDownwardMovementWhilePermittingUpward() {
        let camera = CameraComponent()
        camera.setMinimumHeight(-0.85)

        // Upward movement (swiping up -> negative deltaY -> pitch increases) should be allowed up to maxPitch
        camera.orbit(deltaX: 0, deltaY: -100)
        let upwardPitch = camera.getStateSnapshot().pitch
        #expect(upwardPitch >= 0.5)

        // Downward movement (swiping down -> positive deltaY -> pitch decreases) must be clamped by minimumHeight
        camera.orbit(deltaX: 0, deltaY: 500)
        let downwardState = camera.getStateSnapshot()
        let eyeY = downwardState.pan.y * cos(downwardState.pitch) + downwardState.distance * sin(downwardState.pitch)
        #expect(eyeY >= -0.85 - 0.001)
    }

    // MARK: - Pan

    @Test
    func testPan() {
        let camera = CameraComponent()
        camera.pan(deltaX: 100, deltaY: 50)

        let state = camera.getStateSnapshot()
        #expect(abs(state.pan.x - 100 * MetalConfiguration.Camera.panSensitivity) <= 0.001)
        #expect(abs(state.pan.y - 50 * MetalConfiguration.Camera.panSensitivity) <= 0.001)
    }

    // MARK: - Zoom

    @Test
    func testPinchInBringsCameraCloser() {
        let camera = CameraComponent()
        let initialDistance = camera.getStateSnapshot().distance
        camera.applyPinch(scale: 0.9)

        let state = camera.getStateSnapshot()
        #expect(abs(state.distance - initialDistance * pow(0.9, MetalConfiguration.Camera.pinchSensitivity)) <= 0.001)
    }

    @Test
    func testPinchOutMovesCameraFarther() {
        let camera = CameraComponent()
        let initialDistance = camera.getStateSnapshot().distance
        camera.applyPinch(scale: 1.1)

        let state = camera.getStateSnapshot()
        #expect(abs(state.distance - initialDistance * pow(1.1, MetalConfiguration.Camera.pinchSensitivity)) <= 0.001)
    }

    @Test
    func testPinchClampsMinDistance() {
        let camera = CameraComponent()
        let minDistance = MetalConfiguration.Camera.minDistance
        camera.applyPinch(scale: 0.0001)

        let state = camera.getStateSnapshot()
        #expect(abs(state.distance - minDistance) <= 0.001)
    }

    @Test
    func testPinchClampsMaxDistance() {
        let camera = CameraComponent()
        let maxDistance = MetalConfiguration.Camera.maxDistance
        camera.applyPinch(scale: 1000)

        let state = camera.getStateSnapshot()
        #expect(abs(state.distance - maxDistance) <= 0.001)
    }

    // MARK: - Reset

    @Test
    func testReset() {
        let camera = CameraComponent()
        camera.orbit(deltaX: 10, deltaY: 5)
        camera.pan(deltaX: 100, deltaY: 50)
        camera.applyPinch(scale: 0.8)

        camera.reset()

        let state = camera.getStateSnapshot()
        #expect(state.yaw == 0)
        #expect(state.pitch == 0)
        #expect(state.distance == MetalConfiguration.Geometry.cameraDistance)
        #expect(state.pan == .zero)
    }

    // MARK: - View Matrix

    @Test
    func testComputeViewMatrix() {
        let camera = CameraComponent()
        camera.orbit(deltaX: 10, deltaY: 5)
        camera.pan(deltaX: 1, deltaY: 2)
        camera.applyPinch(scale: 0.5)

        let state = camera.getStateSnapshot()
        let viewMatrix = camera.computeViewMatrix(for: state)

        // View matrix should not be identity
        #expect(viewMatrix != .identity)
    }

    @Test
    func testComputeViewMatrixWithDefaultState() {
        let camera = CameraComponent()
        let state = camera.getStateSnapshot()
        let viewMatrix = camera.computeViewMatrix(for: state)

        // With default state, view matrix should only have translation in Z
        let expectedTranslation = float4x4.translation([0, 0, -MetalConfiguration.Geometry.cameraDistance])
        #expect(abs(viewMatrix.columns.3.x - expectedTranslation.columns.3.x) <= 0.001)
        #expect(abs(viewMatrix.columns.3.y - expectedTranslation.columns.3.y) <= 0.001)
        #expect(abs(viewMatrix.columns.3.z - expectedTranslation.columns.3.z) <= 0.001)
    }

    // MARK: - Thread Safety

    @Test
    func testConcurrentAccess() async {
        let camera = CameraComponent()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<1000 {
                group.addTask {
                    camera.orbit(deltaX: 0.1, deltaY: 0.1)
                    camera.pan(deltaX: 1, deltaY: 1)
                    camera.applyPinch(scale: 0.99)
                    _ = camera.getStateSnapshot()
                }
            }
        }

        // Should not crash - thread safety verified by finite state
        let state = camera.getStateSnapshot()
        #expect(state.distance.isFinite)
        #expect(state.yaw.isFinite)
        #expect(state.pitch.isFinite)
    }
}
