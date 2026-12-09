# Collider Go rebuild plan

Status: active. Phases 1 and 2 are complete. Phases 3 through 7 are
implemented and await their gates: the Reproduce workflow for Phase 3,
passing hosted lanes for Phases 4 and 6, an Ubuntu developer machine for
Phase 5, and two worktrees on one cache and a contributor run for Phase 7.
Phase 8, the cutover, is in progress: the Swift Collider is removed, the Go
program is Collider, the skills are generated, CI runs whole-tree hygiene,
and the documents describe Collider; `collider diagnostics collect` and the
sweep gates remain. SDK publication moves to the
[Nucleus frameworks plan](nucleus-frameworks-plan.md)'s Phase 7.

## Invariant

Each checkout runs the Collider it contains. SwiftPM, xcodebuild, CMake, GN,
Ninja, Bun, and the distribution packagers own their build graphs and
incremental state. Collider owns the boundaries between them. It decides
which tool to invoke, which verified bytes to give it, and what evidence
establishes that the requested build or check succeeded.

A fresh Mac can fetch the Linux products its SDK needs. A fresh Linux runner
can fetch the macOS products its checks need. Changing a leaf rebuilds the
work that reads it. Invalidation stops at an output whose consumed bytes
stay the same. A developer can ask Collider to explain each decision.

GitHub Actions schedules work across machines. Collider schedules work
within one machine. Protected main publishes reusable products to GHCR.
Contributor jobs can exchange their own outputs within one workflow run.
Publication consumes the exact products that passed verification.

## Why rebuild

The Swift implementation measured 50,310 source lines and 21,888 test lines
when this work was planned. Across five protected-main runs, setup took
198–332 seconds per verify job before any Nucleus work began. On the M2 Ultra
a cold build took 25 seconds, and a change to the core interface took 12
seconds for the executable and 34 seconds for the test build. These are
baselines for the Go launcher and the hosted workflow. The setup measurements
come from runs 48222798514, 48225726040, 48233138184, 48237474068, and
48240516741. Measure the checkout, toolchain, module download, and Collider
build separately so the comparison shows which costs the rewrite removes.

Go gives the checkout a compiler cache shared across invocations. Hosted
runners remove the need for machine admission, build workers, and a
machine-wide generation store. The rebuild retains the parts that establish
correctness across machines: input identity, verified products, qualification
of exact bytes, and evidence that survives a failed job.

## Phase 1 — Run the real launcher and executor

Create one Go module at `collider/`. The shim finds the checkout from any
subdirectory, selects the exact Go version recorded in the module with
`GOTOOLCHAIN=goX.Y.Z`, and runs
`go -C "$root/collider" build -o "$checkout_bin" ./cmd/collider` before
executing the result. The binary path belongs to that checkout. Go decides
whether compilation or linking is necessary. Disable Go's VCS stamping and
bound build parallelism to avoid a repository-wide status scan and excessive
filesystem concurrency on large hosts. Run provenance records the source
revision separately. Setup bootstraps the pinned
toolchain by checksum on hosts without Go and provisions each role's existing
prerequisites. CI restores the Go module and build caches by host OS,
architecture, and toolchain, with dependency-compatible restore keys.

Build the executor around ordinary Go recipes and a validated DAG. Cobra
owns the command tree. Use the Go standard library for process and filesystem
operations, with the Unix and PTY packages for platform-specific operations.
Give each tool invocation its working directory, declared environment, inputs,
outputs, and cancellation path. Bound simultaneous work, give saturating
commands exclusive CPU admission, and serialize writers to the same mutable
tool scratch. On task failure, finish independent branches and report all
failures and blocked dependents. An interrupt cancels the run, signals child
process groups, and escalates on a second interrupt. Preserve terminal
ownership with interactive children, and fail a command that stays silent for
an hour.

A run writes its plan, task events, logs, and summary to
`.nucleus/runs/<run>/`. Keep active runs, the latest 20 completed runs, and
the latest failure. Record interrupted runs after process death. Implement
`status`, `runs`, `logs`, and `doctor` first. Report to a TTY, an append-only
log, machine-readable output, and GitHub Actions, with credential scrubbing,
safe workflow annotations, and per-task failure groups.

Run Go-only CI on both roles for main and pull requests throughout the
port. Suspend the Swift-driven verification sweep, contributor checks, and
SDK publication. Keep the Swift sources available as a reference for the
port. Phase 2 adds an admitted Go-only hosted job for the SDK dependency-chain
proof.

**Gate.** Launch from nested directories in two worktrees with different
Collider sources and confirm each executes its own code. Time the actual
launcher with the production OCI and Sigstore dependency graph linked. Record
cold setup, warm startup, and startup after a one-file edit separately. Warm
`collider status` completes in under 200 ms on the M2 Ultra. After the edit
the command starts within 3 seconds there and 15 seconds on a 4-vCPU hosted
runner with warm caches. A graph with two independent failures reports both,
and cancellation terminates its child groups and leaves readable run records.

