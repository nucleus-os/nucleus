// Draws the records of `FrameDraws`, one instance each.
//
// A pixel's color follows from its own center and the record alone. The area
// only says which pixels to draw, so an operation cut into pieces comes out as
// it does whole. Colors are premultiplied, in the working space.

struct Pass {
    // Clip space per pixel of the image drawn into.
    float2 scale;
    // The rest is for `convert`.
    float levels;
    float headroom;
    // Rows from linear working colors to the display's.
    float4 red;
    float4 green;
    float4 blue;
    float exponent;
    float knee;
    float curveSize;
    float cubeSize;
    float rampSize;
};

#ifdef WEBGPU
// WebGPU has no push constants and keeps samplers apart from images, and its
// clip space goes up. A browser takes the working space's colors, so nothing
// converts them for a display.
[[vk::binding(0, 0)]] Texture2D<float4> image;
[[vk::binding(1, 0)]] SamplerState between;
[[vk::binding(0, 1)]] Texture2D<float4> noise;
[[vk::binding(0, 2)]] ConstantBuffer<Pass> pass;
#else
[[vk::push_constant]] ConstantBuffer<Pass> pass;

[[vk::binding(0, 0)]] Sampler2D<float4> image;

[[vk::binding(0, 1)]] Sampler2D<float4> curve;
[[vk::binding(1, 1)]] Sampler2D<float4> cube;
[[vk::binding(2, 1)]] Sampler2D<float4> ramp;
[[vk::binding(3, 1)]] Sampler2D<float4> noise;
#endif

// The features of a record, as `FrameDraws.Features` numbers them.
static const uint readsImage = 1;
static const uint isExact = 2;
static const uint hasEdges = 4;
static const uint hasMask = 8;
static const uint tintsImage = 16;
static const uint isHollow = 32;
static const uint isLimited = 64;

bool has(uint features, uint feature) { return (features & feature) != 0; }

// The corner of `area` that vertex `id` of a strip of two triangles is.
float4 place(uint id, float4 area) {
    float2 corner = float2(has(id, 1) ? area.z : area.x, has(id, 2) ? area.w : area.y);
#ifdef WEBGPU
    return float4(corner * pass.scale + float2(-1, 1), 0, 1);
#else
    return float4(corner * pass.scale - 1, 0, 1);
#endif
}

// MARK: - Shapes

// How far p lies outside a rounded rectangle, negative inside. Radii go from
// the top left clockwise, and those along a side fit it together. One can then
// reach past the middle of the side, so p can lie at any corner's arc, or two.
float roundedRectDistance(float2 p, float4 rect, float4 radii) {
    // Beyond the left, top, right and bottom side.
    float4 beyond = float4(rect.xy - p, p - rect.zw);
    float sides = max(max(beyond.x, beyond.y), max(beyond.z, beyond.w));
    // From the center of each arc toward its corner.
    float4 across = beyond.xzzx + radii;
    float4 down = beyond.yyww + radii;
    float4 arcs = select(
        min(across, down) > 0, sqrt(across * across + down * down) - radii, sides);
    return max(sides, max(max(arcs.x, arcs.y), max(arcs.z, arcs.w)));
}

float roundedRectCoverage(float2 p, float4 rect, float4 radii) {
    return saturate(0.5 - roundedRectDistance(p, rect, radii));
}

// How much of the pixel around p the rectangle covers.
float overlap(float2 p, float4 rect) {
    float2 covered = saturate(min(p + 0.5, rect.zw) - max(p - 0.5, rect.xy));
    return covered.x * covered.y;
}

#ifndef WEBGPU
struct Glyph {
    float4 position : SV_Position;
    nointerpolation int2 offset : OFFSET;
};

[shader("vertex")]
Glyph glyphVertex(uint id : SV_VulkanVertexID, [[vk::location(0)]] int2 origin : ORIGIN,
                  [[vk::location(1)]] uint4 atlas : ATLAS) {
    float4 area = float4(origin, origin + int2(atlas.zw));
    return { place(id, area), int2(atlas.xy) - origin };
}

