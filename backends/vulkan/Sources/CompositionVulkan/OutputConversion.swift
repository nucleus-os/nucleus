#if os(Linux) || os(Android) || os(Windows)
package import FrameExecution

/// How one output's composition becomes its display's values: what the
/// conversion's shader reads, made once for as long as the output's color stays.
package final class OutputConversion {
    package let pipeline: OutputColorPipeline
    let constants: CompositionPipelines.Constants
    /// The tone curves, the cube, the gamma ramp and the threshold map.
    let tables: [CompositionImage]
    let binding: ImageBinding

    /// `make` makes the image of a table, or gives the one it has.
    init(
        _ pipeline: OutputColorPipeline, noise: CompositionImage, bindings: ImageBindings,
        _ make: (FinalPassParameters.Table) throws(CompositionError) -> CompositionImage
    ) throws(CompositionError) {
        let parameters = FinalPassParameters(pipeline)
        let curve = parameters.curveTable ?? .unused
        let cube = parameters.cubeTable ?? .unused
        let ramp = parameters.rampTable ?? .unused
        let tables = [try make(curve), try make(cube), try make(ramp), noise]
        binding = try bindings.bind(tables.map { $0.view.handle })
        self.tables = tables
        self.pipeline = pipeline
        let matrix = parameters.matrix
        func row(_ index: Int) -> SIMD4<Float> {
            SIMD4(matrix[index * 3], matrix[index * 3 + 1], matrix[index * 3 + 2], 0)
        }
        let program = parameters.program
        constants = CompositionPipelines.Constants(
            levels: parameters.levels, headroom: parameters.headroom, red: row(0), green: row(1),
            blue: row(2), encoding: program.encoding, exponent: program.value,
            knee: parameters.knee, curveSize: Float(curve.size), cubeSize: Float(cube.size),
            rampSize: Float(ramp.size))
    }
}
#endif
