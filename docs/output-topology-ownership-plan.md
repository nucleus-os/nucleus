# Output topology ownership plan

Status: active. Phases 1 through 3 are complete; Phase 4 is next. This plan precedes Phase 5 of the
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

`Desktop` is the compositor's one composition: the retained tree, the
window server and manager, the Wayland runtime, frame demand, the output
topology owner, and presentation reporting, over an `OutputBackend`. The
render server builds it over `DRMOutputBackend`; `WaylandRouterTestFixture`
builds it over `VirtualOutputBackend`, so every test output is declared on
the backend and applied by the owner. The virtual backend reports which
client surfaces each frame samples, but it composites nothing, so no test
reads back an output's pixels through it.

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

## Phase 3 — Drive every test output through the owner (complete)

- **One composition.** `Desktop<Backend>` holds the graph `CompositorRuntime`
  used to own directly, implements the presentation sink and the
  output-management delegate, activates the router and the configured
  outputs, and authors and submits each due output's frame
  (`renderDueOutputs`). `CompositorRuntime` keeps the seat, the reactor,
  IPC, and the DRM-only frame state (scanout candidates and the hardware
  cursor). Each `OutputSubmission` carries the presentation its frame was
  rendered for.
- **The fixture** builds `Desktop` over `VirtualOutputBackend`. Tests declare
  outputs and configuration entries, hotplug through `connect` and
  `disconnect`, and step presentations with `presentFrame(at:on:)`. Its
  `addOutput` and hand-wired presentation are deleted.
- **One layout entry point.** `NucleusCompositorServer.applyDisplay` and
  `removeDisplay` are what the owner and the window manager's removal call;
  the server, window manager, gesture policy, and Wayland runtime suites,
  which sit below the composition, use them directly. Wayland protocol
  conformance tests build `WlOutput`s from `OutputState` values, the value
  the owner applies.
- **Deleted:** `ServerHost.displayAdd`, `displayRemove`, `displayConfigure`,
  the wire display configuration types and change masks,
  `DesktopLayout.configureDisplay`, and the `logicalXSpecified` heuristic.

Gate evidence: in the `gpu-drm` lane, a real application against the
fixture samples only the presentations of the output its window is on while
its neighbor presents half a refresh out of phase, and a scale change applied
through the owner reaches it as its new scale with the output's modeset count
unchanged. The feedback-grid test now takes its refresh from the output's
state, which caught the hand-wired fixture's 16,666,666 ns against the 60 Hz
mode's 16,666,667. Every `NucleusCompositor*` lane,
`NucleusRenderServerRuntimeTests`, the window-client input and pasteboard
integration lanes, `NucleusLinuxHostIntegrationTests`,
`NucleusShellProductTests`, `NucleusRendererTests`, and both GPU lanes pass.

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
