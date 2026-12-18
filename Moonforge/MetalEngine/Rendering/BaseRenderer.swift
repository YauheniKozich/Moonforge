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

// MARK: - Base Renderer

/// Base renderer with common Metal infrastructure.
///
/// Thread safety model:
/// - @MainActor: setup, rotate, camera controls, geometry switching, state mutations
/// - nonisolated: draw (Metal thread), cleanup (any thread), updateDrawableSize
/// - snapshotLock: protects snapshot between Main thread (writer) and render thread (reader)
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

    private let pipelineManager: PipelineManager
    private let textureRepository: TextureRepository
    private nonisolated let bloomLock = OSAllocatedUnfairLock<BloomPostProcessor?>(initialState: nil)
    private nonisolated let environmentLock = OSAllocatedUnfairLock<(any SceneEnvironmentRendering)?>(initialState: nil)
    private let cameraComponent: CameraComponent
    private let rotationStateManager: RotationStateManager
    private nonisolated let timingComponent: RenderTimingComponent
    private let logger: MetalLogger
    private let configuration: MetalConfiguration

    // MARK: - State (@MainActor — compiler protects without locks)

    private(set) var shaderLibrary: MTLLibrary?
    private weak var metalView: MTKView?
    private var colorPixelFormat: MTLPixelFormat?
    private var depthPixelFormat: MTLPixelFormat?
    private let geometryRegistry = GeometryRegistry()
    private var currentGeometryKey: String?
    private var modelLoadStatus: ModelLoadStatus = .notApplicable
    private var modelTextureEnabled: Bool = true
    private var renderedZoom: (logDistance: Float, time: CFTimeInterval)?
    private var needsSnapshotRebuild = true
    private var isZoomAnimating = false
    private var lastSnapshotDrawableSize: CGSize = .zero
    private(set) var isCleaned = false
    private(set) var isGeometryLoading = false
    private var lastReportedLoadingState = false
    var isSceneLoading: Bool { isGeometryLoading }
    // A queued cleanup belongs only to the setup generation that requested it.
    private nonisolated let lifecycleGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    nonisolated var currentLifecycleGeneration: UInt64 {
        lifecycleGeneration.withLock { $0 }
    }
    private let sessionId: String = UUID().uuidString

    // MARK: - Sampler

    private var samplerState: MTLSamplerState?

    // MARK: - Texture Loading

    private var geometryLoadTask: Task<Void, Never>?
    private var geometryRequestID: UInt64 = 0

    private var textureLoadTask: Task<Void, Never>?

    // MARK: - Render State (@MainActor only)

    private var renderState = RenderState()

    private struct RenderState {
        var currentGeometry: GeometrySource?
        var currentPipeline: MTLRenderPipelineState?
        var currentDepthStencil: MTLDepthStencilState?
        var didLogResourcesNotReady: Bool = false
    }

    // MARK: - Drawable Size (shared between MainActor and MTKView callbacks)

    private let drawableSizeLock = OSAllocatedUnfairLock<CGSize>(initialState: .zero)

    // MARK: - Snapshot Lock (only lock — bridge between MainActor and render thread)

    private let snapshotLock = OSAllocatedUnfairLock<RenderSnapshot?>(initialState: nil)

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
        snapshotLock.withLock { $0 = nil }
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
        isZoomAnimating = false
        lastSnapshotDrawableSize = .zero
        logger.log("Starting setup [sessionId=\(sessionId)]", level: .info)
        self.metalView = metalView
        colorPixelFormat = BloomPostProcessor.scenePixelFormat
        depthPixelFormat = metalView.depthStencilPixelFormat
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
        let bloom = try BloomPostProcessor(device: device, library: library, format: metalView.colorPixelFormat)
        bloomLock.withLock { $0 = bloom }

        let textureName = MetalConfiguration.Resources.textureName
        let textureExtension = MetalConfiguration.Resources.textureExtension
        let hasDefaultTexture = Bundle.main.url(forResource: textureName, withExtension: textureExtension) != nil
            || Bundle.main.url(forResource: textureName, withExtension: textureExtension, subdirectory: "Textures") != nil
        if hasDefaultTexture {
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

    func switchGeometry(to geometry: GeometrySource) {
        geometryRequestID &+= 1
        geometrySwitchError = nil
        do {
            guard let library = shaderLibrary else { throw MetalError.libraryCreationFailed }
            guard let colorPixelFormat, let depthPixelFormat else {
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
                sampleCount: metalView?.sampleCount ?? 1,
                isBlendingEnabled: geometry.isBlendingEnabled
            )
            guard let depth = pipelineManager.depthStencilState(for: depthPixelFormat) else {
                throw MetalError.pipelineCreationFailed("Depth stencil state could not be created")
            }
            // Commit only after every resource is ready; a failed switch keeps the prior scene intact.
            renderState.currentGeometry = geometry
            renderState.currentPipeline = pipeline
            renderState.currentDepthStencil = depth
            renderState.didLogResourcesNotReady = false
            currentGeometryKey = nil
            cameraComponent.reset(distance: geometry.preferredCameraDistance)
            renderedZoom = nil
            isZoomAnimating = false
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
            do { try await self?.switchGeometryAsync(named: name) }
            catch { /* The async switch reports current failures through the delegate. */ }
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
               let depthPixelFormat,
               let vertex = library.makeFunction(name: geometry.shaderNames.vertex),
               let fragment = library.makeFunction(name: geometry.shaderNames.fragment) {
                _ = try await pipelineManager.createPipelineAsync(
                    vertexFunction: vertex,
                    fragmentFunction: fragment,
                    vertexDescriptor: geometry.vertexDescriptor,
                    colorPixelFormat: colorPixelFormat,
                    depthStencilPixelFormat: depthPixelFormat,
                    sampleCount: metalView?.sampleCount ?? 1,
                    isBlendingEnabled: geometry.isBlendingEnabled
                )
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
        delegate?.renderer(self, didFailWithError: error)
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
        renderedZoom = nil
        isZoomAnimating = false
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }

    // MARK: - Draw

    nonisolated func attachEnvironment(_ environment: (any SceneEnvironmentRendering)?) {
        environmentLock.withLock { $0 = environment }
    }

    nonisolated func draw(drawable: MTLDrawable, renderPassDescriptor: MTLRenderPassDescriptor) {
        guard let snapshot = snapshotLock.withLock({ $0 }) else { return }

        // Retain this frame's processor even if screen teardown clears the cache.
        let bloomContext = bloomLock.withLock { processor -> (BloomPostProcessor, BloomPostProcessor.Frame)? in
            guard let processor, let frame = processor.frame(for: renderPassDescriptor) else { return nil }
            return (processor, frame)
        }
        guard let bloomContext else { return }

        let environment = environmentLock.withLock { $0 }

        // Fix: clearDepth BEFORE encoder creation
        renderPassDescriptor.depthAttachment?.clearDepth = 1.0

        guard let cmdBuffer = commandQueue.makeCommandBuffer() else { return }
        environment?.encodeShadows(using: cmdBuffer, snapshot: snapshot)
        let scenePass = bloomContext.0.scenePass(frame: bloomContext.1, original: renderPassDescriptor)
        guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: scenePass) else {
            cmdBuffer.commit()
            return
        }

        let sceneTime = Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1024))
        encoder.label = "RenderEncoder"
        encoder.pushDebugGroup("Draw")
        if let environment {
            environment.encodeSharedParameters(to: encoder, viewMatrix: snapshot.uniforms.viewMatrix, time: sceneTime)
            environment.drawBackground(using: encoder, uniforms: snapshot.uniforms)
        } else {
            encodeDefaultParameters(to: encoder)
        }
        encoder.setRenderPipelineState(snapshot.pipeline)
        encoder.setDepthStencilState(snapshot.depthStencil)
        encoder.setVertexBuffer(snapshot.vertexBuffer, offset: snapshot.vertexBufferOffset, index: BufferIndex.vertices)

        if let sampler = snapshot.sampler {
            encoder.setFragmentSamplerState(sampler, index: 0)
        }

        var uniforms = snapshot.uniforms
        encoder.setVertexBytes(
            &uniforms,
            length: MemoryLayout<Uniforms>.stride,
            index: BufferIndex.uniforms
        )

        GeometryDrawEncoder.draw(
            snapshot: snapshot,
            to: encoder,
            transparentDepthStencil: transparentDepthStencil
        )

        environment?.drawOverlays(using: encoder, uniforms: snapshot.uniforms, time: sceneTime)
        encoder.popDebugGroup()
        encoder.endEncoding()
        bloomContext.0.encode(frame: bloomContext.1, original: renderPassDescriptor, commandBuffer: cmdBuffer)
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        // Count submitted frames, independently of input-driven snapshot updates.
        let (_, updatedFPS) = timingComponent.updateFrame()
        if let updatedFPS {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.delegate?.renderer(self, didUpdateFPS: updatedFPS)
            }
        }
    }

    private nonisolated func encodeDefaultParameters(to encoder: MTLRenderCommandEncoder) {
        var noShadowTransform = matrix_identity_float4x4
        encoder.setFragmentBytes(&noShadowTransform, length: MemoryLayout<simd_float4x4>.stride, index: 4)
        var sceneTime: Float = 0
        encoder.setFragmentBytes(&sceneTime, length: MemoryLayout<Float>.stride, index: 5)
        var disabledFog = FogParameters()
        encoder.setFragmentBytes(&disabledFog, length: MemoryLayout<FogParameters>.stride, index: 6)
        var defaultMoon = MoonParameters()
        encoder.setFragmentBytes(&defaultMoon, length: MemoryLayout<MoonParameters>.stride, index: 7)
        encoder.setFragmentBytes(&noShadowTransform, length: MemoryLayout<simd_float4x4>.stride, index: 8)
        var defaultLighting = MetalConfiguration.Lighting.shaderParameters
        encoder.setFragmentBytes(&defaultLighting, length: MemoryLayout<SceneLightingParameters>.stride, index: 9)
        var defaultEnv = MetalConfiguration.Environment.shaderParameters
        encoder.setFragmentBytes(&defaultEnv, length: MemoryLayout<SceneEnvironmentParameters>.stride, index: 10)
    }

    // MARK: - Cleanup

    nonisolated func cleanup() {
        environmentLock.withLock { $0 = nil }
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
            bloomLock.withLock { $0 = nil }

            renderState.currentGeometry = nil
            renderState.currentPipeline = nil
            renderState.currentDepthStencil = nil

            snapshotLock.withLock { $0 = nil }
        }
    }

    // MARK: - Snapshot

    func updateRenderSnapshot(for view: MTKView) {
        let currentDrawableSize = drawableSizeLock.withLock { $0 }
        guard needsSnapshotRebuild || isZoomAnimating || currentDrawableSize != lastSnapshotDrawableSize else {
            return
        }
        buildSnapshot(for: view, drawableSize: currentDrawableSize)
    }

    func resetTiming() {
        timingComponent.reset()
    }

    nonisolated func updateDrawableSize(_ size: CGSize) {
        drawableSizeLock.withLock { $0 = size }
    }

    private func buildSnapshot(for view: MTKView, drawableSize: CGSize) {
        guard
            let geometry = renderState.currentGeometry,
            let pipeline = renderState.currentPipeline,
            let depthStencil = renderState.currentDepthStencil
        else {
            if !renderState.didLogResourcesNotReady {
                logger.log("Render snapshot skipped — resources not ready", level: .warning)
                renderState.didLogResourcesNotReady = true
            }
            return
        }

        let snapshot = SnapshotBuilder.build(
            geometry: geometry,
            resources: .init(
                pipeline: pipeline,
                depthStencil: depthStencil,
                sampler: samplerState,
                texture: textureRepository.texture
            ),
            rotation: rotationStateManager.getSnapshot(),
            cameraState: smoothedCameraState(at: CACurrentMediaTime()),
            drawableSize: drawableSize,
            modelTextureEnabled: modelTextureEnabled
        )

        snapshotLock.withLock { $0 = snapshot }
        needsSnapshotRebuild = false
        lastSnapshotDrawableSize = drawableSize
    }

    private func smoothedCameraState(at time: CFTimeInterval) -> CameraState {
        var camera = cameraComponent.getStateSnapshot()
        guard camera.distance.isFinite, camera.distance > 0 else {
            isZoomAnimating = false
            return camera
        }
        let target = log(camera.distance)
        if let previous = renderedZoom {
            // Exponential easing in log space keeps proportional zoom speed
            // consistent at every distance and independent of the frame rate.
            let elapsed = max(0, time - previous.time)
            let weight = Float(1 - exp(-elapsed / 0.08))
            let distance = previous.logDistance + (target - previous.logDistance) * weight
            let isSettled = abs(target - distance) < 0.0001
            let settled = isSettled ? target : distance
            renderedZoom = (settled, time)
            isZoomAnimating = !isSettled
            camera.distance = exp(settled)
        } else {
            renderedZoom = (target, time)
            isZoomAnimating = false
        }
        return camera
    }

    // MARK: - Helpers

    func logMessage(_ message: String, level: MetalLogLevel) {
        logger.log(message, level: level)
    }

    func createSampler() {
        let desc = MTLSamplerDescriptor()
        desc.minFilter = .linear
        desc.magFilter = .linear
        desc.mipFilter = .linear
        desc.sAddressMode = .repeat
        desc.tAddressMode = .repeat
        desc.maxAnisotropy = 16
        samplerState = device.makeSamplerState(descriptor: desc)
    }

    // MARK: - Private

    private func refreshSnapshotIfPossible() {
        guard let metalView else {
            logger.log("Cannot refresh snapshot — metalView is nil", level: .warning)
            return
        }
        updateRenderSnapshot(for: metalView)
    }
}

