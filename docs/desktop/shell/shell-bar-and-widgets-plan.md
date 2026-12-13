# Shell bar and widgets plan

Status: active. Start after Phase 1 of
[surface hosting](shell-surface-hosting-plan.md) and Phase 3 of
[configuration and control](shell-configuration-and-control-plan.md).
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
every setting are unused.

## Phase 1 — Bars from configuration

Add `shell.bars`: named bars, each with an edge, thickness, three lanes of
widget instances, spacing and padding, and per-output overrides. Add a
widget registry that maps a type to a factory and a named instance to its
settings. Support several bars per output, with a stated stacking order for
their exclusive zones, and vertical bars on the left and right edges.

Gate: fixtures apply a configuration with two bars on different edges, a
per-output override and a vertical bar; replace it while a panel is open;
and hotplug the matching display. Widget identity, exclusive zones and
subscriptions stay exact.

## Phase 2 — Window and time widgets

- **Taskbar.** Application icons, optional titles, a per-output and
  per-workspace filter, grouping by application, pinned applications that
  launch when not running, scroll to cycle, middle-click to close, a
  context menu with pin, minimize and close, and the minimize rectangle
  set on each toplevel.
- **Workspaces.** The output's workspaces with active, occupied and urgent
  states, activation by click and scroll.
- **Active window.** The focused window's icon and title.
- **Clock.** A configurable format, a second line, a time zone, a tooltip,
  and activation that opens the calendar module.
- **Battery.** Activation opens `BatteryPanel`.

Gate: behavioral fixtures cover pin, launch, group, close and minimize;
workspace changes during an output replacement; a time zone and format
change; and idle wakeups limited to the clock's boundary.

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

Gate: every widget passes the service cases of native shell completion:
reconnect, malformed data, a pending action during restart and exactly one
subscription afterward. The tray survives an item replacing its menu while
open.

## Phase 4 — Bar behavior and actions

- **Actions.** Each widget binds primary, secondary and middle press and
  the four scroll directions to a shell command or a launched command. A
  bar-wide table and a widget's own table override the type's defaults.
  The empty area of a bar has its own table and can pass clicks through.
- **Hiding.** Auto-hide with an edge reveal and delay, a brief reveal on
  workspace change, and a mode that shows the bar only while the workspace
  is empty. The exclusive zone follows visibility where configured.
- **Shape.** Floating margins, corner radii, background opacity,
  compositor blur through `ext-background-effect`, border and shadow.
- **Capsules.** Capsule fill, radius and border per bar and widget, groups
  of widgets sharing one capsule, a group that unfolds on hover, and a
  widget that reveals its value on hover.

Gate: fixtures drive each gesture, hide and reveal across a fullscreen
window and a panel, and verify the exclusive zone and input region at each
state on mixed-scale outputs.

## Phase 5 — Extended widgets and per-widget styling

After the NitroUI decision, in the authoring model it selects: a custom
button with an image or glyph and bound commands, static text, spacers that
expand or act as hot zones, an audio visualizer, weather, appearance mode,
screenshot and color picker buttons, and per-widget font, scale and color.

Gate: each widget passes the Phase 3 service cases and the
[application and shell traces](../../graphics/render-benchmarking.md#application-and-shell-traces)
show no added idle work. Record the bar rules in
[shell architecture](shell-architecture.md).
