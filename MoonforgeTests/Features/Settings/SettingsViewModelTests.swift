//
//  SettingsViewModelTests.swift
//  MoonforgeTests
//
//  Created by Yauheni Kozich on 19.03.26.
//

import Foundation
import SwiftUI
import Testing
@testable import Moonforge

@Suite
struct SettingsViewModelTests {
    @Test
    func testLoadsInitialSettings() {
        let service = InMemorySettingsService(
            initial: Settings(appearance: .dark, targetFrameRate: 30)
        )

        let viewModel = SettingsViewModel(settingsService: service)

        #expect(viewModel.appearance == .dark)
        #expect(viewModel.targetFrameRate == 30)
    }

    @Test
    func testOnlyChangesToValidatedValuesAreSaved() {
        let service = InMemorySettingsService()
        let viewModel = SettingsViewModel(settingsService: service)
        var saves: [Settings] = []
        service.onSave = { saves.append($0) }
        viewModel.rotationSensitivity = 1
        viewModel.rotationSensitivity = 2
        viewModel.targetFrameRate = 999
        #expect(saves.count == 1)
        #expect(saves.first?.rotationSensitivity == Settings.rotationSensitivityRange.upperBound)
        viewModel.targetFrameRate = 30
        viewModel.targetFrameRate = 999
        #expect(saves.count == 3)
        #expect(saves.last?.targetFrameRate == Settings.default.targetFrameRate)
    }

    @Test
    func testAutoSavesOnChange() async {
        let service = InMemorySettingsService(
            initial: Settings(appearance: .light, targetFrameRate: 60)
        )
        await confirmation("Auto-save triggered") { confirm in
            service.onSave = { _ in
                confirm()
            }

            let viewModel = SettingsViewModel(settingsService: service)
            viewModel.targetFrameRate = 120
        }

        let saved = service.load()
        #expect(saved.targetFrameRate == 120)
        #expect(saved.appearance == .light)
    }

    @Test
    func testLoadSettingsDoesNotTriggerSave() {
        let service = InMemorySettingsService(
            initial: Settings(appearance: .dark, targetFrameRate: 30)
        )

        var saveCount = 0
        service.onSave = { _ in
            saveCount += 1
        }

        let viewModel = SettingsViewModel(settingsService: service)
        viewModel.loadSettings()

        #expect(saveCount == 0)
        #expect(viewModel.appearance == .dark)
        #expect(viewModel.targetFrameRate == 30)
    }

    @Test
    func testInvalidFrameRateFallsBackToDefault() {
        let service = InMemorySettingsService(
            initial: Settings(appearance: .system, targetFrameRate: 999)
        )

        let viewModel = SettingsViewModel(settingsService: service)

        #expect(viewModel.targetFrameRate == Settings.default.targetFrameRate)
    }

    @Test
    func testAppAppearanceColorSchemeMapping() {
        #expect(AppAppearance.system.colorScheme == nil)
        #expect(AppAppearance.light.colorScheme == .light)
        #expect(AppAppearance.dark.colorScheme == .dark)
    }

    @Test
    func testLegacyDarkModePreferenceMigratesToAppearance() throws {
        let suiteName = "SettingsViewModelTests.migration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = UserDefaultsSettingsService(userDefaults: defaults)
        #expect(service.load().appearance == .system)

        defaults.set(true, forKey: "isDarkModeEnabled")
        #expect(service.load().appearance == .dark)

        defaults.set(false, forKey: "isDarkModeEnabled")
        #expect(service.load().appearance == .light)

        service.save(Settings(appearance: .system, targetFrameRate: 60))
        #expect(defaults.object(forKey: "isDarkModeEnabled") == nil)
        #expect(service.load().appearance == .system)
    }

    @Test
    func testRotationSensitivityClampsAndPersists() throws {
        let suiteName = "SettingsViewModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = UserDefaultsSettingsService(userDefaults: defaults)
        let viewModel = SettingsViewModel(settingsService: service)
        #expect(abs(viewModel.rotationSensitivity - Settings.default.rotationSensitivity) <= 0.000001)

        viewModel.rotationSensitivity = 0.012
        #expect(abs(service.load().rotationSensitivity - 0.012) <= 0.000001)

        viewModel.rotationSensitivity = 10.0
        #expect(abs(viewModel.rotationSensitivity - Settings.rotationSensitivityRange.upperBound) <= 0.000001)

        viewModel.rotationSensitivity = -1.0
        #expect(abs(viewModel.rotationSensitivity - Settings.rotationSensitivityRange.lowerBound) <= 0.000001)
    }
}
