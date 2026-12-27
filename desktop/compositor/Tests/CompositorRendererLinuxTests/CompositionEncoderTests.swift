import CompositionVulkan
import FrameExecution
import NucleusGraphics
import RenderModel
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import FramePlanning

/// The native composer shows what Graphite does, and what each pixel of a
/// frame comes out as depends on nothing but the plan.
@Suite struct CompositionEncoderTests {
    private static let output = EncoderComparison.output
    private static let night = OutputColorPipeline(
        color: .sRGBDefault, nightLightKelvin: 3400, targetBits: 8)

    private static func window(
        _ x: Float, _ y: Float, w: Float = 60, h: Float = 42,
        src: PlanRect? = PlanRect(x: 2, y: 5, w: 60, h: 42), alpha: Float = 0.75
    ) -> TextureQuad {
        TextureQuad(
            role: .content, texture: EncoderComparison.client.handle,
            dst: PlanRect(x: x, y: y, w: w, h: h), src: src, alpha: alpha)
    }

    private static func fill(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: Float4, mask: RRectMask? = nil
    ) -> FillQuad {
        FillQuad(dst: PlanRect(x: x, y: y, w: w, h: h), color: color, maskRRect: mask)
    }

    private static func plan(_ build: (inout FramePlan) -> Void) -> FramePlan {
        var plan = FramePlan()
        build(&plan)
        return plan
    }

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        /// How far a byte may be from Graphite's. One allows for rounding, two
        /// for that of several layers. Where an edge crosses pixels the two
        /// estimate what it covers differently, and
        /// `gpuHeadless_coverageIsTheShareOfThePixelInside` says how well.
        let tolerance: Int
        let plan: FramePlan
        var testDescription: String { name }

