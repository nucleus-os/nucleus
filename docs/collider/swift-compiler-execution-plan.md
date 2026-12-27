# Swift compiler execution

Status: active. Phase 1 is complete: NucleusUI and its imports compile to
the trusted products through
[direct frontends](collider-build-qualification.md#swift-frontend-comparison)
on native Windows and on Linux, and the Linux baselines of every edit
class, SDK packaging and contention are recorded with the adoption
thresholds. Phase 2 is complete: every native Windows library compiles
through direct frontends. Phase 3 is complete: every library, program and
test suite for Linux, macOS and Windows compiles this way, and Android and
the web keep the driver for recorded reasons. Phase 4 is in progress:
consumers start on a module while its object compiles. Phase 5 is in
progress: a compile and an interface check key on their exact commands and
inputs.

## Invariant

Collider owns the graph of Swift work it can describe and verify.
The compiler owns language semantics, dependency discovery and code
generation. One declared build yields the same usable products, checks
and diagnostics regardless of scheduling, cache state or checkout path.
Start a consumer as soon as its exact inputs are ready. Skip every action
whose required result is already verified. Bound the cost of doing both.

Use one model for local builds, editors, hosted builds and reproduction.
Keep the [task and key contract](collider-architecture.md#tasks-and-keys),
[framework rules](collider-architecture.md#frameworks) and
[execution policy](collider-architecture.md#execution) in force throughout.
The [role plan](ci-role-execution-plan.md) owns runner placement within a
role. Hold its allocation fixed while comparing compilers. The
[deployment plan](native-swift-deployment-plan.md) owns optimization and
resilience policy. Qualify a change in either independently.

## Target architecture

Derive each invocation from the same typed module inputs used for
planning, editor preparation and invalidation. Separate source and
generated inputs, import visibility, target and host toolchains,
language and package features, optimization, instrumentation, debug
mapping, plugins and requested outputs. Resolve paths inside the action's
sandbox. Preserve argument order where it changes meaning. Give each
option an owner and reject unsupported combinations at planning time.

Use the [framework compiler](../../collider/internal/framework/compile.go)
to declare work and the existing [action graph](../../collider/internal/task/task.go)
and scheduler to run it. A compiler action has named inputs, outputs,
prerequisites, diagnostic ownership, resource needs and a cancellation
boundary. A product has a key, provenance and a completeness condition.
One action can produce several outputs atomically. Several actions can
contribute to one product. Expose a separate store product only when an
independent consumer or measured reuse justifies the transfer.

| Consumer | Earliest sufficient input |
| --- | --- |
| Editor or downstream type check | Complete loadable module and required imported modules for the exact target and language settings |
| Optimizing compile | Its declared compiler inputs including every readable serialized body, layout and package optimization dependency |
| Interface verification | The emitted interface of the right visibility and its compiler search closure |
| Import policy | Observed imports for the active sources and conditions, checked against the current declaration on hits and misses |
| Link and debugger | Complete ordered objects, native libraries, autolink inputs and required debug artifacts |
| Publication, testing and SDK assembly | Complete products with all required checks and dependency evidence accepted |

Keep explicit boundaries for SwiftPM, linking,
the Swift runtime build, Xcode tools and other projects that own their
source graphs. Use the driver for operations whose semantics it still
owns. Never parse printed jobs in production. A diagnostic command can
print shell quoting, temporary response files or environment comments.
Keep one production implementation per qualified action. Reject an
unknown toolchain or unsupported action explicitly. Never retry failed
frontend work through another compiler path.

## Phase 1 — Establish evidence and a comparison harness

The [isolated Windows run](https://github.com/nucleus-os/nucleus/actions/runs/51717863685)
compiled both NucleusUI variants. In the
[full replay](https://github.com/nucleus-os/nucleus/actions/runs/51720303334)
the SDK driver accumulated about 3,521 CPU seconds across 352 samples
with no other sampled Swift process. I/O counters and output sizes
stayed fixed. The silence watchdog stopped it. Release succeeded.
This establishes a busy driver after output appeared. The failing
function remains unknown. On recurrence capture bounded, symbolized
thread stacks under the [diagnostics contract](ci-diagnostic-artifacts-contract.md).
Keep raw dumps, source, arguments and environment out of artifacts.
Preserve an upstream reproducer independently of the production remedy.

A Swift 6.4.4 Linux host targeting Windows produced identical objects,
modules, documentation, public, private and package interfaces and ABI
descriptors for a small SDK and release library with hand-constructed
frontend commands. A malformed public or private interface failed.
The package check warned and succeeded. Repeat with real native tools,
macros, C imports and a package consumer. Record the exact diagnostic
policy of each invocation, including warnings promoted to errors.

Inventory driver actions for each supported configuration using the
pinned driver as a reference. Include framework libraries, generated
sources, test batches, helper executables, import scans, interface loads,
debug module wrapping and linking. Record which artifacts are consumed,
discarded or shipped. Inspect the effective job arguments and implicit
inputs at every compiler upgrade. Exercise spaces, Unicode, long paths,
large response files, stable ordering and clean output directories.

Build a comparison harness with separate roots and no fallback or
publication rights. Compare current driver output, proposed output
and trusted products. Compare every member before archive and link
digests. Require equivalent success, rejection and diagnostic severity
on invalid programs. Test missing inputs, damaged cache entries, tool
failure, process exit, cancellation and cleanup. Check the plan,
resolved keys and traces against the
[invalidation matrix](collider-build-qualification.md#invalidation-matrix).

Measure clean, warm no-op, private body, public API, serialized body,
generated header, SDK packaging and toolchain edits. Include the two
NucleusUI variants under contention. Freeze sources, pins, hardware
class, allocation and store contents per pair. Separate queue, setup,
compiler CPU, critical path, wall time, memory, disk, network and
occupied runner minutes. Count frontend starts, bytes transferred and
work avoided. Repeat paired trials in alternating order. Record sample
counts, spread, failures and confidence limits. Never discard stalls.

**Gate.** Publish the coverage matrix, matched baseline, measured noise
and acceptance thresholds in [build qualification](collider-build-qualification.md#role-trials)
before adoption. Use the [hosted job selection](collider-build-qualification.md#hosted-job-selection)
limits for runner minutes, independent results, verdict and resource
reserves. Compare scheduling on identical keys and compare compiler
recipes on equivalent output digests under their own keys. Require
zero unexplained byte, visibility, diagnostic or invalidation changes.
Require each performance optimization to beat noise on its named
workload without exceeding any regression budget. Judge reliability
separately from speed.

## Phase 2 — Own native Windows framework compilation

Start with the two whole-module NucleusUI library configurations and
their prerequisites. Lower the shared inputs to explicit frontend
commands within the existing AppContainer and process supervisor.
Pin the executable, SDK, MSVC, CRT, resource directory, plugin search
paths, Clang importer, autolink defaults and CodeView mappings. Account
for every process started, including plugin servers. Bound concurrency,
drain diagnostics and reap the process tree on cancellation.

Preserve combined module and object emission for package optimization.
Preserve separate module emission where the driver uses it. Produce
the ABI descriptor and documentation explicitly. Run each required
interface check with its original policy and retain the separate
[import check](../../collider/internal/framework/imports.go) and
[public load check](../../collider/internal/framework/public.go).
Keep the original compile diagnostic first. Give failures stable names
and record blocked dependents. Keep the current task completion boundary
until Phase 4.

Version the recipe through declared semantic inputs. Compare equivalent
outputs across distinct candidate and reference keys. Preserve unrelated
keys. A scheduler-only change never rekeys products. Keep the comparison
driver in the qualification harness only after replacing an action.

**Gate, passed.** [The lowering](../../collider/internal/framework/frontend.go)
serves every native Windows library, and its products equal the driver's
in [every output](collider-build-qualification.md#swift-frontend-comparison).
Fresh native runners reproduced the frameworks alone, both NucleusUI
variants cold, edited, unchanged and warm, and the
[whole role under contention](collider-build-qualification.md#role-trials),
with the Windows tests, SDK surface and ABI checks and the SwiftPM
consumer in debug and release. The formerly stalled compile ran without a
driver parent. The driver's stall itself remains undiagnosed. The driver
still links the Windows programs, checks that each public interface loads,
and serves external consumers, where the stall has not been seen.

## Phase 3 — Qualify the same model across targets

Expand one row at a time. Preserve the owning build system for each
external operation. Qualify executable and test compilation separately
from libraries. Preserve batching, primary-file mapping, test access
and source discovery. Compare editor arguments with what actually builds.

The first row is closed. Its libraries, programs and test suites
[match the driver](collider-build-qualification.md#swift-frontend-comparison)
in the release, deployed, sanitizer, debug and Tracy configurations, and
its SDK libraries do too. Link-time optimization is a local experiment
whose products were not compared. Compare them before it serves a product.

The second row is closed for the release, SDK and debug configurations,
which are every configuration macOS builds. The
[same comparison](collider-build-qualification.md#swift-frontend-comparison)
covers its libraries, programs and test suites under the declared Xcode.

The third row is closed. The same comparison covers the SDK's libraries,
the fixture applications and the GPUView suite, and the SDK consumer and
every Proton lane pass on what the frontends compiled. The one suite a
Windows host builds, WindowsTranslationTests, matches its trusted products
too, so every module and object `internal/framework` writes comes from a
direct frontend. Links and the interface load checks keep the driver.

The browser row keeps the driver. For each of its modules the driver
starts one frontend, which writes the object and the module together, so a
direct frontend gives the scheduler nothing more to run or observe. Its
compiler is a pinned development snapshot, whose argument order would need
qualifying at every update. `web.frameworks` instead starts each module
once those it reads are built. On the Ubuntu workstation that took the
compiles from 80.9 s to 52.9 s with the same tree, one run of each, and
the NucleusUI compile is 47 s of what remains. Reopen the row when Phase 4
needs a module before its object, or if the driver stalls there. The WASI
modules keep the driver for the same reason: it starts one frontend for
each, and each module is already a task of its own.

The Android row keeps the driver. SwiftPM and Swift Build own the host,
SDK and application compiles, and start it themselves. Collider starts it
for the three pinned SwiftJava modules, in a chain where `SwiftJava` takes
41.2 s of 46.7 s, so an earlier module could save no more than the rest.
`android.swift-java` compiles them apart from the JNI bindings instead,
which spares a JNI edit all of it. Reopen the row when Swift Build accepts
planned frontends, when a second large module joins that chain, or if the
driver stalls there.

| Order | Target | Additional evidence |
| --- | --- | --- |
| 1 | Linux native | Offline roots, release, debug, sanitizers, Tracy, C++ interop, DWARF, static runtime and cross-checkout reproduction |
| 2 | macOS | Declared Xcode and SDK, confinement, target features, overlays, plugins, module cache validation, debugger, relocation and signing |
| 3 | Windows from Linux | MSVC layout, COFF, runtime selection, SDK and Proton consumers, separate native and cross identities |
| 4 | Android | Host plugins versus target modules, Swift SDK, NDK, JNI, packaged resources, staged consumer and emulator |
| 5 | WASI then browser Wasm | Separate compiler pins, single-owner runtime, imports, exports, JS glue, delivered size and browser correctness |

**Gate.** Record each qualified action and each retained driver
responsibility with the concrete reason and reopening condition. Require
the Phase 1 comparisons and platform checks before replacing each path.
Keep staged consumers independent of published releases. Leave external
consumers on their supported public tools.

## Phase 4 — Pipeline consumers within a build

**Achieved.** A library whose module has a frontend of its own hands its
interface and module on when that frontend ends. Compiles and
public-interface checks that read nothing else start then. They start
before the module's own interfaces are checked and its object compiled, and
keep nothing until both succeed: waiting for the checks first would delay
every consumer to protect work a failure discards anyway. A late failure cancels the consumers, discards their
results, publishes nothing and leaves independent tasks alone. A rebuild
after a NucleusUI interface edit took 59.9 s instead of 85.1 s with
[identical outputs](collider-build-qualification.md#pipelined-compiles).

The SDK's modules keep one frontend for the module and the object.
Splitting NucleusUI, its longest compile,
[saved about 4 s of a 70 s rebuild](collider-build-qualification.md#pipelined-compiles)
for 8 s more processor time.

**Remaining.** Bound speculative work and retained disk.

Prioritize measured remaining critical work with deterministic defaults
for unseen actions. Preserve cross-role priority, fairness, heavy action
limits, measurement exclusion and cancellation. Budget frontend and
plugin memory together. Record ready, admitted, started, output-ready,
verified and released events with reasons for waits.

**Gate.** Demonstrate actual overlap in a trace and a shorter critical
path on matched builds. Inject delayed checks, late failures, missing
outputs, concurrent checkouts and cancellation at each boundary. Require
no leaked work, deadlock, stale result, unverified publication or change
to the final products. Repeat under the role resource limits.

## Phase 5 — Reuse independently verifiable work

**Achieved.** A compile and the check of a public interface each key on a
[plan](collider-architecture.md#compile-plans), the exact commands and
inputs they run, and on the code that executes plans. The code that derives
plans is in no such key, so changing it repeats only the work whose commands
it changes. The
[invalidation matrix](collider-build-qualification.md#invalidation-matrix)
holds each edit class of the gate, and
[a complete build](collider-build-qualification.md#compile-plans) gave the
products of the build before.

Links and test lanes keep the whole of `internal/framework` in their keys.
[Together they cost](collider-build-qualification.md#compile-plans) a
fraction of what compiles and checks do, so a plan of their own would not
pay for itself.

**Remaining.** Measure local reuse first. Evaluate module emission, code
generation and import discovery individually. Preserve existing public
verification keys. Key each additional reusable unit on the exact
semantic inputs it reads, including compiler resources, plugin binaries
and declared plugin inputs, target, search order and relevant flags.
Keep coupled outputs together. Preserve the current contract for
resilient interfaces, binary imports, test access and package bodies.
An API digest alone cannot describe optimized client inputs.

Compare whole-product hits first. Avoid fetching intermediate objects
for a final hit. Deduplicate concurrent misses, verify digests before
use, recover from interruption and reclaim by reachability and leases.
Promote a local unit to the shared store only when measured reuse pays
for extra requests, transfer, verification and retention. Reuse existing
attestation, read-only contributor and reproduction rules. Rebuild
the unit under test in a sweep even when every cache is warm.

**Gate.** Prove expected hits and misses for every edit class, including
an inlinable body, layout, conditional import, macro input, deleted
source and link-only edge. Compare with clean results and run affected
tests. Show a net end-to-end gain and bounded storage under concurrent
local builds and cold hosted runners. Remove splits that fail the gate.

## Phase 6 — Qualify compiler-assisted incremental builds

Start with local debug and test edits. Compare compiler-supported
dependency scanning, explicit module builds, compilation caching and
incremental primary-file jobs against Phase 5 individually. Prefer
compiler-reported dependencies to source heuristics. Track additions,
removals, generated files, conditional imports and transitive Clang
dependencies. Treat absent or incompatible state as a cold build.
Keep mutable compiler state private to its toolchain and workspace.

Hold optimized whole-module builds to identical optimization semantics.
Keep the [LLVM reuse hash exclusion](collider-build-qualification.md#linux-compiler-reproduction)
until a candidate reproduces across output paths and improves real edits.
Never strip differences to pass a digest check. Extend sharing only for
immutable relocatable results with complete keys and proven provenance.

**Gate.** Replay edit sequences, reversions, interrupted writes, cache
eviction, toolchain changes and clean builds at different roots. Require
matching diagnostics and products at every step. Report actual edit to
test and edit to runnable application cost. Retain only qualified wins.

## Phase 7 — Consolidate and maintain

Run the full matrix with all accepted changes together. Check that
local planning, hosted selection, editor preparation, SDK assembly and
reproduction agree on inputs and outcomes. Remove obsolete invocation
builders, duplicate scheduling, unused cache entries and transitional
diagnostics. Keep a small differential suite and upgrade checklist.
Every compiler update must account for changed implicit jobs and flags
before a new toolchain can publish products.

**Gate.** Record before and after critical paths, resource and cache
costs, failure evidence and remaining driver responsibilities. Move
durable rules into Collider architecture, repeatable experiments into
build qualification and command changes into the Collider skill. Update
all dependent plans, remove this plan and retire its index entry.
