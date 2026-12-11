# View pixel alignment plan

Status: active.

## Invariant

Layout stays in logical points. Where content meets a pixel grid it is
aligned once, by the owner of that boundary: an application's window aligns
its views to its backing store's pixels when it publishes their layers, and
the compositor places each surface on whole output pixels when it composes
the output. No view rounds its own frame, and nothing aligns geometry that is
moving.

## State today

Nothing aligns anything. `BackingScaleFactor`, `WindowSurfaceTransform`, and
the logical, surface, output, and backing coordinate vocabulary exist, but no
caller uses the backing conversions; the React Native mount layer that once
rounded locally left with React Native. At integer scales whole-point layout
happens to land on whole pixels. At 1.25 or 1.5, and inside any view whose
origin is fractional, a one-point rule or border straddles two pixel rows
and renders as a softer, lighter band. In the compositor, window and layer
surface positions are whole logical points, so at a fractional output scale
most of them land between output pixels and a client's buffer is resampled:
its text is blurred although the client rendered it at exactly the output's
scale.

## Phase 1 — Surfaces on whole output pixels

The compositor places every client surface at rest on whole output pixels:
the output-pixel position of a toplevel, popup, layer surface, and
subsurface tree rounds once, at the root, so the tree keeps its internal
offsets and a buffer at the output's scale samples one to one. A surface in
motion (a tile, a spring, a drag) is drawn at its exact position and lands
aligned when its motion settles. The cursor and input mapping use the same
rounded placement, so a click lands on the pixel the user sees.

Gate: on outputs at 1, 1.25, 1.5, and 2, a client buffer whose pixels
alternate per column is composed onto the output with every column intact,
for a toplevel at each tiling position, a popup, a layer surface, and a
subsurface; mid-motion frames are unrounded and the settled frame is
aligned; input hits the pixel drawn.

## Phase 2 — Views on the backing store's pixels

When a window publishes its layers, it converts each view's frame to backing
pixels through `WindowSurfaceTransform` and rounds the frame's absolute edges
(not its size), so adjacent views still meet without gaps or overlaps. A
view whose transform is not a translation, or whose frame or transform is
animating, keeps its exact geometry. Layout, hit testing, and `frame` remain
logical and unrounded: only the published geometry is aligned. When NitroUI's
Starlight layout replaces NucleusUI's layout views (Phase 1 of the
[NitroUI platform plan](nitro-ui-platform-plan.md)), Starlight's own pixel
rounding is turned off so this stays the one place alignment happens.

Rules and strokes of one point or less, such as `Separator`, borders, and
focus rings, snap their thickness to whole backing pixels, at least one, so a
hairline is equally crisp wherever it falls. Text draws at its baseline's
aligned position.

Gate: image tests at 1, 1.25, 1.5, and 2 show one-point rules, borders, and
image edges crisp and of equal thickness wherever they fall, siblings meeting
exactly, and text baselines on the grid; animated frames and transforms stay
smooth and land aligned; publication allocates nothing per frame beyond what
it does today, and frame time is unchanged within noise.
