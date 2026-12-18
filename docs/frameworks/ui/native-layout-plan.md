# Aufbau native Swift layout plan

Status: active. Phases 1 through 3 are complete at NitroUI 0.6.1.
Phase 4 passed the native behavior checks with the original two modules.
Its cost gate remains open. Complete the [Aufbau redesign](aufbau-redesign-plan.md)
inside Phase 4. Optimize on Linux x86_64, then confirm on macOS once
the live engine leads the Linux comparisons. Keep the [frozen budgets](native-layout-qualification.md#swift-solver-targets)
for both hosts. This work belongs to [platform Phase 1](../nitro-ui/nitro-ui-platform-plan.md)
of the [NitroUI SDK sequence](../../README.md#nitroui-sdk).
Phase 5 lands in platform Phase 2 and Phase 6 in platform Phase 3.

## Invariant

NucleusUI owns one ordered [view hierarchy](../../../frameworks/ui/Sources/NucleusUI/ViewHierarchy.swift)
per connected root. Each child has one placement owner and one set
of results. Swift and React edits reach the same scheduler, measurement
and publication path. Swift applications use it without Nitro, Hermes
or Lynx. Keep Taffy, Starlight and Yoga in validation executables.
Starlight supplies reference behavior for shared NitroUI properties.

Phase 4 brought Aufbau inside NucleusUI and retired the standalone
products verified in Phases 2 and 3. Keep the numerical algorithms
testable independently of views. Expose the view-facing contract through
`Nucleus`. Judge performance through delivery to live views.

## Phase 1 — Establish expected behavior and cost

Run the [layout controls](native-layout-qualification.md#run-the-controls)
when the [platform pin](../nitro-ui/nitro-ui-upstream-compatibility-plan.md)
changes. Capture inputs
and results on macOS and Linux. Describe constraints, style, intrinsic
metrics and ordered edits once per fixture. Record intermediate results
so a failure identifies the first operation that diverged.

| Question | Reference |
| --- | --- |
| What must existing applications retain? | [Native layout contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity), UI tests, shell panels and an external Swift client |
| What do shared NitroUI properties mean? | The [Starlight provider](https://github.com/margelo/nitro-ui/tree/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-layout-starlight) at the selected pin with its defaults, resets, quirks and scroll behavior |
| How should a new standards-based feature behave? | Equivalent small HTML fixtures in pinned Chromium with explicit box sizing, direction, fonts and defaults |

Where defaults differ, define the values the authoring layer supplies.
Equivalent resolved styles and constraints must produce the same result
regardless of who created a view. Reduce conflicting results to a fixture
and resolve the behavior before implementing it. Record deliberate host
differences in the upstream comparison with a reason and a test.

### Comparative layout benchmarks

Run all ten [feed and tree operations](native-layout-qualification.md#workloads-and-timing)
from the [NitroUI comparison](https://github.com/margelo/nitro-ui/pull/623)
for every engine. Preserve the additional clean passes, warmed leaf edits
and wrapping cases. Compare the first edit after mounting separately
from sustained updates. The controls cover intrinsic invalidation, word
wrapping, ordered child edits, recycling, fanout and shared tracks.
They also cover flex shrink and limits, nested percentages and grid
spans containing flex rows. Run shaped text separately from the
deterministic word advances.
Keep the current `FlexView` results for the application comparison. Use
the [unrounded Taffy measurements](native-layout-qualification.md#swift-solver-targets)
to guide the first solver implementation. Retain the original baselines
alongside new measurements when a toolchain or fixture changes.

Build release executables through Collider on macOS and Linux. Pin
[Taffy](https://github.com/DioxusLabs/taffy) and use the Lynx Starlight
and [Yoga](https://github.com/margelo/nitro-ui/tree/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-layout-yoga)
revisions selected by NitroUI. Acquire sources on the host. Key each
executable by its inputs, including the Rust toolchain and locked crates
for Taffy, generated headers, compiler flags and enabled features. Keep
reference engines and their toolchains out of applications, SDK slices
and browser payloads.

| Comparison | Participants | Work timed |
| --- | --- | --- |
| Native flexbox | Live NucleusUI views, Taffy, Starlight, Yoga | Nested rows and columns, wrapping, grow and shrink limits, gaps, percentage sizes and measured leaves |
| Native grid | Live NucleusUI views and both Taffy modes | Intrinsic and fractional tracks, spans, auto-placement and nested flex content |
| Retained integration | Styled NucleusUI views across solver revisions | Identical edits through final frame assignment, including synchronization, measurement and result delivery |
| NitroUI provider | Swift adapter, Starlight provider and Yoga provider | Identical provider calls from style edits through solve and delivery of changed frames and insets |
| Application | Original Swift applications, migrated NucleusUI and mixed roots | Real text shaping, arrangement, publication and frame delivery |

Use each engine's native API and normal caches for the solver comparison,
including [TaffyTree](https://docs.rs/taffy/latest/taffy/tree/struct.TaffyTree.html)
for Taffy. Run the timed loop inside each executable. Decode the same
seeded tree description, constraints and edit trace before timing. Use
identical deterministic leaf metrics. Make defaults explicit, match box
sizing and direction, and compare unrounded logical frames after every
operation in an untimed replay. Repeat the provider checks with shaped
text to isolate font differences. Record precision and rounding settings.
Mark unsupported or divergent cases separately and exclude them from speed
claims. Never emulate grid with a different layout. A Swift correctness
failure still blocks its gate.

Capture cold construction, first layout, a clean pass, one edit, sustained
resize and teardown. Include a dense shell bar, wrapping text and a virtual
list. Replay text invalidation, insertion, removal and reordering on warm
trees. For incremental work use a root with four children per internal node
and six levels below the root, 5,461 views in all. Change one leaf's width
with fixed ancestor extents and independent branches. Repeat with wrapping
and shared tracks that must move siblings. Vary fanout separately from depth.

Time construction, mutation and invalidation, solve, result traversal and
destruction separately. Also time the interval from the first mutation to
reading the affected frames so eager and deferred work both count. Keep
full-tree checksums outside solver timing. In separate diagnostic runs
count measurements and allocations. Record peak bytes and retained bytes
after repeated updates and teardown.

Use the [sampling and reporting rules](../../graphics/render-benchmarking.md#acceptance-and-reporting)
on each host separately. Fix geometry tolerances, warmup, practical
thresholds and application budgets before testing Swift. Establish noise
with at least ten same-build pairs. Alternate run order for at least ten
fresh matched pairs against each reference. Retain raw samples, seeds,
versions, flags and host conditions. Report p50, p95, p99, maximum and
sample count per workload alongside paired differences and 95% intervals
resampled by independent pair. Call a lead or loss only when the interval
clears both noise and the practical threshold. Report unresolved comparisons
and investigate reproducible losses individually.

**Gate passed.** Chromium verified 15 fixtures, including the eight
independently shaped advances. Linux and macOS replayed all 69 supported
configurations, with exact frames and separate measurements of latency
and memory. Negative controls detected a changed axis, stale intrinsic
metrics, a missed frame and a stale grid span. Ten same-build pairs
per metric and 300 fresh launches per engine on the cold trace establish
the [comparison budgets](native-layout-qualification.md#swift-solver-targets).
Compare live views against these controls. Keep retired drivers as historical evidence.

## Phase 2 — Separate the solver from tree storage

Phase 2 established two public modules under `frameworks/layout/`.
The [redesign](aufbau-redesign-plan.md#phase-2--make-the-view-the-only-client)
replaced this initial distribution and host boundary in Phase 4.

### Public library

`AufbauCore` supplied layout values, a synchronous generic host,
sizing, placement, invalidation and cache policy. `Aufbau` re-exported
the core and supplied a tree with stable handles, ordered edits,
measurement and automatic invalidation. Both storage arrangements
used the same solver. NucleusUI adopted only the core.

### Independent consumption

Collider staged a SwiftPM package from the same sources as the SDK.
External consumers selected the core, the owned tree and both together.
They exercised a custom host, owned edits and shared type identity with
one linked solver. The [current checks](native-layout-qualification.md#public-module-boundaries)
exercise the integrated API through `Nucleus`.

### Solve and reuse

Separate a sizing query from final placement. Represent definite sizes,
available space, intrinsic minimum and maximum contributions and indefinite
percentage bases distinctly. Respect [native constraints](../../../frameworks/ui/Sources/NucleusUI/LayoutConstraints.swift)
on each axis. Use `Double` for logical coordinates. Keep invalid
numbers and foreign sentinel values out of the solver.

Borrow child access for the duration of the pass. Ask the host to measure
leaves under the actual proposal and supply first and last baselines at
the resolved size. Keep measurement free of geometry changes. Produce
parent-local frames, content insets and overflow extents for arrangement.
Bound scratch space and handle deep trees without exhausting the stack.

Cache sizing and placement separately. Include the proposal, percentage
bases, direction and relevant style, intrinsic, environment and child
revisions in reuse decisions. Bound entries per view across continuous
resize. Invalidate dependents when contributions change, including siblings
that share a flex line or grid track. Reuse clean subtrees when their inputs
remain valid. A translated subtree can keep its local layout.

Use the [shaped label replay](native-layout-qualification.md#retained-memory)
to distinguish line placement from text measurement. Reuse a label's
unconstrained advance when only its parent's line width changes. Count
both host queries and actual shaping calls. Pair this case with a
multiline leaf whose measured height depends on the proposed width.
Require a fresh measurement when that proposal changes.

**Gate passed.** Linux and macOS built all three
[product selections](native-layout-qualification.md#public-module-boundaries)
against the standalone package and the SDK. Both storage paths returned
identical geometry on both native hosts and Wasm. Synchronous main-actor
and value hosts passed. Incremental results and changes matched fresh
solves. A clean pass skipped child traversal and measurement. The
[shaping replay](native-layout-qualification.md#measurement-reuse)
distinguished unbounded advances from width-sensitive paragraphs.
Both [native baselines](../../architecture/system-architecture-qualification.md#baseline-review)
added only layout declarations. Row and column flow exercise the contract.
Flex, grid, positioning and comparative timing start in Phase 3.

## Phase 3 — Implement flex, grid and positioning

Both algorithms share one typed box model.
Resolve points, percentages, automatic and intrinsic sizes, minimum and
maximum constraints, aspect ratio, margins,
padding, borders, gaps, alignment and overflow. Support left-to-right and
right-to-left flow. Resolve containing blocks for static, relative and
absolute positioning. Distinguish a hidden view that reserves space from
one excluded from layout. Keep clipping and scroll offsets with the view.

- **Flex.** Form lines, distribute free space by grow and scaled shrink,
  freeze items at limits and redistribute. Handle reversed axes, wrapping,
  content distribution, stretch and first and last baseline alignment.
  Remeasure wrapped content after resolving its width.
- **Grid.** Resolve explicit and implicit tracks, placement, spans and
  auto-placement. Size fixed, content, bounded and fractional tracks from
  item contributions. Resolve rows against the resulting column widths.
  Bound implicit growth and check arithmetic before allocating storage.

Define termination for cyclic intrinsic and percentage dependencies using
the sizing rules for each algorithm. Keep CSS parsing, the cascade and
text shaping outside the engine.

The `AufbauCore` fixture host and `Aufbau` owned tree had separate
benchmark executables and measurement keys. They shared the fixture
generator and verification rules with the retained benchmark.

### CPU and GPU experiments

Start with scalar Swift and sparse invalidation. Profile wide sibling
groups and shared tracks after clean subtrees have been skipped. Use the
[fanout controls](native-layout-qualification.md#workloads-and-timing)
to distinguish sibling scans from changed-frame delivery. Inspect optimized
code before trying Swift SIMD on contiguous, independent dimensions or
bounds. Include packing, partial vectors and small groups in the comparison.
Preserve logical precision, ordering, line breaks and changed sets.

Keep Aufbau independent of [Highway](https://github.com/google/highway).
Reopen that choice only for a measured bottleneck that remains after the
Swift experiment. Compare one batched C++ call with the same Swift kernel
on both native hosts. Require a repeatable gain through frame delivery
after dispatch and data conversion. Check code size and portability for
all supported consumers before adding a dependency.

Keep synchronous view layout on the CPU. Consider GPU compute only for a
concrete consumer with large independent batches and GPU-resident results.
Charge upload, submission, synchronization and any CPU readback required
by layout, hit testing and accessibility. Evaluate the full update against
the CPU path before proposing an integration.

**Gate passed.** Both storage paths matched all 15 geometry traces and
reported identical changes on Linux and macOS. Mixed flex and grid,
percentage dependencies, fractional tracks, positioning, visibility,
overflow and multiline baselines passed the focused checks. Across 480
seeded edits the incremental results and changed sets matched fresh solves.
The [standalone comparison](native-layout-qualification.md#standalone-swift-comparison)
covers Taffy, Starlight and Yoga on both hosts. Both Swift paths missed
the unrounded Taffy targets. Regression cases isolate repeated sibling
reads and width-sensitive grid measurements from changed-frame delivery.

## Phase 4 — Move NucleusUI and its consumers together

The original [retained host](../../../frameworks/ui/Sources/NucleusUI/ViewLayout.swift)
passed [native integration Phase 1](../nitro-ui/nitro-ui-native-integration-plan.md)
with `AufbauCore` and per-view state. The [styled view contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
keeps identity, style and observable geometry on the view. Manual children,
scroll documents and prepared cells keep their own placement. The scheduler
defers reentrant edits and applies changed frames before display.
[Labels](../../../frameworks/ui/Sources/NucleusUI/Label.swift) retain the
natural and last bounded layouts. Fractional geometry stays logical
through hit testing. The [publication plan](view-pixel-alignment-plan.md#phase-9--views-on-the-backing-stores-pixels)
owns backing-pixel alignment.

Styled views replaced `StackView`, `FlexView`, `Spacer`, `GridView` and
`FlexibleLayoutResolver` in the shell, framework, fixtures and
[authoring model](ui-authoring-model.md). Both hosts passed the
[layout lifetime cases](../../architecture/system-architecture-qualification.md#application-lifetime-and-native-layout),
including interruption and reduced motion, and the
[staged SDK checks](../../collider/collider-build-qualification.md#native-sdk-delivery)
after the [source and ABI break](../../architecture/system-architecture-qualification.md#baseline-review).
Before integration, only the combined UI client linked the owned tree. Linux shell panel
tests and the native and Chromium [application replay](../../platforms/web/web-platform-qualification.md#browser-application-host)
passed. Native tests cover scroll anchors, accessibility order, focus,
hit targets and shared layer edges across resize and scale changes.

### Retain layout rules across proposals

**Cost gate open.** The [initial comparison](native-layout-qualification.md#phase-4-measurements)
met both original live targets on 7 of 38 operations per host. The
[profile](native-layout-qualification.md#linux-solver-profile) identified
reference management and copying. [Scoped state access](native-layout-qualification.md#scoped-state-access)
and separate bounded offers stopped repeated subtree measurements.
[Reusable flex factors and grid bitmaps](native-layout-qualification.md#flex-and-grid-scratch-storage)
reduced the largest scans. Retained rules now reuse definite flex lines
across new main sizes.

The [Linux comparison](native-layout-qualification.md#retained-flex-rules-on-linux)
shows a compact solver win on 341-node resize. The [redesign baseline](native-layout-qualification.md#linux-baseline-before-integration)
recorded one and two live wins on 36 common operations across two runs.
Direct storage met 7 and 10 of 38 live targets. Wrap narrowing remained
slower. [Redesign Phase 2](aufbau-redesign-plan.md#phase-2--make-the-view-the-only-client)
moved the same algorithms into NucleusUI. The [integrated runs](native-layout-qualification.md#live-comparison-after-integration)
met 14 and 12 of the 38 budgets. [Root-owned storage](aufbau-redesign-plan.md#phase-3--give-each-root-dense-retained-storage)
passed the [Linux lifetime checks](native-layout-qualification.md#root-storage-on-linux).
[Compiled rules and scratch](native-layout-qualification.md#compiled-rules-and-scratch-on-linux)
reduced the mixed inbox trace by 16–17% and met 16 and 17 live budgets.
[Separating measurement from placement](native-layout-qualification.md#separate-measurement-and-placement-on-linux)
removed child assignments from size queries and retained the committed
proposal through intervening measurements. The [root queue](native-layout-qualification.md#root-edit-queue-on-linux)
and [bottom-up updates](native-layout-qualification.md#changed-contributions-on-linux)
reduced work on independent edits. Both runs still led on two of
36 common operations.

The [split comparison](native-layout-qualification.md#solver-and-delivery-costs-on-linux)
found that frame assignment took longer than solving on 17 of 28 common
operations requiring layout. On 24, layout alone already exceeded the
fastest control's solve. [Grouped publication](native-layout-qualification.md#committed-geometry-on-linux)
reduced first-of-256 allocation requests from eleven to two.
[Batched geometry invalidation](native-layout-qualification.md#batched-geometry-invalidation-on-linux)
reduced assignment from 77 to 60 µs. [Scheduling affected views](native-layout-qualification.md#scheduling-pending-layout-hooks-on-linux)
reduced last-sibling time to 3.9 µs. [Flex reuse](native-layout-qualification.md#flex-line-reuse-on-linux)
reduced freeze work. [Wrap edits](native-layout-qualification.md#wrap-convergence-on-linux)
stop at a matching break. [Grid resize](native-layout-qualification.md#grid-resize-on-linux)
skips clean contribution probes. [Proposal reuse](native-layout-qualification.md#resolved-bounds-on-linux)
preserves measurement inputs. [View storage on Linux](native-layout-qualification.md#view-storage-on-linux) records Phase 8A.
[Hierarchy changes on Linux](native-layout-qualification.md#hierarchy-changes-on-linux) records Phase 8B.
[Root retirement on Linux](native-layout-qualification.md#root-retirement-on-linux) records Phase 8C.
[Display damage](native-layout-qualification.md#display-damage-on-linux) reduced
frame delivery cost. [Phase 11](native-layout-qualification.md#integrated-qualification-on-linux)
established the Linux baseline. [Phase 13](native-layout-qualification.md#compiled-lines-on-linux)
specialized fixed and equal-share lines. [Phase 12](native-layout-qualification.md#execution-costs-on-linux)
measured the remaining costs. [Phase 14](native-layout-qualification.md#constraint-reuse-on-linux)
reused flex constraints. [Phase 15](native-layout-qualification.md#hierarchy-repair-on-linux)
preserved independent placements across hierarchy edits.
[Phase 16](native-layout-qualification.md#wrap-and-grid-repair-on-linux)
retained wrapping breaks and grid contributions.
[Phase 17](native-layout-qualification.md#geometry-transactions-on-linux)
batched geometry damage.
[Phase 18](native-layout-qualification.md#first-use-and-small-layouts-on-linux)
removed short-path allocations.
[Phase 19](native-layout-qualification.md#dense-record-traversal-on-linux)
batched dense record access.
[Phase 20](native-layout-qualification.md#in-place-frame-commits-on-linux)
committed frames in place.
[Phase 21](native-layout-qualification.md#view-construction-and-retirement-on-linux)
reduced view lifetime costs.
[Phase 22](native-layout-qualification.md#container-programs-on-linux)
retained container programs.
[Phase 23](native-layout-qualification.md#direct-leaf-lines-on-linux)
executed small leaf lines directly.
[Phase 24](native-layout-qualification.md#sibling-translations-on-linux)
batched sibling translations during delivery.
[Phase 25](native-layout-qualification.md#dependencies-across-edits-on-linux)
tracked dependencies across edits. Follow the
[execution order after Phase 25](aufbau-redesign-plan.md#execution-order-after-phase-25)
from measurement reuse through clean-pass costs. Use the
[Phase 33 review](aufbau-redesign-plan.md#phase-33--review-remaining-competitive-gaps)
to decide whether further structural changes precede kernel specialization.
Keep Phase 4 open through
[final qualification](aufbau-redesign-plan.md#phase-35--final-qualification).
Keep [same-view substitution](native-layout-qualification.md#reference-engines-on-the-same-views)
separate from the original retained-frame targets. Follow the
[redesign order](../../README.md#nitroui-sdk).
Keep compiler experiments separate from representation and algorithm changes.

**Gate.** Pass the [integrated checks](native-layout-qualification.md#integrated-redesign-checks)
and original budgets before Phase 5. Repeat the ownership and lifetime
checks at each phase. Carry forward the application, shell,
SDK and browser checks.

## Phase 5 — Bind NitroUI to the same views

Implement the selected [provider contract](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-layout/include/NitroLayout/Layout.h)
in the NitroUI host adapter under [native integration Phase 2](../nitro-ui/nitro-ui-native-integration-plan.md).
Select this adapter when preparing a Nucleus application. Reject an
incompatible provider selection at build time. Resolve checked identities
to views. Translate units, unset properties, defaults and root constraints
into native operations. Use the existing
layout scheduler for solve and apply requests. Preserve intrinsic portal
sizing, scroll content fitting, clean-root skipping and changed insets.
Keep provider handles and generated entry points out of the Swift API.

Keep the Swift grid API independent of NitroUI. Extend the shared layout
contract for display, grid tracks and placement where the pin lacks them.
Follow [upstream review](../nitro-ui/nitro-ui-upstream-compatibility-plan.md#phase-1--reproduce-the-dependency-set)
and offer the extensions upstream. Test the generated bindings against
native grid fixtures and exercise the renderer types in Phase 6.

**Gate.** Compare the generated development and release bindings with
Starlight on both native roles. Require equal observable callback order
and counts for shared NitroUI behavior. Benchmark the release adapter
against Starlight and Yoga on the shared cases. Exercise measured text, a
changed leaf, insertion, removal, padding-only changes, property resets,
intrinsic portals and a native invalidation outside a React update.
Verify stale and wrong-runtime operations cannot mutate a view.

## Phase 6 — Qualify mixed roots and incremental work

After [native integration Phase 3](../nitro-ui/nitro-ui-native-integration-plan.md),
complete this phase as part of the [upstream comparison](../nitro-ui/nitro-ui-upstream-compatibility-plan.md#phase-2--compare-observable-behavior).
Replay Swift-only, React-only and both embedding directions on macOS and
Linux. Include a live resize with a portal closing, text and font changes,
a recycled row and an abandoned render. Require one native mutation per
edit, coherent frames, stable focus and no callbacks after detachment.

Repeat the native comparisons against Taffy, Starlight and Yoga with the
final Swift engine. For the [ten feed and tree operations](native-layout-qualification.md#workloads-and-timing),
time a React state update through the last synchronous native frame
application or removal. Use identical Hermes bytecode across providers
on each host. Keep this interval separate from the native timings.
Rerun the provider comparisons and trace the application
workloads through the adapter in the
[render benchmarks](../../graphics/render-benchmarking.md#application-and-shell-traces).
Require the same incremental behavior as Phase 4. Compare every frame
with a fresh solve. Count visits, measurements, cache hits, changed frames
and allocations.

Report median and p99 time to solve, apply geometry and complete a frame.
Record peak and retained memory and missed presentation targets.
Separate shaping, adapter and solver costs. Require the agreed budgets,
bounded memory through repeated resize and no retained root resources
after teardown. Investigate reproducible regressions before acceptance.

**Gate.** Repeat the [module and consumer checks](native-layout-qualification.md#module-and-consumer-checks)
on the final graph. Verify one internal solver across mixed roots and
no NitroUI dependency in Swift-only clients. Carry the fixtures into
upstream upgrade and external embedding checks. Move lasting rules to
the UI contract and repeatable evidence to qualification when closing
the plan.
