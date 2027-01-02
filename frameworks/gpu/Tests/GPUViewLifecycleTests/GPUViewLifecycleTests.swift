import GPUViewLifecycle
import BitmeadowDiagnostics
import BitmeadowSynchronization
import BitmeadowUI
import Testing
import UITestSupport

private typealias PixelSize = ExternalImageView.PixelSize

private struct Fault: Error, Equatable {
    var name: String
}

/// An image that the test, as the host, holds until it releases it.
@MainActor
private final class FakeImage {
    let size: PixelSize
    var isHeld = false
    init(size: PixelSize) { self.size = size }
}

/// A device that records its work and fails where a test asks it to.
@MainActor
private final class FakeSession: GPUViewSession {
    let device: Int
    var canBeginFrame = true
    var deviceFailure, makeFailure, drawFailure, presentFailure: (any Error)?
    private(set) var made: [FakeImage] = []
    private(set) var presented: [FakeImage] = []

    init(device: Int) { self.device = device }

    func checkDevice() throws {
        if let deviceFailure { throw deviceFailure }
    }

    func makeImage(size: PixelSize) throws -> FakeImage {
        if let makeFailure { throw makeFailure }
        let image = FakeImage(size: size)
        made.append(image)
        return image
    }

    func isFree(_ image: FakeImage) -> Bool { !image.isHeld }

    func draw(_ content: String, into image: FakeImage) throws {
        #expect(!image.isHeld, "drew into an image the host still shows")
        if let drawFailure { throw drawFailure }
    }

    func present(_ image: FakeImage) throws {
        if let presentFailure { throw presentFailure }
        image.isHeld = true
        presented.append(image)
    }
}

/// A view in a real window and scene, over a host and device the test drives.
@MainActor
private final class Harness {
    typealias Lifecycle = GPUViewLifecycle<FakeSession, Int>

    final class GPUContentView: View {
        var lifecycle: Lifecycle?
        isolated deinit {}
        override func layout() { lifecycle?.setNeedsUpdate() }
        override func retainedHierarchyWillDetach() {
            lifecycle?.ownerWillDetach()
            super.retainedHierarchyWillDetach()
        }
    }

    let root = View()
    let parent = View()
    let window = Window(title: "GPU view")
    let scene: WindowScene
    var view: GPUContentView? = GPUContentView()
    var lifecycle: Lifecycle { view!.lifecycle! }

    var host = GPUViewHost<Int>.ready(1, PixelSize(width: 80, height: 60))
    /// Whether the host asked its display for another frame.
    private(set) var isAwake = false
    typealias Preparation = (device: Int, resume: CheckedContinuation<FakeSession, any Error>)
    private(set) var preparations: [Preparation] = []
    private(set) var phases: [String] = []
    private(set) var opportunities: [GPUViewOpportunity] = []
    private(set) var submitted: [String] = []
    /// What `update` returns, given how often it ran.
    var supply: (Int) -> Lifecycle.Update? = { ("frame \($0)", false) }
    private var now: UInt64 = 1_000_000_000

    /// A harness with a UI context of its own. Tests that suspend interleave,
    /// and a context asks one host for frames.
    static func make() -> Harness {
        let context = UIContext(services: testUIContext().services, runtimeHost: .inMemory())
        return Application.withUIContext(context) { Harness() }
    }

    private init() {
        root.frame = Rect(x: 0, y: 0, width: 200, height: 200)
        parent.frame = root.frame
        view!.frame = Rect(x: 0, y: 0, width: 40, height: 30)
        window.setContentView(root)
        root.addSubview(parent)
        parent.addSubview(view!)
        window.orderFront()
        scene = WindowScene(inMemoryWindows: [window])
        scene.setFrameRequestHandler { [weak self] in self?.isAwake = true }

        let lifecycle = Lifecycle(
            owner: view!, host: { [unowned self] in host },
            prepare: { [unowned self] device in
                try await withCheckedThrowingContinuation { preparations.append((device, $0)) }
            })
        view!.lifecycle = lifecycle
        lifecycle.phaseDidChange = { [unowned self] in phases.append($0.name) }
        lifecycle.didSubmit = { [unowned self] in submitted.append($0) }
        lifecycle.update = { [unowned self] in
            opportunities.append($0)
            return supply(opportunities.count)
        }
    }

