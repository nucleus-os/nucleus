# Nucleus frameworks plan

Status: active. Phases 1 through 5 are complete on both roles; Phase 6 is
next. React Native left the repository ahead of this
plan, so no React Native target is declared. The NitroUI track follows this
plan.

## Invariant

Nucleus's Swift is a set of frameworks in a strict layer order, structured as
Apple structures macOS: each framework builds on its own against the
frameworks below it, and an explicit set of public frameworks forms the contract
that applications, engine users, and third-party developers build against.

- **An explicit set of public frameworks is the ABI.** The five products
  (`Nucleus`, `NucleusDesktop`, `NucleusEngine`, `NucleusFoundation`, and
  `NucleusSessionProtocol`) and the modules they re-export or whose types
  their interfaces use form the public frameworks, as SwiftUI and the
  SwiftUICore it re-exports both ship public interfaces: `NucleusUI`,
  `NucleusApp`, `NucleusTypes`, `NucleusDiagnostics`,
  `NucleusAppHostProtocols`, `NucleusMetal`, `NucleusDmaBuf`,
  `NucleusWindowClientContracts`, `NucleusWindowClientHost`, and
  `NucleusWindowClientWayland` for the Linux host's windows, `NucleusConfig`
  and `NucleusIPCTransport` for the session protocol's messages, and the
  engine's `EngineGPU`, `EngineGPUMetal`, `EngineMath`,
  `EngineProfile`, and `EngineShaders`. Collider declares the set. A public
  framework's interface imports only public frameworks and the system; every
  other module is implementation, imported with `internal import`, so it
  never appears in a shipped interface.
- **Public interfaces are Swift and C only.** C++ (Skia, the text backend,
  the Vulkan bindings) stays in implementation modules, so every public
  `.swiftinterface` reloads from text, imports only public frameworks and
  the system, and is verified with `-verify-emitted-module-interface` on
  every build.
- **The public ABI changes only on purpose.** Each release commits its
  public frameworks' API and ABI baseline from `swift-api-digester` to the
  repository, and every change is diagnosed against the last release's
  baseline, so a break fails CI unless it is recorded. New API carries
  Nucleus availability through `-define-availability` macros
  (`@available(Nucleus 1.2, *)`), so an application deploys to an older
  installed Nucleus. `@frozen` and `@inlinable` are decisions recorded with
  their reasons, made for value types and hot paths the release benchmarks
  hold; a public type is resilient otherwise.
- **Inside Nucleus, the package boundary, not the ABI.** Every framework
  compiles with library evolution and `-package-name Nucleus`, and clients
  inside the package compile against binary modules, never interfaces.
  - Debug and sanitizer configurations keep resilient boundaries between
    frameworks, so a compile is keyed by the `package` interfaces it imports:
    an edit inside a framework recompiles that framework alone, and its
    clients relink and retest.
  - The release configuration adds `-allow-non-resilient-access` and
    `-package-cmo`: frameworks inside the package access each other's types
    directly and inline across modules, while clients outside it still see
    resilient boundaries. A release compile is keyed by the binary modules
    it imports, since their layouts compile in.
- **A framework is a product.** For each configuration Collider builds a
  framework once as a product holding its interfaces, its binary modules for
  the pinned compiler, and its shared library, and every machine fetches it
  by key. CI and developers compile only the frameworks a change touches.
- **Collider builds Nucleus.** Collider declares every module in Go: its
  sources, C and C++ modules, settings, platforms, imports, system
  libraries, resources, executables, tests, and benchmarks. Collider drives
  `swiftc` and `clang` from those declarations and checks that a module
  imports only modules below it and that a public framework's interface imports
  only public frameworks. No SwiftPM manifest describes Nucleus's own build;
  SwiftPM remains only where others consume Nucleus, through the SDK's
  package, which Collider generates from the same declarations.
- **Third-party packages are frameworks too.** BinaryParsing,
  swift-collections, swift-system, ArgumentParser, and swift-java build from
  their pinned sources without library evolution, which their clients never
  need across a pin; a client's compile is keyed by their binary modules.
