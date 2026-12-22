//
//  SceneMetalView.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 29.10.24.
//  Refactored by Yauheni Kozich on 21.03.26.
//

import SwiftUI
import MetalKit
import UIKit

// MARK: - Scene Metal View

struct SceneMetalView: UIViewRepresentable {
    struct Sensitivity {
        var rotation: Float = 0.005
    }

    private let renderer: MetalRenderable
    private let sensitivity: Sensitivity
    private let preferredFramesPerSecond: Int
    private let isPaused: Bool
    private let setupAttempt: Int
    private let onError: ((Error) -> Void)?

    init(
        renderer: MetalRenderable,
        sensitivity: Sensitivity = Sensitivity(),
        preferredFramesPerSecond: Int = Settings.default.targetFrameRate,
        isPaused: Bool = false,
        setupAttempt: Int = 0,
        onError: ((Error) -> Void)? = nil
    ) {
        self.renderer = renderer
        self.sensitivity = sensitivity
        self.preferredFramesPerSecond = preferredFramesPerSecond
        self.isPaused = isPaused
        self.setupAttempt = setupAttempt
        self.onError = onError
    }

    func makeCoordinator() -> GestureCoordinator {
        GestureCoordinator(
            sensitivity: sensitivity,
            onError: onError
        )
    }

    func makeUIView(context: Context) -> UIView {
        let containerView = UIView(frame: .zero)
        containerView.backgroundColor = .clear

        let metalView = MTKView(frame: .zero, device: renderer.device)
        metalView.translatesAutoresizingMaskIntoConstraints = false
        configure(metalView)
        context.coordinator.setup(renderer: renderer, mtkView: metalView, attempt: setupAttempt)
        context.coordinator.attach(metalView: metalView)

        metalView.isAccessibilityElement = true
        metalView.accessibilityLabel = String(localized: "3D Scene")
        metalView.accessibilityHint = String(localized: "Drag to orbit camera, pinch to zoom")
        metalView.accessibilityValue = String(localized: "3D object visualization")

        let interactionView = InteractionCaptureView(frame: .zero)
        interactionView.translatesAutoresizingMaskIntoConstraints = false
        interactionView.backgroundColor = .clear
        interactionView.isOpaque = false
        interactionView.isMultipleTouchEnabled = true

        let panGesture = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(GestureCoordinator.handlePan(_:))
        )
        panGesture.minimumNumberOfTouches = 1
        panGesture.maximumNumberOfTouches = 1
        panGesture.cancelsTouchesInView = false
        panGesture.delegate = context.coordinator
        interactionView.addGestureRecognizer(panGesture)

        let pinchGesture = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(GestureCoordinator.handlePinch(_:))
        )
        pinchGesture.cancelsTouchesInView = false
        pinchGesture.delegate = context.coordinator
        interactionView.addGestureRecognizer(pinchGesture)

        containerView.addSubview(metalView)
        containerView.addSubview(interactionView)

        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            metalView.topAnchor.constraint(equalTo: containerView.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            interactionView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            interactionView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            interactionView.topAnchor.constraint(equalTo: containerView.topAnchor),
            interactionView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
        ])

        context.coordinator.attach(interactionView: interactionView)

        return containerView
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let metalView = context.coordinator.metalView else { return }

        let traitScale = uiView.traitCollection.displayScale
        let nativeScale = uiView.window?.screen.nativeScale
            ?? (traitScale > 0 ? traitScale : metalView.contentScaleFactor)
        if nativeScale > 0, metalView.contentScaleFactor != nativeScale {
            metalView.contentScaleFactor = nativeScale
        }
        let size = uiView.bounds.size
        if size.width > 0, size.height > 0 {
            // Offscreen attachments are sized before the drawable is acquired.
            let drawableSize = CGSize(
                width: (size.width * nativeScale).rounded(),
                height: (size.height * nativeScale).rounded()
            )
            if metalView.drawableSize != drawableSize {
                metalView.drawableSize = drawableSize
            }
        }

        if metalView.preferredFramesPerSecond != preferredFramesPerSecond {
            metalView.preferredFramesPerSecond = preferredFramesPerSecond
        }

        if metalView.isPaused != isPaused {
            if !isPaused {
                renderer.resetTiming()
            }
            metalView.isPaused = isPaused
        }

        context.coordinator.sensitivity = sensitivity
        context.coordinator.setup(renderer: renderer, mtkView: metalView, attempt: setupAttempt)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: GestureCoordinator) {
        coordinator.metalView?.delegate = nil
        coordinator.cleanup()
    }

    private func configure(_ view: MTKView) {
        view.isMultipleTouchEnabled = true
        let clear = MetalConfiguration.Scene.clearColor
        view.clearColor = MTLClearColorMake(clear.red, clear.green, clear.blue, clear.alpha)
        let supportsEDR = (view.window?.screen.potentialEDRHeadroom ?? UIScreen.main.potentialEDRHeadroom) > 1.0
        if supportsEDR, let metalLayer = view.layer as? CAMetalLayer {
            view.colorPixelFormat = .rgba16Float
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        } else {
            view.colorPixelFormat = .bgra8Unorm_srgb
        }
        // Bloom composites the resolved HDR scene directly into the drawable.
        view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.preferredFramesPerSecond = preferredFramesPerSecond
        view.isPaused = isPaused
        view.enableSetNeedsDisplay = false
        view.contentMode = .scaleAspectFill
    }
}

