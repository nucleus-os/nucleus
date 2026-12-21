# Swift Wayland Architecture

## Invariant

`WaylandDisplay` owns the listening sockets, client connections and storage
workers. Each connection has its own object table and bounded input and
output queues. Generated Swift server handlers and the compositor graph run on
the main actor. Applications use libwayland-client and native proxies.
The socket is their only connection to the server.

A client can lose its connection. It cannot make malformed bytes trap
Swift, make the compositor touch a faulting client mapping, hold the main
actor waiting for I/O, or consume another client's share of server work
and storage. Every accepted request has one ordered outcome. Every
acquired descriptor, resource and buffer use has one owner and a finite
lifetime. The server exports no C ABI, and there is one server.

## Modules

- **WaylandWire** owns host-endian framing, checked argument decoding and
  event encoding. It is pure Swift with no actor, system call or unsafe
  operation. Object tables and dispatch policy stay outside it.
- **WaylandServer** owns the display, connections, scheduling, typed
  resource state, global visibility, core services and SHM backing. Linux
  calls and their unsafe memory access stay in audited adapters. A small C
  target supplies only system macros Swift cannot reach, such as
  ancillary-data traversal.
- **WaylandServerDispatch** binds a conforming owner and typed handler at
  creation. Opcode switches, argument schemas and event writers come from
  the same XML. Protocol behavior stays in handlers. Generated core
  handlers register through the same typed interface as compositor globals.
