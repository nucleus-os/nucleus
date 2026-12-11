# Wayland compositor residual qualification plan

Status: active.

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

Status: active.

Run the existing protocol, topology, surface, XDG, seat, DMA-BUF, presentation,
and pause/resume suites. Exercise malformed requests, disconnect during callback,
output removal during presentation, final-output removal, device loss, and
resume with replaced DRM identities. Add diagnostics before changing behavior.

Gate: every remaining issue is represented by a reproducible behavioral test or
a captured physical-hardware trace.

## Phase 2 — Correct reproduced lifecycle defects

Status: deferred until Phase 1 is complete.

Fix only failures established in Phase 1. Preserve one owner per resource,
generation-check late callbacks, cancel pending work during teardown, and keep
protocol errors scoped to the offending client.

Gate: the new regression tests and the complete compositor test graph pass.

## Phase 3 — Qualify physical DRM behavior

Status: deferred until Phase 2 is complete.

The [seat tier of session testing](nucleus-runtime-architecture.md#session-testing)
owns physical DRM and session qualification, and the KMS tier owns what vkms
models. Other plans that need a hardware session check (the daily-driver
shell, screen recording, and Linux package qualification) add their scenarios
there as tests. This phase adds the scenarios residual hardening needs and no
test covers yet: final-output removal, VT pause and resume, suspend and resume,
mixed modifiers, cursor planes, client disconnect storms, and clean session
shutdown, each as a KMS-tier test where vkms models it and a seat-tier test
otherwise. On a machine whose driver implements fence deadlines (Intel
graphics), a traced seat run shows the first composite after idle meeting
its deadline through the
[fence deadlines](nucleus-runtime-architecture.md#gpu-clocks) alone. The RTX 4090 is reserved for AI work; no build, test, or
qualification opens it.

Gate: the compositor remains responsive, reports exact presentation state, and
releases all DRM, DMA-BUF, fence, Wayland, input, and renderer resources in
those tests.

## Phase 4 — Close the hardening record

Status: deferred until Phase 3 is complete.

Move residual invariants into the compositor architecture and protocol
documents and remove this qualification plan.
