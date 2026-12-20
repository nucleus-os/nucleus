import CompositorDrmC
import Dispatch
internal import DmaBufLayout
import Drm
import Glibc
internal import NucleusSynchronization
import RendererVulkan  // DmaBufPlane
import Testing

@testable import CompositorRendererLinux

// Framebuffer creation needs a display device and is validated on hardware.
// A render node takes the import, and the descriptor bookkeeping needs no
// device: its failure, closing the client's dma-buf, would corrupt a live
// client buffer.
@MainActor @Suite struct DrmClientScanoutTests {
    /// A device gives one buffer one handle, however many threads import it,
    /// and closing it ends them all. Each thread's handle has to name the
    /// buffer for as long as that thread holds it.
    @Test func gpuDRM_twoThreadsShareOneBuffersHandle() throws {
        let renderNode = try requireProvisionedDrmRenderNode()
        // The allocator keeps a handle of its own, so it gets its own node.
        let gbm = try requireValue(
            DrmDeviceLifetime(openingNode: renderNode).flatMap(GbmDeviceLifetime.init),
            "GBM rejected \(renderNode)")
        let allocated = unsafe gbm.makeBuffer {
            unsafe gbm_bo_create(
                $0, 64, 64, DrmFourcc.argb8888, GBM_BO_USE_RENDERING.rawValue)
        }
        let buffer = try requireValue(allocated, "could not allocate a buffer")
        let descriptor = unsafe gbm_bo_get_fd(buffer.handle)
        try #require(descriptor >= 0)
        defer { close(descriptor) }

        let device = try requireValue(
            DrmDeviceLifetime(openingNode: renderNode), "could not open \(renderNode)")
        let table = GemHandleTable(device: device)
        let failures = Lock(0)
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            for _ in 0..<2_000 {
                guard let handle = table.importHandle(fd: descriptor),
                    Self.names(handle.value, on: device)
                else {
                    failures.withLock { $0 += 1 }
                    continue
                }
            }
        }
        #expect(failures.withLock { $0 } == 0)

