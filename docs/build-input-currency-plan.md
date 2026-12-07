# Build input currency

Status: active. Phase 18 (React Native 0.89) is complete; Phase 19 (Swift
6.4.4) is deferred until that release ships. Phase 14 is superseded by the
[Skia and CEF upstream convergence plan](skia-and-cef-upstream-convergence-plan.md), which owns the Chromium, CEF, and core Skia moves.

## Invariant

Every third-party input the Nucleus build consumes is acquired from an immutable
location, is pinned at a revision the build actually compiles or links, and
tracks upstream at a version chosen deliberately rather than by drift. Three
conditions are defects independent of whether the current build succeeds: an
acquisition URL whose content can be withdrawn upstream, a pinned revision that
no task builds, and a recorded resolution that differs from the one the
supported build path produces.

## Established state

The following inputs are current against upstream and move only with the
contract that pins them.

- The five React Native C++ submodules: folly `2024.11.18.00`, glog `0.3.5`,
  fmt `12.1.0`, double-conversion `1.1.6`, fast_float `8.0.0`. These match both
  React Native 0.87's and 0.88's `gradle/libs.versions.toml` exactly and follow
  React Native.
- Wayland at `1.26.0` and Apple container at `1.7.1`.

## Currency sweep inventory (2026-12-05)

An inventory against upstream found the closure three to six months behind.
Ubuntu 26.10 (`stonking`, released 2026-10-15) is the target distribution.
Phases 10 through 17 move every input to its latest release in that order,
except the deferred Phase 14. Each phase lands and passes protected-main
verification before the next begins, because later phases build on the image
and toolchain earlier ones produce.

| Input | Pinned | Latest |
|---|---|---|
| Ubuntu base, apt snapshot | 26.04, 2026-08-29 | 26.10 |
| Swift closure, swift-syntax | 6.4.x snapshot 2026-08-26 | 6.4.3-RELEASE |
| Chromium, CEF | 152.0.7977.54 | 158.0.8127.107 |
| Skia (core) | M160 upstream `8545bf8ac9`, unmodified | M160 |
| React Native, Hermes, React | 0.87.1, 250829098.0.17, 19.2.8 | 0.88.1, 260318099.0.5, 19.3.1 |
| CMake, Android NDK, Node, Bun | 3.30.2, r30-beta3, 26.8.1, 1.3.14/1.4.0 | 4.5.1, r30, 26.14.0, 1.4.5 |
| GitHub Actions runner, upload-artifact | 2.337.0, v7.0.1 | 2.338.2, v7.0.2 |

## Phase 1: Immutable target SDK package acquisition

`swift-sdk/target-sdk-inputs.json` acquires 16 runtime and 88 SDK Ubuntu
packages per architecture from live `ports.ubuntu.com` and `archive.ubuntu.com`
pool paths. The recorded SHA256 for each package establishes integrity but not
availability: a pool path holds exactly the current version of a package and
loses the file when a new one publishes. Several pinned packages carry
stable-release-update suffixes, `libgbm-dev_26.0.8-1ubuntu0.3` among them, and
those are the ones certain to be superseded. The failure is a cold-rebuild 404
on an input whose replacement is a different version than the one every recorded
hash and every dependent task identity describes.

`collider/images/native-builder/native-builder-inputs.json` already demonstrates
the correct shape by acquiring its packages from `snapshot.ubuntu.com` under an
explicit timestamp.

The risk is no longer hypothetical. Of the 208 pinned packages,
`libssl3t64_3.5.5-1ubuntu3.3` for both architectures already returns 404 on the
live pool: the security update that superseded it removed the file. A cold
rebuild of the target SDK cannot currently succeed, and the build works only
because the builder still holds those two packages in its download cache.

Achieved state: every Ubuntu package URL in `target-sdk-inputs.json` resolves
through a `snapshot.ubuntu.com` timestamp, and the timestamp is a declared input
rather than a string repeated across 208 URLs. Package versions and hashes do
not change in this phase; only the host each is fetched from changes.

The URL rewrite is done, against snapshot `20260825T000000Z`, which is the
newest timestamp holding every pinned version: all 208 resolve there, and a
sample spanning both architectures and both package lists hashes byte-identical
to the recorded pins, including the openssl package no longer obtainable from
the live pool. Both architectures now resolve from one `snapshot.ubuntu.com`
path, so the split between `ports.ubuntu.com` and `archive.ubuntu.com` is gone.

The timestamp is now one declared field. `ubuntuSnapshot` sits beside the Swift
snapshot, matching the name the builder image inputs already use, and each
package states only its pool-relative path. Which archive this SDK is built from
was 208 decisions that could disagree; it is one. That is the drift Phase 2 has
to undo in the builder image, which installs from two snapshots at once, and it
is no longer expressible here.

Resolution is unchanged by the restructure, and the graph states so rather than
the reasoning: all 208 download tasks plan clean, which they can only do if
every resolved URL and hash is what it was. The assembly, validation, and
publication tasks do move, because they name the inputs file itself and its
bytes changed. That is one re-assembly of an SDK whose contents are identical,
and it is the cost of the restructure rather than a change in what is built.

