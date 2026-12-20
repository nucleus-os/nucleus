import Glibc
import NucleusWindowClientWayland

@MainActor
@discardableResult
func pumpWaylandFixtureClient(_ client: NucleusDesktopConnection) -> Int32 {
    guard let read = client.prepareRead() else { return -1 }
    var descriptor = pollfd(fd: read.fileDescriptor, events: read.events, revents: 0)
    guard unsafe poll(&descriptor, 1, 0) >= 0 else {
        read.cancel()
        return -1
    }
    return read.complete(revents: descriptor.revents)
}
