//
//  SceneViewModel.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import Foundation
import Observation

// MARK: - Scene View Model

/// ViewModel для SceneView — управление состоянием с использованием Observation.
/// Использует UseCase pattern для бизнес-логики.
@MainActor
@Observable
final class SceneViewModel: MetalRendererDelegate {
    // MARK: - Properties

    var rotationSensitivity: Double = Settings.default.rotationSensitivity {
        didSet {
            let clampedValue = rotationSensitivity.clamped(to: Settings.rotationSensitivityRange)
            if rotationSensitivity != clampedValue {
                rotationSensitivity = clampedValue
                return
            }

            guard oldValue != rotationSensitivity else { return }
            logger.log("Camera rotation sensitivity updated: \(rotationSensitivity)", level: .debug)
        }
    }

    private var rendererError: String?
    private var geometryError: (message: String, name: String?)?
    var errorMessage: String? { rendererError ?? geometryError?.message }
    private(set) var setupAttempt = 0
    private(set) var isRendererLoading = false
    var isLoading: Bool {
        (isRendererLoading || geometryTask != nil) && errorMessage == nil
    }
    @ObservationIgnored private(set) var geometryTask: Task<Void, Never>?
    @ObservationIgnored private(set) var textureToggleTask: Task<Void, Never>?

    // MARK: - Computed Properties (from debugService)

    var fps: Double? {
        get { debugService.fps }
        set { debugService.fps = newValue }
    }

    var debugInfo: RenderDebugInfo? {
        get { debugService.debugInfo }
        set { debugService.debugInfo = newValue }
    }

    // MARK: - Scene State

    private(set) var availableGeometries: [String] = []
    private(set) var selectedGeometry = ""
    private(set) var modelTextureEnabled = true

    // MARK: - Private Properties

    @ObservationIgnored
    private let switchGeometryUseCase: SwitchGeometryUseCase
    @ObservationIgnored
    private let toggleModelTextureUseCase: ToggleModelTextureUseCase
    @ObservationIgnored
    private let objectRotator: ObjectRotating?
    @ObservationIgnored
    private let logger: Logger
    @ObservationIgnored
    let renderer: MetalRenderable
    @ObservationIgnored
    private let debugService: SceneDebugService

    // MARK: - Initialization

    /// Initialize the ViewModel with UseCases, scene services, and renderer.
    init(
        switchGeometryUseCase: SwitchGeometryUseCase,
        toggleModelTextureUseCase: ToggleModelTextureUseCase,
        renderer: MetalRenderable,
        debugInfoProvider: RenderDebugInfoProvider? = nil,
        objectRotator: ObjectRotating? = nil,
        logger: Logger
    ) {
        self.switchGeometryUseCase = switchGeometryUseCase
        self.toggleModelTextureUseCase = toggleModelTextureUseCase
        self.renderer = renderer
        self.objectRotator = objectRotator ?? (renderer as? ObjectRotating)
        self.logger = logger

        let resolvedDebugProvider: RenderDebugInfoProvider
        if let provider = debugInfoProvider ?? (renderer as? RenderDebugInfoProvider) {
            resolvedDebugProvider = provider
        } else {
            resolvedDebugProvider = EmptyDebugInfoProvider()
            logger.log("Renderer doesn't conform to RenderDebugInfoProvider — using empty provider", level: .warning)
        }

        self.debugService = SceneDebugService(debugInfoProvider: resolvedDebugProvider)
        renderer.delegate = self
        refreshSceneState()
    }

    deinit {
        geometryTask?.cancel()
        textureToggleTask?.cancel()
    }

    // MARK: - State Updates

    private func refreshSceneState() {
        availableGeometries = switchGeometryUseCase.getAvailableGeometries()
        let current = switchGeometryUseCase.getCurrentGeometry()
        selectedGeometry = current.isEmpty ? (availableGeometries.first ?? "") : current
        modelTextureEnabled = toggleModelTextureUseCase.isModelTextureEnabled()
    }

    func updateRotationSensitivity(_ value: Double) {
        rotationSensitivity = value
    }

    func updateMoon(azimuth: Double, elevation: Double) {
        (renderer as? LightingControlling)?.updateMoon(azimuth: Float(azimuth), elevation: Float(elevation))
    }

    func clearError() {
        rendererError = nil
        geometryError = nil
    }

    func setError(_ message: String) {
        rendererError = message
    }

