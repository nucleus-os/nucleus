# Shell bar and widgets plan

Status: active. Start after [native shell completion](native-shell-completion-plan.md)
Phase 2. The focused application menu belongs to Phase 2 of this plan.
Resume at Phase 3 after the control center, launcher and clipboard.
Phase 5 follows the [NitroUI decision](nitroui-shell-plan.md).

## Invariant

A bar is a configured value. `shell.bars` states each bar's edge, size,
lanes and widgets, and the product builds one view tree per bar and output
from it. A widget is a view over one service projection. It reports
activation with its anchor and never presents a surface or calls a service
directly. Widget identity is retained per output across configuration and
service changes, a widget shows its service's unavailable state, and an
idle bar redraws nothing.

Each widget keeps its state model and commands apart from its view, so the
[NitroUI evaluation](nitroui-shell-plan.md) can replace the view alone.

## Current state

`ShellProductController` builds one top bar per output with a fixed
taskbar, clock and battery. `BarView` already lays out along either axis
and draws capsule and hover chrome in an underlay; the vertical axis and
every setting are unused. The startup tracker requires a bar on every
output and checks only the first matching bar.

The [bar](../../../shell/shell-kit/Sources/NucleusShellRuntime/ShellLayerSurfacePolicy.swift)
uses the top layer and reserves its height. [Fullscreen occlusion](../../../compositor/compositor-core/Sources/NucleusCompositorServer/Window.swift)
covers that layer and leaves the overlay layer visible. A mapped
overlay can [block direct scanout](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/ScanoutFacts.swift)
even when it draws nothing.

## Phase 1 — Bars from configuration

Add `shell.bars`: named bars, each with an edge, thickness, three lanes of
widget instances, spacing and padding, and per-output overrides. Add a
widget registry that maps a type to a factory and a named instance to its
settings. Support zero or more bars per output, with a stated stacking
order for their exclusive zones, and vertical bars on either side.

Derive readiness from the applied configuration and live outputs.
Track each required presentation by output generation, bar name and
surface lifetime. Require an accepted frame from every initially visible
bar. When Phase 4 adds hiding, require each initially hidden bar to be
ready to reveal without first drawing a visible frame. An output with
no bars has no bar requirement. Reconcile changes before reporting
`shellReady` once. Keep wallpaper and policy
requirements independent. Update the [session contract](../session/nucleus-session-contract.md)
with this change.

Keep the sharing indicator and Stop action visible during capture even
when the configured bars omit them or disappear. Present them in a
dedicated overlay when no visible bar carries them.

Start a session with zero, one and two bars on different outputs. Delay
the second bar's first frame and replace an output and the configuration
before readiness. Reject late frames from removed bars. Check vertical
layout, exclusive zones, widget identity and subscriptions across a reload
with a panel open. Start and stop sharing with no bar.

## Phase 2 — Window and time widgets

- **Taskbar.** Application icons, optional titles, a per-output and
  per-workspace filter, grouping by application, pinned applications that
  launch when not running, scroll to cycle, middle-click to close, a
  context menu with pin, minimize and close, and the minimize rectangle
  set on each toplevel.
- **Workspaces.** The output's workspaces with active, occupied and urgent
  states, activation by click and scroll.
- **Active window.** The focused window's icon and title.
- **Clock.** A configurable format, a second line, a time zone and a tooltip.
  Connect activation when the calendar module lands in control center Phase 3.
- **Battery.** Activation opens `BatteryPanel`.

Gate: behavioral fixtures cover pin, launch, group, close and minimize;
workspace changes during an output replacement; a time zone and format
change; and idle wakeups limited to the clock's boundary.

### Focused application menu

