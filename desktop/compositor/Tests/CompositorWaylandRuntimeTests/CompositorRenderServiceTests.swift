import NucleusRendering
internal import DmaBufLayout
import NucleusGraphics
import Glibc
import CompositorServer
import RenderModel
import Renderer
import Testing

@testable import CompositorWaylandRuntime
@testable import WaylandServer

@MainActor
final class SpyTimeline: RenderSyncobjTimeline {
    private(set) var signaled: [UInt64] = []
    func signal(point: UInt64) { signaled.append(point) }
}

/// Staging the spy hands the display: a file the copier writes and the spy
/// reads back.
@MainActor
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

    func publishCurrentScene() -> ScenePublication? { hasRoom ? store.publishScene() : nil }
}

@MainActor
final class RenderServiceSpy: CompositorRenderService {
    struct ShmSnapshot: Equatable {
        var previousClientSurfaceID: UInt32
        var width: UInt32
        var height: UInt32
        var drmFormat: UInt32
        var stride: UInt32
        var pixels: [UInt8]
    }

    var shmSnapshot: ShmSnapshot?
    var heldShm: ClientUpload?
    var dmabufImport: RenderDmabufImport?
    var dmabufProbe: RenderDmabufProbe?
    var gammaRamp: RenderGammaRamp?
    var clearedOutputID: UInt64?
    var forcedOutputIDs: [UInt64] = []
    var importedTimelineDescriptors: [Int32] = []
    var frameCopies:
        [(request: RenderFrameCopy, onEvent: @MainActor (RenderFrameCopyEvent) -> Void)] =
            []
    var cancelledFrameCopies: [UInt64] = []
    var releasedSnapshotHandles: [UInt64] = []
    /// Observes each release, for a test that outlives the spy's own state.
    var onSnapshotRelease: (@MainActor (UInt64) -> Void)?
    var capturedSnapshotClientSurfaceIDs: [UInt32] = []

    var presentationClockID: UInt32 = 7
    var dmabufMainDevice: UInt64 = 9
    var liveSnapshotCount: Int = 0

    func makeClientStaging(byteCount: Int) -> (any ClientStaging)? {
        SpyStaging(byteCount: byteCount)
    }

    func importShm(previousClientSurfaceID: UInt32, upload: ClientUpload, content: UInt64)
        -> UInt32
    {
        heldShm = upload
        shmSnapshot = ShmSnapshot(
            previousClientSurfaceID: previousClientSurfaceID,
            width: UInt32(upload.width),
            height: UInt32(upload.height),
            drmFormat: upload.opaque ? DrmFourcc.xrgb8888 : DrmFourcc.argb8888,
            stride: UInt32(upload.stride),
            pixels: (upload.staging as? SpyStaging)?
                .bytes(upload.stride * Int(upload.height)) ?? [])
        return 41
    }

    func importDmabuf(_ request: RenderDmabufImport, retired: @escaping @MainActor () -> Void)
        -> UInt32
    {
        dmabufImport = request
        retired()
        return 42
    }

    func releaseClientSurface(_: UInt32) {}

    /// Each surface's color space, as the router last set it.
    var surfaceColorSpaces: [UInt32: SurfaceColorSpace?] = [:]

    var prepareColorSpace: @Sendable (SurfaceColorSpace) -> SurfaceColorSpace? {
        { $0.preparedForRendering() }
    }

    func setSurfaceColorSpace(_ id: UInt32, _ space: SurfaceColorSpace?) -> Bool {
        surfaceColorSpaces[id] = .some(space)
        return space?.isConvertible ?? true
    }

    var scanoutTranches: [UInt64: RenderDmabufScanoutTranche] = [:]

    func dmabufScanoutTranche(outputID: UInt64) -> RenderDmabufScanoutTranche? {
        scanoutTranches[outputID]
    }

    func dmabufFormats() -> [RenderDmabufFormat] {
        [
            RenderDmabufFormat(format: 0x3432_5258, modifier: 11),
            RenderDmabufFormat(format: 0x3432_5241, modifier: 12),
        ]
    }

