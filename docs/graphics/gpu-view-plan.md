# GPU view plan

Status: active. `GPUView` draws on Linux, macOS, Windows, Android and in the
browser. [Real applications](#phase-7--prove-it-outside) are next.

## Invariant

An application that draws its own content on the GPU supplies a renderer and
the values each frame needs. The SDK owns everything between that renderer
and the window: device selection, preparation off the UI actor, images and
their release, resizing, frame demand and failure. The same view code
compiles on every platform. A view at rest requests no frames.

`GPUView` is built on [ExternalImageView](nucleus-gpu-plan.md#phase-2--supply-vulkan-and-slang),
which stays public for producers with their own device, such as a decoder.
The window's renderer composites the view like any other content.
Presenting without that composition is
[outside the shared renderer contract](rendering-architecture.md#painting-and-composition)
until a real application needs it, and must then fit beneath this interface.

## Why now

The [frame opportunity contract](../architecture/nucleus-runtime-architecture.md#frame-opportunities)
requires a second consumer before a public GPU view. Two external views now
exist: one draws continuously and one stops at rest. Both contain the same
code for these jobs, and none of it concerns what they draw:

| Job | What a producer must get right today |
| --- | --- |
| Device | Wait for the host's target, filter its modifiers on Linux, open the matching device |
| Preparation | Build pipelines on a worker, transfer them once, discard them if the view is gone |
| Images | Keep at most three, reuse one only after its release, drop old sizes |
| Synchronization | A sync_file and closure on Linux, a shared event and values on macOS |
| Demand | Start and cancel `requestFrames`, and restart the elapsed time after a rest |
| Failure | Stop, release the device and report once |

Reading them against the hosts also found four cases neither handles:

- The Linux host's `dmaBufTarget` is non-nil with no formats until its
  renderer is ready. A view must wait for formats, not for the target.
- A view can move to a window whose renderer uses another device. Its images
  and pipelines are then on the wrong one.
- `beginFrame` waits without a limit when the device's three frames are still
  running. A slow GPU therefore blocks the UI actor and its input.
- A registration keeps the host producing frames while the view is hidden.

## Public interface

The [module](../../sdk/Sources/NucleusGPUView/GPUView.swift) holds the
current declarations. In outline:

```swift
/// Draws one kind of content. `prepare` creates it on a worker, then only its
/// view uses it.
public protocol GPUViewRenderer: ~Copyable {
    /// The values one frame needs, taken on the UI actor.
    associatedtype Content
    /// Resources of one image: its depth, intermediate targets and uniforms.
    /// The view never lends them again while the GPU or the host uses them.
    associatedtype Targets

    mutating func makeTargets(size: GPUViewSize, device: inout GPUViewDevice) throws -> Targets
    mutating func draw(
        _ content: Content, targets: Targets, output: borrowing GPUTexture,
        device: inout GPUViewDevice) throws
}

@MainActor
public final class GPUView<Renderer: GPUViewRenderer & ~Copyable>: View {
    public init(
        shaders: GPUViewShaders,
        prepare: @escaping @Sendable (inout sending GPUViewDevice) throws -> sending Renderer)

    /// Supplies the content for each opportunity. Nil draws nothing and rests.
    public var update: ((GPUViewFrame) -> GPUViewUpdate<Renderer.Content>?)?

    /// Ask for a frame. `update` runs at the next opportunity.
    public func setNeedsDraw()

    /// The size in backing pixels, for input. Nil before the view has one.
    public var pixelSize: GPUViewSize? { get }

    public var state: GPUViewState { get }        // waiting, preparing, ready, failed(any Error)
    public var stateDidChange: ((GPUViewState) -> Void)?
    /// The content of each frame handed to the host, for picking and handoffs.
    public var didSubmit: ((Renderer.Content) -> Void)?
    /// Discard a failure and prepare again.
    public func retry()
}

public struct GPUViewFrame {
    public let time: FrameTime
    /// Seconds since the last update, or zero for the first after a rest.
    public let elapsed: Double
    public let size: GPUViewSize
}

public struct GPUViewUpdate<Content> {
    public init(_ content: Content, continues: Bool)
}
```

An animated view then holds only what is its own:

```swift
init(mesh: Mesh, shaders: GPUViewShaders) {
    viewport = GPUView(shaders: shaders) { try LensRenderer(mesh, device: &$0) }
    super.init()
    addSubview(viewport)
    viewport.update = { [weak self] frame in
        guard let self else { return nil }
        motion.advance(by: min(frame.elapsed, 0.05))
        return GPUViewUpdate(motion.content, continues: !motion.isSettled)
    }
}
```

### Decisions

- **Composition over subclassing.** A Swift subclass would expose its generic
  renderer in the application's own API. An application keeps `GPUView` as a
  private child and handles input in the parent.
- **A renderer may be a class or noncopyable.** Pipelines and buffers are
  noncopyable, so a struct that holds them must be too. `prepare` takes its
  device as `inout sending`, so a renderer that is not `Sendable`, or holds
  something that is not, can still leave the worker.
- **`Nucleus` is not re-exported.** A file that declares views imports it. A
  file that only draws does not, so an application's own `Transform` or `Color`
  stays unambiguous there. `GPUViewSize` belongs to this module for the same
  reason.
- **`update` decides demand.** Returning `continues: false` cancels the frame
  request. `setNeedsDraw()`, a new size and a new device each resume it. This
  covers continuous, invalidated and one-shot drawing without a mode.
- **Time advances even when nothing can be drawn.** `update` runs at every
  requested opportunity. If the host holds every image or the GPU is behind,
  the view keeps only the newest content and draws it when it can, even after
  `continues: false`. It never queues frames.
- **Recording stays on the UI actor**, as in both consumers. Moving it needs a
  measured reason and must not change this interface.
- **`elapsed` is not clamped.** How to treat a stall belongs to the application.
- **A failure stops the view once.** An error from preparation, `makeTargets`
  or `draw` moves it to `failed`. An `ExternalImageError` for a size that changed
  since the update is not a failure. The view draws again at the new size.
- **Leaving a window keeps the renderer.** The host's surface goes back at
  once and images return as the host releases them. Returning to a window on
  the same device reuses everything, and another device prepares again.

### Module and product

`NucleusGPU` must stay free of UI, and `Nucleus` must not link a GPU device
that most applications never open. The `NucleusGPUView` product sits over both
and re-exports them, so one import is enough.
`GPUViewDevice` names `VulkanDevice` on Linux, `MetalDevice` on macOS and
`D3D12Device` on Windows, so backend features stay reachable.

`GPUViewShaders` holds what each device needs at creation: the SPIR-V modules
and buffer slots on Linux, and the Metal library on macOS. One initializer
takes a resource directory and the slots, and loads whichever the platform
uses. Metal ignores the slots.

Declare `makeRenderPipeline(_:sampledTextures:)` on `RenderDevice`. Vulkan and
D3D12 already have it. Metal ignores the slots there too, which removes the
remaining platform condition from shared renderer setup.

### Color and transparency

The output is `bgra8UnormSrgb` with premultiplied alpha. The host blends the
encoded values, but the target encodes whatever a shader returns. A shader
that returns ordinary linear premultiplied color gets wrong soft edges.
Opaque content is unaffected.

Ship the correction, premultiplying after encoding and then decoding, as one
documented function in both shader languages. The view cannot apply it
without an extra pass over every pixel. Slang has it as `encodeGPUViewOutput`
in [`NucleusGPUView.slangh`](../../sdk/package/Shaders/NucleusGPUView.slangh),
which the SDK's shader plugin puts on the include path. Metal has it in
[`NucleusGPUView.h`](../../sdk/package/Shaders/NucleusGPUView.h). SwiftPM gives
`.metal` files no include path into a dependency, so an application copies it.

## Out of scope

- Multisampling, samplers and mipmaps on Vulkan, which belong to
  [GPU Phase 2](nucleus-gpu-plan.md#phase-2--supply-vulkan-and-slang)
- Sampling the interface behind the view
- One device shared by several views. Each view opens its own, as today.
- Recovery from a lost device. `VulkanDevice` currently traps on it. GPU
  Phase 2 owns reporting it, and `retry()` is where it will surface.
- Closing a device without waiting. Dropping one still waits for its submitted
  frames, so a view that fails, closes or changes device on a busy GPU holds
  up the UI actor for that long.

## Phase 1 — Extract the lifecycle

Complete. [`GPUViewLifecycle`](../../frameworks/gpu/Sources/GPUViewLifecycle/GPUViewLifecycle.swift)
is the state machine without a GPU: target, preparation, image ring, demand
and failure. It reaches the device through `GPUViewSession`. Its
[tests](../../frameworks/gpu/Tests/GPUViewLifecycleTests/GPUViewLifecycleTests.swift)
run it in a real window and scene, over a fake device and host. They cover
each case in [Why now](#why-now), plus:

- A release that arrives after a resize, a detach or the view's destruction
- Preparation that finishes after the view has left or moved
- New content while every image is held, then a rest before one returns
- A failure in each callback, followed by `retry()`

The phase changed two things in NucleusUI. `requestFramesWhileVisible` pauses
a request while its view is hidden or outside a visible window, and says when
delivery resumes. A scene now measures its demand after layout, so a request
or animation that layout starts gets its frame.

**Gate.** The tests cover every transition, and a view at rest or hidden
holds no frame request.

## Phase 2 — Draw on Linux

Complete. The view connects the lifecycle to `VulkanDevice` and the DMA-BUF
path. `VulkanDevice` tells it whether a frame can begin without
waiting, and whether the GPU has finished with an image. An image is free only
once the host has returned it too.

The [tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/GPUViewTests.swift)
draw through the public interface and read pixels back from the window
renderer's composition. `collider generate gpu-view-shaders` embeds their
shaders. The SDK consumer's `GPUViewConsumer` builds a translucent, animated
view against the packaged SDK, with its shaders compiled by the plugin.

**Gate.** The GPU lane reads back a first frame, a resize, an animation that
rests, and a transparent edge against a reference. With the GPU held busy,
the UI actor keeps running frames. One run of the tests under the Khronos
validation layer reported nothing, beside a deliberate error it did report.
The lane does not enable the layer for `VulkanDevice`.

## Phase 3 — Draw on macOS

Complete. One session now serves every platform. A platform adds a file with
its `GPUViewDevice`, how to open it, and a `GPUViewLoan` that lends an image to
the window. macOS lends through a shared event, and hands over the image without
its sRGB encoding because the window blends stored values.

[`GPUViewChecks`](../../integration-tests/gpu-view/Support/GPUViewTestSupport/GPUViewChecks.swift)
holds what every platform must do. The Linux suite and the macOS
[suite](../../integration-tests/gpu/Tests/GPUViewportTests/GPUViewTests.swift)
run all of it on their own window renderers. The SDK consumer builds the same
view against both packages.

The first macOS run found three faults outside the view, now fixed:

- macOS stops a frame that holds the GPU too long, and its queue then signals
  nothing. `MetalDevice` waited forever. Its waits now end, and `GPUView`
  reports `failed` and recovers through `retry()`.
- `MetalDevice` reported errors and GPU time only for frames that dispatched
  compute.
- After a Graphite context was replaced, an image retired before the next frame
  stayed held. This affected every platform.

**Gate.** The viewport suite passes on a Metal 4 Mac, and the lifecycle tests
pass without platform conditions. One run stopped a real frame: the view
failed, then drew again after `retry()`. Hosted runners have no Apple GPU, so
run `apple-gpu` suites on a Mac.

## Phase 4 — Draw on Windows

Applications draw with `D3D12Device` on both
[launch paths](graphics-backend-architecture-plan.md#phase-3--select-a-path-at-launch),
opened on the adapter the window composites on. A Direct3D 12 window samples
the shared texture directly. A Vulkan window imports the texture and its fence
by NT handle. The window returns each image through a second fence. A lost
device takes the view's own with it, because Windows opens no working one on
that adapter while objects of the lost one remain.

The Windows SDK carries `NucleusGPU` and `NucleusGPUView`, and an outside
client draws with them on both paths. Without Direct3D 12 the view fails with
the reason, and the window still shows everything else.

Still to do: the SDK's shader plugin runs only on Linux, so an application
compiles its `.dxil` files with `slangc` itself. Shipping the compiler for
Windows needs a release asset with DXC and a Windows machine to prove it.

**Gate.** `GPUViewChecks` passes on both paths under Proton, and the Windows
host's own check loses the device twice under a live view on each. A run on
Windows itself remains.

## Phase 5 — Draw on Android

Applications draw with `VulkanDevice`, opened on the window's GPU by its device
UUID. The minimum is the Android renderer's Vulkan 1.3, not desktop Vulkan 1.4.
Images are RGBA8 hardware buffers, lent with a sync file. Pipelines name their
format `gpuViewOutput`, which is BGRA8 everywhere else.

The window's images belong to its channel, not to its renderer. Android
destroys the surface when an application leaves the screen, and the renderer
that replaces it imports the same images again. The application's device and
its view carry on without preparing twice.

**Gate.** The outside client draws a `GPUView` in two windows on the emulator,
through rotation, a revoked and restored surface, and a replaced window. A run
of `GPUViewChecks` and of the client on a phone remains.

## Phase 6 — Draw in the browser

Applications draw with `WebGPUDevice`, on the page's one WebGPU device and
queue. The window samples the application's texture directly, and the browser
runs both in the order they were submitted, so nothing needs a fence. The page
never blocks: completion callbacks count the frames in flight, and there is no
readback.

The browser reports a refused shader or pipeline after creating it. The view
waits for those answers while it prepares, so they arrive as `failed`. A lost
device ends every session drawn on it, and the page's next device prepares
again.

The browser build compiles the same `Shaders/*.slang` files to WGSL that the
`NucleusShaders` plugin compiles natively, with the same slots and entry names.

**Gate.** The [browser check](../../integration-tests/gpu-view/Web) runs the
scenarios of `GPUViewChecks` in headless Chrome, built as an outside
application, and loses the device twice. It repeats them because the browser's
SDK has no Swift Testing. Run it with
`collider test gpu-view.web.linux-x86_64`, on a machine with hardware WebGPU.

## Phase 7 — Prove it outside

Two independent applications draw through `GPUView` on Linux and macOS, from the
published SDK. They keep only their renderers and what each frame needs. On
Linux their frames matched the ones they drew before, and they used no more
processor time. Their renderers are final classes that hold
other classes, and read `pixelSize` for pointer input.

The [SDK consumer](../../integration-tests/sdk-consumer)'s application shows its
`GPUViewConsumer` on both desktops, and no longer has a Metal producer of its
own. None of the three needs `ExternalImageView` directly.

**Gate.** Both applications delete their own lifecycle code, draw matching
frames and use no more time or idle work than before. Record any case that
still needs `ExternalImageView` directly.
