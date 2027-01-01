# Compositor protocol boundary for desktop shells

## Invariant

The Bitmeadow compositor is a **shell-agnostic Wayland host**. It serves the standard
protocols a desktop shell needs and draws **no desktop shell chrome of its own**. Any
conformant shell drives it over the wire — third-party (Noctalia, DankMaterialShell) or the
first-party **Bitmeadow shell** (`bitmeadow-shell`) — and shell identity alone grants no
privilege. Restricted operations still require their authorized connection. `bitmeadow-shell` is the installed default. The compositor's job is to serve the
protocols and to expose window / workspace / output / capture state through them; the
**shell** owns the bar, dock, launcher, notifications, control center, OSDs, lock screen,
wallpaper, and tray.

Two consequences follow:

- **One desktop model.** `CompositorServer` is the single authoritative, observable
  model of desktop state — the live windows (`WindowList`), their metadata and state
  (`Window`), the workspaces (`Spaces`), focus, and outputs. Every external-shell protocol
  router is a *thin projection* over it: on bind it snapshots the model and replays it as
  synthetic "added" events, then streams the model's per-frame change log; inbound requests
  route back through the model's one action API. No projection keeps a parallel copy of
  window/workspace state, and no action bypasses that single funnel. The compositor's own
  keybinds drive the same model, so there is never a second source of truth.

- **The compositor draws windows, and the shell draws the desktop's UI.** The compositor
  draws a window's title bar and its buttons. The shell draws everything else, the window
  menu and the shortcut sheet included.
- **The compositor matches global shortcuts, and never takes a plain key.** A key a binding
  takes reaches no application, so every default binding has Super, Control or Alt. A panel
  that Escape closes takes the keyboard while it shows.

## What every shell speaks

