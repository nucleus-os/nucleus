# Collider Go Rebuild Plan

Status: active. No phase has started.

## Invariant

Collider is a Go program that orchestrates Nucleus's builds, tests, and
releases on GitHub-hosted runners and on developers' Macs and Linux machines.
It changes as often as the repository does, so changing it costs nothing to
deploy: the `collider` command builds itself through Go's content-addressed
build cache, which answers in a fraction of a second when nothing changed and
in seconds when something did, on every machine and in every CI job. No
fingerprint, cached executable, or setup step stands between an edit to
Collider and its next run.

Collider orchestrates; tools build. SwiftPM, xcodebuild, CMake, Ninja, GN,
Bun, and the distribution packagers keep their own graphs and incremental
state. A Collider task is a coarse boundary around one of them.

A task is identified by the content of the paths it declares it reads, taken
from Git, and by declared environment facts: the role, the operating system
release, and the pinned toolchains. Collider never measures the host to
identify a task. Any machine can therefore compute the identity of any task of
either role and fetch its product. Host facts are checked by `collider doctor`
and recorded beside results, not hashed.

Remote state is GitHub's. Products and test results live in GHCR as OCI
artifacts whose attestations are attached as OCI referrers and verified in
process. Run evidence is a workflow artifact, and compiler state is the
Actions cache. Machines share nothing else. Local state is one run directory
per checkout and one per-account cache held under one size bound.

GitHub Actions schedules work across machines; Collider schedules it within
one.

## Why

Collider is 50,310 lines of Swift source and 21,888 lines of tests. It changed
in 129 commits over the two weeks before this plan, and a CI run of any of
those revisions builds the Collider executable from scratch in every job.
"Set up Collider" took 198–332 seconds per verify job across runs 48222798514,
48225726040, 48233138184, 48237474068, and 48240516741, before any Nucleus
work began. Locally on the M2 Ultra, a one-file edit rebuilds in about 3
seconds. An interface change to `ColliderCore` takes 12 seconds for the
executable and 34 seconds for the test build, and a cold build takes 25
seconds. Every new clone, worktree, and Xcode update pays the cold build.

Much of the engine served the self-hosted era, and hosted runners leave it
without a purpose:

- a local envelope, provenance, qualification, and trust-domain store parallel
  to the GHCR product store;
- nine storage classes with retention planning and generation stores;
- nested kernel locks with holder records written for a root-owned machine
  lease;
- scheduler lanes, critical-path priority, and duration estimates tuned for
  one large machine;
- run retention partitioned by source authority;
- a protected-main source assertion that `actions/checkout` already
  guarantees;
- a diagnostics collector that selects runs from a shared store;
- catalog stages and discovered inputs serving one caller;
- the launcher's own source fingerprint.

The GHCR store, which is the part that matters, has its own defects:

- nothing prunes GHCR;
- verification shells out to `gh`, which setup does not install, so a machine
  without it silently builds everything;
- verifications run one at a time.

Go builds and type-checks this kind of program in seconds, and the Ubuntu
26.04 and macOS 26 runner images carry Go 1.25 through 1.27.
`golang.org/x/sys/unix` and `github.com/creack/pty` provide what
`ColliderPlatformC` implements in C: `flock`, `clonefile`, `renamex_np`,
`renameat2`, process groups, terminal size, and pseudo-terminals.

## What Collider Does

The rebuilt Collider performs exactly this work.

- **Commands.** `setup`, `doctor`, `bootstrap`, `build`, `test`, `verify`,
  `generate` and `adopt`, `package sdk`, `package linux-runtime`, `run`
  (Linux), `check` (sanitizers), `benchmark`, `status`, `runs`, `logs`,
  `clean`, and `skill`. The grammar keeps today's selectors and lanes, so
  documents and muscle memory carry over.
- **Components.** Each one drives its tools:
  - prebuilt native dependencies (Skia, Hermes, the React Native C++ core),
    fetched by fingerprint and built only on a miss;
  - the Skia DEPS checkout and builds;
  - the macOS native SDK and its test bundles;
  - SDK packaging (XCFramework, Linux artifact bundle, source closure, DocC,
    release bundle, consumer fixtures);
  - the Linux build and test lanes, the release gate, and the compositor DRM
    tests;
  - CEF distributions;
  - Wayland and Vulkan generation and verification;
  - the Swift Android SDK and the Android library;
  - the Linux runtime, its distribution packages, and their lifecycle
    qualification;
  - the development runtime and profiling tools behind `collider run`;
  - sanitizers and benchmarks.
