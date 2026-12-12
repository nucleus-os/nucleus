# Desktop competitive benchmarking

Status: active. Start after Phase 6 of [native shell completion](shell/native-shell-completion-plan.md).
The [Wayland client decision](wayland/swift-native-wayland-client-plan.md#replacement-decision)
follows this plan.

## Invariant

Compare the same user action, application work, image quality and hardware
path. Attribute an improvement only to differences the experiment isolates.
A client receiving an event, a page flip and light reaching a sensor are
three distinct observations.

Use the [desktop vision](../strategy/nucleus-desktop-vision.md) to choose the questions.
Reuse the [responsiveness protocol](../graphics/render-benchmarking.md#desktop-responsiveness)
for timings and the [hardware procedure](compositor/compositor-hardware-qualification.md) for physical
evidence. This plan adds independent workloads, reference sessions and
comparison controls. Keep Nucleus's correctness and regression gates in
force regardless of how another compositor performs.

## Phase 1 — Define the comparison before running it

Declare the primary metric, unit, direction, minimum user-relevant effect,
allowed uncertainty, workload, offered rate, duration, exclusions and
correctness checks for each question. Freeze the matrix before examining
candidate results. Include a typical desktop, a high-refresh gaming setup,
mixed-refresh outputs and a battery-powered laptop. Name the device pairs
used for rendering and scanout. Respect the hardware exclusion in the
[seat procedure](compositor/compositor-hardware-qualification.md#procedure).

| Reference | Relevant questions | Comparison boundary |
| --- | --- | --- |
| KWin with Plasma and Mutter with GNOME | Daily workflows, pacing, scale, capture, power and recovery | Include their normal shell and services in desktop runs. |
| Sway | Input, tiling, mixed outputs and fullscreen | Compare common actions and declare differences in decoration and effects. |
| Gamescope | Fullscreen pacing, input latency, scaling and gaming overhead | Record standalone and nested sessions separately. Name the outer compositor for every nested run. |
| Other Linux compositors such as Weston or Hyprland | Protocol control or a specific motion and interaction question | Add the reference for a declared question and preserve its exact configuration. |
| macOS and Windows | Visual continuity, interruption, docking, application and peripheral workflows | Replay equivalent tasks and report observable differences. Keep platform and hardware differences explicit. |

Keep two Linux profiles. The default profile asks what a user gets from a
normal session. The matched profile fixes comparable features, including
effects, synchronization, color, scale, tear policy and frame limits.
Preserve both. A feature unavailable on one endpoint is a capability result.
Do not disable necessary work on one side and count it as a speedup.

**Gate.** Publish the workload definitions and capability matrix with
the test inputs. Every row names its reference, primary observation,
controlled variables, invalidation conditions and evidence needed. Keep
qualitative experience observations separate from hardware rankings.

## Phase 2 — Build an independent Collider harness

Add Collider tasks for the measurement client, input driver, session
adapters, capture analysis and reports. Reuse production session and
hardware lanes. The same independently built client binary runs against
all Linux endpoints in a comparison. Use a standard client stack independent
of Nucleus's wire codec and generated handlers. Keep platform-specific
launch and observation adapters outside the workload. No compositor test
hook, private timing event or source patch participates in a comparative
result.

Pin reference packages, identify the actual executables, record package
sources and hashes and acquire dependencies on the host. Use isolated
session directories, profiles and buses. Keep other desktops' settings,
credentials and running sessions untouched. Serialize physical runs on
the same seat, arrange recovery before takeover and verify cleanup on
failure. Never benchmark alongside another build or competing measurement.
Require a fresh execution for each independent sample. Cached artifacts
identify prior observations.

Generate numbered inputs and distinct responding images. Verify sequence,
content and focus before accepting timings. Support a portable observation
path using application timestamps and an external display observation.
Collect richer system traces separately to explain differences. Use
fixture time for ordering, KMS for repeatability and physical hardware for
scanout, VRR, power and visible latency. Capture a no-instrumentation
control to estimate observer cost.

**Gate.** Reproduce identical client behavior on Nucleus and two independent
Linux implementations. Run an A/A comparison in separate fresh sessions.
Inject a known delay, omitted frame, duplicate response, bad image and
clock offset into the fixture. The report must detect each anomaly, refuse
invalid comparisons and preserve failures in the denominator. Verify seat,
process and descriptor recovery after interrupted runs.

## Phase 3 — Measure motion, input, scaling and fullscreen presentation

Drive the same input sequences and content at fixed refresh, variable
refresh where supported, and mixed refresh. Test the same display at the
same scan position. Separate cold starts, steady state and recovery from
idle. Record display processing settings and independent clock calibration.

| Workload | Observation and controls |
| --- | --- |
| Input to light | Drive a physical switch with a measured electrical trigger and observe the corresponding patch with a photodiode or calibrated high-speed camera. Report the timing error, sample position, panel response rule and unmatched triggers. |
| Cursor and window drag | Replay a path with reversals and a click during motion. Measure cursor lag, pointer-to-window separation, frame intervals, interrupted motion and final position. Include hardware and software cursor paths. |
| Animation and resize | Repeat a fixed-duration client animation and a separate native window interaction. Compare intended and observed trajectories, stale content, frame gaps and time to settle. Preserve native animation durations in default runs. |
| Mixed refresh | Animate both outputs, vary the load on one and move a window across them. Compare each output with its single-output control and count missed eligible presentations independently. |
| Fractional scaling | Use identical fonts, assets, checkerboards, thin rules, adjoining tiles and popups at 1, 1.25, 1.5, 1.75 and 2 where available. Verify physical size, edge spread, seams, crop and hotspot against a known reference. Include native Wayland and Xwayland separately. |
| Fullscreen gaming | Use a deterministic Vulkan workload and repeatable game replay. Hold scene, resolution, presentation mode, GPU clocks policy and frame cap constant. Measure frame-time tails, throughput, latency, submissions and copies during fullscreen, overlay, capture and return. |

For gaming, add a minimal direct KMS reference with the same rendering
workload where technically comparable. Record the actual plane, modifier,
synchronization and queue depth. Label the result as an end-to-end path
difference when presentation backends differ. Never infer compositor CPU
cost by subtracting two frame rates. Verify scanout with independent
evidence. Separate single-plane, multi-plane, mixed and fully composed
frames. Identify cross-device copies independently. Match the visible
overlay and its timing even where desktops use different plane assignments.

**Gate.** Run the applicable matched cases on KWin, Mutter, Sway and
Gamescope, retaining evidence by endpoint and path. Verify the pixels
before interpreting speed. Require calibrated physical evidence for every
input-to-light result. An unobserved path stays unclassified. Record the
first diverging stage for each reproducible loss where traces permit it.

## Phase 4 — Measure contention, capture, power and endurance

Repeat Phase 3 with CPU pressure, GPU pressure and both together. Fix
offered work and separately report the throughput each foreground task
achieves. Include a game on one display, an interactive application on
another, a controlled replay of compilation load and a screen share. Hold the competing
workload constant across sessions. Measure the change from each session's
own idle and unloaded runs as well as the absolute results.

- **Screen sharing.** Use the same portal consumer, source region, output
  mode, format, cursor mode and requested cadence. Compare capture off and
  on, then stall the reader. Record extra CPU and GPU work, delivered and
  dropped frames, copy latency, audio drift where applicable and effects
  on primary presentation. Check revocation and content exclusion.
- **Power.** Fix luminance, display timeout, radio state, power profile,
  battery condition, cooling and ambient conditions. Measure a settled
  static desktop, hardware cursor motion alone, the first drag from idle,
  sustained motion and return to idle. Record energy per completed task,
  absolute idle power, wakeups, throttling and temperature. State whether
  the meter covers the package, device or whole machine. Compare only
  equivalent measurement boundaries.
- **Memory and stability.** Account for the entire session process group
  and separately report clients, shared memory, GPU allocations and
  descriptors without double counting. Run a fixed-duration soak with
  repeated launches, resize, output and service churn, lock, capture and
  resume. Sample after warmup and after quiescence on every cycle. Report
  retained growth, peak use, crashes, recovery and unfinished operations.
- **Compatibility.** Replay independent application workflows from the
  [vision](../strategy/nucleus-desktop-vision.md#applications-can-stay-independent).
  Record client versions, negotiated capabilities, input and transfer
  outcomes, visual differences and recovery. Use structured observations
  for macOS and Windows. Explain any non-equivalent operation.

**Gate.** Include a complete baseline and recovery interval for every
stress condition. Reconcile dropped work with offered work. Report
security, accessibility and correctness failures independently of timing.
Mark missing instruments, unsupported capability combinations and
unavailable reference sessions explicitly. A missing observation cannot
support a positive claim.

## Phase 5 — Compare results and retain the evidence

Use repeated, paired sessions on the same machine. Randomize the order of
comparators within blocks and balance each pair's run order. Start with at
least ten independent matched pairs per primary contrast. Apply the
[sample and reporting rules](../graphics/render-benchmarking.md#acceptance-and-reporting)
to each endpoint separately. Preserve raw samples, warmup policy, environment,
run order, failures, rejected runs and reasons. Repeat contaminated runs
according to the predeclared rule.

Report the paired effect in native units and, where meaningful, percent.
Compute a 95% interval for the median paired effect by resampling independent
session pairs with a recorded seed. Keep the frames within each session
together. Treat separate machines as separate populations. Account for
multiple primary comparisons when making a combined claim. Publish the
analysis implementation and verify it against known synthetic distributions.

A lead requires a correct comparable result whose entire uncertainty
interval clears both the predeclared practical threshold and measured
repeatability margin. Apply the same rule to losses. Report inconclusive
results when precision is insufficient. Claim equivalence only when the
full interval lies inside the declared equivalence band. Never collapse
quality, power, latency and compatibility into one score.

Each report row names the observation and its scope. Use the following
fields so a reader can check an individual result without a summary score.

| Field | Contents |
| --- | --- |
| Question | Scenario, primary metric, unit, preferred direction and practical threshold |
| Conditions | Device pair, display mode, feature profile, application and session versions, actual path |
| Evidence | Artifact identifiers, independent pairs, usable observations, failures, omissions and calibration |
| Result | Per-endpoint values, paired effect, interval, repeatability margin and decision |
| Follow-up | First observed divergence, unresolved confounders, regression case and owning area |

**Gate.** Recreate the report from retained Collider inputs and measurements
without rerunning the desktop. Publish a per-scenario table with versions,
hardware, profiles, actual paths, units, sample counts, uncertainty and
limitations. Link reproducible deficits to the owning plan and preserve
each actionable case as a Nucleus regression. Give the
[client decision](wayland/swift-native-wayland-client-plan.md#replacement-decision)
the measured traces. A difference between desktops alone cannot attribute
a cost to a client binding.

## Phase 6 — Make comparisons repeatable

Keep fast client, analysis and fault fixtures in ordinary Collider
verification. Repeat affected physical cases when the renderer, protocol
stack, driver, hardware, reference version or workload changes. Treat
older results as historical observations. Use the same evidence rules
for improvements and regressions.

**Gate.** Demonstrate a clean rerun and a deliberately changed configuration
that invalidates reuse. Account for every declared row, retain the matched
Linux comparisons and mark any missing physical or platform evidence open.
Transfer the procedure, artifact locations and results index to
[render benchmarking](../graphics/render-benchmarking.md). Redirect the vision and
client decision to the retained evidence. Mark the plan complete and
remove it from active execution in [the inventory](../README.md).
