# Apple platform architecture audit

Status: active. Phase 1 is complete. Phase 2 routes demand per window.
The isolated event comparison is complete. Wake counts under load remain open.
Phase 3 has a [fullscreen implementation under qualification](../../graphics/application-render-qualification.md#appkit-paced-fullscreen).

The [UIKit host plan](../ios/ios-app-host-plan.md) owns the next Apple
implementation work. Its build probes can proceed independently of this
audit. Apply the window demand and transition controls below when sharing
presentation. Retain Mac-specific performance and service work here.

Nucleus owns application meaning, layout, retained content, effects,
input state and submission correctness. Give the host control over
platform gestures, geometry and system services. Each window has one
source of drawables at a time. Separate what needs work from when to
run it and how to obtain its target.

For each experiment compare correctness, work on both processors,
latency distribution, memory, energy and the code each platform must
maintain. Record unavailable measures. Retain, replace or defer each
candidate on evidence. Keep the [native baseline](../../README.md#native-ui)
review ahead of language integration.

## Phase 1 — Trace ownership

Complete. Follow a discrete edit from input through retirement.

| Boundary | Current owner | Audit result |
| --- | --- | --- |
| Events and geometry | [Scene controller](../../../platforms/macos/Sources/MacHost/MacSceneController.swift) | AppKit supplies bounds and visibility. The main actor updates input mapping and arms the presenter. Even an isolated edit normally waits for a display tick. |
| UI delivery | [Output and tick gate](../../../platforms/apple/Sources/ApplePresentation/AppleOutput.swift) | One replaceable target crosses to the main actor. Geometry revocation protects admission but can repeatedly cancel delivery during animated resize. |
| Publication | [Application services](../../../platforms/apple/Sources/ApplePresentation/AppleApplicationServices.swift) | Each window supplies roots to one shared scene. The publisher can carry another window's edits. |
| Scheduling | [Executor](../../../platforms/apple/Sources/ApplePresentation/AppleRenderExecutor.swift) and [presenter](../../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift) | The render thread adopts publications in order. The publisher can reuse an unexpired offer. Accepted plans identify unrelated edits and animation. |
| Asynchronous work | [Application services](../../../platforms/apple/Sources/ApplePresentation/AppleApplicationServices.swift) and render executor | The main actor retries blocked publishers. The render thread routes image readiness by consumer and resource generation. |
| Admission and retirement | [Presentation clocks](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks) | Preserve the generation check at commit, two outstanding slots per window, independent retirement and the distinction between GPU completion and visible presentation. |

The [two-window control](../../graphics/application-render-qualification.md#mac-application-window-demand)
confirmed redundant submissions. The [fullscreen probe](../../graphics/application-render-qualification.md#fullscreen-motion-remains-open)
identified lost intermediate layouts. Neither explains all steady-state
latency. The [desktop keymap](../../frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md#phase-1--dispatch-commands-and-bind-keys)
now assigns native editing interpretation to AppKit and command execution
to the shared responder chain. Implementation stays in the desktop plans.

## Phase 2 — Route demand per window

The host and Metal suites passed the damage check on the Studio
(`20261231T010200.326Z-4052109844`) and Air
(`20261231T010203.483Z-1597148632`). The subsequent
[window tests](../../graphics/application-render-qualification.md#mac-application-window-demand)
exercise settlement before waking the display link, local animation
and restoration. Keep the general damage path when independence is
uncertain. Still test publication pressure and concurrent decode
completion across several windows, including a hidden consumer.

1. Trace publication, credit, resource and animation wakeups separately.
   Count UI deliveries, link ticks, render checks and submissions per
   window. Include one active window among several stationary ones.
2. Use known dependencies to settle unaffected revisions before waking
   a link. Preserve ordered damage, shared resources, removed roots,
   lock changes, retry, observation and release obligations. When the
   affected set is unknown keep the damage check. Verify a hidden output
   cannot block settlement for active windows or miss its restore.
3. [Isolated edits and sustained scrolling](../../frameworks/ui/native-layout-qualification.md#event-driven-presentation-after-idle)
   support keeping the display link. Immediate submission won five of
   twelve phase-matched swap comparisons, tied five and lost two.
   Median paired savings were 4.13 ms at submission and 0.015 ms at swap.

**Gate.** Independent edits leave proven unaffected windows idle.
Shared edits reach every dependent window. No starvation, duplicate
admission or lost final update across hide, detach and late completion.

## Phase 3 — Hand geometry pacing to AppKit

The host now uses the original window, AppKit's duration, coalesced
layout delivery and one outstanding acquisition per transitioning
window. A blocked acquisition test covers independent rendering and
restoration at the newest size. Keep the link invalidated throughout
direct acquisition. Pausing alone aborted the isolated-edit fixture.
An observer confirmed smooth motion on the Air. Verify Studio motion
during Spaces, interrupted transitions, close and
rapid reversal. Exercise live resize separately, including tracking
modes, reversal and release.

**Gate.** Pass the [transition matrix](../../graphics/application-render-qualification.md#mac-window-transitions)
with visible intermediate layouts, stable text and control sizes,
camera-safe bounds, aligned input and no final snap. Include attended
motion checks and verify steady-state Direct presentation returns.

### Custom fullscreen coverage

Keep ordinary fullscreen windows on the camera-safe Spaces path. In the
[Air coverage experiment](../../graphics/application-render-qualification.md#coverage-beside-the-camera)
AppKit restored the safe height after the custom animation. A shadowless
borderless window in the current Space supported a full-size Direct
drawable. With automatic menu reveal, another window covered the strip
in the window ordering. Hiding the menu bar and Dock made the fixture
frontmost there. Keep that application-wide policy out of ordinary windows.

The opt-in `Window.requestPresentation(.immersive)` uses the current
Space. Escape and `.windowed` restore the ordinary window. The key
window borrows application presentation options only while active.
Run `ApplicationSceneTests/immersivePresentation` for coverage,
interruption, exit, a second key window, hiding and close. Repeat
`windowTransitions` to guard the ordinary Spaces path.

Keep the unobscured main rectangle and the optional upper regions from
[NSScreen](https://developer.apple.com/documentation/AppKit/NSScreen/auxiliaryTopLeftArea-uglc)
separate. Convert each to window-local points. Allow backgrounds across
the full surface. Exclude the gap between the upper regions from
controls, hit testing and accessibility. Remaining attended checks
include real pointer delivery on each side, access to system controls
after exit, switching applications, scale and display changes and
motion quality. Isolate any transient scaling on exit from the
interrupted entry, key change and hide cases in the automated run.

## Phase 4 — Requalify frame delivery

Compare isolated input, scrolling, large edits, idle resume, fullscreen
and returned windows with the [physical controls](../../frameworks/ui/native-layout-qualification.md#native-frame-headroom).
Keep plain Metal clears and the [backlog](../../frameworks/ui/native-layout-qualification.md#where-a-backlogged-scroll-waits)
as separate controls. Check window-local energy and wakeups at rest.

**Gate.** Account for input to presentation, missing timestamps and
late runs per launch. Resolve repeatable regressions. Keep unmeasured
hardware outside claims.

## Phase 5 — Audit Metal resources

Trace full-surface traffic, pass loads and stores, temporary textures,
painting dependencies, existing residency sets, pipeline compilation
and memory pressure. Evaluate heaps and archives where allocation or
compilation is measured. Preserve one composition authority and shared
glass semantics. Reopen external surface delegation only with evidence
for synchronization, lifetime and presentation feedback.

**Gate.** Explain the dominant costs at native and scaled resolutions.
Compare cold start, steady state, memory peaks and retirement under churn.

## Phase 6 — Compare native data paths

The [initial mobile-host comparisons](../ios/ios-app-host-qualification.md#native-data-comparisons)
retain both shared paths. Investigate JPEG orientation across metadata
and decode before pursuing the measured PNG opportunity.

Compare ImageIO downsampling with decoding a large source for a small
destination. Match orientation, alpha, profiles and cancellation.
Compare Core Text with the existing SkParagraph path at the immutable
layout boundary. Include multilingual shaping, fallback, wrapping,
selection, caret positions, glyph reuse and changing labels.

**Gate.** Record separate decisions for image and text paths. Require
semantic equivalence and an end-to-end benefit before replacing either.

## Phase 7 — Audit system services

Trace keyboard interpretation, composition, accessibility, menus,
clipboard, drag and drop, appearance and secure content to the platform
boundary. Reconcile gaps in [Mac host Phase 7](macos-metal-app-host-plan.md#phase-7--text-input-pasteboard-accessibility-and-menus).

**Gate.** Assign each operation one executor and a behavioral test in
its owning plan. Keep native service implementation in that plan.

## Phase 8 — Verify Apple boundaries

Review dependencies from Phase 1 onward against the
[mobile extraction](../ios/ios-app-host-plan.md#phase-3--connect-scenes-and-share-presentation).
Check that AppKit and UIKit lifecycle policy remain local and that
shared mechanisms have equivalent contracts. Use the
[regression checks](../ios/ios-app-host-qualification.md#shared-regression-checks).
Do not repeat the extraction here.

**Gate.** Record ownership in the runtime architecture and repeatable
checks in qualification. Retire this plan and resume native review.
