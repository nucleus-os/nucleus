# Nucleus runtime architecture

This document is a current architecture reference, not an implementation diary.

## Invariants

- Nucleus supports exactly two desktop platforms: macOS 27 or newer on Apple
  silicon, and Linux on x86_64: systemd distributions with glibc 2.43 or newer,
  with Ubuntu 26.04 LTS as the baseline the build links against, packaged for
  APT, DNF, and pacman. Android supports arm64. Windows 11 on x86_64 is planned
  and deferred by the
  [Windows Vulkan app host plan](windows-vulkan-app-host-plan.md), built
  natively on Windows. Intel Macs and Linux and Windows on arm64 are not supported
  targets; the [Linux x86_64 build host plan](collider-architecture.md)
  retires the Linux arm64 build.
- The root `Package.swift` owns every first-party runtime target.
- Collider is a separate build-tool package with a reusable engine at `collider/engine/`.
- Runtime processes exchange typed capabilities and narrow protocols, not ambient global state or unvalidated dictionaries.
- GPU resources stay GPU-resident through rendering, cross-process presentation, Android integration, capture, and scanout whenever the platform contract permits it.
- One owner exists for each lifecycle, file descriptor, GPU object, process, session coordinate, and persisted artifact.

## Runtime graph

```text
nucleus-session
  └─ nucleus-session-supervisor
       ├─ NucleusCompositor
       │    ├─ Wayland server and desktop policy
       │    ├─ Nucleus render server
       │    └─ DRM/KMS presentation
       ├─ NucleusShell
       │    ├─ NucleusUI product surfaces
       │    ├─ Wayland client/input/render runtime
       │    └─ Linux service projections
       └─ installed Android package capability
            ├─ privileged LXC launcher
            ├─ Android 17 userspace
            └─ graphics broker and display host
```

The supervisor starts the compositor first, waits for typed physical-presentation readiness, then starts the shell and selected installed capabilities. The base runtime has no Android binaries or declaration; the architecture-matched `nucleus-android` native package contributes its declaration through the external capability registry. Required child failure retires the complete session. Shutdown proceeds from optional services to shell to compositor so producers stop before consumers disappear.

## Package graph

`core/` owns portable render/UI code and the Android application host. `react-native/` owns Hermes, Fabric, and RN bridges. `compositor/` owns Wayland/DRM policy and presentation. `shell/` owns first-party desktop product UI. `engine/` owns the real-time 3D engine behind `NucleusEngine`. `config/`, `session/`, and `platform-linux/` own shared service and platform contracts. Collider consumes the root package only through `NucleusSessionProtocol`.

There is one opinionated build: every integration compiles, with no profiles or feature flags.

A platform-specific target is reached only through dependencies conditioned on its platforms, and its sources also compile to nothing on every other platform: Swift files sit under `#if os(Linux)` (`#if os(Linux) || os(Android)` for the Vulkan renderer), and C sources and public headers under `#if defined(__linux__) && !defined(__ANDROID__)`, since Clang defines `__linux__` for Android as well. SwiftPM conditions dependency edges but not targets, and a build for another platform may still plan a conditioned target, so the guard keeps a macOS build correct whatever the build system plans. The Wayland generator emits the guard on client dispatch, and Collider's Wayland generation adds it to `wayland-scanner`'s protocol sources.

Third-party source lives in submodules the monorepo root manages; first-party package directories are never submodules. A submodule that needs first-party patches points at a genuine upstream fork under `nucleus-os`, and Collider validates submodules but never mutates them.

Supported external Swift source products are `Nucleus`, `NucleusDesktop`, `NucleusEngine`, `NucleusReactRuntime`, `NucleusFoundation`, and `NucleusSessionProtocol`. First-party cross-module APIs use `package` visibility. Dynamic libraries define deployment boundaries but do not automatically widen source API.

### Swift and C++ boundary

