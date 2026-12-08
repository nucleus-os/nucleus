# Hosted CI Plan

Status: active. Phase 1 is next.

## Invariant

Every CI job runs on a GitHub-hosted runner. No machine the project owns
runs an Actions runner, holds a builder account, or keeps state that a CI job
depends on. Owned machines are development machines and the hardware for
by-hand qualification.

Collider has two build roles, and every task belongs to exactly one:

- **macOS arm64.** Host-native work: Collider's own tests, core's macOS tests,
  the XCFramework, the SDK documentation, and the SDK release. It runs no
  containers, because hosted macOS runners have no nested virtualization.
- **Linux x86_64.** Every Linux and Android task, built with the runner's own
  toolchain and Ubuntu packages in Collider's offline bubblewrap sandbox: the
  Linux runtime, the release gates, the native packages and their
  qualification, CEF's Linux distribution, Android with the image's official
  `linux-x86_64` NDK and swift.org's Android SDK.
  No builder image exists, and Collider runs no container: package
  qualification is a workflow matrix of `container:` jobs in Debian, Fedora,
  and Arch images on `ubuntu-26.04`.

The [Windows Vulkan app host plan](windows-vulkan-app-host-plan.md) adds a
third role, **Windows x86_64**, built natively with the official Swift and
MSVC toolchains on GitHub-hosted Windows runners, under the same product
store and attestation rules.

A role job plans and executes only its own role's tasks. It fetches every task
the other role owns, and every task whose identity protected main has already
produced.

**The product store is the warm state.** Every cacheable task publishes its
declared outputs as one product in GHCR, addressed by its task identity. A test
task's product is its pass record. Each product carries a GitHub artifact
attestation naming `.github/workflows/ci.yml` on `refs/heads/main`. Before a
task executes, Collider looks up its identity, verifies the attestation, and
imports the product, and a hit executes nothing. Only protected-main jobs
write the store; everyone else reads it anonymously: the other jobs of the same
run, later runs, every developer, and pull requests. No persistent workspace,
incremental build tree, or machine store exists in CI. C and C++ compiler
caches persist through the GitHub Actions cache, keyed by lane and toolchain,
and make builds faster without deciding whether anything is current.

Protected main runs on larger runners, in runner groups restricted to
`.github/workflows/ci.yml` on `refs/heads/main`. Pull requests run on standard
runners under the [contributor CI plan](contributor-ci-plan.md) and can never
address a larger runner.

What hosted runners cannot evidence is qualified by hand, from a development
store against protected main's fetched products:

- physical GPUs and DRM primary nodes, scanout, and vendor-specific driver
  behaviour;
- Metal, unless Phase 1 finds a usable device on hosted macOS;
- benchmarks;
- beta operating systems;
- Windows GPU and interactive behaviour.

Signing and publication run on hosted runners in protected environments.
Publication of the SDK and npm packages already works that way. Release signing
holds only constrained keys in environment secrets behind a required reviewer,
and the release root key stays offline.

**A sweep costs what its change requires.** A revision that changes nothing a
task reads executes nothing, a revision that changes something executes exactly
the tasks that read it, and a protected-main run adds only a small fixed cost to
that work. No task re-executes to re-confirm a result its inputs already
determine; a task runs every time only where it checks state no identity can
name, and its declaration says which.

**The runner image is the toolchain.** Both roles build with what GitHub's
images install and follow their weekly updates. The macOS role uses the newest
Xcode the `xcode-27` image installs, as
[pinned Xcode on hosted macOS runners](hosted-macos-pinned-xcode.md) records.
The Linux role uses the `ubuntu-26.04` image's toolchain and NDK, plus the
declared Ubuntu packages that setup installs from the archive. A task's
identity names the environment it reads: the Xcode build version on macOS, and
on Linux the Ubuntu release, the toolchain versions, and the versions of the
packages its recipe declares. An image update invalidates exactly the tasks
whose tools changed. A developer on the same environment fetches protected
main's products, and one on another builds them locally.

## Why

The self-hosted M2 was chosen when a cold build meant AOSP, Chromium, and a
self-built Swift toolchain, and warm state on one large machine was the only
affordable way to verify a revision. Those builds are gone. Placement
independence makes task identities agree across machines, so finished products
fetched by identity can carry warm state between runs that share no machine.