Show the focused window's exported menu in a configurable bar widget.
Keep the widget empty when the window has no menu. The
[server bindings](../wayland/swift-wayland-architecture.md#generated-surface)
exist. The desktop still needs the relay and the shell consumer.

- Implement `org_kde_kwin_appmenu_manager` in the compositor. Associate
  each `set_address` update with the exporting client's live surface.
  Withdraw the address on release, surface destruction or disconnect.
  Expose it to shells through a per-toplevel protocol. Advertise the
  manager only when a shell can serve the menu.
- Reuse the [dbusmenu service](shell-system-services-plan.md#phase-6--media-and-tray)
  for layout and activation. Validate the exporter and bus owner before
  routing commands. On focus or owner change, dismiss the old menu,
  cancel its subscription and discard late replies. Keep menu drawing
  and keyboard navigation in the shell.

Exercise two windows from one application with distinct menus and a
third window without one. Change focus during a pending layout request,
replace the address, restart the shell and disconnect the exporter with
a submenu open. Verify that the selected command reaches only the current
window once and that stale menu items disappear. Repeat with a real
exporting application and confirm its local menu works without a relay.

## Phase 3 — Service widgets

Add one widget per projection of [system services](shell-system-services-plan.md),
each opening its [control center](shell-control-center-plan.md) module:
output and input volume, network, Bluetooth, brightness, media, power
profile, keyboard layout, lock keys, night light, caffeine, privacy and
sharing indicators, notification count with do not disturb, and system
statistics as a value, gauge or graph. Add buttons that issue a shell
command: launcher, clipboard, wallpaper picker, session menu and control
center.

Add the tray: one entry per StatusNotifierItem with its icon or pixmap,
attention state and tooltip; activation and menus through the menu host;
filtering, passive items hidden by default, pinning, and a drawer panel for
the rest.

Exercise reconnect, malformed data and a pending action during restart
for every widget. Require exactly one subscription afterward. Replace an
item's menu while open. Toggle caffeine in the bar and control center and
verify that both follow the same inhibitor through expiry.

## Phase 4 — Bar behavior and actions

- **Actions.** Bind nine gestures per widget to shell or launch commands.
  Support primary, secondary, middle, back and forward buttons and all four
  scroll directions. Map both common thumb-button pairs to back and forward.
  A bar-wide table and a widget's own table override the type's defaults.
  The empty area of a bar has its own table and can pass clicks through.
- **Hiding.** Outside fullscreen, support auto-hide with an edge reveal
  and delay, a brief reveal on workspace change, and a mode that shows
  the bar only while the workspace is empty. The exclusive zone follows
  visibility where configured.
- **Shape.** Floating margins, corner radii, background opacity,
  compositor blur through `ext-background-effect`, border and shadow.
- **Capsules.** Capsule fill, radius and border per bar and widget, groups
  of widgets sharing one capsule, a group that unfolds on hover, and a
  widget that reveals its value on hover.

### Reveal over fullscreen

Hide the bar automatically on the output occupied by a fullscreen
window, even with desktop auto-hide off. Dwell briefly at the top edge
to reveal the top bar over the playing video. Follow the configured
edge for other placements. Restore the normal visibility policy on exit.
Use the compositor's fullscreen owner for that output. A maximized
window or [windowed fullscreen](../compositor/compositor-navigation-plan.md#phase-2--keep-application-fullscreen-inside-a-window)
leaves desktop behavior intact.

The compositor detects dwell at a configured output edge and routes
one [shell command](shell-configuration-and-control-plan.md#phase-3--command-table-and-control-route)
for that output and edge. Keep pointer motion and hit testing with the
application until the reveal is visible. Never park a transparent input
strip over the video.
Cancel a pending dwell on departure or output crossing. Suppress it
during pointer lock, grabs and drags. Require a fresh approach after
unlock. Cancel stale actions on fullscreen owner change, session lock,
output removal or shell replacement.

Present the bar on the overlay layer without reserving space. Keep the
work area, client dimensions, fullscreen state and keyboard focus
unchanged throughout hover and dismissal. Hit test the displayed bar
as it moves. Keep the bar open as the pointer moves into a menu
or Control Center. Use the [panel host](shell-surface-hosting-plan.md#phase-1--host-anchored-panels)
for stacking above the video, explicit keyboard interaction and focus
restoration. Hide after the pointer leaves and the last interaction
ends. Reverse a dismissal on reentry. Remove the overlay when hidden.
Preserve the sharing indicator and Stop action throughout.

**Gate.** Drive all nine gestures through the input stack and verify one
action per gesture, including both thumb-button mappings. Check exclusive
zones, input regions and sharing indicators on mixed-scale outputs.
Repeat startup with all bars hidden. Play fullscreen video with desktop
auto-hide off and on. Reveal, adjust volume and dismiss without a
resize, activation change on hover or playback interruption. Cross a
shared edge, cancel a dwell, restart the shell mid-reveal and repeat
with a pointer-locked game. Check [video presentation](../compositor/compositor-hardware-qualification.md#fullscreen-video-and-edge-reveal)
through the first and last visible frames.

## Phase 5 — Extended widgets and per-widget styling

After the NitroUI decision, in the authoring model it selects: a custom
button with an image or glyph and bound commands, static text, spacers that
expand or act as hot zones, an audio visualizer, weather, appearance mode,
screenshot and color picker buttons, and per-widget font, scale and color.

Gate: each widget passes the Phase 3 service cases and the
[application and shell traces](../../graphics/render-benchmarking.md#application-and-shell-traces)
show no added idle work. Record the bar rules in
[shell architecture](shell-architecture.md).
