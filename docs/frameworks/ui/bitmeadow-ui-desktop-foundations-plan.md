# BitmeadowUI desktop foundations plan

Status: active. Phase 1 supplies commands and the keymap to
[native applications](../../README.md#native-application-foundations).
[Shell configuration and control](../../desktop/shell/shell-configuration-and-control-plan.md)
Phase 5 and [macOS host](../../platforms/macos/macos-metal-app-host-plan.md)
Phase 7 consume them independently. Phase 2 is complete. It
follows the completed Phase 2 of the
[Linux application host plan](../../platforms/linux/linux-app-host-plan.md), whose touch and
trackpad gesture events it recognizes, and precedes Phase 4 of the
[NitroUI platform plan](../nitro-ui/nitro-ui-platform-plan.md).
Phase 3 can use the [qualified window samples](../../graphics/application-render-qualification.md#window-timing-checks)
on the macOS Phase 4 and Linux Phase 2 hosts. Its report supplies the
[native NitroUI comparison](../nitro-ui/nitro-ui-native-qualification.md#measurement-and-acceptance).
Phase 4 also requires macOS host Phase 7. Phase 5 follows Phase 4.
Both supply NitroUI platform Phase 8.
The [Bitmeadow terminal](../../desktop/bitmeadow-terminal-plan.md) and downstream editors build on this plan.

## Invariant

BitmeadowUI supplies what a multi-window desktop application needs, so the
engine editor, its terminal, and its code editor build on BitmeadowUI and add no
window, focus, key-binding, gesture, or container machinery of their own:

- every operation a person invokes from the keyboard, a menu, or a palette is
  a command dispatched through the responder chain and bound to keys by one
  keymap;
- gesture recognizers decide which view takes each pointer, touch, and
  trackpad sequence;
- one frame-time report measures every frame-budget gate;
- an application opens and closes windows while it runs, and a second launch
  of an application reaches the process already running;
- split, tab, and outline views arrange an application's content.

Commands, gesture recognizers, windows, views, and the frame-time report are
public `Bitmeadow` API:
each lands with its doc comments, and the SDK skill teaches it in the same
change. The engine repository's frame-budget gates read the report through the
published SDK. Every view follows the
[UI authoring model](ui-authoring-model.md): a retained view mutated through
its properties, built with the view builder, with no reconciler.

Each platform window is a `WindowScene` with a `UIContext` of its own, and a
view never moves between contexts. Content that moves between windows is a
model object that builds a new view in its destination window's context, so
its state lives in the model and never in the view.

### Portable control behavior

Use [PhysicalKey](../../../frameworks/foundation/Sources/BitmeadowInput/PhysicalKey.swift)
and the same responder operations across hosts. In shared controls,
exercise a reserved shortcut, composition in progress, gesture cancellation
and delayed service failure. Keep extra top-level windows and global
shortcuts conditional on host support. In [browser trials](../../platforms/web/web-platform-qualification.md#application-and-delivery)
report a frame callback separately from confirmed display.

## Shared native behavior

Keep Swift-only fixtures for command routing, gesture competition, tab
order, accessibility, text composition, window closure and collection
reuse. Include a focused row that moves during a snapshot and a popup
whose anchor disappears. Require stable identity, one event delivery and
predictable focus restoration. Reuse these cases with Swift inside React
and React inside Swift in [native integration](../nitro-ui/nitro-ui-native-integration-plan.md)
Phase 4. Run the [Swift list](../nitro-ui/nitro-ui-native-qualification.md#one-application)
after the keymap and native text adapters. Use ordinary declared scenes
for the reference and the two-window report. Opening additional windows
on demand comes in Phase 4. Swift fixtures have no React dependency.

## Phase 1 — Dispatch commands and bind keys

A command is a named operation: a `CommandID`, a dotted name such as
`text.deleteWordBackward` or `pane.splitRight` that keymap files and palettes
use; a title; and an optional `Codable` argument. Commands are declared in the
application's command registry, which is the one list menus, palettes, and
keymaps read. Commands an application declares while it runs, such as the menu
items a NitroUI application declares, enter the same registry. A responder
handles a command through a handler it registers, with an optional validation
that reports whether the command is enabled and checked for that responder.
Dispatch walks the responder chain from the key window's first responder
through the window and the scene to the application, which handles commands
that need no window, such as opening one.

The keymap binds keystroke sequences to commands:

- **Keys follow the layout.** A key that produces a character is named by the
  character the active layout produces with no modifier but Shift, so a
  binding follows the layout as macOS Command shortcuts do: ⌘Z stays on the
  key labelled Z under AZERTY and QWERTZ. Every other key is named by its
  physical key. `Event` carries that character beside `characters`, from
  `charactersIgnoringModifiers` on macOS and the unmodified xkb level on
  Linux.
- **Sequences.** A binding is up to four keystrokes. A keystroke that begins a
  longer binding is held until the sequence completes, fails, or times out,
  and a failed sequence replays its held keystrokes as ordinary input.
- **Contexts.** Each responder declares context names, and a binding's
  predicate over the names along the focus chain, such as
  `CodeEditor && !Completion`, decides where it applies. The binding of the
  deepest matching context wins.
- **One command execution path.** Give active composition first refusal.
  Otherwise resolve explicit user overrides and application shortcuts
  before passing unclaimed text input to the host. A held sequence waits
  for resolution. Replay a failed prefix through ordinary input once,
  bypassing the failed match. Never feed a consumed event to a second
  interpreter. An explicit suppression consumes the key. Removing a
  binding restores ordinary fallback.
- **Native editing.** On macOS leave standard text navigation, selection
  and deletion to AppKit's key interpretation. Map supported selectors
  to the same validated Bitmeadow commands as menus and explicit bindings.
  Let AppKit resolve system and user text bindings. Keep the editor,
  document, selection and undo history in Bitmeadow. On Linux retain the
  editing keymap and text-input-v3 with xkb compose.
- **Typing wins over defaults.** No default binding claims a keystroke that
  types a printable character in the active layout: Option-L types `@` under
  the German Mac layout and AltGr-Q under the German PC layout, whatever a
  default binding names. This is decided per keystroke against the active
  layout, so switching layouts needs no keymap change. A user binding may
  claim such a keystroke.
- **User keymaps.** An application supplies its default keymap for each
  platform. A user keymap file, JSON in the application's configuration
  directory, adds and removes bindings and is reloaded when it changes. An
  unknown command or a malformed binding in it is reported through the
  context's diagnostic sink and skipped.

A menu item is one of two kinds:

- **A command item** names a command and its argument. Its enabled and
  checked state come from validation at the command's target, and the
  shortcut it shows is the keymap's binding for that command in the current
  focus. BitmeadowApp's command menus, from which the macOS host builds its main
  `NSMenu`, hold only command items.
- **A choice item** is one option of a menu built from data, such as one per
  asset or recent file. Choosing it returns the item's key to whoever
  presented the menu, as a select control returns its value. A choice is
  never registered as a command and appears in no palette or keymap; the code
  that presented the menu performs whatever command the choice selects.

`@bitmeadow/menus`, which Phase 5 of the
[NitroUI platform plan](../nitro-ui/nitro-ui-platform-plan.md) builds, maps onto these two
kinds.

`ActionID`, `Responder.setAction`, `tryToPerform`, and `performAction`,
`Control.sendAction`, `MenuKeyEquivalent`, and the shortcut switches inside
`TextField` and `TextView` are deleted with every caller. Text editing becomes
text commands with default bindings, and a control's primary action becomes a
closure the control stores and calls.

Gate: dispatch tests cover the chain from first responder to application,
validation, contexts at every depth, a sequence that completes, one that fails
and replays, and one that times out, a user keymap's additions, removals, and
reported errors, and composition taking keystrokes before the keymap. A
binding to ⌘Z matches the key labelled Z under QWERTY, AZERTY, and QWERTZ in
both hosts' key translation. Option-L under the German Mac layout and AltGr-Q
under the German PC layout type `@` while a default binding names them.
`TextField` and `TextView` editing passes its existing tests through the
host bindings. Exercise the macOS selector mapping with Control-key
editing, Option-arrow movement, selection, a user override and a
failed chord. Verify composition, text insertion and command execution
each occur exactly as requested, including when a menu matches.
A command item's shortcut text changes when a
user keymap rebinds its command, and a choice menu returns the chosen key and
registers no command.

## Phase 2 — Recognize gestures

Complete. The [API contract](bitmeadow-ui-api-contract.md#gestures) owns the
rules. BitmeadowUI has tap, long press, pan, swipe, pinch, rotation and hover
recognizers, applications subclass `GestureRecognizer`, and one arbiter in
each `WindowScene` decides between them. `ScrollView` scrolls through its
public `panGestureRecognizer`. Drag and drop, and with it collection
reordering, starts from a recognizer of its own: a pointer drags once it
moves, and a finger after a long press.
`View.shouldTakeCapturedSequence` is deleted.

The grant that hands the rest of a sequence to another owner landed with its
first user, the [scroll session](scrolling-architecture.md#tracking-sessions).

Gate evidence: `GestureRecognizerTests` drives pointer, touch and trackpad
event values through a scene and covers a single tap that waits for a double
tap, a pinch and a rotation together from a trackpad and from two touches, a
control's press cancelled by a scroll, a reorderable list that scrolls and
that reorders after a long press, and hovering. The scroll, drag and
reordering tests pass on recognizers. No finger on a real touch screen has
tried them.

## Phase 3 — Report frame time

Expose a public `FrameTimingReport` for a selected span of one window's
frames. Consume the [window frame timing contract](../../graphics/application-render-qualification.md#window-frame-timing)
qualified on each host. Keep platform clock conversion, refresh
prediction, missed-slot accounting and input attribution in the rendering
and host implementations.

For each comparable span report the sample count, median, p99 and maximum
frame time, missed refreshes, input latencies and evidence coverage.
Expose estimates and unknown results explicitly. Preserve the boundaries
between outputs and refresh policies. Tests and Tracy read the same
report. Document the percentile convention, empty spans and incomplete
feedback in the published API and SDK skill.

**Gate.** On macOS and Linux Wayland, an external SDK consumer reads
the report for two windows and verifies isolation, percentile results
and coverage against the rendering fixtures. Check that a stall costing
two eligible slots reports both misses independently of p99. Verify
that the key event follows its visible effect across an unrelated
publication. Compare Tracy with the same span. Verify that a consumer
can distinguish an unmeasured budget from a passing one through the
public interface alone.

## Phase 4 — Open and close windows while running

`WindowGroup` gains an identifier and a value type.
`WindowGroup(id: "workspace", for: WorkspaceID.self) { id in WorkspaceRoot(id) }`
describes windows the application opens on demand, one per value, built when
opened rather than at launch. `Application.openWindow(id:value:)` opens the
window for a value, or brings it forward if it is already open. A group
without a value type still opens once at launch. Each opened window is a new
scene with its own `UIContext` and visual context, presented through
`PlatformAppHost.present`, which both hosts accept at any time while running.

The host reports a close request (the close button, the close command, or the
compositor's `xdg_toplevel.close`) to a close handler the application sets on
the `Window`, which may defer the close, for example to save, and completes it
when ready. A window without a handler closes at once. Closing
disconnects the scene and releases its contexts. Whether closing the last
window ends the application is the application's choice; the default is to
keep running on macOS and to quit on Linux. An application reads and sets a
window's size on both hosts and its position on macOS. Wayland gives clients
no position, so on Linux the compositor places windows. A window enters and
leaves fullscreen, and the application observes the change: AppKit's
fullscreen space on macOS, and `xdg_toplevel.set_fullscreen` on Linux.

An application runs as one process per login session under its reverse-DNS
identifier. On macOS, LaunchServices delivers a second launch's URLs and
activation to the running process. On Linux, the first instance owns its
identifier's name on the session bus and exports `org.freedesktop.Application`.
A second launch calls `Open` with its URIs, or `Activate` with none, passing
the `XDG_ACTIVATION_TOKEN` it received, and exits. The running process hands
that token to `xdg_activation_v1`, so the window it opens or raises takes
focus. BitmeadowApp delivers both platforms' requests through one open handler.

Gate: on both hosts, an application opens, closes, and reopens windows for
values while running, and opening an open value's window raises it; a
deferred close keeps its window until its handler completes it; a window
enters and leaves fullscreen and reports each change; closing a window
returns its scene's resources to their teardown baselines; a second launch
with a path delivers it to the running process and exits, and under the
Bitmeadow compositor the window that opens takes focus.

## Phase 5 — Build split, tab, and outline views

- **`SplitView`** arranges its children along an axis, separated by dividers
  that drag, with minimum sizes and collapsing. The application reads and sets
  the divider positions to restore them. Split views nest into a tree, and each
  divider is an accessible splitter with a value.
- **`TabView`** shows one of its tabs under a tab strip. A tab is a model
  object with a title, a glyph, a modified marker, and a close button, which
  builds its content view on demand. Only the selected tab's content is in the
  view tree, so hidden tabs neither lay out nor record. Tabs reorder by drag,
  the strip scrolls when it overflows, and commands select, move, and close
  tabs. A tab dragged to another `TabView` in its window moves its view. A tab
  dragged to another window crosses through the platform's drag and drop as an
  in-process reference keyed by a token under a process-private type, never
  serialized; the destination asks the tab for a new view in its own context,
  and the source releases the old view. A tab dropped outside every window is
  reported to the application, which may open a window for it.
- **`OutlineView`** shows a tree as rows with disclosure and indentation,
  virtualized over the flattened visible rows the way `ListView` virtualizes,
  with stable `CollectionItemID`s. Children load on expansion, asynchronously
  when the source requires it. It supports keyboard expansion and collapse
  through commands, multiple selection, typing to select, and dropping on or
  between rows to reparent and reorder. Accessibility exposes the outline role
  with each row's level and expanded state as virtual elements.

Gate: an outline of one million nodes with 100,000 rows expanded scrolls
within the frame budget and materializes only its prepared rows and
the reuse pool, and expanding a node updates only the rows it adds; a hidden
tab's content records nothing; a tab dragged between two windows arrives with
its model state while its source view is released; nested split views resize
within the frame budget; outline rows report their level and expanded state
through AT-SPI and the macOS accessibility projection.
