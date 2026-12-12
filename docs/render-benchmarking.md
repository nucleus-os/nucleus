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
