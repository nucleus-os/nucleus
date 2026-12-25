# Shell settings application plan

Status: deferred until Phase 4 of the
[NitroUI desktop shell qualification](nitroui-shell-plan.md) decides how the
shell is authored. Settings is the largest view-only surface, so it is
written once, in the model that decision selects.

## Invariant

Settings is an ordinary application. It reads the configuration and its
diagnostics and proposes edits through the same
[control route](shell-configuration-and-control-plan.md#phase-3--command-table-and-control-route)
as `nucomp msg config`. Only the configuration owner commits an approved
change. Settings never holds the elevated descriptor. Show pending edits
until the new generation arrives. Closing or crashing cancels outstanding
proposals. An external edit appears in the window at once.

Until this plan runs, the configuration file, `nucomp msg` and the control
center are the way to change the shell.

## Phase 1 — Window, navigation and shared pickers

Build the settings window as a Nucleus application on the published SDK: a
sidebar of sections, a page per section generated from the configuration
schema, search over setting names and keys, a filter for values that differ
from their defaults, and reset for a value and a page. Add the pickers the
pages share: file and folder, color, glyph and font.

Verify that each schema key appears once, search finds it by name and
path and an external edit updates the open page. Test an approved edit,
denial, invalid value, external change during approval and client exit.
Only the approved current proposal writes a generation.

## Phase 2 — Shell pages

Add a page for each `shell` section: appearance, wallpaper, bars, dock,
panels, launcher, control center, notifications, OSD, lock, idle and
session, clipboard, templates, location and services. Expose offline mode
and separate clipboard history and live selection preferences. Add the
Settings button to the bar with this phase. Add previews for visual values.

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

Show the [display diagnostics](../../graphics/rendering-pipeline-plan.md#explain-the-active-display-path)
beside each output. Explain why a requested mode, color or presentation
path is unavailable. Drive preview and confirmation through the same
[output transaction](../compositor/shell-agnostic-compositor-architecture.md#outputs)
as display tools. Start confirmation after preview succeeds. Keep the
previous applied settings with the owner so timeout or client exit can
restore them. Expose [capture exclusions](../screen-recording-plan.md#phase-5--share-picker-sharing-indicator-and-capture-exclusion)
and show whether an application or role still prevents sharing.

Gate on preview, confirmation, rejection, timeout and Settings exit
during a pending flip. Check the restored layout and compare the active
display path with `nucomp msg outputs`. A conflicting bind names the
existing one. A user cannot remove an application's own protection.

## Phase 5 — First run and support

Add a first-run flow that chooses a wallpaper, appearance mode and palette,
and an export of the configuration with credentials kept, blanked or
omitted, with a support report of versions, diagnostics and redacted
configuration. Ask here whether to send
[performance summaries](../desktop-reporting-plan.md#phase-3--performance-summaries).

Gate: the first-run flow writes a valid configuration and never runs twice;
an export with credentials omitted contains none.