Gate: `collider build swift-sdk --rebuild` produces both Linux target
architectures from the snapshot host, and the resulting SDK artifact hashes
match the ones the pool-fetched inputs produced. Outstanding: the rebuild is a
deliberate forced production and has not been run.

## Phase 2: Builder image input currency

`native-builder-inputs.json` declares `ubuntuSnapshot` as `20260829T000000Z` for
its apt suites while pinning the libxml2 and libicu74 package URLs at
`20260730T000000Z`. One image is assembled from two Ubuntu snapshots. The same
file pins Node 26.6.0, Bun 1.3.14, and Android NDK r30-beta2, against upstream
26.8.1, 1.4.0, and r30-beta3.

Both corrections land together because each rebuilds the heavyweight builder
image, and the image is the input whose identity the largest number of
downstream tasks carry.

One snapshot now governs every package the image installs. The two `.deb`
archives were fetched through the older view for a reason worth stating: they
are Ubuntu 24.04-era packages, deliberately older than the resolute base,
because the Swift toolchain tarball the image installs is built for 24.04 and
links `libxml2` 2.9 and `libicu74`. Unifying the timestamp does not change which
versions are installed and cannot: a snapshot is a view over one pool, both
files resolve at either timestamp, and both hash byte-identical across the two.
What it removes is the second view, not a second version.

Node moves 26.6.0 to 26.8.1 and Bun 1.3.14 to 1.4.0, each verified against the
publisher's own checksum file and then against the downloaded bytes. Both the
inputs file and the Containerfile carry the version and hash, so both change
together; the Containerfile's version assertion is what makes a mismatch fail
the image build rather than ship.

The NDK is pinned twice, which the plan did not record.
`native-builder-inputs.json` names the archive the image unpacks and
`core/android/gradle/libs.versions.toml` names the SDK component Gradle resolves
on the host; r30-beta3 is `30.0.16138531` against beta2's `30.0.15729638`, so
moving one alone leaves the container toolchain and the Gradle toolchain on
different NDKs. Nothing in the graph provisions the host component -- it is an
out-of-graph prerequisite under the builder-owned Android SDK root, installed
with `sdkmanager` on the beta channel, and planning fails outright on a version
absent from it. Both pins moved together once it was installed.

Status: complete. Achieved state: one Ubuntu snapshot timestamp governs every
package the builder image installs, and the Node, Bun, and NDK archives sit at
the newest published versions with refreshed hashes. CMake stays at 3.30.2; see
Non-goals.

Gate: `collider bootstrap native-builder` rebuilds the image and the SwiftPM
overlay artifact against it, followed by `collider build linux`. Both run as
part of the protected-main verification sweep.

## Phase 3: Remove the unbuilt libxkbcommon vendoring

`core/third-party/libxkbcommon` is pinned at `xkbcommon-1.9.2` and nothing
builds it. No literal or computed reference to that path exists outside the
submodule itself; `core/third-party` is reached only for Skia. The compositor
and window client link xkbcommon through `pkgConfig` at `Package.swift:1574`,
which resolves against `libxkbcommon-dev 1.13.1` staged from the target SDK.
The vendored copy is therefore unbuilt source four minor versions behind the ABI
the products actually link, and it exists only to be mistaken for the source of
that ABI.

Status: complete. The submodule and its `.gitmodules` entry are gone, and
`core/third-party` now holds only Skia. Re-audited against the tree before
removal: no reference to the path exists outside the plan text itself, and the
only references to `core/third-party` at all are the two that reach Skia's
vendored ICU and the one that reaches Skia's sources. xkbcommon has exactly one
source, the target SDK package set, and its version is visible only where that
set declares it.

Gate: `collider build linux` links the compositor and window client, confirming
the pkg-config path never depended on the removed tree. It runs as part of the
protected-main verification sweep.

## Phase 4: Continuous integration action currency

`.github/workflows/ci.yml` pins `actions/checkout` at `11d5960a`, which is
v4.4.0. Upstream is v7.0.1. The pinned commit is three major versions behind and
carries a runner runtime that GitHub deprecates on its own schedule, which makes
this the one input in this plan whose failure arrives without a Nucleus change.

The bump is not a repository-tree change alone. This repository restricts
Actions to a selected list, requires SHA pinning, and allows neither
GitHub-owned nor verified publishers by default. The allowlist holds exactly one
pattern, `actions/checkout` at the v4.4.0 commit, so a workflow naming any other
revision fails before a job starts: the run reports `startup_failure` with no
job, no annotation, and a zero-second duration, which reads as a malformed
workflow rather than as a policy refusal. An attempt to bump the pin alone
produced exactly that and was reverted.

Status: complete. The allowlist was widened to the v7.0.1 commit first and the
workflow then pinned `3d3c42e5aac5ba805825da76410c181273ba90b1`, in that order,
which is the ordering the failure mode requires: the reverse produces a
`startup_failure` with no job and no annotation. The allowlist entry is a
repository settings change rather than a tracked file, so this phase is the one
place in this plan where the change does not live entirely in the tree.

Gate: satisfied. Protected-main sweeps check out on the upgraded action -- run
33344723864 completed its checkout step in 19.0 seconds against the v7.0.1
commit -- and no Node 20 deprecation warning appears in the run.

