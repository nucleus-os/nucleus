// Kernels and stages the GPU tests run, compiled at device creation (`.source`).

let testShaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params { uint count; uint mul; uint add; uint pad; };

    kernel void scale_add(device uint* data [[buffer(0)]], constant Params& p [[buffer(1)]],
                          uint id [[thread_position_in_grid]]) {
        if (id < p.count) data[id] = data[id] * p.mul + p.add;
    }

    kernel void iota(device uint* data [[buffer(0)]], constant uint& count [[buffer(1)]],
                     uint id [[thread_position_in_grid]]) {
        if (id < count) data[id] = id;
    }

    kernel void reverse_copy(device const uint* src [[buffer(0)]], constant uint& count [[buffer(1)]],
                             device uint* dst [[buffer(2)]], uint id [[thread_position_in_grid]]) {
        if (id < count) dst[id] = src[count - 1 - id];
    }

    /// One thread: the threadgroup grid that covers `count` threads in groups of 64.
    kernel void write_dispatch_args(device uint* args [[buffer(0)]], constant uint& count [[buffer(1)]],
                                    uint id [[thread_position_in_grid]]) {
        if (id == 0) { args[0] = (count + 63) / 64; args[1] = 1; args[2] = 1; }
    }

    /// Sums a span of constants into data[0] (array constants).
    kernel void sum_constants(device uint* data [[buffer(0)]], constant uint* values [[buffer(1)]],
                              constant uint& count [[buffer(2)]], uint id [[thread_position_in_grid]]) {
        if (id == 0) { uint s = 0; for (uint i = 0; i < count; i++) s += values[i]; data[0] = s; }
    }

    struct VOut { float4 position [[position]]; };

    vertex VOut fullscreen(uint vid [[vertex_id]]) {
        float2 uv = float2((vid << 1) & 2, vid & 2);
        VOut o;
        o.position = float4(uv * 2 - 1, 0, 1);
        return o;
    }

    struct Color { float4 value; };
    fragment float4 solid(constant Color& c [[buffer(0)]]) { return c.value; }

    using TriangleMesh = metal::mesh<VOut, void, 3, 1, topology::triangle>;
    [[mesh]] void fullscreen_mesh(TriangleMesh m, uint lid [[thread_index_in_threadgroup]]) {
        if (lid < 3) {
            float2 uv = float2((lid << 1) & 2, lid & 2);
            VOut v;
            v.position = float4(uv * 2 - 1, 0, 1);
            m.set_vertex(lid, v);
            m.set_index(lid, lid);
        }
        if (lid == 0) m.set_primitive_count(1);
    }

    kernel void read_texture(texture2d<float, access::read> tex [[texture(0)]], device float4* out [[buffer(0)]],
                             uint2 id [[thread_position_in_grid]]) {
        if (id.x < tex.get_width() && id.y < tex.get_height()) out[id.y * tex.get_width() + id.x] = tex.read(id);
    }

    struct TexTable { array<texture2d<float>, 4> t; };
    constexpr sampler point_s(address::clamp_to_edge, filter::nearest);

    /// out[i] = texel (0, 0) of table entry i.
    kernel void read_table(constant TexTable& tt [[buffer(0)]], device float4* out [[buffer(1)]],
                           uint id [[thread_position_in_grid]]) {
        if (id < 4) out[id] = tt.t[id].sample(point_s, float2(0.5));
    }

    kernel void sample_with(texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]], device float4* out [[buffer(0)]],
                            uint id [[thread_position_in_grid]]) {
        if (id == 0) out[0] = tex.sample(s, float2(0.5));
    }
    """

/// Raster-state tests (GPU layer additions): positioned vertices, depth and cube readback.
let rasterShaders =
    testShaders + """
        /// Vertices from a buffer of clip-space positions.
        vertex VOut positioned(uint vid [[vertex_id]], constant float4* positions [[buffer(0)]]) {
            VOut o;
            o.position = positions[vid];
            return o;
        }

        kernel void read_depth(depth2d<float, access::read> depth [[texture(0)]], device float* out [[buffer(0)]],
                               uint2 id [[thread_position_in_grid]]) {
            if (id.x < depth.get_width() && id.y < depth.get_height()) out[id.y * depth.get_width() + id.x] = depth.read(id);
        }

        constexpr sampler cube_s(address::clamp_to_edge, filter::nearest, mip_filter::nearest);

        /// out[f] = the colour at the centre of face f, mip `mip`.
        kernel void read_cube(texturecube<float> cube [[texture(0)]], constant uint& mip [[buffer(0)]],
                              device float4* out [[buffer(1)]], uint f [[thread_position_in_grid]]) {
            const float3 directions[6] = { float3(1, 0, 0), float3(-1, 0, 0), float3(0, 1, 0),
                                           float3(0, -1, 0), float3(0, 0, 1), float3(0, 0, -1) };
            if (f < 6) out[f] = cube.sample(cube_s, directions[f], level(float(mip)));
        }
        """

let metalFXShaders = """
    #include <metal_stdlib>
    using namespace metal;

    /// Fills the upscaler's inputs: a constant colour, far depth, no motion.
    kernel void fx_inputs(texture2d<float, access::write> color [[texture(0)]],
                          texture2d<float, access::write> depth [[texture(1)]],
                          texture2d<float, access::write> motion [[texture(2)]],
                          constant float4& value [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        if (id.x >= color.get_width() || id.y >= color.get_height()) return;
        color.write(value, id);
        depth.write(float4(0), id);
        motion.write(float4(0), id);
    }
    """
