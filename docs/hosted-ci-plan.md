# Hosted CI Plan

Status: active. Phase 1 is complete. The
[Go Collider rebuild](collider-go-rebuild-plan.md) supersedes Phases 2 through
6: protected main already runs as hosted role jobs that publish attested
products to GHCR, and that plan's gates carry these phases' gates. Phase 7
leaves only the owned machine's builder state to delete. Phase 8 lands as the
rebuild's unchanged-sweep gate. Phases 9 and 10 follow the rebuild's
cutover.

## Invariant

Every CI job runs on a GitHub-hosted runner. No machine the project owns
runs an Actions runner, holds a builder account, or keeps state that a CI job
depends on. Owned machines are development machines and the hardware for
by-hand qualification.

Collider has two build roles, and every task belongs to exactly one:

- **macOS arm64.** Host-native work: core's macOS tests, the Skia prebuilt
  and XCFramework, the SDK documentation, and the SDK release. It runs no
  containers, because hosted macOS runners have no nested virtualization.
- **Linux x86_64.** Every Linux and Android task, built natively with the
  pinned swift.org toolchain and the declared Ubuntu packages, each Linux
  build in a network-less bubblewrap sandbox: the Linux runtime, the test and
  sanitizer lanes, CEF's Linux distribution, Android with the image's
  `linux-x86_64` NDK and swift.org's Android SDK, and, after the cutover, the
  native packages and their qualification. No builder image exists, and
  Collider runs no container: package qualification is a workflow matrix of
  `container:` jobs in Debian, Fedora, and Arch images on `ubuntu-26.04`.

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

**The runner image supplies the toolchain; `collider/roles.json` names it.**
Both roles build with what GitHub's images install. The macOS role selects the
Xcode the roles file declares from those the `xcode-27` image installs; the
[research on supplying Xcode to hosted macOS runners](hosted-macos-pinned-xcode.md)
records why no plan adopts a project-supplied one. The Linux role uses the
`ubuntu-26.04` image's NDK, swift.org's pinned Swift toolchain, and the
declared Ubuntu packages, installed from the archive. A task's key names the
declared tools it reads, and a host whose tools differ keys its results by
what it has and never publishes them. A declaration change after an image
update invalidates exactly the tasks that read that tool. A developer on the
declared environment fetches protected main's products, and one on another
builds them locally under its own keys.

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
  Products link against the Ubuntu 26.04 package versions the roles file
  declares. A Linux developer whose packages differ builds their own products
  under their own keys.
- **The Mac runs no containers.** Android moves to the Linux role, and the
  Apple-container backend and the case-sensitive volume it required are
  deleted. A Mac developer builds Linux or Android on
  a Linux machine, or fetches the products.
- **Hardware evidence leaves per-commit CI** and is qualified by hand.
- **GitHub's macOS limits apply.** The declared Xcode must be one GitHub's
  images install, and an organization on the Team plan runs at most 5 macOS jobs at
  once.

## Current State

The [Go Collider rebuild](collider-go-rebuild-plan.md) carries this plan's
build and store model. `.github/workflows/ci.yml` runs protected main as
hosted role jobs: `products-linux`, `products-macos`, and
`products-linux-consumer` produce the SDK chain on their owning roles;
`tests-linux`, `sanitize-linux`, and `android` run beside the macOS producer;
and fresh read-only `products-verify` jobs on both roles fetch the whole
verified chain and `products-compare` checks that both roles derived the same
keys and digests. Every product is an OCI artifact in
`ghcr.io/nucleus-os/products`, tagged with its task key, attested by `ci.yml`
on `refs/heads/main`, and verified offline before use. No repository runner
is registered.

What the Swift Collider's phases 2 through 6 specified is replaced, not
ported: the Linux role builds in bubblewrap with the declared packages;
host Swift work and tests are keyed by the sources they compile; nothing is
forced to run every time; products are fetched by key; Android and every
Linux task left the macOS role; and the container backend, the target Swift
SDK, and the native-builder image are gone from the Go Collider. Their gates
are the rebuild's Phases 3 through 5 and its cutover. The owned M2 still holds
the `nucleus-builder` account and the `/Library/Nucleus/Builder`,
`/Library/Nucleus/Collider`, and `/Library/Nucleus/GitHubActionsRunner`
directories, and the organization keeps an empty `nucleus` runner group.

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
- Linux builds use the Clang and LLVM tools `collider/roles.json` declares,
  installed from the Ubuntu archive.

## Phases 2 through 6: superseded

The [Go Collider rebuild](collider-go-rebuild-plan.md) delivers native Linux
builds, identity for host Swift work and tests, the retirement of forced
tasks, product fetch by task identity, and hosted protected-main role jobs.
Its phase gates replace these phases' gates.

## Phase 7: Retire the Owned Machine's Builder State

No runner is registered. On the M2, delete the `nucleus-builder` account and
its directories `/Library/Nucleus/Builder`, `/Library/Nucleus/Collider`, and
`/Library/Nucleus/GitHubActionsRunner`, with any launcher, sudoers entry, and
`nucleus-build-state` group they installed, and delete the organization's
`nucleus` runner group. The repository's builder provisioning, elevation, and
machine-store code leaves with the Swift Collider at the rebuild's cutover.

