# Native framework architecture

## Invariant

Nucleus's Swift is a set of frameworks in a strict layer order, structured as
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
  bundle their matching runtime. The [native Swift deployment plan](../collider/native-swift-deployment-plan.md)
  retires the cross-release Swift ABI check in Phase 3 and changes
  Collider's framework compilation and reuse rules in Phase 5.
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
  - The shipping configuration adds `-allow-non-resilient-access` and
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
    shipping build with its public `.swiftinterface`, a remote `binaryTarget`
    in the SDK's package: an application compiles none of Nucleus and bundles its matching runtime.
  - Linux development prefixes include public interfaces beside the
    libraries the session and shell load. Independently installed
    applications resolve their own [SDK dependencies](../distribution/swift-sdk-distribution.md#runtime-compatibility).
  - Where SwiftPM cannot consume a binary Swift module, as on Linux, the
    SDK's slice ships the frameworks' sources, built from the same
    declarations.
  - GPU consumers build against `NucleusGPU`.
    Engine-specific code stays outside the platform SDK.
  - [Aufbau](../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutSolver.swift)
    is internal to NucleusUI. The main-actor solver walks participating
    views using explicit stacks. Each view owns its style. Its connected
    root owns the [dense store](../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutStore.swift)
    of rules, caches and logical geometry. Compile [rules](../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutRules.swift)
    on first attachment and each authored style change. Move rules with
    the record. Resolve percentages and direction against each offer
    and apply hidden-member exclusion at lookup. Keep grid definitions,
    constraints and box edges off the common path.
    Resolve stable slots through the
    current dense index. Validate the attachment generation before
    delivering a changed result. Keep native order authoritative and
    maintain child ranges at membership edits. Use native child slots
    directly when all participants precede manual children. Index only
    mixed ranges and rebuild them if their membership revision differs.
    Leave manual children and scroll documents outside the enclosing layout.
    End exclusive state access before measuring or descending.
    Take [scratch buffers](../../frameworks/ui/Sources/NucleusUI/Aufbau/LayoutScratch.swift)
    out of the store for the duration of each traversal. Nested queries
    acquire independent buffers. Keep indices across growth, restore
    parent ranges on pop and release every view reference before
    returning bounded spare capacity to the root. Trim on contraction.
    Keep each child's assigned proposal and local result in its slot.
    Keep child assignments only in the current pass. Retain line
    contributions for refit, resizing and wrapping. Read sibling
    extents from committed frames when a fixed line shifts.
    A query or provisional offer computes metrics and the offsets
    needed for baselines. Neither consumes pending delivery. Share
    one intrinsic measurement. For each combination of definite axes,
    keep the latest bounded query and provisional measurement separately.
    Drop these entries on edits, even between a query and placement.
    Resolve percentages before comparing constraints. Require an exact
    match including direction and environment. Only leaves can reuse
    a fixed axis with different redundant bounds, since both bounds
    delivered to measurement equal the same definite size. Keep
    intrinsic modes distinct. Check the root attachment, original
    proposal and clean state before reading rules or children.
    Queue intrinsic, style, membership, environment and assignment edits
    by attachment in the root store. Merge reasons in place. Keep one
    entry inline and reuse bounded capacity for batches. Retire queued
    entries before a slot can be reused. Invalidate both parents on a move.
    Drain before a query or placement, validating generations and following
    parent tokens. A direct edit must reach its parent even if the last
    query skipped the child. Merge paths at an already invalid ancestor
    once its dependent measurements are gone. Link affected children by
    committed ordinal and discard that list on membership changes.
    Resolve affected containers from the leaves up. Split a fork only
    when every affected child kept its rules and received one proposal.
    Otherwise redistribute the container. Compare size and both baselines
    under the committed offer. Merge changes before redistributing a
    shared parent. Assign down from the highest affected containers,
    reusing complete child plans only under the same resolved proposal.
    A new root offer or membership invalidates the corresponding shortcut.
    Settle visible overflow after placement, recomputing each affected
    ancestor's extent from committed children until it holds or propagation
    stops at a clip or scroll boundary. Only completed assignment can clear
    a pending branch. A changed result includes visibility, the local
    frame, insets, overflow and baselines.
    [Flex](../../frameworks/ui/Sources/NucleusUI/Aufbau/Flex.swift) resolves
    each line before cross-axis alignment. When a single line has a
    definite cross size, measure automatic stretched children with that
    size from the first proposal. Deduct margins and apply item limits.
    Wrapping and content-sized lines determine the cross size from the
    items first. A deferred basis supplies no measured contribution.
    Count the distributed proposal as its first sizing request. During
    redistribution, keep resolved limits and weights in line-local
    storage. Accumulate remaining space in source order and freeze only
    violations in the direction of the net correction.
    [Grid](../../frameworks/ui/Sources/NucleusUI/Aufbau/Grid.swift)
    resolves columns before measuring rows and bounds each axis to 1,024
    tracks. Skip a contribution only if no spanned track can grow from
    it. A stretched item in a resolved row can wait for final assignment.
    Keep baseline participation independent of track growth. Track
    mixed placement with a temporary row bitmap. Reserve overlapping
    explicit areas before automatic items. Fully explicit grids and
    forward-only automatic rows need no bitmap.
    A percentage requires a definite base. Treat unresolved sizes
    as automatic and unresolved tracks as content-sized during intrinsic
    measurement. Never iterate a child contribution against its own result.
    [Placement](../../frameworks/ui/Sources/NucleusUI/Aufbau/Placement.swift)
    positions absolute children outside flow against the nearest positioned
    ancestor's padding box or the root's. Static ancestors translate that
    box into local coordinates. Hidden children reserve space and excluded
    subtrees receive zero frames. Views own clipping and scroll offsets.
    Reuse a prefix of a fixed flex line only when a single edited item
    cannot move earlier items or change the parent's size or baselines.
    Include the whole line if prior overflow was nonzero. With zero prior
    overflow, visit the edited item and include the suffix only if the
    item's main extent changed.
    Reuse measured sizes during wrapping only when the line length cannot
    affect child proposals. Recompute line breaks, origins and baselines.
    Changing the cross-axis proposal, direction or measurement environment
    requires a fresh sizing pass. Publish a measured leaf directly only
    when it has no insets or descendants. An empty flow can still contain
    absolute children.
    [View layout](../../frameworks/ui/Sources/NucleusUI/ViewLayout.swift)
    exposes styles, tracks, constraints and results through NucleusUI.
    Keep proposals, traversal, plans and caches internal. The scheduler
    defers reentrant edits until changed frames have been delivered.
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

Use release for development, optimized tests, benchmarks and the
development runtime. Debug builds support stepping through unoptimized
code. Each sanitizer configuration links its own instrumented frameworks.
Build the macOS SDK with the separate shipping configuration. It omits
test access and retains resilient public interfaces.

## ABI and performance policy

Keep driver types, Skia build choices and native handles outside
portable application interfaces. Review any launch preferences against
an external Swift consumer in [graphics Phase 3](../graphics/graphics-backend-architecture-plan.md#phase-3--select-a-path-at-launch).
Preserve existing `import Nucleus` source without configuration.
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
  features such as device support. The SwiftPM package resolves the
  matching implementation and runtime together. Follow the
  [runtime compatibility contract](../distribution/swift-sdk-distribution.md#runtime-compatibility)
  when upgrading an application.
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
  build adds `-allow-non-resilient-access` and
  `-package-cmo`, and its compiles key on the binary modules they import.
  Keep ordinary release builds keyed on package interfaces. The
  [native release comparison](../architecture/system-architecture-qualification.md#native-release-comparison)
  exercises both configurations.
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
a [single-backend consumer](../graphics/graphics-backend-architecture-plan.md#phase-4--ship-the-selected-configurations)
without other drivers, headers or shader tools. Qualify mixed configurations
when two paths ship. Keep native dependencies outside the Wasm package graph.

Repeat the [native consumer checks](../collider/collider-build-qualification.md#native-sdk-delivery)
on each release. Downstream projects verify their own pins independently.
Keep private sources and credentials out of public verification.
