# Wayland compositor residual qualification plan

Status: active. Start after Phase 9 of [view pixel alignment](../../frameworks/ui/view-pixel-alignment-plan.md).

## Invariant

The compositor publishes truthful protocol state, owns every Wayland and DRM
resource through one explicit lifecycle, reconciles output changes atomically,
and never acknowledges presentation before the corresponding DRM completion.
Headless, paused, resumed, device-loss, output-removal, and hostile-client paths
remain valid states rather than exceptional alternate implementations.

Topology planning and reconciliation, pause/resume, redraw demand, presentation
generations, surface transactions, synchronized subsurfaces, XDG configure
tracking, dynamic seat capabilities, DMA-BUF validation, and DRM clock handling
are implemented with behavioral tests. The earlier source-audit phases are
complete and are not repeated.

## Phase 1 — Reproduce only residual failures

Run the existing protocol, topology, surface, XDG, seat, DMA-BUF, presentation,
and pause/resume suites. Exercise malformed requests, disconnect during callback,
output removal during presentation, final-output removal, device loss, and
resume with replaced DRM identities. Add diagnostics before changing behavior.

Build an evidence table for the [hardware scenarios](../compositor/compositor-hardware-qualification.md).
Reuse matching results from [presentation failure cases](../compositor/compositor-hardware-qualification.md#presentation-failure-cases),
server, desktop concurrency, render and pixel qualification. Repeat the
[contention matrix](../../graphics/render-benchmarking.md#desktop-responsiveness)
for paths changed by pixel alignment. Attribute each miss to a specific
owner and distinguish an unready buffer from delayed CPU service. Identify
missing transitions and run the applicable fixtures with an outstanding
commit, pending buffer release and active input. Record which assertions
need a physical display. A missing observation is a coverage gap.

Gate: every remaining issue is represented by a reproducible behavioral test or
a captured physical-hardware trace.

## Phase 2 — Correct reproduced lifecycle defects

Fix only failures established in Phase 1. Preserve one owner per resource,
generation-check late callbacks, cancel pending work during teardown, and keep
protocol errors scoped to the offending client.

Gate: the new regression tests and the complete compositor test graph pass.

## Phase 3 — Qualify physical DRM behavior

Run the [hardware procedure and evidence matrix](../compositor/compositor-hardware-qualification.md).
Register automated scenarios in the existing KMS or seat tier. Reserve
attended steps for physical actions the harness cannot perform. Record
unavailable capabilities explicitly. A failed case requires a regression,
the correction and a repeat of affected cases before this gate closes.
Keep the physical matrix available for shell, screen recording, client
and package qualification after this plan closes.

Gate: the compositor remains responsive, reports exact presentation state, and
releases all DRM, DMA-BUF, fence, Wayland, input, and renderer resources in
those tests.

## Phase 4 — Close the hardening record

Move residual invariants into the compositor architecture and protocol
documents. Retain [the hardware procedure](../compositor/compositor-hardware-qualification.md) and
link its evidence from the runtime and CI contracts. Redirect later plans
to that procedure, mark this plan complete and remove its active entry
from [the inventory](../../README.md).
