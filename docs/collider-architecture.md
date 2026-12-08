# Collider Architecture

## Invariant

Collider orchestrates repository-scale work that no individual build system
owns: cross-system dependency ordering, typed artifact handoff, sandboxed
execution, storage coordination, scheduling, run attribution, and boundary
validation. SwiftPM, llbuild, CMake, Ninja, Soong, ccache, and package managers
retain their own source-level dependency graphs, incremental state, and output
layouts.

The engine is product-neutral. The `collider` executable is the Nucleus
application that owns command grammar, workspace discovery, component
composition, Nucleus path policy, and selection of the build role's executors.

## Build Roles

Nucleus targets macOS on Apple silicon and Linux on x86_64. Collider has two
build roles, macOS arm64 and Linux x86_64, and every task belongs to exactly
one. Each role does everything it can on its own architecture: the Linux role
builds the Linux graph with the host's own x86_64 tools, runs every Linux test
lane, release gate, and package qualifier, and builds Android with the
official `linux-x86_64` NDK. No role builds for an architecture it does not
run as its host, so a build tool -- a Swift macro, a package plugin, a code
generator -- always builds for the machine that executes it. Linux arm64 is
not a supported target, and macOS runs no containers. Planning places every
task through the context of the host's role; a task its role cannot execute
fails by naming the role that does, and a host that plays no role fails before
planning. Windows is a third role under the
[Windows Vulkan app host plan](windows-vulkan-app-host-plan.md).

The host is the Linux build environment. Every Linux action runs in a
bubblewrap sandbox over the host's own root, read-only, with the toolchain,
Ubuntu packages, and NDK the host installs. No builder image and no target
Swift SDK exist: Linux builds compile natively against the host's root, as a
consumer's stock `swift build` does. A Linux task's identity names the
environment it reads: the Ubuntu release, the versions of the toolchain every
build uses, the versions of the declared packages its recipe reads, and for
Android the NDK revision and the Swift Android artifact bundle. Protected main
builds on GitHub's `ubuntu-26.04` image, so Ubuntu 26.04 LTS is the build and
link baseline of every delivered Linux product; a developer's machine on a
newer release builds and tests the same graph with its own products and never
becomes that baseline. Until the [hosted CI plan](hosted-ci-plan.md) completes
Phase 6, the macOS role still builds Linux arm64 in an Apple-container guest
and cross-compiles x86_64 there; that path, its builder image, and its target
Swift SDK are deleted, not maintained.

## Engine and Application Boundary

Reusable graph, identity, planning, persistence, download, execution, and
storage types live under `collider/engine`. Engine modules contain no Nucleus
workspace paths, environment variables, component names, or command routes.

Nucleus recipes and application composition live under `collider/Sources`.
`ComponentRegistry` assembles only the catalog required by the selected command.
One invocation explicitly owns its workspace context, execution backends, cancellation
domain, run registry, logging configuration, and component catalog. The engine
does not import ArgumentParser, Nucleus recipes, or workspace policy.

Build definitions remain ordinary Swift in recipe modules. Collider has no
build-definition language, rule ecosystem, compiler wrapper, or per-file action
graph. Semantic recipe actions retain their domain intent instead of lowering
into a generic shell-command vocabulary.

## Artifact Identity and Incrementality

A task re-executes when, and only when, an input it actually reads has
changed. A task is identified by its own semantic configuration and the
content of the artifacts it consumes, never by the recipe that produced them.
Consuming an artifact means consuming the part of it the task reads, not
everything its producer bundled together. Ordering and package preparation
establish execution readiness; they do not make unrelated source or manifest
declarations semantic inputs. A consumer waits for its producers before its
final cache assessment, and an unchanged published artifact stops invalidation
at that boundary. A task declared to run every time re-runs its own action
without moving its output identity when its own inputs are unchanged; an
always-run task whose output identity moves converts itself into an always-run
subgraph. Two tasks never produce the same output under different identities.

No tool that produces a delivered artifact receives a host path. In every
product execution environment the workspace is `/nucleus/workspace` and the
store is `/nucleus/cache`; on the Linux role the bubblewrap sandbox binds them
there, and where the host keeps those trees is Collider's private bookkeeping.
A product object, task identity, workspace name, and cache entry are therefore
identical whichever checkout produced them, which is what lets a product
fetched from the product store match a task on any machine. Placement
independence is established by execution, not repaired afterward: Collider
applies no prefix mapping to compiler invocations and no host-path rewriting to
identities. The canonical paths are bind mounts, never symbolic links or
conventions tools are asked to honor. They bind for one admitted run, so a
store admits one run at a time. macOS host execution sees real paths; it
produces Collider and build tools, and its host-path identity is resolved by
Phase 3 of the hosted CI plan before its products are fetched across machines.

