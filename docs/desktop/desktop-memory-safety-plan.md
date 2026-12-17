# Desktop memory safety qualification

Status: active. Phases 1 and 2 are complete for the current handoffs.
Keep the [boundary inventory](desktop-handoff-qualification.md#boundary-review)
and [regression checks](desktop-handoff-qualification.md#regression-checks)
current as scheduling and render ownership change. Phase 3 lands with
[desktop concurrency](desktop-concurrency-plan.md) Phase 6.

## Invariant

A client controls its messages, descriptors, storage and exit time. No
combination of these inputs can make the desktop access invalid memory,
trap on a conversion or use a resource after retirement. Keep processing
unrelated work after a rejection. Test bounded resource use separately
from memory integrity. A leak can exhaust a session even when every
access stays in bounds.

Apply the [desktop vision](../strategy/nucleus-desktop-vision.md#memory-safety-at-every-boundary)
to the compositor, shell, session services and the shared runtime they
call. Carry each contract through generated code and native libraries to
the point where Nucleus can enforce it. Record dependencies on kernel,
driver and library behavior explicitly.

## Phase 1 — Account for unsafe boundaries

Complete. The inventory follows client data, descriptors and callbacks
through their adapters and names the last-use barriers. Reviewing the
control ring and transition lifetime exposed mutable backing and a lost
texture retirement. Both have regression coverage in Phase 2.

Extend the desktop ownership map with a reviewable inventory maintained
beside each owning module. Start at external inputs and follow the data
through disposal. Include Wayland and Xwayland, transfers, accessibility,
D-Bus, input devices, capture, graphics imports and display callbacks.

For each boundary record the entry points, owner, input authority, unsafe
operations, foreign dependencies, enforced preconditions, failure action,
last-use signal and behavioral tests. Group generated bindings by generator
contract and record exceptions individually. Include safe-looking wrappers
that promise safety to callers, unchecked concurrency conformances, escaped
pointers and callback contexts retained by foreign code.

Use Collider's strict Swift memory safety diagnostics as the starting
point. Record which targets and generated sources receive those checks
and which operations the compiler trusts. Reconcile compiler findings
with the inventory on each affected build. Report additions, removals and
uncovered paths by module. Require review of each new trust assumption
even when the total number falls. Count a boundary once across callers.

Gate on tracing each external input to its first checked representation
and each retained object to its final owner. Assign every outstanding
assumption a named adapter and a verification or removal step in Phase 2.
An acknowledged diagnostic alone supplies no evidence of correctness.

## Phase 2 — Enforce contracts and exercise failures continuously

Complete for the first channels. The rotating wire run, rejection and
continued presentation, sanitizer checks and [window churn](desktop-handoff-qualification.md#retained-storage-after-window-close)
passed. Keep the same checks on each new owner. Client isolation owns
stalled external reads, reply handling and charging results through delivery.
System-wide resource pressure and teardown remain Phase 3 work.

Keep parsing, state transitions and policy in checked Swift. Prefer scoped
borrows and spans for synchronous access. Transfer owned values or explicit
leases across asynchronous boundaries. Remove redundant native wrappers
and dependencies. For each remaining unsafe adapter, document beside the
operation how it establishes bounds, alignment, initialization, lifetime,
thread affinity and reentrancy where applicable. Keep unchecked promises
private to the smallest implementation that can uphold them.

Exercise the following contracts in Collider against the production paths.

| Boundary | Required behavior |
| --- | --- |
| Protocol and IPC | Validate lengths, arithmetic, object state and descriptor counts before use. Reject invalid requests according to the protocol. Dispose of unclaimed descriptors on every exit. |
| Shared memory | Require a stable backing range for direct access or read into owned storage with checked failure handling. A size check before mapping cannot guarantee future access. Handle short reads and changes during copying. Treat pixels as mutable and copy control data before validating and using the same copy. |
| Native callbacks | Keep context alive through callback completion. Test synchronous reentry, cancellation and late completion after the receiver disappears. |
| Graphics and display | Track each consumer of imported storage through GPU, scanout and capture completion. Client disconnect and cancellation cannot authorize early reuse. |
| Queues and allocations | Test below, at and beyond each admission limit. Reject excess work before allocating or retaining resources. Restore capacity after failure. |

Build on Wayland wire mutation and ownership tests. Retain minimized
inputs for valid traffic, malformed messages and lifecycle sequences.
Replay the corpus on affected changes. Add bounded, reproducible fuzzing
on each affected build and longer rotating runs on a recurring CI schedule.
Include the seed, corpus revision, execution budget and target in the task
identity so fresh runs cannot reuse stale pass records. Preserve failing
inputs and promote each fix to a deterministic regression.

Run failure cases in a supervised fixture. Require a second client to
complete a round trip and present a frame in the same compositor process
after rejection. Check resource balances after draining and fail on a
trap, unexpected exit, timeout or restart. Use the corresponding progress
probe for services outside the compositor.

Extend the existing [sanitizer lanes](../collider/ci-architecture.md#sanitizer-lanes).
Use AddressSanitizer for memory and lifetime cases, UndefinedBehaviorSanitizer
for supported instrumented operations and ThreadSanitizer for overlapping
handoffs and teardown. Record uninstrumented libraries and hardware paths.
Exercise those contracts with adapter tests and device qualification.
Keep sanitizer timings out of performance comparisons.

Gate on reviewed contracts for every Phase 1 entry, reproducible corpus
replay, a completed rotating run and passing applicable sanitizer lanes.
Each later migration extends the inventory, fixtures and lane selection
in the same change.

### Later NitroUI consumers

Apply these checks as [native integration](../frameworks/nitro-ui/nitro-ui-native-integration-plan.md)
lands, without waiting for it to complete this plan. Inventory generated
layout bindings, borrowed node identities, unretained callback contexts,
hybrid references, retained JavaScript functions and external GPU leases.
Test wrong-runtime access, generation reuse, callback reentry, abandoned
render, unmount during measurement and late results after runtime shutdown.
Exercise prompt and delayed garbage collection. Require deterministic
native cleanup and wait for final GPU use independently of collector timing.
Repeat on generator and runtime upgrades.

## Phase 3 — Qualify the integrated desktop

Combine client churn, slow consumers, resource pressure, output removal,
lock, revocation and shutdown with the desktop concurrency lifecycle tests.
Control completion order in fixtures. Repeat device-dependent cases on
physical hardware. Verify that stale completions cannot reach replacement
owners, every lease ends exactly once and live resources return to the
expected steady state after repeated cycles. Explain retained caches with
measured limits.

Gate on continued service for unaffected clients, bounded recovery,
balanced ownership and zero sanitizer reports. Publish the tested revision,
workloads, instrumentation coverage, outstanding trust assumptions and
changes in unsafe boundaries. Distinguish observed results from guarantees
enforced by types or isolation.

Move the enduring review and lifetime rules into the
[runtime architecture](../architecture/nucleus-runtime-architecture.md) and the recurring
checks into the [CI architecture](../collider/ci-architecture.md). Keep the inventory
and regression cases current after this plan closes.
