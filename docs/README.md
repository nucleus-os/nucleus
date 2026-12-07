# Nucleus documentation

## Invariant

Architecture and contract documents describe the current system. An implementation plan begins with one lifecycle status: `active`, `deferred`, `complete`, or `superseded by <document>`. Deferred plans are valid future work but do not participate in the current execution sequence. Completed migration diaries are deleted once their durable invariants have moved into an architecture or contract document.

## Current architecture and contracts

- [Runtime architecture](nucleus-runtime-architecture.md)
- [Single-root SwiftPM architecture](single-root-swiftpm-architecture.md)
- [Collider architecture](collider-architecture.md)
- [SwiftPM overlay driver](swiftpm-overlay-driver-architecture.md)
- [NucleusUI API contract](nucleus-ui-api-contract.md)
- [NucleusUI graphics contract](nucleus-ui-graphics-contract.md)
- [Application runtime](app-runtime-roadmap.md)
- [UI authoring model](ui-authoring-model.md)
- [Bounds-origin model](bounds-origin-model.md)
- [Image loading](image-file-loading.md)
- [Configuration system](compositor-configuration-system.md)
- [Session contract](nucleus-session-contract.md)
- [Shell-agnostic compositor boundary](shell-agnostic-compositor-architecture.md)
- [Shell architecture](shell-architecture.md)
- [Direct scanout](direct-scanout.md)
- [Render benchmarking](render-benchmarking.md)
- [DRM color debugging](drm-color-debugging.md)
- [Accessibility](accessibility-architecture.md)
- [Collider build storage](collider-build-storage-architecture.md)
- [NucleusStorage volume](nucleus-storage-volume.md)
- [Swift Wayland architecture](swift-wayland-architecture.md)

## Active execution plans

Execute these phases in the declared order. Content-based build identity
and two-checkout reuse are established.
Package qualification now resolves exact artifacts and provenance from the
read-only product store without producer workspaces; both architectures pass
all three package-family qualifiers. Linux product delivery -- signed,
versioned repositories and their publication -- waits until Nucleus is
distributed to Linux users (see Deferred product plans). The engine's first
layers are in `engine/` as `NucleusEngine`, protected main publishes the macOS
SDK to `nucleus-os/nucleus-sdk`, and Homo Infinitus builds against the
published SDK; Cutaway is the first sample in `nucleus-os/samples`, and the
engine core continues with the scene, asset, and bake port.

The [placement-independent build plan](placement-independent-build-plan.md)
records reuse in both local/automated orderings, product-store byte agreement,
and deliberate package reproduction. Delivery still needs to require that
reproduction evidence. The [hosted CI plan](hosted-ci-plan.md) moves every CI
job to GitHub-hosted runners, where products fetched by task identity carry
warm state between machines. The macOS host-tool VM phase remains deferred
until host execution produces a delivered artifact.

The [CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md)
defines independently collected, attempt-scoped evidence for every
verification below.

### Sweep latency

Every other plan lands through the sweep, so its latency comes first.

1. Complete the [Collider complete failure reporting plan](collider-complete-failure-reporting-plan.md):
   a failed task blocks only its dependents, a Swift package build reports
   every failing module, and one red run shows every breakage.
2. Complete the [sweep latency plan](sweep-latency-plan.md): identify host
   Swift work and tests by what they read, size and admit container work
   concurrently within the machine, retire the remaining forced tasks, and
   shrink the fixed cost of a CI run.

### macOS application host

1. Complete Phase 6 of the
   [Swift SDK distribution plan](swift-sdk-distribution-plan.md): every
   published SDK version carries a DocC site of the supported surface on the
   SDK repository's GitHub Pages.

### Linux SDK

The published SDK builds on Linux with a stock Swift toolchain, as on macOS.

1. Complete the [Linux stock toolchain plan](linux-stock-toolchain-plan.md):
   Linux builds with libstdc++ and the official Swift runtimes, and Nucleus
   stops compiling its own.
