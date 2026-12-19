# Native layout qualification

Compare engines only on traces that produce the same geometry. Keep the
cost of a logical solve separate from pixel alignment and from applying
frames to live views. Use each host's own results to budget Swift layout.

## Integrated redesign checks

Use the live NucleusUI hierarchy to decide whether the
[Aufbau and NucleusUI performance redesign](aufbau-performance-redesign-plan.md) meets
the cost gate. Start with the [Linux scorecard](#linux-scorecard).
Use the [controls](#run-the-controls) to reproduce a comparison and
the [gap review](#competitive-gap-review) to qualify a change.

### Linux scorecard

**Cost gate open.** Linux x86_64, Swift 6.4.4, CPU 6. The latest accepted
pair covers [dirty paths through retirement](#latest-accepted-results).
Each triple gives wins / losses / unresolved against all applicable
controls. A repeated win requires the same operation to win twice.

| Comparison | First | Repeat | Repeated wins |
| --- | ---: | ---: | ---: |
| Live common | 5 / 28 / 3 | 5 / 28 / 3 | 5/36 |
| Live grid | 2 / 4 / 0 | 2 / 4 / 0 | 2/6 |
| Same views common | 19 / 8 / 9 | 19 / 8 / 9 | 19/36 |
| Same views grid | 4 / 0 / 2 | 4 / 0 / 2 | 4/6 |
| Solver common | 12 / 21 / 0 | 12 / 21 / 0 | 12/33 |
| Solver grid | 3 / 2 / 1 | 3 / 3 / 0 | 3/6 |

The median live p50 ratio to the fastest reference on each common
operation changed from 2.066× / 2.120× to 2.081× / 2.125×. Live common wins
against individual providers were 10 / 10 versus unrounded Taffy, 15 / 15
versus Taffy 1×, 14 / 14 versus Starlight and 18 / 18 versus Yoga. A loss against any
provider counts as a combined loss. Otherwise a single unresolved pair
prevents a win. Exclude diagnostic rows. Grid compares both Taffy modes.
Starlight and Yoga have no ranked grid support at these pins.

The [frozen budgets](#swift-solver-targets) cover 38 operations.
37 passed both percentiles twice. Resume macOS confirmation after
Linux leads all 36 common and six grid operations in the original live
comparison. Closing the gate also requires all 38 budgets on each host.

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

Preserve the [original integrated comparison](#integrated-qualification-on-linux)
and the [retained engine baseline](#retained-engine-baseline) through
[final qualification](aufbau-performance-redesign-plan.md#phase-16--final-qualification).
Use the same fixture inputs, engine pins, timing boundaries, CPU affinity
and paired decision rule. Record any changed build policy or adapter
and repeat its baseline before attributing a difference to Aufbau.

| Linux measure | Original integration | Retained engine | Final target |
| --- | ---: | ---: | ---: |
| Same views, common | 10/36 | 18/36 | 36/36 |
| Solver only, common | 3/33 | 12/33 | 33/33 |
| Live against retained frames, common | 2/36 | 4/36 | 36/36 |
| Live against retained frames, grid | 1/6 | 1/6 | 6/6 |
| Original live budgets | 28/38 | 37/38 | 38/38 |

Keep the current pair, the retained engine reports, the two [fixed controls](#aufbau-redesign-results-on-linux)
and evidence used by open investigations. At each accepted phase replace
the current tables and linked reports together. Keep new failure modes,
tests and reopening conditions with their checks. Leave superseded
experiments in repository history. Never overwrite the frozen targets.

### Retained engine baseline

The completed retained computation work established the starting point
for the performance redesign. Keep these checks when changing the handoff.

- [Placement](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
  evaluates eligible lines across containers. Validate offers, limits,
  wrap breaks, grid contributions and membership before dependent writes.
  Fall back to iterative evaluation without repeating a measurement.
  Percentage resize fell from 22 to 15 state accesses and 341-view resize
  from 86 temporary child plans to zero.
- [Geometry records](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutState.swift)
  keep simple frames inline and share immutable extended geometry.
  Records shrank from 632 to 504 bytes. [Attachment storage](../../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift)
  reserves siblings and their index together. Whole-root adoption installs
  fresh generations and releases the source store as a unit. Test partial
  moves and surviving members separately. Mount allocations fell from
  20,374 to 17,645 at that step without gaining a lifetime win.
- Repair independent lines in native order and preserve unrelated
  regions. Full-feed visits fell from 256 to 128. Reorder, detach and
  window recycling stopped building temporary child plans. Verify
  query isolation, baseline and overflow dependencies, changed ordinals
  and attachment validity after callbacks.
- Keep [measurement policy](#measurement-opportunity) until replay shows
  expensive recoverable misses. A clean root skips tracing and solving.
  Dirty single branches avoid the scheduling stack.

The Linux reference pair is `entrypath78` and `entrypath78b`, with
`entrypath78v` and `entrypath78w` for identical views. Phase numbers
in those measurements refer to the completed retained computation work.

Keep clean checks before tracing. Resume a scheduled branch only under
the same root attachment and raw input. Delay plan storage until direct
evaluation declines. Keep four pending entries inline and spill wider
batches. Revisit the cold path separately from warm edits. The earlier
supplemental run `entrypath78c` measured 19.17 / 59.39 µs on cold first
edit and passed only 32/38 budgets. Retain both original runs below.

- `entrypath78-cpu6` [solve](../../../integration-tests/layout/Reference/solve-entrypath78-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-entrypath78-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-entrypath78-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-entrypath78-linux-x86_64.csv).
- `entrypath78b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-entrypath78b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-entrypath78b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-entrypath78b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-entrypath78b-linux-x86_64.csv).
- `entrypath78v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-entrypath78v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-entrypath78v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-entrypath78v-linux-x86_64.csv).
- `entrypath78w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-entrypath78w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-entrypath78w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-entrypath78w-linux-x86_64.csv).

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

### Latest accepted results

Linux x86_64, Swift 6.4.4, CPU 6. Compare grouped scheduling
(`rd43a` / `rd43b`) with [dirty paths through retirement](aufbau-performance-redesign-plan.md#phase-6--shorten-the-first-dirty-path)
(`rd90a` / `rd90b`). Median live p50 reduction across 42 operations
was 3.9% / 3.5%. The controls also moved. Combined live leads held
on exactly the same operations.

#### Clean entry

Grouped scheduling reduced clean flushes from 49–53 to 34–35 ns in
Phase 4. The latest whole clean calls cost 85–96 ns, up to 8 ns more
than before. The isolated root, member and manual flushes still take
3 / 47 / 3 ns in the first diagnostic run. Track and span calls lead.
Tree remains unresolved. Bar, shaped text, words and wrap lose.
Keep driver access and clocks charged. Reopen only if a repeatable
increase can be isolated inside the flush.

#### Dirty controls and lifetime

| Live operation | Prior p50 µs | Current p50 µs | Current p99 µs |
| --- | ---: | ---: | ---: |
| Cold mount | 14,828 / 14,986 | 13,498 / 13,528 | 14,460 / 13,913 |
| Cold first edit | 14.84 / 16.24 | 14.63 / 14.76 | 20.65 / 18.85 |
| Cold removal | 1,911 / 1,919 | 1,912 / 1,913 | 1,982 / 2,017 |
| 341 leaf | 3.86 / 3.89 | 3.44 / 3.43 | 4.01 / 4.13 |
| 341 resize | 69.62 / 69.69 | 65.82 / 65.64 | 79.56 / 73.59 |
| First of 256 | 29.07 / 29.07 | 27.57 / 27.56 | 32.27 / 32.49 |
| Full feed | 170.19 / 170.04 | 159.49 / 159.82 | 178.09 / 176.04 |
| Feed removal | 69.65 / 69.80 | 70.21 / 70.18 | 89.76 / 84.41 |
| Limits grow | 3.10 / 3.10 | 2.92 / 2.92 | 3.07 / 3.32 |
| Percentage resize | 4.48 / 4.48 | 4.22 / 4.23 | 5.43 / 5.39 |
| Bar reorder | 9.68 / 9.67 | 9.26 / 9.27 | 11.38 / 11.21 |

Adding mount, first edit and removal within each cold cycle reduced
p50 from 16.76 / 16.93 to 15.43 / 15.46 ms and p99 from 17.90 / 17.91
to 16.51 / 15.88 ms. For 341 views p50 fell from 865 / 866 to
803 / 801 µs and for feed from 528 / 527 to 495 / 496 µs. Cold mount
still made 14,902 allocations. Median residual heap was 31,952 bytes
twice. The feed removal tail passed its 99.15 µs budget twice.

#### Structural review

The 341 leaf edit saved 461 ns on repeat against the previous
554 ns opportunity estimate. Against unrounded Taffy the paired
advantage was 106–146 ns, below the 178 ns threshold. It moved from
a loss to unresolved. Cold first edit beats the live controls but
still misses both 7.409 and 8.942 µs targets. The edit sizes one node
with 13 state accesses and two scheduler visits. Keep first use
separate from sustained edits.

At live p99 the matched mutation and layout intervals were 2.15 + 18.50
and 3.38 + 15.48 µs. The repeat led unrounded Taffy by 2.23–2.68 µs
against a 1.64 µs threshold. In split runs cold first solve regressed
2.2% / 6.1% to 12.33 / 13.17 µs. The [implementation comparison](#implementation-comparison-on-linux)
separates runtime overhead from first-touch memory.

Solver leads stayed on the same operations. The median common ratio
fell from 1.466× / 1.448× to 1.424× / 1.423×. Beyond the same-view
gaps, investigate cold mount, first edit, single feed row, bar detach
and reorder, both recycling directions and intrinsic tracks in solve.
The seven clean rows measure entry and clocks.

#### Implementation comparison on Linux

These diagnostic runs compare implementations and never enter the
scorecard. Each engine replayed one trace on CPU 6 with an i9-13900KF,
Swift 6.4.4 and Taffy 0.17.0, beside ordinary desktop activity. Values are
medians of pooled edits over three processes, without paired intervals.
The ablations matched Aufbau's frames and the ports matched Taffy's on
every trace below.
Build flags and temporary edits produced the ablations, so repeating one
means reapplying it. The port became the [solver candidate](#solver-candidate),
which Collider builds.

| Edit and layout, µs | Aufbau | No side tables | Unchecked access | Both | Taffy | Starlight | Swift port |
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
therefore costs the same order of time outside Aufbau.

Work counts for one full feed edit show why skipping is not the gap:

| Per edit | Aufbau, both | Taffy | Starlight |
| --- | ---: | ---: | ---: |
| Container evaluations | 65 | 129 | 65 |
| Instructions in the solver | 706,591 | 1,077,721 | 851,182 |

Style edits add 30.3 µs to full feed against 3.7 for Taffy and 1.3 for
Starlight, and 14.6 with both ablations. With both, a quarter of solver
instructions still copy values through witnesses and `memcpy`.

Cold mount with both ablations runs 23.3 million solver instructions
against 26.0 million for Taffy, yet takes longer. Repeating the mount in
one process takes 1,505 against 1,136 µs. First use therefore adds
505 µs to Aufbau and 68 to Taffy, over half of the remaining gap.
Aufbau's whole run takes 3,840 page faults against 1,929.

The baseline column predates [View links](#view-links-without-side-tables).

#### Solver candidate

The [candidate](../../../integration-tests/layout/Benchmarks/LayoutCandidate/Flex.swift)
follows Aufbau's rules instead of CSS. One noncopyable tree passes down
by `inout`. It moves back to its host around every measurement callback,
so a callback can query or edit while no access is open, and edits wait
for the end of the pass. Each line keeps its items and running totals.
Priorities order the sharing of a line. A custom container sizes and
places its children through a callback, and an edit below it measures no
unaffected leaf. Adding both left the geometry of every trace unchanged
and moved full feed from 16.3 to 17.4 µs, the largest change. The table
predates them.

[Its tests](../../../integration-tests/layout/Tests/LayoutCandidateTests/LayoutCandidateTests.swift)
lay out 400 generated trees through 12 steps of edits, beside the same
tree of real views. Frames are identical. Leaves are measured no more
often in total than Aufbau measures them. Before it followed Aufbau's
rules, the port measured an edited text 10 times where Aufbau measures
once, which the traces could not show because their content is free.

`benchmark.layout-candidate.linux-x86_64` compares one driver per engine
on CPU 6 over 20 launches, 300 for cold. Solve medians in µs:

| Edit and layout | Candidate | Aufbau | Taffy | Starlight |
| --- | ---: | ---: | ---: | ---: |
| Limits grow | 0.41 | 1.32 | 0.55 | 0.86 |
| Percentage resize | 0.44 | 1.81 | 0.73 | 1.13 |
| First of 4 | 0.31 | 1.41 | 0.72 | 1.03 |
| First of 256 | 2.61 | 4.97 | 17.66 | 41.26 |
| Last of 256 | 0.25 | 1.39 | 17.69 | 41.81 |
| Single feed row | 0.88 | 4.62 | 4.69 | 14.82 |
| Full feed | 15.95 | 85.15 | 55.48 | 48.04 |
| 341 leaf | 0.87 | 1.77 | 3.14 | 20.01 |
| 341 resize | 16.91 | 20.19 | 44.12 | 72.78 |
| Cold mount | 791 | 2,298 | 1,214 | 1,342 |
| Cold first edit | 5.83 | 11.19 | 6.77 | 292.12 |

Treat the lead over Aufbau as an upper bound. The candidate's views are
plain objects with a flat style, where Aufbau compiles authored styles
and reads real views. It omits baselines, overflow, visibility, wrap,
right to left, aspect ratio, absolute children and grid. The clean row
ties. Construction, removal and delivery are not comparable.

The remaining 0.27 µs on limits and 0.53 µs on percentage resize have
no demonstrated cause. Do not optimize them before Phase 11 finds one.

#### View links without side tables

`ViewLink` replaces `weak` for references that every View or container
carries. It reads as nil from the start of the final release, on any
thread, without moving the View's reference counts out of line. It calls
the runtime's `swift_tryRetain` through `ObjectLivenessC`, the only module
in the `swift-runtime` domain. An unowned reference keeps the address
valid. Use `weak` everywhere else.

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
runs. If the symbol or its behavior changes, store `weak` in `ViewLink`.
Reconsider it when Swift offers a weak reference without a side table.

#### Delivery and publication

First of 256 delivered 256 writes, including 255 translations.
Instrumented arrangement took 36.78 / 36.34 µs including 9.66 / 9.60
in geometry effects. Two remaining hooks took 41 / 40 ns. Full feed
delivered 96 writes with 3.78 / 4.24 µs in geometry effects and
97 hooks taking 2.35 / 1.87 µs. These nested probes include clock
overhead. Use the split driver for [delivery attribution](#frame-delivery-attribution).

Resolving parent and ordinal together and checking existing damage
first (`rd100a` / `rd100b`) reduced the first-of-256 geometry probe
to 9.20 µs in the first trial. Whole live p50 rose from 27.57 / 27.56
to 27.68 / 27.68 µs. Wrap resize also rose slightly. Feed improved
less than 1%. Discarded the trial. A regression test clears damage
mid-delivery and requires the next sibling to start a fresh range.
All seven independent headless publication checks passed, including
arranged first of 256 at 2.371 ms for the publication benchmark.

On the same Views the median common ratio improved from 0.745× /
0.733× to 0.732× / 0.718×. The 341 resize regained a repeated lead.
On repeat its paired advantage over unrounded Taffy was 32.38–32.66 µs
against a 4.90 µs threshold, previously 70.99 µs. Reference variance
matters. All seven clean calls remain unresolved.

| Active common same-view gaps | Repeat evidence and next experiment |
| --- | --- |
| Three limits, percentage resize, first and last of four | Estimated savings to lead were 463–508, 964, 81 and 258 ns respectively. Test retaining inputs through assignment. |
| Full feed | Solve including mutation took 106.70 versus 47.83 µs. Test carrying changed operands through each line. |
| Feed and 341 mount | Need 50 and 61 µs. Test range reservation and charge initialization. |
| Cold, feed and 341 removal | Need 314, 11 and 19 µs. First diagnostic retirement alone took 376, 15 and 24 µs. Trace survivor preservation and shared destruction separately. |

For the same-view mount, first edit and removal cycle Aufbau took
15.58 / 15.61 ms against unrounded Taffy at 17.01 / 17.06 ms on cold,
812 / 812 µs against 782 / 782 on 341 views, and 502 / 502 µs against
Starlight at 490 / 490 on feed. These descriptive medians include
ordinary View lifetime and external engine teardown. All drivers
benefit from forwarding the known parent on attachment. Keep cycle
results separate from ranked operations.

Work after placement exceeded the entire fastest live reference on
14 then 13 of 32 mounts and edits, previously 17 twice. Both runs
include feed and 341 mount, full feed, limits, percentage resize,
first of four and 256, bar detach and reorder, wrap leaf and intrinsic
tracks. Last of four crossed only on the first run. On repeat first
of 256 spent 22.51 µs after placement versus 17.98 µs for the reference.
For remaining live losses, isolate cold construction, recycling and row
inputs, resize delivery on 341 and wrap, text hooks and span and track
assignment. Word resize remains unresolved. Removals include real Views.

#### Supplemental workloads

Median native total per non-warmup launch in µs including teardown.
Occupancy changes are inconclusive.

| Workload | Prior pair | Current pair |
| --- | ---: | ---: |
| nested-stretch-4 | 4441 / 4425 | 4193 / 4192 |
| nested-wrap-4 | 3566 / 3559 | 3419 / 3409 |
| nested-grid-4 | 4137 / 4121 | 3942 / 3949 |
| nested-stretch-16 | 13109 / 13076 | 11449 / 11422 |
| nested-wrap-16 | 15407 / 15315 | 13891 / 13876 |
| nested-grid-16 | 15799 / 15737 | 14105 / 14048 |
| nested-stretch-64 | 82605 / 81860 | 60387 / 60463 |
| deferred-shrink | 23307 / 23297 | 21914 / 21958 |
| freeze-16 | 4293 / 4268 | 4083 / 4087 |
| freeze-64 | 14582 / 14464 | 13866 / 13815 |
| freeze-256 | 55473 / 55169 | 52430 / 52626 |
| occupancy-32 | 773 / 767 | 766 / 765 |
| occupancy-128 | 783 / 778 | 785 / 778 |
| occupancy-1024 | 604 / 596 | 602 / 599 |
| content-rows | 31636 / 31660 | 30236 / 30215 |
| inbox | 43360 / 43372 | 41638 / 41644 |
| drag-wrap | 3555 / 3563 | 3511 / 3519 |
| drag-limits | 651 / 666 | 637 / 635 |
| drag-percentages | 1026 / 1039 | 985 / 989 |
| local-wrap | 7819 / 7846 | 7504 / 7503 |

Both runs matched 181 check keys, 194 report keys and 146 workload keys
after replanning. Direct, Chromium, shaping and ordered replay records
matched byte for byte. Across 931 diagnostic steps the approved path,
line and scheduling changes saved 318 state accesses, 268 child reads,
134 record page accesses, 586 host calls, 412 scheduler visits and
79 invalidation visits. All 32 clean steps skipped solver, writes and
hooks. Ranked clean calls allocated nothing. UI passed 890 tests in
83 suites. The app, browser, embedder, shell, editing and SDK consumer
checks passed with 206 matching keys. Both exports matched the measured
reports byte for byte.

- `rd90a-cpu6` [opportunities](../../../integration-tests/layout/Reference/opportunities-rd90a-linux-x86_64.csv), [opportunity detail](../../../integration-tests/layout/Reference/opportunity-detail-rd90a-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-rd90a-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/scorecard-rd90a-linux-x86_64.csv), [solve](../../../integration-tests/layout/Reference/solve-rd90a-linux-x86_64.csv), [solve scorecard](../../../integration-tests/layout/Reference/solve-scorecard-rd90a-linux-x86_64.csv), [views](../../../integration-tests/layout/Reference/views-rd90a-linux-x86_64.csv), [views scorecard](../../../integration-tests/layout/Reference/views-scorecard-rd90a-linux-x86_64.csv), [views adapter](../../../integration-tests/layout/Reference/views-adapter-rd90a-linux-x86_64.csv).
- `rd90b-cpu6` [opportunities](../../../integration-tests/layout/Reference/opportunities-rd90b-linux-x86_64.csv), [opportunity detail](../../../integration-tests/layout/Reference/opportunity-detail-rd90b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-rd90b-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/scorecard-rd90b-linux-x86_64.csv), [solve](../../../integration-tests/layout/Reference/solve-rd90b-linux-x86_64.csv), [solve scorecard](../../../integration-tests/layout/Reference/solve-scorecard-rd90b-linux-x86_64.csv), [views](../../../integration-tests/layout/Reference/views-rd90b-linux-x86_64.csv), [views scorecard](../../../integration-tests/layout/Reference/views-scorecard-rd90b-linux-x86_64.csv), [views adapter](../../../integration-tests/layout/Reference/views-adapter-rd90b-linux-x86_64.csv).

### Aufbau redesign results on Linux

In [redesign Phase 25](#dependencies-across-edits-on-linux) Aufbau
led 18/36 common operations on identical views, 11/33 in the solver
and 3/36 against retained frames. It met 33/38 live budgets twice.

### Integration on Linux

NucleusUI absorbed the solver and retired both standalone modules.
The view hierarchy owns identity and order. Each root owns compiled
rules, cached measurements, dirty paths and scratch storage. Validate
root transfers and the [module graph](#module-and-consumer-checks)
whenever ownership changes.

### Integrated qualification on Linux

The original integration's Phase 11 repeated the release lanes on CPU 6 with Swift 6.4.4. All
372 tasks matched the warm plan, including the staged SDK consumer,
application, shell, UI tests, browser and validation adapters. The four
Phase 7A replays matched byte for byte.

- `qual04-cpu6` [retained](../../../integration-tests/layout/Reference/retained-qual04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-qual04-linux-x86_64.csv).
- `qual04-cpu6` [solve](../../../integration-tests/layout/Reference/solve-qual04-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-qual04-linux-x86_64.csv).
- `qual05r1-cpu6` [retained](../../../integration-tests/layout/Reference/retained-qual05r1-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-qual05r1-linux-x86_64.csv).
- `qual05-cpu6` [solve](../../../integration-tests/layout/Reference/solve-qual05-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-qual05-linux-x86_64.csv).
- `same02-cpu6` [same views](../../../integration-tests/layout/Reference/views-same02-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-same02-linux-x86_64.csv) and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-same02-linux-x86_64.csv).
- `same03-cpu6` [same views](../../../integration-tests/layout/Reference/views-same03-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-same03-linux-x86_64.csv) and [adapter replay](../../../integration-tests/layout/Reference/views-adapter-same03-linux-x86_64.csv).

### Dependencies across edits on Linux

Retaining grid dependencies removed 64 measurements per track resize
without changing frame writes across 931 steps. This is the cumulative
control for direct evaluation. The paired runs met 33/38 live budgets,
led two live grid operations and led one solver grid operation twice.

- `inputs25-cpu6` [solve](../../../integration-tests/layout/Reference/solve-inputs25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-inputs25-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-inputs25-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs25-linux-x86_64.csv).
- `inputs25b-cpu6` [solve](../../../integration-tests/layout/Reference/solve-inputs25b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/solve-scorecard-inputs25b-linux-x86_64.csv), [retained](../../../integration-tests/layout/Reference/retained-inputs25b-linux-x86_64.csv) and [scorecard](../../../integration-tests/layout/Reference/scorecard-inputs25b-linux-x86_64.csv).
- `inputs25v-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-inputs25v-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-inputs25v-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-inputs25v-linux-x86_64.csv).
- `inputs25w-cpu6` [comparisons](../../../integration-tests/layout/Reference/views-inputs25w-linux-x86_64.csv), [scorecard](../../../integration-tests/layout/Reference/views-scorecard-inputs25w-linux-x86_64.csv) and [adapter costs](../../../integration-tests/layout/Reference/views-adapter-inputs25w-linux-x86_64.csv).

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

Export accepted CSVs with Collider's `--output`. Reuse the exact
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

The `layout-solve` configuration adds only `-DLAYOUT_SOLVE` to release
Swift flags. `RetainedSolve` records the end of logical placement before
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
one engine at a time. Skip Aufbau work when a reference owns layout.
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

| Group | Operations | Latest repeated leads | Objective |
| --- | ---: | ---: | --- |
| Common edits, mount and removal | 31 | 19 | 31 leads |
| Grid edits | 4 | 4 | 4 leads |
| Common clean calls | 5 | 0 | Preserve clean budgets and skip solving |
| Grid clean calls | 2 | 0 | Preserve clean budgets and skip solving |

Clean bar, tree, wrap, words, shaped text, tracks and spans bypass
both engines. Verify zero solver entries in the diagnostic replay.
Report each clean result, including unresolved comparisons. Recheck
this partition if scheduling, adapter behavior or fixtures change.
Keep teardown in the integration group even though solver timing
excludes it. Never apply this partition to the original live gate.

### Live view workloads

Use these local release tasks to attribute work in the retained host.
Keep the 15 cross-engine controls and their win counts fixed. The
[additional 20 workloads](../../../collider/internal/layoutbench/workloads.go)
use the [native constructors](../../../integration-tests/layout/Benchmarks/LayoutWorkloads/Workloads.swift)
and preserve default shrink and stretch except where the trace specifies
independent wrapping. Their timings include the
cost of the live hierarchy. They carry no competitor ranking.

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
separate process with the [allocation probe](../../../integration-tests/layout/diagnostics/memory.c).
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
stages or subtract independent percentiles. Measure [layer publication](incremental-ui-layer-publication-plan.md#phase-1--attribute-publication-cost)
separately. At each [structural review](aufbau-performance-redesign-plan.md#execution-order)
record the next experiment or reopening condition for each gap.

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

For each sample compute
`outsideSolverAndDeliveryNs` as flush less solver and delivery. This
includes the scheduler, hooks, setup and cleanup. Compute `otherSolverNs`
as solver less drain, first descent, sizing, refit and placement.
The first descent ends at the first container requiring redistribution.
Refit excludes nested sizing. Distribution measures the flex factor loop
inside sizing. Rule update includes compiling and storing an attached
style. Scheduling measures the root request following invalidation.
On mount, construction can also contribute to these inner clocks.

Count capacity growth on the affected branch stack, refit plan append
and delivery run append. `pathGrowthNs` times the triggering appends
inside the surrounding stages. `pathPrefixBytes` sums live element
strides at those growths. The allocator may grow in place. Keep that
logical volume separate from measured allocation counts, the number of
branches copied for sorting and the number of newly written plans.

For a [Tracy capture](../../../bindings/tracy/README.md), start at
`nucleus.layout.schedule` after the clean guard. Compare the inclusive
`nucleus.layout.evaluate` zone with its sibling `nucleus.layout.deliver`.
Within evaluation, `nucleus.layout.invalidate` drains pending edits and
`nucleus.layout.commit` covers placement, including any sizing it needs.
A measurement query can also drain edits outside evaluation. Do not
sum nested zones. Use the replay for per-node counts.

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
| One leaf, repeated edits to that leaf, siblings, then separate branches | Count enqueue attempts, unique attachments, merged paths, queue allocations and nodes visited to drain and reset the queue. Include a large clean sibling subtree. |
| Move between dirty roots, reorder, detach and reuse a slot before flushing | Check both old and new parent contributions, membership order and generations. Reject stale work and deliveries. |
| Three edited labels in separate fixed rows | Count rows measured, feed redistributions and siblings assigned when all rows absorb their edits. Grow the middle row, then change only a baseline or visible overflow. Compare clipped overflow separately. |
| Edit and resize together | Change percentage bases, direction and environment. Check the final text width, both baselines and assignments against a fresh solve under the new offer. |
| Default flex and wrap | Cross the shrink threshold in both directions, change the tallest child, reorder and reverse. Record the first line revisited, lines rebuilt, translated siblings and the point where reuse resumes. |
| Grid | Change one fixed cell, then an intrinsic or spanning cell. Count cells placed, tracks recomputed and width-sensitive measurements. Compare retained track storage with rebuilding occupancy. |
| Proposal dependencies | Change each axis, percentage base, direction and environment independently and together. Check nested queries, assignment after eviction, width-sensitive text and a descendant whose changed contribution crosses a line or track boundary. |

### Construction and delivery checks

Keep the [native timing boundary](#timing-boundaries) for ranking.
Use the [diagnostic replay](#replay-and-attribution) to separate
solver work from frame delivery. Instrumented times are for attribution only.

Count isolated slots, sibling ranges, frame writes, ancestor visits,
dirty child insertions, frame requests and actual host notifications.
Count scheduler visits separately from solver visits and hook calls.
Check the [delivery buffer](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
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

For [ordered frame delivery](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity), pair the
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
the median. This charges mutation, assignment and ordered changes to
the handoff. Check the independent live and same-view runs for the
remaining flush, cleanup and impact on competitors.

Use `resultComparisons` for full logical publication checks. A pure
translation can compare just the origin. Count final assignments that
skip a sizing lookup in `assignedLeaves`. Count frame reads through
validated native ordinals and individual attachments in
`memberFrameReads` and `isolatedFrameReads`. Each reads a 32-byte
rectangle. Each isolated change or sibling range adds one 32-byte
entry. These are logical payloads. Use `deliveryBytes` for allocated
capacity, `recipientChanges` for arrangement calls and `directFrames`
for plain translations. Check order against the replay after every
membership change, including a failed range before a valid mixed slot.

For proven regions and fixed grid cells compare the complete logical
result, including insets, visibility, baselines and overflow. Check the
owner generation, membership revision and store before borrowing the
committed frame. Mixed slots retain their exact owner. End each page
read before the callback. Include interleaved descendants, repeated
writes, transfers, compaction and expired roots in the checks.

Across 931 steps, 29,074 changes needed 28,374 frame reads. The 700
changed roots had no recipient. The remaining writes included 28,198
arrangement calls and 176 direct translations. Final leaf assignments
removed 1,100 sizing lookups on 204 steps, all previously hits. No other
existing non-timing counter changed.

| Operation | Full comparisons | Skipped lookups | Entries | Frame reads / callbacks |
| --- | ---: | ---: | ---: | ---: |
| Full feed | 97 | 0 | 96 | 96 |
| Limits grow | 4 | 0 | 2 | 3 |
| Percentage resize | 5 | 3 | 3 | 4 |
| First of four | 2 | 0 | 1 | 4 |
| Track resize | 65 | 64 | 33 | 64 |
| Spanning grid resize | 33 | 0 | 33 | 32 |

Carrying a parallel array of frames in `rd30a` preserved the replay
but raised cold delivery capacity from 76,704 to 335,616 bytes and added
an allocation to the first sparse edit. Live first of 256 rose from
30.11 to 31.69 µs and cold mount from 15.41 to 15.74 ms. Revisit only
if frame reads dominate and the destination can reuse existing storage.

### View construction and retirement on Linux

Keep every ranked View and charge destruction in the removal step.

Sum mount, first edit and removal within each cycle before computing
percentiles. Exclude intervening resizes from that sum while preserving
their effects on removal. Measure mounted heap, retained capacity,
peak usage and final release. Check a query during construction, a
surviving detached branch and a transfer between roots.

In the ordered delivery baseline, the instrumented cold mount spent
5.73 ms constructing 5,461 views and 7.76 ms attaching 5,460 of them.
Initialization and registration accounted for 0.63 and 0.36 ms inside
construction. Style assignment took 2.52 ms. Store retirement took
0.48 ms of 2.52 ms on removal. These clocks include probe overhead.
After Phase 2 the same diagnostic intervals measured 5.19 ms for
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

Each [delivery](../../../frameworks/ui/Sources/NucleusUI/Aufbau/Delivery.swift)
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
the clean pass. All layers were released. Follow the
[incremental UI layer publication plan](incremental-ui-layer-publication-plan.md)
before projecting layout savings onto rendering.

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
Exercise eviction inside a moving suffix and resize past the last
child's edge. A clean scheduled root must read zero rules and zero
children. Size-only and repeated queries must build zero assignments
and publish nothing. Require one cache hit on the repeated query.

Keeping two offers per mode reused a paragraph on width restore and
broke the shaping counts. A shared single offer let inbox queries evict
provisional layout work. Keep explicit queries and provisional offers
separate for each definite-axis combination. Share only the intrinsic
entry. Changing direction, environment or a resolved percentage can
require a fresh measurement even when the frame holds.

### Retained computation Phase 0 on Linux

Replanning all eight Phase 25 runs matched the stored keys. Use the
[diagnostic extract](../../../integration-tests/layout/Reference/retained-computation-attribution-linux-x86_64.csv)
to estimate removable work across 931 steps. The temporary history
probe increased page reads and storage. Exclude both from comparisons.
The [refit experiment](../../../integration-tests/layout/Reference/retained-computation-refit-linux-x86_64.csv)
isolated tuple metadata on the first cold edit.

The named result reduced allocation requests from five to one across
two fresh cold trials. A stack replay stopped in `swift_slowAlloc`
for the remaining 80 bytes. Reopen with a deeper runtime stack if
first-use cost remains material after reducing entry work.

#### Measurement opportunity

Replay each lookup against all earlier stored proposals on the same
attachment since invalidation. Compare with `hasSameInputs`. Keep
expired keys for classification only. Count misses with no history as
cold, matching expired inputs as invalidated, unseen inputs on a known
attachment as incompatible, and matches in current history as displaced.
Classify in that order with current matches taking precedence. Record
the requesting intent. The unlimited history deliberately ignores
capacity and intent isolation to bound potential metric reuse. A
container assignment still needs valid descendant work.

| Intent | Hit | Cold | Invalidated | Incompatible | Displaced |
| --- | ---: | ---: | ---: | ---: | ---: |
| Assignment | 25,776 | 13,692 | 393 | 3,574 | 2,709 |
| Provisional | 5,885 | 815 | 455 | 286 | 122 |
| Query | 193 | 0 | 10 | 109 | 0 |

Time the actual leaf call including constraints and baselines before
consulting history. Of 16,731 calls, 2,576 repeated a stored offer,
246 µs of 2,224 µs observed across this replay. These totals include
clock overhead and depend on fixture frequency. They bound direct
leaf work only. The repeating limits and percentages fixtures had
12 / 9 candidate calls. Continuous drags had one of 448 and zero of
579 respectively. Cold, both feed edits, four siblings and shaped text
had none. Freeze-256 had 765 of 1,280 (81 µs), content rows 475 of
804 (39 µs) and inbox 114 of 450 (10 µs).

Retained computation Phase 7 repeated the leaf check on its Phase 6 implementation.
Time each actual leaf call and compare its offer with earlier measured
offers since invalidation using `hasSameInputs`. The temporary shadow
cache gives displaced assignments a second chance only in unused
capacity after protecting the existing measurement slots. Mark a hit
as referenced, clear reference bits while advancing the eviction hand
and discard history on invalidation. Exclude probe storage from costs.

| Trace | Repeated / measured | Repeated time | Calls with spare space | Shadow hits |
| --- | ---: | ---: | ---: | ---: |
| Freeze 256 | 765 / 1,280 | 72.73 µs | 0 | 0 |
| Content rows | 475 / 804 | 40.41 µs | 0 | 0 |
| Inbox | 114 / 450 | 10.93 µs | 6 | 0 |
| Continuous limits | 1 / 448 | 0.11 µs | 0 | 0 |
| Continuous percentages | 0 / 579 | 0 | 0 | 0 |
| Shaped labels | 0 / 100 | 0 | 0 | 0 |

Separately, dropping consumed percentage bases and canonicalizing
equivalent definite bounds reduced alternate entry stride from 128
to 104 bytes. Peak alternate capacity fell from 38,016 to 30,888
bytes on inbox and 12,288 to 9,984 on content rows. Inbox totals
changed from 50.08 / 50.11 to 49.92 / 50.21 ms and content rows
from 38.62 / 38.43 to 38.36 / 38.60 ms. Reject the extra representation
until a memory limit or a repeatable speedup justifies it.

## Public module boundaries

Check the [retained SDK consumer](../../../integration-tests/sdk-consumer/Sources/RetainedLayoutConsumer/main.swift)
and [browser fixture](../../../integration-tests/wasm-app/main.swift) on Linux.
Use the [baseline procedure](../../architecture/system-architecture-qualification.md#baseline-review)
for any public change. Migrate former standalone consumers with the
[SDK instructions](../../../sdk/package/README.md).

```sh
host=linux-x86_64
collider graph NucleusApp --platform linux
collider build test.UITests.$host test.wasm-app.$host sdk.consumer.$host sdk.release-check.$host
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
Record build time and executable size. Before integration NucleusUI reached
AufbauCore directly and had no path to the owned tree. Both modules
are now absent from the graph.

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
