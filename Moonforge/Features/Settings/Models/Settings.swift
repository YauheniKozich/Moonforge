//
//  Settings.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 19.03.26.
//

import Foundation
import SwiftUI

// MARK: - App Appearance

enum AppAppearance: String, CaseIterable, Codable, Sendable {
    case system
    case light
    case dark

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

// MARK: - Settings Model

struct Settings: Equatable {
    static let rotationSensitivityRange: ClosedRange<Double> = 0.000001...0.1
    static let uiRotationSensitivityRange: ClosedRange<Double> = 0.001...0.015
    static let uiRotationSensitivityStep: Double = 0.0005
    static let moonAzimuthRange: ClosedRange<Double> = 0...(Double.pi * 2)
    static let moonAzimuthStep: Double = 0.05
    static let moonElevationRange: ClosedRange<Double> = 0.15...1.45
    static let moonElevationStep: Double = 0.02

    var appearance: AppAppearance
    var targetFrameRate: Int
    var rotationSensitivity: Double
    var moonAzimuth: Double
    var moonElevation: Double

    init(
        appearance: AppAppearance = .system,
        targetFrameRate: Int = 60,
        rotationSensitivity: Double = 0.005,
        moonAzimuth: Double = Double(MetalConfiguration.Moon.azimuth),
        moonElevation: Double = Double(MetalConfiguration.Moon.elevation)
    ) {
        self.appearance = appearance
        self.targetFrameRate = targetFrameRate
        self.rotationSensitivity = rotationSensitivity
        self.moonAzimuth = moonAzimuth
        self.moonElevation = moonElevation
    }

    static let `default` = Settings(
        appearance: .system,
        targetFrameRate: 60,
        rotationSensitivity: 0.005,
        moonAzimuth: Double(MetalConfiguration.Moon.azimuth),
        moonElevation: Double(MetalConfiguration.Moon.elevation)
    )
}