Every Swift target sets `.interoperabilityMode(.Cxx)`; there is no non-C++ tier, so which module may import which is never a build question. First-party C and C++ shims are SwiftPM C targets with module maps, and C++ libraries (Skia Graphite, ReactCommon, Hermes, folly) are reached through C++ interop. Keeping C++ types out of Swift domain models is held by review rather than by the module graph: the boundary carries opaque handles, scalars, and value structs of those.

- **Callbacks into Swift.** A Swift→C++ callback seam is a `std::function` typedef in the public header, which Swift satisfies with `.init { … }` over a thick closure (`MountingObserver.hpp`, `ReactRuntimeHostFacade.hpp`, `TextLayoutManager.hpp`, `TurboModuleRegistry.hpp`). Swift implements a C++ virtual interface through an abstract base in the header and a bridge subclass holding those closures, either file-local behind a `noexcept` factory returning `shared_ptr` (`SwiftMountingObserverBridge.cpp`) or constructed directly (`NucleusPlatformTimerRegistry`).
- **No manual context.** A first-party seam carries no `void *` context, no paired release callback, and no `@convention(c)` trampoline: `std::function` owns its captures and destroys them. That destruction can run arbitrary Swift deinitializers, so a replaced or cleared callable drops outside any lock the seam holds.
- **C function pointers** are correct only where an external C library demands a function-pointer table (libwayland listeners, libdrm event handlers, PAM conversations). Seams Swift owns end to end stay Swift protocols (`RenderUploadSink`). Genuine Swift→C entry points (the JNI and headless-test harnesses) use `@c` / `@c @implementation`.
- **C headers parse as C++.** A first-party C header declaring a non-inline function wraps it in `extern "C"`, or callers emit mangled references the C implementation never defines, which fails at link time. `static inline` façades (`NucleusLinuxDBusC.h`) need no guards.
- **Exceptions stop at the boundary.** Swift cannot catch C++ exceptions, so an entry point into a throwing C++ library is `noexcept` with an internal catch-all.

## Rendering and presentation

The retained render model and renderer are platform-neutral. Platform presenters supply window/swapchain or DRM targets and explicit synchronization. The Linux compositor composes Wayland surfaces, attempts direct scanout only when all correctness gates pass, and falls back to composition without changing client-visible semantics.

The shell uses the same render core through Wayland WSI. Android application hosting uses an Android Vulkan swapchain. The Android desktop runtime exports broker-owned buffers to the compositor with explicit acquire/release synchronization. No supported path copies a full framebuffer through CPU memory each frame.

### React Native animation frames

Each React runtime coalesces JavaScript `requestAnimationFrame`, native
animation, and Reanimated and Worklets frame demand into one outstanding
one-shot request through `NucleusAnimationFrameClock`. Ordinary JavaScript
timers use `NucleusPlatformTimerRegistry`. Presentation callbacks deliver
timestamps.

### React Native threads

Each React Native runtime runs JavaScript on a thread of its own, as React
Native's iOS and Android hosts do; the main actor never runs JavaScript and
never waits for it. The JavaScript thread owns the Hermes runtime: bundle
evaluation, TurboModules, timers, `requestAnimationFrame` callbacks, Fabric's
commits and layout, and the inspector's runtime work. The main actor owns
mounted views, presentation frames, and Reanimated's UI worklet runtime, so
the Worklets UI scheduler dispatches to the main actor. Fabric's transactions
are captured on the JavaScript thread as they commit and applied on the main
actor by the thread-safe mount consumer. The main actor reaches JavaScript
only by queuing work on the JavaScript thread; the JavaScript thread reaches
the main actor through the runtime's main queue. A runtime paused in the
debugger stops only its JavaScript thread. The
[NitroUI platform plan](nitro-ui-platform-plan.md) replaces this threading
model with React on the main actor and deletes it in its Phase 10.

### React Native modules

First-party modules are C++ TurboModules registered in `ReactRuntimeHost`,
until Phase 10 of the [NitroUI platform plan](nitro-ui-platform-plan.md)
deletes React Native. A module is behaviorally implemented, deliberately absent
so its first consumer fails clearly, or platform-inapplicable behind React
Native's platform guard; no module registers a fake success implementation to
satisfy `getEnforcing`. Each registration carries a headless Hermes lookup and
behavior test.

