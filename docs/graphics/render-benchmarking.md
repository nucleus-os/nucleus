# Render benchmarking

The display clock paces KMS page flips. Use release-built headless lanes for
throughput and the session tiers for presentation. Run benchmarks only while
other worktrees are idle. From the repository root, select the lanes with

```sh
collider build 'benchmark.*'
```

Collider reuses a recorded result for identical inputs. A cached result
counts as the same observation. For a system trace including KMS submission
and page flips, use `collider run --trace`.

The [desktop vision](../strategy/nucleus-desktop-vision.md) defines the experiences
these measurements should explain. For comparisons between desktops, use
the [competitive benchmarking plan](../desktop/desktop-competitive-benchmarking-plan.md).
A same-build regression allowance establishes repeatability for one stack.
It cannot establish a lead over another desktop.

## Wayland protocol measurements

Keep the reference executable, task inputs and raw measurements together.
Choose a fresh output directory for each build being compared.

```sh
out=.nucleus/wayland-reference/baseline
mkdir -p "$out"
collider build benchmark.wayland.linux-x86_64 \
  --results "$out/inputs.json" \
  --output "benchmark.wayland.linux-x86_64:results=$out/results.tar" \
  --output "framework.NucleusWaylandBenchmarks.release.linux-x86_64:tree=$out/executable.tar"
tar -xOf "$out/results.tar" NucleusWaylandBenchmarks/distribution.json
```

The executable uses Collider's shared libraries. Retain the library trees
identified by the task inputs alongside the executable for replay. A benchmark
run requires the same CPU, toolchain, optimization, library versions and
workload parameters for each side of a comparison.

The [driver](../../compositor/compositor-core/Benchmarks/NucleusWaylandBenchmarks)
runs the production handlers on a single thread pinned within the process's
allowed CPU set. One independent socketpair client sends one batch, waits
for its responses and verifies them before proceeding. Each timing starts
before send and ends after decoding. The nested dispatch interval includes
the server's event loop, input emission and flush. Setup, response checks
and teardown fall outside both intervals. Process CPU time covers the whole
sample loop. Peak RSS is the process high-water mark. Each pair must return
open descriptor and surface counts to baseline.

| Batch | Work per exchange |
| --- | --- |
| Sync | Callback completion and ID release |
| Churn | Create 32 live regions, destroy them, then sync to flush all ID releases |
| Input | Damage and commit a surface, deliver pointer motion and frame |
| Descriptors | Transfer one memfd, create and destroy a 4 KiB pool, then sync |
| Registries | Create 16 registries on a fresh connection and receive their advertisements |
| SHM import | Attach and commit a populated 640 × 360 XRGB8888 buffer, copy 921,600 bytes and release |
| Screencopy | Capture a 640 × 360 CPU image into a poisoned SHM destination and destroy the frame |

Verify imported and captured bytes against a known pattern. The desktop
measurements separately include GPU upload, composition and presentation.

Each of three iterations runs ten pairs per workload. Each side warms up for
256 exchanges and records 2,048. For each trial calculate batches per second
from the sum of round-trip durations and nearest-rank p99 for both intervals.
Take the median of the three observations at each pair index on each side.
The one-sided noise allowance is the nonnegative nearest-rank 95th percentile
of the ten relative regressions. For throughput use `1 − second / first` and
for durations use `second / first − 1`. Keep all samples, including stalls,
in the result archive. Review unstable distributions before accepting limits.

### Protocol reference

The [reference distribution](../../compositor/compositor-core/Benchmarks/Reference/wayland-protocol.json)
covers 860,160 measured exchanges on logical CPU 2 of an i9-13900KF.
The retained Linux release archive in `.nucleus/wayland-reference/6`
includes 64 library trees verified against the Collider input manifest.