Achieved. Run 48249873018 exercised the full dependency graph on both hosted
roles: the first launch after a one-file edit took 1.22 s on Linux and
2.09 s on macOS, and cold compiler caches took 33.02 s and 34.98 s. Go
touches an up-to-date link output, and macOS rescans an executable after that
change, which cost about 220 ms on every few launches. The launcher therefore
runs a clone of Go's link output and refreshes it only when Go replaces the
output's inode. On the M2 Ultra, 30 consecutive warm `collider status` calls
took 165–190 ms with one at 215 ms, and the first launch after a one-file edit
took 1.10 s. Two worktrees with different `status` sources each executed their
own code from nested directories. The graph and process tests cover two
independent failures, blocked dependents, and child-group cancellation.

## Phase 2 — Prove one SDK dependency chain across both roles

Port the Linux Skia artifact bundle and its consumption by the macOS SDK
snapshot (`sdk.export`). Use the real SDK source closure and XCFramework
input. During this phase the existing build may supply immutable prerequisites
at their declared boundaries. The Go path owns production of the Linux bundle,
consumption on macOS, and the reuse decision for both. Establish the following
rules on this chain before porting the component catalog.

### Derive task keys from effective inputs

A task key hashes a canonical, ordered encoding of its name, action semantics,
arguments, declared role and tool inputs, effective source inputs, and the
named output digests it reads. Filters, exclusions, and execution options that
change a test's coverage enter its key. Ordering dependencies only determine
when a task can run. Use source-relative paths and map build paths out of
compiler outputs.

- **Recipe changes.** Derive command arguments and output declarations from
  the same values that drive execution. A task's recipe identity is the Git
  bytes of the module packages its recipe imports, directly or transitively.
  Package boundaries are responsibility boundaries: recipe packages never
  import console or reporting code, so a console edit leaves every key alone.
  Two kinds of package stay outside every identity. Delivery packages
  (`internal/acquire`, `internal/cache`) hand a recipe only bytes a pin in its
  key fixes and checks. Contract packages (`internal/task`) declare what the
  planner gives a recipe and hold no code, which the walk verifies on every
  key, so adding a field the catalog reads changes no product.
  `collider plan --results` exposes the individual inputs and consumed
  digests.
- **Git inputs.** Use Git tree entries for a clean checkout. Overlay
  additions, deletions, file modes, symlinks, and effective working-tree bytes
  for dirty paths, including new files selected by the recipe. An edit has
  the same key before and after commit. Native
  prebuilt lookup reads pinned gitlinks with the native sources absent.
  A local build that consumes modified submodule bytes accounts for them.
- **Role and tool inputs.** Keep the role baseline in the checkout. Declare
  the OS, architecture, Xcode or Swift toolchain, NDK, and native package
  inputs at the granularity the task reads. A compatibility baseline, such as
  a prebuilt's supported Linux ABI, is an explicit recipe decision. Pin a
  concrete build or package version where it can change output compatibility
  or the meaning of a check. Setup and doctor check the declarations. Check
  them before executing a miss or publishing a result. Record observed host
  facts with the run. A foreign reader uses the producer role's declarations
  even when its own installed toolchain differs.
- **Swift manifests.** The root manifest selects shader resources with
  `#if os(macOS)` and pkg-config declarations with `#if os(Linux)`. Evaluate
  manifests on the owning role with its Swift toolchain and declared
  environment. Export the normalized target, product, resource, and
  dependency declarations as a small ordinary product. Its lookup key uses
  the role, toolchain, evaluator semantics, and the contents of the workspace
  manifest set. Define that set by the workspace's package roots and local
  dependency directories, enumerable from Git on either host. Adding a local
  package changes the set. Treat a manifest read outside the declared set as
  an error naming the missing input. Each Swift task
  consumes its own target closure, relevant source and resource bytes, and
  applicable resolved pins. An unrelated change can refresh the manifest
  product without invalidating every Swift task.

### Resolve products before finalizing consumer keys

A producer key locates a result at
`ghcr.io/nucleus-os/products:sha256-<task-key>`. Its verified config names
the task key and the content digests of its output slots. Resolve producer
metadata in dependency order, then form each consumer key from the slots
it reads. Fetch payload layers only when a command or requested output needs
them. This lets a fresh host plan with actual output digests without
downloading every intermediate. A missing foreign product identifies the
required producer and role. The owning role produces it.

SwiftPM and Ninja keep mutable build trees local. A build tree runs its tool
when a requested result needs work. Reusable boundaries export immutable
products or a passing test record. Validate declared outputs on a hit and
materialize requested files even when the producing action was skipped.
Represent checks of live hardware or external state explicitly in the plan.

### Publish and verify on GHCR