        init(_ name: String, tolerance: Int = 1, _ build: (inout FramePlan) -> Void) {
            self.name = name
            self.tolerance = tolerance
            plan = CompositionEncoderTests.plan(build)
        }
    }

    private static func stack(_ plan: inout FramePlan) {
        plan.appendFillQuad(fill(0, 0, 96, 64, (0.25, 0.125, 0.375, 1)))
        plan.appendTextureQuad(window(-12, 3))
        plan.appendFillQuad(fill(14, 12, 24, 21, (0.75, 0.25, 0.125, 1)))
        plan.appendTextureQuad(window(32, 24))
        var front = window(14, 18)
        front.texture = EncoderComparison.other.handle
        plan.appendTextureQuad(front)
        plan.appendShadowQuad(
            .init(
                texture: EncoderComparison.shadow.handle, dst: PlanRect(x: 19, y: 5, w: 72, h: 56),
                src: PlanRect(x: 0, y: 0, w: 72, h: 56), alpha: 0.625))
        plan.appendTextureQuad(window(24, 10))
    }

    /// Whole pixels alone, so nothing is filtered or covered in part.
    private static let exact: [Case] = [
        Case("blend") { $0.appendTextureQuad(window(11, 8)) },
        Case("stack", tolerance: 2) { stack(&$0) },
        Case("replace", tolerance: 2) {
            stack(&$0)
            var front = window(14, 18)
            front.texture = EncoderComparison.other.handle
            front.blendMode = .src
            $0.appendTextureQuad(front)
        },
    ]

    /// Images that are scaled, turned or off the pixel grid, and shapes with
    /// edges inside pixels.
    private static let filtered: [Case] =
        [
            Case("enlarged") {
                $0.appendTextureQuad(window(4, 3, w: 88, h: 57, src: nil, alpha: 1))
            },
            Case("shrunk") {
                $0.appendTextureQuad(window(4, 3, w: 34, h: 23, src: nil, alpha: 1))
            },
            Case("fraction", tolerance: 24) {
                $0.appendTextureQuad(window(11.5, 8.25, alpha: 1))
            },
            Case("rounded fill", tolerance: 8) {
                let mask = RRectMask(
                    rect: PlanRect(x: 8, y: 6, w: 70, h: 50), radii: (4, 9, 16, 25))
                $0.appendFillQuad(fill(8, 6, 70, 50, (0.9, 0.4, 0.2, 1), mask: mask))
            },
            Case("rounded client", tolerance: 3) {
                var quad = window(8, 6, alpha: 1)
                quad.maskRRect = .init(rect: quad.dst, radii: (12, 12, 12, 12))
                $0.appendTextureQuad(quad)
            },
            Case("style") {
                $0.appendVisualStyle(
                    .init(
                        dst: PlanRect(x: 6, y: 5, w: 80, h: 52),
                        backgroundColor: (0.2, 0.6, 0.9, 0.8), borderWidths: (2, 5, 3, 7),
                        borderTopColor: (1, 0, 0, 1), borderRightColor: (0, 1, 0, 1),
                        borderBottomColor: (0, 0, 1, 0.5), borderLeftColor: (1, 1, 0, 1),
                        cornerRadii: (12, 6, 18, 0), alpha: 0.9))
            },
        ]
        + (UInt8(1)..<8).map { raw in
            let transform = BufferTransform(rawValue: raw)!
            return Case("transform \(raw)") {
                var quad = window(
                    20, 4, src: PlanRect(x: 6, y: 7, w: 40, h: 50), alpha: 1)
                quad.dst = PlanRect(
                    x: 20, y: 4, w: transform.swapsAxes ? 50 : 40, h: transform.swapsAxes ? 40 : 50)
                quad.transform = transform
                $0.appendTextureQuad(quad)
            }
        }

    /// Fragments that leave holes in the box around them.
    private static let repair = Region(rectangles: [
        RegionRect(x: 4, y: 6, width: 36, height: 34),
        RegionRect(x: 52, y: 16, width: 40, height: 43),
    ])

    private func withComparison(
        _ body: (EncoderComparison) throws -> Void
    ) throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Composition encoders", labelPasses: true
        ) { gpu, context, recorder in
            let report = try requireValue(gpu.instance.validation, "no Vulkan validation")
            try body(unsafe EncoderComparison(gpu, context, recorder))
            #expect(report.errorCount == 0)
        }
    }

    /// The largest difference of a byte, where it is, and how many differ by
    /// more than one.
    private static func difference(
        _ a: [UInt8], _ b: [UInt8]
    ) -> (largest: Int, x: Int, y: Int, count: Int) {
        var result = (largest: 0, x: 0, y: 0, count: 0)
        for index in a.indices {
            let difference = abs(Int(a[index]) - Int(b[index]))
            if difference > 1 { result.count += 1 }
            if difference > result.largest {
                result.largest = difference
                result.x = index / 4 % Int(output.width)
                result.y = index / 4 / Int(output.width)
            }
        }
        return result
    }

    @Test func gpuHeadless_nativeCompositionMatchesGraphite() throws {
        try withComparison { comparison in
            for route in [EncoderComparison.Route.direct, .converted(Self.night)] {
                for (index, test) in (Self.exact + Self.filtered).enumerated() {
                    // Either encoder goes first.
                    let order: [EncoderComparison.Encoder] =
                        index.isMultiple(of: 2) ? [.vulkan, .graphite] : [.graphite, .vulkan]
                    let name = route == .direct ? test.name : test.name + "-converted"
                    let shown = try order.map {
                        try comparison.pixels(of: test.plan, by: $0, route: route, named: name)
                    }
                    let difference = Self.difference(shown[0], shown[1])
                    #expect(
                        difference.largest <= test.tolerance,
                        "\(name) at \(difference.x), \(difference.y), \(difference.count) bytes")
                }
            }
        }
    }

    /// A shape covers as much of a pixel as lies inside it.
    @Test func gpuHeadless_coverageIsTheShareOfThePixelInside() throws {
        struct Shape {
            let rect: PlanRect
            let radii: Float4
            let isMask: Bool

            func contains(_ x: Float, _ y: Float) -> Bool {
                guard x >= rect.x, y >= rect.y, x < rect.x + rect.w, y < rect.y + rect.h
                else { return false }
                let left = x < rect.x + rect.w / 2
                let top = y < rect.y + rect.h / 2
                let radius =
                    top ? (left ? radii.0 : radii.1) : (left ? radii.3 : radii.2)
                let dx = radius - min(x - rect.x, rect.x + rect.w - x)
                let dy = radius - min(y - rect.y, rect.y + rect.h - y)
                return dx <= 0 || dy <= 0 || dx * dx + dy * dy <= radius * radius
            }
        }
        let shapes = [
            Shape(
                rect: PlanRect(x: 11.5, y: 8.25, w: 60, h: 42), radii: (0, 0, 0, 0), isMask: false),
            Shape(rect: PlanRect(x: 8, y: 6, w: 70, h: 50), radii: (4, 9, 16, 25), isMask: true),
            Shape(
                rect: PlanRect(x: 8.5, y: 6.25, w: 70, h: 50), radii: (12, 2, 1, 6), isMask: true),
        ]
        try withComparison { comparison in
            for (index, shape) in shapes.enumerated() {
                let plan = Self.plan {
                    $0.appendFillQuad(Self.fill(0, 0, 96, 64, (0, 0, 0, 1)))
                    if shape.isMask {
                        $0.appendFillQuad(
                            Self.fill(
                                0, 0, 96, 64, (1, 1, 1, 1),
                                mask: .init(rect: shape.rect, radii: shape.radii)))
                    } else {
                        $0.appendFillQuad(FillQuad(dst: shape.rect, color: (1, 1, 1, 1)))
                    }
                }
                var errors: [EncoderComparison.Encoder: Int] = [:]
                for encoder in EncoderComparison.Encoder.allCases {
                    let shown = try comparison.pixels(of: plan, by: encoder)
                    for y in 0..<64 {
                        for x in 0..<96 {
                            var inside = 0
                            for sample in 0..<256 {
                                let dx = (Float(sample % 16) + 0.5) / 16
                                let dy = (Float(sample / 16) + 0.5) / 16
                                if shape.contains(Float(x) + dx, Float(y) + dy) { inside += 1 }
                            }
                            let expected = Int((Float(inside) / 256 * 255).rounded())
                            errors[encoder] = max(
                                errors[encoder] ?? 0,
                                abs(expected - Int(shown[(y * 96 + x) * 4])))
                        }
                    }
                }
                // The distance to a curve stands for the share inside it.
                let native = try #require(errors[.vulkan])
                let graphite = try #require(errors[.graphite])
                #expect(native <= (shape.isMask ? 13 : 1), "shape \(index)")
                #expect(native <= graphite, "shape \(index)")
            }
        }
    }

    /// However a frame is cut, each pixel comes out as in a whole one, and the
    /// others stay as they were, to the byte.
    @Test func gpuHeadless_aRepairDrawsWhatTheWholeFrameShows() throws {
        try withComparison { comparison in
            for route in [EncoderComparison.Route.direct, .converted(Self.night)] {
                let before = try comparison.pixels(
                    of: Self.plan { _ in }, by: .vulkan, repair: Region(), route: route)
                for test in Self.exact + Self.filtered {
                    let whole = try comparison.pixels(of: test.plan, by: .vulkan, route: route)
                    let part = try comparison.pixels(
                        of: test.plan, by: .vulkan, repair: Self.repair, route: route,
                        named: route == .direct ? "\(test.name)-repair" : nil)
                    let width = Int(Self.output.width)
                    let wrong = (0..<whole.count / 4).filter { pixel in
                        let isDrawn = Self.repair.contains(
                            x: Double(pixel % width), y: Double(pixel / width))
                        let expected = isDrawn ? whole : before
                        return (0..<4).contains {
                            part[pixel * 4 + $0] != expected[pixel * 4 + $0]
                        }
                    }
                    #expect(wrong.isEmpty, "\(test.name): \(wrong.count) pixels")
                }
            }
        }
    }

    /// What a frame needs is found, not made, from its second time on.
    @Test func gpuHeadless_aRepeatedFrameOnlyDraws() throws {
        try withComparison { comparison in
            let composer = comparison.composer
            let plan = Self.plan(Self.stack)
            let draws = try comparison.draws(EncoderComparison.graph(plan), of: plan)
            let target = try composer.makeImage(
                width: Self.output.width, height: Self.output.height,
                format: VK_FORMAT_B8G8R8A8_UNORM)
            func frame() throws -> Composer.Work {
                let serial = comparison.nextSerial()
                try composer.submit(draws, as: serial) {
                    $0 == .image(.target) ? target : comparison.image($0)
                }
                try composer.wait(for: serial)
                #expect(composer.completed == serial)
                return composer.work
            }
            _ = try frame()
            let before = try frame()
            let after = try frame()
            #expect(after.submissions - before.submissions == 1)
            #expect(after.passes - before.passes == 1)
            #expect(after.loads == before.loads)
            #expect(after.draws - before.draws == draws.batches.count)
            // Nothing but the image drawn into changes hands.
            #expect(after.barriers - before.barriers == 1)
            #expect(after.transitions - before.transitions == 1)
            #expect(after.pipelines == before.pipelines)
            #expect(after.descriptorWrites == before.descriptorWrites)
            #expect(after.allocations == before.allocations)
            #expect(after.uploads == before.uploads)
        }
    }

    /// Pipelines can all be made before the first frame, and none is missed.
    @Test func gpuHeadless_preparedPipelinesServeEveryFrame() throws {
        try withComparison { comparison in
            let composer = try Composer(comparison.gpu)
            try composer.prepare(VK_FORMAT_B8G8R8A8_UNORM)
            let prepared = composer.work.pipelines
            let target = try composer.makeImage(
                width: Self.output.width, height: Self.output.height,
                format: VK_FORMAT_B8G8R8A8_UNORM)
            for test in Self.exact + Self.filtered {
                let draws = try comparison.draws(
                    EncoderComparison.graph(test.plan), of: test.plan)
                try composer.submit(draws, as: comparison.nextSerial()) {
                    $0 == .image(.target) ? target : comparison.image($0)
                }
            }
            #expect(composer.work.pipelines == prepared)

            // A later run starts from what this one made.
            let cache = composer.pipelineCache
            #expect(!cache.isEmpty)
            let later = try Composer(comparison.gpu, cachedPipelines: cache)
            try later.prepare(VK_FORMAT_B8G8R8A8_UNORM)
            #expect(later.work.pipelines == prepared)
        }
    }

    /// A frame that cannot be drawn leaves its images for the next as though it
    /// had never been tried.
    @Test func gpuHeadless_aRefusedFrameChangesNothing() throws {
        try withComparison { comparison in
            let composer = comparison.composer
            let plan = Self.plan(Self.stack)
            let draws = try comparison.draws(EncoderComparison.graph(plan), of: plan)
            let target = try composer.makeImage(
                width: Self.output.width, height: Self.output.height,
                format: VK_FORMAT_B8G8R8A8_UNORM)
            let work = composer.work
            #expect(throws: CompositionError.missingImage) {
                try composer.submit(draws, as: comparison.nextSerial()) {
                    $0 == .image(.target) ? target : nil
                }
            }
            #expect(target.use == .untouched)
            #expect(composer.work.submissions == work.submissions)
            #expect(composer.work.draws == work.draws)
            // The serial it was tried under is never used again.
            try composer.submit(draws, as: comparison.nextSerial()) {
                $0 == .image(.target) ? target : comparison.image($0)
            }
            #expect(target.use == .drawn)
        }
    }
}
