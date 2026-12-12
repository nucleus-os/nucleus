# Native render qualification

## Invariant

Compare the same visible result and every obligation it carries. A faster
recording that delays presentation, loses a capture, changes an edge or
moves work to another process fails. Qualify an operation on a particular
backend and workload. Keep an independent reference for its semantics.

## Controlled comparison

Use the [render measurement rules](render-benchmarking.md#acceptance-and-reporting)
for pairing, warmup, allowances, sample counts and artifact retention.
Record the scene, operation, expected bottleneck, primary metric, required
gain, memory and service ceilings and acceptable pixel error before the
first candidate run. Match device, driver, power policy, scale, refresh,
target history, color, source residency and capture schedule. Separate
cold caches from warmed frames. Include first use, resize and teardown.
Do not start the candidate comparison until the same-build control is
stable. Keep unresolved workloads open and name the evidence still needed.

1. Capture a deterministic sequence of semantic inputs and expected
   outcomes. Use synthetic, redistributable images and text. Keep
   protected client content out of traces. Build an independent full
   redraw and CPU color reference for correctness runs.
2. Compare the existing renderer with Graphite executing the new plan.
   Count discarded producers, merged passes and avoided intermediate
   writes. This isolates changes in work selection.
3. Hold that plan fixed and replace one operation in a test fixture.
   On Vulkan establish [binding cost](swift-vulkan-qualification.md#command-cost)
   first and match enabled device features across both implementations.
   Include the preceding producer and following consumer. Compare resident
   images first, then SHM, imported images and mixed Skia content. Replay
   identical acquire timing, cancellation and in-flight depth.
4. Compare each backend's best legal plan. Measure cold compilation,
   cache residency and eviction, batching, target preservation, pass
   fusion and actual synchronization. Repeat on the integrated host.
   Preserve direct scanout, a tiny scene and unchanged frames as controls.

Correlate CPU planning, encoding, library flush, submission and completion
with GPU timestamps where available. Bound clock alignment error. Separate
queue residence, work on the GPU, composition readiness and flip delay.
Report unavailable breakdowns as unknown. Record actual command buffers,
submissions, waits, transfers, passes, formats, repaired area, staged
bytes and live plus idle memory. Distinguish estimated surface traffic
from hardware counters. Profile separately when instrumentation changes
the workload. Repeat without capture tools for acceptance.

## Production matrix

| Workload | Required observation |
| --- | --- |
| One opaque window, eligible fullscreen, overlay appears and disappears | Zero presentation draws on plane-only frames, correct mixed groups and fallback, no unnecessary copy or GPU wait |
| Many windows, drag, fractional scaling, opposite-corner damage, three rotating targets | Stable edges, preserved order and per-target repair, no unrelated producer replay |
| Rounded clips, overlapping opacity groups, nested materials, paths, multilingual text and custom blends | Correct coverage, prefix sampling and isolation, stable glyphs and no seams at producer boundaries |
| Padded SHM, arbitrary X, premultiplied alpha, DMA-BUF and external textures | Correct channels, acquire before use, bounded uploads and release after the final reader |
| SDR, wide gamut, HDR, night light, profile and output replacement | Match the [color contract](../architecture/nucleus-runtime-architecture.md#output-color), including quantization, dithering and the capture point |
| Screen and window capture, exclusion changes, lock during queued work | Correct authorization, cursor, timestamps and completion, no stale pixels in exports or reused storage |
| Mixed refresh, PRIME, saturation, held acquire or flip, hot unplug and device loss | Independent progress, bounded storage, no early or duplicate retirement, cleanup after partial submission |
| Drawable starvation, Android surface recreation and application shutdown | No blocked UI owner, stale target access or leaked device children |

Check exact pixels for byte-preserving operations. For filtered edges and
color conversion freeze tolerances against the independent reference,
inspect localized differences and check motion sequences. Never average
away a protected pixel, missing element or incorrect release. Inject loss
before recording, between dependent submissions and after display commit.
Verify surviving uses retire on their original device generation.

Use headless execution to isolate cost. Use the [session workloads](render-benchmarking.md#wayland-session-delivery)
for delivery, the [physical seat](../desktop/compositor/compositor-hardware-qualification.md)
for scanout and hardware conclusions, and the appropriate host fixtures
for application claims. Report untested combinations explicitly.

## 4K SHM upload and display copy

Separate three transfers. The Swift server candidate reads the client's
file into a charged immutable snapshot on a worker. The
[frame recorder](../../core/swift/Sources/NucleusRenderer/render/RenderCoreFrameRecording.swift)
drains the latest queued generations after validating the output target.
The [Graphite bridge](../../core/swift/Sources/NucleusSkiaGraphite/cxx/Graphite.cpp)
borrows those rows during `updateBGRA`. It creates a sampled Vulkan image
with transfer destination usage. At Skia `8545bf8ac90e` this excludes
host image copy. `Recorder::updateBackendTexture` stages the full image
in a mapped transfer buffer and records a buffer-to-texture copy. A
reused texture still incurs that work. On vkms the
[PRIME copy](../../core/swift/Sources/NucleusRendererVulkan/DmaBufImageCopy.swift)
then moves the rendered output into linear memory. Its semaphore signals
the KMS fence. Capture after presentation has a separate readback and
worker write.

### Paired uploads

Repeat the [resident and fresh comparison](render-benchmarking.md#resident-images-fresh-uploads-and-capture-at-4k)
with sequential capture, alternating opacity and full damage. Keep the
same populated XRGB buffer. Only the fresh case reattaches it. Run three
sessions per GPU at 3840 × 2160, 16,671,946 ns per refresh, NVIDIA
620.73.04. Alternate eight-frame groups AB and BA. Discard the first
pair in each session and keep 12 pairs, including late sends. Match
the client feedback to the compositor page flip, then the output and
submission serial to the GPU statistics. Check the capture pixel and
the staged byte count on every cycle.

On the RTX 4070 Ti, all 288 fresh frames staged 33,177,600 bytes each.
All 288 resident frames staged zero. The median worker read took 4.65 ms
and finished 9.30 ms before composition began. Even the smallest gap
was 8.83 ms. A late read can still change which target a commit reaches.
The [serial import benchmark](render-benchmarking.md#wayland-protocol-measurements)
includes the wait for storage and exercises a different limit.

Each time is a median in ms. The difference column takes the median of
36 within-pair differences of group medians. Every pair increased in
each row.

| Interval | Resident | Fresh | Paired increase |
| --- | ---: | ---: | ---: |
| Drain pending SHM uploads on the actor | <0.001 | 1.99 | 1.98 |
| Composition start to display commit, including drain | 0.37 | 2.41 | 2.04 |
| Graphite GPU timestamps across the recording | 2.02 | 7.01 | 4.99 |
| Display commit to KMS fence readiness | 7.13 | 12.15 | 5.05 |
| Composition start to readiness | 7.52 | 14.61 | 7.08 |

The GPU interval includes dependent drawing. It can overlap CPU work.
Do not sum these rows or assign the entire GPU increase to the transfer
command. All 16 fresh misses were late at readiness. No resident frame
missed and no frame compiled pipelines.

### Measuring the display copy

In a separate run, write Vulkan timestamps at the transfer stage after
acquiring the destination and at bottom of pipe after releasing it.
Use one query pair per output slot. Read it without waiting on the
matching page flip, before slot reuse. Convert ticks with the device's
timestamp period. Record unavailable results separately. Never infer
queue delay by subtracting GPU time from fence latency.

On the same RTX 4070 Ti the copy took 4.89 ms at the median for both
96 resident and 96 freshly attached frames. In the separate
[changing-image session](render-benchmarking.md#diagnosing-full-output-misses)
all 500 frames supplied timestamps, including eight misses. Median worker
read, staging, Graphite GPU time and display copy were 3.66, 1.97, 6.47
and 4.89 ms respectively. The read finished at least 3.33 ms before
composition. The eight misses spent 7.93 ms in Graphite and 5.67 ms in
the display copy at the median. A subsequent run without the temporary
probes missed 22 of 500 targets. Keep both counts as diagnostics. Compare
on a native output before applying this cost to a device without PRIME.

### Input and GPU performance

The delivery client sends a key each cycle. The resident comparison
normally sends none. The [GPU performance lease](../architecture/nucleus-runtime-architecture.md#gpu-clocks)
can change the hardware state between these workloads. Repeat the
sequential comparison for 18 measured pairs per session. Send one
virtual key before pair five, keep drawing and observe the service
reply and release after five seconds of quiet. Run three sessions per
GPU. Record PCIe speed from sysfs every 20 ms and match the nearest
sample to display commit within 12 ms. Verify the device in each session
log. Collider can reuse a passing test selection across render nodes.

Niri rendered and drove a 4K 120 Hz monitor on the RTX 4070 Ti during
these vkms tests. These are fresh frames only. Split by composition
start relative to the observed acknowledgement and release. Times are
medians in ms.

| GPU and interval | Worker read | Stage | Graphite GPU | PRIME copy | Start to ready | Misses / frames |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| RTX 4090 before key | 4.69 | 2.02 | 11.48 | 4.94 | 19.33 | 89 / 96 |
| RTX 4090 lease acknowledged | 4.67 | 2.02 | 2.56 | 1.29 | 6.35 | 0 / 165 |
| RTX 4090 after release | 4.68 | 2.05 | 11.50 | 4.94 | 19.43 | 168 / 168 |
| RTX 4070 Ti before key | 4.66 | 2.01 | 6.99 | 4.89 | 14.51 | 1 / 96 |
| RTX 4070 Ti lease acknowledged | 4.66 | 2.01 | 6.98 | 4.89 | 14.62 | 7 / 149 |
| RTX 4070 Ti after release | 4.67 | 2.00 | 7.14 | 4.89 | 15.41 | 20 / 184 |

The first frame after each key started before acknowledgement. Two of
those three missed on the RTX 4090 and none on the RTX 4070 Ti. The
RTX 4090 ran at 16 GT/s across 16 lanes for every acknowledged fresh
frame and 2.5 or 5 GT/s after release. The RTX 4070 Ti stayed at
16 GT/s across four lanes throughout the measured frames. The test
cannot separate link speed from GPU and memory clocks. Even resident
frames missed on the RTX 4090 before input and after release. All 432
resident frames on the RTX 4070 Ti met their targets.

### Moving the physical output

Move the monitor to the RTX 4090 while keeping Niri's renderer on the
RTX 4070 Ti. Verify the same physical mode and scale. Repeat the same
three sessions per GPU with the same probes and virtual output. The
physical desktop now spans both GPUs.

| GPU and interval | Worker read | Stage | Graphite GPU | PRIME copy | Start to ready | Misses / frames |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| RTX 4090 before key | 5.05 | 2.28 | 2.35 | 1.38 | 6.75 | 3 / 96 |
| RTX 4090 lease acknowledged | 4.82 | 2.27 | 2.57 | 1.41 | 7.04 | 1 / 167 |
| RTX 4090 after release | 4.96 | 2.30 | 2.35 | 1.38 | 7.78 | 18 / 166 |
| RTX 4070 Ti before key | 4.88 | 2.63 | 6.37 | 5.05 | 17.37 | 60 / 96 |
| RTX 4070 Ti lease acknowledged | 4.99 | 2.56 | 6.49 | 5.08 | 16.95 | 76 / 122 |
| RTX 4070 Ti after release | 5.10 | 2.51 | 6.62 | 5.08 | 16.85 | 120 / 211 |

Before input and after release, the RTX 4090 missed 21 of 23 fresh
frames sampled at 5 GT/s and zero of 239 at 16 GT/s. The RTX 4070 Ti
held 16 GT/s throughout. Including the first frame after each key,
the RTX 4070 Ti missed 258 of 432 fresh frames, up from 28. Of those
258 misses, 254 were late at fence readiness. All resident frames on
that GPU still met their targets.

The RTX 4090's median worker read and staging times both increased
before the key even as readiness improved from 19.33 to 6.75 ms.
Graphite and the display copy account for the largest timing changes.
The RTX 4070 Ti regressed at full link speed while the host desktop
spanned both GPUs. These runs cannot separate clock changes from
contention or establish the cause of the host's input delays. Repeat
the [GPU placement comparison](../desktop/compositor/compositor-hardware-qualification.md#gpu-placement)
on an exclusive physical seat before drawing hardware conclusions.

### Rendering and displaying on the RTX 4090

After restarting Niri on the RTX 4090, keep its physical output at
4K 120 Hz. Repeat the same one-key test on vkms at 16,671,946 ns per
refresh. All three sessions used the archived probes and matched every
measured frame to its GPU timestamps, copy and storage operations. Each
fresh frame staged 33,177,600 bytes. Resident frames staged none.

| Fresh frames | Worker read | Stage | Graphite GPU | PRIME copy | Start to ready | Misses / frames |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Before key | 4.66 | 2.03 | 12.37 | 4.94 | 21.14 | 72 / 96 |
| Lease acknowledged | 4.67 | 2.02 | 2.54 | 1.29 | 6.48 | 0 / 165 |
| After release | 4.69 | 2.02 | 12.43 | 4.95 | 22.37 | 160 / 168 |

Times are medians in ms. The three frames between key and acknowledgement
also missed. Across all four intervals, every fresh frame sampled at
16 GT/s met its target (197/197). All 235 at 2.5 or 5 GT/s missed and
were late at fence readiness. Worker and staging medians changed little.
The cable stayed on the 4090 throughout both placements. Driving a
physical display alone did not sustain the faster state. Keep the
first frame and sustained work without input in the power comparison.
The link measurements still cannot isolate GPU and memory clocks.

In a separate run without probes, the [delivery client](render-benchmarking.md#wayland-session-delivery)
sent a key every cycle. Idle, pressure and 800 × 600 each met 500 of
500 targets. The 4K workload missed one of 500. Its median and p99
commit-to-presentation times were 29.09 and 33.90 ms. Repeating 4K
with frame timing also missed one of 500. Its fence was ready 0.09 ms
late. These single runs cannot establish cutover parity.

The local archive `.nucleus/wayland-reference/paired-4090-1/placement.tar.gz`
contains the delivery and one-key logs, probe sources and PCIe samples
(SHA-256 `f5410a3a38ee4fd398c077e16933bd928c230011b0cfff295fdbdee91c3552fe`).

### Full-image delivery on the RTX 4090

Keep Niri's renderer and physical output on the RTX 4090 as in the
[one-key diagnostic](#rendering-and-displaying-on-the-rtx-4090).
Run the unchanged `fullImage` client against the library server at
`e557320f` and the integrated Swift server with shared table lifetime.
Each process tests 800 × 600 and 3840 × 2160, sends a key every cycle
and captures after presentation. Verify the selected GPU and PRIME
path from session logs. The virtual refresh periods were 16,579,074
and 16,671,946 ns respectively. Preserve run order and report median
and nearest-rank p99 in ms over 500 cycles per size per session.

| Server | 800 × 600 presentation | 4K presentation | 4K capture | 4K misses |
| --- | ---: | ---: | ---: | ---: |
| Library | 17.74 / 19.21 | 14.11 / 31.34 | 13.07 / 16.59 | 0 |
| Swift | 17.72 / 18.79 | 29.52 / 33.82 | 13.79 / 16.73 | 1 |
| Swift | 17.75 / 19.76 | 30.01 / 34.17 | 13.14 / 16.02 | 1 |
| Library | 17.60 / 18.78 | 13.54 / 29.22 | 13.17 / 15.42 | 0 |

At 800 × 600 no session missed a deadline. At 4K, 806 of 1,000
library commits reached presentation within one refresh. All 1,000
Swift commits took longer. Misses count late flips relative to the
chosen target. Choosing a later target can add a refresh without a
miss. Track both measures. These two pairs identify a regression
and leave the formal comparison open. The session logs and Collider
records are in `.nucleus/wayland-reference/paired-4090-1/full-output.tar.gz`
(SHA-256 `b557c8b201dad119c663f9945a2d4199ec48ee81a7c2c50c897dfb7969f7af37`).

On the same Swift build, the region sessions met all 500 targets at
idle and all 500 under pressure. Loaded keyboard latency was 0.577 ms
at the median and 0.805 ms at p99. The local `region.tar.gz` archive
in the same directory retains these sessions (SHA-256
`0e87379714acbbd72b27b5238c36448363ebacd3c2dc4fc7f510c327269ceee0`).

In a separate Swift timing session, record snapshot submission and
completion on the actor. For each armed frame record the time it was
requested, the selected target, scheduled start, target selection lead
and refresh period. Match each of 500 presentation timestamps to a
single arm and snapshot. Recover the client's send time from its
measured presentation interval. For fixed refresh, subtract one period
and the selection lead from the target to find the previous cutoff.

The snapshot started before that cutoff in 488 cycles. The other 12
commits were already late when sent. All 500 snapshots completed after
the cutoff, by 1.62 ms at the median. Median send to submission took
0.21 ms, submission to completion 4.46 ms, and completion to arming
0.06 ms. The median selection lead was 9.70 ms. The trace isolates
where the earlier target was lost. It does not establish that starting
composition immediately would have met it.

Keep the complete snapshot requirement. Measure changes against time
from send to snapshot availability, the previous cutoff and the actual
flip. Reject a shorter lead that trades latency for missed deadlines.
The timing sources and raw records are in
`.nucleus/wayland-reference/paired-4090-1/selection.tar.gz`
(SHA-256 `3a495ed822258684a3a4461527d1aa2a90ebf81c54402640963a79fb08ac8e62`).

### Reading a complete 4K image

Measure the cost of reaching an owned snapshot before changing the
renderer. The library-backed compositor copied the mapped rows into
owned storage. The Swift candidate reads them with positional I/O.
Both retain an image independently of subsequent client writes.

Run the [SHM probe](../../swift-wayland/Benchmarks/WaylandShmProbe/Probe.swift)
with the [placement procedure](render-benchmarking.md#4k-destination-page-faults).
The final trial interleaves one positional read, one bulk mapped copy
and 2,160 mapped row copies of the same 33,177,600-byte file. Rotate
the starting method each iteration. All three use the same validation,
two alternating allocations, worker and completion path. Only the probe
owns this file. It holds the size and contents fixed throughout the trial.

Discard the first 24 generations per iteration, eight per method.
Each cell gives median transfer time and nearest-rank p99 in ms across
168 reads. No timed read incurred a minor fault after warmup.

| Placement | Positional | Mapped bulk | Mapped rows |
| --- | ---: | ---: | ---: |
| Control | 4.01 / 4.51 | 1.55 / 1.87 | 2.61 / 3.10 |
| Shared | 4.08 / 7.95 | 1.56 / 3.66 | 2.65 / 5.71 |
| Split | 4.20 / 5.51 | 1.66 / 2.67 | 2.80 / 3.78 |
| Normal | 4.11 / 6.99 | 1.63 / 3.41 | 2.74 / 4.59 |

On the shared core the median admission-to-delivery times were 4.10,
1.57 and 2.66 ms respectively. The transfer dominated both elapsed and
thread CPU time. The difference between the two mapped cases matters
when comparing the socket benchmark's contiguous copy with the scene
driver's row copies.

In a separate transfer experiment on CPU 2, send a slot number over
a local socket to a child with two shared destinations. Change one
source byte before each request. Check the changed byte each time and
the entire image at both ends of each iteration. Keep the same rotation
and warmups. Include the request and acknowledgement in elapsed time
and sum parent and child thread CPU time.

| Read | Median / p99 elapsed ms | Median CPU ms |
| --- | ---: | ---: |
| Parent positional read | 3.95 / 5.11 | 3.94 |
| Child with persistent mapping | 1.86 / 3.06 | 1.85 |
| Child mapping and unmapping each image | 3.03 / 4.55 | 3.02 |

After each iteration stop the child halfway through a copy and shrink
the source to half size. All three children exited on SIGBUS without
acknowledging a complete image. The parent verified the previous slot
and reaped each child. The fixture inherits the storage at creation.
It excludes descriptor transfer, replacement after a fault, cancellation,
accounting and concurrent clients. A production worker must isolate the
mapping from the compositor and prevent a faulty client from consuming
other clients' service or exposing their data.

The local archive under `.nucleus/wayland-reference/access-1` contains
the probe executable, manifest, placement CSVs and isolated controls.

| Artifact | SHA-256 |
| --- | --- |
| executable.tar | `224bf62dbb78c8070862dd696e9fa7b508f63374560f4ce4fdc07387637ccbda` |
| results.tar | `772856a0d5c188af201c5259be47a8ddbf78b41c1bc7b233f4e87fd5423ca53e` |
| controls.tar.gz | `9770b151a9bd1d8536a3436440f1d5d9e18d07e8a806661d2dd7a96db3ad26fe` |

### Isolating snapshot access in a live session

Use a fixed-size memfd with `F_SEAL_SHRINK` on both sides of this
experiment. Set the seal before sending the pool. On the mapped side
require the seal before checking extent, a tight full image at offset
zero and no partial repair. Map the file once on the worker and copy
into the existing owned snapshot. Keep the ordered worker handoff,
capture writes, GPU upload and target selection unchanged. Remove
the test-only reader after measurement. Ordinary clients can supply
unsealed files and shrink them while a read is in progress.

Set `NUCLEUS_TEST_DRM_RENDER_NODE` explicitly to the RTX 4090 render
node. Run `collider test 'session-kms.*' --filter WaylandFrameTimingTests`
with the same arm and snapshot probes as the
[full-image comparison](#full-image-delivery-on-the-rtx-4090). Verify
fresh execution, GPU selection and PRIME in the logs. Match one
snapshot in the send-to-presentation interval and one arm for the
selected target per cycle. Measure submission to completion on the
actor. Each row is one 500-cycle session in run order. Latencies give
median and nearest-rank p99 in ms.

| Read | Snapshot | Presentation | Within one refresh | Misses |
| --- | ---: | ---: | ---: | ---: |
| Mapped | 2.08 / 3.89 | 17.79 / 33.14 | 196 | 2 |
| Positional | 4.16 / 4.91 | 30.17 / 34.25 | 8 | 0 |

The preceding target cutoff fell during the snapshot in 151 mapped
and 470 positional cycles. Median completion to arming was 0.06 ms
on both sides. The median selection lead moved from 11.48 to 10.13 ms
between sessions. The clock covers the slowest of the last 64 frames
plus a margin, subject to the refresh cap. Keep the lead and actual
flip in the comparison. Snapshot duration alone cannot predict which
refresh a commit reaches.

Remove timing probes and run `WaylandDeliveryTests/fullImage` with the
same sealed fixture. Use two control runs around two mapped repetitions.
Verify the renderer in each session log. Each row covers 500 cycles
per size. Misses count flips late relative to the selected target.
Count presentation within one refresh from send independently.

| RTX 4090 read | 800 × 600 presentation ms | 4K presentation ms | 4K capture ms | 4K within one refresh | 4K misses |
| --- | ---: | ---: | ---: | ---: | ---: |
| Positional | 17.62 / 18.79 | 29.85 / 34.70 | 13.44 / 16.47 | 5 | 2 |
| Mapped | 17.46 / 18.78 | 12.87 / 28.47 | 14.00 / 16.07 | 447 | 2 |
| Mapped | 17.46 / 18.68 | 13.10 / 28.57 | 13.64 / 16.15 | 443 | 1 |
| Positional | 17.52 / 18.64 | 29.50 / 34.16 | 13.88 / 16.62 | 0 | 1 |

The mapped reader reached presentation within one refresh in 890 of
1,000 cycles and the positional reader in 5. Each recorded three late
flips at 4K and none at 800 × 600. The sealed fixture establishes that
source access can change the selected refresh. The earlier library
reference used an unsealed file in separate sessions. Repeat the
comparison with the unchanged client before claiming parity.

The independent RTX 4070 Ti series used Collider's default boot GPU.
Niri and the physical monitor remained on the RTX 4090. No 4K commit
reached presentation within one refresh. Median presentation took
30.10 ms with positional reads and 30.05 and 30.31 ms with mapped
copies. The corresponding miss counts were 3, 6 and 3. Keep this GPU
separate. Faster source access alone did not recover an earlier flip.

The local archive `.nucleus/wayland-reference/access-1/sessions.tar.gz`
(SHA-256 `867d6289c60aeef26dcc808e51ef1ab9fb3922a3cec33e4495571c09db9c559e`)
retains the two timing fixtures, seven Collider run records and all
16 session logs. Omit the clock and pool probes for the delivery runs.

### Decisions and evidence

Keep the safe worker snapshot. The
[Smithay SHM callback](https://docs.rs/smithay/0.7.0/smithay/wayland/shm/fn.with_buffer_contents.html)
lets its GLES renderer upload borrowed bytes during access. Nucleus
coalesces uploads until recording and can release the client buffer
earlier. A borrowed pointer cannot survive that interval. Compare
isolated copies with the unsealed workload before changing ownership.

For sparse updates, measure whether
the renderer can stage only damage since the **last accepted texture
generation**. CPU snapshot repair can refer to a different generation.
Union changes across coalesced commits and failed submissions. Fall
back to a full upload on uncertain history. Validate against complete
images and preserve transition captures, release and rollback.

For fully changing images compare bounded preparation before the latch
with the current single recording. Charge storage until the last GPU
reader retires. Measure discarded work, input latency and presentation
together. For [GPU policy](../desktop/compositor/display-composition-plan.md#phase-6--raise-gpu-clocks-for-work-that-needs-them)
include sustained client updates without input, the first frame and
lease expiry. Require power and idle measurements before changing policy.
Backend replacement and desktop qualification still require their
controlled comparisons.

Local archives in `.nucleus/wayland-reference/upload-attribution-1`
retain the temporary probes and logs. The copy, lease and monitor swap
archives include link samples. Restore the matching probe sources only
in an isolated replay of the integrated candidate. Select
`residentVersusUpload` with `--repeat 3` for the staging, lease and
monitor swap runs. Select it together with
`WaylandFrameTimingTests` once for the copy run. Keep the two clients'
results separate.

| Archive | SHA-256 |
| --- | --- |
| staging.tar.gz | `fb9acb9b1f9f060e73b1257269365b2f85cd2b1998cca94cf7498b94813ece2a` |
| copy.tar.gz | `cb72f3316a60b4d9e9621a18f7cc42dace40de0586124f94501836ad099878e9` |
| lease.tar.gz | `bb8cf5cd778034c4396651edcaac3532b728c7be54c3aabda945672cac5bdb1b` |
| monitor-swap.tar.gz | `c02a54ff184d73f717969dc9228c603b993f4acb746e037a83dd2ccd2fd0b4d7` |

## Adoption record

Keep a decision per operation and backend with artifact identities, tested
hardware, matched results, noise allowances, pixel and lifetime checks,
rejected alternatives and the condition for reopening. Require a primary
gain beyond measured noise on the integrated workload and all existing
regression gates. Reject added host round trips, full-image copies or
extra queue submissions at the library boundary. Repeat the relevant
matrix on changes to a shader compiler, Skia milestone, synchronization
contract or supported device capability.

The [SHM comparison](render-benchmarking.md#snapshot-reuse-and-native-upload)
changed the pixel path within Graphite. The
[late-frame diagnostic](render-benchmarking.md#diagnosing-full-output-misses)
locates a timing boundary. Neither isolates the cost of replacing a
Graphite operation. Establish that evidence in the controlled comparison.