    func probeDmabuf(_ request: RenderDmabufProbe) -> Bool {
        dmabufProbe = request
        return true
    }

    func gammaRampSize(outputID _: UInt64) -> UInt32 { 256 }

    func applyGamma(_ ramp: RenderGammaRamp) -> Bool {
        gammaRamp = ramp
        return true
    }

    func clearGamma(outputID: UInt64) {
        clearedOutputID = outputID
    }

    func setNightLight(kelvin: Double?) -> Bool { false }

    func forcePresent(outputID: UInt64) {
        forcedOutputIDs.append(outputID)
    }

    func importSyncobjTimeline(fd: Int32) -> (any RenderSyncobjTimeline)? {
        importedTimelineDescriptors.append(fd)
        return SpyTimeline()
    }

    /// What a buffer's readiness waits on: a duplicate of it is handed out
    /// for every DMA-BUF commit; nil reports nothing to wait for.
    var dmabufReadiness: Int32?
    /// The deadline each readiness asked its fences to signal by.
    var readinessDeadlines: [UInt64] = []
    func readinessDescriptor(acquire: RenderSyncPoint, deadlineNs: UInt64) -> Int32? {
        readinessDeadlines.append(deadlineNs)
        return nil
    }
    func readinessDescriptor(dmabufPlane planeFD: Int32, deadlineNs: UInt64) -> Int32? {
        readinessDeadlines.append(deadlineNs)
        return dmabufReadiness.map { dup($0) }
    }

    var releasedFrameCopies: [(id: UInt64, cursor: OutputCursor?)] = []
    var layerCopies:
        [(
            request: RenderLayerCopy, publication: ScenePublication,
            onEvent: @MainActor (RenderFrameCopyEvent) -> Void
        )] = []

