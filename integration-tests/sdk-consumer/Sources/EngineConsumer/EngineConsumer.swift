// A game's first contact with the engine: one import, engine math, and on
// macOS the engine's shader library, which SwiftPM compiled from the published
// package's Metal sources in this package's own build.

#if canImport(Metal)
import Metal
#endif
import NucleusEngine

@main
struct EngineConsumer {
    static func main() throws {
        let view = Matrix4x4<Float>.lookAt(
            eye: SIMD3(0, 2, 5), target: SIMD3(0, 0, 0), up: SIMD3(0, 1, 0))
        precondition(view != .identity, "engine math produced an identity view matrix")
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("no Metal device")
        }
        let library = try device.makeLibrary(URL: ShaderLibrary.url)
        let functions = library.functionNames.count
        precondition(functions > 0, "the engine shader library exports no functions")
        print("NucleusEngine verified: \(functions) shader functions")
        #else
        print("NucleusEngine verified: engine math")
        #endif
    }
}
