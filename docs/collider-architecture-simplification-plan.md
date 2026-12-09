# Collider Architecture Simplification Plan

Status: superseded by the
[Collider Go rebuild plan](collider-go-rebuild-plan.md). Phases 1 through 3
are complete; Phases 4 through 9 are implemented, and their behavior is what
the Go Collider replaces. Phase 10 does not execute.

## Invariant

Collider builds two roles natively, on hosted runners and developer machines
alike, as the [CI architecture](ci-architecture.md) defines. Every mechanism it
carries serves that model: exact task identity, declared effects, offline
execution, attested products, and qualification. Nothing remains
that existed only for the self-hosted Mac, its builder account and machine
store, Apple containers, the builder image, cross-compiled Linux, or the
assembled Swift target SDK, including names, storage classes, manifest fields,
and forks.

Code that is kept is verified. A component whose plan is deferred either stays
in `collider verify all` or is deleted; nothing is kept and skipped.

Nucleus builds with the toolchain as released. A fork carries only patches
that upstream lacks and that this plan names, each with the upstream change
that retires it; the build tool carries none.

## Decisions

- **Linux packaging stays verified.** The package cohorts, family adapters,
  and lifecycle qualification remain in `verify all` while the
  [package distribution plan](linux-package-distribution-and-update-plan.md)
  is deferred; the product store bounds their cost to revisions that change
  their inputs. Code that serves only the unbuilt nightly release flow is
  deleted.
- **`collider run` launches what it built.** A developer's checkout has git
  for rollback. The development runtime is an ordinary build task's output;
  publication, rollback generations, and package-manifest generations are
  deleted. Installed rollback belongs to the packaging plan, and the
  development session that runs beside an installed one, with its stable
  launcher, is built by Phase 9 of that plan in the Linux artifact graph, not
  by today's shell publication.
- **Linux actions run natively.** The Linux role runs at real paths like the
  macOS role, and keeps only a network namespace, which protects the shared
  product store from undeclared fetches.
- **swift-build is upstream.** Its fork's patches let host tools and target
  products build against different SDKs in one graph, which native roles never
  do.
- **SwiftPM is the toolchain's.** The package graph comes from stock
  `swift package dump-package` over local manifests; remote dependencies are
  identified by `Package.resolved`. The fork, its driver, and the launcher's
  build of it are deleted. Building on past a failing module and passing build
  settings to swift-build are upstream proposals, not reasons to fork.
- **Forks with no remaining patch are deleted:** `third-party/container`
  serves no code. Tracy's one patch is proposed upstream.

## Phase 1: Delete the infrastructure leftovers

Delete:

- the `third-party/container` submodule, its entry in the launcher's source
  fingerprint, and the CI steps that check it out;
- `OCIRuntimeBackend`, `OCIStoreInspection`, and every path that is only
  reachable when they are non-nil, including container image and volume
  reporting in `cache status`;
- the `container` storage class;
- the Swift SDK identity in the product manifest;
- `collider cache reclaim`, which trimmed ext4 workspace images, and the
  orphaned-container reclamation every admitted command ran.

`cache status` and `cache prune` measure persistent workspaces as the
sandbox's directories in the store.

Gate: Collider host tests pass; no source reaches a container runtime;
protected main stays green.

Status: complete. Both Collider host packages pass; no Collider source
reaches a container runtime. Protected main's gate is the dispatched run for
this phase.

## Phase 2: Build against upstream toolchain sources

