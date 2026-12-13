# Shell settings application plan

Status: deferred until Phase 4 of the
[NitroUI desktop shell qualification](nitroui-shell-plan.md) decides how the
shell is authored. Settings is the largest view-only surface, so it is
written once, in the model that decision selects.

## Invariant

Settings is an ordinary application. It reads the configuration and its
diagnostics and changes it only through the mutation API of
[configuration and control](shell-configuration-and-control-plan.md)
Phase 2. It has no private write path and holds no authority the control
protocol does not grant. Every setting it edits is also editable in the
file and with `nucleus msg config`, and a setting changed there appears in
the window at once. Closing or crashing it changes nothing.

Until this plan runs, the configuration file, `nucleus msg` and the control
center are the way to change the shell.

## Phase 1 — Window, navigation and shared pickers

Build the settings window as a Nucleus application on the published SDK: a
sidebar of sections, a page per section generated from the configuration
schema, search over setting names and keys, a filter for values that differ
from their defaults, and reset for a value and a page. Add the pickers the
pages share: file and folder, color, glyph and font.

Gate: every schema key appears on exactly one page; search finds a key by
name and by path; an external edit updates the open page; an invalid value
shows the service's diagnostic and writes nothing.

## Phase 2 — Shell pages

Add a page for each `shell` section: appearance, wallpaper, bars, dock,
panels, launcher, control center, notifications, OSD, lock, idle and
session, clipboard, templates, location and services. Add previews where a
value is visual.

Gate: each page round-trips every value it shows; a preview matches the
applied result.

## Phase 3 — Bar and widget editor

Edit bars directly: add and remove bars, drag widgets between lanes, add a
widget from the registry, edit one widget's settings, build capsule groups
by drag, and state per-output overrides. A secondary action on any bar
widget opens its page.

Gate: a layout built by drag equals the same layout written by hand; an
override applies to its display and no other.

## Phase 4 — Desktop pages

Add the compositor's sections: display arrangement, scale, mode and color
profile through output management; pointer, touchpad and keyboard options;
keyboard layouts; and a bind editor with a key recorder and conflict
reporting. Noctalia leaves compositor settings to the compositor; Nucleus
owns both and edits both in one place.

Gate: a display change previews, asks for confirmation and reverts without
it; a recorded bind that conflicts names the existing one.

## Phase 5 — First run and support

Add a first-run flow that chooses a wallpaper, appearance mode and palette,
and an export of the configuration with credentials kept, blanked or
omitted, with a support report of versions, diagnostics and redacted
configuration.

Gate: the first-run flow writes a valid configuration and never runs twice;
an export with credentials omitted contains none.
