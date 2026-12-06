# Nucleus engine core plan

Status: active.

## Invariant

`NucleusEngine` is the Nucleus real-time 3D engine and a supported external
Swift product, published through the
[Swift SDK distribution](swift-sdk-distribution-plan.md) beside `Nucleus`.
Anyone builds a game on it as an engine project; Homo Infinitus is one such
project and owns no engine code. The engine's source lives in the monorepo's
top-level `engine/` directory as root-package targets.

The engine is the Swift engine the Homo Infinitus Swift port began, moved
rather than rewritten, and it keeps that port's design:

- every engine target compiles in Swift 6 language mode with strict memory
  safety, the `Lifetimes` experimental feature, `InternalImportsByDefault`,
  `ExistentialAny`, `MemberImportVisibility`, and warnings as errors, in
  addition to the root package's C++ interoperability mode;
- unsafe code is confined to the GPU backends and the C and C++ interop shims,
  each behind an API over `Span`, `MutableSpan`, `RawSpan`, or `OutputSpan`;
- `EngineGPU` is a static GPU abstraction: `protocol GPUDevice: ~Copyable` with
  associated encoder types, encoders that are `~Copyable` and `~Escapable` so
  none outlives its pass, single-owner resources retired on the GPU timeline,
  generation-checked handles, and no existential or witness dispatch in frame
  paths;
- the renderer is generic over `GPUDevice` and specialized per backend;
- one C header per shader family defines every structure both the CPU and the
  shaders read;
- engine modules stay nonisolated; only applications choose a default actor
  isolation.

`EngineGPU` is the engine's GPU API. The UI render core's `RenderGPU` stays the
private backend of NucleusUI's renderer. The two share one device per process:
engine frames reach the screen through `ExternalImageView`, whose host supplies
the device, and the engine never owns a swapchain.

Cooked assets carry no magic and no format version: one engine build produces
and consumes them, and a build change re-cooks them. Hot simulation and
render-extraction paths hold no class references in per-entity data.

The engine requires macOS 27, because its storage types (`UniqueArray`,
`UniqueBox`, `Ref`, `MutableRef`, `OutputSpan`) carry that availability, and
Linux on the Nucleus glibc floor.

## Phase 1 — Move the finished engine layers into the monorepo

Homo Infinitus's completed port layers move into `engine/` and are renamed as
engine modules:

| Homo Infinitus | Engine |
|---|---|
| `HIMath` | `EngineMath` |
| `HIGPU` | `EngineGPU` |
| `HIGPUMetal` | `EngineGPUMetal` |
| `HIShaderTypes` | `EngineShaderTypes` |
| `HIShaders` | `EngineShaders` |
| `HIProfile` + `TracyClient` | `EngineProfile` over the root package's `Tracy` module |

The engine's Metal shaders compile through a Collider host action with the
flags `MetalLibraryPlugin` uses today, and the metallib ships as a resource of
`EngineShaders`; the build-tool plugin is deleted. `NucleusEngine` is an
umbrella product that `@_exported import`s the engine modules, the SDK
generator exports it, and the repository's list of supported external products
gains it in the same change. Homo Infinitus deletes its copies and consumes the
engine through the SDK, with the SDK's local export and mirror for
development.

Gate: the engine's math, GPU, and profiling tests pass on the `macos-arm64`
lane; the SDK's consumer test builds a `NucleusEngine` client from the
published package shape; Homo Infinitus builds and runs the Cutaway rooms from
the local SDK export with no `HI*` engine module left in its repository.

## Phase 2 — Move Cutaway in as the engine's sample

`Cutaway` and its targets (`CutawayScene`, `CutawayShaderTypes`,
`CutawayRenderer`) move to `engine/samples/cutaway` as executable and library
targets of the root package, built and launched with `collider run`. Its
milestone document moves to `docs/engine-cutaway-sample-plan.md` with its
remaining phases, and its reference-capture and comparison scripts move with
it as Collider operations. The OpenGL reference build stays an external input
named by an exact commit.

Gate: the Cutaway scene parity gate and the light bake pass from the monorepo
on the `macos-arm64` lane.

## Phase 3 — Port scene, assets, and bake into the engine

The Swift port's scene, asset, and bake phase completes as engine modules:
`EngineScene`, `EngineAsset` with its native shim `EngineAssetNative`, and
`EngineBake`. Their third-party sources (meshoptimizer, cgltf, stb,
mikktspace, bc7enc_rdo) are root-managed submodules behind `noexcept` shims
taking `__noescape` `std::span` parameters. The asset compiler's import and
cook steps are library APIs, so both Collider and the project tool run them as
cached actions.

The importer's accepted input is the engine's asset-import contract: glTF
binary in metres with +Y up, the core metallic-roughness material with
emissive strength, one UV set, alpha masks, glTF's tangent-space normal
convention, punctual lights, and texture sizes by texel density. Anything
outside it is rejected with the offending element named rather than ignored.
The project tool exposes the contract as `nucleus asset validate`, which every
asset producer runs.