- **Dynamic frameworks.** Each framework is a shared library. Third-party
  static archives link into the framework that wraps them: Skia links once
  into the `NucleusSkia` library, which every Skia client links.
- **Distribution follows the platform.**
  - On macOS the SDK ships each public framework as an XCFramework of its
    release build with its public `.swiftinterface`, a remote `binaryTarget`
    in the SDK's package: an application compiles none of Nucleus and keeps
    working across Nucleus updates.
  - The Nucleus desktop installs its frameworks once under the runtime
    prefix with the public frameworks' interfaces, as macOS installs its
    frameworks, so desktop applications compile against the installed
    interfaces and survive system updates.
  - Where SwiftPM cannot consume a binary Swift module, as on Linux, the
    SDK's slice ships the frameworks' sources, built from the same
    declarations.
  - Games and plugins build against the binary `NucleusEngine`, so an engine
    update does not rebuild them.
- **A shared module cache.** Every compile shares its toolchain's module
  cache in the account cache: the Clang modules and the Swift modules built
  from SDK interfaces that it imports. A framework that recompiles after an
  edit rebuilds none of them. The cache speeds a compile and never decides
  currency; task keys do, and the compiler validates each cached module
  against the headers and interfaces it was built from. An explicit-module
  build over a content-addressed store was measured and rejected: its
  dependency scan costs more on every compile than it saves after an edit,
  and its one gain, replaying identical inputs, is what framework products
  already give.
- **Editors through Collider.** `collider bsp` serves the Build Server
  Protocol to SourceKit-LSP: each module is a build target whose sources and
  compiler arguments come from the declaration Collider builds from.

## Frameworks

The layer order, lowest first; a framework imports only frameworks below it:

1. **Bindings.** Tracy, Vulkan, Wayland (client, server, protocols), and the
   Skia bridge (`NucleusSkiaGraphiteBridge`, the text backend's native and
   rendering bridges). They wrap third-party products and generated
   bindings and change only with their pins or generators.
2. **Foundation.** `NucleusTypes`, `NucleusSynchronization`,
   `NucleusDiagnostics`, `NucleusAppHostProtocols`, and `NucleusFoundation`.
3. **Platform services.** Linux platform (`NucleusLinuxPrimitives`,
   `NucleusLinuxReactor`, `NucleusLinuxDBus`, the session and theme modules),
   IPC (transport, control protocol and client), configuration (model,
   syntax, IO), and `NucleusSessionProtocol`.
4. **Render.** `NucleusRenderModel`, `NucleusLayers`, `NucleusRenderHost`,
   `NucleusRenderer`, `NucleusRendererVulkan`, `NucleusRendererMetal`, and
   `NucleusAppHostBundle`.
5. **UI.** `NucleusUI`, `NucleusTextBackend`, `NucleusUIEmbedder`, and
   `NucleusApp`.
6. **Hosts.** The macOS host, the Linux host and window client, the Android
   host, the `Nucleus` umbrella, and `NucleusDesktop`.
7. **Engine.** The engine's modules, over Foundation and the bindings.
8. **System.** The compositor, shell, session supervisor, and control and
   configuration services: frameworks for their libraries, and executables
   that link them, as WindowServer, Dock, and loginwindow are clients of
   macOS's frameworks.

Each framework's tests, benchmarks, and sanitizer harnesses belong to it and
build against its own testable build and its dependencies' products.

## Product

A framework product for one configuration holds:

- `interface`: each Swift module's `.swiftinterface`,
  `.private.swiftinterface`, and `.package.swiftinterface`, or a C module's
  headers and module map;
- `module`: each Swift module's binary `.swiftmodule` for the pinned
  compiler;
- `tree`: the shared library under `lib/`, with debug information whose
  source paths map to the checkout.

The configurations are release, debug, and one per sanitizer (address,
thread, undefined); a sanitized configuration links only sanitized
frameworks, so ThreadSanitizer sees every access. Release is the one every
test lane, benchmark, editor, and the development runtime build in, and the
one CI publishes: tests run against the optimized code that ships, and an
unoptimized pass would add no checks, since Nucleus uses `precondition`,
which optimized code keeps, and no `assert`. Debug compiles without
optimization only when a developer asks for it with `--debug` to step
through code, and nothing published serves it. Every configuration compiles
for testing, since tests and the sanitizer workloads import their modules
`@testable`.

