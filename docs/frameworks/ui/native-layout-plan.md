# Aufbau native Swift layout plan

Status: active. Phases 1 through 3 are complete at NitroUI 0.6.1.
Phase 4 passed the native behavior checks with the original two modules.
Its cost gate remains open. Complete the [Aufbau retained computation plan](aufbau-retained-computation-plan.md)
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

The [native contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity)
governs existing applications. Use pinned Starlight for shared NitroUI
properties and pinned Chromium for standards fixtures. Resolve conflicting
defaults in the authoring layer. Record deliberate differences with tests.
Repeat the [controls](native-layout-qualification.md#run-the-controls)
when the [platform pin](../nitro-ui/nitro-ui-upstream-compatibility-plan.md)
changes.

### Comparative layout benchmarks

Both native hosts replayed 69 supported configurations. Chromium
verified 15 fixtures. Negative controls caught axis, intrinsic, frame
and span errors. Same-build pairs and cold launches established the
[frozen budgets](native-layout-qualification.md#swift-solver-targets).

Keep all ten NitroUI operations and the extended
[workloads and timing](native-layout-qualification.md#workloads-and-timing).
Compare Taffy, Starlight and Yoga through their native APIs with explicit
defaults, identical inputs and separate geometry checks. Report grid
only where supported. Keep [solver](native-layout-qualification.md#solver-comparison-inside-nucleusui),
[same-view](native-layout-qualification.md#reference-engines-on-the-same-views)
and [live](native-layout-qualification.md#linux-scorecard) results separate.
Preserve historical drivers as evidence. Compare provider calls and
application delivery separately when qualifying mixed roots.

## Phase 2 — Separate the solver from tree storage

The standalone core and owned tree shared one solver. The
[consumer checks](native-layout-qualification.md#public-module-boundaries)
verified all three product selections on both native hosts. Geometry
matched across hosts and Wasm. The [shaping replay](native-layout-qualification.md#measurement-reuse)
distinguished intrinsic advances from width-sensitive paragraphs.
Phase 4 retired both standalone products.

Keep queries independent of committed placement. Preserve Double
precision, indefinite bases, exact measurement inputs and baselines.
Bound caches and scratch across continuous resize and deep trees.

## Phase 3 — Implement flex, grid and positioning

Both storage paths passed all 15 geometry traces and matched fresh
results and changed sets across 480 seeded edits. Coverage includes
mixed flex and grid, fractional tracks, percentage dependencies,
positioning, visibility, overflow and multiline baselines. Both
missed the [unrounded Taffy targets](native-layout-qualification.md#standalone-swift-comparison).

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

### Retain layout computations across edits

**Cost gate open.** The [completed redesign phases](native-layout-qualification.md#aufbau-redesign-results-on-linux)
integrated Aufbau into NucleusUI and retained container rules inside
each root. The [redesign Phase 25 comparison](native-layout-qualification.md#dependencies-across-edits-on-linux)
met 33 of 38 live budgets twice.

Follow the [retained computation order](aufbau-retained-computation-plan.md#execution-order).
Compile relationships across eligible containers into
[retained regions](aufbau-retained-computation-plan.md#retained-regions) that write
geometry directly. Compact simple leaves, manage attachment storage by
subtree and update only dependent values. Phases 7 and 8 retained the
measurement policy and reduced entry costs. Start [ordered frame
delivery](ordered-frame-delivery-plan.md) attribution in the
[retained computation Phase 9 review](aufbau-retained-computation-plan.md#phase-9--review-remaining-competitive-gaps)
and select further structural work before kernel tuning. Keep Phase 4
open through [final qualification](aufbau-retained-computation-plan.md#phase-11--final-qualification).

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
