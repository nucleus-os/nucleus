# Sweep latency plan

Status: active.

## Invariant

A sweep costs what its change requires. A revision that changes nothing a task
reads executes nothing, and a revision that changes something finishes within a
bounded margin of its critical path: work that does not depend on other work
runs beside it while the machine has room. No task re-executes to re-confirm a
result its inputs already determine, and none waits for a slot the machine
could have filled.

## Established measurements

The sweep is about 125 tasks on the M2 Ultra (24 cores, 128 GiB).

| Run | Executed | Execution | Critical path |
| --- | --- | --- | --- |
| `da76a552`, no task input changed | 33 | 5–6 min | — |
| `44921e48`, one NucleusUI source file | 71 | 29.4 min | 5.6 min |

Two mechanisms account for nearly all of it.

**A floor of forced work.** 33 tasks execute on every sweep whatever changed:

- Host Swift work is forced by the planner: Collider assumes SwiftPM owns the
  incrementality of every requirement whose execution is `.host`, so Collider's
  two test suites (94 s and 17 s) and core's macOS tests (74 s) run every time.
  They are `hostExclusive`, so nothing runs beside them.
- Tasks declared to run every time: `core.sources` (14 s), `cef.depot-tools`
  (13 s), `sdk.consumer.macos-arm64` (30 s), the CEF tests (26 s), the release
  gates, the Swift SDK activation, discovery, and sysroot publication tasks,
  and the storage retention and assertion tasks.
- `linux.package-source-snapshot` is stamped with the source revision, so every
  revision re-runs the Linux package cohort, lifecycle qualification, and
  publication beneath it for both architectures.

**One container task at a time.** `TaskLaneLimits.oci` is 1, and every
container receives the whole machine. The limit was chosen while four-hour
Chromium browser builds were in the graph; it measured seven eighths of a sweep
as waiting for the lane and accepted it. Those builds are gone. In `44921e48`,
25.2 of the 29.4 task-minutes were container work, executed one task after
another behind a 5.6-minute critical path, with 323 minutes of accumulated
scheduling wait.

Planning (24 s) and input hashing (13 s) are the
[planning latency plan](collider-planning-latency-plan.md)'s subject and are
not repeated here.

Under the [hosted CI plan](hosted-ci-plan.md) the sweep runs as one job per
build role on hosted runners, each starting with nothing but the products it
fetches. Phases 1 and 5 decide whether a task executes at all, and on a fresh
runner a task that executes needlessly also rebuilds from cold, so they matter
more there. Phases 2 through 4 admit work within one role job's runner, and
Phase 6 measures a hosted run.

## Phase 1 — Identify host Swift work and tests by what they read

Status: active.

Host Swift requirements get the identity container requirements already have:
the package source graph's target digests, the resolved dependency pins, the
build configuration, and the host toolchain, named by the selected Xcode's
build version, the Swift compiler's version, and the macOS SDK's build version.
Files a test reads outside its package are declared as inputs. The planner stops
forcing host requirements, and SwiftPM keeps owning incrementality inside a run
that executes.

Tests are deterministic functions of those inputs. A test task re-executes when
an input changes or when `--rebuild` selects it, never to re-confirm a pass.
Every test task whose rationale for running every time was only that it is a
test loses the declaration: core's macOS tests, the SDK consumer build, the CEF
tests, and the release gates.

Gate: a sweep after an unchanged revision executes none of Collider's tests,
core's macOS tests, the SDK consumer, the CEF tests, or the release gates, and
a change to any declared input re-executes exactly the tests that read it.

## Phase 2 — Size container work by measurement

Status: planned.

Record each container execution's peak memory and CPU time beside its
duration, keyed by workload like the duration estimates. A task's allocation
is its measured demand with headroom, bounded by the machine; a workload with no
samples takes the whole machine, as today.

Gate: every container workload in a sweep has a recorded demand, and the
recorded demands of the `44921e48` work show which tasks could share the
machine.

## Phase 3 — Admit container work while it fits

Status: planned.

The container lane admits a ready task while the allocations of the running
tasks and its own fit the machine's cores and memory, less a host reserve. A
task with no recorded demand, or one whose demand is the whole machine, runs
alone. Claims still serialize tasks that share writable state.

Gate: the one-file NucleusUI change finishes within one and a half times its
critical path, with no task killed for memory and no test whose result depends
on whether it ran alone.

## Phase 4 — Run host work beside container work

Status: planned.

`hostExclusive` means no other task runs at the same time. Host test and build
work declares its demand like container work and joins the same admission, so
a host test runs beside container work when both fit.

Gate: Collider's and core's macOS tests overlap container work in a sweep that
executes both.

## Phase 5 — Retire the remaining forced tasks

Status: planned.

Each remaining task declared to run every time either gains an identity from
what it reads, or states beside its declaration the state it checks that no
identity can name:

- `core.sources` and `cef.depot-tools` are keyed by their pinned revisions and
  validated by their outputs.
- The Linux package source snapshot carries the revision as provenance outside
  the payload identity, so packages that did not change are not republished.
- The Swift SDK activation, discovery, and publication tasks, and the storage
  retention and assertion tasks, keep running every time only where they assert
  machine state that can change between sweeps.

Gate: a sweep after an unchanged revision executes only tasks whose
declarations state the machine state they check, in under one minute.

## Phase 6 — Shrink the fixed cost of a CI run

Status: planned.

Measure each protected-main role job outside the sweep, including checkout,
runner setup, Collider's own build or fetch, product fetch, the macOS SDK
release assembly, documentation, and publication, and remove each cost that
does not depend on what changed.

Gate: a protected-main run of an unchanged revision completes in under five
minutes from admission.
