//
//  AppRootView.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 21.03.26.
//

import SwiftUI

@MainActor
struct AppRootView: View {
    let coordinator: AppCoordinator
    let sceneViewModel: SceneViewModel
    let settingsViewModel: SettingsViewModel
    let aboutViewModelFactory: () -> AboutViewModel

    @Bindable var navigationState: NavigationState

    var body: some View {
        NavigationStack(path: $navigationState.path) {
            SceneView(
                viewModel: sceneViewModel,
                targetFrameRate: settingsViewModel.targetFrameRate,
                isScenePresented: navigationState.path.isEmpty,
                onOpenSettings: coordinator.navigateToSettings,
                onError: coordinator.handle
            )
            .navigationDestination(for: NavigationDestination.self) { destination in
                switch destination {
                case .settings:
                    SettingsView(viewModel: settingsViewModel)
                        .toolbar(.visible, for: .navigationBar)
                        .statusBarHidden(false)

                case .about:
                    AboutView(viewModel: aboutViewModelFactory())
                        .toolbar(.visible, for: .navigationBar)
                        .statusBarHidden(false)

                case .error(let message):
                    RecoverableErrorView(message: message)
                        .toolbar(.visible, for: .navigationBar)
                        .statusBarHidden(false)
                }
            }
        }
        .preferredColorScheme(settingsViewModel.appearance.colorScheme)
        .onChange(of: settingsViewModel.rotationSensitivity, initial: true) { _, newValue in
            sceneViewModel.updateRotationSensitivity(newValue)
        }
        .onChange(of: settingsViewModel.moonAzimuth, initial: true) { _, newValue in
            sceneViewModel.updateMoon(azimuth: newValue, elevation: settingsViewModel.moonElevation)
        }
        .onChange(of: settingsViewModel.moonElevation, initial: true) { _, newValue in
            sceneViewModel.updateMoon(azimuth: settingsViewModel.moonAzimuth, elevation: newValue)
        }
    }
}

private struct RecoverableErrorView: View {
    let message: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Something went wrong")
                .font(.title2.weight(.semibold))

            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            Button("Go Back") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .navigationTitle("Error")
        .navigationBarTitleDisplayMode(.inline)
    }
}
