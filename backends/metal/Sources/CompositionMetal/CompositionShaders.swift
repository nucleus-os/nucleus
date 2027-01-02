// The Metal layout of FrameDraws. Only position varies across an instance.
// The original mapping and mask survive every split of a draw.
//
// A pixel gets the number of its record and reads the record itself. The GPU
// hands a fragment its inputs one component at a time, and over a window that
// took far longer than what the pixel does with them.
enum CompositionShaders {
    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct Quad {
            float4 area, edges, mask, radii, color, texels, column, row;
        };
        struct Styled {
            float4 area, rect, radii, widths, background, top, right, bottom, left;
        };
        struct Vertex {
            float4 position [[position]];
            uint record [[flat]];
        };
        float4 place(uint id, float4 area, float2 scale) {
            float2 p((id & 1) ? area.z : area.x, (id & 2) ? area.w : area.y);
            return float4(p * scale + float2(-1, 1), 0, 1);
        }
        vertex Vertex quadVertex(uint id [[vertex_id]], uint i [[instance_id]],
                                 const device Quad* data [[buffer(0)]],
                                 constant float2& scale [[buffer(1)]]) {
            return { place(id, data[i].area, scale), i };
        }
        vertex Vertex styledVertex(uint id [[vertex_id]], uint i [[instance_id]],
                                   const device Styled* data [[buffer(0)]],
                                   constant float2& scale [[buffer(1)]]) {
            return { place(id, data[i].area, scale), i };
        }

        // All four arcs matter. An asymmetric radius can reach past the midpoint.
        float outside(float2 p, float4 rect, float4 radii) {
            float4 beyond(rect.xy - p, p - rect.zw);
            float sides = max(max(beyond.x, beyond.y), max(beyond.z, beyond.w));
            float4 x = beyond.xzzx + radii, y = beyond.yyww + radii;
            float4 arcs = select(float4(sides), sqrt(x*x + y*y) - radii, min(x,y) > 0);
            return max(sides, max(max(arcs.x, arcs.y), max(arcs.z, arcs.w)));
        }
        // Most pixels lie between the corners, away from any edge. The arcs would
        // cost them more than all else that is done for them.
        float rounded(float2 p, float4 rect, float4 radii) {
            float2 within = min(p - rect.xy, rect.zw - p);
            float reach = max(max(radii.x, radii.y), max(radii.z, radii.w));
            if (within.x >= 0.5f && within.y >= max(reach, 0.5f)) return 1;
            return saturate(0.5f - outside(p, rect, radii));
        }
        float overlap(float2 p, float4 rect) {
            float2 amount = saturate(min(p + 0.5f, rect.zw) - max(p - 0.5f, rect.xy));
            return amount.x * amount.y;
        }

        enum Features : uint {
            image = 1, exact = 2, edges = 4, mask = 8, tint = 16, hollow = 32, limited = 64
        };
        constexpr sampler linearFilter(coord::pixel, address::clamp_to_edge, filter::linear);
        // A record is a `const device Quad*` that each pixel looks up, or a
        // `constant Quad*` that a whole draw shares.
        template <typename Record> float2 mapped(Record q, float2 pixel) {
            float3 p(pixel, 1);
            return float2(dot(q->column.xyz, p), dot(q->row.xyz, p));
        }
        template <typename Record> float coverage(Record q, float2 pixel, uint flags) {
            float amount = (flags & edges) ? overlap(pixel, q->edges) : 1;
            if (flags & mask) amount *= rounded(pixel, q->mask, q->radii);
            return amount;
        }
        // The GPU blends in the precision of the color it is given, so one that
        // blends is a half4. A half cannot hold every color a clear can, though,
        // and a repair that replaces pixels has to round as the clear did.
        template <typename Color, typename Record>
        Color shaded(Record q, float2 pixel, texture2d<half> src) {
            uint flags = uint(q->column.w);
            Color color = Color(q->color);
            if (flags & image) {
                float4 texels = q->texels;
                float2 p = clamp(mapped(q, pixel), texels.xy, texels.zw);
                half4 sample = (flags & exact) ? src.read(uint2(p)) : src.sample(linearFilter, p);
                color *= Color((flags & tint) ? sample.aaaa : sample);
            }
            if (flags & (edges | mask)) color *= Color(coverage(q, pixel, flags));
            return color;
        }
        fragment half4 quadFragment(Vertex v [[stage_in]],
                                    const device Quad* data [[buffer(1)]],
                                    texture2d<half> src [[texture(0)]]) {
            return shaded<half4>(data + v.record, v.position.xy, src);
        }
        fragment float4 quadReplacingFragment(Vertex v [[stage_in]],
                                              const device Quad* data [[buffer(1)]],
                                              texture2d<half> src [[texture(0)]]) {
            return shaded<float4>(data + v.record, v.position.xy, src);
        }
        fragment half4 loneFragment(float4 at [[position]], constant Quad& q [[buffer(1)]],
                                    texture2d<half> src [[texture(0)]]) {
            return shaded<half4>(&q, at.xy, src);
        }
        fragment float4 loneReplacingFragment(float4 at [[position]],
                                              constant Quad& q [[buffer(1)]],
                                              texture2d<half> src [[texture(0)]]) {
            return shaded<float4>(&q, at.xy, src);
        }
        fragment half4 fillFragment(constant Quad& q [[buffer(1)]]) { return half4(q.color); }
        fragment float4 fillReplacingFragment(constant Quad& q [[buffer(1)]]) { return q.color; }

