// The library SwiftPM compiles loads on the device and exports the renderer's functions (the same
// 39 the Rust build's shaders.metallib exports).

#if canImport(Metal)
import EngineShaders
import Metal
import Testing

@Test func libraryLoadsWithEveryFunction() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let library = try device.makeLibrary(URL: ShaderLibrary.url)
    let names = Set(library.functionNames)
    #expect(names.count == 39)
    for name in ["v3_cull", "v3_resolve", "v3_os", "v3_ms_obj", "v3_fs", "bloom_down", "bloom_up"] {
        #expect(names.contains(name), "missing \(name)")
    }
}
#endif