A Collider task represents a coarse-grained artifact or validation boundary.
Host SwiftPM work always reaches SwiftPM, allowing SwiftPM and llbuild to decide
whether compilation is necessary. Sandboxed work retains an outer input gate
because avoiding sandbox and bind preparation is a meaningful boundary-level
optimization. Phase 3 of the hosted CI plan gives host Swift work the same
identity, so the planner stops forcing it.

Swift product and test requirements own their compilation artifacts separately
from the action consuming their results. Lowering consumes those references
and the invocation's compiler/image inputs; it orders after package preparation
and host dependency resolution. It never promotes packaging inputs or walks
consumer dependencies to infer compiler prerequisites. Owners sharing one
product must agree on its compilation artifact set. The expanded execution
graph, including owner-completion edges, is validated before priority assignment.

Downloaded bytes have one digest-addressed cache. Deterministic generators run
from declared inputs and outputs; Collider does not snapshot their outputs into
a second artifact cache. A successful process exit is sufficient for a terminal
host product. Additional validation exists only for an artifact consumed by a
downstream task or crossing a sandbox-to-host publication boundary.

SwiftPM product locations come from its public interfaces. Collider does not
reconstruct private SwiftPM intermediate directories or duplicate SwiftPM's
build-before-test semantics.

A catalog-stage action is an ordinary action the catalog itself consumes, so
it executes while the catalog is being built rather than as a planned task. It
has an identity, persisted task state, a host phase, and task events in the run
record exactly as a planned task does, and concurrent requests for one stage in
one process execute it once. An action whose real inputs are known only after it
runs reports them as discovered inputs: the paths it read, recorded with their
digests in the task state. Reuse requires the declared identity to match, every
discovered input to still hash to its recorded digest, and the outputs to
validate. A discovered input that changed or disappeared re-executes the action.
Discovered inputs are available to every action, planned or catalog-stage, and
the planner treats a changed one as an unclean task.

The Swift package graph the catalog consumes is one such stage. One query to the
host build of the pinned SwiftPM driver loads every package root the workspace
builds from -- the Nucleus root, the assembler root, and the engine root, as
far as they exist -- and its discovered inputs are every manifest and resolution
file the load read. An unchanged checkout therefore reuses the graph on a digest
check, and one changed manifest or pin re-executes the query once. The query and
its task state belong to one set of absolute roots, because the graph names
absolute paths; each root's dependency checkouts resolve into a scratch named by
the root's placement-independent path, so two checkouts of one revision share
them. Collider maps the driver's document directly onto
`SwiftPackageSourceGraph` and never reconstructs package structure or settings
from `describe` or `dump-package` output.

The Linux role pairs the host's Swift 6.4 toolchain with a Collider-built
Nucleus SwiftPM/SwiftBuild host-tool artifact. The pinned SwiftPM and
SwiftBuild checkouts are root submodules. Collider resolves their exact package
closure on the networked host, compiles `swift-package-manager` natively and
offline, and publishes a bounded directory containing that unified executable,
its `swift-package`, `swift-build`, and `swift-nucleus-driver` links, matching
resources, and source/compiler provenance. Production SwiftPM actions bind
that directory read-only. Their typed artifact references retain its producer
edge, and its revision participates in every Linux SwiftPM action identity.

Production Linux build and test actions cross a typed request/event boundary
through `swift-nucleus-driver`. The driver maps requests directly into the
pinned SwiftPM command and build-system APIs, uses SwiftBuild through SwiftPM,
and emits structured progress, command, completion, and product-publication
events. Collider neither rebuilds human-oriented SwiftPM argument lists for
these actions nor parses console output for control data. The complete boundary
is defined by the [SwiftPM overlay driver architecture](swiftpm-overlay-driver-architecture.md).