// MARK: - Render Debug Info Provider

extension BaseRenderer: RenderDebugInfoProvider {
    var debugInfo: RenderDebugInfo {
        let snapshotReady = snapshotLock.withLock { $0 != nil }
        let textureReady = textureRepository.texture != nil
        let submeshCount = renderState.currentGeometry?.submeshes.count ?? 0
        let texturedSubmeshCount = renderState.currentGeometry?.submeshes
            .filter { $0.baseColorTexture != nil }.count ?? 0

        return RenderDebugInfo(
            sessionId: sessionId,
            geometryName: currentGeometryName,
            pipelineCacheCount: pipelineManager.pipelineCacheCount,
            snapshotReady: snapshotReady,
            textureReady: textureReady,
            modelStatus: modelLoadStatus,
            modelTextureEnabled: modelTextureEnabled,
            cameraDistance: cameraComponent.getStateSnapshot().distance,
            submeshCount: submeshCount,
            texturedSubmeshCount: texturedSubmeshCount
        )
    }
}

// MARK: - Geometry Switching

extension BaseRenderer: GeometrySwitching {
    var availableGeometries: [String] { geometryRegistry.names }
    var currentGeometryName: String {
        currentGeometryKey
            ?? renderState.currentGeometry.map { String(describing: type(of: $0)) }
            ?? "none"
    }
}

// MARK: - Model Texture Switching

extension BaseRenderer: ModelTextureSwitching {
    func setModelTextureEnabled(_ enabled: Bool) {
        guard modelTextureEnabled != enabled else { return }
        modelTextureEnabled = enabled
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }
    func isModelTextureEnabled() -> Bool { modelTextureEnabled }
}

// MARK: - Camera Controlling

extension BaseRenderer: CameraControlling {}

// MARK: - Object Rotating

extension BaseRenderer: ObjectRotating {
    func rotateObject(deltaX: Float, deltaY: Float) {
        rotationStateManager.applyInput(x: deltaX, y: deltaY)
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }

    func resetObjectRotation() {
        rotationStateManager.reset()
        needsSnapshotRebuild = true
        refreshSnapshotIfPossible()
    }
}
