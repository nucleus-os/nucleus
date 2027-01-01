# Scrolling architecture

This document owns scrolling for every view and host: tracking, motion,
prepared content, floating views and observers. The [UI contract](bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
holds what an application sees. The [rendering architecture](../../graphics/rendering-architecture.md)
owns animation in general, frame timing and late input sampling. The scroll
position is the clip view's [bounds origin](bounds-origin-model.md).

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
5. **The display shows whole pixels.** The offset is rounded where the
   renderer samples it, as `UIScrollView`'s is, so whatever follows it moves
   in step. Velocity and `contentOffset` stay exact.
6. **Motion is a function of time.** Position and velocity follow from the
   session's state and a presentation time, so each display evaluates its
   own target and an interruption starts from what is shown.

## What macOS does

AppKit calls this responsive scrolling. Its [10.9 release notes](https://developer.apple.com/library/archive/releasenotes/AppKit/RN-AppKitOlderNotes/index.html)
and [WWDC 2013 session 215](https://nonstrict.eu/wwdcindex/wwdc2013/215/)
(an unofficial transcript) describe it:

| Behavior | AppKit | Bitmeadow |
| --- | --- | --- |
| First event | Hit tested on the main thread | Same |
| Later events of the gesture | Captured privately and handled on a background thread until the gesture and its animation end. A consecutive gesture continues the session without a hit test | The same on Linux. Elsewhere each goes through the UI |
| Reported position | The main thread is asked to synchronize. The visible rectangle can differ from the screen meanwhile | The same. `contentOffset` answers for the present when read |
| Content beyond the visible area | [`prepareContent(in:)`](https://developer.apple.com/documentation/appkit/nsview/preparecontent(in:)) and [`preparedContentRect`](https://developer.apple.com/documentation/appkit/nsview/preparedcontentrect), grown in small steps when idle in every direction, and in the scroll's direction during one. Backing can be purged under pressure | Two viewports or 1,500 points on each side, twice that ahead of a motion |
| Reaching unprepared content | Slows to what the main thread can do, never blank | Holds, then jumps to the path |
| Views that stay in step | [`addFloatingSubview`](https://developer.apple.com/documentation/appkit/nsscrollview/addfloatingsubview(_:for:)), synchronous with the document on the other axis | `addFloatingSubview`, list section headers and scroll effects, placed by the renderer |
| Observers | Bounds changes and [live scroll notifications](https://developer.apple.com/documentation/appkit/nsscrollview/didlivescrollnotification) on the main thread. Consecutive gestures share one start and end, and the end waits for the bounce | `onScroll` and `onInteractionPhaseChange` |
| Opting out | [`isCompatibleWithResponsiveScrolling`](https://developer.apple.com/documentation/appkit/nsview/iscompatiblewithresponsivescrolling), and implicitly by overriding event handling | The same class property, which a subclass that handles scroll events overrides |
| Edges | Elastic, chosen per axis | Same |

Two limits carry over. Drawing stays on the main thread, so an application
slower than the scroll still holds it back. The first event needs the main
thread, so a gesture that starts during a stall waits for it.

Follow AppKit for ownership and preparation on every host. Follow UIKit's
[`UIScrollView`](https://developer.apple.com/documentation/uikit/uiscrollview)
for how touch feels: its overscroll, bounce and deceleration.

## Architecture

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
[`ScrollEngine`](../../../frameworks/animation/Sources/BitmeadowAnimation/ScrollEngine.swift)
holds one axis and [`ScrollPath`](../../../frameworks/animation/Sources/BitmeadowAnimation/ScrollPath.swift)
its motion as a function of time.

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
trackpads and wheels match `NSScrollView`, on every host. Apple's reference names the deceleration
rates and publishes no overscroll curve, so the engine is fitted to recordings
of real views. Published reverse-engineered constants are never the evidence.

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
report only fingers, as on Linux, use this glide.

Trackpad glides and pulls stay within two and three points of `NSScrollView`,
because its own speed estimate varies between identical releases. Animated
`setContentOffset` and snapping have no recording: they ease in about half a
second. A motion goes on from the last frame shown, so a release never leaps
ahead by the display's latency.

A wheel notch moves `ScrollView.lineScrollDistance`, 40 points by default.
macOS accelerates a wheel before the application sees it, so its 10 points for
a single slow notch would make other hosts' wheels crawl.
Continuous pixel deltas without gesture phases are independent steps.
Each step can pass to an ancestor at an edge. Reversing direction moves
the inner view immediately, even after repeated steps beyond the edge.

Touch pans the document. Mouse drags stay with the pressed view, including
scroll indicator thumbs. An application can opt into mouse panning by
setting `panGestureRecognizer.buttonMask` to `.left`.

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

A view declares `preparedContentRect` and creates its content in
`prepareContent(in:)`. Lists and grids prepare by creating rows. Each UI frame
adds at most half a viewport, after its input and motion, until two viewports
or 1,500 points are ready on each side, and twice that ahead of a motion. A
changed snapshot starts again from the visible rows. Memory pressure returns
to them: every host calls `UIContext.handleMemoryPressure()` when its system
runs short.

### Synchronization

A motion's path, begin time and prepared range fix every later offset, so the
UI and the renderer compute the same one and neither tells the other. A
session holds what fingers make unpredictable. The UI reads its newest state,
so rows, `onScroll` and accessibility see one current value and never a
backlog. The final offset always arrives.

- **Wakes.** The UI wakes for an observer of the offset, once half of the
  content prepared ahead is used, and at the end.
- **Holds.** Content that ran out of prepared rows goes on from where it held,
  at the speed it had. Its path starts later by the time it stood still.
- **Between frames.** An event first brings moving content to where it was
  shown at the event's time, so it hits the row that was on screen. Reading
  `contentOffset` and an accessibility query do the same for the present.

### Tracking sessions

A [`ScrollSession`](../../../frameworks/ui/Sources/BitmeadowUI/ScrollSession.swift)
holds the scroll engines of both axes behind one lock. Input feeds it on one
thread, the renderer samples it on another, and the UI takes in its state.
The class is internal to BitmeadowUI. Input sees only `ScrollInput` and the
renderer only `ScrollOffsetSource`, two protocols beside the engine.

- **Hand-over.** `ScrollView` offers a trackpad gesture once it scrolls, and a
  finger's once the pan recognizer has won and nothing else follows it. The
  scene hands it over after dispatching the input received so far. A second
  finger returns the gesture to the UI, which goes on from where the session
  left it. A pan recognizer with an `action` keeps its gesture.
- **Order.** [`ScrollGestureRoute`](../../../platforms/linux/window-client/Sources/BitmeadowWindowClientWayland/ScrollGestureRoute.swift)
  sees every pointer, touch and hold message on the connection's thread. It
  numbers those it lets through to the UI. A grant takes over right after the
  last one the UI handled, so messages in between go to the session alone.
  The events of one `wl_pointer.frame` stay together.
- **Release.** The session starts the glide or bounce itself, unless the
  application picks the resting offset or motion is reduced. The content then
  waits for the UI. The UI still hears that the gesture ended.
- **Movement.** A renderer that finds nothing new while fingers hold the only
  thing that moves keeps its turn. The session wakes it once, at the next
  movement or release, and at once if one came while it looked. On Linux it
  then draws for the refresh it can still reach.
- **Presentation.** All layers of one frame see one offset. An older scene
  keeps the document position it was published with.

### Followers

Whatever follows the offset does so through the [presentation graph](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation),
so the renderer places it in the frame that shows the content.

- `ScrollView.addFloatingSubview(_:for:)` keeps a view in place on one axis and
  scrolls it with the document on the other. Each axis has one container
  whose scroll offset follows the clip view's.
- A `ListView` section's header stays at the top until the next pushes it
  away, as in a plain `UITableView`. Headers are made for the prepared part
  and reused like rows. A row dragged across a header joins that section.
- `View.setScrollEffects(_:following:)` maps the offset to opacity, material
  opacity, translation, scale or rotation through up to 16 stops. The view
  takes the pointer where the effects show it.

### Hosts

| Host | Input during a UI stall | Approach |
| --- | --- | --- |
| Linux | The [connection's own thread](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation) already receives it | A granted gesture goes from there to its session |
| macOS | AppKit delivers events on the main thread, and its own background tracking is private to `NSScrollView` | Glides and bounces run in the renderer. When system momentum begins, our own glide starts and the system's deltas are dropped, which honors the user's inertia setting. A drag still needs the main thread |
| Windows | The window thread, which also runs the UI | Glides run in the renderer. A drag needs the window thread |
| Android | The view's thread | Glides run in the renderer. A drag needs the view's thread |
| Web | The page's thread, which also draws | Nothing survives a stall. Each frame of a glide is a turn of the page |

Never claim a drag survives a stall where the platform delivers it to the
stalled thread. This follows from the platforms' documented input paths. A
separate input thread on Windows or a native receiver on Android was not
tried on a device. Reopen it if a stalled drag matters there. Windows also
runs the UI for each frame while an assistive client listens, because those
clients read a tree of their own.

## Evidence

- [`ScrollRecordingTests`](../../../frameworks/animation/Tests/AnimationTests/ScrollRecordingTests.swift)
  compares the engine with Apple's motion.
- [`ScrollPreparationTests`](../../../frameworks/rendering/Tests/RuntimeGraphTests/ScrollPreparationTests.swift)
  covers preparation at rest, a 500 ms stall, the bound on rows, memory
  pressure and a custom document.
- [`ScrollMotionTests`](../../../frameworks/rendering/Tests/RuntimeGraphTests/ScrollMotionTests.swift)
  runs the UI only when asked and covers glides, holds, interruptions, nested
  views, a second finger and what the application changes in mid-gesture.
  `ScrollFollowerTests` holds headers, a floating view and scroll effects to
  the offset at every sampled time.
- [`ScrollGestureRouteTests`](../../../platforms/linux/window-client/Tests/WindowClientWaylandTests/ScrollGestureRouteTests.swift)
  hands over with the UI any number of messages behind and finds each movement
  applied once.
- [`ListScrollingTests`](../../../integration-tests/session/Tests/SessionIntegrationTests/ListScrollingTests.swift)
  scrolls a list in a real session, also with its application stopped. Its
  [physical runs](../../graphics/render-benchmarking.md#list-scrolling) time the
  frames.

Still open: nobody has judged the feel by hand, on touch, a trackpad or a
wheel. No finger on a real touch screen has scrolled a list. No host has met
a real memory shortage. Only Linux has been timed on a physical display.
