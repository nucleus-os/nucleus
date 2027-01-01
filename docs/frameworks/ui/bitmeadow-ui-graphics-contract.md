# BitmeadowUI graphics contract

## Invariant

Every drawing operation records geometry in view-local logical coordinates and
carries one complete local-to-recording affine transform. The renderer composes
that transform with the backing-pixel scale exactly once. Paths, clips,
gradients, images, text, strokes, and rounded rectangles do not use separate
pre-transformed fast paths.

## Coordinate and numeric model

- Logical drawing space is top-left-origin and y-down.
- Public geometry and path state use `Double`.
- Paint payload geometry narrows to `Float` once when a recording is encoded.
- A paint operation containing NaN, infinity, or a finite value outside the
  representable render range is not recorded.
- A rectangle with either nonpositive dimension is empty. Negative dimensions
  are not implicitly standardized.
- Empty fills and image/text draws do nothing. Clipping to an empty path
  produces an empty clip.
- Stroke widths and corner radii are nonnegative. A non-finite width becomes
  zero; a non-finite radius becomes zero.
- Alpha and image saturation are clamped to `0...1`.

## Shared render values

The in-process render path uses semantic Swift values. `BitmeadowGeometry`
owns points, rectangles and transforms. `BitmeadowGraphics` owns color,
handles, buffer coordinates, paint commands and payloads. `BitmeadowAnimation`
owns timing curves and `BitmeadowComposition` owns layer values and actions.
Windowing and presentation each own their respective coordinate spaces.

`Layers` commits `LayerTransactionBatch` directly to a Swift
`CommitSink`. `BitmeadowUI` exposes the shared geometry and color vocabulary and
retains only UI-specific semantics. `RenderModel` owns values whose
meaning changes during lowering; conversions such as layer animation keys to
render animation keys are exhaustive semantic conversions rather than raw-value
casts. `RenderTransactionLowering` is the single lowering surface from retained
layer transactions into renderer state.

Encoded representations remain local to genuine boundaries such as Wayland,
session IPC, D-Bus, kernel structures, paint payload storage, and C/C++ entry
points. An in-process module boundary alone does not justify a packet-shaped
duplicate of a shared value.

## Transforms, paths, and clips

The current affine transform is snapshotted on each paint or clip command,
including identity transforms. The renderer applies the matrix to the complete
operation. Strokes therefore transform as outlines, circular radial gradients
become ellipses under anisotropic scale, and reflection, rotation, skew, and a
collapsed axis keep their geometric meaning.

An arc uses degrees, with zero on the positive x axis and positive sweep in the
y-down clockwise direction. An arc opens a contour at its real start point,
connects an existing contour to that point, and leaves `currentPoint` at its
real end. A sweep whose magnitude is at least 360 degrees is one complete
ellipse in the sweep direction and returns to the authored start.

Clips intersect the current clip and are scoped by `saveGState` and
`restoreGState`. A command-local clip transform changes the clip geometry
without leaking its transform into later commands.

## Procedural paint and backdrop sampling

A procedural shader consumes view-local points and returns premultiplied
color. Its ordered Float arguments use the program's declaration order.
Bounds are an explicit argument in local units. Record source identity
separately from changing values. Resolve registration at publication and
retain the program until the last paint referencing it retires. A failed
shader draws nothing and reports a diagnostic. Recreate compiled objects
from retained source after device loss.

A clear backdrop samples earlier content of the same window. Gaussian
sigma is in local points. Sample beyond the clip, then apply the rounded
clip to the result. Zero sigma leaves the destination untouched. A clear
backdrop contributes no semantic tint or material fill. Changes to sampled
content or the filter invalidate the affected output. Never split a
backdrop's sampling neighborhood at an intermediate tile boundary.