    func requestLayerCopy(
        _ request: RenderLayerCopy, of publication: ScenePublication,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> UInt64? {
        layerCopies.append((request, publication, onEvent))
        return 1_000 + UInt64(layerCopies.count)
    }

    func requestFrameCopy(
        _ request: RenderFrameCopy,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> UInt64? {
        frameCopies.append((request, onEvent))
        return UInt64(frameCopies.count)
    }

    func cancelFrameCopy(_ id: UInt64) { cancelledFrameCopies.append(id) }

    func releaseWaitingFrameCopy(_ id: UInt64, cursor: OutputCursor?) -> Bool {
        releasedFrameCopies.append((id, cursor))
        return true
    }

    func beginReadSurface(
        clientSurfaceID _: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64? {
        completion(
            RenderPixelCapture(
                pixels: [5, 6, 7, 8], width: 1, height: 1))
        return 2
    }

    var gpuWorkPollDelay: UInt64? { nil }
    var captureWorkStalled: Bool { false }
    func pollGpuWork() {}
    func cancelCapture(_: UInt64) {}

    func captureSurfaceSnapshot(
        clientSurfaceID: UInt32
    ) -> CapturedSurfaceSnapshot? {
        guard clientSurfaceID != 0 else { return nil }
        capturedSnapshotClientSurfaceIDs.append(clientSurfaceID)
        liveSnapshotCount += 1
        return CapturedSurfaceSnapshot(
            handle: UInt64(clientSurfaceID) + 1_000,
            width: 10,
            height: 20,
            release: { [self] in releaseSnapshot($0) })
    }

    func releaseSnapshot(_ handle: UInt64) {
        releasedSnapshotHandles.append(handle)
        onSnapshotRelease?(handle)
        liveSnapshotCount -= 1
    }
}

/// An image whose rows do not start on a pixel reaches the render service
/// packed, in staging of its own, and the snapshot is released at once.
@MainActor
@Test func renderServiceReceivesOffPixelRowsPacked() async throws {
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
    scheduler.shmStorage = { spy.makeClientStaging(byteCount: $0).map(RendererShmStorage.init) }
    let ticket = buffer.snapshot(on: workers) { result in
        guard case .success(let snapshot) = result,
            let upload = snapshot.renderUpload(
                since: nil, receipt: ClientUploadReceipt(),
                makeStaging: { spy.makeClientStaging(byteCount: $0) })
        else {
            Issue.record("snapshot import failed")
            return
        }
        _ = spy.importShm(previousClientSurfaceID: 0, upload: upload, content: 1)
    }
    try #require(ticket != nil)
    let deadline = ContinuousClock.now + .seconds(3)
    while spy.heldShm == nil && ContinuousClock.now < deadline { try scheduler.dispatch() }
    workers.cancelAll(client)
    #expect(spy.heldShm?.stride == 4)
    #expect(spy.heldShm?.opaque == false)
    #expect(spy.heldShm?.rows == nil)
    #expect(spy.shmSnapshot?.pixels == [1, 2, 3, 4, 7, 8, 9, 10])
    // The packed upload holds its own buffer. The original slot remains
    // charged until the actor receives the retirement completion.
    #expect(display.used[.snapshots] == 12)
    scheduler.releaseRetiredStorage()
    while display.used[.snapshots] != 0 && ContinuousClock.now < deadline {
        await Task.yield()
    }
    #expect(display.used[.snapshots] == 0)
    #expect(spy.heldShm != nil)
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
    scheduler.shmStorage = { spy.makeClientStaging(byteCount: $0).map(RendererShmStorage.init) }
    let ticket = buffer.snapshot(on: workers) { result in
        guard case .success(let snapshot) = result,
            let upload = snapshot.renderUpload(
                since: nil, receipt: ClientUploadReceipt(),
                makeStaging: { spy.makeClientStaging(byteCount: $0) })
        else {
            Issue.record("snapshot import failed")
            return
        }
        _ = spy.importShm(previousClientSurfaceID: 0, upload: upload, content: 1)
    }
    try #require(ticket != nil)
    let deadline = ContinuousClock.now + .seconds(3)
    while spy.heldShm == nil && ContinuousClock.now < deadline { try scheduler.dispatch() }
    workers.cancelAll(client)
    // The upload's lease keeps the snapshot and its charge.
    #expect(display.used[.snapshots] == 16)
    #expect(spy.heldShm?.opaque == true)
    #expect(spy.heldShm?.stride == 8)
    #expect(spy.heldShm?.rows == nil)
    #expect(
        spy.shmSnapshot?.pixels == [1, 2, 3, 4, 0, 0, 0, 0, 9, 10, 11, 12, 0, 0, 0, 0])
    spy.heldShm = nil
    #expect(display.used[.snapshots] == 16)
    workers.snapshots.stop()
    #expect(display.used[.snapshots] == 0)
}

@MainActor
@Test func typedRenderServicePreservesValuesAndBorrowedOwnership() {
    let graph = WaylandTestGraph()
    let server = graph.server

    let driver = RouterRenderDriver(
        server: server, frameCopies: FrameCopyScheduler(server: server))
    #expect(driver.presentationClockId == UInt32(CLOCK_MONOTONIC))
    #expect(driver.dmabufSupportedFormats().isEmpty)
    #expect(driver.importSyncobjTimeline(fd: 17) == nil)

    var firstPipe = [Int32](repeating: -1, count: 2)
    var secondPipe = [Int32](repeating: -1, count: 2)
    #expect(unsafe pipe(&firstPipe) == 0)
    #expect(unsafe pipe(&secondPipe) == 0)
    defer {
        close(firstPipe[1])
        close(secondPipe[1])
    }

    let attrs = DmabufAttrs(
        width: 640,
        height: 480,
        format: 0x3432_5258,
        modifier: 99,
        planes: [
            DmabufPlane(
                consumingFd: firstPipe[0],
                offset: 4,
                stride: 2_560),
            DmabufPlane(
                consumingFd: secondPipe[0],
                offset: 8,
                stride: 1_280),
        ])
    #expect(!driver.dmabufImport(attrs))

    let spy = RenderServiceSpy()
    server.renderService = spy

    let staging = SpyStaging(byteCount: 8)!
    staging.write([10, 20, 30, 40, 50, 60, 70, 80])
    let shmID = spy.importShm(
        previousClientSurfaceID: 37,
        upload: ClientUpload(
            staging: staging, width: 2, height: 1, stride: 8, format: .premultipliedBGRA,
            rows: nil, lease: nil, receipt: ClientUploadReceipt())!,
        content: 1)
    #expect(shmID == 41)
    #expect(
        spy.shmSnapshot
            == .init(
                previousClientSurfaceID: 37,
                width: 2,
                height: 1,
                drmFormat: 0x3432_5241,
                stride: 8,
                pixels: [10, 20, 30, 40, 50, 60, 70, 80]))

    let acquireTimeline = SpyTimeline()
    let releaseTimeline = SpyTimeline()
    let importRequest = RouterSurfaceSceneDriver.renderDmabufImport(
        previousClientSurfaceID: 38,
        attrs: attrs,
        content: 6,
        acquire: RenderSyncPoint(timeline: acquireTimeline, point: 102),
        release: RenderSyncPoint(timeline: releaseTimeline, point: 202))
    #expect(spy.importDmabuf(importRequest, retired: {}) == 42)
    #expect(
        spy.dmabufImport
            == RenderDmabufImport(
                identity: attrs.identity,
                previousClientSurfaceID: 38,
                width: 640,
                height: 480,
                drmFormat: 0x3432_5258,
                modifier: 99,
                planes: [
                    RenderDmabufPlane(
                        fd: firstPipe[0], offset: 4, stride: 2_560),
                    RenderDmabufPlane(
                        fd: secondPipe[0], offset: 8, stride: 1_280),
                ],
                content: 6,
                acquire: RenderSyncPoint(timeline: acquireTimeline, point: 102),
                release: RenderSyncPoint(timeline: releaseTimeline, point: 202)))

