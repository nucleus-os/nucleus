# Swift-native Wayland server plan

Status: active. Phases 1–5 passed. Phase 6 switched the compositor to the
Swift server. Phase 7 owns desktop qualification and performance parity.
[Collider build performance](../../collider/collider-build-performance-plan.md)
Phases 1–4 are complete on the frozen Phase 5 inputs: the revised recipes
build the same code and pass the same checks. Phase 6 has completed the
[handoff replay](#handoff), [SHM stall attribution](../../graphics/render-benchmarking.md#4k-destination-page-faults),
[bounded snapshot reuse and native upload](../../graphics/render-benchmarking.md#snapshot-reuse-and-native-upload),
[overlapping SHM work](#shm-performance-before-cutover) and
[sparse update qualification](../../graphics/render-benchmarking.md#sparse-shm-reads-at-4k)
on the integrated server. [Production integration](#production-integration) passes
the runtime suites. [Dispatch changes](../../graphics/render-benchmarking.md#integrated-protocol-after-dispatch-changes)
improved throughput and loaded keyboard latency. Protocol throughput
still trails the reference. Complete the [paired comparison](#phase-7--qualify-the-desktop-and-close-the-plan)
and investigate input and 4K presentation tails before closing the plan.
[Compositor presentation correctness](../compositor/compositor-presentation-correctness-plan.md)
follows Phase 7 on the qualified server.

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

1. All 23 excluded fixtures now have running coverage. Collider runs
   the compositor suite against the independent socket peer.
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
   request left the connection open. The Swift transport requires closure
   for all eleven prefixes.
3. Each new connection receives a process-unique monotonic identity.
   Sandbox cleanup follows connection removal. Keep automatic acceptance,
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
with the Phase 7 client matrix and stress results.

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
operations. The independent C echo peer links libwayland for interoperability.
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
passed, including split Xwayland display readiness. Phase 4 attached the
transport to these tables. Phase 6 moved production dispatch to them.

## Phase 4 — Prove bounded transport, scheduling and registry behavior

The Swift display core serves typed socketpair fixtures. The core handles
sync, registries and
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
handler accounting and measured application limits remain qualification gates.

## Phase 5 — Make SHM access safe through the last buffer use

The [storage adapter](../../../swift-wayland/Sources/WaylandServer/WaylandShmStorage.swift)
uses regular tmpfs files and positional writes. The Phase 1 socket, loopback
and KMS clients use memfds. POSIX SHM also passes. The worker checks access
mode and extent at use, rejects append destinations and preserves shared
descriptor flags. Checked XRGB8888 and ARGB8888 layouts bound each row.
Only defined pixels cross the file boundary. Snapshot padding is zero.
A partial read never publishes an image. A failed write never signals ready.
Only the [isolated copier](swift-wayland-architecture.md#shm-snapshot-ownership)
maps client files or handles SIGBUS.

Four dedicated [worker threads](../../../swift-wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
serve at most one operation per connection. The actor owns reservations
through delivery. The transaction retains the snapshot charge while it can
lend pixels. Queued cancellation retires the use immediately. Active I/O
retains the use and backing until it stops, even across scheduler shutdown.
A completion posted before shutdown retires exactly once without delivery.

### Phase 5 gate passed

- [Storage tests](../../../swift-wayland/Tests/WaylandServerTests/WaylandShmStorageTests.swift)
  cover resize, destroyed pools, descriptor modes, short transfers, truncation
  within and across pages, sealed writes, padding, reverse completion across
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
  library socket workload. Repeat the integrated comparison in Phase 7.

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

**1. Attribute the alternating stalls.** Complete. The
[frozen replay and isolated probe](../../graphics/render-benchmarking.md#4k-destination-page-faults)
identified repeated first touch of the second 4K destination. On shared
and separate cores and under desktop scheduling, every slow odd read
incurred 8,099 minor faults. Touching pages first moved the faults and
extra CPU to that loop. Reusing two destinations preserved overlap and
removed steady read faults. Keep `benchmark.shm.linux-x86_64` separate
from acceptance runs. The library server's 4K misses remain independent.

**2. Bound storage and remove redundant passes.** Complete. The
[snapshot cache](swift-wayland-architecture.md#shm-snapshot-ownership)
keeps the final reader and idle capacity charged. [Reuse tests](../../../swift-wayland/Tests/WaylandServerTests/WaylandShmReuseTests.swift)
cover resize, pressure, overlapping readers, short reads, padding,
cancellation, disconnect and shutdown. A [render service test](../../../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests/CompositorRenderServiceTests.swift)
retains real snapshot pixels and credit past disconnect.

The [measurements](../../graphics/render-benchmarking.md#snapshot-reuse-and-native-upload)
showed no alternating 4K stalls after warmup. Keep the first two reads
and disconnect visible in latency reports. Native BGRA staging beat
in-place conversion in the offscreen comparison. The [renderer](../../../core/swift/Sources/NucleusRenderer/render/RenderCoreClientResources.swift)
coalesces owned images before staging. The Swift adapter retains the
snapshot without a full-frame conversion on the actor. [GPU readback](../../../compositor/compositor-core/Tests/NucleusCompositorRendererLinuxTests/FrameDriverTests.swift)
checks padded rows, premultiplied channels and ignored X across format
changes. Preserve transition captures, color space, release ordering and
per-commit callbacks when moving submission earlier.

**3. Overlap useful work.** Complete on the candidate.
[Committed uses](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/SurfaceBufferUse.swift)
start reads before synchronized caching or queueing. The entire subtree
waits for its pixels. The scene and cursor use the same snapshot. The
[overlap tests](../../../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests/ShmOverlapTests.swift)
hold a write ahead of a child read while another surface commits.
They exercise independent outputs, both write and presentation orders,
failed reads, sealed destinations, cancellation, removal, disconnect
and unchanged, discarded and window timestamps.

The [scheduler](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/FrameCopyScheduler.swift)
starts a Swift buffer write at copy completion and joins success with
the matching presentation. A [GPU test](../../../compositor/compositor-core/Tests/NucleusCompositorRendererLinuxTests/ReadbackRowsTests.swift)
reads the immutable, strided result on a worker after its originating
surface and renderer leave scope. The worker borrows the rows without
a second image or a renderer lock. Compare the Tracy plot
`Wayland SHM commit to pixels (ns)` with the separate
[post-submission diagnostic](../../graphics/render-benchmarking.md#diagnosing-full-output-misses)
on matched builds before attributing misses to SHM. In the
[4K comparison](../../graphics/render-benchmarking.md#resident-images-fresh-uploads-and-capture-at-4k)
fresh attachments added about 8 ms from composition start to readiness
even with capture after presentation. Keep the full-upload control when
measuring sparse work.

The [SHM access comparison](../../graphics/native-render-qualification.md#isolating-snapshot-access-in-a-live-session)
isolates the source read while preserving the owned image. Keep ordinary
unsealed clients in the acceptance workload. The worker passes descriptors
to a persistent copier outside the compositor. [Storage tests](../../../swift-wayland/Tests/WaylandServerTests/WaylandShmStorageTests.swift)
exercise pool growth and same-page truncation. [Reuse tests](../../../swift-wayland/Tests/WaylandServerTests/WaylandShmReuseTests.swift)
exercise a missing page, recovery, cancellation and slot limits.
A partial destination loses its repair history. Neither it nor its
source can retire until the writer stops. With [unsealed clients](../../graphics/native-render-qualification.md#isolated-reads-with-unsealed-clients)
the integrated candidate reached the first refresh in 814 of 1,000
4K cycles on the RTX 4090. After moving measurements out of the copier,
448 of 500 reached the first refresh with zero misses. Repeat the missed
flip and loaded keyboard comparisons in the paired replay.
The [import diagnostic](../../graphics/render-benchmarking.md#isolated-shm-import-cost)
reached 724 imports/s against the archived 752 at 4K. The copier
preempted the actor on the single benchmark CPU. Keep elapsed dispatch
and the separate actor CPU measurement visible.

**4. Qualify sparse updates separately.** Complete on the candidate.
[Row repair](swift-wayland-architecture.md#shm-snapshot-ownership) uses
the last successful contents of an idle slot. [Storage tests](../../../swift-wayland/Tests/WaylandServerTests/WaylandShmDamageTests.swift)
compare every byte against a full image with alternating buffers, padding,
scrolling, caret changes and disjoint rectangles. [Mapping tests](../../../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests/SurfaceShmDamageTests.swift)
cover all transforms, scale, viewport rounding, clipping and fragmentation.
[Synchronized replacements](../../../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests/ShmOverlapTests.swift)
retain intervening changes even when the parent never saw the older image.

The [headless comparison](../../graphics/render-benchmarking.md#sparse-shm-reads-at-4k)
favored repair in every sparse pair through GPU completion. Full-frame
results varied in both directions. Preserve the undamaged socket
attachment, real full reads in storage tests and fully changing KMS
images at cutover. Repeat sparse cases separately on the integrated
server. They cannot pass the full-frame gate.

### Production integration

The compositor now uses the Swift socket scheduler, typed dispatch and
SHM workers exclusively. Only the independent test oracle links the C
server. Collider selects the scanner built from the pinned 1.26 release.
The [compatibility matrix](swift-wayland-architecture.md#generated-surface)
checks clients at 1.24, 1.25 and 1.26 on the same server implementation.
The executable still loads the application frameworks and their client
library. The loader requires the 1.24 client ABI independently of server
protocol negotiation.

The [buffer owner](../../../swift-wayland/Sources/WaylandServer/WaylandShmBuffer.swift)
binds SHM to its connection's workers and failure policy. The actor
consumes [owned snapshots](swift-wayland-architecture.md#shm-snapshot-ownership)
and queues capture writes. Only ARGB8888 and XRGB8888 on validated tmpfs
backing are admitted. Qualify additional formats and backing against the
Phase 5 blocking, truncation and error tests before admission.

Generated decoders check request availability, new IDs and object types.
The server advertises the lower of the XML and implemented versions.
The library matrix exercises a client at each supported version alongside
a socket peer using v7 compositor destruction and surface release.
The wire suites cover nullable objects, illegal nulls and ID reuse.
The independent oracle and reference transcripts remain available.

The compositor accounts for XDG and layer-shell configures, region
fragments, frame callbacks, presentation feedback, synchronized commits
and queued selection transfers. The security listener shares the display's
accept budget. The socket tests exercise 2,048 withheld frame callbacks
and 1,024 outstanding XDG configures with a surviving peer. A delayed
acknowledgement releases its superseded prefix and retains the selected
state through commit.

The integrated candidate passed the generator and regeneration checks,
280 compositor Wayland tests, the three client library lanes, selected
address, undefined behavior and thread sanitizer lanes, and all 44
[virtual KMS session tests](../../graphics/render-benchmarking.md#integrated-swift-virtual-kms-diagnostic).
The executable has no direct libwayland-server dependency or unresolved
server calls.

The [delivery replay](../../graphics/render-benchmarking.md#integrated-delivery-after-dispatch-changes)
had zero misses at idle, under pressure and at 800 × 600. Loaded keyboard
latency fell from 1.278 to 0.606 ms at the median. The
[fixed-refresh clock](../../graphics/render-benchmarking.md#fixed-refresh-lead-at-4k)
can begin expensive frames earlier without changing the target-selection
rule. A [timestamped commit](../../../compositor/compositor-core/Tests/NucleusCompositorWaylandRuntimeTests/PresentationTimingTests.swift)
uses the target-selection lead when arming. The boundary test caught
an early wake one nanosecond beyond tolerance and passed after correction.
Keep the median latency tradeoff in the paired comparison.

The [dispatch diagnostic](../../graphics/render-benchmarking.md#dispatch-cost-and-resource-lifetime)
separates service rounds from request decoding and handler work. Sharing
the table lifetime improved region churn while retaining immediate
invalidation across deferred teardown. Keep all five protocol comparisons
open. The [RTX 4090 comparison](../../graphics/native-render-qualification.md#full-image-delivery-on-the-rtx-4090)
identified an extra refresh at 4K. The snapshot crossed the preceding
target cutoff in 488 of 500 timed cycles. The isolated reader recovered
the earlier refresh. Repeat the target and flip comparison under matched
load. Run [sustained updates after lease expiry](../../graphics/native-render-qualification.md#rendering-and-displaying-on-the-rtx-4090)
separately from the reference workload that sends a key each cycle.

Separate round overhead and per-request work from
[full-image transfer](../../graphics/render-benchmarking.md#full-image-transfer-alternatives).
At 4K the isolated reader reached 724 imports/s through the socket
and 750 in storage alone. Preserve truncation safety and the CPU gate. For missed
presentations compare staging and post-submission readiness against
resident images. Keep delivery under pressure and the full-image tails
open until the paired runs pass.

Carry [worker-owned Vulkan staging](../../graphics/native-render-qualification.md#worker-owned-staging)
into native execution with the isolated reader fixed and Graphite as
the control. Each worker keeps the allocations its copier fills. With
six 4K clients that removed mapping migration and nearly all allocation
and delivered faster than protected migration. [Clipped draws](../../graphics/native-render-qualification.md#migration-and-offscreen-draws)
passed on both GPUs. Owned staging cannot also hold repair bases. Deliver
changed rows against the texture's accepted generation. A
[probe on the compositor queue](../../graphics/native-render-qualification.md#native-frames-on-the-compositor-device)
transferred complete images and row lists from leased staging and drew
them in one submission beside Graphite frames. A 4K upload left the main
actor. Graphite then [sampled that texture](../../graphics/native-render-qualification.md#a-shared-texture-beside-graphite)
with the transfer in its own submission ahead of its frame. Deliver
worker-owned staging to that path and join
[frame target selection](../../graphics/native-render-qualification.md#observed-target-selection).
Preserve early release and immutable snapshots. Keep
[host import](../../graphics/native-render-qualification.md#host-import-and-full-image-decision)
closed. Production keeps client-keyed slots while Graphite uploads
complete images.

Confirm the provisional limits against observed bursts. Exercise withheld
and delayed layer-shell acknowledgements across wrap, unmap, destruction
and disconnect. Repeat fragmentation and nested commit tests with another
client presenting. Carry wait reasons for acquire, storage and CPU service
into desktop measurements.

### Cutover decision

The Swift server is the only compositor implementation. The [runtime and
compatibility checks](#production-integration) and [unsealed SHM delivery
replay](../../graphics/native-render-qualification.md#isolated-reads-with-unsealed-clients)
support using it for desktop development. On the RTX 4090 with virtual
KMS and PRIME, the final untraced 4K run reached the first refresh in
448 of 500 cycles. Median and p99 presentation were 13.15 and 28.20 ms.
No selected target was missed in those four isolated sessions. Under pressure
keyboard p99 was 0.941 ms. Earlier instrumented sessions missed three
4K targets in 1,000 cycles. The [full-suite replay](../../graphics/render-benchmarking.md#integrated-swift-virtual-kms-diagnostic)
passed all 44 tests but missed three of 500 targets at 4K. Keep the original performance thresholds,
build reuse checks and independent client matrix open in Phase 7.

**Regression checks.** Verify deterministic generation with
`collider build wayland.generated-check`. Run the Wayland generator,
wire, server, loopback, runtime, integration and session suites, the
three client library lanes and address, undefined behavior and thread
sanitizer lanes. Run `collider --go-tool test ./...` from `collider/`.
Verify that the compositor has no direct libwayland-server dependency
or unresolved server calls. Review unsafe operations at Linux adapters.

## Phase 7 — Qualify the desktop and close the plan

Run the paired comparison on the integrated Swift server and frozen
server using identical socket peers and KMS workloads at both full sizes
and on the original region workload. Include a second interactive client
during continuous import and capture. Preserve every iteration, pooled
p99, alternating-sample split, CPU, peak charged bytes, input latency,
release latency, missed deadlines and recovery after teardown. Require
the Phase 7 thresholds, no extra misses under matched load, and no
unexplained slow iteration or sustained increase in CPU or retained memory.
Repeat from fresh processes. If the reference is unstable, isolate the
cause and repeat both sides. Never widen the allowance to absorb a stall.
Block qualification on failure and keep the failing workload as a regression test.

Repeat Phase 1 on the same Linux hardware, build mode, refresh rates and
workloads. Use paired runs with identical warmup and sample counts. Use
the [reference procedure](../../graphics/render-benchmarking.md#wayland-protocol-measurements)
for final qualification. For each workload,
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

The session lane's `ClientCompatibilityTests` hold the first observations,
each on a machine that has the application: Chrome 159 maps, reads the
keyboard and copies to a terminal focused afterwards; Ghostty 1.4.1, through
GTK, and foot 1.27, through shared memory, each show their own color and
read the keyboard; xterm does the same through Xwayland, opening where a
native window would; vkcube presents through its driver's Vulkan swapchain
at its output's refresh. `XwaylandTests` runs the role's terminal as an X
client beside a Wayland one: 160 KiB copied in either pastes whole in the
other; with the X server killed, its window leaves, a Wayland terminal
still reads the keyboard, and the next X terminal starts the server again.
Ghostty and Chrome each open on an output at scale 1.5 at that scale, fill
the half they are tiled to, and fill their frame on the other output, at its
scale, once their own is unplugged. Text dragged out of Chrome's page drops
into Ghostty's terminal, and the click after it lands on the terminal.
fuzzel 1.12, a launcher on a layer surface, takes the keyboard from the
focused terminal, prints the entry typed into it and gives the keyboard
back; grim 1.5 captures an output at its size, showing what it shows.
Chrome goes fullscreen at its own request, filling its output, and comes
back to its frame. A Qt 6.11 Widgets dialog, drawing through shared memory,
reads the keyboard and copies to a terminal focused afterwards. swaylock
1.8.6 covers both outputs, keeps what is typed from the window beneath,
stays through one output being unplugged, and on unlocking the window shows
and reads the keyboard again. A game's fullscreen and resume and a security
context remain.

Chrome 159 sizes its first window without the bounds xdg-shell 4 tells it:
1004 by 748 beneath its titlebar on a 1024 by 768 output, 36 points past
the bottom edge. The compositor sizes it to the work area, where it lands
within 40 ms of mapping. An X window that opens larger than its work area
is sized to it the same way, on the resize steps its size hints give: kitty
as an X client asking for 1600 by 1200 on a 1024 by 768 output draws its
bottom edge on the output. xterm sizing itself from 24 rows of 80 columns to
10 of 40 takes its frame with it.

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