    /// Run frames until the host sleeps, and return how many ran.
    @discardableResult
    func settle(limit: Int = 10) throws -> Int {
        var count = 0
        while isAwake, count < limit {
            try frame()
            count += 1
        }
        return count
    }

    func frame(after nanoseconds: UInt64 = 10_000_000) throws {
        isAwake = false
        now += nanoseconds
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: now))
    }

    /// Let the preparation task reach its continuation, or its result arrive.
    func turn(until condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        #expect(condition())
    }

    /// Finish the newest preparation with a session for its device.
    @discardableResult
    func prepared(_ count: Int = 1) async throws -> FakeSession {
        await turn { preparations.count == count }
        let last = try #require(preparations.last)
        let session = FakeSession(device: last.device)
        last.resume.resume(returning: session)
        await turn { lifecycle.phase.name == "ready" }
        return session
    }

    /// A harness whose first image is on screen.
    static func showing() async throws -> (Harness, FakeSession) {
        let harness = Harness.make()
        try harness.settle()
        let session = try await harness.prepared()
        try harness.settle()
        #expect(harness.submitted == ["frame 1"])
        return (harness, session)
    }
}

extension GPUViewPhase {
    fileprivate var name: String {
        switch self {
        case .waiting: "waiting"
        case .preparing: "preparing"
        case .ready: "ready"
        case .failed(let error): "failed \((error as? Fault)?.name ?? "\(error)")"
        }
    }
}

@MainActor
@Suite(.uiContext) struct GPUViewLifecycleTests {
    // MARK: - Start and demand

    @Test func aStillViewDrawsOnceAndThenAsksForNothing() async throws {
        let harness = Harness.make()
        try harness.settle()
        #expect(harness.phases == ["preparing"])
        #expect(!harness.isAwake, "preparation needs no frames")

        let session = try await harness.prepared()
        #expect(harness.isAwake, "a prepared view asks for its first frame")
        try harness.settle()

        #expect(harness.submitted == ["frame 1"])
        #expect(session.presented.count == 1)
        #expect(!harness.isAwake)
    }

    @Test func aHostThatIsNotReadyIsAskedAgain() async throws {
        let harness = Harness.make()
        harness.host = .pending
        try harness.settle(limit: 3)
        #expect(harness.isAwake)
        #expect(harness.phases.isEmpty)

        harness.host = .ready(1, PixelSize(width: 80, height: 60))
        try harness.settle()
        #expect(harness.phases == ["preparing"])
    }

    @Test func anEmptyViewRestsUntilItHasASize() async throws {
        let harness = Harness.make()
        harness.host = .empty
        try harness.settle()
        #expect(!harness.isAwake)

        harness.host = .ready(1, PixelSize(width: 80, height: 60))
        harness.view!.frame = Rect(x: 0, y: 0, width: 50, height: 30)
        try harness.settle()
        #expect(harness.phases == ["preparing"])
    }

    @Test func aMovingViewUpdatesUntilItSettles() async throws {
        let harness = Harness.make()
        harness.supply = { ("frame \($0)", $0 < 3) }
        try harness.settle()
        let session = try await harness.prepared()
        for _ in 0..<5 where harness.isAwake {
            try harness.frame()
            // The host returns every image but the newest.
            for image in session.presented.dropLast() { image.isHeld = false }
        }
        #expect(harness.submitted == ["frame 1", "frame 2", "frame 3"])
        #expect(!harness.isAwake)
        #expect(harness.opportunities.map(\.elapsed) == [0, 0.01, 0.01])
        #expect(session.made.count == 2, "returned images are drawn again")

        harness.lifecycle.setNeedsUpdate()
        try harness.settle()
        #expect(harness.opportunities.last?.elapsed == 0, "a rest is not elapsed time")
    }

    @Test func anUpdateWithoutContentDrawsNothingAndRests() async throws {
        let (harness, session) = try await Harness.showing()
        harness.supply = { _ in nil }
        harness.lifecycle.setNeedsUpdate()
        try harness.settle()
        #expect(harness.opportunities.count == 2)
        #expect(session.presented.count == 1)
        #expect(!harness.isAwake)
    }

