#if os(macOS)
import NucleusRendering
import NucleusPresentation
import MacPresentation
import Layers
import QuartzCore
import Testing

@Suite struct MacPresentationTests {
    private struct Wake: AsyncRenderWakeSink {
        func signalRenderWork() {}
    }

    @Test @MainActor func unattachedLayerRunsAndStopsOnRenderOwner() async throws {
        let services = try #require(MacApplicationServices(wakeSink: Wake()))
        let context = try services.makeContext {}
        var creation = Layers.LayerTransaction(context: context)
        let root = creation.createLayer(.init(frame: .init(x: 0, y: 0, width: 48, height: 48)))
        try creation.insert(root)
        try creation.commit()
        var transaction = Layers.LayerTransaction(context: context)
        try transaction.setProperties(.init(opacity: 0), for: root)
        try transaction.add(
            .scalar(
                keyPath: .opacity, from: 1, to: 0,
                duration: 60, curve: .linear, id: 1, completionToken: 0), to: root)
        try transaction.commit()
        let layer = CAMetalLayer()
        let output = try #require(services.makeOutput(id: 1, layer: layer))
        let (ticks, sink) = AsyncStream<FrameTarget>.makeStream()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(10))
            sink.finish()
        }
        defer { watchdog.cancel() }
        var first = true
        output.onTick = { target in
            MainActor.assertIsolated()
            if first {
                first = false
                output.setVisible(false)
                // Reentrant pause cancels the outstanding UI request.
                output.publish(
                    target: target, contextID: context.id.rawValue,
                    root: root.id.rawValue, input: [])
            }
            sink.yield(target)
        }
        output.resize(width: 64, height: 48, scale: 1, maximumFPS: 60)
        output.setVisible(true)
        var received = 0
        var previous: UInt64 = 0
        for await target in ticks {
            #expect(target.presentationNanoseconds >= previous)
            previous = target.presentationNanoseconds
            received += 1
            if received == 1 {
                #expect(output.gate.usage.submitted == 0)
                for width in 65...128 {
                    output.resize(width: Double(width), height: 48, scale: 2, maximumFPS: 120)
                }
                #expect(layer.drawableSize == CGSize(width: 256, height: 96))
                output.setVisible(true)
            } else if received == 2 {
                output.publish(
                    target: target, contextID: context.id.rawValue,
                    root: root.id.rawValue, input: [])
                output.arm()
            } else {
                break
            }
        }
        // Hold the third UI response. Multiple completed submissions must
        // come from the one retained animation published above.
        let baseline = output.gate.usage.submitted
        let limit = ContinuousClock.now + .seconds(10)
        while output.gate.usage.completed < baseline + 3 && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(output.gate.usage.completed >= baseline + 3)
        output.detach()
        output.detach()
        services.invalidate()
        await withCheckedContinuation { continuation in
            services.whenStopped { continuation.resume() }
        }
        #expect(received == 3)
        let usage = output.gate.usage
        #expect(usage.completed == usage.submitted)
        #expect(usage.failed == 0)
    }
}
#endif
