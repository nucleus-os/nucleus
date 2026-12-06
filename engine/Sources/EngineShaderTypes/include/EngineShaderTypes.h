// Every structure that both the CPU and the shaders read: uniforms, instances, vertices,
// clusters, materials, lights, probes and cull parameters. The MSL sources include this header
// (through common.h and v3.h); Swift imports it as the EngineShaderTypes module, so both sides share
// one definition and one layout by construction (Homo Infinitus Homo Infinitus docs/SWIFT_PORT.md, decision 8).
//
// The "mirror of hi_…" notes name the Rust structs that still copy these layouts by hand until
// the cutover (phase 6). Every size is asserted here, under both the Metal and the Clang
// compiler, against the sizes those Rust mirrors have.
//
// Types: engine_float4 / engine_float2 / engine_uint4 are MSL vectors on the GPU and Clang ext_vector_type
// on the CPU (Swift SIMD4<Float>, SIMD2<Float>, SIMD4<UInt32>); engine_float4x4 is four float4
// columns; engine_packed_float3 is three tightly packed floats (12 bytes, 4-byte aligned).
#pragma once

#ifdef __METAL_VERSION__
#include <metal_stdlib>
typedef metal::float4 engine_float4;
typedef metal::float2 engine_float2;
typedef metal::uint4 engine_uint4;
typedef uint engine_uint;
typedef metal::float4x4 engine_float4x4;
typedef metal::packed_float3 engine_packed_float3;
#define ENGINE_ASSERT_SIZE(T, n) static_assert(sizeof(struct T) == (n), #T " layout")
#else
#include <stdint.h>
typedef float engine_float4 __attribute__((ext_vector_type(4)));
typedef float engine_float2 __attribute__((ext_vector_type(2)));
typedef uint32_t engine_uint4 __attribute__((ext_vector_type(4)));
typedef uint32_t engine_uint;
typedef struct { engine_float4 columns[4]; } engine_float4x4;
typedef struct { float x, y, z; } engine_packed_float3;
#ifdef __cplusplus
#define ENGINE_ASSERT_SIZE(T, n) static_assert(sizeof(struct T) == (n), #T " layout")
#else
#define ENGINE_ASSERT_SIZE(T, n) _Static_assert(sizeof(struct T) == (n), #T " layout")
#endif
#endif

struct FrameUniforms {
    engine_float4x4 view_proj;
    engine_float4x4 inv_view_proj;
    engine_float4x4 prev_view_proj;
    engine_float4 cam_pos;      // xyz, w = time (s)
    engine_float4 jitter;       // xy = current subpixel jitter (pixels), zw = unused
    engine_float4 resolution;   // render w, h, 1/w, 1/h
    engine_uint4  world_dims;   // bricks x, y, z; w = frame index
    engine_float4 sun_dir;      // xyz towards sun, w = angular radius
    engine_float4 sun_color;    // rgb radiance, w = ambient scale
    engine_float4 sky_zenith;   // rgb, w = sky kind
    engine_float4 sky_horizon;  // rgb, w = exposure
    engine_float4 ground;       // rgb, w = bloom strength
    engine_float4 fog_color;    // rgb, w = density
    engine_float4 fog_params;   // x = height falloff, y = base height, zw = unused
    engine_float4 grade_lift;   // rgb, w = saturation
    engine_float4 grade_gamma;  // rgb, w = contrast
    engine_float4 grade_gain;   // rgb, w = vignette
    engine_float4 output_size;  // output w, h, 1/w, 1/h
    engine_float4 sunmap_center; // xyz = centre of the sun shadow-map plane, w = half extent
    engine_float4 sunmap_t;      // xyz = map x axis, w = map resolution
    engine_float4 sunmap_b;      // xyz = map y axis, w = unused
    engine_float4 post_params;   // x = fog max distance, y = chromatic aberration, z = grain, w = TAA blend
    engine_float4 world_params;  // x = fine voxels per design unit (distances below are in fine voxels)
    engine_float4 prev_cam_pos;  // xyz = previous frame's camera position
    engine_float4 flv_origin;    // fine light volume: xyz origin (fine voxels), w = cell size (0 = off)
    engine_float4 flv_dims;      // fine light volume dimensions (cells)
    engine_float4 probe_center;  // baked reflection probe: xyz centre (fine voxels), w = 1 if present
    engine_float4 char_light;    // character light (meshes + instances only): rgb, w = rim strength
    engine_float4 char_dir;      // xyz = direction towards the character light
};
ENGINE_ASSERT_SIZE(FrameUniforms, 608);

