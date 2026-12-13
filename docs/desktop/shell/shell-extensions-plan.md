# Shell extensions plan

Status: deferred until Phase 4 of the
[NitroUI desktop shell qualification](nitroui-shell-plan.md) decides how the
shell is authored. The extension runtime follows that decision.

## Invariant

An extension adds to the shell without joining its trust. Extension code
never runs in the process that holds the lock screen, credentials, the
trusted input devices or the supervised compositor connection. It reaches
the desktop through a typed, capability-scoped interface, and each
capability is one the user granted. A stalled or crashed extension cannot
delay input, unlock or shutdown.

Noctalia runs plugins as trusted Luau inside the shell with no permission
model. Nucleus matches what its plugins can contribute and not how they are
trusted.

An extension contributes entries of fixed kinds: a bar widget, a panel, a
control center toggle, a launcher provider, a desktop widget, a layer
surface, and a background service. Each entry's view is hosted in a
Swift-owned container of [surface hosting](shell-surface-hosting-plan.md).

## Phase 1 — Choose the runtime and isolation

Decide the runtime from the NitroUI result. If the shell adopts NitroUI,
an extension is a reviewed React bundle in its own runtime, apart from the
shell's. If the shell stays Swift, compare an out-of-process declarative
tree against a small embedded interpreter in a helper process. Measure
start time, memory per extension, an update's latency to the screen and the
cost of a stall, and record the choice with its evidence.

Gate: a prototype of the chosen runtime hosts one bar widget and one panel,
survives being stalled and killed, and holds no file descriptor, bus
connection or Wayland object of the shell.

## Phase 2 — Host, manifest and lifecycle

Add the extension host: a manifest with an identifier, version, the
interface level it needs, its entries, the capabilities it asks for and a
settings schema; install from a directory or a repository; enable, disable,
reload and remove; and per-extension settings and state. Settings appear in
the [settings application](shell-settings-application-plan.md) from the
schema.

Gate: an extension asking for an ungranted capability is refused that
call alone; disabling removes every entry and subscription; a manifest for
a newer interface level is rejected with a stated reason.

## Phase 3 — Contribution points and interface

Implement each entry kind and the interface extensions call: palette and
appearance, configuration and their own settings and state, notifications,
the clipboard, media, system statistics, outputs and the focused output,
shell commands, idle watches, audio spectrum, network requests, and
launching a process through the session. Provide a declarative view set
that maps onto NucleusUI: layout, text, glyph, image, button, toggle,
slider, select, input, progress, graph, and drag and drop.

Gate: a reference extension of each kind passes the service-loss, output
change and accessibility cases of the shell's own surfaces.

## Phase 4 — Distribution

Add sources that publish a catalog, signed updates, an update policy, and a
browser in the settings application. Video wallpaper, EasyEffects profiles
and other features the [inventory](noctalia-parity-inventory.md#deliberate-differences)
leaves to extensions are published this way.

Gate: an update with a bad signature is refused and the installed version
keeps running; removing a source removes nothing the user enabled without
asking.
