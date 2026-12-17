# Linux scanout buffer safety

Status: active. Phases 1–4 are implemented. Phase 5 is open. The [execution order](../../README.md#compositor-responsiveness-and-display-correctness)
places this correction on the current presentation owners.

## Invariant

The display must read only pixels belonging to the authorized frame.
A Linux window must remain correct if the compositor promotes its first
buffer, retains it through a resize, or resumes composition at any time.
The compositor must uphold the same guarantee for independently built
clients. A successful import, atomic test or page flip alone proves
neither storage suitability nor pixel correctness.

### Decision and limits of the evidence

Use GBM to allocate display-facing window buffers with rendering and
scanout usage. Import each allocation into Vulkan once. Graphite draws
directly into the imported image. Keep the existing asynchronous
[presentation contract](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
No CPU readback, extra full-frame blit or synchronous per-frame wait.

On an RTX 4090 with NVIDIA 620.73.04 at 3840 × 2160 and 120 Hz,
direct scanout of Vulkan exports showed unrelated pixels. Composition
was clean. Waiting for completion before every commit did not prevent
the fault. Two initialized images alternating without further writes
still flickered. GBM scanout allocations imported into Vulkan were stable
under the same chart and moving workloads. XR24, stride 15,360 and
modifier `0x300000000606014` matched. A separate green cast remained on
one output conversion path. These are diagnostic observations. Production
acceptance requires the [independent controls](../../desktop/compositor/compositor-hardware-qualification.md#scanout-allocation-and-color).

NVIDIA's [scanout allocator](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia-modeset/kapi/src/nvkms-kapi.c#L821-L838)
requests contiguous video memory. Its [surface validation](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia-modeset/src/nvkms-surface.c#L369-L428)
checks size and address space. An [independent report](https://forums.developer.nvidia.com/t/295314/27)
measured scattered memory on affected surfaces. Physical placement here
remains unmeasured. Track the driver issue with a synthetic reproducer.
Revisit restrictions when the driver provides verifiable validation or
the affected path passes independent hardware qualification.

### Ownership

| Owner | Responsibility |
| --- | --- |
| Linux system adapter | Open the selected render node, own GBM devices and buffer objects, expose exact plane layouts and descriptor ownership. |
| RendererVulkan | Import and bind memory, wrap the image for Graphite, release foreign ownership and retire submitted resources by completion serial. |
| WindowClientRender | Negotiate a bounded pool for each surface, attach buffers, transfer fences and apply feedback. The shell and standalone apps share this path. |
| LinuxHost and Wayland window layer | Describe actual opaque content in surface coordinates and apply changes with the corresponding commit. |
| CompositorRendererLinux | Own KMS eligibility, GEM and framebuffer references, plane color programming, fallback and final reader release. |

Keep Vulkan allocation for private render targets, sampled producer
images, intermediate textures and CPU-independent effects. Trace every
use of `ExportedDmaBufImage` and `VulkanDmaBuf` by its ultimate consumer.
Retain distinct cross-device copy, capture, cursor and virtual output
requirements. A producer image becomes subject to the same safety gate
if a future plane path can display it directly. Leave other platforms
and public graphics interfaces unchanged.

## Phase 1 — Contain unsafe promotion

The display driver gate excludes unverified imports from feedback, KMS
import and submission. Renderer tests and the physical third-party
terminal passed at scales 1 and 1.75 on NVIDIA with continued composition.

Map each path from storage creation to KMS, including client imports
that bypass the SDK. In the [plane decision](../../desktop/compositor/direct-scanout.md),
separate format support from evidence that the allocation can be scanned
out on this display device. Check which driver guarantees the kernel
actually exposes for imported buffers. A client assertion, process name,
opacity hint, DMA-BUF exporter string or modifier alone cannot grant trust.

On affected drivers, compose into known scanout storage when suitability
cannot be established. Apply that rule before a real commit and before
offering a scanout preference. Preserve eligible paths on other devices.
If safe and unsafe imports are indistinguishable, keep the affected
import class composed, including SDK clients. Document the exact scope,
rejection reason and evidence required to lift it. Never disable direct
scanout globally or require desktop configuration changes. Keep the
window-host correction independent of whether a compositor can tell
the allocations apart.

**Gate.** A synthetic foreign client with unknown backing cannot reach
an unsafe plane. The same scene composes with valid acquire, feedback
and release. A proven-safe control remains eligible where supported.
Record fallback and actual plane state separately. Preserve the existing
last-reader and failure cases. No live test needs unrelated desktop data.

## Phase 2 — Allocate and import display storage

The Linux-only Gbm module and RendererVulkan target passed device-matched
Graphite drawing, readback and second import for ARGB8888 and ABGR16161616F.
The Linux product graph excludes standalone GPU and Foundation. SDK delivery
and repeated allocation measurements remain in Phase 5.

Introduce the smallest Linux-only GBM binding needed by the reusable
adapter. Use the display GPU's matching render node without acquiring
DRM master. Keep the GBM device alive through every buffer. Share neutral
allocation and layout code where licensing permits. Keep display policy,
EDID, KMS and `CompositorDrmC` in the compositor. Preserve the license
boundary. Declare the system library, direct imports, headers, link
inputs, Linux SDK prerequisites and packaging through
[Collider](../../collider/collider-architecture.md#frameworks).
Use the system `gbm` package directly. Include `libgbm-dev` in the
Ubuntu SDK development setup. Check the graph from `WindowClientRender`
and `CompositorRendererLinux` separately. Preserve the narrower `DrmC`
dependency for callers needing only libdrm.

Intersect compositor feedback, device identity, GBM allocation support
and Vulkan import support for the actual format and complete rendering
usage. Request `GBM_BO_USE_RENDERING | GBM_BO_USE_SCANOUT` with explicit
modifiers. Validate the returned format, dimensions, modifier, plane
count, offsets, strides and backing objects. Preserve shared descriptors
and reject unsupported multi-object arrangements before import.
Duplicate descriptors for consuming APIs. Track ownership on every
partial failure. Keep a live allocation and imported image together.
Match the compositor's main device and tranche target to the selected
Vulkan device. On different GPUs retain the existing composition or
explicit transfer route until a complete cross-device contract passes.
Cover 8-bit SDR and existing extended-range targets. Never silently
substitute a different color encoding to gain scanout.

**Gate.** Render a deterministic chart into the imported image, sample
it independently and compare pixels. Test wrong-device, unsupported
modifier, allocation pressure, partial export, failed bind and teardown.
Prove bounded BO, memory and descriptor counts. Check the
[SDK audit](../../architecture/system-architecture-qualification.md#baseline-review)
and [build invalidation matrix](../../collider/collider-build-qualification.md#invalidation-matrix).
The compositor, shell and affected Linux SDK consumers rebuild as needed.
Standalone GPU consumers and non-Linux backends retain their dependency
boundaries. No compositor or shell implementation enters the SDK.

## Phase 3 — Replace the Wayland presentation pool

The shared shell and window presenter now holds at most three slots across
generations. All 15 Linux host presentation cases passed, including held
buffers, fractional scaling, range changes and pixel readback. Verify both
physical synchronization paths in Phase 5.

Use the new allocation for every potentially promotable buffer from
first map. A compositor may scan out an existing windowed attachment
before new feedback arrives. A missing scanout tranche does not exclude
promotion. Prefer a compatible device-local layout that also supports
composition. Try the next valid combination on allocation failure.
Allow other storage only when the presentation contract excludes unsafe
scanout. Otherwise retain the last valid frame and report the failure
without exposing uninitialized pixels or retrying in a tight loop.

Keep one bounded pool policy. Reuse a compatible allocation across
feedback reordering, transient occlusion and changing tranche flags.
Re-evaluate actual device, extent, scale, format, color and modifier
requirements. Replace incompatible generations without draining the GPU
on the UI thread. Bound overlapping retirements under resize pressure.
Retire obsolete allocation code only after checking its other consumers.

Preserve per-buffer explicit syncobj timelines and DMA-BUF reservation
fence transfer on other compositors. Release the final Vulkan image to
foreign ownership before signaling. Discard prior contents only on a
complete redraw. Distinguish producer completion, compositor release and
presentation feedback. Keep BOs, imported images and semaphores through
their respective last uses, including discarded commits and device loss.

**Gate.** Exercise both sync paths, a held release, all slots busy,
resize, fractional scaling, changing feedback, fullscreen entry and
exit, surface destruction and reconstruction. Check first-frame safety
and repeated reuse in the shell and a standalone SDK consumer. No
steady-state import, allocation or copy per frame. Preserve independent
progress under a stalled client.

## Phase 4 — Qualify color and truthful promotion

Managed windows now derive opaque coverage from the frame and surface
multiplier. The virtual display writeback matched the color reference.
NVIDIA plane conversion stays bypassed pending physical color evidence.

Resolve the green cast under the [output color contract](../../architecture/nucleus-runtime-architecture.md#output-color).
Compare identical pixels under composition and direct scanout. Vary the
profile, declared transfer function and primary-plane transform one at a
time. Verify exactly one conversion, including return to composition.
Fix the demonstrated stage or decline that plane conversion. Keep the
storage and color decisions independently observable.

Derive opaque coverage from a guarantee about the final surface, including
its background, alpha multiplier, transparent corners and effects. Commit
the region with the matching viewport and buffer. Clear stale coverage
on resize or opacity changes. Fullscreen alone grants no opacity.
Preserve translucent windows and compositor eligibility checks.

**Gate.** A genuinely opaque standalone window can promote on a qualified
path without a test override. A translucent control preserves the pixels
behind it. Compare primary colors, neutral ramps and edges before, during
and after promotion. Check SDR, profile changes and supported HDR paths.
Record unmeasured combinations and keep unqualified conversions composed.

## Phase 5 — Verify delivery and cost

Run the [physical and virtual controls](../../desktop/compositor/compositor-hardware-qualification.md#scanout-allocation-and-color)
and the [native SDK checks](../../collider/collider-build-qualification.md#native-sdk-delivery).
Verify a clean Linux consumer with only documented system packages. Check
the SDK skill, setup instructions, package graph and independent consumer
results. Use the [display comparison rules](../../graphics/render-benchmarking.md#compare-display-paths)
for allocation and import latency, first frame, resize, CPU and GPU times,
missed deadlines, memory pressure, copies and steady-state cost. Equal
refresh-limited cadence cannot establish performance parity.
Compare allocators offscreen or under forced composition when the older
path is unsafe. Count bytes retained across overlapping generations,
including GBM storage imported as Vulkan memory only once. Separate
cold allocation from warmed reuse and validation runs from timing runs.

**Gate.** Record measured results and open hardware coverage. Require
clean pixels, correct color or safe composition, bounded retirement and
no new steady-state copy on the same-device path. Remove diagnostic
overrides. Transfer durable ownership rules to the runtime and direct
scanout documents and retain repeatable checks in hardware qualification.
Leave broader plane assignment, import caching and feedback scheduling
with [display composition](../../desktop/compositor/display-composition-plan.md).
