import Dispatch
import FrameExecution
import RendererVulkan
import SkiaGraphiteBridge
import Synchronization
import Testing
import Vulkan
import VulkanC

@testable import Renderer

// Converted from NucleusSkiaGraphiteFixture: the C++ Swift-interop façade value
// vocabulary, runtime-shader compilation, and raster readback are hardware-
// independent and assert directly; the live Graphite context round-trip
// (offscreen surface → canvas draw → image snapshot → recording → submit) runs
// mandatory over the Collider-provisioned headless device.
@Suite struct NucleusSkiaGraphiteTests {
    @Test func facadeValueVocabulary() {
        #expect(nucleus.skia.Status.ok.rawValue == 0, "status-ok-raw")
        var probe = nucleus.skia.Color()
        probe.r = 0.5
        probe.a = 1
        #expect(probe.r == 0.5 && probe.a == 1, "color-fields")

        // Paint defaults + blend-mode raws + rrect radii.
        let defaultPaint = nucleus.skia.Paint()
        #expect(
            defaultPaint.alpha == 1 && defaultPaint.saturation == 1 && defaultPaint.blurSigma == 0,
            "paint-defaults")
        #expect(
            nucleus.skia.BlendMode.srcOver.rawValue == 0
                && nucleus.skia.BlendMode.dstOut.rawValue == 7, "blend-mode-raws")
        var radii = nucleus.skia.RRectRadii()
        radii.topLeft = 4
        radii.bottomRight = 8
        #expect(radii.topLeft == 4 && radii.bottomRight == 8, "rrect-radii-fields")
    }

    @Test func runtimeEffectCompilation() {
        // Runtime-effect compilation is GPU-independent (SkSL → shader).
        let emptyUniforms: [Float] = []
        let source = Array(
            "half4 main(float2 c) { return half4(1.0, 0.0, 0.0, 1.0); }".utf8)
        let shader = unsafe nucleus.skia.makeRuntimeShader(
            source.span,
            emptyUniforms.span)
        #expect(unsafe shader.isValid(), "runtime-shader-no-uniform")

        let uniformSource =
            "uniform half intensity; half4 main(float2 c) { return half4(intensity, 0, 0, 1); }"
        let uniformSourceBytes = Array(uniformSource.utf8)
        let uniforms: [Float] = [0.5]
        let uniformShader = unsafe nucleus.skia.makeRuntimeShader(
            uniformSourceBytes.span, uniforms.span)
        #expect(unsafe uniformShader.isValid(), "runtime-shader-with-uniform")
        let bad = unsafe nucleus.skia.makeRuntimeShader(
            uniformSourceBytes.span, emptyUniforms.span)
        let badIsValid = unsafe bad.isValid()
        #expect(!badIsValid, "runtime-shader-uniform-mismatch")

        let invalidSource = Array("this is not valid sksl {{{".utf8)
        let invalid = unsafe nucleus.skia.makeRuntimeShader(
            invalidSource.span, emptyUniforms.span)
        let invalidIsValid = unsafe invalid.isValid()
        #expect(!invalidIsValid, "runtime-shader-compile-fail")
    }

    @Test func rasterReadbackRoundTrip() {
        let srcPixels: [UInt8] = [
            255, 0, 0, 255, 0, 255, 0, 255,
            0, 0, 255, 255, 255, 255, 255, 255,
        ]
        let rasterImage = nucleus.skia.makeRasterImageRGBA(
            2, 2, srcPixels.span)
        let rasterImageIsValid = rasterImage.isValid()
        #expect(rasterImageIsValid, "raster-image")
        var readback = [UInt8](repeating: 0, count: 16)
        var readbackSpan = readback.mutableSpan
        let readOk = rasterImage.readPixelsRGBA(&readbackSpan, 8)
        #expect(readOk && readback == srcPixels, "raster-readback-roundtrip")
    }

    @Test func gpuHeadless_graphiteRoundTrip() throws {
        let srcPixels: [UInt8] = [
            255, 0, 0, 255, 0, 255, 0, 255,
            0, 0, 255, 255, 255, 255, 255, 255,
        ]
        let rasterImage = nucleus.skia.makeRasterImageRGBA(
            2, 2, srcPixels.span)
        var radii = nucleus.skia.RRectRadii()
        radii.topLeft = 4
        radii.bottomRight = 8

        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "NucleusSkiaGraphiteTests"
        ) { _, context, recorder in
            // CPU decode results cross onto the Graphite recorder before draw;
            // Graphite's default image provider deliberately drops raster images.
            let textureImage = unsafe recorder.makeTextureImage(rasterImage)
            let textureImageIsValid = unsafe textureImage.isValid()
            #expect(textureImageIsValid, "raster-image-promoted-to-graphite")

            let imageProbe = unsafe recorder.makeOffscreenSurface(2, 2, .standard)
            let imageProbeIsValid = unsafe imageProbe.isValid()
            #expect(imageProbeIsValid, "texture-image-probe-surface")
            var imageProbeRect = nucleus.skia.RectF()
            imageProbeRect.width = 2
            imageProbeRect.height = 2
            unsafe imageProbe.getCanvas().drawImage(
                textureImage, imageProbeRect, 1)
            let imageProbeSubmitted = unsafe submitGraphiteAndWait(
                context: context,
                recording: recorder.snapRecording(),
                serial: 1)
            #expect(imageProbeSubmitted, "texture-image-upload-and-draw-submit")
            let initialTimingCount =
                unsafe context.completedSubmissionTimingCount()
            #expect(initialTimingCount == 0)
            let pixels = try requireValue(
                unsafe readGraphiteSurfaceRGBA(
                    context: context,
                    surface: imageProbe),
                "promoted image readback failed")
            #expect(
                Array(pixels.prefix(4)) == Array(srcPixels.prefix(4)),
                "promoted-image-draws-decoded-pixels")

            let surface = unsafe recorder.makeOffscreenSurface(256, 128, .standard)
            let surfaceIsValid = unsafe surface.isValid()
            try requireTrue(surfaceIsValid, "could not create Graphite draw surface")

            let canvas = unsafe surface.getCanvas()
            var clearColor = nucleus.skia.Color()
            clearColor.r = 0.1
            clearColor.g = 0.2
            clearColor.b = 0.3
            clearColor.a = 1
            unsafe canvas.clear(clearColor)
            var rect = nucleus.skia.RectF()
            rect.x = 10
            rect.y = 10
            rect.width = 100
            rect.height = 50
            var rectColor = nucleus.skia.Color()
            rectColor.r = 1
            rectColor.a = 1
            unsafe canvas.drawRect(rect, rectColor)

            // Draw vocabulary: save/clip stack + Paint-carrying draws + shader fill.
            unsafe canvas.save()
            unsafe canvas.clipRRect(rect, radii, true)
            var paint = nucleus.skia.Paint()
            paint.color = rectColor
            paint.alpha = 0.8
            paint.blend = nucleus.skia.BlendMode.srcOver
            paint.saturation = 1.4
            unsafe canvas.drawRRect(rect, radii, paint)
            unsafe canvas.restore()

            unsafe canvas.saveLayerAlpha(rect, 0.5)
            var blurred = nucleus.skia.Paint()
            blurred.alpha = 1
            blurred.blurSigma = 3
            var srcRect = nucleus.skia.RectF()
            srcRect.x = 0
            srcRect.y = 0
            srcRect.width = 2
            srcRect.height = 2
            var dstRect = nucleus.skia.RectF()
            dstRect.x = 20
            dstRect.y = 20
            dstRect.width = 64
            dstRect.height = 64
            unsafe canvas.drawImageRect(textureImage, srcRect, dstRect, blurred)
            unsafe canvas.restore()

            let emptyUniforms: [Float] = []
            let source = Array(
                "half4 main(float2 c) { return half4(0.2, 0.4, 0.6, 1.0); }".utf8)
            let shader = unsafe nucleus.skia.makeRuntimeShader(
                source.span,
                emptyUniforms.span)
            let shaderIsValid = unsafe shader.isValid()
            #expect(shaderIsValid)
            if shaderIsValid {
                var shaderPaint = nucleus.skia.Paint()
                shaderPaint.alpha = 0.9
                unsafe canvas.drawShaderRect(rect, shader, shaderPaint)
            }

            let image = unsafe surface.snapshotImage()
            let imageIsValid = unsafe image.isValid()
            #expect(imageIsValid)

            let recording = unsafe recorder.snapRecording()
            let vocabularySubmitted = unsafe submitGraphiteAndWait(
                context: context, recording: recording, serial: 2)
            try requireTrue(
                vocabularySubmitted,
                "Graphite draw-vocabulary submission did not complete")
        }
    }

    /// A source holds what it says of an image. One rounded away to nothing
    /// shows nothing, not the whole image; all of it is a draw of its own.
    @Test func gpuHeadless_anEmptySourceDrawsNothing() throws {
        let red: [UInt8] = [255, 0, 0, 255]
        let green: [UInt8] = [0, 255, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "NucleusSkiaGraphiteTests"
        ) { _, context, recorder in
            let halves = red + green
            let image = unsafe recorder.makeTextureImage(
                nucleus.skia.makeRasterImageRGBA(2, 1, halves.span))
            let surface = unsafe recorder.makeOffscreenSurface(8, 1, .standard)
            try requireTrue(
                unsafe image.isValid() && surface.isValid(), "could not create the images")
            let canvas = unsafe surface.getCanvas()
            var background = nucleus.skia.Color()
            background.b = 1
            background.a = 1
            unsafe canvas.clear(background)
            // Two output pixels each: nothing wide, nothing high, the second
            // half, and all of it.
            let sources: [nucleus.skia.RectF?] = [
                nucleus.skia.RectF(x: 1, y: 0, width: 0, height: 1),
                nucleus.skia.RectF(x: 0, y: 0, width: 2, height: 0),
                nucleus.skia.RectF(x: 1, y: 0, width: 1, height: 1), nil,
            ]
            for (index, source) in sources.enumerated() {
                let over = nucleus.skia.RectF(x: Float(index) * 2, y: 0, width: 2, height: 1)
                if let source {
                    unsafe canvas.drawImageRect(image, source, over, nucleus.skia.Paint())
                } else {
                    unsafe canvas.drawImage(image, over, nucleus.skia.Paint())
                }
            }
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: context, recording: recorder.snapRecording(), serial: 1),
                "the draws did not complete")
            let pixels = try requireValue(
                unsafe readGraphiteSurfaceRGBA(context: context, surface: surface),
                "readback failed")
            #expect(
                pixels == blue + blue + blue + blue + green + green + red + green)
        }
    }

    /// Each thread draws on a recorder of its own, as the pipeline warm-up
    /// does beside the renderer. Their buffers share the context's memory
    /// blocks, and Vulkan lets nothing use a block while one of them maps it.
    /// A block stays mapped once it has been used a few times, so each round
    /// starts with a new context.
    @Test func gpuHeadless_recordersOnSeveralThreadsShareMemory() throws {
        @safe struct Shared: @unchecked Sendable {
            let context: nucleus.skia.GraphiteContext

            /// Record one draw. Returns whether it was recorded.
            func record() -> Bool {
                let recorder = unsafe context.makeRecorder()
                let surface = unsafe recorder.makeOffscreenSurface(64, 64, .standard)
                guard unsafe surface.isValid() else { return false }
                var paint = nucleus.skia.Paint()
                paint.color.a = 0.5
                var rect = nucleus.skia.RectF()
                rect.width = 32
                rect.height = 32
                unsafe surface.getCanvas().drawRect(rect, paint)
                return unsafe recorder.snapRecording().isValid()
            }
        }
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "NucleusSkiaGraphiteTests",
            labelPasses: true
        ) { gpu, _, _ in
            let validation = try requireValue(gpu.instance.validation, "no Vulkan validation")
            for _ in 0..<32 {
                let context = unsafe gpu.makeGraphiteContext(
                    contract: VkRequirements.contract(for: .headless), pipelineCachePath: nil)
                try requireTrue(unsafe context.isValid(), "could not create a context")
                let shared = unsafe Shared(context: context)
                let recorded = Atomic(0)
                DispatchQueue.concurrentPerform(iterations: 4) { _ in
                    for _ in 0..<8 where shared.record() {
                        recorded.add(1, ordering: .relaxed)
                    }
                }
                #expect(recorded.load(ordering: .relaxed) == 32)
            }
            #expect(validation.errorCount == 0)
        }
    }

    @Test func gpuHeadless_exactInsertStatusesAndCallbacks() throws {
        let cases:
            [(
                nucleus.skia.RecordingInsertStatus,
                Bool
            )] = [
                (.success, true),
                (.invalidRecording, true),
                (.promiseImageInstantiationFailed, true),
                (.addCommandsFailed, false),
                (.asyncShaderCompilesFailed, false),
                (.outOfOrderRecording, false),
            ]

        for (simulated, expectedUsable) in cases {
            try unsafe withRequiredVulkanGraphite(
                presentation: .headless,
                applicationName: "Nucleus insert-status \(simulated.rawValue)"
            ) { _, context, recorder in
                let surface = unsafe recorder.makeOffscreenSurface(2, 2, .standard)
                let surfaceIsValid = unsafe surface.isValid()
                try requireTrue(
                    surfaceIsValid,
                    "could not create insert-status surface")
                var color = nucleus.skia.Color()
                color.a = 1
                unsafe surface.getCanvas().clear(color)
                let recording = unsafe recorder.snapRecording()
                if simulated != .success { unsafe context.failNextInsertion(simulated) }
                let result = unsafe context.submitAsync(recording, 1)
                if simulated == .success {
                    let submissionCompleted = unsafe waitForGraphiteSerial(
                        context: context,
                        serial: 1)
                    try requireTrue(
                        submissionCompleted,
                        "successful simulated insertion did not complete")
                } else {
                    _ = unsafe context.pollCompletedSubmissionSerial()
                }

                let insertStatus = result.insertStatus
                let contextUsable = result.contextUsable
                let resultIsOk = result.isOk()
                let callbackCount = unsafe context.submissionCallbackCount()
                #expect(insertStatus == simulated)
                #expect(contextUsable == expectedUsable)
                #expect(resultIsOk == (simulated == .success))
                #expect(callbackCount == 1)
                if simulated == .success {
                    let successfulCallbackCount =
                        unsafe context.successfulSubmissionCallbackCount()
                    let failedCallbackCount =
                        unsafe context.failedSubmissionCallbackCount()
                    let diagnosticIsEmpty = String(result.diagnostic).isEmpty
                    #expect(successfulCallbackCount == 1)
                    #expect(failedCallbackCount == 0)
                    #expect(diagnosticIsEmpty)
                } else {
                    let successfulCallbackCount =
                        unsafe context.successfulSubmissionCallbackCount()
                    let failedCallbackCount =
                        unsafe context.failedSubmissionCallbackCount()
                    let diagnosticIsEmpty = String(result.diagnostic).isEmpty
                    #expect(successfulCallbackCount == 0)
                    #expect(failedCallbackCount == 1)
                    #expect(!diagnosticIsEmpty)
                }
            }
        }
    }

    /// An insertion that fails halfway leaves its context holding commands
    /// that write into the pass timer's queries. The context ends them as it
    /// goes, so the queries go after it.
    @Test func gpuHeadless_aContextGoesBeforeThePassQueriesItsCommandsWrite() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "Nucleus refused pass timing",
            labelPasses: true
        ) { gpu, _, _ in
            let validation = try requireValue(gpu.instance.validation, "no Vulkan validation")
            func refuseATimedInsertion() throws {
                let context = unsafe gpu.makeGraphiteContext(
                    contract: VkRequirements.contract(for: .headless), pipelineCachePath: nil)
                try requireTrue(unsafe context.isValid(), "could not create a context")
                try requireTrue(
                    unsafe context.timeRenderPasses(), "the queue has no timestamps")
                let recorder = unsafe context.makeRecorder()
                let surface = unsafe recorder.makeOffscreenSurface(2, 2, .standard)
                try requireTrue(unsafe surface.isValid(), "could not create a surface")
                var color = nucleus.skia.Color()
                color.a = 1
                unsafe surface.getCanvas().clear(color)
                unsafe context.failNextInsertion(.addCommandsFailed)
                let result = unsafe context.submitAsync(recorder.snapRecording(), 1, true)
                #expect(result.insertStatus == .addCommandsFailed)
            }
            try refuseATimedInsertion()
            #expect(validation.errorCount == 0)
        }
    }

    @Test func gpuHeadless_presentationTimingRingIsBounded() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "Nucleus timing-ring"
        ) { _, context, recorder in
            let waits: [UInt64] = []
            for serial in 1...257 {
                let surface = unsafe recorder.makeOffscreenSurface(1, 1, .standard)
                let surfaceIsValid = unsafe surface.isValid()
                try requireTrue(
                    surfaceIsValid,
                    "could not create timing sample surface")
                var color = nucleus.skia.Color()
                color.r = Float(serial % 2)
                color.a = 1
                unsafe surface.getCanvas().clear(color)
                let result = unsafe context.submitWithSemaphores(
                    recorder.snapRecording(),
                    waits.span, 0,
                    UInt64(serial),
                    true)
                let resultIsOk = result.isOk()
                try requireTrue(
                    resultIsOk,
                    "timed submission \(serial) failed")
            }
            let submissionsCompleted =
                unsafe waitForGraphiteSerial(context: context, serial: 257)
            try requireTrue(
                submissionsCompleted,
                "timed submissions did not complete")
            let completedTimingCount =
                unsafe context.completedSubmissionTimingCount()
            let droppedTimingCount =
                unsafe context.droppedSubmissionTimingCount()
            let callbackCount = unsafe context.submissionCallbackCount()
            let oldestElapsed =
                unsafe context.takeCompletedSubmissionGpuElapsedNs(1)
            #expect(completedTimingCount == 256)
            #expect(droppedTimingCount == 1)
            #expect(callbackCount == 257)
            #expect(
                oldestElapsed == 0,
                "the oldest unconsumed timing was overwritten")
        }
    }

    /// Labels alone issue no queries. Recorded identities survive slot reuse
    /// and distinguish passes of equal extent without relying on durations.
    @Test func gpuHeadless_renderPassesKeepRecordingIdentity() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless,
            applicationName: "Nucleus pass identity", labelPasses: true
        ) { _, context, recorder in
            let waits: [UInt64] = []
            let sizes: [(width: Int32, height: Int32)] = [(512, 256), (128, 64), (512, 256)]
            let contextID = unsafe context.contextID()
            #expect(contextID != 0)
            var recordings: Set<UInt64> = []
            var surfaces: [nucleus.skia.Surface] = unsafe []
            for size in sizes {
                let surface = unsafe recorder.makeOffscreenSurface(
                    size.width, size.height, .standard)
                try requireTrue(unsafe surface.isValid(), "no surface")
                unsafe surfaces.append(surface)
            }
            var prior: [UInt64] = []
            func passes(of serial: UInt64, timed: Bool = true) throws -> [[UInt32]] {
                for index in sizes.indices {
                    var color = nucleus.skia.Color()
                    color.g = Float(index + Int(serial % 2)) / 3
                    color.a = 1
                    unsafe surfaces[index].getCanvas().clear(color)
                }
                let recording = unsafe recorder.snapRecording()
                // Reuse the same framebuffers, and give the equal-sized surfaces
                // every role in turn. Leave the middle surface unbound.
                let named: [nucleus.skia.FrameAttachment] = [
                    .composition, .target, .pointerBlend, .retained, .filtered,
                ]
                let turn = Int(serial) % named.count
                let roles: [nucleus.skia.FrameAttachment] = [
                    named[turn], .unknown, named[(turn + 1) % named.count],
                ]
                let resources = sizes.indices.map { i -> UInt64 in
                    if i == 1 { return 0 }
                    return unsafe recording.bindAttachment(roles[i], surfaces[i])
                }
                #expect(Set(resources).count == 3)
                if !prior.isEmpty { #expect(resources == prior) }
                prior = resources
                let result = unsafe context.submitWithSemaphores(
                    recording, waits.span, 0, serial, timed)
                try requireTrue(result.isOk(), "submission \(serial) failed")
                try requireTrue(
                    unsafe waitForGraphiteSerial(context: context, serial: serial),
                    "submission \(serial) did not complete")
                var times = [nucleus.skia.RenderPassTime](repeating: .init(), count: 8)
                var destination = times.mutableSpan
                let count = unsafe context.completedSubmissionPassTimes(serial, &destination)
                _ = unsafe context.takeCompletedSubmissionGpuElapsedNs(serial)
                let drawn = times.prefix(Int(count))
                if let first = drawn.first {
                    #expect(first.recording != 0)
                    #expect(recordings.insert(first.recording).inserted)
                    for (index, pass) in drawn.enumerated() {
                        #expect(pass.context == contextID)
                        #expect(pass.recording == first.recording)
                        #expect(pass.serial == serial)
                        #expect(pass.pass == UInt32(index + 1))
                        if resources.indices.contains(index) {
                            #expect(pass.resource == resources[index])
                            #expect(pass.attachment.rawValue == roles[index].rawValue)
                        }
                    }
                }
                return drawn.map { [$0.width, $0.height] }
            }

            let before = try passes(of: 1)
            #expect(before.isEmpty, "passes were timed before anything asked")

            try requireTrue(unsafe context.timeRenderPasses(), "the queue has no timestamps")
            let expected = sizes.map { [UInt32($0.width), UInt32($0.height)] }
            for serial: UInt64 in 2...21 {
                let timed = try passes(of: serial)
                #expect(timed == expected, "submission \(serial)")
            }
            let untimed = try passes(of: 22, timed: false)
            #expect(untimed.isEmpty, "an untimed submission reported passes")
            let pending = unsafe context.completedSubmissionTimingCount()
            #expect(pending == 0)
        }
    }

    @Test func gpuHeadless_aDescriptorWithoutAnImageWrapsNothing() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "SkiaGraphiteTests wrap"
        ) { _, _, recorder in
            var descriptor = unsafe nucleus.skia.VulkanImageDescriptor()
            unsafe descriptor.width = 64
            unsafe descriptor.height = 64
            let isValid = unsafe recorder.wrapBackendImage(descriptor).isValid()
            #expect(!isValid)
        }
    }
}