2. Complete the [Linux application host plan](linux-app-host-plan.md):
   `App.main()` launches a standard Wayland client with input, text input,
   clipboard, and DMA-BUF external images.
3. Complete Phase 7 of the
   [Swift SDK distribution plan](swift-sdk-distribution-plan.md): the Linux
   manifest closure, the static-library artifact bundle, and Linux consumer
   and samples checks.

### React Native SDK

A React Native application builds against the published SDK and npm packages
on macOS and Linux, shown by a sample in `nucleus-os/samples`. It follows the
Linux SDK above.

1. Complete the [React Native platform completion plan](react-native-platform-completion-plan.md):
   scrolling, faithful text, text editing, and image loading, on the lanes
   that build React Native.
2. Complete the [React Native JavaScript thread plan](react-native-javascript-thread-plan.md):
   each runtime on a JavaScript thread of its own, mounting and Reanimated on
   the main actor, and a view that keeps drawing while the debugger pauses.
3. Complete the [React Native development mode plan](react-native-development-mode-plan.md):
   every development module method, the developer menu, the element
   inspector, and React Native DevTools against the running Hermes runtime.
4. Complete Phases 7 and 8 of the
   [macOS Metal app host plan](macos-metal-app-host-plan.md): text input,
   pasteboard, accessibility, and menus, then React Native on macOS.
5. Phases 3 through 6 of the [React Native SDK plan](react-native-sdk-plan.md):
   the exported native stack and `hermesc`, the bundling plugin, lockstep npm
   publication, and the `react-native-basics` sample.
6. Phases 1 and 2 of the [Nitro plan](nitro-plan.md): the `nucleus-os/nitro`
   fork with its core on macOS and Linux, installed in the React Native
   runtime, and the `@Nucleus` platform with NucleusUI hybrid views.
7. Complete the React Native SDK plan with Phase 7: application and library
   modules and views through Nitro, published with the SDK and shown in the
   sample.

### Upstream convergence

1. Phase 1 of the [Skia and CEF upstream convergence plan](skia-and-cef-upstream-convergence-plan.md):
   core Skia on its newest milestone, unmodified, once Phase 1 of the Linux
   stock toolchain plan is complete.
2. Phase 2 of that plan: CEF from its official binary distributions, with the
   Chromium build pipeline and every Chromium-stack fork deleted.

### Engine

1. Complete the [engine core](nucleus-engine-core-plan.md): the scene,
   asset, bake, and renderer port,
   the world runtime, the Vulkan backend with Slang, and physics and audio.
2. Complete the [Nitro plan](nitro-plan.md): first-party modules on Nitro,
   then engine contexts, commands, and the editor proxy.
3. Complete [engine scripting](nucleus-engine-scripting-plan.md): the
   deterministic TypeScript gameplay runtime, state-preserving reload, and
   React Native UI over the world.
4. Complete [engine typed shaders](nucleus-engine-typed-shaders-plan.md): GPU
   layouts derived from component schemas, TypeScript shader functions
   translated to Slang, and declarative compute passes, materials, and post
   effects with shader reload.
5. Complete [engine projects and editor](nucleus-engine-projects-and-editor-plan.md):
   the `nucleus` project tool on Collider's engine libraries, one generated
   command surface for the editor, the CLI, MCP, and agent skills, the
   scenario, time-travel, and capture verification loop, the runtime-hosting
   editor with agent change review, addons, export, and published tools, with
   Cutaway and Homo Infinitus as projects.
6. Complete [engine gameplay foundations](nucleus-engine-gameplay-foundations-plan.md):
   skeletal animation and its control with first-person view models, piloted
   walking machines, driven vehicles, and buoyant aircraft; navigation and
   crowds; combat queries and abilities; visual effects; a simulated wind
   field and environment, streamed terrain, cloud, translucent growth, and
   thermal view rendering; spatial audio with dialogue; and seeded stage
   generation with sweeps over seeds, proven in a playable generated run.
