# Rendering pipeline

Status: active. Phases 1 through 6, 8 and 10 established the baseline.
Phases 7, 9 and 13 recorded the initial decisions. The
[retained composition work](#retained-composition) has reached the step 5
encoder comparison. Step 4 still needs allocation pressure and physical
reuse checks. The work connects presentation evidence to the draw
plan and revisits the execution
decisions of Phases 3, 4, 6, 7 and 10 before Phase 14.
Phase 12's scheduling gate passed.
Phase 12 enforces NVIDIA display admission. Complete the
[driver implementation](../desktop/compositor/nvidia-display-driver-plan.md)
and qualify the [display timeline](#one-display-timeline) from application
input through scanout before Phase 14. The owners this
plan builds on are in place: scene publications are immutable, the
compositor's renderer and each display device run on threads of their own,
applications present off their UI thread, client buffers keep their imports and windows survive a
lost renderer. The [runtime architecture](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
owns those rules. This plan owns all remaining rendering, scheduling
and hardware plane work for the compositor and applications.

## Invariant

A change costs the work it causes and nothing else. Every display shows
the newest eligible scene it can finish by its deadline, on its own
clock, whatever the UI, another display or the GPU is doing.

1. **One immutable scene.** An application or window change publishes one
   revision. Nothing downstream reads live state.
2. **One preparation per display.** Each display prepares its own frame
   from that revision, in parallel with the others, for its own target
   time. Preparation is pure CPU work that can be thrown away. It visits
   what changed, what that exposes and what the destination lacks.
3. **One execution graph.** Preparation yields the single description of
   what to draw, copy or send straight to a plane. Every required result
   is a root of the graph, and work no root needs does not exist.
4. **One GPU owner per device.** It binds the graph to memory, encodes,
   submits and retires. How an operation is encoded stays
   behind that owner.
5. **One display owner per display device.** It decides what reaches the
   screen, commits it atomically and reports what was shown.
6. **Motion without the UI.** Animation, scrolling and granted input feed
   preparation directly, so motion never waits for application code.

No owner waits synchronously for another. Every use of a resource has one
completion authority and ends exactly once. Preserve the
[handoff rules](../architecture/nucleus-runtime-architecture.md#owners-and-handoffs),
[presentation clocks](../architecture/nucleus-runtime-architecture.md#presentation-clocks)
and [structural lifetimes](../architecture/nucleus-runtime-architecture.md#resource-lifetime)
throughout. More CPU concurrency never justifies extra GPU submissions
or latency.

## Target architecture

```mermaid
flowchart TD
    Scene["Scene owner · input, policy, transactions"]
    Prepare["Preparation · one immutable frame per display"]
    GPU["GPU owner · bind, encode, submit, retire"]
    Display["Display owner · planes, cursor, atomic commits, flips"]
    Scene -->|Immutable revision| Prepare
    Scene -->|Motion and input grants| Prepare
    Display -->|Target, credit and plane capabilities| Prepare
    Prepare -->|Execution graph| GPU
    Prepare -->|Images that need no drawing| Display
    GPU -->|Images and their fences| Display
    Display -->|Shown, or refused| Scene
    Display -->|Scanout retirement| GPU
```

| Owner | Decides | Never does |
| --- | --- | --- |
| Scene owner | Content, policy, authorization, layout | Wait for a renderer, GPU or display |
| Scene compiler | Persistent geometry, order, dependencies and bounds derived from revisions | Mutate a view or layer, hold a native handle |
| Preparation | Visible work, damage, repair, required samples, graph | Allocate on the GPU, call back into scene state |
| GPU owner | Physical resources, passes, encoding, submission, retirement | Consult scene authority |
| Encoder (Graphite) | How one operation is drawn | Own the frame, a queue or a lifetime |
| Display owner | Plane assignment, commit, cursor arbitration | Draw, or commit what the desktop did not authorize |

The shell and applications compile their own NucleusUI content with the
same code. The compositor sees their committed surfaces. Each process
owns its scene, device, caches and budgets, and no client reaches the
compositor's drawing API. Each GPU's displays are scheduled on that GPU's
owner, and a graph starts and ends with it.

### Four representations

| Representation | Owner and update |
| --- | --- |
| Views and application state | The UI actor mutates retained objects and publishes one transaction |
| Visual revision | The scene owner publishes identities, local drawing, properties, order and changed roots |
| Compiled scene | The renderer updates persistent indices and reusable preparation; it can be rebuilt from any revision |
| Execution graph | Preparation selects work for one target, sample and destination |

### Three histories

Damage means three different things. Track each on its own.

- **Scene damage** accumulates from the revision each target last
  acknowledged.
- **Cached images and tiles** record the content they actually hold.
- **Each acquired destination** is repaired from its own last valid
  contents. Unknown contents, a changed format or missing history need a
  full draw. A rejected offer never advances displayed state.

### One frame, end to end

1. The display owner issues a target: device, topology and output
   generation, credit and deadline. Clocks sleep once nothing is owed.
2. The scene owner publishes complete eligible transactions at the latch,
   preserving synchronized subsurfaces, configure and buffer pairing,
   FIFO, commit timers and acquire readiness.
3. Preparation samples the revision at the target and builds the graph.
4. The GPU owner encodes and submits what the graph needs, and the offer
   names the scene, sampled content, damage, synchronization and
   resources. A direct image skips this step.
5. The display owner validates authority and generations, then commits.
   Acceptance is irrevocable for lifetimes. It reports rejection,
   acceptance and the flip separately.
6. Each use retires on its own evidence. A GPU completion cannot retire
   the image on screen, and a flip cannot retire an unfinished copy.

Two composed frames can overlap. Columns show event order only.

```text
Time moves right   1          2          3          4          5          6
Scene owner        Publish A  Publish B
Preparation        Prepare A  Prepare B
GPU owner                     Submit A   Submit B
GPU                                      Finish A   Run B      Finish B
Display owner                 Accept A              Show A     Accept B   Show B
Scanout                                             Read A     Read A     Retire A
```

### Example — Moving a toggle thumb

One step of a switch animation moves the thumb in a long settings list.

1. **Publish.** The track and thumb keep their identities. The revision
   carries the thumb's new position and shares everything else.
2. **Compile.** The thumb's transform and bounds change in the index. The
   track's drawing and the shaped labels are reused.
3. **Prepare.** Damage covers the old and new thumb with its antialiased
   edge and shadow. The track replays where the thumb left it. A backdrop
   that samples those pixels widens the area.
4. **Draw and show.** The acquired buffer is repaired from its own
   history. A fresh buffer may need a full draw, and a display that
   missed a frame still owes its older damage.

Unrelated rows add no shaping, recording or visits. A full redraw at the
same animation time gives the same pixels.

## Browser execution with full Swift Wasm

The same responsibilities share one thread in the browser. The
[Web host](../platforms/web/nucleus-web-platform-plan.md#phase-3--return-control-to-the-host)
samples time, publishes, prepares, records and submits in one animation
callback, then returns without waiting. The browser owns the event loop
and physical presentation, so queue completion retires resources and
proves nothing about display.

Acquire the canvas texture late, submit before yielding and never carry
it into another turn. The canvas can need every pixel even when only a
thumb moved, so redraw it or use a bounded intermediate the application
owns.

### Web applicability by phase

Run the [single-threaded Web checks](../platforms/web/web-platform-qualification.md#shared-rendering-changes)
in each phase that changes shared rendering. The
[threaded topologies](../platforms/web/web-render-concurrency-plan.md#candidate-topologies)
are a separate investigation.

| Phase | Browser requirement |
| --- | --- |
| 2, 3, 4 Preparation and graph | Work serially. Validate the target after resize or replacement. Repair fresh destinations at every opportunity. |
| 5 Independent displays | Require no worker pool. Return to the host without waiting for a worker, fence or promise. |
| 6 Batching | Keep batches independent of recorder, queue and surface bindings. |
| 8 Motion | Evaluate the shared rules at callback time. The baseline cannot advance them while the main thread is blocked. |
| 12 Deadlines | Coalesce requests and resume without replaying missed callbacks. Leave the submission deadline unknown. |
| 13 Late input | Sample eligible input already in the current turn. Never pump the event loop for newer input. |
| 14 Applications | Hold the repair, lifetime and recovery rules on the canvas. Verify the same application source against the browser SDK, with no native display handle or threading assumption in shared contracts. |

## Decisions made on evidence

The architecture above holds whichever way these go. Each has a default
that stands when a gain is not shown on the integrated workload under the
[comparison rules](render-benchmarking.md#acceptance-and-reporting). Ship
one production policy, record the result and its reopening condition, and
delete the losing code. A phase can close on the default.

| Decision | Made in | Default |
| --- | --- | --- |
| Which operations Nucleus draws itself | Phases 7 and 10, per operation and backend | Graphite draws it |
| Accumulator, regional intermediate or straight to the target | Phases 4, 7 and 10 | Windows straight to the target, displays through the accumulator |
| Shape of sparse damage | Phase 3 | The simplest policy within noise |
| Which content gets a hardware overlay | Phase 11 | Composition |
| Which interactions sample input late | Phase 13 | None: sample at preparation |
| Parallel recording | Phase 14 | One recorder, kept without an experiment |

Skia keeps complex paths, text rasterization, image codecs and custom
paint in every outcome. Full Skia replacement is not a goal.

## Measurement rules

A phase closes on correct pixels, order and lifetimes, never on a speed
comparison with the revision before it. Measure only when a choice between
two designs depends on the result, with both built from the repository and
run together. The
[baseline table](render-benchmarking.md#render-ownership-baseline) names
each control and its phase. Keep the same scenes, inputs and workload
identities through every later comparison.

- Pair at least ten same-build runs on the physical display to set a
  workload's noise allowance. Report p50, p95, p99 and worst case per output,
  with drops, CPU time and peak memory.
- Vary total nodes independently of changed nodes. Include cursor-only
  motion, a window drag, one dirty leaf in a large tree, full
  invalidation, output replacement and the copy into a display without a
  GPU, cold and warm.
- Attribute cost to queue wait, computation, allocation, lock contention,
  scheduler delay or external waits.
- Change one thing at a time. A gain from eliminating work is never
  credited to an encoder.
- Keep direct scanout free of composition work in every comparison.

## Phase 1 — Encode a real copy

Complete. Typed command calls cover command buffers, image barriers,
copy, semaphore waits and signals and queue submission, with full-width
stage and access masks. The
[copy into a display without a GPU](../../backends/vulkan/Sources/RendererVulkan/DmaBufImageCopy.swift)
records through them with synchronization2, which every device now
requires. The Graphite signal, foreign ownership transfers, layout
transitions, sync file and per-slot fence are unchanged.

A typed call costs what the C function pointer costs when its command
reads every argument, 15.28 against 15.27 ns. The
[command cost record](swift-vulkan-qualification.md#command-cost) keeps
the measurement and what it leaves out: encoding through the NVIDIA
driver. The affected GPU and session tests passed on the new copy.

The [frame inspector](../../tools/frame-inspector.sql) reports each owner
thread's queue depth and wait beside the stage costs, a traced lane
samples the call stacks of every program it runs, and a
[list scrolling](render-benchmarking.md#list-scrolling) test replays one
finger motion over 10,000 rows. Exclude captures when Phase 5 counts empty
requests: a capture composes a frame that presents nothing.

This phase froze no baselines. A later phase that needs a comparison
builds the revision before its change and measures the pair, under the
[measurement rules](#measurement-rules). The order, identical pixels and
retirement of the copy under delayed semaphore and display completion were
not exercised as a separate matrix. The copy stays outside the Phase 4
graph, whose target is the image it reads. Device-free tests hold its fence
open and reverse completions to check retirement and reuse, and the virtual
display's writeback checks its pixels. A semaphore held open on a real
device is not exercised.

## Phase 2 — Prepare immutable frames

Complete. One frame passes through three steps, with unchanged pixels.

1. **Preparation** walks the scene, lowers geometry, culls, summarizes
   resources and plans damage. It yields a
   [`PreparedFrame`](../../backends/skia/Sources/Renderer/render/PreparedFrame.swift),
   an immutable value that holds no GPU object: the plan, the paint
   content it names, its colors, damage, cursor, the copies it may serve
   and the time it is meant to be seen.
2. **[Recording](../../backends/skia/Sources/Renderer/render/RenderCoreFrameRecording.swift)**
   binds it to an acquired target and encodes it without reading the
   scene. A frame whose device, topology, lock, scene, resources or
   composition history moved on is discarded first, and its copies wait
   for the next.
3. **The [offer](../../backends/skia/Sources/Renderer/render/RenderCoreFrameOffers.swift)**
   names the scene revision it shows, and its answer settles that
   revision.

A backdrop names the operations drawn before it, which are all it samples.
An output whose display converts colors now skips a frame that changes
nothing, as other outputs do, because the conversion is chosen before
damage is planned.

A direct scanout is still tried before preparation. Walking the scene
first would cost a fullscreen client every frame and import windows it
hides. If the display refuses the client's buffer, the frame is composed
from the same publication. Phase 11 moves plane candidates into
preparation. Its deadline stays with the output clock that asked for
it.

The [gate tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/PreparedFrameTests.swift)
discard a frame at each generation and record two outputs' frames
prepared together. The planner, pixel, backdrop, direct scanout and
session tests pass.

## Phase 3 — Redraw only what changed

Delivers "visits what changed" in item 2 of the invariant.

Complete. The compositor's own composition repairs disjoint regions:
damage compares what each layer draws, repeats through backdrops until
none is left half repaired, and selects the resources to resolve and the
passes to replay. Presentation includes the original edits and reached
filter outputs. Only scene repair needs the extra halo a blur reads.
The cursor is damage of the presented image only. Each
warm destination keeps its missing region through color conversion.
[Randomized scenes](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RepairPixelTests.swift)
match a complete redraw. A frame that changes no pixel presents nothing,
and an animation then moves on to the next refresh. Linux applications
repair the buffer they acquire and report what changed since their last
commit, and the copy into a display without a GPU moves only what the
frame wrote. A client's surface and buffer damage reaches the scene as
separate rectangles for shared memory and DMA-BUFs, through its scale and
viewport; a commit whose damage cannot be placed, or that follows damage
that was lost, changes the whole surface. A capture into a DMA-BUF its
session filled before draws what the frame changed, what the client calls
stale and the cursor. A scrolled list rasterizes only the rows it exposes
and its scroll thumb moves without being drawn again.

- Project old and new footprints with clips, antialiasing and filter
  outsets. After a reorder revisit only overlapping ranges whose order
  changed. Query content that motion exposes.
- Propagate changes forward through effects in drawing order, then walk
  required samples backward to find contributors, including covered
  content a backdrop reads and its sampling halo. An unknown footprint
  expands to the whole affected group.
- Stay conservative under partial opacity, rounded edges, masks,
  destination reads and unknown coverage.
- Select producers before resolving their resources. Skipping an occluded
  draw never drops a release, capture use, completion or feedback.
- Keep the [three histories](#three-histories). When a plane covers part
  of a composed image, record what the image underneath holds, so moving
  the plane repairs what it exposes. Renderer replacement invalidates
  every history.

Carry bounded, disjoint regions across each boundary:

1. **Applications.** The [Linux presenter](../../platforms/linux/window-client/Sources/WindowClientRender/WaylandBufferPresenter.swift)
   reports changes since the previous commit in buffer coordinates and
   repairs its acquired image from that image's history.
2. **Client content.** Combine surface and buffer damage for SHM and
   DMA-BUF through scale, transform, viewport and output coordinates,
   rounding outward. Keep reads, uploads and replay sparse.
3. **Destinations.** Carry repair through output conversion, the copy
   into a display without a GPU and capture. Prove preservation, load and
   ownership transitions before clipping a pass, or draw it in full.
   Reconvert everything a changed profile, encoding or night light
   affects.
4. **The display.** Send no `FB_DAMAGE_CLIPS`: no plane of the
   workstation's NVIDIA GPUs or of the virtual test display has the
   property, so nothing here can qualify it. Reopen with a display whose
   planes do, as a laptop panel's self-refresh needs. It is a hint in
   framebuffer coordinates since the plane's previous flip, omitted when
   uncertain, and proves nothing about contents.

A region holds at most 16 disjoint rectangles, joined where that adds the
fewest pixels. On simulated 3840×2160 edits, the share of the image drawn
is:

| Edit | Exact | At most 16 | At most 4 | 256-pixel tiles | Bounds |
| --- | ---: | ---: | ---: | ---: | ---: |
| Opposite corners | 0.1% | 0.1% | 0.1% | 1.1% | 100% |
| 20 terminal lines | 9.7% | 11.4% | 25.5% | 37.1% | 31.6% |
| 40 scattered glyphs | 0.5% | 18.8% | 58.3% | 31.0% | 92.1% |
| 200 scattered glyphs | 2.3% | 96.0% | 96.0% | 82.7% | 96.0% |
| Crossing strips | 2.9% | 2.9% | 2.9% | 28.8% | 100% |

Exact coverage of 40 glyphs takes 108 rectangles and of 200 takes 1,433.
These are areas, not times. Reopen the limit, or Smithay's hybrid
`damage/shaper.rs`, if a physical trace shows a frame that scattered
changes make late.

**Removes** the per-frame layer snapshot union and the single bounding
rectangle.

**Gate.** Match a complete redraw for opposite-corner edits, an opaque
cover revealing a changing client, overlapping translucent siblings,
nested blurs, rotation through three buffers, lost contents, rejected
presentation and independent outputs. On the sparse fixture unrelated
middle content escapes replay. A scrolled list replays and draws only its
exposed rows and whatever its destination lacks.

## Phase 4 — Execute one graph

Delivers items 3 and 4 of the invariant, still drawn by Graphite.

Complete. Preparation decides the
[passes that compose a frame](../../frameworks/rendering/Sources/FramePlanning/FrameComposition.swift)
by walking back from its repair: an operation nothing above needs is left
out, an opaque one ends the need for what lies under it, and a backdrop
keeps everything it samples. The paintings and shadows to draw, the client
images to import and the passes between backdrops all come from that walk.
A second [graph](../../frameworks/rendering/Sources/FramePlanning/FrameGraph.swift)
takes the composition to the display and its copies. A pointer the frame
draws is blended aside only where it shows, and copies read the
composition itself. The [frame inspector](render-benchmarking.md#frame-inspector)
shows each frame's repair, operations, passes and intermediate bytes.
A frame whose client images the queue refuses is dropped with its damage
kept, so the next one shows them.

| Rule | Where it is enforced |
| --- | --- |
| Uninitialized read, unordered draw, unused work | The two graphs' device-free validators |
| Stale import or preparation | The frame's generations, compared before anything is recorded |
| Early reuse | Client resource retirement by last use, and each cached texture's last writer |
| Missing outcome | The presentation ledger and the owner thread, which answer each request once |

Skia owns backdrop scratch and the blended pointer. A Gaussian blur
with sigma at least one reads the composition through a shared view
into filter scratch before writing back. Smaller filters can collapse
into a single draw and need an independent source copy. Each is one
opaque declared use, so the graph assigns no storage of its own.

Client staging is bounded per client and in total by bytes and slots,
from the copy in to the last read. What textures occupy on the GPU has no
shared budget, as [Phase 9](#phase-9--keep-the-limits-each-owner-has) decides.

Random edits check the result: frames repaired into three reused images,
with a moving pointer, color conversion and refused frames, match
independent redraws, and so do their copies without the pointer. A direct
frame submits no GPU work.

The accumulator remains what the compositor's frames repair. The speed of
the graph was not compared with the revision before it.

**Build the graph in preparation.** Each operation names its input
versions, read footprints, destination writes, order, precision,
estimated cost and last cancellable stage. Start from the required
display and copy results and walk backward. Remove unreachable producers
and merge compatible passes, preserving blend order, group isolation and
prefix reads. Fix the content range before acquisition. Represent each
appearance of a surface once, with its visible region, transform, opacity,
color and sampling constraints, sharing content between appearances. Keep
the [per-output contribution record](../architecture/nucleus-runtime-architecture.md#presentation-clocks)
through culling, reuse and fusion. Barriers, shader bindings, transient
allocation and KMS properties stay out of the graph.

**Execute it on the GPU owner.** Separate logical resources from
allocations. Each use carries device and resource generation,
subresource, region, valid content, format, range, protection, external
synchronization and last consumer, and tracing, cancellation and
retirement use the same identities. Choose load, clear, discard and store
from proven coverage. Model opaque library work as one declared use until
its completion, and never alias storage on a guess about a hidden pass.
Reuse storage only after every overlapping use retires.

**Admit uploads by dependency.** Queue them by exact content generation
and admit what the target needs, including backdrop and capture readers.
A drawing already transfers only the client images it draws. Bound
pending, resident and retiring storage by bytes and slots.

Partition only where a result has defined meaning. A path mask can feed a
fill. A custom blend that reads its destination keeps its whole group
together. Keep output conversion and capture where they are in the order.
Expose dependencies and completions in Swift without growing a general
drawing API or a second scene graph. Show graph dependencies and damage
decisions in the [frame inspector](render-benchmarking.md#frame-inspector).

**Removes** the fixed composite, convert, copy and submit sequence, and
summary-driven resolution.

**Gate.** Direct scanout, an overlay appearing and disappearing, composed
and direct capture, HDR conversion, mixed refresh, teardown and memory
pressure keep pixels and capture equivalent, with zero composition passes
on direct frames and one terminal outcome per use. Injected assignments
and rejection, a moving overlay over changing content, a removed cover on
a reused target and a copy that omits the cover match independent
redraws. A device-free validator rejects uninitialized reads, stale
imports, unordered conflicts, early reuse and missing outcomes. An
unrelated upload held open delays no ready target, and a full budget
admits, retires and recovers. No extra submission, readback or wait.

## Phase 5 — Present each display independently

Delivers item 2 of the invariant for every display at once.

Complete. The renderer starts a frame, a
[pool of threads](../../desktop/compositor/Sources/CompositorRendererLinux/PreparationPool.swift)
all displays share prepares it from values alone, and the renderer binds,
records and submits it. Only that last part, client content and retirement
are serial on a device.

- **Damage.** Asking for a frame takes its display's damage. A newer scene
  is damage for the frame after it, and a frame that is refused or comes to
  nothing gives its damage back to its own display.
- **Order.** The frame that has to start soonest goes first, from its
  target and what its display's frames took to prepare so far. Equal ones go
  in the order they came, none waits for one that came after it was due, and
  the last free thread is kept for a frame with little time left.
- **Clients.** A frame shows its clients as they were when it was asked for.
  What they commit meanwhile waits in the
  [renderer](../../desktop/compositor/Sources/CompositorRendererLinux/CompositorRenderer.swift),
  because the desktop answers a commit only by a frame that shows it. Where
  a faster display shows a shared window's newer commit first, the slower
  one's frame is drawn again, whole, from the newest scene.
- **Room.** The scene store holds a revision for each display's frame, so a
  slow display never keeps another from the scene.

| Gate | Evidence |
| --- | --- |
| 60, 144 and 240 Hz on two threads and on one, ties, the kept thread, two frames prepared at once | `PreparationPoolTests`, in virtual time |
| Shared window, refusal, unplugging, lock and device loss while two displays prepare | `ScanoutRendererTests` |
| Mixed refresh, hotplug, pause, lock, capture and device loss in whole sessions | the session lane |

Traces tell the two waits apart: `swift.renderer.prepare.waited_ns` is a
frame's wait for a thread, and its fence shows its wait for the GPU. Two
real displays of different refresh rates have not been tried together. The
[display matrix](render-benchmarking.md) keeps that check.

## Phase 6 — Batch drawing by cost

Delivers cheap drawing inside item 4, on Vulkan and Metal.

Complete. How a painting is drawn follows from the painting alone, so
motion never changes it.

- **In place.** A [simple painting](../../frameworks/rendering/Sources/RenderModel/DirectPainting.swift),
  a few plain rectangles, images and opaque text, is drawn where it is
  shown, among the operations around it. Graphite batches it with them. It
  takes a texture only where a fade or a rounded clip must treat commands
  that cover one another as one group.
- **One texture.** Paths, filters, translucent text and long drawings keep
  a texture per scale and range, and a change repaints its damage.
- **Tiles.** A painting of more than 2048 × 2048 pixels is kept in
  [tiles](../../frameworks/rendering/Sources/FramePlanning/PaintProduction.swift).
  Only those an output shows exist, a change redraws those it reaches and
  the others pass to the new painting as they are.
- **Text.** A registered drawing owns the text layouts it draws.

A changed view still publishes its whole drawing. The view records all of
it either way, and the transaction carries a handle to commands the host
shares without a copy, so a changed range would save nothing.

| Gate | Vulkan | Metal |
| --- | --- | --- |
| Launcher in place and through textures: order, glyphs, group opacity | `DirectPaintingPixelTests`, at 1× and 1.25× | `MetalPaintingTests` |
| Scrolled list against whole frames, simple and dense rows | `ScrolledListTests` | `MetalPaintingTests` |
| Moving content repaired in part against whole frames | `RepairPixelTests` | `MetalPaintingTests` |
| Large painting: seams, fades, positions between pixels | `LargePaintingTests` | `MetalPaintingTests` |

Drawn in place, the launcher's 26 paintings hold 2 textures on Metal, and
its first frame after warm-up compiles no pipeline on Vulkan. GPU time
and peak memory were not recorded.

## Phase 7 — Keep Graphite as the encoder

Settles how far item 4 of the invariant goes beyond Graphite.

Decided without an experiment. Graphite draws every composition
operation, and transfers of client images keep their native path beside
it. The [adoption record](native-render-qualification.md#graphite-composition)
holds the evidence and the condition for reopening. The graph and its
batches still name operations by meaning, so the choice stays local to
the GPU owner.

## Phase 8 — Animate and scroll without the UI

Delivers item 6 of the invariant for animation and scrolling.

The presentation graph is implemented: properties follow others through
bounded expressions, by the [runtime architecture's rules](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation).
A spring that others follow is an ordinary animation of what they follow, and
a clip follows its layer's linked size. [`PropertyLinkTests`](../../frameworks/rendering/Tests/RenderModelTests/PropertyLinkTests.swift)
covers chains, cycles, bounds, removal, replacement and displays with their own
times. The scroll indicators use it, and an indeterminate
[progress indicator](../../frameworks/ui/Sources/NucleusUI/ProgressIndicator.swift)
loops on it. [Section headers, floating views and scroll effects](../frameworks/ui/scrolling-architecture.md#followers)
follow the offset through it. Compositor input goes by the [windows each display last
presented](../desktop/compositor/shell-agnostic-compositor-architecture.md), held by
[`ShownWindowsTests`](../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/ShownWindowsTests.swift).

The compositor's displays animate one published revision, each at its own
target. Its store changes only when an animation starts or ends, so its scene
may hold loops. [`FrameRequestTests`](../../desktop/compositor/Tests/RenderServerRuntimeTests/FrameRequestTests.swift)
hold that for two displays. The dock, notification and panel cases of the gate
are [`PresentedMotionTests`](../../frameworks/rendering/Tests/RuntimeGraphTests/PresentedMotionTests.swift):
half a second without the UI, continuous position and speed when interrupted,
and one outcome each. A busy UI finds at most the latest reply of each kind for
each surface, by [`RenderMailboxTests`](../../platforms/linux/window-client/Tests/WindowClientRenderTests/RenderMailboxTests.swift).
Those runs judge correctness. On a physical display a stopped application's
[scroll and spring](render-benchmarking.md#list-scrolling) missed no refresh of
their own.

- **Animation is intent.** The snapshot carries property, endpoints,
  curve or spring and begin time. Preparation evaluates it at the target.
  Completion, and an interrupted animation's presented value and velocity,
  return as messages naming their revision.
- **Scrolling has its own document.** The [scrolling architecture](../frameworks/ui/scrolling-architecture.md)
  owns tracking, glides, overscroll, prepared rows and observers. This
  phase supplies the graph its sticky headers, indicators and
  scroll-linked effects use.
- **Input hits what is shown.** The latest confirmed frame's geometry
  answers, under current focus, lock and revocation rules. A hidden or
  destroyed target never regains input. Layout, configure and protocol
  geometry stay on the model.
- **Bounded completions.** During a UI stall keep the latest presented
  geometry per display and reserve each required callback. Retire GPU and
  display uses locally. Never invent a Wayland frame callback.

Keep a window's animated root and its chrome together. The compositor,
macOS, Linux, Windows and Android hosts all present this way.

**Removed** per-target animation ticks on the scene owner.

**Gate.** With the main actor blocked for 500 ms, a spring and a fling
keep presenting at the display's rate without a missed deadline and their
completions arrive once it resumes. Dock displacement, a dismissed
notification among moving neighbors, a sticky header and an interrupted
panel transition need no per-sample UI transaction, reshaping or
unrelated replay. Values, velocities and one terminal outcome hold across
replacement, removal and independent clocks. Clicks at old, visible and
destination positions hit correctly during reversal and delayed feedback.
Pixels match the same animations before this phase. The scrolling
plan's Phases 2 through 4 and 6 hold their gates.

## Phase 9 — Keep the limits each owner has

Decided: no shared memory budget, no memory accounting and no general
materials system. Each owner bounds what it keeps. Graphite budgets its own
caches, image decoding and uploads have fixed limits, client staging and
idle imports are bounded per client and in total, and views return prepared
content when the system runs short. Backdrop blur stays as it is.

Reopen for a workload whose memory grows without bound or that runs a device
out, or for a shell design the backdrop cannot draw. Fix the owner at fault
before adding anything shared.

## Phase 10 — Draw straight to the display's image

Complete. Removes a full pass from item 4 of the invariant where it does
nothing.

An application window draws into the buffer it gives the compositor, and
repairs each buffer from that buffer's own history. It keeps an image of its
own only while a frame needs one: a color conversion, a copy or a backdrop
reads the composition, which the buffer cannot give. That image then stays
for 60 more frames, so a single copy does not cost two full draws, and is
released. [Runtime architecture](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
owns the rule.

A window used to convert its frames to the display's colors, and the
compositor converted them back to compose and out again for the display. It
now renders sRGB and leaves the conversion to the compositor, unless it is
offered layouts the display can show directly. Without that change nearly
every window on a wide-gamut display would still have needed its own image.

The compositor keeps its composition. Its final pass converts or dithers
every frame, except where a primary plane converts instead, as on the
qualified RTX 4090 display. There the last pass is a copy, and a prototype
that drew straight into the scanout image instead
[took more GPU time as windows closed](native-render-qualification.md#closing-snapshot-command-replay).
Reopen when drawing into a scanout image is shown to cost no more than
drawing into the composition. Its ten-bit image then also needs its own
warmed pipelines.

**Gate.** Random edits match independent redraws while frames go straight
into three reused images and while the output changes to an image of its own
and back for a copy, a backdrop and a conversion, with a moving pointer and
refused frames. A window on a wide-gamut output shows the same color as it
enters and leaves fullscreen and changes the space it renders to.

## Phase 11 — Assign visible content to hardware planes

Delivers the drawing-free path of items 3 and 5 for more than one
fullscreen image.

| Required result | Work to consider |
| --- | --- |
| Unchanged image | Keep the front buffers and service outstanding copies |
| Cursor movement alone | Update the cursor plane |
| One visible opaque image | Scan it out, including a child that covers the display |
| Several independent images | Keep unchanged planes and update the rest in one atomic state |
| A group needing effects or blending | Compose that group and put independent images on planes |
| No safe or beneficial split | Compose with normal repair and conversion |

Freeze the plane promotion, shared bandwidth and link depth controls
first, over a game through a volume change, video under subtitles and
floating video on a static desktop.

### Explain the active display path

**Command: done.** `nucomp msg outputs` gives one snapshot per output
generation: requested and active HDR and VRR, the link's depth limit where the
driver tells it, render and display devices, transfer path, color conversion,
the primary, overlay and cursor planes, and the reason for composition,
including why what covers a client could not go on the overlay. It counts
accepted, presented, direct, covered and cursor-only frames separately and
keeps the last eight distinct decisions, without client titles or pixels.
Notifications coalesce, and a query wakes no display.

[Settings](../desktop/shell/shell-settings-application-plan.md#phase-4--desktop-pages)
shows the same snapshot when its desktop pages are built. The active link
depth is open: the kernel reports only the limit, and NVIDIA's driver not even
that.

### Convert client colors on the display

A display whose primaries or transfer differ from sRGB, as most do, composes
every sRGB client until its plane can convert it. On NVIDIA the plane and the
[logarithmic output table](../desktop/compositor/compositor-hardware-qualification.md#logarithmic-output-table)
convert for SDR outputs, measured on the controller, and the
[architecture](../architecture/nucleus-runtime-architecture.md#output-color)
owns the rules. The panel's appearance is open. Applications that render in
the display's space need no conversion and stay preferred. Keep vendor
properties in the display adapter: other drivers use their standard
pipelines through the same solver.

HDR10 outputs convert through the same split. Content in the output's own
encoding, PQ content, linear floating-point content and sRGB at the
configured SDR white reach the plane when their client declares a peak within
the display's. The controller's arithmetic is
[measured](../desktop/compositor/compositor-hardware-qualification.md#logarithmic-output-table).
Remaining:

1. Blend SDR content over HDR video on the overlay, in linear light.
2. Compress highlights above the display's peak on the plane. NVIDIA has that
   stage only in the primary's Full pipeline, whose earlier use left an
   [unexplained tint](../desktop/compositor/compositor-hardware-qualification.md#nvidia-plane-color-qualification).
   Compose such content until the return to neutral is proven.

Check the conversion, path choice, SDR white and mode changes on virtual
displays against exact pixels. Measure the controller's arithmetic by link
checksum with the display left in SDR. Appearance needs a panel with real HDR
contrast and brightness: one that only accepts the HDR10 signal does not
qualify it. Leave it open until such a display is connected.

### Choose and commit planes

**Covered fullscreen client: done.** The client's buffer stays on the primary
plane and what covers it goes on the overlay, in one atomic state, as
[direct scanout](../desktop/compositor/direct-scanout.md#a-covered-client)
describes. The renderer, virtual KMS and physical seat tests pass on the RTX
4090. The rules that led there:

1. The renderer finds the rectangle that bounds everything drawn above the
   client, shadows included. A large one composes the whole output.
2. It composes that rectangle alone, the client's own pixels under the rest,
   through the ordinary passes into an ordinary scanout buffer.
3. The overlay shows that part of the buffer opaque, at the same place and
   through the same conversion.

The picture is then a crop of the ordinary composition, so translucency,
blur, rounded corners and alpha modifiers need no proof of their own.
[Hardware blending](../desktop/compositor/compositor-hardware-qualification.md#overlay-plane)
matches none of them once an output table is set, so never show a translucent
overlay. Redraw the rectangle when the client's pixels show in it and change,
or its cover does. Both images come from the same client buffer and flip
together. A capture, a lock, an animation of the client's window or a refused
commit composes the whole output. A buffer that holds only a rectangle counts
as damaged everywhere else.

**Windowed content: deferred.** Rounded corners and anything overlapping
exclude most windows, and most video needs scaling, which NVIDIA's driver
[refuses](../desktop/compositor/compositor-hardware-qualification.md#overlay-plane).
Reopen it when a supported display driver scales planes. YCbCr support alone
does not reopen it. The rest of this section then applies.

Replace the fullscreen-root shortcut with the display's ordered visible
contributors. Start with one opaque image covering the display, then one
primary with one overlay, then several planes with mixed GPU groups.
NVIDIA has one overlay per display, so give it the content that changes most,
such as video, a game or a GPU view, and keep still content on the primary.
Allocate GPU views and video the SDK may show directly as displayable memory.
Prove crop, edges and every visible effect before skipping composition.
Apply [storage eligibility](../desktop/compositor/direct-scanout.md) to
every plane, and offer overlay-only layouts in allocation feedback once
they qualify.

Preparation offers ordered candidates. The display owner publishes
capabilities, arbitrates planes across its CRTCs and returns an
assignment tagged with its generation before the rest is bound. Bound
candidates, search time and probes. Keep the previous assignment while
differences are within noise. If the latest safe start for composition
arrives first, compose and discard late assignments. Cache only
deterministic test failures, scoped to every input that affects them, and
never a busy device, missing fence or memory pressure.

Prove equivalence to the [working-space blend](../frameworks/ui/nucleus-ui-graphics-contract.md#color-gradients-and-compositing)
and output conversion, including range, precision, HDR, profile, night
light and gamma. Extend the [tested atomic proposal](../desktop/compositor/direct-scanout.md#stage-3--promotion-offer-and-answer)
to every plane and clear obsolete ones. On rejection compose the same
revision within the deadline, or keep the last permitted image, carry the
damage and report the miss. Never leave an old overlay visible on lock.
Attribute feedback to each surface's actual content. Keep refresh policy
separate from planes, and test whether a brief overlay preserves a game's
VRR cadence. Reconstruct captures from the same uses, charge them to
capture and preserve cursor mode and exclusion through promotion.

**Removes** the fullscreen-root scanout shortcut.

**Gate.** On capable hardware a game stays on its plane under a volume
indicator with no full composition, and no GPU submission when both
images are ready. Measure a benefit under
[shared bandwidth contention](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases)
before selecting any overlay. The path snapshot matches the trace through
a held flip, a rejected promotion and a brief popup. Verify first and
last overlay frames, subtitles, browser child promotion, floating video
and [edge reveal over video](../desktop/compositor/compositor-hardware-qualification.md#fullscreen-video-and-edge-reveal).
Forced rejection, capture, lock and renderer replacement match full
composition. Record unavailable hardware as open.

## Phase 12 — Meet deadlines

Delivers "by its deadline" in the invariant. The driver owns the GPU's
clocks under the [clock policy](../architecture/nucleus-runtime-architecture.md#gpu-clocks),
and no work here depends on or measures their state.

### One display timeline

The driver reports what the display did. The desktop chooses the newest
eligible content and when to start work. Each application evaluates its
scene for the intended presentation. Carry that intent through to the
first scanout containing its effect, even when several updates coalesce.
Keep every output independent and let a static desktop sleep.

| Owner | Target contract |
| --- | --- |
| Display driver | Report retrace observations, the image each flip latched when known, and breaks in continuity. Enforce readiness and qualified presentation constraints. Restore the display's color state on handoff. |
| Linux display thread | Own one timeline per binding generation. Match submissions, normalize observations and publish immutable snapshots. Keep driver identity and capability checks here. |
| Desktop scheduler and cursor | Use the same projection. Choose targets, render lead, client cutoff and the latest authorized input within the existing work bound. |
| Application host | Supply [frame opportunities](../architecture/nucleus-runtime-architecture.md#frame-opportunities) to UI, animation and GPU work. Match actual outcomes to window revisions. Keep deadlines absent when unknown. |

Prefer standard atomic KMS, fences and sequence events. Require a concrete
missing guarantee and a physical comparison before adding a driver
extension. Qualify each scanout driver against the same behavior. Keep
Wayland clients independent of the driver and give ordinary clients the
same scheduling policy. No application needs a private display connection.

### Window frame timing

Phase 12 owns the meaning of a frame sample across hosts. Establish
this contract before evaluating deadline changes. The
[desktop foundations report](../frameworks/ui/nucleus-ui-desktop-foundations-plan.md#phase-3--report-frame-time)
exposes the samples through the SDK. Use host fixtures to qualify the
contract independently of the public report.

Follow the [presentation clocks](../architecture/nucleus-runtime-architecture.md#presentation-clocks).
Keep the window, surface generation, output, target, scene revision and
submission together through feedback. Compare timestamps only in a
common monotonic domain. Preserve their source and uncertainty. Split
samples when the output, mode or refresh policy changes. Keep unmatched,
discarded and pending records distinguishable from presented frames.

- **Frame time** runs from the host display callback that starts the
  work to completion of the renderer's submission call. Retain that
  start across thread handoffs. Use `RenderFrameTimings` for the
  renderer's share. Record GPU completion and presentation separately.
  A stall before the callback can cost a refresh without adding to
  this duration.
- **Missed refreshes** count fixed-rate slots in which the visible
  window had an eligible update due and showed none. Count each slot
  once even when several updates coalesce. Require a known grid and
  evidence of what presented across the gap. Exclude idle, hidden and
  suspended spans. Report unknown coverage when evidence is missing.
  At variable refresh report error against explicit targets where
  available. The fastest interval supplies no periodic slot count.
- **Input latency** runs from the event timestamp to the first
  presentation containing its effect. Carry the association through
  coalescing, replacement and reuse of a revision. A later unrelated
  publication cannot settle it. Distinguish events with no visual
  effect from effects whose presentation remains unknown. Use the
  drawable's presented time on macOS and `wp_presentation` on Wayland.
  Separate measured from estimated feedback. Receipt alone provides
  only input-to-completion evidence.

**Gate.** Replay identical event histories through both host adapters.
Check a continuous animation, two missed eligible slots, a delayed
callback, coalesced input, an unrelated frame, a discarded submission,
receipt-only completion, output migration and variable refresh. Verify
sample identities, durations, attribution and coverage with stepped
clocks. Qualify actual frame budgets on each host's physical display.
For a stable fixed-rate span compare p99 frame time with that display's
period. Declare a target budget for variable refresh or leave the
comparison unmeasured. Report sample counts and missing evidence with
each result. An unmeasured budget cannot pass a gate.

### Refresh prediction

Physical NVIDIA scanout requires the [patched NVIDIA driver](../desktop/compositor/compositor-hardware-qualification.md#display-driver-admission).
The pre-enforcement build remains the comparison baseline. Keep driver
selection at the Linux display boundary. Every admitted display supplies the same
timing semantics to the scheduler.

Give each output binding one authority for refresh phase on its display
thread. A completed submission settles ownership exactly once. A
timestamp estimates when the image appeared. A refresh observation
can predict when the next one will appear. Each has different evidence.
On NVIDIA the display thread publishes settled primary phase to desktop
scheduling. Cursor and primary receipts advance commit order alone.
Client feedback still needs the same projection across process boundaries.

The [presentation contract](../architecture/nucleus-runtime-architecture.md#rendering-and-presentation)
separates flip order from retrace count and hardware completion from
hardware timestamps. The scheduler takes NVIDIA phase from matched images and
can use a newer [one-shot sequence estimate](../architecture/nucleus-runtime-architecture.md#presentation-clocks)
on fixed-refresh NVIDIA outputs. The estimate expires and supplies no
presentation or count evidence.

Steps 1–4 established the completion boundary, tracing and
[physical comparison](native-render-qualification.md#physical-refresh-comparison).
Step 5 enforces admission. Steps 6 and 7 have partial evidence.
The [research baseline](native-render-qualification.md#nvidia-display-baseline)
supports ordered visibility feedback on the measured fixed primary,
including uncovered direct scanout. It also establishes why cursor
receipts and elapsed idle periods cannot supply retrace identity.

Implement Steps 6–10 with the [NVIDIA driver plan](../desktop/compositor/nvidia-display-driver-plan.md).
Candidate 4 supplies the fixed-primary path. Its [first scheduling comparison](native-render-qualification.md#candidate-4-fixed-primary-scheduling)
supports reserving one opportunity for a primary awaiting scanout on
the measured fixed grid. [Explicit timed commits](native-render-qualification.md#candidate-4-atomic-timestamp-requests)
passed the fixed-primary eligibility checks. [Concurrent cursor moves](native-render-qualification.md#candidate-4-wayland-deadlines-and-cursor-contention)
failed on Candidate 4. [Candidate 5](native-render-qualification.md#candidate-5-independent-cursor-motion)
showed the latest authorized cursor position one refresh ahead of the
timed primary on all eight transitions. Nucleus submits position-only
updates without advancing primary completion or claiming cursor visibility
from a store. Broader mode coverage and recovery remain required for final
qualification.

1. **Keep completion independent.** Match the commit cookie, generation
   and pending commit before using timing. Preserve atomic acceptance,
   render fence, raw event timestamp, monotonic receipt time, optional
   extended retrace count and commit kind. Keep the local flip ordinal
   for ordering. A missing, repeated or regressing timing sample cannot
   undo a valid commit, hold its buffers, discard shown content or
   acknowledge another submission. When the timestamp fails validation,
   use receipt time as an explicitly approximate completion. Keep the
   existing release fences, lock acknowledgements and copy obligations.
2. **Establish the source per CRTC.** After binding or reactivation the
   display thread checks `DRM_IOCTL_CRTC_GET_SEQUENCE` on up to three
   completions. Stop on unsupported queries or advancing counts and
   times. Coherent samples establish that the query advances. Establish
   clock provenance and count continuity separately.
   Correlate by retrace number, accounting for wrap and skipped counts.
   A later query can describe a different refresh. Never assign its
   count to the intervening flip. Treat unsupported queries, stale
   startup samples and temporarily inactive outputs separately. If
   prediction needs a fresh reference beyond discovery, use a bounded
   one-shot sequence event.
   Keep idle outputs asleep. No polling, synthetic commits or driver
   name checks. Timestamp provenance remains independent of count support.
3. **Trace the existing decisions.** The [frame inspector](render-benchmarking.md#frame-inspector)
   joins each frame observation to its binding,
   commit and previously issued target. Record the source, counter
   validity, phase age, evidence for the anchor and reason for rejecting
   a sample.
   Distinguish a missing reference from a missed refresh. Check the
   joins with a stepped clock and verify that enabling diagnostics
   leaves targets and cursor arbitration unchanged.
4. **Measure before changing scheduling.** The
   [physical refresh comparison](native-render-qualification.md#physical-refresh-comparison)
   recorded stock settings and a single boot with DRM vblank enabled.
   Replay both captures as negative cases. Neither a module setting
   nor a nonzero counter establishes timestamp provenance.
5. **Require the patched NVIDIA driver.** Build the display modules
   outside the compositor. The driver maps raw hardware time to monotonic
   time and separates startup completion from retrace. The compositor
   enforces [display admission](../desktop/compositor/compositor-hardware-qualification.md#display-driver-admission)
   on join and resume. Check conversion, startup, recovery and the
   receiving desktop's color on hardware. Preserve the stale plane
   table fix through each handoff. Verify refusal
   on stock, including with vblank enabled.
   Establish a physical baseline on the patched driver with the existing
   scheduling decisions before changing any deadlines.
6. **Identify the image that latched.** Follow the
   [hardware evidence checks](../desktop/compositor/compositor-hardware-qualification.md#hardware-presentation-evidence).
   Bind each changed layer to its submission before programming the
   display. Report a common retrace only when the hardware evidence
   establishes it. Preserve completion without attribution for ambiguous
   events. Qualify composition, promotion, overlays and cursor interleaving.
7. **Recover phase on demand.** Establish which timestamps and counts
   survive idle using the [continuity and power checks](../desktop/compositor/compositor-hardware-qualification.md#retrace-continuity-and-idle-power).
   Require a fresh observation or an explicit
   break in continuity. Verify the first interaction after idle and the
   cost of maintaining that evidence. Compare the same workload before
   and after adoption. Keep unsupported paths outside prediction.
8. **Evaluate predictions without driving deadlines.** For fixed refresh,
   project from a validated retrace using the mode's rational period and
   whole elapsed periods. Track error against the prediction made before
   each observation. Check count deltas against elapsed time, bound
   residuals by the scheduling margin and expire the estimate when
   drift consumes that margin. Invalidate phase across a discontinuity.
   Only an independently established retrace can seed phase. A validated
   timestamp can anchor fixed refresh while the absolute count is unknown.
   Never infer a hardware count from elapsed time. Reacquire
   from the same retrace source. While acquiring phase, service eligible
   work promptly and pace continuous demand by the mode, respecting
   pending flips and requested
   presentation times. Never wait for confidence to show the first frame.
   Keep estimates labelled even when stable. Cursor-only completions
   supply phase only with independent retrace evidence. Variable refresh
   carries an earliest feasible time and minimum spacing, without a
   periodic grid. Reset on generation, mode, refresh policy, suspend or
   clock discontinuity. Preserve compatible render cost history separately.
   Replay the available traces and validate on fresh observations
   before changing a deadline. Compare against the existing scheduler
   at the same decision instant. Report how often each can predict,
   including the first frame after idle. Reject apparent gains from
   excluding difficult samples or deferring eligible work.
9. **Consume one prediction.** Publish an immutable snapshot with the
   binding generation, observation order, timing source, anchor, period,
   error bound and expiry. Replace the separate phase updates in
   `VblankPhase` and `PresentationClock`. Remove cursor timing heuristics
   and redundant discovery once the adapter supplies their evidence.
   Cursor arbitration and desktop scheduling project from the same
   snapshot. The desktop owns demand,
   cost and latch policy. Reject stale snapshots and leave issued targets
   immutable. The desktop now tracks primary activity independently of
   phase, learns from readiness without requiring visibility and charges
   misses only to matched fixed targets. Preserve that separation when
   replacing the remaining phase updates.
10. **Qualify timed presentation.** Test [hardware time thresholds](../desktop/compositor/compositor-hardware-qualification.md#timed-presentation)
    for content with an explicit earliest presentation time. Keep future
    work replaceable until submission. Adopt hardware enforcement only
    where it preserves input freshness and reduces measured wakeups,
    pacing error or missed eligible slots. Record unsupported cases and
    their limiting evidence. Continue to target the earliest feasible
    refresh for unconstrained interaction.
11. **Publish only supported claims.** Preserve the best presentation
    estimate through [Wayland feedback](../../bindings/wayland/Protocols/wayland-protocols/stable/presentation-time/presentation-time.xml).
    Send zero refresh and clear rate flags when the timestamp cannot
    predict the next refresh usefully, including for legacy clients.
    Keep direct-scanout, completion, hardware clock and per-surface VRR
    evidence independent. Check `PresentationGrid` with unknown refresh,
    re-acquisition, output migration and third-party compositors. An
    unknown phase must allow progress without fabricating missed slots.
    Separate input-to-completion estimates from measured presentation
    latency throughout diagnostics.
12. **Close the application feedback loop.** Exercise the
    [window timing contract](#window-frame-timing) with animation, a
    GPU producer and an ordinary Wayland client. Follow input sequence,
    opportunity, scene revision, surface commit, output submission and
    observed presentation through the frame inspector. Account for
    replacement, reuse across outputs, discard and missing feedback.
    Verify that a slow client leaves the pointer and other clients live.
    Keep SDK reporting in desktop foundations Phase 3.
13. **Qualify the resulting scheduler.** Compare both schedulers on
    the same qualified driver, mode and workload. Preserve the bounded-work
    gate and compare latency, readiness and idle power. Keep driver effects
    separate from scheduling effects. Report first interaction after idle
    and sustained motion separately, including tail latency under CPU and
    GPU contention. Reject gains paid for by extra queued frames, stale
    input or recurrent idle work.

Replay the recorded early intervals with a stepped clock, plus stable
fractional modes, skipped refreshes, cursor interleaving, duplicate
timestamps, counter wrap, two displays, VRR changes and stale generations.
Check ownership and prediction independently. Compare predictions in
traces before using them to schedule. On a physical output compare
against independent retrace events where available and a synchronized
optical observation for visible timing. Include wake from idle, sustained
updates, direct scanout and composition. Report prediction coverage,
error, missed slots with a known reference and unknown samples separately.
Do not score predictions against their own extrapolations.

#### Image observation contract

Keep three decisions independent. Ordinary KMS completion opens the
commit slot. A driver observation identifies the image and the first
active scan it reached. The last reader and the applicable fences
determine when storage can be reused.

**Step 6 in progress.** The [driver](https://github.com/nucleus-os/open-gpu-kernel-modules/commit/480c4a8)
and the compositor exchange a separate, optional image result. The first
revision restricts projections to the measured progressive 4K 120 Hz
timing with one primary and fixed refresh. It carries raw GPU timers and
a conditional clock error, without a continuity epoch or physical count.
One DRM reader dispatches all three record types. The compositor uses
qualified projections for ordered composed and uncovered direct feedback and exposes
dispatch timing to the [frame inspector](render-benchmarking.md#frame-inspector).
Complete the following contract before using the evidence for scheduling.

**Request.** Advertise the supported observation revision on the CRTC.
Request a result with a transient CRTC property on an atomic commit
that requests a flip event. Clear the request when duplicating state.
Test-only validates without arming. Before swapping state, reserve one
private DRM event and bounded tracking storage per requested CRTC on
the submitting file. Copy the ordinary flip event's 64-bit user data
before transferring that event to the completion queue. Reject before
the swap if reservation fails, unwinding every reservation on rejection.
After acceptance resolve each request once, including an explicit
failure if modeset application fails. Cancel safely on file teardown.
Leave ordinary events and out-fences unchanged for every client.

Keep event ownership in nvidia-drm. Reserve before
`drm_atomic_helper_swap_state`, while the flip event still belongs to
the new CRTC state. In `nv_drm_atomic_apply_modeset_config`, associate
the reservation with a driver-issued key per apply and head. Pass only
that key and layer metadata through `nucleus_images` to `nvNucleusBind`.
Return observations from `nvNucleusRaster` through deferred work keyed to
the reservation. A late callback after cancellation must find no owner.
This path must work with tracing disabled and with identical user cookies
on different files.

**Attribution.** Bind the file, cookie and CRTC to the NVKMS apply ID,
head and changed content layers before programming. Track each layer's
slot through reuse. Publish only accepted bindings. Distinguish fresh
BEGUN evidence from a previous FINISHED value in the same slot.
Corroborate with FINISHED when available. The last image before idle
must resolve without another submission. Require a unique raster match
within the calibrated clock and mode error bounds for every changed
content layer on the same retrace. Exclude unchanged layers and track
cursor updates separately. Report partial evidence or ambiguity when
layers disagree, readiness slips, or the mode lacks qualification.
Never shift a completion timestamp by a fixed refresh interval.

**Result.** Define a length-checked, fixed-width event for independently
deployed driver and compositor builds. Carry cookie, CRTC, changed and
observed layer masks, status and reason, continuity epoch and a retrace
identifier local to that epoch. Mark validity separately for the retrace
identity, monotonic first-active timestamp with uncertainty, and physical
sequence. Neither a local ordinal nor elapsed periods establish a hardware
count. Break continuity on modeset, suspend or clock discontinuity.
Bound observation work to outstanding demand and expire unresolved
requests explicitly. Leave no idle poll or permanent vblank reference.

**Consumption.** Keep one bounded reader
for flip, sequence and observation records. Validate record boundaries
before dispatch. Preserve the output and generation from acceptance.
Join by file, cookie and CRTC, never by framebuffer or nearest time.
Keep immutable contribution and feedback IDs in a bounded table separate
from pending buffers. An early observation cannot advance visibility.
Completion proceeds even when the observation is late, including lock
and copy obligations under their existing visibility rules. A later
commit can complete while the preceding observation is unresolved.
Resolve feedback once in presentation order, expiring missing evidence
at a bounded deadline or retiring it on output removal. Missing timing
alone never discards shown content. Label any necessary receipt estimate
as approximate and exclude it from phase and hardware latency. Ignore
duplicates and late results after resolution. Compare observations in
traces before changing Wayland claims or scheduling.

### Scheduling and bounded work

**Costs and targets: done.** The
[output clock](../architecture/nucleus-runtime-architecture.md) starts each
frame at the latest safe time. It keeps costs per path, drops them with a
mode or binding and aims sustained overruns at a refresh they can make.
NVIDIA holds an ordinary atomic commit for 0.07 ms at the median and 0.15 ms
at the 99th percentile at 4K 120 Hz, already inside the measured cost. Keep
the longest-recent-cost estimate: replaying about 6,000 recorded frames,
every estimate that started later on average missed more refreshes. The
clock stays with the desktop, which owns the client cutoff it sets.

**Bounded work: done.** An output composes or awaits the flip of one frame at
a time, and changes that arrive meanwhile become its next one, so no frame
queues behind another. Frames that outlast a refresh show at a stable divisor
on a fixed display and when ready on a variable one.

**Gate passed.** [Clock tests](../../desktop/compositor/Tests/CompositorServerTests/PresentationClockTests.swift)
cover misses, bursts, mode and binding changes and suspension.
[Output tests](../../desktop/compositor/Tests/RenderServerRuntimeTests/OutputClockTests.swift)
cover fixed and variable refresh and two rates, and hold one output at 40 ms
a frame under constant change: it presents every third refresh without a
miss, its neighbor misses nothing, and one frame shows everything once the
load ends. The session tests cover a stopped renderer, a held image, resizing
and device loss.

## Phase 13 — Sample input near submission

Delivers item 6 of the invariant for continuous interaction.

Decided: every interaction samples input when its frame is prepared, and
nothing samples it again later. Each kind already has its newest input
there, by the owner that receives it:

- **Window drags and resizes** belong to the compositor's desktop, which
  reads input and asks for each frame at the latest safe time. In a trace of
  6,461 frames on the physical 4K 120 Hz display, the renderer began
  preparing 0.07 ms after the request at the median and 0.15 ms at the 99th
  percentile. That gap is all a second sample could win. It would cost a
  path for coverage, damage, capture and hit testing beside the one that
  handles every other change.
- **Scrolls** reach the renderer through [tracking sessions](../frameworks/ui/scrolling-architecture.md#tracking-sessions),
  which it samples as it prepares the frame.
- **Sliders and other controls** stay with the UI, as on Apple's platforms.
  Their action is application code, so a knob that moved without it would
  show a value the application does not have.
- **The pointer** is the exception, on its own plane: a commit carries the
  newest authorized position.

**Gate passed.** Session tests drag the window of a stopped application out
and part of the way back with its picture unchanged, and scroll a list whose
application is stopped. No path was added, so none was removed.

Reopen it if a trace shows preparation starting later than a tenth of a
refresh after the request, as many busy displays on one GPU could cause.

The [combined lifecycle checks](../desktop/desktop-handoff-qualification.md#combined-lifecycle)
qualify the combined policy under failure.

## Retained composition

An unchanged group can contribute to a changing pixel without drawing
the group again. Preserve immutable publications, independent display
targets, the [three histories](#three-histories), one submission owner per
device and explicit retirement. At each step compare with a full redraw
that bypasses the optimization. Preserve capture, lock isolation and
client release even for a source that contributes no pixels.

The [closing workload](native-render-qualification.md#closing-snapshot-command-replay)
reopens composition planning. Its last frame is a useful control for the
cost of the desktop. Compare first response after idle separately from
sustained animation. Keep the same display, scene, color contract and
destination. Use the [recording contract](render-benchmarking.md#recording-contract).
Judge the result by untraced presentations. Attribute a change with separate
captures. Preserve the identity of the work across the two paths within
each run. Compare distributions across runs, never individual frame IDs.

1. **Surface roles.** Output backgrounds share the screen's edges. Panels
   keep their style. The presenter checks the rendered frame before
   declaring coverage and the scene checks clip and opacity. Protocol,
   layout and scale tests cover these boundaries. All six physical closes
   ended in covered scanout. Preserve this case in subsequent comparisons.
2. **Account for drawing.** Each primary carries its binding, submission,
   path and clock verdict to the output watch without a profiler. The
   [inspector](render-benchmarking.md#frame-inspector) joins these identities
   to initialization, draw area, partial occlusion, sampled resources
   and intermediate bytes. Pass queries and sampling are opt-in.
   The clock tests cover late image delivery and invalidated targets.
   Keep those decisions in the clock as execution changes.
3. **Plan coverage.** Each planned draw carries its operation, clip
   and in-place paint decision. Resource resolution, encoding, validation
   and optional coverage accounting consume the same ordered draws.
   The reverse walk retains tighter clips for partially
   covered draws, restores backdrop samples and permits a solid first
   draw to initialize the repair. A single rectangular hole can produce
   four pieces. More fragmented draws keep the repair. All 60 frames
   of the [resident drag](render-benchmarking.md#resident-window-drag)
   omitted 47.8% of the retained draws' rectangular area. The rounded
   window matched drawing every operation over a clear on Vulkan. Keep
   the randomized repair, transform, blur and reused destination checks.
   Compare the cost of additional clips with drawing through before
   changing the bound, including many small windows.
4. **Retain group results.** The prepared plan identifies a stationary
   stack beneath a changing foreground. At encoding the device supplies
   its valid region. One description of missing draws, writes, reads and
   foreground drives execution and optional recording. The first
   [group image](../../backends/skia/Sources/Renderer/render/RetainedGroup.swift)
   stops before backdrop reads and paint commands. A lone wallpaper
   already has a texture. The planner checks fragmented validity and
   blur order. Vulkan pixel comparisons against full replay cover
   movement, reversal, client replacement, repeated clients, lock changes
   and rejection with and without final conversion. Simulated pending
   acquires force sampling for 60 frames, then the next two frames
   rebuild and reuse the evicted group.
   Verify recovery under allocation pressure. Compare replay with
   reuse on the physical display, including first use and the cost of
   a second target. Preserve contributing content across reuse. Bind
   the immutable plan to a device submission at encoding and to a
   display submission only at acceptance.
5. **Choose the encoder.** The [inspector](render-benchmarking.md#frame-inspector)
   links typed composition and completion reports by context and serial.
   Vulkan labels and timestamp queries share the recording's actual pass
   identity. Equal-size passes kept distinct identities through slot
   reuse. A synthetic trace preserved all four flows under the kernel's
   process identity and excluded duplicate and gapped pass sets.
   [RenderDoc replay](native-render-qualification.md#renderdoc-captures)
   verified labels and extents across 163 passes of the backdrop and
   departure fixtures. A planned pass may split or merge during encoding.
   The encoder now binds the retained group, composition, pointer blend
   and display target by Vulkan image view. A 20-submission test swapped
   roles on equal-sized targets. A synthetic trace kept ambiguous and
   missing bindings unattributed. Replaying the six departure captures
   identified twelve composition passes and six display passes. The
   eighteen scratch passes stayed unclassified. Replaying the retained
   stack confirmed the extra write only on rebuild and equal pixels on
   reuse. The [paired encoder fixture](native-render-qualification.md#composition-encoders)
   records the same prepared draws into shared Vulkan allocations. Batching
   reduced draw calls for overlap and repair. Continuing a native pass in
   Graphite for blur or output conversion added a queue submission. The
   handoff needs no host wait. Keep this encoder in tests.

   Resolve submission ownership before putting a second encoder on the
   display. Keep complex painting with Graphite. Compare a complete native
   output path against the single Graphite submission, including the
   cost of sharing producer images, synchronization, cold pipelines and
   scratch. Keep plan, acquisitions, output history, color and retirement
   equivalent. Adopt a replacement only for a repeatable
   end-to-end gain with equivalent pixels and lifetimes. Remove the
   losing implementation from production.
6. **Qualify execution deadlines.** Separate queue delay, GPU execution
   and completion delivery using calibrated endpoints with uncertainty.
   Leave gaps unresolved when the device cannot supply those endpoints.
   Follow the exported rendering fence
   through the [driver plan](../desktop/compositor/nvidia-display-driver-plan.md).
   Verify that its owner receives a useful deadline before evaluating
   a driver response. Distinguish queueing from notification delay and
   measure acceptance against the last usable hardware latch. Keep clock
   policy in the driver and target selection in Nucleus.
7. **Assign planes.** Compare the graph's visible contributors against
   [verified plane capabilities](#choose-and-commit-planes). Require
   equivalent sampling, blending, color, capture, cursor and atomic
   retirement. Revisit windowed promotion only with new hardware evidence.
8. **Consolidate.** Qualify the selected graph across independent displays,
   idle, contention, renderer loss, capture and lock. Keep an independent
   pixel oracle in tests and one production owner for each decision.
   Update the earlier phase decisions before host qualification.

## Phase 14 — Qualify every application host

Applications already draw through the compositor's renderer: moves, fades and
scrolls publish no drawing, simple drawings batch, complex ones keep a
texture or tiles, and a frame repaints its damage. This phase checks that
each host keeps the rules around that renderer. It judges correctness, and
adds no way of drawing.

On Linux, macOS, Windows and Android, with the shell and a Swift application:

1. **Repair.** A frame drawn into a reused image matches a whole redraw. A
   replaced or resized image, or one whose contents are unknown, is drawn
   whole.
2. **Lifetime.** Wayland buffers, Metal drawables, swapchain images and
   external textures are released once, after their last use. Each device has
   one submission authority.
3. **Recovery.** The window shows its newest content after a resize, a
   replaced surface or swapchain, a return from the background and a lost
   device.
4. **First frames.** The renderer's own pipelines compile before the frames
   that need them, by the
   [warm-up contract](../architecture/nucleus-runtime-architecture.md#gpu-pipelines).

Record which host's existing tests cover a rule and write only those missing.
NitroUI repeats them at [its own milestone](../platforms/android/android-render-stack-plan.md#deferred-nitroui-integration).

Three additions are left out. Each reopens for a real application that is
measurably slow for want of it:

- **Finer reuse of drawing**, as part of a view, a curve's geometry or a
  batch of glyphs. A changed view runs all its drawing code either way, and
  batches of our own would work around [Graphite](#phase-7--keep-graphite-as-the-encoder).
- **Parallel recording.** Each device keeps one recorder.
- **GPU views shown without composition.** They stay ordinary content of
  their window.

**Removes** any drawing code a host still has beside the shared renderer.

**Gate.** Every rule holds on every host by a named test, or is recorded as
open with the device it needs.

## Phase 15 — Close the plan

Move the rules that only this plan holds, for the graph, scheduling, encoding
and planes, into the runtime architecture, and open evidence into the
qualification documents. Check the Android, screen recording, direct scanout,
shell and compositor documents against them. Keep cross-module declarations
`package` unless a supported product consumes them, and C++ and Vulkan types
behind the GPU owner.

**Gate.** Tests and sanitizers confirm that the compositor's main loop
records, submits, waits for and tears down nothing on the GPU, no recorder is
shared, prepared work and frames in flight are bounded and every completion
names the revision it presented. Slow clients, a stalled UI, a saturated GPU
and displays of different rates end with the newest content shown and nothing
leaked. Then update every reference and delete this plan.