Use ORAS for registry operations and sigstore-go for verification. The
admitted protected-main workflow pushes a manifest, attests the fully
qualified repository and manifest digest, and attaches the bundle as an OCI
referrer. The existing workflow supplies a batch of checksums. Registry
publication with the pinned attestation action takes one OCI subject per
invocation. Exercise a real producer for multiple subjects and measure the
signing and upload cost before adopting the publication mechanism for the
whole graph. Use the number of new products in a representative sweep to
check that the measured signing cost fits the hosted workflow. If batching
is needed, prove that each manifest can independently discover and verify
its own signed subject before expanding the port.

Readers resolve a tag once, then read by digest. Check the signature, trust
root, provenance predicate, repository, workflow, ref, and exact manifest
subject. Verify the config's task key, layer digests, and restored outputs.
Verification runs in process with bounded concurrency and requires no
`gh` executable. An interrupted upload stays unusable until the proof is
available. Retrying publication is safe. Two successful builds under one
task key that disagree on an output digest surface a reproducibility
failure. Record misses, verification failures, and registry errors distinctly.
Reject an unverified import. An owning role can rebuild it locally. A
fetch-only or release operation fails with the product and reason.

**Gate.** Use fresh hosted macOS and Linux jobs with disjoint local stores.

1. Publish at least two real Go-produced manifests under the protected-main
   workflow identity. From a fresh read-only job, resolve both by task key,
   discover their referrers, verify them, and consume the Linux bundle in the
   SDK. Record bytes transferred and time spent signing, looking up,
   verifying, and materializing. A bundle for another manifest, workflow,
   or ref fails verification. An interrupted publish can be completed and
   verified on retry.
2. Compare both hosts' keys and output-slot digests for the **whole selected
   chain**, including the role-dependent Swift declarations. Repeat with no
   other-role index and no foreign toolchain. Confirm Linux excludes the Metal
   shaders and macOS includes them. An unchanged rerun fetches the expected
   results and executes neither the producer nor the SDK export.
3. Change a consumed leaf, an archive helper, a test-verdict helper, and a
   console-only file independently. Name the expected misses before each run
   and compare them with the explanations. An unchanged consumed output stops
   invalidation. Exercise a dirty edit before and after commit and distinguish
   a filtered passing test from the full suite.

Achieved. `collider sdk-chain` resolves the five-task chain
(`swift-manifest.linux-x86_64`, `swift-manifest.macos-arm64`,
`sdk.skia-bundle.linux`, `sdk.export`, `sdk.check`) in dependency order. It
forms each key from the role baseline in `collider/roles.json` and the
verified output digests the task reads. It fetches hits, executes a miss of
its own role, and names the producing role for a foreign miss. The export is a
deterministic tar staged from exactly the keyed Git sources. Each protected
job signs once with `subject-checksums`, and `collider ci attach-proof`
attaches that bundle to every subject as a referrer. The verifier reads it in
process. Phase 10 moves signing into `--publish`, one proof per product.

