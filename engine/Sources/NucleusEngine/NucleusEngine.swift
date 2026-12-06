// The Nucleus engine's public product: one import for a game. Each module
// remains importable on its own; this re-exports them as one surface.
// EngineShaderTypes is the renderer's contract with its shaders, not game API:
// its C structures (`View`, `Light`, …) would shadow the game's own names.

@_exported public import EngineGPU
@_exported public import EngineMath
@_exported public import EngineProfile

#if canImport(Metal)
@_exported public import EngineGPUMetal
@_exported public import EngineShaders
#endif
