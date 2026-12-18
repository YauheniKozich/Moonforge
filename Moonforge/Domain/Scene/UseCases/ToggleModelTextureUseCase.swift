//
//  ToggleModelTextureUseCase.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.03.26.
//

import Foundation

// MARK: - Toggle Model Texture Use Case Protocol

/// Protocol for toggling model texture visibility
@MainActor
protocol ToggleModelTextureUseCase {
    /// Переключить видимость текстуры
    func execute() async

    /// Проверить, включена ли текстура
    func isModelTextureEnabled() -> Bool
}

// MARK: - Default Implementation

/// Default implementation using Domain's SceneServiceProtocol
@MainActor
final class DefaultToggleModelTextureUseCase: ToggleModelTextureUseCase {
    private let sceneService: SceneServiceProtocol
    private let logger: Logger

    init(sceneService: SceneServiceProtocol, logger: Logger) {
        self.sceneService = sceneService
        self.logger = logger
    }

    func execute() async {
        await sceneService.toggleModelTexture()
        logger.log("Toggled model texture: \(sceneService.isModelTextureEnabled())", level: .debug)
    }

    func isModelTextureEnabled() -> Bool {
        sceneService.isModelTextureEnabled()
    }
}
