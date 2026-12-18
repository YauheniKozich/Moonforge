//
//  MoonforgeApp.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 29.10.24.
//

import SwiftUI

@main
struct MoonforgeApp: App {
    private let appState = AppState()

    var body: some Scene {
        WindowGroup {
            appState.makeRootView()
        }
    }
}

// MARK: - App State

/// Manages app initialization and state
@MainActor
private final class AppState {
    private let container: DIContainer
    private let coordinator: AppCoordinator

    init() {
        self.container = DIContainer()
        self.coordinator = AppCoordinator(container: container)
        self.coordinator.start()
    }

    @ViewBuilder
    func makeRootView() -> some View {
        coordinator.makeRootView()
    }
}
