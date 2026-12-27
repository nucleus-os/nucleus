import FrameExecution
@testable import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import NucleusGraphics
import Testing
import Vulkan
import VulkanC

@testable import Renderer

// accumulation + the same-content suppression decision (hardware-independent),
// plus the shadow rasterizer + repaint-vs-suppress
// counting over the mandatory headless Graphite lane.
@Suite struct TextureProducerTests {
    @Test func producerWorkStats() {
        var a = ProducerWorkStats()
        #expect(!a.hasWork && a.total == 0, "stats-empty")
        a.paintRepaint = 2
        a.shadowRepaint = 3
        #expect(a.total == 5 && a.hasWork, "stats-total")
        var b = ProducerWorkStats()
        b.shadowRepaint = 1
        a.merge(b)
        #expect(a.shadowRepaint == 4, "stats-merge")
    }

    @Test func suppressionDecision() {
        // Hardware-independent via raster upload.
        let registry = TextureRegistry()
        let producer = TextureProducer(registry: registry)
        let key = PaintCacheKey(
            layerId: 5, revision: 1, width: 2, height: 2)
        #expect(producer.handle(for: key) == nil, "producer-cache-starts-empty")
        #expect(
            key
                != PaintCacheKey(
                    layerId: 5, revision: 1, width: 3, height: 2),
            "raster-width-is-cache-identity")
        #expect(
            key
                != PaintCacheKey(
                    layerId: 5, revision: 1, width: 2, height: 3),
            "raster-height-is-cache-identity")
        #expect(
            key
                != PaintCacheKey(
                    layerId: 5, revision: 1,
                    imageDependencies: PaintImageDependencies(versions: [
                        ImageDependencyVersion(
                            handle: 9, version: 1, phase: .ready(generation: 1))
                    ]),
                    width: 2, height: 2),
            "resolved-image-generation-is-cache-identity")
        let trafficLightsAtOnePointFive = PaintCacheKey(
            layerId: 5, revision: 1,
            width: Int32((72.0 * 1.5).rounded(.up)),
            height: Int32((28.0 * 1.5).rounded(.up)))
        #expect(trafficLightsAtOnePointFive.width == 108)
        #expect(trafficLightsAtOnePointFive.height == 42)

        let oldAtOnePointFive = PaintCacheKey(
            layerId: 5, revision: 1, width: 108, height: 42)
        let oldAtTwo = PaintCacheKey(
            layerId: 5, revision: 1, width: 144, height: 56)
        let current = PaintCacheKey(
            layerId: 5, revision: 2, width: 108, height: 42)
        #expect(
            TextureProducer.supersededKeys(
                in: [oldAtOnePointFive, oldAtTwo, current],
                replacing: current) == [oldAtOnePointFive, oldAtTwo])

        let decoded = PaintCacheKey(
            layerId: 5, revision: 2,
            imageDependencies: PaintImageDependencies(versions: [
                ImageDependencyVersion(
                    handle: 9, version: 1, phase: .ready(generation: 1))
            ]),
            width: 108, height: 42)
        #expect(
            TextureProducer.supersededKeys(
                in: [current, decoded], replacing: decoded) == [current])
    }

    @Test func gpuHeadless_shadowReferencesFollowLayersAndOutputs() throws {
        let registry = TextureRegistry()
        let producer = TextureProducer(registry: registry)
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Shadow sharing"
        ) { _, _, recorder in
            defer { registry.clear() }
            var shadow = ShadowDecoration(
                width: 64, height: 48,
                shapeRect: PlanRect(x: 12, y: 12, w: 40, h: 24),
                cornerRadii: (8, 7, 6, 5), blurSigma: 4, color: (0, 0, 0, 0.6))
            func render(_ layer: UInt64, _ output: UInt64) throws -> UInt64 {
                try requireValue(
                    unsafe producer.produceShadow(
                        recorder: recorder, layerId: layer, outputID: output, shadow: shadow),
                    "missing shadow")
            }
            let original = try render(1, 1)
            #expect(try render(2, 1) == original)
            #expect(try render(1, 2) == original)
            #expect(producer.drainStats().shadowRepaint == 1)
            shadow.cornerRadii.w += 1
            let rounded = try render(1, 1)
            #expect(rounded != original)
            #expect(try render(2, 1) == rounded)
            #expect(producer.cachedTextureCount == 2)
            producer.dropOutput(2)
            #expect(registry.count == 1)
            producer.evict(layerId: 1)
            #expect(try render(2, 1) == rounded)
            shadow.blurSigma += 0.25
            #expect(try render(2, 1) != rounded)
            #expect(registry.count == 1)
            producer.retainOnly(liveLayerIds: [])
            #expect(registry.count == 0)
            #expect(producer.cachedTextureCount == 0)
        }
    }

    /// A texture whose rasterization was in a discarded recording holds
    /// nothing: it leaves the cache and its content is rasterized again. One
    /// a submitted recording carried stays.
    @Test func gpuHeadless_aDiscardedRecordingsTexturesLeaveTheCache() throws {
        let registry = TextureRegistry()
        let producer = TextureProducer(registry: registry)
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "TextureProducerTests discard"
        ) { _, _, recorder in
            let shadow = ShadowDecoration(
                width: 64, height: 48,
                shapeRect: PlanRect(x: 12, y: 12, w: 40, h: 24),
                cornerRadii: (8, 7, 6, 5), blurSigma: 4, color: (0, 0, 0, 0.6))
            func produce(layer: UInt64) throws -> UInt64 {
                var decoration = shadow
                if layer != 10 { decoration.color.w = 0.8 }
                return try requireValue(
                    unsafe producer.produceShadow(
                        recorder: recorder, layerId: layer, outputID: 1, shadow: decoration),
                    "shadow rasterization failed")
            }

            let kept = try produce(layer: 10)
            producer.recordingSubmitted()
            let lost = try produce(layer: 11)
            #expect(try produce(layer: 12) == lost)
            _ = producer.drainStats()

            producer.recordingDiscarded()
            let lostIsReleased = unsafe registry.resolve(.renderer(lost)) == nil
            #expect(lostIsReleased)
            let keptIsHeld = unsafe registry.resolve(.renderer(kept))?.isValid() == true
            #expect(keptIsHeld)

            #expect(try produce(layer: 10) == kept)
            #expect(producer.drainStats().shadowRepaint == 0)
            let again = try produce(layer: 11)
            #expect(producer.drainStats().shadowRepaint == 1)
            let againIsHeld = unsafe registry.resolve(.renderer(again))?.isValid() == true
            #expect(againIsHeld)

            // The layer's cache follows it out as before.
            producer.evict(layerId: 11)
            let evicted = unsafe registry.resolve(.renderer(again)) == nil
            #expect(evicted)
        }
    }

    @Test func gpuHeadless_decorationRasterization() throws {
        let registry = TextureRegistry()
        let producer = TextureProducer(registry: registry)
        let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]

        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "TextureProducerTests"
        ) { _, context, recorder in
            var shadow = ShadowDecoration(
                width: 64, height: 48,
                shapeRect: PlanRect(x: 12, y: 12, w: 40, h: 24),
                cornerRadii: (8, 7, 6, 5), blurSigma: 4, color: (0, 0, 0, 0.6))

            // Paint dependencies change independently of the physical shadow.
            let firstShadowValue = unsafe producer.produceShadow(
                recorder: recorder, layerId: 10,
                outputID: 1, shadow: shadow)
            let firstShadow = try requireValue(
                firstShadowValue,
                "initial shadow rasterization failed")
            #expect(producer.drainStats().shadowRepaint == 1)
            producer.evictPaint(layerId: 10)
            let unchangedShadowValue = unsafe producer.produceShadow(
                recorder: recorder, layerId: 10,
                outputID: 1, shadow: shadow)
            let unchangedShadow = try requireValue(
                unchangedShadowValue,
                "cached shadow lookup failed")
            #expect(producer.drainStats().shadowRepaint == 0)
            shadow.shape.z -= 0.25
            let updatedShadowValue = unsafe producer.produceShadow(
                recorder: recorder, layerId: 10,
                outputID: 1, shadow: shadow)
            let updatedShadow = try requireValue(
                updatedShadowValue,
                "updated shadow rasterization failed")
            #expect(producer.drainStats().shadowRepaint == 1)
            #expect(firstShadow == unchangedShadow)
            #expect(firstShadow != updatedShadow)

            // A path command's geometry rides the payload blob.
            var linePayload: [UInt8] = []
            let lineSlice = try requireValue(
                PaintPayload.append(
                    to: &linePayload, verbs: [.move, .line], points: [0, 17, 24, 17]),
                "line payload encoding failed")

            let paintCommands = [
                PaintCommand(
                    kind: .rect, x: 0, y: 0, w: 24, h: 18, color: Color(r: 1, g: 0, b: 0, a: 1)),
                PaintCommand(
                    kind: .roundedRect, x: 4, y: 4, w: 12, h: 8, radius: 3,
                    color: Color(r: 0, g: 1, b: 0, a: 0.8)),
                PaintCommand(
                    kind: .path, x: 0, y: 17, w: 24, h: 0, strokeWidth: 2,
                    color: Color(r: 0, g: 0, b: 1, a: 1),
                    payloadOffset: lineSlice.offset, payloadLength: lineSlice.length, stroke: true),
                PaintCommand(kind: .image, x: 2, y: 2, w: 8, h: 8, imageHandle: 77),
                PaintCommand(
                    kind: .textLayout, x: 1, y: 1, w: 20, h: 10,
                    color: Color(r: 1, g: 1, b: 1, a: 1), textLayoutHandle: 123),
            ]
            let decodedPaintImage = nucleus.skia.makeRasterImageRGBA(
                2, 2, pixels.span)
            let paintImage = unsafe recorder.makeTextureImage(decodedPaintImage)
            let production = PaintProduction(
                layerID: 12, revision: 1,
                content: .init(
                    commands: paintCommands, payload: linePayload, width: 24, height: 18),
                scale: 2, localDamage: nil)
            let paintHandle = unsafe producer.producePaintCommands(
                recorder: recorder, outputID: 1, production: production, range: .standard,
                resolveImage: { handle in
                    unsafe handle == 77 ? paintImage : nil
                },
                resolveEffect: { _ in nil })
            #expect(producer.drainStats().paintRepaint == 1)
            let paintHandle2 = unsafe producer.producePaintCommands(
                recorder: recorder, outputID: 1, production: production, range: .standard,
                resolveImage: { handle in
                    unsafe handle == 77 ? paintImage : nil
                },
                resolveEffect: { _ in nil })
            let firstPaint = try requireValue(
                paintHandle.first, "initial paint rasterization failed")
            let secondPaint = try requireValue(
                paintHandle2.first, "cached paint lookup failed")
            #expect(firstPaint == secondPaint)
            #expect(producer.drainStats().paintRepaint == 0)

            // Painting 2 changed a corner of 1, which is cached. Painting 4
            // changed a corner of 3, which was never painted.
            for (revision, since, preserved) in [(2, 1, 1), (4, 3, 0)] as [(UInt64, UInt64, UInt64)]
            {
                let changed = PaintProduction(
                    layerID: 12, revision: revision, content: production.content, scale: 2,
                    localDamage: PaintDamage(
                        rect: RenderRect(x: 0, y: 0, w: 4, h: 4),
                        paintings: [PaintContentHandle(raw: since)]))
                let painted = unsafe producer.producePaintCommands(
                    recorder: recorder, outputID: 1, production: changed, range: .standard,
                    resolveImage: { handle in
                        unsafe handle == 77 ? paintImage : nil
                    },
                    resolveEffect: { _ in nil })
                #expect(painted.count == 1)
                let stats = producer.drainStats()
                #expect(stats.paintPartialRepaint == preserved)
                #expect(stats.paintFullRepaint == 1 - preserved)
            }

            let recording = unsafe recorder.snapRecording()
            let submissionCompleted = unsafe submitGraphiteAndWait(
                context: context, recording: recording, serial: 1)
            try requireTrue(
                submissionCompleted,
                "texture producer submission did not complete")

            // GPU-backed images must not outlive the context: drop them here.
            registry.clear()
        }
    }
}
