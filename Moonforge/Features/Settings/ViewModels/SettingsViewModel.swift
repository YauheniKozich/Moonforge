//
//  SettingsViewModel.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import Foundation
import Observation

// MARK: - Settings View Model

/// ViewModel для экрана настроек
@Observable
final class SettingsViewModel {
    // MARK: - Properties

    var appearance: AppAppearance {
        didSet {
            guard !isApplyingStoredSettings, oldValue != appearance else { return }
            saveSettings()
        }
    }
    
    private var storedFrameRate: Int
    var targetFrameRate: Int {
        get { storedFrameRate }
        set {
            let value = Self.validatedFrameRate(newValue)
            guard value != storedFrameRate else { return }
            storedFrameRate = value
            if !isApplyingStoredSettings { saveSettings() }
        }
    }

    private var storedSensitivity: Double
    var rotationSensitivity: Double {
        get { storedSensitivity }
        set {
            let value = Self.validatedSensitivity(newValue)
            guard value != storedSensitivity else { return }
            storedSensitivity = value
            if !isApplyingStoredSettings { saveSettings() }
        }
    }

    // MARK: - Configuration

    static let supportedFrameRates = [30, 60, 120]
    var availableFrameRates: [Int] { Self.supportedFrameRates }
    private let settingsService: SettingsService
    private var isApplyingStoredSettings = false

    // MARK: - Callbacks

    var onNavigateToAbout: (() -> Void)?

    // MARK: - Initialization

    init(settingsService: SettingsService) {
        self.settingsService = settingsService
        let settings = settingsService.load()
        self.appearance = settings.appearance
        self.storedFrameRate = Self.validatedFrameRate(settings.targetFrameRate)
        self.storedSensitivity = Self.validatedSensitivity(settings.rotationSensitivity)
    }

    // MARK: - Settings Management

    func loadSettings() {
        let settings = settingsService.load()
        isApplyingStoredSettings = true
        appearance = settings.appearance
        targetFrameRate = settings.targetFrameRate
        rotationSensitivity = settings.rotationSensitivity
        isApplyingStoredSettings = false
    }

    func saveSettings() {
        let settings = Settings(
            appearance: appearance,
            targetFrameRate: targetFrameRate,
            rotationSensitivity: rotationSensitivity
        )
        settingsService.save(settings)
    }

    // MARK: - Navigation

    func navigateToAbout() {
        onNavigateToAbout?()
    }

    // MARK: - Validation

    private static func validatedFrameRate(_ frameRate: Int) -> Int {
        guard supportedFrameRates.contains(frameRate) else {
            return Settings.default.targetFrameRate
        }

        return frameRate
    }

    private static func validatedSensitivity(_ sensitivity: Double) -> Double {
        guard sensitivity.isFinite else {
            return Settings.default.rotationSensitivity
        }
        return sensitivity.clamped(to: Settings.rotationSensitivityRange)
    }
}
