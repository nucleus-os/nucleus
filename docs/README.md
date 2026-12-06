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

Execute these phases in the declared order. Content-based build identity,
immutable Chromium source images, and two-checkout reuse are established.
Package qualification now resolves exact artifacts and provenance from the
read-only product store without producer workspaces; both architectures pass
all three package-family qualifiers. The next delivery milestone is a clean
Linux machine installing an exact, signed, versioned cohort from a locally
assembled repository.

The [placement-independent build plan](placement-independent-build-plan.md)
records reuse in both local/automated orderings, product-store byte agreement,
and deliberate package reproduction. Delivery still needs to require that
reproduction evidence. Cross-machine cache agreement belongs to the Linux
x86_64 development-host plan; it is not a prerequisite for this single-builder
release pipeline. The macOS host-tool VM phase remains deferred until host
execution produces a delivered artifact.

The [CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md)
defines independently collected, attempt-scoped evidence for every
verification below.

### macOS application host

1. Close the remaining gates in Phases 1 through 5 of the
   [macOS Metal app host plan](macos-metal-app-host-plan.md). Qualify the
   AppKit sample on the Mac and Linux DMA-BUF composition, and verify the
   shared changes on the protected-main Linux and Android lanes. Restore
   protected-main verification as soon as a gate depends on it.
2. Complete Phases 1 through 4 of the
   [Swift SDK distribution plan](swift-sdk-distribution-plan.md): the public
   closure without unsafe flags, the generated macOS SDK export, a third-party
   consumer on the `macos-arm64` lane, and Homo Infinitus on the SDK. Phase 5
   publishes from protected main after delivery step 8 establishes the GitHub
   Release authority; Phase 6 adds the Linux SDK after it.

### Delivery

1. Finish Phases 10 and 11, then 14 through 17, of the
   [build input currency plan](build-input-currency-plan.md). Phase 11 owns
   the CMake update and Phase 13 has completed SwiftPM package alignment.
2. Finish Phases 3 through 5 of the [package graph query plan](package-graph-query-plan.md).
   Catalog construction obtains the Swift package graph from one structured
   query to the pinned SwiftPM driver, run as a memoized engine action with
   discovered inputs, and Collider's private `describe`/`dump-package`
   resolver is deleted.
3. Complete Phases 5 and 6 of the
   [Linux package distribution and update plan](linux-package-distribution-and-update-plan.md).
   Authenticate protected-main inputs at the reservation authority, finalize
   the exact payloads under reserved `YYYY.MM.DD.N` versions, qualify those
   final bytes, assemble signed repository snapshots and enrollment packages
   offline, and remove Collider's product-installation commands. Complete the
   reproduction-evidence admission in Phase 5 of the
   [placement-independent build plan](placement-independent-build-plan.md)
   as part of signing admission. The allocator and deliberate package
   reproduction already exist; signing must require digest-bound evidence.
4. Complete Phase 6 of the
   [Linux distribution portability plan](linux-distribution-portability-plan.md)
   using the signed local repository snapshots. Qualify each unchanged artifact
   digest across the declared distribution matrix without rebuilding it.
5. Complete the remaining control-plane gates in Phases 4, 5, and 7 of the
   [GitHub Actions self-hosted CI plan](github-actions-self-hosted-runner-plan.md).
   Two-ordering warm reuse and protected-main supersession are accepted.
   Exercise a real host restart and complete container-network denial,
   quarantine, and recovery qualification before external publication.
6. Complete the qualification plans in the sequence listed below. Bind their
   native, security, and product evidence to the exact package cohorts and
   complete the qualification portion of CI Phase 6.
7. Complete Phase 7 of the
   [Linux distribution portability plan](linux-distribution-portability-plan.md)
   on physical arm64 and x86_64 hardware.
8. Complete Phase 7 of the
   [Linux package distribution and update plan](linux-package-distribution-and-update-plan.md).
   Publish qualified cohorts through the separated GitHub Release and R2
   authorities. Complete the delivery portion of CI Phase 6 against these
   exact signed artifacts, without compilation or artifact substitution.
9. Complete Phase 8 of the
   [GitHub Actions self-hosted CI plan](github-actions-self-hosted-runner-plan.md)
   against the package, repository, and qualification pipeline, including its
   declared cold reconstruction and publication acceptance.
10. Complete Phase 8 of the
   [Linux package distribution and update plan](linux-package-distribution-and-update-plan.md)
   to qualify public nightly enrollment, installation, ordinary native updates,
   interruption recovery, downgrade, key transition, removal, and reinstallation.
11. Finish [Swift SDK distribution](swift-sdk-distribution-plan.md) Phases 5
    and 6. Publish the macOS SDK through the release authority established
    in step 8 and qualify the Linux SDK export on both architectures.

### Engine

1. Complete the [engine core](nucleus-engine-core-plan.md): the Homo Infinitus
   engine layers and the Cutaway sample move into `engine/` as the public
   `NucleusEngine` product, then the scene, asset, bake, and renderer port,
   the world runtime, the Vulkan backend with Slang, and physics and audio.
2. Complete [engine scripting](nucleus-engine-scripting-plan.md): the Swift
   binding macros, first-party React Native modules on them, the deterministic
   TypeScript gameplay runtime, state-preserving reload, and React Native UI
   over the world.