## Phase 1 — Build frameworks with Collider

Collider gains the framework declaration, the compile, link, and test tasks,
and the product above, and builds the Foundation frameworks (`NucleusTypes`,
`NucleusSynchronization`, `NucleusDiagnostics`, `NucleusAppHostProtocols`,
`NucleusFoundation`) and their tests through them in every configuration on
both roles. A compile task runs `swiftc` with library evolution,
`-package-name Nucleus`, Nucleus's language settings, and the
imported frameworks' modules on its search path, and emits the module's
interfaces and binary module; its key reads the imported frameworks'
interface digests. A link task links the shared library against the imported
frameworks' libraries, keyed by their implementations. A test framework
compiles its tests against its framework's testable build, links a runner
with Swift Testing's entry point, and runs it in the existing test lanes.

Gate: Foundation's tests pass through Collider in every configuration on both
roles; an edit to a function body in `NucleusFoundation` changes its
implementation key, leaves its interface digest unchanged, recompiles no
other framework, and reruns every test that links it; an edit to its public
interface recompiles its clients.

Achieved on macOS: adding a public function to `NucleusFoundation`
recompiles it and its client `NucleusRenderModel`.

## Phase 2 — Declare all of Nucleus and remove its SwiftPM build

Every Nucleus module builds through Collider's declarations: C and C++
modules with their module maps and flags, the Skia bridge's C++
interoperability, system libraries found through pkg-config on Linux, the
third-party frameworks, swift-java's generated JNI sources, the engine's
shader resources, executables, benchmarks, and sanitizer harnesses. Every test
lane, the sanitizer lanes, the development runtime, and the
Android library run from those frameworks, and the development runtime
installs them as shared libraries under its prefix. The SDK's source slices
and the consumer fixtures read a `Package.swift` Collider generates from the
declarations. The root `Package.swift` and `Package.resolved`, the manifest
export tasks, and every SwiftPM invocation of Nucleus's own build are
deleted, along with the hosted CI build-tree cache, since no job compiles a
framework it did not change. The release benchmarks' last results before this
phase are recorded as its baseline.

Building every module under library evolution surfaces what SwiftPM's build
let pass: a file that uses a re-exported type alias imports the alias's
module, a `public` or `package` import is narrowed to its use, scoped
imports leave public and package declarations, and a public struct whose
`@inlinable` initializer assigns its stored properties is `@frozen`, which
Phase 6 reviews. Implementation modules' interfaces are keys only and are
not verified, since the compiler does not yet reload every interface it
prints: C++ types print as `__ObjC` members and an isolated `deinit` loses
its isolation.

Gate: protected main's full sweep passes through Collider's frameworks;
the SDK release and its consumers pass as before; the development runtime
starts a session from installed frameworks; an upward import fails with the
two frameworks named; and an edit to a Wayland protocol's generated binding
recompiles only the Wayland framework and the frameworks whose interface it
changes.

Gate evidence: `collider run` and `collider run --profile` start the
development session from its installed frameworks on an Ubuntu x86_64
workstation's free VT, and the seat tier's lane starts the same runtime from
a VT login.

Collider reads each Swift source's imports before compiling it and fails on
a declared module the declaration does not reach on any platform, naming
both modules; a test holds every first-party source to its declaration.
Achieved on macOS: `internal import NucleusUI` in `NucleusTypes` fails with
"NucleusTypes imports NucleusUI, which is above it: NucleusUI depends on
NucleusTypes".

The window-client integration tests' unowned-reference trap is fixed: the
router's deinit destroyed the remaining clients after the graph their
resources reach was released. The Wayland runtime now disconnects them
while the graph is alive. On an Ubuntu 26.10 developer machine the trap
reproduced in every run before the fix; after it, the pasteboard, input
integration, compositor Wayland runtime, and
`sanitize.undefined.shell-wire-boundaries` lanes pass, and ten consecutive
pasteboard runs pass.

