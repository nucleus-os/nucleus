# Swift-native Wayland server plan

Status: active. Phase 1 is underway. The [view pixel alignment plan](view-pixel-alignment-plan.md) resumes after this plan.
No implementation phase has passed its gate.

## Invariant

Nucleus owns the Wayland server from the listening socket to the typed Swift
handler. A client can lose its connection. It cannot make malformed bytes
trap Swift, make the compositor touch a faulting client mapping, hold the
main actor waiting for I/O, or consume another client's share of server work
and storage. Every accepted request has one ordered outcome. Every acquired
descriptor, resource and buffer use has one owner and a finite lifetime.

Keep the compositor's protocol policy and resource graph on the main actor.
Keep libwayland-client, its native proxies and the Vulkan WSI integration in
applications. Other processes see the compositor through the socket. The
server exports no C ABI. There is one production server throughout the work.

Measure success by observable protocol behavior, isolation under load and
frame delivery. Removing generated C and the distribution's server version
ceiling follows from owning dispatch. An XML update supplies message layouts.
Advertising a new version still requires implemented and tested semantics.

## Boundaries

- **WaylandWire** owns host-endian framing, checked argument decoding and
  event encoding. Pure Swift, no actor, system calls or unsafe operations.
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
Keep its socketpair peer, raw byte builder and event parser independent of
production code. Extend it to split writes at arbitrary bytes, transfer and
inspect descriptors, withhold reads, half-close and observe EOF. Give every
pump a finite turn bound. Capture ordered events, error target and code,
owner callbacks, open descriptors and surviving peer progress. Compare
variable serials and timestamps by their relationships.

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

2. Record successful and failing transcripts for framing, object creation,
   nullable arguments, destruction, version negotiation, registry visibility,
   output withdrawal, SHM, descriptor transfer and disconnect. Exercise both
   reference versions where supported. Preserve byte vectors for use after cutover.
   With libwayland 1.26, EOF after any of the eleven incomplete prefixes of
   a sync request leaves the connection open. The regression records this
   as a known issue until Phase 6. Require closure at cutover.
3. Reproduce identity reuse without depending on allocator luck. Replace
   address-derived `WaylandClientID` with a process-unique monotonic value
   assigned once on creation, including automatically accepted clients.
   Refuse admission on exhaustion. Attach immutable sandbox identity before
   any filter or request runs. Retire it exactly once after resource cleanup.
   Audit PID lookup, opaque values, managed clients, Xwayland and all
   client-keyed caches. Remove the orphaned disconnect path in
   `SecurityContext.swift`.
4. Reproduce a paused reader losing an ordinary burst. Set a measured finite
   display buffer limit before accepting clients. Test recovery after a pause
   and eventual isolation of a permanently blocked reader. In libwayland
   1.26 the default queue and the maximum message are both 4,096 bytes.
   Increasing the queue leaves the message ceiling intact.
5. Reproduce a bind crossing output removal. Separate withdrawal from final
   destruction in `OutputGlobalState` and global registration. Keep existing
   resources valid and late binds inert. Call `wl_global_remove` and
   retain inert registrations while clients present at withdrawal survive.
   Reclaim on their last disconnect. Bound outstanding registrations and
   test exhaustion with long-lived peers. Phase 4 refines reclamation to
   individual registries without requiring newer distribution symbols.

Before changing dispatch, capture optimized Linux baselines for a sync
round trip, create/destroy churn, mixed input and events, descriptor traffic,
registry bursts, SHM import and screencopy. Include the session workloads
from Phase 7. Record backing types, formats, bytes, connection counts, peak
live resources and queue depths. Use those observations to set finite
defaults for the following phases. Run the baseline pairs and freeze the
noise allowances defined in Phase 7 now. Retain the reference executable
as a benchmark artifact with its inputs. Keep the benchmark driver unchanged.

**Gate.** Each defect has a failing reproduction and a passing regression.
The independent peer runs in Collider. Every known difference has an expected
outcome. Save the reference transcripts, workload definitions, limits and
baseline distributions with the tests. No excluded scenario disappears
without an identified running equivalent or a documented obsolete contract.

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

**Gate.** All vectors agree or assert a named difference. Seeded mutation
and arbitrary byte streams under AddressSanitizer terminate within input and
allocation bounds. Retain each discovered counterexample. Strict memory
safety passes without unsafe code in the codec.

## Phase 3 — Close the typed boundary and define resource lifetime

Keep libwayland underneath while migrating every consumer. Replace pointer
access in `WaylandDisplay`, `WlNewId`, `WaylandRequest`, borrowed objects,
handles and global filters. Make socket adoption consume an owned descriptor
on every outcome. Replace both direct destroys in `SyntheticInput.swift` with
typed destruction. Migrate test creation and teardown, including loopback
and integration tests. Delete `NucleusCompositorWaylandCTests` and its
Collider declaration once its sole C import check is obsolete.

Define the following behavior in executable lifecycle tests.

- Each connection owns dense client and server tables. ID 1 is the display.
  A client ID below `0xff000000` must fill a free slot or append exactly one
  slot. Allocate server IDs from that boundary. Bound capacity before growth.
  A checked reservation belongs to one request. Reject duplicates, gaps,
  wrong namespaces and conflicting reservations. Resolve every reservation
  exactly once or unwind it on failure.
- A live entry strongly owns the handler and owner. Handles observe a distinct
  identity per creation without retaining the owner. An old handle stays dead
  across ID reuse. Validate connection, identity, interface, version and
  liveness before owner recovery. No global pointer map or dynamic handler
  cast participates in dispatch.
- Transition live to destroying before callbacks. Detach the owner into a
  local strong reference, invalidate external lookup, run cleanup once and
  free the slot. Queue one `delete_id` for a client ID on a live connection
  before subsequent reuse events. Server IDs never receive it. Keep immutable
  identity available to cleanup such as `WlSurface.willDestroyResourceOwner`.
- End table, queue and connection mutations before entering user code.
  Dispatch from a locally owned receive batch. A handler can send, destroy
  itself or another object, or fail a connection. Defer final teardown until
  the outermost callback returns. Stop dispatch immediately on failure.
  During teardown forbid creation, visit remaining client then server IDs in
  ascending order, skip already destroyed entries and suppress new events.

**Gate.** Retained stale handles, cyclic peer references, nested destruction,
failed creation and disconnect inside dispatch all release their owners and
descriptors exactly once. The same tests will run unchanged on Swift.
Only the server implementation and generated server dispatch still import
`WaylandServerC`. Client-side native handles retain their existing ABI.

## Phase 4 — Prove bounded transport, scheduling and registry behavior

Implement the production connection and resource machinery against socketpair
and deterministic reactor tests before attaching it to the compositor.
Keep the existing display as the only desktop entry point until Phase 6.
Drive the new tables and scheduler with typed test handlers. Require the
Phase 3 lifecycle suite against these tables before generating all handlers.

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

**Gate.** Regeneration is deterministic. Run `collider generate wayland`,
`collider test wayland`, `collider test libwayland-current`, the runtime,
integration and session suites and the address, undefined behavior and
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
