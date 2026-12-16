# Native Swift layout plan

Status: active. Start in the [NitroUI SDK sequence](../../README.md#nitroui-sdk).
Phases 1 through 4 land in [platform Phase 1](../nitro-ui/nitro-ui-platform-plan.md)
after the upstream revision is selected. Phase 5 lands in platform Phase 2
and Phase 6 in platform Phase 3.

## Invariant

NucleusUI lays out Swift and React views with one portable Swift engine.
Each connected root has one ordered native hierarchy, one owner for each
child's placement and one coherent set of frames before display. A Swift
application uses the same layout without linking Nitro, Hermes or Lynx.
Starlight runs only in a separate reference executable for qualification.

Follow [Taffy's low-level design](https://docs.rs/taffy/latest/taffy/#low-level-api)
for the separation of algorithms from storage. A container asks its host
for participating children, style, measurements and cached results. The
same algorithm can lay out a test fixture or a live view. NucleusUI owns
the storage on the [retained hierarchy](../../../frameworks/ui/Sources/NucleusUI/ViewHierarchy.swift).
No independent parent links, child lists or shadow tree survive a pass.

## Phase 1 — Establish expected behavior and cost

Use the revision selected in [upstream compatibility Phase 1](../nitro-ui/nitro-ui-upstream-compatibility-plan.md).
The upstream links below identify the review baseline. Capture inputs
and results on macOS and Linux. Describe constraints, style, intrinsic
metrics and ordered edits once per fixture. Record intermediate results
so a failure identifies the first operation that diverged.

| Question | Reference |
| --- | --- |
| What must existing applications retain? | [Native layout contract](nucleus-ui-api-contract.md#layout-scrolling-and-collection-identity), UI tests, shell panels and an external Swift client |
| What do shared NitroUI properties mean? | The [Starlight provider](https://github.com/margelo/nitro-ui/tree/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-layout-starlight) at the selected pin with its defaults, resets, quirks and scroll behavior |
| How should a new standards-based feature behave? | Equivalent small HTML fixtures in pinned Chromium with explicit box sizing, direction, fonts and defaults |

Build the reference provider from the selected NitroUI and Lynx sources
as a Collider validation input. Key the sources, generated headers,
configuration and tools. Keep the executable and its dependencies out of
application builds, SDK slices and browser payloads. Capture logical
geometry separately from provider rounding. Run synthetic measurements
first, then repeat with shaped text to distinguish algorithm differences
from font metrics.

Where defaults differ, define the values the authoring layer supplies.
Equivalent resolved styles and constraints must produce the same result
regardless of who created a view. Reduce conflicting results to a fixture
and resolve the behavior before implementing it. Record deliberate host
differences in the upstream comparison with a reason and a test.

Capture cold construction, first layout, a clean pass, one edit, sustained
resize and teardown. Include a dense shell bar, wrapping text and a virtual
list. For incremental work use a root with four children per internal node
and six levels below the root, 5,461 views in all. Change one leaf's width
with fixed ancestor extents and independent branches. Repeat with wrapping
and shared tracks that must move siblings. Vary fanout separately from depth.

Fix numerical tolerances and performance budgets from repeated controls
before evaluating the replacement. Measure solver costs against Starlight
on shared inputs and end-to-end costs against the existing Swift applications.
Keep correctness comparisons outside timed intervals.

**Gate.** Replay both native baselines and the supported browser cases.
Detect a changed default, stale measurement and missed frame callback in
negative controls. Retain the inputs, reference revisions, expected
geometry, environment and measurement spread.

## Phase 2 — Separate the solver from tree storage

Add the package-only Swift module `LayoutEngine` under
`frameworks/ui/Sources/` and its focused tests under `frameworks/ui/Tests/`.
Declare the model domain and a direct dependency on `NucleusGeometry` in
[Collider](../../../collider/internal/modules/frameworks.go).
Keep the engine independent of UI, text shaping, rendering, C bindings and
host runtimes. Use package access for the NucleusUI integration. Keep
public style and measurement declarations in NucleusUI.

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

**Gate.** On both native roles and Wasm, run the solver over a small
in-memory tree with deterministic measurements. Compare every incremental
result with a fresh solve after each edit. Exercise unbounded proposals,
empty and deep trees, invalid sizes, changing text metrics, reparenting and
cache eviction. A clean pass performs no child walk or measurement.

## Phase 3 — Implement flex, grid and positioning

Use one typed box model for both algorithms. Resolve points, percentages,
automatic and intrinsic sizes, min/max constraints, aspect ratio, margins,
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

**Gate.** Run the Phase 1 cases for each supported feature, including
mixed flex and grid, nested percentages, overflow, hidden children,
fractional tracks and multiline baselines. Compare seeded sequences of
insertions, removals, moves and style resets against fresh solves. Preserve
the smallest failing case. Require finite geometry and deterministic order.

## Phase 4 — Move NucleusUI and its consumers together

Apply [native integration Phase 1](../nitro-ui/nitro-ui-native-integration-plan.md).
Declare NucleusUI's direct import of `LayoutEngine` on every target it
serves. Store style, cached measurements and results with the view. Read
layout membership from the native attachment in sibling order. A typed
style on any view selects flex or grid and describes how that view
participates in its parent. Keep manual placement as the default for
existing custom `layout()` implementations, scroll documents and virtualized
cells. A parent measures a custom container and assigns its frame while
the container places its own children. Only independently hosted content
gets another root.

Use the same [shaped text](../../../frameworks/ui/Sources/NucleusUI/Label.swift)
for measurement, baselines and drawing at the final width. Check that
changing width across a line break invalidates the height and last baseline
even when the font and string are unchanged. Bound retained text layouts
across resize as well as the engine's measurement cache.

Integrate with the [layout scheduler](../../../frameworks/ui/Sources/NucleusUI/LayoutScheduler.swift)
on the main actor. Coalesce invalidations, solve before display and apply
changed geometry once. Prevent `arrange(in:)` from starting a nested solve
of the same root. Defer reentrant edits until the pass ends and preserve
their invalidations. Never publish a partially arranged revision. Keep
frames and hit testing unrounded. Align shared edges once at
[publication](view-pixel-alignment-plan.md#phase-9--views-on-the-backing-stores-pixels).

Replace `StackView`, `FlexView`, `Spacer` and `GridView` with styled views.
Delete `FlexibleLayoutResolver`. Move distribution, spacing, flexible extent,
separator orientation, builders and modifiers to the new model. Preserve
removal and reflow through layout animation transactions, including
interruption, reduced motion and one terminal outcome. Keep
`VirtualGridView` and list reuse bounded to prepared content.

Migrate all callers, shell surfaces, fixtures and tests with the removal.
Treat the public removals as a source and ABI break. Update the
[authoring model](ui-authoring-model.md), UI contract, SDK skill, API
comments and external client together. Review both roles' descriptors
under the [baseline procedure](../../architecture/system-architecture-qualification.md#baseline-review).

**Gate.** Before completing the replacement, pass the Phase 1 native
behavior and cost checks, [layout lifetime cases](../../architecture/system-architecture-qualification.md#application-lifetime-and-native-layout),
shell panel comparisons and [staged SDK checks](../../collider/collider-build-qualification.md#native-sdk-delivery).
In the independent tree, limit recomputation to the changed path. In the
coupled cases, require every affected sibling to match a fresh solve.
Repeat the [browser application checks](../../platforms/web/web-platform-qualification.md#browser-application-host)
with the same Swift layouts. Verify focus, hit targets, scroll anchors,
accessibility order and painted edges through resize and scale changes.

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
the reference provider on both native roles. Exercise measured text, a
changed leaf, insertion, removal, padding-only changes, property resets,
intrinsic portals and a native invalidation outside a React update.
Require equal observable callback order and counts. Verify stale and
wrong-runtime operations cannot mutate a view.

## Phase 6 — Qualify mixed roots and incremental work

After [native integration Phase 3](../nitro-ui/nitro-ui-native-integration-plan.md),
complete this phase as part of the [upstream comparison](../nitro-ui/nitro-ui-upstream-compatibility-plan.md#phase-2--compare-observable-behavior).
Replay Swift-only, React-only and both embedding directions on macOS and
Linux. Include a live resize with a portal closing, text and font changes,
a recycled row and an abandoned render. Require one native mutation per
edit, coherent frames, stable focus and no callbacks after detachment.

Repeat the Phase 1 workloads through the adapter in the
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
with target graphs, plans, resolved keys and run records. An engine
interface edit reaches consumers and their tests. A reference-only edit
reruns comparisons and leaves shipping products reusable. An adapter edit
leaves Swift-only clients reusable. Verify a warm repeat and inspect the
staged packages for a single engine. Carry the fixtures into upstream
upgrade and external embedding checks. Move lasting rules to the UI
contract and repeatable evidence to qualification when closing the plan.