        // Pixels of an image as they are, moved by whole ones.
        struct Moved {
            float4 position [[position]];
            int2 by [[flat]];
        };
        vertex Moved copyVertex(uint id [[vertex_id]], uint i [[instance_id]],
                                const device Quad* data [[buffer(0)]],
                                constant float2& scale [[buffer(1)]]) {
            const device Quad& q = data[i];
            return { place(id, q.area, scale), int2(q.column.z, q.row.z) };
        }
        struct Glyph {
            int2 origin;
            ushort4 atlas;
        };
        vertex Moved glyphVertex(uint id [[vertex_id]], uint i [[instance_id]],
                                 const device Glyph* data [[buffer(0)]],
                                 constant float2& scale [[buffer(1)]]) {
            Glyph g = data[i];
            float4 area = float4(float2(g.origin), float2(g.origin + int2(g.atlas.zw)));
            return { place(id, area, scale), int2(g.atlas.xy) - g.origin };
        }
        fragment half4 copyFragment(Moved v [[stage_in]], texture2d<half> src [[texture(0)]]) {
            return src.read(uint2(int2(v.position.xy) + v.by));
        }

        // Takes what an image holds to the premultiplied colors of the working
        // space, which these are already.
        struct OwnColors {
            float4 shown(float4 held) const { return held; }
        };
        // Pair adjacent tent weights into one bilinear lookup in each direction.
        template <typename Record, typename Colors>
        float4 averaged(Record q, Colors colors, float2 pixel, texture2d<float> src) {
            float4 column = q->column, row = q->row, texels = q->texels;
            float2 center = mapped(q, pixel);
            float2 ratio = abs(float2(column.x, row.x)) + abs(float2(column.y, row.y));
            if (all(ratio <= 1)) {
                return colors.shown(src.sample(linearFilter, clamp(center, texels.xy, texels.zw)));
            }
            float2 reach = clamp(ratio, 1.f, 4.f);
            float2 first = floor(center - reach + 0.5f) + 0.5f;
            float4 sum = 0;
            float total = 0;
            for (int j = 0; j < 4; ++j) {
                float y = first.y + 2*j;
                float2 wy = max(1 - abs(float2(y, y+1) - center.y) / reach.y, 0.f);
                float h = wy.x + wy.y;
                if (h <= 0) continue;
                for (int i = 0; i < 4; ++i) {
                    float x = first.x + 2*i;
                    float2 wx = max(1 - abs(float2(x, x+1) - center.x) / reach.x, 0.f);
                    float w = wx.x + wx.y;
                    if (w <= 0) continue;
                    float2 at(x + wx.y / w, y + wy.y / h);
                    float4 held = src.sample(linearFilter, clamp(at, texels.xy, texels.zw));
                    sum += colors.shown(held) * (w*h);
                    total += w*h;
                }
            }
            return sum / total;
        }
        fragment float4 shrunkFragment(Vertex v [[stage_in]],
                                       const device Quad* data [[buffer(1)]],
                                       texture2d<float> src [[texture(0)]]) {
            const device Quad* q = data + v.record;
            float2 p = v.position.xy;
            return averaged(q, OwnColors(), p, src) * q->color
                * coverage(q, p, uint(q->column.w));
        }

