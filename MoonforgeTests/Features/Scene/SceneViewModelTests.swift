//
//  SceneViewModelTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 17.03.26.
//

@preconcurrency import Metal
@preconcurrency import MetalKit
import Testing
@testable import Moonforge

@Suite
@MainActor
struct SceneViewModelTests {
    // MARK: - Initial State Tests

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testInitialState() throws {
        let viewModel = try makeSceneViewModelForTests()
        #expect(abs(viewModel.rotationSensitivity - 0.005) <= 0.0001)
        #expect(viewModel.errorMessage == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSceneStateTracksRendererLoadingIndependentlyOfDebugPolling() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        renderer.availableGeometries = ["cube", "model"]
        renderer.currentGeometryName = ""
        renderer.textureEnabled = false
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        #expect(viewModel.availableGeometries == ["cube", "model"])
        #expect(viewModel.selectedGeometry == "cube")
        #expect(!viewModel.modelTextureEnabled)

        renderer.delegate?.renderer(renderer, didChangeLoadingState: true)
        renderer.availableGeometries.append("usdz")
        renderer.currentGeometryName = "model"
        renderer.textureEnabled = true
        renderer.delegate?.renderer(renderer, didChangeLoadingState: false)
        #expect(!viewModel.isDebugPolling)
        #expect(viewModel.availableGeometries == ["cube", "model", "usdz"])
        #expect(viewModel.selectedGeometry == "model")
        #expect(viewModel.modelTextureEnabled)

        renderer.currentGeometryName = "usdz"
        renderer.textureEnabled = false
        viewModel.startDebugPolling()
        defer { viewModel.stopDebugPolling() }
        #expect(viewModel.selectedGeometry == "model")
        #expect(viewModel.modelTextureEnabled)
    }

