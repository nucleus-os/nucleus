# Linux stock toolchain plan

Status: active.

## Invariant

Every platform builds Nucleus with its stock Swift toolchain and that
toolchain's own C++ standard library: libc++ on Apple platforms and Android,
the MSVC STL on Windows, and libstdc++ on Linux. Nucleus compiles no Swift
runtime of its own. The Linux Swift SDK carries the official swift.org runtime
for x86_64 over the Ubuntu 26.04 LTS sysroot, so a third-party
application builds against the published Nucleus SDK with `swift build` and any
stock Swift 6.4 toolchain, exactly as on macOS.

## Why

Swift's C++ interoperability is built against each platform's own standard
library, and a prebuilt C++ library can only be linked into a build that uses
the same one. Linux was the exception: Nucleus rebuilt the Swift runtime and
its C++ overlay against libc++, which tied every Linux consumer to Nucleus's
runtime build, its exact compiler release, and a `--swift-sdk` flag. The
published SDK ships Swift as source, so with the stock runtime a consumer needs
only a compatible compiler.

## Known issue: ThreadSanitizer and `Mutex` on Linux

The stock Linux runtime implements `Synchronization.Mutex` with futexes and
does not annotate them for ThreadSanitizer, so TSan reports races on state a
`Mutex` protects. Nucleus no longer carries the runtime patch that added the
annotations. A TSan report whose racing accesses are both inside
`Mutex.withLock` is this issue, not a defect, and the annotation is upstream
work.

## Phase 1 — Build Linux with libstdc++ and the official Swift runtimes

Status: active.

The switch is one change: a Linux closure cannot mix the two standard
libraries, so the contract, the SDK, and every native build move together, and
what they replace is deleted with them.

- **Contract.** `NucleusLinuxABI` makes `libstdc++.so.6` and `libgcc_s.so.1`
  host-owned and drops libc++, libc++abi, and libunwind from the
  artifact-owned set. Nothing validates which C++ standard library a binary
  links: each platform's toolchain selects its own, and the runtime ELF
  ownership check already fails on any library no contract owns. The
  libstdc++ floor is Ubuntu 26.04's, the same release that sets the glibc
  baseline of 2.43. The floor is the link-time library of the release's
  default compiler, GCC 15, not its newest runtime: Ubuntu ships each GCC's
  own `libstdc++.so` in its `gcc/<triple>/<version>` directory, so a stock
  `swift build` links only the symbols GCC 15 defines, even though the
  installed `libstdc++.so.6` is GCC 16's. The target sysroot therefore carries
  `libgcc-15-dev` and `libstdc++-15-dev` with GCC 16's runtime packages, and
  every prebuilt C++ library the SDK ships compiles against GCC 15's headers.
- **SDK.** Host acquisition pins the official Swift 6.4.3 Ubuntu 26.04
  toolchain archives for aarch64 and x86_64. Collider assembles each triple
  itself: the pinned Ubuntu 26.04 packages, which carry libstdc++ and libgcc
  in place of the libc++ packages, merge into one sysroot with absolute
  links made relative, the official archive's target half is laid over it,
  and Collider writes the triple's `toolset.json`. `swift-sdk-generator` and
  its fork are deleted: with no runtime to build, all the generator still did
  was that layout, and running it hermetically took a fork.
- **Native builds.** Skia, the Meson toolchain, React Native's CMake builds,
  and the shell's CMake builds compile and link against the sysroot's
  libstdc++; the libc++ include and library roots leave the builder model.
- **Deletions.** The runtime build container, its presets, the per
  architecture runtime build tasks and their workspaces, and the runtime
  source submodules (`swift`, `swift-collections`,
  `swift-corelibs-foundation`, `swift-corelibs-libdispatch`,
  `swift-corelibs-xctest`, `swift-experimental-string-processing`,
  `swift-foundation`, `swift-foundation-icu`, `swift-testing`, and
  `libxml2`) are removed, as is `swift-sdk-generator`. `swift-sdk/source`
  keeps `swift-build` and `swift-package-manager`.
- **Documents.** The runtime architecture, the Linux distribution portability
  plan, and the Windows host plan state the per-platform rule.

Gate: both Linux lanes and both Android lanes build and test; the runtime ELF
ownership check passes with libc++ absent from the Linux contract; the target
SDK's consumer validation passes for all four triples.

The assembled target SDK serves only cross-compilation, of x86_64 inside the
arm64 guest and of Android from the Mac. Once the Linux role builds natively on
the host, Linux builds use the host's own toolchain against its Ubuntu root in
Collider's sandbox, with no builder image. Phase 7 of the
[Linux x86_64 build host plan](linux-x86-64-build-host-plan.md) then deletes
the target SDK and its recipe, and Android consumes swift.org's Android
artifact bundle directly.
