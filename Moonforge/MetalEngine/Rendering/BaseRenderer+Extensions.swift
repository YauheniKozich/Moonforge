@preconcurrency import Metal
@preconcurrency import MetalKit
import os

// MARK: - Snapshot & Helpers

extension BaseRenderer {
    func updateRenderSnapshot(for view: MTKView) {
        let currentDrawableSize = drawableSizeLock.withLock { $0 }
        guard currentDrawableSize.width > 0, currentDrawableSize.height > 0 else {
            frameRenderer.snapshotLock.withLock { $0 = nil }
            needsSnapshotRebuild = true
            return
        }
        guard needsSnapshotRebuild || zoom.isZoomAnimating || currentDrawableSize != lastSnapshotDrawableSize else {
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
            geometryID: renderState.geometryID,
            resources: .init(
                pipeline: pipeline,
                opaquePipeline: renderState.currentOpaquePipeline,
                alphaTestPipelines: renderState.alphaTestPipelines,
                depthStencil: depthStencil,
                sampler: samplerState,
                texture: textureRepository.texture
            ),
            rotation: rotationStateManager.getSnapshot(),
            cameraState: zoom.smooth(cameraComponent.getStateSnapshot(), at: CACurrentMediaTime()),
            drawableSize: drawableSize,
            modelTextureEnabled: modelTextureEnabled
        )

        frameRenderer.snapshotLock.withLock { $0 = snapshot }
        needsSnapshotRebuild = false
        lastSnapshotDrawableSize = drawableSize
    }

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
        desc.maxAnisotropy = MetalConfiguration.Environment.maxAnisotropy
        samplerState = device.makeSamplerState(descriptor: desc)
    }

    func refreshSnapshotIfPossible() {
        guard let metalView else {
            logger.log("Cannot refresh snapshot — metalView is nil", level: .warning)
            return
        }
        updateRenderSnapshot(for: metalView)
    }

    func precompilePipelinesAsync(for geometry: GeometrySource) async throws {
        guard let library = shaderLibrary,
              let colorPixelFormat,
              let vertex = library.makeFunction(name: geometry.shaderNames.vertex),
              let fragment = library.makeFunction(name: geometry.shaderNames.fragment) else {
            return
        }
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
}

// MARK: - Render Debug Info Provider

extension BaseRenderer: RenderDebugInfoProvider {
    var debugInfo: RenderDebugInfo {
        let snapshotReady = frameRenderer.snapshotLock.withLock { $0 != nil }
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

// MARK: - Lighting & Draw

extension BaseRenderer: LightingControlling {
    func updateMoon(azimuth: Float, elevation: Float) {
        moonAnglesLock.withLock { $0 = (azimuth, elevation) }
        frameRenderer.environmentLock.withLock { $0?.updateMoon(azimuth: azimuth, elevation: elevation) }
    }

    nonisolated func attachEnvironment(_ environment: (any SceneEnvironmentRendering)?) {
        let angles = moonAnglesLock.withLock { $0 }
        environment?.updateMoon(azimuth: angles.azimuth, elevation: angles.elevation)
        frameRenderer.environmentLock.withLock { $0 = environment }
    }

    func draw(in view: MTKView) {
        let headroom = view.colorPixelFormat == .rgba16Float
            ? Float(view.window?.screen.currentEDRHeadroom ?? UIScreen.main.currentEDRHeadroom)
            : 1.0
        submitFrame(size: view.drawableSize, clearColor: view.clearColor, edrHeadroom: max(1.0, headroom)) {
            let drawable = view.currentDrawable
            guard let drawable else { return nil }
            return (drawable, drawable.texture)
        }
    }
}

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
