# Nucleus frameworks plan

Status: active. Phases 1 through 6 are complete. The [internal module audit](../architecture/system-architecture-qualification.md#internal-module-names)
passed. Phase 7 is underway. The native slices have staged consumers.
Publication and verification of the published tag remain open.

## Invariant

Nucleus's Swift is a set of frameworks in a strict layer order, structured as
Apple structures macOS: each framework builds on its own against the
frameworks below it, and an explicit set of public frameworks forms the contract
that applications, engine users, and third-party developers build against.

- **Public interfaces are deliberate commitments.** The current five
  products and their re-exported or exposed modules are the input to
  the SDK review. Collider declares the approved set by platform.
  A public interface imports only supported public frameworks and the
  system. Keep private dependencies internal even when the runtime
  ships them beside the product. An exposed implementation type
  requires redesign or an explicit decision to support it.
- **Public interfaces are Swift and C only.** C++ (Skia, the text backend,
  the Vulkan bindings) stays in implementation modules, so every public
  `.swiftinterface` reloads from text, imports only public frameworks and
  the system, and is verified with `-verify-emitted-module-interface` on
  every build.
- **The public ABI changes only on purpose.** Each release commits its
  public frameworks' API and ABI baseline from `swift-api-digester` to the
  repository, and every change is diagnosed against the last release's
  baseline, so a break fails CI unless it is recorded. An app using a
  shared runtime declares a minimum Nucleus
  version within one compatible ABI family. Compatible updates keep existing
  apps working. Bundled apps ship their matching runtime.
  `@frozen` and `@inlinable` are decisions recorded with
  their reasons, made for value types and hot paths the release benchmarks
  hold; a public type is resilient otherwise.
- **Native package boundaries.** Every native framework
  compiles with library evolution and `-package-name Nucleus`, and clients
  inside the package compile against binary modules, never interfaces.
  - Debug and sanitizer configurations keep resilient boundaries between
    frameworks, so a compile is keyed by the `package` interfaces it imports:
    an edit inside a framework recompiles that framework alone, and its
    clients relink and retest.
  - The Phase 7 shipping configuration adds `-allow-non-resilient-access` and
    `-package-cmo`: frameworks inside the package access each other's types
    directly and inline across modules, while clients outside it still see
    resilient boundaries. A shipping compile is keyed by the binary modules
    it imports, since their layouts compile in.
- **A framework is a product.** For each configuration Collider builds a
  framework once as a product holding its interfaces, its binary modules for
  the pinned compiler, and its target link inputs, and every machine fetches it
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
- **Native dynamic frameworks.** Each native framework is a shared library. Third-party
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
  - GPU consumers build against `NucleusGPU` after the Phase 9 split.
    Engine-specific code stays outside the platform SDK.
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

Use the [current graph](../../collider/internal/modules/nucleus.go) for
builds and the [runtime architecture](../architecture/nucleus-runtime-architecture.md#package-graph) for
target boundaries. Foundation, graphics, application and desktop domains
own their contracts. Hosts and native adapters implement them. Products
select the implementations. The compiler's build order follows the
evaluated graph for each target. [Collider](../collider/collider-architecture.md#frameworks)
verifies each direct edge.

Each framework's tests, benchmarks, and sanitizer harnesses belong to it and
build against its own testable build and its dependencies' products.

## Product

A native framework product for one configuration holds:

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

Complete on both roles. Foundation compiles under Collider. A public
Foundation edit recompiled its render-model client on macOS. Preserve
the body versus interface invalidation checks in the
[invalidation matrix](../collider/collider-build-qualification.md#invalidation-matrix).

## Phase 2 — Declare all of Nucleus and remove its SwiftPM build

Complete. Collider owns the framework graph. The installed development
runtime started from an Ubuntu VT with normal and profiled launch and
through the seat lane. Active source imports require direct edges.
A body-only edit in WaylandClientDispatch rebuilt only that module.
A package interface edit rebuilt its dependent window-client frameworks.
Retain the last pre-migration release benchmark results as the Phase 6
comparison baseline. The [current graph rules](../collider/collider-architecture.md#frameworks) describe
per-target direct import enforcement.

## Phase 3 — Draw the public boundary

Complete on both roles. Public interfaces verify with library evolution.
External source contract tests and SDK consumers exercise the public
closure. Preserve C linkage and exception containment at native seams.
Reassess the product set after the system architecture changes.

## Phase 4 — Serve frameworks to editors

Complete. SourceKit-LSP prepared targets through Collider BSP. macOS
resolved Control and Color from a UI source. Linux resolved reactor
definitions, reported an introduced type error and found 51 references
across four frameworks and the shell.

## Phase 5 — Share each toolchain's module cache

Complete. Warm recompilation of Renderer fell from 14.9 to 11.7
seconds on macOS and from 12.1 to 10.3 seconds on Ubuntu 26.10 with
Swift 6.4.3. These are host-specific observations. Compiler validation
and task identity continue to govern reuse.

## Phase 6 — Set the ABI and performance policy

Complete. Both staged SDKs matched the reviewed API and ABI. All ten
Wasm controls passed, including the returning Chromium app. The Web SDK
slice remains a separate delivery decision.

Keep driver types, Skia build choices and native handles outside
portable application interfaces. Review any launch preferences against
an external Swift consumer in [graphics Phase 3](../graphics/graphics-backend-architecture-plan.md#phase-3--select-a-path-at-launch).
Preserve existing `import Nucleus` source without configuration.
Do not freeze experimental flags or a backend enumeration into the ABI.

Include the [Wasm consumer](../architecture/system-architecture-qualification.md#wasm-portability)
in the public source review. Separate the compiler's module boundaries
from the deployment link model. Verify static linking, entry points,
dead stripping, runtime imports and loader compatibility on Wasm.
Keep native resilient dynamic frameworks and ABI checks intact. Diagnose
an unsupported interface or availability rule before promising a slice.
Verify that a shared application needs no conditional imports.

- **Admission.** Reconcile every exported module, signature, re-export
  and serialized dependency against the Phase 10 consumer inventory.
  Run the supported product fixtures against a staged SDK with only
  approved interfaces visible. Include a headless Foundation program,
  an ordinary app, desktop and session clients on Linux and a GPU client.
  Record removals and source migrations against the last published SDK.
  Do not publish a baseline for an accidental leak. Confirm the [source split](../architecture/system-architecture-qualification.md#gpu-product-and-viewport)
  removed the engine facade and shader modules before baselining NucleusGPU.
- **Baselines.** The [native release checks](../architecture/system-architecture-qualification.md#baseline-review)
  compare the staged API and ABI descriptors with each role's public
  interfaces. Accept both descriptor pairs. The removal fixture names
  the broken declaration and passes after recording the change. Keep
  `AccessibilityID` resilient. The [matched release comparison](../architecture/system-architecture-qualification.md#native-release-follow-up)
  qualifies projection separately and retains [construction work](../architecture/system-architecture-qualification.md#accessibility-construction-follow-up)
  for a production benchmark.
- **Deployment.** Keep Swift availability for actual OS APIs. Swift 6.4.3
  expanded `-define-availability` for `@available(Nucleus 1.2, *)` to
  `@available(macOS 27.0, *)` in the emitted interface. Mapping it to
  Nucleus or Linux instead warned and dropped the guard. Neither preserves
  an independent Nucleus version. Use capability checks only for optional
  features such as device support. The current SwiftPM package resolves
  sources and runtime together. It makes no cross-version runtime promise.
- **Layout and specialization.** Both native consumers and GPUCore suites
  passed with resilient texture, blend, stencil and resource creation
  values. Keep their initializers out of client code. Group the exceptions
  by the work they perform.
  - Freeze GPUMath's Matrix3x3, Matrix4x4 and Quaternion. Inline their
    constructors and arithmetic, scalar operations and vector helpers
    so generic transforms specialize to the client's SIMD element type.
  - Freeze GPUHandle and inline construction and sentinel checks for
    resource lookup on each command.
  - Freeze ArgumentTable, Stages and TextureRegion. Inline their
    construction, bindings, stage masks and index size for dispatch,
    synchronization and transfer commands.
  - Freeze ColorAttachment, DepthAttachment and RenderPassDescriptor.
    Inline construction for the fixed attachment values passed per pass.
  - Freeze Frame, ComputeEncoder and RenderEncoder and inline their
    initializers. With resilient storage and out-of-line constructors,
    Swift 6.4.4 destroyed the borrowed MetalDevice inside both compute
    timestamp recording and render completion. Restoring these three
    layouts and constructors passed both hardware suites in
    `20261215T063338.809Z-2797412953`. Repeat both before relaxing them.
  - Inline device frame entry and encoder recording methods so calls
    specialize to the concrete backend. Inline GPUProfile.zone so a
    disabled zone reduces to its body.
- **Package optimization in the shipping build.** The SDK's shipping
  build, which Phase 7 produces, adds `-allow-non-resilient-access` and
  `-package-cmo`, and its compiles key on the binary modules they import.
  Keep ordinary release builds keyed on package interfaces. The
  [native release comparison](../architecture/system-architecture-qualification.md#native-release-comparison)
  exercises both configurations before Phase 7.
- **Frameworks across compilers.** On macOS, a newer Xcode reuses
  attested release libraries and compiles their package interfaces in
  dependency order. Cache host modules with their interface sources.
  Use source builds for testable imports and debug builds, and when
  the declared product is missing or the host cannot load its interface.
  Keep Linux builds tied to the matching Swift runtime and system headers.
- **Local edits under a newer compiler.** A source edit builds the
  changed framework locally. Its importers depend on the package
  interface contract, ignoring only compiler build and patch metadata.
  The [cross-compiler probes](../architecture/system-architecture-qualification.md#package-interface-reload)
  passed for a test change, a body change and a package declaration
  change under Xcode 27.3 with Xcode 27.2 libraries.

The [release and compiler checks](../architecture/system-architecture-qualification.md#baseline-review)
passed on both native hosts. The 14 hosted jobs passed at `68887b51`.
The internal renames preserved those descriptors and module reach.
The staged consumers passed again on both hosts.

## Phase 7 — Ship the SDK's frameworks as binaries and publish it

The [staged consumer and descriptor checks](../architecture/system-architecture-qualification.md#internal-module-names)
passed on Linux and on macOS with Xcode 27.3. The macOS shipping build
uses package optimization, omits test access and passed the existing API
and ABI baselines. Keep the declared compiler check in hosted verification.

Ship the resolved dependencies of each qualified target. Verify a
single-backend consumer without the other drivers, headers or shader
tools installed. The [mixed SDK gate](../graphics/graphics-backend-architecture-plan.md#phase-4--ship-the-selected-configurations)
extends this check when two paths qualify. It does not delay this phase.

For shared deployment, record the ABI family and minimum runtime in app
metadata outside the executable. Default to the SDK version linked. Permit
a lower minimum only when the app links and runs against that baseline.
Before loading app code, the launcher checks the installed family and
minimum and explains the required upgrade or compatible installation.
Exercise an older app on a newer compatible runtime, the exact minimum,
a too-old runtime and another ABI family. Verify rejection before app
initialization. Qualify this before offering shared deployment. Bundled
distribution can proceed independently with a matching runtime.

This phase qualifies the native slices. Preserve target-specific products
and metadata in the generator. [Web delivery](../platforms/web/nucleus-web-platform-plan.md#phase-6--deliver-the-web-sdk)
follows the native release gate and independent Web application evidence.
Keep native dependencies out of the Wasm package graph.

Repeat the Phase 9 staged GPU checks against the published version.
Verify the public sample against its updated pin. Downstream consumers
verify their pins independently without introducing private CI inputs.

The macOS SDK slice carries the public frameworks, each as an XCFramework of
its release build with its public `.swiftinterface` and debug symbols, and
the implementation frameworks they link as binaries without interfaces. The
development runtime installs the public frameworks' interfaces beside their
libraries under its prefix. Each XCFramework uploads as a release asset
under its checksum, and the release join writes a remote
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
release's binaries runs unchanged against this one. Through `0.7.0` the
package compiled Swift from source. The first framework release establishes
the binary baseline. At the next release run a client linked against that
baseline with only the replacement frameworks beside it. Rebuilding the
client against the replacement cannot establish binary compatibility.
