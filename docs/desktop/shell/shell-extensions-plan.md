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
model. Bitmeadow confines each extension independently.

An extension contributes entries of fixed kinds: a bar widget, a panel, a
control center toggle, a launcher provider, a desktop widget, a layer
surface, and a background service. Each entry's view is hosted in a
Swift-owned container of [surface hosting](shell-surface-hosting-plan.md).

## Phase 1 — Choose the runtime and isolation

Decide the runtime from the NitroUI result. If the shell adopts NitroUI,
an extension is a reviewed React bundle in its own process and runtime.
If the shell stays Swift, compare an out-of-process declarative
tree against a small embedded interpreter in a helper process. Measure
start time, memory per extension, an update's latency to the screen and the
cost of a stall, and record the choice with its evidence.

Start each process under OS-enforced confinement before loading extension
code. Give it read-only runtime and bundle inputs and one bounded channel
to a trusted broker. The broker binds the channel to the extension, its
current generation and grants. Limit process creation, filesystem access,
descriptors, memory and queued work. Refuse startup if confinement fails.

Host a fixture widget and panel. Stall and kill the process while input,
lock and shutdown continue. Check inherited descriptors and attempt fresh
connections to Wayland, the session control socket, D-Bus and PipeWire.
Verify that the extension cannot independently open these endpoints, use
the network, read desktop state or start a child. Repeat with a second
extension holding different grants.

## Phase 2 — Host, manifest and lifecycle

Add the extension host: a manifest with an identifier, version, the
interface level it needs, its entries, the capabilities it asks for and a
settings schema; install from a directory or a repository; enable, disable,
reload and remove; and per-extension settings and state. Settings appear in
the [settings application](shell-settings-application-plan.md) from the
schema.

Check grants at the broker on every operation and before delivering
results. Revocation, disable, replacement and exit cancel outstanding
work and retire subscriptions. Reject stale replies and never carry a
grant to a different extension.

Test an ungranted operation beside a permitted one, revocation during a
request and replacement with a new generation. Verify no stale effects
or deliveries, full teardown and rejection of unsupported interface levels.

## Phase 3 — Contribution points and interface

Implement each entry kind and the interface extensions call: palette and
appearance, configuration and their own settings and state, notifications,
the clipboard, media, system statistics, outputs and the focused output,
shell commands, idle watches, audio spectrum, network requests, and
launching a process through the session. Provide a declarative view set
that maps onto BitmeadowUI: layout, text, glyph, image, button, toggle,
slider, select, input, progress, graph, and drag and drop.

Grant individual operations. A panel grant confers no authority to
approve an edit or act on a trusted surface. Limit launch requests to
explicitly granted applications and validated arguments. Keep arbitrary
commands, inherited capabilities and unrestricted desktop connections
outside the interface. Apply [offline mode](shell-configuration-and-control-plan.md#phase-4--shell-schema-and-offline-mode)
at the broker and the catalog client.

Exercise every contribution kind through service loss, output change
and accessibility traversal. Test denied command and launch requests,
including indirect requests from contributed views. Verify an offline
extension cannot fetch through a granted network operation.

## Phase 4 — Distribution

Add sources that publish a catalog, signed updates, an update policy, and a
browser in the settings application. Video wallpaper, EasyEffects profiles
and other features the [inventory](noctalia-parity-inventory.md#deliberate-differences)
leaves to extensions are published this way.

Reject a bad signature while keeping the installed version running.
Require new grants before enabling added capabilities. Verify offline
mode stops catalog and update requests and removing a source preserves
enabled extensions.
