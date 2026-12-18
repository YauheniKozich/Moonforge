//
//  Coordinator.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import Foundation

// MARK: - Coordinator Protocol

/// Base protocol for navigation coordinators
@MainActor
protocol Coordinator: AnyObject {
    func start()
    func navigateTo(_ destination: NavigationDestination)
}
