@testable import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import NucleusGraphics
internal import NucleusRendering
import Testing

@testable import Renderer

/// The final pass converts an output's extended-sRGB composition into what
/// its display is sent. The colorimetry is checked against published values;
/// the shader is checked on the GPU against `FinalPassParameters.evaluate`,
/// the same steps evaluated on the CPU.
@Suite struct FinalPassTests {
    static let sRGB8 = OutputColorPipeline(color: .sRGBDefault, targetBits: 8)

    @Test func finalPassRepairsFromEachImagesLastSubmission() {
        final class Slot {}
        let slots = [Slot(), Slot(), Slot()]
        defer { withExtendedLifetime(slots) {} }
        let history = FinalPassHistory()
        let targets = slots.map { history.target(for: $0) }
        let left = RegionRect(x: 5, y: 7, width: 4, height: 6)
        let right = RegionRect(x: 29, y: 11, width: 2, height: 8)
        func draw(_ index: Int, _ damage: Region?, _ pipeline: OutputColorPipeline? = Self.sRGB8)
            -> Region?
        {
            let repair = targets[index].begin(pipeline: pipeline, damage: damage)
            targets[index].submitted()
            return repair
        }
        #expect(draw(0, nil) == nil)
        #expect(draw(1, Region(left)) == nil)
        #expect(draw(2, Region(right)) == nil)
        #expect(draw(0, Region()) == Region(rectangles: [left, right]))
        #expect(draw(1, Region()) == Region(right))
        // A discarded recording cannot establish new contents.
        _ = targets[0].begin(pipeline: Self.sRGB8, damage: Region(left))
        #expect(draw(0, Region()) == nil)
        #expect(draw(1, Region()) == Region(left))
        var warm = Self.sRGB8
        warm.nightLightKelvin = 3400
        #expect(draw(1, Region(), warm) == nil)
        #expect(draw(0, Region(), warm) == nil)
        #expect(draw(0, Region(right), warm) == Region(right))
        #expect(draw(1, nil, warm) == nil)
        #expect(draw(0, Region(), warm) == nil)
        #expect(draw(1, Region(), nil) == nil)
        #expect(draw(0, Region(), warm) == nil)
        #expect(draw(0, Region(), warm) == Region(RegionRect(x: 0, y: 0, width: 1, height: 1)))
        history.invalidate()
        #expect(draw(0, Region(right), warm) == nil)
    }

    private static func display(
        _ primaries: DisplayPrimaries, _ transfer: OutputTransferFunction = .sRGB,
        lut: OutputColorLUT? = nil
    ) -> OutputColorState {
        OutputColorState(
            source: .edid, primaries: primaries, transfer: transfer,
            luminance: .sRGBReference, lut: lut)
    }

