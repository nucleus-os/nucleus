# macOS Metal app host plan

Status: active. Phases 1 through 5 are complete and supply the application host and external GPU composition for the external GPU sample; Phase 7 is next, after Phase 1 of the [NucleusUI desktop foundations plan](../../frameworks/ui/nucleus-ui-desktop-foundations-plan.md), and Phase 8 follows it. NitroUI applications run on macOS through the [NitroUI platform plan](../../frameworks/nitro-ui/nitro-ui-platform-plan.md), whose gates run on macOS. The [Swift SDK distribution](../../distribution/swift-sdk-distribution.md) owns external consumption.

## Invariant

A Nucleus application builds for macOS 27 on Apple silicon from the same
`App`, `Scene`, and view source that runs on Linux and Android. It renders its
self-drawn UI through the shared Metal renderer into one `CAMetalLayer` per
window. Graphite supplies the initial implementation. Preserve drawable
ownership and external texture ordering when [native render execution](../../graphics/native-render-execution-plan.md)
qualifies individual operations. AppKit supplies run-loop ownership, windows, input, text input,
pasteboard, accessibility, menus, and appearance. `@main struct MyApp: App`
launches on the AppKit host without host-installation code.

Keep GPU types inside backends and their integrations. Preserve the
Phase 3 rendering behavior through the [rendering and presentation](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
The macOS integration owns drawable acquisition and transaction timing.
Use the view's display link for [frame scheduling](../../graphics/frame-scheduling-and-presentation-plan.md).
Check the current screen preference when arming it. A future Metal display
link must replace the window's grant source if adopted, so an external
producer never races a second display clock.
Metal device and queue operations also serve offscreen targets without
AppKit. Preserve Linux and Android behavior as these responsibilities move.

macOS products build natively on the host with the Xcode toolchain through
Collider. The Mac runs no containers, and macOS needs no Nucleus-built Swift
SDK.

## Decisions

- **Native Metal.** The application path never runs Vulkan through MoltenVK or
  KosmicKrisp. Native Metal provides live-resize synchronization with the
  window server, extended dynamic range, ProMotion pacing, and unmediated
  Xcode GPU tooling.
- **One `CAMetalLayer` per window.** The render core already composites the
  retained layer tree, computes damage, and plans frames. Mapping every Nucleus
  layer to a `CALayer` would duplicate that compositor. `CALayer` children
  appear only for externally produced content such as video `IOSurface`s.
- **Skia shaping with the CoreText font host.** SkParagraph, HarfBuzz, and ICU
  shape text on this native path. Compare layout using matched fonts and
  shaping inputs. CoreText supplies font
  discovery, fallback, the system font, and glyph rasterization. Text golden
  images are per platform; geometry golden images are shared.
- **Hard requirements.** The Metal device must support `MTLGPUFamily.apple7`
  and `metal3`. Device bring-up fails on anything older.
- **No JIT.** Hermes runs precompiled bytecode. The hardened runtime carries no
  JIT entitlement.

## Phase 1 — Build and test the portable core on macOS

Condition every GNU-linker flag in `Package.swift` on `.linux` or `.android`:
`--start-group`/`--end-group`, `--exclude-libs`, `-z relro`, `-z now`,
`--no-undefined`, `--as-needed`, `--export-dynamic`, and `-latomic`. Condition
`-DSK_VULKAN` the same way. This includes the test, benchmark, and sanitizer
targets whose linker settings have no condition today. macOS link settings use ld64 forms and `linkedFramework`.

Make the portable closure compile against Darwin:

- `NucleusFoundation`, `NucleusDiagnostics`, `NucleusGraphics`,
  `NucleusAnimation`, `NucleusComposition`, `NucleusPresentation` and `NucleusRendering`;
- `Layers`, `NucleusUI`, `RenderModel`, `RenderHost`;
- `NucleusApp`, `UIEmbedder`, `AppHostBundle`, `Tracy`.

The core component gains a `macos-arm64` lane. It runs as a host Swift action
on `ExecutionPlatform.macOSARM64Native`, invokes SwiftPM with the `swiftbuild`
build system and the Xcode toolchain, and builds only that closure and its
Skia-free tests: `AppTests`, `RenderModelTests`,
`RenderHostTests`, `DiagnosticsTests`, `UIEmbedderTests`,
and `RuntimeGraphTests`.

Gate: the `macos-arm64` core lane passes those tests. The Linux and Android core
lanes are unchanged.

Status: complete.

- Every GNU-linker flag and `-DSK_VULKAN` in `Package.swift` is conditioned on
  `.linux` or `.android`. The closure needed one source change: the logger test
  imports its C library per platform instead of `Glibc` alone.
- `collider test macos` selects the lane, `core.test.macos-arm64`, and
  `collider test core`, `runtime`, and `all` include it. It runs on the host
  through the `host.debug` SwiftPM context. `SwiftTestScope.product` runs one
  `swift test --test-product` per named bundle, because the rest of the package
  does not build for Darwin.
- Evidence: `collider test macos` ran all six bundles as `nucleus-builder`,
  85 tests passing. Both Collider host packages pass `swift test`. The Linux
  and Android core lanes pass in protected-main verification of `6b3a6d4b`
  and `12f31781`.

## Phase 2 — Build Skia with Metal and render offscreen

Split `commonGNArguments` in `CoreColliderRecipe` into backend-neutral arguments
and per-target arguments. A new host-native action builds Skia for macOS with
`target_os="mac"`, `target_cpu="arm64"`, `skia_enable_graphite=true`,
`skia_use_metal=true`, `skia_use_vulkan=false`, `skia_use_fontconfig=false`,
and the CoreText font host. It stages the finished libraries and public
headers into `~/.cache/nucleus/nucleus-native-sdk/macos-arm64/render`. DEPS
acquisition remains the existing host step.

`TextRegistry.cpp` creates its platform font manager with
`SkFontMgr_New_CoreText` on Apple targets.

`SkiaGraphiteBridge` gains a Metal context and Metal texture wrapping:

- `MetalContextDescriptor` carries the device and command queue as opaque
  retained `CFTypeRef` values.
- `makeGraphiteMetalContext` builds a Graphite context from an
  `MtlBackendContext`.
- `MetalTextureDescriptor`, with `wrapBackendImage` and `wrapBackendSurface`,
  wraps an `MTLTexture` as a sampleable image or a render target.

The façade stays C++: Skia's Metal backend context holds Core Foundation
references, so Swift passes opaque handles and no Objective-C++ translation
unit is needed. Presentation submits Graphite's recording and then commits a
command buffer on the same `MTLCommandQueue` that presents the drawable.

The phase opens with a Collider test running under the builder identity. It
creates the system default Metal device, encodes an offscreen clear, and
observes command-buffer completion. That result gates the rest of the phase.

Gate: `SkiaGraphiteTests` and `UITests` pass on the `macos-arm64`
lane against offscreen Metal render targets. Geometry golden images are shared
with Linux and text golden images are recorded per platform.

Status: complete. Linux and Android pass in protected-main verification of
`6b3a6d4b` and `12f31781`.

- `core.skia.macos-arm64` builds Skia on the host with the launcher's Xcode
  `clang` and a pinned mac-arm64 GN and ninja (`core.gn-install.macos-arm64`,
  `core.ninja-install.macos-arm64`). GN reads an overlay of the Skia checkout whose
  `third_party` is rebuilt as real directories of per-file links, because
  Skia's third-party build files reach `../externals` and a linked directory
  resolves that against the checkout. `core.native-sdk.macos-arm64` publishes
  the archives and include links to `nucleus-native-sdk/macos-arm64/render`.
- The container targets keep their exact GN argument string and archive list,
  so their Skia task identities are unchanged.
- The `macos.arm64.debug` SwiftPM context adds the SDK's Skia headers and the
  materialized DEPS root as system include directories and its archives as a
  library directory. The lane runs the Skia Graphite and UI bundles there.
- `Package.swift` declares Skia's defines once (`skiaCxxSettings`, `SK_METAL`
  on macOS) and links the bridge against the archives and frameworks on macOS.