        // A client's image whose colors are not the working space's. The record
        // ends with a `ColorDecoding` as it lies in memory.
        struct Decoded {
            Quad quad;
            float4 curve, rest, red, green, blue;
        };
        enum Steps : uint {
            dividesColor = 1, converts = 2, dividesLight = 4, isPQ = 8, isHLG = 16
        };
        vertex Vertex decodedVertex(uint id [[vertex_id]], uint i [[instance_id]],
                                    const device Decoded* data [[buffer(0)]],
                                    constant float2& scale [[buffer(1)]]) {
            return { place(id, data[i].quad.area, scale), i };
        }
        // Every curve goes on below zero as it does above.
        float3 light(constant Decoded& d, uint steps, float3 color) {
            float3 v = abs(color), l;
            if (steps & isPQ) {
                float3 root = pow(v, 1 / 78.84375f);
                l = pow(max(root - 0.8359375f, 0.f) / (18.8515625f - 18.6875f*root),
                        1 / 0.1593017578125f);
            } else if (steps & isHLG) {
                l = select((exp((v - 0.55991073f) / 0.17883277f) + 0.28466892f) / 12, v*v / 3,
                           v <= 0.5f);
            } else {
                l = select(pow(max(d.curve.y*v + d.curve.z, 0.f), d.curve.x) + d.rest.y,
                           d.curve.w*v + d.rest.z, v < d.rest.x);
            }
            l *= select(float3(1), float3(-1), color < 0);
            if ((steps & isHLG) && d.curve.x != 0) {
                float luminance = dot(l, float3(d.red.w, d.green.w, d.blue.w));
                l *= sign(luminance) * pow(abs(luminance), d.curve.x);
            }
            return l;
        }
        struct DecodedColors {
            constant Decoded& d;
            float4 shown(float4 held) const {
                uint steps = uint(d.rest.w);
                float share = held.a > 0 ? 1 / held.a : 0;
                float3 color = held.rgb;
                if (steps & dividesColor) color *= share;
                if (steps & converts) {
                    float3 l = light(d, steps, color);
                    l = float3(dot(d.red.xyz, l), dot(d.green.xyz, l), dot(d.blue.xyz, l));
                    if (steps & dividesLight) l *= share;
                    float3 v = abs(l);
                    v = select(1.055f * pow(v, 1/2.4f) - 0.055f, v * 12.92f, v <= 0.0031308f);
                    color = v * select(float3(1), float3(-1), l < 0);
                }
                return float4(color * held.a, held.a);
            }
        };
        fragment float4 decodedFragment(float4 position [[position]],
                                        constant Decoded& d [[buffer(1)]],
                                        texture2d<float> src [[texture(0)]]) {
            constant Quad* q = &d.quad;
            float2 p = position.xy;
            uint flags = uint(q->column.w);
            DecodedColors colors{d};
            float4 shown = (flags & exact)
                ? colors.shown(src.read(uint2(clamp(mapped(q, p), q->texels.xy, q->texels.zw))))
                : averaged(q, colors, p, src);
            return shown * q->color * coverage(q, p, flags);
        }

