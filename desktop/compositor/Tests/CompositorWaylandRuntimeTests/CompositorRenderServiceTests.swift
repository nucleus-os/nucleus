import BitmeadowRendering
internal import DmaBufLayout
import BitmeadowGraphics
import Glibc
import CompositorServer
import FrameExecution
import RenderModel
import Testing

@testable import CompositorWaylandRuntime
@testable import WaylandServer

/// Staging the spy hands the display: a file the copier writes and the spy
/// reads back.
final class SpyStaging: ClientStaging {
    let descriptor: Int32
    let byteCount: Int

    init?(byteCount: Int) {
        let fd = unsafe memfd_create("spy-staging", UInt32(MFD_CLOEXEC))
        guard fd >= 0, ftruncate(fd, off_t(byteCount)) == 0 else {
            if fd >= 0 { close(fd) }
            return nil
        }
        descriptor = fd
        self.byteCount = byteCount
    }

    deinit { close(descriptor) }

    func write(_ bytes: [UInt8]) {
        _ = bytes.withUnsafeBytes { unsafe pwrite(descriptor, $0.baseAddress, $0.count, 0) }
    }

    func bytes(_ count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        _ = out.withUnsafeMutableBytes { unsafe pread(descriptor, $0.baseAddress, count, 0) }
        return out
    }
}

/// Publishes a scene of its own for window copies, as the desktop does. The
/// server holds it weakly.
@MainActor
final class TestScenePublisher: CurrentScenePublisher {
    let store = RetainedTreeStore(resourceHost: SwiftResourceHost())
    var hasRoom = true
    var lockGeneration: UInt64 = 0

    func publishCurrentScene() -> ScenePublication? { hasRoom ? store.publishScene() : nil }
    func currentLockGeneration() -> UInt64 { lockGeneration }
}

@MainActor
final class RenderServiceSpy: CompositorRenderService {
    /// The last upload's rows as they were when it arrived.
    var shmPixels: [UInt8]?
    var heldShm: ClientUpload?
    /// One DMA-BUF import, until the test ends it.
    struct DmabufImport {
        let request: RenderDmabufImport
        let refused: @MainActor () -> Void
        let retired: @MainActor () -> Void
    }
    /// The imports the renderer holds, oldest first.
    var dmabufImports: [DmabufImport] = []
    var releasedClientSurfaceIDs: [UInt32] = []
    /// The requests the renderer has, in the order made. A test gives their
    /// answers, as the renderer never answers from the call that asks.
    var dmabufProbes: [(buffer: RenderDmabuf, answer: @MainActor (Bool) -> Void)] = []
    var frameCopies:
        [(
            id: UInt64, request: RenderFrameCopy,
            completion: @MainActor (RenderFrameCopyOutcome) -> Void
        )] = []
    var cancelledFrameCopies: [UInt64] = []
    var surfaceReads:
        [(
            id: UInt64, clientSurfaceID: UInt32,
            completion: @MainActor (RenderPixelCapture?) -> Void
        )] = []
    var cancelledSurfaceReads: [UInt64] = []
    var snapshotRequests:
        [(snapshot: SnapshotHandle, clientSurfaceID: UInt32, failed: @MainActor () -> Void)] = []

    /// What the device of a server the spy renders for can do.
    static let deviceFacts = RenderDeviceFacts(
        mainDevice: 9,
        sampledFormats: [
            RenderDmabufFormat(format: 0x3432_5258, modifier: 11),
            RenderDmabufFormat(format: 0x3432_5241, modifier: 12),
            RenderDmabufFormat(format: 0x3231_564E, modifier: 0),
        ],
        prepareColorSpace: { $0.preparedForRendering() })

    /// The staging clients wait for, in the order asked. A test grants it.
    var stagingRequests: [(byteCount: Int, answer: @MainActor ((any ClientStaging)?) -> Void)] = []

    func requestClientStaging(
        byteCount: Int, answer: @escaping @MainActor ((any ClientStaging)?) -> Void
    ) {
        stagingRequests.append((byteCount, answer))
    }

    /// Grant every request that waits.
    func grantStaging() {
        let requests = stagingRequests
        stagingRequests = []
        for request in requests { request.answer(SpyStaging(byteCount: request.byteCount)) }
    }