## Phase 5: Apple container stack currency

Status: complete

The builder host's Apple container runtime, the `third-party/container` fork
Collider links, and the containerization release that fork pins move together.
The host runtime serves the API the linked client speaks, and the fork's
`scVersion` feeds `CZ_VERSION` and therefore the `vminit` image tag, so the
guest agent moves with the library rather than being pinned separately. This is
the substrate every Linux task executes on, so it moves as its own phase with
the full container-executing surface as the gate.

The host received container 1.5.0 outside the pinned contract, and the
host-contract check correctly refused every protected-main sweep from then on.
Rather than restore an older runtime, the stack moves to upstream 1.7.1.

Achieved state:

- `tools/macos-builder/contract.json` pins container 1.7.1 at
  `a15b46097aa4c2325da13c1fb5192b9274aab083` with the Apple-signed, notarized
  installer's SHA-256, which matches the release asset's published digest.
- The container fork is 1.7.1 plus three Nucleus changes on its
  `nucleus-1.7.1` branch: XPC file-descriptor ownership, offline BuildKit
  builders, and terminal-resize task observation. Upstream moved `container build` into a CLI plugin, so offline builder
  support now lives where builder startup does, in `ContainerBuild`'s
  `Builder.start` and `ContainerCommands`' `BuildOptions`. An offline builder
  compares its absent resolver configuration against empty rather than against
  the system defaults 1.7.1 merges into the online builder; otherwise every
  offline build would see a changed builder and recreate it.
- Collider and the container fork link upstream containerization 0.54.0, the
  version 1.7.1 pins. The `nucleus-os/containerization` fork, which made ext4
  formatting reproducible for the source images, was deleted with them.
- Collider builds images through `BuildOptions.runLinuxBuild` and loads system
  configuration through `ClientHealthCheck`, the library entry points the
  plugin itself uses.

The swift-crypto resolutions converge. Containerization 0.54.0 accepts
swift-crypto `3.0.0..<5.0.0`, so Collider's engine pins 4.5.1 exactly, the
version the root package already resolves alone. The root still declares no
swift-crypto dependency, because it uses none.

Gate: `swift test --package-path collider` and `swift test --package-path
collider/engine`; then, with the signed 1.7.1 installer on the builder host and
its per-user service restarted, a protected-main sweep whose host-contract check
reports 1.7.1 and whose Linux build, test, and packaging lanes pass.