Production actions invoke the bound unified executable directly, select its
command mode explicitly, and use the host's Swift compiler through
`SWIFTPM_CUSTOM_BIN_DIR`; they never resolve the toolchain's adjacent SwiftPM.
No GitHub workflow or external release artifact is part of this graph. The
overlay replaces no compiler, driver, LLVM, Clang, or standard library
component. Its fork changes are limited to the typed Nucleus driver and to
selecting Swift Testing tests from SwiftPM's parsed options rather than from
the process command line, so a caller that is not the command line can select
and skip tests. The fork's host-SDK preservation for cross-built host tools,
and the `nucleus-os/swift-build` fork behind it, exist only for the macOS
role's Linux cross-build and are deleted with it.

Specialized build and packaging steps bind hashed, read-only entrypoints
rather than deriving entrypoint-only images; the execution identity covers the
bind and the entrypoint, and the task input covers the script bytes. Until
Phase 6 of the hosted CI plan deletes the Apple-container backend, the builder
image, and the target-SDK store, planning validates clean image outputs
against the runtime image catalog so a deleted local image rebuilds through its
declared preparation instead of falling through to a registry lookup.

Collider cache identities use one `IdentityEncoder`. Values are appended in
semantic source order with explicit primitive discriminators and unambiguous
length framing; records, optionals, and ordered sequences preserve their
boundaries. Callers sort only collections whose domain semantics are unordered.
`FilePath` values alone pass through the relocation map. Identity bytes are an
internal same-build implementation detail: an encoding change deliberately
invalidates recorded task state instead of introducing field numbers, schema
versions, compatibility readers, or parallel encoders.

Git source inputs identify the effective Git-owned tree, not the current commit
object plus a working-copy overlay. Tracked contents after modification and
deletion, non-ignored untracked files, executable bits, symlink targets, and
materialized nested-checkout trees participate. Checkout placement, branch,
commit, and dirty state do not. A task that consumes Git metadata declares that
metadata separately as a semantic input.

File content occupies one identity domain, the Git object identity, taken from
the index where Git already holds it and computed where it does not. One domain
is what makes identity a function of content rather than of commit state:
distinguishing an index identity from a separately computed digest would change
a closure when content is committed without changing, invalidating every
derived identity on commit. The same reasoning forbids identifying a clean
nested checkout by its recorded commit while walking a modified one, so nested
checkouts are always walked.

Content is read only where Git cannot answer for it. A tracked path that Git
does not report as differing from the index carries the identity, type, and
executable bit the index records, and is neither read nor stated. A deletion is
a difference, so a path Git answers for is present without checking. Capture
therefore costs the size of the working tree's divergence rather than the size
of the tree. `assume-unchanged` and `skip-worktree` entries are rejected rather
than trusted, because both instruct Git to report a path as unmodified without
inspecting it, and an identity resting on that word would claim content the
working tree may not hold.

Capture is not a task, so each checkout reports the paths Git identified and
the paths whose content must be read before reading any of them.

A product crossing a build, qualification, packaging, or development-transport
boundary uses `ProductArtifactEnvelope`. Its content identity covers source and
submodule closures, producing task, runner/execution/artifact platforms,
toolchain and SDK inputs, host environment record, configuration, semantic arguments,
archive and tree digests, individual files, executable metadata, dynamic
libraries, producer trust domain, and required qualification roles. Declared
checkout, cache, home, workspace, and output roots become named placeholders;
an undeclared absolute host path makes construction fail.

Git provenance remains a separate digest-bound record. Identical bytes built
before and after commit therefore retain one product and task identity while
local-development and protected-`main` authority remain distinct. The local
filesystem product store keeps one immutable content-addressed bundle with any
number of provenance records. It rehashes the archive, payload tree, and every
file before consumption. Qualification reads only that stored bundle and emits
a separate record bound to product identity, provenance identity, declared
capability, evidence digest, and qualifier trust domain. OCI, translated, or
virtual execution cannot claim native Linux or physical GPU/DRM roles.

Native package retention treats the active and one rollback cohort generation
as the product-store live roots. After both package lanes
and their lifecycle qualifications complete, one always-assessed host action
prunes superseded package generations and removes only known product/archive
objects absent from the retained manifests. It runs even when package cohorts
are clean because a separate cache-prune operation can change reachability.
Unknown store paths survive. Generation stores declare their own naming pattern,
so cache pruning does not confuse legacy 24-hex names with digest-prefixed
names.

