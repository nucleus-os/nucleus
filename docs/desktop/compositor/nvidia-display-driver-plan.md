# NVIDIA display driver implementation

Status: active. Research Candidates 1–21 established the baseline.
Phase 1 is complete for the qualified fixed mode. Phase 2 is active.
Candidate 4 implements the fixed-primary timeline
and bounded atomic request. Fixed-primary eligibility and refusal passed.
Suspension drained the last flip. Concurrent cursor admission failed on
Candidate 4. Candidate 5 passed independent position checks on the
measured fixed mode and Nucleus uses the qualified path. Candidates
1–3 established hardware eligibility and overlapping submission hit
and miss intervals. Use a conservative margin and revisit the cutoff
only when an observed scheduling error calls for it.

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
`620.85.02.nucleus24` at `69db0dd`. Candidate 4 uses
`620.85.02.nucleus25` at `f3087d1`. Candidate 5 uses
`620.85.02.nucleus26` at `5d5c799`. Continue increasing the
package suffix independently of the human label. Record both module
build IDs, driver revision, package, kernel, firmware, userspace and
compositor revision with each physical result. Phase numbers describe
acceptance criteria. Assign candidate numbers only as builds are proposed.

## Phase 1 — Deliver the fixed-primary timeline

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
Candidate 4 connects ordered primary observations to desktop scheduling,
cursor placement and fence deadlines. A receipt releases ownership.
Only a settled image can advance presentation history. Expire stale
phase and reacquire on demand, leaving the physical count unknown.
Carry an explicit GPU threshold through atomic validation and the real
flip. Keep ordinary frames untimed. Reuse existing fixtures to check
the production path with probes off. The [physical comparison](../../graphics/native-render-qualification.md#candidate-4-fixed-primary-scheduling)
matched all 658 image observations across two runs. Reserving the next
opportunity for an acknowledged primary removed the observed target
collisions. The [atomic timestamp checks](../../graphics/native-render-qualification.md#candidate-4-atomic-timestamp-requests)
matched 16 of 16 hardware starts to the expected refresh, preserved
all 34 marker identities and verified refusal and transient readback.
The compositor separates animation targets from explicit Wayland bounds
and keeps the final wait cancellable before atomic submission. See the
[presentation clocks](../../architecture/nucleus-runtime-architecture.md#presentation-clocks).
The [physical lifecycle checks](../../graphics/native-render-qualification.md#candidate-4-wayland-deadlines-and-cursor-contention)
passed pre-submission replacement and suspension. All three independent
cursor moves returned `-EBUSY` during a pending primary flip.

Candidate 5 admits a position-only update of the existing cursor during
one pending timed primary. The move requests no fence or completion
event. [Continuous checksums](../../graphics/native-render-qualification.md#candidate-5-independent-cursor-motion)
confirmed the new position one refresh ahead of the primary on all eight
transitions. The original primary retained its completion. Nucleus checks
the loaded module pair and mode before handing off the final wait.
Eventless motion preserves both cursor reservations. Refused moves and
image changes remain due through the ordinary cursor path. Replace the
build ID check with an explicit driver capability when the ABI can
distinguish these semantics. Confirm the
untimed window write directly when changing driver programming.

**Exit met on fixed 4K 120 Hz.** The [integrated path](../../graphics/native-render-qualification.md#candidate-5-compositor-integration)
matched all eight thresholds to the first eligible raster and admitted
all twelve independent moves during forced overlap. The previous controls
cover readiness, clearing, refusal, teardown and replacement. Keep
hardware handoff limited to the qualified configuration.

## Phase 2 — Schedule from the timeline

The [presentation clock](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)
learns readiness independently of image delivery. Primary activity
controls idle admission. A matched image can charge only its original
fixed target on an uninterrupted grid. The [resize and turnover check](../../graphics/native-render-qualification.md#primary-activity-and-fixed-target-accounting)
matched all three misses to hardware images and scheduled all 15
post-idle starts immediately. [Completion telemetry](../../graphics/native-render-qualification.md#gpu-cost-at-primary-completion)
retains GPU duration even without visible timing. The [long wait](../../graphics/native-render-qualification.md#full-output-redraw-after-the-fixture-closes)
recurred on full-output repair after the clients closed. All 456 phased
targets inside the measured interactions met their slots. Keep setup
and window removal separate from interaction. Recheck under contention
with independent queue and signal evidence. Preserve prompt unphased
service.

Qualify [retrace recovery and idle power](compositor-hardware-qualification.md#retrace-continuity-and-idle-power)
against an independent reference. Compare active callbacks, interrupt
shutoff and on-demand resumption. Bound conversion in both directions
between GPU and monotonic time. Preserve uncertainty and reset the
continuity epoch on an unresolved gap, mode change or clock discontinuity.

**Exit.** The first interaction after idle can acquire a fresh anchor
without polling. Each count is independently verified or explicitly
unknown. Check wrap, suspend and resume. Measure wakeups, interrupts
and energy before enabling any persistent observation mechanism.

## Phase 3 — Extend coverage and qualify recovery

Candidate 6 starts with the remaining path and lifecycle gaps. Qualify
each extension independently before allowing it to supply phase.

Extend [image attribution](compositor-hardware-qualification.md#hardware-presentation-evidence)
from the fixed primary to promotion, overlays, mixed layers, cursor
interleaving, variable refresh and changing outputs. Exercise late
fences, slot reuse and independent CRTCs. Keep cursor store observations
separate from latch evidence.

**Exit.** Each supported path identifies the changed layers that reached
one scanout. Partial, conflicting and unavailable evidence remain
explicit. Record supported modes and exclusions. A rejected timing
constraint cannot silently turn into an untimed commit.

### Interface stability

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

### Recovery

Repeat [admission](compositor-hardware-qualification.md#admission-checks),
color handoff, compositor death, device loss, suspend, replacement and
the [physical comparison](../../graphics/native-render-qualification.md#physical-refresh-comparison)
with scheduling policy held constant. Verify reproducible builds, signing,
stock recovery boot, live rollback and return to the qualified pair.

**Exit.** Record the exact supported configuration, failures and recovery
evidence. Repeat the baseline on that build. The rendering plan owns
application feedback and the end-to-end latency comparison.
