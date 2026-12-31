# Desktop handoff qualification

Each source publishes state before waking its consumer. A wake carries no
authority to release storage. A waiting owner must be able to distinguish
work, a terminal failure and shutdown. Use the
[execution order](../README.md#compositor-responsiveness-and-display-correctness)
and [responsiveness procedure](../graphics/render-benchmarking.md#desktop-responsiveness).

## Current routes and waits

| Route | Owner and current synchronous work | Outstanding work and migration |
|---|---|---|
| Pointer and key | LinuxHostReactor owns the compositor's polls and timer. The input source reads libinput when its descriptor is readable and acquires owned records into a queue of 256, 32 of them reserved for transitions. The main actor serves up to 64 records a turn before client requests, seat policy chooses focus and the Wayland server queues the event. A turn that leaves input waiting takes the next at once. The application connection dispatches input before drawing. | Acquisition shares the reactor with external I/O; [input acquisition](#input-acquisition) records the placement. Rendering and display commits each run on their own thread. Bound cursor service in desktop Phase 5. |
| Surface commit | WaylandScheduler owns one epoll registration per token and one ready entry per source. Service is ordered per connection. A round gives a source one turn, up to 32 requests, 16 KiB each way, 32 rights and 256 operations. A 500 µs turn and the shared dispatch deadline are cooperative checks between operations. | Blocking file work and XCB calls run on separate workers. A runnable tail self-signals. Input, write capacity, storage and acquire waits depend on actual readiness. |
| Render demand | A decode worker publishes under its condition, unlocks, then sets one pending bit. No bytes or rights travel with the bit. The main actor claims it on an explicit reactor wake. A frame drains up to 16 completions and uploads up to four, allowing one oversized upload to progress. | Remaining ready or deferred work requests a turn. Running jobs alone do not. The queue limits generations and bytes through recording submission. Render ownership must still account for decoder scratch, retained source descriptions and shutdown joins. |
| Output change | The reactor delivers hotplug to the actor. OutputTopology applies one change at a time and awaits the renderer's buffers and the display's modeset between turns. DRM retains accepted work through the flip or device close. | The renderer allocates buffers and submits GPU work on its own thread, and the display applies modesets on another. Connector enumeration and its driver waits still share the actor. |
| Frame copy | The actor admits a copy against a shown frame. GPU retirement precedes delivery. SHM workers own file access, while the actor owns the ticket, release and reply. | Include copies accepted after replacement in the last reader. Test revocation independently of completion through desktop Phase 6. |
| Lock and stop | The session supervisor owns service lifetime. The compositor owns visibility, lock transitions, seat disable acknowledgement, output retirement and closing the reactor. | The display can owe a flip after disable. Desktop Phase 6 must bound shutdown including joins and delayed service callbacks. |

## Boundary review

Collider's [compiler flags](../../collider/internal/framework/compile.go)
apply strict memory safety diagnostics to first-party Swift modules,
including the generated Wayland dispatch and external consumer builds.
Separate package builds use their own flags. C, C++, driver internals,
explicit unsafe operations, non-owning callback contexts and unchecked
conformances require independent evidence. UBSan covers supported native
operations. It does not instrument Swift on Linux. Reconcile each change
against these owners and [sanitizer lanes](../collider/ci-architecture.md#sanitizer-lanes).

| Input and authority | Checked representation, rejection and last use | Verification and remaining assumptions |
|---|---|---|
| WaylandWire and WaylandServerDispatch, peer bytes and rights | The framer checks header and size before typed decode. Generated handlers use interface signatures. Connection queues own unused rights through disconnect. A protocol error ends that connection. | Replay the [wire corpus](../collider/ci-architecture.md#sanitizer-lanes), compare generated layouts with the independent C oracle and run WaylandResourceOwnershipTests under ASan. |
| WaylandClientDispatch, libwayland listener userdata | The proxy pins its listener context and connection. Borrowed arrays end with the callback. Destroy or invalidate the proxy before dropping the context. | Run the three libwayland lanes. Recheck native reentry on proxy invalidation with each generator change. |
| WaylandServer, mutable SHM and worker callbacks | Validate format, extent, stride and account credit. The copier isolates truncation faults. An immutable destination remains charged through its final reader. The worker takes one retained thread context. Cancellation revokes delivery, while retirement waits for the worker. | Exercise truncation, late returns and cancelled snapshots. An injected write failure now verifies independent scheduler readiness and retirement. See [SHM ownership](wayland/swift-wayland-architecture.md#shm-snapshot-ownership). |
| CompositorInput, libseat and libinput | The seat pins heap listener storage until native close. Main actor dispatch owns device opens, libseat release and disable acknowledgement. Only released input descriptors pass to the close queue. | SeatSessionOwnershipTests cover failed open, deferred acknowledgement, bounded close and drain. Check native thread affinity before moving acquisition. |
| CompositorXwayland, XCB replies and transfer pipes | Property and target limits constrain selection data. Each direction allows 16 transfers with one 64 KiB piece each. Timeout and teardown close pipes. | Run XwaylandPropertyTests and XwaylandSelectionContentTests. Exercise held setup and reply cancellation with XwaylandProcessSecurityTests and run XwaylandTests in virtual KMS. |
| LinuxDBus and LinuxAccessibility, remote calls | AtSPIWireContract checks the member signature. The bus owner keeps pending calls, registrations and subscriptions alive while sd-bus borrows contexts. Slot release ends the borrow. | DBusConnectionTests and AtSPIWireBoundaryTests cover ownership and numeric boundaries. Recheck cancellation inside callbacks on owner changes. |
| CompositorWaylandRuntime, capture destination | Screencopy checks the advertised layout and active generation. Cancellation invalidates delivery. GPU, storage and scanout readers retain separate uses. | Run the capture and rejection cases in virtual KMS and the [hardware matrix](compositor/compositor-hardware-qualification.md#display-composition-scenarios). |
| RendererVulkan and CompositorRendererLinux, external planes and KMS callbacks | Check layout and duplicate the borrowed descriptors before import. Refuse failed imports. Ignore stale flip cookies even when a replacement reuses the CRTC. | DmabufLayoutValidatorTests, NucleusVulkanDmaBufTests, DrmEventsTests and DrmOutputTests cover imports, full-width dispatch and retirement. Repeat replacement on hardware. |
| Renderer, decoded raster | Decode workers publish immutable pixels. The owner checks handle and generation before upload. DecodedImage assumes immutable pixels. ImageDecodeCompletion derives sendability. | ImageDecodeQueueTests and ImageResourceManagerTests cover cancellation, stale results, exhaustion and recovery. GainmapImageTests checks auxiliary storage. Measure unique physical backing separately. |
| RenderServerRuntime and LinuxReactor, producer notifications | A single render demand holds no native reference. The control descriptor stays under one lock until close. A pending continuation can be resumed independently of the failed descriptor. | LinuxReactorFaultModelTests inject read and write failure. The Linux and render server thread harnesses exercise descriptor recycling, publication and close. |
| SessionSupervision and shell, child status and authentication | A readiness packet belongs to one channel. Process and shell generations control admission. PAM calls stay in the helper process. | SessionReadinessTests and the lock and restart cases cover progress. Recheck helper cancellation and secret disposal before the shutdown gate. |

### Callback ownership and failure checks

- [ControlRecordingRing](../../desktop/control/Sources/ControlTransport/ControlRecordingRing.swift)
  checks dimensions, stride, page rounding, slot count and total size.
  Require fixed-size seals before checking the exact extent. Only aligned
  header words carry atomic state. The server excludes its own in-flight
  writes independently of those words. The reader checks frame indices
  before exposing rows. ControlTransportTests covers shrink, growth,
  substitute storage, invalid geometry and the normal writable mapping.
- [ColorManagement](../../desktop/compositor/Sources/CompositorWaylandRuntime/ColorManagement.swift)
  checks a readable seekable profile range up to 32 MiB. [InputXkb](../../desktop/compositor/Sources/CompositorInput/InputXkb.swift)
  accepts at most 16 MiB for a virtual keymap. Workers read private
  bytes, prepare the RGB matrix and transfer curve or compile a private
  XKB context, state and sealed map. A map transfers once to the actor.
  [GammaRampReader](../../desktop/compositor/Sources/CompositorWaylandRuntime/Gamma.swift)
  checks a regular file against three channels of 16-bit samples.
  All three use the [file reservations](wayland/swift-wayland-architecture.md#limits-and-scheduling)
  through delivery. Run ColorManagementTests, VirtualKeymapTests,
  GammaControlTests, WaylandProtocolConformanceTests and
  WaylandResourceOwnershipTests.
  Hold the descriptor through timeout, disconnect and reactor teardown.
  Check credit before unblocking the worker and after its result retires.
  Preempt a gamma controller in the request batch or remove and restore
  its output. Revoke a keyboard or cross both lock boundaries during map
  preparation. Reuse a resource ID before consuming the original result.
  Replay the
  [profile workload](../graphics/render-benchmarking.md#wayland-session-delivery)
  after changing scheduling or storage.
- In the optimized Swift 6.4.4 suites, run `20261217T055024.481Z`, a
  32 MiB matrix profile raised process peak RSS from 52,096 to 85,376 KiB
  and produced the same compact transform as its unpadded equivalent.
  A 16 MiB whitespace-padded keymap raised peak RSS from 27,272 to
  43,912 KiB and produced a 35,412-byte sealed map. Run the maximum
  fixtures separately for attribution if another test sets a larger peak.
  These are process high-water marks including fixture and parser, not
  limits on parser scratch or adversarial grammar expansion. Only the
  trusted synthetic input connection can submit a keymap that is read.
- [PipelineWarmup](../../backends/skia/Sources/Renderer/render/PipelineWarmup.swift)
  transfers one worker retain on successful creation. It records through
  a private recorder, joins before disposal and shares the native context.
  Verify GPU teardown and failed start on recorder changes. [VulkanRenderGPU](../../backends/vulkan/Sources/RendererVulkan/VulkanRenderGPU.swift)
  lends extension strings only during context creation. Its retained
  device owner survives all Graphite users. VulkanPresentation's raw
  instance and physical device identities convey no independent ownership.
  Rerun GPUReleaseOrderTests before changing either lifetime.
- [XwaylandIO](../../desktop/compositor/Sources/CompositorXwayland/XwaylandIO.swift)
  owns one blocking worker per X server. The worker connects, interns
  atoms, discovers extensions, flushes and closes XCB. The compositor
  polls the other end of a nonblocking socket pair. It may enqueue 256
  commands while X stalls. At capacity or on a five-second X call timeout,
  interrupt the socket through its duplicate, release the generation and
  let the worker disconnect. Never join it on the actor. A fresh channel
  has no delivery slot or command queue in common with its predecessor.
  The readiness pipe and diagnostic sink stay with XwaylandProcess.
  Its detached reaper escalates from SIGTERM to SIGKILL.
  Withhold setup and atom replies, then overflow the command queue. Also
  fill the send socket before setup and require the watchdog to interrupt
  the blocked writer without draining its peer. Run SurfacePairingsTests
  for reused identities and the session Xwayland tests for restart, focus,
  mapping and bidirectional clipboard transfer.
- [XwaylandPropertyIO](../../desktop/compositor/Sources/CompositorXwayland/XwaylandPropertyIO.swift)
  batches fourteen cookies on creation, each at most 64 KiB, or fetches
  one tracked property. Skip missing and incomplete replies. The worker
  transfers sole ownership of XCB allocations to one delivery. The actor
  checks the exact surface identity and applies the batch before another X
  event can run. The single acknowledged delivery serializes revisions and
  XID reuse. Cursor replies transfer the picture with its hotspot. Clipboard
  conversion uses a new target window per owner and a new requestor per
  transfer. Reject superseded source revisions and expired transfers before
  applying a result. Limit the offer to 64 names of at most 255 bytes each.
- [ClientTransfers](../../backends/vulkan/Sources/RendererVulkan/ClientTransfers.swift)
  keeps staging storage with the submission until its fence signals.
  Retiring a surface moves its texture out of the live table. Require
  both zero outstanding writers and the last sampling serial before
  disposal. The teardown fence wait follows Graphite teardown and can
  block indefinitely. The [render owner](#render-and-display-owners) has that device wait.
- [OutputRecording](../../desktop/compositor/Sources/RenderServerRuntime/CompositorRuntime+Recording.swift)
  claims a ring slot before asking for a copy. If no slot is free it
  retries after a render pass. A delivery carries a slot, frame and
  presentation. Watch overflow stops the recording. Never infer GPU
  retirement from loss of the control socket. Check recording while
  tiling and revocation in FrameCopySchedulerTests.
- [Render demand](../../desktop/compositor/Sources/RenderServerRuntime/CompositorRenderWakeSink.swift)
  has one pending bit across all workers and no payload. The lock covers
  only its three-state transition. Release it before reactor notification.
  The actor claims demand before draining work. Exercise publication
  between that claim and eventfd consumption in the thread harness.
  Check actor isolation after resumption. This channel requires no stable
  OS thread. Keep thread affinity checks with adapters that require one.
- [SeatSession](../../desktop/compositor/Sources/CompositorInput/InputSeatSession.swift)
  lends its address to libseat with a heap listener. Test failed open,
  deferred disable and exactly one release. [Libinput](../../desktop/compositor/Sources/CompositorInput/InputLibinput.swift)
  retains the seat while the native context can call its restricted open
  and close functions. Unref the context before releasing the interface.
  Neither borrow permits another executor to dispatch concurrently.
- [DrmEventPump](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmEvents.swift)
  gates the synchronous libdrm read on readiness. The trampoline borrows
  the runtime token and assumes main actor isolation. A stale output is
  not permission to free the token. Check late flips through device close
  before moving dispatch to a device executor.
- [WaylandProxy](../../bindings/wayland/Sources/WaylandClientDispatch/Support/WaylandClientSupport.swift)
  installs the listener context before the native call, rejects a second
  listener and unwinds on failed installation. Local proxy destruction
  invalidates the handle before releasing the context. Generated listeners
  must finish borrowing event arrays within dispatch.
- [DBusSubscription](../../platforms/linux/system/Sources/LinuxDBus/DBusConnection.swift)
  and [sd-bus calls and registrations](../../platforms/linux/system/Sources/LinuxDBus/SDBusTransport.swift)
  clear the slot before unref and remove the owner entry afterward.
  Recheck synchronous cancellation, closure from a completion and late
  cancellation after connection close in LinuxDBusTests.
- [SHM threads](../../bindings/wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
  take the caller's retain only after successful pthread creation. The
  actor reserves operation and snapshot credit before dispatch. The four
  active jobs bound posted results to four. Allow eight operations per
  client and 64 per display, with 256 MiB and 1 GiB snapshot limits.
  The actor owns all reservation releases through shutdown. A failed
  worker notification queues the same token. A stale token is inert.
  Run `20261217T034619.225Z-1606426432` exercised a failed worker
  write, a terminal read and simultaneous failure of both writes under
  ASan. The first delivered once. The latter two retired without
  delivery and restored the operation and snapshot accounts.
- The [decoder](../../backends/skia/Sources/Renderer/render/ImageDecodeQueue.swift)
  transfers one retain per started thread and joins outside the condition.
  The [native raster](../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
  inspects immutable pixmaps synchronously. Only a checked byte count
  crosses to Swift. No pixel address escapes. Refuse an uninspectable
  result. File and codec execution can still delay a join.

Run `20261217T034312.631Z-3644924711` verified the renderer and compositor,
Wayland ownership under ASan, release under UBSan and thread harnesses.
The TSan harness submits 256 jobs concurrently. It found a race in an
initial owner-only counter. Admission now charges under the worker
condition before publication. The overflow tests exercise 256 terminal
slots, two 256 MiB reservations using synthetic bounds, 256 waiting
handles, one excess request, eviction, recording discard and resubmission.
Use the `swift.renderer.decode` counters for oldest outstanding age,
logical bytes and jobs when draining. Synthetic reservations do not
measure physical allocations. Run `20261217T034701.350Z-3641376667`
verified lock and output removal, control observation, malformed peer
rejection and keyed presentation under pressure on virtual KMS.

The [physical 120 Hz baseline](compositor/compositor-hardware-qualification.md#wayland-phase-sweep-at-120-hz)
complements the virtual data below. Recheck escaped pointers at each
adapter change. The sanitizer results do not cover driver internals,
native codec internals or memory access by another process.

### Regression checks

Set `NUCLEUS_TEST_DRM_RENDER_NODE` to the RTX 4090's link under
`/dev/dri/by-path`, which names its PCI slot. Render node numbers can
change at each boot. Run the following with Collider. Use each machine's own role for shared
rendering changes.

| Check | Result |
|---|---|
| RenderModelTests, RuntimeGraphTests and RendererTests | Linux `20261217T042849.980Z-3256962124` and macOS `20261217T042853.460Z-3741937048` passed. Both last-owner orders and an off-actor final release ran through the production service. |
| FrameCopySchedulerTests | `20261217T042214.370Z-3799789877` failed three assertions on the original scheduler. The Linux suite above passed after tying callbacks to copies and clearing removed submissions. |
| ControlProtocolTests, ControlTransportTests, RenderServerRuntimeTests and LinuxSessionTests | `20261217T043241.040Z-1537759210` passed. The ring tests exercised resize refusal with writable slots and rejected a resizable substitute of the right length. |
| WaylandWireTests with `--seed 202612170433` | Rotating 32,768-case replay `86fffec8adb2` passed. |
| Thread harnesses, ASan Wayland resource failure and compositor lifetime, UBSan compositor release | `20261217T043312.179Z-2381374380` passed, including publication while the first wake was still unread. |
| Virtual KMS | `20261217T043241.465Z-760355254` passed all seven tests covering recording during tiling, grim capture, lock, drag, output removal, rejection and keyed presentation with and without pressure. |
| GPU DRM | `20261217T043557.011Z-2266549713` passed 17 compositor renderer and 44 Linux host tests. A concurrent layout benchmark prevents timing comparisons. |

The recording change adds two IPCTransportC operations for creation and
verification of fixed-size storage. ControlTransport retains its one
unchecked mapping owner. The compositor now obtains slot offsets from that
validated mapping. No new unchecked sendability is required in RenderModel,
Layers, AppHostBundle, Renderer or the compositor. Strict diagnostics
checked their Swift callers. A successful mapping does not guarantee system
memory under exhaustion.

## Input acquisition

The input source owns the libinput context, its dispatch and the
destruction of every native event. It retains each device, tablet tool and
device group while it lives and names them by numbers it never reuses, so
no native pointer reaches the seat and a record from a device removed, or
forgotten when the session pauses, is stale. Before taking an event it
peeks at its type and stops when the queue cannot admit it: libinput holds
the rest, and nothing is dropped. Motion, scroll and axis updates leave the
last 32 places to transitions. Nothing is coalesced, so motion never merges
across a focus, constraint, layout, scale, grab or lock change.

Acquisition runs on the compositor reactor. Successful libseat release
transfers only the input descriptor's final close to a bounded queue.
Check the queue with a suspended worker and pipe readers. The queued
writer remains open, overflow closes immediately, and draining closes
the queued writer and makes its slot reusable. On the physical seat run
`inputRemovalDuringPresentation` with tracing. Match each removal to
the [feedback handoff](../graphics/render-benchmarking.md#frame-inspector)
and check both dispatch delay and the next presented interval. Run
`aVTSwitchAwayAndBackKeepsTheKeyWindow` to check focus and typing
after resuming.

The [physical removal runs](../graphics/native-render-qualification.md#input-removal-during-presentation)
isolated the blocking step to final descriptor close. Move acquisition
to a reactor of its own only if a trace shows it missing the [interaction budget](#service-budgets)
while isolated draining would meet it.

| Check | Result |
|---|---|
| CompositorInputTests: queue order and transition reserve, seat transitions across physical and virtual devices, release on removal, stale records after a pause, bounded turns, interpretation against scale, touch and tablet extents | `20261221T082109.451Z-593183205` passed 43 tests. |
| CompositorWaylandRuntimeTests `aKeyHeldOnTwoVirtualKeyboardsIsReleasedByTheLast` | The same run passed all 308 tests. Under the replaced per-keyboard tracking the first keyboard's release cleared a key the second still held. |
| GPU DRM `gpuDRM_aMotionBurstReachesTheClientWholeThroughATinyQueue`: a uinput pointer on the test seat sends 120 motions with a click inside through a queue of four records, two a turn | `20261221T082117.571Z-4256580837` passed with the whole lane, 46 compositor renderer and 49 Linux host tests. The client received every motion a pixel apart, the press and release where the motion before each left the pointer, in exactly 61 turns. |
| Virtual KMS, including the uinput chord, click focus, typing and titlebar drag | `20261221T082324.444Z-3962191270` passed 96 tests. |
| ASan Wayland lifetime, release, DRM lifecycle and seat open failure; UBSan core, layout and Wayland release; thread harnesses and compositor owner thread | `20261221T083004.083Z-4011441263` passed. |

Open evidence:

- A VT switch with held keys needs the machine's own seat. Unit tests
  cover the pause: libinput devices are forgotten and their later records
  dropped, while virtual devices stay without what they held.
- A tablet stroke from a uinput tablet on the test seat needs a tablet
  device in `TestSeatInputDevice`. The tablet normalizer's tests and the
  layout mapping's cover the path after acquisition.
- Device removal on the test seat: its sandbox receives no udev removal.
  The seat's release of what a removed device held is unit-tested.
- The acquisition cost under a motion burst on the physical display is
  unmeasured.

## Render and display owners

The compositor's renderer and each display device run on
[threads of their own](../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation).
Each keeps serving while another is stopped. Repeat these checks when an
owner gains driver work, a route changes or scheduling moves. Every one
passed on virtual displays on the RTX 4090 on December 20, 2026, and
again on `e9f33a65e` with repeated device loss and stalls.

- [Request tests](../../desktop/compositor/Tests/RenderServerRuntimeTests/FrameRequestTests.swift)
  deliver reports late over real clients: two outputs answer out of order
  after newer commits, a mode change or replug replaces the binding, the
  session locks before acceptance or before the flip, the outcome is
  unchanged, blocked, rejected, failed or direct, the pointer moves, and
  no room remains to publish. Every callback and feedback resolves once.
  Settling with the current lock or revision fails them.
- [Stall tests](../../integration-tests/session/Tests/SessionIntegrationTests/OwnerStallTests.swift)
  stop one thread of the shipped compositor while a client draws on two
  outputs. With the renderer stopped, the key, the request and the
  accepted frame's flip still arrive. With the desktop stopped, frames
  already asked for are drawn and flip. With the display stopped, keys
  and requests are served.
- [Owner thread tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/OwnerThreadTests.swift)
  check work order, that nothing outlives its request, waking, ending and
  one answer per request. They and the [snapshot storage tests](../../bindings/wayland/Tests/WaylandServerTests/WaylandShmReuseTests.swift)
  also run under the thread sanitizer. [Readiness tests](../../desktop/compositor/Tests/CompositorRenderRuntimeTests/OutputReadinessTests.swift)
  let an output turn ready before the reply that refused a frame.
- The [render owner](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RenderOwnerTests.swift)
  comes up, draws, snapshots and releases while the main actor is
  blocked. The [drawing half](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ScanoutRendererTests.swift)
  runs against a played display, and [held answers](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ExternalImageDmaBufTests.swift)
  settle after the scene changed, another output drew or the output left.
- [Topology tests](../../desktop/compositor/Tests/RenderServerRuntimeTests/OutputTopologyTests.swift)
  hold an answer through frames, hotplug, a display tool, a reload and a
  pause. [Display tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/VirtualDisplayTests.swift)
  replace a binding mid-draw, hold a copy and wait for flips. A
  [handle test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/DrmClientScanoutTests.swift)
  imports and releases one buffer from two threads.

A renderer stopped between frames holds no driver lock, so the stall
tests cannot prove independence in the driver. The
[driver stall](../graphics/render-benchmarking.md#driver-stall) does:
keys arrive within 1 ms where the shared thread took up to 11 ms. The
[ownership move](../graphics/render-benchmarking.md#across-the-ownership-move)
and [renderer recovery](../graphics/render-benchmarking.md#across-renderer-recovery)
cost nothing measured. Resize, drag and a matched rerun of the key and
commit workloads were not measured across recovery.

## Combined lifecycle

Work ends early in several ways at once: clients leave with images on
screen or never read, a display goes, a lock's client dies, the device is
lost, and the session stops. Repeat these checks when an owner's shutdown,
the lock or the copy path changes.

- The [lifecycle test](../../integration-tests/session/Tests/SessionIntegrationTests/CombinedLifecycleTests.swift)
  repeats eight cycles in one compositor: clients that never read, a guest
  that leaves with its GPU image on screen, a display unplugged and plugged
  back, and a lock whose client dies in every other cycle. A client that did
  nothing wrong keeps presenting, no cycle shows content under the lock, and
  the compositor holds as many descriptors after the last cycle as after the
  second: 140 after each but one, which held 139. Told to stop amid the same
  load, it ends every owner itself and its replacement starts locked.
- [Supervision tests](../../integration-tests/session/Tests/SessionIntegrationTests/SessionSupervisionTests.swift)
  kill the shell, and separately the compositor, of a locked session while
  someone types. No capture shows the desktop, and the lock screen returns.
  They also press the quit keys while the renderer's or the display's thread
  is stopped, and the session ends without a relaunch.
- [Drawing tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ScanoutRendererTests.swift)
  ask for a copy under a lock while a frame of an earlier scene is on its
  way and starts again, and the copy waits for the locked scene.
- [Stalled devices](../../integration-tests/session/Tests/SessionIntegrationTests/RenderStallTests.swift)
  and [lost devices](../../integration-tests/session/Tests/SessionIntegrationTests/DeviceLossTests.swift)
  cover a driver call that never returns, a completion that never comes, a
  display unplugged during a loss and a loss under the lock.
- The [sanitizer lanes](../collider/ci-architecture.md#sanitizer-lanes) run the
  frame request, output change, lock gate and copy scheduler suites under
  the address sanitizer, beside the existing lifetime suites and the thread
  harnesses.

The types enforce that an answer names the binding, lock and request it
belongs to. That each owner drops a stale one is tested, not enforced. The
sanitizers cover no session of several processes, no driver and no codec.
A run can end up to two descriptors higher: spare images of a client's buffers
that the display keeps, which the lifecycle test allows.
The descriptor count cannot show growth in memory, which the lifecycle test
does not compare. On the RTX 4090, run `20261224T060746.059Z-1730844968`
passed these suites with the whole GPU, headless and virtual session lanes.
Replacing a locked shell and compositor also passed on the physical display.
This phase adds no unsafe operation outside a test fixture.

On December 29 UTC debug virtual KMS runs
`20261229T015946.322Z-3082416517` and `20261229T021548.104Z-2735652232`
failed five opening window checks across supervision, output removal,
device loss and video wake. The optimized control passed. Tracing lock
transitions in `20261229T023541.267Z-1103555932` showed the four-second
idle lock could engage during setup, before the first capture. Pressing
Shift before creating the window passed all five debug cases in
`20261229T023643.107Z-2657993798`. In optimized four-seat run
`20261229T040154.313Z-732673338` a full-screen lock surface already
existed when the first device-loss window mapped. The
[idle tests](../../integration-tests/session/Tests/SessionIntegrationTests/DeviceLossTests.swift)
now open the content with the normal timeout. Once the test can observe
it, press Shift and set the four-second timeout through live configuration.
Keep the same visibility and recovery checks.

The optimized four-seat rerun `20261229T043700.080Z-1490129590` accepted
the explicit reload but failed the idle checks for device loss, process
replacement, output removal and video wake. In optimized run
`20261229T045415.626Z-2747666363` the compositor and shell both adopted
generation 2. The shell configured a four-second idle notification, but
the test still saw the window before injecting device loss.

In `20261229T045714.901Z-3655303943` the compositor sent the idle
notification. The shell never dispatched it. A second run without
tracing found the shell blocked reading an empty socket. Acknowledging
the configuration consumes the reply synchronously. A multishot watch
could still deliver readiness for that same reply. The [shell reactor](../../desktop/shell/Sources/ShellRuntime/ShellHost+Reactor.swift)
now rearms the watch after dispatch. With the same diagnostics the shell
received idle, locked and recovered in `20261229T050046.068Z-3171891161`.
With diagnostics removed, `20261229T050205.972Z-3729232480` passed the
four-seat checks for device loss, shell and compositor replacement,
output removal and video wake.

Open evidence:

- A locker other than the shell that dies while the shell runs leaves the
  displays blank until the idle timer locks the session again. The
  [lock plan](shell/shell-lock-idle-and-session-plan.md) owns the takeover.
- A virtual display asked for its own output while a locked compositor
  starts can stop answering such requests. The supervision test reads the
  composition until the replacement is up. The cause is not established.
- Responsiveness of the whole desktop under combined CPU and GPU contention
  is unmeasured, by decision. Run the [responsiveness procedure](../graphics/render-benchmarking.md#desktop-responsiveness)
  if a trace or a report shows input, the cursor or a healthy client held up
  by unrelated load.

## Virtual KMS measurements

These are records of virtual runs. Measure a change on the
[physical display](../graphics/render-benchmarking.md#wayland-session-delivery)
with `inputPresentationAndCapture`. Check limits with
`connectionsPastTheDisplaysLimitAreClosedWhileOthersAreServed` in
`session-kms.linux-x86_64`. Before changing the wake path, run
`20261217T023449.311Z-2395219255` on the shared RTX 4090 at virtual
60 Hz produced the following median / nearest-rank p99 in milliseconds.
Each row contains 500 samples. Input ends at client receipt. Presentation
starts at commit. Never add quantiles to estimate a response.

| Region | Key | Commit to presentation | Capture | Missed output targets |
|---|---:|---:|---:|---:|
| Unloaded | 0.121 / 0.258 | 10.348 / 15.505 | 5.983 / 14.766 | 0 |
| Under pressure | 0.391 / 0.734 | 10.861 / 31.327 | 4.735 / 13.802 | 0 |

The earlier [cutover](../graphics/render-benchmarking.md#integrated-swift-virtual-kms-diagnostic)
pressure p99 was 0.749 ms for input and 18.50 ms for presentation.
The long presentation tail needs separate investigation even with zero
missed output targets. The runs have different scheduling and background
conditions. They cannot attribute that change to a particular revision.

Pressure replaced 55 blocked readers. The display peaked at seven
connections, seven rights, eight SHM operations, 40,960 output bytes and
1,859,584 snapshot bytes. One reader exhausted 32 KiB. The separate
connection test reached 256 connections, 2 MiB buffered input and 64 KiB
reserved terminal output. These are account peaks, not RSS.

The response series starts just before synthetic key injection. Only one
key is outstanding. The client waits for press and release, changes its
pixels, requests commit-specific feedback and checks the alternating
pattern by capture before the next input. A failed check fails the run.
This includes injection and client work. It cannot establish kernel sample
time or input to light. The independent rejection test retains the same
foreground socket across malformed peer requests and verifies presentation,
pixels and sync after each disconnect.

Run `20261217T024711.905Z-2920504681` measured the paired response on
virtual 60 Hz KMS after the wake change. Each row reports 500 samples in
milliseconds. A concurrent build shared the machine. Use this as a
functional diagnostic. The earlier run lacks the paired response and
cannot establish a speedup.

| Region | Injection to presentation median / p99 / max | Key median / p99 | Commit to presentation median / p99 | Missed output targets |
|---|---:|---:|---:|---:|
| Unloaded | 11.969 / 22.927 / 32.129 | 0.126 / 0.333 | 11.750 / 21.567 | 3 |
| Under pressure | 10.304 / 18.954 / 30.313 | 0.406 / 0.749 | 9.778 / 18.201 | 1 |

Wire mutation replays with decimal seeds `49959239541` and `49959239542`
reused executable key prefix `7e6996ae2a05` and resolved distinct test
keys `fc8482b4f879` and `cb6eba9ff35d`. Both streams passed.

The full virtual KMS lane passed 73 tests (key `5f463b6d0ef6`).
Run `20261217T025602.184Z-3252862849` verified generated bindings and
the thread harnesses, ASan wire, resource failure, D-Bus, accessibility
and Wayland lifetime lanes, and UBSan layout, release and accessibility
numeric lanes. The resource test (`07834047a4ac`) schedules twice inside
service, attempts nested dispatch, removes its own registration and
reuses the same socket. The stale token cannot schedule its successor.

## Service budgets

Use ordinary scheduling. At startup read the compositor thread's allowed
CPU list and take the minimum of its size and every visible unified
cgroup CPU quota divided by its period. Round down with a floor of one,
also used if the CPU list is unavailable. An unreadable quota imposes no
additional sizing constraint. The kernel still enforces the actual quota.
Recheck after a session restart if the environment changed.

| Class | Unit and overload behavior |
|---|---|
| Control and retirement | Take up to 256 reactor events, preserving their order except for coalescing Wayland readiness. Consume invalidations before client service. Keep the [retirement batch](wayland/swift-wayland-architecture.md#limits-and-scheduling) independent so client pressure cannot strand credit. |
| Input and display | Handle ready seat input and display events before bulk protocol service. Arm the earliest per-output tick using [measured lead](../architecture/bitmeadow-runtime-architecture.md). Finish all admitted outputs in presentation order because animation evaluation advances one shared scene. |
| Interaction | Give dispatch and opportunistic flush together at most 2 ms or one eighth of the shortest refresh, whichever is smaller. Below four CPUs use one sixteenth. Clip to the next tick less 100 µs for wake delay. Give one ready source a turn even at zero remaining budget, then resume at the first unserved source. These limits are cooperative. |
| Preparation | Coalesce damage before latch. Start a frame by the [one start rule](../graphics/native-render-qualification.md#one-start-rule). Keep accepted work through retirement. Serialize SHM per client and bound global copies as below. |
| Background | Keep four client file jobs at most, two per peer, and a separate serial XCB worker. Keep one image decoder with the completion and upload limits above and one pipeline warmup worker at startup. Do not add speculative helpers to meet a deadline. Check trace loss before interpreting a gap. |

Size the SHM pool to the CPU allowance less ten, clamped to two through
four. Budget three shares for actor, foreground application and driver,
three for XCB, decode and warmup, and four for blocking file jobs. These
are concurrency estimates. No threads receive dedicated cores. Two copy
slots let a peer pass one stalled client even on a restricted CPU set.
The floor permits oversubscription. It cannot guarantee progress if all
workers block. The 100 µs guard covers the observed ordinary resume p99,
not millisecond outliers. At 120 Hz a normal slice admits roughly two
500 µs turns and the restricted slice one before clipping.

Run DesktopSchedulingTests for CPU lists, nested quotas and short margins.
In WaylandServerTests interrupt a round after each source and insert a
new client. Hold the first copy on a gate with two workers and one request
per turn. Require an unrelated presentation before release and the
dependent jobs in order afterward. Replay the [combined load](../graphics/render-benchmarking.md#desktop-scheduling)
and correlate Wayland source and round with ready delay, duration and
wait reason. A continuing runnable source must appear once per completed
round. Include blocked intervals separately.

For a CPU restriction apply the mask inside the delegated test service
before it launches the measured session. Verify the compositor's own
`Cpus_allowed_list`, `swift.runtime.cpu_allowance` and
`swift.runtime.copy_workers`. A launcher mask can disappear at service
creation. Record the driver's threads, shared dispatch workers, process
services and foreground competition separately. Repeat when scene, GPU
and display ownership change. Require foreground game, thermal and idle
power controls before adopting placement or priority hints.

## Reactor trace

Use `collider test session-kms.linux-x86_64 --trace` with the filter
`aRejectedPeerLeavesTheForegroundClientResponsive|aTitlebarDragMovesTheWindowAndTheCursorPlaneFollows|aConnectorThatGoesAwayHandsItsWindowsToTheOther|theControlSocketObservesTheRunningSession|swaylockHoldsTheSessionThroughAnOutputGoing`.
In `20261217T024423.851Z/test.session-kms.linux-x86_64.pftrace` the five
sessions recorded 1,558 service turns. Peaks were three runnable entries
after service, 45 requests per turn, 3.267 ms ready delay and 1.143 ms
service. A single operation can overrun the turn deadline. No data-loss
statistic was positive. Perfetto skipped 75 perf samples, so do not infer
CPU attribution from this trace.

The two-output control session recorded 29 turns ending with idle output
clocks across 33.387 seconds. Sources included 14 Wayland, six input,
four DRM, two shell policy attachment, one control, one output completion
and one timer. The longest reactor wait was 27.723 seconds. The old
watch test depended on spontaneous redraw. Its replacement subscribes,
requests an overlay and bounds the wait. Idle here means no outstanding
display demand after dispatch. Multiple sources can share a turn.

Use these PerfettoSQL queries, replacing the control PID on replay.

```sql
select t.name, count(*) samples, max(c.value) peak
from counter c join counter_track t on c.track_id=t.id
where t.name glob 'Wayland display peak *' or t.name in ('Wayland runnable','Wayland requests','Wayland service (ns)','Wayland ready delay (ns)')
group by 1 order by 1;

select p.pid,t.name,count(*) n,round((max(c.ts)-min(c.ts))/1e9,3) span
from counter c join process_counter_track t on c.track_id=t.id join process p using(upid)
where t.name glob 'swift.runtime.idle.*'
group by 1,2;

select t.name,cast(c.value as int) kind,count(*) n
from counter c join process_counter_track t on c.track_id=t.id join process p using(upid)
where p.pid=1783578 and t.name in ('swift.runtime.idle.source','swift.runtime.idle.timer','swift.runtime.idle.control')
group by 1,2;
select round(max(s.dur)/1e9,3) longest
from slice s join thread_track t on s.track_id=t.id join thread using(utid) join process p using(upid)
where p.pid=1783578 and s.name='runtime.ioring_wait';
select name,value from stats where severity='data_loss' and value>0;
```

## Workload attribution

Run the same virtual KMS trace command with the filter
`inputPresentationAndCapture|footScrollsAndResizesThroughItsSparsePools|aTitlebarDragMovesTheWindowAndTheCursorPlaneFollows|aConnectorThatGoesAwayHandsItsWindowsToTheOther|swaylockHoldsTheSessionThroughAnOutputGoing`.
Which owners accumulate work during input, resize and removal?
Trace `20261217T041011.351Z/test.session-kms.linux-x86_64.pftrace`
on the shared RTX 4090 at virtual 60 Hz gave these compositor peaks.
Match process IDs to the session log on each replay.

| Session | PID | Runnable after service | Rights | Commits | Charged snapshot bytes |
|---|---:|---:|---:|---:|---:|
| Lock across output removal | 2095104 | 3 | 12 | 4 | 6,525,712 |
| Scroll and resize | 2095532 | 2 | 7 | 2 | 5,732,352 |
| Pointer drag | 2095903 | 2 | 6 | 2 | 0 |
| Connector removal | 2096330 | 2 | 12 | 3 | 0 |
| Key and capture | 2097311 | 1 | 7 | 1 | 1,859,584 |
| Key and capture under pressure | 2097665 | 3 | 7 | 1 | 1,859,584 |

All six peaked at eight SHM operations. No turn reported exhausting
the completion budget. Main actor resume reached 2.748 ms during resize.
Shell decoding peaked at one job, 6,291,504 reserved bytes and 30.319 ms
oldest observed age. Age samples at drain can miss a stall between drains.
Capture peaked at one waiting and one in flight in the delivery sessions.
These are separate maxima.

| Observed interval, p99 µs | Key and capture | Under pressure |
|---|---:|---:|
| Wayland ready delay | 188 | 229 |
| Wayland service | 110 | 81 |
| SHM commit to pixels | 302 | 586 |
| GPU elapsed when available | 91 | 91 |
| Atomic commit | 188 | 150 |
| Frame copy | 996 | 510 |

The 500-key runs missed zero and one output targets respectively.
Counters cover different populations and overlap. They cannot attribute
that miss to a stage. The trace had DRM vblank events and no kernel
input events. No positive data-loss statistic appeared. Perfetto skipped
85 perf samples. Use the separate client timing run to join individual
presentations. Preserve physical cursor and cross-display checks for the
input and display migrations.

```sql
select pid,t.name,count(*) n,round(percentile(c.value,99)) p99,max(c.value) peak
from counter c join process_counter_track t on c.track_id=t.id join process using(upid)
where t.name glob 'Wayland display peak *' or t.name glob 'swift.renderer.decode.*'
or t.name glob 'swift.nucleus.renderer.capture.*'
or t.name in ('Wayland runnable','Wayland service (ns)','Wayland ready delay (ns)',
  'Wayland SHM commit to pixels (ns)','swift.renderer.frame.gpu_execution_ns',
  'swift.runtime.loop.main_actor_resume_ns','swift.runtime.loop.completion_budget_exhausted')
group by 1,2 order by 1,2;

select pid,s.name,count(*) n,round(percentile(s.dur,99)) p99,max(s.dur) peak
from slice s join thread_track t on s.track_id=t.id join thread using(utid) join process using(upid)
where s.name='display.commit' group by 1,2;
```

### Matching an input to GPU work

To repeat this on the physical display, trace the keyed cases of
[`commitPhasesOnTheOwnDisplay`](../desktop/compositor/compositor-hardware-qualification.md#wayland-phase-sweep-at-120-hz).
In `20261217T044004.567Z/test.session-kms.linux-x86_64.pftrace`, which
work missed a target? This 3840×2160 virtual 60 Hz run with capture
checked every response and includes client pixel preparation. Keep it
separate from the physical phase sweep and unloaded latency series.

Run `20261217T044004.618Z-2830616962` holds its `Wayland input` rows.
Each reports flip, injection, event milliseconds, press receipt, client
commit start and feedback receipt. All except the event use monotonic
nanoseconds. Unwrap the event milliseconds to the epoch nearest injection.
All 500 libinput millisecond intervals intersected injection through
receipt. The rounded sample alone has up to one millisecond uncertainty.
Use injection as the origin. No kernel tracepoint or external light
measurement is implied.

Join to selection and composition by flip timestamp on the one output.
The query below reads a new trace once the
[frame inspector](../graphics/render-benchmarking.md#frame-inspector) is
loaded. It joins each flip to the drawing and the display's commit of the
same frame. Require unique matches. All 500 timestamps matched distinct
frame serials on output 58 with GPU times. Exclude the other 43 flips.
There was no positive data-loss statistic. Perfetto skipped 14 perf
samples.

| Interval, ms | Median | p99 |
|---|---:|---:|
| Injection to client press receipt | 0.174 | 0.385 |
| Receipt to commit start | 6.230 | 11.629 |
| Commit start to redraw request | 2.150 | 4.921 |
| Commit start to composition start | 10.754 | 14.546 |
| Scheduled start to actual start | 0.053 | 0.158 |
| Start to scene publication | 0.022 | 0.062 |
| Scene to display commit | 0.693 | 1.896 |
| Recording | 0.397 | 1.221 |
| Submission | 0.147 | 0.422 |
| Atomic commit | 0.126 | 0.344 |
| GPU elapsed | 0.336 | 0.401 |
| Display commit to ready | 2.957 | 5.868 |
| Ready to flip | 3.949 | 6.191 |
| Flip to feedback receipt | 0.191 | 0.538 |
| Injection to matching flip | 26.041 | 26.486 |

The two missed frames, serials 479 and 851, became ready 0.265 and
0.828 ms past target. Display commit to ready took 6.582 and 6.735 ms.
GPU elapsed was 0.337 and 0.375 ms respectively. Readiness includes
fence timing. The intervals overlap. Separate waits for earlier queue
work, transfers and signaling before changing the scheduling margin.

```sql
select f.flip_ns,f.output,g.serial,g.gpu_ns,s.submit_ns,r.value record_ns,s.atomic_commit_ns
from nucleus_frames f
join nucleus_stages s using(upid,output,generation,submission)
left join nucleus_gpu g using(upid,output,generation,submission)
left join nucleus_request_points r
  on r.request_id=s.request_id and r.name='swift.renderer.frame.record_total_ns'
where f.flip_ns is not null order by f.flip_ns;
```

## Retained storage after window close

The transition and [layer content](../../frameworks/composition/Sources/Layers/Content.swift)
each acquire their own reference. [SnapshotService](../../frameworks/rendering/Sources/RenderModel/RenderSnapshot.swift)
holds the retirement with the registration. Detach the last reference
under the lock and release outside it. Main actor disposal checks the
originating driver before touching its registry. A delayed callback from a
replaced device cannot evict a new texture with the same number.
RenderSnapshotTests covers worker release, reentry and teardown.
RuntimeGraphIsolationTests covers both release orders through the host.

To diagnose growth, exercise one virtual 3840×2160 output at scale one,
60 Hz on the RTX 4090. In one TestSession, create a fresh 3840×2160
DeliveryClient, wait for focus and the opening animation, then inject
one key, present and verify full-output capture six times. Drop the client,
wait for a quiet output and confirm its window is absent. Repeat 32 times
in that session. Sample before opening, on the first and last presents,
after each close and after ten idle seconds. This used temporary sampling
in WaylandDeliveryTests. Starting a fresh compositor per cycle hides the leak.

Runs `20261217T041316.684Z-841990372` and
`20261217T042835.465Z-142919359` each checked 192 captures. Sample
`nvidia-smi` by compositor PID about every 0.8 s. Read process
`smaps_rollup` and count session DMA-BUF descriptors with exporter
metadata in `fdinfo`, summing size once per inode. Report maxima over
samples, which can miss transients. Other builds and desktop apps shared
the machine. The final run also traced scheduling. Use these observations
for lifetime diagnosis, not throughput comparison.

| Measure | Original peak / idle | Fixed peak / idle |
|---|---:|---:|
| NVIDIA process memory, MiB | 3,752 / 2,606 | 1,904 / 552 |
| Compositor RSS, KiB | 457,612 / 392,468 | 458,832 / 393,244 |
| Compositor PSS, KiB | 324,500 / 259,399 | 315,409 / 249,448 |
| Session PSS, KiB | 535,720 / 438,060 | 517,887 / 419,037 |
| Session shared-memory PSS, KiB | 32,676 / 276 | 32,676 / 276 |
| Compositor descriptors | 124 / 118 | 125 / 119 |
| Distinct session DMA-BUF sizes summed, KiB | 195,916 / 131,116 | 195,916 / 131,116 |

Both GPU series started near 335 MiB. Idle session shared-memory PSS
returned to its initial 276 KiB. Nine visible DMA-BUFs remained, up one
512 KiB object from startup in both runs. These views overlap and cannot
be summed. Neither RSS nor descriptor counts exposed the GPU growth.

Without capture, run `20261217T041922.073Z-4069380308` still grew
from 599,458,736 to 1,306,166,192 bytes used by Graphite's Vulkan
allocator between the first and twelfth close. Context budgeted bytes
held at 37,337,516 at those two samples. Temporary image lifetime logging
showed one additional 3840×2160 image per close. The layer could drop the
final texture handle without retiring it. In trace
`20261217T042356.591Z/test.session-kms.linux-x86_64.pftrace` six captures
had no retirement reports. In `20261217T042835.415Z/test.session-kms.linux-x86_64.pftrace`
each of 32 captures had a retirement and the live count returned to zero
after each close. The final trace reported no positive data-loss statistic.
Check counts separately from GPU completion. A registry release does
not imply that the driver has freed all cached allocations.

```sql
select pid,t.name,group_concat(cast(c.value as int) order by c.ts) vals
from counter c join process_counter_track t on c.track_id=t.id join process using(upid)
where t.name glob '*renderer.live_snapshots' or t.name glob '*renderer.snapshot_captures'
or t.name glob '*renderer.snapshot_retirements' group by 1,2;
```