`collider package linux-runtime` consumes the exact x86_64 runtime publication.
On the Linux role it emits native Debian, RPM, and Arch cohorts containing separate runtime, session, development-host, and
complete-installation packages; Collider and Nucleus expose no parallel
installer.
Every emitted package and complete family cohort carries a
`ProductArtifactEnvelope` bound to source provenance and the exact consumed
publications. Repository enrollment is produced later with the explicit signing
identity; the unsigned package cohort cannot invent a keyring.

Distribution adapters preserve the staged payload byte-for-byte. In particular,
RPM disables `__os_install_post`; strip helpers never inspect or rewrite a
package payload.

Packaging work runs concurrently only where its inputs and writable state are
independent, and performance work never weakens source validation,
content-addressed product identity, offline execution, package qualification,
or product-store reachability. Expensive assembly writes only its immutable
package generation, product envelopes, and the payloads those envelopes need;
a separate lightweight host action publishes the completed generation to the
product store. Each package payload is materialized once and shared by the
family adapters, and RPM payloads use zstd level 7. A logical package is built
once for several architectures only when its payload, lifecycle metadata,
dependency relationships, and every family archive are byte-identical across
them; a distribution architecture value of `all`, `noarch`, or `any` does not
establish that. Product-store publication looks up the exact product and
provenance identities before materializing producer bytes: a hit revalidates
the stored product and writes nothing, and a miss clones the payload into a
private candidate, validates it whole, and promotes it atomically. Store
content is never hard-linked to a mutable generation or another product.

The `cef` component publishes the CEF distribution for Linux x86_64 under
`artifacts/cef/`. No package or Swift target consumes it;
Collider has no CEF installation task, prefix, or package input.

Task outputs have one description: producer, slot, path, and `PathValidation`.
An `ExecutableReference` is the only additional capability and the only output
reference that can become a command executable. Ordinary dependency ordering
uses `TaskOrderingReference`; Collider has no value-less typed result channel,
erased artifact-kind mirror, or reflected Swift type identity. Graph validation
checks real construction failures—unknown producers and slots—rather than
rechecking facts that `TaskBuilder` minted together.

## Execution and Scheduling

The scheduler protects declared filesystem effects and uses explicit execution
lanes: host-exclusive work, bounded sandboxed build work, and bounded
lightweight host work. It does not perform fractional CPU, memory, or I/O bin
packing. Concrete resource limits and job counts remain action inputs.

A run reports what it can disprove as early as the graph allows. Scheduling
serves two objectives -- total duration for a run that succeeds, and time to
first verdict for one that fails -- and serves neither by discarding the other.
Host-exclusive work is a whole-machine barrier, admitted only when nothing
runs, so a ready exclusive task takes an idle machine whatever its estimated
cost: its duration is paid wherever it runs, and the drain that empties the
machine is free only when it is already empty. No task declares its own
priority. A task that checks a read-only invariant about state a previous run
left is a separate root that consumes nothing, so it runs before this run
changes anything; the action that changes that state keeps the ordering its
correctness requires. Each executed task records its ready-to-start delay
beside its duration, and the run reports tasks whose delay exceeded their own
duration. Duration samples persist for every task that completed, whether or
not the run succeeded; a failed or cancelled task records none.

Each architecture has one Linux SwiftPM build context. A lane states the
configuration it builds rather than receiving one by omission, and lanes that
compile the same package closure share a context. A release context's tests
compile in its own `testing` context, because SwiftPM compiles every test
module for `@testable` import and a release `swift build` does not; the runtime
lane and the release gates share that testing scratch, and the product builds
keep the release one. The release gates therefore gate the release
configuration compiled for testing.

Every command that can execute work or mutate repository-owned state first
acquires its store's kernel lease and holds it through runtime shutdown and
run finalization. Each account owns its store, so the lease admits one graph
per store. Dry-runs and inspection commands never acquire it, so
`collider status`, run, and log inspection remain available while another
invocation owns admission. The machine-wide lease that provisioned macOS
builder hosts install, and the identity crossing it serializes, are deleted by
Phase 7 of the hosted CI plan.

Each lock records its holder inside the locked file rather than beside it, which
is what lets a lock live in a directory nobody may write. The record names the
process, account, run, task, and start time, and a clean release clears it, so a
record found without a holder is evidence of a dead process. It explains an
observed wait; the kernel lock alone decides whether work proceeds. A contended
acquisition records the holder as part of the waited-on resource, so the
progress line a blocked invocation renders names what it is waiting behind
instead of presenting as a stalled command.

