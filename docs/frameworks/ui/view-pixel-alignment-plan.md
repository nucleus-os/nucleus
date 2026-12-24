# View pixel alignment plan

Status: active. Phases 1 through 8 are complete. Phase 9 is next.

## Invariant

Layout stays in logical points, and every surface is crisp at every scale an
output can have. Where content meets a pixel grid it is aligned once, by the
owner of that boundary: an application's window aligns its views to its
backing store's pixels when it publishes their layers, and the renderer
places every layer at rest on whole output pixels when it composes the
output. Every surface renders at the scale of the outputs it is on, so its
buffer is shown one buffer pixel per output pixel. No view rounds its own
frame. Geometry that is moving is never aligned, except that a scroll shows
its content at whole pixels, as UIScrollView does. Input stays in exact
logical coordinates, as on macOS, where hit testing ignores backing
alignment.

For the [Web canvas](../../platforms/web/nucleus-web-platform-plan.md#phase-4--select-and-qualify-webgpu-drawing)
the observable boundary is the backing texture. Exercise fractional
CSS extents, zoom, display scale changes and pointer round trips. Browser
compositing controls the physical display. Keep desktop output alignment
and scanout tests on native targets.

## State today

Phases 1 through 8 aligned resting layers, propagated fractional scale to
applications and shell surfaces, quantized scale in 1/120 steps, unified
whole-point output geometry, drew paintings at exactly the output's scale,
gave X clients the display's own pixels, drew the cursor for each scale and
made blur, pointer motion and capture follow the scale. Keep their pixel,
tiling and scanout tests running through the remaining work. One-point
compositor borders still straddle pixel rows.

## Phase 1 — Resting layers on whole output pixels

Status: complete.

The renderer's presentation walk aligns every layer at rest to the output's
pixel grid, whose origin is the output's own logical origin. A layer is at
rest when neither it nor any ancestor has a running animation, and it is
aligned when its world transform and its parent's are plain translations.
Its size becomes whole pixels before its children's resizing resolves, and
its world origin moves to the nearest pixel boundary. Its children align
relative to it, so offsets inside a window round from the same whole-pixel
origin and adjoining parts meet. Content on an aligned layer covers whole
pixels: a client buffer rendered at `round(size × scale)` pixels for a
logical size whose pixel size is fractional covers exactly that many output
pixels. A scroll shows its offset in whole pixels and does not count as an
animation here. A layer in motion keeps its exact geometry and lands aligned when
its motion settles.

Gate: a checkerboard buffer at the output's scale composes with every pixel
intact at scales 1, 1.25, 1.5, 1.75, and 2, at its default placement and at
the left, right, top-left, and top-right tiles
(`FractionalScaleAlignmentTests`), and every existing renderer, compositor,
and GPU lane passes on Linux and macOS.

Achieved: `PixelGrid` in the presentation walk. The alignment test failed
before it at 1.25, 1.5, and 1.75 (up to 230,000 blended pixels in a tile)
and passes at every scale; the animation pixel tests compare moving frames
with still scenes that are themselves in motion, since a moving layer draws
its exact values.

## Phase 2 — Every surface renders at its outputs' scale

Status: complete.

A popup, a subsurface, and every descendant of a toplevel enter and leave
the same outputs as their root, so each receives the same preferred
fractional scale and `preferred_buffer_scale`. A toplevel receives the scale
of the output it will map on before its first configure: the output the
placement policy will choose, which is the focused output for a new window
and the parent's output for a child. `preferred_buffer_scale` is the
rounded-up integer of the same value, sent at creation and on change.

Gate: on outputs at 1.25, 1.5, and 2, a popup and a subsurface receive their
window's scale and a new toplevel receives its output's scale before its
first configure; a window's membership changes reach every popup and
subsurface that leads to it.

Achieved: a window's `wl_surface.enter` and `leave` propagate to its
descendants, and a surface adopts its window's outputs, or a new window its
placement output's scale, when it commits or binds a fractional scale.
`FractionalScaleAlignmentTests` checks the popup, subsurface, and first
configure at 1 through 2.

## Phase 3 — The shell at fractional scales

Status: complete.

The window client carries the output's fractional scale, not the integer
one. The shell's bar, wallpaper, notifications, feedback, and lock surfaces
use `wp_fractional_scale_v1` and a viewport, render at
`round(logical × scale)` pixels, and redraw when the scale changes, as
NucleusUI application windows already do.

Gate: at 1.25, 1.5, and 1.75 each shell surface's committed buffer is
`round(logical × scale)` pixels with a viewport destination of its logical
size, and composes pixel for pixel; changing the output's scale at runtime
redraws every shell surface at the new scale.

Achieved: `NucleusDesktopSurfaceScale` gives each window, layer, and lock
surface its preferred fractional scale and a viewport, falling back to the
integer scale where the compositor offers neither, and a scale change
re-delivers the surface's configure so it redraws. The shell's registry
renders each surface at its own scale. A layer or lock surface receives its
output's scale before its first configure. A top panel at 1.25, 1.5, 1.75,
and 2 composes pixel for pixel (`FractionalScaleAlignmentTests`); before,
it was rendered at the integer scale and resampled, blending every pixel.

## Phase 4 — Output geometry with one rule

Status: complete.

- **One scale everywhere.** Every entry point (configuration, output
  management, and the session configuration) quantizes an output's scale to
  the protocol's 1/120 unit, and the renderer composes at exactly the value
  clients receive. Configuration validation rejects a scale outside 0.25 to
  8.
- **Outputs at whole points.** An output's position is whole logical
  points, so it is what output management reports and what tools write
  back. Automatic placement starts the next output at the previous output's
  right edge rounded up. Pointer motion and window placement treat a gap of
  under one point between two outputs as adjoining.
- **Client sizes round up, everywhere.** Every integer size a client or a
  tool reads (`wl_output`, `xdg_output`, output management, fullscreen,
  maximize, touch mapping) is the output's logical size rounded up, so a
  fullscreen or maximized window covers the whole output; the renderer
  crops the overhang, under one point.
- **Tiles meet on one edge.** Windows are sized in whole points, so a
  tile's split point is a whole point of the output's rounded-up extent:
  the first tile ends where the second begins, the last reaches the
  output's edge, and the renderer puts the shared edge on one output pixel.
  Centering uses one rule, whole points.
- **Direct scanout accepts the overhang.** A fullscreen window is the
  output's whole-point size, and its buffer, up to that size at the scale,
  scans out with the plane's source rectangle at the mode, cropping the
  overhang.

Gate: at 1.5 on a 2560×1440 output, tiles meet at one point and one pixel
and a maximized client covers the output to its last column (GPU lane); a
fullscreen kitty fills every row and column of a vkms output at 1.5 (KMS
tier) and scans out directly at 1.75 on a 3840×2160 display, a pixel past
the mode (seat tier; vkms never scans a client buffer out); a second output
beside one at 1.5 is placed at the whole point output management reports,
and a window drags across onto it; a scale of 1.33 composes at exactly
160/120 and configuration rejects a scale outside 0.25 to 8.

Achieved: the scale is quantized where an output's state is made, every
size a client or tool reads rounds up through one `wholePointSize`,
automatic placement rounds up, and a sub-point overhang no longer puts a
surface on the next output. Before, maximize rounded down to 1706 points,
tiles left a third of a point between them, and a fullscreen window at 1.75
never scanned out.

## Phase 5 — Painted layers at the exact scale

Status: complete.

- **Bounds from edges.** A painted layer at rest covers the pixels between
  the boundaries nearest its two absolute edges, so adjoining paintings meet
  at a fractional origin. A client's buffer keeps `round(size × scale)`
  pixels, which its size alone decides.
- **Exactly the output's scale.** A painting's commands are drawn at the
  output's scale in both axes, in place or through a texture of those
  pixels, so text and curves keep their proportions.
- **Far edges reach the last pixel.** The pixels can number up to one more or
  less than the painting's size at the scale. A fill, image, path or clip
  that ends with the painting ends with its pixels, so no edge blends.
  Nothing else moves.
- **Textures are keyed by scale and extent.** Moving by whole pixels draws
  nothing again. A changed scale draws everything again. Two places that
  show one painting over a pixel more or less share the larger texture.
- **Motion stretches.** A painting between pixels, or resized by an
  animation, is stretched over its exact geometry until it rests.

The compositor's own layers, the shell, and NucleusUI applications share
this path.

Gate: a painted checkerboard and a painted one-point rule compose pixel for
pixel at 1.25, 1.5, and 1.75; painted text matches its rendering at the same
pixel size drawn directly.

Achieved: `ScaledPaintingPixelTests` checks both, in place and through
textures, with adjoining paintings whose origins and sizes are whole pixels
at none of those scales, and that a move by whole pixels draws no texture
again. Before, a texture was rounded up on its own and resampled into the
layer's pixels.

## Phase 6 — Xwayland at fractional scales

Status: complete.

X clients render at device pixels, as in KWin's mode where applications
scale themselves. The compositor maps X geometry through one Xwayland scale,
the largest enabled output's: an X pixel is `1 / scale` logical points, so
an X window's buffer composes one to one on outputs at that scale. X clients
are told `Xft.dpi` = 96 × scale and `Xcursor.size` = 24 × scale, with
`Gdk/WindowScalingFactor` 1, so toolkits scale their content once. X
positions round in X pixels, so X popups sit exactly on their parents.

Gate: an X checkerboard client composes pixel for pixel at 1.5, with a
logical size of its X size divided by 1.5; an X popup sits on its parent's
pixel; a GTK3 X client's text renders at the same physical size as a native
Wayland client's. Move a parent and popup between 1.25 and 1.75 outputs,
then remove the larger-scale output. Check X geometry, DPI, input mapping
and repaint after the scale change. On the smaller output compare against
the expected single resample from the common X grid.

Achieved: `XwaylandCoordinates` holds the scale and every crossing converts
through it. `XwaylandScaleTests` checks the whole gate on virtual displays,
the checkerboard at 1.25, 1.5 and 1.75, and that a window stays pixel for
pixel as it is dragged, resized by either side and maximized. Before, the X
server was never told where a dragged window went, so its menus opened at
its old place, and dragging an X window's edge did nothing. The
[X window rules](../../desktop/compositor/shell-agnostic-compositor-architecture.md)
own the behavior.

## Phase 7 — The cursor at every scale

Status: complete.

Theme cursors load at `24 × scale` pixels, rounded, for each output's
scale, so the cursor is 24 points everywhere. Client cursor surfaces honor
`buffer_scale` and the viewport, and their hotspot is surface-local logical
points. The cursor plane and screen captures place the cursor by the same
rounding. Carry image, hotspot, visibility and output scale in one
generation-tagged update to the display owner. A pending movement cannot
reintroduce the old scale after an output transition.

Gate: on outputs at 1, 1.5, and 2 the cursor plane's image is `24 × scale`
pixels and the hotspot lands on the pointer's pixel; a scale-2 client cursor
shows at its logical size; a capture places the cursor exactly where the
plane does. Cross a seam with an asymmetric hotspot, change the theme
and force plane fallback. Verify identical position and size in software,
on the plane and in captures with the cursor included. A capture excluding
the cursor must contain only the underlying scene.

Achieved: one `OutputCursor` for each display carries the picture, its place
and its generation to the plane, to composed frames and to captures.
`CursorScaleTests` checks every pixel on a virtual display's own plane at 1,
1.25, 1.5, 1.75 and 2: a theme's cursor and a change of theme, a client's by
buffer scale and by viewport, screenshots with and without the cursor, a
seam between two scales, and a scale that changes under a moving pointer.
`VirtualDisplayTests` checks a cursor no plane takes, drawn into the frame.
Before, `shell.cursor_theme` had no effect, and a client that bound its
pointer while the pointer was over it could not choose a cursor. The
[cursor rules](../../desktop/compositor/direct-scanout.md#wl_pointerset_cursor-adjacent)
own the behavior.

## Phase 8 — Remaining scale-dependent behavior

Status: complete.

- A viewport source rectangle is converted from surface coordinates to
  buffer pixels through the buffer's scale and transform.
- Blur radius is logical points, scaled by the output's scale, so blur looks
  the same at every scale and on every output.
- Pointer deltas are logical points, independent of the output's scale, so
  the pointer covers the same distance in points on every output.
- Region and window capture use the output's exact scale, and each edge is
  the nearest pixel boundary.
- A buffer shrunk by more than its scale's rounding (an integer-scale client
  at a fractional output scale) is averaged by a tent as wide as the shrink,
  so no source pixel is skipped.

Gate: a scale-2 client cropping through a viewport shows the requested
region; blur strength measured on a known pattern is equal at 1, 1.5, and
2; one pointer delta moves the same logical distance on outputs at different
scales; a region capture at 1.5 is pixel-exact against the composed frame;
a scale-2 client's text at 1.25 shows no aliasing on a fine-line pattern.

Achieved: `SurfaceCommitGeometryTests` checks the crop at scale 2 in every
orientation. `ScaleIndependencePixelTests` measures one material over an
edge at 1, 1.5 and 2, and shrinks lines one pixel wide.
`CursorScaleTests` moves the pointer equally far across displays at 1 and
1.5, and compares screenshots of regions with the whole at 1, 1.25, 1.5,
1.75 and 2. A tent replaced the mipmaps first planned: they need a second
copy of every client buffer on every commit, and mix a blurred half-size
picture into an aliased one. At 1.25, linear filtering left 128 of the 160
shades between a scale-2 client's lines as beats. The tent leaves 18, and 44
at 1.5.

## Phase 9 — Views on the backing store's pixels

Qualify the shared controls here, once the [rendering pipeline](../../graphics/rendering-pipeline-plan.md)
batches and materials are in place. Compare direct, batched, isolated and
cached representations on the same backing grid, including a moving group
that settles at rest. Cover icons, numerical labels, focus rings, panel
borders, masks and transitions. Check optical weight, baseline stability
and final resting edges, also when motion, appearance or accessibility
changes interrupt a transition. Keep [glyph qualification](text-glyph-weight-plan.md)
separate.

Prove reusable drawing, material and presentation capabilities in a Swift
application outside the shell. Document accepted APIs and update the SDK
skill and fixtures. Batching, cache policy and GPU representation stay
private. Record semantics in the [graphics contract](nucleus-ui-graphics-contract.md).

When a window publishes its layers, it converts each view's frame to backing
pixels through `WindowSurfaceTransform` and rounds the frame's absolute edges
(not its size), so adjacent views still meet without gaps or overlaps. A
view whose transform is not a translation, or whose frame or transform is
animating, keeps its exact geometry. Layout, hit testing, and `frame` remain
logical and unrounded. Only the published geometry is aligned. Repeat
these checks with [native Swift layout](native-layout-plan.md) in its
Phase 4 and with mixed Swift and React roots in its Phase 6.

Rules and strokes of one point or less, such as `Separator`, borders, focus
rings, and the compositor's window borders, snap their thickness to whole
backing pixels, at least one, so a hairline is equally crisp wherever it
falls. Text draws at its baseline's aligned position.

Gate: image tests at 1, 1.25, 1.5, and 2 show one-point rules, borders, and
image edges crisp and of equal thickness wherever they fall, siblings meeting
exactly, and text baselines on the grid; animated frames and transforms stay
smooth and land aligned; publication allocates nothing per frame beyond what
it does today, and frame time is unchanged within noise. A staged consumer
matches the native control fixtures. Repeat with the published SDK, and
through NitroUI at its own milestone; neither delays compositor work.

Repeat at 1.75 and 160/120 with odd extents, negative origins and nested
fractional translations. Compare a stationary window border at 1.5 against
an independently rasterized two-pixel rule. Check the last moving frame,
first resting frame and hit positions on both sides of the boundary.
Align once at rest and verify capture, presented geometry
and pointer targeting refer to the same displayed revision. Run
the GPU pixel suite and KMS transitions, then register physical cursor and
scanout observations with [hardware qualification](../../desktop/compositor/compositor-hardware-qualification.md).
