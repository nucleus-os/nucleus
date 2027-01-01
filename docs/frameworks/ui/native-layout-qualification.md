# Native layout qualification

Compare engines only on traces that produce the same geometry. Keep the
cost of a logical solve separate from pixel alignment and from applying
frames to live views. Use each host's own results to budget Swift layout.

## Application layout comparison

Use [UI Basics](https://github.com/nucleus-os/samples/tree/ed43e65/ui-basics)
as an independent SDK example. Its column uses intrinsic control sizes,
wrapping text and a growing list. Only the track places a child by hand.
The Linux SwiftPM build and a checked Windows launch through Proton
passed with SDK 0.0.5 and CLI v0.0.4. The 792 × 566 capture showed the
controls, track and nine row titles. This checks initial presentation.
Interaction, resize, scaled text and native Apple comparisons remain open.

The [application cases](../../../frameworks/ui/Tests/UITests/LayoutTests.swift)
reproduce two observations without the samples checkout.

1. Set only the flow and gap on an existing view. With start alignment
   the list disappeared and the track fit only the ball. Explicit stretch
   gave both children the available width. The test compares the plain
   view with the stretching default of `View(flow:)`.
2. Offer a short button 744 points across a column. With `alignSelf` set
   to start the button still measured 744 points wide in the trial.
   Both native tests reproduced a natural width of 64 and an offered
   width of 744. Measuring the title in the whole offered width gave
   that width back. Keep the public measurement override and constrain
   the intrinsic size of the truncating title. Check narrow constraints
   and explicit stretch too.

The [Mac stack comparison](../../../platforms/macos/Tests/MacHostTests/MacStackLayoutTests.swift)
uses required container dimensions. An unconstrained AppKit root
expanded during compression, so check the actual offered size first.
Compare two or three intrinsic leaves on both axes, centered across
40 points, with four-point gaps and zero insets. Use 40-point leaves
or, for proportional filling, lengths of 24, 56 and optionally 40.
Offer 84, 104, 64 and 84 points for a pair and 128, 158, 98 and
128 for three. All four [stack distributions](bitmeadow-ui-api-contract.md#layout-model)
matched `NSStackView` in these cases. Run both left to right and right
to left. At each size a hit at the center of each AppKit frame reached
the corresponding child in both hierarchies. The last leaf has lower
compression resistance. The first has lower hugging in the filling
pair and all three-child cases. AppKit grew that leaf before expanding
gaps and compressed the weaker leaf before enforcing equal shares.

Also compare how a label, editable field and button with six-point
gaps adjust to 28 extra points and eight missing points in a row.
Each system keeps its own text and bezel metrics. With no intrinsic
width on `NSTextField`, summing its sentinel value as a width collapsed
the field and compressed the label. Give that field the Nucleus field's
preferred width at the same hugging and compression priorities.
Both rows now put the entire change into the field and return to their
original widths. This checks allocation, not typographic equivalence.

Wrap a 12-point title above a flexible body with six points of spacing
in a 480-point column. Change the live text scale from 1× to 1.5× and
back, setting AppKit's font to the corresponding size. At each scale
offer widths of 240, 104 and 240 points. AppKit
and Nucleus each gave the title its measured height and the remaining
height to the body. Both titles grew at the smaller width and returned
to their original height. At 104 points both grew with the scale and
shrank back to the original height. A hit at the bottom trailing corner
reached the body in both systems. In a row of two equal-width labels, align
two 12-point lines next to one 18-point line. Both systems aligned
the requested first and last baselines within 0.001 points. Keep
the font metrics and absolute baseline heights local to each system.

The [membership test](../../../frameworks/ui/Tests/UITests/AccessibilityTests.swift)
starts a Japanese composition in a field beside three buttons. Remove
one button, hide another, move the last before the field and switch
from a row to a column. Check the surviving hierarchy, visible frames
and accessibility order. The field keeps its identity, focus, input
client, marked text and selection.

The UI suites also exercise tie breaking and direction reversal. Replay
all 409 generated histories both with explicit flex and with filling as
the default. Compare every edit with a fresh solve.

On Linux CPU 6, the deployed live runs `priorities-base-a` and
`priorities-base-b` preceded the priority change. In `priorities-a` and
`priorities-b` the median change in paired mean p50 across 42 ranked
rows was −0.2%. All four runs met 34 of 38 budgets. Cold first edit and
removal and the feed and 341-node removals still miss. These runs cover
the default priority path before the button change. Keep the difference
from the earlier [static comparison](#static-programs) open for diagnosis.

For Swift stacks, compare the deployed live run `3686c6f2` after the
button sizing fix with `1c7d8544` and `ea06e6e2` on the same CPU.
All three met 33 of 38 budgets. The median change in ranked p50 against
the single reference was −0.06% using the mean of the later pair. The
pair was 2.07% slower than the priority pair. Display scheduling also
changed between runs, so these comparisons cannot isolate stack cost.
The additional miss was a leaf edit in the 341-node tree. Its p99 was
5,713 and 5,964 ns in the priority pair, 7,225 ns before stacks and
9,318 and 11,936 ns after, against 7,031 ns. The corresponding p50
before and after stacks held at 4,629 and 4,628 / 4,608 ns against
5,250 ns. Keep this tail open.

The [custom container tests](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
place three overlapping children in reverse order. A repeated size query
uses the cached answer and delivers no frames. Arrangement delivers in
native order. After changing the middle child's intrinsic width, only that
child measures and receives a frame. A separate nested case skips the
unaffected container callback and defers a membership edit made during
measurement. Exercise direction reversal, insets, absolute positioning,
exclusion, compaction, 260 levels of nesting and a switch to grid and
back. The [baseline test](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
offers a wrapping child 32 then 90 points. Its container's first baseline
stays at 13 and the last moves from 27 to 15. These cases check skipped
callbacks and delivery. A changed custom parent still builds a placement
list for its children.

Keep the 260-level case in `sanitize.address.core-layout-lifetime`.
Constraint resolution once exhausted the Linux stack because the
recursive measurement kept its temporary storage across child calls.
With resolution in a separate call, the instrumented x86_64 prologue
of `measureChild` reserves 1,824 bytes. Both measurement and placement
finish at the original traversal limit.

The deployed Linux CPU 6 runs `8b343a39` and `b889ce33` after adding
custom containers exercise the existing layouts. Against the Swift stack
pair above, the median change in paired mean p50 across 42 ranked rows
was −0.97%. The intervening publication and button changes are included.
All 6,675 steps in each retained memory trace kept their measurement
counts. The first mount in 15 fixtures added two or three allocation
requests and three removal steps added two each. Other steps matched.

The two runs met 31 and 34 of 38 budgets. Cold first edit and removal
and the feed and 341-node removals missed twice. Three p99 misses in
the first run passed on the second. Grid intrinsic sizing measured
195,107 / 130,890 ns against 159,520 ns, grid resize 134,654 / 90,152 ns
against 118,105 ns and the 341-node leaf edit 8,287 / 6,404 ns against
7,031 ns. The [later Linux runs](#linux-scorecard) met all 38 budgets.

### Default layout after publication changes

The deployed Linux CPU 6 runs `e4a0a2a5` and `3338b3d2` used the same
executable and reference engines. Only the run label changed between
measurement tasks. Against the pair before priorities, the median change
in paired mean p50 across 42 ranked rows was −0.07%. Against the custom
container pair it was −0.69%. All 6,675 retained steps matched the custom
pair in both measurement and allocation counts. The extra allocations
on mount and removal relative to the original pair remain.

The runs met 34 and 33 of 38 budgets. Cold first edit took 29.35 / 29.42 µs
at p50 against 7.41 µs. Cold, feed and 341-node removals also missed
both times. The 341-node leaf edit missed once at 7,508 ns p99 against
7,031 ns. The live comparison won 10/36 common and 2/6 grid operations
twice. All 23 common and four grid operations that lost twice also lost
twice before priorities.

### Observation cost

Keep the solver and the view hierarchy fixed. On Linux CPU 6 compare
the deployed control `bec6a734bf` with `10eb5499fd`, calling the same
layout hooks directly. The driver uses a subclass for every node.
Tracking even empty hooks registered a private read for cancellation.
One sibling edit took 38 allocation requests and a flex growth took 76.
Both fell to zero. The direct control met 38/38 budgets and its median
p50 ratio across 42 ranked operations was 0.343× the original.

With [one observed property update](bitmeadow-ui-api-contract.md#automatic-observation),
runs `e331d6b9ac` and `126f69d8c0` met all 38 budgets at both percentiles.
The median ratio of the pair's mean p50 to the control was 0.342×.
All 6,675 retained steps kept their measurement counts. The
[view pass control](../../graphics/render-benchmarking.md#property-updates-through-drawing)
checks the cost including the initial property pass and drawing.

| Live operation | Before p50 µs | After p50 µs | After p99 µs | Allocation requests before → after |
| --- | ---: | ---: | ---: | ---: |
| Cold mount | 9,779 | 4,171 / 4,172 | 4,506 / 4,450 | 108,041 → 9,678 |
| Cold first edit | 29.76 | 4.26 / 4.35 | 6.32 / 6.80 | 44 → 1 |
| Cold removal | 4,523 | 859 / 861 | 914 / 925 | 16,384 → 5,464 |
| Feed removal | 147.2 | 30.3 / 30.4 | 37.1 / 44.4 | 580 → 194 |
| 341 removal | 258.7 | 52.1 / 52.0 | 74.3 / 56.8 | 1,024 → 342 |
| Grid intrinsic | 117.9 | 11.0 / 11.1 | 12.7 / 12.5 | 1,846 → 3 |

The [split clock](#solver-comparison-inside-nucleusui) isolates work
after delivery. On grid intrinsic sizing its p50 fell from 103.99 µs
(`a893e352c8`) to 1.50 µs twice (`716a91fc68` / `8893933556`). The
[same-view control](#reference-engines-on-the-same-views) measured
117.82 µs end to end (`8f1861a972`), then 11.09 / 11.15 µs
(`d273375ab2` / `790df499b7`). Each pair reused its driver binary.

The six live losses in both runs were mounts and removals. Four clean
operations, three limits edits and percentage resize remained unresolved.
The only lost lead against the [earlier delivery pair](#edits-and-frame-delivery)
was the clean words operation. It measured 36 ns at p50 in both runs,
unresolved against Starlight.
The [construction review](../../graphics/render-benchmarking.md#view-lifetime)
subsequently confined registrations to `ViewPropertyUpdating` views.
The live driver calls layout directly. It measures neither the first
property pass nor drawing.

### Application interactions

For each shared arrangement record the axis, distribution, alignment,
spacing, insets, child measurements and available size. On macOS compare
the same inputs with [NSStackView](https://developer.apple.com/documentation/appkit/nsstackview).
Use fixed intrinsic test leaves to isolate allocation from font metrics.
For ambiguous ties state the Nucleus rule explicitly.

The [interaction tests](../../../frameworks/ui/Tests/UITests/AccessibilityTests.swift)
exercise two arrangements from the [samples](https://github.com/nucleus-os/samples/tree/5e9777f)
on Linux and macOS. They run against the current framework in memory.
The external applications keep their published SDK pins.

- **Field Notes.** Fill a 320 × 240 column with an editor and a list
  of 40 newest-first notes. Each row is 60 points high. Prepend two
  notes while scrolled 13 points into row 10. Selected note 28 moves
  from index 11 to 13. Its label, view, accessibility identity and
  scene frame survive. An explicit scroll to the top shows note 41.
  Revealing the selection brings note 28 back into view.
- **Cape Solis.** Switch from a 360 × 640 column with a 320-point
  image to a 720 × 480 row with a 346-point image and back. In the
  remaining space, leave 162 points above the scroll view for the
  header, editor and heading. Stretch across both axes with no gaps
  or insets. The seven-row document keeps its 97-point offset. The
  editor's accessibility frame and hit target follow its new bounds.

Both cases preserve focus, marked text and the insertion point.
The [AppKit comparisons](#application-layout-comparison) check shared
stack rules. Keep presentation timing in the physical qualification lanes.

### Shell layout trials

The Linux [bar tests](../../../desktop/shell/Tests/ShellProductTests/BarViewTests.swift)
place a 40-point clock at 180.75 on a 401.5-point bar. Adding an
88-point taskbar, changing margins and reversing direction leave it
there. A vertical bar centers the same widget on the other axis and
hits it at its new position. A tray growing from 40 to 72 points moves
its left edge from 350 to 318 and the capsule follows it.

The [shortcut tests](../../../desktop/shell/Tests/ShellProductTests/ShortcutGuideTests.swift)
change the longest binding in one of two lists. Check the shared action
edge after resizing and reversing direction. With 32 bindings at 1.75×
text scale, scroll to the last action, then switch to the window menu
and check the accessible children. The independent list keeps its original
frames. The [shell](../../desktop/shell/shell-architecture.md#shortcut-alignment)
can express both cases with the public layout API. These tests exercise
logical geometry and input. Physical presentation remains separate.

## Mutation to presentation

Check the [structural contract](bitmeadow-ui-api-contract.md#structural-performance-contract)
across layout, publication and rendering in one Swift application. Run
on Linux and macOS. Keep the layout scorecard, the
[publication comparison](../../graphics/render-benchmarking.md#batch-acceptance)
and the [renderer controls](../../graphics/native-render-qualification.md#incremental-scene-and-display-checks)
as separate evidence. The [publication pixels](../../graphics/render-benchmarking.md#publication-pixels)
match fresh scenes on Vulkan and Metal. The [combined run](#swift-list-under-glass)
exposed a full walk. The [repeat](#retained-frame-results) bounds planning
work for the three edits on both hosts.

1. Warm a list under glass. Edit one visible label without changing its
   size. Repeat with a wrapping edit that moves later rows. Translate a
   retained layer without changing layout. End with an unchanged turn.
   First grow only an unrelated retained subtree at fixed depth, then
   grow the number of affected rows. Hold an earlier compiled scene
   across an edit.
2. Follow each mutation through its accepted transaction, scene revision,
   frame attempts and display outcome using [frame attribution](../../graphics/render-benchmarking.md#frame-attribution).
   Account for coalescing, refusal and retry. Record work in each owner
   even if it runs off the UI thread or outside the application.
3. Count visits, measurements and changed frames in layout, layer edits and
   copied bytes in publication, recompiled records and effect reads in
   preparation, and damaged area, wakes and submissions per output.
   On the Nucleus desktop repeat across two outputs with a change local
   to one. Compare geometry with a fresh solve and pixels with a full redraw.
4. Measure each complete mutation to its first confirmed presentation
   under [matched physical conditions](../../graphics/render-benchmarking.md#acceptance-and-reporting).
   Report median, p99, eligible misses and missing evidence using the
   [host timing rules](../../graphics/application-render-qualification.md#window-frame-timing).
   Calculate percentiles from whole samples. A receipt alone leaves
   visibility unknown.

**Gate.** At fixed impact, increasing unrelated content adds no work
proportional to its size in any stage. Explain growth on the wrapping
edit by the rows and reads affected. A translation reuses drawing.
The desktop leaves the other output asleep unless it has work of its own. A clean
turn publishes nothing. Retry preserves the change and teardown returns
resources to baseline. Investigate regressions in the complete interval
even when each local comparison passes.

Repeat with mixed Swift and React roots during
[native layout Phase 6](native-layout-plan.md#phase-6--qualify-mixed-roots-and-incremental-work).
Measure React commit and binding costs separately with the Swift run as
the control.

### Swift list under glass

**December 29, 2026 UTC. Initial failure on both hosts.**
For a text edit the [window](../../../integration-tests/rendering/Sources/RendererScenes/MutationWindow.swift)
measured one row, visited five views during publication, recompiled one
layer and drew eight operations in each four-row case. Growing a static
square from 100 tiles to 10,000 took the plan from 108 operations to
10,008. Even moving an accent with no layout, paint or filter reads
paid for the whole scene.

The same [list](../../../integration-tests/rendering/Sources/MutationScenes/MutationList.swift)
runs on both displays and in the [pixel check](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/MutationPixels.swift).
After fullscreen settles and 18 warmup edits, signal the resting window.
Repeat a same-size text edit, wrap or unwrap and a four-point translation
120 times each, driven by frame callbacks. Finish with an unchanged turn.
The large case subdivides the same square at fixed depth. The rows case
returns to 100 tiles and grows the column from four rows to ten.

Run these selectors on their owning machines. Coordinate physical
display use first. The display tests check the fixture, accounting and
attribution. Compare small, large and rows to judge scaling. Use the
[plain and motion controls](#reusing-window-surfaces) to separate material
work from final output work.

| Collider test lane | Filter | Evidence |
| --- | --- | --- |
| `gpu-drm.linux-x86_64` | `mutationMatchesFreshScene` | Vulkan `20261229T192753.823Z-1196702462` |
| `apple-gpu.GPUViewportTests.macos-arm64` | `mutationMatchesFreshScene` | Metal `20261229T192800.315Z-1439284362` |
| `session-kms.linux-x86_64` | `mutationStaysOnOneOutput` | Two virtual outputs `20261229T193007.735Z-98510397` |
| `session-seat.linux-x86_64 --interrupt-desktop` | `ApplicationSceneTests/mutationToPresentation` | Linux `20261229T192909.965Z-2366540727` |
| `mac-display.macos-arm64 --interrupt-desktop` | `ApplicationSceneTests/mutationToPresentation` | macOS `20261229T192913.892Z-3362751931` |

Three controls mattered before measuring.

- A synthesized black fill at the material's opacity covered the glass.
  The attachment now supplies opacity once. Each text change filters
  the content below the material. The first grid placement overlapped
  the sampling halo. Moving it beyond the reads kept drawing constant.
  The pixel check requires a filter, disjoint reads and a changed image.
- Each of six successive states in all three cases matched independent
  row and label geometry and a cold 2× redraw byte for byte on each GPU.
  A rejected text edit left the revision and paint count intact. Retry
  committed once. A held compiled view retained its appearances while
  the new one matched a fresh walk. A clean turn made no commit.
  Layers and paint registrations returned to baseline after reclamation.
- On two virtual outputs, 12 edits initially caused 12 unchanged frame
  attempts on the neighbor. The [output demand fix](../../graphics/native-render-qualification.md#output-demand)
  brought those to zero with zero presentations there.

**Work per edit.** Row counts measure calls and changes at the list's
layout boundary. Visits count the publisher's view traversal. Detached
bytes count populated layer-table slots held across an edit, excluding
spare capacity, allocator overhead and separate drawing resources.
Measure them offscreen to keep old readers and comparison walks out of
the timed application. The display runs count material source pixels
including the halo, not memory traffic. Read counts below are medians.

| Case | Edit | Rows measured / moved or resized | Visits | Snapshots / translations | Detached bytes | Recompiled | Drawn | Read pixels Linux / Mac |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Small | Text | 1 / 0 | 5 | 1 / 0 | 14,720 | 1 | 8 | 54,756 / 256,036 |
| Large | Text | 1 / 0 | 5 | 1 / 0 | 15,800 | 1 | 8 | 54,756 / 256,036 |
| Small | Wrap | 1 / 4 | 8 | 2 / 3 | 14,720 | 5 | 8 | 69,732 / 312,708 |
| Large | Wrap | 1 / 4 | 8 | 2 / 3 | 15,800 | 5 | 8 | 69,732 / 312,708 |
| Rows | Wrap | 1 / 10 | 14 | 2 / 9 | 30,080 | 11 | 14 | 84,708 / 369,380 |
| Small | Move | 0 / 0 | 3 | 1 / 0 | 3,200 | 1 | 2 | 0 / 0 |
| Large | Move | 0 / 0 | 3 | 1 / 0 | 14,920 | 1 | 2 | 0 / 0 |

Text and wrap each registered 136 paint bytes and repainted one picture.
The wrap changed the first row's height and translated the rest. The
damaged area tracked the filter reads. The move reused the painting and
damaged 576 pixels on Linux and 2,304 on the Mac. A move detached one
partially populated leaf in the small grid and a fuller one in the large
grid. The number of records in that leaf rose from 3 to 15.

**Physical results.** One optimized run per host at fixed 120 Hz,
automatic clocks, ordinary desktop load, no load worker or GPU trace.
Linux used the RTX 4090 for Vulkan and HDMI-A-2 scanout at 3840 × 2160
with NVIDIA 620.85.02 image timing on 7.3.0-15-generic. The M2 Ultra
used Metal at 2560 × 1440 points with 5120 × 2880 backing. These are
diagnostic samples. A migration still needs [matched trials](../../graphics/render-benchmarking.md#acceptance-and-reporting)
and clock observations.

Each row has 120 mutations, accepted revisions, submissions and successful
retirements. Times are milliseconds. Take nearest ranks of the whole
interval from the Swift mutation to the first attributed presentation.
Linux supplied Wayland estimates. The Mac supplied drawable presented
times. The Mac rows case discarded two text and ten wrap submissions.
Exclude those from latency. Neither host had receipts, pending feedback,
cancellations or lost records. The logs retain one `observation` per
attempt with the edit time, window, generation, serial, revision,
callback, submission end, planning duration, retirement, presentation,
sequence, uncertainty, outcome and completion time in nanoseconds
where applicable.

| Host | Case | Edit | Shown | Mutation to presentation p50 / p95 / p99 / max | Planning p50 | Callback to submit p99 |
| --- | --- | --- | --- | --- | --- | --- |
| Linux | Small | Text | 120 | 9.55 / 10.11 / 10.30 / 15.95 | 0.31 | 3.30 |
| Linux | Large | Text | 120 | 42.19 / 43.40 / 43.75 / 50.46 | 26.33 | 43.95 |
| Linux | Rows | Text | 120 | 9.45 / 10.80 / 10.93 / 11.01 | 0.34 | 3.91 |
| Linux | Small | Wrap | 120 | 9.59 / 10.14 / 16.68 / 17.20 | 0.31 | 3.14 |
| Linux | Large | Wrap | 120 | 42.32 / 43.34 / 43.64 / 43.73 | 25.64 | 36.21 |
| Linux | Rows | Wrap | 120 | 9.49 / 10.78 / 10.89 / 10.91 | 0.33 | 2.52 |
| Linux | Small | Move | 120 | 9.60 / 10.15 / 15.95 / 17.36 | 0.30 | 2.19 |
| Linux | Large | Move | 120 | 42.16 / 43.37 / 43.55 / 43.61 | 25.55 | 38.65 |
| Linux | Rows | Move | 120 | 9.43 / 10.91 / 10.98 / 10.99 | 0.33 | 2.31 |
| Mac | Small | Text | 120 | 24.21 / 24.38 / 24.77 / 24.87 | 1.87 | 6.81 |
| Mac | Large | Text | 120 | 109.00 / 112.70 / 112.84 / 113.78 | 36.19 | 47.31 |
| Mac | Rows | Text | 118 | 24.14 / 24.42 / 24.69 / 32.54 | 2.01 | 7.04 |
| Mac | Small | Wrap | 120 | 24.22 / 24.33 / 24.70 / 32.33 | 1.99 | 6.97 |
| Mac | Large | Wrap | 120 | 106.03 / 110.01 / 110.47 / 110.82 | 36.01 | 47.37 |
| Mac | Rows | Wrap | 110 | 24.15 / 24.38 / 24.81 / 32.37 | 2.07 | 7.49 |
| Mac | Small | Move | 120 | 24.22 / 24.37 / 24.92 / 32.28 | 1.88 | 5.34 |
| Mac | Large | Move | 120 | 108.97 / 113.01 / 113.43 / 113.47 | 35.87 | 50.40 |
| Mac | Rows | Move | 120 | 24.13 / 24.38 / 24.83 / 31.00 | 2.06 | 5.54 |

Eligible misses remain unknown on both hosts. None of the 359 adjacent
pairs per case supplied the independent sequence or uncertainty bounds
needed to count slots. The Linux desktop presented 360 frames and made
one unchanged attempt per case. It counted two missed compositor deadlines
in the small case and zero in the others. Those counters cannot establish
application eligibility. The first Linux callback timestamp predates
the pause for the start signal. Its duration includes idle time. The
mutation intervals start after that pause.

### Retained frame results

**December 29, 2026 UTC.** The same list now passes the structural
scaling check on both hosts. The [draft](../../../frameworks/rendering/Sources/FrameExecution/PreparedFrame.swift)
still describes 108, 10,008 and 114 operations. It replaces only the
affected ranges in the [accepted plan](../../graphics/rendering-architecture.md#per-output-frame-plans).
The [planner controls](../../graphics/native-render-qualification.md#incremental-frame-planning)
also grow the number of distinct paintings independently of geometry.

Each row gives the counts on both hosts. Visits include ancestors.
Coverage checks equal operations lowered. Copies charge full command
leaves. Comparisons count both old and new appearances. The repair
tests candidate operations against the pixels needed, including filter
reads. All cases made zero further paint or effect registry lookups in
the draft. Text and wrap still register one new painting.

The [frame controls](../../graphics/native-render-qualification.md#incremental-frame-planning)
and UI suites passed on Linux in `20261229T200922.409Z-3444281870` and
macOS in `20261229T200826.265Z-619714755`. Vulkan
`20261229T200937.882Z-164498910` and Metal
`20261229T200948.861Z-1956227339` checked reuse, damage and fresh pixels.
Linux `20261229T201118.152Z-826419458` passed the native and browser
frame comparison and reused passing shell and browser application results.
The subsequent [output check](../../graphics/native-render-qualification.md#output-demand)
counts wakes before a frame attempt.

| Case | Edit | Visits | Lowered | Copies | Comparisons | Candidates | Drawn |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Small | Text | 6 | 1 | 16 | 2 | 28 | 8 |
| Large | Text | 6 | 1 | 16 | 2 | 24 | 8 |
| Rows | Text | 6 | 1 | 16 | 2 | 18 | 14 |
| Small | Wrap | 12 | 4 | 64 | 8 | 28 | 8 |
| Large | Wrap | 12 | 4 | 64 | 8 | 24 | 8 |
| Rows | Wrap | 24 | 10 | 160 | 20 | 18 | 14 |
| Small | Move | 4 | 1 | 12 | 2 | 27 | 2 |
| Large | Move | 4 | 1 | 8 | 2 | 23 | 2 |
| Rows | Move | 4 | 1 | 2 | 2 | 17 | 2 |

**Physical repeat before the [display handoff change](#display-handoff-latency).**
Linux `20261229T200731.390Z-1511819313` and macOS
`20261229T200736.227Z-2855306684` used the same selectors, hardware and
120 Hz settings as above. All 120 edits per row reached submission,
retirement and an attributed presentation with no lost, discarded,
cancelled or pending records. Times are milliseconds. Plan includes
lowering, coverage, resource summary and content resolution. Submission
and presentation intervals start at the Swift mutation. Linux supplied
Wayland estimates and the Mac supplied drawable presented times.

| Host | Case | Edit | Plan p50 | Submit p50 | Presentation p50 / p95 / p99 / max |
| --- | --- | --- | ---: | ---: | --- |
| Linux | Small | Text | 0.03 | 0.68 | 9.24 / 9.44 / 9.61 / 11.23 |
| Linux | Small | Wrap | 0.05 | 0.74 | 9.23 / 9.44 / 9.58 / 9.58 |
| Linux | Small | Move | 0.03 | 0.41 | 9.23 / 9.40 / 9.62 / 9.63 |
| Linux | Large | Text | 0.03 | 0.67 | 9.24 / 9.85 / 10.15 / 10.22 |
| Linux | Large | Wrap | 0.05 | 0.74 | 9.21 / 9.75 / 10.14 / 10.29 |
| Linux | Large | Move | 0.03 | 0.42 | 9.24 / 9.87 / 10.05 / 10.20 |
| Linux | Rows | Text | 0.03 | 0.65 | 9.24 / 9.74 / 9.80 / 9.81 |
| Linux | Rows | Wrap | 0.08 | 0.79 | 9.21 / 9.70 / 9.81 / 9.84 |
| Linux | Rows | Move | 0.03 | 0.39 | 9.25 / 9.74 / 9.86 / 9.90 |
| Mac | Small | Text | 0.24 | 11.96 | 23.91 / 24.45 / 32.24 / 32.27 |
| Mac | Small | Wrap | 0.37 | 12.32 | 23.96 / 24.47 / 32.32 / 40.68 |
| Mac | Small | Move | 0.19 | 10.27 | 23.92 / 24.43 / 32.26 / 40.73 |
| Mac | Large | Text | 0.26 | 12.22 | 23.89 / 24.01 / 24.76 / 32.13 |
| Mac | Large | Wrap | 0.41 | 12.47 | 23.92 / 23.99 / 24.83 / 32.22 |
| Mac | Large | Move | 0.20 | 10.33 | 23.88 / 24.00 / 24.87 / 31.31 |
| Mac | Rows | Text | 0.24 | 12.17 | 23.90 / 24.17 / 24.83 / 32.17 |
| Mac | Rows | Wrap | 0.63 | 12.81 | 23.94 / 24.17 / 24.84 / 32.28 |
| Mac | Rows | Move | 0.19 | 10.25 | 23.92 / 24.22 / 24.84 / 32.27 |

The Mac's large text case waited 8.19 ms at the median for its next
render callback. Its median mutation to submission fell from 96.61 ms
to 12.22 ms. Linux started the edits inside callbacks, so none had a
later callback to time. The compositor saw 360 presentations, one
unchanged attempt and zero missed compositor deadlines per Linux case.
Eligible application misses remain unknown on both hosts. No adjacent
pair supplied enough evidence. These diagnostic trials establish the
work counts for the fixture. They cannot set a migration allowance,
measure reactor wakes or establish p99.9.

### Display handoff latency

**December 29, 2026 UTC.** Use the same Swift list, physical displays,
120 Hz modes, automatic clocks and ordinary desktop load as above.
Measure the time between successive shown submissions across the
interleaved edits separately from the latency of each edit. A pipeline
can show an edit every 8.33 ms while each edit takes several refreshes.
Keep discards in the attempt count. Only compare shown times from the
same run, window generation, output, refresh and source.

The [fixture](../../../integration-tests/rendering/Sources/RendererScenes/MutationWindow.swift)
also records the publication probe, host deadline, target, renderer
duration, damage, accumulation, resolution, composition and submission
durations after the original observation fields. Interpret the probe as
the host's capture point. Blank fields mean unavailable. Compute
percentiles on complete intervals. The stage medians below describe
separate distributions.

Requesting one frame of latency from the Metal display link alone
left large text edits at 23.89 ms median in `20261229T202320.443Z-327090642`.
The probe fired 0.82 ms after the edit. Rendering used a callback
8.20 ms after the edit, and submission finished at 12.14 ms. Every
one of the 1,080 edits used a later callback.

With the [current drawable](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
available to the UI reply, all 1,080 edits in each Mac trial started
inside their rendering turn. Large text edits in the combined run
reached submission in 4.65 ms. GPU retirement came 1.17 ms later.
The display link supplied a deadline 7.37 ms and a presentation target
15.70 ms from the callback. Shown times were within 0.014 ms of
the target at the median. Faster drawing leaves more time before the
deadline. An earlier presentation would need an earlier display opportunity.

On Linux the first two trials, `20261229T203320.897Z-700006845` and
`20261229T203617.669Z-1418753723`, showed every edit. Four edits in the
first and three in the second took longer than 16.67 ms. The slowest
took 26.09 ms despite submission after 0.64 ms. A separate trace
identified [display work missing from the frame cost](../../graphics/native-render-qualification.md#one-start-rule).

**Combined runs.** Run the two physical lanes above with
`--filter 'ApplicationSceneTests/(mutationToPresentation|windowFrameTiming)'`.
The Linux run with commit work included was `20261229T204131.641Z-1803567251`.
The Mac run was `20261229T203357.967Z-1850418049`. Each row has 120
distinct edits, revisions, submissions and successful retirements.
Times in ms use estimated Wayland feedback or drawable timestamps.
The first Linux callback per case includes the wait for the start
signal. The mutation starts after it.

| Host | Case | Edit | Shown | Edit to submit p50 | Callback to submit p99 | Edit to presentation p50 / p95 / p99 / max |
| --- | --- | --- | ---: | ---: | ---: | --- |
| Linux | Small | Text | 120 | 0.67 | 1.75 | 9.45 / 9.98 / 10.02 / 10.02 |
| Linux | Small | Wrap | 120 | 0.73 | 1.66 | 9.49 / 9.96 / 10.07 / 10.09 |
| Linux | Small | Move | 120 | 0.41 | 1.15 | 9.46 / 9.98 / 10.05 / 10.10 |
| Linux | Large | Text | 120 | 0.65 | 1.26 | 9.38 / 9.83 / 10.17 / 10.20 |
| Linux | Large | Wrap | 120 | 0.71 | 1.23 | 9.43 / 9.83 / 10.14 / 10.16 |
| Linux | Large | Move | 120 | 0.40 | 0.96 | 9.38 / 9.82 / 10.11 / 10.12 |
| Linux | Rows | Text | 120 | 0.63 | 2.24 | 9.37 / 9.87 / 9.99 / 10.00 |
| Linux | Rows | Wrap | 120 | 0.76 | 1.41 | 9.34 / 9.89 / 10.02 / 10.06 |
| Linux | Rows | Move | 120 | 0.37 | 0.79 | 9.31 / 9.85 / 9.98 / 9.98 |
| Mac | Small | Text | 120 | 4.61 | 5.25 | 15.58 / 15.65 / 15.68 / 16.41 |
| Mac | Small | Wrap | 120 | 5.02 | 5.76 | 15.53 / 15.65 / 16.00 / 16.49 |
| Mac | Small | Move | 120 | 2.42 | 2.81 | 15.56 / 15.68 / 15.92 / 15.93 |
| Mac | Large | Text | 120 | 4.65 | 5.54 | 15.62 / 15.73 / 15.77 / 16.46 |
| Mac | Large | Wrap | 120 | 5.20 | 5.84 | 15.56 / 15.63 / 16.02 / 16.49 |
| Mac | Large | Move | 120 | 2.57 | 3.13 | 15.55 / 15.74 / 16.01 / 16.03 |
| Mac | Rows | Text | 120 | 4.72 | 5.35 | 15.62 / 15.74 / 15.80 / 16.59 |
| Mac | Rows | Wrap | 119 | 5.72 | 6.47 | 15.60 / 15.94 / 16.09 / 16.51 |
| Mac | Rows | Move | 120 | 2.12 | 2.83 | 15.77 / 15.95 / 15.99 / 16.01 |

Linux recorded 359 intervals of 8.33 ms and zero compositor deadline
misses per case. The Mac showed the small and large cases at 120 Hz.
One rows wrap ended submission 91 µs beyond its deadline and was
discarded. The other 359 edits showed at 119.67 frames/s with one
16.67 ms gap. No record was lost or left pending. In a separate Mac
list run, `20261229T203650.877Z-2859244467`, large text edits took
15.60 / 15.65 / 16.44 / 23.95 ms. One large wrap was discarded.
Six of 1,079 shown edits across the cases took longer than 16.67 ms.
All six showed one refresh after the host target.

These trials establish the handoff and observed cadence. The hosts
still lack independent counts or bounded error for eligible application
misses. Discards have no latency sample. The trials set no latency
guarantee and measure neither physical input nor panel response.
See also the [moving card control](../../graphics/render-benchmarking.md#window-timing-after-the-display-handoff-change).

**Checks.** The shared planning, UI, renderer, Wayland and browser checks
passed in `20261229T203116.039Z-1178526867`. The Mac checks completed in
`20261229T203247.344Z-1035921797`. The Vulkan and Metal pixel comparisons
passed in `20261229T203151.623Z-2751858814` and
`20261229T203301.873Z-3529620656`. Linux clock and display tests passed
in `20261229T204120.119Z-1020474977`. In the two-output virtual test
`20261229T204328.570Z-3929787316`, the untouched output made no frame
attempt. This test does not count individual reactor wakes.

### Native frame headroom

**December 29, 2026 UTC.** Repeat the [physical list tests](#swift-list-under-glass)
alone under the same conditions. Both displays ran at fixed 120 Hz,
automatic clocks and ordinary desktop load. The RTX 4090 rendered and
scanned out 3840 × 2160 over HDMI-A-2. The M2 Ultra rendered the Mac
display at 5120 × 2880 backing. Keep profiles separate from timing runs.

Read the process CPU clock from resume through the clean turn. Divide
by 360 edits for each case, including any discarded submissions. The
Mac harness also samples the process at the two signals. Report instructions,
cycles, their performance-core subsets and the kernel energy counter.
The seven CPU time counters are interactive, initiated, default, utility,
background, maintenance and legacy, in kernel ticks. These counters cover
the fixture process. They cannot establish machine power.

**Where the time went.** On Linux, add `--trace --trace-stacks` to the
seat test. In Perfetto run `20261229T205141.441Z-899904219`, select each
fixture process from its first edit to its last submission. Complete
running intervals summed to 272 / 275 / 308 µs per edit on the main thread
and 701 / 739 / 722 µs on dispatch workers for Small / Large / Rows.
107 of 1,025 sampled leaves were recognizable Swift reference counting
operations. 94 samples had unwind errors. Use stacks to find repeated
work, without inferring individual savings from small counts.

On the Mac, Instruments CPU Profiler with Thread Activity
(`20261229T205328.718Z-2426865926`) lost events and changed core placement.
System Trace (`20261229T210121.214Z-1921726456`) showed effective Utility
on the main thread and on the Metal thread requesting Default. In two
untraced Rows runs, about 6.4 million instructions per edit took 6.58 ms
of process CPU with no performance-core instructions and 1.27 ms with
97.6% on performance cores (`20261229T210245.533Z-2565061613` for the
latter). The energy counter rose from 123 to 944 million nJ for the
case. Placement varied even under the same effective QoS. Changing
thread or launch preferences did not reliably reproduce the faster run.
Keep scheduling policy unchanged. The [launch comparison](#mac-launch-context)
below separates foreground scheduling from the test process's context.

**Work per edit.** Compare the instrumented fixture without profilers
before and after simplifying single-rectangle damage, image retention,
unused capture processing and Metal record writes. The Mac drawable
still allowed readback in both runs. Process CPU is summed over threads
and can exceed the elapsed time to submit.

| Host | Before / after run | Small | Large | Rows |
| --- | --- | ---: | ---: | ---: |
| Linux CPU ms | `20261229T205936.671Z-1139662873` / `20261229T211019.101Z-3900930828` | 0.92 / 0.90 | 0.88 / 0.86 | 1.00 / 0.91 |
| Mac CPU ms | `20261229T205818.321Z-3813850879` / `20261229T211023.892Z-2293305544` | 6.33 / 6.07 | 6.53 / 6.48 | 6.58 / 6.35 |
| Mac million instructions | Same runs | 5.78 / 5.46 | 5.94 / 5.63 | 6.40 / 6.04 |

All 1,080 edits showed on each host in the second runs. Linux had 359
intervals of 8.33 ms per case. The Mac had one 16.67 ms interval. These
single trials do not establish a repeatable tail improvement.

**Composition and display.** Keep the [display-only drawable](https://developer.apple.com/documentation/quartzcore/cametallayer/framebufferonly)
for application windows. Only the retired-pixel test needs readback.
Observation fields 25 and 26 (counting the edit kind as field 1)
hold GPU start and end in host nanoseconds
from [Metal commit feedback](https://developer.apple.com/documentation/metal/mtl4commitfeedback).
This times the final composition submission. Graphite painting runs on
another queue. Retirement, composition and presentation remain distinct.
Compare the same probe with readable drawables (`20261229T211554.729Z-2337385797`)
and display-only drawables (`20261229T211641.281Z-2653884075`).

For each submitted edit, subtract submission time from its own
[deadline](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/update/targettimestamp).
Divide callback-to-submit time by the positive callback-to-deadline
interval. Report its distribution in basis points, including discards.
Report late submissions and margins below 1 ms even when the callback
arrived after the deadline. Wayland supplied no deadline or composition
span here. Blank fields and zero sample counts mean unknown.

| Case | Edit | GPU median µs, readable / display-only | Display-only callback to submit p99 ms | Window used p50 / p99 |
| --- | --- | ---: | ---: | ---: |
| Small | Text | 739 / 703 | 4.66 | 60% / 63% |
| Small | Wrap | 746 / 716 | 5.08 | 66% / 69% |
| Small | Move | 184 / 124 | 2.75 | 33% / 38% |
| Large | Text | 673 / 674 | 5.27 | 67% / 72% |
| Large | Wrap | 674 / 662 | 5.69 | 68% / 77% |
| Large | Move | 174 / 123 | 3.00 | 34% / 41% |
| Rows | Text | 704 / 703 | 4.98 | 62% / 73% |
| Rows | Wrap | 706 / 721 | 5.74 | 74% / 79% |
| Rows | Move | 209 / 124 | 3.02 | 33% / 41% |

The readable run had three late submissions and two discards. With
display-only drawables all 1,080 submitted on time, one with less than
1 ms left. One wrap was discarded. Four shown edits landed a refresh
after target despite finishing composition 0.94–4.94 ms before the
submission deadline. Median callback to target was 15.67 ms, including
an 8.33 ms interval after the deadline. Large text edits reached
submission in 4.83 ms and showed in 15.63 ms at the median. Earlier
submission alone cannot move that target.

**Measurement criteria.** Measure from [publication to submission](#publication-to-submission)
and separate the [first visible update](#resuming-after-idle) from
sustained scrolling with edits. Track CPU, memory, energy and the return
to idle. Use 40% median window use and
p99 callback-to-submit times of 1 / 2 / 3 ms for move / text / wrap
as investigative targets. Qualify a modest 60 Hz machine with integrated
graphics before generalizing. Neither current workstation covers it.

**Checks.** Linux region, planning, execution and renderer checks passed
in `20261229T210920.684Z-2821864753`, Vulkan pixel checks in
`20261229T210650.312Z-3313117508` and the final timing and renderer checks
in `20261229T211549.994Z-1412802991`. The browser and native frame
comparison passed in `20261229T211939.168Z-3081187865`. Mac host,
planning and renderer checks ran in `20261229T210757.788Z-2139231968`.
The final Mac timing, drawable, renderer, composition and viewport
checks passed in `20261229T211717.696Z-433115271`.

### Reusing window surfaces

**December 29, 2026 UTC. Keep one display-only Metal layer per Mac window.**
Reusing pixels reduced median composition time. The prototype lost
per-frame presentation evidence, used more process energy by the kernel
counter and had slower p99 composition on several glass edits. Keep the
shared Dual Kawase filter. Revisit window delivery if a path preserves
display attribution and improves end-to-end timing or measured energy
under comparable clock and load conditions.

Use the [physical list tests](#swift-list-under-glass). Plain removes the
glass from small. Motion keeps the glass and runs 360 accent moves after
the same mixed warmup. Neither control reads a backdrop during measurement.
Observation fields 27–29 give logical pixels written to the acquired
target, frame graph pass count and direct drawing into that target (1 or
0). Count a whole output when the renderer supplies no repair region.
This measures coverage before GPU tiling, compression and system composition.
It cannot establish memory bandwidth or the absence of copies.

**Experiment.** On the M2 Ultra at 5120 × 2880, fixed 120 Hz, compare
`CAMetalDisplayLink` and a display-only drawable against a temporary
`CADisplayLink` presenter with three SDR BGRA8 IOSurfaces. The latter
assigned one surface to a layer on the main thread after GPU completion.
It held the previous surface through the replacing transaction and checked
[system use](https://developer.apple.com/documentation/iosurface/iosurfaceisinuse(_:))
before reuse. The three images alone require 168.75 MiB of pixel storage.
Run it once with whole-target writes and once with
[per-image history](../../../frameworks/rendering/Sources/FrameExecution/FinalPassHistory.swift)
to distinguish the cost of repair from the host change. Each image needs
every change since its own previous frame. The plain case can then render
directly in one pass. Glass keeps the intermediate composition.

The table shows median / p99 GPU microseconds for the composition submission
and median repaired pixels. Each mixed row covers 120 edits. Whole-target
paths wrote 14,745,600 logical pixels per frame. Commands that paint text
on the other queue and work by WindowServer fall outside these spans.

| Scene and edit | Drawable | Whole IOSurface | Repaired IOSurface | Pixels |
| --- | ---: | ---: | ---: | ---: |
| Small text | 652 / 750 | 553 / 930 | 390 / 890 | 67,296 |
| Large text | 679 / 732 | 577 / 908 | 385 / 804 | 67,296 |
| Large wrap | 684 / 748 | 596 / 944 | 411 / 851 | 67,296 |
| Large move | 121 / 153 | 200 / 280 | 70 / 327 | 67,296 |
| Rows wrap | 670 / 761 | 545 / 927 | 415 / 868 | 95,848 |
| Plain text | 121 / 232 | 147 / 360 | 27 / 34 | 36,640 |
| Motion only | 121 / 402 | 199 / 402 | 70 / 164 | 2,304 |

The drawable run (`20261229T213251.959Z-2358059571`) confirmed 1,797
presentations and three discards. Whole (`20261229T214524.759Z-3191058982`)
and repaired (`20261229T213505.779Z-1211869181`) runs each returned
1,800 layer receipts. Neither supplied a submission deadline or display
confirmation. Large used 6.10 / 4.74 / 4.49 ms of process CPU per edit
in table order, but cycles per CPU ns changed from 0.99 to 1.81 and 2.00.
The process energy counter rose from 125 to 269 and 292 mJ over 360 edits.
Keep clock selection and system-wide energy open. The repeat in reverse
order gave 381 / 782 µs for repaired large text and 709 / 763 µs for the
drawable. Motion p99 reversed order at 313 and 148 µs respectively.

**Presentation check.** In separate fixture processes before the repeat,
encode the edit number in nine small Gray code cells and sample only
that window with ScreenCaptureKit. The repaired run
(`20261229T214254.362Z-2917632723`) yielded 269 distinct edit numbers for
360 receipts. The drawable control (`20261229T214413.311Z-490888891`)
yielded 330 for 356 confirmed presentations and four discards. Two sampled
edits belonged to discarded drawables. For 328 matched edits the median
[capture timestamp](https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo/displaytime)
preceded [drawable presentation](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)
by 7.04 ms. Capture also changed the drawable's typical response from
about 16 to 33 ms. Exclude these processes from timings. Neither missing
capture samples nor layer receipts determine display drops.

**Checks.** Metal API, load/store and shader validation ran in
`20261229T214743.677Z-2830564087`. Use `rotatingSurfacesMatchFreshScenes`
in the Apple GPU lane above. Require all three real surfaces to receive
repairs and each of six transitions per scene to match an independent
2× redraw byte for byte. The regular Metal and Vulkan
(`20261229T214739.327Z-1068413802`) pixel comparisons include plain.
The Metal renderer, composition and presentation tests passed in
`20261229T215140.576Z-2951802833`.

The final Mac display run without validation
(`20261229T214931.590Z-1897601539`) confirmed all 1,800 edits with four
16.67 ms intervals. Linux (`20261229T215014.635Z-1751916686`) supplied
1,800 Wayland estimates with one 16.67 ms interval. The Linux application
already repaired the acquired image. Median target coverage was 17,488
pixels for both small and large and 576 for motion at 1×. The two-output
check passed in `20261229T214927.615Z-428980296`. The IOSurface experiment
covered SDR on one Mac. HDR, color parity through the system compositor,
iOS and lower-power devices remain unmeasured.

### Mac launch context

**December 29, 2026 UTC.** Measure the app launched by `NSWorkspace`.
A frontmost fullscreen window alone did not identify the scheduling
context. Keep the earlier Mac list and IOSurface timings separate because
those processes inherited the remote test runner's scheduling context.

Run the [Mac display lane](#swift-list-under-glass) with
`--filter 'ApplicationSceneTests/(mutationToPresentation|windowFrameTiming)'`.
The [harness](../../../integration-tests/mac-host/Tests/MacHostIntegrationTests/SceneApplication.swift)
links the same optimized executable into a temporary launcher so the
libraries, scene and display path stay the same.
[Application packaging](../../platforms/macos/macos-metal-app-host-plan.md#phase-8--assemble-application-bundles)
has its own checks. Check `launch=workspace`, the frontmost PID and
window coverage at both ends of the edit sequence. Read instructions on
performance cores as a fraction of process instructions. This fraction
does not identify individual thread placement.

**Launch decision.** On the M2 Ultra at 5120 × 2880 and fixed 120 Hz,
`20261229T215756.124Z-1720562453` compared three launches in order and
then in reverse. The two bundled launches used the same copy of the
fixture and the same libraries.
All six windows were active and frontmost. Thermal state was nominal,
low power mode was off and the desktop remained in ordinary use. Each run
made 360 edits at 6.03–6.09 million instructions per edit.

| Launch from the remote harness | Main QoS | Process CPU ms/edit | Performance-core instructions | Process energy counter mJ/run |
| --- | --- | ---: | ---: | ---: |
| Direct child | Utility | 6.22 / 6.24 | 0.30% / 0% | 123 / 122 |
| Bundled child | Utility | 5.71 / 5.59 | 9.85% / 13.76% | 196 / 208 |
| Workspace | User Interactive | 4.64 / 4.56 | 2.26% / 1.59% | 245 / 233 |

Only the workspace launches had the foreground Mach task role.
Their process cycles per CPU ns reached 1.85 / 1.77 against 0.97 / 0.96
for the bare child. Typical presentation stayed near 15.7 ms. Separate
CPU headroom from latency and power. The faster launch still executed
most instructions on efficiency cores.

**Scheduling controls.** In the same foreground bundle, run the dedicated
Metal thread unchanged, at User Initiated and at User Interactive, then
reverse the order (`20261229T215924.132Z-3174870892`). The process QoS
counters moved with the requests. CPU ms/edit was 4.64 / 4.62, 4.64 /
4.50 and 4.77 / 4.55 respectively. The highest request gave 1.48% and
0.06% performance-core instructions. Keep the thread's existing policy.

Competition did not change that. Beside 24 spinning processes, one per
core, `scrollAfterIdle` ran twice with the thread unchanged and then twice
at User Interactive. The unchanged pair is
`20261230T002239.434Z-4035625559` and `20261230T002303.559Z-30427425`. The
other is `20261230T002334.878Z-215095790` and
`20261230T002402.139Z-741999060`. Median submission was 2.04 / 2.06 ms
unchanged and 2.10 / 2.05 ms with the request. Its p99 was 3.29 / 3.31 and
3.26 / 3.36 ms. No submission missed its deadline. The energy counter
rose from 795 / 803 to 851 / 862 mJ. Competing work inside the
application's own process is unmeasured.

In `20261229T220753.369Z-730333815`, run the fixture four times. On the
middle two runs hold an activity with `userInitiated` and
[`latencyCritical`](https://developer.apple.com/documentation/foundation/processinfo/activityoptions/latencycritical)
only during edits. CPU ms/edit was
4.69 / 4.68 with it and 4.69 / 4.76 without it. All 1,440 edits showed.
Only warmup logged pipeline compilation. The
[composition pipelines](../../../backends/metal/Sources/CompositionMetal/CompositionPipelines.swift)
are created at initialization. Neither experiment established a repeatable
presentation gain. Leave activity and compiler policy alone.

#### Mac render thread priority after the phone investigation

December 31, 2026 UTC, instrumented `7e4e5c175`, Xcode 27.3. Compare
the [phone intervention](../../platforms/ios/ios-app-host-qualification.md#render-thread-priority)
in foreground `ApplicationSceneTests/scrollAfterIdle` on both Macs.
The last field of each mutation observation now contains render-thread
CPU nanoseconds when available. Subtract it from submission end minus
render entry to estimate off-CPU time. This includes waits, preemption
and the small difference between clock boundaries.

Temporarily extend the scroll to 4,500 edits with room for 5,000
attempts. Leave the first 180 edits after idle untouched. In the
synchronous submission observer request Default or User Interactive
via `pthread_set_qos_class_self_np` for the next 360 edits and verify
`qos_class_self()` on submission. Repeat Default, Interactive,
Interactive, Default three times, then reverse the assignments in
a second launch. Mark block boundaries for the harness to read the
process energy counter. No additional load generator or profiler.

| Mac | Default first | Interactive first |
| --- | --- | --- |
| M2 Ultra, 120 Hz | `20261231T060021.134Z-2184710652` | `20261231T060209.155Z-1711435417` |
| M5 Air, 60 Hz | `20261231T060018.605Z-4087734288` | `20261231T060211.113Z-2215918533` |

Each row pools 4,320 edits. Times are ms. Energy is the mean process
counter delta per 360 edits in mJ. It excludes other processes and is
unsuitable for estimating whole-device power.

| Mac | Request | Callback to submit median / p99 | Off CPU p99 / max | Edit to drawable median / p99 | Energy |
| --- | --- | ---: | ---: | ---: | ---: |
| Studio | Default | 2.34 / 3.54 | 0.053 / 0.296 | 15.75 / 15.98 | 157.4 |
| Studio | Interactive | 2.36 / 3.47 | 0.027 / 0.044 | 15.78 / 15.90 | 153.9 |
| Air | Default | 1.66 / 2.24 | 0.151 / 2.299 | 32.88 / 32.98 | 96.6 |
| Air | Interactive | 1.66 / 2.09 | 0.002 / 0.019 | 32.89 / 32.99 | 95.2 |

All 17,280 compared edits met the submission deadline and had drawable
times within 1 ms of target. Interactive reduced the off-CPU tail,
especially on the Air. Only two Default edits on the Air exceeded
1 ms off CPU. The Studio had none. Energy differences were small
compared with block variation and the earlier contention test went
the other way. Keep the existing Mac policy. Neither the iPhone's
deadline problem nor a consistent presentation benefit reproduced.

With the priority experiment removed, the standard 720-edit control
passed on Studio (`20261231T060359.075Z-2399369598`) and Air
(`20261231T060513.529Z-1150886518`). Three and two initial submissions
respectively were untimed after idle. All 540 edits after the first
cycle on each Mac met deadline with p99 submission at 3.65 and 2.16 ms.

**Air background check.** In a separate run
`20261231T060435.828Z-1108359185`, the observer's report of a faint
desktop under the fullscreen scroll prompted two ScreenCaptureKit
samples of the fixture window only. AppKit window and view alpha,
Metal layer and presentation opacity all read 1. Both downsampled
captures had identical RGB and alpha 1 across 4,484 side-margin pixels
each. These samples cannot test the final display composite or panel.

**Foreground reference.** The workspace runs in
`20261229T220907.720Z-1361633158` supplied the table below. Motion had
one 16.67 ms interval. After removing the child launch, both tests passed
in `20261229T221329.232Z-3383414960`. The display confirmed all 1,800
edits and all 250 frames of the timing check.

| Workspace scene | Edit | Edit to submit median ms | Callback to submit p99 ms | Edit to presentation median ms |
| --- | --- | ---: | ---: | ---: |
| Large | Text | 3.20 | 3.91 | 15.73 |
| Rows | Wrap | 3.70 | 4.84 | 15.65 |
| Plain | Text | 2.80 | 3.61 | 15.68 |
| Motion | Move | 1.98 | 2.84 | 15.60 |

### Mac core placement

**December 29, 2026 UTC. Judge Mac CPU cost by instructions and
callback-to-submit time.** Process CPU time and performance-core share
both depend on the clocks the system picks for the load. Neither
measures the work on its own. Keep the thread layout and scheduling policy.

An external sampler read the kernel's instructions, cycles and time per
thread and core type (`PROC_PIDTHREADCOUNTS`, private and for diagnosis
only). The fixture ran unchanged on the M2 Ultra under the conditions
above. The scroll row is the last of three similar launches in
`20261229T230028.243Z-304602005`. The others ran in
`20261229T232138.044Z-975586890`. The main thread, render thread and
workers had similar performance-core shares over the sampled windows.
Clocks below are averages from cycles divided by CPU time on each type.

| Scene | Million instructions/edit | CPU ms/edit | Efficiency GHz | Performance GHz | Performance-core instructions |
| --- | ---: | ---: | ---: | ---: | ---: |
| Motion | 2.96 | 3.78 | 1.19 | none | 0% |
| Plain | 4.03 | 4.41 | 1.57 | none | 0% |
| Small | 5.36 | 4.65 | 1.89 | 1.53 | 2.6% |
| Rows | 5.89 | 4.63 | 1.92 | 1.14 | 1.4% |
| Scroll | 10.77 | 3.86 | 2.28 | 1.18 | 53.5% |

**Native control.** A plain AppKit window with a `CAMetalDisplayLink`
did a set amount of synthetic work per frame, a quarter on the main
thread and the rest on a render thread. It shares no Nucleus code. Each
row covers 360 frames after a one-second ramp. A second sweep in
descending order repeated five of the sizes with the same steps.

| Million instructions/frame | CPU ms/frame | Efficiency GHz | Performance GHz | Performance-core instructions |
| ---: | ---: | ---: | ---: | ---: |
| 3.15 | 2.52 | 0.97 | 1.22 | 1.2% |
| 4.65 | 3.09 | 1.07 | 1.28 | 1.7% |
| 6.17 | 3.00 | 1.38 | 1.24 | 2.8% |
| 8.82 | 3.35 | 1.77 | 1.33 | 28.3% |
| 11.27 | 3.49 | 0.90 | 1.56 | 100% |
| 18.80 | 3.79 | 0.87 | 2.38 | 100% |

In this sweep the efficiency clock rose with load, performance cores
began taking most work at low clocks, then their clock rose too.
Near the crossover, repeats of one configuration ran 22% to 99% of
their instructions on performance cores. At about 8.6 million instructions
the handoff and all work on the render thread each landed on both sides.
All work on the main thread ran on performance cores in both of its runs.
CPU time stayed between 3.1 and 3.5 ms throughout, so these runs show no
gain from any layout. This fits a controller that holds busy time steady. Apple [describes](https://github.com/apple-oss-distributions/xnu/blob/main/doc/scheduler/sched_clutch_edge.md)
a performance controller that recommends a cluster per thread group
and does not document its inputs.

**The fast state is rare and unexplained.** The earlier 1.27 ms Rows run
had 97.6% on performance cores. One scroll launch in
`20261230T001610.223Z-4157310997` entered the same state. It ran 98.0% there at
2.89 GHz and took 1.08 ms of CPU per step. Median move submission was
0.64 ms, against 2.60 ms for a launch with 4% more instructions at 1.67 GHz
on efficiency cores. The energy counter read 2,127 against 485 mJ. The
launch was fast from its first half second to its last, so the state was
set before its edits began. That build left out exclusivity checks, yet
its launches for every other scene stayed on efficiency cores.
Keeping one other core busy did not bring the state about
(`20261230T001925.807Z-1610044751`). The state is no improvement to a
person: its edits submit sooner and show a refresh later, about 24 ms
after the callback instead of 15.7. In `20261230T034138.286Z-3946933779`
717 of 720 did. Never compare builds by time without checking that their
launches ran in the same state.

**Effect on frames.** Group ordinary scroll frames by the process's
performance-core instruction share over sampling windows of about 50 ms.
Median submission was about 2.3 ms above half and 2.9 ms otherwise.
In each run, 80 or 81 of 720 edits planned for more than 1 ms, and
they were 33 to 35 of the slowest 36 in each run. The largest plans
lowered all 119 operations. In twelve complete scroll cycles the same
twenty steps per cycle took over 1 ms every time (median 1.77 ms).
Only two of the remaining 1,920 steps did (median 0.48 ms). The two
edges of the 226-point viewport cross a 16-point row pitch two steps
apart. See [incremental planning](../../graphics/native-render-qualification.md#incremental-frame-planning).

**First frame after idle.** After two idle seconds the first two or three
drawables reached submission 0.6 to 7.3 ms before their deadlines and
reported no time. The first reported frame came 41 to 48 ms after the
signal. The first frame itself [shows sooner](#resuming-after-idle).

### Resuming after idle

Run `ApplicationSceneTests/scrollAfterIdle` on the same physical lanes.
After warmup the app stops requesting frames for at least two seconds.
Each of 720 steps moves a 24-row list one point. Every thirtieth step
edits text under glass and the others move an accent. Measure from the
signal handler to the first edit's own presentation and separately to
the first frame shown. Neither includes physical input delivery. Exclude
callbacks predating resume from active callback-to-submit percentiles,
retaining them in the observations. After the clean turn allow 500 ms
for settlement, then measure one second of process CPU at rest.

**Mac control.** On the same foreground Mac display lane run
`ApplicationSceneTests/metalResume` and `ApplicationSceneTests/editAfterIdle`.
The [AppKit control](../../../integration-tests/mac-host/Fixtures/MacHostFixtureApp/DisplayControl.swift)
uses a Metal 4 clear, a main-thread display link and no scene processing.
The opening case submits 90 frames after two seconds at rest. It delays
the clear until at least 1.5 ms into each callback, including warmup,
to model frame preparation. The other cases submit twelve frames or one
without retries or artificial delay.
Read callback, submission, target and presentation in milliseconds since
it resumed. Missing feedback fails the control. So does a window that
does not hold a lone frame 150 ms later.

**A reported zero is not a lost frame.** After a rest macOS reports a
[presented time](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)
of zero for the first two or three drawables, and for a lone one. The
display scans them out all the same. Rests of 0.02 to 0.2 seconds reported
every time and rests of 0.25 seconds or more never reported the first
(`20261230T034435.024Z-2897881233`, `20261230T034601.755Z-1889355145`).
A link kept running (`20261229T233103.994Z-983474246`), an ordinary window
(`20261229T233348.432Z-771120592`), a layer change on resume and
`presentsWithTransaction` all reported zero too.

A Metal System Trace names the surface of each present request and of each
display swap. In the control (`20261230T034814.703Z-3165088756`) the lone
frames after 0.5, 1 and 0.5 seconds reached the display 14.6 to 15.5 ms after
their requests, like frames that report a time. The one after two seconds
took 23.0 ms. In the Nucleus traces 1,435 of 1,438 reported times equaled
the swap of their own surface. The other three have no swap recorded at the
reported time. Times are ms after the signal.

| One Nucleus edit after two seconds | Submitted | Reported | On the display |
| --- | ---: | ---: | ---: |
| Before, first submission | 10.0 | none | 30.9 |
| Before, first retry | 14.8 | none | 47.6 |
| Before, second retry | 32.2 | 55.9 | 55.9 |
| Without retries, only submission | 9.9 | none | 22.8 |

The scroll's first frame reached the display at 31.3 and 24.6 ms in the
same runs (`20261230T035025.698Z-575834546`, `20261230T035733.606Z-274730146`).
A first frame can land on its target or one refresh later. These few
samples do not show how often, and removing the retries does not affect
the first submission. The presenter used to draw a still image up to three
more times when it saw a zero. It no longer does. An edit after a rest takes
one submission and its record says `untimed`. Never read a delay from the
first frame that reports a time. Records in this document before December
30 call these frames discarded.

The Mac's monitor also serves another machine, whose input was selected in
the earlier runs. With the Mac's own input selected the control gave the
same reports and similar times (`20261230T034036.332Z-979285799`,
`20261230T034120.680Z-234487921`).

**One edit, two publications.** In `20261229T233656.692Z-3605704760` a clean UI
turn published the same revision a second time and cleared the edit's
probe. A clean turn now checks renderer invalidations and leaves the
original edit attached.

#### Event-driven presentation after idle

**December 31, 2026 UTC.** Temporary probe on `67168bef3`. The M2 Ultra
rendered and displayed a fullscreen window on the Dell S2725QC at 120 Hz,
5120 × 2880 backing, automatic clocks, Low Power Mode off. WindowServer
and ordinary desktop services were running. No other Collider build
was active. The monitor input selection was unverified. Measure from
the main actor's restart of frame requests to the display swap. This
excludes physical input delivery and panel response.

Use `mac-display.macos-arm64 --interrupt-desktop` with
`--filter ApplicationSceneTests/editAfterIdle --repeat 2`. In each launch
change the single-edit fixture to apply twelve text edits under glass.
Cancel frame requests after each edit and restart after about two
seconds. Stamp each restart before requesting work. Require one
submission per edit. Alternate the two paths in pairs, reversing their
order each pair.

- **Link.** Unpause the Metal display link and use its update for the UI
  turn and drawable as usual.
- **Event.** On a quiet attachment with no pending drawing, outstanding
  frame or offered drawable, deliver an immediate target through the
  same tick gate. Keep the link paused through publication. Invalidate
  it before calling `nextDrawable()` on the render thread, submit
  through the existing renderer and reinstall the link for subsequent
  work. Pausing alone aborted the fixture in `CAMetalLayer.nextDrawable`
  (`20261231T011726.839Z-836412356`).

Record Metal System Trace. Match `ca-client-present-request` by process
and submission order to the next `display-surface-swap` of that surface
before reuse. Align host and trace clocks using the timed warmup draws.
In the first two launches (`20261231T012108.974Z-650638586`) all 24 edits
had a swap and no drawable time. Median wake to submit fell from 8.84 to
3.11 ms, and wake to swap from 30.85 to 27.08 ms. The wake phase varied
between paths, so these medians alone cannot establish a saved refresh.

**Match the refresh phase.** In `20261231T012453.121Z-437176961` use a
strict main-queue timer. Schedule restart number i, counting from zero,
at the first restart plus i × 2 seconds plus floor(i / 2) × 1,388,889 ns.
This moves each pair by about one sixth of a refresh. Start each launch
with the event path. Within each pair the actual wake separation differed
from two seconds by at most 0.15 ms. All 24 edits had exactly one
submission, no drawable time and a matching swap. All 24 warmup clock
offsets agreed within 0.05 µs. The matched present requests preceded
the application submission stamps by 0.14–0.23 ms.

| Median elapsed time in ms | Link | Event |
| --- | ---: | ---: |
| Wake to edit | 5.03 | 0.39 |
| Wake to submission | 7.61 | 3.13 |
| Submission to swap | 13.83 | 14.93 |
| Wake to swap | 21.46 | 18.01 |

Compare *within* pairs before taking the median. The event path
submitted earlier in all twelve pairs, by a median 4.13 ms. The
median paired swap gain was only 0.015 ms. It saved one refresh three
times and two refreshes twice, tied five times and lost one refresh
twice. Both two-refresh gains included a link frame that missed its
target by a refresh. In both losses even GPU composition finished
earlier on the event path. Earlier readiness alone cannot predict
which swap the system chooses. The two experiments have different
absolute swap times. Compare paths within each experiment only.

**Sustained control.** Run `ApplicationSceneTests/scrollAfterIdle`
without tracing. Use the link throughout (`20261231T012338.928Z-3214609828`)
or the event path on the first edit only (`20261231T012413.306Z-794606069`).
Both submitted and retired 720 frames with no duplicates. All 719
subsequent turns in the second run had display callbacks. Median
edit-to-presentation was 15.71 and 15.68 ms among 717 and 718 timed
frames. Every consecutive timed interval rounded to 8.33 ms. These
two runs check the return to display pacing. They cannot establish
the incidence of a [sustained backlog](#mac-presentation-backlog-after-idle).

**Decision.** Keep the display link for isolated edits and continuous
animation. The measured gain does not reliably buy a refresh and a
second acquisition path must manage link replacement, blocking, resize
and late replies. Revisit if AppKit geometry work establishes a safe
handoff with a repeatable advantage. The unmodified edit and scroll
fixtures passed after removing the probe
(`20261231T012717.429Z-1304545631`). Energy, other displays and the
frequency of rare delays remain unmeasured.

### Scrolling through a clip

**December 29, 2026 UTC.** Repeat the [list](#swift-list-under-glass)
and [idle](#resuming-after-idle) tests at fixed 120 Hz with automatic
clocks, ordinary desktop load and no profiler. The M2 Ultra drove
5120 × 2880 backing and the RTX 4090 drove HDMI-A-2 at 3840 × 2160.
Compare the original scroll with the [retained plan](../../graphics/native-render-qualification.md#incremental-frame-planning)
that keeps the position of a painting even when the clip hides it.

| Host | Original scroll | Repeat including the list |
| --- | --- | --- |
| Mac | `20261229T225428.770Z-1568457959` | `20261229T235148.287Z-2205783474` |
| Linux | `20261229T224431.762Z-2227706251` | `20261229T234616.395Z-2695577714` |

Take the first submission per edit for planning across 720 steps.
For the 696 moves include active retries when measuring from callback
to submission. Times are in ms. Each pair is original / repeat.

| Host | Plan median | Plan p99 | Move callback to submit p99 | Most operations lowered per move | Most copied per move |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac | 0.485 / 0.504 | 1.920 / 0.666 | 4.93 / 3.84 | 119 / 16 | 357 / 18 |
| Linux | 0.135 / 0.136 | 0.561 / 0.258 | 1.54 / 1.33 | 118 / 15 | 354 / 17 |

On Mac the same 80 viewport crossings went from 1.752 ms median
to 0.508 ms, with a new maximum of 0.651 ms. Only the initial text
edit exceeded 1 ms in the repeat. Process instructions fell from
10.90 to 10.10 million per step. Reported energy was 0.912 and
0.910 J. These runs establish the change in work at the edges.
They do not establish a power saving or a gain on ordinary steps.

| Repeat | Scroll edits timed | First timed frame after signal, ms | Process CPU for scroll, ms | Peak RSS, MiB | Rest CPU, ms in one second |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac drawable | 718 / 720 | 61.63 | 2,843 | 116.6 | 1.38 |
| Linux Wayland estimate | 720 / 720 | 4.60 | 957 | 266.0 | 0.40 |

On Mac the first three of 721 submissions reported no time, so 61.63 ms
is [not when the scroll first showed](#resuming-after-idle). The Linux
compositor recorded 720 presentations, one unchanged wake and no missed
deadline during scroll.

**Standard list.** Both hosts reported all 1,800 edits. Mac had one
16.67 ms interval each in Small and Motion. Linux had one 25 ms
interval and a missed compositor deadline in Large. On Mac the
separate 250-frame timing control showed every frame.

| Callback to submit p99, ms | Motion move | Large text | Rows wrap |
| --- | ---: | ---: | ---: |
| Investigative target | 1 | 2 | 3 |
| Mac | 2.99 | 4.17 | 4.95 |
| Linux | 0.93 | 1.30 | 1.42 |

Mac median window use was 28%, 46% and 50% respectively. The Mac
still exceeds all three tail targets. Linux met these three in this
run, though scrolling and some mixed moves exceeded 1 ms. Keep the
native baseline open.

**Where to look next.** In the Mac repeat, the [composer](../../../backends/metal/Sources/PaintingMetal/MetalFrameComposer.swift)
took 1.58 ms median on Large text, against 3.42 ms median from callback
to submission. Motion took 0.68 of 2.07 ms. The final CPU interval
(field 24) includes encoding, submission, drawable presentation and
retirement of completed paints. It took 542 µs for Large text and
423 µs for Motion. Time these pieces separately and account for
painter submission, which precedes that interval. During scrolling
the damage and repair walk alone took 721 µs median per move on Mac
and 192 µs on Linux. The next section separates both.

### Composer and scroll damage

**December 30, 2026 UTC. A shorter path can lower the Mac's clocks
instead of its latency.** Judge a change there by instructions and energy
as well as time. The [core placement](#mac-core-placement) results explain why.

**Composer.** Medians in µs from the repeat above. Graphite submission
has no span of its own. It is the composer's total less its other parts.

| Host and edit | Settle | Paint | Draw layout | Graphite submission | Encode to present |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac Large text | 57 | 333 | 159 | 486 | 543 |
| Mac Large move | 42 | 61 | 59 | 13 | 337 |
| Linux Large text | 17 | 53 | 38 | 100 | 59 |
| Linux Large move | 15 | 4 | 20 | 35 | 45 |

Planning, damage and draw layout took about 3 to 5 times as long on the
Mac as on Linux. Encoding took 7 to 9 times as long. In stack samples
of the five edit scenes (`20261230T000050.166Z-1783376523`) about a tenth
of the time under Metal submission was in Nucleus or the Swift runtime.
Creating render encoders took 22% and waiting on the drawable's queue 11%.
The rest was spread over small Metal calls. Most of it recurs in a move
with two passes. Fewer passes or submissions can lower it. Tuning the
encoder's own code cannot. A changed title added about 0.75 ms of painting
and Graphite submission on the Mac, nearly half of the composer's time.

**Labels.** Most of that was the price of any Graphite submission, however
little it draws. Each took a command buffer, a render encoder, an event and
a commit, and about 29% of it uploaded glyphs again. Graphite empties its
glyph atlas after every recording unless recordings are ordered. The Mac's
processor now draws a painting that is one text layout into
[page memory](../../architecture/bitmeadow-runtime-architecture.md) that frames
sample directly, and Graphite submits nothing. Both columns are two runs of the
SDK build on the M2 Ultra's display: `20261230T004353.420Z-3370740743` and
`20261230T005114.955Z-1245074335` before, `20261230T012415.595Z-2997085389` and
`20261230T012523.378Z-3323879047` after.

| Mac | Before | After |
| --- | ---: | ---: |
| Graphite submission in a Large text edit, median µs | 420 / 438 | 50 / 48 |
| Painting in a Large text edit, median µs | 290 / 304 | 272 / 263 |
| All text edits, callback to submit p50, ms | 2.72 / 2.72 | 2.55 / 2.46 |
| All text edits, p99, ms | 3.96 / 3.90 | 3.54 / 3.52 |
| All wrap edits, p50, ms | 2.63 / 2.62 | 2.26 / 2.32 |
| All wrap edits, p99, ms | 4.05 / 4.08 | 3.59 / 3.65 |
| Motion, p99, ms | 2.10 / 2.18 | 2.13 / 2.04 |
| Million instructions per step, Large | 4.38 / 4.35 | 4.01 / 3.95 |
| Instructions per step, geometric mean of six scenes | 1 / 0.999 | 0.943 / 0.933 |

Moves draw no label and did not change. Text still misses its 2 ms
target at p99. In a profile of the new build
(`20261230T012642.484Z-1827848839`) painting was 3% of the render thread.
Glyph masks came from Skia's cache, and rasterizing new ones was under a
tenth of drawing text. What remains of an edit is mostly Metal encoding.

Three findings shape the page rule:

- Ordered Graphite recordings keep the atlas. Alone they saved about 80 µs of
  submission and 0.3% of instructions (`20261230T010938.646Z-2504651157`). They
  also refuse every insertion after a recording that was discarded, so they
  need a different way to discard. They are not enabled.
- A render pass loads and stores a whole page, and a private texture can be
  compressed in blocks. The processor therefore has pages of its own, in linear
  memory.
- A processor write does not wait for the queue. A place is reused only after
  its last reader finished.

The [Metal tests](../../../backends/metal/Tests/RendererMetalTests/MetalPaintingTests.swift)
compare opaque, translucent and turned labels with Graphite's within two code
values, and hold three frames on the queue while each label is edited. They run
with Metal's API and shader validation
(`20261230T012754.225Z-1962805458`). Vulkan and WebGPU still record every
painting, and their pixel tests passed on Vulkan
(`20261230T012416.002Z-42796379`).

**Blur steps.** A small edit under glass took eleven passes, and most were
steps of the blur. Each filled a few pixels of a small image in a render pass
of its own. On Metal the steps now share one compute encoder, as the
[rendering architecture](../../graphics/rendering-architecture.md#backdrop-materials)
requires. Before are the two runs after the label change. After are
`20261230T015915.872Z-3390418223` and `20261230T020025.811Z-3622774586`.
Frames count for the passes their graph has, which did not change.

| Mac, medians of two runs | Before | After |
| --- | ---: | ---: |
| Frames with a blur, composition GPU µs | 485 / 487 | 186 / 185 |
| The same, p99 | 559 / 561 | 235 / 232 |
| The same, encoding, CPU µs | 529 / 550 | 467 / 460 |
| Frames without one, composition GPU µs | 123 / 120 | 126 / 123 |
| The same, encoding, CPU µs | 369 / 370 | 364 / 373 |
| All text edits, callback to submit p50, ms | 2.55 / 2.46 | 2.41 / 2.49 |
| All text edits, p99, ms | 3.54 / 3.52 | 3.58 / 3.37 |

The gain is the GPU's. Edits do not reach submission measurably sooner, and
instructions per step fell by 2 to 3% in the three glass scenes. Every CPU
target missed before is still missed. Frames without a blur have two passes,
one for the composition and one for the drawable. Metal keeps nothing in a
new drawable, so neither can go while the composition is kept.

Large panes had to stay as fast, because a render pass can compress what it
writes. In a trace of the [display scenes](../../graphics/native-render-qualification.md#applications-on-a-macs-display)
(`20261230T020233.340Z-3012498364`) a step of moving glass took the GPU 477 µs
and a card beneath glass 450 µs. Their records are 506 to 512 and 538 µs.
Everything moving, which has no blur, took 260 µs against 293, so these show
no loss and prove no gain.

**A text edit by stage.** No stage of an edit takes more than a fifth of it, so
2 ms at p99 needs several to shrink. Time Profiler recorded the five edit
scenes (`20261230T021105.631Z-3494437166`), and the run's log gave each edit's
callback and submission. The table counts the samples between them, for 960
text and wrap edits.

| Work on the Mac | µs per edit | Share |
| --- | ---: | ---: |
| Metal encoding and commit | 501 | 20% |
| Painting text | 281 | 11% |
| Publishing views | 222 | 9% |
| Damage and repair | 211 | 8% |
| Bringing the renderer's scene up to date | 197 | 8% |
| Layout | 136 | 5% |
| Planning | 127 | 5% |
| Frame graph and draw layout | 109 | 4% |
| Settling and beginning a frame | 94 | 4% |
| Handing the scene to the renderer | 82 | 3% |
| The rest of the render thread, in pieces under 30 µs, and its wakeups | 481 | 19% |
| The rest of the main thread | 115 | 4% |

The Swift runtime and the allocator cut across these stages. They take 779 of
the render thread's 2,002 µs and 197 of the main thread's 555:

| µs per edit | Render | Main |
| --- | ---: | ---: |
| Looking up type metadata | 282 | 16 |
| Copying and destroying values | 176 | 26 |
| Reference counting | 164 | 69 |
| Allocating and freeing | 101 | 58 |
| Starting tasks | 24 | 10 |
| Hashing | 21 | 12 |
| Exclusivity checks | 11 | 5 |

The render thread's types are generic over the GPU and its images, and the
main thread's are not. Where the compiler does not specialize such code, the
runtime looks its types up at every call. The time at
[module boundaries](../../collider/collider-build-qualification.md#time-at-module-boundaries)
leaves most of this out, because much of that code is called within its own
module.

Two lookups were key paths into a type generic over the GPU, `map(\.id)` over
a frame's copies, which are nearly always none. The runtime made each anew for
every frame. The profile put them at 85 µs. Closures replaced them. Before are
the two runs after the blur change. After are
`20261230T021509.081Z-1085737970` and `20261230T021610.375Z-1387659145`.

| Mac | Before | After |
| --- | ---: | ---: |
| Instructions per step, geometric mean of six scenes | 1 / 1.003 | 0.979 / 0.985 |
| All text edits, callback to submit p50, ms | 2.41 / 2.49 | 2.30 / 2.37 |
| All text edits, p99, ms | 3.58 / 3.37 | 3.51 / 3.41 |

`LayerIndex`, the table from an ID to its record, came next. Its unspecialized
code took 102 µs, 68 of them lookups. `FramePaints` caused 69 of the 102. It
is a frame's table of paintings and was declared in `FramePlanning`, while the
index and the paintings are `RenderModel`'s. The compiler does not give
`FramePlanning` the
[body of a `package` function](../../collider/collider-build-qualification.md#bodies-that-name-a-resilient-type),
and `@inlinable` changes nothing. `FramePaints` now lives beside the index,
where the compiler specializes it. Planning as a whole
[joined the model](../../collider/collider-build-qualification.md#model-and-planning-in-one-module)
later for the same reason. Two runs with only the annotation
(`20261230T025752.634Z-1433571398` and `20261230T025904.448Z-1871706370`)
behave as the code before them, so they count as Before here. After are
`20261230T030225.252Z-2478837284` and `20261230T030336.228Z-233103562`.

| Mac | Before, four runs | After, two runs |
| --- | ---: | ---: |
| Instructions per step, geometric mean of six scenes | 1 / 1.006 / 1.012 / 1.004 | 0.988 / 0.982 |
| All text edits, callback to submit p50, ms | 2.30 / 2.37 / 2.47 / 2.30 | 2.40 / 2.25 |
| All text edits, p99, ms | 3.51 / 3.41 / 3.53 / 3.23 | 3.25 / 3.44 |

The work fell about 2%. Submission times vary by more than that between runs
and show no change.

By the same profile about 150 µs of lookups remain. `PaintedImages` causes
some 50, the planner's own uses of the index 24, and the other stores of images
most of the rest. The stores are portable and their images are each backend's
own type, so they cannot move beside each other as `FramePaints` did.

**Scroll damage.** In samples of the scroll
(`20261230T000404.744Z-3075732823`) 53% of the damage and repair walk went
to finding where a changed rectangle shows in a blur. Each rectangle
searched the whole width and height of every blur level. The
[blur](../../../frameworks/rendering/Sources/RenderModel/Planning/DualKawase.swift)
now solves for each edge and corrects it with the same sampling test. Both
gave the same rectangle in 400,000 random cases. Sixteen rows took 2.6 µs
instead of 32 on Linux. Compare the repeat above with
`20261230T000628.116Z-3269870007` on the Mac, one run each.

| Mac scroll | Before | After |
| --- | ---: | ---: |
| Damage median per move, µs | 721 | 413 |
| Million instructions per step | 10.10 | 8.54 |
| Process CPU per step, ms | 3.95 | 3.94 |
| Mean clock, GHz | 1.89 | 1.67 |
| Performance-core instructions | 43.4% | 0.6% |
| Process energy counter, mJ | 910 | 485 |
| Move callback to submit p50 / p99, ms | 2.75 / 3.84 | 2.60 / 4.25 |

A second launch before the change (`20261230T000404.744Z-3075732823`)
reported 903 mJ and the same instructions. The single run after it
establishes less work. It does not establish a latency gain. Linux
on its display is unmeasured. Instructions per step in the five edit
scenes changed by less than 2% in either direction. Edited and fresh
scenes matched on Vulkan in `20261230T000854.345Z-1047636398` and on Metal,
with its API and GPU validation, in `20261230T000804.851Z-4214686458`.

**Swift runtime.** In the same stack samples, runtime calls and value
copies made up 42% of the render thread's time in the edit scenes, 48%
while scrolling and 30% of the main thread's. Reference counting was 7%
of each thread in the edit scenes. Exclusivity checks were 0.5% and 1.2%.
No function of ours accounted for more than 2% of the render thread this way
in the edit scenes, so there is no single place to fix. Much of the rest
is type metadata and copies through value witnesses where one library calls
another. `LayerIndex` lookups are an example. The Mac times in this section
and those before it come from `release` builds. The lane has since moved to
the SDK's build, which uses 22% fewer instructions. Read an application's
times from the
[policy comparison](../../collider/collider-build-qualification.md#mac-frames-under-each-policy).

### Large table updates

**December 30, 2026 UTC.** A change of painting can join or leave a
shared resource without changing the order or geometry of a single
layer. Require zero full plans over steps 98 through 347 of the
[1,920-label table](../../../integration-tests/rendering/Sources/MutationScenes/LabelTable.swift).
It changes 120, 240 or 360 labels per step, touching every group of
sixteen. A marker moves along the bottom. Exercise `aTableChanges`,
`mutationToPresentation` and `scrollAfterIdle` from `ApplicationSceneTests`
on each physical display with `--interrupt-desktop` after coordinating
use. The table requires 250 observations even if some have no display
time. Check its work budget separately.

| Host and lane | Original plan with counters | Repeat |
| --- | --- | --- |
| M2 Ultra, 5120 × 2880 backing, `mac-display.macos-arm64` | `20261230T063131.665Z-1643786908` | `20261230T070056.588Z-4109012118` |
| RTX 4090 render and scanout, 3840 × 2160 HDMI-A-2, `session-seat.linux-x86_64` | `20261230T063127.840Z-1210332159` | `20261230T070011.798Z-1893234691` |

Both ran at fixed 120 Hz, automatic clocks, ordinary desktop load,
without profilers. Each time cell gives median / nearest-rank p99 in ms.
The last column averages elapsed time between the scene's movement marks,
including waits between callbacks.

| Run | Full plans | Planning | Damage and repair walk | Callback to submit | Elapsed ms/step |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac original | 151 | 4.89 / 5.75 | 1.67 / 2.72 | 15.27 / 23.55 | 17.45 |
| Mac repeat | 0 | 0.70 / 1.05 | 0.56 / 0.73 | 8.01 / 10.80 | 9.27 |
| Linux original | 151 | 6.01 / 6.78 | 2.83 / 3.98 | 19.59 / 28.72 | 26.60 |
| Linux repeat | 0 | 0.95 / 1.49 | 0.75 / 1.03 | 9.55 / 14.34 | 13.87 |

**Both repeats above missed the 8.33 ms work budget at p99.** On Mac, instructions
per step fell from 201.5 to 82.3 million. Of 250 submissions, 216
drawables reported a presentation time and 34 were untimed. All 250
Linux reports were Wayland estimates. Neither run supplies refresh
sequence gaps. Do not infer visible cadence or lower-end hardware
performance from these records.

**What changed.** On the Mac, retaining plans through changes in sharing
alone removed all 151 rebuilds and brought median planning to 0.75 ms
(`20261230T063557.235Z-750831494`). Each update still copied 1,922
command slots at the median. Splitting out handles left four geometry
slots on the marker's leaf and 1,918 compact binding slots
(`20261230T064815.599Z-2025505791`). A pure rebinding in the sibling
control copies no geometry.

The 16-rectangle limit originally joined changes across columns and
redrew most of the scene. Comparing covers by repeated span reduced
median repair pixels from 10,259,392 to 1,560,416 on Mac and from
5,414,784 to 925,428 on Linux. Median commands drawn fell from 1,386
and 1,442 respectively to 242 on both. All 1,922 commands still enter
the intersection test. Every leaf overlaps some damage. Median paintings
produced went from 225 to 240. Fewer commands reaching the composer
does not imply fewer new paintings.

Faster frames exposed coalescing. In `20261230T064920.545Z-4281807274`
the Mac took 234 steps and rebuilt 16 times. Carrying changed layer IDs
through contiguous publications removed the rebuilds but still delivered
only 237 steps in `20261230T065349.752Z-2341061989`. With shared label
layouts both Mac repeats took all 250 steps, including
`20261230T065507.231Z-117482411`. Keep the skip and discontinuity tests
independent of display pacing.

**Pixels and text reuse.** Run the
[table check](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
in `collider test apple-gpu.GPUViewportTests.macos-arm64` and
`collider test gpu-drm.linux-x86_64 --filter GPUViewTests`. Warm a
2880 × 2880 output at 2× from step zero. On every measured step, require
the live frame to reuse its plan and advance the image. Construct the
other scene from each label's last edit, in a separate renderer with a
fresh UI context and publisher. Drop its output history between steps.
Require a full plan there and compare all BGRA bytes. Metal
(`20261230T070307.371Z-1420354806`) and Vulkan
(`20261230T070251.007Z-2889924723`) matched on all 250 steps each.

Both live runs made 74 new layouts for 52,560 label edits. They reused
6,918 active paint registrations across labels and created 45,642.
Layout hits bypass the native shaper. The UI context holds up to
4,096 [short label layouts](bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
and one current recording per entry. This bounds entry count and input
size. It does not measure native heap bytes or extend the lifetime of
GPU paintings. The counts distinguish layout reuse, registration and
actual repainting. The [next comparison](#direct-text-on-large-updates)
separates registration from painting.

The original Vulkan comparison failed on 24 steps. One glyph's local
position of 49.124969 pixels rounded to 643.125 at page offset 594,
selecting a different mask than at offset 264. Recording local ink on
a 1/256 point grid fixed that difference. The test keeps exact equality.
These runs do not qualify arbitrary fractional scales.

**Controls on the same runs.** Active callback to submission in ms.
Linux had 119 active callbacks per 120 text edits. The first edit
followed a rest. All other listed controls supplied an active callback
per edit. Use the [idle procedure](#resuming-after-idle) for wake latency.

| Host | Small text | Same edit with more content | 696 scroll moves | Scroll submissions with times |
| --- | ---: | ---: | ---: | ---: |
| Mac | 2.33 / 3.39 | 2.36 / 3.20 | 2.31 / 3.51 | 718 / 720 |
| Linux | 0.78 / 2.02 | 0.82 / 2.15 | 0.81 / 1.63 | 720 / 720 |

**Repeat after matching [blur scratch dimensions](../../graphics/native-render-qualification.md#webgpu-composition-in-the-browser).**
The table has no blur. Recheck the controls under glass and report the
spread in table timing. Both hosts again took all 250 steps without a
rebuild. Median geometry copies, bindings, candidates, commands drawn,
paintings and repair pixels matched the repeat above.

| Run | Table callback to submit, ms | Table elapsed ms/step | Small text, ms | Same edit with more content, ms | Scroll moves, ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac `20261230T071212.932Z-4076804552` | 8.01 / 10.81 | 9.13 | 2.32 / 3.05 | 2.54 / 3.47 | 2.35 / 3.63 |
| Linux `20261230T071207.139Z-2989232958` | 9.71 / 18.12 | 14.00 | 0.79 / 1.36 | 0.78 / 1.66 | 0.83 / 2.09 |

The Mac reported times for 212 table submissions and 717 scroll
submissions. Linux returned estimates for all of them. Ordinary
background work during the repeat included repository checks on Linux.
The two Linux table runs differ most at the tail. Neither establishes
a bound on the slowest frames. Modest integrated graphics remain
unmeasured.

The Metal (`20261230T071340.195Z-2331767885`) and Vulkan
(`20261230T071338.079Z-3111098191`) table replays again matched all
250 fresh frames with zero full plans on the live renderer. Layout and
paint registration counts were unchanged on both.

### Direct text on large updates

Use the [same table, hosts and controls](#large-table-updates) at fixed
120 Hz. The [timing fixture](../../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
joins a publication and the renderer report by window and submission.
Compare the mean of all joined frames with the mean of the ten longest
callback-to-submit intervals, using those same ten frames for every stage.
`means` and `slow10` report nanoseconds in this order, except for the count.

1. Callback to submit, callback to enqueue, UI publication, layout schedule,
   registration, new registration count.
2. Enqueue to render entry, planning, damage, resolution, painting.
3. Composition draw construction, producer submission, native submission.

Scheduling and registration are inside publication. Painting is inside
resolution. It measures host time producing paint images, including CPU
rasterization on the Mac and recording the painter on Vulkan. Producer
submission includes the handoff to the native queue. These are overlapping
host intervals. They leave GPU execution, energy and scanout unmeasured.
Individual paint and registration timers run only with a timing probe.

**December 30, 2026 UTC.** Compare the instrumented starting point with
the same application retaining [accepted registrations](bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
and then with [glyph composition](../../graphics/rendering-architecture.md#glyph-composition).
All figures below are ms. Each pair in the stage table gives the overall
mean and the mean on the ten slowest frames.

| Host and run | Callback to submit | Publication | Inside registration | Plan | Damage | Resolve | Inside painting | Native submit |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Mac start `20261230T072544.572Z-3380220291` | 7.17 / 10.93 | 1.79 / 3.09 | 0.12 / 0.20 | 0.63 / 1.03 | 0.48 / 0.66 | 2.27 / 3.27 | 1.13 / 1.71 | 0.18 / 0.29 |
| Mac reuse `20261230T072916.511Z-3243405043` | 6.57 / 9.94 | 1.23 / 2.16 | 0 / 0 | 0.63 / 1.02 | 0.49 / 0.67 | 2.30 / 3.34 | 1.14 / 1.74 | 0.16 / 0.28 |
| Mac direct `20261230T075919.451Z-3725057184` | 5.00 / 7.78 | 1.34 / 2.28 | 0 / 0 | 0.72 / 1.18 | 0.55 / 0.78 | 0.29 / 0.45 | 0 / 0 | 0.29 / 0.45 |
| Linux start `20261230T072612.760Z-1383888666` | 9.20 / 14.78 | 2.86 / 4.58 | 0.25 / 0.37 | 0.91 / 1.45 | 0.70 / 0.91 | 1.42 / 2.46 | 0.58 / 1.05 | 0.11 / 0.15 |
| Linux reuse `20261230T073032.987Z-1945425044` | 8.13 / 12.16 | 2.13 / 3.49 | 0 / 0 | 0.85 / 1.36 | 0.68 / 0.94 | 1.36 / 2.03 | 0.56 / 0.83 | 0.10 / 0.17 |
| Linux direct `20261230T075914.894Z-4169429617` | 7.21 / 12.33 | 2.15 / 3.87 | 0 / 0 | 0.89 / 1.43 | 0.71 / 0.98 | 0.30 / 0.56 | 0 / 0 | 0.10 / 0.21 |

Keeping registrations removed the cost of creating them again. It left
240 labels to paint in the median update on both machines. The time
spent producing those paintings was essentially unchanged.
The direct runs joined all 250 updates on each host. Neither rebuilt a
plan, registered paint, filled a slot or produced a whole label image.
The median update resolved 1,200 glyph quads on Metal and 1,195 on
Vulkan, including joined groups. Draw construction rose from 0.12 to
0.19 ms on the Mac and from 0.26 to 0.51 ms on Linux relative to reuse.
The producer handoff on Linux fell from 0.16 ms to less than 0.001 ms.
On the Mac, instructions per step went from 82.0 million at the start
to 76.3 million with registration reuse and 51.6 million with direct text.

**Budget and controls.** The table columns give median / p99 callback
to submission in ms. The last three columns use the same measure for
active callbacks in the direct runs. The first Linux text edit followed
a rest, leaving 119 active callbacks per 120 edits. Both hosts measured
all 696 scroll moves.

| Host | Start | Reuse | Direct | Elapsed ms/step, start → direct | Small text | Same edit with more content | Scroll |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Mac | 8.05 / 10.96 | 7.37 / 10.02 | 5.52 / 7.84 | 9.30 → 8.33 | 2.31 / 3.13 | 2.20 / 3.28 | 2.33 / 3.52 |
| Linux | 9.68 / 15.42 | 8.80 / 12.34 | 7.44 / 13.07 | 13.94 → 11.30 | 0.81 / 1.45 | 0.81 / 2.10 | 0.90 / 1.73 |

The Mac met the 8.33 ms work budget with a maximum of 8.11 ms and 249
drawable times. One table drawable and two of 720 scroll submissions
were untimed. Linux missed the work budget at p99. Its ten slowest frames
spent 6.38 ms on average before enqueue, including 3.87 ms in publication,
and 0.22 ms between enqueue and render entry. The
[Linux publication trace](#linux-publication-of-scattered-edits) separates
the work within those intervals.
The Linux tail varied even before direct text. These single launches do
not resolve the difference in p99 between reuse and direct. All Linux
times for displayed frames were estimates. Neither host proves visible
cadence or performance on modest hardware.

**Pixel proof.** Run the same GPU lanes as above with `--filter GPUViewTests`.
At both 1× and 2×, compare each of 250 warmed steps to an independently
published full redraw. A half-point corner outside each number's ink
forces the reference through isolated label painting. Require no atlas
draws there. Require an advancing image, a retained plan, direct text,
zero registrations, zero slot fills and zero repainted labels on the live
side. Check mixed scripts, combining marks, emoji and overlapping ink
against the same isolation rule. Comparing separate glyphs directly over
the background first failed on Arabic. Grouping touching ink within a slot
preserves the rounding of a single blend.

The Metal (`20261230T075645.655Z-478772314`) and Vulkan
(`20261230T075641.130Z-3887891253`) comparisons matched every byte
on all 1,000 table frames. Each replay reused 52,560 registrations and
created 74 layouts. Linux unit run `20261230T075715.689Z-3506092329`
covered failed publication, font replacement, bounded eviction, subpixel
identity, overlap, damage clipping, aborted writes and readers in flight.

### Linux publication of scattered edits

**December 30, 2026 UTC.** The largest updates missed even with warm
glyphs. Group the [table](#large-table-updates) by actual label changes
before looking at the slowest frames. Run `ApplicationSceneTests/aTableChanges`
in `session-seat.linux-x86_64` with the display coordinated as above.
Both diagnostic launches used the i9-13900KF, automatic clocks, ordinary
desktop load and RTX 4090 rendering and scanout at 3840 × 2160, fixed
120 Hz on HDMI-A-2. Both took every step with zero rebuilds, registrations,
repaints or slot fills. Count intervals over 8.33 ms from the application
callback to submission. Wayland supplied estimated display times.

**Ordinary storage, `20261230T080901.240Z-1136250647`.** Medians in ms.
The first four timing columns span a frame. The last two are nested
within the first. Compute each column on its own samples.

| Labels changed | Frames over budget | Callback to enqueue | Handoff | Render entry to submit | Total | UI publication | Scene snapshot |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 | 1 / 93 | 2.56 | 0.11 | 2.19 | 4.90 | 1.27 | 0.78 |
| 240 | 13 / 126 | 3.83 | 0.15 | 3.65 | 7.65 | 2.35 | 0.87 |
| 360 | 31 / 31 | 4.89 | 0.21 | 4.91 | 10.01 | 3.30 | 0.94 |

Setting the values and moving the marker took 0.15 ms on average.
From entry to the edits through enqueue, elapsed time exceeded main
thread CPU time by 2.5 µs on average and 17 µs at p99. The earlier
interval from the Wayland callback to edit entry took 0.31 ms at the
median and reached 5.04 ms once. This trace cannot assign that earlier
delay to a thread or a wait.

On 360 edits, UI publication averaged 3.41 ms. Scheduling including
display recording took 0.90, traversal and snapshots 0.40, staging 0.82,
commit 0.76 and accepted state, cache and cleanup 0.53. The publisher
visited 363 views and authored 360 snapshots. Its staged values occupied
830,752 bytes by Swift stride. Even a hit on registered paint traveled
through a complete view snapshot and a general property mutation.

**Storage control, `20261230T081217.773Z-2672542101`.** The
[retained table](../../../frameworks/rendering/Sources/RenderModel/LayerTable.swift)
holds up to 16 records per leaf. The ordinary run admitted 130 new
pages covering all 1,925 records on every update. At 960 bytes per record,
the populated leaf slots alone account for 1,848,000 bytes per step.
The [snapshot ledger](../../../frameworks/rendering/Sources/RenderModel/SnapshotStorage.swift)
visits each new leaf's records to hold their children and resources.
Later it walks the references again to release them.

To isolate locality, swap the bottom two four-bit digits of the key used
inside `LayerTable` only. Preserve layer IDs, enumeration order, hierarchy,
label edits, paint order and the renderer's own indices. The fixture's
periodic edits now share leaves. This deliberately favorable arrangement
is specific to this experiment. The control also timed the manual table
layout hook. It ran once per step and averaged 0.10 ms.

| Same 250 steps | Ordinary | Grouped |
| --- | ---: | ---: |
| Records on new leaves, mean | 1,925 | 212 |
| New snapshot charge, mean bytes | 1,899,848 | 255,222 |
| Apply after validation, mean ms | 0.265 | 0.125 |
| Admit and reclaim, mean ms | 0.488 | 0.213 |
| Capture resources, mean ms | 0.349 | 0.172 |
| Edit entry to enqueue, mean CPU ms | 3.23 | 2.57 |
| Callback to submit, median / p99 ms | 7.44 / 13.35 | 6.67 / 11.85 |
| 360 edits, median ms and misses | 10.01 and 31 / 31 | 9.20 and 31 / 31 |

Apply, admission and capture together fell by 0.59 ms on
average. Two individual launches establish the structural difference.
Repeat under matched conditions before claiming a tail improvement.
Even subtracting those three entire intervals frame by frame from the
ordinary run leaves all 31 large updates over budget.

**Reproduction.** Both launches used temporary probes on `b7f3ff384`.
Use the [publication phase boundaries](../../../frameworks/composition/Sources/Layers/PublicationPhases.swift)
around the synchronous UI publication. Mark lowering and ingest in the
[commit sink](../../../frameworks/rendering/Sources/RenderHost/RenderCommitSink.swift),
splitting at the applier's validation timestamp. Split scene publication
at storage admission, damage drain and capture. Count records inside
the new-leaf capture closure and difference ledger bytes across capture.
Sample `CLOCK_MONOTONIC` and `CLOCK_THREAD_CPUTIME_ID` at edit entry
and just before enqueue. Join by submission and emit after the last
frame. Keep the [single-leaf control](../../graphics/render-benchmarking.md#held-revision-publication)
alongside this scattered case.

On the largest updates in the ordinary run, planning averaged 1.36 ms,
damage and repair 0.94 ms and draw construction 0.83 ms. Across all 250
frames the median plan copied 1,918 paint bindings.

### Publication and planning with shared bindings

**December 30, 2026 UTC.** Carry the replacement from
[view publication](bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
through the [retained plan](../../graphics/rendering-architecture.md#per-output-frame-plans).
Use the same [table and controls](#large-table-updates) on the M2 Ultra
and i9-13900KF with the RTX 4090, at the same 5120 × 2880 and 3840 × 2160
backing sizes respectively, fixed 120 Hz, automatic clocks and ordinary
desktop load. No profiler was attached.

The [timing fixture](../../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
reports `rebound` as median / p99 / maximum paint replacements that
skipped lowering. Each `edits` group gives replacements per frame,
timed frames, frames over 8,333,333 ns, maximum staged bytes and median
nanoseconds for UI publication, planning, damage and total callback to
submission. The [glyph run measurements](#glyph-runs-and-layout-reuse)
append median display recording, content resolution and draw preparation
in nanoseconds. Display recording is part of UI publication. Group by
accepted replacements. Staging counts occupied
Swift values in the traversal, snapshots, cache upserts and transaction
journals by stride. It excludes spare capacity and referenced payloads.

**Physical observations.** Each row covers 250 updates. The first pair
kept compact names inline in the separate binding index. The next pair
shared each binding independently, allowing snapshot accounting to stop
at an unchanged name on a detached page. Repeat on the final implementation
with the cache holding nonempty paintings directly. Times are median / p99 ms.

| Host and storage | Run | Planning | Damage and repair | Callback to submit | Over 8.33 ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Mac inline | `20261230T083138.474Z-801589764` | 0.061 / 0.102 | 0.72 / 0.95 | 4.59 / 6.87 | 0 |
| Linux inline | `20261230T083041.691Z-3525105666` | 0.090 / 0.230 | 0.83 / 1.37 | 5.25 / 10.19 | 8 |
| Mac shared | `20261230T083642.252Z-609597070` | 0.063 / 0.102 | 0.60 / 0.75 | 4.42 / 6.33 | 0 |
| Linux shared | `20261230T083637.366Z-3777165946` | 0.092 / 0.167 | 0.73 / 1.23 | 5.13 / 8.96 | 4 |
| Mac repeat | `20261230T084331.859Z-1143309637` | 0.064 / 0.107 | 0.61 / 0.76 | 4.45 / 6.56 | 0 |
| Linux repeat | `20261230T084054.527Z-3212043648` | 0.091 / 0.148 | 0.73 / 1.08 | 5.15 / 7.54 | 1 |

The first shared runs grouped by edit count follow. Each time is the median
in ms. Every update lowered the marker alone and copied its four
geometry slots. The labels required zero full view snapshots and zero
per-plan binding arrays. The publishing index still copies references
on detached paths. Only changed bindings acquire new identities.

| Labels | Steps | Staged bytes | Mac UI / total | Linux UI / total | Linux over 8.33 ms |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 120 | 93 | 37,912 | 0.54 / 2.67 | 0.69 / 3.34 | 0 |
| 240 | 126 | 74,392 | 1.13 / 4.52 | 1.39 / 5.27 | 2 |
| 360 | 31 | 110,872 | 1.70 / 6.03 | 1.93 / 6.75 | 2 |

On 360 Linux edits median planning took 0.124 ms and damage and
repair 0.926 ms. The repair still tested 1,922 candidates to draw 362
commands. That remaining walk and the capture and release of index
pages are separate costs. The timings do not isolate the cost of the
extra indirection. The sharing guarantee is structural.

The [sibling test](../../../frameworks/rendering/Tests/FrameExecutionTests/IncrementalPlanningTests.swift)
checks one edit per leaf with an older plan and compiler view held.
The [storage tests](../../../frameworks/rendering/Tests/RenderModelTests/SnapshotStorageTests.swift)
reject invalid batches and release a replaced painting when its last
reader leaves. Require the live publication to keep the new painting
until its own retirement and the ledger to return to zero.

**Fresh redraws.** Run the [table comparison](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
with `--filter GPUViewTests` in `apple-gpu.GPUViewportTests.macos-arm64`
(`20261230T083932.550Z-2106194029`) and `gpu-drm.linux-x86_64`
(`20261230T083927.698Z-2160807274`). All 1,000 warmed comparisons at
1× and 2× matched the independently published full redraw byte for byte.
Each 250-step run reused 52,560 registered paintings and created 74
text layouts. Both scales required zero plan rebuilds, full view
snapshots, new registrations, glyph misses and label repaints.
Every replacement skipped lowering.

**Controls.** In the shared runs the small text edit, the same edit with
more unrelated content and the 696 active scroll moves took respectively
2.28 / 3.03, 2.33 / 3.01 and 2.33 / 3.57 ms on Mac and
0.69 / 1.05, 0.75 / 1.02 and 0.88 / 1.35 ms on Linux (median / p99).
The Mac returned drawable times for 695 scroll moves. Linux display
times were estimates. These are callback-to-submit observations. Neither
platform supplied refresh sequence gaps for the table.

**Repeat.** Both hosts cleared 8.33 ms at p99. The largest updates took
6.16 ms on Mac and 6.82 ms on Linux at the median, with all 31 per host
inside the work budget. The slowest Linux frame took 8.42 ms on 240 edits.
The two shared runs straddle the Linux p99 budget. Keep that tail open.
Staged bytes and structural work were unchanged. The repeat's small,
larger and scroll controls measured 2.23 / 2.97, 2.18 / 2.83 and
2.29 / 3.69 ms on Mac and 0.73 / 1.06, 0.72 / 0.94 and 0.87 / 1.17 ms
on Linux. The Mac timed 694 of 696 scroll moves. Both repeats reported
all 250 table submissions.

### Repair selection within command pages

**December 30, 2026 UTC.** The [table and controls](#large-table-updates)
use the same physical hosts, display modes, automatic clocks and ordinary
desktop load as the [shared binding runs](#publication-and-planning-with-shared-bindings).
Use optimized builds without profilers. Each table update touches every
page. Compare exact command tests after the [coverage lookup](../../graphics/rendering-architecture.md#per-output-frame-plans)
with the last shared binding runs, which tested all 1,922 commands.
The damage timer includes region construction, composition and stationary
prefix selection. It includes the lookup even though the candidate count
excludes band and branch tests.

| Host | Run | Damage and repair ms, median / p99 | Callback to submit ms, median / p99 / max |
| --- | --- | ---: | ---: |
| Mac | `20261230T090341.351Z-3051169472` | 0.48 / 0.63 | 4.44 / 6.36 / 6.87 |
| Linux | `20261230T090336.520Z-2765423345` | 0.39 / 0.61 | 4.79 / 6.72 / 7.06 |
| Mac repeat | `20261230T090938.838Z-1575942167` | 0.52 / 0.66 | 4.45 / 6.41 / 7.10 |
| Linux repeat | `20261230T090934.765Z-1628757092` | 0.39 / 0.56 | 4.77 / 6.63 / 6.82 |

The median update tested and drew 242 commands on each host. The maximum
was 364 tested and 362 drawn. The repair pixel and draw count distributions
were unchanged at the median, p99 and maximum. On the 31 largest updates
per run, median damage and repair went from 0.73 to 0.59 and 0.63 ms
on Mac and from 0.93 to 0.55 ms in both Linux runs. Median total work
for those updates went from 6.16 to 6.17 and 6.11 ms on Mac and from
6.82 to 6.36 and 6.42 ms on Linux. Each run submitted all 250 updates
inside 8.33 ms with zero plan rebuilds.

**Controls.** Median / p99 callback to submit in ms. Each Mac run
reported drawable times for 695 of 696 scroll moves. Linux display
times were estimates. Neither host supplied table refresh sequence gaps.

| Host | Small text edit | Same edit with more content | Active scroll |
| --- | ---: | ---: | ---: |
| Mac | 2.28 / 2.99 | 2.29 / 3.11 | 2.29 / 3.63 |
| Linux | 0.75 / 1.10 | 0.74 / 1.08 | 0.85 / 1.22 |
| Mac repeat | 2.05 / 3.10 | 2.15 / 3.05 | 2.29 / 3.74 |
| Linux repeat | 0.74 / 1.26 | 0.70 / 1.07 | 0.87 / 1.16 |

**Independent redraws.** Repeat the [pixel comparison](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
in the same GPU lanes as the shared binding runs. In
`20261230T090556.717Z-1433024724` on Metal and
`20261230T090602.718Z-2121244026` on Vulkan all 1,000 warmed frames
matched the independently rendered bytes. At both 1× and 2× the
maximum candidate count above the number of changed labels was four,
including the background and marker. Each run had zero plan rebuilds,
new paint registrations, glyph misses and label repaints.

### Publication with plain handles

**December 30, 2026 UTC.** Repeat the [table and controls](#large-table-updates)
with the same optimized builds, display modes, automatic clocks and
ordinary desktop load on the M2 Ultra and i9-13900KF with RTX 4090.
Use the [repair selection repeats](#repair-selection-within-command-pages)
as the baseline. The first change stored plain handles, linked snapshot
resources directly, shared host claims, reused drawing digests and
reduced the subtree summary. The final version also staged just the
generations an isolated edit can acknowledge.

| Host and journal | Run | 360 edits, staged bytes | 360 edits, median UI / total ms | All steps, total ms median / p99 / max |
| --- | --- | ---: | ---: | ---: |
| Mac baseline | `20261230T090938.838Z-1575942167` | 110,872 | 1.71 / 6.11 | 4.45 / 6.41 / 7.10 |
| Mac first | `20261230T092222.599Z-4163105142` | 93,448 | 1.55 / 5.94 | 4.21 / 6.15 / 6.31 |
| Mac final | `20261230T092704.061Z-1564524887` | 73,120 | 1.51 / 5.80 | 4.16 / 6.21 / 6.45 |
| Linux baseline | `20261230T090934.765Z-1628757092` | 110,872 | 1.93 / 6.42 | 4.77 / 6.63 / 6.82 |
| Linux first | `20261230T092217.528Z-2889349945` | 93,448 | 1.64 / 5.86 | 4.34 / 6.56 / 8.45 |
| Linux final | `20261230T092658.969Z-451107967` | 76,024 | 1.56 / 5.81 | 4.40 / 7.18 / 8.30 |

Use the [publication counters](#publication-and-planning-with-shared-bindings)
for occupied Swift values and the 31 largest steps per launch. UI time
includes scheduling and commit. Total covers the callback through
submission. Both final runs submitted all 250 steps within 8.33 ms,
with zero full view snapshots, plan rebuilds, registrations, label
repaints or glyph misses. The first Linux run exceeded 8.33 ms once.
Median work fell on both hosts. The Linux p99 rose on the final run.
Single launches cannot isolate the contribution of each change or
establish a tail improvement.

**Controls.** In the final runs the small text edit, the same edit with
more unrelated content and active scrolling took 2.12 / 2.89,
2.07 / 2.95 and 2.27 / 3.62 ms on Mac and 0.68 / 1.12, 0.72 / 0.98
and 0.85 / 1.43 ms on Linux (median / p99). Linux scroll p99 was
1.16 ms in the baseline repeat. Mac reported drawable times for 249 of
250 table submissions and 693 of 696 scroll moves. Linux times for
display were estimates. Neither host reported table refresh sequence
gaps.

The [snapshot tests](../../../frameworks/rendering/Tests/RenderModelTests/SnapshotStorageTests.swift)
require zero ledger entries beyond changed pages when all paintings
are live. A detached binding leaf still copies up to sixteen names and
relinks its resources. The [CPU benchmark](../../graphics/render-benchmarking.md#held-revision-publication)
measures those costs separately from UI and GPU work.

**Fresh redraws.** Run `GPUViewTests` in the [same GPU lanes](#publication-and-planning-with-shared-bindings).
Metal (`20261230T092901.893Z-1760147631`) and Vulkan
(`20261230T092902.872Z-1988159283`) matched the independently published
reference byte for byte over 250 warmed frames at each of 1× and 2×
on each host. Each replay reused 52,560 registrations and created 74
layouts. The walk tested at most four commands beyond the changed labels.

Linux debug run `20261230T092751.692Z-3754285212` covered 1,492 tests
in the UI, render host, render model, planning and execution suites.
The [acceptance check](../../../frameworks/ui/Tests/UITests/ViewPublicationAuthorityTests.swift)
redraws a label during acceptance and verifies that the following commit
still publishes that edit. The [host claim check](../../../frameworks/ui/Tests/UITests/PaintRegistrationTests.swift)
keeps the queued mutation alive after the layer releases its painting.
Returning a snapshot from another actor leaves reclamation to the owner.

### Glyph runs and layout reuse

**December 30, 2026 UTC.** Repeat the [table and controls](#large-table-updates)
on the same M2 Ultra (Metal, 5120 × 2880) and i9-13900KF with RTX 4090
(Vulkan, 3840 × 2160). Both GPUs drove their displays at fixed 120 Hz,
with automatic clocks and ordinary desktop load. Compare with
[publication with plain handles](#publication-with-plain-handles).

**Where Linux varied.** For diagnosis, sample the CPU number and thread
CPU time at entry to and return from the render core. Group by edit
count and the core type at both ends. On this machine Linux reports
CPUs 0–15 as performance cores and 16–31 as efficiency cores. Exclude
mixed endpoints from this comparison. Endpoints cannot show every
migration or explain clock selection.

In the first launch of `20261230T095320.349Z-2160699208`, 240 edits
took a median 2.15 ms in the renderer on performance cores (117 frames)
and 4.18 ms on efficiency cores (5 frames). Thread CPU times were 2.16
and 4.18 ms. The extra time went into execution. The second launch
included a 360-edit frame at 8.87 ms, with 5.76 ms in the renderer on
an efficiency core. In contrast, the 8.78 ms frame in the second launch
of `20261230T095221.317Z-958827447` took 5.59 ms before enqueue and
2.91 ms in the renderer. Core placement alone cannot explain both.

**Two sources of work.** In the first diagnostic launch with label timers,
360 edits took a median 0.75 ms in display recording, including 0.16 ms
finding paragraphs and 0.16 ms drawing text. Paragraph time reached
0.54 ms on step 150. Replaying the table keys through the previous
4,096-entry insertion order predicts 74 warmed misses, including 32 on
step 100 and 22 on step 150. The [shared history](bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
now refreshes recency on a shared hit at the same capacity.

The [composer](../../graphics/rendering-architecture.md#glyph-composition)
now clips and batches a run together. With only that change and the same
diagnostic timers (`20261230T095452.004Z-2121150550`), median draw
preparation for 240 edits went from 0.58 to 0.28 ms on performance
cores and from 1.16 to 0.72 ms on efficiency cores (115 and 7 frames
afterward). For 360 edits on performance cores it went from 0.86 to
0.40 ms. These are host intervals. No scheduling policy changed.

**Physical results.** Remove per-label timers and CPU sampling. With both
changes, all four launches submitted 250 of 250 updates within 8.33 ms.
There were no plan rebuilds, full view snapshots, new registrations,
label repaints or glyph misses. Times are in ms. Each 360-edit column
gives medians for the 31 largest updates. Display recording is part of
UI time and the stage medians need not sum to the total.

| Host and run | 360 edits, display / UI | 360 edits, resolve / prepare draws | 360 edits, total | All steps, total median / p99 / max |
| --- | ---: | ---: | ---: | ---: |
| Mac `20261230T095742.844Z-765311123` | 0.54 / 1.45 | 0.51 / 0.29 | 5.76 | 4.22 / 5.96 / 6.02 |
| Mac `20261230T095926.791Z-2703870038` | 0.59 / 1.48 | 0.53 / 0.29 | 5.64 | 4.09 / 5.85 / 6.74 |
| Linux `20261230T095737.539Z-97800756` | 0.71 / 1.55 | 0.39 / 0.41 | 5.36 | 4.05 / 5.86 / 6.11 |
| Linux `20261230T095921.734Z-3442915290` | 0.74 / 1.64 | 0.40 / 0.41 | 5.46 | 4.10 / 6.77 / 6.93 |

**Controls in the second runs.** Small text, the same edit with unrelated
content and active scrolling took 2.10 / 3.03, 2.12 / 3.03 and
2.30 / 3.52 ms on Mac and 0.70 / 1.13, 0.70 / 1.23 and 0.81 / 1.46 ms
on Linux (median / p99). The Linux text control with unrelated content
had a higher p99 than the preceding 0.98 ms observation. Neither the
control timings nor the Linux table tail establish a stable bound.
Mac supplied drawable times for all 500 table submissions and 694 of
696 scroll moves. Linux supplied estimates. Neither host supplied
refresh sequences for the table. Modest integrated graphics remain
unmeasured.

**Independent redraws.** Repeat `GPUViewTests` in the [same GPU lanes](#publication-and-planning-with-shared-bindings).
Metal (`20261230T100058.229Z-3830066134`) and Vulkan
(`20261230T100040.740Z-1645036860`) matched the [fresh reference](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
byte for byte on all 250 warmed steps at each of 1× and 2× per host.
Each replay reused all 52,560 registrations. New layouts fell from 74
to zero, now required by the test. There were no plan rebuilds, glyph
misses or label repaints. Repair considered at most four commands
beyond the edited labels.

Linux debug run `20261230T100040.719Z-3869452917` passed 1,016 UI and
190 frame execution tests. They cover [layout eviction and live references](../../../frameworks/ui/Tests/UITests/TextSystemTests.swift)
and [batch counts, order and texels across repair pieces](../../../frameworks/rendering/Tests/FrameExecutionTests/FrameDrawsTests.swift).

### Resolving glyphs and recording labels

**December 30, 2026 UTC.** Repeat the optimized [table and controls](#large-table-updates)
with the [same counters](#publication-and-planning-with-shared-bindings).
Compare the runs that included controls from [glyph runs and layout reuse](#glyph-runs-and-layout-reuse)
with the new runs on the same M2 Ultra driving 5120 × 2880 and the
i9-13900KF with RTX 4090 driving 3840 × 2160. Both displays ran at
fixed 120 Hz, with automatic clocks, ordinary desktop load and no
profiler attached.

An [unstyled label](bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
can take its entire recording from the current paragraph. A different
retained digest ends the comparison before the command and layout
arrays. The [composer](../../graphics/rendering-architecture.md#glyph-composition)
checks for an exact atlas placement before preparing a painting.
For 360 edits, median display recording fell by 48% on Mac and 46% on
Linux. Median resolution fell by 21% and 49% respectively. These are
host intervals. The Metal resolution interval also includes building
the frame graph. Compare each host to its own baseline.

| Host and run | 360 edits, display / UI | 360 edits, resolve | 360 edits, total | All steps, total median / p99 / max |
| --- | ---: | ---: | ---: | ---: |
| Mac baseline | 0.59 / 1.48 | 0.53 | 5.64 | 4.09 / 5.85 / 6.74 |
| Mac `20261230T143433.341Z-2250631155` | 0.31 / 1.16 | 0.42 | 5.28 | 3.85 / 5.39 / 5.41 |
| Linux baseline | 0.74 / 1.64 | 0.40 | 5.46 | 4.10 / 6.77 / 6.93 |
| Linux `20261230T143427.931Z-2616270003` | 0.39 / 1.17 | 0.20 | 4.67 | 3.53 / 5.42 / 6.02 |

Times are in ms. Display recording is part of UI publication. Each
360-edit column gives medians for the largest 31 updates. Both new
runs submitted all 250 steps within 8.33 ms with no plan rebuilds,
full view snapshots, registrations, label repaints or glyph misses.
The Mac supplied 250 drawable times. Linux supplied estimates.
Neither supplied table refresh sequences. A single launch per host
does not establish a bound on tail latency or qualify slower hardware.

**Controls.** Median / p99 callback to submit in ms on the same launches.
The small edit and scrolling controls varied in both directions. The Mac
supplied drawable times for 694 of 696 scroll moves.

| Host | Small edit | Same edit with unrelated content | Active scroll |
| --- | ---: | ---: | ---: |
| Mac baseline | 2.10 / 3.03 | 2.12 / 3.03 | 2.30 / 3.52 |
| Mac | 2.22 / 3.17 | 2.04 / 2.90 | 2.31 / 3.67 |
| Linux baseline | 0.70 / 1.13 | 0.70 / 1.23 | 0.81 / 1.46 |
| Linux | 0.75 / 1.12 | 0.66 / 0.87 | 0.86 / 1.42 |

**Correctness.** Repeating `GPUViewTests` in the [same GPU lanes](#publication-and-planning-with-shared-bindings)
on Metal (`20261230T143541.414Z-3906510290`) and Vulkan
(`20261230T143515.180Z-494577999`) matched the [fresh reference](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
byte for byte over 250 warmed steps at each of 1× and 2× per host.
Each replay reused all 52,560 paint registrations, created no text
layouts and examined at most four extra repair candidates per step.

Linux debug run `20261230T143636.133Z-2266634793` passed 1,483 UI,
frame planning, frame execution and render model tests, including
cached results. The [atlas tests](../../../frameworks/rendering/Tests/FrameExecutionTests/GlyphAtlasTests.swift)
check that a hit skips paint preparation and incompatible placements
fall back to painting. The [label tests](../../../frameworks/ui/Tests/UITests/TextSystemTests.swift)
cover changes to color, style and font generation, plus transformed
manual drawing.

### Glyph identity across display scales

December 31, 2026. Compare [plain text and repeated letters](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
against freshly painted labels with a corner mask outside the ink.
Compare every byte. Use `glyphsMatchIsolatedText` in
`apple-gpu.GPUViewportTests.macos-arm64` and `gpu-drm.linux-x86_64`.
Include 1×, 1.2×, 1.25×, 4/3×, 1.5×, 1.75×, 2×, 2.625×, 3×, 3.5× and
4×. Require atlas use, no direct glyphs in the reference and fewer than
one miss per two placements on the repeated text. The other panel
includes mixed scripts, combining marks, ligatures and emoji.

**Cache identity.** Count new atlas slots on the first capture of the
repeated panel with scale support enabled in both builds. Before rounding,
Metal used `20261231T205857.831Z-2317077464` and Vulkan used
`20261231T205852.969Z-3343770008`. With horizontal mask phases, use
`20261231T205932.881Z-3629156500` and `20261231T205928.972Z-1819784079`
respectively. The renderers used the M2 Ultra and RTX 4090 offscreen.
These counts measure reuse on first paint. They predict no timing gain
for a warmed table that already has zero misses.

| Scale | Metal misses before / after | Vulkan misses before / after |
| --- | ---: | ---: |
| 1× | 242 / 77 | 227 / 76 |
| 1.5× | 244 / 76 | 235 / 69 |
| 2× | 244 / 77 | 228 / 79 |
| 3× | 244 / 75 | 232 / 73 |

**Raster choice.** At 4× a 256 × 42 point label exceeds the page pixel
limit. In Metal run `20261231T205720.621Z-2011778964` the processor atlas
differed by one channel value from the standalone Graphite texture even
with exact phases. Keep that label on its standalone path. The 176-point
control still fits a page and exercises direct glyphs. Check this boundary
again if the page limits or Metal painting policy change.

**Verification.** Metal with API and GPU validation
(`20261231T210212.191Z-3869879858`) and Vulkan
(`20261231T210207.977Z-3201103769`) passed all eleven scales, residency
and mutation comparisons. All 250 warmed table frames per backend at
1×, 1.5× and 2× matched fresh isolated painting with plan reuse and
zero glyph misses. Linux `FrameExecutionTests` passed including reuse
across scale changes (`20261231T210045.399Z-1663864201`).
The iOS 27 device build and iPad Simulator fixture passed
(`20261231T210049.933Z-3490309060`). Physical iPhone rendering remains
unmeasured for this change.

### Scene compilation and glyph residency

**December 30, 2026 UTC.** Repeat the [table and controls](#large-table-updates)
on the same M2 Ultra at 5120 × 2880 and i9-13900KF with RTX 4090
rendering and driving HDMI-A-2 at 3840 × 2160. Both used fixed 120 Hz,
automatic clocks, ordinary desktop load and no profiler. Start with
the [previous renderer](#resolving-glyphs-and-recording-labels) with
the additional counters enabled, then run the revised renderer twice.

The [fixture](../../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
appends scene publication, scene compilation, target acquisition,
recording and backend finalization to `means` and `slow10` in ns.
Publication includes admission. Recording includes composition.
Use the same ten slowest callback-to-submit samples for all stage
means within one launch. These intervals overlap other counters.

Each baseline created zero registrations but read the registry 45,642
times in the compiler over 250 steps. Sharing descriptions already
pinned by each revision brought `compiler_reads` to zero on both hosts.
This counter excludes snapshot pins and frame-time resource reads.
The [partial scene control](../../graphics/render-benchmarking.md#partial-scene-selection)
checks how this scales with unrelated layers.

| Host and run | Slowest ten, mean publication / compilation | 360 edits, median total | All steps, total median / p99 / max |
| --- | ---: | ---: | ---: |
| Mac baseline `20261230T145550.427Z-1271422666` | 0.93 / 1.02 | 5.33 | 4.00 / 5.62 / 5.63 |
| Mac `20261230T151124.497Z-146589384` | 0.82 / 0.34 | 5.04 | 3.71 / 5.36 / 5.39 |
| Mac repeat `20261230T151337.692Z-2462156281` | 0.83 / 0.33 | 5.00 | 3.67 / 5.26 / 5.50 |
| Linux baseline `20261230T145545.391Z-1241600572` | 0.59 / 0.73 | 4.68 | 3.56 / 5.26 / 5.30 |
| Linux `20261230T151119.332Z-730473547` | 0.61 / 0.31 | 4.33 | 3.31 / 4.73 / 5.01 |
| Linux repeat `20261230T151333.562Z-1353828677` | 0.58 / 0.30 | 4.25 | 3.25 / 4.49 / 4.66 |

Times are in ms. Total measures callback to submission. Each revised
run submitted all 250 updates within 8.33 ms with zero plan rebuilds,
full view snapshots, new registrations, label repaints or glyph misses.
The Mac supplied drawable times and Linux supplied estimates. Neither
reported refresh sequences for the table. These results cover the two
measured machines only.

**Controls.** Median / p99 callback to submit in ms on the same
revised launches. The final column gives median movement to display
time in ms for the active scroll.

| Host | Small edit | With unrelated content | Active scroll | Scroll to display |
| --- | ---: | ---: | ---: | ---: |
| Mac | 2.14 / 2.92 | 2.07 / 2.95 | 0.38 / 2.21 | 23.94 |
| Mac repeat | 2.19 / 2.87 | 2.12 / 3.11 | 2.23 / 3.73 | 15.74 |
| Linux | 0.71 / 1.08 | 0.72 / 1.09 | 0.81 / 1.55 | 9.38 estimated |
| Linux repeat | 0.67 / 1.07 | 0.70 / 1.01 | 0.82 / 1.37 | 9.33 estimated |

Mac supplied drawable times for 695 of 696 moves on both launches.
The first launch submitted much earlier and showed the result about
one refresh later. Median time from submission to display was 23.57 ms
versus 13.56 ms on repeat. The [queue investigation](#mac-scroll-presentation-latency)
located the persistent wait between submission and GPU execution.

**Glyph pressure.** The [foreground comparison](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
cycles through eight variants of twenty labels at 2×. Compare both
retained isolated painting and direct drawing to a fresh isolated
renderer for each variant. One page missed on every step and fell
back to painting every fourth step on Metal
(`20261230T150534.650Z-2072760485`) and Vulkan
(`20261230T150635.992Z-2279212731`). Vulkan also differed from fresh
pixels on both retained routes (`20261230T150713.482Z-1602966955`).
Replaying positioned glyphs with the current foreground fixed that
discrepancy before expanding the atlas (`20261230T150759.242Z-4138383831`).
The [atlas](../../graphics/rendering-architecture.md#glyph-composition)
now admits up to three pages on demand. Require no direct label repaints
and no misses on the second cycle. The [atlas tests](../../../frameworks/rendering/Tests/FrameExecutionTests/GlyphAtlasTests.swift)
exercise eviction and recording failure separately.

**Verification.** Metal `20261230T151453.781Z-31893888` and Vulkan
`20261230T151432.925Z-182894083` passed the pressure check, the mixed
script and emoji comparisons, and the fresh table check. All 1,000
table frames matched byte for byte across 250 steps at 1× and 2× on
each host. Each replay reused 52,560 registrations, created no text
layouts or registrations and examined at most four extra repair
candidates per step.

Linux debug run `20261230T151432.902Z-704128797` passed 1,583 tests
across UI, render model, frame planning, frame execution, render host
and renderer. The [partial plan tests](../../../frameworks/rendering/Tests/FrameExecutionTests/IncrementalPlanningTests.swift)
exercise shared and hidden paintings, changes to visibility and
earlier readers.

### Mac scroll presentation latency

**December 30, 2026 UTC.** A window can deliver a new frame every
refresh while showing each edit a refresh late. Run
`ApplicationSceneTests/scrollAfterIdle` on `mac-display.macos-arm64`
with `--interrupt-desktop --repeat 3` after coordinating display use.
These runs used the M2 Ultra for rendering and display, 5120 × 2880
backing at fixed 120 Hz, automatic clocks and ordinary desktop load.
The window rests for two seconds, then changes on 720 successive turns.

The [fixture](../../../integration-tests/rendering/Sources/RendererScenes/MutationWindow.swift)
summarizes signed offsets after recording. GPU start can precede the
return from submission. Compare drawable times to their own display
link targets. `over_half_period` counts results more than half a fixed
period behind target. `longest_run` counts consecutive such submissions
and breaks at missing feedback. Neither count establishes missed
refreshes. A zero drawable time supplies [no timing evidence](#resuming-after-idle).

Run `20261230T170200.515Z-409620753` reproduced the two states on the
same build. All 2,160 submissions met their deadlines. Times are medians
in ms. Edit latency covers all timed edits, including periodic text
changes.

| Launch | Callback to submit | Submit to GPU start | GPU composition | Edit to drawable | Behind / timed, all turns |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.37 | 7.37 | 0.155 | 24.01 | 717 / 717 |
| 2 | 2.34 | 0.96 | 0.182 | 15.74 | 0 / 718 |
| 3 | 2.40 | 0.95 | 0.181 | 15.68 | 0 / 718 |

**Locating the wait.** In a temporary diagnostic build, signal a shared
event on the [composition queue](../../../backends/metal/Sources/CompositionMetal/CompositionQueue.swift)
immediately before and after [waiting for the drawable](https://developer.apple.com/documentation/metal/mtl4commandqueue/waitfordrawable%28_%3A%29).
Record notification times separately from the commit's GPU timestamps.
With a four-second rest and 240 turns (`20261230T171136.798Z-2954074470`),
the first two launches had median notification separations of 0.014
and 0.013 ms. In the third, 236 of 236 timed results were behind.
Separation across 160 pairs was 7.40 ms at median and 7.23–7.46 ms
at p5–p95. These are host observations, subject to notification delay.
GPU work began a median 0.39 ms after the presentation of the frame
two submissions earlier. The same relationship held without markers.

**Draining the queue.** In `20261230T170311.883Z-2243716541` a temporary
fixture left exactly one callback after edit 240 unchanged, then
continued with edit 241. All 720 edits still submitted in each launch.
Compare the two adjacent drawable times and the median latency on each
side of the unused turn.

| Launch | Before, ms | After, ms | Display interval across the unused turn, ms |
| --- | ---: | ---: | ---: |
| On target | 15.75 | 15.74 | 16.67 |
| Behind | 23.96 | 15.75 | 8.33 |
| Behind | 23.93 | 15.73 | 8.33 |

The two delayed launches recovered immediately for all 480 remaining
edits. Applying the same pause to the healthy window cost a refresh.
Preserve every pending edit and verify the next visible interval.
An isolated late result or an untimed frame after rest is insufficient.

**Other controls.** Delaying one GPU clear in an AppKit
control (`20261230T170126.724Z-3233701440`) produced isolated late
frames with gaps in the offered targets. It did not reproduce sustained
lag. Setting the layer's drawable count to two produced four healthy
full runs (`20261230T170425.381Z-2075127261` and
`20261230T170500.204Z-1524846467`). The link supplied three distinct
texture objects even at that setting (`20261230T171032.722Z-1153509753`).
Object identity alone cannot establish backing allocation count.
These runs do not establish a pool-size fix.

**Verification.** With all temporary changes removed, the three
launches of `20261230T171259.367Z-741742553` reported longest runs of
1, 717 and 0. Independently sorting the raw observations by submission
serial and recomputing the offsets, quantiles and counts matched each
summary. Keep the timing check descriptive. Display cadence alone
cannot detect this delay.

#### Mac presentation backlog after idle

**Where a delay starts.** Repeat 60 scroll edits after each two-second
rest in one window. In Metal System Trace, join each present request to
the next swap of its surface and the swap to the display queue by swap
ID. Align the clocks with timed drawable feedback. Of 390 requests
covered in `20261230T210830.408Z-1719268931`, 372 of 376 timed results
agreed with swaps within 1 µs. Four had no matching swap.
All 14 untimed drawables had matching swaps.

In seven starts the first surface reached its target. The second
surface sometimes entered the display queue later than the swap
record's desired time, about 1.53 ms before the link target. Times
below are offsets in ms from that second target.

| Second frame | Starts | GPU finished | Display queued | Swapped |
| --- | ---: | ---: | ---: | ---: |
| On target | 4 | −13.79 to −13.45 | −2.60 to −2.01 | +0.01 to +0.02 |
| One refresh late | 3 | −14.74 to −14.10 | −1.17 to −0.76 | +8.35 |

The three late frames had already delivered untimed callbacks more
than 7 ms **before** target. The third frame was also late. The link
then advanced the next target by two periods and the display caught
up without a gap between the third and fourth swaps. This locates a
delay downstream of GPU execution. These recoveries do not identify
what delayed queueing inside macOS or prove how every backlog starts.

**Why it persists.** The [Mac gate](../../../platforms/apple/Sources/ApplePresentation/AppleOutput.swift)
returns capacity on GPU completion. The display can still be showing
an older frame when the next GPU slot opens. In a temporary build, record the
submission serial, drawable ID, admission time and presentation handler
arrival alongside each observation. Across 24 starts in
`20261230T210458.687Z-902194721` and `20261230T210549.236Z-1886535457`,
one stayed behind. Starting with its third submission, GPU work began
after the link deadline despite early CPU submission. From the sixth
through the sixtieth, two earlier presentation callbacks were still
pending at every admission. All 57 timed frames were late. In the
other 23 starts, two callbacks were pending at ten display link
callbacks and zero admissions. Submitting once per refresh replaces
exactly what the display consumes. The extra frame stays queued.

**Why a callback limit fails.** Temporarily refuse admission with two
presentation callbacks pending. In `20261230T211505.648Z-1970219475`,
two of nine launches deferred once. Both kept all 60 edits and an
8.33 ms display interval. Edits six and seven still took about 24 ms.
Both had started before their eventual rendering turns. Run
`20261230T211637.724Z-735965802` hid the thirtieth callback from that
count for 5 ms. Both healthy launches then showed a 16.67 ms gap,
even though every timed frame reached its own target. A callback can
be late while the display is on time.

**Check whether the target has room.** Test this only on a fixed
refresh display with a single stream of ordered presentations. At
the start of the [Mac display link callback](../../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift),
take the most recent reported submission in serial order. Given a
nonzero drawable time, round the interval from that time to the offered
target to the nearest number of refresh periods. If that many subsequent
frames have already been submitted, they occupy every opportunity through
the target. Leave the UI request and redraw pending for the next callback.
An advanced link target makes room automatically. This experiment changes
neither GPU retirement nor the drawable wait.

Replay the nine 720-step launches above with feedback arriving 0, 5,
10 or 20 ms after each timed presentation. These delays are modeled.
In all four affected launches, the first full target was at edit 7,
8, 9 or 10 respectively. The condition cleared at the deliberate gap
before edit 241 in both runs that recovered. It never held in the
other five launches. Replay checks detection only.

In 29 live launches the prototype delayed delivery of feedback for edit
30 to the experimental check by at least 5 ms. Each launch ran 60 edits
after two seconds
(`20261230T211814.062Z-1269100336`, `20261230T211916.290Z-336455880`,
`20261230T212014.738Z-961351353`) or four seconds
(`20261230T212322.482Z-1710575420`). None paused for the delayed
notification. Only launch six of the four-second run deferred a turn.
Frame three had appeared in frame four's slot. Frames four and five
were already submitted, leaving no room for frame six at the offered
target. The presenter kept the request pending until the next offer.
Edit six took 16.58 ms after 24.09 ms for edit five. The
display interval across the deferral was 8.33 ms. All 55 remaining
edits including edit six met their targets within 0.04 ms, with
15.72 ms median latency. All 60 edits reached submission.

With no artificial delay, three 720-edit runs of the prototype
(`20261230T212453.157Z-3752261122`) had longest late runs of 1, 0
and 1. None needed intervention. The original fixture passed with
all experiments removed (`20261230T212603.493Z-3435284640`).

For a stress control, holding the first GPU commit behind a shared
event for 10 ms did not reproduce the backlog in three launches
(`20261230T212237.922Z-3461508134`). Requesting an explicit later
time on the display link's drawable raised an exception in
`CAMetalDrawable presentAtTime:` (`20261230T212151.295Z-2810048924`).
Neither control provides a repeatable trigger.

**Decision.** Keep production scheduling unchanged. One live recovery
warrants a focused test of admission before UI sampling. It cannot
establish how long that launch would have stayed behind on its own.
Repeat on sustained cases and verify latency from independent input,
since a delayed sample starts the fixture's edit clock later. Test
out-of-order and missing feedback, failures, superseded frames,
attachment replacement and a last edit before idle. Discarded work
can make submitted counts overstate display demand. Keep the check
local to the Mac presenter and bypass it without a reliable fixed
period and a valid presentation on the current attachment.

#### Metal 4 controls for sustained lag

**December 30, 2026 UTC.** A single fullscreen Metal 4 clear can stay
one refresh late even when submitted inside the display link callback.
Use the opening case of `ApplicationSceneTests/metalResume` on the same
120 Hz display. Compare each nonzero shown time with its own target
and callback. Keep untimed frames in the submission count. This is an
intermittent observation, so keep latency out of the pass condition.

**Lifetime.** In three 720-edit scroll launches, alternate 120 replies
with and without an extra autorelease pool around rendering. Keep weak
references to the drawable objects and record texture identity at each
reply (`20261230T213614.787Z-1276005375`, `20261230T213655.592Z-4103856743`).
All 2,160 objects were still live immediately after rendering. After
the first three textures per launch, 2,149 of 2,151 uses repeated the
texture from three frames earlier. No timed frame was a refresh late.
The extra pool gave no evidence of earlier reuse. This samples object
lifetime, not when the display stopped reading a texture.

**Handoff and acquisition.** In a temporary version of the control,
repeat the opening case six times per launch. Alternate drawing inside
the callback with dispatching to the main queue after callback return.
Keep the same preparation offset from callback entry. Reverse the
order in the second launch. The handoff isolates callback return without
reproducing the application's cross-thread work. For independent
acquisition use the window's display link and call `nextDrawable()`
after preparation. Compare callback to drawable time across link types
because their target timestamps have different meanings.

| Metal 4 path | Bursts | Median callback to shown per burst, ms | Median display interval, ms |
| --- | ---: | ---: | ---: |
| CAMetalDisplayLink, inside callback | 6 | 15.75–15.81 in five, 23.85 in one | 8.33 |
| CAMetalDisplayLink, after callback | 6 | 15.74–15.79 | 8.33 |
| Independent, three drawables | 6 | 16.08 in one, 22.62–23.09 in five | 8.33 |
| Independent, two drawables | 6 | 30.90–31.42 | 16.67 |

All 87 timed frames in the first burst of `20261230T213745.752Z-3558528678`
were late. The second launch (`20261230T213827.376Z-268808826`) had no
sustained lag. The handoff is unnecessary to reproduce the problem.
These counts do not establish relative incidence. Independent acquisition
increased callback-to-submit time to 7.58–8.11 ms in the five slow bursts
with three drawables (`20261230T213903.200Z-1182812553`) and 16.08–16.56 ms
with two (`20261230T213942.826Z-2321818954`).

**Drawable wait.** In all 720 scroll edits of
`20261230T214113.585Z-1696771938`, nine of ten composition runs and
eleven of twelve batches preceded the first drawable write. Submit this
prefix separately on the same queue before the drawable wait, keeping
the final render encoder's queue barrier. In two experimental launches
(`20261230T214210.925Z-114270403`), median submission to GPU retirement
fell from 1.42 to 1.33 ms. Callback to submission rose from 2.30 to
2.39–2.44 ms. Edit to shown stayed at 15.69–15.73 ms. Neither version
encountered sustained lag here. The clear control has no offscreen work
to split and still reproduced it.

**Verification.** With the 90-frame control retained and the experimental
renderer changes removed, `20261230T214304.195Z-1756491314` passed both
fixtures. One clear was a refresh late and all 718 timed scroll frames
were on target. In three more launches under Metal System Trace
(`20261230T214353.367Z-2758386927`) the opening bursts had zero, one and
zero late timed clears. None reproduced the sustained case.

Keep the display link, current handoff and single composition submission.

#### First swap in a sustained Metal 4 backlog

**December 30, 2026 UTC.** The display held the idle surface one refresh
longer than the first target. The long GPU waits started two submissions
later. Metal System Trace captured both events in the same fullscreen
AppKit control, with no Nucleus renderer or asynchronous UI handoff.

For `20261230T214845.461Z-1832804418`, run only the opening clear case,
shortened to 45 frames, in nine fresh processes. Keep the 30 warmup
frames, two-second rest and 1.5 ms preparation offset. Record each
drawable ID, raw host times, link deadline, GPU start and end from
commit feedback, and presentation handler arrival. Align the trace
using handler IDs and times, then refine the offset with timed swaps.
All 384 nonzero drawable times matched their surface swaps within 1 µs.
For launches 2, 3 and 9 the first 45 swaps after resume matched the
45 requests in order by surface ID, including the untimed frames.

Times in ms from each launch's first callback. The previous surface
is the last recorded display swap before that callback. Each launch
requested its first presentation within 3.85 ms.

| Launch | Previous surface | First GPU end | First display queue | First target | First swap | Third surface | Third GPU start | Fourth target |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 3, on time | 130 | 6.76 | 13.78 | 16.54 | 16.55 | 130 | 20.80 | 41.54 |
| 2, recovered | 103 | 6.63 | 14.51 | 16.54 | 24.88 | 129 | 19.53 | 49.87 |
| 9, sustained | 167 | 7.07 | 14.81 | 16.52 | 24.87 | 167 | 25.27 | 41.52 |

**Launch 9.** The system queued the first surface even before the swap
record's desired time of 14.99 ms. Its actual swap was a refresh late.
The first two GPU clears had finished by 11.98 ms. The third needed
surface 167, still on display. From frame 3 through 45 the GPU started
0.35–0.45 ms after the swap two submissions earlier. All 45 CPU
submissions beat their deadlines by at least 3.69 ms. All 45 swaps
lagged their link targets by 8.350–8.353 ms while maintaining 120 Hz.
The first three callbacks reported zero drawable times.

**Launch 2.** Another surface had replaced the app's last warmup surface
129 during idle. The third clear could use 129 before the first swap.
The first three swaps were a refresh late. The link advanced the fourth
target by two periods, and the fourth swap landed on target just 8.33 ms
after the third. In launch 3 the idle surface was reused on frame 3,
but the first swap was on time. Neither reuse nor a late first swap alone
explains sustained lag.

The trace establishes the order of events. It does not explain why the
first swap slipped or why the link sometimes advanced its target. Keep
the drawable wait and verify any recovery against actual swap intervals.
The original 90-frame control passed after removing instrumentation
(`20261230T215150.976Z-3400496041`).

#### First clear preparation after idle

**December 30, 2026 UTC.** Starting immediately did not guarantee the
first swap or prevent sustained lag. Delaying the first clear far enough
could instead leave its surface out of the recorded swaps altogether.

Repeat the 45-frame control above eight times per process, three processes
per trace. Change only the delay before encoding the first clear after
each two-second rest. Keep the 30 warmup frames and subsequent clears at
1.5 ms. Use the following orders in ms.

- `20261230T221026.912Z-2517182757` used 0, 3, 1.5, 4.5, 3, 0, 4.5, 1.5.
- `20261230T221418.865Z-1340716812` used 4.5, 1.5, 3, 0, 1.5, 4.5, 0, 3.

Identify the first surface swapped after resume from the display trace.
Stop attributing a request to a surface once another request reuses it.
Of 2,044 nonzero drawable times, 2,040 matched a swap within 1 µs. The
first clear reported no time. The table shows median ms from callback
entry and counts out of twelve resumes per row.

| Requested delay | Submitted | GPU finished | First surface on target | First surface one refresh late | Second surface appeared first |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 1.82 | 3.30 | 2 | 10 | 0 |
| 1.5 | 3.65 | 5.12 | 4 | 8 | 0 |
| 3 | 5.49 | 6.94 | 7 | 5 | 0 |
| 4.5 | 7.48 | 9.01 | 0 | 1 | 11 |

All 48 first submissions met the link deadline. In the 11 cases where
the GPU finished after that deadline, the app requested the first
surface again before the first recorded swap. That swap used the second
surface at 33.13–33.25 ms. This association does not establish a GPU
deadline. In the other 37 cases the first surface appeared around
16.55 or 24.88 ms. Median time from the swap record's generation to
display queue entry was 4.85 ms on target versus 7.68 ms when late.
The last warmup surface remained the last recorded swap through idle
in 45 of 48 cases, including every immediate start.

The three fresh launches starting at 4.5 ms stayed late for all 41 timed
frames each. None of the nine later resumes at that setting did. Without
tracing, run only one burst per fresh process. One of three launches at
4.5 ms (`20261230T221742.566Z-3292883071`) and two of three at zero
(`20261230T221817.833Z-90247683`) stayed late for all 42 timed frames.
These small, ordered samples cannot rank delays by likelihood of lag.
Keep the host free of artificial delays. For further diagnosis compare
display work between generation and queue entry for on-time and late
swaps with similar GPU completion times. The restored control passed
(`20261230T221917.301Z-726205962`).

#### Selected monitor input after idle

The same Mac can stay one refresh late while the monitor is showing
its output. On December 30, 2026 UTC the Dell S2725QC remained connected
to the M2 Ultra over USB-C throughout. The monitor showed HDMI 2 during
the preceding preparation tests and USB-C during the repeat. The Mac
reported 2560 × 1440 logical, 5120 × 2880 backing at 120 Hz. Keep
automatic clocks and ordinary desktop load. Times refer to the Mac
display path. No optical measurement was made.

Repeat both preparation orders above with USB-C selected
(`20261230T223827.737Z-2500306218`, `20261230T224145.277Z-388616265`).
Of 2,051 timed results, 2,042 agreed with display swaps within 1 µs.
The first three columns of counts describe the first swap in each
of 48 resumes. The last counts bursts where every timed clear was late.

| Selected input | First on target | First a refresh late | Second appeared first | Sustained |
| --- | ---: | ---: | ---: | ---: |
| HDMI 2 | 13 | 24 | 11 | 3 |
| USB-C | 14 | 28 | 6 | 0 |

Without tracing, repeat three fresh launches per delay. At 4.5 ms,
one HDMI 2 launch and all three USB-C launches stayed late
(`20261230T224504.458Z-3007938513`). On USB-C all 125 timed clears
were a refresh late. Median callback to presentation was 23.86–23.87 ms
per launch at 8.33 ms intervals. All 135 submissions met their deadlines.
At zero delay, two HDMI 2 launches and no USB-C launches stayed late
(`20261230T224533.490Z-2976726700`). These sequential samples establish
that both conditions can reproduce the backlog. They cannot establish
whether input selection affects its frequency.

With instrumentation removed, both original fixtures passed on USB-C
(`20261230T224603.074Z-2716687183`). All 718 timed scroll edits were
on target, with median edit to presentation of 15.73 ms.

#### Built-in 60 Hz display after idle

On December 30, 2026 UTC the M5 MacBook Air drove its own 2560 × 1664
panel on AC power with automatic clocks and Low Power Mode off. Background
work included Siri and ANE compilation. The Air ran macOS 27.4 and the
Studio 27.3, both with Xcode 27C47 and Metal 32023.928. The Air's
fullscreen window covered 1710 × 1074 points below the camera housing
(3420 × 2148 backing). The test checks coverage from y = 38, the
37.5-point safe area rounded up to the window boundary.

Run `ApplicationSceneTests/scrollAfterIdle` on `mac-display.macos-arm64`
with `--interrupt-desktop`. In Metal System Trace
(`20261230T232642.132Z-631754654`), match each fixture present request
to the next display swap of that surface before reuse. The trace covered
442 requests after idle and ended before the last two swaps. Align the
clocks by the median difference between swap and drawable times. All 438
timed pairs agreed within 1 µs. Times below are ms after resume.

| Scroll frame | Submitted | Target | Display swap | Drawable time |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 5.36 | 37.42 | 37.45 | none |
| 2 | 21.72 | 54.09 | 54.11 | none |
| 3 | 38.46 | 70.76 | 70.78 | 70.78 |

The first frame reached the display path two refreshes after its
callback. Waiting for a nonzero timestamp would overstate that delay
by another two refreshes. These are display swaps, not optical timings.

Without tracing, use `--repeat 3` separately for the scroll
(`20261230T232834.696Z-1003187805`) and `ApplicationSceneTests/metalResume`
(`20261230T233112.501Z-31672824`). In each launch the first two
submissions were untimed. Count a timed frame as late beyond half a
period past its target. Ranges below span the three launch medians.

| Work after two seconds idle | Callback to submit | To presentation | Late / timed |
| --- | ---: | ---: | ---: |
| 720 scroll edits, times for moves from edit to presentation | 1.66–1.86 ms | 32.82–32.85 ms | 0 / 2,154 |
| 90 Metal 4 clears, 1.5 ms preparation, from callback | 2.49–2.51 ms | 32.89–32.90 ms | 0 / 264 |

Exclude a windowed control that targeted about 50 ms. Following the
scroll immediately, the control could stay at 900 × 632 points. Move
its settling interval before the fullscreen request and start the link
on AppKit's fullscreen notification. Both fixtures passed together
(`20261230T232955.683Z-3250636181`).

The Air reproduced missing timestamps but showed no sustained extra
refresh in these samples. Its normal target was already two periods
ahead, as on the Studio. The machines differ in refresh rate, display
path, silicon and OS. The [same-display comparison](#direct-and-composited-presentation)
below isolates refresh rate on the Studio.

#### Direct and composited presentation

**December 30, 2026 UTC.** Both Macs already presented the opaque
fullscreen Nucleus window directly at their scaled desktop resolutions.
Making the window translucent added about one refresh. Direct presentation
still targeted about two periods ahead and could stay a third period
behind the callback on the Studio.

Use the same machines and toolchains as above. Keep automatic clocks,
AC power and ordinary desktop activity, including WindowServer and menu
bar agents. Temporarily pass `MTL_HUD_ENABLED=1` to the fixture in
`SceneApplication`. Read the [Metal HUD's present mode](https://developer.apple.com/documentation/xcode/understanding-metal-performance-hud-metrics)
from the fixture's own window with ScreenCaptureKit. Select the key window
by number, since the largest window can be the fullscreen backdrop.
Sample during scrolling or just after the first clear burst. The HUD
samples a mode, not a per-frame history. Capturing can disturb timings.
Use drawable timestamps for medians and exclude untimed submissions.

Run `ApplicationSceneTests/scrollAfterIdle` as above. For the second
condition set the key window's alpha to 0.85 three seconds after launch.
Times are median move edit to presentation in ms, one launch per cell.

| Display | Direct | Composited |
| --- | ---: | ---: |
| Studio, Dell at 120 Hz | 15.70 (`20261230T233949.039Z-3090976195`) | 24.80 (`20261230T234506.013Z-2640814709`) |
| Air, built-in at 60 Hz | 32.80 (`20261230T234335.273Z-1560373110`) | 49.88 (`20261230T234509.379Z-3793129132`) |

The AppKit clear control also switched from Direct to Composited with
window alpha. Median callback to target increased from 15.77 to 24.86 ms
on the Studio and 32.82 to 49.93 ms on the Air. The opaque controls were
`20261230T233819.823Z-2234363610` and `20261230T233821.245Z-811085349`.
The translucent controls ran alongside the opaque scroll tests on the
Studio and Air (`20261230T233953.112Z-3620336715` on the Air). All 86
timed Studio clears in that translucent launch missed the later target by
another refresh. Its median callback to presentation was 33.21 ms.

**Same display.** In `20261230T234133.011Z-134133381`, temporarily
select each Studio mode for the lifetime of the test process. Run three
90-clear bursts per mode in one fresh fixture per row, in table order.
Keep 30 warmup clears, two seconds idle and 1.5 ms preparation. All four
HUD samples showed Direct. Times span burst medians in ms from callback.

| Backing | Hz | Target | Presentation | Late / timed |
| --- | ---: | ---: | ---: | ---: |
| 5120 × 2880 | 120 | 15.74–15.78 | 15.74–15.79 | 2 / 263 |
| 5120 × 2880 | 60 | 32.24–32.29 | 32.25–32.29 | 0 / 264 |
| 3840 × 2160 | 60 | 32.28–32.30 | 32.28–32.30 | 0 / 264 |
| 3840 × 2160 | 120 | 15.71–15.73 | 15.72–15.73 | 1 / 263 |

The scaled 60 Hz scroll also showed Direct, with 32.16 ms median move
latency. Matching panel pixels did not recover a refresh. Restore the
scaled 120 Hz mode. In three fresh launches with only the first clear
delayed to 4.5 ms (`20261230T234343.058Z-2226874017`), all three HUD
samples showed Direct. The first launch met all 87 timed targets.
The next two missed all 86 each, with medians of 23.85 and 23.84 ms
despite targets 15.50 ms ahead.

As an independent check, revisit the three sustained opening bursts in
`20261230T221418.865Z-1340716812` without the HUD. All 123 timed
requests matched swaps of their own surface before reuse. Within each
burst the difference between swap and logged drawable times varied by
less than 0.011 ms. A persistent switch to composition is unnecessary
to explain sustained lag. A transient change during resume remains
possible. Keep the opaque layer and existing presentation policy.

**Without diagnostics.** Both original fixtures passed on each Mac.
The Air (`20261230T234604.721Z-2768495124`) had no late timed frames.
On the Studio (`20261230T234600.933Z-416598386`), all 87 timed clears
met their targets, but all 716 timed scroll frames were a refresh late.
The 720 scroll submissions had no gaps. Compare the earlier on-time
Studio run `20261230T224603.074Z-2716687183` at the same 120 Hz mode.

| Studio scroll, medians in ms | On time | Sustained lag |
| --- | ---: | ---: |
| Move callback to submission | 2.29 | 0.38 |
| Submission to GPU start, all edits | 0.95 | 7.27 |
| Move composition on GPU | 0.18 | 0.15 |
| Move edit to presentation | 15.72 | 23.93 |

#### Where a backlogged scroll waits

**December 30, 2026 UTC.** On the same Studio at 120 Hz, once the
scroll fell behind, GPU start tracked release of the previous display
surface. The 7.27 ms median above describes the established backlog.
It was absent from the first three submissions. Times below are ms
from the first callback of that unmodified 720-edit launch.

| Edit | Submitted | GPU start | GPU end | Target | Drawable time |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 4.48 | 6.34 | 8.52 | 16.42 | untimed |
| 2 | 9.92 | 9.95 | 10.22 | 24.75 | untimed |
| 3 | 19.22 | 20.19 | 20.37 | 33.08 | untimed |
| 4 | 28.25 | 33.48 | 33.64 | 41.42 | untimed |
| 5 | 35.31 | 41.81 | 41.97 | 49.75 | 58.09 |

For every edit from 7 through 720, GPU start followed presentation of
the frame two submissions earlier by 0.36–0.46 ms. In the on-time
control the corresponding range was 2.72–5.63 ms. With three rotating
surfaces, showing frame N−2 releases the surface last shown by N−3
for frame N. The first four untimed results do not identify the first
late swap in this run.

**Queue probe.** Temporarily shorten `scrollAfterIdle` to 60 edits.
In [CompositionQueue](../../../backends/metal/Sources/CompositionMetal/CompositionQueue.swift),
signal a diagnostic shared event after the painting dependencies and
immediately before `waitForDrawable`. Record submission serial, drawable
ID, dependency count, host time before scheduling the signal and host
time at listener entry. A notification gives an upper bound on when
the queue reached the signal. Preserve all existing waits and signals.

In six fresh launches (`20261230T235121.138Z-2496135689`), the second
stayed late for all 57 timed presentations. The first two GPU passes
finished 4.67 and 11.65 ms after the first callback, before even the
first target at 16.55 ms. The third started at 25.28 ms. From edit 6
through 60 the queue notified the listener in a median 0.04 ms, then
another 7.01 ms elapsed before GPU start. The latter followed the
presentation two frames earlier by 0.37–0.42 ms.

**First swaps.** Repeat nine launches under Metal System Trace
(`20261230T235234.372Z-3457392743`). Match requests to swaps by
surface before reuse and join display queue entries by swap ID.
Of 540 requests, 538 matched. All 520 matched timed results agreed
within 1 µs after clock alignment. Launch 4 lacked a first swap match.
Offsets below are relative to the first target, in ms.

| First swap | Launches | GPU finished | Swap record generated | Display queued | Swapped |
| --- | ---: | ---: | ---: | ---: | ---: |
| On target | 5 | −10.63 to −9.56 | −7.37 to −7.27 | −3.43 to −2.41 | +0.01 |
| Late | 3 | −10.72 to −8.41 | −7.38 to −7.26 | +0.62 to +0.89 | +8.34 to +8.35 |

In launches 1 and 6 both first swaps were late. The third target
advanced by two periods and the third swap was on time, 8.33 ms after
the second. Launch 9 took two such advances to catch up. None stayed
late. The three late first swaps separate from the on-time ones between
record generation and queue entry. This does not locate the cause
within macOS, and [a different late swap](#first-swap-in-a-sustained-metal-4-backlog)
was already queued before its desired time.

**Bracket the drawable wait.** Signal a second shared event immediately
after the wait, before committing the composition command buffer. Keep
both listeners on the same Metal listener queue. The first 16 launches
(`20261230T235439.016Z-1703350232`, `20261230T235559.137Z-3099575891`)
had at most one consecutive late result. Add a 2 ms sleep before the
first scroll mutation only (`20261230T235726.509Z-3487996450`). Launch
4 stayed late for all 56 timed presentations. Across all 37 launches
with one or two markers, none of the 2,220 measured submissions had
any painting event waits on the composition queue.

In launch 4 the first three notification gaps were 0.13, 0.07 and
0.13 ms. The fourth grew to 5.73 ms. The median for edits 7–60 was
7.08 ms against 0.15–0.17 ms in the other five launches. These are gaps
between listener callbacks, not exact GPU intervals. In launch 4 the
second callback came 20–59 µs after GPU start on edits 7–60. GPU start
itself followed the presentation two submissions earlier by 0.36–0.42 ms,
matching the unmodified backlog. The first two GPU passes had finished
by 10.11 ms against a first target of 16.50 ms.

**Decision.** Keep the drawable wait. Once behind, the queue waits for
the display to release a surface. Earlier CPU submission can increase
that measured wait without advancing presentation. These runs do not
show why macOS sometimes misses the first target or why the link
sometimes fails to advance a target to recover. Judge any recovery by
independently timestamped input and actual swap spacing.

After removing both markers and the delay, two original 720-edit runs
passed (`20261230T235836.244Z-1764032148`). One of 1,435 timed frames
was late. Both runs had 15.72 ms median move latency.

### Final surface traffic

In the [physical repeat](#scrolling-through-a-clip), all 360 Mac
Motion frames covered 14,745,600 logical target pixels.
On Linux 359 covered 576 pixels and one covered the whole output.
The Mac median final composition took 124 µs for Motion and 124 µs
for Plain text with two passes. Small text under glass took 441 µs
with eleven passes. The full target was common to all three. Separate
the cost of the filter from the cost of supplying the drawable. The filter's
share has since [fallen](#composer-and-scroll-damage) to about 60 µs.

For a diagnostic capture on the same Mac, record Metal System Trace
with Metal GPU Counters during `mutationToPresentation` and correlate
the fixture processes with GPU intervals. In the earlier run
`20261229T223613.051Z-1526413337` the Small and Plain text composition
medians were 590 and 123 µs. Across five active windows the Instruments
`gpu-counter-value` export returned zero for all 342,396 samples each
of GPU Read Bandwidth and GPU Write Bandwidth (IDs 25 and 26).
**Bandwidth is unmeasured.** Require a positive control and isolate
device traffic from other clients before attributing bytes to the app.
Keep [coverage](#reusing-window-surfaces) and GPU duration separate
from external memory traffic.

### Publication to submission

Observation field 19 times the composer inside recording. Planning (9)
and damage, including the repair walk (20), precede it. Fields 30–33
mark enqueue, receipt by the render owner, entry to the render core and
its output report. Fields 34–36 time target acquisition, recording and
backend finalization. Recording **includes** the composer. Use the end of
submission (8) to measure work after the report. Subtract intervals per
frame before computing percentiles. A retry shares the publication's
handoff but has its own rendering interval. Field 16 is the fixture's
capture point, before scene publication on Linux and after it on Mac.

**December 29 UTC.** Both fixed 120 Hz workstations above used ordinary
desktop load and automatic clocks. Mac workspace run
`20261229T222800.194Z-4238310859` and Linux session run
`20261229T222754.550Z-3949909257` each showed all 1,800 edits.
All submissions had ordered timestamps. Medians in µs follow.

| Host and edit | Enqueue to receipt | Receipt to core | Plan | Damage | Composer | Other recording | Remaining core |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Mac motion | 53 | 70 | 181 | 234 | 672 | 149 | 331 |
| Mac large text | 61 | 92 | 187 | 295 | 1,574 | 152 | 342 |
| Mac Rows wrap | 27 | 66 | 345 | 324 | 1,552 | 164 | 358 |
| Linux motion | 13 | 25 | 27 | 35 | 105 | 22 | 68 |
| Linux large text | 5 | 20 | 34 | 66 | 265 | 29 | 78 |
| Linux Rows wrap | 5 | 20 | 81 | 72 | 271 | 30 | 92 |

Receipt to core includes adoption and any wait for the target. Remaining
core time excludes plan, damage, acquisition, recording and finalization.
It includes admission, scene synchronization and presentation. The handoff
accounts for little of the interval on either host. Keep the render owner
independent.

**Stationary layers.** A retained patch already compares its appearances
with the previous plan. Keep the first changed operation there, including
content-only changes. Use that boundary only against the exact predecessor.
Skip the stationary stack when it extends beyond the repair candidates.
Keep the same filter dependency checks when constructing the stack key.
Other plans still compare the drawings. The
[incremental checks](../../../frameworks/rendering/Tests/FrameExecutionTests/IncrementalPlanningTests.swift)
compare keys against a fresh walk across command pages, changes of paint,
candidate limits and older histories (`20261229T223202.352Z-2551557883`).
Metal and Vulkan redraw checks passed in `20261229T223304.730Z-2133212121`
and `20261229T223508.177Z-2862083232`.

Repeat the two runs above with the same modes. Mac
`20261229T223206.153Z-2654046319` and Linux
`20261229T223300.594Z-1185236429` each showed all 1,800 edits. Motion
damage fell from 234 to 144 µs median on Mac and 35 to 22 µs on Linux.
Mac motion used 2.97 million instructions per edit, down from 3.23.
Callback to submit p99 was 2.95 ms on Mac and 0.92 ms on Linux, previously
2.94 and 0.79 ms. The saved work did not establish a tail latency gain.

### Damage work on the Apple list

December 31, 2026 UTC. Repeat `mutationToPresentation` and `scrollAfterIdle`
from [set A](../../graphics/application-render-qualification.md#mac-frame-delivery-after-idle)
at unchanged modes on Studio (`20261231T084959.419Z-3745782563`)
and Air (`20261231T085000.977Z-2551494693`). Reuse the exact
damage union when a backdrop covers every edit. Subtract a single box
in bands and clip one hit without a general sweep. Each column pairs
set A with this repeat. Instructions cover the fixture process per
edit. Damage is the median over all edit types in the launch.

| Workload | Studio M instructions | Air M instructions | Studio damage µs | Air damage µs |
| --- | ---: | ---: | ---: | ---: |
| Small | 3.70 / 3.60 | 3.51 / 3.43 | 207 / 188 | 139 / 118 |
| Large | 3.83 / 3.72 | 3.59 / 3.50 | 199 / 179 | 145 / 122 |
| Rows | 4.18 / 4.01 | 3.92 / 3.83 | 198 / 188 | 156 / 138 |
| Scroll | 6.06 / 5.99 | 5.77 / 5.73 | 389 / 406 | 348 / 345 |

Callback to submission p99 for Motion move, Large text and Rows wrap
was 2.11, 2.94 and 4.06 ms on Studio and 1.01, 1.67 and 2.47 ms on Air.
Work fell modestly. Tail latency remains variable and the Studio still
exceeds all three targets. All 1800 list edits per Mac were timed.
Studio Plain ran one period late throughout despite 1.34 ms median
submission for text. No other list or scroll launch exceeded half a
period late. Scroll retired three untimed submissions on Studio and
two on Air. Keep presentation timing separate from CPU savings.

### Preparing composition and recording draws

December 31, 2026 UTC. Repeat [the list](#damage-work-on-the-apple-list)
and [table](#large-table-updates) in the same Mac configurations.
Composition now records which layers draw in place, deduplicates
paintings with the request index and records image dependencies only
when present. Recording reuses equal repair regions across passes and
translates only the run bounds. Continue to load preserved pixels
between disjoint repair rectangles.

| Run | Studio 120 Hz | Air 60 Hz |
| --- | --- | --- |
| List, composition changes alone | `20261231T090050.779Z-1472726752` | `20261231T090049.074Z-814480456` |
| List, including recording | `20261231T090206.575Z-3851445563` | `20261231T090227.610Z-2468497389` |
| Table, including recording | `20261231T090311.926Z-1675818184` | `20261231T090357.011Z-1948390473` |

The final list run timed all 1800 edits per Mac. Studio had two late
frames each in Large and Motion, Air two in Plain. Both scroll launches
retired two frames untimed and had no late timed results. Callback to
submit p99 for Motion move, Large text, Rows wrap and Scroll move was
2.09, 2.86, 4.07 and 3.55 ms on Studio and 1.03, 1.74, 2.38 and 2.02 ms
on Air. Large used 3.76 and 3.48 million process instructions per edit
respectively. The previous runs measured 3.72 and 3.50 million.
Removing a repeated walk simplifies ownership. These samples establish
no consistent improvement in whole-frame cost.

Both table runs timed 250 of 250 submissions with zero plan rebuilds,
registrations, full snapshots and glyph misses. Callback to submit
median / p99 / maximum was 3.73 / 5.14 / 5.21 ms on Studio and
5.87 / 9.19 / 9.34 ms on Air. For the 31 largest updates the median
UI / resolution / draw preparation intervals were 1.25 / 0.51 / 0.31 ms
and 3.47 / 0.62 / 0.29 ms. Studio painted no new items. Air painted
up to 63 per frame. A glyph miss counter cannot establish how many
requests qualified for the atlas.

### Shared labels at fractional column widths

At 1710 points across 32 columns, a label is 41.4375 points wide.
Its edges can snap to 82 or 83 pixels at 2×. Previously, seeing both
widths for one painting excluded every use from the atlas before lookup.
The [shared placement rule](../../graphics/rendering-architecture.md#glyph-composition)
now clips the larger run to each destination.

On Studio at 120 Hz, temporarily sizing just the table to 1710 × 1074
points reproduced the 63-repaint peak. Across 250 warmed updates,
peak repaints fell to zero. Renderer p99 was 2.13 ms before and 1.45 ms
after. Callback to submit p99 was 5.22 and 5.26 ms respectively. The
diagnostic run included temporary publication probes, so use this
comparison to establish eliminated work only
(`20261231T130306.052Z-2453573041`, `20261231T130710.947Z-1468125001`).

At Studio's normal size (`20261231T130745.636Z-3451414303`), all 250
updates were timed with zero repaints, glyph misses or plan rebuilds.
Callback to submit median / p99 was 3.61 / 5.14 ms. Median publication
for 360 edits was 1.23 ms, compared with 1.15 ms at the narrower size.
Changing geometry alone did not reproduce Air's publication cost.

The [fresh scene comparison](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
uses a 1438-point table on a 1440-point canvas to exercise both rounded
widths at 1× and 2×. All 250 updates per scale matched isolated painting
byte for byte with zero repaints, glyph misses or plan rebuilds on
Metal with API and GPU validation (`20261231T130929.597Z-426989619`)
and RTX 4090 Vulkan (`20261231T130902.123Z-152884904`). Studio's small
edits, large updates and scrolling controls passed
(`20261231T130837.603Z-2823866584`).

### Table publication and CPU placement

Compare work per edit as well as elapsed time. The 360-label updates
executed nearly the same number of instructions during publication on
the M5 Air and M2 Ultra. The difference in time spans the whole pass.
Keep the existing scheduling policy. See also [Mac core placement](#mac-core-placement).

For diagnosis only, sample process resource usage immediately before
and after publication. Join the intervals to the 31 largest edits in
the 250-step table run. These counters include concurrent process work.
The performance-core column compares median performance-core instructions
with median total instructions. Each timing column is an independent median.

| Condition | Instructions (M) | Cycles (M) | Performance-core share | Publication (ms) | Run |
| --- | ---: | ---: | ---: | ---: | --- |
| Studio, 120 edits/s | 7.56 | 2.59 | ~100% | 1.27 | `20261231T143925.873Z-3760407208` |
| Studio, every second callback | 7.68 | 2.44 | ~100% | 1.92 | `20261231T144042.896Z-710557629` |
| Air, 60 edits/s | 7.58 | 4.16 | ~0% | 3.52 | `20261231T143921.930Z-181280927` |
| Air, 4 ms of extra CPU work before each edit | 7.47 | 2.53 | ~100% | 0.92 | `20261231T144115.680Z-1888541736` |

The Studio display stayed at 120 Hz. Halving the edit rate increased
publication time even with similar core placement. On Air the artificial
load raised whole-process instructions from 24.2 to 66.3 million per
step. It changes scheduling, clock speed and cache conditions together.
The shorter publication interval demonstrates sensitivity to CPU state.
It does not justify keeping the CPU busy or forcing a core preference.

| Median ms at normal cadence | Properties and layout | Display | Traversal | Staging and other | Commit and acceptance | Cache |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Studio | 0.08 | 0.35 | 0.33 | 0.31 | 0.12 | 0.09 |
| Air | 0.44 | 1.07 | 0.68 | 0.73 | 0.22 | 0.26 |

The table assigns 1,920 frames when a label invalidates intrinsic size.
Temporarily skipping those assignments at unchanged table size saved
about 0.35 million instructions per large publication on each Mac.
Median publication was 3.19 ms on Air (`20261231T144144.352Z-3427507859`)
and 1.21 ms on Studio (`20261231T144145.435Z-1560510080`). Air's median
callback to submit for these edits moved from 8.78 to 8.74 ms.
Keep the fixture unchanged. A general layout skip must account for
parents that read child intrinsic sizes. For further work, profile
display recording and the two walks that collect and bind changed
paintings before changing layout invalidation.

With all diagnostic changes removed, Air timed 250 of 250 updates with
zero repaints, plan rebuilds and glyph misses. Renderer p99 was 1.64 ms.
Callback to submit median / p99 was 5.88 / 9.09 ms. Of the 31 largest
updates, 22 exceeded 8.33 ms. Their median publication was 3.47 ms and
median callback to submit was 8.77 ms. The small edits, large updates
and scrolling controls passed in the same run
(`20261231T144218.460Z-3151603522`).

### Display traversal and accepted paint references

The [display pass](../../../frameworks/ui/Sources/NucleusUI/ViewLayoutAndDisplay.swift)
keeps one child array per active branch, with the same traversal storage
as layout. Previously a dense pass pushed 1,920 separate references for
the table. The publisher reads retained generations and placement in
place, compares shared text storage before copying layout values and
stages paint ownership changes in order. The
[acceptance pass](../../../frameworks/ui/Sources/NucleusUI/ViewPaintCache.swift)
settles the entire batch and checks each affected registration for
eviction once. This trades a hash table of distinct changes for a list
proportional to the number of changed appearances.

Keep the same table and edit cadence as the preceding checks. Each row
gives median ms for the 31 updates changing 360 labels and callback to
submit p99 across all 250 updates. Display is included in publication.

| Host | Display | Publication | Callback to submit | All p99 | Run |
| --- | ---: | ---: | ---: | ---: | --- |
| Studio before | 0.32 | 1.23 | 4.90 | 5.14 | `20261231T130745.636Z-3451414303` |
| Studio after | 0.32 | 1.12 | 4.89 | 5.02 | `20261231T145602.547Z-3468342501` |
| Air before | 1.02 | 3.47 | 8.77 | 9.09 | `20261231T144218.460Z-3151603522` |
| Air after | 0.98 | 3.36 | 8.51 | 9.02 | `20261231T145559.958Z-1129446385` |

All 250 updates per host had drawable times, with no plan rebuilds,
registrations, full snapshots, repaints or glyph misses. Process
instructions per edit went from 24.53 to 24.34 million on Studio and
24.15 to 23.99 million on Air. These single runs show modest savings
in publication. Air still exceeded 8.33 ms on 21 of 31 large edits,
within its own 60 Hz interval. Neither host establishes a stable gain
in whole-frame latency.

The same final runs include 1,800 list edits and 720 scroll edits
each. Callback to submit p99 for Small text, Large text, Rows wrap and
Scroll move was 2.89, 2.98, 4.30 and 2.11 ms on Studio and 1.90, 1.63,
2.33 and 2.07 ms on Air. Air Small text previously measured 1.64 ms
and Studio Rows wrap 4.03 ms (`20261231T130837.603Z-2823866584` for
Studio controls). Keep both in comparisons of future traversal changes.

The fresh table comparison matched every step at 1× and 2× on
RTX 4090 Vulkan (`20261231T145623.600Z-2510699701`) and Metal with
API and GPU validation (`20261231T145755.889Z-884854710`). Each case
reused 52,560 registered paintings and created no new text layouts
after warmup. The Linux address sanitizer checks for view links and
retained layout lifetime passed (`20261231T145606.317Z-1700330449`).

### Prepared text and binding experiments

Measure the cost of reusing an existing value separately from shaping or
rasterizing a new one. For the 31 largest edits, temporary timers around
360 labels gave the following median totals in ms. The last column times
two consecutive clock reads per label. The intervals include probe cost,
and paint lookup is part of staging, separate from display.

| Host | Find paragraph | Check and return drawing | Finish paint | Find registration | Timer control | Run |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Studio | 0.197 | 0.065 | 0.042 | 0.102 | 0.006 | `20261231T150807.947Z-1595504380` |
| Air | 0.506 | 0.217 | 0.157 | 0.292 | 0.012 | `20261231T150809.425Z-2978816307` |

**Where reuse could help.** A diagnostic used the table's known repeating
values to address warmed paragraphs and recordings by digit. It also
tried a weak reference to a paint registration in a single publisher.
Rotate five cases every eight steps. The table shows lower medians
for six or seven large updates per case, in ms. Each cell gives
publication / callback to submit. Studio ran `20261231T151016.319Z-2438744247`
and Air `20261231T151018.017Z-283874168`.

| Reused directly | Studio | Air |
| --- | ---: | ---: |
| Ordinary lookup | 1.51 / 5.05 | 4.11 / 9.46 |
| Paragraph | 1.36 / 4.85 | 3.59 / 8.98 |
| Paragraph and drawing | 1.26 / 4.79 | 3.91 / 9.00 |
| Paint binding | 1.46 / 5.09 | 3.81 / 9.24 |
| All three | 1.21 / 4.89 | 2.91 / 8.12 |

Even the control paid for extra storage and probes. This experiment
uses foreknowledge of stable sizes, typography and one publisher.
Judge feasibility with separate launches without those timers.

**Ordinary lifetime checks.** A retained recording carried an identity
with a weak reference to its last accepted registration. Check publisher
scope, residency and dimensions before using it. Mutations drop the
identity. This puts a reference on the recording copy path. Large-edit
publication rose to 1.39 ms on Studio and 4.06 ms on Air. Keep paint
ownership in the publisher.

**Application-owned values.** A model indexed the same formatted strings
by cell value. Each prepared value could retain one paragraph, checking
font, width, alignment, wrapping and backend generation. The control
kept only strings. The 9,000 possible slots held 3,845 distinct values
after warmup. This adds ownership outside the shared 4,096-entry history.
On Air the prepared version reduced display time by 0.20 ms but changed
callback to submit by only 0.08 ms. Keep the existing label API.

The following medians cover the 31 largest edits. Total means callback
to submit in ms. The ordinary rows bracket the experiments.

| Check | Studio display / UI / total | Air display / UI / total | Studio run | Air run |
| --- | ---: | ---: | --- | --- |
| Ordinary labels | 0.32 / 1.12 / 4.89 | 0.98 / 3.36 / 8.51 | `20261231T145602.547Z-3468342501` | `20261231T145559.958Z-1129446385` |
| Binding identity | 0.32 / 1.39 / 5.11 | 1.04 / 4.06 / 9.19 | `20261231T151206.701Z-1829525065` | `20261231T151204.447Z-811477681` |
| Stored string | 0.30 / 1.09 / 4.99 | 1.01 / 3.19 / 8.51 | `20261231T151448.377Z-3004333521` | `20261231T151449.560Z-3044934017` |
| Prepared value | 0.25 / 1.07 / 4.93 | 0.81 / 3.25 / 8.43 | `20261231T151335.523Z-1458094314` | `20261231T151333.569Z-4012509515` |
| Fixed cells | 0.31 / 1.05 / 4.96 | 1.08 / 2.76 / 8.07 | `20261231T151524.346Z-2049904101` | `20261231T151525.251Z-65392216` |
| Ordinary repeat | 0.26 / 0.99 / 4.75 | 1.00 / 3.04 / 8.55 | `20261231T151915.328Z-1560568281` | `20261231T151912.265Z-388438453` |

**Fixed cells.** Suppress only the table labels' intrinsic-size invalidation
on text replacement. Preserve paragraph invalidation, display, accessibility
and normal layout on resize. Process instructions per step fell from
24.30 to 23.69 million on Studio and 23.89 to 23.24 million on Air
against the ordinary repeat. Air exceeded 8.33 ms on 12 of 31 large edits,
down from 19. Studio showed no latency gain. All 250 steps at both scales
matched fresh rendering on Vulkan (`20261231T151633.977Z-1150745210`)
and Metal with API and GPU validation (`20261231T151638.858Z-3532950794`).

### Independent manual placement

Keep the probes out of the runtime. A parent that assigns
fixed frames can still read intrinsic sizes or baselines. For example,
[menu rows](../../../frameworks/ui/Sources/NucleusUI/MenuPresentationController.swift)
read the widths of their title and shortcut labels. The table derives
cell frames from row and column alone. It now calls
`setIntrinsicSizeDependency(on:enabled:)` with `false` on each attachment.
This lets a leaf label invalidate measurement, paint and accessibility
without scheduling layout. The same paragraph and paint lookup paths
still serve all 1,920 labels.

The default remains dependent. UI tests exercise fresh sizes and baselines,
custom layout hooks, pending work, deferred attachment, reparenting,
arranged layout and switching back to measured placement. A public SDK
consumer also checks that re-enabling the dependency requests layout.

On Studio, `20261231T181030.225Z-9484437` passed the table, individual
mutation and scroll after idle tests. Against the ordinary repeat above,
instructions per table step fell from 24.30 to 23.60 million. Median
callback to submit across 250 steps was 3.52 ms with p99 of 4.99 ms
and zero full rebuilds. For the 31 edits of 360 labels, median UI work
was 1.04 ms and callback to submit was 4.78 ms versus 4.75 ms before.
All 31 fit 8.33 ms through submission. There is no demonstrated latency
gain. Air was offline, so its earlier bypass result remains diagnostic.

All 250 warmed updates matched fresh rendering at both scales on Vulkan
(`20261231T180637.356Z-293137763`) and Metal with API and GPU validation
(`20261231T180836.934Z-625639683`). Each scale reused 52,560 paintings
without creating text layouts or registering new paintings.

### From shaped text to a Metal submission

December 31, 2026. Use the Studio's M2 Ultra for rendering and display at
5120 × 2880, 120 Hz, automatic clocks and ordinary desktop load. No other
build ran during measurement. The [module experiments](../../collider/collider-build-qualification.md#rendering-module-experiments)
later ran the ordinary scenes on Air and Linux. The instrumented results
and extra Mixed panel below cover only the Studio.

**Method.** In temporary probes read thread instructions and monotonic
time at the boundaries of publication, render entry, composition setup,
paint resolution, draw construction, submission and reporting. Count
glyph quads after clipping and before joining batches. A solid can share
a glyph batch. Count calls at the two Metal draw sites, excluding compute
dispatches. Read the slot write offset after encoding, including extra
quad parts, clears, constants and padding. This measures record storage,
not external memory bandwidth. Use retirement timestamps for the GPU
composition interval. Columns are independent lower medians.

| Studio workload | Frames | Glyph instances | Glyph batches | All instances | Batches | Draw calls | Slot bytes | GPU µs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Table, 120 labels | 93 | 600 | 1 | 605 | 4 | 5 | 77,472 | 124 |
| Table, 240 labels | 126 | 1,200 | 1 | 1,207 | 4 | 7 | 154,528 | 124 |
| Table, 360 labels | 31 | 1,800 | 1 | 1,809 | 4 | 9 | 231,584 | 125 |
| Small text | 120 | 15 | 1 | 27 | 12 | 6 | 3,632 | 191 |
| Scroll move | 696 | 89 | 1 | 105 | 12 | 10 | 13,488 | 191 |
| Mixed move | 360 | 74 | 12 | 161 | 40 | 40 | 20,640 | 116 |

Run `20261231T195635.408Z-2966832968` used the ordinary table, Small and
Scroll. For Mixed, add a moving panel to Motion with twelve nonoverlapping
116 × 30 rounded backgrounds in three columns, each followed in paint
order by a label and a close button. Translate the group two points back
and forth. Count instances before Metal divides large quads. Some batches
use compute, others take several draws. The 360-label updates resolved
1,480 glyphs in shared runs but emitted 1,800 instances.

| Stage on the 360-label edits | Million thread instructions | Allocation events |
| --- | ---: | ---: |
| UI scheduling including display | 1.75 | 1 |
| Collect changed views | 2.05 | 381 |
| Stage, commit and accept | 2.60 | 1,232 |
| Render entry through planning, damage and target acquisition | 7.95 | 317 |
| Begin composition | 0.04 | 2 |
| Resolve paintings | 3.88 | 48 |
| Construct draws | 2.50 | 40 |
| Submit including Metal draw division | 6.95 | 9,107 |

Allocation events come from a separate run with a thread-local libmalloc
observer (`20261231T195306.634Z-482956785`). It adds substantial work.
Private allocators can bypass it. The intervals exclude application edits,
handoff and work after submission. Do not sum medians or compare the largest
edits with the process average across all 250 steps.

**Isolate submission.** In `20261231T195449.206Z-536653745` with the
observer, [draw division](../../../backends/metal/Sources/CompositionMetal/DrawDivision.swift)
alone took 9.45 million instructions, 9,050 allocations and 739 µs on the
largest edits. Reserving and copying records took 47 thousand instructions,
zero allocations and 10 µs. Constructing the same two-option set in the
copy check for each eligible quad was expensive. Moving that literal to
one static constant reduced division to 0.31 million instructions,
35 allocations and 28 µs (`20261231T195547.867Z-1142965907`). The upload
still took 10 µs. Keep the exact feature equality and all texel checks.

**Ordinary runs.** Remove all probes and the extra panel. Compare the
original check (`20261231T195746.743Z-872753329`) with the shared constant
(`20261231T195807.437Z-1320485258`). The latter also passed the 1,800
mutation and 720 scroll edits.

| Table metric | Original | Shared constant |
| --- | ---: | ---: |
| Million process instructions per step | 23.68 | 20.51 |
| Mean submission stage, µs | 407 | 89 |
| Renderer p99, ms | 1.50 | 1.06 |
| Callback to submit median / p99, ms | 3.58 / 5.22 | 3.60 / 5.04 |
| Callback to submit median for 360 labels, ms | 4.87 | 4.85 |

Both runs timed all 250 steps without rebuilding plans, repainting or
missing glyphs. Other intervals varied. Mean callback to enqueue rose
from 1.41 to 1.54 ms and damage from 398 to 480 µs. The local CPU
savings are clear. A stable end-to-end latency gain remains unproven.
The Metal composition suite passed (`20261231T200106.865Z-1641546129`).
All 250 steps matched fresh rendering at 1× and 2× with Metal API and GPU
validation enabled (`20261231T195915.918Z-3347595962`).

**Decision at the time.** Keep streaming records. Even for 360 labels, the
measured copy cost leaves little room for persistent GPU allocation to
help this workload. Separate scene adoption, planning and damage before
redesigning the instance format. Evaluate a compact glyph record against
the cost of constructing and resolving runs. Test overlap-aware batching
on Mixed, where interleaving splits text into twelve batches. The table
already has one glyph batch.

The comparison is architectural. At `17109f07`, GPUI retains
[subtree records](https://github.com/zed-industries/gpui/blob/17109f07a5a7f75b484de73404341b40497c957a/crates/gpui/src/window/frame_records.rs#L1003),
replays them into [ordered primitive arrays](https://github.com/zed-industries/gpui/blob/17109f07a5a7f75b484de73404341b40497c957a/crates/gpui/src/scene.rs#L324)
and [streams those arrays on Metal](https://github.com/zed-industries/gpui/blob/17109f07a5a7f75b484de73404341b40497c957a/crates/gpui_renderer_metal/src/metal_renderer.rs#L1451).
No matched GPUI application was timed.

### Drawings in traversal order

December 31, 2026. Repeat the [module comparison](../../collider/collider-build-qualification.md#rendering-module-experiments)
on the same displays with automatic clocks and ordinary desktop load.
No other build ran on the measuring host. Keep the modules separate.
Use the existing layer-to-position map to address paged drawings. Derive
each replacement directly from the patch's command range. Compare and
select paints by position until the retained order changes.

| Mac build | Table | Six scenes | Scroll | Scroll p99 ms | Run |
| --- | ---: | ---: | ---: | ---: | --- |
| Studio control repeat | 19.93 | 3.570 | 5.677 | 3.46 | `20261231T201355.208Z-2553918025` |
| Drawing pages | 19.81 | 3.536 | 5.523 | 3.38 | `20261231T203211.528Z-2054520188` |
| Also derive drawings in place | 19.79 | 3.482 | 5.469 | 3.44 | `20261231T203402.803Z-318652297` |
| Also index paint replacements | 19.75 | 3.520 | 5.499 | 3.57 | `20261231T203546.510Z-1861986605` |
| Air control | 19.51 | 3.388 | 5.333 | 2.16 | `20261231T201356.033Z-2616623674` |
| Air final | 19.33 | 3.343 | 5.115 | 2.19 | `20261231T203715.146Z-3317889829` |

The first three columns after the build give millions of process
instructions per step. Six scenes weights the geometric mean equally.
Scroll p99 measures callback to submission over 720 edits. The final
build saved 3.1% on Studio and 4.1% on Air in scroll instructions.
Scroll damage medians fell from 387 to 340 µs and 341 to 316 µs.
Neither p99 improved. Each variant ran once. The paint-only step
simplifies position tracking without a clear additional speedup.

On the RTX 4090, compare `20261231T202152.718Z-3909407260` with
`20261231T203707.976Z-2108294079`. Six-scene CPU time was 808 and
816 µs per submission. Scroll edit to submission p99 was 1.29 and
1.50 ms. Neither run reported compositor misses in those scenes.
Table callback to submission median / p99 rose from 3.08 / 4.58 to
3.16 / 7.42 ms. In the slowest ten frames the mean callback to enqueue
interval rose from 2.21 to 4.23 ms and planning from 128 to 206 µs.
A table-only repeat (`20261231T204102.484Z-4114118587`) gave 3.09 /
4.92 ms with 2.10 ms to enqueue and 130 µs planning in the slowest ten.
Keep both results. These runs establish no consistent latency gain.

All measured tables kept their plan across 250 updates. Compare the
table at 1× and 2× and the mutation fixture with fresh rendering.
Metal with API and GPU validation (`20261231T203712.235Z-2654652772`)
and Vulkan (`20261231T203932.770Z-1263148172`) passed. The
[retained tests](../../../frameworks/rendering/Tests/FrameExecutionTests/IncrementalPlanningTests.swift)
also swap paint and geometry edits between two positions after moving
a layer to the end. Check the old plan, content damage and fresh repair.

Keep one drawing per position within the existing admission budget.
The first drawing edit copies the outer array of page references.
Further edits detach only touched pages. Paint replacements alone leave
both levels shared. Revisit the outer array if sparse geometry updates
near the admission limit show significant copying. Keep the publication
and compiled scene indexed by ID. Their readers can span different
orders and revisions.

### Compact glyph instances

December 31, 2026. Use [the previous controls](#drawings-in-traversal-order)
on the same three physical displays under ordinary load, automatic clocks
and no concurrent build on the measuring host. Keep the atlas, placements,
repair selection and order. Change the record for a visible piece from a
128-byte general quad to a 16-byte glyph instance.

Repeat [the Metal record count](#from-shaped-text-to-a-metal-submission)
on Studio. Count instances after clipping, all batches, render draws
and the final slot write offset in a separate instrumented run
(`20261231T205055.542Z-3069511314`). Compare matching instance counts.
Each row still uses one glyph batch.

| Scene | Glyphs | Batches before / after | Draws before / after | Slot bytes before / after |
| --- | ---: | ---: | ---: | ---: |
| Table 120 | 600 | 4 / 5 | 5 / 6 | 77,472 / 10,272 |
| Table 240 | 1,200 | 4 / 5 | 7 / 8 | 154,528 / 20,128 |
| Table 360 | 1,800 | 4 / 5 | 9 / 10 | 231,584 / 29,984 |
| Small text | 15 | 12 / 13 | 6 / 7 | 3,632 / 1,952 |
| Scroll move | 89 | 12 / 12 | 10 / 10 | 13,488 / 3,520 |

A solid could previously join an adjacent glyph batch. Separate programs
now split them. Preserve overlap order. Check interleaved backgrounds and
labels before extending this split to other types. Slot bytes measure
record writes, independent of image traffic and buffer capacity.

Without probes, Studio (`20261231T204639.653Z-2887020895`) and Air
(`20261231T204525.124Z-310821071`) used 19.62 and 19.38 million process
instructions per table step, previously 19.75 and 19.33. Mean submission
fell from 92 to 73 µs and 172 to 154 µs. Table callback to submit p99
went from 5.04 to 4.96 ms and 8.42 to 8.57 ms respectively. Six-scene
instruction means were 3.524 and 3.341 million.

On Linux, repeat the physical lane with the preceding revision between
compact runs. Six scenes reports geometric mean process CPU per
submission. Table reports callback to submission. Scroll p99 starts at
the edit. Presentation evidence was estimated.

| Build | Six scenes µs | Table median / p99 ms | Scroll p99 ms | Run |
| --- | ---: | ---: | ---: | --- |
| Compact | 909 | 3.10 / 7.72 | 1.70 | `20261231T204602.086Z-2688874561` |
| Compact | 933 | 3.23 / 7.22 | 1.84 | `20261231T204832.732Z-2457726310` |
| Original | 822 | 3.17 / 4.67 | 0.95 | `20261231T205202.134Z-3843335456` |
| Compact | 806 | 2.98 / 5.00 | 1.23 | `20261231T205307.887Z-3962389363` |

The second compact run reported one compositor miss in Small. The
others reported none. The first two runs used more CPU even in Motion,
where the steady edits draw no glyphs. The final run did not reproduce
the CPU increase. Scroll p99 exceeded the intervening control in all
three runs. Keep the smaller records for the space saving. Check the
extra draws and the Linux tail when evaluating batching. These samples
do not establish an end-to-end speedup.

Every measured table kept its plan through all 250 updates. Metal with
API and GPU validation (`20261231T204413.136Z-607981299`) and Vulkan
(`20261231T204350.468Z-4174149346`) passed residency, isolated text,
fresh table pixels at 1× and 2× and mutation comparisons. The
[record tests](../../../frameworks/rendering/Tests/FrameExecutionTests/FrameDrawsTests.swift)
check clipped atlas coordinates, disjoint repairs and an overlapping
solid between two glyphs.

### Batching interleaved labels

Repeat the Mixed panel above with the compact records at `1be7f173c`
and with [bounded batching](../../graphics/rendering-architecture.md).
On the Studio, count the Metal draw calls and slot bytes separately
from timing. Each steady submission kept all 74 glyphs and 12,352 bytes.
Twelve glyph draws became one. Joining newly adjacent solids saved
another eleven draws, taking the total from 52 to 30
(`20261231T210954.988Z-2452917423`, `20261231T211217.890Z-3141432348`).
The earlier 40-draw measurement predates the separate glyph stream.

With the counters removed, measure 360 moves at 120 Hz. The Studio
ran batching first, then the control. Times in milliseconds.

| Studio | Million instructions per move | Callback to submit p50 / p99 | GPU p50 / p99 | Scroll callback to submit p99 | Run |
| --- | ---: | ---: | ---: | ---: | --- |
| Adjacent | 5.324 | 2.32 / 3.44 | 0.117 / 0.145 | 3.41 | `20261231T211410.803Z-1680854900` |
| Bounded | 5.277 | 2.43 / 3.36 | 0.119 / 0.151 | 3.45 | `20261231T211257.023Z-376346342` |

The RTX 4090 ran the control first, then batching at 120 Hz. CPU is
process time per Mixed submission. Measure from edit to submission
on Linux. Both runs showed all 360 moves, with no missed compositor
deadlines in any of the six mutation scenes.

| Linux | Mixed CPU ms | Mixed p50 / p99 ms | Scroll p99 ms | Table p50 / p99 ms | Run |
| --- | ---: | ---: | ---: | ---: | --- |
| Adjacent | 1.063 | 0.66 / 1.25 | 1.24 | 3.17 / 4.92 | `20261231T211330.611Z-1800958592` |
| Bounded | 1.029 | 0.63 / 1.44 | 1.21 | 3.10 / 5.64 | `20261231T211454.345Z-567141850` |

Keep the bounded merge for the reduction in draws. The paired runs
show no consistent latency gain. Linux Mixed and table tails rose,
and process CPU also fell in unrelated controls. The table already
batches its text. These results give little reason to search more
widely or maintain a spatial index.

Metal with API and GPU validation (`20261231T211524.002Z-3939696981`)
and Vulkan (`20261231T211712.035Z-3004038972`) passed glyph residency,
isolated text with interleaved translucent backgrounds, fresh table
pixels and mutation comparisons. The record test puts a solid over
one pixel column of the earliest merged label to verify that the
entire batch stays ahead of that solid.

### Time before render enqueue

Use the table from the two bounded [batching runs](#batching-interleaved-labels).
The [fixture](../../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
reports means over the same ten slowest callback-to-submit frames in
each launch in `slow10`. Times below are in ms. Both launches joined all
250 steps and recorded zero plan rebuilds, full view snapshots, new
registrations, label repaints and glyph misses.

| Host | Callback to submit | Callback to enqueue | UI publication | Scene publication | Other time before enqueue |
| --- | ---: | ---: | ---: | ---: | ---: |
| Studio | 4.650 | 2.256 | 1.148 | 0.863 | 0.246 |
| Linux | 5.199 | 2.621 | 0.930 | 0.676 | 1.014 |

Subtract UI and scene publication from callback to enqueue before
rounding. Scheduling and display are inside UI publication. The
[Apple](../../../platforms/apple/Sources/ApplePresentation/AppleApplicationServices.swift)
and [Linux](../../../platforms/linux/window-client/Sources/WindowClientRender/NucleusWindowClientRenderEngine.swift)
hosts both stamp enqueue after publishing the scene. The remainder can
include delivery, application edits, other host work and time off CPU.
The [fixture](../../../integration-tests/rendering/Sources/MutationScenes/LabelTable.swift)
scans every cell and formats changed strings before publication.
These samples neither isolate that work nor establish a platform
difference. Compare identical prepared edits before attributing a cost
to an architectural boundary.

### Cost of supplying table edits

December 31, 2026 UTC. Use the [large table](#large-table-updates)
and [frame samples](../../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
at `039c6b251`. Run `aTableChanges` twice per case on each physical display.
Use `mac-display.macos-arm64` on the M2 Ultra Studio (5120 × 2880 backing,
120 Hz) and M5 Air (built-in 2560 × 1664, 60 Hz), and
`session-seat.linux-x86_64` on the i9-13900KF with the RTX 4090 rendering
and driving HDMI-A-2 at 3840 × 2160, 120 Hz. Use automatic clocks and
ordinary desktop load without profilers or competing builds on the
measuring host.

Keep 97 warmup steps, the moving marker and the same 250 measured
steps. The update periods divide 16 and the last digit repeats every
ten steps. Both the changed set and its contents repeat every 80 steps.
Use separate launches with these temporary changes.

1. **Ordinary** scans all 1,920 cells and formats changed numbers in
   [the application](../../../integration-tests/rendering/Sources/MutationScenes/LabelTable.swift).
2. **Inputs** prepares the ordered cell indices and strings for steps
   98–177 at step 1. Keep normal warmup. From step 98, apply the matching
   list through the same label setters.
3. **Replay** retains the 80 arrays of layer paint replacements from
   steps 18–97 in the live publisher. From step 98, skip label setters.
   Add the matching array to the marker transaction immediately before
   [commit](../../../frameworks/ui/Sources/NucleusUI/ViewLayerPublisher.swift).
   Require an empty replacement list and an existing marker mutation.
   Keep lowering, validation, application, snapshot capture, repair and
   presentation. Count actual replayed replacements separately from
   label cache hits. The handles belong to this publication source.
   Discard the fixture after the run.

Replay knows the future cycle and leaves the UI labels at step 97.
It omits invalidation, recording, traversal and publisher accounting for
the labels together. It cannot implement arbitrary edits, preserve
application reads or update accessibility. Use the difference from
Inputs to estimate the opportunity above commit for this workload.

**Callback to submission.** Values are ms in launch order within each
pair. The three edit counts give medians over 93, 126 and 31
updates respectively. The p99 covers all 250. Studio and Linux ran
Ordinary, Inputs, Replay. Air ran Inputs, Replay, Ordinary.

| Host | Case | 120 | 240 | 360 | p99 | Runs |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| Studio | Ordinary | 2.14 / 2.17 | 3.61 / 3.66 | 4.71 / 4.76 | 4.86 / 5.02 | `20261231T213618.355Z-2418008085`, `20261231T213726.501Z-2797230249` |
| Studio | Inputs | 2.10 / 2.20 | 3.61 / 3.64 | 4.71 / 4.73 | 4.86 / 5.03 | `20261231T213819.136Z-1541828632`, `20261231T213843.738Z-2249638347` |
| Studio | Replay | 2.16 / 2.12 | 3.38 / 3.33 | 4.08 / 4.01 | 4.89 / 4.34 | `20261231T214145.199Z-733942093`, `20261231T214307.174Z-3270980711` |
| Air | Ordinary | 4.45 / 4.63 | 6.49 / 6.45 | 7.82 / 7.88 | 8.25 / 8.10 | `20261231T214643.106Z-4039662116`, `20261231T214813.406Z-3294015157` |
| Air | Inputs | 4.60 / 4.47 | 6.39 / 6.37 | 7.80 / 7.85 | 8.22 / 8.15 | `20261231T213945.439Z-3357836066`, `20261231T214016.470Z-621269809` |
| Air | Replay | 3.99 / 3.34 | 5.17 / 4.63 | 6.31 / 5.86 | 7.82 / 7.65 | `20261231T214146.752Z-295807781`, `20261231T214245.470Z-2187488802` |
| Linux | Ordinary | 2.13 / 2.01 | 3.19 / 3.08 | 4.05 / 3.92 | 4.43 / 4.50 | `20261231T213614.185Z-3375765689`, `20261231T213722.294Z-3273134312` |
| Linux | Inputs | 2.09 / 2.10 | 3.13 / 3.12 | 4.01 / 3.98 | 4.75 / 4.20 | `20261231T213814.579Z-4251858985`, `20261231T213839.976Z-2379235773` |
| Linux | Replay | 1.68 / 1.67 | 2.35 / 2.25 | 2.89 / 2.75 | 3.82 / 3.98 | `20261231T214140.366Z-2381620358`, `20261231T214302.363Z-3913644721` |

Every launch joined and retired all 250 steps. Callback to submission
fit one display period on each host. No table frame rebuilt the plan,
authored a full view snapshot, registered new content, repainted a
label or missed the atlas.
The Macs reported drawable times and Linux supplied estimates. Refresh
gaps remain unknown. Two launches per case diagnose opportunities but
cannot establish stable tail gains.

**Where the saving went.** Average all 250 samples per launch, then
weight both launches equally. Partition callback to submit in ms.
Other is time before enqueue outside UI and scene publication. After
enqueue includes the handoff. Only the Macs supplied instructions,
in millions per step for the whole process.

| Host | Case | Other | UI | Scene | After enqueue | Total | Instructions |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Studio | Inputs | 0.135 | 0.674 | 0.738 | 1.653 | 3.200 | 19.35 |
| Studio | Replay | 0.033 | 0.119 | 0.907 | 1.954 | 3.012 | 15.65 |
| Air | Inputs | 0.440 | 1.778 | 1.479 | 2.141 | 5.837 | 18.97 |
| Air | Replay | 0.080 | 0.240 | 1.635 | 2.467 | 4.423 | 15.30 |
| Linux | Inputs | 0.358 | 0.615 | 0.514 | 1.408 | 2.894 | — |
| Linux | Replay | 0.236 | 0.076 | 0.501 | 1.377 | 2.190 | — |

On Studio, Replay saved 0.66 ms before enqueue outside scene publication.
Scene publication and the time after enqueue grew by 0.47 ms together,
leaving only 0.19 ms overall. The corresponding intervals grew by 0.48 ms
on Air and fell by 0.04 ms on Linux. Both Macs used about 19% fewer
instructions. The measurements establish neither a change in downstream
instruction count nor a cause for the elapsed time increase.

**Preparation and lifetime.** Inputs builds 16,800 pairs. Replay keeps
16,800 replacements by sharing the existing transaction arrays and their
paint references. Time the additional array capture during normal warmup.
Release each trace on the main actor after the final sample settles.
Report the sum of array capacities times element strides, including the
outer array. This excludes allocator overhead and the shared paint
objects. Drop measures releasing the trace, independent of later resource
retirement.

| Host | Inputs build ms | Bytes | Drop µs | Replay capture µs | Bytes | Drop µs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Studio | 9.03 / 9.88 | 535,456 | 164 / 160 | 26 / 33 | 989,696 | 135 / 121 |
| Air | 11.02 / 6.94 | 535,456 | 126 / 165 | 57 / 63 | 989,696 | 272 / 270 |
| Linux | 2.06 / 2.06 | 461,448 | 77 / 86 | 29 / 30 | 941,448 | 131 / 144 |

**Verification.** The [pixel comparison](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
checks every step against a new scene with isolated text at 1×, 1.5×
and 2×. The ordinary build reused the [previous checks](#batching-interleaved-labels).
Inputs and Replay passed with Metal API and GPU validation on Studio
(`20261231T213858.684Z-603589557`, `20261231T214321.954Z-3595898324`)
and on Vulkan (`20261231T213854.974Z-2237216555`,
`20261231T214318.135Z-168345890`). Require 52,560 hits on Inputs
and 52,560 replayed replacements with zero publisher cache hits on Replay.
Both examined at most four extra repair candidates.

The first Ordinary run on each host also exercised all 1,800 list edits
and 720 scroll steps. All list edits had times. Two scroll frames on
each Mac retired untimed. Linux reported no compositor deadline misses
in these controls. Motion move, Large text and Rows wrap callback to
submit p99 were 1.99 / 2.87 / 3.85 ms on Studio, 1.04 / 1.63 / 2.51 ms
on Air and 0.87 / 1.39 / 1.70 ms on Linux. Keep the
[headroom targets](#native-frame-headroom) open.

**Decision.** Preparing the application inputs alone yielded no
consistent improvement. On 360 replacements, the difference between
Inputs and Replay exceeded the spread within either pair on each host.
Averaging the two launch medians gives 0.68 ms on Studio, 1.74 ms on
Air and 1.18 ms on Linux. Studio showed no clear gain at 120.
Attribute the UI work and the remaining scene capture and rendering
work separately before changing the representation. In particular,
compare instructions and scheduled time in the same downstream stages
when less UI work precedes them. Avoid inferring a clock policy or
promising an earlier visible frame from these timings.

### Where table frames spend time

**Start with snapshot ownership.** Changing 120 labels makes capture
revisit 1,916 paint bindings. Reusing pins for the run saved 0.35–1.00 ms
in snapshot work at a substantial memory cost. A separate issue affects
scenes with offscreen content. A single culled draw made the planner
rebuild on every edit on both Macs.

December 31, 2026 UTC, at `ca32a374f`. Repeat [Inputs and Replay](#cost-of-supplying-table-edits)
on the same displays under ordinary desktop load and automatic clocks.
Keep the same warmup, marker and edit sequence.
These are diagnostic builds. Use Inputs, Replay, Replay, Inputs on each
host. Join the edit number to the submitted frame, check the publication
revision again at compilation and follow the submission through retirement.
Each launch had 250 consecutive edits, revisions and submissions, one
attempt each, zero full plans, no new registrations and no discards or
missing times. The Macs supplied drawable times and Linux estimates.

| Host | Run IDs in order |
| --- | --- |
| Studio | `20261231T215817.156Z-393798045`, `20261231T220047.060Z-21356438`, `20261231T220117.831Z-979998292`, `20261231T220141.885Z-68473947` |
| Air | `20261231T215818.018Z-2732244925`, `20261231T220047.597Z-2929429477`, `20261231T220118.549Z-4286679603`, `20261231T220142.464Z-2504317164` |
| Linux | `20261231T215812.880Z-3085840235`, `20261231T220043.423Z-4155673052`, `20261231T220113.826Z-1969051098`, `20261231T220137.915Z-1141892446` |

**What changed downstream.** At each boundary sample monotonic time and
thread CPU time. On the Macs also sample per-thread instructions and
cycles by core type. Use the [core placement](#mac-core-placement)
diagnostic only for profiling. On Linux use the thread CPU clock. Hardware
counters were unavailable. Subtract on the same thread before averaging
all 500 steps per case. Each cell gives elapsed ms, millions of
instructions and cycles per ns of running time. The last value estimates
effective GHz over the interval. Linux shows elapsed ms alone.

| Host | Case | Edit through commit and UI bookkeeping | Snapshot including reclamation | Compilation through backend submit | Callback to submit ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Studio | Inputs | 0.791 / 4.43 / 1.73 | 0.738 / 4.34 / 1.72 | 1.392 / 8.17 / 1.75 | 3.200 |
| Studio | Replay | 0.139 / 0.74 / 1.44 | 0.884 / 4.37 / 1.42 | 1.673 / 8.18 / 1.44 | 2.980 |
| Air | Inputs | 2.243 / 4.45 / 1.15 | 1.471 / 4.38 / 1.38 | 1.724 / 7.70 / 1.97 | 5.858 |
| Air | Replay | 0.267 / 0.75 / 1.38 | 1.461 / 4.37 / 1.40 | 2.017 / 7.76 / 1.60 | 4.192 |
| Linux | Inputs | 0.738 | 0.523 | 1.153 | 2.888 |
| Linux | Replay | 0.092 | 0.476 | 1.116 | 2.134 |

Mean running time was within 0.003 ms of elapsed time in each measured
interval. Downstream instruction counts changed by less than 1% on both
Macs. Studio ran these intervals on E-cores in both cases. Air ran at
least 97% of their instructions on P-cores. Studio spent 0.43 ms longer
in snapshot and renderer combined at lower effective clocks. Air reproduced
the renderer slowdown but the snapshot difference disappeared. Linux
showed neither slowdown. The measurements explain why removing UI work
can return less wall time than its own duration. They do not establish
the system's clock policy. Recheck both work and latency for each change.

**Where the UI time goes.** Means in µs for Inputs. Each pair compares
the same 93 small and 31 largest edits per launch, 120 / 360 replacements.
The all-step means above also include the 126 edits of 240. Each row
is a separate interval. Minor gaps and host bookkeeping are omitted.

| Interval | Studio | Air | Linux |
| --- | ---: | ---: | ---: |
| Callback to edit | 18 / 19 | 54 / 58 | 218 / 224 |
| Setters and invalidation | 56 / 180 | 177 / 681 | 48 / 164 |
| Scheduling including display recording | 110 / 357 | 348 / 1,085 | 126 / 368 |
| Dirty traversal and staging updates | 108 / 378 | 264 / 841 | 89 / 272 |
| Bind paint and stage transaction | 63 / 193 | 213 / 509 | 71 / 200 |
| Lower transaction | 3 / 5 | 12 / 14 | 10 / 14 |
| Validate | 8 / 13 | 26 / 42 | 6 / 9 |
| Apply validated changes | 48 / 121 | 103 / 217 | 23 / 45 |
| Update publisher caches after acceptance | 26 / 87 | 78 / 244 | 24 / 98 |
| Admit snapshot and reclaim prior work | 280 / 241 | 694 / 462 | 237 / 218 |
| Capture layer buffers and pin dependencies | 325 / 483 | 702 / 708 | 198 / 305 |
| Capture roots, registrations and images | 43 / 121 | 73 / 123 | 25 / 61 |
| Enqueue to receipt | 21 / 21 | 31 / 19 | 17 / 17 |
| Receipt to render entry | 106 / 326 | 195 / 397 | 90 / 201 |
| Compile | 124 / 378 | 206 / 419 | 112 / 303 |
| Patch plan | 54 / 137 | 115 / 181 | 63 / 123 |
| Select repair | 236 / 539 | 312 / 623 | 202 / 500 |
| Resolve paint | 233 / 554 | 378 / 629 | 113 / 261 |
| Build draws | 122 / 334 | 153 / 292 | 129 / 332 |
| Encode and submit after draws | 69 / 72 | 154 / 147 | 69 / 75 |
| Finish submission in host | 38 / 47 | 57 / 66 | 82 / 93 |
| **Callback to submit** | **2,148 / 4,674** | **4,504 / 7,908** | **2,100 / 4,069** |

Display recording itself took 355, 1,079 and 366 µs on the largest edits.
Target acquisition averaged under 1 µs on each Mac and 6–8 µs on Linux
over all edits in both cases. This measures acquisition inside the
renderer. On the Macs the display link already supplied the drawable.
The two biggest UI intervals omitted in Replay were recording and
traversal. Together they cost about 3.8 million instructions on each Mac
at 360. Application and validation stayed in Replay. Keep validation.
Charge reclamation to the revision doing it. Its cost depends on what
earlier readers have released.

**Tails and presentation.** Select the ten longest callback-to-submit
frames per launch once, then average those same frames in every column.
Times in ms. The count is the number of 360-replacement edits out of 20.

| Host | Case | Count | Edit through UI bookkeeping | Snapshot | Receipt to entry | Compile through backend submit | Callback to submit | Callback to shown |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Studio | Inputs | 20 | 1.41 | 0.88 | 0.34 | 2.18 | 4.90 | 15.81 |
| Studio | Replay | 17 | 0.21 | 1.11 | 0.31 | 2.57 | 4.31 | 15.82 |
| Air | Inputs | 20 | 3.92 | 1.44 | 0.46 | 2.47 | 8.46 | 32.82 |
| Air | Replay | 15 | 0.41 | 2.09 | 0.60 | 3.75 | 7.06 | 32.83 |
| Linux | Inputs | 17 | 1.26 | 0.64 | 0.22 | 1.86 | 4.41 | 9.43 estimated |
| Linux | Replay | 13 | 0.14 | 0.62 | 0.21 | 1.91 | 3.32 | 9.52 estimated |

Over all steps, mean GPU composition took 0.127 ms on Studio and
0.68 ms on Air in both cases. Even the smallest submit margin was
2.14 ms on Studio and 6.81 ms on Air. Drawable times fell within 0.14 ms
of target. The Linux samples lack a GPU interval and a submit deadline.
Refresh gaps remain unknown. The application got more headroom without
a demonstrated earlier display. Keep host pacing unchanged.

**Work per revision.** On Inputs with N changed labels the publisher
staged N + 3 traversal updates, zero complete view snapshots, N cached
paint bindings and 2N reference changes. Validation visited four nodes.
Application reported N + 1 dictionary probes. Snapshot capture visited
N + 1 changed IDs for registrations, then compilation updated N + 1
records without fresh paint lookups. The planner lowered the marker
and rebound N labels. On Studio, 120 / 360 replacements produced
121 / 297 distinct registrations in the snapshot delta and 600 / 1,480
glyphs. Shared handles explain why these counts differ.

The scattered changes detached 120 or 121 binding leaves on **every**
step, including those with only 120 edits. The newly captured arrays
contained 1,916 or 1,922 slots, 30,656 or 30,752 bytes of populated
16-byte records. Mean allocated capacity was about 34.5 KB on the Macs
and 30.9 KB on Linux. At 360 edits the lowered replacement array itself
had capacity for 10,200 bytes on Studio and 8,640 on Linux. These are
payload and capacity counts, excluding allocator overhead. A 3-second
Studio sample at 1 ms (`20261231T220026.040Z-2691714561`) found 54
samples in Swift retain or release, 18 in page lookup, 10 in hashing
and seven in exclusivity checks at the top of the stack. Sampling
included startup. Use these counts as leads only.

**Removal experiments.** Run each variant separately with prepared
inputs. Compare against a control with the same counters. These are
single-launch estimates of local opportunity. Keep the comparisons
separate from the uninstrumented baseline.

1. **Snapshot dependencies.** [Capture](../../../frameworks/rendering/Sources/RenderModel/SnapshotStorage.swift)
   normally walks every paint on each newly detached leaf and later
   retires its links. Pin each distinct changed handle for the run
   instead. Still capture the same buffers, enumerate their contents
   and supply registrations and images to the real compiler. Mean
   references taken during layer capture fell from 2,249 to 148.
   Reclamation and capture together account for most of the difference.
   The temporary scheme defers release and cannot bound arbitrary edits.
2. **Prepared glyphs.** Keep an 80-frame ring of clipped glyph spans.
   Copy a span only for the same ordinal, layer, live handle, clip and
   atlas page. Fall back on mismatch. Retain resolution, actual repair,
   the marker, batching, acquisition and submission. In a separate launch
   regenerate ordinary draws from the same graph and compare glyph origins
   and texels, quads, styles, decoded images, batches and runs on every
   frame that reused a span. Drawn counts, glyph counts and repair pixels
   matched the control step by step. The timed launch reused 48,963 of
   52,560 spans on Studio, 46,819 of 52,784 on Air and 50,043 of 52,560
   on Linux. The first 80 nonempty draws alone produced 1.64–2.22 MB of
   glyph payload across hosts, before indexing. This estimates only
   the draw construction saved under this reuse policy.

| Host | Snapshot ms control → held | Peak charged MB control → held | Draw ms control → prepared | Callback to submit ms control / held / prepared |
| --- | ---: | ---: | ---: | ---: |
| Studio | 0.751 → 0.302 | 2.56 → 6.63 | 0.215 → 0.184 | 3.23 / 3.07 / 3.19 |
| Air | 1.537 → 0.541 | 2.56 → 8.14 | 0.211 → 0.174 | 6.02 / 4.70 / 5.84 |
| Linux | 0.533 → 0.182 | 2.44 → 3.25 | 0.218 → 0.156 | 2.99 / 2.71 / 3.11 |

Peak is the snapshot ledger maximum sampled after publication. It
excludes the experimental set and ring. In the same runs a final
unrelated offscreen subtree violated the zero-rebuild check on each host.
The four preceding cases completed with zero rebuilds. The failing fifth
case is examined below. Runs were Studio `20261231T220735.063Z-3453636583`,
Air `20261231T220735.701Z-505081312` and Linux
`20261231T220731.411Z-1876402989`.

**Smaller UI payload.** In [traversal](../../../frameworks/ui/Sources/NucleusUI/ViewLayerTraversal.swift)
omit the recording from the pending paint case and read it from the
view at binding. At 360 replacements staged values fell from 73,120
bytes on the Macs and 76,024 on Linux to 58,600 on all three. Traversal
plus binding fell from about 3.11 to 2.62 million instructions on each
Mac. Mean callback to submit on those edits moved from 4.69 to 4.62 ms
on Studio and 7.77 to 7.64 on Air. Linux moved from 4.11 to 4.73 ms
and repeated at 4.19 ms with extra admission probes. There is no reliable
latency win. Preserve the association between the captured revision and
its recording under reentrant writes before considering this simplification.
Runs were Studio `20261231T220946.862Z-2518228980`, Air
`20261231T220948.009Z-3791380844` and Linux
`20261231T220941.672Z-7423756`. Controls are the first launches of
the unrelated-size comparison below.

With both smaller updates and prepared glyphs, [every measured step](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
matched an independent fresh scene byte for byte at 1×, 1.5× and 2×
on Metal with API and GPU validation (`20261231T221115.220Z-985058730`)
and Vulkan (`20261231T221110.495Z-2241716137`). Each scale reused the
plan throughout, hit 52,560 publisher bindings and examined at most four
extra repair candidates. No glyph missed the atlas.

**Unrelated scene size.** Add a stationary subtree with 1,920 unpainted
views. Compare every step against Inputs at the original size. Repair
area, drawn count and glyphs were identical, with zero rebuilds.
Mean callback to submit moved from 3.23 to 3.20 ms on Studio, 5.95 to
5.84 on Air and 2.94 to 2.83 on Linux. The repeated work on binding
leaves follows the distribution of edits. It did not double with the
scene. Runs were Studio `20261231T220904.106Z-2110165030`, Air
`20261231T220906.272Z-3845715561` and Linux
`20261231T220859.771Z-1438484783`.

**A single culled draw.** Adding 960 painted views outside the output
caused 250 rebuilds on each host. [Culling](../../../frameworks/rendering/Sources/RenderModel/Planning/FramePlan.swift)
removed their draws. [Plan retention](../../../frameworks/rendering/Sources/RenderModel/Planning/RetainedPlan.swift)
at the time required the surviving operation count to equal the number
lowered. See the [subsequent correction](#retaining-plans-across-output-edges).
Isolate this on each Mac with the smaller UI payload. Place one static
1 × 1 colored view at x = 1, then x = 50,000 in a separate launch.
The same 250 edits went from zero to 250 rebuilds. Repair area, drawn
count and glyph count matched step by step. Median plan time rose from
0.086 to 3.048 ms on Studio and 0.128 to 3.126 ms on Air. At the median,
1,922 candidates replaced 243 and 244 respectively. Mean callback to
submission rose from 3.14 to 5.48 ms on Studio and barely moved on Air
(5.69 to 5.71 ms), despite a rise from 7.76 to 50.71 million renderer
instructions on Air. This is a separate visibility limitation outside
the original fully visible table.

**Where receipt time goes.** The [admission path](../../../frameworks/rendering/Sources/FrameExecution/FrameAdmission.swift)
accumulates damage and tests every changed ID for removal. With 360
changes and the marker, updating output state through ledger publication
took 57 / 64 / 36 µs on Studio / Air / Linux. Reading 361 complete
layers to find zero removals took another 265 / 327 / 151 µs. The thread
was running for essentially all of both intervals. Repeat with the same
smaller UI records and test membership in the existing layer index
instead. Each launch found zero removals on all 250 steps. Time for the
scan dropped to 9 / 16 / 36 µs. At 120 edits the scan fell from
79 / 141 / 53 to 3 / 10 / 13 µs. Check actual removals separately
before adopting it.

| Host | Mean callback to submit over all steps, ms | Full lookup run | Membership run |
| --- | ---: | --- | --- |
| Studio | 3.15 → 3.19 | `20261231T221441.080Z-2595153936` | `20261231T221537.289Z-4104520219` |
| Air | 5.79 → 5.87 | `20261231T221419.429Z-3660587766` | `20261231T221539.986Z-674570623` |
| Linux | 3.04 → 3.03 | `20261231T221406.281Z-2539112450` | `20261231T221533.214Z-380199207` |

The two Mac full lookup runs also contain the inside and outside
launches after the control. All probes and bypasses have been removed.

**Decision.** For the ordinary table, prioritize the following work.

1. Test bounded ownership for changed paints through snapshot capture
   and retirement. The long hold saved 0.35–1.00 ms locally per update.
   Target repeated linking and unlinking of unchanged neighbors. Reuse
   the existing index for removal tests before adding any new list of
   deleted IDs. Compare a compact accepted change set against that
   simpler baseline.
2. Keep UI recording and traversal in scope as a separate opportunity.
   They cost 0.64–1.93 ms together at 360 edits. Replay bypasses both,
   but slimming traversal saved only about half a million instructions
   on each Mac. Preserve recording identity through acceptance.
3. For repair, first isolate the lost plan when a static draw leaves
   the output. Then revisit selection and paint resolution, which cost
   0.76–1.25 ms together on large edits even with a retained plan.
   Skip the glyph ring. Saving 0.03–0.06 ms in draw construction cannot
   justify the storage or the assumptions about future edits.

These intervals have different controls and cannot be added as expected
frame savings. No experiment establishes a latency improvement in
ordinary applications.

### Publishing accepted changes

December 31, 2026 UTC. Repeat the ordinary 250-step physical table under
the [same conditions](#cost-of-supplying-table-edits). Compare one launch
per host while developing the [bounded snapshot changes](../../graphics/render-benchmarking.md#held-revision-publication).
Use direct membership for removals, reuse matching live paint pins and
batch retirement. Compare the registration dictionary to one frozen
record per changed ID. The final ledger also charges the leaf index.

| Host | Records | Snapshot µs | Enqueue to core µs | Compile µs | Callback to submit ms | M instructions | Run |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| Studio | Dictionary | 643 | 74 | 231 | 3.11 | 18.12 | `20261231T222715.154Z-2153851859` |
| Studio | Sequence | 629 | 75 | 202 | 3.07 | 17.85 | `20261231T222451.781Z-2732398988` |
| Air | Dictionary | 1,351 | 107 | 287 | 5.59 | 17.71 | `20261231T222715.478Z-780907474` |
| Air | Sequence | 1,368 | 108 | 231 | 5.81 | 17.50 | `20261231T222451.969Z-3233715701` |
| Linux | Sequence | 462 | 85 | 112 | 2.69 | — | `20261231T222447.426Z-524744290` |

Means over all steps. Both Macs ran the sequence first. Every launch
had zero plan rebuilds and zero compiler registry reads. The sequence
removed work on both Macs while the Air took longer overall. Keep it
for the lower compilation work and the measured capture and release
cost including construction. Recheck total latency in qualification.
Leave UI staging unchanged because reading a live recording after
traversal can pair it with the wrong captured revision.

### Retaining plans across output edges

December 31, 2026 UTC. Repeat the [offscreen control](#where-table-frames-spend-time)
with the ordinary UI payload and [published sequence](#publishing-accepted-changes).
Place a single stationary opaque 1 × 1 view at x = 50,000. Use the
[same physical table](#cost-of-supplying-table-edits) on all three hosts.

**Visibility.** Hold the single draw change below fixed. Restore only
the previous admission rule, then run the new rule. The previous rule
failed the zero-rebuild assertion on every host, with 250 rebuilds in
250 steps. The new rule passed with zero. Each launch showed 250 frames.
The median number of repair candidates fell from 1,922 to 242 on Studio
and Linux and 243 on Air.

| Host | Median plan ms | Mean callback to submit ms | p99 callback to submit ms | Previous rule | New rule |
| --- | ---: | ---: | ---: | --- | --- |
| Studio | 3.030 → 0.296 | 5.33 → 3.17 | 6.16 → 5.16 | `20261231T224321.341Z-3012906628` | `20261231T224358.406Z-3474376481` |
| Air | 3.192 → 0.405 | 5.67 → 5.75 | 6.91 → 8.03 | `20261231T224237.468Z-199922415` | `20261231T224359.367Z-4288881523` |
| Linux | 4.462 → 0.272 | 8.70 → 2.80 | 10.82 → 4.27 | `20261231T224232.993Z-2924010081` | `20261231T224354.738Z-67534489` |

On Linux, all 31 large updates exceeded 8.33 ms with the old rule
and none did with the new rule. On Air, instructions fell from 61.04
to 18.19 million per update while mean time from callback to enqueue
rose from 0.96 to 3.64 ms. Its p99 increased. Keep that distinction
in the paired baseline review. These are single launches of a scene
that specifically lost retention.

**Sharing selection.** With the corrected visibility rule, run the
existing graph, reuse the repair's ordered painting requests for two
launches, then repeat the existing graph. Each cell gives two launch means in
microseconds across all 250 steps. Resolution includes graph construction.
Each run had zero full rebuilds and zero glyph misses.

| Host | Graph | Damage and repair | Resolution | Draw construction | Callback to submit | Runs |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| Studio | Existing | 420 / 414 | 404 / 382 | 214 / 214 | 3,163 / 3,108 | `20261231T223326.922Z-1286042670`, `20261231T223807.855Z-1673710330` |
| Studio | Reuse | 419 / 425 | 344 / 344 | 209 / 212 | 3,139 / 3,149 | `20261231T223649.139Z-1902233072`, `20261231T223745.334Z-1727488152` |
| Air | Existing | 406 / 412 | 460 / 494 | 197 / 216 | 5,854 / 5,740 | `20261231T223327.979Z-3598255665`, `20261231T223809.043Z-783323848` |
| Air | Reuse | 417 / 407 | 465 / 451 | 214 / 226 | 5,637 / 5,662 | `20261231T223649.688Z-3142345666`, `20261231T223745.660Z-110106795` |
| Linux | Existing | 327 / 329 | 195 / 199 | 221 / 228 | 2,964 / 2,982 | `20261231T223531.652Z-4064287965`, `20261231T223804.196Z-69006444` |
| Linux | Reuse | 321 / 338 | 187 / 211 | 210 / 242 | 2,805 / 3,050 | `20261231T223645.367Z-3759597980`, `20261231T223741.340Z-2681975539` |

Keep the [single draw rule](../../graphics/rendering-architecture.md#per-output-frame-plans).
It avoids a second traversal and a temporary set without adding stored
state. Studio resolution fell by 38–60 µs. The Air and Linux ranges
overlap. No consistent end-to-end win across machines. A new image
may still require unchanged paints, and a filter splits the dependency
order. Keep the selection tied to the actual repair on each output.

**Correctness.** With the extra solid, every step matched an independent
fresh scene byte for byte at 1×, 1.5× and 2× on Metal with API and GPU
validation (`20261231T223856.763Z-2034605045`) and Vulkan
(`20261231T223919.832Z-1699543561`). Each scale reused the plan, hit
52,560 bindings, tested at most four extra candidates and created no
layouts or registrations. The temporary solid was removed.

Model, planning and execution suites passed on Linux
(`20261231T223852.156Z-233056734`) and Studio
(`20261231T224158.302Z-2523519736`). They cover motion across both
edges under a moving parent, replacement while hidden, a wider target,
glass, opaque occlusion, independent claims, repeated paints across
passes and full repair of a new image. The [structural controls](../../graphics/render-benchmarking.md#held-revision-publication)
passed through 100,000 layers in the partial scene and 1,920 labels
with held readers (`20261231T224051.566Z-2300135018`).

**Ordinary control.** After removing the solid, the table, mutation to
presentation and scrolling after idle passed on Studio
(`20261231T224442.592Z-2110649236`), Air
(`20261231T224442.731Z-873238301`) and Linux
(`20261231T224438.337Z-1690766153`). All three showed 250 table
frames with zero rebuilds. Median planning took 0.094 / 0.136 / 0.088 ms
respectively. The offscreen case still cost more to plan. The following
comparison isolates the work of selecting paints for that output.

### Counting visible and omitted paints

December 31, 2026 UTC. Repeat the [single offscreen view](#retaining-plans-across-output-edges)
with the ordinary table, display rates, load and clock policy. Start at
`1228513be`. Run each of the following once per host in the order shown.

1. **Commands.** Find the previous and next painting by walking the
   command pages of each changed placement. Count visible uses.
2. **Bindings.** Use the retained content area to establish whether
   each placement drew. Read both handles from the revision bindings.
   Keep the visible counts.
3. **Adaptive.** Also move the compiler's use counts from a separate
   dictionary onto the registration pages. On partial outputs count
   omitted placements when cheaper and [provably complete](../../graphics/rendering-architecture.md#per-output-frame-plans).

Compile and plan are means in µs across all 250 updates. Planning
includes assembling the frame's content. Callback to submit is in ms.
Instructions are millions per update from the Mac process counters.
Every launch showed all 250 frames with zero rebuilds and glyph misses.

| Host | Selection | Compile | Plan | Instructions | Mean to submit | p99 to submit | Run |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| Studio | Commands | 200 | 270 | 18.61 | 3.15 | 4.99 | `20261231T231244.972Z-2820326417` |
| Studio | Bindings | 207 | 203 | 18.29 | 3.15 | 5.01 | `20261231T231323.666Z-2381574219` |
| Studio | Adaptive | 111 | 102 | 17.40 | 3.11 | 4.79 | `20261231T232554.232Z-1679044386` |
| Air | Commands | 231 | 457 | 18.31 | 5.96 | 8.46 | `20261231T231246.864Z-1242990190` |
| Air | Bindings | 237 | 346 | 17.95 | 5.81 | 8.30 | `20261231T231324.273Z-2993923674` |
| Air | Adaptive | 157 | 162 | 16.95 | 5.44 | 7.60 | `20261231T232555.866Z-1059605205` |
| Linux | Commands | 110 | 249 | — | 2.79 | 5.51 | `20261231T231240.669Z-3448092262` |
| Linux | Bindings | 110 | 177 | — | 2.74 | 4.27 | `20261231T231319.591Z-1773684980` |
| Linux | Adaptive | 74 | 121 | — | 2.68 | 5.11 | `20261231T232609.405Z-3684232040` |

Keep both changes for the reduction in planning and compilation work.
Only the first comparison isolates binding lookup. The adaptive result
includes the storage change. Each distinct registration now carries one
integer per page copy, replacing the separate dictionary. Recheck memory
with held frames if many readers keep different revisions. A single
launch per case cannot establish a latency improvement.

A prototype limited exceptions to 16 layers. That places a new cutoff
in the scrolling path. A second prototype required every layer to have
an indexed placement. Studio had 1,925 placements for 1,926 layers but
could account for all 1,923 paints, including one omitted use
(`20261231T232231.844Z-2285536973`). Use painted layer counts instead.
Test transitions between 0 and 64 hidden layers, shared images, an
unvisited root and an old reader in [incremental planning](../../../frameworks/rendering/Tests/FrameExecutionTests/IncrementalPlanningTests.swift).
Model, planning and execution suites passed on Linux
(`20261231T232550.221Z-3271148575`) and Air
(`20261231T232648.956Z-3415105021`).

With 64 stationary views offscreen, mean planning time was 102 µs on
Studio and 164 µs on Air, within 2 µs of the single omission on each.
Both showed all 250 frames without a rebuild. Runs were Studio
`20261231T232931.554Z-2123255810` and Air
`20261231T232934.948Z-3054793327`.

With one omission, all 1,500 comparisons against independent fresh
rendering matched byte for byte at 1×, 1.5× and 2× on Metal with API
and GPU validation (`20261231T232638.168Z-3363040943`) and Vulkan
(`20261231T232634.299Z-2495896722`). Each scale examined at most
four extra candidates and reused 52,560 bindings. The
[small viewport control](../../graphics/render-benchmarking.md#partial-scene-selection)
also passed with 100,000 layers.

**Ordinary control.** Remove all temporary views. Compare means with
the [earlier ordinary launches](#retaining-plans-across-output-edges).
The one-omission penalty in the new build was 2 / 9 / 27 µs of planning
on Studio / Air / Linux. With the entire table visible, compile time
fell on each machine but mean callback to submission rose slightly.
These launches were separated in time. Treat the result as an
efficiency improvement with ordinary latency unresolved.

| Host | Compile µs | Plan µs | Mean to submit ms | Final run |
| --- | ---: | ---: | ---: | --- |
| Studio | 204 → 112 | 94 → 100 | 3.04 → 3.11 | `20261231T233054.599Z-655736088` |
| Air | 227 → 157 | 138 → 153 | 5.56 → 5.62 | `20261231T233055.146Z-114073724` |
| Linux | 109 → 78 | 88 → 94 | 2.71 → 2.73 | `20261231T233103.174Z-1726628242` |

### Resizing the label table

December 31, 2026 UTC. The [fullscreen handoff](../../graphics/application-render-qualification.md#fullscreen-with-a-large-layout)
lets one size finish drawing while the UI lays out the next. The
1,920-label table still moves **and resizes** every cell on expansion.
Its [ordinary 250 edits](#large-table-updates) start after expansion.
Keep these costs separate.

Run `ApplicationSceneTests/aTableChanges` in `mac-display.macos-arm64`
with the release build and ordinary desktop load. Temporary probes on
the host with the new handoff (`040273f1b`) timed the main actor from
entry to `runFrame` through scene publication and enqueue. Exclude
launch and endpoint widths. Count UI turns, including turns that
never result in a submission. These are wall times, one launch per case.

**Ordinary expansion.** Median ms per intermediate width. Subtract
overlapping spans on each turn before computing medians. Layout includes
property updates. Text covers constructing `TextLayout` and its label
paragraph on cache misses. Other display work includes building the
drawing. Layer publication runs from the end of display through updating
the accepted caches. Its commit column includes applying accepted mutations.
The remaining time includes scene capture and enqueue.

| Mac | Turns | Layout | Text | Other display | Layer publication | Of which commit | Remaining | Whole UI turn |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| M2 Ultra, 120 Hz | 14 | 0.33 | 11.76 | 4.15 | 11.55 | 5.19 | 2.09 | 29.35 |
| M5 Air, 60 Hz | 22 | 0.13 | 7.06 | 2.49 | 7.13 | 3.42 | 1.19 | 18.02 |

**Two controls.** Compare the later part of the expansion within each
host, from 2,000 points on Studio and 1,677 on Air. Exclude the final
widths of 2,560 and 1,710 points respectively. Each variant starts
from the ordinary table.

- **Text reuse.** Keep every assigned frame. For a wider single-line,
  leading, clipping label, try its current bounded drawing when the
  backend generation still matches and the prior layout reported no
  excess lines. This tests the cost of replacing a paragraph. That check
  alone cannot prove that text fits or that the drawing stays equivalent.
- **Fixed width.** Cap each label's width at 40 points while moving it
  with its column and row. This changes layout and hit regions. Use it
  only to estimate the cost of moving the cells after width stops changing.

| Mac | Case | Turns | Median UI ms | Run |
| --- | --- | ---: | ---: | --- |
| Studio | Ordinary | 9 | 29.40 | `20261231T234635.892Z-4229508735` |
| Studio | Text reuse | 15 | 14.01 | `20261231T234833.883Z-1927664986` |
| Studio | Fixed width | 22 | 5.23 | `20261231T234758.446Z-1644859470` |
| Air | Ordinary | 5 | 17.86 | `20261231T234636.272Z-568946818` |
| Air | Text reuse | 6 | 8.70 | `20261231T234834.422Z-3993523406` |
| Air | Fixed width | 6 | 3.37 | `20261231T234758.502Z-60631449` |

In those ranges text reuse took new label layouts from 900 to zero
per turn. Both versions still authored 1,923 snapshots, created 902
paint registrations and staged 5,415,168 bytes at the median. Fixed
width reduced those counts to 3 snapshots, 2 registrations and
1,605,056 bytes. Staged bytes count value strides in the publisher.
They exclude spare capacity, heap overhead and downstream copies.

These probes and controls were removed. The hosts sampled different
widths as they progressed. Neither control established pixel equivalence,
tail latency or display cadence. Compare identical requested sizes in
both directions and measure rendering separately before attributing a
visible improvement.

#### Resize replay

[TablePixels](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
starts at step zero of the ordinary table. Run the filter
`resize(Table|Publication)` in `apple-gpu.GPUViewportTests.macos-arm64`
or `gpu-drm.linux-x86_64`. The pixel test compares a retained table
to a new table with independent UI context, registries and output
history at every step. Compare within each backend at 1×, 1.5× and
2×, on a fixed 2560 × 1440 logical target and one following the
requested size. The height-only change publishes. The exact repeat
keeps revision 24 and compares the last image without submitting.
The first 24-step control passed before changing text. Add two
previously unseen contraction widths for the 26-step timing pair
and final pixel checks. Each changed step captures synchronously.

The separate publication test prints step, logical width, accepted
revision, paragraph creations and elapsed ns. Time frame assignment
through publication only. No GPU work, readback or profiling inside
the interval. These are diagnostic GPU test lanes with their normal
validation settings. Compare the two columns within a machine, never
with live host frame times. Arithmetic means in ms, one replay per
version, before → after.

| Steps | Studio | Air | Linux |
| --- | ---: | ---: | ---: |
| 0 cold | 40.74 → 41.19 | 23.51 → 24.52 | 37.51 → 37.55 |
| 1–2 narrow expansion | 36.18 → 36.70 | 21.46 → 21.53 | 34.57 → 35.08 |
| 3–5 crossing up | 35.81 → 35.27 | 20.53 → 19.97 | 32.93 → 30.29 |
| 7–8 fitting expansion | 37.19 → 21.00 | 20.53 → 11.00 | 32.14 → 18.37 |
| 9–10 fitting contraction | 35.80 → 20.98 | 20.52 → 11.01 | 32.08 → 18.89 |
| 13–15 crossing down | 35.73 → 21.61 | 20.69 → 11.47 | 32.97 → 19.34 |
| 16–18 narrow contraction | 35.80 → 31.32 | 20.78 → 17.90 | 32.85 → 27.87 |

The crossing probes bracket the measured width of “100.0” plus
padding across 32 columns (1,472 points). Skia certifies a complete
leading, clipping line of printable ASCII without spaces when its
origin is zero and the offered width covers the rounded-up intrinsic
advance plus one device unit. Keep the original drawing including
overhang. Public measurement still uses the proposed width.

Step 6 warms the fitting range at 1,900. Steps 7–10 each dropped
from 900 new paragraphs to zero. Returning through the crossing also
benefits from exact-width entries surviving in the bounded history.
After eviction the return to 1,900 at step 20 costs 900 again.
All 26 steps together fell from 17,880 creations to 8,575 on each
Mac and 8,088 on Linux. Both narrow expansion steps still cost 900
each. Creation counts alone cannot distinguish shaping from line
breaking or picture construction. No new cache or wider history.

| Host | Publication before | Publication and pixels after |
| --- | --- | --- |
| Studio | `20261231T235758.140Z-270714374` | `20261231T235845.007Z-3283179926` |
| Air | `20261231T235759.184Z-1507057659` | `20261231T235901.399Z-1565433817` |
| Linux | `20261231T235753.563Z-25816347` | `20261231T235839.110Z-2890448142` |

**Phase 2, anchored drawings.** Same trace and timing boundary.
Compare with the Phase 1 after column above. The changes to publication
time are concentrated between fitting widths. The counts of new
paragraphs across the trace stayed the same.

| Steps, mean ms | Studio | Air | Linux |
| --- | ---: | ---: | ---: |
| 0 cold | 38.36 | 23.36 | 35.63 |
| 1–2 narrow expansion | 36.84 | 21.93 | 36.09 |
| 3–5 crossing up | 33.14 | 19.82 | 29.48 |
| 7–8 fitting expansion | 12.16 | 6.69 | 9.97 |
| 9–10 fitting contraction | 12.01 | 6.62 | 10.54 |
| 13–15 crossing down | 19.54 | 10.89 | 16.39 |
| 16–18 narrow contraction | 30.66 | 18.13 | 29.09 |

Between fitting sizes all 1,920 labels stayed display-clean and
publication created zero registrations and staged zero paint bytes.
The resize table has no background or marker. The separate 250-edit
control retains both. Two labels starting with one drawing kept a
single registration across 64 different placements with no further
paint bytes. Shrinking below fit split the registration and publisher
invalidation returned the count to zero. The existing bounded layout
and paint histories remain in force. This counts registration payload,
not total heap or GPU memory.

Compare a short and a tall cell at fractional origins against fresh
masked labels. Cover ancestor clipping, a foreground edit, growth and
shrinkage. The separate glyph control caught Metal differences at
3.5× and 4× on bringing a large cell's small ink onto a processor
page. Keeping the recording rasterizer for those cells restored
byte equality. Runs on Studio `20270101T001200.198Z-4242426057`,
Air `20270101T001201.971Z-1373291190` and Linux
`20270101T001154.739Z-790365579`.

#### Publishing label placements

The [resize replay](#resize-replay) now ends with a separate held-reader
control at 2160 × 1200. Keep the initial snapshot and the latest one.
Move all 1,920 cells one point and back, then repeat while also
changing width by one point. Run four cycles. Each publication must
advance from the previous revision, change exactly 1,920 identities
and leave the first reader intact. The compact path requires no new
view snapshots, paint replacements or registrations.

Median ms over eight turns of each kind, before → after. Acceptance
includes frame assignment, UI traversal, commit, lowering, validation,
application and cache updates. Total also includes publishing the new
render snapshot, replacing the previous reader and draining returned
storage. These CPU timings exclude frame planning and GPU work.

| Host | Move acceptance | Move total | Resize acceptance | Resize total |
| --- | ---: | ---: | ---: | ---: |
| Studio | 7.84 → 3.67 | 8.23 → 4.06 | 12.63 → 4.13 | 13.05 → 4.53 |
| Air | 4.13 → 1.97 | 4.36 → 2.22 | 6.63 → 2.16 | 6.90 → 2.40 |
| Linux | 5.97 → 3.37 | 6.48 → 3.99 | 10.10 → 3.98 | 10.63 → 4.57 |

Staged value strides fell from 1,628,320 bytes for moves and 4,116,640
for resizes to 399,520 for either (about 848 and 2,144 to 208 bytes
per cell). Count the traversal, snapshots, staged cache entries and
authored journals once. This excludes capacity and lowered storage.
[Reader storage](../../graphics/render-benchmarking.md#held-revision-publication)
was unchanged. The Macs started at 2,432,864 bytes, peaked at 6,682,896
and held 4,557,880 after resize reclamation. Linux recorded 2,304,208,
6,312,592 and 4,308,400 respectively. Median explicit resize reclamation
took 0.12, 0.07 and 0.12 ms on Studio, Air and Linux after the change.

On the ordinary 26-step trace, mean acceptance during fitting expansion
and contraction was 4.22 and 4.11 ms on Studio, 2.17 and 2.11 on Air,
4.22 and 3.63 on Linux. Narrow expansion still took 36.42, 21.74 and
36.52 ms respectively. Keep these separate from live fullscreen timing.

| Host | Before | After |
| --- | --- | --- |
| Studio | `20270101T001935.887Z-366039647` | `20270101T002226.857Z-4143034075` |
| Air | `20270101T001937.427Z-1666538909` | `20270101T002228.104Z-3898371606` |
| Linux | `20270101T002125.216Z-146274250` | `20270101T002221.385Z-530470886` |

#### Rendering the resized table

On December 31, 2026, we profiled the 1,920-label table in the physical Mac
display fixture (Metal, 2×, automatic clocks, seed 1394). Count submitted
intermediate widths during fullscreen entry from 800 × 600. Then alternate
the table width between 96% and 100% for 32 steps on the final target,
holding cell values fixed. Temporary timers bracketed `renderReady` through
submission, excluding UI publication, attachment, drawable acquisition
and presentation. Match Metal 4 composition feedback by submission serial.
One launch per variant gives directional medians in ms. Stage medians
need not sum. GPU time runs separately.

| Host and target | Frames before / after | CPU before → after | Compile before → after | Plan after | Damage after | Resolve after | Encode after | Submit after | GPU after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| M2 Ultra Studio 120 Hz changing | 29 / 31 | 9.66 → 9.21 | 2.45 → 1.72 | 3.11 | 1.33 | 0.76 | 0.93 | 1.25 | 0.16 |
| Studio fixed 5120 × 2880 | 31 / 32 | 9.07 → 8.38 | 1.80 → 1.36 | 3.45 | 1.75 | 0.76 | 0.91 | 0.07 | 0.19 |
| M5 Air 60 Hz changing | 24 / 25 | 8.32 → 7.65 | 1.62 → 1.21 | 2.15 | 0.96 | 2.25 | 0.55 | 0.61 | 1.20 |
| Air fixed 3420 × 2148 | 31 / 32 | 6.81 → 6.26 | 1.46 → 1.07 | 2.71 | 1.34 | 0.48 | 0.58 | 0.05 | 1.31 |

Attachment took at most 0.005 ms at the median. The first invalidation
was legitimate. Each changed target required new placement and full
repair (12.60 and 6.17 million pixels at the median after the change).
Immutable content survived. Each entry had 35 glyph misses, fixed steps
had none and neither series repainted a painting. All fixed steps reused
their plans, repairing 14.19 and 6.84 million pixels respectively.
Every sampled submission had GPU feedback. At most one was outstanding
at each report. Peak sampled Metal device allocations across both series
were 246.3 and 157.3 MB before and after. The subsequent 250 ordinary
edits retired all 250 submissions with zero rebuilds on both machines.

Keep the existing target rules. Forcing a fresh walk on dense fixed
updates reduced Studio planning from 3.72 to 2.97 ms but raised damage
from 1.74 to 2.47 ms. CPU elapsed rose to 9.18 ms. Air reached 6.73 ms.
Instead, read previous bindings and compiled clips directly, follow
parent links without joining content and skip paths a changed ancestor
already covers. Studio still exceeds 8.33 ms before presentation.

| Run | Studio | Air |
| --- | --- | --- |
| Baseline | `20270101T003753.759Z-3011917775` | `20270101T003754.686Z-2367592976` |
| Fresh walk | `20270101T003915.413Z-4218532126` | `20270101T003915.325Z-4120517145` |
| Final profile | `20270101T004243.790Z-4091943010` | `20270101T004245.549Z-512991574` |
| Fresh pixels and publication | `20270101T004331.338Z-3101568662` | `20270101T004333.380Z-2059444347` |
| Uninstrumented table and moving glass | `20270101T004435.994Z-2402722378` | `20270101T004437.774Z-1570568087` |

Linux Vulkan fresh comparisons passed in `20270101T004326.244Z-2885143340`.
Shared planning, execution and model tests passed in
`20270101T004325.879Z-3852443432`, including moving ancestors and clipped
reentry. Resizing one target left the second idle in the admission test
`20270101T004445.195Z-2977285380`. See also [partial scene selection](../../graphics/render-benchmarking.md#partial-scene-selection).

#### Resize qualification and baseline decision

**Continue native work.** The fitting table gets more intermediate frames
through submission. It still stretches under repeated programmatic resize.
Do not start NitroUI on the strength of steady-state edits.

On December 31, 2026, we alternated the release control before text reuse
(A) with all four changes (B) at ordinary load and automatic clocks.
Linux presentation times below are compositor estimates. Both Macs ran on AC with Metal rendering to their own display at 2×.
Studio used the M2 Ultra at 5120 × 2880, 120 Hz. Air used the M5 at
3420 × 2148 usable, 60 Hz. Linux used the i9-13900KF with the RTX 4090
for Vulkan and scanout at 3840 × 2160, 120 Hz, NVIDIA 620.85.02. The
desktop was active before switching seats. Collider serialized other
builds outside physical tests. Each entry below is an independent launch.

| Host | B | A | B | A |
| --- | --- | --- | --- | --- |
| Studio | `20270101T005323.539Z-3315035230` | `20270101T005459.051Z-2584995557` | `20270101T005640.609Z-957075911` | `20270101T005901.046Z-2338224103` |
| Air | `20270101T005325.085Z-4013215961` | `20270101T005459.400Z-1904568144` | `20270101T005637.916Z-188455490` | `20270101T005958.458Z-837713908` |
| Linux | `20270101T005408.257Z-463290840` | `20270101T005721.453Z-4097202132` | `20270101T005828.747Z-3677752137` | `20270101T005843.176Z-1915151441` |

**Fullscreen entry.** Repeat `ApplicationSceneTests/aTableChanges` on
`mac-display.macos-arm64`. Temporary identical timers counted intermediate
widths above 800 points and below the final size. Measure render entry
through submission, excluding UI and acquisition. The small samples make
nearest-rank p99 equal to the maximum. Different widths coalesce between
launches. Use the [fixed replay](#resize-replay) to compare identical work.

| Host | Intermediate submissions A → B by launch | Median ms A → B by launch | Slowest ms A → B | B above period |
| --- | --- | --- | --- | --- |
| Studio | 15, 14 → 31, 32 | 15.94, 15.89 → 9.27, 9.03 | 16.64 → 14.23 | 63/63 |
| Air | 22, 22 → 24, 24 | 9.27, 9.07 → 6.98, 6.81 | 11.56 → 10.12 | 0/48 |

At most one submission remained outstanding at each sampled return.
Peak sampled Metal device allocations reached 306 MB on Studio and
157 MB on Air in both builds. Time from first larger layout to first
final-size submission fell from 545–556 to 506–508 ms on Studio and
465–467 to 442–460 ms on Air. See [motion evidence](#motion-evidence)
for the limits of presentation feedback.

**Steady table.** All twelve launches retired and reported showing all
250 edits, including the 31 with 360 replacements, with zero warmed
rebuilds. Times below are ms. Use the shared timing fixture on the Mac
lane above or `session-seat.linux-x86_64` with the display coordinated.
Each distribution reports median / p99 / maximum and the observed
counts follow the same column order. UI measures callback to queue.
Render is the renderer's own timer. GPU covers composition only.
Submission intervals and visible intervals use adjacent samples only.
Callback to visible excludes untimed frames and starts after input.
These stages overlap. Do not add percentiles.

| Host | Submit p99 A → B, both launches | Largest edits median B | Worst large edit B | Period left at B p99 |
| --- | --- | --- | --- | --- |
| Studio | 4.69, 4.90 → 4.88, 4.76 | 4.59, 4.33 | 4.92 | 41–43% |
| Air | 7.64, 7.62 → 7.62, 7.61 | 7.34, 7.28 | 7.87 | 54% |
| Linux | 4.02, 4.19 → 4.65, 3.98 | 3.70, 3.73 | 5.51 | 44–52% |

The fraction is nominal headroom from callback to submit. Individual
deadlines can be shorter. The first B launch on each host recorded these median / p99
pairs across 250 frames and 249 intervals.

| Host | UI | Render | GPU | Submit interval | Visible interval | Callback to visible |
| --- | --- | --- | --- | --- | --- | --- |
| Studio | 1.74 / 2.67 | 0.74 / 1.00 | 0.12 / 0.15 | 8.27 / 11.00 | 8.33 / 8.33 | 15.83 / 15.94 |
| Air | 3.90 / 5.34 | 0.85 / 1.04 | 0.69 / 0.75 | 16.75 / 19.92 | 16.67 / 16.67 | 32.84 / 32.96 |
| Linux | 1.51 / 2.32 | 0.56 / 1.50 | unavailable | 8.33 / 10.25 | 8.33 / 8.33 | 9.47 / 9.71 |

Studio B had one launch with a 16.67 ms maximum visible gap. All other
ordinary launches stayed within one period plus timestamp variation.
Steady edit latency shows no repeatable improvement. The staging estimate
for a large edit rose by 2,904 bytes on each platform (73,120 to 76,024
on Mac, 76,024 to 78,928 on Linux). This counts value strides. Measure RSS independently.

**Controls.** With an opaque 1 × 1 view at x = 50,000, all six launches
reported 250 presentations and zero rebuilds. Submit p99 in ms was
4.77 → 4.87 on Studio, 7.64 → 7.75 on Air and 4.08 → 5.05 on Linux.
One pair cannot resolve a tail regression.

| Host | Offscreen A | Offscreen B | Final B without temporary probes |
| --- | --- | --- | --- |
| Studio | `20270101T010211.542Z-1869565132` | `20270101T010239.220Z-1858180585` | `20270101T010602.374Z-304675364` |
| Air | `20270101T010213.318Z-2116871623` | `20270101T010236.723Z-2748084369` | `20270101T010605.394Z-1865589548` |
| Linux | `20270101T010206.900Z-3547413979` | `20270101T010232.405Z-3042674280` | `20270101T010557.458Z-609997989` |

Final ordinary B submit p99 was 4.65 / 7.65 / 6.64 ms respectively,
with zero rebuilds. Linux's UI p99 climbed to 3.87 ms and the longest
estimated visible interval reached 16.67 ms. Keep the Linux tail open.

Repeat `mutationToPresentation` and `scrollAfterIdle` alongside the first
B and A launches. For the 120 small text and 120 wrapping edits, median
edit-to-visible ms on B were 15.68 and 15.68 on Studio, 32.87 and 32.87
on Air and an estimated 9.34 and 9.37 on Linux. First reported scroll
frame after idle took 55.57 / 67.53 / 3.23 ms respectively. The two
Mac B launches of `editAfterIdle` each submitted once and confirmed
content but had no isolated presentation time. Mac render threads used
zero CPU in the measured 1.5 s idle windows before scrolling.

One Studio B scroll took 25.89 ms to submit including 16.68 ms planning.
The maximum visible gap reached 41.67 ms. The second B and final B
scrolls peaked at 3.61 and 3.55 ms to submit. A further A/B pair
(`20270101T010648.300Z-1627854866`, `20270101T010712.670Z-27927498`)
peaked at 3.71 / 2.84 ms. The stall remains unexplained. Studio process
energy across 720 steps ranged from 0.29 to 1.28 J. In the last B run
91% of instructions ran on performance cores versus 1% in the paired
A. Compare [core placement](#mac-core-placement) before attributing
energy changes to the renderer. Air used 0.18 J in both builds. First
A/B scroll peak RSS was 108/110 MB Studio, 105/105 MB Air and 280/280 MB
Linux. Linux energy and moderate hardware remain unmeasured.

Shared wrapping, hit testing and accessibility controls passed in
`20270101T005312.132Z-1539777833`. Compact iPhone and 11-inch iPad
Simulator layout and interaction passed in `20270101T005929.858Z-3713644624`.
Neither establishes physical mobile performance or live accessibility
during motion.

##### Motion evidence

Repeat [window transitions](../../graphics/application-render-qualification.md#mac-window-transitions)
and interruptions. Studio `20270101T005756.622Z-3182749044` and Air
`20270101T010112.218Z-3097421376` passed reversal, close, reveal, corner
hit testing and final drawable alignment. Across two entries and exits,
Nucleus had zero dark samples among 156 valid on Studio and 185 on Air.
81 and 99 captures respectively were missing. The observer confirmed
smooth Air edge and corner drags with reversal and release in
`20270101T010021.767Z-2477117793` (91 / 143 layouts, 75 callbacks at
unchanged size during the pause). Reject unattended runs with no drag
events even if final alignment passes. Studio physical drags remain
unmeasured in this round.

For a separate stress check insert the same 1,920 labels behind the
corner markers, edit on layout six and sample only the fixture window.
Count content-view size callbacks, layouts, drawable admissions and
positive Metal presentation times in order. Layout can run more than
once per request. The first Studio run at 640 capture pixels
(`20270101T010310.183Z-32112664`) failed coverage with 34 transparent
samples per entry, also seen on the AppKit control. Repeating at the
fixture's usual 128 pixels passed. Air passed at 640.

| Host | First entry | First exit | Final width reported after first request, entry / exit |
| --- | --- | --- | --- |
| Studio `20270101T010408.244Z-321437358` | 45 / 62 / 31 / 4 | 33 / 49 / 25 / 9 | 586 / 641 ms |
| Air `20270101T010311.846Z-1906432267` | 27 / 48 / 26 / 4 | 24 / 46 / 24 / 3 | 619 / 599 ms |

The longest first-entry gap between positive times was 367 / 417 ms.
Zero times and capture gaps prevent bounding actual staleness, sharpness
or the first visible edit through Spaces. Final alignment alone misses
a reproducible problem. During repeated programmatic growth from 800 to
960 points only one drawable was admitted per host (11 / 14 requests).
The Air's left corner grew from about 64 to 78 points before returning
to 64. The old image persisted for at least 0.5 s. A temporary trial
sent every visible size change through live-resize tracking. Admissions
rose to 10 / 12, but restoring one size admitted two / three frames,
and positive times were up to 125 / 150 ms apart
(Studio `20270101T010503.052Z-526978611`, Air
`20270101T010505.055Z-925829807`). Drop that policy. Investigate how
to keep an acquired layout and drawable valid across successive sizes
without switching clocks for isolated geometry changes.

Linux `resizeAndTurnoverAfterIdle` in the first B run matched all 22
Wayland changes to output flips. The two eight-step sweeps peaked at
16.49 and 8.22 ms request to flip. This gray surface isolates window
delivery. It does not exercise dense text during the sweep.

##### Resize delivery follow-up

Repeat [dense programmatic growth](../../graphics/application-render-qualification.md#programmatic-resize-with-a-dense-table)
on the Macs above. Use the same three-machine setup for the table and scroll controls. The old
Mac path captured no intermediate colors despite 26 Studio and 32 Air
layouts. Offering immediate UI work alone still yielded none on Studio.
Keep normal pacing on the first change. If the next size arrives before
a submission, use the existing AppKit handoff until motion stops.
A capture across changing bounds counts only as evidence of intermediate
color. Require stable endpoint captures independently.

**Render work.** For the ordinary fullscreen table, bracket render entry
through submission and select only intermediate sizes as above. A whole
repair can return before flattening either plan's appearance dictionary.
When culling removes nothing, keep the emitted operations, counters and
resource summary. Construct clipped regions only for backdrop reads or
client contributions. A separate trial building retained pages during
validation saved only 0.08 ms in planning and lost time overall on Air.
It was removed.

| Host and change | Samples | Plan / damage / total median ms | Run |
| --- | ---: | --- | --- |
| Studio, delivery only | 29 | 3.08 / 1.35 / 9.27 | `20270101T011633.851Z-2509915749` |
| Studio, skip full comparisons | 31 | 3.11 / 0.93 / 8.78 | `20270101T011718.021Z-351298158` |
| Studio, also keep visible stream | 33 | 2.74 / 0.95 / 8.44 | `20270101T011929.441Z-1691405973` |
| Air, delivery only | 24 | 2.10 / 0.90 / 7.04 | `20270101T011635.741Z-3079974776` |
| Air, skip full comparisons | 24 | 2.06 / 0.61 / 6.51 | `20270101T011719.573Z-1342666851` |
| Air, also keep visible stream | 24 | 1.91 / 0.62 / 6.98 | `20270101T011931.569Z-3059127643` |

Each row is one launch. The Air comparison-only run passed the table
but missed every stable intermediate marker capture in the separate
growth test. Nine intermediate widths reached submission. This led to
separating color from alignment. Air total gains remain uncertain.
On Studio 21 of 33 intermediate submissions exceeded 8.33 ms.

**Final release controls.** Remove timers. Repeat the ordinary 250 edits
and 720-step scroll after idle in each launch. Run the dense test on
both Macs and include fullscreen, interruption and isolated idle edits
in the first pair. All nine ordinary tables reported 250 presentations
and zero warmed rebuilds. Visible intervals peaked at one refresh except
for a two-refresh gap in Studio run two and Linux run one. Linux times
are estimates. The marker proves intermediate delivery, not smooth
presentation on every refresh.

| Host | Intermediate captures | Table submission p99 ms | Scroll submission max ms | Run IDs |
| --- | --- | --- | --- | --- |
| Studio | 12 / 12 / 10 | 4.61 / 4.83 / 4.82 | 3.76 / 3.65 / 3.78 | `20270101T012041.932Z-2507725375`, `20270101T012220.131Z-892482701`, `20270101T012303.510Z-2179963684` |
| Air | 17 / 15 / 16 | 7.85 / 7.82 / 7.58 | 2.17 / 2.89 / 2.32 | `20270101T012043.901Z-1117971948`, `20270101T012217.821Z-2210219362`, `20270101T012300.583Z-2344593818` |
| Linux | separate Wayland check above | 6.62 / 3.86 / 5.74 | 2.23 / 2.06 / 2.05 | `20270101T012037.342Z-2535135313`, `20270101T012212.938Z-2341007223`, `20270101T012256.297Z-181018606` |

**Stalls.** Revisit Studio frame 213 in `20270101T005323.539Z-3315035230`.
The observation row gives 25.43 ms from render entry to report, but only
2.25 ms of render-thread CPU over the enclosing call and 0.24 ms of GPU
composition. At least 23 ms elapsed off CPU. Planning and submission
wall times include that wait. These clocks cannot distinguish scheduling
from blocking. On recurrence collect a thread-state trace at that serial
before changing planning or priority.

Linux instrumentation measured from the Wayland callback stamp to
`WindowTimingFixture.moving`, then wall and thread CPU to probe capture
after UI publication, queue time, submission and estimated presentation.
No per-frame logging. Across 250 edits each, the longest callback-to-queue
turns in `20270101T012353.470Z-2200046457` and
`20270101T012426.429Z-3679850268` spent 2.66 and 2.61 ms before the edit.
In `20270101T012548.688Z-510422253` the longest callback-to-visible
sample changed 240 labels. It spent 3.30 ms before mutation, 1.60 ms
through UI publication (1.60 ms CPU), then 0.82 ms to queue. It reached
submission at 8.32 ms and estimated presentation at 17.53 ms. The next
slowest estimated latency was 9.72 ms. The pre-edit interval includes
dispatch and UI preparation. The [wake trace](#linux-frame-wake-and-main-turn)
splits them: dispatch costs 0.3 ms, and the delay comes from the main
thread's earlier turn.

**Verification.** Host and Metal presentation suites passed on Studio
(`20270101T012402.445Z-4216377453`). Fresh resize comparisons passed on
Studio (`20270101T012628.470Z-3296350380`) and Air
(`20270101T012404.003Z-1758410969`). Air also compared table and mutation
scenes. Linux Vulkan resize, table and mutation comparisons passed
in `20270101T012613.502Z-1618916040`, and the planning and execution
suites passed in `20270101T012618.269Z-2396598223`. The simulator lanes reused cached results. Physical mobile timing,
live accessibility during motion and an attended Studio drag remain open.

##### Resize render cost profile

On December 31, 2026, we counted the work of one identical resize trace
before changing the renderer. `resizeRender` cycles the warmed 1,920-label
table through five fitting widths from 1,900 to 2,560 points at 2×. Each
step publishes the table and composes it with no readback. Ten steps warm
each variant and 80 are measured. One variant attaches a target at each
size (following). The other keeps 2,560 × 1,440 (fixed). Every measured
step publishes 1,922 layers, plans 1,920 operations and creates no
paragraph, misses no glyph and repaints nothing.

Linux used the i9-13900KF and the RTX 4090 on Vulkan with a dma-buf
target, under ordinary desktop load, with the programs of
`test.deployed-gpu-drm.linux-x86_64`. Callgrind 3.27.1 counted
instructions, data references and simulated cache misses (32 KB first
level, 36 MB last level) between entry to `TablePixels.measured` and its
return, one launch per table. DHAT recorded allocations below the same
frame. Temporary stage timers gave the native medians in run
`20270101T021131.375Z-413993318`. Under Callgrind the driver's completion
poll spins for 8 to 12 million instructions per frame. Native samples
show none of it, so every figure below excludes it.

| Stage | Following, M instructions | Median ms | Fixed, M instructions | Median ms |
| --- | ---: | ---: | ---: | ---: |
| UI publication | 36.2 | 2.48 | 36.2 | 2.35 |
| Scene publication | 4.4 | | 6.0 | |
| Scene compilation | 10.6 | 0.61 | 10.6 | 0.59 |
| Planning | 30.8 | 1.86 | 40.7 | 2.46 |
| Damage and repair | 11.3 | 0.73 | 24.6 | 1.41 |
| Paint resolution | 9.7 | 0.50 | 9.7 | 0.50 |
| Graph, draws and submission | 14.3 | 0.73 | 14.3 | 0.73 |
| Render call | 82.9 | 5.20 | 107.6 | 6.41 |

Time follows instruction count. Every stage retires 15 to 20 billion
instructions per second. A following frame makes 33.9 million data reads
and 26.0 million writes, misses the first-level cache 605,000 times and
the last level about 176 times. The working set stays in cache.

A second launch collected only inside the render call and split its
instructions by the kind of work each function does.

| Kind of work | Following, M instructions | Share | Fixed, M instructions | Share |
| --- | ---: | ---: | ---: | ---: |
| Stage logic, geometry and draw encoding | 26.7 | 31.5% | 36.5 | 35.0% |
| Copying and destroying values | 13.7 | 16.2% | 17.4 | 16.7% |
| Block copies | 13.0 | 15.3% | 14.5 | 13.9% |
| Reference counting | 10.1 | 12.0% | 11.5 | 11.1% |
| Generic metadata lookups at run time | 9.6 | 11.4% | 10.1 | 9.7% |
| Hashing and hash tables | 6.9 | 8.1% | 9.3 | 8.9% |
| Exclusivity checks | 2.1 | 2.5% | 2.1 | 2.0% |
| Layer index traversal | 1.7 | 2.0% | 1.7 | 1.7% |
| Allocation and uniqueness checks | 0.9 | 1.0% | 1.1 | 1.1% |

Two thirds of render instructions move, count, hash or look up values.
A native cycle profile of 796 render samples puts the same third in
stage logic. One label costs 43,200 render instructions and 18,900 of UI
publication per frame, though its drawing is unchanged. Per label a
following frame, UI publication included, copies a whole `Layer` 15 times
and a plan operation 19 times, retains 203 references, hashes 32 keys,
and looks up generic metadata 10 times. A `Layer` is about 1 KB with
seven references. Some 96,000 block copies per frame move a value of
that size, roughly 90 MB.

Allocation is rare but large. A frame allocates 1,529 blocks and
7.57 MiB across both variants: 2.73 MiB in UI publication, 2.67 MiB in
planning and 1.72 MiB in damage and repair. The largest site copies all
121 leaf pages of the layer table on their first write after a
publication, 1.76 MiB. Growing the plan operations, the composition
pieces and the appearance dictionary takes 0.75, 0.63 and 0.44 MiB.
The allocator itself runs under 1% of render instructions.

The Studio ran the same replay on `test.apple-gpu.GPUViewportTests.macos-arm64`
in run `20270101T021551.147Z-3982328803`, Metal offscreen, with temporary
timers. That lane builds without cross-module optimization, so compare it
with the matching Linux lane in run `20270101T014607.764Z-47104318`,
never with the table above.

| Host and target | Render call | Compile | Plan | Damage | Resolve | Draws | Submission |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Studio, following | 17.76 | 2.48 | 6.07 | 2.35 | 1.07 | 2.31 | 2.53 |
| Studio, fixed | 18.78 | 2.47 | 7.95 | 3.62 | 1.07 | 2.31 | 0.36 |
| Linux, following | 11.52 | 1.83 | 4.57 | 1.64 | 0.66 | 1.66 | 0.06 |
| Linux, fixed | 13.89 | 1.81 | 6.02 | 2.65 | 0.66 | 1.65 | 0.05 |

The Studio takes 1.33 to 1.61 times as long in each shared stage. Metal
submission adds 2.2 ms when the target changes. Studio instruction
counts, the Studio's shipping configuration on this trace and the Air
are unmeasured. The display fixture's Studio compile of 1.72 ms is 2.8
times the 0.61 ms here. The traces differ, so that excess is unexplained.

**What the counts justify.**

- **Scene compilation already ignores the target.** It costs 10.6 million
  instructions in both variants. A changed target invalidates the plan,
  and rebuilding it is the cheaper path when every layer moves: the
  fixed target spends 9.9 million more instructions planning and 13.3
  million more comparing damage. Retaining more across target changes
  saves nothing here.
- **Placement must leave the `Layer` value.** Moving a label rewrites and
  rereads its identity, topology, model, presentation, content, damage
  and animations together. Value copies, block copies and half the
  retains follow from that one record, in every stage that reads a layer.
- **The stages must share records.** A following frame passes over the
  1,920 operations about ten times: scene capture, compilation, the
  walk, culling, appearance hashing, the repair index, the retained plan,
  composition, paint resolution and the draws. Each pass builds its own
  value for every label. The appearance, repair-index and retained-plan
  passes take 10.2 million instructions, and no following frame reused
  a plan.
- **Generic metadata lookups need no redesign.** The painted-image and
  glyph caches run unspecialized over the painter type and look up
  metadata 19,500 times per frame. The 11% instruction share is an
  upper estimate for eliminating that work. Measure the saving in the
  [scene representation plan](../../graphics/scene-representation-plan.md).
- **Metal submission on a changed target is backend work.** No scene
  representation changes it. Measure it with the Studio in its shipping
  configuration.

Stage logic bounds the gain from representation alone near three times.
Halving Studio render time takes most of the copying, counting and
hashing out. Verify each change independently.

**Repeat.** Run `gpuDRM_resizeRender` from the deployed lane's program
under Callgrind with `--zero-before` and `--dump-after` on
`TablePixels.measured`. Add `--toggle-collect` on the renderer's `render`
for the render-only split. Callgrind counts calls outside the collected
region, so take call counts from the run without it. The replay passed
without timers on Linux in `20270101T022314.230Z-107272946` and on the
Studio in `20270101T022344.923Z-1675010867`.

**Concrete glyph layouts.** Draw construction now reads a concrete
layout table. Only sampled images carry backend parts. The 1,920 labels
resolve 900 distinct requests each step. A temporary timer around
`PaintedImages.resolve` in deployed Linux run
`20270101T023755.133Z-3152554558` measured median 0.29 ms following and
0.28 ms fixed after ten warmups each, against 0.50 ms previously.
This is CPU evidence only. Instruction counts remain outstanding.
Timer-free replays passed on Vulkan and Metal in
`20270101T023540.134Z-3701693855` and `20270101T023647.444Z-3727209673`.

On the Studio M2 Ultra at 5120 × 2880 and 120 Hz, automatic clocks
and ordinary desktop load, SDK display run
`20270101T023856.331Z-2448659320` recorded 34 intermediate sizes.
Median render through submission was 7.70 ms and eight exceeded 8.33 ms.
One transition cannot establish a latency gain.

##### Cells narrower than their text

A resize among widths narrower than the labels' text laid out every
label again on the main thread and placed every glyph run again on the
render thread. Only a fitting, leading line of printable ASCII without
spaces kept its drawing, as the [resize replay](#resize-replay) recorded
for its narrow steps. The `resizeRender` replay hides both costs, because
its five widths all fit: it creates no paragraph, and its steps call
`GlyphAtlas.cached` 900 times and `GlyphAtlas.place` never. A single
line now [keeps its natural layout](#a-single-line-at-every-width).

**Method.** January 1, 2027 UTC at `53957ef16`, Studio M2 Ultra,
macOS 27.4 (26D5036l), 5120 × 2880 at 120 Hz with 2× backing, Low Power
Mode off, ordinary desktop load, SDK build in the Mac display lane. A
temporary addition to `denseResize` grew the 1,920-label window from
800 × 600 to 960 × 720 points and back in steps of 4 × 3 points, so 41
sizes recur. Its cells are 13 to 18 points wide and each text about 35.
`sample` recorded the fixture every millisecond over 480
steps 30 ms apart (`20270101T052414.329Z-775562268`). Sampling slowed the
fixture past the test's deadline, so read shares from it and no times.
A second run without the sampler timed the main thread's CPU over 160
steps 50 ms apart (`20270101T052746.890Z-650196827`).

**Main thread.** The 160 steps took 4.53 s of main thread CPU, 28.3 ms
a step, across 324 layouts. The
[earlier measurement](../../collider/collider-build-qualification.md#model-and-planning-in-one-module)
of the same steps put the render thread at 7.21 ms.

| Share of the main thread's frame work | |
| --- | ---: |
| Label recording, almost all of it creating paragraphs | 53% |
| Text layout within that, with shaping and line layout | 37% |
| Layer publication and commit | 31% |
| Retained tree publication | 7% |

[`Label.paragraph`](../../../frameworks/ui/Sources/NucleusUI/Label.swift)
held one bounded layout, for one exact container width, and its shared
cache keyed on that width. A label outside the certified case built a new
`TextLayout` whenever its width changed: every label narrower than its
text, and every label with a space, another script or another alignment.

**Render thread.** Of the samples inside the render call:

| Stage | Share |
| --- | ---: |
| Paint resolution | 39% |
| Planning walk and retained plan | 19% |
| Scene compilation | 17% |
| Submission | 11% |
| Composition and repair | 11% |

`GlyphAtlas.place` took 77% of paint resolution. A
[run's key](../../../frameworks/rendering/Sources/FrameExecution/GlyphAtlas.swift)
holds the painting, its layout and its pixel extent, and a page keeps
4,096 runs, about two sizes of this table. Each size replaced every
painting, so each run missed and was built again: a quarter of paint
resolution read the glyphs back from the paragraph, and generic metadata,
ink lookups and array growth took most of the rest. No glyph was drawn
again. Unspecialized code was not the main cost: run-time generic
metadata was about 9% of paint resolution.

**Repeat.** Step the fixture's window through sizes it has not had, run
`sample MacHostFixtureApp 24 1 -wait -mayDie` beside the lane, and read
the `Nucleus Metal` and main threads. Time the main thread with
`CLOCK_THREAD_CPUTIME_ID` around the steps in a run without the sampler.

##### A single line at every width

A single line depends on a width only where that width truncates or wraps
it. The [label](../../../frameworks/ui/Sources/NucleusUI/Label.swift)
keeps the natural layout for every other width, places the line by its
alignment and the paragraph's direction, and lets its bounds cut it. A
clipped line narrower than its text shows cut ink instead of a shorter
line. The backend reports ink and direction and certifies no widths.

**Result.** January 1, 2027 UTC at `66e16d2c7`, same Studio, mode, load
and steps as [above](#cells-narrower-than-their-text), medians over 160
submissions of one launch. Another launch gave 6.61 ms on the main
thread and 7.77 ms on the render thread.

| Per step | Before | After |
| --- | ---: | ---: |
| Main thread CPU | 28.3 ms | 6.58 ms |
| Scene publication | 1.72 ms | 0.54 ms |
| Render thread CPU | 7.21 ms | 7.74 ms |
| Scene compilation | 0.91 ms | 1.10 ms |
| Planning | 1.84 ms | 2.84 ms |
| Damage and repair | 0.97 ms | 1.44 ms |
| Paint resolution | 2.42 ms | 0.72 ms |
| Composition | 0.52 ms | 0.91 ms |
| Submission | 0.35 ms | 0.44 ms |

Every submission found all 1,920 glyph runs and repainted nothing. The
stock `denseResize`, a single animated size change, laid out 48 and 44
sizes in the two launches and its capture showed 23 and 21 intermediate
images. One launch at `1031d336f` laid out 27 and showed 12
(`20270101T062143.225Z-2633049214`). The same steps from 1,600 × 900 points,
where every cell holds its line, took 7.07 ms on the main thread and
2.83, 1.47 and 0.74 ms for planning, damage and paint resolution: a cell
that cuts its line now costs what a cell that holds it costs.

The render thread gained nothing. Planning, damage and composition cost
1.86 ms more for 1,926 moved operations whose paintings stayed than they
did when every painting was replaced, which offsets the 1.70 ms that paint
resolution saved. That belongs to the
[scene representation plan](../../graphics/scene-representation-plan.md).
Runs: `20270101T061700.986Z-2492855238` and
`20270101T061831.172Z-814558198`, with a temporary probe and stepped
resize that are not in the tree.

**Checks.** The [resize replay](#resize-replay) now requires zero
paragraphs, recordings, registrations and paint bytes at every step
after the first, narrow steps included, and compares each step with a
fresh scene on Vulkan and Metal. A cell narrower than its line matches a
wide label under an ancestor of that width byte for byte at eleven
scales. A placed line lies within 0.01 points of the backend's own
alignment for leading, centered and trailing text in both directions, at
whole and fractional widths. The two cannot match byte for byte: the
label adds its shift to the line and the backend to each glyph, and the
last bit of that sum moves a glyph to the next quarter pixel at some
scales.

**Limits.** A width that truncates or wraps still takes a layout of its
own. Linux, the Air and memory were not measured. Centered, trailing and
right-to-left lines displayed again at each width until
[their anchor placed them](#a-line-placed-by-its-anchor).

##### A line placed by its anchor

A label's natural line records its ink from the recording's origin under
every alignment and direction. The registered drawing carries an anchor:
the share of the cell's width before the line, and an offset of that
share of the line's advance. The planner resolves the ink's origin from
the width the layer was given, in whole points as the text backend
aligns, and moves the ink by whole output pixels. A paint quad carries
the given width, because its whole-pixel destination rounds it away: 256
points at 1.2 pixels a point cover 307 pixels, which are 255.8 points.
A label that draws its line itself marks the text command to start on a
whole pixel, so a styled or isolated label shows the same pixels as
anchored ink.

**Checks.** January 1, 2027 UTC, Linux on the RTX 4090 and the Studio on
Metal. A table of 192 labels in both directions under leading, centered
and trailing alignment runs the [resize replay](#resize-replay): after
the first step no label requests display, and no step creates a
paragraph, a registration, paint bytes or a paint replacement, while each
step matches a fresh scene. Twenty-four cells narrower and wider than
their lines, at whole and fractional widths, match isolated text byte for
byte at eleven scales. The earlier resized rows for centered, trailing
and right-to-left text compare anchored glyphs with isolated text the
same way. A label resized through an exact fit moves with its alignment
in both directions and draws nothing again. The planner's origins are
checked against values worked out by hand, a narrower cell included.

**Limits.** The ink moves by whole pixels, so a centered line lies up to
half a pixel from where fractional placement put it before. Timing with
aligned labels is unmeasured: the measured table is leading-aligned and
takes the same path as before. A width that truncates or wraps took a
layout of its own until
[its layout held across widths](#truncated-and-wrapped-text-across-widths).

##### Truncated and wrapped text across widths

A width decides truncated and wrapped text only through its line breaks
and its ellipsis. The [text backend](../../../backends/skia/Sources/TextBackendNative/skia_text_backend.cpp)
lays such text out for the whole points its longest line takes, so that
every container that gives those lines gets an equal layout, and keeps
the shaped paragraph. A [label](../../../frameworks/ui/Sources/NucleusUI/Label.swift)
that reaches another whole width asks its layout whether that width
gives the same lines. The backend breaks the shaped text once for that
width and compares the lines with the ones it keeps, and lays the
paragraph out again as made only when a query needs it. A label whose
layout holds keeps its paragraph and its drawing and only moves: a
single line by its anchor, several lines as one block. The renderer draws
an ellipsis and each further line as draws of their own, so this text
keeps one anchored image of its ink instead of atlas glyphs, painted
once for every width that gives those lines.

The widths that give one set of lines are not always contiguous. A
space that does not break followed by a tail ellipsis, a forced break
before an ellipsis, and a run of spaces cut at the line limit each fit
one width and not the next one up. The layout therefore answers for each
whole width and infers nothing from its neighbors.

**Result.** January 1, 2027 UTC, before at `cd947fb36`. Optimized test
builds, ordinary desktop load, three passes in one launch on each host:
Linux x86_64 on the workstation and the M2 Ultra Studio. Each pass widens
a table by 8 points 160 times from 1,600 points and times the frame
assignment and publication on the main thread, with no rendering.
The truncating table holds 1,920 single lines of 13-point text with a
tail ellipsis in 32 columns, so a cell gains 0.25 points a step. The
wrapping table holds 192 three-line sentences in 6 columns, which gain
1.33 points a step. Ranges span the passes.

| Main thread per step | Linux before | Linux after | Studio before | Studio after |
| --- | ---: | ---: | ---: | ---: |
| Truncating, median | 67.0–67.5 ms | 2.8–3.0 ms | 71.3–71.4 ms | 3.2 ms |
| Truncating, 90th percentile | 70 ms | 14.9–15.2 ms | 73–74 ms | 16.5–16.6 ms |
| Truncating, slowest | 80–87 ms | 64–72 ms | 75–80 ms | 73–76 ms |
| Truncating, layouts | 1,920 | 72.6 | 1,920 | 72.0 |
| Truncating, first publication | 75–77 ms | 75–76 ms | 88 ms | 88–91 ms |
| Wrapping, median | 6.9 ms | 0.63–0.66 ms | 8.1 ms | 0.63–0.66 ms |
| Wrapping, 90th percentile | 7.6–8.1 ms | 1.6–1.7 ms | 8.2 ms | 2.0 ms |
| Wrapping, slowest | 9–13 ms | 7.7–8.1 ms | 8.6 ms | 3.9 ms |
| Wrapping, layouts | 192 | 9.1 | 192 | 8.4 |
| Wrapping, first publication | 6.8–7.5 ms | 7.2 ms | 8.0–8.7 ms | 8.5 ms |

The first publication of a pass that follows another is shown. A step
that moves no cell to another whole point asks nothing. One that does
asks every label once, and lays out those whose cut or break moved. The
truncating labels share most of their text, so their cuts move together:
the slowest step lays nearly all of them out and costs what the first
publication costs.

An earlier form found each layout's whole range of widths when it made
the layout, by breaking the text at neighboring widths. Its median steps
were 2.5 and 0.31 ms on Linux, but the first publication of the wrapping
table rose to 12.9–13.3 ms and of the truncating table to 84–88 ms, paid
by text that never resizes. Asking as a label reaches a width keeps the
first publication where it was.

Runs: Linux `20270101T081844.690Z-1231038695` before and
`20270101T085908.808Z-60333566` after, Studio
`20270101T082218.804Z-1442167667` before and
`20270101T085911.096Z-4035016891` after, with a temporary table and
timer that are not in the tree.

**Checks.** Ten texts in Latin, Arabic, Hebrew, Japanese and emoji, with
forced breaks and spaces that do not break, are laid out to span every
whole width under nine combinations of break mode and line limit. Each
layout has the lines its width gives alone. Every width a layout holds
gives those lines and is given an equal layout when it asks itself, so
no order of widths shows different text. A layout that can be asked
refuses no wider container that shows the same text, and its selection
rectangles still answer for the width it was made for afterward.
Twenty-four truncated and wrapped cells under three alignments match
isolated text at eleven scales: byte for byte on Vulkan, and on Metal
but for one byte at scale 3.5 and six at 4, each one level apart, in
three wrapped lines of 17-point Arabic. The [follow-up](#rebreaking-shaped-text)
narrows the comparison to those samples. A table of 108 such labels
runs the [resize replay](#resize-replay) through six widths and the two
ends of what each layout holds on Vulkan and Metal: the ends request no
display and create
no paragraph, registration, paint bytes or paint replacement, and every
step matches a fresh table.

**Limits.** Head and middle truncation now keep what fits the whole
points of the width, as the paragraph itself lays out, which can show
one grapheme fewer than before. Several aligned lines move by whole
points of the view's width. A layout holds no width narrower than its
longest line, and a container narrower than a glyph takes the earlier
neighbor search. Each layout that is asked keeps its line breaks, about
64 bytes a line. After text changes, page compaction still repaints
moved images for a few frames. Render thread time, memory and the Air
were not measured, and nobody has looked at this text on a display.

##### Rebreaking shaped text

On January 1 UTC, isolated steps that change every tail ellipsis at
once. Repeat in the optimized UI tests using the counting context in
`PaintRegistrationTests`, under ordinary load. This measures frame
assignment through publication with no GPU work. Use 1,920 distinct
13-point labels reading `Value received for item N` with zero-based
decimal indices and disabled intrinsic dependencies on the root.
Set the table to 1,600 × 1,200 then add 8 points of width 160 times.
Place 32 columns at a pitch of width / 32 and 60 rows at a pitch of
20. Subtract 12 points from each cell's width and two from its height.
Count layout creations and registrations across each step. Exclude
first publication from the distribution. These strings deliberately
share a prefix. The distribution differs from the earlier text sweep.

| Host and build | Median ms | p99 ms | Worst ms | First ms | Steps changing all cuts |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux, shape again | 2.61 | 70.10 | 72.75 | 99.52 | 6 |
| Linux, reuse | 2.66 / 2.61 | 37.74 / 37.53 | 37.85 / 38.16 | 72.91 / 70.34 | 6 |
| Studio, reuse | 3.04 / 3.12 | 38.12 / 38.15 | 38.18 / 40.08 | 75.97 / 75.41 | 7 |
| Air, reuse | 1.54 / 1.57 | 23.51 / 23.88 | 23.65 / 24.13 | 49.37 / 49.24 | 7 |

Linux baseline `20270101T092914.280Z-2423449061`, repeats
`20270101T093722.206Z-254481737` and `20270101T094019.180Z-3714398462`.
Studio `20270101T093756.943Z-3317270711` and `20270101T094025.620Z-3946470519`.
Air `20270101T093754.606Z-957684783` and `20270101T094026.565Z-439771484`.
Only Linux has a matched before run. Each cut still makes 1,920 layouts
and 1,920 registrations. The other steps create no layouts. On Linux
median assignment on those six steps stayed near 4.5 ms. Publication
fell from 65 to 33 ms. All three machines still miss a refresh on those
steps before drawing starts. Separate line breaking, immutable picture
recording and paint registration before changing the representation again.

The [width tests](../../../frameworks/ui/Tests/UITests/TextWidthSpanTests.swift)
compare reflow with fresh layouts across fractional widths, direction,
scripts and break modes. Retain earlier handles, then probe other widths
and compare hit testing and selection in reverse order. Font generation
and backend replacement invalidate reuse. Cut head and middle runs
still require fresh shaping.

**Isolated ink.** On both Macs, reversing cell creation order left the
same one RGB byte at 3.5× and six at 4× one level apart. Moving the
17-point Arabic sample in each affected cell by changing its alignment
moved the differences within that cell. This does not isolate their cause.
The [comparison](../../../integration-tests/gpu-view/Support/GPUViewTestSupport/TablePixels.swift)
now allows only those counts within the respective cells. Require exact
alpha, every other cell, every other scale and all Vulkan bytes. The
resized versus fresh comparison remains exact on both backends.
Original, reversed and realigned runs were Studio
`20270101T092544.616Z-3265516535`, `20270101T092747.394Z-2096832780`,
`20270101T092931.212Z-1654325880` and Air `20270101T092536.039Z-3023497270`,
`20270101T092730.649Z-3686649647`, `20270101T092918.552Z-1714041545`.

##### Positioned text through publication

January 1 UTC. Repeat the 160-step truncation sweep above in optimized
UI tests with the same labels, counting context and ordinary load.
These are elapsed ms on the UI thread through publication, excluding rendering.
Each row is one launch. The first step is outside the distribution.

| Host and change | First | Median | p99 | Worst | Run |
| --- | ---: | ---: | ---: | ---: | --- |
| Linux, share positioned ink | 62.03 | 2.75 | 30.48 | 34.04 | `20270101T100827.308Z-3570217406` |
| Studio, same | 67.47 | 3.04 | 29.32 | 30.29 | `20270101T100858.947Z-2803015199` |
| Linux, combine placement and replacement, reject unlike widths early | 64.69 | 2.63 | 19.65 | 20.25 | `20270101T101521.591Z-233020536` |
| Studio, same | 67.05 | 3.14 | 19.40 | 19.51 | `20270101T101526.402Z-2382314961` |
| Linux, look up proven widths and construct plain commands directly | 61.14 | 2.61 | 16.81 | 17.90 | `20270101T101651.122Z-218581128` |
| Studio, same | 65.18 | 3.06 | 17.86 | 18.37 | `20270101T101803.563Z-4090990354` |

Each synchronized step still created 1,920 layouts. The common visible
prefix required one paint registration. Do not expect that ratio for
distinct visible strings. On Linux before the combined update,
`20270101T101314.303Z-2369164353` timed the last three changed cuts.
In each, native reflow after probing took 0.56–0.66 ms and registering
ink took 1.08–1.20 ms, both included in 3.8–4.1 ms to construct Swift
layouts. Choosing paragraphs including construction took 11.0–11.3 ms
and recording took another 2.9 ms. Publication after frame assignment
took 24–25 ms overall. The final sweep still misses 120 Hz on all six
Linux and seven Studio synchronized changes. The diagnostic clocks and
sweep were removed.

**Change the visible prefix.** Use four leading digits instead, from
`1000 received for item` to `2919 received for item`. Retain the same
cell sizes and 160 steps. Some digits still fall beyond the cut. This
also changes line widths, so the sweep cannot isolate registration
cost. Counts of slow steps include assignment through publication only.

| Host | First ms | Median ms | p99 ms | Worst ms | Steps creating layouts | Most new layouts / registrations in one warm step | Steps over 8.33 ms | Run |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Studio | 127.39 | 3.21 | 11.48 | 12.35 | 40 | 733 / 733 | 22 | `20270101T104056.344Z-1088880586` |
| Linux | 77.50 | 2.65 | 21.24 | 22.82 | 5 | 1,920 / 1,920 | 5 | `20270101T104035.343Z-488785088` |

The Studio's slowest step spent 3.67 ms assigning frames including
width probes and another 8.68 ms publishing. A smaller maximum than
the common-prefix sweep can coexist with more missed intervals.
On Linux the five changes still aligned across all columns. The
slowest took 3.51 ms assigning frames and 19.32 ms publishing. Every
changed layout needed its own registration. The probe was removed.

The Studio Metal suites passed in `20270101T101006.461Z-1881593856`
before the combined update. At 1× the spanned comparison now requires
atlas use in addition to comparing pixels with isolated drawing. Keep
the same tolerances. The UI tests compare plain commands with a fresh
graphics context and keep distinct source strings after sharing ink.

##### Synchronized reflow and reversal

January 1 UTC. Use both [positioned text](#positioned-text-through-publication)
sweeps in order, common prefix then digits first, in one optimized
`UITests` process under ordinary load. Use a fresh publisher per table
and the same UI context. Return from step 160 to zero in 160 equal
steps. The test counts layouts and registrations and uses a counting
registrar. These are elapsed times on the UI thread from frame assignment
through acceptance. No GPU work or display. The probes were removed.

On Linux (i9-13900KF), time each part separately by asking dirty labels
for baselines, calling display and then publishing. These extra calls
change the workload. Means in ms for the six common and five distinct
steps creating 1,920 layouts each. Assignment includes width probes.
Registration is part of publication.

| Distinct digits first | Assign | Choose layouts | Display | Register | Publish | Run |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Before | 3.77 | 7.47 | 2.71 | 1.09 | 7.38 | `20270101T105357.736Z-4122974006` |
| Direct cut lookup | 3.39 | 6.36 | 2.82 | 1.11 | 7.53 | `20270101T105513.479Z-2093084919` |
| Shared paint keys and short text registration | 3.43 | 6.31 | 2.75 | 0.98 | 5.87 | `20270101T105650.669Z-1278981350` |

On common prefixes, the first and last runs spent 6.88 and 5.88 ms
choosing layouts and 3.69 and 3.56 ms publishing. Registration took
only 0.01 ms. A trial storing break comparisons eagerly at creation
(`20270101T105836.111Z-3212665235`) did not justify the extra state.
Keep lazy comparisons and skip extracting lines when the width already
equals the canonical width of an overflowing paragraph.

**History.** Three cuts per natural line left 7,680 / 5,760 layouts
to rebuild on Linux in reverse and 9,600 / 9,574 on the M2 Ultra Studio
(`20270101T110152.254Z-3863730397`, `20270101T110156.316Z-259709696`).
A shared ceiling without whole-line eviction let earlier lines crowd
out later ones. Reclaim the oldest line when full. Keep the ceiling
at 16,384 layout objects and at most 4,096 natural lines. This can retain
more layouts during motion than the earlier four-cut policy. Peak bytes
and sustained energy were not measured. Sharing the layout owner with
paint removes an independent native reference count. Compare with
`20270101T110451.647Z-2582127451` and `20270101T110456.009Z-2798178630`
before that change. The times overlap.

**Final sweep.** No intermediate calls or timing hooks. First publication
is separate. Median, p99 and maximum in ms, misses above 8.333 ms per
160 steps. Linux `20270101T110713.754Z-1681898023`, Studio
`20270101T110717.847Z-961364343`.

| Host and text | First | Growing median / p99 / max | Misses | Returning median / p99 / max | Misses | Return layouts / registrations |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Linux common | 72.19 | 2.66 / 15.87 / 15.95 | 6 | 2.57 / 7.68 / 7.98 | 0 | 0 / 0 |
| Linux digits | 47.06 | 2.65 / 19.24 / 20.13 | 5 | 2.62 / 10.41 / 10.72 | 5 | 0 / 5,696 |
| Studio common | 127.88 | 3.03 / 15.85 / 16.34 | 7 | 3.04 / 8.82 / 8.86 | 7 | 700 / 0 |
| Studio digits | 63.93 | 3.05 / 10.41 / 10.96 | 16 | 3.04 / 5.88 / 6.01 | 0 | 674 / 9,638 |

The second table runs after the first, so its cold start is not
comparable with an independent launch. The forward sweeps still create
every changed layout. Even complete reuse on Linux does not guarantee
the deadline when many bindings change. Count first visits and reversals
separately. A fast UI step does not establish presentation.

**Publishing an existing cut.** A separate instrumented Linux run
(`20270101T111903.037Z-1195978163`) changed all 1,920 bindings on
two digits-first return steps without creating a layout. Times in ms
include a test transaction sink and exclude rendering.

| Step | New registrations | Width assignment | Display | Staging (registration within it) | Cache acceptance | Total |
|---|---:|---:|---:|---:|---:|---:|
| 189 | 0 | 1.46 | 2.71 | 1.96 (0) | 1.52 | 9.34 |
| 269 | 1,920 | 1.50 | 3.08 | 3.05 (0.81) | 1.53 | 10.92 |

Commit took under 0.01 ms. The total also includes scheduling,
traversal, teardown and probe overhead. These are individual steps
at different widths. Registration alone cannot explain the overrun
on step 189.

**Controls at `606a725d8`.** The Vulkan and Metal viewport checks
passed, including isolated glyph comparisons at eleven scales and
fresh resize comparisons at three (`20270101T110825.794Z-1703665110`,
`20270101T110954.680Z-4116540233`). Both browser suites passed in
`20270101T110832.152Z-8830536`.
An eviction test left a one-line history in the shared suite context
in `20270101T110857.834Z-1639769689`. After resetting history after
each capacity test, the Linux and Studio UI suites passed in
`20270101T111741.473Z-1189415477` and `20270101T111745.680Z-1925210464`.

Repeat the [physical controls](#paint-indices-and-direct-glyph-batches)
at the same 120 Hz modes, power and ordinary load. Each table run
reported 250/250 with zero plan rebuilds, glyph misses or repaints.
Callback to submission and callback to reported presentation are
median / p99 ms. Linux presentation uses estimates.

| Display | Submit | Presentation | Longest presentation interval | Run |
| --- | ---: | ---: | ---: | --- |
| M2 Ultra Studio | 3.28 / 4.72 | 15.83 / 16.08 | 8.33 | `20270101T111325.823Z-50228111` |
| i9 and RTX 4090 | 2.49 / 4.00 | 9.58 / 10.32 | 16.67 | `20270101T111108.742Z-3075270549` |
| Same Linux table alone | 2.48 / 4.16 | 9.49 / 9.69 | 8.33 | `20270101T111710.583Z-219157125` |

One Linux interval spanned two refreshes. Only aggregate timings
were logged, so its cause remains unknown. Scrolling reported 720/720
on Linux and 718/720 on Studio. First reported presentation after idle
took 4.16 and 37.41 ms respectively. Studio fullscreen entry / exit
rendering through submission took 3.46 / 3.55 ms at median and 5.33 /
8.02 ms at worst across 51 / 61 sizes. Only 3 / 2 had presentation
timestamps. The capture saw 22 intermediate images. No attended checks.

##### Immutable appearances through publication

January 1 UTC. Repeat the [synchronized sweeps](#synchronized-reflow-and-reversal)
with an immutable drawing shared from the paragraph through the paint
binding. Use the same counting registrar and temporary UI timer as above.
Compare one optimized launch per revision under ordinary load. Each row
has 160 steps each way, excluding initial publication. Times are worst
UI-thread ms. Miss counts use 8.33 ms, before rendering or presentation.

| Host and text | Forward before / after | Return before / after | Forward misses before / after | Return misses before / after |
| --- | ---: | ---: | ---: | ---: |
| Linux common | 15.38 / 15.18 | 7.90 / 7.32 | 6 / 6 | 0 / 0 |
| Linux digits | 19.24 / 19.18 | 10.55 / 9.66 | 5 / 5 | 5 / 4 |
| Studio common | 16.36 / 15.87 | 8.99 / 8.17 | 7 / 7 | 7 / 0 |
| Studio digits | 11.02 / 10.78 | 6.08 / 5.86 | 17 / 16 | 0 / 0 |

Layout and registration counts matched. The Linux digits return at
step 189 changed all bindings with zero new layouts or registrations
in 8.83 / 7.61 ms. Step 269 created 1,920 registrations and zero layouts
in 10.53 / 9.66 ms. The earlier instrumented step 189 included probe
overhead. The forward medians moved from 2.61–2.64 to 2.66–2.72 ms
on Linux and from 3.13–3.15 to 3.16–3.17 ms on Studio. The clearest
improvement is returning to earlier widths. The cost of creating a
new cut still needs work.

| Host | Control at `117ca1ebf` | Shared appearance | Peak process MiB before / after |
| --- | --- | --- | ---: |
| Linux | `20270101T141817.879Z-1327411223` | `20270101T141937.683Z-2482445609` | 146.7 / 148.0 |
| Studio | `20270101T141822.002Z-2335879734` | `20270101T141942.272Z-392921571` | 157.4 / 155.3 |

Use the process high water mark from `getrusage` after both sweeps.
The final launch also ran the two identity checks. This includes other
test state and does not isolate live cache bytes. A separate run with
only the sweep and the shared appearance before the final cleanup
reached 147.5 / 155.8 MiB on Linux / Studio
(`20270101T141716.476Z-3831180261`, `20270101T141721.440Z-468954797`).

After removing the timer, all 1,051 UI tests passed on Linux and Studio
(`20270101T142058.732Z-1153651697`, `20270101T142104.438Z-151830830`).
The `GPUViewTests` filter passed on the RTX 4090 with Vulkan and on the
Studio with Metal (`20270101T142059.275Z-1641807826`,
`20270101T142144.156Z-3025125048`), including resize and table comparisons
against fresh scenes. These runs did not measure physical presentation.

##### Native cost of a new cut

January 1 UTC. Repeat the [synchronized sweeps](#synchronized-reflow-and-reversal)
in optimized UI tests. At `3054a30c7`, use temporary steady-clock
timers in the native reflow, registration and metrics calls. Average
the six Linux and seven Studio common-prefix steps that each create
1,920 cuts, excluding initial publication. Times in ms include probe
overhead. The last four rows are parts of registration.

| Work per 1,920 new cuts | Linux | Studio |
| --- | ---: | ---: |
| Look up prior paragraph | 0.13 | 0.07 |
| Choose canonical width and read paragraph metrics | 0.13 | 0.06 |
| Register immutable ink | 1.81 | 2.00 |
| Read back line metrics and ink | 0.69 | 0.59 |
| ↳ Paint into the glyph recorder | 1.30 | 1.32 |
| ↳ Finish glyph blob | 0.09 | 0.36 |
| ↳ Compare and share truncated ink | 0.20 | 0.14 |
| ↳ Insert registry record | 0.15 | 0.09 |

Every changed width in these groups was already laid out by the
preceding probe. Neither the requested nor the canonical width
needed another layout call during reflow. This excludes the cost of
the probe itself. Initial publication and other distributions can
require additional calls. Native traces came from
`20270101T174001.567Z-3051375876` and `20270101T174006.431Z-2503928561`.

Return single-line metrics and registered ink together, skip the
intrinsic-width pass on bounded text, compare line breaks in place
and clamp source ranges with one UTF-16 count. Repeat without inner
timers, using the same test filter for each revision. The forward
median below includes only steps that created layouts (6, 5, 7 and
40 respectively). The return column includes all 160 steps. Times
are UI ms before / after. One launch per revision under ordinary load.

| Host and text | Forward median | Forward worst | Return worst |
| --- | ---: | ---: | ---: |
| Linux common | 15.11 / 14.19 | 30.89 / 14.81 | 7.31 / 7.49 |
| Linux digits | 18.28 / 17.74 | 19.78 / 19.08 | 9.75 / 9.94 |
| Studio common | 14.86 / 14.42 | 15.85 / 15.24 | 7.98 / 8.09 |
| Studio digits | 7.95 / 7.73 | 11.02 / 10.46 | 5.93 / 5.70 |

The 30.89 ms control step is an unexplained outlier. Its next slowest
step took 16.02 ms. Counts of layouts and registrations matched.
The two forward sweeps together still missed 8.33 ms on 11 Linux
and 22 Studio steps. Four Linux return steps missed. No Studio
return step missed. Linux control / change runs were
`20270101T174518.931Z-1252147896` / `20270101T174426.789Z-352435176`,
Studio `20270101T174523.691Z-3555913637` / `20270101T174431.301Z-4187218275`.

Separate the phases again by asking dirty labels for baselines,
displaying, then publishing. This changes the workload. On the
common-prefix steps the median rejected width checks took 1.84 ms
on Linux and 1.25 ms on Studio. Creating the replacement in native
code took 2.20 / 2.54 ms. Converting the result in Swift took
0.35 / 0.33 ms. These are parts of assignment and layout selection,
not extra time on top. Runs `20270101T174541.404Z-148118846` and
`20270101T174545.412Z-3741927506`.

On Linux the five digits-first updates each created 1,920 layouts.
Median layout selection took 7.06 ms, display 2.57 ms and publication
4.83 ms including 0.81 ms of paint registration. Starting each table
with an empty label history reduced selection to 4.98 ms while Swift
conversion took 0.33 ms (`20270101T174625.210Z-3491748897`).
Resetting the history changes both eviction and memory pressure.

Time `evictOldest` directly when remembering a new cut in a full
history, with the original sequence and no intermediate layout
requests. Each of the five Linux digits-first changes evicted 240
lines from the prior table, taking 1.36–1.43 ms. On Studio the
common-prefix sweep evicted 100 lines at step 160 in 0.57 ms. The
next table evicted 213 lines during initial publication in 1.31 ms
and spent at most 0.49 ms per later step evicting lines. This excludes
evictions triggered by inserting natural lines and includes timer
overhead. Runs `20270101T175205.713Z-454453538` and
`20270101T175211.412Z-397199443`.

Without probes, all 1,052 UI tests passed on Linux and Studio
(`20270101T174744.976Z-1161732045`, `20270101T174749.192Z-4288044744`).
Coverage includes alternating one and more than eight lines of mixed
text on one shape and checking source ranges, line metrics and ink
against independent measurement and fresh layout. The `GPUViewTests`
filter passed on Vulkan and Metal (`20270101T174823.729Z-2432695624`,
`20270101T174827.781Z-1945862227`). Both browser suites passed
(`20270101T174824.399Z-3502859101`). No physical timing in this comparison.

##### Publishing existing drawings in the deployed build

January 1 UTC at `78ff86656`. The UI-thread times above come from the
`UITests` lane, which builds the frameworks with test access and without
optimization across modules. Repeat the digits-first
[sweep](#synchronized-reflow-and-reversal) in
`deployed-UITests.linux-x86_64`, which builds one image as the desktop
ships. Both lanes ran on the i9-13900KF under ordinary desktop load, one
launch each in `20270101T202720.711Z-3678511356` and
`20270101T202953.533Z-448629196`. Other work on the machine was not
checked. Times are elapsed UI ms from frame assignment through
acceptance, with no rendering.

| 1,920 labels | Test build | Deployed build |
| --- | ---: | ---: |
| Five forward steps that each create 1,920 cuts | 17.4–21.7 | 10.9–17.7 |
| Step 189: every label takes an existing drawing, no registration | 7.1–8.4 | 4.4–5.4 |
| Steps 217 to 285: existing cuts, up to 1,920 registrations | 7.8–10.3 | 4.9–6.4 |
| Alternating two widths 40 times, median | 5.6–7.0 | 3.1–3.7 |

The last row sets the table to 1,600 and 2,880 points in turn. Cells 38
and 78 points wide cut every label differently under any font, so each
round moves all 1,920 labels between two cuts they hold.

The deployed build takes 0.55 to 0.75 of the test build's time. In it no
step that publishes existing drawings exceeds 8.33 ms. Steps that create
every cut at once still do. The SDK's build policy was not measured,
because a test cannot reach the publisher through it.

**Profile.** Callgrind counted the 40 alternating rounds in the deployed
image: 46.6 M instructions a round, 24,300 for each label. It ran on the
host with the host's fonts, where 39 or 40 labels registered ink again
each round. Valgrind 3.27.1 fails on the test build's dynamically linked
runtime and runs the deployed image.

| Stage | Share |
| --- | ---: |
| Assigning frames | 17.8% |
| Display, which finds each label's paragraph and appearance | 29.3% |
| Traversal of dirty views | 20.5% |
| Staging, commit and cache acceptance | 22.3% |

| Across the stages | Share |
| --- | ---: |
| Exclusivity checks | 23.0% |
| Retain and release | 20.1% |
| Copies of traversal updates, cache entries and recordings | about 7% |
| Executor checks | 2.2% |
| Hashing | 1.9% |

A label pays about a hundred exclusivity checks a step at about 52
instructions each, spread over some forty functions. The largest sites
are applying the paint cache delta at 2.5%, `recordMutation` at 1.7% and
`invalidateDisplay` at 1.6%. Finding a paragraph that exists takes
17.6%, of which asking whether its layout is current takes 4.3%.
`cachedRecording` copies a recording to read it, for 2.6%.

**Decision.** Leave publication as it is. No single cost reaches 1 ms
for 1,920 labels in the deployed build, and a frame that changes a few
hundred drawings spends under a millisecond here. Judge UI-thread
deadlines on the deployed lane or a physical lane. `UITests` times
overstate them. Exclusivity checks are the largest cost across stages,
about 0.8 ms of this step, against
[1 to 3% of a frame](../../collider/collider-build-qualification.md#mac-frames-under-each-policy)
where they were kept. Reopen this when an ordinary workload, not a
synchronized sweep, misses a refresh on the UI thread in a shipped
build. The probe was one temporary test and was removed.

##### Placement and Metal residency

Placement now detaches position, bounds and clip pages independently.
Holding the first revision across 16 moves and resizes of 1,920 cells
gave these snapshot ledger bytes. The baseline above predates the split.
These figures exclude backend GPU memory and process overhead.

| Host | Earlier peak | New peak | First and last after reclamation | Run |
| --- | ---: | ---: | ---: | --- |
| Linux | 6,312,592 | 3,114,016 | 2,709,136 | `20270101T024239.426Z-3649253181` |
| Studio | 6,682,896 | 3,343,392 | 2,888,152 | `20270101T024035.945Z-2845247114` |

Compilation reads placed properties and presentation directly. The walk
passes geometry separately from the layer. After these changes, before
removing the redundant backdrop dependency from composition records,
one SDK table transition recorded 33 intermediate submissions at median
7.91 ms on Studio and 24 at 6.30 ms on Air
(`20270101T024544.198Z-2475361011`, `20270101T024546.180Z-2324818786`).
The Studio results overlap earlier samples. No sustained speedup or
4 ms result is established.

**Metal submission.** Temporary host timers in the SDK display build on
the M2 Ultra Studio (5120 × 2880, 120 Hz) and M5 Air (3420 × 2148, 60 Hz)
used automatic clocks and ordinary desktop load. The same GPU rendered
and drove the display on each Mac. Two verbose probes failed to reach
fixture rest. Exclude them. Shorter probes completed normally.

| Median during entry, ms | Slot hold | At fixed size | Encoding | Queue call including present | Run |
| --- | ---: | ---: | ---: | ---: | --- |
| Studio | 1.186 | <0.001 | 0.021 | 0.032 | `20270101T024924.546Z-920962936` |
| Air | 0.506 | <0.001 | 0.037 | 0.023 | `20270101T024926.684Z-3080862641` |

The first 52 submissions included 33 and 24 intermediate widths,
respectively. A second probe logged holds over 100 µs. It captured
33 and 24 intermediate widths and the first full-size hold. Median
`MTLResidencySet.commit()` among those intermediate widths took 1.170
and 0.424 ms. Replacing references, removing allocations and registering
resources together stayed under 0.003 ms. The first full-size commits
took 1.511 and 0.515 ms (`20270101T025011.902Z-3380485041`,
`20270101T025014.265Z-162894851`). Each slow hold listed a changing
texture width and a 1024-wide texture. The drawable uses its own residency
set. This locates a synchronous CPU cost. It does not identify the work
inside Metal or explain all of the separate offscreen measurement.

**Display controls without probes.** Studio run
`20270101T025100.626Z-77373081` and Air run
`20270101T025102.579Z-943986620` passed dense resize, table updates,
isolated mutations and scrolling. The corner fixture observed 9 and 18
intermediate images. Both showed 250 table updates with zero full
rebuilds. Studio recorded a two-period maximum visible interval during
both table updates and scrolling. Air stayed at one period. These are
single launches. The Linux physical comparison, energy, modest hardware
and attended motion checks remain open.

##### Reusing Metal memory during resize

Keep the exact texture dimensions. Reuse the backing allocation after
retirement. A [private heap](../../../backends/metal/Sources/PaintingMetal/CompositionMemory.swift)
can hold one composition texture at a time. The slot still lists that
texture in its residency set. Synchronization stays explicit on the
[Metal 4 queue](https://developer.apple.com/documentation/metal/resource-fundamentals).

**Isolation.** A temporary control on the Studio display
(`20270101T063823.530Z-1956042156`) cleared and stored one private BGRA8
texture per submission. It waited for completion between submissions,
kept a 256 KiB buffer in the set, warmed four times and measured 25
commits per case. At 5120 × 2880, median residency commit took under
1 µs for an unchanged set or removing and adding the same texture,
2 µs alternating two warm textures, and 1,471 µs for a fresh texture.
Replacing just the changed entry took 1,469 µs. Committing the removal
separately still left 1,470 µs to add the new texture. A new texture
from a reusable heap took 2 µs with the same per-texture registration
at 5K and at 1920 × 1080 (631 µs fresh at 1080p). The expensive case
follows new backing. There is no reason here to change set ownership,
add an eager residency request or wait for the GPU in the renderer.

**Display procedure.** Run `ApplicationSceneTests/resizeCost` in
`mac-display.macos-arm64` with `--interrupt-desktop`. The SDK fixture
shows the 1,920-label table, grows and shrinks it in 80 steps of 4 × 3
points, then enters and exits fullscreen. From 800 × 600 it sleeps
50, 25 and 16 ms between requests in separate series. Where the screen
fits the whole window, it also starts at 2160 × 1120 with 50 ms sleeps.
AppKit can coalesce sizes, so count submissions separately from requests.
No capture competes with rendering. Run `denseResize` separately to
check the intermediate and settled images.

Each `resize` row gives the series, serial, target pixels, render start
through submission, render thread CPU, compilation, planning, damage,
accumulation, resolution, composition, submission, GPU composition,
shown time, glyph misses and painted count. Times are ns. Zero stands
for missing optional timing. The parent samples process usage around
each series, including 120 ms for feedback and excluding row formatting.
Use only intact rows. Earlier trials that interleaved buffered rows
with the next usage marker are excluded.

**January 1, 2027 UTC.** Same machines and display modes as the
[slot timers](#placement-and-metal-residency), AC, automatic clocks,
ordinary desktop load, SDK builds with the alignment fix. One launch
per configuration, reuse first. The control omits the reuse provider.
The first small series in every launch had 40 glyph misses across 18
submissions. All subsequent series had zero. None repainted content.

| Host | Reuse | Ordinary allocation |
| --- | --- | --- |
| Studio | `20270101T065822.567Z-3547281195` | `20270101T065909.156Z-2683969346` |
| Air | `20270101T065820.120Z-3377903494` | `20270101T065906.755Z-2902809436` |

Each pair below reads ordinary → reuse. Small and large use 50 ms
delays. Times are ms per submitted size. p95 uses nearest rank.

| Series | Submissions | Median submission | Median render through submission | p95 render through submission |
| --- | ---: | ---: | ---: | ---: |
| Studio small | 80 → 80 | 0.443 → 0.119 | 7.93 → 7.63 | 8.39 → 8.43 |
| Studio large | 80 → 80 | 1.218 → 0.095 | 6.24 → 5.17 | 8.61 → 8.08 |
| Studio entry | 50 → 52 | 1.127 → 0.110 | 6.10 → 5.26 | 6.69 → 6.79 |
| Studio exit | 59 → 60 | 0.411 → 0.067 | 5.43 → 4.81 | 7.07 → 6.37 |
| Air small | 80 → 80 | 0.614 → 0.112 | 6.99 → 6.57 | 8.06 → 7.39 |
| Air entry | 29 → 29 | 0.515 → 0.137 | 4.02 → 3.88 | 4.61 → 5.44 |
| Air exit | 31 → 31 | 0.265 → 0.069 | 3.79 → 3.61 | 5.17 → 4.90 |

Heap growth still costs a fresh allocation. Studio entry submission p95
was 1.50 → 1.51 ms. Only one to four submissions per fullscreen direction
had a shown timestamp in these runs. These times cannot establish
visible cadence, input latency or the 4 ms Studio goal.

**Cost of keeping capacity.** The initial image remains an ordinary
texture. Replacement heaps use four capacity steps per doubling and
at most an eighth of the image budget each. Reuse tolerates up to 50%
slack on shrink. The full capacity stays charged through the last
reader. A spare can persist if the window stops submitting immediately
after a resize. The next stable submission releases it. A discarded
frame, shortage, pressure or output removal also releases it.

The process footprint after the Studio large series was 254 → 274 MiB.
The lifetime peaks through exit were 617 → 623 MiB on Studio and
356 → 383 MiB on Air. Footprints after exit were 290 → 234 and
207 → 208 MiB. These include the host, drawable pool and other caches.
The process energy counters for the 80 large steps gave 40.5 → 36.2
mJ per step and for small steps 20.0 → 19.0 on Studio and 12.7 → 12.5
on Air. These single launches do not establish sustained energy savings.

**Cadence and shared stages.** Match the same pixel count and direction
across the three small series with reuse. Exclude glyph misses. The
medians below cover 45 matching Studio steps and 60 matching Air steps.

| Host and requested pause | Render through submission, ms | Planning | Damage | Composition |
| --- | ---: | ---: | ---: | ---: |
| Studio 50 ms | 7.59 | 3.08 | 1.48 | 0.88 |
| Studio 25 ms | 6.10 | 2.28 | 1.17 | 0.70 |
| Studio 16 ms | 4.93 | 1.89 | 0.98 | 0.60 |
| Air 50 ms | 6.54 | 2.78 | 1.28 | 0.70 |
| Air 25 ms | 4.87 | 2.11 | 0.96 | 0.52 |
| Air 16 ms | 3.90 | 1.64 | 0.74 | 0.42 |

The Air submitted 80, 79 and 77 frames. Whole-process instructions
per submission were 97.7, 97.9 and 98.8 million, while cycles per CPU
nanosecond rose from 2.05 to 2.46 to 3.13. Studio submitted 80, 65
and 65 frames and the ratio rose from 1.97 to 2.67 to 3.10. Its
instruction counts per submission at the two faster cadences include
more skipped sizes. These counters cover all threads. The stage timing
change persists for matched sizes, but it cannot by itself establish
more planning work after the single-line change. Compare instructions
on a fixed trace before redesigning those stages.

**Display controls with reuse.** Studio `20270101T065948.969Z-1590583960`
and Air `20270101T065950.199Z-4071714810` passed `denseResize` with 22
and 24 intermediate images. Both passed `glassMoves` and showed all
250 `aTableChanges` frames with zero rebuilds, glyph misses or discards.
Median callback to presentation was 15.82 and 32.84 ms. All five
`mutationToPresentation` cases showed 360 of 360 submissions per Mac.
Studio motion had a two-period maximum gap. `scrollAfterIdle` retired
720 on each, with 717 and 718 timed. `editAfterIdle` retired one
submission on each without a shown timestamp. No attended assessment
or new physical Linux comparison was made here.

**Correctness.** With the alignment fix, the four Metal lanes for
composition, rendering, GPU views and presentation passed on Studio
(`20270101T070145.735Z-2622956993`) and Air
(`20270101T070143.299Z-2574918305`). API and GPU validation were on
for the heap and pixel tests. The renderer tests check exact dimensions,
full capacity charges, retained references, pressure, stable-size trim
and refusal above the cap. The 205 frame execution tests on Linux
(`20270101T064906.530Z-3747690923`) include delayed retirement and
eviction. The RTX 4090 passed the GPU suite
(`20270101T065635.113Z-2495710280`) and deployed resize tests
(`20270101T070235.225Z-3398495994`). Both backends matched fresh
pixels at 1×, 1.5× and 2× and passed the warmed five-width replay
with both changing and fixed targets.

##### Reading the published geometry

On January 1 UTC we repeated the [SDK display procedure](#reusing-metal-memory-during-resize)
on the M2 Ultra Studio at 5120 × 2880, 120 Hz and M5 Air at 60 Hz
(3420 × 2148 usable backing on a 2560 × 1664 panel). Both used AC,
automatic clocks, macOS 27.4 and Xcode 27.3 (27C47) under ordinary
desktop load.
First compare `635ab3831` with a walk that borrows the node and reads
placement, damage and content separately. Then remove the compiler's
second geometry and clip tables. Its view holds the published tree
and the paint index. The walk resolves geometry for the actual
parent and pixel grid. The data below precede the text reflow change.

| Run in order | Studio | Air |
| --- | --- | --- |
| Baseline | `20270101T092418.645Z-1898681014` | `20270101T092420.116Z-3533241761` |
| Borrow only | `20270101T092644.854Z-1792627405` | `20270101T092642.206Z-574514237` |
| Resolve during walk | `20270101T092835.445Z-755638936` | `20270101T092837.113Z-1798647815` |
| Remove unused paths | `20270101T093439.093Z-835369335` | `20270101T093436.329Z-183392413` |

Median render start through submission in ms. The 50 ms series submitted
all 80 requested steps in each build. Fullscreen sizes can coalesce.
The last column gives baseline and final nearest-rank p95 in ms.

| Host and series | Baseline | Borrow | Resolve | Final | p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Studio small | 7.50 | 7.03 | 6.58 | 6.46 | 8.04 → 7.12 |
| Studio large | 4.96 | 4.60 | 4.11 | 4.05 | 7.18 → 5.87 |
| Studio entry | 5.03 | 4.90 | 4.26 | 4.07 | 6.81 → 5.55 |
| Air small | 5.28 | 5.08 | 4.82 | 4.82 | 6.79 → 5.89 |
| Air entry | 3.84 | 3.81 | 3.33 | 3.33 | 5.25 → 4.45 |

Studio entry submitted 53, 51, 53 and 54 sizes. Air submitted 29,
30, 30 and 30. Median exit fell from 4.86 to 4.11 ms on Studio and
3.59 to 3.17 ms on Air. Only three Studio and two Air entry submissions
in the last launch had shown timestamps. These times exclude UI,
acquisition and presentation. They cannot establish a visible frame rate.

On Studio entry median compilation fell from 0.79 to 0.07 ms, planning
fell from 1.84 to 1.63 ms and damage held at 0.98 ms. On the 80 large
steps, whole-process instructions per submission fell from 120.3 to
112.2 million and reported energy from 38.0 to 32.7 mJ. The small
series fell from 103.1 to 94.2 million
instructions on Studio and 101.3 to 92.0 million on Air. Peak process
footprint through exit was 627 → 621 MiB and 384 → 412 MiB respectively.
Do not infer sustained energy or memory savings from these single launches.
Repeat the Linux instruction profile before comparing with its render-only
target. The Studio remains above 4 ms.

##### Paint indices and direct glyph batches

On January 1 UTC repeat `ApplicationSceneTests/(resizeCost|denseResize)`
in the mac-display SDK lane on the M2 Ultra Studio driving the same
5120 × 2880 display at 120 Hz. AC, automatic clocks, ordinary desktop
load. The repeat also ran the ordinary table, mutations, scrolling,
idle and glass. Times are median ms from rendering start through
submission, excluding UI, acquisition and presentation. Both stepped
series use 50 ms spacing and submitted all 80 sizes.

| Code | Small | Large | Entry | Exit | Entry / exit samples | Run |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Positioned text | 6.41 | 4.04 | 4.05 | 4.13 | 51 / 61 | `20270101T101906.963Z-355797807` |
| Index each painting | 6.23 | 3.82 | 3.90 | 3.85 | 52 / 61 | `20270101T102043.998Z-1950931564` |
| Stream glyphs, simplify request lookup | 5.80 | 3.53 | 3.67 | 3.69 | 52 / 61 | `20270101T102524.896Z-2084841450` |
| Repeat | 5.94 | 3.54 | 3.75 | 3.71 | 52 / 61 | `20270101T102636.217Z-968637443` |
| Read the registration in place | 5.54 | 3.33 | 3.43 | 3.46 | 52 / 61 | `20270101T103442.888Z-1514674855` |
| Repeat in place | 5.72 | 3.35 | 3.48 | 3.42 | 54 / 60 | `20270101T104137.507Z-387250046` |

The two launches streaming glyphs stayed under 4 ms at median entry and exit.
The slowest entry / exit submissions took 5.50 / 7.30 and 5.85 / 5.46
ms. No entry or exit repainted or missed the glyph cache. On entry
median composition went from 0.56 to 0.29 ms, resolution from 0.48 to
0.43 ms and damage from 0.97 to 0.88 ms on the repeat. Only 2 / 1 and
3 / 1 submissions had shown timestamps. The separate dense captures
observed 22 and 23 intermediate images. No one watched these runs.
One large step in the first streaming run took 8.71 ms. The repeat peaked
at 6.59 ms. Large-series whole-process instructions per step went
from 111.9 M to 109.2 and 108.1 M. Reported energy went from 33.5 to
31.0 and 32.0 mJ. These short runs cannot establish sustained energy
savings.

The Studio repeat showed 250/250 table frames with zero plan rebuilds,
glyph misses, repaints or discards. Median / p99 callback to submission
was 3.24 / 4.66 ms and to shown 15.82 / 15.93 ms. The 31 largest edits
took 4.31 / 4.78 ms to submit at median / worst. UI, rendering and GPU
p99 were 2.85, 0.57 and 0.15 ms. All five mutation controls showed
360/360. Scrolling timed 718/720 without discards but first reported
presentation after idle took 48.78 ms. The isolated idle edit retired
without a shown timestamp. Do not infer idle latency from the table.

Reading the registration directly and skipping empty filter work in
`21b547bca` reduced entry damage and repair to 0.70 ms. Render through
submission at p95 / worst took 5.07 / 5.16 ms on entry and 4.62 /
5.82 ms on exit. Only 5 / 1 had shown timestamps, with 23 intermediate
images in the separate capture. The ordinary table again showed 250/250,
without rebuilds, misses or repaints, at 3.18 / 4.65 ms to submission
and 15.82 / 15.92 ms to shown (median / p99). The five mutation controls
showed 360/360 each. Scrolling timed 718/720, the first at 40.86 ms.
The isolated edit again lacked a shown timestamp.

The repeat peaked at 5.33 / 6.86 ms on entry / exit. Only 2 / 1 had
shown timestamps. The capture again saw 23 intermediate images. Both
launches used 105.8 M instructions per large step, at 30.2 and 30.4 mJ,
with reported peaks of 396 and 392 MB. Across the 31 largest edits,
callback to submission was 4.20 / 4.67 and 4.24 / 4.92 ms at median /
worst. The repeat showed 250/250 with the same zero counts, 3.28 /
4.74 ms to submission and 15.86 / 15.97 ms to shown at median / p99.
The first scroll presentation took 35.23 ms. The standalone idle edit
again retired untimed.

On Linux at `2695d4724`, run `20270101T103027.193Z-2980056704` in
`session-seat` on the i9-13900KF, RTX 4090 rendering and scanning out
over HDMI at 3840 × 2160 and 120 Hz, driver 620.85.02, ordinary desktop
load and automatic clocks. All 250 table frames reported presentation,
with no rebuilds, glyph misses or repaints. Median / p99 callback to
submission was 2.60 / 3.95 ms and to estimated presentation 9.48 /
9.74 ms. UI and render p99 were 2.39 and 0.84 ms. The five mutation
controls reported 360/360 each. Scrolling reported 720/720, the first
after idle at 9.45 ms. Glass and resize with window turnover passed.
The timestamps are estimates. No one judged the motion.

Repeating on `21b547bca` in `20270101T103809.794Z-1328985169` gave
the same complete frame counts and zero rebuilds, misses and repaints.
Median / p99 callback to submission was 2.49 / 3.66 ms and to estimated
presentation 9.53 / 9.81 ms. UI and render p99 were 2.37 and 0.86 ms.
The 31 largest edits took 3.36 / 4.21 ms to submit at median / worst.
Scrolling resumed in 7.62 ms by the same estimate.

**Linux render work.** Repeat the [render profile](#resize-render-cost-profile)
on the i9 and 4090 in the deployed Vulkan lane. Callgrind 3.27.1,
instruction counts only, one launch per build, 80 measured steps per
target. Subtract completion polling from the inclusive render call.
Values in millions per frame. The last four columns are selected
stages of the following target.

| Build run | Fixed | Following | Plan | Composition and repair | Resolve | Draw construction |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Positioned text, `20270101T100934.262Z-328148900` | 68.64 | 44.50 | 15.20 | 8.80 | 5.10 | 7.82 |
| Indices and direct glyph batches, `20270101T102500.152Z-1772973007` | 64.49 | 40.39 | 15.20 | 8.22 | 4.79 | 4.59 |
| Read the registration in place, `20270101T103118.826Z-2495780332` | 62.54 | 38.44 | 15.20 | 6.26 | 4.79 | 4.59 |

The following target meets the 35–40 M goal. The fixed control moves
every label while preserving the target and pays for incremental
planning and damage. Do not generalize these counts to sparse edits.
All three builds used the same zero new paragraphs, glyph misses and
repaints checks. Planning and execution suites passed in
`20270101T103119.345Z-854651812`, including separate indices for the
retained stack and foreground and a missing painting in a split repair.
The full Vulkan DRM lane passed in `20270101T103638.192Z-3847902101`.
The Metal lanes passed in `20270101T102808.533Z-3576930977` before
the last change, and the Metal viewport suite passed again afterward
in `20270101T103647.623Z-1391015065`.
The iOS build and Simulator controls passed in
`20270101T103203.847Z-1645583773`. No physical mobile run.

**Browser compatibility.** The browser adaptation in Collider expected
one exact spelling of an optional C++ result. Reflow added a second
creation site and the WebGPU build failed in
`20270101T103911.787Z-3686150856`. At `460111ef7` all hosts pass
caller-owned outputs to the same layout, reflow, position and caret
queries. Collider no longer rewrites those calls. Both browser suites
passed in `20270101T104951.556Z-1130305277`, as did Collider's Go tests
and UI suites on Linux and Studio (`20270101T104951.545Z-2404168423`,
`20270101T105000.041Z-3291592766`). The physical, mobile, native GPU and
instruction measurements above precede this interface change.

##### Display checks after text reflow

January 1 UTC, renderer `0147e5e81` and text `7ae998b10`. One launch
per control unless specified, in the same Mac modes as
[the geometry comparison](#reading-the-published-geometry).
The Linux workstation used the i9-13900KF and RTX 4090 for Vulkan and
scanout at 3840 × 2160, 120 Hz, NVIDIA 620.85.02. Ordinary load,
default clocks, no change to power policy. The Linux desktop remained
open in its own session. Use `ApplicationSceneTests` on `mac-display`
and `session-seat` with coordinated display use and `--interrupt-desktop`.

| Host | Display run | Table submit p50 / p99 ms | 360 replacements median / worst ms | Callback to visible p50 / p99 ms |
| --- | --- | ---: | ---: | ---: |
| Studio | `20270101T094759.510Z-1920931881` | 3.34 / 4.60 | 4.43 / 4.73 | 15.83 / 15.90 |
| Air | `20270101T094405.871Z-3713166353` | 5.64 / 7.48 | 7.02 / 7.56 | 32.84 / 32.91 |
| Linux | `20270101T094129.188Z-2607489675` | 2.55 / 4.51 | 3.41 / 4.60 | 9.62 / 10.58 |

All three showed 250/250 ordinary edits with zero plan rebuilds,
glyph misses, repaints or discards. The largest group has 31 samples.
Visible time is the drawable timestamp on Mac and a compositor estimate
on Linux. The longest interval was one period on each machine. In
Studio, Air, Linux order the p99 UI turn was 2.78, 5.47, 2.47 ms and
the renderer timer 0.78, 1.00, 1.03 ms. Composition GPU p99 on the Macs
was 0.16 and 0.75 ms, unavailable on Linux. The p99 submission intervals
were 10.63, 19.60 and 10.32 ms. Do not add overlapping percentiles.

`mutationToPresentation` showed all 360 submissions in each of its
five cases on each machine. The small text / wrapping edits took
15.66 / 15.68 ms on Studio, 32.87 / 32.86 ms on Air and 9.41 / 9.40 ms
on Linux at the median from edit to visible. One Studio small-edit
interval spanned two periods. `glassMoves` passed on all three.
`scrollAfterIdle` retired 720 frames on each, timed 718, 718 and 720
and discarded none. Resume to first reported frame was 37.81, 76.11
and 6.10 ms. Scroll peak RSS was 107, 106 and 280 MB. Mac process
energy for scrolling was 0.27 and 0.17 J. Each Mac retired one
`editAfterIdle` submission with no shown timestamp.

**Dense motion.** `denseResize` captured 22 intermediate images on
Studio and 26 on Air. Separately, `resizeCost` submitted 52 entry and
60 exit sizes on Studio. Render through submit median / maximum was
4.10 / 6.20 ms entering and 4.14 / 8.20 ms exiting. Air submitted 30
and 31 with 3.23 / 5.38 ms and 3.15 / 6.33 ms respectively. Shown
timestamps covered just four and two submissions on Studio and two
each on Air. Studio also passed normal and interrupted transitions.

**Studio variation.** The large 50 ms series took 6.66 ms at the
median on this launch. In a repeat of `resizeCost` alone
(`20270101T095231.579Z-4128449463`) it took 4.07 ms. Both submitted
all 80 sizes. Four and one respectively exceeded 8.33 ms. Process
instructions per step were 112.9 and 111.5 million. Planning moved
from 2.75 to 1.62 ms, damage from 1.66 to 0.96 ms and submission
from 0.11 to 0.10 ms. The processor counters cover all threads and
cannot identify the cause. The repeat submitted 48 entry sizes at
3.84 ms median and 60 exit sizes at 3.93 ms. Keep the 4 ms target
open and compare distributions across launches.

**Air motion.** `windowTransitions` and `interruptedTransitions` passed
in `20270101T094133.559Z-1450588242`. In `liveResize`,
`20270101T094319.025Z-103034456`, the static edge drag had 56 layouts
and the animated corner drag 140. Both grew and shrank. During the
pause the animation received 77 consecutive callbacks at unchanged
size. Settled corners, scale and geometry passed and the observer
reported smooth motion through both drags. This window shows markers
and text. It cannot establish smooth delivery of a resizing table.

**Linux motion.** In `20270101T094129.188Z-2607489675` the Wayland
`WindowTurnoverTests/resizeAndTurnoverAfterIdle` control exercised
growth, shrink, an eight-size sweep and client replacement twice,
once with a preceding key. Both sweeps showed all eight requested
widths and missed zero of seven scored intervals each. Across the 22
changes including replacement, request to flip ranged from 4.58 to
16.55 ms. This control tests delivery of a simple surface independently
of UI layout.

**Pixels and interaction.** The four Metal lanes passed on the Studio
(`20270101T094136.397Z-2515084806`) and the Air
(`20270101T094603.695Z-744595814`). The full Vulkan lane passed
(`20270101T094538.693Z-1232329332`). Deployed Vulkan
(`20270101T094943.659Z-2055532751`) passed all eleven isolated text
scales, publication, the fresh pixel comparisons at 1×, 1.5× and 2×
and the replay on both fixed and following targets.
Linux UI, render model, planning,
execution and renderer suites passed in `20270101T094538.672Z-4150223032`.
Studio UI, planning and execution passed in `20270101T095107.687Z-3841134209`.
Compact iPhone and 11-inch iPad Simulator passed activation, restoration
and interaction in `20270101T094524.051Z-203590274`. Mobile timing and
physical device behavior were not measured.

**Decision.** Stay on native work. The ordinary edit control is healthy
on this hardware. The [synchronized cuts](#rebreaking-shaped-text) alone
overrun a period on every host. The dense table still lacks continuous
presentation evidence. The attended Studio drag, live accessibility
during motion, sustained power and memory and matched repetitions of
the full gate remain open.

##### Mac display deadline and resize delivery

January 1 UTC at `d9ebd194e`. The M2 Ultra Studio, now on macOS 27.4,
rendered and displayed at 5120 × 2880 backing and 120 Hz with automatic
clocks and ordinary desktop load. Use `mac-display.macos-arm64` with
`--interrupt-desktop`. Temporary fixture changes were removed.

**The link fixes two periods.** Extend the [AppKit control](../../../integration-tests/mac-host/Fixtures/MacHostFixtureApp/DisplayControl.swift)
to set the link's preferred latency per series, log the update's
deadline and delay its clear. Each series has 90 clears after two
seconds at rest. Medians are ms from the callback, in
`20270101T180832.828Z-408487356`.

| Clear starts after | Latency asked / read back | Submitted | Deadline | Target | Shown | A refresh late / timed | Callbacks skipped |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1.5 | 1 / 1 | 2.65 | 7.17 | 15.50 | 23.85 | 87 / 87 | 0 |
| 5 | 1 / 1 | 7.19 | 7.25 | 15.59 | 15.65 | 8 / 67 | 5 |
| 6 | 1 / 1 | 8.61 | 7.24 | 15.57 | 23.92 | 88 / 88 | 45 |
| 7 | 1 / 1 | 9.63 | 7.25 | 15.59 | 23.98 | 84 / 85 | 44 |
| 1.5 | 1 / 1 | 2.85 | 7.43 | 15.77 | 15.79 | 0 / 88 | 1 |
| 1.5 | 2 / 2 | 2.85 | 7.44 | 15.77 | 15.79 | 0 / 88 | 1 |
| 1.5 | 0.5 / 1 | 2.79 | 7.52 | 15.86 | 15.87 | 0 / 88 | 1 |
| 1.5 | 0 / 1 | 2.86 | 7.44 | 15.78 | 15.79 | 0 / 88 | 1 |

The callback comes about 0.9 ms after a refresh. Its deadline is the
next refresh and its target the one after. The link reads back 1 for
any smaller latency, and a running link set to 2 kept the same deadline
and target. A clear submitted at the deadline doubled 24 of 66 display
intervals. One submitted after it showed a refresh late every time and
lost every second callback. A frame that meets the deadline shows
8.4 ms after it, whenever it started. The table's submission takes
3.34 ms at the median and 4.60 ms at p99 from the callback, so the turn
idles for 2.5 to 4 ms before the deadline. Starting it later could
return at most that, against a missed refresh for every overrun. Keep
the link's own callback.

**An extra refresh after a rest.** The control's opening series again
stayed a refresh late for all 87 timed clears, as in the [backlog](#where-a-backlogged-scroll-waits).
Eight launches of `ApplicationSceneTests/scrollAfterIdle`
(`20270101T181126.751Z-2563006781`) had six with no late frame, one with
two and one whose first 134 timed frames of 716 were all late. In that
launch GPU start followed submission by 7.46 ms at p95 against 1.05 to
1.08 ms in the others. It recovered without a skipped turn. Nothing in
the host detects the state. [Leaving one turn unused](#mac-scroll-presentation-latency)
ends it.

**Clocks follow cadence.** Three launches of
`ApplicationSceneTests/resizeCost` (`20270101T181336.908Z-1329120451`)
ran the same 80 sizes of the 800 × 600 table at three spacings, then
fullscreen entry and exit. Ranges span the launches. Render time is the
median from entry to submission. The clock is process cycles over
process CPU time.

| Series | Instructions, billions | Clock, GHz | Performance-core cycles | Render, ms |
| --- | ---: | ---: | ---: | ---: |
| 50 ms apart | 6.96–6.97 | 1.74–1.76 | 99–100% | 5.72–5.79 |
| 25 ms apart | 7.00–7.08 | 2.51–2.55 | 98–99% | 4.30–4.37 |
| 16 ms apart | 6.76–6.81 | 2.94–2.98 | 98–99% | 3.42–3.52 |
| Fullscreen entry | 4.67–5.19 | 3.21–3.24 | 99% | 3.44–3.50 |
| Fullscreen exit | 5.09–5.19 | 3.02–3.08 | 99–100% | 3.56–3.58 |

The same instructions take 1.7 times as long when sizes arrive 50 ms
apart. The larger table at that spacing ran 67–69% of its cycles on
performance cores, where [repeats land on either side](#mac-core-placement).
Its 6.66 and 4.07 ms launches above used equal instructions and fit
that regime. Their core shares were not recorded. Judge the 4 ms goal
on the fullscreen series, which run at the display's rate. None of
2,474 resize submissions in these and the traced launches spent more
than 0.19 ms off the CPU. The [23 ms wait](#resize-delivery-follow-up)
did not recur.

**Resize frames on the display.** A drawable reports a time for 73–78
of 80 sizes spaced 50 ms apart, for 10–28 of 64–76 at the shorter
spacings and for one to three of each fullscreen transition. Record a
Metal System Trace over the same test instead
(`20270101T181527.745Z-1081482540`, `20270101T182440.286Z-180523878`).
These windows are composited. Match each `ca-client-present-request`
to the first `display-surface-swap` generated at least 4.1 ms later.
In the first trace that rule gave the drawable's own time within 10 µs
for 150 of the 151 timed sizes spaced 50 ms apart. At the transitions'
rate only one timed size tests it, and that one showed a refresh later.

| Transition, three launches | Sizes submitted | Refreshes spanned | Shown as their own image | New images one refresh apart | Two | Three or more | Request to display, ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Entry | 52 / 47 / 49 | 60 / 61 / 62 | 51 / 45 / 47 | 43 / 37 / 38 | 5 / 4 / 4 | 2 / 3 / 4 | 26.4 / 24.9 / 26.5 |
| Exit | 60 / 60 / 59 | 64 / 66 / 65 | 59 / 52 / 50 | 54 / 39 / 37 | 3 / 11 / 10 | 1 / 1 / 2 | 24.3 / 24.4 / 24.9 |

The dense table shows a new size on 74–92% of a transition's refreshes.
The longest interval between new images was 25 to 83 ms, the ends of
each transition included. The application's own requests were more than
one and a half refreshes apart nine and six times in the first launch.
Layout, publication, drawable acquisition and rendering run in series
for each size there. The [serial path](#serial-path-of-a-fullscreen-transition)
attributes those gaps.
A composited window shows a size three refreshes after its request. At
the slower spacings the median was 13.9 to 17.2 ms. The trace cannot
tell a stretched image from a sharp one, and no drag was attended.

##### Serial path of a fullscreen transition

**The chain has CPU to spare. It waits on AppKit and the window server,
and each size reaches the display four to five refreshes after AppKit
delivers it.** On January 1, 2027, temporary host-clock stamps marked
every stage of the Studio's transition chain in the Mac display lane:
AppKit's size, its hold behind the acquisition in flight, the UI turn,
publication, the render thread's reply, `nextDrawable`, rendering and
each pass of the main run loop. The dense table entered and left
fullscreen in eight launches (`20270101T184031.592Z-1726385547`,
`20270101T184916.181Z-740609351`). A Metal System Trace over the second
run's five launches supplied display swaps under the
[matching rule](#mac-display-deadline-and-resize-delivery), which the
transitions' rate barely tests. A Time Profiler recording of one more
launch (`20270101T184508.869Z-4118927202`) named the main thread's work.
The machine, display and load match that record. The stamps are not in
the tree.

**One size per refresh in steady motion.** AppKit's frame animation
delivers a size 0.6 ms after each refresh. A new size waits until the
acquisition in flight returns, so the UI turn for one size overlaps the
rendering of the size before. Medians over the five traced launches:

| Stage | Entry, ms | Exit, ms |
| --- | ---: | ---: |
| Size held behind the acquisition in flight | 2.0–2.4 | 0.05–0.9 |
| UI turn, layout through publication | 2.9–3.0 | 2.8–2.9 |
| Publication to the render thread | 0.2–0.8 | 0.06–0.07 |
| `nextDrawable` | 4.2–4.6 | 1.1–3.6 |
| Rendering through submission | 3.4–3.7 | 3.5–3.6 |
| Size to present request | 14.0–14.5 | 8.2–12.7 |
| Present request to display | 25.6–26.8 | 22.3–25.1 |
| Size to display | 41.0–41.1 | 32.8 |

In 375 ms of steady entry the profiler sampled the main thread 157
times at 1 ms: 128 in the UI turn and 28 in AppKit. The turn takes a
third of each refresh and rendering 3.5 ms on its own thread. During
entry `nextDrawable` returns about 3 ms after a refresh and sets the
pace. The layer holds three drawables, and a request takes three
refreshes to reach the display, so a swap probably has to release one
first. That cause is inferred.

**Where a refresh passes without a new size.** New images arrived one
refresh apart in 211 of 244 intervals on entry and 249 of 275 on exit.

| Where | Entry, 33 longer intervals | Exit, 26 longer intervals |
| --- | --- | --- |
| Start | 23 in the first 225 ms | 5, one per launch at 54–68 ms |
| Middle | 2 | 16 |
| End | 8 after 545 ms | 5, one per launch |

- **Entry start.** AppKit's fullscreen setup holds one pass of the main
  run loop for 31 to 79 ms with three size changes inside. In the
  profiled launch 15 of the 53 ms after the host requested the animation
  ran on the CPU, in fullscreen tiling and the first commit, and the
  thread waited for the rest. Passes of 12 to 52 ms follow for 150 ms,
  each holding at most two UI turns. In 14 of the 23 intervals the main
  thread took 4.7 to 24.1 ms to accept a returned drawable. In five more
  `nextDrawable` took 6.9 to 13.2 ms. Both threads wait at once, which
  points at the window server and is not proven.
- **Exit start.** The first sizes cost more: a UI turn of 3.4 to 5.3 ms
  and rendering of 5.1 to 7.5 ms.
- **Ends.** AppKit's completion pass lasts 12 to 24 ms on entry and 16
  to 42 ms on exit.
- **Exit middle.** Three intervals follow a `nextDrawable` of 12.7 to
  13.2 ms near 335 ms in three launches, and three a main thread held
  4.4 to 11.2 ms. Most of the other ten show no long stage.

**The request's place in the refresh decides the display.** Under the
matching rule a request made up to 5 ms after a refresh shows three
refreshes after it, and one made 6 ms or later shows four. Entry made
183 of its 248 requests 5 to 9 ms after a refresh, so its sizes show
five refreshes after AppKit delivered them. Exit made 126 of 291 before
5 ms, 56 in the next millisecond and 109 later. Its sizes show four
refreshes late at the median and five at the 90th percentile in three
launches of five. One to five of its 58 or 59 requests per launch were
replaced before display, against one to three on entry. Requests that
fall either side of that point probably account for the exit intervals
with no long stage.

**Decision.** Keep the chain's order. Its stages fit a refresh with
room, and the refreshes it misses wait on AppKit or the window server.
The open cost is the mismatch between an image and its window. The host
view scales its last image to the window's bounds. The window's frame
takes its own time to reach the display, which the trace does not show,
so the mismatch is smaller than the four or five refreshes of lag.
[Captures of the window](#transition-frames-presented-with-the-windows-transaction)
measure it. Measure presenting a transition's drawable inside the
Core Animation transaction that carries the window's frame, which is
what [`presentsWithTransaction`](https://developer.apple.com/documentation/quartzcore/cametallayer/presentswithtransaction)
exists for. Count the main thread's wait for rendering against the
removed mismatch.

##### Transition frames presented with the window's transaction

A prototype presented each transition drawable on the main thread,
inside the transaction that carries the window's frame. It removed the
scaling that captures show during entry and halved the time from a size
to its present request. It cost refreshes: layout and rendering now run
in series on the main thread's time, and their sum nearly fills a
120 Hz refresh for this table. The Mac host now presents every moving
size this way. **As built** below gives its figures.

**Method.** The Mac display lane ran the dense 1,920-label table on the
Studio at 5120 × 2880 and 120 Hz in the SDK build, six launches of each
mode in two alternating runs under ordinary desktop load. Work from
other checkouts on the Studio was not checked.

- **Prototype.** During a transition the layer presents with its
  transaction. After the scene takes a size, the geometry callback runs
  the UI turn, waits for the render thread's frame and presents the
  drawable before returning to AppKit. The render thread acquires the
  drawable as soon as it learns the size, while the UI lays out.
- **Captures.** During a second entry and exit the fixture captured the
  upper left of its own window through ScreenCaptureKit, 7 to 35 ms
  apart, and measured a corner mark that is 128 pixels square when its
  image shows unscaled. A capture is the window server's composition of
  the window. It is not the display.

| Six launches of each mode | Presented separately | Presented with the transaction |
|---|---:|---:|
| Entry captures with the mark scaled by more than a pixel | 95 of 235 | 7 of 172 |
| Largest error in the mark's width | 27% | 1.6% |
| Size to present request, entry | 14.1–14.3 ms | 6.9–7.1 ms |
| Size to present request, exit | 12.4–14.1 ms | 6.4–6.8 ms |
| Entry images one refresh apart | 266 of 297 | 208 of 277 |
| Exit images one refresh apart | 344 of 352 | 258 of 318 |
| Images presented per entry | 48–55 | 46–48 |
| Images presented per exit | 58–60 | 53–56 |
| Main thread busy per transition | 346–403 ms | 488–544 ms |

One launch presenting separately took 9.4 ms from size to request on
entry. The busy time is out of the 1.63 to 1.73 s marked around each
transition.

- **Scaling.** Presented separately, the mark's width was off by 0.8%
  at the median, 3.9 to 7.0% at the 90th percentile and 27% at most
  over the first 620 ms of entry. With the transaction its width stayed
  within two pixels. The seven captures it leaves show the mark 4 to
  34 pixels short in height alone. Captures like them occur in both
  modes and are unexplained.
- **Exit.** The captures come back empty from 126 to 557 ms after the
  exit starts in both modes, so nothing measures scaling during exit.
- **Where the refreshes go.** A main-thread pass that carries one size
  takes 7.0 to 8.7 ms at the median: 0.2 ms of AppKit before the size,
  3.1 to 3.2 ms of UI turn, 3.3 to 3.6 ms waiting for the frame and
  0.4 ms after it. 96 of 213 such passes on entry and 73 of 270 on exit
  outlast a refresh, and AppKit's animation then skips a step.
- **Early acquisition matters.** One launch that acquired the drawable
  only after publication waited 6.3 ms for the frame on entry and showed
  23 of 37 images one refresh apart.
- **At 60 Hz the cost does not appear.** Two launches of each mode on
  the M5 Air's own 2560 × 1664 display, on mains power, presented one
  image per refresh in both modes: 110 of 113 intervals separately and
  117 of 122 with the transaction. No pass that carries one size
  outlasted a refresh, at a median of 6.0 to 9.2 ms against 16.7 ms.
  Entry captures showed the mark scaled in 71 of 175 separately, by up
  to 9.4%, and in 1 of 145 with the transaction, in height alone. The
  Air's exit captures kept a mark more often. They showed it scaled in
  27 of 60 separately and 6 of 52 with the transaction, by up to 30% in
  both, so the transaction does not yet cover every exit frame or the
  capture misreads them.
- **Held sizes disappear.** Presented separately, 39 to 59 of each
  transition's sizes waited behind an acquisition in eleven of twelve
  transitions. With the transaction none did, because the main thread
  returns to AppKit only after presenting.

**As built.** While a window's size moves, the geometry callback lays
out, waits up to 100 ms for the frame and presents it before returning
to AppKit. The render thread acquires a drawable as soon as it learns a
size and answers every layout once. Three launches on the Studio by the
method above:

| Three launches as built | Entry | Exit |
|---|---:|---:|
| Sizes from AppKit per transition | 47–48 | 53–54 |
| Images presented per transition | 47–48 | 54–55 |
| Images one refresh apart | 103 of 140 | 133 of 160 |
| Size to present, median | 7.0–7.3 ms | 6.7–7.0 ms |
| Main thread waits for the frame, median | 3.6–3.7 ms | 3.5 ms |
| Longest wait for the frame | 16.9 ms | 12.4 ms |
| `nextDrawable`, median | 2.4–2.5 ms | 0.7–0.9 ms |
| Main thread busy per transition | 532–559 ms | 488–538 ms |

Every size AppKit delivered got a frame, and no layout was dropped. One
of 86 entry captures showed the mark scaled by more than a pixel, in
height alone, and its width stayed within 0.8%. Exit stays unjudged: 69
of 351 exit captures came back empty, and 2 of the 34 from the first
620 ms showed the mark scaled. The Mac display lane passes with its
dense resize, live resize, immersive and fullscreen checks.

**Stepped animation, tried and removed.** The host stepped the
fullscreen animation itself through an animated property of the window.
Each step laid out the size of its moment without waiting, and the
window took each frame's size together with its finished drawable.
Layout and rendering were meant to take a refresh each. Three launches
of each variant on the Studio:

| Variant | Images per entry | One refresh apart, entry | One refresh apart, exit |
|---|---:|---:|---:|
| Frame shown at the next step | 38–44 | 16–20 | 18–22 |
| Frame shown when it finishes | 41–44 | 22–26 | 27–33 |

Both kept the mark's width within 3.9% on entry. Both presented fewer
images than waiting does: 41 to 50 frames answered 50 to 58 layouts. In
a traced stretch of an exit the layer returned the next drawable 7 to
14 ms after it was asked. A finished frame there waits for the main
thread before it presents, and the layer's three drawables do not cover
that wait. The cause is inferred from the trace and was not isolated.

**Decision.** Present every moving size with its window's transaction,
the fullscreen animation included. An image that matches its window
outranks the refreshes it costs, and a size that AppKit dictates, in a
drag or a programmatic frame change, allows nothing else. The cost
follows the sum of the UI turn and rendering, 6.7 ms here, which leaves
1.6 ms of a refresh. Reordering the handoff does not recover it.
Shortening that sum does. On the Air at 60 Hz the prototype and separate
presentation looked alike to the person watching, the prototype possibly
smoother. Nobody has watched a transition on the Studio at 120 Hz.

##### Ordered commands during resize

On January 1 UTC, repeated the [resize cost replay](#resize-render-cost-profile)
in the deployed Linux lane on the i9-13900KF and RTX 4090, NVIDIA
620.85.02 with .29, automatic clocks and ordinary desktop load. This
is the CPU work of rendering a published scene to a dma-buf. It excludes
UI publication, target allocation by the fixture and physical delivery.

| Version | Changing target, M instructions | Planning | Composition | Draw construction | Fixed target, M instructions |
| --- | ---: | ---: | ---: | ---: | ---: |
| `4a46dabc2` | 65.14 | 28.55 | 10.95 | 8.30 | 88.09 |
| Frame-local paint history | 59.01 | 25.26 | 8.78 | 7.75 | 79.53 |
| Also reuse the placement index and write ordered drawings directly | 55.15 | 21.41 | 8.78 | 7.75 | 79.20 |

The changing target took 15.3% fewer render instructions and 25.0%
fewer planning instructions. The fixed target took 10.1% fewer render
instructions. It normally patches the plan, so it saw little benefit
from changing how the initial index is built. Neither result establishes
a latency gain.

The previous texture command held optional damage with an array of
earlier paints. Even with no local damage, the changing replay called
the Swift copy and destroy helpers for `PlanOp` 18,182 and 15,362 times
per step. Both calls disappeared after moving that history into the
frame's resource summary. Plain copies remain. With a unique appearance
per layer, the retained plan now uses the walk's index and writes
drawings straight into its pages. Repeated appearances keep the ordinary
dictionary comparison.

Keep the bounded command pages. Building the repair index took 2.66 M
instructions of the final 55.15 M. In the walk, joining the layer took
3.46 M and direct calls to block copies took another 2.55 M. Check the
walk's reads before changing page storage. The 35–40 M target remains open.

**Repeat.** Run `collider test deployed-gpu-drm.linux-x86_64 --filter gpuDRM_resizeRender`.
The builds above were `20270101T041101.147Z-2271100712`,
`20270101T041650.433Z-2953626588` and `20270101T042139.237Z-2260137865`.
Use the same Callgrind 3.27.1 procedure as the original replay, this
time without cache simulation. Use the exact symbol for
`TablePixels.measured` for both triggers. Local profiles in
`.nucleus/profiles/resize-render/` are `callgrind.out.3310800`,
`callgrind.out.3316366` and `callgrind.out.3325309` with suffixes
`.1` (fixed) and `.2` (changing). Confirm zero and 80 calls to
`attachOutputGeometry` respectively. Divide inclusive instructions in
`LinuxRenderer.render` less `RenderCore.pollCompletedSubmissionSerial`
by 80. Read `CompiledView.plan`, the outer `FrameComposition` initializer
and `FrameDraws.draw` separately. Each variant warms ten steps and
checks for no new paragraphs, glyph misses or repaints.

**Correctness.** Linux run `20270101T042138.050Z-1720934493` passed 449
planning, execution and renderer tests. Check that a paint replacement
after a partial repaint discards the earlier history, visits and copies
zero geometry, and leaves the old frame intact. Check the second use of
a shared painting when repair skips the first and when culling removes
it. Repeated roots keep separate order numbers. Compare clipped geometry,
patches and damage with fresh plans. The `GPUViewTests` filter passed on
Metal on the Studio in `20270101T042143.027Z-2091907296` and on deployed
Vulkan in `20270101T042642.450Z-343907405`. This includes fresh pixel
comparisons at 1×, 1.5× and 2× for resize and sparse table changes.

**Display controls.** On January 1 UTC we ran `aTableChanges`,
`mutationToPresentation` and `scrollAfterIdle` on the Linux seat and
the Mac display, adding `denseResize` on Mac. One launch per control,
fixed 120 Hz on both hosts, ordinary
desktop load with automatic clocks. Linux used the 4090 for rendering
and scanout at 3840 × 2160 on HDMI-A-2 with the powersave governor and
performance preference. The Studio used the M2 Ultra at 5120 × 2880.
For the 250 ordinary table edits, both showed and retired all 250
submissions with no full rebuilds, glyph misses or discards.

| Run | Callback to submit median / p99 ms | Callback to presentation median ms | Maximum interval ms | Timing source |
| --- | ---: | ---: | ---: | --- |
| Linux `20270101T042546.076Z-2481632321` | 2.57 / 3.62 | 9.52 | 8.33 | Estimate |
| Studio `20270101T042518.377Z-342594087` | 3.26 / 5.62 | 15.85 | 8.33 | Drawable |

Each host showed all 360 submissions of each of the five edit controls.
The Studio's plain edit had one 16.67 ms interval. Linux reported 720
scroll presentations and estimated 9.94 ms to the first after idle. The
Studio timed 718 of 720 scroll submissions. Its first timestamp was
39.82 ms after resume, leaving the first edit's latency unknown. The
Studio's dense resize recorded 12 samples with intermediate images,
27 layouts, aligned final corners and no dark or missing samples.
These measurements do not time
submission of the intermediate sizes. The 4 ms resize goal, energy and
an Air repeat remain open. The Air was offline. All three Linux session
handoffs returned without a flip timeout or empty dequeue warning.

##### Linux frame wake and main turn

A frame callback reaches the application's edit through four thread
wakeups, and none of them waits behind another thread. The main thread's
own turn is the pressure: it runs 6.1 ms of each 8.33 ms period, and
accessibility publication after the frame takes most of it.

**Method.** `aTableChanges` ran 250 steps on the seat lane under a
Perfetto system trace with scheduler, idle and vblank events. Run
`20270101T023453.764Z-1602292090` carried application markers. Run
`20270101T024116.680Z-972875693` recorded kernel events only and confirms
the markers cost nothing that matters. Run
`20270101T024744.653Z-3320919065` sampled call stacks at 1 kHz: read its
proportions, not its times. The workstation ran 3840 × 2160 at 120 Hz
on the RTX 4090 with `intel_pstate` powersave and the performance
preference. Chrome was active throughout. All three runs passed.

**Wake path.** The compositor wakes the Wayland connection thread, which
stamps the callback and wakes the render thread. The render thread
computes the target and posts a main-actor job. That job signals the
render-wake descriptor. A reactor thread sees it and resumes the main
turn, which runs the edit.

| Wakeup, kernel-only run | Median wait µs | p90 µs |
| --- | ---: | ---: |
| Compositor to connection thread | 1.8 | 8.5 |
| Connection thread to render thread | 10.9 | 75.1 |
| Render thread to main-actor job | 79.7 | 103.6 |
| Main-actor job to reactor thread | 65.6 | 123.9 |
| Reactor thread to main turn | 51.2 | 81.8 |

The waits sum to 210 µs at the median and 406 µs at most. The threads
between them run 100 µs. From the compositor's wake to the main turn
took 282 µs at the median without markers and 289 µs with them. With
markers it took 472 µs at p99 and 686 µs at most, and publication began
145 µs into the turn. No marked frame waited longer than 0.78 ms before
publication.

Every wait is an idle processor leaving its idle state. Of 503 main
thread wakeups, 498 landed on an idle processor and waited 68 µs at the
median. All 250 reactor wakeups did, on efficiency cores, and waited
64 µs. The five that landed on an occupied processor waited at most
33 µs. Nothing here calls for a priority, clock or pacing change.

**Main turn.** The turn that serves a frame ran 6.13 ms at the median,
8.20 ms at p99 and 9.38 ms at most without markers. With markers:

| Part of the turn | Median ms | p99 ms |
| --- | ---: | ---: |
| Turn start to publication | 0.15 | 0.24 |
| UI publication | 0.74 | 1.15 |
| Publication end to accessibility tree | 0.49 | 0.78 |
| Accessibility tree publication | 3.44 | 4.43 |
| After the tree, to the end of the turn | 1.48 | 2.20 |
| Whole turn | 6.27 | 8.16 |

The sampled run attributes 69.1% of 1,587 main-thread samples to
`AtSPIBridge.publish`, 10.6% to the scene's frame and 4.9% to queueing
the render. Inside the bridge, the tree's publication takes 48.6% of all
samples, applying the export model 10.3% and emitting D-Bus signals
9.7%. Dictionary merges take 22.1%. The bridge publishes and emits after
every frame without asking whether anything listens. Each step changes
120 to 360 of 1,920 labels.

The next callback arrives 8.33 ms after the last, and its delivery is a
main-actor job. A turn past about 8.0 ms therefore holds it. Three of
250 marked frames found the earlier turn still running, and the longest
held 0.67 ms. The earlier 2.61 to 3.30 ms pre-edit intervals did not
recur in these runs. An overrunning turn is the only mechanism found
that produces them.

**The missed frame.** The marked run showed one two-refresh gap, at
frame 12. Seven Chrome pool threads ran 6 to 9 ms each from about 3 ms
before its callback, five of them on performance cores. The render
thread ran on an efficiency core for 4.29 ms against a 1.30 ms median.
The main thread stayed on a performance core and still took 1.56 ms to
publish and 5.78 ms for the accessibility tree. The frame was submitted 7.60 ms after its
callback and the next callback came 16.0 ms after it. Frame 13 was
submitted at 6.14 ms and kept its refresh. Across the run the render
thread used an efficiency core in 20 frames. In the 14 it spent wholly
there it took 2.09 ms at the median. The kernel-only run showed no gap.
The sampled run showed one, unexamined.

**What the trace justified.** Accessibility publication accounted for
roughly 5 ms per turn by sample share. The [retained and live checks](../../architecture/system-architecture-qualification.md#accessibility-construction-follow-up)
isolate the shared tree cost and show that clients can read and receive
signals with zero registry subscriptions. The [follow-up](#incremental-accessibility-on-the-linux-display)
tested incremental publication and direct signaling separately. The main-actor
job and its two wakeups cost about 0.2 ms a frame and carry no frame work.
Leave core placement alone.

Processor frequency is unmeasured: this driver emits no frequency
events. The slowdown of the main thread on a performance core during
the Chrome burst is unexplained. Whether an assistive technology was
registered during the runs is unrecorded.

**Repeat.** Run `collider test session-seat.linux-x86_64 --filter
aTableChanges --trace --interrupt-desktop`, adding
`--trace-markers=false` for the kernel-only control and `--trace-stacks`
for attribution. Take the fixture's start and end stamps from its
`Scene table` line. Treat a compositor wake of the connection thread
that follows at least 1 ms of quiet and falls 6.5 ms or more after a
vblank event as the callback. Walk `thread_state` wakers back from each
main turn.

##### Incremental accessibility on the Linux display

Keep incremental publication and the existing clock wake. Main-thread
CPU per step fell 44%. The slowest updates can still span two periods.
The tree finished before the next callback in all 250 samples. Three
callbacks overlapped the remaining export by up to 0.289 ms. Investigate
event cost again if that overlap repeatedly limits delivery with a real
client. Keep the [direct client contract](accessibility-architecture.md#current-linux-implementation).

Replayed the [table trace](#linux-frame-wake-and-main-turn) on the
i9-13900KF, RTX 4090 rendering and scanout, NVIDIA 620.85.02, HDMI-A-2
3840 × 2160 fixed 120 Hz. CPU powersave with performance preference,
ordinary desktop load. Each row is one launch. The two new runs queried
`GetRegisteredEvents` on the fixture session bus before motion. Both
returned zero. Warm fixture RSS was 329,236 and 328,696 KiB respectively.
Historical listener state and RSS are unknown. The temporary probe read
the fixture's process status before the measured interval.

| Trace directory under `.nucleus/traces/` | Main turn median / p99 ms | Main CPU ms per step | Tree median ms | Wake to UI median / p99 ms |
| --- | ---: | ---: | ---: | ---: |
| Prior `20270101T023453.680Z` | 6.301 / 8.134 | 6.086 | 3.436 | 0.425 / 0.672 |
| Incremental `20270101T032714.360Z` | 3.487 / 8.035 | 3.397 | 0.901 | 0.369 / 1.089 |
| Direct wake experiment `20270101T033024.831Z` | 3.453 / 8.805 | 3.334 | 0.870 | 0.409 / 0.953 |

Run `20270101T032714.458Z-3016275314` measured 2.168 ms for the bridge at
the median. The tree took 0.901 ms, projection 0.682 ms, delivery 0.568 ms
and the residual including scene combination 0.010 ms. Compute the
residual within each turn before taking medians. For 120, 240 or 360
changed labels the tree visited 123, 243 or 363 entries and the service
generated 240, 480 or 720 events. UI publication including the edit
took 0.698 ms against 0.735 ms previously. The [retained checks](../../architecture/system-architecture-qualification.md#accessibility-construction-follow-up)
separate mutation, unchanged state and inherited movement.

Run `20270101T033024.928Z-3089520191` signaled the render descriptor on
an awaited due reply and consumed its clock on the main actor. Both new
runs showed 250 of 250 table updates with no rebuilds or discards.
Estimated visible intervals were 8.33 ms median and 16.67 ms maximum
in each. Callback to estimated visible time was 9.84 and 10.00 ms at the
median. The direct wake added coordination without a clear delivery gain.
Keep it out of the host. Neither run supplies measured scanout timestamps.

Run `20270101T032809.947Z-1546724944` passed `mutationToPresentation` and
`scrollAfterIdle` on the same seat. Small, large, row, plain and motion
each presented 360 steps. Scroll presented 720 after idle. All six
reported zero missed deadlines and one unchanged frame. Scroll's first
edit reached estimated presentation in 9.39 ms.

All three launches showed a [three-second NVIDIA flip timeout](../../desktop/compositor/compositor-hardware-qualification.md#timeout-entering-a-test-session-on-2027-01-01-utc)
during display handoff before the client started. The frame checks
exclude that interval. The linked handoff investigation covers the
subsequent fix and retest.

**Repeat with Perfetto.** Load `test.session-seat.linux-x86_64.pftrace`
from each directory. Select the final 250 edits preceding the terminal
rest, checking the interval against the fixture stamps. Approximate a
turn by the first main-thread run after sleep before UI publication
through the first sleep after the tree. Count a shared interval once
(249 intervals on the direct path). This reanalysis applies one rule to
all three runs. Use the last compositor wake after 1 ms of quiet before
each publication as a callback proxy. Its association is inferred.
Sum main-thread running time in the measured span for CPU per step.

```sql
INCLUDE PERFETTO MODULE slices.with_context;
CREATE PERFETTO TABLE turns AS
WITH app AS (
  SELECT utid,ts,dur,name FROM thread_slice
  WHERE process_name GLOB '*/LinuxHostFixtureApp'
), frames AS (
  SELECT utid,ts,lead(ts) OVER (ORDER BY ts) nxt FROM app
  WHERE name='nucleus.window_scene.publish' ORDER BY ts DESC LIMIT 250 OFFSET 1
), bounds AS (
  SELECT m.utid,m.ts,a.ts ats,a.dur adur,
    (SELECT max(ts+dur) FROM thread_state s
     WHERE s.utid=m.utid AND s.state='S' AND s.ts+s.dur<=m.ts) wake,
    (SELECT min(ts) FROM thread_state s
     WHERE s.utid=m.utid AND s.state='S' AND s.ts>=a.ts+a.dur) finish
  FROM frames m JOIN app a USING(utid)
  WHERE a.name='nucleus.accessibility.publish' AND a.ts BETWEEN m.ts AND m.nxt-1
)
SELECT *, (SELECT min(t.ts) FROM thread_state t
  WHERE t.utid=b.utid AND t.state='Running' AND t.ts>=b.wake) start FROM bounds b;
CREATE PERFETTO TABLE wakes AS
WITH w AS (
  SELECT s.ts,lag(s.ts) OVER(PARTITION BY s.utid ORDER BY s.ts) prior
  FROM thread_state s JOIN thread t USING(utid) JOIN process p ON p.upid=t.upid
    JOIN thread source ON source.utid=s.waker_utid
  WHERE p.name GLOB '*/LinuxHostFixtureApp' AND source.name='NucleusComposit'
)
SELECT ts FROM w WHERE ts-prior>1e6;
with spans as (
  select distinct start, finish from turns
)
select count(*) windows, percentile((finish-start)/1e6,50) p50,
  percentile((finish-start)/1e6,99) p99 from spans;
with steps as (
  select ts, (select max(c.ts) from wakes c where c.ts<a.ts) cb,
    lag(finish) over(order by ts) prev_sleep,
    lag(ats+adur) over(order by ts) prev_tree,
    (select max(s.ts+s.dur) from thread_slice s where s.name='nucleus.atspi.publish'
      and s.utid=a.utid and s.ts<a.ts) prev_export
  from turns a
)
select percentile((ts-cb)/1e6,50) to_ui, percentile((ts-cb)/1e6,99) to_ui99,
  sum(cb<prev_sleep) overlaps, sum(cb<prev_tree) tree_busy, sum(cb<prev_export) export_busy,
  max(max(prev_export-cb,0))/1e6 max_hold from steps;
SELECT name, count(*), percentile(dur/1e6,50), percentile(dur/1e6,99)
FROM thread_slice WHERE utid=(SELECT utid FROM turns LIMIT 1)
  AND ts BETWEEN (SELECT min(start) FROM turns) AND (SELECT max(finish) FROM turns)
  AND (name GLOB 'nucleus.atspi.*' OR name='nucleus.accessibility.publish')
GROUP BY name;
```

## Layout performance

Use the [Linux scorecard](#linux-scorecard) and [frozen budgets](#swift-solver-targets)
as regression controls for native layout and the NitroUI provider.
The optimization effort closed after the view lifetime changes at
`f96262755`. The former targets of 30/36 same-view leads and a lead on
every live operation were unmet and retired. Dedicated numerical tuning
and a final cross-host benchmark pass were deferred. The separate
[Swift display check](#mutation-to-presentation) measures the application path.

Reopen optimization when a repeated regression, a missed budget or a
profile of an application interaction identifies a layout cost. Reproduce
it with the [controls](#run-the-controls) and use the [gap review](#competitive-gap-review)
to test the proposed change through delivery.

### Linux scorecard

Linux x86_64, Swift 6.4.4, CPU 6. All three pairs
use [root retirement](#view-construction-and-retirement-on-linux).
Each triple gives wins / losses / unresolved against all applicable
controls. A repeated win requires the same operation to win twice.

| Comparison | First | Repeat | Repeated wins |
| --- | ---: | ---: | ---: |
| Live common | 22 / 7 / 7 | 21 / 6 / 9 | 21/36 |
| Live grid | 6 / 0 / 0 | 6 / 0 / 0 | 6/6 |
| Same views common | 28 / 0 / 8 | 27 / 0 / 9 | 26/36 |
| Same views grid | 4 / 0 / 2 | 4 / 0 / 2 | 4/6 |
| Solver common | 27 / 2 / 4 | 24 / 2 / 7 | 24/33 |
| Solver grid | 6 / 0 / 0 | 6 / 0 / 0 | 6/6 |

On the [same views](#same-view-breakdown), all three mounts won twice.
In the solver alone (`370f5526154e` / `ee279b80b375`), cold mount took
1.78 / 1.72 ms against 1.32 / 1.20 ms for unrounded Taffy. The
clean bar lost twice at 45 ns against 26 ns for Starlight. Three
limits edits won once. Clean wrap stayed unresolved.

The median live p50 ratio to the fastest reference on each common
operation is 0.552× / 0.553×. Live common wins
against individual providers were 25 / 25 versus unrounded Taffy, 26 / 26
versus Taffy 1×, 24 / 25 versus Starlight and 30 / 30 versus Yoga. A loss against any
provider counts as a combined loss. Otherwise a single unresolved pair
prevents a win. Exclude diagnostic rows. Grid compares both Taffy modes.
Starlight and Yoga have no ranked grid support at these pins.

The six live mounts and removals still lost twice. Percentage resize
lost once at 992 ns against 757 ns for unrounded Taffy, then was
unresolved at 808 ns against 755 ns. The first edit among four siblings
lost its repeated lead. Its p50 stayed at 556 / 553 ns, previously
556 / 561 ns. Paired savings of 173–194 and 176–196 ns fell short of
the 194 and 210 ns thresholds. No other repeated live lead changed.

The [frozen budgets](#swift-solver-targets) cover 38 operations.
All 38 passed both percentiles twice on Linux. The corresponding macOS
performance comparison on this revision remains unmeasured. Report it
separately from macOS behavior tests and physical presentation timing.

Use the [timing boundaries](#timing-boundaries). Charge allocation and
rule compilation to mount, eager updates to edits and cleanup to removal.
Live `native` includes real views. The reference drivers deliver to
retained frame storage. Report that difference with the score. Keep
the [solver comparison](#solver-comparison-inside-nucleusui) and the
[same-view comparison](#reference-engines-on-the-same-views) separate
from the live ranking and the frozen budgets. Keep the ten NitroUI
operations, cold launches, clean passes and first versus sustained
edits distinct. Judge each operation on each host independently.

### Execution cost checks

Compare against the [original integration](#integrated-qualification-on-linux)
and the [retained engine baseline](#retained-engine-baseline).
Use the same fixture inputs, engine pins, timing boundaries, CPU affinity
and paired decision rule. Record any changed build policy or adapter
and repeat its baseline before attributing a difference to NucleusUI.

| Linux measure | Original integration | Retained engine | At close |
| --- | ---: | ---: | ---: |
| Same views, common | 10/36 | 18/36 | 26/36 |
| Solver only, common | 3/33 | 12/33 | 24/33 |
| Live against retained frames, common | 2/36 | 4/36 | 21/36 |
| Live against retained frames, grid | 1/6 | 1/6 | 6/6 |
| Original live budgets | 28/38 | 37/38 | 38/38 |

Construction dominated [all three live mounts](#view-construction-and-retirement-on-linux).
If it limits an application, separate style assignment and registration
from attachment. Compare reserving space once for a known subtree with
incremental growth. Check arbitrary insertion, queries during construction,
surviving branches, peak memory and synchronous teardown. Retain the
[nested stretch controls](#live-view-workloads) at 16 and 64 levels.

For a measured numerical bottleneck, first estimate the whole-operation
effect of removing that calculation. Only test specialization where the
estimate exceeds noise. Include packing and synchronization in timings,
preserve precision and callback order, and check small inputs and tails.
Keep view access, measurement callbacks and publication on the main actor.

Keep the [earlier results](#earlier-layout-results-on-linux) and the
closing comparison fixed. Record new findings with their tests. Keep
exported reports local and reproduce them at the measured revision.
The reports depend on the checked-in frozen targets. Never overwrite them.

### Retained engine baseline

The retained engine is the control for the cumulative gain from
[replacing the solver](#solver-core) and reducing view costs.

The Linux reference pair is `entrypath78` and `entrypath78b`, with
`entrypath78v` and `entrypath78w` for identical views. Phase numbers
in those measurements refer to the completed retained computation work.

### Ordered delivery baseline

In the first redesign pair (`rd1a`, `rd1b`), first of 256 improved from
44.41 / 44.48 to 30.32 / 30.31 µs and wrap resize from 42.82 / 42.81 to
29.32 / 29.27 µs. The [cursor](../../../frameworks/ui/Sources/NucleusUI/UIContext.swift)
selects one parent per range. [Frame writes](../../../frameworks/ui/Sources/NucleusUI/View.swift)
skip empty action policy updates and isolate explicit sizing from
arrangement. Keep [ordered callback and publication checks](#frame-delivery-attribution).
The pair won 4/36 live common, 2/6 live grid, 18/36 same-view common
and 12/33 solver common. Only cold first edit missed a frozen budget.

### View lifetime baseline

View storage and lifetime (`rd23a`, `rd23b`) reduced all six mount and
removal medians twice. The 5,461-view cycle fell from 19.86 / 19.84 ms
to 17.40 / 17.37 ms, the 341-view cycle from 1,039 / 1,040 to 906 / 908 µs
and the feed cycle from 619 / 620 to 554 / 553 µs. Add mount, first edit
and removal within each cycle before taking the median. Cold mount
allocations fell from 17,639 to 14,902. Same-view wins rose to 19/36
common and 4/6 grid. Keep [construction and retirement checks](#view-construction-and-retirement-on-linux).

### Static programs

On Linux the ranked lanes build the Swift drivers in the `deployed`
configuration, the one the [desktop ships in](../../collider/collider-build-qualification.md#static-programs-and-the-swift-runtime):
one image with a static Swift runtime, optimized across modules. Runs
before `st120a` used shared release libraries, so compare them with later
ones only as a change of build. macOS ranks the release build.

Both runs (`st120a` / `st120b`) used CPU 6, and no other build overlapped
either. Live and same-view time fell by 37% in the geometric mean over
ranked operations, and solver time by about 25%. Reference engines are
separate processes and held still on the live and solver rows. On the
same views they drive the static views too, and gained with them.

| Live operation | Shared p50 µs | Static p50 µs | Static p99 µs | Fastest p50 µs |
| --- | ---: | ---: | ---: | ---: |
| Cold mount | 10,847 / 10,733 | 7,770 / 7,848 | 9,187 / 9,164 | 2,806 |
| Cold first edit | 8.18 / 8.07 | 5.92 / 6.22 | 20.21 / 16.26 | 17.31 |
| Cold removal | 1,673 / 1,664 | 1,074 / 1,077 | 1,277 / 1,375 | 158 |
| 341 mount | 494 / 492 | 317 / 317 | 343 / 375 | 92 |
| 341 resize | 40.42 / 40.28 | 29.97 / 30.16 | 33.12 / 40.14 | 44.55 |
| First of 256 | 23.75 / 23.84 | 13.51 / 13.05 | 15.47 / 15.41 | 17.94 |
| Full feed | 75.42 / 75.18 | 53.69 / 53.62 | 57.92 / 60.47 | 49.06 |
| Single feed row | 4.71 / 4.68 | 3.01 / 3.01 | 3.23 / 3.69 | 4.93 |
| Limits grow | 1.96 / 1.94 | 1.08 / 1.08 | 1.41 / 1.42 | 0.57 |
| Percentage resize | 2.48 / 2.48 | 1.46 / 1.47 | 1.93 / 1.93 | 0.76 |
| Bar reorder | 7.49 / 7.49 | 5.00 / 4.99 | 6.22 / 5.72 | 3.79 |
| Wrap leaf | 25.21 / 25.27 | 14.66 / 14.41 | 16.59 / 16.70 | 18.54 |

### Edits and frame delivery

Both runs (`vw140a` / `vw140b`) used CPU 6, and no other build overlapped
either. Since the static pair, live time fell by a further 41% in the
geometric mean over ranked common operations and solver time by 25%.

| Live operation | Static p50 µs | p50 µs | p99 µs | Fastest p50 µs |
| --- | ---: | ---: | ---: | ---: |
| Cold mount | 7,770 / 7,848 | 4,000 / 4,017 | 4,273 / 4,390 | 2,771 |
| Cold first edit | 5.92 / 6.22 | 3.74 / 3.89 | 6.53 / 5.74 | 16.56 |
| Cold removal | 1,074 / 1,077 | 841 / 841 | 898 / 911 | 157 |
| 341 mount | 317 / 317 | 147 / 148 | 168 / 162 | 92 |
| 341 removal | 66.4 / 66.6 | 50.8 / 50.8 | 69.8 / 54.5 | 2.5 |
| Feed mount | 187 / 187 | 87.0 / 87.1 | 106 / 108 | 66.6 |
| Feed removal | 39.6 / 39.8 | 29.4 / 29.5 | 33.5 / 32.9 | 1.6 |
| Full feed | 53.69 / 53.62 | 25.98 / 25.94 | 31.03 / 28.76 | 48.80 |
| Limits grow | 1.08 / 1.08 | 0.54 / 0.54 | 0.72 / 0.71 | 0.57 |
| Percentage resize | 1.46 / 1.47 | 0.72 / 0.72 | 0.95 / 0.95 | 0.76 |
| First of four | 0.90 / 0.90 | 0.52 / 0.52 | 0.70 / 0.70 | 0.74 |
| Bar reorder | 5.00 / 4.99 | 2.17 / 2.16 | 3.23 / 2.85 | 3.77 |
| Recycle front | 3.16 / 3.16 | 1.30 / 1.30 | 1.72 / 1.75 | 2.77 |

The six live losses are the three mounts and the three removals. The
limits and percentage resize are within noise of the fastest engine, and
the other unresolved rows are clean passes of about 40 ns. On the same
views, removals are unresolved because the reference engines drive those
views and gain from every improvement to them: 341 removal lost one run,
54.4 to 51.6 µs. In the solver, cold mount and the clean bar lose twice.

The gains came from work outside the solver. Record these rules:

- An edit stops at the first ancestor already marked. A child knows its
  position, so a parent needs no dictionary to name it.
- The tree stays at one address and is lent to view code. Moving it
  copied all of it twice around each callback.
- Layout borrows views where it only visits them.
- A property pays a runtime exclusivity check when some access to it can
  enclose another. Edit children outside their property and keep a
  plain flag beside a collection that is nearly always empty. Inspect
  the optimized program for `swift_beginAccess` after changing either.
- State that few views have lives in one object a view makes on first
  use. A View falls from 960 to 624 bytes, which took 10% to 15% from
  every mount and removal. Add a field to the View itself only when most
  views set it.

Removal releases each View's storage one object at a time, while the
reference engines free flat arrays. The Swift runtime also checks the
executor for every isolated `deinit`, and allocates 8 bytes when the
caller holds a task-local value. Measure these costs separately before
changing how a subtree owns storage.

### Solver core comparison

These runs accepted the solver core over shared release libraries. Linux
x86_64, Swift 6.4.4, CPU 6. Compare the previous solver
(`rd90a` / `rd90b`) with the [solver core](#solver-core) that replaced it
(`rd110a` / `rd110c`). Median p50 over 42 ranked operations fell on every
row. The median reduction on common and grid rows was 24% and 42% live
and 28% and 48% in the solver. No repeated live or same-view lead was
lost. Run `rd110b` overlapped another checkout's build, which raised its
tails, and was discarded. One other build ran for nine seconds during
`rd110c`.

| Live operation | Prior p50 µs | Current p50 µs | Current p99 µs |
| --- | ---: | ---: | ---: |
| Cold mount | 13,498 / 13,528 | 10,847 / 10,733 | 11,262 / 11,331 |
| Cold first edit | 14.63 / 14.76 | 8.18 / 8.07 | 11.46 / 16.18 |
| Cold removal | 1,912 / 1,913 | 1,673 / 1,664 | 1,749 / 1,746 |
| 341 mount | 677 / 678 | 494 / 492 | 653 / 527 |
| 341 leaf | 3.44 / 3.43 | 2.87 / 2.85 | 3.86 / 3.25 |
| 341 resize | 65.82 / 65.64 | 40.42 / 40.28 | 44.82 / 42.94 |
| First of 256 | 27.57 / 27.56 | 23.75 / 23.84 | 26.86 / 26.78 |
| Full feed | 159.49 / 159.82 | 75.42 / 75.18 | 88.06 / 95.27 |
| Single feed row | 8.80 / 8.82 | 4.71 / 4.68 | 5.68 / 5.37 |
| Limits grow | 2.92 / 2.92 | 1.96 / 1.94 | 2.54 / 2.53 |
| Percentage resize | 4.22 / 4.23 | 2.48 / 2.48 | 3.19 / 3.26 |
| Bar reorder | 9.26 / 9.27 | 7.49 / 7.49 | 8.84 / 9.16 |
| Track resize | 50.07 / 50.32 | 21.99 / 21.99 | 24.86 / 24.74 |

Adding mount, first edit and removal within each cycle reduced p50 from
15.43 / 15.46 to 12.53 / 12.41 ms on cold, 803 / 801 to 602 / 601 µs on
341 views and 495 / 496 to 354 / 353 µs on feed. Cold mount makes 10,732
allocations, previously 14,902, and holds 10.1 MB, 11% more. Other
fixtures hold the same or less. Residual heap after removal is 31 KB.

Cold first edit still misses both its 7.409 and 8.942 µs targets. It is
the only budget missed in either run.

#### Structural review

The solver is now level with the fastest reference at the median:
1.013× / 1.004×, previously 1.424× / 1.423×. These gaps remain.

| Solver gap | NucleusUI µs | Fastest µs |
| --- | ---: | ---: |
| Limits grow | 1.01 | 0.55 |
| Percentage resize | 1.16 | 0.73 |
| First and last of four | 0.85, 0.82 | 0.72, 0.71 |
| Bar detach | 4.15 | 3.70 |
| Feed mount | 54.7 | 46.3 |
| 341 mount | 96.6 | 71.8 |
| Cold mount | 2,622 | 1,249 |

The [candidate](#solver-core) resized the same limits in 0.41 µs on plain
objects. The difference includes reading real views, scheduling and the
remaining layout rules, and has not been attributed further.

Outside the solver, three quarters of cold mount constructs and attaches
views, and half of a small edit follows placement. Live rows charge
NucleusUI for real views where references write retained frames. On the same
views the median common ratio is 0.561× / 0.564×. Removing the 341-view
tree is the only such row with layout work that loses twice. Cold
removal and the 341 mount stay unresolved, and the feed mount and
removal changed class between runs.

#### Supplemental workloads

Median native total per non-warmup launch in µs including teardown.

| Workload | Prior pair | Current pair |
| --- | ---: | ---: |
| nested-stretch-4 | 4193 / 4192 | 1879 / 1858 |
| nested-wrap-4 | 3419 / 3409 | 1411 / 1403 |
| nested-grid-4 | 3942 / 3949 | 1765 / 1751 |
| nested-stretch-16 | 11449 / 11422 | 6369 / 6337 |
| nested-wrap-16 | 13891 / 13876 | 5685 / 5682 |
| nested-grid-16 | 14105 / 14048 | 7185 / 7209 |
| nested-stretch-64 | 60387 / 60463 | 46873 / 47392 |
| deferred-shrink | 21914 / 21958 | 11698 / 11689 |
| freeze-16 | 4083 / 4087 | 2213 / 2203 |
| freeze-64 | 13866 / 13815 | 8345 / 8280 |
| freeze-256 | 52430 / 52626 | 43896 / 43525 |
| occupancy-32 | 766 / 765 | 351 / 351 |
| occupancy-128 | 785 / 778 | 363 / 368 |
| occupancy-1024 | 602 / 599 | 301 / 314 |
| content-rows | 30236 / 30215 | 13632 / 13577 |
| inbox | 41638 / 41644 | 13453 / 13392 |
| drag-wrap | 3511 / 3519 | 1004 / 989 |
| drag-limits | 637 / 635 | 470 / 467 |
| drag-percentages | 985 / 989 | 678 / 678 |
| local-wrap | 7504 / 7503 | 5878 / 5877 |

Two operations inside these totals became slower. Changing one cap in
`freeze-256` went from 152 to 230 µs, and an intrinsic edit under 64
nested stretched containers from 14.6 to about 20. Both totals still
fell. Reopen either if an application shows the pattern.

Each run matched its planned keys. Direct, Chromium and shaping records
match. The diagnostic replay passes, and all 32 clean steps skip the
solver, writes and hooks. UI, application, embedder, shell, SDK consumer,
browser and Android host checks pass, as do the UI, application and Metal
suites on macOS.

#### Implementation comparison on Linux

These diagnostic runs compare implementations and never enter the
scorecard. Each engine replayed one trace on CPU 6 with an i9-13900KF,
Swift 6.4.4 and Taffy 0.17.0, beside ordinary desktop activity. Values are
medians of pooled edits over three processes, without paired intervals.
The ablations matched NucleusUI's frames and the ports matched Taffy's on
every trace below.
Build flags and temporary edits produced the ablations, so repeating one
means reapplying it. The NucleusUI columns describe the solver that the
[solver core](#solver-core) replaced.

| Edit and layout, µs | NucleusUI | No side tables | Unchecked access | Both | Taffy | Starlight | Swift port |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Limits grow | 1.45 | 1.32 | 0.98 | 0.81 | 0.54 | 0.84 | 0.27 |
| Percentage resize | 2.09 | 1.79 | 1.55 | 1.26 | 0.73 | 1.13 | 0.36 |
| First of 4 | 1.53 | 1.40 | 1.03 | 0.86 | 0.72 | 1.02 | 0.33 |
| First of 256 | 5.23 | 5.04 | 3.44 | 3.18 | 17.70 | 41.12 | 14.63 |
| Single feed row | 5.35 | 4.54 | 4.05 | 3.05 | 4.71 | 14.79 | 3.66 |
| Full feed | 105.6 | 82.2 | 85.1 | 55.8 | 55.6 | 48.0 | 35.9 |
| Cold mount solve | 3,108 | 2,518 | 2,676 | 2,046 | 1,390 | 1,473 | 1,150 |

`No side tables` replaces the weak environment registry, parent and store
root links with unowned references. Replacing only the last two changed
nothing, because the registry still gave every View a side table. The
cold trace with both made 5,462 fewer allocations for 5,461 Views. `Unchecked
access` builds with `-enforce-exclusivity=unchecked`. Neither variant is
safe to ship. Cold mount is the median of 40 launches, except the port
at 30 in a separate run. The rows hold the edit and the layout call.

The port keeps Taffy's passes, cache and per-container items. It omits
wrap, right to left, aspect ratio, absolute children, scroll gutters and
full baseline alignment, so its lead over Taffy is an upper bound. Its
figures include Views as objects, overridable measurement and changed
frame detection. Moving its nodes behind a class store reached through
each View raised limits from 0.27 to 0.49 µs and full feed from 36.1 to
65.4. Unchecked access returned them to 0.29 and 43.5. The access path
therefore has a similar cost in the port.

Work counts for one full feed edit show why skipping is not the gap:

| Per edit | NucleusUI, both | Taffy | Starlight |
| --- | ---: | ---: | ---: |
| Container evaluations | 65 | 129 | 65 |
| Instructions in the solver | 706,591 | 1,077,721 | 851,182 |

Style edits add 30.3 µs to full feed against 3.7 for Taffy and 1.3 for
Starlight, and 14.6 with both ablations. With both, a quarter of solver
instructions still copy values through witnesses and `memcpy`.

Cold mount with both ablations runs 23.3 million solver instructions
against 26.0 million for Taffy, yet takes longer. Repeating the mount in
one process takes 1,505 against 1,136 µs. First use therefore adds
505 µs to NucleusUI and 68 to Taffy, over half of the remaining gap.
The whole run incurred 3,840 page faults for NucleusUI and 1,929 for Taffy.

The baseline column predates [View links](#view-links-without-side-tables).

#### Solver core

The comparison led to a candidate that took on the layout rules one at a
time beside the same trees of real views. It kept its lead and replaced
the previous solver. One noncopyable [tree](../../../frameworks/ui/Sources/NucleusUI/Layout/LayoutTree.swift)
passes down by `inout`. It moves back to its store around every
measurement callback, so a callback can query or edit while no access is
open, and edits wait for the end of the pass. Each [line](../../../frameworks/ui/Sources/NucleusUI/Layout/Flex.swift)
keeps its items and running totals.

Over 72,000 generated layouts the geometry matched the previous solver
except for last-digit rounding in 22, where the space left over is summed
in a different order. Leaves were measured 13% less often.

A destroyed view releases its children from its own `deinit`. Past a
fixed depth the outermost one releases the rest in a loop, because a
chain of 4,096 exhausted the stack of an unoptimized build. Keep the
[deep release test](../../../frameworks/ui/Tests/UITests/ViewLinkTests.swift)
and the address sanitizer lane for any change to teardown.

#### View links without side tables

`ViewLink` replaces `weak` for references that every View or container
carries. It reads as nil from the start of the final release, on any
thread, without moving the View's reference counts out of line. It calls
the runtime's `swift_tryRetain` through `ObjectLivenessC`, the only module
in the `swift-runtime` domain. It holds only an address, so whoever
stores a link replaces it before the view's `deinit` returns. The
`sanitize.address.core-view-links` and `core-layout-lifetime` lanes check
that. Use `weak` everywhere else.

| Diagnostic median, µs | Weak | `ViewLink` |
| --- | ---: | ---: |
| Limits grow | 1.48 | 1.34 |
| Percentage resize | 2.11 | 1.81 |
| Single feed row | 5.38 | 4.75 |
| Full feed | 105.5 | 86.0 |
| Cold construction | 7,953 | 6,968 |
| Cold mount solve | 2,875 | 2,321 |

Cold mount makes 5,461 fewer allocations for 5,461 Views. Frames match on
all six traces. Repeat `ViewLinkTests` on every toolchain change: they
release a View on another thread and read every link before its `deinit`
runs. During that interval move an arranged branch to another parent
as both a manual and an arranged child. Check membership and the
descendant's layout root again after the old parent finishes destruction.
Keep the notification test's registry empty at the start so reused slots
cannot reverse its two callbacks. If the symbol or its behavior changes,
store `weak` in `ViewLink`.
Reconsider it when Swift offers a weak reference without a side table.

### Earlier layout results on Linux

In the [earlier dependency comparison](#dependencies-across-edits-on-linux) NucleusUI
led 18/36 common operations on identical views, 11/33 in the solver
and 3/36 against retained frames. It met 33/38 live budgets twice.

### Integration on Linux

NucleusUI absorbed the solver and retired both standalone modules.
The view hierarchy owns identity and order. Each root owns compiled
styles, cached answers and container state. Validate
root transfers and the [module graph](#module-and-consumer-checks)
whenever ownership changes.

### Integrated qualification on Linux

The original integration's Phase 11 repeated the release lanes on CPU 6 with Swift 6.4.4. All
372 tasks matched the warm plan, including the staged SDK consumer,
application, shell, UI tests, browser and validation adapters. The four
Phase 7A replays matched byte for byte.

### Dependencies across edits on Linux

Retaining grid dependencies removed 64 measurements per track resize
without changing frame writes across 931 steps. This is the cumulative
control for direct evaluation. The paired runs met 33/38 live budgets,
led two live grid operations and led one solver grid operation twice.

## Run the controls

Run on each host with no other builds or measurements in progress.
The local release tasks require Bun, Cargo and Rust. On Linux, Collider
mounts Bun and the selected Rust toolchain for their offline steps.
Its pinned system tree provides Clang, CMake and Ninja. On macOS install
CMake and Ninja alongside Xcode. Use exact task names. For macOS
confirmation change the host to `macos-arm64` and omit Linux affinity.

Use fresh `NUCLEUS_LAYOUT_RUN` labels. A cache hit repeats a prior
observation. On hybrid CPUs select one performance core and record it.
Discard trials overlapping another build. Compare the task keys in
each run record against the warm plan. Keep summaries, samples including
warmup, memory records and reports together. Reuse the same measurement
key for analysis-only changes.

The [reference recipes](../../../collider/internal/layoutbench/reference/reference.go)
build [Taffy 0.17.0](../../../integration-tests/layout/taffy/Cargo.lock)
and the two providers at the [NitroUI 0.6.1 platform pin](../nitro-ui/nitro-ui-upstream-compatibility-plan.md#phase-1--reproduce-the-dependency-set).
Use that revision's [Lynx](https://github.com/lynx-family/lynx/tree/b7eb5a809c0526bcfdca8c629848e01475f70ad9)
and [Yoga](https://github.com/react/yoga/tree/0fd2a96ea46dd2898eeeb37583ccb5bc6cf819ae)
gitlinks. Each control runs in a separate process. Applications and SDK
products link none of them.

All cross-engine timing lanes require the [binding check](../../../collider/internal/layoutbench/reference/bindings.go).
It acquires the release, checks the lockfile, runs the upstream Clang
header generator under Bun and compiles the generated TypeScript with
the release's host `shermes`. All five files must match the release.

## Retained integration

Export accepted CSVs with Collider's `--output` below `.nucleus`, which
Git ignores, and record their findings here. Reuse the exact
run label, verify the task keys against the original run and compare
the exported files byte for byte. Use distinct destinations for each
trial. Keep the [frozen targets](#swift-solver-targets) read-only.

Use the [opportunity report](#collider-opportunity-report) to join the
Linux results by operation and compare independent repetitions.

Run the [diagnostics](#replay-and-attribution) first. For each
[report](../../../collider/internal/layoutreport/report.go) use the
matching lane below. Export the adapter CSV only for same-view runs.

| Comparison | Lane prefix | Report prefix |
| --- | --- | --- |
| Live | `benchmark.layout` | `layout.retained` |
| Solver | `benchmark.layout-solve` | `layout.solve` |
| Same views | `benchmark.layout-views` | `layout.views` |

```sh
host=linux-x86_64
lane=benchmark.layout.$host
report=layout.retained.$host
export NUCLEUS_LAYOUT_RUN=$(date -u +%Y%m%dT%H%M%SZ)-cpu6
out=.nucleus/$lane-$NUCLEUS_LAYOUT_RUN
collider plan "$report" --results "$out-plan.json"
taskset --cpu-list 6 collider build "$report" --results "$out-run.json" \
  --output "$lane:summary=$out-summary.json" --output "$lane:samples=$out-samples.csv" \
  --output "$lane:memory=$out-memory.csv" --output "$report:comparisons=$out-pairs.csv" \
  --output "$report:scorecard=$out-scorecard.csv"
collider plan "$report" --results "$out-post.json"
```

### Collider opportunity report

On Linux, use one fresh label across the three independent timing lanes
and the diagnostic replay. Build each lane separately on the same core
to keep compilation out of timed work. Keep all four run records and
their post-run plans. The [analysis task](../../../collider/internal/layoutreport/opportunities.go)
can reuse the measurement products after a report-only change.

```sh
host=linux-x86_64
report=layout.opportunities.$host
out=.nucleus/$NUCLEUS_LAYOUT_RUN
collider plan "$report" --results "$out-plan.json"
taskset --cpu-list 6 collider build "$report" --results "$out-run.json" \
  --output "${report}:summary=$out-summary.csv" \
  --output "${report}:detail=$out-detail.csv"
collider plan "$report" --results "$out-post.json"
```

Unset `NUCLEUS_LAYOUT_REPEAT` for the first run. For the second, set it
to the first summary path and use a distinct `NUCLEUS_LAYOUT_RUN`.
Check the CPU, background load and task keys from the original records.
The report checks host, measurement input signature and operation identity.
It counts a repeated win only for the same series and operation in both
runs. Compare different builds separately. Never feed one design to
another as a repeat.

Read the summary by budget failure, opportunity and proposed investigation.
The fastest median can differ from the provider blocking a lead. The
uniform saving moves the upper paired bound strictly below the negative
threshold for every applicable provider, holding noise fixed. Detail
shows each bound and threshold. Each optimistic omission removes one
complete stage within each sample, then recomputes trial medians, paired
intervals and sample percentiles. A stage qualifies only if its omission
clears every control on its own. Mandatory work and implementation costs
make real savings smaller. Rerun the original scorecards to establish wins.

The live layout interval includes delivery. Use split clocks only for
attribution. The diagnostic geometry clock nests inside arrangement,
which nests inside delivery for overrides. Finishing the pass includes
recycling and deferred edits. Clock overhead matters for tiny intervals.
Blank cells indicate unavailable or inapplicable evidence. Teardown has
only whole-operation timing. Shared View work has no unilateral omission
estimate. Adapter probes are separate from timed observations.

### Solver comparison inside NucleusUI

The `layout-solve` configuration adds only `-DLAYOUT_SOLVE` to the
ranked build's Swift flags. `RetainedSolve` records the end of logical placement before
enumerating changed views and the end of frame assignment before draining
deferred edits. Both stamps use the driver's monotonic clock. The
[reader](../../../collider/internal/layoutbench/benchmark.go) rejects
extra passes, missing placement on dirty operations and any delivery on
clean calls or removal. The ordinary release driver has neither stamp.

| Interval | Start | End |
| --- | --- | --- |
| Live `native` | Construction or first mutation | Final delivery and hooks, or completion of removal |
| Solver comparison | First input update after construction | Logical results and changed attachments ready, before view delivery |
| Diagnostic replay | Entry to each measured stage | Exit from that stage, accounting for nested calls |

Read each row of the [solver card](../../../collider/internal/layoutreport/scorecard.go)
as follows. The first p50 and p99 cover `solve`, the sum of `mutation` and
`layout` on each sample. `layout` includes the scheduler through logical
placement. `delivery` spans the changed-view loop. `afterDelivery` covers
the rest of the flush, including releasing temporary results, scanning
scheduled branches and running hooks. Their per-sample sum is `apply`.
On a clean early return the full scheduler check falls in `layout`.
The fastest control is selected by p50. The combined verdict uses
every paired interval. Use the independent `native` ranking for the full
operation, including construction or removal.

Use the solver card for 33 common operations and six grid operations.
Report removals only under `native`. Verify that the split preserves
the full [callback replay](#replay-and-attribution).

### Reference engines on the same views

In validation executables only, run the same NucleusUI hierarchy with
one engine at a time. Skip the NucleusUI solver when a reference owns layout.
Keep view classes, style inputs, measurement callbacks, scheduling,
frame application and teardown identical. Charge each reference for
building and synchronizing its engine tree, crossing the language
boundary, reading back results and finding changed views. Include that
work even when an adapter defers it.
Keep reference code out of production modules, applications and the SDK.

Append `--output "$lane:adapter=$out-adapter.csv"` to the
[report build](#retained-integration) for this lane.

The release driver with `LAYOUT_SUBSTITUTION` loads one provider per
reference process. The native process loads none. A reference attaches
ordinary children to the same view classes and calls the provider from
the root layout hook. It forwards measured leaves to Swift and reads
all attached frames after a dirty solve. The driver rebuilds postorder
after hierarchy edits and compares rectangles and propagated right and
bottom overflow before calling the batched frame setters. Clean passes
skip this work. The fixtures have integral inputs and need no baselines,
negative offsets or clipping. This adapter cannot qualify those semantics.
The pinned NitroLayout bindings have no grid API.

Before timing, check each delivery against a fresh native hierarchy
and compare the ordered callback stream across engines. In the adapter
CSV, `syncNS` includes construction, edit synchronization or destruction,
`solveReadbackNS` includes measurement callbacks and exporting frames,
and `diffNS` covers Swift frame import, overflow and change detection.
These single diagnostic observations exclude actual frame application.
Timed trials include it and disable the diagnostic clocks. Use only
`native` for this comparison. Keep the frozen budgets on the original
release lane.

### Same-view breakdown

| Group | Operations | Repeated leads |
| --- | ---: | ---: |
| Common edits, mount and removal | 31 | 26 |
| Grid edits | 4 | 4 |
| Common clean calls | 5 | 0 |
| Grid clean calls | 2 | 0 |

With [root retirement](#view-construction-and-retirement-on-linux),
`13c8c1d9df64` and `23f12cf826c8` used the same binary. All three
mounts won twice. No operation lost. Five active cases were unresolved.

- **341-view removal** previously lost twice (`d6ac2f44ffb6` /
  `19ff453c0f71`). Its p50 fell from 55.62 / 55.60 to 48.35 µs
  twice and p99 from 61.10 / 72.99 to 64.99 / 52.30 µs. Unrounded
  Taffy also fell from 52.35 / 52.33 to 47.61 / 47.52 µs. The paired
  95% intervals for extra time were 0.65–0.97 and 0.72–0.91 µs,
  below the 3.13 and 2.38 µs thresholds. Keep the result unresolved.
- **Feed removal** took 28.93 / 28.96 µs against 28.69 / 28.73 µs
  for the faster Taffy mode. Both gaps stayed inside 1.44 µs.
- **Cold removal** took 793 / 792 µs against 845 / 839 µs for Yoga
  and won that pair twice. Against unrounded Taffy the lower bounds
  on savings were 126 / 117 µs, short of 134 / 133 µs.
- **Percentage resize and restoring limits** each won once. The repeat
  saved 331–533 and 264–401 ns against unrounded Taffy. Those intervals
  cross the respective 375 and 288 ns thresholds. Restoring limits
  lost a repeated lead at 595 / 604 ns p50, previously 601 / 596 ns.

Clean bar, tree, wrap, words, shaped text, tracks and spans bypass
both engines. Verify zero solver entries in the diagnostic replay.
Report each clean result, including unresolved comparisons. Recheck
this partition if scheduling, adapter behavior or fixtures change.
Keep teardown in the integration group even though solver timing
excludes it. Keep the original live scorecard intact.

### Live view workloads

Use these local release tasks to attribute work in the retained host.
Keep the 15 cross-engine controls and their win counts fixed. The
[additional 20 workloads](../../../collider/internal/layoutbench/workloads.go)
use the [native constructors](../../../integration-tests/layout/Benchmarks/LayoutWorkloads/Workloads.swift)
and preserve default shrink and stretch except where the trace specifies
independent wrapping. Their timings include the
cost of the live hierarchy. They carry no competitor ranking.

Linux runs `2e79a98d37a4` / `221f2910f107` exercised all 20 workloads
with [root retirement](#view-construction-and-retirement-on-linux).
For each launch sum native samples from mount through removal, excluding
warmups, rendering and presentation. Across 20 launches per workload
in each run, inbox took 4.72 / 4.76 ms at the median and 4.76 / 4.84 ms
at the maximum. Median drag totals were 438 / 444 µs for wrap, 191 / 194 µs
for limits and 269 / 271 µs for percentages. The largest median total
was the 256-item freeze sequence at 22.76 / 22.83 ms.

Nested stretch at 16 levels rose from 2.15 / 2.15 to 2.32 / 2.33 ms,
mostly in intrinsic edits and resizes. A fresh comparison of the same
binaries (`fe0ba0298049` before, `35cb17011413` after) gave 2.339 and
2.332 ms. At 64 levels the original pairs took 8.44 / 8.43 and
8.41 / 8.59 ms. The fresh comparison gave 8.43 and 9.32 ms.
Both binaries showed launches near both 8.4 and 9.3 ms. Keep both
depths as controls and check the distribution across launches.

For diagnostics alone request only `layout.diagnose.$host` and its
four outputs. For timed controls use the same affinity as the live run.

```sh
host=linux-x86_64
export NUCLEUS_LAYOUT_RUN=$(date -u +%Y%m%dT%H%M%SZ)-cpu6
check=layout.diagnose.$host
lane=benchmark.layout-workloads.$host
out=.nucleus/$lane-$NUCLEUS_LAYOUT_RUN
taskset --cpu-list 6 collider build "$lane" --results "$out-run.json" \
  --output "${check}:work=$out-work.csv" \
  --output "${check}:types=$out-types.csv" \
  --output "${check}:replay=$out-replay.txt" \
  --output "${check}:record=$out-changes.txt" \
  --output "${lane}:summary=$out-summary.json" \
  --output "${lane}:samples=$out-samples.csv" \
  --output "${lane}:memory=$out-memory.csv"
```

Check fresh trees after each edit and release after removal. Compare
work counts across hosts except for clocks and platform-dependent capacity.

| Input | What to check |
| --- | --- |
| Default columns at depths 4, 16 and 64 | A sibling edit measures only that sibling. Separate an idle flush from a scheduled clean root. |
| Wrapped stretch and definite grids at depths 4 and 16 | Count preliminary and final leaf calls, alternate entries and work after an intrinsic edit. |
| Deferred shrink and content-sized grid rows | Change a definite basis or a width-sensitive paragraph, then change the viewport. |
| Inbox | Mix a toolbar style edit, two synthetic text edits, resize and reorder across 101 live views. Compare a new size query with its immediate repeat. |
| Wrap, three flex limits and nested percentages | Narrow through 96 even widths and widen through 96 odd widths. Every offer is new since mount. |
| Independent wrapping | Give 256 items zero shrink and start alignment. Change item 129 to edit one line, shift later lines together, spill into subsequent lines and restore. |
| Successive flex freezes | Alternate one relaxed cap with a geometric series of binding caps for 16, 64 and 256 items. Verify the resulting widths. |
| Grid occupancy | Compare mixed placement after a 32 × 32 or 128 × 128 span with a fully explicit 1,024 × 1,024 span. |
| Diagnostic batches | Change siblings and separate columns, then labels in three fixed rows. Include row growth, a query between edits and a resize with edits. |

## Workloads and timing

Cover the five operations in the [NitroUI benchmark](https://nitro-ui.com/docs/layout-engine#starlight-and-yoga-benchmarks)
and the five additional operations in the [original comparison](https://github.com/margelo/nitro-ui/pull/623).
These are native reconstructions. The published results include React,
Hermes and platform view updates on phones. The desktop controls start
with decoded edits and use the following explicit geometry.

| Fixture | Work per cycle |
| --- | --- |
| `feed32` | Mount 32 rows. Update row 17, update all 32 in one batch, then remove the feed. |
| `tree341` | Mount four levels below the root. Widen the last leaf, resize the root from 1,024 to 768 points, then remove the tree. |
| `tree` | Mount 5,461 nodes and immediately widen the last leaf. Record this first edit separately. Then repeat a clean call and two opposite width edits on the retained tree. |
| `cold` | In a fresh process, mount the same 5,461 nodes, widen the last leaf once and tear down immediately. |
| `wrap` | Mount 256 squares of side 16. Repeat a clean call, double and restore the first width, then narrow the viewport from 256 to 240 points and restore it. |
| `bar` | Move the last of 48 status items to the front. Detach it, insert it at the end and run a clean pass. Preserve identity throughout. |
| `window` | Recycle the last of 24 visible rows at the front with a new intrinsic height, then restore the original window. This measures the layout part of list reuse. |
| `words` | Change the first of 96 measured word advances, narrow the line from 320 to 224 points, restore the word and width, then run a clean pass. |
| `tracks` | Auto-place 32 rows across a max-content column and two equal fractional tracks with 8-point gaps. Change one intrinsic contribution, resize, restore and run a clean pass. |
| `siblings4`, `siblings256` | At depth one, widen and restore the first child and then the last. The first edit moves every later sibling. The last moves none. |
| `limits` | Resize three 100-point items with two 8-point gaps from 316 to 256 to 376 and back. Clamp the first to 90 or 110 and redistribute the rest between the other two. |
| `percentages` | Divide a row into halves and its first half into 25% and 75%. Resize from 320 to 448 and back. |
| `spans` | Repeat the shared track edits with a flex row spanning both fractional tracks. Verify its own children keep their local positions. |
| `shaped` | Repeat the word edits with 96 real labels. Replace “Office” with “Display settings” and back while varying the line width. |

The [feed](../../../collider/internal/layoutbench/fixture.go) has 193 nodes.
A 320-point row contains an avatar, a column of two measured labels and
a trailing accessory. Use deterministic intrinsic sizes. A subtitle
change grows one row from 48 to 64 points and shifts the next 15 rows.
The batch changes every subtitle and sets all heights to 56 points,
including the previously edited row. Repeat with shaped text when
qualifying the application.

Each tree has four children per container. The 341-node tree divides
the available width equally among sibling containers at every level.
A resize moves descendant frames. The larger tree fixes container widths
under an 8,192-point root. Widening the last leaf from one point to two
leaves every sibling in place.

The pinned NitroLayout providers expose flexbox. Taffy supports both
grid fixtures in both rounding modes. The original UI comparison had
69 combinations because `GridView` lacked spans and `FlexView` lacked
percentage bases. The live driver covers all 15 fixtures. With
both Taffy modes and the two flex providers this gives 71 combinations.
The pre-integration live lane also ran the separate tree, giving 86.

The [shared text callback](../../../integration-tests/layout/shaping/shape.cpp)
loads only for `shaped`. Use [Roboto Regular](https://github.com/google/skia/blob/8545bf8ac90e133321053bad6cce3f8c33788984/resources/fonts/Roboto-Regular.ttf)
at 16 logical points. Shape each requested label as English, Latin,
left to right with Skia's pinned HarfBuzz. Reuse the face and scratch
buffer. Charge every actual shaping call to the requesting engine.
Round the total advance once. Chromium independently measures the same
embedded font at geometric precision. Compare the eight advances before
checking line breaks. Keep multilingual paragraph breaking, fallback
and the live virtual list in application qualification.

### Geometry

Before timing, replay two cycles of each repeating fixture and check every delivered
parent-local rectangle at every step. Compare against independent integer
row, column, equal-share, grid and wrap calculations in stable identity order.
Check the empty result
on removal and the original positions on remount. Fail on missing, stale
or extra frames. Reading only solver state would hide missed callbacks.
The references use single precision and Swift uses double precision.
Use exact equality here and qualify fractional cases separately.

Linux requires a separate [Chromium replay](../../../integration-tests/layout/browser/geometry.js)
of the same traces. Its [pinned offline shell](../../../collider/internal/headless/headless.go)
uses explicit CSS defaults and reads parent-local DOM rectangles after
each operation. Compare with the same expectations used on both native
hosts. Export the verified browser frames independently of a timing run.

```sh
browser=layout-reference.chromium.linux-x86_64
collider build "$browser" --output "${browser}:geometry=.nucleus/layout-geometry.json"
```

The JSON records fractional `advances`, rounded `widths` and the
`geometry` map from fixture name to frame stream. Each step
starts with the attached node count followed by x, y, width and height
for each node. The [negative controls](../../../collider/internal/layoutbench/fixture_test.go)
change the main axis, reuse a stale intrinsic size and drop a sibling's
frame update. Require the first incorrect operation and node in each error.

### Timing boundaries

The `native` interval runs from construction or the first mutation through
frame delivery. For removal it covers releasing the entire tree and frame
storage. Input decoding, verification and file output stay outside it.
Record `construct` separately on mount. Split the next interval into
`mutation` through the last input change and `layout` through the layout
call. Keep their sum for comparisons so eager invalidation counts. The UI
driver sets its root frame during mutation. The other drivers pass viewport
constraints to the solver. A phase with no edits still pays for the clock.

| Driver | Layout | Delivery |
| --- | --- | --- |
| [Taffy](../../../integration-tests/layout/taffy/src/main.rs) | `solve` includes edits and `compute_layout_with_measure`, with 1× rounding and in a separate run without rounding | `apply` reads every frame into retained storage |
| [Starlight and Yoga](../../../integration-tests/layout/providers/main.cpp) | `solve` includes edits and `NLSolve` at 1× | `apply` calls `NLApplyLayout` and writes callback results to retained frames |
| [Retained](../../../integration-tests/layout/Benchmarks/LayoutBenchmarks/LayoutBenchmarks.swift) | `arrange` includes edits, measurement and `layoutIfNeeded()` on native views | Live view assignment is part of `arrange` |
| [RetainedSolve](#solver-comparison-inside-nucleusui) | `solve` covers edits through logical placement on native views | `apply` covers delivery and the rest of the flush. Only the independent live run ranks `native`. |

The [runner](../../../collider/internal/layoutbench/benchmark.go) rotates
and reverses order across 20 trials per configuration and fixture.
Use one fresh process per trial except for `cold`. For the feed and
small tree, warm up for six cycles and measure
24 per process, giving 480 samples per operation. For the retained trees
record one mount and removal per process. Take the large tree's first
leaf sample before warmup. Then warm up for eight cycles and measure
128 per process, giving 2,560 calls per single operation and 5,120 per paired
edit or resize. Some clean calls fall below clock resolution. Use traversal
and measurement counts to qualify clean work.

For `cold`, group 15 consecutive launches per trial, giving 300 separate
processes per configuration. No warmup precedes the first edit. Use this
trace for the cold budget and retain the first edit on `tree` as a check.
Cold refers to fresh driver state. Process startup and decoding remain
outside the clock. Divide the zero-based CSV launch number by
`LaunchesPerTrial` and take the integer part to recover each trial.

Pair adjacent trials in launch order within each engine, fixture,
operation and metric. The ten differences between trial medians give
the one-sided [repeatability allowance](../../graphics/render-benchmarking.md#acceptance-and-reporting).
`NoiseNS` is the nonnegative nearest-rank p95 of second minus first.
`NoiseFraction` uses second divided by first minus one and is null if
any first median is zero. Report the absolute value in that case.
These measure same-build variability. Collect fresh interleaved candidate
pairs for a speed claim. Treat tails from 20 first events as descriptive.

### Memory and intrinsic measurements

Run the same warmup, edits and teardown once per configuration in a
separate process with the [allocation probe](../../../integration-tests/rendering/Benchmarks/BenchmarkMetricsC/AllocationProbe.c).
The timed processes never load it. Start the baseline after decoding the
trace and reserving sample storage. The memory CSV includes the baseline,
every update and each teardown, with these observations per step.

| Field | Interpretation |
| --- | --- |
| `allocations` | Process allocation requests including reallocations. Linux counts glibc entry points, including aligned allocations. macOS counts libmalloc allocation events. Private allocator calls can bypass the observer. |
| `measurements` | Calls for measured leaves only. Count Taffy's intrinsic closure, the provider callback or Swift intrinsic-size reads. Exclude fixed leaves. |
| `heapBytes`, `heapDeltaBytes` | Allocator usage and signed change since baseline. Linux sums `mallinfo2` arena usage and mapped bytes. macOS uses malloc zone bytes in use. |
| `peakRSSBytes` | Process resident high-water mark from `getrusage`, including startup and runtime memory. |

Compare steady-state edits, the last mounted sample and the final
post-removal delta on the same host. Allocator caches and runtime
metadata can survive teardown. Check ownership separately before
attributing any residual to a leak. Reject a missing baseline, unobserved
mount, decreasing peak or incomplete trace.

## Standalone Swift comparison

The retired compact and owned drivers included edits and layout in
`solve` and copied changed results into fixture storage during `apply`.
Their controls belong to those runs. Apply the same paired method
independently within each current lane.

Report pooled counts, p50, p95, p99 and maximum. Within each lane subtract the reference trial median from the
corresponding Swift trial median. Report the median difference and the
2.5th and 97.5th percentiles of 5,000 bootstrap medians (PCG seeds 17 and
96). Resample the 20 matched trials. Keep repeated edits within a trial
together, including the groups of 15 launches for `cold`.

Classify a difference only if the whole interval clears the largest of
5%, both same-build allowances and the [frozen allowance](#swift-solver-targets)
where available. Apply that fraction to the reference median of medians
and include the absolute allowance when a ratio is undefined. Otherwise
report an unresolved comparison. Mark a single sample per trial diagnostic.

Both standalone paths missed the unrounded Taffy targets on Linux
and macOS. Use the integrated drivers for current comparisons.

### Swift solver targets

The [frozen targets](../../../integration-tests/layout/Reference/targets.csv)
record nanoseconds and same-build allowances for both hosts. Use the
unrounded Taffy `solve` series for logical layout and its `native`
series for removal. Use the matching Swift `native` series for the live
view budget through frame assignment. Include operations with more than
20 samples. The independent cold trace supplies mount and first-edit
budgets for the large tree. Other one-shot operations remain diagnostic.

For each host and operation, aim for the recorded median and p99 or
better. Compare the median of paired trial regressions with the larger
of the 5% practical threshold and the recorded relative allowance.
Use absolute nanoseconds where a ratio is undefined. Investigate a
repeated tail increase separately. Use [independent candidate pairs
and confidence intervals](native-layout-plan.md#comparative-layout-benchmarks)
before calling a gain or regression. Keep the original reference when
repeating the comparison on a new toolchain.

## Correctness and attribution

### Competitive gap review

Compare each candidate against the last accepted design under the
[control conditions](#run-the-controls). Start with a single mechanism
and its regression control. Predict which counter should fall. Verify
fresh geometry, measurement semantics, delivery order and a subsequent
clean pass before timing. Explain every changed work count.

Repeat live, solver, same-view and workload runs independently. Keep
the raw samples and resolved keys. Report p50, p99, paired intervals,
thresholds, new and lost leads and all budget misses. Include the median
of the 36 live p50 ratios to the fastest control on each row. Investigate
tails and memory growth. Interleave fresh control and candidate pairs
for inconsistent results and keep the original observations.

Use matched traces to identify removable work. Never add overlapping
stages or subtract independent percentiles. Measure [layer publication](../../graphics/render-benchmarking.md#arranged-geometry)
separately. Check the [incremental work](#incremental-layout-checks)
and require a repeated whole-operation gain. Record the reopening
condition for each remaining gap.

Use the [Collider opportunity report](#collider-opportunity-report)
to compare predicted savings with accepted changes. Preserve measured
scorecards independently of estimates. For [View lifetime](#view-construction-and-retirement-on-linux),
include surviving branches, binding repair after membership changes and a dirty
flush through a clean member. Report the cost shared by all View drivers
separately from any change in relative engine performance.

For retained regions count compilations, invalidations by reason,
cross-container evaluations, changed operands, full container solves
and writes per destination. Compare returning widths with unseen ones.
Measure promotion of compact leaves, program bytes, compilation cost
and the number of updates needed to repay it. Include transfers with
survivors and failed eligibility checks. Verify fallback against fresh
evaluation before and after a strategy change.

Sum mount and first edit within each launch. For sustained resize,
divide extra mount time by positive savings per resize and round up.
Distinguish no extra preparation, no payback and unresolved noise.
Check full inbox and drag traces before accepting a gain.

### Replay and attribution

The [diagnostic replay](../../../collider/internal/layoutbench/diagnostics.go)
compares release, counter, phase-clock and split results. Check each
fixture's inputs and ordered events in `replay`. Compare frames,
insets, visibility, overflow, baselines, measurement offers, arrangement
and hooks by stable identity. Read `work` by fixture, step and operation.
Use `types` for measured strides. Keep instrumentation outside rankings.

Compare clean mutation and flush with `clockNs`, `unchangedFrameNs`
and `constructedFrameNs` (empty interval, existing frame assignment
and the same assignment including rectangle construction).
The first record also reports per-call costs for
256 flushes each on a connected root, member and manual subtree after
the history. On Linux, histories beginning with a single fixed item
edit at unchanged width repeat that edit on 64 fresh trees. Read
`slowFlushNs`, `slowThreadNs`, `slowSolveNs`, `slowDeliveryNs` and
`slowHooksNs` together for the slowest wall sample. The thread clock
surrounds both wall reads. Large wall excess suggests interruption.
Do not infer a ranked percentile from this instrumented maximum.
For ranked tails join mutation and layout by launch and step within
each driver.

For each sample the flush less solver and delivery gives the scheduler,
hooks, setup and cleanup. Scheduling measures the root request following
invalidation. On mount, construction can also contribute to these clocks.

Read the solver's work as follows. Every count covers one step.

| Field | Meaning |
| --- | --- |
| `hits`, `misses` | Offers answered from the cache, and offers worked out |
| `placements` | Containers that placed their children |
| `lines`, `itemsRead` | Flex lines shared out, and the children they asked again |
| `grids`, `columnProbes`, `rowProbes`, `occupiedCells` | Grids resolved, contributions read per axis and cells held for automatic placement |
| `invalidationVisits` | Nodes an edit told about itself |
| `measurements`, `remeasurements` | Calls into leaf content, and those repeating a leaf within the step |
| `changed`, `delivered` | Nodes whose published result differs, and those passed on to a view |
| `treeBytes`, `scratchBytes` | Retained layout storage, and storage kept between passes for reuse |

For a [Tracy capture](../../../bindings/tracy/README.md), start at
`nucleus.layout.schedule` after the clean guard. Compare the inclusive
`nucleus.layout.evaluate` zone with its sibling `nucleus.layout.deliver`.
Use the replay for per-node counts.

The 153-line change record for all 15 shared fixtures has SHA-256
`28776662a326ca910d53ec74cbb8a92b44ecdfc140b9c64566921194ebc59a65`.
Reject missing invalidation, omitted deliveries and stale attachments
even when geometry matches.

- Require all 15 geometry traces and the 153-line change record. Keep
  Chromium and the [geometry oracle](#geometry) independent of Swift.
  Check the 931 live steps including the batch cases against fresh views.
  Repeat the 480 seeded edits and 8,193-node depth check through UI.
  Compare complete results and delivered identities. Size queries must
  preserve prior results, pending work and frames.
- Keep [shaped text and allocation replay](#memory-and-intrinsic-measurements)
  separate from release timings. Verify width-sensitive measurements
  and shaping counts. Trace measurement proposals to explain changed
  call counts. Require unchanged externally observable behavior.

### Incremental layout checks

Keep new diagnostic cases outside the ranked fixtures. For each edit
sequence compare a single flush with a fresh tree in the same final
state. Derive the expected changes from the previous and final results.
Repeat with a size query between edits. The query must reflect all edits
so far and leave the committed frames and outstanding work intact.

| Case | Evidence to collect |
| --- | --- |
| One leaf, repeated edits to that leaf, siblings, then separate branches | Count the nodes told about the edit and the children read again. Include a large clean sibling subtree. |
| Move between dirty roots, reorder, detach and reuse a slot before flushing | Check both old and new parent contributions, membership order and generations. Reject stale work and deliveries. |
| Three edited labels in separate fixed rows | Count rows measured, children read and siblings placed when all rows absorb their edits. Grow the middle row, then change only a baseline or visible overflow. Compare clipped overflow separately. |
| Edit and resize together | Change percentage bases, direction and environment. Check the final text width, both baselines and assignments against a fresh solve under the new offer. |
| Default flex and wrap | Cross the shrink threshold in both directions, change the tallest child, reorder and reverse. Record the children read and the siblings translated. A run that neither changed nor moved costs nothing. |
| Grid | Change one fixed cell, then an intrinsic or spanning cell. Count cells placed, tracks recomputed and width-sensitive measurements. Compare retained track storage with rebuilding occupancy. |
| Proposal dependencies | Change each axis, percentage base, direction and environment independently and together. Check nested queries, assignment after eviction, width-sensitive text and a descendant whose changed contribution crosses a line or track boundary. |

### Construction and delivery checks

Keep the [native timing boundary](#timing-boundaries) for ranking.
Use the [diagnostic replay](#replay-and-attribution) to separate
solver work from frame delivery. Instrumented times are for attribution only.

Count isolated slots, sibling ranges, frame writes, ancestor visits,
dirty child insertions, frame requests and actual host notifications.
Count scheduler visits separately from solver visits and hook calls.
Check the [delivery buffer](../../../frameworks/ui/Sources/NucleusUI/Layout/Delivery.swift)
before and after a callback. During arrangement the pass owns the buffer
and the root has no borrowed pages. After delivery, the root may retain
empty capacity up to its placement limit. Check recycling after a large
mount, sparse changes and a contraction of the tree.
Compare order and identities with the [view replay](#replay-and-attribution).
Include an overridden
`arrange` that queues another edit, an exiting child, a manual sibling
and a result whose frame holds while its insets change. Check that the
next pass consumes queued edits and display sees settled geometry.
Read a sibling's frame before and after its arrangement. Verify geometry
generations, damage, animation policy and text input geometry after
batched changes. Schedule a manual hook without moving its view. Vary
fanout with one dirty child and with every sibling moving.

### Frame delivery attribution

For [ordered frame delivery](bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity), pair the
split solve samples with the live comparison from the same run. Select
ranked fixture and operation pairs from the live scorecard. Exclude
diagnostic rows, seven clean calls and three removals. For each remaining
pair take the median of non-warmup `RetainedSolve` samples for `apply`.
Compare with the smallest applicable `referenceP50NS` for `native` in
the retained report. The [driver](../../../collider/internal/layoutbench/benchmark.go)
adds delivery and the rest of the flush within each sample. Never sum
phase medians or subtract independent percentiles.

In each [retained engine run](#retained-engine-baseline), `entrypath78`
and `entrypath78b`, that interval exceeded the entire fastest reference
median on 24 of 32 rows. For example, in the second run, first of 256
took 38.93 µs after placement against 17.97 µs for the full reference
operation. Wrap resize took 36.63 versus 23.69 µs. The raw split samples
are local run artifacts. Regenerate them with the split driver.

At the first delivery checkpoint the interval exceeded the fastest reference on
20/32 and 21/32 rows. First of 256 took 24.81 / 24.80 µs against
17.91 / 17.91 µs. Wrap resize took 23.49 / 23.47 µs against
23.53 / 23.41 µs. Keep the scheduler's dirty paths. Diagnostic visits
matched required hooks on first of 256 (2), wrap (1), 341-view resize
(85) and full feed (97). All 256 recipients in the first case required
callbacks. Reserving generations in bulk would assume how often each
override writes. Test declined and repeated writes and a rejected
publication followed by another edit and retry.

The geometry effects clock inside those 256 callbacks fell from 21.36
to 10.84 / 10.75 µs. Parent changes now flush outside the callback.
Use the full delivery interval to include that work. It fell from
38.60 µs in the first baseline run to 24.51 / 24.49 µs.

This comparison locates work. It includes cleanup and scheduling, uses
extra timing boundaries and compares live callbacks to retained frame
storage. Use uninstrumented live and same-view runs for ranking. Trace
the path from delivery entry through scratch recycling, deferred edits
and the final scheduler visit. Keep changed-list construction in solve
and charge any work moved across that boundary to the full operation.

### Solver handoff on Linux

Pair non-warmup `RetainedSolve` samples by fixture, launch, step and
operation. Add `solve` and `delivery` within each sample before taking
the median. This charges mutation, placement and ordered changes to
the handoff. Check the independent live and same-view runs for the
remaining flush, cleanup and impact on competitors.

A pass lists each changed node once. Delivery reads its parent, position
and committed frame from the tree, and `LayoutChanges` owns the list
until delivery ends. Structural edits made by a callback wait until then,
so no entry can expire while it is being delivered. Check order against
the replay after every membership change, including a reorder delivered
to a new root.

Carrying a parallel array of frames once raised the cold delivery list
from 76,704 to 335,616 bytes and slowed first of 256. Revisit only if
frame reads dominate and the destination can reuse existing storage.

### View construction and retirement on Linux

Keep every ranked View and charge destruction in the removal step.

Sum mount, first edit and removal within each cycle before computing
percentiles. Exclude intervening resizes from that sum while preserving
their effects on removal. Measure mounted heap, retained capacity,
peak usage and final release. Check a query during construction, a
surviving detached branch and a transfer between roots.

On root retirement discard all borrowed views together with the solver
caches. Only links, frames and details survive for geometry queries.
Exercise two surviving branches with different insets. Transfer one,
destroy the other and check that the retired store releases its last
buffers synchronously. The transferred branch must still arrange.

**Root retirement.** Compare the live attachment controls below with
`dc0905766bf3` / `acb89fbc4710` on Linux CPU 6 under ordinary desktop
load. The deployed destructor holds the context once through deregistration
and cancellation. It takes the attachment and frees retired members
without rewriting their slots. Insertion compares colors only when
reparenting or inheriting overrides. The first trial carried an optional
palette through the ownership check and showed no repeated large-tree
cycle gain.

| Interval | Before p50 µs | After p50 µs | Before p99 µs | After p99 µs |
| --- | ---: | ---: | ---: | ---: |
| 5,461 views, mount | 4,039 / 4,037 | 4,281 / 4,055 | 4,533 / 4,415 | 4,540 / 4,386 |
| First edit | 4.29 / 4.33 | 4.79 / 4.50 | 6.02 / 6.25 | 7.92 / 6.76 |
| Removal | 856 / 857 | 750 / 745 | 913 / 928 | 825 / 792 |
| Full cycle | 4,901 / 4,902 | 5,034 / 4,808 | 5,389 / 5,297 | 5,317 / 5,161 |
| 341 views, removal | 52.02 / 52.00 | 46.92 / 46.95 | 56.85 / 55.59 | 52.56 / 50.51 |
| 341 views, cycle | 205 / 204 | 198 / 201 | 229 / 228 | 223 / 224 |
| Feed, removal | 30.41 / 30.43 | 28.39 / 28.33 | 33.17 / 34.07 | 39.68 / 31.52 |
| Feed, cycle | 123.1 / 123.7 | 120.5 / 121.2 | 142.8 / 146.0 | 146.2 / 148.1 |

All three removal medians fell twice. The feed's cycle tail rose slightly.
All 6,675 retained steps matched on measurement counts, allocations and
heap deltas. Peak RSS on the large tree was 21.08 / 21.11 MB. Diagnostics
(`151b8e6a016e` / `a3a2e1070acf`) matched the previous replay and change
records byte for byte, with identical work and storage in all 931 rows.

In the first run, median large-tree mount fell from 4.35 ms in the first
50 launches to 4.08 ms in the last 50. All four references also started
slower. A fresh comparison of the original binaries (`0060e9ba2175`
before, `832c4704f51e` after) used 300 launches each for the large tree
on the same CPU. Mount held at 4.11 ms and removal fell from 859 to
746 µs. The full cycle fell from 4.97 to 4.86 ms at p50 and rose from
5.33 to 5.53 ms at p99. Only the removal improvement repeated reliably.

The [opportunity reports](#collider-opportunity-report) (`4ecc46098164`
/ `b768c2d82d21`) joined 186 observations each. Construction was the
largest live mount stage at 2.28 / 2.21 ms for the large tree, 89.6 /
90.7 µs for 341 views and 54.2 / 54.7 µs for the feed. At the observed
noise, a large-tree mount lead would require uniform savings of
1.65 / 1.47 ms across samples.

**One attachment generation.** The view owns identity across callbacks.
The solver needs only the store and a 32-bit slot. Grouping flags around
that slot reduced the Linux Swift instance size from 641 to 600 bytes
(8-byte alignment, before allocator rounding). The attachment stride
fell from 24 to 16 bytes. Packing alone increased the 341-view median
from 207 to 211 / 210 µs. Checking the borrowed parent link against the
live receiver after insertion removed that regression. The check still
rejects a child moved to another owner by an appearance callback.

Compare live controls `1227e72f10b9` / `b5c4c45369f8` with
`f3d23f91c605` / `29236c37c98c` on CPU 6 with ordinary desktop activity.
Each pair reused one deployed binary. The live driver calls layout
directly and excludes the [property scheduler](../../graphics/render-benchmarking.md#view-lifetime).

| Interval | Before p50 µs | After p50 µs | Before p99 µs | After p99 µs |
| --- | ---: | ---: | ---: | ---: |
| 5,461 views, mount | 4,145 / 4,142 | 4,039 / 4,037 | 4,354 / 4,593 | 4,533 / 4,415 |
| First edit | 4.38 / 4.35 | 4.29 / 4.33 | 6.40 / 5.98 | 6.02 / 6.25 |
| Removal | 858 / 859 | 856 / 857 | 898 / 921 | 913 / 928 |
| Full cycle | 5,008 / 5,008 | 4,901 / 4,902 | 5,222 / 5,480 | 5,389 / 5,297 |
| 341 views, cycle | 207 / 210 | 205 / 204 | 234 / 238 | 229 / 228 |
| Feed, cycle | 124.4 / 124.9 | 123.1 / 123.7 | 152 / 147 | 143 / 146 |

An intervening repeat (`92ee55638cc7` / `6a924bfd6d76`) gave
5.03 / 4.91 ms at p50 but 5.29 / 12.16 ms at p99. All five engines
had slow cold mounts around launches 131–182. Collider planning also
ran during this interval. The fresh interleaved pair above isolated the
timing runs. Claim a median gain only. The same six mounts and removals
lost and the clean words row won once.

Mounted heap fell from 8,248,864 to 7,986,816 bytes on the large tree,
541,760 to 525,248 on 341 views and 311,184 to 304,752 on the feed.
After removal the deltas were 22,048 → 21,760, 22,784 → 21,872 and
46,288 → 48,352 bytes respectively. Large-tree peak RSS ranged from
21.58–21.59 MB before and 21.09–21.30 MB after. Allocation requests
and measurements matched on all 6,675 retained steps. The diagnostic
runs (`3e89d36153e0` / `eabad54c5b84`) matched on all 931 rows outside
the clocks, including tree and scratch bytes. Replay and change records
matched byte for byte.

In the ordered delivery baseline, the instrumented cold mount spent
5.73 ms constructing 5,461 views and 7.76 ms attaching 5,460 of them.
Initialization and registration accounted for 0.63 and 0.36 ms inside
construction. Style assignment took 2.52 ms. Store retirement took
0.48 ms of 2.52 ms on removal. These clocks include probe overhead.
After the [view storage changes](#view-lifetime-baseline) the same intervals measured 5.19 ms for
construction, 6.52 ms for attachment and 0.41 ms for retirement.
Use release timings for decisions. In a separate CPU 6 profile, 1,485
of 10,138 sampled stacks containing NucleusUI included insertion.
Weak parent loads, reference counts and exclusivity checks appeared
on those paths. Inspect the optimized initializer and deinitializer
alongside the allocation replay. A class reference's stride omits its
object and backing buffers.

In the repeat profile, 1,187 of 9,041 NucleusUI stacks included
insertion. Stacks including Swift retains fell from 656 to 439 and
releases from 1,384 to 1,124. Weak loads rose from 247 to 282.
Sampling cannot establish call counts.

On Linux, prefix the live Collider build for a fresh diagnostic label
with `perf record -e cpu-clock:u --all-user --user-callchains -F 997 --call-graph fp --`.
Filter by `LayoutBenchmark` and inspect caller chains, including
allocation and release. Keep the sampled run outside the ranked pair.
Use [View lifetime](../../graphics/render-benchmarking.md#view-lifetime)
to check first use and reset separately from the ranked trees.

Moving pending and cached partial damage out of line and grouping
accessibility state saved 525,232 mounted bytes on the cold tree.
The intermediate runs (`rd21a`, `rd21b`) reduced its cycle median to
19.45 / 19.38 ms but raised first-edit p99 to 46.89 / 45.89 µs.
Using the first child ID and count as an index for up to eight consecutive
siblings kept lookup constant time. Materialize positions on a gap,
reorder or wider sequence. This step (`rd22a`) brought the cycle to
17.82 ms and first-edit p99 to 20.58 µs. The final pair also shared
adoption checks, reused validated positions for fresh groups and skipped
empty callback and animation registries during teardown. No deferred
retirement or change to attachment generations was needed.
The four-child mount fell from 74 allocations and 13,568 bytes to
63 allocations and 11,808 bytes.

On 512 views, empty construction fell from 117 to 70 µs and release
from 132 to 120 µs. First label, empty display, first paint and reset
went from 49 / 193 / 360 / 254 to 46 / 182 / 343 / 241 µs. Initial group
attachment was 221 → 227 µs and detachment 489 → 489 µs. Drag setup and
clear rose from 230 / 143 to 248 / 183 µs. Recheck interaction storage
before grouping more capabilities. These are three-iteration headless
medians. The ranked fixtures insert one child at a time.

### Geometry transactions on Linux

Each [delivery](../../../frameworks/ui/Sources/NucleusUI/Layout/Delivery.swift)
validates the attachment and membership revision before using native
child indices. Commit frames in callback order. Only an actual frame
write contributes damage. Keep clipping, action policy, custom
arrangement and text input invalidation per view. Share the parent
reference and ancestor propagation until the parent changes or an
observer needs the committed prefix.

Each parent retains one contiguous interval of dirty child indices
(two 32-bit bounds). Mixed and disjoint edits use IDs. Layer traversal
merges the interval with sorted sparse indices in native order and
visits overlaps once. A structure mutation discards the interval and
requires a full child walk. A rejected publication retains damage
for retry. Only acceptance clears it. Classify frame changes and clip
display damage in NucleusGeometry, where the rectangle representation
is visible. Skip duplicate frame requests while one is pending.

### In-place frame commits on Linux

Keep the committed frame through detachment. Call a custom override
once, commit only the accepted rectangle and end the modifying access
before callbacks. Keep the candidate snapshot separate from the
accepted cache through rejection and retry.

Run [arranged publication](../../graphics/render-benchmarking.md#arranged-geometry)
with the same workload on Phase 19 and Phase 20. Both headless builds
matched 41 keys on Linux CPU 6. These three-iteration medians in µs
check for displaced work. They cannot establish a timing lead. The
first read includes collecting an array and the layer readback checks
all committed frames. Neither sample measures GPU presentation.

| Phase | Initial publish | Layout | First reads | Changed publish | Consume layers | Clean publish |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 19, run 084734 UTC | 1,097 | 59 | 3 | 910 | 46 | 2 |
| 20, run 090230 UTC | 1,119 | 55 | 4 | 918 | 46 | 2 |

Both authored 257 initial snapshots and 256 changed snapshots and
property updates. Neither emitted another snapshot or transaction on
the clean pass. All layers were released. The later
[publication comparison](../../graphics/render-benchmarking.md#validation-and-acceptance)
measures the same change through render-model acceptance.

### Sibling translations on Linux

An exact `View` can accept a translation directly when its
size matches, an outstanding frame request covers it, text input has
no active client and neither an action policy nor a cancellation needs
recording. Write only the moving axes from the finite absolute target.
Adjacent writes can differ in direction and magnitude. Preserve individual
generations and finish the parent damage interval before calling any
override. A resize, exit, policy change or gap splits
the run. No extra index, view field or delayed work survives delivery.

On CPU 6, [sibling translations](../../graphics/render-benchmarking.md#sibling-translations)
passed three times with the same headless binary. Each run matched
41 planned keys. With no reads, first of 256 fell from 4.27 to
3.34–3.48 ms and wrap from 4.39 to 3.39–3.68 ms over 128 edits.
Sparse and complete reads also improved on both. With publication and
layer reads over 64 edits, first of 256 changed from 63.27 to
65.04 / 59.98 / 62.27 ms and wrap from 60.58 to 62.53 / 57.88 / 59.86 ms.
The initial slowdown did not repeat. Keep publication open. The
[arranged geometry control](../../graphics/render-benchmarking.md#arranged-geometry)
measured 919 → 912 µs for changed publication, 47 µs for readback and
2 µs for clean publication in the first run.

The earlier uniform-shift experiment compared Phases 23 and 24 on Linux x86_64 CPU 6. Both headless
runs matched 41 keys. Each cell gives the before and after median in
ms over three iterations. The first three columns time 128 alternating
edits. The last times 64 including publication and all layer reads.
The controls cover both directions. They exclude GPU presentation.

| Plain views | No reads | Four reads | All frames | Through layer reads |
| --- | ---: | ---: | ---: | ---: |
| First of 256 | 5.694 → 4.263 | 5.742 → 4.258 | 6.202 → 4.698 | 62.305 → 60.769 |
| Bar reorder | 4.363 → 4.275 | 4.364 → 4.371 | 4.465 → 4.417 | 14.565 → 14.542 |
| Window rotation | 3.087 → 2.907 | 3.066 → 2.947 | 3.127 → 3.018 | 10.477 → 10.457 |
| Wrap resize | 5.214 → 4.351 | 5.230 → 4.310 | 5.719 → 4.844 | 59.107 → 57.934 |

### Measurement reuse

Run the non-timed [replay](../../../collider/internal/layoutbench/replay.go)
on each host with the same `host` setting. It supplies the 96 labels,
edits and pinned HarfBuzz callback from `shaped`. Keep this probe
independent of flex line breaking. The row passes unconstrained inline
space to labels. A separate paragraph measures under the actual width.

```sh
collider build layout.replay.$host --output layout.replay.$host:record=.nucleus/labels.csv
```

Both hosts returned these counts. Each query made one shaping call.
The paragraph changed from 16 to 32 logical points high and back.

| Step | Width | Label queries | Label shapes | Paragraph queries | Paragraph shapes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mount | 320 | 96 | 96 | 1 | 1 |
| Replace Office | 320 | 1 | 1 | 0 | 0 |
| Narrow | 224 | 0 | 0 | 1 | 1 |
| Restore Office | 224 | 1 | 1 | 0 | 0 |
| Widen | 320 | 0 | 0 | 1 | 1 |
| Clean | 320 | 0 | 0 | 0 | 0 |

### Separate measurement and placement on Linux

Repeat the [solver tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
with intervening queries, two consecutive edits, 80 distinct widths,
direction and environment changes, intrinsic grid tracks and both
baselines. Compare changed identities and geometry with fresh trees.
A clean scheduled root reads no children. Size-only and repeated queries
publish nothing. Require one cache hit on the repeated query.

Each node keeps the answer it was placed with, its latest answer and the
last answer to each other kind of question. Sharing one answer let inbox
queries evict layout's own work. Keeping more than one per kind repeated
no expensive measurement on any trace. Reopen with a trace whose
repeated leaf calls cost a visible share of a flush.

Run the [generated trees](../../../frameworks/ui/Tests/UITests/GeneratedLayoutTests.swift)
for any change to a container. Each history edits styles, content,
visibility, order and membership, then compares the edited tree with a
fresh one after every step. Its named seeds once kept an outdated answer.

## Public module boundaries

Check the [public authoring client](../../../integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift)
and [browser fixture](../../../integration-tests/wasm-app/main.swift) on Linux.
Use the [baseline procedure](../../architecture/system-architecture-qualification.md#baseline-review)
for any public change. Migrate former standalone consumers with the
[SDK instructions](../../../sdk/package/README.md).

```sh
host=linux-x86_64
collider graph NucleusApp --platform linux
collider build test.UITests.$host test.wasm-app.$host test.PublicSourceContractTests.$host sdk.release-check.$host
```

Check fractional placement after a resize, a percentage edit and a clean
repeat through `import Nucleus`. The [algorithm tests](../../../frameworks/ui/Tests/UITests/LayoutAlgorithmsTests.swift)
exercise limits, positioning, intrinsic sizing, baselines and track
placement. The [solver tests](../../../frameworks/ui/Tests/UITests/LayoutSolverTests.swift)
drive real views, including bounded stretch probes, grid remeasurement,
overflow, invalidation and partial eviction. Compare changes against
fresh views in the [seeded replay](../../../frameworks/ui/Tests/UITests/LayoutReplayTests.swift).
Keep arranged and manual ownership, reentrant measurement, lifetime
and delivery checks in [UI tests](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift).

### Module and consumer checks

Run [Collider's invalidation matrix](../../collider/collider-build-qualification.md#invalidation-matrix)
before and after a module change. Compare target paths, plans,
resolved keys and run records for a warm repeat, each edit and restoration.
Record build time and executable size. Before integration NucleusUI
depended on the standalone solver and had no path to the owned tree.
Both modules are now absent from the graph.

| Edit after the move | Expected effect |
| --- | --- |
| Internal solver body | Rebuild NucleusUI. Relink and rerun affected UI, shell, app and layout clients. Check importer reuse against the actual serialized module inputs. Preserve independent reference binaries. |
| Public style or result | Check affected importers, SDK staging, public surface, documentation, browser and platform consumers. Preserve unrelated frameworks. |
| Reference engine or report | Rerun the affected comparisons. A report-only edit can reuse raw samples. Preserve shipping products. |
| NitroUI adapter after binding | Recheck mixed consumers. Preserve Swift-only clients. |

Run the [application lifetime cases](../../architecture/system-architecture-qualification.md#application-lifetime-and-native-layout),
Linux shell panel tests, [browser replay](../../platforms/web/web-platform-qualification.md#browser-application-host)
and affected Android checks. Review source and any required ABI descriptors
under the [current policy](../../architecture/system-architecture-qualification.md#baseline-review).
Verify [staged consumers](../../collider/collider-build-qualification.md#native-sdk-delivery)
and linker inputs. A Swift application using `Nucleus` must see the
documented view values and one solver in NucleusUI. Neither retired
product, a reference engine nor NitroUI belongs in that application.
After binding, verify the same solver in a mixed application. Record
macOS checks as outstanding until they run on that host.
