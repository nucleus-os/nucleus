# Collider complete failure reporting plan

Status: active. Phase 1 is complete in the Go Collider. Phase 2 lands with
the [Go Collider rebuild](collider-go-rebuild-plan.md)'s cutover. Phase 3
waits on an upstream SwiftPM change.

## Invariant

A run reports every failure its selection has. A failed task stops only the
work that depends on it: everything independent of it still runs, and the run
ends with each failure and each task the failures blocked. A Swift package
build likewise compiles every module whose dependencies built and reports each
module that failed. One red run therefore shows the complete set of breakages
at that revision, and fixing them takes one push, not one push per breakage
hidden behind the last.

Interruption is not failure. The first interruption still stops the whole run
through the existing cancellation path, and a stopped task is recorded as
cancelled, never as failed or blocked.

## Phase 1 — The planner runs past a failure

Achieved: `internal/plan` resolves the selection in dependency order. A task
whose resolution fails is recorded `failed`; each task that needs a failed or
blocked task is recorded `blocked`, naming the tasks it waited on; every
independent task still resolves; and the run returns every failure joined.
The Swift Collider's scheduler kept the same invariant and records old runs.
Evidence: `TestAFailureBlocksOnlyItsDependents` runs two failing tasks, a
dependent and a transitive dependent of one, and an independent task; both
failures are reported, both dependents are blocked, and the independent task
executes.

## Phase 2 — Every report names every failure

- The terminal summary lists each failed task with its reason and log, then
  the blocked tasks, counted per cause.
- In GitHub Actions, the command emits one error annotation per failed task
  and a step summary listing every failure and the blocked tasks per cause.
- `collider runs` and `--results` carry each task's `failed` or `blocked`
  state and what blocked it.
- The CI diagnostic bundle, collected by `collider diagnostics collect`,
  indexes each failure and the blocked set.

`--results` already carries the states. The summary, annotations, and
diagnostic index land with the cutover.

Gate: command tests over a run with several failures and blocked tasks, for
the terminal summary, the Actions annotations and step summary, and the
results JSON.

## Phase 3 — A Swift package build reports every failing module

A Swift package build keeps compiling every module whose dependencies built
after one fails, and Collider names each failing module with its first error
diagnostics instead of one reason for the whole package.

Stock SwiftPM stops a build at its first failing module; swift-build supports
building on (`continueBuildingAfterErrors`), and SwiftPM does not expose it.
Collider runs stock SwiftPM, so this phase waits on an upstream SwiftPM
option for it.
Until it lands, independent products and test lanes are separate tasks, and
each failing one is reported.

Gate: once SwiftPM exposes it, a package with two independent modules that
each fail to compile reports both modules and both errors in the task's
failure.
