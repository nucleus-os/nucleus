# Internal module naming plan

Status: active. Phases 1 through 4 passed. Verify desktop and session coverage
and the final staging audit against the
[accepted external contract](system-architecture-qualification.md#baseline-review)
and [frameworks Phase 6](../frameworks/nucleus-frameworks-plan.md#phase-6--set-the-abi-and-performance-policy).
Finish before frameworks Phase 7 assembles the published SDK.

## Invariant

Use a domain name for each internal module, package and source directory.
Keep `Nucleus` where a consumer relies on that identity or where removing
it introduces a demonstrated ambiguity. A reader should learn what an
internal dependency does from its import. Keep module boundaries, ownership,
visibility, behavior and deployment contracts fixed throughout this work.

The [execution order](../README.md#frameworks-and-sdk-publication) gives
this migration one place. Earlier phases move ownership and settle the
public surface. They need no extra directory moves for this plan. Work
from their final declarations, including intervening changes on other
tracks. Never reconstruct an old module just to rename it.

## Decisions at entry

| Identity | Decision |
| --- | --- |
| Products and public modules | Preserve `Nucleus`, `NucleusFoundation`, `NucleusDesktop`, `NucleusSessionProtocol` and `NucleusGPU` on their approved targets. Preserve every approved specialist module, re-export and public declaration, including unprefixed names. The engine facade, private shaders and their tests have already left. |
| Internal Swift and Clang modules | Remove the leading product name. Keep meaningful owner and technology qualifiers. Examples for surviving modules include `FramePlanning`, `RenderModel`, `RendererVulkan`, `RendererVulkanC`, `TextRenderingBridge` and `AndroidHostLifecycle`. Apply the same rule to private implementation frameworks shipped inside the SDK. |
| Validation | Use `FramePlanningTests`, `RendererTestSupport`, `LinuxHostFixtureApp` and `HeadlessBenchmarks`. Apply the rule even to tests of public frameworks, so `NucleusUITests` becomes `UITests` if unique. Name an umbrella test for its subject, such as `ApplicationUmbrellaTests`. |
| Installed names | Preserve the [product identities](nucleus-runtime-architecture.md#product-identity), including `NucleusCompositor`, `NucleusShell`, `NucleusShellPamHelper`, `nucleus` and `nucleus-gpu-performance`. Keep an executable target name when it supplies the installed basename. Where assembly maps a private target to a separate basename, use `SessionCommand` and `GPUPerformanceService` for the corresponding targets. |
| Packages | Keep the SDK repository and package identity, product names, Swift `-package-name Nucleus` access boundary, distinct external client identity, Go import path, Android namespace, Gradle library project and published native artifacts. Rename private package roots, generated targets and dependencies where their names are only local labels. Preserve upstream names, including pinned packages and generator dependencies. |
| Paths | Match a module's dedicated source and test leaf to its final name. Keep shared roots, platform directories, language subtrees and conventional `include`, `Sources` and `Tests` segments. Move a nested header namespace with its module when private. Preserve stable document paths, tool commands, skill identities, submodule paths and installation locations. |
| Other identifiers | Update module-qualified references, matching entry files, generated identifiers and test selectors. Preserve public types, C linkage namespaces, product strings, configuration, wire and persisted names. A type or free function with a similar spelling is independently owned. This migration does not restyle unrelated declarations. |

Decide by the approved interface and actual consumers. For example, check
the final disposition of configuration, IPC, Wayland host, DMA-BUF, Metal,
profiling and GPU modules individually. A framework can be public without
being a product. An internal module can still collide in a client's Linux
source build. A package-visible protocol can have a separate source contract.
Keep `NucleusControlProtocol` if such a contract survives. Record its
consumer or migrate all same-build users to `ControlProtocol` together.

Compare proposed names across all first-party and dependency modules,
system SDKs, Clang maps, generated products, importable types, executable
helpers and staged paths. Include case folding, SwiftPM target normalization,
library basenames and names seen only together in downstream builds.
`Foundation`, `Metal` and `Synchronization` already have system meanings.
Retain `NucleusSynchronization` for the lock module if it survives under
that name. Prefer a precise domain qualifier for other collisions, such
as `ResourceOwnership` for an ambiguous `Resources`. Check names like
`Renderer` against same-named types in qualified expressions. Record the
conflicting consumer and failing lookup for each collision exception.
Never solve a collision by changing visibility or adding an alias.

## Phase 1 — Reconcile the final graph

Take the Phase 11 owner map, public interfaces, API and ABI reports,
product manifests, target support, runtime closures and qualification
results as the control. Refresh them for any intervening changes before
editing. Resolve discrepancies with their owner. A public break belongs
in a separate contract change. Do not regenerate the approved baseline
to absorb a rename.

Build one migration table in this plan, replacing the historical inventory
below. Use one row per final module, package or independent path identity.
Record owner, kind, old and final name and path, target conditions,
visibility, package, link unit, installed output, affected consumers,
phase, decision and evidence. Map every historical entry to zero, one or
many final owners. Cite the removal or merge for every missing entry.
Add each new declaration, including unprefixed ones that can collide.
An unchanged identity needs a reason. Give every renamed output exactly
one producer.

1. Enumerate Collider's complete first-party declarations, package inputs,
   explicit source lists, excludes, generated files, headers, tools,
   platform conditions, link-only inputs, runtime helpers, tests and
   harnesses. Include disconnected and conditional targets. For each
   supported root capture `collider graph MODULE --platform TARGET --json`
   on Linux, macOS and Android as applicable. Use the separate Wasm and
   Windows fixture inventories for targets outside that command.
2. Cross-check tracked paths and contents independently. Start with
   `git ls-files` and `git grep -n -I -i nucleus` at the repository root.
   Include dotfiles, symlink targets, path components, mixed case, C
   macros, lowercase and hyphenated names. Inspect assembled strings,
   globs, regular expressions, prefix tests and paths derived from
   module names. Inspect generated manifests and staged payloads separately.
   Keep vendor contents under their own identity.
3. Resolve path mismatches by source membership. Earlier shell suites
   lived under `NucleusShellInputTests` and `NucleusShellLoopTests`
   while declaring auth-wire and window-client runtime tests. Render
   server support selected a subdirectory under a shared test root.
   Check nested Skia headers, text includes and Android language roots.
   Investigate standalone maps such as `NucleusReactor.modulemap`, which
   declared `NucleusCompositorReactor` outside the original module list.
   Remove obsolete inputs once all consumers and generators are accounted for.
4. Check the final table against the collision rules. Compare clean
   and warm `collider plan` results for the affected task selections,
   record representative run keys and test counts, and predict the
   changes for each phase using the [invalidation matrix](../collider/collider-build-qualification.md#invalidation-matrix).

Gate on zero unclassified entries, unique target and output names, a
reviewed exception list and a reproducible control for each consumer.

## Rules for every rename

Change one owner and every reference to it together. Move its focused
tests, support, fixtures and harnesses with it. Update later owners'
imports immediately, even when their own names change in a later phase.
For shared validation code follow the defining owner. Delete superseded
paths and outputs from generators and staging lists. Leave no dual reads,
forwarders, module aliases or temporary graph exceptions.

- Update Swift imports with every access modifier, `@testable`,
  `@_exported`, `canImport`, qualified names, extensions, macros,
  generated imports, indirect type lookup and module-sensitive reflection.
  Check diagnostic strings, runtime class lookup, serialized type keys
  and filter expressions against actual behavior.
- Update Clang maps, umbrella headers, include paths and guards, generated
  Swift headers, C and C++ imports, pkg-config lookup, flags, archive
  membership, module caches and native linker inputs. Preserve foreign
  ABI symbols and external package identifiers. Inspect install names,
  loader paths and dynamic dependencies including private frameworks.
- Update Collider declarations, platform and domain rules, product and
  validation roots, tasks, lane filters, fixtures, independence tests,
  generators, SDK staging, editor targets and generated compiler arguments.
  Inspect CI selectors, hooks, bootstrap, toolchain inputs, trace process
  filters, sanitizer suppressions, benchmark labels and packaging recipes.
  Update live documentation, diagrams, examples, SDK skills, agent guides
  and every downstream plan with the same change. Preserve measured
  historical evidence with its original revision and label.
- Compare graphs after translating names and paths through the table.
  Require identical edge kinds, platforms, owners, public sets, helpers,
  link grouping, source membership and workload coverage. Exercise
  positive and rejected dependencies under the [framework rules](../collider/collider-architecture.md#frameworks).
  Run `collider --go-tool test ./...` from Collider's Go module for
  Collider changes and the affected Collider builds and test lanes on
  their owning roles. Verify selected, discovered and executed tests by
  identity. A renamed filter matching zero tests fails.
- Compare predictions with resolved keys, `collider explain`, run records
  and [independence fixtures](../collider/collider-build-qualification.md#independence-fixtures).
  Expect renamed compiles, changed importers, consuming links, loaded
  library lanes and affected packages to rebuild. Follow actual interface
  and binary inputs for transitive recompilation. Require reuse below and
  beside the change, including unrelated bindings and prebuilt dependencies.
  Account for shared recipe changes separately. Repeat unchanged for warm
  reuse. Record evidence and revise remaining rows before advancing.

## Phase 2 — Make name changes safe in Collider

Use the final development tooling location. Check the successors of
`modules.Domain`, target support checks, validation classification and
catalog selection. Replace ownership inferred from removable prefixes
with the final owner and platform declarations wherever stripping the
prefix would change policy. Keep legitimate binding names distinct.
For example, a Wayland benchmark must stay a validation workload, and
a Vulkan renderer must never be classified as the Vulkan binding.

Check the visibility and package identity used for compiler invocations,
source-package generation, external clients and BSP. Exercise the naming
rule at graph construction with a private prefixed module, a justified
collision, a public framework and a helper with an installed identity.
Use the migration table to account for pending names until their phase.
Reject new unexplained prefixes and duplicate outputs. Keep permanent
exceptions beside their owner with the reason. Avoid a second registry
of public names.

Gate on the original graph and workload selection, equivalent rejection
of forbidden imports, link-only and helper edges, and useful diagnostics
for rejected names. Require unchanged product keys for policy-only edits
that leave resolved build inputs identical.

## Phase 3 — Rename portable frameworks and native mechanisms

Work in dependency order through the final foundation, system,
diagnostics, graphics, typography, animation, composition, rendering,
presentation, input, accessibility, windowing, transfer, UI, application,
desktop, configuration, IPC and GPU framework owners. Include private
frame planning, resource tracking, clocks, blocking and secure-memory
shims, application assembly support and generated bindings they own.
Use the audited GPU split. Keep the public GPU programming model
independent of the desktop renderer. Preserve existing neutral names.

Gate on standalone framework consumers, direct import evidence, headless
layout and render tests, resource lifetime and synchronization checks,
and the [Wasm controls](system-architecture-qualification.md#wasm-portability)
including returning host and browser comparisons. Rebuild the existing
Windows development fixtures with their copied module maps and relative
header paths where affected. Confirm the independent GPU client and
renderer still build without one another.

## Phase 4 — Rename backends, platforms and host assembly

Follow dependency order through bindings, drawing and device backends,
platform integrations and private product assembly. Preserve the public
facades under `products/`. Keep generators host-only. Apply these checks
to the qualified combinations at entry.

| Owner | Coupled work and gate |
| --- | --- |
| Graphics and text | Update Skia Graphite's source selection, private header namespaces, module maps, text bridge and archive assembly. Distinguish `NucleusSkia` as a shared link unit and SDK artifact from its constituent modules. Preserve distributed artifact names. Verify single inclusion, native symbol resolution, text layout, offscreen draws and backend tests. |
| Linux | Cover reactor, primitives, D-Bus, device access, accessibility, Wayland client, window host, input, pasteboard and presentation. Verify application launch, input and transfer, teardown and external image handling. Keep the server independent of the client. |
| macOS | Check AppKit host, drawable integration, Metal backend, bundle embedding, framework install names and symbol files. Launch the host fixture and load the staged frameworks with the supported consumer compilers. |
| Android | Update private C, lifecycle, core, JNI and deployment targets, generated SwiftPM manifest, bindings extraction inputs and actual generated source lists. Keep `dev.nucleus.android`, Kotlin API, `Java_dev_nucleus_android_NucleusNative_` exports and `libnucleus-android.so`. Verify extraction, link, AAR contents, smoke APK and lifecycle tests. |
| Web and other qualified targets | Check loader, import and export names, browser bindings, generated glue, recording target and any selected drawing implementation. Compare actual artifacts and callbacks. Repeat existing platform probes without adding a new supported target. |

Gate on the affected host fixtures, device loss and teardown cases,
generated-source reproducibility and target-specific package consumption.
Verify that private framework names resolve from a fresh staging tree
and from an existing development checkout after incremental regeneration.

## Phase 5 — Rename desktop and cross-product validation modules

Cover compositor policy, scene, transactions, protocol adapters, input,
capture, scheduling, DRM, render server and runtime assembly. Continue
through desktop contracts, session supervision, configuration persistence,
services, control clients, shell features, authentication and helpers.
Keep session, compositor and shell install closures separate. Check
service units, sockets, PAM configuration, launch paths, desktop entries,
package file lists, environment keys and runtime helper discovery against
the unchanged installation contract.

Finish independent qualification packages, conformance clients, stress
and sanitizer harnesses, benchmarks, probes and test executables. Check
test discovery and skip lists, trace collection, symbolication and
result aggregation. Preserve the mapping to prior measurements.

Gate on the existing compositor interoperability and presentation checks,
independent shell selection, restart and recovery, service reconnection,
rejected access, lock and capture revocation, and the same session and
sanitizer coverage. Require desktop-only changes to reuse portable Web
and unrelated native products. Reconcile the complete table again.

## Phase 6 — Verify the external contract and remove residue

1. Rebuild and stage each target through Collider using the same staging
   recipes as the Phase 11 control. Compare fresh outputs
   with an incremental build over the old layout. Inspect generated
   packages, target dependency lists, module maps, Swift interfaces,
   framework bundles, libraries, debug symbols, archives, runtime trees,
   DocC links and editor indexes. Verify BSP preparation, navigation and
   test discovery after reopening the workspace. An old cached product
   may remain unreachable in storage. No build or launch may find it
   through an obsolete search path.
2. Compare API, ABI, re-exports, availability and public symbol reports
   with the accepted Phase 11 control. Require zero public differences.
   Load public interfaces in a fresh cache without private modules.
   Compile clean external consumers of all five products on their
   supported targets without checkout access. Check the macOS frameworks
   and Linux source manifest, including private dependencies. Frameworks
   Phase 7 repeats the checks on the shipping build and published packages.
   Repeat Android and Web artifact checks for their qualified surfaces.
   Verify GPU shader consumption and composited exchange without private
   engine inputs. Preserve the [frameworks performance and compiler gates](../frameworks/nucleus-frameworks-plan.md#phase-6--set-the-abi-and-performance-policy).
3. Repeat both Phase 1 scans. Search each retired name and path literally
   as well as by component in generated and tracked content. Classify
   overlapping public names, fixed external identifiers and historical
   measurements by context. Require zero live references to retired
   identities, zero orphaned paths, zero unclassified prefixes, no
   pending exceptions and no new ambiguous names. Verify all graph
   roots, selected tests, resolved keys and run records on both roles.
4. Move the naming rule to [product identity](nucleus-runtime-architecture.md#product-identity),
   graph enforcement to Collider architecture and the repeatable checks
   and results to [system qualification](system-architecture-qualification.md).
   Retain only justified exceptions. Update the SDK guidance and downstream
   plans, replace incoming links with the durable evidence, remove this
   plan and run `tools/check-hygiene.sh docs`. Hand the verified names
   and staging results to frameworks Phase 7.

## Gate evidence

The [graph and SDK comparisons](system-architecture-qualification.md#internal-module-names)
cover the complete mapping below. The policy-only control preserved
all 120 selected keys. The renamed sources passed the Go suite,
macOS suites including Apple GPU workloads, Android packaging and
the portable Web controls. Run the virtual session and GPU lanes
against the renamed shell and compositor with the same installed
basenames. Derive the PAM fixture's process name from its executable.

## Migration table

Control `fc94424a` includes all 254 declarations in 93 Linux, 24 macOS
and one Android root reports. L, M and A record actual reachability.
Consumer numbers identify direct edges including header and link uses.
A single spelling stays fixed. Unmarked units and outputs follow the
target. Package access stays `Nucleus` except for external clients and
the pinned packages listed by name. Preserve all five upstream roots,
their source lists and exclusions, the Android Gradle and JNI identities,
generated SwiftJava inputs and the SDK package and product names.
`GPUPerformanceService` still installs as `nucleus-gpu-performance`.

The transfer stub left in `4e979ed6`. The engine facade left with the
[GPU split](system-architecture-qualification.md#gpu-product-and-viewport).
The orphaned reactor map had neither its named header nor a generator or
consumer. The Skia include namespace follows its source folder. The
control message module has only same-build imports and no staged public
interface. Preserve the actual control messages. Swift's Synchronization
already supplies Mutex, so the lock module keeps its distinct spelling.
Use TimeConversion, ResourceOwnership, SessionSupervision and DesktopControlClient
to distinguish the responsibilities from common names and imported types.

| # | Module | Source | Domain / kind | OS | Access or package | Unit or output | Users | Phase or reason |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `SwiftJava` | `` | package / library | A | swift-java | - | 96 | external |
| 2 | `InternalCollectionsUtilities` | `Sources/InternalCollectionsUtilities` | package / library | L | swift-collections | - | 3, 4, 5 | external |
| 3 | `SpanPreview` | `Sources/SpanPreview` | package / library | L | swift-collections | - | 4 | external |
| 4 | `DequeModule` | `Sources/DequeModule` | package / library | L | swift-collections | - | 115 | external |
| 5 | `OrderedCollections` | `Sources/OrderedCollections` | package / library | L | swift-collections | - | 115, 202 | external |
| 6 | `CSystem` | `Sources/CSystem` | package / c-library | L | swift-system | - | 8 | external |
| 7 | `CSystemStatFS` | `Sources/CSystemStatFS` | package / system-library | L | swift-system | - | 8 | external |
| 8 | `SystemPackage` | `Sources/System` | package / library | L | swift-system | - | 109 | external |
| 9 | `ArgumentParserToolInfo` | `Sources/ArgumentParserToolInfo` | package / library | L | swift-argument-parser | - | 10 | external |
| 10 | `ArgumentParser` | `Sources/ArgumentParser` | package / library | L | swift-argument-parser | - | 127 | external |
| 11 | `BinaryParsing` | `Sources/BinaryParsing` | package / library | L | swift-binary-parsing | - | 198, 199, 205 | external |
| 12 | `NucleusResources` → `ResourceOwnership` | `foundation/Sources/NucleusResources` → `foundation/Sources/ResourceOwnership` | foundation / library | LM | private | - | 13, 107 | 3 |
| 13 | `NucleusResourcesTests` → `ResourceOwnershipTests` | `foundation/Tests/NucleusResourcesTests` → `foundation/Tests/ResourceOwnershipTests` | validation / test-suite | LM | private | - | root | 3 |
| 14 | `NucleusGeometry` | `foundation/Sources/NucleusGeometry` | foundation / library | LMA | public | - | 19, 21, 22, 26, 28, 31, 44, 45, 52, 55, 64, 178, 186 | SDK |
| 15 | `NucleusInput` | `foundation/Sources/NucleusInput` | foundation / library | LM | public | - | 21, 31, 45, 178, 248 | SDK |
| 16 | `NucleusSynchronization` | `foundation/Sources/NucleusSynchronization` | foundation / library | LMA | private | - | 18, 20, 44, 47, 48, 59, 67, 71, 73, 74, 87, 92, 95, 99, 109, 120, 125, 127, 164, 167, 180, 202, 207, 212, 232 | collision |
| 17 | `NucleusTime` → `TimeConversion` | `foundation/Sources/NucleusTime` → `foundation/Sources/TimeConversion` | foundation / library | LMA | private | - | 45, 52, 58, 59 | 3 |
| 18 | `NucleusDiagnostics` | `foundation/Sources/NucleusDiagnostics` | foundation / library | LMA | public | - | 19, 20, 46, 52, 58, 59, 62, 64, 126, 178, 179, 180, 183, 199, 201, 202, 205, 207, 223, 232, 233, 248 | SDK |
| 19 | `NucleusFoundation` | `foundation/Sources/NucleusFoundation` | foundation / library | LM | public | - | 250 | SDK |
| 20 | `NucleusDiagnosticsTests` → `DiagnosticsTests` | `foundation/Tests/NucleusDiagnosticsTests` → `foundation/Tests/DiagnosticsTests` | validation / test-suite | LM | private | - | root | 3 |
| 21 | `NucleusTypesTests` → `TypesTests` | `foundation/Tests/NucleusTypesTests` → `foundation/Tests/TypesTests` | validation / test-suite | LM | private | - | root | 3 |
| 22 | `NucleusTextMetrics` | `frameworks/typography/Sources/NucleusTextMetrics` | model / library | LM | public | - | 24, 26 | SDK |
| 23 | `NucleusSecureMemoryC` → `SecureMemoryC` | `frameworks/typography/Sources/NucleusSecureMemoryC` → `frameworks/typography/Sources/SecureMemoryC` | mechanism / c-library | LM | private | - | 24 | 3 |
| 24 | `NucleusTextEditing` | `frameworks/typography/Sources/NucleusTextEditing` | editing / library | LM | public | - | 25, 45, 231, 239 | SDK |
| 25 | `NucleusTextEditingTests` → `TextEditingTests` | `frameworks/typography/Tests/NucleusTextEditingTests` → `frameworks/typography/Tests/TextEditingTests` | validation / test-suite | LM | private | - | root | 3 |
| 26 | `NucleusTypography` | `frameworks/typography/Sources/NucleusTypography` | model / library | LM | public | - | 45, 55 | SDK |
| 27 | `NucleusDmaBufLayout` → `DmaBufLayout` | `frameworks/rendering/Sources/NucleusDmaBufLayout` → `frameworks/rendering/Sources/DmaBufLayout` | model / library | L | private | - | 62, 74, 179, 202, 205, 206, 212, 220, 248 | 3 |
| 28 | `NucleusFramePlanning` → `FramePlanning` | `frameworks/rendering/Sources/NucleusFramePlanning` → `frameworks/rendering/Sources/FramePlanning` | model / library | LMA | private | - | 29, 52, 73, 202, 205, 206, 212, 220, 222 | 3 |
| 29 | `NucleusFramePlanningTests` → `FramePlanningTests` | `frameworks/rendering/Tests/NucleusFramePlanningTests` → `frameworks/rendering/Tests/FramePlanningTests` | validation / test-suite | LM | private | - | root | 3 |
| 30 | `NucleusAnimation` | `frameworks/animation/Sources/NucleusAnimation` | model / library | LM | public | - | 44, 45, 64 | SDK |
| 31 | `NucleusApplicationEvents` | `frameworks/input/Sources/NucleusApplicationEvents` | model / library | L | public | - | 178, 182, 184, 186, 245, 248 | SDK |
| 32 | `NucleusComposition` | `frameworks/composition/Sources/NucleusComposition` | model / library | LMA | public | - | 21, 29, 44, 45, 47, 48, 49, 69, 184, 196, 197, 212 | SDK |
| 33 | `NucleusGraphics` | `frameworks/graphics/Sources/NucleusGraphics` | model / library | LMA | public | - | 21, 26, 28, 32, 34, 35, 44, 45, 47, 48, 49, 52, 55, 58, 62, 63, 64, 69, 70, 73, 75, 76, 77, 85, 87, 90, 94, 179, 195, 196, 197, 202, 204, 205, 206, 207, 211, 212, 213, 220, 240, 241, 245, 248 | SDK |
| 34 | `NucleusPresentation` | `frameworks/presentation/Sources/NucleusPresentation` | model / library | LMA | public | - | 28, 29, 52, 58, 59, 72, 95, 127, 128, 129, 137, 150, 151, 152, 178, 179, 183, 184, 186, 206, 207, 222, 246, 247 | SDK |
| 35 | `NucleusRendering` | `frameworks/rendering/Sources/NucleusRendering` | model / library | LMA | public | - | 52, 57, 58, 59, 62, 73, 76, 92, 94, 95, 179, 180, 184, 195, 202, 205, 206, 207, 212, 214, 220, 241 | SDK |
| 36 | `NucleusWindowing` | `frameworks/windowing/Sources/NucleusWindowing` | model / library | LMA | public | - | 28, 29, 31, 34, 178, 184, 202, 206, 220, 222, 245 | SDK |
| 37 | `TracyBridge` | `bindings/tracy/Sources/TracyBridge` | instrumentation / c-library | LMA | private | - | 38, 51, 100 | neutral |
| 38 | `Tracy` | `bindings/tracy/Sources/Tracy` | instrumentation / library | LMA | private | - | 41, 45, 52, 55, 164, 179, 196, 202, 205, 206, 207, 233 | neutral |
| 39 | `VulkanC` | `bindings/vulkan/Sources/VulkanC` | vulkan-binding / system-library | LA | private | - | 40, 42, 43, 62, 74, 94, 179, 205, 212 | neutral |
| 40 | `Vulkan` | `bindings/vulkan/Sources/Vulkan` | vulkan-binding / library | LA | private | - | 43, 62, 74, 94, 205, 212, 243 | neutral |
| 41 | `TracyTests` | `bindings/tracy/Tests/TracyTests` | validation / test-suite | L | private | - | root | neutral |
| 42 | `VulkanProbeC` | `bindings/vulkan/Tests/VulkanProbeC` | validation / c-library | L | private | - | 43 | neutral |
| 43 | `VulkanTests` | `bindings/vulkan/Tests/VulkanTests` | validation / test-suite | L | private | - | root | neutral |
| 44 | `NucleusLayers` → `Layers` | `core/swift/Sources/NucleusLayers` → `core/swift/Sources/Layers` | model / library | LM | private | - | 45, 46, 48, 49, 58, 59, 63, 69, 70, 85, 87, 90, 183, 195, 196, 197, 202, 206, 211, 216, 220, 222, 233, 245 | 3 |
| 45 | `NucleusUI` | `core/swift/Sources/NucleusUI` | ui / library | LM | public | - | 46, 56, 58, 59, 60, 63, 64, 70, 72, 78, 81, 83, 85, 86, 87, 90, 121, 122, 123, 124, 125, 179, 180, 181, 182, 183, 229, 233, 240, 244, 245, 248 | SDK |
| 46 | `NucleusApp` | `core/swift/Sources/NucleusApp` | ui / library | LM | public | - | 58, 59, 64, 72, 86, 183 | SDK |
| 47 | `NucleusRenderModel` → `RenderModel` | `core/swift/Sources/NucleusRenderModel` → `core/swift/Sources/RenderModel` | model / library | LMA | private | - | 28, 29, 48, 49, 52, 58, 62, 69, 70, 73, 76, 77, 87, 90, 92, 94, 95, 179, 180, 183, 202, 205, 206, 207, 211, 212, 214, 220, 222, 233, 241, 248 | 3 |
| 48 | `NucleusAppHostBundle` → `AppHostBundle` | `core/swift/Sources/NucleusAppHostBundle` → `core/swift/Sources/AppHostBundle` | model / library | LM | private | - | 58, 70, 180, 207, 233 | 3 |
| 49 | `NucleusRenderHost` → `RenderHost` | `core/swift/Sources/NucleusRenderHost` → `core/swift/Sources/RenderHost` | model / library | LM | private | - | 58, 69, 70, 87, 183, 197, 206, 207, 222, 233 | 3 |
| 50 | `NucleusBlockingSynchronizationC` → `BlockingSynchronizationC` | `core/swift/Sources/NucleusBlockingSynchronizationC` → `core/swift/Sources/BlockingSynchronizationC` | mechanism / c-library | LMA | private | - | 52 | 3 |
| 51 | `NucleusSkiaGraphiteBridge` → `SkiaGraphiteBridge` | `core/swift/Sources/NucleusSkiaGraphite/cxx` → `core/swift/Sources/SkiaGraphite/cxx` | skia / c-library | LMA | private | NucleusSkia | 52, 54, 57, 62, 68, 73, 82, 87, 212 | 4 |
| 52 | `NucleusRenderer` → `Renderer` | `core/swift/Sources/NucleusRenderer` → `core/swift/Sources/Renderer` | drawing / library | LMA | private | - | 57, 58, 62, 73, 74, 75, 76, 92, 94, 179, 205, 206, 207, 208, 211, 212, 214, 220, 233, 241, 248 | 3 |
| 53 | `NucleusTextBackendNative` → `TextBackendNative` | `core/render-cxx/skia` | skia / c-library | LMA | private | NucleusSkia | 54, 55 | 4 |
| 54 | `NucleusTextRenderingBridge` → `TextRenderingBridge` | `core/swift/Sources/NucleusTextRenderingBridge` → `core/swift/Sources/TextRenderingBridge` | skia / c-library | LMA | private | NucleusSkia | 55, 94 | 4 |
| 55 | `NucleusTextBackend` → `TextBackend` | `core/swift/Sources/NucleusTextBackend` → `core/swift/Sources/TextBackend` | text / library | LM | private | - | 58, 83, 87, 179, 233 | 4 |
| 56 | `NucleusMetal` | `core/swift/Sources/NucleusMetal` | surface / library | M | public | - | 58, 64, 241 | SDK |
| 57 | `NucleusRendererMetal` → `RendererMetal` | `core/swift/Sources/NucleusRendererMetal` → `core/swift/Sources/RendererMetal` | metal / library | M | private | - | 58, 75, 76, 241 | 4 |
| 58 | `NucleusMacPresentation` → `MacPresentation` | `platforms/macos/Sources/NucleusMacPresentation` → `platforms/macos/Sources/MacPresentation` | mac-presentation / library | M | private | - | 59, 241 | 4 |
| 59 | `NucleusMacHost` → `MacHost` | `platforms/macos/Sources/NucleusMacHost` → `platforms/macos/Sources/MacHost` | host / library | M | private | - | 64, 72 | 4 |
| 60 | `NucleusDmaBuf` | `core/swift/Sources/NucleusDmaBuf` | surface / library | LM | public | - | 64, 87, 179, 212 | SDK |
| 61 | `NucleusRendererVulkanC` → `RendererVulkanC` | `core/swift/Sources/NucleusRendererVulkanC` → `core/swift/Sources/RendererVulkanC` | vulkan / c-library | LA | private | - | 62 | 4 |
| 62 | `NucleusRendererVulkan` → `RendererVulkan` | `core/swift/Sources/NucleusRendererVulkan` → `core/swift/Sources/RendererVulkan` | vulkan / library | LA | private | - | 74, 94, 179, 205, 206, 212, 243 | 4 |
| 63 | `NucleusUIEmbedder` → `UIEmbedder` | `core/swift/Sources/NucleusUIEmbedder` → `core/swift/Sources/UIEmbedder` | ui / library | LM | private | - | 85, 87, 233, 240, 245 | 3 |
| 64 | `Nucleus` | `core/swift/Sources/Nucleus` | assembly / library | LM | public | - | 84, 184, 242, 249 | SDK |
| 65 | `NucleusEncodedImageTestSupport` → `EncodedImageTestSupport` | `core/swift/Tests/Support/EncodedImages` → `core/swift/Tests/Support/EncodedImageTestSupport` | validation / library | LM | private | - | 68, 73, 212 | 3 |
| 66 | `NucleusPresentationBackendContractTestSupport` → `PresentationBackendContractTestSupport` | `core/swift/Tests/Support/PresentationBackendContract` → `core/swift/Tests/Support/PresentationBackendContractTestSupport` | validation / library | LM | private | - | 76, 212 | 3 |
| 67 | `NucleusAndroidHostLifecycle` → `AndroidHostLifecycle` | `platforms/android/Sources/NucleusAndroidHostLifecycle` → `platforms/android/Sources/AndroidHostLifecycle` | model / library | LA | private | - | 71, 95, 96 | 3 |
| 68 | `NucleusSkiaGraphiteTests` → `SkiaGraphiteTests` | `core/swift/Tests/NucleusSkiaGraphiteTests` → `core/swift/Tests/SkiaGraphiteTests` | validation / test-suite | LM | private | - | root | 4 |
| 69 | `NucleusRenderHostTests` → `RenderHostTests` | `core/swift/Tests/NucleusRenderHostTests` → `core/swift/Tests/RenderHostTests` | validation / test-suite | LM | private | - | root | 3 |
| 70 | `NucleusRuntimeGraphTests` → `RuntimeGraphTests` | `core/swift/Tests/NucleusRuntimeGraphTests` → `core/swift/Tests/RuntimeGraphTests` | validation / test-suite | LM | private | - | root | 3 |
| 71 | `NucleusAndroidHostLifecycleTests` → `AndroidHostLifecycleTests` | `platforms/android/Tests/NucleusAndroidHostLifecycleTests` → `platforms/android/Tests/AndroidHostLifecycleTests` | validation / test-suite | L | private | - | root | 3 |
| 72 | `NucleusMacHostTests` → `MacHostTests` | `platforms/macos/Tests/NucleusMacHostTests` → `platforms/macos/Tests/MacHostTests` | validation / test-suite | M | private | - | root | 4 |
| 73 | `NucleusRendererTests` → `RendererTests` | `core/swift/Tests/NucleusRendererTests` → `core/swift/Tests/RendererTests` | validation / test-suite | LM | private | - | root | 3 |
| 74 | `NucleusRendererVulkanTests` → `RendererVulkanTests` | `core/swift/Tests/NucleusRendererVulkanTests` → `core/swift/Tests/RendererVulkanTests` | validation / test-suite | L | private | - | root | 4 |
| 75 | `NucleusRendererMetalTestSupport` → `RendererMetalTestSupport` | `core/swift/Tests/Support/RendererMetal` → `core/swift/Tests/Support/RendererMetalTestSupport` | validation / library | M | private | - | 76, 241 | 4 |
| 76 | `NucleusRendererMetalTests` → `RendererMetalTests` | `core/swift/Tests/NucleusRendererMetalTests` → `core/swift/Tests/RendererMetalTests` | validation / test-suite | M | private | - | root | 4 |
| 77 | `NucleusRenderModelTests` → `RenderModelTests` | `core/swift/Tests/NucleusRenderModelTests` → `core/swift/Tests/RenderModelTests` | validation / test-suite | LM | private | - | root | 3 |
| 78 | `NucleusRetainedSceneTestSupport` → `RetainedSceneTestSupport` | `core/swift/Tests/Support/RetainedScene` → `core/swift/Tests/Support/RetainedSceneTestSupport` | validation / library | LM | private | - | 87 | 3 |
| 79 | `NucleusHostProjectionTestSupport` → `HostProjectionTestSupport` | `core/swift/Tests/Support/HostProjection` → `core/swift/Tests/Support/HostProjectionTestSupport` | validation / library | LM | private | - | 87 | 3 |
| 80 | `NucleusRendererTestSupport` → `RendererTestSupport` | `core/swift/Tests/Support/Renderer` → `core/swift/Tests/Support/RendererTestSupport` | validation / library | LM | private | - | 87 | 3 |
| 81 | `NucleusResourceTestSupport` → `ResourceTestSupport` | `core/swift/Tests/Support/Resources` → `core/swift/Tests/Support/ResourceTestSupport` | validation / library | LM | private | - | 83, 87, 90 | 3 |
| 82 | `NucleusTextRenderingTestSupport` → `TextRenderingTestSupport` | `core/swift/Tests/Support/TextRendering` → `core/swift/Tests/Support/TextRenderingTestSupport` | validation / c-library | LM | private | - | 87 | 3 |
| 83 | `NucleusUITestSupport` → `UITestSupport` | `core/swift/Tests/Support/UIContext` → `core/swift/Tests/Support/UITestSupport` | validation / library | LM | private | - | 72, 87, 124, 240, 244, 245, 248 | 3 |
| 84 | `NucleusUmbrellaTests` → `ApplicationUmbrellaTests` | `core/swift/Tests/NucleusUmbrellaTests` → `core/swift/Tests/ApplicationUmbrellaTests` | validation / test-suite | LM | private | - | root | 3 |
| 85 | `NucleusUIEmbedderTests` → `UIEmbedderTests` | `core/swift/Tests/NucleusUIEmbedderTests` → `core/swift/Tests/UIEmbedderTests` | validation / test-suite | LM | private | - | root | 3 |
| 86 | `NucleusAppTests` → `AppTests` | `core/swift/Tests/NucleusAppTests` → `core/swift/Tests/AppTests` | validation / test-suite | LM | private | - | root | 3 |
| 87 | `NucleusUITests` → `UITests` | `core/swift/Tests/NucleusUITests` → `core/swift/Tests/UITests` | validation / test-suite | LM | private | - | root | 3 |
| 88 | `NucleusBenchmarkMetricsC` → `BenchmarkMetricsC` | `core/swift/Benchmarks/NucleusBenchmarkMetricsC` → `core/swift/Benchmarks/BenchmarkMetricsC` | validation / c-library | L | private | - | 89 | 3 |
| 89 | `NucleusBenchmarkSupport` → `BenchmarkSupport` | `core/swift/Benchmarks/NucleusBenchmarkSupport` → `core/swift/Benchmarks/BenchmarkSupport` | validation / library | L | private | - | 90, 91, 123, 224 | 3 |
| 90 | `NucleusHeadlessBenchmarks` → `HeadlessBenchmarks` | `core/swift/Benchmarks/NucleusHeadlessBenchmarks` → `core/swift/Benchmarks/HeadlessBenchmarks` | validation / executable | L | private | - | root | 3 |
| 91 | `NucleusBenchmarkSupportTests` → `BenchmarkSupportTests` | `core/swift/Tests/NucleusBenchmarkSupportTests` → `core/swift/Tests/BenchmarkSupportTests` | validation / test-suite | L | private | - | root | 3 |
| 92 | `NucleusCoreThreadSanitizerHarness` → `CoreThreadSanitizerHarness` | `core/swift/SanitizerHarnesses/NucleusCoreThreadSanitizerHarness` → `core/swift/SanitizerHarnesses/CoreThreadSanitizerHarness` | validation / executable | L | private | - | root | 3 |
| 93 | `NucleusAndroidC` → `AndroidC` | `platforms/android/c` | platform / c-library | A | private | - | 94, 95, 96 | 4 |
| 94 | `NucleusAndroidPresentation` → `AndroidPresentation` | `platforms/android/swift-presentation` | android-presentation / library | A | private | - | 95 | 4 |
| 95 | `NucleusAndroidCore` → `AndroidCore` | `platforms/android/swift-core` | host / library | A | private | - | 96 | 4 |
| 96 | `NucleusAndroidJNI` → `AndroidJNI` | `platforms/android/swift-jni` | assembly / library | A | private | - | 97 | 4 |
| 97 | `NucleusAndroidDeployment` → `AndroidDeployment` | `platforms/android/swift-deployment` | assembly / library | A | private | - | root | 4 |
| 98 | `GPUMath` | `frameworks/gpu/Sources/GPUMath` | gpu / library | LM | public | - | 99, 101, 102, 105 | SDK |
| 99 | `GPUCore` | `frameworks/gpu/Sources/GPUCore` | gpu / library | LM | public | - | 101, 102, 104, 105 | SDK |
| 100 | `GPUProfile` | `frameworks/gpu/Sources/GPUProfile` | gpu / library | LM | public | - | 102, 103 | SDK |
| 101 | `GPUMetal` | `backends/metal/Sources/GPUMetal` | gpu / library | M | public | - | 102, 105 | SDK |
| 102 | `NucleusGPU` | `products/Sources/NucleusGPU` | gpu / library | LM | public | - | 241 | SDK |
| 103 | `GPUProfileSmoke` | `frameworks/gpu/Sources/GPUProfileSmoke` | validation / executable | LM | private | - | root | neutral |
| 104 | `GPUCoreTests` | `frameworks/gpu/Tests/GPUCoreTests` | validation / test-suite | LM | private | - | root | neutral |
| 105 | `GPUMetalTests` | `backends/metal/Tests/GPUMetalTests` | validation / test-suite | M | private | - | root | neutral |
| 106 | `NucleusLinuxPrimitivesC` → `LinuxPrimitivesC` | `platforms/linux/Sources/NucleusLinuxPrimitivesC` → `platforms/linux/Sources/LinuxPrimitivesC` | platform / c-library | L | private | - | 107, 117 | 4 |
| 107 | `NucleusLinuxPrimitives` → `LinuxPrimitives` | `platforms/linux/Sources/NucleusLinuxPrimitives` → `platforms/linux/Sources/LinuxPrimitives` | platform / library | L | private | - | 109, 117, 176, 199, 201, 202, 220 | 4 |
| 108 | `NucleusLinuxReactorC` → `LinuxReactorC` | `platforms/linux/Sources/NucleusLinuxReactorC` → `platforms/linux/Sources/LinuxReactorC` | platform / c-library | L | private | - | 109, 116, 118, 123 | 4 |
| 109 | `NucleusLinuxReactor` → `LinuxReactor` | `platforms/linux/Sources/NucleusLinuxReactor` → `platforms/linux/Sources/LinuxReactor` | platform / library | L | private | - | 116, 118, 121, 122, 123, 126, 145, 152, 180, 183, 207, 223, 232, 233, 234 | 4 |
| 110 | `NucleusDrmC` → `DrmC` | `platforms/linux/Sources/NucleusDrmC` → `platforms/linux/Sources/DrmC` | drm / system-library | L | private | - | 111, 205, 212 | 4 |
| 111 | `NucleusDrm` → `Drm` | `platforms/linux/Sources/NucleusDrm` → `platforms/linux/Sources/Drm` | drm / library | L | private | - | 179, 205, 206, 212, 214 | 4 |
| 112 | `NucleusLinuxDBusC` → `LinuxDBusC` | `platforms/linux/Sources/NucleusLinuxDBusC` → `platforms/linux/Sources/LinuxDBusC` | platform / system-library | L | private | - | 113 | 4 |
| 113 | `NucleusLinuxDBus` → `LinuxDBus` | `platforms/linux/Sources/NucleusLinuxDBus` → `platforms/linux/Sources/LinuxDBus` | platform / library | L | private | - | 119, 121, 122, 125, 126, 207, 232, 238 | 4 |
| 114 | `NucleusLinuxSessionC` → `LinuxSessionC` | `platforms/linux/Sources/NucleusLinuxSessionC` → `platforms/linux/Sources/LinuxSessionC` | platform / c-library | L | private | - | 126, 246 | 5 |
| 115 | `NucleusThemeAssetIO` → `ThemeAssetIO` | `platforms/linux/Sources/NucleusThemeAssetIO` → `platforms/linux/Sources/ThemeAssetIO` | model / library | L | private | - | 120, 198, 232 | 4 |
| 116 | `NucleusLinuxThreadSanitizerHarness` → `LinuxThreadSanitizerHarness` | `platforms/linux/SanitizerHarnesses/NucleusLinuxThreadSanitizerHarness` → `platforms/linux/SanitizerHarnesses/LinuxThreadSanitizerHarness` | validation / executable | L | private | - | root | 4 |
| 117 | `NucleusLinuxPrimitivesTests` → `LinuxPrimitivesTests` | `platforms/linux/Tests/NucleusLinuxPrimitivesTests` → `platforms/linux/Tests/LinuxPrimitivesTests` | validation / test-suite | L | private | - | root | 4 |
| 118 | `NucleusLinuxReactorTests` → `LinuxReactorTests` | `platforms/linux/Tests/NucleusLinuxReactorTests` → `platforms/linux/Tests/LinuxReactorTests` | validation / test-suite | L | private | - | root | 4 |
| 119 | `NucleusLinuxDBusTests` → `LinuxDBusTests` | `platforms/linux/Tests/NucleusLinuxDBusTests` → `platforms/linux/Tests/LinuxDBusTests` | validation / test-suite | L | private | - | root | 4 |
| 120 | `NucleusThemeAssetIOTests` → `ThemeAssetIOTests` | `platforms/linux/Tests/NucleusThemeAssetIOTests` → `platforms/linux/Tests/ThemeAssetIOTests` | validation / test-suite | L | private | - | root | 4 |
| 121 | `NucleusLinuxAccessibility` → `LinuxAccessibility` | `platforms/linux/desktop/Sources/NucleusLinuxAccessibility` → `platforms/linux/desktop/Sources/LinuxAccessibility` | accessibility / library | L | private | - | 123, 124, 183, 233 | 4 |
| 122 | `NucleusLinuxEnvironment` → `LinuxEnvironment` | `platforms/linux/desktop/Sources/NucleusLinuxEnvironment` → `platforms/linux/desktop/Sources/LinuxEnvironment` | desktop-adapter / library | L | private | - | 125, 233 | 4 |
| 123 | `NucleusLinuxBenchmarks` → `LinuxBenchmarks` | `platforms/linux/desktop/Benchmarks/NucleusLinuxBenchmarks` → `platforms/linux/desktop/Benchmarks/LinuxBenchmarks` | validation / executable | L | private | - | root | 4 |
| 124 | `NucleusLinuxAccessibilityTests` → `LinuxAccessibilityTests` | `platforms/linux/desktop/Tests/NucleusLinuxAccessibilityTests` → `platforms/linux/desktop/Tests/LinuxAccessibilityTests` | validation / test-suite | L | private | - | root | 4 |
| 125 | `NucleusLinuxEnvironmentTests` → `LinuxEnvironmentTests` | `platforms/linux/desktop/Tests/NucleusLinuxEnvironmentTests` → `platforms/linux/desktop/Tests/LinuxEnvironmentTests` | validation / test-suite | L | private | - | root | 4 |
| 126 | `NucleusSession` → `SessionSupervision` | `platforms/linux/session/Sources/NucleusSession` → `platforms/linux/session/Sources/SessionSupervision` | assembly / library | L | private | - | 127 | 5 |
| 127 | `NucleusCommandLine` → `SessionCommand` | `platforms/linux/session/Sources/NucleusCommandLine` → `platforms/linux/session/Sources/SessionCommand` | assembly / executable | L | private | nucleus | 129 | 5 |
| 128 | `NucleusSessionFixture` → `SessionFixture` | `platforms/linux/session/Tests/Fixtures/NucleusSessionFixture` → `platforms/linux/session/Tests/Fixtures/SessionFixture` | validation / executable | L | private | - | 129, 247 | 5 |
| 129 | `NucleusLinuxSessionTests` → `LinuxSessionTests` | `platforms/linux/session/Tests/NucleusLinuxSessionTests` → `platforms/linux/session/Tests/LinuxSessionTests` | validation / test-suite | L | private | - | root | 5 |
| 130 | `NucleusGPUPerformanceC` → `GPUPerformanceC` | `platforms/linux/gpu-performance/Sources/NucleusGPUPerformanceC` → `platforms/linux/gpu-performance/Sources/GPUPerformanceC` | gpu-performance / system-library | L | private | - | 131, 132 | 5 |
| 131 | `NucleusGPUPerformance` → `GPUPerformance` | `platforms/linux/gpu-performance/Sources/NucleusGPUPerformance` → `platforms/linux/gpu-performance/Sources/GPUPerformance` | gpu-performance / library | L | private | - | 132, 133 | 5 |
| 132 | `NucleusGPUPerformanceService` → `GPUPerformanceService` | `platforms/linux/gpu-performance/Sources/NucleusGPUPerformanceService` → `platforms/linux/gpu-performance/Sources/GPUPerformanceService` | assembly / executable | L | private | - | root | 5 |
| 133 | `NucleusGPUPerformanceTests` → `GPUPerformanceTests` | `platforms/linux/gpu-performance/Tests/NucleusGPUPerformanceTests` → `platforms/linux/gpu-performance/Tests/GPUPerformanceTests` | validation / test-suite | L | private | - | root | 5 |
| 134 | `NucleusConfig` | `config/model/Sources/NucleusConfig` | model / library | L | public | - | 127, 137, 139, 143, 144, 145, 146, 147, 150, 152, 155, 198, 201, 202, 207, 208, 211, 218, 221, 232, 233, 238, 246, 247, 248 | SDK |
| 135 | `NucleusIPCTransportC` → `IPCTransportC` | `ipc/transport/Sources/NucleusIPCTransportC` → `ipc/transport/Sources/IPCTransportC` | transport / c-library | L | private | - | 136, 138, 247 | 3 |
| 136 | `NucleusIPCTransport` → `IPCTransport` | `ipc/transport/Sources/NucleusIPCTransport` → `ipc/transport/Sources/IPCTransport` | transport / library | L | private | - | 126, 128, 129, 138, 140, 148, 152, 154, 155 | 3 |
| 137 | `NucleusControlProtocol` → `ControlProtocol` | `ipc/control-protocol/Sources/NucleusControlProtocol` → `ipc/control-protocol/Sources/ControlProtocol` | messages / library | L | private | - | 126, 127, 128, 129, 138, 148, 150, 151, 152, 153, 207, 211, 232, 246, 247, 248 | 5 |
| 138 | `NucleusControlTransport` → `ControlTransport` | `ipc/control-protocol/Sources/NucleusControlTransport` → `ipc/control-protocol/Sources/ControlTransport` | transport / library | L | private | - | 126, 128, 148, 151, 152, 207, 211, 223 | 5 |
| 139 | `NucleusSessionMessages` | `session/protocol/Sources/NucleusSessionMessages` | messages / library | L | public | - | 140, 198, 232, 238 | SDK |
| 140 | `NucleusSessionProtocol` | `session/protocol/Sources/NucleusSessionProtocol` | transport / library | L | public | - | 126, 127, 128, 129, 145, 146, 152, 155, 207, 211, 223, 233, 253 | SDK |
| 141 | `NucleusConfigSyntax` → `ConfigSyntax` | `config/Sources/NucleusConfigSyntax` → `config/Sources/ConfigSyntax` | model / library | L | private | - | 142, 143, 144 | 3 |
| 142 | `NucleusConfigSyntaxTests` → `ConfigSyntaxTests` | `config/Tests/NucleusConfigSyntaxTests` → `config/Tests/ConfigSyntaxTests` | validation / test-suite | L | private | - | root | 3 |
| 143 | `NucleusConfigIO` → `ConfigIO` | `config/Sources/NucleusConfigIO` → `config/Sources/ConfigIO` | service / library | L | private | - | 144, 145, 146 | 5 |
| 144 | `NucleusConfigTests` → `ConfigTests` | `config/Tests/NucleusConfigTests` → `config/Tests/ConfigTests` | validation / test-suite | L | private | - | root | 3 |
| 145 | `NucleusConfigService` → `ConfigService` | `config/config-service-core/Sources/NucleusConfigService` → `config/config-service-core/Sources/ConfigService` | service / library | L | private | - | 126, 146, 152 | 5 |
| 146 | `NucleusConfigServiceTests` → `ConfigServiceTests` | `config/config-service-core/Tests/NucleusConfigServiceTests` → `config/config-service-core/Tests/ConfigServiceTests` | validation / test-suite | L | private | - | root | 5 |
| 147 | `NucleusConfigModelTests` → `ConfigModelTests` | `config/model/Tests/NucleusConfigModelTests` → `config/model/Tests/ConfigModelTests` | validation / test-suite | L | private | - | root | 3 |
| 148 | `NucleusControlClient` → `DesktopControlClient` | `ipc/control-client/Sources/NucleusControlClient` → `ipc/control-client/Sources/DesktopControlClient` | service-client / library | L | private | - | 127, 128, 129, 149, 232, 246, 247 | 5 |
| 149 | `NucleusControlClientTests` → `DesktopControlClientTests` | `ipc/control-client/Tests/NucleusControlClientTests` → `ipc/control-client/Tests/DesktopControlClientTests` | validation / test-suite | L | private | - | root | 5 |
| 150 | `NucleusControlProtocolTests` → `ControlProtocolTests` | `ipc/control-protocol/Tests/NucleusControlProtocolTests` → `ipc/control-protocol/Tests/ControlProtocolTests` | validation / test-suite | L | private | - | root | 5 |
| 151 | `NucleusControlTransportTests` → `ControlTransportTests` | `ipc/control-protocol/Tests/NucleusControlTransportTests` → `ipc/control-protocol/Tests/ControlTransportTests` | validation / test-suite | L | private | - | root | 5 |
| 152 | `NucleusControlService` → `ControlService` | `ipc/control-service-core/Sources/NucleusControlService` → `ipc/control-service-core/Sources/ControlService` | service / library | L | private | - | 126, 153 | 5 |
| 153 | `NucleusControlServiceTests` → `ControlServiceTests` | `ipc/control-service-core/Tests/NucleusControlServiceTests` → `ipc/control-service-core/Tests/ControlServiceTests` | validation / test-suite | L | private | - | root | 5 |
| 154 | `NucleusIPCTransportTests` → `IPCTransportTests` | `ipc/transport/Tests/NucleusIPCTransportTests` → `ipc/transport/Tests/IPCTransportTests` | validation / test-suite | L | private | - | root | 3 |
| 155 | `NucleusSessionProtocolTests` → `SessionProtocolTests` | `session/protocol/Tests/NucleusSessionProtocolTests` → `session/protocol/Tests/SessionProtocolTests` | validation / test-suite | L | private | - | root | 3 |
| 156 | `WaylandClientC` | `bindings/wayland/Sources/WaylandClientC` | wayland-client / system-library | L | private | - | 158, 159, 160, 168, 172, 173, 243, 244, 245 | neutral |
| 157 | `WaylandProtocolTypes` | `bindings/wayland/protocol-runtime/Sources/WaylandProtocolTypes` | wayland-types / library | L | private | - | 159, 164, 165, 171, 173, 178, 179, 181, 182, 202, 217, 220, 245, 248 | neutral |
| 158 | `WaylandProtocolsC` | `bindings/wayland/protocol-runtime/Sources/WaylandProtocolsC` | wayland-client / c-library | L | private | - | 159, 168, 178 | neutral |
| 159 | `WaylandClientDispatch` | `bindings/wayland/Sources/WaylandClientDispatch` | wayland-client / library | L | private | - | 160, 172, 173, 178, 179, 181, 182, 183, 233, 243, 244, 245, 248 | neutral |
| 160 | `WaylandClient` | `bindings/wayland/Sources/WaylandClient` | wayland-client / library | L | private | - | 172, 173, 178, 233, 245 | neutral |
| 161 | `WaylandWire` | `bindings/wayland/Sources/WaylandWire` | wayland-server / library | L | private | - | 164, 165, 170, 171 | neutral |
| 162 | `WaylandSocketC` | `bindings/wayland/Sources/WaylandSocketC` | wayland-server / c-library | L | private | - | 163, 164 | neutral |
| 163 | `WaylandShmWorker` | `bindings/wayland/Sources/WaylandShmWorker` | wayland-server / executable | L | private | - | 164 | neutral |
| 164 | `WaylandServer` | `bindings/wayland/Sources/WaylandServer` | wayland-server / library | L | private | - | 165, 167, 171, 173, 202, 217, 220, 224 | neutral |
| 165 | `WaylandServerDispatch` | `bindings/wayland/Sources/WaylandServerDispatch` | wayland-server / library | L | private | - | 171, 173, 202, 220, 224 | neutral |
| 166 | `ShmProbeC` | `bindings/wayland/Benchmarks/ShmProbeC` | validation / c-library | L | private | - | 167 | neutral |
| 167 | `WaylandShmProbe` | `bindings/wayland/Benchmarks/WaylandShmProbe` | validation / executable | L | private | - | root | neutral |
| 168 | `WaylandClientCTests` | `bindings/wayland/Tests/WaylandClientCTests` | validation / test-suite | L | private | - | root | neutral |
| 169 | `WaylandWireOracleC` | `bindings/wayland/Tests/WaylandWireOracleC` | validation / c-library | L | private | - | 170 | neutral |
| 170 | `WaylandWireTests` | `bindings/wayland/Tests/WaylandWireTests` | validation / test-suite | L | private | - | root | neutral |
| 171 | `WaylandServerTests` | `bindings/wayland/Tests/WaylandServerTests` | validation / test-suite | L | private | - | root | neutral |
| 172 | `WaylandClientTests` | `bindings/wayland/Tests/WaylandClientTests` | validation / test-suite | L | private | - | root | neutral |
| 173 | `WaylandLoopbackTests` | `bindings/wayland/Tests/WaylandLoopbackTests` | validation / test-suite | L | private | - | root | neutral |
| 174 | `NucleusWindowClientContracts` | `platforms/linux/window-client/Sources/NucleusWindowClientContracts` | model / library | L | public | - | 178, 180, 183, 184, 233, 243, 245, 248 | SDK |
| 175 | `NucleusWindowClientProcessC` → `WindowClientProcessC` | `platforms/linux/window-client/Sources/NucleusWindowClientProcessC` → `platforms/linux/window-client/Sources/WindowClientProcessC` | client / c-library | L | private | - | 180, 183, 233, 237 | 4 |
| 176 | `NucleusWindowClientRuntime` → `WindowClientRuntime` | `platforms/linux/window-client/Sources/NucleusWindowClientRuntime` → `platforms/linux/window-client/Sources/WindowClientRuntime` | client / library | L | private | - | 178, 181, 183, 233, 237, 244, 248 | 4 |
| 177 | `NucleusWindowClientXkbC` → `WindowClientXkbC` | `platforms/linux/window-client/Sources/NucleusWindowClientXkbC` → `platforms/linux/window-client/Sources/WindowClientXkbC` | client / system-library | L | private | - | 178 | 4 |
| 178 | `NucleusWindowClientWayland` | `platforms/linux/window-client/Sources/NucleusWindowClientWayland` | client / library | L | public | - | 179, 180, 181, 182, 183, 184, 186, 233, 243, 244, 245, 248 | SDK |
| 179 | `NucleusWindowClientRender` → `WindowClientRender` | `platforms/linux/window-client/Sources/NucleusWindowClientRender` → `platforms/linux/window-client/Sources/WindowClientRender` | presentation / library | L | private | - | 180, 183, 187, 212, 233, 243 | 4 |
| 180 | `NucleusWindowClientHost` | `platforms/linux/window-client/Sources/NucleusWindowClientHost` | host / library | L | public | - | 183, 184, 228, 233, 243 | SDK |
| 181 | `NucleusWindowClientPasteboard` → `WindowClientPasteboard` | `platforms/linux/window-client/Sources/NucleusWindowClientPasteboard` → `platforms/linux/window-client/Sources/WindowClientPasteboard` | client / library | L | private | - | 183, 233, 244, 248 | 4 |
| 182 | `NucleusWindowClientInput` → `WindowClientInput` | `platforms/linux/window-client/Sources/NucleusWindowClientInput` → `platforms/linux/window-client/Sources/WindowClientInput` | client / library | L | private | - | 183, 233, 245, 248 | 4 |
| 183 | `NucleusLinuxHost` → `LinuxHost` | `platforms/linux/window-client/Sources/NucleusLinuxHost` → `platforms/linux/window-client/Sources/LinuxHost` | host / library | L | private | - | 64 | 4 |
| 184 | `NucleusDesktop` | `desktop/Sources/NucleusDesktop` | assembly / library | L | public | - | 185, 252 | SDK |
| 185 | `NucleusDesktopTests` → `DesktopTests` | `desktop/Tests/NucleusDesktopTests` → `desktop/Tests/DesktopTests` | validation / test-suite | L | private | - | root | 3 |
| 186 | `NucleusWindowClientWaylandTests` → `WindowClientWaylandTests` | `platforms/linux/window-client/Tests/NucleusWindowClientWaylandTests` → `platforms/linux/window-client/Tests/WindowClientWaylandTests` | validation / test-suite | L | private | - | root | 4 |
| 187 | `NucleusWindowClientRenderTests` → `WindowClientRenderTests` | `platforms/linux/window-client/Tests/NucleusWindowClientRenderTests` → `platforms/linux/window-client/Tests/WindowClientRenderTests` | validation / test-suite | L | private | - | root | 4 |
| 188 | `NucleusCompositorServerTypes` → `CompositorServerTypes` | `compositor/compositor-core/Sources/NucleusCompositorServerTypes` → `compositor/compositor-core/Sources/CompositorServerTypes` | model / library | L | private | - | 195, 196, 198, 199, 201, 202, 207, 211, 215, 216, 218, 220, 221, 224, 248 | 5 |
| 189 | `NucleusCompositorDrmC` → `CompositorDrmC` | `compositor/compositor-core/Sources/NucleusCompositorDrmC` → `compositor/compositor-core/Sources/CompositorDrmC` | drm / system-library | L | private | - | 205, 212, 247 | 5 |
| 190 | `NucleusCompositorXcbC` → `CompositorXcbC` | `compositor/compositor-core/Sources/NucleusCompositorXcbC` → `compositor/compositor-core/Sources/CompositorXcbC` | xcb / system-library | L | private | - | 199, 219 | 5 |
| 191 | `NucleusCompositorInputC` → `CompositorInputC` | `compositor/compositor-core/Sources/NucleusCompositorInputC` → `compositor/compositor-core/Sources/CompositorInputC` | input-native / system-library | L | private | - | 201, 218 | 5 |
| 192 | `NucleusCompositorSignalC` → `CompositorSignalC` | `compositor/compositor-core/Sources/NucleusCompositorSignalC` → `compositor/compositor-core/Sources/CompositorSignalC` | compositor / c-library | L | private | - | 207, 209 | 5 |
| 193 | `NucleusCompositorRenderSession` → `CompositorRenderSession` | `compositor/compositor-core/Sources/NucleusCompositorRenderSession` → `compositor/compositor-core/Sources/CompositorRenderSession` | model / library | L | private | - | 207, 210 | 5 |
| 194 | `WaylandWireTestC` | `compositor/compositor-core/Tests/WaylandWireTestC` | validation / c-library | L | private | - | 169, 217 | neutral |
| 195 | `NucleusCompositorServer` → `CompositorServer` | `compositor/compositor-core/Sources/NucleusCompositorServer` → `compositor/compositor-core/Sources/CompositorServer` | policy / library | L | private | - | 196, 198, 199, 202, 206, 207, 208, 211, 214, 215, 216, 220, 221, 224, 248 | 5 |
| 196 | `NucleusCompositorWindowManager` → `CompositorWindowManager` | `compositor/compositor-core/Sources/NucleusCompositorWindowManager` → `compositor/compositor-core/Sources/CompositorWindowManager` | policy / library | L | private | - | 198, 199, 202, 207, 211, 216, 220, 221, 224 | 5 |
| 197 | `NucleusCompositorWindowScene` → `CompositorWindowScene` | `compositor/compositor-core/Sources/NucleusCompositorWindowScene` → `compositor/compositor-core/Sources/CompositorWindowScene` | policy / library | L | private | - | 202, 207, 211, 220, 222, 248 | 5 |
| 198 | `NucleusCompositorPolicy` → `CompositorPolicy` | `compositor/compositor-core/Sources/NucleusCompositorPolicy` → `compositor/compositor-core/Sources/CompositorPolicy` | policy / library | L | private | - | 207, 221 | 5 |
| 199 | `NucleusCompositorXwayland` → `CompositorXwayland` | `compositor/compositor-core/Sources/NucleusCompositorXwayland` → `compositor/compositor-core/Sources/CompositorXwayland` | xwayland / library | L | private | - | 202, 219, 220 | 5 |
| 200 | `NucleusCompositorDisplayPlanning` → `CompositorDisplayPlanning` | `compositor/compositor-core/Sources/NucleusCompositorDisplayPlanning` → `compositor/compositor-core/Sources/CompositorDisplayPlanning` | model / library | L | private | - | 202, 205, 206, 207, 212 | 5 |
| 201 | `NucleusCompositorInput` → `CompositorInput` | `compositor/compositor-core/Sources/NucleusCompositorInput` → `compositor/compositor-core/Sources/CompositorInput` | input / library | L | private | - | 202, 218, 220, 248 | 5 |
| 202 | `NucleusCompositorWaylandRuntime` → `CompositorWaylandRuntime` | `compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime` → `compositor/compositor-core/Sources/CompositorWaylandRuntime` | wayland-adapter / library | L | private | - | 207, 208, 209, 211, 220, 224, 244, 245, 248 | 5 |
| 203 | `NucleusCompositorLcmsC` → `CompositorLcmsC` | `compositor/compositor-core/Sources/NucleusCompositorLcmsC` → `compositor/compositor-core/Sources/CompositorLcmsC` | compositor / system-library | L | private | - | 204, 211, 213 | 5 |
| 204 | `NucleusCompositorColorProfile` → `CompositorColorProfile` | `compositor/compositor-core/Sources/NucleusCompositorColorProfile` → `compositor/compositor-core/Sources/CompositorColorProfile` | compositor / library | L | private | - | 207, 211, 213 | 5 |
| 205 | `NucleusCompositorRendererLinux` → `CompositorRendererLinux` | `compositor/compositor-core/Sources/NucleusCompositorRendererLinux` → `compositor/compositor-core/Sources/CompositorRendererLinux` | display-backend / library | L | private | - | 206, 207, 211, 212, 214 | 5 |
| 206 | `NucleusCompositorRenderRuntime` → `CompositorRenderRuntime` | `compositor/compositor-core/Sources/NucleusCompositorRenderRuntime` → `compositor/compositor-core/Sources/CompositorRenderRuntime` | compositor / library | L | private | - | 207, 208, 211, 214, 245, 248 | 5 |
| 207 | `NucleusRenderServerRuntime` → `RenderServerRuntime` | `compositor/compositor-core/Sources/NucleusRenderServerRuntime` → `compositor/compositor-core/Sources/RenderServerRuntime` | assembly / library | L | private | - | 208, 209, 211, 223 | 5 |
| 208 | `NucleusRenderServerTestSupport` → `RenderServerTestSupport` | `compositor/compositor-core/Tests/Support/NucleusRenderServerTestSupport` → `compositor/compositor-core/Tests/Support/RenderServerTestSupport` | validation / library | L | private | - | 209, 211, 244, 245, 248 | 5 |
| 209 | `NucleusRenderServerThreadSanitizerHarness` → `RenderServerThreadSanitizerHarness` | `compositor/compositor-core/SanitizerHarnesses/NucleusRenderServerThreadSanitizerHarness` → `compositor/compositor-core/SanitizerHarnesses/RenderServerThreadSanitizerHarness` | validation / executable | L | private | - | root | 5 |
| 210 | `NucleusCompositorRenderSessionTests` → `CompositorRenderSessionTests` | `compositor/compositor-core/Tests/NucleusCompositorRenderSessionTests` → `compositor/compositor-core/Tests/CompositorRenderSessionTests` | validation / test-suite | L | private | - | root | 5 |
| 211 | `NucleusRenderServerRuntimeTests` → `RenderServerRuntimeTests` | `compositor/compositor-core/Tests/NucleusRenderServerRuntimeTests` → `compositor/compositor-core/Tests/RenderServerRuntimeTests` | validation / test-suite | L | private | - | root | 5 |
| 212 | `NucleusCompositorRendererLinuxTests` → `CompositorRendererLinuxTests` | `compositor/compositor-core/Tests/NucleusCompositorRendererLinuxTests` → `compositor/compositor-core/Tests/CompositorRendererLinuxTests` | validation / test-suite | L | private | - | root | 5 |
| 213 | `NucleusCompositorColorProfileTests` → `CompositorColorProfileTests` | `compositor/compositor-core/Tests/NucleusCompositorColorProfileTests` → `compositor/compositor-core/Tests/CompositorColorProfileTests` | validation / test-suite | L | private | - | root | 5 |
| 214 | `NucleusCompositorRenderRuntimeTests` → `CompositorRenderRuntimeTests` | `compositor/compositor-core/Tests/NucleusCompositorRenderRuntimeTests` → `compositor/compositor-core/Tests/CompositorRenderRuntimeTests` | validation / test-suite | L | private | - | root | 5 |
| 215 | `NucleusCompositorServerTests` → `CompositorServerTests` | `compositor/compositor-core/Tests/NucleusCompositorServerTests` → `compositor/compositor-core/Tests/CompositorServerTests` | validation / test-suite | L | private | - | root | 5 |
| 216 | `NucleusCompositorWindowManagerTests` → `CompositorWindowManagerTests` | `compositor/compositor-core/Tests/NucleusCompositorWindowManagerTests` → `compositor/compositor-core/Tests/CompositorWindowManagerTests` | validation / test-suite | L | private | - | root | 5 |
| 217 | `WaylandTestSupport` | `compositor/compositor-core/Tests/Support/WaylandTestSupport` | validation / library | L | private | - | 173, 220, 224, 247 | neutral |
| 218 | `NucleusCompositorInputTests` → `CompositorInputTests` | `compositor/compositor-core/Tests/NucleusCompositorInputTests` → `compositor/compositor-core/Tests/CompositorInputTests` | validation / test-suite | L | private | - | root | 5 |
| 219 | `NucleusCompositorXwaylandTests` → `CompositorXwaylandTests` | `compositor/compositor-core/Tests/NucleusCompositorXwaylandTests` → `compositor/compositor-core/Tests/CompositorXwaylandTests` | validation / test-suite | L | private | - | root | 5 |
| 220 | `NucleusCompositorWaylandRuntimeTests` → `CompositorWaylandRuntimeTests` | `compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests` → `compositor/compositor-core/Tests/CompositorWaylandRuntimeTests` | validation / test-suite | L | private | - | root | 5 |
| 221 | `NucleusCompositorPolicyTests` → `CompositorPolicyTests` | `compositor/compositor-core/Tests/NucleusCompositorPolicyTests` → `compositor/compositor-core/Tests/CompositorPolicyTests` | validation / test-suite | L | private | - | root | 5 |
| 222 | `NucleusCompositorWindowSceneTests` → `CompositorWindowSceneTests` | `compositor/compositor-core/Tests/NucleusCompositorWindowSceneTests` → `compositor/compositor-core/Tests/CompositorWindowSceneTests` | validation / test-suite | L | private | - | root | 5 |
| 223 | `NucleusCompositor` | `compositor/compositor/Sources/NucleusCompositor` | assembly / executable | L | private | - | root | installed |
| 224 | `NucleusWaylandBenchmarks` → `WaylandBenchmarks` | `compositor/compositor-core/Benchmarks/NucleusWaylandBenchmarks` → `compositor/compositor-core/Benchmarks/WaylandBenchmarks` | validation / executable | L | private | - | root | 5 |
| 225 | `NucleusShellPamC` → `ShellPamC` | `shell/Sources/NucleusShellPamC` → `shell/Sources/ShellPamC` | platform / system-library | L | private | - | 227 | 5 |
| 226 | `NucleusShellAuthWire` → `ShellAuthWire` | `shell/auth-wire/Sources/NucleusShellAuthWire` → `shell/auth-wire/Sources/ShellAuthWire` | shell / library | L | private | - | 227, 231, 235, 239 | 5 |
| 227 | `NucleusShellPamHelper` | `shell/Sources/NucleusShellPamHelper` | assembly / executable | L | private | - | 235 | installed |
| 228 | `NucleusShellThreadSanitizerHarness` → `ShellThreadSanitizerHarness` | `shell/SanitizerHarnesses/NucleusShellThreadSanitizerHarness` → `shell/SanitizerHarnesses/ShellThreadSanitizerHarness` | validation / executable | L | private | - | root | 5 |
| 229 | `NucleusShellProduct` → `ShellProduct` | `shell/shell-kit/Sources/NucleusShellProduct` → `shell/shell-kit/Sources/ShellProduct` | shell-ui / library | L | private | - | 231, 233, 239, 240 | 5 |
| 230 | `NucleusShellProcessC` → `ShellProcessC` | `shell/shell-kit/Sources/NucleusShellProcessC` → `shell/shell-kit/Sources/ShellProcessC` | platform / c-library | L | private | - | 231, 239 | 5 |
| 231 | `NucleusShellAuth` → `ShellAuth` | `shell/shell-kit/Sources/NucleusShellAuth` → `shell/shell-kit/Sources/ShellAuth` | shell / library | L | private | - | 233, 239 | 5 |
| 232 | `NucleusShellServices` → `ShellServices` | `shell/shell-kit/Sources/NucleusShellServices` → `shell/shell-kit/Sources/ShellServices` | service-client / library | L | private | - | 233, 238 | 5 |
| 233 | `NucleusShellRuntime` → `ShellRuntime` | `shell/shell-kit/Sources/NucleusShellRuntime` → `shell/shell-kit/Sources/ShellRuntime` | assembly / library | L | private | - | 234 | 5 |
| 234 | `NucleusShell` | `shell/Sources/NucleusShell` | assembly / executable | L | private | - | root | installed |
| 235 | `NucleusShellAuthWireTests` → `ShellAuthWireTests` | `shell/auth-wire/Tests/NucleusShellInputTests` → `shell/auth-wire/Tests/ShellAuthWireTests` | validation / test-suite | L | private | - | root | 5 |
| 236 | `NucleusShellPamAttemptFixture` → `ShellPamAttemptFixture` | `shell/shell-kit/Tests/Fixtures/NucleusShellPamAttemptFixture` → `shell/shell-kit/Tests/Fixtures/ShellPamAttemptFixture` | validation / executable | L | private | - | 239 | 5 |
| 237 | `NucleusWindowClientRuntimeTests` → `WindowClientRuntimeTests` | `shell/shell-kit/Tests/NucleusShellLoopTests` → `shell/shell-kit/Tests/WindowClientRuntimeTests` | validation / test-suite | L | private | - | root | 4 |
| 238 | `NucleusShellServicesTests` → `ShellServicesTests` | `shell/shell-kit/Tests/NucleusShellServicesTests` → `shell/shell-kit/Tests/ShellServicesTests` | validation / test-suite | L | private | - | root | 5 |
| 239 | `NucleusShellAuthTests` → `ShellAuthTests` | `shell/shell-kit/Tests/NucleusShellAuthTests` → `shell/shell-kit/Tests/ShellAuthTests` | validation / test-suite | L | private | - | root | 5 |
| 240 | `NucleusShellProductTests` → `ShellProductTests` | `shell/shell-kit/Tests/NucleusShellProductTests` → `shell/shell-kit/Tests/ShellProductTests` | validation / test-suite | L | private | - | root | 5 |
| 241 | `GPUViewportTests` | `integration-tests/gpu/Tests/GPUViewportTests` | validation / test-suite | M | private | - | root | neutral |
| 242 | `NucleusLinuxHostFixtureApp` → `LinuxHostFixtureApp` | `integration-tests/window-client-conformance/Fixtures/NucleusLinuxHostFixtureApp` → `integration-tests/window-client-conformance/Fixtures/LinuxHostFixtureApp` | validation / executable | L | private | - | 247, 248 | 5 |
| 243 | `NucleusWindowClientReleaseFixture` → `WindowClientReleaseFixture` | `integration-tests/window-client-conformance/Fixtures/NucleusWindowClientReleaseFixture` → `integration-tests/window-client-conformance/Fixtures/WindowClientReleaseFixture` | validation / executable | L | private | - | 248 | 5 |
| 244 | `NucleusWindowClientPasteboardIntegrationTests` → `WindowClientPasteboardIntegrationTests` | `integration-tests/window-client-conformance/Tests/NucleusWindowClientPasteboardIntegrationTests` → `integration-tests/window-client-conformance/Tests/WindowClientPasteboardIntegrationTests` | validation / test-suite | L | private | - | root | 5 |
| 245 | `NucleusWindowClientInputIntegrationTests` → `WindowClientInputIntegrationTests` | `integration-tests/window-client-conformance/Tests/NucleusWindowClientInputIntegrationTests` → `integration-tests/window-client-conformance/Tests/WindowClientInputIntegrationTests` | validation / test-suite | L | private | - | root | 5 |
| 246 | `NucleusSessionTestSupport` → `SessionTestSupport` | `integration-tests/session/Sources/NucleusSessionTestSupport` → `integration-tests/session/Sources/SessionTestSupport` | validation / library | L | private | - | 247, 248 | 5 |
| 247 | `NucleusSessionTests` → `SessionIntegrationTests` | `integration-tests/session/Tests/NucleusSessionTests` → `integration-tests/session/Tests/SessionIntegrationTests` | validation / test-suite | L | private | - | root | 5 |
| 248 | `NucleusLinuxHostIntegrationTests` → `LinuxHostIntegrationTests` | `integration-tests/window-client-conformance/Tests/NucleusLinuxHostIntegrationTests` → `integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests` | validation / test-suite | L | private | - | root | 5 |
| 249 | `PortableAuthoringClient` | `integration-tests/sdk-consumer/Sources/PortableAuthoringClient` | validation / library | L | client | - | 254 | neutral |
| 250 | `FoundationClient` | `integration-tests/public-source-contracts/Sources/FoundationClient` | validation / library | LM | client | - | 251, 254 | neutral |
| 251 | `HeadlessFoundationTests` | `integration-tests/public-source-contracts/Tests/HeadlessFoundationTests` | validation / test-suite | LM | client | - | root | neutral |
| 252 | `DesktopClient` | `integration-tests/public-source-contracts/Sources/DesktopClient` | validation / library | L | client | - | 254 | neutral |
| 253 | `SessionProtocolClient` | `integration-tests/public-source-contracts/Sources/SessionProtocolClient` | validation / library | L | client | - | 254 | neutral |
| 254 | `PublicSourceContractTests` | `integration-tests/public-source-contracts/Tests/PublicSourceContractTests` | validation / test-suite | L | client | - | root | neutral |