3. Complete [engine typed shaders](nucleus-engine-typed-shaders-plan.md): GPU
   layouts derived from component schemas, TypeScript shader functions
   translated to Slang, and declarative compute passes, materials, and post
   effects with shader reload.
4. Complete [engine projects and editor](nucleus-engine-projects-and-editor-plan.md):
   the `nucleus` project tool on Collider's engine libraries, one generated
   command surface for the editor, the CLI, MCP, and agent skills, the
   scenario, time-travel, and capture verification loop, the runtime-hosting
   editor with agent change review, addons, export, and published tools, with
   Cutaway and Homo Infinitus as projects.
5. Complete [engine gameplay foundations](nucleus-engine-gameplay-foundations-plan.md):
   skeletal animation and its control with first-person view models, piloted
   walking machines, driven vehicles, and buoyant aircraft; navigation and
   crowds; combat queries and abilities; visual effects; a simulated wind
   field and environment, streamed terrain, cloud, translucent growth, and
   thermal view rendering; spatial audio with dialogue; and seeded stage
   generation with sweeps over seeds, proven in a playable generated run.
6. Complete [engine content authoring](nucleus-engine-content-authoring-plan.md):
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

1. Complete [Collider architecture simplification](collider-architecture-simplification-plan.md)
   against the qualified nightly lifecycle.
2. Complete [Linux distribution Phase 9](linux-package-distribution-and-update-plan.md)
   for non-installed development generations.
3. Complete [macOS remote development](macos-remote-development-plan.md)
   Phases 2 through 6 through private access, session continuity, admission,
   presentation-target qualification, and cutover.
4. Complete [Linux x86_64 development](linux-x86-64-development-host-plan.md)
   Phases 3 through 8. A fresh contributor checkout builds, tests, and runs
   with the M2 and shared cache unavailable.
5. Complete [Windows application development](windows-vulkan-app-host-plan.md)
   Phases 1 through 6. Qualify the first Win32 frame on x86_64 hardware,
   then interaction, RN, and installation on a clean Windows machine.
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

1. Complete [macOS Metal app host](macos-metal-app-host-plan.md) Phases 7
   through 9 for desktop services, RN, and application bundles.
2. [RN networking, WebSocket, and Blob modules](rn-networking-and-websocket-plan.md)
3. [Android Swift/Java end-to-end qualification](android-swift-java-qualification.md)
4. [Android render stack](android-render-stack-plan.md)
5. [Render concurrency and presentation pipeline](render-concurrency-and-presentation-pipeline-plan.md)
6. [GPU driver capability adoption](gpu-driver-capability-adoption-plan.md)
7. [Native shell completion](native-shell-completion-plan.md)
8. [Screen capture and recording](screen-recording-plan.md)
9. [View pixel alignment](view-pixel-alignment-plan.md)
10. [Glyph dilation](text-glyph-dilation-plan.md)
11. Complete [case-sensitive build inputs](case-sensitive-build-inputs-plan.md):
    move `/Library/Nucleus` onto a case-sensitive volume, require it, and
    stage npm native sources so JavaScript-only changes leave native builds
    untouched.
12. Complete the [sanitizer lanes](sanitizer-lanes-plan.md): sanitizer
    runtimes in the Linux Swift SDK, every sanitizer selection passing, and
    sanitizers in the protected-main sweep.
13. Complete the [build storage lifecycle](collider-build-storage-lifecycle-plan.md):
    measure container overhead, mount workspaces with online discard, key
    build trees by role, retain images by reference, and collect after every
    green sweep.
14. Use the cold Linux baseline to qualify [cross-host caching](linux-x86-64-development-host-plan.md)
    in Phases 9 through 14. Record reuse and overhead per enabled action class.
15. Resume [Chromium source materialization](chromium-source-materialization-plan.md)
    Phase 3. Measure source preparation before implementing incremental generations.

### Qualification sequence

The delivery qualification stage executes these plans after their corresponding
implementation inputs are available:

1. [Swift target SDK and Skia](swift-sdk-and-skia-qualification-plan.md)
2. [Visibility and native linking](visibility-and-native-link-qualification-plan.md)
3. [Wayland compositor residual behavior](wayland-compositor-residual-qualification-plan.md)
4. [CEF product](chromium-cef-product-qualification-plan.md)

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

## Deferred product plans

- [Multi-channel release promotion](multi-channel-release-promotion-plan.md)
- [Windows Vulkan app host](windows-vulkan-app-host-plan.md) Phases 7 and 8 cover Mac-produced Windows artifacts and Windows arm64 qualification.

## Research and qualification

- [Apple Silicon virtualization](apple-silicon-virtualization-target-plan.md) defines the macOS 27+ target and its prerequisite investigations. It is not part of the current implementation sequence.
- [Linux kernel leverage](linux-kernel-leverage.md)
- [RN TurboModule inventory](rn-turbomodule-inventory.md)
- [Nvidia DRM observations](drm-scanout-nvidia.md)
- [Linux build toolchain faults](linux-build-toolchain-faults.md)
- [Compositor hardware qualification](compositor-followups.md)
- [WWDC26 Swift what's new transcript](wwdc26-swift-whatsnew.txt)
- [CEF](../chromium/README.md) contains component qualification commands and current runtime contracts.
