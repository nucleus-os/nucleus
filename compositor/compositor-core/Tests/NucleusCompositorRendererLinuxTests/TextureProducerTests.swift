@testable import NucleusFramePlanning
import NucleusRenderModel
import NucleusSkiaGraphiteBridge
import NucleusGraphics
import Testing
import Vulkan
import VulkanC

@testable import NucleusRenderer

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
        let key = ProducerCacheKey(
            layerId: 5, revision: 1, width: 2, height: 2, kind: .paint)
        #expect(producer.handle(for: key) == nil, "producer-cache-starts-empty")
        #expect(
            key
                != ProducerCacheKey(
                    layerId: 5, revision: 1, width: 3, height: 2, kind: .paint),
            "raster-width-is-cache-identity")
        #expect(
            key
                != ProducerCacheKey(
                    layerId: 5, revision: 1, width: 2, height: 3, kind: .paint),
            "raster-height-is-cache-identity")
        #expect(
            key
                != ProducerCacheKey(
                    layerId: 5, revision: 1,
                    imageDependencies: PaintImageDependencies(versions: [
                        ImageDependencyVersion(
                            handle: 9, version: 1, phase: .ready(generation: 1))
                    ]),
                    width: 2, height: 2, kind: .paint),
            "resolved-image-generation-is-cache-identity")
        let trafficLightsAtOnePointFive = ProducerCacheKey(
            layerId: 5, revision: 1,
            width: Int32((72.0 * 1.5).rounded(.up)),
            height: Int32((28.0 * 1.5).rounded(.up)), kind: .paint)
        #expect(trafficLightsAtOnePointFive.width == 108)
        #expect(trafficLightsAtOnePointFive.height == 42)

        let oldAtOnePointFive = ProducerCacheKey(
            layerId: 5, revision: 1, width: 108, height: 42, kind: .paint)
        let oldAtTwo = ProducerCacheKey(
            layerId: 5, revision: 1, width: 144, height: 56, kind: .paint)
        let current = ProducerCacheKey(
            layerId: 5, revision: 2, width: 108, height: 42, kind: .paint)
        #expect(
            TextureProducer.supersededKeys(
                in: [oldAtOnePointFive, oldAtTwo, current],
                replacing: current) == [oldAtOnePointFive, oldAtTwo])

        let decoded = ProducerCacheKey(
            layerId: 5, revision: 2,
            imageDependencies: PaintImageDependencies(versions: [
                ImageDependencyVersion(
                    handle: 9, version: 1, phase: .ready(generation: 1))
            ]),
            width: 108, height: 42, kind: .paint)
        #expect(
            TextureProducer.supersededKeys(
                in: [current, decoded], replacing: decoded) == [current])

        let shadow = ProducerCacheKey(
            layerId: 5, revision: 1, width: 108, height: 42, kind: .shadow)
        #expect(shadow != current, "shadow-and-paint-have-independent-cache-namespaces")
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
            var color = nucleus.skia.Color()
            color.a = 0.6
            let shadow = ShadowDecoration(
                width: 64, height: 48,
                shapeRect: PlanRect(x: 12, y: 12, w: 40, h: 24),
                cornerRadii: (8, 7, 6, 5), blurSigma: 4, color: color)
            func produce(layer: UInt64) throws -> UInt64 {
                try requireValue(
                    unsafe producer.produceShadow(
                        recorder: recorder, layerId: layer, revision: 1, shadow: shadow),
                    "shadow rasterization failed")
            }

            let kept = try produce(layer: 10)
            producer.recordingSubmitted()
            let lost = try produce(layer: 11)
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
            var shadowColor = nucleus.skia.Color()
            shadowColor.a = 0.6
            let shadow = ShadowDecoration(
                width: 64, height: 48,
                shapeRect: PlanRect(x: 12, y: 12, w: 40, h: 24),
                cornerRadii: (8, 7, 6, 5), blurSigma: 4, color: shadowColor)

            // First produce rasterizes; same revision suppresses; new revision
            // allocates a replacement handle.
            let firstShadowValue = unsafe producer.produceShadow(
                recorder: recorder, layerId: 10,
                revision: 1, shadow: shadow)
            let firstShadow = try requireValue(
                firstShadowValue,
                "initial shadow rasterization failed")
            #expect(producer.drainStats().shadowRepaint == 1)
            let unchangedShadowValue = unsafe producer.produceShadow(
                recorder: recorder, layerId: 10,
                revision: 1, shadow: shadow)
            let unchangedShadow = try requireValue(
                unchangedShadowValue,
                "cached shadow lookup failed")
            #expect(producer.drainStats().shadowRepaint == 0)
            let updatedShadowValue = unsafe producer.produceShadow(
                recorder: recorder, layerId: 10,
                revision: 2, shadow: shadow)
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
                recorder: recorder, production: production, range: .standard,
                resolveImage: { handle in
                    unsafe handle == 77 ? paintImage : nil
                },
                resolveEffect: { _ in nil })
            #expect(producer.drainStats().paintRepaint == 1)
            let paintHandle2 = unsafe producer.producePaintCommands(
                recorder: recorder, production: production, range: .standard,
                resolveImage: { handle in
                    unsafe handle == 77 ? paintImage : nil
                },
                resolveEffect: { _ in nil })
            let firstPaint = try requireValue(
                paintHandle, "initial paint rasterization failed")
            let secondPaint = try requireValue(
                paintHandle2, "cached paint lookup failed")
            #expect(firstPaint == secondPaint)
            #expect(producer.drainStats().paintRepaint == 0)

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
