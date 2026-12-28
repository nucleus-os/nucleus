import FramePlanningTestSupport
import RenderModel
import Testing

@testable import FramePlanning

/// Graphite and the native composer each work a shadow out pixel by pixel,
/// with no image of it.
@Suite struct ShadowPixelTests {
    private static let output = EncoderComparison.output

    private static func plan(_ test: ShadowReference.Case) -> FramePlan {
        let ground = SIMD3<Float>(test.ground)
        var plan = FramePlan()
        plan.appendFillQuad(
            FillQuad(dst: PlanRect(output), color: (ground.x, ground.y, ground.z, 1)))
        for shadow in test.shadows { plan.appendShadowQuad(shadow) }
        return plan
    }

    private func withComparison(_ body: (EncoderComparison) throws -> Void) throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "ShadowPixelTests", labelPasses: true
        ) { gpu, context, recorder in
            let report = try requireValue(gpu.instance.validation, "no Vulkan validation")
            try body(unsafe EncoderComparison(gpu, context, recorder))
            #expect(report.errorCount == 0)
        }
    }

    @Test func gpuHeadless_aShadowIsItsShapeBlurred() throws {
        #expect(Self.output.width == ShadowReference.width)
        #expect(Self.output.height == ShadowReference.height)
        try withComparison { comparison in
            for test in ShadowReference.cases {
                let expected = test.colors
                for encoder in EncoderComparison.Encoder.allCases {
                    let shown = try comparison.pixels(
                        of: Self.plan(test), by: encoder, named: "shadow-\(test.name)")
                    var largest = (apart: 0.0, pixel: 0)
                    for (pixel, color) in expected.enumerated() {
                        for channel in 0..<3 {
                            let apart = abs(Double(shown[pixel * 4 + channel]) - color[channel])
                            if apart > largest.apart { largest = (apart, pixel) }
                        }
                    }
                    #expect(
                        largest.apart <= test.tolerance,
                        """
                        \(test.name) by \(encoder) is \(largest.apart) off at \
                        \(largest.pixel % ShadowReference.width), \
                        \(largest.pixel / ShadowReference.width): \
                        \(shown[(largest.pixel * 4)..<(largest.pixel * 4 + 4)]) for \
                        \(expected[largest.pixel])
                        """)
                }
            }
        }
    }

    /// However a repair cuts a shadow, and wherever its flat middle begins,
    /// each pixel comes out as it does in the whole.
    @Test func gpuHeadless_aRepairedShadowMatchesItWhole() throws {
        let repair = Region(rectangles: [
            RegionRect(x: 3, y: 5, width: 31, height: 27),
            RegionRect(x: 47, y: 11, width: 44, height: 49),
        ])
        try withComparison { comparison in
            for test in ShadowReference.cases {
                let plan = Self.plan(test)
                for encoder in EncoderComparison.Encoder.allCases {
                    let whole = try comparison.pixels(of: plan, by: encoder)
                    let repaired = try comparison.pixels(of: plan, by: encoder, repair: repair)
                    var wrong = 0
                    for area in repair.rectangles {
                        for y in area.y..<area.y + area.height {
                            for x in area.x..<area.x + area.width {
                                let at = Int(y * Self.output.width + x) * 4
                                if whole[at..<at + 4] != repaired[at..<at + 4] { wrong += 1 }
                            }
                        }
                    }
                    #expect(wrong == 0, "\(test.name) by \(encoder): \(wrong) pixels")
                }
            }
        }
    }
}
