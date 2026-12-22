//
//  BaseRenderer.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//  Refactored on 20.03.26.
//

@preconcurrency import Metal
import MetalKit
import os

private let drawableSignpostLog = OSLog(subsystem: "qwerty.MyMetal", category: "Drawable")

// MARK: - Base Renderer

/// Base renderer with common Metal infrastructure.
///
/// Thread safety model:
/// - @MainActor: setup, rotate, camera controls, geometry switching, state mutations
/// - nonisolated: draw (Metal thread), cleanup (any thread), updateDrawableSize
/// - frameRenderer.snapshotLock: protects snapshot between Main thread (writer) and render thread (reader)
///
/// Architecture:
/// - Delegates rendering logic to components: CameraComponent, RenderTimingComponent, SnapshotBuilder, GeometryDrawEncoder
/// - Composes scene environment passes through `SceneEnvironmentRendering`
/// - Uses double-buffering: Main thread mutates state, render thread reads immutable snapshots
@MainActor
class BaseRenderer: MetalRenderable, MetalViewRendering {
    weak var delegate: MetalRendererDelegate?

    // MARK: - Metal Resources

    nonisolated let device: MTLDevice
    nonisolated let commandQueue: MTLCommandQueue
    private nonisolated let transparentDepthStencil: MTLDepthStencilState?

    // MARK: - Components

    let pipelineManager: PipelineManager
    let textureRepository: TextureRepository
    let cameraComponent: CameraComponent
    let rotationStateManager: RotationStateManager
    nonisolated let timingComponent: RenderTimingComponent
    let logger: MetalLogger
    private let configuration: MetalConfiguration

    // MARK: - State (@MainActor — compiler protects without locks)

    private(set) var shaderLibrary: MTLLibrary?
    weak var metalView: MTKView?
    private var colorPixelFormat: MTLPixelFormat?
    let sceneSampleCount: Int
    private let depthPixelFormat = MetalConfiguration.Scene.depthPixelFormat
    let geometryRegistry = GeometryRegistry()
    var currentGeometryKey: String?
    var modelLoadStatus: ModelLoadStatus = .notApplicable
    var modelTextureEnabled: Bool = true
    var zoom = CameraZoomSmoother()
    var needsSnapshotRebuild = true
    var lastSnapshotDrawableSize: CGSize = .zero
    private(set) var isCleaned = false
    private(set) var isGeometryLoading = false
    private var lastReportedLoadingState = false
    var isSceneLoading: Bool { isGeometryLoading }
    // A queued cleanup belongs only to the setup generation that requested it.
    private nonisolated let lifecycleGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    nonisolated var currentLifecycleGeneration: UInt64 {
        lifecycleGeneration.withLock { $0 }
    }
    let sessionId: String = UUID().uuidString

    // MARK: - Sampler

    var samplerState: MTLSamplerState?

    // MARK: - Texture Loading

    private var geometryLoadTask: Task<Void, Never>?
    private var geometryRequestID: UInt64 = 0

    private var textureLoadTask: Task<Void, Never>?

    // MARK: - Render State (@MainActor only)

    var renderState = RenderState()

    struct RenderState {
        // Camera changes rebuild the snapshot without changing either light-space depth map.
        private(set) var geometryID = UUID()
        var currentGeometry: GeometrySource? {
            didSet { geometryID = UUID() }
        }
        var currentPipeline: MTLRenderPipelineState?
        var alphaTestPipelines: AlphaTestPipelines?
        var currentOpaquePipeline: MTLRenderPipelineState?
        var currentDepthStencil: MTLDepthStencilState?
        var didLogResourcesNotReady: Bool = false
    }

    // MARK: - Drawable Size (shared between MainActor and MTKView callbacks)

    let drawableSizeLock = OSAllocatedUnfairLock<CGSize>(initialState: .zero)

    nonisolated let frameRenderer = FrameRenderer()

    // MARK: - Init

