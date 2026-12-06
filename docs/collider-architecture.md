# Collider Architecture

## Invariant

Collider orchestrates repository-scale work that no individual build system
owns: cross-system dependency ordering, typed artifact handoff, Apple-container
execution, storage coordination, scheduling, run attribution, and boundary
validation. SwiftPM, llbuild, CMake, Ninja, Soong, ccache, and package managers
retain their own source-level dependency graphs, incremental state, and output
layouts.

The engine is product-neutral. The `collider` executable is the Nucleus
application that owns command grammar, workspace discovery, component
composition, Nucleus path policy, and selection of the Apple-container backend.

## Engine and Application Boundary

Reusable graph, identity, planning, persistence, download, execution, and
storage types live under `collider/engine`. Engine modules contain no Nucleus
workspace paths, environment variables, component names, or command routes.

Nucleus recipes and application composition live under `collider/Sources`.
`ComponentRegistry` assembles only the catalog required by the selected command.
One invocation explicitly owns its workspace context, OCI runtime, cancellation
domain, run registry, logging configuration, and component catalog. The engine
does not import ArgumentParser, Nucleus recipes, or workspace policy.

Build definitions remain ordinary Swift in recipe modules. Collider has no
build-definition language, rule ecosystem, compiler wrapper, or per-file action
graph. Semantic recipe actions retain their domain intent instead of lowering
into a generic shell-command vocabulary.

## Artifact Identity and Incrementality

A Collider task represents a coarse-grained artifact or validation boundary.
Host SwiftPM work always reaches SwiftPM, allowing SwiftPM and llbuild to decide
whether compilation is necessary. OCI work retains an outer input gate because
avoiding container startup and mount preparation is a meaningful boundary-level
optimization.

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
downstream task or crossing a container-to-host publication boundary.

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

The Linux builder pairs the official arm64 Swift 6.4 toolchain with a
Collider-built Nucleus SwiftPM/SwiftBuild host-tool artifact. The pinned SwiftPM
and SwiftBuild checkouts are root submodules. Collider resolves their exact
package closure on the networked host, compiles `swift-package-manager`
natively for arm64 in an offline container and persistent workspace, and
publishes a bounded directory containing that unified executable, its
`swift-package`, `swift-build`, and `swift-nucleus-driver` links, matching
resources, and source/compiler provenance. Production SwiftPM actions mount
that directory read-only at `/swiftpm-overlay`. Their typed artifact references
retain its producer edge, and its revision participates in every Linux SwiftPM
action identity.

Production Linux build and test actions cross a typed request/event boundary
through `swift-nucleus-driver`. The driver maps requests directly into the
pinned SwiftPM command and build-system APIs, uses SwiftBuild through SwiftPM,
and emits structured progress, command, completion, and product-publication
events. Collider neither rebuilds human-oriented SwiftPM argument lists for
these actions nor parses console output for control data. The complete boundary
is defined by the [SwiftPM overlay driver architecture](swiftpm-overlay-driver-architecture.md).

The single stable builder image retains the official adjacent SwiftPM
executables and resources for bootstrap work. Production actions invoke the
mounted unified executable directly, select its command mode explicitly, and
use the official arm64 compiler through `SWIFTPM_CUSTOM_BIN_DIR`; they never
resolve the adjacent SwiftPM. The image never contains or depends on the
overlay artifact, so changing SwiftPM,
SwiftBuild, their resources, or the overlay assembly does not import or unpack
the heavyweight image again. No GitHub workflow or external release artifact is
part of this graph. The overlay replaces no compiler, driver, LLVM, Clang,
standard library, or target SDK component. Its fork changes are limited to the
typed Nucleus driver, selecting Swift Testing tests from SwiftPM's parsed options
rather than from the process command line so a caller that is not the command
line can select and skip tests, and preserving the arm64 Linux host SDK for host
build tools and transitive helpers while SwiftBuild plans an x86_64 target.

The generated target-SDK store publishes one active generation through the
stable `swift-target-sdks/current` link. SwiftPM discovery links target paths
below that stable root rather than a generation-specific directory. A dedicated
publication barrier produces the active SDK and Swift references only after both
discovery links have been validated or repaired, so no consumer can bypass
discovery repair by following an otherwise reusable generation marker.

