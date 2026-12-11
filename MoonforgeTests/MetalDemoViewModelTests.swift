//
//  MetalDemoViewModelTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 17.03.26.
//

import XCTest
import MetalKit
@testable import Moonforge

@MainActor
final class SceneViewModelTests: XCTestCase {
    // MARK: - Initial State Tests

    func testInitialState() throws {
        let viewModel = try makeSceneViewModelForTests()
        XCTAssertEqual(viewModel.rotationSensitivity, 0.005, accuracy: 0.0001)
        XCTAssertEqual(viewModel.velocitySensitivity, 0.0001, accuracy: 0.00001)
        XCTAssertNil(viewModel.errorMessage)
    }

    // MARK: - Sensitivity Update Tests

    func testUpdateRotationSensitivity() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateRotationSensitivity(0.01)
        XCTAssertEqual(viewModel.rotationSensitivity, 0.01, accuracy: 0.0001)
    }

    func testUpdateVelocitySensitivity() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateVelocitySensitivity(0.001)
        XCTAssertEqual(viewModel.velocitySensitivity, 0.001, accuracy: 0.00001)
    }

    // MARK: - Clamping Tests

    func testRotationSensitivityClamping_upperBound() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateRotationSensitivity(1.0)
        XCTAssertEqual(viewModel.rotationSensitivity, 0.1, accuracy: 0.0001)
    }

    func testRotationSensitivityClamping_lowerBound() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateRotationSensitivity(0.00000001)
        XCTAssertEqual(viewModel.rotationSensitivity, 0.000001, accuracy: 0.0000001)
    }

    func testVelocitySensitivityClamping_upperBound() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateVelocitySensitivity(1.0)
        XCTAssertEqual(viewModel.velocitySensitivity, 0.01, accuracy: 0.0001)
    }

    func testVelocitySensitivityClamping_lowerBound() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateVelocitySensitivity(0.000000001)
        XCTAssertEqual(viewModel.velocitySensitivity, 0.0000001, accuracy: 0.00000001)
    }

    // MARK: - Error Handling Tests

    func testSetError() throws {
        let viewModel = try makeSceneViewModelForTests()
        let errorMessage = "Test error message"
        viewModel.setError(errorMessage)
        XCTAssertEqual(viewModel.errorMessage, errorMessage)
    }

    func testClearError() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.setError("Test error")
        viewModel.clearError()
        XCTAssertNil(viewModel.errorMessage)
    }

    func testReturningToCurrentGeometrySupersedesPendingSwitch() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        viewModel.selectedGeometry = "cube"
        var finish: CheckedContinuation<Void, Never>?
        await withCheckedContinuation { started in
            renderer.beforeSwitch = { name in
                guard name == "usdz" else { return }
                await withCheckedContinuation { continuation in
                    finish = continuation
                    started.resume()
                }
                throw MetalError.modelLoadingFailed("Late failure")
            }
            viewModel.selectGeometry("usdz")
        }
        let pending = viewModel.geometryTask
        viewModel.selectGeometry("cube")
        let latest = viewModel.geometryTask
        finish?.resume()
        await latest?.value
        await pending?.value
        XCTAssertEqual(renderer.requests, ["usdz", "cube"])
        XCTAssertEqual(viewModel.selectedGeometry, "cube")
        XCTAssertNil(viewModel.errorMessage)
    }

    func testRetryLoadsFailedGeometry() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        renderer.beforeSwitch = { _ in throw MetalError.modelLoadingFailed("Unavailable") }
        viewModel.selectGeometry("model")
        await viewModel.geometryTask?.value
        XCTAssertNotNil(viewModel.errorMessage)
        renderer.beforeSwitch = nil
        viewModel.retry()
        await viewModel.geometryTask?.value
        XCTAssertEqual(renderer.requests, ["model", "model"])
        XCTAssertEqual(viewModel.selectedGeometry, "model")
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.setupAttempt, 0)
    }

    func testInitialModelFailureRetriesSceneSetup() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        renderer.delegate?.renderer(renderer, didFailWithError: MetalError.modelLoadingFailed("Initial model"))
        XCTAssertNotNil(viewModel.errorMessage)
        viewModel.retry()
        viewModel.retry()
        XCTAssertEqual(viewModel.setupAttempt, 1)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testSetupRetryRunsOnceAndPreservesError() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        let view = MTKView(frame: .zero, device: renderer.device)
        let (errors, continuation) = AsyncStream<AppError>.makeStream()
        var iterator = errors.makeAsyncIterator()
        let coordinator = GestureCoordinator(sensitivity: .init(), onError: { error in
            continuation.yield(viewModel.reportSetupFailure(error))
        }, onPinchTelemetry: nil)
        renderer.setupError = MetalError.libraryCreationFailed
        coordinator.setup(renderer: renderer, mtkView: view, attempt: viewModel.setupAttempt)
        guard case .rendererSetupFailed? = await iterator.next() else { return XCTFail("Wrong error") }
        XCTAssertEqual(viewModel.errorMessage, "Renderer setup failed: Failed to create Metal library")
        renderer.setupError = nil
        viewModel.retry()
        coordinator.setup(renderer: renderer, mtkView: view, attempt: viewModel.setupAttempt)
        coordinator.setup(renderer: renderer, mtkView: view, attempt: viewModel.setupAttempt)
        XCTAssertEqual(renderer.setupCount, 2)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testRendererUsesInjectedQueue() throws {
        let device = try requireTestMetalDevice()
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let renderer = try XCTUnwrap(DIContainer(device: device, commandQueue: queue).makeRenderer())
        XCTAssertTrue(renderer.commandQueue === queue)
        renderer.cleanup()
    }

    func testMissingQueueReturnsNoRenderer() {
        let factory = DefaultRendererFactory(commandQueue: nil, logger: TestMetalLogger(), configuration: .default)
        XCTAssertNil(factory.makeRenderer())
    }

    // MARK: - Missing Metal Device Handling Tests

    func testDIContainerHandlesNilMetalDeviceGracefully() {
        let container = DIContainer(device: nil)
        XCTAssertNil(container.device)
        XCTAssertNil(container.makeRenderer())
        XCTAssertNil(container.makeTextureRepository())
    }

    func testDefaultRendererFactoryHandlesNilDeviceGracefully() {
        let factory = DefaultRendererFactory(
            device: nil,
            logger: TestMetalLogger(),
            configuration: .default
        )
        XCTAssertNil(factory.makeRenderer())
    }
}