The Gaussian parameter belongs to the clear filter. A semantic
[backdrop material](../../graphics/rendering-architecture.md#backdrop-materials)
owns its own diffusion, appearance and foreground treatment. Preserve
the opaque Reduce Transparency alternative in either case.

## Color, gradients, and compositing

A `Color` is created in a `ColorSpace` (`sRGB`, `displayP3`, `extendedSRGB`,
`extendedLinearSRGB`, or `rec2020`) and stored in the working space, extended
sRGB: sRGB primaries and the sRGB transfer function, extended
sign-symmetrically beyond `0...1`. A bounded space clamps its components to
`0...1` before conversion; an extended space keeps them. A Display P3 color
outside sRGB becomes negative or above-one components. Alpha is clamped to
`0...1`, and non-finite components become zero. Bitmeadow exposes no patterns or
per-recording color-space conversion.

Every surface the renderer draws into, and every image and client buffer it
samples, is tagged with the working space. Blending, gradients, and animation
interpolate the encoded working-space values, so an sRGB color draws exactly as
it would on an unmanaged sRGB surface. Two operations use linear
intermediates: image downscaling filters in linear half-float, and color
conversion between spaces linearizes, transforms primaries, and re-encodes.

Image decoding converts into the working space once. An untagged or sRGB
source decodes to 8-bit sRGB; a source tagged with another color profile, or
deeper than 8 bits, decodes to half-float extended sRGB, so wide-gamut colors
are kept rather than clipped. A JPEG carrying a gain map (Ultra HDR, ISO
21496-1, or Apple's) decodes its base image and its gain map; the renderer
applies the gain map at the headroom of the output the image draws on, the
display's current headroom for an application window, so the image shows its
SDR rendition on a standard display and its HDR one as far as the display
allows. Paint showing such an image draws in the extended range and redraws
when that headroom changes. Each frame records whether it draws a color
beyond sRGB: its content range, standard or extended. A frame is planned
before its target is acquired, and the presenter learns the range through
`PresentationBackend.prepareTarget`, so a scene's backing store is 8-bit sRGB
while it draws only sRGB colors and half-float extended sRGB while it draws
anything beyond, switching between frames. The renderer's accumulator, paint
textures and snapshots follow the same range.
`WindowScene.displayHeadroom` reports how far above standard white the
display shows colors.

Gradient locations are finite, clamped to `0...1`, and sorted before encoding.
Stops at the same location preserve input order and form a deterministic hard
transition. A gradient requires at least two stops. Invalid gradient geometry
or stops fall back to the operation's plain color.

The supported blend modes are source-over, source, multiply, screen, plus,
overlay, destination-in, and destination-out. Unsupported Core Graphics blend
modes are not approximated.

## Backing pixels

`frame`, layout and hit testing are never rounded. The renderer moves what it
draws to whole pixels of the window's backing store:

- **Views.** Each edge of a resting view that is only translated goes to the
  nearest pixel, so views that share an edge share its pixel. A view that is
  animating, scaled or turned keeps its exact geometry.
- **Rules.** A view, or a rectangle filled with a color, that is one point
  thick or less has the whole pixels nearest its thickness, and at least one.
  One point is one pixel at 1 and 1.25, and two at 1.5, 1.75 and 2.
- **Borders and focus rings.** Every side has whole pixels, at least one, and
  the outer edge lies between two. A rounded border whose sides or corners
  differ is drawn as authored, because moving a curve's points would dent it.
- **Images.** Each edge of the destination goes to the nearest pixel. A
  blurred image keeps its exact place.
- **Text.** Glyphs stand on a whole pixel at their baseline.
- **Everything else.** Paths, circles, gradients and thicker rectangles keep
  their exact edges, except that what ends with the view ends with its last
  pixel.

Inside a view these distances are measured from the nearer of its two edges,
so equal insets stay equal. Thicknesses stay the same while a view moves, so
nothing changes weight as it comes to rest.

`PixelAlignmentTests`, `PaintRasterizerTests`, `ControlPixelTests` and
`ScaledPaintingPixelTests` check this at 1, 1.25, 160/120, 1.5, 1.75 and 2.

## Recording and raster behavior

`GraphicsContext` records whole-view retained command lists. Graphics state
contains fill and stroke color, alpha, antialiasing, blend mode, line width,
line cap, line join, and affine transform. `withGraphicsState` is the preferred
balanced state scope. A recording automatically balances unmatched saves at
its end.

A view may invalidate a finite local rectangle. The immutable command list
remains complete: localized repaint is a renderer optimization, not a partial
drawing callback contract. For a stable backing size and a recording without
runtime effects, the renderer preserves the previous backing outside the
outward-rounded pixel damage and replays the command list under a clip. It
promotes first paint, resizing, nonlocalizable effects, invalid damage, and
changes to transform, clip, shadow, backdrop, or other composite state to full
repaint or full output-footprint damage.

Images support destination rectangles, uniform local corner radii, optional
alpha-mask tinting, and saturation. Text draws a retained shaped layout
resource. Public shading supports colors and gradients. Backend-specific
runtime effects use internal registrations. A raw program handle has no
meaning outside its owning resource host.

The API does not claim the full Core Graphics surface. It intentionally omits
PDF contexts, patterns, arbitrary color spaces, path boolean operations,
transparency-layer authoring, and other breadth without a current Bitmeadow
consumer.
