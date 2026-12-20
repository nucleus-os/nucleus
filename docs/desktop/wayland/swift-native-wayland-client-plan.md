# Swift-native Wayland client plan

Status: active. Phase 1 follows [desktop competitive benchmarking](../desktop-competitive-benchmarking-plan.md). Phase 2 requires the Phase 1 decision below.

## Invariant

If Phase 1 establishes the need for replacement, Nucleus takes ownership
from the connected socket to the typed Swift event handler. The shell and applications use one implementation against
any compositor providing the protocols their features require. Even inside
a single process the two endpoints communicate through standard Wayland.
No shared object graph, private handshake or native proxy ABI crosses that
boundary.

Preserve the [application frame handoffs](../../architecture/nucleus-runtime-architecture.md#application-frame-handoffs)
when replacing libwayland. The [Linux connection migration](../../graphics/render-concurrency-and-presentation-pipeline-plan.md#3b--move-linux-connection-ownership)
establishes independent dispatch on the existing transport first.
A slow or malformed peer cannot block the UI, trap Swift, grow queues without
bound or redirect an event to a different object after ID reuse. Each accepted request has
one position in the stream. Each descriptor, callback and buffer use has
one owner and a defined end, including on disconnect.

Preserve the [presentation contract](../../architecture/nucleus-runtime-architecture.md).
Nucleus chooses DMA-BUF formats and modifiers, commits the frame and
tracks explicit synchronization. Keep Vulkan Wayland WSI out of this path.
A library requiring a real libwayland display or surface cannot borrow a
Nucleus object. Keep foreign clients independent through the socket.

## Boundaries

- **WaylandWire** implements checked host-endian framing and argument
  codecs for both directions. Share the audited Linux stream and
  ancillary-data operations below client and server policy. Keep system
  calls outside the pure codec and C confined to unavailable system macros.
- **SwiftWaylandGen** derives both endpoints from the same vendored XML.
  Share value types and message layouts. Each endpoint owns its direction,
  version checks, object semantics, scheduling and failure policy.
- **WaylandClient** owns connection setup, bounded transport, ID tables,
  typed handles, registry mechanics and synchronization barriers.
  **WaylandClientDispatch** depends on this runtime and supplies generated
  request writers and event handlers. Inject core bindings at construction
  so the runtime never imports generated dispatch or server modules.
- **NucleusWindowClientWayland** and its input, pasteboard and presentation
  consumers own desktop policy. The connection owner delivers typed
  input and policy updates to the UI actor and timing and release messages
  to the render scheduler and GPU owner respectively. Keep transport
  internals package-scoped and out of SDK interfaces.

Keep one production path. Exercise lower layers in isolated tests until
the switch. Retain independent peers as permanent test dependencies.

## Phase 1 — Establish independent observations

Reconcile this plan with the completed [Swift Wayland architecture](swift-wayland-architecture.md)
and the actual Collider graph. Inventory every client, generated C import,
native handle escape, socket source, roundtrip and reactor caller, including
fixtures and SDK consumers. Record required and optional globals per role,
versions actually used, startup ordering and behavior on global removal.

Build a scripted compositor peer independent of production codecs and
generation. Send hand-built events and inspect requests, ancillary data
and EOF with finite pump bounds. Also drive the same semantic scenarios
through independent libwayland fixtures. Preserve the old client's observed
traces and benchmark executable as test artifacts. Compare ID relationships,
serials and ordering without assuming particular timestamps or FD numbers.

Measure startup to first frame, request/event throughput, actor turn p99,
input-to-presentation latency, frame deadlines, CPU, allocations, queued
bytes, live objects, descriptors and peak memory. Use the [benchmark
method](../../graphics/render-benchmarking.md) on fixed hardware, build mode, refresh
rates and workloads. Include idle, bursts, output churn and a stalled peer.
Freeze the one-sided 95th percentile of same-build differences per metric
from at least ten matched pairs. Resolve unstable measurements first.

**Gate.** Collider reproduces the baseline against the qualified server
and independent peers. Every known divergence has a minimal case, expected
outcome and owning phase. Record finite queue limits and turn budgets from
normal bursts and stress measurements before enforcing them.

### Replacement decision

Use the competitive results to select workloads for investigation.
Reproduce the affected workload on the same compositor with both Nucleus
and an independent control client. Hold application work, presentation
mode and GPU load constant. Isolate the binding cost in the Nucleus
client before attributing a difference to its implementation.

Compare against the qualified libwayland client with the same reactor
ownership, frame scheduling and application code. Name a measured failure
or missing required capability attributable to the binding itself. Test
whether correcting the adapter or generated bindings resolves it. Record
the minimal case, impact, independent compositor coverage and ongoing
maintenance obligations. Freeze a success criterion before implementation.
For a performance claim require a gain larger than same-build noise. For
a semantic claim require a failing behavior that the current binding cannot
support and an independent test that demonstrates the required behavior.

If the existing client meets the contract, retain it as the sole production
path. Publish the evidence and explicit reopening condition, mark this plan
deferred and move it out of active execution. Otherwise proceed in order.
Keep the Phase 6 compatibility and regression requirements in either
replacement case.

## Phase 2 — Complete the shared wire and transport layers

Extend the server codec to encode requests and decode events. Preserve
its framing limits, checked arithmetic, padding, nullability, string,
array and fixed-point rules. Represent descriptor positions separately
from bytes. Generate dynamic registry binds and typed and dynamic new IDs
from the same schemas. Validate a whole message before publishing effects.

Share nonblocking Unix stream operations with the server. Keep bytes and
SCM_RIGHTS in independent ordered queues. Consume exactly the descriptors
required by the next complete message. Allow early rights and fragmented
bytes. Receive close-on-exec, reject truncated control data and close all
received rights on failure. Own outgoing rights through the first successful
send carrying them. Retry interruptions and would-block without loss or
duplication. A short successful send transfers those rights exactly once.

**Gate.** Independent vectors cover every signature, split point, coalesced
frames, early and missing rights, partial writes, invalid sizes, malformed
arguments, overflow and EOF with residual data. Fuzz both directions with
bounded memory and check descriptor counts after each case. Rerun server
transport, isolation and performance gates affected by extraction.

## Phase 3 — Own connection and object lifetime

Implement named, absolute, default and inherited sockets, including
WAYLAND_DISPLAY, XDG_RUNTIME_DIR, WAYLAND_SOCKET and explicit FD adoption.
Specify precedence and ownership on every failure. Consume inherited
state once, prevent descriptor inheritance and handle connection progress
through readiness. Preserve peer-shared descriptor flags where required.

Start with display ID 1. Separate client IDs below 0xff000000 from
server-created IDs. Bound storage independently of peer-supplied indices.
Give each allocation a connection identity and generation. Validate
interface, version, liveness and connection on every reference. Reserve
request bytes, rights and constructor state together before exposing a
new handle. Roll back failed reservations without creating holes on the wire.

Distinguish local listener retirement, protocol destruction and ID reuse.
Retain enough schema to consume late events for retired objects, close
their rights and account for children they introduce. Recycle client IDs
only after delete_id. Handle server ID replacement without waiting for
delete_id. Capture resolved identities before deferred delivery. A queued
event can never resolve through a recycled numeric ID.

Install event-created children before subsequent events can address them.
Define exactly when handlers may issue requests, retire themselves or
close the connection. Never retain a mutable table borrow across a callback.
Record the first terminal error with available interface, object, opcode
and protocol details. Stop new work, complete pending waits once and
release all state even when teardown begins inside dispatch.

**Gate.** Script stale and cross-connection handles, duplicate constructors,
invalid releases, ID exhaustion, queued events across reuse, discarded
children with rights, callback destruction, reentrant close and disconnect
at each reservation and delivery boundary. Check order, bounded storage,
single completion and return to baseline.

## Phase 4 — Generate typed requests and events

Generate connection-owner dispatch with typed handlers, constructor
results, nullable references, owned retained arguments and explicit
descriptor transfer. Bind handler state before delivery. Preserve unknown
extensible enum values and flag bits. Enforce message direction, opcode,
since-version, destructor and child-version rules at the typed boundary.
Reject malformed events before invoking application code.

Bind each global at the minimum of advertised, generated and implemented
versions. Apply feature minima separately. Track registry names per
connection, handle removal and reannouncement, and retire bound objects
according to their protocol. A missing optional feature disables only
that feature. Report missing required capabilities precisely.

**Gate.** Reproduce generated roots with Collider. Against the scripted
peer and both distribution and pinned libwayland servers, cover version
boundaries, registry churn, initial event bursts, sync completion,
protocol errors and constructor/destructor ordering. Demonstrate a core
version above the host library ceiling with a capable peer and exercise
the older negotiated path with an older peer.

## Phase 5 — Integrate the reactor and switch all consumers

Repeat the [Linux transaction and stall checks](../../graphics/application-render-qualification.md#linux-connection-and-transactions)
against both transports with the same scripted peer. Compare observable
order and outcomes across the change in read mechanics.

Preserve the [ordered startup barriers](../../architecture/nucleus-runtime-architecture.md#presentation-clocks)
and explicit readiness conditions for dependent binds. Keep cancellation
and the shared deadline when removing libwayland prepared reads.
Service pending events before sleeping, request writable readiness only
while output needs it and reschedule buffered work when a turn exhausts
its budget. Bound bytes, messages, rights, objects and callback work.
Reserve a complete logical submission before exposing any part that
requires atomic admission. On exhaustion apply backpressure or fail the
connection explicitly. Never silently drop an accepted request.

Apply the [application frame handoffs](../../architecture/nucleus-runtime-architecture.md#application-frame-handoffs)
to UI, timing and release delivery. Verify that a full UI queue still
allows protocol retirement and that no later event crosses an earlier
configure, input or object-lifetime barrier.

Switch LinuxHost and the shell frame loop together. Preserve one
ordered stream for UI and render requests. Reject superseded submissions
before encoding. Keep proxies and mutable protocol state on the connection
owner. Deliver owned values bearing connection and surface generations.
Withhold UI work for 500 ms during an active animation. Require frame
callbacks, feedback and retirement to progress for configured surfaces
and reject stale work after a resize, hide or disconnect. Keep input,
timers, transfers, GPU release waits and frame deadlines progressing under
continuous traffic. Preserve configure/ack ordering, surface roles,
fractional scale, damage, feedback and synchronized subsurface commits.
Keep frame callbacks, presentation feedback and buffer release distinct.
Disconnect cancels protocol waits without authorizing premature GPU reuse.
Preserve the [surface transaction rules](../../architecture/nucleus-runtime-architecture.md#presentation-clocks).
Observe configure authority before UI delivery, including across serial
reuse. Exercise replacement between recording and owner admission, check
that it emits no requests, and deliver old feedback and release in both
orders while a replacement surface is live.

Migrate every consumer from Phase 1, including window-client conformance,
session tools and the release fixture. Preserve the fixture's typed sync
barrier and terminal result. Remove remaining proxy escapes.

Remove client C targets, listener mirrors, scanner output, marshaling
bridges, library version clamps and obsolete tests as their behavioral
coverage moves. Update Collider generation, framework dependencies, Linux
build inputs, SDK packaging and CI together. Isolate scanner, headers and
libraries needed by independent fixtures in test tasks.

**Gate.** Run generation checks, affected server and client suites,
window-client conformance, Linux host, shell, session and SDK interface
and consumer checks. Inspect production dependency graphs, linked symbols
and packaged artifacts for direct libwayland dependencies and leaked native
types. Distinguish third-party driver dependencies. Exercise simultaneous
read/write readiness, stalled startup, hangup with final events, saturated
queues and disconnect with transfers and frames in flight.

## Phase 6 — Qualify both endpoints independently

Keep all four combinations in Collider. Use distribution and pinned
libwayland for reference endpoints. Run independent processes across
real sockets as well as deterministic socketpair cases.

| Client | Server | Evidence |
| --- | --- | --- |
| Swift | Swift | Full desktop, shell and application behavior |
| Swift | libwayland | Request validity and client handling of independent events |
| libwayland | Swift | Server compatibility after shared-layer changes |
| libwayland | libwayland | Independent control for the same reference scenarios |

Exercise standalone applications under Mutter, KWin and Weston. Record
versions, globals and negotiated capabilities. Run every supported case
and verify explicit capability failure where a prerequisite is absent.
Require successful presentation on an independent capable compositor.
Keep privileged shell scenarios on Nucleus.

Cover first frame, resize, fullscreen, mixed scales, output removal,
keyboard, pointer, touch, IME, clipboard, drag and drop, cursor changes,
external images, lock/unlock, suspend/resume and compositor loss. Check
pixels, event order, release timing and cleanup. Repeat under a flooding
peer, blocked writes and repeated connection churn. Require progress for
other reactor sources, bounded queues and no leaked rights or callbacks.

Repeat the [desktop contention cases](../../graphics/render-benchmarking.md#desktop-responsiveness)
that exercise the connection owner. Compare UI stalls, withheld frame
callbacks on one surface and GPU releases on another. Verify that a
connection restart cannot deliver a prior generation's events.

**Gate.** Demonstrate the specific benefit recorded in Phase 1 with
independent peers. Repeat Phase 1 with at least ten matched candidate pairs.
Require median regressions within the frozen noise allowances and no
additional missed deadlines under matched load. Publish raw samples and
explain all trace differences. Retain independent regression cases.
Move durable contracts and limits into the architecture and benchmarking
documents, reconcile the [Linux application host plan](../../platforms/linux/linux-app-host-plan.md)
and later phases with the qualified stack, mark this plan complete and
remove it from the [execution order](../../README.md).
