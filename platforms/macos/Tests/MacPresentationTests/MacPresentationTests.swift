#if os(macOS)
import Foundation
import BitmeadowRendering
import BitmeadowPresentation
import ApplePresentation
import Layers
import QuartzCore
import Testing

/// How long a window may take before it counts as stuck. The first frame waits
/// for every pipeline, and those that shader validation instruments compile
/// slowly until the system has cached them.
let patience = Duration.seconds(180)

extension AppleWindowOutput {
    func resize(width: Double, height: Double, scale: Double, maximumFPS: Int) {
        resize(
            AppleWindowGeometry(
                size: CGSize(width: width, height: height),
                backing: CGSize(width: width * scale, height: height * scale),
                scale: scale, maximumFPS: maximumFPS))
    }
}

@Suite struct MacPresentationTests {
    @MainActor private final class Probe {
        weak var output: (any AppleWindowOutput)?
        nonisolated let markers = AsyncStream<(UInt64, UInt64)>.makeStream()
        var recording = false
        var retirement = false

        nonisolated func hold(_ stage: AppleTickGate.Stage) {
            precondition(!Thread.isMainThread)
            if case .linkCreated = stage { return }
            if case .tick = stage { return }
            if case .checked = stage { return }
            if case .independent = stage { return }
            if case .retirement(let serial, let revision, _) = stage {
                markers.continuation.yield((serial, revision))
                if serial != 1 { return }
            }
            let resume = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { resume.signal() }
                guard let output else {
                    Issue.record("lost the output during delivery")
                    return
                }
                let usage = output.gate.usage
                switch stage {
                case .linkCreated, .tick, .checked, .independent, .acquiring: return
                case .recording:
                    #expect(usage.submitted == 0)
                    #expect(!recording)
                    recording = true
                case .retirement:
                    #expect(recording)
                    retirement = true
                    #expect((1...2).contains(usage.outstanding))
                    #expect(usage.submitted == usage.completed + UInt64(usage.outstanding))
                }
                output.arm()
            }
            precondition(resume.wait(timeout: .now() + 10) == .success)
        }
    }

    @Test @MainActor func unattachedLayerRunsAndStopsOnRenderOwner() async throws {
        let services = try #require(AppleApplicationServices())
        let context = try services.makeContext()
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
        let probe = Probe()
        let (recovered, completion) = AsyncStream<(UInt64, UInt64)>.makeStream()
        let output = try #require(services.makeOutput(id: 1, layer: layer, observe: probe.hold))
        #expect(layer.framebufferOnly)
        probe.output = output
        let (ticks, sink) = AsyncStream<FrameTarget>.makeStream()
        let (published, publication) = AsyncStream<Void>.makeStream()
        let watchdog = Task {
            try await Task.sleep(for: patience)
            sink.finish()
            publication.finish()
            probe.markers.continuation.finish()
            completion.finish()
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
                #expect(output.gate.usage.submitted == 0)
                output.publish(
                    target: target, contextID: context.id.rawValue,
                    root: root.id.rawValue, input: [])
                output.arm()
            } else {
                break
            }
        }
        // Never answer another tick. One publication must fill all
        // three drawables, including the one that requested it if still
        // available. No drawable returns to this unattached layer.
        let capacity = UInt64(layer.maximumDrawableCount)
        #expect(capacity == 3)
        let limit = ContinuousClock.now + patience
        while output.gate.usage.completed < capacity && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(output.gate.usage.completed >= capacity)
        var markers = probe.markers.stream.makeAsyncIterator()
        let (firstSerial, firstRevision) = try #require(await markers.next())
        var retired = [firstSerial: firstRevision]
        output.setVisible(false)
        services.settleBeforeBackground()
        #expect(output.gate.usage.outstanding == 0)
        output.detach()
        output.detach()
        var replacement = Layers.LayerTransaction(context: context)
        try replacement.removeAnimation(for: .opacity, from: root)
        try replacement.setProperties(.init(opacity: 1), for: root)
        try replacement.commit()
        // One window publishes the replacement and another shows it. Until the
        // UI answers its first tick, a window draws the animation published
        // above. An unattached layer takes none of its three drawables back, so
        // a late answer finds none left for the replacement.
        let publisher = try #require(services.makeOutput(id: 2, layer: CAMetalLayer()))
        publisher.onTick = { target in
            publisher.onTick = nil
            publisher.publish(
                target: target, contextID: context.id.rawValue,
                root: root.id.rawValue, input: [])
            publication.finish()
        }
        publisher.resize(width: 96, height: 48, scale: 2, maximumFPS: 120)
        publisher.setVisible(true)
        for await _ in published {}
        publisher.detach()
        let next = try #require(
            services.makeOutput(id: 3, layer: CAMetalLayer()) { stage in
                if case .retirement(let serial, let revision, _) = stage {
                    completion.yield((serial, revision))
                }
            })
        next.resize(width: 96, height: 48, scale: 2, maximumFPS: 120)
        next.setVisible(true)
        var completions = recovered.makeAsyncIterator()
        let (shownSerial, shownRevision) = try #require(await completions.next())
        var replacementMarkers = [shownSerial: shownRevision]
        next.detach()
        services.invalidate()
        await withCheckedContinuation { continuation in
            services.whenStopped { continuation.resume() }
        }
        #expect(received == 3)
        let usage = output.gate.usage
        probe.markers.continuation.finish()
        while let (serial, revision) = await markers.next() {
            #expect(retired.updateValue(revision, forKey: serial) == nil)
        }
        completion.finish()
        while let (serial, revision) = await completions.next() {
            #expect(replacementMarkers.updateValue(revision, forKey: serial) == nil)
        }
        #expect(retired.values.allSatisfy { $0 == firstRevision })
        #expect(replacementMarkers.values.allSatisfy { $0 > firstRevision })
        #expect(publisher.gate.usage.outstanding == 0)
        let final = next.gate.usage
        #expect(Set(replacementMarkers.keys) == Set(1..<(final.submitted + 1)))
        #expect(final.completed == final.submitted)
        #expect(final.outstanding == 0)
        #expect(Set(retired.keys) == Set(1...usage.submitted))
        #expect(usage.completed == usage.submitted)
        #expect(usage.outstanding == 0)
        #expect(probe.recording && probe.retirement)
        #expect(usage.failed == 0)
    }
}
#endif
