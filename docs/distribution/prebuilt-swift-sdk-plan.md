# Prebuilt Swift SDK plan

Status: active. Phases 1 to 4 are complete. Phase 5 is in progress. The Windows archive carries Vulkan and Direct3D 12 through Dawn.
The [published SDK](swift-sdk-distribution.md) ships prebuilt macOS and Linux archives in 0.0.2.

## Invariant

An application compiles only its own code. Every platform's SDK is one
XCFramework holding one static archive and the textual interfaces of the
public modules. A stock swift.org or Xcode toolchain builds, links and runs
a client with plain `swift run`: no compiler or linker arguments, no
`unsafeFlags` in its manifest and no Nucleus sources compiled.

- One shape serves macOS arm64, Linux x86_64 and Windows x86_64. Each
  platform downloads only its own archive, under the existing `#if os()`
  manifest sections.
- A program holds the Nucleus code of one SDK version and loads no Nucleus
  library. Upgrading means resolving a version and rebuilding the client.
  No SDK replaces the code inside a built program.
- The archive holds implementation modules, Skia and native bridges.
  Only public modules have interfaces.
- The interfaces are read by the client's compiler, so library evolution
  stays on for the modules in the SDK.
- The default Swift runtime is dynamic, as SwiftPM selects. Linux release
  packaging may link it statically. Windows supplies the dynamic runtime only,
  because Windows objects are compiled for one runtime or the other.

## Decisions

- **XCFramework, not artifact bundle.** Swift Build 6.4.4 links a bundle's
  static library but does not pass its header path to Swift's module search,
  so a client fails with `no such module`. It copies an XCFramework's
  interfaces to a directory it does search, on Linux and Windows as on macOS.
  The Slang compiler stays an executable artifact bundle.
- **One archive per platform.** Implementation modules need no targets of
  their own in the manifest, so it lists products, one binary target and one
  small source target. That target imports the system Swift modules the
  archive needs and declares its system libraries.
- **One optimized archive serves debug and release clients.** Optimization
  level changes no Swift ABI, and SwiftPM has no setting that selects a binary
  target by configuration. Windows clients must use the release C runtime in
  both, as Swift Build does by default. API misuse a client can cause is
  checked with `precondition`, because the archive compiles `assert` out.
- **One Swift version.** An SDK version supports the release it was built
  with, currently Swift 6.4.4, which Xcode 27.3 carries. The package's tools
  version names it, so SwiftPM refuses an older compiler and says why. A
  newer one is not refused and not supported until the SDK moves to it.
- **Static on macOS too.** Dynamic frameworks make every command-line client
  carry an `unsafeFlags` runpath and every bundle embed and sign them.
- **Auxiliary link files travel in the `DebugSymbolsPath` directory.** Swift
  Build copies that directory's contents beside the library. This is observed
  behavior, not a documented contract. Each role's consumer check holds it
  to the supported toolchain. End the use where upstream makes it unnecessary.
  - Linux: an auxiliary linker script names a `GROUP` of the real archive
    and the Swift libraries it uses, because the default gold linker resolves
    archives in order. `NucleusLink` links the script. The declared library
    is an empty archive: SwiftPM unpacks it into every static library a
    client's package builds, and cannot unpack a script.
  - Windows: the declared library must end in `.a`, and the linker then asks
    for `.lib`. The declared library is an empty archive and the real
    `.lib` is the auxiliary file. Swift Build strips no `lib` prefix on
    Windows, so both are named `NucleusWindows`.
- **No source fallback.** The source slice is deleted when the prebuilt one
  ships. The source stays public in the monorepo.

## Evidence

Trials on Swift 6.4.4 with stock SwiftPM and its default build system.
The macOS trial links the same published objects both ways on an M2 Ultra
with Xcode 27.3, on 2026-12-19, before Phase 1 froze any layout.

| Trial | Result |
| --- | --- |
| Linux, no flags | The GPU, Foundation, layout and desktop clients build and pass in debug and release. A clean build of the whole consumer takes 9 to 10 s, against 22 s debug and 42 s release from source. |
| Linux, Swift 6.4.3 client | The same four pass in release against an archive built by 6.4.4. |
| Linux, public API benchmark | 0.96 of the source build's time overall, with the [Phase 1](#phase-1--build-the-sdks-objects-once-on-every-role) layouts. |
| macOS static, no linker settings | The GPU, Foundation and layout clients build and pass in debug and release. Xcode builds the windowed client, which was not launched. A hardened, ad hoc signed bundle of the layout client runs. LLDB prints Nucleus values and stops in NucleusUI with file and line. |
| macOS static against dynamic, public API benchmark | 0.97 over 20 alternating rounds. Frame reads take 0.89, and the other four operations 0.98 to 1.00. |
| macOS static against dynamic, launch of the layout client | 5.4 against 15.7 ms warm, and 98 against 1,107 ms for the first launch of a fresh copy. |
| macOS static against dynamic, stripped size | 3.5 against 28.6 MB for the layout client. The windowed client's program is 23.4 MB. |
| macOS static against dynamic, costs | A clean consumer build takes 8.7 against 7 s, and the download is 39 against 22 MB. |
| Windows under Proton, no flags | The Windows toolchain builds a client of the portable stack, NucleusUI included, in debug and release. The client lays out views and exits cleanly in repeated runs, with one unexplained stall. |
| Windows, static Swift runtime | Links, then stalls in a client that uses concurrency. |