On the same machine, a comment inside a function body of
`WaylandClientDispatch`'s generated `XdgToplevel.swift` recompiled only
`WaylandClientDispatch` when `NucleusWindowClientHost` was built. A new
`package` method in the same file also recompiled the frameworks that import
it on the way to the host: `WaylandClient`, `NucleusWindowClientWayland`,
`NucleusWindowClientRender`, and `NucleusWindowClientHost`.

## Phase 3 — Draw the public boundary

Collider declares the public frameworks and verifies each one's interface on
every build, failing a public interface that imports an implementation
module and naming both. Every `public` declaration in a public framework
that exposes an implementation module's type, and every `public import` or
`@_exported import` of one, moves: the type becomes public API in the public
framework that owns its concept, or the declaration stops being public. No
public declaration mentions a C++ type. First-party clients (the compositor,
shell, engine tools, and tests) keep importing the implementation modules
they use, as `package` clients. The SDK skill and the public API's
documentation follow any moved declaration.

Every public subclass of a class with an isolated `deinit` declares its own
`isolated deinit`, because Swift 6.4 prints an inherited one as nonisolated
and the interface then fails verification.

Gate: every public interface verifies on both roles and imports only public
frameworks and the system; a deliberately added `public` use of an
implementation type fails the build with both modules named; the public
source clients (`PublicSourceContractTests`, compiled outside the `Nucleus`
package) and the SDK's consumer fixtures build against the public frameworks
alone; and every C and C++ entry point a public framework reaches keeps C
linkage names, contains C++ exceptions with `noexcept`, and owns its opaque
handles, at the shipped libraries' boundaries.

## Phase 4 — Serve frameworks to editors

`collider bsp` serves each framework as a build target to SourceKit-LSP, and
the repository's `.bsp` configuration points SourceKit-LSP at it. Each source
indexes under its own output path, since the index names a unit after its
output: sources sharing one would overwrite each other's units.

Gate: in a framework's source, SourceKit-LSP reports diagnostics, completes,
and jumps to definitions in a lower framework, on both roles.

Achieved on macOS: SourceKit-LSP, once the workspace is trusted, prepares
`NucleusUI` through `collider bsp`, reports no diagnostics in `Button.swift`
against its dependencies' binary modules, completes, and resolves `Control`
and `Color`; after the first background index, find-references on
`NucleusTypes.SpringCurve` returns its uses in `NucleusUI` and `NucleusTypes`.
Achieved on Linux, an Ubuntu 26.10 developer machine with swift.org's
SourceKit-LSP 6.4.3: through `collider lsp`, hover on `LinuxHostReactor` in
`NucleusWindowClientHost` shows its declaration and documentation from
`NucleusLinuxReactor`, go-to-definition opens its declaration there, a type
error appears as a diagnostic after the edit, and after the first background
index find-references returns its 51 uses in all nine files that name it,
across four frameworks and the shell.

## Phase 5 — Share each toolchain's module cache

Every Swift compile, of a framework or an executable, uses its toolchain's
module cache in the account cache, one entry per compiler, leased for the
compile so reclamation never removes it under one. Editors keep their own
caches, since SourceKit-LSP holds a cache for its whole session. The account
cache sizes entries by allocated blocks, so sparse files count what they
hold.

Gate: after an edit, a framework's recompile takes measurably less time
than with an empty module cache, on both roles; on macOS, `NucleusTypes`
went from 3.5 s to 2.85 s and `NucleusRenderer` from 14.9 s to 11.7 s. On
Linux, an Ubuntu 26.10 developer machine with Swift 6.4.3, `NucleusTypes`
went from 2.7 s to 2.5 s and `NucleusRenderer` from 12.1 s to 10.3 s, the
same in each of three runs.

## Phase 6 — Set the ABI and performance policy

- **Baselines.** Collider's release check generates each public framework's API
  and ABI descriptor with `swift-api-digester`, commits it under
  `sdk-package/abi/`, and diagnoses every change against the last released
  descriptor.
