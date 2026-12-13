# Direct scanout — how it works

An eligible fullscreen client supplies the primary plane's framebuffer.
The compositor skips drawing and GPU submission for presentation. It still
imports client storage. A hardware cursor can move independently. The
normal frame callback follows presentation. Today this path takes one
explicitly synchronized RGB surface on the display's own GPU. The
[display composition plan](display-composition-plan.md) covers import reuse,
additional planes and separate devices.

A [frame copy](../screen-recording-plan.md#phase-1--frame-copies-that-cost-the-compositor-no-main-thread-work)
keeps direct scanout active and uses a separate GPU submission. This
creates two independent readers of one client attachment.

## Buffer safety

1. **Client reuse requires every reader to finish.** For a plane that
   means a replacing flip or confirmed display relinquishment. Include
   pending flips, GPU samples and copies on every output.
2. **A framebuffer retains its GEM handles** through the final display
   use, including a flip in flight when the surface is destroyed.
3. **A compositor write needs a free slot.** A primary or cursor image
   stays unavailable while a GPU, transfer or display use conflicts.

The [presentation correctness plan](compositor-presentation-correctness-plan.md)
owns the gaps below. The [failure cases](compositor-hardware-qualification.md#presentation-failure-cases)
check the required completion orders.

## The per-frame pipeline

The composition root drives one pass per output per frame. Direct scanout inserts as a branch
*before* compositing:

```
gather live facts ──▶ setScanoutCandidates ──▶ renderReadyOutputs
                                                     │  (RenderCore.renderReady, per output)
                                                     ├─▶ surface ID ──▶ client flip accepted
                                                     └─▶ nil ──▶ acquireTarget ▸ record ▸ present
```

The DRM backend must not depend on the window model, so the composition root **gathers** per-output
facts and **pushes** them down as Sendable value types (mirroring `setLockComposition`). The backend
holds them and runs the pure evaluator during the render loop.

### Stage 1 — Eligibility: gather → push → evaluate

[Scanout facts](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/ScanoutFacts.swift)
identify a fullscreen root without popups or subsurfaces. Visible layer
surfaces, lock and toplevel motion can block promotion. The runtime joins
these facts to output geometry and sends candidates to the presenter.
It also refreshes surface DMA-BUF feedback.

[Eligibility](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/drm/DrmScanout.swift)
requires coverage at rest, no remapping or alpha modifier, an opaque
scanout format and a supported modifier. A whole-point buffer can extend
past the last pixel at fractional scale. The plane crops that overhang.
The [presenter](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/RendererSubmission.swift)
also requires matching output encoding or a solution on the primary
plane's [color pipeline](../../architecture/nucleus-runtime-architecture.md#output-color).
It logs eligibility changes separately from kernel acceptance.

### Stage 2 — Client-buffer retention and KMS import

On attachment [CompositorRenderer](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/CompositorRenderer.swift)
registers the image with Vulkan before the display decision. On the same
device [clientBufferImported](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/RendererClientBuffers.swift)
also retains a new scanout reference when the format has an opaque
equivalent. This duplicates descriptors even for windowed content.

- `ClientScanoutBuffer` retains one duplicate per distinct source fd and
  the explicit layout. `framebufferId()` imports GEM handles and creates
  the KMS framebuffer on first use of that reference.
- **`GemHandleTable`** (per-device, refcounted): `drmPrimeFDToHandle` returns the *same* GEM handle
  for the same underlying dmabuf, so a raw `drmCloseBufferHandle` per buffer would double-close a
  handle another buffer still uses. The table refcounts handles per device fd and closes only at
  zero.
- `clientScanoutFramebuffer(clientSurfaceID:validateWith:)` imports on demand and gates through
  `DrmOutput.testScanoutCommit` (atomic TEST_ONLY) — the promotion seam. Returns 0 (→ composite) if
  there's no retained buffer or the buffer can't be scanned by this output.

### Stage 3 — Promotion: `tryDirectScanout`

Before acquiring a render target, [RenderCore](../../../core/swift/Sources/NucleusRenderer/render/RenderCoreFrameRecording.swift)
asks the presenter to try direct scanout. The backend and output must
admit a commit and the eligible surface must have an explicit release
point. [DrmOutput](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/drm/DrmOutput.swift)
tests the framebuffer with VRR off and no cursor. The actual commit
includes requested VRR, acquire fence, cursor, writeback and plane color
as applicable. Only acceptance returns the surface ID. Presentation
feedback follows the flip. Test success therefore covers only part of
the requested state. [Atomic validation](compositor-presentation-correctness-plan.md#phase-5--validate-the-state-intended-for-display)
brings the test and commit together.

### Buffer lifetime and deferred release

`ScanoutSurfaceTracker` is the authority on which surface each output is scanning. It keeps a
**front + pending** map per output:

- `submitScanout(output:clientSurfaceID:)` sets the pending surface at flip submit.
- `flipCompleted(output:)` rotates pending → front at flip completion.
- `submitComposite(output:)` clears the pending client while the front
  client stays latched until the replacing flip completes.
- `isScannedOut(clientSurfaceID)` is `front || pending` across all outputs — true while a buffer is
  latched on, or in flight to, any plane.

This split keeps a scanned client alive through the transition to
composition. It identifies surfaces. Several attachments of one surface
can have different readers outstanding at the same time.

- **Buffer replace** (`registerSurfaceDmabuf`): if the surface is scanned out and has a pending
  release syncobj, the old `ClientScanoutBuffer.onDestroy` takes over firing that release — so it
  fires when the *replacing* flip drops the retained buffer, never while the kernel still scans it.
  Otherwise the renderer tracks the release through retirement of the
  previous imported image.
- **Surface teardown** (`releaseSurfaceTexture`): same deferral — a still-latched buffer's release
  rides its `onDestroy`; nothing else will re-trigger it since no more commits arrive.
- The retained `ClientScanoutBuffer` is never destroyed on a map replacement: dropping the map
  reference leaves it alive (ARC) while a flip holds it, and its `deinit` tears down fb → GEM handles
  → fds (and fires any deferred release) only once the flip drops it.

An independent copy retains its imported Vulkan image through GPU
retirement. That retention alone cannot delay a release point transferred
to the scanout reference. Check whether the replacing flip can permit
client reuse while a copy or another output is still reading.

A **per-binding generation** id guards flip completions: a hot re-enumerate replaces an output's
binding under the same output id, and a stale page-flip completion for the old binding is rejected
rather than misrouted.

### Composed replacements

Each binding owns an [output buffer pool](../../../core/swift/Sources/NucleusRenderer/render/OutputBuffer.swift).
Only a free slot can be reserved. Cancellation before submission returns
it immediately. GPU submission retains the reservation through render
and PRIME transfer completion, including on export failure or rejection.
A refused transfer leaves its binary signal with that frame. The next
writer gets a fresh semaphore. KMS independently retains each accepted
reservation through the replacing flip or confirmed disablement.

When A is displayed and the commit of B fails, A remains protected.
If the next attempt needs B while it is busy, the reactor waits on
the last writer's sync file. An unavailable fence triggers bounded
recovery. Only the matching binding can use the wakeup.

## Hardware cursor plane

A scanned client buffer carries no cursor, so the cursor lives on a dedicated KMS plane (it is also
the *only* cursor path — there is no software cursor):

- [DrmCursorPlane](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/drm/DrmCursorPlane.swift)
  prepares the newest image at commit time. The output reserves a free
  ARGB8888 GBM buffer and publishes it only after a successful write.
  Pending and front cursor images retain their own reservations. Both
  cursor-only and full flips replace that front, including when a commit
  clears the plane. The two buffers use the driver's cursor dimensions
  with a 64×64 default.
- **Pure geometry** (`drm/DrmColorCursor.swift`, unit-tested): `cursorPlanePlacement`,
  `packCursorPixels`, `CursorPlaneProps`.
- A free CRTC can take a cursor-only commit without changing the primary
  framebuffer. A pending flip defers movement. A due frame can carry the
  latest cursor state with either a client or composed framebuffer.
- A rejected direct commit falls through to composition. The composed
  path can retry without the cursor and disable the plane. The scene
  can progress with no visible pointer. [Cursor fallback](compositor-presentation-correctness-plan.md#phase-6--keep-the-cursor-visible-without-a-plane)
  requires a composed cursor in that case.

## Variable refresh

The [refresh policy](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/drm/DrmOutputPolicy.swift)
requests VRR on a capable connector when adaptive sync is allowed and
one client fills the output at rest without a blocking overlay. This
includes a fullscreen client composed for color conversion. Other frames
request fixed refresh. A change in requested state allows a modeset.
The presenter records the new state only on commit acceptance.

## Fallback and transitions

Returning `nil` sends the output through normal composition. Reevaluate
eligibility on the next frame. Neither a failed promotion nor a submitted
replacement proves the old front buffer has left the display.

## `wl_pointer.set_cursor` (adjacent)

Client cursor *surfaces* feed the same cursor model: `set_cursor` binds the surface + hotspot
(`PointerCursorSurface`), and its committed SHM buffer is read (repacked to tight ARGB) into the
cursor model on the initial call and on every later commit (animated cursors) via a hook in
`importCommit`; a nil surface hides the cursor. The request is honored only from the client that
holds pointer focus carrying the matching enter serial (`WlSeat.cursorRequestAuthorized`), and the
binding is cleared when focus leaves. dmabuf cursor surfaces (needing a GPU readback) are left on the
previous image. The theme/shape and client-image paths share a `CursorServer.themeName` marker so
they don't dedup against each other.

## What is tested vs. hardware-only

Headless unit tests cover the pure logic: `evaluateDirectScanout`/`scanoutBlockReason` and the
candidate→eligibility mapping (`ScanoutCandidateTests`), the `ScanoutSurfaceTracker` front/pending
rotation (`ScanoutSurfaceTrackerTests`), the `ClientScanoutBuffer`/`GemHandleTable` fd bookkeeping
(`DrmClientScanoutTests`), cursor geometry/packing, the cursor SHM repack (`CursorShmRepackTests`),
and `set_cursor` authorization (`CursorRequestSerialTests`).

The KMS import, the plane substitution, the cursor plane programming, the deferred-release timing,
and VRR are validated only on real hardware with a real fullscreen client — see the
[hardware qualification procedure](compositor-hardware-qualification.md).
