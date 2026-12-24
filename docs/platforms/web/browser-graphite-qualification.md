# Browser Graphite qualification

Run the actual application from the [samples repository](https://github.com/nucleus-os/samples)
using its published SDK pin and instructions. Use normal browser settings.
The application itself is the acceptance surface. Collider builds the
SDK and checks portable contracts independently.

## Web Phase 4 qualification

Full Swift and Skia Graphite run in one Emscripten module. Emdawn
uses the browser's device. Keep the Swift and C++ runtime, allocator,
function table and linear memory together. Never keep a JavaScript view
across an operation that can grow memory. Resume work on the event loop.
The separate [portable comparisons](web-platform-qualification.md#swift-and-collider)
still exercise Swift SDK ABI requirements. The application uses the
Emscripten Swift runtime. Audit generated imports independently.

The original native WebGPU, direct WebGPU and split-module controls
answered feasibility questions. Reopen a separate module only for a
reproduced toolchain or runtime conflict, with opaque handles and bounded
frame transfers. Reopen direct drawing if equivalent text, paths, effects
and compositing can meet measured requirements better than Graphite.

### Returning application and loss

Keep one scene and retained resource descriptions across replacement.
Stop scheduling on a lost generation, detach the surface and discard
late completions. Rebuild on the new device and require a new submission.
Retry a rejected texture once, only before advancing Swift state.
The original recovery checks preserved scene state and paused pixels
across a new device. Reopen on a stalled frame, a lost interaction or
a change in those pixels.

### Normal browser acceptance

Open the deployed app in Chrome. Use its controls, resize the window,
switch tabs and return. Observe the displayed result and responsiveness.
For a failure record the app revision, SDK version, browser, OS, GPU,
driver, settings and console errors. A forced Vulkan backend or software
adapter cannot establish default browser support.

On Wayland, Chrome 159 on the RTX 4090 passed with OpenGL compositing
and Vulkan WebGPU. The original freeze coincided with NVIDIA Xid 31.
Subsequent runs on driver 620.73.04 passed. The cause remains unknown.
On recurrence preserve the kernel journal before rebooting if possible.
Stop GPU work on a new Xid.

## Rendering decisions

Keep Graphite's depth and multisample support available for GPU path
tessellation on every device generation. Forcing analytic coverage
rasterized Pelagia's changing paths in Wasm and uploaded their masks
every frame. When either canvas dimension exceeds 2048 device pixels,
record the drawing once and replay it under disjoint clips up to
1920 by 1080. Snap between regions to reuse attachments. Replay a frame
that reads its backdrop as a whole so filters can sample across clips.

The staged Counter checks half opacity across the first vertical seam,
including the two adjacent pixels. For a renderer change, compare the
first frame of all six samples with and without region replay at
2304 by 1296. Exercise the moving lens across the seam. Resize through
1080p, 1440p and 4K, return to 960 by 540 and repeat the last pair.
Read the context and recorder budgets independently. They count
Graphite resources and exclude browser allocations and Wasm memory.

At samples revision `9a7eeed`, a diagnostic selected both modes at device
creation in the same 0.0.11 binaries. The 2304 by 1296 first frames
matched exactly with and without region replay except in UI Basics,
whose mean absolute RGB difference was 0.001 on a 0–255 scale.
At 4K, replay reduced Pelagia's context from 384 to 192 MiB and
UI Basics' recorder from over 3 GiB to 245 MiB. Landscape retained
the full backdrop and used 643 MiB in its context, dropping to 240 MiB
at 960 by 540. Recheck these allocations on memory-constrained devices.

On the physical Wayland display at 3840 by 2160 and 119.98 Hz, Chrome
159.0.8154.58 used Vulkan ANGLE and WebGPU with an 1884 by 1734 canvas.
An RTX 4090 drove rendering and scanout on driver 620.73.04 with dynamic
clocks (P2 observed), CPU powersave and other browser windows open.
On Pelagia, median synchronous frame work fell from 35.8 to 2.0 ms,
and submissions rose from 25 to 120 per second. Landscape and Cape Solis
held 120 submissions per second. UI Basics went from 91 to 98. Orbit
Studio and Field Notes settled after initial drawing. These are queue
submissions in one diagnostic run. Presentation cadence needs separate
measurement.

On the same display and canvas at 120 Hz with other Chrome windows open,
UI Basics at samples revision `6e3bbac` submitted 107 frames per second
on 0.0.12 and 120 on `a70fe3636`. The baseline has also reached 120.
Check the render passes and recorder budget while the ball moves.
Painting translucent label foregrounds directly reduced passes from
35 to 2, recorder memory from 516.5 to 4.7 MiB and median summed GPU
pass time from 0.598 to 0.102 ms. In a separate first-frame comparison
at 1884 by 1734, 0.17% of pixels differed by at most 5 per RGB channel
on a 0–255 scale. Keep paragraph fades grouped over the recorded ink
so backgrounds and glyphs fade together.

Draw directly into the current canvas texture when it holds the final
ordered output. For later sampling, retained output or composition use
an owned texture on the same device and queue. A matched 4K scene took
0.638 ms in GPU passes on the canvas and 0.651 ms with an extra sampling
pass on the RTX 4090. Queue completion took 23.77 and 24.76 ms respectively.
Investigate attachment churn and queue depth separately from pass time
if large surfaces regress.

An instrumented animation grew from 134 MB to 375 MB live in
1,210 frames. Swift omitted destruction for imported shared pointers
under libc++ trivial ABI. The explicit destructor in the
[bridge](../../../backends/skia/Sources/SkiaGraphiteBridge/include/SkiaGraphite/Graphite.hpp)
restored release. The repaired diagnostic completed 11,502 submissions
at 21,364,736 bytes of linear memory with 5.82 to 6.55 MB live. Reopen
the workaround only after verifying destruction, copy lifetime and
endurance with the new importer. The original rejected target had no
allocation trace. Its cause remains unknown.
