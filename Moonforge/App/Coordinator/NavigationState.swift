//
//  NavigationState.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import SwiftUI

// MARK: - Navigation Destination

/// Type-safe navigation destinations
enum NavigationDestination: Hashable {
    case settings
    case about
    case error(String)  // Use String instead of AppError for Hashable conformance
}

// MARK: - Navigation State

/// State object for managing navigation state
@Observable
final class NavigationState {
    var path = NavigationPath()

    func push(_ destination: NavigationDestination) {
        path.append(destination)
    }

    func pop() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    func popToRoot() {
        path = NavigationPath()
    }

    func canPop() -> Bool {
        !path.isEmpty
    }
}
