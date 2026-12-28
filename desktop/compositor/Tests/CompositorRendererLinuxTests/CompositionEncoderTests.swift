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
        /// The paintings `plan` shows, whose commands are drawn in place.
        var paints: EncoderComparison.Paints = [:]
        var testDescription: String { name }

        init(_ name: String, tolerance: Int = 1, _ build: (inout FramePlan) -> Void) {
            self.name = name
            self.tolerance = tolerance
            plan = CompositionEncoderTests.plan(build)
        }

        /// A painting of `commands`, 80 points by 50, over something to show
        /// through it.
        init(
            _ name: String, tolerance: Int = 1,
            at place: PlanRect = PlanRect(x: 8, y: 6, w: 80, h: 50),
            alpha: Float = 1, mask: RRectMask? = nil, painting commands: [PaintCommand]
        ) {
            self.init(name, tolerance: tolerance) {
                $0.appendFillQuad(fill(0, 0, 40, 64, (0.75, 0.5, 0.25, 1)))
                $0.appendTextureQuad(
                    TextureQuad(
                        role: .paint, texture: .init(raw: 20), dst: place, src: nil, alpha: alpha,
                        maskRRect: mask))
            }
            paints = [
                PaintContentHandle(raw: 20): .init(commands: commands, width: 80, height: 50)
            ]
        }
    }

    private static func shape(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, radius: Float = 0, stroke: Float? = nil,
        join: PaintStrokeJoin = .miter, alpha: Float = 0.8, transform: PaintTransform? = nil
    ) -> PaintCommand {
        PaintCommand(
            kind: radius > 0 ? .roundedRect : .rect, x: x, y: y, w: w, h: h, radius: radius,
            strokeWidth: stroke ?? 0, color: Color(r: 0.9, g: 0.4, b: 0.2, a: alpha),
            stroke: stroke != nil, strokeJoin: join, transform: transform)
    }

    private static func picture(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float,
        of image: UInt64 = EncoderComparison.picture,
        tinted: Bool = false, alpha: Float = 1, transform: PaintTransform? = nil
    ) -> PaintCommand {
        PaintCommand(
            kind: .image, x: x, y: y, w: w, h: h, alpha: alpha,
            color: Color(r: 0.2, g: 0.7, b: 0.4, a: 0.9), imageHandle: image, tintsImage: tinted,
            transform: transform)
    }

    /// A turn by about 37 degrees around the painting's middle.
    private static let turn = PaintTransform(a: 0.8, b: 0.6, c: -0.6, d: 0.8, tx: 40, ty: 25)

    /// Paintings drawn without a texture of their own.
    private static let painted: [Case] = [
        Case(
            "painted shapes",
            painting: [
                shape(0, 0, 80, 50, alpha: 1), shape(4, 4, 20, 12), shape(30, 5, 40, 1),
                shape(6, 30, 60, 0.5),
            ]),
        Case("painted fraction", tolerance: 16, painting: [shape(3.3, 4.6, 40.5, 21.7)]),
        Case("painted corners", tolerance: 8, painting: [shape(5, 6, 50, 30, radius: 9)]),
        Case(
            "painted between pixels", tolerance: 16,
            at: PlanRect(x: 6.4, y: 3.7, w: 84.5, h: 53.25),
            painting: [shape(4, 4, 30, 20, radius: 6), shape(40, 8, 30, 30)]),
        Case(
            "painted strokes", tolerance: 8,
            painting: [
                shape(4, 4, 30, 20, stroke: 2), shape(42, 6, 30, 20, radius: 7, stroke: 3),
                shape(6, 32, 24, 12, stroke: 6, join: .round), shape(44, 34, 20, 8, stroke: 1),
            ]),
        Case(
            "painted turn", tolerance: 24,
            painting: [
                shape(-20, -12, 40, 24, transform: turn),
                shape(-12, -8, 24, 16, radius: 5, stroke: 2, transform: turn),
            ]),
        Case(
            "painted images", tolerance: 2,
            painting: [
                picture(2, 2, 30, 20), picture(36, 4, 40, 30, alpha: 0.6),
                picture(4, 26, 28, 20, of: EncoderComparison.shade, tinted: true, alpha: 0.7),
            ]),
        Case(
            "painted image turn", tolerance: 24,
            painting: [picture(-20, -14, 40, 28, transform: turn)]),
        Case(
            "painted mirror", tolerance: 2,
            painting: [
                picture(
                    0, 0, 60, 40,
                    transform: PaintTransform(a: -1, b: 0, c: 0, d: 1, tx: 70, ty: 5))
            ]),
        Case(
            "painted fade", tolerance: 8, alpha: 0.5,
            painting: [shape(2, 2, 30, 40), shape(40, 5, 30, 30, radius: 8)]),
        Case(
            "painted under a corner", tolerance: 8,
            mask: .init(rect: PlanRect(x: 8, y: 6, w: 80, h: 50), radii: (14, 14, 14, 14)),
            painting: [shape(0, 0, 80, 24), shape(0, 30, 80, 20, radius: 6)]),
    ]

    private static let cases = exact + filtered + painted

    private static func stack(_ plan: inout FramePlan) {
        plan.appendFillQuad(fill(0, 0, 96, 64, (0.25, 0.125, 0.375, 1)))
        plan.appendTextureQuad(window(-12, 3))
        plan.appendFillQuad(fill(14, 12, 24, 21, (0.75, 0.25, 0.125, 1)))
        plan.appendTextureQuad(window(32, 24))
        var front = window(14, 18)
        front.texture = EncoderComparison.other.handle
        plan.appendTextureQuad(front)
        plan.appendTextureQuad(
            .init(
                role: .content, texture: EncoderComparison.gradient.handle,
                dst: PlanRect(x: 19, y: 5, w: 72, h: 56), src: PlanRect(x: 0, y: 0, w: 72, h: 56),
                alpha: 0.625))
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
            // The corners along the left side overlap, so all of them shrink.
            Case("uneven style", tolerance: 8) {
                $0.appendVisualStyle(
                    .init(
                        dst: PlanRect(x: 10, y: 8, w: 60, h: 40),
                        backgroundColor: (0.2, 0.6, 0.9, 1), borderWidths: (3, 3, 3, 3),
                        borderTopColor: (1, 0, 0, 1), borderRightColor: (0, 1, 0, 1),
                        borderBottomColor: (0, 0, 1, 1), borderLeftColor: (1, 1, 0, 1),
                        cornerRadii: (60, 20, 0, 20), alpha: 1))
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
                for (index, test) in Self.cases.enumerated() {
                    let graph = EncoderComparison.graph(test.plan, paints: test.paints)
                    #expect(graph.paintings.isEmpty, "\(test.name) is not drawn in place")
                    // Either encoder goes first.
                    let order: [EncoderComparison.Encoder] =
                        index.isMultiple(of: 2) ? [.vulkan, .graphite] : [.graphite, .vulkan]
                    let name = route == .direct ? test.name : test.name + "-converted"
                    let shown = try order.map {
                        try comparison.pixels(
                            of: test.plan, paints: test.paints, by: $0, route: route, named: name)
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
            let name: String
            /// How far a byte may be from the share. The distance to a curve or a
            /// slanted edge stands for the share inside it.
            let tolerance: Int
            let plan: FramePlan
            var paints: EncoderComparison.Paints = [:]
            let contains: (Float, Float) -> Bool

            init(
                _ name: String, tolerance: Int, _ quad: FillQuad,
                contains: @escaping (Float, Float) -> Bool
            ) {
                self.name = name
                self.tolerance = tolerance
                plan = CompositionEncoderTests.plan {
                    $0.appendFillQuad(CompositionEncoderTests.fill(0, 0, 96, 64, (0, 0, 0, 1)))
                    $0.appendFillQuad(quad)
                }
                self.contains = contains
            }

            /// White borders of `width` around nothing.
            init(
                _ name: String, tolerance: Int, borders width: Float, of rect: PlanRect,
                _ radii: Float4, contains: @escaping (Float, Float) -> Bool
            ) {
                self.name = name
                self.tolerance = tolerance
                let white: Float4 = (1, 1, 1, 1)
                plan = CompositionEncoderTests.plan {
                    $0.appendFillQuad(CompositionEncoderTests.fill(0, 0, 96, 64, (0, 0, 0, 1)))
                    $0.appendVisualStyle(
                        .init(
                            dst: rect, backgroundColor: (0, 0, 0, 0),
                            borderWidths: (width, width, width, width), borderTopColor: white,
                            borderRightColor: white, borderBottomColor: white,
                            borderLeftColor: white, cornerRadii: radii, alpha: 1))
                }
                self.contains = contains
            }

            /// `command` drawn in white, by a painting over the whole output.
            init(
                _ name: String, tolerance: Int, painting command: PaintCommand,
                contains: @escaping (Float, Float) -> Bool
            ) {
                self.name = name
                self.tolerance = tolerance
                plan = CompositionEncoderTests.plan {
                    $0.appendFillQuad(CompositionEncoderTests.fill(0, 0, 96, 64, (0, 0, 0, 1)))
                    $0.appendTextureQuad(
                        TextureQuad(
                            role: .paint, texture: .init(raw: 20),
                            dst: PlanRect(EncoderComparison.output), src: nil, alpha: 1))
                }
                var command = command
                command.color = Color(r: 1, g: 1, b: 1, a: 1)
                paints = [
                    PaintContentHandle(raw: 20): .init(commands: [command], width: 96, height: 64)
                ]
                self.contains = contains
            }
        }
        func inside(_ rect: PlanRect, _ radii: Float4) -> (Float, Float) -> Bool {
            { x, y in
                let (left, top) = (x - rect.x, y - rect.y)
                let (right, bottom) = (rect.w - left, rect.h - top)
                guard left >= 0, top >= 0, right > 0, bottom > 0 else { return false }
                // Every corner cuts what lies beyond its own arc, wherever in
                // the rectangle that is.
                return [
                    (left, top, radii.0), (right, top, radii.1), (right, bottom, radii.2),
                    (left, bottom, radii.3),
                ].allSatisfy { across, down, radius in
                    let (dx, dy) = (radius - across, radius - down)
                    return dx <= 0 || dy <= 0 || dx * dx + dy * dy <= radius * radius
                }
            }
        }
        /// Where a point of the output lies in the space `turn` maps from.
        func turned(_ contains: @escaping (Float, Float) -> Bool) -> (Float, Float) -> Bool {
            { x, y in
                let (x, y) = (x - 40, y - 25)
                return contains(0.8 * x + 0.6 * y, 0.8 * y - 0.6 * x)
            }
        }
        func masked(_ name: String, _ rect: PlanRect, _ radii: Float4) -> Shape {
            Shape(
                name, tolerance: 13,
                Self.fill(0, 0, 96, 64, (1, 1, 1, 1), mask: .init(rect: rect, radii: radii)),
                contains: inside(rect, radii))
        }
        let square: Float4 = (0, 0, 0, 0)
        let between = PlanRect(x: 11.5, y: 8.25, w: 60, h: 42)
        let ring = (
            outer: inside(PlanRect(x: 9, y: 7, w: 43, h: 33), (9.5, 9.5, 9.5, 9.5)),
            inner: inside(PlanRect(x: 12, y: 10, w: 37, h: 27), (6.5, 6.5, 6.5, 6.5))
        )
        // One corner reaches past the middle of its side, where another begins.
        let uneven = PlanRect(x: 10, y: 8, w: 60, h: 40)
        let border = (
            outer: inside(uneven, (30, 10, 0, 10)),
            inner: inside(PlanRect(x: 13, y: 11, w: 54, h: 34), (27, 7, 0, 7))
        )
        let shapes = [
            masked("uneven corners", uneven, (30, 10, 0, 10)),
            // Both arcs cut the pixels between them.
            masked("corners that pass each other", uneven, (40, 0, 40, 0)),
            Shape(
                "uneven borders", tolerance: 13, borders: 3, of: uneven, (30, 10, 0, 10),
                contains: { border.outer($0, $1) && !border.inner($0, $1) }),
            Shape(
                "fill", tolerance: 1, FillQuad(dst: between, color: (1, 1, 1, 1)),
                contains: inside(between, square)),
            masked("mask", PlanRect(x: 8, y: 6, w: 70, h: 50), (4, 9, 16, 25)),
            masked("mask between pixels", PlanRect(x: 8.5, y: 6.25, w: 70, h: 50), (12, 2, 1, 6)),
            Shape(
                "painted rectangle", tolerance: 1, painting: Self.shape(3.25, 4.625, 40.5, 21.75),
                contains: inside(PlanRect(x: 3.25, y: 4.625, w: 40.5, h: 21.75), square)),
            Shape(
                "painted corners", tolerance: 13,
                painting: Self.shape(5.5, 6.25, 50, 30, radius: 9),
                contains: inside(PlanRect(x: 5.5, y: 6.25, w: 50, h: 30), (9, 9, 9, 9))),
            Shape(
                "painted stroke", tolerance: 13,
                painting: Self.shape(10.5, 8.5, 40, 30, radius: 8, stroke: 3),
                contains: { ring.outer($0, $1) && !ring.inner($0, $1) }),
            Shape(
                // Its corners take the product of two slanted edges.
                "turned rectangle", tolerance: 22,
                painting: Self.shape(-20, -12, 40, 24, transform: Self.turn),
                contains: turned(inside(PlanRect(x: -20, y: -12, w: 40, h: 24), square))),
            Shape(
                "turned corners", tolerance: 13,
                painting: Self.shape(-20, -12, 40, 24, radius: 7, transform: Self.turn),
                contains: turned(inside(PlanRect(x: -20, y: -12, w: 40, h: 24), (7, 7, 7, 7)))),
        ]
        try withComparison { comparison in
            for shape in shapes {
                var errors: [EncoderComparison.Encoder: Int] = [:]
                for encoder in EncoderComparison.Encoder.allCases {
                    let shown = try comparison.pixels(
                        of: shape.plan, paints: shape.paints, by: encoder)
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
                let native = try #require(errors[.vulkan])
                let graphite = try #require(errors[.graphite])
                #expect(native <= shape.tolerance, "\(shape.name)")
                #expect(native <= graphite, "\(shape.name)")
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
                for test in Self.cases {
                    let whole = try comparison.pixels(
                        of: test.plan, paints: test.paints, by: .vulkan, route: route)
                    let part = try comparison.pixels(
                        of: test.plan, paints: test.paints, by: .vulkan, repair: Self.repair,
                        route: route,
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
            let preparation = composer.preparation(for: [VK_FORMAT_B8G8R8A8_UNORM])
            let prepared = preparation.run()
            #expect(prepared > 0)
            #expect(composer.work.pipelines == prepared)
            let target = try composer.makeImage(
                width: Self.output.width, height: Self.output.height,
                format: VK_FORMAT_B8G8R8A8_UNORM)
            for test in Self.cases {
                let draws = try comparison.draws(
                    EncoderComparison.graph(test.plan, paints: test.paints), of: test.plan,
                    paints: test.paints)
                try composer.submit(draws, as: comparison.nextSerial()) {
                    $0 == .image(.target) ? target : comparison.image($0)
                }
            }
            #expect(composer.work.pipelines == prepared)
            #expect(composer.takeLatePipelines() == [])

            // One that nothing prepared is named, once.
            let wide = try composer.makeImage(
                width: Self.output.width, height: Self.output.height,
                format: VK_FORMAT_R16G16B16A16_SFLOAT)
            let plan = Self.plan(Self.stack)
            for _ in 0..<2 {
                try composer.submit(
                    comparison.draws(EncoderComparison.graph(plan), of: plan),
                    as: comparison.nextSerial()
                ) { $0 == .image(.target) ? wide : comparison.image($0) }
            }
            #expect(composer.takeLatePipelines().count == composer.work.pipelines - prepared)
            #expect(composer.work.pipelines > prepared)
            #expect(composer.takeLatePipelines() == [])

            // A later run starts from what this one made.
            let cache = preparation.cacheData()
            #expect(!cache.isEmpty)
            let later = try Composer(comparison.gpu, cachedPipelines: cache)
            #expect(later.preparation(for: [VK_FORMAT_B8G8R8A8_UNORM]).run() == prepared)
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
