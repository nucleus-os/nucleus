# Nucleus documentation

## Invariant

Architecture and contract documents describe the current system. An implementation plan begins with one lifecycle status: `active`, `deferred`, `complete`, or `superseded by <document>`. Deferred plans are valid future work but do not participate in the current execution sequence. Completed migration diaries are deleted once their durable invariants have moved into an architecture or contract document.

## Find a document

Use the owning domain for architecture, plans and qualification evidence.
This index owns the [execution order](#active-execution-plans) across domains.

| Directory | Scope |
| --- | --- |
| [Strategy](strategy/) | Product direction, desktop vision, brand and launch |
| [Architecture](architecture/) | System boundaries, runtime and dependency rules |
| [Collider](collider/) | Builds, reuse, CI and verification |
| [Desktop](desktop/) | Shared desktop behavior, [compositor](desktop/compositor/), [Wayland](desktop/wayland/), [shell](desktop/shell/) and [session](desktop/session/) |
| [Graphics](graphics/) | GPU capabilities, rendering, presentation and measurements |
| [Frameworks](frameworks/) | Application APIs, [NucleusUI](frameworks/ui/) and [NitroUI](frameworks/nitro-ui/) |
| [Platforms](platforms/) | Platform reach and Android, iOS, iPadOS, Linux, macOS, Web and Windows hosts |
| [Engine](engine/) | Engine boundaries, input and embedding |
| [Distribution](distribution/) | SDK delivery, package updates, promotion and storage |

## Product direction

The [product strategy](strategy/bitmeadow-product-strategy.md) describes the compositor
as the first flagship, community participation and the longer-term engine
opportunity. The [brand architecture](strategy/bitmeadow-brand-architecture.md) records
NuComp as a working name. The deferred [compositor launch plan](strategy/compositor-launch-plan.md)
evaluates release evidence separately from engineering. Commercial milestones
and announcement timing have no effect on the technical order below.

The [Nucleus desktop vision](strategy/bitmeadow-desktop-vision.md) defines the intended
experience, the trade-offs that guide desktop architecture and the evidence
required for quality claims. Start there for desktop design decisions.
Use the contracts below for current behavior and the execution order for
pending work.

## Current architecture and contracts

- [Runtime architecture](architecture/bitmeadow-runtime-architecture.md)
- [Rendering architecture](graphics/rendering-architecture.md) defines the shared target for applications and the desktop.
- [Collider architecture](collider/collider-architecture.md)
- [CI architecture](collider/ci-architecture.md)
- [NucleusUI API contract](frameworks/ui/bitmeadow-ui-api-contract.md)
- [NucleusUI graphics contract](frameworks/ui/bitmeadow-ui-graphics-contract.md)
- [Native layout qualification](frameworks/ui/native-layout-qualification.md)
- [Native NitroUI qualification](frameworks/nitro-ui/nitro-ui-native-qualification.md)
- [Application framework architecture](frameworks/application-framework-architecture.md)
- [Native framework architecture](frameworks/native-framework-architecture.md)
- [Swift SDK distribution](distribution/swift-sdk-distribution.md)
- [UI authoring model](frameworks/ui/ui-authoring-model.md)
- [Bounds-origin model](frameworks/ui/bounds-origin-model.md)
- [Scrolling architecture](frameworks/ui/scrolling-architecture.md)
- [Image loading](frameworks/ui/image-file-loading.md)
- [Configuration system](desktop/compositor/compositor-configuration-system.md)
- [Session contract](desktop/session/bitmeadow-session-contract.md)
- [Shell-agnostic compositor boundary](desktop/compositor/shell-agnostic-compositor-architecture.md)
- [Shell architecture](desktop/shell/shell-architecture.md)
- [Direct scanout](desktop/compositor/direct-scanout.md)
- [Render benchmarking](graphics/render-benchmarking.md)
- [Application render qualification](graphics/application-render-qualification.md)
- [DRM color debugging](desktop/compositor/drm-color-debugging.md)
- [Accessibility](frameworks/ui/accessibility-architecture.md)
- [Source and product licensing](distribution/source-and-product-licensing.md)
- [NucleusStorage volume](distribution/bitmeadow-storage-volume.md)
- [Swift Wayland architecture](desktop/wayland/swift-wayland-architecture.md)
- [Wayland server qualification](desktop/wayland/wayland-server-qualification.md)
- [Desktop handoff qualification](desktop/desktop-handoff-qualification.md)

## Active execution plans

Follow this order across plans. Within each plan, run its phases in order.
The sections below describe the work of each owner. Their position in the
index adds no dependency.

Shared rendering and presentation are complete within the
[host matrix](graphics/application-render-qualification.md#shared-renderer-matrix).
Preserve the [display qualifications](desktop/compositor/compositor-hardware-qualification.md#qualified-display-paths)
and repeat the affected repair, lifetime and recovery checks as owners change.

1. Follow the [native resize plan](graphics/native-resize-plan.md) on
   Linux and macOS, including [scene representation](graphics/scene-representation-plan.md).
   [Incremental accessibility](frameworks/ui/accessibility-architecture.md#scene-publication)
   passed the [Linux controls](frameworks/ui/native-layout-qualification.md#incremental-accessibility-on-the-linux-display)
   and [UIKit checks](platforms/ios/ios-app-host-qualification.md#interaction-and-accessibility).
   The [Swift structural checks](#native-ui) passed.
   Review motion and frame cost against the native baseline before
   moving on.
2. Start [Hermes and Nitro](#nitroui-sdk) and establish the
   [Swift interaction reference](#native-application-foundations).
   Compare the same editable list in Swift and React on macOS and Linux.
   Prove native ownership, failure handling and release performance, then
   verify an independent application on the core SDK through SDK Phase 3.
3. Extend the [native application frameworks](#native-application-foundations)
   and [NitroUI](#nitroui-sdk) as their consumers require. Prove the Swift
   document model in an external editor and full NitroUI embedding in SDK
   Phase 4. After that sample, [Web delivery](#nitroui-on-the-web) and
   [shell evaluation](#first-party-shell-qualification) each have their
   own prerequisites and can proceed independently of native extensions.

Keep the [Linux desktop](#linux-applications-and-desktop), other host
ports, [engine](#engine) and [developer workflows](#developer-workflows)
in their own sequences. Run their shared checks when a dependency changes.

The build hosts are Apple silicon Macs and x86_64 Linux. Linux also
builds for Android arm64.
`NucleusGPU` exposes general GPU interfaces, math, profiling and Metal.
The [native SDK](distribution/swift-sdk-distribution.md) ships one
prebuilt static archive each for macOS and Linux through `nucleus-os/nucleus-sdk`. Signed Linux
repositories remain deferred.
[Hosted CI](collider/ci-architecture.md) shares attested products between machines.

The [CI diagnostic artifact contract](collider/ci-diagnostic-artifacts-contract.md)
defines independently collected, attempt-scoped evidence for every
verification below.

### Compositor responsiveness and display correctness

1. Preserve the [Collider build qualification](collider/collider-build-qualification.md)
   and keep the frozen Wayland inputs separate. The compositor runs the
   [Swift Wayland server](desktop/wayland/swift-wayland-architecture.md).
   Its [qualification](desktop/wayland/wayland-server-qualification.md)
   holds the regression checks, service under load and the client matrix,
   with the evidence still open.
2. The [presentation contract](architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation)
   is in place on the current frame loop. Preserve per-output recovery,
   last-reader release, independent damage, surface pacing, atomic display
   changes and cursor fallback as their owners move. The
   [failure cases](desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases)
   record repeatable checks and open device evidence.
   Preserve [scanout storage and color qualification](desktop/compositor/compositor-hardware-qualification.md#scanout-allocation-and-color)
   through later owner moves and before expanding plane eligibility.
3. Preserve the [runtime owners](architecture/bitmeadow-runtime-architecture.md#package-graph),
   [SDK audit](architecture/system-architecture-qualification.md#post-split-sdk-audit),
   [Web portability checks](#web-applications) and
   [module rules](collider/collider-architecture.md#frameworks). The
   [GPU split](architecture/system-architecture-qualification.md#gpu-product-and-viewport)
   and [native compatibility review](architecture/system-architecture-qualification.md#baseline-review)
   are complete. Preserve the
   [backend rules](architecture/bitmeadow-runtime-architecture.md#platform-and-backend-independence),
   the [Swift Vulkan checks](graphics/swift-vulkan-qualification.md)
   and [GPU Phase 1](graphics/bitmeadow-gpu-plan.md). Compare changes with the
   [dependency enforcement baseline](architecture/system-architecture-qualification.md#dependency-enforcement-baseline).
4. Desktop concurrency is complete. Preserve the [handoff rules](architecture/bitmeadow-runtime-architecture.md#owners-and-handoffs),
   the [baseline and boundary checks](desktop/desktop-handoff-qualification.md)
   and the [memory safety rules](architecture/bitmeadow-runtime-architecture.md#memory-safety-at-external-boundaries)
   when introducing owners.
5. [Compositor client isolation](graphics/render-benchmarking.md#client-isolation-and-frame-timing)
   is complete. Preserve [bounded file jobs and Xwayland delivery](desktop/wayland/swift-wayland-architecture.md#limits-and-scheduling).
6. Competing work is scheduled fairly. Preserve the
   [service budgets](desktop/desktop-handoff-qualification.md#service-budgets)
   and remeasure as render ownership changes.
7. The renderer and each display run on their own threads, and applications
   present off their UI thread. Preserve the [owner checks](desktop/desktop-handoff-qualification.md#render-and-display-owners),
   [application checks](graphics/application-render-qualification.md),
   [retained imports and recovery](desktop/compositor/compositor-hardware-qualification.md#retained-imports-and-renderer-recovery-on-2026-12-21),
   [retirement checks](graphics/swift-vulkan-qualification.md#ownership-and-retirement),
   [held-reader control](graphics/render-benchmarking.md#held-revision-publication)
   and [Web handoff constraints](platforms/web/web-render-concurrency-plan.md#phase-2--transfer-immutable-revisions).
   [Cadence across displays](desktop/compositor/compositor-hardware-qualification.md#cadence-across-displays)
   still needs displays of different refresh rates.
8. Multi-GPU sessions are complete. Every display on the seat lights,
   each GPU renders its own displays on its own owners, which join and
   leave with them, and a GPU that shows none holds nothing and can
   suspend. Each client gets feedback for the GPUs that show it, and a
   window that reaches a GPU that cannot read its buffer carries one
   image there. Hotplug reads only the device it names, off the main
   thread, and the lid turns the panel off under another display.
   Preserve the [device rules](architecture/bitmeadow-runtime-architecture.md#devices-and-seats)
   and keep the [physical cases](desktop/compositor/compositor-hardware-qualification.md#gpu-placement)
   open until hardware runs them.
9. The display arbitrates the
   cursor plane and commits frames once their fences signal, so the
   pointer moves while the renderer, the GPU or the desktop stands still.
   Preserve the [recorded motion](desktop/compositor/compositor-hardware-qualification.md#cursor-motion-on-2026-12-21).
10. The [scrolling architecture](frameworks/ui/scrolling-architecture.md) and the
    [gesture recognizers](frameworks/ui/bitmeadow-ui-api-contract.md#gestures) it
    arbitrates through are complete. Applications and the desktop share
    [rendering and presentation](graphics/rendering-architecture.md).
    - Preserve the [Graphite comparison](graphics/graphite-composition-audit.md)
      for native composition, shadows, materials and filtered reuse.
    - Repeat the [incremental scene and display checks](graphics/native-render-qualification.md#incremental-scene-and-display-checks)
      for animation dependencies, output demand, submission identity
      and the clock shared by the cursor and desktop.
    - Check [window timing](graphics/application-render-qualification.md#window-timing-checks)
      separately from refresh coverage and [plane eligibility](desktop/compositor/direct-scanout.md#plane-eligibility).
      [Stock and enhanced NVIDIA 620.85.02](desktop/compositor/compositor-hardware-qualification.md#stock-and-enhanced-nvidia-6208502)
      share a display clock. Stock supplies completion, while the
      enhanced driver can also date the image.
      The driver owns observations and Nucleus owns policy.
11. Shutdown, revocation, the lock and device loss hold in combination.
    Preserve the [combined lifecycle checks](desktop/desktop-handoff-qualification.md#combined-lifecycle).
12. Views, borders, rules and text lie on whole pixels at every scale.
    Preserve the [pixel rules](frameworks/ui/bitmeadow-ui-graphics-contract.md#backing-pixels)
    and the [scale rules](desktop/compositor/shell-agnostic-compositor-architecture.md#the-same-desktop-at-every-scale).
13. Displays, applications and the session keep working through unplugging,
    switching away, sleep and loss. Repeat the
    [physical scenarios](desktop/compositor/compositor-hardware-qualification.md#coverage-by-scenario)
    after changes to presentation, input, capture and session ownership.

### Web applications

The [Web platform plan](platforms/web/bitmeadow-web-platform-plan.md)
shares its first gates with system architecture. Run each check as the
owning contracts change. Keep the native desktop sequence above.

1. Web Phase 1 passed in system Phase 3. Preserve the [headless Foundation
   client](platforms/web/web-platform-qualification.md#headless-foundation)
   and comparisons for input, geometry, time, paint,
   synchronization, diagnostics and resource disposal.
2. Web Phase 2 passed in system Phase 4. Repeat the full Swift controls and
   [frame comparison](platforms/web/web-platform-qualification.md#portable-frame-preparation) in Chromium. Keep runtime
   imports in [Web assembly](platforms/web/web-platform-qualification.md#browser-runtime).
3. Web Phase 3 passed during system Phase 6. Keep the GPU-disabled
   [returning application](platforms/web/web-platform-qualification.md#returning-application),
   document lifecycle and [binding checks](platforms/web/web-platform-qualification.md#browser-bindings)
   when changing the application host.
4. Web Phase 4 passed the [frame and recovery checks](platforms/web/browser-graphite-qualification.md#web-phase-4-qualification)
   and [normal browser acceptance](platforms/web/browser-graphite-qualification.md#normal-browser-acceptance).
5. Web Phase 5 closed with the [single-window browser host](platforms/web/web-platform-qualification.md#browser-application-host).
6. [Web Phase 6](platforms/web/bitmeadow-web-platform-plan.md#phase-6--deliver-the-web-sdk)
   is active. Replace the current single-threaded archive with one
   cross-origin-isolated SDK using pthreads, shared Wasm memory and a
   dedicated render worker. The [concurrency plan](platforms/web/web-render-concurrency-plan.md)
   passed its runtime, snapshot and [worker graphics checks](platforms/web/web-platform-qualification.md#worker-graphics)
   in Chromium. The [worker application](platforms/web/web-platform-qualification.md#worker-application)
   passed with NucleusUI and GPUView and [kept drawing during document stalls](platforms/web/web-platform-qualification.md#independent-progress).
   Next qualify the threaded archive. Require [application equivalence](platforms/web/web-platform-qualification.md#application-and-delivery)
   and [graphics effects](graphics/ui-graphics-effects-plan.md) on that build.

### Text interaction

The [text interaction plan](frameworks/text-interaction-architecture-plan.md)
is in Phase 1. Preserve the [Chromium Find results](platforms/web/web-platform-qualification.md#chromium-find)
and qualify shared selection, transfer and search in the plan's order.

### Frameworks and SDK publication

Every native platform must pass before the SDK qualifies, and someone
[releases it](collider/ci-architecture.md#delivery) as one SwiftPM version under
the [publication contract](distribution/swift-sdk-distribution.md#publication-contract).
The [version publication](collider/collider-build-qualification.md#version-publication)
record holds the matrix and the rows no protected run has shown yet.

1. The [framework ABI policy](frameworks/native-framework-architecture.md#abi-and-performance-policy)
   established the [approved native surface](architecture/system-architecture-qualification.md#baseline-review).
   Track [accessibility construction](architecture/system-architecture-qualification.md#accessibility-construction-follow-up)
   separately from host projection.
2. The [internal module audit](architecture/system-architecture-qualification.md#internal-module-names)
   verified the renamed implementation against that baseline on both native hosts.
3. [Native SDK delivery](collider/collider-build-qualification.md#native-sdk-delivery)
   established the first macOS binary baseline and Linux source release
   at 0.8.0.
   Preserve each downstream project's independent pin and qualification.
4. Follow the [prebuilt Swift SDK plan](distribution/prebuilt-swift-sdk-plan.md)
   to ship one static XCFramework per platform, so an application compiles
   only its own code. macOS and Linux ship it. Its Windows phase follows
   the [Windows host](#windows-applications).
5. Follow the [native Swift deployment plan](collider/native-swift-deployment-plan.md)
   for the desktop and Collider's own builds, independently of the SDK.
   Qualify the compiler and isolate desktop installations before changing
   Collider's framework defaults and reuse rules.
6. Use [development builds](distribution/swift-sdk-distribution.md#development-builds)
   for temporary application builds against retained main and PR results.
   Keep the samples matrix independent of monorepo verification.

### Android SDK and external applications

The [Android host](platforms/android/android-render-stack-plan.md#phase-5--qualify-devices)
passed physical qualification on the Pixel 7 Pro. Standalone SDK
delivery starts here and has no NitroUI or engine dependency.

1. [Android SDK and samples](distribution/android-sdk-and-samples-plan.md)
   Phase 1 qualified two in-tree applications with displayed pixel checks.
   [Nucleus CLI](distribution/bitmeadow-command-line-tool-plan.md) Phase 1
   reports desktop presentation. Historical Mac display-link fault
   injection and native Windows display evidence remain deferred.
2. The isolated APK passed the [navigation host boundary](frameworks/application-navigation-plan.md#phase-1--preserve-the-host-boundary)
   on the emulator and Pixel 7 Pro. Android SDK Phase 2 passed artifact
   checks, bundled resources, text editing and cold restoration. Android SDK
   Phase 3 extracted [shared Go operations](distribution/bitmeadow-command-line-tool-plan.md#shared-go-packages)
   from Collider. The CLI verifies and installs a local Android archive,
   provisions build tools and checks presentation across updates. Public
   [CLI installation and update discovery](distribution/bitmeadow-command-line-tool-plan.md#standalone-cli-distribution)
   passed on all three hosts. The combined SDK passed hosted delivery.
   [Cape Solis qualification](distribution/bitmeadow-command-line-tool-plan.md#desktop-launch-execution-order)
   covers the public CLI and SDK together.
3. Cape Solis runs from the samples repository. Finish replacing the
   in-tree artwork with an independent fixture in Phase 4. Qualify the
   shared application's interactions and extend public sample checks
   in Phases 5 and 6.
4. Use the [Apple API review](frameworks/application-framework-architecture.md#apple-api-alignment)
   and [UI Basics layout cases](frameworks/ui/native-layout-qualification.md#application-layout-comparison)
   to check the conventions an application should teach. Verify
   [browser module availability](platforms/web/web-platform-qualification.md#application-module-availability)
   before requiring Observation or Foundation in shared application code.
   Defer [`nucleus new`](distribution/bitmeadow-command-line-tool-plan.md#phase-2--create-run-and-diagnose)
   until the samples demonstrate a project structure worth teaching.
   Use existing sample packages for CLI installation and launch checks
   in the meantime.

### Application navigation

After the isolated Android SDK build, continue
[application navigation](frameworks/application-navigation-plan.md)
Phases 2 through 5 with the portable Swift stack, retained transitions,
native back handling and restoration. This work can run independently
of the CLI, sample migration and NitroUI.

### Windows applications

1. Follow the [Windows Vulkan host](platforms/windows/windows-vulkan-app-host-plan.md)
   from its build role to a window that draws. Hosted CI runs its tests on
   Windows. Linux workstations run the same programs under Proton during
   development.
2. Ship the [static Windows SDK](distribution/prebuilt-swift-sdk-plan.md#phase-5--add-the-windows-archive)
   with Phase 5 of that plan. Windows draws with Vulkan alone.

### iOS and iPadOS applications

The [UIKit host plan](platforms/ios/ios-app-host-plan.md) targets iOS 27
and iPadOS 27. Collider builds distinct device and Simulator probes.
The [mobile qualification matrix](platforms/ios/ios-app-host-qualification.md)
records two phone and three tablet Simulator configurations, multiwindow
recovery, UIKit editing, accessibility, document transfer and Metal 4
measurements on A16 and A19 Pro. The [local SDK client](platforms/ios/ios-app-host-qualification.md#independent-swift-client)
ran on both phones. The package checks cover embedded resources
and deterministic Simulator layout. UIKit
and AppKit share Apple presentation. Run the Mac controls at each
shared change. Tablet development proceeds in Simulator while physical
tablet qualification stays open. This track is independent of Windows,
engine work and language integration.

### macOS application host

The [Apple hosts](architecture/bitmeadow-runtime-architecture.md#apple-application-hosts)
share presentation and retain [shared image and text paths](platforms/ios/ios-app-host-qualification.md#native-data-comparisons).
The Swift host keeps the last image visible across logical resizes.
See [Mac window transitions](graphics/application-render-qualification.md#mac-window-transitions)
for measured coverage and remaining physical checks. The
[macOS host plan](platforms/macos/macos-metal-app-host-plan.md)
owns text input and bundle work. The
[SDK documentation](distribution/swift-sdk-distribution.md#sdk-documentation)
ships on GitHub Pages.

### Linux applications and desktop

The published SDK builds on Linux with a stock Swift toolchain, as on macOS,
and the desktop does what daily use needs first: night light as Night Shift
does it, and screen sharing, screenshots, and calls in the applications people
use.

1. Complete the [Linux application host plan](platforms/linux/linux-app-host-plan.md):
   `App.main()` launches a standard Wayland client with input, text input,
   clipboard, and DMA-BUF external images.
2. Follow the [shell order](#desktop-shell-parity) through Phase 1 of
   [native shell completion](desktop/shell/native-shell-completion-plan.md).
   Land key edits before the panel host and night light controls.
3. Phases 4 through 9 of [screen capture and recording](desktop/screen-recording-plan.md):
   portal screen and window sharing over PipeWire, paced hidden windows,
   the share picker, sharing indicator, user and application exclusions,
   screenshots, global shortcuts,
   remote control, encoded recording, and qualification with Firefox,
   Chromium, Discord, Zoom, and OBS.
4. Preserve the [Linux SDK](distribution/swift-sdk-distribution.md#linux-sdk)
   static archive, private names and external consumer checks.
5. Complete Phases 2 through 6 of [native shell completion](desktop/shell/native-shell-completion-plan.md)
   in the [shell order](#desktop-shell-parity).
   Qualify everyday workflows, service failure, accessibility and lock recovery.
6. Complete [desktop competitive benchmarking](desktop/desktop-competitive-benchmarking-plan.md).
   Compare independent workloads on KWin, Mutter, Sway, niri, Umbriel
   and Gamescope. Include Hyprland for motion and effects. Record macOS
   and Windows experience observations. Preserve the measurements and
   turn reproducible deficits into regression cases.
7. Run Phase 1 of the [Swift-native Wayland client plan](desktop/wayland/swift-native-wayland-client-plan.md).
   Proceed through Phase 6 when the measured replacement case passes.
   Otherwise retain the qualified client and record the reopening condition.

### Desktop shell parity

`nucleus-shell` does what a daily Noctalia user expects of a shell. The
[parity inventory](desktop/shell/noctalia-parity-inventory.md) lists every
gap and its owning plan. This order places those plans inside the Linux
sequence above. Build in Swift everything that survives a change of
authoring model: surface hosting, commands, configuration, services, trusted
surfaces and the daily-driver views. Write the view-dominated remainder once,
after the [NitroUI decision](desktop/shell/nitroui-shell-plan.md).

1. Complete [shell configuration and control](desktop/shell/shell-configuration-and-control-plan.md)
   Phase 1 for key edits. With native shell completion Phase 1, build
   [shell surface hosting](desktop/shell/shell-surface-hosting-plan.md)
   Phase 1 for the battery and night light panels.
2. Before screen capture Phase 4, complete
   [shell system services](desktop/shell/shell-system-services-plan.md)
   Phase 1 for D-Bus and the Secret Service, then configuration and control
   Phase 2 for persistent portal choices.
3. Before screen capture Phase 5, complete surface hosting Phases 2 and 3,
   then configuration and control Phase 3 for the shell command channel,
   binds and `nucomp msg`. Check exclusion in captured frames with screen
   capture Phase 5 and in the screenshot tools with Phase 6.
4. Resume native shell completion at Phase 2 after screen capture and
   Linux SDK qualification. Configuration and control Phase 5 follows
   its Phase 4 and uses the shared keymap from
   [desktop foundations Phase 1](frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md#phase-1--dispatch-commands-and-bind-keys).
   Complete [shell theming](desktop/shell/shell-theming-plan.md) Phase 1,
   [shell localization](desktop/shell/shell-localization-plan.md) Phases 1
   and 2 and system services Phases 2 through 8.
5. Build the daily-driver surfaces in native shell completion Phase 3.
   - [Bar and widgets](desktop/shell/shell-bar-and-widgets-plan.md)
     Phases 1 and 2.
   - [Notifications and OSD](desktop/shell/shell-notifications-and-osd-plan.md)
     Phases 1 through 3.
   - [Wallpaper](desktop/shell/shell-wallpaper-plan.md) Phases 1 through 4,
     then theming Phases 2 through 4.
   - [Lock, idle and session](desktop/shell/shell-lock-idle-and-session-plan.md),
     including manual idle inhibition, then notifications and OSD Phase 4.
   - [Control center](desktop/shell/shell-control-center-plan.md), then
     [launcher and clipboard](desktop/shell/shell-launcher-and-clipboard-plan.md).
   - Bar and widgets Phases 3 and 4 against the completed modules,
     including [edge reveal over fullscreen video](desktop/shell/shell-bar-and-widgets-plan.md#reveal-over-fullscreen).
6. In native shell completion Phase 4, complete
   [window navigation](desktop/shell/shell-window-navigation-plan.md)
   Phases 1 through 3, [calendar and weather](desktop/shell/shell-calendar-and-weather-plan.md),
   [capture tools](desktop/shell/shell-capture-tools-plan.md) Phase 1 and
   localization Phases 3 and 4.
7. Qualify accessibility, security and daily use across the scheduled
   surfaces in native shell completion Phases 5 and 6. Repeat the inventory
   and retain this Swift baseline for first-party shell qualification.

Keep the following work outside the Swift baseline and the NitroUI
comparison.

- After native shell completion Phase 6, run [compositor navigation and magnification](desktop/compositor/compositor-navigation-plan.md)
  as a separate compositor track. Restore displaced workspaces, then
  support windowed fullscreen and scratchpads. Build live views in
  Phase 4 and the windows and spaces overview in Phase 5. Complete
  wallpaper Phase 5 and window navigation Phase 4 with that overview.
  Finish with display magnification. This track adds no prerequisite
  to the SDK or shell comparison.
- Either outcome of [first-party shell qualification](#first-party-shell-qualification)
  starts bar and widgets Phase 5, capture tools Phase 2 and the deferred
  shell plans below.

### Native UI

[Native layout Phases 1–4](frameworks/ui/native-layout-plan.md) are complete.
NucleusUI owns the [layout model](frameworks/ui/bitmeadow-ui-api-contract.md#layout-model)
and the [publication contract](frameworks/ui/bitmeadow-ui-api-contract.md#transactions-and-presentation-completion).
Keep the [layout comparisons](frameworks/ui/native-layout-qualification.md#layout-performance)
as regression controls. The [Linux comparison](graphics/render-benchmarking.md#batch-acceptance)
covers edits through render-model acceptance. The [Vulkan and Metal checks](graphics/render-benchmarking.md#publication-pixels)
compare offscreen output with a fresh scene.

The [Swift display checks](frameworks/ui/native-layout-qualification.md#retained-frame-results)
now bound work for text, wrapping and movement through presentation on
Linux and macOS. The [quiet output](graphics/native-render-qualification.md#output-demand)
consumed no repaint deadlines. This completes the structural checks in
[NitroUI platform Phase 1](frameworks/nitro-ui/nitro-ui-platform-plan.md#phase-1--lay-out-nucleusui-in-swift).

The frame cost investigation retained the [publication changes](frameworks/ui/native-layout-qualification.md#publishing-accepted-changes),
[offscreen plan retention](frameworks/ui/native-layout-qualification.md#retaining-plans-across-output-edges)
and [paint selection](frameworks/ui/native-layout-qualification.md#counting-visible-and-omitted-paints).
The ordinary table showed less compilation work. Its overall latency
improvement remains unproved. Keep it as a control in the resize review.

**Next on Linux and macOS.** [Intermediate delivery](frameworks/ui/native-layout-qualification.md#resize-delivery-follow-up)
passed the dense resize check. Resolve remaining Studio frame cost,
use the [Linux main turn measurements](frameworks/ui/native-layout-qualification.md#incremental-accessibility-on-the-linux-display)
and repeat the [motion and regression checks](graphics/native-resize-plan.md#phase-5--qualify-motion-and-review-the-baseline)
before starting NitroUI platform Phase 2.
Use the [frame delivery results](graphics/application-render-qualification.md#mac-frame-delivery-after-idle)
to interpret [native frame headroom](frameworks/ui/native-layout-qualification.md#native-frame-headroom).
Keep the [idle backlog](frameworks/ui/native-layout-qualification.md#where-a-backlogged-scroll-waits)
independent of [window transitions](graphics/application-render-qualification.md#mac-window-transitions).
Keep [memory bandwidth](frameworks/ui/native-layout-qualification.md#final-surface-traffic)
and modest hardware outside claims until measured. Reuse these controls
in [native layout Phase 5](frameworks/ui/native-layout-plan.md#phase-5--bind-nitroui-to-the-same-views).

### Native application foundations

**Swift interaction reference.** Work alongside NitroUI platform Phase 2.
Swift applications remain usable without JavaScript or a particular shell.

1. Phase 1 of the [NucleusUI desktop foundations plan](frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md)
   establishes commands and the keymap for applications, macOS menus
   and shell bindings. The [gesture recognizers](frameworks/ui/bitmeadow-ui-api-contract.md#gestures)
   in Phase 2 are complete.
2. After the keymap,
   complete [macOS Phase 7](platforms/macos/macos-metal-app-host-plan.md#phase-7--text-input-pasteboard-accessibility-and-menus).
   Use the [Linux Phase 2 host](platforms/linux/linux-app-host-plan.md#phase-2--input-text-input-clipboard-and-cursor).
   Verify [native interaction](frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md#shared-native-behavior)
   with the [Swift list](frameworks/nitro-ui/nitro-ui-native-qualification.md#one-application)
   before NitroUI platform Phase 3.
3. Independently build the [per-window report](frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md#phase-3--report-frame-time)
   from the [qualified window samples](graphics/application-render-qualification.md#window-timing-checks).
   Use it for the platform Phase 4 release comparison and SDK consumers.

**Wider Swift applications.** Continue each plan as its inputs arrive.

- Desktop foundations Phases 4 and 5 add dynamic windows, single-instance
  launch, fullscreen, splits, tabs and outlines. These and
  [Swift navigation](#application-navigation) Phase 5 supply the desktop
  adapters in NitroUI platform Phase 5.
- The [application model](frameworks/application-model-plan.md) starts
  undo after commands, then adds preferences, restoration and documents.
  Verify [text interaction](#text-interaction) and the
  [external editor](frameworks/application-model-plan.md#phase-5--prove-it-outside)
  on the published SDK. Record the editor's SDK version and results for
  those contracts. Neither the editor nor its document model gates React.

### NitroUI SDK

[Upstream compatibility](frameworks/nitro-ui/nitro-ui-upstream-compatibility-plan.md)
selected NitroUI 0.6.1 and reproduced its layout bindings on both
hosts. Verify renderer behavior in platform Phase 3, rehearse upgrades
in Phases 4 and 9 and verify distribution in SDK Phase 4.
[Native integration](frameworks/nitro-ui/nitro-ui-native-integration-plan.md)
lands in platform Phases 1 through 4 and SDK Phase 4. Run the native
ownership cases before comparing renderer behavior and the staged
consumer before verifying published packages.

1. [NitroUI platform](frameworks/nitro-ui/nitro-ui-platform-plan.md)
   Phase 1 uses the [native UI](#native-ui) results. Review native
   resize and frame cost before starting Phase 2. In Phase 2, complete
   [Hermes](frameworks/nitro-ui/hermes-runtime-plan.md) Phases 1 through 4
   for `static_h` on macOS and Linux with ICU on Linux. Add the
   `nucleus-os/nitro` fork, `@Nucleus` platform, per-runtime registries and
   NitroUI runtime. Bind its provider in native layout Phase 5 and
   verify the runtime in Hermes Phase 5.
2. In platform Phase 3 mount React on the application's main actor through
   the `nucleus-os/nitro-ui` fork. Complete native layout Phase 6 on mixed
   roots. In platform Phase 4 qualify interaction, gestures, animations,
   [independent application lifetimes and release costs](frameworks/nitro-ui/nitro-ui-native-qualification.md)
   against Swift on both hosts.
3. Complete [NitroUI SDK](frameworks/nitro-ui/nitro-ui-sdk-plan.md)
   Phases 1 through 3 for that application. Export `NucleusNitroUI`,
   `NitroModules`, the compilers and SwiftPM bundling plugin. Verify the
   matching published Swift and npm packages from a clean consumer.
4. Extend the same platform and SDK through platform Phases 5 through 9.
   Add desktop services and navigation, networking, developer tools
   and Worklets. Repeat release and upgrade checks across the expanded
   package set. Complete SDK Phase 4 with a custom module, view and
   embedded root in `nucleus-os/samples`.
5. SDK Phase 5 supplies WebGPU on one Dawn device per
   application, so TypeGPU and three.js's `WebGPURenderer` run on Nucleus.
6. SDK Phase 6 supplies Web Audio through `nitro-audio-api` on
   Core Audio and PipeWire, the only audio layer of applications and games,
   with microphone input and audio in Worklets runtimes.
7. SDK Phase 7 supports three.js and React Three Fiber applications with
   native texture and compressed-asset decoding, positional audio and
   pointer events from NitroUI's gestures.
8. Complete native NitroUI SDK delivery with `nitro-mmkv` in Phase 8.

### NitroUI on the Web

After NitroUI SDK Phase 4 and [Web Phase 6](platforms/web/bitmeadow-web-platform-plan.md#phase-6--deliver-the-web-sdk),
qualify [optional Web delivery](frameworks/nitro-ui/nitro-ui-sdk-plan.md#optional-web-delivery).
Run React in the [browser's JavaScript engine](frameworks/nitro-ui/nitro-ui-platform-plan.md#web-host).
Generate bindings from the shared specs to Swift NucleusUI in Wasm.
Check the same TypeScript on installed Hermes and in an external Web
consumer. Keep the Swift-only Web SDK, native SDK phases and first-party
shell qualification independent.

### First-party shell qualification

After [native shell Phase 6](desktop/shell/native-shell-completion-plan.md),
NitroUI platform Phase 9 and SDK Phase 4, qualify the
[React-led shell](desktop/shell/nitroui-shell-plan.md) against the Swift-authored baseline.
Both use NucleusUI. Exercise specialized Swift views inside NitroUI layouts.
This consumer track adds no gate to the remaining SDK phases, the engine
sequence or compositor qualification. Preserve a single installed shell.

### Engine

Detailed engine and tool plans live in the private engine repository.
The following handoffs preserve the existing engineering sequence.
Public builds require only platform sources and independent fixtures.

1. Start downstream engine core work on the published NucleusGPU surface
   established by system architecture Phase 9.
2. [GPU Phase 2](graphics/bitmeadow-gpu-plan.md#phase-2--supply-vulkan-and-slang)
   starts with Linux direct drawing and shader delivery. Complete the
   general backend with engine core Phase 6. Reuse the qualified
   Vulkan binding and test the general device contract independently.
   The private roadmap retains the core, scripting and typed shader sequence.
3. After those stages, complete [game input](engine/bitmeadow-game-input-plan.md)
   and then the [terminal](desktop/bitmeadow-terminal-plan.md). Their public
   interfaces support independent applications.
4. Follow the [GPU view plan](graphics/gpu-view-plan.md) from Phase 4, on
   Windows. Linux and macOS are complete. It is independent of the order above.

Further [platform reach](#deferred-infrastructure-plans) awaits downstream
qualification. [Apple mobile applications](#ios-and-ipados-applications)
proceed independently.

### Developer workflows

Both roles build in a declared environment, so a first clone of a revision
protected main has built fetches its products and compiles nothing. Every
macOS build action runs under the
[confinement](collider/collider-architecture.md#macos-confinement), which is
[qualified](collider/collider-build-qualification.md#macos-confinement) on
hosted runners and a developer's Mac, and every Linux action in a root of
the [Linux environment](collider/collider-architecture.md#linux-environment),
[qualified](collider/collider-build-qualification.md#linux-environment-replacement)
on hosted runners, a clean host and a workstation.

Maintain the [local iteration budgets](collider/collider-build-qualification.md#warm-iteration-budgets).
Keep the [open checks](collider/collider-build-qualification.md#open)
and the following work independent of each other.

1. Complete [hardware qualification records](collider/hosted-ci-plan.md) for
   the tested product digests.
2. Complete [contributor CI](collider/contributor-ci-plan.md): every pull request runs
   the role jobs on standard hosted runners, reading protected-main's products
   and handing its own between its jobs, and
   [omits work only on signed evidence](collider/contributor-ci-plan.md#omit-work-only-on-signed-evidence).
3. Follow [CI build role placement](collider/ci-build-role-placement-plan.md)
   to reduce dependence on hosted Mac capacity, starting with Vulkan
   generation. Keep selective check execution under contributor CI.
4. Stage [npm native sources](frameworks/nitro-ui/npm-native-sources-plan.md) once NitroUI's
   Phase 2 brings the `nitro-ui/` workspace.
5. Complete [Linux distribution](distribution/linux-package-distribution-and-update-plan.md)
   Phase 9, development generations beside the installed session on the
   developer's Linux machine.

### Platform completion

1. Complete [macOS Metal app host](platforms/macos/macos-metal-app-host-plan.md) Phase 8
   for application bundles.
2. [Android Swift/Java end-to-end qualification](platforms/android/android-swift-java-qualification.md)
3. [Android render stack](platforms/android/android-render-stack-plan.md)
   Phases 1 through 5 passed with native Swift views, disposable emulator
   coverage and Pixel 7 Pro presentation at 120 Hz. NitroUI integration
   remains deferred.
4. Complete the [distributed actors plan](desktop/session/distributed-actors-plan.md): the
   Linux session plane's conversations as distributed actor interfaces over
   one actor system, with every hand-written request enum, codec, and
   protocol version deleted, if the measurements in Phase 2 hold.
5. [Glyph weight](frameworks/ui/text-glyph-weight-plan.md)

## Deferred infrastructure plans

- The [platform identity migration](distribution/platform-identity-migration-plan.md)
  starts with an approved public naming map. It covers installed state,
  source and binary contracts, distribution and consumer verification.
  Current names remain authoritative until the migration.
- The [search and discovery plan](platforms/web/web-search-discovery-plan.md)
  follows Web Phase 6 for sites that embed a published application.
  Qualify the public HTML and the running canvas together. SDK delivery
  remains independent of search engines.
- Resume [platform reach](platforms/bitmeadow-platform-reach-plan.md) after
  the Windows host and downstream editor export qualify. Follow Windows
  capabilities with Android engine integration and arm64 desktop roles.

- Revisit [Collider project isolation](collider/collider-project-architecture-plan.md)
  when an independent SDK consumer needs coordinated machine access.
  Start with that consumer and the current build and reuse
  baselines. No active platform phase depends on this work.
- Resume [product-store collection](collider/product-store-collection-plan.md)
  only once retention roots have expired and the
  [inventory](collider/collider-build-qualification.md#product-store-inventory)
  shows material bytes that they alone name. The first expire on
  2027-03-08. Recording retention roots and measuring usage stay active.

## Deferred product plans

- Linux product delivery remains deferred. Restore package construction
  and lifecycle evidence under Phase 2 of the
  [Linux package distribution and update plan](distribution/linux-package-distribution-and-update-plan.md)
  before resuming distribution. Then proceed in this order:
  1. Phase 3 of the
     [Linux package distribution and update plan](distribution/linux-package-distribution-and-update-plan.md):
     authenticate protected-main inputs at the reservation authority, finalize
     the exact payloads under reserved `YYYY.MM.DD.N` versions, qualify those
     final bytes with reproduction evidence, and assemble signed repository
     snapshots and enrollment packages offline.
  2. Phase 5 of that plan: qualify each unchanged artifact digest on Ubuntu
     26.04, Fedora, and Arch from the signed snapshots.
  3. Repeat the [compositor hardware scenarios](desktop/compositor/compositor-hardware-qualification.md) with evidence bound to the exact
     package cohorts, including the by-hand hardware records of Phase 9 of the
     [hosted CI plan](collider/hosted-ci-plan.md).
  4. Phase 6 of that plan: publish qualified cohorts through the GitHub
     Release and R2 authorities.
  5. Phase 7 of that plan: qualify public nightly enrollment, updates,
     recovery, downgrade, key transition, removal, and reinstallation.
  6. Phase 8 of that plan: qualify the artifact on physical x86_64 hardware.
- [Desktop reporting](desktop/desktop-reporting-plan.md) covers crash reports,
  performance summaries and usage counts. Its Phase 1 captures crashes
  locally and can start alone. Phases 2 through 4 follow Phase 6 of Linux
  distribution.
- The [CEF qualification](engine/cef-qualification-plan.md) waits until the Nucleus
  engine adopts CEF. The [shell media surface](desktop/shell/shell-media-surface-plan.md)
  requires qualified CEF and the completed native shell.

- Three shell plans wait for the [NitroUI decision](desktop/shell/nitroui-shell-plan.md),
  so their views are written once. Then proceed in this order:
  1. The [shell settings application](desktop/shell/shell-settings-application-plan.md).
  2. [Shell extensions](desktop/shell/shell-extensions-plan.md), whose
     settings and catalog appear in that application.
  3. [Shell desktop widgets](desktop/shell/shell-desktop-widgets-plan.md).

- [Multi-channel release promotion](distribution/multi-channel-release-promotion-plan.md)

## Research and qualification

Dated investigations preserve observations and reopening conditions. Verify
current behavior before using one to change a requirement or claim support.

- [Linux kernel leverage](platforms/linux/linux-kernel-leverage.md)
- [Nvidia DRM observations](desktop/compositor/drm-scanout-nvidia.md)
- [Linux build toolchain faults](platforms/linux/linux-build-toolchain-faults.md)
- [Compositor hardware qualification](desktop/compositor/compositor-hardware-qualification.md)
- [Collider build qualification](collider/collider-build-qualification.md)
- [System architecture qualification](architecture/system-architecture-qualification.md)
- [Web platform qualification](platforms/web/web-platform-qualification.md)
- [Browser Graphite qualification](platforms/web/browser-graphite-qualification.md)
- [Graphite composition audit](graphics/graphite-composition-audit.md)
- [Native render qualification](graphics/native-render-qualification.md)
- [Swift Vulkan qualification](graphics/swift-vulkan-qualification.md)
- [Noctalia parity inventory](desktop/shell/noctalia-parity-inventory.md)
- [CEF](../bindings/cef/README.md) states how the official distributions are acquired, packaged, and moved to a new release.
