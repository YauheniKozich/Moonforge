<img src="Moonforge/Assets.xcassets/AppIcon.appiconset/Moonforge.png" width="88" alt="Moonforge" />

# Moonforge

[![CI](https://github.com/YauheniKozich/Moonforge/actions/workflows/ci.yml/badge.svg)](https://github.com/YauheniKozich/Moonforge/actions/workflows/ci.yml) · [Русский](README.md) · **English**

An interactive gothic scene for iOS built with **Metal, MetalFX, SwiftUI and Swift 6**. Orbit the Sorceress, move the moon and watch the shadows and reflections change as rain hits the pedestal.

<table>
  <tr>
    <td align="center">
      <img src="docs/moonforge-portrait.gif" width="240" alt="Moonforge — portrait on iPhone 12" /><br />
      <sub>Portrait · <a href="docs/moonforge-portrait.mp4">full video (MP4, 3.6 MB)</a></sub>
    </td>
    <td align="center">
      <img src="docs/moonforge-landscape.gif" width="440" alt="Moonforge — landscape on iPhone 12" /><br />
      <sub>Landscape · <a href="docs/moonforge-landscape.mp4">full video (MP4, 2.6 MB)</a></sub>
    </td>
  </tr>
</table>

Recorded on an iPhone 12. The clips show rain, cloak drips, puddles and interactive moon lighting.

[Quick start](#quick-start) · [Rendering](#rendering) · [Architecture](#architecture) · [Debug panel](#debug-panel) · [Build and test](#build-and-test)

## Quick start

1. Open `Moonforge.xcodeproj` and select the shared `Moonforge` scheme. Use Xcode 26 or later with the Metal toolchain and a Swift 6.2+ compiler for `@concurrent`. Both targets use Swift 6 language mode.
2. Run on a Metal-capable iOS 18+ device or simulator. Metal tests require an available `MTLDevice`.
3. Drag to orbit and pinch to zoom. In Simulator, Shift-drag vertically to zoom.
4. Open the sliders panel to switch between Sorceress (`usdz`), an icosahedron (`model`) and a procedural cube (`cube`). Use the gear for appearance, frame rate, camera sensitivity and moon lighting.

## Rendering

[SceneView](Moonforge/Features/Scene/Views/SceneView.swift) embeds an `MTKView` in SwiftUI. [SceneRenderer](Moonforge/MetalEngine/Rendering/SceneRenderer.swift) loads the model and environment. The scene combines a cylindrical panorama, stone arches, lanterns, fireflies and a wet pedestal.

- **Depth and lighting.** The environment caches shadow and rain depth maps. The rain system uses depth along the rain direction to locate impacts and the lower edges of the cloak. The shaders draw drips, splashes, wet surfaces, reflected silhouettes, ripples and contact shadows.
- **Geometry.** [GeometryDrawEncoder](Moonforge/MetalEngine/Rendering/Components/GeometryDrawEncoder.swift) separates opaque, alpha-tested and transparent draws. Opaque meshes use back-face culling. Masked geometry can write depth before the color pass. The sky follows opaque geometry.
- **HDR and post-processing.** [BloomPostProcessor](Moonforge/MetalEngine/Rendering/BloomPostProcessor.swift) uses linear `rgba16Float` at 75% of each drawable dimension, with 4× MSAA where supported. MetalFX spatial upscaling runs on supported devices. Four bloom levels feed the final composite with fitted ACES tone mapping.
- **Display.** [SceneMetalView](Moonforge/Integrations/MetalEngine/UI/SceneMetalView.swift) configures extended linear sRGB for EDR displays. The composite uses available headroom for highlights. The SDR path uses a dithered `bgra8Unorm_srgb` drawable.

## Architecture

The app and engine share one Swift module. Directories define logical boundaries.

| Area | Responsibility |
| --- | --- |
| [App](Moonforge/App/) | Entry point, navigation, resources and dependency injection |
| [Features](Moonforge/Features/) | SwiftUI screens, Observation view models and settings |
| [Domain](Moonforge/Domain/) | Scene use cases, service protocols and errors |
| [Integrations](Moonforge/Integrations/MetalEngine/) | Scene registration, adapters, gestures and MetalKit integration |
| [MetalEngine](Moonforge/MetalEngine/) | Rendering, camera, shaders, resources and caches |

[Engine contracts](Moonforge/MetalEngine/Public/) cover geometry, textures, lighting, camera control, rotation, rendering and diagnostics. [SceneServiceAdapter](Moonforge/Integrations/MetalEngine/Adapters/SceneServiceAdapter.swift) connects these protocols to the domain. The [string catalog](Moonforge/App/Resources/Localizable.xcstrings) contains English and Russian UI strings. Debug labels are in English.

### Frame lifecycle and concurrency

`MetalViewDelegate` updates an immutable render snapshot on the main actor. `SnapshotBuilder` combines camera matrices, mesh data, pipelines and textures. A zero-sized drawable invalidates the snapshot. Rendering resumes when the viewport and environment are ready. [FrameRenderer](Moonforge/MetalEngine/Rendering/FrameRenderer.swift) encodes the passes and requests the drawable near the final composite.

Rendering and debug polling pause while the scene is inactive. Each setup starts a new lifecycle generation so delayed cleanup cannot release a newer session's resources. See [thread safety](MetalEngine/THREAD_SAFETY.md).

### Model switching and recovery

Startup and UI selection use `switchGeometryAsync(named:)`. Model and environment preparation use `@concurrent`. After asynchronous pipeline preparation, the renderer checks cancellation, request identity and lifecycle generation. Direct, named and asynchronous switches share `applyGeometry`. Once resources are ready, it commits the selection and resets camera distance and pedestal framing together.

A failed or cancelled switch preserves the current view. Retry repeats a failed manual selection. An initial load or environment failure requires scene setup again. Renderer errors take priority over selection errors.

### Extending the scene

Register a `GeometrySource` factory in [SceneRendererBootstrap](Moonforge/Integrations/MetalEngine/Composition/SceneRendererBootstrap.swift). [GeometryRegistry](Moonforge/MetalEngine/ExtensionPoints/GeometryRegistry.swift) prefers an async factory for async requests and falls back to its synchronous counterpart. Implement [SceneEnvironmentRendering](Moonforge/MetalEngine/Rendering/SceneEnvironmentRendering.swift) and use `attachEnvironment(_:)` to provide another environment. [ShaderTypes.h](Moonforge/MetalEngine/Shaders/Common/ShaderTypes.h) defines shared Swift and Metal layouts.

## Configuration and resources

[MetalConfiguration](Moonforge/MetalEngine/Core/MetalConfiguration.swift) defines camera, rendering, resource and shader parameters.

| Parameter | Value |
| --- | --- |
| Default camera distance / Sorceress | 2.8 / 3.6, clamped to 0.5–5.0 |
| Field of view / clipping planes | π/4, 0.1–100 |
| Shadow / rain depth maps | 2048² / 1024² |
| Raindrops / cloak drips / splashes / fireflies | 1600 / 48 / 360 / 50 |
| Pipeline / texture / geometry cache limits | 128 entries / 64 MiB / 16 models up to 128 MiB |

Model I/O and MetalKit load the bundled OBJ and USDZ files. [USDZArchiveReader](Moonforge/MetalEngine/Resources/Meshes/USDZArchiveReader.swift) reads embedded textures directly. [ModelIOGeometryCache](Moonforge/MetalEngine/Resources/Meshes/ModelIOGeometryCache.swift) shares concurrent work for the same key. Cancelling one caller leaves other waiters intact. Geometry, texture and pipeline caches guard against late results after invalidation.

[Settings](Moonforge/Features/Settings/Models/Settings.swift) defaults to system appearance, 60 FPS and rotation sensitivity 0.005. Choose light or dark mode, 30/60/120 FPS or sensitivity from 0.001 to 0.015. Moon azimuth and elevation controls update lighting and shadows. Reset restores the default angles.

## Debug panel

Open the sliders panel and drag up to expand it. The FPS counter measures frames submitted for presentation. Actual refresh depends on hardware and workload.

| Field | Meaning |
| --- | --- |
| FPS / Session | Submission rate and abbreviated session ID |
| Geometry / Select | Current model and model picker |
| Pipelines / Snapshot / Texture | Cache count and resource readiness |
| Model / Submeshes | Load state, mesh parts and textured parts |
| CamZ / ModelTex | Camera distance and texture toggle. The cube uses vertex colors. |

## Build and test

Run from the repository root in Bash with Python 3 and [SwiftLint](SWIFTLINT.md). The [selector](.github/scripts/simulator.py) prefers a booted iPhone running iOS 18+, then the newest available runtime. [CI](.github/workflows/ci.yml) checks the SDK and compiler, runs strict lint, builds Release and runs Debug tests. Thread Sanitizer runs separately locally.

```bash
set -eo pipefail
destination=$(xcrun simctl list devices available -j | python3 .github/scripts/simulator.py)
xcrun simctl bootstatus "${destination##*=}" -b
args=(-project Moonforge.xcodeproj -scheme Moonforge -destination "$destination")

swiftlint lint --strict --no-cache
xcodebuild "${args[@]}" -configuration Debug build
xcodebuild "${args[@]}" -configuration Release build
xcodebuild "${args[@]}" -configuration Debug -parallel-testing-enabled NO test
xcodebuild "${args[@]}" -configuration Debug -parallel-testing-enabled NO -enableThreadSanitizer YES test
```

[Swift Testing suites](MoonforgeTests/) cover settings, error recovery, resource invalidation, USDZ parsing, camera matrices, frame timing, shader layouts, bloom and rain. [GeometrySwitchTests](MoonforgeTests/MetalEngine/Rendering/GeometrySwitchTests.swift) compares all three switching paths and checks failure and cancellation. The scheme runs tests in Debug with `@testable import Moonforge`.

### Local verification

Xcode 27.3, Apple Swift 6.4.4 in Swift 6 mode, iOS Simulator SDK 27.3.

| Check | Result |
| --- | --- |
| Debug and Release simulator builds | Both succeeded |
| Swift Testing on iPhone 18 Pro, iOS 27.0 | 173 tests across 18 suites passed, zero skipped |
| Same suite with Thread Sanitizer | 173 passed, zero skipped, no races reported |
| Release launch on the same simulator | Sorceress, pedestal and environment visible |
| SwiftLint 0.65.1, strict without cache | 96 files, zero violations |

An earlier iPhone Duo simulator attempt on iOS 27.3 failed to launch the test host. The results above use iOS 27.0. This verification did not include physical-device GPU profiling.

## License and credits

The source code uses the [MIT license](LICENSE). Models and textures have separate terms.

- [Sorceress](https://sketchfab.com/3d-models/sorceress-b4fcc5cda7124489beada46851676d15) · [rudolfs](https://sketchfab.com/rudolfs) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The [Sorceress.usdz](Moonforge/App/Resources/Models/Sorceress.usdz) layer records these credits in `customLayerData`. The app and demo clips show the model with Moonforge lighting and effects. The asset file is unchanged in this update.
- The repository does not establish authorship or redistribution terms for `icosphere.obj`, `GothicPanorama.png`, `GothicPanoramaMoonless.png`, `GothicStone.png` or `texture.imageset/texture.png`. Confirm permissions before reuse.
- The app icon was generated for Moonforge with OpenAI image generation.
