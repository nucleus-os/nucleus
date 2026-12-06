// The CPU/GPU structures as Swift imports them: the sizes the Metal compiler and the Rust
// mirrors use (asserted in EngineShaderTypes.h too), GPU alignment, and the offsets of the fields
// that follow a non-float4 member, where a layout mismatch would first show.

import EngineShaderTypes
import Testing

private func layout<T>(_: T.Type) -> (size: Int, stride: Int, alignment: Int) {
    (MemoryLayout<T>.size, MemoryLayout<T>.stride, MemoryLayout<T>.alignment)
}

@Test func sizesMatchTheShaders() {
    #expect(layout(FrameUniforms.self) == (608, 608, 16))
    #expect(layout(View.self) == (480, 480, 16))
    #expect(layout(CsmV3.self) == (304, 304, 16))
    #expect(layout(ProbeU.self) == (64, 64, 16))
    #expect(layout(LightV3.self) == (64, 64, 16))
    #expect(layout(ShadowFaceV3.self) == (80, 80, 16))
    #expect(layout(ReflProbeV3.self) == (48, 48, 16))
    #expect(layout(LightGridU.self) == (32, 32, 16))
    #expect(layout(EmitterV3.self) == (64, 64, 16))
    #expect(layout(EmitterU.self) == (64, 64, 16))
    #expect(layout(FogU.self) == (112, 112, 16))
    #expect(layout(TVertex.self) == (32, 32, 4))
    #expect(layout(TMaterial.self) == (80, 80, 16))
    #expect(layout(GpuCluster.self) == (80, 80, 16))
    #expect(layout(TInstance.self) == (96, 96, 16))
    #expect(layout(TCullParams.self) == (112, 112, 16))
    #expect(layout(TDrawC.self) == (16, 16, 16))
    #expect(layout(TaaU.self) == (16, 16, 16))
    #expect(layout(SsrU.self) == (32, 32, 16))
    #expect(layout(GtaoU.self) == (128, 128, 16))
    #expect(layout(BloomParams.self) == (16, 16, 16))
}

@Test func offsetsAfterNonVectorMembers() {
    #expect(MemoryLayout<View>.offset(of: \.sky_sh) == 320)
    #expect(MemoryLayout<View>.offset(of: \.flags) == 464)
    #expect(MemoryLayout<TVertex>.offset(of: \.u) == 12)
    #expect(MemoryLayout<TVertex>.offset(of: \.tangent_w) == 28)
    #expect(MemoryLayout<GpuCluster>.offset(of: \.errors) == 48)
    #expect(MemoryLayout<GpuCluster>.offset(of: \.vertex_offset) == 56)
    #expect(MemoryLayout<GpuCluster>.offset(of: \.flags) == 76)
    #expect(MemoryLayout<TCullParams>.offset(of: \.lod_scale) == 16)
    #expect(MemoryLayout<TCullParams>.offset(of: \.lod_cam) == 32)
    #expect(MemoryLayout<TCullParams>.offset(of: \.cull_vp) == 48)
    #expect(MemoryLayout<CsmV3>.offset(of: \.splits) == 256)
    #expect(MemoryLayout<GtaoU>.offset(of: \.proj) == 64)
}

@Test func vectorsImportAsSIMD() {
    let light = LightV3(
        pos_range: SIMD4(1, 2, 3, 4), color_kind: .zero, dir_cos: .zero, params: .zero)
    #expect(light.pos_range.w == 4)
    let grid = LightGridU(origin: .zero, dims: SIMD4<UInt32>(1, 2, 3, 4))
    #expect(grid.dims.z == 3)
}
