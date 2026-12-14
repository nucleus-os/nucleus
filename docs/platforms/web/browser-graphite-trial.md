# Browser Graphite trial

Full Swift can drive Skia Graphite in one Wasm module on Chromium's GPU.
Use a Nucleus-owned device, queue and frame plan. Keep Graphite for complex
paint and compose shared textures with a bounded WebGPU pass where a
separate pass earns its cost. Permit a whole ordered group to draw directly
to the current canvas texture. The [Web Phase 4 gate](nucleus-web-platform-plan.md#phase-4--select-and-qualify-webgpu-drawing)
remains open. This experiment selects a direction for review and changes
no product dependency.

## Replay on Linux

Use a fresh worktree after `collider setup --install`, with Node on PATH
(25.8.1 here), unzip, patch, Bubblewrap and an NVIDIA Vulkan ICD. Set
`NUCLEUS_TEST_DRM_RENDER_NODE` to the approved render node before starting.
The [opt-in Collider test](../../../collider/internal/webtrial/trial_test.go)
uses the Go tool entry point so a normal build, Go suite or hosted job
does not acquire a browser graphics SDK or require a GPU.

```sh
collider plan wasm.frame skia.prebuilt.linux-x86_64
cd collider
for stage in setup swift direct skia native draw graphite adapt single split
do
    WEB_TRIAL="$stage" collider --go-tool test -count=1 -timeout 45m -v ./internal/webtrial || break
done
```

Run setup once. It verifies downloads, exports the pinned source and
dependencies, then applies the [experimental delta](../../../platforms/web/trial/emdawn.patch)
to that private export. All compilation runs offline. Keep generated
files under `.nucleus/web-trial`. Replay from fresh inputs after changing
the port, source, GN options or patch. Rerun swift and adapt for Swift
changes, native, draw and adapt for shared drawing changes, and only the
affected browser stages for runner changes. These are explicit research
steps without published keys or automatic incremental invalidation.
The fresh replay compiled 1,312 Ninja actions including 15 Graphite Dawn
objects. Linux Skia reused local key `8858db7a16d5`. All ten Wasm modules
and `wasm.frame` (`54ed7b738959`) stayed hits. Preserve those keys when
introducing regular tasks. Key the port headers and glue, compiler, patch,
GN configuration, font, ICU data and archives separately from browser,
adapter, loader and reference inputs.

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

## Toolchain findings

Use [full Swift 6.4.3](https://www.swift.org/documentation/articles/wasm-getting-started.html)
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

Repeat these negative controls individually with the same command and
`WEB_TRIAL` value. Expect a nonzero exit and verify the specific diagnostic.

| Probe | Observed boundary |
| --- | --- |
| bare, freestanding | Swift rejected both wasm32-unknown-emscripten and wasm32-unknown-unknown as unknown targets. |
| cxx | Default C++ interop hit a cyclic Clang import from SwiftWASILibc through std_inttypes_h back to SwiftWASILibc. |
| headers | Removing C++ standard includes let the object compile. The reactor link then failed to find libswiftCxx. This does not establish usable C++ bindings. |
| combine | Emscripten linked the Swift runtime and framework objects up to unresolved `errno`, `__wasi_args_sizes_get` and `__wasi_args_get`. |

The [adapt experiment](../../../platforms/web/trial/runtime.cpp) supplies
an empty argument vector and one errno cell with both musl accessors.
Defining only the primary accessor also pulled in the secondary symbol's
archive member and failed with duplicate `__errno_location`. Keep this
single-thread experiment out of production. Emscripten 7.0.5 (LLVM 24)
owns libc, libc++, dlmalloc, startup, growing linear memory and the
indirect function table. Link swiftrt and Swift archives without a second
CRT, WASI libc, allocator or embedded runtime. Instantiate the ES module
once per device generation, let constructors finish, call exported Swift
entry points, return to JS, then retire on callbacks. C++ builds without
exceptions or RTTI. No unwind, Swift error or borrowed pointer crosses
the integer ABI. Swift executor progress, arbitrary libc use, heap growth
during callbacks and cross-language exception behavior remain unproved.

The standalone Swift reactor exports memory, `_initialize`, submitFrame,
completeFrame and batch. It retained the [14 runtime imports](web-platform-qualification.md#browser-runtime).
Graphite alone had 99 function imports and 51 exports. The single module
had 100 and 55, including one memory and one exported table. Inspect with
`WebAssembly.Module.imports` and `WebAssembly.Module.exports` on the built
bytes. Even Graphite alone imported fd_close, fd_write, fd_read,
environ_sizes_get, environ_get, fd_seek, fd_pread and clock_time_get
under wasi_snapshot_preview1. Full Swift added random_get. Emscripten
provides these in its generated loader. Neither artifact passes the
zero-WASI criterion. Renaming the namespace leaves the same obligations.
Reopen with a full Swift browser runtime built against the same libc,
randomness, diagnostics and startup conventions, then repeat the entire
portable suite with an import audit. Keep WASI private to assembly.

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
pass samples the same RGBA8 texture and blends over blue on that queue.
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
This covers controlled destruction. Unexpected loss while a map, upload
or Graphite callback is pending still needs cancellation and abandonment
tests. Preserve device generations independently of canvas generations.

## Measurements

One instrumented run on 2026-12-14 with other Chrome processes and the
desktop active. Nearby GPU use was 23% and 1,316 MiB. No exclusive seat.
Treat the results as feasibility measurements. All times are milliseconds.
Start at runner entry after loading the test script. Device includes the
adapter request. Module setup includes instrumentation, Wasm compilation,
instantiation and Graphite setup where applicable. The Swift submission
check and composition pipeline follow. Submit and done are cumulative through
the first queue submission group and its completion. Rebuild is first
completion on a replacement device in the same page.

| Path | Device | Modules and setup after device | Submit | Done | Rebuild |
| --- | ---: | ---: | ---: | ---: | ---: |
| Direct Swift textured control | 49.0 | 17.3 | 93.3 | 108.6 | 81.8 |
| Graphite to canvas without Swift | 51.8 | 40.7 | 145.3 | 355.6 | 105.5 |
| Split hybrid | 49.2 | 64.1 | 180.8 | 384.9 | 123.8 |
| Single hybrid | 50.9 | 47.5 | 172.9 | 377.9 | 114.8 |

Means of the middle 30 of 32 frames at each size follow. CPU is elapsed
encoding through submission including JS instrumentation. GPU sums
timestamp-query intervals inside passes, excluding transfers and gaps.
Queue includes CPU and asynchronous completion. Mapping the query result
happens afterwards. No visible presentation time or throughput follows
from these serialized timings.

| Path | CPU 1× / 2× | GPU 1× / 2× | Queue 1× / 2× |
| --- | ---: | ---: | ---: |
| Direct | 0.097 / 0.083 | 0.0039 / 0.0039 | 0.920 / 0.757 |
| Graphite canvas | 0.363 / 0.320 | 0.0314 / 0.0365 | 3.327 / 3.273 |
| Split hybrid | 0.410 / 0.420 | 0.0349 / 0.0410 | 0.977 / 1.080 |
| Single hybrid | 0.403 / 0.373 | 0.0346 / 0.0409 | 1.120 / 1.013 |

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

The Graphite module called JS imports 326 times on the first frame,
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
| Graphite Wasm | 5,792,286 | 2,280,229 |
| Graphite ES module | 109,279 | 26,874 |
| Combined Wasm | 9,670,471 | 3,656,789 |
| Combined ES module | 109,540 | 26,949 |
| Roboto source | 35,408 | 20,066 |
| Reduced ICU source data | 864,880 | 460,830 |
| Instrumented runner | 15,377 | 4,636 |
| Generated single test page | 2,107 | 868 |

Font and reduced Flutter ICU data are embedded. Do not add them again.
Sizes are local file measurements, excluding test references and HTTP
overhead. The standalone Swift linker and Emscripten optimize differently.
Recompare with matched stripping before assigning savings to module count.
The single linear memory ended at 20,774,912 bytes versus 19,529,728 and
1,441,792 separately. Emscripten mallinfo reported 1,283,256 allocated
bytes before close and 1,035,584 afterwards in single mode, versus
1,281,640 and 1,034,040 for Graphite alone. These snapshots include
runtime caches and exclude the separate Swift heap in split mode.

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

Prefer one module if the runtime owners support the ABI. Keep the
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
planner and Skia, with a separate bounded C++ recorder. It did not replay
the entire Phase 2 command stream, prove multilingual fallback, qualify
native offscreen WebGPU, run the browser application host or qualify the
public GPU API.

Upstream work has three independently reproducible cases. Give Swift
the cxx and headers diagnostics plus the libc symbol list. Give Skia
the Wasm GN edge and the modern callback patch, with no-tick teardown
and loss tests. Give Emscripten and Swift the remaining import inventory
when evaluating a shared browser libc. No port defect was isolated in
Emdawn itself. Retire the patch when the pinned build directly consumes
the chosen port and passes these controls. Keep the
[remaining qualification](web-platform-qualification.md#rendering-decision)
in its existing phase.
