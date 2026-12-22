# GPU view plan

Status: active. Phases 1 and 2 are complete: Linux ships `NucleusGPUView`.
[Phase 3](#phase-3--draw-on-macos) is next.

## Invariant

An application that draws its own content on the GPU supplies a renderer and
the values each frame needs. The SDK owns everything between that renderer
and the window: device selection, preparation off the UI actor, images and
their release, resizing, frame demand and failure. The same view code
compiles on Linux and macOS. A view at rest requests no frames.

`GPUView` is built on [ExternalImageView](nucleus-gpu-plan.md#phase-2--supply-vulkan-and-slang),
which stays public for producers with their own device, such as a decoder.
The window's renderer composites the view like any other content.
Presenting without that composition is separate work in
[rendering Phase 14](rendering-pipeline-plan.md#phase-14--carry-the-results-into-applications)
and must fit beneath this interface.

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
        prepare: @escaping @Sendable (inout GPUViewDevice) throws -> sending Renderer)

    /// Supplies the content for each opportunity. Nil draws nothing and rests.
    public var update: ((GPUViewFrame) -> GPUViewUpdate<Renderer.Content>?)?

    /// Ask for a frame. `update` runs at the next opportunity.
    public func setNeedsDraw()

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
- **A renderer may be noncopyable.** Pipelines and buffers are, so a struct
  that holds them must be too.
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
`GPUViewDevice` names `VulkanDevice` on Linux and `MetalDevice` on macOS, so
backend features stay reachable.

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
which the SDK's shader plugin puts on the include path. Phase 3 adds Metal's.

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
- Browser, Android and Windows views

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

Complete. `VulkanViewSession` connects the lifecycle to `VulkanDevice` and the
DMA-BUF path. `VulkanDevice` tells it whether a frame can begin without
waiting, and whether the GPU has finished with an image. An image is free only
once the host has returned it too.

The [tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/GPUViewTests.swift)
draw through the public interface and read pixels back from the window
renderer's composition. `collider generate gpu-view-shaders` compiles their
shaders. The SDK consumer's `GPUViewConsumer` builds a translucent, animated
view against the packaged SDK, with its shaders compiled by the plugin.

**Gate.** The GPU lane reads back a first frame, a resize, an animation that
rests, and a transparent edge against a reference. With the GPU held busy,
the UI actor keeps running frames. One run of the tests under the Khronos
validation layer reported nothing, beside a deliberate error it did report.
The lane does not enable the layer for `VulkanDevice`.

## Phase 3 — Draw on macOS

Connect `MetalDevice` and the shared event, with the same two queries. Run
the same tests from the same source, with only the shaders differing.

**Gate.** The viewport suite passes on a Metal 4 Mac, and the lifecycle tests
pass without platform conditions.

## Phase 4 — Prove it outside

Replace the producer in the [SDK consumer](../../integration-tests/sdk-consumer)
with a `GPUView` on both platforms. Move two independent applications onto it
and compare their frames, idle work and frame times before and after. Teach
it first in the [SDK skill](../../sdk/package/skills/nucleus-sdk/SKILL.md#gpu-frames-in-a-window),
with `ExternalImageView` as the lower level.

**Gate.** Both applications delete their own lifecycle code, draw matching
frames and use no more time or idle work than before. Record any case that
still needs `ExternalImageView` directly.
