# Shell surface hosting plan

Status: active. Phase 1 lands with Phase 1 of
[native shell completion](native-shell-completion-plan.md). Phase 3 precedes
Phase 5 of [screen capture](../screen-recording-plan.md).

## Invariant

One surface host presents every transient shell surface. Product code asks
for a presentation: a panel, menu, tooltip, toast stack, overlay or dialog,
with an anchor and a policy. The host chooses the Wayland role and output,
constrains geometry, grants keyboard focus, decides dismissal, drives reveal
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
stack's `NucleusDesktopPopup` parents a popup to an application window
only. No shell surface can open one, so NucleusUI's `Menu`, `Popover` and
`SelectControl` cannot open in the shell.
The notification surface is destroyed and rebuilt on every change.

## Phase 1 — Host anchored panels

Add the panel host. A panel registers an identifier and a content factory.
A presentation names the panel, the anchor rectangle its widget reported and
the output.

- **Role.** A panel anchored to a bar is an `xdg_popup` whose parent is the
  bar's layer surface, positioned by an `xdg_positioner` and holding a grab.
  The compositor constrains it to the output and ends it on an outside
  press. Extend `NucleusDesktopPopup` to take a layer surface as its parent,
  and cover the compositor's layer popups and their grabs with behavioral
  wire tests where they are missing.
- **Placement.** Attached to the bar's inner edge or floating at an offset.
  Width is the panel's; height follows content up to the work area, then the
  content scrolls. A change of content height animates.
- **Focus.** Each panel declares no keyboard, keyboard on demand or
  exclusive keyboard. Opening records the previous focus and closing
  restores it.
- **Dismissal.** Outside press, Escape, a second activation of the same
  widget, focus loss, removal of the output, and session lock. An activation
  during the closing animation reopens the panel.
- **Motion.** One native progress value drives the reveal and any material
  strength. Reduced motion presents the final state.
- **One panel.** Presenting a panel dismisses the active one. A panel may
  declare itself persistent and stay until toggled.

Present `BatteryPanel` through the host. The night light control of native
shell completion Phase 1 is the second consumer.

Gate: fixtures present, dismiss and re-present a panel at fractional scale
and on two outputs; remove the output mid-reveal; constrain a panel against
each edge; traverse and restore focus by keyboard; and read the panel's
accessibility tree. No panel owns a surface outside the registry, and the
shell returns to its measured idle wakeup baseline after each cycle.

## Phase 2 — Menus, popovers and tooltips

Route NucleusUI's `Menu`, `Popover`, `SelectControl` dropdowns and tooltips
through the host as popups of the surface that asked. Nested submenus are
nested popups placed away from the screen edge. A tooltip is a popup without
a grab, shown after a delay, moved between neighboring widgets without a
second delay, and suppressed while a panel is open. Move the window menu
onto the menu host and delete its use of the feedback surface.

Gate: a context menu with a submenu, a checkbox item and a disabled item
opens from a bar widget and from inside a panel; keyboard and pointer both
select; the parent's dismissal closes every child once; tooltips never take
focus or input.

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
- **Capture.** Each role states whether captures exclude it, as
  [screen capture](../screen-recording-plan.md) Phase 5 requires for the
  picker, the lock screen and notifications.

Move the notification list onto the stack and the hotkey sheet onto a modal
panel. Delete the feedback surface.

Gate: a stack grows, shrinks and empties without destroying its surface;
a modal panel takes and returns keyboard focus across an output removal;
an overlay covers two outputs at different scales; each role's capture
exclusion is observed in a screenshot. Record the durable rules in
[shell architecture](shell-architecture.md).
