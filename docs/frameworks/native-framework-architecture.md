# Native framework architecture

## Invariant

Bitmeadow's Swift is a set of frameworks in a strict layer order, structured as
Apple structures macOS: each framework builds on its own against the
frameworks below it, and an explicit set of public frameworks forms the contract
that applications, engine users, and third-party developers build against.

- **Public interfaces are deliberate commitments.** The five common
  products, two Linux additions and their exposed modules are the input to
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
  baseline, so a break fails CI unless it is recorded. Applications
  bundle their matching runtime. The [prebuilt SDK plan](../distribution/prebuilt-swift-sdk-plan.md)
  keeps library evolution in the SDK's public frameworks. The
  [native Swift deployment plan](../collider/native-swift-deployment-plan.md)
  changes Collider's own framework compilation and reuse rules in Phase 3.
  `@frozen` and `@inlinable` are decisions recorded with
  their reasons, made for value types and hot paths the release benchmarks
  hold; a public type is resilient otherwise. A public type that declares
  `BitwiseCopyable` is also `@frozen`, with its stored properties' types:
  seen from outside its module, a resilient type has an unknown layout,
  and the compiler's type lowering rejects one that promises to copy
  bitwise wherever another module switches over it, reads it from a
  closure's argument or uses it as a generic `BitwiseCopyable` argument.
  Toolchains built without assertions skip that check, so Windows is the
  first to report it.