7. Complete [engine content authoring](nucleus-engine-content-authoring-plan.md):
   procedural modeling in TypeScript, look-development captures and metrics,
   spatial queries and rule placement, scene checks, variant contact sheets,
   and art direction.

### Asset forge

1. Complete the [asset forge](nucleus-engine-asset-forge-plan.md): the
   `nucleus-forge` control plane and its model-server protocol, installable
   model server packages on any enrolled machine, evaluation and the qualified
   reference set, declarative pipelines, GPU scheduling, vision-model and human
   review, and publishing into projects.
   Phases 1 through 6 depend on no engine phase; Phase 7 follows engine core
   Phase 3, projects and editor Phases 3 and 9, and content authoring Phase 2.

### Developer workflows

1. Phases 3 through 5 of the
   [Linux x86_64 build host plan](linux-x86-64-build-host-plan.md): build
   roles in place of compile-time platforms, the bubblewrap build sandbox, and
   the native Linux graph, on hosted runners and the developer's Linux machine.
2. Complete the [hosted CI plan](hosted-ci-plan.md): probe the hosted runners,
   fetch products by task identity from GHCR, run protected main as hosted
   role jobs with Linux and Android leaving macOS, retire every self-hosted
   runner, builder account, and machine store, and qualify hardware by hand.
   The Linux x86_64 build host plan's Phases 7 and 8 land inside it.
3. Complete [contributor CI](contributor-ci-plan.md): every pull request runs
   the role jobs on standard hosted runners, reading protected-main's products.
4. Complete [Collider architecture simplification](collider-architecture-simplification-plan.md)
   against the qualified nightly lifecycle.
5. Complete [Linux distribution](linux-package-distribution-and-update-plan.md)
   Phase 9, development generations beside the installed session on the
   developer's Linux machine.
6. Complete [Collider planning latency](collider-planning-latency-plan.md):
   the persistent input index that makes warm planning fast with no daemon.
7. Complete Phases 1 through 5 of the [Collider UI](collider-ui-plan.md):
   Collider's observation output, the Swift Collider client, run navigation,
   live logs, and the task graph view on the native NucleusUI API.
8. Complete the [Nucleus terminal](nucleus-terminal-plan.md): the pinned
   libghostty-vt core and Zig toolchain, the Swift PTY, and `TerminalView`,
   shared by the Collider UI and the game engine's debug console.
9. Complete Phase 6 of the [Collider UI](collider-ui-plan.md), its terminal
   pane.

### Platform completion and build performance
1. Complete [macOS Metal app host](macos-metal-app-host-plan.md) Phase 9
   for application bundles.
2. [RN networking, WebSocket, and Blob modules](rn-networking-and-websocket-plan.md)
3. [Android Swift/Java end-to-end qualification](android-swift-java-qualification.md)
4. [Android render stack](android-render-stack-plan.md)
5. [Render concurrency and presentation pipeline](render-concurrency-and-presentation-pipeline-plan.md)
6. [GPU driver capability adoption](gpu-driver-capability-adoption-plan.md)
7. [Native shell completion](native-shell-completion-plan.md)
8. [Screen capture and recording](screen-recording-plan.md)
9. [View pixel alignment](view-pixel-alignment-plan.md)
10. [Glyph dilation](text-glyph-dilation-plan.md)
11. Stage [npm native sources](npm-native-sources-plan.md) so JavaScript-only
    changes leave native builds and their fetched products untouched.
12. Complete the [sanitizer lanes](sanitizer-lanes-plan.md): sanitizer
    runtimes in the Linux Swift SDK, every sanitizer selection passing, and
    sanitizers in the protected-main sweep.
13. Complete the [build storage lifecycle](collider-build-storage-lifecycle-plan.md):
    measure container overhead, key build trees by role, retain images by
    reference, and collect after every successful graph command in a
    development store.

