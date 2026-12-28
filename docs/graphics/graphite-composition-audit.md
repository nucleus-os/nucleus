# What native composition must preserve

On 2026-12-27 we traced the [pinned sources](../../third-party/inventory.json)
from Nucleus at `b601e57da` through
[Skia](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/)
and [Vulkan Memory Allocator](https://chromium.googlesource.com/external/github.com/GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator/+/eb744ea7a2b17040121b4bbb4d6f9e8a77e3cae7/include/vk_mem_alloc.h).
This is a source review for [Phase 3](rendering-plan.md#phase-3--own-submission-and-native-output).
The capture results below come from earlier fixtures. The cost of the
complete native path remains open.

**Decision.** Keep Graphite's painting machinery. Give the device a small
encoder for ordered composition, including conversion. Preserve work that
Nucleus already avoids and measure what moves across the paint boundary.
The first comparison needs both a ready desktop scene and application
content that changes. An encoder that consumes only ready textures can
hide its largest new cost.

## Where a texture can appear by accident

[DirectPainting](../../frameworks/rendering/Sources/RenderModel/DirectPainting.swift)
admits up to 32 commands including rectangles, rounded rectangles,
images and eligible text layouts totaling up to 65,536 square points.
[FrameComposition](../../frameworks/rendering/Sources/FramePlanning/FrameComposition.swift)
checks the placement too. Text and overlapping commands need isolation
when the group fades or a rounded mask cuts it. For an accepted `inPlace`
piece it resolves the embedded images and skips the paint producer.
[The renderer](../../backends/skia/Sources/Renderer/render/Renderer.swift)
replays the commands into the surrounding canvas. The quad's handle
can therefore refer to commands alone. Shapes with jagged edges, a stroke
without width or beveled square corners keep a texture, so every encoder
draws the same paintings in place.

Keep simple eligible commands in the native draw stream. For example, a
list of colored rules should need no paint targets. Keep the existing
text shaping stack and let Graphite paint the glyphs using its
[atlas](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/AtlasProvider.cpp).
For adjacent labels, consider one bounded paint run if it preserves
the original device positions, subpixel phase, color precision, clip,
opacity and order. Splitting one moving label out can be cheaper than
invalidating a whole scrolling document. A backdrop read between labels
needs the earlier result first. Overlapping glyphs under a fade need
the opacity applied once to the group.

Declare any such producer and its reads, bounds, validity and last reader
before [frame storage](../../frameworks/rendering/Sources/FrameExecution/FrameStores.swift)
settles the work. Charge the extra image and submission even if every
glyph hits its atlas. Replaying text into a transparent image can change
edge coverage and rounding. Compare against the original drawing in
place as well as a whole redraw through the new path.

## Which work the encoder inherits

The reusable renderer can exploit the narrower set of operations in
composition. Graphite still handles paths, glyphs and application shaders.

| Source observation | Consequence for the native encoder |
| --- | --- |
| [Device.cpp](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/Device.cpp) records clip and intersecting destination dependencies. The default [DrawList](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/draw/DrawList.cpp) sorts render steps, interns uniforms and textures and feeds compatible geometry to `DrawWriter`. Depth allows some opaque draws to move. | Use the planner's visibility and order. Start with consecutive compatible instances, including disjoint pieces of the same draw. Reuse bindings across batches. Only consider reordering with an overlap proof and a measured need. A texture sort alone breaks translucent stacking. |
| [DrawContext](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/draw/DrawContext.cpp) skips unmodified targets, carries load and store operations and bounds a destination copy when that read strategy requires one. | Join compatible writes to the same attachment. Preserve holes in repair. Split at a required sampled version, resolve or external handoff. A logical version can stay in the same image where older readers permit it. |
| [BufferManager](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/buffer/BufferManager.cpp) takes aligned slices from reusable buffers and can stage writes. [VulkanCaps](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/vk/VulkanCaps.cpp#159) disables graphics storage buffers over a performance regression. [MtlCaps](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/mtl/MtlCaps.mm#122) enables them. | Share instance semantics. Choose packing, alignment and upload strategy per backend. On Vulkan compare instance attributes or dynamic uniform offsets with indexed storage reads if draw data is costly. Keep geometry static where possible. Reuse writable ranges only after their consumers finish. |
| [VulkanResourceProvider](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/vk/VulkanResourceProvider.cpp) pools sets and caches render passes and framebuffers. [VulkanCommandBuffer](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/vk/VulkanCommandBuffer.cpp#1575) reuses common single-buffer and texture/sampler sets, uses dynamic offsets and accumulates compatible barriers. [Metal](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/mtl/MtlRenderCommandEncoder.h) suppresses redundant state setters. | Track actual binding changes per encoder. Key reuse by layout and live resource identity, including the image view and sampler. Invalidate on replacement and device loss. Derive transitions from prior access and next use, retaining same-layout write hazards. |
| [ScratchResourceManager](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/ScratchResourceManager.cpp) excludes textures in use from a scratch search. [ResourceCache](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/ResourceCache.cpp) budgets reusable resources. [QueueManager](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/QueueManager.cpp) retires outstanding submissions and recycles command buffers. | Distinguish ordered reuse inside a graph from returning storage to a pool for arbitrary work. Include idle cached allocations and in-flight readers in physical accounting. Reconcile it with [image leases](../../frameworks/rendering/Sources/FrameExecution/ImageStorage.swift) without charging a shared allocation twice. |
| [Device.cpp](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/Device.cpp#261) can draw the interior of a filled rounded shape again without antialiasing, one depth step nearer, once it covers about 64×64 pixels. The interior then hides the shape's own costlier draw and what lies beneath it. | The planner removes what an opaque interior covers, so no depth attachment is needed for that. It must know every opaque interior: a window background it did not know was [drawn twice](native-render-qualification.md#applications-on-the-rtx-4090), which Graphite's depth test had hidden. Consider drawing a large opaque interior unblended and apart from its edges, where a capture shows the blending or coverage math to matter. |
| [RenderPassTask](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/task/RenderPassTask.cpp#206) marks only depth, stencil and multisampled color attachments discardable, which Vulkan can then allocate lazily and Metal without memory. | Coverage computed in the shader needs none of these, and an encoder without them has nothing to make transient. On tiled GPUs count the target's own loads and stores instead. |

Two existing Nucleus mechanisms deserve separate checks.

- [PipelineWarmup](../../backends/skia/Sources/Renderer/render/PipelineWarmup.swift)
  snaps a catalog on a worker. The [bridge](../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
  counts on-demand additions. [Vulkan](../../backends/vulkan/Sources/RendererVulkan/VulkanPipelineCache.swift)
  can also reuse driver data across launches. Give native pipelines
  bounded keys for actual shader, attachment and fixed state differences.
  Keep changing geometry, opacity and radii in draw data. Account for
  warm-up, first use, cache reload and misses separately.
- The general-purpose Vulkan API already recycles
  [descriptor pools](../../backends/vulkan/Sources/GPUVulkan/DescriptorSets.swift).
  Its [bind operation](../../backends/vulkan/Sources/GPUVulkan/Drawing.swift)
  allocates a set and writes bindings, and [pipeline creation](../../backends/vulkan/Sources/GPUVulkan/Pipeline.swift)
  passes a null Vulkan pipeline cache. Reusing those calls per piece
  would leave both costs with composition. Keep the solution private
  to device execution.

## Dedicated images on NVIDIA Linux

The bridge gives Graphite a thread-safe `VulkanAMDMemoryAllocator`.
For NVIDIA on Unix, [VulkanCaps](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/vk/VulkanCaps.cpp#185)
requests dedicated image memory because Skia observed a regression
otherwise. [VulkanTexture](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/vk/VulkanTexture.cpp#109)
passes that choice through [VulkanMemory](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/vk/VulkanMemory.cpp#70).
The [allocator wrapper](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/vk/vulkanmemoryallocator/VulkanAMDMemoryAllocator.cpp#123)
sets `VMA_ALLOCATION_CREATE_DEDICATED_MEMORY_BIT`, which takes
[VMA's dedicated branch](https://chromium.googlesource.com/external/github.com/GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator/+/eb744ea7a2b17040121b4bbb4d6f9e8a77e3cae7/include/vk_mem_alloc.h#13889).

Start the NVIDIA Linux comparison with reusable, dedicated backing for
ordinary renderer-owned images. Pool the images across compatible uses.
An allocation per frame would defeat that reuse. Keep imported, scanout
and swapchain allocation contracts separate. Buffer slices remain useful.
Skia also disables persistent CPU-to-GPU buffer mapping on NVIDIA and AMD.
Record the actual memory type, mapping and staging path. These are
comparison controls for particular devices. Only a matched physical
comparison can establish which policy wins here.

## Where producer ordering can fail

The [recording API](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/include/gpu/graphite/GraphiteTypes.h#147)
accepts recordings, waits, signals and a final target state. The bridge
inserts recordings and submits asynchronously. It has no entry point
for appending native composition commands to that submission. Group
independent paint work before the first native read. A newly painted
image needs an ordered handoff. A ready image needs no paint submission.

- **Vulkan.** [The pinned submit path](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/vk/VulkanCommandBuffer.cpp#600)
  waits at fragment and transfer stages and supplies no timeline values
  for those semaphores. Keep that binary boundary distinct from the
  device retirement timeline. Derive native waits from the actual first
  consumer, including vertex reads or compute where applicable. Carry layout,
  queue family and the obligation to return a borrowed image through its
  **last** consumer. The bridge's `returnLentImages` currently runs before
  Graphite submits. Do not return a loan there if native work still needs it.

  The [Graphite painter](../../backends/vulkan/Sources/PaintingVulkan/GraphitePainter.swift)
  shares the composer's queue, so submission order replaces the semaphore. The
  [mutable state](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/include/gpu/graphite/Context.h)
  it sets after the recording leaves each image ready to sample, with a
  barrier whose second scope covers later submissions to that queue. Graphite
  keeps a wrapped image's owner until no command buffer has it. A context
  that fails still ends the command buffer it never submitted, so tie the
  image to that rather than to the last submission known to complete.
- **Metal.** Graphite takes a classic `MTLCommandQueue` alone, and native
  composition runs on a Metal 4 queue. Neither orders or tracks the other's
  work. [MetalRenderGPU](../../backends/metal/Sources/RendererMetal/MetalRenderGPU.swift)
  signals a shared event with each painting's own commands and waits, where
  a painting edits what a frame still reads, for the composition queue's
  event. Graphite counts a command buffer that the GPU stopped as finished,
  and notices only when polled. Raise the event from the CPU then, because
  the stopped commands never signal it.

  The signal needs the fix that Nucleus's
  [Skia fork](https://github.com/nucleus-os/skia) carries.
  In the upstream [signal branch](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/mtl/MtlCommandBuffer.mm#149)
  the bridge cast takes `GetMtlEvent` itself. The wait branch calls
  [the accessor](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/mtl/MtlBackendSemaphore.mm)
  with the semaphore. A [test](../../backends/skia/Tests/SkiaGraphiteTests/MetalGraphiteTests.swift)
  holds the fork to the fix: another queue waits for the event and reads
  the pixels painted before it.

## What would change the decision

The [paired captures](native-render-qualification.md#recorded-commands)
show the native composer and Graphite taking as many passes and
submissions, conversion included. Draws are equal but for a bordered
shape, which takes Graphite two and the composer one. Where images of
different kinds stack, the composer binds one more pipeline.
The [repair captures](native-render-qualification.md#paired-painting-and-repair)
also show Graphite clearing eight separate rectangles in **one** draw.
Use these as controls for batching and handoff. None establishes a
physical speedup.

Repeat the affected source walk on a pin, bridge, backend capability
or allocation change. Revisit the paint split if changing text forces
per-view targets or a return to Graphite. Revisit the encoder strategy
when the [native comparison](native-render-qualification.md#native-composition-before-effects)
locates a cost in binding, memory traffic, compilation or submission.
Retire this audit once the adoption record owns the decisions.
