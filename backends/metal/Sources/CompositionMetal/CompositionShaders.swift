// The Metal layout of FrameDraws. Only position varies across an instance.
// The original mapping and mask survive every split of a draw.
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
            float4 edges [[flat]], mask [[flat]], radii [[flat]], color [[flat]];
            float4 texels [[flat]], column [[flat]], row [[flat]];
        };
        struct StyleVertex {
            float4 position [[position]];
            float4 rect [[flat]], radii [[flat]], widths [[flat]], background [[flat]];
            float4 top [[flat]], right [[flat]], bottom [[flat]], left [[flat]];
        };
        float4 place(uint id, float4 area, float2 scale) {
            float2 p((id & 1) ? area.z : area.x, (id & 2) ? area.w : area.y);
            return float4(p * scale + float2(-1, 1), 0, 1);
        }
        vertex Vertex quadVertex(uint id [[vertex_id]], uint i [[instance_id]],
                                 const device Quad* data [[buffer(0)]],
                                 constant float2& scale [[buffer(1)]]) {
            Quad q = data[i];
            return { place(id, q.area, scale), q.edges, q.mask, q.radii, q.color,
                     q.texels, q.column, q.row };
        }
        vertex StyleVertex styledVertex(uint id [[vertex_id]], uint i [[instance_id]],
                                   const device Styled* data [[buffer(0)]],
                                   constant float2& scale [[buffer(1)]]) {
            Styled s = data[i];
            return { place(id, s.area, scale), s.rect, s.radii, s.widths, s.background,
                     s.top, s.right, s.bottom, s.left };
        }

        // All four arcs matter. An asymmetric radius can reach past the midpoint.
        float outside(float2 p, float4 rect, float4 radii) {
            float4 beyond(rect.xy - p, p - rect.zw);
            float sides = max(max(beyond.x, beyond.y), max(beyond.z, beyond.w));
            float4 x = beyond.xzzx + radii, y = beyond.yyww + radii;
            float4 arcs = select(float4(sides), sqrt(x*x + y*y) - radii, min(x,y) > 0);
            return max(sides, max(max(arcs.x, arcs.y), max(arcs.z, arcs.w)));
        }
        float rounded(float2 p, float4 rect, float4 radii) {
            return saturate(0.5f - outside(p, rect, radii));
        }
        float overlap(float2 p, float4 rect) {
            float2 amount = saturate(min(p + 0.5f, rect.zw) - max(p - 0.5f, rect.xy));
            return amount.x * amount.y;
        }

        enum Features : uint { image = 1, exact = 2, edges = 4, mask = 8, tint = 16, hollow = 32 };
        constexpr sampler linearFilter(coord::pixel, address::clamp_to_edge, filter::linear);
        float2 mapped(Vertex v) {
            float3 p(v.position.xy, 1);
            return float2(dot(v.column.xyz, p), dot(v.row.xyz, p));
        }
        float coverage(Vertex v, uint flags) {
            float amount = (flags & edges) ? overlap(v.position.xy, v.edges) : 1;
            if (flags & mask) amount *= rounded(v.position.xy, v.mask, v.radii);
            return amount;
        }
        fragment float4 quadFragment(Vertex v [[stage_in]], texture2d<float> src [[texture(0)]]) {
            uint flags = uint(v.column.w);
            float4 color = v.color;
            if (flags & image) {
                float2 p = clamp(mapped(v), v.texels.xy, v.texels.zw);
                float4 sample = (flags & exact) ? src.read(uint2(p)) : src.sample(linearFilter, p);
                color *= (flags & tint) ? sample.aaaa : sample;
            }
            return color * coverage(v, flags);
        }

        // Pair adjacent tent weights into one bilinear lookup in each direction.
        fragment float4 shrunkFragment(Vertex v [[stage_in]], texture2d<float> src [[texture(0)]]) {
            float2 center = mapped(v);
            float2 ratio = abs(float2(v.column.x, v.row.x)) + abs(float2(v.column.y, v.row.y));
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
                    sum += src.sample(linearFilter, clamp(at, v.texels.xy, v.texels.zw)) * (w*h);
                    total += w*h;
                }
            }
            return sum / total * v.color * coverage(v, uint(v.column.w));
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
        fragment float4 shapeFragment(Vertex v [[stage_in]], texture2d<float> src [[texture(0)]]) {
            uint flags = uint(v.column.w);
            float2 at = mapped(v);
            float amount = shape(at, v.edges, v.row.w, v.column.xy, v.row.xy);
            if (flags & hollow) {
                float inner = max(v.row.w - (v.texels.x - v.edges.x), 0.f);
                amount = max(amount - shape(at, v.texels, inner, v.column.xy, v.row.xy), 0.f);
            }
            if (flags & mask) amount *= rounded(v.position.xy, v.mask, v.radii);
            float4 color = v.color;
            if (flags & image) {
                float4 sample = src.sample(linearFilter, clamp(at, v.texels.xy, v.texels.zw));
                color *= (flags & tint) ? sample.aaaa : sample;
            }
            return color * amount;
        }
        fragment float4 styledFragment(StyleVertex v [[stage_in]]) {
            float2 p = v.position.xy;
            float4 rect = v.rect, radii = v.radii, widths = v.widths;
            float outer = rounded(p, rect, radii);
            if (all(widths <= 0)) return v.background * outer;
            float4 inside = rect + float4(widths.w, widths.x, -widths.y, -widths.z);
            float4 innerRadii = max(radii - max(widths.xxzz, widths.wyyw), 0.f);
            float inner = all(inside.zw > inside.xy) ? rounded(p, inside, innerRadii) : 0;
            float4 into(p.y - rect.y, rect.z - p.x, rect.w - p.y, p.x - rect.x);
            float4 depth = select(float4(1e9f), into / max(widths, 1e-6f), widths > 0);
            float least = min(min(depth.x, depth.y), min(depth.z, depth.w));
            float4 w = saturate(1 - (depth - least) * max(widths, 1.f));
            float4 above = (v.top*w.x + v.right*w.y + v.bottom*w.z + v.left*w.w)
                         * (outer * (1 - inner) / (w.x+w.y+w.z+w.w));
            return above + v.background * outer * (1 - above.a);
        }

        """ + conversion
}
