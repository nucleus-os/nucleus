# Graphics backend architecture plan

Status: active. Phase 1 passed with [rendering and presentation](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
Phase 2 passed the [Windows application checks](d3d12-backend-plan.md#phase-4--qualify-the-application)
on Vulkan and Direct3D 12 through Dawn. Phase 3 is active. The first
Windows SDK requires both paths.

## Invariant

A product declares the graphics paths it ships. Runtime assembly chooses
one eligible path before the first frame. A path needs a device backend,
a drawing implementation and presentation support for the host. A device
that can draw offscreen alone cannot satisfy a windowed application.
Keep the application, scene, input and accessibility model independent
of that choice. Keep one Swift entry point and `import Nucleus`.

This plan selects the packaged path. The [rendering plan](rendering-plan.md)
owns shared frame execution and the division between paint and native
composition inside that path. Keep the backend choice fixed throughout
the lifetime of a device generation.

## Phase 1 — Separate build inputs and rendering ownership

Complete. Linux Vulkan, Android Vulkan and macOS Metal kept distinct
[reusable inputs](../collider/collider-build-qualification.md#native-frame-planning).
The device-free walk runs on both desktop test roles and in Chromium.
The [native controls](../architecture/system-architecture-qualification.md#portable-frame-and-native-execution)
passed on the existing frame loop.

Apply the [Skia build rules](../collider/collider-architecture.md#skia-build-configurations)
to Linux Vulkan, Android Vulkan and macOS Metal. Preserve the existing
outputs and prove the [reuse cases](../collider/collider-build-qualification.md#graphics-configuration-changes).
Keep the host responsible for native windows and events, the integration
responsible for surface generations and the backend responsible for
device capabilities, submission, completion and retirement. Test scene
preparation without graphics imports, including in Chromium.

Gate on the existing native combinations and unchanged application
semantics. Use concrete assembly for one backend. System Phases 5 and 6
carry these boundaries through lifecycle and bindings. Neither they nor
[Web Phase 4](../platforms/web/nucleus-web-platform-plan.md#phase-4--select-and-qualify-webgpu-drawing)
wait for a second Windows renderer.

The [browser qualification](../platforms/web/browser-graphite-qualification.md) exercised
Graphite on both the current canvas texture and a texture sampled by a
separate WebGPU pass. Both paths reused Swift PaintRasterizer and
the C++ drawing bridge. Preserve that choice per ordered group. Require
an owned texture for output sampled or retained beyond the canvas turn.
Keep the browser device and queue under one owner. Share paint and retirement
contracts with native paths while resolving Emdawn separately from
Windows Dawn and its native dependencies.
The [browser recovery check](../platforms/web/browser-graphite-qualification.md#returning-application-and-loss)
keeps the scene alive when the drawing device changes. Bind caches and
completion callbacks to the device generation. Preserve the scene and its
resource descriptions across reconstruction. Compare browser output with the independent Linux raster reference.

## Phase 2 — Qualify two complete paths on one host

After [Windows Phase 4](../platforms/windows/windows-vulkan-app-host-plan.md#phase-4--complete-the-win32-platform-host),
qualify the Vulkan path and complete the [D3D12 plan](d3d12-backend-plan.md).
Run the same Swift application separately through each Win32 integration.
Require rendering, text, resize, teardown and recovery evidence for each
under Proton on the development GPU, and the GPU-free tests on the hosted
Windows runner. [Windows Phase 5](../platforms/windows/windows-vulkan-app-host-plan.md#phase-5--ship-the-windows-sdk-slice)
waits for this phase and Phase 3, so the first Windows SDK slice ships
both paths.

## Phase 3 — Select a path at launch

The Windows render owner qualifies initial swapchains before accepting
a device. `windows-launch.proton.linux-x86_64` checked a preferred Dawn
device, refusal after swapchain creation, Vulkan fallback when D3D12
was absent and terminal rejection of a required missing D3D12 path.
The same executable passed all four checks on the RTX 4090. A packaged external consumer also presents with automatic selection and
each required path under Proton. The native SwiftPM and remaining driver
isolation checks are open.

Resolve the packaged candidates once per application launch. Take the
intersection of the product's allowed set, app requirements, available
drivers and device, surface and drawing capabilities. Check every
required feature before committing a device. An explicit request narrows
the set to one candidate. Fail on unknown, unpackaged or unsuitable
requests and identify the missing capability. Automatic selection tries
ordered app preferences then remaining eligible host defaults. Report
the chosen path and rejection reasons. Do not promise a default API
before Phase 2 qualifies both paths.

Allow a product to expose a launch override through its own argument
handling. Keep argument spelling and Swift API design open until an
external consumer demonstrates the need. Allow async discovery and
cancellation. Release each rejected candidate's surfaces, workers and
device state before trying another. Publish the winner only after
initialization succeeds. Never change APIs underneath live resources.
On loss invalidate the generation, reject stale completions and recover
on the selected path or surface a terminal error. A different backend
requires relaunch.

Gate on [launch and packaging trials](native-render-qualification.md#graphics-launch-and-packaging).
The [Swift fixture under Proton](native-render-qualification.md#windows-graphite-execution-under-proton)
exercised one combined image with forced selection and missing DXC.
Repeat with the full application and real surface requirements under
Proton on the development GPU before admitting either configuration.
Keep selection out of frame encoding. No plugin registry or universal
device protocol is required. A future OpenGL path needs a viable drawing
implementation, host integration and the same gates before admission.

## Phase 4 — Ship the selected configurations

Windows Phase 5 ships both paths in the first Windows SDK slice. With it
and [native SDK delivery](../collider/collider-build-qualification.md#native-sdk-delivery), verify the
additive SDK configuration with an external application. Build Vulkan
alone, D3D12 alone and both in one application. Supply one compatible
Skia build containing both drawing paths when they share a link image.
Prove symbol ownership, package size and dependency closure. If a combined
build fails, keep the qualified single-path packages and leave this gate
open. Never link two conflicting copies of Skia into one image.

Require launch with either optional driver absent. A forced selection
must leave other drivers unloaded. Automatic selection may probe and
reject candidates. Verify cleanup, diagnostics and application semantics.
Publish only qualified combinations. A general GPU API or console port
has its own acceptance gate.