- **CompositorWaylandRuntime** owns protocol objects, configure
  ordering, security contexts and the timing of surface updates. It submits
  window requests to the [compositor policy owners](../../architecture/nucleus-runtime-architecture.md#compositor-ownership). The
  host reactor watches one pollable server descriptor. Only owned data and
  completion identities cross to I/O workers.

An XML update supplies message layouts. Advertising a new version still
requires implemented and tested semantics. Record an intentional
difference from libwayland beside its executable case: EOF after an
incomplete request closes the connection here, where libwayland 1.26
leaves it open.

## Wire codec

`WaylandWire` is a pure Swift module shared by both wire directions. It
borrows host-endian bytes through `Span` and retains at most one incomplete
or undispatched frame. The transport keeps any suffix. A complete header
requires a nonzero sender and an aligned size from 8 to 4,096 bytes. The
decoder returns owned values only after validating the entire payload.
Descriptor arguments are ordered indices into transport-owned rights.
Encoding checks the whole signature and both queue credits first.
Strings require valid UTF-8, one final NUL and no interior NUL. Incoming
padding is ignored and outbound padding is zero.

The connection decodes a contiguous frame in the receive buffer and
copies only a fragment that must survive the next read. A short read
ending on a frame boundary yields to level-triggered epoll. A partial
frame still probes for EOF. Neither case discards early descriptors.

Collider independently enumerates argument layouts from the same XML for
`WaylandWireTests`. A test-only libwayland server receives each encoded
request on a socketpair and echoes its arguments as an event. The Swift
decoder checks the reply. Distinct memfd contents verify descriptor order.
The AddressSanitizer lane also exercises arbitrary fragments and mutations.

## SHM snapshot ownership

Admit only ARGB8888 and XRGB8888 on validated tmpfs backing: memfds,
regular tmpfs files and POSIX SHM. Qualify another format or backing
against the blocking, truncation and error tests first. Four storage
threads serve at most one operation a connection at a time.

The server reads checked rows into a fixed-size
[destination](../../../bindings/wayland/Sources/WaylandServer/WaylandShmSnapshot.swift).
One worker writes it, zeroes padding and publishes only a complete image.
Rows keep the client's stride while it is a multiple of four bytes.
Otherwise the copier packs them, because the renderer transfers only rows
that start on a pixel. Each storage thread starts a [copier](../../../bindings/wayland/Sources/WaylandShmWorker/Worker.swift)
on its first read. The compositor maps only its own size-sealed snapshot,
read-only. Send both descriptors over a private packet socket. A lifetime
token identifies each mapping within that copier. Retire it on migration
or final release. Keep at most one source and two destinations mapped per
copier. Remap a growing source or destination before touching the new
extent. A copier may first see a staging allocation through a smaller
image and later need more of its capacity.

Mappings retain their copier's channel identity. Only the reader can
start a copy or stop the copier. On stop, take the socket out of the
channel under the same lock used to send a nonblocking retirement packet,
then close it outside the lock. A mapping released later cannot address
a replacement socket. Never hold this lock while copying or reaping.

The [scheduler](../../../bindings/wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
selects the first eligible job before choosing one of two to four workers
under the [desktop service budgets](../desktop-handoff-qualification.md#service-budgets). Serialize pool
access per connection. A read waiting for its [memory](#memory-for-a-snapshot)
lets later reads of its connection pass. A write passes nothing and nothing
passes it, so a write never changes an image that an older read still
waits to copy. Prefer an idle worker that last served the same connection,
then an unclaimed one, then the most recently idle worker. The preference
is weak and never reserves a thread or guarantees a mapping hit. Release
the worker's transfer closure before posting the result. Once the actor
drains that completion it can retire the pool and reuse its descriptor
and storage credits immediately.

Each worker can publish one result before the actor returns its slot.
The first result in an empty mailbox signals its eventfd. Retry interruption
and treat saturation as a pending wake. On permanent write failure, the
actor schedules the existing source token via the poller's separate wake.
An expired service turn requeues the source. A terminal read failure or
failure of both wake paths removes the source and ends the affected
display's client connections. Late workers still retire their own charges
on the actor. Shutdown never waits for a stalled client file.

Check the file before dispatch and its extent again after copying. A
shrink within the last page can return zeros without a fault. A missing
page raises SIGBUS in the copier alone. On a failed handoff, lost reply
or timeout the [reader](../../../bindings/wayland/Sources/WaylandServer/WaylandShmReader.swift)
stops and reaps the copier before returning the failed transfer. The next
read starts a fresh process. Never retry a partial image.

The reply acknowledges the destination token. With tracing enabled it
also reports the copier's monotonic timestamps after receiving the
descriptors and before sending the reply. The reader combines these
with its own launch and exchange times on a track per storage thread.
Emit intervals only after a successful exchange. Missing or unordered
timestamps suppress timing alone. The reader always checks the packet
size and destination before publishing pixels.

The actor lends read-only pixels. Client buffer release can precede the
last reader of the snapshot. The worker reservation and every scene,
cursor or renderer holding the snapshot keep its charge alive.

The worker group caches at most two idle destinations per connection.
Each stays charged at full capacity and reserves a descriptor slot.
Allow 64 slots per connection and 512 per display. Reuse only within
one connection. Prefer the most recent exact fit. Otherwise choose
the smallest idle renderer allocation that fits and holds at most four
times the requested bytes. This covers halving both dimensions without
retaining an arbitrarily large buffer for a tiny image. Sealed-file
destinations require an exact fit. Request the needed size on a miss.
Expose only the completed image's stride times height, never the unused
tail. Disconnect and scheduler shutdown remove idle slots and prevent
later returns from repopulating the cache.

### Memory for a snapshot

The actor never waits for memory, whether it is being allocated or freed.
A slot's [credit](../../../bindings/wayland/Sources/WaylandServer/WaylandShmStorageRequest.swift)
covers its bytes and its descriptor from the request until the memory is
freed. When no idle slot fits, the cache takes the credit and asks its
supplier, which answers each request once, at once or later. In the
compositor the supplier is the renderer. Without memory the slot uses a
sealed file. The renderer cannot show that image, so it counts as a
failed import and the client keeps running.

Cancelling a read ends its job at once. The credit stays taken until the
memory arrives. The connection can then reuse that memory, and a departed
connection's is freed.

A read short of credit waits only while memory on its way back covers it:
slots set aside or being freed, and memory owed to cancelled reads. The
shortage starts their release. Short jobs take returned credit in order.
One short under its connection's limit holds back that connection alone,
one short under the display's limit every connection, and a read that can
reuse an idle slot waits behind neither. When that memory cannot cover
the request, the connection ends with `no_memory`.

### Returning memory

The [snapshot cache](../../../bindings/wayland/Sources/WaylandServer/WaylandShmSnapshot.swift)
sets aside renderer slots on eviction, disconnect and storage supplier
replacement. Include slots returned after disconnect by the last reader.
Memory its supplier [retired](../../../bindings/wayland/Sources/WaylandServer/WaylandShmSnapshot.swift),
as when the renderer replaced the device that made it, takes no new
image: an idle slot of it is set aside before the next read chooses a
slot, and one a reader holds when that reader lets go.

The supplier of a slot's memory frees it. In the compositor that is the
renderer, whose thread also allocates staging and reads it, so the three
never contend for the driver. A free holds up the renderer's next frame
for as long as it takes, so slots go back between frames. Each turn,
after [arming outputs](../../../desktop/compositor/Sources/RenderServerRuntime/CompositorRuntime.swift),
the runtime asks each output's [clock](../../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
when its next frame can start composing. That is now while one composes,
else the armed deadline, else the deadline a frame asked for now would
get after the flip in flight. An output that wants nothing and presented
nothing for a second has no next frame. The cache frees its oldest slot
set aside when the longest of the last 16 frees ends before the earliest
next frame, or when no frame is due. It times each free where the
supplier runs it. Until one free was timed, only a turn with no frame due
frees a slot. A turn frees one slot at most and none while another is
being freed, so a frame waits behind one slot at most.

The [workers](../../../bindings/wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
hold back every free while any connection has a queued or active
snapshot read, because a copied image is for a frame no clock knows of
yet. An active read includes a reply waiting in the mailbox, even after
cancellation. Cancelling a queued read removes it immediately. Pool
validation and capture writes alone leave freeing eligible.

Transfer the destination mapping and its backing storage together. The
Vulkan buffer retains its device. The byte and slot charges return to
the actor once both are released. These limits bound outstanding
retirements. A shortage of credit frees everything set aside at once,
one slot after another beside output work and reads, and each slot
freed lets the short jobs be considered again. No path takes a slot from
a reader.

Shutdown [disconnects the clients](../../../desktop/compositor/Sources/RenderServerRuntime/CompositorBringup.swift)
and stops the cache while the renderer still runs. The cache hands back
every slot and returns all credit without waiting for the memory. A slot
still read then follows when its reader lets go. Without a renderer the
display frees what is left itself.

An idle slot can supply unchanged rows only when its last successful
[generation](../../../bindings/wayland/Sources/WaylandServer/WaylandShmUpdate.swift)
is one of the same surface's two preceding attachments with the same
layout and mapping. At commit, project [damage](../../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfaceShmDamage.swift)
through the final viewport, scale and transform onto whole buffer rows.
For a slot two generations behind, read the union of both changes from
the new buffer. Neither the buffer ID nor the file identifies an image.
Clear the slot's generation before I/O and stamp it only on success.

Keep at most 16 input rectangles per coordinate space. A repair accepts
at most 16 total per commit and 32 bands across two commits. Padded
repairs cover at most 64 rows. Uncertain history, missing damage,
layout changes, offsets and excessive fragmentation require a full read.
The renderer still receives a complete image and stages every visible pixel.

The compositor starts a Swift buffer read when it accepts the attachment
at commit. Synchronized children can finish before their parent commits.
The update and its descendants apply together at the head of that surface's
queue. A failed read discards the whole update. Replacing a cached use
cancels delivery while active I/O retains the release obligation. The
scene and cursor consume the same immutable snapshot.

Each Swift buffer uses its connection's ordered worker stream for both
reads and positional writes. An output capture starts its write at GPU
copy completion. It completes only after the write succeeds and the
matching presentation settles. Unchanged frames keep the previously
shown timestamp. Window copies keep their request time. A cancelled
request cannot report ready. A failure that returns the buffer waits
for active writes to retire. The readback retains its Graphite context
and lends immutable rows without a lock over client I/O.

## Generated Surface

Collider selects protocols from the [license inventory](../../../third-party/inventory.json).
Client dispatch, shared opcodes, C headers and C descriptors use only
permissive inputs. References must resolve inside that set. Server
dispatch owns the KDE blur and app-menu bindings and their opcodes.
The wire test vectors cover both sets. Regenerate with `collider generate wayland`
and check both the generated tree and `tools/check-hygiene.sh licenses`.

[SwiftWaylandGen](../../../bindings/wayland/generator) generates a typed Swift
request decoder and event senders for each interface. A request's opcode
and negotiated version select its signature before the queue transfers
any descriptors. Object arguments resolve against the sender's table.
A nullable object can carry zero. Other objects must be live and of the
declared interface. One creation claim backs every copy of a new ID.

The server advertises the lower of the XML and implemented versions.
Factories negotiate their children's versions independently of the
installed client library. An unsupported request fails before its handler
runs. A typed sender checks its version and the identity of each referenced
object before encoding. Outgoing descriptors stay owned until the first
successful transfer of their frame.

Only client code uses C listener mirrors, proxy inlines and interface
descriptors. Collider builds the scanner from the same verified
[release](../../../collider/internal/wayland/current.go) as the current
library lane. The scanner binary digest enters the generator's inputs.
The client builds against distribution headers and limits core binds to
the loaded interface version. Compile-time assertions check the listener
ABI including the common prefix of older core listeners.
Client callbacks adopt transferred descriptors and child proxies before
looking up their weak receiver. A receiver that disappears during teardown
leaves the callback responsible for releasing those resources.

The baseline and current lanes load Wayland 1.24 and 1.26 respectively.
They run the client loopback and independent wire oracle. A focused 1.25
lane checks the intermediate combination. Each lane verifies the actual
versions negotiated on the client. A second socket peer exercises version 7
on the same Swift display, including compositor destruction and surface
release. The compositor suite runs independently of the library matrix.

| Client library | Compositor and surface | Fixes |
| --- | ---: | ---: |
| 1.24 | 6 | 1 |
| 1.25 | 7 | 1 |
| 1.26 | 7 | 2 |

The compositor executable, shell and Nucleus applications load
`WaylandClientDispatch` through the application frameworks. Its
[interface reference](../../../bindings/wayland/Sources/WaylandClientC/WaylandClientC.h)
to `wl_fixes_interface` requires a client library exporting the 1.24 ABI
at load time, before the first bind. The Swift server modules require
neither C library. External peers negotiate over the socket and use
their own libraries.

Generated output is committed and reproduced with:

```sh
collider generate wayland
```

`wayland.generated-check` requires the committed roots to hold exactly the
generator's output.

## Connection and registry lifetime

Socket adoption consumes the descriptor on every outcome. Peer credentials
and a fresh client identity belong to the connection. Managed clients
observe disconnect through a weak connection reference. A sandbox listener
tags each admitted client before its first request. Revocation prevents
further admissions while existing clients keep their identity. All listeners
share one accept budget per dispatch.

The host watches the scheduler's epoll descriptor. A ready source takes
one bounded turn per round. Partial input, pending output and ordered
registry fan-out resume without waiting on the actor. The scheduler
services storage completions and retires disconnected object tables in
bounded batches. Display shutdown finishes outstanding retirements.

The first descriptor admission in each dispatch samples the soft file
limit and live process usage through a pinned `/proc/self/fd` directory.
Refresh again before admitting a group larger than the remaining credit.
The sample includes non-Wayland owners. A round that only delivers
worker results needs no sample.

The display sets a 32 KiB connection buffer limit. A paused peer can resume
after the 24 KiB reply burst in the conformance suite. The maximum individual
message remains 4 KiB. A peer that fills its socket and queue loses its
connection independently of clients that continue reading.

The directory encodes each advertisement once. Each registry selects
visible entries in groups of at most 16, reserves their advertisement
and byte counts, then substitutes its own sender ID. Visibility decisions
stay local to the batch. Binding checks access again.
Output withdrawal stops new advertisements. Each eligible registry retains
its binding for racing requests until acknowledgement, registry destruction
or disconnect. A registry holds at most 256 disjoint retired ranges.
Individual advertisements also count against client and display budgets.

Named and automatic sockets use exclusive locks, private runtime
directories and inode-checked cleanup. A security listener watches hangup
independently of listen readiness. A positive send retires its attached
rights once, including a partial write. A first failure freezes dispatch,
permits one ordered terminal error and bounds the final flush. Live global
changes and later events share one FIFO per connection.

## Limits and scheduling

A client must satisfy both columns. Charge allocated capacity, including
retired resources, until the last consumer releases it. A request that
would exceed a limit ends only its own connection, with `no_memory`. A
peer that fills its output queue is closed, as is a connection past the
display's count when it is accepted.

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
| Declared pool bytes | 16 GiB | 64 GiB |
| Snapshot bytes, including pending transfers | 256 MiB | 1 GiB |
| SHM operations from admission through completion delivery | 8 | 64 |
| Client file jobs through result disposal | 2 | 4 |
| Client file payload reservations | 64 MiB | 256 MiB |

[Client files](../../../bindings/wayland/Sources/WaylandServer/WaylandFileJob.swift)
use a concurrent blocking queue separate from the SHM threads. Four jobs
preserve the former gamma concurrency. Two per connection leave two
available to other clients. Each owns one received right, a timerfd and
one result slot. The payload allowance permits a 32 MiB replacement while
the previous map remains installed. A profile reserves its declared
length up to 32 MiB. A keymap reserves its input plus the 16 MiB maximum
for sealed output. A gamma operation reserves twelve bytes per sample
position for raw and split channels. These are payload bounds. Native
parser scratch and compiled XKB state are additional to these reservations.
Recheck their [memory cost](../desktop-handoff-qualification.md#callback-ownership-and-failure-checks)
when changing the parser or the limits.

Only the submitting connection pauses request dispatch for a profile or
map. Keep hangup and output interest while paused. Publish the result
before arming the timer for immediate service. Each job consumes a separate
scheduler turn. Five seconds without delivery invalidates the operation
and ends a still-live sender. A blocked worker retains credit through
close even after timeout or display teardown. Resolve the original object
identity before applying a result. Gamma stays unordered so preemption can
run, with one read per controller and a fresh output ownership check.
Keep adopted ramp and keymap credit until replacement or destruction.
A keymap prepared for a different input owner or across a session lock
transition cannot replace the seat's map.

[Xwayland I/O](../../../desktop/compositor/Sources/CompositorXwayland/XwaylandIO.swift)
uses a separate blocking worker and one XCB connection per server.
The actor queues at most 256 commands and acknowledges each event or
result before the worker takes the next one. A property refresh observes
the window instance that requested it. A clipboard conversion observes
its owner revision. Keep policy on the actor and transfer only owned
replies. Timeout, overflow and teardown interrupt the connection through
a duplicate socket without waiting for XCB. A replacement server gets a
fresh queue and delivery slot. See the [handoff checks](../desktop-handoff-qualification.md#callback-ownership-and-failure-checks).

The 24 KiB reply burst needs the 32 KiB queue. The snapshot budget holds
two concurrent 7680 × 4320 images. A pool's declared size is the client's
file, mostly holes for a client such as foot, and no memory of the
display's: the display maps no client pool, and each pool holds one of
its connection's rights. The [qualification record](wayland-server-qualification.md#observed-peaks)
holds what real clients reached. Change a limit only on such evidence, and
exercise both sides of it with a reduced budget.

Descriptors held in pools, jobs, listeners and other protocol resources
count against a process-wide budget that keeps 256 slots below the soft
file limit for other work.

A round visits the sources runnable at its start once. Each gets up to
32 requests, 16 KiB each way, 32 rights and 256 operations, yielding
after 500 µs even with credit left. A 1,024-request burst spans at least
32 turns. A host callback accepts at most 16 connections across all
listeners. Dispatch and opportunistic writes share a deadline of at most
2 ms. Dispatch always gives the first ready source a turn. At the next
callback resume the unfinished round before serving new arrivals or
requeued sources. Blocked sources wait for their dependency. Teardown
gets a separate 500 µs per dispatch for up to 32 slots on each of up to
four retiring connections. Capacity stays charged until it finishes.

## Resource and Handler Ownership

The connection reserves a slot before invoking a constructor. A
`WaylandDispatchBox<Interface>` binds an owner and a typed handler.
A borrowed object recovers its owner only through the original live
identity and interface. Destruction invalidates the identity before
owner teardown. All identities on one connection share a weak link
to their table and its closed state. Removing a slot detaches just its
identity. Closing the table invalidates all identities immediately,
even when retirement spans multiple rounds. A later object at the same
wire number cannot revive the old reference. Semantic storage retained
by a commit or GPU use can outlive the protocol resource.

The object table reserves dense client IDs from 1 and server IDs from
`0xff000000`. A rejected reservation leaves charged storage without
advancing the client namespace. Retirement invalidates lookup before
cleanup and queues `delete_id` only for a live connection's client IDs.
Disconnect stops dispatch immediately. After the outermost callback
returns, teardown visits client then server IDs in ascending order without
sending. Each request snapshots its client's identity and its target's ID
and version.

The display consumes a sync callback ID and immediately queues
`done` followed by `delete_id`. The slot obeys the same namespace and
capacity checks as any client allocation. Nothing can observe a live
callback between those events, so it needs no persistent owner. Earlier
registry batches and their queued events remain ahead of the reply.

Generated factories constrain request handlers at creation. Destroy-only
interfaces allow a default destructor. Construction, binding, publication
and installation each recheck the original handle after calling user code.
A destroyed child cannot reach later callbacks. Dispatch never casts the
handler or consults a global dictionary keyed by resource addresses.

## Isolation Boundary

Server routing and resource ownership remain on the main actor. Generated
server callback types enforce that isolation. Client C callbacks run on
the [connection reactor](../../architecture/nucleus-runtime-architecture.md#presentation-clocks).
The immutable vtable is shared. Each proxy's userdata belongs to one
connection and is checked on entry. Only typed deliveries reach UI policy.

## Verification

Run the host suites and the pinned peer lanes with Collider.

```sh
collider test 'wayland-generator.*' 'WaylandWireTests.*' 'WaylandServerTests.*' \
  'WaylandLoopbackTests.*' 'CompositorWaylandRuntimeTests.*' 'libwayland-*'
collider build 'sanitize.address.wayland-wire.*' 'sanitize.address.wayland-resource-failure.*'
```

The dispatch fixtures drive requests through socketpairs. Ownership tests
cover failed construction, nested destruction, ID reuse, semantic storage
lifetime and typed owner recovery. Generated output verification runs
separately against the checksum-pinned scanner. The independent
[socket peer](../../../desktop/compositor/Tests/Support/WaylandTestSupport/WaylandWirePeer.swift)
builds and parses bytes without production dispatch. [Wayland server qualification](wayland-server-qualification.md)
holds the regression checks, the load cases and the client matrix.
