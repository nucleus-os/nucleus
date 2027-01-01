# Android render stack plan

Status: deferred. Phases 1 through 4 passed on the Android 17.2 emulator.
Phase 5 passed on the Android 17 Pixel 7 Pro. NitroUI integration remains
deferred until its dependencies are available.

## Invariant

Android uses the shared retained render core and Vulkan execution path.
The Android swapchain contract requires Vulkan 1.3, timeline semaphores,
sampler YCbCr conversion and swapchain maintenance. Preserve all extension,
command and queue checks. Desktop and headless rendering share the minimum.
The UI owns lifecycle, input and window attachment. The render looper
owns Choreographer and leases the native window for presentation.
The [Android integration](../../architecture/bitmeadow-runtime-architecture.md#platform-and-backend-independence)
supplies surface requirements and handles replacement. The Vulkan
backend owns reusable swapchain operations and synchronization.
The [shared renderer matrix](../../graphics/application-render-qualification.md#shared-renderer-matrix)
qualifies this host's repair, lifetime and recovery after this baseline.

The [Android SDK and samples plan](../../distribution/android-sdk-and-samples-plan.md)
owns consumer registration, standalone builds and the move of Cape Solis
out of the host. It starts from the physical baseline independently of
the deferred NitroUI work.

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
builds a BitmeadowApp scene with BitmeadowUI, native layout and Skia text
services. An enqueued main-actor job checks the UI thread before launching
the [selected application](../../../platforms/android/Sources/AndroidCore/AndroidScene.swift).
Touch and Choreographer targets follow the
[shared frame order](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks).

**Gate passed.** The signed emulator app rendered a Swift window and view
through the shared Vulkan renderer. A tap changed the selected scene.
Selection survived pause and resume and reset on view replacement. The guest repeated the checks after process restart.

## Phase 2 — Exercise interactive content

[Cape Solis](../../../platforms/android/Sources/CapeSolis/CapeGuide.swift)
pairs a coastal illustration with a decoded thumbnail, a note editor
and scrollable waypoints. A retained opacity animation blends sunset
into moonlight. Its completion updates the sky switch.

**Gate passed.** The [emulator lane](android-swift-java-qualification.md#phase-3--qualify-on-device)
checked title contrast, image colors and the initial controls. The tap
changed the sky and switch. A swipe exposed later waypoints.
Each interaction advanced the settled revision. Selection and scroll
position survived resume. The full sequence passed again on a replacement
view and after process restart.

On an Android 17 Pixel 7 Pro, scrcpy showed the full-window landscape,
status indicators, route and itinerary. The density-scaled tap changed
the sunset to moonlight and the switch to Sunset on both launches.
The [device lane](android-swift-java-qualification.md#phase-3--qualify-on-device)
keeps mirrored frame verification opt-in.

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

The render looper samples the published animation at the preferred target.
Cape Solis moves its sailboat, reflections and lighthouse beam on separate
retained layers. The UI owns the animation endpoints and completions.

**Gate passed on the emulator.** The [owner checks](android-swift-java-qualification.md#changing-scenes-under-pressure)
observed moonlight on the held revision before the UI completed the
transition. The note accepted seven edits with recording suspended and
again with both submission slots occupied. Recovery submitted the newest
revision. Pause revoked each hold across separate launches, and the
swapchain audit drained through replacement and teardown.

The Android 17 Pixel 7 Pro smoke check exposed a free submission slot
before a SurfaceView image was available. A nonblocking Vulkan timeout
now retains the publication for the next tick. Both launches passed with
scrcpy capture, including a run with repeated dequeue timeouts and no
extra renderer failure. This checks recovery only.

## Phase 5 — Qualify devices

The physical baseline covers the Pixel 7 Pro. Repeat reference-frame,
pacing, resize, injected device recovery and background memory-trim checks
on each additional arm64 device before extending the qualification.

Keep the system's refresh policy. Compare continuous animation against
the [observed display cadence](android-swift-java-qualification.md#physical-presentation).
Use the SurfaceView's presentation fences as evidence of delivery.
An idle surface must stop requesting frames. Require validation layers
to report no lifetime or synchronization errors in a separate run.

The Android 17 Pixel 7 Pro passed at its selected 120 Hz. Two launches
covered 1,170 display intervals without a missed refresh. Each recovered
from the injected failure after GPU submission. Background trim, resume,
landscape resize and idle checks passed. The normal host presents Vulkan
swapchain images directly. No CPU framebuffer copy occurs in that path.
The [measurement record](android-swift-java-qualification.md#physical-presentation)
distinguishes fence readiness from Vulkan timestamp duration. Separate
synchronization validation retired 12 devices without errors. The phone
requires inherited alpha and presents when ready because it cannot
calibrate the swapchain's local clock against the monotonic clock.

## Deferred NitroUI integration

When the [NitroUI platform](../../frameworks/nitro-ui/nitro-ui-platform-plan.md)
and its Hermes, Nitro and Worklets dependencies are available on Android,
run its views as another consumer of the native host. Repeat interactive,
lifecycle and concurrency checks on that route. Native Swift qualification
has no dependency on this integration.