Operational specialization does not create entrypoint-only child images.
Chromium build and artifact tools and the Swift target-runtime builder select hashed, read-only mounted entrypoints
over their reusable dependency image. `OCIExecution` identity covers the mount
and explicit entrypoint override. The task input covers the script bytes. This
keeps an entrypoint edit out of the image store and prevents Apple Container
from re-streaming and unpacking the dependency image for a few bytes of layer
delta. The shared native dispatcher is part of the native dependency-image
contract; there is no entrypoint-only or bootstrap-to-production derivative.

Planning validates clean OCI image outputs against the runtime image catalog.
If the recorded active repository/digest is absent or differs from `:latest`,
the image producer becomes dirty and rebuilds through its declared preparation.
Deleting reconstructible local images therefore cannot leave a false cache hit
that falls through to an external registry lookup.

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
toolchain and SDK inputs, builder image, configuration, semantic arguments,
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
for each architecture as the product-store live roots. After both package lanes
and their lifecycle qualifications complete, one always-assessed host action
prunes superseded package generations and removes only known product/archive
objects absent from the retained manifests. It runs even when package cohorts
are clean because a separate cache-prune operation can change reachability.
Unknown store paths survive. Generation stores declare their own naming pattern,
so cache pruning does not confuse legacy 24-hex names with digest-prefixed
names.

`collider package linux-runtime` consumes the exact runtime publications for
arm64 and x86_64. Its offline Linux arm64 builder emits native Debian, RPM, and
Arch cohorts containing separate runtime, session, development-host, and
complete-installation packages; Collider and Nucleus expose no parallel
installer.
Every emitted package and complete family cohort carries a
`ProductArtifactEnvelope` bound to source provenance and the exact consumed
publications. Repository enrollment is produced later with the explicit signing
identity; the unsigned package cohort cannot invent a keyring.

Distribution adapters preserve the staged payload byte-for-byte. In particular,
RPM disables `__os_install_post`; host-architecture strip helpers never inspect
or rewrite a cross-architecture package payload.

The `cef` component builds and publishes the CEF distribution for each Linux
architecture under `artifacts/cef/`. No package or Swift target consumes it;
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
lanes: host-exclusive work, bounded OCI work, and bounded lightweight host work.
It does not perform fractional CPU, memory, or I/O bin packing. Concrete OCI
resource limits and guest job counts remain action inputs, while independent
architecture lanes may overlap when their claims do not conflict.

Every command that can execute work or mutate repository-owned state first
acquires one kernel lease and holds it through runtime shutdown and run
finalization. The lease spans checkouts, local terminals, SSH sessions, and
runner invocations. Dry-runs and inspection commands never acquire it, so
`collider status`, run, and log inspection remain available while another
invocation owns admission.

A provisioned host locks one machine-wide lease that privileged provisioning
installs: a root-owned file inside a directory writable only by root. Every
account may open, lock, and describe that file, and no account may replace,
unlink, or shadow it, so separate accounts serialize on one inode without either
one reading the other's storage. Presence of the installed file selects it, and
drifted ownership or mode fails the acquisition instead of falling back, because
a fallback would silently split one host's serialization into two independent
halves. A host with no installed lease runs Collider from a single account and
locks that account's state root.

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

The storage classes and container mount rules are defined by
[Collider Build Storage Architecture](collider-build-storage-architecture.md).

## Container Boundary

`ColliderRuntime` defines the semantic OCI backend required by actions:
preparing images, executing declared workloads, inspecting owned resources,
cleaning them, and reporting service and storage state. `ColliderAppleContainer`
is the sole engine module that imports Apple's `container` and
`containerization` packages. The Nucleus application injects that implementation;
engine tests inject a deterministic backend.

Apple-container is the only supported backend. Another implementation lands
only with a supported host that requires it; the interface does not justify an
unused Podman or Docker pipeline. Login-session service bootstrap remains host
provisioning rather than normal OCI workload management.

