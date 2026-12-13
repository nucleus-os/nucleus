# Shell wallpaper plan

Status: active. Start after notifications Phase 3 in the
[shell order](../../README.md#desktop-shell-parity). Phase 5 lands with
[compositor navigation Phase 5](../compositor/compositor-navigation-plan.md#phase-5--navigate-windows-and-spaces).

## Invariant

Each output shows the wallpaper its configuration names, decoded off the
main actor at the output's size and held as one GPU image. A change never
shows a blank or half-decoded frame: the next image is resident before the
transition starts. The wallpaper draws only while it changes.

## Current state

`nucleus session --wallpaper` passes one path through
`SessionConfiguration`; without it the shell falls back to a hardcoded file
under `~/Pictures`. The image covers every output identically, cannot
change while the shell runs, and an unreadable file leaves no wallpaper
surface. Shell readiness waits for a resident wallpaper on every output.

## Phase 1 — Wallpaper from configuration

Add `shell.wallpaper`, replacing the session field and the hardcoded path.
State an image or a solid color, a fill mode (cover, fit, center, stretch,
tile, or one image spanning all outputs), a fill color, and per-output
overrides. A `wallpaper set` command changes it through the configuration
owner. Decode every format the [image loader](../../frameworks/ui/image-file-loading.md)
supports and downscale to the output.

A missing or unreadable image shows the fill color and a diagnostic. Shell
readiness accepts a presented solid color. Keep the independent
[bar requirements](shell-bar-and-widgets-plan.md#phase-1--bars-from-configuration)
and update the session contract with the new wallpaper rule.

Gate: fixtures set a wallpaper per output, change it without a restart,
apply each fill mode at mixed scales, and name an unreadable file; the
readiness contract holds in each case and a hotplugged output shows its
wallpaper on its first frame.

## Phase 2 — Transitions

Drive the transition shader with two resident images and one progress
value. Provide twelve effects including cross-fade, wipe, disc, stripes,
zoom, honeycomb, vortex, pixelation, diamond, golden spiral, melt and CRT.
Configure duration and edge softness. Select one effect, choose randomly
from a pool or disable transitions. Outputs transition together or
independently. Reduced motion cross-fades briefly.

Run all twelve effects against reference images at the start, midpoint
and end. Verify refresh-rate presentation after both images become
resident, continuity on interruption and no frame demand after completion.

## Phase 3 — Collections and rotation

Name wallpaper directories, with separate light and dark sets and
per-output directories. Rotate on an interval, in order or shuffled,
optionally recursing. Pause while a window is fullscreen and while locked.
Add next, previous and random commands and favorites. Keep the position
and shuffle order in the state store.

Gate: virtual-time fixtures rotate through a directory, pause and resume,
follow an appearance mode change to the other set, and continue from the
same position after a shell restart.

## Phase 4 — Picker panel

Present a wallpaper picker: a virtualized grid of cached thumbnails,
folders, a filter, sorting, an output selector, the fill mode, a solid
color, and favorites. Selecting applies through the same command.

Gate: a directory of several thousand images opens without decoding
off-screen thumbnails; selection by keyboard and pointer applies to the
chosen output; the panel passes accessibility traversal.

## Phase 5 — Overview backdrop

Provide a blurred, tinted copy of each output's wallpaper as the backdrop
of the compositor's windows and spaces overview. Prepare it from the
wallpaper alone. Keep desktop windows out of the blur. Retain a usable
background through shell restart. The compositor can present the
overview with its own solid background when no shell supplies one.

Gate: the backdrop is resident before the overview's first frame and
follows a wallpaper change. Record the wallpaper rules in
[shell architecture](shell-architecture.md).