[shader("fragment")]
float4 glyphFragment(Glyph glyph) : SV_Target {
    return image.Load(int3(int2(glyph.position.xy) + glyph.offset, 0));
}
#endif

// MARK: - Quads

struct Quad {
    float4 position : SV_Position;
    nointerpolation float4 edges : EDGES;
    nointerpolation float4 mask : MASK;
    nointerpolation float4 radii : RADII;
    nointerpolation float4 color : COLOR;
    nointerpolation float4 texels : TEXELS;
    nointerpolation float4 column : COLUMN;
    nointerpolation float4 row : ROW;

    // Where the image is read for the pixel around p.
    float2 texel(float2 p) {
        return float2(dot(column.xyz, float3(p, 1)), dot(row.xyz, float3(p, 1)));
    }

    float coverage(float2 p, uint features) {
        float covered = 1;
        if (has(features, hasEdges)) covered = overlap(p, edges);
        if (has(features, hasMask)) covered *= roundedRectCoverage(p, mask, radii);
        return covered;
    }
};

[shader("vertex")]
Quad quadVertex(
    uint id : SV_VulkanVertexID, [[vk::location(0)]] float4 area : AREA,
    [[vk::location(1)]] float4 edges : EDGES, [[vk::location(2)]] float4 mask : MASK,
    [[vk::location(3)]] float4 radii : RADII, [[vk::location(4)]] float4 color : COLOR,
    [[vk::location(5)]] float4 texels : TEXELS, [[vk::location(6)]] float4 column : COLUMN,
    [[vk::location(7)]] float4 row : ROW) {
    return { place(id, area), edges, mask, radii, color, texels, column, row };
}

float4 sampled(float2 texel, float2 size) {
#ifdef WEBGPU
    return image.SampleLevel(between, texel / size, 0);
#else
    return image.SampleLevel(texel / size, 0);
#endif
}

float2 imageSize() {
    float2 size;
    image.GetDimensions(size.x, size.y);
    return size;
}

[shader("fragment")]
float4 quadFragment(Quad quad) : SV_Target {
    float2 p = quad.position.xy;
    uint features = uint(quad.column.w);
    float4 color = quad.color;
    if (has(features, readsImage)) {
        float2 texel = clamp(quad.texel(p), quad.texels.xy, quad.texels.zw);
        float4 shown = has(features, isExact)
            ? image.Load(int3(int2(texel), 0)) : sampled(texel, imageSize());
        color *= has(features, tintsImage) ? shown.aaaa : shown;
    }
    return color * quad.coverage(p, features);
}

// How much of a pixel, whose center lies at p in the shape's own space, a
// rounded rectangle of one radius covers. `column` and `row` are how p.x and p.y
// change from one pixel to the next.
float shapeCoverage(float2 p, float4 rect, float radius, float2 column, float2 row) {
    if (radius <= 0) {
        // The pixels of one unit along each axis of the space.
        float2 pixels = 1 / float2(length(column), length(row));
        return overlap(p * pixels, rect * pixels.xyxy);
    }
    float distance = roundedRectDistance(p, rect, radius);
    // The distance grows straight away from the nearest edge. From one pixel to
    // the next it changes by this much.
    float2 d = p - (rect.xy + rect.zw) * 0.5;
    float2 q = abs(d) - (rect.zw - rect.xy) * 0.5 + radius;
    float2 away = all(q > 0) ? normalize(q) : (q.x > q.y ? float2(1, 0) : float2(0, 1));
    away *= float2(d.x < 0 ? -1 : 1, d.y < 0 ? -1 : 1);
    return saturate(0.5 - distance / length(away.x * column + away.y * row));
}

