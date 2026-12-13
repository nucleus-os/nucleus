import NucleusRenderHost
import NucleusRenderModel
import NucleusUITestSupport
import Testing

@testable import NucleusLayers
@testable import NucleusUI

/// Applies every commit to a real render-model tree, so the tests read what the
/// renderer would composite.
@MainActor
private final class ApplyingCommitSink: CommitSink {
    var resourceHostHandle: UInt64 { 0 }
    let runtimeHost = LayerRuntimeHost.inMemory()
    private(set) var transactions: [LayerTransactionBatch] = []
    private(set) var tree = LayerTree()

    func commit(_ transaction: LayerTransactionBatch) throws(LayerError) {
        let lowered = RenderTransactionLowering.lower(transaction)
        switch TransactionApplier.apply(lowered, to: &tree) {
        case .success:
            transactions.append(transaction)
        case .failure(let error):
            throw .backendFailure(detail: "render-model rejection: \(error)")
        }
    }
}

/// Surfaces a host would composite, recorded rather than rendered.
@MainActor
private final class RecordingExternalImages: ExternalImageService {
    private var nextSurfaceID: UInt64 = 7
    private(set) var made: [UInt64] = []
    private(set) var released: [UInt64] = []

    func makeSurface() -> UInt64 {
        defer { nextSurfaceID += 1 }
        made.append(nextSurfaceID)
        return nextSurfaceID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        released.append(surfaceID)
    }
}

/// `ExternalImageView` publication: a client surface as layer content, a new
/// frame as a content republication, and the surface's return on detach.
@MainActor
@Suite(.uiContext) struct ExternalImageViewTests {
    private struct Fixture {
        let sink: ApplyingCommitSink
        let images: RecordingExternalImages
        let publisher: ViewLayerPublisher
        let root: View
        let view: ExternalImageView
    }

    private func makeFixture(id: UInt32) throws -> Fixture {
        let sink = ApplyingCommitSink()
        let images = RecordingExternalImages()
        let context = try Context(id: NucleusLayers.ContextID(rawValue: id), commitSink: sink)
        let services = UIHostServices(
            textSystem: TextSystem(),
            pasteboard: Pasteboard(adapter: InMemoryPasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly,
            requiresTextBackend: false,
            externalImages: images,
            diagnosticSink: { _ in })
        let uiContext = UIContext(services: services, runtimeHost: context.runtimeHost)
        let (root, view) = Application.withContexts(uiContext: uiContext, visualContext: context) {
            let root = View()
            root.frame = Rect(x: 0, y: 0, width: 100, height: 100)
            let view = ExternalImageView()
            view.frame = Rect(x: 10, y: 20, width: 40, height: 30)
            root.addSubview(view)
            return (root, view)
        }
        return Fixture(
            sink: sink, images: images, publisher: ViewLayerPublisher(context: context),
            root: root, view: view)
    }

    /// What a backend's present does once its frame is imported.
    private func deliverFrame(to view: ExternalImageView) throws {
        _ = try view.surfaceForPresentation()
        view.frameDidArrive()
    }

    private func layerID(of view: View, in fixture: Fixture) -> UInt64? {
        fixture.publisher.visualLayer(for: view)?.id.rawValue
    }

    @Test func aViewWithoutAFrameAllocatesNoSurface() throws {
        let fixture = try makeFixture(id: 9_101)
        _ = try fixture.publisher.publish(roots: [fixture.root])
        #expect(fixture.images.made.isEmpty)
        let layer = try #require(layerID(of: fixture.view, in: fixture))
        #expect(fixture.sink.tree.get(layer)?.model.content == NucleusRenderModel.LayerContent.none)
    }

    @Test func aFramePublishesTheSurfaceAsTheLayersContent() throws {
        let fixture = try makeFixture(id: 9_102)
        _ = try fixture.publisher.publish(roots: [fixture.root])
        try deliverFrame(to: fixture.view)
        _ = try fixture.publisher.publish(roots: [fixture.root])

        #expect(fixture.images.made == [7])
        let layer = try #require(layerID(of: fixture.view, in: fixture))
        #expect(
            fixture.sink.tree.get(layer)?.model.content
                == .external(NucleusRenderModel.ClientSurfaceID(raw: 7)))
    }

    @Test func everyFrameRepublishesTheContentAndReusesTheSurface() throws {
        let fixture = try makeFixture(id: 9_103)
        try deliverFrame(to: fixture.view)
        _ = try fixture.publisher.publish(roots: [fixture.root])
        let layer = try #require(layerID(of: fixture.view, in: fixture))
        let before = fixture.sink.transactions.count

        try deliverFrame(to: fixture.view)
        _ = try fixture.publisher.publish(roots: [fixture.root])

        #expect(fixture.images.made == [7], "one surface carries every frame")
        let transaction = try #require(fixture.sink.transactions.last)
        #expect(fixture.sink.transactions.count == before + 1)
        #expect(
            transaction.propertyUpdates.contains {
                $0.layer.rawValue == layer && $0.properties.content != nil
            }, "a new frame republishes the content, which damages the layer")
    }

    @Test func anUnchangedViewPublishesNothing() throws {
        let fixture = try makeFixture(id: 9_104)
        try deliverFrame(to: fixture.view)
        _ = try fixture.publisher.publish(roots: [fixture.root])
        let before = fixture.sink.transactions.count
        _ = try fixture.publisher.publish(roots: [fixture.root])
        #expect(fixture.sink.transactions.count == before)
    }

    @Test func leavingTheHierarchyReturnsTheSurface() throws {
        let fixture = try makeFixture(id: 9_105)
        try deliverFrame(to: fixture.view)
        _ = try fixture.publisher.publish(roots: [fixture.root])

        fixture.view.removeFromSuperview()
        #expect(fixture.images.released == [7])

        // A frame after re-attachment allocates a fresh surface.
        fixture.root.addSubview(fixture.view)
        try deliverFrame(to: fixture.view)
        #expect(fixture.images.made == [7, 8])
    }

    @Test func withoutAHostServicePresentationIsUnavailable() throws {
        let view = ExternalImageView()
        #expect(throws: ExternalImageError.unavailable) {
            _ = try view.surfaceForPresentation()
        }
    }

    @Test func aViewOutsideAWindowHasNoPixelSize() {
        let view = ExternalImageView()
        view.frame = Rect(x: 0, y: 0, width: 40, height: 30)
        #expect(view.pixelSize == nil)
        #expect(throws: ExternalImageError.noPixels) {
            try view.validatePixelSize(.init(width: 40, height: 30))
        }
    }
}
