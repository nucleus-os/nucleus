import FramePlanningTestSupport
import NucleusGraphics
import RenderModel
import Testing

@testable import FrameExecution
@testable import FramePlanning

/// Graphite and the native composer each take a material through its steps and
/// give it its look, as a scalar reference does.
@Suite struct MaterialPixelTests {
    typealias Case = MaterialReference.Case

    private static func plan(_ test: Case) -> FramePlan {
        var plan = FramePlan(
            FrameInfo(width: UInt32(test.width), height: UInt32(test.height)))
        for fill in test.ground { plan.appendFillQuad(fill) }
        for material in test.materials { plan.appendBackdropExecSpec(material) }
        return plan
    }

    private func withComparison(_ body: (EncoderComparison) throws -> Void) throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "MaterialPixelTests", labelPasses: true
        ) { gpu, context, recorder in
            let report = try requireValue(gpu.instance.validation, "no Vulkan validation")
            try body(unsafe EncoderComparison(gpu, context, recorder))
            #expect(report.errorCount == 0)
        }
    }

    /// The largest distance between a channel of `shown` and `wanted`, both
    /// from 0 to 255, and where it is.
    private static func difference(
        _ shown: [UInt8], _ wanted: [SIMD4<Double>], channels: Int = 4
    ) -> (largest: Double, pixel: Int) {
        var result = (largest: 0.0, pixel: 0)
        for (pixel, color) in wanted.enumerated() {
            for channel in 0..<channels {
                let apart = abs(Double(shown[pixel * 4 + channel]) - color[channel])
                // What is no number was made with a pixel nobody drew.
                if apart > result.largest || apart.isNaN { result = (apart, pixel) }
            }
        }
        return result
    }

    private static func check(
        _ shown: [UInt8], _ wanted: [SIMD4<Double>], within tolerance: Double, width: Int,
        channels: Int = 4, _ name: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let (largest, pixel) = difference(shown, wanted, channels: channels)
        #expect(
            largest <= tolerance,
            """
            \(name) is \(largest) off at \(pixel % width), \(pixel / width): \
            \(shown[(pixel * 4)..<(pixel * 4 + 4)]) for \(wanted[pixel])
            """, sourceLocation: sourceLocation)
    }

    @Test func gpuHeadless_aMaterialIsWhatTheReferenceMakesOfIt() throws {
        try withComparison { comparison in
            for test in MaterialReference.cases {
                let plan = Self.plan(test)
                let expected = test.colors
                for encoder in EncoderComparison.Encoder.allCases {
                    let shown = try comparison.pixels(
                        of: plan, by: encoder,
                        route: test.isExtended ? .converted(FinalPassTests.sRGB8) : .direct,
                        on: test.output, named: "material-\(test.name)")
                    Self.check(
                        shown, expected, within: test.tolerance, width: test.width,
                        "\(test.name) by \(encoder)")
                }
            }
        }
    }

    /// The native composer's steps come out as the Gaussian that was asked for.
    /// Skia has steps of its own, which come close to it.
    @Test func gpuHeadless_aClearBlurIsItsGaussian() throws {
        try withComparison { comparison in
            for test in MaterialReference.clear {
                let expected = test.colors
                for encoder in EncoderComparison.Encoder.allCases {
                    let shown = try comparison.pixels(
                        of: Self.plan(test), by: encoder,
                        route: test.isExtended ? .converted(FinalPassTests.sRGB8) : .direct,
                        on: test.output, named: "material-\(test.name)")
                    Self.check(
                        shown, expected, within: encoder == .vulkan ? test.tolerance : 6,
                        width: test.width,
                        "\(test.name) by \(encoder)")
                }
            }
        }
    }

    /// The images on the way hold what the reference's do, down to the half
    /// size that the output keeps.
    @Test func gpuHeadless_everyStepIsWhatTheReferenceMakesOfIt() throws {
        try withComparison { comparison in
            for test in MaterialReference.blurred {
                _ = try comparison.pixels(of: Self.plan(test), by: .vulkan, on: test.output)
                let blur = test.materials[0].blur
                let images = KawaseReference.images(
                    of: test.beneath, levels: blur.levels, offset: Double(blur.offset))
                for (resource, image) in comparison.levels {
                    // The steps that led there, each of which rounds once and
                    // filters once.
                    guard let steps = KawaseReference.index(of: resource, levels: blur.levels)
                    else { continue }
                    let wanted = images[steps]
                    try requireTrue(
                        image.width == Int32(wanted.width) && image.height == Int32(wanted.height),
                        "\(resource) has another size")
                    Self.check(
                        try comparison.pixels(of: image), wanted.pixels.map { $0 * 255 },
                        within: Double(steps), width: wanted.width,
                        "\(resource) of \(test.name)")
                }
            }
        }
    }

    /// Nothing is lost or gained of one color, however far it goes.
    @Test func gpuHeadless_oneColorStaysAsItIs() throws {
        try withComparison { comparison in
            let test = MaterialReference.flat
            for encoder in EncoderComparison.Encoder.allCases {
                let shown = try comparison.pixels(
                    of: Self.plan(test), by: encoder, on: test.output)
                Self.check(
                    shown, test.colors, within: 0.5, width: test.width,
                    "\(test.name) by \(encoder)")
            }
        }
    }

    /// The grain is the threshold map's, whose pixels are the output's. It
    /// lies still while a material moves over it, and takes nothing from the
    /// lightness.
    @Test func gpuHeadless_theGrainStaysWhereItIs() throws {
        let test = MaterialReference.flat
        let thresholds = BlueNoise.thresholds
        try withComparison { comparison in
            for encoder in EncoderComparison.Encoder.allCases {
                for x: Float in [5, 6, 11] {
                    var material = test.materials[0]
                    material.region.x = x
                    material.shape = .rect((x, 4, 80, 55))
                    material.noise = 0.05
                    var plan = FramePlan(FrameInfo(width: 96, height: 64))
                    for fill in test.ground { plan.appendFillQuad(fill) }
                    plan.appendBackdropExecSpec(material)
                    let shown = try comparison.pixels(of: plan, by: encoder)
                    var expected = test.colors
                    for y in 4..<59 {
                        for x in Int(x)..<Int(x) + 80 {
                            let threshold = Double(
                                thresholds[y % BlueNoise.size * BlueNoise.size + x % BlueNoise.size]
                            )
                            let grain = (threshold - 0.5) * 0.05 * 255
                            expected[y * 96 + x] += SIMD4(grain, grain, grain, 0)
                        }
                    }
                    Self.check(
                        shown, expected, within: 0.75, width: 96, "at \(x) by \(encoder)")
                }
            }
        }
    }

    /// What shows through a material hangs on what lies still beneath it, not on
    /// where its edges are: as it glides over by parts of a pixel, only its rim
    /// changes, and on the way back every place looks as it did.
    @Test func gpuHeadless_aGlidingMaterialChangesAtItsRimAlone() throws {
        let test = try requireValue(
            MaterialReference.cases.first { $0.name == "tinted and fading" }, "no such case")
        let there = (0...9).map { Float($0) * 0.25 }
        try withComparison { comparison in
            for encoder in EncoderComparison.Encoder.allCases {
                func shown(at way: Float) throws -> [UInt8] {
                    var material = test.materials[0]
                    let (x, y) = (12 + way, 8 + way / 2)
                    material.region = PlanRect(x: x, y: y, w: 64, h: 44)
                    material.shape = .rrect(rect: (x, y, 64, 44), radii: (5, 5, 5, 5))
                    material.noise = 0.02
                    material.alpha = 1
                    var plan = FramePlan(FrameInfo(width: 96, height: 64))
                    for fill in test.ground { plan.appendFillQuad(fill) }
                    plan.appendBackdropExecSpec(material)
                    return try comparison.pixels(of: plan, by: encoder)
                }
                // Clear of the edges and corners at every place on the way.
                func middle(_ pixels: [UInt8]) -> [UInt8] {
                    (16..<46).flatMap { y in pixels[((y * 96 + 21) * 4)..<((y * 96 + 70) * 4)] }
                }
                let places = try there.map { try shown(at: $0) }
                for (way, place) in zip(there, places) {
                    #expect(
                        middle(place) == middle(places[0]),
                        "its middle changed at \(way) by \(encoder)")
                }
                #expect(places[0] != places[1], "its rim stood still by \(encoder)")
                for (way, place) in zip(there, places).reversed() {
                    #expect(
                        try shown(at: way) == place,
                        "it came back to \(way) looking different by \(encoder)")
                }
            }
        }
    }

    /// Both cut a material and a clear blur to their corners alike, and fade all
    /// of either, the tint too. Neither halves the source of so narrow a blur.
    @Test func gpuHeadless_bothEncodersCutAndFadeAlike() throws {
        try withComparison { comparison in
            let cases = MaterialReference.cases + MaterialReference.clear
            for name in ["tinted and fading", "squares, σ 2.0"] {
                let test = try requireValue(cases.first { $0.name == name }, "no \(name)")
                for alpha: Float in [1, 0.5, 0] {
                    var material = test.materials[0]
                    material.region = PlanRect(x: 12.4, y: 8.7, w: 61.3, h: 44.6)
                    material.shape = .rrect(
                        rect: (12.4, 8.7, 61.3, 44.6), radii: (14, 3, 0, 9.5))
                    if material.clearBlurSigma == nil { material.noise = 0.02 }
                    material.alpha = alpha
                    var plan = FramePlan(FrameInfo(width: 96, height: 64))
                    for fill in test.ground { plan.appendFillQuad(fill) }
                    let beneath = try comparison.pixels(of: plan, by: .vulkan)
                    plan.appendBackdropExecSpec(material)
                    let native = try comparison.pixels(of: plan, by: .vulkan)
                    let graphite = try comparison.pixels(of: plan, by: .graphite)
                    let largest = zip(native, graphite).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    #expect(largest <= 2, "\(name): \(largest) apart at \(alpha)")
                    #expect((native == beneath) == (alpha == 0), "\(name) at \(alpha)")
                }
            }
        }
    }
}
