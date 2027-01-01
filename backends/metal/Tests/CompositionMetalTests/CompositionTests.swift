@testable import FrameExecution
import FramePlanningTestSupport
import Metal
import BitmeadowGraphics
import QuartzCore
@testable import RenderModel
import Synchronization
import Testing

@testable import CompositionMetal

@MainActor
@Suite(.serialized) struct CompositionTests {
    private let device: any MTLDevice
    private let queue: CompositionQueue
    private let composer: Composer
    private let output = RegionRect(x: 0, y: 0, width: 64, height: 48)

    init() throws {
        let gpu = try #require(MTLCreateSystemDefaultDevice())
        device = gpu
        let commands = try #require(CompositionQueue(device: gpu))
        queue = commands
        composer = try Composer(queue: commands)
    }

    private func texture(
        _ format: MTLPixelFormat = .bgra8Unorm, covering area: RegionRect? = nil,
        for usage: MTLTextureUsage = [.shaderRead, .renderTarget]
    ) throws -> any MTLTexture {
        let area = area ?? output
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: Int(area.width), height: Int(area.height),
            mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = usage
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    private typealias Pixel = SIMD4<UInt8>

    private func write(_ pixels: [Pixel], to image: any MTLTexture) {
        precondition(pixels.count == image.width * image.height && image.pixelFormat == .bgra8Unorm)
        pixels.withUnsafeBytes {
            unsafe image.replace(
                region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: image.width * 4)
        }
    }

    private func read(_ image: any MTLTexture) -> [Pixel] {
        precondition(image.pixelFormat == .bgra8Unorm)
        var result = [Pixel](repeating: .zero, count: image.width * image.height)
        result.withUnsafeMutableBytes {
            unsafe image.getBytes(
                $0.baseAddress!, bytesPerRow: image.width * 4,
                from: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0)
        }
        return result
    }

    private func frame(
        _ plan: FramePlan, covering area: RegionRect? = nil, repair: Region? = nil,
        route: FrameGraph.Route = .direct, background: Float4 = (0, 0, 0, 1),
        paints: FramePaints = [:]
    ) throws -> FrameDraws {
        let output = area ?? output
        let graph = FrameGraph(
            .init(
                .replayed(FrameComposition(plan, output: output, repair: repair, paints: paints)),
                range: .standard, route: route, target: output),
            of: plan)
        try #require(graph.violation == nil)
        var draws = FrameDraws()
        try draws.draw(graph, of: plan, paints: paints, scale: 1, over: background) { _ in
            FrameDraws.Shown(width: output.width, height: output.height)
        }
        return draws
    }

    private func scene(_ mask: RRectMask? = nil) -> FramePlan {
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1), dst: PlanRect(output), src: nil,
                alpha: 1, maskRRect: mask))
        return plan
    }

    @Test func roundedCornersSurviveCutsAndDisjointRepair() throws {
        let source = try texture()
        let full = try texture()
        let partial = try texture()
        let input = (0..<(64 * 48)).map { Pixel(UInt8($0 % 64), UInt8($0 / 64), 255, 255) }
        write(input, to: source)
        let marker = Pixel(74, 17, 1, 255)
        write(Array(repeating: marker, count: input.count), to: partial)
        let mask = RRectMask(
            rect: PlanRect(x: 1.25, y: 0.75, w: 61, h: 46), radii: (18, 3, 10, 7))
        let plan = scene(mask)
        let repair = Region(rectangles: [
            RegionRect(x: 4, y: 2, width: 13, height: 15),
            RegionRect(x: 49, y: 35, width: 14, height: 12),
        ])
        try composer.submit(frame(plan), as: 1, into: .image(full)) { _ in source }
        let pieces = try frame(plan, repair: repair)
        try composer.submit(pieces, as: 2, into: .image(partial)) { _ in source }
        try composer.drain()
        let reference = read(full)
        let repaired = read(partial)
        #expect(reference[0] == Pixel(0, 0, 0, 255))
        #expect(reference[20 * 64 + 32] == input[20 * 64 + 32])
        var fractional = 0
        for i in input.indices {
            let x = Double(i % 64) + 0.5
            let y = Double(i / 64) + 0.5
            let inside = repair.contains(x: x, y: y)
            let expected = inside ? reference[i] : marker
            if repaired[i] != expected {
                Issue.record("Repair at \(x), \(y) gave \(repaired[i]), expected \(expected)")
                return
            }
            // Independent coverage of the top-left arc, including a cut edge.
            if inside && x < 19.25 && y < 18.75 {
                let dx = x - 19.25
                let dy = y - 18.75
                let amount = min(1, max(0, 18.5 - (dx * dx + dy * dy).squareRoot()))
                if amount > 0 && amount < 1 { fractional += 1 }
                #expect(abs(Double(repaired[i].z) - amount * 255) <= 1)
            }
        }
        #expect(fractional > 0)
    }

    @Test func aClearOnlyReplacesTheRepairedRectangle() throws {
        let target = try texture()
        let region = Region(RegionRect(x: 3, y: 1, width: 20, height: 10))
        let blue = try frame(FramePlan(), background: (0, 0, 1, 1))
        let green = try frame(FramePlan(), repair: region, background: (0, 1, 0, 1))
        #expect(green.runs.first?.load == .clear(SIMD4(0, 1, 0, 1)))
        try composer.submit(blue, as: 1, into: .image(target)) { _ in nil }
        try composer.submit(green, as: 2, into: .image(target)) { _ in nil }
        try composer.drain()
        let pixels = read(target)
        for i in pixels.indices {
            let inside = region.contains(x: Double(i % 64), y: Double(i / 64))
            let expected = inside ? Pixel(0, 255, 0, 255) : Pixel(255, 0, 0, 255)
            if pixels[i] != expected {
                Issue.record("Clear changed the wrong pixel at \(i)")
                return
            }
        }
    }

    /// Each component lies halfway between two code values, so the slightest
    /// loss on the way to the shader rounds it the other way.
    @Test func aRepairRoundsAColorAsAWholeClearDoes() throws {
        let color: Float4 = (0.1, 0.7, 0.3, 1)
        let region = Region(RegionRect(x: 3, y: 1, width: 20, height: 10))
        let whole = try texture()
        let repaired = try texture()
        write(Array(repeating: .zero, count: 64 * 48), to: repaired)
        try composer.submit(frame(FramePlan(), background: color), as: 1, into: .image(whole)) {
            _ in nil
        }
        try composer.submit(
            frame(FramePlan(), repair: region, background: color), as: 2, into: .image(repaired)
        ) { _ in nil }
        try composer.drain()
        #expect(read(repaired)[5 * 64 + 10] == read(whole)[5 * 64 + 10])
        #expect(read(repaired)[0] == .zero)
    }

    /// Images that cover whole pixels take a shader of their own, wherever the
    /// planner cuts them. One that does more shares the batch and turns it off.
    @Test(arguments: [false, true])
    func copiedPixelsKeepTheirPlaceAndBlend(fades: Bool) throws {
        let source = try texture()
        let target = try texture()
        write(
            (0..<(64 * 48)).map { Pixel(UInt8($0 % 64), UInt8($0 / 64), 90, 128) }, to: source)
        var plan = FramePlan()
        plan.appendFillQuad(FillQuad(dst: PlanRect(output), color: (0, 0, 1, 1)))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1), dst: PlanRect(x: 7, y: -5, w: 64, h: 48),
                src: nil, alpha: 1))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1), dst: PlanRect(x: 2, y: 40, w: 4, h: 4),
                src: PlanRect(x: 30, y: 20, w: 4, h: 4), alpha: fades ? 0.5 : 1))
        let draws = try frame(plan)
        let batch = try #require(draws.batches.last)
        #expect(batch.program == .quad)
        try composer.submit(draws, as: 1, into: .image(target)) { _ in source }
        try composer.drain()
        let pixels = read(target)
        // Half of the blue shows through, and the image starts at (7, -5).
        for (x, y) in [(7, 0), (63, 0), (7, 42), (63, 42), (30, 20)] {
            let under = 255.0 * (1 - 128.0 / 255)
            let expected = [Double(x - 7) + under, Double(y + 5), 90, 255]
            for channel in 0..<4 {
                #expect(abs(Double(pixels[y * 64 + x][channel]) - expected[channel]) <= 1)
            }
        }
        #expect(pixels[43 * 64 + 30] == Pixel(255, 0, 0, 255))
        let share = fades ? 0.5 : 1
        let small = pixels[41 * 64 + 3]
        #expect(abs(Double(small.y) - 21 * share) <= 1)
        #expect(abs(Double(small.z) - 90 * share) <= 1)
    }

    /// The expected colors come from the scalar reference, including all
    /// orderings of the fractional coordinates of a cube. Allow dithering,
    /// quantization and the half precision of the table entries.
    @Test func conversionMatchesTheReference() throws {
        let source = try texture()
        let composed = try texture(.rgba16Float)
        let target = try texture()
        var pixels: [Pixel] = []
        for i in 0..<(64 * 48) {
            pixels.append(
                Pixel(UInt8(i % 256), UInt8(i * 17 % 256), UInt8(i * 53 % 256), 255))
        }
        write(pixels, to: source)
        let draws = try frame(scene(), route: .composed(repair: nil, converts: true, copies: []))
        #expect(draws.runs.map(\.image) == [.composition, .target])
        var display = OutputColorState.sRGBDefault
        display.primaries = .displayP3
        var cases: [OutputColorPipeline] = []
        let transfers: [OutputTransferFunction] = [
            .sRGB, .gamma(2.2), .perceptualQuantizer, .hybridLogGamma,
            .toneCurves(red: [0, 0.5, 1], green: [0, 0.25, 1], blue: [0, 0.75, 1]),
        ]
        for transfer in transfers {
            display.transfer = transfer
            cases.append(OutputColorPipeline(color: display, targetBits: 8))
        }
        let ramp = (0..<OutputGammaRamp.size).map { UInt16($0 * 64) }
        let invert = Array(ramp.reversed())
        display.lut = OutputColorLUT(
            size: 2, values: (0..<24).map { Float(($0 * 31) % 17) / 16 })
        cases.append(
            OutputColorPipeline(
                color: display, gammaRamp: OutputGammaRamp(red: invert, green: ramp, blue: invert),
                targetBits: 8))
        for pipeline in cases {
            let p = FinalPassParameters(pipeline)
            try composer.submit(
                draws, as: composer.submitted + 1, into: .image(target),
                conversion: composer.makeConversion(p, tables: p.makeTables())
            ) { $0 == .image(.composition) ? composed : source }
            try composer.drain()
            let actual = read(target)
            var largest = 0
            for (input, result) in zip(pixels, actual) {
                let rgb = SIMD3(Float(input.z), Float(input.y), Float(input.x)) / 255
                let expected = p.evaluate(rgb)
                for channel in 0..<3 {
                    let byte = Int((expected[channel] * 255).rounded())
                    largest = max(largest, abs(byte - Int(result[2 - channel])))
                }
                largest = max(largest, 255 - Int(result.w))
            }
            #expect(largest <= 2, "transfer \(p.program.encoding), worst error \(largest)")
        }
    }

    @Test func aConvertedRepairKeepsTheDitherOriginAndTheRestOfBothImages() throws {
        let source = try texture()
        let target = try texture()
        let composed = try texture()
        let parameters = FinalPassParameters(
            OutputColorPipeline(color: .sRGBDefault, nightLightKelvin: 3400, targetBits: 8))
        let convert = try composer.makeConversion(parameters, tables: parameters.makeTables())
        let repair = Region(RegionRect(x: 13, y: 9, width: 38, height: 20))
        let original = Pixel(57, 186, 40, 255)
        let marker = Pixel(117, 31, 246, 255)
        func fill(_ pixel: Pixel, _ image: any MTLTexture) {
            write(Array(repeating: pixel, count: 64 * 48), to: image)
        }
        fill(original, source)
        func render(_ region: Region?) throws {
            let draws = try frame(
                scene(), repair: region,
                route: .composed(repair: region, converts: true, copies: []))
            try composer.submit(
                draws, as: composer.submitted + 1, into: .image(target), conversion: convert
            ) { $0 == .image(.composition) ? composed : source }
            try composer.drain()
        }
        try render(nil)
        let full = read(target)
        #expect(Set(full).count > 1)
        fill(marker, target)
        fill(marker, composed)
        try render(repair)
        let intermediate = read(composed)
        let final = read(target)
        for i in final.indices {
            let inside = repair.contains(x: Double(i % 64), y: Double(i / 64))
            if intermediate[i] != (inside ? original : marker)
                || final[i] != (inside ? full[i] : marker)
            {
                Issue.record("Converted repair disagrees at \(i)")
                return
            }
        }
    }

    @Test func refusalDiscardsEvenThePassesAlreadyEncoded() throws {
        let source = try texture()
        let composed = try texture()
        let target = try texture()
        let before = Array(repeating: Pixel(97, 200, 45, 255), count: 64 * 48)
        write(before, to: composed)
        write(before, to: target)
        write(Array(repeating: Pixel(0, 0, 0, 255), count: before.count), to: source)
        let draws = try frame(scene(), route: .composed(repair: nil, converts: true, copies: []))
        #expect(throws: CompositionError.missingConversion) {
            try composer.submit(draws, as: 1, into: .image(target)) {
                $0 == .image(.composition) ? composed : source
            }
        }
        #expect(composer.submitted == 0)
        try composer.submit(frame(scene()), as: 1, into: .image(target)) { _ in source }
        try composer.drain()
        #expect(composer.completed == 1)
        #expect(read(composed) == before)
        #expect(read(target) == read(source))
    }

    /// Put a real GPU wait before the submissions, more of them than one
    /// window has in flight. None may retire or overwrite records, even if the
    /// CPU has finished recording everything.
    @Test func queuedFramesKeepTheirOwnRecords() throws {
        let gate = try #require(device.makeSharedEvent())
        queue.commands.waitForEvent(gate, value: 1)
        defer { gate.signaledValue = 1 }

        let count = 7
        let outputs = try (0..<count).map { _ in try texture() }
        for (i, target) in outputs.enumerated() {
            var plan = FramePlan()
            plan.appendFillQuad(
                FillQuad(
                    dst: PlanRect(x: 4 + Float(i * 5), y: 10, w: 3, h: 3),
                    color: (1, 1, 1, 1)))
            try composer.submit(frame(plan), as: UInt64(i + 1), into: .image(target)) { _ in nil }
        }
        try composer.retire()
        #expect(composer.submitted == UInt64(count) && composer.completed == 0)
        #expect(composer.firstPending == 1)
        let end = queue.end
        #expect(end.event.signaledValue < end.value && !queue.isIdle(within: 0))
        gate.signaledValue = 1
        #expect(queue.isIdle(within: 10_000))
        #expect(end.event.signaledValue == end.value)
        try composer.drain()
        #expect(composer.completed == UInt64(count) && composer.firstPending == nil)
        for (i, target) in outputs.enumerated() {
            let pixels = read(target)
            for j in 0..<count {
                #expect(pixels[10 * 64 + 4 + j * 5].z == (i == j ? 255 : 0))
            }
        }
        try composer.submit(
            frame(FramePlan()), as: UInt64(count + 1), into: .image(outputs[0])
        ) { _ in nil }
        try composer.drain()
        #expect(composer.completed == UInt64(count + 1))
    }

    /// The layer is offscreen. Discard the host's reference and change the
    /// layer while its old drawable is still waiting on the queue.
    @Test func aDrawableBelongsToItsSubmissionAcrossResize() throws {
        final class Notice: Sendable {
            let calls = Atomic<Int>(0)
        }
        let notice = Notice()
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = CGSize(width: 64, height: 48)
        let gate = try #require(device.makeSharedEvent())
        queue.commands.waitForEvent(gate, value: 1)
        defer { gate.signaledValue = 1 }
        try autoreleasepool {
            let drawable = try #require(layer.nextDrawable())
            func target(_ admit: @escaping () -> PresentedFrame?) -> Composer.Target {
                .drawable(drawable.texture, residency: layer.residencySet, admit: admit)
            }
            let part = Region(RegionRect(x: 2, y: 7, width: 5, height: 4))
            let partial = try frame(FramePlan(), repair: part)
            #expect(throws: CompositionError.incompleteDrawable) {
                try composer.submit(partial, as: 1, into: target { nil }) { _ in nil }
            }
            #expect(composer.submitted == 0)
            let draws = try frame(FramePlan(), background: (0.2, 0.5, 0.1, 1))
            // Its owner can still decline the drawable once all is encoded.
            #expect(throws: CompositionError.refused) {
                try composer.submit(draws, as: 1, into: target { nil }) { _ in nil }
            }
            #expect(composer.submitted == 0 && composer.firstPending == nil)
            let shown = target {
                (
                    drawable, true,
                    { notice.calls.wrappingAdd($0 != nil ? 1 : -1, ordering: .releasing) }
                )
            }
            try composer.submit(draws, as: 1, into: shown) { _ in nil }
        }
        layer.drawableSize = CGSize(width: 128, height: 96)
        try composer.retire()
        #expect(composer.completed == 0)
        #expect(notice.calls.load(ordering: .acquiring) == 0)
        gate.signaledValue = 1
        try composer.drain()
        #expect(composer.completed == 1)
        #expect(notice.calls.load(ordering: .acquiring) == 1)
        let replacement = try #require(layer.nextDrawable())
        #expect(replacement.texture.width == 128)
        let stale = try frame(FramePlan())
        #expect(throws: CompositionError.incompleteDrawable) {
            try composer.submit(
                stale, as: 2,
                into: .drawable(
                    replacement.texture, residency: layer.residencySet, admit: { nil })
            ) { _ in nil }
        }
    }

    /// The child's right edge crosses the parent's right arc. Hiding the
    /// right side or repairing only the left must not change the left arc.
    @Test(arguments: [true, false])
    func aChildEndingInsideACornerKeepsTheOtherCorners(textured: Bool) throws {
        let source = try texture()
        write(Array(repeating: Pixel(40, 120, 200, 255), count: 64 * 48), to: source)
        let mask = RRectMask(rect: PlanRect(x: 8, y: 4, w: 48, h: 40), radii: (12, 12, 12, 12))
        let child = PlanRect(x: 8, y: 4, w: 42, h: 40)
        var plan = FramePlan()
        if textured {
            plan.appendTextureQuad(
                TextureQuad(
                    role: .content, texture: .init(raw: 1), dst: child,
                    src: PlanRect(w: 16, h: 16), alpha: 1, maskRRect: mask))
        } else {
            plan.appendFillQuad(
                FillQuad(dst: child, color: (200 / 255, 120 / 255, 40 / 255, 1), maskRRect: mask))
        }
        let target = try texture()
        func render(_ draws: FrameDraws) throws -> [Pixel] {
            try composer.submit(draws, as: composer.submitted + 1, into: .image(target)) { _ in
                source
            }
            try composer.drain()
            return read(target)
        }
        let whole = try render(frame(plan))
        let left = Region(RegionRect(x: 8, y: 4, width: 16, height: 40))
        write(Array(repeating: .zero, count: whole.count), to: target)
        let repaired = try render(frame(plan, repair: left))
        plan.appendFillQuad(
            FillQuad(dst: PlanRect(x: 24, w: 40, h: 48), color: (0, 0, 1, 1)))
        let covered = try render(frame(plan))
        #expect(covered[10 * 64 + 32] == Pixel(255, 0, 0, 255))
        #expect(whole[20 * 64 + 16] == Pixel(40, 120, 200, 255))
        for y in 4..<44 {
            let pixels = (y * 64 + 8)..<(y * 64 + 24)
            #expect(repaired[pixels] == whole[pixels])
            #expect(covered[pixels] == whole[pixels])
        }
    }

    /// Switch record types, source textures and blend modes within one pass.
    /// The last quad starts at a nonzero instance, after the border.
    @Test func mixedBatchesKeepTheirOrderAndMapping() throws {
        let a = try texture()
        let b = try texture()
        let outputImage = try texture()
        write(Array(repeating: Pixel(0, 0, 255, 255), count: 64 * 48), to: a)
        var stripes: [Pixel] = []
        for i in 0..<(64 * 48) {
            stripes.append(Pixel(0, i.isMultiple(of: 2) ? 0 : 255, 0, 255))
        }
        write(stripes, to: b)
        var plan = scene()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 2), dst: PlanRect(w: 32, h: 24), src: nil,
                alpha: 1))
        let blue: Float4 = (0, 0, 1, 1)
        plan.appendVisualStyle(
            VisualStyleQuad(
                dst: PlanRect(x: 10, y: 8, w: 32, h: 32), backgroundColor: (0, 0, 0, 1),
                borderWidths: (2, 2, 2, 2), borderTopColor: blue, borderRightColor: blue,
                borderBottomColor: blue, borderLeftColor: blue, cornerRadii: (6, 6, 6, 6), alpha: 1)
        )
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1), dst: PlanRect(x: 15, y: 15, w: 10, h: 10),
                src: PlanRect(w: 10, h: 10), alpha: 0.5))
        let draws = try frame(plan)
        #expect(draws.batches.contains { $0.program == .shrunk })
        #expect(draws.batches.contains { $0.program == .styled })
        try composer.submit(draws, as: 1, into: .image(outputImage)) { source in
            if source == .content(.texture(.init(role: .content, handle: .init(raw: 2)))) {
                return b
            }
            return a
        }
        try composer.drain()
        let pixels = read(outputImage)
        #expect(pixels[47 * 64 + 63] == Pixel(0, 0, 255, 255))
        #expect(abs(Int(pixels[4 * 64 + 5].y) - 128) <= 1)
        #expect(pixels[8 * 64 + 22] == Pixel(255, 0, 0, 255))
        #expect(pixels[25 * 64 + 32] == Pixel(0, 0, 0, 255))
        #expect(abs(Int(pixels[20 * 64 + 20].z) - 128) <= 1)
    }

    /// One batch takes quads that ask for different features. Each is drawn in
    /// its turn, from its own record and with all it asks for.
    @Test func quadsOfOneBatchKeepTheirFeaturesAndOrder() throws {
        let source = try texture()
        let target = try texture()
        write(
            (0..<(64 * 48)).map { Pixel(UInt8($0 % 64), UInt8($0 / 64), 255, 255) }, to: source)
        let green: Float4 = (0, 1, 0, 0.5)
        let blue: Float4 = (0, 0, 1, 0.5)
        let disc = PlanRect(x: 36, y: 4, w: 16, h: 16)
        let picture = PlanRect(x: 8, y: 24, w: 16, h: 16)
        var plan = scene()
        plan.appendFillQuad(FillQuad(dst: PlanRect(x: 4, y: 4, w: 8, h: 8), color: green))
        plan.appendFillQuad(FillQuad(dst: PlanRect(x: 20.5, y: 4, w: 8, h: 8), color: blue))
        plan.appendFillQuad(
            FillQuad(dst: disc, color: green, maskRRect: RRectMask(rect: disc, radii: (8, 8, 8, 8)))
        )
        plan.appendFillQuad(FillQuad(dst: picture, color: blue))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1), dst: picture,
                src: PlanRect(x: 40, y: 8, w: 16, h: 16), alpha: 1,
                maskRRect: RRectMask(rect: picture, radii: (8, 8, 8, 8))))
        let draws = try frame(plan)
        let batch = try #require(draws.batches.last)
        let quads = draws.quads[batch.first..<(batch.first + batch.count)]
        #expect(Set(quads.map(\.features.rawValue)).count == 5)
        try composer.submit(draws, as: 1, into: .image(target)) { _ in source }
        try composer.drain()
        let pixels = read(target)
        for (x, y, expected) in [
            (2, 2, SIMD4<Double>(2, 2, 255, 255)),
            (6, 6, SIMD4(3, 130.5, 127.5, 255)),
            // Half of this pixel lies within the fill.
            (20, 6, SIMD4(78.75, 4.5, 191.25, 255)),
            (24, 6, SIMD4(139.5, 3, 127.5, 255)),
            (36, 4, SIMD4(36, 4, 255, 255)),
            (44, 12, SIMD4(22, 133.5, 127.5, 255)),
            // The picture's corner shows the fill beneath it.
            (8, 24, SIMD4(131.5, 12, 127.5, 255)),
            (16, 32, SIMD4(48, 16, 255, 255)),
        ] {
            let found = pixels[y * 64 + x]
            for channel in 0..<4 {
                #expect(
                    abs(Double(found[channel]) - expected[channel]) <= 1,
                    "\(found) at \(x), \(y), expected \(expected)")
            }
        }
    }

    /// A quad that covers much of a window is drawn alone, and the small pieces
    /// of a repair together. A pixel gets the same from either.
    @Test func smallPiecesOfLargeQuadsMatchThemWhole() throws {
        let picture = PlanRect(x: 20, y: 10, w: 440, h: 330)
        let panel = PlanRect(x: 100.5, y: 60.25, w: 380, h: 300)
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1), dst: picture,
                src: PlanRect(x: 8, y: 4, w: 300, h: 250), alpha: 1,
                maskRRect: RRectMask(rect: picture, radii: (30, 12, 44, 8))))
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1),
                dst: PlanRect(x: 40, y: -30, w: 512, h: 384),
                src: nil, alpha: 0.5))
        plan.appendFillQuad(
            FillQuad(
                dst: panel, color: (0.3, 0.6, 0.1, 0.4),
                maskRRect: RRectMask(rect: panel, radii: (26, 26, 26, 26))))
        plan.appendFillQuad(
            FillQuad(dst: PlanRect(x: 200, y: 30.5, w: 300, h: 320), color: (0, 0.2, 0.9, 0.3)))
        let pixels = try requireSameInPieces(plan)
        // Along this row each of the four comes to lie over the ones before.
        let row = pixels[(200 * 512)..<(201 * 512)]
        let shown = [5, 30, 60, 150, 300].map { row[row.startIndex + $0] }
        #expect(Set(shown).count == 5)
    }

    /// The same of any quads, however their edges and masks divide them.
    @Test(arguments: UInt64(0)..<32)
    func smallPiecesOfRandomQuadsMatchThemWhole(seed: UInt64) throws {
        var random = Generator(state: seed)
        func number(_ range: ClosedRange<Float>, whole: Bool) -> Float {
            let value = Float.random(in: range, using: &random)
            return whole ? value.rounded() : (value * 8).rounded() / 8
        }
        func rectangle() -> PlanRect {
            let isWhole = Bool.random(using: &random)
            return PlanRect(
                x: number(-60...200, whole: isWhole), y: number(-60...120, whole: isWhole),
                w: number(200...520, whole: isWhole), h: number(200...400, whole: isWhole))
        }
        func radius() -> Float { number(0...90, whole: Bool.random(using: &random)) }
        var plan = FramePlan()
        for _ in 0..<Int.random(in: 3...7, using: &random) {
            let place = rectangle()
            var mask: RRectMask?
            if Int.random(in: 0..<4, using: &random) > 0 {
                // The quad's own corners, or those of something around it.
                let rounded = Bool.random(using: &random) ? place : rectangle()
                mask = RRectMask(rect: rounded, radii: (radius(), radius(), radius(), radius()))
            }
            let alpha = Bool.random(using: &random) ? 1 : number(0.1...0.9, whole: false)
            if Bool.random(using: &random) {
                let green = number(0...1, whole: false)
                plan.appendFillQuad(
                    FillQuad(dst: place, color: (0.8, green, 0.2, alpha), maskRRect: mask))
            } else {
                var shown: PlanRect? = PlanRect(x: 8, y: 4, w: 300, h: 250)
                var place = place
                if Bool.random(using: &random) {
                    shown = nil
                    place = PlanRect(x: place.x.rounded(), y: place.y.rounded(), w: 512, h: 384)
                }
                plan.appendTextureQuad(
                    TextureQuad(
                        role: .content, texture: .init(raw: 1), dst: place, src: shown,
                        alpha: alpha, maskRRect: mask))
            }
        }
        for _ in 0..<2 {
            plan.appendShadowQuad(
                ShadowQuad(
                    shape: rectangle(), cornerRadii: (radius(), radius(), radius(), radius()),
                    blurSigma: number(1...24, whole: false),
                    scale: SIMD2(number(0.5...1.5, whole: false), number(0.5...1.5, whole: false)),
                    color: (0.1, 0, 0.3, number(0.1...0.9, whole: false))))
        }
        _ = try requireSameInPieces(plan)
    }

    /// With no image of it, a shadow is worked out for every pixel.
    @Test(arguments: ShadowReference.cases)
    func aShadowIsItsShapeBlurred(_ test: ShadowReference.Case) throws {
        let area = RegionRect(
            x: 0, y: 0, width: Int32(ShadowReference.width), height: Int32(ShadowReference.height))
        let ground = SIMD3<Float>(test.ground)
        var plan = FramePlan()
        for shadow in test.shadows { plan.appendShadowQuad(shadow) }
        let image = try texture(covering: area)
        try composer.submit(
            frame(plan, covering: area, background: (ground.x, ground.y, ground.z, 1)),
            as: composer.submitted + 1, into: .image(image)
        ) { _ in nil }
        try composer.drain()
        var largest = (apart: 0.0, pixel: 0)
        for (pixel, (found, color)) in zip(read(image), test.colors).enumerated() {
            // Blue is first.
            for channel in 0..<3 {
                let apart = abs(Double(found[2 - channel]) - color[channel])
                if apart > largest.apart { largest = (apart, pixel) }
            }
        }
        #expect(
            largest.apart <= test.tolerance,
            """
            \(test.name) is \(largest.apart) off at \(largest.pixel % ShadowReference.width), \
            \(largest.pixel / ShadowReference.width)
            """)
    }

    /// A material goes through images of its own that hold more than it needs,
    /// and what it leaves in each is the reference's step.
    @Test(
        arguments: MaterialReference.cases + MaterialReference.clear + [MaterialReference.flat])
    func aMaterialIsWhatTheReferenceMakesOfIt(_ test: MaterialReference.Case) throws {
        let area = test.output
        var plan = FramePlan(FrameInfo(width: UInt32(area.width), height: UInt32(area.height)))
        for fill in test.ground { plan.appendFillQuad(fill) }
        for material in test.materials { plan.appendBackdropExecSpec(material) }
        let graph = FrameGraph(
            .init(
                .replayed(FrameComposition(plan, output: area, repair: nil, paints: [:])),
                range: test.isExtended ? .extended : .standard,
                route: test.isExtended
                    ? .composed(repair: nil, converts: true, copies: []) : .direct,
                target: area),
            of: plan)
        try #require(graph.violation == nil)
        var draws = FrameDraws()
        try draws.draw(graph, of: plan, paints: [:], scale: 1, over: (0, 0, 0, 1)) { _ in nil }

        let format: MTLPixelFormat = test.isExtended ? .rgba16Float : .bgra8Unorm
        let target = try texture(covering: area)
        let composed = try texture(.rgba16Float, covering: area)
        var levels: [FrameGraph.Resource: any MTLTexture] = [:]
        func makeImage(_ storage: FrameGraph.Storage, for resources: [FrameGraph.Resource]) throws {
            var bounds = storage.bounds
            bounds.width += 13
            bounds.height += 7
            let image = try texture(format, covering: bounds, for: [.shaderRead, .shaderWrite])
            for resource in resources { levels[resource] = image }
        }
        for level in graph.levels { try makeImage(level.storage, for: level.resources) }
        if let filtered = graph.storage[.filtered] { try makeImage(filtered, for: [.filtered]) }
        var conversion: OutputConversion?
        if test.isExtended {
            let parameters = FinalPassParameters(.init(color: .sRGBDefault, targetBits: 8))
            conversion = try composer.makeConversion(parameters, tables: parameters.makeTables())
        }
        try composer.submit(
            draws, as: composer.submitted + 1, into: .image(target), conversion: conversion
        ) {
            guard case .image(let resource) = $0 else { return nil }
            return resource == .composition ? composed : levels[resource]
        }
        try composer.drain()

        func check(
            _ image: any MTLTexture, _ wanted: [SIMD4<Double>], width: Int, within: Double,
            _ name: String
        ) {
            let found = read(image)
            var largest = (apart: 0.0, pixel: 0)
            for (pixel, color) in wanted.enumerated() {
                let shown = SIMD4<Double>(found[pixel / width * image.width + pixel % width])
                // Blue is first.
                let apart = SIMD4(shown.z, shown.y, shown.x, shown.w) - color
                // What is no number was made with a pixel nobody drew.
                let most = max(apart.max(), -apart.min())
                if most > largest.apart || (apart.x + apart.w).isNaN { largest = (most, pixel) }
            }
            #expect(
                largest.apart <= within,
                """
                \(name) is \(largest.apart) off at \(largest.pixel % width), \
                \(largest.pixel / width)
                """)
        }
        check(target, test.colors, width: test.width, within: test.tolerance, test.name)
        guard !test.isExtended, test.materials.count == 1, let material = test.materials.first,
            material.clearBlurSigma == nil, material.region == PlanRect(area)
        else { return }
        let images = KawaseReference.images(
            of: test.beneath, levels: material.blur.levels, offset: Double(material.blur.offset))
        for (resource, image) in levels {
            guard
                let steps = KawaseReference.index(of: resource, levels: material.blur.levels)
            else { continue }
            check(
                image, images[steps].pixels.map { $0 * 255 }, width: images[steps].width,
                within: Double(steps), "\(resource) of \(test.name)")
        }
    }

    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var value = state
            value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
            value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
            return value ^ (value >> 31)
        }
    }

    /// Draw `plan` over a window whole, then as the small pieces of two repairs,
    /// and require the same of both. Returns the pixels.
    private func requireSameInPieces(_ plan: FramePlan) throws -> [Pixel] {
        let area = RegionRect(x: 0, y: 0, width: 512, height: 384)
        let source = try texture(covering: area)
        let whole = try texture(covering: area)
        let pieced = try texture(covering: area)
        var gradient: [Pixel] = []
        for y in 0..<384 {
            for x in 0..<512 { gradient.append(Pixel(UInt8(x / 2), UInt8(y / 2), 90, 200)) }
        }
        write(gradient, to: source)
        write(Array(repeating: .zero, count: gradient.count), to: pieced)
        func largest(_ draws: FrameDraws) -> Float {
            draws.quads.map {
                let size = $0.area.highHalf - $0.area.lowHalf
                return size.x * size.y
            }.max() ?? 0
        }
        let draws = try frame(plan, covering: area)
        #expect(largest(draws) > 65_536)
        try composer.submit(draws, as: composer.submitted + 1, into: .image(whole)) { _ in source }
        // Two halves of a checkerboard, so that no piece grows into its neighbor.
        for half in 0..<2 {
            let tiles = (0..<48).filter { ($0 % 8 + $0 / 8) % 2 == half }.map {
                RegionRect(x: Int32($0 % 8 * 64), y: Int32($0 / 8 * 64), width: 64, height: 64)
            }
            let pieces = try frame(plan, covering: area, repair: Region(rectangles: tiles))
            #expect(largest(pieces) <= 4096)
            try composer.submit(pieces, as: composer.submitted + 1, into: .image(pieced)) { _ in
                source
            }
        }
        try composer.drain()
        let (expected, found) = (read(whole), read(pieced))
        let wrong = expected.indices.filter { expected[$0] != found[$0] }
        #expect(wrong.isEmpty, "\(wrong.count) pixels, first \(wrong.prefix(4))")
        return expected
    }

    @Test func aRoundedStrokeLeavesItsMiddleEmpty() throws {
        let paint = PaintContentStore.Content(
            commands: [
                PaintCommand(
                    kind: .roundedRect, x: 4, y: 4, w: 56, h: 40, radius: 8, strokeWidth: 3,
                    color: Color(r: 1, g: 0, b: 0, a: 1), stroke: true)
            ], width: 64, height: 48)
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .paint, texture: .init(raw: 42), dst: PlanRect(output), src: nil, alpha: 1))
        let frame = try frame(plan, paints: [.init(raw: 42): paint])
        #expect(frame.batches.contains { $0.program == .shape })
        let target = try texture()
        try composer.submit(frame, as: 1, into: .image(target)) { _ in nil }
        try composer.drain()
        let pixels = read(target)
        #expect(pixels[4 * 64 + 32].z == 255)
        #expect(pixels[24 * 64 + 32].z == 0)
        #expect(pixels[4 * 64 + 4].z == 0)
    }
}
