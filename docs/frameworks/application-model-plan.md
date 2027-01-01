# Application model plan

Status: active. Phase 1 follows Phase 1 of the
[desktop foundations plan](ui/bitmeadow-ui-desktop-foundations-plan.md), whose
commands it validates. Phases 3 and 4 follow Phase 4 of that plan, which
opens windows by value. This plan owns undo, preferences, restoration and
documents. [Navigation](application-navigation-plan.md) owns screen history,
and the desktop's own settings stay with the
[configuration service](../desktop/compositor/compositor-configuration-system.md).

## Invariant

A person never loses work, and an application returns as they left it.

1. **The model owns state.** Views project it. Whatever undo, saving and
   restoration need is reachable without a view.
2. **Every change a person makes can be undone** in the order they made it,
   within the window or document it belongs to.
3. **Saving is automatic.** A crash loses at most the changes since the last
   autosave. A failed save never damages the previous file.
4. **State is typed and `Codable`.** Applications never handle string keys or
   untyped dictionaries.
5. **Storage never blocks the UI.** The main actor takes a snapshot, and
   encoding and file access happen elsewhere.
6. **The platform decides where and when.** Applications name data. Hosts
   choose directories, lifecycle events and file pickers.

## What exists

[Text editing](ui/bitmeadow-ui-api-contract.md#text-editing-input-methods-and-pasteboard)
has an undo history per field or text view. Views follow `@Observable`
models through [property updates](ui/bitmeadow-ui-api-contract.md#automatic-observation).
`WindowGroup` opens a root at launch.
Applications have no shared undo, preferences, restoration or documents.

Follow AppKit and UIKit for behavior: `UndoManager` found through the
responder chain, `UserDefaults`, scene restoration and `NSDocument`'s
autosave in place. Use typed Swift values where those use selectors, keys
and archives.

## Phase 1 — Undo across an application

`UndoManager` records inverse operations as main-actor closures over a
weakly held target, grouped by event and closed explicitly by a drag or a
typing run. A group carries a localized action name, which the undo and redo
commands show in menus. Performing an undo records its redo.

A responder finds its manager through the chain: a document's, else its
window's. A text field that edits a value inside a form keeps its own while it
has focus, and committing the edit registers one change with its parent.
Text composition closes before an undo runs. Removing a target drops
its operations. Each manager bounds its history.

**Removes** the text model's private undo stack as a separate mechanism.

**Gate.** An edit in a text view, a slider drag and a list reorder in one
window undo in reverse order and redo. Two windows keep separate histories.
A secure field contributes no text. A closed window releases its operations.

## Phase 2 — Preferences

Use the [application API review](application-framework-architecture.md#public-surface-review)
to distinguish a Foundation-style preference from a document or bundled
resource. Exercise an ordinary setting without a view, including absent
storage and a failed write. Keep persisted state independent of the
availability of Swift Observation.

An application declares a preference once with its name, type and default.
Reading is synchronous from memory, and writing notifies observers in every
window. Values are loaded before the first window opens.

macOS stores them in `UserDefaults`, so managed preferences apply.
Android uses the application's private storage, Windows its per-user
application data, and Linux one JSON file in the XDG configuration
directory, replaced atomically. An unreadable value reports a diagnostic, uses its
default and is kept until the application writes over it. A renamed or
retyped preference states its one migration.

Secrets never go here. They belong to the platform's credential store,
which this plan does not wrap.

**Gate.** Values survive a restart on every host. Interrupting a write
leaves the old or new file complete. A malformed value costs only itself.

## Phase 3 — Lifecycle and restoration

BitmeadowApp reports active, inactive, background and terminating, for the
application and each window. Termination can be deferred while work is saved, with
a bound the host sets. Background is the last moment an application can
count on, as on Android.

Each window's restorable state is its `WindowGroup` value and one `Codable`
value the application declares. Views with stable identifiers can add
theirs: scroll position by item, selection, split positions and the
navigation path. State is saved shortly after it changes and never at exit
alone.

On launch, windows reopen from saved values before any default window. A
value the application rejects is skipped. If the previous launch failed
while restoring, start without restoration and keep the state aside. macOS
follows the system's setting for windows after quitting. On Linux the
compositor restores placement where it can, since Wayland gives clients no
position. Secure text is never saved.

**Gate.** Killing an application with three windows brings back all three
with their content, scroll position and selection. State from an older
version is migrated or skipped. A restoration that crashes once does not
crash twice.

## Phase 4 — Documents

A document type names its content types, reads a file into a model and
returns a `Sendable` snapshot to write. `DocumentGroup` gives each open
document a window, an undo manager, a title and an edited state.

- **Autosave in place** runs when changes settle, on leaving the foreground
  and before closing. An untitled document autosaves to private storage and
  is restored with its window.
- **Writes are atomic** and leave the previous contents on failure. The
  error reaches the person, and the document stays edited.
- **Outside changes** reload an unedited document. An edited one asks, and
  never overwrites silently.
- **Access is a grant.** A document is opened through a file the platform
  handed over, never a path an application guessed: the open panel, a
  Finder or launcher request, the Android document provider or the Linux
  file chooser portal. Reopening uses the platform's persistent grant. This
  keeps the API unchanged when an application is sandboxed.
- **Recent documents** come from the platform's list where it has one.

Closing never asks to save what autosave already holds. It asks only for an
untitled document with content.

**Gate.** Kill an application during a write, fill the disk, change the file
from outside, move it, and remove its permission. Each keeps the last
complete contents and reports one clear outcome. Undo past a save marks the
document edited again.

## Phase 5 — Prove it outside

Build a multi-window text editor on the published SDK in the samples
repository, using only these APIs. Teach the model, its storage locations and
the restoration rules in the SDK skill. Move the invariant into the
[application framework architecture](application-framework-architecture.md)
and delete this plan.

**Gate.** The sample passes the gates of Phases 1 through 4 on Linux and
macOS, and restoration on Android.

## Not decided here

- Application identity, sandboxing and permissions need their own design.
  Document grants are the only assumption made about it.
- File syncing, version browsing and collaboration.
- Whether `RetainedObservationToken` becomes public. Decide it with the
  first sample that needs it.