Gate: no owned machine holds a runner registration, builder account,
launcher, sudoers entry, or machine store, and the organization has no
self-hosted runner group.

## Phase 8: superseded

The rebuild's cutover gate requires an unchanged protected-main sweep in
under five minutes and records each job's fixed cost.

## Phase 9: Qualify Hardware by Hand

Every lane declares the hardware it needs: a physical GPU, a DRM primary node,
Metal where Phase 1 found none hosted, or a benchmark host. `collider test`
runs such a lane on a development machine against a protected-main revision's
fetched products and records a qualification bound to their digests. Go
Collider runs the lanes today; the hardware declaration and the qualification
record land with this phase. Linux
product delivery and Windows delivery consume these records when they resume.

Physical DRM and session qualification has a single owner: Phase 3 of the
[Wayland compositor residual qualification plan](wayland-compositor-residual-qualification-plan.md#phase-3--qualify-physical-drm-behavior)
holds the procedure and the scenarios other plans register. This phase
supplies the mechanism its hand record uses.

Gate: on the Linux machine, the physical `gpu-drm` lane passes, including
`gpuDRM_externalFramesImportAndReleaseInOrder` and the DRM fixture that
composites imported GBM frames between sibling layers, against main's fetched
products, which completes the Linux gate of
[external GPU content](macos-metal-app-host-plan.md#phase-5--composite-external-gpu-content). On the M2, `collider test 'apple-gpu.*'` passes against main's macOS
products.
Both records name the products' digests.

## Phase 10: Cache Swift Compilation by Content

A task whose identity changed rebuilds from scratch, and ccache recovers that
cost only for C and C++. Swift compilation caching recovers it for Swift: each
compile job is stored in a content-addressed store (CAS) keyed by its exact
inputs, so a changed package recompiles only the jobs whose inputs changed. Like
ccache, it makes a rebuild faster and never decides whether a task is current;
task identity still does.

Status: the Swift Collider implemented this; the Go Collider does not yet.
It lands after the rebuild's cutover, in `internal/swiftbuild`'s build
environment, which every SwiftPM task already shares.

Mechanism. swift-build reads its feature flags and user defaults from the
process environment, and SwiftPM hosts swift-build in process, so the task
environment turns caching on for every SwiftPM build:
`EnableSwiftExplicitModulesByDefault`, `EnableSwiftCachingByDefault`, and
`EnableClangCachingByDefault` set to `YES` (Clang's only on macOS: its cached
compiles go through the CAS object-file backend, which writes only Mach-O),
`CompilationCachingCASPath` naming a CAS directory in the account cache, and
`CompilationCachingDiskSizeLimit` bounding it, which swift-build enforces. The
path and limit stay out of every task key, and CI persists the directory
through the Actions cache, keyed by role and toolchain. No SwiftPM or
swift-build fork is involved.

C++ interop. Before Swift 6.4.4 (swiftlang/swift `ac55e1cc48`, "Avoid spurious
`libcxxshim.modulemap will be ignored` warnings"), a cached C++-interop compile
adds the libcxxshim module map to its own Clang invocation and then warns that a
cached compile ignores module maps (`module_map_ignored`). The warning has no
diagnostic group, and every Nucleus target treats warnings as errors, so on
Xcode 27.2 (Swift 6.4.2) those compiles fail. macOS therefore leaves Swift
caching off until the declared Xcode carries Swift 6.4.4; Clang caching stays
on. Linux's swift.org 6.4.3 toolchain has no such failure.

The opening probe passed on both roles' toolchains. Xcode 27's toolchain and
swift.org 6.4.3's Ubuntu 26.04 toolchain both declare `compilation-caching` in
`share/swift/features.json`. A Swift file importing a C++ module (`std::vector`)
under `-cxx-interoperability-mode=default`, built by the driver with
`-explicit-module-build -cache-compile-job` and the built-in CAS, missed on the
first build and hit on the second from an empty build directory at the same
path, on macOS arm64 and on swift.org 6.4.3 x86_64 Linux. The cache key
includes the module cache and output paths, so builds keep stable paths, as
Collider's placement already does.

Evidence from the Swift Collider: its own two package test tasks, rebuilt
from empty build trees with a warm cache, took 33.9 s and 17.6 s against 2 min
2 s and 1 min 17 s cold, test execution included.

Gate: on each role in CI, a part whose Swift package tasks re-execute with a
restored cache compiles its non-C++-interop targets from the cache, as counted
from the build log; a clean store produces identical products with and without
the cache.

## Explicit Non-Goals

- Do not run any CI job on a self-hosted runner, including a hardware lane.
- Do not keep a persistent workspace, incremental build tree, or machine store
  for CI, or let the Actions cache decide whether a task is current.
- Do not run containers on macOS, or build in a container on Linux.
- Do not supply an Xcode, a builder image, or a package snapshot the runner
  image or the Ubuntu archive does not provide.
- Do not let a pull request address a larger runner or write the product store.
