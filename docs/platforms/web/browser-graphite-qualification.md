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