| Artifact | SHA-256 |
| --- | --- |
| Executable tree | `0fbe3ee6860e6f85d35494c7be2a1be029deb5ba7b355520fe90cd5aa27e4d51` |
| Input manifest | `cf9ad077728c0c43cd644614a7f9ba42b2308183ff7057e8bb1aca852488298a` |
| Raw results | `c0a9fa7729d996c32a959f4460c9c89e2978017c63be06320487ef6bee1e2574` |

| Exchange | Request bytes | Peak reply bytes | Median process CPU ns per batch |
| --- | ---: | ---: | ---: |
| Sync | 12 | 24 | 2,536 |
| Churn | 652 | 408 | 40,186 |
| Input | 32 | 28 | 4,333 |
| Descriptors | 36 | 36 | 4,543 |
| Registries | 192 | 3,776 | 30,181 |
| SHM import | 28 | 8 | 27,319 |
| Screencopy | 40 | 96 | 25,667 |

The largest live set in this driver is ten persistent objects plus 32
regions. The single outstanding batch bounds the reply bytes a peer must
drain. Process RSS reached 53,840 KiB before the first JSON export and
223,032 KiB across iterations including the prior exports. Measure server
memory separately during sustained connection churn. Throughput allowances
range from 0.5% to 1.7%. Short exchanges have more variable tails. Inspect
the paired raw observations for descriptors and input even when the p99
comparison passes.

### Full-image SHM reference

After the original seven workloads, run the same socket peer and CPU endpoint
at [800 × 600](../../compositor/compositor-core/Benchmarks/Reference/wayland-shm-800x600.json)
and [3840 × 2160](../../compositor/compositor-core/Benchmarks/Reference/wayland-shm-3840x2160.json).
Each side uses 256 warmup and 2,048 measured exchanges at 800 × 600 and
32 warmup and 256 measured exchanges at 3840 × 2160. Both use three
iterations of ten pairs. Preserve separate distributions and verify every
trial's pixels, response count and cleanup. The 276,480 timed exchanges
on CPU 2 measure the full copy in each direction, excluding GPU work.

| Size | Operation | Exchanges/s | Median trial p99 round trip (µs) | CPU ns/exchange |
| --- | --- | ---: | ---: | ---: |
| 800 × 600 | Import | 14,952 | 78.9 | 67,121 |
| 800 × 600 | Capture | 14,739 | 79.4 | 68,004 |
| 3840 × 2160 | Import | 752 | 1,674.5 | 1,328,839 |
| 3840 × 2160 | Capture | 416 | 2,854.4 | 2,415,299 |

The 128-sample pilot put the 800 × 600 p99 at the second-slowest exchange
and showed up to 25% same-build variation. The longer series reduced that
allowance below 1%. At 3840 × 2160 the import p99 remains sensitive to
outliers. Pair eight moved from 1.60 to 1.84 ms while the throughput
allowance was 1.2%. Inspect the individual tails alongside CPU and throughput
before accepting a candidate. Keep worker wait time in the round trip and
exclude it from actor occupancy. The desktop session below separately
measures commit-to-presentation latency and a region capture.

The release archive at `.nucleus/wayland-reference/shm-2` includes all 66
library trees verified against the manifest.

| Artifact | SHA-256 |
| --- | --- |
| Executable tree | `8d1408247f980cc5c2795d1437998a5344f1b180cd1f787a714d5f80350f2784` |
| Input manifest | `f30db7c12d36bc2ab1a3183e528e85a0064680c6cfe679d9b827480b0af71870` |
| Raw results | `48f8ea1a46bd101f37d499cf543d967ca450dea34c0dc935e6833d8c79a8728c` |

## Wayland session delivery

Run the [external peer](../../integration-tests/session/Tests/NucleusSessionTests/WaylandDeliveryTests.swift)
against the shipped session on the virtual KMS seat. Keep unrelated builds
and other benchmarks idle.

```sh
collider test 'session-kms.*' --filter WaylandDeliveryTests --repeat 3
```

