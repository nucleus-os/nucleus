# Bitmeadow platform reach plan

Status: deferred. Start after the [Windows host](windows/windows-vulkan-app-host-plan.md)
and downstream editor export qualification. The [execution order](../README.md#deferred-infrastructure-plans)
applies to the extensions below. The [iOS and iPadOS application host](ios/ios-app-host-plan.md)
has its own active sequence from native Swift through physical qualification.

This sequence covers native expansion. The [Web platform](web/bitmeadow-web-platform-plan.md)
passed its standalone Foundation checks in system Phase 3. Browser delivery
follows the [Web sequence](../README.md#web-applications) independently
of Windows, mobile, engine and editor work. Check new portable host
requirements against both returning and process-owning event loops.

## Invariant

The platform supplies reusable hosts, SDK slices, toolchains, graphics,
audio and input. Downstream consumers own content, renderer tiers, export
and product validation. Game consoles are outside this plan.

## Phase 1 — Complete Windows host capabilities

After the Windows x86_64 host, add WASAPI audio playback and capture,
GameInput controllers in the [standard layout](../engine/bitmeadow-game-input-plan.md),
pointer confinement and raw relative motion. Verify shared texture and fence
exchange across processes using Win32 handles. Exercise loss and teardown.

Gate on an independent application using the published Windows SDK,
including audio, input and synchronized GPU presentation.

## Phase 2 — Qualify Android integration

This phase covers downstream engine integration. The
[standalone Android SDK](../distribution/android-sdk-and-samples-plan.md)
and its native Swift samples proceed independently of that work.
Use the [Android render baseline](android/android-render-stack-plan.md#phase-5--qualify-devices)
and [Swift and Java qualification](android/android-swift-java-qualification.md) to
exercise Vulkan, native audio, touch and GameActivity controllers in an
independent application. Verify suspend, surface replacement and resume.

Gate on physical arm64 hardware with the supported SDK and host lifecycle.

## Phase 3 — Extend desktop roles to arm64

Add native Windows and Linux arm64 build and test roles. Preserve the
x86_64 Vulkan requirements. Update host exclusions in Collider, the SDK,
the Windows plan and runtime architecture when each role qualifies.

Gate on native builds and independent application execution on physical
hardware for both roles. Leave consumer-specific qualification downstream.