### React Native networking

Networking and WebSocket use React Native's portable C++ `NetworkingModule`
and `WebSocketModule`; Nucleus supplies only the platform transports, the Blob
contract, and loader integration, never parallel request or socket semantics.

- **Delivery.** Callbacks enter Hermes only through the runtime's
  `CallInvoker`. Network threads never touch JavaScript, UI, Fabric, or
  renderer state.
- **Transport ownership.** One runtime-owned AsyncHTTPClient and NIOWebSocket
  transport shares SwiftNIO's singleton event-loop group behind a typed C++
  façade. Requests cross by value, `std::function` captures own transport and
  callback lifetimes, and request and socket tokens own cancellation. The
  runtime owns its cookie jar. Every request, stream, socket, callback, and
  retained buffer is cancelled and released at runtime shutdown.
- **Bounds.** Blob data is capped at 64 MiB per runtime, multipart assembly at
  64 MiB, and a WebSocket message at 16 MiB.

On Wayland, the window arms and commits a `wl_surface.frame` callback and
releases it before delivery so the consumer can rearm. Cancellation and window
closure destroy the proxy. The clock anchors protocol milliseconds to monotonic
time and handles wraparound without moving backwards. A replacement source can
satisfy demand left pending after a failed request.

On Android, the existing Choreographer frame loop delivers its nanosecond
timestamp through `NucleusPresentationFrameRelay`. Stop, surface loss, and
teardown cancel pending callbacks before releasing the surface or runtime.
Repeated start and replacement notifications coalesce.

## Session and configuration

The launcher owns XDG roots, the private runtime directory, private session bus, standard environment coordinates, and immutable launch configuration. The compositor owns the Wayland socket and display state. The shell receives no privileged Wayland identity.

The configuration service is the only reader/writer of the user desktop JSON document. It validates `NucleusConfiguration` and publishes typed render-server and shell projections with epoch/generation identity. Invalid reloads preserve the last valid generation.

## Product identity

Each deployable name has one definition, and every producer and consumer reads
it there: product and display names, executable and library basenames,
systemd units, the reverse-DNS identifier, the environment-variable prefix,
package names, and owned filesystem leaves. Call sites ask for a semantic
location -- the configuration file, runtime installation metadata, the session
capability directory, a cache root -- and never append `nucleus`, `.nucleus`,
`share/nucleus`, or a basename themselves. Swift consumers share one
`package`-visible definition; the Android Gradle and JNI build reads one
constants file generated from it. Centralization does not mean
configurability: the definition is not a rebranding switch.

| Class | Treatment |
|---|---|
| Supported Swift API (`Nucleus`, `NucleusDesktop`, `NucleusEngine`, `NucleusReactRuntime`, `NucleusFoundation`, `NucleusSessionProtocol`) | Branded; it is the namespace clients discover. Declarations inside do not repeat `Nucleus` without a real ambiguity. |
| Other source or binary contracts (`NucleusConfig`, `NucleusControlProtocol`, `dev.nucleus.android`, `libnucleus-android.so`) | Renamed only through an explicit API or ABI migration. |
| User-facing and installed identity (the `nucleus` command, `NucleusCompositor`, `NucleusShell`, `nucleus-session`, systemd units, `share/nucleus`) | Branded, read from the one definition. |
| Developer tools (`collider` and its packages) | Their own product contract. |
| Internal implementation | Domain names (`RuntimeInstallation`, `SessionCapability`), never a product prefix to show ownership. |
| Specification and upstream names (XDG, D-Bus, Wayland, Vulkan) | Preserved exactly. |

Protocol-local names stay neutral where their boundary already disambiguates
them: `control.sock`, `wayland-0`, `environment.sh`. A rename migrates
persisted user state once or resets it; caches and checkout-local state reset,
runtime state never migrates, and no aliases or dual reads are added.

## Toolchains and artifacts

