# CI Architecture

During the [Collider Go rebuild](collider-go-rebuild-plan.md), hosted CI
runs Go Collider checks on macOS and Linux for main and pull requests.
The full verification and publication contracts below resume at Go cutover.
Phase 2 exercises protected-main admission and attestation for the Go SDK
dependency-chain proof.

Every CI job runs on a GitHub-hosted runner. No machine the project owns runs
an Actions runner, holds a builder account, or keeps state a CI job depends on.
Collider runs in-process in the invoking account against that account's own
store on every machine, CI included.

## Build Roles

Every Collider task belongs to exactly one build role:

- **macOS arm64** runs host-native work: Collider's own tests, core's macOS
  tests, the XCFramework, the SDK documentation, and the SDK release. It runs
  no containers. Suites that need a real Apple GPU family form the
  `apple-gpu` lane, which hosted runners cannot run: it runs by hand on a
  developer's Mac.
- **Linux x86_64** runs every Linux and Android task natively at its real
  paths, with swift.org's toolchain at `/opt/swift`, the declared Ubuntu
  packages, the image's Android NDK at `/opt/android-ndk`, and swift.org's
  Android Swift SDK. Each command without declared network access runs in its
  own network namespace, so a build cannot fetch what its identity does not
  name; downloads and SwiftPM dependency resolution are separate,
  digest-pinned or lockfile-pinned tasks. Package qualification in other distributions
  is a workflow matrix of `container:` jobs.

A role plans and executes only its own role's tasks. A task that consumes the
other role's products runs in the cross-role stage after both role jobs: each
role job writes an index of the identities it produced, and the stage fetches
the other role's products by that index. A role never hashes the other role's
tasks, whose tools exist only on that role's hosts, and never builds them; a
product missing from the store fails the run with the task it needed.

A task's identity names what it reads and never where it ran: the toolchain is
named by its pinned release and digest
([`swift-sdk/toolchain-inputs.json`](../swift-sdk/toolchain-inputs.json)),
fixed toolchain paths replace host-resolved ones, and placement-only roots are
canonicalized before encoding. The same revision therefore has the same
identities on every runner and developer machine of a role.

## Event and Trust Contract

`.github/workflows/ci.yml` accepts two events:

1. a push to `refs/heads/main`, which verifies that exact commit; and
2. an owner-authorized `workflow_dispatch` naming an exact commit already on
   protected `main`, which reruns the same graph.

The `admission` job checks the repository, ref, workflow ref, event, and that
the revision is a full commit on `main` before any job checks out source or
runs a repository file. Every other event fails there. Pull requests are
verified under the [contributor CI plan](contributor-ci-plan.md), on standard
runners like protected main, but never with its product-store write access or
attestation identity: the same planned jobs start at once, read the store
anonymously, and exchange the products a pull request changes, and its
failures, as artifacts of the same run, which every job awaits as protected
main's jobs await the store.

A Markdown-only push starts no run. Every admitted push shares one concurrency
group and cancels the run in flight; a dispatch keeps a per-revision group.

Verification jobs persist no checkout credentials and receive no repository,
signing, or publication secret. Their job token can read the revision, write
the product store, and request the OIDC token that signs its proofs, and
nothing else. SDK and
npm publication, release signing, and version reservation run in protected
environments with mutually exclusive identities; no verification job holds
any of them.

## Product Artifacts

A product is the declared outputs of one task, addressed by its task identity.
Its manifest records:

- source and submodule closure identities;
- the producing task identity;
- runner, executor, and artifact platforms;
- toolchain and native SDK identities;
- build configuration and semantic build arguments;
- archive, file-tree, and file digests;
- executable metadata and dynamic-library closure;
- the producer trust domain (`protected-main-ci` for CI); and
- required qualification roles.

Source identity comes from the effective Git-owned file tree, so identical
bytes have one identity before and after commit and in any checkout.
Provenance (base commit, dirty paths, protected-main authority) is recorded
beside it and decides releasability, never cache identity. A test task's
product is its pass record.

