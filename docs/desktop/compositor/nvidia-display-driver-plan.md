# NVIDIA display driver implementation

Status: active. Research Candidates 1–21 established the baseline.
Phase 1 is active. Implementation Candidate 1 matched all 12 programmed
deadlines to the expected refresh. One stale reference invalidated the
full sweep. Implementation Candidate 2 matched all 18 references in
each of three sweeps. The repeat with verified GPU work separated
admission to a later refresh from readiness after the layer start.
Implementation Candidate 3 isolated 18 ready submissions. The loaded
hit and miss intervals overlap. The safe submission cutoff remains open.

## Invariant

The driver observes scanout and enforces a requested earliest time.
Nucleus chooses which image to submit, when to submit it and when to
replace pending work. One display timeline connects application input
to physical scanout. A delayed observation cannot hold a buffer or
block the next commit. Preserve automatic clocks and idle sleep.

This plan owns the NVIDIA prerequisites of
[rendering Phase 12](../../graphics/rendering-pipeline-plan.md#refresh-prediction).
The [image contract](../../graphics/rendering-pipeline-plan.md#image-observation-contract)
defines the boundary. The [hardware checks](compositor-hardware-qualification.md#driver-qualification)
and [research findings](../../graphics/native-render-qualification.md#nvidia-display-baseline)
own procedures and measurements. The driver fork owns the
[patches and recovery tools](https://github.com/nucleus-os/open-gpu-kernel-modules/tree/nucleus/620.85.02/nucleus).

## Build identity

Research Candidate 21 is the signed comparison pair from driver revision
`1fa990c`, package `620.85.02.nucleus21`. Implementation Candidate 1
uses `620.85.02.nucleus22` at driver revision `a9cdebb`. Implementation
Candidate 2 uses `620.85.02.nucleus23` at `d1dba0b`. Candidate 3 uses
`620.85.02.nucleus24` at `69db0dd`. Continue increasing the
package suffix independently of the human label. Record both module
build IDs, driver revision, package, kernel, firmware, userspace and
compositor revision with each physical result. Phase numbers describe
acceptance criteria. Assign candidate numbers only as builds are proposed.

## Phase 1 — Bound timed presentation

Implementation Candidate 1 runs the
[primary threshold sweep](../../graphics/native-render-qualification.md#primary-threshold-sweep).
Start with an untimed reference, place thresholds on both sides of a
refresh boundary and finish with another untimed reference. Vary acquire
fence readiness independently. Record the GPU threshold, readiness,
programmed window, actual layer start, checksum and first active scan.

Candidate 2 binds the reference to the accepted control's hardware
start. It uses the calibrated clock to classify expiry without a
synchronous RM query. All 37 images matched the checksum sequence.
The longest measured decision across three sweeps took 617 ns. For full offset coverage,
give the fixture one extra refresh of lead and keep deliberate late
requests separate. Compare the compositor's admission cutoff, dispatch
and fence signal with the observed layer start and first active line.
Candidate 3 measures the [ready primary submission interval](../../graphics/native-render-qualification.md#ready-primary-submission)
by varying the release of a ready flip with the hardware gate off.
The first sweep found six hits and twelve single-refresh misses.
Repeat near a fresh calibration with more samples around 350–450 µs
of measured lead. Keep calibration work outside the measured commits.
Separate release-to-write variation from post-write uncertainty before
choosing a margin. A start timestamp alone cannot establish that deadline.
Reject missing evidence without
retargeting. Keep uncertain cases separate.

**Exit.** Establish the earliest eligible refresh and the uncertainty
around the boundary. Require no early image, no use before readiness,
explicitly accounted slips and clearing on the next untimed update.
Verify test-only isolation, refusal, teardown, supersession before
submission and cursor progress during a wait. Keep timed submission
unavailable to policy wherever these guarantees fail.

## Phase 2 — Establish retrace continuity

Qualify [retrace recovery and idle power](compositor-hardware-qualification.md#retrace-continuity-and-idle-power)
against an independent reference. Compare active callbacks, interrupt
shutoff and on-demand resumption. Bound conversion in both directions
between GPU and monotonic time. Preserve uncertainty and reset the
continuity epoch on an unresolved gap, mode change or clock discontinuity.

**Exit.** The first interaction after idle can acquire a fresh anchor
without polling. Each count is independently verified or explicitly
unknown. Check wrap, suspend and resume. Measure wakeups, interrupts
and energy before enabling any persistent observation mechanism.

## Phase 3 — Qualify each presentation path

Extend [image attribution](compositor-hardware-qualification.md#hardware-presentation-evidence)
from the fixed primary to promotion, overlays, mixed layers, cursor
interleaving, variable refresh and changing outputs. Exercise late
fences, slot reuse and independent CRTCs. Keep cursor store observations
separate from latch evidence.

**Exit.** Each supported path identifies the changed layers that reached
one scanout. Partial, conflicting and unavailable evidence remain
explicit. Record supported modes and exclusions. A rejected timing
constraint cannot silently turn into an untimed commit.

## Phase 4 — Stabilize the driver interface

Expose qualified observations and capabilities through the Linux adapter.
Validate the independently deployed interface on admission and rebind.
Provide a bounded earliest-time request only for qualified configurations.
Remove superseded experiments and keep repeatable diagnostics isolated
from production operation.

**Exit.** Replay malformed, stale, duplicate and missing observations,
queue exhaustion, cancellation and file closure. Prove one terminal
outcome per accepted request while connected, bounded reclamation and
unchanged ordinary DRM completion, fence and buffer lifetimes. Repeat
with tracing disabled.

## Phase 5 — Qualify recovery and hand off to scheduling

Repeat [admission](compositor-hardware-qualification.md#admission-checks),
color handoff, compositor death, device loss, suspend, replacement and
the [physical comparison](../../graphics/native-render-qualification.md#physical-refresh-comparison)
with scheduling policy held constant. Verify reproducible builds, signing,
stock recovery boot, live rollback and return to the qualified pair.

**Exit.** Record the exact supported configuration, failures and recovery
evidence. Repeat the baseline on that build. Hand observations to
[refresh prediction](../../graphics/rendering-pipeline-plan.md#refresh-prediction)
for evaluation without changing deadlines. Scheduler adoption, application
feedback and end-to-end latency remain in the rendering plan.
