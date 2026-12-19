# Native Swift deployment plan

Status: active. Phase 1 is next. The [compiler study](collider-build-qualification.md#cross-module-optimization-across-native-frameworks)
established the optimization candidate. The current SDK and Collider
checks remain in force until their replacements pass in the phases below.

## Invariant

Build each application and the Nucleus Swift modules it uses together.
Distribute and roll back that complete set. A newer Nucleus release may
change Swift layouts and embed different code in clients. It provides
no drop-in replacements for Swift libraries from an earlier build.

| Consumer | What changes on upgrade |
| --- | --- |
| Application using the Swift SDK | Resolve one SDK version, rebuild the application with its dependencies and ship the resulting bundle. An installed application keeps working with its own copy until its owner updates it. |
| Nucleus desktop | Build the compositor, services, first-party shell and their libraries from one graph. Share matching files within that installation. Keep the shell separately installable. |
| Developer using Collider | Rebuild affected products, relink dependents and assemble the matching runtime. Reuse every output whose complete inputs still match. An application edit can reuse all frameworks. |

Application owners must rebuild to pick up fixes in bundled code. Measure
the extra compilation, download and installed storage this costs. Preserve
module boundaries, package visibility and separate framework tests. Dynamic
linking remains available within a build. Keep public Swift source review,
the [Linux ABI contract](../architecture/nucleus-runtime-architecture.md#linux-abi-contract),
platform Swift runtimes, C boundaries and independently deployed protocols
such as Wayland and session IPC under their existing contracts.

## Phase 1 — Qualify the compiler on the full graph

Start with `CompositorInput` importing `LinuxPrimitives`. Isolate a
minimal case that triggers the LLVM verifier error on the private
`LinuxOwnedFileDescriptor.Descriptor` and its `HandleKind` witness.
On Linux, Swift 6.4.3 and 6.4.4 both failed with
default and disabled cross-module optimization. Explicit
`-cross-module-optimization` passed this compile. Retain the failing
controls for compiler diagnosis. Reproduce any failure in a required
configuration and fix it without widening private visibility.

Use disposable builds without `-enable-library-evolution` across the
first-party native graph. In every trial, key client compiles on the
binary modules they load. Compare `-O -wmo -cross-module-optimization`
with `-O -wmo` on the same libraries wherever both compile. Preserve
the configured optimization, test access and instrumentation of
programs, debug builds and sanitizer lanes. Exclude
`-enable-cmo-everything` from the candidate: it
[matched aggressive optimization](collider-build-qualification.md#static-programs-and-the-swift-runtime)
on layout and does not compile without test access. The Linux desktop
runtime already takes this policy with a static Swift runtime. Check direct imports and
C++ mode through test helpers, starting with `WaylandTestSupport` and
`WaylandServer`. Keep C++ implementation dependencies out of public APIs.

Compare with the current build on Linux x86_64 and Apple silicon. Keep
the Swift 6.4 and macOS 27 minimums. Across 59 operations in the
[retained view trials](collider-build-qualification.md#runtime-comparison),
the geometric mean of median time ratios fell to 0.75 on Linux and 0.73
on macOS. Those development builds do not predict a SwiftPM client's
speed. Repeat with test access disabled for deployable products. Check
headless rendering, Wayland, Metal and Vulkan behavior alongside layout.
Record cold and incremental build times, code size, allocations, p50 and
p99 by workload. Investigate regressions individually.

**Gate.** Record the compiler, flags, affected roots and results for every
supported native configuration. Require passing compiles, links and
behavior checks, including debug and sanitizer builds. A failure isolated
to an experimental control stays in the compiler record. Require a
repeatable performance benefit before adopting explicit optimization.

## Phase 2 — Verify the public source contract

Decouple `sdk.surface` and the [public framework checks](collider-architecture.md#frameworks)
from distribution of textual interfaces. Extract compiler evidence from
the modules built for the staged package without test access. Compare the
public source descriptors to the [accepted API](../architecture/system-architecture-qualification.md#baseline-review)
on both roles. Cover re-export-only facades, generic constraints, default
arguments, conformances and serialized bodies. Audit exposed dependencies
separately from the implementation modules the compiler needs to load.

Exercise ordinary external imports for every supported product in the
graph under review, including both Linux additions. Require a removed
declaration, a missing re-export and a leaked implementation type to
fail with the responsible module named.
Keep deliberate source changes subject to review and migration notes.
Check that external callers cannot use package declarations.

**Gate.** Account for every difference from the existing source report.
Run the positive and negative consumers against the Linux source slice
and the macOS documentation sources in clean caches. Keep the current
ABI comparison, public interface reload and macOS executable swap through
the last binary SDK.

## Phase 3 — Deliver Swift sources on both native platforms

Generate the macOS Swift targets from the graph already used by
`sdk.documentation-sources`. Use the same staged sources for DocC and
the SDK. Keep the verified Skia XCFramework, Linux native artifacts,
tools, headers, resources and notices. Verify shared paths are identical
when joining the slices. Keep the [published package](../distribution/swift-sdk-distribution.md)
identity, supported imports and independent downstream pins. Qualify
the graph in effect at the time of the compiler change. The
[Aufbau integration](../frameworks/ui/native-layout-qualification.md#integration-on-linux) moved the layout consumer
to `Nucleus`. Include its live workloads when measuring compiler changes.

Build the staged package with stock SwiftPM in debug and release on both
hosts and check a macOS application in Xcode. Require no Nucleus checkout,
`unsafeFlags`, extra compiler arguments or prebuilt Nucleus Swift modules.
Measure clean and warm builds, package size and runtime on the actual
consumer. Inspect linked and embedded dependencies after relocating the
app. Run two applications built against different SDK versions side by
side. Updating or removing one must leave the other working.

Replace the [executable swap](collider-build-qualification.md#native-sdk-delivery)
with a source upgrade test. Resolve the preceding SDK with its consumer
sources, then rebuild those sources against the candidate in isolation.
Exercise the current fixtures separately so new APIs need no historical
counterpart. Check documented migrations for intentional breaks.

**Gate.** Pass staged consumer checks on both roles, including UI, GPU,
Foundation, retained layout and Linux desktop and session clients.
At the source transition retire Swift XCFramework packaging, its dedicated
shipping configuration, the swap and cross-release Swift ABI descriptors
together. Preserve source baselines, native binary checksums, earlier
assets and documentation. Update the SDK guide, skill and CI checks.
Repeat the checks against the published package and verify the samples'
independent results.

## Phase 4 — Isolate desktop installations

Stage each Linux development runtime from the exact executable and
library outputs recorded by Collider. The default runtime's programs hold
their libraries; debug and sanitizer ones load them. Validate the transitive load paths
and artifact digests before activation. Reject a missing library or a
same-named library substituted from another build. Remove installed Swift
interfaces once no consumer depends on them. Keep the compositor and
shell outside SDK products.

**Gate.** Relocate two generations in an isolated session test. Inspect
the loaded files with and without the first-party shell. Switch and
roll back while an independent SDK application runs. Existing processes
must keep their original libraries until exit or restart. Check lock
and recovery behavior. Carry exact dependencies into the
[package cohort](../distribution/linux-package-distribution-and-update-plan.md#package-cohort)
when Linux distribution resumes. Keep package production deferred.

## Phase 5 — Switch Collider compilation and reuse together

Change the [framework recipes](collider-architecture.md#frameworks) and
their keys in the same step. Apply the qualified policy to first-party
native Swift frameworks in every configuration. Remove library evolution,
package optimization flags, Swift interface emission and the
[Mac interface reload](collider-architecture.md#mac-release-frameworks-on-a-newer-xcode).
Keep C module maps and headers. Key each client on the exact binary modules
it loads, including transitive inputs, compiler and SDK identity, target
and resolved options. A different Xcode builds Swift from source. Reuse
attested products with matching inputs. Check editor and testable imports.
Verify that a Swift compiler change leaves independently keyed native
artifacts reusable when their inputs match.

Extend the [invalidation matrix](collider-build-qualification.md#invalidation-matrix).
Compare plans, resolved keys, object digests and run records on both roles
for cold builds, warm hits, edits, restoration and remote reuse.

| Edit | Required observation |
| --- | --- |
| Application source only | Rebuild the application and its checks. Reuse framework compiles. |
| Private body with identical imported module bytes | Rebuild the producer, relink affected clients and rerun their lanes. Reuse client objects. |
| Body embedded in a client | Repeat the [layout edit](collider-build-qualification.md#incremental-build-check) while the solver crosses modules. After integration, verify an embedded body across an active import such as NucleusApp importing NucleusUI. Recompile affected consumers and verify the changed behavior. |
| Package or public declaration | Recheck affected importers and the relevant source reports. Preserve independent branches. |
| Compiler or SDK change | Reject mismatched Swift artifacts. Restore the original inputs and recover the original keys and outputs. |

**Gate.** Run Collider's Go tests, both native role selections, staged SDK
checks and the desktop generation tests. Check Android and Wasm for changes
in shared inputs. Repeat Phase 1 on the final graph. Compare Aufbau with
Taffy, Starlight and Yoga under the [live layout protocol](../frameworks/ui/native-layout-qualification.md#integrated-redesign-checks)
separately from compiler effects. Report workload regressions, build cost
and storage alongside gains. Resolve correctness or unexplained performance
regressions before switching defaults. Keep one build policy. Move the
verified rules and evidence to the owning architecture, distribution and
qualification documents and retire this plan.
