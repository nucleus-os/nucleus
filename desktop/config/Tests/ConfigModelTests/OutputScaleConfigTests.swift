import BitmeadowConfig
import Testing

/// An output's configured scale is accepted from 0.25 to 8.
@Suite struct OutputScaleConfigTests {
    @Test func scalesOutsideTheRangeAreRejected() {
        for scale in [0.1, 0, -1, 9, Double.nan, Double.infinity] {
            var configuration = BitmeadowConfiguration.defaults
            configuration.outputs = [OutputConfig(name: "DP-1", scale: scale)]
            #expect(
                configuration.validate().map(\.keyPath) == [["outputs", "[0]", "scale"]],
                "\(scale)")
        }
    }

    @Test func scalesInTheRangeAreAccepted() {
        for scale in [0.25, 1, 1.25, 1.5, 1.75, 2, 8] {
            var configuration = BitmeadowConfiguration.defaults
            configuration.outputs = [OutputConfig(name: "DP-1", scale: scale)]
            #expect(configuration.validate().isEmpty, "\(scale)")
        }
    }
}
