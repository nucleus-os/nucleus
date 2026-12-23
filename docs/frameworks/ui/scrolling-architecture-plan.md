# Scrolling architecture

Status: active. Phases 1 through 6 are implemented. Nobody has judged the feel by hand
yet, so its evidence is the comparison with Apple's recordings. This plan owns scrolling for every view and host: tracking, motion, prepared content,
floating views and observers. The [rendering pipeline](../../graphics/rendering-pipeline-plan.md)
owns animation in general, frame timing and late input sampling. The
[bounds-origin model](bounds-origin-model.md) stays: the scroll position is
the clip view's bounds origin.

## Invariant

Content under a scroll gesture moves with the display, whatever the UI is
doing, and never shows content that is not ready.

1. **One owner of the offset at a time.** A tracking session owns it while
   fingers hold the content. The motion that follows is fixed when it begins,
   and whoever interrupts it first takes the offset it shows.
2. **The UI synchronizes, and never paces.** The session shows an offset,
   then tells the UI. What the UI reports can trail what is on screen.
3. **Content is prepared before it is needed.** The UI draws beyond the
   visible area while it is idle, and ahead of the motion while it moves.
4. **Running out holds.** Past the prepared content the offset waits for the
   UI. Nothing blank is ever shown.
5. **Motion is a function of time.** Position and velocity follow from the
   session's state and a presentation time, so each display evaluates its
   own target and an interruption starts from what is shown.

## What macOS does

