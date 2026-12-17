# Hosted platform availability and independent SDK publication

Status: active. Phases 1 to 3 are complete. Phase 4 has landed and
published both platform packages, alone and under a suspension, and keeps
two gate rows that no protected run has yet shown. Phase 5 has landed,
promoted `0.29.0` from both published packages and held it through a macOS
suspension while the Linux package advanced. Its gate's recovery and retry
remain, in the [developer workflow sequence](../README.md#developer-workflows).

## Invariant

A hosted outage limits what CI can verify. It leaves the supported targets,
local builds, product keys and required contents of each release intact.
Each platform can publish a usable SDK as soon as its own requirements pass.
One SwiftPM version still covers every required native target at the same
protected source revision.

The [Xcode 27.3 rollout](https://github.com/nucleus-os/nucleus/actions/runs/49983491374)
showed the failure this plan removes. [CI](ci-architecture.md#jobs) gated
one `sdk.release` on both roles, so a hosted Mac without the pinned Xcode
blocked Linux SDK publication even when the Linux slice and its tests
succeeded. The [publication contract](../distribution/swift-sdk-distribution.md#publication-contract)
now owns each platform's package and the version promoted from them. The
gates below close what the hosted runs have yet to show.

## Phase 1 — Separate target support, execution and availability

Complete. [Hosted availability](ci-architecture.md#hosted-availability) owns
the rules. Every catalog task declares the targets it is for, or a shared
scope, apart from the role that executes it. One reviewed policy,
`collider/hosted-availability.json`, suspends a target or a runner role with
an owner, a reason and a condition for resuming. It stays outside
`collider/roles.json` and every product input. `collider ci jobs` validates
the full graph, reports each hosted task as selected, suspended or blocked
with its path and reason, and divides the misses of the selected closures,
each once, among available roles.

**Gate evidence.** The [availability selection](collider-build-qualification.md#availability-selection)
record holds it. With nothing suspended the selection equals the division
it replaced over 254 store states. A trial suspension of the macOS role and
Android changed none of 1,505 keys and scheduled no suspended work. The
[invalidation matrix](collider-build-qualification.md#invalidation-matrix)
carries the policy and scope row. The `collider/internal/cijobs` tests hold
cold, partial and full stores, a shared prerequisite, invalid policies and a
cycle behind a suspension. The race suite passed on both roles.

## Phase 2 — Schedule the available checks and recover coverage

Complete. [Hosted availability](ci-architecture.md#hosted-availability)
owns the rules: every job follows the plan's selection, the plan holds the
combined SDK, the protected store records each reproduction, the sweep
fetches the release on each available role, the probe looks at a suspended
role, and each attempt records its outcome.

**Gate evidence.** The [availability scheduling](collider-build-qualification.md#availability-scheduling)
record holds the matrix: protected runs under a macOS role, an
`android-arm64` and a `linux-x86_64` suspension, a failing check under a
suspension on a pull request, and the run after the last entry was removed,
which selected all 1,650 tasks and scheduled exactly the outstanding
misses. The probe and the sweep ran under a suspension. No suspension of
the catalog blocks a task, so the `collider/internal/cijobs` tests hold
that row. The first signed reproductions are recorded: 85 macOS products
in the run that qualified the macOS package, which the next plan no longer
named. Once the release had a product, an unsuspended sweep
[fetched it on both roles](collider-build-qualification.md#fresh-release-fetch):
one key, one manifest and one file, with nothing executed.

Use the same plan for protected pushes, pull requests and scheduled sweeps.
Drive the Collider race and setup checks, product jobs, sanitizers, reproduction
and SDK consumers from that selection. Account for Linux environment setup,
hygiene and Wayland checks explicitly. Distinguish the Ubuntu infrastructure
used by planning and hygiene from the Linux SDK target. Report an unavailable
shared prerequisite wherever it is required.

Recompute job budgets, transfer waits and failure reporting for the selected
producers. No job waits on a skipped producer. Keep [contributor trust
boundaries](contributor-ci-plan.md#threat-model) and full checks on each
available role. Record the planned scope and actual outcomes per attempt.
Report partial coverage prominently, retain real failures and exclude partial
runs from full verification baselines. Hold the combined SDK whenever either
native target lacks its checks.

Track successful reproduction against the exact task key, output digests
and applicable checks in the protected store. A partial run can publish a
product before reproduction runs. Have `cijobs.Reproduce` schedule missing
proofs on fresh runners even when every build task hits the cache.

Give each available role a clean, fetch-only job in the
[reproduction sweep](../../.github/workflows/reproduce.yml). Use the
[fresh release fetch procedure](collider-build-qualification.md#fresh-release-fetch)
for `sdk.release`. Report suspended roles and unavailable candidates
separately. A missing expected release or invalid proof fails retrieval.
Keep the protected Linux bundle check on every eligible push.

**Gate.** Exercise this matrix on protected pushes and pull requests.
Check the scheduled selection and an empty product matrix separately.
Record successful hosted retrieval of the same release on both roles
with empty product caches. During a suspension, keep the absent role's
evidence open and continue qualifying available targets. Require the
paired result before unified promotion.

| Policy or event | Required result |
| --- | --- |
| Pause the macOS arm64 role | Linux tests, sanitizers, Android, eligible Wasm checks, Linux SDK qualification and trusted product reuse continue. Local Macs still build. |
| Pause Android arm64 | Linux and macOS keep their checks. Shared host tools remain when needed. |
| Pause the Linux x86_64 target | Ubuntu can still run shared checks and Android. |
| Lose a required runner | Block every missing dependency on it. Report the cause and finish independent jobs. |
| An enabled check fails | Record the failure even when another role is suspended. |
| Remove the suspension | Resolve the current revision and schedule every outstanding check, including checks for cached products. |

Allow a hosted toolchain probe during a pause. For the Xcode case, require
it to select 27.3 build `27C47` and verify the required Metal tools.
Removing the one declaration restores normal scheduling. Verify recovery
after both shared and Linux-only edits during the pause.

## Phase 3 — Qualify each SDK independently

Complete. [Release qualification](ci-architecture.md#release-qualification)
owns the rules: `sdk.package.linux` and `sdk.package.macos` beside
`sdk.release`, each with a closed list of gates, checks and inputs, the
`qualify` job and its signed qualification by release and revision, the
opened, closed and swept inventories, and the sweep's fetch of each
candidate on its own role.

**Gate evidence.** The [platform package](collider-build-qualification.md#platform-packages)
record holds the three edit comparisons, the exported Linux package and the
protected run that qualified `sdk.package.macos` with the Linux target
suspended: four gates, 85 reproduced inputs, 223 other checks, and the
other two releases held. The [inventory](collider-build-qualification.md#product-store-inventory)
record holds a partial, a running, an interrupted and a complete attempt
and an unrecorded one. The `collider/internal/product` and `collider/internal/cijobs`
tests hold the rejections. The Linux package qualified once its Skia
prebuilt [reproduced](collider-build-qualification.md#linux-compiler-reproduction),
and the sweep [fetched each package on its own role](collider-build-qualification.md#fresh-release-fetch).
With the macOS role suspended the Linux package qualified alone: three
gates, 88 reproduced inputs, 1,214 other checks, and the other two releases
held.

Declare Linux and macOS deliverables alongside the unified release in
`catalog.Releases`. Give each a closed list of shared gates, target checks
and reproducible inputs. Require trusted planning, graph validation and
hygiene, the applicable role and target tests, `sdk.slice`, `sdk.surface`,
`sdk.release-check` and the staged external `sdk.consumer`. Keep the
[public surface](../architecture/system-architecture-qualification.md#baseline-review),
license, notice and dependency checks. Exclude the GPL compositor and shell.

Produce a complete single-target package with its supported products,
manifest, usage instructions, SDK skill and verified assets. Preserve Linux
source and native bundles and macOS XCFrameworks under the current delivery
contract. Keep the macOS-built `sdk.docs` site a unified release requirement.
Qualify each package against its actual public contents.

Record protected evidence tying the source revision and required checks to
the exact input keys, output digests and reproduction results. Share proofs
for identical inputs across deliverables. Keep revision-specific checks
and run outcomes separate. A missing or cancelled required check blocks
the deliverables that depend on it.

Extend the sweep to fetch each eligible platform package on its own role
even when the unified candidate is blocked. Start the
[retention inventory and size measurements](collider-build-qualification.md#product-store-inventory)
for every protected run and successful sweep. Include reused products,
partial coverage and interrupted publication. Store the records outside
product identity. A record of retained bytes grants no release authority.

**Gate.** Run the [native consumer checks](collider-build-qualification.md#native-sdk-delivery)
per target with the other role absent. Compare a shared API edit, a Linux-only
implementation edit and a package README edit. Verify expected rebuilds and
reuse. Reject a changed digest, missing proof, failed required check and
pull-request evidence. Recover a complete inventory for an all-hit run
and distinguish an interrupted run from a complete one.

## Phase 4 — Publish platform packages independently

Landed, with gate rows open. The [jobs](ci-architecture.md#jobs), the
[qualification and publication records](ci-architecture.md#release-qualification)
and the [publication contract](../distribution/swift-sdk-distribution.md#publication-contract)
own what has landed: each role's chain of jobs, the role's own
reproduction, a package job that waits only for what its release lacks,
the publisher's platform tags, the public consumer and the signed
publication and consumption. The [platform publication](collider-build-qualification.md#platform-publication)
record holds the matrix and the fixtures. The macOS package published alone
while the run failed on Linux tests, its pin resolved, built and ran in a
fresh application, the unsupported target was diagnosed, version resolution
kept `0.28.0`, and later revisions reused the publication by its record.
The Linux package published once its Skia prebuilt
[reproduced](collider-build-qualification.md#linux-compiler-reproduction),
and its pin resolved, built and ran. With the macOS role suspended an
updated Linux package published alone, and the earlier pin, the new one and
the version each still resolved. No protected run has failed a shared gate
or a Mac job beside a publishing Linux chain: the job conditions, the
qualification's gates and the mirrored runs hold those two rows until one
does.

Give each target its own verification, reproduction and publication jobs.
A healthy target can finish while an unrelated job is running, suspended
or failed. Remove the whole-matrix barrier. Keep unrelated failures visible
in the run. Only the isolated publisher may write to `nucleus-os/nucleus-sdk`.
Serialize shared writes, recheck the protected tip and verify the fetched
package and public asset digests before exposing an immutable reference.

Use non-version tags of the form `platform/<target>/<package-digest>` in
the same SDK repository. Publish the target, source revision, package digest
and full SDK commit in the release record. A single-platform application
can pin that commit with `.package(url: …, revision: …)`. Document this
choice for direct consumers and how to switch back to a version requirement.
Preserve imports and package identity. Keep the default branch, semantic
versions, versioned documentation and sample discovery on the unified path.
Preserve the SDK repository's existing workflow files and publisher permissions.

Protect the package's full dependency closure before exposing its reference.
Bind the published pin to the retained manifest digests, qualifications and
consumer results, including evidence added after publication. Reconcile
an interrupted publication against the public reference on retry.

**Gate.** Publish Linux with a failed Mac job and macOS with a suspended
Linux target. Reject publication on a shared gate failure. Resolve each
public revision in a fresh external application. Verify its lockfile,
build and run it, and diagnose an unsupported target.
Prove ordinary version resolution still selects the previous unified SDK.
Exercise simultaneous publication, stale tips, interrupted uploads and
retries. Reuse identical content and never move a published reference.
A failed public consumer blocks promotion until verified recovery.

## Phase 5 — Promote one cross-platform version

Landed, with gate rows open. The [jobs](ci-architecture.md#jobs), the
[promotion record](ci-architecture.md#release-qualification) and the
[publication contract](../distribution/swift-sdk-distribution.md#publication-contract)
own what has landed: `sdk.release` assembled from the two package archives
and the documentation alone, a version promoted only from packages each
qualified, public and consumed at the same revision, the candidate's
consumers on both roles, one version per release, and the promotion record
with `collider ci versions`. The [unified promotion](collider-build-qualification.md#unified-promotion)
record holds the matrix and the fixtures. `0.29.0` was promoted from both
published packages, with its candidate and public consumers on both roles
and its promotion recorded, and the
[inventory](collider-build-qualification.md#product-store-inventory) record
holds the storage baseline of that complete attempt. The earlier 28
versions have no promotion and `collider ci versions` shows each. Under a
macOS role suspension the Linux package advanced to a new platform tag
while `sdk.release` was held and `0.29.0` stayed the newest version. The
gate's recovery and retry remain.

Declare Linux x86_64 and macOS arm64 as the required native set independently
of CI availability. Require both published packages and their consumer
evidence for the same protected source revision. For unchanged bytes, resolve
the earlier digest against the current plan and record qualification for
this revision. Never substitute a previous success for missing evidence.

Assemble `sdk.release` from the same verified package inputs without rebuilding
frameworks. Reuse assets by digest, reject conflicting shared paths or
manifest declarations and include matching DocC.
Reproduce the assembly and test the merged package on both hosts before
advancing the single `0.N.0` version. Preserve unchanged-tree suppression,
the [published consumer and binary checks](collider-build-qualification.md#native-sdk-delivery),
versioned Pages and independent public sample runs.

Record the unified version as a durable retention root alongside both
platform pins. Include the assembly, documentation and their dependencies.
Reconcile earlier published releases and supported rollback cohorts. Keep
unresolved historical gaps visible. Record a storage baseline before
[hermetic Linux builds](hermetic-linux-builds-plan.md) change the Linux keys.
Leave deletion to the [collection plan](product-store-collection-plan.md).

**Gate.** Hold the last unified version through a macOS suspension, publish
an updated Linux package, then recover macOS against the latest revision.
Prove exactly one promotion with matching inputs, including on retry.
Reject a stale slice, changed public download or missing documentation.
Verify both version pins and platform pins remain usable. Follow the
recorded roots to the exact shared and per-target inputs of both versions.

Keep [Android qualification](../platforms/android/android-swift-java-qualification.md)
and the [Web SDK gate](../platforms/web/nucleus-web-platform-plan.md#phase-6--deliver-the-web-sdk)
with their owners. Add each deliverable when its own packaging and consumer
requirements pass. Adding a target to the unified set requires an explicit
product decision. Preserve the Web archive's native version dependency.

Move the durable rules into the [CI architecture](ci-architecture.md) and
[SDK contract](../distribution/swift-sdk-distribution.md), record the matrix
in [Collider qualification](collider-build-qualification.md) and retire this plan.
