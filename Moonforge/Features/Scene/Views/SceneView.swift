//
//  SceneView.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 20.10.25.
//  Refactored by Yauheni Kozich on 17.03.26.
//

import SwiftUI
import MetalKit

// MARK: - Cube View

/// UI for configuring cube gesture sensitivity
struct SceneView: View {
    var viewModel: SceneViewModel
    var targetFrameRate: Int
    var isScenePresented: Bool
    var onOpenSettings: (() -> Void)?
    var onError: ((Error) -> Void)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var isDebugPanelVisible = false
    private static let panelDetent = PresentationDetent.height(360)

    private var isSceneActive: Bool {
        scenePhase == .active && isScenePresented
    }

    init(
        viewModel: SceneViewModel,
        targetFrameRate: Int = Settings.default.targetFrameRate,
        isScenePresented: Bool = true,
        onOpenSettings: (() -> Void)? = nil,
        onError: ((Error) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.targetFrameRate = targetFrameRate
        self.isScenePresented = isScenePresented
        self.onOpenSettings = onOpenSettings
        self.onError = onError
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { _ in
                ZStack(alignment: .center) {
                    SceneMetalView(
                        renderer: viewModel.renderer,
                        sensitivity: .init(
                            rotation: validatedFloat(viewModel.rotationSensitivity)
                        ),
                        preferredFramesPerSecond: targetFrameRate,
                        isPaused: !isSceneActive,
                        setupAttempt: viewModel.setupAttempt,
                        onError: { error in
                            let failure = viewModel.reportSetupFailure(error)
                            onError?(failure)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .ignoresSafeArea(.container)
                    .background(Color(UIColor.systemBackground).ignoresSafeArea())
                    .accessibilityLabel(Text("3D Model View"))

                    if viewModel.isLoading {
                        ProgressView("Loading scene…")
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .accessibilityLabel("Loading scene")
                    }

                    if let error = viewModel.errorMessage {
                        ErrorOverlayView(
                            message: error,
                            onRetry: viewModel.retry
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    VStack {
                        HStack {
                            fpsBadge
                            Spacer()
                            if let onOpenSettings {
                                Button {
                                    isDebugPanelVisible = false
                                    onOpenSettings()
                                } label: {
                                    Image(systemName: "gearshape")
                                        .padding()
                                        .background(Color.black.opacity(0.6))
                                        .foregroundStyle(.white)
                                        .clipShape(Circle())
                                }
                                .accessibilityLabel("Open settings")
                            }
                            Button {
                                isDebugPanelVisible.toggle()
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .padding()
                                    .background(Color.black.opacity(0.6))
                                    .foregroundStyle(.white)
                                    .clipShape(Circle())
                            }
                            .accessibilityLabel("Toggle render debug panel")
                            .accessibilityValue(isDebugPanelVisible ? "shown" : "hidden")
                        }
                        .padding()
                        Spacer()
                    }
                )
                .sheet(isPresented: $isDebugPanelVisible) {
                    RenderDebugPanel(
                        fps: viewModel.fps,
                        info: viewModel.debugInfo,
                        availableGeometries: viewModel.availableGeometries,
                        selectedGeometry: viewModel.selectedGeometry,
                        onSelectGeometry: viewModel.selectGeometry,
                        modelTextureEnabled: viewModel.modelTextureEnabled,
                        onToggleModelTexture: viewModel.toggleModelTexture,
                        leadingPadding: 16,
                        topPadding: 12,
                        contentLeadingPadding: 4
                    )
                    .presentationDetents([Self.panelDetent, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: Self.panelDetent))
                }
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .navigationTitle("Moonforge")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(true)
        .onDisappear {
            viewModel.stopDebugPolling()
        }
        .onChange(of: isScenePresented) { _, isPresented in
            if !isPresented { isDebugPanelVisible = false }
        }
        .onChange(of: isDebugPanelVisible) { _, isVisible in
            if isVisible, isSceneActive {
                viewModel.startDebugPolling()
            } else {
                viewModel.stopDebugPolling()
            }
        }
        .onChange(of: isSceneActive) { _, isActive in
            viewModel.handleSceneActivityChange(
                isActive: isActive,
                isDebugPanelVisible: isDebugPanelVisible
            )
        }
    }

    private var fpsBadge: some View {
        let formattedFPS = viewModel.fps.map { String(format: "%.1f", $0) } ?? "--"
        return Text("\(formattedFPS) FPS")
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.6), in: Capsule())
            .allowsHitTesting(false)
            .accessibilityLabel("Frames per second")
            .accessibilityValue(viewModel.fps.map { "\(Int($0.rounded())) FPS" } ?? "Measuring")
    }

    private func validatedFloat(_ value: Double) -> Float {
        Float(value.clamped(to: 0.0000001...0.1))
    }
}

// MARK: - Previews

#Preview("Scene") {
    let container = DIContainer()
    guard let renderer = container.makeRenderer() else {
        return Text("Failed to create renderer")
    }
    let viewModel = container.makeSceneViewModel(renderer: renderer)
    return SceneView(viewModel: viewModel)
}
