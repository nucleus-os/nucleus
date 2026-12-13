# Compositor presentation correctness

Status: active. Phases 1 through 4 are complete on the [qualified Wayland server](../wayland/wayland-server-qualification.md). Phase 5 is in progress.
Finish on the current frame loop before [system architecture Phase 1](../../architecture/nucleus-system-architecture-plan.md#phase-1--measure-the-existing-graph).

## Invariant

An output can fail to present without corrupting its front image, losing
another output's changes or releasing a buffer still in use. A client
can identify the display that timed its frame. The pointer remains
visible when the cursor plane cannot carry it.

In Nucleus `e538ae3b16` the transaction latch publishes one retained
scene and each output samples it on its own clock. In
[wlroots `faba98df61`](https://gitlab.freedesktop.org/wlroots/wlroots/-/tree/faba98df61fc7b503d62045ee40f7b2d2e8b077d),
`wlr_scene_output_build_state` turns the visible scene into a pending
output state. Adopt its separation of proposed state, accepted work
and buffer reuse within Nucleus's existing owners. Keep the transaction
latch, Graphite recording, color conversion and independent capture path.
Correct ownership before moving executors or expanding plane eligibility.

The [qualification cases](compositor-hardware-qualification.md#presentation-failure-cases)
come from source review. Frequency, visible effects and cost remain
unmeasured. Use the qualified Swift server throughout. At each phase
trace the existing behavior first, keep a reproducer with its
owner and change only what fails the invariant. Repeat affected client
and presentation cases. Record missing physical evidence in hardware
qualification.

The follow-up review used Nucleus `fe64d0bf`, Smithay `5e6ce1423`,
niri `c4a10faf` configured to use that tree and Umbriel `bfb0d7d2`.
Smithay separates prepared, queued, pending and displayed work. niri
distinguishes no damage from a skipped frame. Umbriel services frame
callbacks even when the scene needs no commit. Apply those distinctions
without adding another scene, renderer or presentation queue.

## Phase 1 — Acquire only writable output buffers

Complete. The [runtime](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
reports the outcome of every scheduled binding. Only accepted and proven
unchanged frames acknowledge a revision. A blocked output waits for
credit. Failures preserve demand for bounded recovery. Lock coverage
matches the submitted blank or lock image on every participating binding.

Each binding [reserves writable buffers](direct-scanout.md#composed-replacements).
GPU, transfer and display holds outlive cancellation independently. Cursor
uploads use the same exclusion rule.

**Gate evidence.** The two-slot reproducer selected the displayed buffer
before the fix. The renderer now passes cancellation, rejected replacement,
retirement and pending cursor cases. Virtual outputs cover mixed outcomes,
idle retry and stale credit. The lock gate and wire client cover stale
submissions, VT return and confirmed disablement. The PRIME test on vkms
kept a submitted write reserved after authority was withdrawn and read
back the next accepted frame. [Hardware qualification](compositor-hardware-qualification.md#presentation-failure-cases)
records the remaining device observations.

## Phase 2 — Release each client attachment after its last reader

Complete. [One attachment](direct-scanout.md#buffer-lifetime-and-deferred-release)
joins scene, plane and copy readers. The protocol owner signals once,
even if a newer attachment on the same surface finishes first. An
accepted direct frame pins its color view and independent GPU acquire.
Cancelled copies drain on the GPU. [Allocation caching](display-composition-plan.md#phase-2--keep-imports-for-the-lifetime-of-reusable-storage)
remains separate.

**Gate evidence.** Protocol tests cover one explicit signal, grouped
buffer release, destruction and out-of-order completion. Two DRM output
owners and a copy release the original attachment last in either order.
The [GPU copy case](compositor-hardware-qualification.md#presentation-failure-cases)
reads the old pixels after replacement and preserves the new wait.

## Phase 3 — Preserve changes on every output

Complete. [Output damage](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
is local to each binding. Only its own accepted or proven unchanged
plan consumes it. Each layer appearance has independent bounds. The
[submission](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)
freezes the views of each applied attachment on the accepted path.
A retained frame can show content without another read. Callback
eligibility remains separate.

**Gate evidence.** Moving only the first of two views lost both bounds
before the fix. The renderer tests now cover repeated transforms, opaque
coverage, backdrop dependencies, stable handles and skipped revisions.
The wire suite folds duplicate appearances into one feedback result.
The virtual clocks run at 60 and 144 Hz. [GPU readback](compositor-hardware-qualification.md#presentation-failure-cases)
matches a fresh full redraw after a stall and rejected composition.
Keep the per-view evidence when [display composition](display-composition-plan.md)
adds more plane paths and [incremental rendering](../../graphics/incremental-scene-rendering-plan.md)
adds cached groups.

## Phase 4 — Give a surface one presentation clock

One [pacing output](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)
takes a visible surface's callbacks and supplies feedback for the
exact submission of its commit. Independent damage still reaches every
output. A proven unchanged frame arms a cancellable refresh deadline.

**Gate evidence.** The 60 and 144 Hz crossing kept its prior clock at
equal coverage and switched at the same threshold in either processing
order. Wire tests passed both submission orders and both flip orders,
duplicate bindings, versions 1 through 3, hidden capture demand, a
timer racing submission and a secondary-only presentation. A virtual
clock serviced repeated callback demand with no new submissions and
flipped the next edit. [Qualification](compositor-hardware-qualification.md#presentation-failure-cases)
retains physical cadence and CPU checks.

## Phase 5 — Validate the state intended for display

Build one proposal per output for each direct or composed frame. Follow
the pending state test in wlroots `types/scene/wlr_scene.c`. Derive
the atomic test and commit from the same geometry, framebuffer, color,
cursor, VRR, writeback and synchronization decisions. Preserve modeset
permissions. Account explicitly for flags and fence operations specific
to a real submission. Testing consumes no use or one-shot fence. Keep
the fast path for unchanged, proven configurations. Measure atomic
calls and deadline margin before adding probes to ordinary frames.

Recheck authority and generations before submission. Test success
reserves nothing. On rejection keep the old authorized front, preserve
damage and retire submitted work. Bound retries, fall back to composition
for failed promotion and to fixed refresh for persistent VRR rejection.
Preserve acquire ordering, color and capture semantics through every
retry. A rejected combination alone cannot identify a faulty cursor
plane. Rebuild the proposal whenever a fallback changes the image.

### Apply display configurations as transactions

Keep proposed overrides, the in-progress application and the last
applied configuration separate. The topology owner validates the whole
request against one inventory generation. A test changes nothing.
The device owner tests the affected CRTCs together where resources
interact. Preserve independent frame progress on unrelated outputs.
Follow the shared bandwidth reasoning in Smithay
`src/backend/drm/output.rs`. Before sacrificing a requested mode,
try composing optional overlays on competing outputs, then compatible
explicit layouts. Preserve the requested color and synchronization
contract. Reconsider assignments when contention ends.

Keep the [output-management request](../../../swift-wayland/Protocols/protocols/wlr-output-management-unstable-v1.xml)
pending while flips drain. Revalidate on wake. Publish overrides,
layout, heads and resulting window moves together on success. Cancel
a stale proposal. On failure restore the previous working configuration
and discard tentative overrides, even if some device operations succeeded.
If a device disappeared, reconcile actual hardware and report the loss.
Never imply a simultaneous physical commit across devices. Send one
terminal reply per live request. A failed or cancelled request must
never take effect on a later hotplug or DRM event.

**Gate.** Pass atomic rejection after a successful test, configuration
rollback and shared bandwidth contention. Require a
matching accepted state, a recorded reason for every changed proposal
and no acknowledgement from a rejected one.

## Phase 6 — Keep the cursor visible without a plane

Use one authorized cursor state per output for hardware and composed
display, following wlroots `types/output/cursor.c`. On an absent plane,
unsupported size, failed upload or rejected plane state, draw the
cursor in the output pass. Replace the retry that drops a visible
cursor. Damage its old and new bounds. Force composition while a
visible cursor requires that draw.
Keep cursor-free capture possible and include the cursor exactly once
when requested. Switch back on a validated commit that removes the
composed image. Preserve the cursor-only path on capable outputs.

**Gate.** Pass cursor fallback, mixed-scale crossing, capture and lock
cases. Carry the checks into [desktop concurrency Phase 5](../desktop-concurrency-plan.md#phase-5--keep-the-cursor-responsive-during-rendering).
Update [direct scanout](direct-scanout.md) and the runtime contract,
retain repeatable cases and open hardware evidence in qualification,
update downstream references and retire this plan.
