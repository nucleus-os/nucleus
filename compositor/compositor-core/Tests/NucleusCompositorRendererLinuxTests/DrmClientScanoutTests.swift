internal import NucleusDmaBufLayout
import NucleusDrm
import Glibc
import NucleusRendererVulkan  // DmaBufPlane
import Testing

@testable import NucleusCompositorRendererLinux

// (drmPrimeFDToHandle → DrmFramebuffer) needs a real DRM device and is validated on
// hardware; what is testable headlessly is the fd bookkeeping, whose failure mode —
// accidentally closing the client's dmabuf fd — would corrupt a live client buffer.
@MainActor @Suite struct DrmClientScanoutTests {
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
        let buffer = ClientScanoutBuffer.retain(
            gemTable: GemHandleTable(device: device),
            fd: clientFd, width: 1920, height: 1080,
            format: drmFormatXRGB8888, modifier: drmFormatModLinear,
            planes: [DmaBufPlane(fd: -1, offset: 0, rowPitch: 1920 * 4)],
            attachment: ClientAttachment(retired: {}))
        #expect(buffer != nil)

        // No real DRM device: the import fails gracefully and returns 0 (not a crash).
        #expect(buffer?.framebufferId() == 0)

        // destroy() is idempotent (deinit also calls it) and must never close the
        // client's fd — only the dup retain made.
        buffer?.destroy()
        buffer?.destroy()
        #expect(fcntl(clientFd, F_GETFD) != -1, "retain/destroy must not close the client's fd")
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
        // must succeed and, on destroy, leave the client's fd open.
        let device = DrmDeviceLifetime(adopting: -1) { _ in }
        let buffer = ClientScanoutBuffer.retain(
            gemTable: GemHandleTable(device: device),
            fd: clientFd, width: 64, height: 64,
            format: drmFormatXRGB8888, modifier: 0,
            planes: [
                DmaBufPlane(fd: -1, offset: 0, rowPitch: 256),
                DmaBufPlane(fd: -1, offset: 4096, rowPitch: 256),
            ], attachment: ClientAttachment(retired: {}))
        #expect(buffer != nil)
        buffer?.destroy()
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
        let ownedFence = dup(fds[0])
        let device = DrmDeviceLifetime(adopting: -1) { _ in }
        let buffer = ClientScanoutBuffer.retain(
            gemTable: GemHandleTable(device: device),
            fd: fds[0], width: 16, height: 16,
            format: drmFormatXRGB8888, modifier: drmFormatModLinear,
            planes: [DmaBufPlane(fd: -1, offset: 0, rowPitch: 64)],
            attachment: ClientAttachment(retired: {}), acquireFenceFd: ownedFence)
        #expect(buffer?.acquireFenceFd == ownedFence)
        #expect(fcntl(buffer?.acquireFenceFd ?? -1, F_GETFD) != -1)
        buffer?.destroy()
        #expect(fcntl(ownedFence, F_GETFD) == -1)
    }

    @Test(arguments: [true, false])
    func attachmentRetiresAfterBothOutputsAndCopy(copyFirst: Bool) throws {
        var retirements: [Int] = []
        let first = DrmOutputTests.makeOutput()
        let second = DrmOutputTests.makeOutput()
        var copy: ClientAttachment? = ClientAttachment { retirements.append(1) }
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
        first.noteScanoutCommitAccepted(retaining: ClientAttachment { retirements.append(2) })
        _ = first.notePageFlipComplete()
        #expect(retirements.isEmpty)
        #expect(first.beginRetirement())
        first.noteScanoutDisabled()
        #expect(retirements == [2])
        _ = second.notePageFlipComplete()
        #expect(second.beginRetirement())
        second.noteScanoutDisabled()
        withExtendedLifetime(copy) {
            #expect(retirements == (copyFirst ? [2, 1] : [2]))
        }
        copy = nil
        #expect(retirements == [2, 1])
    }
}