    @Test func askingForAnotherUpdateFromWithinOneIsKept() async throws {
        let (harness, _) = try await Harness.showing()
        harness.supply = { [unowned harness] count in
            if count == 2 { harness.lifecycle.setNeedsUpdate() }
            return ("frame \(count)", false)
        }
        harness.lifecycle.setNeedsUpdate()
        try harness.settle()
        #expect(harness.submitted == ["frame 1", "frame 2", "frame 3"])
    }

    // MARK: - Visibility

    @Test(arguments: [true, false])
    func aHiddenViewAsksForNothingAndResumesWithoutElapsedTime(hidesAncestor: Bool) async throws {
        let (harness, session) = try await Harness.showing()
        harness.supply = { ("frame \($0)", true) }
        harness.lifecycle.setNeedsUpdate()
        try harness.frame()
        let hidden = hidesAncestor ? harness.parent : harness.view!

        hidden.isHidden = true
        try harness.settle()
        #expect(!harness.isAwake)
        let count = harness.opportunities.count

        for image in session.presented { image.isHeld = false }
        hidden.isHidden = false
        #expect(harness.isAwake)
        try harness.frame(after: 5_000_000_000)
        #expect(harness.opportunities.count == count + 1)
        #expect(harness.opportunities.last?.elapsed == 0)
    }

    // MARK: - Images

    @Test func aBusyHostGetsOnlyTheNewestContent() async throws {
        let (harness, session) = try await Harness.showing()
        harness.supply = { ("frame \($0)", $0 < 6) }
        harness.lifecycle.setNeedsUpdate()
        try harness.settle(limit: 8)
        #expect(harness.submitted == ["frame 1", "frame 2", "frame 3"])
        #expect(harness.opportunities.count == 6, "motion advances without an image")
        #expect(session.made.count == Harness.Lifecycle.imageLimit)
        #expect(harness.isAwake, "the last content still waits")

        session.presented[0].isHeld = false
        try harness.settle()
        #expect(harness.submitted.last == "frame 6")
        #expect(harness.opportunities.count == 6)
        #expect(!harness.isAwake)
    }

    @Test func aBusyGPUIsNeverWaitedFor() async throws {
        let (harness, session) = try await Harness.showing()
        session.canBeginFrame = false
        harness.lifecycle.setNeedsUpdate()
        try harness.settle(limit: 3)
        #expect(session.presented.count == 1)
        session.canBeginFrame = true
        try harness.settle()
        #expect(harness.submitted == ["frame 1", "frame 2"])
    }

    @Test func aResizeDrawsAtTheNewSizeAndDropsReturnedImages() async throws {
        let (harness, session) = try await Harness.showing()
        let old = session.presented[0]
        let size = PixelSize(width: 120, height: 60)
        harness.host = .ready(1, size)
        harness.view!.frame = Rect(x: 0, y: 0, width: 60, height: 30)
        try harness.settle()
        #expect(harness.opportunities.last?.size == size)
        #expect(session.presented.last?.size == size)

        // The host returns the old image after the resize.
        old.isHeld = false
        for _ in 0..<2 {
            harness.lifecycle.setNeedsUpdate()
            try harness.settle()
        }
        #expect(session.made.map(\.size) == [old.size, size, size, size])
    }

    @Test func aSizeThatChangesWhileDrawingIsDrawnAgain() async throws {
        let (harness, session) = try await Harness.showing()
        session.presentFailure = ExternalImageError.sizeMismatch(
            expected: PixelSize(width: 1, height: 1), actual: PixelSize(width: 80, height: 60))
        harness.lifecycle.setNeedsUpdate()
        try harness.frame()
        let refused = try #require(session.made.last)
        #expect(harness.lifecycle.phase.name == "ready")

        session.presentFailure = nil
        try harness.settle()
        #expect(session.presented.count == 2)
        #expect(session.presented.last !== refused, "the GPU may still draw into it")
    }

    // MARK: - Leaving and moving