// A rectangle, its stroke or an image, in a space of its own.
[shader("fragment")]
float4 shapeFragment(Quad quad) : SV_Target {
    float2 p = quad.position.xy;
    uint features = uint(quad.column.w);
    float2 at = quad.texel(p);
    float2 column = quad.column.xy;
    float2 row = quad.row.xy;
    float radius = quad.row.w;
    float covered = shapeCoverage(at, quad.edges, radius, column, row);
    if (has(features, isHollow)) {
        float inner = max(radius - (quad.texels.x - quad.edges.x), 0);
        covered = max(covered - shapeCoverage(at, quad.texels, inner, column, row), 0);
    }
    if (has(features, hasMask)) covered *= roundedRectCoverage(p, quad.mask, quad.radii);
    float4 color = quad.color;
    if (has(features, readsImage)) {
        float2 texel = clamp(at, quad.texels.xy, quad.texels.zw);
        float4 shown = has(features, isExact)
            ? image.Load(int3(int2(texel), 0)) : sampled(texel, imageSize());
        color *= has(features, tintsImage) ? shown.aaaa : shown;
    }
    return color * covered;
}

// The most pixels of an image one pixel averages along an axis is twice this:
// a tent this many pixels to each side.
static const float maximumShrink = 4;

// Takes what an image holds to the premultiplied colors of the working space.
interface IColors {
    float4 shown(float4 held);
}

struct OwnColors : IColors {
    float4 shown(float4 held) { return held; }
}

// Shrinks an image with a tent as wide as the shrink: each pixel of the image
// weighs by its distance from the center, so none is skipped. At no shrink the
// tent is linear filtering itself. A linear sample between two neighbors takes
// both at their weights, so a pair costs one.
float4 averaged<Colors : IColors>(Quad quad, Colors colors, float2 p) {
    float2 size = imageSize();
    float2 center = quad.texel(p);
    float2 ratio = float2(
        abs(quad.column.x) + abs(quad.column.y), abs(quad.row.x) + abs(quad.row.y));
    if (all(ratio <= 1)) {
        return colors.shown(sampled(clamp(center, quad.texels.xy, quad.texels.zw), size));
    }
    float2 reach = clamp(ratio, 1, maximumShrink);
    float2 first = floor(center - reach + 0.5) + 0.5;
    float4 sum = 0;
    float total = 0;
    for (int j = 0; j < 4; ++j) {
        float y = first.y + 2 * float(j);
        float2 down = max(1 - abs(float2(y, y + 1) - center.y) / reach.y, 0);
        float height = down.x + down.y;
        if (height <= 0) continue;
        for (int i = 0; i < 4; ++i) {
            float x = first.x + 2 * float(i);
            float2 across = max(1 - abs(float2(x, x + 1) - center.x) / reach.x, 0);
            float width = across.x + across.y;
            if (width <= 0) continue;
            float2 texel = float2(x + across.y / width, y + down.y / height);
            float4 held = sampled(clamp(texel, quad.texels.xy, quad.texels.zw), size);
            sum += colors.shown(held) * (width * height);
            total += width * height;
        }
    }
    return sum / total;
}

[shader("fragment")]
float4 shrunkFragment(Quad quad) : SV_Target {
    float2 p = quad.position.xy;
    OwnColors colors;
    return averaged(quad, colors, p) * quad.color * quad.coverage(p, uint(quad.column.w));
}

// MARK: - Clients' colors

float decodeSRGB(float v) {
    float a = abs(v);
    float l = a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4);
    return v < 0 ? -l : l;
}

float encodeSRGB(float v) {
    return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
}

// The steps of a decoding, as `ColorDecoding.Steps` numbers them.
static const uint dividesColor = 1;
static const uint converts = 2;
static const uint dividesLight = 4;
static const uint isPQ = 8;
static const uint isHLG = 16;

// How to read a client's colors: `ColorDecoding` as it lies in memory.
struct Decoding : IColors {
    float4 curve;
    float4 rest;
    float4 red;
    float4 green;
    float4 blue;