Qualification consumes only an immutable product and emits a separate record
bound to its digests. Physical GPU, DRM, scanout, benchmark, and beta-OS
qualification run by hand against protected main's products.

## Product Store

Products live in GHCR under `ghcr.io/nucleus-os/products`, one per task
identity, each proved by a Sigstore bundle attached as the manifest's
referrer: SLSA provenance that the publishing job signs in process with its
OIDC identity, `ci.yml` on `refs/heads/main`, and logs in Rekor. Before a task
executes, Collider looks up its identity, verifies the proof offline against
that workflow and ref, and imports
the product; a hit executes nothing. A product that fails verification is
ignored and the task builds locally.

Only protected-main verification jobs publish, when `NUCLEUS_PRODUCT_PUBLISH`
is set. Everyone else reads anonymously: other jobs of the same run, later
runs, developers, and pull requests. No persistent workspace or machine store
exists in CI. The repository's Actions cache, 10 GB evicted least recently
used, holds only what saves compile time and never decides currency:

- each OS's Go module and build cache, one entry per `go.sum`, since Go's
  build cache reuses what is unchanged within it;
- the SwiftPM build trees of the Linux jobs `collider ci jobs` marks
  `build_cache` (the debug tests, the release gate, and the benchmarks), saved
  only by protected main under the revision and toolchain pin, and restored
  by every later run and pull request from main's latest, so SwiftPM rebuilds
  only what changed since. Sanitized and runtime trees build cold, which
  keeps the kept trees within the cache.

Each job builds one SwiftPM tree: a configuration that compiles differently,
such as the release gate's testable release build beside the benchmarks'
plain one, is a group of its own, so no two lanes invalidate each other's
tree.
A run's summary counts the tasks it fetched apart from those it executed, so
it shows whether the store spared the work.

## Jobs

- `admission` admits the revision.
- Each verify job first installs its role's prebuilt third-party native
  dependencies with `collider bootstrap native-deps`, a product fetch keyed by
  each prebuilt's fingerprint rather than the runner image. Only on a miss does
  it check out the third-party native sources and run `collider build
  native-deps` and the bootstrap again, which build the missing prebuilts,
  install, and publish them before verification reads them. Every job
  otherwise checks out, and runs `collider-setup.sh`, with
  `--without-native-sources` (the list is `tools/native-source-submodules.txt`),
  because fingerprints read only gitlinks; the
  [prebuilt native dependencies plan](prebuilt-native-dependencies-plan.md)
  defines the fingerprint and the producer and consumer split.
- `verify-linux` and `verify-macos` each verify their role in one job,
  `collider verify all`, fetching from the store whatever an earlier run
  already built. CI speed comes from that reuse and from the prebuilts, not
  from splitting a role across runners, which pays setup and fetches once per
  job and competes for runners. `verify-linux` runs on the standard
  `ubuntu-26.04` runner, where `gpu-drm` cannot run for want of a GPU render
  node, and also runs the
  Swift formatting and Collider skill checks with the pinned toolchain's
  swift-format, which formats as Xcode's of the same Swift release does.
  `verify-macos` runs on the standard `xcode-27` runner and runs the
  protected-main source assertion. Each attests what it publishes and uploads
  the role's index.
- `cross-role-linux` and `cross-role-macos` wait for both roles and run
  `collider verify all` with the other role's `--other-role-index`: the tasks that consume the other
  role's products, such as the Linux SDK consumer and the macOS SDK release.
- `sdk-release` waits for both cross-role jobs and assembles the SDK release
  from published products without building anything.
- `hygiene` runs `tools/check-hygiene.sh` over the whole tree.
- `publish-sdk` publishes the SDK from `sdk-release`'s artifact in a protected
  environment.
- `check-samples` and `check-samples-linux` build the public samples against
  the published SDK on each role.

Failure diagnostics follow the
[CI diagnostic artifact contract](ci-diagnostic-artifacts-contract.md).
