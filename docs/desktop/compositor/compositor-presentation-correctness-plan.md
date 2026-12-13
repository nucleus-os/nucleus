# Compositor presentation correctness

Status: active. Start after [Swift Wayland server Phase 7](../wayland/swift-native-wayland-server-plan.md#phase-7--qualify-the-desktop-and-close-the-plan).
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
unmeasured. Keep the server comparison as a separate baseline. At each
phase trace the existing behavior first, keep a reproducer with its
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

Return one explicit outcome for each due output from the
[backend](../../../compositor/compositor-core/Sources/NucleusCompositorRenderRuntime/OutputBackend.swift).
Replace the aggregate Boolean as evidence of progress. Identify the
binding generation, target and revision. Keep a failed promotion followed
by successful composition as one submitted frame with a recorded retry.

| Outcome | What the owner can do |
| --- | --- |
| Unchanged | Acknowledge proven identical pixels and satisfied display state. Complete motion against the existing front. |
| Submitted | Track the accepted submission until its presentation or discard. |
| Blocked | Keep demand and register one wakeup for the missing credit, slot or completion. |
| Rejected | Keep unpresented changes and reconsider the proposal on a bounded retry. |
| Failed | Invalidate uncertain contents and start recovery on the affected owner. |

Carry the result through the clock, motion observation and waiting
copies. Do not infer sampling from a due target. Account for the
[FIFO latching deadline](../../../swift-wayland/Protocols/wayland-protocols/staging/fifo/fifo-v1.xml)
separately from display success. On a rejected first lock frame, force
full repair on retry without waiting for a client edit. Acknowledge
lock only on confirmed coverage of every participating output or
confirmed disablement. Keep the lock generation with every replacement.

Give each output binding generation ownership of its slots. The current
[ring](../../../core/swift/Sources/NucleusRenderer/render/OutputBuffer.swift)
advances on acquisition. Follow the release rule in wlroots
`render/swapchain.c`. Reserve a free slot before recording and track GPU
writes, cross-device transfers, pending flips and the displayed front
independently. Retaining an allocation keeps it alive. Each outstanding
use also excludes conflicting writes.

Return an unsubmitted reservation on cancellation. After submission,
retire GPU and copy uses on completion even if fence export or the
atomic commit fails. Only a replacing flip or confirmed display
relinquishment releases the front. When no slot is writable, keep the
newest demand and wake on retirement. Apply the same rule to cursor
images. Remove unconditional rotation from both paths.

**Gate.** Pass the mixed outcome, first lock frame, rejected replacement
and cursor storage cases. Use two slots. Prove bounded recovery without
polling or holding another output. Check every write against the uses
live at acquisition.

## Phase 2 — Release each client attachment after its last reader

Create one release record per attachment at the transaction owner.
Carry its identity through the renderer, every plane and authorized
copy. Register a use before handing work off. A retained scene or front
that can still supply a copy holds a use until it relinquishes that
right. Signal the explicit release point exactly once when no further
reads can start and all admitted uses have retired. Preserve the protocol
owner's accounting for shared `wl_buffer` releases and the early release
of copied SHM.

Use the dependency model of wlroots `render/drm_syncobj_merger.c`.
Join independent completions without blocking the compositor. Replace
[release takeover](../../../compositor/compositor-core/Sources/NucleusCompositorRendererLinux/CompositorRenderer.swift),
per-surface suppression counts and FIFO matching of retirement callbacks
with exact attachment identities. A copy retains the sampled generation
even across surface reuse. Cancellation can suppress delivery while its
GPU read drains. Keep allocation caching in [display composition Phase 2](display-composition-plan.md#phase-2--keep-imports-for-the-lifetime-of-reusable-storage).

**Gate.** Pass both orders of copy and display retirement, including
replacement on one surface and disconnect. Require one terminal outcome
per use and no client reuse while any reader remains.

## Phase 3 — Preserve changes on every output

Give each output generation its own pending damage and acknowledged
revision. Publish stable-handle content changes to all affected targets
before clearing transient tree flags. A scheduled subset cannot
acknowledge for another target. Bound pending regions by expanding to
full repair when history is uncertain. Retire removed targets explicitly.

Record each surface's contribution per output while planning. Smithay's
`RenderElementStates` in `src/backend/renderer/element/mod.rs` gives
the visible area, presentation path and fallback reason. Extend this
to each appearance of a surface. Preserve the exact commit, attachment,
transform, visible region and source dependencies through effects,
cached groups and mirrors. A cached result can show a commit without
reading its original buffer again. A capture or backdrop can read
content that has no directly visible area.

Freeze the actual contributions on acceptance, after any fallback.
Derive sampling, zero-copy attribution and display feedback from those
records. Preserve unsuccessful decisions separately for diagnosis and
allocation advice. Keep callback eligibility and suspension policy
explicit for a visible tree with no new sample. A second view of one
commit creates neither a second release authority nor a second feedback
request. Keep visibility conservative until coverage is proven.

Track the composition accumulator's actual contents separately from the
last accepted image. After a failed offer, repair from known contents
or invalidate the accumulator. Keep the previous scanout source until
replacement succeeds. A proven unchanged output can advance its own
revision without a flip. Keep presentation feedback tied to a real flip.
The later [sparse rendering work](../../graphics/incremental-scene-rendering-plan.md#phase-2--derive-visible-work-and-sparse-damage)
reduces the area repaired.

**Gate.** Pass the mixed-refresh, repeated surface and rejected
composition cases. Compare each output and copy to a full redraw after
skipped revisions, including an update that changes pixels without
changing a layer signature.

## Phase 4 — Give a surface one presentation clock

Choose one eligible output for a visible surface's pacing and feedback.
Use the [timing comparison](../../graphics/render-benchmarking.md#choose-a-pacing-output)
to compare wlroots' fastest active output, stable visible coverage and
Smithay's combined area and refresh rule. Use Phase 3's visible regions
from a coherent revision. Resolve ties deterministically. Keep scale,
color preference and buffer retirement independent of this choice.

Bind timing to the chosen output generation and the submission showing
the commit. Follow the [presentation protocol](../../../swift-wayland/Protocols/wayland-protocols/stable/presentation-time/presentation-time.xml).
Send `sync_output` for each client binding of that one output. Take the
time, sequence, refresh and flags from its flip. Apply the negotiated
version's refresh rules. Claim `variable_rate` only for a surface that
drives the cadence. Derive hardware timing flags from backend evidence.
A slower secondary flip cannot delay feedback.

Pace callbacks on the chosen output without forcing other outputs to
flip solely for a callback. Damage on each output still drives its own
work. Keep callbacks separate from exact content feedback. If only a
secondary output showed a superseded commit, use that presentation.
Reassign pending work on disappearance, reject stale events and discard
unseen content. Preserve FIFO and commit timers.

When an eligible client requests another callback and the output is
proven unchanged, service it on the chosen clock without acquiring a
target, submitting GPU work or committing KMS state. Complete the
eligible callbacks together at most once per surface per refresh
opportunity. Use one cancellable deadline when no flip will arrive.
Coalesce a racing flip and deadline. Stop waking when demand ends.
An estimated tick cannot report presentation, retire a buffer, satisfy
a capture or establish lock coverage. Retain the existing flip path
for changed frames.

Hold callbacks for hidden surfaces without independent demand. Use
synthetic capture demand here to prove that a permitted hidden update
can progress without display feedback and stops on revocation.
[Recording Phase 4](../screen-recording-plan.md#phase-4--publish-screen-and-window-streams-through-the-portal)
repeats the case with authorized window streams.

**Gate.** Pass the callback-only, timing and protocol version cases.
Update the
[presentation contract](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)
and shell boundary with the selected policy and its evidence.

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
