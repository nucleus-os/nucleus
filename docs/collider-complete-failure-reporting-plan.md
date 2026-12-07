# Collider complete failure reporting plan

Status: active. Phases 1 and 2 are complete; Phase 3 is implemented and
awaits its CI gate.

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

## Established behavior

- `TaskEngine` schedules through `withThrowingTaskGroup`. The first task that
  throws ends `group.next()`, the group cancels every running task, and those
  tasks are recorded as `cancelled`. Pending tasks are never recorded at all.
- `TerminalRunEvent` names one `failedTask`, and the terminal summary, the
  GitHub Actions reporter, and the CI diagnostic index all report that one.
- SwiftPM's `makeBuildRequest` never sets swift-build's
  `SWBBuildRequest.continueBuildingAfterErrors`, which defaults to false, so a
  package build stops scheduling modules at its first error.
- A task's success is recorded in task state when it completes, independent of
  how the run ends, so work that finished in a failed run is not re-executed.

The cost of the current behavior is measured: the Linux lane went red at one
revision with about ten independent breakages (a toolset flag, the SDK
identity, missing imports, a stale integration test, Skia linking), and each
was visible only after the one before it was fixed.

## Phase 1 — The engine runs past a failure

When a scheduled task or Swift package build fails, the scheduler records the
failure and keeps going:

- The failed task's transitive dependents leave the pending set. Each is
  recorded with a new `TaskEvent.blocked(task:by:)` naming the failed tasks it
  depends on, directly or transitively.
- Running tasks are left to finish, and every pending task that does not depend
  on a failure is still scheduled.
- When nothing more can run, the engine throws one `RunFailure` carrying every
  `ExecutionFailure` and the blocked tasks grouped by cause.
- `TerminalRunEvent.failedTask` becomes `failedTasks: [TaskID]`.

This replaces the first-failure path; there is no option to restore it. Local
runs keep going too: a run reports the state of its whole selection, and a
developer who wants to stop early interrupts it. Run records written by an
earlier Collider are pruned rather than migrated, since they are diagnostics,
not state.

Gate: engine tests over a graph with two independent failing tasks, a dependent
of one of them, and an independent task that succeeds. Both failures are
recorded, the dependent is blocked naming its cause, the success executes and
its state is recorded, and the run ends failed with both failures. An
interruption test shows a stopped run still records running tasks as cancelled
and nothing as blocked. `swift test --package-path collider/engine` and
`swift test --package-path collider` both pass.

Achieved: the scheduler's child tasks return a failure as a result, so only an
interruption throws. A failure blocks its transitive dependents, each naming
every upstream failure, and the run throws `RunFailure` with all failures.
Records carry `failedTasks` and `blocked` events; old manifests migrate once.
Evidence: `aRunKeepsGoingPastAFailureAndReportsEveryFailure` and the
interruption test pass; both Collider test packages pass.

## Phase 2 — Every report names every failure

- The terminal summary lists each failed task with its reason and stage log,
  then the blocked tasks, counted per cause.
- The GitHub Actions reporter emits one error annotation per failed task, as it
  does now, and its markdown run summary lists every failure and the blocked
  tasks per cause.
- `collider runs` and its JSON report carry `failedTasks` and the blocked set.
- The CI diagnostic bundle's index records each failure and the blocked set.

Gate: reporter tests over a recorded run with several failures and blocked
tasks, for the terminal summary, the GitHub Actions summary and annotations, and
the JSON report. Both Collider test packages pass.

Achieved: the terminal summary counts blocked tasks and lists each failure
with its reason, log, and how many tasks it blocked; the Actions step summary
has a failed-task table; the command prints and records every failure; `collider
runs`, `collider runs watch`, and the diagnostic index carry `failedTasks`.
Evidence: `terminalSummaryNamesEveryFailureAndWhatItBlocked` and
`aRunFailureReportsEachFailedTask` pass; both Collider test packages pass.

## Phase 3 — A Swift package build reports every failing module

The Nucleus SwiftPM driver sets `continueBuildingAfterErrors` on the
swift-build request it makes, in the `nucleus-os/swift-package-manager` fork.
swift-build then compiles every module whose dependencies built, and each
failing module's diagnostics reach the driver's event stream. Collider's Swift
build failure names each failing module with its first error diagnostics,
instead of one reason for the whole package.

A package's tests run only when its test product links, so a test module that
fails to compile still keeps that package's tests from running; the failure
names the module rather than the build.

Gate: a driver test in the fork over a package with two independent modules
that each fail to compile reports both modules and both errors. A Collider test
over that driver output names both modules in the task's failure. A filtered
`collider test` run over a Linux lane passes with the new driver.

Implemented: the fork's Nucleus options set `continueBuildingAfterErrors`, its
message handler reports each failed command, and the driver emits a
`commandFailed` event naming the module. Collider's Swift build failure names
every failed module. The fork test `nucleusBuildsContinueAfterErrors` and
Collider's `aSwiftPackageFailureNamesEveryFailedModuleOnce` pass; the build of
two failing modules through the driver lands with the next CI sweep.
