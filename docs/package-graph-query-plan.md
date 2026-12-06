# Package Graph Query Plan

Status: active

## Invariant

The pinned SwiftPM overlay answers every package-graph question Collider asks,
on the host as in containers. Collider obtains the graph its component catalog
consumes from one structured driver query per catalog, never reconstructs
package structure or settings from `describe` or `dump-package` output, and
never keeps a private cache with its own invalidation rules. The query is an
engine action: its identity, reuse, progress, timing, and failure are recorded
like every other action's, and reuse is decided by the digests of exactly the
files SwiftPM read to answer it.

This completes the boundary the
[SwiftPM overlay driver architecture](swiftpm-overlay-driver-architecture.md)
already states: the overlay owns package-graph semantics and Collider never
reproduces them.

## Current State

`ComponentRegistry` builds the catalog from two package graphs, the root
Nucleus package and the assembler package under `collider/`.
`SwiftPackageGraphResolver` produces each one by running host Xcode SwiftPM:
`show-dependencies` for package locations, then `describe` and `dump-package`
for every package in the closure, one process after another. It projects
header search paths and target and product settings out of `dump-package`
JSON itself, in `ManifestConfiguration`. Each graph is cached whole, keyed by
the digests of its manifests and `Package.resolved`, in a resolver-private file
store per account. The assembler depends on the root by path, so every package
the root reaches is described twice.

Any manifest or resolution change discards both graphs. The first run after
the Phase 13 dependency update spent 127 seconds re-describing about 35
packages before planning began. That pause produces no task events, so it
appears in no progress view or run timing.

## Target Shape

1. The SwiftPM fork's structured driver has a `graph` operation. One driver
   process loads every requested root workspace with resolved versions forced,
   shares one manifest cache across them, and returns one document. The
   document has a package table holding each package once, keyed by its
   absolute path, so a path dependency two roots share is one entry. Beside
   the table are each root's
   closure, every target's kind, directory, dependencies, and resolved header
   search directories, and every target's declared settings in SwiftPM's
   canonical encoding, with platform and configuration conditions carried
   unevaluated. It also lists every manifest and resolution file the load
   read.
2. The launcher builds the fork's `swift-package-manager` for the macOS host,
   from the same revision the Linux overlay carries, as it builds Collider.
3. The engine runs catalog-stage actions: memoized actions that catalog
   construction awaits, with discovered inputs. The graph query is one.
4. The catalog consumes the query's `SwiftPackageSourceGraph` values directly.
   `SwiftPackageGraphResolver`, `ManifestConfiguration`, the resolver-private
   cache, and `graphSwiftPath` do not exist.

Parallelizing the current resolver and caching its per-package descriptions
are not steps toward this shape and are not done.

## Phase 1 — Catalog-Stage Actions with Discovered Inputs

Status: complete

`ColliderRuntime.materializeCatalogStage` executes one action through the
ordinary action path, records it in the task state store under an identity
derived from the action's kind and encoded identity, and reports it as task
events inside a host phase named for the task. A checkout lock in the store
serializes it. `ActionObservationRecorder.record(discoveredInputs:)` reports
read files; `TaskStateRecord.discoveredInputs` keeps their digests, and both
the planner and the runtime's deferred assessment refuse reuse when one
differs. Gate evidence: `CatalogStageTests` covers reuse, change, removal,
recorded events, concurrent requests executing once, and a graph task
re-running on a changed discovered input; the engine suite passes 306 tests.

The engine gains an entry point that executes one action while the catalog is
being constructed and returns that action's outputs to the caller. It uses the
same action protocol, executor, identity encoding, and persisted task state as
graph tasks. It emits the same started, skipped, finished, and failed events,
attributed to the catalog stage, so progress views and run timings show it.
Catalog-stage actions run in the invoking account against that account's store.
For inspection and dry runs that is the developer-owned store; for execution it
is the build store. They do not take the execution admission; a per-store lock
serializes concurrent materialization of one identity.

An action may report discovered inputs: files it read whose set is known only
after it runs. The engine records the path and digest of each one with the
action's result. Reuse requires the declared identity to match and every
recorded discovered input to still exist with its recorded digest. A missing
or changed file re-executes the action. Discovered inputs are general engine
behavior, not graph-specific, and a graph task may declare them as well.

Gate: engine tests cover reuse on unchanged discovered inputs, re-execution
when one changes or disappears, event emission for catalog-stage reuse and
execution, and two concurrent requests for one identity executing it once.

## Phase 2 — The Driver `graph` Operation

Status: complete

The fork's `NucleusSwiftPMDriverRequest` has a `graph` operation with
`GraphOptions` naming the roots and the output path. Each root gets its own
command state; only the first installs process signal handlers.
`NucleusSwiftPMGraphAccumulator` writes the document with targets, products,
and package-wide declarations in `dump-package`'s encoding split per
declaration, header search directories resolved against each target's
directory, and the evaluated manifests and existing resolution files as
`loadedFiles`. Dependency packages are loaded pruned to the products the
graph requires, which is the closure a build consumes. Gate evidence: the
fork's `NucleusSwiftPMGraphTests` cover a shared path dependency appearing
once across two roots, conditioned settings kept unevaluated, loaded files for
root, path, and remote packages, locality, and byte-identical output across
runs and root order. Against this checkout, both roots load in one process in
30 seconds with fresh dependency checkouts and 25 seconds warm, and two runs
produce identical bytes.

