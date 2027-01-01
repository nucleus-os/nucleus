# Glyph weight plan

Status: active.

## Invariant

Text on Linux has the weight and contrast it has on macOS at the same size,
color, and scale. The Skia text backend achieves it from what the glyph
itself knows (its font, size, the output's scale, and its own foreground
color). The renderer can draw the ink before it knows the background.
Apply the same smoothing to isolated paintings and
[native atlas slots](../../graphics/rendering-architecture.md#glyph-composition),
including their coverage measurements. Keep weight policy in rasterization.
Glyph advances and layout metrics stay fixed.

## State today

On macOS, Skia rasterizes through CoreText, which applies the platform's own
smoothing. On Linux, Skia rasterizes through FreeType with hinting off and
applies its luminance preblend from the foreground color
(`SK_GAMMA_APPLY_TO_A8`), with Skia's default contrast and gamma: no surface
properties set them, although `skia_text_backend.cpp`'s comment says the
surface properties supply them. FreeType's stem darkening, which thickens
stems at small sizes as macOS and Adobe's rasterizers do, is off. Whether
Linux text is lighter than macOS text, and by how much, has not been
measured.

## Phase 1 — Measure against macOS

Render the same strings from one font file the fixtures carry, so both
platforms rasterize identical outlines, on both roles at 11, 13, 17, and 24 points, regular and
semibold, at scales 1 and 2, dark on light and light on dark, and compare
mean glyph coverage and stem width. The fixtures are image and numeric
tests both roles run, so later phases are judged against numbers, not
screenshots.

Gate: the fixtures run on both roles and record the difference; if Linux
matches macOS within the fixtures' tolerance, the plan ends here.

## Phase 2 — Match it

Set the text surface properties explicitly (grayscale geometry, and the
contrast and gamma the measurements call for) and enable FreeType's stem
darkening if the measurements show stems lighter than macOS's, tuning its
curve parameters only if its defaults do not match. Correct the backend's
comment to say what sets them. Repeat the
[direct and isolated pixel comparisons](native-layout-qualification.md#fresh-scene-and-glyph-comparisons)
for each change. A change to smoothing can change which glyphs touch.

Gate: the Phase 1 fixtures match macOS within tolerance at every size,
weight, scale, and polarity, on an sRGB output and on a wide-gamut HDR one; glyph advances and paragraph layout are
identical before and after; no glyph gains a visible halo; glyph cache size
and text frame cost stay within noise.
