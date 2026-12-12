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
