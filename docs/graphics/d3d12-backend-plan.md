# D3D12 backend plan

Status: complete. The application runs on Direct3D 12 under Proton with the
same checks as on Vulkan.
[Graphics Phase 2](graphics-backend-architecture-plan.md#phase-2--qualify-two-complete-paths-on-one-host)
runs this plan, and the first [Windows SDK slice](../platforms/windows/windows-vulkan-app-host-plan.md#phase-5--ship-the-windows-sdk-slice)
builds on it. The [Linux experiments](native-render-qualification.md#windows-graphics-experiments)
supply feasibility evidence.
Windows execution means Proton on the development GPU and the hosted
Windows runner for work that needs no GPU.

## Invariant

D3D12 owns device operations. Win32 owns windows and events. DXGI
presentation joins them. Keep GDK lifecycle, distribution and restricted
bindings outside all three. Separate direct rendering from the drawing
implementation that renders Nucleus UI.

## Phase 1 — Establish direct execution

Status: complete.

`GPUD3D12` implements GPUCore's `RenderDevice` in Swift, as `GPUVulkan`
does over Vulkan's C API. It calls Direct3D 12 and DXGI through
[`WindowsGraphics`](../../bindings/windows/README.md): owners generated
from Microsoft's Win32 metadata that hold one reference each, release it
when they go and throw a failed `HRESULT`. No C++ sits between Swift and
the COM interfaces.

Shaders stay in Slang. A pinned Slang and host DXC compile the backend's
shaders to DXIL and validate it, tracking include closure, entry point,
profile, options and compiler identity, and the DXIL is committed with a
check that it matches. Keep shader tools out of the application. Check
supported feature levels, formats, adapter identity, shader model and
resource limits before pipeline creation. Preserve native capabilities
without imposing them on portable scene preparation.

Gate on known geometry, independent pixel comparison, and execution under
Proton's VKD3D-Proton on the development GPU. Nucleus never renders on a
software rasterizer: no device opens WARP, and the hosted Windows runner,
which has no GPU, runs only checks no GPU influences. Test invalid
shaders, failed initialization, device removal and cleanup under load. Keep queue work and referenced resources
alive through completion.

### Achieved

- `collider generate windows` writes `WindowsGraphics` from the pinned
  metadata package; `windows.generated-check` proves the committed file
  matches. The bindings compile against the Windows SDK's headers under
  strict memory safety.
- `collider generate d3d12-shaders` compiles the test scene's Slang to
  signed DXIL at shader model 6.0 with the pinned Slang and DXC 1.10.2611
  on the Linux role; `d3d12-shaders.generated-check` proves the embedded
  containers match.
- `GPUD3D12` implements `RenderDevice` at feature level 12.0: shared
  mapped buffers bound as root views, BGRA8 sRGB, RGBA16F and D32 targets
  with tracked states, a pipeline state per winding, three frame slots on
  one fence, and pixel readback.
- `test.d3d12.proton.linux-x86_64` draws the triangle scene with
  `D3D12FixtureApp` on the RTX 4090 under VKD3D-Proton. Every pixel off
  the triangle's diagonal matches the coverage its corners imply, with its
  front face in front and culled behind. The same lane runs every check
  below but removal.
- Invalid shaders fail pipeline creation: an absent entry point and a
  damaged container with `GPUError.pipeline`, bytes that are no DXIL
  container with `GPUError.shaderLibrary`. The device then draws correctly.
- Configurations and descriptors the backend cannot honour throw
  `GPUError.invalidResource` before reaching the GPU.
- Under load, 1,200 frames each make, draw to and drop a target and a
  buffer, more targets than the device has render target descriptors, and
  a pipeline is replaced every hundred. Once idle, the device holds only
  the live pipeline and the next frame draws correctly.
- A removed device reports `removal`, and frames on it complete without
  blocking. Every device a process opens on one adapter is the same
  Direct3D 12 device, so a removal reaches them all. No check exercises
  removal: VKD3D-Proton implements `ID3D12Device5::RemoveDevice` as a
  stub that leaves the device running. Reopen when a Proton release
  implements it.
- GPUCore's public `BitwiseCopyable` types are frozen: the hosted runner's
  Swift toolchain, built with assertions, rejected GPUD3D12's use of
  resilient ones, and the
  [framework architecture](../frameworks/native-framework-architecture.md)
  states the rule.

## Phase 2 — Qualify Win32 presentation

Status: complete.

Bind a swapchain to a host window generation. Track output format,
color space, scale, occlusion and zero size. Reacquire the current buffer,
transition to present and distinguish submission, presentation status
and measured visibility. Retire all references before resize or replacement.
Prove pacing, loss, resize and teardown.
Keep offscreen execution independent of Win32.

### Achieved

- `D3D12Device.makeSurface` binds a DXGI flip-discard swap chain of three
  BGRA8 buffers, drawn through sRGB views in the sRGB colour space, to a
  window and the host's generation of it; a new generation replaces the
  surface. `acquireSurface(generation:)` waits on DXGI's frame latency
  object, two frames deep, and hands out the current buffer, or none for
  another generation, a window with no pixels, an occluded window until
  a test present finds it showing, or a lost surface. The frame moves the
  buffer to the present state and presents it at one vertical blank.
- `resizeSurface` and `releaseSurface` wait for the work that used the
  buffers and require each to be the last reference before DXGI resizes
  or releases the swap chain. `D3D12PresentationStatus` counts frames
  submitted, accepted for a showing window, accepted while occluded, and
  displayed as the swap chain's statistics measure them, and records the
  loss that stopped presentation.
- A frame's fence signals after DXGI presents it: `Present` queues the
  presentation's own work on the frame's queue, so a wait that ends before
  it would let resize and release drop buffers that work still reads.
- `test.d3d12.proton.linux-x86_64` presents the triangle scene to a popup
  window on the RTX 4090 under VKD3D-Proton: the image DXGI was given
  matches the geometry pixel for pixel; it follows three resizes; a window
  with no pixels takes no image and presentation resumes after
  minimizing; sixty frames each wait on the latency object and DXGI
  accepts every one; a replaced generation gets no image, and released
  surfaces free the window and device.

## Phase 3 — Decide the UI drawing path

Status: complete. The UI draws through Graphite on Dawn's D3D12 device, and
shares each frame with `GPUD3D12` on that device.

Graphite draws through Dawn's D3D12 device under Proton on the development
GPU. `test.dawn.proton.linux-x86_64` compares shapes, a
path and text with Skia's CPU rasterizer, draws an uploaded image, checks
completion order and Dawn's validation, and proves that a submission on a
lost device fails. Dawn accepts and drops work for a lost device, so the
bridge reports the loss itself.

Graphite keeps no pipeline cache on Dawn. The bridge answers Dawn's own
cache requests from one file per device, stored by the same
`syncPipelineData` as on Vulkan. Those scenes made 26 compiled shaders and
pipelines, 89,329 bytes; a second device found every one and compiled
nothing. With the file damaged, Dawn compiled the 14 it could not verify
and drew the same pixels. Dawn's allocator held 25,165,824 bytes after 32,
64 and 96 frames of one scene. Shader translation is proven by those
pixels and Dawn's validation, through FXC's `d3dcompiler_47.dll` as Proton
supplies it. The memory of the Vulkan path is not yet measured beside it;
compare the two in Phase 4, where both run the same application.

`GPUD3D12` and Graphite share one frame. `GPUD3D12` adopts Dawn's
`ID3D12Device` with a queue of its own and allocates a BGRA8 texture that
allows simultaneous access. The bridge imports that texture once, and the
two take turns on it. A turn begins at a value of the other queue's fence
and ends with a value the other waits for, on the GPU both ways; the CPU
waits for neither. The same Proton lane proves:

- 24 presented frames across three window sizes, with an opaque and a
  blended rectangle over the triangle in every captured image.
- With either queue held, the other's work does not finish first. Removing
  the waits fails this check and draws 196 wrong pixels.
- Refusal of unshareable textures, textures another Dawn device imported,
  replaced textures, and turns out of order, on a device that then draws a
  correct frame. Dawn itself reports and drops drawing outside a turn.
- A cancelled turn leaves the scene intact. After a device loss with the
  turn on the GPU, that turn reports its contents undefined, Direct3D 12
  still draws, and a new device draws a whole frame.

Sharing needs no copy between the drawers. Showing the frame needs one: a
swap chain's buffers do not allow simultaneous access, which Dawn requires,
so `GPUD3D12` copies the shared texture to the swap chain's image. Direct3D
12 gives every device a process opens on one adapter the same
`ID3D12Device`, so the refusal of a resource from another adapter is
unexercised with one GPU in the sandbox.

`collider proton DawnGraphiteFixtureApp -- --shared-timing` measures the
costs on the physical display; no lane runs it. On 2026-12-21 it presented
2560×1440 frames to the 3840×2160, 120 Hz output of the RTX 4090 that
rendered them, through Xwayland and niri. The driver was 620.73.04, the
clocks stayed under the default policy at 2535 MHz graphics and 10251 MHz
memory, and the desktop session with an idle Blender ran beside it. Six
blocks of each kind of frame alternated, 600 measured frames of each:

| Microseconds, median (99th percentile) | No sharing, no copy | Copy only | Shared with Graphite |
| --- | --- | --- | --- |
| Copy to the swap chain's image, GPU | none | 17 (18) | 15 (16) |
| From first work to last, GPU | under 1 (1) | 43 (54) | 369 (589) |
| Whole frame, CPU | 29 (124) | 72 (224) | 207 (394) |
| Graphite's turn, CPU | none | none | 84 (232) |
| Frame interval | 8,330 (9,357) | 8,337 (9,380) | 8,329 (9,355) |

No frame of any kind came late, where late is one and a half intervals.
Graphite drew 40 rectangles in its turn, so the 326 microseconds it adds
include that drawing and any wait of the GPU for the CPU to submit it.
Holding the whole frame until it was submitted did not shorten it: 702
(1,095). A turn that draws little thus still costs a few hundred of the
8,333 microseconds between refreshes, so a frame should take one turn.
Phase 4 measures turns that draw a real interface.
These are VKD3D-Proton's costs; no other Direct3D 12 driver was measured.

A frame drawn over several submissions waits for DXGI before its first and
acquires the swap chain's image before its last, so the display paces the
whole frame and not only the copy.

## Phase 4 — Qualify the application

Status: complete.

`RendererD3D12` gives the renderer a GPU over Dawn's device and a presenter
for each window. The Windows host's render thread is generic over its
graphics device, so both paths share the window, frame and scene code.
`test.windows-host-d3d12.proton.linux-x86_64` runs the same twelve checks
as the Vulkan lane: input, live resizing at 96 and 144 DPI, clipboard, text
composition, accessibility, drops, scrolling, appearance, retained
animation and recovery.

- **Pixels.** The fixture's window captured on both paths at 96 and 144 DPI
  differs by one level of 255 in 163 and 253 pixels. The only other
  difference is its animated marker, captured at a different time.
- **Loader.** `vulkan-1.dll` is delay-loaded, and opening a Vulkan device
  first checks that the system has it. Every Direct3D 12 lane reads its
  program's imports and refuses one that needs the loader to start. A run
  cannot prove this under Proton, because VKD3D-Proton loads it.
- **Recovery.** Either path replaces a lost device and shows new frames,
  twice in one run and after a resize. Direct3D 12 keeps one device for each
  adapter in a process, so the host lets go of the lost one before it opens
  another. Opening first made VKD3D-Proton stall on the third device, and
  would return the removed device on a driver that reports removal. The
  fault is injected through Dawn; no driver's own removal is exercised.
- **Memory.** The fixture's 792×566 window holds 197 MiB of GPU memory and
  398 MiB of proportional resident memory on Direct3D 12, against 37 and
  152 MiB on Vulkan. Neither grew over 700 frames. How much of the
  difference is VKD3D-Proton's is not known.

`collider proton WindowsHostFixtureApp -- --frame-timing` measures frame
costs on the physical display; no lane runs it. It launches the application
on each path without compiled pipelines, then on each with them, and scrolls
100 rows of text a pixel a frame. On 2026-12-21 it drew an 1884×1948 window
on the 3840×2160, 120 Hz output of the RTX 4090 that rendered it, through
Xwayland and niri at scale 1.5, with driver 620.73.04 at its default clocks,
2535 MHz graphics and 10251 MHz memory. The desktop session ran beside it
and no other build or test did. Three rounds measured 600 frames for each
launch, and the table gives the lowest and highest round:

| Median of a round | Vulkan cold | Direct3D 12 cold | Vulkan warm | Direct3D 12 warm |
| --- | --- | --- | --- | --- |
| Launch to first frame, ms | 2,518–2,760 | 2,886–3,014 | 472–519 | 709–749 |
| Graphite's work, GPU µs | 85–86 | 88 | 85–86 | 88 |
| Render thread, mean CPU ms a frame | 8.2–9.6 | 7.5–8.7 | 7.5–9.6 | 7.7–9.8 |
| Whole process, mean CPU ms a frame | 9.3–10.5 | 8.9–10.2 | 8.5–10.6 | 9.1–11.4 |
| Frame interval, ms | 9.5–10.8 | 8.9–10.0 | 9.1–10.4 | 9.0–10.8 |
| Late frames of 599 | 117–134 | 89–101 | 115–121 | 93–104 |

Graphite's GPU time excludes the copy to the swap chain's image, which
Phase 3 measured at about 16 microseconds. Direct3D 12 opens a warm
application about a quarter of a second later and costs a frame no more than
Vulkan beyond the rounds' own spread. The cost both paths share is the
larger one: the render thread takes about as long as the 8.3 milliseconds
between refreshes on this scene, so neither holds 120 Hz, while the GPU is
busy for a tenth of a millisecond. These are Proton's costs; no other
Direct3D 12 driver was measured.

The result returns to graphics Phase 2. Graphics Phase 3 adds launch
selection, and the first Windows SDK slice ships both paths.