macOS uses Xcode, and the Mac runs no containers. Linux x86_64 builds
natively with the official Swift.org toolchain inside Collider's bubblewrap
sandbox on Ubuntu 26.04, and Android builds in the same Linux x86_64 role with
the official Android Swift SDK; CI runs both on GitHub-hosted runners as the
[hosted CI plan](hosted-ci-plan.md) describes. Nucleus never builds a Swift
compiler, Swift driver, LLVM, Clang, a Swift runtime, or Linux host tools, and
there is no builder image or target Swift SDK. Collider provisions the
render/RN native SDKs under the user cache.

The React Native JavaScript workspace under `react-native/` uses Bun and `bun.lock`; no other package manager reads or rewrites it. Its exact published `react-native` package supplies the JavaScript runtime, generated TypeScript declarations, codegen scripts, ReactCommon, and the generated FBReactNativeSpec sources. The matching unmodified React Native gitlink supplies only `ReactCxxPlatform`, which the npm package omits, and the separate Hermes checkout supplies the engine Nucleus compiles. Dependency fixes are Bun patches (`patchedDependencies`, created with `bun patch`), never edits to the vendored tree.

The native C++ stack is staged into per-target SDK roots such as `nucleus-native-sdk/linux-x86_64`, split into `render` (owned by `core/`), `rn` (owned by `react-native/`), and `wayland` (owned by `swift-wayland/`). Skia, Wayland, Hermes, React Native C++, and their compiler caches build in component- and target-specific Collider workspaces; only finished libraries, generated public headers, pkg-config metadata, and required host tools enter the staged SDK.

Collider owns declared task graphs, planning, execution, artifact identity, locks, and records. Underlying build systems retain their own incremental state. Source submodules are validated pinned inputs and are never mutated by Collider.

Collider installs one executable on each host. `ColliderCLI` owns the single
root grammar and process lifecycle, and `ColliderWorkspaceCommands` owns
checkout-oriented commands and catalog construction. On Linux,
`ColliderLinuxOperations` adds installed-session and Linux development
operations. Recipe modules own Linux-target artifact actions.

```text
Collider executable
  └─ ColliderCLI
       ├─ ColliderWorkspaceCommands
       └─ ColliderLinuxOperations [Linux only]
            └─ ColliderWorkspaceCommands
```

There is no reverse dependency, runtime command registration, or second
platform-specific executable. The macOS command exposes only checkout
operations.

The single root runtime package contains Linux
system-library targets, but pkg-config discovery for those targets is enabled
only when SwiftPM evaluates the manifest on Linux. Planning the Collider package
on macOS neither searches for those Linux packages nor compiles their targets.
Linux builds resolve their system libraries natively from the Ubuntu 26.04
host inside the sandbox.

Collider recipes declare typed actions, inputs, outputs, execution placement,
filesystem effects, and locks. Planning lowers those declarations into one
deterministic DAG. The runtime schedules ready tasks through bounded lightweight
host and sandbox lanes plus one host-exclusive barrier that runs without other
work. Shared reads and exclusive writes prevent overlapping filesystem effects
across every lane. The runtime emits
structured run records and validates declared outputs before recording
successful task state. Actions
cannot construct nested execution graphs or bypass the runtime's process,
sandbox, lock, record, or artifact ownership. The download manager keeps only
resumable transfer state in `ColliderDownloads`; after verification, recipes move
the bytes into their component-owned destinations. Collider does not snapshot
generated or extracted outputs into a second cache.

## Storage ownership and lifecycle

The resolved component catalog is Collider's sole generated-storage inventory.
Each declaration identifies its component owner, task or runtime producers,
storage class, safety root, cleanup policy, active-generation link, inactive
rollback count, and candidate naming convention. Catalog validation rejects
removable storage that overlaps source or identity data, lies outside its safety
root, or lacks the producer locks needed to mutate it.

Source and identity data are never cleanup candidates. Incremental build roots
remain until `collider clean <component>` explicitly removes the selected
component's declared roots. Run records use bounded retention. Only declarations
with an explicit prune policy participate in `collider cache prune`; ordinary
build and test operations perform only bounded candidate and generation
retention cleanup.

