//
//  SceneServiceAdapter.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.03.26.
//

import Foundation

// MARK: - Scene Service Adapter

/// Adapter, который соединяет компоненты MetalEngine с Domain SceneServiceProtocol.
/// Этот adapter реализует SceneServiceProtocol через делегирование engine capability протоколам.
@MainActor
final class SceneServiceAdapter: SceneServiceProtocol {
    // MARK: - Properties

    private weak var geometrySwitcher: GeometrySwitching?
    private weak var modelTextureSwitcher: ModelTextureSwitching?
    private weak var lightingController: LightingControlling?
    private let logger: MetalLogger

    // MARK: - Initialization

    /// Инициализация adapter с компонентами MetalEngine.
    /// - Parameters:
    ///   - renderer: Metal renderer, соответствующий протоколам switching
    ///   - logger: Logger для диагностического вывода
    init(renderer: MetalRenderable, logger: MetalLogger) {
        self.logger = logger
        self.geometrySwitcher = renderer as? GeometrySwitching
        self.modelTextureSwitcher = renderer as? ModelTextureSwitching
        self.lightingController = renderer as? LightingControlling
    }

    // MARK: - SceneServiceProtocol

    func switchGeometry(to name: String) async throws {
        guard let geometrySwitcher else {
            throw SceneServiceError.componentNotAvailable("GeometrySwitching")
        }
        logger.log("SceneService: Switching geometry to '\(name)'", level: .info)
        try await geometrySwitcher.switchGeometryAsync(named: name)
    }

    func toggleModelTexture() async {
        guard let modelTextureSwitcher else {
            logger.log("SceneService: ModelTextureSwitching not available", level: .warning)
            return
        }
        let newValue = !modelTextureSwitcher.isModelTextureEnabled()
        logger.log("SceneService: Toggling model texture to \(newValue)", level: .debug)
        modelTextureSwitcher.setModelTextureEnabled(newValue)
    }

    func getAvailableGeometries() -> [String] {
        geometrySwitcher?.availableGeometries ?? []
    }

    func getCurrentGeometry() -> String {
        geometrySwitcher?.currentGeometryName ?? ""
    }

    func updateMoon(azimuth: Float, elevation: Float) {
        lightingController?.updateMoon(azimuth: azimuth, elevation: elevation)
    }

    func isModelTextureEnabled() -> Bool {
        modelTextureSwitcher?.isModelTextureEnabled() ?? true
    }

    // MARK: - Cleanup

    deinit {
        logger.log("SceneServiceAdapter deallocated", level: .debug)
    }
}

// MARK: - Scene Service Error

/// Errors that can occur in SceneService operations
enum SceneServiceError: LocalizedError {
    case componentNotAvailable(String)
    case geometryNotFound(String)

    var errorDescription: String? {
        switch self {
        case .componentNotAvailable(let component):
            return String(localized: "Required component '\(component)' is not available")

        case .geometryNotFound(let name):
            return String(localized: "Geometry '\(name)' was not found")
        }
    }
}