Gate: the port's phase 4 parity gates hold against the frozen Rust reference,
run from the Homo Infinitus repository against the local SDK export:
normalized scene dumps, byte-identical cluster-LOD caches, texture PSNR and KTX2
round trips, bake coefficients, and bake and compile wall times; and a
fixture asset violating each clause of the import contract is rejected with
that clause named.

## Phase 4 — Port the renderer into the engine

`EngineRender` is the renderer, ported pass by pass in frame order exactly as
the port's renderer phase lists, generic over `GPUDevice` and specialized for
`MetalDevice`.

The frame graph is the renderer's extension point. A project's native module
registers a render pipeline: passes with their declared resources, shaders, and
reads of the world's render extraction. The engine schedules those passes,
derives their barriers, owns every resource they use, and delivers their output
through the same external-image path as the built-in renderer. A pipeline
replaces the built-in renderer or adds passes at its named points, and runs
unchanged in development builds, the editor's viewport, and exported games.

Gate: the port's per-pass and whole-renderer parity, reference-comparison, and
timing gates hold, run from the Homo Infinitus repository against the local
SDK export; and the Cutaway sample renders through its own registered classic
forward pipeline within its reference parity thresholds.

## Phase 5 — Build the world runtime

`EngineWorld` provides:

- an archetype ECS whose component columns are `UniqueArray`s of
  `BitwiseCopyable` component values, accessed through `borrow` and `mutate`
  accessors and `Ref`/`MutableRef`;
- component schemas registered at runtime, so components declared in Swift and
  components declared by scripts live in the same storage;
- a fixed-timestep simulation on its own executor, with commands from other
  threads applied at the start of a tick;
- render extraction into an immutable snapshot the render thread consumes;
- a transform hierarchy, cameras, skeletal animation, and an input-action
  layer, with gamepads from GameController on macOS and evdev on Linux;
- large-world positions: world positions are double precision in the
  simulation, and extraction makes them camera-relative single precision, so
  objects hundreds of kilometres from the origin neither jitter nor drift;
- moving reference frames: an entity can be parented to a moving body, such as
  a vehicle or a drifting station, and its movement and physics run in that
  body's frame, so a character walks inside an aircraft that banks;
- seeded random streams: every system draws from its own stream derived from
  the world's seed and its identity, so the same seed and input reproduce the
  same world whatever else is added;
- a headless mode with no GPU, which a Linux server runs;
- a world journal: in development builds, every component write records its
  tick, its writer (a system, a command and its author, or a script), and its
  previous value, with periodic world snapshots, so any tick can be
  reconstructed by re-simulating from the nearest snapshot and any value
  traced to the writes that produced it. Exported games build without it.

Gate: a recorded input stream replays to identical per-tick world-state hashes
on macOS arm64, Linux arm64, and Linux x86_64; extraction tests verify snapshot
isolation; the headless world runs on the Linux test lanes; re-simulating to an
arbitrary tick from the journal reproduces that tick's recorded world-state
hash; an entity 300 km from the origin moves without jitter; a character walks
the length of a banking aircraft without sliding; adding a system leaves every
other system's random draws unchanged.

## Phase 6 — Add the Vulkan backend and Slang shaders

`EngineGPUVulkan` is the second `GPUDevice` conformance, on Vulkan 1.4 with
dynamic rendering, synchronization2, timeline semaphores, buffer device
address, and descriptor indexing; device creation fails without them. A host
acquisition action pins the official Slang release binaries. Slang is the
engine's one shader language: Collider host actions compile it to SPIR-V and,
with the `metallib_4_0` capability, to MSL, whose metallib the host Metal
toolchain compiles; Slang reflection generates the Swift binding-layout types.
Engine frames reach Linux windows through the DMA-BUF external-image path of
`ExternalImageView`.

The move starts with the passes most exposed to code quality and binding
layout: the mesh and object path of `v3.metal` and the material pass are
ported to Slang first, compiled for Metal 4, and timed per pass against their
hand-written MSL on the M2 Ultra. Parameter blocks map onto the argument tables
`EngineGPUMetal` binds, and `half` precision is carried over explicitly
wherever the MSL used it. The remaining passes follow under the same gate, and
each pass's MSL source is deleted when its Slang replacement passes.

A pass that needs a Metal feature Slang cannot express, such as tile shaders
and imageblocks or MSL tensors, keeps a Metal-only MSL source compiled by the
same shader action and bound through the same reflected layout. A pass that
needs only a Metal-specific code path for performance carries it inside its
Slang source through `__target_switch`, not as a second file.

Gate: every pass compiled from Slang runs within 5 % of its hand-written MSL
timing on the M2 Ultra, the renderer's golden scenes match on Metal and on the
Linux `gpu-headless` lane within the parity thresholds, and the Cutaway sample
runs on the Linux Wayland host.

## Phase 7 — Integrate physics and audio

Jolt Physics is a root-managed submodule behind `noexcept` C++ entry points and
steps inside the fixed-timestep simulation. A Swift mixer drives Core Audio on
macOS and PipeWire on Linux.

Gate: physics replays deterministically within one architecture and backend,
mixer behaviour tests pass, and the user qualifies audio output on hardware.