    /// The staging the display is done with, in the order handed back. A test
    /// frees it.
    var stagingReleases: [(free: @Sendable () -> Void, freed: @MainActor () -> Void)] = []

    func releaseClientStaging(
        _ free: @escaping @Sendable () -> Void, freed: @escaping @MainActor () -> Void
    ) {
        stagingReleases.append((free, freed))
    }

    /// Free all staging handed back.
    func freeStaging() {
        while !stagingReleases.isEmpty {
            let release = stagingReleases.removeFirst()
            release.free()
            release.freed()
        }
    }

    /// Supply the staging as the desktop's display does.
    func supplyStorage(to scheduler: WaylandScheduler) {
        scheduler.shmStorage = WaylandShmStorageSupplier(
            request: { [self] byteCount, answer in
                requestClientStaging(byteCount: byteCount) {
                    answer($0.map(RendererShmStorage.init))
                }
            },
            release: { [self] free, freed in releaseClientStaging(free, freed: freed) })
    }

    func importShm(_: UInt32, upload: ClientUpload, content _: UInt64) {
        heldShm = upload
        shmPixels = (upload.staging as? SpyStaging)?.bytes(upload.stride * Int(upload.height))
    }

    /// The uploads replayed to a GPU that joined, in the order asked.
    var replays: [(id: UInt32, content: UInt64, rows: [Range<Int>]?, place: Int)] = []

    func replayShm(_ id: UInt32, upload: ClientUpload, content: UInt64, on place: Int) {
        replays.append((id, content, upload.rows, place))
    }

    func importDmabuf(
        _ request: RenderDmabufImport, refused: @escaping @MainActor () -> Void,
        retired: @escaping @MainActor () -> Void
    ) {
        dmabufImports.append(DmabufImport(request: request, refused: refused, retired: retired))
    }

    /// The last reader of the oldest import finishes.
    func retireDmabuf() { dmabufImports.removeFirst().retired() }

    /// The renderer could not show the oldest import.
    func refuseDmabuf() {
        let refused = dmabufImports.removeFirst()
        refused.retired()
        refused.refused()
    }

    func releaseClientSurface(_ id: UInt32) { releasedClientSurfaceIDs.append(id) }

    /// Each surface's colors, as the router last set it.
    var surfaceColors: [UInt32: SurfaceColor?] = [:]

    func setSurfaceColor(_ id: UInt32, _ color: SurfaceColor?) {
        surfaceColors[id] = .some(color)
    }

    /// The encodings declared without a new buffer, in order.
    var surfaceEncodings: [(id: UInt32, encoding: YCbCrEncoding)] = []

    func setSurfaceEncoding(_ id: UInt32, _ encoding: YCbCrEncoding) {
        surfaceEncodings.append((id, encoding))
    }

    func probeDmabuf(_ buffer: RenderDmabuf, answer: @escaping @MainActor (Bool) -> Void) {
        dmabufProbes.append((buffer, answer))
    }

    var releasedDmabufs: [UInt64] = []
    func releaseDmabuf(_ buffer: RenderDmabuf) {
        releasedDmabufs.append(buffer.traceID)
    }

    var releasedFrameCopies: [(id: UInt64, cursor: OutputCursor?)] = []
    var layerCopies:
        [(
            id: UInt64, request: RenderLayerCopy, publication: ScenePublication,
            completion: @MainActor (RenderFrameCopyOutcome) -> Void
        )] = []

    func requestLayerCopy(
        _ id: UInt64, _ request: RenderLayerCopy, of publication: ScenePublication,
        completion: @escaping @MainActor (RenderFrameCopyOutcome) -> Void
    ) {
        layerCopies.append((id, request, publication, completion))
    }

    func requestFrameCopy(
        _ id: UInt64, _ request: RenderFrameCopy,
        completion: @escaping @MainActor (RenderFrameCopyOutcome) -> Void
    ) {
        frameCopies.append((id, request, completion))
    }

    func cancelFrameCopy(_ id: UInt64) { cancelledFrameCopies.append(id) }