    // Every curve goes on below zero as it does above.
    float3 light(uint steps, float3 color) {
        float3 v = abs(color);
        float3 l;
        if (has(steps, isPQ)) {
            float3 root = pow(v, 1 / 78.84375);
            l = pow(
                max(root - 0.8359375, 0) / (18.8515625 - 18.6875 * root), 1 / 0.1593017578125);
        } else if (has(steps, isHLG)) {
            l = select(
                v <= 0.5, v * v / 3, (exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12);
        } else {
            l = select(
                v < rest.x, curve.w * v + rest.z,
                pow(max(curve.y * v + curve.z, 0), curve.x) + rest.y);
        }
        l *= select(color < 0, -1, 1);
        if (has(steps, isHLG) && curve.x != 0) {
            float luminance = dot(l, float3(red.w, green.w, blue.w));
            l *= sign(luminance) * pow(abs(luminance), curve.x);
        }
        return l;
    }

    float4 shown(float4 held) {
        uint steps = uint(rest.w);
        float share = held.a > 0 ? 1 / held.a : 0;
        float3 color = held.rgb;
        if (has(steps, dividesColor)) color *= share;
        if (has(steps, converts)) {
            float3 l = light(steps, color);
            l = float3(dot(red.xyz, l), dot(green.xyz, l), dot(blue.xyz, l));
            if (has(steps, dividesLight)) l *= share;
            color = float3(encodeSRGB(abs(l.r)), encodeSRGB(abs(l.g)), encodeSRGB(abs(l.b)))
                * select(l < 0, -1, 1);
        }
        return float4(color * held.a, held.a);
    }
};

// A quad that shows an image, and how to read its colors.
struct Decoded {
    Quad quad;
    nointerpolation float4 curve : CURVE;
    nointerpolation float4 rest : REST;
    nointerpolation float4 red : RED;
    nointerpolation float4 green : GREEN;
    nointerpolation float4 blue : BLUE;

