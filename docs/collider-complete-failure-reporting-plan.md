# Collider complete failure reporting plan

Status: active. Phase 1 is complete. Phase 2 lands with
the [Collider Go rebuild](collider-go-rebuild-plan.md)'s cutover. Phase 3 is superseded by the
[Nucleus frameworks plan](nucleus-frameworks-plan.md).

## Invariant

A run reports every failure its selection has. A failed task stops only the
work that depends on it: everything independent of it still runs, and the run
ends with each failure and each task the failures blocked. Collider compiles
each Nucleus module as its own task, so every module whose dependencies built
compiles and each module that failed is reported. One red run therefore shows the complete set of breakages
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
- Each run's uploaded record keeps every failed task's log.

`--results` already carries the states. The summary and annotations land
with the cutover.

Gate: command tests over a run with several failures and blocked tasks, for
the terminal summary, the Actions annotations and step summary, and the
results JSON.

## Phase 3 — A Swift package build reports every failing module

Status: superseded by the [Nucleus frameworks plan](nucleus-frameworks-plan.md).
Collider compiles each Nucleus module as its own task, so Phase 1's planner
reports every failing module with its own log, and every module independent
of a failure still compiles.
