# Frame scheduling and presentation

Status: active. Phases 1 and 2 are complete. Phase 3 has single-output hardware evidence. Mixed displays remain open.

## Invariant

Each surface has one presentation clock. A request expresses demand.
A tick offers work toward a target. Submission, GPU completion, display
and release are distinct events. The host owns the clock and the final
drawable. A view inside a composed window shares its window's opportunity.
Keep the [runtime contract](../architecture/nucleus-runtime-architecture.md)
and [render execution order](render-concurrency-and-presentation-pipeline-plan.md)
authoritative for clock ownership and executor changes.

## Apple references

| Reference | Adopt | Boundary |
| --- | --- | --- |
| [CADisplayLink](https://developer.apple.com/documentation/quartzcore/cadisplaylink) | Follow the view and evaluate animations at the upcoming target. | A callback cannot prove display. |
| [CAFrameRateRange](https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange) | Negotiate preferences with the system. | Display modes, power and workload can change the delivered rate. |
| [CAMetalDisplayLink.Update](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/update) | Distinguish a drawable, a rendering deadline and predicted display time. | Other hosts may supply only a time or no drawable. |
| [Preferred latency](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/preferredframelatency) | Treat latency as a scheduling decision. | Buffer capacity bounds ownership independently. |
| [CAMetalLayer](https://developer.apple.com/documentation/quartzcore/cametallayer) | Keep acquisition and presentation with the surface owner. | An external image producer owns its intermediate textures. |
| [MTKView](https://developer.apple.com/documentation/metalkit/mtkview) | Support continuous, invalidated and explicit drawing. | Require a second consumer before creating a public GPU view. |

## Phase 1 — Audit the clocks

Complete. The Wayland grid follows presentation feedback, AppKit attaches
a display link to a view, Android passes the preferred Choreographer
timeline and Web advances a scene from browser animation callbacks.
A 120 Hz Wayland trace reported 8,333,333 ns while the producer updated
at about 60 Hz. A host target and a producer's simulation step can differ.
Both desktop adapters subtracted a full interval from the next target,
producing an expired deadline. The Mac preference also capped at 120 Hz.

## Phase 2 — Correct frame timing

Complete. The one-shot clock and cancellable view callbacks preserve a
supplied deadline and leave it absent when unknown. AppKit requests the
current screen's maximum when arming its link. The presentation grid,
display link and scene callbacks passed focused tests, including absent
and supplied deadlines. Both desktop release checks and staged consumers
passed. The [SDK report](../architecture/system-architecture-qualification.md)
records the getter change. Live mixed-display and variable-rate checks
remain in Phase 3.

## Phase 3 — Adapt demand and cadence

The [Linux host test](../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/LinuxHostPresentationTests.swift)
keeps one app running across virtual mode changes on a real GPU. Run
`gpuDRM_liveWindowChangesCadenceWithoutRestarting` in the GPU DRM lane.
The fixture records callbacks, targets and virtual flips independently.
Allow three settling frames per mode. Check the grid and forward progress
even under load. The observed medians in milliseconds on an RTX 4090 were

| Virtual mode | Target | Callback | Flip |
| --- | ---: | ---: | ---: |
| 60 Hz | 16.67 | 16.65 | 16.67 |
| 120 Hz | 8.33 | 8.36 | 8.33 |
| Adaptive up to 120 Hz | 8.35 | 8.35 | 8.33 |
| 60 Hz again | 16.67 | 16.62 | 16.67 |

The fixture's 2 ms polling delay gave 16.67 ms median flips at 120 Hz.
Reducing it to 250 µs during measurement avoided skipping repaint
deadlines. The adaptive run verified that the client stopped reporting
a fixed period. A virtual flip supplies no evidence of physical scanout.
The [runtime](../architecture/nucleus-runtime-architecture.md) records
how older compositors limit rate detection.

Focused checks passed for hidden and active siblings, withheld callbacks,
input during continuous drawing, invalidation, and changed or unknown
periods. [Physical Wayland checks](../desktop/compositor/compositor-hardware-qualification.md#presentation-checks-on-2026-12-16)
confirmed live 120 → 60 → 120 Hz changes and composed fullscreen VRR
on one output with SDK 0.20.0. SDK 0.21.0 also passed the
fullscreen workload without projecting a fixed grid from unflagged
version 3 feedback. The [fullscreen pacing checks](../desktop/compositor/compositor-hardware-qualification.md#fullscreen-pacing-on-the-same-display)
separate the client's requested target from the output's selected vblank
and cover a callback that precedes the associated flip.
Next move a live window between different physical refresh rates
on Wayland and AppKit. Compare callback, target and available presentation
feedback under variable load with VRR active. Check idle, hide and resume.
Keep browser throttling and Android timeline selection with their hosts.
Add a public preference only for a concrete smoothness and power tradeoff.

## Phase 4 — Bound GPU work

After [render concurrency Phase 3](render-concurrency-and-presentation-pipeline-plan.md#phase-3--separate-rendering-gpu-submission-and-display-ownership),
measure queue depth, submission cost, display latency and release separately.
Apply its Phase 6 overload policy. Inject a held image, slow GPU, resize,
cancellation and device loss. Require bounded ownership, forward progress
on release, no UI-thread fence waits and no catch-up burst of stale frames.
Compare stable divisors on fixed displays with variable-rate delivery before
choosing adaptive quality or latency policies.

## Phase 5 — Qualify GPU view ownership

Compare the existing external-image view with direct presentation for an
independent second workload. Keep a single final drawable owner and preserve
clipping, effects, accessibility and input. Verify an unused opportunity
returns its resources and a submitted image survives until consumer release.
Only generalize shared behavior with demonstrated savings and external
SDK tests. Leave a specialized view private otherwise.

## Phase 6 — Integrate compositor scheduling

After render concurrency Phase 7, correlate input, grant, commit, composition,
scanout and feedback across outputs. Compare standard Wayland with the
compositor's measured latch budget. Require a repeatable latency improvement
before exposing extra timing information. Preserve operation on independent
compositors and avoid inferring presentation from submission or buffer reuse.
Keep measurements under [render benchmarking](render-benchmarking.md).