- The façade fences its Vulkan code on non-Apple targets and adds the Metal
  context and texture wrapping. CoreText supplies fonts on Apple targets, and
  the default UI family list lives in `defaultFontFamilies()`: "System Font" on
  Apple targets.
- The opening probe passed under the builder identity and was replaced by
  `MetalGraphiteTests`, which create a Graphite context on the system device,
  read an offscreen draw back through Graphite, and wrap a Metal texture as a
  render target and as a sampled image.
- No text golden images exist in these bundles. Two UI tests asserted
  properties of the Linux fonts: one now expects the condensed face SF
  supplies, and caret navigation starts where any sans font gives the same
  answer.
- Evidence: `collider test macos`, as `nucleus-builder`, builds Skia through
  the graph and passes all six bundles, including the 50
  `SkiaGraphiteTests` (`MetalGraphiteTests` among them) and the 743
  `UITests`. Both Collider host packages pass `swift test`.

## Phase 3 — Split the render core into a neutral core and GPU backends

Status: complete. The Linux and Android lanes pass in protected-main
verification of `6b3a6d4b` and `12f31781`. Re-audited against the code after Phase 2: the C++ façade
already selects its Metal or Vulkan seam per platform, and `RenderCore` itself
owns the Vulkan instance, device, and per-client Vulkan state.

