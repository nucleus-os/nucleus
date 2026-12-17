# Collider lane diagnostics

Status: active. Start Phase 1 after independent SDK publication and unified
promotion in the [developer workflow sequence](../README.md#developer-workflows).

## Invariant

Report a failure followed by a pass as two observations of the same lane.
Keep each attempt's original result, log and effect on verification. The
comparison neither retries the lane nor qualifies a product. Diagnose the
cause separately.

## Phase 1 — Identify comparable executions

Use the [attempt records](ci-diagnostic-artifacts-contract.md#contents).
For each executed lane retain its full task key, name, role, target, revision,
run, attempt, job, outcome and link to the task log. Distinguish an assertion,
crash or lane timeout from a runner, transfer or publication failure. Record
the seed and relevant execution conditions where available. Keep diagnostics
outside all task identities.

Match a failure with a later, independently executed pass of the same lane,
key and role within one trust domain. Require recorded execution of the
test body. Exclude cache hits, reused results, cancellations, blocked tasks,
infrastructure failures and incomplete evidence. Distinguish differing
environments and seeds in the report. A match warrants investigation and
does not establish a root cause.

**Gate.** Use a controlled fixture that fails once and succeeds on its next
explicit execution. Check separate attempts of one run and distinct runs.
Record both outcomes. Change the key, role, trust domain or test filter,
replace the pass with a hit and interrupt a run. None may yield a match.

## Phase 2 — Report the evidence

Give `collider report` an explicit comparison over selected attempts. Keep
the [single-attempt report](ci-diagnostic-artifacts-contract.md#reports)
unchanged. Use the same comparison in the scheduled sweep summary over
retained protected runs. Show the lane, key, both attempts, conditions and
log links. Identify the comparison window and unavailable history. Preserve
artifact access controls, size limits and redaction. Keep raw logs with
their original run and handle expired artifacts explicitly.

**Gate.** The fixture appears once in the text report, JSON and sweep
summary with the failure still visible. Two jobs with the same display
name stay distinct. Missing logs never imply success. Verify unchanged
keys, job selection, exit status and publication decisions.

For the [lost observed update](collider-build-qualification.md#open), read
the next failure's token counters before changing NucleusUI. Identify the
last completed callback, notification or scheduled update. If that evidence
implicates the hand-written scheduling loop, evaluate Swift's `Observations`
against the retained UI tests for update timing, coalescing, cancellation
and transaction completion. Keep the UI diagnosis independent of this gate.

Document the comparison in the [diagnostic contract](ci-diagnostic-artifacts-contract.md)
and [CI diagnostics](ci-architecture.md#diagnostics). Update command help
and regenerate the Collider skill with the command change. Record the
fixture results in [build qualification](collider-build-qualification.md)
and retire this plan.
