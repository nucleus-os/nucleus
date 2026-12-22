// One import for GPU programming, math, profiling and the native backend.

@_exported public import GPUCore
@_exported public import GPUMath
@_exported public import GPUProfile

#if canImport(Metal)
@_exported public import GPUMetal
#elseif os(Linux) || os(Android)
@_exported public import GPUVulkan
#elseif os(Windows)
@_exported public import GPUD3D12
#elseif arch(wasm32)
@_exported public import GPUWebGPU
#endif
