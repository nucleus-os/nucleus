# Mac window transition plan

Status: active. Phase 1 is next. This work extends the
[AppKit host](macos-metal-app-host-plan.md#phase-4--implement-the-appkit-window-input-and-frame-host)
within the [native baseline](../../README.md#native-ui).

## Invariant

From the first valid frame until the window leaves the screen, keep its
content visible. AppKit owns window geometry, Spaces and fullscreen
animation. Nucleus owns layout and pixels. Keep one Metal layer per
window. A presented image may cover a brief transition while a fresh
frame is pending. A superseded frame may never be newly admitted.
At rest the latest scene must fill the exact backing extent, with sharp
text and input aligned to the visible controls.

Keep this work inside the Mac host and presenter. Preserve the shared
renderer, Swift API, Metal 4 queue ordering and asynchronous steady-state
path. The [idle backlog](../../frameworks/ui/native-layout-qualification.md#where-a-backlogged-scroll-waits)
can occur in an AppKit clear with no Nucleus scene. Treat a connection
to fullscreen as a hypothesis. Do not add a recovery scheduler here.

## Phase 1 — Locate the visible discontinuity

The reported black interval and jump have no frame-by-frame attribution.
The [clear control](../../../integration-tests/mac-host/Fixtures/MacHostFixtureApp/DisplayControl.swift)
starts its display link only after fullscreen entry. The
[scroll fixture](../../../integration-tests/rendering/Sources/RendererScenes/MutationWindow.swift)
waits for stable geometry before measurement. Neither tests continuity.

Build a transition case in the existing Mac display lane. Follow the
[physical procedure](../../graphics/application-render-qualification.md#mac-window-transitions).
Compare the production Swift window with an AppKit Metal window that
already has visible content. Preserve the original controls. Trace
geometry and the last old-size and first new-size frames through the
transition, including exit. Establish whether the loss occurs in
the fixture, AppKit animation, layer coverage, publication or presentation.

**Gate.** Record the first discontinuity or a bounded failure to reproduce
for each path. If only the diagnostic window goes blank, correct its
visual behavior separately and retain the original timing protocol.
Require measured production evidence for each change below. Close a step
with its control results if the existing behavior already meets its gate.

## Phase 2 — Separate geometry from presentation lifetime

Today [MacSceneView](../../../platforms/macos/Sources/MacHost/MacSceneView.swift)
forwards size and live-resize notifications. [MacOutput](../../../platforms/macos/Sources/MacPresentation/MacOutput.swift)
revokes the generation and rewrites the layer properties on configuration.
[MetalLayerPresenter](../../../platforms/macos/Sources/MacPresentation/MetalLayerPresenter.swift)
invalidates its link and clears pending state before configuring a visible
attachment. Count this work before changing it.

| Change | Owner and required action |
| --- | --- |
| Same effective values | Ignore duplicate configuration. Preserve pending damage, UI demand and the final redraw. |
| Logical bounds | Main actor updates scene layout and input mapping together. Preserve fractional points even when pixel size is unchanged. |
| Backing scale or pixel extent | Derive pixels from the content view's backing conversion. Update changed layer fields on the main actor and publish coherent geometry to the render owner. |
| Screen, refresh preference, color space or dynamic range | Reevaluate only affected properties. Reject incompatible offers and reset timing history when the clock changes. |
| Hide, detach, close or replace | Stop obsolete delivery immediately. Resume only the newest visible state. Retire accepted work independently. |

Keep the existing admission check at commit. Invalidate stale geometry
even when the same layer and display link survive. Coalesce intermediate
updates per window. Preserve the latest publication and outstanding
serials across changes. Recreate the link only when its binding requires
it. Never wait for rendering on the main actor or spin on a mismatched
drawable.

**Gate.** Extend the [adapter checks](../../graphics/application-render-qualification.md#platform-adapters).
Hold UI delivery, recording and retirement separately across A → B → A,
same-pixel scale changes, reentrant configuration, hide, close and late
completion. Require no stale admission, one retirement per accepted
serial, at most two outstanding frames per window and eventual display
of the last edit even when no more input arrives. Repeated identical
notifications cause zero link replacements or redundant layer writes.

## Phase 3 — Preserve content through fullscreen entry and exit

Keep the standard AppKit fullscreen animation. Compare the current
top-left placement with AppKit's
[scaling of existing contents](https://developer.apple.com/documentation/appkit/nsview/layercontentsplacement-swift.property).
Use one owner for placement. Check whether a drawable-size change
actually preserves the old image. Accept temporary scaling only where
it improves continuity and ends on a correctly rendered destination.
Avoid stretching text throughout interactive resize.

Use AppKit's transition notifications to coordinate the destination
draw only where needed. Handle failed entry or exit and interrupted
transitions from the window's actual state. Do not rely on elapsed time.
If geometry and content still land in different transactions, isolate
a [transaction-synchronized](https://developer.apple.com/documentation/quartzcore/cametallayer/presentswithtransaction)
experiment. Prove Metal 4 scheduling, transaction ownership and callback
safety before adopting it. Keep ordinary presentation asynchronous.

**Gate.** Pass entry, exit, reversal and failure checks without blank
content, an exposed strip, a stale flash or a final size jump. No extra
permanent surface, screenshot overlay, artificial delay or second clock.

## Phase 4 — Keep live resize and display changes interactive

Render the latest layout during a drag. Bound queued work when AppKit
outpaces rendering. Reconcile final geometry on release even if the
last intermediate frame failed. Move a visible window between displays
with different scales and rates. Exercise a color-range change, temporary
occlusion, restoration and close during the move. Keep unaffected
windows independent.

**Gate.** Show intermediate layout updates during a continuous drag.
Verify hit testing, clipping, backing pixels and the final scene against
a fresh render. Account for every replaced resource and return to idle
without polling. Record unavailable mixed-display or range cases as open.

## Phase 5 — Qualify continuity and normal presentation

Repeat the [transition matrix](../../graphics/application-render-qualification.md#mac-window-transitions)
with diagnostics removed. Compare the never-fullscreen, settled fullscreen
and returned-window cases. Preserve the opaque fullscreen Direct path
where established. Report the intermittent extra refresh independently.

**Gate.** Record matched before and after evidence, unresolved hardware
coverage and any regressions. Keep only changes supported by the controls.
Update the [presentation contract](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)
and host plan with the implemented behavior. Leave repeatable checks and
evidence in application render qualification, retire this plan and update
the index. Resume the [native baseline](../../README.md#native-ui)
review without starting language integration.
