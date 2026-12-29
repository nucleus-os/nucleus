# Collider project isolation

Status: deferred. Review after [rendering Phase 13](../graphics/rendering-plan.md#phase-13--qualify-hardware-display-paths-and-hosts)
has qualified the hosts. Start Phase 1 when an independent SDK consumer
can exercise the same machine resources and demonstrate a concrete
orchestration need. Keep the current execution order until then.

## Invariant

Two independent repositories can plan, build, diagnose and qualify their
own products with one Collider implementation. They coordinate access to
physical resources while retaining separate inputs, products, records
and publication authority. Each works from a clean checkout without the
other repository, its credentials or its CI.

A developer can explicitly select a trusted platform worktree and build
an independent consumer against its current public exports. The next
consumer build picks up uncommitted platform edits without creating an
SDK archive, publishing a release or changing tracked dependency pins.

Open the common parent directory directly in VS Code and edit any
supported repository with completion, diagnostics, go-to-definition and
find-references. After installing the editor tools once, the developer
needs no per-repository configuration or saved workspace file. Opening
a checkout alone gives the same results. The parent owns no build graph.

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
Trace how [development SDKs](../distribution/swift-sdk-distribution.md#development-builds)
select a fixed candidate. Identify which steps a live worktree needs to
repeat after an edit and which outputs it can reuse.

Open the fixture and platform separately, then open their common parent
as one folder. Trace how the editor discovers project roots, chooses
toolchains and starts language servers. Compare [Collider BSP and
SourceKit-LSP](collider-architecture.md#frameworks) with SwiftPM
discovery and gopls for Collider's nested Go module. Record the compiler
arguments, index location and navigation results for each root. Include
a linked worktree and a mirror with identical sources.

Inventory the writers and readers of local run records, benchmark results,
traces and graphics captures. Distinguish evidence needed after a checkout
is removed from disposable compiler state.
Record cold execution, a warm repeat, one edit, verified restoration,
failure and cancellation separately. Preserve the
[invalidation matrix](collider-build-qualification.md#invalidation-matrix).

**Gate.** Name the assumptions each consumer needs, the measured cost
of current behavior and the operations the existing CLI cannot cover.
Identify where parent-folder results diverge from standalone results
and which gaps belong to the editor, language server or build provider.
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

Resolve an upstream export before taking downstream execution locks.
Never hold a checkout or machine lock while waiting for a nested build
that needs it. Keep the exported inputs alive until the consumer exits.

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

### Local SDK development

Default to the consumer's published pins. Allow a one-command selection
or an explicit preference scoped to one consumer worktree. Keep it
outside tracked files. Show the selected platform root, revision, local
changes, target and resolved export digest. Reset restores the pins.
Never discover a sibling by name or silently fall back on a failed build,
missing checkout or incompatible export.

On each invocation ask the selected platform to resolve only the public
products, tools and dependencies required for the requested targets.
Use its normal input discovery and incremental keys, including staged
and unstaged edits, new declared inputs, removals and generator inputs.
The revision alone cannot identify the result. Pass only public product
requests upstream. Keep the consumer's graph, paths and logs downstream.

Expose one immutable set of outputs with the same package identity,
interfaces, visibility, resources and plugins as an SDK packaged from
the same inputs.
Reuse the platform's built outputs directly through a local export.
Keep internal modules and source targets inaccessible. If inputs change
during resolution or execution, finish from a consistent snapshot or
invalidate the affected work and retry. Never mix generations.

### Editor discovery and navigation

Discover supported projects inside the opened folder, including nested
packages and linked worktrees. Exclude `mirrors/`, generated outputs and
dependency caches. Respect editor trust before executing checkout tools.
Route each document to its owning project and toolchain. Use Collider BSP
for platform Swift and native targets, SwiftPM for Swift packages and
gopls for Go modules. Preserve each project's native language support
even when it has no Collider declaration.

Use the same target settings and SDK selection as the owning build.
Discovery grants no dependency access. Follow declared dependencies for
definitions and references across roots where source is available.
With published pins, resolve SDK symbols against the installed SDK.
With a live export, navigate public APIs in the selected worktree only.
Refresh diagnostics and navigation after edits, selection changes and
reset without reopening the folder. Keep each worktree's index separate.

**Gate.** Build the fixture from a clean source tree on Linux and macOS
without a sibling checkout. Compare its results with direct SwiftPM.
An unsupported role names what it lacks. Exercise moved checkouts,
identical target names, a changed resource and a toolchain change.
Show the expected rebuilds and the products left alone for each edit.
Switch between two platform worktrees at the same commit. Exercise an
uncommitted API addition, an edit during a build, a failed producer and
reset. Compare the local export with a packaged control from the same
inputs, including rejection of an internal import.
Extend the [checkout navigation test](../../collider/internal/bsp/navigation_test.go)
to exercise parent-folder discovery with duplicate module names. Check
the returned file paths and diagnostics before and after switching
worktrees and resetting to published pins. Confirm an unrelated broken
project leaves the other servers usable.

## Phase 5 — Isolate reuse and publication

Separate task identity from permission to reuse a result. Scope cache
lookups, scratch trees, run history, cleanup, credentials and remote stores
to their project and trust policy. Include all output-affecting inputs in
the key, including project recipes and delegated tool inputs. Retain the
[product store](collider-architecture.md#product-store) rules for Nucleus.
No other project inherits its publisher, proof policy or remote endpoint.
Allow local-only operation. Require explicit verified acquisition for
dependencies distributed across projects.

Key downstream work on the actual exports each task consumes. Record
local provenance separately from content identity. Prevent publication
of local exports and their dependent results, including on cache hits.

### Persistent local evidence

Let a developer select a persistent artifact directory per project outside
every checkout. Keep checkout-local storage as the default. Never infer a
destination from a parent directory or grant one project access to another
project's records. Keep compiler scratch, extracted products, active task
outputs, editor state and incremental identities in their owning checkout.

Allocate a unique run directory in the selected store before recording
evidence. Write run records, benchmark exports, Tracy and Perfetto traces,
RenderDoc and Nsight captures and diagnostic bundles there as they are
produced. Record project, checkout, revision, effective input identities,
host, target, instrumentation and outcome. Treat a worktree name as a
label. Preserve interrupted runs and keep active writes safe from cleanup.
Report an unavailable selected store explicitly. Never silently redirect
the only copy into a disposable checkout.

Resolve run IDs, logs and capture references from another checkout of the
same project without the original source path. Make retention and removal
explicit. Keep evidence out of build keys, product caches, source mirrors
and automatic publication. Preserve the existing CI diagnostic contract.

**Gate.** Attempt reuse with matching task names and bytes under the wrong
publisher, store and repository. Reject each unauthorized result. Verify
restoration with the right proof, offline local reuse, missing credentials
and cleanup during a concurrent read. Check that no request, diagnostic
or deletion crosses the configured boundary.
Record concurrently from two worktrees with identical task names. Interrupt
one capture, remove both worktrees, then reuse a worktree name. Recover the
completed evidence and identify the partial run from a fresh checkout.
Verify cleanup respects active writers, a second project's store and
previously retained evidence. Demonstrate unchanged build keys and hosted
diagnostics before retiring any manual archive workflow.

## Phase 6 — Select tests and explain work per project

Drive changed-test selection, resource admission, profiling and CI plans
from project declarations. Preserve the [diagnostic contract](ci-diagnostic-artifacts-contract.md)
and [build roles](ci-architecture.md#build-roles). Reuse collection tools
where the hosts agree. Each project owns its thresholds, release policy,
artifact audience and hardware evidence.

**Gate.** Compare affected lanes against a full fixture run after source,
resource, dependency, tool and test-only edits. Verify skipped and blocked
work, failure attribution, interruption and diagnostics on each role.
Select affected tests when only the selected platform's outputs change
and the consumer's own working tree is clean.
Run the platform checks against its own declarations alone. Use physical
display evidence for GPU timing and headless checks for behavior.

## Phase 7 — Qualify independent delivery

Deliver the selected interface as a pinned, verifiable release. Document
installation, compatibility, upgrade and recovery. Keep the platform's
own development workflow able to exercise changes before publication.
Use the synthetic project as the external consumer for release checks.
Pin Collider independently of the SDK it builds. Verify that CI ignores
local preferences and release jobs reject local inputs throughout the
dependency graph.

**Gate.** On a clean host with only the fixture and released inputs, plan,
build, test, explain a miss, observe resource contention and recover from
a failed upgrade. Compare repeated baseline measurements and account for
any regression. Verify the platform and application CLI independently.

On Linux and macOS, open a synthetic parent directory directly in VS Code
with the documented tools and a fresh profile. Include the platform, an
independent SDK consumer, a linked worktree and a mirror. Exercise
completion, introduce and fix a diagnostic, jump to a definition and
find references in each supported project and language. Verify a public
API edit appears only for consumers selecting that worktree. Check that
consumer navigation never enters the mirror or an unselected platform
checkout. Repeat with each repository opened alone and compare results.

Move lasting rules to [architecture](collider-architecture.md) and the
matrix and measured results to [qualification](collider-build-qualification.md)
when this plan closes.