    #expect(driver.dmabufImport(attrs))
    #expect(
        spy.dmabufProbe
            == RenderDmabufProbe(
                width: 640,
                height: 480,
                drmFormat: 0x3432_5258,
                modifier: 99,
                planes: [
                    RenderDmabufPlane(
                        fd: firstPipe[0], offset: 4, stride: 2_560),
                    RenderDmabufPlane(
                        fd: secondPipe[0], offset: 8, stride: 1_280),
                ]))
    #expect(fcntl(firstPipe[0], F_GETFD) >= 0)
    #expect(fcntl(secondPipe[0], F_GETFD) >= 0)

    #expect(driver.presentationClockId == 7)
    #expect(driver.dmabufMainDevice() == 9)
    #expect(
        driver.dmabufSupportedFormats() == [
            DmabufFormat(format: 0x3432_5258, modifier: 11),
            DmabufFormat(format: 0x3432_5241, modifier: 12),
        ])
    #expect(driver.gammaRampSize(output: nil) == 256)
    driver.gammaApply(
        output: nil,
        red: [1, 2],
        green: [3, 4],
        blue: [5, 6])
    #expect(
        spy.gammaRamp
            == RenderGammaRamp(
                outputID: 0,
                red: [1, 2],
                green: [3, 4],
                blue: [5, 6]))
    driver.gammaClear(output: nil)
    #expect(spy.clearedOutputID == 0)
    #expect(driver.importSyncobjTimeline(fd: 17) is SpyTimeline)
    #expect(spy.importedTimelineDescriptors == [17])

    #expect(
        RouterRenderDriver.renderDmabufDestination(attrs)
            == RenderDmabufDestination(
                drmFormat: 0x3432_5258,
                modifier: 99,
                planes: [
                    RenderDmabufPlane(
                        fd: firstPipe[0], offset: 4, stride: 2_560),
                    RenderDmabufPlane(
                        fd: secondPipe[0], offset: 8, stride: 1_280),
                ]))
}

@MainActor
@Test func theServerOwnsItsRenderService() {
    var server: NucleusCompositorServer? = NucleusCompositorServer()
    #expect(server?.renderService == nil)

    weak var releasedService: RenderServiceSpy?
    do {
        let service = RenderServiceSpy()
        releasedService = service
        server?.renderService = service
    }
    // Every syncobj, buffer, and snapshot release reaches it while the
    // server lives, whoever else let go.
    #expect(releasedService != nil)
    #expect(server?.renderService === releasedService)

    server = nil
    #expect(releasedService == nil)
}
