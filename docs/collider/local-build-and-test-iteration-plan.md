# Local build and test iteration

Status: active. Phases 1 through 5 are complete. Phase 6 is open.
The six phases run in order, independently
of hosted job placement and desktop qualification.

## Invariant

One direct `collider test --changed --debug` invocation gives a developer
or agent actionable feedback on a routine edit in seconds. Collider owns
selection, scheduling, diagnostics and the record of work left to run.
Every check retains a way to run in full. A focused pass proves only the
cases it ran.

Collider owns the command and the evidence. The rendering, compositor
and Linux window client owners maintain their tests and fixtures. Keep
the [test selection rules](collider-architecture.md#choosing-tests),
[run records](collider-architecture.md#observation) and
[build qualification](collider-build-qualification.md) current as each
phase changes behavior.

## Starting evidence

The December 27, 2026 frame-graph debug run
`20261227T234617.422Z-4042941606` requested frame execution, frame planning,
render model and both GPU lanes explicitly. Its critical path explains
the 464.3 seconds from start to exit.

| Work in order | Wall seconds |
| --- | ---: |
| Resolve and build through the start of the DRM lane | 24.2 |
| DRM compositor renderer tests | 73.4 |
| DRM compositor render runtime tests | 6.7 |
| DRM Vulkan tests | 1.4 |
| DRM Linux host integration tests | 358.4 |

Headless tests ran for 112.3 seconds alongside DRM. Frame execution
reported a failing suite in 22 milliseconds of test time and finished
its executable about 27 seconds into the run. Planning and render model
reused results. In the next run, `20261227T235423.100Z-3647416258`, a
compile failed after 4.3 seconds and independent repeated window tests
kept the command open until 110.8 seconds.

These are historical command records. They identify work to investigate.
Overlapping Swift Testing durations cannot establish individual case
costs. Use virtual displays for correctness alone. Qualify GPU-influenced
performance on the physical display under the
[render benchmarking rules](../graphics/render-benchmarking.md), recording
display mode, render and scanout devices, clock policy and background load.
Leave that evidence open when the display is unavailable.

## Phase 1. Make the direct command sufficient

Show concise progress on a terminal and in captured output. Identify active
work, elapsed time and resource waits during long runs. Print each distinct
compiler or test failure as soon as the runner receives it, with task,
source location, test and parameter identity, diagnostic and relevant
context. Preserve distinct failures at one location. Group blocked work
under its causes. End with counts, elapsed time, run ID, omitted coverage
and the exact `collider logs` command for each failure. Keep complete logs,
exit status and hosted annotations intact.

Verify automatic Linux GPU choice against the display on both checkouts,
including a multi-GPU host, an explicit stable device link and an
ambiguous or missing device. Preserve explicit selection and fail clearly
when selection is unsafe. Remove obsolete workstation instructions only
after the default selects the intended GPU. Keep machine details local.

Teach direct invocation in the repository guide and Collider skill.
Use `collider runs`, `collider logs` and `collider report` for follow-up.
Remove the need for shell filters, output truncation, status recovery or
a separate agent mode.

**Complete.** A direct terminal run of FrameDrawsTests passed. Collider's
execution tests cover live diagnostics during independent work, distinct
parameters, redaction, crash output, cancellation, foreground ownership and
hosted annotations. Both checkouts select the active display GPU. Tests
cover missing and conflicting devices, explicit selection and link resolution.

## Phase 2. Attribute the wait

Extend `collider report` from the task critical path into test executables.
Record case and repetition identity, fixture setup and teardown, execution,
observable queue and resource waits, and renderer and device initialization.
Separate time to first diagnostic from time to exit. Show overlapping
intervals and summed CPU work separately. Mark unattributed time explicitly.
Use isolated cases to confirm suspected serialization or actor contention.
Keep observation out of product identity and update the
[diagnostic contract](ci-diagnostic-artifacts-contract.md) with the record.

Establish warm baselines for an unchanged invocation, a test-only edit,
a rendering function body edit, a shared interface edit, a focused
integration case and an early failure beside slow work. Include a UI edit
as a control outside rendering. Record selection, keys, reuse, compile,
link and execution costs, host load and the cost of collecting evidence.

**Complete.** The trace tests reconcile single, overlapping and interrupted
intervals. The [iteration baseline](collider-build-qualification.md#local-iteration)
isolates the frame-store cost. Swift Testing supplies no individual case
end or fixture boundary. Keep those costs unattributed unless the fixture
supplies evidence. Phase 4 owns fixture-specific investigation.

## Phase 3. Select the right verification

Keep the existing direct, contract and downstream classification based
on imports and compiled evidence. Within affected suites, let owners
declare the purpose of independently runnable groups in Collider's
catalog. Derive coverage from the existing graph. Split mixed suites when
their cases need different execution environments or costs.

| Purpose | Local selection |
| --- | --- |
| Unit and contract checks | Run for direct and contract changes |
| Focused integration | Run when affected and eligible on the host |
| Comprehensive integration | Name the full lane and explain what remains |
| Stress and qualification | Name the full matrix and its required environment |

Keep GPU, seat, sanitizer and quiet-machine work explicitly selected.
Keep the SDK release check where required. Preserve `--downstream` and
explicit full-lane execution. Show the same decision and reason in
`collider affected` and the test command. Missing evidence widens selection.
Key the actual cases, filters, seeds and repetitions so a subset cannot
satisfy a full result. Keep local prioritization out of hosted selection.

**Complete.** The focused selection passed 146 of the original 147 test
functions in 14 suites. The full lane retains the 16-case function.
Collider tests cover missing comparisons, edits to the suite and a failing
full lane after a focused pass. Hosted and hardware selections are unchanged.

## Phase 4. Reduce the cost of the tests

Use Phase 2 evidence to order work within each owner. Start with Linux
host integration and compositor rendering. Check the repeated pipeline
warm-ups, device creation, application launches and full-image scans.
The original DRM logs contain 230 warm-ups totaling about 56 seconds
inside the recorded work. Confirm how much lies on the critical path.

Advance a controlled clock for state transitions. Keep real clients and
real waits where the contract requires them. For window motion, check the
[test compilation rules](collider-build-qualification.md#swift-test-compilation)
and reduce repeated pixel scans while retaining detection of stray pixels
outside the window. Share immutable setup only where device loss, release
order and teardown remain independently testable.

Isolate the frame-store matrix of 16 cases and 160 steps per case. Keep
small deterministic regressions in the edit path and retain every seed,
pressure condition and lifecycle permutation in comprehensive runs.
Remove serialization only after proving resource independence.

**Complete.** The full frame lane passed 148 functions, including the
original matrix and a short two-path regression. All 12 window motion
checks passed after combining the two pixel scans. The idle-window
failure reproduced alone. Its Wayland trace showed the fixture withholding
the first callback. Waiting for the mapped buffer before releasing the
task passed twice. Physical-display costs remain open in
[local iteration](collider-build-qualification.md#local-iteration).

## Phase 5. Shorten the path to a result

Prioritize inexpensive checks that can expose failure early. Make local
`test --changed --debug` stop on the first actionable failure. Stop
admitting work, cancel outstanding actions safely, reap children and
release seats and locks. Preserve completed reusable work and the original
failure. Distinguish blocked, cancelled and unstarted work. Explicit full
runs and hosted verification continue collecting independent failures.

Investigate the repeated 14.5-second compositor renderer test compile.
Compare `collider plan`, resolved keys, `collider explain` and run records
for each edit. Identify required rebuilds, reusable products and tests
that must rerun. Follow the
[local compiler reuse findings](collider-build-qualification.md#local-edits-and-the-compilers-own-reuse).
Reconsider incremental state only if test-only recompilation dominates.
Require clean-build agreement after import, option and toolchain changes,
including identical rejection of broken callers.

**Complete.** The planner fixture fails a compile while another test is
active, records blocked, cancelled and unstarted work separately, then
reacquires the checkout and reuses the completed product. Comprehensive
tests still report independent failures. Debug lookups on the critical
path were avoidable. No compile recipe or input changed. The large suite
compile remains a cost on misses. Keep the qualified compiler reuse rules.

## Phase 6. Maintain the iteration budgets

Measure from command invocation through exit with warm local inputs and
the same edit, selection and host conditions. Include startup and planning.
Report median, range and spread with `collider report --trials`. Separate
cold work, remote restoration and contention. These are qualification
targets for representative workflows, never timing assertions in tests.

| Warm workflow | Target |
| --- | ---: |
| No changes or fully cached selection and resolution | Under 1 s |
| One focused unit test with its executable ready | Under 2 s |
| Routine body edit through relevant unit tests | Under 5 s |
| Routine edit through focused integration | Under 10 s |
| First actionable diagnostic | On receipt, before unrelated work finishes |

Track comprehensive and hardware runs separately. Investigate regressions
in work selected, rebuilds, reuse and execution before revising any budget.

**Gate.** Record repeatable procedures, measured results and open hardware
evidence in build qualification. Verify each target against its baseline
and reconcile the complete coverage inventory. Preserve command, selection
and cancellation rules in Collider architecture. Update the index and
references and retire this plan.