Gate evidence: [protected-main run 47567912765](https://github.com/nucleus-os/nucleus/actions/runs/47567912765)
verified revision `093308c863f233de911566e544405b3cc093661c` against container
1.7.1 with 379 executed and 9 clean tasks and no failures. Provisioning the
per-user service requires running the installer in the builder's own launchd
bootstrap namespace (`launchctl asuser`); under plain `sudo -u` the health
check's XPC lookup fails and reports a healthy service as down.

## Phase 6: Source-built native dependency currency

Two dependencies are compiled from vendored source and are behind upstream.
`swift-wayland/third-party/wayland` is at 1.25.0 against 1.26.0 and is built by
`WaylandColliderRecipe`, which also generates protocol bindings from
`protocol/wayland.xml` in that tree, so the upgrade moves generated sources as
well as a library. `swift-tracy/third-party/tracy` is a fork at 0.13.1 against
upstream 0.14.1 and is rebased rather than repinned.

The tracy half is done. The fork reads as 1,298 commits over v0.13.1, but that
is upstream master: the Nucleus delta is a single commit changing two `sprintf`
calls to `snprintf` in `TracySystem.cpp`, still needed because upstream v0.14.1
has not made the same change. It is replayed onto v0.14.1 and the branch now
differs from that tag by exactly those two lines. Upstream's public client API
moved substantially -- 55 files and 6,210 insertions, including `TracyVulkan.hpp`
-- but none of the changed graphics headers are consumed here: the bridge
compiles `TracyClient.cpp` as one translation unit behind its own C API.

Wayland 1.26.0 moves the protocol itself, not just the library: `wl_shm` and
`wl_shm_pool` go to version 3, `wl_seat`, `wl_pointer`, `wl_keyboard`, and
`wl_touch` to 11, and `wl_fixes` to 2. Only one of those additions is a request,
`wl_fixes.ack_global_remove`, and `WlFixesServer` is generated but never
advertised, so nothing conforms to the protocol it is added to. The rest are
events and enumerations, which a server sends rather than implements. Advertised
versions are a separate, explicit decision -- `wl_seat` is advertised at 9 --
so the contract clients see does not move with the definition.

Regeneration and adoption are two commands because they run as two identities:
`collider generate wayland` executes into the build store, which only the
builder writes, and `collider adopt wayland` copies that output into the
checkout, which only the developer writes. Neither account can do both. The
regenerated bindings carry the new surface -- `WlFixes.ackGlobalRemove` and
`wl_pointer.warp` behind its version-11 precondition -- across 214 files.

Status: complete. Achieved state: wayland is at 1.26.0 with regenerated protocol
bindings, and the tracy fork is rebased onto 0.14.1 with its Nucleus changes
replayed.

Gate: `collider build linux`, then `collider test linux`, which exercises the
compositor's Wayland runtime against the regenerated bindings.

## Phase 7: Swift host tooling alignment

`third-party/swift-syntax` is pinned at the `2026-07-23-a` snapshot while the
compiler that builds it is `2026-08-26-a`. swift-syntax backs the macro plugins
the root package compiles, and its snapshot is the one host-tooling input that
should track the compiler rather than lag it. `swift-sdk/source/swift-sdk-generator`
appeared to be a fork at `swift-6.3-RELEASE` against upstream
`swift-6.3.3-RELEASE`. It is not behind. Upstream tags every 6.3.x release at
one commit -- `swift-6.3-RELEASE`, `.1`, `.2`, and `.3` all name `01e610b` with
an identical tree -- so the version difference is a label on the Swift release
train rather than generator code. The fork is upstream `main` plus exactly its
ten Nucleus commits and is missing nothing, so rebasing onto
`swift-6.3.3-RELEASE` would discard fifteen upstream commits rather than gain
any. The generator half of this phase is already achieved and needs no change.

swift-syntax is not behind either, and the reason it looked behind is worth
recording. Eighteen snapshot tags point at the pinned commit `050f1a34`,
spanning `2026-07-06-a` through `2026-08-28-a`, because swift-syntax is only
re-tagged when it changes; `git describe` reports the oldest of them, which is
what made the pin read as `2026-07-23-a`. Reading the GitHub ref for
`2026-08-26-a` gives `637e0c7c`, but that is the annotated tag object, and it
dereferences to the commit already pinned. Both halves of this phase were
already achieved.

Status: complete. Achieved state: swift-syntax is at `2026-08-26-a`, matching
the compiler snapshot. Neither half needed a change; the reasons are recorded
above so they are not rediscovered.

Gate: `collider build linux` and `collider build swift-sdk --rebuild`, the
first covering macro expansion under the moved swift-syntax and the second
covering the generator.

## Phase 8: React Native and Hermes point release

The React Native gitlink is at `v0.87.0` against `v0.87.1`, and the Hermes
submodule is at `hermes-v250829098.0.16` against `.0.17`. The Hermes revision,
the `overrides.hermes-compiler` entry in `react-native/package.json`, and the
React Native gitlink move together. The five C++ submodules move only if React
Native's version catalog changed between the two point releases; they are
otherwise already correct and are not touched.

The C++ submodules do not move: `packages/react-native/gradle/libs.versions.toml`
is byte-identical between the two tags, so the five are already correct, as this
phase anticipated. `ReactCxxPlatform` is unchanged too -- zero files differ --
and it is the only thing the gitlink supplies, so that pointer moves to keep the
gitlink matching the published package rather than to bring in code.

A second workspace package pinned React Native as well:
`packages/app/package.json` requires it as an exact peer, so leaving it at
0.87.0 would have left the workspace declaring two versions of one dependency.
That is the same shape as the NDK path and the registry scheme -- a version
written out by hand somewhere the version bump did not look.

Status: complete. Achieved state: React Native is at 0.87.1 in both package
manifests and the gitlink, Hermes at `.0.17` with the `hermes-compiler`
override matching what 0.87.1 itself depends on, and the C++ submodules left
alone because 0.87.1's catalog does not move them.

Gate: `collider build linux` and the React Native test surface.

## Phase 9: Retire the 24.04 toolchain compatibility closure

The builder image runs an Ubuntu 26.04 base but installs the Swift 6.4 snapshot
built for Ubuntu 24.04, so `Dependencies.Containerfile` side-loads libxml2 2.9
and libicu74 into `/opt/swift-compat` and reaches them through an `ld.so.conf.d`
entry. That closure is not a currency defect in the sense the invariant names:
both `.deb` archives are immutably pinned and deliberately older than the base.
It exists because the toolchain tarball is already linked against SONAMEs the
base does not carry, which no bump on our side can change.

The libxml2 move to 2.15.4 does not touch it and was never going to. It governs
what the target SDK links, not what the downloaded host toolchain resolves.

The exit is a 6.4 toolchain built for 26.04, which `download.swift.org` does not
publish: the `ubuntu2604-aarch64` path 404s where `ubuntu2404-aarch64` serves.
Swift's own 26.04 CI for 6.4 has been failing in the Foundation tests, which is
what swiftlang/swift-corelibs-foundation#5541 is queued to fix -- the same
cherry-pick this repository now carries in its fork. So one upstream merge
clears both this phase and the fork above it, and neither is actionable before
it.

Status: superseded by Phase 11. Swift.org now publishes 6.4 toolchains for
Ubuntu 26.04, and Ubuntu 26.10 ships the same `libxml2.so.16` and ICU 78
SONAMEs, so the 26.04 toolchain runs on the 26.10 base without this closure.

## Phase 10: Restore protected-main verification and CI host currency

Status: complete. Achieved state: the runner is 2.338.2 and `actions/upload-artifact`
is v7.0.2, both pinned by digest or commit; protected-main run 47646555775 at `6b3a6d4b` completed the full catalog (128 tasks: 96 executed, 32 already valid, none failed) against the
2.338.2 host contract.

Phase 5 restored protected-main verification on container 1.7.1. This phase
brings the remaining CI host inputs current: the GitHub Actions runner moves to
2.338.2 and `actions/upload-artifact` to v7.0.2, both by exact archive digest or
commit.

Gate: a protected-main sweep passes the host-contract check against runner
2.338.2 and completes the full graph.

## Phase 11: Ubuntu 26.10 and the Swift 6.4.3 release

Status: complete. Achieved state: builders, sysroot, and target are Ubuntu 26.10
on the Swift 6.4.3 release closure, with the glibc 2.44 floor, LLVM 22 runtimes,
CMake 4.5.1, and no `llvm-project` checkout. `collider build swift-sdk --rebuild`
produced both architectures from the release sources, and protected-main run 47646555775 at `6b3a6d4b` completed the full catalog (128 tasks: 96 executed, 32 already valid, none failed).
Packaging no longer runs under fakeroot: every package format declares root
ownership itself, and 26.10's fakeroot crashes inside Foundation's directory
enumeration. The Ubuntu 26.10 baseline is superseded: Nucleus targets Ubuntu
26.04 LTS at glibc 2.43, as the
[portability plan](linux-distribution-portability-plan.md) records, and its
apt chain verifies by SHA-256, the digest 26.04 signs.

The builder images, the Chromium build container, and the target sysroot move
to Ubuntu 26.10 at one `snapshot.ubuntu.com` timestamp. The Swift closure
moves from the 2026-08-26 development snapshot to `swift-6.4.3-RELEASE`: every
`swift-sdk/source` submodule, `third-party/swift-syntax`, the target-SDK and
native-builder inputs, and the SwiftPM overlay move together. The `swift`,
`swift-build`, and `swift-package-manager` forks rebase onto the release tag;
`swift-corelibs-foundation` returns to an upstream pin because #5541 shipped in
6.4.0; `swift-sdk-generator` rebases from its 6.3 base onto 6.4.3.

The host toolchain is Swift.org's Ubuntu 26.04 build: Swift.org publishes none
for 26.10, and 26.10 carries the SONAMEs that toolchain links. The
`/opt/swift-compat` closure, its two `.deb` inputs, and its `ld.so.conf.d` entry
are deleted. Bun converges on 1.4.5 in `tools/host-tools.json` and the builder
inputs, which currently disagree; Node moves to 26.14.0 and the Android NDK from
r30-beta3 to r30.

Ubuntu 26.10 is the target distribution as well as the build base, so the
target sysroot moves with the builder and the Linux ABI floor rises to glibc
2.44. Ubuntu 26.04 LTS is unsupported from this phase on. 26.10's curl links
OpenSSL 4 and `libupki_openssl`, so the host-owned SONAME closure names
`libssl.so.4`, `libcrypto.so.4`, and `libupki_openssl.so.1`, and the sysroot
pins `libssl4` and `libupki-openssl1` in place of `libssl3t64`.

26.10's `InRelease` and package indexes publish only SHA-512. Collider's apt
chain verifies indexes and packages by the signed SHA-512 list; that change
lands first, against 26.04, which publishes both.

The builder host's Android SDK is provisioned by hand, so the r30 NDK named by
`core/android/gradle/libs.versions.toml` is installed into the builder's
`android-sdks/ndk` alongside this phase.

No toolchain component stays behind the newest the distribution or upstream
ships. The target sysroot moves from LLVM 18's libc++, libc++abi, and libunwind
to LLVM 22's (`libc++-22-dev`, `libc++1`, `libc++abi-22-dev`, `libc++abi1`,
`libunwind-22-dev`, `llvm-libunwind1`) and from `libgcc-13-dev` to
`libgcc-15-dev` and `libstdc++-15-dev`, the development packages of 26.04's
default compiler: newer GCC development packages would let SDK binaries use
symbols a stock toolchain cannot link (see the
[stock toolchain plan](linux-stock-toolchain-plan.md)). The builder
installs `llvm-22-dev` by explicit version for the standalone Swift runtime's
LLVM CMake package, because the unversioned `llvm-dev` follows the distribution
default. LLVM 22's runtime packages ship only multiarch paths, so the builder
installs the amd64 libc++, libc++abi, and libunwind runtimes as ordinary
co-installed packages; the separate extract-only package role, its resolver
pass, and the image's hand-installed copies are deleted. CMake moves to 4.5.1,
which absorbs Phase 12.

