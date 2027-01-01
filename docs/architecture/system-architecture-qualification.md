# System architecture qualification

Compare each cut with its immediate predecessor and with the same workload
at `6ed5556ae39c0fcd220cae44ad7894c306a4affb`. Measure declared reach,
the inputs each task consumes and the libraries a running process loads
separately. A dependency path alone cannot establish runtime behavior.

## Wasm portability

The [standalone comparisons](../platforms/web/web-platform-qualification.md#swift-and-collider)
passed on Linux and standalone wasm32. Replay them in [Chromium](../platforms/web/web-platform-qualification.md#browser-runtime) as controls for changes
to host adapters. Add each independent Foundation owner to the comparison
as its platform dependencies move out.

On Linux and macOS, `DiagnosticsTests` checked nested access,
receiver replacement and return to a borrowed descriptor. Both native
Foundation selections passed, including the staged SDK, UI and host tests.
`ResourceOwnershipTests` observed the borrow end before release on failed
preparation and one release after transfer and disposal. On Linux,
`LinuxPrimitivesTests` observed an open pipe after transfer and
EOF after destruction of its final writer.

Run `test.HeadlessFoundationTests` on both native roles and
`test.wasm-foundation.linux-x86_64` on Linux. They exercise the same
[external client](../../integration-tests/public-source-contracts/Sources/FoundationClient/FoundationClient.swift).
Check `collider graph BitmeadowFoundation` on both platforms. The product,
geometry, diagnostics and synchronization are its complete closure.
Changing the client leaves the frameworks reusable. Changing a graphics,
windowing or presentation contract must leave the headless client reusable.
The Linux ELF and Mac Mach-O load lists included the client and those
four Bitmeadow libraries. Neither linked a UI, window client, graphics
driver or application host.

The [paint comparison](../platforms/web/web-platform-qualification.md#paint-payload-comparison)
checks target index width and command length independently. Compile the
[application client](../../integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift)
with the failable size and append operations. Exercise malformed slices
by corrupting a valid recording after encoding. Verify rejection in
both the codec and rasterizer, including a valid sibling command.

At `91c32108` the UI, renderer and staged SDK checks passed on Linux
and macOS. Linux also passed the external Foundation client, headless
GPU checks and Android host build. All 13 [hosted jobs](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49225015113)
passed. Against the time comparison, 706 task keys stayed fixed and
572 changed. Four Wasm module tasks, the paint executable and its test
raised the total to 1,284. The final plan scheduled no jobs.

The [portable client](../../integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift)
exposes Point, Size, Rect and Transform in one public signature. The UI
aliases alone failed that check. Bitmeadow and BitmeadowFoundation now
re-export BitmeadowGeometry. The Linux external client passed a Foundation
rectangle through the application client unchanged. Both native UI and
types suites, both staged SDK consumers, Linux Wayland and input checks,
and the Android host build passed. The [standalone geometry record](../platforms/web/web-platform-qualification.md#geometry-comparison)
captures the target differences.

The first plan for this public move scheduled 585 tasks across nine
product jobs. It retained 681 known keys, including native Linux input,
Mac diagnostics and the Linux Skia prebuilt. Compare final task keys
after producers finish, since the initial plan cannot resolve all reads.

The [time comparison](../platforms/web/web-platform-qualification.md#time-comparison)
checks arithmetic without reading a clock. Separately exercise deadline
saturation and cancellation with a manual UI clock, a long animation
across two predicted presentations and the Mac display link's media
time conversion. A standalone conversion cannot qualify scheduler
progress or a browser time origin.

Both native UI and renderer suites and the Mac host suite passed the
time change. The Linux external source contract, both staged SDK clients
and the Android host build passed. A warm standalone run reused all
twelve tasks across the three comparisons.

The [combined hosted run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49218347941)
at `f009eb3e` passed all thirteen jobs. Relative to `f217ce11`, the
resolved plan retained 681 task keys, changed 568 and added 29. No
task disappeared. After publication `collider ci jobs` resolved all
1,278 keys and scheduled no product jobs. This comparison includes
both the public geometry move and the package-only time change.

Begin with the [Web build controls](../platforms/web/web-platform-qualification.md#build-and-reuse).
For every portable cut record the same fixture's source digest, native
and Wasm target graphs, artifact imports, runtime, results and the keys
that changed. Compare observable behavior with the native reference.
Account for different pointer widths and clock domains. Distinguish a
module that compiles, a linked executable, a passing standalone trial,
a working browser host and a qualified GPU. Report missing evidence.

| System phase | Evidence required before closing |
| --- | --- |
| 3 | Execute BitmeadowInput first and end with a headless Foundation consumer on standalone Wasm. Exercise 32-bit bounds, clocks, cancellation, nested access and disposal without DOM, JS, GPU or native threads. |
| 4 | Compare full Swift on native and Chromium across Phase 3 controls, frame plans and retirement under loss, delayed release and non-preserved contents. Inspect dependencies for any drawing backend or native window. |
| 5 | Run scene, responder, editing and semantic state with a returning host and injected events. Verify progress on one executor and teardown before delayed service completion. |
| 6 | Run a browser recording target with GPU disabled. Replace the root with callbacks outstanding. Repeat Chromium comparisons without application bindings. Preserve Android and native host gates. |
| 7–8 | Edit desktop policy and services separately. Retain the portable build and browser checks unchanged unless a shared contract actually changes. |
| 9 | Verify restricted device and asynchronous loss cases alongside a native specialist operation. Keep the renderer independent of the GPU facade. |
| 10–11 | Check public source consumption, availability and declared imports by target. Repeat the execution witnesses with release settings. Retain separate native ABI and Web asset evidence. |

The [Web qualification](../platforms/web/web-platform-qualification.md)
owns browser, rendering and delivery trials. A pending drawing choice
does not defer a portable contract check.

## Internal module names

Compare each supported root with `collider graph MODULE --platform TARGET
--json` after translating only the module names and source paths. Compare
ordered compile and link inputs, runtime helpers, domains, direct uses,
product and validation reach and public membership. Compare the tracked
paths against the same mapping, including empty files and header roots.
Check the generated Android manifest and BSP source options separately.
Keep Swift package access, installed basenames and the shared Skia unit
fixed. Compare the [accepted descriptors](#baseline-review) byte for
byte and run both staged consumers with only the packaged SDK available.

The December 15 control at `fc94424a` covers 254 declarations. All 93
Linux, 24 macOS and one Android root reports matched after translating
171 private names. The unreferenced reactor map had no header. The
configuration and control message layouts stayed unchanged. The Swift
types that share a spelling with an old module keep their names.
`BitmeadowSynchronization` distinguishes the lock module from the Swift
module used for atomics. The desktop command and GPU service retain
their installed paths.

The Linux UI and release check plan had 120 tasks. Changing only the
domain policy preserved every key. After renaming, 44 keys remained
identical and the warm plan reused all 120. BSP prepared
`ResourceOwnership` and returned its new source and module name with
`-package-name Bitmeadow`. The Linux and macOS staging checks in
`20261215T160838.711Z-2554762136` and `20261215T160845.149Z-347564519`
matched all four API and ABI files. Both external consumers and all
ten Wasm controls passed. The Android project verified the generated
bindings, host library and packaged applications.

The [migration table at the rename](https://github.com/bitmeadowhq/bitmeadow/blob/1a3373329e3158c0b4f0583b405016cb90c734d6/docs/architecture/internal-module-naming-plan.md#migration-table)
records each owner and its direct consumers. Linux run
`20261215T160500.965Z-3143912469` passed 61 virtual session checks,
34 headless GPU tests and 57 DRM tests on the RTX 4090. The virtual
session excluded ten physical cases and one Windows case. The only
failing suite was shell authentication. Its PAM test expected the old
truncated fixture basename. Deriving the name from the executable path
restored all nine authentication tests in `20261215T160806.385Z-1037311933`.
The installed PAM helper kept its name. macOS run
`20261215T160510.821Z-4028359610` passed 20 test lanes, including
three Apple GPU lanes.

## Reproduce the graph

Use the [catalog report](../../collider/internal/catalog/architecture_test.go)
at `4feb2a22` for the original baseline. Use the current test when
measuring the current graph. To measure an older revision, bring
only that test into its clean measurement checkout. From `collider/` run
the following with a fresh absolute output path.

```sh
collider --go-tool test ./internal/catalog -run '^TestArchitectureBaseline$' \
  -count=1 -args -architecture-report /tmp/bitmeadow-graph.json
jq '.paths.linux.BitmeadowCompositor.WaylandClientDispatch' /tmp/bitmeadow-graph.json
jq '.builds.release[] | select(.task == "android.host" or .task == "android.bindings") | .inputs.arguments[:3]' /tmp/bitmeadow-graph.json
jq '.builds.release[] | select(.task == "runtime.linux-x86_64") | .Needs[] | select(contains(".library.") | not)' /tmp/bitmeadow-graph.json
```

Two Linux resolutions and one on Apple silicon gave the same SHA-256,
`2c890b075d34aa9dcf8b22b0579430b36d45905ad68db8a38b568758d07ff351`.
Retain the revision and role declarations with the report. Never feed
the report back into the build. Recreate it from the catalog.

- `declarations.Modules` gives each module's identity, source owner
  (`Package`, `Path`, inclusions and exclusions), language and interop
  settings, visibility, client status, conditioned imports, resources,
  plugins, native link settings and shared unit. Follow `Packages` for
  the external pins. The default library unit has the module's name.
  `SkiaGraphiteBridge`, `TextBackendNative` and
  `TextRenderingBridge` share `BitmeadowSkia`.
- `paths[platform][root][module]` gives a shortest declared path. The
  test checks the entire reached set against `Graph.Closure` for every
  root. Filter imports on the destination platform. A declaration can
  make a compiler input available without an active source import.
  [Compiler import evidence](../collider/collider-architecture.md#frameworks)
  establishes direct use separately.
- `builds.release` and `builds.debug` list tasks in dependency order.
  Each task has a recipe owner, scheduling needs, role, group, hardware
  and configuration. `inputs` preserves tools, source objects, arguments
  including rendered packages, and output slots. `reads` identifies the
  producer and slot consumed. Follow the interface and module reads for
  compilation, objects and library trees for linking, and program,
  library, resource and runtime inputs for delivery and validation.
  Keep compiler tools, native system libraries and generated sources
  distinct. `generators` joins committed roots to their producers.
- The report uses Collider's widest prediction. Each output follows its
  key. For measured bytes, use `collider plan --json`, then `collider build`
  with the same selection and `--results`, and compare both runs with
  `collider explain --from ... --to ...`. Compare outputs by task and
  slot even when the keys match. A waiting consumer can still hit.

## Owners and reach

The original graph baseline covered 229 distinct modules. Counts include
each root. The shipping set is the union of supported product and installed
executable closures on each desktop, and the deployment package on Android.
The recorded Linux closure predates removal of the three GPU clock service
modules and their separate test suite. Exclude them from new runs.

| Target | Shipped roots and closure sizes | Shipping modules | Additional reach |
| --- | --- | ---: | --- |
| Linux x86_64 | Bitmeadow 60, Desktop 61, Engine 6, Foundation 5, SessionProtocol 4, compositor 88, shell 75, command line 34, PAM helper 3, GPU performance service 3, SHM worker 2 | 116 | 96 across 62 suites, 13 other executables and 21 libraries |
| macOS arm64 | Bitmeadow 24, Engine 9, Foundation 5 | 31 | 29 across 17 suites, EngineProfileSmoke and 11 libraries |
| Android arm64, built on Linux | AndroidDeployment 32 | 32 | Linux runs AndroidHostLifecycleTests independently of JNI |

Take product names from `Products` and installed programs from the
[runtime recipe](../../collider/internal/devruntime/runtime.go). Subtract
their path keys from all paths per platform to recover the exact extra
set, including SDK clients, fixtures, oracles, benchmarks, smoke programs
and sanitizer harnesses. No test suite or extra executable is in a
shipping closure. `ArgumentParserToolInfo` is reached through
`SessionCommand → ArgumentParser`. `BitmeadowDmaBuf` on macOS is
test reach despite its public interface check. Phase 6 added a Linux lane for the
portable Android lifecycle suite. It exercises lookup across close,
owner-thread rejection and balanced replace, detach and shutdown.

| Target family | Accountable owner and evidence |
| --- | --- |
| Frameworks, executables, fixtures and tests | The declared module's source domain owns behavior. Its `Kind`, `Client`, package, native flags and platforms identify the artifact. The framework recipe owns compilation, link units, interface checks and runners. Suite and harness selections in [the catalog](../../collider/internal/catalog/catalog.go) own validation scope |
| Native access and loading | System module maps and `PkgConfig` select DRM, XCB, input, color, PAM and Wayland client libraries. Follow `Link` separately for frameworks and system libraries. Keep [host libraries](bitmeadow-runtime-architecture.md#linux-abi-contract) outside the installed payload. Check actual mappings at readiness |
| Generators and tools | Vulkan owns the macOS binding generator, Wayland owns the Linux protocol generator, dispatch sources, generator test and reference libraries. C++ interop owns its generated surface. The generated checks compare trees. Android bindings own the SwiftJava runtime and JNI extraction |
| External inputs | Package recipes own pinned Swift sources. Skia owns three prebuilts and SDK adapters. CEF owns the two desktop distributions. Tracy owns the receiver tools. A build-time dependency alone grants no public import |
| Assembly and distribution | Development runtime owns the Linux prefix and session assets. Android owns the host library and AAR. SDK owns the slices, consumers, documentation, release assembly and checks through their individual recipes |

The baseline default catalog had 1,298 tasks. Linux has 501 release, 226 address,
203 undefined and 186 thread tasks, macOS 149 release. The other 33
have no configuration label. In the 1,726-task debug catalog Linux has
497 debug and 432 release tasks, macOS 149 debug. Instrumented selections
remain distinct. Linux cross-compiles Android for
`aarch64-unknown-linux-android33`. The bindings and SwiftPM host now
have independent keys. The host key covers the destination modules.

## GPU product and viewport

The retired SDK 0.7.0
exported BitmeadowEngine. BitmeadowGPU replaces it intentionally. GPUCore,
GPUMath and GPUProfile replace the corresponding Engine modules. GPUMetal
supplies the Metal backend. Remove shader modules from the application
closure. Callers supply a metallib or source. Review the new 64-bit handle
generation and resource rejection error before establishing an ABI.

Run `collider test 'apple-gpu.*'` on a Metal 4 Mac. The device, renderer
and viewport suites have separate keys. A GPUCore edit reaches the
device and viewport tests and preserves independent renderer validation.
Run the public interface checks on both roles.
Check a missing library, compute output, deferred retirement and foreign
texture rejection. On hosts without Metal 4, require device rejection.
The offscreen viewport imports the producer's 16 × 16 BGRA texture into
the Mac host by reference. It uses one shared event and no CPU image
copy before the test's pixel readback. Return the surface before completion,
check its final release and verify zero remaining producer textures.

The source split passed 31 Linux and 23 macOS public interface checks,
both SDK consumers, six GPUCore tests on each host, 30 Metal device
tests, eleven renderer tests and two viewport tests. A delayed device
could not publish after host invalidation. An oversized buffer and an
unsupported multisample upload failed before allocation. Recreating the
Graphite context with an outstanding retirement returned its surface
exactly once. This exercises context loss without physical GPU removal. The macOS SDK archive
SHA-256 was `c67bf21b963f1118356598d5596dde00895f2be55b79142a0e99d7e840a21c22`.
The isolated sample build passed all 36 GPU tests. The UI sample built,
and the independent downstream consumer passed all four shader and
layout tests. The [published consumer checks](../collider/collider-build-qualification.md#native-sdk-delivery)
repeat the public GPU and sample checks against SDK 0.8.0.

## Post-split SDK audit

Run `sdk.release-check` with each native role suffix. It passed after SDK
packaging began selecting products from each platform's declared roots, as
did an isolated SwiftPM package that built a Bitmeadow application and ran
clients of every product. BitmeadowDesktop and BitmeadowSessionProtocol are
Linux products and macOS exports neither. Applications against the finished
package now belong to the [samples](https://github.com/bitmeadowhq/samples),
independent of this checkout.

The session audit removed the supervisor-only `ShellPolicyAttachmentChannel`,
`ShellSessionAttachment` and transport's `OwnedFileDescriptor` from the public
surface. Shell clients keep their policy and readiness channels. The Linux
session, transport and protocol tests passed, including receipt of distinct
packet and stream endpoints. The compositor runtime built, all 30 remaining
Linux interfaces verified and the staged desktop client ran without importing
the transport.

The isolated desktop client could infer the results of host creation
methods but could not name windows, popups or subsurfaces in a callback.
It now compiles a close operation over all three through the desktop
facade. The Wayland module exposes those handles and keeps its eight
shell and adapter types package-only. Linux host integration, desktop,
Wayland and source contract tests passed alongside the shell runtime build.

The staged app compiles against the host's external image capability.
On Linux it queries supported DMA-BUF formats before allocation. On
macOS it uses Metal textures and shared events. The Linux UI suite
checked unavailable services and release ownership. The staged builds
do not demonstrate interactive presentation. The GPU client on both
hosts runs its camera calculation inside a profiling zone and checks the
result without importing Tracy. Neither the profile nor math API requires
an application host.

### Baseline review

The native SDK exposes the five products in the
[SDK audit](#post-split-sdk-audit). Preserve the checked-in descriptors
across internal renames. Review public declarations and re-exports
against an external use, fixture, owning product, supported targets and
compatibility obligation. Require the staged client to pass before
admitting a change. Keep Swift OS availability separate from the
[SDK deployment contract](../distribution/swift-sdk-distribution.md#runtime-compatibility).

The first post-split comparison point covers BitmeadowGPU. There is no
corresponding descriptor for the published 0.7.0 SDK. Compare migrations
against the [GPU split](#gpu-product-and-viewport) and the removals below.
Do not infer binary compatibility with BitmeadowEngine.

For each native role, `collider sdk baseline ROLE` lists what the
checkout's two `sdk.surface` reports break of the baselines in `sdk/abi`.
Review the list, then run it with `--accept` to replace the role's
baselines and run its release check. The baselines make a break deliberate in the
checkout. The package ships the reports themselves, which
[number its version](../distribution/swift-sdk-distribution.md#publication-contract).
Check both native release checks and staged
clients. Run the release package's `TestCompatibility` through Collider's
Go tool. It removes a function from a real Swift module, exercises each
compressed baseline separately and requires a diagnostic naming the
function. Recording the change must pass. `TestBreaks` beside it requires a
removal, a removed platform and a break of one platform alone to be named,
and an addition to count for nothing. Accepting a role's break must
silence it and leave the other role's baselines alone. The catalog independence
fixture covers edits to each role's baseline.

The [observation migration](../frameworks/ui/bitmeadow-ui-api-contract.md#automatic-observation)
moves `updateProperties()`, `setNeedsUpdateProperties()` and
`updatePropertiesIfNeeded()` from `View` to `ViewPropertyUpdating`.
The Linux and Windows API and ABI descriptors lost those three class
members. The older macOS baselines predate them. Rebuild clients on all hosts and check
the [umbrella consumer](../../sdk/Tests/ApplicationUmbrellaTests/ApplicationUmbrellaTests.swift)
against the new protocol. UI Basics and Cape Solis use the earlier
override in SDK 0.0.14.

The [retained layout migration](../frameworks/ui/native-layout-plan.md#phase-4--move-bitmeadowui-and-its-consumers-together)
removed 120 BitmeadowUI identifiers in both descriptors on each host.
They belonged to the old containers, grid tracks, spacer and five
main-axis sizing properties on `View`. The replacement adds 15 view
identifiers and nine core style and sizing identifiers. Layout hosts
can use a non-hashable node. Rebuild all clients after this break.
Both descriptor pairs matched their regenerated exports byte for byte.
The release checks, compatibility negative controls and staged consumers
passed. Linux `20261217T010745.388Z-3191575324` had one solver definition
per executable. macOS `20261217T010750.215Z-1357177576` loaded one core
framework per client. Only the combined selection included the tree.

The [integrated layout engine](../frameworks/ui/native-layout-qualification.md#module-and-consumer-checks)
removes the standalone tree and solver products. Both
reports on each host move the same 20 public value types to BitmeadowUI. Only the
corresponding type references on `View` changed among existing declarations.
The host, tree, handles, solver and state have left the public surface.
Follow the [SDK migration notes](../../sdk/package/README.md) and rebuild
clients. Both hosts' descriptors record this change, and their BitmeadowUI
declarations match. On 2026-12-19 the macOS release check, package and
staged consumer passed against them.

Resolving the seat's [display topology](bitmeadow-runtime-architecture.md#devices-and-seats)
replaces `SessionConfiguration.displayDevicePath` with the list
`displayDevicePaths`, in the property and the initializer's label. Only
the Linux descriptors change, since `BitmeadowSessionProtocol` is Linux's
alone. Rebuild session clients. The refreshed Linux reports also take in
the additions that reached `main` since their last refresh: `SceneInsets`,
`WindowScene.insets` and `BitmeadowDesktopHost.runMainLoop`. They also take in
a new mangled name for the existing `BitmeadowDesktopHost.init`. Both
descriptors match the regenerated exports byte for byte. The Linux release
check passed against them in `20261221T094111.439Z-317919523`, and the
release package's compatibility tests and the catalog fixture passed.

The Vulkan SDK update moves direct drawing requirements from `GPUDevice`
to its parent `RenderDevice`. Rebuild existing device conformances and
clients together. Linux adds the `GPUVulkan` re-export through `BitmeadowGPU`.
The refreshed desktop reports also capture the existing `BackdropView`
and shader APIs. The staged Linux client checks plugin resource generation
and rejects overlapping buffer slots before device creation. The Linux
pipeline overload for sampled textures adds fragment image bindings
without changing the existing buffer-only entry point. Exercise the
external GPU consumer with `BITMEADOW_TEST_DRM_RENDER_NODE` set on a
hardware host to check private color and depth reuse before presentation.

The 0.19.0 macOS GPU probe failed to load beside 0.20.0 frameworks
because the move changed the symbol for `Frame.compute`. Rebuild that
client against 0.20.0. The next timing change makes the public
`FrameTime.deadlineNanoseconds` getter optional. Rebuild callers and
handle absent deadlines. Both native API and ABI reports changed only
that property and its getter for the timing change.

At `68887b51` Linux and macOS matched the four checked-in reports byte
for byte. Both staged SDK consumers and release checks passed in
`20261215T074730.812Z-464942077` and `20261215T074734.417Z-3334315185`.
Linux also passed all ten Wasm controls, including Chromium and native
execution of the returning app. This verifies portability of the
reviewed source. Browser SDK delivery has its own qualification.
All 14 [hosted jobs](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49490750712)
passed, including the address-sanitized Wayland suite. The output
configuration test observes a display sync after both callbacks to
verify exactly one reply across bounded scheduler turns.

### Package interface reload

Check package interfaces separately from the public descriptors. In
`20261215T063719.646Z-1785944438`, loading Xcode 27.2 interfaces with
Xcode 27.3 implicitly lost package declarations from Layers when
reloading BitmeadowUI. Explicit dependency-order compilation of the package
interfaces in `20261215T063943.452Z-4260334260` resolved those types and
isolated a second failure. The compiler emitted a nonisolated destructor
on the collection insertion preview derived from a main-actor view.
The preview belongs entirely to BitmeadowUI. Keep it internal.

The application suite imports BitmeadowApp normally. Xcode 27.3
(Swift 6.4.4) compiled 15 package interfaces from Xcode 27.2
(Swift 6.4.2) and reused all 17 declared libraries in
`20261215T070801.480Z-1947456457`. Only the test harness compiled
from Swift source. Repeat the
[Mac package interface checks](../collider/collider-build-qualification.md#mac-package-interfaces)
in a second checkout. All 13 application tests passed in each probe.

- Changing a test name compiled only the harness in
  `20261215T070848.032Z-3323077320`.
- Reordering the finite coordinate checks in Point compiled only
  Geometry and the harness in `20261215T070908.096Z-1825983484`.
- Adding a package property to Point also recompiled TextMetrics,
  Layers, Typography, TextEditing, UI and App in
  `20261215T070928.338Z-154444366`.

### Native release comparison

Use the same workstation, Swift 6.4.3, release optimization and normal
desktop load. Run `benchmark.core.linux-x86_64` and
`benchmark.linux.linux-x86_64` without another local build. Export
`results` and compare matching workloads by seed, input size, iterations,
semantic checksum and structural metrics before comparing elapsed time.
The run fails if a count leaves its budget.

The last buildable SwiftPM control before the framework cutover was
`6ad40055`. The later `b41c117f` checkout could not build Collider because
its framework declarations were missing. Replayed the control in
`20261215T070048.485Z-2534213144` and `20261215T070156.108Z-2078747503`.
The same workstation ran `790167c6` with normal release settings in
`20261215T070247.871Z-1225204544` and a disposable shipping configuration
in `20261215T070323.432Z-3647775581`. The latter applied
`-allow-non-resilient-access -package-cmo` to first-party Swift code
and keyed compiles on loaded binary modules. This measures the flags
before introducing the shipping product. Keep them out of development
release builds. All 15 shared workloads agreed on semantic checksums.
Each column shows the median of three samples in milliseconds.

| Workload | SwiftPM | Resilient | Package optimization |
| --- | ---: | ---: | ---: |
| flat-retained-1000 | 7.708 | 11.495 | 11.784 |
| flat-retained-10000 | 112.710 | 140.348 | 139.610 |
| deep-localized-dirty-4096 | 1873.366 | 4243.671 | 4233.201 |
| multiline-local-edits-2000 | 10.175 | 12.061 | 12.021 |
| virtualized-list-grid-10000 | 1859.801 | 1771.067 | 1742.245 |
| image-coalescing-cache-expiry-cancellation | 0.664 | 0.422 | 0.287 |
| observation-coalescing-1000 | 0.103 | 0.187 | 0.102 |
| transaction-apply-snapshot-10000 | 11.446 | 14.505 | 14.488 |
| sparse-transaction-validation-10000 | 7.791 | 7.847 | 7.852 |
| animation-completion-batch-1000 | 1.036 | 1.657 | 1.327 |
| damage-region-simplification-256 | 14.697 | 3.548 | 3.578 |
| at-spi-initial-clean-one-node-10000 | 38.998 | 44.818 | 45.175 |
| cross-thread-wake-coalescing-10000 | 2.058 | 2.106 | 1.891 |
| readiness-backlog-256-budget-32 | 1.439 | 1.466 | 1.520 |
| token-replacement-cancellation-4096 | 9.947 | 8.609 | 12.959 |

The early framework build at `af80169b` provides a second control.
Only the output directory and entry point filenames changed in the
benchmark sources. In `20261215T071511.865Z-591826813`, all 15 checksums
and structural metrics matched SwiftPM. The 10,000-view workload took
132.397 ms, local text edits 11.916 ms, transaction ingestion and snapshot
16.240 ms, animation completion 1.340 ms and accessibility projection
47.979 ms. The slowdowns predate the later feature work.

The transaction and animation metrics estimate copied bytes from record
strides. They grew from 4,992,000 to 6,480,000 and from 160,000 to 544,000
respectively. The intervening render model changed layer properties,
spring motion and interrupted animation storage. Separate layout changes
from execution time when investigating those costs. This comparison
spans functional changes as well as the build migration. Only the two
rightmost columns isolate compiler settings.

The deep hierarchy spent 3,557 ms in setup against 1,345 ms in the
control. Dirty publication itself took 4.58 ms against 4.74 ms.
Skipping ancestor searches with no appearance overrides brought setup
to 1,544 ms in `20261215T070530.155Z-1614622412`. Passing the root
already reached by mutation tracking to text input brought setup to
879 ms and the whole workload to 1,560 ms in
`20261215T070700.713Z-3410477573`. Both probes used package optimization.
The ordinary release build confirmed 881 ms setup, 4.47 ms dirty
publication and 1,566 ms total in `20261215T071237.011Z-980397568`.
For a retained permutation, identify the moves during traversal and
apply their indices with the publication cache delta. Visit each child
for independent edits. Only changed views need fresh snapshots.
In `20261215T071626.897Z-3064501239`, reorder publication for 10,000
views dropped from 44.023 ms to 14.452 ms, with one topology mutation.
The full workload took 104.975 ms. All core checksums and structural
metrics matched the preceding build.

In a disposable build of `790167c6` without library evolution,
`20261215T072033.788Z-1752266193`, all semantic checksums matched.
The 10,000-view workload took 118.335 ms, local edits 9.629 ms,
transaction ingestion 11.920 ms, animation completion 0.875 ms
and accessibility projection 35.619 ms. This isolates the cost of
resilience on the same code. The probe keyed imports on binary
modules and disabled interface verification. It cannot qualify
for distribution or cross-compiler reuse.

With library evolution enabled, reserve the initial layer table before
inserting large records and end ancestor checks at roots without
allocating a visited set for direct children. In
`20261215T072007.305Z-3646835777`, transaction ingestion and snapshot
fell from 15.417 to 12.087 ms. Skip palette construction for detached
children entering an unmodified environment. The 10,000-view setup
fell from 14.428 to 12.870 ms.

In `20261215T072141.794Z-449253961` the text layout recomputed
paragraph geometry only after text, configuration or measurement
changes. Local editing fell from 11.802 to 8.204 ms. Mapping UI flags
directly to AT-SPI state words reduced initial projection from 23.770
to 21.492 ms in `20261215T072253.628Z-2742362369`. Clean and single-node
projections took 3.2 and 11.4 microseconds.

The shipping probe on the revised sources, `20261215T072621.266Z-3765460393`,
matched all 15 revised release checksums and structural metrics. Four
median costs still exceeded the SwiftPM control in both configurations. Values in milliseconds follow the same protocol.

| Workload | SwiftPM | Revised release | Revised package optimization |
| --- | ---: | ---: | ---: |
| flat-retained-1000 | 7.708 | 8.991 | 9.652 |
| transaction-apply-snapshot-10000 | 11.446 | 12.131 | 12.130 |
| animation-completion-batch-1000 | 1.036 | 1.205 | 1.203 |
| at-spi-initial-clean-one-node-10000 | 38.998 | 41.727 | 42.330 |

Readiness and cancellation costs varied across configurations.
Compare the isolated Linux reactor before attributing a change to
the compiler. Retain the structural checks. Evaluate timing through
benchmarks. No configuration change follows from this probe.

The UI, render model, app and SDK checks passed in
`20261215T072521.653Z-1839417061` and `20261215T072526.177Z-1660880029`.
Linux also passed the AT-SPI suite. Keep BaselinePaintView private to
the scene factory file. Emitting this test fixture in the package
interface exposed the same destructor isolation failure as the
collection preview.

Two additional compiler probes left the four slowdowns in place.
In `20261215T072754.229Z-61937026`, limiting library evolution to
public frameworks in the shipping build gave 8.903, 12.265, 1.147
and 44.248 ms respectively. In `20261215T072906.345Z-17824807`,
freezing Point, Size and Rect with inline initializers and rectangle
accessors gave 8.624, 11.844, 1.205 and 40.791 ms in ordinary release.
These programs sit inside the package, so neither probe measures a client.
The [prebuilt SDK](../distribution/prebuilt-swift-sdk-plan.md#phase-1--build-the-sdks-objects-once-on-every-role)
later froze the three layouts for frame reads across its boundary.

### Retained tree transactions

Run the render model, UI, application and SDK release checks on both
native hosts. Require atomic rejection, stable ordering of surviving
siblings and roots, and exactly one cancellation per animation in a
removed subtree. Include overlapping removal roots, a reparented
descendant and independent completion groups with different end times.
Check damage transfer before presentation and delivery of terminal
outcomes only at presentation.

In `20261215T073035.296Z-3507656068`, removing subtrees together and
compacting each surviving sibling list once brought the 10,000-layer
workload to 10.019 ms. In `20261215T073643.134Z-507393267`, discarding
damage without building an unused dictionary and grouping consecutive
animation events by completion token gave 8.897 ms for transactions
and 1.021 ms for animation completion. Their SwiftPM controls were
11.446 and 1.036 ms. The original 544-byte animation record remains.
Moving interrupted motion to indirect storage reduced the stride to
304 bytes but left the batch at 1.198 ms in
`20261215T073125.686Z-3345069161` and added an allocation on interruption.
Linux and macOS passed the functional checks in
`20261215T073712.140Z-4144612164` and `20261215T073717.853Z-284336478`.

### Native release follow-up

Compare the same 15 workloads after the retained tree changes,
transferring the initial visual cache on acceptance, deferring style
updates, reading rectangle fields directly and iterating accessibility
IDs without copying each node. Ordinary release
`20261215T073948.123Z-4221170459` and the shipping probe
`20261215T074231.439Z-1067500901` retained all semantic checksums and
structural metrics from the revised release. Both used whole-module
optimization per framework. Browser and desktop activity continued.
The median of three samples is in milliseconds.

| Workload | SwiftPM | Release | Package optimization |
| --- | ---: | ---: | ---: |
| flat-retained-1000 | 7.708 | 7.947 | 7.669 |
| flat-retained-10000 | 112.710 | 99.305 | 98.347 |
| deep-localized-dirty-4096 | 1873.366 | 1553.019 | 1529.414 |
| multiline-local-edits-2000 | 10.175 | 8.546 | 8.232 |
| virtualized-list-grid-10000 | 1859.801 | 1756.621 | 1687.443 |
| image-coalescing-cache-expiry-cancellation | 0.664 | 0.516 | 0.324 |
| observation-coalescing-1000 | 0.103 | 0.104 | 0.141 |
| transaction-apply-snapshot-10000 | 11.446 | 9.261 | 8.533 |
| sparse-transaction-validation-10000 | 7.791 | 6.507 | 6.659 |
| animation-completion-batch-1000 | 1.036 | 1.020 | 1.033 |
| damage-region-simplification-256 | 14.697 | 3.563 | 3.556 |
| at-spi-initial-clean-one-node-10000 | 38.998 | 40.872 | 40.407 |
| cross-thread-wake-coalescing-10000 | 2.058 | 1.891 | 1.743 |
| readiness-backlog-256-budget-32 | 1.439 | 1.134 | 0.930 |
| token-replacement-cancellation-4096 | 9.947 | 8.708 | 8.675 |

For 1,000 views, samples spanned 7.517–13.136, 7.481–10.995 and
7.482–9.877 ms respectively. Observation spanned 93–375, 98–380 and
104–377 microseconds. Keep setup and teardown in the reports.

For 10,000 AT-SPI nodes, initial projection took 19.413, 20.013 and
19.468 ms. The ranges were 18.745–21.049, 18.167–21.480 and
18.657–21.472 ms. Clean projection took 3.8, 2.2 and 1.3 microseconds.
Updating one node took 12.8, 9.1 and 7.7 microseconds. Fixture construction
took 15.783, 19.204 and 19.090 ms. The fixture sorts whole node values
by ID. The [production tree](../../frameworks/ui/Sources/BitmeadowUI/AccessibilityTree.swift)
sorts IDs before looking up the nodes. Keep these distinct when
investigating the cost of constructing updates.

In disposable copies, sorting IDs before lookup on all three builds
gave setup medians of 3.973, 7.241 and 7.420 ms with identical checksums
in `20261215T074456.273Z-1362614461`, `20261215T074552.776Z-1112235467`
and `20261215T074546.020Z-1911878551`. Freezing AccessibilityID and
inlining initialization and comparison reduced release setup to 5.297 ms
in `20261215T074606.953Z-3281338595`. The same layout probe on the
original workload took 38.988 ms total in `20261215T074656.903Z-3517821075`.

### Accessibility construction follow-up

Keep `AccessibilityID` resilient. The adapter owns projection. Compare
initial, clean and incremental projection separately from construction
and teardown, preserving the full workload and reporting all phases.
The [matched results](#native-release-follow-up) show overlapping initial
projection samples and faster single-node updates. Freezing two integer
fields primarily benefits synthetic construction. It would permanently
constrain the identifier layout.

**Retained views before incremental publication.** The shared tree
dominated a sparse update. A clean root hit merged every node and handler,
sorted the common IDs and compared every node. One label invalidated its
parent, which visited every sibling and combined their dictionaries.
The [current tree](../frameworks/ui/accessibility-architecture.md#scene-publication)
retains local membership and records changes independently of drawing.
The [physical Linux trace](../frameworks/ui/native-layout-qualification.md#linux-frame-wake-and-main-turn)
locates the work in the main turn. The CPU measurements below isolate
its parts. They do not measure the effect on frame delivery.

Repeat with a fresh run label and output path on Linux.

```sh
BITMEADOW_BENCHMARK_RUN=ax-3 collider build benchmark.linux.linux-x86_64 --output benchmark.linux.linux-x86_64:results=.bitmeadow/ax-3.tar
```

Read the two `host-projection/retained-accessibility-*` workloads in
`LinuxBenchmarks/report.json`. Each iteration keeps one visible in-memory
window, a flat root with 32 columns of real labels and one virtual child.
Measure `AccessibilityTree.publish` and `AtSPIExportModel.project`
separately at every step. Exclude layout, rendering, combining scenes,
bus traffic and clients. Release Swift 6.4.4, i9-13900KF, automatic clocks,
ordinary desktop load, run `20270101T030423.130Z-1917833486`. Medians
over 21 iterations in ms.

| Step | 120 labels, tree | Projection | 1,920 labels, tree | Projection |
| --- | ---: | ---: | ---: | ---: |
| Initial | 0.270 | 0.240 | 4.304 | 3.795 |
| Unchanged | 0.065 | 0.0006 | 1.100 | 0.0016 |
| Edit one label | 0.128 | 0.0046 | 2.156 | 0.0098 |
| Edit every sixteenth | 0.138 | 0.025 | 2.259 | 0.389 |
| Announcement alone | 0.064 | 0.0016 | 1.079 | 0.0036 |
| Move root one point | 0.304 | 0.314 | 4.915 | 5.383 |

Construction took 0.100 and 1.474 ms, disconnect 0.059 and 0.958 ms.
The large scene published 1,922 nodes. A clean pass visited one view
and projected zero objects. Both edits visited 1,922 entries, with
1,919 and 1,800 cache hits. Projection touched 1 and 120 objects and
generated 2 and 240 events respectively. The announcement generated one
event with zero projected objects. Moving the root changed 1,921 bounds.
Keep that case as a control for genuinely widespread changes.

**Shared construction on three CPUs.** Temporary probes in
`AccessibilityTree.publish` used the same large scene in UI tests.
Discard one warm iteration, then take the median of 21 publications of
each kind. Time through collection of explicit notifications, then ID sets
and sorting, comparisons and derived notifications separately. The last
three columns break down a single edit. Derived notification work took
under 0.001 ms for that edit. Independent medians omit some cleanup and
instrumentation. All times in ms.

| Host and run | Clean | One | 120 | Announcement | Build and merge | IDs | Compare |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Linux i9, `20270101T030056.661Z-3273239673` | 1.102 | 2.169 | 2.306 | 1.095 | 1.541 | 0.309 | 0.260 |
| Studio M2 Ultra, `20270101T030210.370Z-542611764` | 1.209 | 2.350 | 2.611 | 1.213 | 1.622 | 0.334 | 0.357 |
| Air M5, `20270101T030101.100Z-1214414546` | 0.773 | 1.495 | 1.645 | 0.778 | 1.040 | 0.230 | 0.207 |

On Linux even the clean case spent 0.497 ms building and merging,
0.310 ms on IDs and 0.259 ms comparing. Each Mac test called the tree
explicitly. AppKit has no control projection yet. These numbers give no
estimate of time recoverable in current Mac frames.

On all three machines, adding one temporary label, publishing, removing
it and publishing again 64 times grew the view cache from 1,921 to 1,985
entries. The live snapshot returned to 1,922 nodes. This establishes
retention of obsolete cache records. View lifetimes need a separate check.

**Live AT-SPI.** Run `20270101T030314.802Z-2709365639` timed a ready
private bus with 1,920 labels, no virtual child and no subscribed test
client during sampling. Temporary probes measured 21 warmed calls through
the synchronous return of `AtSPIBridge.publish`. Exclude client processing.

| Step | Total ms | Tree ms | Scene merge ms | Model ms | Emit ms | Signals |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Clean | 1.107 | 1.104 | <0.001 | <0.001 | <0.001 | 0 |
| One edit | 2.158 | 2.143 | <0.001 | 0.006 | 0.005 | 2 |
| 120 edits | 3.029 | 2.343 | 0.017 | 0.385 | 0.284 | 240 |

A client read the new accessible name before subscribing. The registry's
`GetRegisteredEvents` returned zero entries even while a direct D-Bus
monitor received a property change via a match rule. Preserve discovery,
queries and signals when the registry is empty. The live fixture now
checks that first read as well as subsequent events. Linux run
`20270101T030433.636Z-1696090097` passed the accessibility and AT-SPI
tests with seed 1713. The [UIKit controls](../platforms/ios/ios-app-host-qualification.md#interaction-and-accessibility)
check native identity and projection work separately.

**Incremental publication.** Release run `20270101T032110.093Z-3334025581`
repeated both retained workloads on the same Linux host. The benchmark
holds a reader's old snapshot while publishing, then separately times
reading the new flat value and releasing the old one. Tree medians in ms.

| Labels | Initial | Clean | One | Every sixteenth | Announcement | Move root |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 | 0.223 | 0.0010 | 0.0039 | 0.0177 | 0.0015 | 0.179 |
| 1,920 | 3.372 | 0.0019 | 0.0059 | 0.362 | 0.0023 | 2.768 |

One edit visited two views and copied and compared one record at either
size. The large batch copied 120. With 1,920 labels, mutations themselves
took 0.0016 and 0.063 ms and full snapshot reads took 0.089 and 0.070 ms
for one and 120 edits. The large initial and movement controls regressed
to 6.622 and 6.520 ms with dictionary staging in
`20270101T031900.504Z-2603467519`. Contiguous staging and reusing properties
under inherited motion brought both below the original baseline.
Studio `20270101T032115.439Z-4074495285` and Linux
`20270101T031900.025Z-2760261632` passed the semantic checks. Compare
with fresh traversal after reparenting, hiding, order changes and action
replacement. Retain the old snapshot through visual publication in both
orders. Verify that 64 temporary rows and their branches retire.

**Delivery and readers.** Linux run `20270101T032116.058Z-1654729503`
passed the UI and Linux accessibility suites. Exercise window-only
changes and root order. Verify that an announcement advances the revision
once, keeps every node and can wake an idle host. Post another during
delivery, detach and check expiry. Bound the dormant queue at 64.

In `20270101T035019.415Z-1329317335`, moving focus from A to B and back
to A before the next publication left B as the last reported target.
Keep the final focus per window and preserve intervening speech. Both
Linux suites passed this revision in `20270101T035056.385Z-3783930711`.
Studio run `20270101T035138.435Z-4032197393` passed the full Mac UI suite,
the compact phone and mini Simulator checks and the device build.

Private-bus run `20270101T032604.387Z-2767556251` passed with zero and one
registry subscription. Check direct signals and a late client's first
read, actions, standalone speech, root order, reconnect and removal of the
last scene. The bridge skips the service on unchanged turns. Retained run
`20270101T032604.661Z-567602725` measured 0.330 ms median projection for
120 changed labels. The [physical trace](../frameworks/ui/native-layout-qualification.md#incremental-accessibility-on-the-linux-display)
separates that work from delivery on the application main thread.

Run `collider test wasm-app.linux-x86_64` and `collider build web.host`.
In `20270101T034135.950Z-3299850678`, Chromium and native Swift both
retained the previous snapshot across a single field edit, received
exactly one updated ID, then received an announcement with no node changes
and an empty next publication. The production host built in
`20270101T033540.503Z-3224415554`. Both tasks passed again after the
focus change in `20270101T035113.001Z-2838321075`. Live browser screen reader feedback
remains a [separate check](../platforms/web/web-platform-qualification.md).

Run `collider test windows-host.proton.linux-x86_64`. In
`20270101T033512.705Z-4002985201` a UI Automation client on another
thread read the text field, button and button bounds at 96 and 144 DPI
under Proton. The full lane passed again after the focus change in
`20270101T035151.393Z-881082145`. This exercises the
[Windows snapshot reader](../platforms/windows/windows-vulkan-app-host-plan.md).
Native Windows assistive technology and its control patterns remain
unmeasured. Keep [UIKit element counts and spoken feedback](../platforms/ios/ios-app-host-qualification.md#interaction-and-accessibility)
separate from those checks.

### Product interfaces

Run `collider build sdk.surface.linux-x86_64` and its Mac counterpart.
Export the `api` and `abi` outputs with `--output`. Each digester loads
the entire product closure from public Swift interfaces with no binary
modules, private interfaces or package interfaces. Count re-export-only
facades through their import records. Check a module's extensions on types
owned by other modules as well as its own root nodes.

The two native targets share the UI layout declarations through BitmeadowUI.
The additional Mac DMA-BUF interface check belongs to UI tests. The
Mac SDK does not export that adapter. The table groups the digester
reports by owner. Names in the table omit the common `Bitmeadow` prefix
except on products and the unprefixed GPU modules.

| Client and targets | Public modules and uses |
| --- | --- |
| BitmeadowFoundation, both | Geometry and Diagnostics supply headless values and logging. Native descriptor redirection borrows its destination. Browser code installs a receiver. |
| Bitmeadow, both | App, UI, Animation, Graphics, Composition and Input supply scene construction, controls, automatic layout, curves, colors, paint, view effects and physical keys. Geometry and Diagnostics are shared with the foundation product. |
| Bitmeadow text, both | Typography, TextEditing and TextMetrics supply attributed text, fonts, selection, secure editing, glyph and caret geometry. |
| Bitmeadow host values, both | Presentation and Windowing carry output and surface geometry. Rendering exposes the asynchronous wake sink. Host installation and retained layer operations stay inside the package. |
| Bitmeadow external images | DmaBuf on Linux and Metal on Mac extend the same view. Check availability before allocation and preserve ownership on failed presentation. |
| BitmeadowDesktop, Linux | ApplicationEvents, WindowClientContracts, WindowClientHost and WindowClientWayland add input, host configuration, capability discovery and surface handles. The client converts a logical region to pixels and exercises pasteboard shutdown. |
| BitmeadowSessionProtocol, Linux | Config and SessionMessages carry configuration projections, readiness and policy messages. SessionProtocol supplies the endpoints. Check inherited, absent and invalid descriptors. |
| BitmeadowGPU | GPUCore, GPUMath and GPUProfile on both hosts. GPUMetal on Mac. Shader source and libraries belong to the client. |

The audit removed the unused synchronous pasteboard protocol and its
module. Use `PasteboardAdapter` and await transfers through `Pasteboard`.
Unconnected window lifecycle, topology provider, synchronization token
and upload declarations had no callers. Window and popup events come
from the desktop host. Input routing, graphics registration, context
allocation, implicit actions, resizing and clipping implementation are
package operations. Compare every public symbol identity in both native
reports. The shared Bitmeadow modules differed only in the extensions
on `ExternalImageView` and their native types. Review configuration
extensions on Swift arrays with the Linux session API.

The ten Chromium comparisons ran in an isolated local cache with the
native Swift 6.4.3 controls. The nine small executables imported 14
WASI calls each. The returning application imported 17 plus JavaScript
and bridge functions. It returned control, resumed input and discarded
a cancelled fetch. Browser path reads return `.unresolved` without
filesystem access. This diagnostic harness cannot qualify a browser SDK.
Keep the [zero-WASI gate](../platforms/web/web-platform-qualification.md#browser-runtime)
and the separate staged application checks with Web delivery.

## External surface

Build `'framework.*.public.release.linux-x86_64'` on Linux. Use
`macos-arm64` in the pattern
on the Mac. All 19 Linux and 15 Mac interface
checks passed. Preserve the `interface` archives for declaration diffs.
For a compact comparison, sort checked module names by UTF-8 bytes and
hash the concatenation of each name, NUL, its `NAME.swiftinterface` bytes
and NUL with SHA-256. Use the same compiler. Exclude package and private
interfaces from this fingerprint.

| Target | Interface fingerprint |
| --- | --- |
| Linux | `727e47e463a7152c350032aed208c3b0a83414e025132974063bcc0ee1b2af35` |
| macOS | `742e3a5d68fc2b480ce6c09952d3516b6e57d54329b3756d440894cfca64b37c` |

| Product | Re-exported surface at the baseline |
| --- | --- |
| Bitmeadow | BitmeadowApp, BitmeadowDiagnostics, BitmeadowUI, plus BitmeadowDmaBuf on Linux or BitmeadowMetal on macOS |
| BitmeadowFoundation | BitmeadowAppHostProtocols, BitmeadowDiagnostics, BitmeadowTypes |
| BitmeadowEngine | EngineGPU, EngineMath, EngineProfile, plus EngineGPUMetal and EngineShaders with Metal |
| BitmeadowDesktop | Bitmeadow, BitmeadowAppHostProtocols, BitmeadowWindowClientContracts, BitmeadowWindowClientHost |
| BitmeadowSessionProtocol | Own protocol vocabulary. The declared closure also includes BitmeadowConfig, IPCTransport and its C module |

The [SDK manifest](../../collider/internal/sdk/manifest.go) selects the
first three products. The Linux-only products have in-tree client coverage.
Keep their staged distribution evidence open. Public framework checks also
cover dependencies such as BitmeadowConfig and BitmeadowWindowClientWayland.
At the baseline the [Bitmeadow facade](../../sdk/Sources/Bitmeadow/Bitmeadow.swift)
re-exported Diagnostics without declaring it directly. Phase 2 corrected
the declaration. A stable fingerprint
alone gives no assurance about client behavior.

## Graphics independence

During Foundation and portable frame preparation, inspect both the
target graph and executable imports for accidental host, graphics SDK
or driver dependencies. Compare the current native
[Skia builds](../collider/collider-build-qualification.md#graphics-configuration-changes)
and preserve the Wasm consumer. In Phases 5 and 6 verify that window
creation and surface replacement stay with their respective owners.
Use an offscreen target to exercise device work without a window.

### Portable frame and native execution

The Linux graph for `RenderModel`, which holds the planner, contains
eight modules.
The [frame fixture](../../integration-tests/wasm-frame/main.swift)
also links rendering and text metrics. Its [Chromium record](../platforms/web/web-platform-qualification.md#portable-frame-preparation)
checks the exact import surface and the return to Swift after submission.
The [independence tests](../../collider/internal/catalog/independence_test.go)
require changes to the walk to reach the model's portable and native
builds and the browser comparison while preserving composition and the
paint control.
A text metrics change reaches the frame comparison. Text service and
DMA-BUF edits leave it reusable. The Linux layout and import files stay out
of the Android source package and its build key.

The public `Bitmeadow` facade continues to supply font descriptors, layout,
text runs and line geometry on Linux and macOS. The
[external authoring client](../../integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift)
constructs a layout with the caller's text system. Preserve these source signatures and the
re-exports. Recheck binary identity in frameworks Phase 6. The planner,
paint production, renderer protocols and native layout stay package-only.

The former UI shader case took an arbitrary integer with no supported
way for an application to acquire and retain the owning program.
No external fixture registered SkSL. Remove that case and handle from
the public surface and keep source registration and lifetime inside
the package. Reopen specialist source interop with a consumer that
exercises registration, backend availability, failure and last use.
Keep the explicit Metal and DMA-BUF image exchange fixtures.

The release check on Linux ran 21 lanes including all nine Chromium
comparisons, UI, external authoring, color, planning, rendering and the
Wayland and render server paths. The dedicated Vulkan lanes passed two
loader, 30 software device, 16 DRM renderer and 41 host tests on the
virtual test seat using render node 128 for hardware. Check the
[presentation failures](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases)
independently of callback pacing. The Apple GPU, host, renderer, planner,
render model and UI selection passed on the Mac Studio with Xcode 27.3.
These checks establish offscreen pixels, last-reader release and virtual
display behavior. They add no physical display or Android device evidence.
At `3de52d4e` all 13 [hosted jobs](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49359702360)
passed, including the Linux and Mac tests, Android build, all three
sanitizers and the Wayland benchmark.

#### Frame comparison

Use the same release test caller as `FrameSamplingTests`. Build 64
external layers of 200 by 200 logical points at x positions 18 points
apart, cycling through 16 surface IDs. Project at scale two onto 2000
by 1600 pixels. Time `PresentationWalk.buildFramePlan` with a continuous
clock and consume operation, contribution and resource counts. Discard
one warm batch. Each entry gives the median and range of seven batches
of 512 walks, in microseconds per walk, on the Linux workstation with
browser video and desktop activity. Collider ran the temporary probes
sequentially without competing builds.

| Revision | Median | Range | Capacities for operations, appearances, textures and surfaces |
| --- | ---: | ---: | --- |
| Phase 1 `6ed5556a` | 156.86 | 155.42–163.68 | 56, 64, 16, 31 |
| Before the move `fe94c976` | 157.43 | 154.89–169.16 | 56, 64, 17, 31 |
| Extracted planner | 165.59 | 160.32–167.73 | 56, 64, 16, 31 |

Every frame produced 56 operations, 56 appearances, 16 references and
16 sampled surfaces. The median rose 8.73 µs from Phase 1, within the
preceding cut's spread. The walk and its recursive emission still
compile together. `FrameDriver` in `Renderer` now calls the walk
in `FramePlanning`, since merged into `RenderModel`, and supplies a
clock for telemetry. Both
libraries use `-O`, `-wmo` and library evolution with no explicit
cross-module optimization flag. The probe omits optional telemetry.
Retain the cost check when changing the walk. Array capacity measures
retained storage and gives no count of transient heap allocations.

Repeat the [frame copy benchmark](../graphics/render-benchmarking.md#display-work)
on the RTX 4090.
After three warmups the test times five full repaints followed by five
with a BGRA copy. Measure the host call to `renderWithScanout`. Waiting
for GPU idle and observing the copy receipt occur outside that interval.

| Revision | Plain median | Copy median | Slowest copy |
| --- | ---: | ---: | ---: |
| Phase 1 `6ed5556a` | 97 µs | 157 µs | 2.89 ms |
| Extracted planner | 119 µs | 171 µs | 4.22 ms |

Both runs stayed within the 8.33 ms added cost budget, including the
slower first copy. Five samples cannot establish a tail distribution.
Both used two 3840 by 2160 GBM buffers and one 33,177,600 byte destination
with one mapping per copy. Verify the center pixel, presentation before
copy completion, destination seals and zero outstanding mappings. These
checks cover the explicit buffers and copies, leaving transient allocator
traffic and physical display timing unmeasured.

#### Planner build comparison

Repeat the [build comparison](#build-comparison) with the Linux release
and AddressSanitizer selection and the Mac host and Apple GPU selection.
Use two cold and warm pairs per host at each revision. Keep the extracted
trees on Mac and start with fresh trees on Linux. Both use isolated
compiler and product caches. The table gives medians in seconds. Compare
within each host and keep the [dependency enforcement baseline](#dependency-enforcement-baseline)
separate from the immediate effect of the move.

| Host and revision | Tasks / outputs | Cold critical path | Summed compile | Warm critical path | Store seconds / MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux `fe94c976` | 258 / 559 | 157.6 | 590.4 | 1.6 | 2.7 / 754.6 |
| Linux `3de52d4e` | 266 / 579 | 159.6 | 602.7 | 1.8 | 2.7 / 756.5 |
| Mac `fe94c976` | 79 / 183 | 59.0 | 129.4 | 1.4 | 0.6 / 97.8 |
| Mac `3de52d4e` | 85 / 198 | 56.6 | 131.0 | 1.6 | 0.6 / 98.6 |

Each repeated build reproduced all task keys and output digests. All
eight warm runs executed zero tasks. Linux retained 182 keys, changed
76 and added eight tasks for the planner and DMA-BUF layout in two
configurations. Mac retained 41 keys, changed 38 and added six tasks
for the planner, text metrics and typography. The [edit controls](../collider/collider-build-qualification.md#native-frame-planning)
distinguish ongoing invalidation from the initial module moves.

On Linux the new release planner task took 4.2 seconds in both runs.
The release renderer task fell by 4.4 and 5.2 seconds. Graphics now
compiles the color descriptions and took 1.6 to 2.0 seconds longer.
Both configurations also build the layout module. Summed compile time
varied from 578.4 to 602.3 seconds before and 601.7 to 603.7 after,
including variation in unchanged dependencies. The Linux critical path
rose above the dependency enforcement baseline but stayed below both
[Foundation split](#foundation-split) and Phase 1. On Mac the extra
compiler work left the cold critical path below all three comparisons.
Recheck these costs at the UI split.

## Application lifetime and native layout

Run `AppTests`, `ApplicationUmbrellaTests`, `TextEditingTests`, `UITests` and
`UIEmbedderTests` on both native roles and `MacHostTests`
on macOS. Preserve the existing [public authoring client](../../integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift).
Inspect `collider graph BitmeadowApp --platform linux`. At the start of
Phase 5 its 16 modules included UI, layers, diagnostics, secure storage
and Tracy. The umbrella selected the default host. Application launch
had no owner for the app after the host returned.

Linux `PublicSourceContractTests` compiles that client and executes its
editing and transfer examples.
Both targets preserved the Phase 1 `@main`, `App`, `WindowGroup` and view
overrides. The title still uses the Phase 4 text run. `TextEditorModel`,
`TextSelection`, `TextMovement` and `SecureBytes` moved to BitmeadowTextEditing,
re-exported by BitmeadowUI. Unqualified source through `import Bitmeadow`
continues to work. Update explicit module qualifications and rebuild clients
for the new type identities. The progress drawing and scroll detach
overrides implement existing view hooks. Pasteboard operations retain
their signatures. The [styled view migration](../frameworks/ui/native-layout-plan.md#phase-4--move-bitmeadowui-and-its-consumers-together)
breaks source and binary compatibility. Rebuild clients with flex and
grid styles on `View` and replace flexible spacers with growing views.
Inspect linked clients with
`nm --defined-only` on Linux and `otool -L` on macOS. Expect a single
BitmeadowUI solver and no standalone layout or reference libraries.

The drag provider result, `DragPayload.data` and the `data:` argument of
`DragPayload.init(contentType:data:)` changed from Foundation `Data` to
`[UInt8]`. This breaks existing callers. The portable client now checks
an opaque binary round trip. Compare it with the Wayland transfer fixture.
Removing native file access reduced the linked app from 34 to 32 runtime
imports. Replacing `Data` removed 15 more, including filesystem operations. The Wayland transport already
uses byte arrays.

Keep a weak reference to each of two independently launched apps.
Verify that a repeated start leaves the first app intact, a failure
constructing the second scene releases the first scene and disconnect
callbacks see the application until teardown ends. Exercise reentrant
detach, stale and nested frame delivery, loss of key status during
composition and a retained text client after detach. Reattach a button
and require a fresh accessibility publication before accepting actions.
Check that the next diff reports the removed nodes once.

Compare native subview order, layout membership and the hit target
before and after a reorder. Move a child across column, grid and row
layouts and remove it through the base view. Keep unrelated children
in place. Reject duplicate and cyclic edits before mutating either
tree. Move a document through two window roots and check the old
owners, responder chain, resize and detach.

Run the [same responder replay](../../frameworks/ui/Tests/Support/UITestSupport/ResponderReplay.swift)
in `WindowClientInputIntegrationTests` and `MacHostTests`.
Feed evdev 30 and Mac 0x00 with remapped text, unknown positions with
composed text and the left arrow without text. Verify insertion at the
moved caret, composition cancellation on key loss, focus recovery,
accessibility removal on disconnect and rejection of late input.
The Mac record path runs without creating an AppKit window. Exercise
real Linux application launch and signal teardown using
`LinuxHostPresentationTests` in the virtual-display GPU lane.

Complete an editor paste or cut and retire the adapter in the same
actor turn. Require unchanged text and selection. Hold two consumers
on one remote fetch, shut down the image pipeline and deliver the bytes.
Both must observe shutdown. Keep both contexts of an in-memory app alive
across detach and verify their services no longer accept work.

The [browser host trials](../platforms/web/web-platform-qualification.md#returning-application)
exercise the returning Swift instance, injected events, denial and a late
fetch across scene reuse on one thread. Drawing into a browser texture alone
does not exercise the application or responder chain.

Check [scroll samples](../../frameworks/ui/Tests/UITests/ScrollViewTests.swift)
after attachment reuse, resize, snapshot replacement and changes to
materialized rows. Require monotonic progress. Check the prepared range
before observers see a long scroll. Compare bar, slider and toggle
recordings with complete redraws after changing size, color and placement.

### Editor boundary

The Linux application closure grew from 16 to 17 modules. Editing alone
needs four including geometry. Its 55 tests run without the UI support
fixture. The view suite retained the three secure field tests. The shell
authenticator imports the credential owner directly. An editing change
reaches the UI and Wasm app while preserving text metrics, typography,
Android and the frame control. Moving the erase primitive changed its
source key once. A subsequent UI edit leaves the editor available for reuse.
The Linux release selection passed 752 UI tests and 55 editor tests.
Both native roles loaded the public interfaces and compiled the same
portable authoring client in the staged SDK. The SDK task runs the engine
consumer. UI behavior runs in the separate native suites.

In local Linux release runs with the browser and desktop active, the UI
task executed in 35.69 seconds before the move. The new editing task took
1.06 seconds and UI took 36.51 seconds on the same dependency path.
Their stored outputs totaled 27,044,030 bytes against 26,963,608 before.
Store time was 0.07 seconds in each run. These are incremental task
observations. The [isolated cold comparison](#build-comparison) and
typing latency under sustained input remain unmeasured for this cut.
Selection and edit commands cross the module boundary. Grapheme traversal,
offset conversion and undo still execute inside the editor. Frame sampling
and control recording gained no module calls per element.

## Build comparison

Follow the [isolated trial procedure](../collider/collider-build-qualification.md#measuring-a-build).
Use the [ten Linux lanes](../collider/collider-build-qualification.md#linux-compiler-reproduction)
unchanged. Seed only Skia and libwayland-current products and acquisition
inputs. For macOS select `test.MacHostTests.macos-arm64` and
`'test.apple-gpu.*'`, seeding Skia. Start each pair at the same
checkout path with fresh work and cache directories. Group cold runs
separately from their identical warm repeats in `collider report --trials`.

The Linux host was an i9-13900KF with Swift 6.4.3, Clang 21.1.8,
glibc 2.44 and the RTX 4090. The M2 Ultra ran macOS 27.3 and Xcode 27.3.
Both used local toolchain keys. Keep the differences in `--results`
apart from the [pinned roles](../../collider/roles.json). Release uses
Swift `-O` and C `-Os`, debug `-Onone` and `-O0` with DEBUG. Use the
[configuration definitions](../../collider/internal/framework/resolve.go)
for the sanitizer flags. Trials had separate caches and no other builds
during the paired measurements. The desktop, browser and video remained
active. These ranges are comparison bounds for these hosts and workloads.
Remeasure for idle performance or a different toolchain.

| Two successful pairs per host | Cold critical path, median [range] | Summed execution | Compile actions | Store / transfer MiB per cold run | Warm critical path |
| --- | --- | --- | --- | --- | --- |
| Linux | 184.2 s [179.1–189.3] | 785.6 s [762.3–809.0] | 743.9 s [721.4–766.5] | 1043.6 / 196.4 | 1.7 s [1.6–1.7] |
| Mac | 60.1 s [60.0–60.2] | 133.1 s [133.0–133.2] | 123.2 s [123.2–123.2] | 98.4 / 123.5 | 1.2 s [1.2–1.2] |

Investigate any extra warm execution and cold cost beyond these ranges.
Use counts and bytes before drawing timing conclusions. Two pairs give
no useful tail estimate or hosted runner budget.

- Linux executed 338 tasks, reused two seeded results and hit three
  remote package tasks. The cold plan knew 65 misses and left 273
  waiting. Both repeats executed zero. All 343 cold keys and 702 of
  714 outputs matched. Only 12 editor location archives differed.
- Mac executed 66 tasks and reused one. Both repeats reused all 67.
  Between cold runs 24 keys differed, with 30 changed trees and one
  changed locations output across 143 outputs. Eight library trees
  differed at equal keys. For example, the synchronization tree changed
  the Diagnostics library key. Investigate those bytes before extending
  the Linux reproduction guarantee to Mac. A separate first cold attempt
  failed `compositionWaitsForTheReadyValue` with producer value 2 while
  the test expected 1 behind the gate. Both subsequent cold runs passed.
  Retain this as an intermittent ordering check.
- The debug wire lane executed nine tasks in 2.9 s then reused nine
  in 0.7 s. A separate Linux coverage pass with the runtime, interfaces,
  staged consumer, Android project and selected suites executed 84 of
  272 tasks with 162 local and 26 registry hits. An explicit
  `--fetch-only` restore of `android.project` with `--output` for both
  `android.host:tree` and `android.project:aar` hit all three tasks.
  The copied bytes matched the declared digests `d630aaaafa2b` and
  `6c43af87fa55`. Keep these checks separate from cold timing.

### Post-split build comparison

On `8543223a`, two isolated account caches on each host used the same
trial checkout and the documented seeds. The second pair retained the
checkout's extracted trees. Each warm repeat executed zero tasks. Every
key and output digest matched between cold runs on that host.

| Host | Cold critical path, median [range] | Warm critical path | Executed / total | Outputs |
| --- | --- | --- | --- | --- |
| Linux | 99.7 s [94.6–104.7] | 1.5–1.6 s | 277 / 282 | 619 |
| Mac | 60.3 s [59.8–60.8] | 1.9 s | 96 / 97 | 224 |

Linux finished below both earlier cold ranges. Mac cold time overlapped
both ranges, with the viewport and separate GPU suites now in the
selection. Mac warm planning now resolves 97 tasks against 65 in
[Phase 2](#matched-cache-trials). The additional 0.6–0.7 s on the warm
path included no compiler or test execution. Summed execution grew
to 172.5 s on Mac and 614.6 s on Linux. Keep this additional work
visible separately from elapsed time. These local runs establish
neither a tail estimate nor a hosted runner budget.

### Real compiler edits

Use a clean source between edits and retain the baseline cache. Run
the [invalidation matrix](../collider/collider-build-qualification.md#invalidation-matrix)
with Collider's Go tests. For body and package rows select the wire and
loopback suites and the address wire lane. For public API select
`TypesTests` and the BitmeadowTypes public release check. For the
242-task Linux selection use `runtime.linux-x86_64` and release lanes
`test.SUITE.linux-x86_64` for WaylandClientTests, WaylandServerTests,
UITests, RendererTests and RendererVulkanTests.
Use the Mac pair above and `android.project` separately. Compare with
the original results, including validation keys. Single-run costs below
include shared host load and overlapping independent work. Use them for
attribution only.

| Isolated edit | Planned misses + waiting | Executed / selected | Compiles + program object builds | Library + program links | Other execution | Critical path |
| --- | ---: | ---: | ---: | ---: | --- | ---: |
| Check space for four bytes inside WireBatch.put | 2 + 17 | 13 / 47 | 2 + 0 | 5 + 3 | Three lanes | 3.0 s |
| Add a package function returning 8 in Encoder.swift | 2 + 17 | 19 / 47 | 5 + 3 | 5 + 3 | Three lanes | 29.6 s |
| Add public function returning UInt64.bitWidth in HostContracts.swift | 1 + 7 | 8 / 8 | 2 + 1 | 2 + 1 | Interface check and types lane | 5.7 s |
| Check !isLive after taking the proxy in destroyLocally | 1 + 53 | 29 / 242 | 1 + 0 | 23 + 3 | Runtime and client lane | 15.5 s |
| Check evdevTable.count below Int.max before lookup in Event.swift | 1 + 63 | 37 / 242 | 1 + 3 | 28 + 3 | Runtime and UI lane | 145.2 s |
| Trap on missing workingColorSpace in Graphite.cpp | 1 + 68 | 37 / 242 | 1 + 0 | 27 + 5 | Runtime, UI and both renderer lanes | 9.4 s |
| Check nonnegative dimensions in AndroidRenderEngine.frame | 0 + 0 | 0 / 242 | 0 + 0 | 0 + 0 | None on Linux | — |
| Change the subsystem string in logDmaBufImportFailure | 1 + 45 | 28 / 242 | 1 + 3 | 19 + 3 | Runtime and Vulkan lane | 12.8 s |
| Check presentationEntryPoints.count below Int.max in VkRequirements.contract | 1 + 45 | 28 / 242 | 1 + 3 | 19 + 3 | Runtime and Vulkan lane | 13.1 s |
| Check labels.count below Int.max on a MetalDevice label cache miss | 1 + 4 | 4 / 67 | 1 + 0 | 1 + 1 | Combined Apple GPU lane | 5.6 s |

All remaining tasks were reused. Restoring the wire and Linux selections
executed zero tasks. The body edit changed objects and locations only
on the wire compiles. Package and public edits changed module and
interface bytes. The evdev, DMA-BUF and shared Vulkan edits left the
interface archive unchanged but changed the binary module. All three
rebuilt program objects even though the resulting program objects were
unchanged. Use measured slot digests before assuming private edits
preserve all client inputs.

- Dispatch relinked both shell and compositor while the server tests
  stayed cached. Follow `BitmeadowCompositor → RenderServerRuntime → Bitmeadow → LinuxHost → WaylandClientDispatch`.
  Break that path in
  Phase 2 and keep a positive client check.
- The UI edit reaches both desktop compiles, Android and both SDK slices
  as source inputs. The Graphite edit also reaches both SDK Skia
  producers. The shared Skia unit caused even the UI lane to rerun.
  The Metal edit left desktop renderer compilation and its test binary
  intact. `test.apple-gpu` reran both suites. The [GPU split](#gpu-product-and-viewport) separated their keys.
- The Android surface, Linux DMA-BUF and shared Vulkan edits each planned
  one miss and one waiter, rebuilt both host and AAR, changed both
  outputs and reused Skia. The runs took 250.9, 83.4 and 85.0 s
  respectively. The shared capability is the positive control.
  Phase 6 removed the Linux diagnostic from Android. The catalog
  independence test now checks both the host and package against
  Linux-only edits while preserving shared Vulkan coverage. These are real cross-build and packaging checks.
  Device lifecycle and presentation remain unmeasured.

### Historical attribution

Compare the same report's release keys by task name on either side of
each change. Include newly selected tasks, count removed tasks separately.
For hosted results join `results.jsonl.gz` across the jobs of one run,
counting a producer's execution once even when another job hits it.

| Change | Maximum affected set | Observed work |
| --- | --- | --- |
| Compiler reproduction `05c712fe → fdab40f8`, then mount policy `fdab40f8 → a1d72bd2` | 1,283 of 1,285 each | Recipe comparisons only. The [earlier trials](../collider/collider-build-qualification.md) own measured savings |
| Swift server `2e0e6a90 → aad996b1` | 383 of 1,298 including four additions. Four WaylandServerC tasks disappeared | [Cutover run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49046798637) executed 365 successfully, hit 13 in the set and 763 outside. The Wayland benchmark failed. SHM and three device lanes had no result |
| Presentation `931aca07 → 6ed5556a` | 414 of 1,298 with no catalog change | [Last source run](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49170195505) at `cb4f4962` executed 326, hit 84 in the set and 883 outside. Four affected device lanes were absent. The remaining changes were documentation |

All observed executions fell inside their respective predictions.
The cutover included Wayland recipes and native inputs. Neither Android
nor macOS was in that prediction. Presentation reached both Android tasks
and 24 Mac executions. The intervals exclude the intervening server
follow-ups and session test recipe changes. A hit can reflect unchanged
producer bytes or prior publication. The hosted selections do not give
a controlled clean-build time comparison.

## Swift optimization across modules

Record the caller, callee and owning modules before and after the change.
Capture the effective release flags for both sides, including whole-module
optimization, library evolution and cross-module optimization. Hold the
target, toolchain, hardware, workload and flags fixed across the pair.
Compare any compiler policy change separately. The [framework ABI policy](../frameworks/native-framework-architecture.md#abi-and-performance-policy)
owns the comparison with the `sdk` configuration.

Exercise the changed call through its [runtime consumer](#runtime-witnesses).
Keep the benchmark caller on the same side of the boundary as production.
Verify equivalent results, then measure the work per operation and its
effect on the consumer. For example, compare layout or command encoding
CPU time alongside [frame timing](../graphics/render-benchmarking.md).
Record the sample count, variation and change against the workload's budget.

If cost rises beyond measured variation, use a profile and optimized
compiler output to check for lost inlining or specialization, new dispatch,
copies or allocations. Remeasure after correcting the cause. Require a
measured benefit and [public surface review](#external-surface) for any
new public `@inlinable` or `@frozen` commitment. Recheck the
[invalidation matrix](../collider/collider-build-qualification.md#invalidation-matrix)
when clients consume a serialized body or layout.

## Runtime witnesses

Keep the [process graph](bitmeadow-runtime-architecture.md#runtime-graph),
[resource rules](bitmeadow-runtime-architecture.md#resource-lifetime) and
[presentation contract](bitmeadow-runtime-architecture.md#rendering-and-presentation)
as the authority. These are the paths to repeat when moving an owner.
An installed application host takes precedence over the facade default.

| Consumer and selection | Mutable owner, handoff and completion | Recovery and observable check |
| --- | --- | --- |
| Headless `nucomp session` | SessionCommand parses arguments. The Linux supervisor owns the session configuration, subprocesses and cgroup. It waits for compositor readiness before starting one shell. Status and the control socket expose progress | Revoke control, stop applications and children, then buses. Exercise failed readiness and child exit in the [session harness](bitmeadow-runtime-architecture.md#the-harness). The command-line closure alone does not include the processes it spawns |
| Linux App.main | Main-actor LinuxHost translates events and drives the client loop. WindowClientRender owns up to three GBM buffers per surface including retiring slots. Vulkan imports each for Graphite. Commit buffer, damage, coverage, color, synchronization and callback together | Require compatible DMA-BUF feedback. Prefer explicit syncobj and otherwise transfer reservation fences. Wake on release. Cancel callbacks on teardown and destroy proxies before disconnect. Check input, exact pixels and destruction mid-frame |
| Shell panel | ShellRuntime builds a separate UI client. The UI actor owns views and layout. The shell's Wayland connection owns its layer surface, configure serials, callbacks and presentation. Session and configuration updates enter through their clients | Acknowledge configure before drawing, handle resize or unmap, release buffers through the same client path. Check panel recreation, focus and shell exit without granting compositor access. Callback backlog under churn remains open |
| Compositor client frame | The Linux server loop dispatches Swift Wayland and freezes accepted commits. Output bindings own damage and results. The renderer owns imports, staging and GPU serials. DRM owns accepted plane state and flip completion. Direct scanout skips drawing | Reject a plane proposal into composition. Preserve damage on failed presentation. Release each attachment after its last import, copy or scanout reader. Check stale generations, unchanged callbacks, independent outputs and presentation failures |
| macOS App.main | AppKit handles input on the main actor. A Metal display link delivers drawables and timing on the render thread. MetalLayerPresenter holds one acquired drawable, at most two frames in flight and a three-drawable layer. Metal and Graphite submit before presentation | Skip invisible or zero-size targets. Retry unavailable drawables. Live resize revokes old geometry and requests a new frame asynchronously. Stop the display link and retire queued completions on close. Check input, timing and presentation mapping separately from offscreen pixels |
| Android application | The installed host enters through JNI. Locked weak identities guard callback lookup. The owning thread handles Choreographer ticks. AndroidRenderEngine holds a generation and acquires a native window reference. Vulkan qualifies its surface and configures a swapchain | Reject a missing provider or device. Reconfigure on generation change and propagate presenter failure. Drop stale callbacks, unregister the host and release the native window on destruction. Recheck resize, replacement and late ticks on a device |
| Offscreen Vulkan or Metal | The fixture supplies extent and target. The render owner selects headless Vulkan requirements or a Metal texture and submits Graphite work without a display. Copies retain the selected frame through completion | Reject missing device requirements. Check exact pixels, copy ownership, failed submissions and teardown in the presentation fixtures. Do not infer display timing from readback |
| Closest viewport fixture | GPUMetal owns device, command queue, residency and three rotating frame slots. Wait for the old slot's timeline value before reuse. Metal external-image tests exercise a producer and compositor sharing a texture and event | Fail unavailable Metal support. Wait for ready before sampling and signal release after the final reader. Drain submissions before destroying resources. The offscreen viewport now uses a real BitmeadowGPU texture. Qualify interactive presentation separately |

Track the remaining shared state through its owning contract.

- [Wayland resource ownership](../desktop/wayland/swift-wayland-architecture.md#resource-and-handler-ownership)
  covers connection-local IDs, foreign listener contexts and destructor
  ordering. The server owns per-client limits, queued rights and failure
  cleanup. The SHM worker isolates untrusted reads. The charged snapshot
  lease lasts through the upload. Repeat [limit peaks and disconnects](../desktop/wayland/wayland-server-qualification.md#service-under-load)
  before changing queue or worker ownership.
- The [application owner](../frameworks/application-framework-architecture.md#ownership)
  holds scenes, input routing and callbacks. Retained layers feed the
  render model. A render snapshot retains the service that releases it.
  Keep native text, Skia and GPU handles alive through their last reader.
  A failed recording invalidates the affected accumulator. Observe
  per-binding acknowledgement and completion after cancellation.
- [Session and configuration](bitmeadow-runtime-architecture.md#session-and-configuration)
  separates supervisor, service state and UI projections. Check reconnect,
  cancellation, descriptor close and shutdown from the client. Queue
  limits for service subscriptions, resource caches, callbacks and pending
  native work still need pressure measurements in the
  [route inventory](../desktop/desktop-handoff-qualification.md#current-routes-and-waits).
  Preserve the current executors until those measurements exist.

### Native platforms and bindings

System Phase 6 moved native hosts into `platforms` and native bindings
into `bindings`. Keep the Tracy checkout pinned at its existing gitlink.
Compare [Vulkan regeneration and ABI](../graphics/swift-vulkan-qualification.md#registry-and-abi)
and run Wayland generation. Both outputs matched after relocation.
Check the host paths with `collider graph` and the direct-import and
link checks. The catalog rejects a host reaching a graphics API directly
and preserves the Android build for changes to Linux DMA-BUF imports.

- Linux passed Vulkan and renderer tests, headless rendering, host
  integration and 13 accessibility tests. The RTX 4090 virtual-display
  lane passed 16 compositor and 41 application tests while the desktop
  and browser remained active. Check failed imports, buffer release,
  callback teardown, settled motion and stale accessibility actions.
- The Mac peer passed the host, Apple GPU and staged consumer checks.
  Offscreen pixels and allocations are independent of AppKit window
  behavior. The staged Linux SDK consumer also built and ran.
- The Android arm64 host compiled the generated surface call and passed
  Gradle packaging. Four portable lifecycle tests passed on Linux. Repeat
  surface replacement and late callbacks on Android hardware separately.

### Assumptions to remove

| Evidence inside the current boundary | Owner and system phase | Behavior to retain |
| --- | --- | --- |
| BitmeadowDiagnostics via Foundation, and client host through the server umbrella | Catalog and consumers, 2. Separate remaining compositor policy imports in 7 | A missing direct edge fails on its active target. Client dispatch edits preserve server builds |
| Native display policy, shell client and session dependencies reach into broad UI or host modules | Compositor in 7, shell and services in 8 | Check a failed display transaction, panel teardown and session restart independently |

### Device observations

Use the [test seat](bitmeadow-runtime-architecture.md#devices-and-seats).
The runtime archive matched the [physical and virtual presentation record](../desktop/compositor/compositor-hardware-qualification.md#presentation-checks-on-2026-12-13)
at `b99cb179827b`. Carry forward its 59 virtual and six physical passes
and its open hardware cases. No new physical takeover was needed.

For Linux run `collider test session-kms.linux-x86_64 --filter
eachOutputRunsItsModeAndPacesToItsRefresh --repeat 2`. In a disposable
test harness, sample ContinuousClock immediately before creating the
supervisor child and on return from the first `shellReady` wait. At that
point read `VmRSS` and the complete `maps` to EOF for each session leaf.
Count distinct absolute paths with executable mappings, including the
program and any mapped driver files. The sample includes readiness
polling, two virtual outputs and normal desktop and video load. The
probe changed only the runner. Both timing checks passed.

| Process | RSS in KiB, runs 1 and 2 | Executable paths in each run |
| --- | --- | ---: |
| Supervisor | 32,628 and 32,828 | 53 |
| Compositor | 315,352 and 315,292 | 186 |
| Shell | 285,452 and 285,364 | 161 |

Readiness took 1.053 and 1.055 s. Both compositor and shell mapped
LinuxHost, BitmeadowUI, WaylandClientDispatch, Skia, Vulkan renderer
and both system Wayland libraries. Only the compositor mapped the Swift
Wayland server. A mapped library does not identify the protocol
implementation in use. The RTX 4090 DRM lane passed
`gpuDRM_aKeyStrokeReachesTheFirstResponder`,
`gpuDRM_anAppWindowsPixelsReadBackFromItsOutput` and
`gpuDRM_releasingTheDesktopMidFrameReleasesItsGraph`.

On the M2 Ultra, sample the first click translation test in a fresh
MacHostTests process. Read start time via `PROC_PIDTBSDINFO`,
peak RSS via `getrusage` and images via dyld. Two filtered invocations
gave 1.093 and 0.022 s to test entry, 10,551,296 and 10,534,912 bytes
peak RSS and 469 images each, including the Mac host, UI, Skia and Metal
renderer. Treat the large startup spread as unresolved runner variation.
These samples establish neither Mac application startup nor Android memory
or first-frame timing. Repeat on application fixtures before judging those
hosts. Keep the [native render workloads](../graphics/native-render-qualification.md)
and the [server client matrix](../desktop/wayland/wayland-server-qualification.md#client-matrix)
for changes that affect delivery or interoperability.

### Post-split process observations

The two-output virtual test on the RTX 4090 passed four times. The
first pair reached shell readiness in 1.053 and 0.990 s. After correcting
the temporary probe to handle spaces before mapped paths, the second
pair took 1.234 and 1.417 s. Read the process maps after readiness.
The compositor loaded server dispatch and the shell loaded client
dispatch and UI. Both loaded the Vulkan renderer.

| Process | RSS in KiB, second pair | Executable paths |
| --- | --- | ---: |
| Supervisor | 36,116 and 36,240 | 51 |
| Compositor | 311,380 and 311,440 | 179 |
| Shell | 285,464 and 285,492 | 172 |

Two Mac click translations reached test entry in 0.236 and 0.143 s,
with peak RSS 11,649,024 and 11,567,104 bytes and 482 images each.
Both passed. These are test process measurements. Compare the
[earlier observations](#device-observations) before inferring changes
in application launch. Supervisor RSS and Mac image count increased.
Readiness varied across the pairs. Keep those observations open for
matched controls under the same background load.

On the same workstation, run `20261215T062030.158Z-4007789466`
repeated the [frame walk](#portable-frame-and-native-execution) with
seven batches of 512 after warmup. Each batch consumed 73,728 operations,
appearances, references and sampled surfaces combined. The median was
163.94 µs per frame (163.63–164.21), inside the extracted planner's
range and 7.08 µs above the Phase 1 median. Run
`20261215T061816.519Z-1593030011` passed the release headless benchmark's
structural checks. Run `20261215T062043.322Z-631667257` passed key delivery,
application readback, mid-frame teardown and 4K copy checks on virtual
outputs with the RTX 4090. These observations include normal desktop
activity. They establish neither an idle baseline nor physical scanout.

## Phase 2 graph

Compare `collider graph BitmeadowCompositor --json` with the baseline and
repeat for each client and the Android deployment root. The current
release catalog gives the following declared closures including the
root.

| Target | Root | Baseline | Corrected |
| --- | --- | ---: | ---: |
| Linux | BitmeadowCompositor | 88 | 63 |
| Linux | BitmeadowShell | 75 | 70 |
| Linux | Bitmeadow | 60 | 49 |
| Linux | BitmeadowDesktop | 61 | 50 |
| macOS | Bitmeadow | 24 | 23 |
| Android | AndroidDeployment | 32 | 22 |

The Linux compositor has no path to Bitmeadow, BitmeadowUI or
WaylandClientDispatch. The shell retains its client path. At the Phase 2 baseline
the compositor also reached drawing through CompositorServer.
[Phase 7](#compositor-isolation) removed that edge. The Linux SDK no longer includes the theme asset reader's
collections dependency.

At `98df5852` both roles reproduced the six corrected counts and the
same catalog SHA-256,
`4d9981a3d121fa410263c8820f5259ea8fec5d91086989f33837227cda5d7738`.
The [link-only fixture](../../collider/internal/framework/public_test.go)
gives a facade a linked adapter with an indirect public provider.
The editor, compiler and public interface check must exclude that path.
Keep the base module reached independently by an import and retain the
adapter's full link closure. Run this control on both target graphs
before moving a contract out of a facade.

The Linux runtime, public interfaces, external SDK consumers, Wayland
release and address sanitizer lanes, renderer, UI and Linux host tests
passed. The GPU checks covered first responder delivery, pixel readback
and mid-frame teardown. Two virtual KMS refresh checks passed. The Mac
host, Apple GPU, interface and SDK consumer checks passed. Android built
the host, checked imports including generated JNI sources and verified
the project. Device lifecycle execution remains open.

The [first protected build](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49177913945)
verified Android, both Mac product jobs, the Linux sanitizers and
benchmark. A [publication failure](../collider/collider-build-qualification.md#hosted-publication-burst)
blocked the Linux tests and runtime. The [successful follow-up](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49180806204)
verified the complete plan, recovered those two jobs and rebuilt the
affected Mac links. The jobs that had no work reused attested products.

[Catalog fixtures](../../collider/internal/catalog/independence_test.go)
trace body edits through consumed output slots, holding interfaces and
binary modules stable. The shared Vulkan case reaches Android and Linux.
A public contract change also reaches the two desktop UI compiles.
These bounds supplement real compiler edits. They do not establish
reproducibility, hosted scheduling or device coverage.

### Real client and control edits

On `fdd0640f` with the same Linux toolchains and render node as Phase 1,
select the runtime and the Wayland client, Wayland server, UI, renderer,
Vulkan renderer, render server runtime and Linux host integration suites.
Change one file at a time in a separate checkout. Use the corresponding
[Phase 1 edits](#real-compiler-edits). Compare `--results` by task,
including the exact key and each output digest.

- The client dispatch edit executed 19 of 255 tasks. Only dispatch
  recompiled. The shell and client libraries and fixtures relinked.
  WaylandClientTests and LinuxHostIntegrationTests ran. All
  compositor, render server and Wayland server keys stayed fixed. The
  compositor executable retained key prefix `efb3fa069d9f`. Restoring
  the source reused all 255 tasks.
- The public BitmeadowTypes edit added the Bitmeadow public check and SDK
  consumer to the selection. It executed 119 of 259 tasks, including
  BitmeadowUI, Renderer and CompositorServer compilation
  and the staged SDK consumer.
- The native Graphite edit executed 36 of 255 tasks. The bridge rebuilt,
  Skia relinked and the UI, renderer, Vulkan renderer, render server
  runtime and host integration suites ran.

### Matched cache trials

Repeat the [build comparison](#build-comparison) on `fdd0640f` with
the original seeds, background desktop load and two independent caches
per host. The Linux selection contracted from 343 to 232 tasks. Both
cold builds executed 227, reused two seeds and fetched three package
hits. All 232 keys and 565 output digests matched. Both warm runs
executed nothing. The median critical path fell from 184.2 to 151.4 s
(range 150.4–152.4). Summed execution was 569.1 s and compile actions
543.5 s. Warm critical paths were 1.4 and 1.5 s.

The two Mac trials each executed 64 tasks and reused one seed. The
65 tasks were warm on both repeats. Eight library trees differed at
equal keys and 23 downstream keys changed. The BitmeadowTypes and
TracyBridge Mach-O files differed in the object modification times
in their debug maps, their UUIDs and signature blocks. The timestamp
difference tracked the interval between object extractions.

With Apple's `-reproducible` on Collider Mac links, two fresh caches
gave the same 65 keys and 169 of 170 output digests. Every library and
program tree matched. Only the EngineShaders editor location archive
differed. Its five changed bytes fall in the source timestamp of the
generated resource accessor. They decode to the two compilation times.
Cold critical paths were 60.4 and 60.2 s. Warm repeats
reused all 65 tasks in 1.2 and 1.3 s. The catalog comparison changed
74 Mac link and consumer keys in each configuration. No compile,
Android host or Linux product key changed. This comparison holds the
checkout path constant. Keep editor relocation and other checkout
paths separate from this result. A [fixed accessor timestamp](../collider/collider-build-qualification.md#phase-5-scheduling-trials)
subsequently reproduced every location archive as well.

The [indexed checkout trials](../collider/collider-build-qualification.md#phase-5-scheduling-trials)
at `9dd10890` removed location archives from shared products. Both
cold pairs reproduced every remaining output. Use 232 Linux tasks
and 494 outputs, and 65 Mac tasks and 148 outputs, for subsequent
comparisons of these selections. The respective median critical paths
were 150.2 and 59.2 seconds. Keep the new debug selections separate.
Verify editor navigation from the consumer checkout on both hosts.

### Dependency enforcement baseline

At `ee793eb9` repeat the [indexed selections](../collider/collider-build-qualification.md#phase-5-scheduling-trials)
on the [same two hosts](#build-comparison) with the same seeds and desktop
load. Use two independent compiler and product caches at the same path
on each host. Keep the checkout's extracted trees. This measures a fresh
compile against those inputs. Measure a fresh checkout and remote transfer
separately. Each time below is a median in seconds with the observed
range. Store counts bytes written by executed tasks per cold run.

| Selection | Tasks / outputs | Cold critical path | Summed compile | Warm critical path | Store MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux release and AddressSanitizer | 232 / 494 | 150.5 (150.4–150.7) | 545.6 (545.5–545.6) | 1.9 (1.5–2.2) | 753.7 |
| Mac host and Apple GPU | 65 / 148 | 59.2 (59.1–59.3) | 122.5 (122.4–122.6) | 1.3 (1.3–1.3) | 96.6 |
| Linux Wayland server debug | 21 / 45 | 30.8 (30.8–30.8) | 30.7 (30.6–30.7) | 0.6 (0.6–0.6) | 76.3 |
| Mac host debug | 46 / 107 | 33.0 (32.9–33.1) | 51.5 (51.4–51.6) | 1.3 (1.2–1.3) | 92.3 |

Both Linux release and sanitizer plans identified 48 misses and 179
tasks awaiting inputs. The builds executed those 227, reused two seeds
and fetched three package results. Both Mac plans identified ten misses
and 54 waiting tasks. Both builds executed 64 and reused Skia. Debug
executed 21 Linux and 45 Mac tasks. All four pairs reproduced every
key and output. All eight warm runs executed nothing. Remote lookup
and verification of swift-collections accounted for the 2.2s warm path.

Before [assembly moved](../collider/collider-build-qualification.md#runtime-assembly),
two pairs at `98df5852` gave release critical paths of 149.6–154.7s
on Linux and 59.3–59.4s on Mac. The recipe change reached 230 Linux
and 64 Mac release selection keys and 21 Linux and 45 Mac debug keys.
Every output digest stayed fixed. Both hosts reproduced catalog SHA-256
`1525c7bea1d0d5c88fec4d7bb7cd6bbf688affab71b9c6599a32b250420effc1`.
Module declarations, paths and task prerequisites stayed fixed. Only
assembly and the Tracy receiver changed groups.

For the first Foundation comparison select the release Foundation
public check, the staged SDK consumer, TypesTests,
DiagnosticsTests and UITests. Add MacHostTests
on Mac and WindowClientInputIntegrationTests and
LinuxHostIntegrationTests on Linux. At `ee793eb9` the 205 Linux
and 76 Mac tasks passed. Both consumers were local hits. With just the
respective Skia and SDK prerequisites seeded in fresh stores, each
consumer executed and repeated its local key and pass record. Native
toolchain differences preclude comparison with hosted keys.

For each move predict the changed tasks, then compare actual keys,
outputs and validation against these selections. Investigate any
unexpected execution, byte growth or cost outside the ranges. Separate
the initial recipe or path change from a subsequent edit to the moved
implementation. Two pairs cannot establish a tail or a throughput win.

### Foundation split

At `a52ee2a5` both SDK consumers, 27 Linux and 21 Mac public interface
checks passed. The external clients named graphics and timing through
`Bitmeadow`, passed Foundation geometry into a UI signature and supplied
desktop input and a render wake sink through `BitmeadowDesktop`.
Linux also passed the headless GPU and Android host checks. All 13
[hosted jobs](https://github.com/bitmeadowhq/bitmeadow/actions/runs/49231934170)
passed, including all three sanitizers and the Wayland benchmark.
Relative to `91c32108`, the full plan retained 581 task keys, changed
663, added 143 and removed 40. The final 1,387 keys scheduled no jobs.

Repeat the [build comparison](#build-comparison) at `07357b70` and
`a52ee2a5` on both hosts. Use the same checkout path across revisions,
seeding only acquisition inputs, Skia and the Linux libwayland fixture.
Each cold run started with fresh compiler, result and extracted trees.
The earlier dependency enforcement trials retained extracted trees.
Keep ordinary desktop activity, including the browser, in the sample.
The table gives medians in seconds across two successful pairs per row.

| Host and revision | Tasks / outputs | Cold critical path | Summed compile | Summed test | Warm critical path | Store MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Linux before | 248 / 534 | 159.1 | 579.3 | 5.5 | 2.0 | 754.6 |
| Linux after | 258 / 559 | 161.8 | 614.7 | 4.9 | 1.7 | 752.9 |
| Mac before | 71 / 163 | 61.2 | 124.1 | 1.7 | 1.7 | 96.9 |
| Mac after | 79 / 183 | 59.9 | 127.3 | 2.6 | 1.6 | 96.8 |

All pairs reproduced all keys and output digests. Warm repeats executed
zero tasks. Linux retained 174 keys, changed 60 and exchanged 14 tasks
for 24. Mac retained 37, changed 30 and exchanged four for twelve.
The Linux workload no longer brings in Foundation or physical keys.
SourceKit navigation passed three race-enabled trials on each host.

The changed set of compile actions accounts for 4.3 seconds of extra
summed work on Linux and 2.5 on Mac. Linux also spent more time on
common actions including the compositor Wayland tests, Graphite bridge
and SystemPackage. The Linux critical path stayed below Phase 1 and
rose 2.7 seconds over the preceding revision. The Mac critical path
stayed near Phase 1. Recheck these costs before adding more module
boundaries. The two samples cannot establish throughput or tail latency.

Exclude the second and fourth Linux split runs from timing. Concurrent
Windows builds raised the one-minute load above 26 in each. Both produced
the same outputs as runs one and three. The first cold Mac attempt at
`07357b70` repeated the [baseline](#build-comparison) Metal gate failure
with producer value 2 before the expected release. Both fresh baseline
repeats and both split runs passed without changing the assertion.
Investigate queue ordering if the failure recurs on the split revision.

### Physical key isolation

Compile the [portable client](../../integration-tests/public-source-contracts/Sources/PortableAuthoringClient/PortableAuthoringClient.swift)
with only `import Bitmeadow` and a public signature naming `PhysicalKey`.
A UI type alias alone required the defining module in the client's
imports. Swift rejected a scoped re-export in the printed interface.
BitmeadowUI therefore re-exports the small BitmeadowInput vocabulary.
Keep native numbers out of that module. Exercise evdev and Mac virtual
keys through their adapters, including unknown codes, composed text,
modifiers and the digit row in a text field.

Both release selections passed with the BitmeadowInput and BitmeadowUI
interface checks and the Linux portable client. Adding a precondition
that the evdev table count fits below `Int.max` inside the translator
executed 20 of 210 Linux tasks. Only the Wayland client framework
recompiled, along with four fixture and test object builds. Both Linux
input lanes and the source SDK consumer reran. Portable input and UI
stayed cached. All 80 Mac keys matched. Removing the probe reused every
task on both hosts. Keep the [two adapter edits](../../collider/internal/catalog/independence_test.go)
in the catalog regression checks.

### Compositor isolation

At `f9bd21b5` the Linux closure of `CompositorServer` dropped
from 20 modules to nine. Inspect it with
`collider graph CompositorServer --platform linux`. Inspect
`CompositorXwayland`, `CompositorInput` and
`CompositorDisplayPlanning` separately. The first two have no
Wayland server dependency. The third has no native dependency.

Run `collider test 'BitmeadowCompositor*Tests.linux-x86_64' 'RenderServerRuntimeTests.linux-x86_64'`,
the [independent client checks](../desktop/wayland/wayland-server-qualification.md)
and the [presentation checks](../desktop/compositor/compositor-hardware-qualification.md#presentation-checks-on-2026-12-14).
Run `20261215T003137.762Z-3845043680` passed the focused suites,
including stale X11 pairings, rejected window requests, disconnect
during configure, capture removal, output generation and libwayland
negotiation. Track physical retirement separately from protocol results.

### Shell and session isolation

Run `collider graph ShellServices --platform linux` and inspect
`CompositorPolicy`, `ControlProtocol` and
`BitmeadowSessionMessages` on the same target. Shell services must not
reach UI. Policy and message definitions must not reach IPC transport.
Run the [install checks](../collider/collider-build-qualification.md#independence-fixtures)
and compare `collider plan runtime.linux-x86_64 shell.runtime.linux-x86_64`
with the resolved archive keys after editing one owner.

Use the Linux session, shell, configuration, control, public source,
Wayland and host integration suites. Verify that a wrong-role
configuration subscription and an unauthorized mutation fail. Deliver
a delayed battery update after replacing the connection and check that
the current reading survives. Exercise fresh lock coverage after
replacement and exactly one capture release across terminal events.

Use `collider test session-kms.linux-x86_64 --filter SessionEnvironmentTests --filter SessionSupervisionTests`
on the virtual seat. The alternate shell fixture subscribes to
configuration, accepts the private channels and reports readiness
without drawing. Require the native shell to stay absent while an
ordinary Bitmeadow application maps and draws. Repeat with a missing
selection and require native recovery. Kill a running shell and require
the clients and their application units to survive.

On December 14, 2026, run `20261215T034035.661Z-788626193` passed
20 focused Linux lanes including the external source consumer. Run
`20261215T034057.877Z-4211514569` passed the staged Linux SDK consumer.
The RTX 4090 ran 57 GPU and DRM tests successfully in
`20261215T033114.674Z-2810483792`. The virtual seat in that run passed
lock coverage through output removal and shell restart. A drag skipped
two refreshes and an output transition counted 63 fast frames against
a minimum of 66. Both passed with unchanged thresholds alongside the
selection, application and recovery cases in the 11-test run
`20261215T034130.147Z-3171776554`. It reused the session prefix
`4c731177a5d8` while rebuilding the shell prefix `a7a938a5a862`.

A full rerun exposed a shutdown stall after a denied document portal
mount. The compositor released DRM before the supervisor stalled while
an empty `doc` directory remained. The session now removes an empty
directory directly and attempts unmount only on `EBUSY`. Run
`20261215T034915.073Z-45172411` passed 31 supervisor and readiness
tests. Three Ghostty sessions in `20261215T035032.671Z-2419546587`
encountered the same mount denial and exited cleanly. Run
`20261215T035052.421Z-1949707004` passed all 61 applicable virtual
seat tests, including both timing cases. Ten physical tests and the
Windows Graphite case were excluded. The session prefix changed to
`95d862a7dbc6` and the shell prefix stayed at `a7a938a5a862`.
