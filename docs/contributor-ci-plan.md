# Contributor CI Plan

Status: active. It begins once Phase 4 of the
[CI and development separation plan](ci-and-development-separation-plan.md)
is complete.

## Invariant

A pull request from anyone is verified before it is merged, without its code
reaching anything protected main, the maintainer, or the maintainer's network
depends on. Contributor verification is advisory. Code that controls the
machine it runs on can forge its own result, so the maintainer's review at
merge is what admits code to protected main, and the protected-main sweep that
follows the merge is the gate. Once merged, contributor code runs in the
trusted CI tenant like any other revision of `main`; this plan protects only
against code the maintainer has not yet reviewed.

Verification runs in tiers:

1. **GitHub-hosted runners.** Every pull request runs its hygiene checks,
   Collider's host tests, and every lane that needs no GPU or physical
   hardware, after GitHub's first-time-contributor approval and nothing else.
   Hosted runners are discarded after each job and hold nothing of the
   project's, so this tier needs no approval of its own. It never builds the
   samples: a sample compiles only against a complete SDK distribution of the
   pull request, and this tier assembles none. Most pull requests need no
   other tier.
2. **The contributor tenant.** Android lanes, the SDK distribution and the
   samples built against it, and the rest of what hosted runners cannot run,
   execute on the M2 Ultra and the Linux host in a third account,
   `nucleus-contributor`, beside the CI and development accounts, and only for
   an exact commit the maintainer approved.
3. **Allowlisted contributors.** Members of the `nucleus-os/contributors` team
   reach the contributor tenant without per-commit approval, unless the pull
   request changes code that executes during the build. A GPU lane always
   needs per-commit approval.

No workflow that a pull request supplies can address a self-hosted runner.
Approval binds to one commit, and a new push needs a new approval. The job that
runs contributor code holds no token or secret.

## Threat Model

The adversary is anyone who can open a pull request, including an allowlisted
contributor whose account is compromised. Build code is native code: Swift
package manifests, macros, and plugins, Bun lifecycle scripts, Collider
recipes, test binaries, and shell tools all execute on the host, not only
inside offline containers. What they must not reach:

- **The CI tenant's store.** Its caches and products feed the SDK publication
  and, later, signing. The contributor tenant shares no store, account,
  container service, or read access with it, exactly as development does
  under the separation plan.
- **The developer's data and credentials.** The account boundary keeps the
  tenant from both, as it keeps the builder from them.
- **The runner registration and GitHub write access.** Each contributor job
  runs on a just-in-time ephemeral runner whose installation is root-owned. The
  job that executes contributor code has `permissions: {}`.
- **The local network.** The tenant reaches the internet only through a host
  proxy that admits the origins protected main's acquisition declares. A pull
  request cannot add an origin, reach a private address, or use the host's
  address to contact anything else.
- **Other contributors' results.** The tenant keeps verified products between
  runs and discards all build state after every run, so one pull request
  cannot poison the compiler caches or workspaces of the next.
- **The machine's capacity.** The tenant admits work against the smallest
  share of any store, under a hard job timeout and a disk quota, and runs only
  when an approval or the allowlist admits it, so opening pull requests cannot
  occupy the machine.

Residual risks are accepted and stated:

- A kernel, firmware, hypervisor, or container escape on a host gives the
  attacker the host. This is the same residual the CI tenant carries.
- A GPU lane runs contributor code on the GPU that drives the maintainer's
  desktop session, where a driver defect can expose another context's memory.
  This is why every GPU lane needs per-commit approval.
- A contributor result can be forged, so it is never a merge gate on its own.

## Current State

`.github/workflows/ci.yml` subscribes only to pushes to `main` and to dispatches
of a protected-main revision. A hosted `admission` job rejects every other
context before any checkout. The `nucleus` runner group is restricted to that
workflow. Pull requests schedule no compute. The hosted `xcode-27` and
`ubuntu-26.04` runners already build the samples against the published SDK,
and the hosted `hygiene` job checks the React Native workspace and shell
scripts.

## Phase 1: Check Every Pull Request on Hosted Runners

A `contributor-checks` workflow runs on `pull_request` on hosted runners only:
`tools/check-hygiene.sh` over the whole tree, and
`swift test --package-path collider` and
`swift test --package-path collider/engine` on `xcode-27`. The workflow
definition comes from the pull request, which is safe only because it reaches
nothing but disposable hosted runners with a read-only token and no secret.

Gate: a pull request from a fork runs both jobs after GitHub's
first-time-contributor approval. A fork pull request that rewrites the workflow
to target the `nucleus` group, or any self-hosted label, is refused by the
runner group without starting a job.

## Phase 2: Build and Test on Hosted Runners

Collider runs on hosted `xcode-27` and `ubuntu-26.04` runners from a contributor
setup. It fetches protected main's attested products, so a 4-vCPU runner
builds only what the pull request changed. Each lane declares whether it needs
a GPU, physical hardware, the M2's Android builder, or the SDK distribution.
The hosted job runs every lane that needs none of them, and lists the lanes it
left to the contributor tenant. The SDK distribution and the samples check are
always among them.

