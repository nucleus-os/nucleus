# Compositor hardware qualification

A result applies to the tested runtime, device pair, topology and display
mode. This document owns the procedures, the evidence and what stays
[unobserved](#coverage-by-scenario). A failed case needs a regression test, the
correction and a repeat of the cases it affects.
Use the [session tiers](../../architecture/bitmeadow-runtime-architecture.md#session-testing).
A simulated transition verifies policy. A physical claim requires a seat
observation on hardware offering the capability.

## Display driver admission

Select timing on the device that owns the connector, including in a
cross-GPU path. Check all CRTCs on the same atomic file.

| NVIDIA DRM evidence | Presentation contract | Display features |
| --- | --- | --- |
| Standard atomic CRTCs without any Bitmeadow property | Completion at monotonic receipt. Ignore event dates and counts even with vblank notifications | Software wait for client deadlines, ordinary cursor commits, GPU color conversion. Matching RGB buffers still need the display memory check |
| Complete image ABI and monotonic clock | Dated refresh for prediction where applicable. Matched image or receipt for feedback | Qualify hardware thresholds, independent motion and plane conversion separately |
| Unreadable, partial, incompatible or mixed controllers | Reject the device before use | Recheck every binding and after resume |

See [stock and enhanced 620.85.02](#stock-and-enhanced-nvidia-6208502)
for the physical evidence. An unused adapter, a render-only
node, virtual KMS and applications running under another compositor
do not own that display. Other physical drivers must meet the same
behavioral contract. Qualify each independently.

The [qualified paths](#qualified-display-paths) apply to the recorded
devices and modes. Preserve the [historical controls](../../graphics/native-render-qualification.md#nvidia-display-baseline)
for comparison. There is no runtime override. Driver construction, signing,
installation and recovery stay outside application and renderer builds.

### Clock and boot verification

Research Candidate 21 is the signed comparison pair from driver revision
`1fa990c`, package `620.85.02.bitmeadow21`. Implementation Candidate 1
uses `620.85.02.bitmeadow22` at driver revision `a9cdebb`. Implementation
Candidate 2 uses `620.85.02.bitmeadow23` at `d1dba0b`. Candidate 3 uses
`620.85.02.bitmeadow24` at `69db0dd`. Candidate 4 uses
`620.85.02.bitmeadow25` at `f3087d1`. Candidate 5 uses
`620.85.02.bitmeadow26` at `5d5c799`. Continue increasing the
package suffix independently of the human label. Record both module
build IDs, driver revision, package, kernel, firmware, userspace and
compositor revision with each physical result.

Build, sign and verify both display modules together using the
[driver tools](https://github.com/bitmeadowhq/open-gpu-kernel-modules/tree/bitmeadow/620.85.02/bitmeadow).
The Research Candidate 21 pair built twice byte for byte on Linux
7.3.0-15-generic. The temporary tree passed signing, failed migration,
replacement, fresh install and rollback. Both loaded modules matched
the staged build. Keep 7.3.0-11-generic on stock drivers. Booting that
recovery entry remains open. Verify the running build IDs before
measuring. Vblank defaults on. A one-boot `nvidia-drm.vblank=0`
override on .29 removes all five properties. Expect completion-only
feedback. A reported clock property with value zero is a partial or
disabled extension and fails admission.

Candidate 4 at `f3087d1` reproduced both modules and the source archive
byte for byte on 7.3.0-15-generic. Test signing, failed migration, paired
replacement, fresh install and rollback passed in the rehearsal tree.
Match the running build IDs after reboot. The modeset source version
alone cannot distinguish this pair from Candidate 3.

| Module | Candidate 4 build ID |
| --- | --- |
| nvidia-modeset | `15efb6912426047298bb82d5ad3d29b494d3f262` |
| nvidia-drm | `ac3674430b78d3cf942304d1131e16d43ef2435a` |

Candidate 5 at `5d5c799` reproduced the archive and both modules byte
for byte on the same kernel. The cursor property tests and the signing,
failed migration, replacement, fresh installation and rollback rehearsal
passed. The modeset source version still matches Candidate 4. Check both
build IDs before the [timed presentation checks](#timed-presentation).

| Module | Candidate 5 build ID |
| --- | --- |
| nvidia-modeset | `8cac54feaad7155c548a55eb3092083cb15ca4b5` |
| nvidia-drm | `25f9db7988aff390b02fb3c9ec373b2980e6db8f` |

Driver `1a95871` (`620.85.02.bitmeadow28`) removes the research probes
and passes the observation ticket through the paired KAPI. Two isolated
builds on 7.3.0-15-generic produced identical archives and modules.
All six C tests and the temporary-root signing, failed migration,
replacement, fresh install and rollback rehearsal passed. The IDs below
matched the running modules after replacement. This pair lacks the
independent cursor capability and uses the software wait.

| Module | Loaded replacement build ID |
| --- | --- |
| nvidia-modeset | `474619306d975d7ad6f73464ccfd5e88738d0bc0` |
| nvidia-drm | `e035e37b8555b4043c1d49f628cb2c9e1ceec207` |

On December 29 UTC, verification matched 108 modeset and 299 DRM imports,
vblank enabled, and the stock 7.3.0-11-generic recovery selection.
Userspace and GSP were 620.85.02. The RTX 4090 at 01:00.0 rendered and
drove HDMI-A-2 at fixed 3840 × 2160, 120 Hz on automatic clocks with
desktop applications open. The boot logged two HDMI FRL training
warnings before the session. They did not recur through the
[window timing and independent client runs](../../graphics/render-benchmarking.md#window-frame-timing).
In `20261229T034634.807Z-1946584300` the stationary output added no
presentations in ten seconds. Six isolated cursor positions repeated
three distinct checksums without composition. This earlier pair left
independent motion during a timed flip and physical rollback unmeasured.

Driver [`56e32e3`](https://github.com/bitmeadowhq/open-gpu-kernel-modules/tree/56e32e3aa9441ffe696faed28d10ec052829163d/nucleus)
(`620.85.02.nucleus29`) orders a single fixed, observed flip before
the [vblank registration it queues](../../graphics/native-render-qualification.md#nvidia-display-baseline).
Two isolated builds on 7.3.0-15-generic produced identical source archives
and modules. All six C checks and the temporary-root rehearsal passed
with 108 modeset and 300 DRM imports. The loaded IDs matched after
replacement on December 29 UTC. Verification confirmed both import
sets, vblank enabled and stock selection on 7.3.0-11-generic.

| Module | Loaded .29 build ID | Loaded stock build ID after rollback |
| --- | --- | --- |
| nvidia-modeset | `791c70f45dba60d1a9534457a831c1b6fd59ed45` | `2f730013628d4765fefc38035624eb4345105dcb` |
| nvidia-drm | `76a7267668f2871c1ee641c5ca350d26598f7d65` | `ed758c3bce33760c6c633162afd12a5480785389` |

The RTX 4090 at 01:00.0 rendered and scanned out to the Dell S2725QC
over HDMI-A-2 at fixed 3840 × 2160, 120 Hz, VRR off, automatic clocks.
GSP and userspace were 620.85.02. As on .28, the boot logged two HDMI
FRL training warnings. A newly opened DRM file reported monotonic
timestamps. After enabling atomic mode, all four CRTCs exposed the
three immutable properties at revision 1 and both transient controls
at zero with the ranges below. The active binding reported
`timedMotionAdvertised=true` and `timedMotionQualified=false` before
the [physical qualification](#timed-primary-and-cursor-on-29).

That pair names its properties `NV_NUCLEUS_*`, which the compositor read
when these results were taken. The compositor now reads `NV_BITMEADOW_*`,
so against .29 it finds no timing extension and takes the
[path without one](#display-driver-admission). Driver
[`c2fa77e`](https://github.com/bitmeadowhq/open-gpu-kernel-modules/tree/c2fa77eff823a932f68036f17d9220224e7fc7e9/bitmeadow)
(`620.85.02.bitmeadow30`) renames the properties, the KAPI revision, the
package and the overlay, and changes no behavior. Two isolated builds on
7.3.0-27-generic produced identical source archives and modules, all six C
checks passed, and the modules carry the five new property names and none
of the old. The temporary-root rehearsal passed with 108 modeset and 300
DRM imports. The pair was staged before that kernel's first boot, with
7.3.0-15-generic returned to stock as the recovery, and on January 2 UTC
verification confirmed both import sets, vblank enabled and the loaded IDs
below. The boot logged the same two HDMI FRL training warnings. Every
physical check above is outstanding on .30: the results on this page were
taken on .29 and 7.3.0-15-generic.

| Module | Loaded .30 build ID |
| --- | --- |
| nvidia-modeset | `c41def9a9cabd7dac1f551a99c1c4360c3373772` |
| nvidia-drm | `41f9246370f21168d74e94e20082a1f0655d44bf` |

The optional immutable CRTC property `NV_BITMEADOW_TIMED_CURSOR_ABI=1`
advertises destination-only motion of the same cursor during a timed
primary. Require one distinct property with range 0–1. Ignore malformed,
missing or unknown revisions. Compare `timedMotionAdvertised` with
`timedMotionQualified` at binding retirement. Resolve the property on
the actual CRTC at every binding, including after resume. Require an
available cursor plane and the qualified PCI device and mode below.
Module build IDs identify the tested pair. They play no part in admission.

With vblank enabled, successful worker and vblank initialization
expose the immutable CRTC property `NV_BITMEADOW_VBLANK_CLOCK=1` on a
kernel with the timestamp hook. Check every CRTC and the monotonic DRM
capability. Candidate 4 also requires immutable `NV_BITMEADOW_IMAGE_ABI=1`
and writable zero-valued `NV_BITMEADOW_OBSERVE` and
`NV_BITMEADOW_EARLIEST_PTIMER` with boolean and unsigned 64-bit ranges
respectively. Repeat on resume. Reject incomplete or incompatible sets.
Check startup on a newly opened file as well as resume and hotplug.
With Candidate 4 all four CRTCs exposed both immutable properties
before enabling the atomic client capability. Only after enabling it
on the same file did the two transient properties appear. The initial
startup attempt failed admission in that order. Enabling atomic
modesetting at display join fixed startup without a driver change.
On the stock 620.85.02 RTX 4090 all four CRTCs lacked the property.
The patched boot reported it immutable and set on all four CRTCs with
monotonic timestamps enabled. Repeat [color handoff](#gamma-rewrite-after-handoff)
and check the receiving desktop after every change to plane state.

The renderer suite passed 206 tests including refusal, the software
completion path and counter wrap. All 15 virtual display tests and
the virtual replacement session passed with the stock GPU rendering
for virtual KMS. These check admission boundaries and session recovery.
They do not exercise NVIDIA scanout.

For each hardware callback the driver samples monotonic and raw clocks
together using `ktime_get_snapshot_id`. It applies the current offset
to the NVKMS first-active-line timestamp. Before the first interrupt it
uses monotonic software completion with sequence zero and leaves the
retrace timestamp untouched. Confirm these paths separately against the
[clock replay](../../graphics/native-render-qualification.md#nvidia-display-baseline).
Check the inspector for `uncounted estimate` and no target error on
startup samples. Neither the conversion nor the property fixes a stale
frame association or proves continuity across idle.

Three details of 620.85.02 constrain the next physical experiments.

- Both [primary and overlay paths](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/kapi/src/nvkms-kapi.c#L3010-L3257)
  advance the slot index before the flip ioctl succeeds. KAPI
  [initializes the slots at allocation](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/kapi/src/nvkms-kapi-notifiers.c#L201-L236).
  Track provisional ownership through rejection and slot reuse. A
  deferred callback reading the current index cannot identify a submission.
- The [counter query](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia/src/kernel/gpu/disp/disp_common_kern_ctrl_minimal.c#L342-L457)
  renews a budget of 60 times the [keepalive constant](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia/inc/kernel/gpu/disp/vblank_callback/vblank.h#L78),
  or 300 callbacks. Bracket expiry by callback count. Do not assume
  five seconds at every refresh rate.
- The [GPU clock calibration](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-evo.c#L8847-L8923)
  takes one sample per update and stops rescheduling when raster
  callbacks cease. Qualify the [rate-aware conversion](../../graphics/native-render-qualification.md#nvidia-display-baseline)
  across clock epochs. Check calibration age and uncertainty after idle
  before converting an earliest presentation time to a GPU threshold.
  Verify rate, drift, sample interval and projection limits with the
  driver clock tests. Missing samples and discontinuities must end
  the fit. Check recovery after idle without adding per-flip RM calls.
  [Channel validation](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-hw-flip.c#L544-L558)
  checks bit width alone.

### Admission checks

- At the common [display join](../../../desktop/compositor/Sources/CompositorRendererLinux/DisplayDevices.swift)
  check the actual DRM device before allocating scanout buffers or
  programming a plane. Require readable, distinct ACTIVE and MODE_ID
  properties for stock or the complete timing contract for enhanced
  scanout. A package on disk, driver version, boot argument or
  advancing CRTC query alone cannot establish support. Keep the patch
  identity inside the DRM adapter. The scheduler receives retrace
  observations, completion records and discontinuities only.
- Reject unreadable or incompatible evidence. Report the device,
  failed requirement and required driver. Fail startup cleanly for a
  selected unsupported display. Refuse an unsupported arrival without
  disturbing active displays. Recheck replacement devices. On resume
  revalidate the binding before consuming new timing evidence.
  Keep display cleanup available even when admission fails.
- Exercise stock with notifications off and on, a patched module with
  required support disabled, a mismatched patch set and the matching
  build. Test startup, hotplug, device replacement, suspend and resume,
  and a mixed seat with an unused NVIDIA device. Use deterministic
  admission tests and a physical check. Verify refusal precedes the
  first display change and leaves the previous session usable.
- Check the attached output's timing mode. For stock require receipt
  feedback with zero refresh and sequence on Wayland, no hardware clock
  or rate flags, no image observations and no timed cursor moves. Check
  the software lower bound and held checksums. Test direct RGB and
  composed video and night light. Inspect the receiving desktop after
  VT return and compositor death. On the patched pair repeat the
  [qualified paths](#qualified-display-paths) with image timing enabled.

### Driver qualification

Record the upstream tag, patch revision, kernel, loaded modules, firmware
and matching user-space driver. Build and sign the modules separately
from Bitmeadow. Preserve a bootable stock recovery entry. Verify the booted
artifacts and exercise rollback before relying on the patched system.
Repeat affected checks after a kernel, driver or patch change.

1. Verify the [clock and frame association](../../graphics/native-render-qualification.md#nvidia-display-baseline)
   against independent observations. Express display times in
   `CLOCK_MONOTONIC`. Keep the first completion before interrupts usable
   for ownership without fabricating a hardware sample. A retrace belongs
   to the submitted image only with evidence of its latch. Use an optical
   reference for claims about visible presentation.
2. Check count continuity across skipped refreshes, wrap and idle. Require
   an unambiguous discontinuity when continuity is lost. Reacquire a
   fresh anchor without polling an idle display. Exercise fixed refresh
   and variable refresh separately, including cursor-only commits.
3. Preserve explicit fence ordering, direct scanout, composition and
   buffer retirement. Check [color handoff](#nvidia-plane-color-qualification)
   across normal shutdown, compositor death and session switches. Verify
   the receiving desktop's appearance as well as DRM property readback.
4. Run the [physical comparison](../../graphics/native-render-qualification.md#physical-refresh-comparison)
   with the current scheduler. Record missing evidence per configuration.
   A successful module load or startup check alone cannot qualify a driver.

### Image observation contract

Ordinary completion opens the commit slot. A matched observation
identifies the image and its first active scan. The last reader and
applicable fences determine storage reuse. Qualify these requirements
per capability. The [fixed-primary implementation](../../graphics/native-render-qualification.md#nvidia-display-baseline)
has limited mode coverage. Keep unsupported fields, including a physical
count across idle, unknown.

**Request.** Advertise the supported observation revision on the CRTC.
Request a result with a transient CRTC property on an atomic commit
that requests a flip event. Clear the request when duplicating state.
Test-only validates without arming. Before swapping state, reserve one
private DRM event and bounded tracking storage per requested CRTC on
the submitting file. Copy the ordinary flip event's 64-bit user data
before transferring that event to the completion queue. Reject before
the swap if reservation fails, unwinding every reservation on rejection.
After acceptance resolve each request once, including an explicit
failure if modeset application fails. Cancel safely on file teardown.
Leave ordinary events and out-fences unchanged for every client.

Keep event ownership in nvidia-drm. Reserve before
`drm_atomic_helper_swap_state`, while the flip event still belongs to
the new CRTC state. For a supported primary, the paired KAPI passes
the ticket's watch to `nvBitmeadowBind` when the hardware slot changes.
Resolve it against the flip result. The raster reader and cancellation
share the mapping lock. Remove the watch before reclaiming the ticket.
Test identical user cookies on different files.

**Attribution.** A requested primary needs a stable FINISHED baseline,
a successful apply and a fresh BEGUN in the matching blank. A new
FINISHED alone cannot supply that start. The opposite slot may arm
before the first start arrives. Reuse of the same slot invalidates
the older binding even if the new request asks for no observation.
The last image before idle must resolve without another submission.
Leave overlay transitions, VRR and unqualified modes unsupported.
Track cursor updates separately. Never shift a completion timestamp
by a fixed refresh interval.

**Result.** ABI 1 uses a 64-byte event with the cookie, CRTC, status,
changed and observed layer masks, BEGUN and raster GPU timestamps,
monotonic first-active timestamp and clock uncertainty. Only status 1
provides a projection. No field establishes a physical count. Break
continuity on modeset, suspend or clock discontinuity. Bound observation
work to outstanding demand and expire unresolved requests explicitly.
Leave no idle poll or permanent vblank reference.

**Consumption.** Keep one bounded reader
for flip, sequence and observation records. Validate record boundaries
before dispatch. Preserve the output and generation from acceptance.
Join by file, cookie and CRTC, never by framebuffer or nearest time.
Keep immutable contribution and feedback IDs in a bounded table separate
from pending buffers. An early observation cannot advance visibility.
Completion proceeds even when the observation is late, including lock
and copy obligations under their existing visibility rules. A later
commit can complete while the preceding observation is unresolved.
Resolve feedback once in presentation order, expiring missing evidence
at a bounded deadline or retiring it on output removal. Missing timing
alone never discards shown content. Label any necessary receipt estimate
as approximate and exclude it from phase and hardware latency. Ignore
duplicates and late results after resolution. Compare observations in
traces before changing Wayland claims or scheduling.

### Hardware presentation evidence

The [display timeline](../../graphics/rendering-architecture.md#one-display-timeline)
needs two independent answers. Which image reached scanout? Where is the
display in its refresh cycle? A query at event delivery can answer the
second while describing a later image.

Qualify the [image observation contract](#image-observation-contract)
against a replay of both event orders, including a result after the
next completion. Inject missing, duplicate, truncated and wrong-CRTC
records, reuse a CRTC after hotplug, and interleave cursor and sequence
events. Check the same cookie on two CRTCs in one request. Exhaust event
space before acceptance, force a post-swap failure, then revoke or close
with work pending. Require balanced reservations, one terminal outcome
per accepted observation while connected and no stale notification.
Compare slot reuse, fence signalling, copy and lock completion with
observations withheld. None may depend on timestamp delivery.
On hardware, compare the reported layer set and first active scan with
the marker checksum sequence under idle and contention. Test primary
disable, overlay changes and VRR separately. Count unknown outcomes
alongside matches and conflicts before using any timing for policy.

For the image event verify the immutable CRTC capability
`NV_BITMEADOW_IMAGE_ABI=1` and transient `NV_BITMEADOW_OBSERVE`. Inspect
the [image audit](../../graphics/render-benchmarking.md#frame-inspector)
during resize and turnover. Check that a stationary last frame
produces a result without a successor.
The driver reserves eight tickets per CRTC and schedules timeout work
after 50 ms. Bitmeadow caps requests at six per binding and rejects
results after 100 ms. Verify that timeout and teardown leave no
recurring work and compare untraced delivery with tracing enabled.

Compare image event arrival with the projected active line and its
error interval in both directions. Preserve missing events
at detach separately from clock rejections. For untraced runs inspect
the binding's final `image observations` log line.
Reconcile requests with projections,
explicit failure reasons, expired IDs and outstanding IDs at retirement.
An outstanding ID requires no wait. Verify kernel cancellation and
reclamation separately from userspace accounting.

For ordered feedback, repeat resize and turnover after idle. Compare
first active scan, error and dispatch in the frame inspector. Confirm
one terminal result per accepted submission even when the next commit
precedes delivery. Exercise early, missing, malformed and late evidence,
cursor ordering, queue pressure, binding replacement and lock coverage.
Check that only a flip releases the scheduling slot. Keep unqualified
paths and approximate receipts separate from projected latency.

Run `fixedDirectMarkersMatchDisplayChecksums` on the NVIDIA seat.
Keep adaptive sync off. After continuous fullscreen rotation, each
click holds a muted patch in one of three positions. Require an
uncovered direct primary and no intervening presentation during each
checksum read. Each position must repeat its own distinct checksum.
Join the nine logged `shown` values to `bitmeadow_frames.reported_flip_ns`
on that output. Verify one submission each, readiness, projection
and dispatch after uncertainty. Compare rotating frames separately.
A held checksum establishes content, never the exact instant of scanout.

**Replacement pair at 4K 120 Hz.** The [verified boot](#clock-and-boot-verification)
ran the direct and composed fixtures with the frame inspector, automatic
clocks and no load worker. Both returned to the original session. Each
run held nine markers. The three positions repeated their own distinct
checksums. Each logged time selected exactly one ready projection for
the correct path. All projected feedback waited through the reported
clock error.

| Run | Marker submissions | Commits / projections | Minimum dispatch margin |
| --- | --- | ---: | ---: |
| Direct `20261229T035222.596Z-3846555240` | 349–357 | 377 / 373 | 59.81 µs |
| Composed `20261229T035434.083Z-1162056244` | 73–81 | 88 / 84 | 64.63 µs |

The first trace included 252 projected uncovered direct images. Both
traces had three unsupported layouts and one completion without an image
event each. These used receipts. Every commit settled exactly once.
Neither trace had orphaned image events or reported data loss.
The first composed marker's raw flip timestamp was 104.63 µs ahead
of receipt. The compositor rejected it and used the matching image.
Keep timing thresholds and independent cursor motion separate.

Exercise opposite-slot overlap, reuse, rejection, detach and modeset.
Keep observations independent of buffer release. The instrumented
[primary comparison](../../graphics/native-render-qualification.md#nvidia-display-baseline)
matched every observed start. Preserve the two incomplete outcomes
at detach and check delayed raster callbacks separately.

**Observed on 620.73.04.** In the [clock replay](../../graphics/native-render-qualification.md#nvidia-display-baseline)
325 of 334 flips matched a kernel retrace. After clock conversion, 24 of
those retraces preceded recorded acceptance and ten even preceded latch.
Eight gaps of 0.308–3.241 seconds advanced the count by one each. Replay
these cases when changing attribution. Measure the patched build separately.

**Source evidence on 620.85.02.** NVIDIA [assigns a notifier per layer](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/kapi/src/nvkms-kapi.c#L3010-L3049)
and [parses status, an eight-bit present count and a timestamp](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/lib/nvkms-sync.c#L109-L149).
The [deferred callback](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-evo.c#L4957-L4975)
forwards head and layer. The [DRM helper](https://github.com/torvalds/linux/blob/v7.3/drivers/gpu/drm/drm_vblank.c#L1137-L1165)
uses the most recently processed retrace. Neither path proves which
retrace showed the image. Cursor planes [skip hardware event counting](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/kernel-open/nvidia-drm/nvidia-drm-modeset.c#L92-L140).

The [driver fork](https://github.com/bitmeadowhq/open-gpu-kernel-modules/tree/bitmeadow/620.85.02/bitmeadow)
builds matching `nvidia-modeset` and `nvidia-drm` modules for
[primary image observation](#image-observation-contract).
Build, sign, check compatibility and roll back the pair together.
Verify the loaded pair and recovery path before testing it. Record any
dependency on firmware behavior outside the open source.

The [slot comparison](../../graphics/native-render-qualification.md#nvidia-display-baseline)
requires following a slot across an opposite arm. Check the reported
retrace and its successor against [independent checksum evidence](../../graphics/native-render-qualification.md#nvidia-display-baseline)
even when the timestamp passes validation. A single held checksum
identifies content but the query changes display state. Use continuous
capture for transitions. Test other plane combinations,
missed samples and discontinuities separately.
Never apply a fixed sequence increment. Keep receipt time separate from
presentation time when the driver cannot identify the image.

For timely observation, first qualify the existing
[timestamped raster semaphore](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-evo3.c#L3587-L3618)
at a later valid line in blanking. Recompute the offset to active scanout
from that line. Compare against the original trigger on the same mode,
including the first frame after idle. A separate
[RG line 1 callback](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-rm.c#L5134-L5235)
requests a hardware interrupt through RM and defers work under the
[NVKMS lock](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/kernel-open/nvidia-modeset/nvidia-modeset-linux.c#L1055-L1101).
It carries no hardware timestamp. Adding one alongside the semaphore
would introduce another interrupt source and share the same work queue.
Measure notification delay, stale reads, duplicate timer values and
wakeups independently. Never count two observations of one raster timer
as two proven retraces.

1. Record ioctl entry and return separately. Join submissions, acquire
   fences, image events and completion by binding and submission. Check
   whether the calculated first active line follows event receipt.
2. Match distinguishable, low-contrast frames to independent scanout
   observations. Exercise delayed callbacks beyond the
   [two slots per layer](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/kapi/include/nvkms-kapi-notifiers.h#L29-L42),
   partial timestamp writes, rejected commits, unchanged layers, plane
   disable, modeset and device loss. Never consume a reused slot as fresh.
   Require agreement across participating layers before reporting a
   common presentation. Settle ownership exactly once even on ambiguity.
3. Compare the [raster timestamp](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-rm.c#L5355-L5407)
   with the image observation. Check the trigger-to-active offset across
   modes and stretched blanking. Require synchronized optical evidence
   for input-to-light claims. Report scanout and optical latency separately.

### Retrace continuity and idle power

The [idle controls](../../graphics/native-render-qualification.md#nvidia-display-baseline)
show that background clients can keep vblank service active after the
compositor leaves. NVIDIA's [counter query](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia/src/kernel/gpu/disp/disp_common_kern_ctrl_minimal.c#L352-L457)
renews a 300-callback budget. The [NVKMS software count](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-modeset.c#L2008-L2026)
advances in deferred work. Neither establishes a passive physical count.

Compare intervals spanning callback expiry without intervening queries,
synthetic commits or tracing that holds a vblank reference. Separate
desktop runs from isolated console controls at the same mode. Use an
independent reference to check elapsed retraces. Record the first
on-demand timestamp and the DRM sequence change separately.
Measure CPU wakeups, display interrupts, idle power and first-input
latency against the baseline. Include wrap, suspend, mode changes and
VRR. A fresh timestamp can survive a lost count. Report unknown count
until continuity is established. A count of layer presentations or a
rounded duration cannot establish the number of physical retraces.

### Timed presentation

Check compositor ownership first. Run `PresentationTimingTests` for ordered
release and supersession, and `DrmEventsTests` for sampled generations and
the first eligible fixed refresh. In the virtual DRM lane,
`gpuDRM_theCursorMovesWhileTheGPUHoldsAFrame` injects a pending timestamp
before submission. After releasing the draw fence, require another cursor
flip, then suspend. The waiting frame must receive one rejection without
a primary flip. This passed on December 26 2026.

Run `SeatTests/timedMarkersRespectTheirLowerBounds` with `--trace`.
On the fixed output an untimed patch supplies a fresh presentation
reference for each timed patch. Alternate deadlines an eighth of a period
before and after the fourth predicted refresh. Match the nine held
checksums to the three positions. Join the output and logged feedback
to exactly one `bitmeadow_frames` row by `reported_flip_ns`, then use its
submission identity. Compare projected first active and uncertainty
with the bound and check the client's feedback. Record the first eligible
refresh separately from the lower bound. The Wayland latch drops a
bound that has already passed. Check `display.commit` in `bitmeadow_events`
for a surviving `bound_ns`. Only a commit with
`earliest_ptimer` exercises hardware enforcement. Check deferred requests
and the subsequent untimed submission separately.

On December 29 UTC, run `20261229T043419.038Z-3407091166` on
`620.85.02.bitmeadow28` at fixed 3840 × 2160, 120 Hz on the RTX 4090
matched all nine checksums and feedback times. Each image reached the
first eligible refresh within 1.034 µs of the prediction, 1.042–7.293 ms
after the lower bound. Projection uncertainty was at most 36.687 µs for
those markers. Five bounds survived to commit and four expired before
latch. All 94 projections matched ready images. No commit carried
`earliest_ptimer`. This establishes userspace timing for the tested
sequence. Hardware enforcement and independent cursor motion remain open.

Run `20261229T044756.172Z-3695369959` repeated the test on .29 with
the same display mode. All nine markers reached the first eligible
refresh within 7.789 µs of prediction, 1.048–7.299 ms after their
bounds. Five bounds reached commit. None programmed the GPU threshold.
The nine composed and nine direct controls each repeated three distinct
checksums. Each of the 27 feedback timestamps matched one ready projected
image. The stationary interval had no commits or flips in ten seconds.
Six isolated moves repeated three cursor checksums.

Across those five fixtures and resize and replacement, all 1,032
submissions completed once. All 1,015 projections matched ready images
with at least 23.079 µs dispatch margin. Sixteen unsupported layouts and
one missing observation used receipt. The eight resize and replacement
intervals had no misses in 152 scored frames, with nine unscored.
Six render fences signaled past deadline outside the measured transitions.
Keep that separate from the display's completion and presentation checks.

On the [physical marker run](../../graphics/native-render-qualification.md#nvidia-display-baseline),
alternate explicit Wayland deadlines and untimed controls. Replace one
timed update before submission and require discard of its feedback.
During pointer motion, compare a position-only nonblocking cursor commit
while a timed flip is pending with one after acknowledgment. Keep the
cursor image unchanged. Record test-only and real returns separately.
Require cursor visibility before the delayed primary. On a separate
final timed flip, suspend the display device immediately after acceptance.
Record acknowledgment, retirement and handoff separately from visibility.

For Candidate 5, move only the existing cursor's destination coordinates,
without an event or fence. Require repeated moves to leave the pending
primary cookie and its single completion intact. Check that a framebuffer
change, a second primary and a request for an event remain serialized.
Use continuous checksums with reference positions to distinguish the
old primary with the new pointer from the new primary with the new
pointer. An accepted ioctl alone cannot establish independent movement.
The [Candidate 5 run](../../graphics/native-render-qualification.md#nvidia-display-baseline)
confirmed eight independent changes. For the paired negative controls
change position again and add one disqualifying property per request.
Require test-only success and real nonblocking refusal before the
pending flip's acknowledgment.

For the [integrated path](../../graphics/native-render-qualification.md#nvidia-display-baseline),
record both loaded build IDs and check the scanout PCI device (10de:2684).
Limit handoff to one active fixed progressive 3840 × 2160 output with
4400 × 2250 totals and 1188000 kHz pixel clock. Require a drawn
composition without overlay, writeback, modeset or cursor change and
room for its observation. Compare each explicit bound with first active
and the threshold with GPU raster start. Match independent position
stores to the pending submission. Keep the ordinary scheduler as a
control and report how often a hardware wait was actually needed.

#### Timed primary and cursor on .29

On December 29 UTC, qualification builds from `102aa71ec` on the
[verified .29 pair](#clock-and-boot-verification) used the fixed 4K
120 Hz RTX 4090 and Dell control, automatic clocks, desktop applications
open, no load workers. One static shell and a dark SHM window alternated
two equal-area markers. With the ordinary scheduler the client rarely
needs a hardware wait. For overlap only, let the fixture latch up to
30 ms early. Aim three periods past a fresh reference and send motion
4.85 ms before that boundary. Hold each combination separately, then
read the blended checksum immediately after the position store and again
after feedback. The one-shot query changes the head and can serialize
behind an update. Its return time cannot date the sampled image.

| Marker | x = 197, y = 199 | x = 213, y = 199 |
| --- | --- | --- |
| 0 | 2621674435 | 1539691286 |
| 1 | 2945019739 | 1745825678 |

- With the full output request, `20261229T050942.131Z-1500413336`
  sampled only the new image. Even with a separate Vulkan timeline
  delaying the input fence, `20261229T051525.945Z-1051470545` returned
  after the signal every time. Neither establishes the order of motion.
- Change just the primary framebuffer, input fence and transient timing
  properties. In `20261229T051713.597Z-2398819063` all eight queries
  returned **the old marker with the new cursor** before the independent
  fence signaled. All eight held results then matched the new marker with
  that cursor. The deliberately late fences exhausted observation coverage.
  All 100 submissions still completed once.
- With the ordinary render fence, `20261229T051822.030Z-2149167758`
  repeated all eight intermediate and final matches. All 105 submissions
  had one completion and one matching ready image. Each timed raster
  followed the threshold by 7.833 ms within 1 µs. First active followed
  the requested time by 5.835 ms with at most 24.681 µs uncertainty.
  Without the intervening query, `20261229T051907.205Z-1176039276`
  admitted 12 moves over eight primaries including four via x = 205.
  All 36 conflicting requests passed validation and returned busy on
  real submission.
- With the capability check and guarded primary update in `5c91bbe6b`,
  `20261229T052120.117Z-1118174174` used test-only scheduling to place
  eight thresholds 500 µs before a raster and eight 500 µs after it.
  The former caught that raster, the latter its successor. All 16 met
  their client bounds by 2.501 or 5.834 ms with at most 41.120 µs
  uncertainty. All 129 submissions completed once and matched ready
  images. All 24 moves succeeded. Adding an event, a primary assignment
  or a different cursor framebuffer to the next move passed 72 validation
  checks and returned busy 72 times. The transient time always read zero.
  Each batch admitted a valid threshold and both untimed controls and
  rejected expired, distant and unchanged-buffer timed requests.

Only an equivalent fixed composition may use this update. Keep the
prior color program only after acceptance and forget it on color reset
and retirement. Use a full request after a transition, capture, overlay
or direct frame. The [display adapter](../../../desktop/compositor/Sources/CompositorRendererLinux/DRMDisplayDevice.swift)
keeps the cancellable wait on refusal. The earlier latch, delayed fence,
checksum reads during submission and extra atomic requests were confined
to the qualification builds. These checks establish no scheduling gain,
independent cursor image replacement, cancellation after acceptance or
timed motion in other modes.

#### Atomic threshold controls

Candidate 4 adds a transient atomic CRTC property. Zero clears the
constraint. A nonzero value is an absolute GPU timestamp in the image
event's raster domain. Check an uncovered changed
primary on one active progressive 3840 × 2160 output at 120 Hz.
Reject expired, uncertain and more than 9 ms ahead requests during
validation. Test a modeset, VRR, another CRTC and an overlay as negative
controls. Check readback stays zero, test-only leaves the image unchanged
and a later untimed request has no threshold. Verify the requested
threshold against hardware start and the image checksum. Keep the
scheduler's ordinary target independent of this explicit constraint.

For a [production-path check](../../graphics/native-render-qualification.md#nvidia-display-baseline),
use a qualification build of the [held marker fixture](../../../integration-tests/session/Tests/SessionIntegrationTests/SeatTests.swift)
with the static shell and adaptive sync off. Supply the binding's most
recent settled raster to the test.
Wait for a quiet interval between markers. Compare each negative
test-only request with its untimed twin on the same framebuffer.
Include an unchanged framebuffer and a disabled output. Read the
blended checksum before the batch and again after two refreshes.

Alternate untimed controls and explicit requests through
[`commitScanout`](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmOutput.swift).
From a recent image advance the raw raster in 8333333 ns steps to a
boundary several milliseconds ahead. Alternate offsets of −500 µs and
+500 µs. Log the original boundary, requested timestamp, result,
accepted cookie and property readback. Join the cookie on its live
binding to `bitmeadow_image_audit` and `bitmeadow_frames`. Require hardware
start at or after the threshold, the expected raster, readiness before
the original opportunity and the correct held checksum. Separate
property reset, untimed successor behavior and direct evidence of the
window timestamp write. An expired nonzero value also lets later frames
through. Never infer a register write from those frames alone.

NVIDIA's [internal flip request](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/interface/nvkms-api.h#L950-L953)
can block until a GPU timer threshold. The [display channel](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-evo3.c#L3811-L3832)
programs timestamp mode separately from tearing. This establishes an
earliest eligibility mechanism. Candidate 4 supports it through a private
atomic property on the checked path. Exact refresh targeting remains
unproven. Linux 7.3 [atomic flags](https://github.com/torvalds/linux/blob/v7.3/include/uapi/drm/drm_mode.h#L1321-L1331)
exclude legacy flip targets. A queued sequence event requests notification.

Determine the actual NVKMS path before enabling a target. The
[hardware flip path](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-hw-flip.c#L840-L845)
checks each channel's timestamp width and the window channel
[writes both halves](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-evo3.c#L3946-L3948).
[HeadSurface rejects nonzero timestamps](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia-modeset/src/nvkms-headsurface-ioctl.c#L442-L445).
Validate every participating layer before submission. Reject unsupported
paths and out-of-range targets without silently dropping the constraint.

The KAPI chooses a single path for the entire request. Validation of
an inactive head can select a modeset. Reject a timed request that
selects a modeset before conversion. Start with a
single active fixed-refresh primary on the flip path. Exercise test-only
and real requests, then confirm a subsequent untimed flip clears the
threshold. The [cursor channel](../../graphics/native-render-qualification.md#nvidia-display-baseline)
needs separate observations even when an atomic request includes both.
The [bounded primary experiment](../../graphics/native-render-qualification.md#nvidia-display-baseline)
matched the first eligible refresh on one fixed-mode flip. All six
successors cleared the timer. Require untimed references on both sides
of each [threshold sweep](../../graphics/native-render-qualification.md#nvidia-display-baseline)
and independent readiness evidence before
introducing a compositor target API.

Compare a desktop-held update with hardware enforcement of the same
earliest time. Check monotonic-to-GPU conversion error, late fences,
thresholds on both sides of a refresh boundary, multi-plane latching,
fractional video cadence and VRR. No image may appear early or before
its acquire fence. Record the actual retrace when a target slips. Test
superseding input, cursor motion, revocation and teardown during a wait.
Reject a mechanism that introduces another queued frame, delays unrelated
interaction or prevents bounded recovery. Preserve explicit buffer release.

Use [AMD latch detection](https://github.com/torvalds/linux/blob/v7.3/drivers/gpu/drm/amd/display/amdgpu_dm/amdgpu_dm.c#L4258-L4286),
[Intel frame counters](https://github.com/torvalds/linux/blob/v7.3/drivers/gpu/drm/i915/display/intel_vblank.c#L74-L136)
and [Intel firmware flip queues](https://github.com/torvalds/linux/blob/v7.3/drivers/gpu/drm/i915/display/intel_flipq.c#L25-L38)
as implementation references. Require the same physical evidence before
claiming support on another driver.

## Qualified display paths

On December 29 UTC the production code in `c56dbd621` ran on the
[verified .29 pair](#clock-and-boot-verification), kernel 7.3.0-15-generic,
RTX 4090 and Dell S2725QC over HDMI-A-2 at 3840 × 2160, 120 Hz.
Automatic clocks, desktop applications open, no load worker. The desktop
returned to fixed refresh after the trials. Run
`20261229T053828.600Z-3047206802` passed 16 physical session checks.
See the [host matrix](../../graphics/application-render-qualification.md#shared-renderer-matrix)
for application paths and the [scenario inventory](#coverage-by-scenario)
for checks that use virtual devices or earlier binaries.

| Owner and scope | Evidence | Boundary |
| --- | --- | --- |
| DRMDisplayDevice and the display clock | CRTC ABI 1 advertised and qualified on the fixed binding. [Two-sided thresholds and intermediate cursor checksums](#timed-primary-and-cursor-on-29) separate motion from the pending primary. Six isolated positions reproduced three checksums. Ten stationary seconds added no display work | Destination-only motion with an unchanged cursor and equivalent composed primary. Preserve the software wait on other paths. No demonstrated scheduling gain |
| ScanoutRenderer and DrmOutput | Modifier negotiation, direct kitty at scales 1 and 1.75 and under night light. The native client presented 364 frames across the sampling intervals with two checksums. Nine held direct markers repeated three distinct checksums | The [plane rules](direct-scanout.md#plane-eligibility) apply at every transition. No claim for other GPUs or physical capture under a delayed reader |
| Primary and overlay planes | The fullscreen client stayed direct under the panel. 306 bare and 308 covered presentations during the sampling intervals. Six valid bare and five valid covered reads each identified two pictures. The two sets were disjoint | One static cover. No precise image timestamp for the covered frames or evidence for overlay contention |
| Vulkan import and DRM plane color | [Linear video](#video-on-the-primary-plane) matched RGB for all 12 controls. No new overlapping mapping failures or driver assertions | SDR, the measured layouts and flat colors. HDR appearance and decoder layouts remain open |
| DrmOutput variable refresh | The slow fullscreen client passed the off-grid cadence check. The trace marked 1,525 completions across the run as variable refresh | Completion cadence only. No calibrated first-active time on this path |
| Session supervisor, shell and seat | The hotkey changed the visible overlay. Login attached to the delegated session. VT return kept the key window and separately preserved lock. After compositor death the supervisor replaced it, then ended the test session on repeated death. The following desktop inherited no stale color state | Session recovery on one display. [Injected loss and revocation](../desktop-handoff-qualification.md#combined-lifecycle) cover policy and retirement |

Load the seat trace with [the frame inspector](../../../tools/frame-inspector.sql).
Group by process, output, binding generation and submission. All 3,083
primary submissions had one commit, acceptance, completion, feedback
offer and desktop flip. No orphan observation, duplicate, discard or
trace loss was recorded. Of 1,483 matched first-active times, 1,227 were
composed and 256 direct. Every image was ready by that time and feedback
used the matched timestamp. The smallest interval from the upper error
bound to dispatch was 16.344 µs. All 1,596 unsupported observations and
four absent records yielded receipt estimates, including all 471 covered
frames. The nine timed and nine direct markers each matched a ready
image and repeated one checksum per marker on their path.

A controller checksum establishes content only. Thirteen one-shot
CRC queries logged errors. Count valid samples and require a reading on
each side of a comparison. With that requirement enforced in `71b42eb0a`,
`20261229T054253.294Z-1531732347` passed all seven checksum tests. Seven
bare and six covered readings again distinguished two pictures each.
The 12 video comparisons passed again with no new mapping errors.

The optimized renderer and GPU/DRM run
`20261229T053900.537Z-3037538764` passed 399 tests, including import
refusal and cleanup, video readback, plane decoding, device replacement
and Linux client delivery. A virtual device proves ordering and pixels.
Use the [physical trials](../../graphics/render-benchmarking.md#window-frame-timing)
for window timing.

Requalify each new production pair. Leave physical unplug and reconnect,
sleep and wake, the separate recovery boot, disabled vblank on .29,
HDR switching, actual GPU loss, other timings and independent physical
outputs unmeasured on this pair. Retain [earlier attended results](#seat-lane-on-2026-12-24)
under their original configurations. A recovery entry selected on disk
and a temporary-root installation rehearsal do not establish a recovery boot.

### Stock and enhanced NVIDIA 620.85.02

On December 29 UTC the compositor from `fc1c93dfe` ran first with .29,
then with Ubuntu's unmodified 620.85.02 DKMS modules after rollback.
The second revision, `9a498f895`, changed the video fixture, inspector
and documentation only. Both boots used kernel 7.3.0-15-generic, GSP
and userspace 620.85.02, automatic clocks and ordinary desktop load.
The RTX 4090 at 01:00.0 rendered and drove the Dell S2725QC at 3840 ×
2160, 120 Hz. The connector name changed from HDMI-A-2 to HDMI-A-1.
Match the [running modules](#clock-and-boot-verification), PCI device
and monitor across boots. The spare RTX 4070 Ti drove no output.

Enhanced run `20261229T060931.421Z-2689893265` passed all 16 checks.
Each of 3,076 submissions completed once. Of these, 1,478 used matched
image times and 1,598 used receipt estimates. Two matched images had
raw flip dates later than receipt. Classify the image independently of
the flip date with the [frame inspector](../../../tools/frame-inspector.sql).
The final video fixture on .29 (`20261229T061636.115Z-3827124258`)
again matched all 12 direct video checksums to their RGB references.

After rollback the running build IDs and source versions matched both
stock files in `updates/dkms`. Vblank notifications were off by default.
Run `20261229T062003.159Z-2189376115` attached in completion mode with
explicit fences, a 10-bit link and explicit AB30 modifiers. The full
stock run `20261229T062019.575Z-971687699` passed the same 16 checks.

| Stock path | Observation | Limit |
| --- | --- | --- |
| Timing | 3,540 primary completions and 144 cursor flips used receipt time. 3,521 primary dates fell between acceptance and receipt. All raw primary counts were zero | No phase, retrace count, hardware date, image observation or deadline score. One final submission was unresolved in the deliberately killed compositor |
| Client deadlines | All nine timed markers used the software wait. Minimum acceptance and receipt margins were 112 µs and 316 µs. Wayland reported no period, count, clock or rate claim | Completion only. No physical first-active time or independent motion during a hardware wait |
| Direct scanout and overlay | 1,633 direct completions. 372 frames during rotation, two distinct checksums. All nine held markers agreed. Five bare and five covered reads identified two pictures each, with disjoint sets | Matching client colors and verified storage. Kitty needed composition at scales 1 and 1.75 |
| Conversion | Vulkan composed night light and all 12 video controls. Each decoded pixel agreed with the RGB reference within one 8-bit code before output conversion. The link distinguished each neighboring color | Rounding and dithering can change the link checksum. No claim of bit-exact output or stock plane conversion |
| Variable refresh and idle | 1,966 completions in variable mode. The slow fullscreen client passed the off-grid cadence check. A stationary ten-second hold added no presentation | Delivery cadence only |
| Session and handoff | Hotkey, login, VT return, lock preservation and compositor replacement passed. No stale plane color state after teardown. The observer confirmed normal brightness and color on return | One monitor and a normal return to the running desktop |

The trace recorded no data loss. Each completed primary matched one
acceptance, completion, feedback offer and desktop report. The remaining
acceptance was submission 6 in the process terminated by the recovery
test. Keep it unresolved. Fifteen stock and fourteen enhanced CRC queries
logged errors. Both runs had successful reads for every comparison.
No new overlapping mapping errors, driver assertions or Xids appeared.
See [window timing](../../graphics/render-benchmarking.md#window-frame-timing)
for the separate application workload and click endpoints.

After restoring .29 on the same kernel, both running IDs again matched
the signed pair. Vblank was enabled. Run `20261229T063816.385Z-830829069`
at `723fd58e0` selected image timing, plane conversion and the output
curve on HDMI-A-2. Attachment, application timing and click checks passed.

Keep stock with vblank enabled, .29 with vblank disabled, the separate
recovery kernel, HDR, physical hotplug, sleep, real GPU loss and other
display combinations outside these results. Repeat the
[admission checks](#admission-checks) after driver changes.

## Procedure

Run the applicable Collider fixture and GPU suites, then
`collider test session-kms.linux-x86_64`. Select the relevant physical
cases with `collider test session-seat.linux-x86_64 --filter <test>`.
Collider requires the exact lane name to take the display. Use the shipped
session and its normal control, capture, input and trace interfaces.
Coordinate seat use before taking the display. Arrange recovery before unplugging
the last output or suspending. Check which GPU owns the connector and
which devices are reserved for other workloads before selecting a pair.

Start each case from a known visible pattern with a focused input client.
Record an idle interval, exercise the transition with a frame in flight,
then repeat after the output settles. Follow the same surface through
recovery or verify its specified terminal outcome. Check input, frame
feedback, pixels and resource counts before and after. Repeat transitions
until the high-water mark stabilizes and report the actual repetition count.

| Scenario | Evidence required |
| --- | --- |
| Topology | KMS removes and restores outputs, including the last one where supported. Seat hot-unplugs and reconnects at a changed mode and scale. The session survives headless, retires old presentations and accepts input on return. |
| Mixed refresh | Animate and capture on different outputs. Stall one flip. The other output keeps its own cadence, damage and feedback. Move a surface across the boundary and retire both uses. |
| Cursor | On seat, replace an asymmetric cursor, cross differently scaled outputs and force plane rejection. Check hotspot, clipping, fallback and return to the plane with no duplicate image. Verify cursor-inclusive and cursor-free copies separately. |
| DMA-BUF | Exercise supported and rejected format and modifier combinations, including mixed devices where available. Correlate atomic test, real commit, framebuffer creation and GEM retirement. No implicit-sync buffer enters direct scanout. |
| Promotion | On seat, present an opaque fullscreen pattern at integer and fractional scales. Observe zero compositor GPU submissions without capture. Map a popup, animate, hand off the surface and lock. Each transition displays the correct first eligible frame. |
| Capture | Copy a direct frame and a repeated frame with no damage. Scanout stays active. Verify copy pixels, acquire ordering and release only after both copy and scanout retire. Revoke capture under lock and check for stale content. |
| VRR | Record connector support, requested and applied state, flip intervals and modeset outcomes. Test stable fixed refresh after persistent VRR failure in a deterministic fixture and verify actual transitions on capable hardware. |
| Session | Switch VT, pause, suspend and resume with active clients and pending capture. Replace DRM identities in fixtures and exercise available physical recovery paths. Ignore late completions from the old generation. Present fresh content or remain securely locked. |
| Pressure and loss | Repeat connection churn, device loss and shutdown with pending work. Inject deterministic device failure in the backend fixture. Check real recovery where supported. No duplicate completion or leaked descriptor, fence, framebuffer or client owner survives teardown. |

## Presentation failure cases

For each case save `nucomp msg outputs` before, during and after
the transition. Compare its generation, last displayed primary and
cursor assignment, requested and active features, device nodes,
transfer, plane conversion, recent reasons and accepted and presented
counts against the [frame inspector](../../graphics/render-benchmarking.md#frame-inspector).
Use the exact trace for a popup shorter than the observation interval.
A failed proposal must leave the displayed image intact. Treat link
max bpc as an applied limit. Verify actual wire depth independently.

The December 17 virtual KMS controls establish composed presentation
and buffer retirement. Keep the following physical evidence open.
Use hardware with qualified client scanout for promotion under a volume
change, subtitle and floating video. The [resident drag](../../graphics/render-benchmarking.md#physical-window-transition-control)
measured the first composed flips after idle on one output. Match the
first visible movement to input. Measure a same-device and forced split
pair, active link depth and idle power.
NVIDIA scans out a client's buffer only where the
[driver confirms its placement](direct-scanout.md). A virtual flip, a
synthetic direct result and a single render node cannot establish
those physical outcomes.

Run these deterministic cases against the
[presentation contract](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation).
Replay them when an owner, executor, import cache or display path changes.
Start with the owning Swift fixture and a controlled completion order.
Use a wire client for timing and release, GPU readback for pixels and
KMS or seat observations for display claims. Record the first divergence
with its input sequence. A fixture that rejects a commit establishes
recovery behavior only.

The reference review used wlroots `faba98df61` for pending output
state, Smithay `5e6ce1423` for the lifetime of prepared and displayed
buffers, niri `c4a10faf` for the distinction between skipped and unchanged
frames and Umbriel `bfb0d7d2` for callbacks without a commit. Revisit
those choices if a case below exposes a gap in the contract. The source
review establishes no performance ranking.

Trace the output and device generations, allocation, attachment, slot,
scene revision, submission, copy and flip identities. Mark reservation,
first write, last read, release and the evidence for each transition.
Check pixels against distinct numbered patterns, including the previous
front. Use a stable image with small changing markers on a physical seat.

The output fixtures cover reservation and release order, delayed copies,
mixed outcomes, bounded retry, cursor storage and lock acknowledgement.
Run `collider test gpu-drm.linux-x86_64 --filter VirtualDisplayTests`
for the copy into a display without a GPU. On 2026-12-13 with Vulkan
validation, an RTX 4090 and vkms passed pre-submit cancellation, refusal
after GPU and transfer submission, reuse of the spare after completion
and writeback of the replacement. Refusal used withdrawn presentation
authority. Driver rejection, failed fence export and physical cursor
scanout still need device evidence. No performance conclusion follows
from this run.

Run `collider test gpu-drm.linux-x86_64 --filter gpuDRM_lateCopyPinsTheAcceptedAttachment`
for the copy side of case 3. On 2026-12-13 an RTX 4090 with a test
presenter copied the first DMA-BUF after same-surface replacement,
retained it through a second cancelled copy and read the successor
through its own acquire. The DRM ownership tests independently reverse
display and copy completion across two outputs. Physical direct scanout
with a delayed copy and client-observed timeline still needs validation.

Run `collider test gpu-drm.linux-x86_64 --filter gpuDRM_stalledAndRejectedOutputsRecoverStableHandlePixels`
for the repair checks in cases 4 and 5. On 2026-12-13 an RTX 4090
rendered two independent accumulators to one serial test target.
The fast output repaired the changed half. After missing a revision
the stalled output matched a fresh full redraw. The test presenter
then rejected a composition. A copy of the invalid accumulator failed
and both outputs matched a fresh redraw after the next update.
The separate virtual clock fixture controls refresh and flip order.

For cases 6 and 12 run `SurfacePacingTests`, `FrameCallbackVisibilityTests`,
`WaylandProtocolConformanceTests` and `OutputClockTests`. The deterministic
comparison exercises both movement directions, mixed density and repeated
views. The wire fixture separates flip and submission order and tests
refresh versions, a racing deadline, a hidden synthetic capture consumer
and a commit shown only on the secondary. The virtual backend counts
submissions on an idle output and checks the first subsequent change.
Measure CPU cost with many clients and physical VRR cadence separately.
The synthetic consumer gives no evidence of portal authorization.

For cases 7, 13 and 14 use `DrmOutputTests`,
`OutputStateOwnershipTests` and `outputApplicationWaitsForItsOwnerAndRepliesOnce`.
Reject the real ioctl independently of its successful probe. Two VRR
rejections followed by fixed successes should produce three atomic
calls per attempt and one call on the next ordinary fixed frame.
The output owner fixture holds two edits across one virtual flip,
rejects the second allocation and rescans after failure, supersession,
disconnect and unplug. The wire fixture holds both heads through a
deferred reply. The bandwidth fixture uses a synthetic competing plane.
Real overlay contention, driver rejection and physical deadline margins
remain device checks.

On 2026-12-13 `VirtualDisplayTests` on an RTX 4090 and vkms passed a
staged replacement under Vulkan validation. The probe retained the
old binding. The real modeset carried a cleared PRIME buffer, installed
a new active binding without generating feedback, rejected the expired
proposal and accepted another rendered frame.

For case 8 run `DrmColorCursorTests`, `CursorOutputTests`,
`FrameCopySchedulerTests` and `VirtualDisplayTests`. The fixtures cover
plane rejection and return, mixed-scale crossing, lock and unlock,
and a pointer that appears between a copy request and the frame latch.
On 2026-12-13 an RTX 4090 with vkms displayed an oversized translucent
cursor through composition. Writeback matched a copy with exactly one
blend. The cursor-free copy preserved the background and hiding the
cursor restored it on the next frame. Physical cursor-plane rejection
and recovery still need device evidence.

1. **Rejected replacement.** Display A from a two-slot pool. Acquire B
   and separately fail recording, fence export and atomic submission.
   Where submitted, hold B's GPU completion and any copy into a display
   without a GPU.
   Request another frame.
   A must remain untouched and B must wait for its outstanding uses.
   Complete B's uses, retry, then hold the replacing flip. Only after
   that flip can A be written. Repeat with a cursor-only flip in between,
   output removal and a late completion for the old binding.
2. **Cursor storage.** While one cursor image is displayed and another
   pending, request several replacements. Leave both images intact.
   After the flip show the newest authorized image. Exercise an upload
   failure without publishing the unwritten buffer.
3. **Concurrent readers.** Scan out an explicit-sync attachment, start
   a copy and replace the attachment on the same surface. Hold the copy
   past the replacing flip, then reverse the order. Add a second output
   sampling the image, cancel delivery, disconnect and reuse the surface
   identity in separate runs. Check the captured generation and observe
   the release point before and after each completion. Only the final
   reader permits reuse. Check implicit-sync composition and SHM snapshot
   release separately.
4. **Mixed refresh.** Span a 60 Hz and a 144 Hz output in virtual time.
   Change disjoint pixels under a stable surface handle. Schedule the
   outputs individually in both orders, stall one for several revisions
   and then stop the client. The fast output must progress. The other
   must catch up without a further commit. Compare both to full redraws.
5. **Rejected composition.** Render a change, reject presentation, undo
   the change and edit a different region. Check for stale pixels in
   the accumulator, display and copy. Repeat from direct scanout with
   a rejected transition to composition and an unchanged-frame copy.
6. **Timing and protocol versions.** On the mixed pair reverse submission
   and flip order independently. Bind the chosen output twice, then
   repeat without binding it. Expect one `sync_output` per matching
   binding, one timing tuple from that output alone and one outcome per
   request. Delay the other flip, supersede a commit shown only on the
   secondary and unplug the chosen output mid-frame. Check callback
   progress, discarded content and late events. For VRR, version 1
   receives zero refresh. From version 2 report a useful interval or
   zero when unavailable. Only version 3 receives rate flags. Require
   the fastest interval with `variable_rate` and omit the flag when
   another surface drives the cadence. Repeat at fixed refresh.
7. **Atomic rejection.** Compare proposed, tested and submitted states,
   including plane clears, color, VRR, cursor, writeback, fences and
   modeset permission. Reject the test, then reject a real commit after
   test success in a separate run. Reject VRR repeatedly. Verify bounded
   fallback, a valid fixed-refresh image and no lost fence, false
   presentation, stale plane or duplicate capture.
8. **Cursor fallback.** Remove the plane, exceed its image limits and
   reject a combined commit in separate runs. Move across mixed scales,
   switch from direct scanout, hide the pointer, lock and restore the
   plane. Check both old and new bounds, hotspot and visibility on each
   frame. Check cursor-inclusive and cursor-free copies. A cursor-only
   flip must leave outstanding scene and copy obligations intact.
9. **Mixed outcomes.** In one turn submit on one output and block
   acquisition on another. Repeat with an unchanged image, a recording
   failure and a rejected commit on the second output. Stop the client.
   Check independent demand, copy disposition, motion completion, FIFO
   deadlines and wakeups. Only proven unchanged work can settle motion
   against the old front. Require eventual recovery without polling.
10. **First lock frame.** Request lock with an unlocked flip pending.
    Reject the first replacement on one output, including across a VT
    return. Hold every client idle. Verify full repair on retry, no
    premature acknowledgement and no old overlay or copy. Repeat with
    disablement, reconnection and a late flip from the retired binding.
11. **Repeated surface.** Show one commit twice with different clips,
    once through a cached intermediate. Occlude each view separately,
    keep a popup outside its parent's effect and request a copy. Check
    the union of visible pixels, callbacks, actual sampling, suspension,
    zero-copy flags and one feedback result. A copy-only read creates
    no display evidence. Hold the final reader through replacement.
12. **Callback-only progress.** After a settled frame, have a wire client
    request a new callback on every callback with no pixel changes.
    Check one batch per refresh opportunity with zero target acquisitions,
    GPU submissions and atomic commits attributable to the loop. Race a
    timer against a real flip. Check that a first subsequent edit appears,
    a pending feedback request receives no invented presentation and
    wakeups cease on idle, hiding, disconnect or removal. Repeat with
    fixed and variable refresh. Increase the number of waiting surfaces.
    Record CPU time per batch and require one shared wakeup per output
    opportunity regardless of the number of callbacks.
13. **Configuration rollback.** Apply a two-head change over the wire
    with a flip outstanding. Hold retirement in the draining state, then
    complete it. Expect one success after application. Separately fail
    retirement, fail the second attachment, unplug a head, supersede
    the proposal and disconnect the requester. Verify the actual layout,
    advertised heads, overrides, window positions and terminal event.
    Retry reconciliation after failure and check that no rejected edit
    reappears. Distinguish physical removal from a rejected user edit.
14. **Shared bandwidth.** Simulate two modes that work independently
    and fail together with an optional plane. Verify a coherent fallback
    with both modes preserved. Repeat with incompatible explicit layouts
    and with no legal assignment. Check rollback and the old fronts.
    Replay on hardware with [eligible planes](direct-scanout.md#plane-eligibility). Report
    physical bandwidth limits only on hardware that exhibits them.

## Scanout allocation and color

Use a standalone public fixture with a neutral background, primary
patches, a gray ramp and a small slowly moving marker. Keep the same
content and similar brightness between frames. Never use another
application's data as a test pattern. Coordinate display use, isolate
the test session, restore the previous session and stop on unexpected
pixels. Keep suspected cross-application content out of captures and
reports. Do not deliberately replay a known unsafe allocation on a
shared display.

1. In a render-node test, compare pixel values after independent import.
   Check lifetime with Vulkan synchronization and GPU-assisted validation
   in separate runs. Exercise failure and release handling without a
   monitor. In the virtual session check the eligibility decision for
   unknown external storage, format changes, alpha and stalled fences.
2. On physical hardware record GPU, kernel, driver, connector, mode,
   scale, VRR, profile, allocator, usage, memory class where observable,
   per-plane layout, synchronization path and actual KMS state. Start
   with fixed refresh. Use the same device and mode for each pair.
   Verify the **active** framebuffer and plane alongside client feedback
   and compositor decisions. A held attachment can start composed and
   promote later without another client commit.
3. Compare composition with verified promotion of eligible storage.
   Hold a completed image, alternate two separately initialized immutable
   images, then animate with the normal asynchronous pool. Verify the
   held image stays unchanged, the alternating images receive no further
   writes and the animated case reuses buffers. Include windowed launch,
   immediate fullscreen, exit, resize, brief occlusion and return.
   Repeat with explicit syncobj and reservation synchronization where
   available. Record ineligible or fallback cases as composed.
4. Run the [output color checks](drm-color-debugging.md) with the same
   source and display profile across the transition. Compare shader
   conversion, identity scanout where valid and supported plane conversion.
   Verify RGB order, alpha interpretation, neutral balance, range, LUTs,
   matrix and restoration of color state. Record what the observer sees.
   A pre-conversion capture cannot certify panel output. Use independent
   writeback or measurement where available and state its position in
   the pipeline.
5. Record flicker, unrelated pixels, tint, resize correctness and timing
   separately. Count zero-copy and composed presentations, discards,
   missed deadlines and live resources. A clean validation log, stable
   snapshot or a passing session harness alone cannot certify physical
   presentation.

### Linux storage investigation

On Linux 7.3.0-15 and NVIDIA 620.73.04, a 3840 × 2160 HDMI display
at 120 Hz showed unrelated pixels when switching Vulkan-exported
framebuffers. Enforcing GPU completion did not prevent it. Two immutable
chart buffers reproduced the flicker without further writes. The same
chart and motion were stable with GBM rendering and scanout allocations
imported by Vulkan. XR24, pitch 15,360 and modifier `0x300000000606014`
matched. A green cast remained under the test ICC profile with primary
plane conversion. Treat storage and conversion as independent gates.

NVIDIA's [scanout allocator](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia-modeset/kapi/src/nvkms-kapi.c#L821-L838)
requests contiguous video memory. Its [surface validation](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia-modeset/src/nvkms-surface.c#L369-L428)
checks size and address space. An [independent report](https://forums.developer.nvidia.com/t/295314/27)
measured scattered memory.
The [object query](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nv_drm_common_ioctl.h#L331-L342)
returns only the GEM class. The [framebuffer check](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-fb.c#L158-L170)
tests video memory residency. Neither establishes contiguity.

On December 23 the driver's privileged physical address query, run as
root on the RTX 4090, measured the placement of 3840 × 2160 XR24 buffers
in the same modifier:

| Buffer | Blocks of video memory |
| --- | --- |
| Vulkan image exported by the application | 11 |
| GBM, rendering | 2 |
| GBM, rendering and scanout | 1 |
| Window buffers of NVIDIA's EGL and Vulkan, with and without a scanout tranche | 1 |

The unprivileged [context DMA check](direct-scanout.md) refused the first
two and took the third. The driver can scatter a window's buffers when no
block is free, and some applications export their own images, so the check
stays per buffer.

A fullscreen Bitmeadow window then scanned out directly on the 4K 120 Hz
HDMI display (`aWindowsBuffersReachTheScreenUnchanged`). It drew two
pictures in turn. Over 276 counted frames, the display controller's
checksum of what it sent, read ten times, was one picture's or the other's.
Scattered memory was not put on the display again, so nothing here shows
that the checksum catches it.

This display's EDID primaries differ slightly from sRGB and its transfer is
gamma 2.2, so an sRGB window reaches it through the
[logarithmic output table](#logarithmic-output-table).

### NVIDIA plane color qualification

Never encode on an NVIDIA plane. December 20 on the RTX 4090
with 620.73.04, 3840×2160 fixed 120 Hz HDMI, AB30 and the sRGB
gamma 2.2 test ICC profile reproduced the green cast with the original
NVIDIA Full solution. The observer also saw a red/pink tint on returning
to the previous desktop. A normal shader session with explicit plane
bypass restored normal desktop color. The cause of the persistent tint
is unresolved. Do not repeat the Full program on a shared display.

The [driver's tone-mapping table](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-color-pipeline.h#L143)
uses only green and [requires identical channel entries](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L885-L899).
The solver had used that table between the fixed PQ curves as an RGB
encoder. Its reference made the same assumption. Discovery now keeps
that operation available only for bypass. The positive reference test
uses a synthetic chain with a genuine RGB table.

An isolated NVIDIA Lite diagnostic folded the diagonal of the matrix
and both transfer functions into the input RGB table. The observer
saw neutral grays and matching patches. This discarded cross-channel
terms. The test profile's green-to-red coefficient of 0.000188 alone
contributes about 21 ten-bit red codes at pure green after gamma
encoding. A neutral ramp cannot qualify that approximation. The normal
shell's tagged buffers also returned the scene to shader conversion.

Use the [chart procedure](drm-color-debugging.md#physical-color-chart)
with the installed policy. Conversion runs on NVIDIA only through the
[logarithmic output table](#logarithmic-output-table), never through a plane
program that encodes. Keep client buffer storage eligibility independent.

#### Split plane and CRTC conversion

The December 20 check rejected a linear-light split for the gamma
2.2 output before programming hardware. The proposed Lite plane
decodes sRGB with its input RGB table and applies the linear matrix.
The [CRTC output table](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L1102-L1110)
would then encode the result. Read-only DRM enumeration on the active
RTX 4090 CRTC reported 1,024 entries each for `GAMMA_LUT_SIZE` and
`DEGAMMA_LUT_SIZE`. The desktop had a nonzero gamma blob. Property
availability does not establish that the combined commit would work.

For each ten-bit gray and an 18³ RGB grid, compare the following model
with [the final pass](../../../frameworks/rendering/Sources/FrameExecution/OutputColorPipeline.swift)
before dithering. Decode each input code to FP16, truncate matrix
coefficients toward zero to 16 fractional bits, clamp channels to the
unit interval and interpolate linearly between uniformly spaced
16-bit output table entries. Use half a ten-bit code as the limit.
These are modeled errors, not panel measurements.

| Primaries and transfer | Peak gray error | Grays over limit | Peak grid error |
| --- | ---: | ---: | ---: |
| Connected panel EDID, gamma 2.2 | 12.39 | 19 | 12.39 |
| sRGB, gamma 2.2 | 12.39 | 19 | 0.13 |
| Display P3, gamma 2.2 | 12.39 | 19 | 12.39 |
| sRGB, sRGB transfer | 0.26 | 0 | 0.12 |

Even with exact arithmetic and identity primaries, sRGB codes 0, 3
and 12 decode into the first table interval. A linear segment passing
within half a code of the correct outputs at 0 and 12 (0 and 42.38)
can reach at most 11.10 at 3. The required value is 22.57. Changing
the endpoints cannot fix this. Test the whole near-black ramp even
when the coarse grid passes. The EDID matrix also has a negative
blue-to-green coefficient (−0.00682), outside the existing unit-cube
eligibility rule.

The [logarithmic output table](#logarithmic-output-table) below is the
different sampling domain that meets the reference. The evenly sampled
`GAMMA_LUT` and `DEGAMMA_LUT` stay at identity.

#### Logarithmic output table

`GAMMA_LUT` samples linear light evenly. With `NV_CRTC_REGAMMA_TF` at PQ
the driver [selects the hardware's logarithmic table](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-crtc.c)
and passes its 336 PQ samples through `NV_CRTC_REGAMMA_LUT`, so that table
can hold any transfer function with fine steps near black. Fill it so:

- `NV_CRTC_REGAMMA_DIVISOR` is 2. White then falls on a sample, away from
  the end of the range, where the driver's interpolation is inexact.
- Each sample interpolates two neighboring entries. Give both the sample's
  own result instead of evaluating the function at the entry. Where two
  samples share an entry near black, the darker one keeps it.
- The link keeps the top ten bits of sixteen. Add half a ten-bit step.

The plane runs NVIDIA Lite: the source's transfer function in the 32-bit
input table, then the matrix. The negative coefficient needs no exclusion,
since the output clips below zero as the final pass does.

On December 23 a probe held the RTX 4090's 4K 120 Hz HDMI display with
driver 620.73.04 and dithering off. It converted sRGB to the panel's EDID
primaries at gamma 2.2, then found the unconverted color with the same link
checksum. Control pictures one step apart had different checksums, and
equal pictures equal ones.

| Colors | Matched | Peak error in ten-bit steps | Over 0.5 |
| --- | ---: | ---: | ---: |
| 336: grays, primaries and random colors | 336 | 0.75 | 37 |

An exactly rounded result errs by up to 0.5. This proves the controller's
arithmetic, not the panel's appearance.

The hardware cursor blends before the output table, in linear light. With
the table set, a cursor of one color was shown over a plain picture, and its
link checksum found the same color drawn without either. All six cases
showed the predicted code:

| Cursor value | Coverage | Over sRGB code | Predicted | Shown |
| ---: | ---: | ---: | ---: | ---: |
| 10 | 255 | 0 | 234.71 | 235 |
| 55 | 255 | 0 | 509.41 | 509 |
| 128 | 255 | 0 | 747.85 | 748 |
| 200 | 255 | 0 | 916.04 | 916 |
| 0 | 170 | 700 | 421.22 | 421 |
| 60 | 100 | 500 | 642.30 | 642 |

The table's range follows `NV_CRTC_REGAMMA_DIVISOR`. For HDR10 with SDR white
at 203 cd/m² it is 64 times white, the first power of two past 10,000 cd/m².
On December 23 the same probe, with the display left in SDR, sent PQ, sRGB
and linear floating-point colors through that table. Seventy-nine of 81
matched the predicted ten-bit code, and the other two were a step off in at
least one channel:

| Buffer | Plane | Colors | Range |
| --- | --- | ---: | --- |
| BT.2020 PQ, ten bits | Lite: PQ table, multiplier 64 | 30 | to code 1023 |
| sRGB, ten bits | Lite: sRGB table, matrix to BT.2020 | 30 | to white |
| Linear sRGB, FP16 | FP Lite: matrix to BT.2020 | 21 | to 20 times white |

A float buffer's one is the plane's one. With white from 80 to 480 cd/m² the
model stays within about a step, and two steps under 0.02 cd/m².

The compositor uses the table for SDR and HDR10 outputs. The seat lane showed a
fullscreen terminal converted by the display at 1× and 1.75×, and under night
light with a gamma 2.2 profile. While it ran, the output table and the
plane's program were always set together. The observer found the session's
appearance right.

The first session left the next desktop dark. The driver had kept the
plane's decoding table and matrix in `NV_PLANE_DEGAMMA_LUT` and
`NV_PLANE_BLEND_CTM`: it empties them with the pipeline only on a plane that
shows something, and the commit that cleared the pipeline also turned the
plane off. The seat lane now reads every color property of every plane and
CRTC after a session ends, after its compositor is killed twice, and during a
switch with Ctrl+Alt+F-keys. All were neutral.

The [December 25 resize run](../../graphics/native-render-qualification.md#nvidia-display-baseline)
left Niri visibly dark after a logged complete shutdown. On return, all
12 planes and four CRTCs reported neutral NVIDIA color properties with
the plane pipeline capability both off and on. The active CRTC had a
warm gamma ramp and night light was enabled. Switching from 120 to 60 Hz
and back preserved the ramp and the dark appearance. The cause remains
open. Check the receiving desktop's ramp and link output before and after
handoff, and capture the state immediately after clearing while Bitmeadow
still owns the device. Neutral properties alone cannot qualify the image.

#### Gamma rewrite after handoff

The [first patched clock run](../../graphics/native-render-qualification.md#nvidia-display-baseline)
on 620.85.02 reproduced the dark output after normal shutdown. The
observer saw normal brightness before the switch and dark colors on
return. Both readings of CRTC 200 had the same gamma table bytes, no
degamma table and no color matrix. The NVIDIA primary plane reported
no decoding table or blend matrix after return.

With Niri still active, temporarily changing Noctalia's scheduled 4000 K
to 4100 K changed the gamma table. Clearing the override restored the
original table bytes. The observer confirmed normal brightness again.
Keep this as a recovery test. A successful handoff must restore the
appearance without requiring the receiving desktop to change its ramp.

On 620.85.02 a CRTC color change can rebuild both the
[plane input table](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L1544-L1607)
and the [output table](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L2811-L2848).
The recovery does not distinguish them. Trace the requested blobs,
cached table surfaces and NVKMS enable and change flags through plane
disable, cleanup while disabled, first reattach and gamma rewrite.
Check whether [plane disable](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L1792-L1812)
skips the invalidation needed before a cached surface is reused.

The [second DRM candidate](https://github.com/bitmeadowhq/open-gpu-kernel-modules/commit/089c289)
addresses a specific stale-cache path. Detached property edits skip the
layer update. [State duplication](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L2351-L2376)
keeps the derived surfaces while clearing the transaction's change flags.
Reattachment now rebuilds the input and tone-mapping tables from the
current properties or explicitly disables them. Continuous bindings can
retain unchanged tables. The focused decision tests and signed replacement
rehearsal passed.

The [default-on repeat](../../graphics/native-render-qualification.md#nvidia-display-baseline)
passed the normal shutdown handoff. During the fixture primary plane 64
selected pipeline 125 and CRTC 200 used the NVIDIA output table. On
return to Niri three atomic checks discarded a stale input table on
that plane and CRTC. These checks can include test-only requests.
The active plane returned to bypass, the NVIDIA output table cleared
and Niri's gamma table matched its pre-run contents. The observer
confirmed normal brightness without a gamma rewrite or mode change.
The mapping and stack unwind warnings recurred at session entry.

Verify the new build ID and repeat the same fixed-rate resize fixture.
Record the first return to the receiving desktop before adjusting gamma.
Check the kernel log for `reattach check discarded stale ILUT` on the
receiving plane. This records an atomic check, which can be test-only.
Require a successful commit and correct appearance. Also check a retained
non-neutral table, a changed table while detached and a move between
controllers. A normal return without a diagnostic cannot establish which
path caused the previous failure.

Still open:

- A switch to another session that something else starts, such as
  `loginctl activate`, leaves the output table set meanwhile. logind revokes
  the device first.
- A link below ten bits. The driver does not report the link's depth, and
  reduces deeper frames itself.
- An HDR10 output on NVIDIA in a session, and its appearance. The connected
  monitor accepts the signal without HDR contrast or brightness.
- A session whose processes are all killed at once clears nothing. The next
  Bitmeadow session does. Another desktop shows through what was left.

#### Video on the primary plane

On December 23 a probe on the same RTX 4090 and driver, in SDR with dithering
off, showed flat `NV12` and `P010` samples through the pipeline's `FMT_CTM`.
A checksum of a flat color is linear in the color's bits, so a few known
colors decode any other's checksum into the codes on the link.

| Chain | Result |
| --- | --- |
| Declared matrix alone, 12 combinations of format, matrix and range | Each channel is the expected ten-bit code |
| Gray ramp at full range | Exact |
| Followed by a table, a matrix and the output table | The codes R'G'B' gives, in all 12 |
| `FMT_CTM` bypassed, or no pipeline | Wrong colors: the driver's own decoding |

The matrix takes Cr, Y' and Cb in the channels of R, G and B, each over the
number of codes. The seat lane then compared video with R'G'B' in a session,
where both went to the display directly and gave one checksum in all 12
combinations.

On the [December 29 pair](#qualified-display-paths), direct checksums
alone missed a failure. In `20261229T052305.360Z-3798445103` the driver
reported 12 overlapping DMA mappings and assertions despite matching RGB.
Two composed controls reproduced the errors. Separate allocations avoided
them. Querying the explicit linear image before binding in
`20261229T053653.780Z-1234796202` showed why. At 3840 × 2160 the NV12
and P010 luma pixels ended at 8,294,400 and 16,588,800 bytes. Vulkan
mapped 8,323,072 and 16,646,144 respectively. Chroma at the end of the
pixels overlapped those mappings.

The [importer](../../../backends/vulkan/Sources/RendererVulkan/BitmeadowVulkanDmaBuf.swift)
checks both mapped ranges before binding a shared linear video image.
The [seat client](../../../integration-tests/session/Tests/SessionIntegrationTests/VideoWindow.swift)
places chroma after the last 64 KiB luma page on this control. Require
NV12 and P010, BT.601, BT.709 and BT.2020 at full and limited range to
match their RGB equivalents and differ from the neighboring color. Inspect
the kernel log too. The negative contiguous-memory test at device open
can report a refused scattered allocation. Check separately for mapping
overlap, assertions, Xid and flip timeouts.

The link's checksum changes every frame while the driver dithers, even over
a still picture. Compare the blended planes' checksum there, or turn
dithering off.

Still open: where the plane places chroma, block-linear buffers from a video
decoder, and video on the overlay plane.

#### Overlay plane

On December 23 a probe on the same RTX 4090 and driver, with the display at
4K 60 Hz and left in SDR, compared overlay pictures with the same pictures on
the primary plane by link checksum.

| Property | Result |
| --- | --- |
| Order | Above the primary, below the cursor. The driver exposes no `zpos` |
| Placement | Exact at odd offsets, from 64×64 down to 1×1, no modeset |
| Premultiplied blending | Within a ten-bit step in all 14 cases |
| Where it blends | Before the output table: in linear light while it is set |
| Overlay and plane color | Each plane converts with its own chain |
| 4K FP16 overlay, also with VRR | Accepted by a test commit |
| Past the display's edge | Accepted by a test commit |
| Any scaling | Refused with `EINVAL` |
| 60 flips of the overlay alone | 16.68 ms on average, none more than 17.22 ms apart |
| 60 flips turning it on and off | 16.67 ms on average, one interval of 33.30 ms |

The scaling refusal matches the open driver source for 620.73.04. NVKMS
validates plane scaling against per-window limits, and
`EvoParseCapabilityNotifierC5C6Common` leaves those limits at zero on a chip
that can scale a whole head. The card's own capability flags were not read.

The display returned to neutral. Hardware blending does not match the
working space's: over grays, half-covering white differs by up to 26 of 255
steps and half-covering black by 6.

The session then showed a panel over a fullscreen window that alternates
two buffers, on the same display at 4K. The window stayed on the primary
plane in every sample and presented 201 frames in 2.5 s, against 224
without the panel. The link carried two checksums, one for each buffer, and
neither matched the uncovered window's. Repeat it with the
`aPanelOverAFullscreenWindowLeavesItOnItsPlane` seat test.

Open: 4K 120 Hz, a real full-size overlay under contention, VRR cadence
while an overlay appears, and a mode change refused because of another
output's overlay.

### Linux qualification on 2026-12-16

On the same RTX 4090, the DRM lane at `f415a334` passed 17 renderer
and 43 Linux host tests. These include virtual KMS writeback against
the color reference, Graphite readback and a second import for both
ARGB8888 and ABGR16161616F, client pixels, held releases, scaling,
range changes and teardown. The application and shell graphs reach
the system GBM binding. Android Vulkan and standalone BitmeadowGPU
do not. The Linux SDK release and consumer checks passed.

Run `GbmRenderTargetTests` in the DRM lane to check that replaced targets
release their descriptors. It reports no times. On the shared desktop,
run `20261217T004956.076Z-1094107791` of an earlier version measured
33,423,360 bytes per 4K ARGB8888 allocation and 8,847,360 at 1080p.
Three 4K slots account for 100,270,080 bytes of DMA-BUF storage.
Count imported memory once. This excludes intermediate images and
storage retained by GPU submissions or other processes. The first
three 4K allocations including import took 488–594 µs each, then
329–335 µs after cycling through 1080p. The matching offscreen Vulkan
exports took 179–259 µs and 65–73 µs respectively. These are offscreen
creation costs, not a cost on the physical display.

The physical terminal checks passed at 1× and 1.75×. With an independent
application built from the Linux SDK slice, the Bitmeadow compositor
reported `surface:unverifiedStorage` and used the shader under the
sRGB gamma 2.2 test profile. At scale 1.5 the root declared 800 × 600,
2560 × 1440 and 800 × 600 logical regions for the matching viewports.
The shell and application used GBM. All 16 fullscreen hardware samples
were AB30, pitch 15,360 and modifier `0x300000000606014`. The observer
saw stable motion with normal colors. The client submitted 627 fullscreen
attachments with explicit synchronization and no discards. Across ten
one-second samples the compositor presented 541 more frames with no
increment in its missed deadline counter. Median client interval was
16.67 ms at a fixed 120 Hz. Check acquisition and latch timing separately
from compositor deadline counters before claiming full-rate composition.

On Niri with reservation synchronization the same application entered
fullscreen and returned to its window. KMS changed from AB30 to XR24.
Feedback recorded 1,405 zero-copy and 484 composed presentations, zero
discards. The 1,404 consecutive zero-copy intervals had median 8.333 ms,
p95 8.418 ms, p99 8.480 ms and maximum 8.566 ms. The observer reported
stable motion and normal colors. This qualifies that device and allocation.
It does not establish the cause of the earlier cast or validate NVIDIA
plane conversion, other drivers or physical HDR.

The published SDK 0.24.0
passed [clean consumer checks](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49946042318)
and [independent builds](https://github.com/bitmeadowhq/bitmeadow-sdk/actions/runs/49948499503).
Repeating the physical checks with that SDK gave 631 fullscreen attachments
on Bitmeadow with two GBM buffers and a median interval of 16.668 ms. All 16
hardware samples were AB30. Niri recorded 1,407 zero-copy and 496 composed
presentations with a median direct interval of 8.333 ms. Neither run
discarded frames. The observer saw normal colors and no corruption in both.

On Bitmeadow alone the observer saw a brief shift down and right on fullscreen
entry. The client answered the single fullscreen configure in 8.7 ms.
The compositor stayed in composition throughout the resize and snapshot
fade. A 4K virtual recording at 1.5× showed the live image enlarged and
cropped until the spring settled. The backing used buffer pixels as
logical bounds. With the committed surface extent and the spring starting
around the old content rectangle, the same recording stayed centered.
Run `gpuDRM_fullscreenMotionKeepsFractionalContentCentered` to verify the
mark in the snapshot and live image during the transition.

### Fullscreen pacing on the same display

At fixed 120 Hz the client targeted the next refresh, but its acquire
became ready a median 0.53 ms before it. The compositor reserved a median
2.19 ms. The resulting 60 FPS counted no compositor misses because the
output had already selected a later target. Compare requested timestamps,
acquire readiness, the selected target and presentation together.

In short physical runs with the published client, completing callbacks at
accepted submission yielded 96 FPS. Issuing them before rendering at the
latch yielded 85 FPS and would grant opportunities even on rejected work.
Keep submission as the boundary. Starting immediately inside the wake-up
margin when the measured cost fits raised throughput to 117 FPS. With
adaptive sync, submission pacing raised throughput from 78 to 115 FPS.
The client still targeted an occupied refresh on early callbacks.
Check the SDK's target against actual presentation as well as counting
flips. The compositor must never infer a release from a callback.

The staged SDK reserves the flip following the callback once, even if
drawing crosses that refresh. The two fixed-rate checks averaged 107 and
115 FPS with zero discards. These are functional observations under
concurrent build or benchmark activity. They establish progress beyond
every other refresh, without establishing sustained 120 FPS. In the
second run, excluding the first 60 and last 10 fullscreen presentations,
781 intervals had median 8.334 ms, p95 8.470 ms and p99 16.801 ms.
32 of 782 presentations missed the client target by over half a refresh.
The compositor's missed deadline counter stayed flat during sampling.
Keep checking the slow intervals against both clocks.

### Reusing retired DMA-BUF imports

On the RTX 4090 at 3840 × 2160, scale 1.5, SDK 0.25.0 alternated two
buffers. Compare the turn that observes acquire readiness with the
following latch. With short-lived diagnostics around content servicing
and GPU retirement, the median time in these stages fell from 0.473 and
0.114 ms to 0.077 and 0.010 ms respectively. The renderer reused the
Vulkan import after retirement. The output still composed every frame.

| Fixed 120 Hz, settled fullscreen | FPS | p95 interval | p99 interval | Late client targets |
|---|---:|---:|---:|---:|
| Import per attachment | 113.4 | 16.507 ms | 16.793 ms | 44/771 |
| Reuse retired storage | 119.7 | 8.429 ms | 8.468 ms | 2/823 |

Both samples use the exclusions above. Each had zero discards and zero
missed output targets. Both remaining long intervals followed
commits taking over 1.3 ms from latch, against a median 0.264 ms. The
next buffer became ready inside the updated cost estimate. Keep the
measured deadline reserve. The windowed segments averaged 120 FPS.
These short shared-desktop observations do not qualify sustained load.

With compositor diagnostics removed, fixed refresh again averaged
119.7 FPS over 819 intervals (p99 8.461 ms, two late client targets).
Adaptive refresh averaged 119.8 FPS over 823 intervals (p99 8.479 ms).
The output deadline counter increased by one during adaptive sampling
and stayed flat at fixed refresh. Both runs composed with zero discards.

Run `gpuDRM_stalledAndRejectedOutputsRecoverStableHandlePixels` with
Vulkan validation. Repaint retired storage with fresh pixels and an
independent acquire. Check partial damage against the preceding frame
and compare copies from the stalled, active and newly attached outputs.

### Wayland phase sweep at 120 Hz

The physical timing fixture must paint **one constant color**, including
its first commit and warmup. Write every requested row again, report
damage and wait for that commit's presentation feedback and buffer
release. Vary pixels only on virtual KMS when verifying a capture.
The earlier full-window blue-channel alternation visibly flickered even
at nearly equal brightness. Do not repeat that stimulus on a display.

Run `20261217T033258.276Z-300550795` (key `7b2c83e81c10`) exercised
`commitPhasesOnTheOwnDisplay` before the color correction and queue
changes. The RTX 4090 drove 3840 × 2160 at 120 Hz. Both sessions returned
to the original desktop. The unkeyed case presented 500 frames with one
missed target. The keyed case presented 500 with none. The user observed
rapid dark gray and blue alternation consistent with the test colors.
No desktop pixels were captured. The constant-color version passed the
virtual full and partial redraw sweeps in run
`20261217T033459.539Z-928091073`. On December 20 the user watched it on
the physical output and saw solid gray windows with no flicker.
These timings predate automatic clocks. The [December 20 run](../../graphics/native-render-qualification.md#sustained-full-image-commits-on-automatic-clocks)
missed 179 and 274 of 500 on the same output. The sweep now takes 1,000
commits from each of three clients: one repaints the whole image, one
repaints 64 rows and one [shares images the GPU drew](../../graphics/native-render-qualification.md#sustained-full-image-commits-on-automatic-clocks).

| Elapsed time in ms | Median | p95 | p99 |
|---|---:|---:|---:|
| Unkeyed commit to presentation | 9.972 | 15.698 | 17.779 |
| Synthetic key to press receipt | 0.204 | 0.340 | 0.414 |
| Intentional client delay after the key | 4.053 | 7.734 | 8.064 |
| Injection to feedback timestamp including delay | 16.494 | 24.844 | 24.949 |
| Keyed commit to presentation | 9.270 | 12.917 | 15.804 |
| Keyed scheduled time to composition start | 0.089 | 0.229 | 0.277 |
| Keyed start to ready | 2.244 | 2.430 | 2.540 |
| Keyed ready to presentation | 1.340 | 2.502 | 5.859 |

Use nearest ranks over 500 samples per column and match composition by
output and presentation timestamp. The client sweeps 25 phases across
the refresh period and rewrites 4K SHM before committing. Removing each
measured sleep from its paired elapsed time gives 15.238 ms median and
21.854 ms p99. It cannot simulate scheduling without the sleep. Neither
series measures input to light. The feedback and control clocks include
host and display waits and do not isolate GPU execution.

## Display composition scenarios

Apply the [display measurements](../../graphics/render-benchmarking.md#display-work)
to the following cases. Use numbered, independently changing patterns
for every contributor. Check the scene before output conversion and
the displayed result separately. Where available, use DRM writeback
against the output color reference. Confirm the same plane assignment
with instrumentation removed. Report any assignment changed by writeback.
Keep physical pixel evidence open if only the compositor copy was checked.

1. **Reusable imports.** Rotate three explicit-sync buffers through
   fullscreen, overlay, windowed display and capture. Repaint all three
   with new contents. Delay a copy beyond a replacing flip, then reverse
   completion order. Confirm fresh pixels and no release before the last
   reader. Repeat on two outputs and check cold allocations after eviction.
   Open and close a popup briefly, then keep it open. Compare tranche
   updates, retiring pools and time to regain scanout. Remove device
   support and verify immediate withdrawal of the invalid layouts.
   On a driver with qualified client scanout, count one
   `display.client_framebuffer` span per buffer object while it lives.
   Compare time to useful scanout when the framebuffer is made at the
   buffer's first qualifying attachment and, as now, at its first offer.
   Both stay open on the RTX 4090.
2. **Idle clients.** Stop commits after displaying distinct SHM and
   DMA-BUF images. Replace the rendering context with an independent
   animation and capture pending. Uncover a hidden window afterward.
   Check the original pixels, focus and connection identities without a
   redraw. Record device loss separately. Exercise missing storage, a
   missing completion and a lock arriving mid-recovery in fixtures.
   `RendererRecoveryTests`, `DeviceLossTests` and `RenderStallTests` do
   so on the RTX 4090 through Graphite's context fault and a test Vulkan
   layer. A real loss stays open: nothing on a GPU that drives the
   user's display may hang it, and Vulkan leaves the memory a lost device
   exported undefined, which only a real loss shows.
3. **Plane transitions.** Show a volume indicator and a notification
   over a fullscreen game. Repeat with a borderless window, a covering
   child, subtitles, floating video, a translucent edge and a backdrop.
   Check stacking, exposed background, crop, scale, cursor, capture and VRR at every
   transition. Repeat with night light, changed profiles and HDR where
   available. Force a shared-plane conflict, exhaustion and real commit
   rejection after a successful test in fixtures. Verify removal of
   every obsolete plane on fallback, lock and output replacement.
4. **Power.** Fix brightness, mode, cooling and measurement boundary.
   After ten seconds idle, move only the hardware cursor over a static
   client. Follow with a drag, a shortcut starting motion, scrolling and
   sustained animation. Repeat each interaction directly from idle.
   Add direct scanout, capture and unexpected plane rejection. Record
   the first frame, whole-task energy and return to idle after each case.
   Repeat on battery where supported.

### Fullscreen video and edge reveal

Start with a fullscreen video fixture carrying a frame counter and
audio time reference. Compare the same playback interval with and
without a transient layer at the top or bottom edge. Use a layer-shell
fixture during display composition. Repeat with a browser and a native
player as the [bar](../shell/shell-bar-and-widgets-plan.md#reveal-over-fullscreen)
and [dock](../shell/shell-window-navigation-plan.md#phase-1--dock) land.
Open a menu, cross into it, dismiss it and move away. Repeat with an
active second output and at fractional scale.

Trace client size, fullscreen state, keyboard focus, video timestamps,
audio progress and actual flips through reveal, steady display and
dismissal. Require uninterrupted playback, no additional missed video
deadlines or audio drift against the control and no stale frame or
color jump. Compare uncovered pixels on SDR and supported HDR outputs.
Check video cadence separately from the shell animation under VRR.

Begin with eligible direct scanout. Confirm the hidden trigger costs
no plane or composition work. Check a compatible hardware overlay,
then force composition with a backdrop blur or rejected plane. Verify
the first frame of each transition and prompt return to direct scanout
once eligible. Report unsupported plane combinations separately.

## GPU placement

The GPU that drives a display renders for it; Bitmeadow never renders on
one GPU for another's display. Record the render node and the GPU that
drives each connector in every run, and confirm they match. On a machine
with two GPUs, start a session that names the other GPU's render node,
with and without the display device: it must exit before taking the seat
with an error naming the GPU that drives the display. With a display on
each of two GPUs, the session log names every display device with the GPU
that renders for it, and both GPUs render. Open, drag across both
displays, span and close windows that show SHM, linear DMA-BUF and tiled
DMA-BUF buffers. Each GPU imports and uploads only what its own displays
show, every buffer goes back to its client once, and the session's open
descriptors and GPU memory return to their baseline. A GPU without a
connected display stays idle, and the log names it. For vkms, also
record the host desktop's GPU and activity. Both workloads can compete
for the same link even on separate seats.

Multi-GPU sessions check their correctness without a laptop, from four
kinds of evidence. A virtual or emulated display judges correctness
only; measure on the physical displays each GPU drives.

| Evidence | Stands in for |
| --- | --- |
| Synthetic device lists in `DisplayTopologyTests` | Every placement of displays on GPUs, for discovery and its refusals |
| vkms devices in the KMS tier | A display device without a GPU, such as a dock, its connectors arriving and leaving, and a device closing while its displays are off |
| Two Vulkan devices on one GPU in the `gpu-drm` lane's `TwoRendererTests`, one narrowed to linear layouts and reached through another path | Two GPUs that share only buffers, one refusing the other's tiled layouts as a discrete GPU refuses an integrated GPU's, and a GPU that leaves, is lost, sleeps or arrives |
| Output topology fixtures with an `eDP-1` output | The panel under a lid, which vkms cannot name |

These cases stay open until hardware runs them:

- With a display emulator plug on a second GPU, pulling it leaves no
  compositor descriptor on that GPU's nodes, and plugging it back lights
  the display while every output animates. Open descriptors and GPU
  memory return to their baseline.
- On a hybrid laptop, the discrete GPU's `power/runtime_status` reaches
  `suspended` once its last display leaves or the lid turns its panel
  off, and a display connecting wakes it. Record whether its driver
  reports a hotplug while asleep, and what staying awake for it costs.
- An integrated GPU of another vendor renders the panel while the
  discrete GPU drives an external monitor. Windows and games rendering
  on either GPU move between them without going blank.
- Closing the lid with an external monitor on either GPU disables the
  panel, and opening it restores the panel.
- A DisplayLink dock lights beside the panel.
- Drag, keyboard-move and workspace-move an idle and an animating window
  of each client stack between two GPUs' outputs: Bitmeadow's own, Mesa
  Vulkan and EGL, NVIDIA, Chromium, Firefox, Xwayland's glamor and a game
  rendering on the discrete GPU. No window goes blank, a move carries at
  most one image, and steady state carries none and refuses no import.
  Measure the client's added copy and the carried image's delay on both
  displays.
- An external GPU leaves and returns while every output animates. The
  other outputs miss no flip the removal causes.

## Evidence record

Record runtime and test digests, scenario, tier, run identifier, kernel,
driver, display and render devices, seat provider, connector and mode,
modifier, refresh and scale, synchronization path and negotiated features.
Correlate scene revision, output generation, submission, page flip,
presentation outcome and final buffer release. Retain redacted traces,
pixel comparisons, deadline counts, resource deltas and recovery outcome.

Mark each result passed, failed or unobserved with the exact missing
capability. An unsupported feature's explicit rejection can pass its
negative case. Its positive hardware case stays open. Repeat affected rows
after changes to the renderer, protocol endpoint, shell, driver or package
cohort. A prior run cannot qualify different binaries.

### Coverage by scenario

The fixtures run in the headless, GPU, virtual KMS and seat lanes and judge
order, counts and pixels. The physical column names what one RTX 4090 with one
4K 120 Hz HDMI display has shown. Repeat a row before a claim about a release
with other binaries. The [seat lane](#seat-lane-on-2026-12-24) ran whole on
December 24. Use the [December 29 matrix](#qualified-display-paths) for
the paths repeated on the replacement pair.

| Scenario | Fixtures | Physical display | Unobserved, and what is missing |
| --- | --- | --- | --- |
| Topology | Passed: `OutputsTests` take away one of two displays and the only one, while a window draws and under a lock. The key window keeps the keyboard throughout. `OutputTopologyTests` retire a frame in flight | Mode changes on December 16. [The only display unplugged and back](#unplugging-and-sleep-on-2026-12-24) | Returning at another mode and scale: another display to plug in |
| Mixed refresh | Passed: `OutputClockTests`, `SurfacePacingTests` and two vkms devices in `OutputsTests` | None | All of it: a second display |
| Cursor | Passed: `DrmColorCursorTests`, `CursorOutputTests` and `FrameCopySchedulerTests` cover refusal, return to the plane, scales and copies | Motion on December 21 | A refusal by the real driver: none has occurred. Crossing scales: a second display |
| DMA-BUF | Passed: `DmabufLayoutValidatorTests`, `DmabufImportTests`, `DrmClientScanoutTests` and `ScanoutRendererTests`. An implicitly synchronized buffer never reaches the plane | [Placement in memory](#linux-storage-investigation) and a window's own buffers on December 23 | Buffers from another vendor's GPU: such a GPU |
| Promotion | Passed: `ScanoutRendererTests` play the display for offers, refusals, covers and copies | Fullscreen windows, a [covered window](#overlay-plane) and [video](#video-on-the-primary-plane) on December 23 | 4K 120 Hz with the overlay under contention |
| Capture | Passed: `ExtImageCopyCaptureTests`, `ExternalImageDmaBufTests` and `ScanoutRendererTests`. A copy asked for under a lock never holds an earlier scene | None | A copy that outlasts the replacing flip of a directly shown buffer |
| VRR | Passed: `DrmOutputPolicyTests` and `DrmOutputTests`, with refusal and the return to fixed refresh | Requested, applied and off-grid intervals on December 16 | A refusal by the real driver: none has occurred. Cadence while a cover appears |
| Session | Passed: `OutputTopologyTests` and `SeatInputTests` pause and return. `TwoRendererTests` replace a display device during a pause, and return before the system reports that one went | Switching away and back, also [while locked](#seat-lane-on-2026-12-24). [Sleep and wake](#unplugging-and-sleep-on-2026-12-24) | Sleep while locked: nothing locks the session before it yet |
| Pressure and loss | Passed: `DeviceLossTests`, `RendererRecoveryTests`, `RenderStallTests` and `CombinedLifecycleTests` inject each failure and compare descriptors | None | A real device loss: nothing may hang the GPU that drives the user's display |

### Presentation checks on 2026-12-13

At `73b41672` the virtual and physical runs used the same runtime
and session tests (SHA-256 prefixes `b99cb179827b` and `1674e8d08c0c`).
The RTX 4090 ran NVIDIA 620.73.04 on Linux 7.3.0-15-generic.
Each case ran once per selected argument under normal desktop load.

- Virtual KMS run `20261213T221053.074Z-967739483` passed all 59
  applicable tests. Ten physical tests were excluded. The cases include
  PRIME, capture, cursor tracking during a drag, output removal under
  lock, independent output timing and fractional-scale transitions.
- Physical run `20261213T221202.344Z-1248701116` passed six tests
  across seven logind sessions on one HDMI display at 3840 × 2160 and
  120 Hz. Rendering and scanout used the same GPU with explicit render
  fences, AB30, a ten-bit link and modifier `0x300000000606014`.
  The window move and resize sequence met its pacing checks. In the VRR
  case the slow fullscreen client's median interval fell more than
  1.5 ms from the nearest multiple of the fixed refresh interval.
- Fullscreen kitty at 1× and 1.75× required composition for color
  conversion. With the test sRGB profile and 3000 K night light the
  primary plane converted the image and direct scanout succeeded.
  These cases leave native application scanout open.
- On VT switch the atomic disable returned `EACCES`. The presenter
  retained the scanout owners, stopped presenting while away and
  reattached on return. Presentation resumed and the focused window
  received input. The original desktop was active after the run.
  The test unit reported exit 143 on stop after the compositor logged
  shutdown and DRM release. No test session remained.

Physical cursor rejection, a locked VT transition, mixed displays,
hotplug, delayed direct copies and sustained resource counts remain
open. Repeat the affected cases on hardware that exercises those paths.

### Presentation checks on 2026-12-14

At `f9bd21b5` physical run `20261215T002952.764Z-4018455784` used the
RTX 4090, NVIDIA 620.73.04 and one 3840 × 2160 display at 120 Hz.
The six selected tests passed across seven sessions. They covered moves
and resizes, VT focus recovery, output attachment, fullscreen kitty at
1× and 1.75×, primary-plane color conversion under night light and
variable refresh. A virtual session suite was also inspecting a recording.
The original desktop resumed and no test login remained.

At `a808fce9` run `20261215T003244.568Z-4099458966` passed all 57 GPU
and DRM tests and 59 applicable virtual KMS tests. The session suite
skipped ten physical cases and the Windows Graphite case.

On the original VT pause the atomic disable returned
`EACCES` and the presenter retained the output. The display reattached
and keyboard input resumed. During teardown the renderer logged two
attempts to drain a pending flip. The kernel reported one NVIDIA DRM
flip event timeout on head 0 at 00:30:56 UTC on December 15, about
three seconds after the session stop request. The driver waited for the
head's pending flip list to empty, then drained it on timeout. The kernel
logged a warning 138 microseconds later in the flip callback at
`nvidia-drm-crtc.h:371`, where the 620.73.04 driver found no queued
flip. This is consistent with a late event. The journal does not identify
which display commit produced it. The unit exited with status 143.
The session log lacks a completed shutdown and DRM release.
No NVIDIA Xid appeared during this boot through the check.

Two exclusive VT runs on the same display at `a0b36151` passed the
retirement check. Temporary tracing recorded monotonic timestamps for
atomic submission and return, flip dispatch, retirement and device close.
Compare them with `journalctl -b -o short-monotonic`. Count executed
sessions only. Both kept the focused window and delivered keyboard input
after resume.

| Run | Shutdown entry to final flip dispatch | Blocking disable | Shutdown entry to DRM close |
| --- | ---: | ---: | ---: |
| `20261215T031641.719Z-2871338593` | 6.37 ms | 26.22 ms | 34.69 ms |
| `20261215T031714.162Z-4108631597` | 0.83 ms | 27.87 ms | 31.95 ms |

On both pauses `drmIsMaster` returned zero before disable validation
failed with `EACCES`. On resume the compositor held DRM master again,
disabled the retained output and reattached it. At shutdown it still
held master, drained the pending flip on CRTC 200 before submitting
the disable, completed teardown and closed the primary node. Neither
run produced a kernel warning, flip timeout or Xid. Both units exited
with status 143, so that status alone cannot diagnose a failed disable.

The original timeout remains unexplained. Tracing changes timing.
If it recurs, capture the blocked thread's kernel stack and match the
atomic ioctl to its caller and the session stop. The compositor and
supervisor each allow one second for shutdown, so a synchronous driver
wait can outlast both. Require completed retirement or documented
release on device close without a flip timeout. A functional pass alone
cannot establish that.

### Presentation checks on 2026-12-16

At `8e1edbdf` physical run `20261216T214248.046Z-10304063` used a
temporary observer and an external SDK 0.20.0 client. The RTX 4090
drove one 3840 × 2160 HDMI output at 1.5×. Keep one continuously
drawing client mapped, switch modes through output management, enter
fullscreen, vary the client's work, then exit fullscreen. Record
presentation feedback alongside the control socket's frame events and
sample the output's VRR, direct scanout and deadline counters.

The three settled three-second windows at 120, 60 and 120 Hz produced
360, 180 and 360 client presentations respectively. Their median
intervals were 8.33, 16.67 and 8.33 ms. Fullscreen activated VRR with
composition. The client saw neither rate flag on version 3 feedback.
Over six seconds of changing work, all 284 intervals between 285
presentations differed by more than 0.5 ms from the nearest multiple of
8.333 ms. Median and p95 were 15.95 and 36.76 ms. The output counted
32 more missed deadlines. No client feedback was discarded. Exiting
fullscreen restored fixed-rate feedback. This qualifies compositor
behavior on one output. The older client still submitted commit timers
on a nominal grid. Repeat with the updated Wayland client to measure
the effect of removing those predictions.

The original desktop resumed at 120 Hz. The test unit reported exit 143
during stop. No test login remained, and the kernel logged no NVIDIA
Xid or DRM flip timeout during the run or the following 30 seconds.

Run `20261216T215441.229Z-726756360` repeated the fullscreen transition
and variable workload with an optimized SDK 0.21.0 consumer on the same
output. Both three-second windowed samples delivered 360 presentations.
With composition and VRR active, version 3 feedback carried neither rate
flag. Across 1,019 changing client frames, the median commit timer was
0.046 ms after image handoff and none matched the previous presentation
plus a whole number of nominal periods. Median and p95 presentation
intervals were 8.337 and 8.377 ms. Demand stayed close to the display
maximum. This verifies the client's timer behavior. The earlier slower
client demonstrated off-grid presentation. The output recorded two
deadline misses across the fullscreen transitions and none during the
measured steady or changing workloads. No feedback was discarded.
The original desktop resumed at 120 Hz. The unit again exited 143 on
stop and no test login remained.

### Multi-GPU sessions without a second display on 2026-12-21

The RTX 4090 ran NVIDIA 620.73.04 on Linux 7.3.0-15-generic, and the
second GPU drove no display. Every run judged correctness only.

- `gpu-drm` run `20261222T003013.304Z-4158272664` passed its 104 tests.
  In the two-renderer fixture, a GPU whose last display leaves releases
  its renderer and the other keeps presenting. A lost GPU's imports are
  dropped without waiting for it, and every buffer goes back to its
  client. A GPU that arrives is read and proposed without opening, and
  its renderer joins once a display of it is shown, receiving the
  newest SHM image. Turning off the only display of a GPU closes its
  device and releases it, and turning it on reopens the device in the
  place it had. Neither renderer reported a Vulkan validation error.
- The KMS tier's run `20261222T003229.293Z-3438741327` passed 98 of its
  99 tests. A vkms device whose connectors start disconnected lights when
  one connects. It closes its node when the last one leaves, and reopens
  it at the next connection. Two vkms devices present independently. The
  new test expected a display that is off to go unlisted; corrected, it
  passed in run `20261222T003950.718Z-3558408753`. A device whose displays
  are all off closes its node, and one connecting to it while off is read
  through a node opened for that read alone.
- Output topology fixtures in run `20261222T002954.060Z-2648955475`
  close the lid over an `eDP-1` panel. The panel turns off and its
  windows move while an external display shows, and a display tool
  cannot turn it back on. With no other display the panel stays on.
  Opening the lid restores the panel at its home. Seat input reports a
  lid closed from either of two switches until both open or go.

### Retained imports and renderer recovery on 2026-12-21

The RTX 4090 ran the GPU lane with Vulkan validation and the
virtual-display session lane. Every failure was injected, and the
fixtures judged counts and order, never time. The
[runtime architecture](../../architecture/bitmeadow-runtime-architecture.md#cursor-topology-and-publication)
owns the rules. Repeat these checks on each new presentation path.

- **Imports.** Three fenced buffers, repainted every round, went to the
  plane, were refused and composed, then composed and captured. After
  first use nothing created an image or framebuffer or duplicated a
  descriptor, every frame held the new colors and every use ended once.
  [`ScanoutRendererTests`](../../../desktop/compositor/Tests/CompositorRendererLinuxTests/ScanoutRendererTests.swift)
  also cover eviction, two objects over one allocation, a reused surface
  name, a buffer moved between surfaces and a changed color space.
  [`DmabufImportTests`](../../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/DmabufImportTests.swift)
  cover disconnect and failed imports. A popup over a fullscreen window
  [changes no feedback](../../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/FrameCallbackVisibilityTests.swift).
  The [matched run](../../graphics/render-benchmarking.md#current-results)
  recorded the cost.
- **Failed context and lost device.** [`RendererRecoveryTests`](../../../desktop/compositor/Tests/CompositorRendererLinuxTests/RendererRecoveryTests.swift)
  fail the context three times and lose the device three times, beside an
  idle SHM window, a held DMA-BUF, an animated window and a pending copy.
  Every later frame shows the idle windows as sent, the held buffer is
  imported once per device and released once, and a fourth loss within a
  minute stops the renderer.
- **Running compositor.** [`DeviceLossTests`](../../../integration-tests/session/Tests/SessionIntegrationTests/DeviceLossTests.swift)
  lose the device through a [test layer](../../../bindings/vulkan/Tests/VulkanDeviceLossLayer/VulkanDeviceLossLayer.c)
  that only test sessions load: three times in a minute, during a copy,
  during unplug, while locked and with an image the replacement refuses.
  Clients hear nothing, input still reaches the focused window and open
  files return to their count.
- **A device that stops.** [`RenderStallTests`](../../../integration-tests/session/Tests/SessionIntegrationTests/RenderStallTests.swift)
  hold a submission forever and report no work finished. The compositor
  never replaces the device, and the session starts a new one.

A process keeps one Vulkan instance for its life. NVIDIA's driver stops
loading after about ten unload cycles.

A real device loss, and the time to useful scanout of client buffers, stay
open under [display composition scenarios](#display-composition-scenarios).

### Seat lane on 2026-12-24

At `e0895d492` the whole lane ran on the RTX 4090 with driver 620.73.04 and its
3840 × 2160 display at 120 Hz over HDMI, in run
`20261225T031256.476Z-3744337429`: 154 tests, of which four failed. Each passed
once corrected, the last three in run `20261225T033349.678Z-2729299848`.

| Test | Cause |
| --- | --- |
| Fullscreen kitty shown directly at 1.75 | In the first run the driver had scattered kitty's buffers and the compositor composed them, as it must. In the second the cursor was in the way. The theme has pictures at 36 and 48 pixels, and enlarging the smaller to 42 blurred it past what the cursor plane shows in linear light, so frames held the cursor. A size between two pictures now takes the larger. A buffer the driver scatters can still fail this test |
| Minimizing | The last steps of the fade changed no pixel, so nothing was presented. `nucomp msg frames` counts such refreshes, and the pacing judgment no longer calls them skipped |
| A locked session across a VT switch | The test asked for writeback, which this display does not offer, then for a copy before the output was back. No capture after the switch shows a window |
| Video in its colors | The driver failed its checksum queries for a minute and a half. The test now asks for a second |

`anHDR10DisplaySignalsHDR10` switched the display into HDR and back. The kernel
logged a flip timeout during it, as on December 15 and 23. It now runs only in
an attended run. Afterwards the connector carried no HDR signal, and no plane
or output table was left set.

### Unplugging and sleep on 2026-12-24

At `e0895d492` the user ran one session with `collider run --scale 1.5` on the
RTX 4090 with driver 620.73.04 and its only display, 3840 × 2160 at 120 Hz over
HDMI. They used Chrome and kitty, unplugged the display and plugged it back in,
then suspended the machine from the terminal and woke it. They reported that
everything worked as expected. That covers where clicks land, menus, dragging a
maximized window, typing while the display was unplugged, and the picture and
input afterwards. No capture or checksum was taken.

- The log shows no output while the display was away. The display came back at
  60 Hz, and at 120 Hz once it offered that mode.
- Around sleep the atomic disable returned `EACCES`, as on a VT switch. The
  presenter kept the output and attached it again on wake, at 60 Hz and then
  120 Hz. The kernel spent 30 seconds between entering `deep` sleep and leaving it.
- The machine took 30 seconds to go to sleep. The desktop on the other VT held
  logind's delay lock until its time ran out. Bitmeadow held none.
- The session quit at the first request and released the display.

### Timeout entering a test session on 2027-01-01 UTC

Fixed and retested on the [verified .29 pair](#clock-and-boot-verification).
The RTX 4090 display showed a black console with a flip timeout
on entry to the [accessibility controls](../../frameworks/ui/native-layout-qualification.md#incremental-accessibility-on-the-linux-display).
All three invocations passed their application checks but failed clean
handoff. Ubuntu kernel 7.3.0-15-generic, paired NVIDIA 620.85.02 modules,
HDMI-A-2 at 3840 × 2160 and 120 Hz. The driver verifier matched the
loaded build IDs and vblank setting with 7.3.0-23-generic as the stock
recovery installation. No recovery boot was attempted.

| Trace or run | Time of head 0 timeout, monotonic seconds | Delay until warning | Compositor blocked | logind blocked |
| --- | ---: | ---: | ---: | ---: |
| `20270101T032714.360Z` | 247885.013106 | 116 ms | 3.070 s | 3.026 s |
| `20270101T032809.947Z-1546724944` | 247903.061118 | 115 ms | Untraced | Untraced |
| `20270101T033024.831Z` | 248017.110131 | 108 ms | 3.072 s | 3.023 s |

In both traces the main compositor thread and logind left uninterruptible
sleep within 2 ms of the kernel message. The NVIDIA modeset worker slept
for 3.142 and 3.131 s. The application process started over a second
after the timeout. The boot journal also records the timeout before
these changes, including at 244672.469160 s.

Through 248018 s of this boot, the journal recorded 196 test session
starts and 36 head 0 timeouts. Every timeout followed the most recent
start by 3.140–3.222 s. Each had an empty dequeue warning 104–128 ms
later. The preceding [enhanced and stock boots](#stock-and-enhanced-nvidia-6208502)
recorded 98 and 24 starts respectively with zero such timeouts. The
fixtures, time since boot and display activity differ. These counts
locate the failure during handoff but cannot attribute it to a patch.

To repeat, select one boot and compare successive timestamps from
`journalctl -b -o short-monotonic -g 'Started bitmeadow-test-session@|Flip event timeout on head 0|nvidia-drm-crtc.h:395'`.
Match the warning site to the running source before comparing versions.
The [December 15 timeout](#presentation-checks-on-2026-12-14) occurred
during shutdown. Keep it separate from failures entering a session.

The blocking `nv_drm_atomic_commit` waits three seconds for an empty
flip list and drains it on expiry. In all three runs the subsequent
warning came from `nv_drm_event_callback` through
`nv_drm_handle_flip_occurred` to the empty dequeue at
`nvidia-drm-crtc.h` line 395. This is consistent with a late callback.
The original traces lacked blocked kernel stacks. No Xid appeared.

**Which commit stalled?** A fourth reproduction on `840c6dfaf` caught the
kernel console restoring its framebuffer during VT activation. Bitmeadow
had yet to submit a frame. The switch and wake stacks show a cycle.

1. At 249698.819036 s the compositor entered uninterruptible sleep in
   `drm_mode_getconnector`. It held the mode configuration mutex while
   waiting 3,089 ms for a modeset lock in the connector probe.
2. At 249698.879332 s logind blocked in `vt_ioctl` → `fbcon_blank` →
   `drm_client_modeset_commit_atomic` → `nv_drm_atomic_commit`. The
   console held modeset locks while waiting for the flip list to drain.
3. At 249698.879449 s the NVIDIA event worker blocked for 3,135 ms
   taking the mode configuration mutex in `nv_drm_handle_display_cp_change`.
   The same worker handles flip completions. The content protection
   handler takes that mutex before queuing its deferred work.

The timer woke logind at 249701.908005 s. Its `drm_modeset_drop_locks`
woke the compositor 40 µs later. The compositor's `mutex_unlock` in
`drm_mode_getconnector` woke the NVIDIA worker at 249702.014595 s.
The journal recorded the timeout at 249701.909141 s and empty dequeue
at 249702.015071 s. The trace identifies the blocking commit and the
unlock sequence. It cannot identify the individual late flip by cookie.

**Change and result.** [Select devices](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DisplayTopology.swift)
from metadata before taking the seat. [Wait for initial libseat activation](../../../desktop/compositor/Sources/RenderServerRuntime/CompositorBringup.swift)
before probing the selected connectors. Color cleanup needs just the
selected paths. No delay, module change or timeout adjustment. The table
below gives the longest single logind sleep in the console commit on
entry and across the whole fixture. Render and scanout used the same
4090, mode and boot throughout. The original desktop remained running,
with normal background load and unchanged clocks (CPU powersave governor).

| Run | Local trace | Entry | Including return | Timeout and empty dequeue |
| --- | --- | ---: | ---: | --- |
| Table before, `20270101T035843.546Z-3659512779` | `first.pftrace` | 3,028.673 ms | 3,028.673 ms | Both |
| All discovery after activation, `20270101T040037.545Z-2321120150` | `active.pftrace` | 15.783 ms | 15.974 ms | Neither |
| Table with early validation, `20270101T040629.361Z-517424852` | `final.pftrace` | 14.513 ms | 15.982 ms | Neither |
| VT away and back with early validation, `20270101T040656.636Z-1250301264` | `reacquire.pftrace` | 15.045 ms | 15.472 ms | Neither |

In both final fixtures the flip handler woke logind on every matched
console wait. The VT test also verified presentation stopped while away,
color was cleared, and focus, input and presentation survived return.
The stock 620.85.02 source has the same mutex acquisition and three-second
wait. Reproduction on stock and the risk from unrelated connector probes
remain unmeasured. Check the journal on future seat runs even if the
fixture passes. Treat either message on entry or return as a handoff failure.

**Repeat.** With exclusive use of the display, run
`collider test session-seat.linux-x86_64 --filter aTableChanges --interrupt-desktop`
and repeat with `aVTSwitchAwayAndBackKeepsTheKeyWindow`. Start Perfetto
just before each invocation after building. The local captures and
`switch.pbtxt` are in `.bitmeadow/traces/handoff-20270101/`. Refresh thread
IDs each boot. Record ftrace scheduler switches and wakes, plus two
`linux.perf` tracepoints in order, period 1, monotonic timestamps, kernel
frames only. On `sched:sched_switch` filter the outgoing task to logind,
the compositor, the desktop and the NVIDIA modeset worker. On
`sched:sched_waking` filter the target to logind, compositor and worker.
Check for lost events. Match stacks within 20 µs and inspect ambiguous
matches before attributing a wait. Confirm the perf session IDs on replay.

```sql
WITH RECURSIVE frames AS (
  SELECT id AS leaf, parent_id, frame_id, depth FROM stack_profile_callsite
  UNION ALL
  SELECT f.leaf, c.parent_id, c.frame_id, c.depth
  FROM frames f JOIN stack_profile_callsite c ON c.id=f.parent_id
), stacks AS (
  SELECT leaf, group_concat(name,' ' ORDER BY depth DESC) AS path
  FROM frames JOIN stack_profile_frame ON id=frame_id GROUP BY leaf
)
SELECT t.name, d.ts/1e9 AS start_s, round(d.dur/1e6,3) AS ms,
       w.name AS waker, k.path AS blocked, u.path AS wake
FROM thread_state d JOIN thread t USING(utid)
JOIN perf_sample s ON s.utid=d.utid AND s.perf_session_id=0
  AND s.ts BETWEEN d.ts-20000 AND d.ts+20000
JOIN stacks k ON k.leaf=s.callsite_id
LEFT JOIN thread_state r ON r.utid=d.utid AND r.ts=d.ts+d.dur
LEFT JOIN thread w ON w.utid=r.waker_utid
LEFT JOIN perf_sample a ON a.utid=w.utid AND a.perf_session_id=1
  AND a.ts BETWEEN r.ts-20000 AND r.ts+20000
LEFT JOIN stacks u ON u.leaf=a.callsite_id
WHERE d.state='D' AND (k.path GLOB '*drm_mode_getconnector*'
  OR k.path GLOB '*nv_drm_handle_display_cp_change*'
  OR k.path GLOB '*nv_drm_atomic_commit*drm_client_modeset_commit_atomic*')
ORDER BY ms DESC;
```

## Cursor and presentation independence

The desktop [authorizes each cursor](../../../desktop/compositor/Sources/CompositorServer/DisplayPlanes.swift)
and the display [commits the plane by itself](../../../desktop/compositor/Sources/CompositorRendererLinux/PlaneCursor.swift),
at the deadline of the next vblank or after a pending flip. Run the
[responsiveness protocol](../../graphics/render-benchmarking.md#desktop-responsiveness)
with idle content, during continuous composition, under GPU contention
and while recording. Correlate input, authorized position, cursor-only or
combined commit and observed flip. Record missed primary deadlines, plane
fallback and hotspot error separately. Check that a cursor-only flip cannot
complete a pending scene or capture. Profile DMA-BUF cursor readback before
considering that optimization.

`CursorMotionTests` in the seat lane moves the pointer a thousand times a
second and reports compositor feedback. On the NVIDIA observation path
cursor-only feedback dates receipt. Run `isolatedCursorFeedback` with
tracing to [check position identity and commits per refresh](../../graphics/native-render-qualification.md#physical-display-lanes).
Measure the actual transition independently before reporting visibility.

### Cursor motion on 2026-12-21

One run on `HDMI-A-1` at 3840 × 2160 and 120 Hz, rendered and scanned out by
the RTX 4090 with driver 620.73.04 under its default clock policy, near
2535 MHz in P2. Collider kept other checkouts' lanes away. Each case took
5,000 reports. Input to flip counts from each report to the first flip that
shows it or a later one. All times are in milliseconds.

| Content | Moves shown | Input to flip p50 / p95 / p99 / max | Between moves p50 / max | Frames missed |
| --- | --- | --- | --- | --- |
| Idle, plane alone | 600 | 5.3 / 8.9 / 9.3 / 9.3 | 8.33 / 8.33 | 0 |
| Continuous composition | 602 | 6.4 / 10.1 / 10.9 / 11.4 | 8.33 / 9.15 | 0 |
| Loaded GPU, 80 to 90 % busy | 601 | 7.2 / 13.5 / 15.3 / 16.3 | 8.33 / 8.46 | 0 |
| Recording | 602 | 6.2 / 10.0 / 10.6 / 11.0 | 8.33 / 8.45 | 0 |

At variable refresh a fullscreen client committed every 14 ms, at 9 to
18 ms, and at 14 ms with pauses. The pointer moved every 8.33 ms at the
median, with input to flip at 5.7 to 6.3 ms p50 and 13.4 to 14.1 ms p99.
A cursor-only flip holds the display for a refresh, so while the pointer
moves the client's frame intervals stray from the ones it drew at, by 2.7 ms
p50 and 5.7 ms p95 at a steady 14 ms. Folding moves into frames the desktop
expected changed none of this, which settled the
[policy](../../architecture/bitmeadow-runtime-architecture.md#cursor-topology-and-publication).
The client's frames were composed, so motion over a directly scanned out
game is unmeasured.

The [comparison on driver 620.85.02](../../graphics/native-render-qualification.md#first-frames-and-pointer-motion-on-one-timeline)
is the baseline for that driver. Its moves report receipt, so its times are
not comparable with these.

## Cadence across displays

`gpuDRM_liveWindowChangesCadenceWithoutRestarting` in the
[Linux host test](../../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/LinuxHostPresentationTests.swift)
keeps one application running across virtual mode changes. It records
callbacks, targets and flips independently and allows three settling
frames per mode. Every flip and target falls on the mode's grid, and the
adaptive mode stops the client from reporting a fixed period. The fixture
polls every 250 µs, because its usual 2 ms delay skips repaint deadlines
at 120 Hz. A virtual flip is no evidence of physical pacing.

One physical output [confirmed](#presentation-checks-on-2026-12-16) live
120 → 60 → 120 Hz changes and composed fullscreen VRR.

**Open.** Move a live window between different physical refresh rates on
Wayland and AppKit. Compare callback, target and presentation feedback
under variable load with VRR active. Check idle, hide and resume.

## Reference observations and open evidence

These measurements predate the next qualification. Bind new results to
the actual revision and hardware before making product claims.

- Niri `79d58912` rendered on an RTX 4070 Ti with a four-lane PCIe link.
  Moving the monitor to an RTX 4090 preserved 3840 × 2160 at 120 Hz and
  1.5× scale. The renderer stayed on the 4070 Ti. Its session logged one
  libinput dispatch delay in the preceding 38 hours and nine delays of
  22–62 ms in the first eight minutes after the move. Warnings began five
  seconds after hotplug and recurred after the [vkms runs](../../graphics/native-render-qualification.md#rules-learned)
  ended. Logging was rate limited. These warnings measure how late the
  compositor processed input. End-to-end latency requires a display trace.

  With the cable still on the 4090, a fresh Niri session rendered on the
  4090 at the same mode and scale. The user reported normal responsiveness
  and the first 30 seconds showed no dispatch warnings. This supports
  testing GPU placement as a cause. Restarting the session also reset
  client and compositor state.

  Both GPUs showed Niri activity during the slowdown. Transferring every
  pixel at four bytes per pixel each refresh would carry 3.98 GB/s in one
  direction. Actual traffic depends on damage, buffer placement and
  scanout. The cost of transfers and synchronization remains unmeasured.
  Bitmeadow renders only on the GPU that drives the display, so the
  observation bears on no [placement](#gpu-placement) of its own.
- The ten-case seat run on an RTX 4070 Ti with a 4K 120 Hz VRR display
  covered VT return, formats and modifiers, fullscreen kitty scanout,
  slow-client VRR, delegated session ownership, supervision and plain
  and blurred window motion. Judge every presented frame during resize.
  A 20 ms sampling interval missed a single-frame texture jump. Compare
  each window component with the presented root frame, including content
  smaller than the target while the client responds.
- The same GPU's idle-to-motion test tiled twice after ten seconds idle
  each time. With the lease, both transitions presented every refresh
  and returned to 210 MHz and 12.3 W after the five-second hold. Without
  it the trace recorded six missed deadlines and gaps of 50 and 67 ms.
  Those results predate removal of the privileged service.
- Color pipeline reference evaluation on an 18³ grid agreed within half
  a ten-bit code for the synthetic RGB and vkms chains. The
  [NVIDIA tone mapper](#nvidia-plane-color-qualification) invalidated
  the earlier RGB assumption. vkms writeback matched
  within one code. The RTX 4070 Ti seat run exercised fullscreen kitty
  with night light and the primary plane's conversion of AB30 composition.
  Neither result proves native Bitmeadow application scanout.
- Final-pass tests used a 600 cd/m² peak and 203 cd/m² SDR white. Compare
  PQ output against the reference below the knee and beyond peak. For
  gain maps, check the base at headroom one, two and four times the base
  at two and four, and saturation at four for the test image at eight.
  Verify redraw after the headroom changes.
- The compositor, shell and session sources moved under `desktop/` at
  `5170f29b` and the Linux system adapters under
  `platforms/linux/system/` at `58234861`. The fixture and KMS tiers
  passed on the relinked binaries with the RTX 4090. Those binaries
  differ from their predecessors in build identifier, dynamic strings
  and debug sections alone. No seat case was repeated on them.
- Virtual displays and readbacks show views, borders, rules, images, text
  and the cursor on [whole pixels](../../frameworks/ui/bitmeadow-ui-graphics-contract.md#backing-pixels)
  at every scale from 1 to 2. The same has not been looked at on a monitor.
  At 1.25 and 1.5 check a window's border, a separator, a focus ring, the
  cursor's tip and a window as its motion settles.

Carry forward the [unverified cases](../../architecture/bitmeadow-runtime-architecture.md#verification-boundary).
Record the KWin comparison, native fullscreen scanout, actual device-loss
retirement and full seat shutdown independently. Keep the Intel deadline
trace open until a suitable device supplies it.