The `nucleus-os` SwiftPM fork adds `graph` to `NucleusSwiftPMDriverRequest`.
The request names one or more package roots, each with its scratch path, and
one shared cache path. Forced resolved versions are not optional for this
operation. The response is the document described under Target Shape. Its
encoding is deterministic: sorted keys, sorted collections, and paths absolute
in the host's placement. Target settings use the same canonical encoding the
build operations already apply, so the identity Collider derives from them
changes exactly when the build's inputs do. The loaded-file list includes every
`Package.swift`, every version-specific manifest, and every `Package.resolved`
the workspace load opened.

Remote dependency checkouts are materialized by the same load, through the
resolution path the `resolve` operation already uses. Network access stays a
host-side acquisition.

Gate: fork tests cover a two-root request with a shared path dependency,
asserting one package-table entry for the shared package. They cover
conditioned settings preserved unevaluated, the loaded-file list for local
and remote packages, and byte-identical output across two runs.

## Phase 3 — Launcher-Built Host SwiftPM

Status: complete

The launcher builds the driver per account and clone, describes it in
`launcher/swiftpm-driver-<clone>.json` and names that file in
`NUCLEUS_HOST_SWIFTPM_DRIVER_DESCRIPTOR`, which task environments strip. A
cold build took 6 min; an unchanged fingerprint costs about 1 s; a fork change
rebuilt once (72 s incremental). `collider doctor runtime` reports
`host-swiftpm-driver` ok with the overlay's revision on the interactive
account. The builder account builds its copy on its first launcher run after
this lands.

`tools/collider-launcher.sh` builds the fork's unified `swift-package-manager`
executable for macOS arm64 with the host toolchain, from
`swift-sdk/source/swift-package-manager` and `swift-sdk/source/swift-build`.
These are the revisions the Linux overlay carries. The launcher places the
executable beside the Collider release executable in the account's launcher
build root and passes its path to Collider. The launcher's source fingerprint
covers both source trees, so the executable is rebuilt exactly when the fork
moves, and Collider records that fingerprint in the graph query's identity.
Each account builds its own copy. An account never executes a binary another
account produced.

`collider doctor` reports the host driver's revision beside the overlay's and
fails when they differ.

Gate: a fork revision change rebuilds the host driver once per account, an
unchanged fingerprint rebuilds nothing, and `collider doctor` shows matching
host and overlay revisions on both accounts.

## Phase 4 — Catalog Construction Through the Graph Query

Status: active

Achieved: the equivalence check ran both implementations over the three roots.
Every root product's inputs and source paths, the test inputs, manifest paths,
and header search roots agreed, no configuration encoding differed, and the
checkout mounts derived for the Nucleus and assembler builds were identical (49
and 53). Target roots differed only where the retired resolver listed targets of
dependency packages that no load requires. The check exposed two driver faults,
both fixed with tests: a root reached by another root as a path dependency was
overwritten by its pruned description, and a shared local package's dependency
edges merged across roots. The resolver, `ManifestConfiguration`,
`graphSwiftPath`, their tests, and the interactive account's resolver graph
files are deleted; `collider` passes 320 host tests and `collider/engine` 306.
Remaining: the builder account's resolver graph files, and protected-main
verification.

`ComponentRegistry` issues one catalog-stage graph action naming both the
Nucleus root and the assembler root. `CommandSupport` issues the same action
for the package root of a direct Swift package command. The action's declared
identity is the host driver fingerprint, the request, and the digests of the
roots' `Package.resolved` files. Its discovered inputs are the loaded-file list
from the response. Collider maps the response directly onto
`SwiftPackageSourceGraph`. Target and product `manifestConfiguration` values
are the driver's canonical settings encoding. Header search paths are the
driver's resolved directories.

Before the resolver is deleted, one equivalence check runs both
implementations against the current checkout. Every `SwiftPackageSourceGraph`
the catalog consumes must agree on targets, products, paths, dependencies, and
header search paths. Where settings encodings differ, the driver's encoding is
the authority. The resolver, `ManifestConfiguration`, the resolver-private
`swift-package-graphs` stores, `graphSwiftPath`, and their tests are then
deleted in the same change, and the stores are removed from both accounts.

Gate: the equivalence check passes. A cold catalog over both roots runs one
driver process and appears as one catalog-stage action in the run record. An
unchanged checkout reuses it on a digest check. A single dependency pin change
re-executes it once. Protected-main verification passes.

## Phase 5 — Qualification and Consolidation

Status: active

Catalog construction (`collider tasks`) on the interactive account: warm,
reusing the graph on a digest check, 7.9–8.3 s; one dependency manifest
changed, 10.0 s; query state removed with the manifest cache warm, 10.1 s;
query state and manifest cache removed, 31.6 s. The retired resolver's cold
rebuild before planning was 127 s on the builder. Both architecture documents
now state the contracts. Remaining: the same measurements on the builder.

Record measured cold, single-pin-change, and warm catalog-stage durations on
the builder in this plan's completion record. Move the catalog-stage action and
discovered-input contracts into
[Collider architecture](collider-architecture.md). Move the host driver and
`graph` operation into the
[SwiftPM overlay driver architecture](swiftpm-overlay-driver-architecture.md).
Then remove this plan from the active execution order.

Gate: the measurements are recorded and both architecture documents state the
contracts without referring to this plan.
