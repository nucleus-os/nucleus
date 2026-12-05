# macOS Metal app host plan

Status: active.

## Invariant

A Nucleus application builds for macOS 27 on Apple silicon from the same
`App`, `Scene`, and view source that runs on Linux and Android. It renders its
self-drawn UI through Skia Graphite's Metal backend into one `CAMetalLayer` per
window. AppKit supplies run-loop ownership, windows, input, text input,
pasteboard, accessibility, menus, and appearance. `@main struct MyApp: App`
launches on the AppKit host without host-installation code.

The render core contains no GPU-API types outside a backend module. Vulkan and
Metal backends implement one GPU backend contract. Linux and Android behavior
does not change when the Metal backend is added.

macOS products build natively on the host with the Xcode toolchain through
Collider. No Linux container participates in a macOS product, and macOS needs
no Nucleus-built Swift SDK.

## Decisions

- **Native Metal.** The application path never runs Vulkan through MoltenVK or
  KosmicKrisp. Native Metal provides live-resize synchronization with the
  window server, extended dynamic range, ProMotion pacing, and unmediated
  Xcode GPU tooling. The Vulkan-over-Metal path remains the concern of the
  [Apple Silicon virtualization target](apple-silicon-virtualization-target-plan.md),
  which hosts a Linux guest and is unrelated to native applications.
- **One `CAMetalLayer` per window.** The render core already composites the
  retained layer tree, computes damage, and plans frames. Mapping every Nucleus
  layer to a `CALayer` would duplicate that compositor. `CALayer` children
  appear only for externally produced content such as video `IOSurface`s.
- **Skia shaping with the CoreText font host.** SkParagraph, HarfBuzz, and ICU
  shape text on every platform, so layout is identical. CoreText supplies font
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
`-DSK_VULKAN` the same way. This includes the shared React Native settings and
the test, benchmark, and sanitizer targets whose linker settings have no
condition today. macOS link settings use ld64 forms and `linkedFramework`.

Make the portable closure compile against Darwin:

- `NucleusTypes`, `NucleusFoundation`, `NucleusDiagnostics`;
- `NucleusLayers`, `NucleusUI`, `NucleusRenderModel`, `NucleusRenderHost`;
- `NucleusApp`, `NucleusUIEmbedder`, `NucleusAppHostBundle`, `Tracy`.

The core component gains a `macos-arm64` lane. It runs as a host Swift action
on `ExecutionPlatform.macOSARM64Native`, invokes SwiftPM with the `swiftbuild`
build system and the Xcode toolchain, and builds only that closure and its
Skia-free tests: `NucleusAppTests`, `NucleusRenderModelTests`,
`NucleusRenderHostTests`, `NucleusDiagnosticsTests`, `NucleusUIEmbedderTests`,
and `NucleusRuntimeGraphTests`.

Gate: the `macos-arm64` core lane passes those tests. The Linux and Android core
lanes are unchanged.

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

`NucleusSkiaGraphiteBridge` gains a Metal context and Metal texture wrapping:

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

Gate: `NucleusSkiaGraphiteTests` and `NucleusUITests` pass on the `macos-arm64`
lane against offscreen Metal render targets. Geometry golden images are shared
with Linux and text golden images are recorded per platform.

## Phase 3 — Split the render core into a neutral core and GPU backends

This phase follows the
[render concurrency and presentation pipeline](render-concurrency-and-presentation-pipeline-plan.md)
and [GPU driver capability adoption](gpu-driver-capability-adoption-plan.md)
plans, because it moves the code they change.

`NucleusRenderer` keeps the backend-neutral pipeline:

- the presentation walk, `PresentationScene`, `FramePlan`, damage, and footprint;
- `RenderTransactionLowering` consumption and Graphite recording;
- texture identity in `TextureRegistry`, the output presentation ledger, and
  frame demand.

A GPU backend protocol owns everything else:

- Graphite context creation;
- frame-target acquisition, with a backend-associated target type;
- recording submission with a completion signal;
- external image import;
- snapshot readback and capture;
- teardown ordering.

`AcquiredFrameTarget` and `FrameTargetKind` move into `NucleusRendererVulkan`
with:

- `NucleusVulkanResources`, `NucleusVulkanRequirements`, `NucleusVulkanDmaBuf`;
- `VulkanPresentation`, `SwapchainPresenter`, `ScanoutSurface`;
- the Vulkan half of client-surface resource state.

`NucleusRendererMetal` implements the same protocol over `MTLDevice`,
`MTLCommandQueue`, `MTLTexture`, and `MTLSharedEvent`.