Linux 7.3's system headers expose glibc's `stat` and `timespec` to Swift through
both `Glibc` and `_FoundationCShims`, and the 6.4.3 compiler's
`MemberImportVisibility` check then attributes them to whichever module it
loaded first (swiftlang/swift#94760, open). The 6.4.3 compiler and sources build
Foundation against the 26.04 sysroot and against 26.10 with 7.0 kernel headers;
only the 7.3 headers trigger it. `swift-foundation` therefore moves to a
`nucleus-os` fork whose `nucleus-6.4.3` branch adds an explicit
`internal import _FoundationCShims` to the three FoundationEssentials files that
use those types. The import is redundant once the compiler fix ships, and the
fork returns to an upstream pin then.

The target runtime build points pkg-config at the target sysroot. Without it,
CMake 4's FindCURL linked Foundation against the arm64 builder's own
`libcurl.so`, which fails the x86_64 link and silently links the builder's copy
on arm64. The runtime build tree also records a fingerprint of its configuration
inputs (entrypoint, presets, compiler wrapper, compiler version) and drops every
CMake cache when it changes, because `--reconfigure` keeps cached find results
across configuration changes; compiled objects survive.

The runtime build compiles no LLVM on either architecture: it takes LLVM and
Clang from the builder image's `llvm-22-dev` through `LLVM_DIR` and `Clang_DIR`.
Upstream `build-script` still configured the LLVM product for the amd64 cross
host, which made the 165k-path `llvm-project` checkout a required input for a
build directory nothing read. The `swift` fork skips configuring LLVM for a host
that builds no LLVM target, and the `llvm-project` submodule leaves the source
closure.

Gate: `collider build swift-sdk --rebuild` produces both architectures' target
SDK from the release sources, the native builder rebuilds without the
compatibility layer, and protected-main verification passes.

## Phase 12: CMake 4

Status: superseded by Phase 11

CMake 4 removed compatibility with `cmake_minimum_required` below 3.5, and
subprojects of the LLVM and Swift trees declare lower minimums. CMake honors
`CMAKE_POLICY_VERSION_MINIMUM=3.5` for exactly that case, so the builder moves
to CMake 4.5.1 with that policy floor declared where CMake is invoked rather
than by patching vendored projects. Of the CMake projects the builder
configures, only React Native's `double-conversion` and `glog` declare a
minimum below 3.5, and their configure steps already pass the floor; `folly`
is consumed through React Native's own CMake project rather than configured
alone. Phase 11 moves the builder to 4.5.1.

Gate: every CMake-driven recipe builds with CMake 4.5.1 and protected-main
verification passes.

## Phase 13: SwiftPM package currency and closure hygiene

Status: complete. Achieved state: the root, Collider, and engine resolutions
agree on every package, and every direct pin is an exact release except
swift-syntax, which pins the 604.0.0 tag by revision because
swift-binary-parsing 0.0.4 still declares 603.x and only a root revision pin
overrides that range. Three packages sit below their latest release because
Apple container 1.7.1, and its `main`, pin containerization 0.54.0 exactly:
containerization itself, swift-crypto (4.5.2, the newest 4.x), and zstd
(1.5.7). The root declares swift-crypto exactly so its resolution matches
Collider's.

The swift-system and swift-subprocess forks are gone. Swift System 1.9.0 ships
multishot io_uring poll, and Swift Subprocess 1.0.2 fixes the end-of-stream
descriptor ownership the fork patched; the reactor and Collider follow the two
renamed APIs. With no fork left to redirect to, the SwiftPM mirror files and
the Collider plumbing that projected them into containers are deleted.
swift-java is rebased onto 0.7.0 as five commits on the `nucleus-0.7.0` fork
branch: C++-interoperable and memory-safe JNI thunks, the runtime-and-plugin
narrowing, the active-compiler build configuration, and a generator-local
`OrderedSet` in place of a swift-collections dependency. Its generated Java API
and thunks are unchanged for Nucleus. jni-core stays at 0.5.1 plus its one
C++-interop commit.

Eight unreferenced submodules are deleted (containerization, swift-argument-parser,
swift-asn1, swift-crypto, swift-log, swift-subprocess, swift-syntax,
swift-system), with the orphaned `core/platform-android/Package.resolved`.
Gate: the engine host suite passes against the new closure; protected-main
verification of the folded sweep is the remaining evidence.

Every SwiftPM dependency moves to its latest release: swift-nio, swift-nio-ssl,
async-http-client, swift-protobuf, swift-collections, swift-log,
swift-async-algorithms, swift-binary-parsing, and their transitive closure.
Revision pins that name a tagged commit become `exact:` pins. The
`swift-system`, `swift-subprocess`, and `swift-java` forks rebase onto their
latest upstream releases. `collider/engine/Package.resolved` converges with
the root and Collider resolutions, which today disagree on swift-nio,
async-http-client, and swift-service-lifecycle. swift-crypto stays on 4.x:
container 1.7.1 pins containerization 0.54.0, which admits nothing newer.

The closure loses inputs no task builds: the `third-party/containerization`,
`swift-crypto`, `swift-asn1`, `swift-argument-parser`, `swift-log`, and
`swift-subprocess` submodules, which SwiftPM resolves by URL, and the orphaned
`core/platform-android/Package.resolved`.

Gate: all three resolutions agree, no submodule exists that no manifest or
recipe references, and protected-main verification passes.

## Phase 14: Chromium 158

Status: superseded by the [Skia and CEF upstream convergence plan](skia-and-cef-upstream-convergence-plan.md).

The Chromium stack that CEF builds from moves from milestone 152 to the current
stable milestone, 158. The chromium, CEF, angle, dawn, v8, and skia forks rebase
onto the exact revisions milestone 158's `DEPS` names, and
`core/third-party/skia` rebases its one commit onto Skia's `chrome/m158` branch
so both Skia consumers again build one upstream tree.

Gate: both architectures' CEF distributions build from the new lock, the
focused Ozone tests pass, and protected-main verification passes.

## Phase 15: React Native 0.88

Status: complete. Gate evidence: protected-main run 47646555775 at `6b3a6d4b` completed the full catalog (128 tasks: 96 executed, 32 already valid, none failed), including the React Native, compositor, and release-gate lanes.

React Native and its `@react-native` packages move to 0.88.1, with the
canonical gitlink at `v0.88.1`. Hermes moves to `hermes-v260318099.0.5`, and
the `hermes-compiler` override names the same release, exactly what 0.88.1
depends on. React moves to 19.3.1, which 0.88 requires. Metro stays on the
0.87 line at 0.87.3, because 0.88.1 and its metro-config and CLI plugin all
depend on `^0.87.1`, and a 0.88 Metro would put two in the graph. The five C++
submodules stay where they are, because 0.88.1's `libs.versions.toml` names the
same versions.

Reanimated and worklets leave their August nightlies for the 4.8.1 and 0.14.1
releases, both of which declare React Native 0.87 through 0.89. Their patches
are re-made against those releases: worklets takes the Linux thread-name
signature, and reanimated treats Nucleus as Apple for synchronous prop updates
and keeps the transition counter its `react_native_assert` reads, because that
assert follows React Native's debug flag rather than `NDEBUG`. The native
reanimated build passes 4.8.1's static feature flags with the two Nucleus
overrides: the animation backend on, and no forced React render for settled
animations. `react-native-wgpu` and `@shopify/react-native-skia` are removed,
because nothing in Nucleus uses them.

Worklets 0.14 splits runtime setup into construction, attachment to the React
runtime, and start, and Nucleus's animation module host follows that order.

React Native's native build compiles 0.88's two new source directories,
`react/nativemodule/resizeobserver` and `react/renderer/observers/resize`,
because the default TurboModule set now constructs the ResizeObserver module.
The vendored React Native tree stays unmodified.

Gate: the React Native lanes build and test, and protected-main verification
passes.

## Phase 16: JavaScript tooling majors

Status: complete. Gate evidence: format check, lint, and type-check pass on
`6b3a6d4b`; a conditional `useState` fails `react-hooks/rules-of-hooks` in
both a `.tsx` and a `.js` file; and protected-main run 47646555775 at `6b3a6d4b` completed the full catalog (128 tasks: 96 executed, 32 already valid, none failed).

TypeScript moves to 7.0.2, ESLint to 10.16, and the Babel the workspace's own
tooling loads to 8.1.5. Every other workspace dependency moves to its latest
release: react-native-gesture-handler leaves its April nightly for 3.5.1,
react-native-svg moves to 15.16.2, zustand to 5.1.0, and the type packages,
Prettier, tsx, ws, and the rnx-kit Metro packages to their latest. Gesture
handler and svg are JavaScript-only here; the native build compiles neither.

TypeScript 7 has no JavaScript compiler API, and typescript-eslint parses
through that API, accepting TypeScript 7 only from 7.1. The workspace enabled no
typescript-eslint rule -- its parser existed so the React Hooks rules could see
TypeScript files -- so `@babel/eslint-parser` now parses TypeScript as well,
and typescript-eslint leaves. eslint-plugin-react, which does not accept ESLint
10 and only switched off two rules nothing enabled, leaves with it. The lint
parser no longer reads `babel.config.js`: that is Metro's Babel 7 bundle
configuration, which React Native's preset ties to Babel 7, and linting needs
syntax only. Babel 8 no longer turns JSX on for `.js` files by itself, so the
JavaScript block names it. `baseUrl`, which TypeScript 7 removes, leaves the
`tsconfig.json`; nothing resolved through it.

Gate: format check, lint, and type-check pass, a deliberate React Hooks
violation fails lint in both a `.tsx` and a `.js` file, and the React Native
lanes build and test.

## Phase 17: Native graphics currency

Status: complete. Gate evidence: protected-main run 47646555775 at `6b3a6d4b` completed the full catalog (128 tasks: 96 executed, 32 already valid, none failed), including the React Native, compositor, and release-gate lanes.

Tracy moves to 0.15.0. Its one Nucleus commit, bounded formatting for thread
IDs, is re-applied by hand because the surrounding code moved, and every Tracy C
function the bridge calls is unchanged. The `tracy-capture` receiver builds from
the same submodule, so client and receiver protocols move together.

The vendored wayland-protocols moves from 1.48+2 to 1.50, and the generated
modules are regenerated. 1.50 adds or removes no protocol file; it raises
linux-dmabuf to version 6, presentation-time to 3, and color-management to 3.
The compositor advertises each global at a version it pins in
`WaylandRouterRuntime.swift`, so the advertised set does not change; adopting
the new versions is feature work, not currency. The regenerated linux-dmabuf
bindings still require a handler for version 6's `set_sampling_device`, which
no client of the advertised version 5 can send: it validates the `dev_t` size
the protocol specifies and otherwise imports on the single render device.

The AOSP r2, gfxstream, and Mesa moves this phase once carried left with the
Android container runtime, which Nucleus no longer builds.

Gate: the compositor and Tracy-instrumented lanes build and test, and
protected-main verification passes.

## Phase 18: React Native 0.89

Status: complete. The React Native lanes and `collider verify all` passed in
protected-main run 47876933885 on `6f231fa7`.

React Native and its `@react-native` packages move to 0.89.0-rc.5, with the
canonical gitlink at the release commit `a4d413ac`. Hermes moves to
`hermes-v260318099.0.9`, and the `hermes-compiler` override names the same
release, exactly what rc.5 depends on. Metro moves to the 0.88 line at 0.88.1,
which 0.89's metro-config requires. React stays at 19.3.1, and the five C++
submodules stay where they are, because rc.5's `libs.versions.toml` names the
same versions. Reanimated 4.8.1 and worklets 0.14.1 already declare React
Native 0.87 through 0.89, so they stay. 0.89's headers no longer reach
`<cstddef>` and `<cmath>` for two Reanimated CSS sources, and whether GCC 16's
`<string>` defines the standard exception types depends on the compiler's
feature macros, so the Reanimated and worklets patches include those headers
in every file that uses them.

Worklets declares `@react-native/metro-config` as an unversioned peer, which
Bun satisfies with the newest stable release, 0.88.1, and that pulls a second,
0.87 Metro into the graph. The workspace overrides that peer to 0.89.0-rc.5, so
one Metro and one set of `@react-native` packages remain.
`@nucleus-os/metro-resolver` depends on `metro-resolver` `^0.88.1`, the Metro
it runs inside, instead of an open range.

React Native 0.89 publishes a C++ stable API: each ReactCommon module with
public headers keeps an umbrella header in its own `React/` directory, and
React Native's own sources include those as `<React/Module.h>`. Every such
module directory is therefore an include root, as React Native's CMake declares
it: the native build finds them by glob, and the consumer search paths in
Collider name them. The native build also compiles the C++ platform's new
`PlatformColorParser.cpp`. The stable API's guards stay inert in the native
build and the runtime host, which are the platform and include private
headers; application and library native code compiles with `RN_STRICT_API`,
as Phase 5 of the [React Native SDK plan](react-native-sdk-plan.md) requires.

`EventBeat::requestSynchronous()` is no longer virtual; platforms override
`requestSynchronous(Tag)`, and Nucleus's immediate event beat does.

Gate: the React Native lanes build and test, and protected-main verification
passes.

## Phase 19: Swift 6.4.4

Status: deferred until swift.org publishes `swift-6.4.4-RELEASE` for Ubuntu
26.04 and macOS, and the GitHub macOS image the sample check runs on carries a
released Xcode whose Swift is 6.4.4 or later.

Swift 6.4.4 carries swiftlang/swift-package-manager `d06a0ccca`, which makes the
swift-build backend apply every condition on the path to a product's transitive
dependency instead of only the first edge's. Until every toolchain that builds
the SDK has it, the SDK closure states each target's whole platform set on every
edge into it (see the
[Swift SDK distribution plan](swift-sdk-distribution-plan.md)). This phase makes
6.4.4 the floor and removes that.

- The Swift source closure, the official toolchain archives the builder image
  and target sysroots pin, and the macOS host toolchain move to
  `swift-6.4.4-RELEASE`, and the SwiftPM and swift-build forks rebase onto it.
- The generated SDK manifest declares `swift-tools-version: 6.4.4`, so an older
  toolchain fails with SwiftPM's minimum-version error instead of building
  Linux targets on macOS.
- The sample check selects the 6.4.4 Xcode.
- `SDKSourceClosure` carries each dependency's condition as the root manifest
  writes it. Its reachability pass, the edge-condition invariant it enforces,
  and the paragraph describing them in the distribution plan are deleted.

Gate: protected-main verification passes; the macOS sample check builds no
Linux target against the regenerated SDK; the Linux consumer and Linux sample
checks pass.

## Warnings the sweep emits that are not defects

`aarch64-linux-gnu-ld.bfd: warning: … has a LOAD segment with RWX permissions`
appears about thirty times per sweep and is not worth chasing. Every occurrence
names a `*-manifest` binary: SwiftPM builds a temporary executable in `/tmp`
from each `Package.swift` to evaluate it, then discards it. No delivered
artifact carries an RWX segment, and the link line belongs to SwiftPM rather
than to anything declared here, so removing the warning would mean changing the
builder image's default linker for a binary that lives for milliseconds.

`argument unused during compilation: '-stdlib=libc++'` and `'-fuse-ld=lld'` were
defects and are fixed. `-fuse-ld` selects a linker and sat in React Native's
`CMAKE_C_FLAGS` and `CMAKE_CXX_FLAGS`; `-stdlib=libc++` selects a C++ header set
that the `-nostdinc++` beside it had already switched off. Both were already on
the link lines, so both were removed from the compile-flag variables in the
React Native, Skia, and Android recipes -- one warning per translation unit,
buying nothing. The shell recipe keeps `-stdlib=libc++` in its compile flags
because it passes no `-nostdinc++`, so there the flag does its job.

## Non-goals

- The five React Native C++ submodules are not upgraded independently of React
  Native, including fmt 12.2.0. Their versions are React Native's contract.
- containerization is not forked to widen its swift-crypto range. It moves only
  with the container release that pins it.