- **Availability.** Nucleus's versions become availability macros passed
  with `-define-availability`, and new public API is annotated with them.
- **Frozen and inlinable.** The `@frozen` types Phase 2 added to make
  `@inlinable` initializers compile (engine math, GPU handles and
  descriptors, encoders) are reviewed: a plain value type on a hot path stays
  frozen and every other returns to resilient, with its initializer no
  longer `@inlinable`. Every remaining `@frozen` and public `@inlinable`
  declaration is listed in this plan with its reason.
- **Package optimization in the shipping build.** The SDK's shipping
  build, which Phase 7 produces, adds `-allow-non-resilient-access` and
  `-package-cmo`, and its compiles key on the binary modules they import.
  The release configuration that tests, editors, and CI build in does not:
  its keys consume interfaces, so a body-only edit rebuilds only its
  framework and frameworks cross compilers. The release benchmarks measure
  both builds.
- **Frameworks across compilers.** A macOS host whose Xcode differs from
  the declared one reuses the declared frameworks instead of rebuilding
  them. This holds on Apple platforms only, where the Swift runtime ships
  with the OS and is ABI-stable across compiler versions. A Linux toolchain
  ships its own runtime, which is not, and the Linux role also pins the
  system headers frameworks compile against; a Linux host matches the
  declared role with the declared Swift release, from swiftly or swift.org,
  and the declared packages, and a Linux host that differs builds locally.
  Each framework product splits in two: its library, headers, and
  interfaces, keyed by the declared toolchain and fetched from CI; and the
  binary module this host compiles from the `.package.swiftinterface` with
  its own compiler, with the Clang modules it rebuilds from the headers,
  keyed by this host's toolchain and the interface's digest and kept in the
  account cache. Clients compile against the local module and link the
  declared library, which library evolution keeps ABI-compatible. A
  framework whose interface does not compile under this host's compiler
  builds locally as before, and the plan names the framework and the
  failure. The same path is what Phase 7's binary SDK gives clients on a
  newer Xcode, so this host exercises it on every build.
- **Local edits under a newer compiler.** On macOS, a framework the
  developer edits has no declared product, so it builds from source with
  this host's toolchain, as `--debug` builds do. The frameworks that import it keep
  their declared keys as long as its interface does: every key consumes the
  interfaces of what it imports, never a binary module compiled on this
  host, so a body-only edit leaves them fetched and only an interface change
  rebuilds them. Their declared libraries call into the edited framework's
  local build through library evolution's stable ABI. A Linux host that
  matches the declared role already behaves this way, compiling with the
  declared toolchain itself.

Gate: an intentional ABI break in a public framework fails the release check
naming the declaration, and passes once recorded; the release benchmarks
show no regression against Phase 2's baseline; a macOS host on a newer
Xcode than the declared one builds and tests `NucleusApp` while executing
no framework compile below it, only interface builds; and on that host a
body-only edit to a framework rebuilds that framework alone, while an
interface edit rebuilds the frameworks that import it.

## Phase 7 — Ship the SDK's frameworks as binaries and publish it

The macOS SDK slice carries the public frameworks, each as an XCFramework of
its release build with its public `.swiftinterface` and debug symbols, and
the implementation frameworks they link as binaries without interfaces. The
development runtime installs the public frameworks' interfaces beside their
libraries under its prefix. Each XCFramework uploads as a release asset under its checksum, as
the slice's Skia binary does, and the release join writes a remote
`binaryTarget` for each in the macOS section of the SDK's manifest. The Linux
slice keeps shipping sources, built from the same framework declarations. The
SDK skill and the samples' documentation describe the binary SDK.

SDK publication returns with this phase: protected main uploads each slice's
release assets and pushes the joined package to `nucleus-os/nucleus-sdk`,
and CI builds the samples against each new version.

Gate: protected main publishes a version, and a sample in
`nucleus-os/samples` builds and runs against it on macOS with no Nucleus source compiled, under the declared Xcode and the
newest Xcode the runner image carries; the Linux consumer fixture builds the
same release from sources; and an application built against the previous
release's binaries runs unchanged against this one.