Each session runs three warmup cycles, then ten pairs of 25 cycles per side.
One cycle measures an evdev key strike to receipt of the corresponding
`wl_keyboard.key` press, a populated 640 × 360 XRGB8888 memfd commit to the
monotonic timestamp in its presentation feedback, and a 64 × 64 output-region
capture from request to receipt of `ready`. Verify the center pixel after
each capture. Wait for buffer release before writing the next image. A
screencopy request follows each presentation, so the two intervals share
the same refresh cadence.

The [reference samples](../../integration-tests/session/Reference/wayland-delivery.csv)
and [distribution](../../integration-tests/session/Reference/wayland-delivery.json)
use the Linux x86_64 release build with Swift 6.4.3, libwayland 1.26.0,
kernel 7.3.0-15-generic and one vkms output at 16,665,556 ns per refresh.
For each side take the median over its 25 cycles, then the median over
three sessions at the same pair index. Use the same relative regression
rule as the protocol measurements. The distribution also reports the
nearest-rank p99 across all 1,500 cycles and the presentation and missed
deadline counts for each session.

The second case repeats the same measurement with three additional peers.
Before each input, one sends 1,024 syncs and validates the 2,048 replies
after capture. Another offers the same burst without reading and is
replaced on disconnection. A fresh connection sends a memfd with its
registry request, waits through the foreground cycle, creates and destroys
a 4 KiB SHM pool with that descriptor, synchronizes and disconnects.
This measures delayed protocol delivery. Phase 5 separately needs storage
worker delays after a complete request.

The [loaded samples](../../integration-tests/session/Reference/wayland-pressure.csv)
and [paired distribution](../../integration-tests/session/Reference/wayland-pressure.json)
record 1,500 presentations with zero missed deadlines. Each loaded session
replaced 50 blocked peers including warmup. Median keyboard latency rose
from 0.173 ms at idle to 0.601 ms under load. Compare each condition with
its own distribution. Keep deadline counts separate from latency because
the input interval changes where the next commit falls within the refresh.

## Desktop responsiveness

Use this procedure for [desktop concurrency](../desktop/desktop-concurrency-plan.md)
and the [render pipeline](render-concurrency-and-presentation-pipeline-plan.md).
It defines qualification work. The existing Wayland measurements above
remain the protocol and session references. Their key-to-client interval
ends at event receipt. A separately submitted image cannot establish how
long a key took to become visible.

### Follow an input through a displayed frame

Use an independent client that changes a known pixel pattern in response
to a numbered input. Record the kernel sample, acquisition, policy delivery,
client observation, responding commit, latch, revision publication,
preparation, queue wait, recording, GPU submission and completion, atomic
acceptance, page flip and client feedback. Give each observation the
relevant surface, output, generation and sequence identities. Record
coalesced samples, cancelled revisions, skipped targets, discarded feedback
and unpresented commits separately. A later unrelated frame cannot close
the sample. Count every offered input, including those with no response.

For the cursor, correlate the authorized position with the actual cursor
or combined flip and confirm the hotspot in the displayed image. Report
kernel input to flip separately from input to light. Physical input-to-light
claims require a calibrated external sensor or synchronized camera and
a reported uncertainty. Neither a submitted atomic request nor a client
timestamp establishes visible light. Keep capture instrumentation out of
timing runs when it changes the path. Use matched pixel verification runs.

