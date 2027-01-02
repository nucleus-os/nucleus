# Bitmeadow GPU platform plan

Status: active. Phase 1 is complete within system architecture Phase 9.
Phase 2 is active. Direct Vulkan drawing and Linux Slang packaging came
forward for an interactive consumer. The compositor has its own
[native encoder](rendering-architecture.md#painting-and-composition),
so no renderer work waits on this plan's drawing.

## Invariant

On a supported GPU target an application can create a device, supply
its own shader library and present its results through the public SDK.
The general GPU layer owns
devices, queues, synchronization, memory accounting, profiling, external
images and shader tooling. Keep application passes, shader schemas and
content outside the platform.

### Application graphics selection

Treat the [application drawing path](../architecture/bitmeadow-runtime-architecture.md#platform-and-backend-independence)
and a general GPU device as distinct. The browser's renderer
does not by itself publish a WebGPU device API. Require an explicit
consumer, device and adapter identity, synchronization and lifetime
evidence before sharing resources. Preserve backend-specific features
and reject unmet mandatory requirements at launch.
Keep Phase 2 scoped to Vulkan and Slang.

### WebGPU capability review

The [Web drawing trials](../platforms/web/web-platform-qualification.md#rendering-decision)
exercise a backend independent of the public programming model. Evaluate
a native provider without DOM or Wasm and browser WebGPU without native
bindings. Use the same binding-layout and failure fixtures. Admit only
capabilities with a demonstrated consumer. Keep explicit queues, external
memory, synchronization and native shader tooling available on native
devices.

[GPUView](gpu-view-plan.md#phase-6--draw-in-the-browser) is the first
consumer of a public `WebGPUDevice`. It covers what the view needs: render
passes, buffers the CPU writes and sampled targets, on the page's device.
Compute, readback, optional features and a device apart from the page still
need a consumer.

## Phase 1 — Establish the general GPU surface

Complete. BitmeadowGPU re-exports GPUMath, GPUCore, GPUProfile and,
on macOS, GPUMetal. The caller provides a library or source. Profiling
uses `GPU_PROFILE` and `GPU_PIPELINE_STATS`. The native device owns its
queue and holds resources until completion. Metal allocation generations
distinguish identical slot numbers across devices.

The [native consumer and viewport](../architecture/system-architecture-qualification.md#gpu-product-and-viewport)
passed the staged SDK checks. Independent shader tests and the external GPU sample
passed against the same export. The [published GPU consumer and the external GPU sample](../collider/collider-build-qualification.md#first-binary-release)
passed against SDK 0.8.0.

## Renderer shader build

Keep the native compiler path independent of browser pipeline creation.
For a shared shader, validate WGSL output, resource layouts, precision
and pixel or compute results against native references before admitting
a translation route. Require a useful diagnostic for unsupported features.
Do not assume that native binaries or a Slang source can be consumed by a
browser. Track generated modules and reflection as separate inputs.

With the first Vulkan draw fixture, supply only its required
host build tools and device bindings. Use the existing renderer device
and queue. Keep the desktop independent of a public Vulkan `GPUDevice`,
an SDK plugin and any private product. The renderer owns its shader
sources, binding schemas, pipeline inventory and qualification fixtures.

Pin Slang in host acquisition. Compile to SPIR-V for Vulkan and generate
MSL for Metal where needed. Use the host Metal toolchain for metallibs.
Generate Swift binding layouts from reflection. Validate alignment,
precision, entry points and device capabilities before encoding. Exercise
both successful use and a mismatched binding. Ship only the required
target resources with their owner.

Declare compiler and toolchain identity, target features, flags, entry
points, schema and transitive includes in Collider. Verify a shared
include rebuilds its dependents, a body edit preserves unchanged binding
interfaces and an unrelated host or shader remains reusable. Re-run the
affected GPU and host checks. Keep compilers out of the runtime closure.
Retain tooling only with a concrete consumer.

## Phase 2 — Supply Vulkan and Slang

The [runtime architecture](../architecture/bitmeadow-runtime-architecture.md#frame-opportunities)
owns presentation cadence, and the
[rendering architecture](rendering-architecture.md#painting-and-composition)
owns how a window composes GPU views. Keep queue capacity,
completion fences and resource retirement with the device and its consumer.

The first Linux implementation shares `RenderDevice`, the direct drawing
requirements of `GPUDevice`, with Metal. The Vulkan device supports an
single-sample BGRA8 sRGB presentation pass, optional D32 depth, coherent
buffers, a shared descriptor set for both stages and SYNC_FD export.
Earlier passes may store private RGBA16F and D32 images. The backend
transitions sampled attachments to shader read after rendering. Fragment
shaders load texels from explicit set-zero bindings disjoint from buffers.
Color and alpha blend equations apply independently on both color formats.
Only the final color target transfers to foreign ownership.
The caller chooses the DRM device and passes the receiver's modifiers.
The device intersects them with export support and tracks resource
retirement by submission timeline. The platform uses the same image
allocation and capability query in the renderer and GPU backend.
The SDK distributes the pinned Linux Slang compiler in its own SwiftPM
artifact bundle. An external application compiled a shader with a
shared header, and overlapping bindings were rejected.

Both desktop SDK release checks and staged consumers passed. A Linux
Wayland application on an RTX 4090 presented, resized and exited with
Vulkan validation enabled on a compositor without the syncobj protocol.
The DRM tests also checked release order and animated buffer reuse on
a compositor advertising explicit synchronization.

Complete the remaining `GPUDevice` operations, device-loss handling,
format and layout validation and readback-based parity on independent
fixtures. The first Linux plugin does not yet generate Swift layouts
or compile Metal targets.

This toolkit serves an application that owns a render pass in Swift. An
application written in TypeScript writes WGSL through
[WebGPU](../frameworks/nitro-ui/nitro-ui-sdk-plan.md#phase-4--webgpu) and
SkSL through the [Skia canvas](../frameworks/nitro-ui/nitro-ui-sdk-plan.md#phase-5--draw-in-two-dimensions-with-skia),
both compiled when it creates the shader, and needs no compiler from the
SDK. Package the Slang compiler for macOS when a Swift application there
needs one source for both hosts. On 1 January 2027 the pinned compiler's
macOS build turned two of a Linux consumer's Slang files into one Metal
library on an M2 Ultra outside SwiftPM's plugin sandbox. Whether it can
run the host's Metal toolchain inside that sandbox is unchecked.

Use the same Swift Vulkan binding as the renderer. Declare the general
device's capability set independently. Extend registry coverage for new
commands at first use and repeat [binding qualification](swift-vulkan-qualification.md).
Exercise the device with an independent shader workload and no renderer
dependency. Keep renderer imports, presentation policy and Graphite
outside the device implementation.

Implement a second GPUDevice backend on Vulkan 1.3. Require dynamic
rendering, synchronization2, timeline semaphores, buffer device address
and descriptor indexing. Report missing capabilities at device creation.
Present application frames through the DMA-BUF external-image path of
`ExternalImageView`. Verify producer completion, consumer release, resize
and cancellation without a CPU readback.

Publish the pinned Slang compiler as an SDK binary artifact. Expose the
[same shader build](#renderer-shader-build) through a consumer build
plugin with SPIR-V and MSL targets and the `metallib_4_0` capability.
Support native Metal sources that require Metal-specific features. Test
layout, precision and binding behavior with independent public fixtures.
Share low-level mechanisms with native rendering only where ownership,
capability and synchronization requirements agree. Keep the general GPU
dependency closure free of Skia, UI composition and renderer shaders.

Gate on headless GPU parity tests, the external GPU sample on the Linux Wayland host and
a clean external build on both desktop roles. Verify changes to included
shader sources invalidate dependent products. Keep application visual
and performance acceptance in each consumer's own suite.
