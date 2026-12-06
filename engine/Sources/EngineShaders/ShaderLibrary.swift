// The engine's compiled shader library. SwiftPM compiles every `.metal` file in
// Shaders/ into the target's `default.metallib` resource, in this package's
// build and in a consumer's build of the published SDK alike. The headers they
// share live in ShaderHeaders/, outside the processed resources, and reach
// `EngineShaderTypes` by relative path.

#if canImport(Metal)
public import Foundation

public enum ShaderLibrary {
    /// Every kernel, vertex, fragment, object and mesh function in Shaders/.
    public static var url: URL {
        guard let url = Bundle.module.url(forResource: "default", withExtension: "metallib") else {
            preconditionFailure("default.metallib is missing from the EngineShaders bundle")
        }
        return url
    }
}
#endif