`Graphite.hpp` splits into a neutral header (context, recorder, recording,
surface, image, and text) plus Vulkan and Metal headers for their context and
texture descriptors. The compositor renderer, the window-client render engine,
and the Android renderer move to the new targets in the same change. There is
no compatibility alias.

Gate:

- The Linux renderer, compositor renderer, window-client, and Android renderer
  tests pass, including the `gpu-headless` lane.
- The Metal backend passes the presentation-backend contract test support on
  the `macos-arm64` lane.

## Phase 4 — Implement the AppKit platform host

`core/platform-macos/` owns `NucleusMacHost`, which conforms to
`PlatformAppHost`.

- **Run loop.** `run()` blocks on `NSApplication.run()`.
- **Windows.** Each scene becomes an `NSWindow` whose content view is backed by
  a `CAMetalLayer`. During live resize the layer uses `presentsWithTransaction`.
  Backing-scale changes reach the render core as scale changes. Frame pacing
  comes from the view's display link.
- **Roles.** `ScenePresentationRequest.role` maps to `NSWindow` for ordinary
  windows. Roles with no macOS equivalent map to `NSPanel`.
  `SceneActivationPolicy.nonactivating` maps to a nonactivating panel.
- **Input.** `NSEvent` pointer, keyboard, magnify, and rotate events translate
  into NucleusUI events. Scroll events forward their phase and momentum phase,
  so momentum comes from AppKit.
- **Text input.** The content view implements `NSTextInputClient` over the
  platform-neutral editor, with the same semantic mapping as the text-input-v3
  adapter:
  - marked text is preedit and `insertText` is commit;
  - `firstRect(forCharacterRange:)` positions the candidate window;
  - `doCommand(by:)` routes editing commands.

  Focused secure fields enable secure event input.
- **Pasteboard.** `NSPasteboard` backs the `Pasteboard` service. Dragging
  source and destination adapters carry drag and drop.
- **Accessibility.** An `NSAccessibilityElement` projection consumes
  `AccessibilityTreeSnapshot` and `AccessibilityTreeUpdate` and posts
  notifications for changes. Actions return through the owning `UIContext` on
  the main actor. Secure content is redacted before projection.
- **Menus.** `NucleusApp` gains a command vocabulary for scenes (command menus
  and command groups). The host builds the main `NSMenu` from it, including the
  standard application and Edit menus.
- **Cursor and appearance.** NucleusUI cursor shapes map to `NSCursor`. The
  effective appearance and accent color feed the color scheme.

The `Nucleus` product's macOS closure includes `NucleusMacHost`. On macOS the
umbrella resolves the AppKit host as the default for `App.main()`. `NucleusApp`
depends on no platform host. A `NucleusMacSample` executable target exercises
every service.

Gate: the event, text-input, pasteboard, accessibility, and menu translators
pass behavior tests on the `macos-arm64` lane. These tests use AppKit value
inputs and no window-server session.

The user then runs `NucleusMacSample` to qualify window presentation, live
resize, VoiceOver, IME candidate placement, and trackpad scrolling.

## Phase 5 — Run React Native on macOS

Host actions build the following for macOS arm64 into
`~/.cache/nucleus/nucleus-native-sdk/macos-arm64/rn`:

- Hermes;
- ReactCommon and the React C++ platform;
- folly, glog, fmt, and double-conversion;
- yoga, worklets, and Reanimated.

The host Bun workspace produces the JavaScript bundle and Hermes bytecode.

The React Native Swift and C++ settings select `SK_METAL` on macOS.
`NucleusReactRuntime` mounts into `NucleusMacHost` through the same
`PlatformAppHost` path as native NucleusUI scenes.

Gate: the React Native runtime tests pass on the `macos-arm64` lane. The user
runs the React Native reference application on macOS.

## Phase 6 — Assemble application bundles and distribute the SDK

A Collider macOS assembly action produces an `.app` bundle. It writes:

- the executable under `Contents/MacOS`;
- a generated `Info.plist`;
- Hermes bytecode, fonts, and assets under `Contents/Resources`;
- an ad-hoc signature for local runs.

Developer ID signing, the hardened runtime, and notarization belong to the
release signing authority and never to the interactive account. Locally dirty
or non-`main` bundles never qualify for delivery.

External consumers reach the native libraries through `.binaryTarget`
XCFrameworks. The macOS closure of the external products (`Nucleus`,
`NucleusReactRuntime`, and `NucleusFoundation`) carries no `unsafeFlags`,
because SwiftPM rejects them in version-pinned dependencies.

Gate:

- An assembled sample bundle passes structural validation and ad-hoc signature
  verification.
- An external fixture package that depends on `Nucleus` the way a third-party
  application does builds a macOS application on the `macos-arm64` lane.
