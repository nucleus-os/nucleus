# Swift-native Wayland server plan

Status: active. Phases 1–3 passed. Phase 4 is underway. [System architecture](nucleus-system-architecture-plan.md) follows Phase 7.

## Invariant

Nucleus owns the Wayland server from the listening socket to the typed Swift
handler. A client can lose its connection. It cannot make malformed bytes
trap Swift, make the compositor touch a faulting client mapping, hold the
main actor waiting for I/O, or consume another client's share of server work
and storage. Every accepted request has one ordered outcome. Every acquired
descriptor, resource and buffer use has one owner and a finite lifetime.

Keep the compositor's protocol policy and resource graph on the main actor.
Keep libwayland-client and its native proxies throughout server qualification.
They provide an independent client for the new server. The shell and Linux
applications already allocate and commit their own DMA-BUF buffers with
explicit synchronization. Vulkan Wayland WSI plays no part in that path.
Other processes see the compositor through the socket. The server exports
no C ABI. There is one production server throughout the work.

Measure success by observable protocol behavior, isolation under load and
frame delivery. Removing generated C and the distribution's server version
ceiling follows from owning dispatch. An XML update supplies message layouts.
Advertising a new version still requires implemented and tested semantics.

## Boundaries

- **WaylandWire** owns host-endian framing, checked argument decoding and
  event encoding. Keep object tables and dispatch policy outside the codec.
  Pure Swift, no actor, system calls or unsafe operations.
  Borrow input with nonescapable spans. Own retained values. Use typed errors
  for malformed input and distinguish an incomplete stream from a bad frame.
- **WaylandServer** owns the display, connections, scheduling, typed resource
  state, global visibility, core services and SHM backing. Keep Linux calls
  and their unsafe memory access in audited adapters. Use a small C target
  only for unavailable system macros such as ancillary-data traversal.
- **WaylandServerDispatch** binds a conforming owner and typed handler at
  creation. Generate opcode switches, argument schemas and event writers
  from the same XML. Keep protocol-specific behavior in handlers. Keep the
  dependency graph acyclic by registering generated core handlers through
  the same typed runtime interface as compositor globals.
- **NucleusCompositorWaylandRuntime** owns desktop policy, including output
  retirement, security contexts and the timing of surface updates. The host
  reactor watches a single pollable server descriptor. Only owned data and
  completion identities cross to I/O workers.

