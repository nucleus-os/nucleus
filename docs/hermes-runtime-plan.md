# Hermes runtime plan

Status: active. Phase 1 is next, after the cutover of the
[Collider Go rebuild](collider-go-rebuild-plan.md), and opens the NitroUI
track: Phase 2 of the [NitroUI platform plan](nitro-ui-platform-plan.md)
consumes what this plan produces.

## Invariant

Every JavaScript runtime Nucleus runs is Hermes `static_h` from one pinned
source, built by Collider as a product, and every artifact that runs on it
comes from the same build:

- **One source.** `third-party/hermes` is a gitlink to the `nucleus-os/hermes`
  fork, based on the revision NitroUI's `nitro-hermes` submodule pins. The
  fork carries only what Nucleus needs and upstream does not yet have, each
  change offered upstream. Moving NitroUI's pin moves this one in the same
  change.
- **One build per role and flavor.** A `hermes.<flavor>.<role>` task builds
  the VM, its JSI implementation, and the host compilers `hermesc` and
  `shermes` in one upstream CMake build, so bytecode, Static Hermes units,
  and the runtime that loads them cannot disagree on their version, their
  bytecode format, or their build options. Nothing else compiles Hermes.
- **Two flavors.** The release flavor carries no debugger. The development
  flavor carries Hermes's debugger and its Chrome DevTools Protocol agent,
  which the NitroUI platform's inspector serves. Every other option is the
  same in both.
- **Same JavaScript on every platform.** The same program sees the same
  built-ins, `Intl` included, on macOS and Linux x86_64.

## Current state

NitroUI's `nitro-hermes` 0.5.0 builds Hermes `static_h` at `26fbb82fad`
(release `260318099.0.0`) as a Swift package for Apple platforms only. Its
manifest lists the sources and settings of the pinned revision by hand,
reaches C++'s exception and RTTI boundaries through `unsafeFlags`, links
Foundation, and always defines `NDEBUG`, so it has no debugger. Its host
compilers build separately through upstream CMake and ship as npm packages
for `darwin-arm64`, `darwin-x64`, `linux-x64`, and `win32-x64`, with `Intl`
disabled everywhere but macOS. At that revision Hermes implements `Intl` for
Apple platforms (`PlatformIntlApple.mm`, over Foundation) and Android
(`PlatformIntlAndroid.cpp`, over Java), and for nothing else.

Collider builds no Hermes, and no Nucleus target links it.

## Decisions

- **Upstream CMake, not the Swift package.** Hermes's own build system is the
  one its maintainers keep in step with its sources, and only it builds the
  runtime and the compilers together. The SDK ships Hermes as a binary
  target, so no consumer compiles it through SwiftPM, and the hand-kept
  source lists and `unsafeFlags` of `nitro-hermes` have nothing to serve.
  NitroUI's Apple applications keep their package; both build the same pin.
- **`Intl` on Linux over ICU.** Linux gains `PlatformIntlICU.cpp` in the
  fork, implementing Hermes's `platform_intl` interface over ICU's C API,
  which every Linux distribution carries. A JavaScript `Intl` polyfill would
  add megabytes of locale data to every bundle and diverge from macOS's
  native behavior; turning `Intl` off on Linux would break the invariant.
  macOS keeps Apple's implementation, which reads the same CLDR data through
  Foundation.
- **Static archives.** Each role's runtime is one merged static archive with
  its public headers, as Skia is: an XCFramework on macOS and a static-library
  artifact bundle on Linux.

## Phase 1 — Build Hermes on macOS

`third-party/hermes` joins the repository as a gitlink to `nucleus-os/hermes`
at NitroUI's pin, with no fork changes yet. `hermes.release.macos-arm64`
configures upstream CMake from that tree with pinned CMake and Ninja,
`HERMES_ENABLE_DEBUGGER=OFF`, `HERMES_ENABLE_INTL=ON`, the JIT and
Boost.Context off, and the deployment target the macOS role declares. It
builds the VM, JSI, the internal Static Hermes unit, `hermesc`, and `shermes`,
and writes one deterministic tree:

- `lib/libNucleusHermes.a`, merged from the static libraries the VM and JSI
  link;
- `include/`, Hermes's and JSI's public headers;
- `bin/hermesc` and `bin/shermes`.

Its consumer fixture, `integration-tests/hermes-consumer`, links the
archive through a C++ test executable that evaluates source, loads bytecode
`hermesc` compiled, and calls a function in a unit `shermes` compiled to
native code.

Gate: on macOS, the consumer passes against the product; rebuilding
reproduces every output digest; the archive and both compilers report the
pinned release version.

## Phase 2 — Build Hermes on Linux

`hermes.release.linux-x86_64` builds the same tree under `bwrap` with the
Linux role's declared Clang and libc++ or libstdc++, matching the ABI the
Linux SDK's other static archives use, and the same options as macOS except
`Intl`, which Phase 3 adds. The consumer runs on Linux too.

Gate: on Linux x86_64, the consumer passes against the product, and
rebuilding reproduces every output digest.

## Phase 3 — Give Linux `Intl` over ICU

The fork gains `lib/Platform/Intl/PlatformIntlICU.cpp` and selects it in
CMake when `HERMES_ENABLE_INTL` is on and the target is neither Apple nor
Android: `Collator`, `DateTimeFormat`, `NumberFormat`, the locale functions,
and `String.prototype.localeCompare`, `toLocaleUpperCase`, and
`toLocaleLowerCase`, over ICU's C API (`ucol`, `udat`, `unum`, `uloc`,
`ucasemap`). It is offered upstream. The Linux role declares `libicu-dev`,
and the Linux build enables `Intl`. The Linux SDK names ICU among the
development packages a consumer installs.

Gate: Hermes's `Intl` test suite passes on Linux x86_64 as it does on macOS;
a consumer script formatting numbers, dates, and collation in `en-US`,
`de-DE`, and `ja-JP` prints the same output on both roles.

## Phase 4 — Build the development flavor

`hermes.development.<role>` builds the same tree with
`HERMES_ENABLE_DEBUGGER=ON`, adding the CDP agent and its debugger API to the
archive and headers. Every other option matches the release flavor, and both
flavors ship the same compilers, which the release flavor's tasks produce.

Gate: on both roles, the consumer passes against the development flavor; a
consumer test creates a CDP agent for a runtime, sends `Runtime.evaluate`
and `Debugger.enable`, pauses at a breakpoint, and resumes; the release
archive contains no debugger symbols.

## Phase 5 — Hand Hermes to the NitroUI platform

The NitroUI platform's runtime links each role's Hermes product, the release
flavor in release builds and the development flavor in development builds,
as Phase 2 of the [NitroUI platform plan](nitro-ui-platform-plan.md)
describes, and the [NitroUI SDK plan](nitro-ui-sdk-plan.md) ships each as a
binary target of its platform's SDK slice, with `hermesc` and `shermes` as
executable artifact bundles from the same build.

Gate: NitroUI platform Phase 2's gate passes against these products, and
`nm` finds no second copy of any Hermes symbol in a NitroUI application on
either role.
