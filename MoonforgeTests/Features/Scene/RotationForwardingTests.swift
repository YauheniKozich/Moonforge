//
//  RotationForwardingTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 17.03.26.
//

import Metal
import Testing
@testable import Moonforge

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
@MainActor
struct RotationForwardingTests {
    // MARK: - Execute Tests

    @Test
    func testExecuteCallsRotateOnRenderer() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        let expectedX: Float = 0.5
        let expectedY: Float = -0.3

        viewModel.rotateObject(deltaX: expectedX, deltaY: expectedY)

        #expect(renderer.rotateCallCount == 1)
        #expect(abs(renderer.lastX - expectedX) <= 0.001)
        #expect(abs(renderer.lastY - expectedY) <= 0.001)
    }

    @Test
    func testExecuteWithZeroValues() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        let zeroX: Float = 0
        let zeroY: Float = 0

        viewModel.rotateObject(deltaX: zeroX, deltaY: zeroY)

        #expect(renderer.rotateCallCount == 1)
        #expect(abs(renderer.lastX - zeroX) <= 0.001)
        #expect(abs(renderer.lastY - zeroY) <= 0.001)
    }

    @Test
    func testExecuteWithNegativeValues() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        let negativeX: Float = -1.0
        let negativeY: Float = -2.0

        viewModel.rotateObject(deltaX: negativeX, deltaY: negativeY)

        #expect(abs(renderer.lastX - negativeX) <= 0.001)
        #expect(abs(renderer.lastY - negativeY) <= 0.001)
    }

    @Test
    func testExecuteMultipleTimes() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        viewModel.rotateObject(deltaX: 0.1, deltaY: 0.2)
        viewModel.rotateObject(deltaX: 0.3, deltaY: 0.4)
        viewModel.rotateObject(deltaX: 0.5, deltaY: 0.6)

        #expect(renderer.rotateCallCount == 3)
        #expect(abs(renderer.lastX - 0.5) <= 0.001)
        #expect(abs(renderer.lastY - 0.6) <= 0.001)
    }
}