    init(
        device: MTLDevice,
        commandQueue: MTLCommandQueue,
        pipelineManager: PipelineManager,
        textureRepository: TextureRepository,
        logger: MetalLogger,
        configuration: MetalConfiguration
    ) {
        self.device = device
        sceneSampleCount = MetalConfiguration.Scene.sampleCount(for: device)
        self.commandQueue = commandQueue
        let transparentDepth = MTLDepthStencilDescriptor()
        transparentDepth.depthCompareFunction = .less
        transparentDepth.isDepthWriteEnabled = false
        self.transparentDepthStencil = device.makeDepthStencilState(descriptor: transparentDepth)
        self.pipelineManager = pipelineManager
        self.textureRepository = textureRepository
        self.logger = logger
        self.configuration = configuration
        self.cameraComponent = CameraComponent(
            minDistance: MetalConfiguration.Camera.minDistance,
            maxDistance: MetalConfiguration.Camera.maxDistance,
            orbitSensitivity: MetalConfiguration.Camera.orbitSensitivity,
            panSensitivity: MetalConfiguration.Camera.panSensitivity,
            pinchSensitivity: MetalConfiguration.Camera.pinchSensitivity,
            maxPitch: MetalConfiguration.Camera.maxPitch
        )
        self.rotationStateManager = RotationStateManager()
        self.timingComponent = RenderTimingComponent(
            targetFrameTime: MetalConfiguration.Performance.targetFrameTime,
            fpsUpdateInterval: MetalConfiguration.Performance.fpsUpdateInterval
        )

        logger.log("BaseRenderer initialized [sessionId=\(sessionId)]", level: .info)
    }

    convenience init?(device: MTLDevice, logger: MetalLogger) {
        guard let commandQueue = device.makeCommandQueue() else { return nil }
        self.init(
            device: device,
            commandQueue: commandQueue,
            pipelineManager: PipelineManager(device: device),
            textureRepository: TextureRepository(device: device, logger: logger),
            logger: logger,
            configuration: .default
        )
    }

    deinit {
        if !isCleaned {
            logger.log("cleanup() not called before deinit [sessionId=\(sessionId)]", level: .warning)
        }
        geometryLoadTask?.cancel()
        textureLoadTask?.cancel()
        frameRenderer.snapshotLock.withLock { $0 = nil }
    }

    // MARK: - Setup

    func setup(metalView: MTKView) throws {
        lifecycleGeneration.withLock { $0 &+= 1 }
        isCleaned = false
        isGeometryLoading = false
        lastReportedLoadingState = false
        geometryLoadTask?.cancel()
        geometryLoadTask = nil
        textureLoadTask?.cancel()
        textureLoadTask = nil
        timingComponent.reset()
        needsSnapshotRebuild = true
        zoom.isZoomAnimating = false
        lastSnapshotDrawableSize = .zero
        logger.log("Starting setup [sessionId=\(sessionId)]", level: .info)
        self.metalView = metalView
        colorPixelFormat = BloomPostProcessor.scenePixelFormat
        updateDrawableSize(metalView.drawableSize)

        let library: MTLLibrary
        do {
            library = try device.makeDefaultLibrary(bundle: .main)
            shaderLibrary = library
        } catch {
            logger.log("Shader library creation failed: \(error.localizedDescription)", level: .error)
            throw MetalError.libraryCreationFailed
        }

        guard transparentDepthStencil != nil else { throw MetalError.bufferCreationFailed }
        createSampler()
        let bloom = try BloomPostProcessor(
            device: device, library: library, format: metalView.colorPixelFormat, sceneSampleCount: sceneSampleCount
        )
        frameRenderer.bloomLock.withLock { $0 = bloom }

        if textureRepository.hasBundledTexture {
            textureLoadTask = Task { [weak self] in
                guard let self else { return }
                _ = await self.textureRepository.loadTexture()
                guard !Task.isCancelled else { return }
                self.needsSnapshotRebuild = true
                self.refreshSnapshotIfPossible()
            }
        }

        logger.log("BaseRenderer setup complete [sessionId=\(sessionId)]", level: .info)
    }

