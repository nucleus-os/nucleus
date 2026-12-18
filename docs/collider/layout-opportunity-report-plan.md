# Collider layout opportunity report

Status: active. Start Phase 1 with [ordered delivery attribution](../frameworks/ui/ordered-frame-delivery-plan.md#phase-1--locate-the-work-after-placement)
in the [Aufbau Phase 9 review](../frameworks/ui/aufbau-retained-computation-plan.md#phase-9--review-remaining-competitive-gaps).

## Decision

Generate a reproducible answer for every ranked operation. Which
providers prevent a win, which work could be removed, and would removing
all of it plausibly change the outcome? Keep measured rankings authoritative.
A hypothetical improvement never earns a win.

## Phase 1 — Join measurements without rerunning them

Add a downstream `layout.opportunities.<host>` analysis task beside the
[comparison tasks](../../collider/internal/layoutreport/report.go). Consume
the comparisons and scorecards from `layout.retained`, `layout.views`
and `layout.solve`, the split samples and the matching attribution and
adapter outputs. Declare consumed digests. Preserve run and product keys,
host, fixture definitions, toolchain, build policy and sampling conditions.
Keep analysis out of the measurement recipes. Check the resolved plan
and run records for raw product reuse after a report-only change.

Join on compatible configuration, fixture and operation. Preserve the
series, provider, metric, trial and launch identities. The three drivers
run independently. Pair observations only within the matching driver and
trial. Never join samples by position across drivers. Make repeat
comparisons from two explicitly selected independent sets of results.

Emit deterministic CSV detail per series, operation, provider and proposed
intervention, plus one summary per operation and series. Include the
fastest supported median, every blocking provider, paired interval,
threshold, classification, applicable p50 and p99 budgets and misses.
Carry the existing common, grid and diagnostic classifications through.
Show a loss, an unresolved comparison and an unsupported provider
separately. Include wins as regression controls. Keep all seven clean
calls visible in the live report.

**Gate.** Round-trip the [accepted Linux results](../frameworks/ui/native-layout-qualification.md#latest-accepted-results)
through the join. Reproduce each card's counts, repeated wins and live
budget misses exactly. Reject duplicate rows, missing required controls
and incompatible inputs. Mark absent diagnostic evidence unknown.

## Phase 2 — Bound each proposed saving

Start with [work after placement](../frameworks/ui/native-layout-qualification.md#frame-delivery-attribution).
Refine it into nonoverlapping intervals as probes become available.
Identify construction, mutation, solving, recipient lookup, observable
writes, propagation, scheduler work and retirement. Keep reference adapter
costs separate. Attribute clean calls to entry work. Keep downstream
publication outside live time. Associate counters with their measured
interval and distinguish costs shared by every same-view provider.

For each intervention declare which intervals it could remove, which
providers it affects and what observable work must remain. Report both
the measured interval and the optimistic saving if it vanished. When
the interval and total share a sample, subtract within that sample,
then recompute percentiles and paired comparisons using the existing
statistical rules. Apply shared changes to both sides when both are
measured. Reject overlapping deductions and negative residuals.

With the observed threshold held fixed, report the uniform reduction in
paired delta needed to move the upper confidence bound strictly below
the negative threshold. Use the largest requirement across supported
providers. Label this a sensitivity estimate. Noise and thresholds can
change on a real run. With independent split timings, show scale only.
Never subtract independent medians or infer a bound from visit counts.
If the intervention adds work, include its measured cost or flag the
estimate as optimistic. A mandatory callback's duration alone gives no
evidence that the callback can be eliminated.

**Gate.** Test synthetic distributions with correlated phases, crossing
tails, ties at the threshold, one blocking provider, shared savings,
overlapping intervals and missing attribution. Recover the 24/32
post-placement observation from the original raw samples when available.
Keep that observation distinct from a removable-time estimate.

## Phase 3 — Drive the competitive review

Group the remaining rows by intervention. Show budget failures first,
then potential new leads, absolute time saved and affected workloads.
Separate supported opportunities, insufficient savings, measurement
uncertainty and missing probes. Never count one loss twice in a combined
projection. Show which assumption or next measurement would change the
decision. Track new and lost leads against the previous accepted pair.

**Gate.** Exercise shuffled inputs, a missing repeat and mixed revisions.
Verify deterministic output and the report's Go tests through Collider.
Document regeneration under [competitive gap review](../frameworks/ui/native-layout-qualification.md#competitive-gap-review).
Use generated artifacts for each subsequent decision. Compare predictions
with actual matched runs and retain unexplained differences for review.
