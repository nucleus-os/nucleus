# Shared rendering and presentation

Status: active. Phases 1 through 7 are complete.
[Phase 8](#phase-8--compile-animation-samples-incrementally) is under way.
[Window frame timing](#phase-12--qualify-window-frame-timing) remains open.
The deferred [visual checks on Mac windows](native-render-qualification.md#mac-windows-on-metal)
for resize, display changes and moving glass do not block this sequence.
The physical timing checks still apply.

The [desktop](native-render-qualification.md#vulkan-composition-on-the-desktop)
and the [applications](native-render-qualification.md#vulkan-composition-of-applications)
on Linux, Android and Windows compose through the Vulkan composer, and a Mac's
through the [Metal composer](native-render-qualification.md#metal-composition-of-applications).
A page composes through its own [WebGPU composer](native-render-qualification.md#webgpu-composition-in-the-browser).
Nothing composes with Graphite any longer.
The [qualified fixed primary](native-render-qualification.md#candidate-5-compositor-integration)
is the display control.

## Invariant

Implement the [rendering architecture](rendering-architecture.md) once
for applications and the desktop. Moving, fading and scrolling should
reuse drawing. Glass should react only to changes in what it samples.
Input should reach the earliest eligible scanout without extra queued
work, broken client lifetimes or an idle power cost.

Run the phases in order. Each replaces its predecessor's superseded
production decisions, updates the [runtime description](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
and records the checks in the owning qualification. Use test-only
comparisons until a replacement covers its contract. Ship one
implementation per operation and selected backend. Keep independent
pixel and event oracles in tests. A failed gate calls for correcting
the design before depending on it.

Use the same two consumers throughout. On the desktop, move, resize
and close a rounded window over wallpaper and a translucent panel.
In an application, scroll a document behind glass while moving and
fading a sidebar and updating text. Vary the size of the scene separately
from the size of the change. Include an independent Wayland client.
Preserve [application handoffs](application-render-qualification.md),
[direct scanout](../desktop/compositor/direct-scanout.md),
[Web portability](../platforms/web/web-platform-qualification.md#shared-rendering-changes)
and [recovery](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases)
throughout. Use the [recording contract](render-benchmarking.md#recording-contract)
for diagnosis and [matched physical comparisons](render-benchmarking.md#acceptance-and-reporting)
for decisions about cost and latency. Keep GPU timing out of correctness gates.
Establish the physical control before moving the owner it measures.
Use deterministic tests between decisions. A new capture or driver build
needs a specific unresolved question.

## Phase 1 — Share frame preparation and identity

Complete. [FrameComposition](../../frameworks/rendering/Sources/FramePlanning/FrameComposition.swift)
lists each draw's clipped pieces, which keep the original source mapping.
One record defines what a backdrop reads and writes.
The [draws](../../frameworks/rendering/Sources/FrameExecution/FrameDraws.swift),
coverage accounting and validation all use
[those decisions](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
Only the planner decides what shows: no encoder consults coverage. Keep the
[independent full redraw](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeFrames.swift)
as the pixel control. It draws every operation whole and in order.

One [frame graph](../../frameworks/rendering/Sources/FramePlanning/FrameGraph.swift)
holds every pass of a recording, from the retained group through the
scene, its filters, the pointer and conversion to the display plane and
each copy. Each pass names the
[versions it reads and makes](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
Paintings name the decoded images they draw. Validation follows each
write to the display, copy or later frame that needs it.
The driver settles what every image lacks before it builds the graph and
records nothing the graph omits. Preserve the distinction between a
logical pass and the physical passes that implement it.

Applications and the desktop share the
[records of each attempt](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
at a frame, from the revision it is to show through its submission to
its ending and the device's completion. Display and Wayland receipts
stay in their adapters and name the same submission. Keep Metal's
presented handler in its adapter as well, and connect it to a record
once a question on macOS needs it. The
[inspector](render-benchmarking.md#frame-inspector) joins them without
assuming one frame per input or a shared process clock. Apply the
[attribution checks](render-benchmarking.md#frame-attribution) to every
subsequent phase.

**Evidence.** The [attempt tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/PreparedFrameTests.swift)
follow accepted, unchanged, blocked, refused, withdrawn, failed and lost
frames from revision to outcome. In a trace of the Linux host's fixture
application, the inspector followed 43 frames from their revision through
the device to the compositor's answer, beside 41 attempts that had
nothing new to submit. A [device-free model](../../frameworks/rendering/Tests/FramePlanningTests/FrameCompositionTests.swift)
and [18 random runs](native-render-qualification.md#paired-painting-and-repair)
on the RTX 4090 hold repaired frames against the full redraw. Each run
must meet fractional edges, repeated content, disjoint repair and nested
reads while three display images rotate. Both suites fail once a partly
covered pixel counts as opaque or a blur forgets its halo. The same
literal passes, work, serials and outcomes hold in a lane run with and
without a trace. So do the frames admitted, the submissions outstanding
and the order they retire in while a
[gate](../../desktop/compositor/Tests/CompositorRendererLinuxTests/QueueGate.swift)
holds up to three in the GPU's queue. An attempt's end names its
submission again or says it made none, so the inspector tells a frame
that submitted nothing from one whose report is missing or contradicted.

## Phase 2 — Separate the renderer from Skia

Complete. [FrameExecution](../../frameworks/rendering/Sources/FrameExecution/PreparedFrame.swift)
holds the prepared frame, its staleness, the output and image ledgers,
frame records, output color and the presenter's contract. It also owns
[admission](../../frameworks/rendering/Sources/FrameExecution/FrameAdmission.swift),
[output history](../../frameworks/rendering/Sources/FrameExecution/CompositionStore.swift),
[retained validity](../../frameworks/rendering/Sources/FrameExecution/RetainedGroup.swift)
and [completion accounting](../../frameworks/rendering/Sources/FrameExecution/SubmissionLedger.swift),
generic over the images a device makes. The scene, the admission and the
submissions outlive a device. Its own suite runs without one.

[Painted images](../../frameworks/rendering/Sources/FrameExecution/PaintedImages.swift)
decide which paintings are drawn, what of an older image still
holds and when each goes. Skia is the [paint producer](../../backends/skia/Sources/Renderer/render/PaintProducer.swift)
that draws them, and each host supplies the device and presenter.
[Image storage](../../frameworks/rendering/Sources/FrameExecution/ImageStorage.swift)
bounds the bytes of every image a renderer makes, those of copies and
scratch included. It weighs the cost of
rebuilding one against how recently it was read, keeps what a reader still
needs, and refuses a frame whose storage cannot be secured. Every host
relieves its renderer under memory pressure. Randomized repairs on the GPU
match whole redraws while images give way between frames. The
[submission ledger](../../frameworks/rendering/Sources/FrameExecution/SubmissionLedger.swift)
bounds the work a device has unfinished.

[Running out of either](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
never drops content from a frame that is shown. The frame is refused, keeps
its damage and is tried again with less kept to save work. A decoded
picture waits for room the same way. Pictures that arrive after a context
or a device is replaced still repaint every output that shows them. The
[tests on the GPU](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RoomTests.swift)
run a renderer out of memory and out of queue, and replace it while an
unchanged scene still shows its pictures.

[Frame stores](../../frameworks/rendering/Sources/FrameExecution/FrameStores.swift)
settle all of these in one order, which any backend follows. A
[symbolic device](../../frameworks/rendering/Tests/FrameExecutionTests/SymbolicDevice.swift)
runs the same stores, planner and graph without a GPU, and
[every frame](../../frameworks/rendering/Tests/FrameExecutionTests/FrameStoresTests.swift)
has to match a redraw that keeps nothing. Scenes change at random while
images give way, find no room and go out of date, recordings are lost,
displays refuse frames, clients hold their content back and the output
locks. The [retained group captures](native-render-qualification.md#renderdoc-captures)
confirm first use, reuse, a second output and eviction on Vulkan.

A [comparison on the physical display](render-benchmarking.md#drag-over-a-retained-stack)
chose when to keep the stack: once an image spares a frame a million
pixels. With a large translucent window over four panels that cuts GPU
time from 1.35 to 0.57 ms. Below the limit the extra pass costs about as
much as it saves. An image stays through 60 frames without use, which
spares brief pauses the cost of drawing it again. The memory budget and
the order in which paintings and the stack give way remain assumptions.
The measured drags come nowhere near the budget.

The Linux and macOS hosts pass their suites. The Android host builds, and
hosted CI built the Windows host at `b601e57da`. Behavior when other
programs fill a GPU's memory, integrated GPUs, power and HDR remain
unmeasured. The tests simulate running out.

**Exit.** A device-free test realizes the same plan with admitted,
evicted, rejected and stale resources. Replay, reuse and reconstruction
agree under pressure, including held client acquires and lock changes.
Compare first use and reuse on the physical display before choosing a
retention policy. Verify [module ownership](../collider/collider-architecture.md#frameworks),
[build keys and reuse](../collider/collider-build-qualification.md#native-frame-planning),
package access, SDK closure and host adapters on each affected role.
No desktop or backend code enters portable planning.

## Phase 3 — Own submission and native output

Use the [Graphite audit](graphite-composition-audit.md) to establish
what each device must preserve. Work in the reusable backends over the
[frame stores](../../frameworks/rendering/Sources/FrameExecution/FrameStores.swift).
Keep device choices private and the
desktop fixture and its GPL implementation outside the SDK.

1. **Build one complete Vulkan frame with ready inputs.** Start with
   reusable command and upload storage, pipeline preparation, binding
   reuse and ordered batches. Carry fills, transformed textures, clips,
   opacity, blending and repair through pointer, copies and final
   conversion. Exercise direct and retained destinations. Check actual
   attachment loads, stores, transitions and queue work.
2. **Add changing application paint.** Lower simple in-place commands
   directly. Account for any new paint surfaces, including those for
   text. Hand off Graphite-produced images with explicit format, queue
   ownership, layout, waits, signals and lifetime. Keep conversion native
   throughout. Exercise Linux applications and Android swapchains before
   relying on a Linux display-specific capability. Preserve the Android
   device minimum. Then run the
   [comparison before effects](native-render-qualification.md#native-composition-before-effects)
   on Vulkan for both ready content and fresh paint. Before Metal, fix
   defects in the shared drawing and lifetime contracts and avoidable work
   the port would inherit. Track remaining device costs through Phase 3.
3. **Complete Metal and compare it too.** Carry the same contract
   through Metal command buffers and drawable lifetimes. Choose binding
   and memory strategies on each device. Run the same comparison there.

Step 1 is complete. [Frame draws](../../frameworks/rendering/Sources/FrameExecution/FrameDraws.swift)
lower a whole graph into records, batches and runs that any device's
encoder takes. The Vulkan
[composer](../../backends/vulkan/Sources/CompositionVulkan/Composer.swift)
draws them, converts the result and hands the images on in one submission.
It fills its command storage, binds and draws. Pipelines, views,
descriptor sets and tables are made once and found again. The
[encoder comparison](native-render-qualification.md#composition-encoders)
checks its pixels against Graphite, a sampled reference and itself under
repair.

The [frame renderer](../../backends/vulkan/Sources/CompositionVulkan/FrameRenderer.swift)
drives the composer over the frame stores. It takes each prepared frame
through direct, retained and converted destinations, the pointer, copies
and client acquires, within the image budget. Its
[randomized frames](native-render-qualification.md#native-frames) equal a
redraw that draws every operation alone, byte for byte. A refused frame
submits nothing, and a lost device ends every later one.

An image that others hold in between names the use they leave it in and
get it back in. The submission that uses it takes it and gives it back, and
keeps it and its semaphores until it completes. Client, display and capture
[buffers](native-render-qualification.md#native-frames) change hands so,
with sync files on both sides. The [recorded commands](native-render-qualification.md#recorded-commands)
agree with the work the composer counts, and match Graphite's passes and
submissions.

Step 2 is complete. The native renderer draws a painting's rectangles,
strokes and images [in place](../../frameworks/rendering/Sources/FrameExecution/PaintingDraws.swift),
without a texture or a submission of their own. Plain ones share a draw with
the fills and images around them.

Text and curves keep an image, which a
[painter](../../backends/vulkan/Sources/CompositionVulkan/FramePainter.swift)
draws. The [Graphite painter](../../backends/vulkan/Sources/PaintingVulkan/GraphitePainter.swift)
draws all that a frame needs into images the native renderer owns, in one
submission right before the frame's on the same queue. The composer takes
them all over in one step of its own commands, so the handoff takes no
semaphore, copy or host wait, and the frame's time covers it. A frame with
nothing new to paint submits once.
Small paintings share [pages](../../frameworks/rendering/Sources/FrameExecution/PaintedImages.swift),
and so an allocation, a render target and a draw. Same-sized edits keep
their place when earlier readers are ordered before the write. The Vulkan painter
keeps one canvas for the page's lifetime. Images go back to a
[pool](../../backends/vulkan/Sources/CompositionVulkan/PaintSurfaces.swift)
once nothing shows or reads them, so changing content allocates none. The
image budget limits their count as well as their bytes.

The planner knows a painting that one color covers. It leaves out what lies
beneath, and the background is drawn only where it can show. Large plain areas
are cleared, which takes no shader.
[Painted frames](native-render-qualification.md#painted-frames) hold all of
this to a redraw.

Linux applications run on it from their own host. A render core draws its
frames through a [frame composer](../../backends/skia/Sources/Renderer/render/FrameComposer.swift)
and Graphite draws only what frames sample. The
[Vulkan one](../../backends/vulkan/Sources/PaintingVulkan/VulkanFrameComposer.swift)
drives the frame renderer, under the same serials, image budget, admission
and recovery. Decoded pictures go into images that paintings and frames both
sample. Window buffers and the buffers clients lend are adopted once and
then found again.

Android applications run on it through the same composer. A frame waits for
its swapchain image at the stage that draws to it, leaves it ready to
present and signals the present, all in its one submission. The image keeps
its swapchain, so a frame still on the GPU outlives a resized or replaced
surface. [Emulator launches](native-render-qualification.md#native-android-applications)
check their lifecycle. Windows applications present the same way.

The compositor's [outputs](native-render-qualification.md#the-compositors-outputs)
give it their images the same way: a buffer that a display scans out, one
that is copied for a display on another GPU, and a virtual output's. Each
[slot](../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutSwapchain.swift)
keeps the image it was adopted as until another device imports its buffer.

The compositor and the hosts of Linux, Android and Windows applications make
this composer for every device they bring up. None offers another.

Text and pictures with a [gain map](native-render-qualification.md#pictures-with-a-gain-map)
stay with Graphite. A painting with
[either](../../frameworks/rendering/Sources/RenderModel/DirectPainting.swift)
keeps a texture instead of being drawn in place, and Graphite fills it for the
headroom of the display that shows it.

The composer draws what is [taken of a window](native-render-qualification.md#what-is-taken-of-a-window)
too: copies of a frame, of what an output shows and of some layers, the
pixels a client shows, and the snapshot that stands in for a client. A copy
of a new frame is drawn in that frame's submission. The GPU writes the rows
that the CPU reads into [memory](../../frameworks/rendering/Sources/FrameExecution/CopiedRows.swift)
that is used again once nobody holds it. One copy that finds no room fails
by itself.

A client's buffer is drawn from as it is, whether it was lent or its pixels
were left in memory. One whose colors are not the working space's is
[decoded](../../frameworks/rendering/Sources/FrameExecution/ColorDecoding.swift)
where it is drawn, in every space and alpha mode a client can declare, on
Vulkan and Metal [alike](native-render-qualification.md#clients-colors).
Vulkan fixes how luma and chroma become RGB into a pipeline's layout, so
each [encoding](../../backends/vulkan/Sources/CompositionVulkan/VideoSampling.swift)
of a [client's video](native-render-qualification.md#clients-video) has
pipelines of its own. They are made when the first frame shows it, and that
frame reports the wait.

The composer's pipelines are made on the
[warm-up's](../../backends/skia/Sources/Renderer/render/PipelineWarmup.swift)
thread before the first frame, and kept for later runs. A frame that still
waits for one reports it, as it does Graphite's. Prepare the conversion
variants each host can select. The Linux window composer prepares
[both SDR curves](native-render-qualification.md#preparing-window-conversions)
before it knows whether the window can scan out. Display primaries and
gamma exponents remain draw data. Graphite's first-frame painting
compiles still need separate coverage.

The composer [times](../../backends/vulkan/Sources/CompositionVulkan/SubmissionTimer.swift)
its submissions and passes between the same pipeline stages as Graphite, and
reports them through the same [records](render-benchmarking.md#frame-attribution).
A frame's time adds that of the paintings submitted before it, without the
overlap.

The [last comparison](native-render-qualification.md#applications-on-the-rtx-4090)
ran both renderers over nine changing scenes. The native one took 15–38%
fewer GPU cycles in eight of them. For eight changing labels it takes 11%
more, about 6 µs a frame. There, [tighter rows](native-render-qualification.md#changing-labels-and-charts-on-vulkan)
removed a second painting pass. The slow label frames at low clocks came
from the driver waiting to release an old recording, which the composer
now [releases before the painter submits](native-render-qualification.md#releasing-recordings-before-the-painter-submits).
Submission then took less than Graphite's at the median and the 95th
percentile. Recording such a frame still costs slightly more, because
its labels are painted into pages first. Keep small repairs in the
comparison on both devices. Preserve the table's gains and the lifetime
of pages read by earlier frames.

Step 3 is complete. The [Metal composer](../../backends/metal/Sources/CompositionMetal/Composer.swift)
draws ready images from the same records. On the Mac Studio,
[pixel and lifetime checks](native-render-qualification.md#ready-images-on-metal)
passed for partial repairs, rounded masks, conversion, queued frames and
replacement of an offscreen drawable. Ready images take one composition
command buffer.

Composition is Metal 4 throughout. Its [queue](../../backends/metal/Sources/CompositionMetal/CompositionQueue.swift)
retains nothing and tracks no hazards, so each submission has a
[slot](../../backends/metal/Sources/CompositionMetal/CompositionSlot.swift)
that keeps its records and textures in memory until Metal reports on it,
and a barrier orders each pass after what it reads. A failed commit ends the
queue. Everything pending on it is then reported as failed, and the core
replaces the renderer.

Graphite has no Metal 4 backend and paints on a classic queue of its own.
The [Metal frame composer](../../backends/metal/Sources/PaintingMetal/MetalFrameComposer.swift)
uses the shared frame stores and orders the two queues with
[shared events](graphite-composition-audit.md#where-producer-ordering-can-fail),
without a copy or a wait on the CPU. Graphite signals the serial of each
painting with the commands that paint it, and the frame waits for it. A
painting waits for earlier frames only when it edits a page they can still
read. Graphite tells of a painting that the GPU stopped only when it is
asked, so the host asks while one is unfinished. The two submissions share a
serial. [Offscreen checks](native-render-qualification.md#painted-frames-on-metal)
cover page edits, queued readers, producer and consumer refusal, external
waits and last-use release.

The [Mac host](../../platforms/macos/Sources/MacPresentation/MetalLayerPresenter.swift)
makes this composer for each graphics context. The composition queue presents
the drawable right after the frame's commands and reports what became of them,
and the window admits the frame immediately before the commit. The composer
repairs the composition it keeps and fills each fresh drawable from it.
[Window checks](native-render-qualification.md#mac-windows-on-metal)
cover pixels, resize during recording, late completion, closing, a failed
frame and extended range.

On a [Mac's display](native-render-qualification.md#applications-on-a-macs-display)
the native renderer takes less GPU time than Graphite in seven of the nine
scenes used on Vulkan, and 3% more where everything moves. The table of 1,920
labels takes 25% more, because its labels are painted into pages first. Large quads are
[divided](../../backends/metal/Sources/CompositionMetal/DrawDivision.swift)
so that most of a window's pixels go through the cheapest shader that draws
them exactly. A frame of ready content takes one command buffer there. The
Apple GPU lanes run under Metal's validation, which no renderer trips. Live
resize and movement between displays have not been watched there.

Take a rounded mask's coverage from the mask and the pixel alone, as the
[pixel contract](rendering-architecture.md#pixel-contract) requires, so that
no repair, cover or content edge changes a corner. Graphite chose between two
ways to cover one, which could leave a repaired corner up to 17 levels of 255
unlike the whole frame's. The
[corner tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RoundedMaskPixelTests.swift)
hold a repair and a cover, over fills and client images, to the whole frame
without an exception, and so do Metal's. A Mac window repairs a corner under
an opaque cover exactly.

**Exit.** Ready content reaches a converted target in one composition
submission and eligible direct presentation needs none. New paint
orders before its reader without a synchronous host wait, a boundary
copy or a second composition submission. The rounded corner cases pass on
each native renderer without an exception. Check external fences, partial
failure, readback, surface replacement and device loss. Inspect actual
commands and pixels with the [native controls](native-render-qualification.md#execution-and-effect-checks).
Resolve regressions in the base path before adding effects.

## Phase 4 — Replace window-sized shadow rasters

Complete. Vulkan, Metal and Graphite each work a
[shadow's coverage](rendering-architecture.md#shadows) out as they draw it.
A shadow has no image to generate, retain, stretch or evict, so placement,
size, opacity and color are all draw data. No canonical patch is kept: a
stretched one was up to three code values off between pixels, and small
shapes would have needed a second path.

The planner marks the flat middle of a large shadow, which is drawn as a
plain fill, and leaves out what later layers hide. An application's rounded
opaque background now [hides what lies beneath it](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation),
also where several windows overlap. New content no longer repairs its
layer's shadow.

**Evidence.** Each renderer lies within the bounds of an
[independent Gaussian reference](native-render-qualification.md#shadows)
for fractional positions, unequal radii, overlapping edges, translucent
colors and uneven scales. Repairs match whole frames exactly on both native
renderers. In a [scene of overlapping windows](native-render-qualification.md#overlapping-windows-with-shadows)
that change size at every step, the native renderer takes 7% less GPU work
than Graphite on an RTX 4090 and 2% more GPU time on an M2 Ultra.

## Phase 5 — Implement material filtering

Complete. Vulkan, Metal and Graphite each encode [Dual Kawase](rendering-architecture.md#backdrop-materials)
from [one sequence](../../frameworks/rendering/Sources/FramePlanning/DualKawase.swift)
of levels and footprints, and draw the last step with the material's look
and clip straight into the composition. A clear Gaussian is no material and
keeps its sigma. [Phase 6](#phase-6--reuse-filtered-content-and-adopt-native-composition)
gives the native renderers theirs.

**Evidence.** Every step of both native renderers, and the result of all
three, lies within the bounds set for an
[independent reference](native-render-qualification.md#materials), with odd
and one-pixel extents, edges, transparency and extended color. Repairs match
whole frames exactly through motion and nested glass. The intended changes
of appearance are recorded there. A frame with glass and conversion is one
composition submission.

With [three moving materials](native-render-qualification.md#moving-glass) on
an RTX 4090, the new blur takes Graphite 1% less GPU work than the Gaussian
it replaced, and the native renderer 7% less. On an M2 Ultra it takes
Graphite 16% more GPU time and the native renderer 29% more.

For that, materials blur about twice as far as the Gaussian did, through
three levels at an offset of three. [One constant](native-render-qualification.md#materials)
sets that. Glass that glides over still content changes at its rim alone, and
Reduce Transparency replaces it with a solid color. Tests hold both, and
nobody has judged the motion on a display.

## Phase 6 — Reuse filtered content and adopt native composition

Complete. In every renderer each output keeps one image at half its size
with the [filtered source](rendering-architecture.md#backdrop-materials) of
every material, each where it lies on the output. The
[planner](../../frameworks/rendering/Sources/FramePlanning/BackdropRepair.swift)
follows every change into it by drawing order. A label above glass leaves it
alone, moving glass lacks what it reveals, and a change beneath spoils what
it reaches. A frame draws again only what the lacking part samples. In a
[model](../../frameworks/rendering/Tests/FramePlanningTests/BackdropRepairTests.swift)
of random scenes with overlapping glass each repair equals a full redraw, and
so it does in the [renderers](native-render-qualification.md#materials).
A material replaces what lies beneath its middle, so nothing there is drawn
unless a filter samples it, and panes that overlap do not filter each other
again. The glass of a window filters what lies behind that window, before the
window draws anything. Its own shadow and content no longer reach the glass,
so [dragging the window](render-benchmarking.md#drag-over-a-retained-stack)
filters only the strip that its title bar reveals, and nothing on the way
back.

The image of the stationary stack holds glass and paintings as well. It goes
on past every backdrop that stands still with all it samples, so windows with
title bars no longer end it. A
[model](../../frameworks/rendering/Tests/FrameExecutionTests/FrameStoresTests.swift)
of random scenes over such stacks matches a full redraw, and every renderer
matches its whole frames exactly over still glass and a clear blur.
[Dragging a window](render-benchmarking.md#drag-over-a-retained-stack)
over two that stand still draws no more than over a plain panel. Over pixels
the image holds, that takes 30% fewer GPU cycles than with the stack ending
at the first title bar's buttons.

The renderer keeps that image where it spares a frame enough pixels or
[passes](render-benchmarking.md#still-glass-under-a-moving-title-bar). An
opaque window whose title bar slides along a still one takes the place of
what that one's glass had filtered, so the still glass used to be filtered
again in every frame. With the image it is not, which spares 30–50% of the
frame's GPU time.

The desktop composes with the native renderer. In
[window drags](native-render-qualification.md#vulkan-composition-on-the-desktop)
on the RTX 4090 it takes 6–41% fewer GPU cycles than Graphite and about half
the CPU time to record a frame. Each pixel used to pay for the mask or border
its record carries, and a large window's hairline frame took a quarter of the
time to move the window. A record now covers only the pixels its edges
and corners reach. What lies between is drawn as a plain rectangle, or not at
all where a border surrounds nothing.

[Applications](native-render-qualification.md#vulkan-composition-of-applications)
on Linux, Android and Windows compose with it too, and
[those on a Mac](native-render-qualification.md#metal-composition-of-applications)
with the Metal composer. The shared renderer has no other frame path. It
keeps Graphite as the paint producer, and tests keep a Graphite encoder of
their own as a control. Graphite gets nothing that only frames show: clients'
images reach the composers without it.

[Pages](native-render-qualification.md#webgpu-composition-in-the-browser)
share the planning, reuse and draw lists, and have a WebGPU encoder of their
own. Glass works there, only what changed is drawn, and a turn that changes
nothing leaves the canvas alone. On the RTX 4090's display every sample holds
120 frames per second. A painting that changes everywhere costs a page more
than before.

Materials share what they filtered only where they filter the same scene.
The levels of every blur in a frame go through the same temporary images,
which later frames use again. A client's request for a blur and the
desktop's own materials are the same operation in the plan, and what gives
way when memory is short depends only on its use and the cost of drawing it
again.

A repair still grows to filter glass again that the stack's image holds
finished. That [costs 5–10 µs](render-benchmarking.md#still-glass-under-a-moving-title-bar)
of the frames it happens in, and no rule avoids it, since a plan cannot count
on an image that may be refused.

The native renderers draw the clear Gaussian of `BackdropView` too, in
[steps](../../frameworks/rendering/Sources/FramePlanning/GaussianBlur.swift)
on a grid fixed to the output. They lie closer to an
[independent Gaussian](native-render-qualification.md#clear-blurs) than
Graphite does, and repairs match whole frames exactly.

**Evidence.** A label over still glass
[filters nothing](../../frameworks/rendering/Tests/FramePlanningTests/BackdropRepairTests.swift),
and content that moves beneath glass repairs only the samples it reaches.
Scenes match a full redraw
[whatever becomes of the images](../../frameworks/rendering/Tests/FrameExecutionTests/FrameStoresTests.swift)
kept for them, so losing one costs time alone. The desktop and applications
pass the pixel, lifetime and display checks of each backend's
[adoption record](native-render-qualification.md#adoption-record), which
also states what is unmeasured. No switch between renderers is left, and
each backend has one frame path. The first frame after an install or a driver
update takes the desktop [about 50 ms longer](native-render-qualification.md#vulkan-composition-on-the-desktop)
than with Graphite.

## Phase 7 — Schedule from one timeline

Complete. Keep this scheduling policy fixed through the remaining phases.

- **[One timeline](rendering-architecture.md#one-display-timeline)** per output
  binding predicts the refreshes the cursor plane, the fences and the
  desktop's frames aim at. The kernel's own completion times date it, on
  `CLOCK_MONOTONIC`. It replaced separate predictions for the cursor and the
  desktop, the refresh requests sent to the driver after idle and the raster
  observations that scheduled frames.
- **The cursor goes with the frame** when both are due. Alone it commits as
  before.
- **[One start rule](native-render-qualification.md#one-start-rule)** replaced
  five.
- **The driver's image observation** tells an application when its frame
  appeared and holds back an update that asked for a time. It schedules
  nothing else. No prediction is reported as a presentation.

On the [fixed 4K 120 Hz RTX 4090 control](native-render-qualification.md#first-frames-and-pointer-motion-on-one-timeline),
the first frame of a drag after idle took 4.5–11.0 ms from request to
scanout, down from 13.4–24.5 ms. No cursor commit went ahead of it.
Pointer-only motion was steady on the same driver. That measurement
ends at receipt. Phase 12 qualifies what a window can report.

## Phase 8 — Compile animation samples incrementally

Start at an immutable publication. Preserve its source and base revision
when [sampling the tree](../../frameworks/rendering/Sources/RenderModel/RetainedTreeStore.swift)
for an application window or desktop output. Two targets can sample the
same publication at different times and hold both results. A new sample
must leave the publication and earlier samples intact.

1. Track which local values each sample changes, including linked motion
   and authorized scroll input. Include the previous sample's changes
   when a value returns to the model or an animation ends.
2. In the [scene compiler](../../frameworks/rendering/Sources/FramePlanning/CompiledScene.swift)
   combine those changes with a publication delta only when its base
   matches. Across skipped or reordered revisions compare shared storage
   in both directions, including removals. Rebuild on unrelated sources
   or when a complete difference cannot be established.
3. Update the affected records and their dependents. Preserve drawing,
   clips, effect inputs and the existing damage and repair rules. Keep
   publication cost separate from sampling and compilation.
4. Repeat with an earlier compiled view still in use. If changing two
   records copies a whole table, share unchanged storage across views.
   Measure this before changing the representation.

**Exit.** The [sample comparisons](native-render-qualification.md#animation-samples)
match a fresh walk and a full redraw. With the change and its dependencies
fixed, growing the static scene adds no layer visits or whole-table
copies to the ordinary sample update. Report remaining walks and
allocations by stage.

## Phase 9 — Derive demand per output

First resolve the [virtual display visibility failures](../desktop/desktop-handoff-qualification.md#combined-lifecycle)
with the existing demand policy. Keep the opening frame, lock and
recovery cases passing as demand becomes selective.

Replace the [desktop's broadcast of scene and animation demand](../../desktop/compositor/Sources/RenderServerRuntime/DisplayFrameDemand.swift)
with a decision for each output binding. Derive it from the
[retained scene](rendering-architecture.md#animation-samples-and-output-demand)
before asking a clock for work. Reuse the compiler's dependency records
so a local change needs no full scene walk or frame preparation to
decide which outputs to wake.

1. Map changed contributions and pending motion to affected outputs.
   Include the old and new footprints, dependencies and what motion
   can cross before the next sample. Arrange the next wake for delayed
   starts, entry and the final value. Wake conservatively on uncertainty.
2. Let a binding acknowledge an unchanged contribution to the revision.
   Preserve outstanding damage and obligations. Settle a revision only
   when every current binding has accepted its part or proved it unchanged,
   and at least one output exists. Invalidate the proof on a change to
   layout, binding or authorization. Start a new binding with a full view.
3. Keep cursor, capture, client callbacks, timers, lock and recovery
   requests independent. Retain demand while blocked and reconsider
   it when the binding or available credit changes.

**Exit.** On [two stepped displays](native-render-qualification.md#output-demand)
an animation local to one causes no frame wake, preparation or submission
on the other. Both show crossings, removals and final values correctly.
An unchanged acknowledgment creates no presentation feedback or buffer
release. A capture of the still output stays paced at its own refresh.

## Phase 10 — Unify display submission identity

Give each [accepted display submission](rendering-architecture.md#display-submissions)
one identity. Keep the [renderer attempt](render-benchmarking.md#frame-attribution),
the clock's request and each device queue submission distinct. A request
can end unchanged or refused. Direct scanout can succeed without GPU work.

1. At acceptance bind the output, binding generation and submission
   serial to the exact request and contributors. Carry that identity
   through the [desktop](../../desktop/compositor/Sources/RenderServerRuntime/Desktop.swift),
   [surface feedback](../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfacePresentationState.swift),
   [copies](../../desktop/compositor/Sources/CompositorWaylandRuntime/FrameCopyScheduler.swift)
   and observations. Remove independent reconstruction from serials.
2. Bound the outstanding records. Return commit capacity on completion.
   Settle feedback in order from matched evidence or a terminal outcome.
   Retire storage after its last reader and fences. Keep the three
   lifetimes with their owners and let them finish independently.
3. Drain old generations through replacement, lock, revocation and loss.
   A missing completion requires recovery before reusing the commit
   slot. A missing observation leaves visibility unknown. A capture
   alone has no new display submission.

**Exit.** The [submission checks](native-render-qualification.md#display-submissions)
settle each obligation once, including cancellation. Reused serials and
late results cannot complete newer work. Missing visibility evidence
cannot hold the next commit or retain buffers indefinitely.

## Phase 11 — Make clock transitions explicit

Once the accepted submission owns its identity, the
[output clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
only needs to track the work it can advance. Replace overlapping optional
fields with one state per binding. Give each state the data required
to leave it.

1. Model idle, armed, composing, waiting for binding or publication credit and
   submitted awaiting completion. Match every reply to its request,
   wait or accepted submission. Keep delayed visibility and storage
   retirement outside the clock's work state.
2. Accumulate new demand and timer deadlines while busy. Preserve
   suspension and retry limits across transitions. Release a waiting
   cursor when a frame will make no commit.
3. Replay the same histories before removing the old representation.
   Preserve the [start rule](native-render-qualification.md#one-start-rule),
   cost samples, timeline ordering and capture pacing.

**Exit.** [Clock replay](native-render-qualification.md#clock-replay)
produces the same targets, wake times and actions. Every wait has a
matching way to resume or cancel. No second scheduling path remains.

## Phase 12 — Qualify window frame timing

Follow input through the stable request and submission identities to
the first presentation containing its effect. Run the
[window timing gate](application-render-qualification.md#window-frame-timing)
on the macOS Phase 4 and Linux Phase 2 application hosts. Check drawable
presented times and public Wayland `wp_presentation` feedback. Include
an independent Wayland client, a third-party compositor and a GPU
producer alongside native clients.

Replay coalescing, replacement, discard, unrelated publications, output
migration and changes of refresh policy. Keep frame cost, missed eligible
refreshes and input latency separate. Preserve the source and uncertainty
of every timestamp. Receipt alone measures completion.

**Exit.** Both hosts pass the stepped histories and physical frame-budget
checks. Deliver the qualified samples and coverage to
[desktop foundations Phase 3](../frameworks/ui/nucleus-ui-desktop-foundations-plan.md#phase-3--report-frame-time).
That plan owns the public report and can proceed before Phase 13.

## Phase 13 — Qualify hardware, display paths and hosts

The driver's remaining observations, its recovery and the use of more planes
need the same displays, modes and restarts, so qualify them together. Keep
the timeline's policy fixed meanwhile. Require the patched driver for
physical NVIDIA scanout. Follow the [driver qualification](../desktop/compositor/compositor-hardware-qualification.md#driver-qualification)
and [observation contract](../desktop/compositor/compositor-hardware-qualification.md#image-observation-contract).
Keep driver construction, signing and recovery outside application
and renderer builds.

1. Verify [earliest-time enforcement](../desktop/compositor/compositor-hardware-qualification.md#timed-presentation)
   on both sides of a refresh, with independent readiness, replacement and
   refusal. Follow the exported render fence to its owner. Establish whether
   a useful deadline arrives before changing driver behavior. Separate queue
   delay, execution, signal delivery, atomic admission and hardware latch.
2. Find what holds the driver's commit call for
   [2.9 to 4.8 ms after five seconds idle](native-render-qualification.md#first-frames-and-pointer-motion-on-one-timeline),
   where it otherwise takes 0.07 ms, and whether the first frame can avoid it.
   Scheduling needs no count of refreshes across idle, so qualify
   [retrace continuity](../desktop/compositor/compositor-hardware-qualification.md#retrace-continuity-and-idle-power)
   only for a consumer that does. Keep automatic
   clocks and no persistent polling.
3. Use ordered contributors to propose [plane assignments](../desktop/compositor/direct-scanout.md#plane-eligibility)
   only on capable hardware. Preserve whole-image composition on refusal.
   Check client release, cursor, capture, HDR, lock and revocation under
   contention. Keep uncovered direct scanout free of composition work.
4. Match per-layer starts to applied images through slot reuse,
   interleaved cursor changes, promotion, mixed planes, VRR and multiple
   outputs. Preserve unknown results where no unique match exists. Check
   the timeline's predictions at other modes, on several displays with
   independent refresh rates, and on a driver that dates a completion with
   the refresh that shows it.
5. Keep the [Candidate 5 timed cursor check](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
   until the replacement pair passes physical checks for the clock,
   image attribution, time thresholds and independent same-image cursor
   motion. Then replace the build check with a versioned capability
   that distinguishes the qualified behavior for the device and mode.
   Revalidate in the display adapter at join, rebind and resume. Refuse
   missing required support and fall back safely for optional features.
   Keep exact build identities in the evidence.
6. Repeat handoff, stale color state, suspend, hotplug, compositor
   death, loss, rollback and cold boot, with frames in flight on each path.
   Use the [archived controls](native-render-qualification.md#nvidia-display-baseline)
   for historical comparisons. Requalify each production pair independently.
7. Run the [application matrix](application-render-qualification.md#shared-renderer-matrix)
   on each supported host, the browser included. Reconcile the runtime, SDK,
   diagnostics and platform contracts. Preserve the attribution and
   presentation evidence for the subsequent [native UI check](../frameworks/ui/native-layout-qualification.md#mutation-to-presentation).
   Qualify rendering independently of SDK packaging, NitroUI and the
   choice of shell authoring language.

**Exit.** Publish the capability matrix and exact qualified artifacts.
Every supported route has one implementation owner and named correctness,
lifetime and recovery evidence, and keeps completion, release and recovery
with observations late or absent. Every performance claim has a physical
control, and no timing capability is enabled without physical evidence.
Configurations that could not be tested stay outside the claims, with their
gaps recorded in qualification. No stale resources, idle work or duplicate
outcomes remain after teardown. Update the index and downstream owners,
then retire this plan.
