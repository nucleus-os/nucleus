# Linux x86_64 Build Host Plan

Status: active. Phases 1 and 2 are complete; Phase 3 is next. Phase 6 is
superseded by the [hosted CI plan](hosted-ci-plan.md).

## Invariant

Nucleus targets macOS on Apple silicon and Linux on x86_64. Collider has two
build roles, macOS arm64 and Linux x86_64, and each does everything it can on
its own architecture. The Linux x86_64 role builds the Linux graph in x86_64
containers with x86_64 tools, runs every Linux test lane, release gate, and
package qualifier, and builds Android with the official `linux-x86_64` NDK.
No role builds for an architecture it does not run as its host, so a build tool
-- a Swift macro, a package plugin, a code generator -- always builds for the
machine that executes it. Linux arm64 is not a supported target. macOS runs no
containers.

When the [Windows Vulkan app host plan](windows-vulkan-app-host-plan.md)
activates, the Linux role also builds Windows x86_64 by cross-compiling in the
same containers.

The Linux role runs in two places with one implementation:

- in protected-main CI, on GitHub-hosted `ubuntu-26.04` runners under the
  [hosted CI plan](hosted-ci-plan.md);
- on the developer's own x86_64 Linux machine, from an ordinary clone and the
  account's own store, as any contributor works.

Neither drives the other: there is no remote execution, source upload, or
build delegation. The two share finished, attested products through the
product store, never build state.

The Linux role's containers are distribution-independent. The machine
supplies Collider's prerequisites and rootless Podman. The x86_64
native-builder image, from a pinned Ubuntu 26.04 snapshot, is the build and
link baseline. Containers run offline with no credentials.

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
budget. Apple Container keeps sparse EXT4 volumes as backend policy until
Phase 7 deletes it; the Linux backend uses Collider-owned directories in the
store. Both report allocated size and apply the budget as a diagnostic and
pruning threshold.

Gate: the M2 graph keeps its artifact targets and warm state, and the workspace
tests pass against directory-backed storage.

## Phase 4: Implement the Rootless Linux Backend

Implement `OCIRuntimeBackend` over rootless Podman: image inspection and build,
offline execution, cancellation, logs, isolated network state, bind mounts,
directory-backed persistent workspaces, disk reporting, and declared pruning,
with no second task graph or shell orchestration layer. Containers get no
network, drop every capability, cannot acquire privilege, have bounded
processes and writable mounts, see source and acquired inputs read-only, and
receive no Podman socket or credential.

Replace operating-system-driven host augmentation with the two explicit build
roles: macOS arm64 and Linux x86_64. Setup on Linux installs Podman,
the official x86_64 Swift 6.4 toolchain, Java, Bun, Git, and the downloader
prerequisites, creates the invoking account's store in its XDG base
directories, and installs no Nucleus product. Every account develops through that setup and runs `collider` in-process
against its own store and its own rootless Podman storage. A hosted runner
runs the same setup.

Gate: a fresh Ubuntu 26.10 installation and a hosted `ubuntu-26.04` runner
complete setup and `collider doctor` from an ordinary account, and the
backend's lifecycle and cancellation tests pass on both without sudo,
privileged containers, loop devices, container networking, leaked processes,
or leaked workspaces.

## Phase 5: Build the Linux Graph Natively

Add the x86_64 native-builder image from a pinned Ubuntu 26.04 snapshot, with
no foreign-architecture layer, built from host-acquired inputs with exact
digests. On the Linux role, with x86_64 tools, build and run:

- the overlay driver, the Swift build, and the Linux Swift target SDK's x86_64
  runtime;
- the `render`, `rn`, and `wayland` native SDKs, and CEF;
- every Linux test lane and the release gates;
- the Linux runtime and its Debian package cohort;
- `collider run` development generations.

The planner places each Linux task on the Linux role and rejects macOS
requests there, naming the macOS role that owns them. Until Phase 7, the
macOS role's arm64 Linux lanes keep running too.

Gate: from a fresh clone on the developer's Linux machine, `collider verify
all --role linux-x86_64` completes, including `gpu-headless` on lavapipe.
Run by hand on that machine's GPU, `gpu-drm` passes:
`gpuDRM_externalFramesImportAndReleaseInOrder`, and the DRM fixture that
composites imported GBM frames between sibling layers. That completes the
Linux gate of
[external GPU content](macos-metal-app-host-plan.md#phase-5--composite-external-gpu-content).
The cold build is measured and recorded here.

## Phase 6: Run Protected-Main CI on Both Hosts

Status: superseded by Phase 4 of the [hosted CI plan](hosted-ci-plan.md). The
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
run in the x86_64 builder image, with the official `linux-x86_64` NDK and
swift.org's Android Swift SDK. With no container task left on macOS, delete:

- the Apple-container backend and the `ColliderAppleContainer` module;
- the arm64 builder image;
- Rosetta foreign-executable support.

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
- The Android build passes on the Linux role.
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
- Do not run containers on macOS.
- Do not make the developer's Ubuntu release the runtime or link baseline of a
  Nucleus product; Ubuntu 26.04 LTS is.