This phase moves code that the
[render concurrency and presentation pipeline](../../graphics/render-concurrency-and-presentation-pipeline-plan.md)
and [GPU driver capability adoption](../../graphics/gpu-driver-capability-adoption-plan.md)
plans change. Neither has started a phase; both are re-audited against the
split before they continue.

This phase's native renderer groups the following operations. The later
[rendering and presentation](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
isolates portable planning from Graphite and device integration.

- the presentation walk, `PresentationScene`, `FramePlan`, damage, footprint,
  and frame demand;
- `RenderTransactionLowering` consumption, `FrameDriver`, accumulators, and
  Graphite recording;
- `TextureRegistry`, image decoding, shared-memory client uploads, the output
  presentation ledger, telemetry, and snapshot capture over Graphite readback.

`RenderCore` becomes `RenderCore<GPU: RenderGPU>`. The `RenderGPU` protocol is
the backend boundary. A conforming backend:

- creates the device and the Graphite context, and tears both down after the
  core releases every Graphite object;
- names its frame target as an associated type and wraps it as a Graphite
  surface for one frame;
- submits one recording against that target, including whatever wait and
  signal objects the target carries;
- imports external images and wraps them as Graphite images;
- owns every backend-specific resource the core used to hold, and releases
  each one when the core reports the submission serial that last used it.

Completion stays neutral: the core polls Graphite's submission serial on every
backend. `PresentationBackend` gains `associatedtype GPU: RenderGPU`;
`acquireTarget` returns `GPU.FrameTarget`, and `renderReady` is generic over
the backend instead of taking an existential.

`RendererVulkan` (Linux and Android) holds `VulkanRenderGPU`:

- the Vulkan instance and device owners, `NucleusVulkanResources`,
  `NucleusVulkanRequirements`, and `VulkanPresentation`;
- `VulkanFrameTarget` (formerly `AcquiredFrameTarget`) and `FrameTargetKind`;
- `NucleusVulkanDmaBuf`, the imported client-surface images, client acquire
  semaphores, and DMA-BUF capture;
- `SwapchainPresenter` and `ScanoutSurface`.

`RendererMetal` (Apple) holds `MetalRenderGPU` over `MTLDevice` and
`MTLCommandQueue`. Its `MetalFrameTarget` carries the target texture.
`MacPresentation` retains the drawable. Its marker follows
Graphite on the same queue and schedules display or waits for scheduling
before presenting in the live-resize transaction.

`Graphite.hpp` stays one header with per-platform seams, as Phase 2 left it.
The compositor's `RendererDevice`, the window-client render engine, and the
Android render engine and presenter move to `RenderCore<VulkanRenderGPU>` and
`RendererVulkan` in the same change. There is no compatibility alias.

Gate:

- The Linux renderer, compositor renderer, window-client, and Android renderer
  tests pass, including the `gpu-headless` lane.
- On the `macos-arm64` lane, `RendererTests` pass, and
  `RendererMetalTests` render a retained tree through
  `RenderCore<MetalRenderGPU>` into an offscreen Metal target and read back the
  expected pixels.
- A Metal presentation backend over offscreen targets passes the
  presentation-backend contract test support on the `macos-arm64` lane.

## Phase 4 — Implement the AppKit window, input, and frame host

Status: complete. The user qualified `NucleusMacSample` on the Mac. It now
lives on as the cross-platform UI sample in `nucleus-os/samples`.
`MacHost` is the first production `PlatformAppHost` and presents
through `RenderCore<MetalRenderGPU>`. The `Nucleus` umbrella defines
`App.main()` and passes the AppKit host as the default on macOS; an installed
host wins. Wayland does not yet produce `magnify` or `rotate`, because the
window client receives no pointer-gesture events. Native frame pacing
follows the presentation clocks of the
[runtime architecture](../../architecture/nucleus-runtime-architecture.md). Gate evidence: the
twelve macOS-lane bundles pass under plain SwiftPM, including 19
`MacHostTests`, the `FrameCallbackTests`, and a tabular-digits layout
test on the Skia text stack.

`platforms/macos/` owns `MacHost`, which conforms to
`PlatformAppHost`.

- **Run loop.** `run()` blocks on `NSApplication.run()`.
- **Windows.**
  - Each scene becomes an `NSWindow` whose content view is backed by a
    `CAMetalLayer`.
  - During live resize the layer uses `presentsWithTransaction`.
  - Backing-scale changes reach the render core as scale changes.
  - Frame pacing comes from the view's display link.
- **Roles.**
  - `ScenePresentationRequest.role` maps to `NSWindow` for ordinary windows.
  - Roles with no macOS equivalent map to `NSPanel`.
  - `SceneActivationPolicy.nonactivating` maps to a nonactivating panel.
- **Pointer and scroll input.** `NSEvent` pointer events translate into
  NucleusUI events. Scroll events forward their phase and momentum phase, so
  momentum comes from AppKit.
- **Magnify and rotate.** NucleusUI gains `magnify` and `rotate` event types
  carrying `magnification` and `rotation`. AppKit's events and the Wayland
  pointer-gestures protocol both produce them.
- **Keyboard.** The [Mac host](../../../platforms/macos/Sources/MacHost/MacVirtualKey.swift)
  maps virtual key codes to `PhysicalKey` and forwards composed text separately.
- **Cursor and appearance.**
  - NucleusUI `Cursor` values map to `NSCursor`.
  - The effective appearance and accent color feed the color scheme.
- **Per-frame callback.** `View` gains a public per-frame callback. A view
  registers with `requestFrames(_:)`, and every presented frame calls it with
  the predicted presentation time until the view cancels. The AppKit display
  link and the compositor frame loop drive it through
  `UIContext.advanceAnimations`.
- **Tabular digits.** `FontDescriptor` gains a tabular-digits feature, which
  SkParagraph applies as the OpenType `tnum` feature.

The `Nucleus` product's macOS closure includes `MacHost`. On macOS the
umbrella resolves the AppKit host as the default for `App.main()`. `NucleusApp`
depends on no platform host. A `NucleusMacSample` executable target exercises
the host.

Gate:

- The event, magnify, key-table, and cursor translators pass behavior tests on
  the `macos-arm64` lane, with AppKit value inputs and no window-server
  session.
- The per-frame callback passes behavior tests against `InMemoryAppHost`.

The user then runs `NucleusMacSample` to qualify window presentation, live
resize, and trackpad scrolling and magnification.

## Phase 5 — Composite external GPU content

Status: complete on macOS: it passes its gate on the `macos-arm64` lane, and
the SDK consumer presents a Metal frame through the exported SDK. The Linux
DMA-BUF frame is implemented and `DmaBufImageFrameTests` passes in
protected-main verification. Its `gpu-drm` gate needs Linux GPU hardware, so it
moves to Phase 9 of the
[hosted CI plan](../../collider/hosted-ci-plan.md#phase-9-qualify-hardware-by-hand),
which qualifies the GPU lanes on that hardware by hand.

Achieved on macOS:

- `ExternalImageView` (NucleusUI) owns one client surface from the host's
  package `ExternalImageService`, allocated with the first frame and returned
  when the view leaves its hierarchy. Each frame republishes the layer's
  content as `.external(surface)`, which damages it; the view draws nothing
  itself.
- `NucleusMetal`, re-exported by the umbrella on macOS, holds the public
  `MetalImageFrame` and `ExternalImageView.metalDevice` /
  `present(_:)`. `present` rejects a frame whose size is not the view's
  `pixelSize`.
- `MetalRenderGPU` imports a frame as a `MetalClientImage`. A frame whose event
  has not reached its ready value is a pending acquire, and Graphite waits on
  it through a Metal wait semaphore (`GraphiteContext::submitWaitingOnEvents`).
  The release value is signalled from the CPU when the completion poll shows
  the last composition that sampled the frame has finished; the Mac host keeps
  its display link polling while any replaced frame awaits release.
- Gate evidence: `MetalExternalImageTests` (a producer on its own
  `MTL4CommandQueue`: ordering against siblings above and below, the ready
  wait, release after completion, byte-exact pixels at backing scale 2,
  resize) and `ExternalImageViewTests`. The ready-wait test fails when the
  wait semaphores are removed. All twelve `macos-arm64` lane bundles pass
  under plain SwiftPM; the Collider lane run is pending.

Achieved on Linux:

- `NucleusDmaBuf`, re-exported by the umbrella on Linux, holds the public
  `DmaBufImageFrame` and `ExternalImageView.dmaBufTarget` / `present(_:)`. A
  frame borrows its plane descriptors and acquire sync_file; `present` rejects a
  size other than `pixelSize` and a format outside the target's sampled table
  before anything is imported.
- Release is a main-actor handler on the frame, run once the last composition
  that sampled it completes. The core already learns completion on the CPU, so
  a release fence would only report a point that has passed.
  `DmaBufReleaseQueue` maps the core's per-surface retirement reports, which
  arrive in retirement order, to each frame's handler.
- The window client's `WindowClientExternalImages` imports frames through
  `registerSurfaceTexture`, so composition waits on the acquire fence through
  the existing client acquire semaphore. The Linux Vulkan contract
  requires DMA-BUF and sync_file import. The engine polls retirement while
  frames await release and releases the rest at shutdown; the shell passes the
  service to its views.
- Gate evidence so far: `DmaBufImageFrameTests` (validation, release order)
  pass on macOS. `gpuDRM_externalFramesImportAndReleaseInOrder` imports GBM
  buffers into a real Vulkan render core on the provisioned render node and
  checks release order, the unsampled-format rejection, surface return, and
  shutdown release; it compiles and runs only on the Linux lane.
- The DRM fixture now renders an imported GBM frame between a background
  and foreground layer and checks exact BGRA samples at backing scale 2.
  It then replaces the frame with a smaller GBM buffer and checks the new
  pixels, the exposed background, and the foreground. These assertions
  still need the `gpu-drm` hardware run. The producer exports Vulkan
  completion as a sync_file and the fixture checks that composition consumes
  each imported acquire. The headless lane has no DMA-BUF import.

NucleusUI gains a public `ExternalImageView`. It displays frames that a
producer outside the UI renderer renders on the same GPU, and it composites
them in the view tree like any other content, beneath and above sibling views.

- **The Metal frame.** On macOS a frame is a `MetalImageFrame`, public in a
  module the `Nucleus` umbrella re-exports on Apple platforms. It carries an
  `MTLTexture`, an `MTLSharedEvent`, a ready value, and a release value.
  - The Metal backend imports the texture as a Graphite backend image.
  - The recording waits on the ready value as a Graphite wait semaphore before
    sampling.
  - When the composition that sampled the frame completes, it signals the
    release value.
  - The producer reuses a texture only after its release value is signaled.
- **Device.** The Metal backend exposes its `MTLDevice` to producers, which
  create their textures on it.
- **Pixel exactness.** The texture's pixel size equals the view's backing
  size, so the frame composites without resampling.
- **Linux.** The Vulkan backend's frame is a DMA-BUF with a sync_file acquire
  and a release handler, reusing `registerSurfaceTexture`. It lands with this
  phase so the view's API is backend-neutral from the start.
- **Pacing.** A producer paces itself with the view's per-frame callback.

Gate:

- **macOS.** Compositing tests on the `macos-arm64` lane render a producer
  frame on a separate `MTL4CommandQueue` and verify:
  - ordering against sibling views above and below;
  - the wait on the ready value;
  - the release signal;
  - byte-exact pixels at integer backing sizes;
  - resize.
- **Linux.** The same tests pass on the `gpu-drm` lane.

## Phase 6 — Consume Nucleus from an external package

Status: superseded by [Swift SDK distribution](../../distribution/swift-sdk-distribution.md).
External packages consume a generated, published SDK package rather than this
checkout. A local binary target cannot carry the native libraries here:
SwiftPM refuses to resolve a manifest whose binary artifact is missing.

## Phase 7 — Text input, pasteboard, accessibility, and menus

Status: next.

- **Text input.** The content view implements `NSTextInputClient` over the
  platform-neutral editor, with the same semantic mapping as the text-input-v3
  adapter:
  - marked text is preedit and `insertText` is commit;
  - `firstRect(forCharacterRange:)` positions the candidate window;
  - `interpretKeyEvents` receives only keystrokes the keymap leaves unbound,
    and `doCommand(by:)` does nothing: the keymap is the only source of
    commands, and its default macOS bindings carry Cocoa's standard text
    bindings.

  Focused secure fields enable secure event input.
- **Pasteboard.** `NSPasteboard` backs the `Pasteboard` service. Dragging
  source and destination adapters carry drag and drop.
- **Accessibility.** An `NSAccessibilityElement` projection consumes
  `AccessibilityTreeSnapshot` and `AccessibilityTreeUpdate` and posts
  notifications for changes. Actions return through the owning `UIContext` on
  the main actor. Secure content is redacted before projection.
- **Menus.** The host builds the main `NSMenu` from NucleusApp's command menus
  of Phase 1 of the
  [NucleusUI desktop foundations plan](../../frameworks/ui/nucleus-ui-desktop-foundations-plan.md),
  including the standard application and Edit menus. Each item validates its
  command at the key window's responder chain and shows the keymap's binding.

Gate: the text-input, pasteboard, accessibility, and menu translators pass
behavior tests on the `macos-arm64` lane. The user runs the UI sample
in `nucleus-os/samples` to qualify VoiceOver and IME candidate placement.

## Phase 8 — Assemble application bundles

Status: follows Phase 7.

A Collider macOS assembly action produces an `.app` bundle. It writes:

- the executable under `Contents/MacOS`;
- a generated `Info.plist`;
- Hermes bytecode, fonts, and assets under `Contents/Resources`;
- an ad-hoc signature for local runs.

Developer ID signing, the hardened runtime, and notarization belong to the
release signing authority and never to the interactive account. Locally dirty
or non-`main` bundles never qualify for delivery.

Gate: an assembled sample bundle passes structural validation and ad-hoc
signature verification.
