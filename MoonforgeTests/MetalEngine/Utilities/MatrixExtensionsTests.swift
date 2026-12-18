//
//  MatrixExtensionsTests.swift
//  MoonforgeTests
//
//  Created on 20.03.26.
//

import Testing
import simd
@testable import Moonforge

@Suite
struct MatrixExtensionsTests {
    // MARK: - Identity

    @Test
    func testIdentity() {
        let identity = float4x4.identity

        // Diagonal should be 1
        #expect(abs(identity.columns.0.x - 1) <= 0.001)
        #expect(abs(identity.columns.1.y - 1) <= 0.001)
        #expect(abs(identity.columns.2.z - 1) <= 0.001)
        #expect(abs(identity.columns.3.w - 1) <= 0.001)

        // Off-diagonal should be 0
        #expect(abs(identity.columns.0.y) <= 0.001)
        #expect(abs(identity.columns.0.z) <= 0.001)
        #expect(abs(identity.columns.0.w) <= 0.001)
        #expect(abs(identity.columns.1.x) <= 0.001)
    }

    // MARK: - Rotation X

    @Test
    func testRotationX() {
        let angle: Float = .pi / 2
        let rotation = float4x4.rotationX(angle)

        // X-axis should be unchanged
        #expect(abs(rotation.columns.0.x - 1) <= 0.001)
        #expect(abs(rotation.columns.0.y) <= 0.001)
        #expect(abs(rotation.columns.0.z) <= 0.001)

        // Y and Z should be rotated
        #expect(abs(rotation.columns.1.y - cos(angle)) <= 0.001)
        #expect(abs(rotation.columns.1.z - sin(angle)) <= 0.001)
        #expect(abs(rotation.columns.2.y - -sin(angle)) <= 0.001)
        #expect(abs(rotation.columns.2.z - cos(angle)) <= 0.001)
    }

    @Test
    func testRotationXZeroAngle() {
        let rotation = float4x4.rotationX(0)
        #expect(rotation == .identity)
    }

    // MARK: - Rotation Y

    @Test
    func testRotationY() {
        let angle: Float = .pi / 2
        let rotation = float4x4.rotationY(angle)

        // Y-axis should be unchanged
        #expect(abs(rotation.columns.1.x) <= 0.001)
        #expect(abs(rotation.columns.1.y - 1) <= 0.001)
        #expect(abs(rotation.columns.1.z) <= 0.001)

        // X and Z should be rotated
        #expect(abs(rotation.columns.0.x - cos(angle)) <= 0.001)
        #expect(abs(rotation.columns.0.z - -sin(angle)) <= 0.001)
        #expect(abs(rotation.columns.2.x - sin(angle)) <= 0.001)
        #expect(abs(rotation.columns.2.z - cos(angle)) <= 0.001)
    }

    @Test
    func testRotationYZeroAngle() {
        let rotation = float4x4.rotationY(0)
        #expect(rotation == .identity)
    }

    // MARK: - Rotation Z

    @Test
    func testRotationZ() {
        let angle: Float = .pi / 2
        let rotation = float4x4.rotationZ(angle)

        // Z-axis should be unchanged
        #expect(abs(rotation.columns.2.x) <= 0.001)
        #expect(abs(rotation.columns.2.y) <= 0.001)
        #expect(abs(rotation.columns.2.z - 1) <= 0.001)

        // X and Y should be rotated
        #expect(abs(rotation.columns.0.x - cos(angle)) <= 0.001)
        #expect(abs(rotation.columns.0.y - sin(angle)) <= 0.001)
        #expect(abs(rotation.columns.1.x - -sin(angle)) <= 0.001)
        #expect(abs(rotation.columns.1.y - cos(angle)) <= 0.001)
    }

    @Test
    func testRotationZZeroAngle() {
        let rotation = float4x4.rotationZ(0)
        #expect(rotation == .identity)
    }

    // MARK: - Translation

    @Test
    func testTranslation() {
        let translation = float4x4.translation([1, 2, 3])

        #expect(abs(translation.columns.3.x - 1) <= 0.001)
        #expect(abs(translation.columns.3.y - 2) <= 0.001)
        #expect(abs(translation.columns.3.z - 3) <= 0.001)
        #expect(abs(translation.columns.3.w - 1) <= 0.001)

        // Diagonal should be 1
        #expect(abs(translation.columns.0.x - 1) <= 0.001)
        #expect(abs(translation.columns.1.y - 1) <= 0.001)
        #expect(abs(translation.columns.2.z - 1) <= 0.001)
    }

    @Test
    func testTranslationZero() {
        let translation = float4x4.translation([0, 0, 0])
        #expect(translation == .identity)
    }

    // MARK: - Perspective FOV

    @Test
    func testPerspectiveFov() {
        let fov: Float = .pi / 4
        let aspect: Float = 16 / 9
        let nearZ: Float = 0.1
        let farZ: Float = 100.0

        let projection = float4x4.perspectiveFov(fov, aspect: aspect, nearZ: nearZ, farZ: farZ)

        // Check that projection is not identity
        #expect(projection != .identity)

        // W row should have -1 for perspective division
        #expect(abs(projection.columns.2.w - -1) <= 0.001)
    }

    @Test
    func testPerspectiveFovIdentityAspect() {
        let fov: Float = .pi / 4
        let aspect: Float = 1.0
        let nearZ: Float = 0.1
        let farZ: Float = 100.0

        let projection = float4x4.perspectiveFov(fov, aspect: aspect, nearZ: nearZ, farZ: farZ)

        // X and Y scale should be equal for square aspect
        #expect(abs(projection.columns.0.x - projection.columns.1.y) <= 0.001)
    }

    // MARK: - Matrix Composition

    @Test
    func testRotationComposition() {
        let angle: Float = .pi / 4

        let rotationX = float4x4.rotationX(angle)
        let rotationY = float4x4.rotationY(angle)
        let rotationZ = float4x4.rotationZ(angle)

        // Compose rotations
        let composed = rotationX * rotationY * rotationZ

        // Apply to a point
        let point = SIMD4<Float>(1, 0, 0, 1)
        let result = composed * point

        // Result should be different from original
        #expect(abs(result.x - point.x) > 0.001)
    }

    @Test
    func testTranslationComposition() {
        let t1 = float4x4.translation([1, 2, 3])
        let t2 = float4x4.translation([4, 5, 6])

        let composed = t1 * t2
        let point = SIMD4<Float>(0, 0, 0, 1)
        let result = composed * point

        #expect(abs(result.x - 5) <= 0.001)
        #expect(abs(result.y - 7) <= 0.001)
        #expect(abs(result.z - 9) <= 0.001)
    }
}
