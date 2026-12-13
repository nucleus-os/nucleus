# Shell launcher and clipboard plan

Status: active. Start after Phase 3 of
[surface hosting](shell-surface-hosting-plan.md) and Phase 2 of
[configuration and control](shell-configuration-and-control-plan.md).

## Invariant

The launcher is one searchable surface over providers. A provider turns a
query into ranked results and a result into a typed action; it owns no
view. Applications start only through the session's
[launch contract](../session/nucleus-session-contract.md#application-launch-result).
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
- **Commands.** Every shell command and panel, including each control
  center module.
- **Windows.** Open windows; confirming activates one and restores it if
  minimized.
- **Session.** The session menu's actions.
- **Wallpaper.** Wallpapers from the configured directories.
- **Menu.** A `nucleus msg` request that presents choices read from its
  input and returns the selection, and configured menus that run a command
  with it.

Gate: each provider answers by prefix and, when configured, unprefixed; a
slow provider never delays another's results; the menu request returns its
selection, an empty result on cancel and an error when the shell is
absent.

## Phase 4 — Clipboard history

Record selections through `ext-data-control`: text and images, each kept
in its offered type. Skip any selection carrying the password-manager
hint. Keep a bounded number of entries in a sealed record; pinned entries
do not count. Re-serve the selection after its source exits when the
preference is on.

Present the history as a panel: search, text and image previews, pin,
delete and clear. Confirming an entry sets the selection and, when
configured, pastes it through the shell's trusted virtual keyboard.

Primary selection is not recorded. The compositor does not register it; it
starts with a [named consumer](../compositor/shell-agnostic-compositor-architecture.md#wayland-protocol-coverage).

Gate: fixtures copy text, a large image and a secret-hinted selection; the
secret never reaches memory history or disk; the record is unreadable
without its key and memory-only while the keyring is locked; an entry
pastes back byte for byte; the bound evicts the oldest unpinned entry.
Record the provider and history rules in
[shell architecture](shell-architecture.md).