    @Test func surfaceOpacityFollowsCompositionAndFinalPass() {
        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 64, height: 64),
            pixelSize: PixelSize(width: 64, height: 64),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
        var plan = FramePlan()
        let rect = PlanRect(x: 0, y: 0, w: 64, h: 64)
        var tree = LayerTree()
        var publication = RenderPublication()
        let snapshot = publication.publish(&tree, revision: 1)
        func output(_ pipeline: OutputColorPipeline? = nil, _ replacement: FramePlan? = nil)
            -> PreparedFrame
        {
            FrameDraft(
                FrameDriver.FramePlanRequest(
                    snapshot: snapshot, target: target, frame: FrameInfo(outputId: 1)),
                plan: replacement ?? plan, content: FrameContent(), planNs: 0
            ).prepared(
                with: FrameDraft.Facts(
                    generations: FrameGenerations(), contentRange: .standard,
                    colorPipeline: pipeline))
        }
        plan.appendTextureQuad(TextureQuad(dst: rect, src: rect, alpha: 0.5))
        #expect(output().isOpaque)
        plan.appendFillQuad(
            FillQuad(dst: rect, color: (0, 0, 0, 0.999), blendMode: .src))
        #expect(!output().isOpaque)
        #expect(output(Self.sRGB8).isOpaque)
        var replacement = FramePlan()
        replacement.appendTextureQuad(
            TextureQuad(dst: rect, src: rect, alpha: 1, blendMode: .src))
        #expect(!output(nil, replacement).isOpaque)
    }

    @Test func anSRGBDisplayIsTheIdentity() {
        let parameters = FinalPassParameters(Self.sRGB8)
        #expect(parameters.isIdentity)
        for value: Float in [0, 0.02, 0.2, 0.5, 0.8, 1] {
            let out = parameters.evaluate(SIMD3(repeating: value))
            #expect(abs(out.x - value) < 1e-4 && abs(out.z - value) < 1e-4, "\(value) → \(out)")
        }
        #expect(Self.sRGB8.preservesSRGB)
    }

    /// sRGB red on a Display P3 display is P3's (0.9175, 0.2003, 0.1386),
    /// the published conversion, not P3's own red.
    @Test func sRGBRedOnADisplayP3DisplayLandsOnSRGBRed() {
        let parameters = FinalPassParameters(
            OutputColorPipeline(color: Self.display(.displayP3), targetBits: 8))
        #expect(!parameters.isIdentity)
        let red = parameters.evaluate(SIMD3(1, 0, 0))
        #expect(abs(red.x - 0.9175) < 2e-3 && abs(red.y - 0.2003) < 2e-3, "\(red)")
        #expect(abs(red.z - 0.1386) < 2e-3, "\(red)")
        let white = parameters.evaluate(SIMD3(1, 1, 1))
        #expect(abs(white.x - 1) < 1e-4 && abs(white.y - 1) < 1e-4 && abs(white.z - 1) < 1e-4)
    }

    /// A color beyond the display clips: negatives to zero, and a color above
    /// one down along its own hue.
    @Test func colorsBeyondTheDisplayClipKeepingTheirHue() {
        let parameters = FinalPassParameters(Self.sRGB8)
        let bright = parameters.evaluate(SIMD3(1.2, 0.6, -0.1))
        #expect(abs(bright.x - 1) < 1e-4 && bright.z == 0)
        let linearRatio = ColorMath.decodeSRGB(bright.y)
        let expected = ColorMath.decodeSRGB(0.6) / ColorMath.decodeSRGB(1.2)
        #expect(abs(linearRatio - expected) < 1e-3)
    }

    /// A 600 cd/m² HDR10 display with SDR white at 203 cd/m².
    private static let hdr10 = OutputColorState(
        hdrFacts: DisplayColorFacts(
            primaries: .displayP3, supportsPQ: true, supportsBT2020: true,
            desiredMaxLuminance: 600, desiredMaxFrameAverageLuminance: 400,
            desiredMinLuminance: 0.05, colorspaces: ["Default", "BT2020_RGB"],
            acceptsHDRMetadata: true),
        sdrWhite: 203)!

    /// The extended-sRGB value whose linear light is `linear`.
    private static func extended(_ linear: Float) -> Float { ColorMath.encodeSRGB(linear) }

    /// In HDR10 the working space's one is SDR white: white lands on the PQ
    /// code of 203 cd/m², an SDR gray on the PQ code of its share of that,
    /// and a highlight below the knee on the PQ code of its own luminance.
    /// A highlight far beyond the display rolls off onto its peak.
    @Test func hdr10PutsSDRWhiteAndHighlightsOnTheirPQCodes() {
        let state = Self.hdr10
        #expect(state.hdr != nil && state.primaries == .bt2020 && state.headroom > 2.9)
        let parameters = FinalPassParameters(OutputColorPipeline(color: state, targetBits: 10))
        #expect(!parameters.isIdentity)
        func pq(_ nits: Float) -> Float { ColorMath.encodePQ(nits / 10_000) }
        let white = parameters.evaluate(SIMD3(repeating: 1))
        #expect(abs(white.x - pq(203)) < 1e-3 && abs(white.z - pq(203)) < 1e-3, "\(white)")
        let gray = parameters.evaluate(SIMD3(repeating: 0.5))
        let grayNits = ColorMath.decodeSRGB(0.5) * 203
        #expect(abs(gray.y - pq(grayNits)) < 1e-3, "\(gray)")
        let highlight = parameters.evaluate(SIMD3(repeating: Self.extended(2)))
        #expect(abs(highlight.y - pq(406)) < 1e-3, "\(highlight)")
        let beyond = parameters.evaluate(SIMD3(repeating: Self.extended(50)))
        #expect(abs(beyond.y - pq(600)) < 1e-3, "\(beyond)")
        // The roll-off keeps a highlight's hue and stays below the peak.
        let reddish = parameters.evaluate(SIMD3(Self.extended(2.8), Self.extended(1.4), 0))
        #expect(reddish.x < pq(600) && reddish.x > pq(406) && reddish.y < reddish.x)
    }

    /// SDR white follows the configuration, and an output that cannot run
    /// HDR10 has no HDR state.
    @Test func hdr10FollowsSDRWhiteAndNeedsTheDisplaysSupport() {
        let dim = OutputColorState(
            hdrFacts: DisplayColorFacts(
                supportsPQ: true, supportsBT2020: true, colorspaces: ["BT2020_RGB"],
                acceptsHDRMetadata: true),
            sdrWhite: 120)!
        // Without a peak in its EDID a display is taken to reach 1000 cd/m².
        #expect(dim.luminance.referenceWhite == 120 && dim.luminance.maximum == 1_000)
        let white = FinalPassParameters(OutputColorPipeline(color: dim, targetBits: 10))
            .evaluate(SIMD3(repeating: 1))
        #expect(abs(white.x - ColorMath.encodePQ(0.012)) < 1e-3, "\(white)")
        #expect(
            OutputColorState(
                hdrFacts: DisplayColorFacts(supportsPQ: true, supportsBT2020: true),
                sdrWhite: 203) == nil)
    }

    /// Night light at daylight changes nothing; lower, it keeps the
    /// brightest channel at full and lowers blue most.
    @Test func nightLightWarmsWhite() {
        let daylight = FinalPassParameters(
            OutputColorPipeline(color: .sRGBDefault, nightLightKelvin: 6500, targetBits: 8))
        #expect(daylight.isIdentity)
        let warm = FinalPassParameters(
            OutputColorPipeline(color: .sRGBDefault, nightLightKelvin: 3400, targetBits: 8))
        let white = warm.evaluate(SIMD3(1, 1, 1))
        #expect(abs(white.x - 1) < 1e-4 && white.y < 0.95 && white.z < white.y, "\(white)")
        #expect(
            !OutputColorPipeline(color: .sRGBDefault, nightLightKelvin: 3400, targetBits: 8)
                .preservesSRGB)
    }

    /// A gamma ramp is the last stage: an inverting ramp inverts what the
    /// display would have been sent.
    @Test func aGammaRampIsTheLastStage() {
        let size = OutputGammaRamp.size
        let inverse = (0..<size).map { UInt16(65535 - $0 * 65535 / (size - 1)) }
        let parameters = FinalPassParameters(
            OutputColorPipeline(
                color: .sRGBDefault,
                gammaRamp: OutputGammaRamp(red: inverse, green: inverse, blue: inverse),
                targetBits: 8))
        #expect(!parameters.isIdentity)
        let out = parameters.evaluate(SIMD3(repeating: 0.25))
        #expect(abs(out.x - 0.75) < 2e-3, "\(out)")
    }

    // MARK: On the GPU

    /// What the final pass writes for `pixels` (RGB triples, `width` wide)
    /// through `pipeline`, read back as 8-bit RGBA.
    @MainActor
    private static func run(
        _ pipeline: OutputColorPipeline, width: Int, height: Int, pixels: [SIMD3<Float>]
    ) throws -> [UInt8] {
        var result: [UInt8] = []
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "FinalPassTests"
        ) { _, context, recorder in
            let pass = try requireValue(
                unsafe FinalPass(recorder: recorder), "the final pass did not compile")
            let halves = pixels.flatMap {
                [Float16($0.x), Float16($0.y), Float16($0.z), 1].map(\.bitPattern)
            }
            let raster = nucleus.skia.makeRasterImageRGBAHalf(
                Int32(width), Int32(height), halves.span)
            let source = unsafe recorder.makeTextureImage(raster)
            try requireTrue(unsafe source.isValid(), "the source did not upload")
            let target = unsafe recorder.makeOffscreenSurface(
                Int32(width), Int32(height), nucleus.skia.SurfaceRange.standard)
            try requireTrue(
                unsafe pass.draw(source, onto: target, outputID: 1, pipeline: pipeline),
                "the final pass did not draw")
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: context, recording: recorder.snapRecording(), serial: 1),
                "the frame did not complete")
            result = try requireValue(
                unsafe readGraphiteSurfaceRGBA(context: context, surface: target),
                "readback failed")
        }
        return result
    }

    /// Each pixel's written values against the reference, before dithering:
    /// within the dither's half step, the rounding's half step, and
    /// half-float table precision, and on average within half a step.
    private static func expectMatches(
        _ written: [UInt8], _ pixels: [SIMD3<Float>], _ pipeline: OutputColorPipeline,
        tolerance: Float = 1.1
    ) {
        let parameters = FinalPassParameters(pipeline)
        var total: Float = 0
        defer {
            let mean = total / Float(pixels.count * 3)
            #expect(mean < 0.45, "the mean error is \(mean) steps")
        }
        for (index, pixel) in pixels.enumerated() {
            let expected = parameters.evaluate(pixel) * 255
            let got = SIMD3(
                Float(written[index * 4]), Float(written[index * 4 + 1]),
                Float(written[index * 4 + 2]))
            let difference: SIMD3<Float> = got - expected
            let error = max(abs(difference.x), abs(difference.y), abs(difference.z))
            total += abs(difference.x) + abs(difference.y) + abs(difference.z)
            #expect(
                error <= tolerance, "pixel \(index) \(pixel): wrote \(got), expected \(expected)")
            if error > tolerance { return }
        }
    }

    /// On an sRGB display every 8-bit code comes back within one step.
    @Test @MainActor func gpuHeadless_anSRGBDisplaysFinalPassIsTheIdentity() throws {
        var pixels: [SIMD3<Float>] = (0..<256).map { SIMD3(repeating: Float($0) / 255) }
        pixels += (0..<256).map { SIMD3(Float($0) / 255, Float(255 - $0) / 255, 0.5) }
        let written = try Self.run(Self.sRGB8, width: 256, height: 2, pixels: pixels)
        for (index, pixel) in pixels.enumerated() {
            let code: [Int] = [pixel.x, pixel.y, pixel.z].map { Int(($0 * 255).rounded()) }
            for channel in 0..<3 {
                let difference = abs(Int(written[index * 4 + channel]) - code[channel])
                #expect(difference <= 1, "pixel \(index) channel \(channel)")
                if difference > 1 { return }
            }
        }
    }

    /// The shader agrees with the reference on a Display P3 display, a
    /// gamma 2.2 display with night light, and a LUT profile's cube.
    @Test @MainActor func gpuHeadless_theShaderAgreesWithTheReference() throws {
        var pixels: [SIMD3<Float>] = []
        var seed: UInt32 = 12345
        func next() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        for _ in 0..<512 { pixels.append(SIMD3(next(), next(), next()) * 1.2 - 0.1) }
        // A cube that is no simple curve: each channel is a mix of the inputs.
        let size = 17
        var cube: [Float] = []
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let (x, y, z) = (
                        Float(r) / Float(size - 1), Float(g) / Float(size - 1),
                        Float(b) / Float(size - 1)
                    )
                    cube += [0.8 * x + 0.2 * y * y, y * (0.5 + 0.5 * z), z * z]
                }
            }
        }
        let pipelines = [
            OutputColorPipeline(color: Self.display(.displayP3), targetBits: 8),
            OutputColorPipeline(
                color: Self.display(.sRGB, .gamma(2.2)), nightLightKelvin: 4000, targetBits: 8),
            OutputColorPipeline(
                color: Self.display(.sRGB, lut: OutputColorLUT(size: size, values: cube)),
                targetBits: 8),
        ]
        for pipeline in pipelines {
            let written = try Self.run(pipeline, width: 64, height: 8, pixels: pixels)
            Self.expectMatches(written, pixels, pipeline)
        }
        // HDR10 through highlights far past the display's peak.
        let highlights = pixels.map { $0 * 2.6 }
        let hdr = OutputColorPipeline(color: Self.hdr10, targetBits: 8)
        let written = try Self.run(hdr, width: 64, height: 8, pixels: highlights)
        Self.expectMatches(written, highlights, hdr)
    }

    /// A shallow gradient dithers: each 16 × 16 block averages to the
    /// gradient's own value, well inside the half step that quantizing
    /// without dither leaves.
    @Test @MainActor func gpuHeadless_aShallowGradientDithersToItsValue() throws {
        let (width, height) = (512, 64)
        var pixels: [SIMD3<Float>] = []
        for _ in 0..<height {
            for x in 0..<width {
                pixels.append(SIMD3(repeating: 0.2 + 0.03 * Float(x) / Float(width - 1)))
            }
        }
        let written = try Self.run(Self.sRGB8, width: width, height: height, pixels: pixels)
        var worst: Float = 0
        for blockY in stride(from: 0, to: height, by: 16) {
            for blockX in stride(from: 0, to: width, by: 16) {
                var sum: Float = 0
                var truth: Float = 0
                for y in blockY..<blockY + 16 {
                    for x in blockX..<blockX + 16 {
                        sum += Float(written[(y * width + x) * 4])
                        truth += pixels[y * width + x].x * 255
                    }
                }
                worst = max(worst, abs(sum - truth) / 256)
            }
        }
        #expect(worst < 0.2, "the worst block is \(worst) steps from its value")
        // Without dither a block would sit up to half a step off; dithering
        // spreads each row across neighboring codes.
        let row = Array(stride(from: 0, to: width * 4, by: 4).map { written[$0] })
        #expect(Set(row[0..<32]).count >= 2)
    }

    /// A gamma ramp reaches the GPU as the last stage.
    @Test @MainActor func gpuHeadless_aGammaRampInvertsTheOutput() throws {
        let size = OutputGammaRamp.size
        let inverse = (0..<size).map { UInt16(65535 - $0 * 65535 / (size - 1)) }
        let pipeline = OutputColorPipeline(
            color: .sRGBDefault,
            gammaRamp: OutputGammaRamp(red: inverse, green: inverse, blue: inverse),
            targetBits: 8)
        let pixels: [SIMD3<Float>] = (0..<64).map { SIMD3(repeating: Float($0) / 63) }
        let written = try Self.run(pipeline, width: 64, height: 1, pixels: pixels)
        Self.expectMatches(written, pixels, pipeline)
    }

    /// An output its final pass converts composes in half-float, and a frame
    /// that changes nothing there is still nothing new: neither recorded nor
    /// presented.
    @Test @MainActor func gpuHeadless_anUnchangedFrameThroughTheFinalPassDrawsNothingNew() throws {
        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 64, height: 64),
            pixelSize: PixelSize(width: 64, height: 64),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
        ]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        var update = LayerPropertyUpdate(nodeId: 1)
        update.backgroundColor = Color(0.9, 0.5, 0.1, 1)
        transaction.propertyUpdates = [update]
        var tree = LayerTree()
        var publication = RenderPublication()
        guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
            Issue.record("scene setup was rejected")
            return
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "FinalPassTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()
            @MainActor func plan(_ serial: UInt64) -> PreparedFrame {
                let snapshot = publication.publish(&tree, revision: serial)
                return driver.prepare(
                    FrameDriver.FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial)),
                    content: resolver, colorPipeline: Self.sRGB8)
            }
            let first = plan(1)
            #expect(first.contentRange == .standard && first.compositionRange == .extended)
            let scanout = unsafe driver.recorder.makeOffscreenSurface(64, 64, .standard)
            let result = try unsafe requireValue(
                driver.render(first, into: scanout, resolver: resolver) { recording, _ in
                    unsafe context.submitAsync(recording, 1)
                },
                "the first frame failed")
            #expect(result.submitted)
            try requireTrue(
                unsafe waitForGraphiteSerial(context: context, serial: 1),
                "the first frame did not complete")
            // Publication drained the structural changes. Accept the first frame.
            driver.commitSubmittedSnapshot(output: 1)
            #expect(plan(2).drawsNothingNew)
        }
    }

    /// A pointer the frame draws itself shows where it is and leaves nothing
    /// where it was, in an image repaired frame after frame, whether or not
    /// the output's colors are converted.
    @Test(arguments: [false, true])
    @MainActor func gpuHeadless_aMovingPointerLeavesNoTrace(converts: Bool) throws {
        let side: Int32 = 64
        let target = RenderTarget(
            outputId: 1,
            logicalRect: LogicalRect(x: 0, y: 0, width: 64, height: 64),
            pixelSize: PixelSize(width: 64, height: 64),
            scale: 1, fractionalScale: 1, overlayUsableArea: UsableArea())
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: 1, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 64, h: 64))
        ]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        var update = LayerPropertyUpdate(nodeId: 1)
        update.backgroundColor = Color(0.8, 0.4, 0.2, 1)
        transaction.propertyUpdates = [update]
        var tree = LayerTree()
        var publication = RenderPublication()
        guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
            Issue.record("scene setup was rejected")
            return
        }
        let background: [Float] = [204, 102, 51]
        // Half-transparent and premultiplied, in BGRA.
        let pixels = [[UInt8]](repeating: [16, 96, 32, 128], count: 12 * 12).flatMap { $0 }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "FinalPassTests"
        ) { _, context, _ in
            let driver = try requireValue(
                unsafe FrameDriver(
                    context: context, resourceHost: SwiftResourceHost(),
                    wakeSink: RendererTestWakeSink()),
                "could not create the frame driver")
            defer { driver.shutdown() }
            let resolver = TestFrameResourceResolver()
            let history = FinalPassHistory()
            let scanout = unsafe driver.recorder.makeOffscreenSurface(side, side, .standard)
            var previous: OutputCursor?
            var full: [Bool] = []
            // Overlapping its last place, far from it, over an edge, and gone.
            let places: [(Int32, Int32)?] = [(10, 10), (14, 12), (40, 45), (58, -4), nil]
            for (index, place) in places.enumerated() {
                let serial = UInt64(index + 1)
                let pointer = place.map {
                    OutputCursor(
                        pixels: pixels, width: 12, height: 12, x: $0.0, y: $0.1, generation: 1)
                }
                let snapshot = publication.publish(&tree, revision: serial)
                let frame = driver.prepare(
                    FrameDriver.FramePlanRequest(
                        snapshot: snapshot, damage: snapshot.damage, target: target,
                        frame: FrameInfo(outputId: 1, frameSerial: serial)),
                    content: resolver, colorPipeline: converts ? Self.sRGB8 : nil,
                    cursor: CursorComposition(previous: previous, image: pointer))
                full.append(frame.damage.full)
                let submitted = unsafe driver.render(
                    frame, into: scanout, resolver: resolver,
                    finalPassTarget: history.target(for: history)
                ) { recording, _ in unsafe context.submitAsync(recording, serial) }?.submitted
                try requireTrue(submitted == true, "frame \(serial) was not submitted")
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "frame \(serial) did not complete")
                driver.commitSubmittedSnapshot(output: 1)
                previous = pointer
                let shown = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: scanout),
                    "no readback")
                var wrong = 0
                for y in 0..<side {
                    for x in 0..<side {
                        let covered =
                            place.map { x >= $0.0 && x < $0.0 + 12 && y >= $0.1 && y < $0.1 + 12 }
                            ?? false
                        for channel in 0..<3 {
                            let over: Float = [32, 96, 16][channel]
                            let expected =
                                covered
                                ? over + background[channel] * (1 - 128.0 / 255)
                                : background[channel]
                            let value = Float(shown[Int(y * side + x) * 4 + channel])
                            if abs(value - expected) > 2 { wrong += 1 }
                        }
                    }
                }
                #expect(wrong == 0, "pointer \(index) left \(wrong) channels wrong")
            }
            #expect(full == [true, false, false, false, false])
        }
    }
}
