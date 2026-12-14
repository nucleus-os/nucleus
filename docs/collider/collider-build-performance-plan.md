# Collider build performance and reuse

Status: active. Phases 1–4 are complete on the frozen Wayland server
inputs; the [build qualification](collider-build-qualification.md#open) lists
what they left open. The compositor has since switched to the
[Swift server](../desktop/wayland/swift-wayland-architecture.md).
Phase 5 is in progress. [Matched check trials](collider-build-qualification.md#matched-check-timings)
reduced runner work with inconsistent elapsed times. Keep full checks
through external approval and scheduling qualification.
Both roles verified [module enforcement](../architecture/system-architecture-qualification.md#phase-2-graph).
Qualify Phases 5–7 in
[system architecture Phase 2](../architecture/nucleus-system-architecture-plan.md#phase-2--enforce-the-graph),
before the first domain moves.

## Invariant

A reused result must satisfy the same build, execution and trust contract
as a fresh result. A change reaches only the operations whose inputs or
obligations change. Optimize time to a verified answer and total work
together. Preserve offline actions, role isolation, independent failure
reporting, reproducibility and protected publication.

## Evidence to reproduce

Use these observations to select fixtures. Establish thresholds from
controlled measurements on the current graph.

- Across `3a349c58..8497b1b1` the framework catalog gained one WaylandServer
  import. Android host, Linux NucleusTypes and renderer keys all changed.
  Trace both recipe and resolved inputs to isolate the cause.
- Five cancelled jobs started Android host key prefix `8fd6c07f35e4`
  without logging completion. In contrast, 67 of 76 completed Linux test
  job products in [one run](https://github.com/nucleus-os/nucleus/actions/runs/48923034179)
  appeared as hits in [its successor](https://github.com/nucleus-os/nucleus/actions/runs/48923646024).
  Count completed reuse separately from abandoned work.
- Local Wayland iterations took roughly 27 and 104 seconds with under a
  second in tests. A warm full-image test alone took about 176 seconds.
  Measure compilation inside executable tasks separately from linking.
  Keep real workload coverage intact.

## Phase 1 — Explain cost and identity

Extend existing plan results, run records and [CI diagnostics](ci-diagnostic-artifacts-contract.md).
Join revision, attempt, role, target, configuration, task, key, dependency
output and producer across jobs. Record incremental events so an interrupted
run retains completed work and marks missing intervals unknown. Keep
diagnostics outside product identity. Redact secrets and host-specific
paths, bound retention and measure instrumentation overhead.

Record ready, queued, started and finished times with monotonic durations.
Separate local lookup, remote lookup, waiting for prerequisites, transfer,
verification, extraction, execution, signing and publication. Attribute
compiler, linker, packaging and test work inside actions. Capture bytes,
retry classes, concurrency and available CPU, memory and storage pressure.
Distinguish absent, evicted, untrusted, unavailable and changed inputs.
Compare canonical descriptions recursively to show the first changed
input on each causal path, including recipe files and consumed output
digests. Explain identical keys with different retrieval outcomes.

Reconstruct the dependency critical path including queue and handoff
delays. Join hosts by causal events, bound clock uncertainty and avoid
double counting overlapping waits. Report wall time, aggregate runner
time, completed reusable work, duplicate execution and abandoned work
separately. Keep cancellations distinct from source and service failures.

Gate on a local edit, a cross-job wait, a remote hit, a failed producer
and an interrupted attempt. Reconcile totals against traces, show unknown
coverage and explain a miss from both human and machine reports. Update
the generated skill and diagnostic contract with shipped changes.

Complete. Every resolving command writes a run record whose trace times
each kind of work a task's resolution does and each action by class, whose
results keep every settled task's key with its canonical inputs, and which
survives a killed run. A miss states its cause, `collider plan` shows the
first inputs that changed, `collider explain` follows a changed key through
its producers, and `collider report` totals a run, reconstructs its
critical path and joins jobs by the keys they exchanged. The
[diagnostic contract](ci-diagnostic-artifacts-contract.md) defines the
record and the [architecture](collider-architecture.md#observation) the
behavior.

Gate evidence: Collider's planner tests run each gate case through the
planner and read the result back from the run record. A local edit is
explained to its source from the plan, the human report and the JSON
report, and its critical path ends when the last task settled. A
cross-job wait joins two jobs' traces at the handoff. A remote hit shows
lookup and verification without execution. A failed producer is traced in
both jobs apart from cancellation. A killed attempt keeps its completed
work and reports its open spans unknown. On the Phase 5 Wayland release
and AddressSanitizer selection, 333 tasks, the report's critical path
equals the wall time (2m54.7s), and five paired fully reused runs took a
median 14.5s with the original Collider and 14.4s with tracing, so the
overhead is within run-to-run variation; recording costs about two
microseconds a span.

That run exposed excess work for Phase 2 to record and bound: comparing
the host's toolchains with the declared ones repeats for every task, which
is nearly all of a fully reused run, and the test product on the critical
path spends 57s compiling and linking in one action.

## Phase 2 — Establish the baseline and invalidation fixtures

Freeze the Phase 5 source and workload inputs. Retain the original Wayland
Phase 1 references separately. Use isolated stores and fixtures through
Collider. Cover both host
roles, Linux-built Android, representative debug, release and sanitizer
variants, SDK consumption and the Wayland workloads above. Separate cold
execution, local warm reuse, verified remote restore and identical replans.
Pin inputs and record host class, load, toolchain, flags and cache state.
Repeat paired trials, report sample counts, median and spread, and publish
tail estimates only with adequate samples. Record budgets for critical
path, runner work, bytes and storage from baseline variation before tuning.

For every mutation compare planned inputs, resolved keys, executed tasks,
output digests and validation selections. Distinguish unknown upstream
outputs at planning time from actual downstream misses. Compare warm
results to isolated clean builds and run consumer behavior checks.
Record current excess work explicitly. A stale hit blocks further reuse.

| Isolated mutation | Required effect |
|---|---|
| No change or documentation only | Stable product keys and no new build work |
| Linux-only Wayland import | Reevaluate the affected graph and preserve unrelated Linux, macOS and Android keys |
| Private body with unchanged compiler inputs for clients | Refresh implementation and affected runtime validation, reuse client objects |
| Package or public interface, serialized body or generated header | Refresh every compilation consuming the changed surface |
| Test source or bundle resource | Rebuild the affected test or package and validation, preserve unrelated production objects |
| Generator, recipe, toolchain, target, flags or native dependency | Change every affected action, preserve independent actions |
| Policy alone | Recheck cached evidence and reject newly forbidden dependencies |
| Module move or rename | Account for paths, debug information, module identity, installation and SDK metadata |

Gate on reproducible positive and negative controls. Keep a small deterministic
matrix in ordinary checks and run full paired measurements on matched idle
hosts. Never clear a developer's shared cache for a trial.

Complete, without recorded budgets. The [build qualification](collider-build-qualification.md)
owns the [invalidation matrix](collider-build-qualification.md#invalidation-matrix),
the trial procedure and the excess work the first trials exposed.
`COLLIDER_CACHE` gives a trial a cache of its own, and
`collider report --trials` reports each measure's sample count, median,
range and spread, with a tail estimate only from twenty samples.
`plan.Keys` derives every key of a catalog without a store, which is what
lets the matrix run with Collider's Go tests.

Gate evidence: every row of the matrix is a positive and a negative
control that Collider's Go tests derive on every change, and the private
edit, interface edit and restore rows repeat on the real compiler.
Isolated cold and warm trials of the frozen selection ran on Linux with
the original and the revised recipes and exposed the excess work the
qualification lists. Their timings are not recorded as budgets, and no
trial covered Android, SDK consumption or the debug configuration: Phases
5–7 measure the graph they change with the same procedure.

## Phase 3 — Bound recipe identity

Move catalog construction outside the import closure of executable recipes.
Keep one typed source of declarations. Resolve it in the planner for each
role, target, configuration and action. Pass immutable canonical inputs to
the action and derive its key from the same values. Include ordered search
paths and link arguments, source membership, generation, resources, tools,
platform conditions and consumed outputs as applicable. Sort only sets.
Reject missing inputs and ambiguous encodings. Exercise defaults and
changes to the resolver that affect generated arguments.

Continue hashing executable recipe code and its relevant transitive Go
imports. Moving declarations between files in one package leaves the same
hash scope. Never exempt a file that can change execution. Require a
whole-graph digest only for consumers of that whole graph. Derive Android
manifests, SDK exports and editor views from their actual projections.
Keep validation of the complete catalog independent of product hits.

Gate on the isolated Wayland import leaving Android and unrelated framework
keys unchanged, a portable dependency changing the Android projection,
and a recipe logic change invalidating all users. Verify planner and
producer agreement across roles and reproduce clean outputs.

Complete, except that clean outputs do not yet all reproduce. Declarations
live in `internal/modules`, which no recipe imports. The catalog resolves
them into a graph, and each framework task carries the canonical
description of what it reads on its role and in its configuration: its
key hashes that description and its run receives nothing else. Import
checks run when the planner resolves a module, the public-interface check
is a task over the compiled interface, and the Android host keys on the
manifest it generates. The [architecture](collider-architecture.md#tasks-and-keys)
describes the result.

Gate evidence: on the real catalog a Wayland import on Linux alone leaves
every macOS key, the Android host and unrelated Linux frameworks as they
were, and an import on every platform changes the Android host. In the
[matrix](collider-build-qualification.md#invalidation-matrix) a recipe source
change reaches every task of the recipe, and planner, catalog, command and
declaration sources reach none. Planner and producer agree because the
key and the run read one description, which `TestResolutionsAgree` holds
for both roles. A
resolution now works in one directory, so every interface and binary
module reproduced across the initial clean builds. Differences in 47
of 146 object outputs led to the
[Linux compiler reproduction check](collider-build-qualification.md#linux-compiler-reproduction).

## Phase 4 — Reuse compiled objects independently

Split executable, benchmark and test source compilation from linking,
assembly and execution. Give each operation its actual input products.
Preserve whole-module optimization, entry points, generated sources,
sanitizer instrumentation, debug paths, native interop and linker behavior.
Use an interface only where it completely describes compiler consumption.
Include package visibility, serialized code, binary modules for testable
imports where required, macros and native module maps. Retain the full
input whenever equivalence is unproved.

Key linking on the objects and link inputs actually read. Track installed
libraries, dynamically loaded code, resources, fixtures and environment
in assembly or execution as consumed. A changed runtime must reach its
tests even if executable bytes are identical. Preserve explicit repeats
and existing non-cacheable checks. Remove the combined action with its
callers. Measure added task, storage and publication costs.

Gate on unchanged test objects across an eligible private edit, correct
relinking and retesting, required recompilation for a changed visible
surface, and equivalent clean and incremental results across the matrix.
Retain conservative dependency closures until direct edges are verified.

For the frozen Wayland inputs, compare generated sources, binary
contents, linkage and installed resources across the original and
revised Collider on matched toolchains. Explain byte differences and
verify the same correctness checks on both builds.

Complete. An executable, benchmark or test suite compiles into objects
in one task and links in another, and
a lane keys on the libraries its runs load. Separating source locations
left binary modules and client keys stable across private edits. Phase 5
moved navigation to the checkout index. The combined action and its class are
gone. The split adds eight tasks to the 333 of the frozen selection.

Gate evidence: on the frozen sources a private edit to a `WaylandWire`
function body recompiled no program's objects, relinked the programs
above it and reran their lanes, 13 of 47 tasks; a new `package` member
recompiled every consumer, 19 of 47; restoring the source resolved all 47
from the cache. The release and AddressSanitizer selection passes in three
of three cold builds, and the macOS test lanes pass with the split link.
The original and revised builds of the Wayland benchmark product have
byte-identical code and data in the executable and its 66 libraries, as
the [qualification](collider-build-qualification.md#equivalence-of-the-split-build)
records. The [storage](../graphics/render-benchmarking.md#post-collider-replay)
and [virtual KMS](../graphics/render-benchmarking.md#virtual-kms-replay-after-collider)
replays ran the workloads on the revised build. The [server measurements](../graphics/render-benchmarking.md#wayland-protocol-measurements)
remain available separately. Build equivalence rests on the artifact
comparison and correctness checks.

## Phase 5 — Verify dependency scope and schedule the critical path

[Module enforcement](collider-architecture.md#frameworks) and the
[real compiler edits](../architecture/system-architecture-qualification.md#real-client-and-control-edits)
establish the corrected closures. The [matched trials](collider-build-qualification.md#phase-5-scheduling-trials)
reproduced the Linux selection and every Mac library tree. Continue
comparing compile, link, installation and test inputs against the
[post-cutover baseline](../architecture/system-architecture-qualification.md#build-comparison).
Keep the older Wayland fixture separate from the current Swift server.

### Select Collider and hygiene checks by input

The [planner](ci-architecture.md#check-selection-trial) reports an
independent decision for each check alongside the full workflow.
The [maintainer fork](collider-build-qualification.md#hosted-check-selection)
exercised a changed base and the full-check fallback. The catalog
now shares checkout reads among edit cases. Its repeatability check
still reads a fresh snapshot. Every hosted race suite reruns the tests.
The [timing trials](collider-build-qualification.md#matched-check-timings)
saved 42–112 runner seconds on warm Swift selections after that change.
One selection finished later even without waiting for product planning.
Keep the three checks independent of that plan. Measure actual dispatch
on an [approved external fork](contributor-ci-plan.md#phase-1-check-every-pull-request-on-hosted-runners)
before enabling omissions.

Use those decisions for the [checks outside the product matrix](ci-architecture.md#jobs)
on protected pushes and pull requests once qualified. Keep planning on
every triggered revision. Separate the Go race suite, real catalog tests
and launcher checks by role, and Swift, Go, skill, shell and documentation
hygiene by section. Decide before allocating runners or installing tools.
Preserve independent job starts where waiting for the full product plan
would cost more.

Derive each check's inputs from what it exercises. Include tests, fixtures,
module files, recipes, launcher and setup scripts, role and toolchain pins,
workflow and checker policy. Audit [real catalog tests](../../collider/internal/catalog/keys_test.go)
that read the checkout. Separate those checks from isolated Go tests
when necessary to preserve coverage on a Swift-only edit. Validate the
actual runner whenever a job uses it. A previous setup report cannot
describe a new runner.

Omit work only with verified successful coverage of the same inputs,
role and policy from a trusted baseline. Account for every change since
that baseline, including cancelled pushes and changes to the pull
request's base. Never accept a cache hit, an empty product matrix or a
contributor's result as proof. Run the affected checks in full on changed
inputs. Run the complete set when coverage or scope is uncertain or the
selection policy changes. Keep existing event filters and trust boundaries.

Report each decision, its reason and the supporting revision in the run
summary. Prove selection against full runs with the
[hosted check matrix](collider-build-qualification.md#hosted-check-selection)
before enabling skips. Require equivalent failure detection and measured
savings on warm revisions without delaying broad rebuilds. Update the
workflow, CI contract and contributor gates together when this lands.

### Schedule product work

The [Android comparison](collider-build-qualification.md#android-chain)
identified Swift host dependencies as the largest cold cost. Stable
staging brought forced warm Swift Build from 54.1s to 2.9s. Two local
checkouts and the hosted runner matched all four output digests.
Keep the cross-host reproduction check when compiler settings change.

The [hosted publication burst](collider-build-qualification.md#hosted-publication-burst)
with downstream priority at both CPU admission and request dispatch
cut median handoff but increased p95, especially for runtime assembly.
Reserving every other registry start for the oldest request halved
verification time in the saturated queue fixture. Repeat on a broad
hosted workload at the same 1,800 requests per minute. Include common
producer and consumer pairs and report the full population separately.
Compare product-ready to consumer-start delay, build slot contention,
publication time, retries and terminal failures at the same aggregate
request budget. Compare co-location of serial chains against independent
publication and concurrency. Preserve bounded adaptive waits with jitter,
deadlines, failure propagation and a final verified lookup.
Adopt notifications only if measured residual wait justifies them. A
notification can wake a reader but cannot authorize a product.

Gate on a cross-job chain, a wide fan-out, a slow Android producer and a
failed prerequisite. Demonstrate reduced handoff delay within service
request budgets, no starvation, continued independent work and bounded
failure latency. Preserve seat exclusivity and benchmark isolation.

## Phase 6 — Share expensive work across protected revisions

Keep revision isolation under the [current hosting model](ci-architecture.md#events-and-trust).
The five interrupted Android starts and 67 completed products reused
by the next push show the cost and the limit of existing reuse.
The concurrency group cancels the producer with its revision. Attempt
artifacts cannot grant an independent producer authority to publish.
There is no durable claim with renewal and fencing in this workflow.
Require a cancellation-independent owner under the same protected
identity and a verified claim mechanism before trying the following
protocol. Preserve the existing signer and fork boundary.

Separate supersedable revision checks from expensive production only for
measured repeat offenders. First prove the hosting model can keep a producer
alive across cancellation while preserving [CI trust](ci-architecture.md#events-and-trust).
Design the ownership and permissions before enabling writes. Keep the
protected workflow identity and ref verifiable. Reject any design requiring
a broader signer, writable pull request state or unverified handoff.

Coordinate by trust domain, role and full resolved key. Recheck the store
before claiming work. Use an atomic claim with expiring ownership, renewal,
bounded subscribers and fencing against stale owners. Attach a successor
only after independently deriving the same key. Coalesce pending demand,
bound orphan grace and stop unneeded work. Recover from owner death and
lost notifications. Verify content and proof before accepting completion.
Treat conflicting outputs for one key as a reproducibility failure.

Keep pull request exchange attempt-local. Every revision evaluates its
own graph, policy and tests and owns its final result. Product reuse grants
no authority to publish an SDK or claim a newer revision passed.

Gate on successive identical requests during production, changed keys,
cancellation before and after publication, expired claims, duplicate
completion, unavailable coordination, forged results and untrusted forks.
Require one healthy producer per shared key, bounded recovery, no false
success and lower total work in a matched push burst. If hosting cannot
provide safe coordination, keep revision isolation and document the
measured residual cost and technical blocker before revising this phase.

## Phase 7 — Qualify reliability and freeze regression checks

Repeat the [reliability controls](collider-build-qualification.md#reliability-controls)
on the final schedule, including the checkout lease and independent
account budget. Keep the hardware lanes separate from hosted measurements.

Exercise interrupted downloads, signing outages, delayed manifest and
proof visibility, digest mismatches and exhausted retries against controlled
fixtures. Check the existing retry and signer changes before adding work.
Bound transient retries and report service failures distinctly. Fail closed
on trust failures. Keep acquisition and publication outside offline builds.

Exercise Linux sandbox setup under thread migration and parallel starts.
Confirm the socket filter applies before untrusted execution and setup
failure stops the action. Interrupt plan sessions at each lifecycle stage.
Measure unique retained bytes, shared storage and active owners before
classifying leaks. Reclaim only proven abandoned state under exclusive
ownership. Test concurrent worktrees, abrupt death and cleanup races.

Repeat Phase 2, including no-op cost and the intrinsic full-image workload.
Require all invalidation contracts, verified consumer behavior, bounded
storage and no unexplained regression outside the recorded budgets.
Run Collider's Go suite from its module through the pinned tool and verify
both hosted roles and affected framework, sanitizer, Android and SDK lanes.
Record remaining limitations and transfer durable rules to Collider, CI
and diagnostic contracts. Carry the fixture matrix and measured budgets
through every domain move and the final SDK audit.
