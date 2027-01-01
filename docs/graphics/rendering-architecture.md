# Rendering architecture

## Invariant

Every pixel comes from an authorized revision. A change costs the work
needed to show its effect, including what it reveals and what samples it.
Each output shows the newest eligible result it can finish. An unchanged
desktop sleeps.

The [runtime architecture](../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation)
describes the implementation. The [desktop vision](../strategy/bitmeadow-desktop-vision.md)
defines the experience, including motion while application code stalls,
the first input after idle, accessibility, capture and recovery.

## One renderer in each process

```text
Application or shell                            Desktop
input → UI → retained layers                    input → authorized surface tree
           ↓                                               ↓
  scene compiler → frame planner                 scene compiler → frame planner
           ↓                                               ↓
  device execution → window buffer → commit → imported content → device execution
                                                           ↓
                                              display owner → scanout
```

Both columns use the same compiler, planner, execution contracts and
instrumentation. Each owns its own revisions, queues, memory and policy.
A client publishes buffers and protocol state. The compositor sees no
application display lists. A revision can contribute to several windows,
displays, captures or refreshes. One output can combine many clients.

| Boundary | Owns | Input to the next owner |
| --- | --- | --- |
| UI or desktop scene authority | Input grants, policy, layout, synchronized transactions, security | Immutable revision, changed roots and causal identities |
| Shared scene compiler | Stable identities, local transforms, bounds, paint and effect dependencies | Persistent scene, reconstructible from a complete revision |
| Shared preparation | Sample time, appearances, visibility, repair, reuse, plane candidates, capture and effect reads | Immutable plan with logical resource versions |
| Shared execution orchestration | Admission, realization, offer state, cancellation, accounting and retirement rules | Ordered work with explicit uses for one device generation |
| Device implementation | Allocations, imports, barriers, encoding, queue and completion primitives | Submitted images, fences, use records and completion evidence |
| Presentation adapter | Surface generation, host credit, acquire and present, feedback | Outcomes for the precise work accepted |

