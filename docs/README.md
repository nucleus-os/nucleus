# Nucleus documentation

## Invariant

Architecture and contract documents describe the current system. An implementation plan begins with one lifecycle status: `active`, `deferred`, `complete`, or `superseded by <document>`. Deferred plans are valid future work but do not participate in the current execution sequence. Completed migration diaries are deleted once their durable invariants have moved into an architecture or contract document.

## Product direction

The [product strategy](nucleus-product-strategy.md) describes the compositor
as the first flagship, community participation and the longer-term engine
opportunity. The [brand architecture](nucleus-brand-architecture.md) records
NuComp as a working name. The deferred [compositor launch plan](compositor-launch-plan.md)
evaluates release evidence separately from engineering. Commercial milestones
and announcement timing have no effect on the technical order below.

The [Nucleus desktop vision](nucleus-desktop-vision.md) defines the intended
experience, the trade-offs that guide desktop architecture and the evidence
required for quality claims. Start there for desktop design decisions.
Use the contracts below for current behavior and the execution order for
pending work.

## Current architecture and contracts

- [Runtime architecture](nucleus-runtime-architecture.md)
- [Collider architecture](collider-architecture.md)
- [CI architecture](ci-architecture.md)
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
- [NucleusStorage volume](nucleus-storage-volume.md)
- [Swift Wayland architecture](swift-wayland-architecture.md)

## Active execution plans

Execute these phases in the declared order. The build hosts are Apple
silicon Macs and x86_64 Linux. Linux also builds for Android arm64.
The engine's first layers are in `engine/` as `NucleusEngine`.
SDK publication to `nucleus-os/nucleus-sdk` is paused until Phase 7 of
the [Nucleus frameworks plan](nucleus-frameworks-plan.md) publishes
macOS binaries and Linux sources. Until then Homo Infinitus and Cutaway
use the last published SDK. Signed Linux repositories remain deferred.
[Hosted CI](ci-architecture.md) shares attested products between machines.

The [CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md)
defines independently collected, attempt-scoped evidence for every
verification below.

### Compositor responsiveness and display correctness

1. Complete the [Swift-native Wayland server plan](swift-native-wayland-server-plan.md).
   Qualify the server against independent clients and retain the measured
   limits and desktop workloads.
2. Complete Phases 1 through 10 of the [system architecture plan](nucleus-system-architecture-plan.md).
   Complete the [module dependency plan](module-dependency-plan.md) within
   the first two phases. Establish ownership and direct import rules, move
   each domain with its consumers and review the SDK. Phase 11 lands with
   frameworks Phase 6 in the SDK sequence below.
3. Start [desktop concurrency and scheduling](desktop-concurrency-plan.md).
   Phases 1 and 2 establish the responsiveness baseline, ownership and
   bounded handoff rules. Complete the matching phases of
   [desktop memory safety](desktop-memory-safety-plan.md) with them.
4. Complete [compositor client isolation](compositor-client-isolation-plan.md).
   Bound file work, protocol completions and Xwayland replies.
5. Complete desktop concurrency Phase 3. Establish service classes, CPU
   budgets and the overload policy.
6. Complete Phases 1 through 3 of [render concurrency and presentation](render-concurrency-and-presentation-pipeline-plan.md).
   Publish incremental immutable revisions and separate the scene, GPU
   and display owners.
7. Complete desktop concurrency Phases 4 and 5. Bound input acquisition
   and qualify the cursor plane independently of frame recording.
8. Complete render concurrency Phases 4 through 7. Schedule outputs
   independently, advance animation, bound frame age and measure the
   benefit of sampling eligible interaction state near submission.
