# Shell surface hosting plan

Status: active. Phase 1 lands with Phase 1 of
[native shell completion](native-shell-completion-plan.md). Phase 3 precedes
Phase 5 of [screen capture](../screen-recording-plan.md).

## Invariant

One surface host presents every transient shell surface. Product code asks
for a presentation: a panel, menu, tooltip, toast stack, overlay or dialog,
with an anchor and a policy. The host chooses the Wayland role and output,
constrains geometry, requests keyboard focus, decides dismissal, drives reveal
progress, publishes the accessibility root and tears everything down in
reverse order. A view never creates a Wayland surface and never learns which
role carries it.

`NativeSurfaceRegistry` remains the lifecycle owner of each role. The host
is the policy above it. The same presentation requests serve Swift views now
and the Swift-owned containers of the [NitroUI evaluation](nitroui-shell-plan.md)
later.

## Current state

`ShellHost` builds the bar, wallpaper, notification list and feedback
surface in separate extensions, each with its own layer surface. Nothing
presents `BatteryPanel`, and `BarWidget.onActivateWidget` has no listener.
The compositor serves `zwlr_layer_surface_v1.get_popup`, and the client
stack's `BitmeadowDesktopPopup` parents a popup to an application window
only. No shell surface can open one, so BitmeadowUI's `Menu`, `Popover` and
`SelectControl` cannot open in the shell.
The notification surface is destroyed and rebuilt on every change.

## Phase 1 — Host anchored panels

Add the panel host. A panel registers an identifier and a content factory.
A presentation names the panel, the output and an optional widget anchor.

- **Role.** Give the panel its own layer surface with zero exclusive zone.
  Widget actions, keyboard activation, binds and control requests all use
  this role. Opening needs no popup grab or input serial.
- **Placement.** Attach to the bar's inner edge or float at an offset.
  Without a live anchor, use the configured position on the target output.
  Constrain to its work area. Animate changes in content height and scroll
  content that exceeds the available space.
- **Focus.** Set keyboard interactivity on the panel independently of the
  bar. Support none, on demand and exclusive. The compositor restores the
  previous eligible focus on dismissal unless focus has moved elsewhere.
- **Dismissal.** A transparent input surface below the panel catches
  outside presses while leaving the activating widget reachable. Dismiss
  on a second activation, Escape while focused, focus loss after taking
  focus, output removal or lock. A new activation during closing reverses
  the animation.
- **Motion.** One native progress value drives the reveal and any material
  strength. Reduced motion presents the final state.
- **One panel.** Presenting a panel replaces the active one. A persistent
  panel ignores outside presses and focus loss. Lock and output removal
  always tear down the panel and its input surfaces.

Present `BatteryPanel` through the host. The night light control of native
shell completion Phase 1 is the second consumer.

Exercise each keyboard mode over a bar that takes no keyboard input.
Present with and without an anchor, dismiss and reopen at fractional scale
on two outputs, remove the output mid-reveal and constrain against each
edge. Verify outside presses, keyboard traversal, focus restoration and
the accessibility tree. Require registry teardown and a return to the
measured idle wakeup baseline after each cycle. Repeat through binds and
`nucomp msg` in [configuration and control](shell-configuration-and-control-plan.md)
Phase 3.

## Phase 2 — Menus, popovers and tooltips

Extend `BitmeadowDesktopPopup` to parent an ungrabbed popup to a layer
surface with `get_popup` before the initial commit. Route `Menu`, `Popover`
and `SelectControl` through the host. Use a popup when the parent's keyboard
policy suffices. Use the Phase 1 layer role for independent focus, including
a keyboard menu on a noninteractive bar and a compositor-offered window
menu without a shell parent. Remove the window menu from the feedback surface.

Request an explicit grab only for an eligible XDG parent and a live input
serial authorized by the [seat](../compositor/shell-agnostic-compositor-architecture.md#wayland-protocol-coverage).
Never synthesize or reuse a serial for a command. Position nested menus
away from screen edges and close children first. A tooltip takes no grab,
focus or input. Show it after a delay, move it between neighbors without
a second delay and suppress it while a panel is open.

Gate: a context menu with a submenu, a checkbox item and a disabled item
opens from a bar widget and from inside a panel; keyboard and pointer both
select; the parent's dismissal closes every child once; tooltips never take
focus or input. Wire tests cover layer parenting, a valid XDG grab, denial
of a stale serial and keyboard invocation without a grab.

## Phase 3 — Overlays, toasts and dialogs

Add the roles that have no bar anchor.

- **Stack.** A retained overlay surface for toasts and the OSD. It resizes
  instead of being rebuilt, limits its input region to its content and never
  takes keyboard focus unless a reply field asks.
- **Modal panel.** A centered layer surface with exclusive keyboard for the
  launcher, the session menu, approval dialogs and the share picker. A
  transparent input surface beneath it ends the presentation on an outside
  press.
- **Interactive overlay.** A fullscreen surface per output for region
  selection and the window switcher.
- **Target.** A presentation names an output, every output, or the focused
  output, which the host resolves from the compositor's focus events.
- **Capture.** Carry the exclusion policy for each presentation through
  the registry. Keep excluded and capturable content on separate surfaces
  when their policies differ. Apply the policy before the first commit.

Move the notification list onto the stack and the hotkey sheet onto a modal
panel. Delete the feedback surface.

Grow, shrink and empty a stack without destroying its surface. Remove
the output of a focused modal panel and check that keyboard focus returns.
Cover two outputs at different scales with an overlay. Check each role's
exclusion policy through creation and replacement in a fixture. Verify
captured pixels with [screen capture](../screen-recording-plan.md) Phase 5.
Record the durable rules in [shell architecture](shell-architecture.md).
