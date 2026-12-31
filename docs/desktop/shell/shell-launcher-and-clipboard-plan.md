# Shell launcher and clipboard plan

Status: active. Start after [control center](shell-control-center-plan.md)
Phase 3. Use [localization](shell-localization-plan.md) Phase 2 for the
application index and [configuration and control](shell-configuration-and-control-plan.md)
Phase 2 for state.

## Invariant

The launcher is one searchable surface over providers. A provider turns a
query into ranked results and a result into a typed action; it owns no
view. Applications start only through the session's
[launch contract](../session/bitmeadow-session-contract.md#application-launch-result).
Ranking is deterministic for a given query, index and usage record.

Clipboard history holds what the user copied and nothing an application
marked secret. It is sealed at rest, bounded, and readable only through the
shell's own surface.

## Current state

`DesktopApplicationProvider` reads name, command, icon and categories once
at start. `LauncherService` launches the applications a `launch` bind
names, with two hardcoded browser adjustments. There is no search, ranking
or surface. The shell uses `ext-data-control` for its pasteboard and keeps
no history.

## Phase 1 — Application index and ranking

Complete the index: localized names and comments, generic name, keywords,
categories, desktop actions, `TryExec`, `OnlyShowIn` and `NotShowIn`,
`StartupWMClass`, D-Bus activation, and where the entry comes from (system,
user, Flatpak, Snap). Reload when an application directory changes.
Resolve `Terminal=true` through one configured terminal.

Add fuzzy matching over name, generic name and keywords with scores that
prefer prefixes, word starts and consecutive characters. Boost by launch
count and recency from the state store, with a preference to disable
tracking and a command to reset it.

Move the browser adjustments out of the launcher into the configuration
that needs them, or delete them.

Gate: fixtures index a directory tree with hidden, localized, duplicated
and malformed entries; an added and a removed entry appear and disappear
without a restart; ranking for a recorded query set matches its expected
order with and without usage.

## Phase 2 — Launcher surface

Present the launcher as a modal panel: a search field, a virtualized list
or grid of results, pinned and recent applications when the query is
empty, categories, and each application's actions. `shell.launcher` states
the layout and defaults. A `launcher` shell command opens it with an
optional query.

The keyboard drives everything: type to search, move, confirm, open a
result's actions, switch category and cancel. Pinned applications reorder
by drag and the order is written to the configuration.

Gate: a fixture searches, launches, and launches an action by keyboard
alone; ten thousand results scroll without work for rows that are not
visible; focus returns to the previous window on cancel and when the
launcher's output disappears.

## Phase 3 — Providers

Give each provider a trigger word behind one prefix character, and let any
provider answer unprefixed queries when configured.

- **Calculator.** Arithmetic, functions, number bases and unit conversion,
  evaluated locally. Confirming copies the result.
- **Symbols.** Emoji and Unicode symbols by name and category, with a
  recent list.
- **Commands.** Commands and panels available to the launcher under the
  command table's caller and lock policy, including control center modules.
- **Windows.** Open windows; confirming activates one and restores it if
  minimized.
- **Session.** The session menu's actions.
- **Wallpaper.** Wallpapers from the configured directories.
- **Menu.** A `nucomp msg` request that presents choices read from its
  input and returns the selection, and configured menus that run a command
  with it.

Gate: each provider answers by prefix and, when configured, unprefixed; a
slow provider never delays another's results; the menu request returns its
selection, an empty result on cancel and an error when the shell is
absent.

## Phase 4 — Clipboard history

Give history its own `shell.clipboard.history_enabled` preference.
Disabling it closes the panel, cancels history transfers and pending
writes, clears the in-memory history and stops reading and writing the
sealed record. Keep ordinary copy and paste working. Preserve the sealed
history for re-enabling. Honor pending deletions before showing any
restored entry. Never backfill selections made while disabled. Re-serving
the live selection after its owner exits has a separate preference.

Record text and images through `ext-data-control` in their offered types.
Exclude selections carrying the password-manager hint from retention and
re-serving. Cap unpinned entries by count and all entries by total bytes.
Reject an oversized pin without evicting another pin.

Present the history as a panel: search, text and image previews, pin,
delete and clear. Confirming an entry sets the selection and, when
configured, pastes it through the shell's trusted virtual keyboard. Wait
for the original target to regain focus. Cancel automatic paste on lock,
target loss or a competing focus change.

Primary selection is not recorded. The compositor does not register it; it
starts with a [named consumer](../compositor/shell-agnostic-compositor-architecture.md#wayland-protocol-coverage).

Copy text, a large image and a secret-hinted selection. Verify exclusion
from memory history and disk, sealed storage, memory-only changes while
the keyring is locked and eviction of the oldest unpinned entry. Disable
history mid-transfer, unlock the keyring and restart the shell. Verify
live copy and paste still work. Re-enable history and check that the
previous entries return without deleted items or copies made while
disabled. Test exact paste delivery and cancellation on focus loss.
Record the provider and history rules in
[shell architecture](shell-architecture.md).
