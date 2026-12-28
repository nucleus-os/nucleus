# Collider project isolation

Status: deferred. Review after [rendering Phase 9](../graphics/rendering-plan.md#phase-9--qualify-display-paths-and-hosts)
has qualified the hosts. Start Phase 1 when an independent SDK consumer
can exercise the same machine resources and demonstrate a concrete
orchestration need. Keep the current execution order until then.

## Invariant

Two independent repositories can plan, build, diagnose and qualify their
own products with one Collider implementation. They coordinate access to
physical resources while retaining separate inputs, products, records
and publication authority. Each works from a clean checkout without the
other repository, its credentials or its CI.

An SDK consumer can run a build beside a platform worktree measuring frame
time on the same machine. Today's [account locks](../../collider/internal/hold/hold.go)
coordinate participating commands. A separately invoked package build
does not participate. Use this case to prove cooperation without coupling
the projects' graphs. Limit the design to trusted repository engineering.
Keep application execution environments, a plugin marketplace and a
general build language outside the scope.

Preserve [Collider's engineering rules](collider-architecture.md#engineering-rules).
SwiftPM, Bun and other delegated tools keep their own source graphs and
incremental state. The [application CLI](../distribution/nucleus-command-line-tool-plan.md#shared-go-packages)
remains independently installable. An ordinary SDK application can still
build and run without Collider.

## Phase 1 — Measure and locate repository assumptions

Trace a request from the [launcher](../../tools/collider) through role
selection, catalog construction, input discovery, recipe identity, planning,
execution, reuse, diagnostics and CI. Record which operations read a fixed
path, module identity, toolchain pin, workflow, repository or store.

Use a synthetic SwiftPM consumer of a released SDK with a resource,
two independently selectable tests and a second checkout. Keep its
sources and tests independent of the platform module graph. Establish
direct package behavior and a platform control on each relevant role.
Record cold execution, a warm repeat, one edit, verified restoration,
failure and cancellation separately. Preserve the
[invalidation matrix](collider-build-qualification.md#invalidation-matrix).

**Gate.** Name the assumptions each consumer needs, the measured cost
of current behavior and the operations the existing CLI cannot cover.
Compare a pinned executable consuming project declarations with a
compiled project entry point using a released Go package. Choose the
smallest boundary that preserves key coverage, independent installation
and actionable diagnostics. Record the rejected alternative and the
condition for reopening it.

## Phase 2 — Separate declarations from execution

Keep platform module rules, recipes, toolchains, lanes and publishing
policy in the platform project. Give the planner explicit inputs for the
project root, selected graph, roles, stores and resources. Keep dependency
ordering, cancellation, process supervision and reporting shared.
Migrate the current caller with each extraction. Preserve the independent
command trees and existing shared packages.

**Gate.** Compare the platform graph, affected selections, resolved keys
and run records with Phase 1. Explain every changed key, including recipe
moves. Require unrelated products to remain reusable. Verify missing
inputs, blocked tasks and cancellation against the existing checks.

## Phase 3 — Coordinate resources across projects

Preserve checkout-local exclusion. Use the same account-level locks and
ordering in every participating checkout. Keep ordinary work concurrent
where safe. Serialize holders of a particular seat or device. A physical
benchmark or display lane that needs the machine alone must wait for
ordinary work and exclude later arrivals until it releases the machine.
Document what remains outside coordination, including direct tool calls.

Expose resource, wait reason and an opaque holder identifier across
projects. Keep paths, task names, arguments and log references within
their project. Locks provide scheduling among cooperating processes
under one account. They provide no access control.

**Gate.** With two synthetic roots, exercise simultaneous builds, a queued
exclusive request, contention in both directions, cancellation and a killed
holder. Verify progress without starvation, release after interruption and
useful `collider locks` output without disclosing the other project's inputs.
Repeat across supported tool revisions sharing the same machine.

## Phase 4 — Build from independent project inputs

Declare a project's own targets, inputs, outputs, tool requirements, role
capabilities and test relationships through the Phase 1 choice. Resolve
from its root regardless of the caller's working directory. Reject missing
or ambiguous declarations before execution. Acquire pinned inputs before
offline actions. Keep platform setup, submodules and deployment defaults
out of the consumer. Start with local outputs in separate project roots.

**Gate.** Build the fixture from a clean source tree on Linux and macOS
without a sibling checkout. Compare its results with direct SwiftPM.
An unsupported role names what it lacks. Exercise moved checkouts,
identical target names, a changed resource and a toolchain change.
Show the expected rebuilds and the products left alone for each edit.

## Phase 5 — Isolate reuse and publication

Separate task identity from permission to reuse a result. Scope cache
lookups, scratch trees, run history, cleanup, credentials and remote stores
to their project and trust policy. Include all output-affecting inputs in
the key, including project recipes and delegated tool inputs. Retain the
[product store](collider-architecture.md#product-store) rules for Nucleus.
No other project inherits its publisher, proof policy or remote endpoint.
Allow local-only operation. Require explicit verified acquisition for
dependencies distributed across projects.

**Gate.** Attempt reuse with matching task names and bytes under the wrong
publisher, store and repository. Reject each unauthorized result. Verify
restoration with the right proof, offline local reuse, missing credentials
and cleanup during a concurrent read. Check that no request, diagnostic
or deletion crosses the configured boundary.

## Phase 6 — Select tests and explain work per project

Drive changed-test selection, resource admission, profiling and CI plans
from project declarations. Preserve the [diagnostic contract](ci-diagnostic-artifacts-contract.md)
and [build roles](ci-architecture.md#build-roles). Reuse collection tools
where the hosts agree. Each project owns its thresholds, release policy,
artifact audience and hardware evidence.

**Gate.** Compare affected lanes against a full fixture run after source,
resource, dependency, tool and test-only edits. Verify skipped and blocked
work, failure attribution, interruption and diagnostics on each role.
Run the platform checks against its own declarations alone. Use physical
display evidence for GPU timing and headless checks for behavior.

## Phase 7 — Qualify independent delivery

Deliver the selected interface as a pinned, verifiable release. Document
installation, compatibility, upgrade and recovery. Keep the platform's
own development workflow able to exercise changes before publication.
Use the synthetic project as the external consumer for release checks.

**Gate.** On a clean host with only the fixture and released inputs, plan,
build, test, explain a miss, observe resource contention and recover from
a failed upgrade. Compare repeated baseline measurements and account for
any regression. Verify the platform and application CLI independently.
Move lasting rules to [architecture](collider-architecture.md) and the
matrix and measured results to [qualification](collider-build-qualification.md)
when this plan closes.
