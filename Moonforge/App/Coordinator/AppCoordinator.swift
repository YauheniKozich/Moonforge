//
//  AppCoordinator.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import SwiftUI

// MARK: - App Coordinator

/// Main coordinator for app flow
@MainActor
final class AppCoordinator: Coordinator {
    private let container: DIContainer
    let navigationState: NavigationState
    private lazy var sceneViewModel: SceneViewModel? = {
        guard let renderer = container.makeRenderer() else { return nil }
        return container.makeSceneViewModel(renderer: renderer)
    }()
    private lazy var settingsViewModel: SettingsViewModel = {
        let viewModel = SettingsViewModel(settingsService: container.settingsService)
        viewModel.onNavigateToAbout = { [weak self] in
            self?.navigateToAbout()
        }
        return viewModel
    }()

    init(container: DIContainer) {
        self.container = container
        self.navigationState = NavigationState()
    }

    func start() {
        logger.log("App coordinator started", level: .info)
    }

    // MARK: - Factory Methods

    @ViewBuilder
    func makeRootView() -> some View {
        if let sceneViewModel {
            AppRootView(
                coordinator: self,
                sceneViewModel: sceneViewModel,
                settingsViewModel: settingsViewModel,
                aboutViewModelFactory: makeAboutViewModel,
                navigationState: navigationState
            )
        } else {
            Text("Failed to create renderer")
        }
    }

    func makeSettingsViewModel() -> SettingsViewModel {
        settingsViewModel
    }

    func makeAboutViewModel() -> AboutViewModel {
        AboutViewModel()
    }

    // MARK: - Navigation Methods

    func navigateTo(_ destination: NavigationDestination) {
        navigationState.push(destination)
    }

    func navigateToSettings() {
        navigateTo(.settings)
    }

    func navigateToAbout() {
        navigateTo(.about)
    }

    // MARK: - Private Properties

    private var logger: Logger {
        container.logger
    }

    // MARK: - Error Handling

    func handle(_ error: Error) {
        let appError = AppError.from(error)

        logger.log("Error: \(appError.errorDescription ?? "Unknown")", level: .error)

        // SceneView owns the retry action for setup failures.
        if case .rendererSetupFailed = appError { return }
        if appError.isRecoverable {
            navigationState.push(.error(appError.errorDescription ?? String(localized: "Unknown error")))
        } else {
            logger.log("Fatal error: \(appError)", level: .error)
        }
    }
}

// MARK: - Error Handler

extension AppCoordinator: ErrorHandler {}
