# Native render execution

Status: active. [Worker-owned staging](native-render-qualification.md#worker-owned-staging)
passed in isolation and a [probe on the compositor device](native-render-qualification.md#native-frames-on-the-compositor-device)
presented native frames beside Graphite. Graphite also [samples a texture](native-render-qualification.md#a-shared-texture-beside-graphite)
the compositor fills outside it, and SHM client uploads
[use that path](native-render-qualification.md#client-uploads-through-the-shared-texture).
The rest enters Phase 3. [Render concurrency](render-concurrency-and-presentation-pipeline-plan.md)
Phase 1 now measures [transfer and drawing separately](render-benchmarking.md#frame-inspector).
The [frame controls](native-render-qualification.md#frame-attribution-controls)
distinguish producer work, excessive damage, delayed acquire and GPU
overload on virtual KMS. Preserve them and freeze the wider drawing
workloads before Phase 2. Complete Phases 2 and 3 during render
Phase 4, Phase 4 during render Phase 6 and Phase 5 during render Phase 8.
Consolidate the result in render Phase 9.

## Invariant

Consume the surface's [frame opportunity](frame-scheduling-and-presentation-plan.md)
on the existing executor. Keep recording, submission and completion costs
separate from the time the display reports.

Nucleus owns the work required to produce each frame, its resource
lifetimes and the evidence that it reached the display. A graphics
library can implement a drawing operation without becoming the authority
for the frame. Keep a drag attached to the pointer while another output
captures, a client replaces its image and a complex path changes. Preserve
the same colors, text, clipping, protection and feedback on every path.

Make this ownership independent of which native operations win. Target
direct Vulkan and Metal execution for regular, repeated composition.
Keep Skia for complex paths, text rasterization, image codecs and general
custom paint. Preserve shaping, glyph ownership and the
[drawing contract](../frameworks/ui/nucleus-ui-graphics-contract.md).
Graphite can execute a bounded producer or an entire ordered group when
that is the best qualified implementation. Avoid a texture per view,
glyph or path. Keep one implementation per operation on each backend.

| Owner | Decision |
| --- | --- |
| Scene compiler | Retain semantic drawing, properties, dependencies and generations across revisions |
| Frame planner | Choose visible work, capture and output roots, required samples and target repair |
| Render device owner | Assign physical resources, select passes, encode dependencies, submit and retire GPU work |
| Native encoder | Implement selected draws, transfers and output processing using the device's capabilities |
| Skia adapter | Resolve complex drawing into an ordered destination, reusable image or coverage mask with declared uses |
| Presentation owner | Acquire targets, decide plane eligibility, present and retire display uses |

The [display composition plan](../desktop/compositor/display-composition-plan.md)
owns presentation choices on Linux. Compare encoders on the same required
draws. Account separately for eliminated imports, draws and copies. A
successful plane assignment can leave only capture work for an encoder.

The [incremental plan](incremental-scene-rendering-plan.md) owns the one
execution graph. The [GPU platform](nucleus-gpu-plan.md) owns reusable
device mechanisms and shader tools. Rendering owns its operations,
shaders, scheduling and quality policy. Keep those choices internal. The
compositor, shell and applications have independent devices or device
owners, resource budgets and authorization. Never route a client through
the compositor's private drawing API.

The [Web rendering decision](../platforms/web/web-platform-qualification.md#rendering-decision)
tests whether Graphite can execute the same paint workload with a
different runtime, target and completion model. Keep the graph and paint
descriptions independent of recorder, queue and surface bindings. Test
a target with no exportable handles and a completion delivered on a
later host turn. Retain the desktop measurements, worker strategy and
specialized fast paths on their qualified devices.

## Phase 1 — Attribute the existing frame

Freeze the window transition baseline below with render Phase 1, before
the render owner moves. Moving it changes no drawing, so finish the
remaining workloads before Phase 2 here. Follow a revision from
[frame preparation](../../backends/skia/Sources/Renderer/render/FrameDriver.swift)
through resource resolution, recording, snap, submission, GPU completion
and presentation. Identify the cost of the persistent
[accumulator](../../backends/skia/Sources/Renderer/render/OutputAccumulator.swift),
prefix snapshots, [output conversion](../../backends/skia/Sources/Renderer/render/FinalPass.swift),
uploads and capture. Distinguish a logical snapshot from an actual copy.
Separate pipeline creation, cache eviction and queue delay from shader
execution. A late ready signal alone cannot attribute time to Graphite.

Freeze the [comparison procedure](native-render-qualification.md) on the
existing implementation. Preserve the [SHM observations](render-benchmarking.md#snapshot-reuse-and-native-upload)
as context. Repeat the [resident and fresh image comparison](render-benchmarking.md#resident-images-fresh-uploads-and-capture-at-4k)
with per-stage timings. Separate staging, queue delay, transfer and
dependent draws. Identify which cost grows with pixels, layers, changed
properties or new paint.

Freeze the physical [window transition and resource churn baseline](native-render-qualification.md#window-transitions-and-resource-churn)
on Graphite. Include the first two displayed responses, animation
cadence and cleanup through idle. Repeat on the new render owner
before attributing any change to the execution graph.

Carry forward the [full-image decision](native-render-qualification.md#host-import-and-full-image-decision)
from the Wayland server cutover. Keep Graphite staging as the control. Recheck CPU
copies, memory traffic and presentation under turnover. Verify whether protected
reuse survives real scheduler migration and whether the clock selects
an earlier target. Host import needs
safe failure recovery and competitive import and retirement costs.
Apply the Phase 4 adoption gate independently of native drawing.

**Gate.** Reproduce and distinguish an expensive producer, an unnecessary
full-output pass, a delayed acquire and an overloaded GPU. Attribute the
first late stage or mark it unresolved. Keep raw inputs, reference pixels,
work counts, timing uncertainty and acceptance limits for each workload.

## Phase 2 — Give Nucleus control of execution

Land in render Phase 4 after incremental Phase 3. Execute the prepared
graph through the existing Graphite backend first. Separate logical
resources from their physical allocations. For each use carry the device
and resource generation, subresource, read or write region, valid content,
format and range, protection, external synchronization and last consumer.
Use the same identities for tracing, cancellation and retirement.
Replay the transition baseline on Graphite with those identities.
Account for allocation and destruction separately from logical reuse
and compare the time from last use to release under turnover.

Queue uploads by exact content generation. Admit the dependency closure
of the target, including backdrop and capture readers. Hold an unrelated
upload and prove it cannot delay a ready target. Replace a surface while
an older reader is pending and check both images. Extend the staging
bounds from [render Phase 3](render-concurrency-and-presentation-pipeline-plan.md#phase-3--separate-rendering-gpu-submission-and-display-ownership)
to all pending, resident and retiring storage, by bytes and slots.
Under continuous demand, fill
each budget and verify bounded admission, progress of retirement and
recovery after the last reader releases. Trace allocator waits alongside
destruction even when cleanup runs on another thread.

Resolve a physical plan on the device owner. Choose load, clear, discard
and store from proven coverage and preservation. For opaque library work
model the entire declared use until backend completion. Leave internal
barriers and allocations to the library. Never alias storage on an
assumption about a hidden pass. Track transient bytes,
staging ranges, reusable textures and imported storage once. Reuse or
alias only after every overlapping use retires. Allocate within the
current limits before adding the residency policy in incremental Phase 4.
Keep recorder, encoder, native image and queue handles inside adapters.
Expose dependencies and completion records in Swift. Avoid a general
drawing API that duplicates SkCanvas or a second scene graph.

Partition work only where the result has defined semantics. An isolated
path mask can feed a native fill. A custom blend that reads its destination
requires the precise preceding content. Keep the dependent group ordered
if it cannot cross the boundary intact. Preserve the scale, pixel phase,
clip, alpha, color and content identity of cached results. Carry each
authorized capture and release even when a draw disappears.

**Gate.** Compare the unchanged Graphite executor to the Phase 1 controls.
Run a device-free validator over the plan and injected failures. Reject
uninitialized reads, stale imports, unordered conflicting accesses, early reuse and
missing terminal outcomes. Require equivalent pictures and bounded work
with no extra submission, readback or synchronous wait. Then complete
[visual batching](visual-primitives-and-materials-plan.md#phase-2--select-drawing-and-storage-by-cost)
and repeat the baseline before comparing encoders.

## Phase 3 — Isolate the native compositor opportunity

Close render Phase 4 with a Linux Vulkan experiment. First qualify the
[Swift Vulkan draw calls](swift-vulkan-qualification.md#command-cost)
on the batched fixture. Keep binding overhead separate from the cost
of the execution strategy. Use the compositor's
existing device, queue authority, imports and presenter. Start with one
resident textured window on an output that requires composition. Add
ordered translucent windows, transforms, clips, rounded corners and
changing properties. Bind persistent geometry and compact per-instance
data. Batch only compatible operations. Keep the eligible fullscreen
direct-scanout control free of composition work.

Run the [window transition comparison](native-render-qualification.md#window-transitions-and-resource-churn)
with both encoders. Compare resident motion with opening, closing,
resizing and storage turnover after idle and with advance input.
Keep allocation policy and automatic clocks fixed for the encoder swap.
Qualify changes to either independently.

Carry the [offscreen upload and shader test](native-render-qualification.md#protected-reuse-and-native-sampling)
into this fixture. Replace its verification readback and host fence
wait with the output's existing completion. Order the transfer and
dependent draw in one submission. Keep CPU and GPU leases distinct.
Lease [worker-owned staging](native-render-qualification.md#worker-owned-staging)
and return it to the worker that filled it once the transfer retires.
Transfer changed rows into the resident texture against its accepted
generation. Use a complete image on uncertain history.
Compare the same draws with a resident image before changing the
upload source. Measure registration, target selection, latch, readiness
and actual flip for each path.

The [probe](native-render-qualification.md#native-frames-on-the-compositor-device)
found the gain in uploads and little in composing one window.
[Graphite samples a texture](native-render-qualification.md#a-shared-texture-beside-graphite)
the compositor fills in its own submission ahead of Graphite's frame,
and a 4K upload then leaves the main actor. SHM client uploads
[take that path](native-render-qualification.md#client-uploads-through-the-shared-texture):
the copier process fills renderer staging, a transfer retires by its
own fence, and only the transferred rows are damaged. The device owner
has allocated and retired that staging since render Phase 3. Lease it in
worker-owned pools that hold only the changed rows. Compare several
busy clients, resizing and a directly driven display. Record the GPU
performance state and the desktop's own GPU use in every light-load
comparison.

First change only the encoder. Then compare rendering straight to an
acquired target, preserving an accumulator and using regional intermediates.
Offer the same legal pass reductions to Graphite. Use identical
[sparse damage and destination histories](incremental-scene-rendering-plan.md#phase-2--derive-visible-work-and-sparse-damage)
through output conversion for both encoders. Attribute gains from
eliminating work separately. Keep output encoding after working-space
blending and preserve the preconversion capture point. Prove a fused pass
against the [output color contract](../architecture/nucleus-runtime-architecture.md#output-color)
before counting its savings.

Exercise a real Skia producer feeding native composition and a native
result consumed by a dependent Skia operation. Use supported image and
synchronization interfaces. Prove access transitions, layout and queue
ownership on Vulkan and encoder ordering and completion on Metal with a
small offscreen exchange. Include external acquire, rejected submission,
abandonment and device loss. Count actual backend submissions. A library
flush can introduce a queue boundary even on the same device. Keep each
unshareable group together. Never synchronize by waiting on the CPU,
copying through host memory or reaching into a private command buffer.

Reuse the [internal shader build](nucleus-gpu-plan.md#renderer-shader-build)
from the draw fixture. Keep the experiment in isolated fixtures. Preserve
the production renderer and remove experimental switches and losing code.

**Gate.** Record which candidates advance to production qualification
in the [qualification record](native-render-qualification.md). Require a
gain beyond noise over the best equivalent Graphite plan including
interoperation. Check the first two flips, later animation and retirement
against the Phase 1 limits even when steady-state drawing improves.
Judge the Vulkan opportunity independently of Metal
feasibility. Reserve adoption for the integrated comparison. Keep
Graphite until the candidate shows an integrated advantage with at most
one additional submission per frame, no blocking waits and no
correctness regressions.
If graph improvements explain the gain, keep them with Graphite. Record
the limiting cost and a concrete reopening condition. Continue render
Phase 5 independently of that decision.

## Phase 4 — Qualify production desktop composition

Land in render Phase 6 after incremental residency and material semantics.
Take each winning operation through the real compositor in dependency
order. Start with imported and uploaded image sampling and ordered
composition. Then qualify analytic shapes and masks, shadows and bounded
backdrop filters, and finally output conversion and copies. Reuse the
existing color parameters and CPU reference. Decide each extension on
its own evidence. Keep unqualified operations with their existing owner.

Integrate allocation, cache admission and submission with the device
owner. Bound in-flight geometry, property and upload storage by actual
retirement. Prebuild the bounded pipeline set, account for cold starts
and eviction, and remove obsolete warmup entries with replaced draws.
Keep one ordered completion authority across native and Graphite work.
Record the backend completion of each use before releasing its objects.
A flip cannot retire unfinished GPU work. A GPU signal cannot retire an
active scanout, pending readback or external consumer.

Exercise the compositor cases in the [production matrix](native-render-qualification.md#production-matrix)
before replacing an operation. Freeze the selected operations and costs
for display composition Phase 4. Then calibrate scheduling and
complete display composition Phase 5. Repeat the matrix with the resulting
assignments and clock policy, including an unexpected fallback to GPU
composition, before late sampling.
If no native operation qualified, prove the same matrix on the retained
executor and record the decision. Never ship two selectable renderers.

**Gate.** Require the comparison rule on the integrated path, bounded
memory, independent outputs, secure revocation and exactly one outcome
per obligation. Remove superseded bridge methods, caches and tests tied
to old representations. Keep behavioral coverage. Requalify the desktop
under contention and on physical displays in the existing desktop stages.

## Phase 5 — Extend proven operations to application rendering

Open render Phase 8 with this phase. The [Android application baseline](../platforms/android/android-render-stack-plan.md#phase-5--qualify-devices)
uses the Pixel 7 Pro.
Compare the remaining cost in shell, Swift and NitroUI workloads
before adding recording workers. Test persistent geometry,
property updates, image and glyph batches and reusable Skia coverage
against fresh recording. Share the semantic compiler and independently
qualify Vulkan and Metal execution. Keep text shaping and raster quality
with the existing typography owner. Preserve full custom drawing semantics.

Use the established device mechanisms when they preserve synchronization
and lifetime. The public GPU backend has its own consumer gate. Keep a
single submission authority per device. Exercise macOS drawable
and external texture presentation, Linux Wayland release and Android
swapchain recreation. Adopt only qualified operations, retire replaced
implementations and measure the remaining Graphite producer cost before
render Phase 8 considers parallel recording.

**Gate.** Repeat the production comparison on each affected host. Verify
staged and published consumers at their existing gates, including shader
resources, startup and dependency closure. Keep application shader choice
independent of renderer shaders. In render Phase 9 move the accepted
ownership rules into runtime architecture, preserve repeatable checks
and rejected cases in qualification, update references and retire this plan.
