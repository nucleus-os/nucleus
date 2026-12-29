# NVIDIA display compatibility

Status: active. Phase 1 complete. Phase 2 in progress.

Keep a single presentation clock and submission lifecycle. A driver can
complete a frame without identifying the refresh that showed it.

## Phase 1 — Admit by capability

Complete. The [DRM adapter](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmCaps.swift)
distinguishes ordinary NVIDIA controllers from the complete image ABI.
Renderer tests cover device consistency, replacement, untrusted dates and
counts, cursor qualification and color fallback. The existing software
wait enforces earliest presentation on stock.

## Phase 2 — Exercise both drivers

Repeat the [display checks](compositor-hardware-qualification.md#admission-checks)
on the same machine and kernel with patched and stock 620.85.02.
Verify the selected path, client feedback, direct and composed content,
motion, variable refresh, session recovery and the receiving desktop.
Record failures by capability. A patched driver with hidden properties
can test compositor decisions only.

## Phase 3 — Publish qualification

Record the tested combinations and remaining gaps in the
[display matrix](compositor-hardware-qualification.md#qualified-display-paths).
Compare application response to completion separately from calibrated
presentation. Keep each unmeasured configuration outside the claim.
