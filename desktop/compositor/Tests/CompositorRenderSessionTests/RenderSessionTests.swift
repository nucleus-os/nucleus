import CompositorRenderSession
import Testing

@MainActor
@Test func drmSessionOwnsEachSeatDeviceAndClosesItExactlyOnce() {
    let session = DrmSession()
    var openedPaths: [String] = []
    var closedFDs: [Int32] = []
    var nextFD: Int32 = 73
    unsafe session.installDeviceSeat(
        open: {
            guard let path = unsafe $0 else { return -1 }
            openedPaths.append(unsafe String(cString: path))
            defer { nextFD += 1 }
            return nextFD
        },
        close: { closedFDs.append($0) })

    let nilOpenResult = unsafe session.open(path: nil)
    #expect(nilOpenResult == -1)
    #expect(openedPaths.isEmpty)
    let first = "/dev/dri/card-test".withCString {
        unsafe session.open(path: $0)
    }
    let second = "/dev/dri/card-other".withCString {
        unsafe session.open(path: $0)
    }
    #expect(first == 73 && second == 74)
    #expect(session.fds == [73, 74])
    #expect(openedPaths == ["/dev/dri/card-test", "/dev/dri/card-other"])

    session.close(first)
    session.close(first)
    #expect(session.fds == [74])
    #expect(closedFDs == [73])
    // A descriptor it never opened is not the seat's to close.
    session.close(12)
    #expect(closedFDs == [73])

    session.close(second)
    #expect(session.fds.isEmpty)
    #expect(closedFDs == [73, 74])
}
