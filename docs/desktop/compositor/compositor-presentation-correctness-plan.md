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

## Phase 1 — Acquire only writable output buffers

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

**Gate.** Pass the rejected replacement and cursor storage cases with
two slots. Prove bounded recovery without polling or holding another
output. Check every write against the uses live at acquisition.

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

Track the composition accumulator's actual contents separately from the
last accepted image. After a failed offer, repair from known contents
or invalidate the accumulator. Keep the previous scanout source until
replacement succeeds. A proven unchanged output can advance its own
revision without a flip. Keep presentation feedback tied to a real flip.
The later [sparse rendering work](../../graphics/incremental-scene-rendering-plan.md#phase-2--derive-visible-work-and-sparse-damage)
reduces the area repaired.

**Gate.** Pass the mixed-refresh and rejected composition cases. Compare
each output and copy to a full redraw after skipped revisions, including
an update that changes pixels without changing a layer signature.

## Phase 4 — Give a surface one presentation clock

Choose one eligible output for a visible surface's pacing and feedback.
Use the [timing comparison](../../graphics/render-benchmarking.md#choose-a-pacing-output)
to choose between the fastest active output used by wlroots
`types/scene/surface.c` and a stable choice based on visible area.
Resolve ties deterministically. Keep scale, color preference and buffer
retirement independent of this choice.

Bind timing to the chosen output generation and the submission showing
the commit. Follow the [presentation protocol](../../../swift-wayland/Protocols/wayland-protocols/stable/presentation-time/presentation-time.xml).
Send `sync_output` for each client binding of that one output. Take the
time, sequence, refresh and flags from its flip. Apply the negotiated
version's refresh rules. Claim `variable_rate` only for a surface that
drives the cadence. A slower secondary flip cannot delay feedback.

Pace callbacks on the chosen output without forcing other outputs to
flip solely for a callback. Damage on each output still drives its own
work. Keep callbacks separate from exact content feedback. If only a
secondary output showed a superseded commit, use that presentation.
Reassign pending work on disappearance, reject stale events and discard
unseen content. Preserve FIFO, commit timers and the hidden-surface rules.

**Gate.** Pass the timing and protocol version cases. Update the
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

**Gate.** Pass atomic rejection after a successful test. Require a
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
