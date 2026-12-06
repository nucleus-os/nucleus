import NucleusUI
import Testing

@testable import NucleusApp

/// Per-frame view callbacks, driven the way every host drives them: the host
/// installs a frame-request handler on the scene's UI context and calls
/// `advanceAnimations` once per presented frame with the predicted time.
@MainActor
@Suite struct FrameCallbackTests {
    private struct FrameApp: App {
        var body: some Scene {
            WindowGroup("Frames") { View() }
        }
    }

    private final class FrameRequestCounter {
        var count = 0
    }

    private func presentScene() throws -> (UIContext, View) {
        let host = InMemoryAppHost()
        NucleusAppRuntime.installHost(host)
        NucleusAppRuntime.launch(FrameApp.self)
        let scene = try #require(host.presentedScenes.first?.scene)
        let root = try #require(scene.windows.first?.contentView)
        return (scene.uiContext, root)
    }

    @Test func registeringAsksTheHostForFrames() throws {
        let (context, root) = try presentScene()
        let requests = FrameRequestCounter()
        context.setAnimationFrameRequestHandler { requests.count += 1 }
        #expect(requests.count == 0)

        let request = root.requestFrames { _ in }

        #expect(requests.count == 1)
        #expect(!request.isCancelled)
    }

    @Test func aHandlerInstalledAfterRegistrationIsAskedImmediately() throws {
        let (context, root) = try presentScene()
        root.requestFrames { _ in }
        let requests = FrameRequestCounter()

        context.setAnimationFrameRequestHandler { requests.count += 1 }

        #expect(requests.count == 1)
    }

    @Test func everyFrameDeliversItsPredictedPresentationTime() throws {
        let (context, root) = try presentScene()
        let requests = FrameRequestCounter()
        context.setAnimationFrameRequestHandler { requests.count += 1 }
        var delivered: [UInt64] = []
        root.requestFrames { delivered.append($0.predictedPresentationNanoseconds) }

        for time: UInt64 in [16_666_667, 33_333_333, 50_000_000] {
            #expect(context.advanceAnimations(predictedPresentationNanoseconds: time))
        }

        #expect(delivered == [16_666_667, 33_333_333, 50_000_000])
        // The registration and each delivered frame ask for the next frame.
        #expect(requests.count == 4)
    }

    @Test func callbacksRunInRegistrationOrder() throws {
        let (context, root) = try presentScene()
        var order: [String] = []
        root.requestFrames { _ in order.append("first") }
        root.requestFrames { _ in order.append("second") }

        _ = context.advanceAnimations(predictedPresentationNanoseconds: 1)

        #expect(order == ["first", "second"])
    }

    @Test func cancellingStopsDeliveryAndReleasesFrameDemand() throws {
        let (context, root) = try presentScene()
        let requests = FrameRequestCounter()
        context.setAnimationFrameRequestHandler { requests.count += 1 }
        var delivered = 0
        let request = root.requestFrames { _ in delivered += 1 }
        #expect(context.advanceAnimations(predictedPresentationNanoseconds: 1))
        let requestsBeforeCancel = requests.count

        request.cancel()
        request.cancel()

        #expect(request.isCancelled)
        #expect(!context.advanceAnimations(predictedPresentationNanoseconds: 2))
        #expect(delivered == 1)
        #expect(requests.count == requestsBeforeCancel)
    }

    @Test func aCallbackCancellingItselfIsNotCalledAgain() throws {
        let (context, root) = try presentScene()
        var delivered = 0
        var request: FrameRequest?
        request = root.requestFrames { _ in
            delivered += 1
            request?.cancel()
        }

        #expect(!context.advanceAnimations(predictedPresentationNanoseconds: 1))
        #expect(!context.advanceAnimations(predictedPresentationNanoseconds: 2))

        #expect(delivered == 1)
        #expect(request?.isCancelled == true)
    }

    @Test func aCallbackCancellingALaterOneSkipsItThatFrame() throws {
        let (context, root) = try presentScene()
        var order: [String] = []
        var later: FrameRequest?
        root.requestFrames { _ in
            order.append("first")
            later?.cancel()
        }
        later = root.requestFrames { _ in order.append("second") }

        _ = context.advanceAnimations(predictedPresentationNanoseconds: 1)

        #expect(order == ["first"])
    }

    @Test func destroyingTheViewEndsItsRegistration() throws {
        let (context, root) = try presentScene()
        var delivered = 0
        var request: FrameRequest?
        do {
            let child = Application.withUIContext(context) { View() }
            root.addSubview(child)
            request = child.requestFrames { _ in delivered += 1 }
            #expect(context.advanceAnimations(predictedPresentationNanoseconds: 1))
            child.removeFromSuperview()
        }

        #expect(!context.advanceAnimations(predictedPresentationNanoseconds: 2))
        #expect(delivered == 1)
        #expect(request?.isCancelled == true)
    }
}
