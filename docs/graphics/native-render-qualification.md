# Native render qualification

## Invariant

Compare the same visible result and every obligation it carries. A faster
recording that delays presentation, loses a capture, changes an edge or
moves work to another process fails. Qualify an operation on a particular
backend and workload. Keep an independent reference for its semantics.

Use [driver-managed clocks](../architecture/nucleus-runtime-architecture.md#gpu-clocks)
for current qualification. The clock service and its client have been
removed. The leased runs and temporary clock controls below document
historical comparisons only. Repeat the automatic controls on physical
output before attributing a change to rendering or scheduling.

## Frame attribution controls

Which measured operation can exceed a frame budget on its own? Run
`collider test gpu-drm.linux-x86_64 --trace --filter gpuDRM_frameControls`
on the display GPU with virtual KMS. Keep the Collider log and trace
together. Load the [frame inspector](render-benchmarking.md#frame-inspector).
The [test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FrameControlTests.swift)
drives the presenter directly. Pair its accepted and presented serials
with the corresponding paint miss in this single-output recording. A
frame takes its serial as it is submitted, after its paint. This
checks that the inspector names the stage each input overloads. Its
durations say nothing about the desktop's own cost, which only the
physical display measures.

```sql
SELECT ts,upid,name,value FROM nucleus_points
WHERE name IN ('swift.renderer.record.serial','swift.producer.paint.miss_ns')
ORDER BY ts;
```

Require one paint repaint per frame except the external image, which
has one acquire and no paint. Check exact VKMS writeback RGB at (0,0),
(31,31), (32,32) and (100,100). Warm up in blue and establish a green
baseline after insertion. Turn the first 32 × 32 pixels red with full
damage, then restore green with local damage. Require full output and
1,024 damaged pixels respectively. This controls excess composition
damage. Both frames still need scanout delivery.

On December 19, 2026 the 210957 UTC GPU DRM trace on a shared RTX 4090
with driver 620.73.04 and validation enabled recorded eight flips at
1024 × 768, 60.004 Hz. No trace loss was reported. Exclude the initial
modeset timestamp preceding acceptance. Full and sparse damage covered
786,432 and 1,024 pixels. The following controls used 2048 × 2048
images. Times are ms from render entry for KMS acceptance and readiness
(the later of acceptance and the render fence). Paint and compositor
GPU durations can overlap other work.

| Input and reference | Paint miss | Accepted | Ready | GPU |
| --- | ---: | ---: | ---: | ---: |
| 50,000 one-pixel blends, blue | 55.432 | 57.610 | 57.610 | 0.263 |
| 3,072 full-image compositor blends, green | 7.204 | 8.522 | 41.774 | 33.561 |
| 3,072 full-image client blends, blue | none | 1.716 | 35.427 | 0.028 |
| One 32 × 32 blend, green | 0.081 | 1.616 | 1.616 | 0.050 |

The separate client device signaled its exported acquire 33.213 ms
after acceptance. Compare against one nominal refresh from render entry,
an experimental budget independent of the desktop scheduler. Require
the producer or GPU duration alone to exceed that budget, or the
acquire signal to follow it after on-time acceptance. Require recovery
within budget. Repeat attribution if a different device or concurrent
load changes these conditions. A single run on a shared desktop cannot
set regression limits. Keep timing thresholds out of pixel tests.

Replay the observed offsets in ns, a GPU overrun before atomic
acceptance, an inconsistent completion and two ambiguous waits. Require
agreement in every row. A missing acquire timestamp or a large residual
cannot establish a GPU bottleneck.

```sql
WITH controls(expected,accepted,ready,producer,acquires,acquire,gpu) AS (
  VALUES ('producer',57609759,57609759,55432170,0,NULL,263040),
         ('GPU execution',8522495,41774193,7204028,0,NULL,33561344),
         ('GPU execution',22000000,22000000,0,0,NULL,18000000),
         ('unresolved',22000000,20000000,0,0,NULL,18000000),
         ('client acquire',1715672,35427044,0,1,34929038,27616),
         ('ready by target',1616416,1616416,80581,0,NULL,50336),
         ('unresolved',1000000,35000000,0,1,NULL,33000000),
         ('unresolved',1000000,35000000,0,0,NULL,100000)
)
SELECT expected,nucleus_render_evidence(16665556,accepted,ready,producer,
                                        acquires,acquire,gpu) AS observed
FROM controls;
```

For desktop traces use the actual scene-to-target interval. On the
December 17 native storage trace at 074959 UTC the query below returned
101 ready by target, two producer overruns and four unresolved frames.
Shadow misses alone took 10.404 and 17.300 ms against 3.433 and
3.068 ms available. One other late submission and one late render
fence lacked sufficient evidence. Two initial flips had invalid timing.

```sql
SELECT boundary,evidence,count(*) FROM nucleus_render_controls GROUP BY 1,2;
SELECT c.upid,c.submission,c.budget_ns,s.shadow_miss_ns
FROM nucleus_render_controls c JOIN nucleus_stages s USING(upid,output,generation,submission)
WHERE c.evidence='producer';
```

## Shadow cache

Run the [planner tests](../../frameworks/rendering/Tests/FramePlanningTests/PresentationWalkTests.swift)
at fractional output density. Check that scaling changes the destination
and a bounds resize changes the source. Run the [image tests](../../frameworks/rendering/Tests/FrameExecutionTests/PaintedImagesTests.swift)
for sharing, independent output and layer retirement, discard before
submission and eviction under pressure. They need no device. Run the
[producer tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/PaintProducerTests.swift)
in `gpu-headless.linux-x86_64` for the pixels. Run
`gpu-drm.linux-x86_64 --filter gpuDRM_shadowReuse` for virtual display
writeback. Require the initial blue shadow and its replacement in red
to rasterize once each. Repainting the content, changing the offset
and halving the layer scale must reuse the shadow and clear old pixels.
Run the [shadow pixel test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ShadowPixelTests.swift)
after changing how a shadow is drawn. It compares a shadow drawn in parts
with its whole image over white, at fractional positions, scales and output
densities. Require an exact match along the edges of an unscaled layer, one
code value at most elsewhere, and no pipeline the warm-up missed.

Trace `nativeFrameResponse` with the [frame inspector](render-benchmarking.md#frame-inspector).
Keep the fixture and installed shell separate. Compare the opening
animation with the settled window. A shadow miss records the entire
production interval. Check for allocation and scheduling waits inside it.

```sql
SELECT upid,name,count(*),max(value) FROM nucleus_points
WHERE name GLOB 'swift.producer.shadow.*' GROUP BY 1,2;
SELECT s.upid,s.submission,s.shadow_miss_ns,d.blocked_ns,max(z.dur) AS allocation_ns
FROM nucleus_stages s JOIN nucleus_dispatch_cost d USING(request_id)
JOIN nucleus_dispatch_windows w USING(request_id) JOIN thread_track t ON t.utid=w.utid
JOIN slice z ON z.track_id=t.id AND z.ts>=w.ts AND z.ts+z.dur<=w.ts+w.dur
WHERE s.shadow_miss_ns>0 AND z.name GLOB '*allocateImageMemory*'
GROUP BY 1,2 ORDER BY allocation_ns DESC LIMIT 6;
```

On December 17, 2026, the two long misses in the 074959 UTC trace
included Vulkan image allocations of 10.243 and 17.135 ms. Dispatch
was blocked for 10.129 and 17.002 ms. The December 19 replay at 212230
UTC keyed shadows by exact screen geometry. Scaling the window from
95% to 100% still produced 19 and 22 misses with peaks of 13.148 and
9.105 ms. Rounding backing dimensions to multiples of 128 pixels
(212652 UTC) left peaks of 9.129 and 10.183 ms. A nine-slice prototype
changed channels by up to three code values against a full blur on
white at quarter-pixel positions. Reconsider sliced rendering for
true bounds changes only with a pixel match within one code value.

The 213042 UTC replay on December 19 rasterized in layer coordinates
and scaled the quad. The fixture recorded 50 hits and one miss, the
installed shell 159 hits and three misses. The longest individual
miss took 0.377 ms. All 46 application responses passed their center
pixel checks. Of 109 composed frames, 103 were ready by target. Two
initial flips had invalid timing. Two submissions and two render
fences crossed target. One submission had only 0.672 ms available for
0.372 ms of paint and 0.376 ms of shadow production. The other three
remain unresolved. Perf skipped 24 samples with no reported trace loss.
These are diagnostic runs on a shared RTX 4090 with virtual KMS,
driver 620.73.04 and concurrent build activity. They establish reuse
during scaling. They do not bound allocation latency during a resize.

### Allocation cost at window opening

Do Vulkan allocations explain the remaining misses? Load the frame
inspector on each December 19 trace above. Count completed Skia
allocator calls on the dispatch thread inside each output request. These intervals can overlap producer and
submission stages. Never add them to those stage totals. Check frees
against the last valid flip in each compositor process separately.

```sql
WITH allocations AS (
  SELECT t.utid,z.ts,z.dur FROM slice z JOIN thread_track t ON t.id=z.track_id
  WHERE z.name GLOB '*VulkanAMDMemoryAllocator::allocate*Memory(*' AND z.dur>=0
)
SELECT s.upid,s.submission,c.boundary,c.budget_ns,c.accepted_ns,c.ready_ns,
       count(a.ts) AS calls,sum(a.dur) AS alloc_ns,max(a.dur) AS peak_ns,
       d.blocked_ns
FROM nucleus_stages s JOIN nucleus_dispatch_windows w USING(request_id)
JOIN nucleus_dispatch_cost d USING(request_id)
JOIN nucleus_render_controls c USING(upid,output,generation,submission)
LEFT JOIN allocations a ON a.utid=w.utid AND a.ts>=w.ts AND a.ts+a.dur<=w.ts+w.dur
GROUP BY s.request_id
HAVING c.boundary!='ready by target' OR calls>0 ORDER BY 1,2;
SELECT upid,submission,target-scheduled AS lead_ns,wake_delay_ns,latch_ns,
       target-scene AS budget_ns,ready_margin_ns
FROM nucleus_frames WHERE submission IN (2,3,4,47);
SELECT h.upid,count(*),min(z.ts-f.last_flip),max(z.dur)
FROM slice z JOIN thread_track t ON t.id=z.track_id JOIN thread h USING(utid)
JOIN (SELECT upid,max(flip_ns) AS last_flip FROM nucleus_frames GROUP BY upid) f USING(upid)
WHERE z.name GLOB '*VulkanAMDMemoryAllocator::freeMemory*' AND z.dur>1000000
GROUP BY h.upid;
```

The fixture missed submission 2 in all three captures. Its 21 image
and buffer allocations took 0.496, 0.565 and 1.007 ms respectively.
Even subtracting all of that time from scene to acceptance leaves
1.375, 1.606 and 2.779 ms against budgets of 0.739, 0.675 and 0.672 ms.
The earlier captures also show individual allocations above 8 ms on
submission 6. In the cached run no allocation inside any of the 109
dispatches exceeded 0.178 ms. All 13 compositor frees over 1 ms began
at least 228 ms after the last flip of their process.

In the cached run both compositors scheduled submission 2 with 1 ms
of lead. The installed shell case missed that submission without
allocating. Its submission 3 spent 0.703 ms in 27 allocations and
crossed the fence target by 0.150 ms. Submission 47 allocated nothing
and crossed by 0.213 ms. None of the four late dispatches blocked.
These measurements cover the host allocator on the dispatch thread.
They cannot attribute the fence delays to GPU work or contention.

### First scheduled frames

Compare request, scheduled wake-up, readiness and actual flip separately.
Use the same inspector and allocation query on the December 19 213042
and 214904 UTC traces. Exclude invalid modeset flips from display timing.

```sql
SELECT f.upid,f.submission,f.target-f.request AS requested_lead_ns,
       f.target-f.scheduled AS lead_ns,f.ready_ns-f.scheduled AS cost_ns,
       f.ready_margin_ns,f.flip_ns-f.target AS flip_error_ns,
       s.frame_snap_ns,s.paint_miss_ns,s.shadow_miss_ns
FROM nucleus_frames f JOIN nucleus_stages s USING(upid,output,generation,submission)
WHERE f.submission BETWEEN 2 AND 4 OR f.ready_margin_ns<0 AND f.flip_ns IS NOT NULL
ORDER BY 1,2;
```

Before the clock change, submission 2 was requested 12.062 and
17.159 ms before target but scheduled with 1 ms of lead. It took
4.298 and 1.286 ms from scheduled wake-up to readiness. The latter
repaint had no damage. Its measured cost plus margin left 2.286 ms
for the next frame, which took 2.436 ms.

With a half-refresh wake-up floor for the first two timed frames,
both outputs began submission 2 immediately on demand. The fixture
and installed shell had 4.252 and 3.534 ms to spare at readiness.
Their virtual flips still followed target by 12.420 and 13.137 ms.
Check the grid phase after the invalid modeset timestamps before
attributing those delays. Submission 3 had 8.333 ms of lead on both
outputs. Submission 4 used measured leads of 3.554 and 5.991 ms.
The replay passed all 46 application pixel checks. Perf skipped 15
samples with no reported trace loss on the shared RTX 4090 with a
browser running. This single replay establishes wake-up behavior.
Physical display latency remains unmeasured.

Of 107 composed frames, 103 were ready by target and two had invalid
initial flips. Both late submissions occurred with the installed shell.
Submission 6 began immediately with 1.534 ms remaining and took 2.166 ms.
Submission 10 spent 14.424 ms snapping the frame recording, including
14.319 ms in a Vulkan image allocation during Graphite resource
preparation. Dispatch blocked for 14.053 ms. Neither paint nor shadow
missed.

### Titlebar blur and GPU clock contention

Separate the reason Graphite needs an image from the reason allocation
waits. Match the installed shell opening by 682,520 damaged pixels,
ten operations and the order of the two image allocations. Submission
numbers vary. The 214904 UTC trace has no image descriptors. Two
December 19 replays of `nativeFrameResponse` on the same RTX 4090
recorded successful Graphite `vkCreateImage` descriptors on the calling
thread (215528 and 215649 UTC). The latter also recorded device clip
bounds and sigma on filtered image draws. Both passed the application
pixel checks. Perf skipped 19 and 17 samples respectively. The
`graphite.image` and `graphite.imageBlur` markers below exist only in
those diagnostic captures.

The [titlebar](../../desktop/compositor/Sources/CompositorWindowScene/WindowSceneAuthor.swift)
uses a [backdrop image filter](../../backends/skia/Sources/Renderer/render/Backdrop.swift).
In the installed shell replay the sigma-9 clip grew from 782 × 28
to 786 × 29. The first 29-pixel clip in both processes coincided
with a new 512 × 32 RGBA16F color image and D16 depth attachment.
Earlier passes had 512 × 16 storage. Skia's `GetApproxSize` rounds
small backing dimensions to powers of two with a minimum of 16.
`VulkanCaps::buildKeyForTexture` includes both dimensions and format.
`ResourceProvider::findOrCreateTexture` therefore cannot reuse either
smaller image for the taller pass. Later clips of both heights needed
no further 512 × 32 pair.

The first allocation in each matched replay was color (0.132 and
0.081 ms), followed by depth (0.029 and 0.028 ms). This identifies
color as the likely 14.319 ms call by replay. The original descriptor
is unknown.

The December 19 220322 UTC replay checked the
[moving-layer rule](../desktop/compositor/shell-agnostic-compositor-architecture.md#the-same-desktop-at-every-scale)
at scale 1. The titlebar retained its 28-point layout height. For the
matched installed shell frame the transformed height was 27.492 px.
The top at 89.696 and bottom at 117.188 touched rows 89 through 117.
The adjacent frames covered 28 rows each. All 56 nonempty device clips
matched the floor of the top and ceiling of the bottom, including 33
covering 29 rows. The other 46 clips were empty on client-only damage.
Across 102 paired draws the titlebar bottom matched the client top
exactly. The settled titlebar spanned 84 to 112. This checks geometry
only. Preserve fractional edges when investigating scratch texture reuse.

Both application pixel runs passed. Perf skipped 20 samples. The temporary
`geom` marker recorded sigma, destination x, y, width, height, bottom,
device clip top and bottom, and rounded source width and height for
image draws wider than 700 px. Load the frame inspector before querying.

```sql
WITH draws AS (
  SELECT s.upid,s.submission,str_split(z.name,':',1) AS sigma,
         cast(str_split(z.name,':',3) AS REAL) AS y,
         cast(str_split(z.name,':',5) AS REAL) AS h,
         cast(str_split(z.name,':',6) AS REAL) AS bottom,
         cast(str_split(z.name,':',7) AS INT) AS ct,
         cast(str_split(z.name,':',8) AS INT) AS cb,z.name
  FROM nucleus_stages s JOIN nucleus_dispatch_windows w USING(request_id)
  JOIN thread_track t ON t.utid=w.utid
  JOIN slice z ON z.track_id=t.id AND z.ts>=w.ts AND z.ts+z.dur<=w.ts+w.dur
  WHERE z.name GLOB 'geom:*'
)
SELECT count(*),max(b.h),max(abs(b.bottom-c.y)),sum(b.cb>b.ct),
       sum(b.ct=floor(b.y) AND b.cb=ceil(b.bottom)),sum(b.cb-b.ct=29)
FROM draws b JOIN draws c USING(upid,submission)
WHERE b.sigma='9.00' AND c.name GLOB '*:800:600';
```

```sql
SELECT s.upid,s.submission,s.damage_pixels,s.operations,z.name,z.dur
FROM nucleus_stages s JOIN nucleus_dispatch_windows w USING(request_id)
JOIN thread_track t ON t.utid=w.utid
JOIN slice z ON z.track_id=t.id AND z.ts>=w.ts AND z.ts+z.dur<=w.ts+w.dur
WHERE s.damage_pixels=682520 AND (z.name GLOB '*allocateImageMemory*'
  OR z.name GLOB 'graphite.*')
ORDER BY z.ts;
SELECT s.upid,s.submission,s.damage_pixels,z.name,count(*) calls FROM nucleus_stages s
JOIN nucleus_dispatch_windows w USING(request_id)
JOIN thread_track t ON t.utid=w.utid
JOIN slice z ON z.track_id=t.id AND z.ts>=w.ts AND z.ts+z.dur<=w.ts+w.dur
WHERE (z.name GLOB 'graphite.*lur clip=*' OR z.name GLOB 'graphite.image 512x*') AND s.submission BETWEEN 2 AND 14 GROUP BY 1,2,3,4 ORDER BY 1,2;
```

In the original capture all four uninterruptible waits inside the
allocation ended with wake-ups from `nucleus-gpu-performance` (14.053 ms
total). All 14 samples of that service thread during allocation include
NVML, the NVIDIA ioctl and GPU system processor polling. The service
also woke the compositor during the 12.968 and 8.970 ms allocations at
212230 UTC and the 8.845 ms allocation at 212652 UTC. Other waits in
those traces ended with wake-ups from Chrome or `nvidia-smi`.

Use the first query on any of these traces. The second uses the service
thread and allocation interval from 214904 UTC only.

```sql
WITH alloc AS (
  SELECT z.id,z.ts,z.dur,t.utid,h.upid
  FROM slice z JOIN thread_track t ON t.id=z.track_id JOIN thread h USING(utid)
  WHERE z.name GLOB '*allocateImageMemory*' AND z.dur>1000000
)
SELECT a.upid,a.id,a.dur,p.name,count(*) AS wakes,sum(b.dur) AS blocked_ns
FROM alloc a JOIN thread_state b ON b.utid=a.utid AND b.ts>=a.ts
  AND b.ts+b.dur<=a.ts+a.dur AND b.state='D'
JOIN thread_state r ON r.utid=b.utid AND r.ts=b.ts+b.dur AND r.state='R'
LEFT JOIN thread w ON w.utid=r.waker_utid LEFT JOIN process p ON p.upid=w.upid
GROUP BY a.id,p.upid;
WITH RECURSIVE stack(id) AS (
  SELECT callsite_id FROM perf_sample WHERE utid=556
    AND ts BETWEEN 437672234180560 AND 437672248499154
  UNION ALL
  SELECT c.parent_id FROM stack s JOIN stack_profile_callsite c ON c.id=s.id
)
SELECT f.name,m.name,count(*) FROM stack s
JOIN stack_profile_callsite c ON c.id=s.id
JOIN stack_profile_frame f ON f.id=c.frame_id
JOIN stack_profile_mapping m ON m.id=f.mapping
GROUP BY 1,2 ORDER BY 3 DESC LIMIT 32;
```

The observations suggest contention during privileged clock changes.
They do not identify a specific driver lock or NVML operation. Repeat
the opening with automatic clocks, holding blur footprint and image
keys fixed. Attribute any remaining waits separately.

### Nsight Graphics captures

Use the Linux x64 Nsight Graphics host directory containing
`ngfx-capture` on `PATH`. Select the display GPU's render node with
`NUCLEUS_TEST_DRM_RENDER_NODE`. Capture one named frame per invocation.
The [fixture](../../desktop/compositor/Tests/CompositorRendererLinuxTests/VulkanFrameCapture.swift)
marks the start and end explicitly because offscreen rendering has no
swapchain present. Collider runs the complete filtered test first.
The launcher then runs it serially with Vulkan validation, terminates
it when the capture closes and leaves a `.ngfx-capture` under
`.nucleus/nsight`. Keep the files local. Use a separate invocation
for RenderDoc or Perfetto.

```sh
for frame in backdrop-full-2 backdrop-cold-5
do
    collider test gpu-headless.linux-x86_64 --filter gpuHeadless_fractionalBackdropScratchPreservesPixels --nsight "$frame"
done
collider test gpu-headless.linux-x86_64 --filter RepairPixelTests --nsight repair-composed-6-partial
```

Open the captures offline in Nsight Graphics. With the native
`ngfx-mcp` server, use `graphics_debugging_replay.open_capture`,
`get_event_info`, `get_event_details` and `get_shaders`. Walk the
submitted commands under each queue submission. Compare render areas
and shader hashes across files. Handles and event indices are local
to one capture. Close each file before opening the next.

On the RTX 4090 with Nsight Graphics 2026.4.1 the full-copy and cold
captures of the middle fractional position each submitted once and
recorded 13 render passes and 14 draws. The render areas and all eight
vertex and eight fragment shader hashes matched. The cold path removed
both image copies and reduced pipeline barrier commands from 15 to 13.
The two blur stages at 352 × 16 and the two at 199 × 20 remained.

For `repair-composed-9-partial`, count the first submission alone.
Nsight and RenderDoc agreed on 17 render passes, 29 draws, 18 barrier
commands and no image-to-image copies. The two later submissions each
convert and read back one output. The [fixture's wait loop](../../desktop/compositor/Tests/CompositorRendererLinuxTests/GraphiteAsyncTestSupport.swift)
polls completion before readback. Exclude that polling when reasoning
about compositor scheduling. Use the physical display and a separate
profiling run to attribute cost.

### RenderDoc captures

Use RenderDoc to inspect Vulkan commands and replay pixels. Keep the
ordinary test's readback as the reference. Measure on a separate physical
display run without capture or validation.

Unpack the [Linux RenderDoc distribution](https://renderdoc.org/builds)
and set `RENDERDOC` to its root. Select the display GPU through
`NUCLEUS_TEST_DRM_RENDER_NODE` as for the ordinary GPU lanes.

```sh
collider test gpu-headless.linux-x86_64 --renderdoc "$RENDERDOC" --filter gpuHeadless_fractionalBackdropScratchPreservesPixels
collider test gpu-drm.linux-x86_64 --renderdoc "$RENDERDOC" --filter gpuDRM_backdropMatchesFullCopy
collider test gpu-drm.linux-x86_64 --renderdoc "$RENDERDOC" --filter gpuDRM_aBufferWithoutAlphaCoversWhatIsBehindIt
```

Each invocation prints a fresh directory below `.nucleus/renderdoc`.
The renderer tests run serially with validation and a private layer
manifest. A filter that records nothing fails. Open the `.rdc` files in
RenderDoc or export the commands with
`"$RENDERDOC/bin/renderdoccmd" convert -f "$CAPTURE" -c xml -o "$CAPTURE.xml"`.

Run `python3 tools/renderdoc-report.py "$CAPTURES" --passes --bindings` on each
backdrop directory. Compare the final FP16 attachment of each full
copy (1–3) with its cold (4–6) and primed (7–9) counterparts. The
blur must sample the composition into a different texture before
writing back. Inspect the blurred edge at (511, 100). Compare full
copy 10 with cold 11 for a sigma-one blur followed by zero blur.
The second effect needs an independent source for saturation. Expect
two image copies per full reference, zero in 4–9 and one in 11.
Use `--baseline` for the encoder, painting and repair readbacks below.

With `--passes`, require one capture label enclosing each rendering
pass. Check its context, recording, pass index and render extent and
inspect the attached color resource. Use the reporter from the recording
revision for captures made before labeling. On the RTX 4090, RenderDoc
1.47 replayed all eleven backdrop captures with 127 labeled passes.
The reference and optimized images matched byte for byte. Two successive
512×16 passes of the first reference wrote different scratch images.
An extent cannot identify a resource or a pass.

Capture the retained stack and a full replay of the same scene at first
use, at reuse, on a second output while the first keeps the stack, and
once the stack gave way. Run the reporter on the printed directory.

```sh
collider test gpu-headless.linux-x86_64 --renderdoc "$RENDERDOC" --filter 'gpuHeadless_retainedStackMatchesReplay|gpuHeadless_aSecondOutputAndAnEvictionLeaveTheStackRight'
python3 tools/renderdoc-report.py "$CAPTURES" --passes --bindings
```

Follow the bound image from the retained write into composition, then
into the output conversion and display readback. The foreground draws
after the retained sample. On reuse, require the scene to sample an
image outside the frame's render and copy destinations. The second
output's scene samples no FP16 image and writes no retained one. Compare
the sampled FP16 pixels in the intersection of the repairs.

RenderDoc 1.47 on the RTX 4090 confirmed all four. Each repaired 784
pixels and matched full replay exactly. The 672 pixels that each pair of
stack images shares matched byte for byte.

| Capture | Passes | Draws | Stack image |
| --- | ---: | ---: | --- |
| First use | 3 | 6 | Written, then sampled |
| Reuse | 2 | 3 | Sampled |
| Second output | 2 | 5 | Not bound |
| After eviction | 3 | 6 | Another image, written, then sampled |

Compare the half-alpha green in the client
ARGB capture with blue at (2, 2) and opaque green at (30, 30) in the
XRGB composition. The second capture starts after the client buffer
import. Replay checks composition of that content and leaves
cross-process synchronization and scanout to the live checks.

#### Composition encoders

The [encoder comparison](../../desktop/compositor/Tests/CompositorRendererLinuxTests/CompositionEncoderTests.swift)
draws each plan with Graphite and with the reusable
[composer](../../backends/vulkan/Sources/CompositionVulkan/Composer.swift),
from the same images on one device and queue. It alternates the first
writer. Require zero validation errors and check that:

- Whole-pixel work matches Graphite within one level, or two where
  several layers each round.
- A fractional rectangle covers what a sampled reference does within one
  level, and a rounded one within 13 of 255. Neither may be further off
  than Graphite, which misses the reference by up to 32 levels at the
  corners of a fractional rectangle and 14 on the rounded ones.
- A painting's rectangles, strokes and images drawn in place match
  Graphite, whole, between pixels, turned, faded and under a corner. Hold
  each shape to the sampled reference too: a turned rectangle's corners may
  miss it by 22 levels, and never by more than Graphite does.
- A repair in two pieces equals the whole frame inside it and the earlier
  image outside it, byte for byte.
- A repeated frame makes no pipeline, allocation or descriptor write, and
  prepared pipelines serve every case.
- A refused frame leaves images, uploads and counts as they were.

The [Slang program](../../backends/vulkan/Shaders/composition.slang)
belongs to the composer. Regenerate its embedded SPIR-V with
`collider generate composition-shaders`.

##### Native frames

The [frame tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FrameRendererTests.swift)
take the [frame renderer](../../backends/vulkan/Sources/CompositionVulkan/FrameRenderer.swift)
through whole sequences. Their control lowers the scene again and draws
each operation whole, alone and in order. It uses the same composer and
lowering, so it judges what the planner, repair and stores decide. The
encoder comparison above judges how an operation is drawn. Require zero
validation errors, one submission for each frame, and that:

- Random edits, fractional scales, scaled masks, pointers, refused frames
  and images that give way leave every display image and both copies equal
  to the control, byte for byte. Cover display images that take the scene
  directly and those that need conversion.
- A retained stack is drawn once, then again only where its content
  changed or its image is no longer valid.
- A rounded corner is the same however its draw is cut, for fills and
  client images.
- A repeated frame with a moved pointer and a copy allocates, uploads and
  binds nothing new. Images unused for the retention period go.
- A frame that finds no room submits nothing, and the next one is whole. A
  copy without room for its pointer fails alone.
- A frame waits for its clients' acquires and keeps no stack meanwhile.
- A backdrop is refused by name until Phase 5, and a lost device fails the
  frame.
- A replaced display image, and the semaphore signaled for it, stay until
  the frame that uses them completes, and go then.

The [buffer test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeTargetTests.swift)
imports each GBM buffer twice, as two processes would. A client draws into
one and passes on its sync file. A frame waits for that, repairs one of two
display buffers in turn and fills a capture, and its own sync file says when
to read them. Require the control's pixels through the second import, across
a refused frame and buffers of another size. Also require the exact number
of ownership transfers in every frame. Pixels and validation do not
show a missing one: on the RTX 4090 both passed with every transfer left out.

The scenes leave out backdrops. One painting draws its commands in place
in every sequence, and Graphite draws every shadow.

```sh
collider test gpu-headless.linux-x86_64 --filter FrameRendererTests
collider test gpu-drm.linux-x86_64 --filter NativeTargetTests
```

##### Painted frames

The [painting tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/PaintedFrameTests.swift)
show labels with a curve, text and a picture, which only Graphite draws. Their
control has a painter of its own that draws each painting whole, in one image.
Require zero validation errors to the end of the Graphite context, and that:

- Labels that change, turn brighter than white, fade, move, scale and lie
  beneath, over and inside other layers equal the control, byte for byte.
  Name only the changed square as damage, with none of its antialiasing.
- A painting too large for one image draws only the tiles that show, and
  then only the one that changed.
- A run of 40 equal layouts fills one page. Changing one column repaints
  five layouts. Refusing the recording after the queue drains evicts the
  page, and the retry restores all 40. Compare every submitted image with
  the control, including earlier frames held behind an acquire.
- No image is drawn into while a held frame still shows it. After that,
  changing content allocates nothing and writes no descriptor, and spare
  images go once unused for the retention period.
- A changed painting without room for a second image waits for the frame that
  shows the first, and then takes its place.
- When the device refuses what Graphite drew, it gets no frame either, and
  the next one draws it again. A context that failed for good is named.

This found damage that was too small in the shared planner, which the desktop's
Graphite renderer follows too. A view names what it draws, and antialiasing and
filtering reach past that, so a moved shape could leave a faint edge behind.
The [damage rule](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
now adds both margins.

##### Native windows

The [window tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeWindowTests.swift)
give the same edits to two render cores, one that Graphite draws for and one
with the native composer. Each draws into three GBM buffers in turn, as a
window's presenter has them. Read each buffer through a second import.
Require zero validation errors, and that:

- Pictures, curves, a shadowed plate and client buffers that arrive with new
  fences look the same in both, within 2 of 255. Both write the same
  pixels of each buffer and let go of the same client buffers after each
  frame.
- Each native frame is one submission of the composer's. It takes and gives
  back every client buffer it samples, takes the window's buffer unless it
  draws all of it, and gives that back.
- A window that shows what the composer cannot sample gets no frame, and
  keeps the one before. The first frame it can draw is whole.
- After a refused submission, a failed context or a lost device, a later
  frame equals that of a window that lost nothing. A composer that was
  replaced is freed.
- Timing a window's frames changes neither their pixels nor the work the
  composer counts. A frame's time covers the paintings Graphite submitted
  for it, and is missing when either part is.

The [application tests](../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/LinuxHostPresentationTests.swift)
run fixture processes with either renderer against a test compositor. Require
the same of both for stalls of the interface and of the GPU, animations that
change nothing, repaired buffers, extended range, a window that fills a
Display P3 output, and surfaces released in any order. Each process says when
it draws natively, so that a run cannot pass on the wrong renderer. One window
shows text, a picture, a curve over a gradient and a shadowed card. Its
settled pixels agree within 2 of 255.

```sh
collider test gpu-drm.linux-x86_64 --filter 'NativeWindowTests|LinuxHostPresentationTests'
```

These runs judge correctness only. They check that times are reported and
belong to the right frame and image, never how long anything took.

##### Native Android applications

The [emulator lane](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
launches each qualification application by two names, and the
[assembly](../../platforms/android/Sources/AndroidDeployment/AndroidDeployment.swift)
gives the native composer to one of them. An application whose composer
cannot be made draws nothing, so a launch cannot pass on the wrong renderer.
Require the same lifecycle of both, including the holds that keep both GPU
slots full through a pause, a replaced view and a changed size and density.

Compare each settled scene with the
[first picture](../../collider/internal/androidsmoke/pictures.go) of it.
Leave out the guest's bars and the beam, boat and glints, which never rest.
The rest holds text, a photo, curves, gradients and translucent controls.
On an RTX 4090 every Graphite launch repeated that picture exactly. Every
native one stayed within 2 of 255, with 607 pixels that were not equal
before the switch and 656 after it. The validation lane repeats the launches
under the Khronos layer and requires no error of Cape Solis on either
renderer.

```sh
collider test android-emulator.linux-x86_64 android-emulator-validation.linux-x86_64
```

The guest draws on the host's GPU through the emulator, so this says nothing
of speed or of a phone's driver. On a Pixel 7 Pro (Android 17
CP31.260623.005, Mali-G710) both renderers passed the
[phone lanes](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device),
with and without validation. In captures of both scenes, everything below
the moving artwork, from row 1170 of 3120 down, was within 2 of 255 of what
Graphite drew. Speed on the phone remains open.

##### Recorded commands

Use the RenderDoc environment above. For Nsight use the
[capture setup](#nsight-graphics-captures) and one case per invocation.

```sh
collider test gpu-headless.linux-x86_64 --renderdoc "$RENDERDOC" --filter 'gpuHeadless_nativeComposition|gpuHeadless_aRetainedStackShows|gpuHeadless_aRepeatedFrame|gpuHeadless_aChangingPainting'
collider test gpu-drm.linux-x86_64 --renderdoc "$RENDERDOC" --filter gpuDRM_buffersKeepTheirPixels
python3 tools/renderdoc-report.py "$CAPTURES" --passes --bindings --history
collider test gpu-headless.linux-x86_64 --filter gpuHeadless_nativeComposition --nsight encoder-stack-vulkan
collider test gpu-headless.linux-x86_64 --filter gpuHeadless_nativeComposition --nsight encoder-stack-graphite
```

The report holds each native submission to the composer's own counts of
passes, loads, draws, binds, barriers, transitions, ownership transfers and
uploads. The tests judge work by those counts, so a capture shows whether
they can be believed. It also requires one label around every pass, one
submission for the frame, the pixels that the test read back and no write
outside the planned region. A lent image must pass between the foreign queue
family and ours in the general layout. Only the painted frame may have a
submission before its own, and just one. No wait on the host or image copy may
stand between the two, and the composer must sample what Graphite drew without
a barrier of its own on it.

RenderDoc 1.47 on the RTX 4090 replayed 54 encoder pairs and five native
frames. All of it agreed. Counts leave out the readback.

| Native frame | Passes | Draws | Pixels in passes | What it shows |
| --- | ---: | ---: | ---: | --- |
| Pointer moved, with a scaled copy | 3 | 5 | 6,736 | The scene is not drawn again. The display takes 192 pixels, and the copy samples the scene without the pointer |
| Retained stack drawn | 3 | 5 | 2,352 | Each pass covers the 784 repaired pixels |
| Retained stack read | 2 | 3 | 1,568 | The scene samples a stack that no pass of the frame writes |
| Lent buffers | 3 | 9 | 42,526 | The client's and the display's buffers are taken, and those two and the capture given back. The submission waits for the client at the fragment shader and signals the display |
| Painted label | 1 | 2 | 25,600 | Graphite first takes one pass and five draws. It copies the older label by sampling it, and its curve makes the pass multisampled, resolving into the label's 60×38 image |

Only the frame with lent buffers loads what its images held, because its seven repaired
rectangles leave gaps. Every other pass draws all of its area and begins
with a clear or a discard. No frame binds the same pipeline or image twice in
a row.

Both encoders submit each comparison once, with as many passes. They record
equal draws in all but five cases. The composer takes one draw fewer for the
bordered shape and for a painting's plain shapes, images and faded shapes. It
takes one more for a painting under a corner, whose rounded shape needs a
pipeline of its own there. An opaque fill between blended images splits a
batch in both, because it replaces what it covers. The composer binds one
pipeline more than Graphite in the stacked cases. Conversion records three
barriers natively and four through Graphite. The fixture gives Graphite new
conversion tables each time, so do not compare uploads.

These counts say nothing about time. Cold pipeline cost and physical
presentation performance remain open. Keep the comparison out of the desktop
until the [native adoption gate](rendering-plan.md#phase-6--reuse-filtered-content-and-adopt-native-composition).

#### Paired painting and repair

Export `RENDERDOC` and `NUCLEUS_TEST_DRM_RENDER_NODE` as above. Replay
with the distribution's embedded Python module on a private Xvfb
display. Supply the directory Collider printed as `CAPTURES`.

```sh
collider test gpu-headless.linux-x86_64 --renderdoc "$RENDERDOC" --filter 'DirectPaintingPixelTests|RepairPixelTests'
python3 tools/renderdoc-report.py "$CAPTURES" --passes --history --bindings
```

The [report](../../tools/renderdoc-report.py) checks each replay against
its original RGBA readback. Add `--baseline "$EARLIER_CAPTURES"` to
require byte equality with an earlier run of the same cases. Keep both
directories local. Each readback can draw a conversion pass into a
padded texture. Inspect the copied region at that copy event and exclude
the readback command buffers from the work counts.

- [Painting](../../desktop/compositor/Tests/CompositorRendererLinuxTests/DirectPaintingPixelTests.swift)
  compares direct drawing with forcing the same tiles through textures
  at scales 1 and 1.25. Allow two levels per channel between paths.
- [Repair](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RepairPixelTests.swift)
  captures seed 1's sparse client edits through the first reused target
  on each path. Compare against drawing whole, including the cursor-free
  copy when requested. Allow one level between paths. Check unchanged
  pixels outside the target's planned writes against its initial content.
  Follow the cursor-free copy to the retained scene. Check every copied
  pixel against that scene and check that the scene itself changed only
  inside repair, even when the display image needed a full redraw.
  On the first visible pointer during output conversion, follow the
  composition through the separate pointer blend into the display.
  Every run also compares with a
  [redraw](../../desktop/compositor/Tests/CompositorRendererLinuxTests/WholeRedraw.swift)
  that culls, cuts and keeps nothing, since a planner's mistake shows alike
  in both of its own frames. The redraw shares the lowering of layers, so
  the [mapping tests](../../frameworks/rendering/Tests/FramePlanningTests/TextureMappingTests.swift)
  state separately what each part of the display samples. Fill the scene
  with whole 8-bit levels: a color halfway between two rounds by where its
  draw is cut.

Use `--bindings` to trace fragment texture inputs and color outputs.
Fail a draw that samples its own color attachment. Use `--passes` for
instance counts and scissors. Use `--history` to catch
writes that leave the same bytes behind on reused display images. Require
a passing event at each write rectangle's center. Partition the bounding
box at every rectangle edge and probe the centers of the 16 largest
uncovered cells, or all if fewer. A passing event there fails the check.
This samples gaps and cannot rule out writes elsewhere or count shader
invocations.

`repair` counts scene repair pixels. `written` counts planned target
coverage including image history and cursor damage. `area_px` sums
render areas with overlap. A scissor bounds possible fragments and
does not measure shading. `temps` and `temp_bytes` count distinct color
attachments and image copy destinations excluding the shown and copied
outputs, using RenderDoc's reported texture sizes. These include retained
images and omit depth, uploads and allocation lifetimes. Measure peak
memory and physical traffic separately.

On the RTX 4090 with RenderDoc 1.47, publishing immutable image views
removed all painting image copies. At 1× the direct and forced-texture
cases previously copied 4,608 and 77,056 pixels. At 1.25× they copied
7,200 and 120,400. The forced path's barrier commands fell from 16 to
10 and its intermediate images from 13 to 7 at both scales. All 16
readbacks across 12 captures matched the preceding run byte for byte.

Direct repair at step 9 planned 690 scene pixels and 978 target pixels.
The render area covered 15,494 pixels. All 372 changed pixels lay inside
the eight target rectangles. The clear used eight instances in one draw.
Pixel history showed passing events at all eight centers and none in the
16 sampled gaps. At (6, 97) the clear wrote opaque black over opaque
black, invisible in the byte comparison.

With backdrops and a copy, 239 retained scene pixels changed at step 3
and 376 at step 9. A clear blur reads a halo around its output. Keep
that halo in [scene repair](../../frameworks/rendering/Sources/FramePlanning/FrameDamage.swift)
so the filter sees the right input. Present the original edits, the
outputs of all reached filters and cursor damage. A halo pixel that
changed independently must still reach the display.

At step 9 this kept scene repair at 7,833 pixels and reduced planned
display writes from 8,121 to 6,542 across ten rectangles. Pixel history
lost the presentation draw at (90, 88), (90, 100), (120, 90), (159, 110)
and (110, 150) and retained it at (124, 104) and (61, 97). All 664
changed display pixels stayed inside the writes. All 16 readbacks matched
the earlier run byte for byte. Both partial and whole drawing used 17
passes. The summed render area was 94,754 pixels for partial and
131,957 for whole.

Reading the prefix through a shared view removed the 58 × 45 and
43 × 30 copies in the composed captures. Each first filter draw
sampled the 160 × 160 scene into a 32 × 32 scratch texture. Image
copies fell from 3,900 pixels to zero, barrier commands from 20 to 18
and intermediate images from 10 to 8. All 16 readbacks remained
byte-identical. Recheck the bindings on Skia updates. Measure physical
frame cost separately.

#### Physical resize after sharing the backdrop prefix

The December 24 2026 21:43 UTC [resize and turnover run](render-benchmarking.md#resize-and-turnover)
used the RTX 4090 for rendering and HDMI-A-1 scanout at fixed
3840 × 2160, 120 Hz on driver 620.73.04. Automatic clocks stayed at
2535/10251 MHz during the actions and the preceding two seconds at
20 ms sampling. GPU use in those lead windows ranged from 0 to 17%.
The desktop had 16% decoder use before switching sessions. The trace
skipped 11 perf samples and reported no data loss.

All 136 composed frames matched the watch by flip and ready margin.
All 22 client feedback timestamps matched. Render fences signalled at
least 52 µs before atomic acceptance. No frame used color conversion.

| Backdrop regions | Frames | Median GPU (µs) | Max GPU (µs) | Min ready margin (ms) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 22 | 61.5 | 122.4 | 1.724 |
| 2 | 114 | 55.0 | 70.6 | 1.478 |

GPU time covers the whole measured submission. The two-region frames
all came from replacement animations. The groups differ in work and
cannot isolate blur cost. Repeat at observed idle clocks before tuning
shaders or attributing a gain to the removed copies.

The first sweep opened with 4.722 and 5.235 ms between reported flips
on an 8.333 ms mode. Each of the 136 flips matched one DRM delivery
within 1.81 µs and every sequence was zero. The driver's vblank
parameter was off. Treat these times as completion evidence. Check
against an independent refresh reference before inferring visible
latency or changing the scheduler.

The first flip of each action preceded its selected target by
2.456–5.146 ms. Seven arrived within 73 µs of readiness. In the four
multi-frame actions, intervals ending at frame four or later ranged
from 8.318 to 8.351 ms across 120 samples. The scheduler used the
first completion to set the next target. In the first sweep that
target was 3.611 ms after the second completion, and the next was
3.098 ms after the third. This measures prediction error against
reported events. It establishes neither a visible miss nor a rule
to trust every fourth flip.

With vblank disabled, the installed driver's `nv_drm_dev_load` path skips
vblank initialization on kernels with `crtc_state.no_vblank`. Its
`nv_drm_crtc_send_vblank_event` then calls the
[DRM event helper](https://codebrowser.dev/linux/linux/drivers/gpu/drm/drm_vblank.c.html#1142).
Without vblank support the helper samples monotonic time and supplies
sequence zero. This explains the timing source. The reason completion
arrives so soon after idle remains open. Check
[refresh prediction](rendering-plan.md#phase-8--schedule-and-report-from-one-timeline)
before using the event as evidence of scanout phase.

Load [the frame inspector](../../tools/frame-inspector.sql). Form
`watched_run` with `UNION ALL` over one
`SELECT i AS step, * FROM nucleus_transition(output, generation, first_id, last_id, count)`
per action, substituting its index for `i` and using its first and last
watched primary submission IDs and primary count. Check for exactly
one delivery per flip. Convert trace time to the monotonic clock used by
the compositor before matching deliveries or bounding GPU samples.
Times below are ns.

```sql
SELECT s.backdrop_blur_regions, count(*) AS frames,
       percentile(r.gpu_ns, 50), max(r.gpu_ns),
       min(r.ready_margin_ns), max(g.fence_after_submit_ns)
FROM watched_run r
JOIN nucleus_stages s USING (upid, output, generation, submission)
JOIN nucleus_gpu g USING (upid, output, generation, submission)
GROUP BY 1;

WITH deliveries AS (
  SELECT to_monotonic(ts) AS delivered_ns, extract_arg(arg_set_id, 'seq') AS sequence
  FROM ftrace_event WHERE name = 'drm_vblank_event_delivered'
)
SELECT r.submission, r.interval_ns, d.delivered_ns - r.flip_ns AS delivery_ns,
       d.sequence
FROM watched_run r LEFT JOIN deliveries d
  ON d.delivered_ns BETWEEN r.flip_ns - 10000 AND r.flip_ns + 10000
ORDER BY r.flip_ns;

WITH samples AS (
  SELECT row_number() OVER (PARTITION BY step ORDER BY r.flip_ns) AS n,
         r.interval_ns, f.target - r.flip_ns AS early_ns,
         r.flip_ns - f.ready_ns AS delay_ns
  FROM watched_run r JOIN nucleus_frames f
    USING (upid, output, generation, submission)
)
SELECT min(n, 4) AS position, count(*), min(interval_ns), max(interval_ns),
       min(early_ns), max(early_ns), sum(delay_ns <= 73000)
FROM samples GROUP BY 1;
```

#### Physical refresh comparison

The [refresh prediction work](rendering-plan.md#phase-8--schedule-and-report-from-one-timeline)
needs separate measurements of the timing source and the scheduler.
The [December observation](#physical-resize-after-sharing-the-backdrop-prefix)
identifies a wake-up case. Both runs below cover fixed-rate composition.

Check the plumbing on virtual KMS before using a physical output.
Run the [replacement fixture](render-benchmarking.md#resize-and-turnover)
with `--trace` and load the [frame inspector](../../tools/frame-inspector.sql).

```sql
SELECT phase_source, timing, evidence, terminal, count(*) AS frames,
       count(target) AS targets, count(target_error_ns) AS comparable
FROM nucleus_refresh GROUP BY 1,2,3,4;
```

The final December 24 virtual replacement check matched all 136 display
completions to distinct submissions, targets and desktop flips. One
initial timestamp preceded acceptance. Its receipt completed the frame
and the inspector excluded it from target error. The next target had
no phase. The trace skipped 17 perf samples and reported no record loss.
All 14 virtual display tests passed, including independent outputs,
cursor motion and writeback without a desktop submission. This checks
correctness only. The earlier physical trace retained
all 136 watched frames and produced no new refresh rows without markers.

| Driver | Existing scheduling decisions | Shared refresh prediction |
| --- | --- | --- |
| Stock NVIDIA 620.73.04 | Resize and turnover measured | Refuse scanout |
| Stock NVIDIA 620.73.04 with vblank enabled | All timestamps rejected | Refuse scanout |
| Patched NVIDIA 620.85.02 | [Fixed-rate composition measured](#nvidia-display-baseline) | Compare on the same qualified build |

1. On the physical display record kernel, driver, loaded vblank setting,
   connector, mode, refresh policy, render and scanout devices, automatic
   clocks and background load. Keep the same instrumentation, display
   path, workload and sampling policy across each pair. Coordinate seat
   use. Keep raw records under `.nucleus/`.
2. Start with [resize and turnover](render-benchmarking.md#resize-and-turnover).
   Preserve the idle windows, action order and advance input. Separate
   first, second and third completions from sustained updates. Check
   cursor-only movement over a static scene, direct scanout and composition
   separately. Confirm the path actually taken. Keep fixed refresh and
   VRR results separate.
3. For NVIDIA follow [display driver admission](../desktop/compositor/compositor-hardware-qualification.md#display-driver-admission).
   Compare the [patched pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
   against matching stock 620.85.02 before attributing a change to the patch.
   Retain the two stock traces below for negative replay. Use the
   pre-enforcement build for any stock comparison. Verify the loaded
   patch set, timing support and CRTC query result on the candidate.
   Leave profiling permissions and application VSync unchanged.
4. Match frame and cursor events by output generation and commit identity.
   Compare the kernel timestamp with event delivery, userspace receipt,
   readiness and the target issued beforehand. Track the first valid
   retrace after inactivity, repeated or skipped counts and time to
   recover a useful prediction. Driver 620.73.04 can use a millisecond
   software timestamp until the first vblank callback fires. Test this
   case even with notifications enabled. A query can itself activate
   notifications. Record when it runs and keep it out of idle sampling.
5. Report sample counts, prediction coverage, signed error and tail
   error against an independent reference, readiness misses and confirmed
   missed refreshes separately. Without a reference report only error
   against completion and leave visible timing unknown. Check cursor
   cadence, output stability, idle board power, wakeups and return to
   idle clocks. Compare matched background activity and record noise
   before attributing differences to notifications. A single resize
   run cannot establish a power or tail-latency improvement.

##### Stock resize and turnover

On December 25 2026 at 04:29 UTC, the traced fixture ran on Linux
7.3.0-15-generic with NVIDIA 620.73.04 and `nvidia_drm.vblank=N`.
The RTX 4090 at 01:00.0 rendered on renderD128 and scanned out natively
on card2, HDMI-A-1, CRTC 200 at fixed 3840 × 2160, 120 Hz. Before the
switch, GPU use was 8% and decoder use 17%. During each action and its
preceding two seconds, automatic clocks sampled at 20 ms stayed at
2535/10251 MHz in P2 with 0–9% GPU use. The trace skipped 18 perf
samples and reported no data loss.

The single CRTC sequence query returned errno 95 (operation unsupported).
All 333 desktop flips reported sequence zero. All 161 watched submissions
matched their targets, readiness and completion records, and all 22 client
feedback timestamps matched. Each watched flip matched one kernel
delivery within 2.13 µs after clock conversion. Userspace receipt followed
the event timestamp by 3.2–984 µs. All targets used an uncounted frame
as their phase source. No independent retrace reference was available.

All watched frames used composition without color conversion. GPU work
peaked at 79 µs. Every render fence signalled before atomic acceptance
and the smallest ready margin was 1.194 ms. Group by position within
each of eight actions. Signed error is event time minus issued target.

| Completion | Frames | Interval within action (ms) | Signed error (ms) |
| --- | ---: | ---: | ---: |
| First | 8 | — | −6.731 to −2.344 |
| Second | 4 | 5.673–7.941 | −2.660 to −0.392 |
| Third | 4 | 6.389–8.332 | −1.944 to −0.001 |
| Fourth onward | 145 | 8.306–8.362 | −0.027 to +0.029 |

The first targets used anchors 2.44–8.25 seconds old. Seven first events
followed atomic acceptance within 80 µs. The 250 ms input lead left the
early completions present in all four actions. Only sweeps and replacements
continued past one frame. The first sweep still had a short third interval.
This reproduces the wake-up discrepancy with ample render margin. Visible
timing and missed refreshes remain unknown. Repeat with a verified retrace
reference before changing deadlines. Cursor-only updates, direct scanout
and VRR remain unmeasured.

##### Resize and turnover with vblank enabled

The December 25 2026 04:38 UTC run used the same code, trace configuration,
kernel, driver, RTX 4090, render and scanout nodes and fixed 4K 120 Hz mode.
The one-boot option loaded as `nvidia_drm.vblank=Y`. The desktop had 16%
GPU and 0% decoder use before switching. Automatic clocks stayed at
210/405 MHz in P8 with 0–13% GPU use across the same sampling windows.
Stock ran in P2. This pair tests timestamp validity. Different clocks
and background loads preclude attributing performance or power changes
to the option. Perfetto skipped 14 perf samples and reported no data loss.

The CRTC probe advanced on its second query. All 334 desktop flips had
nonzero sequences, yet every event timestamp preceded atomic acceptance.
Nucleus settled all 334 by receipt. For the 162 watched compositions the
inspector classified 8 as before commit and 154 as regressed against the
previous completion. All 22 client feedback times matched receipts.
No target had a phase or a comparable presentation error. All 162 ready
times exceeded the unphased targets by 0.551–9.000 ms. These are budget
overruns. Visible misses remain unknown.

| Watched events | Frames | First after idle | Receipt minus raw time |
| --- | ---: | ---: | ---: |
| Whole milliseconds, no matching DRM delivery tracepoint | 8 | 7 | 180.020–180.744 ms |
| Sequence and time match a DRM vblank tracepoint within 1 µs | 154 | 1 | 596.887–614.683 ms |

The first group fits the driver's pre-interrupt jiffies path in
`nv_drm_crtc_send_vblank_event`, which sends the event directly. The first
sweep repeated a sequence. In the second group all 154 deliveries matched
by sequence between acceptance and receipt. From the fourth frame onward
all 146 intervals advanced one count in 8.333–8.334 ms of raw time.
Regular spacing coexisted with unusable absolute times. Keep counts,
clock validation and completion independent. A constant offset cannot
correct both paths. Recheck on a driver or clock change before treating
the events as an independent reference.

For receipt-only runs, `nucleus_transition` intentionally has no timed
flips. Load the watch as `watched(step, started, committed, ready, target,
flip_ns)` from the five timestamps on each transition frame. Require
one row per watched frame and consecutive submissions within each step.
Keep receipt times out of presentation error.

```sql
SELECT w.step, d.timing, count(*) AS frames, count(DISTINCT d.submission) AS ids,
       sum(w.ready = f.ready_ns AND w.target = d.target
           AND w.flip_ns = d.received_ns) AS agreed,
       sum(d.raw_ns < d.accepted_ns) AS stale, count(d.target_error_ns) AS comparable
FROM watched w JOIN nucleus_frames f ON f.reported_flip_ns = w.flip_ns
JOIN nucleus_refresh d USING (upid, output, generation, submission)
WHERE f.receipt_only = 1 GROUP BY 1, 2;
```

##### NVIDIA display baseline

Research Candidates 1–21 establish which observations can support
[hardware observation](rendering-plan.md#phase-7--qualify-hardware-observations-and-recovery).
The [full research record](https://github.com/nucleus-os/nucleus/blob/14bd1076b946ef1fab89da6e0f8eb516e4547510/docs/graphics/native-render-qualification.md#first-patched-clock-run)
preserves individual runs, rejected approaches, SQL replays, background
load and trace health. The findings below come from separate builds.
Repeat the affected checks after any driver, firmware, clock or mode
change. Do not combine them into one performance comparison.

The December 25–26 2026 desktop runs used the RTX 4090 for rendering
and HDMI scanout to a Dell S2725QC at fixed 3840×2160 120 Hz, automatic
clocks, Linux 7.3.0-15-generic and the 620.85.02 open driver base,
firmware and userspace. Niri and other desktop applications remained
open across the switch. Console controls excluded the desktop. Resolve
the render node by PCI address on each boot. Verify the loaded pair
and the stock recovery path using the [driver guide](https://github.com/nucleus-os/open-gpu-kernel-modules/blob/1fa990c/nucleus/README.md).
The recurring noncontiguous allocation and intermittent stack unwind
warnings also occurred on stock. Their impact remains unknown.

**Admission and handoff.** Stock lacked the immutable clock capability
on all four CRTCs. The patched driver exposed it with vblank enabled
by default. The compositor checks the scanout device at admission and
rebind. Keep startup estimates separate from hardware observations.
The [stock clock replay](#vblank-clock-replay) needs clock conversion.
On the patch join raw monotonic event time to the matching kernel
sequence at microsecond precision. Of 331 completions in the default-on
run, 94 preceded acceptance and eight were uncounted. Even two accepted
times had an earlier kernel tick. Never infer image identity from
timestamp validation.

The initial handoff darkened Niri. A gamma rewrite restored brightness.
Rebuilding plane color tables from current properties on attachment
removed the stale input table. The user confirmed normal colors on
repeated returns. Separating the connector protection worker from the
modeset wait restored callback progress during detach. Resize and
marker detaches completed in 32 and 43 µs from decision to ioctl exit,
without timeout. Repeat [color and recovery checks](../desktop/compositor/compositor-hardware-qualification.md#gamma-rewrite-after-handoff)
on forced exit, session changes and driver updates.

##### Notifier capture

Trace `nucleus/nucleus_display` on one active output. Verify the
recording configuration and loss counters. Load the [frame inspector](../../tools/frame-inspector.sql),
[notifier inspector](../../tools/notifier-inspector.sql),
[slot comparison](../../tools/notifier-start.sql),
[delivery analysis](../../tools/notifier-delivery.sql) and
[layer audit](../../tools/notifier-evidence.sql) in order in Perfetto.
Join each atomic ioctl by GPU, thread and attempt to the enclosing
submission. Use compositor process, output, generation and submission
for feedback. Exclude incomplete or rejected applies. Preserve distinct
commit cookies across turnover and CRTC reuse.

Track the incoming slot before programming, through acceptance, BEGUN
and FINISHED. Reject unchanged, unstable or sentinel words. The opposite
slot can arm before a start is observed. Ending the comparison there
lost 158 of 328 starts in the original replacement run. Use the
[residency](../../tools/notifier-residency.sql), [held slot](../../tools/notifier-holds.sql)
and [coverage](../../tools/notifier-coverage.sql) queries to diagnose
reuse and the [worker trace](../../tools/notifier-work.sql) to distinguish
delayed queueing from dispatch. Keep missing starts distinct from
unconfirmed finishes at detach.

##### Rate-aware raster conversion

Fit the GPU timer to raw CPU time per device and clock epoch. Project
the raster trigger before adding the offset to the first active line.
Reject future triggers. A projected active line may still lie ahead.
Convert raw time to monotonic with paired clock snapshots. Leave a
software completion usable when calibration fails. Reacquire after
discontinuity or expiry without polling an inactive head.

Replay phase 11 slot 1 in trace order with the driver's
`clock-test --replay`. Supply `cal_before_ns`, `cal_cpu_raw_ns`,
`cal_after_ns`, `cal_gpu_ns`, `raster_timer`, `sample_raw_ns` in that
order. Verify both spans, projection and error bounds against
`nucleus_raster_calibration`. Account for every rejection. Test mode
changes, suspend and idle beyond the 30-second history limit. Recheck
the 5 ppm residual allowance against independent evidence.

The [RM implementation](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.85.02/src/nvidia/src/kernel/gpu/subdevice/subdevice_ctrl_timer_kernel.c#L375-L443)
chooses the shortest of three GPU read intervals. For outer duration D
and CPU midpoint distances L and R, bound the selected width by the
minimum of floor(D/3), 2L+1 and 2R. Round the half-width up. This recovered
four rejected projections in replay. All 6,064 replayed raster callbacks
tracked with estimated error at most 49,800 ns. The live audit reproduced
5,787 comparable error estimates and all 330 submissions received
projections, including the first after each of eight transitions.
Agreement checks the model. It does not independently measure accuracy.

##### Retrace continuity across idle

A fresh timestamp can survive loss of count continuity. During active
service at 119.8798 Hz, all 1,439 callback intervals agreed with GPU
period estimates, interrupts and DRM increments. Across idle the DRM
increments differed in both directions as the monotonic to raw offset
changed. The periods below are estimates from GPU endpoints.

| Isolated 4K console at 119.8798 Hz | GPU periods across gap | DRM increment | GPU interrupts in 6 s quiet window |
| --- | ---: | ---: | ---: |
| Normal shutoff | 1,400 | 1,402 | 0 |
| Silent WRITE | 1,410 | 1,411 | 0 |
| Normal shutoff with active control | 1,395 | 1,388 | 0 |
| Silent WRITE with active control | 1,401 | 1,399 | 0 |

Five desktop subscribers survived a VT switch. Use the
[console procedure](https://github.com/nucleus-os/open-gpu-kernel-modules/blob/1fa990c/nucleus/README.md#console-only-idle-control)
before GDM. At nominal 60 Hz the isolated baseline also saw zero GPU
interrupts before and after service. At 119.8798 Hz the silent semaphore
advanced 9.209 s with no interior GPU interrupt. Count from the last
accepted callback, including any declined final interval. Check the
tail separately. Continuous updates, board power and an independent
retrace count remain unverified. The energy comparison did not run.

Raster position and power statistics returned unsupported. Ordinary
RM count reads returned the same value. The low-latency count advanced
1,103 but the query can renew a 300-callback budget. Keep these probes
separate. Reopen a counter only with evidence it advances independently
through callback shutoff, wrap and reset.

On the fixed 120 Hz desktop all 16 relative sequence requests returned
within bounds. Nine replies preceded first active scan within the
333,333 ns blank. Use the estimate only once its time has arrived.
The inspector attributed 87 of 331 targets to six such anchors.
Of 331 completions, 146 preceded acceptance. Renew expired phase on
demand. Never turn a sequence estimate into a physical count or image ID.

##### Live checksum bounds

Use `heldMarkersMatchDisplayChecksums` for held references.
Match each logged marker to one submission in `nucleus_held_marker`.
The checksum query updates the head. Reject intervening presentations.
Use `armedDisplayObservation` alone with probe 1 for consecutive entries.
Load the [live checksum comparison](../../tools/notifier-crc.sql) after
the layer audit. Require a complete dump and contiguous live prefix
with zero errors. Preserve unknown images and batching. A zero word
can stall reads. Neither an empty entry nor callback absence dates a frame.

Check the baseline and all 49 ordered changes against the held references.
For an independent untimed anchor require positive arm margin after
the reported active line and positive read margin before the second
following active line after clock error. Require two consecutive
fixed-mode periods, unique primary arms and unchanged binding. Bound
other transitions by consistent anchors on both sides. Compare layer
timers only after alignment. Never shift timestamps by a fixed period
or infer panel response from checksums.

The first seven isolated transitions and 147 changes across three
mixed-load runs matched primary starts. Those 147 included 54 events
that passed timestamp checks and a render fence that crossed the
targeted active line before submission. A separate image event run
matched all 49 changes to both layer timers and finishes.

##### Independent image events

Separate atomic completion, ordered feedback and storage release.
Use the hardware [evidence checks](../desktop/compositor/compositor-hardware-qualification.md#hardware-presentation-evidence)
and compare untraced binding totals. Record every outstanding or expired
request. A stationary image must produce feedback without a successor.

- Of 329 primary submissions, 328 observed starts agreed with raw
  slot words, successor raster and callback finish. The driver observed
  327 finishes. Detach left one missing start and one unconfirmed start.
  One CPU observation arrived 1.968 ms after projected active scan.
- With ordered feedback all 329 composed submissions in a later run
  matched the projections. None dispatched before the uncertainty
  interval ended. The next arm preceded the observation 71 times.
- All 201 uncovered direct submissions matched projected first active
  scan and later finishes. Nine held references agreed. Across 350
  accepted frames including composition, feedback remained ordered.
  The final composed frame used approximate receipt at detach.

##### Input removal during presentation

A synchronous input descriptor close took 13.676 ms and delayed
feedback by a refresh. With the [bounded close queue](../desktop/desktop-handoff-qualification.md#input-acquisition)
two removals held maximum frame spacing to 8.334 ms. Longest input
reads were 285 and 224 µs. The teardown frame still used receipt with
one observation outstanding. Check keyboard and pointer removal during
presentation and separate input, output disable and feedback dispatch
when reopening a stall.

##### Fixed refresh cursor feedback

NVKMS [allocates no cursor notifier](https://github.com/nucleus-os/open-gpu-kernel-modules/blob/ba3823a834452b9975932c4fa28713d72ecf3e4c/src/nvidia-modeset/src/nvkms-cursor.c#L332).
The [position update](https://github.com/nucleus-os/open-gpu-kernel-modules/blob/ba3823a834452b9975932c4fa28713d72ecf3e4c/src/nvidia-modeset/src/nvkms-cursor3.c#L63-L106)
uses a separate channel. Keep cursor acknowledgments out of phase
and hardware latency. In `isolatedCursorFeedback`, renewing expired
phase reduced a 120-move burst from 120 commits to 54. All six held
checksums matched. This measures submission work only.

##### Continuous cursor checksums

Arm probe 1 and filter the traced physical seat lane to
`armedCursorTransitions` alone. The first checksum starts capture.
Hold the primary static. After capture collect distinct position
references and repeat the origin. Supply the logged triples as
`cursor_references(x,y,crc)` to the [cursor comparison](../../tools/notifier-cursor.sql).
Check entry zero. Assign changes only when complete forward and reverse
matches agree. Count unmatched moves separately.

The initial 120 entries matched 13 positions. Of 56 acknowledgments,
55 matched distinct changes. Four calls took 883–1,009 µs. One omitted
position coincided with a long interval before plane preparation ended.
The [store comparison](#cursor-stores-and-primary-thresholds) later
found omissions even with short calls. Reopen slow calls with interrupt,
scheduling and driver evidence. Neither trace proves a cursor latch time.

##### Cursor stores and primary thresholds

Research Candidate 21 isolated cursor stores and hardware thresholds.
Neither experiment changes production scheduling policy.

1. Repeat the [continuous cursor check](#continuous-cursor-checksums)
   with probe 1. Inspect `nucleus_cursor_calls` from the
   [notifier inspector](../../tools/notifier-inspector.sql). Require one
   matching atomic call on the display thread inside each commit and
   receipt bracket. Separate atomic check, plane preparation, cursor
   FIFO and CPU store intervals from post-ioctl delay. Compare outliers
   with scheduling and interrupts. The store can precede consumption.
2. To reproduce the historical single threshold, pair driver `1fa990c`
   (`620.85.02.nucleus21`) with the [research fixture](https://github.com/nucleus-os/nucleus/blob/14bd1076b946ef1fab89da6e0f8eb516e4547510/integration-tests/session/Tests/SessionIntegrationTests/SeatTests.swift).
   On the same fixed mode, arm probe 7 separately and filter the traced
   seat lane to `armedDisplayObservation`. This experiment supplies a
   12 ms GPU threshold to one eligible primary flip. Keep other clients
   static and the GPU unloaded by the fixture. Require the baseline and
   seven isolated transitions in order, each corroborated by a held
   reference. Check the [live prefix](#live-checksum-bounds) and align
   entries independently with untimed changes. The timed flip can skip
   a refresh. Never require its start on the immediate successor.
3. In [nucleus_timed_windows](../../tools/notifier-crc.sql), require
   one applied window per changed primary, one phase 34 on the first,
   a nonzero RM GPU timer and the requested timer exactly 12,000,000 ns
   later. Verify phase 35 programs that value with bit 8 set and clears
   both on every successor. Require a confirmed start no earlier than
   the threshold and compare the raster to the independently aligned
   checksum. Report the RM query duration separately. A missing
   adjustment or a later marker receiving the gate invalidates the run.
   This tests GPU eligibility only. Exact refresh targeting, cancellation,
   clock conversion and mixed layers require separate qualification.

On December 26 2026 at 03:58 UTC the research baseline passed the
unarmed cursor check. The RTX 4090 rendered and drove the Dell S2725QC
over HDMI at fixed 3840×2160 120 Hz. Automatic clocks sampled P8 at
210 MHz and 16% use with Niri, Noctalia, Kitty, JetBrains Toolbox and
Codex open. Perfetto skipped eight perf samples without reported data
loss. The noncontiguous allocation warning recurred. Niri returned at
4K 120 Hz without a flip timeout.

All 64 cursor-only acknowledgments matched one atomic call and the
same hotspot coordinates in phase 33. The longest commit to receipt
interval was 110.434 µs. The three held checksums each repeated and
matched the earlier references. The unarmed run did not reproduce the earlier
long calls.

The continuous cursor capture at 04:00 UTC and timed primary capture
at 04:01 UTC used the same hardware, mode, background applications
and automatic policy. The GPU sampled P8 at 210 MHz and 13% and 15%
use respectively. Each trace skipped seven perf samples without reported
data loss. The allocation warning recurred and Niri returned at 4K
120 Hz without a flip timeout after each run. Both probes reset.

**Cursor.** All 72 cursor-only callbacks matched a single write at the
reported position. All 124 checksum samples matched held positions.
The 123 live reads agreed with the dump on successive calibrated ticks
with at least 134,398 ns margin. No primary changed during capture.
Of 58 writes in the capture, 56 matched unique transitions. Compare
`nucleus_cursor_intervals` with the ordered references. For each of
the 56 matches, the first calibrated active line after the CPU store
had tick number 25,978 plus the first changed entry index.

Moves 25 and 43 had no distinct checksum. Each shared its next active
line with the following write. Their commit to receipt intervals were
48 and 62 µs. The stores finished 7.51 and 7.03 ms before that line,
then another update followed roughly 0.9 ms before it. The display
thread was already scheduled for most of the preceding 1.9 and 2.4 ms.
These cases direct attention to work before commit. They do not
explain the earlier long ioctls or prove a cursor latch time.

**Timed primary.** Submission 71 was ready at offer. Its RM read took
11,994 ns. One window programmed the sampled GPU time plus 12 ms.
All six successors cleared the enable bit and timer. The preceding
raster fell 5.592 ms before the threshold. Relative to the threshold,
the confirmed layer start occurred at +2.720 ms and the next raster
at +2.742 ms. Nucleus reported first active within
1 ns of the corresponding projected tick. The ordinary DRM event
timestamp identified the preceding refresh.

All 123 checksum entries matched the baseline and seven changes in
order. The 122 live reads agreed on consecutive calibrated ticks with
at least 224,611 ns margin. All six untimed transitions independently
placed entry zero at tick 52,230. The first changed entry at index 7
therefore matched tick 52,237 and the timed layer start. This uses the
continuous prefix back to the first change with anchors only afterward.
Repeat with an untimed lead-in and thresholds straddling the boundary
before relying on the gate for scheduling.

##### Primary threshold sweep

Implementation Candidate 2 (`620.85.02.nucleus23`, driver `d1dba0b`)
tests whether a primary image can start before its requested GPU time.
Keep the RTX 4090 at fixed 3840×2160 120 Hz with automatic clocks and
a static shell. Record both module build IDs and the background load.
Trace `armedDisplayObservation` with probe 7 on the scanout GPU.

1. Require a complete trace and validate the [live prefix](#live-checksum-bounds)
   against the stopped dump. Match the baseline and 37 changes in order
   against the marker log and nine held readings. Reject extra primary
   updates, skipped steps, ambiguous images or gaps in calibrated ticks.
2. Inspect [nucleus_threshold_sweep](../../tools/notifier-crc.sql).
   Require 19 untimed controls alternating with 18 attempts. Check that
   each odd step uses the preceding control's actual raster plus
   8,311,973 ns and its offset. This centers the experiment on the
   measured layer start 21,360 ns before the next raster. Sweep −500,
   +500, −100, +100, −20, +20, −2 and +2 µs first without fixture load,
   then with three offscreen workers. Steps 33 and 35 delay the client
   by 7 and 11 ms at −500 and +500 µs respectively. Workers stop before
   step 34. Prepare the devices before arming CRC collection and
   require each worker to complete a batch during the load interval.
   A worker that only starts its thread supplies no evidence of load.
3. Match each phase 34 apply ID to the independently audited primary
   binding. Require a fresh BEGUN in the control's blanking interval
   and later corroboration by FINISHED. Compare the projected deadline
   to the end of the raw CPU decision bracket. Require phase 35 to
   program the exact GPU timer and enable bit for a future deadline
   outside clock error. Reject projected leads above 9 ms. Preserve
   expired and uncertain requests separately with their original
   deadlines. Both and every control must clear the timer and enable
   bit. Reject invalid samples. Report decision duration and start
   minus requested time for every attempt. Reject early gated starts
   and any expired decision contradicted by the actual start.
4. Establish one checksum origin from bounded untimed transitions
   bracketing the attempts. Require every observed start to agree with
   its independently aligned image. Report `raster_slip_ns` relative
   to the control's next raster. A positive offset can legitimately
   defer the image a refresh. Account for additional slips using offer,
   render signal and arm times. Compare `fence_lead_ns` with the
   projected first active line's clock error. It measures lead to that
   line, while the threshold comparison stays in GPU time.
5. Inspect [nucleus_threshold_schedule](../../tools/notifier-crc.sql).
   Require one accepted frame per odd step on the same process, output,
   generation and submission. Compare the compositor target to the
   control's next projected first active line in `target_delta_ns`.
   Positive `past_cutoff_ns` places the earliest permitted start after
   the clock's cutoff for the preceding refresh. A missing cutoff leaves
   this comparison open. Separate the planned wait from latch delay.
   For a reactor wait spanning the composition deadline, compare the
   final kernel sleep end, wait return and latch with that deadline.
   A turn processing damage may arm and compose immediately without
   another sleep. Never assign that turn a deadline wake from an earlier
   wait.

Count readiness cases from measured fences. Leave cases within clock
uncertainty unresolved. Nucleus waits for rendering before submission,
so contention alone cannot demonstrate driver handling of an unsignaled
fence. Keep cancellation, cursor progress, mixed layers and variable
refresh outside this result.

**Implementation Candidate 2, December 26 2026 at 05:00 UTC.** Running
modeset build ID
`ed7c24b2733ca1f2d3fbbc8800fbce2ce8f11435` and DRM build ID
`0599aa7a4f39009cd5291b6689368714cb078d10` on kernel
`7.3.0-15-generic`. The two isolated builds matched byte for byte.
Signing and rollback rehearsal passed. Nucleus `762256a90` ran with
620.85.02 userspace and GSP. The RTX 4090 rendered and drove the Dell
S2725QC over HDMI at fixed 3840×2160 120 Hz. PCI identity and the
connected output identified the GPU after render node enumeration
reversed. Automatic clocks sampled P8 at 210 MHz and 22% use with
Niri, Noctalia, Kitty, 1Password and Xwayland open. The stack unwind
warning in Niri and the noncontiguous allocation warning recurred.
Perfetto skipped nine perf samples without reported data loss.
The probe reset and Niri returned at 4K 120 Hz without a flip timeout.

All 37 distinct apply IDs matched confirmed primary images. The 18
requests used their own controls' observed rasters. All 125 checksum
entries matched the baseline and 37 changes against nine held readings.
All 124 live entries matched consecutive calibrated ticks. Entries 42,
43 and 54 lacked positive read margin after clock error, with a minimum
of −5,067,544 ns. Eighteen independent control anchors including steps
0 and 36 placed entry zero at tick 10,155. All starts matched that
alignment. Reported first active differed from the projected tick by
−3 to 0 ns. All fences signaled before arm, including 25 pending at offer.

Seven requests programmed the exact GPU timer. Four negative offsets
started on the next refresh and three positive offsets waited one more.
Under contention the −2 µs and +2 µs requests started 1,995 ns and
8,331,307 ns after their thresholds respectively. No start was early.
All 19 controls and 11 expiries cleared the gate. No decision fell
inside clock uncertainty. Local decisions took 18–419 ns across all
steps. This measures the decision bracket only.

All 11 expired offers followed the control's next first active line.
Ten slipped one refresh and step 35 slipped two. Steps 27, 33 and 35
began the client send after that line. For the other eight, the send
began 1.366–2.616 ms before it. Each send-to-offer interval contained
one render dispatch. The interval from the start of `desktop.apply`
to `desktop.render_dispatch` was 1.393–4.637 ms for those eight and
40–120 µs for the seven programmed cases. The probe chooses its
deadline independently of the compositor. Record the selected target,
composition deadline and actual wake before attributing this gap to
policy or scheduling. Both unloaded ±2 µs attempts expired, leaving
that pair unqualified on this build.

Reanalysis of the same capture matched all 18 attempts to the selected
target and the reactor turn enclosing the latch. Nucleus selected the
next active line for the seven programmed requests (within 177 µs),
one refresh later for ten expiries and two later for step 35. The eight
earlier client sends that expired had planned waits of 1.334–4.547 ms.
Their last kernel sleeps ended 13–32 µs after the composition deadline.
The latch followed the deadline by 23–53 µs. The trace recorded no
admission cutoff, so it cannot quantify how far each missed it.

**Cutoff capture, December 26 2026 at 05:09 UTC.** Nucleus `f8c320331`
used the same Candidate 2 pair, host, output, mode, automatic clocks
and background applications as the 05:00 run. The RTX 4090 sampled P8
at 210 MHz and 11% use. The allocation warning recurred. Niri returned
at 4K 120 Hz and the probe reset. The fixture reported success after
6.8 seconds but two worker threads remained busy. A termination signal
was sent to the test unit during teardown. Collider reported success
after 65.6 seconds. Perfetto skipped 84 samples without reported data
loss. All three workers reported zero completed GPU batches. Exclude
the second half from contention claims.

All 124 live reads matched the dump with at least 190,477 ns margin.
All 19 controls aligned entry zero at tick 77,048. All 37 changes
matched the marker sequence and confirmed starts. The 16 regular
attempts targeted the control's next active line within 2 µs and
programmed the requested threshold. All eight negative offsets started
on that refresh. All eight positive offsets waited one more. Deadline
decisions took at most 617 ns. The unloaded ±2 µs pair started 2,027
and 8,331,339 ns after threshold respectively.

Only the two deliberately late attempts expired. Steps 33 and 35
crossed the cutoff for the refresh preceding their selected target
by 4,272,896 and 150,066 ns respectively. The clock selected one
and two refreshes later than the probe's reference line. Their final
kernel sleeps ended 9,907 and 16,810 ns after their scheduled deadlines.
These cutoffs explain those two decisions only. The earlier run's
eight spontaneous expiries did not recur here.

**Verified load, December 26 2026 at 05:13 UTC.** Nucleus `e02af9647`
repeated the 05:09 sweep on the same host, driver, display, mode,
automatic clocks and background applications. The RTX 4090 sampled P8
at 210 MHz and 21% use. The workers completed 11, 13 and 12 batches.
The lane finished normally in 7.3 seconds. Perfetto skipped 11 samples
without reported data loss. The allocation warning recurred. The probe
reset and Niri returned at 4K 120 Hz without a flip timeout.

All 124 entries matched the baseline and 37 changes against the nine
held readings. All 123 live entries matched consecutive calibrated
ticks with at least 204,616 ns margin. All 19 controls independently
placed entry zero at tick 182,347. Every confirmed start agreed with
the image sequence. The 12 programmed requests split evenly between
the next refresh and one later, as predicted by the offset sign. None
started early. All other windows cleared the timer. Decisions took at
most 202 ns. All fences signaled before arm.

Of 16 regular requests, 15 targeted the next first active line within
4 µs. Three of those expired. At steps 5, 17 and 31 the fences signaled
263,368, 216,327 and 205,652 ns before that line respectively. The
observed BEGUN phase was 21,344–21,376 ns before the raster marker,
which preceded first active by 299,943 ns. Even allowing 44–47 µs of
clock error, all three signals followed the expected start phase.
Step 5 was ready before offer. Steps 17 and 31 signaled 1.521 and
3.228 ms after offer. Each image slipped one refresh. The loaded +2 µs
attempt at step 31 therefore supplies no programmed boundary evidence.

Step 23 crossed the compositor's preceding cutoff by 21,172 ns. The
clock chose the following refresh and planned a 7,312,161 ns wait.
The last kernel sleep ended 10,867 ns after the composition deadline.
This measures a policy decision with a prompt wake. The cutoff is a
software estimate. It does not prove the earlier refresh was feasible.
Deliberately late steps 33 and 35 expired and slipped one and two
refreshes. Preserve the distinction between image start and the
latest time hardware can accept a submission.

**Implementation Candidate 1, December 26 2026 at 04:33 UTC.** Use the
[original RM query analysis](https://github.com/nucleus-os/nucleus/blob/6171717a3d54fe66f71a8f825249246336cf9fca/tools/notifier-crc.sql)
for this capture. Driver `a9cdebb` used `620.85.02.nucleus22`. Nucleus
`6171717a3` ran on kernel `7.3.0-15-generic` with 620.85.02 userspace
and GSP. The running modeset and DRM build IDs were
`5db16e1f8e2a9685a943b67dd95339a0d9d77e17` and
`f9e3b2bd9fc73482d3c7f5107fabc90ed08a417b`. The RTX 4090 rendered and
drove the Dell S2725QC over HDMI at fixed 3840×2160 120 Hz. Automatic
clocks sampled P8 at 210 MHz and 15% use with Niri, Noctalia, Kitty,
1Password and Xwayland open. Two HDMI training warnings occurred at
boot. The stack unwind and noncontiguous allocation warnings recurred
during setup. Perfetto skipped five perf samples without reported data
loss. The probe reset and Niri returned at 4K 120 Hz without a flip timeout.

The fixture passed. **The full sweep failed its reference check.**
Control 4 sampled PTIMER only 73,312 ns before a raster. Its image
started on the following refresh. Step 5 used that earlier raster,
8,333,312 ns before the control's actual raster. It classified the
−100 µs request as expired by 7,203,579 ns even though the intended
deadline was still 1,129,733 ns away. Exclude that pair. Derive the
next reference from the identified control image before repeating.

All 12 programmed timers matched their requests. Five negative offsets
started on the intended refresh and seven positive offsets deferred by
one refresh. Both unloaded and loaded −2 µs requests started 1,995 ns
after threshold. Both +2 µs requests deferred. No programmed start was
early. All 19 controls and six expired decisions cleared the timer and
enable bit. Of the five valid expiries, steps 17, 19, 21 and 33 slipped
one refresh and step 35 slipped two. Step 17's fence signaled 455 µs
before first active, already too late for its −500 µs request. All
37 signals preceded arm, including 25 pending at offer. RM query
brackets ranged from 5,574 to 3,991,684 ns, longest on loaded control
20. The display thread spent 3,982,379 ns in uninterruptible sleep
inside that bracket. A dispatch worker woke it. The trace does not
identify the blocking function. Candidate 2 removes this per-flip
query and keeps the original PTIMER deadline in the hardware window.

All 121 entries matched the initial image and 37 logged changes against
the nine held readings. All 120 live entries matched the dump on
successive calibrated ticks. Entries 38, 41 and 42 lacked positive
read margin after clock error (worst −5,478,749 ns). Use bracketing
anchors for these entries. Seventeen independent controls including
steps 0 and 36 placed entry zero at tick 12,828. All 37 layer starts
agreed with that alignment and reported first active fell 1–3 ns before
the projected tick. This evidence bounds image order on this run.
It cannot establish a production latch deadline or a latency improvement.

##### Ready primary submission

Measure how late a ready primary can reach the display channel and
still appear on a chosen refresh. Keep this separate from qualifying
the GPU's earliest-time constraint. Use the same fixed mode, hardware,
static shell, automatic clocks and image checks as the
[threshold sweep](#primary-threshold-sweep).

Candidate 2 supplies coarse observations only. In the 05:13 capture,
control 4 reached its refresh with the window program and apply return
587,653 and 580,834 ns before first active (43,767 ns clock error).
Attempt 17 missed with the same two observations 177,270 and 172,294 ns
before the preceding first active (44,996 ns error). Both windows were
ungated. These observations do not date the actual PUT write or isolate
rendering from submission.

Implementation Candidate 3 (`620.85.02.nucleus24`, driver `69db0dd`)
adds an independent one-shot probe. On `7.3.0-15-generic` expect
modeset build ID `c0daf6c7162c0247076e63492b6848e812bd36a3` and DRM
build ID `2c66fb3616192b306042911904725aa53ec43ba8`. Both isolated
builds matched byte for byte. Signing and rollback rehearsal passed.
The first physical sweep verified the mechanism. The cutoff remains open.

1. Verify the loaded pair, scanout GPU ID and render node. Arm probe 8
   and trace only `armedDisplayObservation`. Record background activity,
   clock policy, load batch counts, trace losses and handoff. Require
   the initial marker and all 37 changes to agree with the nine held
   readings, live CRC prefix, stopped dump and accepted primary starts.
2. Inspect [nucleus_submission_sweep](../../tools/notifier-crc.sql).
   Require steps 0–36 once each and independent control anchors on
   both sides. Every hardware threshold must remain clear. Each odd
   step targets the second calibrated active line after its control.
   Require two uninterrupted periods. Sweep 900, 250, 600, 300, 500,
   350, 450, 375 and 400 µs of requested lead first without added GPU
   work and then with all three workers. Keep the two passes separate.
3. Confirm the render fence signaled before ioctl entry. Check phase 36
   against the preceding control's apply ID, raster and active time.
   Report late arrivals separately. Inspect scheduler overruns and any
   intervening cursor or modeset activity. An intended release time
   cannot stand in for an observed submission.
4. Require one window UPDATE and at most one core UPDATE in phase 37.
   Both must advance PUT. Use the last kickoff's raw CPU bracket
   against the target's observed raw active time. Report the interval
   from `min_lead_ns` to `max_lead_ns`, including clock error. Compare
   each interval with its independently aligned checksum. A hit has
   zero slip and a miss one refresh of slip. Investigate all other
   outcomes before interpreting the run.
5. Report the smallest observed successful lead and largest observed
   missed lead with their intervals. Overlap, reversed ordering or
   missing outcomes leave the boundary unresolved. A posted CPU write
   cannot establish when hardware consumed the command. Do not convert
   a single sweep into a production scheduling margin.

**Candidate 3, December 26 2026 at 05:24 UTC.** Nucleus `752d96080`
ran with the above module IDs and kernel, 620.85.02 userspace and GSP.
The RTX 4090 rendered and drove the Dell S2725QC over HDMI at fixed
3840×2160 120 Hz. Automatic clocks sampled P8 at 210 MHz and 20% use
with Niri, Noctalia, Kitty, 1Password and Xwayland open. The load
workers completed 14, 16 and 16 batches. Perfetto skipped eight perf
samples without reported data loss. The stack unwind and noncontiguous
allocation warnings recurred. Niri returned at fixed 4K 120 Hz without
a flip timeout and the probe reset.

All 122 entries matched the baseline and 37 changes against the held
references. All 121 live entries matched consecutive calibrated ticks
with at least 191,460 ns margin. All 19 controls placed entry zero at
tick 8,471. All 37 confirmed starts agreed with that alignment. Every
fence signaled before ioctl entry. All 18 attempts arrived before the
requested release, with at least 5.61 ms to spare. Every window was
ungated and every commit advanced one core and one window PUT.
Each pass produced three hits and six single-refresh misses.

The table shows leads in µs before first active, rounded to 0.1 µs.
Choose the closest outcomes by the midpoint of each write interval.

| Added GPU work | Outcome | Step | Live lead | Offline lead |
| --- | --- | ---: | ---: | ---: |
| None | Latest hit | 9 | 401.0–506.5 | 429.4–478.0 |
| None | Earliest miss | 17 | 307.6–415.2 | 338.1–384.6 |
| Three workers | Latest hit | 31 | 323.6–434.8 | 357.6–400.7 |
| Three workers | Earliest miss | 27 | 304.2–414.3 | 337.1–381.3 |

The live calibration was about eight seconds old. For an offline
sensitivity check, [nucleus_submission_refit](../../tools/notifier-crc.sql)
uses the next successful fit spanning the same anchor and no intervening
reset. Project backward from that sample with the driver's aperture,
rate error, 5 ppm drift allowance and rounding. This conditional
calculation reduced the estimated error from 52–56 µs to 21–25 µs.
It separated the first pass only. Keep the live intervals for policy.

Step 27 requested 500 µs lead and missed. Step 31 requested 450 µs
and hit. Release to final PUT took 136,650 and 66,442 ns respectively.
The thread remained scheduled through both intervals. Median timing
assumptions would obscure this variation. Across attempts the interval
ranged from 30,985 to 136,650 ns. Repeat near a fresh calibration and
sample measured leads around 350–450 µs more densely before assigning
a cutoff. These results establish neither a load penalty nor a safe
latest submission time.

##### Candidate 4 fixed-primary scheduling

On December 26 2026, driver `f3087d1` (`620.85.02.nucleus25`) ran
with the [verified pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
on 7.3.0-15-generic with 620.85.02 userspace and GSP. The RTX 4090
rendered and drove the Dell S2725QC over HDMI at fixed 3840×2160
120 Hz. The [resize and turnover fixture](render-benchmarking.md#resize-and-turnover)
used automatic clocks, no load workers and no driver probes. Niri,
Noctalia, Kitty, 1Password and Xwayland stayed open.

At 14:42 UTC, Nucleus `16ecf14a9` matched all 327 reported presentations
to one primary image each. None preceded readiness or the end of
clock uncertainty. All 14 sequence requests returned usable estimates.
Of 311 image-phased targets, 219 missed by one refresh. In 216 cases
the preceding image occupied the target within 200 µs. Both targets
based on sequence estimates did the same. In all 218 cases the target
was within one period after the preceding receipt. No other phased
target met that condition. The display could keep scanning at 120 Hz
while the compositor drew for the wrong refresh.

At 14:47 UTC, `96e7e8389` reserved one opportunity for the acknowledged
primary on a live fixed grid. All 331 presentations matched a single
image observation. None preceded readiness or the end of uncertainty.
All 16 sequence requests returned usable estimates. Niri resumed at
fixed 4K 120 Hz both times with the stale plane table cleared and no
flip timeout. A kernel stack unwind warning during the initial failed
startup also appeared on prior boots. Perfetto skipped 10 and 16 perf
samples respectively. The frame joins were complete.

| Measure | Before | One opportunity reserved |
| --- | ---: | ---: |
| Phased targets within 200 µs of the preceding image | 218/313 | 0/314 |
| Phased targets more than half a refresh late | 221/313 | 3/314 |
| Unphased targets | 14 | 17 |
| Adjacent images less than 12.5 ms apart among gaps below 50 ms | 301/307 | 305/310 |
| Scene latch to projected first active line for gaps below 50 ms, median / p95 | 12.77 / 15.34 ms | 6.59 / 7.98 ms |
| First window request to reported presentation per step, median of eight | 15.92 ms | 14.58 ms |

Join `nucleus_refresh` to `nucleus_frames` on process, output, generation
and submission. Use the preceding submission's `flip_ns` for both the
occupancy check and the gap. Include unphased frames in the gap and
latch distributions. The short-gap selection excludes idle transitions.
The first request per step includes four with advance input. The three
remaining phased misses had ready margins of approximately −94, −5225
and +1 µs. Revisit admission lead for late work independently of queue
occupancy. The comparison covers one run each with ordinary background
activity. It measures compositor frame age on this mode. It cannot
establish input-to-photon latency or hardware timestamp enforcement.

##### Candidate 4 atomic timestamp requests

On December 26 2026 at 14:56 and 14:58 UTC, two temporary qualification
builds based on Nucleus `76892756e` used the same Candidate 4 pair,
kernel, userspace, GSP, RTX 4090 and fixed HDMI mode as the
[scheduling comparison](#candidate-4-fixed-primary-scheduling). The
static shell and one dark SHM client ran with the usual desktop open,
no load workers and automatic clocks. The GPU sampled P8 at 210 MHz
and 16–17% use before the runs. The driver probe stayed at zero.
Perfetto skipped seven and eight perf samples. All marker joins were
complete. Both handoffs cleared the stale plane table and restored
Niri at 4K 120 Hz without a flip timeout.

The fixture supplied explicit deadlines to the normal atomic commit
path, following the [timed presentation checks](../desktop/compositor/compositor-hardware-qualification.md#timed-presentation).
Each run alternated nine untimed controls with eight timed images.
Moving a small gray patch among three positions produced three distinct
held checksums, stable across runs. All 34 commit cookies matched one
primary observation and the corresponding marker's presentation time.
Feedback followed the upper clock bound. All 34 property reads returned
zero, including the reads immediately after timed commits.

| Threshold relative to predicted raster | Images | Observed raster | Hardware start after threshold |
| --- | ---: | --- | ---: |
| −500 µs | 8 | Same refresh | 478.61–478.65 µs |
| +500 µs | 8 | Following refresh | 7811.95–7811.99 µs |

All 16 starts respected the requested minimum. All observed rasters
were within 1 µs of the expected boundary. Readiness preceded the
original candidate's first active line by at least 2.26 ms, including
the requests that selected the following refresh. All untimed successors
displayed normally. This verifies transient property behavior. With
probes off the window programming trace is absent, so this cannot
distinguish a cleared hardware register from an expired threshold.

In both runs a 5 ms test-only request succeeded. A timestamp 3 ms in
the past, one 16 ms ahead, an unchanged primary framebuffer, VRR, a
second CRTC, an overlay and disabling the output each returned
`EINVAL`. Every corresponding untimed control succeeded. The blended
checksum stayed unchanged across each validation batch and a 20 ms wait.

An estimate of GPU time made by adding elapsed monotonic nanoseconds
to the last raster was accepted once and rejected once. In the first
run the two clocks diverged by 54 µs over the preceding 933 ms, larger
than the 36 µs reported conversion error. The nominal offset alone
cannot classify a request near expiry.

In the second run, step 2 swept 47 test-only requests in 5 µs steps
from −80 to +150 µs around that estimate. All 47 matched a kernel
check interval and return code. Project each requested PTIMER value
backward from the next observed raster, using its active timestamp
minus 299943 ns as the raster's monotonic time. Compare against both
ends of the check. The next image reported 71.5 µs clock uncertainty.
All 24 checks wholly within ±60 µs refused the request. All 13 wholly
above +80 µs accepted it. The remaining ten include expired requests
and intervals near the boundary. Overall 32 refused and 15 succeeded.
This brackets validation on this run. Use the driver's current clock
fit for admission and keep deadlines in the GPU domain.

##### Candidate 4 Wayland deadlines and cursor contention

On December 26 2026 at 15:24 and 15:26 UTC, two temporary builds of
Nucleus `72a96eda8` ran with the [verified Candidate 4 pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
from `f3087d1` on kernel 7.3.0-15-generic with 620.85.02 userspace
and GSP. The RTX 4090 rendered and drove the Dell S2725QC at fixed
3840 × 2160 120 Hz over HDMI. Automatic clocks, the usual desktop
applications open, no load workers, static test shell, one dark SHM
client and probes off. The GPU sampled P8 at 420 and 210 MHz with
14% and 8% use respectively. Perfetto skipped five and eight perf
samples. All expected pre-suspension primary image events were present.

The client sent real `wp_commit_timer_v1` constraints. For this test
only, admit visible updates within 30 ms, aim to submit 6 ms before
the last excluded refresh and set the GPU threshold 500 µs after its
predicted raster. Keep the ordinary production wait in userspace.

* All 14 observed timed images, including six with motion, reached
  the first eligible raster within 1 µs. First active followed the
  request by 2.30–5.54 ms with at most 64 µs reported uncertainty.
  All 18 stationary marker checksums matched across both runs. All
  eight untimed successors carried no threshold and displayed normally.
  Twice a new attachment superseded a timed state update in the same
  wire batch. Both old feedbacks were discarded. Both replacements
  displayed 5.64 ms before the discarded deadline.
* The first run received five cursor authorizations during each of
  three pending timed flips. Nucleus submitted no independent cursor
  commit until acknowledgment. The second run bypassed this serialization
  for a position-only update of the same cursor image. All three
  test-only requests passed. All three real nonblocking requests
  returned `-EBUSY`. All three equivalent controls after acknowledgment
  succeeded, before the primary reached its projected first active
  line. The [driver commit check](https://github.com/nucleus-os/open-gpu-kernel-modules/blob/f3087d1/kernel-open/nvidia-drm/nvidia-drm-modeset.c#L1035-L1077)
  rejects a nonblocking update while that CRTC's flip list is occupied.
  These results establish admission behavior. Cursor visibility still
  requires an independent observation.
* Each run submitted a separate final timed image and immediately
  requested display-device suspension with its flip pending. Both
  drained and disabled the output, completing after 59.42 and 46.45 ms.
  Neither final image produced a settled observation before retirement.
  Exclude both from visibility counts. This checks teardown, leaving
  cancellation after acceptance and session revocation unverified.
  Both handoffs restored fixed 4K 120 Hz without a flip timeout. Both
  sessions logged the recurring NVIDIA noncontiguous video-memory
  mapping warning at startup.

##### Candidate 5 independent cursor motion

On December 26 2026 at 15:38, 15:40 and 15:42 UTC, temporary builds of
Nucleus `0d41b1c47` ran on the [verified Candidate 5 pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
from `5d5c799`, kernel 7.3.0-15-generic and 620.85.02 userspace and GSP.
The RTX 4090 rendered and drove the Dell S2725QC at fixed 3840 × 2160
120 Hz over HDMI. Automatic clocks, usual desktop applications open,
no load workers, static shell and one dark SHM client. The GPU sampled
P8 at 210 MHz and 16%, 16% and 18% use. Perfetto skipped nine, eight
and nine perf samples. Only the middle run armed continuous checksums.

1. Repeat the [Candidate 4 comparison](#candidate-4-wayland-deadlines-and-cursor-contention).
   All three position-only updates succeeded during pending primary
   flips, as did all three controls after acknowledgment. All nine
   held checksums matched. Replacement discarded the old feedback.
   Suspending immediately after a separate final timed commit drained
   the flip and completed in 57.80 ms. Its visibility remains unknown.
2. Alternate two markers. Move the cursor from x=197 to 213 and back at
   y=199. Send one move on the first four transitions and two via x=205
   on the next four. Compare the continuous output with all six held
   combinations. The 120-entry dump matched its 119-entry live prefix.
   Entries 6, 14, 22, 30, 38, 46, 54 and 62 each showed the **old marker
   with the new cursor** for one refresh. The next entry always showed
   the new marker with that cursor. No intermediate position appeared.
   All twelve independent writes reached the cursor channel. The later
   ordinary cursor commits followed the primary acknowledgment. All eight
   hardware windows carried the requested threshold exactly once.
3. Repeat without the probe. All twelve position-only commits succeeded.
   Change the requested position again and add an event request, a
   primary FB_ID assignment of the pending buffer, or a different cursor
   framebuffer containing identical pixels. All 36 test-only checks
   passed and all 36 real nonblocking commits returned `-EBUSY`.

Across the three runs all 23 timed images with feedback matched their
own primary cookie and the first eligible raster within 1 µs. First
active followed the lower bound by 2.66–6.61 ms with at most 73 µs
reported uncertainty. This establishes independent position changes
for an unchanged cursor image on this fixed mode. It does not establish
an independent cursor image swap, VRR behavior or post-acceptance
cancellation. At this revision the production compositor still waited
before submission.

All three handoffs returned to 4K 120 Hz without a flip timeout. Each
session logged the NVIDIA noncontiguous memory mapping warning at startup.
The first logged a kernel unwinder warning in Niri before the measured
updates. The preceding boot also logged a bad frame pointer during
profiling. Investigate separately if it recurs outside trace collection
or accompanies a fault.

##### Candidate 5 compositor integration

On December 26 2026 at 15:53 and 15:55 UTC, repeat the two-marker
sequence above with the integrated display thread, the same kernel,
driver pair, RTX 4090 rendering and scanout, fixed HDMI 4K 120 Hz,
automatic clocks, desktop applications open and no load workers.
Both runs used a static shell and a temporary dark Wayland client
with driver probes off. The GPU sampled P8 at 210 MHz and 19% and 7%
use. Perfetto skipped six and eight perf samples respectively.

* With ordinary scheduling, request 400 µs after the projected refresh.
  All eight presentations followed the bound by 7.98–8.11 ms. None
  required a hardware threshold. This run establishes no latency gain.
* To force overlap, admit the client within 30 ms for this run alone.
  Request 2.5 ms after the projected refresh and move 4.2 ms before it.
  All eight submissions (71–78) received a threshold. Their observed
  rasters followed it by 7.833 ms within 1 µs, the first eligible start.
  First active followed the bound by 5.84–5.89 ms with less than 50 µs
  reported uncertainty. The first four cookies each carried one accepted
  move and the last four each carried two. Driver stores matched all 12
  moves in order. Only the earlier continuous checksum run establishes
  cursor visibility. The final change withholding cursor coordinates
  from ambiguous primary feedback was unit tested separately.

Both handoffs restored fixed 4K 120 Hz. Each run logged the NVIDIA
noncontiguous mapping warning at startup without a flip timeout.

##### Primary activity and fixed target accounting

On December 26 2026 at 16:17 UTC, Nucleus `aad874164` ran the
[resize and turnover fixture](render-benchmarking.md#resize-and-turnover)
on the [Candidate 5 pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
from `5d5c799`, kernel 7.3.0-15-generic and 620.85.02 userspace and
GSP. The RTX 4090 rendered and drove the Dell S2725QC over HDMI at fixed
3840 × 2160 120 Hz. Automatic clocks sampled P8 at 210 MHz and 7% use.
Niri, Noctalia, Kitty, Chrome and Xwayland stayed open. No load workers
or driver probes. Perfetto skipped 14 perf samples.

All 328 primary completions had readiness and one matching image.
No image preceded readiness or reached feedback before uncertainty
settled. All 16 sequence requests returned estimates. All 15 first
frames after gaps over one second scheduled immediately, without phase.
Together with startup they account for 16 unphased targets. Eight
trailed their estimates by over half a period. None counted as a miss.

Of 312 fixed targets, none coincided with the preceding image within
200 µs. Three missed by a refresh. The runtime counter agreed with the
independent image join and no uncertainty interval crossed the cutoff.
Of 308 adjacent gaps below 50 ms, 304 were shorter than 12.5 ms.

| Submission | Offer to render fence | Fence to acceptance | Acceptance relative to target |
| --- | ---: | ---: | ---: |
| 5 | 0.907 ms | 0.195 ms | 0.463 ms late |
| 320 | 8.078 ms | 0.138 ms | 6.310 ms late |
| 326 | 6.122 ms | 0.129 ms | 0.144 ms early |

The two late render fences explain two misses. For 326, acceptance
before first active did not establish eligibility for that raster.
The interval to the fence includes outstanding work and scheduling.
Separate GPU execution from queue and signal delay before changing
admission. This single run establishes accounting, not a speedup or a
new submission cutoff. Niri returned at 4K 120 Hz without a flip
timeout. The NVIDIA noncontiguous mapping warning recurred.

##### GPU cost at primary completion

On December 26 2026 at 21:23 UTC, Nucleus `199bbf7b4` repeated the
[resize and turnover run](#primary-activity-and-fixed-target-accounting)
with the same Candidate 5 modules, kernel, userspace, firmware, RTX 4090
rendering and HDMI scanout at fixed 4K 120 Hz. Niri, Noctalia, Chrome,
Kitty, 1Password and Xwayland stayed open. No load workers or probes.
Automatic clocks sampled P2 at 2535 MHz and 2% use before takeover,
compared with P8 at 210 MHz in the earlier run. These samples do not
establish clocks during individual frames. Perfetto skipped 14 perf
samples. Niri resumed at 4K 120 Hz without a timeout. The NVIDIA
noncontiguous mapping warning recurred.

The [frame inspector](render-benchmarking.md) matched 331 compositions
to 331 GPU durations and render fences. All fences signaled by KMS
acceptance. Of 330 presentations with matching image times, none
preceded readiness or the end of uncertainty. The last completion
(331) supplied only a receipt. Of 312 phased targets with visibility,
one missed. The other 18 visible frames had no fixed target.

Across 313 phased submissions the median, p95 and longest Graphite
durations were 0.057, 0.242 and 0.313 ms. The largest lower bound on
time outside the GPU span after the renderer offer was 0.217 ms.
The previous 8.078 ms display-offer-to-fence wait did not recur.
The earlier trace omitted GPU durations on receipts, so its delay
cannot be assigned to execution, queueing or fence signaling. Do not
infer a clock-policy effect or change the admission margin.

Submission 5 missed by one refresh in both runs. Both sampled the
first 33,177,600-byte SHM transfer. Compare the two offers separately.

| Interval in ms | 16:17 | 21:23 |
| --- | ---: | ---: |
| Scene publication to target | 2.786 | 3.300 |
| Scene publication to display thread receiving offer | 2.146 | 3.199 |
| Display offer receipt to render fence | 0.907 | 0.419 |
| Render fence to atomic acceptance | 0.195 | 0.090 |
| Transfer GPU duration, overlapping the above | 1.498 | 1.616 |

In the second run composition took 0.260 ms on the GPU. The display
thread received the offer with 0.101 ms remaining. The render fence
signaled after the target. The transfer duration alone cannot explain
the miss. Preserve the overlap when comparing earlier upload dispatch.

Before the latch, surface 10's first commit took 10.65 and 39.89 ms
to apply. The [isolated copier](../desktop/wayland/swift-wayland-architecture.md)
ran on CPU for 8.50 and 36.41 ms in those windows. Samples included
page faults. They do not establish how much time faults consumed.
Separate allocation, first touch and copying on the same SHM path
before changing staging reuse or client release. This delay precedes
the scene budget and explains neither of the older late teardown fences.

##### Full-output redraw after the fixture closes

At 21:28 UTC the same build and equipment repeated the workload after
the RTX 4090 returned to P8 without intervention. It sampled 210 MHz
at 33% use before takeover. Driver probes remained off, automatic clocks
and normal desktop applications stayed in place and no load workers ran.
All 328 frames had GPU duration, fence and image evidence. No presentation
preceded readiness or escaped the uncertainty check. Perfetto skipped
13 perf samples. Niri returned at 4K 120 Hz with the same mapping warning
and no flip timeout.

Match every logged `Transition frame` by output, generation and submission
within its session. Compare latch, acceptance, readiness,
target and presentation. The first full-screen transfer precedes step 0.
After step 7 the client windows close. Count the whole session and the
eight interaction windows separately.

| Run UTC | Interaction frames matched | Missed fixed targets during steps | Setup misses | Post-step misses |
| --- | ---: | ---: | ---: | ---: |
| 16:17 | 160 | 0/152 | 1 | 2 |
| 21:23 | 162 | 0/152 | 1 | 0 |
| 21:28 | 161 | 0/152 | 1 | 4 |

Unphased frames supply no fixed comparison. The receipt without an
image at 21:23 lies after the measured steps. The 21:28 setup transfer
took 1.599 ms and the copier ran for 10.18 ms between commit and apply.
The first transfer missed in every run.

At 21:28 submission 321 ended step 7. Submission 322 dropped the
full-screen client and repaired 8,079,360 pixels, up from 242,820.
The following six submissions each repaired at least 8.2 million pixels.
Of the 311 phased submissions, five missed. Times below are ms.

| Miss | Scene budget | Renderer offer to signal | Graphite elapsed | Outside GPU span, minimum | Acceptance relative to target |
| --- | ---: | ---: | ---: | ---: | ---: |
| 5 | 2.819 | 0.989 | 0.243 | 0.746 | +0.663 |
| 322 | 5.000 | 6.823 | 6.481 | 0.342 | +5.374 |
| 323 | 8.286 | 5.867 | 5.266 | 0.601 | +2.025 |
| 326 | 8.311 | 6.158 | 5.601 | 0.557 | −0.250 |
| 327 | 8.288 | 8.958 | 5.644 | 3.314 | +1.721 |

Only 322 exceeded its whole scene budget in GPU duration without
client acquires. On 327 there was no acquire or matching upload.
The NVIDIA fence (context 1052, sequence 701) enabled signaling 38 µs
after the renderer offer and signaled 8.959 ms after it. KMS accepted
134 µs after the recorded fence time. The trace lacks an independent
GPU end timestamp to divide the remaining interval between queueing
and signaling. The [clock samples in both traces](#closing-snapshot-command-replay)
show the slow frames running in P8. Investigate full-output repair on window removal
and the first SHM upload separately before changing global render lead.

##### Closing snapshot command replay

The [departure fixture](../../desktop/compositor/Tests/CompositorRendererLinuxTests/DeparturePixelTests.swift)
steps a 3840×2160 client and header through a close beneath a 480×300
blurred foreground. It compares retained rendering with a separate full
redraw at creation, a 16 px foreground move, snapshot substitution at
99.5% scale and 90% opacity, a second step at 97.5% and 50%, and removal.
The live and snapshot handles resolve to the same immutable test texture.
This isolates drawing from snapshot creation, spring timing and scanout.

Use the render node and tool setup in [RenderDoc captures](#renderdoc-captures)
and [Nsight Graphics captures](#nsight-graphics-captures).

```sh
collider test gpu-headless.linux-x86_64 --filter gpuHeadless_departureMatchesFullRedraw --renderdoc "$RENDERDOC"
python3 tools/renderdoc-report.py "$CAPTURES" --passes --bindings
collider test gpu-headless.linux-x86_64 --filter gpuHeadless_departureMatchesFullRedraw --nsight repair-depart-3-partial
```

On the RTX 4090 all five comparisons matched. RenderDoc 1.47 verified
36 labeled passes across six captures. Replay matched the readbacks and
all three pairs agreed byte for byte. Each full redraw covered 8,294,400
pixels in both the scene and output passes and took nine draws across
six passes. The incremental frames also used six passes each.

| Step | Scene repair (px) | Output write (px) | Draws |
| --- | ---: | ---: | ---: |
| Foreground move | 160,464 | 148,800 | 9 |
| First fade | 8,294,400 | 8,294,400 | 9 |
| Second fade | 8,217,300 | 8,217,300 | 10 |

Every pixel in the second fade's write region changed. The first pass
sampled the snapshot into the retained scene. Four local passes filtered
and blended the backdrop using two 512×512 scratch images. The last pass
sampled the scene for output conversion. The earlier Nsight Graphics capture
showed the first and last render areas at (9, 5), each 3822×2150, and
eleven draws, six pipeline barriers and no image copy in the rendering
submission. Exclude the subsequent test readback.

Tighter damage cannot eliminate either large region in this step.
Command areas alone establish neither GPU duration nor the cause of the
physical misses above.

**The fixture's last pass is not the physical one.** It fixes an 8-bit
sRGB output pipeline, so its last pass converts. In the 21:28 trace above
`swift.renderer.record.conversion` was zero on all 342 records and no
`final_pass_pixels` appeared: the NVIDIA plane and output curve converted.
Without a pipeline sRGB content composes in 8 bits, and the last pass
copies that image into the ten-bit scanout image. Neither the shader nor
a half-float composition costs anything on this output.

Compare the closing frames of the two runs of the same build. At 21:23
frames of at least 8.0 million repaired pixels took 0.233–0.269 ms on
the GPU after the close. At 21:28 they took 4.455–6.481 ms. Each trace
samples the GPU's clocks every 20 ms. Match every frame of that size to
the last sample before its submission. At 21:28 the seven slow frames ran
at 210 MHz graphics and 405 MHz memory. The other 82, and all 91 at
21:23, ran at 2535 MHz or more with memory above 10000 MHz and took
0.051–0.314 ms.

**Drawing straight into the scanout image cost more GPU time.** A prototype of
[that path](rendering-architecture.md#painting-and-composition)
removed the copy. Each backdrop copied its own region out of the scanout
image, which allows a transfer read but no sampling. The prototype matched
full redraws and all 765 of its recorded frames were direct.
`fullOutputDepartureAfterIdle` closed a dark 3840×2160 window six times,
each after 8 s idle, at a fixed 120 Hz on the RTX 4090. Both runs began
in P8 at 210 MHz graphics and 405 MHz memory, with a browser and
terminals open. Ranges span the six closes.

| Closing frames | Composed, then copied | Drawn directly |
| --- | ---: | ---: |
| Presented | 454 | 394 |
| GPU p50 (ms) | 3.28–3.49 | 3.27–3.92 |
| GPU p95 (ms) | 5.35–6.12 | 6.57–9.84 |
| GPU worst (ms) | 7.34 | 10.56 |
| Not ready by the target | 22 | 55 |
| Intervals over 12.5 ms | 19 | 74 |

The last two rows, and the frames presented, do not compare the builds:
the trace's stack sampler stalled the direct run, as described below. A
frame counts as stalled when a display thread stretch longer than 1 ms
overlaps it. No composed frame was stalled. Without the 102 stalled ones,
21 of 292 direct frames were late. The GPU difference remains: over the
first 50 ms of a close the mean rose from 5.33 to 8.45 ms, and up to
320 ms from 5.21 to 6.06 ms. From 350 ms on it was 3.15 and 3.28 ms.
The copy is therefore not the cost to remove. The runs are
`20261226T220350.501Z-3017909903` and `20261226T221618.539Z-2874593257`,
one of each build. They do not show why drawing into the scanout image is
slower. Compare its layout and compression with the composition's before
trying this again.

**The whole close runs in P8.** In both builds every sample during all six
closes read P8 with memory at 405 MHz. The composed build's frames took
about 5.1 ms until 321–345 ms into each close, then about 3.3 ms, with the
same passes, draws and repair. The sampled graphics clock left 210 MHz at
300–442 ms and read 225–330 MHz at first. A rise to about 330 MHz would
account for the drop if the samples lag it. They cannot date it.

All 22 late frames of the composed build came before the last of those
drops. Six were the first frame of their close, whose budget was
2.35–7.20 ms and whose GPU work took 6.04–7.34 ms. The other 16 had
8.21–8.31 ms and took 4.99–6.39 ms. Most of them fell about 100 ms apart.
Their fences signaled up to 3.7 ms later than the renderer's offer and GPU
span explain, against about 0.6 ms for the 191 on-time frames before
330 ms. No other process's CPU work lines up with them. The compositor
never raises clocks itself under the
[clock policy](../architecture/nucleus-runtime-architecture.md#gpu-clocks).

**The trace's samplers do not cause those late frames.** The composed build
ran again without the clock sampler as `20261226T222633.670Z-3681878962`
and without either sampler as `20261226T223354.561Z-2375010684`. The
second presented 456 frames, 21 of them late, with 17 intervals over
12.5 ms: the first run's result again. Six were first frames. The other 15
had fences 2.96–3.95 ms later than offer and GPU span explain.

**The delays keep a beat of their own.** In the run without samplers 46
frames after the first of each close signaled more than 1.8 ms late by
that measure. Folded at 100.16 ms, 42 of them, and all 15 late ones, fall
on two beats about 42 ms apart that hold their phase across all six closes
and the idle between them. The first run's delays fit the same two beats
at that period. The closes therefore do not start them. After about 340 ms
a frame is short enough to absorb one. No CPU thread checked wakes every
100 ms in phase with them, and only the compositor's and shell's DRM
fences signaled during the closes. The NVIDIA Vulkan driver's
`[vkrt] Analysis` thread works for 1–10 ms about every 100 ms of a close,
but drifts against the beat. This points below the CPU, to the GPU
firmware's own periodic work, without identifying it. On a beat a frame
in P8 needs 9.4–11.2 ms of an 8.3 ms budget.

The open 620.85.02 kernel modules hold no 100 ms timer that runs here. Their
`rm_state_monitor.h` gives the firmware's state monitor task a 100 ms
period, above the firmware's main task in priority. The registry key
`RMGspStateMonitor` turns it off and defaults to on. It is not the cause.
After a boot with `NVreg_RegistryDwords="RMGspStateMonitor=0"`, which
`/proc/driver/nvidia/params` confirmed, the closes without samplers ran as
`20261226T224423.429Z-3940609291`. Of 453 frames 25 were late, 19 of them
after the first of their close, with 20 intervals over 12.5 ms. The same
two 100.16 ms beats held 17 of those 19. The source of the beats stays
unknown. Treat them as a cost a frame in P8 must fit.

**The scene pass is where the time goes.** With each pass timed
(`nucleus_passes`) and both samplers off, the closes ran as
`20261226T230242.242Z-96349189`: 454 frames, 21 of them late and 15 of
those after the first of their close. Frame totals match the earlier runs,
so the timestamps add no cost that shows. All but 12 frames drew eight
passes. Their means, in ms:

| Part of the frame | First 50 ms | 150–320 ms | After 320 ms |
| --- | ---: | ---: | ---: |
| Scene, up to the bar's backdrop | 4.52 | 4.44 | 2.66 |
| Backdrop, five passes | 0.23 | 0.19 | 0.15 |
| Scene above the backdrop | 0.10 | 0.07 | 0.05 |
| Copy to the scanout image | 0.46 | 0.37 | 0.36 |
| Outside every pass | 0.07 | 0.06 | 0.06 |

Early in a close the scene costs about 0.55 ns a pixel, over ten times the
copy, though both cover the display once. Between 330 and 347 ms it drops
to 0.32 ns a pixel while its area stays the same. The copy barely changes.

**Reading less of each shadow saves about 0.4 ms.** A shadow is a cached
image larger than its layer. Drawing it once sampled and blended all of it.
It now samples the band along its edges and stretches one texel over the
flat middle. The same closes ran as `20261226T232306.022Z-101521816`:

| | Whole shadows | Shadows in parts |
| --- | ---: | ---: |
| Scene pass, first 50 ms (ms) | 4.52 | 4.07 |
| Scene pass, 150–320 ms (ms) | 4.44 | 4.14 |
| Scene pass, after 320 ms (ms) | 2.66 | 2.28 |
| Frame p50, range of the closes (ms) | 3.26–3.35 | 2.91–3.03 |
| Frame p95, range of the closes (ms) | 5.46–5.56 | 5.01–5.13 |
| Late frames | 21 of 454 | 24 of 452 |
| Intervals over 12.5 ms | 18 | 20 |

Every close took less GPU time, and none of it reached the deadlines. One
run of each build does not tell their late counts apart.

**Most of the scene pass is the desktop behind the window.** The last frame
of each close repairs 7.97 million pixels after the window has gone. It
draws three operations, one texture and two shadows, and its scene pass
took 2.56 ms with whole shadows and 2.19 ms with shadows in parts. Settled
frames that also draw the fading window took 2.61 and 2.21 ms.
In that build `WindowSceneAuthor` gave the wallpaper a window's shadow
and rounded clip. The shell also lacked a route to declare its opaque
region. Either condition prevented the wallpaper from proving full
coverage. The graph starts every nonempty repair with a clear even when
it can omit every operation below a texture.

**The wallpaper can now scan out under the bar.** Run
`collider test session-seat.linux-x86_64 --filter fullOutputDepartureAfterIdle`.
For attribution repeat with `--trace` and add `--trace-passes` to
reproduce the pass measurements below.
Compare `nucleus_frames` with `nucleus_stages` by output, generation
and submission within the compositor process. Use the fixture's reported
keys to select frames. Check `direct`, `covered` and `receipt_only`
before joining GPU times. A receipt alone has no image timestamp.

Run `20261226T233517.707Z-3670744395` rendered and scanned out on the
RTX 4090 at fixed 3840×2160 120 Hz, with a terminal open, driver-managed
clocks, P8 before takeover and the earlier state monitor override still
set. After each of six closes the wallpaper reached the primary plane
and the bar used an opaque cover. The final repair fell from 7,967,916
to 407,040 pixels and shadow materials from two to one. All six final
frames reported receipts only. Neither image time nor a pass duration
for those covers follows from these records.

Compare the preceding composed frames with the shadows-in-parts run.
Pool frames across the six closes, exclude the final frame in both runs
and measure elapsed time from the close request to the scene latch.

| During animation | Previous | Screen edges and opaque region |
| --- | ---: | ---: |
| Composed frames | 446 | 448 |
| Mean first pass, first 50 ms (ms) | 4.315 | 4.101 |
| Mean first pass, after 320 ms (ms) | 2.232 | 2.102 |
| GPU p50 / p95 (ms) | 3.017 / 5.096 | 2.932 / 5.072 |
| Ready after target | 24 | 21 |
| Presented over half a refresh late | 26 | 24 |

The change removed a full-output repair at rest. The two single runs
show little movement in GPU p95 during animation. Three frames in the
new run were ready by target but missed their refresh. Keep admission,
actual presentation and receipt-only completion separate. Account for
coverage and the interval outside GPU execution before choosing a cache
or encoder.

**The stack sampler stalls the display thread.** The run without only the
clock sampler had 44 late frames, and 31 of them were stalled. Join
`perf_sample` to `sched` for the display thread over the closes and the
idle between them. With the
clock sampler off, all 106 of its stretches on a CPU that held a sample
lasted over 1 ms, up to 11.77 ms. In the direct build's trace all 113 did,
up to 12.35 ms. None of the 3,731 and 3,212 stretches without a sample
lasted over 0.25 ms. Samples mostly stop until the thread resumes, wherever
it was, in user code or the kernel. In the first composed trace none of
111 sampled stretches reached 1 ms, and why is unknown. Without the stack
sampler no stretch exceeded 0.24 ms. The render thread runs for over 1 ms
about 30 times in every trace, sampled or not. Judge deadlines with
`--trace-stacks=false`.

##### Vblank clock replay

On 620.73.04 the hardware callback uses a raw clock calibration even
though [DRM advertises monotonic timestamps](https://docs.kernel.org/gpu/drm-uapi.html#c.DRM_CAP_TIMESTAMP_MONOTONIC).
NVKMS [requests platform time](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia-modeset/src/nvkms-evo.c#L8859-L8879).
The [timer sampler](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia/src/kernel/gpu/subdevice/subdevice_ctrl_timer_kernel.c#L374-L440)
calls [osGetPerformanceCounter](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia/arch/nvalloc/unix/src/os.c#L125-L129),
which [reads](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia/os-interface.c#L791-L794)
[ktime_get_raw_ns](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/common/inc/nv-time.h#L59-L62).
NVKMS [adjusts the GPU timestamp to the first active line](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/src/nvidia-modeset/src/nvkms-rm.c#L5390-L5406).
The DRM callback [stores that value](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L3291-L3295)
and [returns it unchanged](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-crtc.c#L2685-L2689).
The [pre-interrupt fallback](https://github.com/NVIDIA/open-gpu-kernel-modules/blob/620.73.04/kernel-open/nvidia-drm/nvidia-drm-modeset.c#L665-L701)
uses a separate clock.

Replay the enabled trace offline. Its 29 paired clock snapshots show
monotonic minus raw increasing from 581.550 to 607.703 ms. Interpolate
between adjacent snapshots without extrapolation. Match the kernel
vblank by sequence and timestamp at the flip event's microsecond
precision. Check a single CRTC and one row per submission first.

```sql
WITH clocks AS (
  SELECT r.clock_value AS x, m.clock_value AS y
  FROM clock_snapshot r JOIN clock_snapshot m USING (snapshot_id)
  WHERE r.clock_name='MONOTONIC_RAW' AND m.clock_name='MONOTONIC'
), spans AS (
  SELECT x, y, lead(x) OVER (ORDER BY x) AS x1, lead(y) OVER (ORDER BY x) AS y1
  FROM clocks
), ticks AS MATERIALIZED (
  SELECT extract_arg(arg_set_id,'seq') AS seq,
         extract_arg(arg_set_id,'time') AS stamp, to_monotonic(ts) AS tick
  FROM ftrace_event WHERE name='drm_vblank_event'
), replay AS (
  SELECT d.submission, d.accepted_ns, d.received_ns, f.latch, tick,
         y + round((d.raw_ns-x)*1.0*(y1-y)/(x1-x)) AS mapped
  FROM nucleus_refresh d JOIN nucleus_frames f USING (upid,output,generation,submission)
  JOIN spans ON d.raw_ns >= x AND d.raw_ns < x1
  LEFT JOIN ticks ON seq=d.raw_sequence AND stamp BETWEEN d.raw_ns AND d.raw_ns+999
)
SELECT tick IS NOT NULL AS matched, count(*) AS frames, count(DISTINCT submission) AS ids,
       sum(mapped < latch) AS before_latch, sum(mapped < accepted_ns) AS before_accept,
       sum(tick < accepted_ns) AS prior_ticks, sum(mapped > received_ns) AS future
FROM replay GROUP BY 1;
```

Of 334 flips, 325 matched a kernel vblank. Conversion placed 301 inside
the acceptance-to-receipt window. For the other 24, both the mapped
timestamp and the independently traced vblank preceded acceptance.
In ten cases both also preceded latch. On the last replacement's first frame
the mapped time preceded latch by 5.040 ms and acceptance by 7.437 ms.
All nine unmatched millisecond timestamps mapped into the future.
Never promote a sample solely because conversion puts it in bounds.

Across 7,328 kernel vblank events, eight gaps of 0.308–3.241 seconds
advanced the sequence by only one. Restart count validation across idle.
Keep the clock replay diagnostic until an independent observation ties
the specific submitted image to a retrace. Recheck the calibration and
the fallback separately when the driver changes.

### Backdrop scratch storage

Run `gpuHeadless_fractionalBackdropScratchPreservesPixels` in
`gpu-headless.linux-x86_64`. Compare the full readback of a blurred
black and white edge for three consecutive fractional titlebar positions
with and without priming the recorder. Require the edge to blur and the
two results to match byte for byte on each frame. Replay
`nativeFrameResponse` with tracing and run the
[allocation query](#allocation-cost-at-window-opening). Check the first
transition to 29 covered rows for new image allocations. Count the cost
before the first output request on its dispatch thread separately.

```sql
WITH start AS (
  SELECT s.upid,w.utid,min(w.ts) AS first_request FROM nucleus_stages s
  JOIN nucleus_dispatch_windows w USING(request_id) GROUP BY 1,2
)
SELECT a.upid,count(*),sum(z.dur),max(z.ts+z.dur)-min(z.ts) AS span_ns
FROM start a JOIN thread_track t USING(utid) JOIN slice z ON z.track_id=t.id
WHERE z.name GLOB '*allocateImageMemory*' AND z.ts<a.first_request
GROUP BY a.upid;
SELECT upid,submission,operations,frame_snap_ns,ready_margin_ns
FROM nucleus_stages WHERE damage_pixels=682520;
```

Graphite can use two 16-row color targets concurrently and needs an
additional 32-row target when fractional coverage grows. Depth is
shareable across passes of the same size. Prime these backing sizes
at widths 256, 512 and 1024, covering the observed 512-wide transition
and its neighboring power-of-two widths. Nine RGBA16F and six D16
images total 1,089,536 bytes of texels before driver padding and
allocation granularity. The compositor requests these once per context.
The caches retain their normal budgets and eviction rules. Larger
bands, other formats and cache pressure can still require allocations.
Recheck the keys when changing Skia or the backdrop filter.

On December 19 the 220942 UTC replay on the shared RTX 4090 with
virtual KMS and concurrent builds recorded 15 image allocations on
each compositor dispatch thread before the first request. They spanned
0.797 and 0.798 ms from first start to last return. No dispatch after
the initial window draw (fixture submission 2, installed shell 6)
allocated an image. The matching 682,520-pixel frame snapped in 0.041 ms
and was ready 2.807 ms before target. All 107 timed frames were ready by
target. Two initial flips remained unresolved. All 46 application pixel
checks and the three readback comparisons passed. Perf skipped 14 samples
with no reported trace loss. This verifies reuse in the opening workload.
Driver contention during other allocations remains open.

## Graphics launch and packaging

Use the same external Swift application and scene for all
[launch trials](graphics-backend-architecture-plan.md#phase-3--select-a-path-at-launch).
Record the artifact digest, packaged paths, request source, ordered
candidates, device and driver, required features, presentation target,
rejections and final choice. Run from a clean environment without the
source checkout. Separate automatic policy from a forced selection.

| Trial | Required evidence |
| --- | --- |
| Single path | One complete drawing path, no unselected backend dependencies, unchanged application source |
| Both paths | Same executable digest for both forced launches, correct renderer and surface, matching reference scene and input behavior |
| Automatic launch | App preferences precede host defaults, an ineligible preferred path releases all partial state before the next candidate |
| Optional driver missing | Process reaches selection without loader failure and the remaining eligible path starts |
| Forced unknown, absent or unsuitable path | Actionable failure with requested path and unmet requirement, no silent substitution |
| All candidates rejected | One diagnostic per attempted path, no published device or retained workers |
| Cancellation, surface replacement and device loss | No stale callbacks or cross-generation resources, bounded retirement and same-API recovery or explicit failure |
| Mixed package | One coherent Skia symbol set, measured size and startup cost, no other driver loaded on forced launch or host shader tools packaged |

Inspect dynamic dependencies and their actual loads. Verify app and
framework imports, shader artifacts and the [Collider reuse matrix](../collider/collider-build-qualification.md#graphics-configuration-changes).
Apply the controlled comparison below before drawing performance conclusions.

## Windows graphics experiments

Linux x86_64 cross-compiled Windows x64 Swift 6.4.3 with MSVC-compatible
headers and Windows SDK 10.0.26100. The isolated source trial rebuilt Swift
Core, concurrency, Dispatch and BlocksRuntime. The executable link omitted
stock Swift static archives and retained the SDK startup object and Windows
system libraries. Check the loaded Swift module paths, archive references
and final PE imports. The games header control excluded 18 known symbols
and exposed the five tested argument and symbol lookup functions. This
screen does not establish the complete platform allowlist.

With the source-built runtime under Proton, core behavior completed.
The detached-task control completed initially. A later run of the same
source configuration timed out after entry and before the worker marker
with reciprocal Wine loader and fiber-local storage waits. This control
has no actor or graphics calls. The actor scheduling fixture passed once and timed out
twice. The instrumented hang occurred after entry and before actor
completion. Wine reported reciprocal waits on loader and fiber-local
storage locks. Separate Windows thread pool and Dispatch group controls
each completed 32 callbacks. Retain the failures.

A fresh Linux provision used Swift 6.4.3, a pinned Visual Studio
17.14.37930.15 package manifest and the matching SDK UCRT. The rebuilt
actor executable completed on Experimental 11.0 (20261209) and stalled
after entry on GE-Proton11-18 x86_64. The detached-task executable
stalled after entry on both. Each pair ran identical executable bytes
in separate private prefixes. All three timeouts showed reciprocal
`loader_section` and `fls_section` waits. Keep the two controls separate
from graphics.

Replaying the preserved binaries on the cached Experimental build
`27263902` reproduced the actor timeout after `Scheduling started`.
Threads `00e4` and `00e0` each waited for the lock held by the other
in `fls_section` and `loader_section`. The detached task completed in
its own prefix and stalled on another replay.

The [scheduling controls](../../collider/internal/fixture/testdata/windows/README.md#scheduling-controls)
isolated a lock inversion on that build. The same blocked stacks appeared
in the saved actor and detached-task executables and a C++ Dispatch
control with no Swift runtime. The static Swift relinks used for symbol
maps matched the original images' code sections.

| Thread | Held lock | Call path to the opposite lock |
| --- | --- | --- |
| Exiting primary thread | `fls_section` | `dispatch_main` calls `_endthreadex`. Wine invokes `_libdispatch_tsd_cleanup` through `RtlProcessFlsData`. In `_dispatch_queue_cleanup2`, starting a worker reaches `_beginthreadex`, `GetModuleHandleExW` and `RtlPcToFileHeader`, which needs the loader lock. |
| Starting worker | `loader_section` | Wine's `loader_init` calls `fls_alloc_data` and waits for the fiber-local storage lock before running application work. |

The [Dispatch patch](../../collider/internal/windispatch/main.patch)
keeps the original thread in `dispatch_main`, waits on Dispatch's existing
auto-reset event and drains the bound main queue on each wakeup. This
removes worker creation from this thread-exit path. Five uninstrumented
runs each of the C++ main queue, detached task and actor controls passed,
including the thread identity, sleep and cancellation checks.

Both desktop async controls also stalled with the SDK DLL at
`dispatch+0x126f8`, the return address after the call to `_endthreadex`.
In three paired diagnostic runs per saved application, changing only
`dispatch.dll` from `4d530b5de15c` to `d7fc9792f7be` (SHA-256 prefixes)
gave six completions with the patch. The SDK DLL stalled once in the
Foundation-free control. Both rebuilt desktop controls completed three
further runs each without the observer. The 184 matching export names
and ordinals and the observed calls cover only this SDK and these uses.
Retain the original failures.

The [Collider products](../collider/collider-build-qualification.md#windows-dispatch-products)
repeated all three static controls five times each and both desktop
controls three times each. All 21 private Proton runs completed. These
desktop runs used both rebuilt DLLs. Only the earlier one-DLL comparison
isolated Dispatch. The desktop product omitted the games API changes.
Native Windows thread teardown and suspend remain open.

The D3D12 experiment used a shared RTX 4090, private Xvfb and Proton
Experimental 11.0 (20261209). Wine's built-in D3D12 failed device creation
with `0x80070057`. Use Proton's matching VKD3D-Proton and DXVK libraries
inside the test environment only. A Swift caller drove a desktop C++
adapter with a feature level 12_0 device. Linux DXC 1.10.2611 compiled
vertex and pixel shaders to Shader Model 6.0 DXIL and DXV validated both.

Reproduce with a 73 by 41 RGBA8 target, triangle vertices at (8, 6),
(64, 6) and (8, 34), and a distinct background. Encode integer pixel
coordinates in red and green. After a fenced copy, check every pixel
center against the three edges and compare all four channels using the
reported row pitch. All 784 covered and 2,209 background pixels matched
with 512-byte rows. The same texture was copied to a flip-discard back
buffer. DXGI Present returned `S_OK` and the second fence completed.

The two-queue follow-up used one device and a render target with
simultaneous access enabled. Return the texture to COMMON between
producers. Export a shared fence, reopen its handle and close the handle.
The second direct queue waits for the triangle, clears an 8 by 8 magenta
rectangle at (4, 2) and signals completion. The first queue waits before
readback. The overlay replaced 16 triangle pixels and 48 background
pixels. All 2,993 pixels matched and presentation returned `S_OK`.
The fixture used GPU waits in both directions. It made no claim about
physical queue overlap.

The repeated direct control alternated two slots on one pair of queues.
Each slot retained its texture, readback buffer, command allocators and
shared fence for four submissions. Advance the slot's fence by three
per use. Wait for retirement before resetting allocators or returning
write access. Keep the triangle viewport fixed and vary the clear color
per frame. Drain both slots and release back buffers before each resize.
Skip a zero-size request, resize to 131 by 53 and restore 73 by 41.
All 103,432 pixels matched across 24 frames with 512- and 768-byte row
pitches. Each Present returned `S_OK`.
The zero-size request tests submission policy. Native minimize and
restore events remain open.

This is a correctness observation on one translated path. Display
visibility, native driver behavior, performance and
[console validation](../platforms/console-platform-feasibility.md)
remain open. Repeat when the toolchain, shader, translation libraries,
adapter or driver changes. Record the exact inputs and keep native and
translated results separate.

### Windows Graphite build controls

With Skia `8545bf8ac90e133321053bad6cce3f8c33788984` and its Dawn pin
`afdeef949122882257993ac2d154b64095949386`, generate Dawn's version,
C and C++ headers on the host. A Windows x64 C++20 translation unit
compiled against those headers and Skia's public headers. It constructs a
Dawn Graphite context, checks resource device identity, imports shared
texture memory and wraps a WebGPU texture for rectangle recording,
insertion and submission. No Skia or Dawn library was linked in that test.

The pinned [Skia Dawn action](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/third_party/dawn/BUILD.gn)
selects `clang-cl.exe` for a Windows target. Its [CMake helper](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/third_party/dawn/cmake_utils.py)
selects `rc.exe`, `mt.exe` and `lib.exe` from Windows installation paths.
Select host executables independently of the target headers and libraries.
A Linux CMake control using LLVM 21 built the direct adapter archive and
linked both a C++ control and the Swift caller. It did not run those
upstream build actions. Verify CRT selection across the combined archive,
Skia and Swift, including the upstream static C++ library dependency.

In a separate Linux development trial, the unmodified GN action for
Windows selected a missing `clang-cl.exe`. A local Skia helper patch
selected Linux LLVM 21, the Windows x64 ABI and the DLL runtime. The
fixture generated the isolated GN action, consumed its Windows tool
settings and ran Skia's archive combiner on Dawn's generated dispatch
code and utility objects. The linked control imported `MSVCP140.dll`
and dispatched a call through a counting callback under Proton. No
native WebGPU device was created.

All 15 Graphite Dawn backend translation units at this pin compiled
to Windows objects. The procedure archive defined all 107 distinct
WebGPU entry points they referenced. Repeat the symbol comparison
after either pin changes. Keep these partial archives separate from the
following device test.

### Windows Graphite execution under Proton

The Linux experiment at the same pins ran the complete GN Skia target
and nested CMake Dawn action offline. It used Linux LLVM 21, the matching
26100 UCRT, MSVC 14.44.17.14 and the DLL CRT. Disable the optional C++
module interface when CMake cannot scan imports. Supply the Dawn commit
to its version generator when building from an exported tree. Check the
generated header and procedure table together. A default build used FXC.
To test DXC, enable Dawn's dynamic DXC code with the x64 compiler and
validator from the verified 1.10.2611 release. Check the device toggle
and the loaded compiler module. Linux DXC and DXV remain host tools.

| Windows x64 configuration | Skia objects | skcms objects | Dawn including Tint | Swift executable bytes |
| --- | ---: | ---: | ---: | ---: |
| Graphite Dawn with D3D12 | 671 | 2 | 689 | 68,299,264 |
| Graphite Vulkan and Dawn with D3D12 | 701 | 2 | 689 | 68,692,480 |

Every archive member used the x64 DLL CRT. Each image linked one Skia.
Dawn's own Vulkan backend stayed disabled. Both builds used DirectWrite,
ICU and HarfBuzz and omitted optional codecs. The sizes exclude runtime
DLLs, the font and the 10,876,560-byte ICU data file. The
[build trial](../collider/collider-build-qualification.md#windows-skia-development-evidence)
records the additional text archives and ICU symbol isolation.
The combined Swift fixture delayed D3D12 and DXGI
imports and resolved Vulkan at launch. Its SHA-256 was
`b84b0bfc172a792125424f1473d4ee5b4e5f87e13a736d1be748ac01adf1a4be`.
Relinking the same objects with LLD `/Brepro` reproduced both images.
Both forced launches used those bytes. Vulkan ran without packaged DXC
and checked that D3D12 stayed unloaded. VKD3D-Proton itself uses Vulkan,
so the converse needs Windows. Automatic selection honored the preferred
packaged path and skipped missing DXC. Forced missing, unknown and
unpackaged requests failed without substitution.

On the shared RTX 4090 in private Xvfb, each path matched all 8,192
RGBA pixels of a 128 by 64 offscreen frame. Check the solid rectangle,
uploaded two-color tile and triangle analytically, including quarter
and three-quarter coverage along the diagonal. Compare aliased Roboto
text with CPU rasterization of the same font. It covered 478 pixels.
Discard a subsequent blue recording before insertion. On the same
ordered recorder, attempt to insert a red clear across that gap.
Both backends returned `kOutOfOrderRecording`, delivered one failed
completion and retained the original pixels. After dropping an ordered
recording, start a new recorder for independent work. This tests
insertion failure. GPU submission failure remains a separate case.
Repeat with independent text and shaping references before drawing
conclusions about typography.

For mixed rendering, get the D3D12 device from Dawn and use it for
the direct triangle. Check ownership, format, shape, render usage and
simultaneous access before import. The [pinned implementation](https://dawn.googlesource.com/dawn/+/afdeef949122882257993ac2d154b64095949386/src/dawn/native/d3d12/SharedTextureMemoryD3D12.cpp)
resets state to COMMON. Raw resource import requires Dawn's
`allow_unsafe_apis` toggle. Keep validation enabled. Import each texture
once per size and each slot's producer fence once per device generation.
Begin initialized access for each turn with the slot's DXGI fence at
1, 4, 7 and 10 for the first size. Keep advancing by 3 across resizes.
Wrap that texture in Graphite, submit the magenta rectangle and clip
a half-opaque black draw to its inner 4 by 4 pixels. End access and
wait on the returned fence and value before copying. Retain both fence owners and the
texture through retirement. The same 24-frame sequence as the direct
control matched all 103,432 pixels, including RGBA (127, 0, 127, 255)
inside the clip. Every Present returned `S_OK`. This used no application
copy between producers. Readback and presentation each copied 413,728
bytes of logical pixel data over the sequence. Measure physical traffic
and synchronization costs separately.

Importing without simultaneous access lost a disposable Dawn device
with an internal error even though D3D12 reported `S_OK`. Keep this
negative trial isolated. Separately force Dawn loss after submission
and invalidate the generation. Destroy the context and device, enumerate
the adapter again on the same instance and recreate all drawing state.
The replacement repeated the offscreen check and 24 presents with a
different background. Only then drain the old completion. It retired
once without publishing stale work. The replacement completion retired
and published once. This establishes recovery from logical Dawn loss
under Proton. Physical device removal, survival of a native window and
GPU activity at the instant of loss remain unverified.

Repeat on changes to pins, patch set, compiler, SDK or translation stack.
Keep native Windows, driver copies and stalls, full UI semantics, surface
replacement, SDK delivery and restricted targets open. This experiment
does not advance the [production phases](d3d12-backend-plan.md).

### Windows Swift transfer panel

The [panel fixture](../../collider/internal/fixture/testdata/windows/README.md#swift-transfer-panel)
uses Swift 6.4.3 with the desktop Windows headers. It converts sRGB
gray 0.5 to linear 0.21404114 within 0.000001. A NucleusUI context
with in-memory host services installs the Skia text backend. Three
`Label` views use the bundled Roboto at 16 points. DirectWrite loads
the face. SkParagraph shapes with HarfBuzz and ICU. Omit `icudtl.dat`
in a separate launch and require initialization to fail.

Publish one retained view hierarchy through
[`ViewLayerPublisher`](../../frameworks/ui/Sources/NucleusUI/ViewLayerPublisher.swift).
The application host bundle supplies the paint store and resource
lifetimes. [`RenderCommitSink`](../../frameworks/rendering/Sources/RenderHost/RenderCommitSink.swift)
lowers layer transactions into `RetainedTreeStore`. Before acquiring
the shared texture, update the views, publish, take the revision's damage
and run [PresentationWalk](../../frameworks/rendering/Sources/FramePlanning/PresentationWalk.swift)
for the view root in the publisher's context. Keep one panel recorder
per device. Run the frame driver's [texture resolution](../../backends/skia/Sources/Renderer/render/FrameTexturePass.swift)
and [damage planning](../../frameworks/rendering/Sources/FramePlanning/FrameDamage.swift).
Repair a transparent [output accumulator](../../backends/skia/Sources/Renderer/render/CompositionSurface.swift)
and blend its snapshot over the direct producer's pixels. This adds a
full-surface draw on each frame. The imported surface stays inside Dawn
write access. The persistent accumulator and cached textures are separate
Graphite resources.

Use the 38 by 22 [toggle](../../frameworks/ui/Sources/NucleusUI/Toggle.swift)
and the [progress indicator](../../frameworks/ui/Sources/NucleusUI/ProgressIndicator.swift).
Selection alternates through frame 5 and holds for the last two frames.
The switch is on for frames 2, 3 and 7.
Reveal 0, 3, 48, 105, 135, 192, 192 and 240 columns. Restore the clip
before drawing three labels. Keep the direct triangle and blended
rectangle visible beside the panel.

The first publication created eleven view layers and nine paint entries.
The remaining fifteen frames retained the layer identities. Across two
devices, sixteen frames used fourteen tree revisions. On both devices,
frame 6 kept the preceding revision. Frame 7 changed one property. Other updates
changed two. Toggle and badge indicator changes required
new paint. A second publication of each unchanged state
skipped the root subtree with no new commit or registration. At zero
progress the plan omitted the fill and emitted eight paint requests.
Every other plan emitted nine.

Each device drew 71 paint quads with 17 rasterizations and 54 cache hits.
The badge uses a padded BGRA source with yellow and magenta quadrants
and an independently painted red or green indicator. Its 16 by 8 image
changes under the same handle on zero-based frames 4 and 6. Check the
quadrants and indicator exactly from retirement order.

Run the [decode queue](../../backends/skia/Sources/Renderer/render/ImageDecodeQueue.swift)
with one Windows worker per device. Normalize the padded rows and make
immutable raster pixels on the worker. The [window loop](../../collider/internal/fixture/testdata/windows/graphics/Launch.swift)
uses `MsgWaitForMultipleObjectsEx` with the worker event, the borrowed
Dispatch main queue event and Win32 input under one ten-second deadline
per slot. The [C adapter](../../collider/internal/fixture/testdata/windows/graphics/MainQueue.c)
uses private entry points from the pinned Dispatch release. On a queue
wake, drain one snapshot and check for input even if the queue wakes
again. The window thread owns the loop and never enters `dispatch_main()`.

Post a right-arrow key message to the DXGI window per available slot.
Check the window thread and client size. Start a Swift main-actor task
and verify the thread again after a timer suspension before updating
the panel. Keep the recorder and surface out of the task. After sixteen
updates post `WM_QUIT` from a final task, preserve exit code 37 in the
loop and require cancellation of that suspended task to resume on the
same thread. The fixture checks this code internally and exits with zero
on success.

Inject a redundant worker wake after frame 0. The
[output ledger](../../frameworks/rendering/Sources/FrameExecution/OutputPresentationLedger.swift)
must reject that wake without planning or submitting a frame. The render owner
drains the [image manager](../../backends/skia/Sources/Renderer/render/ImageResourceManager.swift)
and uploads with the device's panel recorder. Each upload must invalidate
only the consuming output. On frame 4, finish a retry before replacing
the source. Drain that stale success after replacement and require no
output change. Only generations 1, 3 and 4 became resident on each device.

In a separate queue, hold one job inside its decode operation and queue
a second. Cancel both. Require one cancellation per handle, pending
first, then running after release. Join the worker, check for no extra
completions and reject another submission. This exercises native worker
threads independently of the Swift actor scheduling probe.

Both configurations passed seven launch cases each. Three D3D12 panel
runs in that matrix and one extra run with Graphite copy timing checked
64 panel frames with zero pixel errors under the limits below. Each of
the eight device generations started with a fresh image manager.

The first combined image and indicator update preserved all 128 stale
image pixels outside the indicator's 16 by 8 damage. Require identical
image dependencies before preserving any of a prior backing. Frames 1,
3 and 7 then repainted just the indicator. Frame 4 repainted the entire
badge despite local damage. Frame 6 repainted only the badge after a
worker wake with no tree change, commit or new paint registration.
The first frame and both image replacements forced full output repair.
The five partial repairs covered 256 by 156, 256 by 128 or 240 by 156.

Each displaced handle stopped resolving while the previous slot retained
its image, source upload and accumulator snapshot. After the final fence,
evict the badge and clear its output revision before attaching the same
output ID on the next device. Both devices finished with empty registries.

The initial plan placed the fill's rounded corner at the reveal boundary.
At 48 columns this caused 22 pixel failures. For paint without an explicit
source sample, preserve the whole backing destination and its corner mask.
Clip the draw to the visible footprint used for occlusion and damage.
The [raster test](../../backends/skia/Tests/RendererTests/PaintDamageTests.swift)
reveals a central strip and checks every pixel, including a stripe
that would move if the image were squeezed into the clip.

The first zero-progress run exposed two errors. The fill remained
visible because a zero-width clip lowered to a clear. Preserve an empty
clip until explicitly cleared. The bar also kept the default palette
after attachment to a themed parent. Refresh inherited colors on
insertion. Both corrections removed 2,856 mismatches in that frame.

Derive expected geometry and color from retirement order independently of
the submitted values. Use pixel-center distance to each rounded boundary
with a one-pixel linear coverage ramp. Build CPU paragraphs separately
from literal strings and baseline positions, without reading Swift
commands or layout metrics. Require one line and no unresolved glyphs.
The reference shares the font and shaping engine, so this checks replay
and rasterization without independently validating shaping. Require exact
alpha everywhere and exact RGB for flat areas, white glyph interiors
and the original triangle and blend check. The initial exact comparison
found 861 differences on the first frame, all one RGB level on partially
covered glyphs. Allow one level only where CPU text changed the background
to a nonwhite color. The two selection states had 851 and 861 such pixels.
For the toggle's two paths, check partially covered pixels against the
known foreground and background at quarter coverage steps within 0.25
of the analytic ramp. Require each channel within one level of the same
blend. The maximum difference from the continuous ramp was 38 with
the switch off and 45 with it on. Keep solid interiors exact.

Graphite softened straight portions of rounded rectangles and the last
included column of a clipped fill. After inspecting the initial
differences, limit per-channel deviations to 32 within one pixel of a
rounded boundary inside its bounds and 16 on the last included column
away from those contours. These are fixture-specific diagnostic limits.
Keep the rest of the rail unchanged. Require exact RGB outside the fill
at its upper right corner. The earlier direct replay's one-level error
there disappeared with cached composition.

The first cached frame failed 386 pixels along the card outline. The
view had rounded its background and the layer applied the same mask a
second time. Filling the rectangular backing and applying the layer mask
once removed all 386 failures without increasing the contour limits.
The failed run also drained the cache to zero entries before teardown.

Both devices presented eight 384 by 224 frames each, covering 1,376,256
readback pixels in total. Each frame had 155 fully white text pixels. The
largest contour and clip deviations were 29 and 13. Both slots retired
at 48 per device, or 60 with the extra timestamp batch. Accept the staged
snapshot and acknowledge damage only after DXGI presentation and queue
signaling succeed. Swift kept two frames in flight, retaining each plan's
paint values and images even after a replacement removed the old
registration. The slot's fence and panel
pixel checks preceded its synchronous retirement callback. An older
retirement left newer work dirty. Frame 5 retired while frame 6 shared
its tree revision with a newer image. Only the last retirement per
device marked the tree presented. Swift verified release of the captured
state through a weak reference. Three text handles survived all sixteen
frames and both devices. Publisher invalidation
emptied the retained tree. No live paint entries or text handles remained.
The earlier aliased C++ control had 942 white pixels per frame. Its
glyph counts do not apply to shaped antialiased text.

The launcher compiles selected renderer sources directly. Its
`FrameResourceResolver` supplies unit-scale SDR paint. The Windows fixture
owns submission and supplies scripted inputs to the Win32 message loop.
Full RenderCore assembly, continuous window scheduling, encoded images,
effects, system font fallback, desktop input and native Windows remain open.

### Windows presentation through Nucleus Xwayland

Keep private Xvfb as the application readback control. Verify presentation
in the [KMS session harness](../architecture/nucleus-runtime-architecture.md#the-harness)
with [the same executable](../../collider/internal/fixture/testdata/windows/README.md#headless-nucleus-presentation).
The D3D12-only image had SHA-256
`2b8f2aadabb60c468da2ce366ba3ef92b5932d2b2a2321356cda99a597d6a65a`.
Both it and the combined image above ran their D3D12 path on the RTX 4090
with NVIDIA 620.73.04 and Proton Experimental 11.0 (20261209). Each
session used its own Xwayland display, disposable Proton prefix and
1024 by 768 vkms output at scale one.

The [offline fixture](../../collider/internal/fixture/testdata/windows/README.md#linux-to-windows-swift-experiment)
repeated both packages with Collider's cached Valve Experimental build
`27263902`. All fourteen private Xvfb launch cases passed with 48
error-free panel readbacks. The two headless sessions reproduced the
counts below with the same executable hashes. Steam supplies the initial
depot. Neither test path launches Steam or reads its live installation.

Relinking with the Collider Dispatch product and the Win32 main-actor
loop produced D3D12-only and combined images `c86ea9b0f5f1` and
`06f5167b85f7` (SHA-256 prefixes). All fourteen launch cases, 48 Xvfb
panel readbacks and both headless sessions passed. Each session used
the same executable bytes as its Xvfb control and reproduced the counts
below.

The first Xwayland capture showed why a successful Present and matching
readback alone cannot qualify visible output. The desktop bar covered
the triangle at the origin and its shadow darkened the badge. Create
the popup at (96, 96) and size its client area to 384 by 224 before the
panel batch. Locate it by its reported frame after motion settles.

All sixteen application readbacks passed per session. Hold the last
frame on each device after retirement. Compare its checked RGBA copy
with both BGRA captures, ignoring alpha and the four 10 by 10 squares
where the [window scene](../../desktop/compositor/Sources/CompositorWindowScene/WindowSceneAuthor.swift)
rounds the corners. The [session test](../../integration-tests/session/Tests/SessionIntegrationTests/WindowsPanelTests.swift)
checked 85,616 RGB pixels per capture. Both packages produced the same
counts.

| Device | Composited pixels differing | vkms writeback pixels differing | Peak writeback channel difference |
| --- | ---: | ---: | ---: |
| Initial | 0 | 10,966 | 1 |
| Replacement | 0 | 10,984 | 1 |

Require exact composition. The [final display pass](../../backends/skia/Sources/Renderer/render/FinalPass.swift)
dithers output. Allow one level per channel only for writeback and report
the differing count. Both sessions exited successfully and the harness
removed the virtual devices. This comparison covers the two held frames.
It leaves presentation timing, intermediate displayed frames, physical
scanout, Wine's direct Wayland path and native Windows unqualified.

### Windows producer fence teardown

The original per-size producer fences intermittently stalled during
destruction. The D3D12-only image
(`2ecd07442cdaf060686f40548d5bce0c7cffc4aa771ff3c09ddd8dbe374c8b43`)
first timed out after 48 verified frames across two devices and passed
on retry. Fresh private Proton prefixes reproduced the timeout twice
after eight frames and once after 40. Each was a boundary between
resource batches. Preserve the original timeout separately because it
had no stack capture.

All three reproductions showed the main thread in Wine's
`unregister_sem_poll` under `win32u_vkDestroySemaphore` and the
`signaller_worker` polling in NVIDIA driver 620.73.04. The 40-frame
[WineDbg trace](../../collider/internal/fixture/testdata/windows/README.md#diagnosing-a-stalled-d3d12-launch)
returned through `d3d12core` to `probe+0x744f`. The link map and
optimized instructions place that return immediately after releasing
the slot's producer fence, between the query heap and back buffer
releases. The slot had already checked the retirement value and pixels.
These stacks identify a wait during translated semaphore destruction.
They do not identify the cause of the wait or implicate the separate
Swift loader and fiber-local storage lock inversion.

Keep the two producer timelines independent of target size. Recreate
the size-dependent resources after retirement. Check both slots at
12, 24 and 36, then release each import and fence. The optional fourth
batch reaches 48. A replacement device starts at zero. This reduces
producer fence creations and imports from six to two per device for
the standard sequence.

The revised D3D12-only image
(`378fbad7d154b1a81d4b8a83dc46c800e18248b56b15dfe1bba0a43c81892452`)
passed 12 consecutive watched launches in fresh prefixes on the same
RTX 4090 and Proton Experimental build. All 576 frames matched across
24 device generations. All 48 producer fence releases completed.
The paired timestamp check separately reached 48 on both slots of
both devices. This leaves the underlying Wine wait open. On recurrence
check the release markers and both stacks before changing retirement.
The following timing results used the earlier per-size lifetime.

### Windows copy diagnostic

For [rendering and presentation](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation),
distinguish the producer handoff from the final copy and display release.
The first producer queue timestamp follows the triangle. The next follows
the wait on the overlay fence. The final two follow the readback copy
and the back buffer copy with transitions. The handoff includes host
submission, scheduling and overlay work. Present and CPU validation are
outside these intervals. Neither fence completion nor a successful
Present supplies a display timestamp.

The original diagnostic reopened the exported fence for each access.
It ran on the shared RTX 4090, driver 620.73.04,
Proton Experimental 11.0 (20261209), private Xvfb, CPUs 0–31 and nice
15 without a concurrent build or performance lease. For each generation,
resize the target to 1920 by 1080, keep the fixed 73 by 41 viewport
and verify eight RGBA frames. Each copy covers 8,294,400 logical bytes.
Exclude each slot's first use. The table gives producer timestamps as
intervals in microseconds, in frame order. All frames completed. No
deadline was imposed. With six samples per row nearest-rank p95 and p99
both select the maximum. Tail estimates and performance budgets remain open.

| Overlay | Interval | Six observations (µs) | Median | Maximum |
| --- | --- | --- | ---: | ---: |
| Graphite | Handoff | 1459.136, 1270.784, 1282.048, 2821.952, 1869.856, 1472.320 | 1465.728 | 2821.952 |
| Graphite | Readback | 317.600, 320.864, 317.696, 370.208, 318.912, 331.840 | 319.888 | 370.208 |
| Graphite | Back buffer | 19.328, 19.104, 19.360, 19.264, 20.000, 19.264 | 19.296 | 20.000 |
| Replacement Graphite | Handoff | 2006.208, 1383.232, 1435.488, 1341.440, 1362.816, 2941.952 | 1409.360 | 2941.952 |
| Replacement Graphite | Readback | 320.384, 318.848, 319.904, 325.536, 319.232, 576.160 | 320.144 | 576.160 |
| Replacement Graphite | Back buffer | 19.488, 18.848, 19.968, 18.944, 19.712, 22.112 | 19.600 | 22.112 |
| Direct | Handoff | 307.968, 306.176, 438.272, 362.496, 358.368, 365.152 | 360.432 | 438.272 |
| Direct | Readback | 369.280, 371.872, 333.568, 627.360, 322.880, 320.928 | 351.424 | 627.360 |
| Direct | Back buffer | 17.792, 19.360, 17.664, 19.808, 18.112, 19.040 | 18.576 | 19.808 |

### Windows fence handoff diagnostic

Repeat the copy diagnostic with host timestamps around both submissions
and the overlay. Defer logging until retirement. Keep the draw, readback,
present, two warmup frames and six measured frames per device unchanged.
The [pinned queue](https://dawn.googlesource.com/dawn/+/afdeef949122882257993ac2d154b64095949386/src/dawn/native/d3d12/QueueD3D12.cpp)
retains a shared fence. Retain the returned WebGPU object and the opened
D3D12 fence together for one device generation. Reopen on identity change.
Never key on the borrowed handle alone. Each slot keeps both owners
through retirement and waits on the value from its own access. The trial
opened one return fence per device across all sizes and both slots.

The host handoff starts after enqueuing the producer signal and ends
before copy submission. Opening or retaining is a subinterval. The
queue handoff uses the two producer timestamps around the exchange.
These clocks overlap. Do not add their intervals.

| Trial | Interval | Six observations (µs) | Median | Maximum |
| --- | --- | --- | ---: | ---: |
| Reopen, first | Open or retain | 1038.400, 1184.300, 1036.300, 1027.200, 989.800, 1403.900 | 1037.350 | 1403.900 |
| Reopen, first | Host handoff | 1436.000, 1388.400, 1270.700, 1243.300, 1218.500, 2032.000 | 1329.550 | 2032.000 |
| Reopen, first | Queue handoff | 1544.960, 1383.584, 1333.344, 1299.200, 1288.192, 2080.416 | 1358.464 | 2080.416 |
| Reuse, first | Open or retain | 0.200, 0.100, 0.100, 0.100, 0.100, 0.100 | 0.100 | 0.200 |
| Reuse, first | Host handoff | 275.700, 100.900, 91.600, 85.000, 79.200, 264.300 | 96.250 | 275.700 |
| Reuse, first | Queue handoff | 494.592, 322.560, 364.000, 415.904, 300.128, 625.728 | 389.952 | 625.728 |
| Reopen, replacement | Open or retain | 1418.400, 1078.500, 1076.200, 1052.000, 1208.800, 1061.900 | 1077.350 | 1418.400 |
| Reopen, replacement | Host handoff | 1810.400, 1369.100, 1386.100, 1282.400, 1406.600, 1305.400 | 1377.600 | 1810.400 |
| Reopen, replacement | Queue handoff | 1885.184, 1452.032, 1353.856, 1318.560, 1479.776, 1387.520 | 1419.776 | 1885.184 |
| Reuse, replacement | Open or retain | 0.200, 0.100, 0.100, 0.100, 0.100, 0.100 | 0.100 | 0.200 |
| Reuse, replacement | Host handoff | 414.400, 178.900, 109.900, 102.000, 96.300, 86.600 | 105.950 | 414.400 |
| Reuse, replacement | Queue handoff | 1723.968, 639.776, 402.432, 447.456, 501.536, 531.968 | 516.752 | 1723.968 |
| Direct control | Host handoff | 1.100, 1.200, 1.200, 0.900, 1.200, 1.200 | 1.200 | 1.200 |
| Direct control | Queue handoff | 291.808, 439.296, 301.728, 366.336, 296.960, 411.456 | 334.032 | 439.296 |

On the first device, the median host time to queue the wait itself was
1.0 µs with reopening. Opening the handle took 1,037.35 µs. With reuse,
the median recording, insertion and submission intervals were 32.15,
15.30 and 44.70 µs. The replacement device still had a 1,723.968 µs
queue handoff. All frames passed. The same small-sample limits apply
as in the copy diagnostic. One sequential translated run gives no native
speed guarantee or migration budget. The direct control replays a clear
while Graphite records a clipped blend. Trace queue occupancy separately
before attributing the remaining delay.

### Windows Graphite command buffer timing

Use the [paired trace](../../collider/internal/fixture/testdata/windows/README.md#d3d12-desktop-experiment)
with fence reuse. Graphite requests elapsed time for each overlay recording.
The pinned [Dawn command buffer](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/dawn/DawnCommandBuffer.cpp)
writes two timestamps before resolving them. Resolution and transfer can
extend the producer handoff beyond the measured commands. The elapsed
interval includes any stalls between the two timestamps. It gives no
absolute position on the producer timeline.

One paired run used the copy diagnostic conditions with Chrome running.
Both generations passed pixel checks on all eight frames. The rows align
by submission order for frames 3 through 8, in microseconds.

| Device | Interval | Six observations (µs) | Median |
| --- | --- | --- | ---: |
| First | Host handoff | 394.900, 126.500, 107.500, 97.300, 91.300, 88.600 | 102.400 |
| First | Graphite commands | 7.040, 6.016, 5.888, 4.992, 5.536, 5.088 | 5.712 |
| First | Producer handoff | 608.128, 344.832, 434.176, 294.464, 338.464, 477.088 | 389.504 |
| Replacement | Host handoff | 317.300, 126.700, 98.800, 229.800, 111.300, 111.000 | 119.000 |
| Replacement | Graphite commands | 8.000, 6.016, 5.120, 4.928, 6.464, 6.144 | 6.080 |
| Replacement | Producer handoff | 976.960, 372.736, 397.248, 568.320, 353.056, 354.304 | 384.992 |

Both handoffs peaked on frame 3 of each generation. The host spent
284.0 and 254.3 µs respectively in the submission interval. On replacement
frame 5, readback reached 834.176 µs after a 397.248 µs handoff. Track
readback separately. The small overlay commands cannot explain these
handoff peaks. The earlier 1,723.968 µs event had no Graphite timestamps.
Keep shared texture ownership and retirement unchanged. Distinguishing
translation overhead, fence delivery and scheduling requires correlated
queue and host events. Subtracting the three durations cannot isolate them.

## Controlled comparison

Use the [frame inspector](render-benchmarking.md#frame-inspector)
to locate a first late stage on the current path. In the
[4K control](render-benchmarking.md#resident-images-fresh-uploads-and-capture-at-4k)
require zero transfer batches for a resident image and one 33,177,600
byte batch for a fresh full XRGB attachment. Verify all four cases
including the capture copy. Retire timestamp queries with their existing
Vulkan command slot. An unavailable timestamp must never force a wait.
Count a capture copy separately from the output conversion. Compare
matched changed rows before attributing any difference to bandwidth.

For the cold pipeline use the first shader response with the same
center color as the solid draw two clicks earlier. Inspect both
runtime-effect compilation and the pipeline cache lookup or compile
inside Graphite recording. A slow callback and a retained displayed
buffer are independent controls. Keep intentionally late acquire,
GPU saturation, expensive raster production and redundant conversion
open until their separate traces isolate the first delayed dependency.
Do not infer these causes from the fence residual.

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

### Window transitions and resource churn

Does the encoder improve the first visible response and keep motion
smooth while resources turn over? Establish the current Graphite baseline
before moving render ownership. Repeat after the owner moves, with
Graphite on the execution graph, with the candidate encoder on that
same graph and on the integrated path. Keep the workload and resource
identities comparable across stages. Apply the [controlled comparison](#controlled-comparison)
at each change. The short [texture lifetime runs](#window-texture-lifetime-during-clock-changes)
identify costs to trace. They establish no acceptance allowances.

Use the [physical window transition control](render-benchmarking.md#physical-window-transition-control)
for open, disconnect, client-driven resize and replacement timing.
Keep its output watch identical across comparisons. The virtual resize
check caught a 960×600 buffer displayed only within the former 480×300
extent. Import precedes the xdg window callback, so texture sampling
uses the committed surface size, including client margins. Keep window
geometry separate. Complete the matched visual checks, remaining
workloads and independent pairs before freezing this baseline.

Use the physical output driven by the GPU under test. Record mode,
render and scanout devices, driver, clock policy and background load.
Start with the [4K 120 Hz fixture](#window-texture-lifetime-during-clock-changes)
where available. Keep a resident
background visible to require composition. Match source pixels, damage,
animation curves, sample times, target history and in-flight depth.
Keep automatic clocks and the same driver settings across encoders.
Run after eight seconds of idle and separately with Shift 250 ms before
the action. Verify actual clock state before grouping samples. Separate
first use of a pipeline from a repeat after clocks fall.

| Workload | Hold fixed and vary one factor at a time |
| --- | --- |
| Resident motion | Animate translation, scale and opacity of an already visible 480×300 window. Keep its buffer unchanged. Check the sampled bounds and stacking at each reference time. |
| Open and close | Map a fresh window of that size, let the fade settle, then disconnect after a separate idle interval. Include the departing snapshot through its last visible sample. |
| Resize | Replay the same bounds as the scale control with new matching buffers. Alternate 480×300 and 960×600, then replay a fixed interactive size sequence. Check clipped edges, chrome and exposed background. |
| Turnover | Repeat the same geometry with fresh surface generations and overlapping old readers. Hold a capture through replacement, then release it. Drive the declared storage limit, exercise eviction and drain to idle. Check for stale pixels, early reuse and leaked storage. |

Time setup, first buffer commit, motion request, disconnect and resize
request separately.
For each action identify the first two flips showing its effect and the
final settled frame. Join surface generation and commit order to scene
revision, output generation, submission, readiness and flip. A departure
can have no new client feedback. Use the retained scene contribution
and a matched pixel run to verify the displayed change. Count skipped,
superseded and missing responses. Report first and second response
latency, readiness misses, longest interval and gaps over 1.5 refreshes
on fixed outputs both in the first 300 ms from the first flip and over
the whole animation. Follow cleanup through the next idle interval.

Trace physical allocation, binding, reuse, last reader and writer,
retirement eligibility and actual destruction by resource generation.
Separate client storage from Skia scratch and native intermediates.
Report peak live, retired and idle bytes, time held after eligibility
and the frame each blocking call delayed. Correlate service request
and reply with thread state, submission and GPU timestamps. A reply
cannot date the first speedup. Avoid double counting blocked time inside
an allocator or submit call. Leave unresolved driver time unattributed.

Apply the [acceptance and reporting rules](render-benchmarking.md#acceptance-and-reporting)
separately to supported load and injected stalls. Require a gain beyond
the frozen noise allowance on the declared metric
with first and second response, cadence, memory and correctness inside
their limits. Reject a gain that [moves a stall to the next frame](#animation-demand-after-submission)
or [delays cleanup into later motion](#delayed-release-of-completed-client-textures)
outside those limits. Credit ownership, reuse and pass changes to the
stage that introduced them. A stall shared by both encoders gives no
reason to switch.

#### Automatic clocks during resize and replacement

Use the [physical resize and turnover fixture](render-benchmarking.md#physical-window-transition-control)
with automatic clocks. Measure actual clock residency and retain the
Shift lead as a control.
Keep clock policy constant within each renderer comparison.

December 20 at 023843 UTC repeated the 022256 workload on the same
RTX 4090 driving fixed 3840×2160 at 120 Hz, native scanout, driver
620.73.04. The two seconds before every trigger sampled 210/405 MHz
graphics/memory and zero GPU and decoder use at 250 ms intervals.
No lease requests or service changes appeared. All 89 flips and ready
margins matched the watch with GPU timestamps and dispatch coverage.
All 22 client feedback timestamps matched. Perf skipped nine samples
with no reported trace loss.

Times are ms from action start. Each row is one observation. Count
intervals over 12.5 ms after the first flip.

| Action | First | Second | Last | Late ready / frames | Long intervals |
| --- | ---: | ---: | ---: | ---: | ---: |
| Grow | 23.83 | — | 23.83 | 1/1 | 0 |
| Shrink | 23.05 | — | 23.05 | 1/1 | 0 |
| Sweep | 23.65 | 48.65 | 198.86 | 8/8 | 7 |
| Replace | 31.00 | 56.00 | 530.99 | 14/35 | 13 |
| Shift then grow | 23.90 | — | 23.90 | 1/1 | 0 |
| Shift then shrink | 24.55 | — | 24.55 | 1/1 | 0 |
| Shift then sweep | 24.39 | 49.72 | 216.19 | 8/8 | 7 |
| Shift then replace | 30.37 | 55.36 | 530.35 | 15/34 | 14 |

The longest unkeyed sweep interval fell from 66.65 to 25.57 ms,
yet the sweep still took about 199 ms. Neither sweep showed a
service or monitor wake from uninterruptible sleep. All 16 updates
took 14.13–15.62 ms on the GPU against an 8.33 ms period. No elevated
memory clock was sampled in the eight seconds after either sweep.

Only the replacement animations reached sustained fast execution.
The first on-time flips came at 364.32 and 380.35 ms (frames 15
and 16), then GPU work stayed within 0.43–0.55 ms. Both runs sampled
2535/10501 MHz. Samples cannot date the clock transition precisely.
The faster first replacement versus 57.16 ms under a cold lease came
with only 35 flips versus 59. Keep the shipped
[clock policy](../architecture/nucleus-runtime-architecture.md#gpu-clocks). These observations establish neither a driver threshold nor
an energy advantage.

Isolate output conversion first. Each sweep repair covered
402,480–846,720 of 8,294,400 pixels. The [frame driver](../../backends/skia/Sources/Renderer/render/FrameDriver.swift)
limits accumulator repair, then the [final pass](../../backends/skia/Sources/Renderer/render/FinalPass.swift)
shades the entire scanout target. Measure that pass separately on
the GPU before attributing the cold cost to it. Any partial conversion
must repair each rotating target since its own last valid contents
and preserve color, dithering, cursor and capture correctness.

#### Full-output copy without the color shader

The December 20 runs at 025511 and 025614 UTC repeated only the sweep
and replacement above without Shift, one physical session per draw.
Keep the same installed shell, FP16 accumulator, damage, AB30 scanout,
automatic clocks and NVIDIA plane bypass. For the second diagnostic
only, replace the final shader draw in the frame driver with
`FramePlanRenderer.present` of the same input over the entire target.
This skips conversion and dithering. The plan still reports conversion.
The diagnostic cannot certify colors or measure actual plane conversion.

| Sweep | GPU ms range | Median GPU ms | First / last flip ms | Late ready | Long intervals |
| --- | ---: | ---: | ---: | ---: | ---: |
| Shader | 14.23–15.57 | 14.47 | 23.69 / 199.22 | 8/8 | 7/7 |
| Copy | 12.96–17.00 | 14.03 | 16.63 / 197.41 | 8/8 | 7/7 |

Both traces matched all flips and margins (47 and 54 with replacement),
16 operations per resize, the same repair areas and no lease requests.
Perf skipped 13 and 23 samples with no reported trace loss. Pre-trigger
samples showed 210/405 MHz, at most 1% GPU and zero decoder activity.
The second run had substantial concurrent Git and Wine CPU activity.
Its first replacement included a 110 ms reactor wait. Discard the
replacement comparison and draw no conclusion about the shader's
isolated duration from the difference in medians. Even the fastest
copy-path frame exceeded the 8.33 ms budget.

#### Rotating scanout image repair

The December 20 render-node diagnostic on the RTX 4090 compared the
same final shader on three rotating 128 × 96 AB30 GBM images and a
fourth full-draw reference. Replay slots 0, 1, 2, 0, 2, 1, 0, 2, 1, 0,
1, 2, 0. Grow a window over a gradient, move a synthetic cursor and
remove it at frame 10. Switch to 3500 K at frame 7, counting from zero.
Draw each slot in full on first use and on its first use after the
color change. Otherwise clip in output coordinates to the window growth
and cursor changes since that slot's last draw.

Start fresh images in Vulkan's undefined layout. Submit each draw
with a transition to general, wait for completion and rewrap the image
in general on reuse. Replay each prefix ending at frames 3 through 12
separately so readback never changes the layout of an image needed later.
All ten RGBA8 readbacks matched the full draw byte for byte. Seven
partial draws covered 581–1,239 of 12,288 pixels each. Restricting
repair to the latest frame's changes left 835–3,140 differing bytes
on every partial draw. All three full repairs still matched.

The [render-node regression](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ScanoutBufferTests.swift)
compares a rewrapped XRGB8888 image with a full draw after intervening
changes. The [history tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FinalPassTests.swift)
check skipped slots, abandoned recordings, pipeline changes and full
invalidation. Keep ten-bit equality and same-device KMS pixel validation
open. Virtual KMS writeback exercises the copy into a display without a
GPU.

#### Physical resize with per-image repair

The December 20 run at 032353 UTC repeated the 025511 shader workload with
[per-image repair](../../frameworks/rendering/Sources/FrameExecution/FinalPassHistory.swift).
It used the same lease-free diagnostic, fixed 4K 120 Hz output, RTX 4090,
620.73.04 driver, native AB30 scanout and shader conversion. Within
each dispatch compare `swift.nucleus.renderer.final_pass_pixels` with
`swift.renderer.frame.damage_pixels`. The former counts the final draw's
area, including older damage on that image. It does not measure traffic.

| Eight resizes | Full draw | Per-image repair |
| --- | ---: | ---: |
| Fraction of output drawn, mean | 100% | 20.0% |
| GPU ms, median | 14.47 | 11.26 |
| First / last flip ms | 23.69 / 199.22 | 23.16 / 198.15 |
| Late frames | 8/8 | 8/8 |
| Intervals over 12.5 ms | 7/7 | 7/7 |

The first draw covered all 8,294,400 pixels and took 15.56 ms on the
GPU. The next seven covered 532,560–846,720 pixels and took 11.02–11.50 ms.
All eight had 16 operations. All 54 flips and ready margins including
replacement matched the watch. The trace recorded zero clock requests,
eight skipped perf samples and no reported trace loss. The service log
showed no floor changes. Both pre-trigger windows sampled 210/405 MHz
and zero decoder use. GPU use sampled zero before resize and reached
19% once before replacement. Codex, the sampler and a terminal remained
active. Treat these separate runs as diagnostics. Even the fastest
repaired frame missed the 8.33 ms budget.

#### Physical resize with a shared accumulator image

The December 20 run at 033429 UTC repeated the 032353 workload with
the same automatic clocks, physical output and conversion. The
[frame driver](../../backends/skia/Sources/Renderer/render/FrameDriver.swift)
sampled the finished accumulator directly. The
[render-node test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/CompositionSurfaceTests.swift)
queued three successive colors without waiting between submissions and
verified their separate results and a copy saved before all three.

| Eight resizes | Snapshot | Shared image |
| --- | ---: | ---: |
| GPU ms, median | 11.26 | 6.44 |
| GPU ms, first draw | 15.56 | 8.25 |
| GPU ms, seven partial draws | 11.02–11.50 | 5.92–7.55 |
| First / last flip ms | 23.16 / 198.15 | 15.30 / 131.96 |
| Late frames | 8/8 | 4/8 |
| Intervals over 12.5 ms | 7/7 | 7/7 |

Each resize matched its previous damage, final draw area and 16 operations.
All 40 flips and ready margins including replacement matched the watch.
The trace recorded zero clock requests, 12 skipped perf samples and no
reported trace loss. No service floor changes appeared. Both preceding
two-second windows sampled 210/405 MHz, 1% GPU use and no decoder use.
Git and Wine were active through both actions. These separate runs do
not isolate the duration of a copy or measure memory traffic directly.

For resizes two through eight, the client started its commit 0.63–1.70 ms
after the preceding flip. Composition began 8.34–8.40 ms after that flip.
The compositor observed those commits within 0.07 ms of the client send.
Application followed receipt by 0.55–6.45 ms. Each accepted frame scheduled
its latch one refresh after the prior flip and targeted the second refresh.
Actual latches followed schedule by 3–65 µs. GPU execution alone fits a
whole refresh in this sweep.

The replacement animation still missed 31 of 32
ready deadlines with median GPU time 10.76 ms. Memory clock samples
stayed at 405 MHz through replacement.

##### Why the second refresh was selected

In the 033429 trace, match each submission to its preceding flip on the
same output generation. Compare the redraw request with the prior flip
plus 8.333 ms. The [clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
recorded admission costs of 8.02–11.11 ms for submissions 119–125.
The fixed-grid cap limited every selection lead to 7.333 ms, leaving
1 ms after the flip to request the next refresh. The first post-idle
frame cost 11.11 ms from scheduled latch to readiness. Even the cheapest
later estimate exceeded the cap.

| Submission | Request after flip ms | Time left ms | GPU ms | Latch to ready ms |
| --- | ---: | ---: | ---: | ---: |
| 119 | 2.12 | 6.21 | 6.42 | 7.99 |
| 120 | 5.27 | 3.07 | 6.24 | 7.90 |
| 121 | 8.24 | 0.09 | 6.46 | 8.35 |
| 122 | 1.53 | 6.81 | 7.55 | 9.16 |
| 123 | 1.62 | 6.71 | 7.23 | 8.71 |
| 124 | 4.21 | 4.12 | 5.92 | 7.21 |
| 125 | 4.28 | 4.05 | 5.95 | 7.57 |

At the observed durations, starting immediately at each request would
still miss the earlier refresh by 1.78–8.26 ms. Keep admission unchanged.
The [shared-memory read](../../desktop/compositor/Sources/CompositorWaylandRuntime/WlSurface.swift)
starts at commit. Application requires a completed CPU snapshot. GPU
upload starts later, inside frame recording. The seven transfer batches
took 0.18–0.77 ms on the GPU. Do not add overlapping times or treat
application as the instant a texture became sampleable.

For submissions 120, 121, 124 and 125, receipt to application took
3.52–6.45 ms. Within those windows the compositor main thread ran for
3.06–5.46 ms and the shared-memory worker for 0.30–0.96 ms. Resolve
the main thread's perf samples against the matching compositor build
ID. Thirteen of sixteen samples across those four windows included both
[snapshot recycling](../../bindings/wayland/Sources/WaylandServer/WaylandShmSnapshot.swift)
and [Vulkan staging destruction](../../backends/vulkan/Sources/RendererVulkan/ClientTransfers.swift).
NVIDIA DMA unmap appeared in each window. Samples identify a path,
not the exact duration of each free.

##### Reusing staging across window sizes

The December 20 run at 034728 UTC repeated the 033429 sweep and
replacement with [bounded staging reuse](../desktop/wayland/swift-wayland-architecture.md#shm-snapshot-ownership).
Use the same physical RTX 4090, driver 620.73.04, fixed 4K 120 Hz native
AB30 output, shader and automatic clocks. The trace matched all 40
flips and ready margins. It reported no lease requests or data loss
and skipped 12 perf samples. The service log showed no floor changes.
Pre-trigger samples showed 210/405 MHz and zero decoder use. GPU use
reached 24% before resize and 22% before replacement versus 1% in the
earlier run. Git and Wine were active. Do not attribute the change in
total time to the cache.

Match the Wayland snapshot allocation and eviction slices and the
reused byte counter to the surface commit and application. All four
growth steps allocated. Eviction took 2.69 and 2.59 ms on the last two.
All four shrink steps reused storage with no eviction.

| Width on shrink | Image bytes | Charged bytes | Commit receipt to application ms, exact fit | With reuse |
| ---: | ---: | ---: | ---: | ---: |
| 840 | 1,764,000 | 1,764,000 | 0.55 | 0.57 |
| 720 | 1,296,000 | 1,296,000 | 0.80 | 0.77 |
| 600 | 900,000 | 1,764,000 | 3.52 | 0.35 |
| 480 | 576,000 | 1,296,000 | 3.56 | 0.24 |

The final redraw request arrived 0.88 ms after the preceding flip,
inside the cutoff. It targeted the first refresh but missed readiness
by 0.80 ms. The sweep took 141.14 ms with 6/8 late versus 131.96 ms
with 4/8 late. Median GPU time rose from 6.44 to 7.17 ms. Replacement
again missed 31/32. Its longest completion drain took 19.81 ms versus
19.26 ms previously. Resolve samples against each run's executable.
Main-thread samples in staging destruction fell from 13 to 6 in the
sweep, from 19 to 18 in replacement and stayed at 5 after its final flip.
Disconnect still destroys the old connection's slots during replacement.
These counts cannot establish equal teardown cost.

##### Upload timing and backdrop copies

Match `swift.renderer.transfer.enqueued_bytes` to the upload batch by
size within each resize. Registration preceded latch by 1.26–7.09 ms
on the first seven frames and 0.045 ms on the last. GPU transfers took
0.19–0.77 ms. The [upload queue](../../backends/skia/Sources/Renderer/render/RenderCoreClientResources.swift)
coalesces pending uploads. Earlier submission could overlap some transfers
with the wait but cannot recover the entire gap. A trial must preserve
coalescing, last-reader retirement and the committed texture on failure.

The [accumulator](../../backends/skia/Sources/Renderer/render/CompositionSurface.swift)
recorded two `renderer.backdrop_snapshot` slices per resize and 95 across
32 replacement frames. Each requested an independent full-image copy.
At 3840 × 2160 in RGBA16F the two requests cover 126.56 MiB of source
pixels per resize. Slice duration measures CPU recording only.

##### Regional backdrop copies

Compare [regional sampling](../../backends/skia/Sources/Renderer/render/Backdrop.swift)
against a full copy byte for byte. The headless and RTX 4090
[backdrop tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/BackdropTests.swift)
cover the 28/29/28-row sequence with overlapping effects, a damage clip,
output edges and cold and primed scratch. Compute the far edges in output
coordinates before translating. Recomputing the height in local coordinates
changed one pixel by one RGB level in the third headless frame. The corrected
draw matched both references. The 4K capture and accumulator ordering
checks passed.

The December 20 run at 041013 UTC repeated the 034728 physical test with
the same output, shader, automatic clocks and staging reuse. All 65 flips
and ready margins matched. The trace reported no data loss or clock
requests and skipped 10 perf samples. The service logged no floor changes.
Samples every 250 ms showed 210/405 MHz around both actions, zero decoder
use and 1% GPU use before each trigger. GPU use reached 24% during
replacement. Background GPU use was lower before both triggers than in
the earlier run. The timing comparison is directional.

| Action and copy | Median GPU ms | First flip ms | Last flip ms | Late frames | Intervals over 12.5 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Resize, full | 7.17 | 16.06 | 141.14 | 6/8 | 6/7 |
| Resize, regional | 0.72 | 7.42 | 73.98 | 1/8 | 1/7 |
| Replacement, full | 10.80 | 23.69 | 540.35 | 31/32 | 30/31 |
| Replacement, regional | 0.65 | 8.16 | 491.21 | 1/57 | 1/56 |

Sum `swift.renderer.backdrop_copy_pixels` from trigger through last flip.
The counter covers explicit copies only. A shared view emits no sample.
The 16 resize requests covered 1,021,440 pixels, averaging 0.97 MiB per
frame, down 99.2%. Final-pass coverage averaged 20% in both sweeps.
Replacement requested 7,614,881 pixels across 170 copies. Its animation
produced more frames, so compare cadence and per-frame work separately.
These counts measure requested pixels, excluding internal GPU traffic.

The final resize
waited 16.05 ms from request to latch, including 9.67 ms in
`runtime.ioring_wait`, then used 0.61 ms of GPU time. The first replacement
frame missed readiness by 1.03 ms. The separate 25.36 ms flip interval
ended at submission 133, which waited 24.20 ms before latch including
a 20.08 ms ring wait.

##### Reactor resume after idle

Separate waiting for a completion from resuming its consumer. Match the
[reactor](../../platforms/linux/system/Sources/LinuxReactor/LinuxHostReactor.swift)
signal to the returning loop turn with
`swift.runtime.loop.main_actor_resume_ns`. This measures signal to actor
resume only when the waiter suspended. Compare scheduled start to latch
and the kernel flip timestamp to the matching `desktop.flip` event.
In the 041013 trace the late resize latched 7.33 ms after schedule,
including 7.26 ms from signal to resume. The replacement flip preceding
submission 133 took 12.85 ms to reach the compositor, including 12.63 ms
to resume. The main thread slept through most of both delays.

At 041552 UTC on December 20 the same physical RTX 4090 test ran with
the wait helper isolated to the main actor. This lets the continuation
return directly to its owner. Both runs used native AB30 at fixed 4K
120 Hz, the shader, automatic clocks and no lease. Samples before each
trigger showed 210/405 MHz, 0–1% GPU use and zero decoder use. The service
logged no floor changes. All 65 flips and ready margins matched with no
lease requests or data loss reported. Perf skipped 11 samples.

| Action | Suspended resumes | Median µs | Maximum µs | Late frames | Intervals over 12.5 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Resize, previous | 32 | 7.72 | 7,264 | 1/8 | 1/7 |
| Resize, main actor | 31 | 8.99 | 70 | 1/8 | 1/7 |
| Replacement, previous | 60 | 9.42 | 12,628 | 1/57 | 1/56 |
| Replacement, main actor | 62 | 10.43 | 32 | 2/57 | 1/56 |

The two extreme resume delays did not recur. One comparison cannot
establish their frequency. Median GPU times stayed near 0.72 and 0.65 ms.
The first resize missed readiness by 1.76 ms. The separate 16.30 ms
interval ended at submission 120. Its request arrived 10.99 ms after
the previous flip, after 8.79 ms in `Wayland snapshot eviction` with
samples in staging destruction and kernel unmapping. Latch followed
the request by 0.04 ms.

The first two replacement frames missed readiness by 1.37 and 1.59 ms.
The second latched 3.18 ms late after a 4.07 ms completion drain.
Samples placed [staging destruction](../../backends/vulkan/Sources/RendererVulkan/ClientTransfers.swift)
under [snapshot cache disconnect](../../bindings/wayland/Sources/WaylandServer/WaylandShmSnapshot.swift).

The long delays did recur. In the 062742 UTC [transition run](render-benchmarking.md#physical-window-transition-control)
the kernel woke the main thread on time for two flips and one timer. The
main thread posted the completion within 5 µs and slept. The compositor
resumed about 8 ms later, and each delay cost a refresh. The event passed
through three dispatch worker threads before it returned to the main
thread. In each case the last worker stayed on a processor for about
8 ms. Perf took one sample there, at the switch, where other threads
that ran as long took six or seven. The processor was assigned but barely
executing. All three were efficiency cores.

The [main run loop](../../platforms/linux/system/Sources/LinuxReactor/LinuxMainRunLoop.swift)
now waits on the ring's completion descriptor itself, so a completion
crosses no worker thread. The 065556 and 065754 UTC runs repeated the
transitions and the commit sweep on the same output. Measure from the
first time an interrupt or the display driver's thread wakes the main
thread during `runtime.ioring_wait` to the end of that slice.

| Trace (UTC) | Handoff | Kernel wakes | Median µs | Over 1 ms | Over 4 ms | Maximum ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 051917, commit sweep | workers | 2,100 | 24.0 | 4 | 2 | 4.18 |
| 062742, transitions | workers | 1,137 | 22.3 | 5 | 4 | 8.18 |
| 062952, commit sweep | workers | 11,760 | 22.2 | 10 | 4 | 7.75 |
| 065556, transitions | main thread | 903 | 17.3 | 0 | 0 | 0.21 |
| 065754, commit sweep | main thread | 11,591 | 15.7 | 1 | 0 | 1.26 |

The other compositor threads ran 3,785 times during the transitions
instead of 8,401, and 65,133 times during the sweep instead of 175,761.
Compositor processor time fell from 1.90 to 1.87 s and from 18.6 to
18.1 s. No transition interval exceeded 12.5 ms.

The processor stall itself remains and its cause is unknown. Threads of
an unrelated application stall the same way in every trace. The main
thread did not stall in any of the four traces checked. If a later trace
shows it there, look at the processor and its interrupts before the
reactor.

**Decision.** A thread that owns a deadline waits for its own events, with
no dispatch source between. The [display's thread](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
sleeps on the DRM device itself.

##### Staging destruction at output idle

The December 20 runs at 042531 and 043048 UTC repeated the physical
041552 test on the RTX 4090 with fixed 4K 120 Hz native AB30, shader
conversion and automatic clocks. Both matched all 67 flips and ready
margins. Neither trace reported data loss or lease requests. Perf
skipped 12 and 11 samples respectively. The service logged no floor
changes. Before each action the GPU sampled at 210/405 MHz with zero
decoder use and 1% GPU use in the first run and 0% in the second.

| Cleanup | Resize last flip ms | Resize intervals over 12.5 ms | Replacement first flip ms | Replacement intervals over 12.5 ms |
| --- | ---: | ---: | ---: | ---: |
| On actor, 041552 | 82.91 | 1/7 | 8.52 | 1/56 |
| Immediate worker, 042531 | 83.12 | 2/7 | 8.27 | 1/58 |
| Worker at output idle, 043048 | 65.89 | 0/7 | 16.30 | 0/58 |

Match `Wayland staging destruction` on the worker to main-thread upload
and completion slices. Immediate dispatch moved the destruction off the
actor but overlapped a 12.17 ms worker release with an 11.00 ms upload.
During replacement a 19.71 ms completion drain included the last release
of a disconnected surface's current buffer. Both main-thread stacks
showed lock waits. The trace does not identify the lock owner.

The idle-only policy these runs measured, which [freeing between frames](../desktop/wayland/swift-wayland-architecture.md#returning-memory)
replaced, included late returns after disconnect. The two main-thread resize
evictions took about 1 µs each. Worker destruction began 26.62 and
67.69 ms after the trigger. An idle gap can occur within a sweep and
new work can overlap destruction. Replacement cleanup began 0.26 ms
after its final flip. No synchronous drain occurred during either action.
Use the [cache tests](../../bindings/wayland/Tests/WaylandServerTests/WaylandShmReuseTests.swift)
to check capacity accounting through completion, pressure and shutdown.

Only the first frame of each action missed readiness, by 1.42 and
0.75 ms. First flips took 8.46 and 16.30 ms. Each first latch followed
its scheduled time by under 0.03 ms, after a request-to-schedule delay
of 1.44 and 6.16 ms respectively. One run per policy cannot establish
a reliable timing gain.

##### First frame wake after idle

Keep the [clock's](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
historical admission cutoff. For ready work on a phased fixed output
after more than one second without a flip, allow the full selected
refresh interval when the last frame reported readiness. In the
043048 run this could recover 1.44 ms at resize and 1.71 ms at
replacement. The other 4.45 ms at replacement came before the start
of the chosen interval. Timer-only frames, capture pacing and VRR keep
their existing rules.

Replay the first resize and replacement frames of 041013, 041552,
042531 and 043048 UTC. Hold the target and scheduled-to-ready cost
fixed. Set the start to the later of request and target minus
8,333,333 ns. Three of six negative margins become positive. The
other three already started on request. This estimates available time
without predicting a change in GPU execution or actual flip time.

The December 20 run at 043706 UTC repeated the physical RTX 4090 test
at fixed 4K 120 Hz, native AB30, shader conversion and automatic clocks.
Before both triggers samples showed 210/405 MHz with zero GPU and decoder
use. Chrome and Codex were active during replacement. The trace matched
all 67 flips and ready margins with no lease requests or reported data
loss and 14 skipped perf samples. The service logged no floor changes.

| First frame | Trigger to request ms | Request to scheduled start ms | Start advanced ms | Ready margin ms | Trigger to flip ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Resize | 1.68 | 0.00 | 1.06 | −0.37 | 7.40 |
| Replacement | 104.79 | 2.18 | 1.66 | +0.62 | 115.13 |

Compute the advance against the same frame's target minus the preceding
`swift.frame.*.lead_ns`, bounded by the request. The counter records
historical lead. Use `target - scheduled` for the actual allowance.
The first resize was ready 0.055 ms before its actual flip. Every
other frame met its readiness target. All flips were within 1.12 ms
of target and none of the 65 within-action intervals exceeded 12.5 ms.

Investigate the delay before the replacement request separately. A
new [SHM copier](../../bindings/wayland/Sources/WaylandSocketC/ShmProcess.c)
started 1.23 ms after the trigger. Its first running interval lasted
102.24 ms while the storage thread spent 102.31 ms in uninterruptible
sleep. The corresponding copier ran for 1.74 ms in 043048. Neither of
the two perf samples for the new copier during this delay had a stack.
This run establishes no end-to-end improvement for replacement.

##### SHM copier startup and first exchange

Use the [reader's](../../bindings/wayland/Sources/WaylandServer/WaylandShmReader.swift)
`Wayland SHM worker N` tracks. For each successful first transfer, measure
`SHM launch` around socket setup and spawn. `SHM first request` runs
from the parent's send attempt through descriptor receipt in the child,
including remaining process initialization. `SHM first copy` includes
mapping, copying, extent validation and closing the descriptors. `SHM reply`
ends when the reader receives the acknowledgment. Subsequent transfers
use `SHM request` and `SHM copy`. Match adjacent intervals on one track.
Check the gap to `desktop.apply` separately.

The December 20 run at 044523 UTC repeated the 043706 physical test
on the RTX 4090 at fixed 4K 120 Hz, native AB30, shader conversion and
automatic clocks. Both triggers followed samples at 210/405 MHz with
zero GPU and decoder use. The service logged no floor changes. The
trace matched all 67 flips and margins and reported no data loss or
lease requests. Perf skipped 11 samples. All three first exchanges and
ten subsequent exchanges had contiguous request, copy and reply intervals.

| Replacement event | Start after trigger ms | Duration ms |
| --- | ---: | ---: |
| Snapshot allocation | 0.551 | 0.292 |
| Copier launch | 0.867 | 0.295 |
| First request | 1.163 | 0.832 |
| First copy | 1.995 | 0.190 |
| Reply | 2.185 | 0.009 |

The compositor requested redraw at 2.28 ms and presented at 15.45 ms.
All 59 replacement frames met readiness. The earlier 102 ms delay did
not recur. The replacement copier's first uninterrupted run in the four
traces preceding 043706 lasted 1.72–1.77 ms. A scheduling interval can
end before the first copy even begins. Keep lazy startup and worker
selection unchanged until a slow exchange identifies the affected phase.

Resize had one late frame and two intervals over 12.5 ms. All eight
copies on the reused worker took 0.13–0.93 ms each. At 26.245 ms,
staging destruction started while the fourth copy was still running.
Its reply ended at 26.276 ms. Destruction lasted 10.29 ms and overlapped
the following 10.16 ms upload. Seven main-thread samples showed lock
waits during texture creation. The lock owner remains unknown. The
second release preceded the next request, so measure overlap with new
work separately.

##### Staging cleanup after snapshot reads

Match `Wayland staging deferred for read` to the outstanding request,
copy and reply. Check `Wayland staging destruction` against the next
`renderer.client_upload_batch`. The
[scheduler](../../bindings/wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
checks all connections before dispatching idle cleanup. A new request
can arrive after dispatch. Pressure and shutdown drains remain independent.

In the 044523 trace the fourth request began at 25.326 ms. The turn
that dispatched cleanup finished rendering at 26.170 ms and entered
the reactor wait at 26.236 ms. The reply ended at 26.276 ms. The
read was active throughout that decision window. The
[worker tests](../../bindings/wayland/Tests/WaylandServerTests/WaylandShmReuseTests.swift)
exercise this condition and a read queued behind pool validation.
They check cancellation before and after dispatch across two clients.

The December 20 run at 045141 UTC repeated the physical RTX 4090 test
at fixed 4K 120 Hz, native AB30, shader conversion and automatic clocks.
Both triggers followed samples at 210/405 MHz with zero GPU and decoder
use. The trace matched all 66 flips and ready margins with no reported
data loss or lease requests and 10 skipped perf samples. The service
logged no floor changes.

All eight resizes met readiness. The last flip came at 65.35 ms versus
82.52 ms previously. The eight upload batches took 0.14–0.39 ms each.
Destruction began at 68.43 ms. No read deferral was recorded because
output demand already covered the intervening reads. This comparison
does not isolate a timing gain from the new check.

Replacement first flipped at 8.53 ms. Its first frame started without
a scheduled wait and missed readiness by 1.36 ms, finishing 26 µs
before the actual flip. All 57 subsequent frames met readiness. Neither
action had an interval over 12.5 ms. Recheck cleanup when new work
arrives during a release and distinguish the timing of the first
request from the cost of that frame.

Separate a direct composition trial from client direct scanout. The current
[composition](../../backends/skia/Sources/Renderer/render/CompositionSurface.swift)
supplies cursor-free snapshots for captures and for sampling earlier
layers under backdrop effects. A rotating scanout slot cannot replace
that image without valid history, equivalent working-space precision
and sampling support. Include slot reuse, missed presentations, color
changes and cursor movement. Use full repair on unknown history.
On NVIDIA the plane converts only with the CRTC's
[output table](../desktop/compositor/compositor-hardware-qualification.md#logarithmic-output-table).

## Production matrix

| Workload | Required observation |
| --- | --- |
| One opaque window, eligible fullscreen, overlay appears and disappears | Zero presentation draws on plane-only frames, correct mixed groups and fallback, no unnecessary copy or GPU wait |
| [Window transitions and resource churn](#window-transitions-and-resource-churn) | First two visible responses and sustained motion within limits, bounded retirement through idle, correct content across replacement |
| Many windows, drag, fractional scaling, opposite-corner damage, three rotating targets | Stable edges, preserved order and per-target repair, no unrelated producer replay |
| Rounded clips, overlapping opacity groups, nested materials, paths, multilingual text and custom blends | Correct coverage, prefix sampling and isolation, stable glyphs and no seams at producer boundaries |
| Padded SHM, arbitrary X, premultiplied alpha, DMA-BUF and external textures | Correct channels, acquire before use, bounded uploads and release after the final reader |
| SDR, wide gamut, HDR, night light, profile and output replacement | Match the [color contract](../architecture/nucleus-runtime-architecture.md#output-color), including quantization, dithering and the capture point |
| Screen and window capture, exclusion changes, lock during queued work | Correct authorization, cursor, timestamps and completion, no stale pixels in exports or reused storage |
| Mixed refresh, a virtual display's copy, saturation, held acquire or flip, hot unplug and device loss | Independent progress, bounded storage, no early or duplicate retirement, cleanup after partial submission |
| Drawable starvation, Android surface recreation and application shutdown | No blocked UI owner, stale target access or leaked device children |

Check exact pixels for byte-preserving operations. For filtered edges and
color conversion freeze tolerances against the independent reference,
inspect localized differences and check motion sequences. Never average
away a protected pixel, missing element or incorrect release. Inject loss
before recording, between dependent submissions and after display commit.
Verify surviving uses retire on their original device generation.

Use headless execution for correctness and diagnosis. Use the
[session workloads](render-benchmarking.md#wayland-session-delivery)
for delivery, the [physical seat](../desktop/compositor/compositor-hardware-qualification.md)
for GPU performance and scanout, and the appropriate host fixtures for
application claims. Report untested combinations explicitly.

## 4K SHM upload and display copy

Separate three transfers. The Swift server candidate reads the client's
file into a charged immutable snapshot on a worker. The
[frame recorder](../../backends/skia/Sources/Renderer/render/RenderCoreFrameRecording.swift)
drains the latest queued generations after validating the output target.
The [Graphite bridge](../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
borrows those rows during `updateBGRA`. It creates a sampled Vulkan image
with transfer destination usage. At Skia `8545bf8ac90e` this excludes
host image copy. `Recorder::updateBackendTexture` stages the full image
in a mapped transfer buffer and records a buffer-to-texture copy. A
reused texture still incurs that work. On vkms the
[display copy](../../backends/vulkan/Sources/RendererVulkan/DmaBufImageCopy.swift)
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
probes missed 22 of 500 targets. Keep both counts as diagnostics. A
native output copies nothing: compare on one before applying this cost
to it.

### Input and GPU performance

The delivery client sends a key each cycle. The resident comparison
normally sends none. The former service could change hardware state
between workloads. The historical comparison used 18 measured pairs
per session and one virtual key before pair five, with three sessions
per GPU. Record PCIe speed from sysfs every 20 ms and match the nearest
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

#### Physical output clock comparison

The RTX 4090 rendered and drove a physical 3840 × 2160 HDMI output at
120 Hz with driver 620.73.04. A temporary delivery client probe ran
one traced seat session per policy in order of the former lease,
automatic clocks, graphics floor alone and memory floor alone. Only
the first used the service. The single ranges held throughout their
sessions including idle (900–3120 MHz graphics or 5001–10501 MHz
memory), with a reset between sessions.

Run six rounds with a key in rounds 2, 3 and 6. Present a static progress
message and wait ten seconds each round. For keyed rounds send one key
and wait 150 ms after its reply. Time the first update from loop entry
to presentation, excluding this lead. Change opacity in steps of
65536 / (2³² − 1), first down for 96 resident frames, then back up for
96 full-damage reattachments of the same 4K shared memory buffer.
Wait for presentation feedback between updates and buffer release for
reuse. Match feedback timestamps to the [frame inspector](../../tools/frame-inspector.sql)
by exact flip time.

```sql
SELECT f.flip_ns, f.ready_margin_ns, f.ready_ns - f.latch AS work_ns, d.gpu_ns
FROM nucleus_frames f LEFT JOIN nucleus_deadlines d
  USING (upid, output, generation, submission)
WHERE f.flip_ns IS NOT NULL ORDER BY f.flip_ns;
```

Times are medians in ms. Resident covers frames 17–96 and fresh covers
all 96 reattachments, both from latch to ready. Late counts negative
ready margins among 288 resident frames per row. Gaps count presentation
intervals over 12.5 ms among 573 within-round intervals, including the
transition to fresh frames. Sample board power every 250 ms and average
the two seconds before and eight seconds from the key or unkeyed start.

| Policy | Key | First flip | First GPU | Resident | Fresh | Late | Gaps | Idle W | Next 8 s W |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Automatic | No | 24.72 | 17.72 | 0.82 | 2.17 | 36 | 33 | 12.30 | 41.87 |
| Automatic | Yes | 25.21 | 17.68 | 0.83 | 2.17 | 42 | 38 | 12.09 | 43.15 |
| Former lease | No | 24.80 | 18.36 | 0.81 | 2.18 | 33 | 30 | 12.66 | 50.31 |
| Former lease | Yes | 7.65 | 1.15 | 1.45 | 2.81 | 0 | 0 | 12.78 | 43.36 |
| Graphics | No | 16.47 | 7.71 | 0.84 | 2.18 | 65 | 27 | 24.04 | 45.69 |
| Graphics | Yes | 15.92 | 7.71 | 0.85 | 2.19 | 103 | 58 | 23.85 | 46.49 |
| Memory | No | 7.74 | 3.61 | 3.78 | 5.49 | 1 | 192 | 39.42 | 42.83 |
| Memory | Yes | 8.44 | 3.61 | 3.59 | 4.54 | 1 | 73 | 39.61 | 43.11 |

With key lead the former lease eliminated long intervals while holding
900/5001 MHz graphics/memory during motion. Automatic clocks rose from
210/405 to 2535/10501 MHz and delivered lower steady costs once awake.
Without lead the former lease left the first update as slow as automatic.
Measure how much warning a real interaction provides. Include animation
that starts without input.

The single floors changed other clocks too. Graphics alone idled at
900/810 MHz. Memory alone idled at 225/5001 and typically ran at 255/5001
during motion. It recovered first presentation, yet 264 of its 265 long
intervals ended on reattachments. In all 264 the target itself was over
12.5 ms after the previous flip. Only three fresh frames had negative
ready margins, all under memory alone. Check target selection and buffer
turnaround together when investigating these gaps.

Across 4608 matched dispatches no traced Vulkan allocator call fell
wholly inside its dispatch on the same thread. Maximum blocked time was
under 0.46 ms. An SDK build overlapped the memory session. These single
sessions and sampled board readings include background activity and
the post-motion hold. Repeat under matched load before drawing energy conclusions.

##### Wake and target selection

Without input, the old policy counted four composed submissions
within eight refreshes. In the three unkeyed lease rounds
the median first request arrived 0.31 ms after loop entry, the latch at
3.88 ms, submission at 4.51 ms and readiness at 23.28 ms. GPU execution
alone took 18.36 ms against an 8.33 ms period. Advancing the latch alone
cannot cover that cost.

The feedback-paced client initially produced one submission every three
refreshes. Four submissions span nine refreshes at that rate. Slide a
four-frame window over consecutive composed submissions and compare the
last minus first submit timestamp with 66.67 ms. The first qualifying
windows ended at frames 11, 14 and 13 (233, 317 and 284 ms from loop
entry). GPU execution first fell below one refresh at frames 10, 14
and 12. These timestamps estimate eligibility, not service acknowledgement.
Test an earlier signal of imminent composition and measure the lead it
needs. Widening the sustained window alone still leaves the first frame
unprotected.

For each reattachment, take the previous feedback timestamp as zero.
Match the single `Wayland SHM commit to pixels (ns)` counter between
flips. It covers snapshot request through completion on the main actor,
including queueing. Reconstruct the fixed
[clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
cutoff from the preceding 64 scheduled-to-ready costs. Subtract the
larger of the latest and second highest costs, clamped to 1–7.333 ms,
from one period. Comparing request time with this cutoff reproduced
all 2304 first versus later target choices. The cutoff is inferred.

| Reattachments | Count | Snapshot ms | Request ms | Cutoff ms | Request to scheduled start ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Memory, first refresh | 312 | 2.22 | 2.46 | 3.16 | 0.00 |
| Memory, later refresh | 264 | 5.19 | 5.60 | 1.90 | 3.63 |
| Graphics, later refresh | 53 | 1.60 | 1.81 | 1.00 | 6.52 |

Values are medians. For 259 of the 264 later memory targets the snapshot
completion counter followed the cutoff. Starting immediately at request
with the observed scheduled-to-ready duration would fit only 13 in one
refresh and none with 1 ms reserved. Separate worker queueing, snapshot
read and actor delivery under matched load before changing admission.

All 53 later graphics targets occurred at the start of the fresh sequence
while repeated expensive resident frames still occupied the cost window.
All 53 would fit with 1 ms reserved under the same calculation. This
sensitivity check assumes unchanged work and wake delay. Verify that
pattern under the current policy before changing how repeated costs age.

##### Input lead on physical output

Before adding the animation trigger, repeat the physical test with
eight seconds of idle, a key, the indicated delay after its reply and
24 resident updates per round. Use the order 0, 75, 15, 150, 5, 35,
15, 5, 150, 35, 75, 0 ms. Match all 288 feedback timestamps to frames
and GPU records. The two observations per row are in run order.

| Delay ms | First GPU ms | First presentation ms from update | Late ready / 24 | Gaps / 23 |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 17.77 / 19.49 | 24.16 / 24.35 | 11 / 11 | 2 / 3 |
| 5 | 19.26 / 18.62 | 27.11 / 27.19 | 6 / 5 | 2 / 21 |
| 15 | 7.58 / 7.59 | 9.68 / 9.44 | 4 / 3 | 2 / 1 |
| 35 | 1.71 / 1.19 | 6.08 / 13.36 | 0 / 0 | 0 / 0 |
| 75 | 1.20 / 1.18 | 14.99 / 15.67 | 0 / 0 | 0 / 0 |
| 150 | 1.22 / 1.32 | 15.36 / 11.01 | 0 / 0 | 0 / 23 |

The first update missed readiness in all six rounds through 15 ms
and met it in all six from 35 ms. The service logged both floors set
36–152 ms after the synthetic key began. That log follows both driver
calls and cannot date the first useful speedup. Keep rendering while
the request is pending. A window animation first authored at latch
can still miss its first deadline.

In the second 5 and 150 ms rounds, 43 long intervals targeted a later
refresh. With a 1 ms admission cutoff, 33 would fit at request with the
observed scheduled-to-ready cost plus 1 ms. This reproduces the cost
history effect with the normal lease. An SDK build overlapped the test.
Perfetto lost CPU sampling records, so use the matched frame events
for timing and repeat under controlled load before attributing CPU
delays or choosing a lead threshold.

##### Admission after idle

Replay the four policy sessions and the input sweep above. Preserve
every observed request, preceding flip and scheduled-to-ready cost.
Use all intervening frames to maintain the 64-frame admission and
128-frame wake histories. Reconstruct the fixed grid at 8,333,333 ns
per refresh. Exclude three updates where request time and the preceding
frame flip did not reproduce the recorded target or scheduled start.
Both matched exactly for the remaining 4893 updates.

Treat a request more than one second after the preceding flip as a new
burst. Compare the usual admission cost with one computed from only the
current burst and use the smaller. Keep the wake history intact. Unless
stated otherwise, retain normal admission for the first frame. Move
the observed duration to the revised scheduled start and count negative
ready margins separately from positive margins below 1 ms.

| Admission within the burst | Earlier targets | Newly late | Already late, still late | Ready with <1 ms left | ≥1 ms left |
| --- | ---: | ---: | ---: | ---: | ---: |
| Reset before the first request | 29 | 3 | 2 | 1 | 23 |
| Reset after the first presentation | 21 | 1 | 0 | 1 | 19 |
| After first, add 1 ms to the burst estimate | 15 | 1 | 0 | 0 | 14 |
| After first, use burst maximum plus 1 ms | 8 | 0 | 0 | 0 | 8 |

Only the last variant preserved the reserve on every advanced frame.
All eight came from the second 150 ms round. Seven moved to the next
refresh and one from the third to the second. The smallest modeled
margin was 1.22 ms. The same eight qualified with idle thresholds of
0.5 and 5 seconds. Cross-check that round by taking the running maximum
of `ready_ns - scheduled` over preceding submissions in the burst.
Require `request + maximum + 1000000 <= target - 8333333`. Wake lead
already covered a full refresh, so the earlier start was the request.

##### Independent strip updates after idle

Test the burst maximum plus 1 ms on a separate workload with the live
clock unchanged. On the same physical RTX 4090 output at 4K 120 Hz,
use a temporary delivery client to repaint a progress bar in a full-width
SHM strip. Run four pairs of rounds with strip heights 64, 256, 64 and
256 pixels. Present a static message and wait eight seconds each round.
Start the first round of each pair without input and the second 100 ms
after a key reply. Submit 32 updates per round. Wait for presentation
feedback and buffer release. For updates after the first, cycle through
1.25, 2, 2.75 and 3.5 ms from the preceding flip before painting.
No competing Collider work appeared in lock checks. Sampled decoder
utilization was zero.

All 256 updates matched composed frames with readiness timestamps.
The replay reproduced 255 target and start pairs exactly. Exclude the
first update of round five from comparison. All 248 within-round
intervals targeted the second refresh. Count gaps over 12.5 ms from
presentation feedback independently of the target.

| Input | Intervals | Observed gaps | Late ready | Earlier targets in replay | Smallest modeled reserve on advanced frames |
| --- | ---: | ---: | ---: | ---: | ---: |
| None | 124 | 77 | 13 | 0 | — |
| Key | 124 | 64 | 0 | 124 | 1.73 ms |

The same 124 qualified with idle thresholds of 0.5, 1 and 5 seconds.
All four keyed rounds retained the reserve. In each, 15 updates already
presented within 12.5 ms despite the later target. The replay fixes
subsequent requests and costs even when an earlier flip would change
client pacing. It cannot establish how many gaps would disappear.

##### Live admission after idle

Repeat the strip workload with the [clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
using the burst maximum plus 1 ms to cap historical admission. Preserve
the first target and wake history. One physical session per policy
matched all 256 composed updates to feedback and readiness. Each row
excludes the four first updates and counts 124 intervals. The span is
the mean time from the first presentation to the last in each burst.

| Input | Admission | Second-refresh targets | Gaps >12.5 ms | Late ready | Mean span ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Key | Historical | 124 | 64 | 0 | 390.64 |
| Key | Capped | 0 | 0 | 0 | 257.37 |
| None | Historical | 124 | 77 | 13 | 437.34 |
| None | Capped | 124 | 88 | 47 | 518.81 |

All 124 advanced targets met readiness with at least 2.99 ms left.
The longest keyed interval was 8.352 ms. The historical rule replayed
on the new trace reproduced every unkeyed target and scheduled start
exactly, including the first updates. It would have deferred all 124
keyed follow-ups. Keep the cap for fixed refresh.

Without input, first updates missed readiness in four of four baseline
rounds and three of four capped rounds. In both 256-row capped rounds,
four submissions first fit within eight refreshes at submissions 25 and
15, versus four in both baseline rounds. The service logged the floor
649 and 410 ms after the burst began, versus 154 and 144 ms. No late
frame had GPU execution below 1 ms.

##### Sustained composition after cold GPU misses

The repeated-overrun policy was tested on the preceding capped session.
Match each request to the previous flip and check submission, target,
readiness, GPU execution and client acquire waits. The two slow 256-row
rounds qualified on submission three at 59 and 50 ms, versus submissions
25 and 15 at 592 and 335 ms under the cadence rule alone.

The eight rounds ran with both triggers active and unchanged floors,
five-second hold, physical output and workload. All 256
updates matched GPU and readiness records with zero client acquire
fences. The floor was already held before the first unkeyed burst.
Exclude that pair from both sessions. Across matched unkeyed rounds
3, 5 and 7, the new trigger qualified on submission three at 51, 50
and 50 ms. The service logged both floors set at 107, 122 and 125 ms,
compared with 649, 143 and 410 ms. The cadence rule alone would have
qualified on submissions 5, 4 and 4 of the new trace. The baseline's
longest stalls did not recur before activation, so the difference in
service times cannot all be attributed to the new trigger.

| Unkeyed rounds | First presentation ms | First frames late | Subsequent frames late / 93 | Gaps / 93 | Mean span ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Cadence | 24.72, 17.23, 17.07 | 2 | 43 | 70 | 552.86 |
| Both triggers | 16.53, 17.55, 16.53 | 3 | 8 | 53 | 422.13 |

All 93 unkeyed follow-ups still targeted the second refresh. Both
sessions had zero keyed gaps and late frames in the matched pairs.
At 250 ms sampling, mean board power during the first unkeyed second
rose from 26.79 to 38.23 W. The eight-second mean was 34.26 versus
33.51 W and the preceding two seconds averaged 14.86 versus 13.39 W.
Memory was at 405 MHz throughout the sampled pre-burst intervals.
One session each cannot establish an energy saving. The trigger aids
recovery after misses. First presentation still needs advance demand.

##### Cadence after GPU recovery

After idle the first few cold frames can cost a full refresh. Their
peak kept the scheduler selecting the second refresh even after GPU
execution fell below 1 ms. Keep the historical wake lead, the first
admission after idle and the 1 ms margin. Once the burst peak reaches
one period, replace it with the maximum of four consecutive
scheduled-to-ready costs each at most a quarter period. A new costly
frame raises the peak immediately.

Replay the four clock policies, input sweep and three strip sessions
above with the same fixed-grid calculation as [admission after idle](#admission-after-idle).
The preceding rule reproduced the target and scheduled start of 5527
of 5664 updates. Some recordings predate that rule. Among exact matches,
three samples below or equal to half a period would introduce a miss.
Four at most a quarter period advanced 257 targets with a minimum
modeled margin of 1.55 ms.

The strip test used the same triggers, floors and hold. Match rounds
3, 5 and 7 against the preceding session as its
first burst was already warm. Each row covers 93 intervals and excludes
the three initial updates from readiness counts. A gap exceeds 12.5 ms.

| Unkeyed rounds | Second-refresh targets | Gaps | Late ready | Median interval ms | Mean span ms | Mean board W over 8 s |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Burst peak | 93 | 53 | 8 | 15.71 | 422.13 | 33.51 |
| Recovery | 26 | 20 | 8 | 8.33 | 324.90 | 32.45 |

Replaying recovery on its own trace reproduced all 256 targets.
Across all four unkeyed bursts, targeting the next refresh resumed
on updates 10, 10, 11 and 11. All 90 advanced frames met readiness
by at least 2.48 ms. Their longest presentation interval was 8.357 ms.
The matched keyed rounds had no gaps or late frames in either session.
The first-second unkeyed board means were 38.23 and 36.42 W. These
single sessions cannot establish a power saving.

All three matched cold first updates missed readiness in both sessions.
On the recovery run only 2.14–6.85 ms elapsed from the client's observed
surface commit to latch. Moving the lease request to that commit would
give less warning than the [input sweep](#input-lead-on-physical-output)
found effective. For first-frame work, measure clients that queue a
future presentation timestamp and compare their actual lead with
immediate damage.

##### Advance notice after idle

On the physical RTX 4090 at 3840×2160 and 120 Hz, idle eight seconds
before each single 64-row SHM update. Set its Wayland commit timestamp
to the start of painting plus the indicated number of periods. Pair
each with a synthetic key immediately before painting to approximate
the former request at commit. The comparison alternated pair order,
starting without a key, with scheduling, floors and hold fixed.
Match feedback to flips and measure from compositor commit to latch.
Positive margin means ready before the compositor target. Each cell
gives **no key / key** in ms, one observation each.

| Periods | Commit to latch | GPU execution | Ready margin | Paint start to flip |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 2.16 / 4.05 | 6.75 / 6.86 | −3.02 / +0.38 | 16.43 / 16.13 |
| 2 | 7.05 / 7.40 | 8.01 / 6.87 | −0.80 / +0.33 | 17.12 / 16.33 |
| 4 | 23.99 / 24.04 | 6.98 / 2.87 | −0.30 / +3.91 | 33.32 / 32.86 |
| 8 | 56.95 / 57.47 | 6.88 / 0.42 | −0.22 / +6.76 | 66.15 / 59.27 |
| 12 | 90.65 / 90.44 | 6.84 / 0.39 | +0.18 / +7.25 | 99.77 / 91.81 |

The key began 0.25–0.43 ms before painting. At one period the keyed
target moved from about 8 to 16 ms after paint start. Both flips took
about 16 ms. At eight and twelve periods the keyed flips preceded the
requested timestamp by 7.39 and 8.19 ms and the selected target by
6.72 and 7.23 ms. Check the physical refresh grid after idle and KMS
submission timing before counting those early flips as latency gains.

At 250 ms sampling all ten preceding two-second windows showed
210/405 MHz graphics/memory. Decoder utilization was zero. Mean board
power without/with the key was 14.15/13.76 W before and 14.00/32.75 W
over eight seconds from the trigger, including the next progress redraw.
Only the keyed rounds held the floors. The native fixed-rate client
normally targets the next refresh and can reserve one outstanding flip
on an early callback. It sends the timestamp after rendering. Keep
the current triggers. Revisit scheduled wake for a workload that
actually queues several periods ahead and uses enough of the hold.

In the same session, open a second 480×300 SHM window after idle and
disconnect it after another idle interval. Trace map, fade authoring,
departure and the existing animation demand callback. Map preceded
demand by 6.14 ms. Fade authoring and departure preceded demand by
0.023 and 0.045 ms. Client setup to first feedback took 383.23 ms,
including a 325.32 ms compositor event wait before map. The initial
bufferless setup is an earlier candidate signal. Measure its frequency,
time to first buffer and abandoned windows before using it for wake.

The first opening and closing frames missed readiness by 37.41 and
14.69 ms. Latch to submit took 44.63 and 16.41 ms versus 1.08 and
6.48 ms of GPU execution. Opening included a 21.58 ms client upload
batch and 20.28 ms in Vulkan image memory allocation. Closing spent
15.08 ms freeing memory. Trace these calls against driver clock changes
and resource reuse before assigning the misses to cold GPU execution.

##### Window texture lifetime during clock changes

Repeat the 480×300 SHM open and disconnect on the physical RTX 4090
at 3840×2160, fixed 120 Hz. Keep the 4K progress window behind it.
Wait eight seconds after each progress redraw. In one session run
cold, advance, advance, cold, cold, advance pairs. For advance, strike
Shift 250 ms before each transition. The historical control used
three unkeyed pairs with the service unavailable.
The service logged both floors set 56–114 ms after cold transitions,
207–216 ms before advance transitions and no requests in the control.
At 250 ms sampling, from two seconds to 260 ms before each transition
graphics/memory were 210/405 MHz. Sampled GPU utilization reached 10%
and decoder utilization was zero in those windows.

Bracket the device-local texture allocation, bind, image destruction
and memory free in [ClientTransfers](../../backends/vulkan/Sources/RendererVulkan/ClientTransfers.swift)
with monotonic timestamps. Match opening feedback to the first flip,
and departure to the first closing frame. Use the [allocation query](#allocation-cost-at-window-opening)
for Skia and the dispatch thread's blocked time separately. All first
dispatches had complete scheduler coverage. Count intervals over
12.5 ms among consecutive flips in the first 300 ms from each first
flip, excluding the interval into that flip.

| Lease timing | Client allocation ms | Client free ms | First frames late | First to second closing flip ms | Long intervals |
| --- | ---: | ---: | ---: | ---: | ---: |
| At animation | 4.17–21.67 | 17.51–31.98 | 6/6 | 25.01–41.65 | 4/206 |
| In advance | 0.14–0.16 | 0.10–0.11 | 0/6 | 8.30–8.35 | 0/214 |
| Unavailable | 0.16–0.44 | 0.12–0.13 | 6/6 | 16.60–17.01 | 95/115 |

Each new surface allocated once. Binding and image destruction each
took under 0.01 ms. In the first cold opening dispatch Skia allocations
took another 46.91 ms. The dispatch blocked for 51.41 of 53.61 ms,
overlapping the allocator calls. Skia frees took 12.17 ms in the first
cold closing dispatch. Later cold pairs had no Skia allocation or free
in either first dispatch. The client texture still incurred both costs.
Its free began 0.05–0.09 ms **after** the first cold closing flip and
ended before the next latch. It delayed the second frame. The first
closing frame itself spent 16.71–17.10 ms on the GPU.

The large host stalls coincided with requesting clocks during the
transition. Neither session identifies a driver lock. With the lease
unavailable, first-frame GPU execution still took 16.73–17.35 ms.
Check first readiness, the first two flips and subsequent cadence
before adding a cross-client texture pool. Any texture
reuse must wait for the last sampling submission and all transfer
writers and require a full upload before another surface can sample it.

##### Animation demand after submission

A repeat of the [window texture comparison](#window-texture-lifetime-during-clock-changes)
on the physical RTX 4090 at 4K 120 Hz deferred the former animation
callback to the first accepted composed submission. Across all 12
transitions the callback followed submission by 11–22 µs. The same
pre-transition windows showed 210/405 MHz and zero sampled GPU and
decoder utilization. Match all six opening feedback timestamps to flips.
Use the first frame after departure for each close.

Each row covers three cold opens and three cold closes in one session.
Time opens from client setup and closes from disconnect. Count late
frames and long intervals in the same 300 ms windows as above.

| Animation request | First open flip ms | Second open flip ms | First close flip ms | Second close flip ms | First late | All late | Long intervals |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Scene commit | 33.11–58.22 | 49.71–66.41 | 33.16–33.19 | 58.20–74.81 | 6/6 | 7 | 4/206 |
| After submission | 24.82–33.15 | 42.06–74.83 | 33.08–33.22 | 66.45–74.86 | 6/6 | 18 | 14/190 |

Deferring cut cold client texture allocation to 0.15–0.24 ms. No first
dispatch blocked, but first-frame GPU execution took 16.97–17.44 ms.
The first opening's second dispatch spent 43.74 ms in six Skia frees,
including 43.27 ms of blocked time across the dispatch. The second flip
followed the first by 49.96 ms. The other two cold openings had no
second-dispatch blocking. Their second frames spent 15.56 and 15.59 ms
on the GPU. Together those openings accounted for ten long intervals.
On close the client texture free still took 17.79–34.05 ms between
the first flip and the next latch.

Advance input kept all six first frames ready on time in each session
with zero long intervals out of 214 at commit and 213 after submission.
The small samples cannot establish a typical latency difference.
Deferral left all cold first frames late
and exposed stalls on the second frame.

##### Delayed release of completed client textures

A repeat of the [window texture comparison](#window-texture-lifetime-during-clock-changes)
on the physical RTX 4090 at 4K 120 Hz kept the original clock triggers
and the same pair order. A test build held one retired client texture
of at most 1 MiB by Vulkan allocation size. Require completion of the
last sampling submission and zero transfer writers before starting the
hold. Release on the first cleanup pass at least 100 ms later or at
teardown. Release excess eligible textures immediately. This bounds
bytes only. An idle output may have no further cleanup pass.

All six holds were 737,280 bytes each and lasted 100.01–108.34 ms.
The pre-transition samples showed 210/405 MHz, at most 1% GPU use
and zero decoder use. Compare only the three unkeyed closes per
session. Measure from disconnect to each flip. Count readiness misses
and intervals over 12.5 ms in the first 300 ms from each first flip.

| Release | First flip ms | Second flip ms | First to second ms | Late frames | Long intervals | Longest interval ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Immediate | 33.16–33.19 | 58.20–74.81 | 25.01–41.65 | 3/102 | 3/99 | 41.65 |
| Delayed | 32.90–32.92 | 49.57–49.70 | 16.65–16.78 | 10/101 | 8/98 | 26.33 |

All six cold first frames missed readiness. With immediate release,
the second latch followed the first flip by 17.63–33.38 ms and all
second frames met their targets. Delaying release brought the latch
within 0.16 ms of the flip, while GPU execution still took 14.00–15.56 ms.
All three second frames missed. Six of the eight long intervals ended
with GPU execution above 14 ms. The other two had separate causes.

- In the first close the seventh dispatch blocked for 19.79 ms and
  included 20.51 ms in `SubmitToGPU`. The gap was 24.99 ms before
  the deferred free ran.
- In the second close the free began 18.08 ms before the service logged
  both floors set and took 18.17 ms. The gap into the twelfth frame
  reached 26.33 ms even though that frame met its target. The other
  two frees began after the log and took 0.10 and 0.11 ms.

With advance input neither session had a long closing interval
(0/106 immediate, 0/108 delayed). Keep immediate retirement. The fixed
delay shortened the worst observed gap but left fewer timely frames.
Check GPU execution and blocked submissions with automatic clocks
before testing another release policy.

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
contention or establish the cause of the host's input delays, and they
support no hardware conclusion. Nucleus renders only on the
[GPU that drives the display](../desktop/compositor/compositor-hardware-qualification.md#gpu-placement).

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

Niri's renderer and physical output used the RTX 4090 as in the
[one-key diagnostic](#rendering-and-displaying-on-the-rtx-4090).
The unchanged `fullImage` client ran against the library server at
`e557320f` and the integrated Swift server with shared table lifetime.
Each process tested 800 × 600 and 3840 × 2160, sent a key every cycle
and captured after presentation. The virtual refresh periods were
16,579,074 and 16,671,946 ns respectively. The table shows median
and nearest-rank p99 in ms over 500 cycles per size in run order.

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
miss. Track both measures. These two pairs identified the delay later
addressed by the [isolated reader](#isolated-reads-with-unsealed-clients).
The session logs and Collider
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
owned storage. The first Swift candidate used positional I/O.
Both retain an image independently of subsequent client writes.

Run the [SHM probe](../../bindings/wayland/Benchmarks/WaylandShmProbe/Probe.swift)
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

These runs rendered on the RTX 4090 for a virtual display. Repeat them
on the physical one with
`collider test session-seat.linux-x86_64 --filter commitPhasesOnTheOwnDisplay`
and the same arm and snapshot probes as the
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
between sessions. In this run the clock covered the slowest of the last
64 frames plus a margin, subject to the refresh cap. Keep the lead and actual
flip in the comparison. Snapshot duration alone cannot predict which
refresh a commit reaches.

Without the timing probes, `WaylandDeliveryTests/fullImage` ran the same
sealed fixture, two control runs around two mapped repetitions. The
renderer was verified in each session log. Each row covers 500 cycles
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

### Isolated reads with unsealed clients

Niri and the monitor stayed on the RTX 4090, which also rendered the
sessions for a virtual display. The [delivery cases](render-benchmarking.md#wayland-session-delivery)
ran twice with the original unsealed client and the integrated Swift
server. All eight session logs confirmed RTX 4090 rendering and PRIME scanout.
Use the [same refresh accounting](#full-image-delivery-on-the-rtx-4090).
Each row reports median and nearest-rank p99 in ms for 500 cycles.

| Workload | Keyboard | Presentation | Capture | Within one refresh | Misses |
| --- | ---: | ---: | ---: | ---: | ---: |
| Region | 0.162 / 0.390 | 17.88 / 19.36 | 14.88 / 15.69 | 1 | 0 |
| Region | 0.149 / 0.356 | 17.98 / 18.85 | 14.86 / 15.65 | 1 | 0 |
| Pressure | 0.584 / 0.870 | 17.27 / 18.65 | 14.83 / 15.51 | 31 | 0 |
| Pressure | 0.587 / 0.889 | 17.28 / 18.35 | 14.78 / 15.63 | 34 | 0 |
| Full 800 × 600 | 0.187 / 0.486 | 17.67 / 18.83 | 14.74 / 15.86 | 27 | 0 |
| Full 800 × 600 | 0.160 / 0.435 | 17.76 / 19.32 | 14.73 / 15.85 | 16 | 0 |
| Full 3840 × 2160 | 0.174 / 0.410 | 13.89 / 29.41 | 12.93 / 15.26 | 427 | 2 |
| Full 3840 × 2160 | 0.182 / 0.373 | 13.41 / 29.54 | 13.45 / 16.61 | 387 | 1 |

The [copier](../desktop/wayland/swift-wayland-architecture.md#shm-snapshot-ownership)
recovered the earlier refresh in 814 of 1,000 4K cycles. The earlier
positional runs reached it in zero and the library in 806. Three flips
missed their targets against two positional and zero library misses.
Loaded keyboard p99 also exceeded the earlier 0.805 ms. Keep the worker
fixed for upload comparisons. The measurements leave the difference
in tail latency unresolved.

During the first 4K run the copier held only standard streams and the
packet socket between jobs. Its 105,336 KiB RSS included 32,400 KiB of
client storage and 64,800 KiB of snapshot pages shared with the parent.
The local archive `.nucleus/wayland-reference/isolated-1/sessions.tar.gz`
(SHA-256 `124d8eb01ac36a79cda94f1744cef710348f9b6abf0e89071f535d8c1ba3b645`)
retains the Collider inputs, timings, session logs and memory samples.

With CPU and memory sampling moved out of the copier into the benchmark,
the same four sessions ran once more. The final worker
acknowledges only the destination token. All four sessions used the RTX
4090 and PRIME and missed zero targets. At 4K, 448 of 500 cycles reached
the first refresh. Presentation took 13.15 / 28.20 ms and capture took
14.04 / 16.45 ms. Loaded keyboard latency was 0.582 / 0.941 ms.
These sessions confirm the recovery on the final implementation.
Keep them separate from the instrumented results. The archive
`.nucleus/wayland-reference/isolated-1/final.tar.gz`
(SHA-256 `435b14edf14f5a84e14f73a9ecf78a487fda988a52b0994d731473544fde03b7`)
retains the final run and session logs.

### Scheduling in the unpinned session

Use Perfetto for cross-process attribution. Run
`collider test session-seat.linux-x86_64 --trace --filter commitPhasesOnTheOwnDisplay`.
The figures below come from a virtual 4K session on the RTX 4090. Read
the Tracy bridge's Wayland counters beside the kernel scheduler, fence
and vblank events. The copier appears in scheduler slices without
opening a second profiler connection. Keep these runs separate from
untraced timing and throughput comparisons.

The 4K compositor main thread ran on 27 logical CPUs over the session
and the copier on 12. The 4,598 Wayland service turns had a p99 of
120 µs and a maximum of 977 µs. Service measures a single scheduler
turn. The [pinned socket diagnostic](render-benchmarking.md#isolated-shm-import-cost)
measures several intervals including dispatch and flush. Do not infer
the need for a CPU affinity policy from that benchmark alone.

Exclude initial attachment and three warmups from the 504 commit-to-pixels
samples per session. The 500 measured snapshots took 0.156 / 0.374 ms
at 800 × 600 and 1.882 / 2.631 ms at 3840 × 2160 (median / p99).
The traced 4K run reached the first refresh 367 times and missed one
target. The untraced run reached it 448 times with no misses. A single
run of each cannot separate tracing cost from session variation.

The local trace `.nucleus/traces/20261212T234054.997Z/test.session-kms.linux-x86_64.pftrace`
has SHA-256 `e297bbd7215e18c1b60d48775f8ef8587179539d739d8b557e822bff793efcb8`.

Match submitted and flipped frame serials in that trace. Select the 504
increments of 33,177,600 staged bytes and discard the first four. Rank the
remaining 500 by registration to page flip. [SHM registration](../../backends/skia/Sources/Renderer/render/RenderCoreClientResources.swift)
starts this renderer interval after the snapshot. Client feedback covers
the longer interval from send. The median timings in ms below include
upload in [recording](../../backends/skia/Sources/Renderer/render/RenderCoreFrameRecording.swift).
GPU execution overlaps submission to flip.

| Registration to flip rank | Commit to pixels | Registration to recording | Recording to submit | GPU | Submit to flip | Registration to flip |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fastest 450 | 1.875 | 2.230 | 2.542 | 2.145 | 7.729 | 12.537 |
| Slowest 50 | 1.972 | 15.542 | 2.685 | 2.144 | 8.279 | 26.349 |

Only one of the slowest 50 missed its selected target. The largest
difference preceded recording. Match the previous cutoff, chosen
target and scheduled versus actual start to each frame before changing
scheduling. This split cannot show whether an earlier start would have
met the previous target. The query and checks are in the local report
`.nucleus/wayland-reference/host-import-1/perfetto_analysis_report.md`.

The [frame clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
now uses 128 scheduled-start-to-ready costs plus 1 ms for the phased
fixed wake. [Admission](render-benchmarking.md#desktop-scheduling) uses
the latest and second highest costs within 64. This run used the maximum
of 64 for both. Recover the nominal start from flip minus signed target
error minus the lead sampled at submission. Recording began within 1 ms
of this estimate in 499/500 frames. The slowest 50 had a median 15.335 ms
from registration to nominal start. Check the target choice before
attributing this interval to CPU scheduling.

Subtract one period and the capped selection lead from the selected
target to estimate the previous cutoff. In the slowest 50, 45 registrations
fell after it. Of those, 25 were within 2 ms and their measured recording
and submission-to-ready costs plus 1 ms fit between registration and
the previous target. This sensitivity check assumes immediate scheduling
and unchanged costs. It cannot predict recovered flips. Measure actual
arm, tick, latch and ready times with each upload policy. Separate a
change in the 64-frame maximum from a faster individual copy. Preserve
the margin and report misses alongside first-refresh delivery.
The local query is in
`.nucleus/wayland-reference/worker-stage-2/perfetto_analysis_report.md`.

#### Observed target selection

The [frame diagnostic](render-benchmarking.md#diagnosing-full-output-misses)
now carries the actual arm decision to presentation. On the RTX 4090
with virtual KMS and PRIME, the untraced full-image replay at
`bf8fe6e8` missed no targets at 800 × 600 and one at 3840 × 2160.
At 4K, 319 of 500 presentations arrived within one refresh. Median and
p99 latency were 15.83 and 32.89 ms. The separate timing session had
344 within one refresh and two misses. Neither rate is a paired
comparison against another implementation.

All 500 observed 4K redraw requests coincided with arming and earliest
eligibility. Median wake delay was 0.066 ms and p99 was 0.357 ms.
Of 103 frames eligible within 2 ms after the preceding selection cutoff,
82 had enough time between eligibility and that target for the observed
scheduled-to-ready duration plus 1 ms. Among the 50 longest request-to-flip
intervals, 48 were within 2 ms and 42 met both conditions. This includes
the measured wake delay. The two missed targets became ready 0.45 and
1.21 ms late. Preserve the margin. Compare earlier eligibility and the
effect of a shorter recording on the subsequent 64-frame cost window
separately. A faster upload after selection cannot move the same frame
to the previous target.

**Estimator replay.** Replay that timing session's 500 selections
against other cost estimators. Keep each frame's observed
scheduled-to-ready duration and move only its tick and target. Feed
every estimator the samples the [clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
records. The model reproduces the recorded target and flip of all 436
frames after the first window. Earlier and later flips are relative to
the first row.

| Estimator | Within one refresh | Earlier | Later | Missed | Mean ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Maximum of 64, as shipped | 318 | 0 | 0 | 2 | 14.38 |
| Maximum of 16 | 354 | 37 | 2 | 6 | 13.04 |
| Maximum of 8 | 366 | 50 | 3 | 8 | 12.58 |
| 95th percentile of 64 | 364 | 46 | 2 | 9 | 12.70 |
| Smoothed mean plus four deviations | 332 | 30 | 17 | 4 | 13.88 |
| Each frame's own cost | 393 | 75 | 0 | 0 | 11.51 |

Seventeen frames cost over 1 ms more than the 6.71 ms median. CPU
recording caused thirteen, rising from 2.58 ms to about 5 ms. They are
isolated and 337 of the 436 windows hold one. The shipped lead
therefore sits a median 1.91 ms above the typical cost. No shorter
memory predicts an isolated frame. Every candidate that flips earlier
also misses more, at six to nine earlier flips per added miss. The
last row bounds any estimator. Keep the window. Attribute the recording
spikes first, then compare a candidate on KMS under continuous
animation as well as single requests. The saturated session cannot
rank estimators because its costs exceed a refresh. The replay script
is `.nucleus/wayland-reference/clock-replay-1/replay.py`
(SHA-256 `27db3435e0ab05bbe33a8068c6b79b439507fdaaf4041b2d23c0304504f6f965`).

A separate compilation saturated the host during the first full-image
replay. Its 4K session reported 181 misses in 501 presentations and the
timing session reported 120 in 500. Exclude both from idle comparisons.
Before the compilation, idle and loaded keyboard sessions had zero
misses in 500 each. Loaded median and p99 keyboard latency were 0.57 and
0.91 ms. Local logs are in `.nucleus/wayland-reference/scheduler-1/clock.tar.gz`
(SHA-256 `c40d365a071b8027243dae7fada4026c4e7a26d41bf674bf1592818bca86deb4`).

### Decisions and evidence

Keep the safe worker snapshot. The
[Smithay SHM callback](https://docs.rs/smithay/0.7.0/smithay/wayland/shm/fn.with_buffer_contents.html)
lets its GLES renderer upload borrowed bytes during access. Nucleus
coalesces uploads until recording and can release the client buffer
earlier. A borrowed pointer cannot survive that interval. Preserve the
owned snapshot across upload experiments.

Advance [protected staging reuse](#protected-reuse-and-native-sampling)
with Graphite as the control. After the full-image decision, measure
uploading only damage since the **last accepted texture generation**.
CPU snapshot repair can refer to a different generation.
Union changes across coalesced commits and failed submissions. Fall
back to a full upload on uncertain history. Validate against complete
images and preserve transition captures, release and rollback.

For fully changing images compare bounded preparation before the latch
with the current single recording. Charge storage until the last GPU
reader retires. Measure discarded work, input latency and presentation
together. For [GPU policy](../architecture/nucleus-runtime-architecture.md#gpu-clocks)
include sustained client updates without input, the first frame and
return to idle. Require power and idle measurements before changing policy.
Backend replacement and desktop qualification still require their
controlled comparisons.

Local archives in `.nucleus/wayland-reference/upload-attribution-1`
retain the temporary probes and logs. The copy, lease and monitor swap
archives include link samples. Restore the matching probe sources only
in an isolated replay of the integrated candidate. Select
`residentVersusUpload` with `--repeat 3` for the staging, lease and
monitor swap runs. The copy run also held the archive's own timing client.
Keep the two clients' results separate.

| Archive | SHA-256 |
| --- | --- |
| staging.tar.gz | `fb9acb9b1f9f060e73b1257269365b2f85cd2b1998cca94cf7498b94813ece2a` |
| copy.tar.gz | `cb72f3316a60b4d9e9621a18f7cc42dace40de0586124f94501836ad099878e9` |
| lease.tar.gz | `bb8cf5cd778034c4396651edcaac3532b728c7be54c3aabda945672cac5bdb1b` |
| monitor-swap.tar.gz | `c02a54ff184d73f717969dc9228c603b993f4acb746e037a83dd2ccd2fd0b4d7` |

### Uploading from owned SHM snapshots

Aim for one CPU copy from untrusted client memory into a compositor-owned
snapshot that the GPU can read directly. The GPU still transfers pixels
to a texture. The [paired drain cost](#paired-uploads) includes other
actor work. Measure the savings directly.

The [worker destination](../../bindings/wayland/Sources/WaylandServer/WaylandShmSnapshot.swift)
already holds immutable pixels before the renderer
[coalesces uploads](../../backends/skia/Sources/Renderer/render/RenderCoreClientResources.swift).
The [frame driver](../../backends/skia/Sources/Renderer/render/FrameDriver.swift)
lends a span to [Graphite](../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
for the duration of `updateBackendTexture`. A staging allocation chosen
at that call arrives too late for the worker. Arrange any replacement
storage at slot acquisition and retain it through GPU retirement. Keep
the recorder and device out of the copier.

| Full-image upload | Worker destination | Expected CPU copies |
| --- | --- | ---: |
| Graphite control | Owned snapshot copied again into Graphite staging | 2 |
| Worker-filled Vulkan staging | Dedicated host-visible transfer buffer that also holds the snapshot | 1 |
| Vulkan host-memory import | Owned snapshot imported as a transfer buffer with `VK_EXT_external_memory_host` | 1 |

An exploratory buffer copy on the RTX 4070 Ti and RTX 4090 with NVIDIA
620.73.04 returned every byte of randomized 64 KiB and 3840 × 2160 BGRA
payloads using `VK_EXT_external_memory_host`. Both devices reported
4 KiB alignment. The probe used a read-write shared memfd mapping.
The compositor maps its snapshot read-only and the copier holds a
separate writable mapping. The [worker experiment](#host-import-and-full-image-decision)
separates access through those mappings. Shader sampling and presentation
remain unverified.
Linux [udmabuf](https://github.com/torvalds/linux/blob/master/drivers/dma-buf/udmabuf.c)
rejected unsealed inputs. Even with sealed storage, successful Vulkan
binding produced inconsistent readbacks in the exploratory probe. The
cause is unresolved. Reopen that alternative only with a reproducible
need and byte-exact results under explicit synchronization.

1. **Check worker-filled staging first.** Prove the isolated process can
   map only its assigned allocation, write the rows and make them visible
   to the GPU without a device handle, access to unrelated allocations or
   another copy. A mapped pointer in the compositor alone cannot establish
   this. Verify CPU reads for scene and cursor use. Record the sharing and
   cache synchronization mechanism or rule out the candidate.
2. **Check host-memory import.** Query transfer-source support, pointer
   and size alignment and compatible host-visible memory types. Compare
   anonymous memory with the worker's actual shared memfd on each driver.
   [KWin reported AMD restrictions on file-backed imports](https://zamundaaa.github.io/wayland/2026/05/06/making-wl-shm-fast.html).
   [Asteroidz also encountered file-backed memory restrictions](https://github.com/asteroidzman/asteroidz/commit/4b165bca15159085dd62b7baa7fd34bdea5baa4a).
   A successful anonymous allocation alone cannot qualify the worker.
   Follow the [Vulkan host pointer rules](https://docs.vulkan.org/refpages/latest/refpages/source/VkImportMemoryHostPointerInfoEXT.html)
   for the worker's separate mapping. Keep the mapping valid through
   import destruction. If the import must retire before the next worker
   write, include reimport in the cost. In an isolated fixture verify a
   fresh ordinary allocation on the same instance after a refused import.
   [A report on NVIDIA 610.57.04](https://forums.developer.nvidia.com/t/vulkan-one-refused-vk-ext-external-memory-host-import-makes-every-later-vkallocatememory-on-the-vkinstance-fail-610-57-04/385900)
   describes subsequent allocation failures. Record driver versions and
   reject a configuration that leaves the instance unusable.
3. **Verify ownership and pixels.** Keep client pages out of GPU imports.
   Preserve client release once the worker has finished reading. Keep
   each published slot immutable and charged until its last CPU and GPU
   readers retire. Never recycle a slot while a cancelled writer can
   still touch it. Validate every byte across changing generations,
   then compare sampled pixels and captures
   against the CPU reference for tight and padded rows, arbitrary X and
   premultiplied alpha. Exercise coalescing, cancellation, rejected
   submission, teardown and device loss. Reject stale or partial images,
   early slot reuse and leaked charges.
4. **Compare full frames.** Repeat the [paired workload](#paired-uploads)
   with the same unsealed client, worker, texture format and draw sequence.
   Pair each viable candidate with Graphite staging. Separate first
   allocation and import from reuse. Report CPU copies and time, GPU
   transfer and dependent drawing, peak retained bytes, release and input latency,
   readiness, actual flips within one refresh and misses per GPU.
   Include the resident control and sustained updates without input.
5. **Exercise buffer turnover.** [Dye's experiment](https://github.com/1ay1/dye/commit/43f586e8253800e11d284e32d7a0b915f297caee)
   reduced isolated upload time but increased CPU use with busy terminals.
   Compare repeated use of one buffer with rotating pools, multiple busy
   terminals, resize and allocation churn. Track total system CPU, cache
   misses and memory bandwidth alongside presentation and input tails.
   Record unavailable counters. Repeat without profiling for acceptance.
6. **Decide before optimizing sparse uploads.** Apply the
   [adoption rule](#adoption-record) to the integrated comparison.
   Require correct pixels and bounded lifetimes without synchronous
   waits. Graphite accepts no external commands, so transfers beside it
   may add one submission per frame, holding all of that frame's
   transfers. Retain Graphite staging if neither candidate
   qualifies.

#### Worker-filled Vulkan staging feasibility

A dedicated Vulkan allocation can hold the snapshot on the RTX 4070 Ti
and RTX 4090 with NVIDIA 620.73.04. Keep Graphite staging in production.
The isolated copy is competitive with a memfd only while the copier
retains its mapping. See the [turnover comparison](#host-import-and-full-image-decision).

The probe queried an exportable transfer source, dedicated the entire
allocation to one buffer and exported it through
[VK_EXT_external_memory_dma_buf](https://docs.vulkan.org/refpages/latest/refpages/source/VK_EXT_external_memory_dma_buf.html).
This exports compositor storage without `udmabuf`. Require an exact
extent for this experiment. The device-local host-visible type exported
33,554,432 bytes for 33,177,600 bytes of pixels and was excluded at 4K.
Use host-visible, coherent, cached memory. The uncached system memory
type took about 42 ms even for a packed 4K copy.

The parent sent the unsealed source and one destination FD over the
[existing channel](../../bindings/wayland/Sources/WaylandSocketC/ShmProcess.c).
It bracketed the worker write and its own reads separately with
[DMA_BUF_IOCTL_SYNC](https://docs.kernel.org/driver-api/dma-buf.html),
retrying interrupted or temporarily unavailable operations. End the
write after acknowledgement or after reaping the failed worker. Cache
synchronization alone cannot exclude GPU access. The probe waited on a
test fence after every readback. Integration must use the renderer's
existing completion and retain the slot through its last CPU and GPU use.

With Vulkan validation enabled, alternate two independent buffers for
72 frames per size and device. Use random 64 KiB and 3840 × 2160 BGRA
data, packed rows and rows with 16 bytes of zeroed padding. Modify the
source after acknowledgement. Compare the read-only mapping, Vulkan
mapping and optimal BGRA8 image copied back to the CPU. Check the previous
slot after every switch. All 288 frames matched byte for byte. Four
truncated inputs went unacknowledged and were discarded before submission.
A fresh copier recovered each time. The only CPU copy on the path to the
image was the worker write. Reference copies and readback belong to the test.

Median 4K request through acknowledgement in ms, excluding DMA-BUF
synchronization, GPU work and verification. Discard the first four of
each 36 frames, leaving 16 per layout. A separate helper filled the
memfd first. These timings measure storage cost, without Graphite.

| Destination policy | 4070 Ti packed / padded | 4090 packed / padded |
| --- | ---: | ---: |
| Reused memfd during two-worker rotation | 1.86 / 3.04 | 1.83 / 2.92 |
| Two Vulkan slots, one copier assigned to each | 1.85 / 2.97 | 1.73 / 2.98 |
| One copier dropping the previous slot on switch | 6.98 / 9.82 | 6.89 / 9.73 |
| Separate probe unmapping before every acknowledgement | 6.89 / 9.86 | 6.93 / 9.94 |

The [copier](../../bindings/wayland/Sources/WaylandShmWorker/Worker.swift)
normally caches two writable destinations. Simply alternating tokens
left both mapped. With exclusive assignment or an ordered drop on each
switch, checks of the copier's descriptors and mappings after each fill
found one writable shared mapping matching the assigned allocation, no
extra descriptors above the channel and no GPU device or Vulkan mappings.
The separate unmap probe left zero writable shared mappings at inspection.
These checks cover what the parent grants. They do not sandbox a process
against opening devices itself. A retained mapping remains writable after
acknowledgement. Never dispatch another write until all readers retire.
Reopen integration only with bounded worker and slot counts, safe
reassignment and enough reuse under contention to preserve the saving.

Record PCIe generation, width and power state with device timestamps.
In a repeat with two copiers, then one, then two again, the 4070 Ti
upload and readback medians rose from 4.99 and 4.91 ms at Gen 4 ×4 to
39.65 and 38.89 ms at Gen 1 ×4. The slow round trip persisted after
restoring two copiers. The 4090 also changed link states. Match link
conditions before attributing transfer changes to the worker. The
blocking diagnostic did not exercise shader sampling, recorder ordering,
concurrent GPU readers or presentation.

Local probe sources, results and clock samples are in
`.nucleus/wayland-reference/worker-stage-1/evidence.tar.gz`
(SHA-256 `0bb5fbe5a1c3a801c51a6916dba43a916351215aed855561e1b7e34e503ae085`).

#### Host import and full-image decision

**Keep Graphite as the control.** Reject host import on the RTX 4070 Ti
and RTX 4090 with NVIDIA 620.73.04. Continue [worker-filled staging](#protected-reuse-and-native-sampling).
The costs below are paired CPU-side intervals. The probes waited for
readback to check correctness. They cannot establish a change in presentation time.

**Host-pointer failure.** Both devices advertised transfer-source import,
4,096-byte alignment and memory type bits `0xc`. Type 3 was host-visible,
coherent and cached. Anonymous and read-write shared memory imported at
64 KiB and 4K. A read-only shared mapping of a size-sealed snapshot passed
the pointer query but `vkAllocateMemory` returned
`VK_ERROR_OUT_OF_DEVICE_MEMORY` for 64 KiB.

Repeat eight times per GPU without validation, creating a fresh logical
device per trial. Before each refusal, an ordinary 1 MiB device-local
allocation and second device worked. Immediately afterwards, the ordinary
allocation failed in 6/8 trials on the 4070 Ti and 8/8 on the 4090. Creating
a second device failed in all 16. An allocation on the first device after
that attempt succeeded in all 16, as did allocation on a replacement
device after teardown. This reproduces collateral failures without
establishing permanent instance failure. Never probe by attempting the
read-only import on a live renderer.

**Read-write experiment.** Use one shared read-write parent mapping for
the imported pointer, replacing the normal read-only view only in the
fixture. Round both the sealed file extent and allocation up to alignment.
For 1919 × 1079 BGRA, 8,282,404 bytes of pixels needed an 8,282,416-byte
buffer allocation before rounding to 8,286,208. Check the tail stays zero.
Keep the worker's distinct alias idle throughout import under the
[host-pointer access rules](https://docs.vulkan.org/refpages/latest/refpages/source/VkImportMemoryHostPointerInfoEXT.html).
Import after acknowledgement and free after GPU completion before the next
write. Repeated GPU reads use one import. A new worker write requires
retiring that import first.

With validation enabled, test 48 generations each at 64 KiB, 1919 × 1079
and 3840 × 2160 per device. Repeat the first GPU read at each size.
All 294 optimal-image readbacks matched the reference after client mutation.
Include packed and padded rows. In a separate run without validation,
alternate which operation runs first on the same pixels. Compare creating,
querying, importing, binding and retiring the transfer buffer with the
[bridge's updateBGRA](../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
on a reused texture. Exclude submission, waits and byte checks. Retain
12 of 16 samples per policy after four warmups. Medians in ms at 4K
include retirement in the import column. Retirement may occur off the
critical path.

| Snapshot | 4070 Ti Graphite / import | 4090 Graphite / import |
| --- | ---: | ---: |
| One reused slot | 2.01 / 2.78 | 1.98 / 3.34 |
| Two rotating slots | 2.03 / 3.59 | 1.98 / 3.56 |
| Fresh slot each frame | 2.39 / 4.53 | 2.26 / 4.68 |

**Worker-filled staging under turnover.** Give each simulated client one
unsealed 4K source and two alternating snapshots. Issue packed full-image
jobs serially in round-robin order with four copiers per implementation.
Assign memfd jobs by client modulo four and dedicated Vulkan jobs by slot
modulo four. Drop the old Vulkan mapping on reassignment. Alternate path
order each rotation. Check every memfd and all 384 Vulkan image readbacks
against the source. Inspect each direct writer after completion for one
assigned writable mapping. Discard two rotations or eight frames,
whichever is larger, from each set of 48. Compare medians of the sum of
worker round trip and Graphite staging with direct fill including DMA-BUF
synchronization. These costs occur at different points in a real frame.

| Clients | Samples per GPU | 4070 Ti Graphite / direct ms | 4090 Graphite / direct ms |
| ---: | ---: | ---: | ---: |
| 1 | 40 | 3.98 / 1.85 | 3.90 / 1.81 |
| 2 | 40 | 4.06 / 2.10 | 4.14 / 2.03 |
| 4 | 32 | 4.10 / 7.23 | 4.12 / 6.96 |
| 6 | 24 | 8.95 / 8.33 | 8.93 / 8.41 |

At four clients the control kept both destinations per copier. Direct
staging had to switch on every job. Median copier CPU rose from 2.01 to
7.06 ms on the 4070 Ti and 2.03 to 6.90 ms on the 4090. At six clients
the control also lost mapping reuse. This is a scheduling model. Real
terminal load, resize, system CPU, memory bandwidth, input and flips remain
integration checks. Hardware cache counters were unavailable.

The current Graphite recorder accepts a pixmap and owns the transfer
buffer. Its Vulkan buffer API has no external buffer wrapper. A separate
queue submission would violate the [adoption rule](#adoption-record).
Test bounded exclusive reuse and an ordered transfer in one submission
in the [native fixture](#protected-reuse-and-native-sampling). Require
safe failure recovery and competitive lifetime cost before reopening
host import. Keep `udmabuf` deferred.

Local fixtures, Collider records and results are in
`.nucleus/wayland-reference/host-import-1/evidence.tar.gz`
(SHA-256 `966e7fbb880278001f4b815d46570ea55bf60674a1ae22f060ecbf0c2a81967c`).

#### Protected reuse and native sampling

Continue worker-filled Vulkan staging. The earlier four-client regression
depended on discarding the old mapping at each switch. Preserve the
[existing bound](../desktop/wayland/swift-wayland-architecture.md#shm-snapshot-ownership)
of two dedicated destinations per copier. In the isolated fixture map each
with `PROT_NONE`, enable writing only for the assigned copy and restore
`PROT_NONE` before acknowledging it. Fail the job if either change fails.
Keep the source reader unchanged. The worker still holds both mappings.
This prevents an accidental stale pointer access between jobs. A process
able to call `mprotect` can restore access. Require retirement on eviction
and migration and retain the parent’s exclusive slot lease through the
last reader. Protection does not replace synchronization or sandboxing.

**Four-client comparison.** Route both slots of each client to the same
copier in all three cases. Use separate allocations for each path. Run
eight rotations of eight packed 4K frames per GPU, discard two and
exercise all six path orders over the rest. Compare worker round trip
plus Graphite staging against worker round trip with DMA-BUF write
synchronization, excluding GPU submission and verification. The last
column is the median of per-frame differences. All times are in ms.

| GPU | Graphite | Drop previous mapping | Protected reuse | Graphite minus protected |
| --- | ---: | ---: | ---: | ---: |
| RTX 4070 Ti | 5.07 | 7.89 | 2.93 | 2.13 |
| RTX 4090 | 4.91 | 7.52 | 2.98 | 1.85 |

Protected reuse beat remapping in 96/96 measured comparisons and Graphite
in 43/48 and 45/48 respectively. Inspections after protected writes found
the assigned mapping inaccessible and no writable shared mappings. All
256 direct GPU readbacks matched, including warmups. Background load
varied, so compare paths within this run. A separate 1/2/4/6-client sweep
passed 384 readbacks. With six clients the median direct worker interval
reached 8.55 and 8.80 ms respectively. Keep contention and source
turnover in scope. The fixture pins clients to copiers. The
[scheduler comparison](#idle-worker-selection) allows migration.

**One submission.** On both GPUs with validation enabled, transfer to
optimal BGRA8, transition to shader read, fetch every texel in a compute
shader and store RGBA8. Alternate arbitrary X with alpha forced to one
and premultiplied alpha with all channels preserved. Include verification
readback in the same command buffer. Reuse two slots only after their
own fences complete. The first 48 changing images per GPU passed byte
comparison after overwriting client storage. No previous fence remained
pending by the next submission in that run.

To test overlap, prefill the input and change a generation marker on
each frame. Submit pairs before waiting for test readback. The first
fence was unsignaled at the start of all 48 second fills and at the
end of 47 across both devices. All 96 outputs matched. This shows an
outstanding submission during a worker write to a different slot.
The fence covers readback too. It cannot locate the GPU operation in
flight. No wait or extra submission separated upload and shader use.
This offscreen test omits composition, Graphite interoperation and flips.

Local probe sources, results and Collider inputs are in
`.nucleus/wayland-reference/worker-stage-2/evidence.tar.gz`
(SHA-256 `93861dae23eb5c9a6f3940c9ffb4f663ba4fbd25a10bca47c62c0a1f5f09fedb`).

#### Idle worker selection

Use the [real scheduler](../../bindings/wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
with four readers and one unsealed 3840 × 2160 pool per client. Retain
each current image until its successor arrives. Submit each client in
turn or queue the whole group, rotating the first client each round.
Time admission through actor delivery, including the harness polling
interval of 25 µs. Discard four of 24 rounds. Compare last-idle assignment
with preferring the last client of an idle worker. Keep the order of
eligible jobs fixed.

Median ms per snapshot on the RTX 4090 workstation follow. The first
pair uses the production memfd destination. The second uses protected
exported Vulkan storage. Both stop before GPU submission or Graphite
staging. Compare assignments within each pair. These separate runs
cannot rank the two upload paths.

| Clients | memfd last idle | memfd preferred | Vulkan last idle | Vulkan preferred |
| --- | ---: | ---: | ---: | ---: |
| One | 1.39 | 1.46 | 1.60 | 2.14 |
| Two alternating | 7.21 | 2.10 | 7.85 | 2.48 |
| Four alternating | 7.99 | 2.07 | 8.23 | 2.38 |
| Two concurrent | 6.67 | 3.45 | 7.29 | 3.98 |
| Four concurrent | 9.60 | 7.03 | 9.92 | 7.54 |
| Six concurrent | 11.68 | 11.57 | 11.42 | 11.90 |

Last-idle assignment sent all alternating jobs to one copier, replacing
its single source and displacing destinations. In four-client batches
56 of 80 memfd and 61 of 80 Vulkan deliveries changed the destination's
reader. The preference reduced both counts to zero. Median time to begin
the fill stayed below 0.02 ms for those batches. Repeating with a height
change, held prior images and cancellation reduced both migration counts
to zero across 77 measured deliveries per path. No six-client latency
gain is established. The hint records the client, not actual mapping
residency. Keep the worker bound and allow immediate spill.

In a separate validation run, queue six clients, vary the height between
1080 and 2160, retain older images and cancel three of 144 jobs. Overwrite
the client generation marker after delivery. Hold each snapshot through
its own fence, poll completion and compare every output pixel after
transfer and shader fetch in one submission. All 141 delivered XRGB
images matched. Up to six leases awaited checking. All storage, slot
and operation charges returned to zero. The actor checked readbacks
inline, so exclude this run from latency comparisons.

Local sources, logs and Collider inputs are in
`.nucleus/wayland-reference/scheduler-1/evidence.tar.gz`
(SHA-256 `ec3b1280bf2b36f72517db6731bc8da86c96e6042d2d24683460d80008c528ce`).

#### Migration and offscreen draws

On the RTX 4090, record the DMA-BUF inode, copier PID, mapping token,
write permission interval and unmap time. Include 24 batches per case.
With four clients the copiers mapped four sources and eight destinations
for 96 writes. With six clients they mapped 66 sources and 79 destinations
for 144 writes. Median copier CPU per write grew from 7.20 to 9.83 ms.
In another six-client run vary height, retain old snapshots, cancel
three jobs and stall a copier for 20 ms after each half-height reply.
That run executed 143 writes and delivered 141 images.

Across the two six-client runs, all 123 changes of copier followed
revocation of write access. Eight new writes started before the old
mapping was removed. The old mapping had `PROT_NONE`. A drop packet
does not prove an unmap on another channel. Never rely on it for an
exclusive handoff.

Compare two ways to keep each allocation on one copier. Replace the
backing on migration and always refill all rows. Alternatively retain
one retired allocation per copier and reuse it on a size match after
the final reader releases it. No allocation crossed copiers in either
run. Median delivery for six concurrent 4K clients after four warmups
was 11.70 ms with protected migration, 21.11 ms with replacement and
15.93 ms with a reserve. The reserve served 52 of 82 replacements and
held up to 132,710,400 extra bytes. Different assignment histories and
the fixture's allocation lock affect these times. The reserve was
outside the display budget. Do not adopt it without charging all live
storage, bounding retirement and proving a gain under contention.

**Graphics check.** Render one 4K XRGB texture through a scissor inset
by eight pixels over a cleared attachment. Alternate pairs of changing
and resident draws. Change a marker inside the window, overwrite the
client marker after delivery and check every output pixel including
the border. Use the same real scheduler and snapshot lifetime for both.
Record the transfer when needed, transition, draw and verification
readback in one submission. Poll the fence before releasing the lease.
Take GPU timestamps around the commands through the draw, excluding
the readback. Discard four of 40 turns per client.

| GPU | Clients | Resident median ms | Transfer and draw median ms |
| --- | ---: | ---: | ---: |
| RTX 4090 | 1 | 0.027 | 1.503 |
| RTX 4090 | 6 | 0.048 | 1.859 |
| RTX 4070 Ti | 1 | 0.044 | 5.060 |
| RTX 4070 Ti | 6 | 0.081 | 5.071 |

All 560 frames passed with validation enabled. Another 280 passed
with the per-copier reserve on the RTX 4090, including 91 reserve hits.
Use the separate retirement run for peak reserve size. The combined
draw harness shared a peak counter between pending checks and spare
allocations. This test owns a separate Vulkan device and omits output
conversion, Graphite and KMS. Avoiding CPU staging still leaves a
substantial transfer on the four-lane RTX 4070 Ti.

Local sources, logs and Collider inputs are in
`.nucleus/wayland-reference/scheduler-1/handoff.tar.gz`
(SHA-256 `c7f8254345f7f785246d2971dac1ad0eaae62562bcdda500f7f0ac0f7a5625c5`).

#### Worker-owned staging

Each storage thread owns the allocations its copier fills. Bind storage
when a job reaches a worker, never at admission. A snapshot leases the
allocation and its final CPU or GPU reader returns it to that thread.
Charge the client's share at admission and release it when the lease
ends. Keep the display's reservation while the allocation idles. Evict
idle storage before refusing a client that is within its own limit.
A copier maps only its own thread's allocations, so no mapping changes
process. Idle storage holds another connection's stale pixels and never
leaves the compositor without a complete overwrite or a row list.

Use the [real scheduler](../../bindings/wayland/Sources/WaylandServer/WaylandShmWorkers.swift)
with four workers and one unsealed 3840 × 2160 pool per client on the
RTX 4090 workstation. Queue every client each round and rotate the
first. Run 28 rounds per case, discard four and repeat the whole matrix
three times in rotating policy order. Time admission through actor
delivery. Stop before GPU submission. The first value in each pair is
the sealed memfd and the second is protected exported Vulkan storage.
Counts are per 144 measured deliveries.

| Six concurrent 4K clients | Median ms | Mappings moved | New allocations |
| --- | ---: | ---: | ---: |
| Protected migration | 10.34, 10.82 | 90–94 | 0 |
| Replace on migration | 16.62, 17.22 | 0 | 92–96 |
| One reserve per copier | 12.82, 14.33 | 0 | 29–35 |
| Owned, one idle per worker | 11.38, 10.86 | 0 | 40–42 |
| Owned, two idle per worker | 9.07, 8.57 | 0 | 5–6 |
| Owned, three idle per worker | 8.73, 8.56 | 0 | 2–4 |

Three idle allocations per worker removed migration and nearly all
allocation. The remaining few follow a burst that leaves one worker
short while another holds idle storage. One idle allocation churns.
Median copier CPU per fill fell from 8.39 and 9.16 ms to 6.92 and 6.38.
The same matrix covers the other loads. All values are median ms.

| Load | Migration | Owned, three idle |
| --- | ---: | ---: |
| Four clients | 7.37, 6.87 | 7.42, 6.86 |
| Six clients | 10.34, 10.82 | 8.73, 8.56 |
| Readers holding two older images | 10.12, 10.29 | 8.98, 8.42 |
| Three client buffers in rotation | 10.75, 11.28 | 9.21, 8.84 |
| Height changes, cancellation and 20 ms stalls | 11.93, 12.66 | 10.36, 11.02 |
| Two clients resizing every round | 11.05, 11.90 | 11.96, 12.76 |

Continuous resizing is the one loss. Storage matches by exact size, so
each new height allocates on every worker that serves it: 65–68
allocations against 48. Peak display charge rose from 380 to 570 MiB
with six clients and from 759 to 949 MiB with lagging readers. Idle
storage reached its bound of twelve images, 380 MiB. Live storage never
exceeded the charge. Every storage, slot and operation charge returned
to zero and every delivered image passed its pixel check. Write
protection costs the sealed memfd 0.2 to 0.7 ms per fill once a mapping
is fully populated. Unprotected owned storage delivered six clients in
8.25 ms.

**Row repair.** A repair needs the one allocation that holds the
client's earlier image. Strict ownership makes its worker the only
place to run. Change 64 of 2160 rows per round for six clients, then
for three clients beside three that replace the whole image. Repaired
counts are out of 432 and 216 deliveries.

| Policy | Sparse ms | Repaired | Mixed, repairing clients ms | Repaired |
| --- | ---: | ---: | ---: | ---: |
| Protected migration | 0.86, 0.93 | 432, 432 | 1.84, 1.94 | 216, 216 |
| Owned | 2.41, 1.69 | 248, 243 | 4.26, 2.43 | 121, 119 |
| Owned, wait for the owner | 1.17, 0.77 | 428, 425 | 4.52, 2.08 | 139, 166 |
| Owned, wait, then move the repair | 1.19, 1.02 | 432, 424 | 2.97, 2.82 | 206, 208 |
| Owned, changed rows only | 0.70, 0.57 | 432, 432 | 2.20, 1.25 | 216, 216 |

The wait holds a repair for up to 2 ms while its owner finishes a read
of at most 8 MiB. It recovers a sparse desktop. It fails beside
full-image clients because a 7 ms read occupies the owner and another
client's read overwrites the base. Waiting 4 ms behind any read kept
188 and 176 repairs and delayed the rest. Moving a repair after the
wait kept most of them and brought back seven cross-copier mappings
per 144 deliveries. Reject both. A lost repair costs a 7 ms read where
a kept one costs about 1 ms.

The last row removes the dependency. Staging holds only the rows that
changed since the last delivered generation. The consumer keeps the
complete image. Any storage on any idle worker serves the job and it
reads 64 rows where a repair of a two-generation-old slot reads 128.
Full-image clients beside it delivered in 6.36 and 5.78 ms against 7.90
and 9.20 with migration. The fixture checks only the delivered rows
there. A resident texture is that consumer. Graphite's upload needs a
complete image, so production keeps client-keyed slots until the
native path replaces it.

Two repetitions of the Vulkan half on the RTX 4070 Ti agree. Six
clients delivered in 8.83 ms with owned storage against 11.33 with
migration, 18.88 with replacement and 15.61 with the reserve. Row lists
delivered sparse updates in 0.63 ms against 1.07 and kept 144 of 144
beside full-image clients, whose median fell from 9.33 to 5.97 ms.

**Graphics check.** Repeat the [clipped draw](#migration-and-offscreen-draws)
with owned storage and validation enabled. Hold each lease through its
own fence, then return the allocation to its worker. All 280 frames on
the RTX 4090 and 560 on the RTX 4070 Ti matched every output pixel. No
fill changed copier. Six clients drew 240 frames from 15 or 16
allocations with at most 531 MiB live under a 597 MiB charge. This
check delivers complete images on a separate device. It omits row
lists, Graphite and KMS.

Local sources, logs, analysis scripts and Collider inputs are in
`.nucleus/wayland-reference/ownership-1/evidence.tar.gz`
(SHA-256 `6af15f01135f4c8579c6c19e0ea7591499ea2da2062e528be894901e57313a82`).

**Decision.** Use worker-owned staging with three idle allocations per
worker for the native path. Do not migrate mappings, wait for an owner
or keep repair bases in staging. Deliver a complete image or a row list
against the texture's accepted generation, and fall back to a complete
image on uncertain history. Reopen the idle bound if resizing or a
burst of new sizes dominates a real trace. Keep protection for exported
storage, where it costs nothing measurable.

[Native frames on the compositor device](#native-frames-on-the-compositor-device)
carries this staging onto the device owner's queue.

#### Native frames on the compositor device

A temporary probe draws one client texture with raw Vulkan commands on
the compositor's own device and graphics queue. It draws into the
scanout images the DRM presenter owns and reaches a virtual display
through the presenter's acquire, display copy, explicit fence and atomic
commit. The control registers the same image as an SHM surface on a
layer and renders it through the shipped Graphite path on the same
output. The scene is one opaque window over a cleared background.

Each native frame is one submission. It holds the transfer from
staging, when the image changed, and the draw, and it signals the
semaphore the presenter waits on. A storage thread fills exported
host-visible staging through its own mapping of the descriptor. Three
allocations rotate as leases. The device enabled no dynamic rendering
then, so the probe used a render pass and one framebuffer per scanout image.
Its shaders are assembled SPIR-V.

**Command cost.** Swift and C encode the same stream through the same
resolved function pointers. Swift writes C structures on the stack and
calls the function types directly. These are hand-written calls, not
the [generated wrappers](swift-vulkan-qualification.md#command-cost).
A recording sink hashed every argument of both streams and the
hashes matched for 1, 16 and 256 draws. Collider built the Swift with
`-O` and the C with `-Os`.

| Target and stream | Commands | Swift | C |
|---|---:|---:|---:|
| Counting sink, 1 draw | 16 | 20.8–21.5 ns | 20.0–20.3 ns |
| Counting sink, 16 draws | 76 | 87.6–96.2 ns | 100.5–102.9 ns |
| Counting sink, 256 draws | 1,036 | 1.11–1.20 µs | 1.38–1.40 µs |
| NVIDIA driver, 1 draw | 16 | 1.71–1.82 µs | 1.71–1.81 µs |
| NVIDIA driver, 16 draws | 76 | 2.41–2.55 µs | 2.38–2.54 µs |
| NVIDIA driver, 256 draws | 1,036 | 11.8–12.5 µs | 11.3–12.4 µs |

Each frame has a transfer with two barriers, a render pass and four
commands per draw. The recording sink cost 26 to 35 ns per command in
both languages, within 2.4%. Swift allocated nothing through the sinks.
The driver allocated three times per command buffer for both encoders.
A frame's encoding costs the driver's time, about 12 ns per command.

**Scanout.** Under the validation layer, eighteen captured frames
alternated the two paths on one 1024×768 output. The display
controller's writeback matched every pixel of the thirteen native
frames: a complete 800×600 image, six row lists transferred into the
resident texture, and moved windows, from both encoders. Each staging
allocation held only its listed rows over stale content. Graphite's
five frames matched within one code. Its output differs from an
eight-bit source by one code in places. The layer reported no errors
and no warnings. The check passed twice on the RTX 4090 and four times
on the RTX 4070 Ti.

**Leases.** A staging lease retired when its frame's page flip
completed. The flip waits on the frame's fence, so it proves the
transfer ran. No flip preceded its frame's submission fence in any run.
A timing run retired between 641 and 1,281 leases with at most two
outstanding, and all three allocations returned idle.

**Costs.** Medians of 150 frames per loop on the RTX 4090, with a
3840×2160 texture on a 1024×768 output, over two runs of two loops
each. Main is main-actor time from frame start through the KMS commit.
Rendered is frame start to the signalled fence of the display copy.
Fill is the storage thread's copy before the frame starts. The row
that fills between frames comes from one run.

| Frame | Path | Main | GPU | Rendered | Fill |
|---|---|---:|---:|---:|---:|
| Window moves | Graphite | 0.14–0.16 ms | 0.022–0.023 ms | 0.34–0.37 ms | |
| Window moves | Native | 0.04–0.06 ms | 0.007–0.008 ms | 0.22–0.27 ms | |
| Complete image | Graphite | 2.02–2.05 ms | 1.44–1.47 ms | 3.59–3.73 ms | |
| Complete image | Native, fill during transfer | 0.07–0.08 ms | 2.75–2.88 ms | 3.00–3.14 ms | 2.67–2.69 ms |
| Complete image | Native, fill between frames | 0.07–0.08 ms | 1.47 ms | 1.72 ms | 1.83–1.86 ms |
| 64 rows | Native | 0.05–0.06 ms | 0.08 ms | 0.32–0.34 ms | 0.10–0.12 ms |

Graphite copies the image on the main actor while recording. The native
path leaves that copy to the storage thread. The transfer itself costs
the GPU the same on both paths. Staging is system memory, so a fill
that overlaps the previous frame's transfer contends with it for memory
bandwidth and both take longer. Graphite has no row transfer on this
path. The control excludes the worker copy production makes before
Graphite's upload.

**Performance regime.** On a 4096×2160 output, light frames ran in two
regimes several times apart that persisted for seconds. The virtual
display lists no 3840×2160 mode. Across four runs, loops of light
native frames finished 5.6 to 7.6 ms after frame start in 47 of 64
loops and 1.6 to 2.2 ms in the rest. Graphite's light loops finished in
1.8 to 2.2 ms in 20 of 24 and 9.1 to 9.6 ms in four. Measured GPU time
for identical commands rose with it, from 0.2 to 1.4 ms. Clock samples
every 250 ms showed the GPU between 0.3 and 2.8 GHz during these runs
and did not separate fast loops from slow ones. The
[lease check](#a-shared-texture-beside-graphite) does. No loop was
slow on the 1024×768 output. Loop order was fixed, so these counts
confound the path with the state the preceding loop left.

Alternating the paths frame by frame removes that confound. Two runs
of two loops, with the 3840×2160 texture on the 4096×2160 output:

| Frame | Path | Main | GPU | Rendered |
|---|---|---:|---:|---:|
| Window moves | Graphite | 0.15–0.17 ms | 0.30–0.63 ms | 1.91–2.25 ms |
| Window moves | Native | 0.06–0.07 ms | 0.09–0.19 ms | 1.61–1.69 ms |
| Complete image | Graphite | 2.29–2.32 ms | 1.75–2.03 ms | 5.58–5.71 ms |
| Complete image | Native | 0.12–0.14 ms | 1.63–1.66 ms | 3.13–3.20 ms |

With an 800×600 texture the second loop of each kind fell in the slow
regime for both paths in both runs. A moved window rendered in 6.4 ms
natively against 9.4 to 9.7 ms and a changed image in 6.7 to 6.8 ms
against 9.7 to 9.9 ms. In the same
regime the native path costs less on every measure. Alone under a light
load it sat in the slow regime more often and then finished later than
Graphite did in the fast one.

Two repetitions on the RTX 4070 Ti agree and showed one regime on the
4096×2160 output. Frame by frame, a moved window took 0.07 to 0.11 ms
of main-actor time and 0.19 to 0.40 ms of GPU time natively against
0.17 to 0.27 ms and 0.65 to 1.31 ms, and rendered in 5.75 to 5.95 ms
against 6.30 to 6.96 ms. A changed 4K image took 0.12 to 0.17 ms of
main-actor time against 2.34 to 2.61 ms and rendered in 10.8 ms against
13.4 to 13.6 ms, with 5.18 and 5.63 ms of GPU time. A 64-row transfer
rendered in 5.9 ms. On the 1024×768 output this GPU's light frames
rendered 0.7 to 4.4 ms after frame start on both paths, so those loops
carry no comparison.

**Prerequisites found.** Graphite accepts no external commands in its
submission, so a native frame is its own submission on the queue. The
presenter stamps a frame with Graphite's last submitted serial, and the
completed serial advances only from Graphite's callbacks. Native
submissions need serials and completion in that ledger before leases
and frame resources can retire outside the page flip. The device now
requires dynamic rendering, and the [composer](#composition-encoders)
builds its shaders and counts its own completions. The [submission gate](rendering-plan.md#phase-3--own-submission-and-native-output)
checks these requirements on the complete path.

This check covers one opaque window. It omits blending, clips, rounded
corners, effects, colour conversion, several windows, real display
timing and input latency. The storage thread stands in for a copier
process, which [worker-owned staging](#worker-owned-staging) covered.

Local sources, logs, clock samples, analysis scripts and Collider
inputs for this check and the next are in
`.nucleus/wayland-reference/native-1/evidence.tar.gz`
(SHA-256 `a6092bf85a2217825117648c7dd3bb5d5c0dfb98734d6f57bf503b1636cf32ce`).

**Decision.** Swift command encoding adds no measurable cost. Native
frames present, capture and alternate with Graphite on the production
device and queue. The measured gain is in uploads: a 4K image leaves
the main actor and a row list replaces a complete image. Composition of
one window gains about 0.1 ms of main-actor time. Keep Graphite for
composition.

[A shared texture beside Graphite](#a-shared-texture-beside-graphite)
tests the upload alone and identifies the regime.

#### A shared texture beside Graphite

The same probe transfers into its texture and Graphite draws the
window from it. The compositor creates the texture, fills its first
image and wraps it for Graphite in the sampled layout. Each later
transfer is its own submission ahead of Graphite's frame on the same
queue and returns the texture to that layout. The layer's content damage
covers the transferred rows. Graphite keeps the whole frame.

**Pixels.** Under the validation layer, twelve captured frames per run
matched the texture's expected content within Graphite's one code.
They covered the texture without a transfer, six row lists and two
complete images under a still window with only those rows damaged, row
lists under a moving window, and three alternations with Graphite's own
SHM upload on the same surface. All twelve leases retired at their page
flips and no flip preceded its transfer's fence. The layer reported no
errors and no warnings. Three runs passed on the RTX 4090 and one on
the RTX 4070 Ti.

**Costs.** Graphite's upload and the shared texture alternate frame by
frame on the RTX 4090, with a 3840×2160 texture on the 4096×2160
output. Medians of 150 frames per loop over 27 loops for a complete
image and 3 for rows, in the fast regime. Both paths damage only the
64 rows in the last pair and Graphite still uploads the complete image.

| Frame | Path | Main | GPU | Rendered |
|---|---|---:|---:|---:|
| Complete image | Graphite upload | 2.16–2.30 ms | 1.71–2.09 ms | 5.32–5.84 ms |
| Complete image | Shared texture | 0.27–0.36 ms | 1.78–2.14 ms | 3.30–3.73 ms |
| 64 rows, still window | Graphite upload | 1.97–2.06 ms | 1.87–2.49 ms | 5.32–6.17 ms |
| 64 rows, still window | Shared texture | 0.19–0.23 ms | 0.52–0.56 ms | 2.09–2.22 ms |

Encoding and submitting the transfer took under 0.03 ms. The complete
transfer took 1.47 to 1.50 ms of the GPU time and the rows 0.07 to
0.09 ms. The storage thread's fill took 1.84 to 1.98 ms and 0.06 ms
before the frame. Drawing the shared texture without a transfer cost what
Graphite's resident image costs. On the RTX 4070 Ti twelve pairs put a
complete image at 0.27 to 0.38 ms of main-actor time against 2.2 to
2.6 ms, with 5.6 ms of GPU time on both, and rendered it in 11.2 ms
against 13.3 to 13.7 ms.

**Performance regime.** The slow regime is the GPU's idle performance
state, which [input and GPU performance](#input-and-gpu-performance)
measured through the then-current path. The probe ran light loops
with the former performance lease released, held and released again.
On an idle RTX 4090, 8 of 48 light loops without the lease rendered in
6.7 to 10.2 ms and the rest in 1.6 to 2.4 ms. None of 24 did with it
held, at 1.7 to 2.2 ms. Every sample under the lease showed 900 MHz
graphics, 5001 MHz memory and 16 GT/s. Without it the clocks ranged
from 255 to 2805 MHz and the link dropped to 5 GT/s. Complete-image
pairs stayed fast in all 18 loops across the three states. In one
earlier run five of eight complete-image loops ran slow: 17.6 to
17.9 ms through Graphite and 15.6 to 15.9 ms through the shared
texture. The shared texture led in both regimes.

Other work on the GPU sets the state. While a browser decoded video on
the same RTX 4090 it held 2535 MHz in all 762 samples, all 42 loops
were fast and the lease changed nothing. Record the desktop's own GPU
use with every comparison on a GPU that also drives a display.

The lease cost the RTX 4070 Ti performance. Left alone the driver ran
this load at 10501 MHz memory. Under the lease the memory clock stayed
at the 5001 MHz floor. Light Graphite frames took 1.29 to 1.31 ms of
GPU time in 7 of 8 loops against 0.64 ms in all 8 without it, and a
64-row transfer with its frame 1.14 to 1.15 ms against 0.63 to
0.65 ms. On the RTX 4090 light Graphite frames took 0.59 to 0.63 ms
under the lease against 0.29 to 0.31 ms at the driver's best. The
former policy locked a range from the floor to the maximum. The
driver stayed at the floor for this load.

About 5.6 ms of every frame on the RTX 4070 Ti, and the larger part of
the slow regime on the RTX 4090, is the copy to the virtual display
across the PCIe link. A directly driven display has no such copy. Its
slow state costs the GPU time alone.

**Decision.** Graphite samples a texture the compositor fills outside
it. Take client uploads to that path: worker-owned staging, a transfer
of a complete image or a row list ahead of Graphite's frame, and
content damage over the transferred rows. It adds one submission to a
frame that carries an upload. Graphite keeps composition.

#### Client uploads through the shared texture

The compositor uploads SHM client images through the shared texture.
The display takes each snapshot slot's memory from the renderer, so the
copier process writes a client image into exported Vulkan host memory.
A surface names the rows its upload changes against the image its
texture holds. It knows that image from the receipts of its earlier
uploads: accepted, refused or still pending. On uncertain history it
sends every row. The renderer keeps the newest upload per surface and
submits a frame's transfers together, once, ahead of Graphite's frame.
Graphite samples the texture. The surface publishes the transferred
rows as content damage, which stands while its layer shows the same
sample at the layer's own size.

A transfer retires by its own fence. Its staging lease returns when the
fence has signaled. A texture is destroyed after the last frame that
sampled it completes in the [serial ledger](../architecture/nucleus-runtime-architecture.md)
and no unfinished transfer writes it. The ledger numbers Graphite's
submissions only: a transfer numbered with its frame would release that
frame's resources when the transfer finished. A submitted transfer
stands whatever becomes of the frame after it.

Snapshot slots stay keyed by client and hold complete images, so
cursors and capture read them as before. Worker-owned pools with
row-only staging remain the next change, measured on their own. An
image whose stride leaves rows off a pixel boundary was packed on the
main actor into staging of its own. The copier now packs it. Graphite's
upload texture and the renderer's upload queue are gone.

A GPU test transfers complete images and row lists with padded strides
and reads the texture back through Graphite: unlisted rows persist,
row lists against a missing or resized texture are refused, XRGB reads
opaque and leases return at the fence. The session test repaints 64
rows of a 3840×2160 image and damages only those. Every one of 6,000
captures showed the band changed in one run of rows and nothing stale
after it changed back.

The session comparison drove one real SHM client on the virtual display
against `main`, alternating whole test runs. Each sample sends a key,
commits and captures. Medians follow, `main` first.

| RTX 4070 Ti, 3840×2160 | Complete image | 64 rows |
|---|---:|---:|
| Main-actor composition | 2.51–2.54 → 0.52–0.53 ms | 2.27–2.33 → 0.36–0.40 ms |
| Main-actor composition, 99th percentile | 4.79–4.86 → 0.80–0.82 ms | 2.9–3.6 → 1.4–1.5 ms |
| Frame start to rendered | 14.0 → 11.8 ms | 13.1 → 6.3 ms |
| Frame clock lead | 16.0–16.3 → 13.2–13.3 ms | 14.6–15.4 → 8.2–8.3 ms |
| Capture | 13.3–13.4 → 16.0–16.1 ms | 13.3–14.3 → 21.0 ms |

| RTX 4090, 3840×2160, 1,500 frames | Complete image | 64 rows |
|---|---:|---:|
| Copier, commit to frame request | 2.17 → 2.21 ms | 0.27 → 0.36 ms |
| Main-actor composition | 2.54 → 0.58 ms | 2.39 → 0.50 ms |
| Frame start to rendered | 5.94 → 3.99 ms | 5.87 → 2.23 ms |
| Frame clock lead | 8.43 → 7.78 ms | 7.71 → 5.17 ms |
| Capture | 14.8 → 16.7 ms | 15.3 → 18.8 ms |

Windows of 640×360 and 800×600 measured the same on both. Frames more
than 1 ms over the median main-actor time fell from 9 to 13 per 500
to 2 or 3: the [recording spikes](#observed-target-selection) were the
upload copy, and the lead shortened with no change to the estimator.
About 5.6 ms of every RTX 4070 Ti frame is the copy to the virtual
display.

That loop does not measure commit-to-presented fairly. Each commit
follows a capture, so the capture's end sets where in the refresh the
commit lands. On the RTX 4090 complete images presented 21.1 ms after
commit against 12.2 ms on `main`: 508 of 1,500 frames could have made
the refresh before on their own cost, against 78. A second test commits
at 25 evenly spread points of the refresh with no capture, 1,000 frames
each on the RTX 4090.

| Commit to presented | Complete image | 64 rows |
|---|---:|---:|
| A key before each commit, median | 19.4 → 16.1 ms | 17.4 → 12.8 ms |
| A key before each commit, 90th percentile | 26.1 → 23.0 ms | 24.1 → 19.3 ms |
| No input, median, two runs | 33.9, 44.0 → 25.2, 26.6 ms | 36.8, 37.4 → 17.5, 20.4 ms |

Without input the RTX 4090 idles in its [slow state](#a-shared-texture-beside-graphite)
on both paths: frames reached 35 ms from start to rendered at the 90th
percentile on `main` and 18 to 34 ms through the shared texture.

The state is the display's own too. On the machine's display at 120 Hz,
driven directly, the client committing 3840×2160 images with no input
took 10.2 ms of GPU time a frame and 270 of 500 frames missed their
refresh; after a key each time it took 1.9 ms and none missed.
The former policy extended the clock floor to sustained composition.
With it, the no-input commits on the virtual display
fell from 16.2 to 4.1 ms from start to rendered for complete images and
from 9.0 to 2.3 ms for changed rows, and misses from 197 and 216 of 500
to 0 and 2, the same as after a key. Power under a sustained client is
not measured.

Capture was slower by what the lead shortened, because a capture's
frame started at the frame clock's deadline, which moved later. A frame
wanted only for a capture now composes at once, at the output's pace
while nothing changes. On the RTX 4090 a capture of the 3840×2160
client fell from 16.7 to 7.1 ms after complete images and from 18.8 to
7.1 ms after changed rows, below the 14.8 and 15.3 ms it took before
this path. Frame cost and lead are unchanged.

About one session in a hundred ignores its stop for 20 s. The
compositor has finished by then: it logs its shutdown complete and the
renderer released, so the transfers' teardown is not what waits. The
session supervisor is. The session harness names the processes the
supervisor still holds when it happens.

The fixture, logs and scripts are archived locally in
`.nucleus/wayland-reference/native-2/evidence.tar.gz`
(SHA-256 `7496ee9724680c5380ab0a9032a317dd02a9df879fee4b48fafa96b151bc17ac`).

**Decision.** Adopted for SHM client uploads on Vulkan. It removes the
main-actor copy, transfers and redraws only changed rows, and adds one
submission to a frame that carries a transfer. Graphite keeps
composition.

**Open.** Several busy clients, continuous resizing and scrolling.
Worker-owned pools with row-only staging. A directly driven display
[fails with a sustained client](#sustained-full-image-commits-on-automatic-clocks).

#### Sustained full-image commits on automatic clocks

Does a client that keeps committing complete 4K images meet its refresh
without a clock floor? Run the [phase sweep](../desktop/compositor/compositor-hardware-qualification.md#wayland-phase-sweep-at-120-hz)
on the physical output. Sample clocks and link generation every 250 ms
and group each frame by the nearest sample.

```sh
collider test session-seat.linux-x86_64 --trace --filter commitPhasesOnTheOwnDisplay
```

The December 20 run at 051917 UTC used the RTX 4090 for rendering and
native AB30 scanout at fixed 3840×2160 120 Hz with driver 620.73.04,
shader conversion and no clock service. The link has 16 lanes. All 1,000
frames matched the trace with GPU and transfer timestamps. Each staged
33,177,600 bytes and damaged 8,079,360 pixels in ten operations. Decoder
use was zero and perf skipped 31 samples with no reported trace loss.

The unkeyed session missed 179 of 500 refreshes and the keyed one 274.
Both began at high clocks left by startup. The driver then lowered them
while the client kept committing, reaching 405 MHz memory after 5.2 and
4.7 seconds. Every late frame was ready after its target at the render
fence. Times are medians in ms over both sessions' frames in each state,
unkeyed / keyed.

| Memory MHz, link | Frames | Late ready | Transfer | Graphite GPU | Start to ready | Commit to flip |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 10501, generation 4 | 145 / 130 | 1 / 1 | 1.52 / 1.53 | 0.13 / 0.13 | 1.90 / 1.91 | 8.41 / 8.25 |
| 5001, generation 4 | 0 / 14 | — / 1 | — / 1.53 | — / 0.27 | — / 2.05 | — / 8.21 |
| 810, generation 2 | 184 / 87 | 15 / 6 | 5.09 / 5.12 | 1.47 / 1.42 | 7.36 / 7.12 | 13.34 / 12.92 |
| 405, generation 1 | 171 / 269 | 166 / 269 | 10.10 / 10.10 | 3.91 / 3.84 | 14.96 / 14.87 | 21.57 / 21.61 |

In the lowest state the transfer alone exceeds the 8.33 ms period. It
moves 3.3 GB/s there and 6.5 GB/s at generation 2, about 82% of each
link's nominal rate. Halving the memory clock at generation 4 left it
unchanged. This points to the link as the limit. Drawing takes 3.9 ms
and fits. A different encoder or execution owner cannot recover these
frames.

The [clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
caps its lead at one refresh, so a frame that costs 15 ms always selects
a target it cannot meet. Read commit to flip for the visible cost and the
miss count for the estimate. The share of misses depends on how long the
run lasts, since startup clocks cover the first seconds. Compare states,
never the totals. The keyed session missed more only because its clocks
fell sooner. A key no longer changes the clocks.

Board power averaged 70–72 W in the highest state and 23 W in the lowest.
This is one traced run. It establishes the failure and its stage.

##### Changed rows and images the GPU drew

Does the failure reach clients that upload little or nothing? The
December 20 run at 062952 UTC repeated the sweep on the same output and
driver with the [frame request contract](../architecture/nucleus-runtime-architecture.md#frame-requests)
in place. It took 1,000 commits from each client, unkeyed and keyed. One
repaints 64 rows of the 4K image. One clears a 4K image on the GPU, waits
for it and shares it as a DMA-BUF. All 6,000 frames matched the trace.
Decoder use was zero and perf skipped 111 samples with no reported trace
loss. The table covers 405 MHz memory and link generation 1. Times are in
ms, unkeyed / keyed.

| Client | Frames | Missed | Transfer | Graphite GPU | Start to ready | Commit to flip |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Whole image | 794 / 778 | 794 / 778 | 10.10 / 10.10 | 3.96 / 3.94 | 15.04 / 15.08 | 21.76 / 21.72 |
| 64 rows | 620 / 530 | 0 / 0 | 0.31 / 0.31 | 0.13 / 0.13 | 1.42 / 1.42 | 6.13 / 6.10 |
| GPU image | 426 / 438 | 0 / 0 | none | 4.20 / 4.20 | 5.16 / 5.12 | 11.31 / 10.93 |

Neither new client missed a refresh in any clock state. The failure
belongs to large SHM uploads. The GPU image leaves little room: its
slowest frame took 8.11 ms of an 8.33 ms refresh, and two frames were
ready just past their target and still made the flip. A client that draws
more than a clear shares those clocks with composition, and this run does
not measure that.

The 065754 UTC run repeated the sweep with the [direct reactor handoff](#reactor-resume-after-idle).
At the lowest clocks the whole image missed 725 of 729 and 785 of 785,
the rows 0 of 631 and 663, and the GPU image 0 of 432 and 457. Three of
the two light clients' 4,000 frames missed, all at higher clocks and all
started within 0.1 ms of schedule. One recorded for 5.1 ms early in its
session. Two GPU images cost 7.2 and 5.4 ms where the estimate allowed
6.4 and 3.7 as the driver lowered its clocks. Paired trials and an
untraced control remain unmeasured.

**Decision.** Moving owners need not wait for a DMA-BUF deadline. Keep
the whole image as the failing control for the ownership move and the other
two as passing ones. The [later decision](#aiming-overruns-at-a-reachable-refresh) closes the
failure.

##### Aiming overruns at a reachable refresh

The clock no longer caps its lead at one refresh once four frames in a row
cost more than one. The December 24 run at 033311 UTC repeated the traced
sweep with that change on the same output and driver. It did not reach the
failing state: memory stayed at 10251 MHz and the link at generation 4 in
all 575 samples, in performance state P2. Chrome and Blender held compute
contexts on the GPU. Of 6,453 frames 6,452 cost under 4 ms and none of them
missed. The other cost over 13 ms and missed.

**Decision.** Accept the whole image's slow transfer at the driver's lowest
clocks and pursue it no further. Reopen when an application people use
misses refreshes this way.

## Execution and effect checks

Exercise the [shared graph](rendering-architecture.md#scene-and-execution-graph)
on Vulkan and Metal. Keep expected values independent of the optimized
planner. Capture the smallest failing case before attributing it to an
encoder. These checks specify evidence to collect.

| Case | Required comparison |
| --- | --- |
| Repair | Replay into three rotating, differently initialized images. Compare with a full redraw for fractional movement, reversal, partial clips, source reuse, rejected frames, lost contents and nested reads. Preserve bytes outside the repair |
| Lifetime | Hold an acquire, reject after preparation, fail between submissions, replace the device and deliver stale completions. Require balanced uses and no premature scratch alias |
| Retention | Compare cold build, hit, partial validity, second display, forced eviction and rebuild. Hold previous readers, replace content under the same handle and change lock domain. Check peak resident, transient and pending bytes against policy |
| Shadows | Compare coverage before tint with a high precision Gaussian reference. Include thin shapes, opposing corners, subpixel edges, extreme radii, negative offsets and translucent clients. Check seams during animated resize |
| Glass | Compare a scalar full-image Dual Kawase reference with each intermediate and the final result. Use asymmetric impulses, edges, a constant field, premultiplied transparency, extended color, odd extents and one-texel axes. Include overlapping materials, output edges and disjoint damage |
| Motion | Translate glass over a static pattern in fractional steps, reverse it and cross backing scales. Compare the same scene position on return. Check halo continuity, shimmer, stability of noise and unchanged source reuse |
| Output | Verify first and last use, conversion, pointer inclusion, capture exclusion, direct presentation, SDR and HDR with the same logical inputs. Confirm actual submissions, barriers and waits in the capture |

Declare format-specific error bounds before comparison, including each
rounding step. Match the same kernel across implementations. Judge a
material redesign separately using visual references. Count filtered
pixels, pass and submission counts, upload bytes, reuse, peak storage
and pipeline creation. For time and energy use the
[physical recording contract](render-benchmarking.md#recording-contract).

## Native composition before effects

Before adding shadow generation or glass, compare the complete base
frame with the production Graphite control on each backend. Use the
[source audit](graphite-composition-audit.md) to interpret differences.
Hold the scene, input revisions, target contents, precision, output
transform, pointer and copy requests constant. Pair like destinations
first. Record any change of destination or paint strategy separately.

| Vary one thing | Check the work that reaches the device |
| --- | --- |
| Repeat one texture, alternate two, then overlap translucent layers in A–B–A order | Check pixels, instance order, draws, pipeline and binding changes, descriptor writes and bytes uploaded. Explain each batch split. Increasing pieces with identical bindings should require only more draw data until a capacity limit |
| Move a fractional rounded layer over a stationary stack. Split the same repair into distant islands with gaps | Exercise both [corner cases](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RoundedMaskPixelTests.swift). Inspect attachment loads, stores, actual writes in the gaps, barriers and copies. Include the [eight-rectangle clear](#paired-painting-and-repair). Report planned pixels separately from render area |
| Scroll a list of rules, images and labels at 1× and 1.25×. Edit one label, fade overlapping text, then move the group without edits | Compare with [painting in place](#paired-painting-and-repair) and the independent whole redraw. Count in-place commands, paint targets, pixels rasterized again, uploads, producer submissions and reuse. Scale the number of unchanged controls independently of the edit |
| Start with ready images, then replace one with fresh paint and hold a client acquire on another | Follow each first read and last use, including a cursor-free copy. Check native conversion, ownership return, external release and rejection after a successful producer submit. Verify the waits on the actual queues. Check direct presentation separately |
| Repeat a fixed working set, resize past its capacity, hold an old reader, evict and return to the original size | Record backing allocations and pool growth, logical image bytes, peak committed bytes, pending retirements and rebuilds. Explain repeated allocation after stabilization and check bounded recovery under pressure |

Use separate contexts and equivalent cache conditions. Include pipeline
creation and allocations before the first frame in the cold record.
Separate a fresh process with a persisted cache from steady replay.
After warm-up, changing only placement, opacity or clip coordinates
within the same pipeline variant must trigger no pipeline creation.
Count all producer and transfer work through the final consumer. Isolate
fixture setup and verification readback. Include copies the workload requests.

**Decision before effects.** Require pixel, lifetime and submission
checks to pass. Explain extra work against the same input, including
any newly materialized paint. Correct avoidable copies, waits, repeated
compiles and per-control allocations before proceeding. Use captures
for commands and [frame identities](render-benchmarking.md#frame-attribution)
for causality. Compare encoding CPU time, GPU work, peak memory and
presentation tails with [matched physical trials](render-benchmarking.md#acceptance-and-reporting).
Resolve regressions outside measured variation in either consumer. Record
missing device evidence as open. The [adoption decision](#adoption-record)
still requires a gain on the integrated path with effects.

### Ready images on Metal

Run `collider test apple-gpu.CompositionMetalTests.macos-arm64` on Apple
silicon. The [suite](../../backends/metal/Tests/CompositionMetalTests/CompositionTests.swift)
builds plans and graphs, lowers them to the shared draw records and reads
back Metal textures. It supplies ready images and the command queue. The
[encoder](../../backends/metal/Sources/CompositionMetal/Composer.swift) has
no Skia dependency. Check its work separately from host integration.

| Case | Required evidence |
| --- | --- |
| Partial repair | A partial clear replaces only its rectangle. Two disjoint repairs match the whole redraw inside and retain marker pixels everywhere else. Metal attachment loads and clears cover the whole texture, so load on partial repairs and draw any regional clear within the pass |
| Rounded masks | Compare the fractional arc against distance from its center. Cut away part of a child crossing the opposite arc by repair and by opaque cover. The surviving corners must match exactly for fills and images |
| Batches | Check order across a change of texture, minification, a bordered rectangle, a blended quad and nonzero instance offsets. A rounded stroke leaves its interior empty |
| Conversion | Read back eight-bit output from a half-float composition. Compare all six encodings, including a cube with a separate ramp, to the scalar reference within two code values. Converted repairs preserve the dither origin and untouched pixels of both images |
| Refusal and reuse | Refuse a conversion after encoding its producer. Neither image changes and the serial stays available. Hold the queue with a shared event and submit seven frames, more than one window has in flight. Each keeps its own records, and a later frame reuses the storage once they complete |
| Drawable | Reject a partial frame for a fresh drawable. Decline a whole one after encoding it and require the serial and drawable to stay usable. Then present it from the same command buffer that draws it. Release the host reference and resize the offscreen layer with the queue held. Require one successful completion after release and refuse the old extent on the new drawable |

All ten tests passed in release and debug on the Mac Studio. This establishes
offscreen pixel and command-buffer behavior. A command buffer's completion
alone says nothing about when a person saw the frame.

### Painted frames on Metal

Run `collider test apple-gpu.RendererMetalTests.macos-arm64` on Apple silicon.
The fixture selects [PaintingMetal](../../backends/metal/Sources/PaintingMetal/MetalFrameComposer.swift)
at render core creation. Its stores share the driver's image budget. Only
fresh content needs a Graphite submission. The native reader follows it on
the same queue without copying the painted textures or waiting on the CPU.
An external producer's shared event gates the reader.

| Case | Required evidence |
| --- | --- |
| [Painted layers](../../backends/metal/Tests/RendererMetalTests/MetalPaintingTests.swift) | Compare a four-tile painting and a moving illustration with whole Graphite redraws within two code values. Sample one decoded picture directly and inside a painting and require the original pixels in both |
| Page reuse | Change one label under Display P3 conversion. Its neighbor must survive. Move the edited label without another Graphite submission and check both the exposed and covered pixels |
| Retained layers | Move a translucent panel with a shadow over enough stationary layers to justify retaining them. On return require a read, no new writes to the stack, no repaint of the shadow and the original pixels within two code values |
| Queued edits | Hold the queue and record three colors of one label into separate targets. Release the queue and check each target against its own color |
| Refusal | Reject a Graphite recording and require repaint on retry. Refuse a target after Graphite submits and require the producer alone to retire. Keep the painting for retry and leave the composition invalid. Both retries must match Graphite |
| [External image](../../backends/metal/Tests/RendererMetalTests/MetalExternalImageTests.swift) | Hold the producer of an imported texture, submit fresh paint and replace the import. Even a paint completion for that serial must leave the import held. Release the gate and check the painted sibling, the new pixels and the release value |

The Mac Studio passed all 21 renderer tests offscreen in release and debug.
Finish pipeline warmup before holding the queue. In one debug run that
included warmup inside the wait, the producer advanced before the test
opened the gate. The gated cases passed a separate debug repeat run with
warmup outside the wait.

The first shadow in the
isolated retained-layer check compiled a Graphite blur pipeline on demand.
Check cold shadow creation again when [coverage shadows](rendering-plan.md#phase-4--replace-window-sized-shadow-rasters)
replace the raster.

### Mac windows on Metal

Run `collider test apple-gpu.MacPresentationTests.macos-arm64` on Apple
silicon. A test gives the [application services](../../platforms/macos/Sources/MacPresentation/MacApplicationServices.swift)
a [window composer](../../platforms/macos/Sources/MacPresentation/WindowComposer.swift).
Product assembly gives none, so production windows keep Graphite. The host,
its display links and its [tick gate](../../platforms/macos/Sources/MacPresentation/MacOutput.swift)
are the production ones, over layers that no window shows. The tests read the
pixels back from each presented drawable.

| Case | Required evidence |
| --- | --- |
| [Pixels](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift) | Draw a stroked curve, a shadow and a rounded clip whose corners an opaque child covers. Change the curve and the child. The first frame and the repaired one match whole Graphite windows within two code values. The repaired one matches a whole native window exactly, corners included |
| Presentation | Each native frame adds its presentation to exactly one command buffer, its own. Serials run without a gap |
| Resize during recording | The gate refuses the frame. Nothing is committed and no serial is spent. The next attachment draws at its own size, under both renderers |
| Late completion | Hold the queue, submit two frames and resize after each. A third waits until one completes. All three complete at the sizes they were drawn for |
| Closing | Detach with a frame held on the queue. Detaching does not wait, and the application hears of the frame before it ends |
| Failed frame | Report a frame as failed, then fail the renderer at the next submission. Without a new publication the window draws the same revision again through a replacement renderer, and the pixels match a whole window |
| Extended range | A color beyond sRGB moves the window to half-float drawables. The value above one survives and matches Graphite |

The failure is reported by a stand-in for the command buffer, which still
runs. On the Mac Studio, Metal completed a command buffer that wrote to a
purged buffer without an error, and a real fault can disturb other
programs. A failure from the driver itself remains open.

The case found a defect in the host. The presenter took a redraw as done when
the core counted its revision as shown, which it did from the failed frame.
The host now goes by the [outcome](../../frameworks/rendering/Sources/NucleusRendering/OutputRenderOutcome.swift)
of the frame it asked for.

An offscreen layer hands out three drawables and reports no presented time.
Window movement between displays and live resize need a window on the
physical display and remain open.

### Applications on a Mac's display

The [comparison](../../integration-tests/mac-host/Tests/MacHostIntegrationTests/RendererComparisonTests.swift)
fills the Mac's display with one application window under each renderer in
turn, Graphite first and last. It shows the
[five scenes used on Vulkan](#applications-on-the-rtx-4090) for 250 steps
each. The suite checks which renderer drew and that the window covers the
display. The lane runs only when named and confirmed, and nothing else that
Collider starts runs beside it.

```sh
xcrun xctrace record --template "Metal System Trace" --all-processes --time-limit 45s --no-prompt --output scene.trace
collider test mac-display.macos-arm64 --interrupt-desktop --filter RendererComparisonTests/labelsChange
```

Start the trace first and record one scene in each. Every `Scene` record
gives the application's PID, its motion interval and the CPU time per step
of its rendering thread and of the whole process. Take the GPU time from the
trace's `metal-gpu-intervals` for that PID and interval. Merge overlapping
vertex, compute and fragment work before adding it up.

An M2 Ultra on macOS 27.3 drew 5120×2880 at 120 Hz on an external display.
The system chose the GPU's clocks. The trace reported its performance state
for only part of each run, so the times are not normalized. The load
average was about 2. All runs were traced. Each figure is the mean of two
runs, per step.

| Scene | GPU µs, Graphite | Native | Rendering thread µs, Graphite | Native |
| --- | ---: | ---: | ---: | ---: |
| One card moves | 204 | 448 | 4,743 | 4,721 |
| Everything moves | 292 | 1,118 | 4,728 | 4,880 |
| Eight labels change | 207 | 488 | 4,720 | 4,638 |
| Charts change | 245 | 704 | 4,465 | 3,667 |
| A table of 1,920 labels changes | 99 | 337 | 16,817 | 18,140 |

- **Table.** Neither renderer drew a frame for every step. Graphite drew
  115 and 118 frames, native 109 and 110. The median frame took the GPU
  213 µs on Graphite and about 756 µs on native. Native also spent 8% more
  time on the rendering thread.
- **Passes.** The extra GPU time is fragment work over large areas. Copying
  the kept composition into the drawable took a median 361–435 µs on native
  and 83–150 µs on Graphite in every scene. Repairing the composition took
  643–685 µs against 119–122 µs where everything moves, and 170–180 µs
  against 43 µs for the charts. Vertex work was level.
- **Fragment inputs.** Each pixel took its record as 28 flat inputs. The
  trace's GPU counters put the fragment input interpolation limiter at
  96–98% during the native passes over the window. Texture and arithmetic
  limits stayed below 30%. Pipelines specialized for each set of features
  left that limit in place. A pixel now takes the number of its record and
  reads the record from the buffer.

The two scenes retraced with record numbers, two runs per renderer:

| Scene | GPU µs, Graphite | Native | Composition pass µs, native | Drawable pass µs, native |
| --- | ---: | ---: | ---: | ---: |
| Everything moves | 289 | 592 | 341–362 | 164–174 |
| Eight labels change | 214 | 287 | 21–23 | 200–201 |

Graphite's passes took 120 and 117 µs where everything moves, and 28 and
141 µs for the labels. The GPU spent more of the native runs of the first
scene above its lowest performance state, so that comparison flatters the
native renderer. The native renderer is not ready to replace Graphite in
Mac windows at this cost.

### Applications on the RTX 4090

The [comparison](../../integration-tests/session/Tests/SessionIntegrationTests/RendererComparisonTests.swift)
shows one full-screen application window under each renderer in turn, Graphite
first and last. Each of five scenes takes 250 steps, and every step changes
what is shown. The fixture checks the step marker and compares captures
before motion and at rest afterward, allowing three levels per channel.
On the physical display it requires at least 98 presentations per 100
steps. The count includes settling frames and cannot identify individual
skipped steps.

```sh
collider test session-seat.linux-x86_64 --interrupt-desktop --trace --trace-gpu-state --filter RendererComparisonTests
```

Use the application's PID and motion interval in each `Scene` record.
Match submissions in that interval to completions by process, context and
serial. Estimate GPU kcycles as the frame's GPU nanoseconds times the
last sampled graphics clock in MHz at submission, divided by a million.
Check sample coverage and clock changes. This estimate includes paint
and composition and can miss a clock change during execution. Compare
elapsed GPU time too.

Measure CPU recording with `swift.renderer.frame.record_total_ns`. For
native paint, `swift.producer.paint.hit_ns` and `miss_ns` sum the time to
resolve requests that reused existing images and requests that drew any
pixels, respectively. The latter includes `swift.producer.paint.draw_ns`,
the time inside the painter. These are per-composition totals, emitted
only for nonzero work. Divide the sum over the interval by the repaint
count for a mean cost per changed label in the table. A request for
several tiles can repaint more than once.

The RTX 4090 rendered and scanned out at 3840×2160, 120 Hz with VRR.
Driver 620.85.02 used automatic clocks (225–2535 MHz graphics, 10501 MHz
memory). Chrome and the desktop stayed open in the background. All five
scenes passed the capture checks. The fixture counted 252–253
presentations per run. All 5,000 measured submissions matched a completion
and clock sample. Both renderers converted to the display's colors on
every measured frame, with no copy requests. Check the application's
`swift.renderer.record.conversion`, `direct` and `copies` counters.
Medians pool the two runs of 250 steps per renderer.

Check the mode inside the fixture. In both five-scene traces around the
packing change, every desktop flip during motion reported direct scanout
and variable refresh. The nominal period was 8,333,333 ns. The application
converted into its buffer, then the desktop scanned it out directly.
Join the application's `nucleus_stages`, `nucleus_attempts` and
`nucleus_surface_receipts` by process, context and serial. All 5,000 frames
per trace received presented feedback. In the later trace, the interval
between successive presentations of the table had a median of 21.21 ms
on native and 22.84 ms on Graphite. The 95th percentiles were 36.85 and
36.83 ms. Renderer savings alone do not ensure smooth presentation.

| Scene | Estimated kcycles, Graphite | Native | GPU µs, Graphite | Native | CPU µs, Graphite | Native |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| One card moves | 20.7 | 14.4 | 51.8 | 44.4 | 298 | 192 |
| Everything moves | 274.2 | 212.8 | 749.9 | 646.8 | 900 | 542 |
| Eight labels change | 18.7 | 20.5 | 58.3 | 55.8 | 396 | 405 |
| Charts change | 190.1 | 159.4 | 457.2 | 412.8 | 446 | 430 |
| A table of 1,920 labels changes | 170.7 | 128.2 | 743.7 | 536.2 | 6,552 | 5,581 |

- **Background.** Recognizing an opaque background painting and clearing
  large plain areas removed a second fill of 6.6 million pixels. Graphite's
  depth test had hidden that cost. The first comparison put native
  whole-window motion at 359–377 kcycles.
- **Table.** Keeping page locations and simplifying one-to-one sampling
  brought native recording down from 9.26 to 5.97 ms. Keeping the canvas
  across recordings and resolving same-size edits before looking for
  tiles brought it to 5.50 ms. With tighter packing it took 5.58 ms.
  The 95th percentile was 6.92 ms against Graphite's 8.39 ms.
  Each native run repainted 48,007 labels. A frame
  requested 1,145 labels and repaired 5.39 million pixels on average.
  Reusing paintings took 0.71 ms per frame. Each repaint averaged
  9.1–9.2 µs, including 5.8 µs inside the painter.
- **Small text edits.** The median recording gap narrowed from 43 to 15
  and then 9.5 µs. All eight requests per frame repainted, averaging
  14.0–14.5 µs each including 9.2–9.7 µs inside the painter.
  Native resolution took a median 118 µs
  against Graphite's 9 µs. Graphite draws these labels in composition.
  Native composition took 61 µs against 115 µs, but first it needed the
  painted pages. At the 95th percentile recording took 578 µs against
  443 µs and GPU time took 81 µs against 79 µs. The clock mix reverses
  the GPU result. At 315, 345, 375 and 405 MHz median native GPU time
  was 3.3–3.8 µs higher. See the [pass comparison](#changing-labels-and-charts-on-vulkan).
- **Page size.** Starting with larger pages to fit the upcoming labels
  raised median native GPU time at 345 MHz to 73 µs from 64 µs with
  the same canvas reuse. Keep geometric growth unless fewer passes
  outweigh the extra work on larger targets.
- **Charts.** Recording at the 95th percentile took 485 µs against
  Graphite's 532 µs. The previous comparison had 526 µs against
  496 µs. The reversal did not repeat in either native run.

The clock mix affects the tails. Where three consecutive 20 ms samples
read 2535 MHz, only nine native card frames qualified. Recording the
card at the 95th percentile took 364 µs against 353 µs across all clocks.
High-clock performance remains inconclusive. Check it separately
before claiming parity.
This comparison leaves integrated GPUs, physical Android devices, power
and presentation latency open.

### Changing labels and charts on Vulkan

Use the same application windows and serials as in the
[aggregate comparison](#applications-on-the-rtx-4090). Measure the
passes separately because the extra timestamps change the commands.

```sh
collider test session-seat.linux-x86_64 --interrupt-desktop --trace --trace-gpu-state --trace-passes --filter 'RendererComparisonTests/(labelsChange|chartsChange)'
```

Match `renderer.vulkan.pass` and `renderer.vulkan.handoff` to a submission
by process, context and serial. A recording ID identifies a Graphite pass.
On the native path the other passes compose the images and write the
target. Check the pass count on every frame before comparing costs. The
handoff interval measures taking over the images on the GPU. The CPU cost
of submitting the painter and any gap between submissions lie outside it.

On the same 4090, 186 of 500 native label frames needed a second Graphite
pass for one 456×18 label. The page passes together took a median 10.26
estimated kcycles in those frames against 5.74 in the other 314. The
two native passes took about 14 in either case. The handoff took 0.064 µs
at the 95th percentile. In the chart scene each renderer drew four charts
at about 22 kcycles each. Native composition then took 44 kcycles against
72 for Graphite, and both target passes took about 26.

The [page allocator](../../frameworks/rendering/Sources/FrameExecution/PaintPages.swift)
rounded every line up to a multiple of eight pixels. With padding bounded
by line height, an 18-pixel line takes 18 pixels instead of 24. Repeating
the label capture placed all eight edits in one pass on all 500 frames.
The pass covered 456×522 pixels and took 5.80 kcycles. The 2048×2048
initial clear seen during resize disappeared. A
[device-free test](../../frameworks/rendering/Tests/FrameExecutionTests/PaintedImagesTests.swift)
fits 56 labels of two neighboring heights in one 256×256 page and checks
every pixel after submission.

For CPU outliers inspect Skia's `Snap Recording`, `AddRecording` and
`SubmitToGPU` slices separately. The native frame's `frame_snap_ns`
includes all three. Graphite composition accounts for submission later.
In the aggregate capture before tighter packing, each chart run had
one 1.16–1.25 ms `SubmitToGPU` during motion. It occurred at step 150
of the measured interval on native and 234 on Graphite in both pairs.
These threads stayed on CPU. After tighter packing, the native chart
spike at step 150 moved from the painter to the composer's submission
stage. The same happened at step 232 for labels. One such event cannot
explain a sustained 95th percentile difference.

#### Separating queue submission from recording

Run the label and chart comparison without `--trace-passes`. In
[`nucleus_stages`](render-benchmarking.md#frame-attribution) subtract
`queue_call_ns` from `submit_ns` per frame before taking percentiles.
Two captures on the same display matched all 1,000 native queue calls
in each to their application frames. The compositor scanned the buffers
out directly with VRR. Automatic graphics clocks ranged from 210 to
2535 MHz. Every timed application frame got presented feedback.

- **Rare spikes.** In both captures the binding for `vkQueueSubmit2`
  took 0.87–0.91 ms at label step 16, 1.18–1.24 ms at label step 232
  and 1.23–1.26 ms at chart step 150. Neither renderer compiled any
  pipeline during measured motion. A driver stack inside the call would
  be needed to explain the spikes.
- **Label tail.** In the first capture, 49 of 500 label submissions took
  over 160 µs. Their median queue call took only 15.7 µs. The composer
  now skips a second poll when frame preparation already observed its
  last completion. The repeat had 23 such submissions. The 95th
  percentile outside the queue call fell from 169 to 89 µs pooled, but
  the two repeat runs differed at 59 and 165 µs. The extra poll was
  redundant. The remaining variation was the
  [release of the previous recording](#releasing-recordings-before-the-painter-submits).
- **Repeat.** Native label recording took a median 406 µs against 401 µs
  and a 95th percentile of 520 µs against 448 µs. Estimated work was
  20.3 against 19.0 kcycles. Chart recording took 423 µs against 441 µs,
  with 161 against 191 kcycles. Keep the aggregate five-scene comparison
  separate from this focused repeat.
- **First use.** Each process compiled three pipelines on its first
  frame. Each native process compiled one more at serial 6, when
  conversion began. Recording the entire frame took 4.55–10.76 ms.
  This was before [preparing window conversions](#preparing-window-conversions).

#### Releasing recordings before the painter submits

Reset a slot's command pool when its submission is seen to complete, never
when the next recording begins. `vkBeginCommandBuffer` releases the old
recording implicitly, and in a frame with new paint it runs right after
the painter's submission. NVIDIA's driver 620.85.02 can wait there.

Run the label comparison with `--trace --trace-gpu-state` and read the
`submission_*` columns of [`nucleus_stages`](render-benchmarking.md#frame-attribution).
Compare frames at equal graphics clocks. The RTX 4090 rendered and scanned
out at 3840×2160, 120 Hz with VRR and automatic clocks. The desktop
stayed open in the background. Each capture has 500 measured frames per
renderer, all matched to a completion, with no trace loss.

- **Where the time went.** Before the change, encoding took over 60 µs in
  93 of 500 native frames, all at 255 MHz or less. Retirement
  and record writes stayed below 6 µs. These frames drew the same
  passes and pixels as the others, and their threads ran on the CPU for
  almost all of the time.
- **Which command.** A temporary build timed every command. In all 120
  slow frames `vkBeginCommandBuffer` took over 15 µs, 106 µs on
  average against 2.8 µs otherwise. The PCIe link stayed at generation 4.
- **What avoids it.** Another build rotated three variants by frame. At
  255 MHz or less, beginning took over 15 µs in 29 of 34 unchanged
  frames, in 20 of 34 with an explicit reset right before it and in
  none of 33 with the reset at the start of the frame. That early reset
  took 36 µs on average there, and recording the whole frame still fell
  from 583 to 421 µs.
- **Result.** One slow encode remained in 500 frames.

| 95th percentile, µs | Before | After | Graphite, after |
| --- | ---: | ---: | ---: |
| Encoding | 157 | 28 | |
| Submission | 187 | 60 | 94 |
| Submission outside the queue call | 170 | 41 | |
| Recording the frame | 551 | 499 | 473 |

The later capture spent fewer native frames at 255 MHz or less, 70 against
183. In those alone the 95th percentile of encoding fell from 166 to
26 µs. The rare queue call of about 1.2 ms remains on both renderers.
Reopen this if a driver moves the wait to another command or an early
reset costs more than it saves.

#### Preparing window conversions

Prepare the transfer curve independently of its parameters. The Linux
host can request an eight-bit scanout buffer with either the sRGB
curve or a power law. The [window test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeWindowTests.swift)
starts without conversion, requests Display P3 with the sRGB curve, then
gamma 2.2 and 2.8, then returns through P3 to ordinary composition. On
the RTX 4090 the pixels changed at each transition and matched each
earlier image on return. The frame reports and the composer's pipeline
count showed no additional compilation.

Repeat the [application comparison](#applications-on-the-rtx-4090) with
only `RendererComparisonTests/labelsChange`. Inspect each process from
its first serial, including the frames before measured motion. Find the
first `conversion = 1` in `nucleus_stages` and check `compiled_pipelines`
and `record_total_ns` there and on every later conversion.

On the same 4090 at 3840×2160 and 120 Hz nominal, both native windows
first converted at serial 6 with zero compiles. Recording the frame took
634 and 625 µs. Each of the four processes reported three compiles on
serial 1 alone. Include those and the worker's preparation time in a
separate cold-start comparison. This check moves work before conversion
and leaves total startup cost open.

The 1,000 measured frames all received presented feedback under VRR and
direct scanout. Both renderers presented after the application's target,
by a median 3.33 ms on native and 3.43 ms on Graphite. A positive
difference alone cannot identify a missed refresh under VRR. Label
recording still took 410 versus 403 µs at the median and 566 versus
464 µs at the 95th percentile. Keep this workload in the comparison
before effects.

## Adoption record

Keep a decision per operation and backend with artifact identities, tested
hardware, matched results, noise allowances, pixel and lifetime checks,
rejected alternatives and the condition for reopening. Require a primary
gain beyond measured noise on the integrated workload and all existing
regression gates. Reject added host round trips, full-image copies and
blocking waits. Require one composition submission when producers are
ready. Identify any necessary paint or transfer submission separately
and count it in the comparison. Repeat the relevant
matrix on changes to a shader compiler, Skia milestone, synchronization
contract or supported device capability.

The [SHM comparison](render-benchmarking.md#snapshot-reuse-and-native-upload)
changed the pixel path within Graphite. The
[late-frame diagnostic](render-benchmarking.md#diagnosing-full-output-misses)
locates a timing boundary. Neither isolates the cost of replacing a
Graphite operation. Establish that evidence in the controlled comparison.

### Graphite composition

Graphite is the production composition control. The
[paired captures](#recorded-commands) show the Vulkan composer doing the
same work in as many passes, draws and submissions, conversion included.
They establish neither physical latency nor parity for a complete native
path.

- The [native probe](#native-frames-on-the-compositor-device) found its
  large gain in client uploads, which already
  [bypass Graphite](#client-uploads-through-the-shared-texture).
- Drawing one opaque window natively saved about 0.1 ms of CPU time and
  0.2 to 0.45 ms of GPU time on a 4096×2160 output of the RTX 4090. The
  probe drew straight into the scanout image while Graphite drew through
  the output's own image, so part of that belongs to the extra pass.
- The tested Graphite integration accepts no external commands in its
  submission. Account for paint production separately from composition.

The single-window probe leaves overlap and integrated GPUs unqualified.
Compare the [complete path](rendering-plan.md#phase-6--reuse-filtered-content-and-adopt-native-composition)
with equivalent producers, effects, output history and color conversion.
