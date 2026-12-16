# Source ownership and repository layout

Status: active. Phase 1 recorded the baseline at `4fcf4d3e`, Phase 2
made dependency policy independent of location, Phase 3 removed the
remnants and gathered the third-party checkouts, Phase 4 gathered the
SDK assembly and the toolchain inputs and Phase 5 gathered the portable
frameworks. Phase 6 moved the backends out of `core/` and grouped the
declarations by owner and Phase 7 gathered the desktop. Phase 8 moved
the Linux system adapters and the Android sources and finished the
layout check. Its closing step remains in the
[execution order](../README.md#source-ownership-and-repository-layout):
transfer the durable rules to their owners and retire this plan.

## Invariant

A source directory identifies the owner of a change. Collider declares
what each module can depend on and where each product can use it.
Moving a file preserves those permissions, the products that ship it,
the terms under which it ships and the work its consumers perform.

Finish the [runtime ownership split](nucleus-runtime-architecture.md#platform-and-backend-independence).
Retire `core/` and the old package wrappers. Keep every module name,
Swift package identity, import, re-export, executable name, installed
path, process boundary and wire contract. Preserve the supported external
API and ABI. Keep backend selection at assembly and preserve the
[desktop experience](../strategy/nucleus-desktop-vision.md) across
input, presentation, session startup, locking and recovery.

Each phase depends on the previous gate. Move a module directly to its
final location, with all its references and checks. Keep the current
[owner map](nucleus-runtime-architecture.md#package-graph) accurate at
every step. Introduce no forwarding modules, alternative lookup paths,
symlinks, new frameworks or runtime switches. Leave API redesign, product
renaming, new targets and changes to scheduling or publication policy to
their owning plans.

## Destination

```text
frameworks/       foundation/ graphics/ animation/ composition/ input/
                  typography/ windowing/ presentation/ rendering/ ui/
                  application/ gpu/
backends/         skia/ metal/ vulkan/
platforms/        linux/ macos/ android/ web/
bindings/         wayland/ vulkan/ tracy/ cef/
desktop/          compositor/ shell/ session/ config/ control/ ipc/ shared/
sdk/              Sources/ Tests/ package/
integration-tests/
third-party/      skia/ tracy/ swift-java/ swift-java-jni-core/ notices/
collider/         cmd/ internal/ toolchain/
tools/
docs/
```

Use `<owner>/Sources/<Module>`, `Tests/<Module>`, `Benchmarks/<Module>`
and `SanitizerHarnesses/<Module>`. Use `Tests/Support/<Module>` for
test libraries and `Tests/Fixtures/<Module>` for programs a test starts.
Keep each module's internal directories, public headers, module map,
resources and shader inputs with their owner. Keep deployment files,
upstream trees, generators and native project layouts in the form their
consumer requires. Create directories only for actual contents.

Use a subgroup for a subsystem with a distinct responsibility, such as
the shared Wayland client. Remove a directory that only supplied a former
package root. Preserve the internal layout of bindings, Web assets,
external consumers, tools and documentation. Update references in all of
them. Keep the source layout separate from generated package and install
trees.

The tables below use owner directories. Append the category and exact
module name above unless a row supplies a complete path. A group move
preserves every relative path except the listed exceptions. The
[declarations](../../collider/internal/modules/nucleus.go) identify the
current roots, including names that differ from their directory.

At `d37442af` the mapping moves 156 of the 244 first-party module
roots. Count each declared module once, including validation modules.
The four external checkouts, packaging inputs and toolchain definitions
are separate from this count.

| Phase | Module roots moving | Independent check |
| --- | ---: | --- |
| 4 | 6 | The SDK still exports the same five products across both native roles |
| 5 | 31 | Headless Foundation builds without graphics or a host |
| 6 | 20 | GPU and drawing consumers remain independent |
| 7 | 81 | Each runtime prefix retains its own files and licenses |
| 8 | 18 | Native host edits preserve independent Android bindings |

## Evidence for every phase

Compare each change with its immediate predecessor and the Phase 1
baseline. Isolate unrelated changes by repeating the comparison against
the same inputs. Record the achieved state and brief gate evidence in
the phase, including unresolved discrepancies. Recheck all remaining
destinations and prerequisites before continuing.

1. **Graph.** Compare the [architecture report](system-architecture-qualification.md#reproduce-the-graph)
   and `collider graph` reports by target, root and module. Apply only the
   approved path mapping to the comparison. Preserve names, kinds,
   domains, supported destinations, public and client status, product
   roots, conditioned direct edges and their use, compile, link and
   runtime sets, helpers, shared units and validation roots. Compare
   reached sets even when a different shortest path explains the same
   edge. Check actual compiler imports, native header reads, generators,
   source membership, exclusions, flags, resources and package pins.
2. **Build.** Write down expected misses, reusable tasks and test lanes
   before running them. Follow the [invalidation matrix](../collider/collider-build-qualification.md#invalidation-matrix).
   Save `collider plan --json` for the selection, then the matching build
   or test results with `--results`. Compare resolved keys and consumed
   output slots with `collider explain --from … --to …` and execution
   records with `collider report`. Distinguish executed, fetched and
   reused work. Repeat the unchanged selection to verify reuse. Explain
   missing work as carefully as unexpected work.
3. **Consumers.** Run the affected owner tests and cross-product lanes.
   For SDK changes compare both roles' `sdk.surface` reports against
   the original compressed API and ABI descriptors, run `sdk.consumer`
   and `sdk.release-check`, and inspect the staged source manifest and
   binary slice. Follow the [baseline review](system-architecture-qualification.md#baseline-review).
   Repeat the [published consumer checks](../collider/collider-build-qualification.md#native-sdk-delivery)
   when the SDK is published.
   Keep the baselines byte-identical. Check runtime loads and installed
   files for affected programs separately from declared reach.
4. **References.** Update declarations, recipes, fixtures, generators,
   editor targets, CI selection, setup, hygiene, notices, package skills,
   agent guidance and documentation alongside each move. Inspect relative
   includes, computed paths, globs, path depth assumptions, resource
   lookups and working directories. Check links and headings with
   `tools/check-hygiene.sh docs` and terms with
   `tools/check-hygiene.sh licenses`. Run `collider --go-tool test ./...`
   from `collider/` for Collider changes. Verify the affected
   [hosted roles](../collider/ci-architecture.md#build-roles) and the
   [diagnostic records](../collider/ci-diagnostic-artifacts-contract.md).

Source paths participate in keys. A moved source can change its
framework compile, objects, library, links, archives and test lanes.
Framework clients consume interfaces or contracts. Program and test
objects consume binary modules. Compare the actual bytes each client
reads before predicting reuse. A recipe edit can change every task
using that Go package or importing it. Account for those changes
separately from source moves. Preserve independent package downloads,
toolchains, backend configurations and unrelated roles whenever their
inputs stay fixed. Never clear caches to conceal an invalidation error.

## Phase 1 — Establish the ownership and build baseline

Complete at `4fcf4d3e`. The inventory covers 2,709 tracked files. The
mapping moves 985 of them with their owner, eight are the residue Phase 3
reviews and the rest keep their path. No destination collides with
another file, an existing path or a retained directory, with or without
case. `RenderServerTestSupport` is the only declared root that overlaps
other modules: it is rooted at `compositor/compositor-core/Tests` with
one source directory and sibling exclusions. The five reference
distributions under `compositor/compositor-core/Benchmarks/Reference`
have no reader except [render benchmarking](../graphics/render-benchmarking.md)
and move beside `WaylandBenchmarks` in Phase 7. The untracked
`core/android` directory stays in place.

The architecture report holds 244 first-party modules among 255
declarations, 1,643 release and 2,027 debug tasks, and the closure sizes
below without change. The mapping still moves 156 roots. Hosted CI passed
the revision and plans no further work for it. Under their hosts'
toolchains the Linux role resolved 1,421 tasks and the macOS role 300,
covering both SDK surfaces, consumers and release checks, both
development prefixes, the sanitizer selections, Android staging and the
Wasm controls. Every lane passed except one pacing expectation of
`SessionIntegrationTests` in `test.session-kms`: after an unplug, the
remaining virtual connector presented 41 of the 45 frames required in
its measured second, on a desktop shared with other work. The effective
domain and target support of every declaration are recorded for the
Phase 2 comparison.

Two discrepancies predate the migration. The Windows graphics fixture's
module map names `SecureMemoryC` under `core/swift/Sources`, which the
typography owner replaced. `TracyBridge` keys its own directory and its
header search string, never the Tracy pin, so a changed Tracy checkout
leaves its compile key in place. Phase 2 repairs the first and Phase 3
the second. The linked worktree for the Windows cross-build experiment is
clean and merged. Checkout mirrors follow this checkout. The samples
consume only the published SDK, whose staged layout is independent of
source paths.

Inventory every tracked source, test, fixture, generated root, native
input, deployment file, notice and local configuration under the roots
being retired. Join the inventory to resolved Collider inputs. Classify
files outside the module graph by their actual reader. Account for
overlapping source roots, excluded files and build-time uses. Check
destination collisions on case-insensitive filesystems. Record any new
modules since this inventory directly in their owning phase.

Use the [catalog test](../../collider/internal/catalog/architecture_test.go)
to capture release and debug declarations, paths, generators, tasks and
modeled reads. Retain the role definitions, toolchain identities and
resolved run records separately. Include sanitizer selections, SDK
delivery, Android staging and the independent Wasm and browser controls.
The report is measurement output. Keep it outside the build inputs.

These are the shipping closure sizes, including each root, observed at
`d37442af` with `collider graph MODULE --platform TARGET --json`.
Refresh them at entry. Use the complete reports to detect substitutions
that leave the counts unchanged.

| Root | Linux | macOS | Android |
| --- | ---: | ---: | ---: |
| Nucleus | 66 | 35 | — |
| NucleusFoundation | 4 | 4 | — |
| NucleusGPU | 6 | 7 | — |
| NucleusDesktop | 67 | — | — |
| NucleusSessionProtocol | 5 | — | — |
| NucleusCompositor | 76 | — | — |
| NucleusShell | 85 | — | — |
| NucleusShellPamHelper | 3 | — | — |
| SessionCommand | 32 | — | — |
| GPUPerformanceService | 3 | — | — |
| WaylandShmWorker | 2 | — | — |
| AndroidDeployment | — | — | 29 |

Capture the five supported products' external imports and re-exports,
the two Linux development prefixes, product license closures and
negative controls. Record the independent checks for Foundation, GPU,
application hosts, session and compositor from the
[system qualification](system-architecture-qualification.md). Check
the exercised inputs of other active worktrees, checkout mirrors and
downstream SDK consumers before retiring paths they use.

**Gate.** Every file has a destination, a retained owner or evidence to
review for deletion. Every shipping and validation root has a comparison
point. Record existing failures separately, including the obsolete
`SecureMemoryC` header path in the Windows graphics fixture. No source
or build input has moved.

## Phase 2 — Make dependency policy independent of location

Complete. Each first-party declaration names its domain and, where it
serves only some targets, the targets whose products can reach it.
[Policy](../../collider/internal/modules/policy.go) reads those
declarations alone. The name tables, path prefixes and target exceptions
are gone, and a missing or unknown domain fails validation. `Platforms`
selects roots only. The Skia bundle, browser renderer and browser
applications take owner directories from the catalog's graph and keep
their own file selection. The Windows experiment reads the declared
directories, and a test holds its module map to them.

The effective domain and shipping eligibility of all 255 declarations
match the inferred policy on Linux, macOS and Android. Validation ships
nowhere under either. The architecture report keeps every root, reached
set, shortest path, generator and task. The negative controls reject
the same edges for the same reason after every first-party path is
replaced. Changing every module's domain and targets changes no key.

The two fields live in the framework recipe package, so its tasks and
those of every recipe importing it took new keys once: 1,587 of 1,643
release tasks. Packages, Skia prebuilts, generators, Android bindings,
Tracy receivers and the Wasm controls kept theirs. On Linux the rebuild
reproduced 1,330 outputs byte for byte, including both development
prefixes, the SDK slice, surface and Skia bundle and the Android host.
Only the three benchmark measurements differ. The repeated plan reuses
every Linux task. All 107 Linux lanes passed, including the session
pacing expectation that failed at baseline. On macOS all 300 tasks and
20 lanes passed with an identical SDK surface. Its release frameworks
compiled from source, because the attested products exist under the new
keys only after hosted CI publishes them. The browser frameworks, host,
distribution and notes application reproduce their earlier trees. The
renderer tree differs only in its host macro plugin, whose build reads
no module path and does not reproduce between runs.

Declare the dependency domain alongside each first-party module in
[Collider](../../collider/internal/modules/). Use a closed set of domains
and reject a missing or unknown owner. Keep package provenance and
validation status explicit for imported packages, clients, fixtures,
benchmarks, test support, smoke programs and harnesses. Preserve the
current effective domain of each module, including the Foundation and GPU
facades. Keep the narrow private naming rule for `NucleusSynchronization`
independent of its current filename.

Replace domain inference and the target exceptions in
[policy.go](../../collider/internal/modules/policy.go) with declared
restrictions. Separate production target eligibility from root selection
and per-edge platform conditions. Preserve the default desktop test and
executable roots and the Android deployment root. A library reached only
by validation can have wider test coverage than its shipping products.
In particular, keep macOS `UITests → NucleusDmaBuf` and Linux
`AndroidHostLifecycleTests → AndroidHostLifecycle`. Retain the effective
support of shared values such as `ThemeAssetIO` and
`NucleusWindowClientContracts` across relocation.

Keep [dependency enforcement](../collider/collider-architecture.md#frameworks)
on the complete graph before selecting tasks. Preserve direct grants,
native restrictions, link-only edges, header dependencies, shared units,
helper reach and production closure checks. Exercise failures with
synthetic graphs and real owners. Cover Foundation reaching drawing,
policy reaching a display adapter, a service client reaching its server,
shell views reaching D-Bus, validation entering production, a foreign
host through assembly and a compositor acquiring client dispatch through
a link-only edge. Changing an owner's path alone must leave these
decisions intact.

Inventory paths embedded in recipes. Pass resolved owner paths and
selected files from catalog assembly where Collider already knows the
module. Keep recipes independent of the declaration package and key
only inputs the task consumes. Preserve explicit selection of individual
translation units, generated headers and role-specific files. Check
the [Skia SDK bundle](../../collider/internal/skiasdk/task.go), Web
rasterizer and text adaptation, Android generator, release packaging
and source indexing. Repair the Windows fixture's stale header reference
against the current typography owner. Keep external fixtures usable
without broadening their build inputs.

**Gate.** Compare the old and new effective policies for every module
and target, including otherwise unreachable declarations. Remove the
old inference in this phase. All invalid graphs still fail for the
expected reason. A declaration-only policy edit leaves unrelated
recipe keys stable. Document and verify any one-time rebuild from
changes to shared recipe packages. The source tree remains in place.

## Phase 3 — Remove residue and consolidate third-party inputs

Complete. No tracked file named the remnants or their symbols, no
resolved task on either role read them, and no editor target, setup
step or experiment selected them. Their removal changes no key: the
architecture report and the Linux plan are identical. `core/README.md`
described a retired layout, and its visibility rule already lives in
the [agent guide](../../AGENTS.md#engineering-posture).

Skia and Tracy sit at `third-party/skia` and `third-party/tracy` under
the same upstreams and commits. Each submodule's Git name follows its
path. An existing checkout keeps its old clone, local work and shared
registration untouched, and setup initializes the new path beside
them. The inventory equals its predecessor after the two path
substitutions, and a stale path fails the license check. `TracyBridge`
declares the checkout directory it includes from. Its compile and the
SDK's staged headers read the same 88 files and key on them, which
closes the Phase 1 discrepancy. A checkout without the submodule fails
key resolution with the command that initializes it, so the Collider
check job initializes Tracy before its tests.

The framework recipe package changed again, so 1,594 of 1,643 release
tasks took new keys. Packages, generators, CEF, the Wayland library
builds, the Android generator and the Wasm controls kept theirs. All
three Skia prebuilts ran again with identical arguments and reproduced
their trees on Linux Vulkan, Android Vulkan and macOS Metal. The SDK
slice, surface, release check, Skia bundle, staged documentation
sources, Android bindings, host and archive are byte-identical. One
object differs: the Tracy client records its include directory in its
debug information, with identical code. Linux libraries name their
dependencies' trees in their run paths, so the 166 trees that reach it
and both development prefixes differ in that entry. On Linux 1,333
tasks resolved and all 107 lanes passed. The repeated plan reuses them
all. The rest await macOS products from hosted CI. On macOS 305 tasks
and 20 lanes passed. Its shipping links take a new linker UUID on
every link, as they did between the two earlier runs.

A clean clone, an initialized checkout holding local Tracy work and a
linked worktree resolve the same `TracyBridge` key as this checkout.
The synchronized mirror matches its fingerprint and built the macOS
role. One further discrepancy predated the migration: the
Tracy receivers reported the enclosing checkout's commit as their own
revision, an input no key held. Their build now stops Git's search at
its own directory and reports the revision as unknown at every commit.

First prove which remnants have no consumer. Check catalog inputs,
native symbols, editor discovery, standalone experiments and setup
scripts for `core/CMakePresets.json`, `core/rust-toolchain.toml`,
`core/rustfmt.toml`, `core/foundation/log_prefix.{h,cpp}` and
`core/render-cxx/tests/skia_runtime_effect_bridge.cpp`. Delete unused
files and retire the obsolete `core/README.md` after transferring
current guidance. Preserve `core/.clang-format` until Phase 6.
Leave untracked directories and local work alone.

Isolate dependency relocation from that cleanup. Move
`core/third-party/skia` to `third-party/skia` and
`swift-tracy/third-party/tracy` to `third-party/tracy`. Preserve
upstreams, pinned commits and terms. Leave both Swift Java checkouts in
place. Update submodule registration, the third-party inventory, setup,
host acquisition, CI checkout lists, Tracy receiver tools, bridge
header search, staged SDK headers and all mirror input lists together.

Skia uses the pinned commit and its selected DEPS exports. Keep builds
independent of an initialized local Skia checkout. Tracy needs actual
checkout bytes. Exercise a clean checkout, an existing initialized
checkout, a linked worktree and a synchronized mirror. Preserve local
submodule work and shared registration. Keep acquisition on the host
and verify the build still runs offline.

**Gate.** Verify identical pins, notice inventory, Tracy header contents
and selected Skia inputs for Linux Vulkan, Android Vulkan and macOS
Metal. Run setup and license controls, Tracy tests, the affected Skia
and SDK builds and Android bindings checks. Reconcile recipe changes
against the original configuration independence checks. The removed
residue has no remaining reader.

## Phase 4 — Gather SDK assembly and toolchain inputs

Complete. The four facades and their two umbrella tests live under
`sdk/Sources` and `sdk/Tests`, the package files under `sdk/package`
and the toolchain inputs under `collider/toolchain`. `products/`,
`sdk-package/` and `swift-sdk/` are gone, and `desktop/` holds nothing
until Phase 7 gathers the desktop there. Each declaration keeps its
position in its group. Module order follows declaration
order and every dependency list inherits it: gathering the six
declarations into one group changed the arguments of unrelated modules,
so they stay where they were.

The facade move changed 93 of 1,643 release keys: the six modules,
their consumers and the SDK tasks. The facades' objects differ only in
the source path their debug information records, and the two tests
also in their recorded source locations. Interfaces, binary modules,
both SDK surfaces, the Linux slice, release check and staged consumer,
the documentation sources and the Android host are byte-identical. The
macOS slice holds the same 266 files. Its manifest differs only in the
content addresses of the three relinked frameworks. New independence
rows hold the package boundary: a test beside the facades reaches no
slice, and each facade reaches only the slices that ship it. The
existing rows keep each role's baseline out of the other's slice.

The toolchain move changed the role and framework recipes, so all but
six release keys changed. One constant now names each path for every
reader. Role validation, the Wasm and Android SDK provisioning and the
pkg-config definitions resolve from the new location with the same
pins. On Linux 1,326 of 1,332 rebuilt outputs are byte-identical to
their predecessors, including Skia, Android, the Wasm modules, both
development prefixes and every SDK task. On macOS every output is
identical apart from the shipping links' UUIDs. All 107 Linux and 20
macOS lanes passed. One Wayland loopback expectation failed once under
the full rebuild's load and passed at the same key when rerun alone.
The repeated plan reuses every Linux task. Explanations now report a
pkg-config definition as a source, since only Collider's Go code and
its module sums are recipes.

The three libwayland builds were the outputs that differed. Their
cursor library held the absolute prefix it was configured for: the
checkout's path and the work slot, which no key names. They now
configure for the system prefix and stage the installation. A clone
at another path, rebuilt under a different key, produced identical
trees and scanner. Hosted CI prepares the Linux role from the
relocated pins.

| Current owner | Destination | Contents |
| --- | --- | --- |
| `core/swift` | `sdk` | `Nucleus`, `ApplicationUmbrellaTests` |
| `foundation` | `sdk` | `NucleusFoundation` |
| `products` | `sdk` | `NucleusGPU` |
| `desktop` | `sdk` | `NucleusDesktop`, `DesktopTests` |
| `sdk-package/` | `sdk/package/` | README, plugin metadata, published skill and ABI directory |
| `swift-sdk/` | `collider/toolchain/` | README, `toolchain-inputs.json` and `pkgconfig/` |

The [product list](../../collider/internal/modules/modules.go) remains
authoritative. `NucleusSessionProtocol` implements session transport.
It stays with its implementation and moves in Phase 7. Keep its public
consumer working throughout. Keep SDK source staging restricted to the
selected closure and the contents of `sdk/package/`. Preserve the
generated manifest, `Sources/<Module>` destinations and platform-specific
baseline selection. Prevent checkout-only tests, metadata from other
owners and duplicate facade sources entering the package.

Verify the toolchain move separately. Update role validation, setup,
Linux toolchain installation and workflow cache inputs, pkg-config
resolution and sandbox paths, Android and Wasm provisioning and the
[check selection trial](../collider/ci-architecture.md#check-selection-trial).
Keep role declarations, release pins, digests and tool versions fixed.

**Gate.** Verify both native SDK surfaces, the staged desktop and GPU
consumers, headless Foundation and external source contracts, release
checks, documentation inputs and published package layout. Exercise
installation and package resolution with the relocated pins. A Linux
baseline edit must still leave the macOS slice reusable and vice versa.
Check Linux native libraries, Android and Wasm against the same pinned
toolchains. Retire `products/`, `sdk-package/` and `swift-sdk/`.

## Phase 5 — Gather portable frameworks

Complete. The 31 module roots below live at their destinations and
`foundation/` is gone. Every declaration is identical after the path
mapping and keeps its position, so the resolved order is unchanged. No
recipe changed: 699 of 1,643 release keys stayed, and each changed key
traces to a moved source or to an output that consumes one.

A moved module's objects differ only in the source path their debug
information records, and its ABI descriptor in the `filePath` of each
declaration. Interfaces, binary modules, contracts and import records
are byte-identical on both roles, so no client compiled differently.
Libraries and programs that link a moved module differ in its tree
digest. Both SDK surfaces, the Linux slice, release check and staged
consumer, the documentation sources, the Android host and archive and
every Wasm consumer are byte-identical. The browser frameworks, host,
distribution and applications rebuilt from the moved sources to the
same bytes, apart from the host macro plugin that differs on every
build.

On Linux 1,333 tasks resolved and all 107 lanes passed, including
types, diagnostics, resource ownership, frame planning, model, host,
runtime graph, UI, embedder, application and benchmark support, the
three benchmark programs and the ten Wasm comparisons. On macOS 305
tasks and 20 lanes passed. `NucleusFoundation` reaches four modules on
both native targets and its headless client passed on both. An
independence row holds the client reusable under a render model edit.
The repeated plan reuses every Linux task.

Move the remaining `foundation/` modules and the following parts of
`core/swift/`. Keep the distinction between primitive physical input
and application events. Preserve existing graphics, animation, input,
typography, windowing, presentation and GPU ownership. Keep
`DmaBufLayout` a Linux-restricted rendering value. Target restrictions
still apply to values that have no native imports.

| Destination | Sources | Tests and support |
| --- | --- | --- |
| `frameworks/foundation` | `NucleusGeometry`, `NucleusInput`, `TimeConversion`, `ResourceOwnership`, `NucleusSynchronization`, `NucleusDiagnostics` | `DiagnosticsTests`, `ResourceOwnershipTests`, `TypesTests` |
| `frameworks/composition` | `Layers` beside `NucleusComposition` | Keep existing suites with their consumers |
| `frameworks/rendering` | `RenderModel`, `RenderHost`, `AppHostBundle` beside `FramePlanning` and `NucleusRendering` | `RenderModelTests`, `RenderHostTests`, `RuntimeGraphTests` |
| `frameworks/presentation` | Keep `NucleusPresentation` | `PresentationBackendContractTestSupport` |
| `frameworks/ui` | `NucleusUI`, `UIEmbedder` | `UITests`, `UIEmbedderTests`, `RetainedSceneTestSupport`, `HostProjectionTestSupport`, `ResourceTestSupport`, `UITestSupport` |
| `frameworks/application` | `NucleusApp` | `AppTests` |

Preserve the model path
`NucleusCompositor → RenderServerRuntime → AppHostBundle → Layers`
without acquiring UI, the application umbrella or Wayland client
dispatch. Keep scene preparation and transaction lowering independent
of the backend. Tests can exercise more than one owner. Keep their
imports out of the production graph.

Move `BenchmarkMetricsC`, `BenchmarkSupport` and `HeadlessBenchmarks`
to `integration-tests/rendering/Benchmarks/` and
`BenchmarkSupportTests` to `integration-tests/rendering/Tests/`.
Preserve the support library's use by Linux and Wayland benchmarks,
the current benchmark selectors and the measurement workload. Keep
shared validation code out of exported framework targets.

**Gate.** Verify the four-module Foundation closure on both native
targets, the external headless client and the
[Wasm comparisons](system-architecture-qualification.md#wasm-portability).
Run types, diagnostics, resource ownership, frame planning, model, host,
runtime graph, UI, embedder, application and benchmark support tests.
Build the benchmark programs. Check the portable paint and frame
comparisons and the returning browser application. Verify that a
rendering-only change leaves the headless Foundation client reusable.
Retire the old `foundation/` root.

## Phase 6 — Finish the backend and presentation split

Complete. The 20 module roots below live at their destinations and no
tracked file remains under `core/`. The C++ formatting settings follow
the native sources to `backends/skia` and `backends/vulkan`. The
Windows experiment's module map and instructions name the new owners.

The declarations are grouped by the directory that owns each module.
No owner grouping reproduces the order the graph took from declaration
position: the closest needs 31 interleaved groups. The graph now
[orders modules by itself](../collider/collider-architecture.md#frameworks),
by link unit height and then by name, so a declaration's position
reaches no dependency list. The new order changed 1,593 of 1,643
release keys once. Every compile output stayed byte-identical on both
roles. Relinked libraries hold the same dependencies in the new order
with the same sizes, sections and exported symbols, and the SDK
manifests list the same targets in it. All 107 Linux and 20 macOS lanes
passed. Regrouping `core.go` into its owners, with the SDK facades and
the Metal GPU backend beside theirs, then left the resolved
declarations, the task order and all 3,670 keys identical.

The moves changed 449 release keys and no declaration but its path.
A moved module's objects and ABI descriptor differ in the source paths
they record. The exported Linux package holds the same 1,087 paths,
including the bridge's include tree. Two comments that named `core/`
changed with the moves: the bridge header's shifts line numbers in its
consumers' debug information, and the text input documentation
reaches the SDK documentation. On Linux all 107 lanes passed with 34
rerun, and the repeated plan reuses every task. On macOS all 20 lanes
passed with 7 rerun.

The standalone GPU product reaches the renderer on neither desktop
target. Independence rows hold a Vulkan edit off Android and the Mac
renderer, a bridge edit off UI and the render model, the UI renderer's
Metal submission off the GPU product and the Metal GPU backend off the
renderer and the Mac host. The browser frameworks, renderer, host and
applications rebuilt from the moved sources, as did the Android host
and archive. The `build` and `qualify` stages of the
[browser replay](../platforms/web/browser-graphite-trial.md#replay-on-linux)
passed all 23 checks on the RTX 4090 with no new kernel fault, on a
shared desktop with no other local build. They reused the prepared
compilers and pinned browser. The visible Wayland acceptance was not
repeated.

Move the remaining implementation and validation modules out of
`core/`. Graphite and text shaping share Skia. Device submission lives
with its graphics API. Native image import and window presentation
belong to the integration with the host.

| Destination | Sources | Tests, support and harnesses |
| --- | --- | --- |
| `backends/skia` | `Renderer`, `BlockingSynchronizationC`, `SkiaGraphiteBridge`, `TextBackendNative`, `TextRenderingBridge`, `TextBackend` | `SkiaGraphiteTests`, `RendererTests`, `EncodedImageTestSupport`, `RendererTestSupport`, `TextRenderingTestSupport`, `CoreThreadSanitizerHarness` |
| `backends/vulkan` | `RendererVulkan`, `RendererVulkanC` | `RendererVulkanTests` |
| `backends/metal` | `RendererMetal` beside `GPUMetal` | `RendererMetalTests`, `RendererMetalTestSupport` beside `GPUMetalTests` |
| `platforms/linux/presentation` | `NucleusDmaBuf` | Preserve existing UI and presenter coverage |
| `platforms/macos` | `NucleusMetal` beside `MacPresentation` and `MacHost` | Keep `MacHostTests` |

Use `core/swift/Sources/SkiaGraphite/cxx` as the complete source of
`SkiaGraphiteBridge` and `core/render-cxx/skia` for `TextBackendNative`.
Preserve the exported include tree, module maps, C++ interoperability,
Skia defines, link-only imports and single `NucleusSkia` unit shared
with `TextRenderingBridge`. Keep the blocking primitive in the
mechanism domain. Keep the GPU product independent of the UI renderer
and Skia even where both Metal implementations share an owner directory.
Preserve the Linux-only Vulkan source exclusions on Android.

Carry the C++ formatting settings to the affected native owners without
changing the rules for unrelated code. Update the Windows experiment's
module map and instructions, the browser's selected paint and text
sources and the SDK's bridge header discovery. Check the resulting
paths in the sandbox and in exported packages. Keep the Windows
experiment outside routine hosted tasks.

**Gate.** Run the renderer, bridge, text, presentation, Metal and
Vulkan tests on their supported roles, GPU viewport and headless
controls and affected sanitizer lanes. Check
[backend independence](../collider/collider-build-qualification.md#graphics-configuration-changes)
with isolated Metal, Vulkan and shared bridge edits. Rebuild affected
Android and browser consumers and verify the
[browser frame and recovery checks](../platforms/web/browser-graphite-trial.md#web-phase-4-qualification).
Check that the standalone GPU product still excludes the desktop
renderer. No tracked source, build input or live reference requires
`core/`. Group the declarations by their final owners and preserve
test selection.

## Phase 7 — Gather the desktop without changing product boundaries

Complete. The 81 module roots below live under `desktop/`, with each
product's license, notice and README, the session packaging inputs, the
benchmark references and the framebuffer verification tool. The old
compositor, shell, session, config and IPC roots hold no tracked file.
The declarations of config, transport, control, session and shared
theme work form one group beside the compositor's and the shell's.

`RenderServerTestSupport` is rooted at its own directory. It compiles
the same single source. Its key read all 133 files under the parent
test root before and reads that file alone now, so an edit to a
compositor test no longer reaches the support library.

The [SDK closure check](../../collider/internal/notices/sdk.go) refuses
every module under `desktop/compositor/` and `desktop/shell/`. It now
also follows a shared unit to its other members. Controls cover each
declared module of both products and a direct, transitive, link-only,
header, native, executable, shared-unit and target-conditioned reach.
The notices name the new roots and except the compositor's `tools/`.
Each prefix still installs its product terms as `compositor/` or
`shell/` beside the platform's.

The moves changed 442 release keys and no other declaration. Both
prefixes hold the same 151 and 166 entries with the same types and
modes. Their 48 relinked binaries differ in build identifier and
dynamic strings alone, and the three notices in their text. The Linux
SDK archive holds the same 1,247 entries and differs in the root
notice. Its surface, the Android host and the bindings are identical.
On Linux all 107 lanes passed with 53 rerun: every config, transport,
control, session, theme, shell, compositor and Wayland suite, their
sanitizer lanes and the KMS session lane. The repeated plan reuses
every task. On macOS all 20 lanes passed. The existing
[independence rows](../../collider/internal/catalog/independence_test.go)
hold PAM against the desktop entry, shell against supervisor and
transport against messages at the new paths.

Keep [session supervision](../desktop/session/nucleus-session-contract.md),
[compositor policy](../desktop/compositor/shell-agnostic-compositor-architecture.md)
and [shell UI](../desktop/shell/shell-architecture.md) separate. Keep
the Linux app host and its Wayland client usable independently of the
desktop. Preserve the [licensing boundaries](../distribution/source-and-product-licensing.md)
and both installed runtime prefixes.

### Shared infrastructure

| Current owner | Destination | Modules |
| --- | --- | --- |
| `config/model`, `config`, `config/config-service-core` | `desktop/config` | `NucleusConfig`, `ConfigSyntax`, `ConfigIO`, `ConfigService`, `ConfigModelTests`, `ConfigSyntaxTests`, `ConfigTests`, `ConfigServiceTests` |
| `ipc/transport` | `desktop/ipc` | `IPCTransportC`, `IPCTransport`, `IPCTransportTests` |
| `ipc/control-protocol`, `ipc/control-client`, `ipc/control-service-core` | `desktop/control` | `ControlProtocol`, `ControlTransport`, `DesktopControlClient`, `ControlService`, `ControlProtocolTests`, `ControlTransportTests`, `DesktopControlClientTests`, `ControlServiceTests` |
| `session/protocol` | `desktop/session` | `NucleusSessionMessages`, `NucleusSessionProtocol`, `SessionProtocolTests` |
| `platforms/linux/session` | `desktop/session` | `SessionSupervision`, `SessionCommand`, `SessionFixture`, `LinuxSessionTests` |
| `platforms/linux` | `desktop/shared` | `ThemeAssetIO`, `ThemeAssetIOTests` |

Keep common transport independent of control and session policy. The
public session closure remains `NucleusSessionProtocol`,
`NucleusSessionMessages`, `NucleusConfig`, `IPCTransport` and
`IPCTransportC`. Keep service implementations, private control
messages and both GPL products outside that closure. Limit
`desktop/shared/` to common desktop functionality with concrete users
in separate products. The compositor cursor loader and shell icon
resolver share bounded theme file work.

Move the four inputs from `compositor/packages/session/` to
`desktop/session/packaging/` under their existing terms. Preserve
the [runtime selection](../../collider/internal/devruntime/runtime.go).
The Wayland desktop entry, GPU performance socket and service template
belong to the session prefix. The PAM template belongs to the shell
prefix. Keep installed paths, substitutions, helper names and file
modes fixed. Preserve the installed `nucleus` command and its subcommands.

### GPL products

Move each product with its license, notice and README. Update the
[SDK closure check](../../collider/internal/notices/sdk.go), root and
product notice scopes, inventory, packaging and negative tests in the
same change as each protected root. Give both product roots explicit
coverage. Reject any SDK reach into either implementation, including
transitive, native, shared-unit, link-only and executable dependencies.
Preserve the separate terms of packaging and reusable code.

| Current owner | Destination | Contents |
| --- | --- | --- |
| `compositor/compositor` | `desktop/compositor` | `NucleusCompositor` |
| `compositor/compositor-core` | `desktop/compositor` | All sources, tests, support, benchmarks and sanitizer harnesses below |
| `compositor/tools` | `desktop/compositor/tools` | Framebuffer effects verification under its existing terms |
| `shell` | `desktop/shell` | `NucleusShell`, `NucleusShellPamHelper`, `ShellPamC`, `ShellThreadSanitizerHarness` |
| `shell/auth-wire` | `desktop/shell` | `ShellAuthWire`, `ShellAuthWireTests` |
| `shell/shell-kit` | `desktop/shell` | `ShellProduct`, `ShellProcessC`, `ShellAuth`, `ShellServices`, `ShellRuntime`, `ShellProductTests`, `ShellAuthTests`, `ShellServicesTests`, `ShellPamAttemptFixture`, `WindowClientRuntimeTests` |

The compositor group contains these modules.

| Responsibility | Modules |
| --- | --- |
| Model and policy | `CompositorServerTypes`, `CompositorServer`, `CompositorWindowManager`, `CompositorWindowScene`, `CompositorPolicy` |
| Input and protocols | `CompositorInputC`, `CompositorInput`, `CompositorXcbC`, `CompositorXwayland`, `CompositorWaylandRuntime` |
| Display and rendering | `CompositorDisplayPlanning`, `CompositorDrmC`, `CompositorLcmsC`, `CompositorColorProfile`, `CompositorRendererLinux`, `CompositorRenderSession`, `CompositorRenderRuntime` |
| Runtime | `CompositorSignalC`, `RenderServerRuntime` |
| Tests | `CompositorServerTests`, `CompositorWindowManagerTests`, `CompositorWindowSceneTests`, `CompositorPolicyTests`, `CompositorInputTests`, `CompositorXwaylandTests`, `CompositorWaylandRuntimeTests`, `CompositorColorProfileTests`, `CompositorRendererLinuxTests`, `CompositorRenderSessionTests`, `CompositorRenderRuntimeTests`, `RenderServerRuntimeTests` |
| Support and workloads | `WaylandWireTestC`, `WaylandTestSupport`, `RenderServerTestSupport`, `WaylandBenchmarks`, `RenderServerThreadSanitizerHarness` |

Root `RenderServerTestSupport` directly at its own
`Tests/Support/RenderServerTestSupport/` directory. Remove the parent
test root selection and sibling exclusions after verifying identical
source membership. Move `WaylandWireTestC` to `Tests/Support/`.
Keep `WindowClientRuntimeTests` under the shell notice, retaining its
GPL terms and the Apache ownership of the tested client. Leave the
independent integration fixtures in `integration-tests/`.

**Gate.** Run config, transport, control, session, theme, shell,
compositor and Wayland suites and affected sanitizer and session lanes.
Check startup, readiness, replacement, lock authentication, control,
shutdown, frame presentation and client independence through the
existing [session tests](../collider/ci-architecture.md#session-testing).
Verify the SDK rejection controls for compositor policy, shell UI,
PAM helper and server-only protocols. Inspect both prefixes and the
Linux SDK archive. Repeat the
[independence fixtures](../../collider/internal/catalog/independence_test.go)
for PAM versus desktop entry, shell versus supervisor and transport
versus messages. Retire the old compositor, shell, session, config and
IPC roots.

## Phase 8 — Normalize platform owners and close the migration

Complete but for retiring this plan. The 18 module roots below live at
their destinations. `platforms/linux/system/` holds the system adapters
with their tests and sanitizer harness, and the Android sources follow
the category rule under `platforms/android/Sources/`.

Each [owner](../../collider/internal/modules/nucleus.go) names its
directory beside the modules it declares.
[Catalog construction](../../collider/internal/modules/layout.go)
rejects a module outside its owner, inside a more specific owner,
outside a category, in a category that holds another kind, in a
directory of another name, or reading another module's directory without
excluding it on every target. Collider's tests compare the declarations
with the files a build reads: sources, exclusions, resources, module
maps, public headers and the pinned checkout exist, every source under
a category belongs to a module or an external package root, generated
roots hold files and no two paths differ only by case. Fixtures exercise
each diagnostic. The bindings and `integration-tests/` keep their own
arrangement, so only their owner's root places their modules:
`VulkanProbeC` and `WaylandWireOracleC` sit directly under `Tests/`.

`RenderServerTestSupport` was the last module to select a subdirectory
of its root. The unused selection is gone from the declaration, the
compile description, the SDK manifest and the browser's source rule.
It lived in the framework recipe package, so 1,586 of 1,643 release keys
changed once and every output it reached was reproduced.

The declarations differ from Phase 7 in the 18 paths alone. Against
Phase 1 every other difference is a domain, target or checkout
declaration from Phases 2 and 3, the support library's root and the
graph's own order. Both role selections hold the same tasks and lanes
as the baseline. On Linux all 107 lanes passed with 96 rerun, and 2,443
output slots match Phase 7. The moved modules' objects and binary
modules record their new paths. Both prefixes hold the same 151 and 166
entries, and their 17 and 16 changed binaries differ in debug sections,
build identifier and dynamic strings alone. The Linux SDK archive and
surface, the Android bindings, host and archive are byte-identical. All
29 generated native methods resolve to exports of the packaged library,
which loads beside itself and records no checkout path. The repeated
plan reuses every Linux task. On macOS all 20 lanes passed and every
compile output matches the last local build. Its 39 shipping libraries
differ in the identifier the linker derives from object extraction
times, because the shipping links omit the reproducible linker policy
the other Mac links carry.

Collider's build server reports 218 targets, each at an existing
directory, and the moved modules' sources and compiler arguments at the
new paths. A restarted SourceKit-LSP resolves a definition and its
references across modules from them. Independence rows hold an Android
host edit off the bindings and a Linux reactor edit off Android, the Mac
and the D-Bus tests. No tracked file names any of the 191 retired
paths. Device qualification stays with the
[Android plan](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device).
The visible Wayland browser acceptance and the seat cases were not
repeated after the moves.

| Current owner | Destination | Modules |
| --- | --- | --- |
| `platforms/linux` | `platforms/linux/system` | `LinuxPrimitivesC`, `LinuxPrimitives`, `LinuxReactorC`, `LinuxReactor`, `LinuxDBusC`, `LinuxDBus`, `LinuxSessionC`, `DrmC`, `Drm`, `LinuxPrimitivesTests`, `LinuxReactorTests`, `LinuxDBusTests`, `LinuxThreadSanitizerHarness` |
| `platforms/android/c` | `platforms/android/Sources/AndroidC` | C sources, module map and headers |
| `platforms/android/swift-core` | `platforms/android/Sources/AndroidCore` | Android host |
| `platforms/android/swift-presentation` | `platforms/android/Sources/AndroidPresentation` | Native window and Vulkan integration |
| `platforms/android/swift-jni` | `platforms/android/Sources/AndroidJNI` | JNI sources and `swift-java.config` |
| `platforms/android/swift-deployment` | `platforms/android/Sources/AndroidDeployment` | Deployment entry point |

Keep `platforms/linux/window-client/` intact, including its public
contracts, Wayland roles, input, pasteboard, process support, renderer,
host and tests. Leave accessibility and environment projection with
their tests and benchmarks in `platforms/linux/desktop/`. They adapt
Linux services for applications. Keep the GPU performance service and
its native adapter in `platforms/linux/gpu-performance/`. Preserve the
macOS host, Android lifecycle module and tests, Gradle project, Android
resolution file and browser host at their existing paths.

Preserve `AndroidC`'s public header root. Select the JNI configuration
for generation and exclude it from destination compilation. Compare
SwiftJava inputs, generated sources, staged SwiftPM targets, native
libraries, JNI exports and Gradle assets. Keep bindings reusable across
unrelated presentation and host edits.

Finish the layout check at catalog construction. Detect mismatched
owner and category, overlapping module inputs, unowned first-party
sources, case collisions and missing generated or native inputs.
Respect declared selections and external package roots. Exercise the
diagnostics with invalid ownership and source selection fixtures. A
directory can constrain placement without granting dependency access.
Keep one set of live declarations. Remove migration-only comparisons
and obsolete path lists.

**Gate.** Verify Linux system, client, host and integration tests,
Android lifecycle tests, `android.bindings`, `android.host` and
`android.project`. Repeat the [Android checks](../platforms/android/android-swift-java-qualification.md)
for the affected path. Check SourceKit-LSP target discovery, source
arguments, indexing and cross-module navigation from the new paths.
Compare the full graph, both native SDKs, installed runtimes, role
plans, resolved keys and run records with Phase 1. Recheck all active
and deferred plans, including references from the Windows experiments.
Require a clean reference audit, passing hygiene and no unexplained
change in products, validation coverage or reuse.

Transfer the final owner map to the runtime architecture and repository
guide. Record the declaration and layout rules in the Collider
architecture, license coverage in the licensing contract and repeatable
checks and outstanding hardware evidence in the owning qualification
documents. Reconcile the [documentation index](../README.md), update
all links to the durable owners and retire this plan.
