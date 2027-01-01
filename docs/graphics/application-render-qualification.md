# Application render qualification

An armed surface with eligible work presents while its UI actor is
busy. A stalled recorder or outstanding GPU use leaves protocol service
and input independent. This document qualifies those
[frame handoffs](../architecture/bitmeadow-runtime-architecture.md#application-frame-handoffs)
and the shared renderer on every application host. Deterministic
barriers and event order judge correctness. Headless and virtual runs
establish correctness only. Physical pacing and latency evidence
belongs to [render benchmarking](render-benchmarking.md).
[iOS and iPadOS qualification](../platforms/ios/ios-app-host-qualification.md)
owns the UIKit host.

## Shared renderer matrix

The [rendering architecture](rendering-architecture.md) has one
implementation per operation and selected backend. A host check
covers the named integration. It establishes neither SDK delivery nor
a general latency guarantee. The matrix holds the boundary of
December 29, 2026 and the Mac window checks of December 31.

| Integration and owner | Correctness, lifetime and recovery evidence | Outside this result |
| --- | --- | --- |
| Linux application and shell · WindowClientRender | [Wayland](#linux-connection-and-transactions) configure, acquire, commit, presentation and release through holds, replacement and disconnect. Physical card and click checks in the desktop, card under Niri | Migration between physical outputs, input to light |
| Linux desktop · CompositorRendererLinux | [Display matrix](../desktop/compositor/compositor-hardware-qualification.md#qualified-display-paths) for direct, covered and composed frames. Virtual topology changes and injected loss, physical VT and compositor replacement | Other display pairs and modes, physical device loss and the listed recovery gaps |
| macOS · MacHost and Metal presenter | [Drawable and display-link checks](#platform-adapters) for retained animation, unavailable drawables, layer replacement, external texture ordering and retirement. [Window demand](#mac-application-window-demand), [frame delivery](#mac-frame-delivery-after-idle) and [transitions](#mac-window-transitions) | Display migration and fixed cadence on a variable display |
| Windows · Win32 host and Vulkan presenter | [Proton](#platform-adapters) surface, DPI, retained frames, swapchain retirement, resize and close under holds | Native Windows, modal resize, live DPI changes, missing capabilities and driver loss on hardware |
| Android · AndroidFrameLoop and Vulkan presenter | [Guest and scheduler](#platform-adapters) tests for a window lease, injected submission rejection, recreation, background, resume and retirement | Physical device cadence, mobile memory pressure and real device loss |
| Browser · Swift host and CompositionWebGPU | [WebGPU](native-render-qualification.md) fresh canvas, repair, resize, no work when unchanged and redraw on a replacement device. [Web checks](../platforms/web/web-platform-qualification.md#shared-rendering-changes) keep completion separate from presentation | Display time without feedback, suspended-page scheduling under pressure and recovery from a real GPU reset |

Use the same workloads on every integration. On the desktop move,
resize and close a rounded window over wallpaper and a translucent
panel, with an independent Wayland client. In an application scroll
behind glass while moving and fading a sidebar and changing text. Run
`collider test --changed` on each owning host and review omitted lanes.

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
   Direct [GPU view](gpu-view-plan.md) presentation stays outside.

## Window frame timing

These samples feed the [per-window report](../frameworks/ui/bitmeadow-ui-desktop-foundations-plan.md#phase-3--report-frame-time)
and follow the [presentation clocks](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks).
Keep the window, surface generation, output, target, scene revision and
submission together through feedback. Compare timestamps only in a
common monotonic domain. Split samples when the output, mode or
refresh policy changes. Keep unmatched, untimed, discarded and pending
records distinct from presented frames.

- **Frame time** runs from the host display callback that starts the
  work to completion of the renderer's submission call, across thread
  handoffs. Record GPU completion and presentation separately. A
  stall before the callback can cost a refresh without adding here.
- **Missed refreshes** count fixed-rate slots in which the visible
  window had an eligible update due and showed none, once per slot.
  Require a known grid and evidence of what presented across the gap.
  Exclude idle, hidden and suspended spans. Variable refresh reports
  error against explicit targets only.
- **Input latency** runs from the event timestamp to the first
  presentation containing its effect, through coalescing, replacement
  and revision reuse. A later unrelated publication cannot settle it.
  Use the drawable's presented time on macOS and `wp_presentation` on
  Wayland. Receipt alone is input-to-completion evidence.

**Gate.** Replay identical event histories through both host adapters:
a continuous animation, two missed eligible slots, a delayed callback,
coalesced input, an unrelated frame, a discarded submission,
receipt-only completion, output migration and variable refresh. On
each physical display compare p99 frame time with the period of a
stable fixed-rate span. Variable refresh needs a declared target.
Report sample counts. An unmeasured budget cannot pass a gate.

### Window timing checks

Run [WindowFrameTimingTests](../../integration-tests/rendering/Tests/WindowFrameTimingTests/WindowFrameTimingTests.swift)
and the [shared histories](../../frameworks/rendering/Tests/FramePlanningTests/WindowFrameHistoryTests.swift)
on Linux and macOS. The same stepped callbacks pass through the Wayland
grid and feedback conversion or the Metal display link and drawable
conversion. A late callback costs two known slots at unchanged
submission cost. Neither a completion alone nor an unrelated frame of
the same revision settles an effect. A display move or refresh policy
change breaks coverage. The [fixture](../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
admits a response only when its handler changed the marker.

Measure physical budgets in the normal graphical launch context and
record the launch method. On macOS use the frontmost workspace launch
from [native layout qualification](../frameworks/ui/native-layout-qualification.md).
On Linux use the session's application launcher or the user manager
on an [existing Wayland display](../collider/ci-architecture.md#session-testing).
On Windows launch [the fixture](../../integration-tests/windows-host/Fixtures/WindowsHostFixtureApp/FrameTiming.swift)
with `--frame-timing` once per sample, twice in one empty test profile
for cold and warm caches. Linux and macOS passed the budgets in
[render benchmarking](render-benchmarking.md). A [completion-only display](../desktop/compositor/compositor-hardware-qualification.md#stock-and-enhanced-nvidia-6208502)
reports `receipt_ns` and leaves visibility and slot coverage unknown.

## Maintained checks

### Linux connection and transactions

Run the standalone host and shell against the [scripted peer](../../bindings/wayland/Tests/WaylandClientTests/WaylandClientTests.swift),
the loopback suite with the server on its own main actor and the
client suite in the `wayland-client` thread sanitizer lane.

| Check | Must show |
| --- | --- |
| Discovery while the peer needs the client's UI actor | Dependent binds precede readiness. Cancelling during a UI wait or disconnecting before the first sync rejects startup. Cancellation alone leaves the connection usable |
| Buffered events, read cancellation, write backpressure and disconnect | One completion or cancellation per libwayland prepared read. A writable wake drains pending output, then removes writable interest |
| Reentry from a callback, with its receiver destroyed or dropped before descriptor and child-proxy delivery | No stale callback, leaked right, double destruction or nested commit |
| One surface's configure decision held while a replacement arrives and a second surface commits | The peer sees each acknowledgement, state, frame and feedback request, attachment, damage and commit. The obsolete decision emits nothing. Synchronized child changes take effect with their parent |
| Feedback and release in both orders, then a late result after replacement, in the [outcome tests](../../integration-tests/window-client-conformance/Tests/WindowClientInputIntegrationTests/SurfaceOutcomeTests.swift) | Only the old obligation settles |
| Shell startup images and a shared frame request, in the [revision tests](../../platforms/linux/window-client/Tests/WindowClientRenderTests/OutputRevisionsTests.swift) | A placeholder never counts as the wallpaper. A callback for a busy surface still wakes the owner |
| Demand during delivery, in-flight admission charges and overflow, in the [mailbox tests](../../platforms/linux/window-client/Tests/WindowClientRenderTests/RenderMailboxTests.swift) | The declared limits hold |

### Independent stalls and recovery

Use two surfaces with distinguishable revisions, buffer uses and
targets. Fill each channel's declared limit, attempt one more
admission and require the declared rejection, deferral or coalescing.
Match each obligation to its terminal outcome by identity. Hold one
barrier at a time and observe service before release.

| Barrier | Required observation while held |
| --- | --- |
| UI actor before frame delivery | The connection services sync and admits input. A retained scene advances to a new presentation without a new UI publication |
| Recording after revision selection | Input reaches the free UI actor and sync completes on the next eligible turn. Successive revisions publish past the unclaimed capacity |
| GPU retirement after submission | The submitted use stays live. Free buffers run out without reuse or unbounded allocation. Input, sync and cancellation stay serviceable |

After release the newest eligible revision appears with accumulated
damage and every superseded revision and retired use is accounted
for. Repeat with close during delivery, pause and resume, device loss
and shutdown under capacity pressure. Teardown leaves zero
outstanding reservations. On Linux run
`gpuDRM_renderOwnersRecoverFromIndependentStalls` with the
[virtual seat peer](../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/LinuxHostPresentationTests.swift)
for both surface roles. The UI text bridge tests hold a borrow during
replay and compare pixels and geometry with an unstalled control.

### Platform adapters

- **Windows.** `collider test windows-host.proton.linux-x86_64` runs
  headlessly. `--retained-check` requires three submissions from one
  revision on another thread while a UI frame stays open, a resize
  during the recording hold and repeated close requests before
  retirement with the HWND live.
- **macOS.** `collider test MacHostTests.macos-arm64 apple-gpu.MacPresentationTests.macos-arm64`.
  The [offscreen layer test](../../platforms/macos/Tests/MacPresentationTests/MacPresentationTests.swift)
  requires one retained animation to fill all three drawables, a
  completed frame after layer and output replacement, each serial
  matched once per output and zero outstanding frames at shutdown. In
  the [gate tests](../../platforms/macos/Tests/MacHostTests/MacDisplayLinkClockTests.swift)
  only the first failure of a row requests another frame.
- **Android.** Run the [guest lane](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device).
  The [scheduler tests](../../platforms/android/gradle/bitmeadow/src/test/kotlin/cloud/bitmeadow/android/AndroidFrameLoopTest.kt)
  withhold UI delivery for 1,000 offers and hold the render worker
  through 1,000 generation changes. Cape Solis rejects its first
  submission, then requires device recreation and the reference frame.
- **Vulkan.** Windows and Android attach a [swapchain audit](../../backends/vulkan/Sources/RendererVulkan/SwapchainPresenter.swift).
  Acquisitions, submission fences and presentation fences are empty
  after slots and generations release.

### Mac application window demand

In the macOS run above the [window suite](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift) must show:

- Six initial layout replies wait until another window records, with
  one of four snapshot slots held. Every window submits and retires
  exactly once. A hidden window waits for restoration.
- Editing one of two windows leaves the peer's submitted count at one.
  Animating one window adds no display callbacks to stationary peers.
- A decoded image changes pixels within the same revision without a
  UI delivery, as in the [renderer test](../../backends/skia/Tests/RendererTests/ImageResourceManagerTests.swift).
- After an unanswered UI turn the next edit matches a fresh window.

### Mac frame delivery after idle

Run on the Mac display lane with the foreground available. Each
launch scrolls 720 edits after two seconds at rest and reports
mutation to drawable time, callback to submission, target offset and
late runs. `scrollAfterIdle` is fullscreen, `scrollWindowed` stays at
800 × 600 points and `scrollAfterFullscreenExit` returns to that size.
`metalResume`, `metalWindowed` and `metalWindowedDelay` are plain
AppKit Metal clears. `mutationToPresentation` covers list edits.
Fullscreen shows no sustained late run. Compare matched modes with
[current results](#current-results).

```sh
collider test mac-display.macos-arm64 --interrupt-desktop --filter 'ApplicationSceneTests/(metalWindowed|scrollWindowed|scrollAfterFullscreenExit|scrollAfterIdle|editAfterIdle)'
```

### Metal resource checks

Run `collider test apple-gpu.RendererMetalTests.macos-arm64 apple-gpu.MacPresentationTests.macos-arm64`.
`MetalPaintingTests/movingBackReusesTheStationaryStack` requires zero
scratch bytes after each of three memory warnings, identical repaired
pixels and a stable image storage peak.

### Mac window transitions

The [Mac presenter](../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift)
waits for the resized window's own publication. Coordinate display
use and run the offscreen suites first. Run each case below as
`--filter ApplicationSceneTests/<case>` on the Mac display lane with
`--interrupt-desktop`, on the Studio at 120 Hz and the Air at 60 Hz.
Record macOS and Metal builds, display, sizes, scale, refresh, power,
load and animation settings. Sample the Metal HUD in a separate run.

| Case | Exercise | Must show |
| --- | --- | --- |
| `windowTransitions` | The [fixture](../../integration-tests/mac-host/Fixtures/MacHostFixtureApp/WindowTransition.swift) runs a cleared AppKit Metal window, then a Swift window. Each starts at 800 × 600 points, enters and exits fullscreen twice, resizes in steps, reverses, hides and changes size while hidden | More than two layouts per transition, zero dark interior samples, all four hit targets, both lower marks, matching backing extent and confirmed fullscreen state |
| `interruptedTransitions` | Request windowed during Spaces entry, hide during another entry, reopen the process and close a separate window during entry | Confirmed modes, system chrome and the restored layout |
| `liveResize`, attended | Drag the right edge out and back, then drag the lower corner, pause without releasing, reverse and release | Tracking layouts in both directions, callbacks during the hold and matched backing, hit targets and corner marks after release |
| `aTableChanges` | Expand a 1,920-label table to fullscreen before 250 measured edits | Distinct submitted widths strictly between the 800-point window and the display width. All settled edits with no full plan rebuild |
| `denseResize` | Grow that table from 800 × 600 to 960 × 720 and restore it | A captured intermediate corner hue, the original hue at both settled sizes, coverage, corner hit tests and matching drawable size |
| `immersivePresentation` | Close an active scene, then cancel, exit explicitly, press Escape, open a second key window and hide | On the Air both upper marks are frontmost and hittable beside the camera and the gap rejects scene hits. Attend the exit |

## Current results

Mac results date from December 31, 2026 UTC on macOS 27.4, AC power,
2× backing and ordinary desktop load. The Studio is an M2 Ultra at
2560 × 1440 points and 120 Hz. The Air is an M5 at 60 Hz. The records
name no build configuration. The commands carry no `--debug`.

| Measure | Studio 120 Hz | Air 60 Hz |
| --- | --- | --- |
| Fullscreen scroll edit after idle, median / p99 ms | 15.75 / 15.89 | 32.86 / 32.96 |
| Windowed or returned edit median, on time, ms | 24.84 to 24.85 | 49.93 |
| Windowed or returned edit median, one refresh late, ms | 33.14 to 33.17 | 66.60 to 66.61 |
| Windowed or returned launches with late runs | 4 of 5 | 4 of 5 |
| Callback to submission, median ms | 2.18 to 2.34 | 1.67 to 1.85 |
| Windowed plain clear, timed targets met | 0 of 85 | 87 of 87 |
| Demand test UI deliveries, display callbacks, submissions | 10, 19, 7 | 10, 16, 7 |
| Fullscreen layouts, two entries and two exits | 58, 58 and 61, 60 | 29, 29 and 32, 32 |
| Dark interior samples, of valid samples | 0 of 168 | 0 of 175 |
| Table entry, UI turns and intermediate submissions | 16 and 14 | 25 and 23 |
| Table UI turn, ms | 28 to 30 | 17 to 18 |
| Layouts per immersive entry | 31 | 16 |
| Live resize tracking layouts, static and animated | 121 and 555 | not recorded |
| Composition GPU time, small glass and plain, µs | 189 and 121 | 741 and 612 |
| Launch to first list callback, first then later, ms | 685, 312 to 320 | 553, 219 to 249 |
| Painting warm-up of 88 pipelines, ms | 51 to 55 | 35 to 37 |

Fullscreen and immersive scrolling sampled Direct on both Macs. An
observer confirmed smooth fullscreen motion and live resize on the
Studio. Every scroll launch measured zero render thread CPU at rest.

On December 29, 2026 the optimized Linux build passed 175 tests in 36
suites across four virtual seats on the RTX 4090. All 48 Linux host
tests passed on virtual DRM and loopback with libwayland 1.24 to 1.26.
The offscreen Mac suites, both browser lanes, all four Proton cases
and the signed Android guest passed.

## Rules learned

| Rule | Reason |
| --- | --- |
| One owner acquires drawables. AppKit paces geometry through a fullscreen animation or a drag, then the display link resumes | Acquiring with the link attached terminated the fixture. Display pacing alone stretched the image |
| Layout overlaps recording during a transition | Otherwise the next resize revoked every intermediate frame of the large table |
| Fullscreen exit shrinks to the saved content rectangle before restoring chrome | Removing the fullscreen style first shortened the window by 97 points on the Studio and 79 on the Air |
| A cancelled immersive entry reverses from its current size | A direct frame reset let the original animator finish after restoration |
| Occlusion suspends rendering | Rendering through occlusion supplied no intermediate layouts |
| Production pacing stays unchanged | Equal submission times produced on-time and late bursts, and GPU work ended before its deadline in both |
| A shadow on a borderless fullscreen window costs the Air a refresh | It selected Composited and raised the median edit from 32.86 to 49.91 ms |
| Layout excludes the camera gap explicitly | AppKit still hits the view there |
| A window recording when credit runs out keeps its baseline, and the link pauses when no work remains | This removed that window's repeated submission |
| Scratch pools release on a memory warning. Lifetimes stay explicit and glass stays shared | No measured allocation stall justifies heap aliasing or an external surface handoff |
| Each submitted revision carries its resident watched images until its commit finishes | An upload completed by another draw made a placeholder count as a wallpaper |
| Window captures judge coverage only. Exclude shadows and samples that span a size change | They miss the Spaces animation, and a stretched mark still covers its inset |
| Count distinct submitted widths during a transition | Layout counts alone hide a frozen image |
| An untimed drawable proves neither a blank frame nor a discard | Some drawables return no timestamp, so missed physical intervals stay unknown |

## Open and unmeasured

Performance work resumes after an independent application built on the
published SDK supplies real workloads. Until then these stay open.

- Cause and frequency of the extra refresh in windowed Mac
  presentation. Present requests did not join display swaps there. It
  needs evidence linking the window to the composited output.
- Input to photons and hardware memory traffic counters.
- Physical latency, CPU and GPU time, memory and energy of the
  multiwindow demand controls. Concurrent completion routing.
- Live resize on the Air, a live move across displays or color
  ranges, alternate Reduce Motion and an actual Spaces failure.
- The immersive exit flash an observer reported, real pointer delivery
  beside the camera, system controls after exit and switching apps.
- Spaces animation smoothness and GPU execution with a large layout.
- Eager pipeline creation and the painting cache, before any archive.
  Layer replacement under memory pressure with submissions outstanding.
- Every entry in the matrix's last column, including native Windows,
  physical Android on a Pixel 7 Pro at 120 Hz and real device loss.
