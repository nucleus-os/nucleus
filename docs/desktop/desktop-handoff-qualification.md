# Desktop handoff qualification

Each source publishes state before waking its consumer. A wake carries no
authority to release storage. A waiting owner must be able to distinguish
work, a terminal failure and shutdown. Use the
[execution order](../README.md#compositor-responsiveness-and-display-correctness)
and [responsiveness procedure](../graphics/render-benchmarking.md#desktop-responsiveness).

## Current routes and waits

| Route | Owner and current synchronous work | Outstanding work and migration |
|---|---|---|
| Pointer and key | LinuxHostReactor owns the compositor's polls and timer. InputHost dispatches libinput, seat policy chooses focus and the Wayland server queues the event on the main actor. The application connection dispatches input before drawing. | Rendering and external I/O can delay acquisition. Separate render ownership in render concurrency Phase 3, then bound input in desktop Phase 4 and cursor service in Phase 5. |
| Surface commit | WaylandScheduler owns one epoll registration per token and one ready entry per source. Service is ordered per connection. A round gives a source one turn, up to 128 requests, 16 KiB each way, 32 rights and 256 operations. A 500 µs turn and 2 ms round are cooperative checks between operations. | The actor can still wait inside a handler. Client isolation owns client files and X replies. A runnable tail self-signals. Input, write capacity, storage and acquire waits depend on actual readiness. |
| Render demand | A decode worker publishes under its condition, unlocks, then sets one pending bit. No bytes or rights travel with the bit. The main actor claims it on an explicit reactor wake. A frame drains up to 16 completions and uploads up to four, allowing one oversized upload to progress. | Remaining ready or deferred work requests a turn. Running jobs alone do not. The queue limits generations and bytes through recording submission. Render ownership must still account for decoder scratch, retained source descriptions and shutdown joins. |
| Output change | The reactor delivers hotplug to the actor. OutputTopology reconciles connector state and DRM retains accepted work through the flip or device close. | Enumeration, modesetting, GPU submission and driver waits still share the actor. Render concurrency Phase 3 owns device separation. |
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
| CompositorInput, libseat and libinput | The seat pins heap listener storage until native close. The input adapter borrows the live seat. Main actor dispatch mediates device opens, disable acknowledgement and close. | SeatSessionOwnershipTests cover failed open and deferred acknowledgement. Check native thread affinity before moving acquisition. |
| CompositorXwayland, XCB replies and transfer pipes | Property and target limits constrain selection data. Each direction allows 16 transfers with one 64 KiB piece each. Timeout and teardown close pipes. | Run XwaylandPropertyTests and XwaylandSelectionContentTests. Move synchronous reply waits with [client isolation](compositor/compositor-client-isolation-plan.md). |
| LinuxDBus and LinuxAccessibility, remote calls | AtSPIWireContract checks the member signature. The bus owner keeps pending calls, registrations and subscriptions alive while sd-bus borrows contexts. Slot release ends the borrow. | DBusConnectionTests and AtSPIWireBoundaryTests cover ownership and numeric boundaries. Recheck cancellation inside callbacks on owner changes. |
| CompositorWaylandRuntime, capture destination | Screencopy checks the advertised layout and active generation. Cancellation invalidates delivery. GPU, storage and scanout readers retain separate uses. | Run the capture and rejection cases in virtual KMS and the [hardware matrix](compositor/compositor-hardware-qualification.md#display-composition-scenarios). |
| RendererVulkan and CompositorRendererLinux, external planes and KMS callbacks | Check layout and duplicate the borrowed descriptors before import. Refuse failed imports. A borrowed flip token stays pinned across output replacement until device close. | DmabufLayoutValidatorTests, NucleusVulkanDmaBufTests, late-copy and DRM retirement cases cover different owners. Kernel and driver behavior still needs physical checks. |
| Renderer, decoded raster | Decode workers publish immutable pixels. The owner checks handle and generation before upload. DecodedImage assumes immutable pixels. ImageDecodeCompletion derives sendability. | ImageDecodeQueueTests and ImageResourceManagerTests cover cancellation, stale results, exhaustion and recovery. GainmapImageTests checks auxiliary storage. Measure unique physical backing separately. |
| RenderServerRuntime and LinuxReactor, producer notifications | A single render demand holds no native reference. The control descriptor stays under one lock until close. A pending continuation can be resumed independently of the failed descriptor. | LinuxReactorFaultModelTests inject read and write failure. The Linux and render server thread harnesses exercise descriptor recycling, publication and close. |
| SessionSupervision and shell, child status and authentication | A readiness packet belongs to one channel. Process and shell generations control admission. PAM calls stay in the helper process. | SessionReadinessTests and the lock and restart cases cover progress. Recheck helper cancellation and secret disposal before the shutdown gate. |

### Callback ownership and failure checks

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
complements the virtual data below. The per-adapter proof of every
escaped pointer and uninstrumented dependency remains open. Check actual
queue peaks and retained backing during interactive workloads.

## Virtual KMS measurements

Run `inputPresentationAndCapture` and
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

One 4K copy in GPU run `20261217T025508.355Z-3986685874` added
18.063 ms over the plain frame median, exceeding the 8.333 ms limit.
The same check passed unchanged in `20261217T025934.571Z-10719570`.
Its timer includes host scheduling and ends before the GPU idle wait.
If it recurs, trace the slow frame and concurrent work before assigning
the delay to copying or changing the budget.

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

Keep open the attribution from kernel sample through the matching GPU
and KMS work, physical cursor and cross-display evidence, and peak
retained storage and oldest age for queues outside the Wayland accounts.
