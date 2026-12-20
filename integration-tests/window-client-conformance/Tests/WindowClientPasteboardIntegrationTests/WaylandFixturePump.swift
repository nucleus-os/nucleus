import Glibc
import NucleusWindowClientWayland

@MainActor
@discardableResult
func pumpWaylandFixtureClient(_ client: NucleusDesktopConnection) -> Int32 {
    var descriptor = pollfd(fd: client.eventFD, events: Int16(POLLIN), revents: 0)
    guard unsafe poll(&descriptor, 1, 1) >= 0 else { return -1 }
    return client.dispatchEvents()
}