### Qualification sequence

These qualification plans execute after their corresponding implementation
inputs are available; binding their evidence to package cohorts is part of the
deferred Linux product delivery:

1. [Swift target SDK and Skia](swift-sdk-and-skia-qualification-plan.md)
2. [Visibility and native linking](visibility-and-native-link-qualification-plan.md)
3. [Wayland compositor residual behavior](wayland-compositor-residual-qualification-plan.md)

## Completed architecture consolidation

- [Build consumption identity](build-consumption-identity-plan.md) made a task
  identified by its own semantic configuration and the content of the artifacts
  it consumes, rather than by the recipe that produced them. Ordering and
  package preparation establish readiness without becoming semantic inputs, a
  consumer waits for its producers before its final assessment, and an
  unchanged published artifact stops invalidation at that boundary. Two
  consecutive sweeps separate what that costs once from what it costs
  thereafter: a change to the execution encoding re-derived every container
  task, and a change of comparable size to one component invalidated that
  component and its consumers alone.
- [Task scheduling objective](task-scheduling-objective-plan.md) gave the
  scheduler a second objective beside makespan: a run that is going to fail
  should say so early. It records what each task waited for scheduling
  separately from what the graph made it wait for, places a whole-machine
  barrier when the machine is already idle rather than wherever it sorts,
  separates the invariant a task checks from the state it changes, and keeps
  the measurements a failing run took instead of discarding them with the
  failure.
- [Container mount scope](container-mount-scope-plan.md) gave every container
  the mounts its task declares rather than the checkout root, taking a complete
  packaging run from exhausting the host open-file table to ten percent of it;
  made a run superseded only by a change to source it read rather than by any
  change in the checkout; and made an execution that reaches what its action
  did not declare fail before it starts.
- [Swift target SDK Ubuntu rebase](swift-target-sdk-ubuntu-rebase-plan.md)
  built the Linux target sysroot from the release the builder image runs, moved
  the ABI baseline to the glibc that sysroot carries, and closed the sysroot
  over both graphs that decide what a product may link: the pkg-config graph a
  `.pc` file's `Requires.private` declares, and the transitive dynamic closure
  payload assembly walks.
- [Collider throughput optimization](collider-throughput-optimization-plan.md)
  established concurrent architecture packaging, single-materialization
  payloads, independently cached family adapters, bounded control-only batches,
  deterministic fast compression, narrow packaging-tool relinking, measured
  package stages, and zero-write product-store reuse.
- [Runtime test seam consolidation](runtime-test-seam-consolidation-plan.md)
  removed alternate runtime invariants, silent in-memory defaults, production
  test factories and hooks, injected native allocators, and test support from
  production source trees.
- [Linux lane configuration](linux-lane-configuration-plan.md) gave each
  architecture one Linux build context. Three lanes had taken `.debug` from an
  omitted default while the release gates asked for `.release`, so one package
  closure compiled twice per sweep -- 5,140 targets and 6,872 of a graph that
  overlaps almost entirely. Converging them cost no checking, because
  first-party Swift declares no `assert` and its preconditions are retained in
  release, and it required removing the two lifetime defects that debug timing
  had been concealing: a deinitializer reaching outward through an `unowned`
  reference, and server-side globals discarded by `_ = globals` rather than kept
  alive.
- [Task identity precision](task-identity-precision-plan.md) gave one active
  Swift SDK generation one identity whichever path established it, and faced the
  SDK with a native sysroot so the six C and C++ components that read only the
  sysroot no longer re-key on changes confined to the Swift half. A comment
  appended to a validation script had dirtied all sixteen SDK consumers on both
  architectures; it now dirties none.
- [Collider process execution](collider-process-execution-plan.md) put every
  child process on one concurrently drained mechanism, made the source-identity
  path async so planning no longer blocks a cooperative thread, gave the
  persistence and command layers an execution entry point, and left one
  definition of what environment a child may inherit.
