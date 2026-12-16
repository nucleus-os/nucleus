// One import for GPU programming, math, profiling and the native backend.

@_exported public import GPUCore
@_exported public import GPUMath
@_exported public import GPUProfile

#if canImport(Metal)
@_exported public import GPUMetal
#elseif os(Linux)
@_exported public import GPUVulkan
#endif
