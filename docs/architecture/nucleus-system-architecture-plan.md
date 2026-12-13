# Nucleus system architecture plan

Status: active. Phase 1 measures the current graph with the
[presentation contract](nucleus-runtime-architecture.md#rendering-and-presentation) in place.
Complete Phases 1 through 10 before [desktop concurrency](../desktop/desktop-concurrency-plan.md).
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

## Target repository

Organize source by ownership. These are destinations for current code.
Create a framework only for a distinct dependency, responsibility, reuse,
visibility, toolchain or testing boundary. Use directories inside a module
when features share those constraints. Keep focused tests, benchmarks and
sanitizer harnesses with their owner.

| Destination | Responsibility and current sources |
| --- | --- |
| `frameworks/foundation`, `system`, `diagnostics` under `frameworks/` | Portable values, clocks, synchronization, resource ownership and observation from `foundation/` and the portable parts of `core/foundation/` |
| `frameworks/graphics`, `typography`, `animation`, `composition`, `rendering`, `presentation` | Drawing through frame planning from `core/swift/` and portable renderer and text code from `core/render-cxx/` |
| `frameworks/input`, `accessibility`, `windowing`, `application`, `ui`, `desktop` | Portable interaction, application and desktop capabilities from core, window client and desktop frameworks |
| `frameworks/ipc`, `configuration` | Reusable transport mechanisms and configuration vocabulary from `ipc/` and `config/` |
| `frameworks/gpu` | General GPU capabilities from `engine/` at the [engine separation](../engine/nucleus-engine-product-boundary-plan.md#phase-3--split-the-engine-from-the-platform) |
| `platforms/{linux,macos,android}/` | Per-platform host, system, input, graphics, display, accessibility and service adapters from `platform-linux/`, `window-client/` and core host trees |
| `desktop/{compositor,shell,session,services,contracts}/` | Linux desktop policy, products, supervisors, service implementations and their messages from compositor, shell, session, config, IPC and Linux trees |
| `bindings/` | Foreign API bindings and their generators from Swift Wayland, Vulkan, Tracy and CEF. Keep vendor checkouts under their pinned submodule ownership |
| `products/` | Supported product facades and host selection from core and the current `desktop/Sources/`. Executable assembly stays with the owning runtime |
| `development/` | Collider, shared generators, diagnostics tooling and pinned toolchain inputs from `collider/` and `swift-sdk/` |
| `qualification/` | Cross-product fixtures, SDK integration, interoperability, performance, reliability and safety scenarios |
| `distribution/` | SDK payload from `sdk-package/`, packaging and installation assets |

Keep `docs/`, `third-party/` and stable bootstrap commands under `tools/`
at the root. Move each source once with its owner. Do not create empty
platforms, duplicate implementations or forwarding modules. Rename a Swift
module only when its contract requires it. A directory move alone preserves
the import name. Keep the Go module import identity independent of its path.

For every cut, capture the affected product closures and workloads before
the change. Replace the old path and update its callers, generated inputs,
tests and documentation in the same change. Exercise the actual consumer
and its failure path. Compare the same workload on the same configuration
against both the preceding cut and Phase 1. Investigate changes beyond
measured run-to-run variation. Retain independent device tests where a
fixture cannot establish timing, scanout or interoperability. Record
unavailable hardware evidence as outstanding.

## Phase 1 — Measure the existing graph

Run [module dependency Phase 1](module-dependency-plan.md) on the qualified
Swift server and presentation path. Repeat the [Collider fixtures](../collider/collider-build-performance-plan.md#phase-2--establish-the-baseline-and-invalidation-fixtures)
against this graph. The [server qualification](../desktop/wayland/wayland-server-qualification.md#open-evidence)
left the cutover's build reuse unmeasured. Separate the effects of the
server cutover, presentation corrections and earlier build-tool changes on
invalidation here. Preserve this
baseline for comparison with the optimized graph at the end of Phase 2.

Record the products each host actually builds, their active dependencies
and the current external API. Trace a headless tool, an application on
each host, a shell panel, a compositor client frame and an engine viewport
or the closest existing GPU fixture. Record missing scenarios explicitly.

For each stateful subsystem record its mutable owner, current executor,
borrowed and transferred values, completion and cancellation, bounded
capacity, trusted native calls, recovery and observable progress. Link to
existing ownership contracts. Include destructors and callbacks. Keep
unknowns visible until the relevant phase proves the contract.

Gate on reproducible graph and performance baselines and an owner for every
production, generator, test and distribution target. Preserve the Wayland
server's qualification workloads for comparison.

## Phase 2 — Enforce the graph

Complete the [module dependency plan](module-dependency-plan.md). Remove
unconsumed dependencies before moving code. Give each existing violation
of the target domain rules a specific edge, reason and removal phase.
Keep actual dependencies explicit throughout. Enforce each final rule as
its last conflicting consumer moves. New violations fail immediately.

Then complete [Collider build performance](../collider/collider-build-performance-plan.md)
Phases 5–7. Record the optimized baseline before moving domains. For
each Phase 3–10 split or merge, predict affected operations, compare
actual keys and validation scope, and measure critical path, compiler
work, publication overhead and runtime costs. Account separately for
one-time path churn and recurring edit costs. Revisit boundaries that
regress the measured budgets while preserving ownership rules.

Gate on exact active imports, passing architecture fixtures and unchanged
product behavior. A client-only change must no longer invalidate a server
through an unused application umbrella dependency.

## Phase 3 — Establish the foundation

Keep primitive values, geometry, clocks, synchronization, diagnostics and
resource ownership usable without UI, graphics devices, application hosts
or desktop services. Separate portable semantics from OS handles. Give
each native resource one closing owner and explicit borrowing rules.

Dismantle the mixed `NucleusAppHostProtocols` umbrella. Move pixel format,
image and effect registration to graphics, output timing to presentation,
event and window sinks to application and windowing, pasteboard to transfer
contracts and client surface binding to graphics. Move each
definition with its consumers and remove the Foundation re-export.
Classify every remaining `NucleusTypes` declaration by its semantic owner.

Gate on a headless Foundation consumer on both roles, deterministic clock
and resource disposal tests, and a closure free of app hosts, UI, graphics
backends and desktop protocols.

## Phase 4 — Separate graphics, composition and presentation

Define the boundaries for [incremental scene rendering](../graphics/incremental-scene-rendering-plan.md)
and [visual primitives and materials](../graphics/visual-primitives-and-materials-plan.md).
Distinguish immutable local visuals, shared presentation properties, derived
indices and target-specific work. Keep draw order, sampling scope, resource
identity and completion obligations explicit. Leave physical storage and
pass selection to rendering. Exercise the contracts on the existing frame
loop before the later rendering phases change execution.

Give graphics immutable image descriptions, drawing and color vocabulary.
Give typography font resolution contracts, shaping and glyph layout.
Put text editing above them. Put interpolation and timeline sampling in
animation. Composition owns layer identity, transactions and immutable
revisions. Frame planning consumes revisions, output capabilities and
damage. Rendering owns the execution graph, physical resource assignment
and submission order. Backends encode operations and report actual uses
and completions. Presentation owns timing, eligibility and display release.

Establish the [native execution boundary](../graphics/native-render-execution-plan.md#invariant)
on the existing Graphite implementation. Separate a paint producer's
declared inputs and results from the recorder used to implement it.
Exercise image, coverage mask and destination-dependent drawing in a
device-free fixture. Require graph preparation without Skia, Vulkan or
Metal imports and one retirement authority across all device operations.
Keep encoder selection, shader bindings and pipeline keys out of the SDK.

Move output color descriptions and external image layouts below the
renderer. Keep UI image conveniences above the neutral import contract.
A client buffer reaches a backend through a validated description and
lease. Preserve synchronization, color metadata, damage and final use
across composition, direct scanout and capture. Keep Skia, Vulkan and
Metal handles inside the adapters that require them. Preserve explicit
specialist interop where the SDK review establishes an external use.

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
coordinates and event contracts. Hosts implement those contracts. The
product selects its host. Preserve `import Nucleus` and automatic launch.
Use the same window and render lifecycle for embedded and standalone UI
where their semantics coincide.

Gate on headless layout, text editing, focus, accessibility, collection
reuse and animation tests plus existing host launch and teardown fixtures.
Compare public source examples with Phase 1. Explain every changed symbol.

## Phase 6 — Consolidate platforms and bindings

Complete [Swift Vulkan Phases 1 and 2](../graphics/swift-vulkan-bindings-plan.md)
in order before moving the binding. Reconcile the renderer's feature
selection with device creation. Verify the registry model and C ABI on
the original paths, then repeat regeneration and target checks after
the move. Keep generator tools out of the target closure. The Vulkan
adapter owns platform requirements. The binding describes the foreign
API and structural resource ownership. GPU retirement belongs to the
device owner. Defer changes in command encoding to the render sequence.

Move the Linux reactor, device access, D-Bus, accessibility projections
and Wayland client under their platform owners. Bring AppKit, Android
host and platform graphics implementations into the same layout. Keep
Vulkan's shared Linux and Android implementation single. Adapters enforce
use lifetimes and translate failures.
Keep generated declarations, native shims and their regeneration inputs
together. A platform-neutral contract never needs an OS implementation
to compile.

Gate on the real platform matrix, including Android generation, conditional
imports, native link closure and SDK consumer builds. Test host loss,
callback teardown and failed resource imports. Preserve the existing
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

Complete [product boundary](../engine/nucleus-engine-product-boundary-plan.md)
Phases 1 and 2 in order, then its Phase 3 together with
[GPU Phase 1](../graphics/nucleus-gpu-plan.md). Require the licensing and dependency
evidence before moving sources. Finish the split before the Phase 10
inventory and the first ABI baseline.

Separate general device discovery, memory accounting, external images,
synchronization, profiling and presentation contracts from game-specific
shaders, frame loops, scene management and content. Share a mechanism
only when both consumers require the same semantics. Preserve native
queue and synchronization capabilities. Keep the engine renderer and
desktop frame planner independent.

Preserve the device and queue authority of the existing renderer.
Review image exchange and synchronization with the renderer as a second
consumer. The [draw fixture](../graphics/swift-vulkan-qualification.md#command-cost)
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

Gate on a passing standalone consumer with its own shader library, a
working composited viewport and no engine-specific dependency in the
general GPU closure. Preserve ordering and exactly-once release under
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

Move remaining build, distribution and cross-product qualification assets.
Update all path consumers together, including bootstrap, role declarations,
cache inputs, generated files, BSP, CI, hooks, packaging, submodules,
fixtures, agent guides and documentation. Keep the installed Collider
command usable from a fresh checkout and existing worktrees. Verify
generation from clean inputs and reuse of unaffected products.

Review every public module, re-export and exposed type on each platform.
For each record its external use case, consumer fixture, owning product,
supported platforms, availability and compatibility obligation. Classify
as product facade, specialist API, internal implementation or platform
adapter. Keep a specialist public only for an independently demonstrated
consumer need. Audit Wayland host types, IPC transport, DMA-BUF, Metal,
GPU profiling and shaders individually. Move accidental exposure behind
owned values and capabilities. Preserve documented behavior, record
intentional breaks and migrate all in-tree consumers together.

Run the five post-split product fixtures, including NucleusGPU, on each
supported target. Gate on verified Swift interfaces, SDK export and
third-party consumption without checkout access.
Compare clean and incremental builds, startup, loaded libraries, memory,
interaction and frame costs against both the Phase 1 and Phase 2 baselines under matched conditions.
Resolve regressions before acceptance. Remove all temporary edge exceptions.
Update the architecture documents and hand the ownership map to desktop
concurrency. Recheck every pending plan against the resulting paths and API.

## Phase 11 — Establish the external contract

As part of frameworks Phase 6, regenerate the approved surface after any
intervening changes. Require review of each difference from Phase 10.
Exercise API and ABI diagnostics, availability, cross-compiler consumption
and release performance before accepting the baseline. Verify that the baseline contains NucleusGPU and excludes the retired
engine facade and shader modules.

Gate on the [frameworks Phase 6 evidence](../frameworks/nucleus-frameworks-plan.md#phase-6--set-the-abi-and-performance-policy).
Move permanent graph rules into Collider architecture, ownership into
runtime architecture and the public contract into SDK documentation.
Frameworks Phase 7 owns publication.
