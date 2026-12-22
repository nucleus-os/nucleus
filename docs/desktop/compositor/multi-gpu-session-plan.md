# Multi-GPU sessions

Status: active. Phases 1 through 4 are complete. Phase 5 is in progress:
display devices open with their first display and close with their
last, read off the main thread, and a GPU's renderer joins and leaves
with its display devices; the lid remains.
Finish before [render concurrency Phase 4](../../graphics/render-concurrency-and-presentation-pipeline-plan.md#phase-4--schedule-outputs-independently-and-split-frame-stages)
builds the execution graph, so the graph starts with one owner per GPU.
The [execution order](../../README.md#compositor-responsiveness-and-display-correctness)
owns the sequence across plans.

## Invariant

One session drives every display connected to its seat. The GPU that
drives a display renders for it, and a composed frame never crosses from
one GPU to another. A display device with no GPU of its own, such as a
DisplayLink dock or vkms, takes a copy from one GPU. A GPU that drives no
display holds no compositor state, so it can sleep. Clients choose their
own GPU. The compositor tells each surface which GPU reads its buffers.

Today a session renders on one GPU. The [display topology](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DisplayTopology.swift)
lists every display device of its seat, and [bring-up](../../../desktop/compositor/Sources/RenderServerRuntime/CompositorBringup.swift)
opens one render node and every display device that GPU renders for: its
own and each that copies from it, such as a DisplayLink dock beside the
panel. On a laptop whose panel hangs off the integrated GPU and whose
HDMI port hangs off the discrete GPU, a monitor on that port stays dark,
and the session log names it.

| Topology | Session |
| --- | --- |
| The integrated GPU drives the panel and every port | One GPU renders everything. |
| Panel on the integrated GPU, HDMI on the discrete GPU | Each GPU renders its own displays. The discrete GPU sleeps while its port is empty. |
| A switch moves the panel between GPUs | The panel leaves one GPU and arrives on the other, as a moved cable does. |
| An external GPU with its own monitor | It renders that monitor and leaves with its cable. |
| A DisplayLink dock beside the panel | The dock copies frames from the boot GPU, or from the GPU named with `--render-device`. |
| A GPU named to render for another GPU's display | Refused at startup, as today. |

Each GPU keeps what it shows: imports, uploads, snapshots, glyphs,
pipelines and staging. A window shown on two GPUs costs both. Client
content crosses between GPUs only as a client buffer both can read, or
as the single image Phase 4 carries when a window moves.

## Testing without a laptop

Every phase checks its correctness without a laptop, from four kinds of
evidence.

| Evidence | Stands in for |
| --- | --- |
| Synthetic device lists | Every topology in the table, for discovery and its refusals |
| vkms devices in the KMS tier | A display device without a GPU, such as a dock, and its connectors arriving and leaving |
| Two Vulkan devices on one GPU in the `gpu-drm` lane, one narrowed to linear layouts | Two GPUs that share only buffers, one refusing the other's tiled layouts as a discrete GPU refuses an integrated GPU's |
| A second GPU with a monitor or a display emulator plug | A discrete GPU and its port: real scanout, hotplug by pulling the plug and the session releasing that GPU |

A virtual or emulated display judges correctness only. Measure on the
physical displays each GPU drives, under the
[measurement rules](../../graphics/render-benchmarking.md#acceptance-and-reporting).
vkms connectors have no panel type to set, so fixtures stand in for the
panel under a lid. Only a laptop shows a discrete GPU suspending and
waking, a hotplug while it sleeps, the panel and its lid, and an
integrated GPU of another vendor with games rendering on the discrete
one. Only a DisplayLink dock shows its driver. Keep those cases open under
[GPU placement](compositor-hardware-qualification.md#gpu-placement)
until such hardware runs them. A phase closes on the rest of its gate.

## Phase 1 — Describe every display device the seat offers

Replace the one display and render pair with a device topology computed
before the seat is taken. It lists each GPU with a primary node and its
connected displays, each display device without a GPU and the GPU that
copies for it. It lists a GPU that drives no display without opening it
beyond counting its connectors. Keep the refusals the
[device rule](../../architecture/nucleus-runtime-architecture.md#devices-and-seats)
makes and their messages.

Redefine the device flags around the topology. `--display-device` may
repeat and limits the session to the named display devices.
`--render-device` names the GPU that renders for displays without a GPU
of their own, and a session with none of those refuses it. Otherwise the
boot GPU among those driving displays takes that role. Remove the
ambiguity error, since every GPU with a display will render.

Until Phase 3, bring-up drives the GPU the current policy takes. It logs
each connected display it leaves dark, naming the connector and its GPU.

**Gate.** Resolve each row of the topology table from synthetic
candidates, with an unreadable primary node, a display device outside the
seat and repeated or conflicting flags. A KMS session resolves the same
devices as before. On a machine with a display on each of two GPUs, the
log names the dark one.

**Complete.** [`DisplayTopology`](../../../desktop/compositor/Sources/CompositorRendererLinux/drm/DisplayTopology.swift)
resolves the seat's display devices from libdrm's list, the `ID_SEAT` udev
assigns each primary node, and the connected connectors of the seat's own
devices; another seat's are never opened. A device udev has not yet
processed belongs to no seat. Bring-up drives the first named device, or
else the first GPU's own with a connected display, the boot GPU's first,
and logs the topology and each dark display with its connector and GPU.
The refusals name the GPU that drives the display, as the device rule
requires, and now advise leaving `--render-device` out. `nucomp session`
and `collider run` take `--display-device` repeatedly, and
`SessionConfiguration.displayDevicePaths` carries the list.

**Gate evidence.** `DisplayTopologyTests` resolves every row of the
topology table, an unreadable primary node, devices of another seat or of
none, and named devices repeated, unknown or conflicting with
`--render-device`, in run `20261221T092544.436Z-3566546708` beside the
session configuration and supervisor tests. The KMS tier's 96 tests pass
in run `20261221T091810.213Z-2847519861`. Each session there logs its vkms
device on the test seat without a GPU, copied from `renderD128`, and
drives it, as before. The `gpu-drm` lane passes in run
`20261221T092621.143Z-202545981`. The second GPU here drives no display,
so the log naming a dark display on real hardware stays open under
[GPU placement](compositor-hardware-qualification.md#gpu-placement) until
a monitor or display emulator plug is connected to it.

## Phase 2 — Drive several display devices from one GPU

Give each display device its own [display owner](../../../desktop/compositor/Sources/CompositorRendererLinux/DRMDisplayDevice.swift)
on its own thread, with its planes, cursor, commits, flips and modesets.
One render owner serves the outputs of its GPU and of the display
devices it copies for. An output's identity includes its display device,
because a connector object ID is unique only within one. The seat opens each
primary node. A pause disables every device's outputs together and a
resume restores them in one pass. Shutdown waits for each display
owner's last flip within the existing bound.

Extend the [session harness](../../../integration-tests/session/Sources/SessionTestSupport/TestSession.swift)
and `tools/session-testing` to build two vkms devices for one session.
Neither has a GPU, so both copy from the lane's GPU.

**Gate.** In the KMS tier, start a session on two vkms devices. Present
on each, hold one device's flips while the other's advance, unplug a
connector of one, pause, resume and stop, leaving nothing behind. Drive
a monitor and a DisplayLink dock together where a dock is available.

**Complete.** Bring-up opens every display device the session's GPU
renders for, its own and each that copies from it, through the seat, and
the presenter gives each a display owner on a thread named
`display-<card>`. One renderer keeps each device's scanout allocation and
GEM handles, and scans clients out only on a device that shares its GPU.
An output ID packs the device's place beside the connector object ID,
which repeats across devices. A proposal plans every device or none.
A configuration tests each device's part before any device applies its
own, and a device that fails after another applied leaves that one's new
outputs stale for the reconcile that follows. A pause waits for every
device's outputs to disable, a resume restores capabilities on every
device and attaches all outputs in one pass, and shutdown ends every
display owner. A lost display device names itself as it ends the session.

**Gate evidence.** In run `20261221T172909.444Z-3748551300` on the RTX
4090, the KMS tier's 97 tests pass. Among them, a session on two vkms
devices of one and two connectors presents on both. It keeps
presenting on the first while the second's display thread is stopped
and flips nothing, and resumes the second once that thread goes on.
When one of the second device's connectors is unplugged, its window
moves, the remaining outputs present, and the session stops with both
devices removed. The KMS tier's seat never pauses, so the `gpu-drm`
lane in the same run covers pause and resume on the presenter. One
renderer drives the lane's virtual display and vkms's default device,
whose connector object IDs repeat. One device holding its frame holds up
none of the other's flips. A pause disables both devices' outputs, and
a resume attaches all of them again in one pass. A monitor with a
DisplayLink dock stays open under [GPU placement](compositor-hardware-qualification.md#gpu-placement).

## Phase 3 — Render on every GPU that drives a display

The session renders on its primary GPU and on every GPU that renders for
a connected display. Each has a [render owner](../../../desktop/compositor/Sources/CompositorRendererLinux/RendererDevice.swift)
of its own, with its own device, Graphite context, imports and display
devices. A GPU with no connected display stays idle until Phase 5 follows
displays as they arrive. Every scene publication goes to each render
owner, whose lease on it outlives any other reader. A render owner holds
a client surface's content only while a frame of its own outputs draws
it: it imports the surface's DMA-BUF, or uploads its SHM image, when its
outputs first draw the surface, and lets go when none does. Identical
GPUs share one [pipeline cache](../../../backends/vulkan/Sources/RendererVulkan/VulkanPipelineCache.swift)
file, since their driver compiles the same pipelines. Each store writes
a temporary file of its own and replaces the cache whole, so renderers
in one process never write the same file at once.

The server keeps each GPU's device facts. The
[render service](../../../desktop/compositor/Sources/CompositorRenderRuntime/DesktopRenderService.swift)
refuses at once a DMA-BUF in a layout no GPU samples. It hands any other
to every render owner under one attachment, so its client hears at most
one refusal and gets the buffer back once, after its last reader lets
go. A GPU that does not sample the buffer's layout shows the image
Phase 4 carries to it, and a new buffer may take any layout some GPU
samples. A probe asks the GPUs that sample the layout in turn,
the primary GPU first. SHM staging lives in the primary GPU's memory,
which every GPU imports, and each GPU uploads from the one
[snapshot](../wayland/swift-wayland-architecture.md#shm-snapshot-ownership)
the Wayland display owns. [Client synchronization](../../../desktop/compositor/Sources/CompositorServer/ClientSynchronization.swift)
keeps the primary GPU's node. It waits for acquire points on the CPU, so
every GPU reads the sync files it hands over.

A frame copy and a screen capture read the output's own GPU. A window
capture reads the GPU of the surface's main output, or the primary GPU
when nothing shows it, and names that GPU's device and layouts to its
client. Each GPU whose outputs show a closing or resizing window takes
its own picture of it, and the snapshot fails only when none could.
[Desktop observation](../../../desktop/compositor/Sources/RenderServerRuntime/DesktopObservation.swift)
names each output's render and display devices.

The [two-renderer fixture](../../../desktop/compositor/Tests/CompositorRenderRuntimeTests/TwoRendererTests.swift)
needs no second GPU. Two render owners on the `gpu-drm` lane's GPU each
drive a virtual display of their own, side by side, and share only
DMA-BUFs. The second samples linear layouts alone, as a discrete GPU
reads an integrated GPU of another vendor.

**Gate evidence.** In run `20261221T185447.549Z-2793861422` on the RTX
4090, the `gpu-drm` lane's 99 tests pass, the fixture's among them. A
linear DMA-BUF on the first output imports on its renderer alone.
Spanning both outputs, it imports on the narrowed renderer too, and each
renderer takes its own picture for a snapshot shown on both. Moved onto
the narrowed output, the next buffers import there alone, and each
earlier buffer goes back to its client once, after both renderers let
go. A tiled buffer spanning both imports on the first renderer alone. On
the narrowed output alone nothing imports it, until the surface returns
to the first output. SHM images upload on each renderer whose output
shows them. A probe tries the renderers that sample a layout, and a
buffer in a layout neither samples is refused and returned in a later
turn. Neither renderer reports a Vulkan validation error. In run
`20261221T190508.373Z-1919581222` the KMS tier's 97 tests pass on one
GPU. Windows of each kind on a display of each of two GPUs, with resource
counts back at their baseline, stay open under
[GPU placement](compositor-hardware-qualification.md#gpu-placement)
until a display is connected to a second GPU.

## Phase 4 — Allocate client buffers for the GPU that reads them

[Surface feedback](../../../desktop/compositor/Sources/CompositorWaylandRuntime/Dmabuf.swift)
names as main device the GPU of the output that shows most of the
surface. A surface not yet shown takes its window's, layer's or lock
surface's own output. After any scanout tranche, a surface on outputs of
several GPUs first gets the main GPU's layouts that every other GPU also
samples, then all the main GPU's layouts. The default feedback names the
primary output's GPU, so a new client renders there. Feedback is
recomputed at frame dispatch and resent only when it changed, under the
stability rules of display composition Phase 2. A window in motion,
easing to a frame of its own, keeps the GPUs it had, so crossing another
GPU's output costs its client no pool. A drag follows the pointer, is
not in motion and passes through the spanning tranche.

A [carried image](../../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfaceCarriage.swift)
covers a GPU whose outputs show a surface but that samples neither its
newest buffer nor an image carried to it earlier: the surface reached
its outputs, or a commit switched to a layout it does not sample. A GPU
that samples the buffer copies its image once into linear host memory
every GPU imports, after the client's acquire fence, and keeps the
buffer's attachment until the copy completes. The GPU shows that image
until the client commits a buffer it samples. One client image is copied
per move, never a composed frame, and a client that never commits again
still has its image carried. An image that arrives after newer content
is dropped. If no GPU that samples the buffer can copy it, the surface
shows nothing there until its client commits. A client that keeps
drawing in a layout a GPU showing it does not sample leaves that GPU on
the carried image. After 30 such commits the compositor logs that it
ignores feedback.

Nucleus's [client stack](../../../platforms/linux/window-client/Sources/WindowClientRender/WaylandBufferPresenter.swift)
renders on the GPU its default feedback names. For a surface whose
feedback names only another GPU, it renders each frame in its own
layouts and copies it into linear memory it exports, which that GPU
samples, as Mesa's Vulkan WSI does.

**Gate evidence.** In run `20261221T210336.787Z-4118366384`, the Wayland
suite's 315 tests pass. Its fixtures give two GPUs their own tiled
layouts and a shared linear one. Each
placement gets the feedback of its GPUs, a window across the boundary
gets the spanning tranche, and an unchanged placement resends nothing. A
window in motion keeps its GPUs, and a new client is sent to the primary
output's GPU. A jump to the other GPU's output carries one image of an
idle client's buffer, and crossing back and forth carries no more. A drag
across the boundary carries at most one, and a client ignoring feedback
leaves the carried image and its stale commits counted. In run
`20261221T211054.699Z-3101464586` on the RTX 4090, the `gpu-drm` lane's
99 tests pass. Its two-renderer fixture shows a tiled buffer
on the narrowed renderer's output alone. That output draws nothing until
the first renderer carries the image, and its frame then reads it. A
linear commit replaces it, and the tiled buffer goes back once. An image
carried after the client's next buffer is dropped, and neither renderer
reports a Vulkan validation error. In run
`20261221T210414.148Z-2389376610` the KMS tier's 97 tests pass on one
GPU. The client stack's layout choice passes its tests. Its copy runs
only when a surface's feedback names another GPU, which no lane here
produces. Moving idle and animating
windows of each client stack between two GPUs' outputs, and measuring the
client's added copy and the carried image's delay, stay open under
[GPU placement](compositor-hardware-qualification.md#gpu-placement)
until a display is connected to a second GPU.

## Phase 5 — Follow GPUs and displays as they come and go

Watch udev for DRM devices and connectors on every GPU in the seat.
Probe only the GPU a uevent names, and never on the main thread. Before
this phase any DRM uevent, even a virtual display's on another seat,
made the compositor probe every connector of its GPU on its main thread,
which nvidia-drm's GSP firmware path held for up to about 110 ms. Open
a GPU's render and display owners when its first display connects.
Release them, with every import, cache and descriptor, when its last
display leaves, so the GPU can suspend. A switch or a cable moved
between GPUs is a display leaving one GPU and arriving on another. Move
windows under the existing output removal rules and resend feedback.

Removing an external GPU loses that device, under
[display composition Phase 3](display-composition-plan.md#phase-3--restore-idle-windows-after-renderer-loss).
Its outputs go and its imports are dropped without waiting for a device
that is gone. Clients' releases complete and the other GPUs keep
presenting. A GPU that arrives later joins without disturbing running
outputs. Never poll a sleeping GPU for connectors. Where a driver cannot
report a hotplug without staying awake, record the cost.

Handle the lid, which nothing does today. Read it from libinput's switch
events. Closing it while another display is connected disables the
internal panels, the eDP, LVDS and DSI connectors, and moves their
windows. Opening it restores them. With no other display, leave the lid
to logind. A panel that was its GPU's last display releases that GPU as
above.

**Gate.** In the KMS tier, a vkms device whose connectors start
disconnected lights when one connects. When its last one leaves, the
session closes the device's node, and the next connection reopens it.
Fixtures close and open the lid with panels and external displays on
each GPU, and inject the loss of one GPU while the other presents. With
a display emulator plug on a second GPU, pulling it leaves no compositor
descriptor on that GPU's nodes, and plugging it back lights the display,
while every output animates. Resource counts return to their baseline.
On a hybrid laptop, the discrete GPU's `power/runtime_status` reaches
`suspended` after its last display leaves, and connecting a display wakes
it. Closing the lid with an external monitor on either GPU disables the
panel. Unplug and replug an external GPU while every output animates. The
other outputs miss no flip attributable to the removal.
