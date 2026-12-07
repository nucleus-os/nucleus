# Contributor CI Plan

Status: active. It begins once Phase 4 of the
[CI and development separation plan](ci-and-development-separation-plan.md)
is complete.

## Invariant

A pull request from anyone is verified before it is merged, and its code runs
only on standard GitHub-hosted runners. No self-hosted runner, and no machine
the maintainer owns, executes code the maintainer has not reviewed.

Contributor verification is advisory. It catches what an honest contributor
broke, quickly and at no cost to the project's hosts. The maintainer's review
at merge admits code to protected main. The protected-main sweep that follows,
on real hardware, is the gate, and a regression only real hardware exposes is
caught there and reverted. When the maintainer wants hardware evidence before
merging, they check out the reviewed pull request in their own development
account, as they would before running any code.

Hosted verification is practical because it builds almost nothing from cold.
Each hosted lane fetches protected main's attested products and compiles only
what the pull request changed. Each lane runs the image and toolchain protected
main used for it, so the fetched products' task identities match:

- the macOS lanes on `xcode-27`, with the exact Xcode build the M2 uses;
- the Linux lanes on `ubuntu-26.04`, in the x86_64 builder image under rootless
  Podman;
- the Android lanes on `ubuntu-26.04-arm`, in the arm64 builder image the M2
  uses.

Hardware lanes run on software implementations: Vulkan on Mesa's lavapipe, and
the DRM lanes against `vkms` inside a KVM guest. A lane that needs specific
hardware behaviour, a physical device, or more than a standard hosted runner
provides runs only in the protected-main sweep.

## Threat Model

The adversary is anyone who can open a pull request. Build code is native
code: package manifests, macros, plugins, Bun lifecycle scripts, Collider
recipes, test binaries, and shell tools all execute on the runner. The design
keeps every one of them on a runner that GitHub discards after the job:

- **Self-hosted runners.** A fork pull request runs its own copy of the
  workflow, so it can name any runner label. The `nucleus` runner group admits
  only `.github/workflows/ci.yml` on `refs/heads/main`, so a rewritten workflow
  that targets it starts no job. No other self-hosted runner group exists.
- **Credentials.** Workflows triggered by `pull_request` from a fork receive a
  read-only token and no secret. No contributor workflow uses
  `pull_request_target`.
- **Caches.** A pull request writes GitHub Actions cache entries only in its
  own scope and reads the base branch's. The contributor workflow also runs on
  pushes to `main`, which writes the base entries. A pull request therefore
  cannot poison another pull request's cache or main's.
- **Products.** Hosted lanes fetch only products protected main attested, and
  verify each attestation before use. A contributor run publishes, signs, and
  attests nothing.
- **Abuse.** GitHub requires approval before a first-time contributor's
  workflows run.

Residual risks are accepted and stated:

- A contributor's result can be forged, so it is never a merge gate on its own.
- A regression visible only on real hardware is found after merge.

## Current State

`.github/workflows/ci.yml` subscribes only to pushes to `main` and dispatches
of a protected-main revision, and its `nucleus` runner group is restricted to
that workflow. Pull requests schedule no compute. The hosted `xcode-27`,
`ubuntu-26.04`, and `ubuntu-26.04-arm` runners already build the samples
against the published SDK. The hosted `hygiene` job checks the React Native
workspace and the shell scripts.

## Phase 1: Check Every Pull Request on Hosted Runners

A `contributor-verification` workflow runs on `pull_request` and on pushes to
`main`. On a pull request it runs:

- `tools/check-hygiene.sh` over the whole tree;
- `swift test --package-path collider` and
  `swift test --package-path collider/engine` on `xcode-27`.

GitHub's approval for first-time contributors is enabled.

Gate: a pull request from a fork runs both jobs after first-time approval. A
fork pull request that rewrites any workflow to target the `nucleus` group, or
any self-hosted label, starts no job there.

## Phase 2: Measure the Hosted Runners

On a standard `xcode-27`, `ubuntu-26.04`, and `ubuntu-26.04-arm` runner, install
Collider through contributor setup. Fetch every fetchable product of main's tip
that each runner's lanes consume. Then build a representative pull request's
change. Record:

- the share of fetchable tasks whose identity matches the fetched product;
- the free disk left after the fetch and after the build;
- each lane's wall time, cold and with compiler caches restored;
- whether the `xcode-27` runner exposes a Metal device that the Metal lanes
  accept.

The measurements decide which lanes Phase 3 and Phase 4 run on hosted runners.
A lane whose fetch misses, whose disk does not fit, or which cannot finish
inside the hosted job limit, runs only in the protected-main sweep.

Gate: the measurements and the resulting lane assignment are recorded here.

## Phase 3: Build and Test on Hosted Runners

Collider gains contributor host roles for the three hosted runners. They run
the lanes protected main assigns to the M2 and to the Linux host, in the same
images and with the same toolchains, and they never publish. The Android role
on `ubuntu-26.04-arm` runs the Android native builds in the M2's arm64 builder
image under rootless Podman.

Each lane declares what it needs: a GPU, a DRM primary node, physical hardware,
or the SDK distribution. Each job runs the lanes its role can run that the pull
request's change reaches, according to Phase 2's assignment. Compiler caches
persist through the GitHub Actions cache, keyed by lane and toolchain. Each
job's summary lists the lanes it left to the protected-main sweep.

Gate: a pull request that changes NucleusUI runs the macOS lanes on `xcode-27`.
One that changes the compositor runs the Linux lanes on `ubuntu-26.04`. One
that changes the React Native runtime builds Android on `ubuntu-26.04-arm`.
Each fetches every product Phase 2 found matching and compiles only the
change. A pull request's cache writes are invisible to every other pull
request.

## Phase 4: Run the GPU Lanes in Software

The `gpu-headless` lanes run on Mesa's lavapipe Vulkan driver on
`ubuntu-26.04`. The `gpu-drm` lanes boot a KVM guest that runs the protected-main
kernel configuration with `vkms` loaded, and run the DRM fixtures against its
render and primary nodes. The macOS Metal lanes run on `xcode-27` when Phase 2
found a usable Metal device; otherwise they run only in the protected-main
sweep. A test that asserts behaviour specific to a vendor's driver declares
hardware and stays in the sweep.

Gate: a pull request that breaks external-frame import fails
`gpuDRM_externalFramesImportAndReleaseInOrder` under `vkms`. The `gpu-headless`
lanes pass on lavapipe at main's tip. Every lane that declares hardware is
listed as left to the sweep.

## Phase 5: Check the Samples Against the Pull Request's SDK

The samples compile only against a complete SDK distribution, so they wait for
the lanes that produce one. The macOS job on `xcode-27` builds the pull
request's SDK release. A following job on a fresh `xcode-27` runner assembles
it into a local `nucleus-sdk` repository:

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

- Do not run contributor code on a self-hosted runner or any machine the
  maintainer owns. A lane hosted runners cannot run is verified after merge. A
  self-hosted contributor tenant would need a plan and a threat model of its
  own.
- Do not use `pull_request_target`, larger hosted runners, or any secret for
  contributor verification.
- Do not treat a contributor result as a merge gate or a release input; only
  the protected-main sweep is either.
- Do not let contributor runs publish, sign, or attest anything, or fetch
  anything protected main did not attest. A contributor SDK release exists only
  inside its workflow run.