    func reportSetupFailure(_ error: Error) -> AppError {
        let failure = AppError.rendererSetupFailed(error)
        setError(failure.localizedDescription)
        return failure
    }

    func retry() {
        guard errorMessage != nil else { return }
        let name = rendererError == nil ? geometryError?.name : nil
        clearError()
        if let name {
            loadGeometry(name)
        } else {
            geometryTask?.cancel()
            geometryTask = nil
            setupAttempt += 1
        }
    }

    func selectGeometry(_ name: String) {
        guard geometryTask != nil || selectedGeometry != name else { return }
        loadGeometry(name)
    }

    private func loadGeometry(_ name: String) {
        geometryTask?.cancel()
        geometryError = nil
        geometryTask = Task { [weak self, switchGeometryUseCase] in
            defer {
                if !Task.isCancelled { self?.geometryTask = nil }
            }
            do {
                try Task.checkCancellation()
                try await switchGeometryUseCase.execute(geometryName: name)
                guard let self, !Task.isCancelled else { return }
                selectedGeometry = switchGeometryUseCase.getCurrentGeometry()
                geometryError = nil
                logger.log("Geometry switched to: \(name)", level: .info)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                selectedGeometry = switchGeometryUseCase.getCurrentGeometry()
                logger.log("Failed to switch geometry: \(error.localizedDescription)", level: .error)
                geometryError = (error.localizedDescription, name)
            }
        }
    }

    func toggleModelTexture() {
        textureToggleTask?.cancel()
        textureToggleTask = Task { [weak self, toggleModelTextureUseCase] in
            defer {
                if !Task.isCancelled { self?.textureToggleTask = nil }
            }
            guard !Task.isCancelled else { return }
            await toggleModelTextureUseCase.execute()
            guard let self, !Task.isCancelled else { return }
            modelTextureEnabled = toggleModelTextureUseCase.isModelTextureEnabled()
        }
    }

    func handleSceneActivityChange(isActive: Bool, isDebugPanelVisible: Bool) {
        if isActive {
            renderer.resetTiming()
            if isDebugPanelVisible {
                startDebugPolling()
            }
        } else {
            debugService.fps = nil
            stopDebugPolling()
        }
    }

    func rotateObject(deltaX: Float, deltaY: Float) {
        guard let objectRotator else {
            logger.log("Renderer doesn't conform to ObjectRotating", level: .warning)
            return
        }

        objectRotator.rotateObject(deltaX: deltaX, deltaY: deltaY)
    }

    // MARK: - Debug Polling Control

    /// Запускает фоновый опрос debug-информации через SceneDebugService
    func startDebugPolling() {
        debugService.startPolling()
    }

    /// Останавливает фоновый опрос debug-информации через SceneDebugService
    func stopDebugPolling() {
        debugService.stopPolling()
    }

    /// Флаг активности фонового опроса debug-информации
    var isDebugPolling: Bool {
        debugService.isPolling
    }

    // MARK: - MetalRendererDelegate

    @MainActor
    func renderer(_ renderer: MetalRenderable, didFailWithError error: Error) {
        setError(error.localizedDescription)
    }

    func renderer(_ renderer: MetalRenderable, didFailGeometryWithError error: Error) {
        // Manual switches also throw to loadGeometry, which knows the retry target.
        guard geometryTask == nil else { return }
        geometryError = (error.localizedDescription, nil)
    }

    @MainActor
    func renderer(_ renderer: MetalRenderable, didUpdateFPS fps: Double) {
        debugService.fps = fps
    }

    @MainActor
    func renderer(_ renderer: MetalRenderable, didChangeLoadingState isLoading: Bool) {
        isRendererLoading = isLoading
        if !isLoading { refreshSceneState() }
    }
}

// MARK: - Comparable Extension

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Empty Debug Info Provider

/// Fallback provider для renderer, которые не поддерживают debug info
@MainActor
private final class EmptyDebugInfoProvider: RenderDebugInfoProvider {
    var debugInfo: RenderDebugInfo {
        RenderDebugInfo(
            sessionId: "empty",
            geometryName: "unknown",
            pipelineCacheCount: 0,
            snapshotReady: false,
            textureReady: false,
            modelStatus: .notApplicable,
            modelTextureEnabled: false,
            cameraDistance: 0,
            submeshCount: 0,
            texturedSubmeshCount: 0
        )
    }
}
