//
//  SettingsService.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 19.03.26.
//

import Foundation

// MARK: - Settings Service Protocol

protocol SettingsService: AnyObject {
    func load() -> Settings
    func save(_ settings: Settings)
}

// MARK: - UserDefaults Settings Service

final class UserDefaultsSettingsService: SettingsService {
    private struct Keys {
        static let appearance = "appearance"
        static let legacyDarkModeEnabled = "isDarkModeEnabled"
        static let targetFrameRate = "targetFrameRate"
        static let rotationSensitivity = "rotationSensitivity"
        static let moonAzimuth = "moonAzimuth"
        static let moonElevation = "moonElevation"
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func load() -> Settings {
        let appearance: AppAppearance
        if let rawAppearance = userDefaults.string(forKey: Keys.appearance),
           let parsed = AppAppearance(rawValue: rawAppearance) {
            appearance = parsed
        } else if let legacyDarkMode = userDefaults.object(forKey: Keys.legacyDarkModeEnabled) as? Bool {
            appearance = legacyDarkMode ? .dark : .light
        } else {
            appearance = Settings.default.appearance
        }

        let targetFrameRate = userDefaults.object(forKey: Keys.targetFrameRate) as? Int ?? Settings.default.targetFrameRate
        let rotationSensitivity = userDefaults.object(forKey: Keys.rotationSensitivity) as? Double ?? Settings.default.rotationSensitivity
        let moonAzimuth = userDefaults.object(forKey: Keys.moonAzimuth) as? Double ?? Settings.default.moonAzimuth
        let moonElevation = userDefaults.object(forKey: Keys.moonElevation) as? Double ?? Settings.default.moonElevation
        return Settings(
            appearance: appearance,
            targetFrameRate: targetFrameRate,
            rotationSensitivity: rotationSensitivity,
            moonAzimuth: moonAzimuth,
            moonElevation: moonElevation
        )
    }

    func save(_ settings: Settings) {
        userDefaults.set(settings.appearance.rawValue, forKey: Keys.appearance)
        userDefaults.removeObject(forKey: Keys.legacyDarkModeEnabled)
        userDefaults.set(settings.targetFrameRate, forKey: Keys.targetFrameRate)
        userDefaults.set(settings.rotationSensitivity, forKey: Keys.rotationSensitivity)
        userDefaults.set(settings.moonAzimuth, forKey: Keys.moonAzimuth)
        userDefaults.set(settings.moonElevation, forKey: Keys.moonElevation)
    }
}

// MARK: - In-Memory Settings Service

final class InMemorySettingsService: SettingsService {
    private var settings: Settings
    var onSave: ((Settings) -> Void)?

    init(initial: Settings = .default) {
        self.settings = initial
    }

    func load() -> Settings {
        settings
    }

    func save(_ settings: Settings) {
        self.settings = settings
        onSave?(settings)
    }
}