    func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) {
        releasedFrameCopies.append((id, cursor))
    }

    func beginReadSurface(
        _ id: UInt64, clientSurfaceID: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) {
        surfaceReads.append((id, clientSurfaceID, completion))
    }

    func cancelReadSurface(_ id: UInt64) { cancelledSurfaceReads.append(id) }

    func captureSurfaceSnapshot(
        _ snapshot: SnapshotHandle, of clientSurfaceID: UInt32, shownOn outputs: Set<UInt64>,
        failed: @escaping @MainActor () -> Void
    ) {
        snapshotRequests.append((snapshot, clientSurfaceID, failed))
    }

    /// The place of the GPU that draws each output; the first draws the rest.
    var drawingPlaces: [UInt64: Int] = [:]

    /// The images carried to GPUs that hold nothing of a buffer, in the
    /// order asked, and the GPUs that heard of it.
    var carries: [(id: UInt32, content: UInt64, sources: Set<Int>, places: Set<Int>)] = []

    func carryDmabuf(
        _ id: UInt32, layout: RenderDmabufFormat, content: UInt64, from sources: Set<Int>,
        to places: Set<Int>
    ) {
        carries.append((id, content, sources, places))
    }

    func renderDevice(drawing outputID: UInt64) -> Int? { drawingPlaces[outputID] ?? 0 }
}

/// An image whose rows do not start on a pixel is copied packed, so the
/// render service reads it from the one staging it granted.
@MainActor
@Test func renderServiceReceivesOffPixelRowsPacked() throws {
    let scheduler = try #require(WaylandScheduler())
    let workers = try #require(scheduler.shmWorkers())
    let display = WaylandAccounts()
    let client = WaylandAccounts(parent: display)
    let fd = unsafe memfd_create("render-snapshot", UInt32(MFD_CLOEXEC))
    try #require(fd >= 0)
    let pool = try ShmPool(accounts: client, descriptor: WaylandOwnedFileDescriptor(fd), size: 12)
    try #require(ftruncate(fd, 12) == 0)
    let buffer = try ShmBuffer(pool: pool, format: 0, offset: 0, width: 1, height: 2, stride: 6)
    try pool.file.capture(buffer.layout, pixels: Array(1...12))
    let spy = RenderServiceSpy()
    spy.supplyStorage(to: scheduler)
    let ticket = buffer.snapshot(on: workers) { result in
        guard case .success(let snapshot) = result,
            let upload = snapshot.renderUpload(since: nil, receipt: ClientUploadReceipt())
        else {
            Issue.record("snapshot import failed")
            return
        }
        spy.importShm(1, upload: upload, content: 1)
    }
    try #require(ticket != nil)
    #expect(spy.stagingRequests.map(\.byteCount) == [8])
    spy.grantStaging()
    let deadline = ContinuousClock.now + .seconds(3)
    while spy.heldShm == nil && ContinuousClock.now < deadline { try scheduler.dispatch() }
    workers.cancelAll(client)
    #expect(spy.stagingRequests.isEmpty)
    #expect(spy.heldShm?.stride == 4)
    #expect(spy.heldShm?.opaque == false)
    #expect(spy.heldShm?.rows == nil)
    #expect(spy.shmPixels == [1, 2, 3, 4, 7, 8, 9, 10])
    // The upload keeps its staging charged until the transfer lets go of it
    // and the memory is freed.
    #expect(display.used[.snapshots] == 8)
    spy.heldShm = nil
    scheduler.releaseRetiredStorage(nextFrameIn: nil)
    #expect(spy.stagingReleases.count == 1)
    #expect(display.used[.snapshots] == 8)
    spy.freeStaging()
    #expect(display.used[.snapshots] == 0)
}

