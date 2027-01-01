import CompositorServer
import CompositorWindowScene
import Layers
import Testing

@testable import CompositorWaylandRuntime

/// Release transition gate. Snapshot and mutation bounds are exact ownership
/// counts and do not depend on frame duration or machine throughput.
@Suite(.serialized)
struct BitmeadowCompositorTransitionStressTests {

    @MainActor
    @Test func firstMapPublishesAlreadyImportedRootContent() {
        let graph = WaylandTestGraph()
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let feeder = SceneFeeder(author: author, model: graph.model)
        let sample = ContentSample(
            sourceSurfaceID: 76,
            srcWidth: 1280,
            srcHeight: 720,
            logicalWidth: 1280,
            logicalHeight: 720)

        feeder.windowMapped(
            surfaceID: 76,
            x: 20,
            y: 30,
            width: 1280,
            height: 748,
            clientSurfaceID: 42,
            sample: sample)

        let contentUpdates = sink.transactions
            .flatMap(\.propertyUpdates)
            .compactMap(\.properties.content)
        let sampleUpdates = sink.transactions
            .flatMap(\.propertyUpdates)
            .compactMap(\.properties.contentSample)
        #expect(
            contentUpdates.contains(
                .external(ClientSurfaceContent(handle: 42))))
        #expect(sampleUpdates.contains(sample))
    }

    @MainActor
    @Test func aClosedWindowDepartsOverOneSnapshotAndIsRemovedWhenItsFadeEnds() throws {
        let graph = WaylandTestGraph()
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let renderService = RenderServiceSpy()
        let feeder = SceneFeeder(author: author, model: graph.model, renderService: renderService)
        let window = Self.mappedWindow(graph: graph, feeder: feeder, id: 9001, surfaceID: 77)

        // The in-memory sink completes every animation at its commit, so the
        // departure ends within the close.
        #expect(feeder.windowClosed(window, clientSurfaceID: 9))
        #expect(renderService.snapshotRequests.map(\.clientSurfaceID) == [9])
        #expect(graph.server.snapshots.liveCount == 0)
        #expect(author.scene(for: 77) == nil)

        let fades = sink.transactions.flatMap(\.animationsAdded).filter {
            $0.animation.keyPath == .opacity
        }
        #expect(fades.contains { $0.animation.toEndpoint == .scalar(0) })
        let snapshotCreates = sink.transactions
            .flatMap(\.created)
            .compactMap {
                if case .snapshot(let content) = $0.1.initialContent { return content }
                return nil
            }
        #expect(
            snapshotCreates.map(\.handle) == renderService.snapshotRequests.map(\.snapshot.raw))
    }

    /// The renderer may find that it cannot take a window's picture after the
    /// resize covered the window with it: the cover goes. The refusal of a
    /// picture that a later resize replaced leaves the new cover.
    @MainActor
    @Test func aFailedResizeSnapshotUncoversItsWindow() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 5, release: 10)
        let author = WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() })
        let feeder = SceneFeeder(author: author, model: session.graph.model)
        feeder.compositor = session.compositor
        let surface = try #require(session.surface)
        let window = Self.mappedWindow(
            graph: session.graph, feeder: feeder, id: 9007, surfaceID: surface.objectId)
        let snapshots = session.graph.server.snapshots

        feeder.captureForResize(window)
        feeder.captureForResize(window)
        let requests = session.renderer.snapshotRequests
        try #require(requests.count == 2)
        #expect(requests.map(\.clientSurfaceID) == [session.shownContent, session.shownContent])
        #expect(snapshots.liveCount == 1)

        requests[0].failed()
        #expect(snapshots.liveCount == 1)
        #expect(author.scene(for: UInt64(surface.objectId))?.snapshotLayer != nil)
        requests[1].failed()
        #expect(snapshots.liveCount == 0)
        #expect(author.scene(for: UInt64(surface.objectId))?.snapshotLayer == nil)
    }

    /// A client may ask for blur before its window maps. The window shows it from
    /// its first frame, and again when it comes back, until its client is done
    /// with it.
    @MainActor
    @Test func aWindowMapsWithTheBlurItsClientAskedFor() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        try session.commit(ClientBufferSession.buffers[0], acquire: 1, release: 2)
        let surface = try #require(session.surface)
        /// The blur published since the last call.
        var seen = 0
        func blurred() -> [Bool] {
            let transactions = session.published.transactions
            defer { seen = transactions.count }
            return transactions[seen...].flatMap(\.propertyUpdates)
                .compactMap(\.properties.backgroundEffect)
        }

        session.feeder.kdeBlurUpdated(surface, region: nil, wholeSurface: true)
        #expect(blurred() == [])
        session.feeder.windowMapped(
            surfaceID: surface.objectId, x: 20, y: 30, width: 640, height: 480)
        #expect(blurred() == [true])

        session.feeder.windowUnmapped(surfaceID: surface.objectId)
        #expect(blurred() == [])
        session.feeder.windowMapped(
            surfaceID: surface.objectId, x: 20, y: 30, width: 640, height: 480)
        #expect(blurred() == [true])

        session.feeder.kdeBlurCleared(surface)
        #expect(blurred() == [false])
        session.feeder.windowUnmapped(surfaceID: surface.objectId)
        session.feeder.windowMapped(
            surfaceID: surface.objectId, x: 20, y: 30, width: 640, height: 480)
        #expect(blurred() == [])
    }

    /// A client that draws with the GPU changes only what it damaged. The
    /// scene hears of all of it when a commit's damage named no image.
    @MainActor
    @Test func aBuffersDamageReachesTheScene() throws {
        let session = try ClientBufferSession()
        let fence = try ClientBufferSession.fence()
        _ = try session.timeline(holding: fence.rawValue)
        let buffers = ClientBufferSession.buffers
        try session.commit(buffers[0], acquire: 1, release: 2)
        let surface = try #require(session.surface)
        _ = Self.mappedWindow(
            graph: session.graph, feeder: session.feeder, id: 9008, surfaceID: surface.objectId)
        /// What the latest commit published as changed.
        func damage() throws -> [GeometryRect]? {
            let updates = session.published.transactions.flatMap(\.propertyUpdates)
            return try #require(updates.last { $0.properties.content != nil })
                .properties.contentDamage
        }
        let corner = WlRect(x: 0, y: 0, width: 1, height: 1)
        try session.commit(buffers[1], acquire: 3, release: 4, damage: [corner])
        #expect(try damage() == [GeometryRect(x: 0, y: 0, width: 2, height: 2)])

        try session.commit(damage: [WlRect(x: 3, y: 3, width: 1, height: 1)])
        try session.commit(buffers[0], acquire: 5, release: 6, damage: [corner])
        #expect(try damage() == nil)
        try session.commit(buffers[1], acquire: 7, release: 8, damage: [corner])
        #expect(try damage() == [GeometryRect(x: 0, y: 0, width: 2, height: 2)])
        try session.commit(buffers[0], acquire: 9, release: 10)
        #expect(try damage() == nil)
    }

    @MainActor
    @Test func theSessionLockRemovesDepartingScenesAndTheirSnapshots() throws {
        let graph = WaylandTestGraph()
        let sink = HeldCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let renderService = RenderServiceSpy()
        let feeder = SceneFeeder(author: author, model: graph.model, renderService: renderService)

        let window = Self.mappedWindow(graph: graph, feeder: feeder, id: 9003, surfaceID: 79)
        #expect(feeder.windowClosed(window, clientSurfaceID: 12))
        #expect(graph.server.snapshots.liveCount == 1)
        feeder.sessionLocked()
        #expect(graph.server.snapshots.liveCount == 0)
    }

    /// A departing window's snapshot belongs to its transition: releasing the
    /// feeder mid-departure releases it, and the render service goes with the
    /// last owner of the graph.
    @MainActor
    @Test func releasingTheFeederReleasesDepartingSnapshots() throws {
        var graph: WaylandTestGraph? = WaylandTestGraph()
        let sink = HeldCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        var renderService: RenderServiceSpy? = RenderServiceSpy()
        weak let releasedService = renderService
        let snapshots = graph!.server.snapshots
        graph?.server.renderService = renderService
        renderService = nil
        var feeder: SceneFeeder? = SceneFeeder(author: author, model: graph!.model)

        let window = Self.mappedWindow(graph: graph!, feeder: feeder!, id: 9004, surfaceID: 80)
        #expect(feeder?.windowClosed(window, clientSurfaceID: 13) == true)
        // Only the feeder keeps the graph, and with it the service.
        graph = nil
        #expect(releasedService != nil)
        #expect(snapshots.liveCount == 1)

        feeder = nil
        #expect(snapshots.liveCount == 0)
        #expect(releasedService == nil)
    }

    @MainActor
    @Test func anApplicationWindowOpensWithAFadeFromTransparent() throws {
        let graph = WaylandTestGraph()
        let sink = InMemoryCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let feeder = SceneFeeder(author: author, model: graph.model)
        let mark = sink.transactions.count
        _ = Self.mappedWindow(graph: graph, feeder: feeder, id: 9005, surfaceID: 81)
        let root = try #require(author.scene(for: 81)).rootLayer
        let fades = sink.transactions.dropFirst(mark).flatMap(\.animationsAdded).filter {
            $0.layer == root && $0.animation.keyPath == .opacity
        }
        #expect(fades.count == 1)
        #expect(fades.first?.animation.fromEndpoint == .scalar(0))
        #expect(fades.first?.animation.toEndpoint == .scalar(1))
        // The fade is published once, not on every flush.
        let later = sink.transactions.count
        feeder.flush()
        #expect(
            sink.transactions.dropFirst(later).flatMap(\.animationsAdded).isEmpty)
    }

    @MainActor
    @Test func aMinimizedWindowStaysInTheOrderUntilItsAnimationEnds() throws {
        let graph = WaylandTestGraph()
        let sink = HeldCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        let feeder = SceneFeeder(author: author, model: graph.model)
        let window = Self.mappedWindow(graph: graph, feeder: feeder, id: 9006, surfaceID: 82)
        let mark = sink.transactions.count

        window.minimized = true
        feeder.flush()
        // Animating out: still in the scene's order, no longer an input target.
        #expect(author.isAnimating(surfaceID: 82))
        #expect(!window.eligibleForInput())
        #expect(sink.transactions.dropFirst(mark).flatMap(\.detached).isEmpty)

        // Restored before the animation ends: it eases back from where it went.
        window.minimized = false
        feeder.flush()
        #expect(author.scene(for: 82) != nil)
        #expect(window.visibleInScene())
    }

    @MainActor
    private static func mappedWindow(
        graph: WaylandTestGraph, feeder: SceneFeeder, id: UInt64, surfaceID: UInt32
    ) -> Window {
        let window = graph.server.createWindow(source: .xdg, id: id)
        window.surfaceObjectId = surfaceID
        window.committedLogicalSize = RenderSize(w: 640, h: 480)
        window.setFrame(WindowRect(x: 20, y: 30, width: 640, height: 480))
        window.mapped = true
        feeder.windowMapped(surfaceID: surfaceID, x: 20, y: 30, width: 640, height: 480)
        feeder.flush()
        return window
    }
}

/// A commit sink that keeps animations running: nothing it receives completes.
@MainActor
private final class HeldCommitSink: CommitSink {
    let resourceHostHandle: UInt64 = 0
    let runtimeHost: LayerRuntimeHost = .inMemory()

    private(set) var transactions: [LayerTransactionBatch] = []

    func commit(_ transaction: LayerTransactionBatch) throws(LayerError) {
        transactions.append(transaction)
    }
}