    Decoding colors() { return { curve, rest, red, green, blue }; }
};

[shader("vertex")]
Decoded decodedVertex(
    uint id : SV_VulkanVertexID, [[vk::location(0)]] float4 area : AREA,
    [[vk::location(1)]] float4 edges : EDGES, [[vk::location(2)]] float4 mask : MASK,
    [[vk::location(3)]] float4 radii : RADII, [[vk::location(4)]] float4 color : COLOR,
    [[vk::location(5)]] float4 texels : TEXELS, [[vk::location(6)]] float4 column : COLUMN,
    [[vk::location(7)]] float4 row : ROW, [[vk::location(8)]] float4 curve : CURVE,
    [[vk::location(9)]] float4 rest : REST, [[vk::location(10)]] float4 red : RED,
    [[vk::location(11)]] float4 green : GREEN, [[vk::location(12)]] float4 blue : BLUE) {
    return {
        { place(id, area), edges, mask, radii, color, texels, column, row }, curve, rest, red,
        green, blue
    };
}

[shader("fragment")]
float4 decodedFragment(Decoded input) : SV_Target {
    Quad quad = input.quad;
    Decoding colors = input.colors();
    float2 p = quad.position.xy;
    uint features = uint(quad.column.w);
    float4 shown;
    if (has(features, isExact)) {
        float2 texel = clamp(quad.texel(p), quad.texels.xy, quad.texels.zw);
        shown = colors.shown(image.Load(int3(int2(texel), 0)));
    } else {
        shown = averaged(quad, colors, p);
    }
    return shown * quad.color * quad.coverage(p, features);
}

// The same for an image of luma and chroma, whose sampler makes RGB of them.
// Nothing but sampling may read one, so an exact quad samples its pixels too.
[shader("fragment")]
float4 videoFragment(Decoded input) : SV_Target {
    Quad quad = input.quad;
    float2 p = quad.position.xy;
    return averaged(quad, input.colors(), p) * quad.color
        * quad.coverage(p, uint(quad.column.w));
}

// MARK: - Shadows

// How far from a point, in deviations of the blur, a shape still matters to it.
static const float blurReach = 3.5;
// The part of a corner's radius before its arc leans by 45 degrees.
static const float arcMiddle = 0.29289322;
// Gauss-Legendre steps between -1 and 1: these and their negatives.
static const float4 arcSteps = float4(0.18343464, 0.52553241, 0.79666648, 0.96028986);
static const float4 arcWeights = float4(0.36268378, 0.31370665, 0.22238103, 0.10122854);

// The share of a Gaussian of deviation one that lies below t (Abramowitz and
// Stegun 7.1.28). Past eight deviations nothing is left to tell apart.
float4 below(float4 t) {
    float4 a = min(abs(t), 8) * 0.70710678;
    float4 p = 1 + a * (0.0705230784 + a * (0.0422820123 + a * (0.0092705272
        + a * (0.0001520143 + a * (0.0002765672 + a * 0.0000430638)))));
    p *= p;
    p *= p;
    p *= p;
    p *= p;
    float4 tail = 0.5 / p;
    return select(t < 0, tail, 1 - tail);
}

// What a corner's arc takes away beside the side p.x is measured from, where it
// leans by less than 45 degrees and so changes slowly from step to step.
float besideArc(float2 p, float2 radius) {
    float first = clamp(p.y - blurReach, radius.y * arcMiddle, radius.y);
    float last = clamp(p.y + blurReach, radius.y * arcMiddle, radius.y);
    float middle = (first + last) * 0.5;
    float reach = (last - first) * 0.5;
    if (reach <= 0) return 0;
    float4 whole = below(float4(p.x));
    float sum = 0;
    for (int side = -1; side <= 1; side += 2) {
        float4 at = middle + arcSteps * (reach * float(side));
        float4 up = 1 - at / radius.y;
        float4 gap = radius.x * (1 - sqrt(max(1 - up * up, 0)));
        float4 away = p.y - at;
        sum += dot(arcWeights, exp(-0.5 * away * away) * (whole - below(p.x - gap)));
    }
    return sum * reach * 0.39894228;
}

// How much less a rounded corner covers at p than a square one. p goes inward
// from the corner. All of it is in deviations of the blur.
float cornerLoss(float2 p, float2 radius) {
    float2 past = p - radius;
    if (radius.x <= 0 || min(p.x, p.y) <= -blurReach || max(past.x, past.y) >= blurReach)
        return 0;
    float4 ends = below(float4(p, p - radius * arcMiddle));
    return (ends.x - ends.z) * (ends.y - ends.w) + besideArc(p, radius)
        + besideArc(p.yx, radius.yx);
}

// A rounded rectangle blurred by a Gaussian: the rectangle's own blur, which is
// exact, less what each corner takes from it. Only pixels near a corner pay for
// one. `scale` takes pixels to deviations, and then the units of the radii.
float shadowCoverage(float2 p, float4 rect, float4 radii, float4 scale) {
    float2 from = (p - rect.xy) * scale.xy;
    float2 to = (rect.zw - p) * scale.xy;
    float4 inside = below(float4(from, to));
    float2 within = inside.xy + inside.zw - 1;
    float covered = within.x * within.y - cornerLoss(from, radii.x * scale.zw)
        - cornerLoss(float2(to.x, from.y), radii.y * scale.zw)
        - cornerLoss(to, radii.z * scale.zw)
        - cornerLoss(float2(from.x, to.y), radii.w * scale.zw);
    return saturate(covered);
}

[shader("fragment")]
float4 shadowFragment(Quad quad) : SV_Target {
    return quad.color
        * shadowCoverage(quad.position.xy, quad.edges, quad.radii, quad.texels);
}

// MARK: - Materials

// What lies beneath a material goes down through halved sizes and back up. Each
// step averages samples around the pixel, `edges.xy` away along both diagonals.

float4 spot(Quad quad, float2 at, float2 size) {
    return sampled(clamp(at, quad.texels.xy, quad.texels.zw), size);
}

float4 diagonals(Quad quad, float2 at, float2 size) {
    float2 down = quad.edges.xy;
    float2 up = float2(down.x, -down.y);
    return spot(quad, at - down, size) + spot(quad, at + down, size)
        + spot(quad, at - up, size) + spot(quad, at + up, size);
}

[shader("fragment")]
float4 descendFragment(Quad quad) : SV_Target {
    float2 at = quad.texel(quad.position.xy);
    float2 size = imageSize();
    return (4 * spot(quad, at, size) + diagonals(quad, at, size)) / 8;
}

float4 ascended(Quad quad) {
    float2 at = quad.texel(quad.position.xy);
    float2 size = imageSize();
    float2 across = float2(2 * quad.edges.x, 0);
    float2 down = float2(0, 2 * quad.edges.y);
    float4 straight = spot(quad, at - across, size) + spot(quad, at + across, size)
        + spot(quad, at - down, size) + spot(quad, at + down, size);
    return (straight + 2 * diagonals(quad, at, size)) / 12;
}

[shader("fragment")]
float4 ascendFragment(Quad quad) : SV_Target { return ascended(quad); }

// The side of the threshold map, a power of two.
[[vk::constant_id(2)]] const int noiseSize = 1;

float threshold(int2 pixel) { return noise.Load(int3(pixel & (noiseSize - 1), 0)).r; }

// The last step, with what makes it a material: saturation, a grain that stays
// where it is on the display, the tint above it and the opacity of it all.
[shader("fragment")]
float4 glassFragment(Quad quad) : SV_Target {
    float2 p = quad.position.xy;
    float4 color = ascended(quad);
    float light = dot(color.rgb, float3(0.213, 0.715, 0.072));
    color.rgb = light + (color.rgb - light) * quad.edges.z;
    color.rgb += (threshold(int2(p)) - 0.5) * quad.row.w * color.a;
    if (has(uint(quad.column.w), isLimited)) color.rgb = clamp(color.rgb, 0, color.a);
    color = quad.color + color * (1 - quad.color.a);
    return color * (quad.edges.w * roundedRectCoverage(p, quad.mask, quad.radii));
}

// MARK: - Clear blurs

// A Gaussian an application chose. What lies beneath is halved until the
// Gaussian is narrow, takes one pass along each axis, and is enlarged again.

[shader("fragment")]
float4 halveFragment(Quad quad) : SV_Target {
    return diagonals(quad, quad.texel(quad.position.xy), imageSize()) / 4;
}

[shader("fragment")]
float4 gaussianFragment(Quad quad) : SV_Target {
    float2 at = quad.texel(quad.position.xy);
    float2 size = imageSize();
    // How far away each pair of samples lies, and its weight.
    float2 pairs[7] = {
        quad.edges.zw, quad.mask.xy, quad.mask.zw, quad.radii.xy, quad.radii.zw,
        quad.color.xy, quad.color.zw
    };
    float4 sum = quad.row.w * spot(quad, at, size);
    for (int i = 0; i < 7 && pairs[i].y > 0; ++i) {
        float2 away = quad.edges.xy * pairs[i].x;
        sum += pairs[i].y * (spot(quad, at - away, size) + spot(quad, at + away, size));
    }
    return sum;
}

// The last step: a cubic B-spline over the four nearest pixels along each axis,
// which the linear filter blends two at a time.
[shader("fragment")]
float4 enlargeFragment(Quad quad) : SV_Target {
    float2 p = quad.position.xy;
    float2 at = quad.texel(p) - 0.5;
    float2 before = floor(at);
    float2 t = at - before;
    float2 rest = 1 - t;
    float2 second = (4 + t * t * (3 * t - 6)) / 6;
    float2 last = t * t * t / 6;
    float2 low = rest * rest * rest / 6 + second;
    float2 high = 1 - low;
    float2 near = before - 0.5 + second / low;
    float2 far = before + 1.5 + last / high;
    float2 size = imageSize();
    float4 color = low.y * (low.x * spot(quad, near, size)
            + high.x * spot(quad, float2(far.x, near.y), size))
        + high.y * (low.x * spot(quad, float2(near.x, far.y), size)
            + high.x * spot(quad, far, size));
    return color * quad.color * roundedRectCoverage(p, quad.mask, quad.radii);
}

// MARK: - Styled rectangles

struct Styled {
    float4 position : SV_Position;
    nointerpolation float4 rect : RECT;
    nointerpolation float4 radii : RADII;
    nointerpolation float4 widths : WIDTHS;
    nointerpolation float4 background : BACKGROUND;
    nointerpolation float4 top : TOP;
    nointerpolation float4 right : RIGHT;
    nointerpolation float4 bottom : BOTTOM;
    nointerpolation float4 left : LEFT;
};

[shader("vertex")]
Styled styledVertex(
    uint id : SV_VulkanVertexID, [[vk::location(0)]] float4 area : AREA,
    [[vk::location(1)]] float4 rect : RECT, [[vk::location(2)]] float4 radii : RADII,
    [[vk::location(3)]] float4 widths : WIDTHS,
    [[vk::location(4)]] float4 background : BACKGROUND, [[vk::location(5)]] float4 top : TOP,
    [[vk::location(6)]] float4 right : RIGHT, [[vk::location(7)]] float4 bottom : BOTTOM,
    [[vk::location(8)]] float4 left : LEFT) {
    return { place(id, area), rect, radii, widths, background, top, right, bottom, left };
}

// The border's color at p, between the rounded rectangle and the one its widths
// leave inside. A pixel takes the color of the edge it lies shallowest in,
// measured as a fraction of that edge's width: the CSS corner split along the
// line from the outer to the inner corner.
float4 border(Styled style, float2 p, float outer) {
    float4 widths = style.widths;
    if (all(widths <= 0)) return 0;
    // Widths go from the top clockwise.
    float4 inside = style.rect + float4(widths.w, widths.x, -widths.y, -widths.z);
    float inner = 0;
    if (all(inside.zw > inside.xy)) {
        float4 radii = max(
            style.radii
                - max(
                    float4(widths.x, widths.x, widths.z, widths.z),
                    float4(widths.w, widths.y, widths.y, widths.w)),
            0);
        inner = roundedRectCoverage(p, inside, radii);
    }
    // How deep the pixel is into each edge's band, in that band's widths.
    float4 into = float4(
        p.y - style.rect.y, style.rect.z - p.x, style.rect.w - p.y, p.x - style.rect.x);
    float4 depth = select(widths > 0, into / max(widths, 1e-6), 1e9);
    float shallowest = min(min(depth.x, depth.y), min(depth.z, depth.w));
    // A pixel-wide blend across each corner seam.
    float4 weight = saturate(1 - (depth - shallowest) * max(widths, 1));
    float4 color = style.top * weight.x + style.right * weight.y + style.bottom * weight.z
        + style.left * weight.w;
    return color / (weight.x + weight.y + weight.z + weight.w) * (outer * (1 - inner));
}

[shader("fragment")]
float4 styledFragment(Styled style) : SV_Target {
    float2 p = style.position.xy;
    float outer = roundedRectCoverage(p, style.rect, style.radii);
    float4 above = border(style, p, outer);
    return above + style.background * outer * (1 - above.a);
}

#ifndef WEBGPU
// MARK: - Conversion

// `FinalPassParameters` describes the steps. A pipeline knows those that stay
// the same for as long as a display's colors do: this can draw every pixel of
// the display, and asking each time made that slower.
[[vk::constant_id(0)]] const uint encoding = 0;
[[vk::constant_id(1)]] const bool hasRamp = false;

float encodePQ(float v) {
    float p = pow(max(v, 0), 0.1593017578125);
    return pow((0.8359375 + 18.8515625 * p) / (1 + 18.6875 * p), 78.84375);
}

float encodeHLG(float v) {
    v = max(v, 0);
    return v <= 1.0 / 12
        ? sqrt(3 * v) : 0.17883277 * log(12 * v - 0.28466892) + 0.55991073;
}

// Each channel through its own column of a table of `size` entries in a row.
float3 looked(Sampler2D<float4> table, float size, float3 v) {
    float3 at = (saturate(v) * (size - 1) + 0.5) / size;
    return float3(
        table.SampleLevel(float2(at.r, 0.5), 0).r, table.SampleLevel(float2(at.g, 0.5), 0).g,
        table.SampleLevel(float2(at.b, 0.5), 0).b);
}

// Red along each row, a row per green, blue in successive blocks.
float3 corner(float3 i) {
    return cube.Load(int3(int(i.r + i.b * pass.cubeSize), int(i.g), 0)).rgb;
}

float3 tetrahedral(float3 v) {
    float3 p = saturate(v) * (pass.cubeSize - 1);
    float3 i = min(floor(p), pass.cubeSize - 2);
    float3 f = p - i;
    float3 c000 = corner(i);
    float3 c111 = corner(i + 1);
    if (f.r > f.g) {
        if (f.g > f.b) {
            return c000 * (1 - f.r) + corner(i + float3(1, 0, 0)) * (f.r - f.g)
                + corner(i + float3(1, 1, 0)) * (f.g - f.b) + c111 * f.b;
        } else if (f.r > f.b) {
            return c000 * (1 - f.r) + corner(i + float3(1, 0, 0)) * (f.r - f.b)
                + corner(i + float3(1, 0, 1)) * (f.b - f.g) + c111 * f.g;
        }
        return c000 * (1 - f.b) + corner(i + float3(0, 0, 1)) * (f.b - f.r)
            + corner(i + float3(1, 0, 1)) * (f.r - f.g) + c111 * f.g;
    }
    if (f.b > f.g) {
        return c000 * (1 - f.b) + corner(i + float3(0, 0, 1)) * (f.b - f.g)
            + corner(i + float3(0, 1, 1)) * (f.g - f.r) + c111 * f.r;
    } else if (f.b > f.r) {
        return c000 * (1 - f.g) + corner(i + float3(0, 1, 0)) * (f.g - f.b)
            + corner(i + float3(0, 1, 1)) * (f.b - f.r) + c111 * f.r;
    }
    return c000 * (1 - f.g) + corner(i + float3(0, 1, 0)) * (f.g - f.r)
        + corner(i + float3(1, 1, 0)) * (f.r - f.b) + c111 * f.b;
}

[shader("fragment")]
float4 convertFragment(Quad quad) : SV_Target {
    float2 p = quad.position.xy;
    int2 texel = int2(clamp(quad.texel(p), quad.texels.xy, quad.texels.zw));
    float3 composed = image.Load(int3(texel, 0)).rgb;
    float3 light = float3(
        decodeSRGB(composed.r), decodeSRGB(composed.g), decodeSRGB(composed.b));
    float3 color = max(
        float3(dot(pass.red.xyz, light), dot(pass.green.xyz, light), dot(pass.blue.xyz, light)),
        0);
    float largest = max(color.r, max(color.g, color.b));
    if (largest > pass.knee) {
        float span = pass.headroom - pass.knee;
        float mapped = span > 0
            ? pass.knee + span * (1 - exp(-(largest - pass.knee) / span)) : pass.headroom;
        color *= mapped / largest;
    }
    float3 encoded;
    if (encoding == 0) {
        encoded = float3(encodeSRGB(color.r), encodeSRGB(color.g), encodeSRGB(color.b));
    } else if (encoding == 1) {
        encoded = pow(color, 1 / pass.exponent);
    } else if (encoding == 2) {
        color *= pass.exponent;
        encoded = float3(encodePQ(color.r), encodePQ(color.g), encodePQ(color.b));
    } else if (encoding == 3) {
        color *= pass.exponent;
        encoded = float3(encodeHLG(color.r), encodeHLG(color.g), encodeHLG(color.b));
    } else if (encoding == 4) {
        encoded = looked(curve, pass.curveSize, color);
    } else {
        encoded = tetrahedral(
            float3(encodeSRGB(color.r), encodeSRGB(color.g), encodeSRGB(color.b)));
    }
    if (hasRamp) encoded = looked(ramp, pass.rampSize, encoded);
    int2 pixel = int2(p);
    float3 dither = float3(
        threshold(pixel), threshold(pixel + int2(21, 37)), threshold(pixel + int2(43, 11)));
    return float4(encoded + (dither - 0.5) / pass.levels, 1);
}
#endif
