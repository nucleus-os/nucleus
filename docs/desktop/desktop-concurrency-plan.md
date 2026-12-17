# Desktop concurrency and scheduling

Status: active. The [ownership audit](../architecture/system-architecture-qualification.md#post-split-sdk-audit) is complete.
Phases 1 and 2 and [client isolation](../graphics/render-benchmarking.md#client-isolation-and-frame-timing)
are complete. Continue with Phase 3. Preserve the [baseline](desktop-handoff-qualification.md)
and extend the handoff checks with each migration.
The [execution order](../README.md#compositor-responsiveness-and-display-correctness)
interleaves this plan with rendering. Complete
[desktop memory safety](desktop-memory-safety-plan.md) Phases 1, 2 and 3
with Phases 1, 2 and 6 here, respectively. Each intervening migration
updates its safety contract and regression coverage before use.

## Invariant

A ready desktop operation waits only for work it depends on and a bounded
share of its owner's time. Each mutable state machine has one owner. Give
work a separate execution context when blocking, thread affinity or a
measured latency requirement demands it. Preserve the existing
[process boundaries](../architecture/nucleus-runtime-architecture.md#session-processes).

The compositor must keep processing input while a renderer records, an
X server stops replying or a client file read stalls. An already published
animation can advance while the UI actor is busy. New focus decisions
require the interaction owner. A blocked GPU cannot promise fresh pixels.
Keep the last permitted image and continue servicing independent work.
Report precisely which owner, output and operation lost progress.

Keep executor placement local to the desktop. Shared state machines must
also progress under the [single-threaded host](../platforms/web/nucleus-web-platform-plan.md#phase-3--return-control-to-the-host).
Use explicit ownership, bounded turns and cancellable completion.
A separate thread can satisfy desktop latency requirements. Never require
that thread to unblock the portable caller.

### Target data flow

```text
libinput ──► input source ──► interaction and scene owner ◄── Wayland clients
                                     │           │
                    authorized cursor│           │ immutable revision
                                     │           ▼
                                     │    render scheduler ◄──► CPU workers
                                     │           │
                                     │           ▼
                                     │       GPU owner
                                     │           │ presentation offer
                                     ▼           ▼
                                  display owner ──► KMS
```

The display owner returns targets to the scheduler and scene owner. It
reports presentation to the scene owner for client feedback and releases
display uses to their resource owners. GPU completion returns separately.
For [display composition](compositor/display-composition-plan.md) the
scheduler can offer eligible images directly to the display owner.
Mixed offers include the GPU results they need. The display owner
arbitrates shared plane resources without a global frame barrier.
No owner blocks waiting for a reply along a return edge.

## Phase 1 — Map ownership and establish the baseline

Complete. The route inventory records synchronous waits and migration
owners. Idle wake accounting, virtual queue peaks, the physical phase
sweep, [500 matched presentations](desktop-handoff-qualification.md#matching-an-input-to-gpu-work)
and the 4K storage review establish the baseline. Physical cursor timing
and contention qualification remain with their respective migrations.

Start with the accepted domain ownership map. Revalidate every handoff
against the current graph, including native callbacks and service edges.
Measure the post-restructuring baseline before changing execution. Compare
with the earlier Wayland qualification to separate structural changes from
scheduling effects. A framework boundary alone never requires a new queue.

Trace one pointer movement, keyboard press, surface commit, output change,
frame copy, lock and shutdown from readiness through final disposal. Map
the current owners in [CompositorRuntime](../../desktop/compositor/Sources/RenderServerRuntime/CompositorRuntime.swift),
[InputHost](../../desktop/compositor/Sources/CompositorInput/InputHost.swift),
[DisplayFrameDemand](../../desktop/compositor/Sources/RenderServerRuntime/DisplayFrameDemand.swift)
and the application and shell loops. Include native callbacks, hidden waits
in destructors and every operation still triggered only by a main-loop turn.

Use this target ownership table to classify each handoff. A row describes
authority over state. Several rows can share a thread where their progress
requirements permit it.

| Owner | Mutable state and decisions | What crosses the boundary |
| --- | --- | --- |
| Compositor main actor | Server objects, seat policy, focus, constraints, layout, lock authority and scene transactions | Ordered input records, admitted commits, immutable revisions, typed outcomes |
| Input source | libinput context, device inventory, timestamps and source sequence | Owned samples and lifecycle barriers |
| Display owner per DRM device | KMS state, output clocks, plane selection, atomic commits, page flips and scanout retirement | Frame targets, presentation offers, cursor state, generation-tagged outcomes |
| Render scheduler | Per-output demand, selection of scene revisions, animation evaluation, damage and preparation | Immutable work and completed plans |
| GPU owner per render device | Native encoders, Graphite context, physical resources, queue access, imports, submission serials and GPU retirement | Opaque resource identities, synchronization transfers, completion records |
| CPU workers | One bounded preparation or recording job at a time | Immutable inputs and ordered results |
| External I/O owners | File jobs, XCB connection and other potentially blocking operations | Admitted requests and charged results with cancellation identities |
| Application or shell UI actor | Views, layout, user callbacks, model state | Input, configuration and immutable scene intent |
| Linux client connection owner | Socket, proxies, object table, protocol order and flush | Complete surface transactions, typed events, timing and release records |

Keep user callbacks out of device and connection owners. Keep the server
actor separate from application connection reactors even for in-process
fixtures. Name the one owner of each descriptor registration and timer.
No state transition depends on two owners holding each other's locks.

**Gate.** Capture the [responsiveness baseline](../graphics/render-benchmarking.md#desktop-responsiveness)
before changing execution. Record the wait dependencies and queue high-water
marks for each route. Give every synchronous edge an owner and a migration
phase. Confirm the idle desktop sleeps and record wakeups by source.

## Phase 2 — Establish bounded handoffs and executor rules

Complete for render wake, server service, SHM and decode admission.
[Regression checks](desktop-handoff-qualification.md#regression-checks)
cover publication during drain, close and late completion, notification
failure, exhaustion, cancellation and authority after output replacement.
Client file jobs and XCB now have [separate owners](desktop-handoff-qualification.md#callback-ownership-and-failure-checks)
and bounded delivery. Three combined virtual KMS runs missed no targets.

Implement each channel with its first real producer and consumer. Start
with the compositor wake and server service records. Apply these same
checks at every subsequent owner migration. Delete replaced registrations
and entry points when moving their callers.

Use Swift isolation for state ownership. For an owner requiring a particular
OS thread, use a serial executor serviced by that thread's reactor or native
run loop. Assert thread and actor ownership at callback entry, resource
creation, use and destruction. A serial task queue alone cannot establish
thread affinity. Never run a blocking syscall, driver wait or thread join
on Swift's cooperative pool or an interactive actor. Use structured tasks
for cancellable orchestration and bounded workers for synchronous jobs.

Make each transition synchronous within its owner. Before suspending, commit
the reservation and record its generation. After resuming, verify that it
still belongs to the same operation. Finish mutating the queue or table
before invoking handlers. Test cancellation and reentrancy during delivery.
Use [NucleusSynchronization.Lock](../architecture/nucleus-runtime-architecture.md#locks)
for small shared sections. Move callbacks and final releases outside the
lock. Document lock order and the longest operation inside each section.
Keep native objects confined even when a message is dropped on another
thread. Send retirement identities back to the owning executor.

For every channel, specify producer set, consumer, ordering unit, maximum
items, retained bytes, rights, wake mechanism, admission failure and close
behavior. Charge shared storage through its last use and report both
logical occupancy and unique physical bytes. Transfer a charge when work
moves. Reserve result capacity before starting a job. Include queued,
running, cancelled and completed work in the same bound.

| Traffic | Admission and delivery |
| --- | --- |
| Published scene | Keep one newest unclaimed snapshot. Transfer outstanding damage and obligations before disposing of its predecessor. |
| Cursor position | Keep the latest authorized position per output and image generation, retaining the old bounds needed to erase it. |
| Input and protocol operations | Preserve ordered transitions. Apply bounded service and stop admission at the source where possible. |
| Presentation, buffer uses and releases | Reserve completion records at admission. Retire each obligation exactly once, including after cancellation. |
| Lock, revocation, device loss and shutdown | Keep independently observable control state with generation and acknowledgement. Reserve service even when data queues are full. |
| Diagnostics | Bound storage, count drops and forbid backpressure on frame or input work. |

The [render wake](../../desktop/compositor/Sources/RenderServerRuntime/CompositorRenderWakeSink.swift)
now shares the reactor's control eventfd. The thread sanitizer harness
drives the production latch and reactor together. Publish work before waking. Coalesce
redundant wakes without losing a transition between empty-check and sleep.
Drain a budget, self-signal remaining runnable work, and wait for actual
readiness when blocked. Prevent descriptor reuse during notification and
closure. A permanently failed wake terminates or repairs the route with
an explicit outcome. Avoid a general message bus or a second event loop
for the same descriptor.

**Gate.** Use deterministic interleavings for publish during drain, wake
before sleep, simultaneous close and enqueue, full queues, receiver failure,
late completion and recycled descriptors. Verify no lost wake, double
disposal, busy loop or leaked charge. Run ThreadSanitizer and owner-thread
assertions on real handoffs.

## Phase 3 — Schedule competing work

Keep native scheduling independent of JavaScript. When [NitroUI](../frameworks/nitro-ui/nitro-ui-native-integration-plan.md)
lands, reuse the same tracing and contention fixtures for the shared UI
runtime. Attribute tasks, synchronous commits, gesture callbacks, microtask
drains, layout and frame publication to their roots. Measure time until
other roots and native event sources progress. Coalesce superseded resize
work and bound admission at producer boundaries. Preserve microtask ordering
and commit atomicity. Schedule fair work between turns. Test slow callbacks,
a self-replenishing queue and runtime failure under supervision. Record
same-actor stalls separately from independent compositor progress.

Replay [client pressure](../graphics/render-benchmarking.md#client-isolation-and-frame-timing).
Account separately for the 2.192 ms executor resume, the startup responses
that waited a second refresh and the periodic backend finalization spikes.
Derive an execution budget from the measured service
costs, the process's allowed CPUs and quota, current refresh intervals and
observed scheduling delay. Include Graphite, decoding, process services
and driver workers in the thread inventory. Reserve CPU headroom for input,
presentation and the foreground application. Do not size each pool as if
it owned the machine. Keep blocking workers separate from frame workers.

| Work class | Service rule |
| --- | --- |
| Control and retirement | Observe invalidations before admitting dependent work. Drain bounded batches of mandatory completions. |
| Input and display | Service ready input promptly and schedule presentations by remaining deadline margin. |
| Interaction | Rotate runnable Wayland clients, scene transactions and policy sources within turn budgets. |
| Preparation | Admit work by latest useful start, estimated cost and output eligibility. Cancel superseded work at safe points. |
| Background | Bound compilation, decoding, maintenance and traces. Defer speculation under pressure and measure starvation. |

Priority cannot bypass protocol order or a security barrier. Bound each
non-preemptible batch by measured cost. Count elapsed time as well as items,
bytes and rights. Rotate equally eligible work, age deferred work, and
report ready-to-service delay and missed turns per source. A blocked source
leaves the runnable set. Define one round as visiting each source runnable
at the start once, subject to its individual credit. Bound the number of
admitted sources. If an urgent deadline interrupts a round, save the next
source and resume there. New arrivals join the next round. Track wall time
as well as rounds so a long handler cannot hide starvation. An urgent task may depend on earlier low-priority
work. Reserve service for that dependency or remove the dependency. Never
wait on background work while holding an interactive lock.

Start with ordinary scheduling. Compare priority hints or placement only
when traces attribute misses to scheduling. Test restricted CPU sets,
heterogeneous cores, foreground game load, sustained thermal pressure and
idle power. Require a reproducible tail-latency benefit without starving
other processes. Avoid privileged scheduling, permanent affinity and
processor-model branches as default policy.

**Gate.** Prove bounded service under simultaneous client, input and worker
load with reduced test limits. Include a deliberately delayed low-priority
dependency. Record the chosen budgets, their units and the overload decision
for each class. Recheck them when [render ownership](../graphics/render-concurrency-and-presentation-pipeline-plan.md)
moves in its Phases 1 through 3.

## Phase 4 — Bound input acquisition without splitting seat policy

After render Phase 3, separate acquisition, interpretation and routing.
The source owns libinput dispatch and destruction of native events. Convert
to owned records with a device generation, monotonic timestamp and sequence.
Keep normalization that depends on layout, pointer position or focus with
the interaction owner. Reconcile physical, virtual and tablet input at
one ordered seat boundary. Never forward raw libinput pointers.

Replace the current drain-to-empty loop with bounded turns. If libinput
already holds events at the turn boundary, arrange another turn without
waiting for new kernel readiness. Start with acquisition on the compositor
reactor. Move the source to its own reactor only if acquisition still misses
the Phase 3 service budget and isolated draining fixes it. Move device open,
pause, resume and close with the context. Keep seat authorization on its
owner. Select one production implementation.

Keep the existing lease timing through the input migration. Preserve
the ordered activity and authorized interaction signals needed to
[measure GPU demand](compositor/display-composition-plan.md#phase-6--raise-gpu-clocks-for-work-that-needs-them)
later. Input acquisition makes no display or power decisions.

Preserve key, modifier, button, gesture, touch, tablet, device and pointer
frame boundaries. Never merge motion across a focus, constraint, layout,
scale, grab or lock change. Preserve raw relative totals and timestamps.
Coalesce visual positions only after processing path-dependent acceleration,
crossings and hit tests. Reserve capacity for transitions. On actual input
loss, cancel affected sequences, reconcile pressed state and reestablish
the device snapshot before new delivery. Invalidate stale device generations
before resuming. Never synthesize activation from an uncertain transition.

**Gate.** Replay high-rate motion interleaved with a click, focus change,
drag, constraint, tablet stroke, device removal, VT switch and lock. Compare
the ordered client observations against an uncoalesced reference. Exercise
overflow and recovery with tiny queues. Verify no stuck input, lost relative
movement in admitted batches, duplicate activation or input to a revoked
surface. Record the acquisition placement decision and its measured cost.

## Phase 5 — Keep the cursor responsive during rendering

Preserve [immediate cursor requests](../../desktop/compositor/Sources/CompositorWaylandRuntime/RenderBridge.swift),
[deferred movement after a flip](../../desktop/compositor/Sources/RenderServerRuntime/Desktop.swift)
and [cursor-only atomic commits](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmOutput.swift).
Move arbitration to the display owner. Send a coherent authorized cursor
state including visibility, image generation, hotspot, exact position,
output transforms, old and new bounds and the seat and lock generations.

When a frame is due for the same vblank, include the newest eligible cursor
in that commit. Otherwise commit the plane alone when free. A pending flip
holds the CRTC. Retain the latest movement and reconsider it at completion.
A cursor-only flip updates cursor timing without acknowledging scene damage,
client presentation or a frame copy. Prevent continuous movement from
starving full frames. Preserve the [composed fallback](compositor/direct-scanout.md#hardware-cursor-plane)
and keep cursor storage reserved through display retirement. Transition
visibility exactly once across outputs, plane fallback, pointer lock,
hiding and session revocation.
Replay [cursor storage and fallback](compositor/compositor-hardware-qualification.md#presentation-failure-cases)
with a delayed renderer. Match the clipped image on mixed-scale outputs
and check cursor-free and cursor-inclusive copies during the handoff.

Under VRR compare immediate cursor motion with folding position-only
changes into an imminent frame. Smithay can skip cursor-only updates
and niri makes this an experiment. Measure [both cadences](../graphics/render-benchmarking.md#compare-display-paths)
before changing policy. Bound any deferral independently of the game.
Preserve immediate service when the game stops, a cursor image changes
or the pointer must hide. Preserve movement for authorized cursor capture.

**Gate.** Hold recording, then GPU completion, with a free hardware plane.
Observe movement independently of scene submission.
Repeat with the interaction actor held after an authorized sample. Commit
only that sample or a newer authorized one. New physical motion still
requires an interaction decision. Repeat with a busy CRTC,
a due full frame and no usable plane. Verify the earliest eligible update,
no duplicate image or spurious feedback, and no extra scene misses. Measure
input to cursor flip separately from visible movement on the
[physical seat](compositor/compositor-hardware-qualification.md). Replay
the [cursor storage and fallback cases](compositor/compositor-hardware-qualification.md#presentation-failure-cases)
with a lock between publication and commit.

## Phase 6 — Prove cancellation, revocation and shutdown

After render Phase 7, repeat the lifecycle tests across all owners. Each
migration implements its own shutdown protocol before use. This phase
verifies their composition.

1. Stop admission for the affected generation. Publish revocation through
   reserved control state and reject stale work at every irreversible step.
2. Stop new use of retiring resources. Cancel disposable preparation, keep
   accepted kernel and GPU obligations and process their terminal outcomes.
3. Drain or explicitly terminate outstanding protocol work. Release native
   state on its owner. Keep the receiver alive until the last producer has
   relinquished its right to publish.
4. Unregister readiness before closing descriptors. Stop owner loops only
   when no retirement can target them. Report an unresponsive owner to the
   supervisor through the existing session lifecycle. A timeout cannot
   authorize resource reuse.

A lock request blocks new unlocked submissions and captures. Resolve any
already accepted flip before acknowledging secure coverage on each active
output. Keep new or recovered outputs blank or secured until covered.
Preserve the locked state across shell failure. Treat inability to establish
secure coverage as failure and never report a successful lock prematurely.

Start [display composition Phase 7](compositor/display-composition-plan.md#phase-7--qualify-the-combined-policy)
here. Interrupt each combination of pending and front planes, GPU reads
and copies during renderer replacement. Verify every plane is replaced
or disabled before secure acknowledgement. Reject old display offers
and power requests while draining uses on their original owners.

**Gate.** Inject each transition before and after reservation, publication,
recording, submit, atomic acceptance and completion. Exercise shutdown under
full queues, device loss with a missing completion, late callbacks, output
replacement, shell restart and simultaneous worker cancellation. Require
bounded control progress, no stale exposure and exact accounting through
final use. Verify owner lifetimes with address and thread sanitizers.

## Phase 7 — Qualify responsiveness under contention

Run the [responsiveness matrix](../graphics/render-benchmarking.md#desktop-responsiveness)
on the integrated desktop. Account for each missed deadline, stalled source,
lost sample, cancelled frame and resource high-water mark. Compare against
the Phase 1 whole-desktop baseline and each migration's immediate baseline.
Keep the scenarios in Collider for repeated qualification after pixel,
client, shell, driver or rendering changes.

Finish display composition Phase 7 here. Repeat the idle-to-drag and
game-with-overlay cases under contention on a second output. Carry all
unobserved hardware cases into physical qualification.

**Gate.** Pass every applicable service, timing, security and lifecycle
assertion. Record physical observations through the [hardware procedure](compositor/compositor-hardware-qualification.md).
Move proven domain, scheduling, channel and shutdown rules into the
[runtime architecture](../architecture/nucleus-runtime-architecture.md), reconcile remaining
plans, mark this plan complete and remove its entries from the active order.
