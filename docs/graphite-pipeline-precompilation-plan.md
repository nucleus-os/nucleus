# Graphite pipeline precompilation plan

Status: complete. Its rules live in the
[runtime architecture](nucleus-runtime-architecture.md#gpu-pipelines).

## Invariant

No frame waits on a GPU pipeline compile. Every pipeline a renderer draws with
exists before the first frame that needs it: each renderer's Graphite context
warms its pipeline cache on a worker thread by recording the renderer's own
draw vocabulary, and the Vulkan pipeline cache persists across sessions so
later starts compile from the driver's cache. A pipeline compiled during a
frame is a defect the renderer counts, logs by label, and the session reports.

## Design

**Warmed by recording.** `PipelineWarmup` (NucleusRenderer) records a catalog
of frames on a recorder of its own, on a worker thread, through the frame path
itself: `FramePlanRenderer.composite` over every composite op shape (fills,
client and cached images whole and from a source rect, opaque and faded,
`srcOver` and `src`, at whole and fractional positions, without a mask and
with rounded masks inside, equal to, around, and crossing the content),
styled rounded rects with and without borders, shadows from the shadow
producer at every blur size, the backdrop at every blur size over rect and
rounded shapes, tinted and faded, text as paint content draws it, a damage
clip, and the present into each scanout color type. It snaps without
submitting: Graphite compiles a recording's pipelines when it snaps, into the
context's shared cache, so the keys match a real frame's by construction.
Each draw gets its own cell of the catalog's surfaces, since Graphite culls a
draw that a later `src` or opaque draw covers, and the worker snaps while
every surface is alive, since a released surface drops its draws.

Graphite's own `Precompile` over `PaintOptions` is the wrong tool here: its
combinations overshoot (the blur alone expands to twelve kernels times nine
sampling and color-transform variants), and its global pipeline cache holds
512 pipelines, so an over-wide declaration evicts its own early entries before
any frame uses them. The recorded catalog compiles 124 pipelines on the RTX
4070 Ti.

**Single-sampled.** A styled rounded rect's border is one analytic shader draw:
each pixel takes the color of the edge it lies shallowest in, measured in that
edge's widths, which is the CSS diagonal corner split, and coverage is the
outer rounded rect minus the inner one in device pixels. No difference clip and
no paths, so the composite pass never turns MSAA, and the pipeline set has no
MSAA or MSAA-load variants.

**Every renderer.** `RenderCore` starts the warm-up whenever it creates or
recreates a Graphite context, in the compositor, the shell, and apps alike. A
frame that finds the warm-up still running (only just after the context came
up, before anything is on screen) waits for it, so it finds its pipelines
rather than compiling them one by one. Releasing the context's frame driver
cancels the warm-up and joins it first.

**Counted.** The context's pipeline callback counts compiles. A warm-up
recorder marks its thread while it snaps, and its compiles count apart, so
`onDemandPipelineCount` holds only compiles a frame waited on. The renderer
attributes those to the frame whose recording compiled them and logs each
pipeline's label; the compositor's presentation record carries the count to
`nucleus msg frames`.

**Persisted.** A Vulkan context's `PersistentPipelineStorage` is a file
the renderer names: `nucleus/pipelines/<program>-<vendor>-<device>.vkpipelines`
under the user's cache directory, or the app's cache directory on Android.
It loads when the context is created and stores once the warm-up finishes and
when the render core is released, writing a sibling file and renaming it over
the cache. The driver validates the header against the device's pipeline
cache UUID and discards a cache another driver wrote, so the name carries only
what selects the GPU.

## Phase 1: count on-demand compiles (complete)

The Vulkan and Metal Graphite contexts count pipelines through
`ContextOptions::fPipelineCachingCallback`. Frame telemetry carries each
recording's compiles, the compositor's presentation record carries them to
`ControlComposition` beside the frame's scene, render, and commit times, and
`ControlOutputFrames` carries each output's total.

Gate evidence: the kitty pacing test failed on a cold start naming the frames
that compiled (25 frames with one compile, 3 with two, 9 with three); the
renderer test counts compiles on a first draw and none on a moved repeat.

## Phase 2: warm the renderer's draws (complete)

`PipelineWarmup` records the catalog above on every Graphite context the
render core creates; the border is analytic and the composite pass
single-sampled; each frame's compiled pipelines are logged by label.

Gate evidence: on the RTX 4070 Ti, the warm-up compiles 124 pipelines in
about 1.1 s on a cold driver cache, and the kitty session test's compositor
and shell compile no pipeline from the first frame through every tile. The
renderer test renders a bordered, rounded, translucent layer after the
warm-up with no compile, and holds the warm set to at most 256 pipelines.

## Phase 3: persist the Vulkan pipeline cache (complete)

The bridge implements `PersistentPipelineStorage` over the file the renderer
names; hosts choose the directory (the compositor and window client the
user's cache, Android the app's cache directory, tests none). The render core
stores the cache once its warm-up finishes and when it is released, and logs
the bytes a new context loaded.

Gate evidence: on the RTX 4090, a render core stored 2,019,869 bytes after its
warm-up, and a second core on the same device and directory loaded all of
them; its warm-up took 0.15 s against the first's 0.34 s.

## Phase 4: record the contract (complete)

The [runtime architecture](nucleus-runtime-architecture.md#gpu-pipelines)
states the invariant and the coverage rule, and this plan left the execution
order.
