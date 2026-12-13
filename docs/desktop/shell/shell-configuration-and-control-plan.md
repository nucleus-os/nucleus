# Shell configuration and control plan

Status: active. Phase 1 precedes the night light panel. Phases 2 and 3
precede [screen capture](../screen-recording-plan.md) Phases 4 and 5
respectively. Finish Phases 4 and 5 in [native shell completion](native-shell-completion-plan.md)
Phase 2.

## Invariant

One typed command table serves view actions, compositor-accepted binds and
`nucleus msg` requests. Each entry declares its allowed callers, arguments,
lock policy and public events. The receiving owner checks authority before
acting. Only the compositor matches global shortcuts.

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
The service already validates and atomically replaces the whole document
and watches its parent directory. The supervisor gives the shell a duplicate
of its elevated descriptor and closes the peer. The control service checks
that descriptor by identity for replacement. The wallpaper path is a member
of `SessionConfiguration`.

## Phase 1 — Edit configuration keys

Extend the configuration owner with set and clear operations on schema
paths. Apply each edit to the latest user document, preserving unrelated
keys and omitted defaults. Clearing a key restores its inherited value.
Validate the complete candidate and reuse the existing atomic replacement,
directory watch and publication path. Preserve the file's permissions and
create a new file private to the user. Report invalid source or a rejected
edit without changing the file or generation.

Require the existing elevated capability for direct writes. The night
light panel commits the warmth and schedule through this path. Phase 3
adds requests from ordinary clients.

Gate on two concurrent edits retaining both changes, one generation per
effective change, a rename save racing an edit, unchanged permissions and
rejection of a missing or unrelated descriptor. Interrupt writes before
and after rename and observe only complete documents.

## Phase 2 — Shell state

After [system services](shell-system-services-plan.md) Phase 1, add the
shell state store under the session's XDG state root. Give it one owner,
typed records, atomic writes, a size bound per record and a reset confined
to an undecodable record. Seal private records with a key in the Secret
Service. While the key is unavailable, keep changes in memory. On unlock,
merge them with the existing record before writing. Honor deletions made
while locked.

The first consumer is portal restore state in screen capture Phase 4.
Notification and clipboard history use the same store.

Gate on restart, a corrupted record beside a valid one, and keyring lock
and unlock across pending changes. Verify that sealed content is unreadable
on disk without its key and that a missing key never resets a record.

## Phase 3 — Command table and control route

After [surface hosting](shell-surface-hosting-plan.md) Phase 3, define
`ShellCommand` to present, dismiss or toggle a panel by identifier with an
optional context. Add each further command with its consumer. A bind action
owned by the shell carries a `ShellCommand`. The compositor matches keys,
accepts the action and forwards it over the existing policy channel.

Add a `shell` request group. The supervisor creates a dedicated bidirectional
channel on each shell start. The session routes requests and typed replies
by channel generation and request ID. Bound pending requests, bytes and
response time. Cancel pending work on client disconnect or timeout.
Replacing the shell ends old requests and watches with `ownerRestarted`.
Discard late replies and never replay commands. A missing shell or one
that does not serve the group returns unsupported. Apply the existing
`watchOverflow` policy to slow readers.

While unlocked, allow same-user clients to open, close and toggle the
battery panel, night light panel and hotkey sheet and watch their open
and close events. Replace the bespoke hotkey-sheet actions with panel
commands. Each feature explicitly adds its public commands and events.
Deny everything else by default. Keep authentication, approval, capture
grants, credential input and synthetic input outside this table.

Let `nucleus msg config set`, `config clear` and the
[settings application](shell-settings-application-plan.md) propose a key
edit. The session validates it and asks the trusted native shell to show
the exact change. Bind approval to the requesting connection, operation,
key, value and configuration generation. The shell returns the proposal
ID through its private channel with the elevated descriptor. Verify the
descriptor and consume the approval once before committing the stored
edit. Reject stale proposals, cancellation, lock and loss of the approving
shell. Clients never receive the elevated descriptor.

Gate on one effect and one event per permitted invocation from each
route. Open the same panel by bind and control request without a pointer
press. Reject unknown, oversized and unauthorized requests. Stall a reader,
disconnect a caller and replace the shell with a pending edit. Verify
bounded session progress, single completion, no stale write and no reuse
of an approval by another caller.

## Phase 4 — Shell schema and offline mode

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
- Move the wallpaper selection from `SessionConfiguration` into `shell`
  with [wallpaper](shell-wallpaper-plan.md) Phase 1.

Add `shell.offline_mode`. When enabled, cancel outstanding shell network
fetches and block new ones, including retries, remote artwork, weather,
calendar sync, extension requests and catalog updates. Enforce it at each
network owner, including helper processes. Keep local data and network
device controls available. Resuming respects each feature's consent.

Show configuration diagnostics in the shell as a notice naming the file,
line and key, and keep the stderr log for headless sessions.

Exercise a fixture section with named instances and per-output overrides.
Reload with a panel open and hotplug the matching display. Verify stable
identity, one subscription per service and the correct override. An invalid
section keeps the last valid generation and shows its diagnostic. Repeat
with real widgets in [bar and widgets](shell-bar-and-widgets-plan.md) Phase 1.
Switch offline during a fixture request and verify cancellation, no retries
after restart and no request for a disabled feature when returning online.
Repeat with each network consumer as it lands.

## Phase 5 — Automation and in-shell keys

Publish shell events on `nucleus msg watch` as each producer lands. Cover
wallpaper and palette changes, appearance mode, lock and unlock, battery
state, network and Bluetooth radios, power profile and session ending.
A `hooks` section names commands per event. The session's launch path runs
them in session units with the event's values in the environment. Limit
concurrency. Hooks before logout, reboot and shutdown complete or time
out before the action.

Bind the shell's navigation commands (confirm, cancel, next, previous,
category, copy, delete) through the keymap of
[desktop foundations](../../frameworks/ui/nucleus-ui-desktop-foundations-plan.md)
Phase 1, configurable under `shell`. Offer readline editing in every text
field as one preference.

Gate on a fixture event running its hook once with the documented
environment, a hanging hook respecting the shutdown bound and lock
proceeding immediately. Verify a rebound navigation chord in every panel
and reject super-modified chords reserved for the compositor. Repeat the
hook cases with each real producer when it lands.