- [Run 48253547161](https://github.com/nucleus-os/nucleus/actions/runs/48253547161)
  found the Linux declarations published without a proof by an earlier failed
  job. It reported them as unproven, rebuilt the same digest, and signed and
  verified them on retry. The role check rejected undeclared Clang and Xcode
  builds before execution.
- [Run 48254962092](https://github.com/nucleus-os/nucleus/actions/runs/48254962092)
  produced the Skia bundle on Linux and the export and check on macOS with
  Xcode 27.2. Fresh read-only Linux and macOS jobs verified all five products
  as hits. They materialized the snapshot and confirmed the Metal shader
  declarations on macOS only. Keys, canonical inputs, and output digests were
  identical across both roles. A local macOS host without the Linux toolchain
  derived the same keys.

- On the M2 Ultra, single edits in a scratch worktree produced the predicted
  misses. A console-only edit missed nothing. A verdict-helper edit missed
  only `sdk.check`. A Linux-only check filter formed a distinct
  `sdk.check` key. An archive-helper edit re-executed `sdk.export`, which
  reproduced the hosted snapshot digest byte for byte, so `sdk.check` stayed
  a hit. An SDK Swift source edit missed `sdk.export` and `sdk.check`. A
  Skia bridge edit missed `sdk.skia-bundle.linux` and named Linux as its
  producer. The identity tests cover a dirty edit keeping its key after
  commit.
- Costs: one signing for two subjects took 2 s, and attaching and verifying
  both proofs took 11 s. A read-only role spent 4–5 s resolving and verifying
  the five products. Materializing the snapshot reads 230 MB, most of it the
  XCFramework. An all-hit Linux producer job resolved in 3 s and skipped
  toolchain installation, execution, and signing.

- [Run 48256587485](https://github.com/nucleus-os/nucleus/actions/runs/48256587485),
  an unchanged rerun, found every product as a hit. It executed nothing,
  signed nothing, and skipped the Linux toolchain installation.

Phase 3 removes the temporary boundaries this phase consumed: the
Swift-produced Linux Skia prebuilt, the released XCFramework download, the
`sdk-chain` command, and `sdk.check`.

## Catalog design

Phases 3 through 6 build the Go catalog from first principles in dependency
order on the Phase 2 contracts. The Swift Collider is a reference for what the
repository builds, not a parity target; each recipe is judged by its own
outputs and checks.

- **One task type.** A task is a plain value: a name, an owning role, the
  producers it reads, a key function, and a run function. The catalog is one
  Go value assembled in one package, with no registries and no `init` side
  effects. Domain packages (`skia`, `swiftpm`, `cef`, `android`, `fixture`,
  and so on) export task constructors and own their recipes. The general
  planner in `internal/plan` resolves, executes, and publishes any selection.
- **Task-name selection.** Commands select tasks by glob patterns over
  their names, such as `skia.*` or `test.gpu-*`; a lane is a naming
  convention, not a separate model. The command surface is small and owes
  nothing to the Swift grammar:
  - `build PATTERN…` fetches, reuses, or executes; CI adds `--publish`,
    `--fetch-only`, and `--reproduce`.
  - `test LANE… [--filter] [--skip]` resolves test lanes the same way.
  - `plan PATTERN…` resolves without executing and reports each task's key,
    state, and why: a hit, a reused local result, or what it would execute
    and where this host differs from its role. `--results` on any of these
    writes each result with its key's canonical inputs.
  - `generate NAME` writes a generator's tree into the checkout.
  - `setup [--install]` compares this host with its role and closes the gaps.
  - `run APP` is the development runtime.
  - `runs` and `logs RUN TASK` read run records.
  - `ci …` holds the plumbing hosted CI runs between jobs: proof
    attachment, product verification, inspection, and fetch, and SDK
    snapshot materialization.

  The account cache reclaims itself toward its budget, so there is no
  `clean`; `cache prune` overrides the budget by hand. Cobra owns the tree,
  and the Collider skill is generated from it.
- **Go where bytes must be deterministic.** Archives, zips, downloads, and
  file staging use the standard library. External tools run only where they
  own a build graph: SwiftPM, xcodebuild, GN and Ninja, Bun, and Git.
- **Acquisition is separate.** Downloads resume and verify pinned digests.
  Git dependencies are fetched by commit into the account cache. Bun, SwiftPM,
  and Skia resolve or fetch pinned dependencies before offline builds. Every
  Linux build command without declared network access runs under
  `bwrap --dev-bind / / --unshare-net`. Distribution image jobs receive their
  inputs from host acquisition. A native prebuilt hit needs only its gitlink
  and skips the native source checkout.

## Phase 3 — Build the native prebuilts and the SDK release path

Replace the `sdk-chain` command and its catalog with `internal/plan` and the
task-name commands. Build the Skia prebuilts for Linux and macOS from the
pinned gitlink and DEPS, and package the pinned CEF distributions. Build
Wayland and Vulkan generation, the SDK source closure, the XCFramework, the
Linux artifact bundle, DocC, and release assembly as ordinary tasks. The SDK
consumer fixtures under `integration-tests/` replace `sdk.check`. The
JavaScript runtime prebuilts land in Phase 6 with the NitroUI work that
consumes them; the Swift Android SDK is a pinned download the Android lane
links to its NDK, so it lands with that lane in Phase 4.

In progress. `collider build` resolves task-name patterns through
`internal/plan` over the catalog in `internal/catalog`. Each task's recipe
identity is its package's module import closure. The Linux Skia prebuilt
builds from the gitlink and its twelve DEPS checkouts with pinned GN and
Ninja under `bwrap`: [run 48258331805](https://github.com/nucleus-os/nucleus/actions/runs/48258331805)
compiled it in 9 minutes on a hosted runner, and the Linux artifact bundle
consumed it. The macOS prebuilt builds the same way, and
`sdk.skia-framework.macos` assembles the XCFramework from it as a
deterministic tar, which retires the released XCFramework download. System
header packages declare their upstream version as a compatibility baseline,
so a security revision of glibc's headers does not invalidate products;
compilers declare their exact Debian revision. Each platform's SDK is a portable slice
task, `sdk.slice.macos` and `sdk.slice.linux`: the source closure that
platform's SwiftPM reaches, its manifest section with every condition already
applied, and its native binary, in local form for tests and as a checksummed
release asset for the release. `sdk.consumer.macos-arm64` resolves its slice
as the published package, builds `integration-tests/sdk-consumer` against
it, and runs the engine client; it replaces `sdk.check`. `sdk.consumer.linux-x86_64` does the same with the
swift.org toolchain and the development packages the SDK README names,
resolving with network access and building and running offline. One
composite action produces each role's products, and the Linux job installs
the packages `collider/roles.json` declares.

A generator's output is a deterministic tar of checkout-relative paths, and
`generated.Check` requires the committed files under its roots to be exactly
those files: `vulkan.generate` reproduces the committed bindings byte for
byte on macOS, and `wayland.generate` builds SwiftWaylandGen and runs
Ubuntu's `wayland-scanner` on Linux. `sdk.docs` builds the DocC site from the
macOS slice as a consumer resolves it; DocC sorts its JSON keys only when
pretty-printing, so the build sets `DOCC_JSON_PRETTYPRINT`, and the two
cross-archive link indexes DocC numbers in hash order are left out. Two
local builds produce one site digest. `sdk.release`, a portable task, joins
the slices: one manifest of `#if os()` sections, so each platform evaluates
only its own targets and downloads only its own binary; the joined sources,
where a path two slices carry must hold the same bytes; each binary as a
deterministic zip under its own checksum-named release tag, whose checksum
SwiftPM computes identically; the gzipped site; and a release record. Each
role's `sdk.release-check` evaluates its own slice in release form with its
own SwiftPM, requires every declared path, and rejects anything its section
does not declare, so neither role waits on the other's. `cef.<role>` packages the pinned distribution: on Linux it
reads libcef.so's needed libraries with `debug/elf` against the declared
host libraries and links a consumer with lld, and on macOS a consumer links
and runs from an application bundle; two macOS packages produce one digest.
`build --reproduce` re-executes the host's tasks and requires each output to
match the stored product, and the dispatch-only Reproduce workflow runs it
on both roles.

**Gate.** On both roles, the fixtures build and run against the assembled SDK,
and the release carries exactly the files its manifest declares. Generated
sources match the committed copies. Rebuilding every product at the same
revision reproduces its output digests. A fresh host on either role resolves
the whole release path as hits with its native sources absent.

## Phase 4 — Build and run the test lanes

Build the Linux lanes, including headless GPU, libwayland, the loader, and
DRM, the macOS native SDK and test lanes, and the Android library. The
Android lane acquires the pinned Swift Android SDK and links it to the
declared NDK, which the Linux role's hosts provide. A test
task's key includes its filters and coverage options, and its result is a
passing test record.

**Gate.** On both roles, every lane runs its declared tests and a filtered run
records a distinct result. An unchanged rerun fetches each record and runs no
test. A leaf change reruns the lanes that read it and no others.

**Current state.** `internal/swifttest` declares a lane: test products, or
every test target of the role's manifest but an exclusion list; a fixed test
selection; producer libraries loaded first; and a DRM render node. A lane's
key covers the sources of exactly the targets its products reach on its role,
with their header search paths, the root manifest and pins, the local
swift-java packages, the role's Skia prebuilt, and the selection.
`collider test LANE` resolves `test.LANE` tasks, and `--filter` and `--skip`
enter only test keys; a unit test proves that edits outside a lane's closure
keep its key and that edits inside it, or a filter, change it. Lanes:

- `test.core.macos-arm64` (fourteen suites) and `test.apple-gpu.macos-arm64`
  (the Metal suites, run by hand) pass locally against the Go Skia prebuilt.
- `test.core.linux-x86_64`, `test.gpu-loader`, `test.gpu-headless`
  (lavapipe), and `test.libwayland-current` (a Go-built libwayland 1.26
  loaded first) run in CI's Linux test job, with the packages they build
  against declared in `roles.json`. Each Linux step builds SwiftPM's
  `<product>-test-runner` target first, since `--test-product` builds only
  the test product under swift-build. `test.gpu-drm` needs a GPU's
  render node and runs on hardware, as does the Linux host's presentation
  test, since the window client presents only through the GPU the
  compositor names as its dma-buf main device: on hosted runners `vkms` offers only a
  display node, which lavapipe cannot serve.
- In hosted CI, `test.core.macos-arm64` passes on Xcode 27.2 once every
  Linux-only target compiles to nothing off its platforms, and
  `test.gpu-loader` and `test.libwayland-current` pass on Linux.
- Open: `NucleusUITests`'s
  `animatedUpdateIsEagerButCompletionWaitsForAcceptance` once lost an
  observed update on hosted Linux. The test yielded on the main actor for
  17 seconds and the write never reached the view; the rerun and six
  earlier runs passed. Diagnostics go into the observation path before any
  fix.

- `skia.prebuilt.android-arm64`, `android.host`, and `android.project` build
  the Android host on the Linux role. `roles.json` declares the NDK revision
  and a miss finds it at `ANDROID_NDK_LATEST_HOME`, where hosted runners
  install it. The host library is cross-compiled with swift.org's Android
  Swift SDK, installed once per archive and NDK, and is checked for the
  Kotlin contract's JNI exports, swift-java's thunks, and a static Swift
  runtime. Gradle's `verifyDebug` then packages and checks the AAR on Java 17.

The hosted gate evidence remains.

## Phase 5 — Build and test on developer machines

A developer edits, builds, and tests on their own Mac or Linux machine with
the same commands CI runs. Its toolchains may differ from the declared role:

- A host that matches `roles.json` executes a miss under its declared key, as
  CI does. Only these results may be published.
- A host that differs keys its misses by the facts it observes in place of
  the declared ones: the selected Xcode, the installed package versions, the
  Swift toolchain's identity, the NDK revision. It stores those results in
  the account cache and never publishes them. A task that consumes a local
  result is local too, and a declared key never resolves to a local result.
- Fetching is unchanged: a declared key the product store holds is a hit on
  any host, so an unedited checkout builds nothing.
- A clean checkout of a revision whose protected CI run is still producing
  its products names that run on its first miss, and with `--wait-for-ci`
  waits for each missing product instead of building it, stopping when the
  run finishes without it.

`collider setup` compares the host with its role's declarations and names
the commands that close each difference; `collider setup --install` runs
them on Linux, installing the packages through apt and the pinned swift.org
toolchain through its installer. On macOS it names the Xcode to select. A
Linux development host is Debian-based, because its observed facts are
dpkg's versions; another distribution fails clearly.

**Gate.** On a Mac whose Xcode differs from the declaration, an edit to a
core source reruns exactly the lanes that compile it under observed keys, an
unchanged rerun hits locally, `--publish` refuses the local results, and an
unedited checkout fetches every product. The same holds on an Ubuntu 26.04
host whose package versions differ. `collider setup` on a fresh Ubuntu 26.04
host produces a host whose misses run under declared keys.

Current evidence. On a Mac with Xcode 27.3 against the declared 27.2,
`collider test core.macos-arm64` executed the macOS manifest, Skia, and the
fourteen-suite core lane under observed keys and stored each as a local
result; an unchanged rerun resolved all three as `cached` and executed
nothing. A one-line edit to `NucleusUITests` changed
`test.core.macos-arm64`'s observed key and left `test.apple-gpu.macos-arm64`'s
unchanged. Remaining: `--publish` refusing local results (covered so far
only by unit tests) and the Ubuntu host checks.

## Phase 6 — Build the JavaScript runtime prebuilts and the development tooling

Build the native prebuilts the [NitroUI platform plan](nitro-ui-platform-plan.md)
consumes, for macOS and Linux, as each lands there: Lynx Starlight through
NitroUI's `nitro-ui-layout` and `nitro-ui-layout-starlight` at NitroUI's pin;
Hermes `static_h`, which the [Hermes runtime plan](hermes-runtime-plan.md)
builds; and the `react-native-worklets` core. Each is an
ordinary task whose consumer fixture builds against it. Add sanitizers,
benchmarks, the release-gate stress test, and the development runtime and
profiling commands. `collider generate NAME` writes a generator's tree into
the checkout, which the generated-source check then accepts; it replaces the
Swift Collider's generate and adopt. Nucleus no longer carries React Native, so Collider
builds no React Native workspace, codegen, or C++ tree.

**Gate.** On both roles, each runtime prebuilt's consumer builds and runs
against it, and rebuilding reproduces its digests. Sanitizer and benchmark
runs record their results against the products they exercised. The
development runtime starts against locally built products, and regenerating
the Wayland and Vulkan bindings leaves a checkout their checks accept.

Current evidence. `collider generate NAME` takes the generators the catalog
lists (`vulkan`, `wayland`); each also defines its generated-source check. It
resolves the producer as build does and makes the committed roots exactly its
tree, leaving untracked files alone. On macOS, `collider generate vulkan` and
`collider generate wayland` (the Linux role's tree, fetched) rewrite their
roots with no difference, and a deleted generated file is restored.

The Linux tooling lanes are written and await their first hosted runs.
`sanitize.<sanitizer>.<lane>.linux-x86_64` runs nine address, five undefined,
and the thread-sanitizer harness lanes with stop-on-first-report options and
the checkout's leak suppressions. `benchmark.core` and `benchmark.linux` build
release executables and keep their measurements as a `results` output keyed
by the products they measured. `test.release-gate.linux-x86_64` runs the
stress suites against release builds. `runtime.<configuration>[.tracy][.<sanitizer>]`
builds the session's seven products into the prefix `nucleus-session`
expects, and `collider run` starts that session on the seat, under Valgrind,
the validation layer, or a sanitizer on request. `collider run --profile`
adds `tracy.receivers`, built from the Tracy gitlink with CPM's sources
pinned, records the session, and summarizes its zones, frame-budget
overruns, and plots. The default runtime and the receivers are catalog
tasks CI builds; starting a session needs a seat, so it stays a developer
check. The runtime prebuilts land as NitroUI lands them.

## Phase 7 — Share storage safely and hand off contributor products

Each checkout admits one executing command with `flock`. Downloads, Git
objects, and products are content-addressed in the account cache under
`~/Library/Caches/Nucleus/Collider` on macOS and the XDG cache directory's
`nucleus/collider` on Linux. Tool scratch belongs to a checkout, role, and
configuration. Publish completed entries atomically. Hold a kernel-backed
shared lease while an entry is being installed or used. Reclamation requires
exclusive ownership of that entry, including the transition from lookup to
use. After execution, reclaim idle entries in LRU order toward one byte
budget, and retry deferred reclamation after active users finish. `cache
prune` respects the same ownership. Inspection can run during a build.

Contributor jobs read protected-main products anonymously. For a changed
foreign product, hand its manifest, digests, and payload to the dependent job
as an artifact of the **same contributor run and revision**. This also carries
changed role-specific manifest metadata. Imported results stay scoped to that
run. Trusted publishing and release assembly accept only the protected-main
evidence required by the [CI architecture](ci-architecture.md).

Current evidence. `internal/cache` is the one account cache store:
downloads, per-commit Git repositories, product payloads, and installed
Android Swift SDKs are entries named by content, installed into a staging
path and renamed into place under an exclusive lease, used under a shared
one, and reclaimed least recently used first toward one 32 GiB budget after
every command that fills the cache. Two users that find an entry missing
release their shared leases before installing, so they cannot deadlock.
`collider cache usage` lists the entries and `collider cache prune
[--budget]` reclaims on request. Tests show one install across sixteen
concurrent users and that pruning skips a leased entry until its release. An
entry stages beside itself under its own exclusive lease, so an installer
that dies leaves staging only that entry's next installer or a prune can
remove; a test kills an owner process holding one entry and installing
another, and the next prune reclaims both while the next user installs
afresh.

A run that cannot publish shares instead: `collider build --share-with-run`
stores each result this job executed under the declared toolchains, and
each failure, as an artifact of the GitHub Actions run, through the results
service the artifact actions use while the run is in progress. Awaiting jobs
poll the run's artifacts beside the store and stage each shared payload only
after verifying it against its descriptor. Sharing never combines with
`--publish` or `--reproduce`, so shared bytes never reach the product store
or the account cache. Tests show a macOS planner resolving a Linux job's
unpublished result from the run, failing without it, stopping with the Linux
job's reason when it failed, and refusing an altered payload. Two worktrees sharing one account cache on a real
build, and a pull request exercising the contributor chain, remain.

**Gate.** Run two worktrees while one builds and the other cleans or exceeds
its cache budget, then kill an owner and verify that its unused entries become
reclaimable. A contributor run that changes a Linux SDK payload builds the
macOS sample against those new bytes with read-only permissions. It leaves the
product store untouched.

## Phase 8 — Replace the Swift Collider

The Go program becomes Collider. The installed `collider` shim runs it, the
two Swift Collider packages leave the repository, and "Go" leaves its name:
the launcher is `tools/collider`, the CI check job is `collider`, and every
document, skill, and message calls it Collider. Linux package production
leaves with the Swift Collider and returns as tasks in Phase 9.

The full hosted sweep, cross-role consumers, contributor verification, the
protected-main admission boundary, and hygiene run on Collider. Every
cross-role consumer resolves its verified inputs on a fresh host, and new
task keys get products through ordinary execution on the owning role.
Protected main keeps publishing products to the product store. SDK
publication does not return here: the release is assembled and checked on
every sweep, and Phase 7 of the
[Nucleus frameworks plan](nucleus-frameworks-plan.md) publishes it, with
the samples' builds against each version, once the SDK ships frameworks.

Agent skills kept in the checkout are generated trees like the bindings, so
they need no commands of their own. `collider generate collider-skill`
renders the Collider skill from the Cobra command tree, and its
generated-source check fails a command change that leaves the skill behind.
`collider generate swift-cxx-interop` renders that skill from a pinned
`swiftlang/swift-org-website` commit; updating it bumps the pin. Neither
check reads the network or follows an upstream branch. Update every caller
and document that names the Swift grammar. Remove the two Swift Collider
packages, obsolete host helpers, launcher fingerprint and executable cache,
and their hygiene rules. Update the root agent guide and setup instructions.

`collider diagnostics collect` gathers the current checkout and attempt and
runs after the Collider process that produced them has died. It scrubs and
bounds run records, captures eligible macOS crash reports, reports omissions,
and uploads independently of the job outcome under the
[diagnostic artifact contract](ci-diagnostic-artifacts-contract.md).

Update the [Collider architecture](collider-architecture.md), absorb its
storage contract, and align the CI,
hosted, contributor, and Linux distribution documents with the verified
behavior. Remove the superseded Swift architecture simplification,
derived declarations,
planning latency, and
prebuilt native dependencies plans and
their references.

**Gate.** No Swift Collider source remains, and no document, workflow, or
message names "Go Collider". A full protected-main sweep passes from cold
product state. A second sweep on fresh runners at the same revision completes
in under five minutes from admission and reports each fetch, execution, and
explicit always-run reason. A third sweep with one changed leaf executes the
predicted tasks and demonstrates where invalidation stops. Release assembly
consumes the verified artifacts without rebuilding. Kill Collider mid-task in
a hosted check and inspect the uploaded bundle for the interrupted run,
scrubbed logs, and an eligible crash report or an explicit omission. Confirm
diagnostics also survive a failure before the task graph starts.

## Phase 9 — Qualify exact packages and preserve their evidence

Build the runtime prefix, payloads, cohort assembly, and lifecycle checks.
[nFPM](https://nfpm.goreleaser.com) builds the Debian, RPM, and Arch packages
in process from one package description per payload. A cohort names the
immutable package digests. Each qualification is an ordinary result task
whose inputs identify the exact candidate cohort, previous cohort for an
upgrade or downgrade, distribution image, architecture, capabilities, and
test procedure. Its result records what passed. Release assembly verifies
that the required results cover the exact bytes it will distribute. Physical
GPU, DRM, and benchmark evidence stays tied to the tested products and the
actual hardware under the [hosted CI plan](hosted-ci-plan.md).

Prune GHCR by reachability. Retain the products referenced by protected-main
revisions in the last 90 days, the latest green sweep, published releases,
and supported rollback cohorts. Record those roots durably as immutable
manifest digests, including hits reused from previous runs. Follow them to
the required products, layers, qualification results, and attestation
referrers. Protect in-flight publications. A missing or incomplete root
inventory stops deletion. The scheduled collector reports the proposed
deletions before its first destructive run.

**Gate.** On each distribution, install, upgrade, downgrade, remove, and
reinstall the exact cohort. Reject evidence for another package digest,
baseline, or distribution. Exercise collection on an isolated registry
containing an old release, a rollback cohort, a shared dependency, an
unreferenced product, and an interrupted upload. Re-fetch retained products
and verify their attestations and qualifications after collection. Compare the
production dry run with the retained release inventory before enabling it.

## Phase 10 — Use hosted concurrency where it shortens the build

Use Phase 8 run records to compare cold, unchanged, and leaf-change sweeps.
Measure queue and setup time, CPU, peak memory, compiler-cache transfers,
attestation work, and time on the critical path. Move portable work off macOS
where its inputs and consumers permit. Split a role into matrix jobs only
where independent work saves more elapsed time than the extra setup and
product transfers cost. Generate shard selection from the same task graph.
Keep compiler-cache writes within the repository budget and restrict shared
cache writes to protected main.

Run 48380953842 measured the serial layout: a cold sweep took 50 minutes
because every job waited for all of `products-linux` (16.7 minutes, its
tasks run one at a time), and the Linux test job built three configurations
in turn. The concurrent layout lands with these changes:

- One command runs independent tasks at once in one execution session, all
  sharing the host's slots, with at most one exclusive action at a time.
- `--publish` signs each product as it publishes it: an in-toto SLSA
  provenance statement, signed with an ephemeral key Fulcio certifies for the
  job's OIDC identity and logged in Rekor, attached as the manifest's
  referrer and verified before the task completes. No workflow step signs.
- The workflow names no task. `collider ci jobs` plans every hosted task in
  one job and divides them among jobs by role and build group (a test
  configuration, a sanitizer, the Android toolchain, the development
  runtime), so each job builds one tree and every task falls in exactly one
  job. A portable task, which reads no role's tools, belongs to the job of
  its first need that has a role, and the others await it. A task that needs
  hardware no hosted runner has names it and stays out. Only the jobs with
  work run, so an unchanged push ends after the planning job.
- No role assembles another's products: each platform's SDK slice, consumer
  test, and release check depend only on its own role's prebuilts, and the
  release join is the one task that reads both, so no job needs a role change
  in its dependency chain.
- On protected main every planned job starts at once with `--await`: it
  executes the tasks it names and waits for every other product, which the
  job naming it publishes. A job that cannot produce a named task records the
  failure for the run attempt in the product store, and the jobs awaiting it
  stop with that reason. A pull request, which cannot publish, runs the same
  jobs at once and exchanges products and failures through the run's
  artifacts.
- Every job must derive the keys the planning job derived, so a disagreement
  between roles fails at the task it concerns. That replaces the separate
  read-only verification and comparison jobs; the Reproduce workflow still
  rebuilds and compares every product on dispatch.
- A Linux test product runs with `--skip-build` after its runner target is
  built.

**Gate.** Record before-and-after timings for the same workloads, with
equivalent runner and cache conditions. Keep the simplest job layout that
improves the measured critical path and still meets the unchanged and
changed-input gates. A single job per role is a complete outcome when it
wins that comparison.

The [complete failure reporting](collider-complete-failure-reporting-plan.md),
[contributor CI](contributor-ci-plan.md), and
[Linux distribution](linux-package-distribution-and-update-plan.md) plans
retain ownership of their product and qualification gates. Recheck the
remaining phases against each completed phase's evidence before proceeding.
