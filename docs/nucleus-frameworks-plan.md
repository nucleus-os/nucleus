# Nucleus frameworks plan

Status: active. Phase 1 starts after the cutover of the
[Collider Go rebuild](collider-go-rebuild-plan.md); the NitroUI track follows
this plan.

## Invariant

Nucleus's Swift is a set of frameworks in a strict layer order, structured as
Apple structures macOS: each framework is built on its own, against the
interfaces of the frameworks below it, and its clients compile against its
interface, never its implementation.

- **A framework is a product.** A framework is one or more modules that
  build, version, and ship together. For each configuration, Collider builds
  it once as a product holding its interface, its binary modules for the
  pinned compiler, and its shared library, and every machine fetches it by
  key. CI and developers compile only the frameworks a change touches.
- **Two keys.** Compiling a framework is keyed by its own sources, the
  toolchain, the configuration, and the interface digests of the frameworks
  it imports. Linking and testing are keyed by the implementations they run.
  A change inside a framework's implementation recompiles that framework
  alone; its clients relink and retest, and recompile only when its interface
  changes.
- **Library evolution.** Every framework builds with library evolution, so
  its `.swiftinterface` is its compiled-against surface and stays the same
  across implementation changes. A type or function crosses a framework
  boundary without indirection only where it is `@frozen` or `@inlinable`, a
  decision made for the render, layout, and synchronization hot paths and
  held by the release benchmarks.
- **One package name.** Every framework compiles with
  `-package-name Nucleus`, and its `package` interface ships beside its
  public one, so `package` visibility spans frameworks exactly as it spans
  modules today. The visibility rule is unchanged: `public` is only the
  supported products' API.
- **Collider builds Nucleus.** Collider drives `swiftc` with explicit module
  builds: it scans each framework's imports, builds each imported module from
  its interface as its own task keyed by that interface's digest, and
  compiles the framework against those modules. SwiftPM remains where
  others consume Nucleus: the published SDK's package and third-party
  packages.
- **The SDK ships binaries where SwiftPM can consume them.** On Apple
  platforms each public framework ships as an XCFramework carrying its
  `.swiftinterface`, a remote `binaryTarget` in the SDK's package, so an
  application compiles none of Nucleus and links the binaries CI released.
  Only public interfaces ship; `package` interfaces and first-party
  frameworks stay out of the SDK, as Apple's private frameworks stay out of
  its public SDK. Where SwiftPM cannot consume a binary Swift module, as on
  Linux, the platform's slice ships the frameworks' sources.
- **Compilation caching.** Every compile is an explicit-module build with
  `-cache-compile-job` over a content-addressed store in the account cache,
  so a framework that does recompile recompiles only the jobs whose exact
  inputs changed. The store speeds a rebuild and never decides currency;
  task keys do. Both roles' toolchains support it with C++ interoperability,
  except that before Swift 6.4.4 a cached C++-interop compile warns that it
  ignores the `libcxxshim` module map, which warnings-as-errors fails, so
  macOS leaves Swift caching off until the declared Xcode carries 6.4.4.
- **Dynamic frameworks.** Each framework is a shared library. The Nucleus
  desktop installs its frameworks once under the runtime prefix, as macOS
  does; applications on macOS, Windows, and Android carry the frameworks they
  link. Third-party static archives, such as Skia's, link into the framework
  that wraps them with their symbols hidden.
- **Editors through Collider.** `collider bsp` serves the Build Server
  Protocol to SourceKit-LSP: each framework is a build target whose sources
  and compiler arguments come from the same declaration Collider builds
  from.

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
build against its own testable build and its dependencies' products. The
React Native targets are not migrated; the
[NitroUI platform plan](nitro-ui-platform-plan.md) removes them.

## Product

A framework product for one configuration holds:

- `interface/`: each Swift module's `.swiftinterface` and
  `.package.swiftinterface`, and each C module's headers and module map;
- `modules/`: each Swift module's binary `.swiftmodule` for the pinned
  compiler;
- `lib/`: the shared library, with debug information whose source paths map
  to the checkout.

The configurations are debug, release, and one per sanitizer (address,
thread, undefined); a sanitized configuration links only sanitized
frameworks, so ThreadSanitizer sees every access. A test's own framework
builds for testing in the test's task; its dependencies are always fetched
products.

## Phase 1 — Build the foundation layer as frameworks

Collider gains the framework declaration (modules, sources, C modules,
imported frameworks), the explicit-module compile task, the interface-digest
key, and the product above, and builds Tracy and Foundation as frameworks in
every configuration with their tests. Their SwiftPM targets leave the root
package, and the root package reaches them as products.

Gate: an edit to a function body in `NucleusFoundation` changes its
implementation key, leaves its interface digest unchanged, and recompiles no
other framework, while every test that links it reruns; an edit to its public
interface recompiles its clients; Foundation's tests pass in every
configuration on both roles.

## Phase 2 — Serve frameworks to editors

`collider bsp` serves each framework as a build target to SourceKit-LSP, and
the repository's `.bsp` configuration points SourceKit-LSP at it.

Gate: in a framework's source, SourceKit-LSP reports diagnostics, completes,
and jumps to definitions in a lower framework, on both roles.

## Phase 3 — Move the bindings and platform services

The bindings and platform-service frameworks build as products, including
the Skia bridge's C++ interoperability modules, and leave the root package.

Gate: every test of the moved frameworks passes in every configuration, and
a change to a Wayland protocol's generated binding recompiles only the
Wayland framework and the frameworks whose interface it changes.

## Phase 4 — Move render and UI

The render and UI frameworks build as products. Their `@frozen` and
`@inlinable` surface is chosen against the release benchmarks.

Gate: the release benchmarks show no regression against the last build
before this phase, and every render and UI test passes in every
configuration.

## Phase 5 — Move the hosts and the engine

The hosts, the `Nucleus` umbrella, `NucleusDesktop`, the Android host, and the
engine build as products; the SDK's source closure and the Android library
build from them.

Gate: the SDK release, its consumers, and the Android library pass as they
do today, and the engine's tests pass on macOS.

## Phase 6 — Move the system

The compositor, shell, session supervisor, and services build as frameworks
and executables, and the development runtime and the Linux runtime prefix
install the frameworks as shared libraries.

Gate: the development runtime starts a session from installed frameworks,
every system test passes in every configuration, and the root package holds
no Nucleus target. The hosted CI build-tree cache retires, because no job
compiles a framework it did not change.

## Phase 7 — Ship the SDK's frameworks as binaries and publish it

The macOS SDK slice carries `Nucleus`, `NucleusDesktop`, `NucleusEngine`,
`NucleusFoundation`, and the frameworks their public interfaces import, each
as an XCFramework of its release build with its `.swiftinterface` and debug
symbols. Each XCFramework uploads as a release asset under its checksum, as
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
same release from sources; and the release check confirms that every shipped
interface passes `-verify-emitted-module-interface` and imports no framework
the SDK does not ship.
