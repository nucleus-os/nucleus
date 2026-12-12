# Nucleus GPU platform plan

Status: active. Phase 1 lands in system architecture Phase 9 with the [source split](../engine/nucleus-engine-product-boundary-plan.md#phase-3--split-the-engine-from-the-platform).
Phase 2 supplies the backend for engine core Phase 6 after its frame-loop
work. Preserve the [system architecture review](../architecture/nucleus-system-architecture-plan.md)
and the existing engineering order.

## Invariant

Any application can create a device, supply its own shader library and
present its results through the public SDK. The general GPU layer owns
devices, queues, synchronization, memory accounting, profiling, external
images and shader tooling. Keep application passes, shader schemas and
content outside the platform.

## Phase 1 — Establish the general GPU surface

Migrate math, GPU interfaces, Metal and profiling as part of the source
split. Keep native queue capabilities explicit. Make library selection
the caller's responsibility. Test a standalone consumer with its own
small shader library and no checkout access. Exercise missing libraries,
resource retirement, device failure and image exchange with the UI.

Gate on a staged SDK consumer, Cutaway on macOS and the dependency
and interface checks in the product boundary plan. Repeat against the
published SDK in frameworks Phase 7.

## Phase 2 — Supply Vulkan and Slang

Implement a second GPUDevice backend on Vulkan 1.4. Require dynamic
rendering, synchronization2, timeline semaphores, buffer device address
and descriptor indexing. Report missing capabilities at device creation.
Present application frames through the DMA-BUF external-image path of
`ExternalImageView`. Verify producer completion, consumer release, resize
and cancellation without a CPU readback.

Pin the official Slang compiler binaries in host acquisition. Publish the
tool as an SDK binary artifact. A consumer build plugin compiles shader
inputs to SPIR-V or to MSL with the `metallib_4_0` capability, invokes the
host Metal toolchain for metallibs and generates Swift binding layouts
from reflection. Support native Metal sources that require Metal-specific
features. Include compiler identity, target, flags and transitive shader
inputs in build keys. Test layout, precision and binding behavior with
independent public fixtures.

Gate on headless GPU parity tests, Cutaway on the Linux Wayland host and
a clean external build on both desktop roles. Verify changes to included
shader sources invalidate dependent products. Keep application visual
and performance acceptance in each consumer's own suite.
