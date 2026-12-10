# Output topology ownership plan

Status: active. Phase 1 is complete; Phase 2 is next. This plan precedes Phase 5 of the
[presentation clock plan](presentation-clock-plan.md), which builds each
output's clock and the window scene's tests on this plan's owner and virtual
backend.

## Invariant

One owner, `OutputTopology`, applies, advertises, changes, and withdraws every
output. It holds each output's applied state as one immutable `OutputState`
value per output generation. That value carries:

- the connector name, make, model, and serial;
- the mode, refresh, and physical size;
- the logical placement, integer and fractional scale, and transform;
- adaptive sync, and whether the output is enabled.

Every representation of an output reads that value and keeps no copy it can
change: the server layout's `Display`, the `wl_output` and `xdg_output`
objects, wlr-output-management heads, the renderer's output binding,
screencopy, and each surface's entered outputs and preferred scale.

An `OutputBackend` supplies the hardware facts and reports presentation. The
DRM backend serves a session; the virtual backend serves tests and headless
runs. A test builds outputs and presents frames through the same owner and
backend contract a session does, never by writing a representation directly.

## State today

`OutputTopologyReconciler` is the main writer, but each output exists as three
separately held copies:

- the renderer binding and `RenderCore.outputTargets`;
- the layout's `Display`;
- `WlOutput.info`.

Per-frame consumers read `Display`, protocol consumers read `WlOutput`, and
screencopy reads both. Two more paths write representations directly:

- **`seedRouter`.** The bring-up's initial reconcile runs before the Wayland
  router activates, so `advertise` does nothing. `seedRouter` then
  re-advertises from the layout and drops `adaptiveSyncEnabled`.
- **Test-only entry points.** `ServerHost.displayAdd`, `displayRemove`, and
  `displayConfigure` have no production caller. `displayAdd` places outputs
  with its own heuristic, and `displayConfigure` changes only the layout. The
  test fixture's `addOutput` and `presentFrame` wire outputs and fake
  presentation by hand. Fifteen test files construct outputs this way, and
  `OutputTopologyReconciler` itself has no tests.

Defects that follow from this:

- **Config names never match.** Outputs are named `DRM-<connector id>`, while
  the configuration documents `DP-1` and `HDMI-A-1`. A configured output entry
  never matches.
- **Startup ignores configuration.** `outputOverrides` is installed after the
  initial reconcile and nothing reconciles again, so configured scale and
  position wait for a reload, resume, or protocol change.
- **Preferred scale goes stale.** It is recomputed only when a surface's set of
  entered outputs changes, so a surface that stays on an output whose scale
  changed keeps the old scale.
- **Scale and position changes reattach KMS.** A scale or position change
  retires and reattaches every output in an atomic modeset.
- **Reload keeps protocol overrides.** A configuration reload leaves
  `protocolOverrides` in place, though the reconciler's own comment says a
  reload replaces them.
- **Removal skips the gesture policy.** The production removal path never
  calls `gestureOutputWillRemove`; only the test-only `displayRemove` does.
- **Enabled is stored but never read.** `DisplayConfiguration.enabled` has no
  reader. wlr-output-management always reports `enabled=1` and rejects
  `disable_head`.
- **Failed attaches vanish.** An added output whose attach fails leaves no
  record or diagnostic beyond a log line.

## Phase 1 — Put outputs behind a backend (complete)

`OutputBackend` is a `package` protocol on the main actor in
NucleusCompositorRenderRuntime, the contract the reconciler used through the
DRM runtime, made explicit:

- `proposeTopology()` returns the connected outputs' hardware facts;
  `retire(_:)` and `attach(_:_:)` apply them, and `commit(generation:appliedOutputIDs:)`
  makes them current. Phase 2 adds the connector name, make, model, serial,
  and adaptive-sync capability to those facts.
- `renderOutputs(_:)` submits a frame on each due output, aimed at its target.
- Every submitted frame reports to the `OutputPresentationSink`, which
  `CompositorRuntime` implements: submitted, presented, or discarded, each
  carrying the output generation and submission identity.

`DRMOutputBackend` is the former render runtime: DRM discovery, planning,
attach, retirement, and rendering, unchanged, with its presenter's callbacks
routed to the sink. `DisplayFrameDemand` reads animation and presentation
state from the retained tree, not from a backend.

`VirtualOutputBackend` declares outputs from values and connects, changes, or
disconnects them on request, with attach and retirement failures a test can
inject. Without a render device it evaluates the tree's animations at each
frame's target, runs the frame plan, and reports the client surfaces that plan
samples. A test clock presents each submitted frame at its target; a frame
still in flight when its output retires is discarded. A paced clock that
follows each output's refresh lands with its first consumer, the output clock
of Phase 5 of the presentation clock plan.

The frame plan now drops draws that fall wholly outside the output, so a
frame's sampled surfaces are those it shows. Before, every output's frame
sampled every window, so the first output to present completed a window's
presentation feedback even when the window was on another output.

Gate evidence:

