# Nucleus system architecture plan

Status: active. Phases 1 and 2 are complete. Phase 3 is in progress.
The [Foundation consumer baseline](system-architecture-qualification.md#dependency-enforcement-baseline)
and [ownership inventory](#foundation-ownership) are complete.
[Physical key isolation](system-architecture-qualification.md#physical-key-isolation)
passed on Linux and macOS.
Input, geometry, time arithmetic, paint payloads, synchronization and diagnostics passed
[standalone Wasm execution](../platforms/web/web-platform-qualification.md#swift-and-collider).
Next, exercise resource acquisition, borrowing and disposal on native
and standalone targets. Keep native handle conversion in adapters.
Complete Phases 3 through 10 before [desktop concurrency](../desktop/desktop-concurrency-plan.md).
Phase 11 lands with [frameworks](../frameworks/nucleus-frameworks-plan.md) Phase 6.

## Invariant

A domain owns its vocabulary, mutations and failure policy. Its caller
can use that contract without acquiring the implementation's dependencies.
A product chooses implementations and assembles owners. External clients
get a deliberate Swift API. Internal callers get the smallest capability
that performs their work.

Keep Collider, the platform monorepo, independent framework builds and
thin executable entry points. Keep the existing process boundaries. A
module isolates knowledge and authority. A thread provides scheduling
and a process provides isolation. Changing one requires its own evidence
before changing either of the others.

This plan owns the dependency structure. The [runtime architecture](nucleus-runtime-architecture.md#package-graph)
records the actual structure after each cut. The [frameworks plan](../frameworks/nucleus-frameworks-plan.md)
owns compilation, resilience and packaging. The [desktop vision](../strategy/nucleus-desktop-vision.md)
sets the observable quality bar. Preserve the currently qualified behavior
throughout this work.

## Platform and backend independence

Keep execution target, application host, graphics backend and presentation
integration independent. Swift compiled for WebAssembly describes a way
to execute code. A browser controls lifecycle, scheduling and services.
WebGPU supplies device operations in native and browser environments.
Only assembly selects a combination. Preserve one Swift application
model and `import Nucleus` across native and [Web targets](../platforms/web/nucleus-web-platform-plan.md).

A new host can reuse a backend. A new backend can serve an existing host.
Changing how a window presents a frame leaves application semantics, scene
planning and device selection algorithms intact.

Portable frameworks define the operations their consumers need. A backend
implements a capability such as drawing, shaping text or submitting GPU
work. A platform owns native resources, lifecycle and events. An integration
connects the two when an operation needs knowledge of both. Only product
or runtime assembly chooses the combination. Bindings describe foreign
APIs and their structural ownership rules.

| Consumer | Reusable backend | Integration responsibility |
| --- | --- | --- |
| Linux application and shell | Vulkan | Commit DMA-BUFs to Wayland surfaces and observe release |
| Linux compositor | Vulkan for composition | Present through DRM/KMS, including direct scanout without a draw |
| Android application | Vulkan and swapchain operations | Bind an `ANativeWindow`, qualify its surface and handle replacement |
| macOS application | Metal | Acquire and present `CAMetalLayer` drawables with the window's timing |
| Offscreen renderer | Vulkan or Metal | Supply a target without a window or display |
| Planned Windows application | Vulkan | Bind a Win32 surface and manage the Vulkan swapchain |
| Windows D3D12 trial | D3D12 | Bind DXGI to the same Win32 host and retire back buffers on replacement |
| Planned browser application | WebGPU | Bind browser GPU objects to a canvas generation and submit within its presentation opportunity |
| Native offscreen qualification | WebGPU | Supply native bindings and a texture without a canvas, JS or Wasm |
| Standalone Wasm qualification | None | Run the portable closure with explicit runtime imports and no browser |

Graphite draws on Metal and Vulkan today. Its [WebGPU path](../platforms/web/web-platform-qualification.md#rendering-decision)
requires a separate compatibility and cost trial. Keep the code that knows
both Graphite and a device API with the backends. Keep code that also needs
a native window with its platform. Apply the same rule to a shaping
backend and its native font provider. Neither participant depends on the
integration that joins them.

Derive boundaries from existing consumers and failure cases. Prefer
concrete types and static specialization where they suffice. Add no
universal backend protocol, plugin registry or live switching mechanism.
Product assembly declares the allowed graphics paths. Runtime assembly
can select among packaged paths at launch when multiple paths qualify
on one host. Preserve concrete construction for a single path. Keep
device loss and recovery within the chosen API. The
[graphics backend plan](../graphics/graphics-backend-architecture-plan.md)
owns launch policy, eligibility, failure handling and mixed delivery.
The planned [Windows Vulkan host](../platforms/windows/windows-vulkan-app-host-plan.md)
and [mobile Metal hosts](../platforms/nucleus-platform-reach-plan.md#phase-2--provide-ios-and-ipados-hosts)
test the design when their own phases start. They add no targets here.
Use the [Windows development checks](../platforms/windows/windows-vulkan-app-host-plan.md#linux-development-checks)
to verify that the target selects Win32 on either builder. Proton belongs
to test execution. Keep its environment out of application semantics,
platform selection and every graphics backend.

## Target repository

Organize source by ownership. Move a directory when the move clarifies
ownership or reduces maintenance. Keep a useful existing path otherwise.
Create a framework only for a distinct dependency, responsibility, reuse,
visibility, toolchain or testing boundary. Use directories inside a module
when features share those constraints. Keep focused tests, benchmarks and
sanitizer harnesses with their owner.

| Destination | Responsibility and current sources |
| --- | --- |
| `frameworks/foundation`, `system`, `diagnostics` under `frameworks/` | Portable values, clocks, synchronization, resource ownership and observation from `foundation/` and the portable parts of `core/foundation/` |
| `frameworks/graphics`, `typography`, `animation`, `composition`, `rendering`, `presentation` | Portable drawing, text, scene, frame planning and presentation contracts and algorithms from core |
| `frameworks/input`, `accessibility`, `windowing`, `application`, `ui`, `desktop` | Portable interaction, application and desktop capabilities from core, window client and desktop frameworks |
| `frameworks/ipc`, `configuration` | Reusable transport mechanisms and configuration vocabulary from `ipc/` and `config/` |
| `frameworks/gpu` | General GPU contracts, math and profiling from `engine/` at the [engine separation](../engine/nucleus-engine-product-boundary-plan.md#phase-3--split-the-engine-from-the-platform) |
| `backends/` | Reusable Vulkan, Metal, Skia and text implementations from `core/swift/` and `core/render-cxx/`. Add qualified WebGPU device and drawing code here. The general GPU implementation joins them at the engine separation |
| `platforms/web/` | Browser lifecycle, document, services, semantic projection and canvas integration. Keep standalone Wasm runtime support outside this host |
| `platforms/{linux,macos,android}/` | Native hosts, system, input, display, accessibility and service adapters from `platform-linux/`, `window-client/` and core. Keep integrations with the platform that needs them, separate from host lifecycle |
| `desktop/{compositor,shell,session,services,contracts}/` | Linux desktop policy, products, supervisors, service implementations and their messages from compositor, shell, session, config, IPC and Linux trees |
| `bindings/` | Foreign API bindings and generators for Wayland, Vulkan, Tracy and CEF. Separate browser JS and DOM bindings from native WebGPU bindings. Keep vendor checkouts under their pinned submodule ownership |
| `products/` | Supported product facades and host selection from core and the current `desktop/Sources/`. Executable assembly stays with the owning runtime |
| `development/` | Collider, shared generators, diagnostics tooling and pinned toolchain inputs from `collider/` and `swift-sdk/` |
| `qualification/` | Cross-product fixtures, SDK integration, interoperability, performance, reliability and safety scenarios |
| `distribution/` | SDK payload from `sdk-package/`, packaging and installation assets |

Keep `docs/`, `third-party/` and stable bootstrap commands under `tools/`
at the root. Move each source once with its owner. Do not create empty
platforms, duplicate implementations or forwarding modules. Rename a Swift
module only when its contract requires it. A directory move alone preserves
the import name. Keep the Go module import identity independent of its path.

## Review each change

For every cut, capture the affected product closures and workloads before
the change. Replace the old path and update its callers, generated inputs,
tests and documentation in the same change. Exercise the actual consumer
and its failure path. Compare the same workload on the same configuration
against both the preceding cut and Phase 1. Investigate changes beyond
measured run-to-run variation. Retain independent device tests where a
fixture cannot establish timing, scanout or interoperability. Record
unavailable hardware evidence as outstanding.

For each Phase 3–10 split or merge, predict affected operations, compare
actual keys and validation scope, and measure critical path, compiler
work, publication overhead and runtime costs against the
[dependency enforcement baseline](system-architecture-qualification.md#dependency-enforcement-baseline).
Account separately for one-time path churn and recurring edit costs.
Repeat the [independence fixtures](../collider/collider-build-qualification.md#independence-fixtures)
and enforce each result as its owner moves. Revisit boundaries that
regress the measured budgets while preserving ownership rules.

For each change to portable code, include the [Wasm control](system-architecture-qualification.md#wasm-portability)
for that owner. Retain the native control with its full capabilities.
Record target-specific edges and qualified combinations. A desktop-only
change in Phases 7 and 8 must leave standalone Wasm and browser consumers
reusable. Test any shared change on both paths.

Identify hot paths that gain or lose a Swift module boundary.
Whole-module optimization (WMO) can
optimize across files within a module. Moving a call across modules
can change inlining and generic specialization.
[Qualify the affected release paths](system-architecture-qualification.md#swift-optimization-across-modules)
and resolve measured regressions before accepting the cut. If no hot
path changes, record why.

Review public declarations and re-exports as they move or change. Record
the external use, consumer fixture, owning product, supported targets,
availability and compatibility obligation. Exercise the fixture against
the staged SDK. Remove accidental exposure and migrate callers, examples
and SDK guidance with the change. Phase 10 audits these decisions and
the untouched surface.

## Phase 1 — Measure the existing graph

Complete. Both hosts reproduced the module dependency baseline.
The [qualification record](system-architecture-qualification.md) fixes the
baseline at `6ed5556a` with the Swift server and presentation corrections.
Both host roles reproduced the same 229-module report. Paired cold and
warm builds, staged SDK consumers, interface fingerprints, isolated edits
and [hosted results](system-architecture-qualification.md#historical-attribution)
establish the comparison for Phase 2. Keep the original Wayland selection.

The [runtime witnesses](system-architecture-qualification.md#runtime-witnesses)
record current ownership, lifetime, failure checks and missing evidence.
The compositor loaded client dispatch and relinked for a client edit
until Phase 2. Linux DMA-BUF code still rebuilds Android. Preserve
that control until the Vulkan split. Keep the intermittent Metal wait
failure open alongside the device evidence.

## Phase 2 — Enforce the graph

Complete. Collider [enforces the graph](../collider/collider-architecture.md#frameworks)
from evaluated declarations and compiler evidence. The Linux compositor
closure fell from 88 modules to 63. A [real client edit](system-architecture-qualification.md#real-client-and-control-edits)
preserved every server and compositor key. The public interface and
native library controls reached their intended consumers. Both hosted
roles verified the corrected graph. Each mixed dependency carries a
specific edge, reason and removal phase.
Keep actual dependencies explicit throughout. Enforce each final rule as
its last conflicting consumer moves. New violations fail immediately.
Check forbidden paths through imports, native linkage and runtime loading.
Keep the behavior checks for assumptions invisible to the graph with the
consumers they protect.

[Runtime assembly](../collider/collider-build-qualification.md#runtime-assembly)
preserved the installed digest without 93 transfers. The hosted rebuild
passed every job and reduced median and tail handoff delays. Unfinished
work stays [revision-local](../collider/collider-build-qualification.md#revision-isolation).
Both roles passed the [reliability controls](../collider/collider-build-qualification.md#reliability-controls)
and repeated every output in the paired selections. Keep full checks.
The [benchmark path](../collider/collider-build-qualification.md#benchmark-critical-path)
records the cost of waiting for publication and the open hosted comparison
after allowing local work to overlap it.

## Phase 3 — Establish the foundation

Continue [Web Phase 1](../platforms/web/nucleus-web-platform-plan.md#phase-1--run-portable-swift-outside-the-browser)
with each Foundation move. Preserve the [existing comparisons](system-architecture-qualification.md#wasm-portability)
as controls. Keep clock domains distinct and test checked byte sizes and explicit disposal
without assuming 64-bit pointers, file descriptors, threads, process exit
or a blocking wait. Test single-owner reentry and cancellation beside
native synchronization and sanitizer checks. Close Phase 3 only after
the portable Foundation consumer also links and runs outside a browser.

Keep primitive values, geometry, clocks, synchronization, diagnostics and
resource ownership usable without UI, graphics devices, application hosts
or desktop services. Put native clock reads, descriptor operations and
handle conversions in system adapters. Give each native resource one
closing owner and explicit borrowing rules. Test acquisition failure and
teardown after a borrow without requiring a window or graphics device.

Dismantle the mixed `NucleusAppHostProtocols` umbrella. Move each
definition with its consumers and remove the Foundation re-export.
Keep the [desktop consumer](../../integration-tests/public-source-contracts/Sources/DesktopClient/DesktopClient.swift)
able to supply a render wake sink through its supported product.

Input uses [NucleusInput.PhysicalKey](../../foundation/Sources/NucleusInput/PhysicalKey.swift)
from host values through [UI events](../../core/swift/Sources/NucleusUI/Event.swift).
The [native adapters](nucleus-runtime-architecture.md#package-graph)
own translation. Preserve this boundary when moving the remaining input
vocabulary out of the mixed types module.

Gate on a headless Foundation consumer on both roles, deterministic clock
and resource disposal tests, and a closure free of app hosts, UI, graphics
backends and desktop protocols. Keep driver discovery and launch
preferences out of Foundation. Verify [graphics independence](system-architecture-qualification.md#graphics-independence)
on native and standalone Wasm targets.

### Foundation ownership

At `ee793eb9` [NucleusTypes](../../foundation/Sources/NucleusTypes)
contains 46 public structs, 31 enums and two constants. Use these
owners for the moves. Helpers and extensions follow the values they
implement. A row assigns responsibility without requiring a module.
Check external use before moving or removing any public declaration.

| Owner | Current values and responsibilities |
| --- | --- |
| Foundation | [NucleusGeometry](../../foundation/Sources/NucleusGeometry/Geometry.swift) owns point, size, rectangle and transform independently of surfaces and displays. |
| Graphics | `Color.swift`, `ColorSpace.swift`, `Handles.swift`, `PaintCommands.swift` and `PaintPayload.swift`. Include color primaries, transfer functions, color descriptions, buffer pixel geometry and buffer identity. |
| Animation | Animation, Bézier and spring curves in `AnimationValues.swift`. |
| Composition | Layer key paths and implicit actions in `AnimationValues.swift`, layer and backdrop values, and context identity. Keep the choice to use the shell overlay in desktop assembly. |
| Windowing | Surface identity, surface and global logical geometry, window lifecycle events and updates. Input targets may name a surface without acquiring its host. |
| Input | Seat, device and input sequence identity, event kinds, modifiers, pointer buttons and tools, physical keys, scroll source and phase, and `ApplicationInputEvent`. Composed text travels separately from the physical key. |
| Presentation | Output identity, transform, scale, refresh rate, descriptor, output pixel geometry, global-to-output conversion and output damage. |
| Rendering | Upload kinds and records, synchronization tokens and the obligations to signal work and release uploaded data. |

Split [host protocols](../../foundation/Sources/NucleusAppHostProtocols)
with the same owners. Graphics takes pixel format, image, paint,
effect, snapshot and client surface registration and lifetimes.
Composition takes context allocation and implicit action registration.
Move each error with the operation that reports it. Presentation owns
frame targets, presentation clocks, topology and input latency records.
Application and windowing own their respective event sinks. Transfer
owns pasteboard access. Rendering defines upload and wake requirements.
Hosts supply the event-loop wake operation at assembly.

Use the [evdev edit](../collider/collider-build-qualification.md#independence-fixtures)
to distinguish the initial vocabulary move from a later translator edit.
The latter must leave portable input, UI and macOS compilation reusable.
Exercise the key through the native adapter and a text consumer.

## Phase 4 — Separate graphics, composition and presentation

Complete [graphics Phase 1](../graphics/graphics-backend-architecture-plan.md#phase-1--separate-build-inputs-and-rendering-ownership)
with the existing native targets. Prove distinct Skia configuration
inputs and reuse before adding alternative drawing implementations.
Preserve the Phase 3 standalone Wasm checks. Defer multi-backend
selection until two complete paths have passed on the same host.

Complete [Web Phase 2](../platforms/web/nucleus-web-platform-plan.md#phase-2--prove-portable-frame-preparation).
Exercise the same graph preparation on Wasm with a transient target and
asynchronous completion. Separate permission to draw, submission,
resource retirement and evidence of display. Require precise outcomes
when no display timestamp or persistent back buffer exists. Draw on
native targets through their existing execution paths throughout.

Define the boundaries for [incremental scene rendering](../graphics/incremental-scene-rendering-plan.md)
and [visual primitives and materials](../graphics/visual-primitives-and-materials-plan.md).
Distinguish immutable local visuals, shared presentation properties, derived
indices and target-specific work. Keep draw order, sampling scope, resource
identity and completion obligations explicit. Leave physical storage and
pass selection to rendering. Exercise the contracts on the existing frame
loop before the later rendering phases change execution.

Give graphics immutable image descriptions, drawing and color vocabulary.
Give typography font resolution, shaping and glyph layout contracts.
Keep native font discovery with the platform and concrete shaping and
rasterization with their backends. Put text editing above typography.
Animation owns interpolation and timeline sampling. Composition owns
layer identity, transactions and immutable revisions. Frame planning
consumes revisions, output capabilities and damage. Rendering owns the
execution graph, physical resource assignment and submission order.
Backends encode operations and report actual uses and completions.
Presentation owns timing, eligibility and display release.

Split the responsibilities of [RenderGPU](../../core/swift/Sources/NucleusRenderer/render/RenderGPU.swift)
by caller. Separate device and queue operations, drawing, external image
exchange and presentation. Supply client staging and direct scanout only
to consumers that use them. Exercise a composed Metal frame without
implementing either operation. Keep Graphite contexts, recorders, images
and recordings out of the device and presentation contracts. Keep SkSL
compilation with its backend and review any exposed source language as
specialist interop.

Establish the [native execution boundary](../graphics/native-render-execution-plan.md#invariant)
on the existing Graphite implementation. Separate a paint producer's
declared inputs and results from the recorder used to implement it.
Exercise image, coverage mask and destination-dependent drawing in a
device-free fixture. Build and link graph preparation without Skia,
Vulkan or Metal. Require one retirement authority across all operations
on a device. Keep the renderer independent of the public
[GPU programming model](#phase-9--separate-the-public-gpu-platform-from-the-engine).
Keep encoder selection, shader bindings and pipeline keys out of the SDK.

Move output color descriptions and external image layouts below the
renderer. Keep UI image conveniences above the neutral import contract.
The Linux integration validates DRM formats and manages descriptor
ownership. Give the shared upload path pixel layout, alpha semantics and
a storage lease. A client buffer reaches a backend through a validated
description and lease. Preserve synchronization, color metadata, damage
and final use across composition, direct scanout and capture. Keep Skia,
Vulkan and Metal handles inside the adapters that require them. Preserve
explicit specialist interop where the SDK review establishes an external use.

Preserve the [presentation failure cases](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases)
as responsibilities move. Carry the attachment's single release authority,
writable slot reservations, per-output damage and explicit frame outcomes
across the new boundaries. Preserve the source commits of repeated and
cached appearances. Keep callback pacing independent of presentation.
For [display composition](../desktop/compositor/display-composition-plan.md)
separate a validated allocation and its imports on each device from the
content and uses of one commit. Keep the authority to rebuild
an image independent of a disposable GPU view. A fixture must be able to
replace a view without losing a held source or rereading released pixels.
Describe visible contributions and authorized copy results independently
of GPU draws. A display can consume an image without a GPU command.

Gate on device-free scene, animation, color and damage tests, equivalent
rendering on the existing backends and correct release across failed
submission, scanout replacement and capture. Compare frame cost, copies,
allocations and visual results with Phase 1. Preserve the existing frame
loop until the [render plan](../graphics/render-concurrency-and-presentation-pipeline-plan.md)
changes scheduling.

## Phase 5 — Separate UI and application hosting

Allow a view to contribute independently changing visuals without requiring
a layer backing per element. Keep semantic gesture decisions, layout and
accessibility with the UI owner. Define the handoff of presentation intent,
viewport coverage and revisioned results for [native motion](../graphics/render-concurrency-and-presentation-pipeline-plan.md#phase-5--animate-and-scroll-on-the-render-executor).
Test detach and reuse while a result for an earlier identity is pending.

Keep view identity, environment, invalidation and lifetime together.
Separate layout, collections, controls, styling, navigation, presentation,
text editing, interaction and accessibility where their dependency sets
differ. Adapt semantic accessibility nodes to native APIs at the edge.
Keep layout provider selection compatible with the [NitroUI plan](../frameworks/nitro-ui/nitro-ui-platform-plan.md).
Retain one implementation of each feature. Make the view responsible
for native child order and layout membership. Define explicit child slots,
native root attachment, intrinsic invalidation and collection snapshots
with stable item identity, versions and reuse. Exercise move, resize,
recycle and detach in Swift alone. The later [native integration](../frameworks/nitro-ui/nitro-ui-native-integration-plan.md)
binds these behaviors to NitroUI. This phase requires no new renderer,
layout provider or JavaScript runtime.

Application owns launch, scenes and termination. Windowing owns lifecycle,
coordinates and event contracts. Hosts implement those contracts and
integrate with the available loop. Supply presentation through the window's target and
timing requirements. Keep device creation and concrete drawing backends
out of host lifecycle code. The product selects its host and integrations.
Preserve `import Nucleus`, automatic launch and an embedding host's loop.
Use the same window and render lifecycle for embedded and standalone UI
where their semantics coincide.

Start [Web Phase 3](../platforms/web/nucleus-web-platform-plan.md#phase-3--return-control-to-the-host).
Prove the same scene and UI state on a single-threaded Wasm executor
whose launch returns. Yield between bounded turns. Exercise late replies,
service denial, detachment during composition and accessibility actions
without blocking the caller. Keep browser event objects, promises and
permission rules out of views and responders.

Replay equivalent physical keys, unknown keys and composed text through
the Linux and macOS adapters into the same responder behavior. Verify
focus loss, input method cancellation and accessibility teardown with
an in-memory host, then repeat through the native host fixtures.

Gate on headless layout, text editing, focus, accessibility, collection
reuse and animation tests plus existing host launch and teardown fixtures.
Compare public source examples with Phase 1. Explain every changed symbol.

## Phase 6 — Consolidate platforms and bindings

Finish Web Phase 3 with an actual browser callback and a recording target.
Verify lifecycle, memory growth, JS reference disposal and resumption
without WebGPU. Keep browser imports out of standalone Wasm, host tool
code out of target artifacts and canvas policy out of the backend. Run
the [drawing trials](../platforms/web/web-platform-qualification.md#rendering-decision)
in Web Phase 4 after this gate. No production WebGPU implementation
is required to separate these dependencies.

Complete [Swift Vulkan Phases 1 and 2](../graphics/swift-vulkan-bindings-plan.md)
in order before moving the binding. Reconcile the renderer's feature
selection with device creation. Verify the registry model and C ABI on
the original paths, then repeat regeneration and target checks after
the move. Keep generator tools out of the target closure. Each integration
supplies its presentation and external image requirements before device
selection. The shared Vulkan backend combines them with rendering needs,
checks support and enables the required features. The binding describes
the foreign API and structural resource ownership. GPU retirement belongs
to the device owner. Defer changes in command encoding to the render sequence.

Move the Linux reactor, device access, D-Bus, accessibility projections
and Wayland client under their platform owners. Separate AppKit drawable
integration from Metal device operations and Android surface ownership
from Vulkan swapchain operations. Share Linux DMA-BUF import and export
where the application and compositor agree on ownership. Keep Wayland
commit and DRM plane policy separate. Adapters enforce use lifetimes
and translate failures.

Keep generated declarations, native shims and their regeneration inputs
together. Compile each portable contract without its OS implementation.

Gate on the existing combinations, including Android generation, conditional
imports, native link closure and SDK consumer builds. Prove that offscreen
rendering needs no window, Android performs no DMA-BUF discovery and the
Linux paths need no swapchain. Test host loss, callback teardown, failed
resource imports and missing required capabilities. Preserve the existing
[Linux application host](../platforms/linux/linux-app-host-plan.md) feature sequence.

## Phase 7 — Isolate compositor policy and mechanisms

Separate these responsibilities within the existing process and executor
assignments. Keep a single authoritative model for each surface, window,
seat and output. A protocol resource, a managed window and a scene node
have distinct lifetimes. Link them by checked identity and generation.

| Owner | Receives | Produces |
| --- | --- | --- |
| Wayland and independent Xwayland adapters | Native requests and lifecycle events | Validated operations, peer-specific responses |
| Input routing | Device samples, seat state and committed hit-test data | Ordered interaction and focus requests |
| Window policy | Requests, capabilities and current model | Placement, workspace, focus and permission decisions |
| Transaction owner | Decisions and surface commits | Coherent state changes and protocol obligations |
| Scene construction | Committed state | Revision, damage, visibility and hit-test data |
| Display scheduling | Output capabilities, revisions and deadlines | Plane assignments and presentation work |
| DRM and GPU adapters | Validated work and resource leases | Completion, failure and last-use records |
| Capture | Authorized selection and eligible revisions | Revocable frame leases and completion |

Keep the ordered scene authoritative across renderer replacement.
Give display scheduling the geometry, color, sampling dependencies and
generation needed to evaluate a complete plane assignment. The DRM
owner validates and commits that state. Only the display outcome can
identify which offered content reached a plane. Exercise the existing
single-primary path through these boundaries before expanding eligibility.

Extract XCB and Xwayland process management from the Wayland runtime.
Keep libinput device handling below routing. Policy imports neither
protocol nor GPU implementations. Scene construction has no DRM dependency.
DRM knows no workspace policy. Keep protocol serials, acknowledgements,
configure ordering and disconnect behavior in the adapters. Route shell
and shortcut actions through the same policy decisions with their own
authority checks. Keep runtime assembly limited to wiring, lifecycle and
coordination. No adapter receives arbitrary mutable access to the model.

Gate on equivalent maximize, focus and destruction outcomes through the
applicable Wayland, Xwayland and shell paths, including rejected requests.
Replay disconnect during configure, output removal during capture and
late completion after window replacement. Require independent server
interoperability and unchanged physical presentation behavior.

## Phase 8 — Separate shell, session and services

Give shell features UI, typed service projections and desktop surface
capabilities. Keep host-loop integration in one assembly point. Share
windowing with applications while retaining the shell's own event loop.
Move display-ready icon conversion above service data. Views never own
D-Bus calls, process handles, native rendering or Wayland dispatch.

Separate transport from message definitions, clients from service
implementations and configuration values from persistence. Session owns
supervision. Each service validates authority at receipt. Never confer
privilege through access to a Swift module. Preserve the existing session
and shell contracts and recovery behavior.

Separate the compositor and first-party shell install closures. Keep
session supervision, shell selection and readiness independent of a
particular UI implementation. Exercise an explicitly selected alternative
without starting the default shell. Preserve trusted native recovery when
the selected shell is absent. Document the resulting session contract.
Do this with the current Swift shell. The [NitroUI evaluation](../desktop/shell/nitroui-shell-plan.md)
consumes the boundary later.

Gate on a working compositor without the shell, shell restart without
client loss, service disconnect and reconnection, rejected unauthorized
operations, and lock and capture revocation. Exercise the same host
lifecycle with an ordinary application.

## Phase 9 — Separate the public GPU platform from the engine

Review device selection and resource lifetime against the WebGPU
capability and loss cases in the [Web plan](../platforms/web/nucleus-web-platform-plan.md#phase-4--select-and-qualify-webgpu-drawing).
Test a delayed device, restricted limits, an unavailable operation and
loss before completion. Keep native queues, memory models, external
handles, shader formats and timing extensions explicit. A WebGPU
renderer neither requires nor establishes public GPU product support.

Complete [product boundary](../engine/nucleus-engine-product-boundary-plan.md)
Phases 1 and 2 in order, then its Phase 3 together with
[GPU Phase 1](../graphics/nucleus-gpu-plan.md). Require the licensing and dependency
evidence before moving sources. Finish the split before the Phase 10
audit and the first ABI baseline.

Separate general device discovery, memory accounting, external images,
synchronization, profiling and presentation contracts from game-specific
shaders, frame loops, scene management and content. Preserve native queue
and synchronization capabilities. Keep the engine renderer and desktop
frame planner independent.

Keep the renderer and public GPU programming model independently usable.
Share device discovery, allocation, synchronization or lifetime mechanisms
below both contracts only where their ownership and failure rules agree.
Each device owner retains queue authority and retires its own work.
Review image exchange with the renderer as a second consumer.
The [draw fixture](../graphics/swift-vulkan-qualification.md#command-cost)
preceding the compositor experiment introduces the internal
[shader build](../graphics/nucleus-gpu-plan.md#renderer-shader-build).
Keep its implementation with that fixture and preserve the Phase 10
API review and the later public Vulkan backend milestone.

Use a standalone GPU client and a composited image consumer to prove
resource exchange, synchronization, resize, cancellation and retirement.
Measure copies, stalls and retained storage. Keep general GPU modules free of
dependencies on engine-specific code. Isolate existing shader defaults
in the engine-facing layer and require the general device API to accept
caller-provided libraries.

Gate on a standalone GPU consumer with its own shader library and no
engine, UI or renderer dependency. Build the desktop renderer without
the public GPU facade or its programming model. Join the two through a
composited viewport and prove ordering and exactly-once release under
consumer and device loss.

Replace the public NucleusEngine product with NucleusGPU and migrate
every platform caller. Move engine shaders, layout types and their tests
to the private consumer. Remove bundled shader defaults, old module names
and engine-specific dependencies from the platform and SDK export.

Use a staged SDK from the same revision for independent public fixtures
and separate downstream shader qualification. Record the artifact identity
and results on each side. Public builds never require private access.
Require both results to close the migration. Repeat consumer qualification
against the published version in frameworks Phase 7.

## Phase 10 — Finish the hierarchy and audit the SDK

Compare the portable API and actual runtime imports across native and
Wasm builds. Review every target-only symbol, including asynchronous
services, for availability and documented failure behavior. Run the
returning-host fixture and audit the staged Web application if available.
Keep [browser delivery](../README.md#web-applications) a separate support
decision. Retain a real native control for advanced capabilities.

Confirm an owner for every build, distribution and cross-product
qualification asset. Weigh the maintenance benefit of each remaining
move against its path churn and recurring build cost. For each move,
update all path consumers together, including bootstrap, role declarations,
cache inputs, generated files, BSP, CI, hooks, packaging, submodules,
fixtures, agent guides and documentation. Keep the installed Collider
command usable from a fresh checkout and existing worktrees. Verify
generation from clean inputs and reuse of unaffected products.

Reconcile the per-change reviews with every public module, re-export and
exposed type on each platform. Apply the same [consumer review](#review-each-change)
to any remaining surface. Classify each entry as product facade,
specialist API, internal implementation or platform adapter.
Keep a specialist public only for an independently demonstrated
consumer need. Audit Wayland host types, IPC transport, DMA-BUF, Metal,
GPU profiling and shaders individually. Move accidental exposure behind
owned values and capabilities. Preserve documented behavior, record
intentional breaks and migrate all in-tree consumers together.

Run each of the five post-split product fixtures, including NucleusGPU,
on the targets that product supports. Gate on verified Swift interfaces,
SDK export and third-party consumption without checkout access.
Compare clean and incremental builds, startup, loaded libraries, memory,
interaction and frame costs against both the Phase 1 and Phase 2 baselines
under matched conditions. Replay the affected release paths to catch
small costs that accumulated across successive module splits.
Resolve regressions before acceptance. Remove all temporary edge exceptions
and close the Phase 1 findings with their behavior and reuse evidence.
Update the architecture documents and hand the ownership map to desktop
concurrency. Recheck every pending plan against the resulting paths and API.

## Phase 11 — Establish the external contract

Distinguish Swift source compatibility from native binary evolution and
from compatibility of a Wasm artifact with its loader and imports.
Require a clean consumer and the appropriate artifact checks for every
claimed target. The [frameworks plan](../frameworks/nucleus-frameworks-plan.md)
owns native publication and the Web plan owns the later Web slice.

As part of frameworks Phase 6, regenerate the approved surface after any
intervening changes. Require review of each difference from Phase 10.
Exercise API and ABI diagnostics, availability, cross-compiler consumption
and release performance before accepting the baseline. Verify that the baseline contains NucleusGPU and excludes the retired
engine facade and shader modules.

Gate on the [frameworks Phase 6 evidence](../frameworks/nucleus-frameworks-plan.md#phase-6--set-the-abi-and-performance-policy).
Move permanent graph rules into Collider architecture, ownership into
runtime architecture and the public contract into SDK documentation.
Frameworks Phase 7 owns publication.
