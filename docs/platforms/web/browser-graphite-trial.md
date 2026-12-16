# Browser Graphite trial

Full Swift can drive Skia Graphite in one Wasm module on Chromium's GPU.
Use a Nucleus-owned device, queue and frame plan. Keep Graphite for complex
paint and compose shared textures with a bounded WebGPU pass where a
separate pass earns its cost. Permit a whole ordered group to draw directly
to the current canvas texture. The [Web Phase 4 gate](nucleus-web-platform-plan.md#phase-4--select-and-qualify-webgpu-drawing)
passed for this drawing architecture. The trial changes no product
dependency.

## Web Phase 4 qualification

Keep a single full Swift Emscripten instance for application state and
Graphite drawing. Give the browser adapter ownership of device requests,
the queue, canvas attachment and submission generations. Import the device
once per Graphite context. The port's `emscripten_webgpu_get_device`
caches the first device for the module lifetime. Replacing the JS field
alone cannot recover a retained Swift application.

### Offscreen and frame controls

The Linux [offscreen control](../../../platforms/web/trial/Offscreen.cpp)
uses [wgpu-native v29.0.1.1](https://github.com/gfx-rs/wgpu-native/releases/tag/v29.0.1.1)
in the isolated GPU namespace. It links only into the reference tool.
The native process and [Swift browser control](../../../platforms/web/trial/run.js)
use the same [WGSL](../../../platforms/web/trial/blend.wgsl), RGBA8 target,
premultiplied half-red texel and opaque blue clear. Native Vulkan verified
every pixel at 128 × 96 and 256 × 192 on two successive devices. The
browser samples matched [128, 0, 127, 255]. The pinned native library
reported post-destroy allocation as an uncaptured validation error.
Destroy followed by poll alone did not deliver a loss callback. Recreate
from descriptors and require both draws again. Native polling is confined
to this command-line executable.

The browser refused an excessive device limit, reported invalid WGSL,
rejected an asynchronous pipeline and delivered an uncaptured validation
error for incompatible map and storage usages. Flush this last request
through queue completion. The first test waited indefinitely for the
event without a flush. Never block the JS turn.

The [frame stream](../../../platforms/web/trial/FrameStream.swift) runs
the portable planner and reuses its actual paint content, text line and
unequal advances. It visits layers 1, 2 and 3 in order. A fixture image
stands in for client surface 7 at both destinations. The output clips
the second occurrence to eight pixels without rescaling. The independent
[native placements](../../../platforms/web/trial/FrameStream.hpp) use
the same Skia primitives. The recorded text uses the embedded Roboto
face. Orbit separately covers the production layout backend.

Compare all 4,000 channel values against Linux raster after removing
the 256-byte readback stride. Initial raster images dropped two draws
on Graphite. Upload the image to the recorder before use. The first
RGBA8 paint comparison differed by 13 at peak because raster clamped
the extended red component before multiply. Respect the paint request's
extended range with a 16 × 12 half-float backing. Compose once to the
50 × 20 SDR result. Both device generations then matched exactly in
clear and external regions. The paint region differed by 0.00390625
on average with a peak of one. Fail above one or on any external or
clear difference. No JS call transports an individual paint operation.

### Returning application and loss

[StudioApp](../../../platforms/web/trial/StudioApp.swift) launches
a WindowGroup through the Nucleus umbrella. The loader installs the
PlatformAppHost before main. It retains the scene and returns to JS.
Require an ordinary main-actor task
to resume after a timer-backed promise before scheduling the first
Graphite frame. The same instance contains Swift, JavaScriptEventLoop,
SkParagraph, Graphite and Emdawn. Preserve named exports for
SwiftRuntime and bind JavaScriptKit at instantiation. Emscripten also
checks import fields by name. Generate throwing env declarations only
for the upstream JS and BridgeJS fields. Keep undefined-symbol checking
enabled. Invocation through the wrong namespace fails the trial.

Two upstream issues have focused reproducers.

- [JavaScriptKit 0.64.0](https://github.com/swiftwasm/JavaScriptKit/blob/0628da70ac182ec34adfa8731195c9c5a82ef83a/Sources/_CJavaScriptKit/_CJavaScriptKit.c)
  gates three callbacks on `__wasi__`. Without the
  [private build adjustment](../../../collider/internal/webkitbindings/kit.go),
  installation of the event loop fails at `swjs_call_host_function`.
  Enable these exports on full Swift Emscripten and isolate worker sources
  that use Atomic and Mutex when Synchronization is unavailable. Never
  define a false libc target. Recheck the unmodified package on upgrade.
- Omit the [loss patch](../../../platforms/web/patches/device-loss.patch)
  on a fresh build and run `probe-orbit`. Destroy the device immediately
  after submission with a changed palette. During recorder disposal
  `emwgpuBufferDestroy` runs a deferred writeback into a detached
  ArrayBuffer and throws TypeError. The pinned package and
  [December 11 release](https://github.com/google/dawn/releases/tag/v20261211.183201)
  contain the same unconditional view construction. Skip the copy only
  for a detached mapping and free the staging allocation in either case.
  Remove the patch when upstream passes this replay unaided.

The virtual-display trial discards the pending publication, drains
Graphite on later turns, creates a new device, queue, context and canvas,
then redraws from the same Swift scene. Reattach input and restore DOM
focus. Omitting focus changed the outer two pixels of the screenshot.
Require identical PNG bytes before and after recovery, unchanged palette
and working toggle, drag, keyboard, reset and resize actions afterward.
The desktop check never injects device loss. This exercises deliberate
device destruction. It does not reproduce or explain the earlier kernel
fault.

### Phase 4 replay on Linux

On 2026-12-14 the RTX 4090 ran the pinned shell and installed Chrome
159.0.8154.58 in disposable profiles on a shared desktop. No other local
build ran during the measurements. No new kernel Xid appeared.
The startup control destroyed a device with an asynchronous compute
pipeline outstanding. The result still resolved and was discarded.
The replacement received a synthetic GPUOutOfMemoryError through its
uncaptured-error listener. This verifies reporting only. No attempt was
made to exhaust physical GPU memory.

Orbit imported 80 env functions, 23 JavaScriptKit entries, 26 BridgeJS
entries and ten private SDK functions. The generated loader supplied
clock resolution and time, random bytes, environment sizes and values,
descriptor close, read, write, seek and pread. The Emscripten link
uses no Swift WASI SDK. Keep zero-import qualification open.

On the virtual display, Orbit resumed after 218.5 ms and completed its
first frame after 346.9 ms. On Wayland these were 295.2 and 431.4 ms.
Both reported 21,364,736 bytes of linear memory. These single samples
start at adapter acquisition and end at application resumption or
queue and Graphite completion. They exclude initial page load and do
not measure scanout or peak memory.

The 4K moving scene now records path and text groups once per frame
and replays each picture under disjoint device clips. Keep one text
blob per scale. Sample frames 0, 16 and 31 and average the other 29.
Times are milliseconds. Pass timestamps exclude work outside passes.

| 4K drawing path | CPU | GPU passes | Queue completion | Context bytes | Recorder bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Compact canvas | 0.966 | 0.254 | 4.255 | 96,936,364 | 22,772,736 |
| Compact hybrid | 1.010 | 0.286 | 4.203 | 96,936,364 | 22,772,736 |
| Analytic canvas | 1.538 | 0.081 | 5.021 | 76,204 | 65,481,683 |
| Analytic hybrid | 1.517 | 0.113 | 3.759 | 76,204 | 65,481,683 |

Compact changed 16 static and 19 moving channel values relative to
untiled Graphite. Four differed by more than one level, with a peak
of 64 and no changes at tile boundaries. The return to 1080p matched
exactly. Analytic changed 65,802 moving channel values. Prefer bounded
multisample playback where matching existing Graphite coverage matters.
Keep full neighborhoods for blur. These counters exclude browser
allocation and provide no global memory cap.

Use direct canvas output for a final group. Use an owned texture when
a later operation samples it, including composition with a separate
producer. Neither timing here warrants a mandatory extra pass. Retain
the direct WebGPU triangle as a control. Reopen a direct-only renderer
when it executes the same paint and text semantics with comparable
quality and lower measured cost.

### Normal browser acceptance

The hidden Wayland adapter check passed after omitting the new-window
option entirely. Chrome rejected it even when set to false. Orbit
passed on the visible Wayland desktop with ANGLE OpenGL, hardware
WebGPU, Vulkan/GL interop, and the browser's Vulkan compositor and
Graphite disabled. The first landscape check reported selection 3 for
both paused frames but the screenshots differed. The original driver
discarded that pair, so the cause remains unknown.

On the same desktop, both the focused landscape replay and the rebuilt
`qualify-wayland` suite passed in Chrome 159.0.8154.58 on the RTX 4090.
Each pair of 1340 × 820 paused captures matched byte for byte with zero
changed pixels. Neither interval logged pointer movement, pointer exit,
resize or visibility changes. Both runs switched to Tide and retained
selection 7 through the 390 × 1110 resize. Orbit passed in the grouped
run. The application Wasm hashes were unchanged. No new kernel Xid
appeared.

Keep exact PNG equality. Reopen acceptance on any recurrence. The driver
now saves both failed captures. Compare `paused.png` with `still.png`
under the stage's capture directory and inspect the pause input log.
Selection tracks scene, playback and glass state. A pointer event can
request a fresh frame and update the displayed counters while terrain
time stays frozen. Locate the changed pixels before attributing a failure
to animation. Repeat `probe-wayland-land` and the grouped check on the
coordinated desktop.

## Landscape in NucleusUI

Open the [NucleusUI landscape](http://localhost:8790/) and the
[original](http://localhost:8788/) for comparison after starting the
respective servers. Both use live GPU work. See the
[earlier fault](#showcase-and-gpu-fault) before testing.

The [application](../../../platforms/web/trial/landscape/Landscape.swift)
uses the same Swift sources in Chrome and on Linux. Its retained views
lay out the scene and controls. Labels use SkParagraph and the same
Roboto file on both hosts. Sliders and a Toggle own their values.
[Custom controls](../../../platforms/web/trial/landscape/Instruments.swift)
draw icons and swatches using GraphicsContext. WindowScene routes pointer
events including capture during drags. The root view handles global
shortcuts before focused controls. A view frame callback advances time.
The hosts provide frame opportunities, measurements and fullscreen.
Chrome presents Graphite directly into WebGPU canvas textures. The
[Linux adapter](../../../platforms/web/trial/Linux.cpp) uses GTK 4 for
windowing and events and a native Skia CPU surface for comparison.
The Linux counters report raster and Cairo paint costs and buffer size.
This test leaves the standard Linux App host and Vulkan path unqualified.

Two effects need trial-specific support.

- [Terrain](../../../platforms/web/trial/landscape/Terrain.swift) uses
  the original SkSL. The host registers the program with Layers,
  compiles it once and resolves its handle during PaintRasterizer replay.
  Public Shading exposes colors and gradients. Collider appends a
  [package extension](../../../platforms/web/trial/EffectRecording.swift)
  to Landscape’s private GraphicsContext copy on each platform to
  record a path with the existing effect handle and uniform payload.
  Only the Landscape link replaces the shared NucleusUI object and module.
- VisualEffectView emits a rounded within-window backdrop. The public
  material API has no adjustable Gaussian sigma. The
  [trial executor](../../../platforms/web/trial/UIHost.swift) checks the
  paired normalized black material fill and replaces it with the lens
  finish recorded by the view. It uses the planned shape for a
  [Skia backdrop filter](../../../platforms/web/trial/Backdrop.hpp)
  at the requested radius. Hiding the lens suppresses both the filter
  and its contents. This executor accepts only the fixture's material
  and opaque or hidden paint layers. Revisit these extensions when
  NucleusUI supports custom effect fills and adjustable clear glass.

Follow [Linux replay](#replay-on-linux). From `collider/` use
`WEB_TRIAL=land` for the retained page, `live` for the original or
`linux-run` for a native window. Run each in its own terminal.
`linux-check` renders offscreen, then opens an isolated Xvfb window,
pauses it and switches scenes. The two Chrome probes use virtual X
with ANGLE Vulkan. After checking live motion and pause the driver
freezes animation time, resets and replays matching pointer and key
events. The new page also enters and exits fullscreen. The shorter
`probe-wayland-land` opens a temporary installed Chrome window with
normal GPU settings and checks pause, palette change and resize.

### Matched captures

The original Chrome 159.0.8154.58 comparison passed on the RTX 4090
with both ANGLE Vulkan and native Wayland ANGLE OpenGL. The
[Phase 4 replay](#normal-browser-acceptance) passed both Wayland probes
after one pause mismatch. No new kernel Xid appeared. The original GPU
fault remains open.
The Web Phase 4 rebuild produced the following byte counts with
`gzip -9nc`. Each row is independently linked. These sizes exclude
the page shell and shared handwritten adapter.

| Fixture | Wasm | Wasm gzip | Generated JS | JS gzip |
| --- | ---: | ---: | ---: | ---: |
| Original landscape | 9,085,896 | 3,397,882 | 110,997 | 27,425 |
| Orbit Studio | 14,689,098 | 5,072,417 | 204,358 | 48,546 |
| NucleusUI landscape | 12,274,451 | 4,621,351 | 111,010 | 27,352 |

Orbit also downloads the JavaScriptKit runtime (45,006 bytes, 8,177 gzip).
Its Wasm retains a 2,269,793-byte name section for diagnostics.
Both landscapes consume [one terrain shader](../../../platforms/web/trial/landscape/Terrain.sksl).
The original is an independent drawing reference for the retained
version. Both retained demos share scene execution, and all three pages
share [adapter selection](../../../platforms/web/trial/gpu.js) and
[Graphite queue completion](../../../platforms/web/Runtime/graphite.js).

The [comparison](../../../collider/internal/webtrial/parity_test.go)
measures mean absolute error across RGB channels on a 0–255 scale
at 1×. It excludes changing counters, and excludes the header with
its different backend badge for native comparisons.

| Comparison | States | Mean error range | Trial limit |
| --- | ---: | ---: | ---: |
| Original vs NucleusUI, 1340 × 820 | 15 | 0.515–0.646 | 2 |
| Original vs NucleusUI, 390 × 1110 | 3 | 1.144–1.273 | 2 |
| Terrain crop including glass, both widths | 18 | 0–0.380 | 1 |
| Linux raster vs Chrome NucleusUI | 4 | 0.049–0.167 | 1 |

The trial also checks local pixel changes for speed, wave height,
blur and lens movement, no change to the disabled blur slider and
exact restoration of the artwork after reset. Residual differences
include text metrics, slider thumb size, rounded pixel placement and
directly shaded previews where the original scales cached images.
Controls activate on release inside their bounds. The original buttons
acted on pointer down. These are fixture tolerances, independent of the
production backend gate.

## Pelagia

[Pelagia](../../../platforms/web/trial/Pelagia.swift) uses the Orbit
application host with a separate Swift root view and Wasm link. Animated
paths and gradients draw the jellyfish, plankton and water. The Swift
frame result requests another browser turn while the scene is playing.
Pause leaves input and resize active.

After [Linux replay](#replay-on-linux), run the following from `collider/`
and open [Pelagia](http://localhost:8791/).

```sh
WEB_TRIAL=pelagia collider --go-tool test -v -count=1 -timeout 0 ./internal/webtrial
```

Drag to steer the lead jellyfish. Tap the water to release bubbles.
Use the circular controls to freeze the scene and cycle its light.
The `probe-pelagia` virtual display check locates the bell before and
after a paused drag, requires identical idle captures and checks motion,
palette changes and narrow layout. Require identical 4K captures across
device replacement and the original paused pixels on return to 1340 × 820.
After changing the view, run the `web-products` stage and restart the
preview. Only `web.app.pelagia` should need a new link.

The interactive host retries a rejected canvas surface once on the next
animation tick. Only `uiFrame` result `-4` is safe to retry because Graphite
failed to wrap the texture before Swift dispatched input. Keep the event
queued, reconfigure the canvas and acquire a fresh texture. Report a
second rejection with texture and canvas dimensions, format, usage, device
generation, submission count, outstanding work and visibility.

The Pelagia probe substitutes a copy-only texture during animation and
again on a paused drag. Expect two Skia validation diagnostics. Require
continued motion without input and successful steering after the second
rejection. This reproduces the failure path seen after leaving Pelagia
open. The original texture properties were unavailable. Capture the
warning and any device loss or WebGPU errors if it recurs.

### Pelagia allocation lifetime

Run `probe-endurance-pelagia` separately on the virtual display. Compare
live allocations at the same extent after warmup, including four tab
background, freeze, resume and resize cycles. Replace the device and
require continued animation. Check both queue depth and frame progress.
The shorter `probe-pelagia` checks live growth over 180 completed submissions
against 16 MiB, allowing temporary staging with two frames outstanding.
Here the counter tracks completed submissions, not physical scanout.

On Chrome 159.0.8154.58 with the RTX 4090, the original run rose from
134,184,000 live bytes at frame 648 to 374,856,016 at frame 1,858.
Graphite reported a stable 50,405,804 context bytes. Seven registered
paint handles stayed live. Tracking one frame's allocations through
38 later frames found 167,423 bytes from SkPath construction and 18,020
from linear gradient creation alone. The observed growth can exhaust
Wasm memory. The earlier rejected canvas texture had no allocation
trace, so its cause remains unconfirmed.

The Swift snapshot imported the bridge values as pairs of plain
pointers. Even unoptimized IR omitted their destructors. In Swift's
`lib/ClangImporter/ImportDecl.cpp`, `setIsCxxNonTrivial` follows
`!canPassInRegisters()`. Emscripten libc++ ABI v2 marks
`shared_ptr` with `trivial_abi`. A minimal upstream reproducer should
return a class containing one shared pointer from C++, drop it in Swift
and observe destruction using a weak reference. Test copy lifetime too.
The [bridge](../../../backends/skia/Sources/SkiaGraphiteBridge/include/SkiaGraphite/Graphite.hpp)
now explicitly declares destruction and defaults copy and move operations.
The release object references `__release_weak` and the sampled frame
retained no traced allocations after the change. Reconsider the explicit
destructor only when both ownership and the endurance check pass without it.

The repaired run completed 11,502 submissions with a 21,364,736-byte
linear heap at every checkpoint. Live allocations were 5,818,656 bytes
after warmup and 6,545,080 at the final checkpoint. The 1080p resize
raised Graphite's reported context bytes to 151,069,100. Device replacement
returned them to 50,405,804 at 1340 × 820. These observations bound this
run only. They exclude browser process memory and physical GPU allocations.

### Pelagia frame pacing

Use multisampling for this moving path workload. The analytic path
spent CPU samples in Skia mask rasterization and upload preparation.
At 1920 × 1080 it copied 22.1 million R8 texels per frame from buffers
to textures and averaged 47.79 ms between frame starts. Changing only
the Graphite mode reduced those copies to 16,272 texels per frame and
the interval to 16.67 ms. At 4K the analytic interval was 139.83 ms.

Above 2048 pixels on either axis, record the scene once and replay it
under disjoint device clips up to 2048 × 1080. Balance the row heights
to reuse attachments across rows. Preserve the logical transform
and submit once. Only Pelagia opts in among the interactive scenes.
Keep up to two frames outstanding. Retire each submission asynchronously
and poll Graphite without waiting for newer submissions to finish.
Recreate the same configuration on device loss.

Installed Chrome 159.0.8154.58 on the RTX 4090 with forced Vulkan and a
60 Hz virtual display produced these initial 3840 × 2160 samples using
1024 × 1024 clips for the tiled cases. Desktop apps
shared the GPU. Times are mean milliseconds. The last column reports
Graphite context budgeted bytes in decimal MB after resize.

| Multisampled path | Intervals | Frame interval | Acquire through submit | Queue wait | Context MB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Full size, serialized | 90 | 32.97 | 2.67 | 23.48 | 402.66 |
| Tiled, serialized | 163 | 18.61 | 4.80 | 13.25 | 188.82 |
| Tiled, two outstanding | 185 | 16.67 | 4.49 | 9.46 | 188.82 |

For diagnosis, sample frame starts before current texture acquisition,
submission on return from `_uiFrame` and completion at the queue promise.
Run 1340 × 820, 1080p and 4K at scale one, dropping six frames per
extent. Count multisample texture creations and R8 buffer copies. The
full-size run created 97 depth attachments at 4096 × 3072. The tiled
run reused 1024 × 1024 and 1024 × 128 attachments. These short samples
measure submission pacing. Queue wait includes browser work and the
results do not establish Wayland presentation rate or total GPU memory.

With frame time fixed at zero, 366 of 8,294,400 captured pixels differed
between tiled and full-size multisampling. The peak channel change was
37. Three pixels differed within one pixel of internal tile boundaries.
Recheck coverage and pacing on Skia changes. Reopen tiling if playback
dominates preparation or the scene gains a neighborhood effect.

### Pelagia on high refresh displays

Keep the browser animation clock and two outstanding submissions. Cache
strand phases and speckle geometry in the Swift view. Evaluate shared
wave offsets once per bell. Keep all 48 segments per strand. At 4K the
balanced clips replay the picture four times instead of twelve and reuse
the 1080p attachments. Context budgeted memory after the resize fell from
188.82 to 151.07 MB. At time zero the new 1080p image matched exactly.
62 of 8,294,400 pixels changed at 4K with a peak channel change of 34.

The following traces used installed Chrome 159.0.8154.58 on Wayland with
ANGLE OpenGL, Vulkan WebGPU and the RTX 4090. Chrome reported an 8.333 ms
refresh interval. The desktop, other Chrome sessions and virtual seat
tests shared the machine. Exclude the replay that overlapped a build.
These short runs compare emulated canvas extents in a browser window.
Only the presentation column uses Chromium compositor feedback.
CPU measures acquisition through submit. Input starts at the synthetic
pointer timestamp and ends at submission. All times are milliseconds.

| Extent and version | CPU median | Input median / p95 | Mean presentation interval | Intervals over 12.5 ms |
| --- | ---: | ---: | ---: | ---: |
| 1080p original | 2.2 | 3.6 / 4.5 | 8.36 | 1 of 309 |
| 1080p balanced and cached | 2.0 | 3.5 / 6.1 | 8.61 | 5 of 305 |
| 1080p rebuilt with the rendering dependency change | 1.9 | 3.0 / 3.9 | 8.36 | 1 of 309 |
| 4K original | 4.0 | 5.4 / 11.5 | 8.44 | 3 of 302 |
| 4K balanced and cached | 2.6 | 4.1 / 4.8 | 8.33 | 0 of 304 |
| 4K rebuilt with the rendering dependency change | 2.5 | 4.0 / 5.2 | 8.39 | 3 of 304 |

The longest new 1080p interval was 62.99 ms. It overlapped a 70.56 ms
`SkiaOutputSurfaceImplOnGpu::SwapBuffers` slice. The rebuilt preview
kept the CPU reduction and recorded a maximum of 16.67 ms at 1080p.
The cause of the earlier gap remains open. The original and rebuilt
4K samples both had three long intervals. The lower CPU and input times
do not establish fewer missed presentations.
Chrome supplied no display trace ID for any of the 120 dragged events.
Keep physical input latency, scanout and 144 Hz operation unqualified.

On the virtual display, halving segment counts on short, thin background
strands gave the same 2.9 ms median 4K CPU time as full detail with the
balanced clips. In isolation the reduction changed channel values by up
to 104 levels. A SkSL water, beam and plankton experiment moved particle
animation into a procedural fragment shader and reduced that median to
2.7 ms. It changed particle placement and increased median queue wait from
5.1 to 5.5 ms in the reduced geometry comparison. Keep vector drawing.
Revisit GPU animation for higher particle counts with matching placement.

Run `probe-pace-pelagia` on the virtual display or coordinate
`probe-wayland-pace-pelagia` for one visible, disposable window.
Use the same Collider command as above with the chosen `WEB_TRIAL`.
Each pass saves `pace.pftrace` under its stage directory. Preserve it
before repeating. Frame log fields are width, start, CPU, queue wait,
outstanding count, input time (zero without input), context bytes and
recorder bytes. For each width omit the press frame and end with release.
Use the following Perfetto query to compare distinct full presentations
between the drag markers. Inspect long gaps against the enclosing browser
swap and queue events.

```sql
WITH bounds AS (
  SELECT substr(b.name,7) AS width, b.ts AS lo, e.ts AS hi
  FROM slice b JOIN slice e ON e.name='end-'||substr(b.name,7)
  WHERE b.name GLOB 'begin-*'
), presented AS (
  SELECT DISTINCT width, ts+dur AS finish
  FROM slice JOIN bounds ON ts BETWEEN lo AND hi
  WHERE name='PipelineReporter' AND dur>0
    AND extract_arg(arg_set_id,'frame_reporter.has_main_animation')=1
    AND extract_arg(arg_set_id,'frame_reporter.state')='STATE_PRESENTED_ALL'
), gaps AS (
  SELECT width, (finish-lag(finish) OVER (PARTITION BY width ORDER BY finish))/1e6 AS ms
  FROM presented
)
SELECT width,count(ms),round(avg(ms),2),round(percentile(ms,95),2),
       round(max(ms),2),sum(ms>12.5) FROM gaps GROUP BY width
```

## Orbit Studio

[Orbit Studio](../../../platforms/web/trial/Controls.swift) is a retained
NucleusUI print designer. The view imports only NucleusUI.
The root view lays out the artwork and panel. A StackView distributes
two Buttons. A Slider changes the petal count, a Toggle controls guide
rings and Labels display the current selection. A custom View records
the print through GraphicsContext. All of these objects persist across
browser events.

The [host](../../../platforms/web/Sources/WebHost/WebAppHost.swift) owns a WindowScene,
Window, UIContext, render commit sink, real resource host and retained
tree. WindowScene dispatches input and runs layout and publication.
PresentationWalk starts at the application's root context. The trial
executes the resulting paint quads with PaintRasterizer on the borrowed
Graphite canvas. It supports the opaque, unmasked paint layers in this
scene. It has no general compositor for effects, external images or
offscreen layers. The native Skia text backend uses SkParagraph,
HarfBuzz, ICU and an embedded Roboto face.

The [browser adapter](../../../platforms/web/trial/orbit.js) maps DOM
events to scene input, coalesces consecutive motion, requests animation
frames and waits asynchronously for completion. The browser receives
one canvas and a startup or error message. The frame return value also
reports the selected palette, petal count and guide visibility for the
test. The adapter does no control hit testing or drawing.

After [Linux replay](#replay-on-linux), start the `orbit` server.

Open [Orbit Studio](http://localhost:8789/). The earlier landscape
showcase and static gallery remain separate. The `probe-orbit` diagnostic
uses the virtual X display with forced Vulkan. Both probes drive Chrome
pointer and keyboard events. Check distinct prints after palette,
guide, drag and keyboard actions, exact restoration of the initial
print on reset and a new palette after narrow resize. Compare only
the artwork for these checks so control highlights cannot satisfy them.

On 2026-12-14 installed Chrome 159.0.8154.58 passed both probes on
the RTX 4090. Native Wayland kept ANGLE OpenGL and accelerated WebGPU
interop, with browser Vulkan and browser Graphite disabled. The app
changed from Apricot to Lagoon, toggled the rings off, dragged from
18 to 32 petals, stepped to 31 with Left Arrow, then reset to the
original print. The palette button worked again after resizing from
1340 × 820 to 390 × 1110. All eight artwork regions matched across
the two probes. Full captures differed after focus within the outer
four pixels of the viewport. No new kernel Xid appeared.

The local server serves uncompressed assets. The [size comparison](#matched-captures)
uses the same build configuration for all three fixtures,
including the embedded font. The test measures correctness and makes
no claim about sustained frame rate.

### Browser-only build adaptations

The [framework recipe](../../../collider/internal/webframework/tasks.go)
generates private compiler inputs outside the source tree. Both the Linux
reference and browser trial append the same effect recording extension
to their copy of GraphicsContext. The public shading API remains unchanged.

- Compile the UI sources except retained observation and its storage
  and cancellation calls. This Swift snapshot lacks Observation and
  Synchronization for Emscripten. Revisit when the SDK supplies them.
- System Phase 5 removed the need to rewrite drag data, local file
  access, math imports and the layer append index. The trial compiles
  the shared implementations with the private WasmLibc module alias.
  Resolve the portable import order from Collider, including
  NucleusTextEditing after NucleusTextMetrics. Both hosts use the
  typography framework's SecureMemoryC.
- The [renderer recipe](../../../collider/internal/webrender/adapt.go)
  replaces Fontconfig discovery with the embedded font manager. Give the
  textual C++ standard headers a single module owner across drawing and
  text. Copy three optional C++ results into Swift-owned values before
  their borrows expire. Recheck the unmodified native interfaces when
  the importer and libc++ overlay change.

The host retains one scene until explicit disconnect. A terminal
`pagehide` or native shutdown disconnects it. A page entering the
back-forward cache retains its scene. The synchronous frame entry
borrows the canvas for one call. Orbit has no document binding and
reports the pasteboard as unavailable. The Orbit probe qualifies entry,
executor progress and recovery for one scene. [Field Notes](web-platform-qualification.md#field-notes)
exercises editing, clipboard and accessibility projection. Observation
and multiple windows remain open. The development snapshot warns about
executor isolation at isolated deinitializers. Resolve those diagnostics
and verify object retirement before expanding the lifetime contract.

## Showcase and GPU fault

Keep the live showcase off the shared desktop. On 2026-12-14 opening
the interactive page in Chrome coincided with a browser freeze. The
kernel recorded an NVIDIA Xid 31 virtual write fault on Chrome's GPU
process and Xid 154 requesting OS reboot on both GPUs eight seconds
later. The fault preceded the pinned headless showcase run in the
available logs. GPU process identity alone cannot attribute the fault
to a tab, shader, browser implementation or driver. A separate installed
headless Chrome probe had no hardware adapter by default. Its Vulkan
probe after the fault failed the motion check. Treat that result as
inconclusive.

The [Swift scene](../../../platforms/web/trial/Showcase.swift) owns
layout, controls and animation. The [drawing code](../../../platforms/web/trial/Showcase.hpp)
uses the shared rasterizer, shaped titles, an animated runtime shader,
cached thumbnails and a draggable backdrop filter. The `build` suite
compiles and links this experiment without starting Chrome. The
isolated `view-vulkan` run on the pinned shell captured desktop
and narrow layouts and passed the
pause and scene switch checks. This does not qualify desktop Chrome.

The local [preview](../../../platforms/web/trial/preview.html) serves
only saved images and HTML. From `collider/`, generate captures in
`.nucleus/web-trial/capture` and check the kernel log before starting
[the static gallery](http://localhost:8787/).

```sh
WEB_TRIAL=view-vulkan collider --go-tool test -v -count=1 -timeout 90s ./internal/webtrial
WEB_TRIAL=serve collider --go-tool test -v -count=1 -timeout 0 ./internal/webtrial
```

For an explicit interactive test after building showcase, run
`WEB_TRIAL=live collider --go-tool test -v -count=1 -timeout 0 ./internal/webtrial`
from `collider/` and open [the live trial](http://localhost:8788/).
This separate loopback server runs the full workload in the visiting
browser. The original freeze remains unexplained. Space pauses motion,
the arrow keys switch scenes and dragging moves the glass.

Capture files are local artifacts. Keep live view, view-chrome and
view-vulkan trials separate from this server.

### Isolated fault investigation

The first Xid 31 reported a CE0 virtual write to an unmapped page in
Chrome at 20:06:16 UTC. The pinned shell started two seconds later.
Separate the earlier Xid 13 shader multiprocessor faults from this
incident. On December 10–11 all 25 distinct faulting DispatchWorker
PIDs matched Linux host integration test executables with no arguments.
The desktop release exit test reproduced that process pattern after
reboot and passed once without an Xid. The historical test logs are
unavailable. Neither attribution to that test nor a connection to
Chrome is established.

On December 14 after reboot, installed Chrome 159.0.8154.58 with
Vulkan ANGLE on an RTX 4090 (620.73.04) completed all eight stages
under Xvfb without a new Xid. The preferred canvas format matched
the requested rgba8unorm. The first three stages produced opaque
blue samples. Layout, landscape, thumbnails and glass produced
155, 4839, 4983 and 4984 distinct sampled colors respectively at
1340 × 820. These counts detect gross capture failures and are
not visual parity thresholds. Motion, pause, scene switch and
390 × 1110 resize passed. No stage exercised desktop scanout.

Two negative controls failed independently of the kernel fault.
With default graphics settings under Xvfb (`probe-default`), Chrome
selected llvmpipe and offered no hardware adapter. With Vulkan in
installed headless Chrome (`probe-headless`), even the standalone
WebGPU clear completed but DevTools captured transparent black.
The same transparent captures occurred through the single-frame
glass stage. The motion assertion also failed on this clean boot.
Reject transparent captures even on successful queue completion.
This establishes a separate capture or presentation problem without
Swift or Skia. It does not locate the failure inside Chrome.

After building showcase, run one stage at a time from `collider/`
with the qualified render node exported as below. Install Xvfb and
xauth on the host. The [runner](../../../collider/internal/webtrial/trial_test.go)
uses a fresh profile and private network, display and device namespace.
The kernel driver remains shared. Save stderr and inspect kernel
events after each stage. Stop on any new Xid or failed assertion.

```sh
since=$(date --iso-8601=seconds)
WEB_TRIAL=probe-clear collider --go-tool test -v -count=1 -timeout 90s ./internal/webtrial
journalctl -b -k --since "$since" -g 'NVRM: Xid'
```

Advance from `probe-clear` to `probe-copy` (offscreen clear and texture
copy), then `probe-import` (Graphite canvas clear), `probe-layout`
(Swift scene and text), `probe-sky`, `probe-images`, `probe-glass`
and `probe-motion`. Each probe writes only to its own capture directory.
The host imports the current texture once per frame. Graphite wraps
it without destroying the borrowed texture. Submission precedes the
first yield and the next frame waits asynchronously for queue and
Graphite completion. This review found no explicit reuse across resize.

### Native Wayland with normal graphics selection

Qualify the browser's existing graphics path first. The post-reboot
Chrome 159.0.8154.58 report showed Wayland, GaneshGL and ANGLE OpenGL
on the RTX 4090. Chrome's Vulkan compositor and Graphite were disabled.
Dawn reported available Vulkan adapters and WebGPU interop was
accelerated. The [Chromium interop check](https://github.com/chromium/chromium/blob/dddaafb376caed960222ec039fe068737c3bb2db/gpu/config/gpu_util.cc)
distinguishes Vulkan WebGPU with GL compositing from a Vulkan compositor.
This report cannot establish which adapter the original tab acquired.

Run `probe-wayland-adapter` first using the command above. This mode
shares the active Wayland socket with a disposable browser in the
offline namespace. It checks ANGLE device identity, OpenGL, hardware
compositing, WebGPU and Vulkan/GL interop before requesting a device
in a hidden target. The test exposes the selected GPU only. It does
not enable Vulkan, Graphite, unsafe WebGPU or blocklist overrides.
The adapter and device succeeded after reboot. A hidden target did
not deliver the first animation callback even with focus emulation.

Drawing stages use a temporary Chrome window on the active desktop.
Use `probe-wayland-clear` then the same suffixes as the virtual
display sequence. Inspect the kernel after each stage. Keep the
gallery static while investigating the original fault.

On December 14 the installed browser passed all eight drawing stages
on native Wayland with no new kernel Xid. Each process reported the
RTX 4090 OpenGL renderer, accelerated WebGPU via Vulkan/GL interop,
browser Vulkan and Graphite disabled, and preferred rgba8unorm.
The Wayland Vulkan warning also occurred during successful runs.
The seven static 1340 × 820 DevTools PNGs matched the corresponding
forced Vulkan Xvfb captures byte for byte. The motion check passed
pause, scene selection and narrow resize. Its initial image depends
on capture time and was excluded from the byte comparison.

This verifies a short run of the application Graphite path under the
desktop's normal graphics selection. The namespace replaces Chrome's
sandbox, restricts GPU access and uses an empty profile. DevTools
captures do not verify scanout. The fault did not reproduce. Test
sustained presentation, ordinary tab lifetime and repeated resize with
kernel monitoring before qualifying the desktop path. Do not attribute
the original fault to interop or change the user's graphics settings
based on this evidence.

## Replay on Linux

Use a fresh worktree after `collider setup --install`, with Node on PATH
(25.8.1 here), unzip, patch, Bubblewrap and an NVIDIA Vulkan ICD. Use
Ubuntu 26.04 x86_64 with CMake, Ninja, LLVM and Clang 22 development
packages, Clang 21 and zlib development files for this recipe. Set
`NUCLEUS_TEST_DRM_RENDER_NODE` to the approved render node before starting.
The [opt-in Collider test](../../../collider/internal/webtrial/trial_test.go)
uses the Go tool entry point so a normal build, Go suite or hosted job
does not acquire a browser graphics SDK or require a GPU.

Install GTK 4 development files, pkg-config, Xvfb and Chrome for the
interactive probes. Check the kernel log and read the [fault report](#showcase-and-gpu-fault)
before GPU work. Use a clean checkout and an idle build machine.

```sh
collider plan wasm.frame skia.prebuilt.linux-x86_64
cd collider
for stage in prepare build qualify
do
    WEB_TRIAL="$stage" collider --go-tool test -count=1 -timeout 90m -v ./internal/webtrial || exit 1
done
```

Run `prepare` once per fresh worktree for the standalone compiler
comparisons, native WebGPU reference and pinned test browser. The
`build` stage resolves Skia, SkParagraph and the Swift application
products. Their recipes apply the [experimental delta](../../../platforms/web/patches/emdawn.patch)
and the [Emdawn loss fix](../../../platforms/web/patches/device-loss.patch).
Compilation runs offline. The [SDK recipe](../../../collider/internal/websdk/sdk.go)
accepts a SHA-256 verified compiler archive at `.nucleus/snapshot.tar.gz`
or via `WEB_TRIAL_SWIFT_ARCHIVE`. Repeat from fresh inputs after changes
to dependencies, patches or toolchain configuration.

The [suite](../../../collider/internal/webtrial/suite_test.go) builds
both Swift variants and the Linux reference. It checks the clean Git
tree and SHA-256 of the executables, Wasm, glue, browser runtime,
references and font before and after qualification. Keep outputs in
`.nucleus/web-trial`. The build exports the
[keyed browser products](web-platform-qualification.md#browser-build-products).
Run `web-products` alone to refresh them for a diagnostic run.
The HTTP preview and Chromium application probes consume the exported
[static sites](web-platform-qualification.md#static-browser-sites).
Use Python 3 for ordinary nested deployments and the controlled HTTP
fixture for Field Notes fault injection. A diagnostic export cannot issue a grouped
qualification manifest. Record the browser and adapter separately.

`qualify` runs the Linux check, GPU controls, matched canvas and hybrid
paths, bounded animated text, Orbit, Pelagia, Field Notes on
[both targets](web-platform-qualification.md#retained-paint-and-recording) and landscape
comparison. Grouped probes compare kernel NVIDIA Xid records before and
after each GPU run. Stop on a new fault. Run `qualify-wayland` separately
with permission to show two temporary installed Chrome windows. Use
individual stages only for diagnosis, with manual journal checks.
For example, from `collider/` run the following in separate sessions.

```sh
WEB_TRIAL=qualify-wayland collider --go-tool test -v -count=1 -timeout 10m ./internal/webtrial
WEB_TRIAL=land collider --go-tool test -v -count=1 -timeout 0 ./internal/webtrial
```

Each local server snapshots its assets at startup. Restart after a rebuild.

The [browser runner](../../../platforms/web/trial/run.js) uses pinned
Chrome Headless Shell 159.0.8154.59 with a fresh offline profile and
local files. Only the selected DRM and NVIDIA device nodes are exposed.
The shell runs inside Bubblewrap with its nested sandbox disabled.
Require the actual model from the selected PCI device, NVIDIA vendor and
a non-fallback adapter. The initial Vulkan surface configuration failed
with `vkCreateInstance -7` and the runner rejected SwiftShader before
drawing. Native Vulkan with the presentation surface disabled passed on
RTX 4090, device 0x2684, driver 620.73.04. Developer WebGPU, unsafe API
and blocklist flags limit this evidence to a controlled hardware trial.
Repeat with [ordinary browser policy](https://developer.chrome.com/docs/web-platform/webgpu/troubleshooting-tips)
and a secure served origin before claiming deployment support.

### Phase 5 replay

On 2026-12-14 a fresh checkout built 1,312 Skia actions and the
Emscripten Swift standard library. Linux Skia reused `8858db7a16d5`.
The ten headless GPU controls passed, as did the original and both
retained demos, the Linux reference and the comparisons above. The
landscape tests disconnected and recreated a scene after interaction
on Linux and in Chrome. Both restored the initial control state.
Chrome 159.0.8154.58 also passed both installed Wayland probes with
ANGLE OpenGL and WebGPU Vulkan/GL interop. No new Xid appeared.
These are correctness checks. Performance numbers below describe
the earlier controlled experiments.

`collider test 'wasm-*'` executed all ten native and Chromium
comparisons in an isolated Collider cache. There, `collider build
wasm.frame wasm.app --reproduce` reproduced `5135cda1a2e2` and
`29d752aaae3b` and their portable modules. The shared cache lacked
those two stored baselines on the first attempt. Native byte
reproduction remains unverified because the host development packages
differ from the declared Linux role.

### Replay after the backend move

At `edc00cc6` the renderer, its bridges and text shaping moved to
`backends/skia/`. On 2026-12-15 the `build` and `qualify` stages passed
all 23 checks on the RTX 4090, driver 620.73.04, with no new Xid. They
reused the prepared compilers and the pinned browser, on a shared
desktop with no other local build. `qualify-wayland` was not repeated,
so the installed Chrome acceptance on Wayland is unobserved for the
moved sources.

## Toolchain findings

The release control uses [full Swift 6.4.3](https://www.swift.org/documentation/articles/wasm-getting-started.html)
with its matching SDK, static optimized objects and wasm32 single-thread
ABI. The existing [frame fixture](../../../integration-tests/wasm-frame/main.swift)
still checks the scene walk, damage, paint dependencies, glyph positions,
blocked submission, stale completion and exactly-once release. The
[additional Swift entry](../../../platforms/web/trial/Batch.swift) prepares
a real paint request and sends a four-byte extent and texel description
per frame. The combined build calls C directly from Swift. The split
control passes that value through JS with independent heaps, no pointer
exchange and no transferred pixel buffers. The draw target is an opaque
per-turn resource held by the JS owner.

Repeat these 6.4.3 negative controls individually with the same command and
`WEB_TRIAL` value. Expect a nonzero exit and verify the specific diagnostic.

| Probe | Observed boundary |
| --- | --- |
| bare, freestanding | Swift rejected both wasm32-unknown-emscripten and wasm32-unknown-unknown as unknown targets. |
| cxx | Default C++ interop hit a cyclic Clang import from SwiftWASILibc through std_inttypes_h back to SwiftWASILibc. |
| headers | Removing C++ standard includes let the object compile. The reactor link then failed to find libswiftCxx. This does not establish usable C++ bindings. |
| combine | Emscripten linked the Swift runtime and framework objects up to unresolved `errno`, `__wasi_args_sizes_get` and `__wasi_args_get`. |

Rebuilding the release runtime's CommandLine, Random and Stubs objects
against Emscripten libc removed the handwritten errno and argument
definitions. The release fixture sets an empty argument vector through
Swift's private override with the Swift calling convention. Its
[private source delta](../../../platforms/web/trial/swift-browser.patch)
enables getentropy and recognizes libc++'s `std.__2` inline namespace.
This mixed SDK experiment remains a diagnostic control.

### Full Swift targeting Emscripten

Prefer the December 11 development snapshot's
[Emscripten target](https://github.com/swiftlang/swift/blob/85458febdc1f1fd3eb5b7e2aa6116ed7f41a0b4f/utils/swift_build_support/swift_build_support/products/emscriptenstdlib.py)
for follow-up qualification. Build the full single-threaded Swift
standard library, Cxx, concurrency, string processing and EmscriptenLibc
against Emscripten 7.0.5's sysroot. Recompile all ten frame modules and
the fixture for `wasm32-unknown-emscripten`. A compiler module alias
selects EmscriptenLibc for existing conditional math imports. Replace
the alias with explicit platform selection when adopting this SDK.
Emscripten owns startup, libc, libc++, dlmalloc, growing linear memory
and one function table. Link swiftrt once. Use the upstream
[argument implementation](https://github.com/swiftlang/swift/blob/85458febdc1f1fd3eb5b7e2aa6116ed7f41a0b4f/stdlib/public/CommandLineSupport/CommandLine.cpp)
and supply its UTF-8 helpers in generated glue. No argument override,
replacement Swift runtime object or WASI startup enters this link.

Three importer problems remain. Importing modular libc++ exposed musl
math macros inside qualified calls such as `__math::signbit` and missed
xlocale.h. Give the importer textual libc headers, a private libc++
include tree without its module map and Emscripten's compat directory.
The [SwiftifyImport macro](https://github.com/swiftlang/swift/blob/85458febdc1f1fd3eb5b7e2aa6116ed7f41a0b4f/lib/Macros/Sources/SwiftMacros/SwiftifyImportMacro.swift)
misses `std.__2.span`, leaving __cxxConst and raw span conversion errors.
Rebuild that host plugin with the additional prefix. The snapshot defines
SWIFT_ESCAPABLE as SWIFT_SELF_CONTAINED. Remove the duplicate annotation
only in the importer copy of Graphite.hpp. These are trial inputs.
Require an unmodified SDK and a single compatible header before adoption.

The [paint client](../../../platforms/web/trial/Renderer.swift) calls
the existing [PaintRasterizer](../../../backends/skia/Sources/Renderer/render/PaintRasterizer.swift)
and [Drawing.cpp](../../../backends/skia/Sources/SkiaGraphiteBridge/Drawing.cpp)
for the gradient path, transformed multiply shape, sampled image and
runtime shader. C++ lends handles during each synchronous group. Keep
the remaining shaping, backdrop and mask orchestration in the fixture.
Exercise a real throw caught inside interopOr. Enable
[Wasm exceptions](https://emscripten.org/docs/porting/exceptions.html)
for the bridge and [Wasm longjmp](https://emscripten.org/docs/porting/setjmp-longjmp.html)
for Skia dependencies. Mismatched FreeType and PNG objects required
emscripten_longjmp. No exception crosses Swift.

The [task fixture](../../../platforms/web/trial/Jobs.swift) checks argv,
requests randomness and services a TaskExecutor one job per browser turn.
Suspend on a checked continuation, force malloc to grow memory, verify
the old JS view detached, resume on another turn and check the retained
array and result 42 before redrawing. This proves explicit scheduling.
Default executor progress, deadlines and cancellation still need tests.

The standalone Swift reactor exports memory, `_initialize`, submitFrame,
completeFrame and batch. It retained the [14 runtime imports](web-platform-qualification.md#browser-runtime).
Graphite alone had 88 imports and 51 exports. The release combined build
had 89 and 55. The snapshot initially exported 17,983 symbols including
Swift property accessors. The Wasm object marked these EXPORTED and
NO_STRIP. For this closed link unit, pass `-Xfrontend -internalize-at-link`
to both the standard library and client modules. This suppresses
[unconditional retention](https://github.com/swiftlang/swift/blob/85458febdc1f1fd3eb5b7e2aa6116ed7f41a0b4f/lib/IRGen/GenDecl.cpp)
and reduced the 11,934,476 byte Wasm and approximately 2.2 MiB loader
to the sizes below. The final browser build had 93 imports and 83 exports.
Reassess for separately linked clients. Inspect with
`WebAssembly.Module.imports` and `WebAssembly.Module.exports` on the built
bytes. Even Graphite alone imported fd_close, fd_write, fd_read,
environ_sizes_get, environ_get, fd_seek, fd_pread and clock_time_get
under wasi_snapshot_preview1. Full Swift added random_get and the
snapshot also pulled in clock_res_get. Emscripten provides these in its
generated loader. Zero Swift WASI SDK dependencies and zero WASI imports
are separate gates. To close the latter, eliminate the underlying libc
dependencies or obtain a supported browser implementation, then repeat
the portable suite. Renaming the namespace leaves the same obligations.

## Skia and submission

The [CanvasKit recipe](web-platform-qualification.md#rendering-decision)
at 8545bf8a scheduled a native Dawn CMake build, which stopped looking
for Abseil. Remove that GN edge while preserving SK_DAWN and the Graphite
sources. Disable Ganesh, GL and native Vulkan in Skia. Use the
[Emscripten port pin](https://github.com/emscripten-core/emscripten/blob/7.0.5/tools/ports/emdawnwebgpu.py)
v20261105.214757 for both headers and JS glue. No native Dawn archive
enters the link. [Emdawnwebgpu](https://dawn.googlesource.com/dawn/+/refs/heads/main/src/emdawnwebgpu/pkg/README.md)
does not promise a stable C++ interface.

The unmodified browser branches failed on WGPUBufferMapAsyncStatus,
SupportedLimits, old copy and timestamp structures, shader descriptors,
vertex step modes and callback signatures. Current
[upstream DawnBuffer](https://github.com/google/skia/blob/1799c7bd58ca42ce0f17c5da5922ead08d21c43f/src/gpu/graphite/dawn/DawnBuffer.cpp)
also contains the old map status. The patch selects modern descriptors
and spontaneous map and queue callbacks. Make entry into synchronous
scoped error collection fail immediately. Use a
[non-yielding context](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/include/gpu/graphite/dawn/DawnBackendContext.h)
without a tick function. This disables CPU synchronization and Graphite's
wait-on-use async pipelines. No [Asyncify](https://emscripten.org/docs/porting/asyncify.html),
nested event pump or synchronous GPU wait was required. The queue callback
signals progress even on error. Treat it only as retirement progress and
fail separately on device errors, loss or wrong pixels.

The [drawing probe](../../../platforms/web/trial/draw.cpp) imports the
browser device, takes its queue and wraps an actual GPUTexture. It records
one ordered group with a clipped antialiased quadratic path, gradient,
multiply circle, backdrop blur, ICU and HarfBuzz shaping of “Wi office”
in Roboto, filtered image, translated opacity layer, destination-in mask
and green runtime shader. Submit without CPU sync. In hybrid mode a WGSL
pass samples the same RGBA8 texture and blends over blue on that queue
for the small fixtures and over transparent black for matched output.
No JS calls represent individual paint operations. The browser owns
allocation and destruction. Skia retains the imported texture through
recording and submission. Acquire a new canvas texture and finish encoding
before yielding. Await [queue completion](https://www.w3.org/TR/webgpu/#dom-gpuqueue-onsubmittedworkdone),
poll Graphite on later turns if necessary and drain before destroying the
recorder and context. Limit outstanding frames to one.

The browser detached each canvas with its last submission outstanding,
replaced 128×96 at 1× with 256×192 at 2×, rejected an invalid async
pipeline with shader diagnostics, destroyed the drained device, observed
loss and rebuilt both sizes with new instances from the same descriptions.
After Graphite drained, a separate 4 KiB upload and pending map tested
invalidation at device destruction. Both generations rejected the map
with AbortError. Unexpected loss during Graphite work still needs
cancellation and abandonment tests. Preserve device generations
independently of canvas generations.

## Measurements

Instrumented runs on 2026-12-14 with other Chrome processes and the
desktop active. Nearby GPU samples ranged from 21 to 39 percent and
1,344 to 1,513 MiB used. No exclusive seat.
Treat the results as feasibility measurements. All times are milliseconds.
Start at runner entry after loading the test script. Device includes the
adapter request. Module setup includes instrumentation, Wasm compilation,
instantiation and Graphite setup where applicable. The Swift submission
check and composition pipeline follow. Submit and done are cumulative through
the first queue submission group and its completion. Rebuild is first
completion on a replacement device in the same page.

| Path | Device | Modules and setup after device | Submit | Done | Rebuild |
| --- | ---: | ---: | ---: | ---: | ---: |
| Direct Swift textured control | 55.2 | 19.2 | 102.2 | 117.6 | 92.0 |
| Graphite to canvas without Swift | 54.1 | 44.6 | 144.1 | 382.1 | 120.5 |
| Split hybrid | 49.9 | 66.3 | 184.0 | 404.0 | 133.2 |
| Release single hybrid | 50.0 | 41.9 | 175.3 | 393.5 | 125.6 |
| Emscripten Swift hybrid | 50.6 | 42.0 | 180.8 | 394.0 | 123.4 |
| Matched canvas starting at 1080p | 50.0 | 40.7 | 170.9 | 409.5 | 153.7 |
| Matched hybrid starting at 1080p | 53.6 | 39.1 | 188.6 | 425.7 | 154.4 |

Means of the middle 30 of 32 frames at each size follow. CPU is elapsed
encoding through submission including JS instrumentation. GPU sums
timestamp-query intervals inside passes, excluding transfers and gaps.
Queue includes CPU and asynchronous completion. Mapping the query result
happens afterwards. No visible presentation time or throughput follows
from these serialized timings.

| Path | CPU 1× / 2× | GPU 1× / 2× | Queue 1× / 2× |
| --- | ---: | ---: | ---: |
| Direct | 0.063 / 0.053 | 0.0036 / 0.0038 | 2.493 / 1.870 |
| Graphite canvas | 0.370 / 0.350 | 0.0318 / 0.0373 | 3.227 / 3.230 |
| Split hybrid | 0.473 / 0.410 | 0.0394 / 0.0461 | 1.343 / 1.283 |
| Release single hybrid | 0.497 / 0.417 | 0.0397 / 0.0461 | 1.530 / 1.307 |
| Emscripten Swift hybrid | 0.440 / 0.420 | 0.0396 / 0.0453 | 1.137 / 1.333 |

The direct control uploads four bytes per frame and draws one triangle.
It does far less work. The canvas control also omits Swift and the final
blend. Repeat with matched content and scheduling before attributing
queue differences to an implementation. The hybrid paths used nine
passes per frame. Graphite used eight. Over 64 frames the single hybrid
created 25 textures, 16 buffers requesting 419,516 bytes including
instrumentation, 21 shader modules, ten synchronous-API render pipelines
and one asynchronous composition pipeline. Nine Graphite pipelines
appeared by the end of 1×. One more appeared at 2×. The browser owns
actual compilation timing. Capture WGSL and driver traces before
attributing first-frame delay to shader translation.

Graphite with and without composition issued 64 internal
texture copies totalling 326,912 texels. The handoff added none. Buffer
uploads covered four RGBA texels and 101,376 R8 texels plus 288 bytes
of queue buffer writes. These are logical API counts, excluding row
padding, mapped writes and driver transfers. Verification copied four
single pixels and four full images to CPU outside steady samples.
Timestamp readbacks are instrumentation. Measure physical allocations,
GPU residency and staging peaks separately.

The small Graphite module called JS imports 326 times on the first frame,
238 on the resized frame and 190 on each last sample. Count each shared
import object once. A calibration of 100,000 instrumented scalar imports
took 1.0 ms against 0–0.1 ms in Wasm. This includes the counter and timer
quantization. It cannot price a GPU descriptor call. Swift makes one
batch export per frame in split mode followed by a JS call to Graphite.
Single mode replaces those two entries with one Swift render export.
Both still pay Emdawn's device API crossings.

| Component | Raw bytes | gzip -9n bytes |
| --- | ---: | ---: |
| Swift reactor | 8,314,262 | 2,201,271 |
| Graphite Wasm | 5,806,307 | 2,287,847 |
| Graphite ES module | 107,379 | 26,606 |
| Release combined Wasm | 9,713,674 | 3,673,685 |
| Release combined ES module | 107,640 | 26,688 |
| Emscripten Swift combined Wasm | 9,048,480 | 3,382,629 |
| Emscripten Swift combined ES module | 111,157 | 27,453 |
| Roboto source | 35,408 | 20,066 |
| Reduced ICU source data | 864,880 | 460,830 |
| Instrumented runner | 22,461 | 6,429 |
| Generated upstream test page | 2,109 | 870 |

Font and reduced Flutter ICU data are embedded. Do not add them again.
Sizes are local file measurements, excluding test references and HTTP
overhead. The standalone Swift linker and Emscripten optimize differently.
Recompare with matched stripping before assigning savings to module count.
The Emscripten Swift heap grew from 20,185,088 to 24,248,320 bytes
in the suspension probe. Release single used 20,840,448 bytes versus
19,529,728 and 1,441,792 separately. For the small Emscripten Swift
workload mallinfo reported 1,406,720 bytes allocated before close and
1,160,384 afterwards. The large workload reported 1,503,864 and
1,220,016. These snapshots include runtime caches.

### Matched canvas and hybrid

Scale the same 128×96 logical scene independently on both axes to fill
1920×1080 and 3840×2160. This stresses large masks, text and effects.
It does not model a denser UI. Use the same Emscripten Swift module and
scene for both paths. Canvas wraps the current texture. Hybrid draws to
a reusable texture, samples it over transparent black and adds one
render pass. Control is the separate minimal textured triangle.

| Path | CPU 1080p / 4K | GPU passes 1080p / 4K | Queue 1080p / 4K |
| --- | ---: | ---: | ---: |
| Control | 0.090 / 0.093 | 0.009 / 0.030 | 2.193 / 2.680 |
| Canvas | 0.570 / 0.767 | 0.109 / 0.638 | 3.550 / 23.773 |
| Hybrid | 0.530 / 0.813 | 0.107 / 0.651 | 1.433 / 24.760 |

The 4K gap between pass time and queue completion prompted independent
budget changes. The pinned recorder and context default to 256 MiB each.
Suffix 512 changes only the recorder. Context changes only the context
to 512 MiB. Suffix 768 changes only the context to 768 MiB. Counts below
subtract the preceding 1080p run and include the hybrid output texture.

| 4K change | Canvas / hybrid texture creations over 32 frames | Queue mean | Queue median | Queue p95 |
| --- | ---: | ---: | ---: | ---: |
| Default | 356 / 357 | 23.77 / 24.76 | 23.7 / 24.6 | 24.6 / 26.3 |
| Recorder 512 | 356 / 357 | 23.93 / 24.11 | 23.9 / 24.0 | 25.1 / 25.3 |
| Context 512 | 72 / 73 | 12.08 / 12.54 | 11.95 / 12.25 | 13.1 / 14.8 |
| Context 768 | 10 / 11 | 3.44 / 3.43 | 3.3 / 3.4 | 4.4 / 4.0 |

At the last 4K sample Graphite reported 63,929,344 recorder bytes and
709,036,460 context bytes at default limits. The latter reached
759,368,108 with the larger context budget. Budgeted resources can exceed
the cache limit. These figures do not measure physical residency. Last
frame import calls fell from 367 to 301. Both paths issued 64 internal
texture copies covering 52,494,016 texels across both sizes, four RGBA
and 2,930,176 R8 texels of buffer uploads and 416 queue-write bytes.
The hybrid pass added no copy. Graphite created 18 render pipelines
including seven new ones at resize. The hybrid added one async pipeline.
The result implicates context resource reuse. It does not identify
individual driver stalls. Avoid setting a global 768 MiB default. Bound
effect layers, trace lifetimes and qualify pressure, eviction and several
canvases before choosing a per-device budget.

Final canvas SHA-256 matched across both paths, budget settings, first
and last samples and reconstruction. Prefixes were `07f1a08f` and
`df4d3925`. Relative to native raster, 1080p had mean channel error
0.226, maximum 227 at (653, 775) and 32,464 channels over eight. At
4K the values were 0.072, 122 at (1090, 1790) and 34,517. Both maxima
were green near the text baseline. Isolate glyph coverage and hinting
before accepting local differences.

### Reducing attachment pressure

Inspect WebGPU texture descriptors per extent. The default 4K run
requested four-sample RGBA8 and depth24plus-stencil8 pairs at
4096×3072 and 4096×2048. The color attachments alone account for
192 and 128 MiB of nominal sample storage. Depth storage depends on
the implementation. Graphite rounds attachment sizes and uses the
target extent on clear in the pinned
[render pass task](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/task/RenderPassTask.cpp).
The exported source declares fInternalMSAATileSize but the pinned
Graphite implementation has no reader for it.

Run each variant against the unmodified drawing strategy on a separate
device first. Keep sampled reference pixels only for qualification.
The keys in the textures log give width, height, format, sample count,
usage and label. Each extent resets this histogram. The metrics counters
remain cumulative. These tests use the same headless workstation with
the desktop and Chrome active. Nearby GPU use reached 41 percent with
1,421 MiB used. Measure only serialized completion here.

- **Bound** supplies the known translated 40×28 image extent as the
  opacity layer hint. The mask only removes coverage. Keep the full
  clip for effects that can contribute outside the source.
- **Tiles** clips path and text draws to disjoint 2048×1024 device
  regions at 4K. Snap and insert before the group and after each region.
  Restore the original transform inside the clip. Submit once from
  Graphite. Apply the backdrop blur once after its full source exists.
  Record pointwise groups once into a local SkPicture and replay under
  each clip. The original measurements below repeated Swift preparation
  for each path region.
- **Compact** combines the layer hint with 1024×1024 regions at 4K.
  Set context and recorder budgets to 128 and 64 MiB respectively.
  The application output, browser resources and instrumentation have
  separate costs. These settings do not cap physical memory.
- **Analytic** sets Graphite's fAvoidDepthMode. This replaces multisampled
  path rendering with analytic coverage and changes depth handling.
- **Motion** uses the same smaller budgets, scales the first paint
  group horizontally by 1 + frame / 4096 for frames 1 through 30 and
  returns to identity for frame 31. Render 1080p, 4K and 1080p again.
  Sample frames 0, 16 and 31, using matching native raster references
  and baseline Graphite output. Average the other 29 frames.
- **Text** retains a separate shaped blob for each of the two scales.
  Assert identical hashes on return to an extent and on reconstruction,
  and require a different hash during motion.

Results for static direct canvas at 4K follow. Bytes are end-of-extent
Graphite budget counters, excluding the output. Texture counts cover
all 32 frames at this size. The changed column counts RGBA channel
values differing from the default GPU output out of 33,177,600.

| Strategy | Context bytes | Recorder bytes | Textures | Mean queue ms | Changed |
| --- | ---: | ---: | ---: | ---: | ---: |
| Default | 709,036,460 | 63,929,344 | 356 | 24.91 | 0 |
| Bound | 692,259,244 | 30,374,912 | 324 | 24.34 | 5 |
| Tiles | 264,704,428 | 67,533,824 | 22 | 4.47 | 25 |
| Compact | 96,932,268 | 22,772,736 | 19 | 4.19 | 16 |
| BoundAnalytic | 76,204 | 46,084,777 | 5 | 3.96 | 69,581 |

The smaller regions reduced the nominal working set enough to reuse
attachments without increasing the budget. The layer hint alone
reduced recorder usage but left both large multisample pairs. Removing
depth had the lowest context usage. Its coverage changes were more
extensive than those of the tiled cases.

| 4K motion with separate text blobs | CPU ms | Passes ms | Mean queue ms | Queue p95 ms |
| --- | ---: | ---: | ---: | ---: |
| Compact canvas | 1.083 | 0.249 | 4.44 | 6.0 |
| Compact hybrid | 1.141 | 0.316 | 4.36 | 6.1 |
| BoundAnalytic canvas | 2.203 | 0.084 | 6.02 | 8.7 |
| BoundAnalytic hybrid | 1.766 | 0.117 | 3.73 | 6.7 |

The analytic case uploaded 150,377,794 R8 texels during the 32 moving
4K frames, versus zero additional R8 texels for Compact after the
initial 1080p uploads. Its mask sizes varied with the transform.
Compact instead recorded 37 passes per canvas frame versus 11 and
made 843 JS imports on frame 16 versus 253. Both hybrid cases added
one pass without an extra texture copy. Remeasure under changing
content before extrapolating from cached masks.

Without separate blobs, Compact returned to 1080p with 26,958 changed
channel values, 72 new textures over 32 frames and 173,361,580 context
bytes. With separate blobs it returned to identical pixels, eight new
textures and 123,029,932 bytes. The two scales straddle the pinned
[glyph path threshold](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/include/gpu/graphite/ContextOptions.h).
The identity experiment implicates cached text representation. Isolate
the subrun selection with a text-only upstream reproducer before
changing shared shaping or cache policy.

All sampled hashes matched between canvas and hybrid for each TextMotion
strategy. Compact matched default Graphite at 1080p. At 4K, 16 static
and 19 moving channel values changed. None lay on either side of a tile
boundary. Four changed by more than one level, peaking at 64 in green
at (1145, 1664), also the worst change with just the layer hint.
BoundAnalytic changed 65,802 channels on moving frame 16 with a maximum
of 122. Against the moving native raster reference at 4K, mean absolute
error was 0.0722 for Compact and 0.0477 for BoundAnalytic. Matching the
existing GPU path and matching raster coverage are distinct criteria.

Use the [single recording trial](#web-phase-4-qualification) for bounded
multisample attachments. Preserve the full source for
destination reads and filter neighborhoods. Reopen analytic coverage
for groups with measured mask reuse and accepted coverage differences.
Neither the clip replay nor a fixed tile size is a product decision.
Qualify concurrent surfaces, eviction, sustained motion and pending
loss with real application traces before adopting a memory policy.

## Correctness and decision

Direct and hybrid read back premultiplied RGBA [128, 0, 127, 255].
Graphite alone returned [128, 0, 0, 128]. The runtime effect returned
[0, 255, 0, 255]. Compare every channel before composition with the same
drawing code on the repository's native Linux Skia raster build. At 1×
the mean absolute difference was 0.328, maximum 88 and 543 of 49,152
channels differed by more than eight. At 2× these were 0.176, 74 and
1,079 of 196,608. First and last samples and rebuilt devices agreed on
these statistics. The mean-under-five guard catches gross divergence.
Localize outliers and agree per-operation tolerances before claiming
visual parity. This is a new matched reference. Existing native Vulkan
and Metal application captures still need replay.

Prioritize one full Swift Emscripten module for qualification. Keep the
split experiment as evidence for a fallback decision if that fails.
The split preserved device ownership and avoided bulk transfers for this
tiny description. Measure bounded paint streams, glyph arrays, decoded
assets and generational resource IDs before choosing it. Never transfer
pointers between memories. Reopen direct-only drawing if an implementation
matches these operations and improves measured frame or delivery costs.
Use Graphite alone for contiguous drawing that needs no independent
composition. The hybrid proved the extra pass feasible while sharing
paint semantics and leaving frame ownership with Nucleus.

Share frame planning, damage, paint order, glyph descriptions, color and
sampling rules and retirement tests across Linux and Android Vulkan,
macOS Metal, Windows Dawn/D3D12 and browser WebGPU. Keep native handles,
fences, presentation feedback, shader formats, font discovery and browser
promises in their own adapters. The existing native Graphite bridge
requires platform targets and synchronization. This probe reused the
planner, paint rasterizer and drawing bridge with a separate bounded
Graphite recorder. The [Web Phase 4 qualification](#web-phase-4-qualification) adds the
portable frame stream, native WebGPU control and returning application.
Multilingual fallback and a public GPU API require separate evidence.

Keep the toolchain and graphics reproducers separate. Give Swift
the release diagnostics and the Emscripten module map, span and
SwiftifyImport cases above. Give Skia
the Wasm GN edge and the modern callback patch, with no-tick teardown
and loss tests. Give Emscripten and Swift the remaining import inventory
when evaluating a shared browser libc. The [device loss trial](#returning-application-and-loss) also
isolates a port failure during writeback. Retire the patch when the pinned build directly consumes
the chosen port and passes these controls. Keep the
[remaining qualification](web-platform-qualification.md#rendering-decision)
in its existing phase.
