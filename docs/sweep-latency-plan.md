# Sweep latency plan

Status: active. Phase 1 is next. It lands alongside Phase 3 of the
[hosted CI plan](hosted-ci-plan.md), which fetches a product only for a task
whose identity says it is clean.

## Invariant

A sweep costs what its change requires. A revision that changes nothing a task
reads executes nothing, a revision that changes something executes exactly the
tasks that read it, and a protected-main run adds only a small fixed cost to
that work. No task re-executes to re-confirm a result its inputs already
determine.

## Established measurements

On the self-hosted M2 Ultra, an unchanged revision executed 33 tasks, all of
them forced:

- The planner forces host Swift work: Collider assumes SwiftPM owns the
  incrementality of every requirement whose execution is `.host`, so
  Collider's two test suites and core's macOS tests run on every sweep.
- Tasks declared to run every time: `core.sources`, `cef.depot-tools`, the SDK
  consumer build, the CEF tests, the release gates, the Swift SDK activation,
  discovery, and sysroot publication tasks, and the storage retention and
  assertion tasks.
- `linux.package-source-snapshot` is stamped with the source revision, so every
  revision re-runs the Linux package cohort beneath it.

On a hosted runner each forced task also starts from nothing, so it rebuilds
from cold what a fetched product would have supplied. Planning and input
hashing are the [planning latency plan](collider-planning-latency-plan.md)'s
subject and are not repeated here.

## Phase 1 — Identify host Swift work and tests by what they read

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

## Phase 2 — Retire the remaining forced tasks

Each remaining task declared to run every time either gains an identity from
what it reads, or states beside its declaration the state it checks that no
identity can name:

- `core.sources` and `cef.depot-tools` are keyed by their pinned revisions and
  validated by their outputs.
- The Linux package source snapshot carries the revision as provenance outside
  the payload identity, so packages that did not change are not republished.
- The Swift SDK activation, discovery, and publication tasks, and the storage
  retention and assertion tasks, keep running every time only where they assert
  machine state that can change between runs.

Gate: a sweep after an unchanged revision executes only tasks whose
declarations state the state they check, in under one minute. With hosted CI
Phase 3 in place, protected main run twice on the same revision with fresh
runners executes only those tasks the second time.

## Phase 3 — Shrink the fixed cost of a CI run

Measure each protected-main role job outside the sweep, on hosted runners:
checkout, runner setup, fetching Collider and products, the macOS SDK release
assembly, documentation, and publication. Remove each cost that does not
depend on what changed, starting with `collider package sdk` rebuilding the
SDK documentation `verify` already built. Record each task's measured peak
memory and CPU time beside its duration, and size a role job's runner from
them.

Gate: a protected-main run of an unchanged revision completes in under five
minutes from admission.
