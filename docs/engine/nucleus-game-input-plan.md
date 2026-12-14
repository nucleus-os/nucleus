# Nucleus game input plan

Status: active. Phases 1 and 2 follow Phase 2 of the
[Linux application host plan](../platforms/linux/linux-app-host-plan.md). Phase 3 follows
Phases 5 and 8 of the [NitroUI platform plan](../frameworks/nitro-ui/nitro-ui-platform-plan.md),
whose focusable views a controller navigates and whose Worklets runtimes read
controllers and pointer movement on an engine's render thread, and Phase 4 of
the [NucleusUI desktop foundations plan](../frameworks/ui/nucleus-ui-desktop-foundations-plan.md),
whose fullscreen windows it exposes.

## Invariant

A game reads controllers, locks the pointer, and fills the screen through
NucleusUI and the `@nucleus-os` modules over it, with no engine involved.
Input belongs to the platform, so a game's menus, its plain NitroUI screens,
and an engine's frame listeners read the same devices.

- **Controllers are platform input.** NucleusUI reports each connected
  controller in the standard gamepad layout of the W3C Gamepad
  specification, which Linux's kernel gamepad layout and Apple's extended
  gamepad profile both map onto: face and shoulder buttons, analog triggers,
  two sticks, the directional pad, and rumble.
- **State is a snapshot any thread reads.** A controller's state and a locked
  pointer's movement are readable from any thread without the main actor, so
  an engine's render thread polls them in a frame listener, while views
  receive the same input as events through the responder chain.
- **The platform reports devices, not intent.** It defines no input actions,
  bindings, or dead-zone policy; games and libraries build those in
  TypeScript or Swift over the raw state.

On a [browser host](../platforms/web/nucleus-web-platform-plan.md#phase-5--run-a-complete-application)
the event loop samples permitted devices. Keep snapshot access independent
of native polling threads. Treat fullscreen, pointer lock and rumble
as separate capabilities. Before claiming support, test user activation,
refusal, focus loss and revocation. Game input remains outside the
ordinary Web application gate.

## Phase 1 — Read controllers

- **macOS.** GameController's `GCController` reports controllers with the
  extended gamepad profile and their connection and disconnection.
- **Linux.** Devices udev tags as joysticks are discovered and hot-plugged
  through udev and read through evdev; logind grants the session's user
  access to them. The kernel's drivers for Xbox, DualSense, and Switch
  controllers report the kernel gamepad layout, which maps directly onto the
  standard layout.
- **Model.** `GameController` carries an identifier stable while the
  controller stays connected, a name, and a state: each button's pressed
  flag and analog value, and each stick's axes from −1 to 1. Reading the
  state from any thread returns a consistent snapshot with its timestamp,
  without blocking the thread that updates it.
- **Views.** Button presses arrive as events through the key window's
  responder chain. The directional pad and the left stick move focus among
  focusable views by direction, the south button activates the focused view,
  and the east button cancels, as on consoles and tvOS.
- **Rumble.** A controller plays dual-motor rumble with strong and weak
  magnitudes and a duration, through `GCDeviceHaptics` on macOS and the
  kernel's `FF_RUMBLE` effect on Linux.

Gate: on Linux, a `uinput` gamepad hot-plugs, reports its buttons and sticks
in the standard layout, disconnects, and accepts a rumble effect; a thread
other than the main thread reads consistent snapshots while input streams.
On macOS, the translator's tests turn GameController values into the same
states with no device present. On both hosts, the directional pad moves focus
across a grid of buttons and the south button presses the focused one. The
user qualifies an Xbox controller and a DualSense on both hosts.

## Phase 2 — Lock and hide the pointer

- **Lock.** A window locks the pointer: it stays in place, hidden, and the
  window receives relative motion until the application unlocks it or the
  window loses focus. On Linux this is `zwp_pointer_constraints_v1`'s locked
  pointer with `zwp_relative_pointer_v1`'s unaccelerated motion, which the
  Nucleus compositor already implements. On macOS the host detaches the
  cursor with `CGAssociateMouseAndMouseCursorPosition` and reads `NSEvent`'s
  deltas.
- **Ordering.** Follow the [seat input rules](../desktop/desktop-concurrency-plan.md#phase-4--bound-input-acquisition-without-splitting-seat-policy).
  Publish the accumulated movement with a lock generation and sample
  sequence as one consistent snapshot. Each reader keeps its own previous
  sample. Reset its baseline on a new generation, including after focus
  loss, revocation or source replacement. Cursor-plane position coalescing
  cannot change relative-motion totals.
- **Movement.** Pointer events gain `movementX` and `movementY`, and while
  the pointer is locked the window accumulates them into a total that any
  thread reads, so a frame listener takes one frame's movement as the
  difference from its last read.
- **Hidden cursor.** `Cursor.hidden` hides the cursor over a view without
  locking it: `NSCursor.hide` on macOS, and no cursor surface on Wayland.

Gate: under the headless compositor, a locked window receives relative motion
while the pointer stays in place, another thread reads the accumulated total,
and focus loss releases the lock; the macOS translator's tests turn AppKit
deltas into movement; a view with `Cursor.hidden` shows no cursor on both
hosts. Replay high-rate motion across lock, revoke and relock with two
readers at different polling rates. Compare both totals with the ordered
event stream within each generation.

## Phase 3 — Reach input from JavaScript

`@nucleus-os/input` exposes this plan's input as Nitro objects, and
`@nucleus-os/window` gains fullscreen:

- **Controllers.** `GameControllers` lists the connected controllers and
  reports connection and disconnection. A controller is a hybrid object whose
  state reads synchronously, also into a caller's `ArrayBuffer` so polling
  allocates nothing, and which plays rumble. Controllers pass into Worklets
  runtimes, so an engine's frame listener polls them on its render thread.
- **Pointer.** `PointerLock` locks and unlocks the pointer for a window,
  reports when the lock ends, and reads the accumulated movement from any
  runtime.
- **Fullscreen.** `WindowManager` enters and leaves fullscreen and reports
  changes.
- **Views.** Focusable NitroUI views take part in directional focus
  movement, so a controller navigates a NitroUI menu.

Gate: on macOS and Linux x86_64, a test application lists a virtual
controller, observes it connect and disconnect, reads its state from the
main runtime and from a Worklets runtime on another thread, polls into an
`ArrayBuffer` without allocating, navigates a NitroUI menu with the
directional pad, locks the pointer and reads its movement, and enters and
leaves fullscreen.
