# Direct scanout — how it works

An eligible fullscreen client supplies the primary plane's framebuffer.
The compositor skips drawing and GPU submission for presentation. It still
imports client storage. A hardware cursor can move independently. The
frame callback follows accepted submission. Only a confirmed flip
supplies presentation feedback. Today this path takes one
explicitly synchronized RGB or YCbCr surface on the display's own GPU,
alone or [with something over it](#a-covered-client). The
[rendering plan](../../graphics/rendering-plan.md#phase-13--qualify-hardware-display-paths-and-hosts)
qualifies further assignments against the same image and lifetime rules.

**Storage eligibility.** NVIDIA's display hardware reads a framebuffer
from one physical block of video memory, and `nvidia-drm` makes one of
scattered memory all the same. KMS acceptance, the GEM object class and
the layout do not tell the two apart.
[`NvidiaDisplayMemory`](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/NvidiaDisplayMemory.swift)
does: the driver's resource manager maps only unscattered video memory
through a context DMA, and answers an unprivileged process. Each buffer is
asked about once, at its first attachment, since memory never moves. A
buffer the display cannot read is composed, and the decision reports
`surface:unreadableStorage`.

The requests are the driver's own and not a published interface. When a
display device opens, the check first answers for a block and for scattered
memory of its own. If either answer is wrong or missing, or the display
driver cannot be identified, the output omits scanout feedback and composes
every client, and the decision reports `surface:unverifiedStorage`.
Other drivers retain their normal plane checks. The
[physical record](compositor-hardware-qualification.md#linux-storage-investigation)
holds the measurements.

A [frame copy](../screen-recording-plan.md#phase-1--frame-copies-that-cost-the-compositor-no-main-thread-work)
keeps direct scanout active and uses a separate GPU submission. This
creates two independent readers of one client attachment.

## Active display path

`nucomp msg outputs` reports one snapshot per output generation.
It identifies requested and active HDR and VRR, reported depth limits,
render and display devices, transfer path, conversion, primary, overlay,
cursor and reasons for composition. It distinguishes accepted, presented,
direct, covered and cursor-only frames and retains eight distinct decisions
without titles or pixels. Coalesce notifications. Queries wake no display.
An advertised depth limit cannot prove the current link depth.

## Plane eligibility

Apply storage, acquisition, color, sampling, capture and retirement
requirements to every candidate. Preserve the [covered client](#a-covered-client)
as an opaque crop of the ordinary composition. Keep windowed promotion
out until a supported driver scales planes correctly. YCbCr alone
cannot establish that capability.

For additional assignments, derive ordered candidates from visible
contributors. The display owner arbitrates across its CRTCs before
binding. Bound probes and search by the latest safe start of composition.
Keep a valid assignment when differences fall within noise. Scope cached
test failures to deterministic inputs. Retry transient fence, pressure
and busy failures. Commit all affected planes together, clearing obsolete
ones. On refusal compose the same revision or retain the last permitted
image and carry the damage. Preserve lock exclusion, cursor mode, copies,
per-surface feedback and refresh policy across transitions.

Require equivalent working-space blend, range, precision, tone mapping,
gamma and night light. Qualify SDR over HDR and above-peak highlights
independently. Keep unproven conversions in composition. Compare link
checksums for arithmetic and a capable HDR panel for appearance. Check
[overlay behavior](compositor-hardware-qualification.md#overlay-plane)
and [edge reveal](compositor-hardware-qualification.md#fullscreen-video-and-edge-reveal)
through first and last frames, held flips, capture, refusal and loss.
Measure under shared bandwidth contention before expanding eligibility.

## Buffer safety

1. **Client reuse requires every reader to finish.** For a plane that
   means a replacing flip or confirmed display relinquishment. Include
   pending flips, GPU samples and copies on every output.
2. **A framebuffer retains its GEM handles** through the final display
   use, including a flip in flight when the surface is destroyed.
3. **A compositor write needs a free slot.** A primary or cursor image
   stays unavailable while a GPU, transfer or display use conflicts.

The [failure cases](compositor-hardware-qualification.md#presentation-failure-cases)
check the required completion orders.

## The per-frame pipeline

Each frame request draws one output. Direct scanout is tried *before* compositing, and the
display's refusal leads back to it:

```
gather latched facts ──▶ candidate per output ──▶ render(request)
                                                     │  (ScanoutRenderer.draw, one output)
                                                     ├─▶ offer client buffer ──▶ DRMDisplayDevice.show
                                                     │                             ├─▶ accepted ──▶ flip
                                                     │        ┌──── refused ◀──────┘
                                                     ▼        ▼
                                                  acquire ▸ record ▸ offer composed frame ──▶ show
```

The DRM backend must not depend on the window model, so the desktop **gathers** per-output facts
from the scene it latched. Each [frame request](../../architecture/nucleus-runtime-architecture.md#frame-requests)
carries its output's candidate as a Sendable value, and the backend runs the pure evaluator on it.

### Stage 1 — Eligibility: gather → request → evaluate

[Scanout facts](../../../desktop/compositor/Sources/CompositorWaylandRuntime/ScanoutFacts.swift)
identify a fullscreen root without popups or subsurfaces. Visible layer
surfaces, lock and toplevel motion can block promotion.
[Display planning](../../../desktop/compositor/Sources/CompositorDisplayPlanning/PrimaryPlane.swift)
joins those facts to output geometry. A notification on another output
cannot hide a local sampling dependency. A candidate is worth what its
request is: one for a replaced binding neither scans out nor changes
variable refresh. Surface DMA-BUF feedback advertises an opportunity.
Only a presentation outcome establishes which attachment reached the
primary plane. Feedback follows lasting facts alone: the root of the
topmost fullscreen window is offered the scanout layouts while it has no
subsurface. A popup or a layer surface blocks promotion but leaves the
feedback, so covering a window briefly costs its client no pool.

[Eligibility](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmScanout.swift)
requires qualified storage, coverage at rest, no remapping or alpha modifier, an opaque
scanout format and a supported modifier. A whole-point buffer can extend
past the last pixel at fractional scale. The plane crops that overhang.
The [scanout renderer](../../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutRenderer.swift)
also requires matching output encoding or a solution on the primary
plane's [color pipeline](../../architecture/nucleus-runtime-architecture.md#output-color).
Video also needs a plane that
[decodes it](../../architecture/nucleus-runtime-architecture.md#output-color) as declared.
It logs eligibility changes separately from kernel acceptance.

### Stage 2 — Client-buffer retention and KMS import

On attachment [CompositorRenderer](../../../desktop/compositor/Sources/CompositorRendererLinux/CompositorRenderer.swift)
registers the image with Vulkan before the display decision. On the same
device the [scanout renderer](../../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutRenderer.swift)
also gives the attachment a scanout reference where storage qualifies,
the format has an opaque equivalent and the attachment provides explicit
synchronization. An attachment its client synchronizes implicitly is
composed.

- [`ClientFramebuffer`](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmClientScanout.swift)
  belongs to the buffer object, made at its first qualifying attachment
  and kept like its [imports](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
  until the buffer is destroyed. It retains one duplicate per distinct
  source fd and the explicit layout. `framebufferId()` imports GEM handles
  and creates the KMS framebuffer on the first use by any attachment. A
  refusal caused by the layout (`EINVAL`, `ERANGE`, `EOPNOTSUPP`) is
  remembered for the buffer; any other is asked again.
- `ClientScanoutBuffer` is one attachment's reference: the buffer's
  framebuffer, the attachment's acquire fence and its release.
- **`GemHandleTable`** (per-device, refcounted): `drmPrimeFDToHandle` returns the *same* GEM handle
  for the same underlying dmabuf, so a raw `drmCloseBufferHandle` per buffer would double-close a
  handle another buffer still uses. The table refcounts handles per device fd and closes only at
  zero.
- The scanout renderer offers a reference only while the surface's
  texture still holds the same attachment. The display keeps it from the
  offer on, so a client that replaces its buffer meanwhile cannot reuse it.

### Stage 3 — Promotion: offer and answer

Before acquiring a render target, [RenderCore](../../../backends/skia/Sources/Renderer/render/RenderCoreFrameRecording.swift)
lets the scanout renderer [offer](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
the client's buffer. The display must admit a commit before the frame is
asked for, and the eligible surface must have an explicit release point.
The [display device](../../../desktop/compositor/Sources/CompositorRendererLinux/DRMDisplayDevice.swift)
imports the buffer and its [DrmOutput](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmOutput.swift)
builds one atomic proposal with the framebuffer, geometry, color,
cursor, VRR, borrowed acquire fence and writeback destination.
Promotion and modeset tests carry the same modeset permission.
Only the real request arms the writeback fence and nonblocking flip
event. Recheck the binding and authority after testing. An ordinary
composition with unchanged mode permission goes straight to submission.
Only acceptance shows the client's buffer. On rejection the frame is
drawn again as a composition, which keeps the capture request and its own
acquire. Presentation feedback follows the flip.

### A covered client

A notification, panel or popup over a fullscreen client leaves the
client's buffer on the primary plane. The
[frame plan](../../../frameworks/rendering/Sources/FramePlanning/ClientCover.swift)
finds the rectangle around everything drawn above the client, shadows
included. The renderer composes that rectangle, the client's own pixels
under the rest, and the overlay plane shows it opaque in the same place.
The overlay never blends: hardware blending does not match composition.

- One atomic commit carries both planes and waits for both fences. Each
  plane converts color with its own chain, and both need the same output
  curve.
- A frame that changes only the client's pixels outside the rectangle
  shows the last cover again and submits no GPU work.
- The whole output is composed when the rectangle is larger than half of
  it, and for a frame copy, a session lock, a drawn cursor, a forced
  frame, a client that is moving, or a display without a usable overlay.
  The log names the reason when it changes.
- A refused commit is drawn again as a composition, like a refused offer.
- A fullscreen window has square corners and no shadow however it is
  shown, so nothing about it changes when something covers it.

### Buffer lifetime and deferred release

One [protocol use](../../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfaceBufferUse.swift)
owns the release point and callbacks for one attachment. The renderer
receives its finish operation on import. A [ClientAttachment](../../../desktop/compositor/Sources/CompositorRendererLinux/CompositorRenderer.swift)
shares that operation between the imported image and the plane reference.
The last reader releases it once. A stable surface ID can have several
generations in use and they may finish in either order. The attachment
also carries the refusal: the renderer refuses a buffer it cannot import,
and one it showed that the device replacing a lost one cannot import
again. The protocol owner then drops the surface's content, gives the
buffer back at once and accepts the client's next commit.

- Each `DrmOutput` holds its pending primary buffer at acceptance and
  advances the front on the matching flip. A replacing flip or confirmed
  disablement ends the previous display use. Several outputs can retain
  the same buffer. The binding generation rejects stale flips.
- Each KMS commit borrows the same duplicated acquire descriptor.
  Vulkan keeps an independent wait until its first read, including after
  a rejected promotion or successful scanout.
- The [accepted direct frame](../../../backends/skia/Sources/Renderer/render/RenderCoreFrameCopies.swift)
  keeps the exact Graphite image and its Vulkan allocation available to
  later copies. Replacement or detach closes admission. Each submitted
  copy extends that allocation's last GPU serial, including a copy whose
  consumer cancels delivery.
- The renderer's thread polls eligible GPU retirements even when no more
  frames arrive. The protocol owner signals the explicit point and completes
  attachment callbacks. It groups `wl_buffer.release` across all uses
  of the same live buffer. Destroying a surface cannot end a plane or
  GPU read early. Once the client destroys a buffer and its last use
  ends, the protocol owner tells the renderer to close the
  [import it kept](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
  between attachments.

### Composed replacements

Each binding owns an [output buffer pool](../../../frameworks/rendering/Sources/FrameExecution/OutputBufferPool.swift).
Only a free slot can be reserved. Cancellation before submission returns
it immediately. GPU submission retains the reservation through render
completion and that of any copy into a display without a GPU, including
on export failure or rejection.
A refused transfer leaves its binary signal with that frame. The next
writer gets a fresh semaphore. KMS independently retains each accepted
reservation through the replacing flip or confirmed disablement.

When A is displayed and the commit of B fails, A remains protected.
If the next attempt needs B while it is busy, the renderer's thread
sleeps on the last writer's sync file. An unavailable fence triggers
bounded recovery. Only the matching binding can use the wakeup.

## Hardware cursor plane

A visible pointer requires a separate plane for direct scanout. Each
output [selects one path](../../../desktop/compositor/Sources/CompositorRendererLinux/CursorPresentation.swift)
for the cursor the desktop authorized: the plane, or composition where the
plane cannot take the image. Its display
[arbitrates the plane](../../../desktop/compositor/Sources/CompositorRendererLinux/PlaneCursor.swift)
and keeps only what an accepted commit showed.

- [DrmCursorPlane](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmCursorPlane.swift)
  prepares that image at commit time. The output reserves a free
  ARGB8888 GBM buffer and publishes it only after a successful write.
  Pending and front cursor images retain their own reservations. Both
  cursor-only and full flips replace that front, including when a commit
  clears the plane. The two buffers use the driver's cursor dimensions
  with a 64×64 default.
- **Pure geometry** (`drm/DrmColorCursor.swift`, unit-tested): `cursorPlanePlacement`,
  `packCursorPixels`, `CursorPlaneProps`.
- A free CRTC takes a cursor-only commit at the commit deadline of the
  next vblank, without changing the primary framebuffer. The only move
  allowed during a pending flip changes the position of the retained
  cursor on a [qualified timed primary](compositor-hardware-qualification.md#timed-primary-and-cursor-on-29).
  It requests no event or fence and establishes no cursor timestamp.
  A frame that reaches the display before
  the deadline carries the newest cursor instead, with either a client or
  composed framebuffer.
- An absent plane, oversized image or failed upload sends the frame
  through composition. On rejection keep the old front and recompose
  the pointer into the next primary image, clearing the plane in that
  commit. A rejected combination alone cannot identify a faulty plane.
  The next image generation may use it again. A validated full commit
  must replace the primary containing the pointer before independent
  cursor movement resumes.
- The CPU and GPU paths use the same pixel position. A pointer spanning
  two displays is clipped on each. The accumulator stays clean so a
  capture can include the pointer once or omit it.

## Variable refresh

The [refresh policy](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmOutputPolicy.swift)
requests VRR on a capable connector when adaptive sync is allowed and
one client fills the output at rest without a blocking overlay. This
includes a fullscreen client composed for color conversion and one shown
under a cover. Other frames
request fixed refresh. A change in requested state allows a modeset.
The display device records the new state only on commit acceptance.
For an invalid or over-budget variable proposal, retest once at fixed
refresh with the same image and dependencies. Two fixed-only successes
without a successful variable presentation request suspend VRR for that
binding until reconfiguration.

## Fallback and transitions

A refused offer sends the output through normal composition. Reevaluate
eligibility on the next frame. Neither a failed promotion nor a submitted
replacement proves the old front buffer has left the display.

## `wl_pointer.set_cursor` (adjacent)

A cursor has a size and a hot spot in points, and shows at that size on every display, as on
macOS. `CursorServer` holds its pictures, one for each scale its source drew it for, and gives each
display the nearest one: as drawn when it is within an eighth of the size it should have, resampled
otherwise. The hot spot lies on the display pixel the pointer is in, the one a press reaches.
The theme is read at 24 points for every display's scale, again when a display comes or changes its
scale. Of two sizes as near it takes the larger, since an enlarged picture is too soft for a plane
that blends in linear light, and a cursor in the frame keeps a window off the plane. `shell.cursor_theme` names it; `default` is the machine's own, which also stands in for one
that is not installed. X clients draw theirs at `Xcursor.size`, 24 × the largest display scale.

`set_cursor` binds a surface and its hot spot (`PointerCursorSurface`), both in the surface's own
coordinates whatever its buffer's scale. Its committed buffer becomes the picture on the initial
call and on every later commit: SHM is copied, a DMA-BUF is read back through the renderer. The
surface enters the display the pointer is on, so its client learns the scale to draw at. A nil
surface hides the cursor, and `wp_cursor_shape_v1` names one of the theme's. A request is honored
only from the client that holds pointer focus and quotes the matching enter serial.

A client's choice lasts while the pointer is over that client. `PointerCursorSurface.shown` records
the cursor that shows, whoever set it, and the cursor is resolved against that on every motion and
when a window changes under a resting pointer. Nothing a client or an interactive move left behind
stays.

## What is tested vs. hardware-only

Headless unit tests cover the pure logic: `evaluateDirectScanout`/`scanoutBlockReason` and the
candidate→eligibility mapping (`ScanoutCandidateTests`), front and pending
ownership across outputs (`DrmOutputTests`), attachment lifetime and fd bookkeeping
(`DrmClientScanoutTests`), cursor geometry at every scale (`CursorOutputTests`), the cursor SHM repack (`CursorShmRepackTests`),
and `set_cursor` authorization (`CursorRequestSerialTests`). On a virtual display device,
`DrmClientScanoutTests` checks that a buffer's attachments share one framebuffer and that only a
refusal its layout caused is remembered. The GPU lane plays the display for
the offer itself (`ScanoutRendererTests`): a refused buffer, the composed frame that replaces it,
an accepted buffer that outlives its client, a cursor no plane shows, an implicitly synchronized
buffer, a covered client, its reused cover and a refused one, and three buffers rotating through scanout, composition and capture without a further
import or framebuffer.

The KMS import, the plane substitution, the cursor plane programming, the deferred-release timing,
and VRR are validated only on real hardware with a real fullscreen client — see the
[hardware qualification procedure](compositor-hardware-qualification.md).