    // MARK: - Geometry Switching

    private(set) var geometrySwitchError: Error?

    private func depthFragment(for geometry: GeometrySource, library: MTLLibrary) -> MTLFunction? {
        guard geometry.shaderNames.vertex == MetalConfiguration.Shaders.modelVertex,
              geometry.shaderNames.fragment == MetalConfiguration.Shaders.modelFragment,
              geometry.submeshes.contains(where: { $0.useBaseColorTexture && !$0.isBaseColorTextureOpaque }),
              geometry.submeshes.allSatisfy(\.hasNormalizedAlpha)
        else { return nil }
        return library.makeFunction(name: MetalConfiguration.Shaders.modelDepthFragment)
    }

    func switchGeometry(to geometry: GeometrySource) {
        geometryRequestID &+= 1
        geometrySwitchError = nil
        do {
            guard let library = shaderLibrary else { throw MetalError.libraryCreationFailed }
            guard let colorPixelFormat else {
                throw MetalError.pipelineCreationFailed("Pixel formats are not configured")
            }
            guard let vertex = library.makeFunction(name: geometry.shaderNames.vertex),
                  let fragment = library.makeFunction(name: geometry.shaderNames.fragment) else {
                throw MetalError.shaderFunctionNotFound("\(geometry.shaderNames.vertex)/\(geometry.shaderNames.fragment)")
            }
            let pipeline = try pipelineManager.createPipeline(
                vertexFunction: vertex, fragmentFunction: fragment,
                vertexDescriptor: geometry.vertexDescriptor,
                colorPixelFormat: colorPixelFormat, depthStencilPixelFormat: depthPixelFormat,
                sampleCount: sceneSampleCount,
                isBlendingEnabled: geometry.isBlendingEnabled
            )
            func unblendedPipeline(_ function: MTLFunction) throws -> MTLRenderPipelineState {
                try pipelineManager.createPipeline(
                    vertexFunction: vertex, fragmentFunction: function,
                    vertexDescriptor: geometry.vertexDescriptor,
                    colorPixelFormat: colorPixelFormat, depthStencilPixelFormat: depthPixelFormat,
                    sampleCount: sceneSampleCount
                )
            }
            let alphaTestPipelines = try depthFragment(for: geometry, library: library).map { mask in
                try AlphaTestPipelines(depth: unblendedPipeline(mask), color: unblendedPipeline(fragment))
            }
            let opaquePipeline = try geometry.opaqueFragmentName
                .flatMap { library.makeFunction(name: $0) }
                .map(unblendedPipeline)
            guard let depth = pipelineManager.depthStencilState(for: depthPixelFormat) else {
                throw MetalError.pipelineCreationFailed("Depth stencil state could not be created")
            }
            // Commit only after every resource is ready; a failed switch keeps the prior scene intact.
            renderState.currentGeometry = geometry
            renderState.currentPipeline = pipeline
            renderState.currentOpaquePipeline = opaquePipeline
            renderState.alphaTestPipelines = alphaTestPipelines
            renderState.currentDepthStencil = depth
            renderState.didLogResourcesNotReady = false
            currentGeometryKey = nil
            cameraComponent.reset(distance: geometry.preferredCameraDistance)
            zoom = CameraZoomSmoother()
            needsSnapshotRebuild = true
            modelLoadStatus = (geometry as? ModelIOGeometry)?.loadStatus ?? .notApplicable
            refreshSnapshotIfPossible()
        } catch {
            reportGeometryFailure(error)
        }
    }

    func switchGeometry(named name: String) {
        geometryRequestID &+= 1
        geometrySwitchError = nil
        modelLoadStatus = .loading
        do {
            let geometry = try geometryRegistry.make(name, device: device)
            switchGeometry(to: geometry)
            guard geometrySwitchError == nil else { return }
            currentGeometryKey = name
        } catch {
            reportGeometryFailure(error)
        }
    }

