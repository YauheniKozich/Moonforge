//
//  LightingControlling.swift
//  Moonforge
//

import Foundation

/// Публичный контракт управления направлением источника света сцены.
@MainActor
protocol LightingControlling: AnyObject {
    func updateMoon(azimuth: Float, elevation: Float)
}