        float shape(float2 p, float4 rect, float radius, float2 column, float2 row) {
            if (radius <= 0) {
                float2 pixels = 1.f / float2(length(column), length(row));
                return overlap(p * pixels, rect * pixels.xyxy);
            }
            float2 d = p - (rect.xy + rect.zw) * 0.5f;
            float2 q = abs(d) - (rect.zw - rect.xy) * 0.5f + radius;
            float2 away = all(q > 0) ? normalize(q) : (q.x > q.y ? float2(1, 0) : float2(0, 1));
            away *= select(float2(1), float2(-1), d < 0);
            return saturate(0.5f - outside(p, rect, float4(radius))
                            / length(away.x * column + away.y * row));
        }
        fragment float4 shapeFragment(Vertex v [[stage_in]],
                                      const device Quad* data [[buffer(1)]],
                                      texture2d<float> src [[texture(0)]]) {
            const device Quad& q = data[v.record];
            float4 column = q.column, row = q.row, outer = q.edges, texels = q.texels;
            uint flags = uint(column.w);
            float2 at = mapped(&q, v.position.xy);
            float amount = shape(at, outer, row.w, column.xy, row.xy);
            if (flags & hollow) {
                float inner = max(row.w - (texels.x - outer.x), 0.f);
                amount = max(amount - shape(at, texels, inner, column.xy, row.xy), 0.f);
            }
            if (flags & mask) amount *= rounded(v.position.xy, q.mask, q.radii);
            float4 color = q.color;
            if (flags & image) {
                float2 p = clamp(at, texels.xy, texels.zw);
                float4 sample = (flags & exact) ? src.read(uint2(p)) : src.sample(linearFilter, p);
                color *= (flags & tint) ? sample.aaaa : sample;
            }
            return color * amount;
        }

        // How far from a point, in deviations of the blur, a shape matters to it.
        constant float blurReach = 3.5f;
        // The part of a corner's radius before its arc leans by 45 degrees.
        constant float arcMiddle = 0.29289322f;
        // Gauss-Legendre steps between -1 and 1: these and their negatives.
        constant float4 arcSteps(0.18343464f, 0.52553241f, 0.79666648f, 0.96028986f);
        constant float4 arcWeights(0.36268378f, 0.31370665f, 0.22238103f, 0.10122854f);

        // A shadow is all polynomials, which take half as long where a product
        // and a sum may become one step. One pipeline alone draws shadows, so a
        // repair still rounds as the whole did.

        // The share of a Gaussian of deviation one that lies below t (Abramowitz
        // and Stegun 7.1.28). Past eight deviations nothing is left to tell apart.
        float4 below(float4 t) {
            #pragma METAL fp math_mode(fast)
            float4 a = min(abs(t), 8.f) * 0.70710678f;
            float4 p = 1 + a * (0.0705230784f + a * (0.0422820123f + a * (0.0092705272f
                + a * (0.0001520143f + a * (0.0002765672f + a * 0.0000430638f)))));
            p *= p;
            p *= p;
            p *= p;
            p *= p;
            float4 tail = 0.5f / p;
            return select(1 - tail, tail, t < 0);
        }
        // What a corner's arc takes away beside the side p.x is measured from,
        // where it leans by less than 45 degrees and so changes slowly.
        float besideArc(float2 p, float2 radius) {
            #pragma METAL fp math_mode(fast)
            float first = clamp(p.y - blurReach, radius.y * arcMiddle, radius.y);
            float last = clamp(p.y + blurReach, radius.y * arcMiddle, radius.y);
            float middle = (first + last) * 0.5f, reach = (last - first) * 0.5f;
            if (reach <= 0) return 0;
            float4 whole = below(float4(p.x));
            float sum = 0;
            for (int side = -1; side <= 1; side += 2) {
                float4 at = middle + arcSteps * (reach * side);
                float4 up = 1 - at / radius.y;
                float4 gap = radius.x * (1 - sqrt(max(1 - up * up, 0.f)));
                float4 away = p.y - at;
                sum += dot(arcWeights, exp(-0.5f * away * away) * (whole - below(p.x - gap)));
            }
            return sum * reach * 0.39894228f;
        }
        // How much less a rounded corner covers at p than a square one. p goes
        // inward from the corner. All of it is in deviations of the blur.
        float cornerLoss(float2 p, float2 radius) {
            #pragma METAL fp math_mode(fast)
            float2 past = p - radius;
            if (radius.x <= 0 || min(p.x, p.y) <= -blurReach || max(past.x, past.y) >= blurReach)
                return 0;
            float4 ends = below(float4(p, p - radius * arcMiddle));
            return (ends.x - ends.z) * (ends.y - ends.w) + besideArc(p, radius)
                + besideArc(p.yx, radius.yx);
        }
        // The rectangle's own blur, which is exact, less what each corner takes
        // from it. Only pixels near a corner pay for one.
        fragment half4 shadowFragment(Vertex v [[stage_in]],
                                      const device Quad* data [[buffer(1)]]) {
            #pragma METAL fp math_mode(fast)
            const device Quad& q = data[v.record];
            float4 rect = q.edges, radii = q.radii, scale = q.texels;
            float2 p = v.position.xy;
            float2 from = (p - rect.xy) * scale.xy, to = (rect.zw - p) * scale.xy;
            float4 inside = below(float4(from, to));
            float2 within = inside.xy + inside.zw - 1;
            float covered = within.x * within.y - cornerLoss(from, radii.x * scale.zw)
                - cornerLoss(float2(to.x, from.y), radii.y * scale.zw)
                - cornerLoss(to, radii.z * scale.zw)
                - cornerLoss(float2(from.x, to.y), radii.w * scale.zw);
            return half4(q.color * saturate(covered));
        }
        fragment float4 styledFragment(Vertex v [[stage_in]],
                                       const device Styled* data [[buffer(1)]]) {
            const device Styled& s = data[v.record];
            float2 p = v.position.xy;
            float4 rect = s.rect, radii = s.radii, widths = s.widths, background = s.background;
            float outer = rounded(p, rect, radii);
            if (all(widths <= 0)) return background * outer;
            float4 inside = rect + float4(widths.w, widths.x, -widths.y, -widths.z);
            float4 innerRadii = max(radii - max(widths.xxzz, widths.wyyw), 0.f);
            float inner = all(inside.zw > inside.xy) ? rounded(p, inside, innerRadii) : 0;
            float4 into(p.y - rect.y, rect.z - p.x, rect.w - p.y, p.x - rect.x);
            float4 depth = select(float4(1e9f), into / max(widths, 1e-6f), widths > 0);
            float least = min(min(depth.x, depth.y), min(depth.z, depth.w));
            float4 w = saturate(1 - (depth - least) * max(widths, 1.f));
            float4 above = (s.top*w.x + s.right*w.y + s.bottom*w.z + s.left*w.w)
                         * (outer * (1 - inner) / (w.x+w.y+w.z+w.w));
            return above + background * outer * (1 - above.a);
        }

