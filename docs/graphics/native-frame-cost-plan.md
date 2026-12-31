# Native frame cost plan

Status: active. Phases 1–4 are complete. Phase 5 is next.
This is the [native UI](../README.md#native-ui)
review before NitroUI platform Phase 2. The [structural checks](../frameworks/ui/native-layout-qualification.md#retained-frame-results)
passed. The cost of delivering a Swift edit remains open.

## Invariant

One accepted edit must have the same meaning for every reader of its
revision. Keep UI mutation on its owner, rendering independent and
resources alive through their last use. Preserve separate histories
for [scene acceptance, cached content, destination repair and presentation](rendering-architecture.md#scene-and-execution-graph).

Test whether repeated work between publication and drawing costs enough
to justify changing how owners exchange edits. Start with the
[measured intervals](../frameworks/ui/native-layout-qualification.md#time-before-render-enqueue).
The current path already has paint replacements, shared bindings and
[per-output plans](rendering-architecture.md#per-output-frame-plans).
Keep them unless a simpler design wins the comparison.

## Phase 1 — Measure the opportunity

Run the [physical table and controls](../frameworks/ui/native-layout-qualification.md#large-table-updates)
on Metal and Vulkan. Keep the display mode, build configuration, target
policy and application inputs fixed within each comparison. Repeat the
unchanged build to measure variation. Record the device, clocks, load
and run IDs. Keep profiling separate from ordinary timing.

Compare three versions of the same 250 steps after the same 97 warmup
steps. Keep the moving marker, scale, clips, overlap, damage history,
frame requests, render owner, GPU backend and presenter identical.

1. Run the ordinary [label table](../../integration-tests/rendering/Sources/MutationScenes/LabelTable.swift).
2. Supply the same changed indices and formatted strings from a prepared
   trace. Apply them through the same label setters. This isolates the
   fixture's scan of 1,920 cells and number formatting.
3. In a temporary fixture, replay the corresponding paint replacements
   against an initialized scene through the normal transaction validator.
   Keep geometry changes in the same transaction. Retain snapshot
   admission, resource ownership, compilation, actual repair and submission.
   Resolve names against the current fixture's resources. Never replay
   handles captured in another run.

Compare 1 to 2 for application cost and 2 to 3 for the opportunity above
transaction acceptance. Replay omits real UI obligations and still pays
downstream costs. Treat it as a diagnostic estimate for that interval.
Charge preparation time, retained bytes and teardown separately. Verify
every step against fresh rendering before interpreting timings. Remove
the bypass after measurement.

**Result.** [All three cases](../frameworks/ui/native-layout-qualification.md#cost-of-supplying-table-edits)
matched fresh rendering. Preparing inputs alone gave no consistent gain.
For 360 replacements, replay reduced callback to submission by 0.68 ms
on Studio, 1.74 ms on Air and 1.18 ms on Linux compared with prepared
inputs. These differences exceed the variation within the launch pairs.
The temporary paths have been removed. No production change follows
from replay alone.

## Phase 2 — Attribute the critical path

Start with two questions. Which label operations above commit explain
the saving on large edits? Why did scene publication and the interval
after enqueue together take about 0.47 ms longer on Studio and 0.48 ms
longer on Air on average during replay? Compare work counts, instructions
and time running in each interval before attributing a change to CPU
placement. Keep Linux and the 120-replacement case as controls.

Join [frame samples](../../integration-tests/rendering/Sources/RendererScenes/WindowTimingFixture.swift)
by edit, revision and submission. Follow each retry to its outcome.
Compare typical edits and the same ten slowest frames across stages.
Compute exclusive times per frame before aggregating. Separate running
time from scheduling delay and waits.

| Interval | What to distinguish |
| --- | --- |
| Callback to UI publication | Host delivery, application mutation, invalidation and scheduling |
| UI publication | Display recording, traversal, staging, validation, application and acceptance |
| Scene publication to render entry | Admission, damage drain, snapshot capture, resource pins, enqueue and wait |
| Render entry to submission | Compilation, plan patch, repair selection, paint resolution, draw construction, encoding and submission |
| Submission to display | GPU work, target, deadline margin, presentation evidence and discards |

Count changed IDs, passes over them, lookups, allocated and copied bytes,
and retained resources per revision. Use sampled stacks to locate hashing,
ARC and exclusivity costs. Verify suspected costs by removing one operation
in a controlled comparison. Keep safety checks and validation in production.
Vary unrelated scene size at fixed impact and changed count at fixed size.

If substantial time remains below acceptance, measure a second bound.
In a fixture only, update prepared drawing records directly for the same
changes. Keep live resources, target acquisition, repair coverage and GPU
submission. Compare the actual glyphs, repaired pixels and output to the
ordinary scene. Reject a comparison that saves work by presenting cached
frames, dropping the marker or omitting parts of the repair.

**Decision.** Rank recoverable time on the critical path. Record the
expected saving and the code the candidate would remove. Close a phase
without a prototype when its interval has no material opportunity.
If scheduling or presentation dominates, record that finding separately
and leave the [host timing policy](application-render-qualification.md#mac-frame-delivery-after-idle)
unchanged in this work.

**Result.** [Attribution on all three hosts](../frameworks/ui/native-layout-qualification.md#where-table-frames-spend-time)
found that display recording and traversal account for most of the
large-edit UI opportunity. On both Macs the renderer ran at a lower
effective clock during replay with almost identical instruction counts.
The largest demonstrated saving below acceptance came from removing
repeated paint links and their retirement, at the expense of unbounded
retention. The diagnostic paths have been removed. Keep the delivery
policy and validation checks.

## Phase 3 — Test one representation for accepted changes

Start with a narrow control. [Frame admission](../../frameworks/rendering/Sources/FrameExecution/FrameAdmission.swift)
loads a full layer to test existence. Compare the existing index membership
test on actual deletions, including a skipped revision and outstanding
output claims. Use this as the baseline for the cost of discovering
removals. A separate removal list must improve on that baseline.

Where Phase 2 finds repeated translation, test carrying a compact ordered
set of validated replacements from acceptance into the published revision.
Compare against [current application](../../frameworks/rendering/Sources/RenderModel/LayerTable.swift),
[snapshot ownership](../../frameworks/rendering/Sources/RenderModel/SnapshotStorage.swift)
and [scene compilation](../../frameworks/rendering/Sources/FramePlanning/CompiledScene.swift).
Keep one authoritative binding per layer in a revision. Readers must
resolve an older revision without consulting live UI or a newer binding.
Account for both retained storage and deferred release.

Prioritize ownership. Even 120 scattered replacements caused snapshot
capture to revisit 1,916 paint bindings. Test whether unchanged bindings
can share their resource ownership across detached pages. Charge both
pinning and reclamation, including shared handles and texture children.
Reject keeping all encountered paints alive. Measure any smaller UI
staging record separately and preserve the recorded value if the view
changes again before acceptance.

**Decision.** Require atomic rejection, correct repeated writes and
removal, bounded [held revisions](render-benchmarking.md#held-revision-publication),
and correct recovery after refusal or skipped revisions. Verify shared
paints, texture dependencies and readers advancing at different rates.
Keep a change only if it removes measured work after charging construction
and retirement. Remove superseded bookkeeping or discard the experiment.

**Result.** Keep the layer index membership test, matching live paint
links, batched retirement and the [published sequence](../frameworks/ui/native-layout-qualification.md#publishing-accepted-changes).
The [held-reader control](render-benchmarking.md#held-revision-publication)
reduced publication plus release by 38% for 7,328 additional charged
bytes. Model, planning and execution suites passed on Linux
(`20261231T222903.765Z-1822296850`) and Studio
(`20261231T222907.952Z-1526074931`), including repeated writes,
independent claims and readers, refusal, image and texture lifetimes
and out-of-order release. No separate removal list or UI change.

## Phase 4 — Test reuse through repair and drawing

First reproduce the [single offscreen draw](../frameworks/ui/native-layout-qualification.md#where-table-frames-spend-time)
that invalidates retention for the entire table. Test retaining stable
order when an operation falls outside the target. Distinguish clipping
from occlusion. Prove correct entry, exit, ancestor motion, filter reads
and output changes before relaxing any visibility requirement.

Reprofile the accepted result. If downstream consumers still repeat
selection or resolution, test deriving affected appearances once per
output from the accepted revision. Compare damage, resource selection
and [draw construction](../../frameworks/rendering/Sources/FrameExecution/FrameDraws.swift)
separately. A newly acquired image can require unchanged content. Include
moving ancestors, old and new coverage, filters, occlusion and clipped
glyphs. Preserve the ordinary walk whenever continuity cannot be proved.
Prioritize selection and paint resolution. Prepared glyph records saved
only 0.03–0.06 ms per update in Phase 2.

**Decision.** Require exact repair and pixel equivalence, independent
output demand and bounded memory. Retain only work shared by consumers
with the same validity conditions. Remove experimental paths before
qualification.

**Result.** [The offscreen control](../frameworks/ui/native-layout-qualification.md#retaining-plans-across-output-edges)
retained all 250 plans on Studio, Air and Linux. Keep stable slots for
operations outside the target. Opaque occlusion still requires a full
walk. Reuse the ordered painting requests for a single draw without
external inputs. This saved work on Studio. Keep per-output repair and
per-pass reads for other cases. Ancestor motion, hidden paint changes,
new targets, full repair, glass and repeated reads passed. All 1,500
comparisons matched fresh pixels across Metal and Vulkan. Air did less
work but had a higher tail in the offscreen pair. The
[membership follow-up](../frameworks/ui/native-layout-qualification.md#counting-visible-and-omitted-paints)
removed command lookups for replacements. Near-complete outputs can
count omitted paints when every missing use is known. This reduced
the planning gap with the ordinary table on all three hosts.

## Phase 5 — Qualify the result and review the baseline

Compare the final ordinary build with the Phase 1 ordinary control.
Rerun the control under the same conditions. Alternate build order
across matched launches. Use launch pairs as independent observations.
Report the median for the 31 largest edits and p99 across all 250.
Show variation and unresolved comparisons. Keep the offscreen case as
a separate regression control so its gain cannot mask a regression in
the ordinary workload.
Repeat the [physical list](../frameworks/ui/native-layout-qualification.md#swift-list-under-glass),
table, active scrolling, first edit after idle and continuous animation
on the Studio, Air and Linux workstation at their own display rates.
Keep modest hardware unmeasured until available.

- Require zero warmed table rebuilds and byte-identical fresh pixels at
  1× and 2× on Metal and Vulkan. Check small edits with unrelated content,
  mixed changes, held readers, recovery and the quiet neighboring output.
- Report callback to submit median and p99, deadline misses, CPU work,
  peak and retained memory, GPU time and energy where available. Compare
  with [native headroom targets](../frameworks/ui/native-layout-qualification.md#native-frame-headroom).
  Report edit to display separately, distinguishing measured, estimated
  and unknown outcomes. Include late, discarded and untimed frames.
- Require a repeatable improvement beyond control variation in the
  targeted workload with no unexplained regression in tails, memory or
  controls. Label efficiency gains separately from latency gains.
  Reject additional machinery justified only by a local counter.

Record the comparison, including negative results, in
[native qualification](../frameworks/ui/native-layout-qualification.md).
Move durable rules to the owning contracts. Review remaining gaps before
deciding whether to start NitroUI platform Phase 2. A decision to retain
the existing design closes the investigation without declaring unmet
performance targets passed.
