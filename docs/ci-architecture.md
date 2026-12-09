# CI architecture

## Invariant

Every CI job runs on a GitHub-hosted runner. No machine the project owns runs
an Actions runner, holds a builder account, or keeps state a CI job depends
on. Each job starts from an empty runner and carries warm state only as
products fetched by key from the attested product store, and as the Actions
cache entries that save compile time without ever deciding whether a task is
current. [Collider's architecture](collider-architecture.md) defines keys,
the store, and execution.

## Build roles

- **macOS arm64** runs on the standard `xcode-27` runner with the Xcode
  `collider/roles.json` declares: the macOS core tests, the XCFramework, the
  SDK's macOS slice, and its documentation. Suites that need an Apple GPU
  family form the `apple-gpu` lane, which hosted runners lack; it runs by hand
  on a developer's Mac.
- **Linux x86_64** runs on the standard `ubuntu-26.04` runner with swift.org's
  pinned Swift, the declared Ubuntu packages, and the image's Android NDK:
  every Linux and Android task, offline in a bubblewrap sandbox. The
  `gpu-drm` lane needs a GPU render node and runs by hand.

Tasks without a role run in the job of their first need with a role, or in
the Linux role's main job. A task's key names its toolchains by their
declared versions, never by where it ran, so the same revision has the same
keys on every runner and developer machine of a role.

## Events and trust

`.github/workflows/ci.yml` runs for pushes to `main` and for pull requests.
A Markdown-only change starts no run. Each branch or pull request has one
concurrency group, and a new push cancels the run in flight.

A run is protected when it is a push to `refs/heads/main` of
`nucleus-os/nucleus` running `ci.yml` from that ref. Only a protected run's
build jobs get a token that writes the product store and an OIDC token that
signs proofs; the proof binds each product to that workflow and ref, and
every reader verifies it. Jobs persist no checkout credentials and receive no
other secret. A pull request runs the same jobs anonymously: it reads the
store, and its jobs exchange the products it changes, and its failures,
through the run's artifacts, which never reach the store.

## Jobs

- `collider` tests Collider and its launcher on both roles with the race
  detector, and reports each runner against its role.
- `hygiene` runs `tools/check-hygiene.sh` over the whole tree on Linux, whose
  image Swift is the pinned release, so its swift-format formats as every
  developer's does.
- `plan` runs `collider ci jobs`: it derives every key without building and
  divides the tasks that are not hits among jobs by role and build group, so
  every task falls in exactly one job and only jobs with work run. An
  unchanged push ends here.
- `build` is the matrix of those jobs. Each starts at once, executes its own
  tasks, and awaits every other job's products: on the store in a protected
  run, through the run's artifacts in a pull request. Each must derive the
  keys `plan` derived, so roles that disagree on a task's inputs fail at that
  task with both keys. A protected job publishes what it executes.

The Reproduce workflow (`reproduce.yml`), dispatched by hand, rebuilds the
selected products and requires their outputs to match the store's.

SDK publication and the samples' builds against each SDK version are paused
until Phase 7 of the [Nucleus frameworks plan](nucleus-frameworks-plan.md);
every sweep still assembles and checks the SDK release.

## Actions cache

The repository's Actions cache, 10 GB evicted least recently used, holds
only what saves compile time:

- each OS's Go toolchain, module, and build cache, one entry per `go.sum`,
  since Go's build cache reuses what is unchanged within it;
- the SwiftPM build trees of the Linux jobs `collider ci jobs` marks
  `build_cache` (the debug tests, the release gate, and the benchmarks),
  saved by protected main under the revision and toolchain pin unless the job
  was cancelled, and restored by every later run and pull request from main's
  latest, so SwiftPM rebuilds only what changed. Sanitized and runtime trees
  build cold, which keeps the kept trees within the cache.

Each job builds one SwiftPM tree: a configuration that compiles differently,
such as the release gate's testable release build beside the benchmarks'
plain one, is a group of its own, so no two lanes invalidate each other's
tree.

## Diagnostics

Every build job uploads its run records, whatever its outcome. Each failure
appears in the job summary with the end of its log, and compiler errors
become annotations on the changed files. Failure diagnostics follow the
[CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md).