Drop the SwiftPM fork's cross-build patch (`Keep cross-build flags off host
tools`) and repin it to upstream swift-build at `swift-6.4.3-RELEASE`. SwiftPM's
`Package.resolved` pins SwiftBuild like every other dependency, so the
`swift-sdk/source/swift-build` checkout, its overlay inputs, and the two
regression tests of the dropped patches are deleted with the
`nucleus-os/swift-build` fork. Tracy's one patch, bounded `snprintf` for thread
IDs in `TracySystem.cpp` (`83ff8c75`), goes upstream to `wolfpld/tracy`, whose
`master` still uses `sprintf`; the `nucleus-os` fork ends when it lands.

Gate: protected main is green on both roles with upstream swift-build.

Status: complete. SwiftPM's fork branch `nucleus-6.4.3-upstream-build` pins
upstream SwiftBuild; both Collider host packages pass, and protected main's
run for this revision is the gate.

## Phase 3: Launch the development runtime from its build

`collider run` selects the runtime build task and launches the compositor from
that task's output. Delete `PublishRuntimeGenerationAction`, the shell's
generation and package-manifest storage, the development-runtime entrypoint,
the default Linux catalog augmentation that computes it, and the `generation`
storage class unless the packaging recipe declares one of its own.

Gate: `collider run --dry-run` plans the runtime build and nothing else; a
Linux catalog builds without a shell publication configuration; host tests
pass.

Status: complete. Only `collider run`'s catalog configures the development
runtime, one task assembles it into a build output, and packaging shares the
assembly while keeping its generations. Both Collider host packages pass.

## Phase 4: Run Linux actions natively

Every Linux action runs on the host at its real paths, as every macOS action
already does. The runner is fresh, and identities name declared inputs, so
filesystem isolation buys nothing a role does not already rely on. The one
isolation kept is the network: each Linux command runs in its own network
namespace, so a build cannot fetch what its identity does not name; downloads
stay host-side, digest-pinned tasks.

Delete the container-execution model the sandbox emulated: `SandboxExecution`
and its mounts, translated targets, pipelines, and policies; the rebuilt image
layout and `sandbox/entrypoint.sh`, whose per-command checks become each
action's own native commands; `IdentityPathMap`'s execution-path mapping;
`SwiftPMSandboxExecution`, so SwiftPM runs on Linux exactly as on macOS; and
the bubblewrap mount policy, leaving only the network namespace. The
`native-builder` component becomes `linux-host`, owning only the host
environment record, and the manifest's `builderImageIdentity` becomes the host
environment identity. A persistent workspace becomes a task-owned
directory in the store; its separate identity and volume model are deleted.
Narrow `SwiftBuildContext` to native host contexts plus Android.

Gate: identities of unchanged tasks change at most once, in this phase; no
source constructs a mount or translates a path; host tests pass; protected
main stays green.

Status: implemented; protected main's run is the gate. Linux actions run as
`LinuxCommand`s at real paths, wrapped by the runtime in a network namespace
(`bwrap --dev-bind / / --unshare-net`) unless they declare network access.
`SandboxExecution`, its mounts and policies, `sandbox/entrypoint.sh`, the
SwiftPM overlay and package-root views, path translation, sandbox run
observations, `ExecutionPlatform`'s execution environment, and
`SwiftBuildTarget.triple` are deleted. SwiftPM runs on Linux as on macOS,
after a networked task resolves its locked dependencies. A persistent
workspace is a directory under the store's `workspaces` root. The host
environment record belongs to the `linux-host` component at
`collider/linux-host`, and the Linux build lane is `linuxBuild`. Task
identities changed once, with the encoding test's pinned digest. Both
Collider host packages pass.

## Phase 5: Separate storage inventory, policy, and mutation

Replace `RepositoryCache` with three layers: an inventory of declared roots,
active links, workspace directories, and run records; a pure retention planner
that returns retained and reclaimable objects with reasons; and a collector
that validates each target against its declaration immediately before removal.
Allocation is measured on demand; the allocation ledger is deleted. Status and
prune render results without deciding them.

Two rules land with the split. A workspace keeps one build tree per stable
role, so changing flags changes identities, not directories. Collection
follows every successful graph command under the same admission; a failed
command collects nothing.

Gate: table-driven planner tests need no filesystem and cover every storage
class and policy; mutation tests reject traversal, symlink, undeclared-root,
and changed-after-planning targets; three successful runs with unchanged
inputs leave the store's size flat.

Status: implemented; protected main's run is the gate. `StorageInventory`,
`StorageRetentionPlanner`, and `StorageCollector` replace `RepositoryCache`;
`StorageCommands` renders status, prune, and clean. The allocation ledger is
deleted. Collection follows every successful graph command and never a failed
one. Workspace keys already named only a stable role. Planner table tests and
collector mutation tests pass with both Collider host packages; the flat-store
gate is read from protected main's consecutive runs.

## Phase 6: Decompose catalog construction

`ComponentRegistry` stays the one composition root, staged as typed builders:
source inputs, role and toolchain contexts, prepared recipes, cross-recipe
wiring, and the catalog with its routes. No registration callback, service
locator, or existential configuration map remains.

Gate: dry-run graphs and identities of every public selection are unchanged.

Status: implemented; protected main's run is the gate. `componentCatalog`
runs five private stages with typed results: `CatalogInputs`,
`RoleContexts`, `PreparedRecipes`, `CrossRecipeWiring`, and the assembled
catalog. Each recipe takes the Linux host graph and its own configuration as
parameters; `ColliderComponent`, `RecipeConfiguration`, the configuration map
and its lookups, and `RecipeContext.identityRoot` are deleted, and
`SandboxGraphConfiguration` is `LinuxHostGraph`. Recipe inputs are unchanged,
so identities are; both Collider host packages pass.

## Phase 7: Give recipes and package families one owner per action

Each recipe file reads as its graph definition, and each substantial action
lives in its own file with its helpers, in dependency order: core, Wayland,
React Native, CEF, Android, Linux runtime, release gates. Native package
assembly splits into canonical payload, Debian, RPM, Arch, and cohort
publication. The nightly reservation code is deleted with the release flow it
anticipated.

Gate: task identities are unchanged; package metadata and archive inventories
match for every family; host tests pass.

Status: implemented; protected main's run is the gate. Every Core, React
Native, and Wayland action lives in its own file beside its recipe; native
package assembly is split into the cohort action, payload materialization,
adapters, Debian, RPM, and Arch assembly, and shared archive validation. The
nightly reservation targets, their C storage shim, executable, and tests are
deleted, and the packaging plan records that reservation is built with its
repository ledger. Code moved without change, so identities and package bytes
are unchanged; both Collider host packages pass.

## Phase 8: Declare each command's execution policy

One `CommandExecutionPolicy` per command states presentation, admission, run
recording, and resumption. Marker protocols that only infer them are deleted.

Gate: a table enumerates every command's policy for ordinary, dry-run, and
resumed invocation, and inspection never records a run.

Status: implemented; protected main's run is the gate. Every command declares
`executionPolicy`; `ColliderInspectionCommand` and `ResumableRun` are deleted,
and the CLI reads admission, run recording, and the resumed run from the
policy. `CommandExecutionPolicyTests` enumerates every command's ordinary,
dry-run, and resumed policy and holds that inspection is neither admitted nor
recorded. Both Collider host packages pass.

## Phase 9: Use the toolchain's SwiftPM

Collider reads package graphs with stock `swift package dump-package`: each
root and every package it reaches by path, with no resolution, network, or
checkouts. A target that depends on a remote package reads the root's
`Package.resolved` instead of the checkout. The `nucleus-os/swift-package-manager`
fork, `swift-nucleus-driver`, `HostSwiftPMDriver`, the launcher's release build
of SwiftPM and its descriptor, `NUCLEUS_SWIFT_SOURCE_ID`, and the
`swift-sdk/source` closure are deleted.

Two upstream SwiftPM proposals carry what the driver offered: exposing
swift-build's `continueBuildingAfterErrors` (the [failure reporting
plan](collider-complete-failure-reporting-plan.md)'s Phase 3). [Hosted CI
Phase 10](hosted-ci-plan.md) turns compilation caching on through
swift-build's environment-read feature flags and needs one swift-build feature
flag upstream, allowing explicit modules with C++ interop.

Gate: for every root, the source graphs from `dump-package` match the driver's
graph in every target path, dependency, header search path, and manifest
declaration, and remote products are exactly the targets marked as reading
pins; both Collider host packages pass; protected main is green and no job
builds SwiftPM.

Status: implemented; protected main's run is the gate. The parity check passed
on this host for the Nucleus, assembler, and engine roots against the driver's
last document: declarations byte-identical, paths and dependencies equal, pins
marked exactly where the driver found remote products.

## Phase 10: Close the simplification

Delete single-caller abstractions, pass-through wrappers, and stale names the
phases left. Update the [Collider architecture](collider-architecture.md) and
regenerate the Collider skill.

Gate: complete Collider host tests pass, the skill matches the grammar, and
protected main is green.