    func registerGeometryAsync(name: String, factory: @escaping GeometryRegistry.AsyncFactory) {
        geometryRegistry.registerAsync(name, factory: factory)
    }

    func startGeometryLoad(named name: String) {
        geometryLoadTask?.cancel()
        geometryLoadTask = Task { [weak self] in
            do { try await self?.switchGeometryAsync(named: name) } catch { /* The async switch reports current failures through the delegate. */ }
        }
    }

    func switchGeometryAsync(named name: String) async throws {
        geometryRequestID &+= 1
        let requestID = geometryRequestID
        let generation = lifecycleGeneration.withLock { $0 }
        geometrySwitchError = nil
        modelLoadStatus = .loading
        isGeometryLoading = true
        notifyLoadingStateChanged()
        let geometry: GeometrySource
        do {
            geometry = try await geometryRegistry.makeAsync(name, device: device)
            try Task.checkCancellation()
            if let library = shaderLibrary,
               let colorPixelFormat,
               let vertex = library.makeFunction(name: geometry.shaderNames.vertex),
               let fragment = library.makeFunction(name: geometry.shaderNames.fragment) {
                _ = try await pipelineManager.createPipelineAsync(
                    vertexFunction: vertex,
                    fragmentFunction: fragment,
                    vertexDescriptor: geometry.vertexDescriptor,
                    colorPixelFormat: colorPixelFormat,
                    depthStencilPixelFormat: depthPixelFormat,
                    sampleCount: sceneSampleCount,
                    isBlendingEnabled: geometry.isBlendingEnabled
                )
                var unblended: [MTLFunction] = []
                if let mask = depthFragment(for: geometry, library: library) {
                    unblended += [mask, fragment]
                }
                if let name = geometry.opaqueFragmentName, let opaque = library.makeFunction(name: name) {
                    unblended.append(opaque)
                }
                for function in unblended {
                    _ = try await pipelineManager.createPipelineAsync(
                        vertexFunction: vertex, fragmentFunction: function,
                        vertexDescriptor: geometry.vertexDescriptor,
                        colorPixelFormat: colorPixelFormat, depthStencilPixelFormat: depthPixelFormat,
                        sampleCount: sceneSampleCount
                    )
                }
                try Task.checkCancellation()
            }
        } catch {
            guard requestID == geometryRequestID, !isCleaned,
                  lifecycleGeneration.withLock({ $0 }) == generation else { throw CancellationError() }
            isGeometryLoading = false
            notifyLoadingStateChanged()
            if error is CancellationError {
                modelLoadStatus = (renderState.currentGeometry as? ModelIOGeometry)?.loadStatus ?? .notApplicable
            } else {
                reportGeometryFailure(error)
            }
            throw error
        }
        guard requestID == geometryRequestID, !isCleaned,
              lifecycleGeneration.withLock({ $0 }) == generation else { throw CancellationError() }
        isGeometryLoading = false
        switchGeometry(to: geometry)
        notifyLoadingStateChanged()
        if let error = geometrySwitchError { throw error }
        currentGeometryKey = name
    }

    func didCleanup() {}

    func notifyLoadingStateChanged() {
        let isLoading = isSceneLoading
        guard lastReportedLoadingState != isLoading else { return }
        lastReportedLoadingState = isLoading
        delegate?.renderer(self, didChangeLoadingState: isLoading)
    }

    private func reportGeometryFailure(_ error: Error) {
        geometrySwitchError = error
        modelLoadStatus = ModelLoadStatus.from(error: error)
        logger.log("Geometry switch failed: \(error)", level: .error)
        delegate?.renderer(self, didFailGeometryWithError: error)
    }

