# Collider Go rebuild plan

Status: active. Phases 1 and 2 are complete. Phase 3 is in progress.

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
ownership for interactive children and the one-hour silence bound.

A run writes its plan, task events, logs, and summary to
`.nucleus/runs/<run>/`. Keep active runs, the latest 20 completed runs, and
the latest failure. Record interrupted runs after process death. Implement
`status`, `runs`, `logs`, and `doctor` first. Preserve the TTY, append-only,
machine-output, and Actions reporting contracts, including credential
scrubbing, safe workflow annotations, and per-task failure groups.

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
  the same values that drive execution. Include the source digests of the
  action implementation and the shared helpers that shape its outputs or
  verdict. Group those files by responsibility so a console edit leaves
  package keys alone. Carry forward the explicit recipe revision where an
  existing native-prebuilt fingerprint requires it. Expose the individual
  inputs and consumed digests through `--explain-identity`.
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
job signs once with `subject-checksums`, and `collider product attach-proof`
attaches that bundle to every subject as a referrer. The verifier reads it in
process.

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

Phase 3 removes the temporary boundaries this phase consumed. It builds the
Linux Skia prebuilt in Go, which retires `product.StageTree` and the
`skiaLinuxPrebuilt` entry in `collider/prerequisites.json`. It builds the
XCFramework as an ordinary task. A consumer fixture replaces `sdk.check`.

## Phase 3 — Build the catalog and prove local and contributor behavior

Build the Go catalog from first principles in dependency order using the
Phase 2 contracts. The Swift Collider is a reference for what the repository
builds, not a parity target. Each recipe is judged by its own outputs and
checks. Cover Skia
DEPS and native prebuilts (Skia, Hermes, React Native C++), CEF, Wayland and
Vulkan generation, the Swift Android SDK and Android library, Linux build and
test lanes including DRM, macOS native SDK and tests, the SDK source closure,
XCFramework, Linux artifact bundle, DocC, release assembly and consumer
fixtures. Include sanitizers, benchmarks, and the development runtime and
profiling commands. Build the React Native work that exists at this phase under
the [NitroUI platform plan](nitro-ui-platform-plan.md).

Keep acquisition separate. Downloads resume and verify pinned digests. Bun,
SwiftPM, and Skia resolve or fetch pinned dependencies before offline builds.
Every Linux build command without declared network access runs under
`bwrap --dev-bind / / --unshare-net`. Distribution image jobs receive their
inputs from host acquisition. Preserve the native-prebuilt path that needs
only gitlinks and skips the native source checkout on a hit.

Each checkout admits one executing command with `flock`. Downloads and
products are content-addressed in the account cache under
`~/Library/Caches/Nucleus/Collider` on macOS and the XDG cache directory's
`nucleus/collider` on Linux. Tool scratch belongs to
a checkout, role, and configuration. Publish completed entries atomically.
Hold a kernel-backed shared lease while an entry is being installed or used.
Reclamation requires exclusive ownership of that entry, including the
transition from lookup to use. After execution, reclaim idle entries in LRU
order toward one byte budget. Retry deferred reclamation after active users
finish. Component clean and account cache prune respect the same ownership.
Inspection can run during a build.

Contributor jobs read protected-main products anonymously. For a changed
foreign product, hand its manifest, digests, and payload to the dependent job
as an artifact of the **same contributor run and revision**. This also carries
changed role-specific manifest metadata. Imported results stay scoped to that
run. Trusted publishing and release assembly accept only the protected-main
evidence required by the [CI architecture](ci-architecture.md).

**Gate.** On both roles, every lane runs its declared tests and a filtered
run records a distinct result. Generated sources match the committed copies.
The SDK release carries the files its manifest declares, and real consumer
fixtures build and run against it. A rerun at the same revision reproduces
each product's output digests. Run two worktrees while
one builds and the other cleans or exceeds its cache budget, then kill an
owner and verify that its unused entries become reclaimable. A contributor
run that changes a Linux SDK payload builds the macOS sample against those
new bytes with read-only permissions. It leaves the product store untouched.

## Phase 4 — Qualify exact packages and preserve their evidence

Port the runtime prefix, payloads, Debian, RPM and Arch adapters, cohort
assembly, packaging helpers, and lifecycle checks. A cohort names the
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

## Phase 5 — Replace the Swift Collider

Switch the installed shim to Go. Restore the full hosted sweep, cross-role
consumers, contributor verification, SDK assembly and publication, and
hygiene with Go Collider. Restore the protected-main admission and
publication boundaries. Remove the role-index
handoff once **every** cross-role consumer resolves its verified inputs on a
fresh host. New task keys get products through ordinary execution on the
owning role. Budget for the first cold sweep.

Provide component and lane selectors, dry run, task and graph
inspection, identity explanations, rebuild and reproduction checks, run and
log inspection, and component clean. Generate the Collider skill from the
Cobra tree and verify it in Go tests. Update callers and the command reference
together for deliberate grammar changes. Run `gofmt`, `go vet ./...`, and
`go test ./...` from the module, covering platform-specific code on each
role. Remove the two Swift Collider packages, obsolete host helpers, launcher
fingerprint and executable cache, and their hygiene rules. Update the root
agent guide and setup instructions.

Simplify diagnostic selection to the current checkout and attempt. Keep a
collector runnable after the Collider process dies. It scrubs and bounds
run records, captures eligible macOS crash reports, reports omissions, and
uploads independently of the job outcome under the existing
[diagnostic artifact contract](ci-diagnostic-artifacts-contract.md). Replace
the current collector only when the replacement passes those tests.

Update the [Collider architecture](collider-architecture.md), absorb its
[storage contract](collider-build-storage-architecture.md), and align the CI,
hosted, contributor, and Linux distribution documents with the verified
behavior. Remove the superseded [Swift architecture simplification](collider-architecture-simplification-plan.md),
[derived declarations](collider-derived-declarations-plan.md), and
[planning latency](collider-planning-latency-plan.md) plans and their references.

**Gate.** A full protected-main sweep passes from cold Go product state.
A second sweep on fresh runners at the same revision completes in under five
minutes from admission and reports each fetch, execution, and explicit
always-run reason. A third sweep with one changed leaf executes the predicted
tasks and demonstrates where invalidation stops. Release assembly consumes
the verified artifacts without rebuilding. Kill Collider mid-task in a hosted
check and inspect the uploaded bundle for the interrupted run, scrubbed logs,
and an eligible crash report or an explicit omission. Confirm diagnostics
also survive a failure before the task graph starts.

## Phase 6 — Use hosted concurrency where it shortens the build

Use Phase 5 run records to compare cold, unchanged, and leaf-change sweeps.
Measure queue and setup time, CPU, peak memory, compiler-cache transfers,
attestation work, and time on the critical path. Move portable work off macOS
where its inputs and consumers permit. Split a role into matrix jobs only
where independent work saves more elapsed time than the extra setup and
product transfers cost. Generate shard selection from the same task graph.
Keep compiler-cache writes within the repository budget and restrict shared
cache writes to protected main.

**Gate.** Record before-and-after timings for the same workloads, with
equivalent runner and cache conditions. Keep the simplest job layout that
improves the measured critical path and still meets the unchanged and
changed-input gates. A single job per role is a complete outcome when it
wins that comparison.

The [native prebuilt](prebuilt-native-dependencies-plan.md),
[complete failure reporting](collider-complete-failure-reporting-plan.md),
[contributor CI](contributor-ci-plan.md), and
[Linux distribution](linux-package-distribution-and-update-plan.md) plans
retain ownership of their product and qualification gates. Recheck the
remaining phases against each completed phase's evidence before proceeding.