    @Test func returningToAWindowOnTheSameDeviceKeepsTheRenderer() async throws {
        let (harness, session) = try await Harness.showing()
        let view = harness.view!
        view.removeFromSuperview()
        try harness.settle()
        #expect(!harness.isAwake, "a detached view asks for nothing")

        // The host returns its image after the view has left.
        session.presented[0].isHeld = false
        harness.parent.addSubview(view)
        try harness.settle()
        #expect(harness.submitted == ["frame 1", "frame 2"], "the host dropped the old image")
        #expect(harness.preparations.count == 1)
        #expect(session.made.count == 1)
    }

    @Test func aWindowOnAnotherDevicePreparesAgain() async throws {
        let (harness, first) = try await Harness.showing()
        let view = harness.view!
        view.removeFromSuperview()
        harness.host = .ready(2, PixelSize(width: 80, height: 60))
        harness.parent.addSubview(view)
        try harness.settle()
        let second = try await harness.prepared(2)
        try harness.settle()
        #expect(second.device == 2)
        #expect(second.presented.count == 1)
        #expect(first.presented.count == 1)
    }

    @Test func aPreparationForADeviceTheViewLeftIsDiscarded() async throws {
        let harness = Harness.make()
        try harness.settle()
        await harness.turn { harness.preparations.count == 1 }
        let view = harness.view!
        view.removeFromSuperview()
        harness.host = .ready(2, PixelSize(width: 80, height: 60))
        harness.parent.addSubview(view)
        try harness.settle()

        weak var stale: FakeSession?
        do {
            let session = FakeSession(device: 1)
            stale = session
            harness.preparations[0].resume.resume(returning: session)
        }
        let current = try await harness.prepared(2)
        await harness.turn { stale == nil }
        try harness.settle()
        #expect(current.device == 2)
        #expect(current.presented.count == 1)
    }

    @Test func aViewGoneBeforeItsPreparationStartsOpensNoDevice() async throws {
        let harness = Harness.make()
        try harness.settle()
        #expect(harness.phases == ["preparing"])
        harness.view!.removeFromSuperview()
        harness.view = nil
        for _ in 0..<100 { await Task.yield() }
        #expect(harness.preparations.isEmpty)
    }

    @Test func aPreparationOutlivingItsViewChangesNothing() async throws {
        let harness = Harness.make()
        try harness.settle()
        await harness.turn { harness.preparations.count == 1 }
        weak let lifecycle = harness.lifecycle
        harness.view!.removeFromSuperview()
        harness.view = nil
        #expect(lifecycle == nil, "preparation does not keep the view's state")

        weak var session: FakeSession?
        do {
            let late = FakeSession(device: 1)
            session = late
            harness.preparations[0].resume.resume(returning: late)
        }
        await harness.turn { session == nil }
        #expect(harness.phases == ["preparing"])
    }

    @Test func anImageReturnedAfterItsViewIsGoneIsReleased() async throws {
        let (harness, session) = try await Harness.showing()
        let image = session.presented[0]
        weak let lifecycle = harness.lifecycle
        harness.view!.removeFromSuperview()
        harness.view = nil
        #expect(lifecycle == nil)
        image.isHeld = false
        try harness.settle()
        #expect(!harness.isAwake)
    }

    // MARK: - Failure

    @Test(arguments: ["prepare", "make", "draw", "present"])
    func aFailureStopsTheViewOnceAndRetryRecovers(stage: String) async throws {
        let harness = Harness.make()
        harness.supply = { ("frame \($0)", true) }
        try harness.settle()
        let fault = Fault(name: stage)
        if stage == "prepare" {
            await harness.turn { harness.preparations.count == 1 }
            harness.preparations[0].resume.resume(throwing: fault)
            await harness.turn { harness.phases.count == 2 }
        } else {
            let session = try await harness.prepared()
            switch stage {
            case "make": session.makeFailure = fault
            case "draw": session.drawFailure = fault
            default: session.presentFailure = fault
            }
            try harness.settle()
        }
        #expect(harness.phases.last == "failed \(stage)")
        let changes = harness.phases.count
        harness.lifecycle.setNeedsUpdate()
        try harness.settle()
        #expect(!harness.isAwake)
        #expect(harness.phases.count == changes, "a failure is reported once")

        harness.supply = { ("frame \($0)", false) }
        harness.lifecycle.retry()
        try harness.settle()
        let session = try await harness.prepared(2)
        try harness.settle()
        #expect(session.presented.count == 1)
    }

