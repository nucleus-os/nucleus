# CI role execution

Status: active. Phase 1 has a baseline and role replay. Phase 2 has
separate tested and qualified records. Phase 3 combines the Mac check
and products on one runner. The isolated race suite and launcher passed
on the hosted Mac. The Mac memory reserve remains unverified under load
as recorded in the [role trials](collider-build-qualification.md#role-trials).
Phase 4 is decided: Windows keeps one product runner and a separate
runner for Collider's tests. The full replay passes under contention since
its libraries compile without the Swift driver. Phase 5 is decided: Linux
keeps its split. Phase 6 remains.

## Goal

Request the machines that make a push finish soonest, and no other. An
earlier form of this plan sought one build runner per OS. The trials showed
that one Linux machine has the capacity and takes several times as long,
so consolidate only where machines are scarce, which is the Mac. The
[rule for a job](ci-architecture.md#jobs) and the reason for each system's
split are in CI architecture.

Let GitHub Actions place the work and Collider schedule the task graph
within each machine. A role can have several targets. Linux owns Android
and Web alongside native Linux. Keep planning, verdict and read-only
assembly independent of the build roles. Count those Linux allocations
separately and in the total cost of a run. Use the same role contract
across operating systems.

The [placement plan](ci-build-role-placement-plan.md) decides which host
can produce a task. This plan decides how tasks on that host share a
runner. A generator move can proceed independently. Hold placement fixed
when comparing schedules. Preserve full Collider checks, hygiene and
[contributor coverage](contributor-ci-plan.md). The separate samples
repository and hardware lanes are outside this change. Preserve the
per-target results and artifact identities used by the
[development build contract](../distribution/swift-sdk-distribution.md#development-builds)
as job boundaries change.

## Phase 1 — Establish the baseline and define the role contract

The [baseline](collider-build-qualification.md#role-replay-baseline)
compares historical attempts and the warm and cold catalog. The
[role projection](ci-architecture.md#jobs) runs during planning without
changing assignments or signing authority. Measure memory on new Mac
and Windows runs before adopting their combined schedules.

Trace [selection](../../collider/internal/cijobs/selection.go),
[job budgets](../../collider/internal/cijobs/jobs.go), the
[workflow](../../.github/workflows/ci.yml) and its composite actions.
Inventory the consumers of job and step names, including check history,
required checks, retries, annotations, diagnostics, registry shares,
producer failure reporting, artifact collection and qualification.

Compare a warm revision, a test-only miss, a Linux-only edit, a shared
Swift edit, an SDK packaging edit and a cold toolchain rebuild. Cover
protected main and a read-only pull request. Pair the plan with resolved
keys and run records. Record the following for each case.

- Count allocations per role and for the workflow, including retries.
  Separate runner acquisition, setup, dependency wait, execution and
  transfer. Measure time to each independent result and to the final
  verdict, occupied runner minutes, peak memory and minimum free disk.
- Count an assigned runner separately from a successful job. Confirm
  acquisition failures with GitHub annotations. Keep superseded pushes,
  voluntary cancellations and unknown outcomes separate. Report the share
  of revisions that obtained every required runner on the first attempt.
  Jobs can share a capacity shortage. Use observed attempts for this rate.
- Capture what rebuilt, what reused a trusted result and what each
  platform needed for qualification. Record both the product graph and
  the unconditional checks, even when the product graph is warm.

Define one Collider role invocation. The plan gives it the role, selected
tasks, expected keys, prerequisite owners and allowed publication mode.
Derive authority from the protected event and workflow identity. Reject
unplanned tasks, wrong roles and keys that differ from the plan. Keep
expected keys identical across job arrangements for identical inputs.
Report check, build, test, packaging and consumer outcomes independently,
including the task, key, logs and blocked dependents. An empty product
selection still runs mandatory role checks.

**Gate.** Record the baseline and acceptable changes in completion time,
resource headroom and runner minutes per workload in
[hosted job selection](collider-build-qualification.md#hosted-job-selection)
before trials. Replay the proposed assignment against captured plans.
Every outstanding task has one producer, every required check has an
owner and no role waits on itself. Check cycles across roles as well as
within the task graph.

## Phase 2 — Decide where reproduction belongs

Hermetic builds restrict inputs. A digest check verifies the downloaded
bytes. Rebuilding tests whether the same inputs actually produce those
bytes. [Run 50556218680](https://github.com/nucleus-os/nucleus/actions/runs/50556218680)
exposed a Swift code generation difference even with identical optimized
IR. The [compiler investigation](collider-build-qualification.md#linux-compiler-reproduction)
found nine differences in a hundred executions on a fixed input.

**Decision.** Move fresh-machine reproduction of missing release
evidence from every protected push to explicit candidate qualification.
Keep the [weekly and manual sweep](../../.github/workflows/reproduce.yml)
for older products and undeclared inputs. A sweep signs its own inventory.
It cannot supply a release record. A separate checkout on the build
machine also cannot supply independent machine evidence.

Review the cost explicitly. A push would give earlier build and test
feedback. A release could discover a mismatch later and wait for a new Mac
allocation. Measure the combined cost through qualification for revisions
selected for release.

Implement the following together.

1. Close each protected push with signed evidence of its revision, target
   requirements, checks and exact products. Distinguish a tested candidate
   awaiting reproduction from failed, untested and qualified releases.
   Keep assembly rehearsal and staged consumer checks on pushes and pull
   requests. Pin candidate inputs against store cleanup until qualification
   or explicit expiry. Report expiry and require fresh verification.
2. Select the exact protected revision and target set before qualification.
   Validate the original gates and product proofs. Reuse verified records
   for identical keys and product digests. Assign only missing comparisons
   to fresh hosted runners of their owning roles. Rebuild from verified
   inputs at a different path with empty local caches. Compare every output,
   preserve both copies on mismatch and record only verified matches.
3. Sign under the [qualification workflow's identity](ci-architecture.md#events-and-trust),
   which readers accept for nothing a push records.
   Review event, ref, source revision and workflow identity checks before
   enabling any new trigger. Reject arbitrary refs, contributor artifacts,
   a changed candidate and evidence mixed across revisions. Leave delivery
   and sweep credentials unable to grant qualification. A retry may reuse
   valid matches. A missing machine leaves the affected platform untested.
4. Close qualification against the original candidate and its complete
   input set. Keep the release selector restricted to qualified revisions.
   Show outstanding comparisons in `collider ci undelivered` so a newer
   tested candidate cannot silently yield an older release. Update verdict,
   inventory and retention readers, the release skill, delivery instructions
   and the publication contract together. Verify existing signed records
   remain readable.

[Warm verification](https://github.com/nucleus-os/nucleus/actions/runs/51679911291)
published a tested record for four platforms and withheld macOS after a
failed role check. [Explicit qualification](https://github.com/nucleus-os/nucleus/actions/runs/51681636349)
needed zero fresh comparisons and recorded exactly those four targets.
The missing Mac result could not enter the qualification.

Qualification has since moved from a dispatch of `ci.yml` to
[`qualify.yml`](../../.github/workflows/qualify.yml), so an ordinary run
lists no job that only a release needs.

**Gate.** Record the decision in CI architecture. Exercise a warm candidate
requiring zero comparisons, a missing record, mismatched bytes, a lost
runner, retry, expired inputs and a newer push during qualification. Prove
that no route to delivery bypasses the
[release requirements](ci-architecture.md#release-qualification). Keep exercising qualification
independently of ordinary pushes.

## Phase 3 — Run the shared contract on macOS

Implement the role invocation in Collider and a thin workflow adapter.
Keep each signing job in the workflow file whose identity readers accept
for its records. Select Xcode once. Run the Go race suite,
launcher and role comparison alongside independent setup where safe,
then the selected native work and packaging. Keep
the Go race cache separate.
Allow independent tasks to finish after a failure. Block their actual
dependents and surface each failure to the verdict.

GitHub grants permissions to a job. Omitting a token from a step alone
does not isolate it. Audit checkout credentials, OIDC access, caches,
environment files and writable tools across steps. Prove that checks
cannot acquire signing authority or modify inputs to a privileged step.
Preserve read-only fork execution and the independent Linux preparation
and hygiene boundaries. Retain a separate job wherever isolation needs
one. Keep role checks runnable when planning fails and report the missing
plan independently.

**Gate.** Compare the same Mac tasks and gate outcomes on cold and warm
plans. Run a check-only case, an Apple-only edit and a shared edit.
Exercise a queued runner, no assignment, an actual compiler failure,
cancellation after publication and retry. Verify that independent targets
finish, that a lost runner never counts as a pass and that partial success
cannot mask a failed check. Count the Mac requests actually removed.

## Phase 4 — Bound resources and consolidate Windows

Give Collider a host resource budget for CPU, memory and scratch space.
Use measured task costs to bound concurrent heavy compiles and links.
Start by excluding simultaneous SDK and release whole-module NucleusUI
compiles on one Windows runner. Allow unrelated lightweight work to
proceed. Release capacity on success, error and cancellation. Diagnose
a task that cannot fit even alone. Keep scheduling limits out of product
keys unless they change build inputs or output bytes.

Run the Windows launcher, release tests, SDK and native SwiftPM consumer
through the same role contract. Preserve the declared Swift and MSVC
selection. Compare the [current allocation](ci-architecture.md#jobs)
against one runner on both a cold graph and a change that invalidates
both NucleusUI variants.

An earlier [full replay](https://github.com/nucleus-os/nucleus/actions/runs/51720303334)
stalled in the SDK driver even with the two NucleusUI compiles serialized.
[Swift compiler execution](swift-compiler-execution-plan.md) has since
taken the libraries off the driver, and the
[replay under contention](collider-build-qualification.md#role-trials)
reproduces the whole role.

**Decision.** Keep Collider's Windows tests on a runner of their own.
Windows machines are not scarce, and in
[a full run](https://github.com/nucleus-os/nucleus/actions/runs/52061811034)
the tests' 337 s after the products' 739 s would have made Windows the last
system to finish. They also run with runner privileges, which would have to
be taken from them beside a signing job.

**Gate.** Verify progress under contention and cancellation, identical
products, full test coverage and the Phase 1 budgets. If the combined
work cannot fit, document the smallest split that restores headroom.

## Phase 5 — Trial Linux at full load

Use one prepared Linux role for native builds, applications, tests,
the three sanitizer lanes, Android and Web. Preserve offline roots,
toolchain pins, separate sanitizer outputs and lane diagnostics.
Account for the simultaneous disk footprint of extracted roots, caches,
SDK archives and diagnostics. Release scratch space only after its last
consumer. Schedule ready tasks so a long Android build cannot starve
native checks or block another role's ready inputs.

Compare one runner with the existing split on the Phase 1 workloads,
including all sanitizer rebuilds and cold Android and Web packaging.
If a budget fails, isolate the limiting resource and trial the smallest
additional allocation. Count setup and transfers on both sides.

**Decision.** Keep the split. The
[single-runner replay](collider-build-qualification.md#role-trials)
reproduces the whole role with 33.6 GiB of disk to spare, so capacity
allows one machine. Time does not. Against a passing
[two-runner replay](https://github.com/nucleus-os/nucleus/actions/runs/51707351827)
and allowing for machine speed, one costs about what two do and takes close
to twice as long. On an ordinary push the six product jobs of
[a full run](https://github.com/nucleus-os/nucleus/actions/runs/52061811034)
held 2,774 s of work, and the longest took 593 s.

**Gate.** Adopt the smallest measured configuration that meets the
budgets and preserves independent platform results. Record any remaining
split as data in the role plan, with the workload that requires it.

## Phase 6 — Retire redundant coordination

Remove superseded workflow matrices, job-name exceptions, same-machine
artifact exchange, producer polling and registry budgeting only where
no remaining consumer uses them. Preserve cross-role transfers, read-only
pull request artifacts, retry isolation, store rate limits, diagnostics,
independent sweeps and any measured splits. Keep one implementation of
task selection and dependency scheduling.

**Gate.** Replay the full baseline, [missing machines](collider-build-qualification.md#missing-machines)
and [reproduction records](collider-build-qualification.md#reproduction-records).
Compare selected keys, products, qualification and end-to-end cost.
Update the workflow, architecture, contributor and placement plans,
qualification procedures and command documentation as each phase lands.
Move the final allocation rules and evidence to their owners and retire
this plan and its index entry.
