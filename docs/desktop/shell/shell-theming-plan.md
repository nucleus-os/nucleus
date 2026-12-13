# Shell theming plan

Status: active. Phase 1 starts after Phase 3 of
[configuration and control](shell-configuration-and-control-plan.md) and
precedes the surface plans, so new views are born on tokens.

## Invariant

Every color, radius, shadow, duration and type size a shell view uses comes
from a token. The configuration states the appearance; the shell resolves
it to one palette and one set of shape and motion tokens and publishes that
value to every surface at once. Applications learn the appearance through
the Settings portal. A palette change never leaves two surfaces on
different palettes for a frame.

Accessibility preferences outrank a theme: increased contrast, reduced
motion and reduced transparency apply to any palette, and text keeps a
contrast ratio of at least 4.5 to 1.

## Current state

NucleusUI has a 16-role palette and the shell reads color scheme, contrast,
reduced motion, reduced transparency and text scale from the portal's
appearance settings. Nothing in the configuration states an appearance. The
bar is opaque black and the lock screen hardcodes its colors.

## Phase 1 — Tokens and appearance settings

Remove every literal color, radius and duration from shell views. Extend
`ColorRole` with the container, surface level and inverse roles the shell's
surfaces need; this is public NucleusUI API and lands with its doc comments
and the SDK skill.

Add `shell.appearance`: light, dark or automatic mode; an accent; interface
and text scale; a corner radius scale; motion on, off and speed; shadow
strength; a transparency mode of solid, translucent or glass; and the
interface font. Automatic mode follows sunset and sunrise from the solar
schedule of native shell completion Phase 1, or stated times. Add
`appearance` commands and a watch event.

Gate: a fixture switches mode, accent and scale and every open surface
changes in one frame; increased contrast and reduced transparency override
the configured values; no shell view contains a literal color.

## Phase 2 — Publish the appearance to applications

Serve `org.freedesktop.impl.portal.Settings` from the shell's portal
backend: `color-scheme`, `accent-color`, `contrast` and reduced motion in
the `org.freedesktop.appearance` namespace, with change signals. The source
is the resolved appearance. The shell's own environment adapter reads the
same value directly instead of asking the portal.

Gate: in the session lane a GTK 4, a Qt 6 and a Chromium client follow a
mode change without restarting; a portal consumer started before the shell
restarts sees the value again afterward.

## Phase 3 — Palettes

Define the palette file: a named JSON document with light and dark role
sets and sixteen terminal colors. Ship built-in palettes written for
Nucleus and load custom ones from the configuration directory.

Derive a palette from the wallpaper: quantize the image, score candidate
source colors, and generate tonal palettes for each scheme (tonal spot,
content, vibrant, muted and monochrome). Implement the color appearance
model and tone mapping in Swift and check them against the published
reference vectors of the Material color algorithms. Regenerate when the
wallpaper changes, after its transition completes, and cross-fade the
change. A derived palette can be saved as a custom one.

Gate: reference vectors match within a stated tolerance; every generated
role pair meets its contrast floor across a corpus of wallpapers; the
palette of a given image and scheme is identical across runs.

## Phase 4 — Application templates

Render the palette into configuration files for applications that theme by
file. A template names its input, outputs, and optional commands before and
after. Expressions read a role in a mode and format and apply color
filters. Outputs are written atomically and only when changed, and commands
run through the session's launch path.

Ship opt-in templates for terminals, GTK 3 and 4, Qt, and common editors,
each with an undo. A template writes only files its entry names and edits
an existing file only by adding an include it can remove. User templates
live in the configuration directory.

Gate: enabling, re-rendering and disabling each built-in template leaves
the target application's files as they were before; an unchanged palette
rewrites nothing and runs no command; a failing command is reported and
does not block the others. Record the token and portal rules in
[shell architecture](shell-architecture.md).
