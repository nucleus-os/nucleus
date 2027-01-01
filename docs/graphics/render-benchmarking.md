# Render benchmarking

Measure anything the GPU influences with the physical display active on
the GPU driving it: benchmarks, profiles, traces, frame pacing and
latency. Record the output mode, render and scanout devices, clock policy
and background load. `collider test session-seat.linux-x86_64` runs the
session's measurements there. It takes over the display, so it asks first.
Report a measurement as outstanding while that display is unavailable.

Headless and virtual runs judge correctness only. They may use a timeout,
step a fake clock or check order. They never pass, fail or report on how
long GPU work took or how smoothly frames arrived. A virtual display takes
[another path](../architecture/bitmeadow-runtime-architecture.md#devices-and-seats):
every frame is copied to a second device, and a timer stands in for its
refresh. The dated virtual timings below are records of past experiments. Never use
one to choose a policy or accept a change.

The display clock paces KMS page flips. Keep other builds and
competing measurements off the host during a benchmark. From the
repository root, select the lanes with

```sh
collider build 'benchmark.*'
```

Collider reuses a recorded result for identical inputs. A cached result
counts as the same observation. For a system trace including KMS submission
and page flips, use `collider run --trace`.

Every timing comes from a machine that runs nothing else while it
measures, which each lane names as the hardware it needs. No hosted
runner is one, so [no hosted job measures](../collider/ci-architecture.md#jobs):
a hosted runner shares its processor, and two of its runs of one program
differed by more than the changes these measurements judge. Hosted jobs
build the benchmark programs, so a measuring machine fetches them and
executes only the measurement.

A measurement runs each workload several times and fails unless every run
has the same structure and checksum and every count is within its budget,
so a timing always belongs to the work its workload names. These budgets
guard the measurement. A count that protects behavior is a test in the
suite of the module that does the work, where a change to that module runs
it.

The [desktop vision](../strategy/bitmeadow-desktop-vision.md) defines the experiences
these measurements should explain. For comparisons between desktops, use
the [competitive benchmarking plan](../desktop/desktop-competitive-benchmarking-plan.md).
A same-build regression allowance establishes repeatability for one stack.
It cannot establish a lead over another desktop.

During development, measure the smallest workload that can settle an
engineering decision. For example, replay one damage history through
two region algorithms and verify equal pixels before comparing planning
time and extra drawing. Use the [pacing comparison](#choose-a-pacing-output)
to test output selection independently of the renderer. Keep these
observations scoped to the mechanism and inputs tested.

Reserve controlled idle baselines, repeated session pairs and hardware
matrices for the questions that require them. Formal qualification
follows the owning plan's sampling rules. A development run can expose
a regression but cannot establish comparative performance.

Use [native render qualification](native-render-qualification.md) to
separate changes in graph structure from changes in GPU encoding.
Include the cost of sharing resources with Skia in both comparisons.

[Web measurements](../platforms/web/web-platform-qualification.md#independent-progress)
use browser frame opportunities and observed GPU completion. Preserve
the host clock domain. Never combine these samples with KMS display
timestamps or infer scanout latency from a callback.

## Render ownership baseline

Each workload judges the change its row names. The first three rows gated the [ownership transfer](#across-the-ownership-move).
They ran on `ac1bd41a1`, the last build whose renderer shares the
desktop's thread. It draws, commits and answers through the same requests
as the builds after it, so only the thread differs. For the
[shared renderer](rendering-architecture.md), compare a change with its control
when a decision depends on the result. Use the same inputs,
rendering commands, clock policy and presentation path on both sides.

| Control | Judges | Evidence on the current executor | Still required |
| --- | --- | --- | --- |
| [Window transitions](#physical-window-transition-control) | Ownership transfer | Physical open, disconnect, resize and replacement have output watches. Virtual KMS checks settled pixels and a held recording slot. One run on each side of the [request contract](#across-the-request-contract) and of the [ownership move](#across-the-ownership-move) costs the same. | Match changed pixels to the first two displayed responses, include scale and opacity on resident content, and force eviction with old readers through idle. |
| [Input and Wayland response](#wayland-session-delivery) | Ownership transfer | The inspector joins native responses to flips. The native response pairs still have [unstable stage tails](#frame-inspector). One physical run on each side of the [ownership move](#across-the-ownership-move) costs the same, and the [driver stall](#driver-stall) measures both builds under rendering load. | Pair at least ten independent same-build trials on the physical display before judging a difference smaller than one run's spread. Preserve input, dispatch and presentation distributions, trace loss, drops, CPU and peak memory. Reject unstable allowances. |
| [Sustained commits](native-render-qualification.md#sustained-full-image-commits-on-automatic-clocks) | Ownership transfer | Traced physical runs on automatic clocks attribute the misses to the upload at the lowest link speed. [Changed rows and GPU images](native-render-qualification.md#changed-rows-and-images-the-gpu-drew) miss none. Untraced runs on each side of the [ownership move](#across-the-ownership-move) miss the same. | Pair independent trials in matched clock states. |
| [Application and shell](#application-and-shell-traces) | Shared preparation and execution | Sparse tree controls bound visits. | Trace the Swift shell's own mutations, distinguish cold compilation, blocked UI and delayed release, and match pixels across the fixture matrix. |
| [Frame attribution](native-render-qualification.md#frame-attribution-controls) | Shared preparation and execution | Virtual controls distinguish producer, damage, acquire and overload. Physical traces separate transfer and drawing. | Replay cold and warm retained, paint, text, path, image burst and backdrop workloads. Track cache misses, queue depth and memory peaks. |
| [Display paths](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases) | Presentation | Composed and virtual retirement controls cover only part of the matrix. | Check idle power before changing scheduling. Qualify promotion separately on eligible hardware. Keep unsupported configurations unmeasured. |
| [List scrolling](#list-scrolling) | Shared preparation and execution | The scrolling test replays a drag, fling, reversal and jump over 10,000 rows. Physical traces found the [accessibility cost](#list-scrolling) and the stale frame times since removed. | Time a browser and a terminal. Name the wait behind a rare long main-thread sleep and the slow atomic commits. |

Review each missing result against the [recording contract](#recording-contract).
Do not infer a passing baseline from a single clean run or substitute
virtual timing for missing hardware.

### Across the ownership move

What did giving the renderer and the display their own threads change? The
December 20, 2026 runs from 1942 to 1957 UTC ran each workload once on
`ac1bd41a1` and once on `00ba8aa97`, in alternating order. Both used the
RTX 4090 at fixed 3840×2160 120 Hz with driver 620.73.04 and automatic
clocks, beside the user's browser. The window, drag and click runs were
traced. Every logged flip is in its trace, with no reported data loss.
Times are in ms, median / 95th percentile / longest.

| Workload | Measure | One thread | Three threads |
| --- | --- | ---: | ---: |
| Open and close | Composition start to display commit | 0.54 / 0.72 / 1.93 | 0.55 / 0.76 / 2.18 |
| | Composition start to ready | 1.46 / 2.17 / 7.69 | 1.43 / 2.12 / 8.07 |
| | Ready after target | 7 of 676 | 9 of 675 |
| Resize and replace | Composition start to display commit | 0.71 / 1.35 / 1.98 | 0.71 / 1.48 / 1.80 |
| | Composition start to ready | 1.90 / 4.03 / 7.37 | 1.90 / 4.17 / 7.58 |
| | Ready after target | 2 of 138 | 4 of 138 |
| Drag | Composition start to display commit | 0.53 / 0.66 / 1.42 | 0.58 / 0.73 / 1.05 |
| | Ready after target | 0 of 61 | 0 of 61 |
| Small window | Key to flip | 4.05 / 8.34 / 16.44 | 4.57 / 8.48 / 12.52 |
| Small window, busy clients | Key to flip | 7.52 / 11.93 / 16.35 | 6.69 / 12.14 / 12.38 |
| 4K SHM image | Commit to flip | 20.89 / 25.87 / 27.48 | 20.97 / 25.78 / 34.57 |
| | Missed deadlines, with keys and without | 1,593 of 2,006 | 1,585 of 2,001 |
| 4K, changed rows | Commit to flip | 6.24 / 10.10 / 12.35 | 5.98 / 9.91 / 11.13 |
| 4K, GPU image | Commit to flip | 8.94 / 14.48 / 16.37 | 8.74 / 14.33 / 16.25 |

Handing a frame between threads costs at most a few hundredths of a
millisecond. No open, close or resize on either build has an interval over
12.5 ms. The move gains nothing when the renderer has little to do, and it
cannot help a 4K SHM image, whose upload alone outlasts a refresh. It gains
where the renderer is busy: the [driver stall](#driver-stall) delays keys by
up to 11 ms on one thread and by under 1 ms on three. One run on each side
sets no noise allowance, so read nothing into the smaller differences.

### Across renderer recovery

Did [keeping imports and recovering the renderer](../desktop/compositor/compositor-hardware-qualification.md#retained-imports-and-renderer-recovery-on-2026-12-21)
cost the separated owners anything? The December 21, 2026
runs from 0714 to 0736 UTC ran each workload once on `00ba8aa97` and
once on `e9f33a65e`, in alternating order, under the conditions above,
beside the user's browser at a load average of 0.14. Another checkout's
uncommitted edits reached the resize and drag runs of `e9f33a65e`, so
neither counts. The baseline's records of the key and commit runs were
lost; those rows compare with the December 20 run of the same baseline.
Times are in ms, median / 95th percentile / longest.

| Workload | Measure | `00ba8aa97` | `e9f33a65e` |
| --- | --- | ---: | ---: |
| Open and close | Composition start to display commit | 0.60 / 2.42 / 10.45 | 0.58 / 2.42 / 9.28 |
| | Composition start to ready | 1.53 / 4.27 / 10.45 | 1.49 / 4.24 / 9.28 |
| | Ready after target | 10 of 668 | 9 of 669 |
| Native click, fixture shell | Input to flip, median / longest | 5.96 / 14.73 | 4.42 / 9.08 |
| Native click, installed shell | Input to flip, median / longest | 12.86 / 23.19 | 6.99 / 10.42 |
| Small window, December 20 baseline | Key to flip | 4.57 / 8.48 / 12.52 | 5.58 / 11.83 / 12.47 |
| Small window, busy clients, December 20 baseline | Key to flip | 6.69 / 12.14 / 12.38 | 7.32 / 11.86 / 12.26 |
| 4K SHM image, December 20 baseline | Commit to flip | 20.97 / 25.78 / 34.57 | 21.43 / 26.21 / 34.91 |
| | Missed deadlines, with keys and without | 1,585 of 2,001 | 1,648 of 2,001 |
| 4K, changed rows, December 20 baseline | Commit to flip | 5.98 / 9.91 / 11.13 | 6.33 / 10.40 / 12.34 |
| 4K, GPU image, December 20 baseline | Commit to flip | 8.74 / 14.33 / 16.25 | 9.14 / 15.00 / 21.68 |

Open and close cost the same. Clicks reached the display sooner on
`e9f33a65e`, but twenty clicks a run set no allowance. The rows against
December 20 differ by no more than one run's spread between days. Render
Phase 3 closed on this evidence; resize, drag and a matched rerun of the
key and commit workloads were not measured.

## Window frame timing

Use the [graphical application launch for each host](application-render-qualification.md#window-timing-checks)
and the physical display lanes with the filter
`ApplicationSceneTests/windowFrameTiming`. Run
`ResponseTests/nativeFrameResponse` on Linux for the click and pixel
checks. The Mac test sends a local AppKit click to its own window at
rest. The [card](../../integration-tests/rendering/Sources/RendererScenes/MovingScene.swift)
then moves for 250 measured steps. Compute nearest-rank percentiles
of callback to submit. Require every step and compare p99 with one
period on a fixed display. Use an explicit 8.333333 ms budget on a
variable display. Keep discarded, untimed and missing samples visible.

**Graphical launches, December 29 UTC.** With automatic clocks and
ordinary desktop activity, both fixed 120 Hz displays showed and retired
all 250 steps. On the M2 Ultra at 5120 × 2880, the workspace launch
(`20261229T221329.232Z-3383414960`) took 3.46 ms p99 from callback to
submit. The drawable left all 249 refresh gaps unknown. On the RTX 4090
driving HDMI-A-2 at 3840 × 2160 under Niri, the graphical application
unit (`20261229T222137.587Z-3624942656`) took 1.36 ms p99 and missed
zero refreshes. Keep these samples separate from the earlier Mac and
Niri trials below, where the test runner launched the executable directly.

**Earlier driver trials.**
These runs used automatic clocks, ordinary desktop background activity
and no load worker. The RTX 4090 drove HDMI-A-2 at 3840 × 2160 with
Candidate 5 on 7.3.0-15-generic. The M2 Ultra drove the main display
at 2560 × 1440 points with 5120 × 2880 backing. Both ran at 120 Hz.

| Application path and run | Timed / shown | Median / p99 / max (ms) | Feedback | Fixed gaps known |
| --- | ---: | ---: | --- | ---: |
| Linux session `20261229T032828.697Z-636505372` | 250 / 250 | 1.16 / 1.52 / 1.81 | estimated | 0 / 249 |
| Niri 26.04 `20261229T033130.578Z-750313960` | 250 / 250 | 1.31 / 1.67 / 2.25 | hardware clock | 249 / 249 |
| Mac `20261229T033004.255Z-1523074040` | 250 / 250 | 4.80 / 6.72 / 7.14 | drawable | 0 / 249 |

Niri reported zero misses. The other runs supplied neither independent
refresh counts nor bounded timestamp errors. Their slot counts remain
unknown. Before the still-scene correction, Linux took 4.17 s for
250 steps in `20261229T032432.112Z-1162948602`. Returning the tick to
the UI without an empty retained commit brought this to 2.08 s. Both
shells showed all 23 muted click responses each, including the delayed
second handler. Their times use estimated presentation. On the Mac
the click first showed after 50.35 ms on a replacement drawable.
One local event gives no latency distribution.

The independent [Wayland phase sweep](../../integration-tests/session/Tests/SessionIntegrationTests/WaylandDeliveryTests.swift)
passed all six cases in `20261229T033207.138Z-2045709660`. The Vulkan
producer presented 1,000 updates with four compositor deadline misses,
and 1,000 with three when each followed a key. Each trial deliberately
varies the delay before commit. These counts describe compositor targets.

### Window timing after driver replacement

Repeat on the same two displays, modes and hosts at `71cbfb2dc`. The
RTX 4090 now ran [the replacement pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
on the same kernel. It drove HDMI-A-2 and rendered on PCI 01:00.0.
Automatic clocks, desktop applications open, no load worker. Each run
timed all 250 distinct steps and observed 250 successful GPU retirements.
Each passed the 8.33 ms p99 budget. No history overflowed.

| Application path and run | Shown / discarded | Median / p99 / max (ms) | Renderer p99 (ms) | Fixed gaps known |
| --- | ---: | ---: | ---: | ---: |
| Linux session `20261229T034511.634Z-33143027` | 250 / 0 | 1.19 / 1.70 / 9.42 | 0.29 | 0 / 249 |
| Niri `20261229T034603.387Z-3326446440` | 250 / 0 | 1.33 / 1.71 / 2.00 | 0.27 | 249 / 249 |
| Mac `20261229T034518.651Z-1422315413` | 249 / 1 | 4.94 / 6.94 / 8.77 | 1.33 | 0 / 249 |

Niri reported no missed slots. Linux session feedback was estimated.
Both shells showed all 23 click effects. Excluding the deliberate
500 ms delay on the second click, median input to first showing was
8.66 ms with the test shell and 8.81 ms with the installed shell
(22 events each, nearest rank). The delayed effects took 504.99 and
511.14 ms respectively. The Mac's single local click reached a drawable
in 50.76 ms. These clocks end at presentation feedback. The measurements
exclude physical input delivery before the event and panel response.

In `20261229T034634.807Z-1946584300` the independent Wayland client
presented all 1,000 commits per case. Without and with a key before each
commit, compositor deadline misses were 20 and 23 for whole shared-memory
images, four and four for changed rows, and 11 and 11 for GPU images.
These single trials have different boot and load histories. They cannot
isolate the driver's effect.

The December 29 UTC repeat of the Linux card and click trials used
`c56dbd621` and the [verified .29 pair](../desktop/compositor/compositor-hardware-qualification.md#qualified-display-paths).
Same output, fixed 120 Hz, automatic clocks and ordinary desktop load.
Both paths timed, showed and retired all 250 steps within the p99
budget, with no loss or discards.

| Application path and run | Median / p99 / max (ms) | Renderer p99 (ms) | Fixed gaps known |
| --- | ---: | ---: | ---: |
| Linux session `20261229T053914.394Z-4088573925` | 1.29 / 1.97 / 2.25 | 0.30 | 0 / 249 |
| Niri `20261229T053915.112Z-3058913863` | 1.38 / 1.65 / 2.24 | 0.24 | 249 / 249 |

Niri reported zero missed slots. The Linux session reported estimates.
Each shell showed the expected pixels for all 23 clicks. Median input
to the first reported effect was 8.42 ms with the fixture and 7.56 ms
with the installed shell across 22 ordinary events each. The deliberately
delayed second clicks took 506.07 and 511.59 ms respectively. These
results carry the same limitations as the earlier trials.

### Window timing after the display handoff change

The [December 29 UTC list runs](../frameworks/ui/native-layout-qualification.md#display-handoff-latency)
also ran the moving card on the same two physical displays with
automatic clocks, ordinary desktop load and no tracing. Both timed,
showed and retired all 250 steps. Both passed the 8.33 ms p99 budget.
No discards, receipts or lost history. Eligible refresh misses remain
unknown on both paths.

| Application path and run | Callback to submission median / p99 / max (ms) | Renderer p99 (ms) |
| --- | ---: | ---: |
| Linux session `20261229T204131.641Z-1803567251` | 0.58 / 0.81 / 1.37 | 0.23 |
| Mac `20261229T203357.967Z-1850418049` | 3.34 / 3.78 / 4.28 | 1.48 |

The single local AppKit click at rest reached a drawable in 39.96 ms.
It includes the wait to get a turn. The list starts its mutation
inside a turn. Neither measures physical input to light. These runs
did not repeat the separate Linux click fixture.

### Stock NVIDIA completion and window timing

Use the [same display and kernel](../desktop/compositor/compositor-hardware-qualification.md#stock-and-enhanced-nvidia-6208502)
for both driver configurations. Run `ApplicationSceneTests/windowFrameTiming`
and `ResponseTests/nativeFrameResponse` on the physical seat without
tracing. All three trials timed and retired all 250 animation steps with no
discards or history loss. The measured interval runs from the frame
callback to client submission. The seat ran the card at fixed 120 Hz
and verified p99 against its 8.33 ms period. No trial established
any of the 249 refresh gaps.

| Driver and run | Median / p99 / max (ms) | Renderer p99 (ms) | Application feedback |
| --- | --- | --- | --- |
| .29 · `20261229T061219.079Z-1157200065` | 1.15 / 1.66 / 1.78 | 0.27 | 250 estimated presentations |
| Stock · `20261229T062616.757Z-1146615540` | 1.18 / 1.60 / 1.98 | 0.25 | 250 receipts, no presentation dates |
| Restored .29 · `20261229T063816.385Z-830829069` | 1.18 / 1.55 / 9.80 | 0.22 | 250 estimated presentations |

The first stock trial had no timing summary or reported click effects.
The fixture required presentation evidence before reporting any work.
The [recorder](../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
in `066f6d496` reports completion separately. It keeps the application's
budget unknown on stock. The test obtains the period from the seat.
The restored .29 trial used the same revised recorder. Its slowest
sample exceeded one period. The p99 passed. Neither observation
establishes how many refreshes showed a new frame.

Each shell showed the expected pixels on all 23 clicks. Exclude the
deliberately delayed second click for each nearest-rank median.
On stock, input to **completion** took 4.19 ms with the fixture and
6.37 ms with the installed shell. The delayed clicks took 504.87 and
509.01 ms. Initially on .29, input to **estimated presentation** took 9.05
and 10.38 ms respectively, with delayed clicks of 505.65 and 504.98 ms.
The restored .29 medians were 9.74 and 8.30 ms, with delayed clicks
of 508.45 and 510.25 ms. The endpoints differ across drivers.
These values cannot rank visible latency or
establish the time light reached the viewer.

## Application and shell traces

Extend the [input correlation procedure](#follow-an-input-through-a-displayed-frame)
with one native application and a Swift shell fixture. Run the same inputs
through NitroUI when available. Use a known visual response, join client
commit and presentation feedback to the compositor's surface generation,
commit order and output outcome, and verify the displayed result in a
matched pixel run. Mark ambiguous joins unresolved. Keep correlation in
diagnostics without a private shell protocol.

Trace native event dispatch, optional Hermes execution, collection pauses
and React commit, layout, drawing, publication, compilation, producer work,
GPU execution and buffer availability in the client. Continue through
compositor latch, visibility, effects, queue delay and presentation. Show
the critical path and overlap. Distinguish a presentation-only sample
from an application mutation and a service acknowledgement.

Provide an inspector over captured traces. Select an input, frame or visual
identity and explain its invalidation, dependencies, cache misses, passes,
target repair and terminal outcome. Visualize sparse damage, occlusion,
sampling halos, overdraw, pixel alignment and model versus displayed bounds.
Report why scanout was ineligible. Measure instrumentation overhead and
trace loss. Keep overlays out of timed runs. Bound trace storage, omit text,
credentials and protected pixels, and exercise teardown during recording.

| Fixture | Vary independently and verify |
| --- | --- |
| Stable tree and dense bar | Vary unrelated nodes and fanout at fixed edits. Count visited, copied, compiled and drawn elements, shaped runs and uploaded bytes. |
| Opposite corners and translucent panel | Change a clock, caret and content inside and outside the filter footprint. Record damaged, sampled, repaired and written pixels. |
| Launcher and notification stack | Vary result count, viewport, scroll reversal and notification bursts. Measure first interactive frame, missed targets, preparation waste and retained resources. |
| Continuous control | Stall the UI actor for 500 ms during an admitted interaction. Delay and reject a service reply. Trace presented samples, cancellation and final semantic state. |
| Overview and mixed outputs | Reverse motion with live clients, change scale, remove an output and replace a surface. Check chrome, hit targets, capture and completion. |
| Fullscreen and overlay | Verify eligible direct presentation, composition when required and prompt return to direct presentation. Repeat with sharing and an active second output. |

Apply the [desktop protocol](#desktop-responsiveness) to cold, warm,
contended and recovery runs. Record first-use compilations, peak and idle
memory, transient bytes, wakeups and energy alongside latency distributions.
Separate process costs and whole-session totals. Count shared allocations
once where identity permits and identify unknowns. Preserve raw evidence,
workload inputs, reference pixels and rejected strategies with reopening
conditions. Repeat matched runs with no shell, an independent shell and
the installed shell where applicable.

### List scrolling

Where does a scrolled frame spend its time, from the wheel or finger to
the display? Scroll a list of 10,000 rows of text, icons and images in a
window filling a 4K 120 Hz display.

On December 22 the application drew one frame about every 100 ms on a
4K 120 Hz display driven by an RTX 4090, while the compositor missed none.
The accessibility tree described all 10,000 rows on every scrolled frame,
before drawing. It now describes the rows around the viewport, after the
frame. In a virtual session, which shows the work removed and not pacing,
its share fell from 71 to 1.3 ms a frame.

On December 23 the corrected list ran once per case at 3840×2160 and 120 Hz
on the RTX 4090 (driver 620.73.04), with a browser and other applications
open. The compositor presented every frame of every motion when it aimed to.
The application left refreshes without new content:

| Case | Drag | Fling | Reversal |
| --- | --- | --- | --- |
| Fixed text | 2 of 171 | 18 of 137 | 4 of 145 |
| Fixed, icons and images | 17 of 173 | 15 of 137 | 3 of 145 |
| Variable, icons and images | 7 of 173 | 13 of 137 | 5 of 146 |
| The same, busy UI | 6 of 173 | 15 of 136 | 6 of 145 |
| The same, beside an animation | 13 of 173 | 5 of 137 | 0 of 146 |

A UI frame that waited for its surface kept the presentation time it was made
for. By the time the renderer took it, the frame before had already shown
that time, so it drew the same picture and committed nothing new. In the
first four cases 102 of 114 held refreshes, counted over the whole motion,
follow such a commit. The renderer now draws a waiting frame for the refresh
it can still reach. With its application stopped, the list also showed rows
between pixels, and a scroll now shows whole pixels.

The same cases ran again that day with both corrections. While fingers moved
the content, the refreshes without new content, of 148 a case, fell from 11,
20, 12, 11 and 13 to 3, 2, 1, 2 and 9. In the last case 8 of the 9 followed an
empty commit. The renderer looked for movement up to a few milliseconds before
the touchpad's next report, found none, and gave up its turn until the refresh
after. It now keeps the turn and draws the next movement when it arrives. Three
more runs of that case held 5, 4 and 6, most of them in the first 50 ms of a
gesture, which are unexplained. The ninth followed an atomic commit of 4.4 ms.
A glide holds 10 to 16, all but a few in its last 300 ms,
in steps that lengthen from one refresh to five: content that moves less than a
pixel a refresh shows nothing new. Exclude that stretch when counting misses.
A busy UI also reports the end of a glide late, which adds up to 17. The
compositor presented one frame of the five cases late.

A stopped application missed nothing of its own. Its list followed three drags
with one refresh held in all, and no frame of the fling and bounce was late.
A spring over 600 ms, 500 of them with the application stopped, showed 70 new
frames and two late ones. In one the kernel's atomic commit ran for 5 ms. In the
other the compositor's main thread slept 8.7 ms in the kernel, once in 918
drains, on a wait the trace does not name. The test took 20 screen captures
meanwhile, whose pixels are copied and written off that thread. `StoppedApplicationTests` repeats it.

| Vary | Cases |
| --- | --- |
| Motion | A slow drag, a fast fling, a reversal in mid-fling and a jump to rows never shown |
| Rows | Fixed and variable height; text only, then with icons and images |
| State | Cold and warm glyphs, images and pipelines |
| Load | Alone, with a busy UI actor and beside another animating window |
| Client | NucleusUI, then a browser and a terminal as the compositor sees them |

Replay recorded input so every run scrolls the same distance at the same
times. Report per frame:

- Rows created, reused and configured, and time in row building, layout,
  text shaping, publication and compilation.
- Images decoded and uploaded, glyphs added, cache hits and evictions.
- Preparation, recording, GPU time and damaged, replayed and written
  pixels, in the client and in the compositor.
- Input to display, late and missed frames, and frames that showed a row
  before its content was ready.
- Peak and idle memory, CPU time and return to idle.

Name the first late stage of every missed frame. A stall in row building
or layout belongs to the [layout qualification](../frameworks/ui/native-layout-qualification.md).
One in publication belongs to [the layer checks](#arranged-geometry).
Trace the remaining stages through [frame execution](rendering-architecture.md#scene-and-execution-graph). For
other clients report only what the compositor observes.

`ListScrollingTests` drives the list through a virtual touchpad, so every
run replays the same finger motion. Virtual runs check row identity,
counts, final offset and pixels. Timing needs the physical display: trace
one case at a time there, for example
`collider test session-seat.linux-x86_64 --trace --filter ListScrollingTests/fixedText`.
Rows are dark, of nearly equal brightness and
muted, so a fling never flashes.

### Recording contract

The physical output watch judges the result. Start with a release run
without a profiler. Keep the workload, input, observer and display fixed
across comparisons. Save the run log and distinguish the first response
after idle from sustained work. A recorded run of the same build can
explain a mechanism. It cannot substitute for that control.

| Question | Recording | Evidence |
| --- | --- | --- |
| Did the image meet its target? | Physical window fixture without capture flags | Clock verdict, path and ready time per primary, checked against the output counters |
| What ran or waited on the host? | `--trace --trace-markers=false` | Perfetto scheduling, DRM, fence and available display events without Nucleus markers or compositor GPU timers |
| Which work led to this submission? | `--trace` | Frame inspector, application and kernel events and aggregate Graphite duration |
| How much did the individual GPU passes cost? | Add `--trace-passes` | Vulkan timestamp queries change the command stream. Compare against a separate aggregate trace |
| Did a sampled stack or GPU state explain a stall? | Add `--trace-stacks` or `--trace-gpu-state` separately | Samples can perturb the measured work. Keep them out of deadline comparisons |
| Where is CPU time spent within an owner? | `collider run --profile` | Native Tracy zones, threads and frame ranges in a separate build |
| Did the encoder produce the expected pixels and resource transitions? | RenderDoc capture of the deterministic frame | Inspect actual draws, attachments, blend state, copies and contents |
| What limited GPU execution? | Separate Nsight capture or GPU Trace of the same workload | Check execution, synchronization and available counters on the physical GPU. A frame replay alone gives no live scheduling evidence |

Record only the sources that answer the question. Both `run` and `test`
keep the requested trace configuration beside the Perfetto file. Verify
actual availability, trace loss and missing rows. Keep untraced and traced
samples separate even with both samplers off. For example, the two active
windows of the [resident drag](#resident-window-drag) contained 43,898
compositor print events for 60 primary submissions. This counts writes,
without estimating their cost.

Use a host lane for application events. An isolated Linux test root
lacks the host's trace marker. A successful test and a nonempty kernel
trace alone cannot confirm application recording. Check the test log
and match the process in `nucleus_reports` with `nucleus_points`.

### Frame attribution

Use a shared vocabulary for application and compositor work. Emit native
tool events from the owner that knows the fact. Keep a bounded summary
for untraced decisions. Enable detailed records only for a stated question.
Verify trace loss, CPU overhead and changed command streams against that
control. Reconstruct causal edges from identities instead of timestamp
proximity. Test these joins with the [frame attribution controls](native-render-qualification.md#frame-attribution-controls).

| Edge | Evidence |
| --- | --- |
| Input to publication | Process, window generation, input sequence, opportunity, transaction and revision. Preserve many inputs per revision and no-effect events |
| Publication to commit | Sample, prepared frame, logical producers, device generation, queue submission and surface buffer use. Preserve replacement and discard |
| Commit to composition | Match the same protocol surface lifetime and commit on both sides where observable. Record content reused on several outputs, including direct presentation |
| Plan to commands | Map logical nodes to recorded passes, attachment roles and specific resource uses at encoding. Support splitting, merging and elision |
| Composition to scanout | Output generation, accepted submission, contribution set, readiness, flip receipt and independent image result. Resolve first inclusion per input and output |

Use Perfetto tracks and flows for cross-owner causality, scheduling,
kernel events and calibrated intervals. Keep SQL as a reproducible
view of those events. Use Tracy zones for CPU call paths and scoped
costs. Keep Vulkan labels and Metal debug groups aligned with actual
encoding. Inspect render state and intermediate pixels in deterministic
captures. Ask Nsight GPU Trace about queue overlap, execution and
counters in a separate physical run. Include the GPU/API and tool
version, calibration error, available counters and observer settings.
Keep captures and raw traces outside version control.

Reject ambiguous joins, recycled identities, unknown clock relations
and incomplete pass sets. Report coverage explicitly. Never manufacture
client input timing for an unrelated Wayland process. Bind a capture
to a known workload and revision within its run. Compare distributions
across runs. A replay can confirm commands and pixels only.

### Frame inspector

Record release sessions with system tracing configured. Use the render
node for the display GPU. Choose one workload per trace. Keep each
Collider run's logs beside the matching trace and preserve the plan,
toolchain and driver. Load [the inspector](../../tools/frame-inspector.sql)
once per Perfetto Trace Processor session.

```sh
collider test session-seat.linux-x86_64 --trace --filter nativeFrameResponse
collider test session-seat.linux-x86_64 --trace --filter commitPhasesOnTheOwnDisplay
collider test session-seat.linux-x86_64 --trace --repeat 3 --filter residentAndFresh4K
trace_processor server unix --name frames --daemonize "$trace"
trace_processor query --remote frames -f tools/frame-inspector.sql
trace_processor query --remote frames 'SELECT * FROM nucleus_stage_distributions'
trace_processor query --remote frames "SELECT * FROM nucleus_response($input,$latest,$surface)"
trace_processor query --remote frames "SELECT * FROM nucleus_client($client,$handler,$commit)"
trace_processor server kill frames
```

Use monotonic nanoseconds from the native response log. Supply zero
for an unknown surface. For the client query use the application process
`upid`, handler entry and the matched compositor commit. Inspect the actual visual and checked pixel
before accepting a match. More than one changed commit in the interval
is unresolved. The latest quiet frame can include unrelated shell work.
For example, in the initial installed-shell trace on December 17,
input 212341860463597 through 212341967609000 was ambiguous. Surface
38 identified commit 13 on submission 42 at 212341867616000, a 7.152 ms
response. Using the last flip would have reported 107.145 ms.

- Group `nucleus_commit_audit` by commits, accepts, completions, flips
  and discards. A shown frame has counts `1, 1, 1, 1, 0`. Inspect
  partial groups at trace boundaries and retirement. A missing generation
  splits older commit records from their receipts. Keep those gaps visible.
  Cursor updates and rejected attempts consume IDs, so gaps in submission
  numbers alone do not establish frame loss.
- Inspect `nucleus_image_audit` for independent image records. Group by
  `records` and `status`, including missing records at shutdown. Positive
  `delivery_delta_ns` means the observation arrived after completion.
  Compare `begun` and `raster` in the same GPU clock domain. Only
  status 1 supplies `projected_ns` in monotonic time. Its `error_ns`
  covers clock calibration. Check status 2 for missing starts, 3 for
  unsupported configurations, 4 for apply failures, 5 for raster
  mismatch and 6 for clock rejection. Count `display.image` records
  without a matching flip separately in `nucleus_events`.
- Join `nucleus_frames` and `nucleus_image_audit` on `upid`, `output`,
  `generation` and `submission`. For projected feedback compare
  `reported_flip_ns` to `projected_ns`. Require `feedback_ns`, sampled
  immediately before desktop dispatch, to reach at least
  `projected_ns + error_ns`. Count missing dispatch samples separately.
  This checks compositor dispatch, not when the client reads the event.
  Separate composed frames (`direct=0`), uncovered client buffers
  (`direct=1, covered=0`) and clients under an overlay (`covered=1`).
  Older traces lack the overlay field. Do not infer an uncovered plane
  from `direct` alone.
- Inspect `nucleus_feedback` for the split between display and desktop.
  Require one offer per submission. `display_delay_ns` runs from usable
  presentation time to the instant before the display posts its answer.
  `handoff_ns` runs from there to desktop dispatch, including queue
  admission and wakeup. The display writes its markers after posting.
  Join by identity even if the dispatch slice precedes the offer slice.
  For a slow handoff compare `runtime.input_read` and
  `runtime.render_answers` inside `runtime.completion_drain` with the
  same thread's `thread_state` intervals. Separate device removal at
  fixture teardown from the measured interactions. For a slow display
  compare image arrival, marker duration and CPU samples. Check long
  gaps against a recording without the `linux.perf` data source before
  attributing them to the display driver.
- Inspect `nucleus_refresh` for DRM frame completions. Join the
  `display.flip` event to the desktop by process, binding and submission.
  Cursor-only events stay in `nucleus_events` with `cursor_only=1`
  and their binding's flip order. A cursor start precedes the ioctl.
  Frame acceptance follows it. Compare `raw_ns` to `received_ns`
  directly only when `monotonic=1`. The `timing` column explains why
  an ordinary completion needed receipt time. The image result can
  still supply presentation timing. Only `receipt_only=1` in
  `nucleus_frames` marks approximate feedback excluded from latency.
- Read `phase_source` and `phase_age_ns` at target selection separately
  from `evidence` at completion. The former names what dated the refresh
  the target was predicted from: a frame, a commit of the cursor plane
  alone, or nothing, where the frame started at once. The latter names
  what told when the frame appeared: the driver's image observation, a
  counted or uncounted event, or only its receipt. A `timing` of
  `refresh before` dates the refresh before the one that shows the frame,
  as the enhanced NVIDIA path does. On stock NVIDIA, `completion only`
  excludes every raw date and count from prediction and measurement.
  Positive `target_error_ns`
  means the frame appeared after the target. A small error against an
  event alone does not establish visible latency. Report missing references
  separately using the [refresh comparison](native-render-qualification.md#physical-refresh-comparison).
- Join `nucleus_frames`, `nucleus_views`, `nucleus_stages`, `nucleus_gpu`
  and `nucleus_transfers` by process (`upid`), output, generation and
  submission. Keep the one-to-many views separate when counting frames.
  A commit without a new attachment need not have a use. The use ends
  before the last concurrent use sends `wl_buffer.release`. A destroyed
  resource need never receive that event. Acquire presence does not
  establish when the fence signaled. Join `nucleus_imports` by `upid`
  and use. Count the probe once per storage identity. The first
  observed import need not be the first actual use in a partial trace.
- Start from `nucleus_attempts` to follow a frame in any process that
  renders. Each row is one attempt to show a scene revision on an output,
  by process, `renderer` and `attempt`. `ending` says what became of it:
  `accepted`, `unchanged`, `blocked`, `refused`, `withdrawn` or what
  failed. `submitted` says what its submission rests on. An attempt
  reports its submission once, and its end names that submission again or
  says that it made none:

  | `submitted` | Reports |
  | --- | --- |
  | `once` | One submission, which nothing contradicts |
  | `none` | The end says it submitted nothing, as for a client's own buffer |
  | `missing` | The end names a submission the recording lacks |
  | `ambiguous` | Several submissions, one that several attempts claim, or an end that names another |
  | `unresolved` | No submission, and no single end to say why |

  Only `once` fills `context` and `serial`, which join every other report
  of the submission. `nucleus_claims` keeps each reported claim with the
  counts that make it ambiguous. `device` says apart from that whether the
  GPU's work was seen to finish. `unobserved` work lost its context first.
  `unresolved` means that the recording lacks the one report that would
  tell, so never count it as a success.
- Join an application's attempts to `nucleus_surface_receipts` by `upid`,
  `context` and `serial` for the buffer use, the outcome of its surface
  commit and the presentation feedback. `presented_ns` and `target_ns`
  are on the compositor's presentation clock, never the recording's.
  Feedback that can no longer arrive reads `unobserved`. An application's
  outputs are its own surfaces and match no output of the compositor.
- `nucleus_compositions` includes every reported composition, even if its
  offer never reached a display. The process, renderer context and serial
  identify it. Follow its Perfetto flow from `renderer.composition` to
  `renderer.presented`, or in an application to `wayland.surface.feedback`.
  The report dates the renderer's observation. The display owns the
  presentation timestamp. Use the inspector from the recording revision
  for earlier traces.
- `nucleus_stages` groups counters by their enclosing compositor output
  request or Linux application's `window-client.renderer.frame`. Join
  an application by `upid`, `context` and `serial`. Its desktop request
  and submission fields stay null. `direct_target` says whether the
  renderer drew straight into its target. `direct` belongs to the
  desktop and says whether a client's buffer reached scanout directly.
- In `nucleus_stages`, `compiled_pipelines` counts pipelines the frame
  waited for, including both the painter and the composer. Check first
  use separately from motion. For timed native Vulkan frames
  `queue_call_ns` is the elapsed host time in the composer's
  `vkQueueSubmit2` binding, inside `submit_ns`. The rest of `submit_ns`
  splits into `submission_resolve_ns` for finding images and pipelines,
  `submission_retire_ns` for finding a free slot, `submission_write_ns`
  for its records and pixels, `submission_encode_ns` for its commands and
  unnamed bookkeeping. The painter's submission is in `frame_snap_ns`.
  In applications the same counters are under `swift.renderer.frame`.
  An absent sample means unmeasured.
- For `nucleus_gpu`, require one `renderer.presented` on the process,
  output, generation, submission and composition serial. The GPU time
  comes from the submission's own `renderer.frame.completed`, so a
  frame whose `flip_ns` remains unknown can have one. Under the native
  renderer it adds the paintings Graphite submitted for the frame to the
  frame itself, each counted once, and is absent if either is. Keep the
  renderer's offer separate from the display thread's later receipt of
  the offer. `fence_after_submit_ns` is signed relative to KMS acceptance,
  which can follow the fence. `fence_after_offer_ns` starts at the renderer
  offer. The GPU may have started earlier. Subtracting the whole GPU
  duration leaves a lower bound on time outside that span
  (`outside_gpu_min_ns`). Zero proves no upper bound. Separate queue
  delay from notification latency only with independent start and end
  evidence. Never place an inferred GPU interval against a fence signal.
- Use `nucleus_render_fences` for composed submissions. A candidate needs
  one fence created on the rendering thread inside the exporting request
  and a unique initialization and signal for its kernel context and
  sequence. Check the timeline and compare `signal_ns` with the exported
  sync file's `render_complete_ns`. Check for trace loss and missing
  coverage. A tracepoint supplies no file identity. The display thread's
  `display.fence_deadline` span brackets its request. Only one hint for
  the accepted offer qualifies. Compare `hint_end_ns` with the signal
  and `deadline_ns`. A successful `ioctl_ok` says only that the kernel
  accepted the request. Check the fence owner's deadline operation.
- Request `--trace-passes` to inspect actual Vulkan passes. Each
  `renderer.vulkan.pass` carries its context, recording, submission serial,
  one-based pass index, resource, extent and elapsed nanoseconds in one instant.
  `reported_ns` dates the observation. Keep durations off the CPU timeline.
  Join `nucleus_passes` to `nucleus_attempts` or `nucleus_gpu` on `upid`,
  `context` and `serial`. `output`, `generation` and `submission` are the
  display's and stay null without its receipt. Order by `pass`. Check
  `nucleus_pass_reports` for incomplete, inconsistent or duplicate sets
  excluded from the join. More than 64 passes in a submission or eight
  occupied timing slots suppress the set. Copies and barriers may sit
  outside every pass. The native renderer's passes have no `recording` and
  follow those of the paintings that Graphite drew for the frame. Between
  the two, the frame has the painted images ready to be sampled.
  `nucleus_handoffs.handoff_ns` is what that took. It is part of
  `gpu_ns` and of no pass.
- Read `nucleus_passes.attachment` for the Vulkan destination.
  `renderer.attachments` binds surface IDs to `composition`, `target`,
  `pointer_blend`, `retained` and `filtered`, the half size that an output
  keeps for its materials, for the submission. The inspector joins
  `nucleus_attachments` by process, context, serial and resource. The
  native renderer numbers its images apart from Graphite's surfaces, so a
  painting's pass before a native frame takes no role. A
  surface can change roles. A missing or ambiguous match leaves the
  attachment null and preserves the pass. A binding alone proves no
  write. A cache hit can sample the retained image without rendering to it.
- RenderDoc and Nsight fixtures enable Vulkan debug labels without
  requesting timestamp queries. Inspect the commands inside each
  `Nucleus context=… recording=… serial=… pass=…` region. Serial zero
  identifies work without a submission receipt. The label includes the
  destination and process-local surface number. `unknown` with resource
  zero covers unbound images including backend scratch. Use attachment contents
  and dependencies to establish what a pass drew. Graphite can split or
  merge planned work. Dimensions and order alone cannot identify its role.
  Compare workloads across captures, never IDs from different processes.
- Read a frame's graph in its `nucleus_stages` row. `damage_pixels`,
  `damage_rects` and `full_damage` are what it repaired,
  `drawn_operations` what the walk back from the repair kept,
  `paint_requests` and `unique_textures` what those
  operations read, `passes` the passes that composed the frame and took it
  to its target and copies, and `intermediate_bytes` the logical bytes
  of what is set aside for that recording alone: the smaller images that
  materials blur through, counted once however many use them, the
  whole image a pointer is blended in and each image a copy is read back
  from. Use RenderDoc to count actual image copies. A covered client can
  still draw an overlay. Check `direct` and `covered` before requiring
  compositor GPU times.
- Compare `clear_pixels` with `damage_pixels` to identify explicit
  initialization. `draw_pixels` sums the rectangular footprints of
  retained draws inside their planned clips. `skipped_draw_pixels`
  counts the area omitted by tightening those clips beyond the repair.
  Each draw counts separately. Both exclude removed operations and
  backdrop passes. Neither measures fragment invocations or bandwidth.
  Masks and Graphite's own culling can change actual work.
  `shadow_pixels` are those of `draw_pixels` whose shadow is worked out one
  by one. It leaves out the flat middle of a large shadow.
- For a retained group, `group_read_pixels` counts the pixels taken from it
  and `group_write_pixels` those drawn into it first, which can be more
  where a filter samples them. A zero write means
  all requested pixels were available. A missing pair means no group
  was reported. `group_bytes` is the logical size of the selected image.
  Draw and clear counts include materialization and foreground. Count
  the replacement separately. Use hardware counters to measure traffic.
- Inspect request attempts even without an accepted frame. The renderer
  draws a frame, the display commits it and the desktop accepts it in three
  separate intervals, so `nucleus_stages` joins them by request
  (`frame_request`), never by time. `dispatch_ns` is drawing alone and
  `atomic_commit_ns` the display's `display.commit` slice. Traces recorded
  before December 20, 2026 hold the commit inside the drawing. An attempt
  is the renderer's outcome: an `offered` frame without a submission is one
  the display refused. A refused client buffer has its request drawn twice,
  and only the last drawing carries the submission.
  Prepared age starts with a built plan. Join `nucleus_dispatch_cost`
  on `request_id` only with full scheduler coverage. Separate blocked
  and runnable time. Use sampled stacks to identify a particular wait.
  Inspect `nucleus_request_spans` and producer counters without adding
  nested intervals. The desktop, the display and the renderer record at the
  same time, so a counter belongs to the interval open on the thread that
  wrote it. Record with raw scheduler and mark events, which carry the
  thread.
- Check dropped events, unmatched submissions, discarded frames and
  signed margins before computing tails. `nucleus_deadlines` names
  the first observed boundary past the target, separately from flip
  error. A ready frame can still miss a flip. In both native sessions and
  all three resource replays, the first virtual modeset reported a flip
  before submission. Preserve `reported_flip_ns` and the terminal event.
  Exclude these timestamps from latency and response queries. A direct flip carries no
  composition sample. A missing timestamp remains unknown. A logical
  copy or conversion records intent. Measure traffic independently.
  Trace storage is bounded by the system trace buffers. Preserve only
  numeric identities and closed renderer labels in frame markers.

Use `nucleus_render_controls` for composed frames. Its first boundary
comes from `nucleus_deadlines`. Acceptance, readiness and budget are
offsets from the scene timestamp. The signed acquire offset starts at
atomic acceptance. Check the [frame attribution controls](native-render-qualification.md#frame-attribution-controls)
before interpreting a producer, acquire or GPU overrun.

On December 17, 2026, Swift 6.4.4 on a shared RTX 4090 desktop with
virtual KMS and driver 620.73.04 produced the following controls.
These traces establish attribution on this host. They do not establish
physical scanout, isolated power or a regression budget.

**Native response.** In trace 072942 UTC, the native app alternated red
and blue under the silent Swift fixture and the installed shell. Each
had 23 correct center samples and 23 unique first responses. The fixture
now alternates RGB 3d3633 and 33363d, which do not flash on a physical
display. Require each within one code value per channel, including the
shader draw. All 107
accepted frames flipped. No trace data loss was reported. Perf skipped
18 samples. Values below are milliseconds, fixture then installed.

| Input | Observation |
| --- | --- |
| 2, slow handler | Handler 500.123 / 500.084. Handler end to commit 0.813 / 0.801. Commit to flip 7.717 / 12.341. |
| 3, first effect | Handler end to commit 18.170 / 9.382. CPU effect compilation occupied only 0.036 / 0.034. The nested Vulkan pipeline cache lookup or compilation occupied 17.014 / 8.266. |
| 4, delayed replacement | Input to flip 13.976 / 14.622. Final buffer release followed that flip by 669.454 / 668.335. The next buffer released after 153.278 / 153.656. |
| 4–23, warm response | Nearest-rank p50 / p95 / worst 11.685 / 19.343 / 20.085 and 8.761 / 14.622 / 16.061. At this count p99 equals worst. |

For all 46 responses, exactly one client window-scene publication
completed before client frame recording. Use its end as the existing
snapshot boundary. The compositor submit marker is acceptance by KMS.
All intervals below use the same 20 warm inputs per output, in ms.
p99 equals the maximum. Add only adjacent stages for an individual
sample. Quantiles need not add.

| Stage | Silent p50 / p95 / worst | Installed p50 / p95 / worst |
| --- | --- | --- |
| Input to handler | 0.236 / 0.296 / 0.315 | 0.196 / 0.226 / 0.323 |
| Handler to snapshot | 0.134 / 0.191 / 0.200 | 0.133 / 0.180 / 0.189 |
| Snapshot to submit | 1.561 / 8.498 / 9.886 | 1.221 / 3.944 / 5.305 |
| Of which snapshot to client commit | 0.512 / 0.754 / 0.816 | 0.520 / 0.668 / 0.770 |
| Of which client commit to submit | 0.966 / 7.744 / 9.148 | 0.658 / 3.384 / 4.808 |
| Submit to flip | 9.441 / 10.651 / 10.659 | 7.134 / 10.333 / 10.374 |

Across each whole session, `nucleus_service_waits` reported peak
compositor actor resume delays of 2.657 / 1.223 ms and Wayland ready
delays of 2.173 / 1.904 ms. These are aggregate observations. A
specific key's ready time still requires an input-source timestamp.

The controlled hold postpones the replacement after presentation.
It measures retained use independently of the UI stall. It does not
simulate an unsignaled acquire fence or a pool exhausted by the GPU.

The December 20 020121 UTC virtual KMS replay matched all 46 center
samples to unique first flips with `nucleus_response` and visual zero.
`nucleus_client` resolved one publication for each. The 500 ms callback,
the first pipeline lookup or compile inside client recording and the
late release of the displayed fourth buffer remained distinguishable
under both shells. Perf skipped 18 samples with no reported trace loss.
Use this as a correlation check only.

**Native storage.** The 074959 UTC replay traced the two rotating
application buffers per session. Join the application's visual to
`nucleus_imports` through its use. The fixture session probed them
in 279 and 205 µs and the installed session in 359 and 208 µs.
Each session had 25 successful attachment imports, 13 on one buffer
and 12 on the other. The two first imports averaged 198 and 187 µs
per session. The 23 repeat calls per session had medians of 36.7 and
36.8 µs. These spans include the renderer's whole import request.
That build did not count Vulkan object creations, which
[client imports](#client-imports) now do. All 50 uses named an
acquire and retired, with 48 final buffer release events. Each session
ended without a recorded wire release for its last use. Do not assume
the client received an event during teardown. Across both sessions
three submissions passed target before acceptance and one was late at
the render fence. Two initial modeset timestamps were unresolved. Perf
skipped 20 samples and reported no trace loss.

**Foreground control.** In trace 072142 UTC all 500 full-image 4K
inputs matched flips with no target misses. Ten adjacent pairs of 25
inputs each on the same build give a first check on within-run noise.
Perf skipped 11 samples with no reported trace loss. Times are ms.

| Stage | p50 | p95 | p99 | Worst |
| --- | ---: | ---: | ---: | ---: |
| Injection to handler | 0.168 | 0.230 | 0.303 | 0.729 |
| Handler to compositor scene | 20.180 | 20.680 | 20.939 | 21.652 |
| Scene to submission | 0.680 | 0.869 | 1.309 | 2.520 |
| Submission to flip | 4.984 | 6.527 | 6.561 | 6.578 |
| Complete response | 26.231 | 26.402 | 26.458 | 28.792 |
| Output dispatch | 0.739 | 0.955 | 1.364 | 2.598 |
| Graphite GPU | 0.340 | 0.369 | 0.381 | 0.394 |

The largest paired p99 increase (25 samples per side) was 0.70% for response, 4.08% for
Graphite and 206% for dispatch. Short blocks amplify individual stalls.
Reject these as frozen allowances. Collect independent longer pairs
including untraced controls before moving ownership. Preserve the
[desktop protocol](#desktop-responsiveness) for sample counts, outliers
and memory. Use the native client query for snapshot timing. A SHM wire client has
no window-scene publication.

**Replaying the foreground pairs.** Repeat the keyed whole-image case of
`commitPhasesOnTheOwnDisplay` three times with `--repeat 3`, then again
without `--trace`. Keep three warmups per iteration and compare side 1 to
side 0 of the same numbered pair. Take each side's median p99 across
iterations, then the nonnegative nearest-rank p95 of the relative
increases. At 25 samples per side p99 still equals the largest sample.
The records below come from ten pairs on a virtual display.

The 074604 UTC trace on December 17 had 1,500 responses. Sample 620
in injection order took 42.844 ms. Its handler received input in
0.175 ms and the client committed 6.266 ms later. KMS accepted the
frame 4.224 ms before target. The render fence signaled 6.470 µs
after target and the image missed one refresh. Preserve this outlier
in the submitted population. The 33,177,600 byte transfer took
2.593 ms, Graphite took 0.382 ms and dispatch occupied 1.791 ms.
The trace cannot assign the entire delay to any one operation.
All 1,500 inputs matched traced flips with complete dispatch scheduler
coverage. Perf skipped 37 samples and reported no trace loss.
The untraced run at 074739 UTC had one
miss with the fence 0.874 ms late. It had 1,501 presentations for
1,500 inputs, including one extra flip outside the matched inputs.

| Condition | Injection to response p50 / p95 / p99 / worst, ms | Injection to handler p50 / p95 / p99 / worst, ms | Compositor CPU seconds per run | Peak RSS KiB per run |
| --- | --- | --- | --- | --- |
| Traced | 26.120 / 26.351 / 26.405 / 42.844 | 0.172 / 0.245 / 0.300 / 2.378 | 5.391 / 5.411 / 5.414 | 618724 / 618528 / 618712 |
| Untraced | 25.979 / 26.418 / 26.524 / 37.531 | 0.195 / 0.320 / 0.412 / 1.155 | 5.298 / 5.273 / 4.560 | 618308 / 618876 / 618512 |

The median response difference was +0.141 ms and the difference
between median process CPU totals was +0.139 seconds. Sequential
runs on a shared desktop cannot isolate the cost of tracing.
The paired upper bounds were 0.20% and 0.81% for total response but
9.54% and 109.07% for input. The traced upper bounds were 1.25% for
Graphite, 29.01% for prepared age and 126.39% for dispatch. Preserve
these measurements as diagnostics. Longer independent pairs under
controlled load are required to freeze stable limits.

**Retained tree.** Run `benchmark.core.linux-x86_64` and compare the
`one_leaf` and `reparent` phases of sparse transaction validation,
excluding construction. On December 17 the 1,000 and 10,000 layer
controls passed identical visit and probe ceilings. Median one-leaf
changes took 1.336 and 3.422 µs. Moving that child to a sibling took
1.817 and 10.559 µs. The three iterations per size in run 073637 UTC
are a structural check. Repeat with more samples before attributing
the difference to sibling-list traversal.

### Physical window transition control

Run the [seat fixture](../../integration-tests/session/Tests/SessionIntegrationTests/WaylandDeliveryTests.swift)
on the display GPU. Keep the normal clock policy. Record the physical
mode, GPU placement, driver, concurrent activity and clocks. Run once
without tracing and once with it to check the measurement path before
collecting [same-build pairs](#acceptance-and-reporting).

```sh
collider test session-seat.linux-x86_64 --filter windowTransitionsAfterIdle
collider test session-seat.linux-x86_64 --trace --filter windowTransitionsAfterIdle
```

Follow the [open and disconnect order](native-render-qualification.md#window-texture-lifetime-during-clock-changes).
The 4K background updates a progress strip before each eight-second
idle interval. Each 480×300 foreground window uses a fresh connection.
Both runs watch output events. The fixture checks the event count
against the output counters, matches opening feedback to the first flip
and checks window presence after each action. The observation ends
one second after opening feedback or disconnect.

Each `Transition frame` row carries the step and a JSON presentation.
Within the session match the output, `composition.generation` and
`composition.submission`. The path distinguishes composed, covered and
direct primaries. The clock scores `onTime` and `missed` only on the
original fixed grid. Count `unscored` images and `receipt` events separately.
For a receipt, `presentationNanoseconds` holds the event time and visibility
remains unknown. Optional fields are absent when unavailable. All times
are monotonic ns. Check the scored miss count against the output delta.
Group by step within a session. Use `start` for connection setup or
disconnect, `commit` for the client's first buffer send and `trigger`
for the start of the optional input lead. Use the [inspector](#frame-inspector)
with the binding, first and last submission and primary count.

```sql
SELECT * FROM nucleus_transition($output,$generation,$first,$last,$count)
ORDER BY submission;
```

Require one matching process and compare every key, outcome, flip and
ready margin with the log. `missed_deadline` is null for older traces and
unscored submissions. Missing rows, different timestamps or incomplete
dispatch coverage leave the corresponding measurement unresolved.
Match measured graphics and memory clocks to the trigger and the
first two flips. Use GPU timestamps to judge execution. Historical
runs with a privileged floor are separate controls. Recollect the
baseline on automatic clocks before comparing execution owners.

**Diagnostic.** The traced run and 015657 UTC untraced control used
the RTX 4090 for rendering and native scanout at 3840×2160 fixed
120 Hz on driver 620.73.04 with the installed shell. At 250 ms sampling
the two seconds preceding each trigger showed 210/405 MHz, at most 1%
GPU use and zero decoder use. All 646 traced flips and margins matched
the watch, with GPU durations and full dispatch scheduler coverage.
Perf skipped 12 samples with no reported trace loss. The control
recorded 645 flips. Compositor lifetime CPU and peak RSS were 1.736 s
and 416,052 KiB traced, 2.020 s and 414,524 KiB untraced.

Each row covers three actions. Times are ranges in ms from action to
flip. Count intervals over 12.5 ms within each action, excluding the
interval into its first flip.

| Run | Action | First flip | Second flip | Late ready / frames | Long intervals |
| --- | --- | ---: | ---: | ---: | ---: |
| Traced | Cold open | 32.32–56.94 | 40.20–65.25 | 3/155 | 0/152 |
| Traced | Cold close | 32.03–32.14 | 65.46–82.02 | 3/152 | 3/149 |
| Traced | Advance open | 7.00–15.37 | 15.33–23.74 | 0/168 | 0/165 |
| Traced | Advance close | 5.28–6.94 | 13.61–15.28 | 0/171 | 0/168 |
| Untraced | Cold open | 24.56–63.25 | 41.00–71.71 | 7/154 | 3/151 |
| Untraced | Cold close | 29.80–48.12 | 63.05–81.36 | 3/152 | 3/149 |
| Untraced | Advance open | 4.23–13.01 | 12.56–21.33 | 0/168 | 0/165 |
| Untraced | Advance close | 5.19–14.82 | 13.45–23.14 | 0/171 | 0/168 |

Every cold first frame missed readiness. With advance input the
service logged both floors set 209–216 ms before the action. The
compositor read the reply 0.15–2.06 ms after the action began. Using
the read as the wake time would hide the lead. Keep the two sessions
as diagnostics. Neither establishes tracing cost or a noise allowance.
Disconnect bounds the first output response. Verifying the departing
snapshot's first changed pixels still requires a matched visual run.

#### Across the request contract

Does settling frames by [request](../architecture/bitmeadow-runtime-architecture.md#frame-requests)
cost anything on a display? The December 20 runs at 062542 and 062742 UTC
ran the open and close control on commit `2cab6358c`, the last before the
contract, and on the contract. Both used the RTX 4090 at fixed 3840×2160
120 Hz with driver 620.73.04, tracing and automatic clocks, at 405 MHz
memory. Times are in ms, median / 95th percentile. First flips are ranges
from the first buffer send when opening and from disconnect when closing.

| | Before | After |
| --- | ---: | ---: |
| Frames | 674 | 673 |
| Composition start to display commit | 0.517 / 0.775 | 0.520 / 0.827 |
| Composition start to ready | 1.449 / 1.870 | 1.493 / 1.978 |
| First flip, open | 7.87–15.71 | 7.82–15.23 |
| First flip, close | 7.00–7.55 | 6.78–15.74 |
| Ready after target | 9 | 10 |
| Intervals over 12.5 ms | 0 | 3 |

The contract adds no measurable cost per frame. The three long intervals
come from a [late reactor handoff](native-render-qualification.md#reactor-resume-after-idle)
that earlier traces also show. The 065556 UTC run repeated the control
once the main thread waited for events itself. Its 672 frames had no long
interval, ten frames ready after target, and medians of 0.525 and
1.484 ms. One run on each side sets no noise allowance. The raw log and
trace of the run before the contract were not kept, so repeat that side
to analyze it further.

#### Resident window drag

Keep the 480×300 client mapped over the progress window. Use a flat
pointer curve and send 30 horizontal moves of four units at nominal
16 ms intervals. Move right after idle and back after a separate idle
with the Shift lead. Zero commit denotes no new foreground buffer.

```sh
collider test session-kms.linux-x86_64 --filter residentDragPreservesContent
collider test session-seat.linux-x86_64 --trace --filter residentDragAfterIdle
```

Match all events to the output counters and split cursor-only flips
from compositions using the binding's display path. Use only compositions
in `nucleus_transition`. The initial watch timed out waiting for the last
flip. Its 1 ms sampling interval could omit closely spaced flips. The
repeat requested 1 ns resolution. Virtual KMS verified settled content,
dimensions and exposed background in both directions.

**Partial occlusion.** Run `20261226T235120.790Z-2171335561` used the
RTX 4090 for rendering and scanout at fixed 3840×2160 120 Hz. The driver
controlled clocks, with P8 at 285/405 MHz before takeover and the state
monitor override still set. Chrome and a terminal were open. Both samplers
were off and pass timing was enabled. Add `--trace-passes` to reproduce
that capture. Match each composed presentation in the log to its observed flip
and join stages and GPU results on process, output, generation and submission.

All 30 moves in each direction had a matched presentation and GPU
sample. Every frame repaired and cleared 270,592 pixels. Its remaining
draws covered 446,836 pixels, omitting 409,452 of the 856,288 pixels
inside their original repair clips (47.8%). These sums count overlapping
footprints separately. The clear remains because the first draw needs
a texture. Virtual KMS also verified both directions with this planner.

| Drag | GPU p50 (ms) | GPU p95 (ms) | Ready after target | Presented over half a refresh late |
| --- | ---: | ---: | ---: | ---: |
| Right | 0.325 | 0.336 | 1 | 2 |
| Left after Shift | 0.325 | 0.330 | 0 | 1 |

The first frame in each direction presented 18.963 and 6.623 ms past
target respectively. The twelfth frame moving right was ready 76 µs
before target and appeared one refresh late. This single run establishes
planned coverage. A GPU time comparison needs the same workload with
matching clock policy and instrumentation. The older run below used
different clocks and color conversion.

The December 20 050323 UTC physical trace used the RTX 4090 for rendering
and native scanout at fixed 3840×2160 120 Hz with driver 620.73.04,
shader conversion and the former performance lease. Both triggers followed two
seconds sampled at 250 ms with 210/405 MHz and zero GPU and decoder use.
The service applied 900/5001 MHz floors for both actions. The trace
matched all 61 composed flips and ready margins with GPU timestamps and
dispatch coverage. Perf skipped nine samples with no reported data loss.
Upload counts and staged bytes stayed constant within each drag.

Times are ms. Measure composed flips from the button press request.

| Drag | Composed | Cursor only | First flip | Second flip | First GPU | Minimum ready margin | Longest composed interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Right after idle | 31 | 29 | 6.18 | 14.50 | 2.83 | 1.49 | 24.60 |
| Left with lead | 30 | 29 | 5.00 | 21.66 | 0.14 | 4.71 | 16.68 |

The 24.60 ms interval spanned 15.31 ms before the next move was sent.
Composition began 2.80 ms after that send and used 0.105 ms of GPU
time. Readiness met the selected target. Direction and input lead
changed together. Do not infer a lease effect or identify the first
changed pixel from this control. Match displayed geometry per sample
and repeat each direction under both leads before comparing them.

**Automatic clocks after service removal.** The December 20 050938 UTC
repeat used the same physical output, device, mode, driver and shader.
Both triggers followed two seconds with zero sampled GPU and decoder
use. All 250 ms clock samples during both drags read 210/405 MHz. The
trace matched all 61 composed flips and margins with GPU timestamps
and dispatch coverage. Perf skipped 13 samples with no reported data
loss.

| Drag | Composed | Cursor only | First flip | Second flip | First GPU | Minimum ready margin | Longest composed interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Right after idle | 31 | 29 | 6.87 | 15.64 | 2.88 | 1.76 | 17.78 |
| Left with lead | 30 | 28 | 6.84 | 23.63 | 1.92 | 0.97 | 25.57 |

Every composition was ready by its selected target. Of the 25.57 ms
interval, 11.42 ms elapsed before the next move was sent. Composition
started 3.07 ms after that send. The frame was ready 0.97 ms before
target and flipped 5.73 ms after target. Check displayed geometry
before assigning a visual response to that move. This single trial
leaves cold tiling, sustained updates, power and paired limits open.

#### Drag over a retained stack

The [panel drag](../../integration-tests/session/Tests/SessionIntegrationTests/WindowTurnoverTests.swift)
moves a translucent window 120 units over a translucent panel and back,
two units every 16 ms. The repairs of a 480×300 window are too small to
keep an image of what lies beneath it. Those of a 1600×1000 window are
not. The way back covers only pixels the image already holds. A second test
drags the large window over two windows that stand still. A third,
`residentDragAlongTitleBar`, slides opaque windows along the title bar of a
still one.

```sh
collider test session-seat.linux-x86_64 --trace --trace-passes --trace-gpu-state --filter residentDrag
```

Join `nucleus_stages` with `nucleus_gpu` and split its frames by
`group_read_pixels` and `group_write_pixels`. Compare drags only at equal
clocks. The first ones after a session starts still run at boost.

**What an image spares.** Two runs on December 27 chose the
[retention limit](../../frameworks/rendering/Sources/FrameExecution/ImageStorage.swift).
The RTX 4090 rendered and scanned out at fixed 3840×2160 120 Hz with
driver 620.85.02, automatic clocks and an 8-bit composition. Chrome and a
terminal were open. A temporary switch turned the image off in every
other window of two seconds, so both sides shared one session. Every drag
below read 210/405 MHz throughout.

The 073948 UTC run swept both window sizes over one to four panels,
dragging 64 steps into new pixels and swaying 64 steps over held ones.
Times are median GPU µs of 64 frames. Each 95th percentile lay within
50 µs of its median.

| Window | Panels | Drawn whole | Image, new pixels | Image, held pixels |
| --- | ---: | ---: | ---: | ---: |
| 480×300 | 1 | 357–358 | Boosted | 331 |
| 480×300 | 2 | 374–375 | 368 | 330 |
| 480×300 | 4 | 413–414 | 370 | 330 |
| 1600×1000 | 1 | 740–744 | 608 | 570 |
| 1600×1000 | 2 | 867–871 | 607 | 569 |
| 1600×1000 | 4 | 1340–1357 | 609 | 569 |

The cost with an image does not depend on how much lies beneath. Adding
to it takes a render pass of its own, about 40 µs even for a strip two
pixels wide. In the 073233 UTC run an opaque 480×300 window, which hides
most of what it covers, lost 16 and 4 µs over one and two panels and
gained 19 and 65 µs over four and eight. An image therefore pays once it
spares a frame about a million pixels beyond the copy it is read with.
That is the limit. A multiple of the repair is the wrong measure: it
refuses the large window over one panel, which gains 18%. These runs drew
with Graphite. The native renderer [keeps the limit](#still-glass-under-a-moving-title-bar)
and counts passes toward it.

The first frame with an image cost 0.1–0.6 ms more than one drawn whole
for the small window and up to 1.6 ms more for the large one. The large
window earned that back within three frames. Median recording time on the
CPU differed by less than 25 µs. The image takes 33 MB at this size, or
66 MB for a half-float composition. Drawing 4.1 million pixels again took
2.5 ms of GPU time, so what an output shows outlasts pauses in its use.

One GPU at its idle clock sets the limit. A slower one gains from smaller
repairs, which the limit leaves alone. Integrated GPUs, half-float
compositions, sustained boost and power are unmeasured, as is the cost of
drawing paintings again, which orders what gives way under
memory pressure. How often real desktops qualify is open as well.

**What the title bar filters.** On December 28 at `c59affe98`, on the same
display, the glass of a window samples what lies behind the window, and each
output keeps what was filtered. The 151834 UTC run gives the means of 60
steps of the shipping renderer, with its passes timed:

| Window | Drag | Filtered per step, at half size | Steps of the blur, GPU µs | Whole frame, GPU µs | Clock, MHz |
| --- | --- | ---: | ---: | ---: | ---: |
| 480×300 | New pixels | 1×22 | 18 | 68 | 2535 |
| 480×300 | Held pixels | None | 0 | 82 | 375–570 |
| 1600×1000 | New pixels | 1×22 | 152 | 708 | 210–240 |
| 1600×1000 | Held pixels | None | 0 | 411 | 210 |

Compare the times only within a row, as the clocks differ. At the idle clock
each of the five steps takes at least 22 µs however little it draws. Most of
the large window's frame draws the window itself.

**What still windows cost.** `residentDragOverWindows` drags the 1600×1000
window over two larger ones that stand still, each with the glass and the
buttons of its title bar. Two runs on December 28, on the same display with
Chrome, Firefox and a terminal open, differ in one rule. In the 161242 UTC run
the buttons of a title bar still ended the stack. In the 161547 UTC run the
image holds both windows. Means of 60 steps of the shipping renderer, with
its passes timed:

| Beneath the window | Drag | Stack ends at | Drawn, million pixels | GPU, thousand cycles |
| --- | --- | --- | ---: | ---: |
| Panel | New pixels | The window | 5.2 | 158 |
| Panel | Held pixels | The window | 5.2 | 86 |
| Two windows | New pixels | The first buttons | 11.0 | 325 |
| Two windows | New pixels | The window | 5.2 | 239 |
| Two windows | Held pixels | The first buttons | 11.0 | 133 |
| Two windows | Held pixels | The window | 5.2 | 93 |

A cycle is one of the graphics clock, whose reading nearest each step stands
for the whole step. Over the panel both runs agree within 2%. Over two
windows the clock moved between 480 and 2535 MHz where the pixels were new,
so those rows say less than the ones over held pixels, where it stayed
between 225 and 435 MHz. There the frame costs about the same whatever lies
beneath. Neither still window's glass was filtered again.

##### Still glass under a moving title bar

All materials of an output share one image of what they filtered. A title bar
that covers part of a still one takes the place of its samples there. Without
an image of the still window, every frame of the drag filters that window's
glass again.

The 232235 UTC run on December 28 dragged windows over two that stand still,
two units every 16 ms, with a temporary switch that turned the image off in
some drags. The native renderer drew on the RTX 4090, which scanned out
3840×2160 at 120 Hz with automatic clocks and an 8-bit composition. The load
average was 0.4. Means of steps 5 to 60 in GPU µs, nearly all at 210 MHz:

| Window | Path | Drawn whole | Image, new pixels | Image, held pixels |
| --- | --- | ---: | ---: | ---: |
| Opaque 480×300 | Along a title bar | 398–401 | 279 | 254 |
| Opaque 960×600 | Along a title bar | 608–613 | 336 | 310 |
| Translucent 480×300 | Along a title bar | 451–455 | 298 | 268 |
| Translucent 960×600 | Along a title bar | 782–788 | 385 | 355 |
| Opaque 480×300 | Over content | 124 | Not comparable | 123 |
| Opaque 960×600 | Over content | 172 | Not comparable | 167 |

The two drags left out also filtered the strip that their own title bar
revealed, which the drags drawn whole did not. A step of a filter costs
28–31 µs however little it draws, a million pixels about 21 µs, and adding to
the image 25–33 µs a frame. The first frame with an image cost up to 0.4 ms
more and earned that back within three.

Counted in pixels alone, neither opaque window along a title bar reached the
limit, though the image spares each of them 30–50% of its frame. So a pass
counts as a million pixels too. Only what every frame repeats counts: a
filter whose samples nothing overwrites is not needed again, and a clear blur
always is. The limit stays at one pass, which is about what adding to the
image costs.

The 232909 UTC run measured that rule with `residentDragAlongTitleBar`. Every
frame used the image. The 960×600 window took 335 µs over new pixels and 248
over held ones at 210 MHz. The 480×300 one ran at other clocks: over held
pixels it took 59 thousand cycles, against 84 thousand drawn whole.

**What the repair still grows by.** The planner knows nothing of what the
image holds, so a repair grows to filter the still glass again even where the
image has it finished. In a model of the planner with 8-pixel steps, sideways
drags over content never grow. A translucent title bar that slides along a
still one grows every frame: from 0.28 to 0.44–0.51 million pixels for a small
window at scale 1, and from about 2 to 2.2–2.3 million for a large one. Other
drags grow in 13–100% of their frames, usually by 1–25%. That is 5–10 µs of a
frame at the idle clock. No rule avoids it: the plan would have to count on
the image, which is optional and can be refused once the frame is planned.
Reopen this if a repair grows by several million pixels a frame.

#### Resize and turnover

The [resize and turnover fixture](../../integration-tests/session/Tests/SessionIntegrationTests/WindowTurnoverTests.swift)
uses the same output watch, idle interval and input lead. Run the
contrasting pixel markers only on virtual KMS. Use the physical output
for timing.

```sh
collider test session-kms.linux-x86_64 --filter replacementKeepsTheNewContentAndRevealsTheBackground
collider test session-seat.linux-x86_64 --trace --filter resizeAndTurnoverAfterIdle
```

Grow from 480×300 to 960×600, shrink back, then step by 120×75
to the larger size and back. Each step replaces the SHM pool and
buffer on one surface after release and waits for presentation feedback.
Finally map a fresh 480×300 client before disconnecting its predecessor.
Repeat with advance input. Match each `Transition frame` row to
`nucleus_frames` by output, generation and submission in one process.
Cross-check latch, KMS acceptance, readiness, target and
presentation. Count misses inside these steps separately from initial
mapping and the final window removal. The [full-output redraw](native-render-qualification.md#full-output-redraw-after-the-fixture-closes)
can dominate the session tail. Each `Window change` row gives width in
pixels and request, buffer send and feedback flip in monotonic ns.
Request to send includes wire ID recycling and painting for resize,
or connection setup and painting for replacement. The sweep measures
feedback-paced updates. It does not simulate a free-running drag.

On virtual KMS check the center and four edges after each size change
and exposed background after shrink and close. Hold the first slot of
a two-slot recording across client replacement. Check that its bytes
survive, the successor presents and recording continues after release.
This checks the recording ring's lifetime. Texture retirement and
eviction need separate evidence.

**Resize diagnostic.** December 20 at 022256 UTC used the same 4K
120 Hz RTX 4090, driver and native scanout as the open control. The
250 ms samples in the two seconds before each trigger showed 210/405 MHz
and zero GPU and decoder utilization. All 138 flips and ready margins
matched the trace with GPU durations and full dispatch coverage.
Perf skipped 13 samples with no reported trace loss. All 22 buffer
feedback timestamps matched the watch. Times are ms from action start
to output flip, one observation per cell. A single flip has no second
response. Replacement includes the overlapping open and departure.

| Action | First | Second | Last | Late ready / frames | Intervals over 12.5 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold grow | 23.83 | — | 23.83 | 1/1 | 0 |
| Cold shrink | 23.20 | — | 23.20 | 1/1 | 0 |
| Cold sweep | 23.56 | 48.56 | 198.55 | 3/8 | 6 |
| Cold replace | 57.16 | 65.49 | 540.49 | 1/59 | 0 |
| Advance grow | 7.23 | — | 7.23 | 0/1 | 0 |
| Advance shrink | 7.04 | — | 7.04 | 0/1 | 0 |
| Advance sweep | 7.04 | 15.37 | 65.39 | 0/8 | 0 |
| Advance replace | 7.00 | 15.34 | 490.36 | 0/59 | 0 |

Neither isolated cold resize requested a clock floor. The first three
cold sweep frames took 14.40–14.50 ms on the GPU. The request followed
the third submission. Between flips three and four (66.65 ms), the
dispatch thread spent 52.26 ms in uninterruptible sleep across two
`runtime.completion_drain` spans. The first 24.66 ms fell between
transfer completion and publication of flip three. The fourth buffer
send came 25.82 ms after flip three. Another 27.60 ms fell between
surface commit and application. The service reported both floors set
12.83 ms before flip four, which took 0.90 ms on the GPU.

Join each dispatch thread `D` interval to the next `thread_state` row
on the same `utid` at `ts + dur`. Read `waker_utid` from that runnable
row. The clock service woke nine waits totaling 51.69 ms and the
`nvidia-smi` monitor woke two totaling 0.58 ms. All 70 service samples
during acquisition included `nvidia_unlocked_ioctl`, `rpcRmApiControl_GSP`
and `kgspRecvPoll_IMPL`. Cold replacement also had 44.09 ms of waits
woken by the service. Neither isolated resize nor any advance action
showed these waits. With advance input the floors were set 200–211 ms
before each action.

The former client used a nonblocking socket. Its privileged service
set graphics and memory clocks synchronously in a separate process.
The evidence points to contention inside the driver. The blocking
function and individual clock call remain unresolved. Trace texture
retirement before flip delivery and staging allocation before worker
dispatch separately. Repeat without the polling monitor and in
independent pairs before setting allowances.

For a late submission, find the dispatch operation spanning the target.
Require the interval to fit between scene publication and acceptance
and exceed the whole budget. A nested producer may also exceed the
budget later. Keep those costs separate.

```sql
SELECT s.submission,z.name,z.dur,c.budget_ns
FROM nucleus_stages s JOIN nucleus_dispatch_windows w USING(request_id)
JOIN nucleus_frames f USING(upid,output,generation,submission)
JOIN nucleus_render_controls c USING(upid,output,generation,submission)
JOIN thread_track t ON t.utid=w.utid
JOIN slice z ON z.track_id=t.id AND z.ts>=w.ts AND z.ts+z.dur<=w.ts+w.dur
WHERE c.boundary='submit' AND c.budget_ns>0 AND z.dur>c.budget_ns
  AND z.ts>=f.scene AND z.ts+z.dur<=f.scene+c.accepted_ns
  AND z.ts<=f.target AND z.ts+z.dur>f.target
  AND (z.name='renderer.client_upload_batch' OR z.name GLOB '*VulkanAMDMemoryAllocator::*')
ORDER BY z.ts;
```

In the traced session, exclude background setup on submission 6.
On cold opens 60, 392 and 499 the upload batch crossed the target,
taking 11.88, 20.49 and 30.48 ms against 4.39, 3.51 and 8.22 ms.
On 60 the later producer work also exceeded the budget. The batch
alone cannot identify a driver call. On cold close 111 a Skia memory
free took 9.66 ms against 4.64 ms. Closes 446 and 552 reached acceptance
on time. `nucleus_render_controls` attributed both to GPU execution
at 16.72 and 16.97 ms against 8.20 and 8.23 ms.

#### Driver stall

The [driver stall fixture](../../integration-tests/session/Tests/SessionIntegrationTests/DriverStallTests.swift)
keeps the renderer's thread in the GPU's driver while a small client
strikes a key, asks for a reply and presents. Two other clients repaint
4K images. Each image of one is a row taller than the last, so every
commit needs new staging and an earlier one's is freed. The other reuses
its staging. Both show one unchanging gray in a fixed panel.

```sh
collider test session-kms.linux-x86_64 --filter DriverStallTests
collider test session-seat.linux-x86_64 --trace --filter DriverStallTests
```

The virtual run only checks that every key, request and frame is served.
On the physical output each `Driver stall` row compares 25 samples with the
load and 25 without it. A sample holds the key's delivery, the reply, commit
to flip and key to flip in ns. Require the [service budgets](../desktop/desktop-handoff-qualification.md#service-budgets)
in both. Load the fixture into the [ownership baseline](#render-ownership-baseline)
to compare the same work on one thread.

List what the desktop and the display waited for while the renderer
allocated, freed or uploaded. The first two zones are the desktop's:

```sql
CREATE PERFETTO TABLE zones AS
SELECT s.ts, s.dur, s.name, tt.utid
FROM slice s JOIN thread_track tt ON s.track_id=tt.id JOIN thread t USING(utid)
WHERE t.upid=(SELECT upid FROM thread WHERE name='nucleus-render') AND s.dur>0;
CREATE PERFETTO TABLE driver AS
SELECT ts, dur, name AS renderer FROM zones
WHERE name IN ('Wayland snapshot allocation','Wayland staging destruction',
               'renderer.client_upload_batch');
CREATE PERFETTO TABLE served AS
SELECT z.ts, z.dur, z.name AS zone, s.state, s.blocked_function, s.ts AS since, s.dur AS held
FROM thread_state s JOIN zones z USING(utid)
WHERE z.name IN ('runtime.completion_drain','runtime.render_turn','display.commit')
  AND s.ts<z.ts+z.dur AND z.ts<s.ts+s.dur;
SELECT zone, renderer, state, blocked_function, count(*) AS n, max(held) AS longest_ns
FROM served w JOIN driver d
  ON d.ts<min(w.ts+w.dur,since+held) AND max(w.ts,since)<d.ts+d.dur
GROUP BY 1,2,3,4 ORDER BY longest_ns DESC;
```

Require `Running` rows for each zone, which show that the work overlapped
at all. A sleep in a zone is a wait. Read its stack to name the driver's call
and the thread that held it up. A virtual display's commits never enter the
GPU's driver, so only the physical run can show one waiting.

The runs of December 20, 2026 used the RTX 4090 with driver 620.73.04 at
3840×2160 and 120 Hz, on automatic clocks beside the user's browser. The
fixture ran once untraced on `00ba8aa97` and once on `ac1bd41a1`, whose
renderer shares the desktop's thread. Each side has 500 samples:

| Under the load, ms | One thread, median / p99 / longest | Three threads |
| --- | --- | --- |
| Key delivery | 0.21 / 8.36 / 10.92 | 0.16 / 0.41 / 0.98 |
| Reply to a request | 0.06 / 6.68 / 8.40 | 0.03 / 0.20 / 0.31 |
| Commit to flip | 19.30 / 35.88 / 38.76 | 15.61 / 25.14 / 32.27 |
| Key to flip | 21.32 / 36.49 / 39.37 | 16.13 / 25.76 / 32.54 |

Without the load both builds deliver keys in 0.08 ms at the median, flip
8.0 ms after the commit and miss no deadline. Under it the three threads
presented 1,374 frames and missed 183 deadlines. The one thread presented
1,166 and missed 129. The renderer is as busy on either build, so a frame
still waits for its uploads.

The traced run of the three threads overlapped 1,007 allocations and as many
frees with input, requests and commits. No thread slept in the driver for
another: neither a desktop zone nor a `display.commit` holds a sleep. The
longest commit took 0.43 ms. Commits took 0.13 ms on average beside driver
work and 0.08 ms otherwise. On the one thread, allocation and drawing with
its uploads took 5.1 s of the desktop's time, up to 7.7 ms for one allocation.

#### Staging between frames

[Freeing staging between frames](../desktop/wayland/swift-wayland-architecture.md#returning-memory)
replaced freeing it only once every output was idle. Compare the two on
the physical display with the [driver stall](#driver-stall), which resizes
continuously under a full budget, and the [resize and turnover](#resize-and-turnover)
fixture. Run each traced, from a worktree at each policy's revision, and
count the frames the render thread started right after a free that was
still running when the desktop's turn began:

```sql
CREATE PERFETTO TABLE rz AS
SELECT s.ts, s.dur, s.name, t.name AS thread
FROM slice s JOIN thread_track tt ON s.track_id=tt.id JOIN thread t USING(utid)
WHERE s.name IN ('Wayland staging destruction','renderer.output_request','runtime.render_turn')
  AND s.dur>0;
CREATE PERFETTO TABLE frees AS SELECT ts, dur FROM rz WHERE name='Wayland staging destruction';
CREATE PERFETTO TABLE frames AS
SELECT ts, dur FROM rz WHERE name='renderer.output_request' AND thread='nucleus-render';
CREATE PERFETTO TABLE posted AS
SELECT f.ts AS frame_ts,
       (SELECT max(t.ts) FROM rz t WHERE t.name='runtime.render_turn' AND t.ts<=f.ts) AS turn_ts
FROM frames f;
SELECT count(*) AS frames, sum(p.frame_ts-p.turn_ts) AS waited_ns, max(p.frame_ts-p.turn_ts) AS longest_ns
FROM posted p JOIN frees fr
  ON fr.ts<p.frame_ts AND fr.ts+fr.dur>p.turn_ts AND fr.ts+fr.dur<=p.frame_ts;
```

The runs of December 20, 2026 used the RTX 4090 with driver 620.73.04 at
3840×2160 and 120 Hz, on automatic clocks beside a browser, terminals and
editors, with a load average near 2. Idle-only ran on `b38000823`, and
between frames on `4292b4428`. Each fixture ran once, traced, on each side.
Times are median / p99 / longest:

| Traced run | Idle-only | Between frames |
| --- | --- | --- |
| Driver stall: missed deadlines under the load | 282 of 1,397 | 302 of 1,367 |
| Driver stall: missed deadlines without it | 0 of 500 | 0 of 500 |
| Driver stall: key delivery under the load, ms | 0.21 / 0.40 / 0.50 | 0.20 / 0.38 / 0.47 |
| Driver stall: commit to flip under the load, ms | 17.86 / 32.38 / 39.22 | 18.75 / 30.99 / 32.75 |
| Driver stall: frees, longest | 1,007, 4.52 ms | 1,006, 4.74 ms |
| Driver stall: frames behind a free, waited, longest | 364, 550.8 ms, 3.20 ms | 295, 431.0 ms, 2.98 ms |
| Driver stall: display peak slots and bytes | 14, 399.8 MB | 14, 399.8 MB |
| Turnover: frames late for their target | 2 of 138 | 1 of 136 |
| Turnover: frames behind a free, longest | 1, 0.05 ms | 1, 1.04 ms |
| Turnover: display peak slots and bytes | 6, 72.8 MB | 6, 72.8 MB |

Storage peaks at the same budget under both. The [cache tests](../../bindings/wayland/Tests/WaylandServerTests/WaylandShmReuseTests.swift)
check that credit returns once the last reader lets go. The driver stall's
growing client keeps credit short, so both builds free nearly every slot
on the shortage path. Between frames, a client image being copied held
freeing back 4,748 times and the next frame 789 times. One run on each
side sets no noise allowance, so the 20 more missed deadlines under the
load are not a difference.

The turnover's late frames are the first frames of replacements, which
flipped before any free of their transition began. Freeing between frames
ran 8 frees during transitions and 2 at the end, each while the GPU still
had a frame to finish. Those 10 took 0.82 to 11.55 ms, 4.91 ms on average.
Idle-only ran 8 frees between transitions in 0.36 to 1.45 ms, and 3 at
the end in 1.19 to 12.41 ms. One free of 6.82 ms began when the longest
recent free was 4.95 ms. The next frame, posted while it ran, waited
1.04 ms and still presented at its target. In the driver stall, frees
cost about the same with the GPU busy and idle, 2.2 and 2.0 ms on average,
so GPU work alone does not explain the turnover's slower frees. Reopen
the policy if a late frame follows a free, or if frees between frames
keep costing several times their idle cost.

### Leaf line sweep

`publication/leaf-lines` varies fanout from 1 through 128, including
63, 64 and 65. Each timed phase runs 256 updates on an arranged row.
`first_N` and `last_N` alternate one width between 20 and 16 points
(one phase for a single child). `resize_N` sets equal grow and shrink
factors before timing and alternates available width between 12 and 24
points per child. Check the last origin after each phase and final width
after resize. Compare matching phase times across runs.

### View lifetime

Use `publication/view-lifetime-512` in `benchmark.core.linux-x86_64`
to separate empty view creation, style assignment, arranged list
attachment, layout, detachment and final release. Check for 512 members,
the last detached frame and immediate release through a weak first view.
On 512 separate views charge first use of menu, presentation, decoration,
palette, animation, transform, shadow, drag and drop. Reset interaction
storage between menu, drag and drop. Then measure the first accessibility
label, empty display, first painted display and display after style reset.
Verify painted content appears and clears. Report reset costs separately.
Compare individual phases when adding probes changes total work.
Keep [ranked view lifetimes](../frameworks/ui/native-layout-qualification.md#view-construction-and-retirement-on-linux)
on the original hierarchy and include final release.

Also measure 512 plain subclasses with settled geometry and paint.
Time their first scheduler pass, then release the array. Separately
measure 512 [property owners](../frameworks/ui/bitmeadow-ui-api-contract.md#automatic-observation)
that count their updates without reading a model. Flush each twice
and require exactly one update. Both groups release the first instance
synchronously.

On Linux CPU 6, compare the implicit registration on all subclasses
(`093e3ef7df09`), testing protocol conformance during initialization
(`cdaa2883b648`) and testing on the first property pass (`954f01f893e2`).
Each run used 101 samples. Values are p50/p99 in µs.

| Interval | All subclasses | Check at init | Check at first pass |
| --- | ---: | ---: | ---: |
| Construct plain cells | 36.9/44.0 | 49.4/52.0 | 36.2/40.7 |
| First scheduler pass | 450.2/475.3 | 37.7/44.9 | 63.7/69.7 |
| Release plain cells | 355.7/375.4 | 70.8/74.1 | 69.9/73.1 |
| First explicit updates | 380.7/401.1 | 380.2/491.2 | 377.6/407.3 |
| Release property owners | 354.7/381.3 | 354.0/374.9 | 351.8/385.9 |
| Initial row through drawing | 431.3/463.6 | 178.0/192.8 | 189.7/215.3 |

Run `23ffe4fdb400` repeated the first-pass check with the same binary.
Plain cells took 35.5/39.9 µs to construct, 62.2/70.1 µs in the
scheduler and 67.5/73.1 µs to release. The initial row through
drawing took 190.0/201.8 µs.

Check on the first pass. It preserves construction cost for every view,
including views measured or arranged before a property pass. The check
at initialization added about 12 µs per 512 views. It also skipped
the first property traversal of plain branches. Revisit this tradeoff
if that traversal dominates full settlement. Conforming views still pay
for cancellation even when their update reads no model.

### Property updates through drawing

Run [resource/view-passes](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/ResourceBenchmarks.swift)
in `benchmark.core.linux-x86_64`. One row observes a model. Arrange
256 subclasses that count layout and drawing calls. Settle once at
1,024 points. Write the model twice, immediately flush the row's
properties and settle at 1,280 points. Every cell must grow from four
to five points. Run a clean pass. Require two property updates on the
row and two layout and drawing calls per cell.

Each Linux CPU 6 run took 101 samples. Compare p50/p99 in µs for
three observed hooks (`0c13c0571c5d`) and
[observation in property updates](../frameworks/ui/bitmeadow-ui-api-contract.md#automatic-observation)
alone (`ec07a3316b18`, `ae74cb4bae60`).

| Interval | Three hooks | Property updates | Repeat |
| --- | ---: | ---: | ---: |
| Initial settlement | 840.8/881.9 | 403.8/454.1 | 401.6/421.8 |
| Writes through layout and drawing | 715.7/753.9 | 156.1/178.0 | 155.1/167.1 |
| Clean | 0.261/0.390 | 0.217/0.375 | 0.219/0.280 |

The queued invalidation inherited the writer's construction scope.
The [lifetime test](../../frameworks/ui/Tests/UITests/RetainedObservationTests.swift)
reproduced a live context after the view was gone. Without inheriting
the scope the context releases before the main actor yields. Median
live heap growth across an iteration fell from 83,232 bytes in the
intermediate single-hook run to 1,776 / 1,600 bytes. These measurements
cover CPU callbacks, without renderer submission or presentation.

### Sibling translations

Run `publication/sibling-translations` in `benchmark.core.linux-x86_64`.
Use plain views to isolate delivery without custom arrangement. Alternate
a 1.5-point first-child resize among 256 siblings, moving the last of
48 to index four, rotating 32 identities and wrapping 256 children at
15 versus 16 per line. Each scenario includes the reverse edit.

Compare 128 edits without reads, with four evenly spaced frame reads
per edit and with every frame read. Then time 64 alternating edits
including publication and checking every layer against its view.
Verify all reversed origins. Keep these controls separate from the
ranked fixtures with arrangement overrides. Use the arranged geometry
control for clean publication and snapshot counts.

#### Sibling acceptance

Run the four [accept-siblings workloads](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/SiblingAcceptanceBenchmarks.swift)
in the same Linux lane. On CPU 6, keys `434e8ee89bca` and `38bec144b02b`
each ran 101 samples. Each sample starts with a mount. For zero, four
and all frame reads, time mutation through arrangement, reads, publication,
lowering and render-model acceptance. Check the order, identities and
absolute frames in both models after every edit. Then publish a clean
pass and reverse the edit. Require six commits, no new or removed layers,
no clean commit and zero layers after teardown.

Each cell gives the two p50s in µs. The last three columns use all reads.
Consumption includes checking all layers against independent coordinates.

| Edit | No reads | Four reads | All reads | Consume | Clean | Reverse |
|---|---:|---:|---:|---:|---:|---:|
| First of 256 | 648/649 | 645/644 | 645/643 | 120/129 | 1.4/1.4 | 645/644 |
| Wrap | 616/616 | 610/610 | 611/611 | 120/129 | 1.4/1.4 | 610/611 |
| Bar reorder | 231/231 | 226/226 | 225/225 | 23/25 | 1.2/1.2 | 225/225 |
| Window rotation | 167/167 | 163/163 | 162/163 | 16/17 | 1.2/1.2 | 163/163 |

Test the representation separately on packed frames. Give both paths
the exact eligible indices, omitting the cost to retain, split or
invalidate a proof. The 255 translations in the first case form one
run. Copying absolute frames took 0.4 µs, proving the run 0.5 µs and
expanding it 0.2–0.3 µs. The 241 translations in wrap form 31 runs
and took 0.4, 1.2 and 0.3–0.4 µs respectively. Both order changes
invalidate the old interval. The four forward transactions still need
256, 242, 44 and 32 property updates. These are representation costs
on their own. No range implementation ran inside the timed publisher.

Keep the ordered batch. The consumer validates and applies an absolute
frame to each affected identity, so a retained offset would add proof
and expansion work. Revisit only if a consumer can use the range
directly while preserving independent clips, reads and animation targets.

### Arranged geometry

Widen one child by 1.5 points. This resizes that child and translates
the suffix. Compare suffixes of 1, 32 and 256 in rows of 256 and 1,024.
The `publication/arranged-first-256` row uses an in-memory sink.
Rows ending in `-apply` lower, validate and apply the same transactions
to a live render tree. Measure layout, first reads, changed publication
and layer consumption separately. Require stable layer identity, the
exact expected and committed frames, one full snapshot for the resize,
one translation per following sibling and one property update per
affected view. The clean pass must produce no snapshots, translations
or commits. Teardown must empty layer storage.

Run both lanes twice on an idle host. Choose a fresh run label per
observation. Only the measure action reads `NUCLEUS_BENCHMARK_RUN`.

```sh
lane=benchmark.core.linux-x86_64
NUCLEUS_BENCHMARK_RUN=base-a taskset --cpu-list 6 collider build "$lane" --results .nucleus/base-a.json --output "$lane:results=.nucleus/base-a.tar"
lane=benchmark.publication-phases.linux-x86_64
NUCLEUS_BENCHMARK_RUN=probe-a taskset --cpu-list 6 collider build "$lane" --results .nucleus/probe-a.json --output "$lane:results=.nucleus/probe-a.tar"
```

Read `HeadlessBenchmarks/report.json` in each archive. Each arranged
case runs at least 101 times. Use nearest ranks 51 and 100 for p50
and p99 with 101 samples. Rank the release lane on
`phaseTimings.changed_publication.samplesNanoseconds`. The diagnostic
lane records disjoint `ui_*` intervals between successive clock reads.
Compare their sum within each iteration with that iteration's total.
The probes include their own cost. The diagnostic also counts process
allocation requests through the shared glibc probe, lookups through the
pending visual cache, bytes of authored records (count times stride for
snapshots, traversal, visual upserts and mutations) and the accepted
visual dictionary's capacity in entries. These bytes exclude allocator
overhead, referenced storage, growth copies and the sink's own records.

The [Linux layout comparison](../frameworks/ui/native-layout-qualification.md#in-place-frame-commits-on-linux)
separates the in-memory publisher from the competitive layout samples.
Apply the [acceptance contract](../frameworks/ui/bitmeadow-ui-api-contract.md#transactions-and-presentation-completion).
Check the [whole interval](#batch-acceptance) and [painted output](#publication-pixels)
separately.

#### Arranged publication baseline

Linux x86_64 CPU 6, Swift 6.4.4, 101 samples per case per run.
Release keys `83a4960bf070` and `014321c50d8c`, diagnostic keys
`537f14f8f8bc` and `5fea3d282002`. Each cell gives p50/p99 in µs.
The total includes scheduling through the return from publication.
Layout has already run and all view frames have been read.

| Changed / children | Memory A | Memory B | Apply A | Apply B |
|---|---:|---:|---:|---:|
| 1 / 256 | 34.7/43.6 | 35.0/41.4 | 40.7/52.7 | 41.0/50.7 |
| 32 / 256 | 121.4/134.0 | 122.6/130.9 | 170.4/184.2 | 171.4/184.2 |
| 256 / 256 | 729.5/750.2 | 726.7/740.7 | 1063.8/1087.9 | 1066.1/1079.5 |
| 1 / 1,024 | 109.8/128.7 | 110.8/125.0 | 118.1/128.4 | 117.5/139.5 |
| 32 / 1,024 | 197.9/204.3 | 200.0/212.7 | 251.0/262.7 | 248.9/262.9 |
| 256 / 1,024 | 816.5/851.4 | 820.4/829.6 | 1156.6/1214.5 | 1153.6/1193.6 |

| First of 256, diagnostic | Memory A | Memory B | Apply A | Apply B |
|---|---:|---:|---:|---:|
| Schedule and display | 6.1/8.8 | 6.1/8.4 | 6.0/7.9 | 6.1/8.9 |
| Traverse and order removals | 121.0/129.6 | 119.4/126.4 | 122.1/133.6 | 119.6/127.3 |
| Build snapshots | 82.4/91.4 | 82.2/97.0 | 83.3/92.3 | 82.2/88.6 |
| Topology | 44.0/49.9 | 44.1/49.4 | 44.5/48.3 | 43.8/48.2 |
| Compare and append properties | 287.6/306.8 | 295.0/310.5 | 273.8/284.6 | 274.4/286.8 |
| Paint or external content | 13.5/17.2 | 13.5/14.5 | 13.3/14.9 | 13.3/14.3 |
| Animation | 7.9/8.1 | 7.9/8.2 | 7.9/8.3 | 8.0/10.1 |
| Stage cache | 41.9/45.8 | 43.0/46.7 | 42.0/48.0 | 43.5/46.2 |
| Links, counters and completion binding | 8.1/11.0 | 8.1/9.8 | 8.0/10.2 | 8.0/8.9 |
| Materialize transaction | 28.7/33.9 | 31.2/39.9 | 27.6/32.7 | 28.0/28.5 |
| Submit and return | 0.2/0.4 | 0.2/0.3 | 22.5/31.2 | 22.4/24.7 |
| Lower | — | — | 95.0/109.1 | 95.0/105.1 |
| Validate | — | — | 123.0/134.7 | 122.2/127.3 |
| Apply to render tree | — | — | 96.1/104.2 | 96.6/105.3 |
| Apply local mutations | 51.7/55.5 | 52.0/55.0 | 51.9/60.1 | 51.7/54.7 |
| Accept cache | 51.2/54.6 | 51.5/57.9 | 52.1/59.7 | 51.7/56.8 |
| Cleanup | 49.1/58.1 | 49.0/54.3 | 49.8/60.2 | 49.2/53.6 |
| Diagnostic total | 795.1/815.5 | 807.5/843.1 | 1125.1/1160.1 | 1117.9/1155.5 |

The sum per sample extends through recording the outer timer. The
median excess is 0.31–0.45 µs. The instrumentation itself adds 52–81 µs
to the release medians. Both runs visit 257 identities, stage 256 full
snapshots, append 256 property updates and write 257 cache entries.
They make 768 staged lookups and materialize 594,080 bytes. Median
allocations are 838 in memory and 1,359 with application. The visual
cache holds 384 slots. One changed view needs two visits, three staged
lookups and 2,480 bytes at either width, with 34 and 36 allocations
and capacities of 384 and 1,536 respectively.

Each additional change costs about 2.7 µs in memory. Remove the
per-view property array, full snapshot and cache copy on translations
first. A single edit also pays about 75 µs for 768 unrelated siblings.
Traversal rises from 23 to 83 µs because removal ordering walks the
accepted tree even for an empty set. Display rises from 6 to 20 µs
because it enqueues every sibling. Remove both scans.

Release medians repeat within 2% and p99 within 10%. Require two
improvements for dense changes. Investigate sparse and initial
publication above the slower baseline by 5% at p50 or 15% at p99.
Repeat any isolated tail miss. Hold retained capacity flat and require
lower staged bytes and allocation counts for translations.

#### Direct translation results

Repeat the same 101-sample Linux checks after staging translations in
the ordered traversal and removing the unrelated display and removal
walks. Release keys `26e10a78c944` and `b23c108c66cf`, diagnostic keys
`7f181a202080` and `f04573019a23`. Values are p50/p99 in µs.

| Changed / children | Memory A | Memory B | Apply A | Apply B |
|---|---:|---:|---:|---:|
| 1 / 256 | 9.7/16.4 | 10.1/17.0 | 16.0/27.2 | 16.4/30.1 |
| 32 / 256 | 49.3/56.2 | 51.4/59.0 | 99.9/117.4 | 100.2/114.1 |
| 256 / 256 | 333.5/353.0 | 335.1/344.2 | 666.8/680.0 | 674.5/698.0 |
| 1 / 1,024 | 12.0/16.7 | 12.9/17.5 | 20.0/27.2 | 24.0/41.9 |
| 32 / 1,024 | 51.1/67.2 | 55.2/63.3 | 101.8/124.1 | 109.5/118.7 |
| 256 / 1,024 | 336.7/355.6 | 343.0/357.9 | 677.1/694.0 | 687.3/727.1 |

First of 256 now stages one snapshot and 255 translations, three
pending-cache lookups and 231,056 bytes. Median allocation requests
fell to 56 in memory and 577 through application. The accepted cache
kept the same capacity at both sizes. Property work fell to 87–93 µs,
cache acceptance to 15–17 µs. Dirty traversal including translation
capture now takes 122–129 µs. An isolated edit still visits two views
and takes 24 allocations at either size. Its records grew by 96 bytes.
Initial publication stayed within the limits on every row. These
results include both changes to sparse scheduling. They cover CPU
acceptance only.

#### Property batches

Compare matched Linux builds on CPU 6 with and without batch reservation
and direct emission of single property updates. Use the new
[batch fixtures](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/PublicationBatchBenchmarks.swift)
on both sides. Release keys were `9566be70d086` and `8d1d8156650e`
before, `2c44495bb02b` and `c56f8f156b75` after. Each cell gives
p50/p99 in µs over 101 changed publications after layout. Allocation
requests are medians from separate diagnostics `af4af8042afd` and
`5f24fa4d2f1f`. Only the apply rows include the render model.

| Edit | Before A | Before B | After A | After B | Allocations |
|---|---:|---:|---:|---:|---:|
| Last of 256 | 10.0/19.3 | 9.8/31.4 | 9.6/19.5 | 9.5/19.0 | 24 → 21 |
| First of 256 | 335.0/384.1 | 334.9/391.2 | 288.9/331.6 | 288.9/334.9 | 56 → 22 |
| First of 256, apply | 672.8/822.5 | 674.0/770.5 | 631.4/700.4 | 629.3/688.0 | 577 → 543 |
| Last of 1,024 | 12.5/43.6 | 12.2/48.9 | 13.0/49.2 | 11.9/63.8 | 24 → 21 |
| Last of 1,024, apply | 21.9/71.0 | 21.3/74.6 | 23.1/92.3 | 21.4/53.8 | 27 → 24 |
| Contiguous 128 | 165.9/188.5 | 166.7/190.6 | 142.8/165.3 | 142.2/167.2 | 46 → 19 |
| Alternating 128 | 167.8/203.5 | 167.5/193.7 | 145.0/167.4 | 144.6/178.2 | 55 → 28 |
| Disjoint 64 + 64 | 167.5/191.8 | 167.6/193.6 | 144.4/183.4 | 144.8/157.5 | 55 → 28 |
| All 32 feed rows | 321.3/364.9 | 322.3/354.9 | 309.0/354.4 | 308.9/368.5 | 437 → 127 |
| Resize 341 views | 292.7/338.6 | 291.2/330.7 | 279.4/329.3 | 280.9/333.3 | 393 → 122 |

The three 128-child patterns visit the parent and exactly 128 children.
The feed changes 96 frames and the resize changes 85. Check every frame
and identity, one commit, no clean commit and empty storage at teardown.
For first of 256, traversal fell from 127 to 88 µs. Staged bytes stayed
at 231,056 and cache capacity held at 384 and 1,536 for the two sizes.
Initial publication stayed inside the limits. In the separate three-sample
[sibling check](#sibling-translations), median time per edit including
layout and all layer reads fell from 371–378 to 324–334 µs for wrap,
176–177 to 169–171 µs for bar reorder and 125–127 to 120–121 µs for
window recycling.

Last of 1,024 exceeded the p99 investigation limit in each sink once
and the p50 limit once with application. Repeat keys `90a460f1707e`,
`dcc7867f124a`, `07632d9b12a2` and `4e7ea894a4cc` gave p99 of
52.1 / 23.9 / 21.8 / 15.7 µs in memory and 97.5 / 32.3 / 27.3 / 23.4 µs
with application. The first repeat still missed with application.
All repeat medians were inside the limits. Isolate the variation in
matched runs before qualifying the complete path.

#### Validation and acceptance

After detachments and ordered insertions, the final parent relation
is fixed. For property edits validate each affected node once. A walk
may stop at an earlier validated path. A repeated node in the same
walk is a cycle. Keep the checks for missing nodes and removed ancestors.
Apply every write in order, including repeated writes to one node.
For [256 siblings and a duplicate write](../../frameworks/rendering/Tests/RenderModelTests/RenderTransactionApplyTests.swift)
check 257 visits including the common root. The next transaction moves
the last child under a removal and must reject the entire batch.

On Linux CPU 6 the same release controls ran 101 samples per row before
(`434e8ee89bca`, `38bec144b02b`) and after (`cb245807433f`, `3ef473b1b9e5`).
Each cell gives independent p50/p99 in µs. The first six rows start
after layout and include application. The last two start at the edit
and include layout, all frame reads and application.

| Work | Before A | Before B | After A | After B |
|---|---:|---:|---:|---:|
| Last of 256 | 16.0/55.0 | 15.9/53.3 | 16.0/46.9 | 16.0/44.6 |
| Last 32 of 256 | 93.6/113.6 | 93.7/115.4 | 86.8/102.5 | 86.5/124.9 |
| All 256 | 630.8/754.0 | 629.9/722.1 | 577.2/708.9 | 575.9/651.6 |
| Last of 1,024 | 21.3/75.3 | 21.8/114.0 | 22.0/62.6 | 21.4/89.1 |
| Last 32 of 1,024 | 101.2/174.9 | 98.8/177.3 | 94.4/157.8 | 92.3/144.1 |
| Last 256 of 1,024 | 639.5/833.4 | 639.9/816.1 | 589.4/691.3 | 585.4/723.9 |
| First resize, all reads | 645.2/786.4 | 643.0/712.8 | 589.2/666.8 | 588.5/717.2 |
| Wrap, all reads | 611.2/690.1 | 610.5/813.8 | 558.8/628.6 | 559.4/631.0 |

The diagnostic pair `0c767798b31b` and `a5571f856b88` isolates the
validation, lowering and root tracking changes before the pacing fix.
For all 256, validation fell from 123.5/135.8 to 76.8/91.3 µs and
lowering from 95.3/111.5 to 89.5/94.6. Application was 96.1/108.5
and 97.3/111.5. Median allocation requests fell from 543 to 20.
For one of 1,024, validation went from 1.7/5.6 to 2.6/8.9 and
allocations from 24 to 19.

An intermediate pair (`09ba0f6594a1`, `e9910fb54e21`) took 17.3 and
17.2 µs at p50 for one of 256 with application and 13.7 and 14.4
for one of 1,024 in memory. Both crossed the investigation limits.
Reserve the parent and root alongside the edited nodes. Reuse
unchanged root identities and build their membership set only for
removals. The latter in-memory case returned to 12.5/52.8 and
12.3/57.6 against 12.3/53.1 and 12.0/65.3. Continue to report the
single-edit distribution. The timed sink accepts immediately.

Exercise paced acceptance in the [publication tests](../../frameworks/ui/Tests/UITests/ViewPublicationAuthorityTests.swift).
Reject both the window transaction and a queued predecessor. Check
that the next frame can create the missing layer at its newest position.
After a missed partial paint the next changed recording must repaint
the whole backing. Reject a new 1,024-leaf branch, accept it, remove
it and check the surviving root and capacities. After removals release
dictionary storage of at least 1,024 entries when at most a quarter
is in use. Check that rejected and dropped completions fail once
while accepted work still waits for presentation.

#### Batch acceptance

Use the five [batch-accept workloads](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/PublicationBatchBenchmarks.swift)
in the release lane on CPU 6. Measure from the first mutation through
layout, display, publication and render-model application in one interval.
Time first frame reads, consumption of all layers and teardown separately.
Match each original view to its retained layer. Compare the model
properties, frames and child order with an independent scene built at
the changed inputs, indexing both trees by fixture member.

Keep the accepted revision. Move the root to x = 2 and reject a final
property update to a missing layer. The attempted movement must leave
both accepted models intact. Retry at x = 3.5 and check the held revision.
Require one changed commit, one retry commit, zero clean commits,
stable membership and empty layer storage in both scenes after teardown.
These are CPU controls with unpainted views and an immediate sink.

On Linux x86_64 CPU 6, compare the same fixtures with the publisher
before and after shared validation and transactional acceptance.
Each run has 101 samples per workload. The table gives p50/p99 in µs
from individual samples for the last two interleaved pairs. The first
five rows include layout and display within publication. The next two
use the sibling control with all frame reads. The last two isolate
publication after layout, including application to the render model.

| Work | Before E | Before F | After E | After F |
|---|---:|---:|---:|---:|
| Contiguous 128 | 310.7/341.2 | 308.5/332.0 | 280.9/303.0 | 283.2/311.7 |
| Alternating 128 | 315.4/337.8 | 312.6/336.1 | 285.8/303.9 | 286.7/313.8 |
| Disjoint 64 + 64 | 313.9/336.0 | 313.2/341.3 | 284.7/312.6 | 285.6/308.9 |
| Feed, 96 changed | 514.5/549.3 | 540.6/570.6 | 474.9/504.8 | 474.2/511.0 |
| Resize, 85 of 341 | 451.3/477.6 | 450.2/503.9 | 405.1/449.0 | 401.7/441.5 |
| Widen first of 256 | 611.8/650.2 | 609.7/637.3 | 582.7/594.8 | 558.3/595.0 |
| Wrap 256 | 580.2/627.8 | 579.7/632.1 | 528.0/550.5 | 529.2/559.4 |
| Last of 256 | 14.8/48.7 | 15.8/31.4 | 14.4/30.4 | 14.6/28.0 |
| Last of 1,024 | 18.9/25.8 | 18.4/26.7 | 18.3/30.6 | 17.5/24.7 |

On the resize, separately check the surrounding work.

| Interval | Before E | Before F | After E | After F |
|---|---:|---:|---:|---:|
| Mount | 1,462.1/1,529.0 | 1,466.4/1,587.4 | 1,452.5/1,564.3 | 1,445.7/1,516.1 |
| First reads | 1.6/2.1 | 1.6/2.3 | 1.6/2.2 | 1.6/2.1 |
| Consume | 160.9/176.4 | 161.5/185.7 | 163.4/175.0 | 166.3/181.8 |
| Reject | 19.8/36.3 | 19.7/31.3 | 20.0/33.7 | 19.9/32.8 |
| Retry | 9.0/12.4 | 9.0/12.7 | 9.0/13.1 | 9.1/14.0 |
| Clean | 1.4/1.7 | 1.4/1.5 | 1.4/1.6 | 1.3/1.6 |
| Teardown | 286.7/310.0 | 288.7/315.0 | 289.4/322.2 | 287.4/305.8 |

| Pair | Before | After |
|---|---|---|
| A | `90406f64302e` | `e9a7e65c6422` |
| B | `8d1db8e44118` | `fec0f4dc3c78` |
| C | `0ac97fc55d34` | `c499175384bd` |
| D | `f53a246558dd` | `b96784529b46` |
| E | `12dff1a0627d` | `70edf861357f` |
| F | `cbb78ef99603` | `23304c13882b` |

Across all six pairs, median time fell 8.1–10.0% for contiguous
translations, 8.9–11.9% for resize and 8.2–9.1% for wrap. Keep
the long samples. In A, contiguous edits before the change reached
3.98 ms at p99 and resize after it reached 6.33 ms. Widening the
first child with all reads after the change reached 3.40 ms in A
and D. Slow intervals clustered across edits, mount, consumption and
teardown. The measurements do not establish the cause. Repeat with
thread scheduling data if these clusters recur in a physical trace.

E and F both improved the whole-edit medians and p99s in the first
table. Against the [original baseline](#arranged-publication-baseline),
one initial publication crossed the investigation limits. In the
256-of-1,024 apply case, p99 reached 6,874 µs in E against 4,386 µs.
F measured 4,168 µs. Keep the limits for future checks. These runs
establish repeatable median gains and leave occasional stalls unexplained.

The final diagnostic `36b2be0bad15` kept 384 and 1,536 visual slots.
One edited child at either width still visits two identities. For all
256, staged bytes fell from 594,080 in the original control to 231,056,
lookups from 768 to three and allocation requests with application
from 1,359 to 20. Clean commits and retained layers after teardown
were zero. Keep the [physical check](../frameworks/ui/native-layout-qualification.md#mutation-to-presentation)
separate from acceptance.

#### Publication pixels

Run the [painted scene](../../integration-tests/gpu-view/Support/GPUViewTestSupport/PublicationPixels.swift)
with `collider test gpu-drm.linux-x86_64 --filter publicationMatchesAFreshScene`
and `collider test apple-gpu.GPUViewportTests.macos-arm64 --filter publicationMatchesAFreshScene`.
Use the real resource host, commit sink, retained tree and window renderer.
Each run creates two independent renderers on the same backend.

Fit four of six red tiles on the first row. Reject a repaint of the
left half of the second tile by attaching the scene to a missing parent.
Then repaint its right half and widen the first tile from 8 to 9.5
points. This moves the fourth tile onto the next row. Interrupt a fade
at opacity 0.75, finish its replacement at 0.5 and compare every byte
with a scene built directly at the final state. Sample both repaint
halves, the vacated blue area and the blended tile independently.
Require stable identity, no clean commit and a return to the original
paint count after showing the removal and reclaiming returned snapshots.

Vulkan on the RTX 4090 with NVIDIA 620.85.02
(`20261229T090706.880Z-1363190637`) and Metal with validation enabled
(`20261229T090712.369Z-3864000650`) each matched all 16,384 bytes
within their own backend. Both returned to zero registered paints.
The fixture treats a completed 64 × 64 readback as acknowledgement.
It measures neither visible presentation nor GPU timing.

### Partial scene selection

Run `benchmark.core.linux-x86_64` and inspect the three
[`partial-scene` rows](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/RenderModelBenchmarks.swift).
Keep 128 visible roots and their initial reader. For 128 updates, exchange
two paint names between one visible and one unrelated root. Require two
compiled layers, one visible rebinding, zero compiler registry reads and
the same 128 draws per step. Check both readers' access to both names.
Compare phase totals separately from creating the scene and compiling
its first revision. This CPU control makes no claim about presentation.

On December 30, 2026, run `20261230T151432.902Z-3637035142` passed all
three sizes on the i9-13900KF with automatic clocks. Each cell gives
the median of three totals in ms for 128 warm updates, excluding setup.

| Layers | Ingest | Publish | Compile | Plan | Select paintings |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 0.129 | 0.851 | 0.213 | 0.390 | 0.021 |
| 10,000 | 0.142 | 0.945 | 0.243 | 0.397 | 0.021 |
| 100,000 | 0.171 | 1.319 | 0.220 | 0.391 | 0.021 |

Planning and selection varied by less than 0.01 ms across the three
sizes. Publication still grew. These roots draw static rectangles.
Dynamic images, filters and changes to the selected roots need
separate coverage. See the [physical table and controls](../frameworks/ui/native-layout-qualification.md#scene-compilation-and-glyph-residency).

After [changing paint selection](../frameworks/ui/native-layout-qualification.md#counting-visible-and-omitted-paints),
repeat with the same 128 visible roots. Run `20261231T232645.469Z-292326850`
on December 31 passed all three sizes, including held-reader checks.
For 1,000 / 10,000 / 100,000 layers, the 128 warm steps spent
0.120 / 0.147 / 0.135 ms compiling, 0.358 / 0.366 / 0.368 ms planning
and 0.022 ms selecting at each size. The small viewport kept counting
visible placements.

After [resize Phase 4](../frameworks/ui/native-layout-qualification.md#rendering-the-resized-table),
run `20270101T004503.886Z-1092576798` passed the same checks at all three
sizes. Each run compiled 256 layers, rebound 128 visible placements and
made zero registry reads. Compilation took 0.121 / 0.131 / 0.136 ms,
planning 0.355 / 0.357 / 0.362 ms and selection 0.022 / 0.023 / 0.023 ms.

### Held revision publication

Run `benchmark.core.linux-x86_64` and select the two
`held-publication` rows and `held-paint-1920`. Hold the initial scene and the most recent
reader while alternating one child's opacity 512 times in a stable
1,000 or 10,000 layer scene. Require exactly 512 changed identities,
an unmodified initial reader and consecutive delta bases. Compare
ingest, publication and replacement separately from setup. Replacement
includes assignment of the new reader. ARC may move final destruction
outside that interval. These measurements exclude planning and drawing.
Compare the baseline bytes, peak additional bytes, new storage entries and
edges reclaimed with the initial reader held. Measure the explicit reclaim
phase separately. These figures count array capacities and logical metadata.
They exclude allocator overhead, hash-table slack, backend glyph storage and
GPU residency. Inspect the renderer's `swift.renderer.scene` plots for
snapshot and restoration bytes, live revisions and queued release edges.
Use a heap profiler for physical allocations.

The [paint control](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/RenderModelBenchmarks.swift)
holds 1,920 distinct registered paintings in the initial revision.
Replace 120 names in different leaves, alternating with their original
values for 250 updates. All paintings already have pins. Require 30,000
changes, no detached stable layer slots and at most 129 new ledger
entries per step on average. Drain the retired links after each
replacement. Compare capture and reclamation separately, dividing each
batch duration by 250. The publication interval includes admission,
damage transfer and image tracking.

**December 30, 2026 UTC.** Linux x86_64 release run
`20261230T093019.980Z-334282679` on the i9-13900KF used automatic clocks
and ordinary desktop load. Medians of three batches divided by 250
were 13.5 µs for ingest, 116.7 µs for publication, 0.76 µs for reader
replacement and 63.4 µs for reclamation. Each batch changed 30,000
names with zero detached stable layer slots and 32,250 new ledger entries.
The median peak additional charge was 81,952 bytes. The 1,000 and
10,000 layer opacity controls still detached 15 stable slots per edit
and created three and four entries per edit respectively. These are
CPU storage observations. See [physical publication](../frameworks/ui/native-layout-qualification.md#publication-with-plain-handles)
for the measured frame cost.

**December 31, 2026 UTC.** Repeat on the same CPU under ordinary load
with automatic clocks. Each row gives median batch time divided by 250
in µs. Extra bytes are the median peak charge above the held baseline.

| Held paint variant | Ingest | Publish | Replace | Reclaim | Extra bytes | Run |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Original | 14.4 | 132.9 | 0.86 | 68.1 | 88,112 | `20261231T222042.691Z-1860694654` |
| Reuse matching pin destinations | 14.5 | 88.6 | 0.92 | 70.8 | 88,128 | `20261231T222252.268Z-4074894788` |
| Also batch release | 14.3 | 88.3 | 0.82 | 44.1 | 88,160 | `20261231T222710.021Z-2152994038` |
| Also freeze changes and charge the leaf index | 14.7 | 81.2 | 0.87 | 44.2 | 95,440 | `20261231T222953.131Z-2258228230` |

All runs passed the structural limits with 32,250 new entries. The final
1,000 / 10,000 layer opacity controls took 2.07 / 2.91 µs to publish
and 1.43 / 1.81 µs to reclaim. The leaf index charge includes one slot
per retained binding leaf even if an earlier revision lost its slot.
The work still includes copying detached leaves and accounting for all
their edges. No previous page must survive solely to supply a pin.

Run [snapshot lifetime tests](../../frameworks/rendering/Tests/RenderModelTests/SnapshotStorageTests.swift)
with `collider test RenderModelTests.linux-x86_64`. Hold the sole available
revision through 256 edits and a removal, then release it. Require the last
state, original delta base and accumulated content damage. Change image
bytes without changing the handle, release the producer and verify both
readers. Drop device storage and require one retirement. Check a small
release batch and verify the last reader returns all charges.

With lifetime accounting, Linux x86_64 release run
`20261219T050708.004Z-2395056299` used Swift 6.4.4 alongside normal
desktop applications and Chrome. Times are medians of three batches
divided by 512. Byte values are medians of the measured charges.

| Layers | Ingest µs/edit | Publish µs/edit | Replace µs/edit | Reclaim µs/edit | Baseline bytes | Peak extra bytes | New entries/edit | Edges reclaimed/batch |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1,000 | 1.92 | 1.82 | 0.160 | 1.81 | 1,039,488 | 30,848 | 3 | 11,753 |
| 10,000 | 2.06 | 2.55 | 0.166 | 2.54 | 10,317,088 | 32,048 | 4 | 19,418 |

Both cases detached 15 layer slots and preserved all 512 changes.
The extra branch at 10,000 layers costs one entry per edit and more
references to sibling pages. The extra charge grew 1,200 bytes while
baseline storage grew almost tenfold. These timings include accounting
and release work absent from the earlier control below. They do not
measure a full frame. Allocation capacity varied between iterations,
so only structural counts enter deterministic checks. A batch excludes
final teardown of the initial and latest readers.

Before lifetime accounting, the Linux x86_64 Swift 6.4.4 release control on December 17
reported the following medians across three batches, divided by 512.
The workstation was shared with ordinary desktop activity. Detached
storage compares the initial and final readers by array identity and
counts populated slots at their Swift stride. It excludes allocator
overhead, unused capacity, out-of-line resources and temporary copies.

| Layers | Ingest µs/edit | Publish µs/edit | Replace µs/edit | Detached pages | Layer slots | Inline bytes |
|---:|---:|---:|---:|---:|---:|---:|
| 1,000 | 1.94 | 0.192 | 0.604 | 3 | 15 | 15,200 |
| 10,000 | 2.07 | 0.199 | 0.673 | 4 | 15 | 15,800 |

The larger ID range adds one branch page. Both runs preserved the
original opacity and reported 512 changed identities. This checks a
single leaf in a wide group. Test late-sibling search, deep edits and
reclamation under a stalled renderer separately. Pair it with the
[scattered table edits](../frameworks/ui/native-layout-qualification.md#linux-publication-of-scattered-edits)
to detect copies and resource walks across otherwise unchanged leaves.
Cold construction
still needs attention. The 10,000-layer sparse transaction case
including setup took 9.57 ms against 6.46 ms in an earlier dictionary
run. The measured reparent inside that case took 2.07 µs against
10.56 µs. These development runs were unpaired. Repeat under matched
conditions before attributing the difference to storage alone.

### Incremental scene compilation

Run `collider build benchmark.core.linux-x86_64 --output benchmark.core.linux-x86_64:results=.nucleus/scene.tar`
and inspect `HeadlessBenchmarks/report.json` inside the archive. The
[scene workloads](../../integration-tests/rendering/Benchmarks/HeadlessBenchmarks/RenderModelBenchmarks.swift)
hold the first publication and alternate a leaf opacity edit with a
translation of the parent of 1,000 or 10,000 painted children. Use eight
edits and divide each per-kind phase median by four. Measure cold
compilation once per sample. Alternate which entry point reads the tree
first. Both now use the same walk, emitting and releasing complete plans.
Time these separately from updating the paint index. Keep timings diagnostic.

Require eight changed IDs visited by the compiler, 15 populated slots on the detached leaf
page and eight complete sets of draws. Page slots exclude branch storage,
capacity, allocation overhead and resource payloads. A new branch level
can change the number of copied branch slots.

Run `collider test FramePlanningTests.linux-x86_64 RendererTests.linux-x86_64 RenderModelTests.linux-x86_64`.
The [plan replay](../../frameworks/rendering/Tests/FramePlanningTests/CompiledSceneTests.swift)
compares geometry, order, resource identities and damage with fresh
evaluation. Include reparenting, skipped revisions, branch splits and
collapse, equal revision numbers from different sources and resource
replacement under a stable handle, and replay the draws of styled layers. The
[portable frame check](../platforms/web/web-platform-qualification.md#portable-frame-preparation)
exercises publication and skipped revisions in full Swift Wasm.

On Linux x86_64 with Swift 6.4.4, the release run on December 18 used
three samples on the shared desktop between layout builds. Both sizes
updated one record per edit and detached 15 populated layer slots.
Cold compilation measured 1.35 ms and 15.21 ms respectively.

| Children | Edit | Index update (µs) | Emit from index (ms) | Fresh walk (ms) |
| ---: | --- | ---: | ---: | ---: |
| 1,000 | Leaf opacity | 3.15 | 2.36 | 2.61 |
| 1,000 | Parent translation | 3.74 | 2.36 | 2.59 |
| 10,000 | Leaf opacity | 5.78 | 25.10 | 26.89 |
| 10,000 | Parent translation | 7.49 | 25.52 | 27.35 |

Emission includes releasing the plan. The benchmark excludes GPU work.
The number of compiled records stayed flat. Update time increased and
full emission still scaled with draw count. The Skia comparison matched
all 38 sampled frames. Recheck both measurements when changing the
indices, order traversal or target projection.

### Retained visual checks

Run `collider build test.UITests.linux-x86_64 test.RendererTests.linux-x86_64`.
Compare complete paths for both switch positions and the empty, partial
and full bar. Move a slider and blink a caret, then select text. Check
glyph identity and compare plain foreground pixels at half opacity with a
separately shaped multilingual paragraph. Draw the original again to
detect shared paint mutation.

Change one of 128 icons, then remove it. Require one replacement and no
stale paint. Reuse a fragment with and without preceding text and path
payloads. Count one recording for three assemblies and one custom callback
per invalidation. Compare the seven commands selected from a 132-command
list against complete rasterization inside damage, including a transformed
clip, destination removal and transparent edges. A blur restores full
replay. These counts describe retained work and say nothing about elapsed
time or bytes copied during publication.

### Frame copies and live scheduling

Keep wall-clock budgets in performance qualification. In correctness tests
use bounded waits to catch stalls, count observations and assert causal
ordering, exact pixels and clock rules. A busy host can pause a process
between any two timestamps. Test exact target selection and skipped
refreshes with injected times in `PresentationGridTests`.

The GPU DRM lane checks a 4K copy's pixels, delivery order and memory
release, and that every target lies on the selected output's grid. Measure
what copies cost on the physical display, where a recording of every frame
must cost the output no refresh and captures report their latency.

```sh
collider test session-seat.linux-x86_64 --trace --filter 'aRecordingHoldsEveryFrameKittyTilesThrough|inputPresentationAndCapture'
```

## Display work

### Window motion cadence

Tile opaque and translucent kitty windows across halves and corners.
Record the first move, resize acknowledgement, each presentation and
settlement. Report the longest interval during motion, skipped refreshes
and the distribution of intervals relative to the output period. Separate
cold pipeline compilation and the wait for client content. Use presentation
feedback for cadence. The [pixel checks](../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/KittyWindowMotionTests.swift)
scan the full image for both colors on the serving thread, so capture completion times
include observer work. Keep timing out of the visual pass criteria.

### Choose a pacing output

Use the [pacing fixture](../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/SurfacePacingTests.swift)
before the broader performance
comparison. Span 60 Hz and 144 Hz outputs with a callback-paced client.
Reverse submission and flip order independently. Move from a sliver on
the fast output through equal coverage to full coverage, then back.
Hold near the boundary, delay either output, suspend one and unplug
the chosen one. Repeat with variable refresh and with a client using
presentation feedback to schedule its next frame.

Compare three policies against identical visibility histories.

1. Select the highest active refresh as in wlroots.
2. Retain the previous output while it has substantial coverage,
   then choose the largest visible area.
3. Use Smithay's default comparator in `src/backend/renderer/element/mod.rs`.
   Switch if the other output shows at least twice the current visible
   pixel area **or** has higher refresh. This is a comparison candidate.
   A slow display with most of the area and a fast display with a sliver
   can each win in turn.

Hold that last geometry still and permute output processing order.
Repeat at mixed scales. Reject oscillation or dependence on loop order.
Record the area units, threshold and tie break. Require a single matching
clock and correct [wire events](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases)
first. Compare callback intervals, feedback latency, clock switches,
missed targets, time to resume and visible frame cadence on each output.
Prefer stable timing when the faster choice buys no visible progress.
Record the decision with the [runtime contract](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks).

On the 100-unit crossing fixture the fastest-active rule switches
with the first unit on the fast output. The area-or-refresh comparator
chooses either output at a stationary 99/1 split depending on argument
order. Retaining two thirds of the largest logical area switches at 61
units on the outward path and 39 on return in either order. This
establishes stability. It gives no physical latency or power measurement.

### Compare display paths

Use the [desktop comparison rules](#acceptance-and-reporting). First record
the unmodified path. Change one decision per comparison. Use a fixture
to hold allocation, plane availability or clock policy constant. Repeat
the winner on the shipped path without overrides. Run the same scene
with an independent Wayland client and a Nucleus client. Freeze the
minimum useful effect and measurement uncertainty for the primary metric.

Join buffer identity and content generation to the scene revision, target,
display assignment, GPU submissions, atomic result, actual flip and final
release. Follow all planes through replacement. Include unchanged frames,
misses, failed proposals, rejections and discarded revisions. Count each
use once even when several frames reference the same storage. Keep
display, capture and client costs separate and report the session total.

| Comparison | Record per path |
| --- | --- |
| Reattach three rotating DMA-BUFs versus fresh allocations | Creation probes, fd duplicates, Vulkan image creation, memory imports, framebuffer additions, cache hits, evictions, resident bytes and CPU time. Count cold and warm operations separately. |
| Immediate, stable same-device and delayed allocation feedback | During a brief popup, lasting change and capability removal, count feedback updates, selected modifiers, pool replacements, peak retiring bytes, cold imports, time to promotion and missed targets. Repeat at different refresh rates. |
| Sparse rectangles, hybrid spatial partitioning, bounds and full redraw | Client damage, destination repair, region count, CPU planning, resource resolutions, replayed operations, uploaded bytes, shaded and copied area per pass, KMS hints and GPU time. Rotate three images. Include rejection and a color change. |
| Continuous pointer motion with VRR | Compare independent cursor commits with bounded coalescing while a game alternates steady, irregular and paused drawing. Record cursor input to flip, game intervals and misses, VRR transitions, maximum deferral and capture updates. |
| Renderer replacement versus ordinary repaint | Time from detection to secure coverage and first correct image per output, longest input stall, surviving connections, unrecoverable sources, outstanding uses and peak overlap between generations. |
| One plane, multiple planes, mixed groups and full composition | Candidate count, rejection reason, atomic tests and commits, plane changes, damaged and repaired area, actual draws, submissions, transfer bytes, flip intervals and VRR transitions. |
| Automatic clocks | Measure clock residency, energy from settled idle through return to idle, first input to displayed response, misses and sustained frame times. Compare useful work with and without advance input. |

For warm import counts, touch every buffer through each measured use
before starting the steady interval. Change its pixel pattern on every
reuse. Repeat under pressure with eviction as a separate workload
([client imports](#client-imports)).
For plane experiments measure probes per frame on repeated rejection,
change one input and verify renewed eligibility. Replay the same content and overlay timing against
full composition. Compare the first changed frame and the first restored
frame individually. Check pixels separately from timed runs so a capture
cannot mask a missing optimization.

Report the fraction of eligible frames actually promoted and the fraction
of all displayed frames needing no compositor GPU submission. Break down
the remaining submissions by purpose. A compositor copy can disappear
while remote reads remain. Label width × height × bytes per pixel × rate
as nominal payload, never measured bus traffic. Record unknown costs and
the reason a configuration stays unqualified. For example, a full
3840 × 2160 conversion at 120 Hz with one 8-byte RGBA16F read and one
4-byte write per pixel represents 11.94 GB/s of nominal payload. Caches,
compression and other reads can change actual traffic.

#### Client imports

The renderer counts the work behind each client DMA-BUF. Inside each
`renderer.buffer_probe`, `renderer.buffer_import` and
`renderer.capture_import` span it plots `frame.created` for Vulkan images bound to imported memory,
`frame.reused` for an import the buffer object already had, idle or held
by another attachment, and `frame.duplicates` for descriptors duplicated
for an import.
A `renderer.buffer_release` span marks each destroyed buffer's
release, and a `display.client_framebuffer` span each KMS framebuffer added for a
client buffer. `nucleus_imports` carries the counts per attachment and
the probe's own creation as `probe_created`, and
`nucleus_capture_imports` the counts per capture into a client buffer.

```sh
collider test session-seat.linux-x86_64 --trace --filter ClientImportTests
```

`nativePoolsReattachTheirImages` rotates the native client's three
explicit-sync images in one window and then in ten. A small marker moves
every frame, so each reuse carries new pixels. Ten windows keep more idle
images than the eight imports the device once shared among all clients.
`reattachedAndFreshGPUImages` alternates two GPU images from a wire
client, then allocates a new image of the same size for every commit.
Separate the workloads by process and by the `start_ns` and `end_ns`
each test reports. Count a buffer's first observed use as cold.

Before each buffer kept its import, a virtual KMS run on the RTX 4090 on
December 20 established the counts alone:

| Attachment | Probe creations | Created | Reused | Wrapped | Duplicates |
| --- | ---: | ---: | ---: | ---: | ---: |
| First use of a buffer | 1 | 1 | 0 | 1 | 1 |
| Later use of an idle import | 0 | 0 | 1 | 1 | 0 |
| Later use after eviction | 0 | 1 | 0 | 1 | 1 |
| Fresh allocation | 1 | 1 | 0 | 1 | 1 |

- A buffer's first attachment imported its allocation twice. The probe
  at buffer creation built a complete import and dropped it, and the
  attachment built another.
- Every attachment wraps a new Graphite image, including one whose
  import the device reused.
- All clients shared the eight idle imports. Ten animating windows evicted
  continually, and each evicted buffer was imported again at its next
  attachment.
- An idle import outlived its buffer until the next release pass. The
  fresh-allocation client kept one orphaned import at a time.
- On `nvidia-drm` the scanout renderer keeps no client buffer, so it adds
  no client framebuffer and duplicates no descriptor for KMS. Count
  framebuffer additions on a driver with qualified client scanout.

Once each buffer kept its import for its lifetime, a virtual KMS run on
the RTX 4090 on December 20 counted 416
attachments across the three sessions. Not one created a Vulkan image or
duplicated a descriptor. Each buffer's first attachment took the import
its probe made, and each later one took the buffer's idle import. Ten
windows evicted nothing and held at most 11 idle imports. No idle import
outlived its buffer, and every session ended with none.

Once attachments of a buffer shared one recorder image, a second virtual
run counted 440 attachments of 40 buffers. Each buffer's first
attachment wrapped its image and no later one did. Nothing created a
Vulkan image, duplicated a descriptor or evicted an import. Composition
has since stopped sampling clients' images through Graphite, so nothing
wraps them and the trace no longer counts it.

Trace 20261220T224424 UTC timed one run on the RTX 4090 at PCI
`01:00.0`, which rendered for and drove HDMI-A-1 at 3840 × 2160 and
120 Hz with driver 620.73.04 and automatic clocks. A parallel track's two
Swift compilers and a ThreadSanitizer harness ran throughout, at a load
average of 11. Perf skipped 49 samples. Split each workload by the
interval its test reported, through `to_monotonic`. Times are µs as
median, p95 and maximum of the renderer's whole import request.

| Workload | Attachments | Cold | Warm | After eviction | Evictions | Missed |
| --- | ---: | --- | --- | --- | ---: | ---: |
| One native window, 1,200 frames | 1,205 | 2: 111, 124 | 1,203: 29, 59, 222 | none | 0 | 0 |
| Ten native windows, 1,200 frames each | 12,203 | 22: 169, 567, 706 | 7,561: 12, 37, 764 | 4,620: 187, 523, 2,025 | 4,626 | 5 |
| Two 4K GPU images, 240 commits | 240 | 1: 644 | 239: 26, 47, 112 | none | 0 | 0 |
| A new 4K GPU image per commit, 240 commits | 240 | 240: 370, 525, 808 | none | none | 0 | 0 |

Each new buffer was also probed at creation, with medians of 211 µs for
the single native window, 243 µs for ten windows and 515 µs at 4K, and
a 4K maximum of 1.04 ms. The single window's pool cycled two of its
three buffers. Fresh images held at most one orphaned import and
168.6 MB of client allocations. The sessions' compositors used 3.02,
7.18 and 2.30 s of CPU from start, with peaks of 273 to 275 MB resident.

- Reattaching an idle import costs 12 to 29 µs. A new 4K buffer costs
  about 0.9 ms on the renderer, probe and import together.
- Ten windows imported 38% of their attachments again after eviction.
  Imports averaged 0.93 ms of each 8.33 ms refresh, with 3.8 creations.
  The five late submissions followed 0.72 to 2.52 ms of import work in
  the preceding refresh. Their evidence stayed unresolved under the
  compile load, so the run assigns them no cause.

The [retained imports](../desktop/compositor/compositor-hardware-qualification.md#retained-imports-and-renderer-recovery-on-2026-12-21)
started from these counts. Retaining the probe removes one import per
new buffer, and charging idle imports per client keeps one busy desktop
from evicting every window's storage.

Traces 20261221T012556 and 20261221T012820 UTC compare Phase 1 at
`0a06a797d` with Phase 2 at `9feb14c8c`, back to back on the same
display, GPU, driver and clocks. Each lane held the machine alone, so no
other Collider action ran beside it. Browser, terminal, agent and
tracing processes used under 0.3 s of CPU in each workload. During the
last 5.7 s of Phase 2's single window, a parallel checkout's command
planned and spent 5 s of CPU on Collider and git. A command now waits
for such a lane before it plans. Times are µs as median, p95 and
maximum of the renderer's import request. The import total sums every
request in the workload.

| Workload | Phase | Cold | Warm | After eviction | Import total | Compositor CPU | Missed |
| --- | --- | --- | --- | --- | ---: | ---: | ---: |
| One native window, 1,200 frames | 1 | 2: 108, 127 | 1,200: 14, 37, 78 | none | 20.9 ms | 1.06 s | 2 |
| | 2 | 2: 17, 32 | 1,198: 14, 43, 113 | none | 21.7 ms | 1.17 s | 2 |
| Ten native windows, 1,200 frames each | 1 | 20: 121, 646, 707 | 4,852: 8, 16, 84 | 7,221: 106, 187, 576 | 905 ms | 4.03 s | 2 |
| | 2 | 20: 11, 19, 35 | 12,072: 9, 20, 110 | none | 128 ms | 2.98 s | 2 |
| Two 4K GPU images, 240 commits | 1 | 1: 658 | 239: 10, 15, 20 | none | 3.3 ms | 0.18 s | 0 |
| | 2 | 1: 54 | 239: 9, 18, 19 | none | 2.5 ms | 0.19 s | 0 |
| A new 4K GPU image per commit, 240 commits | 1 | 240: 365, 383, 620 | none | none | 88.1 ms | 0.44 s | 0 |
| | 2 | 240: 12, 14, 31 | none | none | 3.0 ms | 0.33 s | 0 |

- Ten windows imported 60% of their attachments again in Phase 1 and
  none in Phase 2. Their import time fell by 86% and the compositor's
  CPU by 26%.
- A buffer's first attachment takes its probe's import, in 11 to 54 µs
  instead of 108 to 658 µs.
- Each new 4K buffer cost the renderer about 0.86 ms in Phase 1: the
  probe and a second import. In Phase 2 it costs about 0.59 ms: the
  probe, the reused import and a 0.17 ms release once the client
  destroys it. The render thread's CPU fell from 331 to 230 ms.
- The single window's imports are unchanged. Its 11% more compositor
  CPU in Phase 2 coincides with the parallel planning.
- Both phases missed the same frames, and the p99 of the Wayland ready
  delay stayed between 34 and 289 µs. At 120 Hz on this GPU, import work
  cost no frame once nothing else shared the machine.

An earlier pair overlapped a parallel track's virtual-display sessions.
Each vkms device they added or removed sent a DRM uevent. The seat
compositor answered by probing every connector of its GPU on its main
thread, which nvidia-drm's GSP firmware path held for up to about
110 ms. That pair missed up to 15 frames per workload and is discarded.

## Wayland protocol measurements

The Swift server is the production baseline. The comparison with
libwayland-server is closed.
The [dispatch results](#integrated-protocol-after-dispatch-changes)
show lower throughput in several batches. The [isolated reader](native-render-qualification.md#isolated-reads-with-unsealed-clients)
recovered the earlier refresh at 4K, while [session results](#integrated-swift-virtual-kms-diagnostic)
still varied. These measurements support the server choice without
establishing parity. The archived workloads and allowances document
how the results were obtained.

Investigate a reproducible stall, missed deadline or resource regression
on the production Swift server with the affected workload. Reopen an
old-server comparison only if a specific decision depends on attributing
the difference to the cutover.

Keep the reference executable, task inputs and raw measurements together.
Choose a fresh output directory for each build being compared.

```sh
out=.nucleus/wayland-reference/baseline
mkdir -p "$out"
collider build benchmark.wayland.linux-x86_64 \
  --results "$out/inputs.json" \
  --output "benchmark.wayland.linux-x86_64:results=$out/results.tar" \
  --output "framework.WaylandBenchmarks.release.linux-x86_64:tree=$out/executable.tar"
tar -xOf "$out/results.tar" WaylandBenchmarks/distribution.json
```

The executable uses Collider's shared libraries. Retain the library trees
identified by the task inputs alongside the executable for replay. A benchmark
run requires the same CPU, toolchain, optimization, library versions and
workload parameters for each side of a comparison.

The [driver](../../desktop/compositor/Benchmarks/WaylandBenchmarks)
runs the production handlers on a single thread pinned within the process's
allowed CPU set. One independent socketpair client sends one batch, waits
for its responses and verifies them before proceeding. Each timing starts
before send and ends after decoding. The nested dispatch interval sums
the server's event loop, input emission, completion service and flush.
Only round-trip latency includes the wait for storage readiness. The
Swift server retains the imported snapshot through verification. Destroy
a screencopy frame after ready, since earlier destruction cancels the
write. Compare with a reference using the same two sends. Historical
single-send capture measurements cannot establish that comparison.
Setup, response checks and teardown fall outside both intervals. Measure CPU across
the sample loop. Read copier process clocks on either side and include
their deltas in total CPU. Record the copier component separately. Report
the maximum single copier `VmHWM` and the parent RSS as separate peaks.
Shared snapshot pages can appear in both. Start persistent workers and
populate reusable slots before sampling descriptor counts. Each trial
must return open descriptor and surface counts to baseline.

Each series writes `timing.json` beside its distribution, using the
same filename prefix. Sum the five reports. Check that `exchangesNS`
equals the sum of the raw samples' `roundTripNS`. Warmup includes the
initial copier trial and checks during warmup. Validation measures
post-exchange response checks, pixel and transfer checks and the per-trial
resource checks. The validation clock read follows the latency endpoint
and adds work to the enclosing CPU sample. Distribution includes
observation construction, percentiles and the final summary. Separate
JSON encoding from file writes. The remainder includes endpoint setup,
pixel seeding, connection management, sampling overhead and cleanup.
All intervals are disjoint. The series total excludes writing the
timing report itself. Keep this accounting separate from dispatch
occupancy, copier CPU and the outer Collider action interval.

| Batch | Work per exchange |
| --- | --- |
| Sync | Callback completion and ID release |
| Churn | Create 32 live regions, destroy them, then sync to flush all ID releases |
| Input | Damage and commit a surface, deliver pointer motion and frame |
| Descriptors | Transfer one memfd, create and destroy a 4 KiB pool, then sync |
| Registries | Create 16 registries on a fresh connection and receive their advertisements |
| SHM import | Attach and commit a populated 640 × 360 XRGB8888 buffer, copy 921,600 bytes and release |
| Screencopy | Capture a 640 × 360 CPU image into a poisoned SHM destination and destroy the frame |

Verify imported and captured bytes against a known pattern. The desktop
measurements separately include GPU upload, composition and presentation.

The lane runs one trial per workload in each of three iterations.
Warm up for 32 exchanges and record 1,024 at 640 × 360 and 800 × 600.
At 3840 × 2160 warm up for four and record 256. The five series cover
15 cases and retain 36,864 measured exchanges. Verify each response,
compare the entire final image of each pixel trial and check cleanup.

Calculate batches per second from the sum of round-trip durations and
nearest-rank p99 for both intervals. Each metric in `distribution.json`
is the median of three trial values. Retain every sample, including
stalls. Use these summaries for diagnosis. A 256-sample p99 is the
third slowest exchange. Establish noise with matched, repeated runs
before treating a change as a regression.

### Protocol reference

The archived comparison used ten pairs per iteration, with 256 warmups
and 2,048 samples per side for the seven protocol workloads. It compared
the median of three iterations on each side of each pair. Its one-sided
noise allowance was the nonnegative nearest-rank 95th percentile of
the ten relative regressions (`1 − second / first` for throughput,
`second / first − 1` for durations). The lane no longer estimates
that allowance or emits pair indices and sides.

The [reference distribution](../../desktop/compositor/Benchmarks/Reference/wayland-protocol.json)
covers 860,160 measured exchanges on logical CPU 2 of an i9-13900KF.
The retained Linux release archive in `.nucleus/wayland-reference/6`
includes 64 library trees verified against the Collider input manifest.

| Artifact | SHA-256 |
| --- | --- |
| Executable tree | `0fbe3ee6860e6f85d35494c7be2a1be029deb5ba7b355520fe90cd5aa27e4d51` |
| Input manifest | `cf9ad077728c0c43cd644614a7f9ba42b2308183ff7057e8bb1aca852488298a` |
| Raw results | `c0a9fa7729d996c32a959f4460c9c89e2978017c63be06320487ef6bee1e2574` |

| Exchange | Request bytes | Peak reply bytes | Median process CPU ns per batch |
| --- | ---: | ---: | ---: |
| Sync | 12 | 24 | 2,536 |
| Churn | 652 | 408 | 40,186 |
| Input | 32 | 28 | 4,333 |
| Descriptors | 36 | 36 | 4,543 |
| Registries | 192 | 3,776 | 30,181 |
| SHM import | 28 | 8 | 27,319 |
| Screencopy | 40 | 96 | 25,667 |

The largest live set in this driver is ten persistent objects plus 32
regions. The single outstanding batch bounds the reply bytes a peer must
drain. Process RSS reached 53,840 KiB before the first JSON export and
223,032 KiB across iterations including the prior exports. Measure server
memory separately during sustained connection churn. Throughput allowances
range from 0.5% to 1.7%. Short exchanges have more variable tails. Inspect
the paired raw observations for descriptors and input even when the p99
comparison passes.

### Wayland backend dispatch comparison

Keep protocol service separate from [pixel access](native-render-qualification.md#reading-a-complete-4k-image).
Run one minimal Rust frontend with `wayland-server` 0.31.14 and
`wayland-backend` 0.3.17 in release mode. Build once with the pure Rust
backend and once with the system feature linking libwayland-server
1.26.0. Verify the loaded library in each process. Run Rust, system,
system, Rust on logical CPU 2. Use ten pairs per process, 256 warmups
and 2,048 measured exchanges per side. Report the median of the 40
trial means for dispatch, pointer emission when applicable and flush.

Use the five non-pixel [request batches](../../desktop/compositor/Benchmarks/WaylandBenchmarks/Workload.swift).
Check reply size, callback and deletion order, pointer timestamps and
registry groups. Give each of 16 registries seven globals including
`wl_fixes`. This yields 4,288 reply bytes, matching the Swift candidate.
The original library reference sent 3,776 bytes. Registry throughput
depends on the advertisements sent.

| Exchange | Pure Rust µs | Rust with system library µs |
| --- | ---: | ---: |
| Sync | 1.15 | 1.14 |
| Region churn | 20.79 | 24.94 |
| Input | 1.62 | 1.57 |
| Descriptors | 2.05 | 2.19 |
| Registries | 9.47 | 17.17 |

Both runs use the same minimal handlers. They accept and close the
received descriptor, count surface commits and send pointer events.
Nucleus also performs storage validation, service budgeting and scene
work. Use the results to select experiments within Nucleus. A backend
ranking cannot predict compositor latency from these controls.

On the integrated Swift candidate, keep the same five workloads and
run the standard three iterations. Storing the binding directly in each
slot raised region batches per second from 18,509 to 18,916 at the cost
of wider vacant slots. Moving it into the identity reached 19,159 but
made owners holding handles depend on explicit cycle breaking. Discard
both variants. Revisit binding storage when a profile isolates a larger
cost while preserving independent handle and owner lifetimes.

The local archive under `.nucleus/wayland-reference/access-1` retains
the Rust source, lockfile, temporary offline Collider command and trial
summaries in `controls.tar.gz`. The `baseline`, `inline` and `compact`
directories retain the Swift input manifests, executables and samples.
These sequential diagnostics exclude the pixel workloads and do not
qualify the desktop.

### Protocol service with the isolated reader

Run the five non-pixel batches on CPU 2 with the final worker build.
Use the [backend comparison](#wayland-backend-dispatch-comparison)
statistic, the median of trial mean dispatch and flush times. Nucleus
has 60 trials per workload. These are sequential measurements with
different handler responsibilities. The Rust frontend is a minimal
protocol harness. Neither wlroots nor Smithay ran a desktop workload.

| Exchange | Swift Nucleus µs | Library Nucleus µs | Minimal pure Rust µs |
| --- | ---: | ---: | ---: |
| Sync | 3.18 | 1.17 | 1.15 |
| Region churn | 51.50 | 35.40 | 20.79 |
| Input | 7.71 | 2.98 | 1.62 |
| Descriptors | 9.52 | 2.79 | 2.05 |
| Registries | 35.32 | 13.03 | 9.47 |

Swift and Rust sent 4,288 registry reply bytes. The earlier library
server sent 3,776. The difference in advertisements confounds the
registry comparison. Pixel imports play no part in these batches.

One initial run observed an empty descriptor reply. A diagnostic rerun
and the unchanged executable then passed. An additional 983,040 timed
descriptor exchanges passed. On recurrence, record kernel readiness,
the scheduler queue and any reply on the next turn before attributing
the failure. Do not discard the failure or relax the event check.
The local `.nucleus/wayland-reference/isolated-1` archive preserves the
failure log in `dispatch` and the passing samples in
`dispatch-final/results.tar` (SHA-256
`c2f263e8c0086cc26fe474d1c3173921a20328d4c8c596f896b2d2ea6eba0957`).

### Full-image SHM reference

After the original seven workloads, the reference used the same socket peer and CPU endpoint
at [800 × 600](../../desktop/compositor/Benchmarks/Reference/wayland-shm-800x600.json)
and [3840 × 2160](../../desktop/compositor/Benchmarks/Reference/wayland-shm-3840x2160.json).
Each side used 256 warmup and 2,048 measured exchanges at 800 × 600 and
32 warmup and 256 measured exchanges at 3840 × 2160. Both used three
iterations of ten pairs. Preserve separate distributions and verify every
trial's pixels, response count and cleanup. The 276,480 timed exchanges
on CPU 2 measure the full copy in each direction, excluding GPU work.

| Size | Operation | Exchanges/s | Median trial p99 round trip (µs) | CPU ns/exchange |
| --- | --- | ---: | ---: | ---: |
| 800 × 600 | Import | 14,952 | 78.9 | 67,121 |
| 800 × 600 | Capture | 14,739 | 79.4 | 68,004 |
| 3840 × 2160 | Import | 752 | 1,674.5 | 1,328,839 |
| 3840 × 2160 | Capture | 416 | 2,854.4 | 2,415,299 |

The 128-sample pilot put the 800 × 600 p99 at the second-slowest exchange
and showed up to 25% same-build variation. The longer series reduced that
allowance below 1%. At 3840 × 2160 the import p99 remains sensitive to
outliers. Pair eight moved from 1.60 to 1.84 ms while the throughput
allowance was 1.2%. Inspect the individual tails alongside CPU and throughput
before accepting a candidate. Keep worker wait time in the round trip and
exclude it from actor occupancy. The desktop session below separately
measures commit-to-presentation latency and a region capture.

The release archive at `.nucleus/wayland-reference/shm-2` includes all 66
library trees verified against the manifest.

| Artifact | SHA-256 |
| --- | --- |
| Executable tree | `8d1408247f980cc5c2795d1437998a5344f1b180cd1f787a714d5f80350f2784` |
| Input manifest | `f30db7c12d36bc2ab1a3183e528e85a0064680c6cfe679d9b827480b0af71870` |
| Raw results | `48f8ea1a46bd101f37d499cf543d967ca450dea34c0dc935e6833d8c79a8728c` |

### Integrated Swift server diagnostic

The release driver on logical CPU 2 ran three iterations at each size.
The table takes the median of the twenty side and pair values in each
distribution. The reference comes from the archived C server. The runs
were separate, so the table cannot isolate the effect of the cutover.

| Batch | Reference exchanges/s | Swift exchanges/s | Swift service p99 µs | Swift round trip p99 µs |
| --- | ---: | ---: | ---: | ---: |
| Sync | 424,044 | 170,394 | 4.7 | 6.1 |
| Churn | 26,690 | 10,639 | 94.9 | 97.2 |
| Input | 238,964 | 88,336 | 11.4 | 13.0 |
| Descriptors | 231,849 | 64,438 | 14.7 | 17.1 |
| Registries | 60,733 | 12,108 | 87.0 | 91.8 |
| Import 640 × 360 | 36,736 | 17,198 | 24.9 | 67.4 |
| Import 800 × 600 | 14,952 | 9,442 | 25.2 | 122.5 |
| Import 3840 × 2160 | 752 | 258 | 61.9 | 4,287.1 |
| Capture 640 × 360 | — | 16,128 | 28.6 | 73.9 |
| Capture 800 × 600 | — | 9,146 | 29.8 | 130.0 |
| Capture 3840 × 2160 | — | 283 | 71.8 | 3,950.3 |

In the same process the isolated worker achieved 261 imports/s and
288 captures/s at 3840 × 2160. The respective round-trip p99 values
were 4.19 and 3.77 ms. Storage alone accounts for most of the serial
full-image cost at this size. At 800 × 600 the isolated worker reached
11,463 imports/s and 11,900 captures/s. The protocol adds a larger
fraction of the cost for smaller images.

The registry workload improved from 10,732 to 12,108 exchanges/s after
encoding immutable advertisements once per global. The remaining gap
also occurs without pixel work. Profile request decoding, per-object
lifetime, descriptor accounting and scheduler service separately from
storage. Keep the 16-registry burst and the 32-region churn cases intact.

Dispatch can yield before a capture starts its worker or before disconnect
retires a pool. The driver services queued continuations, waits for worker
readiness and verifies the frame before destroying it. After disconnect it
finishes scheduled retirement before requiring the original descriptor and
surface counts. Every protocol iteration passed these checks. The
two-send capture differs from the historical single-send workload.

The local archive at `.nucleus/wayland-reference/cutover-3` retains the
executable, all 66 library trees verified against its input manifest and
the [virtual KMS log](#integrated-swift-virtual-kms-diagnostic).

| Artifact | SHA-256 |
| --- | --- |
| Benchmark executable tree | `3ac66ce5b44bbc47da1db94a10b7de0e9044ab8517a162f3b908b8308dec243f` |
| Input manifest | `b83efb0387bfca984c73053d837a445f6cb8fc12c6d14ae3bb968d2998c5ae4e` |
| Raw results | `803f216f4aca325304509a38fa16fd7196770a285822091d3e9bc9dbaed7c34f` |
| Compositor executable tree | `50ab3885d64d4518e4cacf3666a30db054a10180fb783edba80425a223a741dd` |
| Session logs | `a0d670eb950485f8a08d7298316e4d961f3f63335afefb06e7f48964a290fd72` |

### Integrated protocol after dispatch changes

Repeat the [integrated diagnostic](#integrated-swift-server-diagnostic)
on CPU 2 with the same release driver, three iterations, all batch sizes
and unchanged checks. The last column compares throughput with the first
integrated Swift measurement. The runs were sequential.

| Batch | Exchanges/s | Service p99 µs | Round trip p99 µs | Change |
| --- | ---: | ---: | ---: | ---: |
| Sync | 214,617 | 3.5 | 5.0 | +26% |
| Churn | 15,736 | 64.6 | 66.9 | +48% |
| Input | 102,344 | 9.7 | 11.4 | +16% |
| Descriptors | 78,584 | 11.6 | 14.5 | +22% |
| Registries | 22,920 | 42.4 | 47.3 | +89% |
| Import 640 × 360 | 18,063 | 21.1 | 65.1 | +5% |
| Import 800 × 600 | 9,334 | 25.4 | 121.4 | −1% |
| Import 3840 × 2160 | 257 | 58.2 | 4,568.7 | −0.4% |
| Capture 640 × 360 | 17,714 | 23.8 | 67.1 | +10% |
| Capture 800 × 600 | 9,146 | 29.2 | 125.8 | 0% |
| Capture 3840 × 2160 | 279 | 60.1 | 4,275.7 | −1% |

The server decodes complete requests in place, looks up the sender
once, avoids allocating handles and retires immediate sync IDs without
creating persistent owners. Registry walks batch visibility and capacity
checks. Descriptor credit uses a pinned directory and a fresh sample on
first admission each round. These changes improved all five non-pixel
workloads together. Each still trails the archived library result.
Measure per-round costs separately from per-request decoding and object
creation before changing budgets. Preserve the loaded
[delivery workload](#integrated-delivery-after-dispatch-changes).

The isolated worker reached 11,562 imports/s and 11,877 captures/s at
800 × 600, and 262 imports/s and 291 captures/s at 3840 × 2160.
At 4K the median trial CPU cost per exchange was 3.91 ms for import
and 3.58 ms for capture, against 3.81 and 3.43 ms in isolation. Peak
process RSS reached 228,552,704 bytes across the run. Neither the
worker nor the protocol reached the archived 752 imports/s at 4K.

The local archive at `.nucleus/wayland-reference/cutover-4` retains the
measured binaries, all 66 verified library trees, session logs and
transfer probe logs. These measurements precede the
[timestamp regression fix](../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/PresentationTimingTests.swift).
The measured clients do not request commit timestamps.

| Artifact | SHA-256 |
| --- | --- |
| Benchmark executable tree | `ad70219f079af859a260bd0ef5b3f1333dd1c3eacc4419efa90383777c769cad` |
| Input manifest | `484ce87627212dbfb0ab4474f76b784a5bffddef427aa6fc4de4ef757187b072` |
| Raw results | `96b4933fc3dcfc0c78e333300fc2344971b40e4c4a0b3282a414db2c61c213a3` |
| Compositor executable tree | `dbd5d4029b9ca80ef4b8fe7b662e1a4aa379945283758888f52c4993f78a0acf` |
| Session and probe logs | `2c0749b381a340949084932d5a1837abcf81a93399c9ca551e63b4255ac48ba2` |

### Dispatch cost and resource lifetime

Run the five non-pixel workloads on CPU 2 with the archived three
iterations and ten pairs. First instrument the scheduler and connection
with monotonic timestamps. Report the median of 60 trial means per
workload. Intervals nest and include probe overhead.

One sync exchange took 3.34 µs in the scheduler. Polling and queueing
took 0.29 µs, descriptor credit 0.65 µs, receive 0.43 µs, request
dispatch 0.59 µs and final flush 0.55 µs. The batch creating and
destroying 32 regions took 65.95 µs in the scheduler. Its handlers
took 40.90 µs and argument decoding took 3.94 µs. Profile ownership
work separately from round overhead. Keep the first descriptor sample
and the time check between requests.

Remove the probes. Compare one weak reference per resource with one
shared table lifetime per connection. Both runs use the same shortened
driver and client checks. Rates are exchanges per second.

| Workload | Per resource | Shared | Shared service p99 µs |
| --- | ---: | ---: | ---: |
| Sync | 220,299 | 221,909 | 3.28 |
| Churn | 16,116 | 18,747 | 53.93 |
| Input | 104,815 | 107,716 | 9.14 |
| Descriptors | 79,647 | 81,181 | 11.33 |
| Registries | 24,043 | 24,933 | 38.62 |

Churn used 56.25 µs of process CPU per exchange, down from 64.96 µs.
These sequential diagnostics cannot establish small gains or parity
with the library. The local archive under
`.nucleus/wayland-reference/paired-4090-1` holds the probes and log in
`dispatch.tar.gz` and the uninstrumented inputs, executables and results
in `control` and `lifetime`.

### Full-image transfer alternatives

Three transfer-only probes used 33,177,600 bytes in a populated tmpfs
memfd. Each rotated the order after four warmups. Times below are lower
medians. These probes omit protocol, rendering and presentation.

On CPU 2, 26 reads per variant took 4.76, 4.27, 4.29 and 4.20 ms with
destination offsets of 16, 256, 2,048 and zero bytes from page alignment.
Staging through 32, 128 and 512 KiB with non-temporal stores took 3.98,
3.82 and 3.94 ms. In a second run, copying to a private memfd with
`copy_file_range` took 4.54 ms against 4.08 ms for a direct read.
Splitting each into 128 KiB requests took 4.59 and 4.14 ms respectively.

The third probe split one image into disjoint stripes on physical cores
with logical CPU IDs 2, 4 and 6. The driver ran on CPU 8. Each cell
reports elapsed time and process CPU time over 64 samples, in ms.

| Transfer | One worker | Two workers | Three workers |
| --- | ---: | ---: | ---: |
| Read | 4.08 / 4.00 | 2.70 / 5.08 | 2.31 / 6.40 |
| Write | 3.76 / 3.71 | 3.82 / 5.47 | 3.76 / 7.10 |

The write probe used `pwrite` on a controlled file. Production capture
still requires `pwritev2` with `RWF_NOAPPEND`. Keep one ordered stream per
connection. Striping consumes more CPU, competes with independent clients
and gives no write benefit. Revisit a transfer change when it can reduce
both full-image latency and CPU at the same placement while preserving
truncation safety, cancellation and buffer release.

### Isolated SHM import cost

Use the integrated Swift server on CPU 2. Select only `shmImport` at both
[full-image sizes](#full-image-shm-reference) on the socket and storage
endpoints. Preserve the warmup, three iterations, ten pairs and pixel
and descriptor checks. Each endpoint completed 122,880 timed imports at
800 × 600 and 15,360 at 3840 × 2160. Report the median trial p99 for
elapsed times and median trial CPU per exchange in microseconds.
Total CPU includes the copier.

| Endpoint | Size | Imports/s | Dispatch p99 | Round trip p99 | Total CPU | Copier CPU |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Socket | 800 × 600 | 11,912 | 91.3 | 100.3 | 84.2 | 58.9 |
| Storage | 800 × 600 | 14,630 | 75.1 | 81.9 | 68.4 | 59.1 |
| Socket | 3840 × 2160 | 724 | 1,331.9 | 1,629.5 | 1,380.0 | 1,334.4 |
| Storage | 3840 × 2160 | 750 | 33.1 | 1,593.0 | 1,332.5 | 1,315.0 |

The earlier positional socket run delivered 257 imports/s at 4K with
3.91 ms of CPU per import. The isolated reader recovered most of the
gap to the archived 752 imports/s. At 800 × 600 the socket result still
trails the reference by 20%. Peak parent RSS was 160,899,072 bytes.
The largest copier peak was 107,831,296 bytes. See the [live-session
sample](native-render-qualification.md#isolated-reads-with-unsealed-clients)
for the contribution of shared pages.

On the shared CPU, elapsed dispatch includes preemption. In a separate
4K socket run with four pairs per iteration, bracket each exchange with
`CLOCK_THREAD_CPUTIME_ID`. Of 6,144 exchanges, 109 exceeded 1 ms in
dispatch and flush. The actor used at most 80.3 µs of CPU for an entire
exchange. Preserve the elapsed tail when comparing responsiveness.

For attribution, temporarily expose Collider's existing lane trace option
to the benchmark command. Use two pairs per iteration. Record the first
dispatch boundaries in `CLOCK_BOOTTIME`. Join those intervals to CPU 2
scheduler slices in Perfetto alongside the [Tracy markers](../../bindings/wayland/Sources/WaylandServer/WaylandDiagnostics.swift).
Of 3,072 exchanges, 60 exceeded 1 ms in dispatch and flush. In all 60 the
actor switched out runnable and the copier occupied over 90% of the first
dispatch interval, with a median of 97.8%. This isolates competition on
the pinned CPU. Check the unpinned session separately before changing
worker placement. Exclude timing probes and traces from acceptance runs.

Local artifacts under `.nucleus/wayland-reference/isolated-1` retain
the import executable, inputs and samples. The three runs used different
instrumentation. Keep them separate.

| Artifact | SHA-256 |
| --- | --- |
| verified-imports/executable.tar | `89c60b38d39c6ee6344727f0f9e2b3c4d3d84c0c3000426c64abd918462aea55` |
| verified-imports/results.tar | `125d570b0699ff02fff80ee691477a65cd893f01b2ec5b50dd84e632075415ac` |
| actor/results.tar | `4516b503c70ff668b7d35173ed96d40e0b889d5205d582ff7d289bb5a901ca53` |
| `.nucleus/traces/20261212T233850.597Z/benchmark.wayland.linux-x86_64.pftrace` | `a4fa4e5527ebcf678912faa03f875b96ab88a2537ace7a2fe41b4f90946e0547` |

### Swift SHM storage measurements

The [worker driver](../../desktop/compositor/Benchmarks/WaylandBenchmarks/StorageMeasurements.swift)
runs after the socket workloads with the same dimensions, warmups, sample
counts, iterations and byte patterns. Each exchange admits one job and
waits for the scheduler to deliver its result. Include the poll in
round-trip time and exclude it from the sum of
admission and delivery intervals stored as `dispatchAndFlushNS`. Measure
process CPU over the entire sample loop. Verify pixels, outstanding snapshot
and operation charges, and descriptor counts outside the timed interval.

On this host the driver and active worker threads shared CPU 2. A worker
can preempt the driver inside the measured service interval. Treat that
interval as elapsed time, including preemption. The socket peer measures
the library server with transport and synchronous copies. The worker
measures owned storage and asynchronous handoff without protocol traffic.
Use these results to diagnose cost. Only the integrated session measures
delivery to the display.

The table compares the two endpoints in one release invocation. Each
endpoint completed 245,760 exchanges at [800 × 600](../../desktop/compositor/Benchmarks/Reference/wayland-storage-800x600.json)
and 30,720 at [3840 × 2160](../../desktop/compositor/Benchmarks/Reference/wayland-storage-3840x2160.json).
The links contain the worker distributions. Each cell gives the socket
result first and the worker result second.

| Size | Operation | Exchanges/s | Service p99 µs | Round trip p99 µs | Process CPU ns/exchange |
| --- | --- | ---: | ---: | ---: | ---: |
| 800 × 600 | Import | 13,987 / 11,134 | 112.8 / 7.4 | 125.9 / 102.0 | 71,694 / 89,816 |
| 800 × 600 | Capture | 13,764 / 11,623 | 93.9 / 7.2 | 108.2 / 104.2 | 72,988 / 86,231 |
| 3840 × 2160 | Import | 740 / 249 | 1,770.4 / 21.1 | 1,774.4 / 4,357.4 | 1,355,662 / 4,021,153 |
| 3840 × 2160 | Capture | 405 / 283 | 3,161.3 / 18.6 | 3,166.4 / 3,863.5 | 2,474,460 / 3,533,577 |

With global dispatch, serial reads spread over more than a dozen threads.
Four dedicated threads with reuse of the most recently idle worker reduced
800 × 600 import throughput variation from 40.8% to 2.0%. Actor service
fell in every workload. Single-client throughput remained lower and process
CPU higher in every workload. At 4K, review total import latency against
the integrated reader. The worker's 4K capture
round-trip p99 varied by 17.2% and the socket's 4K import p99 by 65.5%.
Keep the original protocol allowances. These diagnostics cannot relax them.

#### 4K import outliers

The 4.36 ms worker figure above summarizes trial p99s. Pooling all 15,360
imports gives a nearest-rank p99 of **11.17 ms**. The first iteration alone
accounts for all 2,564 samples over 8⅓ ms, half a nominal 60 Hz refresh.
This threshold describes elapsed storage time. It does not count missed
presentations.

| Iteration | Even / odd median ms | Pooled p99 ms | Mean process CPU ms per import | Even / odd samples over 8⅓ ms |
| --- | ---: | ---: | ---: | ---: |
| 0 | 5.20 / 10.63 | 11.39 | 7.98 | 4 / 2,560 |
| 1 | 3.95 / 4.06 | 4.41 | 4.02 | 0 / 0 |
| 2 | 3.91 / 4.03 | 4.28 | 3.98 | 0 / 0 |

To reproduce, read `WaylandBenchmarks/storage-3840x2160-wayland-{0,1,2}.json`
from the raw archive below. Select `shmImport` on both sides of all ten
pairs. Restart zero-based sample indices in each 256-sample trial. Split
`roundTripNS` by index parity and divide summed trial `cpuNS` by 5,120
per iteration. In iteration 0 the median service interval was 914 µs on
even samples and 17 µs on odd ones. The larger time outside service on
odd samples includes worker execution, scheduling and wakeup.

The [driver](../../desktop/compositor/Benchmarks/WaylandBenchmarks/StorageMeasurements.swift)
holds the previous image until the next delivery. The [worker](../../bindings/wayland/Sources/WaylandServer/WaylandShmStorage.swift)
allocates a fresh array for each read. Alternating allocation and last
release are plausible contributors. The samples lack page-fault counts,
allocation identities and worker timestamps. The
[isolated probe](#4k-destination-page-faults) separates the costs.
Preserve the per-iteration split whenever replaying this case.

The Phase 5 archive at `.nucleus/wayland-reference/workers-9` includes
66 library trees verified against the input manifest.

| Artifact | SHA-256 |
| --- | --- |
| Executable tree | `779f2565dc53fa28240ccc855ac3c9f1220f2d81fcf6978f7a1deaf302ffc7cd` |
| Input manifest | `2655f9bb2cd843498bb17384cdcbe9a5e7744a93dc9ac7df04158af1cd492e94` |
| Raw results | `7a571d8b62116eeb461ccbdc7e7503747803b9b5f7a013d69967e3e6cad25254` |

#### Post-Collider replay

The frozen workload on `d162a623` reproduced the alternating stalls.
In the first iteration the even and odd medians were 4.87 and 10.33 ms,
p99 was 10.62 ms and mean CPU was 7.60 ms per import. Exactly 2,560
imports exceeded 8⅓ ms. The next two iterations had no such samples,
p99s of 4.21 and 4.24 ms and mean CPU of 3.94 and 3.95 ms.
Keep the first iteration when comparing allocation and placement.

The local archive at `.nucleus/wayland-reference/post-collider-1`
includes all 66 library trees verified against the input manifest.

| Artifact | SHA-256 |
| --- | --- |
| Executable tree | `23e20b599d8d732dba5f4f9971a2d66ff8163bbb79c6fba65ed07866efbbd430` |
| Input manifest | `00ef58522e137813d661794b27a74632003e51a95d1ea52014179044e7b00551` |
| Raw results | `cd80ea5fb3460c59d69d959dc7f4d793eeb16ff2b8d42e8cea23ef73475203f6` |
| Virtual KMS log, plan and results | `f85f2afa1e76d89f1da36d0935618320419f4fcbba2115b9f76b1aff8c6e09bf` |

#### 4K destination page faults

The alternating slowdown comes from repeatedly losing and faulting in
the pages of the second destination. On this Linux x86_64 host with
glibc 2.44, two tight 33,177,600-byte images leave only 736 KiB in a
64 MiB heap before allocator overhead. When both fit, fresh arrays
settle onto two resident regions. When the second needs a separate
heap, releasing it can return those pages every other generation.
The same virtual address can come back without its resident pages.

An external observer sampled the frozen executable's process minor
faults and anonymous writable mappings aligned to 64 MiB during the
4K storage series. The executable and all 66 library digests matched
the [replay](#post-collider-replay). In iteration 0 a 33,312,768-byte
region repeatedly appeared and disappeared beside a 35,102,720-byte
region. Process faults rose by 23.35 million. The 20 trials including
warmup request 5,760 imports. Faulting 8,100 pages on half predicts
23.33 million faults. The later iterations had one 66,359,296-byte
region and about 31,000 further faults combined. The observed run had
2,570, 0 and 0 imports over 8⅓ ms. Sampling does not identify the earlier
allocation that left less room. Keep these diagnostics out of acceptance.

Run the [probe](../../bindings/wayland/Benchmarks/WaylandShmProbe/Probe.swift)
alone on hardware with two physical cores. The lane requires local
placement control. Hosted CI builds the program. A cached lane returns
the existing measurements. Check the run record before counting a trial.

```sh
out=.nucleus/wayland-reference/new-shm-probe
mkdir "$out"
collider build benchmark.shm.linux-x86_64 \
  --results "$out/inputs.json" \
  --output "benchmark.shm.linux-x86_64:results=$out/results.tar" \
  --output "framework.WaylandShmProbe.release.linux-x86_64:tree=$out/executable.tar"
tar -xOf "$out/results.tar" WaylandShmProbe/shared.csv
```

Each placement starts a fresh process. Each of its three iterations
uses one seeded memfd, the same access checks and tight layout, and
64 reads per mode. The control pins both threads to CPU 2. The other
processes hold another 1,920,000 bytes on the worker to cross the
boundary. This models the size of an 800 × 600 image without assuming
that the original benchmark retained one.

Results below use generations 8–63, 168 reads per row per mode. Split
even and odd within each iteration. Times are medians in milliseconds
for the read itself. The last column gives nearest-rank p99 with
fresh overlapping arrays and with two reusable arrays.

| Actor / worker CPU | Overlap even / odd | Early release | Reusable pair | Resident worker | Overlap / pair p99 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 2 / 2 control | 4.17 / 4.11 | 4.02 | 4.15 | 4.03 | 5.85 / 5.74 |
| 2 / 2 | 4.22 / 10.63 | 3.94 | 4.25 | 3.93 | 12.43 / 4.94 |
| 2 / 0 | 4.24 / 11.10 | 3.94 | 4.24 | 3.94 | 12.64 / 5.95 |
| Desktop scheduling | 4.32 / 11.48 | 4.03 | 4.26 | 3.99 | 13.64 / 5.77 |

On cold start, both CPU 2 cases incurred 8,100 and 8,099 read faults
on the first two overlapping destinations. Only the control then settled
to zero on both. With the extra allocation held in each iteration the
odd median was 10.84 ms in the first iteration and 10.59 ms in both
repeats. The stall follows available heap space across iterations.

Under desktop scheduling the overlap samples observed actor CPUs 6–8
and worker CPUs 4, 6–8, 10, 12, 20 and 28. With the extra allocation,
every odd overlap read incurred 8,099 minor faults and every even one
incurred zero. On CPU 2 odd reads used 10.63 ms of worker CPU versus
4.22 ms even. Queue, wake and delivery together took 39 µs at p99.
Releasing the odd image at the next delivery used 0.88 ms of actor
CPU and reduced allocator arena bytes by 33,312,768. This explains
why even samples had longer actor service.

Touching one byte per page before the identical read moved all 8,099
faults to that loop. On CPU 2 the loop used 6.44 ms of CPU and the odd
read took 4.51 ms. Early release, the pair and the resident worker had
zero steady read faults across placements. The pair still paid 8,099
faults on its second destination's first read in the first shared trial.
Both overlapping modes peaked at 66,355,216 bytes of destination capacity.
Preserve overlap and test bounded reuse through final consumer retirement.
This does not establish a desktop speedup or explain the library server's
post-submission misses.

CSV times are monotonic or thread CPU nanoseconds. IDs index addresses
within an iteration. Use generation to distinguish successive lifetimes.
The arena and mapped byte counts sample glibc before posting and after
replacing the previous image. Release times follow the image's own
generation, including when a reusable slot keeps its allocation. Resident
reads run in one job, with queue time on the first row and delivery and
release on the last. Each trial checks the final image, retained slots
and both accounts. Each iteration drains all charges.

Local archives under `.nucleus/wayland-reference` include the probe
from `62f0ad7e` and its nine library trees. The frozen observation used
a temporary Collider measurement lane to run the cached executable
again. Each compressed log row contains monotonic nanoseconds, process
minor faults, system CPU ticks and opaque region IDs paired with sizes.
The samples cover the storage memfd's 4K lifetime.

| Artifact | SHA-256 |
| --- | --- |
| probe-8/executable.tar | `b1f798eb34bc250521b57cd40bffb1f9fd57e3d5ee631a4c1852b5337bc05964` |
| probe-8/inputs.json | `9c2428ef9d27d497b90a29b09f50d2f964b926d68395bbfa5689e3ff241976ff` |
| probe-8/results.tar | `7aaca8eaa99b3c5644c692df5f5a7c471fbc8cda1b82a8eb7bcc146a2a70f97e` |
| probe-frozen/results.tar | `9cf6c632b80c3aae39ad4c10dcf2aff9cc7a9dca0d2612f2c63ca857ed993392` |
| probe-frozen/samples.gz | `0ecc7ffcb5fe315cbbbceb7c9fcab5b08189ca4b5fded7da3af6bd5eb7ab5208` |

### Snapshot reuse and native upload

Repeat the [storage replay](#post-collider-replay) with the previous
image held until its successor arrives. Count the idle destinations
against both budgets. The first storage-only change kept the workload
and full pixel checks. Each iteration measured 5,120 imports at 4K.

| Storage | Round trip p99 ms by iteration | Process CPU ms per image | Reads above 8⅓ ms |
| --- | --- | --- | --- |
| Frozen replay | 10.620, 4.209, 4.235 | 7.604, 3.942, 3.946 | 2,560, 0, 0 |
| Reused destinations alone | 4.250, 4.234, 4.199 | 3.877, 3.866, 3.858 | 0, 0, 0 |
| Reuse and renderer changes (`96ee4e14`) | 4.953, 5.041, 4.755 | 4.099, 4.082, 3.954 | 0, 1, 0 |

First-iteration even and odd medians went from 4.868 and 10.326 ms to
3.876 ms each with reuse alone. The final build measured 4.042 and
4.053 ms. Its one sample above 8⅓ ms took 8.981 ms. The later iterations'
p99s increased relative to the frozen replay. The alternating pattern
disappeared, but small differences between runs remain unexplained.
This driver exercises storage alone on each build.

A separate release test ran three fresh worker groups
in one process. Each read a populated memfd 102 times through the
scheduler, retaining the previous snapshot. Peak charge was 66,355,200
bytes each time. Time the last release and disconnect together and
verify zero charge. These costs depend on allocator state.

| Group | First / second read ms | Next 100 median / p99 ms | Release and disconnect ms |
| --- | --- | --- | --- |
| 1 | 13.368 / 11.194 | 4.198 / 4.503 | 3.189 |
| 2 | 15.611 / 12.366 | 3.995 / 4.388 | 0.002 |
| 3 | 5.765 / 4.170 | 3.937 / 4.316 | 0.002 |

Compare upload formats separately on the headless Vulkan renderer.
Alternate order over 44 pairs and discard four warmup pairs. Each
sample reads a 3840 × 2160 XRGB memfd into reusable worker storage,
stages a matching texture, draws to the same offscreen target, submits
and waits for completion. Check readback with zero in X. The RGBA
control swaps channels and sets alpha in place before publication.
Both paths use one 33,177,600-byte CPU image and stage the same number
of visible bytes. The [bridge](../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
borrows a strided pixmap. Graphite consumes the rows during the update.
Count this payload separately from the adapter's owned row copy.

| Path | Read ms | Convert ms | Stage ms | Draw through wait ms | Total median / p95 ms | Process CPU ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Native BGRA | 4.322 | 0 | 1.672 | 5.257 | 11.379 / 12.394 | 11.397 |
| In-place RGBA | 4.339 | 1.761 | 1.613 | 5.298 | 13.127 / 13.770 | 13.151 |

Columns use independent medians unless marked. CPU includes polling.
This serial comparison selects native BGRA. It measures neither GPU-only
time nor desktop presentation. Recheck after a change in Graphite's
staging, alpha handling or backend format. Local archives under
`.nucleus/wayland-reference/snapshot-reuse-1` include the experimental
controls and logs separately from the storage replay.

| Artifact | SHA-256 |
| --- | --- |
| executable.tar | `4d955717b8a862207d6e9ff92aa9443342053565fc6b3eb43101c235c4080230` |
| inputs.json | `347a88da3384ebbb195a4033ceed41779da7ece068f09018a95dd1455dec3bc0` |
| results.tar | `91f052135d7a65e98f02e9f29a4890e1e4e7e2fc1544a931b16d9ba38207d085` |
| boundary.tar.gz | `665fdcd12f59691f30dfea0ad220679a426c4ab38e4cd9bb9b0475d07a0af42a` |
| upload-comparison.tar.gz | `ae0d05299aa531634cd9414e257230edbabe856ad5b2d2052f873f88a6aed378` |

The final replay in `.nucleus/wayland-reference/snapshot-reuse-2`
retains all 66 library trees verified against the manifest.

| Artifact | SHA-256 |
| --- | --- |
| executable.tar | `6acd60aa3280cb61d2d30fe9dee769cf3af31e570d174c41ccfac800e3bab18e` |
| inputs.json | `1a52f587e707bc9bc75be7be81fd9046e2cdf3bc26e6f6d56b27026e55826fe9` |
| results.tar | `c290c41a004eb3d0d03cea987175ee7526ceb8cde73c7c588a9cb4ff1fd56694` |
| virtual-kms.tar.gz | `3588fc99a17bc22c72daf16035925e810deec6e44cb361ac2839256d8bf852c4` |

### Sparse SHM reads at 4K

Measure the [Swift worker](../desktop/wayland/swift-wayland-architecture.md#shm-snapshot-ownership)
through completion of a headless Vulkan draw. Use a populated
3840 × 2160 XRGB memfd with two alternating buffer offsets. Each side
has its own connection, snapshot cache, previous image and BGRA texture.
Read the full image on the control side. Supply damage on the other.
Alternate order within pairs. For each workload discard four warmups
and keep 40 pairs per repetition, three repetitions in one process.
Time admission, worker delivery, staging, drawing, submission and
completion. Generate client pixels before timing and compare the full
GPU readback to the intended image afterward.

Invert every pixel for the full control. Change a 2 × 24 caret, scroll
a 1280 × 384 rectangle up one row, or change two separated 64 × 32
rectangles at opposite corners. Supply whole affected row ranges. The
[compositor mapping](../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfaceShmDamage.swift)
runs separately in the protocol tests. Check both initial full reads
before expecting sparse transfers.

| Workload | Candidate bytes read | Full read median / p95 ms | Candidate median / p95 ms | Median paired saving ms |
| --- | ---: | ---: | ---: | ---: |
| Changing full frame | 33,177,600 | 12.68 / 14.89 | 12.72 / 13.73 | −0.03 |
| Caret | 368,640 | 12.39 / 13.78 | 7.89 / 8.93 | 4.50 |
| Scrolling | 5,898,240 | 12.54 / 13.89 | 8.62 / 9.48 | 3.86 |
| Disjoint rectangles | 983,040 | 13.02 / 15.35 | 8.19 / 8.88 | 4.80 |

All 1,056 readbacks matched including warmups. Every sparse pair
favored repair. The full control favored the candidate in 58 of 120
pairs. Its three median savings were −0.15, 0.30 and −0.03 ms.
Both paths read directly into the owned destination, copied zero
additional CPU image bytes and passed 33,177,600 bytes to Graphite
for staging each frame. The full reader always read 33,177,600 bytes.
Payload counts exclude GPU-internal copies and oracle work.
This measures serial headless latency. Keep the session and input
gates independent and repeat after a change to staging or slot reuse.

The local archive `.nucleus/wayland-reference/sparse-1/damage.tar.gz`
(SHA-256 `d11a5fa03cb9442b7ba4f5e0ca62f06d33be0dbe7aecaa45829eb0c2ad5c42fb`)
includes the temporary comparison, test dependency, sources and logs.
Run the archived fixture with `collider test CompositorRendererLinuxTests.linux-x86_64 --filter compareShmDamage --repeat 3`.
Each `SHMBAND` record gives workload index in table order, pair index,
candidate bit, bytes read, then nanoseconds for worker round trip,
stage, draw through completion, total and process CPU.

Repeat on `e768c0ce` with the final read-attempt limit. All 1,056
readbacks matched again. Median paired savings were 4.78 ms for the
caret, 3.92 ms for scrolling and 4.66 ms for disjoint rectangles. All
360 sparse pairs favored repair. The changing full frame favored the
candidate in 61 of 120 pairs with a median saving of 0.03 ms. The sign
changed between runs, leaving no evidence of a consistent full-frame gain.
The same directory holds `verification.tar.gz` (SHA-256
`52bb9aa1f65a61713b9582364f017ed07c69aef4bd86a61a933552c64dd467ae`).

## Wayland session delivery

Run the [external peer](../../integration-tests/session/Tests/SessionIntegrationTests/WaylandDeliveryTests.swift)
against the shipped session on the physical display. Keep unrelated builds
and other benchmarks idle.

```sh
collider test session-seat.linux-x86_64 --filter 'WaylandDeliveryTests|commitPhasesOnTheOwnDisplay' --repeat 3
```

The same tests check pixels and protocol behavior in the virtual KMS lane,
which reports no times. The tables in this section are dated records of
virtual runs. Collect them again on the physical display before freezing
the [baseline](#render-ownership-baseline).

For client file isolation run `collider test session-seat.linux-x86_64 --trace --filter aProfileReaderCannotHoldForegroundDelivery`.
A second connection sends a sparse 32 MiB ICC file before each loaded
key strike. Read the full extent, reject the invalid header and check
the image-description failure before reuse. Verify every foreground
presentation and capture. Alternate which side starts each of ten pairs.
Pool 250 key-press intervals per side and use nearest-rank percentiles.

| Linux vkms run | Idle median / p99 (ms) | Loaded median / p99 (ms) | Missed idle / loaded | Longest Wayland turn (ms) |
| --- | ---: | ---: | ---: | ---: |
| Actor read, `20261217T045202.237Z` | 0.128 / 0.241 | 11.869 / 14.282 | 0 / 1 | 14.330 |
| Worker, `20261217T045916.120Z` | 0.151 / 0.332 | 0.207 / 0.396 | 0 / 0 | 2.044 |

Both exploratory runs overlapped independent build activity. Neither
trace reported data loss. Peak ready delay rose from 2.13 to 10.05 ms.
The worker trace peaked at one job and 33,554,432 reserved bytes.
These measure input delivery during a read, not end-to-end frame time,
parser CPU cost or proof of fairness under combined load. Repeat idle
before applying the desktop allowances.

Three repeats without a competing build (`20261217T051000.598Z`) gave
idle/loaded p99 0.277/0.418 ms and zero/two missed deadlines. The longest
worker slice occupied a CPU for 150 ms. Filling the array directly with
256 KiB reads removed the zero-fill pass. Three more repeats
(`20261217T051152.910Z`, task `bcca6ea524ff`) gave idle/loaded median
0.126/0.171 ms, p99 0.228/0.324 ms and zero/one misses. Peak service was
1.194 ms and peak ready delay 3.438 ms. Over 750 jobs, median read,
invalid-header validation and total worker duration were 7.815 ms, 0.988 µs
and 8.855 ms. The longest worker still took 96.152 ms. Both traces
reported zero data loss. These controls left deadline variance unresolved. Query with

```sql
SELECT t.name, count(*), max(c.value)
FROM counter c JOIN counter_track t ON t.id = c.track_id
WHERE t.name GLOB 'Wayland display peak *'
   OR t.name IN ('Wayland service (ns)', 'Wayland ready delay (ns)')
GROUP BY t.name;
SELECT name, value FROM stats WHERE severity = 'data_loss' AND value > 0;
```

Run the controls and the combined case in one invocation with
`collider test session-seat.linux-x86_64 --trace --filter 'XwaylandStalls|inputPresentationAndCapture|aProfileReaderCannotHoldForegroundDelivery'`.
The combined case stops the session's X server during each loaded
half, resumes it afterward and applies the same blocked-reader,
connection churn and request bursts as the protocol pressure control.
The stalled handshake and atom-reply tests cover the case where XCB is
actually waiting. The session workload alone cannot prove a pending call.

Swift 6.4.3 trace `20261217T052541.704Z`, task `d0696bb0bb11`, used the
same virtual 60 Hz output. All input, presentation and pixel checks passed.
Input intervals below are in milliseconds. Misses count output targets
across the measured cycles.

| Condition | Keys | Median | p95 | p99 | Max | Misses |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Protocol control idle | 500 | 0.125 | 0.159 | 0.192 | 0.335 | 0 |
| Protocol pressure | 500 | 0.424 | 0.755 | 2.108 | 3.278 | 2 |
| Profile idle | 250 | 0.128 | 0.189 | 0.273 | 0.457 | 0 |
| Profile pressure | 250 | 0.169 | 0.257 | 0.317 | 0.333 | 1 |
| Combined idle | 250 | 0.127 | 0.175 | 0.212 | 1.195 | 1 |
| Combined pressure | 250 | 0.558 | 0.731 | 1.294 | 3.204 | 1 |

Protocol traffic alone raised the median by 0.299 ms and produced the
longest input tail in this run. Different sessions prevent assigning
the difference to one producer. Across six X server setups the channel
peaked at 15 queued commands. The longest setup took 6.791 ms, worker
command 8.058 ms, flush 0.015 ms and actor delivery 0.375 ms. For these
counters use the same query with `t.name GLOB 'Xwayland *'`. File jobs
peaked at one with 32 MiB reserved. Peak Wayland service was 3.108 ms
under protocol pressure and 1.097 ms in the combined session. No trace
loss was reported.

#### Client isolation and frame timing

Swift 6.4.4 on the same virtual 60 Hz display, with the RTX 4090 shared
with the desktop and no concurrent build, reproduced occasional misses
on both sides. Trace `20261217T053857.068Z` showed a 3.70 ms render turn
against 3.69 ms lead. The longest Wayland service in the preceding 40 ms
was below 0.20 ms. In `20261217T054337.809Z`, all three controls missed
one target idle and none loaded. Keep the variation visible.

Reducing the request quantum from 128 to 32 in `20261217T054529.108Z`
cut combined loaded completion-drain p99 from 569 to 299 µs. Total
drain time rose from 440 to 465 ms over 250 cycles. Three loaded
frames missed their targets. Their scheduled-to-ready costs exceeded
the previous 64-frame maximum by 1.21, 1.41 and 1.07 ms. Adding the
recent cost range to the wake lead still missed one target in
`20261217T054837.550Z`. Reject that estimator. The 2.21 ms render turn
included 1.48 ms of backend finalization.

In that trace, number the measured presentations from one in each session.
Finalization exceeded 0.5 ms at 88, 216, 344 and 472 under the combined
protocol and at 106, 234, 362 and 490 in the profile session. Both series
include idle samples. The trace identifies the interval around target
finalization, without isolating a driver call. Wake for pending fixed-grid
work using two windows of 64 costs. Only the latest window selects a
target. Check both the first spike and the next three on replay.

Match the `Response` log's monotonic start and end to trace intervals.
Count one press, matching presentation and checked capture per cycle.
Use `runtime.completion_drain` for the actor's completion batch and
`Wayland service (ns)` for individual turns. Compare the same pair
index and load across revisions. A 25-sample nearest-rank p99 is its
maximum. Keep idle and loaded populations distinct. Inspect finalization
in order with

```sql
WITH frames AS (
  SELECT track_id, ts, value, row_number() OVER
    (PARTITION BY track_id ORDER BY ts) AS frame
  FROM counter JOIN counter_track t ON t.id = track_id
  WHERE t.name = 'swift.renderer.frame.fence_export_ns'
)
SELECT track_id, frame, ts, value FROM frames WHERE value > 500000;
```

For the measured ordinals above, filter timestamps to measured intervals
inside the CTE before numbering.

In `20261217T055222.346Z` (task `9e9ef0bdcc74`) all 2,000 foreground
cycles passed with no missed targets or trace data loss. Combined
finalization still reached 1.27–1.50 ms at the same four ordinals.
The following table reports milliseconds, with response measured
directly from key injection to the matching presentation.

| Workload | Count | Key p50 / p95 / p99 / max | Response p50 / p95 / p99 / max |
| --- | ---: | ---: | ---: |
| Protocol idle | 500 | 0.124 / 0.167 / 0.212 / 1.064 | 11.824 / 15.600 / 31.634 / 32.171 |
| Protocol pressure | 500 | 0.212 / 0.269 / 0.318 / 0.676 | 13.163 / 31.957 / 32.082 / 32.132 |
| Profile idle | 250 | 0.126 / 0.164 / 0.202 / 0.240 | 15.246 / 15.743 / 15.817 / 16.529 |
| Profile pressure | 250 | 0.171 / 0.258 / 0.301 / 0.307 | 15.497 / 18.479 / 26.346 / 27.958 |
| Combined idle | 250 | 0.129 / 0.167 / 0.216 / 0.275 | 10.742 / 14.725 / 14.894 / 14.939 |
| Combined pressure | 250 | 0.287 / 0.426 / 0.681 / 0.808 | 11.204 / 14.947 / 15.132 / 23.393 |

Against `20261217T054337.809Z`, median paired p99 changes for loaded
key, response and completion-drain duration were −5%, −4% and −18%
for profile and −51%, −40% and −48% for combined. The combined
completion batch peaked at 0.647 ms, down from 2.304 ms. Total time in
those batches rose from 440 to 451 ms over 250 cycles. This measures
elapsed occupation, not CPU time. Pooled profile response p99 rose from
20.314 ms despite the improved median pair. A profile's completion
changes the injection phase of the next cycle. Preserve those tails when
testing service classes. No pre-migration X stall distribution exists.
These comparisons use the same loaded controls and do not reset the
protocol allowances.

The first 37 protocol-pressure responses exceeded 21 ms. The startup
composition estimate reached 15.96 ms. Selecting a later target can
lengthen a response without missing that target. Keep the cold responses
in the distribution. Check the start of the
cost window separately from steady-state throughput.

Two more ten-pair replays, `20261217T055412.654Z` and
`20261217T055445.189Z`, gave combined loaded key p99 of 0.523 and
0.408 ms. Across all three combined sessions, 750 cycles per side
completed without a missed target, lost key, changed X server during
a stall or incorrect capture. Profile-only loaded p99 was 0.290 and
0.243 ms. That control missed one target across 750 loaded cycles and
none idle. In the last loaded pair of the second replay the reactor
reported 2.192 ms to resume the actor, an empty 0.36 µs completion drain,
a 0.644 ms render turn and 2.768 ms lead. Retain this case for
[desktop scheduling](../desktop/desktop-handoff-qualification.md#service-budgets).
There is no zero-miss guarantee for the executor. These measurements
cover virtual KMS and do not establish physical display latency.

The untraced full session lane `20261217T055712.618Z`, key
`6e6b868f9fa3`, passed 75 tests across 17 suites. Idle / loaded misses
were 0 / 1 for protocol, 0 / 0 for profile and 1 / 0 for combined.
Both 4K full-image and changed-row runs missed one target each in
delivery and again in composition. The 4K phase sweeps missed two
and one for full images without and with keys, and one and zero for
changed rows. Keep these output costs separate from peer service.

The original delivery session runs three warmup cycles, then ten pairs of 25 cycles per side.
The original workload measures an evdev key strike to receipt of the corresponding
`wl_keyboard.key` press, a populated 640 × 360 XRGB8888 memfd commit to the
monotonic timestamp in its presentation feedback, and a 64 × 64 output-region
capture from request to receipt of `ready`. Verify the center pixel after
each capture. Wait for buffer release before writing the next image. A
screencopy request follows each presentation, so the two intervals share
the same refresh cadence.

The [reference samples](../../integration-tests/session/Reference/wayland-delivery.csv)
and [distribution](../../integration-tests/session/Reference/wayland-delivery.json)
use the Linux x86_64 release build with Swift 6.4.3, libwayland 1.26.0,
kernel 7.3.0-15-generic and one vkms output at 16,665,556 ns per refresh.
For each side take the median over its 25 cycles, then the median over
three sessions at the same pair index. Use the same relative regression
rule as the protocol measurements. The distribution also reports the
nearest-rank p99 across all 1,500 cycles and the presentation and missed
deadline counts for each session.

The second case repeats the same measurement with three additional peers.
Before each input, one sends 1,024 syncs and validates the 2,048 replies
after capture. Another offers the same burst without reading and is
replaced on disconnection. A fresh connection sends a memfd with its
registry request, waits through the foreground cycle, creates and destroys
a 4 KiB SHM pool with that descriptor, synchronizes and disconnects.
This measures delayed protocol delivery. The [storage fixtures](../../bindings/wayland/Tests/WaylandServerTests/WaylandRetainedCommitTests.swift)
separately hold an admitted transfer while another client presents. Repeat
that delay on the integrated server during desktop qualification.

The [loaded samples](../../integration-tests/session/Reference/wayland-pressure.csv)
and [paired distribution](../../integration-tests/session/Reference/wayland-pressure.json)
record 1,500 presentations with zero missed deadlines. Each loaded session
replaced 50 blocked peers including warmup. Median keyboard latency rose
from 0.173 ms at idle to 0.601 ms under load. Compare each condition with
its own distribution. Keep deadline counts separate from latency because
the input interval changes where the next commit falls within the refresh.

#### Desktop scheduling

Keep the same workload and separate observed scheduling delay from
composition. In `20261217T055222.346Z` an early 15.96 ms scheduled-to-ready
cost kept the clock of that time rejecting otherwise useful targets. Six idle
and 37 loaded protocol responses exceeded 21 ms. The [clock](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
now starts a frame early enough for that peak, but aims a frame asked for
late by the last cost alone.

In `20261217T061742.033Z` protocol response p99 was 15.408 / 15.458 ms
idle / loaded, with zero / one over 21 ms. Combined loaded key p99
was 0.434 ms, but response p99 rose to 18.681 ms. Other builds overlapped
parts of this exploratory run. The 1.25–1.32 ms combined finalizations
at 88, 216, 344 and 472 remained. The loaded miss in pair 7 instead
included a 2.685 ms actor resume against 2.743 ms lead, a 0.854 ms
render and 31 µs finalization. The actor waited only 1.76 µs runnable.
Its DispatchWorker waker ran 2.677 ms immediately before waking it.
The trace does not identify the code running on that worker. Ordinary
resume p99 was 35–36 µs. Isolating the reactor signal wait on the main
actor still produced a 2.678 ms tail in `20261217T061056.058Z`. Leave
executor placement unchanged. Collect worker stacks if this recurs.

In the four compositor sessions align the seven Wayland counters by
ordinal within each process after checking for trace loss. There were
64,976 turns, no duplicate source within a round and no skipped round
between a runnable return and the same source's next turn. Combined
ready delay was 165 µs p99 and 2.13 ms maximum. Combined service was
68 µs p99 and 1.15 ms maximum. A cooperative 500 µs turn cannot preempt
an operation. Inspect the longest operation before reducing the quantum.

In `20261217T062030.409Z` restrict the combined session to three logical
CPUs across core types. Verify the mask in the compositor as described
in [service budgets](../desktop/desktop-handoff-qualification.md#service-budgets).
The compositor reported three CPUs and two copy workers. All 250 cycles
on each side completed with verified captures. Idle / loaded key p99 was
0.713 / 2.849 ms with one / zero missed targets. The mask also affected
the harness and child processes. This tests progress under contention.
Unrestricted snapshots showed 16–18 compositor threads including 5–7
DispatchWorkers, eight threads bearing the process name and three named
Vulkan threads. The restricted snapshot had 17 threads including eight
DispatchWorkers. Worker admission does not cap runtime or driver threads.
Graphite recording still shares the actor, with separate startup warmup,
image decode, file, XCB and copy jobs. Count the shell, Xwayland and
foreground client separately when measuring whole-session CPU.

The final virtual KMS replay `20261217T064254.395Z` (key `8c235012ac6e`)
completed all 2,000 cycles on the RTX 4090 at a 16.666 ms period.
No other Collider build was active. Perfetto reported no data loss
and 67 skipped perf samples. Use the frame and scheduler counters
for this comparison. Times below are milliseconds.

| Workload | Key p99 idle / loaded | Response p99 idle / loaded | Misses idle / loaded |
|---|---:|---:|---:|
| Protocol | 0.183 / 0.402 | 15.873 / 15.312 | 1 / 0 |
| Profile | 0.304 / 0.340 | 15.754 / 19.530 | 1 / 1 |
| Combined | 0.196 / 0.324 | 15.739 / 19.343 | 0 / 0 |

One idle and no loaded protocol responses exceeded 21 ms. The idle
miss started rendering about 0.10 ms before the target and spent
0.464 ms in the render turn. The profile misses in loaded pair 5 and
idle pair 9 took 2.214 and 3.708 ms to render against 2.030 and
2.634 ms lead. Combined finalization still took 1.26–1.43 ms at the
same four ordinals. Across 64,869 turns no source ran twice in one
round or skipped a round while continuously runnable. Combined loaded
response p99 rose from 15.132 ms in the isolation reference even as
key p99 fell. Recheck injection phase and target choice on immutable
revisions before claiming an overall latency improvement.

The untraced session lane `20261217T064348.853Z` (key `0967147e5cc2`)
passed its 75-test run across 17 suites. The physical seat cases and
Windows Graphite through Xwayland were skipped. No measured protocol,
profile or combined cycles missed a target. One full-image 4K series
missed two targets. The remaining full-image, changed-row and phase
sweeps reported zero misses.

### Full-output SHM session reference

The `WaylandDeliveryTests/fullImage` cases use the same warmup, pairs and
aggregation. Each requests a scale-one virtual output with a custom 60 Hz
mode and verifies the actual dimensions. The client commits a full-size
XRGB8888 image, waits for presentation and release, requests the entire
output and checks the returned extent and alternating center color. They
now check pixels only. The records below are end-to-end times of the
library-backed server from when the lane reported them, including renderer
work and virtual display pacing.

| Source and output | Refresh ns | Keyboard median ms | Presentation median / p99 ms | Capture median / p99 ms | Missed deadlines by session |
| --- | ---: | ---: | ---: | ---: | --- |
| [800 × 600 samples](../../integration-tests/session/Reference/wayland-full-800x600.csv) · [distribution](../../integration-tests/session/Reference/wayland-full-800x600.json) | 16,579,074 | 0.195 | 17.97 / 19.26 | 14.41 / 15.70 | 0, 0, 0 |
| [3840 × 2160 samples](../../integration-tests/session/Reference/wayland-full-3840x2160.csv) · [distribution](../../integration-tests/session/Reference/wayland-full-3840x2160.json) | 16,671,946 | 0.198 | 30.51 / 47.43 | 12.60 / 30.22 | 36, 47, 38 |

The 4K reference is provisional. The first three sessions missed 121
deadlines across 1,502 output presentations. A subsequent library-backed
session missed 233 of 500. Ten consecutive groups of 25 commits took
roughly 47 ms at the median instead of 30 ms, while median capture stayed
near 13 ms. The 800 × 600 keyboard pairs varied by up to 36.9%.
These distributions are unsuitable as acceptance thresholds. The
frame counter includes cursor-only flips. For a current regression,
check actual video or client presentations, elapsed refreshes and
missed targets separately. Keep the region workload distinct from
full-output delivery.

### Integrated Swift virtual KMS diagnostic

The cutover replay passed all 44 virtual KMS tests. The RTX 4090 used
PRIME scanout with NVIDIA 620.73.04. Keep this full-suite run separate
from the [isolated delivery runs](native-render-qualification.md#isolated-reads-with-unsealed-clients).
Each row reports median and nearest-rank p99 in ms across 500 cycles.
First refresh counts client intervals no longer than one period. Misses
count flips late against the selected target.

| Cutover workload | Keyboard | Presentation | Capture | First refresh | Misses / presentations |
| --- | ---: | ---: | ---: | ---: | ---: |
| Region, idle | 0.169 / 0.409 | 17.97 / 19.07 | 14.78 / 15.51 | 4 | 0 / 500 |
| Region, pressure | 0.610 / 0.749 | 17.34 / 18.50 | 14.77 / 15.48 | 12 | 0 / 501 |
| Full 800 × 600 | 0.173 / 0.495 | 17.97 / 18.77 | 14.40 / 15.59 | 14 | 0 / 500 |
| Full 3840 × 2160 | 0.192 / 0.442 | 14.38 / 33.62 | 13.31 / 16.43 | 270 | 3 / 500 |
| Full 3840 × 2160 with frame timing | 0.193 / 0.339 | 14.16 / 31.66 | 12.87 / 15.85 | 361 | 0 / 500 |

The separate timing run cannot isolate the cause of the difference.
The local archive
`.nucleus/wayland-reference/isolated-1/cutover-replay.tar.gz`
(SHA-256 `fcb5f6b4c48afbc82c24bf15365b7b3988f33c162a04b9514a5c79afc65f5169`)
retains the raw cycles, session logs and build records.

#### Earlier integrated server

One complete session suite exercised the integrated server. Each row
summarizes 500 cycles on the isolated virtual seat. Durations are the
median and nearest-rank p99 over the raw cycles, in milliseconds. The
last column uses the output presentation counter, including cursor flips.

| Workload | Keyboard | Presentation | Capture | Misses / presentations |
| --- | ---: | ---: | ---: | ---: |
| Region, idle | 0.159 / 0.391 | 18.29 / 20.81 | 14.54 / 15.07 | 1 / 500 |
| Region, pressure | 1.278 / 1.667 | 17.21 / 18.52 | 14.31 / 15.00 | 0 / 500 |
| Full 800 × 600 | 0.151 / 0.331 | 17.83 / 19.10 | 14.74 / 15.88 | 0 / 500 |
| Full 3840 × 2160 | 0.205 / 0.398 | 29.71 / 46.93 | 13.70 / 30.88 | 76 / 501 |
| Full 3840 × 2160 with frame timing | 0.197 / 0.472 | 29.55 / 46.52 | 13.88 / 30.99 | 85 / 500 |

All cases verified input, presentation and captured pixels. The idle
region missed once and pressure raised input latency. The 4K results
retain the long presentation tail. This run alone cannot attribute the
misses to a server change.
This run does not establish document portal access. The isolated environment
denied a FUSE mount during the intentional session cleanup failure test.

### Integrated delivery after dispatch changes

The complete virtual KMS suite passed all 44 tests. Use the same units,
sample count and presentation counters as the
[first diagnostic](#integrated-swift-virtual-kms-diagnostic).

| Workload | Keyboard | Presentation | Capture | Misses / presentations |
| --- | ---: | ---: | ---: | ---: |
| Region, idle | 0.170 / 0.433 | 18.64 / 19.67 | 14.09 / 14.87 | 0 / 500 |
| Region, pressure | 0.606 / 0.810 | 17.91 / 18.99 | 14.14 / 15.97 | 0 / 500 |
| Full 800 × 600 | 0.181 / 0.434 | 17.88 / 21.36 | 14.52 / 15.82 | 0 / 500 |
| Full 3840 × 2160 | 0.212 / 0.401 | 29.28 / 46.44 | 13.51 / 30.37 | 29 / 501 |
| Full 3840 × 2160 with frame timing | 0.226 / 0.431 | 29.55 / 45.29 | 13.51 / 30.88 | 14 / 500 |

Loaded median keyboard latency fell from 1.278 ms to 0.606 ms. The
archived library median was 0.601 ms. The 4K presentation tail remains.
In the separate timing session all commits preceded the target, 12 of
14 misses were late at readiness and no pipelines compiled. Median
start-to-commit time was 4.94 ms on misses and 2.63 ms on hits. Median
commit-to-ready time was 12.20 and 11.51 ms respectively. Keep both
intervals in the [fresh upload comparison](#resident-images-fresh-uploads-and-capture-at-4k).

The [RTX 4090 comparison](native-render-qualification.md#full-image-delivery-on-the-rtx-4090)
isolates a later target choice from a late flip. Report the distribution
of elapsed refreshes alongside missed targets when diagnosing a delay.

### Fixed-refresh lead at 4K

The first integrated timing run missed 85 of 500 targets. Every frame
committed before its target. Of the misses, 83 became ready after target.
The clock used the same cap for choosing a target and starting work. It
left up to 1 ms unused after the previous flip even when the cost history
called for the full interval.

Let a fixed-refresh output spend the full interval composing when needed.
Never start before the demand or timer. With the optimized protocol
implementation held fixed, three timing sessions ran with the revised
clock, then three with the earlier clock. Each session timed 500 frames
at 16,671,946 ns per refresh. Each column lists the three session values.

| Clock | Misses | Median target minus ready, ms | Median presentation, ms | Presentation p99, ms |
| --- | --- | --- | --- | --- |
| Revised | 4, 3, 3 | 2.33, 2.11, 2.06 | 29.83, 29.75, 29.62 | 31.23, 31.13, 31.22 |
| Earlier | 2, 5, 11 | 1.38, 1.49, 1.50 | 29.25, 29.17, 29.34 | 30.18, 30.36, 43.42 |

Every miss in these sessions was late at readiness. Earlier starts bought
more time before target and raised median commit-to-presentation latency
by about half a millisecond. Both clocks missed fewer targets than the
initial run. Repeat in alternating order before attributing changes in
miss rate or tail latency to the clock.

### Virtual KMS replay after Collider

On the [replay build](#post-collider-replay), idle region, loaded region
and 800 × 600 each had zero misses in 1,500 presentations. At 3840 × 2160
the three 500-frame sessions missed 235, 207 and 238 deadlines. Pooled
presentation median and nearest-rank p99 were 30.79 and 47.67 ms.
Capture took 12.79 and 30.47 ms. The higher miss count recurs even with
the library server. Keep the original reference provisional.

The delivery filter also matched the timing suite in the same source
file. Analyze its three separate sessions independently. Among 1,500
matched compositions, 259, 275 and 241 missed in successive sessions.
All 775 misses committed before target and 753 became ready after it.
None compiled pipelines. This reproduces the post-submission variation
independently of the Swift server's isolated import stalls.

### Virtual KMS replay with native BGRA

On `96ee4e14` the production server still used libwayland. The
[native upload](#snapshot-reuse-and-native-upload) changed the renderer.
The Swift worker cache ran only in the separate storage measurements.
Each row pools the client samples from three sessions of 500 cycles.
The output counters include incidental presentations.

| Workload | Keyboard median ms | Presentation median / p99 ms | Capture median / p99 ms | Misses by session |
| --- | ---: | ---: | ---: | --- |
| Idle region | 0.206 | 18.51 / 19.77 | 14.11 / 14.98 | 0, 0, 0 |
| Loaded region | 0.593 | 17.95 / 20.25 | 14.06 / 15.60 | 1, 0, 0 |
| 800 × 600 | 0.186 | 18.03 / 19.36 | 14.39 / 15.64 | 0, 0, 0 |
| 3840 × 2160 | 0.200 | 30.37 / 47.39 | 12.53 / 30.04 | 69, 74, 92 |

The loaded region missed once in 1,501 output presentations. The slowest
cycle took 0.587 ms for input, 34.816 ms for presentation and 13.092 ms
for capture. A separate repeat with `--filter inputPresentationAndCapture
--repeat 3` had no misses in 1,500 idle and 1,500 loaded presentations.
The first miss remains unexplained. Keep it visible against the zero-miss
gate. The [archive](#snapshot-reuse-and-native-upload) includes both logs.

The separate timing suite matched 1,500 compositions at 4K, with 27,
81 and 87 misses. All 195 committed before target. Of those, 188 became
ready after target and none compiled pipelines. The delivery run's 235
misses fall between the original 121 and the post-Collider replay's 680.
Keep the reference provisional and repeat on matched builds before
attributing the change to an upload path.

### Virtual KMS replay after SHM overlap

The [overlap work](../desktop/wayland/swift-wayland-architecture.md#shm-snapshot-ownership)
changed the Swift candidate and shared readback handling. Both replays
used the production libwayland server. The second build checked the
length of the borrowed rows through Swift's span for Android portability.
Each row pools three sessions of 500 delivery cycles.

| Build and workload | Keyboard median ms | Presentation median / p99 ms | Capture median / p99 ms | Misses by session |
| --- | ---: | ---: | ---: | --- |
| `5bd4c317` idle region | 0.189 | 18.52 / 20.86 | 14.04 / 15.09 | 0, 1, 0 |
| Loaded region | 0.607 | 17.78 / 20.08 | 14.17 / 15.05 | 0, 0, 0 |
| 800 × 600 | 0.183 | 17.95 / 19.33 | 14.46 / 15.96 | 0, 0, 1 |
| 3840 × 2160 | 0.205 | 30.68 / 47.11 | 12.58 / 30.46 | 7, 30, 20 |
| `5c50c3f2` idle region | 0.185 | 18.49 / 21.91 | 14.15 / 15.23 | 0, 0, 0 |
| Loaded region | 0.623 | 17.59 / 20.02 | 14.30 / 15.03 | 0, 0, 0 |
| 800 × 600 | 0.173 | 17.73 / 19.24 | 14.66 / 15.42 | 0, 0, 0 |
| 3840 × 2160 | 0.212 | 30.57 / 47.57 | 12.62 / 30.28 | 53, 76, 75 |

The first build's slowest idle presentation took 33.921 ms. Preserve
the unexplained idle miss against the zero-miss gate. The 4K output
counters recorded 57 misses in 1,501 presentations and 204 in 1,502.
Keep the reference provisional. These runs cannot establish the effect
of the candidate's asynchronous SHM access.

In the separate timing sessions the first build missed 49, 137 and 19
of 500 matched compositions. The second missed 91, 18 and 50. Every
miss committed before target. Readiness was late on 200 of 205 misses
and 156 of 159 respectively. Neither run compiled pipelines.

### Resident images, fresh uploads and capture at 4K

Use `residentAndFresh4K` from the [inspector procedure](#frame-inspector).
Retain the seed, discard block zero and join each remaining timestamp in
the opacity log to a unique flip. Rotate A–D in each of 12 measured
blocks per session. A capture must wait for new damage. An immediate
copy once returned the earlier image while fresh SHM was pending.
The two center references on December 17 were RGB 2e2f2f and 28292b.
Require exact agreement between resident and fresh presentations for
each opacity on this configuration.

In trace 072508 UTC on the shared RTX 4090 and virtual 60 Hz output,
each row had 288 matched presentations across three sessions. All met
their ready targets, all requested conversion and none compiled a
pipeline. Perf skipped 39 samples with no reported loss. Times are ms.
Report the nearest-rank distribution for latch to ready and medians
for the other stages.

| Case | Latch to submission | Submission to ready | Transfer GPU | Graphite GPU | Latch to ready p50 / p95 / p99 / worst |
| --- | ---: | ---: | ---: | ---: | --- |
| A. Resident | 0.590 | 1.795 | absent | 0.496 | 2.402 / 2.903 / 3.616 / 3.644 |
| B. Fresh | 0.690 | 3.075 | 1.503 | 0.496 | 3.797 / 4.478 / 4.891 / 5.002 |
| C. Resident with capture | 0.617 | 1.900 | absent | 0.597 | 2.544 / 3.063 / 3.731 / 3.868 |
| D. Fresh with capture | 0.719 | 3.165 | 1.512 | 0.597 | 3.899 / 4.534 / 4.852 / 5.871 |

Each fresh attachment submitted 33,177,600 bytes. Read both Vulkan
transfer timestamps after the existing fence without waiting. They
bracket transfer-stage work including dependencies. Transfer can start
before the KMS commit. Do not add its duration to the ready interval.
The extra cost follows upload while the measured draw interval stays
flat at fixed capture state. A prior replay at 071905 UTC had one
late captured fresh frame, ready 79 µs after target. Preserve that
miss when comparing repeats.

Trace 073437 UTC added attempt reasons, scheduler coverage and resource
accounting. All 1,152 measured dispatches had complete thread-state
coverage. Median running times for A–D were 0.540, 0.671, 0.643 and
0.783 ms. Maximum runnable delay was 14.041 µs and maximum blocked
time 171 µs. Across the three sessions the compositor used 3.001,
2.914 and 2.948 CPU seconds through the final sample including startup.
Its process high-water marks were 618832, 618504 and 618284 KiB.
These exclude other processes and do not measure device memory.
All 1,353 accepted requests including setup flipped and five were
unchanged. All reported no candidate. Perf skipped 47 samples and
lost 129 records. Exclude that run from sampled stack attribution.

**Historical control.** On `5c50c3f2` a temporary variant of the [delivery client](../../integration-tests/session/Tests/SessionIntegrationTests/WaylandDeliveryTests.swift)
held one populated 3840 × 2160 XRGB buffer constant. Alternate the
surface alpha multiplier between `0xf0000000` and `0xb0000000` and
damage the full surface every commit. Either leave the texture resident
or reattach the released buffer to force a fresh import. Exclude client
pixel generation. Send 35 ms after the previous presentation. For
capture, negotiate the buffer first and send the copy in the commit
batch. Require equal presentation and capture timestamps. All 576
captures returned the same center pixel for each opacity across both
paths.

Use the table order A through D. Rotate eight-frame groups through
ABDC, BCAD, CDBA and DACB. Discard one warmup block of four groups,
then record 12 blocks per session for three sessions. Match by output
and presentation timestamp. Each row contains 288 frames. Times are
independent medians from the compositor clock, except the indicated
nearest-rank p99. Commit marks display submission.

| Case | Start to commit ms | Commit to ready ms | Start to ready median / p99 ms | Misses by session |
| --- | ---: | ---: | ---: | --- |
| A. Resident | 0.505 | 9.251 | 9.769 / 13.802 | 0, 0, 0 |
| B. Fresh | 2.664 | 15.004 | 17.838 / 23.777 | 92, 88, 89 |
| C. Resident with capture | 0.515 | 9.407 | 9.993 / 14.400 | 0, 0, 0 |
| D. Fresh with capture | 2.676 | 16.130 | 18.968 / 24.364 | 96, 94, 90 |

All 1,152 frames had 15.672 ms of scheduled lead. All 549 misses
committed before target and 548 became ready late. No pipelines compiled.
Compare group medians within each block. A fresh attachment increased
start-to-ready time in all 36 blocks with and without capture. The median
increase was 7.764 ms without capture and 8.577 ms with it. Adding
capture increased the same interval by 0.493 ms on resident frames
and 0.682 ms on fresh ones. These differences measure the effect on
presentation readiness. Capture delivery can finish later.

Repeat with capture **after** presentation as in the delivery workload.
Alternate AB and BA with one warmup block. Aim to send 19.3 ms after
presentation, waiting for the preceding capture when necessary. Keep
all 24 sends that started over 0.5 ms late. In three sessions, resident
frames missed 0 of 288 and fresh attachments missed 59, 48 and 42 of
96 per session. The start-to-ready medians were 7.505 and 15.553 ms.
The paired increase was 8.022 ms and positive in all 36 blocks. Even
among sends within 0.5 ms, fresh frames missed 140 of 269 and resident
frames missed 0 of 283.

The reference router copied newly attached rows before queueing the
image. The [integrated router](../../desktop/compositor/Sources/CompositorWaylandRuntime/RouterSurfaceSceneDriver.swift)
queues the worker's immutable snapshot.
[Frame recording](../../backends/skia/Sources/Renderer/render/RenderCoreFrameRecording.swift)
stages coalesced uploads after target validation, on the drawing recorder.
In the sequential comparison the paired increase was 2.095 ms from
composition start to display commit and 5.953 ms from commit to readiness.
Investigate staging, queue wait, transfer and dependent drawing separately
before moving work earlier. The test changes the whole attachment path.
It cannot isolate GPU transfer time or predict gains from a new backend.
Opacity, pacing and capture order affect the workload. Keep these miss
rates separate from the opaque delivery reference.

The local archive at `.nucleus/wayland-reference/overlap-1` retains both
replays and the temporary test sources with their logs. Run each variant
with `collider test 'session-kms.*' --filter residentVersusUpload --repeat 3`.
Each `probe_ns` row records zero-based case, high opacity, desired and
actual send, presentation, capture observation and center pixel, then
the scheduled, start, scene, commit, ready and target times and pipeline
count. The sequential variant records capture duration in place of the
observation timestamp and checks the pixel inside the delivery client.

| Artifact | SHA-256 |
| --- | --- |
| virtual-kms.tar.gz | `491ef49b2cf78a85227d45ee2fb42b281031043c45012efcc0b9bb1dfbe746d8` |
| comparison.tar.gz | `5fe3632c06edaab4de8560b22227127604f6ae1dd58ee8d89a9a039c943cc236` |
| sequential.tar.gz | `477f69d012f8125a46e58e2a23175987b88b2ca73756af2973a41c248de7d0e3` |

### Diagnosing full-output misses

Run `collider test session-seat.linux-x86_64 --filter commitPhasesOnTheOwnDisplay`
separately. Control event recording adds work. Match each presentation
feedback timestamp to the same output and timestamp in the compositor's
frame events. Keep the eight values from each `Wayland composition ns=`
record in [column order](../../integration-tests/session/Reference/wayland-composition-3840x2160.csv).
Zero denotes an absent optional timestamp. Count a miss when presentation
falls more than half a refresh after the target. Compare target minus
ready time separately from target minus commit time.

Join each `Wayland selection ns=` record by its first value, the same
presentation timestamp. The other four values are the first redraw
request consumed at the tick, the time the winning target was armed,
the earliest permitted composition time and the selection cutoff for
the preceding refresh. Zero denotes no request on timer-only frames
or no skipped grid interval. A timer can arm before demand arrives.
Demand during an outstanding commit can precede arming. Compare the
earliest permitted time with the cutoff to measure how much earlier
work would have to arrive. Count a previous refresh as a candidate
only if the measured start-to-ready duration, subsequent
[commit work](native-render-qualification.md#one-start-rule) and commit
margin also fit. Confirm any improvement with actual flips.

The records below come from a virtual 60 Hz display. At 3840 × 2160 the
[clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
scheduled all 500 compositions at its maximum lead of 15.672 ms. All
committed before target and none compiled pipelines. Of 209 misses, 204
became ready after target. Of 291 hits, one became ready after target.
Median commit-to-ready time was 13.302 ms on misses and 11.735 ms on
hits. Median ready time shifted from 1.084 ms before target to 0.593 ms
after it. Crossing this boundary costs a refresh. The observations locate
the variation after submission on this virtual output. They do not isolate
a GPU or driver cause. Repeat this diagnostic when the miss distribution
changes and retain matched idle runs for any desktop decision.

The [verification run](../../integration-tests/session/Reference/wayland-full-verification.csv)
recorded zero misses in 500 presentations each at idle and under pressure,
one in 500 at 800 × 600 and 191 in 501 at 3840 × 2160. Its separate
[diagnostic session](../../integration-tests/session/Reference/wayland-composition-verification.csv)
recorded 79 misses in 500 presentations. All 79 were late at readiness.
The verification CSV calls its samples `timing`. Never pool them with the
reference, which ran without event recording.

## Desktop responsiveness

Use this procedure for changes to the desktop's [owners and handoffs](../architecture/bitmeadow-runtime-architecture.md#owners-and-handoffs)
and the [shared renderer](rendering-architecture.md).
It defines qualification work. The existing Wayland measurements above
remain the protocol and session references. Their key-to-client interval
ends at event receipt. A separately submitted image cannot establish how
long a key took to become visible.

### Follow an input through a displayed frame

Use an independent client that changes a known pixel pattern in response
to a numbered input. Record the kernel sample, acquisition, policy delivery,
client observation, responding commit, latch, revision publication,
preparation, queue wait, recording, GPU submission and completion, atomic
acceptance, page flip and client feedback. Give each observation the
relevant surface, output, generation and sequence identities. Record
coalesced samples, cancelled revisions, skipped targets, discarded feedback
and unpresented commits separately. A later unrelated frame cannot close
the sample. Count every offered input, including those with no response.

For the cursor, correlate the authorized position with the actual cursor
or combined flip and confirm the hotspot in the displayed image. Report
kernel input to flip separately from input to light. Physical input-to-light
claims require a calibrated external sensor or synchronized camera and
a reported uncertainty. Neither a submitted atomic request nor a client
timestamp establishes visible light. Keep capture instrumentation out of
timing runs when it changes the path. Use matched pixel verification runs.

Use the [platform time base](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks).
Record calibration and error before comparing clock domains. Compute
ready-to-run delay separately from execution time and wall-clock waiting.
Trace owner, source, admission and wake times, queue occupancy and oldest
age, service rounds, lock waits, worker utilization, retained storage and
outstanding obligations. Avoid raw keys, text, credentials and file content.
Record trace drops. Repeat incomplete traces before drawing conclusions.

### Workloads and expected progress

Run deterministic interleavings with virtual time and controlled fixture
dependencies first. Run the shipped session through the normal interfaces
of the [session tiers](../architecture/bitmeadow-runtime-architecture.md#session-testing).
Inject internal stalls only in fixtures. Use external clients, CPU load,
ordinary session transitions and system traces in the installed product.

| Controlled condition | Required observation |
| --- | --- |
| UI actor busy for 500 ms | A published spring and fling keep moving on configured surfaces. No user callback runs off its owner. Resume delivers each completion once. |
| Compositor policy stalled | Previously authorized output work and kernel event processing progress. No invented focus, lock acknowledgement or new client commit appears. |
| Recording stopped | Healthy input and protocol service continue. Display events and eligible cursor-plane moves progress. |
| GPU completion held | No premature reuse or feedback. Control and unrelated ready devices progress. A dependent output preserves the last permitted image. |
| One flip withheld | Other ready outputs keep their cadence. The stalled CRTC accumulates bounded state and resumes with current content. |
| X reply and file jobs held | A native foreground client continues. Worker and retained-result caps hold through delayed delivery and cancellation. |
| Protocol burst and churn | Rotate healthy connections while another floods, stops reading or withholds acknowledgements. Measure per-source service gaps. |
| CPU workers saturated | Fill preparation and background queues independently. Show reserved service for control and input under the qualified CPU allocation. |
| External CPU and GPU contention | Run a foreground workload on the same GPU and saturate the permitted CPUs. Record both client and compositor progress, scheduling delay, deadline loss, power and thermal state. |
| Scene replacement | Publish thousands of revisions with one changed leaf, then full invalidations. Bound copied payload, live bytes, retirement backlog and presentation age. |
| Lock or device loss | Interrupt each handoff, including after kernel acceptance. Drain old uses, reject stale generations and verify secure coverage before lock acknowledgement. |
| Idle after saturation | Stop all producers, drain accepted work, return to the expected cache and descriptor baseline and measure idle wakeups. |

Combine the highest-cost scene, peer pressure, cursor motion, capture and
mixed refresh. Include direct scanout and composition on different outputs,
both shared and separate render and display devices where available.
Repeat each overload through recovery. Separate driver or hardware limits
from runnable work delayed on an owner. Preserve the evidence for both.

### Acceptance and reporting

1. Fix the runtime, hardware, CPU allowance, display modes, render and
   display devices, driver, workload, offered rate, warmup, measurement
   duration, tracing policy and seeds. Record any scheduler hints and
   observed GPU clocks. Use optimized builds without sanitizers
   for timings. Run race, ownership and memory checks separately.
2. Capture at least ten matched same-build pairs before a migration. Freeze
   the one-sided 95th percentile allowance per metric using the protocol
   rule above. Alternate run order for at least ten matched candidate pairs.
   Keep the original baseline and the immediate predecessor for cumulative
   drift. Investigate unstable results before accepting a budget.
3. Report p50, p95, p99, maximum, sample count and misses per workload,
   output and path. Use a dedicated long run with at least 100,000 samples
   per reported population for p99.9. Label smaller populations insufficient
   for that percentile. Never pool a slow output with a fast one. Record
   raw observations, dropped work and censored waits alongside percentiles.
4. For supported load require no additional deadline misses, no missed
   eligible service rounds and median paired regressions within allowance
   for p99 input delivery, input to corresponding presentation, actor
   occupancy, prepared-frame age and foreground throughput. Use absolute
   differences for zero baselines. Set explicit service and memory ceilings
   before testing. Compare idle wakeups, power, CPU, peak bytes and
   foreground frame times before accepting scheduler tuning.
5. For forced stalls, declare the affected resources and allowed degradation
   beforehand. Require exact lifetime and security behavior, bounded queues,
   forward progress on independent work and recovery without replaying stale
   state. Report actual deadline misses on constrained resources. Never
   count an omitted frame as a successful deadline. Recheck normal load
   after saturation and retain the failure schedule as a regression.

Store raw measurements and build inputs as Collider artifacts. Link a
summary with the scenario, comparison, limitations and decision from the
owning phase. Hardware claims use the [seat record](../desktop/compositor/compositor-hardware-qualification.md).
