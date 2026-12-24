# GPU driver capability adoption plan

Status: active. Phases 1 through 4 are complete. Phase 5 begins once its
entry condition holds. Phase 6 is superseded by the
[output color contract](../architecture/nucleus-runtime-architecture.md#output-color).

## Invariant

Nucleus selects a GPU by capability and fails closed. It never branches on
vendor name or driver version. Driver identity is recorded evidence for hardware
qualification, never an input to a code path.

A driver-gated capability enters the required Vulkan contract only when every
supported device satisfies it. Anything narrower is discovered at runtime and
its absence produces one named failure rather than a silent reduced path.

What the compositor advertises to clients and what it accepts from clients come
from one source of truth. An advertised format the acceptance path validates
under different rules is a defect, not a conservative default.

The renderer declares which capabilities its operations require.
The binding resolves the legal commands for the negotiated device.
Repeat [dispatch qualification](swift-vulkan-qualification.md#dispatch-and-borrowing)
when promoting a requirement, changing its feature chain or exposing a
new platform command. Verify the enabled bits and actual entry points
before advertising the corresponding operation.

Every buffer Nucleus allocates names its layout. Its modifier list is the
intersection of what each consumer of the buffer accepts: the KMS plane that
scans it out, and Vulkan's table for the use the renderer makes of it. A
driver's implicit modifier choice is never accepted, because a driver may pick
a compressed layout that one of the consumers cannot use.

## Phase 1 — Record device and driver identity at selection

Status: complete. Device selection queries `VkPhysicalDeviceDriverProperties`
through `vkGetPhysicalDeviceProperties2` and carries the result on the
selection as `VulkanDeviceIdentity`:

- device name, vendor and device IDs;
- driver ID, name, and the driver's own version text;
- the raw driver version, the API version, and the conformance version.

Driver properties are core in Vulkan 1.2, below the 1.4 floor, so a device
that cannot report them fails the contract. Driver versions are recorded as
the driver's text and the raw value, never decoded by vendor.

`VulkanRenderGPU` logs the record once per bring-up, which covers both the DRM
renderer and the Wayland client presenter. The render server's control version
carries it, so `nucomp msg version` reports a session's device and driver.

Gate evidence:

- `VulkanDeviceIdentityTests` pass in the `RendererVulkanTests` lane.
- On the Ubuntu 26.10 NVIDIA developer machine, both `gpu-drm` suites log
  `selected NVIDIA GeForce RTX 4070 Ti [10de:2782] driver NVIDIA 620.73.04`.

## Phase 2 — Make advertised and accepted client buffer formats one contract

Status: complete. One table now drives both sides:

- **One format list.** `DrmFourcc.dmaBufFormats` is the list the renderer
  probes for sampleable modifiers. `DrmFourcc.bytesPerPixel` gives each
  format's size, including eight bytes for `ABGR16161616F`.
- **Acceptance validates against it.** `DmabufLayoutValidator` rejects a
  format outside that table. It rejects a stride below the format's own row
  size, keeping the single-plane rule explicit and named until Phase 5
  replaces it.
- **Planes must fit their buffers.** Buffer creation checks each plane's
  computed end against the size of the buffer behind its descriptor and posts
  `out_of_bounds` when the plane overruns it. A descriptor that cannot report
  a size leaves the decision to the import.
- **Advertised pairs only.** A format and modifier pair the renderer does not
  advertise is still rejected at creation.

Gate evidence: on the Ubuntu 26.10 developer machine, `DmabufLayoutValidatorTests`
covers every advertised format at its exact and one-byte-short stride, a
format outside the table, and planes that overrun their buffer. The protocol
conformance fixtures now size their stand-in buffers to the planes they
describe. Every Linux `NucleusCompositor*`, `NucleusWindowClient*`, and
`Renderer*` lane passes.

## Phase 3 — Allocate every buffer from negotiated modifiers

Status: complete. No buffer is allocated in the driver's implicit choice:

- **Two device tables.** `DmaBufImageUse` names both uses, `sampled` and
  `renderTarget`. Each use fixes the usage its imports are created with and the
  format features its modifiers must offer. `queryDmaBufFormats` builds
  `VulkanRenderGPU.sampledDmaBufFormats` and `renderTargetDmaBufFormats` from
  those rules.
  - Client imports are sampled-only; the color-attachment usage they carried
    is gone.
  - Client advertisement and acceptance use the sampled table.
- **Scanout slots.** An output reads its primary plane's `IN_FORMATS` before
  it allocates, and `selectScanoutFormat` intersects that list with the
  render-target table in the existing preference order.
  - Slots allocate through `gbm_bo_create_with_modifiers2` with
    `SCANOUT | RENDERING`.
  - An empty intersection fails the attach with `ScanoutFormatUnavailable`,
    which lists both sets.
  - The attach logs the chosen format and each slot's modifier.
- **No implicit allocation.**
  - `DRMScanoutBufferAllocation.allocate` requires a non-empty list and rejects
    a modifier GBM reports outside it.
  - The `gbm_bo_create` branch, the implicit-modifier selection, the dead
    `fallbackScanoutFormat`, and the modifier-less framebuffer initializer are
    deleted.
- **The cursor.** It allocates linear `ARGB8888` with `CURSOR | WRITE` only
  after `cursorPlaneTakesLinearARGB8888` confirms the plane's `IN_FORMATS`
  takes it, and adds its framebuffer with the linear modifier.
- **`FormatSet`** holds every format and modifier a plane lists.
- **Capture targets.** Buffer creation cannot know a buffer will be a capture
  target, so the renderer checks the render-target table when it imports the
  target, and screencopy reports `failed` for a refused one.
  - The import now consumes duplicates. It used to consume the `wl_buffer`'s
    own plane descriptors, so they were closed a second time when the client
    destroyed the buffer.
- **Client modifiers.** A buffer whose planes carry `DRM_FORMAT_MOD_INVALID`
  is refused at creation with `invalid_format`. Direct scanout adds every
  client framebuffer with its explicit modifier.

Gate evidence:

- **Unit tests.** `DrmFormatsTests` covers the plane-ordered intersection,
  the fallback to the next preferred format, the named empty-intersection
  failure, and the cursor's linear requirement. `DmabufLayoutValidatorTests`
  covers the implicit-modifier refusal.
- **Hardware.** On the RTX 4070 Ti developer machine, driver 620.73.04,
  `gpu-drm.linux-x86_64` passes. There, `DRMScanoutBufferAllocationTests`
  allocates from the render-target table, and `ExternalImageDmaBufTests`
  samples sampled-only client imports. It also refuses a capture target in an
  implicit layout and imports one in a render-target layout, leaving the
  client's descriptor open either way.
- **Lanes.** Every Linux `NucleusCompositor*`, `NucleusWindowClient*`,
  `Renderer*`, and `LinuxHost*` lane passes.
- **Remaining.** The chosen-modifier log from a session at a seat on that
  machine joins the frameworks plan's seat check.

## Phase 4 — Scanout tranches in surface feedback

Status: complete. Surface feedback now tells a client which of its buffers an
output can scan out:

- **Candidates.** A surface is a candidate when it is an output's fullscreen
  root, the same root the direct-scanout check evaluates. Each frame the
  composition root hands linux-dmabuf the candidates it computes for direct
  scanout.
- **The tranche.** A candidate's surface feedback gains a scanout tranche
  ahead of the render tranche, flagged `scanout`, with the output's KMS device
  as target. It lists the output's primary plane `IN_FORMATS` that the
  renderer also samples (`DRMScanoutPresenter.scanoutFormats`), so a
  buffer in one still composites while scanout is blocked.
- **Resending.** Feedback is resent only when a surface's tranche changes:
  the surface moves to another output, becomes or stops being a candidate, or
  the output's planes change.
- **Default feedback** keeps the single render tranche.

Gate evidence:

- **Conformance test.** On the Ubuntu 26.10 developer machine, a protocol
  conformance test drives one surface's feedback through these steps:
  - the render tranche alone;
  - a scanout tranche on one output, without the plane layouts the renderer
    does not sample;
  - no resend when nothing changed;
  - a resend on moving to an output with other layouts;
  - a resend on a plane change;
  - the tranche's removal.

  Default feedback created meanwhile carries no scanout tranche.
- **Lanes.** Every Linux `NucleusCompositor*`, `NucleusWindowClient*`,
  `Renderer*`, and `LinuxHost*` lane and `gpu-drm` pass.
- **Remaining.** A buffer allocated from the tranche and scanned out needs KMS
  master, which the render-node `gpu-drm` lane lacks. It joins the frameworks
  plan's seat check with Phase 3's modifier log.

[Direct scanout](../desktop/compositor/direct-scanout.md) owns when
preferences change, and lasting facts alone change them. Keep capability
withdrawal immediate.

## Phase 5 — Multiplanar YCbCr client buffers

Most of the import machinery exists. `importDmaBufImage` already accepts one to
three planes with either a single aliased fd or one distinct fd per plane,
tracks fd ownership by value so an aliased fd is neither double-closed nor
closed after Vulkan owns it, and already populates
`drmFormatModifierPlaneCount`. `samplerYcbcrConversion` is a required feature
and is enabled at device creation.

Nothing consumes any of it. No `VkSamplerYcbcrConversion` object is created
anywhere, and Graphite receives an empty `VulkanYcbcrConversionInfo` at both
texture-wrap sites. The reachable blockers are the fourcc-to-Vulkan format
table, the probed format list, the single-plane acceptance rule from Phase 2,
and the missing conversion object. The required feature currently buys nothing
and begins paying here.

Starts after Phase 12 of the
[rendering pipeline](rendering-pipeline-plan.md#phase-12--meet-deadlines-with-automatic-gpu-clocks).
Any Wayland video client may submit these buffers, so it waits for no named
application. Nvidia supplies multiplanar YCbCr DRM format modifiers from the
610 branch.

### Draw YCbCr buffers

Extend the fourcc table and probed format list to `NV12` and `P010`, validate
each plane's offset and stride against that plane's subsampled dimensions and
bytes per pixel, accept the plane counts the renderer already handles, create
the `VkSamplerYcbcrConversion` matching the model and range the client declares,
and give it to Graphite with that image's texture wrap. Any native
transfer binds the matching sampler. The
`wp_color_representation_v1` advertisement grows by the coefficients, ranges,
and chroma locations the conversion handles, and by the straight and
premultiplied optical alpha modes applied during sampling.

Gate: import, sample, and release a planar buffer end to end, and reject every
malformed planar layout with a named error. The `NucleusCompositor*` lanes and
`collider test gpu-drm`.

### Show YCbCr buffers on a plane

Lands after drawing, which captures, covers and every refused commit fall
back to. The RTX 4090's primary and overlay planes and virtual KMS list `NV12`
and `P010`. Apply the storage, crop and size rules of
[direct scanout](../desktop/compositor/direct-scanout.md). NVIDIA's driver
refuses scaling, so there only video at its displayed size qualifies.

Set the client's model and range through `COLOR_ENCODING` and `COLOR_RANGE`
where the driver honors them. NVIDIA's ignores both for a client that enables
plane color pipelines, as Nucleus does, so the conversion has to come from its
input color space or the pipeline. Prove it by link checksum with the display
in SDR, and compose YCbCr there until it is proven.

Gate: virtual KMS shows the same pixels direct and composed for every
advertised model and range.

## Phase 6 — Output color management

Superseded by the [output color contract](../architecture/nucleus-runtime-architecture.md#output-color), which
characterizes each output, composes in one working space, converts once per
output and governs the per-plane DRM color pipeline independently of
client adoption.

## Explicit exclusions

Do not add a vendor or driver-version branch. The recorded Nvidia driver version
is qualification evidence attached to a capture, not a runtime condition.

`VK_KHR_internally_synchronized_queues` solves a problem Nucleus does not have.
The swapchain presenter, renderer submission, and renderer device are all main
actor isolated, so there is no application-owned queue lock to remove.

`VK_EXT_shader_long_vector` has no consumer in the Graphite and SkSL
workloads. Reopen only for a measured native shader requirement that
meets the device capability contract.

`VK_NV_push_constant_bank` and descriptor-heap binding target D3D12 translation.
No Nucleus path emits either, and a vendor extension cannot enter a required
contract that every supported device must satisfy.

Vulkan device groups are out of scope. Nucleus creates one logical device on one
physical device selected against the presenting DRM node.

DMA-BUF mmap is out of scope. Neither the renderer nor the compositor maps a GPU
buffer for CPU access; capture is a Vulkan copy.

FP16 EGL framebuffer configurations are out of scope. Nucleus has no EGL.
