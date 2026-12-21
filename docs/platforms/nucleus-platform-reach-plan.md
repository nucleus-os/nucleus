# Nucleus platform reach plan

Status: active. Start after the [Windows host](windows/windows-vulkan-app-host-plan.md)
and downstream editor export qualification. The [execution order](../README.md#engine)
places mobile work after downstream gameplay and authoring qualification.
These targets remain planned until their respective gates pass.

This sequence covers native expansion. The [Web platform](web/nucleus-web-platform-plan.md)
passed its standalone Foundation checks in system Phase 3. Browser delivery
follows the [Web sequence](../README.md#web-applications) independently
of Windows, mobile, engine and editor work. Check new portable host
requirements against both returning and process-owning event loops.

## Invariant

The platform supplies reusable hosts, SDK slices, toolchains, graphics,
audio and input. Downstream consumers own content, renderer tiers, export
and product validation. Keep restricted platform material outside this tree.

The [console feasibility gates](console-platform-feasibility.md) run
independently when authorized inputs exist. Keep D3D12 reusable outside
GDK and require target-specific validation before declaring console reach.
Neither mixed graphics packaging nor console access gates mobile work.

## Phase 1 — Complete Windows host capabilities

After the Windows x86_64 host, add WASAPI audio playback and capture,
GameInput controllers in the [standard layout](../engine/nucleus-game-input-plan.md),
pointer confinement and raw relative motion. Verify shared texture and fence
exchange across processes using Win32 handles. Exercise loss and teardown.

Gate on an independent application using the published Windows SDK,
including audio, input and synchronized GPU presentation.

## Phase 2 — Provide iOS and iPadOS hosts

Use the [application host boundary](../frameworks/application-framework-architecture.md). Give
each window a UIWindowScene. Support touch, Apple Pencil, UITextInput,
safe areas, keyboard avoidance, accessibility, memory pressure and
suspension of rendering in the background. Provide device and simulator
arm64 XCFramework slices, GameController and native audio session integration.
Connect each scene's drawable lifetime and timing to the [shared Metal backend](../architecture/nucleus-runtime-architecture.md#platform-and-backend-independence).
Keep AppKit and macOS window integration out of both mobile builds.
Verify NitroUI with ahead-of-time code.

Gate on the reference application on iPhone 12 and iPad, including
background recovery and a signed archive accepted for distribution.

## Phase 3 — Qualify Android integration

This phase covers downstream engine integration. The
[standalone Android SDK](../distribution/android-sdk-and-samples-plan.md)
and its native Swift samples proceed independently of that work.
Use the [Android render baseline](android/android-render-stack-plan.md#phase-5--qualify-devices)
and [Swift and Java qualification](android/android-swift-java-qualification.md) to
exercise Vulkan, native audio, touch and GameActivity controllers in an
independent application. Verify suspend, surface replacement and resume.

Gate on physical arm64 hardware with the supported SDK and host lifecycle.

## Phase 4 — Extend desktop roles to arm64

Add native Windows and Linux arm64 build and test roles. Preserve the
x86_64 Vulkan requirements. Update host exclusions in Collider, the SDK,
the Windows plan and runtime architecture when each role qualifies.

Gate on native builds and independent application execution on physical
hardware for both roles. Leave consumer-specific qualification downstream.
