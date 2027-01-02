# Hermes runtime plan

Status: active. Phases 1 through 4 are complete. Phase 5 is next: it
verifies runtime integration once
[NitroUI platform Phase 2](nitro-ui-platform-plan.md)'s runtime links these
products. The Swift interaction reference can proceed alongside it.
Phase 6 waits with the
[Windows Vulkan app host plan](../../platforms/windows/windows-vulkan-app-host-plan.md).

## Invariant

Use Hermes `static_h` for NitroUI application JavaScript on installed
hosts. Collider builds the runtime and matching compilers from one
pinned source. The [Web host](nitro-ui-platform-plan.md#web-host) uses
the browser's JavaScript engine and has no Hermes target.

- **One source.** `third-party/hermes` is a gitlink to the `bitmeadowhq/hermes`
  fork, based on the revision NitroUI's `nitro-hermes` submodule pins. The
  fork carries only what Bitmeadow needs and upstream does not have, as
  commits over that revision. Moving NitroUI's pin rebases them and moves
  this one in the same change.
- **One native build per role and flavor.** A `hermes.<flavor>.<role>` task
  builds the VM and JSI with upstream CMake. The release build also produces
  the host compilers `hermesc` and `shermes` for both flavors. Verify both
  runtimes accept the same bytecode and Static Hermes units and reject
  incompatible inputs before loading. Cross-compilation reuses
  these host executables and builds the VM and JSI for the destination.
  Nothing else compiles Hermes.
- **Two flavors.** The release flavor carries no debugger. The development
  flavor carries Hermes's debugger and its Chrome DevTools Protocol agent,
  which the NitroUI platform's inspector serves. Every other option is the
  same in both.
- **Consistent built-ins.** Qualify the same built-ins, including `Intl`,
  across installed hosts. Use the operating system's locale and time-zone
  data. Replay the portable cases against the browser's own implementation
  during [Web delivery](nitro-ui-sdk-plan.md#optional-web-delivery).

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

Collider builds the release and development trees for macOS and Linux from
the fork, which is three commits over that revision: the Linux `Intl`
backend of Phase 3.
Collider uses the release compiler packages only to reproduce the
upstream layout bindings. No Bitmeadow target links Hermes. Compile every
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
  this backend does not add. The fork carries it and does not offer it
  upstream.
- **Static archives.** Each role's runtime is one merged static archive with
  its public headers, as Skia is: an XCFramework on macOS and a static-library
  artifact bundle on Linux.

## Phase 1 — Build Hermes on macOS

`third-party/hermes` joins the repository as a gitlink to `bitmeadowhq/hermes`
at NitroUI's pin, with no fork changes yet. `hermes.release.macos-arm64`
configures upstream CMake from that tree with pinned CMake and Ninja,
`HERMES_ENABLE_DEBUGGER=OFF`, `HERMES_ENABLE_INTL=ON`, the JIT and
Boost.Context off, the release string NitroUI gives the pin, and the
deployment target the macOS role declares. It builds the VM, JSI, the
internal Static Hermes unit, `hermesc`, and `shermes`, and writes one
deterministic tree:

- `lib/libBitmeadowHermes.a`, merged from the static libraries the VM and JSI
  link;
- `include/`, Hermes's and JSI's public headers, and the headers a unit
  `shermes` compiled includes, which the compiler lists from `static_h.h`;
- `bin/hermesc` and `bin/shermes`. `shermes` can also compile a unit to a
  program itself, and upstream embeds the building compiler and the build's
  include and library directories for that. The tree's `shermes` keeps the
  compiler's `PATH` name and no directory, so it names no build host: its
  users compile the C it emits with their own toolchain.

`test.hermes-consumer.macos-arm64` builds the consumer fixture,
`integration-tests/hermes-consumer`, against that tree alone: a C++
executable that evaluates source, loads bytecode `hermesc` compiled, and
calls a function in a unit `shermes` compiled to native code.

Gate: on macOS, the consumer passes against the product; rebuilding
reproduces every output digest; the runtime and `hermesc` report the pinned
release version. `shermes` prints no release version at this revision, so
the runtime that loads its unit answers for it.

Complete. The consumer passes on the Mac Studio and in hosted CI, and
`collider build --reproduce` on the Mac Studio rebuilt both flavors' trees
to the digests hosted CI stored. The first comparison differed in one
string: upstream asks the building machine for the triple its compilers
report, and a Mac answers with its kernel's version. Each role's recipe
names the triple instead.

## Phase 2 — Build Hermes on Linux

`hermes.release.linux-x86_64` builds the same tree under `bwrap` in the
`JavaScript` environment with the Linux role's declared `clang-21` against
`libstdc++-15-dev`, the C++ library the Linux Skia prebuilt and the Swift
toolchain use, and the same options as macOS. The consumer runs on Linux
too.

Gate: on Linux x86_64, the consumer passes against the product, and
rebuilding reproduces every output digest.

Complete. The consumer passes on the workstation and in hosted CI, and
`collider build --reproduce` on the workstation rebuilt both flavors' trees
to the digests hosted CI stored. The first comparison differed in `shermes`
alone, which held each host's build directories; the tree has named no host
since.

## Phase 3 — Give Linux `Intl` over the system's ICU

The fork's `lib/Platform/Intl/PlatformIntlICU.cpp` implements every function
of `include/hermes/Platform/Intl/PlatformIntl.h` and nothing beyond it, as
the Apple backend does:

- **Loading.** On first use, one loader opens `libicuuc.so.N` and
  `libicui18n.so.N`, trying N from the newest ICU it knows down to the
  oldest it supports, ICU 74, and resolves each function it calls as
  `name_N` into one table. It builds against the declared `libicu-dev`
  headers with `U_DISABLE_RENAMING`, for their types and constants only, and
  links nothing but `libdl`. On a host without a supported ICU, creating a
  runtime stops the process with Hermes's fatal error, which names ICU and
  the versions it tried, so `Intl` is never silently missing.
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
  `hourCycle`, and `udat_open` formats it in the resolved time zone,
  calendar and numbering system. `dateStyle` and `timeStyle` map to ICU's
  styles. `formatToParts` walks a `ufieldpositer` and names each field as
  ECMA-402 does. Where the Apple backend departs from ECMA-402 this one
  follows the specification: `hour12: false` resolves to `h23`,
  `resolvedOptions().timeZone` keeps the identifier it was given in the
  time-zone database's casing instead of its canonical zone, and the
  Gregorian calendar is proleptic. It leaves out three things: the
  `relatedYear` part, which ICU's stable API does not report; offset time
  zones such as `+03:00`; and rejecting ICU's legacy zone names such as
  `ACT`.
- **`NumberFormat`.** The resolved options become an ICU number skeleton
  (style, currency and its display, unit and its display, notation and
  compact display, sign display, grouping, and the digit options) for
  `unumf_openForSkeletonAndLocale`; `format` and `formatToParts` read a
  `UFormattedNumber`, the parts through `ucfpos`.
- **Build.** The fork's CMake selects the backend when `HERMES_ENABLE_INTL`
  is on and the target is neither Apple nor Android, in place of the
  configure error. The Linux role declares `libicu-dev` in its own
  environment tree, which only Hermes's tasks read; the Linux release and
  development flavors enable `Intl`.
- **Runtime requirement.** The
  [Linux ABI contract](../../architecture/bitmeadow-runtime-architecture.md#linux-abi-contract)
  names ICU 74 or newer beside Vulkan and Wayland, and each package of the
  [Linux distribution plan](../../distribution/linux-package-distribution-and-update-plan.md)
  that carries Hermes depends on it. The Linux SDK names it when
  [SDK Phase 1](nitro-ui-sdk-plan.md#phase-1--export-the-nitroui-platform)
  exports Hermes.
- **Fork.** The backend is three commits over NitroUI's pin and stays in the
  fork. Beside the backend's own file it changes eight of upstream's, by 72
  lines in all: the `Intl` CMake list; the declaration, the call and the two
  other platforms' empty definitions for reporting a missing ICU; the shared
  locale source; one test's requirement; and the skip list. A new pin
  rebases those.

`test.hermes-intl.<role>` builds the pinned source with upstream's test
suite and runs Hermes's `test/hermes/intl` suite through upstream's `lit`
and test262's `intl402` directory, at the test262 revision Hermes's own CI
pins, through `utils/test_runner.py --test-intl`, against the `hermes`
program of that build, on both roles. Apple-only tests (`*-apple.js`) run
on macOS only. The skip list is part of the pinned source, so a change to
it reruns the lane.

Gate: on Linux x86_64 the runtime starts against Ubuntu 26.04's ICU and
against ICU 74, and fails runtime creation with the named error where ICU is
absent; `test.hermes-intl.linux-x86_64` passes every `intl402` test
`test.hermes-intl.macos-arm64` passes, except tests whose expected output
depends on CLDR data newer than ICU 74's, each listed with the CLDR change it
waits on; a consumer script whose output CLDR has kept stable since ICU 74
(grouped and percent numbers, `en-US` and `de-DE` dates with fixed time
zones, Turkish case mapping, and `de` phonebook collation) prints the same
output on both roles.

Complete, at fork revision `9f6386279`.

| Check | Result |
| --- | --- |
| `test.hermes-intl.linux-x86_64`, ICU 78.2 of the pinned Ubuntu 26.04 environment | Upstream's suite passed 13 tests, with the 3 Apple-only ones unsupported. Of `intl402`'s 3,167 tests 270 passed and none failed; upstream's skip list holds the rest. |
| `test.hermes-intl.macos-arm64` on the Mac Studio | Upstream's suite passed 15 tests. 268 `intl402` tests passed and none failed. Linux passes those and the two `Collator` tests upstream skips on Apple platforms, so no test waits on a CLDR change. |
| ICU 74.2, Ubuntu 24.04's `libicu74`, with the workstation's ICU hidden | The consumer passed, its `Intl` script included. |
| No ICU, the workstation's hidden | The consumer stopped with "Intl requires ICU 74 or newer, and this system has none: tried libicuuc.so.N and libicui18n.so.N for every N from 99 down to 74." |
| `test.hermes-consumer` on both roles | The `Intl` script printed the fourteen lines of `intl.expected` on each. |

The release tree's programs and a consumer linked against it name no ICU
library among their dependencies. ICU 75, 76 and 77 have no run on record.

## Phase 4 — Build the development flavor

`hermes.development.<role>` builds the same tree with
`HERMES_ENABLE_DEBUGGER=ON`, adding the CDP agent and its debugger API to the
archive and headers. Every other option Collider passes matches the release
flavor; upstream's memory instrumentation follows the debugger, which the
agent's heap profiler needs. Both flavors ship the same compilers, which
the release flavor's tasks produce, so the development tree holds none.

- **Headers.** The tree adds the headers an inspector includes,
  `hermes/cdp/CDPAgent.h` and `hermes/cdp/CDPDebugAPI.h`, and the three
  those read. The agent's other headers read Hermes's internals and stay
  out.
- **One macro.** `hermes/AsyncDebuggerAPI.h` and `hermes/DebuggerAPI.h`
  declare the debugger's classes when `HERMES_ENABLE_DEBUGGER` is defined
  and empty ones of the same names when it is not. An embedder that
  compiled the wrong ones against an archive would link and then
  misbehave. The development tree's copies define the macro themselves, so
  they declare what its archive holds whatever the embedder defines. The
  release tree's are upstream's bytes.

`test.hermes-consumer-development.<role>` runs the consumer against the
development tree with the release tree's compilers. It also builds an
inspector against that tree, defining nothing for the debugger. Each
consumer checks its archive's symbols: the development archive defines the
debugger's, and the release archive none.

Gate: on both roles, the consumer passes against the development flavor; a
consumer test creates a CDP agent for a runtime, sends `Runtime.evaluate`
and `Debugger.enable`, pauses at a breakpoint, and resumes; the release
archive contains no debugger symbols.

Complete. On the workstation and the Mac Studio both consumers pass. The
inspector received 42 for `6 * 7`, a breakpoint resolved to its line, a
pause at that line while the script was unfinished, the debugger's own
answer that it was paused, and the script's end after `Debugger.resume`.
Compiled with upstream's headers and no macro against the same archive, the
inspector fails at the debugger's own answer, which is what the tree's
headers prevent. The release archive defines no symbol of the agent, the
asynchronous debugger or the VM's debugger; the one debugger class it
defines is the task runner upstream compiles into every build.

## Phase 5 — Hand Hermes to the NitroUI platform

The NitroUI platform's runtime links each role's Hermes product, the release
flavor in release builds and the development flavor in development builds,
as Phase 2 of the [NitroUI platform plan](nitro-ui-platform-plan.md)
describes. Record the source, compiler and runtime identities together for
the [installed release comparison](nitro-ui-native-qualification.md).
[SDK Phase 1](nitro-ui-sdk-plan.md#phase-1--export-the-nitroui-platform)
exports the verified pair of flavors and their shared tools.

Gate: NitroUI platform Phase 2's gate passes against these products, and
`nm` finds no second copy of any Hermes symbol in a NitroUI application on
either role.

## Phase 6 — Build Hermes on Windows

This phase runs as part of the NitroUI phase of the
[Windows Vulkan app host plan](../../platforms/windows/windows-vulkan-app-host-plan.md), and waits
with it.

`hermes.release.windows-x86_64` and `hermes.development.windows-x86_64` build
the same tree with the Windows role's `clang-cl` against the MSVC STL, with
the same options as the other roles, producing `BitmeadowHermes.lib`,
`hermesc.exe`, and `shermes.exe`. `Intl` uses Phase 3's backend through a
second loader: Windows 10 1903 and later carry ICU as `icu.dll`, whose C API
is unversioned, so the loader opens it with `LoadLibraryExW` from the system
directory and resolves the same functions without a version suffix. The
consumer and `test.hermes-intl.windows-x86_64` run on the Windows role.

Gate: on a GitHub-hosted Windows runner, the consumer passes against both
flavors, rebuilding reproduces every output digest, and
`test.hermes-intl.windows-x86_64` passes every `intl402` test the macOS lane
passes, except tests listed with the CLDR change they wait on.