        // The steps of a material's blur. A record's edges begin with how far the
        // diagonal samples lie from the pixel. Strict math made the last step
        // half as long again. As with shadows, one pipeline alone draws each.
        //
        // All but the last step fill part of an image and blend nothing, so a
        // kernel writes each from the center of the same pixels a draw would
        // cover. A blur's steps then share one encoder.
        using Filled = texture2d<half, access::write>;
        uint2 stepped(constant Quad& q, uint2 place) { return uint2(q.area.xy) + place; }
        half4 spot(constant Quad& q, texture2d<half> src, float2 at) {
            #pragma METAL fp math_mode(fast)
            return src.sample(linearFilter, clamp(at, q.texels.xy, q.texels.zw));
        }
        half4 diagonals(constant Quad& q, texture2d<half> src, float2 at) {
            #pragma METAL fp math_mode(fast)
            float2 down = q.edges.xy, up(down.x, -down.y);
            return spot(q, src, at - down) + spot(q, src, at + down)
                 + spot(q, src, at - up) + spot(q, src, at + up);
        }
        float4 ascended(constant Quad& q, texture2d<half> src, float2 pixel) {
            #pragma METAL fp math_mode(fast)
            float2 at = mapped(&q, pixel), across(2*q.edges.x, 0), down(0, 2*q.edges.y);
            half4 straight = spot(q, src, at - across) + spot(q, src, at + across)
                           + spot(q, src, at - down) + spot(q, src, at + down);
            return (float4(straight) + 2*float4(diagonals(q, src, at))) / 12;
        }
        kernel void descendStep(uint2 place [[thread_position_in_grid]],
                                constant Quad& q [[buffer(1)]],
                                texture2d<half> src [[texture(0)]],
                                Filled filled [[texture(1)]]) {
            #pragma METAL fp math_mode(fast)
            uint2 pixel = stepped(q, place);
            float2 at = mapped(&q, float2(pixel) + 0.5f);
            filled.write(
                half4((4*float4(spot(q, src, at)) + float4(diagonals(q, src, at))) / 8), pixel);
        }
        kernel void ascendStep(uint2 place [[thread_position_in_grid]],
                               constant Quad& q [[buffer(1)]],
                               texture2d<half> src [[texture(0)]],
                               Filled filled [[texture(1)]]) {
            uint2 pixel = stepped(q, place);
            filled.write(half4(ascended(q, src, float2(pixel) + 0.5f)), pixel);
        }
        // The last step, with what makes it a material: saturation, a grain that
        // stays where it is on the display, the tint above it and the opacity of
        // it all.
        fragment half4 glassFragment(float4 position [[position]], constant Quad& q [[buffer(1)]],
                                     texture2d<half> src [[texture(0)]],
                                     texture2d<float> noise [[texture(4)]]) {
            #pragma METAL fp math_mode(fast)
            float4 color = ascended(q, src, position.xy);
            float light = dot(color.rgb, float3(0.213f, 0.715f, 0.072f));
            color.rgb = light + (color.rgb - light) * q.edges.z;
            uint side = noise.get_width() - 1;
            color.rgb += (noise.read(uint2(position.xy) & side).r - 0.5f) * q.row.w * color.a;
            if (uint(q.column.w) & limited) color.rgb = clamp(color.rgb, 0.f, color.a);
            color = q.color + color * (1 - q.color.a);
            return half4(color * (q.edges.w * rounded(position.xy, q.mask, q.radii)));
        }