- **Reuse across machines.** A task whose identity has an attested product or
  passing result is not run again, on CI or on a developer machine.
- **Offline Linux actions.** Every Linux command without declared network
  access runs in its own network namespace.
- **Reporting.** A live terminal view, durable per-task logs, a failure
  summary, and GitHub Actions groups, annotations, and a step summary.

## Decisions and Their Costs

- **Go, with few dependencies.** The dependencies are:
  - `oras.land/oras-go/v2` for OCI;
  - `github.com/sigstore/sigstore-go` for attestation bundles;
  - `golang.org/x/sys`, `golang.org/x/term`, and `golang.org/x/sync`;
  - `github.com/creack/pty`;
  - `github.com/spf13/cobra` for the command tree the skill is generated from.

  Go's types are weaker than Swift's: it has no enums with payloads, it has
  nil, and nothing forces a caller to handle an error. The design keeps data
  flat (a task is a struct of names, paths, and arguments), and hygiene runs
  `gofmt`, `go vet`, and `go test`. The repository gains a third language
  beside Swift and TypeScript.
- **Recipes are Go code.** As today, build definitions are ordinary code with
  no build language or rule ecosystem. A recipe declares tasks: a name, a
  role, the paths it reads, the arguments that shape it, whether it needs the
  network, whether it saturates the machine, its outputs, and a function that
  runs it.
- **Identity comes from declarations.** A task's digest is SHA-256 over:
  - its name and declared arguments;
  - the Git object IDs of its declared input paths;
  - the digests of the products it consumes;
  - its declared environment: role, OS release, the toolchains pinned in
    `swift-sdk/toolchain-inputs.json`, the selected Xcode, and the package
    names in `tools/linux-packages.txt`.

  How the digest is computed:
  - **Clean checkouts.** CI's are clean, so `git ls-tree` answers in
    milliseconds.
  - **Dirty development trees.** These add `git status --porcelain=v2 -z` and
    `git hash-object` for the changed paths only.
  - **Swift tasks.** Their inputs are the target closure, read from one
    `swift package dump-package` per manifest set and cached by the manifests'
    digest, plus `Package.resolved`.

  The cost is that an Ubuntu package update on the runner image no longer
  invalidates products. Ubuntu's stable-release updates keep ABI, and moving
  the baseline is an explicit edit to a declaration. In return, a Mac computes
  Linux identities and fetches Linux products directly. Role indexes, their
  artifacts, and the `linux-host.environment` task are deleted.
- **Tools own local incrementality.** There are two kinds of task:
  - **Build-tree tasks** (`swift build` into a local scratch, Ninja builds)
    always invoke their tool, which is incremental. CI skips such a task only
    when every task that consumes it is already satisfied.
  - **Result tasks** (tests, checks, packaging, prebuilts, downloads, SDK
    artifacts) are skipped when their identity has a passing result locally or
    an attested one in GHCR. `--force` reruns them.
- **One remote store.** `ghcr.io/nucleus-os/products:sha256-<digest>` holds one
  OCI manifest per task: output layers plus a result record as the config.
  - **Attestation.** Protected-main CI alone publishes, and attests with
    `actions/attest` and `push-to-registry`, so the attestation is an OCI
    referrer of the manifest.
  - **Verification.** Collider fetches the referrer with the manifest and
    verifies it with sigstore-go against the Sigstore public-good trust root,
    checking the repository, `.github/workflows/ci.yml`, and `refs/heads/main`.
    Verification needs no `gh` and no GitHub API call, so the `GITHUB_TOKEN`
    limit of 1,000 requests an hour never applies, and verifications run in
    parallel.
  - **Pruning.** A scheduled workflow deletes versions older than 30 days
    unless the newest green protected-main run's tasks named them.
- **Local state is two directories.**
  - **The run directory.** `.nucleus/runs/<run>/` in the checkout holds
    `events.jsonl`, one log per task, and `summary.json`. The newest 20 runs
    and the newest failed run are kept.
  - **The per-account cache.** `~/Library/Caches/Nucleus/Collider` on macOS,
    `$XDG_CACHE_HOME/nucleus/collider` on Linux. It holds content-addressed
    `downloads/` and `products/`, and tool scratch directories keyed by
    checkout, role, and configuration. After each command that executes
    tasks, the least recently used entries over one size bound are deleted.
    `collider clean` empties it.
