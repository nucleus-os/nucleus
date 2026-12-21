# Android render stack plan

Status: active. Phases 1 through 3 passed on the Android 17.2 emulator.
Phase 4 covers changing scenes under stalls. Physical Android qualification and
NitroUI integration are deferred.

## Invariant

Android uses the shared retained render core and Vulkan execution path.
The Android swapchain contract requires Vulkan 1.3, timeline semaphores,
sampler YCbCr conversion and swapchain maintenance. Preserve all extension,
command and queue checks. Desktop and headless rendering require 1.4.
The UI owns lifecycle, input and window attachment. The render looper
owns Choreographer and leases the native window for presentation.
The [Android integration](../../architecture/nucleus-runtime-architecture.md#platform-and-backend-independence)
supplies surface requirements and handles replacement. The Vulkan
backend owns reusable swapchain operations and synchronization.
The [native execution plan](../../graphics/native-render-execution-plan.md)
qualifies application operations in Phase 5 after this baseline.

## Landed foundation

- The Android host package Collider generates from its framework declarations cross-compiles the portable render modules and Skia Graphite for Android/arm64.
- `AndroidPresentation` uses the generated instance dispatch and
  imported Android surface structure. The Vulkan surface retains its own
  window reference until destruction. The JNI header carries no Vulkan ABI.
- `AndroidVulkanPresenter` adapts the shared `SwapchainPresenter` to the Android surface lifecycle.
- `AndroidRenderEngine` drives the retained scene through the shared renderer.
- The JNI host and Gradle packaging consume the Swift artifact; no software-framebuffer path remains.

The [device qualification](android-swift-java-qualification.md#phase-3--qualify-on-device)
first checks ABI loading and Vulkan in a disposable Android 17 guest.
The smoke application verifies input and lifecycle across clock migration. Reserve native GPU and pacing evidence for a physical device.

## Phase 1 — Host native Swift applications

The [application host](../../../platforms/android/Sources/AndroidPresentation/AndroidApplication.swift)
builds a NucleusApp scene with NucleusUI, native layout and Skia text
services. An enqueued main-actor job checks the UI thread before launching
the [reference app](../../../platforms/android/Sources/AndroidCore/AndroidScene.swift).
Touch and Choreographer targets follow the
[shared frame order](../../architecture/nucleus-runtime-architecture.md#presentation-clocks).

**Gate passed.** The signed emulator app rendered a Swift window and view
through the shared Vulkan renderer. A tap changed the center pixel from
green to blue. Selection survived pause and resume and reset on view
replacement. The guest repeated the checks after process restart.

## Phase 2 — Exercise interactive content

The Swift fixture displays a title, a coastal image, a button and three
scrollable rows. The button starts a retained opacity animation. Only
its completion callback changes the selection color.

**Gate passed.** The [emulator lane](android-swift-java-qualification.md#phase-3--qualify-on-device)
checked title contrast, image colors and the initial controls. The tap
hid the marker and changed the background. A swipe exposed the next row.
Each interaction advanced the settled revision. Selection and scroll
position survived resume. The full sequence passed again on a replacement
view and after process restart.

## Phase 3 — Close lifecycle and input

The UI looper revokes pending targets and the active editor before
detaching. The render looper keeps the native window through the last
surface use. Close completion follows render arena teardown.

**Gate passed on the emulator.** The signed [lifecycle sequence](android-swift-java-qualification.md#phase-3--qualify-on-device)
kept the same view across rotation and density changes, checked touch,
keys, composition and commit, then recreated the surface before recording,
after submission and after presentation. The [Vulkan audit](../../graphics/swift-vulkan-qualification.md#ownership-and-retirement)
covered discard and retirement. The guest observed close completion
during a final presentation hold and repeated the sequence in a new
process. Scheduler tests covered stale targets and a single frame source.
Physical driver and keyboard qualification remain in Phase 5.

## Phase 4 — Qualify changing scenes

Repeat the [application owner checks](../../graphics/application-render-qualification.md#platform-adapters)
with the native Swift fixture. Stall UI delivery, recording and GPU
retirement independently while input changes the scene.

**Gate.** Retained animation advances during a UI stall. Recovery shows
the newest eligible revision and every admitted use retires once.

## Phase 5 — Qualify devices

Run reference-frame, pacing, resize, device-loss, and memory-pressure checks on the supported arm64 device matrix. Record CPU/GPU frame timing and confirm the normal frame path contains no CPU framebuffer copy.

Gate: 60 Hz UI stays within budget, idle surfaces stop waking, and validation layers report no lifetime or synchronization errors.

## Deferred NitroUI integration

When the [NitroUI platform](../../frameworks/nitro-ui/nitro-ui-platform-plan.md)
and its Hermes, Nitro and Worklets dependencies are available on Android,
run its views as another consumer of the native host. Repeat interactive,
lifecycle and concurrency checks on that route. Native Swift qualification
has no dependency on this integration.
