# Android render stack plan

Status: active. Phase 1 is building the native Swift application host.
The Android 17.2 emulator presents changing Swift scene revisions from
the render looper. Physical Android qualification and NitroUI integration
are deferred.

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

The [Swift scene](../../../platforms/android/Sources/AndroidCore/AndroidScene.swift)
publishes complete revisions independently of native window lifetime.
A touch changed the emulator's center pixel from green to blue on the
same surface. The selection survived pause and resume and reset with a
new view. This fixture uses the render model directly.

Next bring `NucleusApp`, `NucleusUI`, text services and native layout into
the Android build. Bind Swift main-actor execution to the Android main
looper and verify delivery of enqueued jobs before creating views. Drive
`WindowScene.runFrame` with the preferred Choreographer target, arm demand
from scene requests and deliver touch through `receiveInput` in the
[shared frame order](../../architecture/nucleus-runtime-architecture.md#presentation-clocks).
Keep Kotlin responsible for lifecycle, input translation and platform handles.
Use the existing [render owner](../../graphics/render-concurrency-and-presentation-pipeline-plan.md#3f--move-android-presentation).

**Gate.** The signed application renders a native Swift view hierarchy
through the shared Vulkan renderer without a JavaScript runtime.

## Phase 2 — Exercise interactive content

Build a deterministic Swift fixture with text, images, a button, a
scrollable list and a retained animation. Drive it with Collider's
headless emulator lane. Require input to change Swift state and check
the resulting pixels and revision after each transition.

**Gate.** Verify the initial scene and interaction sequence in a fresh
process and again after view replacement.

## Phase 3 — Close lifecycle and input

Prove background/foreground, surface loss and recreation, rotation, density change, IME, touch, keys, and host teardown. Cancel callbacks before destroying runtime or swapchain state.

Gate: repeated lifecycle transitions produce no duplicate frame source,
stale surface access, lost input or leaked GPU object. Recreate the surface
while work is queued, submitted and awaiting retirement. Reject old targets
and accept old completion records only for their original retirement.
Repeat the [Vulkan retirement checks](../../graphics/swift-vulkan-qualification.md#ownership-and-retirement)
on device with the Android surface dispatch and the native window held
through its last surface use.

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