9. Complete desktop concurrency Phases 6 and 7. Prove shutdown, secure
   revocation and [responsiveness under contention](render-benchmarking.md#desktop-responsiveness).
   Complete desktop memory safety Phase 3 with desktop concurrency Phase 6.
10. Resume [view pixel alignment](view-pixel-alignment-plan.md) at Phase 5.
    Complete painted layers, Xwayland, cursors, capture and view alignment.
11. Complete [Wayland compositor residual qualification](wayland-compositor-residual-qualification-plan.md).
    Retain the physical scenarios as repeatable acceptance tests for later
    changes to presentation, input, capture and session ownership.

### Frameworks and SDK publication

1. Complete [frameworks](nucleus-frameworks-plan.md) Phases 6 and 7.
   Establish ABI baselines for the reviewed public surface with
   [system architecture](nucleus-system-architecture-plan.md) Phase 11.
   Publish the macOS binary and Linux source SDK slices. Qualify the
   staged Linux payload before publication. Complete the published-tag
   checks in the [SDK distribution plan](swift-sdk-distribution-plan.md)
   before NitroUI consumes that version.

### macOS application host

1. Complete Phase 6 of the
   [Swift SDK distribution plan](swift-sdk-distribution-plan.md): every
   published SDK version carries a DocC site of the supported surface on the
   SDK repository's GitHub Pages.

### Linux applications and desktop

The published SDK builds on Linux with a stock Swift toolchain, as on macOS,
and the desktop does what daily use needs first: night light as Night Shift
does it, and screen sharing, screenshots, and calls in the applications people
use.

1. Complete the [Linux application host plan](linux-app-host-plan.md):
   `App.main()` launches a standard Wayland client with input, text input,
   clipboard, and DMA-BUF external images.
2. Phase 1 of the [native shell completion plan](native-shell-completion-plan.md):
   night light from sunset to sunrise, computed locally, with overrides,
   live warmth preview, and the shell's controls.
3. Phases 4 through 9 of [screen capture and recording](screen-recording-plan.md):
   portal screen and window sharing over PipeWire, the share picker,
   sharing indicator, and capture exclusion, screenshots, global shortcuts,
   remote control, encoded recording, and qualification with Firefox,
   Chromium, Discord, Zoom, and OBS.
4. Complete Phase 7 of the
   [Swift SDK distribution plan](swift-sdk-distribution-plan.md): the Linux
   manifest closure, the static-library artifact bundle, and Linux consumer
   and samples checks.
5. Complete Phases 2 through 6 of [native shell completion](native-shell-completion-plan.md).
   Qualify everyday workflows, service failure, accessibility and lock recovery.
6. Complete [desktop competitive benchmarking](desktop-competitive-benchmarking-plan.md).
   Compare independent workloads across Linux sessions and record macOS
   and Windows experience observations. Preserve the measurements and
   turn reproducible deficits into regression cases.
7. Run Phase 1 of the [Swift-native Wayland client plan](swift-native-wayland-client-plan.md).
   Proceed through Phase 6 when the measured replacement case passes.
   Otherwise retain the qualified client and record the reopening condition.

### NitroUI SDK

Nucleus is a NitroUI platform: a NitroUI application builds against the
published SDK and npm packages on macOS and Linux, shown by a sample in
`nucleus-os/samples`. It follows the Linux SDK packaging above.

1. Phases 1 and 2 of the [NitroUI platform plan](nitro-ui-platform-plan.md):
   NucleusUI laid out by Lynx Starlight through NitroUI's layout provider
   contract, with its flex, stack, and grid layout views deleted; then the
   `nucleus-os/nitro` fork with the `@Nucleus` platform and per-runtime
   registries, and NitroUI's runtime on macOS and Linux, over Hermes
   `static_h` from Phases 1 through 4 of the
   [Hermes runtime plan](hermes-runtime-plan.md): one Collider product per
   role and flavor, with `Intl` on Linux over ICU.
2. Phases 1 and 2 of the
   [NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md):
   commands dispatched through the responder chain and bound to keys by one
   keymap, which the macOS menus present, and gesture recognizers that
   NucleusUI's scroll views, drag and drop, and reordering use.
3. Phase 7 of the [macOS Metal app host plan](macos-metal-app-host-plan.md):
   text input, pasteboard, accessibility, and menus.
4. Phases 3 and 4 of the NitroUI platform plan: NitroUI's views over
   NucleusUI with React on the main actor, through the `nucleus-os/nitro-ui`
   fork, then gesture recognizers and animators.
5. Phases 3 through 5 of the desktop foundations plan: the frame-time report
   every frame budget reads, windows opened and closed while running with
   single-instance launch and fullscreen, and split, tab, and outline views.
6. Phases 5 through 9 of the NitroUI platform plan: the desktop's pointer,
   keys, focus, menus, windows, navigation, and accessibility; `fetch` and
   WebSocket through `nitro-networking` on macOS and Linux; the dev server,
   the developer menu, and an inspector for every runtime through the dev
   server; Worklets runtimes; and release builds compiled with Static Hermes.
7. Phases 1 through 4 of the [NitroUI SDK plan](nitro-ui-sdk-plan.md):
   `NucleusNitroUI` and `NitroModules` in the SDK, the SwiftPM bundling
   plugin, lockstep npm publication of the `@nucleus-os` and fork packages,
   and the `nitro-ui-basics` sample with its own Nitro module and view.
8. Phase 5 of the NitroUI SDK plan: WebGPU on one Dawn device per
   application, so TypeGPU and three.js's `WebGPURenderer` run on Nucleus.
9. Phase 6 of the NitroUI SDK plan: Web Audio through `nitro-audio-api` on
    Core Audio and PipeWire, the only audio layer of applications and games,
    with microphone input and audio in Worklets runtimes.
10. Phase 7 of the NitroUI SDK plan: three.js and React Three Fiber
    applications with native texture and compressed-asset decoding,
    positional audio, and pointer events from NitroUI's gestures.
11. Complete the NitroUI SDK plan with Phase 8: `nitro-mmkv` on Nucleus.

### Engine

1. Complete Phases 1 through 3 of the
   [engine product boundary plan](nucleus-engine-product-boundary-plan.md):
   the platform relicensed under Apache-2.0 with its third-party notices, no
   copyleft code in what applications link, and the engine split into the
   private `nucleus-os/nucleus-engine` repository, with the GPU layer kept
   here as `NucleusGPU`. Its Phase 4, delivering the engine to licensees,
   lands with projects and editor Phase 1.
2. Complete the [engine core](nucleus-engine-core-plan.md): the scene,
   asset, bake, and renderer port, the native frame loop, the Vulkan backend
   with Slang, and physics.
   Phases 1 and 2 of the [platform reach plan](nucleus-platform-reach-plan.md)
   land with its Phases 3 and 4: cooking per export target, and the
   renderer's desktop and mobile tiers.
3. Complete [engine scripting](nucleus-engine-scripting-plan.md): games as
   NitroUI applications over the engine's Nitro objects and `EngineView`,
   each engine's render thread with its Worklets runtime and frame
   listeners, bindings driven by gestures and input, physics objects, plain
   React components, project native modules, and application surfaces such
   as three.js minigames embedded in the world.
4. Complete [engine typed shaders](nucleus-engine-typed-shaders-plan.md): GPU
   layouts derived from schemas, TypeScript shader functions
   translated to Slang, and declarative compute passes, materials, and post
   effects with shader reload.
5. Complete [Nucleus game input](nucleus-game-input-plan.md): controllers in
   the standard gamepad layout with rumble and directional focus, pointer
   lock with relative motion, and their `@nucleus-os` modules, read from any
   thread so a frame listener polls them.
6. Complete the [Nucleus terminal](nucleus-terminal-plan.md): the pinned
   libghostty-vt core and Zig toolchain, the Swift PTY, and `TerminalView`
   with programming ligatures, for the game engine's debug console.
7. Complete the [Nucleus code editor](nucleus-code-editor-plan.md): a rope
   buffer, a display map drawn in retained bands with ligatures, proportional
   fonts, and a minimap, tree-sitter syntax, project search, workspace
   windows of code editors and terminals, version control,
   each language's own server for Swift, C++, TypeScript, Slang, and JSON,
   build and test diagnostics, and lldb-dap and `js-debug` debugging, in a
   NitroUI application whose text, terminals, and viewport are native views.
   Its buffer and syntax phases need no UI; its workspace windows follow
   Phases 5 through 9 of the NitroUI platform plan. Phases 1 through 6 depend
   on no engine phase; Phase 7 follows projects and editor Phase 1, and Phases 8
   and 9 follow its Phase 4.
8. Complete [engine projects and editor](nucleus-engine-projects-and-editor-plan.md):
   projects as NitroUI applications built without a Nucleus checkout,
   headless runs with captures and tests, an
   editor that hosts the running application and writes scene edits back to
   source, addons, export, and published tools, with Cutaway and Homo
   Infinitus as projects.
9. Complete the [engine developer tools](nucleus-engine-devtools-plan.md):
   native panels over the Chrome DevTools Protocol and React DevTools'
   bridge, in the editor and as an overlay on development builds: the React
   tree, a console, frame counters, and one timeline of engine, GPU,
   JavaScript, and React events. Its Phase 1 lands with projects and editor
   Phase 3.
10. The [Windows Vulkan app host plan](windows-vulkan-app-host-plan.md),
    whose deferral ends with the engine core and hosted CI plans, then Phase 3
    of the [platform reach plan](nucleus-platform-reach-plan.md): the engine,
    the engine's tools, and the editor on Windows x86_64, with ConPTY
    terminals and Authenticode-signed exports.
11. Complete [engine gameplay foundations](nucleus-engine-gameplay-foundations-plan.md):
    skeletal animation and its control with first-person view models, piloted
    walking machines, driven vehicles, and buoyant aircraft; navigation and
    crowds; combat queries and abilities; visual effects; a wind field and
    environment, streamed terrain, cloud, translucent growth, and
    thermal view rendering; HRTF spatial audio on Web Audio; and seeded stage
    generation with sweeps over seeds, proven in a playable generated run.
12. Complete [engine content authoring](nucleus-engine-content-authoring-plan.md):
    procedural modeling in TypeScript, look-development captures and metrics,
    spatial queries and rule placement, scene checks, variant contact sheets,
    and art direction.
13. Phases 4 through 6 of the platform reach plan: iOS and iPadOS through a
    UIKit host, Android on the mobile tier, and Windows and Linux on arm64. Its
    console phases are deferred (see Deferred product plans).

### Asset forge

1. Complete the [asset forge](nucleus-engine-asset-forge-plan.md): the
   `nucleus-forge` control plane and its model-server protocol, installable
   model server packages on any enrolled machine, evaluation and the qualified
   reference set, declarative pipelines, GPU scheduling, vision-model and human
   review, and publishing into projects.
   Phases 1 through 6 depend on no engine phase; Phase 7 follows engine core
   Phase 3, projects and editor Phases 1 and 3, and content authoring Phase 2.

### Developer workflows

1. Finish the gates of the [Collider Go rebuild](collider-go-rebuild-plan.md).
   The Go implementation already runs locally and in hosted CI. Qualify
   shared products, crash evidence and changed and unchanged input sweeps.
2. Complete the [hosted CI plan](hosted-ci-plan.md): qualify hardware by
   hand.
3. Complete [contributor CI](contributor-ci-plan.md): every pull request runs
   the role jobs on standard hosted runners, reading protected-main's products
   and handing its own between its jobs.
4. Stage [npm native sources](npm-native-sources-plan.md) once NitroUI's
   Phase 2 brings the `nitro-ui/` workspace.
5. Complete [Linux distribution](linux-package-distribution-and-update-plan.md)
   Phase 9, development generations beside the installed session on the
   developer's Linux machine.

### Platform completion

1. Complete [macOS Metal app host](macos-metal-app-host-plan.md) Phase 8
   for application bundles.
2. [Android Swift/Java end-to-end qualification](android-swift-java-qualification.md)
3. [Android render stack](android-render-stack-plan.md)
4. Complete Phases 8 and 9 of [render concurrency and presentation](render-concurrency-and-presentation-pipeline-plan.md).
   Decide parallel recording from measured producer costs and repeat
   desktop qualification with the expanded application workloads.
5. Phase 5 of the
   [GPU driver capability adoption plan](gpu-driver-capability-adoption-plan.md)
   once its entry condition holds.
6. Complete the [distributed actors plan](distributed-actors-plan.md): the
   Linux session plane's conversations as distributed actor interfaces over
   one actor system, with every hand-written request enum, codec, and
   protocol version deleted, if the measurements in Phase 2 hold.
7. [Glyph weight](text-glyph-weight-plan.md)

## Completed architecture consolidation

- The [sanitizer lanes plan](sanitizer-lanes-plan.md) is complete; its rules
  live in the [CI architecture](ci-architecture.md#sanitizer-lanes).
- The [build input currency plan](build-input-currency-plan.md) is complete.
- The [structural resource lifetime plan](structural-resource-lifetime-plan.md)
  is complete; its rules live in the
  [runtime architecture](nucleus-runtime-architecture.md#resource-lifetime).
- The [Graphite pipeline precompilation plan](graphite-pipeline-precompilation-plan.md)
  is complete; its rules live in the
  [runtime architecture](nucleus-runtime-architecture.md#gpu-pipelines).
- The [Skia and CEF upstream convergence plan](skia-and-cef-upstream-convergence-plan.md)
  is complete; its rules live in the
  [runtime architecture](nucleus-runtime-architecture.md#toolchains-and-artifacts).
- The [GPU clock responsiveness plan](gpu-clock-responsiveness-plan.md) is
  complete; its rules live in the
  [runtime architecture](nucleus-runtime-architecture.md#gpu-clocks).
- The [native session testing plan](native-session-testing-plan.md) is
  complete; its rules live in the
  [runtime architecture](nucleus-runtime-architecture.md#session-testing) and
  [CI architecture](ci-architecture.md#session-testing).
- The [color management plan](color-management-plan.md) is complete; its
  rules live in the
  [runtime architecture](nucleus-runtime-architecture.md#output-color) and the
  [graphics contract](nucleus-ui-graphics-contract.md#color-gradients-and-compositing).

## Deferred product plans

- Linux product delivery waits until Nucleus is distributed to Linux users.
  Protected-main verification keeps building the native packages and
  qualifying their install, upgrade, downgrade, and removal lifecycle
  meanwhile. It then resumes in this order:
  1. Phase 3 of the
     [Linux package distribution and update plan](linux-package-distribution-and-update-plan.md):
     authenticate protected-main inputs at the reservation authority, finalize
     the exact payloads under reserved `YYYY.MM.DD.N` versions, qualify those
     final bytes with reproduction evidence, and assemble signed repository
     snapshots and enrollment packages offline.
  2. Phase 5 of that plan: qualify each unchanged artifact digest on Ubuntu
     26.04, Fedora, and Arch from the signed snapshots.
  3. Repeat the [compositor hardware scenarios](compositor-followups.md) with evidence bound to the exact
     package cohorts, including the by-hand hardware records of Phase 9 of the
     [hosted CI plan](hosted-ci-plan.md).
  4. Phase 6 of that plan: publish qualified cohorts through the GitHub
     Release and R2 authorities.
  5. Phase 7 of that plan: qualify public nightly enrollment, updates,
     recovery, downgrade, key transition, removal, and reinstallation.
  6. Phase 8 of that plan: qualify the artifact on physical x86_64 hardware.
- Phase 7 of the [Swift SDK distribution plan](swift-sdk-distribution-plan.md),
  the Linux SDK export, waits until the engine's Vulkan backend builds a Linux
  consumer.

- The [CEF qualification](cef-qualification-plan.md) waits until the Nucleus
  engine adopts CEF. The [shell media surface](shell-media-surface-plan.md)
  requires qualified CEF and the completed native shell.

- [Multi-channel release promotion](multi-channel-release-promotion-plan.md)
- Phases 7 through 9 of the
  [platform reach plan](nucleus-platform-reach-plan.md), console access,
  proof, and shipping on Xbox, Switch 2, and PlayStation 5, wait until a game
  built on the engine is viable: Homo Infinitus playable as an engine project,
  with a build that can serve as each console maker's concept pitch.
- [Windows Vulkan app host](windows-vulkan-app-host-plan.md) waits until the
  engine core and hosted CI plans are complete; a native Windows build role
  then builds and tests Windows on GitHub-hosted Windows runners, and the user
  qualifies GPU and interactive behavior on the dual-boot installation.

## Research and qualification

- [Linux kernel leverage](linux-kernel-leverage.md)
- [Nvidia DRM observations](drm-scanout-nvidia.md)
- [Linux build toolchain faults](linux-build-toolchain-faults.md)
- [Pinned Xcode on hosted macOS runners](hosted-macos-pinned-xcode.md)
- [Compositor hardware qualification](compositor-followups.md)
- [WWDC26 Swift what's new transcript](wwdc26-swift-whatsnew.txt)
- [CEF](../cef/README.md) states how the official distributions are acquired, packaged, and moved to a new release.
