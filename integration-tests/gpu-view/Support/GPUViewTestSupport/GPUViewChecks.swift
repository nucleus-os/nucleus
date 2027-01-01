import Foundation
import GPUViewScenes
import BitmeadowGPUView
import BitmeadowUI
import Testing

/// What a `GPUView` does on every platform: its renderer draws through the
/// public interface, and the pixels are read back from the window renderer's
/// composition. Each platform's suite runs all of them on its own renderer.
@MainActor
package enum GPUViewChecks {
    package static func drawsOnceFollowsItsSizeAndRests(
        on renderer: any GPUViewTestRenderer
    ) async throws {
        let window = GPUViewTestWindow(renderer)
        try await window.settle()
        #expect(window.submitted == [.red])
        #expect(window.view.pixelSize == GPUViewSize(width: 48, height: 48))
        #expect(try window.pixel(12, 12) == [0, 0, 255, 255])
        #expect(try window.pixel(54, 54) == [0, 0, 255, 255], "the image fills the view")
        #expect(try window.pixel(60, 60) == [255, 0, 0, 255], "outside the view")

        window.supply = { _ in GPUViewUpdate(.green, continues: false) }
        window.view.frame = Rect(x: 4, y: 4, width: 12, height: 16)
        try await window.settle()
        #expect(window.submitted == [.red, .green])
        #expect(window.view.pixelSize == GPUViewSize(width: 24, height: 32))
        #expect(try window.pixel(12, 12) == [0, 255, 0, 255])
        #expect(try window.pixel(40, 12) == [255, 0, 0, 255], "the view is narrower")

        window.view.superview?.setNeedsLayout()
        try await window.settle()
        #expect(window.submitted.count == 2, "layout at the same size draws nothing")
    }

    package static func animationEndsOnItsLastFrame(
        on renderer: any GPUViewTestRenderer
    ) async throws {
        let window = GPUViewTestWindow(renderer)
        window.supply = { count in
            GPUViewUpdate(count < 12 ? .red : .white, continues: count < 12)
        }
        try await window.settle()
        #expect(window.submitted.last == .white)
        #expect(window.opportunities == 12)
        #expect(try window.pixel(12, 12) == [255, 255, 255, 255])
        #expect(!window.isAwake)
    }

    /// Each frame binds hundreds of times, and more frames follow than can be
    /// on the GPU at once, so what binding takes is used again.
    package static func framesBindAnyNumberOfTimes(
        on renderer: any GPUViewTestRenderer
    ) async throws {
        let window = GPUViewTestWindow(renderer)
        let content = FillRenderer.Content(color: SIMD4(0, 1, 0, 1), covered: 300)
        window.supply = { count in GPUViewUpdate(content, continues: count < 12) }
        try await window.settle()
        #expect(window.submitted.last == content)
        #expect(try window.pixel(12, 12) == [0, 255, 0, 255])
    }

    package nonisolated static let coverages: [Float] = [0.25, 0.5, 0.75]

    /// Half-covered pixels must match the window's own blending, which mixes
    /// encoded values: not the lighter result of returning linear color.
    package static func softEdgesBlendAsTheWindowDoes(
        coverage: Float, on renderer: any GPUViewTestRenderer
    ) async throws {
        let window = GPUViewTestWindow(renderer)
        let linear = SIMD3<Float>(1, 0.2140411, 0)  // Encodes to 1, 0.5 and 0.
        window.supply = { _ in
            GPUViewUpdate(
                FillRenderer.Content(color: SIMD4(linear, coverage)), continues: false)
        }
        try await window.settle()
        let expected = [1 - coverage, 0.5 * coverage, coverage, 1].map { $0 * 255 }
        for (actual, wanted) in zip(try window.pixel(12, 12), expected) {
            #expect(abs(Float(actual) - wanted) <= 2, "\(actual) is not \(wanted)")
        }
    }

    /// The window shows nothing, so no image comes back, while each frame
    /// takes the GPU long. The UI actor keeps running frames regardless.
    package static func busyGPUNeverHoldsUpTheUIActor(
        on renderer: any GPUViewTestRenderer
    ) async throws {
        let window = GPUViewTestWindow(renderer)
        window.supply = { count in GPUViewUpdate(.slow, continues: count < 30) }
        while window.opportunities == 0 {
            if window.isAwake { try window.frame() } else { await Task.yield() }
        }
        let started = ContinuousClock.now
        while window.opportunities < 30 { try window.frame() }
        let running = ContinuousClock.now - started
        #expect(window.submitted.count == 3, "one image shown, one waiting and one drawn")
        let drainStarted = ContinuousClock.now
        #expect(try window.pixel(12, 12) == [255, 255, 255, 255])
        let draining = ContinuousClock.now - drainStarted
        #expect(running < draining, "the frames waited \(running), the GPU ran \(draining)")
    }

    package static func missingShadersFailOncePerAttempt(
        on renderer: any GPUViewTestRenderer
    ) async throws {
        let window = GPUViewTestWindow(
            renderer, shaders: GPUViewShaders(directory: URL(fileURLWithPath: "/nonexistent")))
        var failures = 0
        window.view.stateDidChange = { if case .failed = $0 { failures += 1 } }
        try await window.settle()
        #expect(failures == 1)
        window.view.setNeedsDraw()
        try await window.settle()
        #expect(failures == 1, "a failed view does not try again by itself")

        window.view.retry()
        try await window.settle()
        #expect(failures == 2)
        #expect(window.submitted.isEmpty)
    }
}