@MainActor
func makeSceneViewModelForTests(renderer: TestSceneRenderer? = nil) throws -> SceneViewModel {
    let renderer = try renderer ?? TestSceneRenderer(device: requireTestMetalDevice())
    let logger = TestMetalLogger()
    return SceneViewModel(
        switchGeometryUseCase: DefaultSwitchGeometryUseCase(geometrySwitcher: renderer, logger: logger),
        toggleModelTextureUseCase: DefaultToggleModelTextureUseCase(modelTextureSwitcher: renderer, logger: logger),
        adjustCameraUseCase: DefaultAdjustCameraUseCase(cameraController: renderer, logger: logger),
        sceneService: SceneServiceAdapter(renderer: renderer, logger: logger),
        renderer: renderer,
        logger: logger
    )
}

func requireTestMetalDevice() throws -> MTLDevice {
    guard let device = MTLCreateSystemDefaultDevice() else {
        throw XCTSkip("Metal device is not available in this environment")
    }
    return device
}

struct TestMetalLogger: MetalLogger {
    func log(_ message: String, level: MetalLogLevel) {}
}

@MainActor
final class TestSceneRenderer: MetalRenderable, ObjectRotating, GeometrySwitching, ModelTextureSwitching, CameraControlling {
    nonisolated let device: MTLDevice
    weak var delegate: MetalRendererDelegate?
    var availableGeometries = ["cube"]
    var currentGeometryName = "cube"
    var textureEnabled = true
    var rotateCallCount = 0
    var lastX: Float = 0
    var lastY: Float = 0

    init(device: MTLDevice) {
        self.device = device
    }

    var requests: [String] = []
    var beforeSwitch: (@MainActor (String) async throws -> Void)?
    var setupError: Error?
    var setupCount = 0

    func setup(metalView: MTKView) throws {
        setupCount += 1
        if let setupError { throw setupError }
    }

    func switchGeometryAsync(named name: String) async throws {
        requests.append(name)
        try await beforeSwitch?(name)
        try Task.checkCancellation()
        switchGeometry(named: name)
    }

    func updateRenderSnapshot(for view: MTKView) {}
    nonisolated func draw(drawable: MTLDrawable, renderPassDescriptor: MTLRenderPassDescriptor) {}
    nonisolated func cleanup() {}
    func rotate(x: Float, y: Float) { rotateObject(deltaX: x, deltaY: y) }
    func rotateObject(deltaX: Float, deltaY: Float) {
        rotateCallCount += 1
        lastX = deltaX
        lastY = deltaY
    }
    func resetObjectRotation() {}
    func switchGeometry(named name: String) { currentGeometryName = name }
    func setModelTextureEnabled(_ enabled: Bool) { textureEnabled = enabled }
    func isModelTextureEnabled() -> Bool { textureEnabled }
    func orbit(deltaX: Float, deltaY: Float) {}
    func pan(deltaX: Float, deltaY: Float) {}
    func applyPinch(scale: Float) {}
    func resetCamera() {}
}
