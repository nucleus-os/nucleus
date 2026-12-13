# Shell configuration and control plan

Status: active. Phase 1 precedes Phase 5 of
[screen capture](../screen-recording-plan.md), whose shortcuts are shell
commands.

## Invariant

Every shell capability is one typed command, reachable three ways: a view
action, a bind the compositor accepted, and a `nucleus msg` request. The
three share one command table and one validation path. The shell never
matches raw keys.

What a person states about the shell lives in the one
[configuration document](../compositor/compositor-configuration-system.md)
under `shell`, and reaches the shell as its typed projection. What the shell
observes or remembers lives in a shell state store: usage counts, history,
last selections and toggles. Both the settings interface and `nucleus msg`
change configuration through the configuration owner. No shell code writes
the document.

## Current state

The shell projection carries the displayed binds, the cursor theme and the
idle timeout. The shell-owned bind actions are `launch` and the hotkey
sheet. Every control request is routed to the session or the compositor.
The configuration service has no mutation API and watches a file, not its
directory. The wallpaper path is a member of `SessionConfiguration`.

## Phase 1 — Command table and control route

Define `ShellCommand`: present, dismiss or toggle a panel by identifier with
an optional context; lock; and the commands each later plan adds with its
feature. A bind action owned by the shell carries a `ShellCommand`. The
compositor matches keys, accepts the action and forwards it over the policy
channel, as it does today.

Add a `shell` request group to the control protocol. The session routes it
to the running shell over the shell's control capability and returns a typed
reply. With no shell running, or a replacement shell that does not serve the
group, the reply says the request is unsupported. `nucleus msg watch` gains
shell events: a panel opened or closed, and each later plan's state.

Delete the bespoke hotkey-sheet actions and express them as panel commands.

Gate: a fixture issues the same command by bind, by control request and by
view action and observes one effect and one watch event each; an unknown
command and an oversized argument are rejected at receipt; a request during
a shell restart gets the unsupported reply and never blocks the session.

## Phase 2 — Configuration mutation and shell state

Give the configuration service a mutation API: set or clear a value at a key
path, validate the candidate generation, write the document atomically with
its permissions, and publish. A rejected mutation leaves the file and the
active generation untouched and returns the diagnostic. Watch the directory
so an editor's rename-and-replace save reloads. `nucleus msg config set` and
`config clear` are its first clients.

Add the shell state store under the session's XDG state root: one owner,
typed records, atomic writes, a size bound per record and a reset when a
record cannot be decoded. A record may be sealed with a key held in the
Secret Service; while the key is unavailable the record lives in memory and
is written when the keyring unlocks. Notification and clipboard history are
its sealed consumers.

Gate: concurrent mutations from two clients produce one valid generation
each, in order; a mutation racing an editor save loses or wins whole; a
killed write leaves the previous document; a corrupted state record resets
that record alone; a sealed record is unreadable on disk and survives a
keyring lock and unlock.

## Phase 3 — Shell schema

Grow `shell` with one section per consumer, each landing with the plan that
consumes it: bars and named widgets, panels, notifications, OSD, launcher,
clipboard, lock, idle, session, wallpaper, appearance, dock and hot corners.
The rules are common:

- A per-output override names a display by make, model and serial, else by
  connector, with the precedence [outputs](../compositor/shell-agnostic-compositor-architecture.md#outputs)
  use. It replaces only the fields it states.
- Named instances let one widget type appear more than once.
- The shell applies a publication as one value. A section the shell cannot
  apply is a diagnostic, never a partial state.
- Move the wallpaper selection from `SessionConfiguration` into `shell`.

Show configuration diagnostics in the shell as a notice naming the file,
line and key, and keep the stderr log for headless sessions.

Gate: replacing the configuration while panels are open keeps retained
widget identity and restores exactly one subscription per service; an
override applies on hotplug of the matching display; an invalid section
keeps the last valid generation and shows its diagnostic.

## Phase 4 — Automation and in-shell keys

Publish shell events on `nucleus msg watch`: wallpaper and palette changes,
appearance mode, lock and unlock, battery state, network and Bluetooth
radios, power profile and session ending. A `hooks` section names commands
per event. The session's launch path runs them in session units with the
event's values in the environment, at a bounded concurrency. Hooks before
logout, reboot and shutdown complete or time out before the action.

Bind the shell's navigation commands (confirm, cancel, next, previous,
category, copy, delete) through the keymap of
[desktop foundations](../../frameworks/ui/nucleus-ui-desktop-foundations-plan.md)
Phase 1, configurable under `shell`. Offer readline editing in every text
field as one preference.

Gate: each event runs its hook once with the documented environment; a
hanging hook cannot delay lock or shutdown beyond its bound; a rebound
navigation chord works in every panel, and super-modified chords are
refused because the compositor owns them.