    func setMinimumCameraHeight(_ height: Float) {
        cameraComponent.setMinimumHeight(height)
        needsSnapshotRebuild = true
        if metalView != nil { refreshSnapshotIfPossible() }
    }

    func registerGeometry(name: String, factory: @escaping GeometryRegistry.Factory) {
        geometryRegistry.register(name, factory: factory)
    }

    func makeViewDelegate() -> MTKViewDelegate {
        MetalViewDelegate(renderer: self)
    }

    // MARK: - Camera Controls

    func orbit(deltaX: Float, deltaY: Float) {
        cameraComponent.orbit(deltaX: deltaX, deltaY: deltaY)
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }

    func pan(deltaX: Float, deltaY: Float) {
        cameraComponent.pan(deltaX: deltaX, deltaY: deltaY)
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }

    func applyPinch(scale: Float) {
        cameraComponent.applyPinch(scale: scale)
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }

    func resetCamera() {
        cameraComponent.reset(distance: renderState.currentGeometry?.preferredCameraDistance)
        zoom = CameraZoomSmoother()
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }

    // MARK: - Draw

    nonisolated func attachEnvironment(_ environment: (any SceneEnvironmentRendering)?) {
        frameRenderer.environmentLock.withLock { $0 = environment }
    }

    func draw(in view: MTKView) {
        submitFrame(size: view.drawableSize, clearColor: view.clearColor) {
            let signpostID = OSSignpostID(log: drawableSignpostLog)
            os_signpost(.begin, log: drawableSignpostLog, name: "currentDrawable", signpostID: signpostID)
            let drawable = view.currentDrawable
            os_signpost(.end, log: drawableSignpostLog, name: "currentDrawable", signpostID: signpostID)
            guard let drawable else { return nil }
            return (drawable, drawable.texture)
        }
    }

    nonisolated func draw(drawable: MTLDrawable, renderPassDescriptor: MTLRenderPassDescriptor) {
        guard let color = renderPassDescriptor.colorAttachments[0],
              let target = color.resolveTexture ?? color.texture else { return }
        submitFrame(size: CGSize(width: target.width, height: target.height), clearColor: color.clearColor) {
            (drawable, target)
        }
    }

    private nonisolated func submitFrame(
        size: CGSize,
        clearColor: MTLClearColor,
        acquireTarget: () -> FrameRenderer.PresentationTarget?
    ) {
        guard frameRenderer.submit(
            size: size, clearColor: clearColor,
            commandQueue: commandQueue,
            transparentDepthStencil: transparentDepthStencil,
            acquireTarget: acquireTarget
        ) else { return }
        // Count submitted frames, independently of input-driven snapshot updates.
        let (_, updatedFPS) = timingComponent.updateFrame()
        if let updatedFPS {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.delegate?.renderer(self, didUpdateFPS: updatedFPS)
            }
        }
    }

    // MARK: - Cleanup

    nonisolated func cleanup() {
        frameRenderer.environmentLock.withLock { $0 = nil }
        let generation = lifecycleGeneration.withLock { $0 }
        Task { @MainActor [weak self] in
            guard let self, !isCleaned,
                  lifecycleGeneration.withLock({ $0 }) == generation else { return }
            isCleaned = true
            isGeometryLoading = false
            didCleanup()
            notifyLoadingStateChanged()

            logger.log("Renderer cleanup [sessionId=\(sessionId)]", level: .info)

            geometryLoadTask?.cancel()
            geometryLoadTask = nil
            textureLoadTask?.cancel()
            textureLoadTask = nil

            pipelineManager.cleanup()
            textureRepository.cleanup()
            frameRenderer.bloomLock.withLock { $0 = nil }

            renderState.currentGeometry = nil
            renderState.currentPipeline = nil
            renderState.currentOpaquePipeline = nil
            renderState.alphaTestPipelines = nil
            renderState.currentDepthStencil = nil

            frameRenderer.snapshotLock.withLock { $0 = nil }
        }
    }
}
