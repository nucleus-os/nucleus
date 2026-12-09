# Contributor CI Plan

Status: active. Phase 1 runs the Go Collider checks on every pull request;
its fork gate, and the full hygiene sweep that returns with the
[Go Collider rebuild](collider-go-rebuild-plan.md)'s cutover, remain. Phase 3's
product chain is in `ci.yml`, and Phases 2 through 4 follow the cutover.

## Invariant

A pull request from anyone is verified before it is merged, and its code runs
only on standard GitHub-hosted runners. No machine the project owns executes
code the maintainer has not reviewed, and no pull request reaches a larger
runner or writes the product store.

Contributor verification is advisory. It catches what an honest contributor
broke, quickly and at no cost to the project. The maintainer's review at merge
admits code to protected main, and the protected-main sweep that follows is the
gate. Hardware the hosted runners cannot evidence is qualified by hand, as for
every revision of `main`. When the maintainer wants hardware evidence before
merging, they check out the reviewed pull request in their own development
account, as they would before running any code.

A pull request runs the same role jobs protected main runs, on standard
runners instead of larger ones:

- the macOS role on `xcode-27`, with the Xcode the image installs;
- the Linux x86_64 role, Android included, on `ubuntu-26.04`, with the
  image's toolchain and packages in Collider's sandbox.

Each job fetches protected main's attested products and compiles only what the
pull request changed. A lane that needs physical hardware, or more than a
standard runner provides, runs only after merge.

## Threat Model

The adversary is anyone who can open a pull request. Build code is native
code: package manifests, macros, plugins, Bun lifecycle scripts, Collider
recipes, test binaries, and shell tools all execute on the runner. The design
keeps every one of them on a runner that GitHub discards after the job:

- **Larger runners.** A fork pull request runs its own copy of the workflow, so
  it can name any runner label. The larger-runner groups admit only
  `.github/workflows/ci.yml` on `refs/heads/main`, so a rewritten workflow that
  targets them starts no job. No self-hosted runner exists.
- **Credentials.** Workflows triggered by `pull_request` from a fork receive a
  read-only token and no secret, so they cannot push to the product store or
  attest anything. No contributor workflow uses `pull_request_target`.
- **Caches.** A pull request writes GitHub Actions cache entries only in its
  own scope and reads the base branch's, which only protected main's sweep
  writes. A pull request therefore cannot poison another pull request's cache
  or main's.
- **Products.** Pull request jobs fetch only products protected main attested,
  and verify each attestation before use.
- **Abuse.** GitHub requires approval before a first-time contributor's
  workflows run.

Residual risks are accepted and stated:

- A contributor's result can be forged, so it is never a merge gate on its own.
- A regression that only physical hardware or a larger runner exposes is found
  after merge.

## Current State

During the [Go Collider rebuild](collider-go-rebuild-plan.md), the Swift-era
`contributor-verification` workflow is retired. `.github/workflows/ci.yml`
runs the Go Collider checks on every pull request, and its
`contributor-linux`, `contributor-macos`, and `contributor-linux-consumer`
jobs build the protected product chain with read-only permissions, handing
the products a pull request changes between them as artifacts of the run.
No fork has exercised the gate yet. The hosted `xcode-27` and `ubuntu-26.04`
runners already build the samples against the published SDK, and the hosted
`hygiene` job checks the React Native workspace and shell scripts.

## Phase 1: Check Every Pull Request on Hosted Runners

`ci.yml`'s `collider-go` job runs on every pull request, on `ubuntu-26.04` and
`xcode-27`: `tools/check-hygiene.sh go`, the Go tests under the race detector,
and `collider setup` against each role. At the cutover, a Linux job runs every
hygiene section over the whole tree, as the pre-push hook does over a push.

GitHub's approval for first-time contributors is enabled.

Gate: a pull request from a fork runs every job after first-time approval. A
fork pull request that rewrites any workflow to target a larger-runner group
starts no job there.

## Phase 2: Fit the Role Jobs to Standard Runners

On a standard `xcode-27` and `ubuntu-26.04` runner, fetch the products of
main's tip that each role consumes and build a representative pull request's
change. Record, for each role and
lane:

- the free disk left after the fetch and after the build;
- its wall time, cold and with compiler caches restored.

A lane that does not fit the disk or the six-hour job limit is declared
post-merge for pull requests.

Gate: the measurements and the resulting lane assignment are recorded here.

## Phase 3: Run the Role Jobs on Pull Requests

`contributor-linux`, `contributor-macos`, and `contributor-linux-consumer` run
protected main's product chain with read-only permissions. They read the
product store anonymously, and a product the pull request changes travels to
the dependent jobs of the same run as a handoff artifact (`collider build
--export-handoff` and `--handoff`), never through the store. The test lanes
join them: the Linux lanes, `gpu-headless` on lavapipe, and Android on the
Linux role, and the macOS core lanes, excluding what Phase 2 declared
post-merge and `gpu-drm`, which runs on hardware. Compiler caches persist
through the GitHub Actions cache, keyed by lane and toolchain. Each job's
summary lists the lanes it left for after merge.

Gate:

- A pull request that changes NucleusUI runs the macOS lanes.
- One that changes the compositor runs the Linux lanes.
- One that changes the Android library builds Android on the Linux role.
- One that changes a Linux SDK payload builds the macOS consumer against
  those bytes, handed off within the run.
- Each fetches every product of its merge base that it did not change.
- A pull request's cache writes are invisible to every other pull request.

## Phase 4: Check the Samples Against the Pull Request's SDK

The samples compile only against a complete SDK distribution, so they wait for
the role jobs that produce one. The macOS job builds the pull request's SDK
release. A pull request cannot write the product store, so the Linux job hands
the Linux products the release consumes to the macOS job as Phase 3's
handoff. A following job on a fresh `xcode-27` runner assembles that release into a local
`nucleus-sdk` repository:

- Its manifest names the binary artifacts by path.
- It is tagged with the version after the latest published one.

A SwiftPM mirror in the check's own configuration redirects the samples'
`nucleus-sdk` dependency to that repository, so `tools/check-samples.sh`
accepts a local SDK repository in place of a published version. The Linux
samples follow once Phase 7 of the
[Swift SDK distribution plan](swift-sdk-distribution-plan.md) exports the Linux
SDK. Nothing reaches the `nucleus-sdk` repository, its releases, or its
documentation site.

Gate: a pull request that changes a public API a sample uses fails its samples
check, and leaves `nucleus-sdk` untouched.

## Explicit Non-Goals

- Do not run contributor code on a larger runner or on any machine the project
  owns.
- Do not use `pull_request_target` or any secret for contributor verification.
- Do not treat a contributor result as a merge gate or a release input; only
  the protected-main sweep is either.
- Do not let contributor runs write the product store, publish, sign, or
  attest anything, or fetch from the store anything protected main did not
  attest. A product a contributor run builds, its SDK release included, exists
  only inside that run.
