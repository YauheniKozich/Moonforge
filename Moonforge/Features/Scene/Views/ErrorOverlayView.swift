//
//  ErrorOverlayView.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import SwiftUI

// MARK: - Error Overlay View

/// Переиспользуемый view для отображения ошибок
struct ErrorOverlayView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.red)
                .accessibilityHidden(true)

            Text("Error")
                .font(.title)
                .foregroundStyle(.red)

            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button(action: onRetry) {
                Text("Retry")
                    .font(.headline)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44) // HIG compliance
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(radius: 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error: \(message)")
        .accessibilityHint("Double tap to retry")
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }
}

// MARK: - Previews

#Preview("Error Overlay") {
    ErrorOverlayView(message: "Something went wrong") {
    }
    .frame(maxWidth: 300, maxHeight: 300)
}