        let last = try #require(table.importHandle(fd: descriptor)?.value)
        #expect(!Self.names(last, on: device), "the last reference closes the handle")
    }

    /// Whether `handle` names a buffer on `device`.
    nonisolated private static func names(_ handle: UInt32, on device: DrmDeviceLifetime) -> Bool {
        var exported: Int32 = -1
        guard unsafe drmPrimeHandleToFD(device.fileDescriptor, handle, 0, &exported) == 0 else {
            return false
        }
        close(exported)
        return true
    }

    @Test func retainDupsWithoutConsumingClientFds() {
        var fds: [Int32] = [0, 0]
        let pipeResult = unsafe pipe(&fds)
        #expect(pipeResult == 0)
        let clientFd = fds[0]
        let otherEnd = fds[1]
        defer {
            close(clientFd)
            close(otherEnd)
        }

        let device = DrmDeviceLifetime(adopting: -1) { _ in }
        var buffer = ClientScanoutBuffer.retain(
            gemTable: GemHandleTable(device: device),
            fd: clientFd, width: 1920, height: 1080,
            format: drmFormatXRGB8888, modifier: drmFormatModLinear,
            planes: [DmaBufPlane(fd: -1, offset: 0, rowPitch: 1920 * 4)],
            attachment: ClientAttachment(retired: {}))
        #expect(buffer != nil)

        // No real DRM device: the import fails gracefully and returns 0 (not a crash).
        #expect(buffer?.framebufferId() == 0)

        buffer = nil
        #expect(fcntl(clientFd, F_GETFD) != -1, "only the duplicates close")
    }

    @Test func retainSharesOneDupAcrossPlanesWithSameFd() {
        var fds: [Int32] = [0, 0]
        let pipeResult = unsafe pipe(&fds)
        #expect(pipeResult == 0)
        let clientFd = fds[0]
        let otherEnd = fds[1]
        defer {
            close(clientFd)
            close(otherEnd)
        }

        // Two planes sharing the descriptor's primary fd (fd == -1 → primary). Retain
        // must succeed and, once released, leave the client's fd open.
        let device = DrmDeviceLifetime(adopting: -1) { _ in }
        var buffer = ClientScanoutBuffer.retain(
            gemTable: GemHandleTable(device: device),
            fd: clientFd, width: 64, height: 64,
            format: drmFormatXRGB8888, modifier: 0,
            planes: [
                DmaBufPlane(fd: -1, offset: 0, rowPitch: 256),
                DmaBufPlane(fd: -1, offset: 4096, rowPitch: 256),
            ], attachment: ClientAttachment(retired: {}))
        #expect(buffer != nil)
        buffer = nil
        #expect(fcntl(clientFd, F_GETFD) != -1)
    }

    @Test func acquireFenceCanBeBorrowedForAnotherOutputOrRetry() {
        var fds: [Int32] = [0, 0]
        let pipeResult = unsafe pipe(&fds)
        #expect(pipeResult == 0)
        defer {
            close(fds[0])
            close(fds[1])
        }
        // Another thread can take a closed descriptor's number at once, so the
        // pipe's other end tells when the fence closed.
        var fence: [Int32] = [-1, -1]
        #expect(unsafe pipe(&fence) == 0)
        let (observer, ownedFence) = (fence[0], fence[1])
        defer { close(observer) }
        func isHeld() -> Bool {
            var end = pollfd(fd: observer, events: 0, revents: 0)
            return unsafe poll(&end, 1, 0) == 0
        }
        let device = DrmDeviceLifetime(adopting: -1) { _ in }
        var buffer = ClientScanoutBuffer.retain(
            gemTable: GemHandleTable(device: device),
            fd: fds[0], width: 16, height: 16,
            format: drmFormatXRGB8888, modifier: drmFormatModLinear,
            planes: [DmaBufPlane(fd: -1, offset: 0, rowPitch: 64)],
            attachment: ClientAttachment(retired: {}),
            acquireFence: SyncFile(adopting: ownedFence))
        #expect(buffer?.acquireFence?.fileDescriptor == ownedFence)
        #expect(isHeld())
        buffer = nil
        #expect(!isHeld())
    }

    @Test(arguments: [true, false])
    func attachmentRetiresAfterBothOutputsAndCopy(copyFirst: Bool) throws {
        let log = ReleaseLog()
        let first = DrmOutputTests.makeOutput()
        let second = DrmOutputTests.makeOutput()
        var copy: ClientAttachment? = ClientAttachment(retired: log.handler("copied"))
        // open borrows the literal for the duration of the call.
        let fd = unsafe open("/dev/null", O_RDONLY)
        defer { close(fd) }
        func submit(_ attachment: ClientAttachment) throws {
            let buffer = try #require(
                ClientScanoutBuffer.retain(
                    gemTable: GemHandleTable(device: DrmDeviceLifetime(adopting: -1) { _ in }),
                    fd: fd, width: 16, height: 16,
                    format: drmFormatXRGB8888, modifier: drmFormatModLinear,
                    planes: [DmaBufPlane(fd: -1, offset: 0, rowPitch: 64)], attachment: attachment))
            first.noteScanoutCommitAccepted(retaining: buffer)
            second.noteScanoutCommitAccepted(retaining: buffer)
        }
        try submit(try #require(copy))
        if copyFirst { copy = nil }
        _ = first.notePageFlipComplete()
        first.noteScanoutCommitAccepted(
            retaining: ClientAttachment(retired: log.handler("next")))
        _ = first.notePageFlipComplete()
        #expect(log.released.isEmpty)
        #expect(first.beginRetirement())
        first.noteScanoutDisabled()
        #expect(log.released == ["next"])
        _ = second.notePageFlipComplete()
        #expect(second.beginRetirement())
        second.noteScanoutDisabled()
        withExtendedLifetime(copy) {
            #expect(log.released == (copyFirst ? ["next", "copied"] : ["next"]))
        }
        copy = nil
        #expect(log.released == ["next", "copied"])
    }
}
