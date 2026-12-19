//
//  MetalErrors.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.10.25.
//

import Foundation

// MARK: - MetalError

enum MetalError: Error, LocalizedError, CustomStringConvertible {
    case deviceNotFound
    case commandQueueCreationFailed
    case libraryCreationFailed
    case shaderFunctionNotFound(String)
    case pipelineCreationFailed(String)
    case textureCreationFailed
    case modelLoadingFailed(String)
    case bufferCreationFailed
    case samplerCreationFailed

    var localizedDescription: String {
        switch self {
        case .deviceNotFound: return String(localized: "Metal device not available")
        case .commandQueueCreationFailed: return String(localized: "Failed to create command queue")
        case .libraryCreationFailed: return String(localized: "Failed to create Metal library")
        case .shaderFunctionNotFound(let name): return String(localized: "Shader function '\(name)' not found")
        case .pipelineCreationFailed: return String(localized: "Failed to create the render pipeline")
        case .textureCreationFailed: return String(localized: "Failed to create texture")
        case .modelLoadingFailed: return String(localized: "Failed to load the model")
        case .bufferCreationFailed: return String(localized: "Failed to create buffer")
        case .samplerCreationFailed: return String(localized: "Failed to create sampler")
        }
    }

    var errorDescription: String? { localizedDescription }

    // Keep diagnostics for logs without exposing untranslated loader details in the UI.
    var description: String {
        switch self {
        case .modelLoadingFailed(let details), .pipelineCreationFailed(let details):
            return "\(localizedDescription): \(details)"

        default:
            return localizedDescription
        }
    }
}
