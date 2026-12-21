# D3D12 backend plan

Status: active. Phase 1 is in progress: the generated bindings reach a
device, a queue and a fence under Proton; shaders and the backend follow.
[Graphics Phase 2](graphics-backend-architecture-plan.md#phase-2--qualify-two-complete-paths-on-one-host)
runs this plan, and the first [Windows SDK slice](../platforms/windows/windows-vulkan-app-host-plan.md#phase-5--ship-the-windows-sdk-slice)
waits for it. The [Linux experiments](native-render-qualification.md#windows-graphics-experiments)
supply feasibility evidence. No production D3D12 path is qualified.
Windows execution means Proton on the development GPU and the hosted
Windows runner for work that needs no GPU.

## Invariant

D3D12 owns device operations. Win32 owns windows and events. DXGI
presentation joins them. Keep GDK lifecycle, distribution and restricted
bindings outside all three. Separate direct rendering from the drawing
implementation that renders Nucleus UI.

## Phase 1 — Establish direct execution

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
Proton's VKD3D-Proton on the development GPU and on WARP on the hosted
Windows runner. Test invalid shaders, failed initialization, device
removal and cleanup under load. Keep queue work and referenced resources
alive through completion.

### Achieved

- `collider generate windows` writes `WindowsGraphics` from the pinned
  metadata package; `windows.generated-check` proves the committed file
  matches. The bindings compile against the Windows SDK's headers under
  strict memory safety.
- `test.d3d12.proton.linux-x86_64` runs `D3D12FixtureApp` under Proton
  on the development GPU: it finds the hardware adapter, makes a device and
  a direct queue, and waits for the queue to pass a fence.

## Phase 2 — Qualify Win32 presentation

Bind a swapchain to a host window generation. Track output format,
color space, scale, occlusion and zero size. Reacquire the current buffer,
transition to present and distinguish submission, presentation status
and measured visibility. Retire all references before resize or replacement.
Prove pacing, loss, resize and teardown on Windows with validation enabled.
Keep offscreen execution independent of Win32.

## Phase 3 — Decide the UI drawing path

Build the pinned Skia with Graphite and its matching Dawn dependency
for the Windows target in isolation. The [Dawn context](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/include/gpu/graphite/dawn/DawnBackendContext.h)
takes an instance, device and queue. First submit a real Graphite
recording with text, paths and images to a Dawn-owned offscreen texture.
Check pixels, shader translation, pipeline caching, memory and completion
against the native reference. Keep the browser WebGPU decision independent.

Then test direct D3D12 and Graphite drawing into the same frame.
The pinned [Dawn import interface](https://dawn.googlesource.com/dawn/+/afdeef949122882257993ac2d154b64095949386/include/dawn/native/D3D12Backend.h)
requires an imported D3D12 texture resource to come from the same device.
Repeat the [translated handoff](native-render-qualification.md#windows-graphite-execution-under-proton)
on Windows using Dawn's native device. Verify feature availability,
format and usage compatibility, begin and end access, state transitions,
fences in both directions and final release. Reject a foreign device and
stale generation. Test cancellation and loss with work in flight.
Measure copies and stalls. Do not infer sharing from two independent draws.

Record the drawing decision and costs. If shared access fails, measure an
explicit copy or another implementation before accepting it. Do not claim
zero-copy composition or choose a production path from header inspection.

## Phase 4 — Qualify the application

Run the Windows Vulkan application unchanged with the selected D3D12
drawing path. Require the same layout, text, accessibility, input,
capture, color and presentation contracts. Compare warmed and cold frame
costs, memory, diagnostics and recovery using the native qualification
rules. Prove no Vulkan loader is required. Return the result to graphics
Phase 2. Graphics Phase 3 adds launch selection, and the first Windows
SDK slice ships both paths.
