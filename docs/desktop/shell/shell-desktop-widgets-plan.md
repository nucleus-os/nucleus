# Shell desktop widgets plan

Status: deferred until Phase 4 of the
[NitroUI desktop shell qualification](nitroui-shell-plan.md) decides how the
shell is authored. Widgets and their editor are view work, written once in
the model that decision selects.

## Invariant

A desktop widget is a view over a service projection, placed on one output
by configuration. It draws only when its data changes, takes input only
where it is interactive, and sits beneath every window. A widget on the
lock screen shows only what the lock screen may reveal.

## Phase 1 — Desktop widget host and widgets

Add a host that places each configured widget on its output as a
bottom-layer surface, with a position, size, rotation and scale, and common
styling: background, opacity, radius, padding, font and text shadow.

Add the widgets, each over an existing projection: a digital or analog
clock with a time zone, a calendar with events, weather with a forecast, a
media player, system statistics as a graph or gauge, a volume control, an
audio visualizer, a button that runs a command, a label and an image.

Gate: widgets keep their place across scale changes and return with their
output; an idle desktop of widgets makes only the clock's wakeup; each
widget shows its service's unavailable state.

## Phase 2 — Edit mode

Add an edit mode entered by command: select one or several widgets, move,
resize, rotate and flip, snap to a grid and to center guides, copy, paste
and delete, and edit a widget's settings in an inspector. The layout is
written through the configuration owner.

Gate: a layout made in edit mode equals the same layout written by hand;
every edit is reachable by keyboard; leaving edit mode restores input
passthrough.

## Phase 3 — Lock screen widgets

Place the same widget kinds on the lock surface from a separate layout,
with its own edit mode. A widget states whether it is safe while locked;
calendar details, notification content and command buttons are not.

Gate: a locked session shows no event detail or notification content from
any widget; the lock and recovery workflow of native shell completion
Phase 6 passes with widgets present.
