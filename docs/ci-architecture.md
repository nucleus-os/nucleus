# CI Architecture

Every CI job runs on a GitHub-hosted runner. No machine the project owns runs
an Actions runner, holds a builder account, or keeps state a CI job depends on.
Collider runs in-process in the invoking account against that account's own
store on every machine, CI included.

## Build Roles

Every Collider task belongs to exactly one build role:

- **macOS arm64** runs host-native work: Collider's own tests, core's macOS
  and Metal tests, the XCFramework, the SDK documentation, and the SDK
  release. It runs no containers.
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
verified only under the [contributor CI plan](contributor-ci-plan.md), on
standard runners like protected main, but never with its product-store write
access or attestation identity.

A Markdown-only push starts no run. Every admitted push shares one concurrency
group and cancels the run in flight; a dispatch keeps a per-revision group.

Verification jobs persist no checkout credentials and receive no repository,
signing, or publication secret. Their job token can read the revision, write
the product store, and create artifact attestations, and nothing else. SDK and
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
identity, each with a GitHub artifact attestation naming `ci.yml` on
`refs/heads/main`. Before a task executes, Collider looks up its identity,
verifies the attestation offline against that workflow and ref, and imports
the product; a hit executes nothing. A product that fails verification is
ignored and the task builds locally.

Only protected-main verification jobs publish, when `NUCLEUS_PRODUCT_PUBLISH`
is set. Everyone else reads anonymously: other jobs of the same run, later
runs, developers, and pull requests. No persistent workspace, incremental
build tree, or machine store exists in CI. Compiler caches persist through the
Actions cache, keyed by role part and toolchain, and never decide currency:
the ccache directories and Swift's content-addressed compilation cache, which
Collider's task environment turns on for every SwiftPM build through
swift-build's environment-read feature flags.
A run's summary counts the tasks it fetched apart from those it executed, so
it shows whether the store spared the work.

## Jobs

- `admission` admits the revision.
- `native-deps-linux` and `native-deps-macos` install each role's prebuilt
  third-party native dependencies with `collider bootstrap native-deps`, a
  product fetch keyed by each prebuilt's fingerprint rather than the runner
  image. Only on a miss do they run `collider build native-deps` and then the
  bootstrap again, which build the missing prebuilts from source, install, and
  publish them. Each role's verify jobs
  wait for its job and never build third-party native code; the
  [prebuilt native dependencies plan](prebuilt-native-dependencies-plan.md)
  defines the fingerprint and the producer and consumer split.
- Each role verifies in parallel parts. `verify-linux-dependencies` and
  `verify-macos-dependencies` run `collider verify all --partition dependencies`:
  every task the role's leaves consume, such as the native SDKs, sources, and
  downloads. The `verify-linux` matrix (four shards) and the `verify-macos`
  matrix (two shards) then run `--partition <index>/<count>`. Each shard
  executes its round-robin share of the role's leaves, where the package tests
  are, and fetches the dependencies part's products from the store. Linux jobs
  run on the standard `ubuntu-26.04` runner with `vkms` loaded for `gpu-drm`;
  macOS jobs run on the standard `xcode-27` runner. The Linux dependencies job
  also runs the Swift formatting and Collider skill checks, with the pinned
  toolchain's swift-format, which formats as Xcode's of the same Swift release
  does; the macOS dependencies job runs the protected-main source assertion. Every part attests what it publishes and uploads its part of the
  role's index.
- `cross-role-linux` and `cross-role-macos` wait for both roles and run
  `collider verify all` with one `--other-role-index` for each of the other
  role's parts: the tasks that consume the other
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
