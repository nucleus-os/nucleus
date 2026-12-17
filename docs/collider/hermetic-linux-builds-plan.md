# Hermetic Linux builds

Status: active. Phase 1 is complete. Resume at Phase 2 after the SDK and
diagnostics work in the [developer workflow sequence](../README.md#developer-workflows).

## Invariant

The same Linux build inputs produce the same keys and bytes on a hosted
runner and a developer workstation. Collider supplies each build action
with exactly its declared tools, system files and dependencies. Native
execution, device qualification and external consumers still exercise
the environments where the products run.

Today the [Linux role](collider-architecture.md#roles) compares installed
packages with declared versions. The [host comparison](collider-build-qualification.md#hosts-that-differ-from-their-role)
found different packages on Ubuntu 26.10 even with matching Swift and NDK.
The [sandbox](../../collider/internal/process/command.go) isolates networking
while exposing the host filesystem. Preserve the existing key distinctions
until the replacement passes the prototype gate.

## Phase 1 — Qualify the shared account cache

Complete. The account cache holds under acquisition, concurrent readers,
zero-budget pruning and installer death together. The permanent
[process test](../../collider/cmd/collider/cache_test.go) covers them with
local inputs, and the [shared cache trial](collider-build-qualification.md#shared-account-cache-contention)
covers real builds against a dedicated trial cache. Both found defects
that are fixed: prunes that overlap, lock files and result indexes that
were never reclaimed, and a reused local result whose payload a prune
took before its consumer read it.

**Gate.** At `21eac194` the uncached Go race suite passed on Linux and
macOS. Two Linux worktrees recovered from an installer killed mid-write,
resolved the baseline's eleven keys and nineteen output digests, and a
zero-budget prune after the last lease left no file. Build qualification
records both results. All 1,222 keys the hosted plan resolved before the
change are unchanged after it.

## Phase 2 — Inventory inputs and define the host boundary

Trace actual file and tool use from acquisition through execution. Include
the launcher, setup, compiler probes, generators, sanitizer runtimes, native
libraries, Gradle, browser checks, test helpers and editor integration.
Inventory direct subprocesses and recipe-specific mounts alongside
`internal/process`. Classify each operation by what it requires.

Include every command that finds a tool through the caller's environment.
The Skia prebuilt [failed its reproduction](collider-build-qualification.md#linux-compiler-reproduction)
over one: it searched the caller's path and compiled C with the Swift
toolchain's `clang-21`. Its commands now search the system's directories
alone. The CEF consumer link and the Skia SDK bridges still start
`clang-21`, `clang++-21`, `llvm-strip-21` and `llvm-ar-21` through the
environment Collider was started in.

| Operation | Owner and inputs |
| --- | --- |
| Bootstrap and acquisition | Host launcher, pinned Go, archive verification, downloads and the kernel facilities needed by bubblewrap. |
| Compilation, packaging and isolated tests | Offline actions with read-only verified tools, declared sources and products, private writable scratch and explicit outputs. |
| Device and session tests | Native host for the render node, seat, udev, delegated services and actual drivers. Bind results to the tested digests and host facts. |
| Applications and external consumers | Keep `collider run` and stock SwiftPM consumer qualification on the host. Check that installed products work without Collider's tool directories. |

Check setup on a fresh Ubuntu 26.04 host against the current declared keys.
Capture the current [build measurements](collider-build-qualification.md#measuring-a-build)
and [store inventory](collider-build-qualification.md#product-store-inventory).
Record cold downloads, wall time, warm reuse, verified restoration, peak disk
and extracted size against the separate account and checkout budgets. Set
acceptance limits from these observations before comparing the prototype.

**Gate.** Account for every hosted lane and local exception. Identify which
tools must start before any environment is available. Demonstrate a clean
bootstrap path without depending on a product built inside that environment.

## Phase 3 — Prototype reproducible tool and system inputs

Use a dated, signed Ubuntu 26.04 archive snapshot. Pin the resolved dependency
closure by package, architecture, version and digest. Acquire verified
upstream bytes on the host. Assemble deterministic, independently addressed
trees offline, with fixed paths, modes, links and generated configuration.
Rebuild each tree from its pins without an existing store. Keep compiler
distributions upstream-built under the [toolchain policy](../architecture/nucleus-runtime-architecture.md#toolchains-and-artifacts).

Separate the base runtime, native headers and libraries, Swift and LLVM tools,
Android NDK, JDK, Android SDK, Gradle dependencies and Node. Pin the browser
and Wasm tools their recipes consume. Check [redistribution terms](../distribution/source-and-product-licensing.md)
before publishing any tree. Keep restricted inputs locally provisioned and
digest-verified. Only protected CI publishes eligible trees as attested
Collider products. Lease their verified extractions through the account cache.

Use a fixture to exercise the mount policy before changing production jobs.
Expose only the inputs a task keys, including transitive tools, libraries
and configuration. Cover loader paths, include and link search paths,
pkg-config, locale, environment variables and cache locations. A host-only
header or executable must stay invisible. Deny network access during
execution and fail clearly on a missing input.

**Gate.** Build Swift Foundation, a C++ bridge, Skia and `android.project`
on the declared Linux role and on Ubuntu 26.10. Compare plans, resolved
keys, output digests and run records across independent cold roots. Repeat
with a changed checkout path, unrelated host packages and empty caches.
Measure acquisition, transfer, warm reuse and disk against Phase 2.
Resolve unexplained differences before replacing the production path.

## Phase 4 — Replace the host filesystem in build actions

Make the shared bubblewrap policy the sole Linux build path. Migrate the
Web, Wasm and Windows cross-build mounts with it. Keep the Windows SDK
read-only and local and preserve the existing opt-in task scope. Preserve
native runtime isolation, socket restrictions and hardware requirements.
Make Gradle resolve pinned dependencies during acquisition and build offline.

Replace the build role's package version survey, Debian revision matching,
distribution check and installation of build dependencies with verified
inputs and explicit host capability checks. Replace the image-specific
host package setup for builds. Preserve setup for genuine host dependencies,
the test seat and independent SDK consumers. Update launcher and setup help,
the generated Collider skill, CI preparation, cache keys and diagnostics
together. Remove the trial fixture's alternative execution path at cutover.

**Gate.** Extend the [invalidation matrix](collider-build-qualification.md#invalidation-matrix)
and compare actual executions against it. Record the initial Linux key
changes separately from these subsequent edits.

| Edit | Required effect |
| --- | --- |
| Host package outside the mounted inputs | No change to hermetic tasks. |
| Node or an Android SDK component | Only recipes using that component and their affected consumers change. |
| Native header, compiler or shared runtime | Revalidate each task that can read it. Preserve unrelated tools and macOS keys. |
| Mount policy | Revalidate every recipe whose visible inputs or execution change. |
| Missing or corrupt tree | Reject the input or restore its exact verified bytes. Never substitute host files. |

## Phase 5 — Qualify clean hosts and pin updates

Run setup on a clean Ubuntu 26.04 host. Resolve the same unedited revision
on Ubuntu 26.10 by fetch alone. Explicitly fetch and verify the environment
trees as well as the [release outputs](collider-build-qualification.md#fresh-release-fetch).
Rebuild a representative task locally against fetched inputs and match its
stored digest. Run protected and contributor verification, sanitizers and
the reproduction sweep. Check native application loading, the external SDK
and [hardware qualification](hosted-ci-plan.md) separately.

Document how to refresh the signed snapshot and individual tool pins,
review the resolved dependency and license changes, and prioritize security
updates. Exercise an update, stale or damaged archive metadata, loss of a
mirror and restoration of the previous pin set. Retain inputs for supported
releases and rollback cohorts.

**Gate.** Record fresh-host results, update reach, missing capabilities,
reproduction and the final cost comparison. Repeat the store inventory
and record the decision on [collection](product-store-collection-plan.md).
Transfer the rules to [Collider](collider-architecture.md), [CI](ci-architecture.md)
and the runtime toolchain policy. Reconcile the hosted and contributor
plans, preserve repeatable checks in [build qualification](collider-build-qualification.md)
and retire this plan.