The self-hosted model carries costs on every revision:

- a host contract to maintain: the builder account, machine store, root
  launcher, machine-wide lease, boot coordinator, watchdog, quarantine,
  commissioning, and restart and recovery drills;
- a second such host planned for Linux;
- development builds that wait behind sweeps;
- unattended execution on a personal desktop, which GitHub advises against for
  public repositories.

Hosted runners are discarded after every job, scale out per role, and keep
nothing to recover.

## Decisions and Their Costs

- **Larger runners are billed.** Protected main uses larger Linux x86_64
  runners and the `xcode-27` or `xcode-27-xlarge` macOS label. Phase 1 assigns
  sizes, and Phase 6 records the cost per sweep beside its wall time. Standard
  runners are free for public repositories, and with no builder image or
  target Swift SDK to hold, their disk fits more of the graph, but their 3 to 4
  vCPUs put a broad sweep far behind its critical path.
- **No incremental build trees.** A task whose identity changed rebuilds its
  whole output from fetched inputs, restoring only its compiler cache. Sweeps
  that change widely depended source take longer than on the warm M2, whose
  warm sweep took 7.5 minutes and whose broad incremental sweep took 24.6.
- **No builder image and no target Swift SDK.** Linux builds run natively on
  the runner's Ubuntu in a sandbox, so the 11 GB builder image, the 8.7 GB SDK
  generations, the apt resolver, and the pinned package snapshot are deleted.
  Products link against whatever the image's Ubuntu 26.04 packages are that
  week. Linux developers on another release build their own products, and the
  maintainer's machine on the newest Ubuntu release is the graph's second
  release, as the
  [Linux build host plan](linux-x86-64-build-host-plan.md#invariant) states.
- **The Mac runs no containers.** Android moves to the Linux role, and the
  Apple-container backend and the case-sensitive volume it required are
  deleted. A Mac developer builds Linux or Android on
  a Linux machine, or fetches the products.
- **Hardware evidence leaves per-commit CI** and is qualified by hand.
- **GitHub's macOS limits apply.** The macOS toolchain floor moves with GitHub's
  images, and an organization on the Team plan runs at most 5 macOS jobs at
  once.

## Current State

- **Placement.** Planning places tasks through the host's build role, but
  only the macOS arm64 role has backends: native macOS and the Apple-container
  Linux arm64 guest. Linux x86_64 cross-compiles in that guest, and no backend
  executes the Linux x86_64 role.
- **Admission.** Collider takes a machine-wide lease and reclaims orphaned
  containers on admission (`ColliderCommand.swift:188-203,390-424`), which
  assumes one graph per host. Graph commands re-run as `nucleus-builder`
  through `BuilderElevation` and `/usr/local/bin/nucleus-builder-run`.
- **Product store.** `LocalProductArtifactStore` is a local directory that
  only the Linux package pipeline uses. Its manifests already carry task
  identity, platforms, toolchain, digests, and provenance, but no product is
  imported, exported, attested, or fetched. Products name their producer trust
  domain `nucleus-builder`.
- **Lanes.** No task declares that it needs a GPU. `gpu-headless` already runs
  on lavapipe in the container. `verify all` includes neither the Android,
  `gpu-headless`, nor `gpu-drm` lanes, and it runs core's Metal tests on the
  M2's GPU.
- **Workflow.** `.github/workflows/ci.yml` runs `collider verify all` and
  `collider package sdk` on the self-hosted `nucleus-m2-ultra` runner, and
  publishes the SDK and checks the samples on hosted runners.
- **Recent sweeps on the 24-core M2.**
  - Graph size and timings: 115–129 tasks. A warm sweep executed 22 of 124
    tasks in 7.5 minutes; a broad one executed 82 of 129 in 38.9.
  - Heavy Linux tasks take 4–14 minutes with 24 CPUs and 128 GiB, behind one
    container task at a time.
  - Storage: the store holds 378 GB, 154 GB of it in persistent workspaces.
    The builder image is 5.5 GB compressed.
- **Forced work.** An unchanged revision executes 33 tasks, all forced, and on
  a hosted runner each would also rebuild from cold what a fetched product
  supplies:
  - The planner forces host Swift work: Collider assumes SwiftPM owns the
    incrementality of every requirement whose execution is `.host`, so
    Collider's two test suites and core's macOS tests run on every sweep.
  - Tasks declared to run every time: `core.sources`, `cef.depot-tools`, the
    SDK consumer build, the CEF tests, the release gates, the Swift SDK
    activation, discovery, and sysroot publication tasks, and the storage
    retention and assertion tasks.
  - `linux.package-source-snapshot` is stamped with the source revision, so
    every revision re-runs the Linux package cohort beneath it.
  Planning and input hashing are the
  [planning latency plan](collider-planning-latency-plan.md)'s subject.

## Phase 1: Probe the Hosted Runners

A probe workflow runs on each candidate label and records:

- free disk on `/` and any temporary volume;
- whether `/dev/kvm` opens on `ubuntu-26.04`;
- whether `vkms` loads on the hosted kernel, directly or from
  `linux-modules-extra`, and whether a KVM guest booting protected main's
  kernel configuration exposes `vkms` render and primary nodes;
- whether bubblewrap creates its user, mount, and network namespaces under
  the image's AppArmor policy, and binds the canonical paths;
- the time to install the declared Ubuntu packages, and the NDK revisions the
  image installs;
- whether `MTLCreateSystemDefaultDevice()` returns a device that
  `NucleusRendererMetalTests` accept, on `xcode-27` and `xcode-27-xlarge`;
- the Xcode builds the `xcode-27` image installs.

These facts assign the runner sizes and placements: which macOS label the role
uses, where `gpu-drm` runs, and whether the Metal lanes run hosted or by hand.
They do not decide whether the move happens.

Gate: every item and the resulting assignment are recorded here.

Status: the standard labels are recorded; the larger labels wait for their
runner groups. `.github/workflows/hosted-runner-probe.yml` run 47915667190
recorded:

- **`ubuntu-26.04`:** Ubuntu 26.04.1 on kernel `7.0.0-1020-azure`, 4 vCPUs,
  16 GB of memory, and 87 GB free on `/`. Swift 6.4.3, Ubuntu Clang 21.1.8, GCC
  15.2, CMake 4.5.1, and Ninja 1.13.2 are installed; Meson is not. NDKs
  27.3, 29.0, and 30.0.16248370 (r30) are installed.
- **KVM:** `/dev/kvm` exists, owned by the `kvm` group, and the runner account
  cannot open it until setup grants access.
- **vkms:** `modprobe vkms` succeeds on the hosted kernel and adds a primary
  node, `/dev/dri/card0`, readable only by root. No KVM guest is needed.
- **bubblewrap:** with `kernel.apparmor_restrict_unprivileged_userns = 1`,
  bubblewrap 0.11.1 builds a sandbox from read-only `/usr`, `/etc`, and `/opt`
  with a writable bind at `/nucleus/cache`; writes elsewhere fail and DNS
  resolution fails.
- **Declared packages:** the native builder's request, without its `:amd64`
  entries, installs in 202 seconds, Meson and `llvm-22-dev` included.
- **Podman:** 5.7.0 runs an offline container with a bind mount.
- **`xcode-27`:** an M1 virtual machine with 3 vCPUs, 7 GB of memory, and 45 GB
  free on the data volume. Xcodes 27.0, 27.1, and 27.2 are installed, with 27.1
  (`27A9275`, Swift 6.4) selected, and the Metal toolchain is present.
  Hypervisor support is off.
- **Metal on `xcode-27`:** `MTLCreateSystemDefaultDevice()` returns the Apple
  Paravirtual device, which supports none of the Apple 7, 8, or 9 GPU families.

Assignments from these facts:

- The Metal lanes run by hand on the maintainer's Mac unless a larger macOS
  label exposes a real Apple GPU family.
- `gpu-drm` runs on the Linux role's runner against `vkms` loaded on the host
  kernel, with setup granting the primary node.
- Linux builds use the LLVM 22 tools from the declared packages, not the
  image's default Clang 21, and setup installs Meson.

## Phase 2: Build the Linux Role Natively

Lands as Phases 3 through 5 of the
[Linux x86_64 build host plan](linux-x86-64-build-host-plan.md). Collider
places tasks by build role instead of by compile-time platform. The Linux
sandbox builds the graph natively with the host's toolchain and packages, and
contributor setup works on Linux. The same role runs on a hosted
`ubuntu-26.04` runner and on the developer's own Linux machine.

## Phase 3: Identify Host Swift Work and Tests by What They Read

Host Swift requirements get the identity container requirements already have:
the package source graph's target digests, the resolved dependency pins, the
build configuration, and the host toolchain, named by the selected Xcode's
build version, the Swift compiler's version, and the macOS SDK's build version.
Files a test reads outside its package are declared as inputs. The planner stops
forcing host requirements, and SwiftPM keeps owning incrementality inside a run
that executes.

Tests are deterministic functions of those inputs. A test task re-executes when
an input changes or when `--rebuild` selects it, never to re-confirm a pass.
Every test task whose rationale for running every time was only that it is a
test loses the declaration: core's macOS tests, the SDK consumer build, the CEF
tests, and the release gates.

Gate: a sweep after an unchanged revision executes none of Collider's tests,
core's macOS tests, the SDK consumer, the CEF tests, or the release gates, and
a change to any declared input re-executes exactly the tests that read it.

## Phase 4: Retire the Remaining Forced Tasks

Each remaining task declared to run every time either gains an identity from
what it reads, or states beside its declaration the state it checks that no
identity can name:

- `core.sources` and `cef.depot-tools` are keyed by their pinned revisions and
  validated by their outputs.
- The Linux package source snapshot carries the revision as provenance outside
  the payload identity, so packages that did not change are not republished.
- The Swift SDK activation, discovery, and publication tasks, and the storage
  retention and assertion tasks, keep running every time only where they assert
  state that can change between runs.

Gate: a sweep after an unchanged revision executes only tasks whose
declarations state the state they check, in under one minute.

## Phase 5: Fetch Products by Task Identity

Lands after the [npm native sources plan](npm-native-sources-plan.md), so a
JavaScript-only lock-file change does not invalidate every fetched React Native
native product.

Every cacheable task's declared outputs become one product: an OCI artifact in
`ghcr.io/nucleus-os/products`, tagged with its task identity, whose manifest is
the existing `ProductArtifactManifest`. A test task publishes a pass record
naming its identity and results.

A protected-main job pushes each product it built and attests it with
`actions/attest`. Before executing a task, Collider fetches and imports a
product whose identity matches. It accepts the product only when the
attestation's certificate names `nucleus-os/nucleus`,
`.github/workflows/ci.yml`, and `refs/heads/main`, verified offline against
Sigstore's public-good trust root, and when every digest in the manifest
matches. Collider's own executable is a product too, keyed by its source and
toolchain fingerprint, so no job and no fresh clone compiles Collider unless
Collider changed. A scheduled hosted job prunes products that no protected-main
revision of the last 90 days and no published release references. Developer
stores fetch exactly as jobs do.

The producer trust domain becomes the protected-main workflow identity in
place of `nucleus-builder`, and release qualification checks that identity.
Persistent workspaces become directories in the store.

Gate:

- Protected main, run twice on the same revision with fresh runners, executes
  only the always-run tasks the second time.
- A tampered product, a product attested by another workflow or ref, or one
  missing its attestation fails import and builds locally.
- A fresh clone on a developer machine with the image's Xcode fetches every
  macOS product of main's tip.
- Collider is compiled by no job whose revision leaves Collider unchanged.

## Phase 6: Run Protected Main on Hosted Runners

`ci.yml` replaces the self-hosted `verify` job with role jobs:

- **`verify-linux`** runs `collider verify all --role linux-x86_64` on a larger
  Linux runner.
- **`verify-macos`** runs `collider verify all --role macos-arm64` on the
  macOS label Phase 1 chose.
- **`sdk-release`** runs on macOS after both. It fetches both roles' products
  and assembles the SDK release that `publish-sdk` publishes.

Each role job publishes its products as it completes them, so the other role
fetches them from the store.

- **Runners.** The larger-runner groups are restricted to `ci.yml` on
  `refs/heads/main`.
- **Concurrency.** The concurrency group keeps cancelling the run for a
  superseded tip. No machine admission remains.
- **GPU lanes.** `gpu-headless` runs on lavapipe and `gpu-drm` against `vkms`,
  as Phase 1 placed it, both in the Linux role. Every lane that declares
  physical hardware is excluded and listed in the job summary.
- **Evidence.** The uploaded diagnostic bundle is the run's whole evidence,
  because the runner keeps nothing.

Phase 7 of the Linux x86_64 build host plan lands as part of this phase.
Android moves to the Linux role, every container task leaves the macOS role,
which hosted macOS runners require, and the Apple-container backend, the
builder image, and the target Swift SDK are deleted.

Gate:

- With the M2's runner offline, a protected-main push runs green on hosted
  runners alone, publishes the SDK, and passes the samples.
- The sweep's wall time and billed cost are recorded here for a warm revision,
  a one-file NucleusUI change, and the first revision after a runner image
  update.
- The macOS role plans no container task.

## Phase 7: Retire Self-Hosted CI

Unregister the M2's runner and delete the `nucleus` runner group. Delete from
the M2:

- the `nucleus-builder` account;
- its machine store under `/Library/Nucleus/Collider`;
- the root launcher, its sudoers entry, and the `nucleus-build-state` group;
- the machine-wide lease file;
- the boot coordinator, the watchdog, and the quarantine marker and command.

Delete from the repository:

- `tools/macos-builder/`;
- `MacOSMachineStorageLayout`'s machine store;
- `BuilderElevation`;
- `MacOSBuilderProvisioning` and `MacOSBuilderDoctor`, with
  `collider doctor ci-macos-builder`;
- the orphan reclamation on admission.

Collider runs in-process in the invoking account against that account's own
store on every machine: per-user roots on macOS and XDG base directories on
Linux. The store's own lease admits one graph at a time.

This phase lands with:

- a new `ci-architecture.md`, carrying the protected-main event and trust
  contract, the admission job, the product artifact envelope, and the product
  store from the
  [superseded self-hosted plan](github-actions-self-hosted-runner-plan.md);
- revisions of the [Collider architecture](collider-architecture.md), the
  [build storage architecture](collider-build-storage-architecture.md), and
  the [CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md);
- updates to `AGENTS.md`, `CLAUDE.md`, and the Collider skill;
- deletion of the superseded self-hosted and
  [CI and development separation](ci-and-development-separation-plan.md)
  plans.

Gate:

- No owned machine holds a runner registration, builder account, launcher,
  sudoers entry, or machine store.
- `collider` runs in the developer's account on the M2 and on the Linux
  machine with no identity crossing.
- Protected main stays green.

## Phase 8: Shrink the Fixed Cost of a CI Run

Measure each protected-main role job outside the sweep: checkout, runner setup,
fetching Collider and products, the macOS SDK release assembly, documentation,
and publication. Remove each cost that does not depend on what changed,
starting with `collider package sdk` rebuilding the SDK documentation `verify`
already built. Record each task's measured peak memory and CPU time beside its
duration, and size each role job's runner from them.

Gate: a protected-main run of an unchanged revision completes in under five
minutes from admission.

## Phase 9: Qualify Hardware by Hand

Every lane declares the hardware it needs: a physical GPU, a DRM primary node,
Metal where Phase 1 found none hosted, or a benchmark host. `collider test`
runs such a lane from a development store against a protected-main revision's
fetched products and records a qualification bound to their digests. Linux
product delivery and Windows delivery consume these records when they resume.

Gate: on the Linux machine, the physical `gpu-drm` lane passes, including
`gpuDRM_externalFramesImportAndReleaseInOrder` and the DRM fixture that
composites imported GBM frames between sibling layers, against main's fetched
products. On the M2, core's Metal tests pass against main's macOS products.
Both records name the products' digests.

## Explicit Non-Goals

- Do not run any CI job on a self-hosted runner, including a hardware lane.
- Do not keep a persistent workspace, incremental build tree, or machine store
  for CI, or let the Actions cache decide whether a task is current.
- Do not run containers on macOS, or build in a container on Linux.
- Do not pin an Xcode, a builder image, or a package snapshot the runner
  image does not provide.
- Do not let a pull request address a larger runner or write the product store.