Current contracts live in [Swift Wayland architecture](swift-wayland-architecture.md)
and [runtime architecture](nucleus-runtime-architecture.md). Use the vendored
[core XML](../swift-wayland/Protocols/wayland/wayland.xml), extension XML and
[wire specification](https://wayland.freedesktop.org/docs/book/Protocol.html)
for protocol semantics. Use the distribution library and Collider's
[pinned release](../collider/internal/wayland/current.go) for interoperability.
The 1.26 reference paths are `src/connection.c`, `wayland-server.c`,
`wayland-util.c` and `wayland-shm.c` in the
[upstream source](https://gitlab.freedesktop.org/wayland/wayland/-/tree/1.26.0/src).
Record intentional differences beside their executable cases.

## Phase 1 — Establish the independent baseline and fix current defects

Use the [independent peer](../compositor/compositor-core/Tests/Support/WaylandTestSupport/WaylandWirePeer.swift) and the [benchmark driver](render-benchmarking.md#wayland-protocol-measurements).
The peer drives both socketpairs and the separate KMS session. Its byte
builder and event parser stay independent of production dispatch. Bound every
pump. Compare variable serials and timestamps by their relationships.

1. All 23 excluded fixtures now have running coverage. Collider includes
   the entire runtime suite in both the host and pinned libwayland lanes.
   The table maps the removed fixtures to their replacements in
   [the runtime tests](../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests).

   | Former fixtures | Running coverage |
   | --- | --- |
   | Core, Router | `WaylandConnectionTests.swift` and the production registry contract |
   | Surface, SurfaceAux, Subsurface, Buffer, Presentation | Commit, viewport, stacking, release and feedback cases in `WaylandProtocolConformanceTests.swift` |
   | Dmabuf, Syncobj, Screencopy, SessionLock | Import, timeline, copy and lock cases in the same suite. The timeline test uses DMA-BUF because explicit sync on SHM is invalid. |
   | Seat, PointerConstraints, RelativePointer, IdleEffects | `WaylandInputProtocolTests.swift` and the blur commit tests |
   | XdgShell, LayerShell, ShellAux | `WaylandShellProtocolTests.swift`. A mapped parent requires an acknowledged configure and a committed buffer. |
   | DataDevice, Gamma | Drag negotiation, selection transfer in `WaylandRuntimeReleaseTests.swift` and ramp application in `GammaControlTests.swift` |
   | Xwayland Atoms, Properties, XSettings | `XwaylandPropertyTests.swift` and `XwaylandSettingsTests.swift` |

2. The connection suite preserves fragmented requests, callback reuse,
   client isolation across 16 invalid requests, early descriptor delivery
   and closure of unused rights at EOF or protocol error. The compositor
   suite covers nullable state, output withdrawal, SHM and teardown. With
   libwayland 1.26, EOF after any of the eleven incomplete prefixes of a sync
   request leaves the connection open. Remove the known issue in Phase 6
   and require closure.
3. Each new connection receives a process-unique monotonic identity.
   Sandbox cleanup follows resource teardown. Keep automatic acceptance,
   PID lookup, managed clients, Xwayland and client-keyed caches in the
   lifetime audit. Popup stacks now retain the connection identity through
   teardown. Both XDG and layer parents lost that identity on abrupt
   disconnect and leaked an empty stack per client.
4. The 32 KiB queue carries the tested 24 KiB burst and isolates a permanently
   blocked peer. The libwayland message ceiling remains 4,096 bytes.
5. Output withdrawal preserves existing resources and permits inert late
   binds from previously eligible clients. Retirement follows their last
   disconnect. The exhaustion case bounds history at 256 registrations per
   client. Phase 4 narrows retention to individual registries.
6. A composed frame now reports every client surface in its plan for
   presentation feedback. The GPU wait list omitted SHM. The KMS regression
   requires feedback on every commit and checks alternating colors through
   screencopy. The offscreen client checks the presentation clock at 1.5×.

The [protocol reference](render-benchmarking.md#protocol-reference) fixes
the seven optimized workloads and their paired allowances. The executable,
64 dependency trees and inputs are retained on the measurement host. The
[session reference](render-benchmarking.md#wayland-session-delivery) uses
a separate foreground peer. Preserve the workload and timing boundaries.

### Initial budgets for qualification

Apply these starting limits in Phases 4 and 5. A client must satisfy both
columns. Charge allocated capacity, including retired resources. Revisit
with the client matrix and stress results before cutover.

| Account | One connection | Display |
| --- | ---: | ---: |
| Connections | — | 256 |
| Security listeners | 8 | 64 |
| Buffered wire bytes per direction | 32 KiB | 4 MiB |
| Reserved terminal error bytes | 256 | 65,536 |
| Received and queued rights combined | 64 | 512 |
| Object slots, including tombstones | 16,384 | 262,144 |
| Registries | 64 | 1,024 |
| Retained registry and global pairs | 4,096 | 65,536 |
| Pending callbacks | 2,048 | 32,768 |
| Presentation feedback | 2,048 | 32,768 |
| Configure records | 1,024 | 16,384 |
| Region fragments | 16,384 | 262,144 |
| Retained commits | 256 | 4,096 |
| Selection transfers | 64 | 512 |
| Shared protocol payload bytes | 16 MiB | 256 MiB |
| Logical pool bytes | 512 MiB | 2 GiB |
| Snapshot bytes, including pending transfers | 256 MiB | 1 GiB |
| SHM operations from admission through completion delivery | 8 | 64 |

The 24 KiB reply burst needs the 32 KiB queue. Sixteen simultaneous
registries and 32 live regions are measured lower bounds. The connection,
slot and listener ceilings leave room for desktop applications beyond the
test clients. The pool and snapshot budgets accommodate three 7680 × 4320
four-byte images in one pool and two concurrent snapshots. Eight outstanding
operations match the existing per-client capture ceiling. Count descriptors
held in pools, jobs, listeners and other protocol resources against a separate
process-wide descriptor budget. Reserve at least 256 slots below the soft
file limit for non-Wayland work and track actual process usage. Reduce
admission when the available descriptor budget is smaller.

Start each turn with at most 128 requests, 16 KiB in each direction and
32 rights. Yield after 500 µs even if credit remains. Check time between
requests and fan-out batches. Bound accepts to 16 across all listeners per
round. This admits the 65-request region workload in one unloaded turn and
splits a 1,024-request burst across at least eight turns. Exercise the
boundary on both sides of every cap with reduced budgets in tests.

**Gate passed.** Host and pinned runtime suites passed the restored
cases and the abrupt popup disconnect regression. The eleven partial
EOF cases retain the explicit Phase 6 expectation. The independent
peer checked 860,160 timed exchanges. Three idle and three loaded KMS
sessions delivered 3,000 measured updates with no missed deadlines.
These are reference measurements. Worker stalls, aggregate exhaustion
and the external application matrix remain qualification gates.

## Phase 2 — Implement the checked wire codec

Add `WaylandWire` and its tests to Collider. Buffer arbitrary byte fragments,
including unaligned tails. Read a complete eight-byte header before trusting
its size. Require a nonzero sender, a word-aligned size from 8 through 4,096
bytes and a complete frame before consuming it. Enforce the same ceiling
when writing. This compatibility limit comes from `WL_MAX_MESSAGE_SIZE`.
The header's 16-bit size field alone permits larger values.

Check arithmetic before indexing, padding, allocation or narrowing. Decode
signed and unsigned words, fixed-point bit patterns, object and new IDs,
strings, arrays and ordered descriptor positions. Validate UTF-8, terminators,
XML nullability and padded extents. Ignore padding contents and initialize
outbound padding. Distinguish null from an empty string. Decode the dynamic
interface, version and ID of `wl_registry.bind`. Require exact payload
consumption. Validate the whole request before publishing any effect.
Reserve space for the complete event and descriptor batch before encoding.

Drive each distinct signature in both directions with independently produced
vectors and libwayland peers where the interface exists. Include every split
point, concatenation, EOF at every prefix, oversized lengths, invalid strings,
unknown opcodes and nonzero padding. Generate coverage from the XML inventory.
Keep raw malformed vectors outside the production writer.

**Gate passed.** All 105 distinct XML layouts round-tripped through the
independent vectors and libwayland echo peer in the host and pinned lanes.
The AddressSanitizer suite passed every split point, malformed vectors,
per-byte mutations and 2,048 seeded streams. The codec built under strict
memory safety with no unsafe operations. Unknown opcodes have no schema.
An interior NUL or malformed UTF-8 is rejected even when a C string
consumer would accept a prefix or uninterpreted bytes.

## Phase 3 — Close the typed boundary and define resource lifetime

The compositor, loopback fixtures and ownership tests use typed server
operations. Only the runtime and generated dispatch import `WaylandServerC`
in Swift. The independent C echo peer links libwayland for interoperability.
The obsolete import-only suite is gone. Synthetic input and generated
destructors call `request.destroy()`. Socket adoption consumes the descriptor
on every outcome. The lifecycle suite covers display teardown with a live
managed client, destruction at every installation callback and stale handles
across ID reuse. The dispatch tests send actual requests over socketpairs.

Each request snapshots its client's identity and its target's ID and version.
A borrowed object observes the original resource through a checked handle.
All copies of a new ID share a single claim, even after failed construction.
Generated requests that create a child and destroy their target use the same
checked destruction path when the handler has already destroyed the target.

The Swift object table reserves dense client IDs starting at 1 and server IDs
starting at `0xff000000`. A rejected reservation leaves charged storage without
advancing the client namespace. A live slot owns the binding. Handles observe
one creation and cannot revive across reuse. Retirement invalidates lookup
before cleanup and queues `delete_id` only for live connections' client IDs.
Disconnect stops dispatch immediately. After the outermost callback returns,
teardown visits client then server IDs in ascending order without sending.

**Gate passed.** The lifecycle and AddressSanitizer suites exercised stale
handles, cyclic peers, nested destruction, rejected construction, disconnect
inside dispatch and descriptor release. Socketpair tests exercised handler
destruction and immutable request identity. Host and pinned compositor tests
passed, including split Xwayland display readiness. The Swift tables run
independently until Phase 4 attaches the transport. Production dispatch
continues through libwayland until Phase 6.

## Phase 4 — Prove bounded transport, scheduling and registry behavior

The Swift display core serves typed socketpair fixtures. The desktop keeps
its existing display until Phase 6. The core handles sync, registries and
`wl_fixes` v2 independently of the host library's version. Release and
AddressSanitizer tests cover competing listeners, peer credentials, partial
reads and writes, control truncation, delayed binds across multiple registries,
a stalled reader, aggregate exhaustion and a healthy peer making progress.
One epoll descriptor covers socket readiness and eventfd continuation.
A round starts with a 2 ms budget. Each source gets at most one turn.
Initial announcements advance in groups of 16. Teardown invalidates handles
immediately and visits up to 32 slots per connection for up to four retiring
connections per round. Capacity stays charged until cleanup finishes.

The desktop suites also exercise configure acknowledgements across serial
wrap, layer remap and exact region coverage up to 256 fragments per region.
The limit is provisional. A rejected edit preserves the old region. The
render-model suite compares 300 edits against independent pixel coverage.

**Remaining gate.** Complete retained-state and cross-client presentation
tests, descriptor reuse and exhaustion, revocable security listeners,
bounded live fan-out and Tracy observations. Qualify the provisional limits
against real workloads before the switch. Verify every requirement below
against the integrated implementation again in Phase 6.

### Admission and scheduling

Own named and automatic display sockets, runtime directory validation,
exclusive lock files, stale socket recovery and cleanup of owned paths only.
Preserve peer credentials, serial wrap behavior, managed socket lifetimes,
security listeners and adopted Xwayland sockets. Test two competing displays,
failed setup, restart, descriptor reuse and a closed security listener whose
accepted clients remain alive.

Use nonblocking sockets and level-triggered epoll behind the existing reactor
boundary. Associate readiness with connection identity so stale events cannot
target reused descriptors. Bound accepts across all listeners, including
`SecurityContextManager.acceptPendingClients`. Rotate runnable clients once
per round. Charge bytes, messages, descriptor operations and elapsed work.
Bound the work inside a single request too. Split large fan-out into ordered
batches. Preserve per-client event order across batches.

Maintain a userspace ready queue. If a turn ends with dispatchable bytes still
in memory, signal the aggregate descriptor through eventfd for the next turn.
Arm write interest only while blocked. Incomplete frames wait for input.
Worker completions use the same wakeup path. Test a single write containing
several turns of requests with no subsequent kernel read readiness.

Keep transport and server object mutation on the compositor actor. Give
each poll turn a finite service budget even when every client is readable.
Record readiness, service start, runnable work left at yield and the reason
a source waits. Distinguish a client blocked on acquire or storage from
one waiting for CPU service. Preserve the same observations for the later
[desktop baseline](render-benchmarking.md#desktop-responsiveness).

### Descriptor and error ownership

Use `recvmsg` for every socket read with close-on-exec reception. Keep byte
and SCM_RIGHTS order independently. A descriptor can accompany an earlier
byte than its argument. Consume exactly the signature's descriptor count
in order. Reject a complete message missing required descriptors. Keep
ahead-of-message descriptors within budget. On malformed ancillary data,
control truncation, EOF or failure, close every delivered descriptor still
owned. Make transfer to handlers consuming and move-only.

Queue owned outbound descriptors with their bytes. Use `sendmsg` without
SIGPIPE. Retry interruption within budget. On would-block retain the batch.
After any positive send retire the attached rights exactly once, even when
bytes remain. Never send descriptors with zero bytes. Preserve the order of
partially sent frames. Flush before sleeping, including events produced
outside request dispatch. Never coalesce protocol events in transport.

On first fatal error freeze dispatch and event production. If safe, append
one error in stream order using reserved capacity. Make one bounded
nonblocking flush attempt, then close even if the peer never reads. Never
splice an error into a partial frame. Reclaim queued rights and cancel work
on every exit, including failure while reporting an error.

### Limits

Charge before accepting work. Set per-connection and aggregate caps on
connections, listeners, bytes in both directions, rights, table capacity,
registry records, pending callbacks, pool bytes, snapshots, jobs and
retained completions. Account for resources after protocol destruction until
their last use ends. Reserve process capacity for the reactor, renderer,
input and error handling. Refuse admission at the aggregate limit. Reject
an over-budget operation at its origin without evicting unrelated clients.
Use the applicable protocol error when feasible. Never wait for capacity on
the main actor. Expose high-water marks, turn duration and disconnect reason
to Tracy and tests.

### Protocol state retained beyond dispatch

Include handler-owned state in the connection and display accounts. Measure
outstanding XDG and layer-shell configures, region fragments, pending frame
callbacks and presentation feedback, synchronized subsurface commits and
queued selection transfers. Account for capacity and referenced storage,
including shared payloads through their final consumer. Set finite limits
from observed application bursts before the Phase 6 switch. Bound traversal
and cleanup per turn as well as storage.

Reserve a configure record before emitting its serial. Release the acknowledged
prefix and retain any state needed by the next commit. Never drop a still
acknowledgeable serial to make space. Coalesce only unsent equivalent state.
If a required event cannot be retained, fail its connection coherently.
A client that keeps reading events but never acknowledges them must reach
a finite limit even with an empty socket queue. Reserve enough capacity to
complete admitted work. Track blocked external work separately so the
[client isolation plan](compositor-client-isolation-plan.md) can extend
these accounts to ICC profiles, keymaps, gamma and Xwayland.

Exercise withheld and delayed acknowledgements across serial wrap, unmap,
role destruction and disconnect. Verify the oldest valid acknowledgement,
out-of-order rejection, region fragmentation and nested synchronized commits.
Run the same cases below and above per-client and aggregate limits, with a
healthy peer presenting. Prove recovery after the last retained use. Phase 4
uses typed fixture handlers and Phase 6 repeats these cases in production.

### Registry retirement

Validate the global name, exact interface, nonzero supported version and
current visibility at bind time. Track advertisements per registry. Withdraw
once, stop new advertisements and send removal only to recipients. Retain
only the name, interface, version and inert binding behavior needed for
racing binds. Never retain a removed display device or recycle a live name.

Implement [wl_fixes v2](../swift-wayland/Protocols/wayland/wayland.xml#L3377)
including registry destruction and `ack_global_remove`. Track each outstanding
registry/name pair, including unbound advertisements. Validate acknowledgements
and exercise `invalid_ack_remove`. Release obligations on acknowledgement,
registry destruction or disconnect. Older clients can keep a registry forever.
Compact retired output names into ranges with identical eligibility and
binding behavior. Charge retained state per registry and connection. At
the hard bound terminate the connection retaining excess history before
discarding its obligations. Never infer receipt from a timer or a server flush.
Test hotplug churn with multiple registries, hidden globals, delayed binds,
legacy peers and clients that acknowledge only one registry.

**Gate.** Inject every short-send boundary, interruption, would-block,
ancillary truncation, descriptor exhaustion and stalled reader. Assert exact
bytes and rights at the peer, baseline descriptor counts after teardown and
bounded queue high-water marks. A continuously runnable peer gets service
each round. A budget yield neither strands work nor spins on incomplete
input. Exhaust each individual and aggregate budget with small test limits.

## Phase 5 — Make SHM access safe through the last buffer use

Replace borrowed client mappings with owned pixel snapshots and explicit
write completion. Never map client storage in the compositor. A shrink seal
addresses truncation alone. Use positional I/O on bounded workers outside
the main actor and Swift's cooperative executor. Do not install a SIGBUS
handler. Keep the final storage implementation independently testable with
owned descriptors before registering the Swift SHM global.

1. Validate descriptor kind, access mode, backing and extent on the I/O
   path. Admit regular shared-memory files on tmpfs, including ordinary
   memfds and POSIX SHM. Verify backing coverage against Phase 1 clients.
   Qualify any additional required local backing with the same fault and
   blocking tests before admitting it. Reject devices, streams, remote
   and userspace filesystems, and append-mode capture destinations.
   Keep descriptor flags shared with the client unchanged.
2. Advertise only supported formats. Validate positive dimensions, format
   row width, stride, offset, pool extent and transfer sizes with checked
   arithmetic. Require positive pool size and forbid shrinking. Retain the
   backing independently of the pool resource, including through resize,
   buffer destruction and pending jobs. Never trust an earlier size check
   to guarantee a later transfer.
3. Copy only defined pixel rows into owned storage. Initialize any exposed
   padding. Write only the intended destination ranges. Handle interruption,
   partial transfers, EOF and permanent errors explicitly. Report failures
   on the correct live protocol object using version-appropriate XML errors.
   If no valid target survives, fail the affected operation or connection
   without addressing a reused ID. Never publish a partial image or successful
   capture after a failed write.
4. Define and test completion with surface transactions, synchronized subsurfaces,
   cursor updates and screencopy. Prepare the migration from synchronous `try?` access in
   `RouterSurfaceSceneDriver`, `PointerCursorSurface` and `RouterRenderDriver`.
   Sequence jobs by buffer use and commit identity. Preserve commit order,
   make readiness a latch dependency and ensure queue pressure cannot force
   an unfinished read to latch. Audit `WlSurface.contentQueueLimit`.
   Never wait on the actor or suspend a borrowed dispatch frame.
5. Hold each use until its last read or write ends. Honor `wl_buffer.release`
   and per-commit `wl_surface.get_release` independently, including discarded
   updates, repeated attachment and destroyed resources. A canceled job still
   owns its storage and budget until it stops. Drop stale completions by
   identity. Limit in-flight work per client, reserve independent progress
   for other clients and bound outstanding bytes through delivery.

**Gate.** Exercise truncation between validation and every transfer, resize,
pool destruction before use, short writes, stalled workers, reverse completion
order, queue overflow and disconnect during capture. Check pixels, padding,
release order, error routing, cancellation and retained bytes. Show a second
client continues presenting while the first has delayed I/O. Compare 800×600
and 3840×2160 snapshots and capture against the Phase 1 session baseline.
Resolve regressions before switching the desktop.

## Phase 6 — Switch the compositor and remove the C server

Switch all three SHM consumers to Phase 5 completion and delete the borrowed
client mapping API. Connect the tested machinery and generate the Swift server
path in one change. Implement display sync and registry ordering, callbacks,
fixes, SHM and buffer services. Keep the shared `wl_buffer` interface usable
by SHM and DMA-BUF owners without confusing their backing. Generate typed
request decoding and event encoding with no C vtables, trampolines, raw
senders, unsafe casts or runtime isolation assertions.

Advertise the lower of the XML and implemented server versions. Negotiate
children by factory semantics, including frozen interfaces. Reject newer
requests before dispatch and suppress unsupported events. Keep client-side
clamping to the loaded library. Test a distribution client binding its
supported subset while a newer peer exercises v7 compositor destruction and
surface release on that same server. Exercise nullable surface attachments,
regions, selections and cursors as well as illegal nulls.

Remove `WaylandServerC`, server-side `WaylandProtocolsC` imports, native
listeners, version clamps and libwayland-server linkage. Update SwiftWaylandGen,
Collider's `internal/wayland/task.go`, framework declarations, test selection
and generated roots together. Preserve client C generation and ABI checks.
Remove transitional reference-server setup from production and keep the
independent transcripts. Update the package README, Swift Wayland architecture
and the socket-read recommendation in [Linux kernel leverage](linux-kernel-leverage.md)
with the cutover. Recheck remaining qualification work against the result.

**Gate.** Regeneration is deterministic. Run `collider generate wayland`, the
Wayland generator, wire, server and loopback suites,
`collider test 'libwayland-current.*'`, the runtime, integration and session
suites and the address, undefined behavior and
thread sanitizer lanes. Run `collider --go-tool test ./...` from `collider/`.
Verify the linked compositor has no direct libwayland-server dependency or
unresolved server calls. Review unsafe operations at Linux adapters. All
prior gates run against the production server. No alternate backend remains.

## Phase 7 — Qualify the desktop and close the plan

Repeat Phase 1 on the same Linux hardware, build mode, refresh rates and
workloads. Use paired runs with identical warmup and sample counts. Phase 1
establishes repeatability from at least ten baseline pairs
and freezes the one-sided 95th percentile of same-build differences per
metric as the noise allowance. Compare at least ten paired candidate runs.
Require the median regression to stay within that allowance for throughput,
p99 actor occupancy, input latency, SHM commit-to-presentation and capture
latency. Investigate unstable baselines before accepting a comparison.
Report raw samples, dropped frames, CPU time and peak memory separately.

Drive a flooding writer, a blocked reader, connection churn and delayed SHM
alongside a visible responsive client. Repeat across multiple connections
until aggregate limits engage. Require no missed service rounds, no extra
missed presentation deadlines over the matched idle baseline, bounded
accounted resources and return to baseline after teardown. Include a normal
burst just below each limit. Tune defaults only with recorded evidence and
rerun every affected gate.

| Peer | Required observations |
| --- | --- |
| GTK, Qt, Firefox, Chromium or Electron | Map, resize, fractional scale, input, clipboard, drag and drop and output removal |
| SDL and a Vulkan game | Presentation, buffer reuse, frame pacing, fullscreen and resume |
| Xwayland | Adopted socket, selection transfer, window lifecycle, exit and restart |
| Layer shell and the Nucleus shell | Output churn, cursor changes, screencopy, lock and unlock |
| Flatpak through a security context | Restricted registry, rejected privileged bind, listener closure and clean subsequent unrestricted connection |

Record client versions, negotiated globals, backing types, pixel correctness,
event order and resource recovery. Include suspend and resume with active
clients. Reconcile coverage with the [remaining compositor qualification](wayland-compositor-residual-qualification-plan.md)
without claiming unrelated DRM or hardware gates.

**Gate.** Every row has observed evidence and no unexplained divergence from
the reference scenarios. Keep reproducible regressions in Collider. Move
final limits and ownership rules into the architecture, mark this plan
complete and remove it from the active order in [the inventory](README.md).
