# Compositor navigation and magnification

Status: active. Start after [native shell completion Phase 6](../shell/native-shell-completion-plan.md)
freezes the Swift baseline. Keep the additions outside the
[shell comparison](../shell/nitroui-shell-plan.md). Follow the
[desktop order](../../README.md#desktop-shell-parity).

## Invariant

A window keeps its identity, placement and current content when the user
changes how they see it. An interrupted gesture continues from the visible
state. Cancelling restores focus to the original live target. A window
shown elsewhere still has one input owner and one callback cadence.

The [compositor](shell-agnostic-compositor-architecture.md) owns windows,
spaces, focus, transforms, input and presentation. The shell supplies
wallpaper and launcher integration. Keep every core action available
by keyboard with the shell stopped. Use the [existing configuration
owner](compositor-configuration-system.md) for bindings and rules. Preserve
reduced motion and expose names, selection, actions and focus through
the [accessibility contract](../../frameworks/ui/accessibility-architecture.md).

The references are niri `c4a10faf` for workspace origins and Umbriel
`bfb0d7d2` for displaced workspaces, windowed fullscreen, scratchpads,
live previews and zoom. Exercise the workflows with native applications,
independent Wayland clients and Xwayland. Keep the existing retained
scene and transaction latch throughout.

## Phase 1 — Restore displaced workspaces

Today [output topology](../../../compositor/compositor-core/Sources/NucleusRenderServerRuntime/OutputTopology.swift)
remembers display coordinates. [Window migration](../../../compositor/compositor-core/Sources/NucleusCompositorWindowManager/LayoutActions.swift)
translates placement and restore geometry onto the fallback display.
Keep a separate origin for an involuntarily displaced workspace and its
windows. Preserve order, grouping, layout, normal bounds relative to the
work area, fullscreen and maximized state. Keep attached dialogs together.

On a confirmed topology change make displaced work reachable on a
remaining display. Keep its origin across further losses, including
headless operation. Restore on an unambiguous physical match, even
through a different connector. Refit to the new work area in logical
coordinates. Preserve the user's intervening moves and layout edits.
Explicit placement replaces the corresponding return destination.
Never pull old windows onto a new virtual stream with a reused name.

**Gate.** Dock, undock, move one window manually and reconnect at a
different scale. Restore the untouched group without stealing focus or
moving the edited window. Repeat with duplicate identities, suspend,
loss of every output and a rejected settings preview.

## Phase 2 — Keep application fullscreen inside a window

Give the user a window action and a per-application rule for client
fullscreen requests. Let the application hide its own chrome while the
window keeps its tile or floating bounds, desktop decorations, neighbors
and panels. Track the client state separately from output fullscreen.
Keep the compositor's real fullscreen action available. Derive plane,
VRR and obstruction decisions from actual visible coverage.
Keep ordinary bar and dock settings in windowed fullscreen. Apply
[fullscreen hiding and reveal](../shell/shell-bar-and-widgets-plan.md#reveal-over-fullscreen)
only when the window takes over the output.

**Gate.** Enter and leave video fullscreen in a browser beside a second
window. Check initial and repeated requests, Escape, a compositor
fullscreen round trip, resize, a modal dialog and movement between
outputs. Verify configure order, focus, restored geometry and capture.

## Phase 3 — Summon and dismiss scratchpads

Store an existing window or group in a named scratchpad. Remember each
member's workspace, output and placement using Phase 1. Summon it on
the requested display above the active workspace, cycle its members,
hide it with focus restored or return a member to its workspace. Respect
modal parents. Keep hidden members out of ordinary layout, hit testing
and redraw demand. Preserve authorized [window streams](../screen-recording-plan.md#phase-4--publish-screen-and-window-streams-through-the-portal).

**Gate.** Summon a terminal and notes together from another workspace.
Close one, remove the original display and restore the survivor. Check
keyboard focus after reversal, lock, shell restart and removal of the
focused member. A hidden idle group consumes no frames.

## Phase 4 — Show live views of retained content

Use one committed source for multiple appearances. Umbriel's
`src/overview/surface_mirror.cpp` illustrates why each preview needs
its own crop. A window partway through a workspace slide can have only
a sliver left on the display. Derive preview geometry from committed
content before that clip. Apply the preview's own transform, clip,
color conversion and damage. Resolve each child and popup exactly once.

Carry [contribution and release evidence](compositor-presentation-correctness-plan.md#phase-3--preserve-changes-on-every-output)
through cached groups and repeated appearances. Register a read only
when needed. Keep ordinary output membership, preferred scale and focus
stable. Hit test overview controls without forwarding clicks to previewed
applications. Pace a visible live preview once even when it appears on
several displays. Bound work by visible area and update demand. Never
sample released storage. Use a safe placeholder when no authorized image
exists. Apply [exclusion](../screen-recording-plan.md#phase-5--share-picker-sharing-indicator-and-capture-exclusion)
to thumbnails and every captured appearance. Revoke views on lock.

**Gate.** Show a video in a card and a workspace miniature while its
window moves offscreen. Check cropping, colors, synchronized children,
callback counts, copy exclusion and delayed reader retirement. Repeat
with a minimized window, a disappearing client and memory pressure.
Measure GPU work and retained bytes against independent thumbnail copies.

## Phase 5 — Navigate windows and spaces

Connect the [existing gesture state](../../../compositor/compositor-core/Sources/NucleusCompositorPolicy/CompositorGesturePolicy.swift)
to the retained scene. The windows view places live cards near their
origins, minimizing crossings and keeping dialogs with parents. Keep
slots stable as neighboring content changes. The spaces view shows
workspace groups per output. Drag a card onto a workspace miniature,
including on another display, or perform the same move by keyboard.

Drive transitions continuously from gesture progress. Reverse from the
current presentation. Commit selection and focus only on activation.
Escape or an abandoned swipe cancels. Reconcile removals during a drag.
Complete [wallpaper Phase 5](../shell/shell-wallpaper-plan.md#phase-5--overview-backdrop)
and [window navigation Phase 4](../shell/shell-window-navigation-plan.md#phase-4--overview-integration)
here. Keep the overview usable while the shell restarts.

**Gate.** Select, move and close windows with keyboard, pointer and
gestures across mixed scales. Type to launch, dismiss the launcher and
restore the selection. Interrupt each transition with reversal, unplug,
lock and client exit. Compare card bounds, accessibility focus and hit
targets to the displayed frame. Require no stale previews or idle redraws.

## Phase 6 — Magnify a display

Offer keyboard and pointer controls to zoom, pan and reset per output.
Keep the point under the pointer fixed while zooming. Apply the final
view transform on the GPU. Map absolute input back through the same
sampled transform, preserve relative input and magnify the cursor once.
Use a composed cursor when the hardware cannot reproduce it. Reconsider
direct scanout and damage whenever the transform changes. Keep logical
layout and client backing scale stable.

Let screenshots and output streams independently select the ordinary
or magnified view. A window stream keeps its own framing. Apply exclusion
before magnification, preserve capture color and cursor mode, and
discard old desktop samples on lock.

**Gate.** Check pointer anchors, edge panning, clicks, touch, cursor
hotspots, mixed-scale crossings, reduced motion and reset. Compare both
capture choices with reference pixels and an excluded popup. Verify
return to eligible direct scanout and idle. Record the proven rules in
the compositor and shell architectures, preserve repeatable checks in
[qualification](compositor-hardware-qualification.md), update dependent
references and retire this plan.
