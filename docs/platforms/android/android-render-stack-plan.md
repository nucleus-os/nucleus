# Android render stack plan

Status: active. The Android 17.2 emulator presents a deterministic scene from the render looper. Physical Android qualification is deferred.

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

## Phase 1 — Complete NitroUI content

Build Hermes, Nitro and Worklets for Android. Run the
[NitroUI platform](../../frameworks/nitro-ui/nitro-ui-platform-plan.md)'s views with
[native Swift layout](../../frameworks/ui/native-layout-plan.md) on the Android
render engine. Drive each scene's frames from Choreographer through
`WindowScene.runFrame`, with the scene's frame requests arming the vsync
callback and touch reaching the scene through `receiveInput`, as on the other
hosts (the frame order of the
[runtime architecture](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)).
Keep the Android framework wrapper limited to lifecycle and platform handles.
Use the [Android presentation migration](../../graphics/render-concurrency-and-presentation-pipeline-plan.md#3f--move-android-presentation)
with the deterministic Vulkan scene first. Attach NitroUI to the same
clock and [frame handoffs](../../architecture/nucleus-runtime-architecture.md#application-frame-handoffs).
Repeat the [Android checks](../../graphics/application-render-qualification.md#platform-adapters)
with content and again when lifecycle handling changes in Phase 2.

Gate: the signed smoke APK renders a deterministic NitroUI scene with text and
images through the shared Vulkan renderer. Record the Graphite baseline for
the later comparison.

## Phase 2 — Close lifecycle and input

Prove background/foreground, surface loss and recreation, rotation, density change, IME, touch, keys, and host teardown. Cancel callbacks before destroying runtime or swapchain state.

Gate: repeated lifecycle transitions produce no duplicate frame source,
stale surface access, lost input or leaked GPU object. Recreate the surface
while work is queued, submitted and awaiting retirement. Reject old targets
and accept old completion records only for their original retirement.
Repeat the [Vulkan retirement checks](../../graphics/swift-vulkan-qualification.md#ownership-and-retirement)
on device with the Android surface dispatch and the native window held
through its last surface use.

## Phase 3 — Qualify devices

Run reference-frame, pacing, resize, device-loss, and memory-pressure checks on the supported arm64 device matrix. Record CPU/GPU frame timing and confirm the normal frame path contains no CPU framebuffer copy.

Gate: 60 Hz UI stays within budget, idle surfaces stop waking, and validation layers report no lifetime or synchronization errors.
