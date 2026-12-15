# Nucleus GPU platform plan

Status: active. Phase 1 is in qualification in system architecture Phase 9 with the [source split](../engine/nucleus-engine-product-boundary-plan.md#phase-3--split-the-engine-from-the-platform).
The internal shader build first serves the [draw fixture](swift-vulkan-qualification.md#command-cost)
immediately before [native render execution Phase 3](native-render-execution-plan.md#phase-3--isolate-the-native-compositor-opportunity).
GPU Phase 2 supplies the public backend and shader tool distribution
for engine core Phase 6 after its frame-loop work.

## Invariant

On a supported GPU target an application can create a device, supply
its own shader library and present its results through the public SDK.
The general GPU layer owns
devices, queues, synchronization, memory accounting, profiling, external
images and shader tooling. Keep application passes, shader schemas and
content outside the platform.

### Application graphics selection

Treat the [application drawing path](graphics-backend-architecture-plan.md)
and a general GPU device as distinct choices. A renderer using Dawn
does not publish a WebGPU or D3D12 device API. Require an explicit
consumer, device and adapter identity, synchronization and lifetime
evidence before sharing resources. Preserve backend-specific features
and reject unmet mandatory requirements during launch selection.
Keep Phase 2 scoped to Vulkan and Slang.

### WebGPU capability review

The [Web drawing trials](../platforms/web/web-platform-qualification.md#rendering-decision)
exercise a backend independent of the public programming model. Evaluate
a native provider without DOM or Wasm and browser WebGPU without native
bindings. Use the same binding-layout and failure fixtures. Admit only
capabilities with a demonstrated consumer. Keep explicit queues, external
memory, synchronization and native shader tooling available on native
devices. A future public WebGPU implementation needs its own standalone
consumer, feature negotiation, loss, retirement and support matrix.

## Phase 1 — Establish the general GPU surface

The [native consumer and viewport](../architecture/system-architecture-qualification.md#gpu-product-and-viewport)
exercise math, GPU interfaces, Metal and profiling independently of engine shaders. Keep native queue capabilities explicit. Make library selection
the caller's responsibility. Apply the [system independence checks](../architecture/nucleus-system-architecture-plan.md#phase-9--separate-the-public-gpu-platform-from-the-engine)
to Metal before adding a second public backend. A standalone consumer
supplies its own small shader library and exercises missing libraries,
resource retirement and device failure without checkout access. A separate
consumer exchanges images with the UI and observes final release.

Gate on a staged SDK consumer, Cutaway on macOS and the dependency
and interface checks in the product boundary plan. Repeat against the
published SDK in frameworks Phase 7.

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

Use the same Swift Vulkan binding as the renderer. Declare the general
device's capability set independently. Extend registry coverage for new
commands at first use and repeat [binding qualification](swift-vulkan-qualification.md).
Exercise the device with an independent shader workload and no renderer
dependency. Keep renderer imports, presentation policy and Graphite
outside the device implementation.

Implement a second GPUDevice backend on Vulkan 1.4. Require dynamic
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

Gate on headless GPU parity tests, Cutaway on the Linux Wayland host and
a clean external build on both desktop roles. Verify changes to included
shader sources invalidate dependent products. Keep application visual
and performance acceptance in each consumer's own suite.