Containers compile, test, assemble, and package only mounted inputs. External
networks belong to host-side acquisition actions alone: every dependency lookup,
resolution, download, and source acquisition runs on the host and produces a
pinned local input before any container runs. Host SwiftPM resolution
materializes the exact `Package.resolved` closure into the mounted scratch and
cache, and host Bun installs the exact `bun.lock` closure for Linux multiarch.
Apple-container executions use the host-only network with DNS disabled, and the
planned rootless Linux backend enforces the same isolation. An action that
declares the cache capability of the
[Linux x86_64 development host plan](linux-x86-64-development-host-plan.md)
receives only a mounted Unix-domain socket to the host cache proxy, never a
route, endpoint, or credential. Container work that attempts network access
moves that acquisition into a host action; enabling networking, adding retries,
or changing package-manager behavior is never the fix.

## Hosts, Accounts, and Protected-Main CI

The authoritative development checkout lives on the macOS host. Remote clients
reach it through private SSH and editor integration and invoke the installed
`collider` command there; no client owns a second checkout that must be
uploaded before the Mac can build it. There is no source-snapshot service,
Collider worker daemon or endpoint, or remote execution service: the M2 builds
only its own checkout, and no Linux machine acts as its runner, gateway, or
build worker. The [Linux x86_64 development host](linux-x86-64-development-host-plan.md)
is a separate contributor workflow: an independent x86_64 clone that builds,
tests, and runs the x86_64 graph locally, consumes signed published build
inputs, and shares immutable action results with the M2 through a cache-only
service. It never builds arm64 products and is never a trusted runner,
qualification authority, or publisher.

`./collider-setup.sh` validates Xcode, builds the optimized Collider, and
installs the `collider` shim on a fresh macOS clone; Linux setup fails until the
rootless backend exists. Setup never provisions workspace artifacts. The shim
delegates to `tools/collider-launcher.sh` in the clone, which derives the host
environment and refreshes the release executable whenever the Git and
toolchain source fingerprint changes. The executable rejects direct invocation
and refuses to run outside a clone. Every operation materializes its own
prerequisite graph.

On a host with a machine build store, a command that executes a task graph
re-runs itself as the dedicated non-admin `nucleus-builder` account through the
root launcher and says so on standard error; inspection and dry runs stay in the
invoking account. Collider alone decides what crosses: `nucleus-builder-run`'s
grammar carries no operation added to reach the builder by hand. Automated
`main` builds and every locally initiated clean, branch, dirty, debug, and
release build reuse the builder's one persistent Collider store,
Apple-container application root, images, SDKs, compiler caches, and
workspaces. The builder receives read-only access to the authoritative
checkout; the interactive account runs no Actions service and shares no home,
credentials, checkout write access, signing, or publication state with it.
Locally dirty or non-`main` artifacts never qualify for delivery. Routine builds
never wipe valid incremental state or force a clean rebuild. The shared physical
host remains a declared residual boundary against kernel, firmware, hypervisor,
and privileged-service escapes.

Remote CI runs only exact revisions on protected `main`. Branch pushes, pull
requests, forks, and pull-request-associated dispatches schedule no Nucleus
compute, and an unsupported context that reaches a shared entrypoint fails
before checkout or repository-controlled execution. Protected-main CI is the
verification sweep: it runs the full build and test graph on the newest pushed
revision containing a non-documentation change. The host has one execution
admission, so a newer admitted push cancels the run in flight for an older one,
and a superseded revision's result is discarded; a manual dispatch naming a
revision re-verifies it without cancelling the tip's run. A push changing only
documentation bypasses the M2 workflow and runs the GitHub-hosted documentation
check, so it neither cancels nor queues behind a build. Hygiene runs beside
the sweep: Swift formatting and the generated Collider skill first in the M2
job, with Xcode's own `swift-format` and the Collider under test, and the React
Native and shell checks on a GitHub-hosted
runner; both use `tools/check-hygiene.sh`, and publication waits on them. Local runs take the
same admission, so they exist to shorten the feedback loop on uncommitted work,
not to reproduce the sweep.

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
exports the run directory and logs. Apple's in-process image builder writes its
BuildKit, package-install, export, and unpack stream directly to stderr, so
Collider places an explicit presentation boundary around each preparation and
GitHub renders that stream as one task-named collapsible group.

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

## Deliberate Omissions

Collider does not provide remote execution, a worker daemon, a shared artifact
cache, filesystem-effect sandboxing, an externally versioned persistence format,
or a generic package/build abstraction. Each requires a concrete product need
and its own technical boundary.
