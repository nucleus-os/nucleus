# Linux x86_64 Build Host Plan

Status: active. Phases 1 and 2 are complete; Phase 3 is next.

## Invariant

Nucleus targets macOS on Apple silicon and Linux on x86_64, and builds on two
trusted hosts, each doing everything it can on its own architecture. The M2
Ultra owns macOS and Android, assembles the release, and alone signs and
publishes. An x86_64 Ubuntu machine owns Linux: it builds the Linux graph in
x86_64 containers with x86_64 tools, runs every Linux test lane, release gate,
and package qualifier, and runs the GPU lanes on its own hardware. No host
builds Linux for an architecture it does not run, so a build tool -- a Swift
macro, a package plugin, a code generator -- always builds for the machine that
executes it. Linux arm64 is not a supported target.

When the [Windows Vulkan app host plan](windows-vulkan-app-host-plan.md)
activates, the Linux host also builds Windows x86_64 by cross-compiling in the
same containers.

Each host develops what it builds. Linux work is edited, built, tested, and run
in the developer's own clone and store on the Linux host; macOS and Android work
on the M2. On both hosts the developer works as a contributor does, and CI is a
separate tenant, under the
[CI and development separation plan](ci-and-development-separation-plan.md). Neither
host drives the other: there is no remote execution, source upload, or build
delegation between them, and work that spans both reconciles in protected-main
CI.

Protected-main CI runs on both hosts at once. Each host's runner executes
`collider verify all`, which plans exactly the tasks its host role owns, so
the two sweeps share no task and run in parallel. The Linux sweep hands its
finished products to the M2 as an immutable product bundle; the M2 verifies
every digest and the bundle's provenance before the release consumes it. A
revision is verified when both sweeps pass.

The hosts share finished, verified products, never build state. Each store owns
its SwiftPM and SwiftBuild databases, Ninja and CMake trees, compiler caches,
persistent workspaces, and Collider task state, and neither ever reads,
copies, or mounts the other's. The hosts build disjoint target sets, so there
is no cross-host action cache: no compile action on one host ever has a twin
on the other. The M2 keeps its Apple-container backend only for the Android
native builds, which run in its arm64 builder image.

The Linux host's containers are distribution-independent. Ubuntu 26.10 on the
machine supplies Collider's prerequisites and rootless Podman; the x86_64
native-builder image, from the same pinned Ubuntu 26.04 snapshot as the arm64
image, is the build and link baseline. Containers run offline with no
credentials, exactly as Apple containers do on the M2.

## Host Roles and Trust

Each host has a `nucleus-builder` account that owns its runner, container
service, checkout, and store, and that no other account can read or enter. The Linux builder has no signing,
GitHub Release, R2, or package publication identity; those stay on the M2.
Its runner accepts the same protected-main events the M2's runner accepts and
nothing else.

The Linux machine is also a desktop. The account boundary keeps the builder
from the developer's files and credentials; it does not contain a kernel or
driver escape, the same residual risk the M2 accepts. Every CI GPU lane opens
the render node of the GPU that drives the desktop, which needs no DRM master
and coexists with the desktop session. The host's other GPU is reserved for the
user's own workloads; no build or lane opens it. Tests that need a primary node to drive KMS outputs stay out of CI and
are qualified by hand on the same machine.

Protected-main verification needs the Linux host online. While it is off, the
Linux sweep waits in GitHub's queue and the revision stays unverified; the
M2's sweep and the M2-only publication steps that do not consume x86_64
products proceed.

## Current State

Collider runs only on macOS arm64:

- setup and host-environment resolution reject Linux before submodule,
  toolchain, workspace, or repository-controlled execution;
- `ColliderCLI` installs `AppleContainerRuntimeBackend` only on macOS;
- the planner accepts OCI execution only on an arm64 macOS runner;
- Doctor includes macOS-only Swift SDK prerequisites; and
- build recipes and `SwiftPMOCIExecution` assume an arm64 Linux guest.

The M2 builds Linux natively for arm64 and cross-compiles x86_64 in its arm64
guest; the Linux release gates, the runtime lane, and both package cohorts run
there. Swift build
tools in that graph build for the arm64 host: the x86_64 build tree of
2026-12-07 holds a `Release-linux-aarch64` product directory with swift-syntax
and `BinaryParsingMacros`, the macro of `apple/swift-binary-parsing` 0.0.4,
which `NucleusCompositorPolicy`, `NucleusCompositorRendererLinux`, and
`NucleusCompositorWaylandRuntime` use. Upstream SwiftBuild resolves such a host
tool against the x86_64 destination; the `nucleus-os/swift-build` fork's 34
commits keep it on the host SDK, and the `nucleus-os/swift-package-manager`
fork's "Keep cross-build flags off host tools" commit keeps x86_64 flags off
it. Upstream `main` and `release/6.4.4` carry neither.

