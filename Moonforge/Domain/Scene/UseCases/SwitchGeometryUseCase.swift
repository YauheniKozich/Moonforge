//
//  SwitchGeometryUseCase.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.03.26.
//

import Foundation

// MARK: - Switch Geometry Use Case Protocol

/// Protocol for switching geometry in the scene
@MainActor
protocol SwitchGeometryUseCase {
    /// Переключиться на геометрию по имени
    func execute(geometryName: String) async throws

    /// Получить доступные имена геометрий
    func getAvailableGeometries() -> [String]

    /// Получить текущую геометрию
    func getCurrentGeometry() -> String
}

// MARK: - Default Implementation

/// Default implementation using Domain's SceneServiceProtocol
@MainActor
final class DefaultSwitchGeometryUseCase: SwitchGeometryUseCase {
    private let sceneService: SceneServiceProtocol
    private let logger: Logger

    init(sceneService: SceneServiceProtocol, logger: Logger) {
        self.sceneService = sceneService
        self.logger = logger
    }

    func execute(geometryName: String) async throws {
        logger.log("Switching geometry to: \(geometryName)", level: .info)
        try await sceneService.switchGeometry(to: geometryName)
    }

    func getAvailableGeometries() -> [String] {
        sceneService.getAvailableGeometries()
    }

    func getCurrentGeometry() -> String {
        sceneService.getCurrentGeometry()
    }
}
