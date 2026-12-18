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
}

// MARK: - Previews

#Preview("Settings") {
    SettingsView(
        viewModel: SettingsViewModel(
            settingsService: InMemorySettingsService()
        )
    )
}