The cross-build also costs the M2's sweep its x86_64 sysroot, Skia, Hermes,
and React Native C++ builds, about seven minutes of run 47825541951, and its
one container lane serializes them behind the arm64 work: in that run exactly
one task ran for 31.4 of the sweep's 38.8 minutes.

Collider already has the foundations the Linux host needs: runner, execution,
and artifact platforms are distinct; task and product identities canonicalize
placement roots; the product store validates immutable manifests, payloads,
archives, and provenance on their own; architecture-specific persistent
workspaces and compiler caches are explicit; and host-owned downloads are
content-addressed while containers run offline.

Persistent-workspace declarations expose Apple Container's EXT4 capacity and
journal policy as portable executor requirements; the Linux backend cannot
land cleanly until those move behind backend policy.

## Phase 1: Make Current Platform Claims Truthful

Status: complete.

`tools/host-env.sh`, `tools/collider-launcher.sh`, and `collider-setup.sh` expose
only the supported macOS host path. Setup rejects Linux before it can initialize
source or execute repository setup. Unsupported Linux workflow jobs are absent.
Current setup and architecture documents distinguish macOS host execution from
Linux target artifacts.

Gate evidence: shell syntax validation passes; mocked Linux setup and host-
environment invocations return the unsupported-host diagnostic; workflow
inspection finds no Linux runner, Collider setup, build, or test step; and the
generated Collider skill makes no supported Linux-host claim.

## Phase 2: Model Executable Architecture Per Action

Status: complete.

Guest platform, produced artifact target, and executable architecture are
independent. Actions declare exact foreign executables, and Apple Container
enables Rosetta only when a declaration cannot run natively.

Gate evidence: the dual-architecture native/package graph succeeded in run
`2026-08-16T16-22-13.643Z-8454`; Collider tests assert empty executable
requirements for pure cross-build and artifact actions.

## Phase 3: Make Execution and Workspace Contracts Backend-Neutral

Replace the scattered `.linuxARM64OCI` and `.macOSARM64Native` constants with
a typed build-executor context carrying runner platform, guest platform,
executable architectures, and backend capabilities. Recipes keep declaring
artifact targets on their own.

Remove filesystem type and journal mode from portable persistent-workspace
identity, keeping logical owner, artifact target, role, retention, and storage
budget. Apple Container keeps sparse EXT4 volumes as backend policy; the Linux
backend uses Collider-owned directories in the builder's build store. Both
report allocated size and apply the budget as a diagnostic and pruning
threshold.

Gate: the M2 graph keeps its artifact targets and warm state, and the workspace
tests pass against directory-backed storage.

## Phase 4: Implement the Rootless Linux Backend and Builder Role

Implement `OCIRuntimeBackend` over rootless Podman: image inspection and build,
offline execution, cancellation, logs, isolated network state, bind mounts,
directory-backed persistent workspaces, disk reporting, and declared pruning,
with no second task graph or shell orchestration layer. Containers get no
network, drop every capability, cannot acquire privilege, have bounded
processes and writable mounts, see source and acquired inputs read-only, and
receive no Podman socket or credential.

Replace operating-system-driven host augmentation with explicit host roles:
the macOS builder and the Linux x86_64 builder. Setup on Linux installs Podman,
the official x86_64 Swift 6.4 toolchain, Java, Bun, Git, and the downloader
prerequisites, creates the invoking account's store in its XDG base
directories, and installs no Nucleus product. Every account, the developer's
included, develops through that setup and runs `collider` in-process against
its own store and its own rootless Podman storage, as the
[CI and development separation plan](ci-and-development-separation-plan.md)
requires. Commissioning the Linux CI tenant creates the `nucleus-builder`
account, runs the same setup as that account, and adds only the runner and its
supervision. The builder's systemd user slice carries a reduced CPU and I/O
weight, and its store declares the cores and memory it admits against, so a
sweep leaves the developer interactive headroom.

