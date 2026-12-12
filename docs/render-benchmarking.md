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

The [driver](../compositor/compositor-core/Benchmarks/NucleusWaylandBenchmarks)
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

The [reference distribution](../compositor/compositor-core/Benchmarks/Reference/wayland-protocol.json)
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

## Wayland session delivery

Run the [external peer](../integration-tests/session/Tests/NucleusSessionTests/WaylandDeliveryTests.swift)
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

The [reference samples](../integration-tests/session/Reference/wayland-delivery.csv)
and [distribution](../integration-tests/session/Reference/wayland-delivery.json)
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

The [loaded samples](../integration-tests/session/Reference/wayland-pressure.csv)
and [paired distribution](../integration-tests/session/Reference/wayland-pressure.json)
record 1,500 presentations with zero missed deadlines. Each loaded session
replaced 50 blocked peers including warmup. Median keyboard latency rose
from 0.173 ms at idle to 0.601 ms under load. Compare each condition with
its own distribution. Keep deadline counts separate from latency because
the input interval changes where the next commit falls within the refresh.