- **One lock.** A command that executes tasks holds `flock` on the checkout's
  `.nucleus/collider.lock`. Stores write through atomic renames, so checkouts
  share them without locking. Inspection commands take no lock.
- **Execution.**
  - **Scheduling.** One process runs one goroutine per running task under
    `errgroup`, limited to the machine's CPU count. A task declared to
    saturate the machine runs alone. There are no lanes, priorities, or
    duration estimates.
  - **Children and cancellation.** Children run in their own process group.
    The first interrupt cancels the run and signals each group with `SIGTERM`;
    the second sends `SIGKILL`. A task silent for an hour is killed with its
    group.
  - **Failures.** A failed task blocks only its dependents, and the run
    reports every failure, as the
    [complete failure reporting plan](collider-complete-failure-reporting-plan.md)
    requires.
- **Offline Linux actions.** Every command without declared network access
  runs under `bwrap --dev-bind / / --unshare-net`. Only acquisition tasks
  declare the network: downloads, `swift package resolve`, `bun install`, and
  the Skia DEPS fetch. macOS has no enforcement; the Linux job guards the
  shared store.
- **Reporting.**
  - **Terminal.** A TTY gets a bounded live region of running tasks; other
    output is append-only.
  - **GitHub Actions** (`GITHUB_ACTIONS=true`). Each task's output streams
    with its task prefix, a failed task's log follows in one group, and
    compiler and test failures become `::error` annotations with file and
    line. The markdown summary goes to `GITHUB_STEP_SUMMARY`.
  - **Machine output.** Only inspection commands have it, through `--json`.
    Run records stay JSONL, so the deferred [Collider UI](collider-ui-plan.md)
    reads them.
- **CI runs the source.** No job builds or caches a Collider executable. Each
  job runs `collider` from the checkout with the Go that the `toolchain` line
  in `go.mod` pins. An image's own Go fetches that exact toolchain when it
  differs, and a job whose image carries no Go installs it from go.dev by
  checksum. Each job restores `GOCACHE` from the Actions cache, keyed by
  `go.sum` with a prefix restore key, which reuses every unchanged package.
  `collider setup` replaces the Ubuntu-package half of `collider-setup.sh`. On
  a developer machine, `collider-setup.sh` installs the pinned Go when it is
  absent, installs the shim, and runs `collider setup`.
- **Collider's own tests are `go test ./...`.** They run in the hygiene job
  and at the start of the macOS job, which covers macOS-only code. They are
  not tasks in the graph.
- **Linux packaging stays verified.** The packages are plain tasks: payload,
  family adapters, cohort, and lifecycle qualification, producing products
  and results in the one store. The attestation is their provenance.
  `ProductArtifactEnvelope`, qualification records, trust domains, and
  generation stores are not carried.
- **The skill is generated from the command tree.** A Go test compares the
  checked-in skill with what `collider skill generate` writes.

## Phase 1: The Go Core and the Development Loop

Create the Go module at `collider/`, with `go` and `toolchain` lines and
`cmd/collider`, and the launcher the shim switches to in Phase 5:
`go build -o <cache>/bin/collider ./collider/cmd/collider` followed by `exec`.
`collider-setup.sh` installs the pinned Go when it is absent. Build:

- the task graph;
- the executor: process groups, cancellation, the silence bound, and running
  past failures;
- the console: terminal, append-only, and GitHub Actions modes;
- the run directory and its retention;
- `status`, `runs`, `logs`, and `doctor`.

Until Phase 5, the Go program runs only as `go run ./collider/cmd/collider`
from the checkout. Nothing in CI or the shim invokes it. A recipe change
during the port lands in the Swift Collider and is ported with its component.

Gate: `go test ./...` passes on macOS and Linux. With Collider unchanged,
`collider status` returns in under 200 milliseconds on the M2 Ultra. After a
one-file change to Collider, the next command starts within 3 seconds there
and within 15 seconds on a 4-vCPU hosted runner.

## Phase 2: Identity and the Product Store

Build:

- Git-derived input digests;
- the declared environment;
- Swift target closures from `dump-package`;
- the local stores and their size bound;
- digest-verified resumable downloads;
- the GHCR client, with sigstore-go verification of referrer bundles;
- the `bwrap` network namespace.

