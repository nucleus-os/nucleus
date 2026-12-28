# Hermes runtime plan

Status: active. Phases 1 through 5 land in
[NitroUI platform Phase 2](nitro-ui-platform-plan.md) after the native
Swift layout migration. Phase 5 verifies the runtime integration.
Phase 6 waits with the
[Windows Vulkan app host plan](../../platforms/windows/windows-vulkan-app-host-plan.md).
The [Wasm target](#webassembly-target) is deferred to
[optional Web delivery](nitro-ui-sdk-plan.md#optional-web-delivery).

## Invariant

Use Hermes `static_h` for NitroUI application JavaScript on native and
Web targets. Collider builds the runtime and matching compilers from
one pinned source. The browser still executes its loader and host bindings.

- **One source.** `third-party/hermes` is a gitlink to the `nucleus-os/hermes`
  fork, based on the revision NitroUI's `nitro-hermes` submodule pins. The
  fork carries only what Nucleus needs and upstream does not yet have, each
  change offered upstream. Moving NitroUI's pin moves this one in the same
  change.
- **One native build per role and flavor.** A `hermes.<flavor>.<role>` task builds
  the VM, its JSI implementation, and the host compilers `hermesc` and
  `shermes` in one upstream CMake build, so bytecode, Static Hermes units,
  and the runtime that loads them cannot disagree on their version, their
  bytecode format, or their build options. Cross-compilation reuses
  these host executables and builds the VM and JSI for the destination.
  Nothing else compiles Hermes.
- **Two flavors.** The release flavor carries no debugger. The development
  flavor carries Hermes's debugger and its Chrome DevTools Protocol agent,
  which the NitroUI platform's inspector serves. Every other option is the
  same in both.
- **Same JavaScript on every platform.** The same program sees the same
  built-ins, `Intl` included, with the same conformance, on every platform
  Nucleus builds for. Use the native system's locale and time-zone data
  on installed hosts and the browser's locale services on the Web.

## Current state

The [selected NitroUI release](nitro-ui-upstream-compatibility-plan.md#phase-1--reproduce-the-dependency-set)
uses `nitro-hermes` 0.6.1 at [563b73fc8684](https://github.com/facebook/hermes/tree/563b73fc868409b3b59ca77278b9fad963e507aa).
Its [Swift package](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-hermes/Package.swift)
builds `static_h` for Apple platforms with release string `260318099.0.0`. Its
manifest lists the sources and settings of the pinned revision by hand,
reaches C++'s exception and RTTI boundaries through `unsafeFlags`, links
Foundation, and always defines `NDEBUG`, so it has no debugger. Its host
compilers build separately through upstream CMake and ship as npm packages
for `darwin-arm64`, `darwin-x64`, `linux-x64`, and `win32-x64`, with `Intl`
disabled everywhere but macOS. At that revision Hermes implements `Intl` for
Apple platforms (`PlatformIntlApple.mm` over Foundation) and
Android (`PlatformIntlAndroid.cpp`, over Java), and for nothing else:
upstream deleted its unfinished ICU4C backend and the ICU dependency in
`5cf80e4e97`, and `HERMES_ENABLE_INTL=ON` is a configure error on any other
platform. Hermes's own Unicode layer, which serves normalization, case
conversion, and comparison when `Intl` is off, needs no ICU.

Collider uses the release compiler packages only to reproduce the
upstream layout bindings. No Nucleus target links Hermes. Compile every
unit for a shipping runtime again with that runtime's own compiler.

## Decisions

- **Upstream CMake, not the Swift package.** Hermes's own build system is the
  one its maintainers keep in step with its sources, and only it builds the
  runtime and the compilers together. The SDK ships Hermes as a binary
  target, so no consumer compiles it through SwiftPM, and the hand-kept
  source lists and `unsafeFlags` of `nitro-hermes` have nothing to serve.
  NitroUI's Apple applications keep their package; both build the same pin.
- **`Intl` on Linux over the system's ICU, loaded at runtime.** Linux gains a
  `platform_intl` backend in the fork that opens the distribution's ICU with
  `dlopen` and resolves its stable C API by probing the version suffix ICU
  appends to every symbol, as .NET does on Linux. That is the Linux
  counterpart of macOS's backend, which reads ICU's data through Foundation:
  the operating system owns the locale data and the time-zone rules and
  updates them, and the runtime links no ICU. The alternatives each break
  something:
  - Linking the distribution's ICU binds every binary to one ICU major
    version, since each symbol carries it, so an application built on one
    distribution fails to load on another.
  - Linking a pinned ICU statically adds tens of megabytes of data to every
    application and freezes the time-zone rules at build time, while
    governments change them several times a year.
  - ICU4X has no stable currency, unit, or compact number formatting yet,
    and brings a Rust toolchain into the build.
  - A JavaScript polyfill adds megabytes of locale data to every bundle and
    behaves differently from the native backend on macOS.
  - Leaving `Intl` off on Linux breaks the invariant.

  Upstream removed ICU to stop carrying a build and link dependency, which
  this backend does not add, so the fork offers it upstream on those terms
  and carries it whether or not upstream takes it.
- **Static archives.** Each role's runtime is one merged static archive with
  its public headers, as Skia is: an XCFramework on macOS and a static-library
  artifact bundle on Linux.

## WebAssembly target

Build Hermes and JSI for the [Web SDK](../../platforms/web/nucleus-web-platform-plan.md#phase-6--deliver-the-web-sdk)
from the same revision as the build host's `hermesc` and `shermes`.
Key the target on those tools, generated headers, runtime options, Wasm
ABI and toolchain. Compile the Static Hermes framework for that target.
Verify the final link with Swift, including memory ownership, C++ exception
handling and the loader's audited imports. Keep build tools off the client.

Run a Wasm build of the Phase 1 consumer in Chromium. Have application
bytecode call a JSI host function through a compiled framework unit.
Reject incompatible artifacts before evaluation. Check built-ins and
`Intl` against native cases, including locale and time-zone changes. Exercise the
development inspector and verify its absence from release. Repeatedly
create a runtime, grow its heap and dispose of it. Record live memory
and linear memory capacity separately. A standalone VM run leaves the
Swift integration unproved.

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
Linux role's declared `clang-21` against `libstdc++-15-dev`, the C++ library
the Linux Skia prebuilt and the Swift toolchain use, and the same options as
macOS except `Intl`, which Phase 3 adds. The consumer runs on Linux too.

Gate: on Linux x86_64, the consumer passes against the product, and
rebuilding reproduces every output digest.

## Phase 3 — Give Linux `Intl` over the system's ICU

The fork's `lib/Platform/Intl/PlatformIntlICU.cpp` implements every function
of `include/hermes/Platform/Intl/PlatformIntl.h` and nothing beyond it, as
the Apple backend does:

- **Loading.** On first use, one loader opens `libicuuc.so.N` and
  `libicui18n.so.N`, trying N from the newest ICU it knows down to the
  oldest it supports, ICU 74, and resolves each function it calls as
  `name_N` into one table. It builds against the declared `libicu-dev`
  headers with `U_DISABLE_RENAMING`, for their types and constants only, and
  links nothing but `libdl`. A host without a supported ICU fails runtime
  creation with an error that names ICU and the versions it tried, so `Intl`
  is never silently missing.
- **Locales.** `getCanonicalLocales` and every `supportedLocalesOf` keep the
  shared BCP 47 parser and `PlatformIntlShared.cpp` the Apple backend uses,
  and test availability against `uloc_countAvailable` and the per-service
  available-locale lists. The default locale is `uloc_getDefault`, which
  reads `LC_ALL`, `LC_MESSAGES`, and `LANG`, converted with
  `uloc_toLanguageTag`. The default time zone is `ucal_getDefaultTimeZone`,
  which reads `TZ` and `/etc/localtime`.
- **Case.** `toLocaleUpperCase` and `toLocaleLowerCase` use `u_strToUpper`
  and `u_strToLower` with the resolved locale, which supply the Turkish,
  Lithuanian, and Greek rules the locale-independent Unicode layer cannot.
- **`Collator`.** `ucol_open` with the resolved locale, `usage: "search"` as
  the `-u-co-search` keyword, `sensitivity` as strength and case level,
  `numeric` as `UCOL_NUMERIC_COLLATION`, `caseFirst` as `UCOL_CASE_FIRST`,
  and `ignorePunctuation` as shifted alternate handling; `compare` is
  `ucol_strcoll` over the UTF-16 strings as they are.
- **`DateTimeFormat`.** The resolved options become an ICU skeleton, which
  `udatpg_getBestPatternWithOptions` turns into a pattern honoring
  `hourCycle`, and `udat_open` formats it in the resolved time zone, which
  `ucal_getCanonicalTimeZoneID` canonicalizes, and calendar and numbering
  system. `dateStyle` and `timeStyle` map to ICU's styles. `formatToParts`
  walks a `ufieldpositer` and names each field as ECMA-402 does.
- **`NumberFormat`.** The resolved options become an ICU number skeleton
  (style, currency and its display, unit and its display, notation and
  compact display, sign display, grouping, and the digit options) for
  `unumf_openForSkeletonAndLocale`; `format` and `formatToParts` read a
  `UFormattedNumber`, the parts through `ucfpos`.
- **Build.** The fork's CMake selects the backend when `HERMES_ENABLE_INTL`
  is on and the target is neither Apple nor Android, in place of the
  configure error. The Linux role declares `libicu-dev`; the Linux release
  and development flavors enable `Intl`.
- **Runtime requirement.** The Linux SDK and the Linux session contract name
  ICU 74 or newer as a runtime requirement beside Vulkan and Wayland, and the
  [Linux distribution plan](../../distribution/linux-package-distribution-and-update-plan.md)'s
  packages depend on it.
- **Upstream.** The fork offers the backend upstream: it is runtime-loaded,
  so Hermes takes on no build or link dependency, and it implements the case
  functions whose absence condemned the deleted backend.

`test.hermes-intl.<role>` runs Hermes's `test/hermes/intl` suite and
test262's `intl402` directory, at the test262 revision Hermes's own CI pins,
through `utils/test_runner.py --test-intl` against the `hermes` binary of the
same build, on both roles. Apple-only tests (`*-apple.js`) run on macOS
only. Each role's skip list is part of its key, so a change to it reruns
the lane.

Gate: on Linux x86_64 the runtime starts against Ubuntu 26.04's ICU and
against ICU 74, and fails runtime creation with the named error where ICU is
absent; `test.hermes-intl.linux-x86_64` passes every `intl402` test
`test.hermes-intl.macos-arm64` passes, except tests whose expected output
depends on CLDR data newer than ICU 74's, each listed with the CLDR change it
waits on; a consumer script whose output CLDR has kept stable since ICU 74
(grouped and percent numbers, `en-US` and `de-DE` dates with fixed time
zones, Turkish case mapping, and `de` phonebook collation) prints the same
output on both roles.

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

## Phase 6 — Build Hermes on Windows

This phase runs as part of the NitroUI phase of the
[Windows Vulkan app host plan](../../platforms/windows/windows-vulkan-app-host-plan.md), and waits
with it.

`hermes.release.windows-x86_64` and `hermes.development.windows-x86_64` build
the same tree with the Windows role's `clang-cl` against the MSVC STL, with
the same options as the other roles, producing `NucleusHermes.lib`,
`hermesc.exe`, and `shermes.exe`. `Intl` uses Phase 3's backend through a
second loader: Windows 10 1903 and later carry ICU as `icu.dll`, whose C API
is unversioned, so the loader opens it with `LoadLibraryExW` from the system
directory and resolves the same functions without a version suffix. The
consumer and `test.hermes-intl.windows-x86_64` run on the Windows role.

Gate: on a GitHub-hosted Windows runner, the consumer passes against both
flavors, rebuilding reproduces every output digest, and
`test.hermes-intl.windows-x86_64` passes every `intl402` test the macOS lane
passes, except tests listed with the CLDR change they wait on.
