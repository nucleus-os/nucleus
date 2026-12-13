# Shell window navigation plan

Status: active. Start in [native shell completion](native-shell-completion-plan.md)
Phase 4. The dock shares the application and window model from
[bar and widgets](shell-bar-and-widgets-plan.md) Phase 2. Phase 4 of this
plan lands with [compositor navigation Phase 5](../compositor/compositor-navigation-plan.md#phase-5--navigate-windows-and-spaces).

## Invariant

The compositor owns windows, focus and the keys that move between them.
The shell draws the ways a person finds a window: the dock, the switcher
and the screen's corners. One product model lists applications with their
windows; the taskbar and the dock are two views of it. The shell changes
focus only through the compositor's action API, and a switch in progress
belongs to the compositor from the first key to the release.

## Current state

The taskbar lists foreign toplevels. There is no dock, the compositor has
no window switcher and publishes no focus history, and nothing uses the
screen corners. The compositor holds gesture policy and state for a windows
overview and presents nothing.

## Phase 1 — Dock

Add a dock per output on a configured edge, as a layer surface with an
optional exclusive zone.

- **Content.** Pinned applications, then running ones, with a running
  indicator, a window count and a mark when every window is minimized.
- **Activation.** Launch an application with no window; focus or restore
  its only window, or minimize it when already focused; cycle through
  several. Each window's minimize rectangle is its dock icon.
- **Menu.** Pin or unpin, the application's desktop actions, each window
  with activate, minimize and close, and close all.
- **Reorder.** A press-and-hold drag reorders pinned applications and
  writes the order to the configuration.
- **Presentation.** Magnification under the pointer, labels on hover,
  auto-hide with a reveal delay, and a mode that hides while the workspace
  has windows. The icon row scrolls when it overflows.
- **Fullscreen.** Reuse the bar's [fullscreen reveal](shell-bar-and-widgets-plan.md#reveal-over-fullscreen)
  at the bottom edge or the configured dock edge. Hide even a normally
  pinned dock. Keep it open through magnification, menus and reordering.
  Hover leaves the player focused. An explicit application selection
  still performs the requested switch.

**Gate.** Pin, launch, cycle, minimize into the icon and restore from it.
Reorder by drag and remove the dock's output with a menu open. The dock
and taskbar agree on every window. Repeat the [fullscreen video case](../compositor/compositor-hardware-qualification.md#fullscreen-video-and-edge-reveal)
from the bottom edge. Open and dismiss an icon menu, then deliberately
switch applications. Check pointer lock suppresses both edge reveals.

## Phase 2 — Window switcher

The compositor owns the sequence. Add a `switch-windows` bind action with a
direction and a scope (all windows, this output or this workspace). While
its modifier is held the compositor keeps the candidates in most recently
used order and the selection, publishes both as a control watch event, and
on release focuses the selection. A quick tap selects the previous window.

The shell presents the switcher as an interactive overlay: a thumbnail,
icon and title per candidate, the selection, and minimized windows marked.
A click or a close button sends the compositor a selection or a close
request. Reuse the toplevel source and shared window identifiers from
[screen capture](../screen-recording-plan.md#phase-2--complete-modern-wayland-capture-adapters)
Phase 2 for small thumbnail copies. A window that cannot be copied shows
its icon.

Gate: a session fixture holds the modifier, cycles forward and back, and
releases onto the selected window; a tap returns to the previous window;
with the shell stopped the same keys still switch windows without an
overlay; thumbnails never include an excluded window.

## Phase 3 — Hot corners and screen corners

Add an action per screen corner: a shell command or a launched command,
after a dwell delay. A corner with no action creates no surface. Corners
are inert while a window is fullscreen and during a drag. Optionally round
each output's corners with an overlay that takes no input.

Gate: each corner fires once per dwell at mixed scales; a fullscreen window
and a drag suppress it; the rounding overlay stays above the bar and dock
and out of captures.

## Phase 4 — Overview integration

Typing in the compositor's overview opens the launcher with that text.
The shell receives a single activation and takes keyboard focus only
when the launcher is ready. Preserve the compositor's selected card and
space while the launcher is open. The dock and bar stay visible above
the overview where configured. The backdrop comes from
[wallpaper](shell-wallpaper-plan.md) Phase 5.

**Gate.** Launch by keyboard alone without losing or duplicating the
first character. Escape returns to the selected card. Close that window
or restart the shell during handoff and verify a valid focus target.
Record the navigation rules in
[shell architecture](shell-architecture.md).