The compositor serves one Wayland protocol set that third-party shells and `bitmeadow-shell`
consume identically. There is no private Wayland protocol for a shell. What only the
session's own shell may know or do travels on the
[session's policy channel](../session/bitmeadow-session-contract.md): the shortcuts the
compositor accepted for it, and the window menu to show. The shortcuts themselves reach it
with its [configuration](../shell/shell-configuration-and-control-plan.md). Already served: `wl_compositor` /
`wl_shm` / `wl_output`, `xdg-output`, `xdg-shell`, `wlr-layer-shell`, `ext-idle-notify` +
`idle-inhibit`, `wlr-gamma-control`, `ext-background-effect`, `viewporter` +
`fractional-scale`, `xdg-activation`, `cursor-shape`. Plus the management surface the desktop
model projects: `zwlr_foreign_toplevel_management_v1` (taskbar / window list), `ext_workspace_v1`
(workspaces), `wlr-screencopy` (screenshots / recording / blur), `ext_session_lock_v1` (lock
screen), and `data-control` (clipboard history). The shell's trusted synthetic input uses
`zwp_virtual_keyboard_v1` and `zwp_virtual_pointer_v2` on its private connection.

An input method, such as IBus, is an ordinary client outside every sandbox. While a text
field is typed in, its keyboard grab takes the keys, and it hands on those it has no use for
through a virtual keyboard:

- A key handed on goes to the client with the keyboard alone. It never reaches a desktop
  shortcut, the grab or the seat's own state. The client reads it by the seat's keymap: an
  input method's own keymap is not used.
- A key's release goes where its press went, whichever of the two has the keyboard by then.
  What an input method held is released with it.
- Its candidate window is a popup of the surface typed in, under the text or above it, on
  the display. It takes clicks, also while a menu is open, and never the keyboard.
- The lock screen has no input method: a password is read from the keyboard alone.
- Only a client that is the input method, or the shell's private connection, may have a
  virtual keyboard.

Where no input method takes the keys, the compositor joins accents and Compose sequences
itself, by the locale's rules, as macOS does for every application:

- The accent shows in the text field until the next key, and the client hears neither key.
  A client with a text field leaves this to the compositor, and GTK drops accent keys.
- An accent that fits no letter stands before the key that followed it. Backspace and
  Escape take it back, and a click that moves the insertion point ends it.
- A client without a text field typed in, and every X client, gets the keys and composes.

A touch or a pen's tip brings the window under it forward with the keyboard, as a click
does. A touchscreen covers the display the configuration names in `touch.map_to_output`,
or else the one its device names, or else the first.

A finger or a pen's tip holds a titlebar, a window's edge or a control button as the mouse's
button does. One contact holds one window at a time, and the pointer keeps its place
meanwhile. A client that draws its own titlebar hands over the contact that pressed it when
it asks for the drag, and hears it end. A cancelled touch presses no button. A pen's stroke
belongs to the surface it began on, wherever it goes, as a press of the mouse does.

A drag takes a maximized or tiled window off its place, as on macOS. A press alone leaves it
there. Once the press has moved three points, the window gets back the size it had before,
with the press as far along its titlebar as it was. It follows the drag at once, held at that
place, and takes the size once its client drew it. A fullscreen window is not dragged, and a maximized
one is not resized by its edges.

An application can lock the pointer in place or confine it to an area, as a game does:

- One constraint is active: that of the surface with the pointer, in the window with the
  keyboard. It begins once the pointer is in its area, and changing to another window, a
  menu, a drag or the session's lock ends it.
- While it is active, its surface has the pointer and its buttons, over the window's resize
  edges too.
- A locked pointer stays put and its client reads relative motion alone. As the lock ends,
  the pointer goes where the client says it drew its own.
- A confined pointer reaches the parts of its area that touch the part it is in.

## Wayland protocol coverage

The compositor advertises only Wayland globals whose behavior it implements and validates.
Generated bindings are not an implementation: a protocol is implemented only when the
compositor registers its global, enforces its state machine, isolates client failure, and
passes behavioral wire tests, including hostile-client and destruction tests. A new protocol
needs a named current consumer (a product feature or a supported application) and lands with
that complete behavioral contract and registry coverage. Deprecated shell versions,
test-only protocols, obsolete aliases, and protocols whose accepted requests would be inert
are never registered. Capture protocols and portal publication belong to the
[screen recording plan](../screen-recording-plan.md). Remote control is a portal session over the
compositor's EIS server, approved by the user, never an unauthenticated input global. Dispatch isolation and resource
ownership follow [Swift Wayland Architecture](../wayland/swift-wayland-architecture.md).

`WaylandRouterRuntime` registers these families:

| Family | Protocols |
| --- | --- |
| Core | compositor, subcompositor, output, seat, SHM, region, data device |
| Shell surfaces | xdg-shell, layer-shell, xdg-output, xdg-decoration, xdg-activation, xdg-foreign, Xwayland shell (privileged, hidden from ordinary clients), ext-session-lock |
| Surface and input | viewporter, fractional scale, alpha modifier, cursor shape, keyboard shortcut inhibition, pointer constraints, relative pointer, pointer-gestures-v1, tablet-v2, idle inhibition, idle notification |
| Presentation and display | presentation time, FIFO, commit timing, Linux DMA-BUF, Linux DRM syncobj, gamma control, output management |
| Desktop management | blur, background effect, ext-workspace, ext-data-control, foreign-toplevel management, ext-foreign-toplevel-list, security context |
| Capture | screencopy, ext-image-capture-source for outputs and foreign toplevels, ext-image-copy-capture |
| Text input | text-input-v3, input-method-v2, virtual-keyboard-v1 for the input method and the shell |
| Trusted synthetic input | virtual-pointer-v2, discoverable and bindable only by the current shell generation's supervisor-issued private connection |

FIFO and commit timing hold a surface's updates in commit order. A FIFO
barrier releases at a showing output's latch deadline, or once a second
while hidden. A timestamp releases its update at the first latch whose
frame aims at or after it. One visible output paces each surface.
Callbacks complete together on its flip or, for unchanged content,
at a refresh deadline. The shell cannot turn a timer into presentation
feedback or a lock acknowledgement. See
[presentation clocks](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
for discard, multi-output feedback and variable refresh.
A client's idle inhibitor counts while an output shows its window: not while the window is
minimized, on a hidden workspace, behind a fullscreen window or behind the lock.
An application with no Wayland surface asks through `org.freedesktop.ScreenSaver` on the
session bus. The compositor owns that name, since it keeps the idle clock and lives as
long as the applications, where a restarted shell would forget them. A request counts
until its application takes it back or leaves the bus, except behind the lock. When the
last inhibitor ends, the whole idle timeout starts anew.
Tearing control is not registered, and the color management
plan registers the color-management family. Output power management lands
with [idle stages](../shell/shell-lock-idle-and-session-plan.md#phase-4--idle-stages-and-inhibitors).
Primary selection, pointer warp and DRM lease wait for a consumer.
`productionRegistryMatchesSupportedProtocolContract` asserts the exact public global names
and versions and the absence of every unregistered or privileged global; every registry
change updates it.

A request that claims the user's intent quotes the serial of the input that caused it, and
the seat's serial ledger checks it against what that client was sent. A move, resize, or
drag needs the press still held. Opening a menu that grabs the seat, or asking for an
activation token, needs only that the user acted: a key, button, touch or pen's tip the
client received, pressed or released, until its keyboard focus leaves. A pen starts no
drag and drop. Setting the selection needs the seat's attention on the client: it holds
keyboard focus, whatever serial it quotes, or it quotes a button, touch or tip it received. A
terminal copies for a program it runs long after the last key, and some applications quote
a serial that names no input, so a focused client's serial is not consulted.
Applications copy and paste through the core data device's selection; `ext-data-control`
serves clipboard managers and the shell, and confined clients never see it.

A press holds the pointer for the surface it began on until the last button is up, wherever
the pointer goes. One that began on no surface gives the pointer to none until then.

A popup is part of its window. Drawing and hit testing place it, at any depth, by the same
rule: from its parent's content to its own, past the margins each client draws its shadow
in. It is above the window's content and chrome and takes input outside the window's frame.

A menu that grabs the seat has it until it closes. Its client alone has the pointer and
touch, on whichever of its surfaces they are over, so a press can open a menu and its
release pick an entry. The topmost menu has the keyboard, Escape included, while its window
stays the key window. A press anywhere else closes every menu and does nothing more, as on
macOS. So do focus moving to another window and the session locking. A grab the user's
input does not back closes the menu and leaves its client running.

When the key window closes, the next window in front becomes key.

A window told that its focus changed is told the frame it has, or the one it is headed for.
It returns to its earlier frame only on leaving maximized or fullscreen.

An X window follows the rules a native one does, and these cover where X differs:

- The window manager publishes what it supports, its settings and the work area before it
  claims `WM_S0`. Xwayland admits clients at that claim, and toolkits keep what they read as
  they start.
- A window opens where a native one would unless its user placed it, with its top below the
  menu bar in either case. It opens maximized or fullscreen when its client asked before
  mapping it. A maximized window that goes fullscreen is maximized again when it leaves.
- A client that asks for no titlebar draws its own. A press on it moves or resizes the window
  at the client's request, while that press is held.
- An override-redirect window is placed by its client and never becomes key. Its client grabs
  the keyboard for it, which the X server allows only while an X window has the seat's
  keyboard, so one that opens over a Wayland window is given the keyboard.
- A press off an open X menu that lands on no X window goes to the menu at its place outside
  the menu's edge, since the X server would not see it. The menu closes, and the press does
  nothing more. A menu that stays open through one such press takes no others.
- The X server keeps the managed windows in the desktop's order, those that do not show
  beneath those that do. X clients look for a window at a point by that order.

A drag grabs the pointer from its start to its drop or cancellation, and no longer. The
drop ends the grab while the receiver still reads what it accepted: the pointer belongs at
once to what it rests on, so the next click lands there, and the source waits apart for
the receiver to finish.

A drag crosses between X and Wayland clients by XDND. Over an X window, the window manager
is the source of a Wayland client's drag: it owns the X `XdndSelection` selection and sends
the window XDND's messages. An X client's drag finds X windows by itself. Wherever none
shows, an invisible window of the window manager's covers the X screen, and what the client
tells it moves a drag of the seat's, which Wayland clients see. X clients start such a drag
with a mouse button, not by touch.

The desktop has one clipboard, which X clients share. While a Wayland client's source is the
selection, the window manager owns the X `CLIPBOARD` selection and converts it for an X
requestor from what the source writes. While an X client owns it, a source of the window
manager's is the Wayland selection, and a paste converts the X selection into the
receiver's pipe. An X client reads and sets the clipboard under the rule a Wayland client
does: while one of its windows holds keyboard focus. What a drag carries crosses the same
way. Each transfer's pipe is non-blocking
and serviced from the compositor loop, holds 64 KiB at a time, with longer content crossing
by ICCCM's incremental transfer, and ends after 10 s without progress; 16 run in each
direction, and a request past that is refused.

## Trackpad gestures

The compositor normalizes libinput touchpad gestures once and feeds the same typed stream to
compositor policy and `zwp_pointer_gestures_v1`. Any libinput-recognized touchpad uses this
path; Apple Magic Trackpad is the reference hardware because Bitmeadow mirrors macOS gesture
semantics, and nothing is device-specific.

- **Normalization.** `GestureSequenceNormalizer` keeps one sequence per device and emits
  typed swipe, pinch, and hold begin/update/end records (`NormalizedGestureEvent`) with
  finger count, monotonic time, deltas, scale, and angle. Malformed ordering, device removal,
  session loss, and shutdown cancel the active sequence exactly once.
- **Arbitration.** `CompositorGesturePolicy` decides ownership at sequence start, and
  ownership never changes mid-gesture. Three-finger horizontal swipes switch spaces on the
  output, three-finger vertical swipes drive the windows overview, four-finger pinches drive
  the spaces overview; two-finger pinch, hold, and every unbound gesture reach the focused
  client unchanged. A cancelled policy gesture rolls back its interactive state, and a
  captured tail is never forwarded to a client that did not see its begin.
- **Projection.** `PointerGestureManager` snapshots the focused client's pointer resources at
  sequence start and delivers through end or cancellation; a second device cancels the prior
  seat sequence, and focus loss or resource and client destruction retire state once.

The [overview policy](../../../desktop/compositor/Sources/CompositorPolicy/CompositorGesturePolicy.swift)
publishes progress for windows and spaces. The desktop has no renderer
for these views yet. [Compositor navigation](compositor-navigation-plan.md)
owns their presentation and the shell handoff.

`wl_touch` touchscreen semantics, per-application gesture customization, and gesture
animation rendering are outside this path. Tablet tool and pad events follow the same
normalize-once model into tablet-v2, with tablet focus following surface hit testing
independently of pointer focus.

## Process and authority boundary

The compositor serves Wayland clients and owns window-management and
system keybinds. The [session supervisor](../session/bitmeadow-session-contract.md)
owns startup, readiness and restart. It can replace a failed shell while
unrelated clients continue. The [shell architecture](../shell/shell-architecture.md)
owns surface rendering, input association, presentation and authentication
integration. Native roles and protocol obligations apply independently
of the UI authoring language.

## Application menus

The shell owns menu presentation. The compositor has generated server
bindings for `org_kde_kwin_appmenu_manager` and `org_kde_kwin_appmenu`.
A wire fixture exercises address dispatch. The running desktop does not
advertise the manager or relay addresses to shells.
[Shell bar Phase 2](../shell/shell-bar-and-widgets-plan.md#focused-application-menu)
owns the per-window relay and its first consumer.

## Outputs

- **One owner, one value.** `OutputTopology` applies, advertises, changes, and withdraws
  every output. Each output's applied state is one immutable `OutputState` per output
  generation: connector name, make, model, serial, mode, refresh, physical size, logical
  placement, integer and fractional scale, transform, adaptive sync, whether it is
  enabled, and its color state (`OutputColorState`: primaries, white point, transfer
  function, luminance, link depth, and whether its EDID, an ICC profile, or the sRGB
  default characterizes it). The server layout's `Display`, `wl_output` and `xdg_output`, wlr-output-management
  heads, the renderer's output binding, screencopy, and each surface's entered outputs and
  preferred scale all read that value and keep no copy they can change.
- **Precedence.** A wlr-output-management change applies until the next configuration
  reload, which clears it; otherwise the configuration entry naming the display by make,
  model, and serial applies, wherever it is plugged in, else the entry naming the
  connector; otherwise the default scale at the output's home position. A configured ICC
  profile characterizes the output over its EDID; one that cannot be read or is no display
  profile is a configuration error naming the file, and the output keeps its EDID's
  state. An output's home is
  fixed when it first joins and a replug returns there. A request that would disable every
  output, names an unknown head, or turns on an internal panel under a closed lid while
  another output shows, is refused.
- **The lid.** The seat's [lid switch](../../../desktop/compositor/Sources/CompositorInput/SeatInput.swift)
  outranks every other source. While a lid is closed and an output other than an internal
  panel, an eDP, LVDS or DSI connector, is to show, the internal panels are off and their
  windows move as from a removed output. With no other output the panel stays on, and
  logind acts on the lid. Opening it restores the panels at their homes. A lid counts as
  closed from libinput's report, which comes as its device arrives, until it opens or its
  device goes, and a paused session applies a change with its resume. A panel that was
  the last display its GPU showed releases that GPU.
- **Pending changes.** [Output management](../../../desktop/compositor/Sources/CompositorWaylandRuntime/OutputManagement.swift)
  requires every head and the published serial. [Topology](../../../desktop/compositor/Sources/RenderServerRuntime/OutputTopology.swift)
  stages the edits separately from applied overrides. A test validates
  all changed pipelines on their device without publishing them.
  While flips drain the request remains pending. Recheck the client
  and inventory on wake. Supersession or a stale inventory cancels
  the request. Physical loss starts fresh discovery. A hotplug, a
  configuration reload and an edit take turns: each starts from what the
  one before it left, and hotplugs that wait together become one discovery.
  Pausing the session stops the running change and those waiting, and the
  next discovery makes them again. The device
  allocates every replacement before changing any CRTC, tests the
  joint assignment and commits the modesets together with safe black
  fronts. Failure leaves the previous bindings and layout in place.
  On success publish overrides, destination displays, window moves
  and heads in the same turn and reply once. No commit spans two display
  devices: each tests its part before any applies its own, and a device
  that fails after another applied leaves that one's new outputs stale
  for the discovery that follows. Turning on a display of a closed
  device opens it first.
- **Modes.** An output runs one progressive timing. No configured mode means the display's
  preferred one. A configured size without a refresh takes the fastest timing listed at that
  size; with a refresh, the listed one nearest it within 1 Hz. A timing the display does not
  list is generated with VESA CVT only when the entry says `custom` (at 60 Hz without a
  refresh), because a display may show nothing for a timing outside its specification.
  A mode that cannot be resolved leaves the output at its preferred mode, logged once and
  reported by `nucomp msg outputs`. wlr-output-management heads advertise every listed
  timing and a running generated one; `set_mode` and `set_custom_mode` are requests for
  the same resolution.
- **Change in place.** A change of scale or placement reconfigures the output without a
  modeset; only a new output, a re-enabled one, or a changed mode or pipeline modesets.
  Removing an output runs one sequence: the gesture policy, the window manager's
  migration of its windows, then the layout. A window the removed output showed keeps
  its place relative to the work area, moved onto the fallback output and inside it; only
  the client changes its size.
- **Each output repaints for itself.** One retained tree feeds every output, but an output
  whose next frame draws nothing new over its last (no layer it shows changed) records,
  submits, and flips nothing; it acknowledges the tree revision and keeps its own pace.
  Frame callbacks and cursor updates still force a present on the outputs they concern.
- **One composition.** `Desktop` holds the retained tree, the window server and manager,
  the Wayland runtime, frame demand, the output owner, and presentation reporting over an
  `OutputBackend`. The render server builds it over the DRM backend; tests build the same
  graph over the virtual backend, so a test declares outputs and steps presentations through
  the code a session runs and never writes an output's representation directly.
- **The renderer and its presenters.** `CompositorRenderer` owns the render device: the
  render core, the DRM node that selected its Vulkan device, client buffers with their
  acquire and release points, snapshots, and captures. It is the server's render service.
  A presenter puts its frames somewhere: `DRMScanoutPresenter` on KMS connectors, where a
  `ScanoutRenderer` draws them and a `DRMDisplayDevice` commits them with direct scanout and
  the cursor plane; `OffscreenPresenter` on virtual outputs, whose pixels a capture reads
  back. A plane holding a client buffer shares that buffer's release, which runs when the
  last reader lets go.

## Focus, minimize, and tiling

- **One keyboard-focus owner.** Every focus change (a window mapping, a click, a shell
  activation, a minimize, the session lock) goes through `RouterSeatDriver`. The seat
  focus in `CompositorServer` is the only stored focus; the driver keeps the model's
  focused window, the `wl_keyboard` leave/enter pair, and the xdg `activated` state in step
  with it. While the session is locked only a lock surface takes focus, and unlocking
  returns focus to the window that held it. A layer surface gets the keyboard as it asks:
  never when it asks for none, on a press when it asks on demand, and for as long as it is
  mapped when it asks for it exclusively on the top or overlay layer, as a launcher does.
  While one holds it so, a surface given focus waits beneath it and takes focus when it
  leaves; of several, the one on the higher layer holds it, and a lock surface takes it
  from any of them. The X server routes keys by its own input
  focus, which follows the seat's: to the X window that took keyboard focus, and to no
  window when another client's surface did.
- **A mapped application window is on one workspace of its output.** The model keeps it so
  from the window's own state, whichever protocol or action changed it. A window that maps
  or arrives from another output joins the workspace that shows there, and one that unmaps
  or closes leaves its workspace. Shell panels and lock surfaces are on none. A window on a
  workspace that does not show is out of the scene and of input, and a fullscreen one covers
  nothing.
- **The keyboard follows the workspace.** When an output shows another workspace, or the
  focused window moves to one that does not show, the frontmost window that shows there and
  can take the keyboard gets it. With none, a window on another output keeps the keyboard
  and a window that no longer shows gives it up. Activating a window from a taskbar, or with
  an activation token, shows its workspace first. An X client's own request to be active
  proves nothing about its user and switches no workspace. A workspace key acts on the
  focused window's output, and with no window focused on the output whose workspace was
  switched last, so it leads back from an empty one.
- **A lock's surfaces are all a locked session shows.** Each lock surface is a window
  covering its output above every other window, and a locked output without one is blank.
  The lock's first surface takes the keyboard as it maps; when that surface shows no longer,
  another of the lock's takes it. A lock surface whose output leaves shows no longer and
  stays its client's object to destroy. Unlocking removes every one of them, whenever their
  client destroys them.
- **A shell role is refused only over a buffer.** A surface takes an xdg_surface or a lock
  surface until a buffer is attached or committed on it. A commit that carried none leaves
  it constructible: SDL makes one before it asks for its window.
- **A new window is told where it fits.** Before a toplevel first sizes itself it learns
  its bounds: its output's work area less the frame the compositor draws around it. A
  client that honors them opens wholly on its output. One that opens larger all the same
  is sized to the work area as it maps, where it opened as far as the work area allows;
  a fullscreen or maximized window is not.
- **A window opens in the mode it asks for.** The first configure carries the maximized or
  fullscreen state a client requested before its first commit, so it shows at no other size.
  Such a window has no earlier frame, and returns to where a window opens.
- **An X window is a window.** The X server gives a window its surface once the window is
  mapped, so a window shows when both its map and its surface are known, in either order.
  The desktop owns a managed X window's position: it opens where a native window would,
  unless its client gives a position as its user's. The frame then meets that position by
  the window's gravity: at the frame's corner, or at the content's for a static one, as Qt
  asks for each dialog. An X client learns no bounds before it sizes itself,
  so one that maps larger than its work area is sized to it as a native window is, to the
  largest size its size hints allow there: a whole number of its resize steps, and never
  under its minimum. One whose user chose its size keeps it. Its content is the size its
  surface last committed, so a window the desktop resized shows unscaled once the client
  draws at the new size. A client that sizes its own window asks the desktop for nothing:
  its commit at the new size moves the frame to it, unless the desktop is sizing the
  window or holds it fullscreen, maximized or tiled. Its title is its UTF-8 name, or its
  ICCCM name while it has no UTF-8 one. A buffer in a format without alpha, which is what the X server
  attaches, covers what is behind it whatever its unused bits hold.
- **An X pixel is a pixel of the display.** X clients draw at one scale, the largest of the
  displays', and an X pixel is `1 / scale` points. `XwaylandCoordinates` holds that scale,
  and outputs, buffers, regions, damage, input and window geometry convert where they
  cross to the X server; the desktop itself keeps to points. A managed window at rest lies
  on whole X pixels, and the X server is told of every move, so a menu its client places
  sits on the window's own pixels. A display with a smaller scale shows X windows
  resampled once. When the largest scale changes, each X window keeps its size in points
  and is asked to draw it in the new number of pixels. Toolkits take their size from the
  DPI alone: 96 × scale, with a window scaling factor of 1.
- **The X server is a client that can leave.** It starts for the first X client and runs
  until the session ends. If it exits, its windows leave the desktop, a selection it owned
  is cleared, every Wayland client carries on, and the next X client starts it again. One
  that exits before it is ready is not started again in that session.
- **One minimize verb.** The traffic light, the window menu, a client's `set_minimized`,
  and a taskbar all call `RouterWindowDriver.minimize`. It takes the window out of input at
  once, hands keyboard focus to the frontmost application window that can take it, and
  re-targets the pointer where it rests. The window scales and fades into the rectangle the
  taskbar set for it with `zwlr_foreign_toplevel_handle_v1.set_rectangle`, else the bottom
  center of its output, and leaves the scene when the animation ends; a restore reverses it.
- **One frame per window.** A window's frame is its model rectangle. Layout, output
  membership and the protocols read it.
- **Input goes by what is on screen.** Each frame carries where it shows every window, and
  a display's latest presented frame answers for the points on it: stacking, position, and
  the scale of a window that opens, stretches or minimizes. A frame composed but not yet
  shown, or discarded, changes nothing. Before a display's first frame its windows' model
  answers. Whether a window may take input is always read from the model as it is now, so
  one that closed, minimized or was locked away gets none where a frame still shows it. A
  window that moves under a resting pointer enters, moves or leaves it.
- **The renderer moves windows.** A window's layers ease to the frame in the
  published scene, which the renderer samples for each output at that output's own
  presentation target. Nothing re-authors a window or publishes a revision per frame: the
  store changes when an animation starts or ends. What the desktop itself needs of a
  moving window, for input, pacing or a capture, it samples at the latest frame's target.
  A motion that starts while another runs continues from
  what the window presents.
- **Layout changes are transactions.** A window-manager action that changes frames (a tile,
  maximize, fullscreen, restore, a step of an interactive resize) records each window's new
  frame. What is recorded between two latches is one transaction, and it applies at one
  latch once every window it changes is ready. A move at the same size is ready at once and
  needs nothing from the client. A resize is ready when the client commits a buffer that
  applies the configure, at the size the client chose, or after 0.15 s; an animated resize
  covers the window with a snapshot of its old content first. While the window eases, the
  live buffer scales with the frame and lands at identity; the snapshot scales from exactly
  the pixels it was taken from and dissolves into the client's content when that lands.
  Direct manipulation stops a window's motion where it shows and drops its waiting entry.
- **Windows open and close on layers.** An application window fades in from 0.95 scale as
  it maps. A closing one leaves the model at once; its scene departs over a snapshot of its
  last content, fading out to 0.95 scale, and is removed when the fade ends, when the
  session locks, when its output goes away, or at shutdown. Opening, closing, minimizing and
  restoring animate the window's transform and opacity alone. Its position and size are its
  frame's, so a frame that changes meanwhile is where the window ends.

## The desktop background

The compositor draws **no wallpaper**. Like niri, the desktop background is a `wlr-layer-shell`
BACKGROUND surface a shell client provides (Noctalia / swaybg / `bitmeadow-shell`), rendered
beneath windows. With no such surface present the compositor shows a solid backdrop (an opaque
per-frame clear), never a compositor-owned wallpaper.

## The same desktop at every scale

Layout, positions and input stay in logical points. Only the renderer meets the pixel grid,
and it aligns a layer once, where the output or an application's window is composed.

- **Layers at rest lie on whole pixels.** A layer is at rest while neither it nor anything
  containing it is animating, and it aligns when it is only moved, not scaled or turned. Each
  edge goes to the nearest pixel, measured from its window's origin, so neighbors meet and
  rounding never adds up through nested layers. The
  [graphics contract](../../frameworks/ui/bitmeadow-ui-graphics-contract.md#backing-pixels)
  owns the rules for views, borders and drawing.
- **A window is as large as its buffer.** Its layers take the whole pixels nearest their
  size, wherever they lie, because the client drew `round(size × scale)` pixels. Its contents
  round from its own origin, so moving a window rounds none of them anew.
- **Moving layers are exact.** They land on whole pixels when they stop, less than one away.
  A scroll shows its offset in whole pixels throughout.
- **Every surface has its output's scale.** A window, its popups and its subsurfaces enter
  the same outputs and receive one fractional scale, before the first configure. Shell
  surfaces do too. A scale is a whole number of 1/120 steps, from 0.25 to 8, and the renderer
  uses exactly the value clients receive.
- **Outputs and windows lie at whole points.** Every size a client or a tool reads is the
  output's logical size rounded up, so a maximized window covers the last pixel and the
  renderer crops the rest. Tiles share one edge.
- **Distances are points.** Pointer motion and a material's blur cover the same points on
  every output. The renderer multiplies a blur by the output's scale.
- **Captures are the output's own pixels.** A region's or a window's edges are the pixel
  boundaries nearest them at the output's exact scale, so a region matches the same part of
  the whole.
- **Shrunk content is averaged.** A client drawn for a larger scale than its output's, or
  shrunk by an animation, is averaged over every source pixel, up to four to one, so fine
  lines and text do not beat. Content at its output's scale is copied pixel for pixel.

## Protocol ownership

The model-and-projection architecture is shipped: `CompositorServer` is the one model;
foreign-toplevel and ext-workspace project it; screencopy, session-lock, and data-control are
served; the installed session launches the native `bitmeadow-shell`, whose bar and lock surfaces
use the same public protocol set as third-party shells. Remaining shell-facing work includes the
[application menu relay](#application-menus).
