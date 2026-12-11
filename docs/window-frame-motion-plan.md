# Window frame motion plan

Status: complete. Its rules live in
[the runtime architecture](nucleus-runtime-architecture.md).

## Invariant

A window's motion is one animated value: its frame. Every layer inside the
window follows the frame's presented value in the renderer, the way Core
Animation's autoresizing and content scaling follow a layer's bounds, so the
window's parts cannot drift apart. The content a client draws for a new frame
applies in the same scene publication as the frame change that asked for it.
The compositor's loop asks for frames from state, never from the events that
changed it.

## Phase 1: Layers that follow their parent

Complete. A layer's `resizing` (`LayerResizing` in NucleusTypes, set through
`LayerPropertyUpdate.resizing`) is resolved by the presentation walk from its
parent's presented bounds at every frame, the way `CALayer`/`NSView`
autoresizing and content scaling follow a layer's bounds:

- **`.autoresizing(mask)`**: per axis, the leading margin, the size, and the
  trailing margin that `AutoresizingMask` marks flexible share the parent's
  change from its model bounds in proportion to their lengths. A window's
  content viewport keeps fixed chrome insets with a flexible size; its
  titlebar keeps fixed margins and height with a flexible width.
- **`.scalesToFill`**: the layer keeps its own bounds, and the walk scales it
  and its sublayers from the parent's top-left corner so they cover the
  parent's presented bounds. A client's surface tree and a resize snapshot
  scale this way, so a buffer of any size fills the eased viewport and rests
  unscaled when its size matches the frame.

The resolved bounds and matrix feed the draw, clips (whose radii stay in
points), backdrops, damage, and footprints through the walk's `LayerInput`.
Model values are untouched; resizing is presentation, never an animation. A
root, which has no parent frame, keeps its own geometry.

Gate evidence: `LayerResizingTests` (renderer) checks a viewport, a scaled
buffer of another size, a titlebar, and a control pinned to the top-right
corner against the root's presented frame at every 120 Hz frame of a spring
and of a spring retargeted mid-flight; the gpu-headless lane's
`gpuHeadless_aWindowWhoseRootAloneSpringsMatchesItsResolvedStillScene`
renders a window whose root alone springs and matches, pixel for pixel, a
still scene built at the resolved values.

## Phase 2: The answering commit applies with its frame

Complete. A commit that answers a waiting layout transaction, a toplevel's
acknowledging the configure the transaction sent or an Xwayland window's
buffer at the size it asked the X client for, waits in its surface's content
queue. It is ready only at a latch that applies its transaction: every other
entry of the transaction is answered, holds its answer too, or is past its
timeout. That latch applies the held commits first and then the transaction,
in one scene publication. A held answer wakes the outputs once its
transaction can apply; a waiting transaction's timeout arms the latch as
before, and a held answer to a superseded interactive-resize step applies at
any latch. Every other commit applies as before: at once, unless a FIFO
barrier or a commit timer holds it.

Gate evidence: the gpu-drm lane's
`gpuDRM_theAnsweringCommitAppliesWithItsFrame`, for an opaque and a
translucent client, answers a resizing tile between two frames: until the
next latch neither the window's frame nor its committed content changes, and
that latch changes both. It fails with the hold removed. The motion,
timeout, late-answer, interactive-resize, and kitty suites pass on the
gpu-drm lane and the KMS tier.

## Phase 3: Frame demand from state

Complete. Each turn of the compositor's loop, after it composes what is due
and before it chooses how long to sleep, `Desktop.armFrames()` arms every
output's clock from state: the retained store animating or holding a
revision some output has not presented, each queued content update's latch
(a held layout answer once its transaction can apply, a FIFO barrier's next
latch, a timestamp's aimed frame), and the waiting layout transactions'
timeouts. Commits, transactions, latches, and frames no longer arm clocks
for what they leave waiting, and the post-render sync is gone. One-shot
requests (input, damage, a new transaction's first latch) stay flags in the
clocks.

Gate evidence: the gpu-drm lane's
`gpuDRM_anAnimationThatDrawsNothingNewKeepsTheLoopAwakeUntilItEnds` runs the
runtime's order (compose, arm, sleep) and requires every wait while the tree
animates to end by the next refresh; it fails with the store's arming
removed. The compositor, timing, motion, and kitty suites pass on the
gpu-drm and gpu-headless lanes and the KMS tier.

## Phase 4: The window scene on one frame

Landed. `WindowSceneAuthor` authors each layout as model values and one motion:

- The root carries the frame, its shadow, corner radii, and border; a motion
  springs its position and size with one spring and one completion token,
  from the presented frame when it retargets.
- The content viewport autoresizes inside the root with the chrome insets
  and clips its children with rounded corners; the popup layer autoresizes
  with it, unclipped.
- The client's surface tree (its backing and subsurfaces) sits in a surface
  layer the model viewport's size that scales to fill the viewport, so the
  content rests unscaled at its committed geometry, whatever size the client
  chose, and stretches with the frame while it moves.
- The resize snapshot is a container the viewport's size when it was taken,
  scaled to fill the viewport, holding the snapshot where the buffer was. It
  covers the content from the capture and dissolves on the window's spring
  when the answer applies, or stretches with the frame until a late answer
  arrives.
- The titlebar autoresizes its width along the top inset; the traffic
  lights keep their size.
- Open, minimize, restore, and close keep their effect transforms on the
  root.

The per-layer scale math, the snapshot's capture geometry, and the overlay
flags are deleted; the author's motion state is the frame motion's
completion and extent, and the snapshot's lifecycle.

Gate evidence: `WindowSceneMotionTests` read what the presentation walk
draws at every 120 Hz frame of a resizing tile, with a buffer smaller than
the frame and offset in it, and the snapshot covers exactly the presented
frame throughout. The gpu-drm lane's `WindowMotionTests` capture every
refresh of a resizing tile (prompt and late answers), a same-size move, a
retarget mid-slide, and a drag that interrupts a slide: the content fills the
root's presented content rect with no pixel outside it. The KMS tier's kitty
suites and the gpu-headless corner-radius and mid-slide pixel tests pass. On
the seat tier, at a 4K monitor's 120 Hz, kitty plain and blurred presents at
every refresh through moves and resizes; the run found springs held in
motion after their last visible step, which now rest within a refresh of
it.

## Phase 5: Record the contract

Complete. [The runtime architecture](nucleus-runtime-architecture.md) states
the frame-motion and resizing rule under presentation clocks, the loop's
arming from state, and the answering-commit rule among the compositor's
contracts to clients.
