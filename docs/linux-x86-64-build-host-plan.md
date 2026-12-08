# Linux x86_64 Build Host Plan

Status: active. Phases 1 through 3 are complete; Phase 4 is in progress. Phase 6 is
superseded by the [hosted CI plan](hosted-ci-plan.md).

## Invariant

Nucleus targets macOS on Apple silicon and Linux on x86_64. Collider has two
build roles, macOS arm64 and Linux x86_64, and each does everything it can on
its own architecture. The Linux x86_64 role builds the Linux graph with the
host's own x86_64 tools, runs every Linux test lane, release gate, and package
qualifier, and builds Android with the official `linux-x86_64` NDK. No role
builds for an architecture it does not run as its host, so a build tool -- a
Swift macro, a package plugin, a code generator -- always builds for the
machine that executes it. Linux arm64 is not a supported target. macOS runs no
containers.

Windows is not a Linux task: the
[Windows Vulkan app host plan](windows-vulkan-app-host-plan.md) builds it
natively on its own Windows role.

The Linux role runs in two places with one implementation:

- in protected-main CI, on GitHub-hosted `ubuntu-26.04` runners under the
  [hosted CI plan](hosted-ci-plan.md);
- on the developer's own x86_64 Linux machine, from an ordinary clone and the
  account's own store, as any contributor works.

Neither drives the other: there is no remote execution, source upload, or
build delegation. The two share finished, attested products through the
product store, never build state.

**The host is the build environment.** No builder image exists. Every build
action runs in a bubblewrap sandbox over the host's own root, mounted
read-only:

- the checkout at `/nucleus/workspace` and the store at `/nucleus/cache`, as
  placement independence requires;
- the action's declared outputs and workspaces writable, and nothing else;
- no network, so host acquisition still completes every download before a
  build starts;
- no credentials.

The toolchain, the Ubuntu packages, and the Android NDK are the host's. On a
hosted runner they are GitHub's `ubuntu-26.04` image plus the declared
packages setup installs from the Ubuntu archive; on a developer's machine they
are that machine's. Protected main's products therefore link against Ubuntu
26.04, the build and link baseline, and follow the image's weekly updates.

**Identity names the environment a task reads.** A Linux task's identity
includes:

- the Ubuntu release;
- the versions of the toolchain every build uses: Swift, Clang, GCC, binutils,
  CMake, Ninja, and Meson;
- the versions of the declared packages its recipe reads;
- for Android, the NDK revision and the Swift Android artifact bundle.

An image update therefore invalidates exactly the tasks whose tools or
packages changed.

