# Compositor hardware qualification

A result applies to the tested runtime, device pair, topology and display
mode. Keep the procedures here and the execution gate in
[residual qualification](../wayland/wayland-compositor-residual-qualification-plan.md#phase-3--qualify-physical-drm-behavior).
Use the [session tiers](../../architecture/nucleus-runtime-architecture.md#session-testing).
A simulated transition verifies policy. A physical claim requires a seat
observation on hardware offering the capability.

## Procedure

Run the applicable Collider fixture and GPU suites, then
`collider test 'session-kms.*'` and the relevant
`collider test 'session-seat.*'` cases. Use the shipped session and its
normal control, capture, input and trace interfaces. Coordinate seat use
before taking the display and arrange a recovery path before unplugging
the last output or suspending. Check which GPU owns the connector and
which devices are reserved for other workloads before selecting a pair.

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

## Display composition scenarios

Apply the [display measurements](../../graphics/render-benchmarking.md#display-work)
to the following cases. Use numbered, independently changing patterns
for every contributor. Check the scene before output conversion and
the displayed result separately. Where available, use DRM writeback
against the output color reference. Confirm the same plane assignment
with instrumentation removed. Report any assignment changed by writeback.
Keep physical pixel evidence open if only the compositor copy was checked.

1. **Reusable imports.** Rotate three explicit-sync buffers through
   fullscreen, overlay, windowed display and capture. Repaint all three
   with new contents. Delay a copy beyond a replacing flip, then reverse
   completion order. Confirm fresh pixels and no release before the last
   reader. Repeat on two outputs and check cold allocations after eviction.
2. **Idle clients.** Stop commits after displaying distinct SHM and
   DMA-BUF images. Replace the rendering context with an independent
   animation and capture pending. Uncover a hidden window afterward.
   Check the original pixels, focus and connection identities without a
   redraw. Record device loss separately. Exercise missing storage, a
   missing completion and a lock arriving mid-recovery in fixtures.
3. **Plane transitions.** Show a volume indicator and a notification
   over a fullscreen game. Repeat with a covering child, subtitles,
   floating video, a translucent edge and a backdrop. Check stacking,
   exposed background, crop, scale, cursor, capture and VRR at every
   transition. Repeat with night light, changed profiles and HDR where
   available. Force a shared-plane conflict, exhaustion and real commit
   rejection after a successful test in fixtures. Verify removal of
   every obsolete plane on fallback, lock and output replacement.
4. **Separate devices.** Run the [GPU placement comparison](#gpu-placement)
   on a physical pair with known import capabilities. Compare the qualified
   PRIME copy with direct import under the same client workload. Check the
   negotiated tranche, actual device handles, synchronization and release
   through a rejected import and display removal. Repeat with capture on
   a second output. A virtual display exercises the copy and rejection
   paths only.
5. **Power.** Fix brightness, mode, cooling and measurement boundary.
   After ten seconds idle, move only the hardware cursor over a static
   client. Follow with a drag, a shortcut starting motion, scrolling and
   sustained animation. Repeat each interaction directly from idle.
   Add direct scanout, capture and unexpected plane rejection. Record
   the first frame, whole-task energy and return to idle after each case.
   Repeat on battery and with an unavailable performance service.

## GPU placement

Keep the monitor on one GPU. Render first on that GPU, then on the
other GPU, then repeat the first run. Repeat with the cable on the
other GPU where supported. Hold mode, scale, client placement, scene
and power policy fixed. Verify the actual render node, connector owner
and scanout path in each run. Test a live cable move separately from a
fresh session. Preserving the monitor's mode and scale says nothing
about where composition runs.

On an exclusive seat, compare cursor motion, dragging and typing during
continuous full-output updates. Trace input dispatch, composition, copy
and fence completion through the flip. Record missed refreshes and tail
latency alongside PCIe width, negotiated speed, traffic in each direction
and GPU clocks. Repeat through idle, wake and lease expiry. For vkms,
also record the host desktop's GPU pair and activity. Both workloads
can compete for the same link even on separate seats.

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

The compositor already [requests cursor-only updates](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/RenderBridge.swift)
and [defers a busy plane to the flip](../../../compositor/compositor-core/Sources/NucleusRenderServerRuntime/Desktop.swift).
Preserve both cases when ownership moves. Run the
[responsiveness protocol](../../graphics/render-benchmarking.md#desktop-responsiveness)
with idle content, during continuous composition, under GPU contention
and while recording. Correlate input, authorized position, cursor-only or
combined commit and observed flip. Record missed primary deadlines, plane
fallback and hotspot error separately. Check that a cursor-only flip cannot
complete a pending scene or capture. Profile DMA-BUF cursor readback before
considering that optimization.

## Reference observations and open evidence

These measurements predate the next qualification. Bind new results to
the actual revision and hardware before making product claims.

- Niri `79d58912` rendered on an RTX 4070 Ti with a four-lane PCIe link.
  Moving the monitor to an RTX 4090 preserved 3840 × 2160 at 120 Hz and
  1.5× scale. The renderer stayed on the 4070 Ti. Its session logged one
  libinput dispatch delay in the preceding 38 hours and nine delays of
  22–62 ms in the first eight minutes after the move. Warnings began five
  seconds after hotplug and recurred after the [vkms runs](../../graphics/native-render-qualification.md#moving-the-physical-output)
  ended. Logging was rate limited. These warnings measure how late the
  compositor processed input. End-to-end latency requires a display trace.

  With the cable still on the 4090, a fresh Niri session rendered on the
  4090 at the same mode and scale. The user reported normal responsiveness
  and the first 30 seconds showed no dispatch warnings. This supports
  testing GPU placement as a cause. Restarting the session also reset
  client and compositor state.

  Both GPUs showed Niri activity during the slowdown. Transferring every
  pixel at four bytes per pixel each refresh would carry 3.98 GB/s in one
  direction. Actual traffic depends on damage, buffer placement and
  scanout. The cost of transfers and synchronization remains unmeasured.
  Run the [placement comparison](#gpu-placement) on Nucleus before
  applying this observation to its display policy.
- The ten-case seat run on an RTX 4070 Ti with a 4K 120 Hz VRR display
  covered VT return, formats and modifiers, fullscreen kitty scanout,
  slow-client VRR, delegated session ownership, supervision and plain
  and blurred window motion. Judge every presented frame during resize.
  A 20 ms sampling interval missed a single-frame texture jump. Compare
  each window component with the presented root frame, including content
  smaller than the target while the client responds.
- The same GPU's idle-to-motion test tiled twice after ten seconds idle
  each time. With the lease, both transitions presented every refresh
  and returned to 210 MHz and 12.3 W after the five-second hold. Without
  it the trace recorded six missed deadlines and gaps of 50 and 67 ms.
  A killed holder released its floor. Repeat lease and deadline-only
  checks separately.
- Color pipeline reference evaluation on an 18³ grid agreed within half
  a ten-bit code for the NVIDIA and vkms chains. vkms writeback matched
  within one code. The RTX 4070 Ti seat run exercised fullscreen kitty
  with night light and the primary plane's conversion of AB30 composition.
  Neither result proves native Nucleus application scanout.
- Final-pass tests used a 600 cd/m² peak and 203 cd/m² SDR white. Compare
  PQ output against the reference below the knee and beyond peak. For
  gain maps, check the base at headroom one, two and four times the base
  at two and four, and saturation at four for the test image at eight.
  Verify redraw after the headroom changes.

Carry forward the [unverified cases](../../architecture/nucleus-runtime-architecture.md#verification-boundary).
Record the KWin comparison, native fullscreen scanout, actual device-loss
retirement and full seat shutdown independently. Keep the Intel deadline
trace open until a suitable device supplies it.
