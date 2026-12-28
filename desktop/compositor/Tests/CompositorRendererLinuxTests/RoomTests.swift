import FrameExecution
import FramePlanning
import NucleusGraphics
internal import NucleusRendering
internal import NucleusSynchronization
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// What the renderer does when something it is asked for finds no room, in the
/// memory its images may take or in its device's queue: a frame comes back by
/// itself, and what others ask for is refused.
@MainActor
@Suite(.serialized) struct RoomTests {
    private static let client: UInt64 = 5

    private final class WakeSink: AsyncRenderWakeSink {
        private let woken = Lock(false)
        nonisolated func signalRenderWork() { woken.withLock { $0 = true } }
        func take() -> Bool {
            woken.withLock { state in
                defer { state = false }
                return state
            }
        }
    }

    /// A display that leaves the output's tint to the renderer, whose frames
    /// are then composed in an image of their own.
    private final class Display: PresentationBackend {
        private let offscreen: OffscreenPresenter
        var cursor: OutputCursor?
        private var shown: OutputCursor?

        init(_ offscreen: OffscreenPresenter) { self.offscreen = offscreen }

        func presentableOutputIDs() -> [UInt64] { [1] }
        func isReadyToPresent(_ outputID: UInt64) -> Bool { true }
        func convertsComposition(_ outputID: UInt64, contentRange: ContentRange) -> Bool { false }
        func prepareTarget(_ outputID: UInt64, contentRange: ContentRange) {}
        func acquireTarget(_ outputID: UInt64) -> VulkanFrameTarget? {
            offscreen.acquireTarget(outputID)
        }
        func cursorComposition(_ outputID: UInt64) -> CursorComposition {
            CursorComposition(previous: shown, image: cursor)
        }
        func present(_ frame: RecordedFrame) -> PresentationAnswer {
            shown = cursor
            return .accepted
        }
        func didPresentFrame() {}
    }

    private struct Lane {
        let resourceHost: SwiftResourceHost
        let renderer: CompositorRenderer
        let display: Display
        let scene: ScenePublisher<VulkanRenderGPU>
        let wake: WakeSink
        var core: RenderCore<VulkanRenderGPU> { renderer.core }

        @MainActor
        func storage() throws -> ImageStorage {
            try requireValue(core.frameDriver, "no renderer").stores.storage
        }

        /// Ask for output 1's next frame of the scene as it is now.
        @MainActor
        func show() throws -> OutputRenderOutcome {
            let published = try requireValue(scene.publish(), "no room for the scene")
            var outcome: OutputRenderOutcome?
            core.renderReady(backend: display, adopted: published) { outcome = $0.outcome }
            return try requireValue(outcome, "the output has no report")
        }

        /// Move the window, which every later frame has to draw.
        @MainActor
        func move(to x: Float) throws {
            var update = LayerPropertyUpdate(nodeId: 1)
            update.position = Point2D(x: x, y: 8)
            var transaction = Transaction(contextId: compositorContextId)
            transaction.propertyUpdates = [update]
            try scene.store.ingest(transaction).get()
        }

        /// Copy all of output 1 as its next frame shows it.
        @MainActor
        func copy(_ id: UInt64, completion: @escaping (FrameCopyOutcome) -> Void) throws {
            let request = FrameCopyRequest<VulkanFrameTarget>(
                outputID: 1, width: 64, height: 64, destination: .pixels)
            try requireTrue(
                core.requestFrameCopy(id, request, completion: completion), "the copy was refused")
        }

        /// Poll the renderer as its host does until `isDone`.
        @MainActor
        func poll(_ what: String, until isDone: () -> Bool) throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while !isDone() {
                try requireTrue(ContinuousClock.now < deadline, "\(what) never came")
                core.pollWork()
            }
        }

