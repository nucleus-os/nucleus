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

This phase is the single owner of physical DRM and session qualification.
Other plans that need a hardware session check (the daily-driver shell, screen
recording, and Linux package qualification) add their scenarios here rather
than restating the procedure.

Hosted CI runs every portion that needs no physical GPU: the gpu-drm lane
exercises KMS against vkms and the gpu-headless lane renders on lavapipe, so
hotplug, final-output removal, pause/resume, client disconnect storms, and
teardown are per-revision gates there. The physical portion runs by hand on the
developer's Linux machine, on the RTX 4070 Ti that drives its desktop; the RTX
4090 is reserved for AI work and no build, test, or qualification opens it.
By hand, exercise startup, output hotplug, final-output removal, VT
pause/resume, suspend/resume, direct-scanout transitions, mixed modifiers,
cursor planes, client disconnect storms, and clean session shutdown, plus the
scenarios other plans register here. The record names the revision, driver,
kernel, and seat provider.

Gate: the compositor remains responsive, reports exact presentation state, and
releases all DRM, DMA-BUF, fence, Wayland, input, and renderer resources, in
hosted CI for the vkms and lavapipe portions and in the hand record for the
physical portion.

## Phase 4 — Close the hardening record

Status: deferred until Phase 3 is complete.

Move residual invariants into the compositor architecture and protocol
documents and remove this qualification plan.