Tests use an in-process OCI registry. The new identity scheme shares nothing
with the Swift Collider's, so every product republishes once after Phase 5.

Gate: on one revision, a Linux task's identity computed on the M2 Ultra
equals the identity the Linux machine computes. Collider verifies an existing
protected-main attestation for an existing GHCR manifest in process, with no
`gh` installed.

## Phase 3: The Components

Port every component listed in What Collider Does except Linux packaging, as
each exists when this phase runs. The React Native recipe follows the
[NitroUI platform plan](nitro-ui-platform-plan.md): only what that plan still
builds is ported. `collider verify --role macos` and `--role linux` run on
developer machines.

Gate: on one revision, the Go Collider's `verify` passes the same tasks on the
M2 Ultra and on a Linux machine as the Swift Collider's. The two tools' SDK
release bundles have the same file list and the same content digests,
excluding recorded build metadata.

## Phase 4: Linux Packaging and Qualification

Port the runtime prefix, the payloads, the Debian, RPM, and Arch adapters, the
cohort, and lifecycle qualification as plain tasks. The three helper
executables become packages of the one Go module.

Gate: the package cohort builds and its install, upgrade, downgrade, removal,
and reinstall qualification passes on a Linux machine.

## Phase 5: Cut Over

1. **Workflows.**
   - The role jobs, the cross-role SDK job, and contributor verification run
     the Go Collider.
   - The Collider executable cache, its save step, and the setup build are
     deleted. `GOCACHE` is restored from the Actions cache.
   - `.nucleus/runs` uploads with `if: always()`.
   - Products are attested with `push-to-registry`.
   - A scheduled workflow prunes GHCR.
   - Hygiene runs `gofmt`, `go vet`, and `go test ./...`.
   - The allowed-actions list gains only what these steps use.
2. **Deletions.**
   - The Swift Collider: `collider/Package.swift`, `collider/Package.resolved`,
     `collider/Sources`, `collider/Tests`, `collider/engine`, and
     `collider/linux-host`.
   - `tools/collider-launcher.sh`; the shim runs the Go launcher.
   - `tools/ci-diagnostics.py` and its test.
   - The broken package-list step of `hosted-runner-probe.yml`.
   - The Collider entries in Swift formatting.
   - The three plans this one supersedes, with every reference to them.
3. **Guides.** `CLAUDE.md` replaces the rule that runs both `swift test`
   packages with `go test ./...` in `collider/`. The Collider skill is
   regenerated.
4. **Documents.**
   - [Collider architecture](collider-architecture.md) is rewritten for the Go
     tool and absorbs [Collider build storage](collider-build-storage-architecture.md),
     which is deleted.
   - The [CI architecture](ci-architecture.md) follows the new workflows.

Gate: a protected-main run passes on the Go Collider. A protected-main run of
an unchanged revision completes in under five minutes from admission, which is
the gate of Phase 8 of the [hosted CI plan](hosted-ci-plan.md).

## Phase 6: Spread Work Across Hosted Runners

The free plan runs 20 concurrent jobs, five of them macOS. A macOS runner has
three M1 cores and 7 GB; a Linux runner has four vCPUs and 16 GB. Measure each
role job's critical path from its run records, then do three things:

- **Shard.** Split independent subgraphs into matrix jobs that
  `collider ci matrix` emits. Each shard runs `collider verify --shard` and
  exchanges products through GHCR.
- **Keep macOS to macOS.** The macOS job keeps only work that must run on
  macOS.
- **Bound the compiler caches.** Only protected-main runs save them, one entry
  per role, and the previous entry is deleted after each save so the
  repository stays inside the free 10 GB.

Gate: the wall-clock time of a full protected-main run is recorded against
Phase 5's baseline. A shard that does not shorten the critical path is merged
back.

## Plans This Replaces

- [Collider architecture simplification](collider-architecture-simplification-plan.md),
  [Collider derived declarations](collider-derived-declarations-plan.md), and
  [Collider planning latency](collider-planning-latency-plan.md) are
  superseded. Their remaining work changes the Swift Collider that Phase 5
  deletes.
- The [hosted CI](hosted-ci-plan.md), [contributor CI](contributor-ci-plan.md),
  [prebuilt native dependencies](prebuilt-native-dependencies-plan.md), and
  [complete failure reporting](collider-complete-failure-reporting-plan.md)
  plans stay active. Their gates run on whichever Collider is current. Their
  behavior is a requirement of this plan, not a phase of it.
