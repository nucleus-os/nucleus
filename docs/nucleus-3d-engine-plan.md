# Nucleus 3D engine plan

Status: superseded by the Swift port plan of the Homo Infinitus game
(`docs/SWIFT_PORT.md` in that repository). The engine is built inside the game
until a second consumer exists; Nucleus contributes NucleusUI, Tracy, and Vulkan
bindings as package dependencies rather than an engine of its own.

## Invariant

The Nucleus engine is a real-time 3D runtime built on the same foundations as
the application runtime:

- one engine-owned GPU device per process, which Skia Graphite borrows;
- one GPU abstraction over Vulkan and Metal 4;
- one shader source language compiled offline;
- one deterministic asset pipeline in Collider;
- NucleusUI as the UI for games and for the editor.

Engine frames reach the screen through the render core's presenters. The
engine never owns a second swapchain for a window. The engine requires Phases 3
and 4 of the [macOS Metal app host plan](macos-metal-app-host-plan.md). Windows
support arrives through the
[Windows Vulkan app host plan](windows-vulkan-app-host-plan.md) without
engine-specific platform work.

## Decisions

- **Modern explicit APIs only.**
  - Vulkan 1.4 with dynamic rendering, synchronization2, timeline semaphores,
    buffer device address, and descriptor indexing.
  - Metal 4 on `MTLGPUFamily.apple7`, using `MTL4CommandQueue`, argument
    tables, residency sets, and `MTLSharedEvent`.

  Device creation fails when these are missing. Mesh shading and ray tracing
  enter later as declared requirements of the render paths that use them.
- **Bindless binding model.** All resources live in one global resource table
  addressed by index from shaders: descriptor indexing on Vulkan and argument
  buffers on Metal. Per-draw data travels as push constants or root argument
  data.
- **Engine-owned memory.** The engine sub-allocates from large heaps, using
  Vulkan device memory and Metal placement heaps. Transient frame resources
  alias within the frame graph.
- **Slang shaders.** Slang compiles one shader source to SPIR-V and to Metal
  Shading Language. The host Xcode `metal` toolchain compiles the result to a
  metallib. Slang reflection generates Swift binding-layout types. Skia runtime
  effects remain the UI's custom-shader path.
- **Cooked assets carry no magic or version.** The same build produces and
  consumes cooked asset packs, so they carry neither magic bytes nor a format
  version. A build change re-cooks them.
- **Swift data layout.** Hot simulation and render-extraction paths use
  noncopyable types, `Span`, and `InlineArray` over contiguous archetype
  storage. They never hold class references in per-entity data.

## Phase 1 — Build the shader toolchain

A host acquisition action pins official Slang release binaries, verified by
SHA-512. Collider host actions compile Slang sources to SPIR-V and to
metallibs, emit reflection, and generate Swift binding-layout types. Compiled
shaders are content-addressed action outputs.

Gate: a compute shader and a raster shader compile for both APIs, and the
generated binding types match their reflection.

## Phase 2 — Implement the GPU abstraction

`NucleusGPU` implements the following over Vulkan and Metal 4:

- devices and queues;
- heaps and sub-allocation;
- buffers, textures, and samplers;
- the global resource table;
- compute and raster pipelines;
- command recording with explicit barriers;
- timeline synchronization.

The render core's Vulkan and Metal backends create their devices through
`NucleusGPU`, and Skia Graphite borrows them. On Metal, Graphite's command queue
and the engine's `MTL4CommandQueue` synchronize through `MTLSharedEvent`.

Gate: compute and raster conformance tests produce the same results within
tolerance on the Linux `gpu-headless` lane and the macOS Metal lane.

## Phase 3 — Composite engine output with NucleusUI

An `EngineViewport` view registers engine render targets with `TextureRegistry`
through the external-image import path. Explicit acquire and release
synchronization covers each frame. NucleusUI overlays compose over the viewport
in the same frame, and input routes from the viewport to the engine.

Gate: compositing tests verify ordering, synchronization, and resize on both
backends.

## Phase 4 — Build the frame graph and first renderer

A frame graph declares passes and resources. It derives barriers, schedules
queues, and aliases transient memory. The first renderer is clustered forward
physically based shading, using the glTF metallic-roughness material model,
cascaded shadow maps, and tone mapping to the presenter's output color space.

Gate: golden-image scene tests pass on both backends, and frame-graph barrier
derivation passes its behavior tests.

## Phase 5 — Build the simulation runtime

The runtime provides:

- an archetype ECS;
- a fixed-timestep simulation on its own executor;
- render extraction into an immutable frame snapshot consumed by the render
  thread;
- a transform hierarchy and cameras;
- skeletal animation;
- an input-action layer.

Gamepads come from GameController on macOS, GameInput on Windows, and evdev on
Linux.

Gate: deterministic simulation tests replay identical state from identical
inputs, and extraction tests verify snapshot isolation.

## Phase 6 — Cook assets in Collider

Collider host actions import glTF 2.0 and cook it into memory-mappable packs.
Meshes are optimized and quantized. Textures are compressed to BC formats for
desktop targets and ASTC for mobile targets. The encoders are pinned
third-party sources built as Collider host tools. Packs stream through the
runtime's asynchronous I/O.

Gate: an unchanged asset re-cooks to identical bytes, and the runtime streams
a cooked sample scene on both backends.

## Phase 7 — Integrate physics and audio

Jolt Physics enters as a root-managed submodule behind `noexcept` C++ entry
points and steps inside the fixed-timestep simulation. A Swift mixer drives
platform audio output: Core Audio on macOS, WASAPI on Windows, and PipeWire on
Linux.

Gate: physics determinism tests and mixer behavior tests pass. The user
qualifies audio output on hardware.

## Phase 8 — Build the editor

The editor is a NucleusUI application with:

- engine viewports;
- an ECS inspector and hierarchy;
- an asset browser over Collider's cooked outputs;
- hot reload of shaders and assets.

Gate: editor behavior tests pass on the macOS lane. The user qualifies the
interactive editor.