struct View {                 // mirror of hi_render::v3::ViewUniforms
    engine_float4x4 view_proj;       // camera-relative, unjittered
    engine_float4x4 inv_view_proj;
    engine_float4x4 prev_view_proj;  // previous frame's, re-expressed relative to this frame's camera
    engine_float4 origin;            // xyz = zone origin − camera (m), w = time (s)
    engine_float4 jitter;            // xy = sub-pixel jitter (pixels, y down)
    engine_float4 resolution;        // w, h, 1/w, 1/h
    engine_float4 sun_dir;           // towards the sun, w = angular radius
    engine_float4 sun_color;         // rgb × intensity (engine units: diffuse = albedo × E, no 1/π)
    engine_float4 sky_zenith;
    engine_float4 sky_horizon;
    engine_float4 sky_ground;
    engine_float4 sky_sh[9];         // L2 SH of sky irradiance / π (engine diffuse units)
    engine_uint4 flags;              // x = debug mask, y = frame, z = ENGINE_DEBUG_VIEW, w = bit 0: SSR on, bit 1: GTAO on, bit 2: emitters
};
ENGINE_ASSERT_SIZE(View, 480);

struct CsmV3 {                // mirror of hi_render::v3::CsmV3
    engine_float4x4 vp[4];           // camera-relative position → cascade clip (orthographic, depth 0..1)
    engine_float4 splits;            // far distance of each cascade (m)
    engine_float4 normal_offset;     // per cascade (m)
    engine_float4 depth_bias;        // per cascade (depth units)
};
ENGINE_ASSERT_SIZE(CsmV3, 304);

struct ProbeU {               // mirror of hi_render::v3::ProbeUniforms
    engine_float4 origin;            // xyz = probe (0,0,0), zone-local; w = spacing
    engine_uint4 dims;               // xyz, w = enabled
    engine_uint4 atlas;              // tiles per row, texels per side, atlas width, height
    engine_float4 params;            // x = max distance, y = 1 / tiles per row
};
ENGINE_ASSERT_SIZE(ProbeU, 64);

struct LightV3 {              // mirror of hi_render::v3::GpuLight
    engine_float4 pos_range;         // xyz zone-local, w = range
    engine_float4 color_kind;        // rgb intensity (engine units), w = 0 point, 1 spot, 2 surface
    engine_float4 dir_cos;           // spot axis / surface normal, w = spot cos(outer)
    engine_float4 params;            // x = spot smoothstep width (cosine), y = radius² (near-field softening)
};
ENGINE_ASSERT_SIZE(LightV3, 64);

struct ShadowFaceV3 {         // mirror of hi_render::v3::ShadowFace
    engine_float4x4 vp;              // light-relative position → clip (depth 0..1)
    engine_float4 rect;              // xy = atlas uv origin, z = uv size, w = texel footprint per metre
};
ENGINE_ASSERT_SIZE(ShadowFaceV3, 80);

struct ReflProbeV3 {          // mirror of hi_render::v3::ReflProbeGpu (zone-local)
    engine_float4 pos;               // capture position
    engine_float4 bmin, bmax;        // parallax box = where it applies
};
ENGINE_ASSERT_SIZE(ReflProbeV3, 48);

struct LightGridU {           // mirror of hi_render::v3::LightGridUniforms
    engine_float4 origin;            // xyz zone-local, w = cell size
    engine_uint4 dims;               // xyz, w = light count
};
ENGINE_ASSERT_SIZE(LightGridU, 32);

struct EmitterV3 {            // mirror of hi_render::v3::GpuEmitter
    engine_float4 pos_radius;        // xyz zone-local, w = radius² (near-field softening)
    engine_float4 normal_vis;        // xyz = emitting side's normal, w = visibility tile
    engine_float4 intensity;         // rgb (engine units, as hi_bake::Light)
    engine_float4 axis;              // xyz = a segment light's half-extent (zero: a disk)
};
ENGINE_ASSERT_SIZE(EmitterV3, 64);

struct EmitterU {             // mirror of hi_render::v3::EmitterUniforms
    engine_float4 origin;            // grid origin (zone-local), w = cell size
    engine_uint4 dims;               // xyz, w = emitter count
    engine_uint4 atlas;              // visibility tiles per row, texels per side, atlas width, height
    engine_float4 params;            // x = range (hi_bake::EMITTER_RANGE), y = 1 / tiles per row
};
ENGINE_ASSERT_SIZE(EmitterU, 64);