Use the [platform time base](../architecture/nucleus-runtime-architecture.md#presentation-clocks).
Record calibration and error before comparing clock domains. Compute
ready-to-run delay separately from execution time and wall-clock waiting.
Trace owner, source, admission and wake times, queue occupancy and oldest
age, service rounds, lock waits, worker utilization, retained storage and
outstanding obligations. Avoid raw keys, text, credentials and file content.
Record trace drops. Repeat incomplete traces before drawing conclusions.

### Workloads and expected progress

Run deterministic interleavings with virtual time and controlled fixture
dependencies first. Run the shipped session through the normal interfaces
of the [session tiers](../architecture/nucleus-runtime-architecture.md#session-testing).
Inject internal stalls only in fixtures. Use external clients, CPU load,
ordinary session transitions and system traces in the installed product.

| Controlled condition | Required observation |
| --- | --- |
| UI actor busy for 500 ms | A published spring and fling keep moving on configured surfaces. No user callback runs off its owner. Resume delivers each completion once. |
| Compositor policy stalled | Previously authorized output work and kernel event processing progress. No invented focus, lock acknowledgement or new client commit appears. |
| Recording stopped | Healthy input and protocol service continue. Display events and eligible cursor-plane moves progress. |
| GPU completion held | No premature reuse or feedback. Control and unrelated ready devices progress. A dependent output preserves the last permitted image. |
| One flip withheld | Other ready outputs keep their cadence. The stalled CRTC accumulates bounded state and resumes with current content. |
| X reply and file jobs held | A native foreground client continues. Worker and retained-result caps hold through delayed delivery and cancellation. |
| Protocol burst and churn | Rotate healthy connections while another floods, stops reading or withholds acknowledgements. Measure per-source service gaps. |
| CPU workers saturated | Fill preparation and background queues independently. Show reserved service for control and input under the qualified CPU allocation. |
| External CPU and GPU contention | Run a foreground workload on the same GPU and saturate the permitted CPUs. Record both client and compositor progress, scheduling delay, deadline loss, power and thermal state. |
| Scene replacement | Publish thousands of revisions with one changed leaf, then full invalidations. Bound copied payload, live bytes, retirement backlog and presentation age. |
| Lock or device loss | Interrupt each handoff, including after kernel acceptance. Drain old uses, reject stale generations and verify secure coverage before lock acknowledgement. |
| Idle after saturation | Stop all producers, drain accepted work, return to the expected cache and descriptor baseline and measure idle wakeups. |

Combine the highest-cost scene, peer pressure, cursor motion, capture and
mixed refresh. Include direct scanout and composition on different outputs,
both shared and separate render and display devices where available.
Repeat each overload through recovery. Separate driver or hardware limits
from runnable work delayed on an owner. Preserve the evidence for both.

### Acceptance and reporting

1. Fix the runtime, hardware, CPU allowance, display modes, render and
   display devices, driver, workload, offered rate, warmup, measurement
   duration, tracing policy and seeds. Record any scheduler hints and
   active GPU performance lease. Use optimized builds without sanitizers
   for timings. Run race, ownership and memory checks separately.
2. Capture at least ten matched same-build pairs before a migration. Freeze
   the one-sided 95th percentile allowance per metric using the protocol
   rule above. Alternate run order for at least ten matched candidate pairs.
   Keep the original baseline and the immediate predecessor for cumulative
   drift. Investigate unstable results before accepting a budget.
3. Report p50, p95, p99, maximum, sample count and misses per workload,
   output and path. Use a dedicated long run with at least 100,000 samples
   per reported population for p99.9. Label smaller populations insufficient
   for that percentile. Never pool a slow output with a fast one. Record
   raw observations, dropped work and censored waits alongside percentiles.
4. For supported load require no additional deadline misses, no missed
   eligible service rounds and median paired regressions within allowance
   for p99 input delivery, input to corresponding presentation, actor
   occupancy, prepared-frame age and foreground throughput. Use absolute
   differences for zero baselines. Set explicit service and memory ceilings
   before testing. Compare idle wakeups, power, CPU, peak bytes and
   foreground frame times before accepting scheduler tuning.
5. For forced stalls, declare the affected resources and allowed degradation
   beforehand. Require exact lifetime and security behavior, bounded queues,
   forward progress on independent work and recovery without replaying stale
   state. Report actual deadline misses on constrained resources. Never
   count an omitted frame as a successful deadline. Recheck normal load
   after saturation and retain the failure schedule as a regression.

Store raw measurements and build inputs as Collider artifacts. Link a
summary with the scenario, comparison, limitations and decision from the
owning phase. Hardware claims use the [seat record](../desktop/compositor/compositor-hardware-qualification.md).
