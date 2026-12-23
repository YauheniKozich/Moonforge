# MetalEngine Thread Safety Guide

Moonforge uses Swift 6 language mode. The engine sources live in [Moonforge/MetalEngine](../Moonforge/MetalEngine). Follow the isolation of each declaration when adding a caller.

## Frame ownership

| Component | Owner and synchronization |
| --- | --- |
| [BaseRenderer](../Moonforge/MetalEngine/Rendering/BaseRenderer.swift) | MainActor owns setup, geometry selection, frame encoding (`draw(in:)`), the current render state, debug information and snapshot construction. The drawable size and lifecycle generation have separate locks for nonisolated cleanup and size updates. |
| [MetalViewDelegate](../Moonforge/MetalEngine/Rendering/MetalViewDelegate.swift) | The MainActor delegate updates the snapshot before drawing and on drawable size changes, then calls `draw(in:)` on MainActor. |
| CameraComponent and RotationStateManager | Each protects its mutable state with its own lock. Snapshot construction uses copied camera and rotation values. |
| [FrameRenderer](../Moonforge/MetalEngine/Rendering/FrameRenderer.swift) | Separate locks protect the snapshot and environment references. `submit` and `encodeScenePass` run on `@MainActor`. Submission retains the resources it reads for the frame. |
| [BloomPostProcessor](../Moonforge/MetalEngine/Rendering/BloomPostProcessor.swift) | `@MainActor` isolates the processor and `FrameRenderer.bloom`, including frame cache access and MetalFX scaler configuration during encoding. |
| RenderTimingComponent | The timing lock protects timestamps, delta time and FPS counters. BaseRenderer counts submitted frames and configures a 0.25 second FPS interval. Delegate updates run on MainActor. |

A nonpositive drawable dimension clears the published snapshot. A valid size triggers a rebuild. A frame needs both the snapshot and the environment because the scene shaders read environment textures and a comparison sampler. Shadow, scene and postprocessing commands use the renderer's command queue.

A snapshot retains Metal resource references. Copying a snapshot does not copy buffer or texture contents. Preserve the CPU ownership and GPU ordering assumptions documented on RenderSnapshot and GothicEnvironment when changing a resource.

## Scene state and diagnostics

[SceneViewModel](../Moonforge/Features/Scene/ViewModels/SceneViewModel.swift) owns `availableGeometries`, `selectedGeometry` and `modelTextureEnabled` on `@MainActor`. It reads the scene use cases at initialization and on loading completion. Selection and texture tasks check cancellation before publishing their results.

[SceneDebugService](../Moonforge/Features/Scene/Services/SceneDebugService.swift) also runs on `@MainActor`. Its polling task refreshes diagnostic data only. The renderer delegate supplies FPS separately. Starting or stopping polling leaves scene selection intact.

## Setup, cancellation and retry

[SceneRenderer](../Moonforge/MetalEngine/Rendering/SceneRenderer.swift) detaches the old environment at setup. The environment task checks cancellation and both lifecycle and environment generations before attaching its result. A failed preparation stops the loading indicator and reports an error without attaching an environment.

Each geometry switch has a request ID. After suspension, BaseRenderer checks the request ID, lifecycle generation and cleanup state before committing a switch. SceneViewModel tracks renderer and geometry errors separately. A renderer failure takes precedence until a setup retry. A manual geometry failure can retry the selected name.

Cleanup is nonisolated. SceneRenderer cancels the environment task and invalidates its generation. BaseRenderer detaches the environment and schedules main-actor cleanup for the captured lifecycle generation. A subsequent setup advances that generation so old queued cleanup cannot tear down the new scene. Returning from cleanup does not guarantee completion of the queued work.

## Cache boundaries

### TextureRepository

[TextureRepository](../Moonforge/MetalEngine/Resources/Textures/TextureRepository.swift) is a Sendable class. Its loader, factory, cache and logger must be Sendable. Each load captures a generation before doing asynchronous work. Publication and cleanup use the same state lock for the generation, texture, fallback flag and cache writes. Cleanup advances the generation. A late fallback returns an existing texture instead of replacing it.

Concurrent loads may still run independently. Cache implementations must avoid calling back into the repository from set or clear because the repository holds its lock during those calls. TextureCache maintains statistics separately from the LRU contents.

### ModelIOGeometryCache and GeometryRegistry

Both are MainActor classes. The registry supports synchronous and asynchronous factories for the same name. [ModelIOGeometryCache](../Moonforge/MetalEngine/Resources/Meshes/ModelIOGeometryCache.swift) shares a preparation task between asynchronous callers with the same resource, extension, bundle URL and camera distance. The concurrent preparation function transfers the model to MainActor. Synchronous misses use their own loading path.

The pending task identifies the current generation for a key. Each caller has a separate waiter ID. A cancelled caller releases its own registration. The last waiter can cancel the preparation. Removing a resource invalidates all pending variants of that name and extension. Clearing the cache invalidates all pending work. A result from a displaced task cannot repopulate the cache.

### Shadow pipelines and depth maps

[GothicEnvironment.prepare](../Moonforge/MetalEngine/Rendering/GothicEnvironment+Setup.swift) runs with `@concurrent`. It checks cancellation before and after preparing the standard USDZ shadow pipeline. The environment is still private to the preparation task at this point. [GothicEnvironment](../Moonforge/MetalEngine/Rendering/GothicEnvironment.swift) derives the key from the Model I/O vertex descriptor using the same layout extraction as `SnapshotBuilder`.

Each environment caches pipelines by vertex layout and alpha-test mode. Other variants compile synchronously on first use during encoding. Lookup and publication hold the pipeline cache lock briefly. Compilation happens outside the lock. A separate lock protects failed keys. A compilation failure is logged once per key and skips the model shadow for that variant until the environment is recreated. The scene can still load.

The depth map cache has its own lock. Its key tracks geometry identity, object rotation and texture enablement. Moon direction changes invalidate it explicitly. A command buffer failure clears the matching key so the next frame can regenerate the maps.

### PipelineManager and LRUCache

[PipelineManager](../Moonforge/MetalEngine/Pipeline/PipelineManager.swift) captures the generation before compilation. Metal compilation and depth state creation run outside the cache lock. Publication checks the generation and reuses an existing entry under the lock. Cleanup increments the generation and clears both caches under that same lock. Stale pipeline publication throws CancellationError.

The LRU protects its own dictionary and linked list. Pipeline publication and cleanup acquire the manager lock before the LRU lock. Keep this order and avoid suspending inside a lock.

## Verification

Run the Moonforge scheme's Debug tests on a Metal-capable simulator. ResourceInvalidationTests exercises shared loading, waiter cancellation, removal, clearing and pipeline cleanup. TextureRepositoryConcurrencyTests controls load completion order. SceneViewModelTests covers retry routing, overlapping failures and selection independent of polling. SnapshotBuilderTests checks the prepared model pipeline and lazy cube pipeline before and after shadow encoding.

Run the suite with Thread Sanitizer for shared-memory races. Keep the ordering tests as well because a logically stale write can be synchronized and still violate the cache contract.