Publication validates a complete candidate before installing an immutable
generation and atomically replacing its activation symlink. Retention preserves
the active generation and the declaration's exact number of inactive rollback
generations. Rolling back is the same atomic activation operation pointed at a
retained generation. Interrupted publication never exposes partial output.

`clean` and `cache prune` derive their mutation locks from the resolved producer
tasks and acquire them through the task runtime. Runtime-owned removable state
without a shared lock is invalid. These are kernel file locks, so task
cancellation or process death releases ownership without a stale lease or manual
repair. Status is observational and tolerates entries disappearing during a
concurrent prune.

Collider resolves caches, artifacts, and logs through the conventional
per-user storage layout of the host it runs on; `collider cache status`
reports the catalog declarations.

Run terminalization retains the newest 20 terminal records and the newest failed
record in addition, while never treating an active run as reclaimable. Explicit
cache pruning uses the same selection policy with its requested retention count.

Host Swift actions always invoke SwiftPM with the `swiftbuild` build system;
SwiftPM and llbuild exclusively own source-level incrementality. Collider asks
SwiftPM for its public bin path and exposes it to downstream tasks through a
stable Collider-owned products link rather than reconstructing SwiftPM's private
scratch layout.

Linux builds run the official Swift 6.4 toolchain and its SwiftPM natively
on x86_64 inside the bubblewrap sandbox, with no persistent workspace, overlay,
or translated host compiler. Android builds in the same Linux x86_64 role from
the official Android Swift SDK artifact.

### C++ standard library

Every platform builds Nucleus with its stock Swift toolchain and that
toolchain's own C++ standard library: libc++ on Apple platforms and Android,
the MSVC STL on Windows, and libstdc++ on Linux. Nucleus compiles no Swift
runtime of its own; Linux uses the official swift.org runtime. Swift's C++
interoperability is built against each platform's own standard library, and a
prebuilt C++ library links only into a build that uses the same one, so a
third-party application builds against the published Nucleus SDK with
`swift build` and any stock Swift 6.4 toolchain, exactly as on macOS.

Nothing validates which C++ standard library a binary links: each platform's
toolchain selects its own, and the runtime ELF ownership check fails on any
library no contract owns. On Linux, `libstdc++.so.6` and `libgcc_s.so.1` are
host-owned. The libstdc++ floor is Ubuntu 26.04's link-time library, that of
its default compiler GCC 15, not its newest runtime: Ubuntu ships each GCC's
own `libstdc++.so` in `gcc/<triple>/<version>`, so a stock `swift build` links
only the symbols GCC 15 defines even though the installed `libstdc++.so.6` is
GCC 16's. Every prebuilt C++ library the SDK ships compiles against GCC 15's
headers.

Chromium and CEF are the exception inside their own boundary: CEF links its
private libc++ and exposes only a C ABI.

#### Locks

Nucleus guards shared state with `NucleusSynchronization.Lock`, never
`Synchronization.Mutex`. On Linux, `Mutex` acquires a contended lock in the
standard library's uninstrumented slow path (`_lockSlow` is not emitted into
client code), so ThreadSanitizer cannot see the acquire and reports every
contended section as a race. `Lock` is `pthread_mutex_t` on Linux and Android
and `os_unfair_lock` on Apple platforms, both of which the sanitizer
intercepts, so a race it reports under a `Lock` is real. Its `withLock` has
`Mutex`'s shape. `Atomic` and the rest of `Synchronization` remain in use.

### Linux ABI contract

Nucleus produces one Linux runtime artifact, for x86_64, and that same
artifact runs unchanged on every supported distribution. Distribution packages
install that artifact and satisfy its host integration requirements; they never
select a different build, patch Nucleus, or add a distribution-specific runtime
path. Linux arm64 is not a supported target.

