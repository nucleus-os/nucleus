# Desktop competitive benchmarking

Status: active. Start after Phase 6 of [native shell completion](shell/native-shell-completion-plan.md).
The [Wayland client decision](wayland/swift-native-wayland-client-plan.md#replacement-decision)
follows this plan.

## Invariant

Compare the same user action, application work, image quality and hardware
path. Attribute an improvement only to differences the experiment isolates.
A client receiving an event, a page flip and light reaching a sensor are
three distinct observations.

Use the [desktop vision](../strategy/bitmeadow-desktop-vision.md) to choose the questions.
Reuse the [responsiveness protocol](../graphics/render-benchmarking.md#desktop-responsiveness)
for timings and the [hardware procedure](compositor/compositor-hardware-qualification.md) for physical
evidence. This plan adds independent workloads, reference sessions and
comparison controls. Keep Bitmeadow's correctness and regression gates in
force regardless of how another compositor performs.

Compare complete compositor sessions. A result for niri includes its
layout, renderer and scheduling choices alongside Smithay. Sway and
Umbriel both use wlroots but make different scene and rendering choices.
Their results describe those configurations. A difference between them
cannot identify the cost of wlroots, Smithay or a programming language.

## Phase 1 — Define the comparison before running it

Declare the primary metric, unit, direction, minimum user-relevant effect,
allowed uncertainty, workload, offered rate, duration, exclusions and
correctness checks for each question. Freeze the matrix before examining
candidate results. Include a typical desktop, a high-refresh gaming setup,
mixed-refresh outputs and a battery-powered laptop. Name the device pairs
used for rendering and scanout. Follow the
[seat procedure](compositor/compositor-hardware-qualification.md#procedure)
and respect each host's device restrictions.

| Reference | Relevant questions | Comparison boundary |
| --- | --- | --- |
| KWin with Plasma and Mutter with GNOME | Daily workflows, pacing, scale, capture, power and recovery | Include their normal shell and services in desktop runs. |
| Sway with wlroots | Input, tiling, mixed outputs and fullscreen | Compare common actions and declare differences in decoration and effects. |
| niri with Smithay | Drag reversals, mixed-refresh pacing and fractional scale | Match client motion across displays. Record native scrolling transitions separately from common window operations. |
| Umbriel with wlroots and UmbrielFX | Animated windows, translucent surfaces, fullscreen overlays and sharing | Include Noctalia for desktop workflows. Record its version and keep native shell interactions separate from the common client workload. |
| Gamescope | Fullscreen pacing, input latency, scaling and gaming overhead | Record standalone and nested sessions separately. Name the outer compositor for every nested run. |
| Hyprland | Animation interruption, blur, shadows and frame pacing under GPU pressure | Limit the comparison to motion and effects. Record the affected area, duration and visible effect. |
| Other Linux compositors such as Weston | A specific protocol control | Add a reference only for a declared question and preserve its exact configuration. |
| macOS and Windows | Visual continuity, interruption, docking, application and peripheral workflows | Replay equivalent tasks and report observable differences. Keep platform and hardware differences explicit. |

Keep two Linux profiles. The default profile asks what a user gets from a
normal session. The matched profile fixes comparable features, including
effects, synchronization, color, scale, tear policy and frame limits.
Preserve both. A feature unavailable on one endpoint is a capability result.
Do not disable necessary work on one side and count it as a speedup.

Treat niri and Umbriel as primary references alongside Sway, KWin,
Mutter and Gamescope. Match Bitmeadow, niri and Umbriel on input latency,
drag reversals, animations under GPU load, mixed refresh, fractional
scaling, fullscreen video and screen sharing. Compare idle GPU activity,
power and session memory on those same systems. Select the relevant
workloads and devices for each other reference. Declare primary
comparisons and their [sampling rules](#phase-5--compare-results-and-retain-the-evidence)
before collecting data.

**Gate.** Publish the workload definitions and capability matrix with
the test inputs. Every row names its reference, primary observation,
controlled variables, invalidation conditions and evidence needed. Keep
qualitative experience observations separate from hardware rankings.

## Phase 2 — Build an independent Collider harness

Add Collider tasks for the measurement client, input driver, session
adapters, capture analysis and reports. Reuse production session and
hardware lanes. The same independently built client binary runs against
all Linux endpoints in a comparison. Use a standard client stack independent
of Bitmeadow's wire codec and generated handlers. Keep platform-specific
launch and observation adapters outside the workload. No compositor test
hook, private timing event or source patch participates in a comparative
result.

Pin reference packages, identify the actual executables, record package
sources and hashes and acquire dependencies on the host. Record resolved
Smithay and wlroots versions, the UmbrielFX revision, downstream patches,
renderer, shell and portal backend. Verify from the running session that
every desktop renders on the [GPU that drives the display](compositor/compositor-hardware-qualification.md#gpu-placement),
as Bitmeadow does, including after a hotplug or restart. Exclude a run that
moves frames between GPUs.

Use isolated session directories, profiles and buses. Keep other desktops' settings,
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

**Gate.** Reproduce identical client behavior on Bitmeadow and two independent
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
| Animation and resize | Repeat a fixed-duration client animation and a separate native window interaction. Reverse mid-transition. Compare intended and observed trajectories, stale content, frame gaps and time to settle. Preserve native animation durations in default runs. |
| Effects | Move a translucent panel across changing content. Match coverage, scale, blur, shadows and clipping where possible. Check the exposed pixels and record frame intervals and GPU work with and without each supported effect. |
| Mixed refresh | Animate both outputs, vary the load on one and move a window across them. Compare each output with its single-output control and count missed eligible presentations independently. |
| Fractional scaling | Use identical fonts, assets, checkerboards, thin rules, adjoining tiles and popups at 1, 1.25, 1.5, 1.75 and 2 where available. Verify physical size, edge spread, seams, crop and hotspot against a known reference. Include native Wayland and Xwayland separately. |
| Fullscreen video | Replay the same timed video with a transient overlay of fixed size and duration. Check audio drift, missed video frames, focus, HDR, plane transitions and recovery against uninterrupted playback. Exercise [native edge reveal](compositor/compositor-hardware-qualification.md#fullscreen-video-and-edge-reveal) separately where available. |
| Fullscreen gaming | Use a deterministic Vulkan workload and repeatable game replay. Hold scene, resolution, presentation mode, GPU clocks policy and frame cap constant. Measure frame-time tails, throughput, latency, submissions and copies during fullscreen, overlay, capture and return. |

For gaming, add a minimal direct KMS reference with the same rendering
workload where technically comparable. Record the actual plane, modifier,
synchronization and queue depth. Label the result as an end-to-end path
difference when presentation backends differ. Never infer compositor CPU
cost by subtracting two frame rates. Verify scanout with independent
evidence. Separate single-plane, multi-plane, mixed and fully composed
frames. Match the visible
overlay and its timing even where desktops use different plane assignments.

**Gate.** Run the applicable matched cases on KWin, Mutter, Sway, niri,
Umbriel and Gamescope, plus motion and effects on Hyprland. Retain
evidence by endpoint and path. Verify the pixels before interpreting
speed. Require calibrated physical evidence for every
input-to-light result. An unobserved path stays unclassified. Record the
first diverging stage for each reproducible loss where traces permit it.

## Phase 4 — Measure contention, capture, power and endurance

Repeat Phase 3 with CPU pressure, GPU pressure and both together. Fix
offered work and separately report the throughput each foreground task
achieves. Include a game on one display, an interactive application on
another, a controlled replay of compilation load and a screen share.
Repeat interrupted animations under GPU pressure with the same visible
effects. Hold the competing workload constant across sessions. Measure
the change from each session's own idle and unloaded runs as well as
the absolute results.

- **Screen sharing.** Use the same portal consumer, source region, output
  mode, format, cursor mode and requested cadence. Compare capture off and
  on, then stall the reader. Record extra CPU and GPU work, delivered and
  dropped frames, copy latency, audio drift where applicable and effects
  on primary presentation. Check revocation and content exclusion.
- **Power.** Fix luminance, display timeout, radio state, power profile,
  battery condition, cooling and ambient conditions. Measure a settled
  static desktop, hardware cursor motion alone, the first drag from idle,
  sustained motion and return to idle. Record energy per completed task,
  absolute idle power, GPU busy time, wakeups, throttling and temperature.
  State whether the meter covers the package, device or whole machine.
  Compare only equivalent measurement boundaries.
- **Memory and stability.** Account for the entire session process group
  and separately report clients, shared memory, GPU allocations and
  descriptors without double counting. Run a fixed-duration soak with
  repeated launches, resize, output and service churn, lock, capture and
  resume. Sample after warmup and after quiescence on every cycle. Report
  retained growth, peak use, crashes, recovery and unfinished operations.
- **Compatibility.** Replay independent application workflows from the
  [vision](../strategy/bitmeadow-desktop-vision.md#applications-can-stay-independent).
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

### Investigate a difference

For a repeatable gap, first check client work, visible output, GPU
placement and the presentation path. Use separate traces to locate
the first difference. If a decision depends on one mechanism in
Smithay or wlroots, isolate just that mechanism with identical inputs
and a correctness check. For example, replay the same sparse edits and
compare damage regions, CPU cost and pixels redrawn. Verify a proposed
change in Bitmeadow against the original session workload.

Keep the focused reproducer with the affected subsystem. Avoid
maintaining miniature compositors for a general framework ranking.
When the cause remains uncertain, report the observed session difference
and the missing evidence.

**Gate.** Recreate the report from retained Collider inputs and measurements
without rerunning the desktop. Publish a per-scenario table with versions,
hardware, profiles, actual paths, units, sample counts, uncertainty and
limitations. Link reproducible deficits to the owning plan and preserve
each actionable case as a Bitmeadow regression. Give the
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
