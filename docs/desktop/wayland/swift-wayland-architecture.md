# Swift Wayland Architecture

## Invariant

`swift-wayland` provides generated, statically `MainActor`-isolated Wayland
server request dispatch and client event dispatch over real libwayland objects.
Every owned server resource binds one typed handler box at creation. Dispatch
performs no isolation laundering, dynamic handler cast, or global resource-table
lookup.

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

Collider independently enumerates argument layouts from the same XML for
`WaylandWireTests`. A test-only libwayland server receives each encoded
request on a socketpair and echoes its arguments as an event. The Swift
decoder checks the reply. Distinct memfd contents verify descriptor order.
The AddressSanitizer lane also exercises arbitrary fragments and mutations.
The desktop still dispatches through libwayland during the migration.

## SHM snapshot ownership

The Swift server candidate reads checked rows into a fixed-size
[destination](../../../swift-wayland/Sources/WaylandServer/WaylandShmSnapshot.swift).
One worker writes it, zeroes padding and publishes only a complete image.
Each storage thread starts a [copier](../../../swift-wayland/Sources/WaylandShmWorker/Worker.swift)
on its first read. The compositor maps only its own size-sealed snapshot,
read-only. Send both descriptors over a private packet socket. A lifetime
token identifies each mapping within that copier. Retire it on migration
or final release. Keep at most one source and two destinations mapped per
copier. Remap a growing source before touching the new extent.

Check the file before dispatch and its extent again after copying. A
shrink within the last page can return zeros without a fault. A missing
page raises SIGBUS in the copier alone. On a failed handoff, lost reply
or timeout the [reader](../../../swift-wayland/Sources/WaylandServer/WaylandShmReader.swift)
stops and reaps the copier before returning the failed transfer. The next
read starts a fresh process. Never retry a partial image.

The actor lends read-only pixels. Client buffer release can precede the
last reader of the snapshot. The worker reservation and every scene,
cursor or renderer holding the snapshot keep its charge alive.

The worker group caches at most two idle destinations per connection.
Each stays charged at full capacity and reserves a descriptor slot.
Allow 64 slots per connection and 512 per display. Reuse
requires the same connection and byte count. Admission reclaims idle
slots under pressure. Disconnect and scheduler shutdown drop idle slots
and prevent later returns from repopulating the cache.

An idle slot can supply unchanged rows only when its last successful
[generation](../../../swift-wayland/Sources/WaylandServer/WaylandShmUpdate.swift)
is one of the same surface's two preceding attachments with the same
layout and mapping. At commit, project [damage](../../../compositor/compositor-core/Sources/NucleusCompositorWaylandRuntime/SurfaceShmDamage.swift)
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

The production library server still accesses mapped rows under
libwayland's actor-scoped guard. The candidate tests supply the Swift
buffer owner on a retained wire reference until the server switch.

## Generated Surface

`SwiftWaylandGen`, the standalone package in `swift-wayland/generator`,
generates the server request structures, client listener
mirror structures, Swift descriptors, trampolines, and request vtables from the
vendored protocol XML. Generated C callback fields carry the Swift
`@MainActor` attribute, so their Swift function types preserve actor isolation.
Generated Swift trampolines are `@MainActor @Sendable @convention(c)` functions
and use incoming arguments directly.

Client listener mirrors are generated in the same protocol order as
wayland-scanner's listener structures. Compile-time size assertions and
end-to-end loopback tests protect their ABI agreement.

Core interfaces come from the distribution's libwayland, which may be older
than the vendored `wayland.xml`; extension interfaces are the package's own,
generated at the XML's version. The XML is the newest libwayland release, so
every core request and event exists in the generated code wherever it runs,
and each interface offers the lower of its XML version (`protocolVersion`)
and the loaded libwayland's `wl_interface` version (`maximumVersion`): a
global never advertises above it and a client never binds above it. On
Ubuntu 26.04's libwayland 1.24, `wl_surface` stops at version 6 and
`get_release` is never reached; on a 1.26 system it is offered and works.