The supported Linux platform requires x86_64; glibc 2.43 or newer, the ABI of
Ubuntu 26.04 LTS; DRM/KMS, GBM, udev, and libinput; a Vulkan loader and a
driver satisfying Nucleus's required Vulkan features; Wayland and Xwayland;
libseat with seatd or logind; D-Bus; PAM; and systemd user services. Systemd is
part of the platform contract; a non-systemd distribution needs a concrete
product requirement and a direct replacement of the systemd-dependent session
and D-Bus transport boundary, not an alternate code path. Ubuntu 26.04 LTS is
the baseline and the release checked on real hardware; Fedora and Arch are
checked in hosted CI `container:` jobs. Ubuntu 24.04 and earlier, Debian 13, and RHEL 10 are below the baseline and
unsupported.

Collider classifies every runtime ELF dependency by SONAME into exactly two
groups, never by filesystem location:

1. **Artifact-owned** libraries ship in the runtime: the official Swift runtime
   and native libraries Nucleus builds.
2. **Host-owned** libraries stay external because they are the operating
   system, hardware stack, or security policy: glibc and its loader, libstdc++
   and libgcc, Vulkan drivers, DRM and GBM, udev, libinput, libseat providers,
   PAM modules, OpenSSL 3 (`libssl.so.3`, `libcrypto.so.3`), and the other
   explicitly named platform libraries.

An unclassified dependency, a basename collision, an absolute dependency path,
an unresolved relocation, or a glibc import newer than `GLIBC_2.43` fails
staging and validation. Staging copies the whole artifact-owned transitive
closure, leaves host-owned libraries external, and gives every executable and
library origin-relative runpaths; the staged tree embeds no build, sandbox, or
distribution path. The runtime ELF report records the minimum glibc ABI and the
owner of every direct dependency, and the installed host requirements derive
from the same source as staging.

The runtime layout is the relocatable generation-based tree. Host integration
is a separate payload beside it: the session launcher and validator, immutable
systemd user-unit, Wayland-session, and PAM templates, and machine-readable
host requirements. PAM authentication requires the dedicated `nucleus`
service with no fallback to `login`. Distribution adapters (Debian/Ubuntu,
RPM-family, Arch-family) render those templates and declare only runtime
capability packages; they contain no source-build logic. Native package
production and repositories are owned by the
[Linux package distribution and update plan](linux-package-distribution-and-update-plan.md).

#### glibc baseline and dependency closure

Linux builds natively on the hosted `ubuntu-26.04` runner (and on the
developer's Linux machine) inside Collider's bubblewrap sandbox, with the
runner image's toolchain plus declared Ubuntu packages, and link against
Ubuntu 26.04's packages. There is no builder image, target Swift SDK, or
separate sysroot: what a product may link against is Ubuntu 26.04's package
set, and what it may import is the declared ABI baseline, a separate statement
that `validateGlibcImports` enforces. The baseline follows the link release's
glibc, 2.43, because the official Swift runtime itself binds symbols glibc 2.43
re-versioned (thirteen libm functions among them); holding a lower ceiling
would require forcing old symbol versions at link time, which Nucleus does not
do.

The link environment is closed under dependency in two graphs. The pkg-config
graph: every `.pc` file a declared package's `Requires`/`Requires.private`
names is present, because SwiftPM treats a missing one as a warning and
silently drops its flags (PAM's `pam.pc` requires `audit`, which requires
`libcap-ng`). The ELF graph: assembly walks the whole dynamic closure,
including host-owned libraries whose exports satisfy the artifacts, and every
undefined symbol must be defined within it, so the declared package set is
that transitive closure. A library loaded by name at runtime (for example the
GBM backend `dri_gbm.so`) is not part of the graph. Every toolchain path (Meson
cross/native files included) derives from one constant; no checked-in file
restates it.

## Verification boundary

Agent-runnable verification uses the installed `collider` command, whose
workspace launcher derives the host environment and refreshes its release
executable when the active checkout's Git/toolchain source fingerprint changes.
Hardware qualification, device
installation, compositor launch, and interactive sessions remain explicit
user-run handoffs. Current execution plans and their dependency order are
indexed in [README.md](README.md).
