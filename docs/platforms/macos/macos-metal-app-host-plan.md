# macOS Metal app host plan

Status: active. Phases 1 through 5 supply the application host and
external GPU composition. [Swift SDK distribution](../../distribution/swift-sdk-distribution.md)
supersedes Phase 6. Phase 7 requires the keymap in Phase 1 of the
[BitmeadowUI desktop foundations plan](../../frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md).
Repeat the [frame delivery checks](../../graphics/application-render-qualification.md#mac-frame-delivery-after-idle)
when changing scheduling or transitions.
Phase 8 follows Phase 7. The [NitroUI platform plan](../../frameworks/nitro-ui/nitro-ui-platform-plan.md)
owns integration of NitroUI applications.

## Invariant

A Bitmeadow application builds for macOS 27 on Apple silicon from the same
`App`, `Scene`, and view source that runs on Linux and Android. It renders its
self-drawn UI through the shared Metal renderer into one `CAMetalLayer` per
window. The [Metal composer](../../graphics/native-render-qualification.md#metal-composition-of-applications)
draws its frames, and Graphite paints what they show. AppKit supplies run-loop
ownership, windows, input, text input, pasteboard, accessibility, menus, and
appearance. `@main struct MyApp: App` launches on the AppKit host without
host-installation code.

Keep GPU types inside backends and their integrations. Preserve the
Phase 3 rendering behavior through the [rendering and presentation](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation).
The macOS integration owns drawable acquisition and transaction timing.
The render thread's `CAMetalDisplayLink` supplies both drawable and
target for [frame scheduling](../../architecture/bitmeadow-runtime-architecture.md#frame-opportunities).
AppKit forwards display preferences with geometry and backing scale.
Metal device and queue operations also serve offscreen targets without
AppKit. Preserve Linux and Android behavior as these responsibilities move.

macOS products build natively on the host with the Xcode toolchain through
Collider. The Mac runs no containers, and macOS needs no Bitmeadow-built Swift
SDK.

## Decisions

- **Native Metal.** The application path never runs Vulkan through MoltenVK or
  KosmicKrisp. Native Metal provides live-resize synchronization with the
  window server, extended dynamic range, ProMotion pacing, and unmediated
  Xcode GPU tooling.
- **One `CAMetalLayer` per window.** The render core already composites the
  retained layer tree, computes damage, and plans frames. Mapping every Bitmeadow
  layer to a `CALayer` would duplicate that compositor. `CALayer` children
  appear only for externally produced content such as video `IOSurface`s.
  [Rotating window surfaces](../../frameworks/ui/native-layout-qualification.md#where-a-backlogged-scroll-waits)
  saved composition work but lost the drawable's presentation evidence.
  Keep the shared Dual Kawase material on Metal.
- **Skia shaping with the CoreText font host.** SkParagraph, HarfBuzz, and ICU
  shape text on this native path. Compare layout using matched fonts and
  shaping inputs. CoreText supplies font
  discovery, fallback, the system font, and glyph rasterization. Text golden
  images are per platform; geometry golden images are shared.
- **Hard requirements.** The Metal device must support `MTLGPUFamily.apple7`
  and `metal4`. Device bring-up fails on anything older. Native composition
  and `BitmeadowGPU` use Metal 4 alone. Graphite keeps a classic queue, which
  shared events order against them.
- **No JIT.** The hardened runtime carries no JIT entitlement. Only
  applications that select NitroUI need Hermes and application bytecode.

## Phase 1 — Build and test the portable core on macOS

Condition every GNU-linker flag in `Package.swift` on `.linux` or `.android`:
`--start-group`/`--end-group`, `--exclude-libs`, `-z relro`, `-z now`,
`--no-undefined`, `--as-needed`, `--export-dynamic`, and `-latomic`. Condition
`-DSK_VULKAN` the same way. This includes the test, benchmark, and sanitizer
targets whose linker settings have no condition today. macOS link settings use ld64 forms and `linkedFramework`.

Make the portable closure compile against Darwin:

- `BitmeadowFoundation`, `BitmeadowDiagnostics`, `BitmeadowGraphics`,
  `BitmeadowAnimation`, `BitmeadowComposition`, `BitmeadowPresentation` and `BitmeadowRendering`;
- `Layers`, `BitmeadowUI`, `RenderModel`, `RenderHost`;
- `BitmeadowApp`, `UIEmbedder`, `AppHostBundle`, `Tracy`.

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
- Evidence: `collider test macos` ran all six bundles as `bitmeadow-builder`,
  85 tests passing. Both Collider host packages pass `swift test`. The Linux
  and Android core lanes pass in protected-main verification of `6b3a6d4b`
  and `12f31781`.

## Phase 2 — Build Skia with Metal and render offscreen

Split `commonGNArguments` in `CoreColliderRecipe` into backend-neutral arguments
and per-target arguments. A new host-native action builds Skia for macOS with
`target_os="mac"`, `target_cpu="arm64"`, `skia_enable_graphite=true`,
`skia_use_metal=true`, `skia_use_vulkan=false`, `skia_use_fontconfig=false`,
and the CoreText font host. It stages the finished libraries and public
headers into `~/.cache/bitmeadow/bitmeadow-native-sdk/macos-arm64/render`. DEPS
acquisition remains the existing host step.

`TextRegistry.cpp` creates its platform font manager with
`SkFontMgr_New_CoreText` on Apple targets.

`SkiaGraphiteBridge` gains a Metal context and Metal texture wrapping:

- `MetalContextDescriptor` carries the device and command queue as opaque
  retained `CFTypeRef` values.
- `makeGraphiteMetalContext` builds a Graphite context from an
  `MtlBackendContext`.
- `MetalTextureDescriptor`, with `wrapBackendSurface`, wraps an `MTLTexture` as
  a render target.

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
  the archives and include links to `bitmeadow-native-sdk/macos-arm64/render`.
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
- Evidence: `collider test macos`, as `bitmeadow-builder`, builds Skia through
  the graph and passes all six bundles, including the 50
  `SkiaGraphiteTests` (`MetalGraphiteTests` among them) and the 743
  `UITests`. Both Collider host packages pass `swift test`.

## Phase 3 — Split the render core into a neutral core and GPU backends

Complete. The shared core uses the
[device and drawing contracts](../../../backends/skia/Sources/Renderer/render/RenderGPU.swift)
with a [presenter](../../../frameworks/rendering/Sources/FrameExecution/PresentationBackend.swift)
for the selected target. Linux and Android verification passed at
`6b3a6d4b` and `12f31781`. Preserve retained-tree readback and
presentation contract checks on offscreen Metal targets.

The [Metal backend](../../../backends/metal/Sources/RendererMetal/MetalRenderGPU.swift)
owns the device and queue. The host retains the drawable. Order display
after all writers to its texture and return the slot once even when the
window moves or closes. Keep these guarantees across
[paint and composition submissions](../../graphics/rendering-architecture.md#submission-and-retirement).

## Phase 4 — Implement the AppKit window, input, and frame host

Status: complete. The user qualified `BitmeadowMacSample` on the Mac. It now
lives on as the cross-platform UI sample in `bitmeadowhq/samples`.
`MacHost` is the first production `PlatformAppHost` and presents
through `RenderCore<MetalRenderGPU>`. The `Bitmeadow` umbrella defines
`App.main()` and passes the AppKit host as the default on macOS; an installed
host wins. Wayland does not yet produce `magnify` or `rotate`, because the
window client receives no pointer-gesture events. Native frame pacing
follows the presentation clocks of the
[runtime architecture](../../architecture/bitmeadow-runtime-architecture.md). Gate evidence: the
twelve macOS-lane bundles pass under plain SwiftPM, including 19
`MacHostTests`, the `FrameCallbackTests`, and a tabular-digits layout
test on the Skia text stack.

`platforms/macos/` owns `MacHost`, which conforms to
`PlatformAppHost`.

- **Run loop.** `run()` blocks on `NSApplication.run()`.
- **Windows.**
  - Each scene becomes an `NSWindow` whose content view is backed by a
    `CAMetalLayer`.
  - AppKit scales the previous image until the window publishes the
    new layout. Ordinary resize revokes old offers while preserving a visible
    layer's display link on the same screen. Fullscreen success and
    failure both reconcile to AppKit's state. Repeat the
    [transition checks](../../graphics/application-render-qualification.md#mac-window-transitions)
    after changing geometry or presentation.
  - Backing-scale changes reach the render core as scale changes.
  - The render run loop's Metal display link paces ordinary work.
    During custom fullscreen animation AppKit drives intermediate
    geometry on the original window. The [handoff](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
    keeps acquisition exclusive and overlaps layout with recording.
    Check both [ordinary motion](../../graphics/application-render-qualification.md#mac-window-transitions)
    and [large layouts](../../graphics/application-render-qualification.md#mac-window-transitions).
- **Roles.**
  - `ScenePresentationRequest.role` maps to `NSWindow` for ordinary windows.
  - Roles with no macOS equivalent map to `NSPanel`.
  - `SceneActivationPolicy.nonactivating` maps to a nonactivating panel.
  - Only an automatic application window offers immersive presentation.
    Entry requires a visible, active key window outside a fullscreen
    transition. The host admits one owner at a time. Repeat the
    [coverage checks](../../graphics/application-render-qualification.md#mac-window-transitions)
    when changing system controls, screen geometry or exit handling.
- **Pointer and scroll input.** `NSEvent` pointer events translate into
  BitmeadowUI events. Scroll events forward their phase and momentum phase, so
  momentum comes from AppKit.
- **Magnify and rotate.** BitmeadowUI gains `magnify` and `rotate` event types
  carrying `magnification` and `rotation`. AppKit's events and the Wayland
  pointer-gestures protocol both produce them.
- **Keyboard.** The [Mac host](../../../platforms/macos/Sources/MacHost/MacVirtualKey.swift)
  maps virtual key codes to `PhysicalKey` and forwards composed text separately.
- **Cursor and appearance.**
  - BitmeadowUI `Cursor` values map to `NSCursor`.
  - The effective appearance and accent color feed the color scheme.
- **Per-frame callback.** `View` gains a public per-frame callback. A view
  registers with `requestFrames(_:)`, and every presented frame calls it with
  the predicted presentation time until the view cancels. The AppKit display
  link and the compositor frame loop drive it through
  `UIContext.advanceAnimations`.
- **Tabular digits.** `FontDescriptor` gains a tabular-digits feature, which
  SkParagraph applies as the OpenType `tnum` feature.

The `Bitmeadow` product's macOS closure includes `MacHost`. On macOS the
umbrella resolves the AppKit host as the default for `App.main()`. `BitmeadowApp`
depends on no platform host. A `BitmeadowMacSample` executable target exercises
the host.

Gate:

- The event, magnify, key-table, and cursor translators pass behavior tests on
  the `macos-arm64` lane, with AppKit value inputs and no window-server
  session.
- The per-frame callback passes behavior tests against `InMemoryAppHost`.

The user then runs `BitmeadowMacSample` to qualify window presentation, live
resize, and trackpad scrolling and magnification.

## Phase 5 — Composite external GPU content

Status: complete on macOS: it passes its gate on the `macos-arm64` lane, and
an external application presented a Metal frame through the exported SDK. The Linux
DMA-BUF frame is implemented and `DmaBufImageFrameTests` passes in
protected-main verification. Its `gpu-drm` gate needs Linux GPU hardware, so it
moves to Phase 9 of the
[hosted CI plan](../../collider/hosted-ci-plan.md#phase-9-qualify-hardware-by-hand),
which qualifies the GPU lanes on that hardware by hand.

Achieved on macOS:

- `ExternalImageView` (BitmeadowUI) owns one client surface from the host's
  package `ExternalImageService`, allocated with the first frame and returned
  when the view leaves its hierarchy. Each frame republishes the layer's
  content as `.external(surface)`, which damages it; the view draws nothing
  itself.
- `BitmeadowMetal`, re-exported by the umbrella on macOS, holds the public
  `MetalImageFrame` and `ExternalImageView.metalDevice` /
  `present(_:)`. `present` rejects a frame whose size is not the view's
  `pixelSize`.
- `MetalRenderGPU` imports a frame as a `MetalClientImage`. A frame whose event
  has not reached its ready value is a pending acquire, and Graphite waits on
  it through a Metal wait semaphore (`GraphiteContext::submitWithEvents`).
  The release value is signalled from the CPU when the completion poll shows
  the last composition that sampled the frame has finished; the Mac host keeps
  its render loop polling while any replaced frame awaits release.
- Gate evidence: `MetalExternalImageTests` (a producer on its own
  `MTL4CommandQueue`: ordering against siblings above and below, the ready
  wait, release after completion, byte-exact pixels at backing scale 2,
  resize) and `ExternalImageViewTests`. The ready-wait test fails when the
  wait semaphores are removed. All twelve `macos-arm64` lane bundles pass
  under plain SwiftPM; the Collider lane run is pending.

Achieved on Linux:

- `BitmeadowDmaBuf`, re-exported by the umbrella on Linux, holds the public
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

BitmeadowUI gains a public `ExternalImageView`. It displays frames that a
producer outside the UI renderer renders on the same GPU, and it composites
them in the view tree like any other content, beneath and above sibling views.

- **The Metal frame.** On macOS a frame is a `MetalImageFrame`, public in a
  module the `Bitmeadow` umbrella re-exports on Apple platforms. It carries an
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

## Phase 6 — Consume Bitmeadow from an external package

Status: superseded by [Swift SDK distribution](../../distribution/swift-sdk-distribution.md).
External packages consume a generated, published SDK package rather than this
checkout. A local binary target cannot carry the native libraries here:
SwiftPM refuses to resolve a manifest whose binary artifact is missing.

## Phase 7 — Text input, pasteboard, accessibility, and menus

Status: follows the desktop keymap.
Use the same committed geometry for input, accessibility and candidate
window placement. Exercise these conversions after resize and a screen change.

- **Text input.** The content view implements `NSTextInputClient` over the
  platform-neutral editor, with the same semantic mapping as the text-input-v3
  adapter:
  - marked text is preedit and `insertText` is commit;
  - `firstRect(forCharacterRange:)` positions the candidate window;
  - Give active composition first refusal. After explicit user overrides
    and application shortcuts, pass remaining text events through
    [AppKit key interpretation](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/HandlingKeyEvents/HandlingKeyEvents.html)
    using `interpretKeyEvents`. Route supported `doCommand(by:)`
    selectors through the focused Bitmeadow responder chain. Map movement,
    selection and deletion explicitly. Preserve the order of multiple
    callbacks from one interpretation. Never redispatch the original
    event or invoke an arbitrary selector on the editor. Give unsupported
    selectors normal responder fallback without reentering interpretation.

  Focused secure fields enable secure event input.
- **Pasteboard.** `NSPasteboard` backs the `Pasteboard` service. Dragging
  source and destination adapters carry drag and drop.
- **Accessibility.** An `NSAccessibilityElement` projection consumes
  `AccessibilityTreeSnapshot` and `AccessibilityTreeUpdate` and posts
  notifications for changes. Actions return through the owning `UIContext` on
  the main actor. Secure content is redacted before projection.
- **Menus.** The host builds the main `NSMenu` from BitmeadowApp's command menus
  of Phase 1 of the
  [BitmeadowUI desktop foundations plan](../../frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md),
  including the standard application and Edit menus. Each item validates its
  command at the key window's responder chain and shows the keymap's binding.

Today `MacSceneView` forwards keys, `MacHost` observes appearance and
builds the basic application menu, and scene teardown shuts down the
window pasteboard. Qualify the complete adapters on the Mac lane.

| Operation | Executor and behavioral check |
| --- | --- |
| Editing and shortcuts | AppKit interprets once. The focused editor executes. Change focus during marked text, then verify commit or cancellation and candidate bounds after resize. |
| Secure input | The key window balances secure event input across focus, resignation and close. Verify no secret in clipboard, drag payload or accessibility value. |
| Paste and drag | The window adapter reads the pasteboard or provider. Complete asynchronously after focus changes and after close. Only the original live target may accept a result. Cancel a drag without inserting. |
| Accessibility | The projection routes a VoiceOver action to the owning context once. Check changed bounds and removal after a screen change and close. |
| Menus | AppKit validates and dispatches the key window's command. Switch between two windows with different undo state. Verify enabled state, shortcut label and one undo. |
| Appearance | The host observes effective appearance and accessibility settings. Toggle contrast and light/dark with two windows and verify each follows its applicable override. |

Gate: cover marked text, dead keys, user text bindings, unsupported
selectors, shortcut overrides and a menu equivalent with no duplicate
edit. The text-input, pasteboard, accessibility, and menu translators pass
behavior tests on the `macos-arm64` lane. Use an attended SDK sample
to qualify VoiceOver and IME candidate placement.

## Phase 8 — Assemble application bundles

Status: follows Phase 7.

A Collider macOS assembly action produces an `.app` bundle. It writes
the executable under `Contents/MacOS`, generates `Info.plist`, copies
the application's fonts and assets into `Contents/Resources` and signs
the bundle ad hoc for local runs.

Swift-only applications require no NitroUI tools, Hermes runtime or
bytecode. For a NitroUI application, package the application bytecode
from the [SDK bundling plugin](../../frameworks/nitro-ui/nitro-ui-sdk-plan.md#phase-2--bundle-in-the-consumers-build)
with its resources. The consumer build compiles the release framework
into the executable.

Developer ID signing, the hardened runtime, and notarization belong to the
release signing authority and never to the interactive account. Locally dirty
or non-`main` bundles never qualify for delivery.

**Gate.** Verify the structure and ad-hoc signature of a Swift-only
sample with no Hermes dependency or payload. Repeat those checks for a
NitroUI application during SDK bundling qualification. The Swift bundle
can qualify independently.