@MainActor
@Test func renderServiceRetainsSnapshotCreditAcrossDisconnect() throws {
    let scheduler = try #require(WaylandScheduler())
    let workers = try #require(scheduler.shmWorkers())
    let display = WaylandAccounts()
    let client = WaylandAccounts(parent: display)
    let fd = unsafe memfd_create("render-snapshot", UInt32(MFD_CLOEXEC))
    try #require(fd >= 0)
    let pool = try ShmPool(accounts: client, descriptor: WaylandOwnedFileDescriptor(fd), size: 16)
    try #require(ftruncate(fd, 16) == 0)
    let buffer = try ShmBuffer(pool: pool, format: 1, offset: 0, width: 1, height: 2, stride: 8)
    try pool.file.capture(buffer.layout, pixels: Array(1...16))
    let spy = RenderServiceSpy()
    // The copier writes the image into the render service's staging.
    spy.supplyStorage(to: scheduler)
    let ticket = buffer.snapshot(on: workers) { result in
        guard case .success(let snapshot) = result,
            let upload = snapshot.renderUpload(since: nil, receipt: ClientUploadReceipt())
        else {
            Issue.record("snapshot import failed")
            return
        }
        spy.importShm(1, upload: upload, content: 1)
    }
    try #require(ticket != nil)
    spy.grantStaging()
    let deadline = ContinuousClock.now + .seconds(3)
    while spy.heldShm == nil && ContinuousClock.now < deadline { try scheduler.dispatch() }
    workers.cancelAll(client)
    // The upload's lease keeps the snapshot and its charge.
    #expect(display.used[.snapshots] == 16)
    #expect(spy.heldShm?.opaque == true)
    #expect(spy.heldShm?.stride == 8)
    #expect(spy.heldShm?.rows == nil)
    #expect(
        spy.shmPixels == [1, 2, 3, 4, 0, 0, 0, 0, 9, 10, 11, 12, 0, 0, 0, 0])
    spy.heldShm = nil
    #expect(display.used[.snapshots] == 16)
    workers.snapshots.stop()
    #expect(display.used[.snapshots] == 0)
}

/// Clients are answered from the render device's facts and told of nothing
/// before there is one.
@MainActor
@Test func clientsAreAnsweredFromTheDevicesFacts() {
    let graph = WaylandTestGraph()
    let server = graph.server
    let shown = testOutput(id: 4, pixelWidth: 800, pixelHeight: 600, name: "SHOWN")
    server.layout.addDisplay(shown)

    let driver = RouterRenderDriver(
        server: server, frameCopies: FrameCopyScheduler(server: server))
    #expect(driver.dmabufSupportedFormats().isEmpty)
    #expect(!driver.takesGammaRamp(WlOutput(state: shown)))

    // A second GPU samples one layout of the primary GPU's and one of its own.
    let second = RenderDeviceFacts(
        mainDevice: 10,
        sampledFormats: [
            RenderDmabufFormat(format: 0x3432_5241, modifier: 12),
            RenderDmabufFormat(format: 0x3432_5258, modifier: 0),
        ],
        prepareColorSpace: { $0.preparedForRendering() })
    server.renderDevices = [0: RenderServiceSpy.deviceFacts, 1: second]

    // New clients allocate for the GPU of the primary output, and a buffer
    // may take a layout either GPU samples.
    let primary = [
        DmabufFormat(format: 0x3432_5258, modifier: 11),
        DmabufFormat(format: 0x3432_5241, modifier: 12),
        DmabufFormat(format: 0x3231_564E, modifier: 0),
    ]
    #expect(
        driver.dmabufReaders(surfaceObjectID: nil, current: [])
            == [DmabufTranche(device: 9, formats: primary)])
    let other = DmabufFormat(format: 0x3432_5258, modifier: 0)
    #expect(driver.dmabufSupportedFormats() == primary + [other])
    #expect(driver.takesGammaRamp(WlOutput(state: shown)))
    let gone = testOutput(id: 5, pixelWidth: 800, pixelHeight: 600, name: "GONE")
    #expect(!driver.takesGammaRamp(WlOutput(state: gone)))
}

@MainActor
@Test func theServerOwnsItsRenderService() {
    var server: BitmeadowCompositorServer? = BitmeadowCompositorServer()
    #expect(server?.renderService == nil)

    weak var releasedService: RenderServiceSpy?
    do {
        let service = RenderServiceSpy()
        releasedService = service
        server?.renderService = service
    }
    // Every buffer and snapshot release reaches it while the server lives,
    // whoever else let go.
    #expect(releasedService != nil)
    #expect(server?.renderService === releasedService)

    server = nil
    #expect(releasedService == nil)
}
