# SwiftPM Overlay Driver Architecture

## Invariant

Collider owns repository-scale orchestration, placement, artifact identity,
isolation, and publication. The pinned SwiftPM overlay owns package resolution,
package-graph semantics, plugins, test discovery, PIF construction, SwiftBuild
execution, and llbuild-backed incrementality. Collider never reproduces those
package-manager semantics and never invokes llbuild directly.

## Process Boundary

Production Linux build and test actions run the Nucleus driver from the exact
SwiftPM/SwiftBuild overlay mounted read-only at `/swiftpm-overlay`. The driver is
a command mode of the unified `swift-package-manager` executable, selected as
`swift-nucleus-driver`; it is not linked into Collider and does not move
toolchain code into the macOS orchestrator process.

An OCI action whose execution configuration names no overlay executable invokes
the official toolchain's SwiftPM directly. The overlay's own build and the
target-SDK runtime builds are exactly those actions: the driver does not exist
until the overlay that carries it has been built. This is bootstrap ordering,
not a retained alternative, and no action the overlay can serve may take that
path.

This process boundary is deliberate. The implementation APIs belong to the
pinned SwiftPM and SwiftBuild revisions and execute in the offline Linux build
environment beside the compiler and target SDK they control. Collider remains a
small, stable host executable whose identity does not absorb SwiftPM,
SwiftBuild, llbuild, or their dependency closure.

## Host Graph Query

The host asks the same driver for the package graph. The workspace launcher
builds the fork's unified `swift-package-manager` executable for the host from
`swift-sdk/source/swift-package-manager`, the revision the overlay manifest
names, with the host toolchain, and rebuilds it exactly when its source
fingerprint changes. Each account builds and runs its own copy. The launcher
describes the build -- executable, source fingerprint, fork revision, and the
toolchain that compiles manifests -- in a per-account, per-clone descriptor and
names it to Collider; the driver is a tool of the Collider process rather than
a property of the workspace a context describes. `collider doctor` fails when
the host driver's revision differs from the overlay's.

The `graph` operation loads each requested root as its own workspace with
resolved versions forced, in one process, and writes one document. Every
package appears once, keyed by absolute path, with its declarations in
SwiftPM's own manifest encoding split per target and product; conditions on
settings are carried unevaluated, and where a package was found stays out of
the encoding. A package loaded as a root is described in full. A package two
roots reach only as a dependency is the union of what each load required.
Dependency edges belong to each root, because a local package two roots share
resolves its dependencies into each root's own checkouts. The document lists
every manifest the loads evaluated and every resolution file they consulted;
those are the query's discovered inputs. The document's bytes depend only on
the graph, not on root order or run.

## Request and Event Contract

Collider lowers each OCI build, prebuild target, test invocation, products path
query, and host graph query into a typed request. The request carries the
operation, exact selection, test filters and scheduling, package and scratch
placement, build system, target, SDK and toolsets, compiler and linker flags,
traits, sanitizer, parallelism, and resolved-file policy. It is serialized as
JSON only while crossing the process boundary; neither side reconstructs or
parses a human SwiftPM command line.

The driver maps that request directly into SwiftPM's option and command models.
Builds use `SwiftCommandState.createBuildSystem` and `BuildSystem.build`, tests
use the SwiftPM test command implementation, and product discovery uses the
selected build system's `buildProductsPath` API. Selecting `swiftbuild` therefore
uses SwiftBuild through SwiftPM's own integration and PIF generation rather than
through a second Collider implementation.

The driver writes newline-delimited structured events for start, progress,
command start, command finish, and completion. Completion is authoritative:
Collider requires a successful completion event and takes the published product
path from that event. Ordinary compiler and test output remains ordinary process
output and cannot corrupt the control stream.

The request and event shapes are one internal same-build contract. Collider and
the driver ship from the same monorepo revision and the overlay revision is part
of every consuming task identity, so the contract has no compatibility version
or legacy reader.

## Offline Acquisition and Publication

Networked dependency acquisition remains a host-side SwiftPM operation. It
materializes the exact `Package.resolved` closure before OCI execution because
containers never access external networks. This acquisition seam does not
compile products and does not duplicate package resolution logic in Collider.

The driver returns the build system's actual product directory. The native
builder entrypoint copies that directory into the bounded host export while
preserving the driver's control events, and the completion event names the
host-visible export. Collider then publishes its stable products link without
reconstructing SwiftPM or SwiftBuild scratch layouts.

## Extension Rule

New package operations extend the typed request, direct SwiftPM implementation,
and structured event model together. They do not add raw trailing argument
arrays, scrape console text, link SwiftPM into Collider, bypass SwiftPM to call
llbuild, or give an action the overlay can serve a parallel CLI-based OCI path.

Every request field reaches task identity, through the build context's identity
encoding or through the operation's identity arguments. A field in neither
cannot re-key its task, so a changed request would serve the previous result.
