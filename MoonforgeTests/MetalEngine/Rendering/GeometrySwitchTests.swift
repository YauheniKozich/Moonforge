@preconcurrency import MetalKit
import Testing
@testable import Moonforge

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
@MainActor
struct GeometrySwitchTests {
    private func makeScene() throws -> (SceneRenderer, MTKView) {
        let device = try requireTestMetalDevice()
        let queue = try #require(device.makeCommandQueue())
        let renderer = SceneRenderer(commandQueue: queue, logger: TestMetalLogger(), configuration: .default)
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        view.depthStencilPixelFormat = .depth32Float
        try renderer.setup(metalView: view)
        renderer.registerGeometry(name: "cube") { try CubeGeometry(device: $0) }
        return (renderer, view)
    }

    @Test
    func allSwitchesRestorePedestalFraming() async throws {
        let (renderer, view) = try makeScene()
        defer { renderer.cleanup(); withExtendedLifetime(view) {} }
        renderer.switchGeometry(to: try CubeGeometry(device: #require(view.device)))
        try #require(renderer.geometrySwitchError == nil)
        let camera = renderer.cameraComponent
        let expected = camera.computeViewMatrix()
        #expect(camera.getStateSnapshot().pan.y == MetalConfiguration.Scene.pedestalFramePanY)

        renderer.pan(deltaX: 20, deltaY: 10)
        renderer.switchGeometry(named: "cube")
        #expect(renderer.currentGeometryName == "cube")
        #expect(camera.computeViewMatrix() == expected)

        renderer.orbit(deltaX: 30, deltaY: 10)
        renderer.applyPinch(scale: 1.5)
        try await renderer.switchGeometryAsync(named: "cube")
        #expect(camera.computeViewMatrix() == expected)
        renderer.resetCamera()
        #expect(camera.computeViewMatrix() == expected)
    }

    @Test
    func failureAndCancellationPreserveCameraAndSelection() async throws {
        let (renderer, view) = try makeScene()
        defer { renderer.cleanup(); withExtendedLifetime(view) {} }
        renderer.switchGeometry(named: "cube")
        renderer.pan(deltaX: 30, deltaY: 40)
        let previous = renderer.cameraComponent.computeViewMatrix()
        renderer.switchGeometry(named: "missing")
        #expect(renderer.geometrySwitchError != nil)
        #expect(renderer.cameraComponent.computeViewMatrix() == previous)

        renderer.registerGeometryAsync(name: "cancelled") { _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) {
            try await renderer.switchGeometryAsync(named: "cancelled")
        }
        #expect(renderer.currentGeometryName == "cube")
        #expect(renderer.cameraComponent.computeViewMatrix() == previous)
    }
}
