import NucleusDmaBuf
import NucleusUITestSupport
import Testing

@testable import NucleusLayers
@testable import NucleusUI

private let argb8888: UInt32 = 0x3432_5241
private let linear = DmaBufFormat(fourcc: argb8888, modifier: 0)

/// A DMA-BUF host that records what it would import, and holds release
/// handlers the way a renderer-backed host does.
@MainActor
private final class RecordingDmaBufImages: DmaBufExternalImageService {
    let dmaBufTarget = DmaBufTarget(renderDevice: 0xE280, formats: [linear])
    var accepts = true
    private var nextSurfaceID: UInt64 = 7
    private(set) var presented: [(surfaceID: UInt64, width: Int, height: Int)] = []
    var releases = DmaBufReleaseQueue()

    func makeSurface() -> UInt64 {
        defer { nextSurfaceID += 1 }
        return nextSurfaceID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        releases.didReleaseSurface(surfaceID)
    }

    func present(_ frame: DmaBufImageFrame, on surfaceID: UInt64) -> Bool {
        guard accepts else { return false }
        presented.append((surfaceID, frame.width, frame.height))
        releases.didPresent(on: surfaceID, onRelease: frame.onRelease)
        return true
    }
}

/// A host that composites external images but not DMA-BUFs.
@MainActor
private final class OtherBackendImages: ExternalImageService {
    func makeSurface() -> UInt64 { 1 }
    func releaseSurface(_ surfaceID: UInt64) {}
}

/// Records which frames were released, in order.
@MainActor
private final class ReleaseLog {
    private(set) var released: [String] = []
    func handler(_ name: String) -> @MainActor () -> Void {
        { [self] in released.append(name) }
    }
}

/// The DMA-BUF frame path of `ExternalImageView`: validation before anything
/// is imported, and release handlers run once per frame in retirement order.
@MainActor
@Suite(.uiContext) struct DmaBufImageFrameTests {
    /// A 40×30 view in a window at backing scale 2, so frames are 80×60.
    private func makeView(
        service: any ExternalImageService
    ) throws -> (view: ExternalImageView, window: Window) {
        let sink = InMemoryCommitSink()
        let context = try Context(id: ContextID(rawValue: 9_201), commitSink: sink)
        let services = UIHostServices(
            textSystem: TextSystem(),
            pasteboard: Pasteboard(adapter: InMemoryPasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly,
            requiresTextBackend: false,
            externalImages: service,
            diagnosticSink: { _ in })
        let uiContext = UIContext(services: services, runtimeHost: context.runtimeHost)
        return Application.withContexts(uiContext: uiContext, visualContext: context) {
            let view = ExternalImageView()
            view.frame = Rect(x: 0, y: 0, width: 40, height: 30)
            let root = View()
            root.frame = Rect(x: 0, y: 0, width: 100, height: 100)
            root.addSubview(view)
            let window = Window(title: "External")
            window.setContentView(root)
            window.orderFront()
            window.setSurfaceAssociation(
                WindowSurfaceAssociation(
                    surfaceID: PresentationSurfaceID(rawValue: 1),
                    transform: WindowSurfaceTransform(
                        windowOriginInSurface: Point(x: 0, y: 0),
                        surfaceOriginInOutput: Point(x: 0, y: 0),
                        backingScaleFactor: BackingScaleFactor(Double(2)))))
            return (view, window)
        }
    }

    private func frame(
        width: Int = 80, height: Int = 60, format: DmaBufFormat = linear,
        onRelease: @escaping @MainActor () -> Void = {}
    ) -> DmaBufImageFrame {
        DmaBufImageFrame(
            width: width, height: height, format: format,
            planes: [DmaBufImagePlane(fileDescriptor: 40, offset: 0, rowPitch: 320)],
            acquireFence: 41, onRelease: onRelease)
    }

    @Test func aFrameAtThePixelSizeImportsIntoTheViewsSurface() throws {
        let images = RecordingDmaBufImages()
        let (view, window) = try makeView(service: images)
        defer { withExtendedLifetime(window) {} }
        #expect(view.dmaBufTarget == images.dmaBufTarget)
        #expect(view.pixelSize == ExternalImageView.PixelSize(width: 80, height: 60))

        try view.present(frame())

        #expect(images.presented.map(\.surfaceID) == [7])
        #expect(view.externalLayerFrame?.surfaceID == 7)
    }

    @Test func aFrameOfAnotherSizeIsRefusedBeforeImport() throws {
        let images = RecordingDmaBufImages()
        let (view, window) = try makeView(service: images)
        defer { withExtendedLifetime(window) {} }
        #expect(
            throws: ExternalImageError.sizeMismatch(
                expected: .init(width: 80, height: 60), actual: .init(width: 40, height: 30))
        ) {
            try view.present(frame(width: 40, height: 30))
        }
        #expect(images.presented.isEmpty)
        #expect(view.externalLayerFrame == nil)
    }

