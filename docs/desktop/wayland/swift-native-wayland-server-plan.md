# Swift-native Wayland server plan

Status: active. Phases 1–5 passed. The production server still uses
libwayland-server. [Collider build performance](../../collider/collider-build-performance-plan.md)
Phases 1–4 are complete on the frozen Phase 5 inputs: the revised recipes
build the same code and pass the same checks. Phase 6 has started with
the [handoff replay](#handoff). Continue with [SHM stall attribution](#shm-performance-before-cutover).
[System architecture](../../architecture/nucleus-system-architecture-plan.md) follows Phase 7.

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
and [runtime architecture](../../architecture/nucleus-runtime-architecture.md). Use the vendored
[core XML](../../../swift-wayland/Protocols/wayland/wayland.xml), extension XML and
[wire specification](https://wayland.freedesktop.org/docs/book/Protocol.html)
for protocol semantics. Use the distribution library and Collider's
[pinned release](../../../collider/internal/wayland/current.go) for interoperability.
The 1.26 reference paths are `src/connection.c`, `wayland-server.c`,
`wayland-util.c` and `wayland-shm.c` in the
[upstream source](https://gitlab.freedesktop.org/wayland/wayland/-/tree/1.26.0/src).
Record intentional differences beside their executable cases.

## Phase 1 — Establish the independent baseline and fix current defects

Use the [independent peer](../../../compositor/compositor-core/Tests/Support/WaylandTestSupport/WaylandWirePeer.swift) and the [benchmark driver](../../graphics/render-benchmarking.md#wayland-protocol-measurements).
The peer drives both socketpairs and the separate KMS session. Its byte
builder and event parser stay independent of production dispatch. Bound every
pump. Compare variable serials and timestamps by their relationships.

1. All 23 excluded fixtures now have running coverage. Collider includes
   the entire runtime suite in both the host and pinned libwayland lanes.
   The table maps the removed fixtures to their replacements in
   [the runtime tests](../../../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests).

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

The [protocol reference](../../graphics/render-benchmarking.md#protocol-reference) fixes
the seven optimized workloads and their paired allowances. The executable,
64 dependency trees and inputs are retained on the measurement host. The
[session reference](../../graphics/render-benchmarking.md#wayland-session-delivery) uses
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
| Ordered fan-out and delayed event batches | 256 | 4,096 |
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

Named and automatic sockets use exclusive locks, private runtime directories
and inode-checked cleanup. Accepted sockets retain their own credentials and
lifetime. A security listener watches hangup independently of listen readiness.
Monotonic tokens reject stale readiness. A deferred listener leads the next
round. Reads and writes use nonblocking ancillary I/O. A positive send retires
its attached rights once, including a partial write. A first failure freezes
dispatch, permits one ordered terminal error and bounds the final flush.

Live global changes and subsequent events share a per-connection FIFO.
Registries retain only eligible names. Removal ranges hold inert binding
behavior and split on individual acknowledgements. A legacy registry consumes
credit for every outstanding pair even when the ranges compact. The scheduler
reports service delay, duration, runnable work and wait state. Tracy records
these metrics, high-water marks and disconnect reasons without client data.
Process descriptor admission samples the Linux open descriptor count against
the soft file limit with 256 slots reserved.

**Fixture gate passed.** The socket tests checked each short send of a
descriptor-bearing frame, interruption, blocked writes, truncation and
descriptor pressure. Witness peers observed EOF at final release. Two
continuously runnable clients shared every round. A 20-registry hotplug
sequence preserved byte order across forced yields. Reduced budgets exercised
both limits for every account. Nested synchronized commits, withheld
acknowledgements and queued transfers retained their charges until final use.
A second client reached presentation callbacks on the in-memory target.
This evidence covers the Swift fixtures. Physical delivery, production
handler accounting and measured application limits remain cutover gates.

## Phase 5 — Make SHM access safe through the last buffer use

The [storage adapter](../../../swift-wayland/Sources/WaylandServer/WaylandShmStorage.swift)
uses positional I/O on regular tmpfs files. The Phase 1 socket, loopback
and KMS clients use memfds. POSIX SHM also passes. The worker checks access
mode and extent at use, rejects append destinations and preserves shared
descriptor flags. Checked XRGB8888 and ARGB8888 layouts bound each row.
Only defined pixels cross the file boundary. Snapshot padding is zero.
A partial read never publishes an image. A failed write never signals ready.
The Swift path requires neither a client mapping nor a signal handler.

Four dedicated [worker threads](../../../swift-wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
serve at most one operation per connection. The actor owns reservations
through delivery. The transaction retains the snapshot charge while it can
lend pixels. Queued cancellation retires the use immediately. Active I/O
retains the use and backing until it stops, even across scheduler shutdown.
A completion posted before shutdown retires exactly once without delivery.

### Phase 5 gate passed

- [Storage tests](../../../swift-wayland/Tests/WaylandServerTests/WaylandShmStorageTests.swift)
  cover resize, destroyed pools, descriptor modes, short transfers, truncation
  before each pixel byte, sealed writes, padding, reverse completion across
  clients, queue pressure and 1,000 deliveries with one operation credit.
  [Failure transcripts](../../../swift-wayland/Tests/WaylandServerTests/WaylandShmFailureTests.swift)
  check versions 1–3 and prevent errors targeting reused IDs.
- [Transaction tests](../../../swift-wayland/Tests/WaylandServerTests/WaylandRetainedCommitTests.swift)
  hold a synchronized child, its parent and the next update until the image
  arrives. Another client presents during blocked capture. Disconnect
  suppresses delivery and returns all charges after the last write.
- The distribution and pinned [runtime suites](../../../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests)
  exercise overlapping attachments, discarded commits, repeated DMA-BUF use,
  destroyed resources and renderer retirement. Each commit retains its own
  release callbacks. The live buffer releases after its last use. At 16
  queued updates the next commit fails without forcing a latch. Reapplying
  a cursor retains committed pixels after the client rewrites released storage.
- [Storage measurements](../../graphics/render-benchmarking.md#swift-shm-storage-measurements)
  compare 276,480 worker exchanges with the same number of protocol exchanges.
  Six [full-output sessions](../../graphics/render-benchmarking.md#full-output-shm-session-reference)
  cover 3,000 cycles at 800 × 600 and 3840 × 2160. The separate 640 × 360
  workload retains its 64 × 64 region capture. In the [4K diagnostic](../../graphics/render-benchmarking.md#diagnosing-full-output-misses)
  204 of 209 misses became ready after target on the library server.
  The worker reduces actor service while increasing process CPU and reducing
  serial throughput. Its 4K snapshot p99 was 4.36 ms versus 1.77 ms for the
  library socket workload. Require the integrated comparison before cutover.

### Handoff

Freeze these sources, workload inputs and results for Collider Phases 1–4.
Replay release and AddressSanitizer coverage with the server, loopback,
compositor runtime, render server runtime and pinned library suites.
Keep the original Phase 1 references. Repeat both full-output sessions
and the region workload on matched builds. Reestablish the provisional 4K
distribution before using it to judge a change.

On `d162a623` all ten release and AddressSanitizer lanes passed.
The [storage replay](../../graphics/render-benchmarking.md#post-collider-replay)
reproduced the first-iteration stalls. The [virtual KMS replay](../../graphics/render-benchmarking.md#virtual-kms-replay-after-collider)
preserved zero misses on both region workloads and 800 × 600. The
library server again missed frequently at 4K, mostly after submission.
Keep that comparison provisional.

## Phase 6 — Switch the compositor and remove the C server

Use the cutover to validate Collider reuse. Compare predicted and observed
rebuilds for generated sources, linkage, tests and SDK consumers. Explain
unexpected misses, verify unrelated products retain their keys and compare
clean and incremental outputs. Keep the original Phase 1 references for
Phase 7 and report build costs separately from desktop measurements.

### SHM performance before cutover

Keep input responsive while a client replaces a 4K image and another
captures the output. A fast return to the actor cannot compensate for a
frame that misses presentation. Complete these steps in order on the
candidate. Preserve the frozen Phase 5 inputs and the single production
server throughout.

**1. Attribute the alternating stalls.** Reproduce the
[4K import outliers](../../graphics/render-benchmarking.md#4k-import-outliers)
before tuning. Keep the pinned run, then repeat on separate physical
cores and with normal desktop placement. Record actual placement.
Keep cold process starts separate from repeated iterations. Correlate
each transfer by generation with queue delay, worker start, allocation,
validation, positional I/O, wakeup, delivery and last release. Measure
thread CPU, minor faults, allocation capacity, actual bytes and peak live
storage. Use opaque allocation IDs. Keep tracing outside acceptance runs.

In the isolated driver vary one factor at a time. Hold the previous
image through delivery as today, release it before admission, then retain
the same overlap with two preallocated destinations. Compare first touch
with steady reuse. Run the same read into an already resident destination
on the worker to separate file cost from allocation and actor handoff.
Keep the file, data, access checks and request sizes fixed. Verify bytes
and accounting after every trial. Require a controlled reproduction and
an explanation of the excess CPU and elapsed time before choosing a fix.
Retain the smallest reproducer in Collider.

**2. Bound storage and remove redundant passes.** A tight 3840 × 2160
image occupies 33,177,600 bytes. If reuse removes the stalls, give each
writable allocation an exclusive owner. Return it only after the final
scene, cursor, pending upload or worker consumer retires. Reuse within
one connection under both snapshot budgets. Charge actual retained
capacity, including idle slots. Reclaim idle capacity before rejecting
work, on disconnect and under display pressure. Never expose previous
pixels or padding. Test resize, cancellation during I/O, reuse after a
short read, simultaneous cursors and surfaces, and slow renderer retirement.
Reject a pool that only moves allocation cost into startup or teardown.

The socket [pixel fixture](../../../compositor/compositor-core/Benchmarks/NucleusWaylandBenchmarks/PixelTransfer.swift)
copies bytes. The desktop [registration path](../../../core/swift/Sources/NucleusRenderer/render/RenderCoreClientResources.swift)
first [converts](../../../core/swift/Sources/NucleusRenderer/render/ClientShmConversion.swift)
the entire BGRA image into a new tight RGBA array and only then coalesces
pending uploads. [FrameDriver](../../../core/swift/Sources/NucleusRenderer/render/FrameDriver.swift)
already reuses matching GPU textures. Feeding a snapshot through the
current conversion would add a second full CPU image before GPU staging.

Carry one owned pixel allocation with checked layout, alpha semantics
and a lifetime charge through the render service. Keep Wayland types out
of the portable renderer. Compare native BGRA staging with in-place worker
conversion before publication. Select one path from measured total CPU,
GPU staging, memory and frame latency. Preserve premultiplied ARGB, force
opaque XRGB even with arbitrary high bytes, and verify channel order,
color space, padded rows and cursor pixels. Count copies inside the
[Graphite bridge](../../../core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp)
as well as Swift allocations. Gate on no second full-size CPU conversion
allocation and no full-frame conversion on the actor. Coalescing must
preserve transition captures, release order and per-commit callbacks.

**3. Overlap useful work.** Start a snapshot once its committed use is
validated. Let unrelated ready surfaces and outputs proceed. Keep the
synchronized subtree atomic and the per-connection I/O order intact.
Record time waiting for pixels separately from time after GPU submission.
The [library-backed misses](../../graphics/render-benchmarking.md#diagnosing-full-output-misses)
already occur predominantly after submission. Repeat that diagnostic on
both builds before attributing a change to SHM.

For [output and window capture](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/OutputCapture.swift),
retain completed [readback](../../../core/swift/Sources/NucleusRenderer/render/FrameCopy.swift)
storage through the positional write. Avoid materializing an intermediate
array just to call the worker. Verify the readback lifetime, stride and
thread access contract before lending rows. Never hold a renderer lock
across client I/O. Start the write at copy completion when protocol
semantics permit. For outputs join write success with the existing
[presentation pairing](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/FrameCopyScheduler.swift).
Preserve unchanged-frame and window timestamps. Test both completion
orders, discarded submissions, cancellation, output removal, sealed
destinations and disconnect. Emit one terminal result and no early ready.

**4. Qualify sparse updates separately.** The legacy socket import attaches
without damage. The KMS client rewrites and damages every pixel. Keep both
workloads intact and require a real full read in the storage comparison.
Add changing full-frame patterns and sparse scrolling, caret and disjoint
rectangle cases with alternating buffers. Compare each against a full
image oracle. Never infer unchanged content from a file or buffer ID.

Only reuse pixels from a proven predecessor of the same surface. Resolve
surface and buffer damage at commit using the final scale, transform and
viewport. Clip and round outwards. Include every intervening generation
when commits merge. Fall back to a full read for missing history, changed
layout, uncertain mapping or excessive fragmentation. Bound region work
and syscall count. Measure bytes read, copied and staged separately.
Keep partial updates only if they reduce end-to-end cost without changing
pixels or delaying full-frame work. A sparse win cannot pass the 4K gate.

### Production integration

Delete the borrowed client mapping API. Give each committed SHM attachment a
`WaylandShmRead`. Gate the entire synchronized subtree on its readiness.
Keep the snapshot charged through its final scene or cursor use.
`RouterSurfaceSceneDriver` and `PointerCursorSurface` consume the same
committed image. `RouterRenderDriver` signals capture success only after
the final write. Cancel by use identity and preserve retirement through
disconnect. Never wait on the actor or suspend a borrowed request frame.

Advertise only implemented formats. Qualify any additional local backing
against the Phase 5 blocking, truncation and error tests before admitting it.
Reject devices, streams, remote and userspace filesystems. Preserve shared
flags and use the originating live object for versioned errors.

Connect the tested machinery and generate the Swift server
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
and the socket-read recommendation in [Linux kernel leverage](../../platforms/linux/linux-kernel-leverage.md)
with the cutover. Recheck remaining qualification work against the result.

Apply the Phase 4 accounts to every production owner. Measure outstanding
XDG and layer-shell configures, region fragments, frame callbacks, presentation
feedback, synchronized subsurface commits and queued selection transfers.
Charge capacity and shared payloads through the final consumer. Reserve
before sending a configure, retain every valid serial through acknowledgement
and carry the selected state through its commit. Bound traversal and cleanup
as well as storage. Exercise withheld and delayed acknowledgements across
wrap, unmap, role destruction and disconnect. Repeat fragmentation and nested
commit tests with another client presenting. Confirm the provisional limits
against observed bursts before the switch. Replace the compositor's security
listener drain with the single scheduled accept budget. Carry wait reasons
for acquire, storage and CPU service into the desktop measurements.

### Cutover decision

Run the Phase 7 paired comparison on the integrated candidate and frozen
server using identical socket peers and KMS workloads at both full sizes
and on the original region workload. Include a second interactive client
during continuous import and capture. Preserve every iteration, pooled
p99, alternating-sample split, CPU, peak charged bytes, input latency,
release latency, missed deadlines and recovery after teardown. Require
the Phase 7 thresholds, no extra misses under matched load, and no
unexplained slow iteration or sustained increase in CPU or retained memory.
Repeat from fresh processes. If the reference is unstable, isolate the
cause and repeat both sides. Never widen the allowance to absorb a stall.
Block cutover on failure and keep the failing workload as a regression test.

**Gate.** Regeneration is deterministic. Run `collider generate wayland`, the
Wayland generator, wire, server and loopback suites,
`collider test 'libwayland-current.*'`, the runtime, integration and session
suites and the address, undefined behavior and
thread sanitizer lanes. Run `collider --go-tool test ./...` from `collider/`.
Verify the linked compositor has no direct libwayland-server dependency or
unresolved server calls. Review unsafe operations at Linux adapters. Run
the prior gates against the integrated server, including matched protocol
and full-output comparisons using the Phase 7 acceptance rule. Resolve
regressions before switching the desktop. No alternate backend remains.

## Phase 7 — Qualify the desktop and close the plan

Repeat Phase 1 on the same Linux hardware, build mode, refresh rates and
workloads. Use paired runs with identical warmup and sample counts. Use
the [reference procedure](../../graphics/render-benchmarking.md#wayland-protocol-measurements)
for both the Phase 6 decision and final qualification. For each workload,
resolution and load condition, freeze the one-sided 95th percentile of
adverse same-build differences from at least ten reference pairs. Compare
at least ten pairs of reference and candidate runs. Alternate which runs
first. Keep both sides on the same output mode and CPU placement.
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
final limits and ownership rules into [Swift Wayland architecture](swift-wayland-architecture.md).
Keep the measurement procedure and results in [render benchmarking](../../graphics/render-benchmarking.md)
and publish the client matrix as a dedicated Wayland qualification document.
Update downstream prerequisites and [the inventory](../../README.md), verify
local links and headings, then delete this plan.
