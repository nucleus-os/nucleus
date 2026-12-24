# Desktop concurrency and scheduling

Status: active. The [ownership audit](../architecture/system-architecture-qualification.md#post-split-sdk-audit) is complete.
Phases 1 through 6 and [client isolation](../graphics/render-benchmarking.md#client-isolation-and-frame-timing)
are complete. Phase 7 is next. Preserve the [baseline](desktop-handoff-qualification.md)
and extend the handoff checks with each migration.
The [execution order](../README.md#compositor-responsiveness-and-display-correctness)
interleaves this plan with rendering. Each migration updates its
[memory safety contract](../architecture/nucleus-runtime-architecture.md#memory-safety-at-external-boundaries)
and regression coverage before use.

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
For [hardware planes](../graphics/rendering-pipeline-plan.md#phase-11--assign-visible-content-to-hardware-planes) the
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

Apply these rules to the [application frame handoffs](../architecture/nucleus-runtime-architecture.md#application-frame-handoffs).
The [application qualification](../graphics/application-render-qualification.md)
checks both Linux hosts as each route moves. Server isolation alone
does not establish client independence in loopback fixtures.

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

**Complete for the current owners.** The [service budgets](desktop-handoff-qualification.md#service-budgets)
account for allowed CPUs, quota, other workers, the shortest refresh
and time to the next tick. Interrupted client rounds resume at the
unserved tail. New arrivals and continuations wait for the next round.
The fixed presentation clock distinguishes admission of fresh damage
from the wake lead for pending work.

**Gate evidence.** A delayed SHM job with two workers and one request
per turn allowed another client's presentation and preserved the first
client's dependency order. The [contention replay](../graphics/render-benchmarking.md#desktop-scheduling)
completed 250 loaded cycles on three logical CPUs. The observed executor
tail does not justify privileged scheduling or pinning. Keep the shared
animation timeline ordered until immutable revisions permit independent
output preparation. Recheck service delays, missed turns, preparation
cost and worker inventory as [rendering](../graphics/rendering-pipeline-plan.md)
moves preparation and scheduling. Preserve per-source aging and cancellation
at safe boundaries when adding queues. Include game load, heterogeneous
cores, thermal pressure and idle power in Phase 7.

## Phase 4 — Bound input acquisition without splitting seat policy

With rendering on its own owner, separate acquisition, interpretation and routing.
The source owns libinput dispatch and destruction of native events. Convert
to owned records with a device generation, monotonic timestamp and sequence.
Keep normalization that depends on layout, pointer position or focus with
the interaction owner. Reconcile physical, virtual and tablet input at
one ordered seat boundary. Never forward raw libinput pointers.

Replace the drain-to-empty loop with bounded turns. If libinput
already holds events at the turn boundary, arrange another turn without
waiting for new kernel readiness. Start with acquisition on the compositor
reactor. Move the source to its own reactor only if acquisition still misses
the Phase 3 service budget and isolated draining fixes it. Move device open,
pause, resume and close with the context. Keep seat authorization on its
owner. Select one production implementation.

Input acquisition makes no display or power decisions.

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

**Complete.** The input source owns the libinput context, its dispatch
and every native event. It acquires owned records with a sequence, a
monotonic timestamp and a device number it never reuses, into a bounded
queue that holds places for transitions, and stops when the next event does
not fit, leaving it to libinput. The main actor serves a bounded number of
records each reactor turn, before client requests, and takes the next turn
at once while input waits. Interpretation reads the pointer, output scale
and touch and tablet extents when it serves a record. The seat's input
boundary, which virtual keyboards and pointers share, passes only a key's or
button's first press and last release, releases what a removed device
alone held and forgets libinput's devices when the session pauses. Nothing
is coalesced. Acquisition stays on the compositor reactor.

**Gate evidence.** A uinput pointer on the test seat sent 120 motions with
a click inside through a queue of four records served two a turn. The client
received every motion a pixel apart and the click where the motion left the
pointer. Unit tests cover the reserve, seat transitions across physical and
virtual devices, release on removal and stale records across a pause.
[Input acquisition](desktop-handoff-qualification.md#input-acquisition)
records the checks, the placement decision and the open evidence: a VT
switch, a uinput tablet stroke and removal on the test seat, and the cost
on the physical display.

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

**Achieved.** The desktop decides the pointer and
[authorizes each output's cursor](../../desktop/compositor/Sources/CompositorServer/DisplayPlanes.swift);
the main thread is the interaction actor. The display
[arbitrates the plane](../../desktop/compositor/Sources/CompositorRendererLinux/PlaneCursor.swift)
on its own thread and shows nothing the desktop did not authorize. It
commits a frame once the frame's fence signaled and the CRTC is free, and
waits for both itself, so a frame the GPU still draws holds back no cursor
commit. A frame committed for a vblank carries the newest authorized
cursor unless its image holds one. Otherwise the plane commits alone at
the next vblank's commit deadline, once for each vblank with the newest
position, and a pending flip holds it until the flip lands. At variable
refresh it commits a refresh after the last flip or at once. Only a frame
asked for with the cursor holds a commit that would otherwise go at once,
for at most a refresh. A refused image goes to composition and never
returns to the plane. A cursor-only flip acknowledges nothing else. Locking
and unlocking authorize the cursor anew on every output.

A cursor-only flip moves the output's vblank grid where the driver times it
at a vblank. NVIDIA's completes such a commit as soon as it takes it, so
[the display](../../desktop/compositor/Sources/CompositorRendererLinux/VblankPhase.swift)
recognizes the driver by a flip no vblank explains, aims later commits by
the grid of the last frame, and reports an estimate.

**Decision.** Immediate motion at variable refresh. The comparison folded a
move into a frame the desktop expected within a refresh. With the fold and
without it, games drawing steadily, irregularly and with pauses kept the
same pace and the pointer the same delay: the plane's deadline comes before
the game commits its next frame, so there was no frame to wait for. The
fold is deleted.

**Gate evidence.** On the test seat's virtual displays, with the renderer
thread stopped and the panels' next frames waiting for it, each of five
pointer moves flipped the cursor plane alone once. With the desktop
stopped after a move, the plane showed at most that move, and the motion
during the stop showed once the desktop went on. The GPU lane held the
renderer, and separately the fence of a drawn frame, while each authorized
move flipped the plane once. The newest position committed without a
duplicate once the frame went on, and a lock during the hold hid the
cursor. Unit tests cover the commit deadline, a late wake, the newest
cursor in a frame, refusal, a frame asked for with the cursor and the
estimated grid. They lock the session while a client's cursor waits behind
a flip, for its deadline, for a composed frame and while a frame is drawn.
The last case first showed the client's cursor after the lock.

On the [physical seat](compositor/compositor-hardware-qualification.md#cursor-motion-on-2026-12-21)
the plane showed a new position at every refresh over idle content,
continuous composition, a loaded GPU and a recording, with no missed frame.

## Phase 6 — Prove cancellation, revocation and shutdown

Repeat the lifecycle tests across all owners. Each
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

Qualify hardware planes, capture and recovery together here. Interrupt
promotion, rejection, capture and recovery at each irreversible step with
full queues. Interrupt each combination of pending and front planes, GPU
reads and copies during renderer replacement. Verify every plane is replaced
or disabled before secure acknowledgement. Reject old display offers
and power requests while draining uses on their original owners.

**Gate.** Inject each transition before and after reservation, publication,
recording, submit, atomic acceptance and completion. Exercise shutdown under
full queues, device loss with a missing completion, late callbacks, output
replacement, shell restart and simultaneous worker cancellation. Require
bounded control progress, no stale exposure and exact accounting through
final use. Verify owner lifetimes with address and thread sanitizers.

**Complete.** Each owner's shutdown protocol held in combination, but for
three faults that the phase found and fixed:

- A frame copy asked for under a lock could be served from a scene drawn
  before it. Each copy now names the lock it was asked for under, and no
  earlier scene serves it.
- The lock did not outlive its processes. A shell replaced while the session
  was locked never became ready, and a replaced compositor started unlocked.
  The supervisor now carries the lock to the replacement, which starts with
  its displays blank, and its shell takes the lock over before it is ready.
- Quitting while a renderer or display thread hung left a session that never
  ended. The compositor now waits two seconds for its owners as it ends, then
  exits without them, and the supervisor ends the session.

[Combined lifecycle](desktop-handoff-qualification.md#combined-lifecycle)
records the checks and what they leave open.

## Phase 7 — Qualify responsiveness under contention

Run the [responsiveness matrix](../graphics/render-benchmarking.md#desktop-responsiveness)
on the integrated desktop. Account for each missed deadline, stalled source,
lost sample, cancelled frame and resource high-water mark. Compare against
the Phase 1 whole-desktop baseline and each migration's immediate baseline.
Keep the scenarios in Collider for repeated qualification after pixel,
client, shell, driver or rendering changes.

Run the [hardware matrix](compositor/compositor-hardware-qualification.md#display-composition-scenarios)
with independent clients and the shell. Show an overlay over a game while
capturing a second output, then move the cursor, lock the session and
replace the render device. Account for every visible change, omitted draw,
rejected offer and final release. Repeat the idle-to-drag and
game-with-overlay cases under contention on a second output. Carry all
unobserved hardware cases into physical qualification.

**Gate.** Pass every applicable service, timing, security and lifecycle
assertion. Record physical observations through the [hardware procedure](compositor/compositor-hardware-qualification.md).
Move proven domain, scheduling, channel and shutdown rules into the
[runtime architecture](../architecture/nucleus-runtime-architecture.md), reconcile remaining
plans, mark this plan complete and remove its entries from the active order.