struct FogU {                 // mirror of hi_render::fog::FogUniforms
    engine_float4 medium;            // x = extinction at the reference height (1/m), y = reference height
                              // (camera-relative), z = 1 / falloff (0: uniform), w = HG anisotropy g
    engine_float4 albedo;            // rgb = single-scattering albedo, w = 1: fog on
    engine_float4 bmin;              // the medium's box (camera-relative)
    engine_float4 bmax;
    engine_float4 grid;              // x = first slice boundary (m), y = log2(far / x), z = slices, w = tile (px)
    engine_uint4 dims;               // froxels x, y, z
    engine_float4 fwd;               // camera forward (view depth = dot(p, fwd))
};
ENGINE_ASSERT_SIZE(FogU, 112);

struct TVertex {              // mirror of hi_asset::TVertex (32 bytes)
    engine_packed_float3 pos;
    float u;
    float v;
    engine_uint normal;              // octahedral, 2 × snorm16 (vtx_unoct)
    engine_uint tangent;             // octahedral, 2 × snorm16 (MikkTSpace, as Blender bakes against)
    float tangent_w;          // bitangent = cross(normal, tangent) × w: up the texture image
};
ENGINE_ASSERT_SIZE(TVertex, 32);

struct TMaterial {            // mirror of hi_asset::TMaterial
    engine_float4 base_color;
    engine_float4 emissive;
    engine_float4 params;            // metallic, roughness, normal scale, occlusion strength
    engine_uint4 tex;                // base colour, metal-roughness, normal, emissive (0xFFFFFFFF = none)
    engine_uint4 tex2;               // occlusion, alpha mode, alpha cutoff bits, flags
};
ENGINE_ASSERT_SIZE(TMaterial, 80);

struct GpuCluster {           // mirror of hi_asset::cluster::GpuCluster (80 bytes)
    engine_float4 sphere;
    engine_float4 self_lod;
    engine_float4 parent_lod;
    engine_float2 errors;
    engine_uint vertex_offset;
    engine_uint triangle_offset;
    engine_uint counts;              // vertices | triangles << 8
    engine_uint material;
    engine_uint depth;
    engine_uint flags;               // bit 0: masked / double-sided bin
};
ENGINE_ASSERT_SIZE(GpuCluster, 80);

struct TInstance {            // mirror of hi_render::textured::TInstance (zone-local)
    engine_float4x4 model;
    engine_uint4 info;
    engine_float4 sphere;
};
ENGINE_ASSERT_SIZE(TInstance, 96);

struct TCullParams {          // mirror of hi_render::textured::TCullParams
    engine_uint first_cluster, cluster_count, first_instance, instance_count;
    float lod_scale;
    engine_uint mode;                // bit 0: occlusion, bit 1: shadow pass, bit 2: bin (object path)
    float znear;
    engine_uint cap;
    engine_float4 lod_cam;           // unused here: LOD is measured from the camera (the origin)
    engine_float4x4 cull_vp;         // camera-relative frustum to cull against
};
ENGINE_ASSERT_SIZE(TCullParams, 112);

struct TDrawC { engine_uint4 info; };   // x = first list entry of the bin, y = capacity
ENGINE_ASSERT_SIZE(TDrawC, 16);

struct TaaU {                 // mirror of hi_render::TaaUniforms
    engine_float4 params;            // x = 1: reset history, y = minimum blend when still, z = when moving,
                              // w = 1: also write out_scene (else the history is the scene image)
};
ENGINE_ASSERT_SIZE(TaaU, 16);

struct SsrU {                 // mirror of hi_render::ssr::SsrUniforms
    engine_float4 prev_jitter;       // xy = previous frame's jitter (pixels), z = thickness (m), w = thickness / view depth
    engine_uint4 info;               // x = max traversal steps, y = bit 0: history valid
};
ENGINE_ASSERT_SIZE(SsrU, 32);

struct GtaoU {                    // mirror of hi_render::gtao::GtaoUniforms
    engine_float4x4 view;                // world → view rotation (right-handed, −z forward)
    engine_float4 proj;                  // x = tan(fov_x / 2), y = tan(fov_y / 2), z = pixels per metre at 1 m depth, w = near plane (m)
    engine_float4 params;                // x = radius (m), y = falloff range (fraction of the radius), z = max radius (px)
    engine_uint4 info;                   // xy = render size, zw = pyramid size (mip 0, padded to 16)
    engine_float4 emit;                  // x = emitted luminance above which a surface doesn't occlude
};
ENGINE_ASSERT_SIZE(GtaoU, 128);

struct BloomParams { engine_float4 p; }; // x = threshold, y = is first level, z = upsample weight
ENGINE_ASSERT_SIZE(BloomParams, 16);