        // A Gaussian an application chose. What lies beneath is halved until the
        // Gaussian is narrow, takes one pass along each axis, and is enlarged
        // again.
        kernel void halveStep(uint2 place [[thread_position_in_grid]],
                              constant Quad& q [[buffer(1)]],
                              texture2d<half> src [[texture(0)]],
                              Filled filled [[texture(1)]]) {
            #pragma METAL fp math_mode(fast)
            uint2 pixel = stepped(q, place);
            float2 at = mapped(&q, float2(pixel) + 0.5f);
            filled.write(half4(float4(diagonals(q, src, at)) / 4), pixel);
        }
        kernel void gaussianStep(uint2 place [[thread_position_in_grid]],
                                 constant Quad& q [[buffer(1)]],
                                 texture2d<half> src [[texture(0)]],
                                 Filled filled [[texture(1)]]) {
            #pragma METAL fp math_mode(fast)
            uint2 pixel = stepped(q, place);
            float2 at = mapped(&q, float2(pixel) + 0.5f);
            // How far away each pair of samples lies, and its weight.
            const float2 pairs[7] = { q.edges.zw, q.mask.xy, q.mask.zw, q.radii.xy, q.radii.zw,
                                      q.color.xy, q.color.zw };
            float4 sum = q.row.w * float4(spot(q, src, at));
            for (int i = 0; i < 7 && pairs[i].y > 0; ++i) {
                float2 away = q.edges.xy * pairs[i].x;
                sum += pairs[i].y * float4(spot(q, src, at - away) + spot(q, src, at + away));
            }
            filled.write(half4(sum), pixel);
        }
        // The last step: a cubic B-spline over the four nearest pixels along each
        // axis, which the linear filter blends two at a time.
        fragment half4 enlargeFragment(float4 position [[position]],
                                       constant Quad& q [[buffer(1)]],
                                       texture2d<half> src [[texture(0)]]) {
            #pragma METAL fp math_mode(fast)
            float2 at = mapped(&q, position.xy) - 0.5f, before = floor(at);
            float2 t = at - before, rest = 1 - t;
            float2 second = (4 + t*t*(3*t - 6)) / 6, last = t*t*t / 6;
            float2 low = rest*rest*rest / 6 + second, high = 1 - low;
            float2 near = before - 0.5f + second/low, far = before + 1.5f + last/high;
            float4 color =
                low.y * (low.x * float4(spot(q, src, near))
                    + high.x * float4(spot(q, src, float2(far.x, near.y))))
                + high.y * (low.x * float4(spot(q, src, float2(near.x, far.y)))
                    + high.x * float4(spot(q, src, far)));
            return half4(color * q.color * rounded(position.xy, q.mask, q.radii));
        }

        """ + conversion
}
