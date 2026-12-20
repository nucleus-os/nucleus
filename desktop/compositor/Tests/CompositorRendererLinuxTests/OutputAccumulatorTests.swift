import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import Renderer

@Suite struct OutputAccumulatorTests {
    /// Queue successive writes without waiting. A presentation must read
    /// its own frame, while the earlier copy must survive every later write.
    @Test func gpuDRM_accumulatorViewsRespectSubmissionOrder() throws {
        try unsafe ScanoutBufferTests.withScanoutDevice { _, _, context, recorder in
            let accumulator = try requireValue(
                unsafe OutputAccumulator.create(
                    recorder: recorder, outputId: 1, width: 64, height: 32, range: .extended),
                "no accumulator")
            let pass = try requireValue(unsafe FinalPass(recorder: recorder), "no final pass")
            let pipeline = OutputColorPipeline(color: .sRGBDefault, targetBits: 8)
            let targets = unsafe (0..<4).map { _ in
                unsafe recorder.makeOffscreenSurface(64, 32, .standard)
            }
            unsafe accumulator.canvas.clear(.init(r: 0, g: 0, b: 1, a: 1))
            let saved = unsafe accumulator.snapshotImage()
            for index in 0..<3 {
                let color = nucleus.skia.Color(
                    r: index == 0 ? 1 : 0, g: index == 1 ? 1 : 0, b: 0, a: 1)
                unsafe accumulator.canvas.clear(color)
                try requireTrue(
                    unsafe pass.draw(
                        accumulator.presentationImage(), onto: targets[index],
                        outputID: 1, pipeline: pipeline), "presentation failed")
                try requireTrue(
                    unsafe context.submitAsync(recorder.snapRecording(), UInt64(index + 1)).isOk(),
                    "submission failed")
            }
            try requireTrue(
                unsafe pass.draw(saved, onto: targets[3], outputID: 1, pipeline: pipeline),
                "copy failed")
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: context, recording: recorder.snapRecording(), serial: 4),
                "completion failed")
            let expected: [[UInt8]] = [
                [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 0, 255], [0, 0, 255, 255],
            ]
            for index in 0..<4 {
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

    @Test func accumulatorStateMachine() {
        var state = AccumulatorState(width: 800, height: 600)
        #expect(state.width == 800 && state.height == 600, "state-init-dims")
        // Fresh accumulator needs a full redraw (redrawnGen 0 < invalidationGen 1).
        #expect(state.needsFullRedraw, "state-fresh-needs-redraw")
        state.markRedrawn()
        #expect(!state.needsFullRedraw, "state-redrawn-clears")

        // Same-size resize is a no-op and does not invalidate. resize() mutates,
        // so it is hoisted out of #expect (which binds its expression immutably).
        let noopResize = state.resize(width: 800, height: 600)
        #expect(!noopResize, "state-resize-noop")
        #expect(!state.needsFullRedraw, "state-resize-noop-clean")

        // A dimension change reallocates + invalidates.
        let changedResize = state.resize(width: 1024, height: 768)
        #expect(changedResize, "state-resize-changed")
        #expect(state.width == 1024 && state.height == 768, "state-resize-dims")
        #expect(state.needsFullRedraw, "state-resize-needs-redraw")
        state.markRedrawn()
        #expect(!state.needsFullRedraw, "state-resize-redrawn-clears")

        // Explicit invalidation forces a full redraw.
        state.invalidate()
        #expect(state.needsFullRedraw, "state-invalidate-needs-redraw")
        state.markRedrawn()
        #expect(!state.needsFullRedraw, "state-invalidate-redrawn-clears")
    }

}
