# Internal module naming plan

Status: active. Scheduled immediately after [system architecture](nucleus-system-architecture-plan.md#phase-11--establish-the-external-contract)
Phase 11 and [frameworks](../frameworks/nucleus-frameworks-plan.md#phase-6--set-the-abi-and-performance-policy)
Phase 6. Phase 1 starts with their accepted evidence. Finish before
frameworks Phase 7 assembles the published SDK.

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

## Historical inventory for reconciliation

At `fe94c976` the first-party declarations contained 186 distinct names
starting with `Nucleus`, including the bare facade. The 89 Swift libraries
included 25 public modules. The rest comprised 16 compiled native
libraries, 9 system libraries, 16 executables and 56 test suites.
These counts check the starting inventory only. System architecture
changes both membership and visibility. In particular, reconcile later
frame planning, typography and GPU work even where absent here.

Each cell lists suffixes after `Nucleus`. The empty suffix means the
bare facade. Public records describe the earlier graph. Swift lists
the other Swift libraries. Native combines compiled and system libraries.
Programs include installed tools, fixtures, benchmarks and harnesses.
Resolve each family against its final owner in Phase 1.

| Earlier declaration group | Kind | Suffixes |
| --- | --- | --- |
| compositor | Swift | `CompositorServerTypes`, `CompositorRenderSession`, `CompositorServer`, `CompositorWindowManager`, `CompositorWindowScene`, `CompositorPolicy`, `CompositorWaylandRuntime`, `CompositorColorProfile`, `CompositorRendererLinux`, `CompositorRenderRuntime`, `RenderServerRuntime`, `RenderServerTestSupport` |
| compositor | Native | `CompositorDrmC`, `CompositorXcbC`, `CompositorInputC`, `CompositorSignalC`, `CompositorLcmsC` |
| compositor | Programs | `RenderServerThreadSanitizerHarness`, `Compositor`, `WaylandBenchmarks` |
| compositor | Suites | `CompositorRenderSessionTests`, `RenderServerRuntimeTests`, `CompositorRendererLinuxTests`, `CompositorColorProfileTests`, `CompositorRenderRuntimeTests`, `CompositorServerTests`, `CompositorWindowManagerTests`, `CompositorWaylandRuntimeTests`, `CompositorPolicyTests`, `CompositorWindowSceneTests` |
| core | Swift | `Layers`, `RenderModel`, `AppHostBundle`, `RenderHost`, `Renderer`, `TextBackend`, `RendererMetal`, `MacHost`, `RendererVulkan`, `UIEmbedder`, `EncodedImageTestSupport`, `PresentationBackendContractTestSupport`, `AndroidHostLifecycle`, `RendererMetalTestSupport`, `RetainedSceneTestSupport`, `HostProjectionTestSupport`, `RendererTestSupport`, `ResourceTestSupport`, `UITestSupport`, `BenchmarkSupport`, `AndroidCore`, `AndroidJNI`, `AndroidDeployment` |
| core | Native | `SecureMemoryC`, `BlockingSynchronizationC`, `SkiaGraphiteBridge`, `TextBackendNative`, `TextRenderingBridge`, `RendererVulkanC`, `TextRenderingTestSupport`, `BenchmarkMetricsC`, `AndroidC` |
| core | Public | `UI`, `App`, `Metal`, `DmaBuf`, (empty) |
| core | Suites | `SkiaGraphiteTests`, `RenderHostTests`, `RuntimeGraphTests`, `AndroidHostLifecycleTests`, `MacHostTests`, `RendererTests`, `RendererVulkanTests`, `RendererMetalTests`, `RenderModelTests`, `UmbrellaTests`, `UIEmbedderTests`, `AppTests`, `UITests`, `BenchmarkSupportTests` |
| core | Programs | `HeadlessBenchmarks`, `CoreThreadSanitizerHarness` |
| engine | Public | `Engine` |
| foundation | Swift | `Resources`, `Synchronization`, `Time` |
| foundation | Suites | `ResourcesTests`, `DiagnosticsTests`, `TypesTests` |
| foundation | Public | `Geometry`, `Input`, `Diagnostics`, `Foundation` |
| frameworks | Public | `Animation`, `ApplicationEvents`, `Composition`, `Graphics`, `Presentation`, `Rendering`, `Transfer`, `Windowing` |
| integration | Programs | `LinuxHostFixtureApp`, `WindowClientReleaseFixture` |
| integration | Suites | `WindowClientPasteboardIntegrationTests`, `WindowClientInputIntegrationTests`, `SessionTests`, `LinuxHostIntegrationTests` |
| integration | Swift | `SessionTestSupport` |
| linux | Native | `LinuxPrimitivesC`, `LinuxReactorC`, `DrmC`, `LinuxDBusC`, `LinuxSessionC`, `GPUPerformanceC` |
| linux | Swift | `LinuxPrimitives`, `LinuxReactor`, `Drm`, `LinuxDBus`, `ThemeAssetIO`, `LinuxAccessibility`, `LinuxEnvironment`, `Session`, `GPUPerformance` |
| linux | Programs | `LinuxThreadSanitizerHarness`, `LinuxBenchmarks`, `CommandLine`, `SessionFixture`, `GPUPerformanceService` |
| linux | Suites | `LinuxPrimitivesTests`, `LinuxReactorTests`, `LinuxDBusTests`, `ThemeAssetIOTests`, `LinuxAccessibilityTests`, `LinuxEnvironmentTests`, `LinuxSessionTests`, `GPUPerformanceTests` |
| session | Public | `Config`, `IPCTransport`, `SessionProtocol` |
| session | Native | `IPCTransportC` |
| session | Swift | `ControlProtocol`, `ConfigSyntax`, `ConfigIO`, `ConfigService`, `ControlClient`, `ControlService` |
| session | Suites | `ConfigSyntaxTests`, `ConfigTests`, `ConfigServiceTests`, `ConfigModelTests`, `ControlClientTests`, `ControlProtocolTests`, `ControlServiceTests`, `IPCTransportTests`, `SessionProtocolTests` |
| shell | Native | `ShellPamC`, `ShellProcessC` |
| shell | Swift | `ShellAuthWire`, `ShellProduct`, `ShellAuth`, `ShellServices`, `ShellRuntime` |
| shell | Programs | `ShellPamHelper`, `ShellThreadSanitizerHarness`, `Shell`, `ShellPamAttemptFixture` |
| shell | Suites | `ShellAuthWireTests`, `WindowClientRuntimeTests`, `ShellServicesTests`, `ShellAuthTests`, `ShellProductTests` |
| window | Public | `WindowClientContracts`, `WindowClientWayland`, `WindowClientHost`, `Desktop` |
| window | Native | `WindowClientProcessC`, `WindowClientXkbC` |
| window | Swift | `WindowClientRuntime`, `WindowClientRender`, `WindowClientPasteboard`, `WindowClientInput`, `LinuxHost` |
| window | Suites | `DesktopTests`, `WindowClientWaylandTests`, `WindowClientRenderTests` |
