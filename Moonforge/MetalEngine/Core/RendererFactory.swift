//
//  RendererFactory.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.03.26.
//

import Metal
import Foundation

// MARK: - Renderer Factory Protocol

protocol IRendererFactory {
    /// Создать Metal renderer
    @MainActor
    func makeRenderer() -> SceneRenderer?
}

// MARK: - Default Renderer Factory Implementation

final class DefaultRendererFactory: IRendererFactory {
    private let commandQueue: MTLCommandQueue?
    private let logger: MetalLogger
    private let configuration: MetalConfiguration

    convenience init(device: MTLDevice?, logger: MetalLogger, configuration: MetalConfiguration) {
        self.init(commandQueue: device?.makeCommandQueue(), logger: logger, configuration: configuration)
    }

    init(commandQueue: MTLCommandQueue?, logger: MetalLogger, configuration: MetalConfiguration) {
        self.commandQueue = commandQueue
        self.logger = logger
        self.configuration = configuration
    }

    @MainActor
    func makeRenderer() -> SceneRenderer? {
        guard let commandQueue else {
            logger.log("Cannot create SceneRenderer: Metal command queue is not available", level: .error)
            return nil
        }
        return SceneRenderer(
            commandQueue: commandQueue,
            logger: logger,
            configuration: configuration
        )
    }
}