Gate: a pull request that changes NucleusUI runs the macOS lanes on `xcode-27`;
one that changes the compositor runs the GPU-free Linux lanes on
`ubuntu-26.04`. Both fetch every fetchable product of their merge base and
report the lanes they left to the tenant. Each lane's hosted wall time is
recorded here.

## Phase 3: Provision the Contributor Tenant

Commissioning a contributor tenant creates `nucleus-contributor` and runs
contributor setup as that account, exactly as commissioning the CI tenant does.
CI-specific additions:

- **Store.** The tenant's store sits on a volume of its own with a quota: an
  APFS volume in the system container on macOS, or a file system of its own on
  Linux. Verified protected-main products persist in it, and each run checks
  every product it uses against the product's attested digest. Persistent
  workspaces, compiler caches, SwiftPM scratch, and task state are deleted when
  every run ends, whatever the outcome.
- **Capacity.** The store declares the smallest capacity share of any account
  on the host. Its runner and container service keep the standard QoS class.
- **Network.** Every connection the tenant makes goes through a host proxy
  that admits the acquisition origins declared at protected main's tip, by
  host name. Packet filtering by user ID refuses every other destination:
  `pf` on macOS, nftables `meta skuid` on Linux.
- **Runner.** The tenant runs just-in-time ephemeral runners in a
  `nucleus-contributor` runner group restricted to the
  `contributor-verification` workflow on `refs/heads/main`. Each installation
  is root-owned, and every job has a hard timeout.

Gate:

- Hostile probes running as the tenant cannot read the developer's or the
  builder's checkout, store, or home.
- They cannot reach a private address, a link-local address, or an origin
  absent from main's declared list.
- They cannot outlive their job, exceed the quota, or alter the runner
  installation.
- After a run that wrote into its compiler cache and workspaces, the next run
  starts with neither.
- A product altered in place fails digest verification and is fetched again.

## Phase 4: Dispatch Approved Commits to the Tenant

A `contributor-verification` workflow on `main` runs on `pull_request_target`,
so its definition always comes from `main`. Its jobs:

1. **Admission.** A hosted job captures the pull request's head commit,
   classifies its author, and lists its changed paths, reading all of them
   through the API as data. A change counts as build-executing when it touches
   any of:
   - a `Package.swift` or `Package.resolved`;
   - `bun.lock` or a `package.json`;
   - Collider recipes;
   - `.github/`, `tools/`, or `collider-setup.sh`.
2. **Approval.** When the author is not on the allowlist, or the change is
   build-executing, the verification job declares the
   `contributor-verification` environment, whose required reviewer is the
   maintainer. Approving that environment approves this run, and this run's
   commit alone. Otherwise the job runs without the environment.
3. **Verification.** The job runs on the tenant's runner with
   `permissions: {}`. It checks out the commit admission captured, by its full
   hash, never "the pull request's head", and runs the lanes Phase 2 left to
   the tenant, including the SDK distribution. It uploads Collider's run
   summary and the SDK release as artifacts.
4. **Samples.** A stock hosted runner per platform whose SDK release the
   tenant produced builds the samples, as protected main's samples check does,
   but against that release instead of a published version. The job assembles
   the release into a local `nucleus-sdk` repository. Its manifest names the
   binary artifacts by path, and it is tagged with the version after the
   latest published one. A SwiftPM mirror in the check's own configuration
   redirects the samples' `nucleus-sdk` dependency to that repository, so
   `tools/check-samples.sh` accepts a local SDK repository in place of a
   published version. Nothing reaches the `nucleus-sdk` repository, its
   releases, or its documentation site.
5. **Reporting.** A hosted job reads the run summary and the samples result as
   data, and posts advisory commit statuses on that commit. It runs nothing
   from the pull request.

Every new push creates a new run, so it needs its own approval.

Gate:

- An unapproved commit from a fork starts no job on the tenant.
- A commit pushed after approval runs only after its own approval.
- An allowlisted author's build-executing change waits for approval, and the
  same author's other changes run without it.
- The verification job's environment holds no token.
- A pull request that changes a public API a sample uses fails its samples
  check, and leaves `nucleus-sdk` untouched.
- The status names the exact commit it verified.

## Phase 5: Admit GPU Lanes on Per-Commit Approval

The tenant runs the GPU lanes: Metal on the M2, and on the Linux host the
render node of the GPU that drives the desktop. The tenant never opens the
host's second GPU or a DRM primary node. A GPU lane requires the
`contributor-gpu` environment for every commit, allowlisted authors included.

Gate: an allowlisted author's commit runs its non-GPU tenant lanes without
approval and its GPU lanes only after approval. A GPU lane that opens a primary
node or the reserved GPU fails.

## Explicit Non-Goals

- Do not run contributor code in the CI tenant, the developer's account, or
  any store either of them uses.
- Do not run a workflow definition that a pull request supplies on a
  self-hosted runner, or give the job that executes contributor code a token or
  secret.
- Do not treat a contributor result as a merge gate or a release input; only
  the protected-main sweep is either.
- Do not let contributor runs publish, sign, or attest anything, or fetch
  anything protected main did not attest. A contributor SDK release exists only
  as a workflow artifact and in the samples check's local repository.
- Do not run contributor lanes in a macOS virtual machine on the M2. The M2
  has no nested virtualization, so the Android container lanes could not run
  there.
