//
//  SettingsView.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import SwiftUI

// MARK: - Settings View

/// Settings screen - app configuration
struct SettingsView: View {
    @Bindable var viewModel: SettingsViewModel

    init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $viewModel.appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Appearance theme")
                .accessibilityHint("Choose system, light, or dark appearance")
            }

            Section("Performance") {
                Picker("Frame Rate", selection: $viewModel.targetFrameRate) {
                    ForEach(viewModel.availableFrameRates, id: \.self) { frameRate in
                        Text("\(frameRate) FPS").tag(frameRate)
                    }
                }
                .accessibilityLabel("Target Frame Rate")
                .accessibilityHint("Select maximum frame rate for rendering")
            }

            Section("Camera") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Orbit Sensitivity")
                        Spacer()
                        Text("\(sensitivityMultiplier, format: .number.precision(.fractionLength(1)))x")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.rotationSensitivity.clamped(to: Settings.uiRotationSensitivityRange) },
                            set: { viewModel.rotationSensitivity = $0 }
                        ),
                        in: Settings.uiRotationSensitivityRange,
                        step: Settings.uiRotationSensitivityStep
                    )
                    .accessibilityLabel("Orbit Sensitivity")
                    .accessibilityValue("\(sensitivityMultiplier.formatted(.number.precision(.fractionLength(1))))x")
                }
            }

            Section("Lighting") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Moon Azimuth")
                        Spacer()
                        Text("\(moonAzimuthDegrees)°")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.moonAzimuth.clamped(to: Settings.moonAzimuthRange) },
                            set: { viewModel.moonAzimuth = $0 }
                        ),
                        in: Settings.moonAzimuthRange,
                        step: Settings.moonAzimuthStep
                    )
                    .accessibilityLabel("Moon Azimuth")
                    .accessibilityValue("\(moonAzimuthDegrees)°")
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Moon Elevation")
                        Spacer()
                        Text("\(moonElevationDegrees)°")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { viewModel.moonElevation.clamped(to: Settings.moonElevationRange) },
                            set: { viewModel.moonElevation = $0 }
                        ),
                        in: Settings.moonElevationRange,
                        step: Settings.moonElevationStep
                    )
                    .accessibilityLabel("Moon Elevation")
                    .accessibilityValue("\(moonElevationDegrees)°")
                }

                Button("Reset Lighting") {
                    viewModel.resetMoonLighting()
                }
            }

            Section("About") {
                Button("About Moonforge") {
                    viewModel.navigateToAbout()
                }
                .accessibilityLabel("About Moonforge")
                .accessibilityHint("Learn more about this app")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var sensitivityMultiplier: Double {
        viewModel.rotationSensitivity / Settings.default.rotationSensitivity
    }

    private var moonAzimuthDegrees: Int {
        Int((viewModel.moonAzimuth * 180 / .pi).rounded())
    }

    private var moonElevationDegrees: Int {
        Int((viewModel.moonElevation * 180 / .pi).rounded())
    }
}

// MARK: - Previews

#Preview("Settings") {
    SettingsView(
        viewModel: SettingsViewModel(
            settingsService: InMemorySettingsService()
        )
    )
}
