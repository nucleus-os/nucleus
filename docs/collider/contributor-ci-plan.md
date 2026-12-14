# Contributor CI Plan

Status: active. Phase 1's external fork gate remains. Selective execution
of Collider and hygiene checks is deferred pending approval and timing
evidence. Full verification remains the default on both events.
Phase 3's product chain is in `ci.yml`, and Phases 2 through 4
follow the [Collider Go rebuild](collider-go-rebuild-plan.md)'s cutover.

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

Pull requests and protected main use the same standard runners.

- the macOS role on `xcode-27`, with the Xcode the image installs;
- the Linux x86_64 role, Android included, on `ubuntu-26.04`, with the
  image's toolchain and packages in Collider's sandbox.

Each job fetches protected main's attested products and compiles only what the
pull request changed. A lane that needs physical hardware, or more than a
standard runner provides, runs only after merge.

Include the [Web checks](../platforms/web/web-platform-qualification.md#build-and-reuse)
as each gate lands. Run browser Wasm in headless Chromium on the Linux builder.
Keep loader tests and headless browser execution isolated on disposable
runners. Use pinned local resources and a test origin with no credentials
or external network dependency. Treat Wasm, JS and generated bindings
as contributor code. Validate real GPU and assistive-technology behavior
separately on reviewed artifacts. Retain full verification on both events.

## Threat Model

The adversary is anyone who can open a pull request. Build code is native
code: package manifests, macros, plugins, Bun lifecycle scripts, Collider
recipes, test binaries, and shell tools all execute on the runner. The design
keeps every one of them on a runner that GitHub discards after the job:

- **Runner access.** A fork can change its workflow to request any label.
  Keep self-hosted runners inaccessible. Before adding a larger runner,
  restrict its group to `.github/workflows/ci.yml` on `refs/heads/main`
  and verify a fork cannot start a job there.
- **Credentials.** Workflows triggered by `pull_request` from a fork receive a
  read-only token and no secret, so they cannot push to the product store or
  attest anything. No contributor workflow uses `pull_request_target`.
- **Caches.** A pull request writes GitHub Actions cache entries only in its
  own scope and reads the base branch's, which only protected main's sweep
  writes. A pull request therefore cannot poison another pull request's cache
  or main's.
- **Products.** Pull request jobs fetch only products protected main attested,
  and verify each attestation before use.
- **Abuse.** Require approval for workflows from all external contributors.

Residual risks are accepted and stated:

- A contributor's result can be forged, so it is never a merge gate on its own.
- A regression that only physical hardware or a larger runner exposes is found
  after merge.

## Current State

On each triggered pull request, `.github/workflows/ci.yml` runs both
`collider` checks, whole-tree hygiene and the product jobs selected by
`collider ci jobs` with read-only permissions. The planned jobs start at
once and exchange changed products and failures as artifacts of the run.
The [maintainer fork controls](collider-build-qualification.md#hosted-check-selection)
verified the standard runners and the protected baseline after the base
changed. GitHub classified the author as a member. The
[runner and approval inventory](collider-build-qualification.md#selection-controls)
found no larger runner group. A member's fork cannot exercise the
external approval gate.

## Phase 1: Check Every Pull Request on Hosted Runners

Keep both roles' race and launcher checks and whole-tree hygiene on
every triggered run. Use standard runners with read-only permissions.
A pull request cannot supply its own baseline or waive a protected check.

**Gate.** After approval for an external contributor, a fork change to
check selection exercises the full check set. A leaf edit runs the same
checks and reports the evidence for each projected omission. Verify the absence of
additional runners or demonstrate that a fork targeting each restricted
group starts no job there. Repeat before changing runner access.

### Select Collider and hygiene checks by input

Keep the [planner report](ci-architecture.md#check-selection-trial)
observational. The [matched trials](collider-build-qualification.md#matched-check-timings)
saved 42–112 runner seconds on warm Swift selections. One finished later
even before waiting for product planning. Revisit selection only after
an approved external fork and matched trials of actual dispatch including
planning. This optimization is independent of framework migrations.

Keep planning on every triggered revision. Apply one policy to protected
pushes and the tested merge tree on pull requests. Separate the race suite,
catalog tests and launcher checks by role and Swift, Go, skills, shell and
docs hygiene by section. Decide before allocating runners or installing
tools. Preserve independent starts where waiting for planning costs more.

Derive each check's inputs from what it exercises. Include tests, fixtures,
module files, recipes, launcher and setup scripts, role and toolchain pins,
workflow and checker policy. Audit [real catalog tests](../../collider/internal/catalog/keys_test.go)
that read the checkout. Separate those checks from isolated Go tests
when necessary to preserve coverage on a Swift-only edit. Validate the
actual runner whenever a job uses it. A previous setup report cannot
describe a new runner.

Omit work only with verified successful coverage of the same inputs,
role and policy from a trusted baseline. Account for every change since
that baseline, including cancelled pushes and changes to the pull
request's base. Never accept a cache hit, an empty product matrix or a
contributor's result as proof. Run the affected checks in full on changed
inputs. Run the complete set when coverage or scope is uncertain or the
selection policy changes. Keep existing event filters and trust boundaries.

Report each decision, its reason and the supporting revision in the run
summary. Prove selection against full runs with the
[hosted check matrix](collider-build-qualification.md#hosted-check-selection)
before enabling skips. Require equivalent failure detection and measured
savings on warm revisions without delaying broad rebuilds. Update the
workflow, CI contract and contributor gates together when this lands.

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

A pull request runs the jobs `collider ci jobs` plans for its revision, the
same jobs protected main runs, all at once. They read the product store
anonymously and publish nothing: with `collider build --share-with-run`, each
job stores what it builds, and each failure, as an artifact of the run, and
awaits the other jobs' products there, so a product the pull request changes
never reaches the store. The test lanes
join them: the Linux lanes, `gpu-headless` on lavapipe, and Android on the
Linux role, and the macOS core lanes, excluding what Phase 2 declared
post-merge and `gpu-drm`, which runs on hardware. Compiler caches persist
through the GitHub Actions cache, keyed by lane and toolchain. Each job's
summary lists the lanes it left for after merge.

Gate:

- A pull request that changes NucleusUI runs the macOS lanes.
- One that changes the compositor runs the Linux lanes.
- One that changes the Android library builds Android on the Linux role.
- One that changes the Linux SDK slice builds the Linux consumer against
  those bytes, and the release joins them, shared within the run.
- Each fetches every product of its merge base that it did not change.
- A pull request's cache writes are invisible to every other pull request.

## Phase 4: Check the Samples Against the Pull Request's SDK

The samples compile only against a complete SDK distribution, so they wait for
the release join, which awaits both platforms' slices through the run's
artifacts as Phase 3 describes. A following job on a fresh `xcode-27` runner
assembles that release into a local
`nucleus-sdk` repository:

- Its manifest names the binary artifacts by path.
- It is tagged with the version after the latest published one.

A SwiftPM mirror in the check's own configuration redirects the samples'
`nucleus-sdk` dependency to that repository, so `tools/check-samples.sh`
accepts a local SDK repository in place of a published version. The Linux
samples follow once Phase 7 of the
[Swift SDK distribution plan](../distribution/swift-sdk-distribution-plan.md) exports the Linux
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