    // MARK: - Sensitivity Update Tests

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testUpdateRotationSensitivity() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateRotationSensitivity(0.01)
        #expect(abs(viewModel.rotationSensitivity - 0.01) <= 0.0001)
    }

    // MARK: - Clamping Tests

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testRotationSensitivityClamping_upperBound() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateRotationSensitivity(1.0)
        #expect(abs(viewModel.rotationSensitivity - 0.1) <= 0.0001)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testRotationSensitivityClamping_lowerBound() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.updateRotationSensitivity(0.00000001)
        #expect(abs(viewModel.rotationSensitivity - 0.000001) <= 0.0000001)
    }

    // MARK: - Error Handling Tests

    @Test
    func testMissingGeometryUsesSameLocalizedMessageAcrossLayers() {
        let name = "MissingModel"
        let message = GeometryRegistryError.notFound(name).localizedDescription
        #expect(message == SceneServiceError.geometryNotFound(name).localizedDescription)
        #expect(message.contains(name))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSetError() throws {
        let viewModel = try makeSceneViewModelForTests()
        let errorMessage = "Test error message"
        viewModel.setError(errorMessage)
        #expect(viewModel.errorMessage == errorMessage)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testClearError() throws {
        let viewModel = try makeSceneViewModelForTests()
        viewModel.setError("Test error")
        viewModel.clearError()
        #expect(viewModel.errorMessage == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testEnvironmentErrorSurvivesGeometrySelection() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        renderer.delegate?.renderer(renderer, didFailWithError: MetalError.libraryCreationFailed)
        viewModel.selectGeometry("model")
        await viewModel.geometryTask?.value
        #expect(viewModel.selectedGeometry == "model")
        #expect(viewModel.errorMessage == MetalError.libraryCreationFailed.localizedDescription)
        viewModel.retry()
        #expect(viewModel.setupAttempt == 1)
        #expect(viewModel.errorMessage == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSuccessfulSwitchKeepsEnvironmentFailureReceivedDuringLoad() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        renderer.beforeSwitch = { [weak renderer] _ in
            guard let renderer else { return }
            renderer.delegate?.renderer(renderer, didFailWithError: MetalError.libraryCreationFailed)
        }
        viewModel.selectGeometry("model")
        await viewModel.geometryTask?.value
        #expect(viewModel.selectedGeometry == "model")
        #expect(viewModel.errorMessage == MetalError.libraryCreationFailed.localizedDescription)
        viewModel.retry()
        #expect(viewModel.setupAttempt == 1)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testEnvironmentFailureDuringSwitchTakesPriorityOverGeometryRetry() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        renderer.beforeSwitch = { [weak renderer] _ in
            guard let renderer else { return }
            renderer.delegate?.renderer(renderer, didFailWithError: MetalError.libraryCreationFailed)
            throw MetalError.modelLoadingFailed("Missing")
        }
        viewModel.selectGeometry("model")
        await viewModel.geometryTask?.value
        #expect(viewModel.errorMessage == MetalError.libraryCreationFailed.localizedDescription)
        viewModel.retry()
        #expect(viewModel.setupAttempt == 1)
        #expect(renderer.requests == ["model"])
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testReturningToCurrentGeometrySupersedesPendingSwitch() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        #expect(viewModel.selectedGeometry == "cube")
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
        #expect(renderer.requests == ["usdz", "cube"])
        #expect(viewModel.selectedGeometry == "cube")
        #expect(viewModel.errorMessage == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testRetryLoadsFailedGeometry() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        renderer.beforeSwitch = { _ in throw MetalError.modelLoadingFailed("Unavailable") }
        viewModel.selectGeometry("model")
        await viewModel.geometryTask?.value
        #expect(viewModel.errorMessage != nil)
        #expect(viewModel.selectedGeometry == "cube")
        renderer.beforeSwitch = nil
        viewModel.retry()
        await viewModel.geometryTask?.value
        #expect(renderer.requests == ["model", "model"])
        #expect(viewModel.selectedGeometry == "model")
        #expect(viewModel.errorMessage == nil)
        #expect(viewModel.setupAttempt == 0)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testInitialModelFailureRetriesSceneSetup() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        renderer.delegate?.renderer(renderer, didFailGeometryWithError: MetalError.modelLoadingFailed("Initial model"))
        #expect(viewModel.errorMessage != nil)
        viewModel.retry()
        viewModel.retry()
        #expect(viewModel.setupAttempt == 1)
        #expect(viewModel.errorMessage == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSetupRetryRunsOnceAndPreservesError() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        let view = MTKView(frame: .zero, device: renderer.device)
        let (errors, continuation) = AsyncStream<AppError>.makeStream()
        var iterator = errors.makeAsyncIterator()
        let coordinator = GestureCoordinator(sensitivity: .init(), onError: { error in
            continuation.yield(viewModel.reportSetupFailure(error))
        })
        renderer.setupError = MetalError.libraryCreationFailed
        coordinator.setup(renderer: renderer, mtkView: view, attempt: viewModel.setupAttempt)
        guard case .rendererSetupFailed? = await iterator.next() else {
            Issue.record("Wrong error")
            return
        }
        let expected = AppError.rendererSetupFailed(MetalError.libraryCreationFailed).localizedDescription
        #expect(viewModel.errorMessage == expected)
        renderer.setupError = nil
        viewModel.retry()
        coordinator.setup(renderer: renderer, mtkView: view, attempt: viewModel.setupAttempt)
        coordinator.setup(renderer: renderer, mtkView: view, attempt: viewModel.setupAttempt)
        #expect(renderer.setupCount == 2)
        #expect(viewModel.errorMessage == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testToggleModelTextureTracksAndCancelsPendingTask() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let sceneService = SceneServiceAdapter(renderer: renderer, logger: TestMetalLogger())
        let useCase = DelayedToggleModelTextureUseCase(sceneService: sceneService)
        let viewModel = SceneViewModel(
            switchGeometryUseCase: DefaultSwitchGeometryUseCase(sceneService: sceneService, logger: TestAppLogger()),
            toggleModelTextureUseCase: useCase,
            renderer: renderer,
            logger: TestAppLogger()
        )

        #expect(viewModel.modelTextureEnabled)
        viewModel.toggleModelTexture()
        let firstTask = try #require(viewModel.textureToggleTask)
        viewModel.toggleModelTexture()
        let secondTask = try #require(viewModel.textureToggleTask)

        #expect(firstTask.isCancelled)
        await secondTask.value
        await firstTask.value

        #expect(useCase.executeCount == 1)
        #expect(!viewModel.modelTextureEnabled)
        #expect(viewModel.textureToggleTask == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testHandleSceneActivityChangeStopsPollingAndResetsTimingOnResume() throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)

        viewModel.fps = 60
        viewModel.startDebugPolling()
        #expect(viewModel.isDebugPolling)

        viewModel.handleSceneActivityChange(isActive: false, isDebugPanelVisible: true)
        #expect(!viewModel.isDebugPolling)
        #expect(viewModel.fps == nil)
        #expect(renderer.resetTimingCount == 0)

        viewModel.handleSceneActivityChange(isActive: true, isDebugPanelVisible: false)
        #expect(!viewModel.isDebugPolling)
        #expect(renderer.resetTimingCount == 1)

        viewModel.handleSceneActivityChange(isActive: true, isDebugPanelVisible: true)
        #expect(viewModel.isDebugPolling)
        #expect(renderer.resetTimingCount == 2)
        viewModel.stopDebugPolling()
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testLoadingStateReflectsRendererAndGeometrySwitch() async throws {
        let renderer = try TestSceneRenderer(device: requireTestMetalDevice())
        let viewModel = try makeSceneViewModelForTests(renderer: renderer)
        #expect(!viewModel.isLoading)

        renderer.delegate?.renderer(renderer, didChangeLoadingState: true)
        #expect(viewModel.isLoading)

        viewModel.setError("Load error")
        #expect(!viewModel.isLoading)

        viewModel.clearError()
        #expect(viewModel.isLoading)

        renderer.delegate?.renderer(renderer, didChangeLoadingState: false)
        #expect(!viewModel.isLoading)

        var finish: CheckedContinuation<Void, Never>?
        await withCheckedContinuation { started in
            renderer.beforeSwitch = { _ in
                await withCheckedContinuation { continuation in
                    finish = continuation
                    started.resume()
                }
            }
            viewModel.selectGeometry("usdz")
        }

        #expect(viewModel.isLoading)
        finish?.resume()
        await viewModel.geometryTask?.value
        #expect(!viewModel.isLoading)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testPipelineManagerCreatePipelineAsyncReusesCache() async throws {
        let device = try requireTestMetalDevice()
        let geometry = try CubeGeometry(device: device, size: 1)
        let library = try device.makeDefaultLibrary(bundle: .main)
        let vertex = try #require(library.makeFunction(name: geometry.shaderNames.vertex))
        let fragment = try #require(library.makeFunction(name: geometry.shaderNames.fragment))
        let manager = PipelineManager(device: device)

        let asyncPipeline = try await manager.createPipelineAsync(
            vertexFunction: vertex,
            fragmentFunction: fragment,
            vertexDescriptor: geometry.vertexDescriptor,
            colorPixelFormat: .bgra8Unorm_srgb,
            depthStencilPixelFormat: .depth32Float,
            sampleCount: 1,
            isBlendingEnabled: geometry.isBlendingEnabled
        )
        #expect(manager.pipelineCacheCount == 1)

        let syncPipeline = try manager.createPipeline(
            vertexFunction: vertex,
            fragmentFunction: fragment,
            vertexDescriptor: geometry.vertexDescriptor,
            colorPixelFormat: .bgra8Unorm_srgb,
            depthStencilPixelFormat: .depth32Float,
            sampleCount: 1,
            isBlendingEnabled: geometry.isBlendingEnabled
        )
        #expect(manager.pipelineCacheCount == 1)
        #expect(asyncPipeline === syncPipeline)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSnapshotRecoversAfterEmptyDrawable() throws {
        let device = try requireTestMetalDevice()
        let queue = try #require(device.makeCommandQueue())
        let renderer = SceneRenderer(commandQueue: queue, logger: TestMetalLogger(), configuration: .default)
        defer { renderer.cleanup() }
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        view.depthStencilPixelFormat = .depth32Float
        try renderer.setup(metalView: view)
        let size = CGSize(width: 64, height: 64)
        renderer.updateDrawableSize(size)
        renderer.switchGeometry(to: try CubeGeometry(device: device))
        #expect(renderer.debugInfo.snapshotReady)
        for empty in [CGSize.zero, CGSize(width: 0, height: 64), CGSize(width: 64, height: 0)] {
            renderer.updateDrawableSize(empty)
            renderer.updateRenderSnapshot(for: view)
            #expect(!renderer.debugInfo.snapshotReady)
            renderer.updateDrawableSize(size)
            renderer.updateRenderSnapshot(for: view)
            #expect(renderer.debugInfo.snapshotReady)
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testSceneRendererAsyncSetupCancelsCleanlyOnCleanup() async throws {
        let device = try requireTestMetalDevice()
        let queue = try #require(device.makeCommandQueue())
        let renderer = SceneRenderer(commandQueue: queue, logger: TestMetalLogger(), configuration: .default)
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = 1

        try renderer.setup(metalView: view)
        #expect(renderer.shaderLibrary != nil)

        renderer.cleanup()
        await Task.yield()
        #expect(renderer.isCleaned)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func testRendererUsesInjectedQueue() throws {
        let device = try requireTestMetalDevice()
        let queue = try #require(device.makeCommandQueue())
        let renderer = try #require(DIContainer(device: device, commandQueue: queue).makeRenderer())
        #expect(renderer.commandQueue === queue)
        renderer.cleanup()
    }

    @Test
    func testMissingQueueReturnsNoRenderer() {
        let factory = DefaultRendererFactory(commandQueue: nil, logger: TestMetalLogger(), configuration: .default)
        #expect(factory.makeRenderer() == nil)
    }

    // MARK: - Missing Metal Device Handling Tests

    @Test
    func testDIContainerHandlesNilMetalDeviceGracefully() {
        let container = DIContainer(device: nil)
        #expect(container.device == nil)
        #expect(container.makeRenderer() == nil)
        #expect(container.makeTextureRepository() == nil)
    }

    @Test
    func testDefaultRendererFactoryHandlesNilDeviceGracefully() {
        let factory = DefaultRendererFactory(
            device: nil,
            logger: TestMetalLogger(),
            configuration: .default
        )
        #expect(factory.makeRenderer() == nil)
    }
}

@MainActor
private final class DelayedToggleModelTextureUseCase: ToggleModelTextureUseCase {
    private let sceneService: SceneServiceProtocol
    private(set) var executeCount = 0

    init(sceneService: SceneServiceProtocol) {
        self.sceneService = sceneService
    }

    func execute() async {
        await Task.yield()
        guard !Task.isCancelled else { return }
        executeCount += 1
        await sceneService.toggleModelTexture()
    }

    func isModelTextureEnabled() -> Bool {
        sceneService.isModelTextureEnabled()
    }
}

@MainActor
func makeSceneViewModelForTests(renderer: TestSceneRenderer? = nil) throws -> SceneViewModel {
    let renderer = try renderer ?? TestSceneRenderer(device: requireTestMetalDevice())
    let appLogger = TestAppLogger()
    let metalLogger = TestMetalLogger()
    let sceneService = SceneServiceAdapter(renderer: renderer, logger: metalLogger)
    return SceneViewModel(
        switchGeometryUseCase: DefaultSwitchGeometryUseCase(sceneService: sceneService, logger: appLogger),
        toggleModelTextureUseCase: DefaultToggleModelTextureUseCase(sceneService: sceneService, logger: appLogger),
        renderer: renderer,
        logger: appLogger
    )
}

func requireTestMetalDevice() throws -> MTLDevice {
    try #require(MTLCreateSystemDefaultDevice(), "Metal device is not available in this environment")
}

struct TestAppLogger: Logger {
    func log(_ message: String, level: LogLevel) {}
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
    var resetTimingCount = 0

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
    func resetTiming() { resetTimingCount += 1 }
    nonisolated func cleanup() {}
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