        @MainActor
        func expectNoValidationErrors() throws {
            let validation = try #require(core.gpu.device.instance.validation)
            #expect(validation.errorCount == 0)
        }
    }

    /// One output over one layer, which `content` fills.
    private func makeLane(
        _ composing: Composing, _ content: (SwiftResourceHost) -> InitialContent
    ) throws -> Lane {
        let resourceHost = SwiftResourceHost()
        let wake = WakeSink()
        let renderNode = try requireProvisionedDrmRenderNode()
        let renderer = try requireValue(
            CompositorRenderer.create(
                renderNode: renderNode, enableValidation: true, resourceHost: resourceHost,
                asyncRenderWakeSink: wake, makeComposer: composing.maker),
            "no renderer")
        let offscreen = try requireValue(
            OffscreenPresenter.create(renderer: renderer), "no offscreen presenter")
        try requireTrue(
            offscreen.attach(
                outputID: 1, pixelWidth: 64, pixelHeight: 64, logicalX: 0, logicalY: 0,
                logicalWidth: 64, logicalHeight: 64, fractionalScale: 1, color: .sRGBDefault),
            "the output did not attach")
        renderer.core.setColorAdjustment(
            outputID: 1, OutputColorAdjustment(nightLightKelvin: 4000))
        let lane = Lane(
            resourceHost: resourceHost, renderer: renderer, display: Display(offscreen),
            scene: ScenePublisher(
                store: RetainedTreeStore(resourceHost: resourceHost), core: renderer.core,
                wake: wake), wake: wake)
        var layer = FrameDriverTests.layer(1, x: 8, y: 8, w: 32, h: 32)
        layer.initialContent = content(resourceHost)
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [layer]
        transaction.inserted = [LayerInserted(nodeId: 1, parentId: 0, index: 0)]
        try lane.scene.store.ingest(transaction).get()
        return lane
    }

    /// A lane whose layer is a client's window, 16 pixels square.
    private func makeWindow(_ composing: Composing) throws -> Lane {
        let lane = try makeLane(composing) { _ in
            .external(ClientSurfaceID(raw: UInt32(Self.client)))
        }
        try lane.core.showClient(Self.client, gray: 255)
        return lane
    }

    /// A frame without room for its images comes to nothing. The renderer asks
    /// its host for another, again and again, and shows it once there is room.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aFrameWithoutRoomIsShownOnceThereIsSome(_ composing: Composing) throws {
        let lane = try makeWindow(composing)
        let core = lane.core
        let storage = try lane.storage()
        let others = try requireValue(
            storage.admit(.composition, bytes: storage.limits.ceiling, need: .required),
            "images took room before any frame")
        for _ in 0..<3 {
            #expect(try lane.show() == .failed(.exhausted))
            _ = lane.wake.take()
            try lane.poll("another try") { lane.wake.take() }
        }
        #expect(core.lastSubmittedSerial == 0 && core.lacksRoom)

        storage.release(others)
        #expect(try lane.show() == .submitted)
        core.waitForGpuIdle()
        #expect(!core.lacksRoom && core.workPollDelay == nil)
        #expect(try lane.show() == .unchanged)
        try lane.expectNoValidationErrors()
    }

    /// A frame the queue refuses failed to be recorded, whatever ran out of
    /// room before it: a frame of the same renderer, which the refusal then
    /// replaces, or a copy the frame had taken. A composer whose painter goes on
    /// takes what that refuses for a painting without memory.
    @Test(arguments: [(Composing.graphite, false), (.graphite, true), (.native, true)])
    func gpuDRM_aRefusedFrameIsNotTakenForOneWithoutRoom(
        _ composing: Composing, replaces: Bool
    ) throws {
        let lane = try makeWindow(composing)
        let core = lane.core
        let storage = try lane.storage()
        func takeRoom() throws -> ImageStorage.Lease {
            try requireValue(
                storage.admit(
                    .composition, bytes: storage.limits.ceiling - storage.takenBytes,
                    need: .required), "no room to take")
        }
        try lane.scene.store.addCurve(over: 1)
        try lane.scene.store.paintCurve(0)
        var others = try takeRoom()
        #expect(try lane.show() == .failed(.exhausted))
        storage.release(others)
        #expect(try lane.show() == .submitted)
        core.waitForGpuIdle()

        others = try takeRoom()
        var hasFailed = false
        if !replaces { try lane.copy(1) { if case .failed = $0 { hasFailed = true } } }
        // The first curve's page has room for the second.
        try lane.scene.store.paintCurve(1)
        unsafe core.gpu.graphiteContext.failNextInsertion(
            replaces ? .addCommandsFailed : .invalidRecording)
        #expect(try lane.show() == .failed(.recording))
        #expect(storage.shortages == (replaces ? 1 : 2) && hasFailed == !replaces)
        #expect(!core.lacksRoom)
        let isReplaced = try lane.storage() !== storage
        #expect(isReplaced == replaces)
        storage.release(others)
        #expect(try lane.show() == .submitted)
        core.waitForGpuIdle()
        try lane.expectNoValidationErrors()
    }

    /// A copy without room fails, and the frame it was asked of is shown.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aCopyWithoutRoomCostsNoFrame(_ composing: Composing) throws {
        let lane = try makeWindow(composing)
        let storage = try lane.storage()
        #expect(try lane.show() == .submitted)
        lane.core.waitForGpuIdle()
        let others = try requireValue(
            storage.admit(
                .composition, bytes: storage.limits.ceiling - storage.takenBytes, need: .required),
            "no room to take")
        var hasFailed = false
        try lane.copy(1) { if case .failed = $0 { hasFailed = true } }
        try lane.move(to: 20)
        #expect(try lane.show() == .submitted)
        #expect(!lane.core.lacksRoom)
        try lane.poll("the copy's failure") { hasFailed }
        storage.release(others)
        lane.core.waitForGpuIdle()
        try lane.expectNoValidationErrors()
    }

    /// While the device has not finished as much as its queue may hold,
    /// nothing more is given to it. The frame that was due follows once it
    /// has.
    @Test(arguments: Composing.allCases)
    func gpuDRM_aFullQueueTakesNothingMore(_ composing: Composing) throws {
        let lane = try makeWindow(composing)
        let core = lane.core
        #expect(try lane.show() == .submitted)
        core.waitForGpuIdle()
        let gate = try QueueGate(core.gpu.device)
        defer {
            withExtendedLifetime(lane) {
                gate.openAll()
                core.waitForGpuIdle()
            }
        }
        try gate.close()
        let snapshots = lane.resourceHost.snapshots
        func takeSnapshot() -> Bool {
            let snapshot = snapshots.reserve()
            defer { snapshots.release(snapshot) }
            return core.captureSurfaceSnapshot(snapshot, of: Self.client)
        }
        func read() -> Bool {
            core.beginReadSurfaceTextureBGRA(1, clientSurfaceID: Self.client) { _ in }
        }
        for taken in 0..<SubmissionLedger.capacity {
            try requireTrue(takeSnapshot(), "the queue took only \(taken)")
        }
        let last = core.lastSubmittedSerial
        try lane.move(to: 20)
        #expect(!takeSnapshot() && !read())
        #expect(try lane.show() == .failed(.exhausted))
        #expect(core.lacksRoom && core.lastSubmittedSerial == last)

        gate.openAll()
        core.waitForGpuIdle()
        #expect(try lane.show() == .submitted)
        #expect(!core.lacksRoom && takeSnapshot() && read())
        try lane.expectNoValidationErrors()
    }

    /// What a capture is drawn into, and what a frame needs only to be made,
    /// take room until the device is done with them. The pointer's picture
    /// stays. A composer keeps the rest as well, for the submissions that
    /// follow, until there is no memory for something.
    @Test(arguments: Composing.allCases)
    func gpuDRM_whatOneSubmissionNeedsTakesRoomUntilItFinishes(_ composing: Composing) throws {
        let lane = try makeWindow(composing)
        let core = lane.core
        let storage = try lane.storage()
        #expect(try lane.show() == .submitted)
        core.waitForGpuIdle()
        // Its composition, in half floats, and whatever tables convert it.
        let resting = storage.takenBytes
        #expect(resting >= 64 * 64 * 8)
        let gate = try QueueGate(core.gpu.device)
        defer {
            withExtendedLifetime(lane) {
                gate.openAll()
                core.waitForGpuIdle()
            }
        }
        try gate.close()
        var arrived = 0
        try requireTrue(
            core.beginReadSurfaceTextureBGRA(1, clientSurfaceID: Self.client) {
                if $0 != nil { arrived += 1 }
            }, "the window was not read")
        /// Whether what is needed beyond `resting` takes room. A composer's
        /// images can be larger than what they are for.
        func takes(_ needed: UInt64) -> Bool {
            switch composing {
            case .graphite: storage.takenBytes == resting + needed
            case .native: storage.takenBytes >= resting + needed
            }
        }
        let read: UInt64 = 16 * 16 * 4
        #expect(takes(read))

        try lane.copy(2) { if case .copied = $0 { arrived += 1 } }
        lane.display.cursor = OutputCursor(
            pixels: [UInt8](repeating: 255, count: 4 * 4 * 4), width: 4, height: 4, x: 12, y: 12,
            generation: 1)
        #expect(try lane.show() == .submitted)
        let copy: UInt64 = 64 * 64 * 4
        let pointer: UInt64 = 4 * 4 * 4
        // The pointer is blended in an image of its size and the
        // composition's colors.
        let blend: UInt64 = 4 * 4 * 8
        #expect(takes(read + copy + pointer + blend))

        gate.openAll()
        core.waitForGpuIdle()
        try lane.poll("what was captured") { arrived == 2 }
        #expect(storage.bytes(of: .pointer) == pointer)
        switch composing {
        case .graphite: #expect(takes(pointer))
        case .native:
            lane.display.cursor = nil
            storage.deviceRefused()
            try lane.move(to: 20)
            #expect(try lane.show() == .submitted)
            core.waitForGpuIdle()
            #expect(storage.takenBytes == resting)
        }
        try lane.expectNoValidationErrors()
    }

    /// Another renderer decodes a scene's images again. Each frame after that
    /// shows those it has, though the scene never changes and the renderer
    /// before it had seen more of them.
    @Test(arguments: Composing.allCases)
    func gpuDRM_imagesAreShownAgainByTheNextRenderer(_ composing: Composing) throws {
        let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255]]
        var handles: [UInt64] = []
        let lane = try makeLane(composing) { host in
            handles = colors.map { color in
                host.images.register(
                    ImageSource(
                        content: .raw(
                            RawPixelBuffer(
                                width: 8, height: 8, order: .rgba, isPremultiplied: true,
                                pixels: (0..<64).flatMap { _ in color }))))
            }
            return .paint(
                host.paintContents.register(
                    handles.enumerated().map { index, handle in
                        PaintCommand(
                            kind: .image, x: Float(index * 8), y: 0, w: 8, h: 8,
                            imageHandle: handle)
                    }, width: 32, height: 32))
        }
        let core = lane.core
        /// The middle of each image once no frame has more to show.
        func settled() throws -> [[UInt8]] {
            var outcome = try lane.show()
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while outcome != .unchanged
                || !handles.allSatisfy({
                    core.frameDriver?.imageResidency(handle: $0) == .resident
                })
            {
                try requireTrue(ContinuousClock.now < deadline, "the images never came")
                core.waitForGpuIdle()
                outcome = try lane.show()
            }
            var pixels: [UInt8]?
            try lane.copy(1) { if case .copied(let copied) = $0 { pixels = copied?.bytes() } }
            _ = try lane.show()
            try lane.poll("the copy") { pixels != nil }
            let shown = try requireValue(pixels, "no copy")
            return colors.indices.map { index in
                let at = (12 * 64 + 12 + index * 8) * 4
                return [shown[at + 2], shown[at + 1], shown[at], shown[at + 3]]
            }
        }
        #expect(try settled() == colors)
        for _ in 0..<2 {
            try requireTrue(core.recreateGraphiteRenderer(), "the renderer was not replaced")
            #expect(try settled() == colors)
        }
        try lane.expectNoValidationErrors()
    }
}
