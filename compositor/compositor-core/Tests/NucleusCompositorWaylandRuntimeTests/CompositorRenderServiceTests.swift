import Glibc
import NucleusCompositorServer
import NucleusRenderer
import Testing

@testable import NucleusCompositorWaylandRuntime

@MainActor
final class SpyTimeline: RenderSyncobjTimeline {}

@MainActor
final class RenderServiceSpy: CompositorRenderService {
    struct ShmSnapshot: Equatable {
        var previousIOSurfaceID: UInt32
        var width: UInt32
        var height: UInt32
        var drmFormat: UInt32
        var stride: UInt32
        var pixels: [UInt8]
    }

    var shmSnapshot: ShmSnapshot?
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
    var capturedSnapshotIOSurfaceIDs: [UInt32] = []

    var presentationClockID: UInt32 = 7
    var dmabufMainDevice: UInt64 = 9
    var liveSnapshotCount: Int = 0

    func importShm(
        previousIOSurfaceID: UInt32,
        width: UInt32,
        height: UInt32,
        drmFormat: UInt32,
        stride: UInt32,
        pixels: Span<UInt8>
    ) -> UInt32 {
        var ownedPixels: [UInt8] = []
        ownedPixels.reserveCapacity(pixels.count)
        for index in 0..<pixels.count {
            ownedPixels.append(pixels[index])
        }
        shmSnapshot = ShmSnapshot(
            previousIOSurfaceID: previousIOSurfaceID,
            width: width,
            height: height,
            drmFormat: drmFormat,
            stride: stride,
            pixels: ownedPixels)
        return 41
    }

    func importDmabuf(_ request: RenderDmabufImport) -> UInt32 {
        dmabufImport = request
        return 42
    }

    func releaseIOSurface(_: UInt32) {}

    /// Each surface's color space, as the router last set it.
    var surfaceColorSpaces: [UInt32: SurfaceColorSpace?] = [:]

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

    func holdsRelease(_ release: RenderSyncPoint) -> Bool { false }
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

    var releasedFrameCopies: [(id: UInt64, cursor: RenderCaptureCursor?)] = []
    var layerCopies:
        [(request: RenderLayerCopy, onEvent: @MainActor (RenderFrameCopyEvent) -> Void)] = []

    func requestLayerCopy(
        _ request: RenderLayerCopy,
        onEvent: @escaping @MainActor (RenderFrameCopyEvent) -> Void
    ) -> UInt64? {
        layerCopies.append((request, onEvent))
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

    func releaseWaitingFrameCopy(_ id: UInt64, cursor: RenderCaptureCursor?) -> Bool {
        releasedFrameCopies.append((id, cursor))
        return true
    }

    func beginReadSurface(
        iosurfaceID _: UInt32,
        completion: @escaping @MainActor (RenderPixelCapture?) -> Void
    ) -> UInt64? {
        completion(
            RenderPixelCapture(
                pixels: [5, 6, 7, 8], width: 1, height: 1))
        return 2
    }

    var hasPendingCaptureWork: Bool { false }
    var capturePollDelay: UInt64? { nil }
    var captureWorkStalled: Bool { false }
    func pollCaptureWork() {}
    func cancelCapture(_: UInt64) {}

    func captureSurfaceSnapshot(
        iosurfaceID: UInt32
    ) -> RenderSnapshot? {
        guard iosurfaceID != 0 else { return nil }
        capturedSnapshotIOSurfaceIDs.append(iosurfaceID)
        liveSnapshotCount += 1
        return RenderSnapshot(
            handle: UInt64(iosurfaceID) + 1_000,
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

    var shmPixels: [UInt8] = [10, 20, 30, 40, 50, 60, 70, 80]
    let shmID = spy.importShm(
        previousIOSurfaceID: 37,
        width: 2,
        height: 1,
        drmFormat: 0x3432_5241,
        stride: 8,
        pixels: shmPixels.span)
    shmPixels[0] = 0
    #expect(shmID == 41)
    #expect(
        spy.shmSnapshot
            == .init(
                previousIOSurfaceID: 37,
                width: 2,
                height: 1,
                drmFormat: 0x3432_5241,
                stride: 8,
                pixels: [10, 20, 30, 40, 50, 60, 70, 80]))

    let acquireTimeline = SpyTimeline()
    let releaseTimeline = SpyTimeline()
    let importRequest = RouterSurfaceSceneDriver.renderDmabufImport(
        previousIOSurfaceID: 38,
        attrs: attrs,
        acquire: RenderSyncPoint(timeline: acquireTimeline, point: 102),
        release: RenderSyncPoint(timeline: releaseTimeline, point: 202))
    #expect(spy.importDmabuf(importRequest) == 42)
    #expect(
        spy.dmabufImport
            == RenderDmabufImport(
                previousIOSurfaceID: 38,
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