Gate: a fresh Ubuntu 26.10 installation completes setup and `collider doctor`
from an ordinary account; the backend's lifecycle and cancellation tests pass
without sudo, privileged containers, loop devices, container networking, leaked
processes, or leaked workspaces; two accounts run container work concurrently,
and neither can list, attach, or remove the other's images, containers, or
storage; and the builder cannot read the developer's checkout or store.

## Phase 5: Build the Linux Graph Natively

Add the x86_64 native-builder image from the arm64 image's pinned Ubuntu 26.04
snapshot, with no foreign-architecture layer; the Linux builder builds it
locally from host-acquired inputs with exact digests. The overlay driver, the
Swift build, the Linux Swift target SDK's x86_64 runtime, the `render`, `rn`,
and `wayland` native SDKs, CEF, every Linux test lane, the release gates, the
Linux runtime and its Debian package cohort, and `collider run` development
generations build and run there with x86_64 tools. The planner places each
Linux task on the Linux builder role and rejects macOS and Android requests
there, naming the M2 lane that owns them. Until Phase 7, the M2's arm64 Linux
lanes keep running too.

Gate: from a fresh checkout with the M2 offline, the Linux builder completes
`collider verify all` for its role, including `gpu-headless` and `gpu-drm` on
its GPU: `gpuDRM_externalFramesImportAndReleaseInOrder` and the DRM fixture
that composites imported GBM frames between sibling layers pass, which
completes the Linux gate of
[external GPU content](macos-metal-app-host-plan.md#phase-5--composite-external-gpu-content).
The cold build is measured and recorded here.

## Phase 6: Run Protected-Main CI on Both Hosts

Register a self-hosted runner for the Linux builder under the
[protected-main runner contract](github-actions-self-hosted-runner-plan.md).
The workflow's `verify` becomes two jobs that run in parallel, one per host,
each running `collider verify all` for its role. The Linux job uploads its
product bundle -- manifests, payload digests, and provenance naming the Linux
builder and revision -- as a workflow artifact. The M2 imports it into its
product store, which rejects any digest, revision, or provenance mismatch, and
the SDK release and publication consume the x86_64 products from there.

Gate: a protected-main push runs both sweeps concurrently; publication
assembles the SDK from the M2's products and the imported x86_64 products; a
tampered bundle fails import; and the run's wall time is recorded against run
47825541951.

## Phase 7: Retire Linux on the M2 and Linux arm64

Delete every Linux task, toolset, lane, and package cohort from the M2's role:
the Linux arm64 build and the x86_64 cross-build, the Linux arm64 sysroot and
native SDKs, and the arm64 Linux Swift target SDK triple. The M2's arm64
builder image keeps only what the Android native builds use. The SDK publishes
Linux artifact bundles for x86_64 alone, and `check-samples-linux` runs on
x86_64 alone.

With no Linux build compiling a host tool for a foreign architecture, return
`swift-sdk/source/swift-build` to upstream `swiftlang/swift-build` at the
pinned release, repin the SwiftPM fork's SwiftBuild dependency to it, delete
the SwiftPM fork's "Keep cross-build flags off host tools" commit, and delete
`nucleus-os/swift-build`. Update
[the build input currency plan](build-input-currency-plan.md) so its release
rebases name only the forks that remain.

Gate: protected-main verification passes on both hosts with upstream
SwiftBuild, the M2's sweep plans no Linux task, and the published SDK carries
no Linux arm64 artifact.

## Phase 8: Complete the Platform Contract

Regenerate the Collider skill, update the documentation inventory, and revise
the Collider architecture, runner, storage, and security documents to the two
builder roles. Delete the unsupported-Linux-host diagnostics and every
platform constant and integration switch the phases above replaced. Document
Linux host loss, runner re-registration, and builder-store recovery beside the
M2's.

Gate: CLI grammar, Doctor, setup, task planning, storage ownership, the
generated skill, workflows, and the architecture documents describe the same
two-host matrix, and no cross-build or single-host path remains.

## Explicit Non-Goals

- Do not move signing, release assembly, or publication off the M2.
- Do not build Linux arm64, or run any architecture through emulation on
  either host.
- Do not drive one host's builds or tests from the other.
- Do not share, synchronize, network-mount, or restore build state between
  hosts; only verified product bundles cross.
- Do not add a cross-host action cache, remote execution, or a remote worker.
- Do not make the Linux host's Ubuntu release the runtime or link baseline of a
  Nucleus product; Ubuntu 26.04 LTS is.