- [Apple Swift package adoption](swift-package-adoption-plan.md) moved the
  exposed complete-span byte readers onto `swift-binary-parsing` and generated
  `SwiftProtobuf` types, replaced parallel keyed and ordering state with ordered
  collections and a deque, moved every residual manual lock onto
  standard-library `Mutex`, and replaced the Collider progress side task with
  one explicitly terminating merged sequence.
- [Wayland protocol coverage](wayland-protocol-coverage-plan.md) is complete for
  current consumers; future protocols require a named product consumer.
- [Trackpad gestures](compositor-trackpad-gestures.md) are complete.
- [Collider ratatui TUI](collider-ratatui-tui-plan.md) is superseded by the
  [Collider UI](collider-ui-plan.md).
- The [GitHub Actions self-hosted CI plan](github-actions-self-hosted-runner-plan.md)
  and the [CI and development separation plan](ci-and-development-separation-plan.md)
  are superseded by the [hosted CI plan](hosted-ci-plan.md), whose Phase 5
  moves their durable contracts into `ci-architecture.md` and deletes them.

## Deferred product plans

- Linux product delivery waits until Nucleus is distributed to Linux users.
  Protected-main verification keeps building the native packages and
  qualifying their install, upgrade, downgrade, and removal lifecycle
  meanwhile. It then resumes in this order:
  1. Phase 5 of the
     [Linux package distribution and update plan](linux-package-distribution-and-update-plan.md):
     authenticate protected-main inputs at the reservation authority, finalize
     the exact payloads under reserved `YYYY.MM.DD.N` versions, qualify those
     final bytes, and assemble signed repository snapshots and enrollment
     packages offline. Phase 5 of the
     [placement-independent build plan](placement-independent-build-plan.md)
     lands with it as signing admission's reproduction evidence.
  2. Phase 6 of the
     [Linux distribution portability plan](linux-distribution-portability-plan.md):
     qualify each unchanged artifact digest across the declared distribution
     matrix from the signed snapshots.
  3. The qualification sequence below, with its evidence bound to the exact
     package cohorts, including the by-hand hardware records of Phase 6 of the
     [hosted CI plan](hosted-ci-plan.md).
  4. Phase 7 of the Linux distribution portability plan on physical x86_64
     hardware.
  5. Phase 7 of the Linux package distribution and update plan: publish
     qualified cohorts through the GitHub Release and R2 authorities.
  6. Phase 8 of the Linux package distribution and update plan: qualify public
     nightly enrollment, updates, recovery, downgrade, key transition, removal,
     and reinstallation.
- Phase 7 of the [Swift SDK distribution plan](swift-sdk-distribution-plan.md),
  the Linux SDK export, waits until the engine's Vulkan backend builds a Linux
  consumer.

- The [CEF qualification](cef-qualification-plan.md) waits until the Nucleus
  engine adopts CEF.

- [Multi-channel release promotion](multi-channel-release-promotion-plan.md)
- [Windows Vulkan app host](windows-vulkan-app-host-plan.md) waits until the
  engine core and hosted CI plans are complete; a native Windows build role
  then builds and tests Windows on GitHub-hosted Windows runners, and the user
  qualifies GPU and interactive behavior on the dual-boot installation.

## Research and qualification

- [Linux kernel leverage](linux-kernel-leverage.md)
- [RN TurboModule inventory](rn-turbomodule-inventory.md)
- [Nvidia DRM observations](drm-scanout-nvidia.md)
- [Linux build toolchain faults](linux-build-toolchain-faults.md)
- [Pinned Xcode on hosted macOS runners](hosted-macos-pinned-xcode.md)
- [Compositor hardware qualification](compositor-followups.md)
- [WWDC26 Swift what's new transcript](wwdc26-swift-whatsnew.txt)
- [CEF](../cef/README.md) states how the official distributions are acquired, packaged, and moved to a new release.
