# Hosted CI Plan

Status: active. Phases 2 through 7 are implemented without a hosted run; the
first protected-main run on hosted runners is the gate for all of them and
records Phase 1's probes. Phases 8 and 9 follow; Phase 10 is implemented for
every target but C++-interop Swift targets.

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
  toolchain and Ubuntu packages, natively and offline: the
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

Protected main runs on standard runners, which are free for this public
repository; the organization's free plan offers no larger runners. Pull
requests run on standard runners under the
[contributor CI plan](contributor-ci-plan.md) and never receive protected
main's product-store write access or attestation identity.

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
Xcode the `xcode-27` image installs; the
[research on supplying Xcode to hosted macOS runners](hosted-macos-pinned-xcode.md)
records why no plan adopts a project-supplied one.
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

- **Standard runners bound a cold sweep.** Protected main uses the standard
  `ubuntu-26.04` and `xcode-27` labels, because the organization's plan has no
  larger runners. A cold build of Skia, Hermes, and CEF must fit their disk and
  the six-hour job limit; once the product store is warm a sweep builds only
  what changed. Their 3 to 4 vCPUs put a broad cold sweep far
  behind its critical path; larger runners would need a paid plan.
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
  release, as the [build roles](collider-architecture.md#build-roles) state.
- **The Mac runs no containers.** Android moves to the Linux role, and the
  Apple-container backend and the case-sensitive volume it required are
  deleted. A Mac developer builds Linux or Android on
  a Linux machine, or fetches the products.
- **Hardware evidence leaves per-commit CI** and is qualified by hand.
- **GitHub's macOS limits apply.** The macOS toolchain floor moves with GitHub's
  images, and an organization on the Team plan runs at most 5 macOS jobs at
  once.

## Current State

- **Build roles.** `BuildRole` names macOS arm64 and Linux x86_64, and
  `BuildExecutorContext` carries each role's executors with their execution
  platform, backend, and executable architectures. Setup rejected Linux hosts
  until the Linux sandbox existed, and actions declare their exact foreign
  executables, so Rosetta runs only what cannot run natively. Both Collider
  suites pass a placement test of each role, and a builder dry run of `verify
  all` re-executed only the Linux arm64 SwiftPM build and its tests when roles
  landed.
- **Linux execution.** Native execution with a per-command network namespace,
  the host-environment record that every Linux identity reads, Linux setup,
  and the doctor's namespace check are implemented and ungated; Phase 2 gates
  them.
- **Placement.** Planning places tasks through the host's build role. The
  macOS arm64 role runs native macOS and the Apple-container Linux arm64 guest,
  where Linux x86_64 cross-compiles; Swift build tools in that graph build for
  arm64 through the `nucleus-os/swift-build` fork and the SwiftPM fork's "Keep
  cross-build flags off host tools" commit.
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
    retention and assertion tasks. Phase 6 deletes the Swift SDK tasks and
    Phase 4 the storage tasks.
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
  (`27A9275`, Swift 6.4) the default; CI selects 27.2 through
  `DEVELOPER_DIR` in macOS jobs only, since swift-build reads it on Linux too.
  The Metal toolchain is present.
  Hypervisor support is off.
- **Metal on `xcode-27`:** `MTLCreateSystemDefaultDevice()` returns the Apple
  Paravirtual device, which supports none of the Apple 7, 8, or 9 GPU families.

Assignments from these facts:

- Suites that need an Apple GPU family form the `apple-gpu` lane: the
  engine's Metal 4 suites and the render core's Metal GPU, which requires
  Apple 7. It runs by hand on the maintainer's Mac unless a larger macOS
  label exposes a real Apple GPU family. The other Metal suites (Skia
  Graphite, whose Metal backend accepts any family through `Mac2`, and the
  shader library) run hosted on the Paravirtual device.
- `gpu-drm` runs on hardware, not hosted. `vkms` loads on the hosted kernel
  but adds only a display-only primary node, and lavapipe is no DRM device:
  the first hosted run found no physical device satisfying the lane's Vulkan
  contract on it. The lane needs a GPU's render node.
- Linux builds use the LLVM 22 tools from the declared packages, not the
  image's default Clang 21, and setup installs Meson.

## Phase 2: Build the Linux Role Natively

Status: implemented; the gate runs on the first hosted protected-main run.

Linux actions run natively at their real paths, each command in its own
network namespace, as the
[Collider architecture](collider-architecture.md#network-boundary) defines.
Persistent workspaces are directories in the store, one per workspace
identity, and the Linux role has no OCI backend. The role records its host
environment -- the Ubuntu release, the Swift frontend's digest, the NDK's
`source.properties` digest, and the installed version of every package
`tools/linux-packages.txt` declares -- and that record's digest is an input of
every Linux identity.

Setup on Linux requires Ubuntu x86_64, initializes absent submodules, installs
the declared packages and swift.org's pinned Swift 6.4 where the host has none,
builds Collider, and installs the launcher; the store lives in the account's
XDG base directories. `collider doctor` checks Swift 6.4, the declared
packages, and the network namespace. A hosted runner runs the
same setup.

On that role, with the host's x86_64 tools, Collider builds and runs the
overlay driver and the Swift build; the `render`, `rn`, and `wayland` native
SDKs and CEF; every Linux test lane and the release gates; the Linux runtime
and its Debian package cohort; and `collider run` development generations.
Builds compile natively against the host's root with no target Swift SDK and
no assembled sysroot. The planner rejects macOS requests on this role, naming
the macOS role that owns them. Until Phase 6, the macOS role's Linux lanes keep
running too.

Gate:

- A fresh Ubuntu 26.10 installation and a hosted `ubuntu-26.04` runner
  complete setup and `collider doctor` from an ordinary account, and both
  Collider packages' tests pass on the hosted runner.
- A sandboxed command writes only what it declares and reaches no network.
- `collider verify all --role linux-x86_64` completes from a fresh clone on
  the developer's machine and on a hosted `ubuntu-26.04` runner, including
  `gpu-headless` on lavapipe, and compiles no Linux task against a target
  Swift SDK.
- Changing the version of one declared package invalidates exactly the tasks
  that declare it.
- The cold build is measured and recorded here.

## Phase 3: Identify Host Swift Work and Tests by What They Read

Status: implemented; the gate runs on the first hosted protected-main run.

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

Host identity names no host path. macOS host execution sees the checkout's
real location, so the checkout root, the store, and the toolchain's location
resolve through the placement map into the identity, and a compilation that
records an absolute source path does not reach a fetched product's identity.
Two checkouts of one revision on two Macs with one Xcode compute the same host
identities, which Phase 5's fetch requires.

A tool that only transforms content does not name itself in its task's
identity when its output is fixed by its input. `rn.boost` unpacks a
hash-verified archive into a header tree, yet its identity names the host's
`tar`, so a `tar` update re-executes it and invalidates every React Native
native build that consumes the headers, though the extracted bytes are
unchanged. Such a task's identity is its input's content and its own
parameters; its declared output is verified against the tree its input
determines.

Gate: a sweep after an unchanged revision executes none of Collider's tests,
core's macOS tests, the SDK consumer, the CEF tests, or the release gates, and
a change to any declared input re-executes exactly the tests that read it, and
two checkouts of one revision in different directories compute identical host
task identities, and a different `tar` on the host
leaves `rn.boost` and its consumers clean.

## Phase 4: Retire the Remaining Forced Tasks

Status: implemented; the gate runs on the first hosted protected-main run.

Each remaining task declared to run every time either gains an identity from
what it reads, or states beside its declaration the state it checks that no
identity can name:

- `core.sources` and `cef.depot-tools` are keyed by their pinned revisions and
  validated by their outputs.
- The Linux package source snapshot carries the revision as provenance outside
  the payload identity, so packages that did not change are not republished.
- The storage retention and assertion tasks are deleted: CI keeps no store,
  and a development store collects after each successful command under Phase
  2 of the [Collider architecture simplification plan](collider-architecture-simplification-plan.md).
- The Swift SDK activation, discovery, and publication tasks keep running every
  time until Phase 6 deletes them with the target SDK; nothing gives them an
  identity first.

Gate: a sweep after an unchanged revision executes only the Swift SDK tasks and
tasks whose declarations state the state they check, in under one minute.

## Phase 5: Fetch Products by Task Identity

Status: implemented; the gate runs on the first hosted protected-main run.

Lands after the [npm native sources plan](npm-native-sources-plan.md), so a
JavaScript-only lock-file change does not invalidate every fetched native
product.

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

Gate:

- Protected main, run twice on the same revision with fresh runners, executes
  only the always-run tasks the second time.
- A tampered product, a product attested by another workflow or ref, or one
  missing its attestation fails import and builds locally.
- A fresh clone on a developer machine with the image's Xcode fetches every
  macOS product of main's tip.
- Collider is compiled by no job whose revision leaves Collider unchanged.

## Phase 6: Run Protected Main on Hosted Runners

Status: implemented; the gate runs on the first hosted protected-main run.

`ci.yml` replaces the self-hosted `verify` job with role jobs:

- **`verify-linux`** runs `collider verify all --role linux-x86_64` on the standard
  `ubuntu-26.04` runner.
- **`verify-macos`** runs `collider verify all --role macos-arm64` on the
  macOS label Phase 1 chose.
- **`sdk-release`** runs on macOS after both. It fetches both roles' products
  and assembles the SDK release that `publish-sdk` publishes.

Each role job publishes its products as it completes them, so the other role
fetches them from the store.

- **Runners.** Standard hosted runners; write access to the product store
  comes from the job token on admitted protected-main runs only.
- **Concurrency.** The concurrency group keeps cancelling the run for a
  superseded tip. No machine admission remains.
- **GPU lanes.** `gpu-headless` runs on lavapipe in the Linux role, and
  `gpu-drm` runs on hardware, as Phase 1 placed them. Every lane that declares
  physical hardware is excluded and listed in the job summary.
- **Evidence.** The uploaded diagnostic bundle is the run's whole evidence,
  because the runner keeps nothing.

Every Linux and Android task leaves the macOS role, which hosted macOS runners
require:

- The Linux arm64 build, the x86_64 cross-build, the Linux arm64 sysroot and
  native SDKs, and the arm64 Linux Swift target SDK triple are deleted.
- Android moves to the Linux role: Skia for Android and the Android Swift build
  run in the sandbox with the host's `linux-x86_64` NDK and swift.org's Android
  artifact bundle for the host's Swift version, which only Android tasks fetch.
- The assembled Swift target SDK is deleted: its recipe, sysroot assembly,
  pinned per-architecture toolchain and Ubuntu package inputs, the macOS host
  toolchain package, its activation, discovery, and publication tasks, and its
  retained generations.
- The Apple-container backend and the `ColliderAppleContainer` module, the
  native-builder image with its Containerfiles, apt resolver, and pinned
  package and archive inputs, and Rosetta foreign-executable support are
  deleted. The recipes' container executions become sandbox executions.
- `-Wno-nonportable-include-path` leaves the native SDK compiler
  configuration, so a misspelled include fails every platform.
- The SDK publishes Linux artifact bundles for x86_64 alone, and
  `check-samples-linux` runs on x86_64 alone.
- With no host tool built for a foreign architecture, SwiftBuild is upstream
  `swiftlang/swift-build` at the pinned release: the SwiftPM fork repins to it
  and drops its "Keep cross-build flags off host tools" commit, which Phase 2
  of the [Collider simplification plan](collider-architecture-simplification-plan.md)
  carries out.

Gate:

- With the M2's runner offline, a protected-main push runs green on hosted
  runners alone, publishes the SDK, and passes the samples.
- The sweep's wall time and billed cost are recorded here for a warm revision,
  a one-file NucleusUI change, and the first revision after a runner image
  update.
- The macOS role plans no container task, and no store holds a Swift target
  SDK generation.
- The Android build passes on the Linux role.
- Protected main passes with upstream SwiftBuild and without
  `-Wno-nonportable-include-path`, and the published SDK carries no Linux
  arm64 artifact.

## Phase 7: Retire Self-Hosted CI

Status: implemented; the gate runs on the first hosted protected-main run.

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
- the orphan reclamation on admission;
- `SWIFT_BACKTRACE=enable=no` in `tools/host-env.sh`. It existed because a
  process run across the user switch is privileged, where the Swift runtime
  refuses to backtrace. With the switch gone, only Linux test processes set
  `SWIFT_BACKTRACE`, so a crash prints the crashed thread's backtrace to the
  stage log. macOS sets nothing: `swift test` passes its environment to every
  Xcode tool, each of which refuses the setting with a warning, and the system's
  crash report, which CI's diagnostics collect, already holds the backtrace.

Collider runs in-process in the invoking account against that account's own
store on every machine: per-user roots on macOS and XDG base directories on
Linux. The store's own lease admits one graph at a time.

This phase lands with:

- a new `ci-architecture.md`, carrying the protected-main event and trust
  contract, the admission job, the product artifact envelope, and the product
  store from the
  superseded self-hosted plan, now [CI architecture](ci-architecture.md);
- revisions of the [Collider architecture](collider-architecture.md), the
  [build storage architecture](collider-build-storage-architecture.md), and
  the [CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md);
- updates to `AGENTS.md`, `CLAUDE.md`, and the regenerated Collider skill;
- deletion of the unsupported-Linux-host diagnostics and every platform
  constant and integration switch the two build roles replaced;
- deletion of the superseded self-hosted plan.

Gate:

- No owned machine holds a runner registration, builder account, launcher,
  sudoers entry, or machine store.
- `collider` runs in the developer's account on the M2 and on the Linux
  machine with no identity crossing.
- Protected main stays green.
- CLI grammar, Doctor, setup, task planning, storage ownership, the generated
  skill, the workflows, and the architecture documents describe the same two
  build roles, and no cross-build, Apple-container, or identity-crossing path
  remains.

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

Physical DRM and session qualification has a single owner: Phase 3 of the
[Wayland compositor residual qualification plan](wayland-compositor-residual-qualification-plan.md#phase-3--qualify-physical-drm-behavior)
holds the procedure and the scenarios other plans register. This phase
supplies the mechanism its hand record uses.

Gate: on the Linux machine, the physical `gpu-drm` lane passes, including
`gpuDRM_externalFramesImportAndReleaseInOrder` and the DRM fixture that
composites imported GBM frames between sibling layers, against main's fetched
products, which completes the Linux gate of
[external GPU content](macos-metal-app-host-plan.md#phase-5--composite-external-gpu-content). On the M2, `collider test apple-gpu` passes against main's macOS products.
Both records name the products' digests.

## Phase 10: Cache Swift Compilation by Content

A task whose identity changed rebuilds from scratch, and ccache recovers that
cost only for C and C++. Swift compilation caching recovers it for Swift: each
compile job is stored in a content-addressed store (CAS) keyed by its exact
inputs, so a changed package recompiles only the jobs whose inputs changed. Like
ccache, it makes a rebuild faster and never decides whether a task is current;
task identity still does.

Status: implemented on stock toolchains; Swift caching is off on macOS until
the CI image's Xcode carries Swift 6.4.4 (C++ interop, below); protected main's
run is the gate.

Mechanism. swift-build reads its feature flags and user defaults from the
process environment, and SwiftPM hosts swift-build in process, so Collider's
task environment turns caching on for every SwiftPM build:
`EnableSwiftExplicitModulesByDefault`, `EnableSwiftCachingByDefault`, and
`EnableClangCachingByDefault` set to `YES` (Clang's only on macOS: its
cached compiles go through the CAS object-file backend, which writes only
Mach-O, so ccache keeps caching C and C++ on Linux), `CompilationCachingCASPath` naming
the store's `swift-compilation-cache` directory, and
`CompilationCachingDiskSizeLimit` bounding it, which swift-build enforces. The
path and limit stay out of every task identity. The directory is declared cache
storage, and CI persists it through the Actions cache beside the ccache
directories, keyed by role part and toolchain. No SwiftPM or swift-build fork
is involved.

C++ interop. Xcode 27's swift-build builds C++-interop Swift targets with
explicit modules too, so they are cached like the rest. Before Swift 6.4.4
(swiftlang/swift `ac55e1cc48`, "Avoid spurious `libcxxshim.modulemap will be
ignored` warnings"), a cached C++-interop compile adds the libcxxshim module map
to its own Clang invocation and then warns that a cached compile ignores module
maps (`module_map_ignored`). The warning has no diagnostic group, and every
Nucleus and Collider target treats warnings as errors, so on Xcode 27.1 and
27.2 (Swift 6.4.2) those compiles fail. macOS therefore leaves
`EnableSwiftExplicitModulesByDefault` and `EnableSwiftCachingByDefault` unset;
Clang caching stays on. Both return when the CI image's Xcode carries Swift
6.4.4. Linux's swift.org 6.4.3 toolchain has no such failure and keeps Swift
caching.

The opening probe passed on both roles' toolchains. Xcode 27's toolchain and
swift.org 6.4.3's Ubuntu 26.04 toolchain both declare `compilation-caching` in
`share/swift/features.json`. A Swift file importing a C++ module (`std::vector`)
under `-cxx-interoperability-mode=default`, built by the driver with
`-explicit-module-build -cache-compile-job` and the built-in CAS, missed on the
first build and hit on the second from an empty build directory at the same
path, on macOS arm64 and on swift.org 6.4.3 x86_64 Linux. The cache key
includes the module cache and output paths, so builds keep stable paths, as
Collider's placement already does.

Evidence so far: on the macOS role, Collider's own two package test tasks,
rebuilt from empty build trees with a warm cache, took 33.9 s and 17.6 s
against 2 min 2 s and 1 min 17 s cold, test execution included.

Gate: on each role in CI, a part whose Swift package tasks re-execute with a
restored cache compiles its non-C++-interop targets from the cache, as counted
from the build log; a clean store produces identical products with and without
the cache.

## Explicit Non-Goals

- Do not run any CI job on a self-hosted runner, including a hardware lane.
- Do not keep a persistent workspace, incremental build tree, or machine store
  for CI, or let the Actions cache decide whether a task is current.
- Do not run containers on macOS, or build in a container on Linux.
- Do not pin an Xcode, a builder image, or a package snapshot the runner
  image does not provide.
- Do not let a pull request address a larger runner or write the product store.