// MARK: - Gesture Coordinator

@MainActor
final class GestureCoordinator: NSObject, UIGestureRecognizerDelegate {
    var sensitivity: SceneMetalView.Sensitivity
    weak var metalView: MTKView?
    weak var interactionView: InteractionCaptureView?

    private weak var renderer: MetalRenderable?
    // MTKView holds its delegate weakly. Keep the rendering bridge alive until cleanup.
    private var renderingBridge: MTKViewDelegate?
    private let onError: ((Error) -> Void)?

    init(
        sensitivity: SceneMetalView.Sensitivity,
        onError: ((Error) -> Void)?
    ) {
        self.sensitivity = sensitivity
        self.onError = onError
    }

    private var lastSetupAttempt: Int?

    func setup(renderer: MetalRenderable, mtkView: MTKView, attempt: Int) {
        guard lastSetupAttempt != attempt else { return }
        lastSetupAttempt = attempt
        self.renderer = renderer

        do {
            try renderer.setup(metalView: mtkView)

            if let viewRenderer = renderer as? any MetalViewRendering {
                let delegate = viewRenderer.makeViewDelegate()
                mtkView.delegate = delegate
                renderingBridge = delegate
            }
        } catch {
            // Defer observation changes until SwiftUI has finished updating the view.
            Task { @MainActor [weak self] in
                guard let self, lastSetupAttempt == attempt else { return }
                onError?(error)
            }
        }
    }

    func attach(metalView: MTKView) {
        self.metalView = metalView
    }

    func attach(interactionView: InteractionCaptureView) {
        self.interactionView = interactionView
    }

    func cleanup() {
        lastSetupAttempt = nil
        renderer?.cleanup()
        renderer = nil
        metalView = nil
        interactionView = nil
        renderingBridge = nil
    }

    @objc
    func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let renderer else { return }

        let translation = gesture.translation(in: gesture.view)

        guard gesture.state == .changed else {
            if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                gesture.setTranslation(.zero, in: gesture.view)
            }
            return
        }

#if targetEnvironment(simulator)
        if interactionView?.isShiftPressed == true,
           let cameraController = renderer as? CameraControlling {
            let deltaY = Float(translation.y)
            let scale = exp(deltaY * 0.01)
            cameraController.applyPinch(scale: scale)
            gesture.setTranslation(.zero, in: gesture.view)
            return
        }
#endif

        guard let cameraController = renderer as? CameraControlling else { return }
        let deltaX = Float(translation.x) * sensitivity.rotation
        let deltaY = Float(translation.y) * sensitivity.rotation
        cameraController.orbit(
            deltaX: deltaX / MetalConfiguration.Camera.orbitSensitivity,
            deltaY: deltaY / MetalConfiguration.Camera.orbitSensitivity
        )
        gesture.setTranslation(.zero, in: gesture.view)
    }

    @objc
    func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let renderer, let cameraController = renderer as? CameraControlling else { return }

        switch gesture.state {
        case .changed:
            let scale = max(0.01, Float(gesture.scale))
            cameraController.applyPinch(scale: scale)
            gesture.scale = 1.0

        case .ended, .cancelled, .failed:
            gesture.scale = 1.0

        default:
            break
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

final class InteractionCaptureView: UIView {
#if targetEnvironment(simulator)
    private var pressedShiftKeys: Set<UIKeyboardHIDUsage> = []
    var isShiftPressed: Bool { !pressedShiftKeys.isEmpty }

    override var canBecomeFirstResponder: Bool {
        true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            becomeFirstResponder()
        } else {
            pressedShiftKeys.removeAll()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        updateModifierState(from: presses, isPressed: true)
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        updateModifierState(from: presses, isPressed: false)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        updateModifierState(from: presses, isPressed: false)
        super.pressesCancelled(presses, with: event)
    }

    private func updateModifierState(from presses: Set<UIPress>, isPressed: Bool) {
        for press in presses {
            guard let key = press.key else { continue }
            if key.keyCode == .keyboardLeftShift || key.keyCode == .keyboardRightShift {
                if isPressed {
                    pressedShiftKeys.insert(key.keyCode)
                } else {
                    pressedShiftKeys.remove(key.keyCode)
                }
            }
        }
    }
#endif
}
