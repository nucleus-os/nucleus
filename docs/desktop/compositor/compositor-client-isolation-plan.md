# Compositor client isolation

Status: active. File and XCB isolation are implemented. Qualification is
in progress. Extend the [desktop baseline](../desktop-handoff-qualification.md)
from the first two [desktop concurrency](../desktop-concurrency-plan.md)
phases. Desktop concurrency Phase 3 follows this plan.

## Invariant

A slow client, filesystem or X server cannot hold the compositor actor.
Each accepted operation owns bounded storage and has one terminal outcome.
A stalled operation cannot delay an unrelated client's input, presentation
or cleanup. Keep the actor authoritative for protocol and desktop state.

The [server](../wayland/swift-wayland-architecture.md#limits-and-scheduling) owns transport fairness,
retained protocol budgets and SHM. Reuse its admission, wakeup, descriptor
and cancellation machinery. This plan covers the work a handler starts
after a request has passed wire validation.

## Phase 1 — Establish the cost and ownership of external work

Trace the route from readiness through handler, external work, completion
and retirement. Include ICC creation, virtual keymaps, gamma ramps, X11
properties, selections, cursor images, child readiness and diagnostic sinks.
Record which operations wait, which allocate from client sizes, and which
already run elsewhere. Include metadata queries, parsing, flushes and close.
Trace operation identity, sizes and timing without payloads or keystrokes.

Extend the [desktop baseline](../../graphics/render-benchmarking.md#desktop-responsiveness)
without resetting the original allowances. For each external owner apply
the [channel contract](../desktop-concurrency-plan.md#phase-2--establish-bounded-handoffs-and-executor-rules).
Separate CPU parsing cost from time waiting for a file or peer. Register
worker demand and result storage for the process-wide scheduling budget.

Use the [delivery workload](../../graphics/render-benchmarking.md#wayland-session-delivery)
on the qualified server. Add deterministic fixtures that withhold the first
read, pause between chunks, stall an X reply, delay completion delivery and
disconnect before each transition. Keep a second client typing, presenting
and capturing. Use virtual time for ordering and real processes for latency.
Freeze matched idle and loaded distributions over at least ten pairs,
including p99 input latency, longest actor turn, deadlines and peak bytes.

**Gate.** Every waiting path has a named owner and a replayable observation.
Record the largest legitimate operation and concurrent burst per class.
Derive per-client and display limits for bytes, descriptors, outstanding
work and queued results before changing execution. Preserve the measurements
with the tests and explain any path excluded from the migration.

The [maximum profile replay](../../graphics/render-benchmarking.md#wayland-session-delivery)
identified a foreground delay inside a single service turn. The
[handoff review](../desktop-handoff-qualification.md#callback-ownership-and-failure-checks)
records the file, X reply and worker boundaries. Preserve the actor
baseline for comparison. A controlled peer withholds setup and atom
replies. No pre-migration X-stall timing distribution was recorded.
The original [desktop allowances](../../graphics/render-benchmarking.md#desktop-responsiveness)
still apply.

## Phase 2 — Bound file work from admission through delivery

[Client file jobs](../wayland/swift-wayland-architecture.md#limits-and-scheduling)
now cover profiles, virtual maps and ramps. The scheduler tests withhold
a pipe read, saturate admission, advance a second client, disconnect the
sender and check final credit. A four-worker test fills the client and
display allowances and reuses an object number before releasing results.
Native parser scratch and revocation during compilation need separate checks.

Move the reads and validation in [ColorManagement.swift](../../../desktop/compositor/Sources/CompositorWaylandRuntime/ColorManagement.swift)
and [InputXkb.swift](../../../desktop/compositor/Sources/CompositorInput/InputXkb.swift)
off the actor. Include seekability and extent checks. Preserve the existing
32 MiB ICC and 16 MiB keymap ceilings and enforce the smaller applicable
aggregate allowance before allocating. Account for parsed storage as well
as input. Capture owned immutable bytes before interpreting a profile or map.
Keep native parser objects on their owning executor. Transfer only safe
owned results. Never reparse a large payload synchronously on delivery.

Use bounded blocking workers outside the cooperative pool. Reserve capacity
for SHM separately so slow profiles cannot exhaust presentation workers.
Reject unsupported backing with the protocol-defined outcome. Use process
isolation for work that must be interruptible but cannot be cancelled safely
in a worker. A timeout invalidates delivery. It cannot release the charge
for a descriptor, running task or retained result still in use.

Move [gamma](../../../desktop/compositor/Sources/CompositorWaylandRuntime/Gamma.swift)
onto the same accounting contract. Its current worker count drops before
the actor consumes the result. Charge through disposal and release exactly
once on cancellation, failure or adoption. Bound completion processing per
turn and rearm the reactor while results remain.

Preserve request order. Validate an ICC file before a dependent create can
succeed. Deliver the correct creator error or image-description failure.
Keep key and modifier events behind the relevant keymap, publish a new map
and state together and discard obsolete work on keyboard revocation. A
replaced gamma controller cannot write the new controller's ramp. Match
connection, resource generation, operation and target before delivery.

**Gate.** Exercise short and failed reads, interrupted reads, truncation,
invalid profiles and maps, replacement, out-of-order completion, teardown
and numeric ID reuse. Saturate each worker class and its result queue.
Prove ordered dependent requests, progress by unaffected clients and exact
recovery of charges after the last worker relinquishes its result.

## Phase 3 — Remove Xwayland round trips from the compositor actor

The [channel](../../../desktop/compositor/Sources/CompositorXwayland/XwaylandIO.swift)
owns one server generation. One acknowledged delivery at a time preserves
event and property revision order. The actor checks window identity and
selection generation. Setup, stalled atom replies and queue exhaustion
have controlled peer tests. Repeat real keyboard, mapping, clipboard and
restart checks after changes.

Give one I/O owner the XCB connection, cookies, reply storage and flushes.
Keep XWM policy on the compositor actor. Replace synchronous reply retrieval
in [property refresh](../../../desktop/compositor/Sources/CompositorXwayland/XwaylandPropertyIO.swift),
atom setup, extension discovery, cursor queries and the
[clipboard](../../../desktop/compositor/Sources/CompositorXwayland/XwaylandClipboard.swift)'s
atom names and property reads with bounded requests and typed results. Cover initial connection, outbound backpressure and
shutdown as well as steady state. No actor waits for a reply or joins a
blocked owner. Supervise Xwayland independently through exit and restart.

Tag requests with server generation, window lifetime and property revision.
Batch related reads and publish a coherent initial window state. Coalesce
superseded refreshes only where intermediate observations are disposable.
Preserve focus, selection transfer, map, configure and destruction order.
Bound property lengths, pending replies, event batches and diagnostic output.
Invalidate old work before admitting events from a replacement server.

**Gate.** A controlled X peer withholds replies and stops reading. A native
window remains responsive. Exercise destroy and XID reuse, changing titles
and hints, selection transfer, cursor changes, failed startup and restart
with requests pending. Check real Xwayland mapping, focus and clipboard on
the KMS tier. No old result alters the replacement server's state.

## Phase 4 — Qualify the combined load

The [combined workload](../../graphics/render-benchmarking.md#wayland-session-delivery)
suspends the session's X server during pressure. Compare it with the
separate controls. Suspending the server does not guarantee a pending
X reply, so keep the controlled peer tests independent.

Repeat Phase 1 with concurrent file jobs, a stalled X peer, a blocked
Wayland reader and connection churn. Exercise one below, at and above
each limit, including aggregate exhaustion by individually compliant peers.
Resume blocked work after revocation, output replacement, lock and shutdown.
Check high-water marks during saturation and after cleanup.

**Gate.** No unrelated runnable peer misses its service round. No extra
presentation deadlines are missed against matched idle runs. Median paired
regressions for p99 input latency and actor occupancy stay within Phase 1
noise allowances. Every operation reaches a terminal state and all accounted
resources return to baseline after work retires. Run the affected Collider
runtime, session and sanitizer lanes. Record the ownership and limits in
[Swift Wayland architecture](../wayland/swift-wayland-architecture.md), publish the
measurements in [render benchmarking](../../graphics/render-benchmarking.md), mark this
plan complete and remove it from the active order.