AppKit calls this responsive scrolling. Its [10.9 release notes](https://developer.apple.com/library/archive/releasenotes/AppKit/RN-AppKitOlderNotes/index.html)
and [WWDC 2013 session 215](https://nonstrict.eu/wwdcindex/wwdc2013/215/)
(an unofficial transcript) describe it:

| Behavior | AppKit | Nucleus after Phase 3 |
| --- | --- | --- |
| First event | Hit tested on the main thread | Same |
| Later events of the gesture | Captured privately and handled on a background thread until the gesture and its animation end. A consecutive gesture continues the session without a hit test | Each goes through the UI |
| Reported position | The main thread is asked to synchronize. The visible rectangle can differ from the screen meanwhile | The UI samples each frame, the renderer runs a glide between them |
| Content beyond the visible area | [`prepareContent(in:)`](https://developer.apple.com/documentation/appkit/nsview/preparecontent(in:)) and [`preparedContentRect`](https://developer.apple.com/documentation/appkit/nsview/preparedcontentrect), grown in small steps when idle in every direction, and in the scroll's direction during one. Backing can be purged under pressure | Two viewports or 1,500 points on each side, twice that ahead of a motion |
| Reaching unprepared content | Slows to what the main thread can do, never blank | Holds, then jumps to the path |
| Views that stay in step | [`addFloatingSubview`](https://developer.apple.com/documentation/appkit/nsscrollview/addfloatingsubview(_:for:)), synchronous with the document on the other axis | `addFloatingSubview`, list section headers and scroll effects, placed by the renderer |
| Observers | Bounds changes and [live scroll notifications](https://developer.apple.com/documentation/appkit/nsscrollview/didlivescrollnotification) on the main thread. Consecutive gestures share one start and end, and the end waits for the bounce | `onScroll` and `onInteractionPhaseChange` |
| Opting out | [`isCompatibleWithResponsiveScrolling`](https://developer.apple.com/documentation/appkit/nsview/iscompatiblewithresponsivescrolling), and implicitly by overriding event handling | None |
| Edges | Elastic, chosen per axis | Same |

Two limits carry over. Drawing stays on the main thread, so an application
slower than the scroll still holds it back. The first event needs the main
thread, so a gesture that starts during a stall waits for it.

Follow AppKit for ownership and preparation on every host. Follow UIKit's
[`UIScrollView`](https://developer.apple.com/documentation/uikit/uiscrollview)
for how touch feels: its overscroll, bounce and deceleration.

## Target architecture

```mermaid
flowchart LR
    Input["Input owner · ordered events"]
    UI["UI · hit test, policy, preparation"]
    Session["Tracking session · presentation owner"]
    Frame["Frame preparation"]
    Input -->|First event| UI
    UI -->|Grant| Session
    Input -->|Rest of the gesture| Session
    UI -->|Prepared content| Session
    Session -->|Offset at the target| Frame
    Session -->|Synchronize| UI
```

| Owner | Decides | Never does |
| --- | --- | --- |
| UI | Which scroll view a gesture belongs to, its limits, snapping, elasticity and content | Move content under a session |
| Input owner | Order, and which session an event belongs to | Interpret distance |
| Tracking session | Offset, velocity, phase and the end of motion | Read a view, call application code, allocate on the GPU |
| Frame preparation | Samples the session once per target | Advance it |

### The scroll engine

One portable value type holds a session's state: phase, anchor offset,
velocity, limits, elasticity, snapping targets and prepared range. It has
two operations, feed an event and evaluate at a time. It reads no clock and
knows no view, so the UI, the renderer and tests run the same code.

- **Tracking** adds each event's distance. Past an elastic edge the content
  follows the finger with growing resistance, measured against the
  viewport's length, and never travels a full viewport.
- **Overscroll** returns by a spring with no overshoot, starting at the
  release velocity. A fling into an edge carries past it and comes back. A
  touch catches the content where it is shown, and dragging on from there
  continues the same resistance without a jump.
- **Glide** starts at the release velocity. A finger's decays exponentially
  and a trackpad's follows a quartic. Its resting offset has a closed form,
  which is what snapping adjusts. A glide that
  meets a limit hands its velocity to the edge's spring.
- **Steps** from a wheel, a page or `setContentOffset(_:animated:)` ease to
  a target. A new step moves the target and keeps the velocity.

**Scrolling feels identical to Apple's.** Touch matches `UIScrollView`, and
trackpads and wheels match `NSScrollView`, on every host. Where Nucleus moves
differently today, Apple's motion replaces it. Apple's reference names the deceleration
rates and publishes no overscroll curve. Record the offset against time from
a real `UIScrollView` for slow and long pulls, releases, flings into an edge
and catches, at several viewport sizes. Fit the engine to the recordings and
keep them as fixtures. Published reverse-engineered constants are a starting
point and never the evidence. Record `NSScrollView` the same way for
trackpads.

[`record.sh`](../../../tools/scroll-reference/record.sh) made the first
recordings on iOS 27.0 in the iPhone 17 simulator: 20 gestures at 60 Hz, with
offsets rounded to a third of a point. For viewport length `h`, travel `x`
past the edge, overscroll `z` and release velocity `v`:

| Motion | Model | Largest error |
| --- | --- | --- |
| Start of a drag | The first sample more than 10 points from where the finger landed. Its movement up to there is dropped | Exact, or one sample late |
| Pull past an edge | `h × (1 − 1 / (0.55 x / h + 1))`. The same at both ends, in both viewports and for short content | 1 point |
| Release speed | The average over the two samples before the newest one | 1.3% on average, 8.5% at most |
| Glide | Velocity falls by the deceleration rate each millisecond, 0.998 or 0.99, and stops at 10 points per second. Below 250 points per second there is none | 0.9 points |
| Return after a pull | `(z + 0.95 v t) e^(−10.1 t)` | 1.04 points |
| Bounce of a fling | `v t e^(−11 t)`, with the glide's velocity at the edge | 1 point |
| Catch | Stops where it is shown. A new drag continues the same resistance from there | 1 point |

`z` and `v` are positive outwards. [`ScrollRecordingTests`](../../../frameworks/animation/Tests/AnimationTests/ScrollRecordingTests.swift)
holds the engine to these recordings, which [`fixtures.py`](../../../tools/scroll-reference/fixtures.py)
writes as Swift. It aligns each motion in time within a frame. The simulator
shows the motion and says nothing about touch latency.

[`record-mac.sh`](../../../tools/scroll-reference/record-mac.sh) plays scripted
trackpad and wheel events to an `NSScrollView` on the Mac's own display. The
first 22 recordings, at 120 Hz, give a different motion from touch:

| Motion | Model | Largest error |
| --- | --- | --- |
| Pull past an edge | The touch formula with 0.075 in place of 0.55, in whole points | 1 point at the top, 2.75 at the bottom |
| Return | `(z + 0.31 v t) e^(−12.5 t)` | 2.3 points after a held pull, 0.8 after a moving one |
| Bounce of a flick | The same, entered at the edge with the glide's velocity there | 1.5 points |
| Glide | Speed `v` reaches zero after `∛v / 16` seconds and `v` times a quarter of that, as the fourth power of the time left. It stops early if the glide's events end | 2 points, with `v` fitted within 5% |
| Wheel | One notch of one line moves 10 points at once, with no animation, and stops at the edge without overscroll | — |

The view computes the glide from the release speed: three different scripted
glides after one release followed the same curve. The events are handed to the
view directly, so its own scrolling thread and a real trackpad's timing stay
unrecorded. A macOS host forwards the system's events. Hosts whose trackpads
report only fingers, as on Linux, use this glide. Accept that feel by hand.

A wheel notch moves `ScrollView.lineScrollDistance`, 40 points by default.
macOS accelerates a wheel before the application sees it, so its 10 points for
a single slow notch would make other hosts' wheels crawl.

**Elasticity** follows Apple's defaults per device. Touch and trackpads
overscroll, and a wheel with detents stops at the edge. Each axis is
automatic, always or never. Automatic bounces vertically when content is
shorter than the viewport only if the view asks for it, as
`alwaysBounceVertical` does. Overscrolled space shows the scroll view's
background. The offset past the edge is observable, which pull to refresh
needs. The indicator shortens against its edge while content is past it.
Android uses this curve too, in place of the platform's stretch. Reduced
motion keeps the drag's resistance and returns without the spring.

### The grant

The UI hit tests the first event and grants a session one scroll view: its
clip layer, axes, limits, snapping, elasticity, prepared range and
followers. A change to any of them updates the grant.
Removing the view or disabling scrolling revokes it, and a revoked session
moves nothing. An application write to `contentOffset` during a session ends
the session at that offset, and the UI tracks the rest of the gesture. A lock
takes the pointer from the window, which ends the session where the content
is. Keyboard focus and modifiers change nothing, as on macOS.

Gesture recognizers settle nested scroll views at the start: the innermost one that can move
along the gesture's axis takes the whole gesture. One that begins at its
limit passes it to its ancestor. A consecutive gesture continues a session
that still moves, unless the pointer moved, pressed or left in between.

### Prepared content

`View` gains `preparedContentRect` and `prepareContent(in:)`. A view that
draws its own content prepares by drawing. Lists and grids prepare by
creating rows, which replaces `overscan` and `overscanRows`. The UI extends
the rectangle by a small step per idle turn, on both sides of the visible
area, and stops at a memory budget or when a view returns the same
rectangle twice. During a session it extends in the direction of motion,
as far as the glide will reach or the budget allows. Input always comes
before preparation. Invalidating part of the prepared area redraws that
part when idle. A changed snapshot resets it to the visible rectangle.

Rendered backing for prepared content counts against [residency](../../graphics/rendering-pipeline-plan.md#phase-9--bound-residency-and-compose-materials)
and is the first to go under pressure.

### Synchronization

The UI reads the session's newest state in its next frame, so
rows, `onScroll` and accessibility see one current value and never a
backlog. The final offset always arrives. The UI is woken only when
something needs it: an observer, content to prepare, or the end.

Hit testing uses the offset on screen. Pointer events carry their time, and
the UI maps them through the offset the session showed then.

### Hosts

| Host | Input during a UI stall | Approach |
| --- | --- | --- |
| Linux | The [connection's own thread](../../architecture/nucleus-runtime-architecture.md#rendering-and-presentation) already receives it | Route a granted gesture from there to the render owner |
| macOS | AppKit delivers events on the main thread, and its own background tracking is private to `NSScrollView` | Glides and bounces run in the renderer. When system momentum begins, our own glide starts and the system's deltas are dropped, which honors the user's inertia setting. A drag still needs the main thread |
| Windows | The window thread, which also runs the UI | Glides run in the renderer. A drag needs the window thread |
| Android | The view's thread | Glides run in the renderer. A drag needs the view's thread |
| Web | The page's thread, which also draws | Nothing survives a stall. Each frame of a glide is a turn of the page |

State what each host cannot do. Never claim a drag survives a stall where
the platform delivers it to the stalled thread.

## Phase 1 — Hand glides to the renderer

Implemented. A scroll view publishes its motion as an animation of the clip's
offset along the engine's own path, limited to prepared content. The
indicator's thumb follows the offset. [`ScrollMotionTests`](../../../frameworks/rendering/Tests/RuntimeGraphTests/ScrollMotionTests.swift)
stalls the UI and checks travel, the hold and an interruption.

## Phase 2 — Prepare content ahead

Add the prepared rectangle, idle growth, growth along the motion, the budget
and invalidation. Move `ListView` and `VirtualGridView` onto it.

Implemented for lists, grids and any document that sets `preparedContentRect`.
Each UI frame prepares at most half a viewport, after its input and motion.
A changed snapshot starts again from the visible rows.
[`ScrollPreparationTests`](../../../frameworks/rendering/Tests/RuntimeGraphTests/ScrollPreparationTests.swift)
covers rest, the 500 ms stall, the bound on rows, memory pressure and a custom
document. Each host calls `UIContext.handleMemoryPressure()` when its system runs short:
from Android's trim callback, macOS's memory pressure source, Windows's
low-memory notification and Linux's pressure stall information, once less than
a tenth of memory is available: Linux also stalls to defragment free memory. No real
shortage has been staged on any of them.

**Removes** `overscan` and `overscanRows`.

**Gate.** A list at rest grows its prepared area to its budget in steps that
never delay an input event, then does no more work. With the UI stopped for
500 ms, a fling at 3,000 points per second keeps moving within that area. A
list of 10,000 rows holds a bounded number of them. Memory pressure returns it to
the visible rows.

## Phase 3 — Write the scroll engine

Implemented. [`ScrollEngine`](../../../frameworks/animation/Sources/NucleusAnimation/ScrollEngine.swift)
holds one axis and [`ScrollPath`](../../../frameworks/animation/Sources/NucleusAnimation/ScrollPath.swift)
its motion as a function of time. `ScrollView` runs one per axis, and the
renderer evaluates the same path between UI frames. Applications choose
`verticalScrollElasticity`, `horizontalScrollElasticity` and
`decelerationRate`, and read `overscroll`. A motion goes on from the last
frame shown, so a release never leaps ahead by the display's latency.

Two differences from Apple's motion remain. Trackpad glides and pulls stay
within two and three points of `NSScrollView`, because its own speed estimate
varies between identical releases and it moves in whole points past an edge.
Animated `setContentOffset` and snapping have no recording: they ease in about
half a second.

**Removes** the timed ease-out glide, `ScrollMotion`,
`ScrollPresentationIntent` and the velocity code in `ScrollView`.

**Gate.** Deterministic tests cover a fling into an edge, a drag past one, a
catch in mid-bounce, a step during a glide, snapping and content that
changes size. Evaluation at any set of times gives the same path. Overscroll,
bounce, deceleration, catches and the end of a glide stay within one point of
the recorded `UIScrollView` and `NSScrollView` offsets at every sample, once
aligned to the recording's frames. The user accepts the feel on
touch, a trackpad and a wheel before it reaches `main`.

## Phase 4 — Let the UI sleep through motion

Implemented without a session. Once a motion begins, its path, begin time and
prepared range fix every later offset, so the UI and the renderer compute the
same one and neither tells the other. Only fingers make the offset
unpredictable, which is why the session arrives with them in Phase 5.

- **Wakes.** `ScrollView` names the time it next needs the UI: each frame for
  an `onScroll` observer, once half of the content prepared ahead is used, and
  the end. `UIContext.requestFrame(at:)` sleeps until the earliest.
- **Holds.** Content that ran out of prepared rows goes on from where it held,
  at the speed it had. Its path starts later by the time it stood still.
- **Between frames.** An event first brings moving content to where it was
  shown at the event's time, so it hits the row that was on screen. Reading
  `contentOffset` and an accessibility query do the same for the present.
- **Hosts.** Every renderer already samples layer animations at its own
  targets. The hosts ran a UI frame for each as well, to notice the end. They
  now ask the store when the next animation ends and come back then.
  This covers every layer animation, not only scrolling. A frame's own commit
  no longer asks for another, which had kept idle windows drawing, and on Linux
  the renderer tells a UI without work nothing about frames it drew alone.

On the web the page's one thread also draws, so it runs a turn for each frame.
Windows runs the UI for each frame while an assistive client listens, because
those clients read a tree of their own.

**Removes** the UI's per-frame scroll callback for views nobody observes, and
each host's UI frame per animation tick.

**Gate.** [`ScrollMotionTests`](../../../frameworks/rendering/Tests/RuntimeGraphTests/ScrollMotionTests.swift)
runs the UI only when asked and covers a glide over prepared rows with no UI
frame, an observed one called once per frame and with the final offset, a
click during a stall, a hold, a write to `contentOffset`, a resize and removal.
[`ListScrollingTests`](../../../integration-tests/session/Tests/SessionIntegrationTests/ListScrollingTests.swift)
flings a list in a real session. Its application's main thread woke 20 times
in a glide of one second at 60 Hz, to prepare rows, and may wake at most once
in two frames.
A lost renderer draws the same path again from the scene it adopts.

## Phase 5 — Track gestures off the UI

A [`ScrollSession`](../../../frameworks/ui/Sources/NucleusUI/ScrollSession.swift)
holds the scroll engines of both axes behind one lock. Input feeds it on one
thread, the renderer samples it on another, and the UI takes in its state.
The class is internal to NucleusUI, whose scroll view creates and controls it.
Input sees only `ScrollInput` and the renderer only `ScrollOffsetSource`, two
protocols beside the engine in NucleusAnimation, which has no lock and imports
nothing.

- **Hand-over.** `ScrollView` offers a trackpad gesture once it scrolls, and a
  finger's once the pan recognizer has won and nothing else follows it. The
  scene hands it over after dispatching the input received so far. A second
  finger returns the gesture to the UI, which goes on from where the session
  left it. A pan recognizer with an `action` keeps its gesture.
- **Order.** [`ScrollGestureRoute`](../../../platforms/linux/window-client/Sources/NucleusWindowClientWayland/ScrollGestureRoute.swift)
  sees every pointer, touch and hold message on the connection's thread. It
  numbers those it lets through to the UI. A grant takes over right after the
  last one the UI handled, so messages in between go to the session alone.
  The events of one `wl_pointer.frame` stay together.
- **Release.** The session starts the glide or bounce itself, unless the
  application picks the resting offset or motion is reduced. The content then
  waits for the UI. The UI still hears that the gesture ended.
- **Presentation.** A scroll track names the session instead of a path. All
  layers of one frame see one offset. An older scene keeps the document
  position it was published with.
- **Wakes.** The session wakes the UI once content prepared ahead is half
  used, for an observer of the offset, and when a gesture ends or resumes.
- **Opting out.** `ScrollView.isCompatibleWithResponsiveScrolling`, a class
  property with AppKit's name and meaning.
- **macOS.** The system's momentum starts and ends a glide of our own.

Drags stay on the UI's thread on macOS, Windows, Android and the web, because
that thread receives their input. This follows from the platforms' documented
input paths. A separate input thread on Windows or a native receiver on
Android was not tried on a device. Reopen it if a stalled drag matters there.

**Removes** the UI's handling of gesture events a session owns, and the
following of the system's momentum deltas on macOS.

**Gate.** [`ListScrollingTests`](../../../integration-tests/session/Tests/SessionIntegrationTests/ListScrollingTests.swift)
stops an application's main thread 500 ms into a trackpad drag in a real
session. The display shows the list follow the fingers down and back up, fly
past the top and rest there before the application runs again.
[`ScrollGestureRouteTests`](../../../platforms/linux/window-client/Tests/WindowClientWaylandTests/ScrollGestureRouteTests.swift)
hands over with the UI any number of messages behind and finds each movement
applied once. [`ScrollMotionTests`](../../../frameworks/rendering/Tests/RuntimeGraphTests/ScrollMotionTests.swift)
covers nested views, a second flick, a second finger and what the application
changes in mid-gesture. The session test also found that a renderer stopped
its clock when an animation's step changed no pixel in a frame the UI had
published. Every host now ticks for as long as its scene animates.

## Phase 6 — Float views and link effects

**Done.** Everything here follows the offset through the rendering plan's
[presentation graph](../../graphics/rendering-pipeline-plan.md#phase-8--animate-and-scroll-without-the-ui),
so the renderer places it in the frame that shows the content, whoever moves it.

- `ScrollView.addFloatingSubview(_:for:)` keeps a view in place on one axis and
  scrolls it with the document on the other, as AppKit does. Each axis has one
  container whose scroll offset follows the clip view's.
- A `CollectionSnapshot` can hold sections. A `ListView` gives each a header,
  which stays at the top until the next pushes it away, as in a plain
  `UITableView`. Headers are made for the prepared part and reused like rows.
  A row dragged across a header joins that section.
- `View.setScrollEffects(_:following:)` maps the offset to opacity, material
  opacity, translation, scale or rotation through up to 16 stops. The view
  takes the pointer where the effects show it.

**Gate.** Met by `ScrollFollowerTests`: headers, a floating view and a fading,
scaling title match the offset at every sampled time through a stall, a
reversal and a bounce past the top.

## Phase 7 — Qualify

Run every host's gates again on its own hardware. Repeat [list scrolling](../../graphics/render-benchmarking.md#list-scrolling)
for held frames and unprepared rows. With the UI blocked for 500 ms, record
the missed deadlines of a spring and a fling on a physical display, which
rendering Phase 8 left unmeasured. Move the rules into the
[UI contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
and the SDK skill, then delete this plan.