    @Test func aFormatTheRendererCannotSampleIsRejected() throws {
        let images = RecordingDmaBufImages()
        let (view, window) = try makeView(service: images)
        defer { withExtendedLifetime(window) {} }
        #expect(throws: ExternalImageError.rejected) {
            try view.present(frame(format: DmaBufFormat(fourcc: argb8888, modifier: 1)))
        }
        #expect(images.presented.isEmpty)
    }

    @Test func aFrameTheHostCannotImportIsRejectedAndNeverReleased() throws {
        let images = RecordingDmaBufImages()
        images.accepts = false
        let log = ReleaseLog()
        let (view, window) = try makeView(service: images)
        defer { withExtendedLifetime(window) {} }
        #expect(throws: ExternalImageError.rejected) {
            try view.present(frame(onRelease: log.handler("refused")))
        }
        #expect(view.externalLayerFrame == nil)
        #expect(images.releases.drain().isEmpty)
        #expect(log.released.isEmpty)
    }

    @Test func aHostWithoutDmaBufImportIsUnavailable() throws {
        let (view, window) = try makeView(service: OtherBackendImages())
        defer { withExtendedLifetime(window) {} }
        #expect(view.dmaBufTarget == nil)
        #expect(throws: ExternalImageError.unavailable) {
            try view.present(frame())
        }
    }

    @Test func retiredFramesReleaseInOrderAndTheCurrentOneOnlyWithItsSurface() {
        let log = ReleaseLog()
        var queue = DmaBufReleaseQueue()
        queue.didPresent(on: 7, onRelease: log.handler("a1"))
        #expect(!queue.awaitingRelease, "a first frame retires nothing")
        queue.didPresent(on: 7, onRelease: log.handler("a2"))
        queue.didPresent(on: 8, onRelease: log.handler("b1"))
        queue.didPresent(on: 7, onRelease: log.handler("a3"))
        #expect(queue.retiredCount == 2)

        queue.retirementCompleted(for: 7)?()
        queue.retirementCompleted(for: 7)?()
        #expect(log.released == ["a1", "a2"])
        #expect(queue.retirementCompleted(for: 7) == nil, "a live surface keeps its frame")
        #expect(queue.retirementCompleted(for: 8) == nil)
        #expect(!queue.awaitingRelease)

        queue.didReleaseSurface(7)
        #expect(queue.awaitingRelease)
        queue.retirementCompleted(for: 7)?()
        #expect(log.released == ["a1", "a2", "a3"])
        #expect(!queue.awaitingRelease)

        for handler in queue.drain() { handler() }
        #expect(log.released == ["a1", "a2", "a3", "b1"])
        #expect(queue.drain().isEmpty)
    }

    @Test func returningASurfaceWithoutAFrameRetiresNothing() {
        var queue = DmaBufReleaseQueue()
        queue.didReleaseSurface(9)
        #expect(!queue.awaitingRelease)
        #expect(queue.retirementCompleted(for: 9) == nil)
    }
}
