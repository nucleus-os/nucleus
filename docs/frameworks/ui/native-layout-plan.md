# Aufbau native Swift layout plan

Status: active. Phases 1 through 3 are complete at NitroUI 0.6.1.
Phase 4 has passed the native behavior checks. Its cost gate remains open.
Run optimization trials on Linux x86_64. Resume macOS qualification once
Aufbau leads the Linux comparisons. Keep the final budgets for both hosts
and record each host's results independently.
Complete Phase 4 against the
[frozen controls](native-layout-qualification.md#swift-solver-targets) in
[platform Phase 1](../nitro-ui/nitro-ui-platform-plan.md)
of the [NitroUI SDK sequence](../../README.md#nitroui-sdk).
Phase 5 lands in platform Phase 2 and Phase 6 in platform Phase 3.

## Invariant

Aufbau is one Swift package with two public modules, one version and
one solver. Standalone clients use `import Aufbau` for a ready-to-use
tree. Frameworks with their own hierarchy use `import AufbauCore` to
solve directly against their storage.

In Phase 4, NucleusUI adopts `AufbauCore` directly for Swift and React views.
Each connected root has one ordered native hierarchy, one owner for each
child's placement and one coherent set of frames before display. A Swift
application uses the same layout without linking Nitro, Hermes or Lynx.
Benchmark the Swift engine against Taffy, Starlight and Yoga. Keep all
three in separate validation executables. Starlight also supplies the
reference behavior for shared NitroUI properties.

Follow [Taffy's low-level design](https://docs.rs/taffy/latest/taffy/#low-level-api)
for the separation of algorithms from storage. `AufbauCore` owns sizing,
placement and the rules for reusing work. The host owns identity, child
order, style, measurement resources and storage for caches and results.
NucleusUI supplies its [retained hierarchy](../../../frameworks/ui/Sources/NucleusUI/ViewHierarchy.swift)
directly. Each attached child has one parent, one position in sibling
order and one set of layout results. Keep the separate tree comparison
in the benchmark executable.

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
| Native flexbox | `AufbauCore` with a fixture host, `Aufbau` with its owned tree, Taffy, Starlight, Yoga | Nested rows and columns, wrapping, grow and shrink limits, gaps, percentage sizes and measured leaves |
| Native grid | Both Swift modules, Taffy and any other pin supporting the same case | Intrinsic and fractional tracks, spans, auto-placement and nested flex content |
| Retained integration | NucleusUI using `AufbauCore` directly and a benchmark using the same views with a separate `Aufbau` tree | Identical edits through final frame assignment, including synchronization, measurement and result delivery |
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
Measure the two Swift consumers against these controls in the next phases.

## Phase 2 — Separate the solver from tree storage

Declare both public model frameworks in
[Collider](../../../collider/internal/modules/frameworks.go). Under
`frameworks/layout/`, give each module its own `Sources/<Module>`
directory and `Tests/<Module>Tests` suite. Build `AufbauCore` first,
then use its public API to implement `Aufbau`.

### Public library

| Public module | Direct dependency | Responsibility |
| --- | --- | --- |
| `AufbauCore` | Swift standard library | Style and layout values, host protocols, sizing, placement, cache policy, invalidation and changed results |
| `Aufbau` | `AufbauCore` | Owned tree, stable node handles, ordered edits, measurement callbacks, automatic cache management and result lookup |

Expose a synchronous generic host interface in `AufbauCore` for borrowing
children in order, reading style, measuring leaves and accessing cached
and final results by host identity. Express proposals, metrics, offsets
and extents in logical units. Scope storage access to the solve. Never
retain a host reference or child iterator in a cache. The host controls
isolation, text shaping, geometry conversion and display policy.

Implement the owned tree in `Aufbau` using that same public interface.
Use `@_exported import AufbauCore` so one import gives standalone clients
the shared style and result types. Reject stale handles and cycles.
Manage cache storage and report edits to the solver automatically.
Expose iteration over changed results for incremental renderers.
Both the owned tree and third-party hosts must work through public
declarations alone.

Keep all layout algorithms and reuse decisions in `AufbauCore`.
Supply typed changes for style, intrinsic metrics and membership.
Invalidate both parent paths on a move. After a successful
pass, expose changed frames, insets and overflow, including changes that
leave the outer rectangle untouched. Let hosts store an opaque cache
value per node. Keep its representation and scratch storage internal.
Require no Nucleus-specific solver entry point.

### Independent consumption

Have Collider stage one SwiftPM package with two selectable library
products named `AufbauCore` and `Aufbau`. Use the same module declarations
and sources for the minimal source export and the SDK. Version the two
products together. Verify with separate consumer targets outside the
package that each selection works without the application SDK, a
platform host, native bindings or Collider in the consumer environment.

- Select only `AufbauCore`. Implement a custom host and solve a measured
  tree. Verify the compiler and linker never require `Aufbau`.
- Select only `Aufbau`. Build and edit the owned tree, set a core style
  and read changed frames with just `import Aufbau`.

Review the [product declaration](../../../collider/internal/modules/modules.go),
[SDK distribution](../../distribution/swift-sdk-distribution.md#decisions),
public API and ABI descriptors, DocC, SDK skill and supported product
list together. Give each public declaration a doc comment. In the
generated SDK, keep both layout products selectable independently of
`Nucleus`. Check that selecting both resolves one copy of `AufbauCore`.
Independent publication and repository hosting can follow the staged
consumer proof.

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

Implement both algorithms in `AufbauCore` over one typed box model.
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

Give the `AufbauCore` fixture host and the `Aufbau` owned tree separate
benchmark executables and measurement keys. Share the fixture generator
and verification rules with the retained benchmark. Keep NucleusUI and
its runtime libraries out of both tasks. Compare results after measurement.

### CPU and GPU experiments

Start with scalar Swift and sparse invalidation. Profile wide sibling
groups and shared tracks after clean subtrees have been skipped. Use the
[fanout controls](native-layout-qualification.md#workloads-and-timing)
to distinguish sibling scans from changed-frame delivery. Inspect optimized
code before trying Swift SIMD on contiguous, independent dimensions or
bounds. Include packing, partial vectors and small groups in the comparison.
Preserve logical precision, ordering, line breaks and changed sets.

Keep both products independent of [Highway](https://github.com/google/highway).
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

The [retained host](../../../frameworks/ui/Sources/NucleusUI/ViewLayout.swift)
implements [native integration Phase 1](../nitro-ui/nitro-ui-native-integration-plan.md).
Every NucleusUI target uses `AufbauCore`. The [styled view contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
keeps identity, style, cache and geometry on the view. Manual children,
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
Only the combined client linked the owned tree. Standalone consumption
still requires no UI framework. Linux shell panel tests and the native
and Chromium [application replay](../../platforms/web/web-platform-qualification.md#browser-application-host)
passed. Native tests cover scroll anchors, accessibility order, focus,
hit targets and shared layer edges across resize and scale changes.

**Cost gate open.** The initial [standalone and retained comparisons](native-layout-qualification.md#phase-4-measurements)
ran on Linux and macOS. The solver reuses child metrics during the initial
scan and stops an isolated edit at a stable contribution. Direct storage
beat the separate tree on 36 of 42 comparisons per host. Only 7 of 38
operations met both original live-view targets on each host.

The [Linux profile](native-layout-qualification.md#linux-solver-profile)
identified reference management and copying as major costs. Borrowing
view identities failed to show a benefit on macOS. Keep strong references
through measurement and delivery. The [first optimization](native-layout-qualification.md#fixed-lines-and-owned-storage)
reuses the prefix of a fixed flex line when a single edit leaves it
independent. The standalone tree validates handle identity once per
operation and uses slot indices inside the solver. Both changes preserve
the public host contract and the 15 geometry and change traces.

Both standalone paths beat unrounded Taffy on warm leaf and final sibling
edits on Linux and macOS. Direct storage met both original live targets
on 9 of 38 operations per host. It beat the improved separate tree on
22 of 42 comparisons on Linux and 26 on macOS. The separate tree won
warm leaf edits and bar insertion on both hosts.

The [second comparison](native-layout-qualification.md#leaf-placement-and-line-reflow)
covers direct publication of measured leaves, automatic grid placement
and reuse of independent child sizes on wrapping lines. Compact wrap
resize took about a third of its previous time. Live warm leaf edits
and spanning grid resize regressed on both hosts. The live path met
both original targets on 7 of 38 Linux operations and 12 on macOS.

The [state access comparison](native-layout-qualification.md#scoped-state-access)
replaces whole-state transfers with one synchronous borrow at a time.
The solver updates fixed lines in place. A definite single flex line
supplies stretched children with their final cross size immediately.
Six nested default columns now measure the leaf once on mount and skip
it on a sibling edit. Previously each operation measured it 64 times.
An alternate bounded result keeps the preliminary and final offers for
wrapped stretch. Eight nested rows measure twice instead of 256 times.
Resolved grid spans skip unnecessary probes and a cross-size edit in
an eligible fixed line skips unchanged siblings.

The compact host beat all four controls on 4 of 36 common operations
per platform. Direct view storage beat the separate tree on 26 of 42
operations on each host. It met both original targets on 8 of 38 Linux
and 16 of 38 macOS operations. Recheck first edits, teardown and Linux
recycling tails alongside the faster warm edits and grid resizes.

### Retain layout rules across proposals

Test whether a container can resolve its styles once and reuse a compact
description of its children across sizes. The existing placement plan
records the outcome for one proposal. Keep the rules independent of that
outcome. Use one solver and host-owned storage throughout.

The [live workload baseline](native-layout-qualification.md#live-view-workloads)
now separates a clean flush, a scheduled clean root, a new size query and
a repeated query. All 904 steps agreed on work counts across hosts.
On 167 of 192 wrap resizes the solver rebuilt all 128 plans without
measuring a leaf or delivering a child frame. The first inbox size query
built 100 child plans without publishing any geometry.

The [specialization experiment](native-layout-qualification.md#host-specialization-experiment)
confirmed concrete calls for the compact and live hosts in private binary
builds. Against the matched generic binary, specialization improved 17
of 42 compact operations on Linux and 30 on macOS. Live gains covered
5 and 12 respectively. Hold compiler settings fixed when comparing solver
changes. Qualify the [native Swift deployment change](../../collider/native-swift-deployment-plan.md)
separately. Keep identities and callbacks in a narrow host adapter and
run repeated arithmetic over plain values. The compiler experiment left
the largest grid and flex scans virtually unchanged.

The [scratch storage comparison](native-layout-qualification.md#flex-and-grid-scratch-storage)
isolated those scans before retaining any new state. A compact factor
buffer and ordered accumulation during freezing roughly halved the
256-item cascade time. A row bitmap reduced the mixed 128 × 128 resize
from 626 to 8 µs on Linux and 757 to 10 µs on macOS. Neither change
affects the number of host calls or retained plans.

1. The first implementation covers the three-item flex limits and nested
   percentages in the [fixture set](../../../collider/internal/layoutbench/fixture.go).
   Forward, definite lines keep the unresolved basis, bounds and factors
   in child order. Resizing reuses the freeze algorithm and the existing
   placement buffer. An independent fixed line needs no extra rule array.
   A complete placement can also establish that its trailing edge comes
   from the last child. Recheck descendants when that proof expires.
2. The [solver tests](../../../frameworks/layout/Tests/AufbauCoreTests/LayoutSolverTests.swift)
   compare fresh and retained results, measured proposals and change sets
   across sizes, edits, reorders, queries and environment changes. Keep
   identities out of the rules. The first implementation conservatively
   rebuilds rules after invalidation. Separate intrinsic changes from
   style and membership changes before widening reuse to mixed edits.
3. The [Linux flex comparison](native-layout-qualification.md#retained-flex-rules-on-linux)
   improved both targeted resizes. The compact solver now wins the
   341-node resize against all four controls. The live inbox total is
   within the practical threshold. Live wrap narrowing and compact
   wrap edits still take longer. Isolate the repeated child lookups
   and line formation costs before widening eligibility. Repeat the
   comparison with matched release builds. Charge preparation to mount
   and track the number of resizes that repay it. Require a clear gain on
   both targeted cases with no reproducible regression in mount, first
   edit, clean pass, bar edits or teardown. Reject the design if the
   total cost rises on the mixed trace.
4. If that passes, extend retained rules to wrapped lines. Check the
   [reference engines' sizing strategies](native-layout-qualification.md#what-the-reference-engines-skip)
   against a metrics-only request that preserves baselines and can
   subsequently produce a complete placement. Measure retained bytes,
   plans built and time across the whole inbox sequence. Preserve the
   two bounded proposals used by nested wrapped stretch.
5. Reduce repeated scans during successive flex freezes. Preserve
   violation order, fractional factors and opposing constraints. Check
   the 16, 64 and 256 item cases against ordinary shrink and grow.
   Check whether retaining track dependencies and occupied spans still
   pays for grid after the bitmap improvement. Measure both
   mixed placement and a fully explicit maximum span.
   Stop upward propagation at the first stable ancestor and reuse
   unchanged wrapping lines. Check overflow and baseline propagation
   against full placement before skipping any output.

Preserve the original targets. Count a common-operation win only when
the entire paired interval clears the thresholds against both Taffy
modes, Starlight and Yoga. Track grid separately against Taffy. Confirm
the Linux gains on macOS before closing the cost gate.
Repeat the paired measurements, the 15 geometry and change traces, the
19 live workloads, the coupled and independent edit checks and the
native, SDK and browser checks.
Keep Phase 5 blocked until the native budget passes.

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

**Gate.** Repeat the [build comparison](../../collider/collider-build-qualification.md#invalidation-matrix)
with target graphs, plans, resolved keys and run records. An `AufbauCore`
interface edit reaches both public clients, NucleusUI and their tests.
An owned-tree edit reaches `Aufbau` clients and the separate-tree control
while preserving the core benchmark and direct NucleusUI integration.
A NucleusUI-only edit preserves both standalone clients and benchmarks.
A reference-only edit reruns comparisons and leaves shipping products
reusable. An adapter edit
leaves Swift-only clients reusable. Verify a warm repeat and inspect the
staged packages for a single solver. Carry the fixtures into upstream
upgrade and external embedding checks. Move lasting rules to the UI
contract and repeatable evidence to qualification when closing the plan.