- **Native package boundaries.** Every native framework compiles with
  `-package-name Bitmeadow`, and clients inside the package compile against
  binary modules, never interfaces. What a build ships decides which
  boundaries stay resilient.
  - Release, debug and sanitizer configurations compile every framework with
    library evolution, so a compile is keyed by the `package` interfaces it
    imports: an edit inside a framework recompiles that framework alone, and
    its clients relink and retest.
  - The Linux desktop's `deployed` programs ship as one image, and none of
    their frameworks has library evolution.
  - The `sdk` configuration compiles by role. A public framework keeps
    library evolution, since a client's compiler reads its interface, and
    passes `-allow-non-resilient-access` and `-package-cmo` to the compiler's
    frontend, since the driver drops them: frameworks inside the package
    access its types directly and inline its bodies, while clients outside
    it still see a resilient boundary. An implementation module reaches a
    client only as objects, so it has no library evolution and every
    framework above it compiles in its layouts. It shares no bodies
    (`-disable-cmo`): Swift 6.4.4's cross-module modes assert on a body that
    uses a public framework's type, and package optimization, which can share
    it, [made no frame cheaper](../collider/collider-build-qualification.md#bodies-that-name-a-resilient-type).
    An edit inside one that leaves its
    declarations alone therefore recompiles no other framework. An SDK
    compile is keyed by the binary modules it imports.
  - A public framework's type that stores a value from an `internal` import
    cannot be laid out by a client that does not load that module: the
    compiler reports the missing member as an error. Declare the framework
    `HiddenStorage`, which keeps its boundary resilient inside the package
    too. `GPUCore`, `GPUVulkan` and `GPUMetal` need it. Collider rejects it
    on an implementation module, whose clients load all its layouts take.
- **Public frameworks are few and high-level.** A public boundary is where
  the optimizer stops for applications, and its ABI is permanent. Make a
  module public only for an API an application calls. Keep code that runs for
  every frame, view or layer in an implementation module and give the
  public framework one call that does the whole job. Merge or move modules
  for speed only when a profile of the `sdk` build shows time lost at that
  boundary. The [boundary profile](../collider/collider-build-qualification.md#time-at-module-boundaries)
  gives the method and the last result.
- **A framework is a product.** For each configuration Collider builds a
  framework once as a product holding its interfaces, its binary modules for
  the pinned compiler, and its target link inputs, and every machine fetches it
  by key. CI and developers compile only the frameworks a change touches.
- **Collider builds Bitmeadow.** Collider declares every module in Go: its
  sources, C and C++ modules, settings, platforms, imports, system
  libraries, resources, executables, tests, and benchmarks. Collider drives
  `swiftc` and `clang` from those declarations and checks that a module
  imports only modules below it and that a public framework's interface imports
  only public frameworks. No SwiftPM manifest describes Bitmeadow's own build;
  SwiftPM remains only where others consume Bitmeadow, through the SDK's
  package, which Collider generates from the same declarations.
- **Third-party packages are frameworks too.** BinaryParsing,
  swift-collections, swift-system, ArgumentParser, and swift-java build from
  their pinned sources without library evolution, which their clients never
  need across a pin; a client's compile is keyed by their binary modules.
- **Native dynamic frameworks.** Each native framework is a shared library. Third-party
  static archives link into the framework that wraps them: Skia links once
  into the `BitmeadowSkia` library, which every Skia client links.
- **Distribution follows the platform.**
  - The SDK ships the public `.swiftinterface` files with one static archive
    of every module's `sdk` build for [macOS](../distribution/swift-sdk-distribution.md#macos-sdk)
    and for [Linux](../distribution/swift-sdk-distribution.md#linux-sdk), a remote
    `binaryTarget` in the SDK's package: an application compiles none of
    Bitmeadow and links it into its program.
  - Linux development prefixes include public interfaces beside the
    libraries the session and shell load. Independently installed
    applications resolve their own [SDK dependencies](../distribution/swift-sdk-distribution.md#runtime-compatibility).
  - GPU consumers build against `BitmeadowGPU`.
    Engine-specific code stays outside the platform SDK.
  - The [layout solver](../../frameworks/ui/Sources/BitmeadowUI/Layout/LayoutSolver.swift)
    is internal to BitmeadowUI. Each view owns its style. Each connected
    root owns a [store](../../frameworks/ui/Sources/BitmeadowUI/Layout/LayoutStore.swift)
    with one noncopyable [tree](../../frameworks/ui/Sources/BitmeadowUI/Layout/LayoutTree.swift)
    of everything layout derives: compiled styles, answers, containers
    and published geometry, in parallel arrays indexed by a node's slot.
    Keep native order authoritative. Leave manual children and scroll
    documents outside the enclosing layout.
    Hold the tree by `inout` through a traversal, so the compiler proves
    each access exclusive. It stays at one address, and the store lends
    that address out around every call into view code. The traversal
    touches nothing until the call returns, so a nested query starts
    from a whole tree, and a
    callback sees the results of the last pass until this one ends.
    Construction records only links and views. The first
    [pass](../../frameworks/ui/Sources/BitmeadowUI/Layout/LayoutPass.swift)
    compiles every style, container and cache at once with the storage
    they need. Later edits update one node. Compact, keeping order and
    generations, once three quarters of the slots are vacant.
    The parent makes an [offer](../../frameworks/ui/Sources/BitmeadowUI/Layout/Offer.swift)
    and the child answers with a size and baselines. Resolve percentages
    and limits before the offer reaches the child. A node keeps the
    answer it was placed with, its latest answer and the last answer to
    each other kind of question, so an outside query cannot displace
    the layout's own. Reuse an answer only for an equal offer under the
    same direction and environment.
    An edit clears the node's answers and tells each ancestor which item
    to read again. It stops at an ancestor without answers, since
    nothing above it can hold any. Invalidate both parents on a move.
    Recursion is bounded. A deeper question unwinds without storing
    anything, is answered from the bottom of the stack and is then found
    in the cache.
    [Flex](../../frameworks/ui/Sources/BitmeadowUI/Layout/Flex.swift) lines
    keep their items, running totals and runs between passes. Resume at
    the first changed item when no item shares space. Otherwise share
    again without asking unaffected children. Break wrapped runs from
    the one a change can reach to the first break that did not move, and
    place only runs that moved. Offer a definite cross size to stretched
    children from the start. Share the space left over by freezing only
    the violations in the direction of the net correction.
    [Grid](../../frameworks/ui/Sources/BitmeadowUI/Layout/Grid.swift)
    resolves columns before measuring rows and bounds each axis to 1,024
    tracks. Skip a contribution only if no spanned track can grow from
    it. Implicit tracks of one fixed length take no storage. Track mixed
    placement with a temporary row bitmap. Fully explicit grids and
    forward-only automatic rows need none.
    A percentage requires a definite base. Treat unresolved sizes
    as automatic and unresolved tracks as content-sized during intrinsic
    measurement. Never iterate a child contribution against its own result.
    Position absolute children outside flow against the nearest positioned
    ancestor's padding box or the root's. Static ancestors translate that
    box into local coordinates. Hidden children reserve space and excluded
    subtrees receive zero frames. Views own clipping and scroll offsets.
    Publish children before their parent. A node counts as changed when
    its visibility, frame, insets, overflow or baselines differ.
    Views receive their frames in that order after the pass.
    [View layout](../../frameworks/ui/Sources/BitmeadowUI/ViewLayout.swift)
    exposes styles, tracks, constraints and results through BitmeadowUI.
    Keep offers, traversal and caches internal. The scheduler
    defers reentrant edits until changed frames have been delivered.
    Each view records its position in its parent, and a parent names its
    dirty and pending children by position. Renumber and drop those
    names on every insertion, move and removal. An edit marks ancestors
    until it meets one already marked since the last time anything read
    a summary. Reading one starts a new interval.
    Change a view's children only through `editChildren`, which edits
    them outside the property, so no read of it needs a runtime check.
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
- **Editors through Collider.** `collider lsp` serves the Build Server
  Protocol to SourceKit-LSP: each module is a build target whose sources and
  compiler arguments come from the declaration Collider builds from.

## Frameworks

Use the [current graph](../../collider/internal/modules/bitmeadow.go) for
builds and the [runtime architecture](../architecture/bitmeadow-runtime-architecture.md#package-graph) for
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

Use release for development, optimized tests, benchmarks and the
development runtime. Debug builds support stepping through unoptimized
code. Each sanitizer configuration links its own instrumented frameworks.
Build the SDK with the separate `sdk` configuration on every role. It omits
test access and retains resilient public interfaces.

## ABI and performance policy

Keep driver types, Skia build choices and native handles outside
portable application interfaces. Preserve existing `import Bitmeadow` source without configuration.
Do not freeze experimental flags or a backend enumeration into the ABI.

Include the [Wasm consumer](../architecture/system-architecture-qualification.md#wasm-portability)
in the public source review. Separate the compiler's module boundaries
from the deployment link model. Verify static linking, entry points,
dead stripping, runtime imports and loader compatibility on Wasm.
Keep the native checks independent of Wasm qualification. Diagnose
an unsupported interface or availability rule before promising a slice.
Verify that a shared application needs no conditional imports.

- **Admission.** Reconcile every exported module, signature, re-export
  and serialized dependency against the [consumer inventory](../architecture/system-architecture-qualification.md#baseline-review).
  Run the supported product fixtures against a staged SDK with only
  approved interfaces visible. Include a headless Foundation program,
  an ordinary app, desktop and session clients on Linux and a GPU client.
  Record removals and source migrations against the last published SDK.
  Do not publish a baseline for an accidental leak. Confirm the [source split](../architecture/system-architecture-qualification.md#gpu-product-and-viewport)
  removed the engine facade and shader modules before baselining BitmeadowGPU.
- **Baselines.** The [native release checks](../architecture/system-architecture-qualification.md#baseline-review)
  compare the staged API and ABI descriptors with each role's public
  interfaces. Accept both descriptor pairs. The removal fixture names
  the broken declaration and passes after recording the change. Keep
  `AccessibilityID` resilient. The [matched release comparison](../architecture/system-architecture-qualification.md#native-release-follow-up)
  qualifies projection separately and retains [construction work](../architecture/system-architecture-qualification.md#accessibility-construction-follow-up)
  for a production benchmark.
- **Deployment.** Keep Swift availability for actual OS APIs. Swift 6.4.3
  expanded `-define-availability` for `@available(Bitmeadow 1.2, *)` to
  `@available(macOS 27.0, *)` in the emitted interface. Mapping it to
  Bitmeadow or Linux instead warned and dropped the guard. Neither preserves
  an independent Bitmeadow version. Use capability checks only for optional
  features such as device support. The SwiftPM package resolves the
  matching implementation and runtime together. Follow the
  [runtime compatibility contract](../distribution/swift-sdk-distribution.md#runtime-compatibility)
  when upgrading an application.
- **Layout and specialization.** Both native consumers and GPUCore suites
  passed with resilient texture, blend, stencil and resource creation
  values. Keep their initializers out of client code. Group the exceptions
  by the work they perform.
  - Freeze Point, Size and Rect. Inline their initializers and the
    rectangle's origin and size, since every frame a client reads crosses
    the SDK boundary. Resilient layouts made those reads
    [1.58 times](../distribution/prebuilt-swift-sdk-plan.md#phase-1--build-the-sdks-objects-once-on-every-role)
    as slow.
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
- **The SDK compiles by role.** The [package boundaries](#invariant) give
  each role's settings. Keep ordinary release builds keyed on package
  interfaces. Judge an application's speed on the `sdk` build, as the
  Mac's display lane does. The
  [native release comparison](../architecture/system-architecture-qualification.md#native-release-comparison)
  predates it and exercises package optimization in every framework.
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

## SDK delivery

[Swift SDK distribution](../distribution/swift-sdk-distribution.md)
owns the published products, packaging and deployment contract. Require
a consumer of each platform's [one graphics API](../architecture/bitmeadow-runtime-architecture.md#platform-and-backend-independence)
without other drivers, headers or shader tools. Keep native dependencies outside the Wasm package graph.

Repeat the [native consumer checks](../collider/collider-build-qualification.md#native-sdk-delivery)
on each release. Downstream projects verify their own pins independently.
Keep private sources and credentials out of public verification.
