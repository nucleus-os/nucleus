# Output topology ownership plan

Status: active. Phases 1 and 2 are complete; Phase 3 is next. This plan precedes Phase 5 of the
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

`OutputTopology` owns every production output through `OutputBackend`, and
each output is one `OutputState` (Phases 1 and 2). Tests still reach outputs
around the owner:

- `ServerHost.displayAdd`, `displayRemove`, and `displayConfigure` have no
  production caller. `displayAdd` places outputs with its own heuristic, and
  `displayConfigure` changes only the layout.
- `WaylandRouterTestFixture.addOutput` applies an `OutputState` to the layout
  and the Wayland runtime by hand, and its `presentFrame` fakes presentation.
- The Wayland conformance tests build `WlOutput`s directly from
  `testOutput` states.

So no test yet observes a client receiving what the owner applies.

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

## Phase 2 — Hold one value per output (complete)

- **`OutputState` is the record.** `OutputTopology` (formerly the
  reconciler) holds one record per connected output: the backend's
  `ConnectedOutput`, the applied `OutputState`, the attachment, the last typed
  `OutputAttachFailure`, and the output's home position. `Display` and
  `WlOutput` hold an `OutputState` and replace it whole. The Wayland
  `OutputInfo`, `DisplayConfiguration`, the layout's duplicated per-display
  fields, and the fingerprint diff are deleted.
- **Scale and placement apply in place.** `OutputBackend.reconfigure` updates
  the renderer's output geometry; the layout, the Wayland output, and every
  surface overlapping it (`preferred_buffer_scale` and fractional scale)
  follow the new state. Only a change of mode, CRTC, or planes, or a session
  resume that left the binding stale (`ConnectedOutput.driven`), modesets.
  `forceReattach` is deleted.
- **Names come from the connector**, and make, model, and serial from the
  EDID through `libdisplay-info`, a declared package of the Linux role.
- **One startup path.** Bring-up activates the router and adopts the
  configuration before the first reconcile; `seedRouter` is deleted.
- **One precedence.** A display tool's change, else the configuration entry
  for the connector, else the session default scale and the output's home.
  An output's home is fixed when it first joins, so neighbors coming and
  going never move it, and a replug returns it there. Adopting a
  configuration clears display tools' changes.
- **Enabled is real.** `OutputConfig.enabled` and `disable_head` retire and
  withdraw an output while it stays listed as a disabled head. A
  configuration that disables the last output is refused with
  `lastEnabledOutput`; a configuration file that disables every output keeps
  one and logs it.
- **One withdrawal sequence** for unplug, disable, and failed attach: gesture
  policy, output-bound protocol state, window migration, then the Wayland
  global. A failed attach is logged with its typed reason, listed as a
  disabled head, and retried on the next reconcile.
- `nucleus msg outputs` lists every connected output, disabled ones included.

Gate evidence: `OutputStateOwnershipTests` over the virtual backend cover a
configured `DP-1` scale and position at startup, a scale change with no
modeset, a reload clearing a display tool's change, disabling and
re-enabling a head at its home, refusing to disable the last, removal
migrating a window and running the gesture policy, a failed attach listed
disabled with its reason and then recovering, and a replug returning home.
Every `NucleusCompositor*` lane, `NucleusRenderServerRuntimeTests`,
`NucleusLinuxHostIntegrationTests`, `NucleusShellProductTests`, the config
suites, and both GPU lanes pass. The surface-level scale check moves to
Phase 3, whose fixture binds real clients through the owner.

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
output the window is on, and not on its neighbor. A scale change applied
through the owner reaches a client surface on that output as
`preferred_buffer_scale` and fractional-scale events, with no modeset.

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