Nothing generated depends on the installed headers' version. Client requests
marshal through `wl_proxy_marshal_flags` and server events post through
`wl_resource_post_event`, both by opcode, from non-variadic façades generated
from the XML; request and event tables are first-party structures. A core
listener is asserted to be a prefix of the generated mirror, since protocols
only append events. The build uses Ubuntu's libwayland (`libwayland-dev`,
`libwayland-bin` for `wayland-scanner`), which generates only the extension
protocols, because libwayland provides the core interfaces.

Code above this layer never branches on a libwayland version. A global states
the highest version it implements and registration clamps it; a handler asks
its bound resource what it supports (`supports<Message>`), and only typed
resources send events, after checking that the client bound a version that
carries them. No raw-resource sender exists.

Every version path runs in CI. The default Linux tests run against Ubuntu's
libwayland. The `collider test 'libwayland-current.*'` lane repeats the
wire, loopback and compositor Wayland runtime suites with the
[pinned release](../../../collider/internal/wayland/current.go) loaded in its place,
and the verification sweep includes it. Moving the vendored `wayland.xml` to a
new release moves that pin with it.

Generated output is committed and reproduced with:

```sh
collider generate wayland
```

`wayland.generated-check` requires the committed roots to hold exactly the
generator's output.

## Connection and registry lifetime

The display assigns a monotonically increasing identity to every connection
in its client creation listener, including connections accepted by libwayland.
The client owns the record through the last resource destructor. Security
contexts attach before dispatch and expire in the client user-data destructor.
A recycled address or file descriptor never restores authority.

Adoption consumes a move-only socket on every outcome. Ownership passes
to libwayland once client creation succeeds. If later listener installation
fails, destroying that client closes the socket. A managed client observes
disconnect through its listener. Display teardown detaches each managed
client before destroying it so cleanup works after weak references clear.

The display sets a 32 KiB connection buffer limit. A paused peer can resume
after the 24 KiB reply burst in the conformance suite. The maximum individual
message remains 4 KiB. A peer that fills its socket and queue loses its
connection independently of clients that continue reading.

Output withdrawal stops new advertisements. The router holds the registration
for clients present and eligible at withdrawal, so an in-flight bind creates
a releasable resource without publishing state. Disconnecting the last such
client releases the registration. A client can retain at most 256 withdrawals.
The server closes a connection that would exceed that limit.

## Resource and Handler Ownership

Every generated server interface has a unique process-lifetime request-vtable
address, including interfaces with no requests. `WaylandDispatchBox<Interface>`
holds the resource owner and the statically resolved request handler. The box is
installed as `wl_resource` user data and released by the resource's single
destroy callback.

Resource identity is established with `wl_resource_instance_of` using the
interface descriptor and that interface's request vtable. A borrowed object can
recover an owner only after this identity check succeeds. Foreign resources,
resources of another interface, and libwayland-owned objects cannot be mistaken
for first-party resources.

Generated factories constrain request handlers at creation. Destroy-only
interfaces allow a default destructor. Construction, binding, publication
and installation each recheck the original handle after calling user code.
A destroyed child cannot reach later callbacks. Dispatch never casts the
handler or consults a global dictionary keyed by resource addresses.

## Isolation Boundary

Wayland routing and resource ownership are main-actor state. Isolation is part
of generated callback types rather than asserted dynamically in every callback.
Generated dispatch contains no `MainActor.assumeIsolated` wrapper and no
`nonisolated(unsafe)` argument rebinding.

The compositor and its tests use typed resources. The current server
implementation still routes through libwayland. Application-side native
proxies remain independent of the server and communicate over the socket.

## Verification

Run the host suites and the pinned peer lane with Collider.

```sh
collider test 'wayland-generator.*' 'WaylandWireTests.*' 'WaylandServerTests.*' \
  'WaylandLoopbackTests.*' 'NucleusCompositorWaylandRuntimeTests.*' 'libwayland-current.*'
collider build 'sanitize.address.wayland-wire.*' 'sanitize.address.wayland-resource-failure.*'
```

The dispatch fixtures drive requests through socketpairs. Ownership tests
cover failed construction, nested destruction, ID reuse, semantic storage
lifetime and typed owner recovery. Generated output verification runs
separately against the declared Linux scanner.
