import NucleusCompositorServer
import NucleusCompositorWindowScene
import NucleusLayers
import Testing

@testable import NucleusCompositorWaylandRuntime

/// Release transition gate. Snapshot and mutation bounds are exact ownership
/// counts and do not depend on frame duration or machine throughput.
@Suite(.serialized)
struct NucleusCompositorTransitionStressTests {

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
        #expect(renderService.capturedSnapshotClientSurfaceIDs == [9])
        #expect(renderService.releasedSnapshotHandles == [1_009])
        #expect(renderService.liveSnapshotCount == 0)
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
        #expect(snapshotCreates.map(\.handle) == [1_009])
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
        #expect(renderService.liveSnapshotCount == 1)
        feeder.sessionLocked()
        #expect(renderService.releasedSnapshotHandles == [1_012])
        #expect(renderService.liveSnapshotCount == 0)
    }

    /// A departing window's snapshot belongs to its transition: releasing the
    /// feeder mid-departure releases the capture through the render service,
    /// and then the service itself goes with the last owner of the graph.
    @MainActor
    @Test func releasingTheFeederReleasesDepartingSnapshots() throws {
        var graph: WaylandTestGraph? = WaylandTestGraph()
        let sink = HeldCommitSink()
        let author = WindowSceneAuthor(commitSinkFactory: { sink })
        var renderService: RenderServiceSpy? = RenderServiceSpy()
        weak let releasedService = renderService
        var released: [UInt64] = []
        renderService?.onSnapshotRelease = { released.append($0) }
        graph?.server.renderService = renderService
        renderService = nil
        var feeder: SceneFeeder? = SceneFeeder(author: author, model: graph!.model)

        let window = Self.mappedWindow(graph: graph!, feeder: feeder!, id: 9004, surfaceID: 80)
        #expect(feeder?.windowClosed(window, clientSurfaceID: 13) == true)
        // Only the feeder keeps the graph, and with it the service.
        graph = nil
        #expect(releasedService != nil)
        #expect(released.isEmpty)

        feeder = nil
        #expect(released == [1_013])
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
        window.committedBufferSize = RenderSize(w: 640, h: 480)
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
