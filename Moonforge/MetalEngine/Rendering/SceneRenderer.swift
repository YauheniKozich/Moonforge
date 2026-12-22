//
//  SceneRenderer.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.10.25.
//  Refactored by Yauheni Kozich on 17.03.26.
//

@preconcurrency import Metal
import MetalKit
import os

// MARK: - Scene Renderer

/// Concrete renderer for 3D scene (cube, models, USDZ)
@MainActor
final class SceneRenderer: BaseRenderer {
    private(set) var initialGeometryName: String?
    private var isEnvironmentLoading = false
    private nonisolated let environmentTaskLock = OSAllocatedUnfairLock<(task: Task<Void, Never>?, generation: UInt64)>(
        initialState: (nil, 0)
    )

    override var isSceneLoading: Bool {
        isEnvironmentLoading || super.isSceneLoading
    }

    init(commandQueue: MTLCommandQueue, logger: MetalLogger, configuration: MetalConfiguration) {
        let device = commandQueue.device
        super.init(
            device: device,
            commandQueue: commandQueue,
            pipelineManager: PipelineManager(device: device),
            textureRepository: TextureRepository(device: device, logger: logger),
            logger: logger,
            configuration: configuration
        )
        setMinimumCameraHeight(MetalConfiguration.Scene.minimumCameraHeight)
    }

    deinit {
        environmentTaskLock.withLock { state in
            state.task?.cancel()
            state.task = nil
            state.generation &+= 1
        }
    }

    override func setup(metalView: MTKView) throws {
        attachEnvironment(nil)
        try super.setup(metalView: metalView)
        guard let library = shaderLibrary else {
            throw MetalError.libraryCreationFailed
        }
        isEnvironmentLoading = true
        startEnvironmentLoad(
            library: library,
            depthStencilPixelFormat: MetalConfiguration.Scene.depthPixelFormat,
            sampleCount: sceneSampleCount
        )

        // Prepare the latest requested or initial model asynchronously; failures go to the renderer delegate.
        let targetGeometry = currentGeometryKey ?? requestedGeometryKey ?? initialGeometryName
        if let targetGeometry, availableGeometries.contains(targetGeometry) {
            startGeometryLoad(named: targetGeometry)
        } else if currentGeometryName == "none", let firstGeometry = availableGeometries.first {
            startGeometryLoad(named: firstGeometry)
        }
    }

    override func didCleanup() {
        isEnvironmentLoading = false
        super.didCleanup()
    }

    override nonisolated func cleanup() {
        environmentTaskLock.withLock { state in
            state.task?.cancel()
            state.task = nil
            state.generation &+= 1
        }
        super.cleanup()
    }

    private func startEnvironmentLoad(
        library: MTLLibrary,
        depthStencilPixelFormat: MTLPixelFormat,
        sampleCount: Int
    ) {
        let commandQueue = self.commandQueue
        let lifecycleGen = currentLifecycleGeneration
        let envGeneration = environmentTaskLock.withLock { state -> UInt64 in
            state.task?.cancel()
            state.task = nil
            state.generation &+= 1
            return state.generation
        }

        let task = Task { [weak self] in
            if let self,
               !Task.isCancelled,
               !self.isCleaned,
               self.currentLifecycleGeneration == lifecycleGen,
               self.environmentTaskLock.withLock({ $0.generation == envGeneration }) {
                self.notifyLoadingStateChanged()
            }
            do {
                let scene = try await GothicEnvironment.prepare(
                    commandQueue: commandQueue,
                    library: library,
                    depthStencilPixelFormat: depthStencilPixelFormat,
                    sampleCount: sampleCount
                )
                guard let self,
                      !Task.isCancelled,
                      !self.isCleaned,
                      self.currentLifecycleGeneration == lifecycleGen,
                      self.environmentTaskLock.withLock({ $0.generation == envGeneration }) else {
                    return
                }
                self.attachEnvironment(scene)
                self.finishEnvironmentLoad(generation: envGeneration)
            } catch is CancellationError {
                return
            } catch {
                guard let self,
                      !Task.isCancelled,
                      !self.isCleaned,
                      self.currentLifecycleGeneration == lifecycleGen,
                      self.environmentTaskLock.withLock({ $0.generation == envGeneration }) else {
                    return
                }
                self.finishEnvironmentLoad(generation: envGeneration)
                self.logMessage("GothicEnvironment preparation failed: \(error)", level: .error)
                self.delegate?.renderer(self, didFailWithError: error)
            }
        }

        environmentTaskLock.withLock { state in
            if state.generation == envGeneration {
                state.task = task
            } else {
                task.cancel()
            }
        }
    }

    private func finishEnvironmentLoad(generation: UInt64) {
        isEnvironmentLoading = false
        environmentTaskLock.withLock { state in
            if state.generation == generation {
                state.task = nil
            }
        }
        notifyLoadingStateChanged()
    }

    func setInitialGeometry(named name: String) {
        initialGeometryName = name
    }

    override func switchGeometry(to geometry: GeometrySource) {
        super.switchGeometry(to: geometry)
        guard geometrySwitchError == nil else { return }
        framePedestal()
    }

    override func resetCamera() {
        super.resetCamera()
        framePedestal()
    }

    private func framePedestal() {
        // Lower the camera's target slightly to leave room for the pedestal foreground.
        pan(deltaX: 0, deltaY: MetalConfiguration.Scene.pedestalFramePanY / MetalConfiguration.Camera.panSensitivity)
    }
}