**Two Ubuntu releases build the graph.** Protected main builds and tests on the
runner's Ubuntu 26.04 LTS, the link baseline every delivered product carries.
The developer's machine runs the newest Ubuntu release, today 26.10, and builds
and tests the same graph there with its own products, never fetching protected
main's Linux ones. Together they confirm that the source builds and passes on
the two most recent Ubuntu releases, not only the one CI runs. The newest
release's evidence comes from development runs and is not a per-revision gate.
Each new interim release moves the developer's machine forward. The runner stays
on the LTS image GitHub ships. The runtime matrix of the
[portability plan](linux-distribution-portability-plan.md#phase-6-qualify-one-artifact-across-distributions)
separately runs protected main's 26.04-built artifact on the newest release.

Collider runs no container on Linux. Package qualification installs the
native packages into Debian, Fedora, and Arch images as workflow `container:`
jobs on hosted `ubuntu-26.04` runners, pinned by digest; it checks what ships,
not code under development, so it runs in CI alone.

## Hardware

The developer's Linux machine is also a desktop, and it is the hardware for
by-hand qualification of the Linux GPU and DRM lanes. A lane run there opens
the render node of the GPU that drives the desktop, which needs no DRM master
and coexists with the desktop session. Tests that need a primary node to drive
KMS outputs run from a user-started DRM session. The machine's other GPU is
reserved for the user's own workloads; no build or lane opens it.

## Current State

Collider runs only on macOS arm64:

- setup and host-environment resolution reject Linux before submodule,
  toolchain, workspace, or repository-controlled execution;
- `ColliderCLI` installs `AppleContainerRuntimeBackend` only on macOS;
- the planner places tasks through the macOS arm64 role's executors, and no
  backend yet provides the Linux x86_64 role's native executor;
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

Status: complete. `BuildRole` names the two roles, and `BuildExecutorContext`
carries a role's executors: each one's execution platform, backend, and
executable architectures. The macOS arm64 role offers native macOS and the
Apple-container Linux arm64 guest, which runs x86_64 tools under Rosetta. The
Linux x86_64 role offers native Linux x86_64. Planning places every task
through the context of the host's role. A task its role cannot execute fails
by naming the role that executes it, and a host that plays no role fails
before planning. Native SDK locations and Doctor read the role's Linux
executor instead of the host architecture.

A persistent-workspace declaration carries its identity, capacity, retention,
and residency. EXT4 and the 64 MiB writeback journal are the Apple-container
backend's policy, so they left the Swift build context's identity too.

Gate evidence: both Collider host suites pass, including a placement test of
each role. A builder dry run of `verify all` keeps every artifact target and
re-executes, from this change, only the Linux arm64 SwiftPM build and the tests
that read it. Directory-backed workspaces have no consumer before the Linux
sandbox, so they land with it in Phase 4. The recipes' Linux arm64 container
executions leave with containers in Phases 5 and 7.

## Phase 4: Implement the Linux Sandbox and Setup

Status: active. The sandbox, the image layout, the host-environment record,
setup, and the doctor's checks are implemented; the gate runs next on the
hosted runner.

The Linux role's executor is bubblewrap over the host. Every command a native
Linux action runs sees the host's `/usr`, `/etc`, and `/opt` read-only over a
fresh root, a private `/tmp`, `/dev`, and `/proc`, and exactly the paths its
effects declare: read effects read-only, every other effect writable. It
unshares every namespace, the network included unless the action declares
network access, and runs as the invoking user with no added capability.
Cancellation and log capture are Collider's ordinary process execution.
Persistent workspaces are directories in the store, one per workspace
identity. A runtime with no sandbox refuses native Linux actions. The Linux
role has no OCI backend.

Recipes describe Linux work as container executions against the builder
image's layout, and on this role they run unchanged in the sandbox. The
host's `/opt` is hidden; the image layout is rebuilt from host parts instead:
the host's Swift at `/opt/swift`, the pinned Node and Bun under `/opt`, the
Android NDK at `/opt/android-ndk-r30`, the checkout's `entrypoint.sh` at
`/opt/nucleus-build/bin/nucleus-build`, and the image's environment beneath
each execution's own. Input mounts bind read-only at their container targets,
exports and workspaces writable. Recipes name the role's Linux platform,
builder target, and builder triple, so the macOS role keeps its identities.

In place of the builder image, the role records its host environment: the
Ubuntu release, the Swift frontend's digest, the NDK's `source.properties`
digest, and the installed version of every package
`tools/linux-packages.txt` declares. The record re-runs every time and its
digest is the image ID, so a changed package or toolchain changes every
dependent identity.

Setup on Linux requires Ubuntu x86_64, initializes absent submodules,
installs the packages `tools/linux-packages.txt` declares (bubblewrap among
them) and swift.org's pinned Swift 6.4 where the host has none, builds
Collider, and installs the launcher. The store lives in the account's XDG
base directories. Host tools carry linux-x86_64 builds keyed by role. On this
role `collider doctor` checks Swift 6.4, the SwiftPM driver, the declared
packages, and that bubblewrap creates the sandbox's namespaces. Every account
develops through that setup, and a hosted runner runs the same setup.

Gate:

- A fresh Ubuntu 26.10 installation and a hosted `ubuntu-26.04` runner
  complete setup and `collider doctor` from an ordinary account.
- A sandboxed command writes only what it declares and reaches no network.
- Both Collider packages' tests pass on the hosted runner.
- `collider verify all --dry-run` plans the Linux graph on the hosted runner.

## Phase 5: Build the Linux Graph Natively

On the Linux role, with the host's x86_64 tools in the sandbox, build and run:

- the overlay driver and the Swift build;
- the `render`, `rn`, and `wayland` native SDKs, and CEF;
- every Linux test lane and the release gates;
- the Linux runtime and its Debian package cohort;
- `collider run` development generations.

Builds compile natively against the host's Ubuntu root with no target Swift
SDK and no assembled sysroot, exactly as a consumer's stock `swift build`
does. Every Linux task's identity names the environment it reads, as the
invariant states.

The planner places each Linux task on the Linux role and rejects macOS
requests there, naming the macOS role that owns them. Until Phase 7, the
macOS role's arm64 Linux lanes keep running too.

Gate:

- From a fresh clone on the developer's Ubuntu 26.10 machine, `collider verify
  all --role linux-x86_64` completes, including `gpu-headless` on lavapipe, and
  compiles no Linux task against a target Swift SDK.
- The same command completes on a hosted `ubuntu-26.04` runner.
- Changing the version of one declared package invalidates exactly the tasks
  that declare it.
- Run by hand on that machine's GPU, `gpu-drm` passes:
  `gpuDRM_externalFramesImportAndReleaseInOrder`, and the DRM fixture that
  composites imported GBM frames between sibling layers. That completes the
  Linux gate of
  [external GPU content](macos-metal-app-host-plan.md#phase-5--composite-external-gpu-content).
- The cold build is measured and recorded here.

## Phase 6: Run Protected-Main CI on Both Hosts

Status: superseded by Phase 6 of the [hosted CI plan](hosted-ci-plan.md). The
Linux role's protected-main job runs on hosted runners and publishes its
products to the product store; no owned Linux machine runs CI.

## Phase 7: Retire Linux and Containers on macOS

Lands as part of Phase 4 of the hosted CI plan.

Delete every Linux task, toolset, lane, and package cohort from the macOS
role:

- the Linux arm64 build and the x86_64 cross-build;
- the Linux arm64 sysroot and native SDKs;
- the arm64 Linux Swift target SDK triple.

Android moves to the Linux role: Skia for Android and the Android Swift build
run in the sandbox with the host's official `linux-x86_64` NDK and swift.org's
Android artifact bundle for the host's Swift version, which only Android tasks
fetch. With no Linux build
left that cross-compiles, delete the assembled Swift target SDK: its recipe,
its sysroot assembly, its pinned per-architecture toolchain and Ubuntu package
inputs, the macOS host toolchain package, and its retained generations. With no
container task left on macOS, delete:

- the Apple-container backend and the `ColliderAppleContainer` module;
- the native-builder image, its Containerfiles, its apt resolver, and its
  pinned package and archive inputs;
- Rosetta foreign-executable support.

With every Linux and Android compilation reading a Linux file system, delete
`-Wno-nonportable-include-path` from the native SDK compiler configuration, so
a misspelled include fails every platform's compilation.

The SDK publishes Linux artifact bundles for x86_64 alone, and
`check-samples-linux` runs on x86_64 alone.

With no Linux build compiling a host tool for a foreign architecture, return
to the upstream SwiftBuild:

- return `swift-sdk/source/swift-build` to upstream `swiftlang/swift-build` at
  the pinned release;
- repin the SwiftPM fork's SwiftBuild dependency to it;
- delete the SwiftPM fork's "Keep cross-build flags off host tools" commit;
- delete `nucleus-os/swift-build`;
- update [the build input currency plan](build-input-currency-plan.md) so its
  release rebases name only the forks that remain.

Gate:

- Protected-main verification passes with upstream SwiftBuild.
- The macOS role plans no container task.
- No store holds a Swift target SDK generation.
- The Android build passes on the Linux role.
- The sweep passes without `-Wno-nonportable-include-path`.
- The published SDK carries no Linux arm64 artifact.

## Phase 8: Complete the Platform Contract

Lands as part of Phase 5 of the hosted CI plan.

Regenerate the Collider skill, update the documentation inventory, and revise
the Collider architecture and storage documents to the two build roles. Delete
the unsupported-Linux-host diagnostics and every platform constant and
integration switch the phases above replaced.

Gate: CLI grammar, Doctor, setup, task planning, storage ownership, the
generated skill, workflows, and the architecture documents describe the same
two build roles, and no cross-build or Apple-container path remains.

## Explicit Non-Goals

- Do not build Linux arm64, or run any architecture through emulation.
- Do not drive one machine's builds or tests from another.
- Do not share, synchronize, network-mount, or restore build state between
  machines; only attested products cross.
- Do not add an action cache, remote execution, or a remote worker.
- Do not run containers on macOS, or build in a container on Linux.
- Do not pin a builder image or a package snapshot; the host's release and
  versions are the environment, named in identity.
- Do not make the developer's Ubuntu release the runtime or link baseline of a
  Nucleus product; Ubuntu 26.04 LTS is.
