package import FramePlanning
package import RenderModel

/// What materials look like, worked out apart from any renderer: all of what
/// lies beneath one goes through every step, and a material shows its part of
/// that with its look. A clear blur shows the Gaussian itself, whatever steps a
/// renderer takes to it.
package enum MaterialReference {
    package struct Case: Sendable {
        package let name: String
        package let width: Int
        package let height: Int
        /// Rectangles of whole pixels, each in the place of what was there. The
        /// first covers everything.
        package let ground: [FillQuad]
        /// In the order they are drawn, each over whole pixels.
        package let materials: [ExecSpec]
        /// Whether colors go past what a display shows until the frame is done.
        package let isExtended: Bool

        fileprivate init(
            _ name: String, width: Int = 96, height: Int = 64, _ ground: [FillQuad],
            _ materials: [ExecSpec], isExtended: Bool = false
        ) {
            self.name = name
            self.width = width
            self.height = height
            self.ground = ground
            self.materials = materials
            self.isExtended = isExtended
        }

        package var output: RegionRect {
            RegionRect(x: 0, y: 0, width: Int32(width), height: Int32(height))
        }

        /// How far a channel may be from `colors`, in steps of eight bits.
        ///
        /// Every step rounds what it draws, by half of one. A device blends
        /// texels by multiples of 1/256, which between black and white is half
        /// of one again. No step makes an error larger, since its weights add
        /// up to one, but more saturation does: a channel moves by its own
        /// error and by how far that takes it from its lightness.
        ///
        /// A clear blur averages many texels, whose errors all but cancel. What
        /// is left is the rounding of its last two steps, what blending them
        /// adds to that, and how far the steps are from the Gaussian, which is a
        /// fifth of one.
        package var tolerance: Double {
            let steps = materials.reduce(0.0) {
                if $1.clearBlurSigma != nil { return $0 + 1.7 }
                return ($0 + Double(2 * $1.blur.levels)) * max(1, 2 * Double($1.saturation) - 1)
            }
            // What is composed with more range is rounded and dithered once,
            // for the display.
            return isExtended ? 1 + steps / 2 : steps
        }

        /// What the materials cover, with nothing drawn over it.
        package var beneath: ReferenceImage {
            var image = ReferenceImage(undrawn: width, height)
            for fill in ground {
                let color = fill.color
                let alpha = Double(color.3)
                let value = SIMD4(
                    Double(color.0) * alpha, Double(color.1) * alpha, Double(color.2) * alpha,
                    alpha)
                for y in Int(fill.dst.y)..<Int(fill.dst.y + fill.dst.h) {
                    for x in Int(fill.dst.x)..<Int(fill.dst.x + fill.dst.w) { image[x, y] = value }
                }
            }
            return image
        }

        /// The premultiplied red, green, blue and alpha of each pixel from 0 to
        /// 255, not rounded, row by row.
        package var colors: [SIMD4<Double>] {
            var image = beneath
            for material in materials {
                if let sigma = material.clearBlurSigma {
                    draw(
                        material, GaussianReference.blurred(image, sigma: Double(sigma)),
                        over: &image)
                    continue
                }
                let blur = material.blur
                let blurred = KawaseReference.images(
                    of: image, levels: blur.levels, offset: Double(blur.offset))
                draw(material, blurred[blurred.count - 1], over: &image)
            }
            return image.pixels.map {
                ($0 * 255).clamped(
                    lowerBound: SIMD4(repeating: 0), upperBound: SIMD4(repeating: 255))
            }
        }

        private func draw(
            _ material: ExecSpec, _ blurred: ReferenceImage, over image: inout ReferenceImage
        ) {
            let region = material.region
            let share = Double(material.tintRgba.3 * material.tintBlend)
            let tint = SIMD4(
                Double(material.tintRgba.0) * share, Double(material.tintRgba.1) * share,
                Double(material.tintRgba.2) * share, share)
            for y in max(Int(region.y), 0)..<min(Int(region.y + region.h), height) {
                for x in max(Int(region.x), 0)..<min(Int(region.x + region.w), width) {
                    if material.clearBlurSigma != nil {
                        let color = blurred[x, y] * Double(material.alpha)
                        image[x, y] = color + image[x, y] * (1 - color.w)
                        continue
                    }
                    var color = blurred[x, y]
                    let alpha = color.w
                    let light = (color * SIMD4(0.213, 0.715, 0.072, 0)).sum()
                    color = light + (color - light) * Double(material.saturation)
                    if !isExtended {
                        color.clamp(
                            lowerBound: SIMD4(repeating: 0), upperBound: SIMD4(repeating: alpha))
                    }
                    color.w = alpha
                    color = (tint + color * (1 - share)) * Double(material.alpha)
                    // These cover whole pixels, so one that does not fade
                    // leaves nothing of what was there.
                    image[x, y] =
                        material.alpha < 1 ? color + image[x, y] * (1 - color.w) : color
                }
            }
        }
    }

    // MARK: - Cases

    /// A material that is its blur alone over a part of the output.
    private static func material(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float,
        _ blur: DualKawase = DualKawase(levels: 2, offset: 3), saturation: Float = 1,
        tint: Float4 = (0, 0, 0, 0), alpha: Float = 1
    ) -> ExecSpec {
        ExecSpec(
            layerId: 1, groupId: 1, region: PlanRect(x: x, y: y, w: w, h: h),
            shape: .rect((x, y, w, h)), mask: .none, tintRgba: tint, tintBlend: 1, alpha: alpha,
            blur: blur, saturation: saturation, noise: 0)
    }

    private static func fill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: Float4) -> FillQuad {
        FillQuad(
            dst: PlanRect(x: Float(x), y: Float(y), w: Float(w), h: Float(h)), color: color,
            blendMode: .src)
    }

    private static let black: Float4 = (0, 0, 0, 1)
    private static let white: Float4 = (1, 1, 1, 1)

    /// Single pixels of a color each, some of them at the edges, with nothing
    /// alike on two sides.
    private static func impulses(brightness: Float = 1) -> [FillQuad] {
        let bright = brightness
        return [
            fill(0, 0, 96, 64, black), fill(11, 7, 1, 1, (bright, bright, bright, 1)),
            fill(37, 22, 1, 1, (bright, 0, 0, 1)), fill(38, 23, 1, 1, (0, bright, 0, 1)),
            fill(70, 41, 2, 1, (0, 0, bright, 1)), fill(0, 30, 1, 1, (bright, bright, 0, 1)),
            fill(95, 63, 1, 1, (bright, bright, bright, 1)),
            fill(52, 0, 1, 1, (0, bright, bright, 1)),
        ]
    }

    /// Squares four pixels wide, of colors that differ from all beside them.
    /// Where they are not opaque, eight bits hold their colors exactly.
    private static func squares(
        _ width: Int, _ height: Int, isOpaque: Bool = true
    ) -> [FillQuad] {
        var state: UInt64 = 7
        func next(_ bound: UInt64) -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float((state >> 33) % bound)
        }
        var fills = [fill(0, 0, width, height, black)]
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                let color: Float4 =
                    isOpaque
                    ? (next(256) / 255, next(256) / 255, next(256) / 255, 1)
                    : (next(2), next(2), next(2), next(6) / 5)
                fills.append(fill(x, y, min(4, width - x), min(4, height - y), color))
            }
        }
        return fills
    }

    /// From one level that reads close by to four, some with samples between
    /// pixels.
    private static let blurs = [
        DualKawase(levels: 1, offset: 1), DualKawase(levels: 1, offset: 3),
        DualKawase(levels: 2, offset: 2.4), DualKawase(levels: 3, offset: 1.5),
        DualKawase(levels: 3, offset: 3), DualKawase(levels: 4, offset: 3),
    ]

    /// All of an output through every blur. The images on the way can be
    /// compared with `KawaseReference`'s too.
    package static let blurred: [Case] = blurs.flatMap { blur in
        let whole = [material(0, 0, 96, 64, blur)]
        let edges = [
            fill(0, 0, 96, 64, black), fill(43, 0, 53, 64, white),
            fill(8, 40, 70, 9, (1, 0, 0.6, 1)),
        ]
        return [
            Case("impulses, \(blur.levels) by \(blur.offset)", impulses(), whole),
            Case("edges, \(blur.levels) by \(blur.offset)", edges, whole),
            Case("squares, \(blur.levels) by \(blur.offset)", squares(96, 64), whole),
        ]
    }

    package static let cases: [Case] =
        blurred + [
            Case(
                "translucent", squares(96, 64, isOpaque: false), [material(0, 0, 96, 64)]),
            Case(
                "odd extents", width: 95, height: 61, squares(95, 61),
                [material(0, 0, 95, 61, DualKawase(levels: 3, offset: 3))]),
            Case(
                "one row", width: 97, height: 1, squares(97, 1),
                [material(0, 0, 97, 1, DualKawase(levels: 3, offset: 3))]),
            Case(
                "one column", width: 1, height: 59, squares(1, 59),
                [material(0, 0, 1, 59, DualKawase(levels: 3, offset: 3))]),
            Case(
                "a side that runs out", width: 90, height: 5, squares(90, 5),
                [material(0, 0, 90, 5, DualKawase(levels: 4, offset: 3))]),
            Case("a part", squares(96, 64), [material(21, 13, 40, 31)]),
            Case("in a corner", squares(96, 64), [material(61, 39, 35, 25)]),
            Case("past the edges", squares(96, 64), [material(-10, -6, 41, 30)]),
            Case(
                "one over another", squares(96, 64),
                [
                    material(8, 6, 50, 40),
                    material(30, 20, 60, 40, DualKawase(levels: 1, offset: 2)),
                    material(40, 10, 20, 44),
                ]),
            Case(
                "tinted and fading", squares(96, 64),
                [
                    material(
                        12, 8, 70, 50, saturation: 1.5, tint: (0.2, 0.2, 0.8, 0.4), alpha: 0.75)
                ]),
            Case(
                "brighter than white", impulses(brightness: 6), [material(4, 0, 90, 62)],
                isExtended: true),
        ]

    /// A clear blur over a part of the output.
    private static func clear(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ sigma: Float, alpha: Float = 1
    ) -> ExecSpec {
        ExecSpec(
            clearBlurSigma: sigma, layerId: 1, groupId: 1,
            region: PlanRect(x: x, y: y, w: w, h: h), shape: .rect((x, y, w, h)), mask: .none,
            alpha: alpha)
    }

    /// Clear blurs from one that takes in its neighbors to one that sees little
    /// but the edges, whose sources are halved up to four times.
    package static let clear: [Case] =
        ([0.5, 2, 4, 5, 9, 17, 40] as [Float]).flatMap { sigma in
            [
                Case("impulses, σ \(sigma)", impulses(), [clear(0, 0, 96, 64, sigma)]),
                Case("squares, σ \(sigma)", squares(96, 64), [clear(0, 0, 96, 64, sigma)]),
            ]
        } + [
            Case(
                "translucent, clear", squares(96, 64, isOpaque: false),
                [clear(0, 0, 96, 64, 5)]),
            Case(
                "odd extents, clear", width: 95, height: 61, squares(95, 61),
                [clear(0, 0, 95, 61, 9)]),
            Case("one row, clear", width: 97, height: 1, squares(97, 1), [clear(0, 0, 97, 1, 9)]),
            Case(
                "one column, clear", width: 1, height: 59, squares(1, 59),
                [clear(0, 0, 1, 59, 9)]),
            Case("a part, clear", squares(96, 64), [clear(21, 13, 40, 31, 6)]),
            Case("in a corner, clear", squares(96, 64), [clear(61, 39, 35, 25, 9)]),
            Case("past the edges, clear", squares(96, 64), [clear(-10, -6, 41, 30, 6)]),
            Case(
                "over a material, clear", squares(96, 64),
                [
                    material(8, 6, 50, 40), clear(30, 20, 60, 40, 3), clear(40, 10, 20, 44, 7),
                ]),
            Case("fading, clear", squares(96, 64), [clear(12, 8, 70, 50, 5, alpha: 0.75)]),
            Case(
                "brighter than white, clear", impulses(brightness: 6), [clear(4, 0, 90, 62, 5)],
                isExtended: true),
        ]

    /// One color, which no blur changes.
    package static let flat = Case(
        "one color", [fill(0, 0, 96, 64, (128.0 / 255, 64.0 / 255, 32.0 / 255, 1))],
        [material(5, 4, 80, 55, DualKawase(levels: 3, offset: 3))])
}
