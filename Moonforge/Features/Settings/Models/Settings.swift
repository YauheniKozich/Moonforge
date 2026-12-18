//
//  Settings.swift
//  Moonforge
//
//  Created by Codex on 19.03.26.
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

    var appearance: AppAppearance
    var targetFrameRate: Int
    var rotationSensitivity: Double

    init(
        appearance: AppAppearance = .system,
        targetFrameRate: Int = 60,
        rotationSensitivity: Double = 0.005
    ) {
        self.appearance = appearance
        self.targetFrameRate = targetFrameRate
        self.rotationSensitivity = rotationSensitivity
    }

    static let `default` = Settings(
        appearance: .system,
        targetFrameRate: 60,
        rotationSensitivity: 0.005
    )
}
