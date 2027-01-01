internal import RenderModel
import SkiaGraphiteBridge
import Tracy

/// The SkSL programs that paintings use, by the handle of their source.
/// Compiling is the expensive half and depends on no uniforms, so each is
/// compiled once, and its uniforms are bound at every draw.
@safe package final class CompiledEffects {
    /// One that does not compile stays, so that it is not tried again.
    private var programs: [UInt64: bitmeadow.skia.RuntimeEffect] = [:]

    package init() {}

    /// The program of `source`; nil when it does not compile.
    func program(_ handle: UInt64, of source: RuntimeEffectSource) -> bitmeadow.skia.RuntimeEffect?
    {
        if let known = programs[handle] { return known.isValid() ? known : nil }
        let compile = Trace.beginZone("renderer.runtime_effect_compile")
        defer { compile.end() }
        let bytes = Array(source.sksl.utf8)
        let program = bitmeadow.skia.makeRuntimeEffect(bytes.span)
        programs[handle] = program
        return program.isValid() ? program : nil
    }

    /// The source of `handle` is gone.
    package func remove(_ handle: UInt64) { programs[handle] = nil }

    package func removeAll() { programs.removeAll() }
}