`ColliderRuntime` owns action execution, process groups, output streaming,
credential scrubbing, cancellation, teardown, observations, and run records.
The first interruption requests orderly cancellation through that ownership
path; subsequent interruption may escalate child termination without creating a
second cleanup mechanism.

Collider runs a child process one way. `ColliderRuntime` runs a task's command:
logged, cancellable, streamed, and able to hold the terminal.
`ColliderProcess` captures a child whose output is decoded rather than
reported. They are the only modules that construct a child process, and
`ChildProcessEnvironment.validated` alone decides what a child may inherit.
Every execution drains its output streams concurrently and blocks no
cooperative thread while it waits. No execution waits without a bound, and the
bound is silence rather than elapsed time: an execution that has produced no
output for an hour is terminated with its process group and fails its task
with the reason.

The storage classes and sandbox bind rules are defined by
[Collider Build Storage Architecture](collider-build-storage-architecture.md).

## Sandbox Boundary

The Linux role's executor is bubblewrap over the host. Every command a Linux
action runs sees the host's `/usr`, `/etc`, and `/opt` read-only over a fresh
root, a private `/tmp`, `/dev`, and `/proc`, and exactly the paths its effects
declare, as the [build storage architecture](collider-build-storage-architecture.md#sandbox-boundary)
defines. It unshares every namespace, the network included, and runs as the
invoking user with no added capability and no credentials. A runtime with no
sandbox refuses Linux actions. Collider runs no container on Linux; package
qualification installs native packages into distribution images as workflow
`container:` jobs, outside Collider.

Sandboxed work compiles, tests, assembles, and packages only bound inputs.
External networks belong to host-side acquisition actions alone: every
dependency lookup, resolution, download, and source acquisition runs on the
host and produces a pinned local input before any sandboxed action runs. Host
SwiftPM resolution materializes the exact `Package.resolved` closure into the
bound scratch and cache, and host Bun installs the exact `bun.lock` closure.
Work that attempts network access moves that acquisition into a host action;
enabling networking, adding retries, or changing package-manager behavior is
never the fix.

`ColliderAppleContainer`, the Apple-container OCI backend that runs the macOS
role's Linux and Android work today, holds the same offline rule with a
host-only network and DNS disabled. Phase 6 of the hosted CI plan deletes it.

## Hosts, Accounts, and Protected-Main CI

Every CI job runs on a GitHub-hosted runner, under the
[hosted CI plan](hosted-ci-plan.md). No machine the project owns runs an
Actions runner, holds a builder account, or keeps state a CI job depends on.
Owned machines develop and qualify hardware by hand; neither the Mac nor the
Linux machine is a trusted builder, runner, gateway, or build worker for the
other. There is no source-snapshot service, Collider worker daemon or
endpoint, or remote execution service. Machines share only attested products
fetched by task identity, never build state.

Every account develops from an ordinary clone against its own store.
`./collider-setup.sh` validates the host's toolchain, builds the optimized
Collider, and installs the `collider` shim; on Linux it also requires Ubuntu
x86_64 and installs the declared Ubuntu packages, bubblewrap among them. Setup
never provisions workspace artifacts. The shim delegates to
`tools/collider-launcher.sh` in the clone, which derives the host environment
and refreshes its executable whenever the Git and toolchain source fingerprint
changes. The executable rejects direct invocation and refuses to run outside a
clone. Every operation materializes its own prerequisite graph. Collider runs
in-process in the invoking account; the `nucleus-builder` account, its machine
store, and the root launcher that re-runs graph commands as it remain only
until Phase 7 of the hosted CI plan deletes them. Locally dirty or non-`main`
artifacts never qualify for delivery, and routine builds never wipe valid
incremental state or force a clean rebuild.

Remote CI runs only exact revisions on protected `main`, in role jobs on
larger hosted runners whose groups admit only `.github/workflows/ci.yml` on
`refs/heads/main`; pull requests run on standard runners under the
[contributor CI plan](contributor-ci-plan.md) and never write the product
store. Protected-main CI is the verification sweep: it runs the full build and
test graph on the newest pushed revision containing a non-documentation
change. Its concurrency group cancels the run for a superseded revision, and a
superseded revision's result is discarded; a manual dispatch naming a revision
re-verifies it without cancelling the tip's run. A push changing only
documentation runs the documentation check alone, so it neither cancels nor
queues behind a build. Hygiene runs beside the sweep through
`tools/check-hygiene.sh`, and publication waits on it. Local runs exist to
shorten the feedback loop on uncommitted work, not to reproduce the sweep.

## CLI and Observation Contract

Collider has one executable, one command grammar, one typed event model, and one
output policy. Machine output goes to stdout. Human progress and diagnostics go
to stderr. Complete child output remains in durable per-run logs. Interactive
children retain direct terminal ownership.

Every executing invocation renders progress from `RunObservation` values that
`RunRegistry` publishes only after the corresponding plan or event is durable.
`RunEventReducer` combines that stream with the frozen plan into one bounded
`RunProgressSnapshot`: lifecycle phase, task-duration-weighted completion,
elapsed time, an optional nested host phase with item counters, and start-ordered
active task rows carrying lane, operation, wait, and download detail. Planning,
input hashing, phase commands, storage measurement, taskless subprocesses, and
taskless waits use that same model. Host phases contribute no task workload.
Historical and in-flight snapshot queries replay the manifest and complete
JSONL records without acquiring the run lease or changing either file.

`CommandConsole` owns one bounded stderr region, serializes stdout and stderr
writes around it, and restores the cursor across completion, failure,
interruption, resize, suspension, and interactive-child terminal ownership.
Attributed child chunks land in the run and stage logs before presentation.
Terminal output shows the current task rows; redirected output emits bounded
semantic changes and liveness messages; explicit machine progress emits JSONL
snapshots and one terminal summary. Inspection commands disable progress, and
JSON reports remain pure stdout values.

GitHub Actions is a separate consumer selected only by
`GITHUB_ACTIONS=true`. It emits each executed task's already-durable stage log
as one atomic collapsible group, neutralizes workflow-command injection, emits
one error annotation with the task, reason, and stage-log path for each failed
task, and appends one markdown run summary to `GITHUB_STEP_SUMMARY` when that
path exists. Unrecognized non-terminal environments retain the plain
append-only bytes. Artifact upload remains workflow policy; Collider only
exports the run directory and logs.

Planning, task inventory, runs, logs, cache state, and active status are
read-only views of the task graph and run records. They do not implement a
second scheduler, cache, resumability system, daemon, or observer protocol.
Internal records shared by one Collider installation do not carry a protocol
version.

Run terminalization applies bounded retention after logs and records close.
Active runs are never pruned, and retention preserves the newest failed run for
diagnosis. Artifact reuse is represented by a clean task, not a restored-task
outcome. Every running record holds a kernel-backed lease for the lifetime of
its Collider process. The next invocation terminalizes an abandoned running
record as interrupted only when that lease is no longer held; timestamps and
process identifiers do not determine liveness.

Product installation remains a transitional CLI responsibility until the
[Linux package distribution and update plan](linux-package-distribution-and-update-plan.md)
replaces it with development staging, native packages, repositories, and
installed Nucleus capability management.

## Engineering Rules

First-party Swift code uses the standard library for synchronization. It uses
a maintained Apple Swift package when that package directly owns a collection,
complete-span parsing, or asynchronous-composition invariant Nucleus would
otherwise reproduce across parallel state or manual bounds and cancellation
handling:

- externally structured binary input available as one complete span uses
  `swift-binary-parsing` unless an external schema already owns its encoding;
- a protobuf payload uses generated `SwiftProtobuf` types from its
  authoritative `.proto` schema;
- keyed state whose correctness depends on a parallel ordering array uses an
  ordered collection;
- a FIFO whose admission path removes from the front uses a deque unless its
  size is inherently tiny;
- a merged asynchronous sequence has an explicit terminal event and
  cancellation path.

Purpose-built state machines remain purpose-built. Incremental parsers that
must distinguish incomplete from malformed input, bounded tiny arrays,
same-build hot-path payload readers, structured task races, and clear loops do
not acquire package abstractions that weaken their contracts or merely shorten
their spelling.

One URL and one revision own each SwiftPM package identity across direct and
transitive edges. Packages that depend on SwiftSyntax declare its upstream URL
at the exact revision the `third-party/swift-syntax` gitlink pins; mixing a
local path with an upstream URL for one identity is forbidden. Sandboxed work
never resolves: host SwiftPM resolution materializes every declared dependency
before compilation.

## Deliberate Omissions

Collider does not provide remote execution, a worker daemon, a shared artifact
cache beyond the attested product store, an externally versioned persistence format,
or a generic package/build abstraction. Each requires a concrete product need
and its own technical boundary.
