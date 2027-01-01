# Application render qualification

An armed surface with eligible work can present while its UI actor is
busy. A stalled recorder or outstanding GPU use leaves protocol service
and input independent. Verify the [frame handoffs](../architecture/bitmeadow-runtime-architecture.md#application-frame-handoffs)
on the production routes. Use deterministic barriers and event order to
judge correctness. Keep physical pacing and latency evidence in
[render benchmarking](render-benchmarking.md#application-and-shell-traces).

Use [iOS and iPadOS qualification](../platforms/ios/ios-app-host-qualification.md)
for the planned UIKit host. Keep Simulator observations separate from
the physical host matrix.

## Window frame timing

Qualify these samples before exposing the
[per-window report](../frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md#phase-3--report-frame-time).
Run the host fixtures independently of that API.

Follow the [presentation clocks](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks).
Keep the window, surface generation, output, target, scene revision and
submission together through feedback. Compare timestamps only in a
common monotonic domain. Preserve their source and uncertainty. Split
samples when the output, mode or refresh policy changes. Keep unmatched,
untimed, discarded and pending records distinguishable from presented frames.

- **Frame time** runs from the host display callback that starts the
  work to completion of the renderer's submission call. Retain that
  start across thread handoffs. Use `RenderFrameTimings` for the
  renderer's share. Record GPU completion and presentation separately.
  A stall before the callback can cost a refresh without adding to
  this duration.
- **Missed refreshes** count fixed-rate slots in which the visible
  window had an eligible update due and showed none. Count each slot
  once even when several updates coalesce. Require a known grid and
  evidence of what presented across the gap. Exclude idle, hidden and
  suspended spans. Report unknown coverage when evidence is missing.
  At variable refresh report error against explicit targets where
  available. The fastest interval supplies no periodic slot count.
- **Input latency** runs from the event timestamp to the first
  presentation containing its effect. Carry the association through
  coalescing, replacement and reuse of a revision. A later unrelated
  publication cannot settle it. Distinguish events with no visual
  effect from effects whose presentation remains unknown. Use the
  drawable's presented time on macOS and `wp_presentation` on Wayland.
  Separate measured from estimated feedback. Receipt alone provides
  only input-to-completion evidence.

**Gate.** Replay identical event histories through both host adapters.
Check a continuous animation, two missed eligible slots, a delayed
callback, coalesced input, an unrelated frame, a discarded submission,
receipt-only completion, output migration and variable refresh. Verify
sample identities, durations, attribution and coverage with stepped
clocks. Qualify actual frame budgets on each host's physical display.
For a stable fixed-rate span compare p99 frame time with that display's
period. Declare a target budget for variable refresh or leave the
comparison unmeasured. Report sample counts and missing evidence with
each result. An unmeasured budget cannot pass a gate.

### Window timing checks

Measure the application in its normal graphical launch context. A test
runner can pass its scheduling policy to a child even when the window
fills the display. Record the launch method with the result.

- On macOS use [the workspace launch](../frameworks/ui/native-layout-qualification.md#mac-launch-context)
  and verify that the measured app is frontmost.
- On Linux use the session's application launcher. On an
  [existing Wayland display](../collider/ci-architecture.md#session-testing)
  the user manager starts the same kind of graphical application unit.
- On Windows launch [the fixture](../../integration-tests/windows-host/Fixtures/WindowsHostFixtureApp/FrameTiming.swift)
  with `--frame-timing` once per sample. For cold and warm pipeline
  caches use two successive launches in the same initially empty test
  profile. Label each report with the cache state and retain its PID.
  Leave the user's cache intact. Only a physical Windows run qualifies
  display timing.

Run [WindowFrameTimingTests](../../integration-tests/rendering/Tests/WindowFrameTimingTests/WindowFrameTimingTests.swift)
and the [shared histories](../../frameworks/rendering/Tests/FramePlanningTests/WindowFrameHistoryTests.swift)
on Linux and macOS. The same stepped callbacks go through the Wayland
grid and feedback conversion or the Metal display link and drawable
conversion. A late callback costs two known slots with unchanged
submission cost. A synthetic clock supplies an exact time in a separate
replay. Without it only the Wayland sequence establishes those misses.
Neither a completion alone nor an unrelated frame of the same revision
settles the two effects on a replacement. Moving between displays or
changing refresh policy breaks coverage. Only a host-supplied target
supports variable-rate error.

Both hosts passed the [physical frame budgets](render-benchmarking.md#window-timing-after-driver-replacement).
Preserve the separate counts of timed, retired, shown, receipt-only, untimed and
discarded frames and unknown gaps in the downstream report. The
[fixture](../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
admits a response only when its handler changed the marker and the
publication carries the event. Keep that marker on replacement while
the effect persists. This qualifies a controlled response. It supplies
no general inference about arbitrary application input.

On a [completion-only display](../desktop/compositor/compositor-hardware-qualification.md#stock-and-enhanced-nvidia-6208502)
the client reports `receipt_ns` from the event to the first completion
carrying its marker. Leave visibility and slot coverage unknown even
if a later presentation has a date. A controlled fixed-mode seat can
compare callback-to-submit duration to the independently configured
period. Keep the client's own budget unknown when feedback supplies
no period. Check the resulting pixels separately.

## Shared renderer matrix

Use the same workloads across integrations. On the desktop move, resize
and close a rounded window over wallpaper and a translucent panel.
Include an independent Wayland client. In an application scroll behind
glass while moving and fading a sidebar and changing text. Vary scene
size independently of the change. Check the common rules during shared
changes, then repeat them together for host qualification.

The [rendering architecture](rendering-architecture.md) has one implementation
per operation and selected backend. Keep independent pixel and event
oracles in tests. The following matrix records the December 29, 2026
qualification boundary. Use the [host records](#host-checks-on-december-29-2026)
for artifact and run identities. A host check covers the named integration.
It establishes neither SDK delivery nor a general latency guarantee.

| Integration and owner | Correctness, lifetime and recovery evidence | Outside this result |
| --- | --- | --- |
| Linux application and shell · WindowClientRender | [Wayland](#shared-rendering-and-linux) configure, acquire, commit, presentation and release through holds, replacement and disconnect. Physical card and click checks in the desktop, card under Niri | Migration between physical outputs, input to light |
| Linux desktop · CompositorRendererLinux | [Display matrix](../desktop/compositor/compositor-hardware-qualification.md#qualified-display-paths) for direct, covered and composed frames. Virtual topology changes and injected loss, physical VT and compositor replacement | Other display pairs and modes, physical device loss and the listed recovery gaps |
| macOS · MacHost and Metal presenter | [Drawable and display-link checks](#platform-adapters) for retained animation, unavailable drawables, layer replacement, external texture ordering and retirement. [Live window timing](render-benchmarking.md#window-timing-after-driver-replacement) | Display migration, live resize and fixed cadence on a variable display |
| Windows · Win32 host and Vulkan presenter | [Proton](#platform-adapters) surface, DPI, retained frames, swapchain retirement, resize and close under holds | Native Windows, modal resize, live DPI changes, missing capabilities and driver loss on hardware |
| Android · AndroidFrameLoop and Vulkan presenter | [Guest and scheduler](#platform-adapters) tests for a window lease, injected submission rejection, recreation, background, resume and retirement | Physical device cadence, mobile memory pressure and real device loss |
| Browser · Swift host and CompositionWebGPU | [WebGPU](native-render-qualification.md#webgpu-composition-in-the-browser) fresh canvas, repair, resize, no work when unchanged and redraw on a replacement device. [Web checks](../platforms/web/web-platform-qualification.md#shared-rendering-changes) keep completion separate from presentation | Display time without feedback, suspended-page scheduling under pressure and recovery from a real GPU reset |

1. Compare a repaired image with a full draw. Rotate reused images,
   replace a destination and lose its contents. Fresh targets need
   complete initialization. Include text, scrolling, translucent
   materials, transformed content, external GPU views and a capture.
2. Hold every producer and consumer in turn. Check acquire ordering,
   device generations, bounded queues, release after the last reader
   and one outcome per request across cancellation and loss.
3. Stall the UI, replace a surface during execution, then recover with
   the latest eligible scene. No obsolete callback may affect it.
4. Verify [pipeline warm-up](../architecture/bitmeadow-runtime-architecture.md#gpu-pipelines)
   and compare first interaction with steady motion on the display.
   Record path, build, evidence and outstanding device cases separately.
   Keep direct presentation of a GPU view outside this matrix until
   [its own contract](gpu-view-plan.md) supports it.

## Fixture and observations

Use two independently configured surfaces. Give each a distinguishable
scene revision, buffer use and platform target. Start with a confirmed
presentation. Record the following at admission, delivery and retirement.

- Record the owner, thread, reactor turn, surface generation, input
  sequence, target, revision, submission and use identity. Assert ownership
  at creation, callback entry, use and final disposal.
- Record each channel's declared limits and high-water marks for items,
  logical and unique retained bytes, descriptors and reserved replies.
  Include running work and undelivered results. Fill each limit and
  attempt one more admission. Check the declared rejection, deferral or
  coalescing decision and continued control service.
- Compare each accepted obligation with its terminal outcome by identity.
  Separate presentation or discard, buffer release, GPU completion and
  producer notification. Equal aggregate counts can hide a duplicate
  and a missing result.

Inject work after the reactor has armed its wait and again while it
drains. The next eligible turn is the first turn whose readiness snapshot
includes that source with service credit available. Record why any turn
was ineligible. Require progress on that turn even without another wake.
Use a timeout only to abort a stuck fixture.

## Text replay

Run the UI text bridge tests on Linux and macOS. Compare exact pixels for
an override and an independently colored layout. Hold the borrow, drop the
last layout handle and reject a fresh lookup. Complete the held borrow.
With independent recording, query geometry on the UI actor while replaying
the same picture on the recorder. Compare geometry and pixels with an
unstalled control. Verify another registration can finish during replay.

## Linux connection and transactions

Run the standalone host and shell against a scripted peer. Keep a live
server independent of the deliberately held client actor. Also run
loopback tests with the server on its own main actor.

1. During discovery, arrange for the peer to need the same UI actor
   before answering. Verify dependent binds precede readiness. Cancel
   during a UI wait and disconnect before the first sync. Reject both
   startups. Cancellation alone leaves the connection usable.
2. Exercise buffered events, read cancellation, write backpressure and
   disconnect. Count registrations per display. For libwayland account for
   every prepared read with one completion or cancellation. Verify that a
   writable wake drains pending output and then removes writable interest.
3. Reenter from a callback, destroy its receiver and queue another event.
   Drop a receiver before descriptor and child-proxy delivery. Require
   no stale callback, leaked right, double destruction or nested commit.
4. Hold a configure decision for the first surface. Send a replacement
   configure and allow the second surface to commit. Inspect the peer's
   requests for applicable acknowledgement, role and surface state,
   synchronization, frame and feedback requests, attachment, damage and
   commit. Reject the obsolete decision without partial state. Check the
   synchronized child changes take effect with their parent.
5. Return feedback and release in both orders. Discard a presentation,
   replace the surface and deliver a late result for its previous use.
   Verify that only the old obligation settles.

## Independent stalls and recovery

Hold one barrier at a time. Confirm entry before injecting input and
issuing a display sync request on Linux. Observe service before releasing
the barrier. Inspect the wait dependencies for synchronous actor calls,
joins, GPU drains or locks held across delivery.

| Barrier | Required observation while held |
| --- | --- |
| UI actor before frame delivery | The connection services sync and admits input. An eligible retained scene advances to a new presentation without a new UI publication. UI callbacks remain pending. |
| Recording after revision selection | Input reaches the free UI actor and sync completes on the next eligible service turns. Publish successive revisions past the unclaimed capacity. |
| GPU retirement after submission | Keep the submitted use live. Exhaust free buffers without reuse or unbounded allocation. Input, sync and cancellation remain serviceable. |

Release each barrier. Verify the newest eligible revision appears with
accumulated damage. Match each admitted UI frame to one original target
and verify [frame order](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks),
including input transitions around the frame boundary. Account for every
superseded revision and retired use. Repeat with close during delivery,
pause and resume, device loss and shutdown under capacity pressure.
Bring the host up again and confirm old callbacks cannot reach it.
After teardown require zero outstanding reservations and compare live
resources with the initial baseline.

## Platform adapters

| Host | Automated route | Separate evidence |
|---|---|---|
| Linux | Virtual DRM, both Wayland roles, input and sync during independent holds | Physical pacing |
| macOS | Offscreen Metal layer, retained animation, generation and marker accounting | Live window movement and resize |
| Windows | Headless Proton, retained scene and HWND lifetime during revocation | Native DPI, modal resize and pacing |
| Android | Scheduler, render commands and signed emulator scene | Pixel 7 Pro at 120 Hz with separate synchronization validation |

Windows retained checks and the Android reference scene attach a
[swapchain audit](../../backends/vulkan/Sources/RendererVulkan/SwapchainPresenter.swift)
to each presenter. Track each acquisition separately until image release
or transfer to presentation. Track its submission fence by frame slot
and its presentation fence by image in the owning generation. Retire on
observed completion before reuse or during teardown. Reject duplicate
retirements and require all three sets to be empty after releasing slots
and generations. An injected rejection exercises discard after the
submission marker is registered. It does not simulate a lost driver.

Run `collider test windows-host.proton.linux-x86_64` headlessly. In
`--retained-check` hold a UI frame open during an opacity animation.
Require three submissions from one revision at increasing targets on
a different thread. Resume at the newest target. Block the render
owner after frame selection. Require the window thread to resize the
client area before releasing recording. Wait for a new submission, hold
the observer before retirement and handle repeated close requests while
the HWND remains live. Release the observer and
require orderly exit. This checks submission and lifetime under Proton.
Native Windows owns compositor pacing, live DPI transitions and modal
resize qualification.

On macOS follow the window across screens, resize it live, hide and
restore it, and detach during drawable delivery. Check the run-loop
owner, target identity, drawable completion and link invalidation.
Run `nucleus-peer collider test MacHostTests.macos-arm64 apple-gpu.MacPresentationTests.macos-arm64`
from Linux.
The [offscreen layer test](../../platforms/macos/Tests/MacPresentationTests/MacPresentationTests.swift)
changed scale and rate preference, replaced geometry repeatedly, resumed
after a reentrant pause and withheld the next UI response. One retained
animation filled all three drawables, including the requesting tick
when available. Count from publication because the first frame can
submit before the UI receives the next tick. Hold recording after
selection and retirement in the first completion callback independently.
Require main-actor rearming inside each hold. A detached offscreen layer
stopped returning drawables after three presentations, including after
resize. Replace the layer and output, then require a completed frame
for the newer revision. Match every serial exactly once per output and
require zero outstanding frames after shutdown. The
[frame's own commands](native-render-qualification.md#mac-windows-on-metal)
present the drawable.
The [gate tests](../../platforms/macos/Tests/MacHostTests/MacDisplayLinkClockTests.swift)
replaced a pending target across 1,000 offers and delivered failed,
duplicate and out-of-order completions across revocation. Only the first
failure of a row asked for another frame. The viewport
suite checked producer pixels and release ordering through the inbox. Inspect real
window movement and live resize separately on a physical display using
the [Mac transition checks](#mac-window-transitions).

Run the [Android guest lane](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device).
The [scheduler tests](../../platforms/android/gradle/nucleus/src/test/kotlin/dev/nucleus/android/AndroidFrameLoopTest.kt)
withhold UI delivery for 1,000 offers, revoke a pending target and stop
reentrantly. Hold the render worker through 1,000 generation changes.
Check one queued command and one UI delivery for the newest generation.
In the signed app, require two native key events inside each independent
hold. Cape Solis rejects its first
submission after the swapchain registers its completion fence. Require
one failure, device recreation and the [coastal reference frame](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device). This
exercises the recovery path. A driver returning `VK_ERROR_DEVICE_LOST`
still needs separate evidence. Require new posts on resume and a fresh
view in the same process before restarting the process. Verify the
native Swift fixture's UI looper, preferred presentation and
deadline, one callback registration per armed clock, and window retention
across detach and replacement. Deliver an old callback after reattach.
Check [Android lifecycle and input](../platforms/android/android-render-stack-plan.md#phase-3--close-lifecycle-and-input)
on device. Package verification alone cannot establish device behavior.

### Mac application window demand

In the [window suite](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift)
hold six initial layout replies until another window enters recording.
Publish all six while the renderer holds one of four snapshot slots.
Hide the last blocked window. Require the other blocked windows to
receive new turns, the hidden window to wait for restoration and every
window to submit and retire exactly once. Count display callbacks
separately from UI deliveries and completed render checks.

| Offscreen run | UI deliveries | Display callbacks | Render checks | Submissions |
| --- | ---: | ---: | ---: | ---: |
| Studio before, `20261231T080722.743Z-3114506288` | 10 | 25 | 8 | 8 |
| Studio after, `20261231T081219.670Z-733128899` | 10 | 19 | 7 | 7 |
| Air after, `20261231T081221.781Z-1107445007` | 10 | 16 | 7 | 7 |

The extra submission belonged to the window recording when credit ran
out. Retaining its baseline while queued snapshots returned credit
removed that repeat. Pause the link when a reply or expiry leaves no
work. Callback counts vary with delivery order. These controls measure
work only. Physical latency, CPU and GPU time, memory and energy effects
remain unmeasured.

On both Macs, animating one window added no display callbacks to three
stationary peers. A decoded image changed the consumer's pixels within
the same scene revision without another UI delivery. Hide the consumer
during recording and require a visible peer to drain the decode without
submitting. The restored window must show the decoded pixels immediately.
The [renderer test](../../backends/skia/Tests/RendererTests/ImageResourceManagerTests.swift)
used two workers and two consumers for 21 images. Both consumers remained
eligible across bounded drains and neither remained pending after the
last upload (`20261231T081214.955Z-1828947086` on Linux).

Exercise the last available drawable in the [native window suite](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift).
Present twice on a detached layer, take a UI turn without publishing,
then edit again. Require the third image to match a fresh window and
all three frames to retire. In the [gate suite](../../platforms/macos/Tests/MacHostTests/MacDisplayLinkClockTests.swift)
deliver a revoked failure before the replacement's first failure and
a revoked success before its retry fails. Only the replacement's
first failure should request a redraw.

Both suites passed on the Studio (`20261231T075540.579Z-633241858`)
and Air (`20261231T075556.701Z-709661774`). The unanswered turn test
finished in 0.288 seconds on the Air. With only the expiry timer
disabled, the same test was still pending after two minutes. Collider
recorded that control run as interrupted (`20261231T075618.878Z-3662297843`).
The shared presenter also passed three
[refocus cycles](../platforms/ios/ios-app-host-qualification.md#interaction-and-accessibility)
on the iPhone 14 Pro Max (`20261231T075712.592Z-2307190727`).

Use the [two-window test](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift)
in the Mac presentation suite. Share one application and store between
two outputs with distinct contexts, roots and offscreen Metal layers.
Wait for both to draw. Edit the first alone. Wait for the second to
check that revision and require its submitted count to stay at one.
Then edit both and publish through the first. Require the second to
draw the new revision with the expected pixels and retire both serials.

On the Studio at `7c89c27e3`, a probe with Metal API and GPU validation
enabled changed one window and then the other. Each edit submitted
both windows. The first redundant frame matched its predecessor byte
for byte (`20261231T005917.176Z-1335433066`). Permitting a damage
check reduced four post-launch submissions to two across those edits
(`20261231T005936.120Z-1127109389`). The peer still received a display
tick and entered the renderer. These counts establish redundant work,
without measuring its physical cost. Keep wakeup, damage check,
submission and visible presentation counts separate.

After the damage check at `2dbad2e78`, require the idle peer to
settle the edit during adoption, before asking its display link for
a tick. Start an opacity animation in the first window and require
three completed frames there with only the initial submission in the
second. Separately hide the second, edit both through one publication
and restore it. Require the same revision and pixels on both outputs.
The Studio passed these offscreen host and Metal checks
(`20261231T011245.024Z-3056283180`). The Air was offline for this
extension. The Linux frame suites passed
(`20261231T011242.014Z-1325283370`), including the union of consumers
of shared and independent image handles. Concurrent completion routing,
physical tick counts, latency and energy remain unmeasured.

### Mac frame delivery after idle

December 31, 2026 UTC. Starting at `8dd8a5650`, macOS 27.4, AC power,
Studio M2 Ultra at 120 Hz and Air M5 at 60 Hz, both at 2×.
Run these filters on the Mac display lane with the foreground available.

```sh
collider test mac-display.macos-arm64 --interrupt-desktop --filter 'ApplicationSceneTests/(mutationToPresentation|editAfterIdle|scrollAfterIdle|scrollAfterFullscreenExit)'
collider test mac-display.macos-arm64 --interrupt-desktop --filter 'ApplicationSceneTests/(scrollWindowed|scrollAfterFullscreenExit|metalResume)'
collider test mac-display.macos-arm64 --interrupt-desktop --filter 'ApplicationSceneTests/(metalWindowed|scrollWindowed|scrollAfterFullscreenExit|scrollAfterIdle|editAfterIdle)'
```

| Set | Studio | Air |
| --- | --- | --- |
| A | `20261231T083422.955Z-475728390` | `20261231T083424.552Z-2718486094` |
| B | `20261231T083741.108Z-2167318226` | `20261231T083741.397Z-3100107791` |
| C | `20261231T083951.166Z-213353371` | `20261231T083948.847Z-3563498952` |

Each row is one launch of 720 scroll edits after two seconds at rest.
Returned means the original 800 × 600 points after confirmed fullscreen
entry and exit. Times are median / p99 ms for move edits from mutation
to drawable time and from callback to submission. Offset is median µs
relative to the presentation target. Late counts all timed edits over
half a period late and the longest consecutive run. All launches reported
zero gaps in 719 pairs. Untimed retirements leave missed intervals unknown.

| Mac and set | Mode | Edit | Submit | Offset | Late / run | Untimed |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Studio A | Fullscreen | 15.75 / 15.93 | 2.34 / 3.61 | 24 | 0 / 0 | 2 |
| Studio A | Returned | 24.85 / 33.21 | 2.27 / 3.29 | 43 | 48 / 48 | 4 |
| Studio B | Returned | 33.14 / 33.25 | 2.32 / 3.66 | 8373 | 464 / 464 | 5 |
| Studio B | Windowed | 24.84 / 24.91 | 2.32 / 3.27 | 40 | 0 / 0 | 4 |
| Studio C | Fullscreen | 15.75 / 15.89 | 2.20 / 3.65 | 39 | 0 / 0 | 2 |
| Studio C | Returned | 33.15 / 33.23 | 2.18 / 3.00 | 8367 | 530 / 529 | 4 |
| Studio C | Windowed | 33.17 / 33.24 | 2.34 / 3.36 | 8373 | 716 / 716 | 4 |
| Air A | Fullscreen | 32.87 / 32.99 | 1.67 / 2.22 | 68 | 0 / 0 | 2 |
| Air A | Returned | 66.60 / 66.68 | 1.80 / 2.40 | 16734 | 717 / 717 | 3 |
| Air B | Returned | 66.60 / 66.68 | 1.80 / 2.51 | 16734 | 717 / 717 | 3 |
| Air B | Windowed | 66.60 / 66.68 | 1.78 / 2.29 | 16734 | 717 / 717 | 3 |
| Air C | Fullscreen | 32.86 / 32.96 | 1.73 / 2.49 | 67 | 0 / 0 | 2 |
| Air C | Returned | 49.93 / 50.01 | 1.85 / 2.46 | 68 | 0 / 0 | 3 |
| Air C | Windowed | 66.61 / 66.68 | 1.82 / 2.45 | 16734 | 717 / 717 | 3 |

**Where the extra refresh appears.** Studio B returned had median
submit to GPU start of 1.04 ms in both late and on-time groups.
GPU work ended 4.63 and 4.72 ms before the respective deadlines.
Both Air B windows finished about 13.8 ms early. This differs from the
[GPU wait behind a backlog](../frameworks/ui/native-layout-qualification.md#where-a-backlogged-scroll-waits).
In the plain AppKit Metal 4 clear after two seconds, fullscreen B met
88 of 88 timed targets on each Mac. Windowed C missed all 85 timed
targets by 8.34–8.36 ms on the Studio and met all 87 on the Air.
Each clear had 90 submissions. The single clears stayed visible.
The delay can occur without a transition or scene. Its frequency and
cause remain open. Before changing pacing, join swaps and compositor
events in matched windowed traces on each Mac.

**List and isolated controls.** Set A timed all 360 edits in each of
small, large, rows, plain and motion. Late / longest runs in that order
were 0/0, 0/0, 1/1, 0/0 and 3/2 on Studio and 0/0, 0/0, 2/2, 0/0 and
0/0 on Air. Large text edit median / p99 was 15.69 / 15.89 ms on Studio
and 32.87 / 33.03 on Air. Submission took 2.24 / 2.84 and 1.25 / 1.91.
The single edit in A and C submitted once per launch in 3.03–3.26 ms.
All four retired untimed. These are synthetic edits. Retain the
[phase-matched swap comparison](../frameworks/ui/native-layout-qualification.md#event-driven-presentation-after-idle)
for isolated latency. Neither test measures input to photons.

**Idle cost.** After 500 ms settling, sample the single-window process
for 1.5 seconds. Every scroll and single launch measured zero render
thread CPU at rest. Studio recorded 2–4 interrupt wakes, zero package
wakes and 4.8–126.5 µJ. Air recorded 2–5, 0–5 and 11–104 µJ.
These are process counters including housekeeping. Use the
[multiwindow checks](#mac-application-window-demand) for attribution.

#### Windowed clear after repeated pauses

Run `ApplicationSceneTests/metalWindowedDelay` on the same display
lane. In one plain 800 × 600 AppKit window, warm 30 callbacks, pause
the link for two seconds and clear 90 times. Repeat without replacing
the window, layer or queue. Group records by series. The requested
delay precedes encoding. Compare actual callback to submit, target
and drawable time. The first three or more drawables may lack times.

On December 31 the initial sequence requested 0, 1.5, 3 and 0 ms.
Studio (`20261231T084851.784Z-2395371512`,
`20261231T084959.419Z-3745782563`) had one late timed frame across
both sequences. Air (`20261231T084850.250Z-3608981439`,
`20261231T085000.977Z-2551494693`) ran a refresh late for every
timed frame of the fourth burst in each launch. Reorder and repeat
the delays to separate elapsed CPU work from position in the sequence.

Air `20261231T085203.023Z-226124173` gave these medians in ms.
The target stayed 49.92 ms after callback in every burst.

| Burst | Requested delay | Submit | Shown minus target | Late / timed |
| --- | ---: | ---: | ---: | ---: |
| 1 | 0 | 0.59 | 0.10 | 0 / 87 |
| 2 | 0 | 0.59 | 16.76 | 87 / 87 |
| 3 | 3 | 4.34 | 0.05 | 0 / 87 |
| 4 | 1.5 | 2.47 | 16.76 | 87 / 87 |
| 5 | 0 | 0.59 | 16.76 | 87 / 87 |
| 6 | 3 | 4.34 | 16.76 | 87 / 87 |

Equal submission times yielded both outcomes. The offset was already
present on the first timed drawable and persisted through the burst.
No CPU delay or fixed burst number predicts the extra period. Keep
production pacing unchanged.

**Trace boundary.** Repeat the six bursts under Metal System Trace on
Air (`20261231T085521.469Z-2454284022`). The first five bursts were
late throughout their timed portions. The sixth met all 87 timed
targets. Bursts three and six had nearly identical median submit times
(4.65 and 4.66 ms). The fixture and `ca-client-presented-handler`
agreed on the 431 late and 87 on-time frames. The other 22 had no
drawable time. The last five warmup handlers of bursts three and six
also reported no full-period delay.

All 720 `ca-client-present-request` records including warmup used four
surface IDs. None occurred among the three IDs in 835
`display-surface-swap` events. The fullscreen surface join cannot
attribute a swap to a windowed clear here. A nearby display swap alone
cannot tell which window image it contained. Resolving those first
frames requires evidence linking the window to the composited output
or an independent observation of displayed content.

### Metal resource checks

In A, median composition GPU time for small glass / plain was 189 / 121 µs
at 5120 × 2880 on Studio and 741 / 612 µs at 3420 × 2148 on Air
(11 / 2 passes). Scroll in C took 191 / 128 µs on Studio and 769 / 640 µs
on Air for fullscreen / 1600 × 1200 returned. A single four-byte target
write accounts for 59.0, 29.4 and 7.68 MB respectively. Pass sizes vary.
These are logical bytes. Hardware [traffic counters](../frameworks/ui/native-layout-qualification.md#final-surface-traffic)
remain unavailable. Submission and the subsequent wait for display
outweighed composition at both sizes.

Set C measured fresh process launch through the first list callback,
before toggling fullscreen. Studio took 685 ms then 312–320 ms and Air
553 ms then 219–249 ms. This includes workspace launch and scheduling,
with OS caches intact. Painting warm-up compiled 88 pipelines in
51–55 ms and 35–37 ms respectively. The zero additional composer warm-up
count excludes eager pipeline creation. Profile that creation and the
painting cache separately before adding archives.

Run `collider test apple-gpu.RendererMetalTests.macos-arm64 apple-gpu.MacPresentationTests.macos-arm64`.
In `MetalPaintingTests/movingBackReusesTheStationaryStack` the Studio
kept all 524288 scratch bytes through each of three memory warnings
(`20261231T083839.026Z-3233448475`). Releasing both scratch pools left
zero after each warning with identical repaired pixels and a stable
1703936-byte image storage peak on both Macs
(`20261231T083907.263Z-561445529`, `20261231T083909.569Z-3986522465`).
This measures tracked images in a 256-pixel square fixture. Repeat
layer replacement under pressure with outstanding submissions in
`NativeWindowTests`. Keep explicit lifetimes and shared glass. There
is no measured allocation stall here to justify heap aliasing or an
external surface handoff. The separate [resize measurement](../frameworks/ui/native-layout-qualification.md#reusing-metal-memory-during-resize)
concerns backing a changing composition after its previous reader retires.

## Mac window transitions

The [Mac presenter](../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift)
waits for the resized window's own publication. Repeat the checks below
against the [steady-state reference](../frameworks/ui/native-layout-qualification.md#direct-and-composited-presentation).
Settled fullscreen bounds alone cannot establish continuity.

### Capture the transition

Coordinate physical display use. From Linux select the Studio or Air
with `NUCLEUS_PEER_HOST`. Run the Mac host and presentation tests above
first. Use `nucleus-peer collider test mac-display.macos-arm64 --interrupt-desktop`
with a focused filter for each visible case. Record the fixture, revision,
run ID, macOS and Metal builds, display and GPU, logical and backing
sizes, scale, refresh, power policy, desktop load and animation settings.
Keep raw captures under `.nucleus/`.

Run `--filter ApplicationSceneTests/windowTransitions`. The
[fixture](../../integration-tests/mac-host/Fixtures/MacHostFixtureApp/WindowTransition.swift)
starts a continuously cleared AppKit Metal window, then a production
Swift window. Each starts at 800 × 600 points, enters and exits twice,
resizes in steps, reverses, hides and changes size while hidden. Only
the Swift scene draws labels and corner marks. Check all four hit
targets, both lower marks, backing extent, intermediate layout activity
and confirmed fullscreen state. Invoke both failure callbacks in their
surviving states. The original `metalResume` still starts drawing only
after fullscreen entry.

1. Use a dim, nonflashing scene with a continuous background, distinct
   corner marks, text, a hit target and a small changing revision mark.
   Show a stable windowed frame before requesting fullscreen. Compare
   the same geometry and visual markers in a plain AppKit Metal window
   and a Swift Nucleus window. Keep the clear-only idle control separate.
2. Follow the actual animated window across the transition. Measure
   uncovered area **inside** the intended content bounds, excluding
   system chrome, camera housing and the backdrop outside the window.
   Record blank intervals, repeated or reversed revisions, motion of the
   corner marks and time to the first sharp destination frame. A frame
   of the window alone can miss a Spaces animation. Use an attended
   observation and, where available, a recording of the displayed
   transition. State capture cadence and blind spots. Leave an interval
   unverified when the recording misses it.
3. Correlate AppKit will, did and failure notifications, content bounds,
   backing size, visibility, layer changes, generation, link identity,
   scene revision, drawable size, admission and retirement. Use Metal
   System Trace to match requests and swaps before surface reuse. An
   untimed drawable alone proves neither a blank frame nor a discard.
4. Compare the same final geometry with a fresh render at the same scale
   and color configuration. Verify corner coverage, glyph sharpness,
   hit testing and pointer coordinates. Check the last edit survives
   after the stream stops. Count link replacements, rejected offers,
   layer writes, redraws and peak outstanding work per window.

### Physical matrix and acceptance

| Exercise | Required observation |
| --- | --- |
| Never enter fullscreen, enter, settle, exit and repeat | Start from the same window size. Keep content visible through both directions and restore the correct windowed layout. |
| Interrupted or failed transition | Reconcile to actual AppKit state. Check close, hide and activation during transition. Exercise failure deterministically in host tests if unavailable on hardware. |
| Slow and fast edge and corner drags, then reverse | Layout follows the drag, input continues, no exposed strips, final pixels match the latest scene. Check static and animating content. |
| Move across screens, change scale, rate or range | Verify mapping, color, target identity and old-work rejection. Exercise a second independent window. Two separate Macs cannot establish a live cross-screen move. |
| Hide, restore and leave still | No continuous work while hidden or idle. Restore the latest revision without an extra input event. |

Use the Studio at 120 Hz and the Air at 60 Hz. A same-display rate
comparison is optional. Restore the original mode if changed. Repeat entry and exit in
one process and across fresh launches. Compare with Reduce Motion off
and on where available. Preserve the camera-safe content bounds on the
Air. Classify unsupported or unavailable combinations explicitly.

Check the Metal HUD separately for Direct or Composited mode. Time the
ordinary opaque path without overlays, capture or diagnostic waits.
Repeat `ApplicationSceneTests/scrollAfterIdle` and `metalResume` unchanged.
For the windowed and returned-window comparisons, use the same scroll
work and idle interval with the appropriate bounds assertion. Compare
matched modes and sizes. Report median and p99 edit latency, submission
time, missed intervals, target offset and longest late run per launch.
Separate a changed display path from a resize regression. Investigate
repeatable regressions beyond baseline variation before closing the
work. Never turn physical latency into a headless test assertion.

### Transition measurements

**December 31, 2026 UTC.** Start at `020bcf674` with the diagnostic
fixture. On the M5 Air the observer saw a black section and a jump
only in Nucleus. The AppKit control had zero dark samples in 67 entry
captures. Nucleus had 28 in 66 between 64 and 633 ms
(`20261231T001016.594Z-3666346968`). The Studio control capture
interrupted in `20261231T001010.362Z-3828489674`. Its Nucleus window
had one dark entry sample in 60, insufficient to establish the same
sustained loss. A capture spanning a change of aspect ratio can include
padding. Exclude those samples in the repeat.

Keeping the link and scaling contents alone still left 25 dark entry
samples in 63 on the Air (`20261231T001355.720Z-2375845616`).
In `20261231T001449.236Z-2788143017` the renderer started drawing
the old viewport into a fullscreen drawable before the resized scene
arrived. AppKit could then report occlusion for most of the animation.
In `20261231T001609.750Z-764806931` the first new-size draw used the
new publication. Neither entry reproduced the sustained loss.

The [native window tests](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift)
held a UI reply across a same-pixel scale and rate change and reversed
it. One link, no intervening submission and two retired frames. The last
edit matched a fresh render pixel for pixel. Duplicate geometry during
recording admitted the original frame. A real resize refused it.
The host and GPU suites passed on the Studio
(`20261231T002653.906Z-3870777493`) and Air
(`20261231T002657.916Z-153640328`).

Use the M2 Ultra Studio on macOS 27.3 with the Dell S2725QC at
2560 × 1440 points and the Air on 27.4 with 1710 × 1074 points
below the camera. Both used 2× backing, Xcode 27C47, Metal
32023.928, AC, low power mode off and ordinary desktop load.
Use the original animation settings. Select 60 Hz on the Studio only
for the test process and verify 120 Hz afterward.

The final fixture samples nine interior points in its own window at
roughly 40–50 captures per second, with no renderer logging. Count
valid samples across two entries and two exits. Each run also checked
the settled scene after changing size while hidden. The reported time
to aligned layout and visible marks can include the Spaces animation.
It cannot establish the first sharp frame on the panel.

| Display | Run | Dark / valid, AppKit | Dark / valid, Nucleus | Nucleus missing | Layouts during resize |
| --- | --- | ---: | ---: | ---: | ---: |
| Studio 120 Hz | `20261231T002906.431Z-3092682946` | 0 / 231 | 0 / 243 | 4 | 24 |
| Studio 60 Hz | `20261231T002734.461Z-1440845596` | 0 / 231 | 0 / 241 | 4 | 21 |
| Air 60 Hz | `20261231T002747.335Z-61839143` | 0 / 259 | 0 / 253 | 4 | 28 |

The separate HUD runs still showed Direct on the Studio at 120 Hz
(`20261231T002323.984Z-1013925889`) and the Air
(`20261231T002318.690Z-3485067129`). The three runs above timed
720 edits after two seconds idle without HUD or capture. Compare the
previous fullscreen medians of 15.70, 32.16 and 32.80 ms respectively.
For current windowed controls use [the dedicated fixtures](#mac-frame-delivery-after-idle).
Studio `20261231T002411.437Z-2534183640` and
Air `20261231T002406.551Z-2154848246` each launched one of each.

Time the move edit to drawable presentation and callback to submission
in ms, median / p99. Offset is median drawable time minus target in µs.
Late counts offsets beyond half a period, followed by longest run.
All seven launches reported zero gaps in 719 pairs. Missed physical
intervals remain unknown because some drawables returned no timestamp.

| Display and path | Edit | Submit | Offset | Late / run | Untimed |
| --- | ---: | ---: | ---: | ---: | ---: |
| Studio 120 fullscreen | 15.75 / 15.88 | 2.32 / 3.53 | 23 | 1 / 1 | 2 |
| Studio 60 fullscreen | 32.27 / 32.70 | 2.89 / 3.82 | 2 | 0 / 0 | 2 |
| Air fullscreen | 32.84 / 32.95 | 1.63 / 2.11 | 67 | 0 / 0 | 2 |
| Studio 120 windowed | 24.84 / 24.91 | 2.40 / 3.35 | 40 | 1 / 1 | 5 |
| Studio 120 returned | 24.85 / 24.90 | 2.42 / 3.28 | 40 | 0 / 0 | 4 |
| Air windowed | 49.94 / 50.01 | 1.81 / 2.50 | 68 | 0 / 0 | 3 |
| Air returned | 49.94 / 50.01 | 1.75 / 2.26 | 69 | 0 / 0 | 3 |

Each fullscreen clear control met all 88 timed targets out of 90,
with median callback to presentation of 15.80, 32.35 and 32.89 ms.
These launches showed no sustained extra refresh after the round trip.
The [intermittent backlog](../frameworks/ui/native-layout-qualification.md#where-a-backlogged-scroll-waits)
remains a separate observation.

**Limits.** A second screen on one Mac, moving across color ranges,
alternate Reduce Motion settings, physical pointer drags, actual
Spaces failure or interruption remain unmeasured. Stepped resizing exercises changing geometry but
cannot reproduce AppKit's tracking loop. Window captures cannot rule
out a flash or a jump in the system animation or between samples.

### Fullscreen motion remains open

**December 31, 2026 UTC, after `2df1ab49c`.** In the attended Air
repeat (`20261231T004128.447Z-188559332`) the black region improved,
but the window appeared to stretch and then snap to the new layout.
The existing coverage check passed. A stretched 64-point mark can
still cover its 32-point inset. The reported first match at 77 and
87 ms on entry cannot establish when the new pixels became visible.

Use temporary probes in the same fixture. Log content bounds, the
layer's presentation bounds, occlusion, layout and admission. Capture
the fixture window at 512 pixels wide, measure the lower left mark
across a row 16 points from the bottom and convert its width to points.
Reject samples that span a geometry change. Check the other mark
relative to the opaque content edge. The Studio sometimes returned
transparent padding even with shadows and global clipping disabled
(`20261231T005242.086Z-1914120051`, `20261231T005330.857Z-388257586`).
Keep backing and content extent checks separate. A capture of an
occluded window cannot identify the image used by Spaces.

On the Air, a native NSView drawing text and marks, the continuously
cleared Metal 4 window with blitted marks and the Swift scene all went
directly between 800 and 1710 points. AppKit reported occlusion for
roughly half a second. The native marks measured 63–64 points in the
first valid samples. Nucleus reached 63 points by 61 and 68 ms on
entry. On both exits the old image shrank the marks to 29 points
until roughly 600 ms, reaching 64 at 638 and 656 ms
(`20261231T004607.383Z-720854385`). Exclude that run's Metal stamp
widths because the clear and blit were inconsistently ordered.

Keeping the renderer active through occlusion brought those exits
to 92 and 65 ms (`20261231T004701.169Z-600570780`). That run also
ordered the control blit after the queue's fragment work. Switching
on `presentsWithTransaction` for the control still produced just the
endpoint sizes (`20261231T005134.407Z-1793776438`). Neither change
provides intermediate layouts. Keep ordinary occlusion suspension.

Use AppKit's [custom fullscreen animation](https://developer.apple.com/documentation/appkit/nswindowdelegate/window%28_%3Astartcustomanimationtoenterfullscreenwithduration%3A%29)
callbacks with the original window, animating its frame over the
supplied duration. Restore its saved frame on exit. The following
experiments changed only the test build. Each ran two round trips.

| Experiment | Result |
| --- | --- |
| Animate the window alone, Air | About 30 sizes per direction, only three layouts. A mark still grew to 136 points. The next resize often revoked a tick before UI delivery (`20261231T004737.249Z-1574199499`, `20261231T004810.590Z-1419635703`). |
| Preserve pending UI ticks | Only 6–11 layouts per direction (`20261231T004841.072Z-2179649446`). |
| Publish during geometry change, keep display link acquisition | 33 layouts but only 9–10 render attempts per direction (`20261231T004915.262Z-3745923598`). |
| Let AppKit pace publication and acquire directly on the render thread with the link invalidated | Air admitted 121 of 122 configurations. Available intermediate samples measured about 61–70 points. One exit had no valid sample during motion (`20261231T005019.793Z-1703715877`). |
| Same prototype, Studio at 120 Hz | 201 admissions for 206 configurations. 42 layouts per entry and 61 per exit versus two per direction in the normal host. Both passed settled checks (`20261231T005410.134Z-600693657`). |

**Prototype limits.** The transition needs a bounded handoff between
AppKit and the existing display link. Only one may acquire drawables.
Calling `nextDrawable()` with the link still attached terminated the
fixture (`20261231T004951.045Z-2897992273`). The probe used synthetic
60 Hz targets and did not restore normal pacing. Replace those shortcuts
with actual timing, coalesced publication safe from layout reentrancy,
bounded acquisition that cannot stall other windows, and return to the
link on success, cancellation or failure. Keep generation checks and
retirement. Verify visible motion, text, camera bounds, Reduce Motion,
close, rapid reversal, idle and Direct presentation before adoption.
Admission counts do not establish physical frame delivery.

### AppKit-paced fullscreen

**December 31, 2026 UTC, on top of `b515b081d`.** Use the same Studio
at 120 Hz and Air at 60 Hz as in the transition measurements. The
[controller](../../platforms/macos/Sources/MacHost/MacSceneController.swift)
animates the original window for AppKit's duration. On exit it shrinks
to the saved content rectangle before restoring window chrome. Removing
the fullscreen style at the start had immediately shortened the window
by 97 points on the Studio and 79 on the Air
(`20261231T013327.727Z-3554714034`, `20261231T013337.524Z-3436248188`).
Use the ordinary window delegate entry callback. The initial screen
variant left only two layouts on entry (`20261231T013222.109Z-4015616414`).

The [Metal tests](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift)
exercise link replacement and resize during blocked acquisition. A
second window edited and rendered while the first waited. After the
handoff the first showed the newest size with no stale submission.
Host and presentation suites passed on the Studio
(`20261231T014146.625Z-2695482406`) and Air
(`20261231T013805.582Z-710156363`).

Run the foreground filter
`ApplicationSceneTests/(windowTransitions|scrollAfterIdle|metalResume)`.
The fixture requires more than two layouts per custom transition at
ordinary motion settings. Count zero-alpha samples as missing and
report them separately. In a 512-pixel diagnostic capture
(`20261231T013446.975Z-321422291`), eight dark probes had zero alpha
at 801 × 601 points. That run failed the mark check. Use the standard
128-pixel probe for the table. It checks coverage, not mark width.

| Machine and run | Entry layouts | Exit layouts | Dark / valid | Missing (transparent subset) |
| --- | --- | --- | --- | --- |
| Studio `20261231T013800.225Z-3615157470` | 44, 37 | 62, 61 | 0 / 158 | 69 (0) |
| Air `20261231T013823.158Z-2540476676` | 31, 30 | 32, 32 | 0 / 186 | 102 (2) |

Both returned to 800 × 600 with matching hit targets, backing and
drawable extents. The Air entered at 1710 × 1074 below the camera.
Both retired all 720 scroll edits. Among timed moves the median / p99
edit and callback-to-submit times in ms were 15.73 / 15.87 and
2.26 / 3.55 on the Studio, 32.87 / 33.01 and 1.66 / 2.19 on the Air.
Median target offsets were 4 and 67 µs. No timed frame was more than
half a period late. Three and two submissions respectively lacked
timestamps. Separate fixture-only HUD captures showed Direct during
fullscreen scrolling (`20261231T014059.579Z-2388984120`,
`20261231T014045.628Z-1530775430`).

**Motion evidence.** In Studio Metal System Trace
`20261231T013925.608Z-985602240`, the two entry bursts had 33 and
40 present requests and the exits had 58 and 56. Only five requests
matched a display swap of the same surface within 100 ms before reuse.
Spaces may composite the window into another surface. These counts
cannot identify which layouts were visible. In an attended Air repeat
at `212b6455e` (`20261231T014606.626Z-2196162903`) the observer
confirmed smooth motion. Entry had 31 and 30 layouts and exit had
32 each. The fullscreen content ended at 1710 × 1074 below the camera,
leaving both upper corners unused.

### Fullscreen with a large layout

Run `ApplicationSceneTests/aTableChanges` alongside `windowTransitions`.
Check the expansion **before** the 250 measured edits. Count distinct
submitted widths strictly between the 800-point window and the final
display width. Layout counts alone can hide a frozen image. Hold
acquisition and recording separately in the Metal tests. Require the
published size to finish, the newest size to follow and a change of scale
to invalidate old work.

On December 31 the 1,920-label table took roughly 28–30 ms per UI turn
on the 120 Hz Studio and 17–18 ms on the 60 Hz Air. The
[UI breakdown](../frameworks/ui/native-layout-qualification.md#resizing-the-label-table)
includes text creation, drawing and publication. Before the handoff
change, the next resize revoked every intermediate frame. Temporary
traces around UI delivery, drawable acquisition and admission showed
the following on entry.

| Mac | Original UI turns / intermediate submissions | With overlapping layout and recording |
| --- | --- | --- |
| Studio | 16 / 0 (`20261231T233504.873Z-990974435`) | 16 / 14 (`20261231T233826.540Z-1245757368`) |
| Air | 23 / 0 (`20261231T233506.505Z-3298731607`) | 25 / 23 (`20261231T233828.041Z-2757248148`) |

For the 14 and 23 intermediate submissions, median time from render
entry to Metal admission was 14.83 ms on Studio and 8.63 ms on Air.
This interval starts after drawable acquisition and ends before the
presenting commands commit. It overlaps the next UI turn. Measure GPU
execution separately.

Only one intermediate Air drawable reported a presentation time. Separate
runs sampled a temporary 64-point mark at the left edge of the table
through a 640-pixel-wide window capture. Seven intermediate Air
samples measured 63–68 points (`20261231T233956.799Z-4090238100`).
On the Studio the first measured 81 points at a width of 1,323, then
four measured 63–66 points (`20261231T233956.794Z-1712128064`).
The window image advanced on both. The capture missed intervals of up
to 100 ms and cannot establish smoothness of the Spaces animation.

With the probes removed, the Studio (`20261231T234204.501Z-2801785662`)
and Air (`20261231T234139.402Z-3991781902`) each showed all 250 settled
edits with no full plan rebuilds. Ordinary entry and exit, interrupted
transitions, immersive mode and scrolling after exit passed on both.

### Programmatic resize with a dense table

Run `ApplicationSceneTests/denseResize` in the physical Mac display lane.
Grow the 1,920-label table from 800 × 600 to 960 × 720 and restore it.
The corners change hue only at intermediate widths. Require a captured
intermediate color and the original color at both settled sizes, plus
coverage, corner hit tests and matching drawable dimensions. An image
captured across a size change can prove the intermediate color only.
It cannot verify settled alignment. Capture counts depend on how often
ScreenCaptureKit returns usable images and do not measure refresh rate.
See the [repeated runs](../frameworks/ui/native-layout-qualification.md#resize-delivery-follow-up).
Run the [resize cost fixture](../frameworks/ui/native-layout-qualification.md#reusing-metal-memory-during-resize)
separately for per-stage timing, process counters and footprint.

### Interruptions and live resize

December 31 UTC, macOS 27.4 (26D5036l), Xcode 27C47, AC power,
automatic clocks and Low Power Mode off under ordinary desktop load.
The M2 Ultra drove the Dell at 2560 × 1440 points, 120 Hz. The M5 Air
used the internal display at 60 Hz with 1710 × 1074 points below the
camera. Both used 2× backing. Keep the original motion settings.

Run `ApplicationSceneTests/(interruptedTransitions|windowTransitions|immersivePresentation|scrollAfterIdle|metalResume)`.
Request windowed during Spaces entry. Reverse immersive motion twice,
hide during another entry and reopen the same process. Close a separate
window during Spaces entry. Check confirmed modes, system chrome and
restored layout. Keep the ordinary hide, Escape and second key window
checks separate.

| Mac and run | Entry layouts | Exit layouts | Dark / valid samples | Missing |
| --- | --- | --- | --- | --- |
| Studio `20261231T082638.551Z-1056932476` | 58, 58 | 61, 60 | 0 / 168 | 83 |
| Air `20261231T082606.255Z-3814931234` | 29, 29 | 32, 32 | 0 / 175 | 95 |

Both restored the 800 × 600 content and passed close during entry after
16 and 11 layouts respectively. An observer confirmed smooth ordinary
entry and exit on the Studio (`20261231T081522.301Z-2157563222`).
The subsequent hide-during-entry check passed on Studio
(`20261231T083110.053Z-2922568867`) and Air
(`20261231T083112.045Z-2928851732`). Launch Services reopened the
same process, with the original window active and key, system options
restored and a 1600 × 1200 drawable. An app calling activate on itself
after hiding had remained inactive on both machines.

The two scrolling runs completed 720 edits each. Two submissions per
run lacked drawable times. No timed submission exceeded its target by
half a period. Move latency median / p99 was 15.76 / 15.88 ms on the
Studio and 32.86 / 32.94 ms on the Air. Separate fixture-only Metal HUD
samples showed Direct on both (`20261231T082834.844Z-3844094354`,
`20261231T082835.409Z-970520538`).

Run `ApplicationSceneTests/liveResize` with an observer. Drag the right
edge out and back under Static. Under Animated, drag the lower corner,
pause without releasing, then reverse and release. Each title lasts
eight seconds. Require tracking layouts in both directions, callbacks
during the hold and matched backing, hit targets and corner marks
after release. An unattended pass checks only settled geometry.

On the Studio the original display-paced path stretched visibly during
a drag (`20261231T082112.111Z-1290737543`, 16 layouts). The sample also
crossed a resize, so the fixture now waits for stable bounds. AppKit
geometry pacing produced 127 static and 111 animated tracking layouts
(`20261231T082304.346Z-1727867319`). Returning pacing to Metal during a
stationary hold gave 121 static and 555 animated layouts, with 370
consecutive frame callbacks at unchanged bounds while tracking
(`20261231T082554.608Z-2859634723`). The observer confirmed smooth
motion, pause, reversal and release. Both settled images matched their
backing and markers. These are callback counts, not visible frame counts.
No live cross-display move, altered Reduce Motion setting or same-panel
rate comparison was measured in this pass.

### Coverage beside the camera

**December 31, 2026 UTC.** Temporary probes on `25f6df20b`, same Macs
and display modes as above. Use `ApplicationSceneTests/windowTransitions`
on the foreground display lane. After entry compare the screen, window,
content view and drawable at rest. The Air reported 1710 × 1112 points
and a 37.5-point top inset. Its two auxiliary rectangles measured
751 × 37.5 each, starting at x = 0 and 959. The 208-point gap is the
region excluded by those rectangles. The Studio reported neither inset
nor auxiliary rectangles.

**Native fullscreen.** Targeting the entire screen still settled at
1710 × 1074 on the Air (`20261231T014918.016Z-3709456057`). Setting
the frame again on entry briefly returned 1112 points. Overriding the
frame constraint (`20261231T015010.169Z-3949932687`), requesting the
full content size and deferring the resize one main-actor turn
(`20261231T015101.625Z-2444277054`) all settled at 1074. A delayed
full-size content view also broke windowed restoration
(`20261231T015153.407Z-3856980667`). Hiding both bars through the
fullscreen delegate still gave a 3420 × 2148 Direct drawable
(`20261231T015637.037Z-2310209085`).

**Current Space.** Keep the original layer and let the window become
key and main while borderless. Save the style, frame and application
presentation options. Apply the screen frame directly and restore
the saved state on exit. Repeat twice. At 32 points from either side
and halfway down the top inset, check the window capture, the converted
view point, the scene's corner hit target and the front window number.
At the center check the background and membership in neither upper
rectangle. AppKit still hit the view there. Layout must explicitly
exclude this region. No physical clicks were sent.

Both marks appeared in the Air window capture. With automatic menu
and Dock reveal, a level-25 window occupied the top 38 points ahead of
the fixture even while the menu reported hidden. With both bars hidden
the fixture was frontmost at both marks. The HUD sampled Direct with
the bars hidden, an opaque black window background and shadow disabled
on the Air at 3420 × 2224 (`20261231T015922.124Z-3147418431`) and
Studio at 5120 × 2880 (`20261231T015923.738Z-4292735172`). The Air
also sampled Direct changing only the shadow on the borderless window
(`20261231T020014.057Z-2227851939`), versus Composited with the
original shadow (`20261231T015606.622Z-2331880757`).

Run `ApplicationSceneTests/scrollAfterIdle` separately from the HUD.
One launch per row, 720 submissions and retirements each. Times are
median / p99 move edit to drawable presentation in ms. Exclude untimed
frames. Borderless runs hid both bars. The shadowless timing runs also
set the opaque background.

| Display | Window | Move time | Run |
| --- | --- | ---: | --- |
| Air 60 Hz | Native | 32.87 / 32.95 | `20261231T020104.870Z-2933112249` |
| Air 60 Hz | Borderless | 49.91 / 49.98 | `20261231T015731.541Z-125507839` |
| Air 60 Hz | Borderless, shadowless | 32.86 / 32.98 | `20261231T015831.762Z-1717134306` |
| Studio 120 Hz | Native | 15.76 / 15.88 | `20261231T020106.817Z-1840275399` |
| Studio 120 Hz | Borderless, shadowless | 15.73 / 15.85 | `20261231T015833.642Z-1176331524` |

The Studio scroll passed but the separate 128-pixel corner check in
the same invocation failed. Both lower marks were present at point
resolution. A 640-pixel probe excluding shadows passed on both Macs.
No claim about animation or physical menu interaction follows from
these tests. Keep custom coverage
separate from the normal fullscreen path.

**Opt-in immersive mode.** The SDK fixture uses the same window,
layer and geometry handoff as ordinary fullscreen. For a separate HUD
sample, temporarily request `.immersive` in the scrolling fixture at
step 30. The Air sampled Direct at 3420 × 2224
(`20261231T021346.276Z-3274764241`) and the Studio at 5120 × 2880
(`20261231T021348.026Z-315448470`). These samples establish the
settled presentation path only.

Run `ApplicationSceneTests/immersivePresentation` alongside
`ApplicationSceneTests/windowTransitions`. The first closes an active
scene, then tests cancellation, an explicit exit, Escape, a second
key window and hiding the application in another launch. Sample the
upper marks at 640 pixels across, excluding the shadow. Keep shadows
out of ordinary window samples too. Including them put the probes in
the shadow on both the AppKit control and the application.
Both tests passed on the Air (`20261231T021830.086Z-2476108932`)
and Studio (`20261231T021855.567Z-1106031520`). The Air performed
16 layouts per immersive entry and the Studio 31.
Both restored the 1600 × 1200 drawable. The Air's two upper marks
were frontmost and hittable, and the gap rejected scene hits.

An observer saw a brief enlarged, lower-resolution image on exit
during a run with several different exits. In temporary captures on
the Air the default animation expanded the view from 800 to 1103
points by 45 ms (`20261231T021442.499Z-2512408979`). With ease-in
and ease-out it reached 865 points at 45 ms. An explicit cancellation
now reverses the animation from its current size
(`20261231T021548.595Z-1028569464`). A direct frame reset alone
allowed the original animator to finish after restoration. Captures
of the window alone cannot establish what was visible during a
system transition. The reported flash still needs attended verification.
Isolate ordinary exit, reversal, key change and hiding. Check real pointer
delivery beside the camera, system controls after exit, switching apps
and moving between displays with different scales.

## Evidence

### Host checks on December 29 2026

The non-Linux host checks began at platform revision `18e338902`.
The later Metal run used the same host and rendering sources. The
subsequent Linux changes covered display admission, shell delivery,
window image residency and Vulkan DMA-BUF import. See the
[display record](../desktop/compositor/compositor-hardware-qualification.md#qualified-display-paths)
for the production Linux pair and the separation of virtual and physical checks.

| Integration | Checked path | Evidence |
| --- | --- | --- |
| macOS | Offscreen Metal drawable replacement, retained animation and retirement | `20261229T041704.512Z-4105419359` ran `MacPresentationTests` and reused passing `MacHostTests`. `20261229T051240.949Z-1793240986` ran the Metal GPU, composition, renderer and viewport suites |
| Browser | WebGPU composition and GPU view | `20261229T041739.232Z-4079749913` ran both browser lanes and reused passing `wasm-frame` and `wasm-app` records |
| Windows | Proton host, presentation at both DPI settings, retained work through resize and close, GPU view | Same Linux run, including `--retained-check` |
| Android | Disposable guest on RTX 4090, Cape Solis and Color Switch through surface, view and process replacement | Same Linux run, APK SHA-256 `59a99abde1b487ab860d55abbcdb579b3bac9ccab3a2cb25fb52d9741e67e397` |

These runs establish correctness on the exercised paths. Keep native
Windows, physical Android, Mac display migration and actual device loss
separate from the automated checks. See the [physical window trials](render-benchmarking.md#window-timing-after-driver-replacement)
for the Linux and Mac displays.

### Shared rendering and Linux

During shell startup, an upload completed by another draw cannot make
an earlier placeholder count as a wallpaper. Carry the set of resident
watched images with each submitted revision until its own commit
finishes. A callback for a busy surface must still wake the owner if
a sibling consumed the shared request. Exercise both orders in
[revision tests](../../platforms/linux/window-client/Tests/WindowClientRenderTests/OutputRevisionsTests.swift)
and check the first ready shell image in the wide-gamut session test.
For the hotkey overlay, wait for the first recorded frame containing
its lettering before sending Escape. Require a later frame without it.
Only score a physical response using that first frame's presentation time.

On December 29 UTC, `20261229T050447.151Z-2919057110` passed the client
render suite. On the RTX 4090 with .29, optimized virtual KMS run
`20261229T050453.456Z-4086757588` passed the wide-gamut conversion,
hotkey and [locked device loss](../desktop/desktop-handoff-qualification.md)
checks. Full optimized run `20261229T050526.657Z-2936056346` passed
175 tests in 36 suites across four virtual seats. On the final Linux
sources, `20261229T054639.286Z-1578300452` repeated seven checks across
the four seats, including color, hotkey, lock across device loss,
display removal and process replacement. These runs establish content
and order.

Run `collider test --changed` on each owning host. Review omitted lanes
for runtime, GPU, thread sanitizer and Android coverage. Include client
and loopback suites and the generated binding check for dispatch changes.
Record the revision, host, exercised adapter, barrier, observed ordering,
capacity limits, peaks, outstanding uses and final outcomes. Keep raw
records under `.nucleus/`. Separate passing cases, failures and untested
hardware. Headless and virtual runs establish correctness only.

Linux and macOS UI suites established foreground pixel equality and
borrow lifetime. Linux client and loopback suites passed with dropped
descriptor delivery and registry destruction during dispatch. Socketpair
tests exercised flush recovery, abandoned sync observation and disconnect.
A same-actor peer completed discovery and dependent binds. Cancelling
startup left delivery available. The scripted registry and ping test
holds the UI actor from advertisement through three pong replies before
delivering the binding. The inbox test fills all three limits including
work in delivery. The client suite passed the `wayland-client` thread
sanitizer lane. Loopback passed with libwayland 1.24, 1.25 and 1.26.
A late text-input enter after surface destruction exposed a stale proxy
lookup during virtual display shutdown. The client now resolves object
arguments against live routes. A scripted late enter left the following
sync intact. The virtual DRM suite passed, including clean application
exit, and virtual session checks passed for shell startup and relaunch
with applications connected.

The [scripted peer](../../bindings/wayland/Tests/WaylandClientTests/WaylandClientTests.swift)
held one decision while another surface committed. A pong established
that a replacement configure reached the connection during encoding.
The old batch emitted nothing. The peer checked the next acknowledgement,
geometry, callback, feedback, synchronization points, attachment, damage
and commit, followed by a commit without a repeated acknowledgement.
Filling one surface's eight results left another surface able to commit.
The peer also checked child commit order, parent placement and stacking,
and detachment during submission. The [outcome tests](../../integration-tests/window-client-conformance/Tests/WindowClientInputIntegrationTests/SurfaceOutcomeTests.swift)
delivered feedback and release in either order across replacement.
The [render fixture](../../integration-tests/window-client-conformance/Fixtures/WindowClientReleaseFixture/RenderQualification.swift)
runs the shared Linux engine with a mapped xdg toplevel and a shell layer
surface. Run `gpuDRM_renderOwnersRecoverFromIndependentStalls` with
[the virtual seat peer](../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/LinuxHostPresentationTests.swift).
Resolve the activation configure before holding UI delivery. The peer
injected pointer motion separately during recording and before GPU
retirement. Each hold ended only after UI input delivery and display sync.
Three commits showed the same published revision while the UI executor
could not take another job. The renderer then showed the newest revision
after repeated animation replacements. The validation report and final
protocol sync were clean. The [mailbox tests](../../platforms/linux/window-client/Tests/WindowClientRenderTests/RenderMailboxTests.swift)
cover demand arriving during delivery, in-flight admission charges and
overflow. The [animation test](../../frameworks/rendering/Tests/RenderModelTests/RenderAnimationTests.swift)
samples a retained copy through completion without changing the UI model.

The first virtual runs exposed process exit during GPU teardown. Both
hosts now await the renderer's completion asynchronously. The list and
standalone fixtures exited cleanly and all four release orders passed.
The virtual DRM lane passed all 48 Linux host tests. The independent
holds used the shared desktop host with each surface role. Separate
virtual KMS tests exercised the deployed shell through startup and
relaunch while applications remained connected.

The Stage 3G run repeated the independent holds for both Linux surface
roles. The offscreen Mac fixture passed three consecutive runs, including
replacement and per-output serial reconciliation. All four Proton cases
passed, including resize during the recording hold and two close requests
before retirement. Proton checks submission and HWND lifetime through
the Vulkan translation layer. The Mac probe exercises
UI service through the output API. Keep real AppKit input, native Windows
display behavior and physical Android evidence separate.

The signed Android emulator run checked both holds on startup and view
replacement across two process launches. The UI serviced key down and up
before each release. Recovery produced a matching timeline and the expected
scene. A pause followed by resume increased the same view's post
count. Both the Android and Windows fixtures passed with the Vulkan
audit enabled. The synthetic replacement case held a new submission
across retirement of the preceding device's presentation and released
all handles. The Swift smoke app launched its window from a main-actor
job on the UI looper. The guest checked a retained fade through its
completion callback and scrolled the list. Both changes survived resume
and repeated from the initial state after view replacement. The
[lifecycle sequence](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
then rotated the same window, changed density, composed text and
recreated the surface at three points in a frame. Close during the
final hold reported retirement on the UI looper. The [changing-scene checks](../platforms/android/android-swift-java-qualification.md#changing-scenes-under-pressure)
exercise burst publication during recording and retirement holds and
retained animation with UI delivery suspended.
