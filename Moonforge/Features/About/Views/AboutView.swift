//
//  AboutView.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import SwiftUI

// MARK: - About View

/// About screen - app information
struct AboutView: View {
    var viewModel: AboutViewModel

    init(viewModel: AboutViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        List {
            Section("Application") {
                LabeledContent("Name", value: viewModel.appName)
                LabeledContent("Version", value: viewModel.appVersion)
                LabeledContent("Build", value: viewModel.appBuild)
            }

            Section("Technology") {
                LabeledContent("Framework", value: "Metal + SwiftUI")
                LabeledContent("Minimum iOS", value: "iOS 18.0+")
            }

            if let repositoryURL = URL(string: "https://github.com/YauheniKozich/Moonforge") {
                Section("Developer") {
                    Link("GitHub Repository", destination: repositoryURL)
                        .accessibilityLabel("GitHub Repository")
                        .accessibilityHint("Opens GitHub in browser")
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Previews

#Preview("About") {
    AboutView(viewModel: AboutViewModel())
}
