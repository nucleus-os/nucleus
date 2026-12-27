import FrameExecution
import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import Renderer

@Suite struct CompositionSurfaceTests {
    /// Queue successive writes without waiting. A presentation must read
    /// its own frame.
    @Test func gpuDRM_presentationsReadTheCompositionInSubmissionOrder() throws {
        try unsafe ScanoutBufferTests.withScanoutDevice { _, _, context, recorder in
            let composition = try requireValue(
                unsafe CompositionSurface.make(
                    CompositionFormat(width: 64, height: 32, range: .extended), on: recorder
                ).image, "no composition")
            let pass = try requireValue(
                unsafe FinalPass(
                    recorder: recorder, storage: ImageStorage(limits: .init(deviceBytes: 0))),
                "no final pass")
            let pipeline = OutputColorPipeline(color: .sRGBDefault, targetBits: 8)
            let targets = unsafe (0..<3).map { _ in
                unsafe recorder.makeOffscreenSurface(64, 32, .standard)
            }
            for index in 0..<3 {
                let color = nucleus.skia.Color(
                    r: index == 0 ? 1 : 0, g: index == 1 ? 1 : 0, b: 0, a: 1)
                unsafe composition.canvas.clear(color)
                try requireTrue(
                    unsafe pass.draw(
                        composition.presentationImage(), onto: targets[index],
                        outputID: 1, pipeline: pipeline), "presentation failed")
                try requireTrue(
                    unsafe context.submitAsync(recorder.snapRecording(), UInt64(index + 1)).isOk(),
                    "submission failed")
            }
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: context, recording: recorder.snapRecording(), serial: 4),
                "completion failed")
            let expected: [[UInt8]] = [
                [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 0, 255],
            ]
            for index in 0..<3 {
                let bytes = try requireValue(
                    unsafe readGraphiteSurfaceRGBA(context: context, surface: targets[index]),
                    "readback failed")
                let pixel = expected[index]
                #expect(
                    bytes.enumerated().allSatisfy {
                        abs(Int($0.element) - Int(pixel[$0.offset % 4])) <= 1
                    })
            }
        }
    }

}
