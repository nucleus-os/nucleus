#if os(Linux) || os(Android) || os(Windows)
import FrameExecution

/// How one output's composition becomes its display's values: what the
/// conversion's shader reads, made once for as long as the output's color stays.
package final class OutputConversion {
    /// What its pipeline is made for.
    struct Steps: Hashable {
        /// As `FinalPassParameters.program` numbers it.
        let encoding: UInt32
        let hasRamp: Bool
        /// The side of the threshold map, a power of two.
        let noiseSize: Int32
    }

    let steps: Steps
    let constants: CompositionPipelines.Constants
    /// The tone curves, the cube, the gamma ramp and the threshold map.
    let tables: [CompositionImage]
    let binding: ImageBinding

    /// `make` makes the image of one of `tables`, which are those of
    /// `parameters`, or gives the one it has.
    init(
        _ parameters: FinalPassParameters, _ tables: FinalPassParameters.Tables,
        noise: CompositionImage, bindings: ImageBindings,
        _ make: (FinalPassParameters.Table) throws(CompositionError) -> CompositionImage
    ) throws(CompositionError) {
        let images = [
            try make(tables.curve), try make(tables.cube), try make(tables.ramp), noise,
        ]
        binding = try bindings.bind(images.map { $0.view.handle })
        self.tables = images
        let matrix = parameters.matrix
        func row(_ index: Int) -> SIMD4<Float> {
            SIMD4(matrix[index * 3], matrix[index * 3 + 1], matrix[index * 3 + 2], 0)
        }
        let program = parameters.program
        steps = Steps(
            encoding: UInt32(program.encoding), hasRamp: tables.ramp.size > 0,
            noiseSize: noise.width)
        constants = CompositionPipelines.Constants(
            levels: parameters.levels, headroom: parameters.headroom, red: row(0), green: row(1),
            blue: row(2), exponent: program.value, knee: parameters.knee,
            curveSize: Float(tables.curve.size), cubeSize: Float(tables.cube.size),
            rampSize: Float(tables.ramp.size))
    }
}
#endif