Proton needed local replacements for functions it lacks, so its result
does not qualify native Windows.

[Native Windows](../platforms/windows/windows-vulkan-app-host-plan.md#builder)
runs a client of the same stack without a stall in 800 runs.

## Phase 1 — Build the SDK's objects once on every role

Complete. One [`sdk` configuration](../../collider/internal/catalog/sdkbuild.go)
serves both native roles: `-O`, library evolution, package optimization and
no test access. It stays apart from the development and `deployed`
configurations, so an SDK setting rekeys neither. Linux builds objects and
links no library. macOS keeps its framework install names until Phase 3
replaces the frameworks. The same Linux objects link with either Swift
runtime. Both roles measure their public interface reports on this build.

`Point`, `Size` and `Rect` are [frozen](../frameworks/native-framework-architecture.md#abi-and-performance-policy)
with inline initializers, `origin` and `size`.

**Gate evidence.** Every SDK module compiles and every public interface loads
alone in a fresh cache, on Linux in `20261219T225520.054Z-1784170308` and on
macOS in `20261219T225931.379Z-2060022261`. The public API benchmark against
the source SDK, over 15 rotating rounds with desktop activity:

| Operation | Before freezing | After |
| --- | ---: | ---: |
| construct | 1.06 | 1.07 |
| resize | 0.84 | 0.81 |
| edit-one | 0.99 | 0.99 |
| style-get-set | 0.93 | 0.95 |
| idle-read | 1.58 | 1.02 |
| geometric mean | 1.06 | 0.96 |

Construction is accepted. Its median equals the source SDK's, 221 µs, over
12,000 repetitions, and 6% more instructions are spread across copies of
layout styles with no dominant function.

## Phase 2 — Ship the Linux archive

Complete. The [Linux SDK](swift-sdk-distribution.md#linux-sdk) is one archive
with its interfaces. It replaced the source slice, the Skia artifact
bundle and the development packages a client had to install. The
[`internal/linuxsdk`](../../collider/internal/linuxsdk/linux.go) recipe
assembles it and fails if any symbol in it stays undefined.

The archive keeps its debug information, about 10 MB of the download, for
crash traces that name Nucleus files. Of the 3,056 Skia objects it holds the 1,128
that Nucleus can reach. The static Swift runtime requires LLD.

Two names would otherwise clash in an application: a package Nucleus also
uses, such as `swift-system`, and a module named as one of Nucleus's internal
ones. [Private names](swift-sdk-distribution.md#linux-sdk) keep them apart.

**Gate evidence.** In an Ubuntu 26.04 container without network access,
holding the toolchain, the packages its installation names and seven runtime
libraries:

| Check | Result |
| --- | --- |
| Consumer, no flags or C++ settings | Every client builds in 7.7 s and passes in debug. |
| Consumer, release with the static runtime | Builds in 5.4 s. Every client passes without a toolchain on the host and loads no Swift library. |
| Application with its own `swift-system`, `Renderer` module, libpng, HarfBuzz and FreeType functions and `xdg_wm_base_interface` | Links and runs in debug and release. |
| Emulated processor below x86-64-v3 | Both builds name the requirement and exit. Both run on an emulated Haswell. |
| Windowed client, static release build | Opens and draws its shader and blur in a headless compositor on an RTX 4090. This ran outside the container. |
| Crash through NucleusUI | The trace names Nucleus files and lines. LLDB prints Nucleus values. |
| Sanitizers, only the client instrumented | The four headless clients run clean under the address, undefined behavior and thread sanitizers, measured before the archive was trimmed. |
| Download | 33 MB, and 20 MB for the Slang compiler. |

Hosted CI repeats the consumer with no development package of a library the
SDK uses.

## Phase 3 — Ship the macOS archive

Complete. The [macOS SDK](swift-sdk-distribution.md#macos-sdk) is one static
archive with its interfaces. It replaced 40 dynamic frameworks, and with them
their dSYMs, the runpath each client set and the test that ran older
executables beside newer frameworks. The
[`internal/applesdk`](../../collider/internal/applesdk/apple.go) recipe
assembles it and fails if any symbol in it stays undefined.

The trial's larger download came from carrying all of Skia. The archive holds
only the Skia objects Nucleus can reach.

**Gate evidence.** On an M2 Ultra with Xcode 27.3, on 2026-12-19, against the
dynamic SDK of the revision before:

| Check | Result |
| --- | --- |
| Consumer, no linker settings | A clean build takes 8.3 s in debug and 5.7 s in release. Every headless client passes in both and loads only the system's libraries. |
| Xcode | Builds the windowed client in Debug and Release. |
| Application bundle | Signed ad hoc with the hardened runtime, it verifies, opens its window and contains no framework. |
| Windowed launch to the first window on screen, medians | 224 against 242 ms over four warm launches. First launches of three fresh copies take 471 to 501 ms against 490 to 520 ms, and one dynamic launch took 4.6 s. |
| Public API benchmark | 0.97 of the dynamic SDK's time over 20 alternating rounds. No operation is slower. |
| Application with its own `Renderer` module and libpng, FreeType, HarfBuzz, zlib and expat functions | Links and runs in debug and release. |
| Crash through NucleusUI in a stripped release program | Its dSYM names Nucleus files and lines in the system's crash report. |
| Download | 22 MB, as before. |

Both forms ended at launch on a display link's frame-rate range until
`MacHost` asked for one AppKit accepts. The launch comparison corrects the range in
both. No hosted job opens a window, so no check had shown it.

## Phase 4 — Release it for one Swift version

Complete. Swift 6.4.4 is the one supported version, so no check builds a
client with another. The README, the `nucleus-sdk` skill and the package's
tools version state it.

**Gate evidence.** Version 0.0.1, replaced on 2026-12-20, passed in fresh
clients that resolve it by URL and checksum on both native platforms, in
[delivery 50567134667](https://github.com/nucleus-os/nucleus/actions/runs/50567134667).
The public samples build and pass against it without client linker settings.

## Phase 5 — Add the Windows archive

Follows Phases 1 to 4 of the [Windows host plan](../platforms/windows/windows-vulkan-app-host-plan.md),
since a Windows SDK without a window host cannot run an application, and
[graphics Phase 3](../graphics/graphics-backend-architecture-plan.md#phase-3--select-a-path-at-launch),
since the first Windows archive carries the Vulkan and D3D12 paths.
This phase is the packaging half of that plan's Phase 5.

The local cross-build produces `sdk.slice.windows.linux-x86_64` and
`sdk.consumer.windows.linux-x86_64`. The isolated consumer builds against
the textual interfaces and archive alone and presents under Proton with
automatic selection and each required path. The native Windows role builds
`sdk.slice.windows` and runs `sdk.consumer.windows-x86_64` in both SwiftPM
configurations. The initial API and ABI baselines come from the
Windows-target digester and the native role verifies them. The unified
release requires the Windows package and both existing desktop packages.
The native archive, interface reports and unified assembly passed hosted
checks. The SwiftPM consumer’s first debug run stalled. Its GPU-free
fixture had constructed a view outside an explicit UI context and failed
under Proton; the in-memory scene check now passes there. Native
qualification separates resolution, compilation and execution, with
bounded runs and noninteractive crash diagnostics. The native compiler
reported invalid-handle faults during Swift Build inside an AppContainer.
The consumer runs SwiftPM in the host environment with its package,
configuration, cache and security state staged separately, matching the
macOS consumer’s use of the host build service. The host build reached the
consumer compiler, where Swift Build selected MSVC 14.52 and its STL
rejected Clang 21. Selecting MSVC 14.44 with `-visualc-tools-root` did not
help: the compiler does not pass it to the compiles that build modules from
the SDK’s interfaces, which read `VCToolsInstallDir`, and Swift Build sets
that to the newest toolset. Only C++ interoperability reads the STL, and
the interfaces do not require it. The consumer and the package’s link
target no longer enable it, and the consumer selects no toolset. The same
client and interfaces compiled and linked against MSVC 14.52.37025 from
Linux. The package carries no compiler or linker settings specific to a
consumer’s machine.

The first native Dawn reproduction differed in 162 COFF object members.
Each held a different anonymous-namespace symbol hash. The pinned Clang
hashes the source path’s spelling before applying file-prefix maps.
Dawn’s CMake compiler launcher uses source paths relative to the build
directory. A COFF regression check builds from two checkout directories
and compares the bytes. Windows Ninja supplies `/Fd` directory arguments
whose trailing backslash must survive CMake’s launcher. The launcher
preserves compiler argument boundaries, and the native Dawn task compiles
and compares the small COFF probe before its full build. Native
reproduction remains the release gate.

Build the archive in the native Windows role with the `sdk` configuration
and the dynamic Swift runtime. Package it as decided above. Publish the
interfaces and archive, never Microsoft's SDK or runtime sources.

**Gate.** On a fresh hosted Windows runner with Visual Studio's build tools
and the swift.org installer, the consumer builds and runs its GPU-free tests
in debug and release with no flags. Under Proton on the development GPU, the
windowed sample it builds starts on each graphics path. Adding Windows to the
[set a version requires](swift-sdk-distribution.md#publication-contract)
is then a product decision.

## Outside this plan

The [command-line tool](nucleus-command-line-tool-plan.md) and its skill build
on the published package. They add toolchain checks and project creation,
never a build flag.

Two SwiftPM changes would simplify the package: accepting `.lib` in
XCFrameworks, and exposing Swift modules from static-library artifact
bundles. Ask for them upstream only with the owner's approval of each post.
