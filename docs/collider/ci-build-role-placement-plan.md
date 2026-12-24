# CI build role placement

Status: active. Phase 1 is open. This work is independent of hardware
qualification and the rendering sequence.

## Invariant

Run portable work on Linux when the declared Linux environment can
produce and verify the required result. Reserve hosted Mac capacity for
evidence that requires macOS, an Apple toolchain or a Mac host. A queued
Mac job may delay a dependent release. It must leave independent Linux,
Android and Web work free to finish.

Measure three outcomes separately. Count Mac jobs that request a runner,
measure occupied Mac runner minutes, and identify which results wait for
Mac provisioning. Moving a generator out of a job that still runs saves
work but may save no provisioning requests.

[CI role execution](ci-role-execution-plan.md) owns runner consolidation
and the timing of release reproduction. Share the baseline with that
plan. Compare placement changes with the runner arrangement held fixed
so the two plans count each removed request once.

Preserve [CI trust and qualification](ci-architecture.md), including
reproduction, protected publication and fresh external consumers. Keep
full role checks and hygiene. The existing
[check selection trial](ci-architecture.md#check-selection-trial) is
reporting only. This plan grants no permission to skip checks.

## Phase 1 — Identify Mac dependencies and establish the baseline

Trace the [catalog](../../collider/internal/catalog/catalog.go), target
[scopes](../../collider/internal/catalog/scopes.go), resolved task graph,
release gates and [workflow](../../.github/workflows/ci.yml) together.
Include jobs outside the product graph, such as Collider's race and
launcher checks, reproduction, package consumers and SDK candidates.
For each Mac allocation record its trigger, host dependency, output,
consumers, evidence it supplies and the effect of an unavailable runner.
Distinguish the host that executes a task from the targets it verifies.

| Work | Starting decision | Evidence needed to change it |
| --- | --- | --- |
| Vulkan generation, registry fixtures and generated-source comparison | First Linux migration | Matching output, diagnostics and consumer behavior |
| Other generators, documentation and metadata checks | Inspect each input and tool | Prove portability, including any use of Apple SDK modules or symbol graphs |
| Metal, AppKit, macOS runtime and XCFramework work | Keep on macOS | Retain compilation, linking, packaging and execution on their declared host |
| Mac reproduction, launcher, compatibility and external consumer checks | Preserve independent evidence | Identify precisely which host behavior the check exercises before moving any substep |

Compare representative protected pushes and pull requests for an
unchanged product graph, a Linux-only change, a generator change, shared
Swift code, Apple-only code and a new SDK candidate. Include a run
delayed or cancelled during Mac provisioning. Pair Actions job and step
timestamps with Collider plans, keys and run records. Separate dependency
wait, runner wait, setup, execution and transfer where timestamps allow.
Count cancelled attempts and retries. Mark unknown intervals explicitly.

**Gate.** Record the baseline in
[hosted job selection](collider-build-qualification.md#hosted-job-selection).
For each case identify which Mac requests a placement change can remove,
which it can shorten and which it cannot affect.

## Phase 2 — Move Vulkan generation to Linux

The [Vulkan recipe](../../collider/internal/vulkan/task.go) selects
Xcode's compiler and formatter. The catalog assigns the producer to
macOS and the scope table treats generation and comparison as shared
checks. These are three separate decisions.

1. Capture the current Mac output, registry fixture results and failure
   diagnostics at one revision. Exercise the same generator with the
   pinned Linux Swift compiler, FoundationXML dependencies and formatter
   inside the declared offline environment. Compare two clean Linux
   outputs with each other and the Mac baseline. Investigate every byte
   difference, including ordering, formatting and host paths. Keep the
   checked-in source unchanged for the host move.
2. Move the recipe, generator registration and derived check together.
   Declare all tool and runtime inputs, remove the Mac recipe and retain
   one producer. Keep shared scopes unless a separate dependency audit
   proves a narrower scope correct. A role change requires fresh producer
   evidence even if its output digest stays identical.
3. Verify local regeneration on Linux without a Mac, and consumption of
   the Linux product from macOS through normal Collider resolution.
   Check a clean tree, stale output, a registry/header mismatch, a
   generator-only edit preserving output and an actual binding change.
   Compare the resolved keys and executed consumers with the
   [invalidation matrix](collider-build-qualification.md#invalidation-matrix).
4. Update [generated sources](collider-architecture.md#generated-sources),
   [binding instructions](../../bindings/vulkan/README.md),
   [Vulkan qualification](../graphics/swift-vulkan-qualification.md)
   and role, scope, availability and release fixtures together.

**Gate.** Linux produces and checks the committed binding from cold
inputs while Mac capacity is unavailable. Linux Vulkan and Android host
checks pass. An unchanged generated tree preserves unrelated products.
An invalid or stale tree fails before publication. Report any remaining
Mac requests for this revision and their reasons.

## Phase 3 — Remove remaining portable work from Mac jobs

Use the Phase 1 inventory to move each proven portable task to one Linux
producer. For mixed tasks, split only where the portable output has a
stable contract and the saved work justifies transfer and setup. Keep
Apple-specific validation with its consumer. Check that a split does
not introduce a new cross-role dependency on a critical path. Preserve
the existing single Mac product job and the independence of reproduction
and outside consumers.

Derive scheduling from task keys, trusted products, reproduction records
and release requirements. Reuse the existing planner. Do not add workflow
path filters, switches that turn a role off, alternate producers or a
self-hosted fallback. If the only remaining request is an unconditional
Collider check, document its cost and refer the decision to
[contributor CI](contributor-ci-plan.md#select-collider-and-hygiene-checks-by-input).
Its approval and coverage requirements remain in force.

**Gate.** Each remaining Mac allocation has a documented host or
verification requirement. Replay the baseline cases with cold and warm
products. Check protected runs and read-only contributor runs separately.
An Apple change still selects every affected native check.

## Phase 4 — Verify behavior under provisioning failure

Replay [missing machines](collider-build-qualification.md#missing-machines)
and [release qualification](ci-architecture.md#release-qualification)
with Mac jobs queued, failed, cancelled and without a machine. Exercise
both present and missing trusted inputs. Check an independent Linux
package, a genuinely shared dependency, a changed Apple package and
the SDK release. Verify that retries request only outstanding
product work and repeat every mandatory gate.

Require independent results to finish without waiting for the overall
workflow verdict. Name missing evidence on blocked releases. A missing
Mac result cannot count as success, and a combined SDK candidate still
requires both platforms. Keep physical Apple GPU evidence separate from
hosted compilation.

**Gate.** Compare the same workload classes with the baseline. Publish
observed changes in runner requests, occupied minutes and dependency
wait, including added Linux work and transfer cost. Separate observed
hosted results from planner simulations. Move durable placement rules
into CI architecture and repeatable checks into build qualification,
then retire this plan.
