# Compositor hardware qualification

A result applies to the tested runtime, device pair, topology and display
mode. Keep the procedures here and the execution gate in
[residual qualification](wayland-compositor-residual-qualification-plan.md#phase-3--qualify-physical-drm-behavior).
Use the [session tiers](nucleus-runtime-architecture.md#session-testing).
A simulated transition verifies policy. A physical claim requires a seat
observation on hardware offering the capability.

## Procedure

Run the applicable Collider fixture and GPU suites, then
`collider test 'session-kms.*'` and the relevant
`collider test 'session-seat.*'` cases. Use the shipped session and its
normal control, capture, input and trace interfaces. Coordinate seat use
before taking the display and arrange a recovery path before unplugging
the last output or suspending. The RTX 4090 is reserved for AI work.
Never select or open it for qualification.

Start each case from a known visible pattern with a focused input client.
Record an idle interval, exercise the transition with a frame in flight,
then repeat after the output settles. Follow the same surface through
recovery or verify its specified terminal outcome. Check input, frame
feedback, pixels and resource counts before and after. Repeat transitions
until the high-water mark stabilizes and report the actual repetition count.

| Scenario | Evidence required |
| --- | --- |
| Topology | KMS removes and restores outputs, including the last one where supported. Seat hot-unplugs and reconnects at a changed mode and scale. The session survives headless, retires old presentations and accepts input on return. |
| Mixed refresh | Animate and capture on different outputs. Stall one flip. The other output keeps its own cadence, damage and feedback. Move a surface across the boundary and retire both uses. |
| Cursor | On seat, replace an asymmetric cursor, cross differently scaled outputs and force plane rejection. Check hotspot, clipping, fallback and return to the plane with no duplicate image. Verify cursor-inclusive and cursor-free copies separately. |
| DMA-BUF | Exercise supported and rejected format and modifier combinations, including mixed devices where available. Correlate atomic test, real commit, framebuffer creation and GEM retirement. No implicit-sync buffer enters direct scanout. |
| Promotion | On seat, present an opaque fullscreen pattern at integer and fractional scales. Observe zero compositor GPU submissions without capture. Map a popup, animate, hand off the surface and lock. Each transition displays the correct first eligible frame. |
| Capture | Copy a direct frame and a repeated frame with no damage. Scanout stays active. Verify copy pixels, acquire ordering and release only after both copy and scanout retire. Revoke capture under lock and check for stale content. |
| VRR | Record connector support, requested and applied state, flip intervals and modeset outcomes. Test stable fixed refresh after persistent VRR failure in a deterministic fixture and verify actual transitions on capable hardware. |
| Session | Switch VT, pause, suspend and resume with active clients and pending capture. Replace DRM identities in fixtures and exercise available physical recovery paths. Ignore late completions from the old generation. Present fresh content or remain securely locked. |
| Pressure and loss | Repeat connection churn, device loss and shutdown with pending work. Inject deterministic device failure in the backend fixture. Check real recovery where supported. No duplicate completion or leaked descriptor, fence, framebuffer or client owner survives teardown. |
| Wake from idle | Trace the first composite after idle on a driver implementing fence deadlines, including Intel graphics. Demonstrate deadline delivery with fence deadlines alone. Record any performance lease separately on other hardware. |

## Evidence record

Record runtime and test digests, scenario, tier, run identifier, kernel,
driver, display and render devices, seat provider, connector and mode,
modifier, refresh and scale, synchronization path and negotiated features.
Correlate scene revision, output generation, submission, page flip,
presentation outcome and final buffer release. Retain redacted traces,
pixel comparisons, deadline counts, resource deltas and recovery outcome.

Mark each result passed, failed or unobserved with the exact missing
capability. An unsupported feature's explicit rejection can pass its
negative case. Its positive hardware case stays open. Repeat affected rows
after changes to the renderer, protocol endpoint, shell, driver or package
cohort. A prior run cannot qualify different binaries.

## Cursor and presentation independence

The compositor already [requests cursor-only updates](../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/RenderBridge.swift)
and [defers a busy plane to the flip](../compositor/compositor-core/Sources/NucleusRenderServerRuntime/Desktop.swift).
Preserve both cases when ownership moves. Run the
[responsiveness protocol](render-benchmarking.md#desktop-responsiveness)
with idle content, during continuous composition, under GPU contention
and while recording. Correlate input, authorized position, cursor-only or
combined commit and observed flip. Record missed primary deadlines, plane
fallback and hotspot error separately. Check that a cursor-only flip cannot
complete a pending scene or capture. Profile DMA-BUF cursor readback before
considering that optimization.