- `OutputTopologyTests` over the virtual backend: hotplug beside the first
  output and removal to `suspendedNoOutputs`; a mode change reattaching in
  place; attach failure of an added and of a changed output; a failed
  retirement keeping the applied topology; a draining retirement completing
  on retry.
- `VirtualOutputPresentationTests`: a frame reports exactly the surfaces its
  plan samples on each of two outputs, presents at its target and not
  before, and an unchanged scene submits nothing more; a frame in flight is
  discarded when its output retires. Presentation feedback on the wire,
  through the backend, is checked in Phase 3, when the Wayland suites drive
  their outputs through it.
- `FrameSamplingTests`: a window on one output is not sampled by its
  neighbor; a window straddling the edge is sampled by both.
- The DRM path: `gpu-drm.linux-x86_64` and `gpu-headless.linux-x86_64` pass,
  as do the compositor, Linux host, and shell lanes and `apple-gpu.macos-arm64`.

## Phase 2 — Hold one value per output

- **`OutputState` is the record.** The reconciler, renamed `OutputTopology`,
  stores each output's `OutputState` and its generation.
  - `Display` and `WlOutput` hold the current `OutputState` and replace it
    whole on change.
  - `WlOutput.info` and the layout's per-display fields that duplicate it are
    deleted.
  - Surface membership and preferred scale both read `OutputState`.
- **Scale and placement apply without a modeset.** A change of scale,
  fractional scale, or position updates the layout, the protocol objects, and
  the renderer's output geometry, and sends `preferred_buffer_scale` and
  fractional-scale updates to every surface entered on that output. Only a
  change of mode, CRTC, or planes retires and reattaches the output in KMS.
  `reconcile(forceReattach:)` is deleted.
- **Names come from the connector.** Names are the kernel's connector type
  and type index (`DP-1`, `HDMI-A-1`, `eDP-1`), matching the
  [configuration system](compositor-configuration-system.md). Descriptions
  come from the EDID's make, model, and serial.
- **One startup path.** Bring-up installs configuration overrides and
  activates the Wayland router before the first reconcile, so the first
  attach applies configuration and advertises. `seedRouter`'s output
  re-advertisement is deleted.
- **Overrides have one precedence.** A configuration reload replaces
  protocol overrides, as wlr-output-management changes are session-temporary.
- **Enabled is real.** A connected output with `enabled = false`, from
  configuration or wlr-output-management `disable_head`, is retired from KMS
  and withdrawn from the layout and Wayland. It stays listed as a disabled
  head and can be enabled again. The last enabled output cannot be disabled;
  that request fails with the protocol's `failed` event.
- **Removal is one sequence.** Removal runs the gesture policy's
  output-will-remove, window migration, protocol withdrawal, and renderer
  release in one order, whether the output was unplugged, disabled, or lost a
  failed attach.
- **Failed attaches are reported.** A failed attach records a typed reason on
  the head the output-management protocol reports and in the session log, and
  leaves no other representation.

Gate: tests over the virtual backend for:

- a configured `DP-1` scale and position applied at startup;
- a scale change reaching a surface that stays on the output, without a
  modeset;
- reload clearing a protocol override;
- disabling and enabling a head, and refusing to disable the last;
- removal migrating windows and running the gesture policy;
- a failed attach leaving no layout display, global, or binding.

The `NucleusCompositor*` lanes pass.

## Phase 3 — Drive every test output through the owner

- **The fixture.** `WaylandRouterTestFixture` builds its runtime over
  `VirtualOutputBackend` through the production bring-up path. Its `addOutput`
  and `presentFrame` are deleted, and tests declare outputs and step
  presentations through the backend.
- **The other suites.** The server, window manager, gesture policy, Wayland
  conformance, text-input wire, drag-and-drop, data-control, and Linux host
  presentation suites move to the fixture or to the backend directly.
- **Deleted APIs.** `ServerHost.displayAdd`, `displayRemove`, and
  `displayConfigure` are deleted, and so is the `logicalXSpecified`
  placement heuristic.

Gate: every migrated suite passes in the `NucleusCompositor*` and
`NucleusWindowClient*` lanes and the integration lanes, with the deleted
entry points gone. A client's frame submitted and presented through the
backend completes its `wp_presentation` feedback and frame callback on the
output the window is on, and not on its neighbor.

## Phase 4 — Composite virtual outputs for pixel tests

With a render device, `VirtualOutputBackend` composites each frame into an
offscreen target through `RenderCore`, as the headless renderer lanes do, and
a test reads back the presented pixels of an output or a surface's region of
it. This completes the readback the
[Linux application host plan](linux-app-host-plan.md) defers to its Phase 3:
the Linux host presentation test reads back an application's window, and the
external-image test reads back a producer's frame between sibling views.

Gate:

- `gpuHeadless_` tests read back a known application frame and a
  client-surface composition at fractional scale.
- `collider test gpu-headless` and `collider test gpu-drm.linux-x86_64` pass.
- The durable output-ownership rules move into the
  [shell-agnostic compositor boundary](shell-agnostic-compositor-architecture.md),
  and this plan completes.