Keep portable orchestration under `frameworks/rendering`. RenderModel
owns the retained model and the device-free decisions planned from it.
They compile as one module, so the compiler
[specializes planning](../collider/collider-build-qualification.md#model-and-planning-in-one-module)
over the model's generic tables. FrameExecution owns admission, output
history, retained groups, image storage and completion accounting,
generic over the images a device makes. Neither names a backend's
handles. Keep painting, shaping, rasterization and their bridges in Skia.
Vulkan and Metal own native encoders. The host assembles a supported
combination under the [backend rules](../architecture/bitmeadow-runtime-architecture.md#platform-and-backend-independence).
Keep Swift package access, generated interfaces and the SDK dependency
boundary. Shared code contains no compositor implementation, protocol,
kernel, vendor or backend handles. Each process gets its own device owner
per GPU and independent budgets. A shared implementation grants no
cross-process resource authority.

Keep the neutral renderer independent of the public GPU facade. Place
the concrete Graphite-to-device image exchange at backend assembly.
Neither a general GPU client nor the compiler needs a desktop dependency.
Keep third-party licensing and the compositor and shell's GPL boundary
intact when deriving reusable implementations from experiments.

## Scene and execution graph

Keep one immutable view of the published tree and update its paint
dependencies by revision. The walk borrows each stable node, applies
placement to its model properties and reads the frame's damage and
content binding separately. Resolve geometry and clips on the path to
the target, once the parent bounds and pixel grid are known. At the host
opportunity sample eligible input, animations and scroll offsets once per
target. Keep a moving subtree's drawing local. Preserve the last usable
content of a late client. Sample only motion the scene authorized, using
the [scrolling rules](../frameworks/ui/scrolling-architecture.md). Controls
whose value requires application code stay with their UI. The display can
move an authorized hardware pointer independently.

Start at the required roots, including display, copies, capture and
offscreen consumers. Walk backwards through paint, ordered composition,
effect inputs, output conversion and plane uses. A draw visible twice has
two placements and can have one producer. A fully covered source can
still supply a filter, a capture or a release obligation. Only proven
opaque coverage ends a read. Plan clipped pieces and their original
source mappings once. Batch compatible neighbors without crossing a
dependency, changing blend order or flattening isolation.

Each node declares ordered input versions and sample footprints, writes,
precision, coordinate space, initialization, security domain, dependencies
and last use. Validate every read and root. Bind a late destination and
resident resources against the prepared generations. Realization can
remove valid work or materialize declared misses. It cannot consult live
scene state. Reject stale work before commitment and retain damage.
Preserve distinct histories for each of these questions.

| History | Advance on | Invalidate on |
| --- | --- | --- |
| Scene and contribution | Acknowledgment of a specific revision by that consumer | Discontinuity in the consumer's history |
| Cached content | A valid producer with an ordered dependency to its reader | Changed inputs, eviction, failed production or incompatible generation |
| Destination repair | Known writes to that specific acquired image | Lost contents, format, extent or generation change |
| Presentation | Evidence for the accepted offer and its contributors | Output discontinuity or missing attribution leaves visibility unknown |

Reuse paint, tiles, groups, masks and filtered results by content and
valid region. Budget persistent and transient bytes separately, including
peak overlap, pending writers and retired allocations still in flight.
Evict reconstructible results before admitting speculative work. Never
overwrite a live reader. A miss rebuilds from the revision. If required
storage cannot be secured, refuse the frame safely and keep demand.
Never expose another security domain's pixels through caches, copies,
filter halos or recycled storage.

During [Metal resize](../frameworks/ui/native-layout-qualification.md#reusing-metal-memory-during-resize),
reuse the allocation independently of the image. Each replacement has
the exact requested extent and format and starts without valid contents.
Charge the full private heap, including spare capacity. The previous
submission must finish and Metal must release the old texture before
the heap can back another. Keep one evictable spare per composer and
release it on a stable frame, discard, pressure or output removal.
Use the ordinary texture path if the extra capacity does not fit.
The submission slot still registers and retains the actual textures.

### Animation samples and output demand

The publisher owns the model and animation lifecycle. Each target samples
an immutable revision with its own time and eligible input. Keep the
source, revision and sampled values distinct. Two samples of one revision
can differ, even at the same time. Retain enough information to remove a
previous sample's effects as well as apply the next one's. Dropping all
compiled state must yield the same result on reconstruction.

Use the scene's ordered dependencies for sampling, visibility, damage and
output demand. Before preparing a frame, bound what a change can affect,
including revealed content, moving ancestors and reads beyond a visible
edge. An output can sleep while its contribution is provably unchanged
and no independent work is due. Wake it in time for the next possible
change. If the bounds or timing are uncertain, include the output.

An acknowledgment records which revision a binding accepted or proved
unchanged against its own history. With at least one output, the publisher
can retire change records once all current bindings have caught up.
Acknowledgment alone cannot establish scanout, permit storage reuse
or settle client presentation feedback.

### Per-output frame plans

[Composition history](../../frameworks/rendering/Sources/FrameExecution/CompositionStore.swift)
keeps the last accepted drawing for each output. A submission becomes
history on acceptance. A frame proved unchanged can advance it in place.
Refusal never promotes the proposed version. Losing image contents
forces full repair even when the drawing order can be reused.

For an application tree with one placement per layer and no occluded draws,
[the planner](../../frameworks/rendering/Sources/RenderModel/Planning/RetainedPlan.swift)
indexes appearances in traversal order. Match publisher, revision or
direct predecessor, topology, output transform, entry roots and lock
generation. Recompute affected branches through their actual ancestors,
including both animation samples and the output's pending damage. Keep
original order numbers when propagating damage through material reads.
When an output takes a newer publication before drawing the previous
one, the compiler can supply their combined changes. Keep a single set
from the last compiled revision, only while the publications are
contiguous and topology is unchanged. Only that exact predecessor may
use the set. Each output still accounts for its own outstanding damage.
The same walk rebuilds the plan for an uncertain match, a change to
occlusion or a filter, remote content, capture roots or session lock.

Within one retained order, use the appearance's position for drawings,
geometry edits and paint replacements. Sealing releases the full walk's
drawing dictionary. A drawing page holds sixteen adjacent positions,
including empty slots for clipped layers. An operation entirely outside
the output depends only on its placement and the target. Keep its place
even when culling all its commands. An operation hidden by another
layer's opaque pixels depends on that layer too. If coverage removed
such an operation, decline retention for this output.

A patch derives each drawing from its command range in the new walk
and writes it at the retained position. A previous plan keeps its own
pages. Compare positions only across an exact predecessor. Across
unrelated plans match appearances by layer ID and occurrence.

[Command pages](../../frameworks/rendering/Sources/RenderModel/Planning/PlanOperations.swift)
group sixteen appearances per leaf. Retained texture commands name their
layer. Each plan shares the publication's immutable binding index and
resolves a painting when a command reaches the repair or an explicit
resource query needs it. An earlier plan still resolves its own names.

For a full paint replacement on the direct successor, reuse the existing
content footprint and order. The drawing key combines the composition
with the current painting. No command page or drawing record needs an
edit. A moving ancestor still lowers its subtree, including any replaced
paintings. A sampled layer, a skipped base or a local damage mapping on
either side takes the normal walk. A clipped layer keeps its position
even when it emits no commands. The branch counts locate current commands
without rewriting later pages. A non-opaque painting above the last
opaque draw can enter or leave the clip or output. Lower the current
binding on reentry, including changes made while outside. Damage its
new or old area and move the affected filter indices. Rebuild if a
window-relative filter boundary or occlusion would need a new decision.

Each retained layer occurs once and draws at most one painting. The
[compiler](../../frameworks/rendering/Sources/RenderModel/Planning/CompiledScene.swift)
keeps the scene's use count beside each immutable registration. Count
placements even for a missing registration. The scene table can supply
an output only when all registrations are present and the registry
matches. Locked and uncertain scenes resolve their own ordered requests.

If every painted layer draws, borrow the scene table directly. For a
partial output start by counting the smaller side, visible or omitted
placements. Exclusions are valid only if they account for every missing
painted layer in the scene. An unvisited root can break that proof.
Fall back to visible counts immediately if it fails. A handle remains
available while even one of its uses is visible. Apply this rule to
individual lookups and enumeration of dynamic inputs in the
[frame's view](../../frameworks/rendering/Sources/RenderModel/FramePaints.swift).

Read the old and new paint handles from the two revisions' bindings.
The retained content area determines whether each use drew. Include
geometry changes to empty slots. Avoid switching sides around half
visibility by waiting for a twofold difference. A restricted walk
already counting visible uses stays with them until full visibility or
a new walk. Drop the output counts on return to full visibility.

A damage region over budget tries joining repeated horizontal and vertical
spans as well as neighbors in sweep order. Keep the smallest cover that
fits after resolving overlaps. Only damage may grow this way. Input and
opacity coverage stay exact.

A partial repair can skip a page only when it contains no filter and
misses both the needed pixels and pending reads. Within a filter-free
leaf of 4 to 32 commands, project each command's outward pixel bounds
onto 64 bands per axis. Each band holds a bit per command. For each
repair rectangle or pending read, intersect the two axes' masks and
combine the results across rectangles. Walk the selected commands in
reverse order and test each against the exact pixels still needed.
Opaque coverage can shrink that set. Only a filter can add a new read,
so leaves with filters always use the ordinary walk. Full repairs and
leaves without masks also use that walk.

The reverse walk selects a command's immutable leaf, slot and current
paint handle once. Carry that location through the repair pieces so
dependency discovery and draw construction need no further tree walk.
The forward walk reuses the same description for direct drawing, image
dependencies and glyph eligibility. It combines the extents of repeated
uses. When the composition consists of one draw with no imports or
images, its ordered painting requests already identify every texture
read by that pass. The [graph](../../frameworks/rendering/Sources/RenderModel/Planning/FrameGraph.swift)
uses those requests directly. For other compositions determine the
reads of each pass from its own pieces so the last reader stays exact.
Flat command streams already address bound commands directly.

Every piece of a sampled painting carries the index of the merged
request within that composition. Resolution writes one layout per
request in order, leaving an empty slot for missing ink. A retained
stack and its foreground have independent orders. External images
remain keyed by their source. A glyph run goes straight from that
layout to its clipped instances, keeping the same placement across
all repair rectangles. It blends over the background and cannot
replace a clear. Resource leases still follow submission and retirement.

Geometry edits rebuild the affected masks. Painting replacements share
them with older frames. A version token identifies the immediate
predecessor without retaining earlier versions.
The optional index admits up to 32 MiB of estimated record payload per
plan, including damage histories, paint membership and a 512-byte mask allowance per leaf.
This excludes allocation overhead and spare capacity. Larger plans keep
ordinary damage history.

Each [registration](../../frameworks/rendering/Sources/RenderModel/RenderPaintContent.swift)
owns one immutable description, including image and effect dependencies
and the identity of a plain text layout. A [snapshot](../../frameworks/rendering/Sources/RenderModel/SnapshotStorage.swift)
owns a counted edge for every dependency. A detached leaf may reuse a
live edge's destination after matching the exact paint handle. It owns
its own edge and never retains the old page. Release returned lists
in batches within the owner's edge budget.

While tracking image dependencies, freeze one contiguous sequence of
changes per publication with bindings. Each changed ID appears once.
Paint replacements carry the previous handle from the first isolated
write, the final binding and its pinned registration. A general write
cancels the proof. The tree remains authoritative. Only the exact base
can use a previous handle, with matching source and registry and no
animation sample edits on either side. A complete initial publication
can supply registrations without a predecessor. Charge the sequence to
its revision and return it with the root. A description alone cannot
keep a registry entry live.
The [compiler](../../frameworks/rendering/Sources/RenderModel/Planning/CompiledScene.swift)
counts active uses. It consults the registry for names missing from the
matching delta, as after a skipped publication. Only images can change
their source under the same name, so only they need a reverse index of
layers. Image residency, effect sources and extended colors still require
frame-time decisions. Output history holds names, never a scene lease,
paint commands or a device resource.

## Painting and composition

Skia shapes text and supplies glyph ink. Graphite paints paths, complex
graphics, application shaders and text that needs a recorded surface.
A native composition encoder samples the resulting textures alongside imported
images and retained groups. It draws ordinary fills, edges, shadows,
materials, transformed layers, pointer blends and the final output
conversion. Keep simple geometry in composition when that avoids
rasterizing an intermediate. A GPU view supplies a synchronized image
under the [producer contract](gpu-view-plan.md). Its queue and device can
be independent of the window renderer.

An operation drawn in place has commands and may have no backing image.
Preserve that distinction through execution. When emitting pieces, record
each visible direct operation's layer once, even when several cuts show
it. Two layers sharing a painting still retire their previous textures
independently on the current output. Resolution consumes this list and
the paint requests without walking the draw passes again.
When a run needs a paint surface, declare its inputs, extent,
isolation, validity and consumers in the graph before allocating it.
Combining commands must preserve device-space sampling, group opacity,
color precision and every intervening destination read.

The device may join logical passes or reuse storage across versions when
all readers still see the version they need. Preserve contents throughout
the attachment area wherever the first use needs them. A bounding box
around disjoint repairs proves no coverage in the gaps. Keep an image
through its last use, including a copy, presentation or external release.

The device owner connects passes into one ordered submission wherever the
API permits. Target one composition submission including effects and
conversion, zero for eligible direct presentation. When painting is
needed, record it before its first read. Keep an unavoidable producer
submission explicit with GPU ordering, cost and one retirement authority.
Never bounce a composed image back to Graphite for an effect or require a
CPU fence wait to join encoders. If a paint operation depends on the
destination, represent the read in the graph and implement its composition
semantics before moving that path. Render pass count, queue submission
count and frames in flight are independent.

### Glyph composition

Metal and Vulkan share one [atlas policy](../../frameworks/rendering/Sources/FrameExecution/GlyphAtlas.swift).
Consider a standard-range, opaque foreground on a single plain text command
at any finite positive display scale. Every visible use must allow the same
pixel-for-pixel mapping. A crop in source coordinates, transformed sampling,
a rounded mask, vibrancy or a fade keeps the isolated painting. Ordinary
damage clips can cut through a glyph. Other painters can decline the run.
Keep scale in both placement and ink identity even when two scales give
the same pixel extent. A processor atlas requires a label that would also
fit on a [shared paint page](../../frameworks/rendering/Sources/FrameExecution/PaintPages.swift).
Larger Metal cells keep Graphite rasterization, even when the ink
alone would fit a processor page. Include that decision in the image
key so that a size change across the boundary cannot reuse pixels
from the other rasterizer.

An [eligible label](../frameworks/ui/bitmeadow-ui-api-contract.md#layout-scrolling-and-collection-identity)
registers its single text command with an anchor. Its registered
dimensions cover the ink independently of the cell. Produce the same
pixel extent at output scale for every use. The anchor gives the ink's
origin across the cell: a share of the width the layer was given, in
whole points, plus an offset. A paint quad carries that width, since the
whole pixels of its destination round it away. Move the ink by whole
pixels from the unclipped cell origin and intersect it with the visible
cell and ancestor clips. An isolated texture uses this same mapping. If
any visible cell needs the recording rasterizer, use it for the shared
request. A text command that snaps starts on the nearest whole pixel, so
a line that its view places itself shows the pixels its anchored ink
shows. A plain label at the origin constructs one command directly.
When an anchored label moves and its lines change together, publication
can send both placement and paint replacement in the same transaction.
Implicit actions and general property changes still need a snapshot.

The paragraph keeps one plain [appearance](../../frameworks/ui/Sources/NucleusUI/ViewPaintCache.swift)
for its last color, anchor and reflow limits. The view, traversal and
publisher share its immutable recording and registration dimensions by
reference. Both the paint-only change and the complete snapshot capture
that reference before the sink can edit the view again. The publisher
alone owns the binding. Two publishers can register the same appearance
independently. Compare the whole recording for display changes even
when two labels can share registered ink. A general drawing binds at
the current view size and can stretch when that size changes.

When the lines change, rebreak the same shaped runs on the UI thread
if the text, style, backend and font generation still match. Head and
middle truncation change the runs and must shape again. Each layout
has its own canonical width and source ranges. Restore that width before
querying its lines or hit testing. Measurements outside the UI thread
take line metrics directly without publishing handles or recording ink.

For a bounded paragraph, lay out at the requested width directly.
Only an unbounded request needs a pass to find its intrinsic width.
Compare a width probe to the saved lines in place, stopping at the
first difference. A probe can leave the paragraph at the width needed
for reflow. The [native result](../../backends/skia/Sources/TextBackendNative/include/nucleus/text/TextLayoutBuilder.hpp)
returns the bounds and identity of the ink actually registered. It
includes single-line metrics by value. For longer paragraphs Swift
allocates the exact count and asks for all lines in one borrow.

The Swift layout and any painting that references it share one
`TextLayoutStorage`. Its last release returns the native handle to the
creating backend on the UI actor. A stale layout needs fresh storage
when registered again. A render borrow holds its immutable ink through
the callback, even if the registry removes the handle in the meantime.

The [text registry](../../backends/skia/Sources/TextBackendNative/TextRegistry.cpp)
captures one immutable sequence of positioned glyphs for a common paint.
An ellipsis, fallback font or new line can add runs. Keep a picture for
clipping within the paragraph, decorations, multiple paints and other
canvas operations. Neither path lends mutable paragraph state to rendering.
For short truncated sequences a thread-local table of 64 weak references
can find identical ink. Compare every glyph, position, font and paint.
An anchored label can share a registration across different source strings
only for equal ink in the same generation, command, extent and anchor.
Each view still owns its width decisions, semantics and hit testing.

The [producer](../../backends/skia/Sources/Renderer/render/PaintProducer.swift)
borrows the glyph sequence synchronously and copies positions and fonts
for up to 64 glyphs across all runs. Unsupported runs disqualify the
whole sequence. Placement follows the original shaped positions.
Each page keeps placements for up to 4,096 combinations of immutable
paint, layout, scale and pixel extent. It retains neither text nor fonts.
The [composition](../../frameworks/rendering/Sources/RenderModel/Planning/FrameComposition.swift)
uses the same lookup to select direct drawing, list image dependencies
and identify a single plain text command. For ordinary stretched paintings
where visible uses have different
pixel extents, each must fit the same logical bounds at output scale.
Snapping can give two adjacent sizes per axis. Keep the larger extent on
each axis and clip the run at each smaller destination without stretching
the ink. A use that requires resampling or disallows glyphs isolates the
whole request.
For an eligible request, [resolution](../../frameworks/rendering/Sources/FrameExecution/ContentPainter.swift)
can use the cached placements and record a read of their page without
opening the painting again. A miss prepares one painting, checks the
color range and exact mapping, and uses that same painting if the
atlas declines it.

Ink depends on typeface, font size and raster settings, glyph, scale,
subpixel position and foreground. The [Skia bridge](../../backends/skia/Sources/SkiaGraphiteBridge/Drawing.cpp)
rounds horizontal device positions to the nearest quarter pixel for
subpixel masks and to whole pixels otherwise. Derive the slot bounds
and cache phase from the same rounded coordinate. Rounding across a
pixel boundary moves the slot with it. Keep the exact vertical phase
and draw using the original shaped positions. Recheck the
[scale comparisons](../frameworks/ui/native-layout-qualification.md#glyph-identity-across-display-scales)
when changing raster settings or Skia's mask rounding.
Store premultiplied color so a hit preserves the painter's
edge coverage. On first use, a CPU raster gives conservative ink spans
per row. Join overlapping spans into one slot in paint order. The key
includes each member and its offset within the group. This lets adjacent
digits reuse a slot even across strings, while marks that touch a base
blend against transparent pixels before the result meets the background.

When replaying a plain paragraph with a foreground override, submit its
recorded glyph positions with the current paint. Replaying a cached
text blob across different colors can change edge coverage on Vulkan.

Each renderer admits up to three 1,024 × 1,024 pages on demand, each
with 4 MiB of pixels and at most 8,192 ink descriptions. All compete
for the ordinary image budget. Metal fills unused space through the shared texture's
processor mapping. Vulkan records missing ink through Graphite before
composition. Keep each run together through repair selection. Clip the
repair piece to the label, then intersect its local pixels with the ink
in paint order. Write each visible piece to a contiguous
[glyph stream](../../frameworks/rendering/Sources/FrameExecution/FrameDraws.swift).
Each 16-byte instance holds two signed 32-bit destination coordinates
and four unsigned 16-bit atlas values for source x, y, width and height.
Clipping advances both origins together. Metal and Vulkan read one texel
per pixel using the integer difference between origins. The atlas already
contains the premultiplied color. Join adjacent spans on the same page.
Within one scene draw, earlier ink can also move past solid fills and
untextured quads to join the next span on that page. Check the clipped
destination of every earlier glyph against every crossed rectangle.
Even a one-pixel intersection keeps the original order. Limit each search
to 96 earlier glyphs and eight quads in at most four batches. Move only
batch descriptors and join compatible solids exposed by the move. A hit
needs no paint target or producer submission for that label.

If a run fills a page partway through, place the entire run on the next
page. Batch by page in paint order. Fall back to ordinary painting when
no page can take the run. If all three fill, retire the least recently
used after recording. Discard pages written by an aborted recording.
Eviction drops only the dependent placements. The image ledger accounts
for old pages until their last readers finish. See the [residency checks](../frameworks/ui/native-layout-qualification.md#scene-compilation-and-glyph-residency).

### Pixel contract

What a pixel holds depends on the scene and the pixel's position. Damage,
occlusion, reuse, the destination and the pieces a draw is cut into decide
which work runs, never what a pixel comes out as.

- A rounded mask covers a pixel by the pixel's position and the mask's
  geometry alone. Neither the extent of the content nor a cut elsewhere
  changes a corner.
- A pixel samples its source where the operation's whole mapping puts it.
  A piece keeps that mapping and never derives one from its own edges.

Hold every encoder to both with a
[redraw](native-render-qualification.md#renderdoc-captures) that cuts
nothing. Keep an executable case for each exception until it ends.

### Submission and retirement

Allocate a submission identity per device generation and queue. A
logical frame records all of its submissions and external uses. Publish
their dependencies before consumers can be admitted. Attach each wait
to the first real reader and release each use after its final reader.
An encoder's private completion serial covers only work it submitted.
Across queues, require an explicit dependency or completion evidence
from each. A display release cannot retire a separate capture read.

| Transition | Required outcome |
| --- | --- |
| Superseded before submit | Cancel reservations, restore damage and return unused credit |
| Producer accepted, consumer rejected | Retain submitted resources to completion, release unsubmitted uses and keep the destination invalid where uncertain |
| Presentation refused | Record the actual GPU writes and preserve pending presentation obligations without advancing visible history |
| Presentation accepted | Hold the exact contributor set through outcome and the buffers through last use, even after replacement |
| Device lost | Close admission, terminate uses under the loss contract, discard residency, rebuild from the scene and ignore old-generation callbacks |

Keep reservations bounded. On Linux preserve the single pending primary
per output, explicit sync and independent position-only cursor path.
Direct scanout may still have separate copy obligations. Validate
[owner handoffs](../desktop/desktop-handoff-qualification.md#render-and-display-owners)
and [retirement](swift-vulkan-qualification.md#ownership-and-retirement)
when any boundary changes.

### Color and storage

Preserve the [working space and precision](../frameworks/ui/bitmeadow-ui-graphics-contract.md#color-gradients-and-compositing).
Specify transfer, premultiplication, dynamic range and edge extension at
each image boundary. Keep extended values through effects and convert
once per output or capture contract. Choose a regional intermediate,
persistent accumulator or direct destination from the reads, repair
and ownership the frame requires. Use no full-frame intermediate solely
to cross an encoder boundary.

Compare conversion and blending at the actual destination precision.
Use FP16 intermediates where the working range requires them. A
reused image retains its color description and valid region. Rebuild
affected results on a change to output profile, SDR white, transfer,
range or tone mapping. Keep display corrections out of captures whose
contract excludes them. Preserve matching hardware and composited
results under the [output rules](../architecture/bitmeadow-runtime-architecture.md#output-color).

## Shadows

A standard shadow is coverage of a rounded rectangle with spread and
Gaussian falloff. Work it out for each pixel as the shadow is drawn. It has
no image, so a move, a resize, a fade or a new color allocates and
rasterizes nothing, and no corner or falloff can lie at the wrong phase.

A rectangle's blur is the product of what each axis covers and is exact.
Subtract what each rounded corner takes from it, which depends only on its
radius and the distance to the corner in deviations of the blur. Integrate
that along the arc, and only for pixels within the blur's reach of the
corner. The corners add up whatever the size of the shape, so small shapes,
pills and unequal radii need no case of their own. Blur by the average over
a pixel as well, which keeps an edge correct as the blur approaches none.

Scale offset, spread, radii and blur with the layer, along each axis by its
own factor. Apply color and inherited opacity to the coverage. Draw a shadow
with no blur as the rounded rectangle it is. Fill the middle of a large
shadow, which the blur of no edge reaches, with its one color. Skip that
middle only when later opaque coverage makes it unreadable by every root.
Give every encoder the same arithmetic and check each against a Gaussian
worked out in another way. Blur arbitrary masks with separable Gaussian
passes when shape coverage requires it.

Background surfaces fill their authorized extent. Panels keep their declared
decoration.

## Backdrop materials

A semantic material uses true Dual Kawase diffusion. A request for
[Gaussian blur](../frameworks/ui/bitmeadow-ui-graphics-contract.md#procedural-paint-and-backdrop-sampling)
retains its sigma in points. Shadows, material strength and explicit
Gaussian sigma have separate meanings. Preserve Reduce Transparency,
appearance, opacity and foreground vibrancy.

Identify the ordered scene prefix and isolation boundary first. A
within-window effect reads earlier contributions in its window. A
behind-window effect reads the authorized scene below that window, without
the window's own shadow and content. A popup is a window of its own here, so
its glass shows the window it opens over. A material that lies over another
one of its window, which filtered something else, reads what is drawn by
then instead. That is settled as the scene is recorded, so hiding or culling
one pane never changes how another looks.

The write clip and source footprint differ. Work backwards from visible
writes through every level, including bilinear support. Read past the
rounded clip, clamp at the true source boundary and clip the final result.
Propagate source damage forward through the same footprints, including
nested filters. A tile boundary cannot truncate the kernel.

Use the sampling convention of Niri's Dual Kawase filter. Specify the
kernel and pass geometry once and implement the math independently
of Niri's source. Keep backend implementations under the shared pixel
contract.

- Specify level count and offset independently. Start visual qualification
  with three levels and offset three at unit scale. Each doubling of the
  backing scale adds a level, and the offset makes up the rest, so the blur
  reaches equally far in points at every scale. Never collapse the
  parameters into a Gaussian sigma.
- Anchor each level to a stable grid in the source coordinate space.
  Halve each full extent with floor and a minimum of one, then return
  through those exact extents. A regional allocation retains its offset
  on the full grid. Map destination pixel centers to normalized source
  coordinates. Use bilinear sampling of premultiplied working values.
- Downsample with the center weighted four and four diagonals weighted
  one, divided by eight. The diagonal step on each axis is the offset
  times half a **destination** texel in normalized coordinates.
- Upsample with four axial taps at twice the step weighted one and
  four diagonals weighted two, divided by twelve. The step now uses
  half a **source** texel. Fuse the last pass with material treatment,
  clip and composition when their dependencies and precision permit.
  Saturate the filtered color, add the grain, lay the tint over both and
  apply the material's opacity to all of it.
  Fix the noise pattern to the output's pixels, so it neither moves with
  the material nor changes under unchanged content.

Cache the filtered source separately from tint and foreground. Each output
keeps one image at half its size, the size the blur's last step samples. It
holds the filtered source of every material, each where it lies on the
output, so neighbors share what they sample and the image never outgrows a
quarter of the output's pixels. The planner knows for each material which of
those pixels are still its own and current. A frame draws the material from
the image and first refilters what is missing beneath the pixels it draws,
not beneath the whole material. A ticking label over unchanged glass
needs no blur work. Moving the glass can reveal missing samples. Moving
content below it invalidates the affected filtered region even when that
content is hidden by the material itself.

Within its shape a material that does not fade replaces what lies beneath it.
Only its antialiased rim and rounded corners blend. So a frame draws nothing
beneath the middle of a material unless the filter samples it, and a label
over glass costs neither the blur nor the scene below. Where two materials
overlap, the image holds the samples of the upper one. The lower one needs
its own there only while the upper one is filtered again, and otherwise stays
undrawn.

The materials of one window that filter what lies behind it share their
samples. What is filtered for one is there for the others, and each pixel is
filtered once. The filter runs before the window's first operation, so
nothing the window draws, its shadow included, can spoil what its glass
shows. A layer that joins or leaves a window drops the samples it had.

Every step but the last fills part of one image from another and blends
nothing. On Metal these steps are dispatches in one compute encoder, each
waiting for the one before. A render pass for each loads and stores a whole
image, however few pixels the step repairs. The kernel writes from the same
pixel centers a draw would cover, so every device keeps the shared pixel
contract. The last step blends over the scene and stays in its render pass.

The smaller sizes are scratch. Round each dimension up to a multiple of
64 pixels within the device limit. Reuse only that size and color range.
Sampling uses normalized coordinates, so taking a larger texture from an
earlier frame can change the result after rounding. A material is done
with scratch before the next one begins. Another strength, drawing order,
color range or output size drops what was kept. The image gives way when
memory is short and goes after 60 frames without a material. Losing it
costs a filter and changes no pixel.

## Host boundaries

Linux, Android and Windows use Vulkan, macOS uses Metal. WebGPU
keeps the browser's device, queue and callback rules. Share semantics
and validate capability at assembly. Support an operation on each
API before routing it there. Reject unsupported required
capabilities clearly. Keep presentation policy with each host.

### Browser execution

The [Web SDK](../platforms/web/web-platform-qualification.md#threaded-sdk-delivery)
uses one execution model. A cross-origin-isolated document runs Swift UI
with shared Wasm memory and a dedicated render pthread. Keep DOM access,
input, user activation, accessibility, layout and scene mutation on the
document. Publish immutable revisions through bounded shared storage
and return capacity asynchronously. Only the worker owns the transferred
canvas context, Graphite, Emdawn handles and WebGPU objects. It samples
published animations on its own callbacks, even when a UI turn runs long.
Keep pixels on the GPU between passes. Never proxy individual draw calls
or block the document waiting for the worker.

The [loader](../../platforms/web/Package/main.js) verifies the module and
Wasm before starting the pthread. Transfer an unused canvas after device
creation. Launch the application once the worker connects. On startup
failure tear down the attempt, show the reason and retry with a fresh
canvas. There is no alternate renderer. On device loss replace the
surface and device while retaining the UI. Wait for asynchronous GPU
validation before binding a prepared pipeline. Route a failed preparation
to the owning GPUView so it can report the failure and retry.

The [worker surface](../../platforms/web/Runtime/worker-surface.js) owns
the transferred context. Size and visibility updates invalidate callbacks
scheduled against old geometry. Detach unconfigures the canvas and retires
pending completions. The [Graphite session](../../platforms/web/Runtime/graphite.js)
tracks device replacement separately. Route Skia diagnostics directly to
the local console so reporting a lost device cannot wait on the document.

The [worker application](../platforms/web/web-platform-qualification.md#worker-application)
uses one outstanding publication. The document lends a scene, its resource
leases, target metadata and the latest immutable content for each GPUView.
The worker creates the renderer and textures locally and uses the same
frame admission, incremental compiler and composer as the window renderer.
The document returns capacity after a matching completion. A presentation
acknowledges only the current revision. This leaves edits made during
recording dirty. A quiet frame never acquires a canvas texture.

The [worker frame loop](../../platforms/web/Runtime/worker-frames.js)
uses the worker's animation callback time plus the difference between
worker and document time origins. Start each sample from the published
scene. Adopt its damage and update resources only once. A new publication
takes priority over another sample. Keep one callback scheduled or one
frame in flight and wait for queue completion before scheduling again.
The worker can keep drawing while the document is busy.

The publisher starts animations and supplies their earliest end time.
When that time arrives the worker signals the document once for that
publication, even if other motion continues. Reject a signal carrying
an old ticket. The UI owns retirement, completion handlers and the next
publication. The [progress check](../platforms/web/web-platform-qualification.md#independent-progress)
exercises this handoff and interruption during continuous motion.

Preserve the same frame and repair rules through the move. A canvas gives
each frame a fresh texture. Draw changes into a retained image owned by
the renderer, then copy the complete image to the canvas. Acquire the
canvas texture late, only for a frame that has something
new, and release it before returning. Retain
only owned intermediates across turns. Coalesce suspended demand. Never
wait on a worker, promise or fence inside the callback. Leave deadlines
and actual presentation unknown when the browser supplies no evidence.
Tag completions with their canvas and device generation. Retire old uses
without publishing stale results after replacement.

## One display timeline

Each output binding owns one [timeline](../../desktop/compositor/Sources/CompositorDisplayPlanning/RefreshTimeline.swift):
the last refresh the kernel dated and the period of the mode. The display
keeps it and sends it as a value with each completion, a frame's or the
cursor plane's, so the cursor, the fences and the desktop's frames predict
the same refreshes. Each value counts what the display learned, and a late
report never replaces a later one. It uses one clock, `CLOCK_MONOTONIC`,
and predicts for a second. Where it predicts nothing, work starts at once.
Predictions schedule work. A receipt alone dates completion. The driver's image
observation tells applications when their frame appeared and enforces an
earliest time a client asked for. The display adapter
matches events and publishes immutable evidence. Nucleus chooses the
target, lead, client cutoff and latest authorized work. Applications
receive [opportunities](../architecture/bitmeadow-runtime-architecture.md#frame-opportunities)
and feedback through their host. Ordinary Wayland clients need no
private driver connection. Preserve independent displays, GPU ownership
and bounded demand. A slow display or client cannot stall another.

The output clock owns one work state at a time. Only the corresponding
request, credit or submission can advance a pending operation. Demand
and timer deadlines accumulate independently. Changing the binding
invalidates its predictions and waits. Cleanup for the former binding
continues independently.

### Display submissions

An accepted display submission has one identity across the display
adapter, clock, feedback, copies and diagnostics. Scope its serial to
the output and binding generation. Keep its exact contributors. A
request may end without acceptance, and one accepted submission may
depend on zero or more [GPU submissions](#submission-and-retirement).

Completion returns the commit slot. Evidence for the specific image
settles visibility, which can remain unknown. A delayed timing result
cannot block the next commit. Each storage use retires once after its
last reader, including presentation, capture and cross-device copies.
Preserve these separate lifetimes through replacement and loss.
See the [image observation contract](../desktop/compositor/compositor-hardware-qualification.md#image-observation-contract)
and [window frame timing](application-render-qualification.md#window-frame-timing).

Follow causal edges from input through UI, revision, application work,
commit, compositor work and accepted output to the first scanout that
contains the effect. Record coalescing, fan-out, replacement, reuse and
absence of evidence. Preserve clock domain and uncertainty. The
[recording contract](render-benchmarking.md#recording-contract) governs
how to inspect this path without changing its decisions.