    /// A device that stopped returns no image, so waiting for one would leave
    /// the view frozen instead of failed.
    @Test func aFailedDeviceIsNoticedWhileEveryImageIsOut() async throws {
        let (harness, session) = try await Harness.showing()
        harness.supply = { ("frame \($0)", true) }
        harness.lifecycle.setNeedsUpdate()
        try harness.settle(limit: 6)
        #expect(session.presented.count == Harness.Lifecycle.imageLimit)

        session.canBeginFrame = false
        session.deviceFailure = Fault(name: "device")
        try harness.settle()
        #expect(harness.phases.last == "failed device")
        #expect(!harness.isAwake)
    }

    @Test func aHostWithoutExternalImagesFails() throws {
        let harness = Harness.make()
        harness.host = .unavailable
        try harness.settle()
        #expect(harness.phases == ["failed unavailable"])
        #expect(!harness.isAwake)
    }

    /// A failed view only leaves a gap in its window, so it says why in the
    /// log even when nothing watches its phase.
    @Test func aFailureIsLoggedWithoutAHandler() throws {
        let lines = Lock<[String]>([])
        let registration = BitmeadowLogging.install(maximumRecordBytes: 512) { line in
            lines.withLock { $0.append(line) }
        }
        defer { registration.cancel() }
        let harness = Harness.make()
        harness.lifecycle.phaseDidChange = nil
        harness.host = .unavailable
        try harness.settle()
        let prefix = "[bitmeadow][error][gpu-view] a GPU view stopped drawing: "
        #expect(lines.withLock { $0 }.contains { $0.hasPrefix(prefix + "unavailable") })
    }

    /// The host may open its next device only once the old one is let go.
    @Test func aRestingViewLetsGoOfALostHostDeviceAtOnce() async throws {
        let harness = Harness.make()
        weak var lost: FakeSession?
        do {
            try harness.settle()
            lost = try await harness.prepared()
            try harness.settle()
        }
        #expect(lost != nil && !harness.isAwake)

        harness.host = .pending
        harness.lifecycle.hostDeviceDidChange()
        #expect(lost == nil, "released without waiting for a frame")
        #expect(harness.phases.last == "waiting")
        #expect(harness.isAwake)

        harness.host = .ready(2, PixelSize(width: 80, height: 60))
        try harness.settle()
        let next = try await harness.prepared(2)
        try harness.settle()
        #expect(next.device == 2)
        #expect(next.presented.count == 1)
    }

    @Test func aDeviceChangeEndsAFailure() async throws {
        let (harness, session) = try await Harness.showing()
        session.drawFailure = Fault(name: "draw")
        harness.lifecycle.setNeedsUpdate()
        try harness.settle()
        #expect(harness.phases.last == "failed draw")

        harness.lifecycle.hostDeviceDidChange()
        try harness.settle()
        try await harness.prepared(2)
        try harness.settle()
        #expect(harness.submitted.count == 2)
    }

    @Test func aViewCanRetryFromItsFailureHandler() async throws {
        let (harness, session) = try await Harness.showing()
        let lifecycle = harness.lifecycle
        lifecycle.phaseDidChange = { [unowned lifecycle] in
            if case .failed = $0 { lifecycle.retry() }
        }
        session.drawFailure = Fault(name: "draw")
        lifecycle.setNeedsUpdate()
        try harness.settle()
        let second = try await harness.prepared(2)
        try harness.settle()
        #expect(second.presented.count == 1)
    }

    @Test func aViewCanLeaveFromItsUpdate() async throws {
        let (harness, session) = try await Harness.showing()
        let view = harness.view!
        harness.supply = { count in
            view.removeFromSuperview()
            return ("frame \(count)", true)
        }
        harness.lifecycle.setNeedsUpdate()
        try harness.settle()
        #expect(!harness.isAwake)
        #expect(session.presented.count == 1, "a view outside a window presents nothing")
    }
}
