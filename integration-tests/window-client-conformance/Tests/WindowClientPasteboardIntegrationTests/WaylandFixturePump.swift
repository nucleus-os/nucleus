import Glibc
import WaylandClient
import CompositorWaylandRuntime
import Testing
import BitmeadowWindowClientWayland

@MainActor
@discardableResult
func pumpWaylandFixtureClient(_ client: BitmeadowDesktopConnection) -> Int32 {
    var descriptor = pollfd(fd: client.eventFD, events: Int16(POLLIN), revents: 0)
    guard unsafe poll(&descriptor, 1, 1) >= 0 else { return -1 }
    return client.dispatchEvents()
}

@MainActor
func synchronizeFixture(_ client: BitmeadowDesktopConnection, _ runtime: WaylandRouterRuntime)
    throws
{
    // Discovery and the requests issued while publishing the bindings.
    for _ in 0..<2 {
        let barrier: WaylandSync = try client.synchronize()
        let deadline = ContinuousClock.now + .seconds(5)
        while barrier.result == .pending && ContinuousClock.now < deadline {
            runtime.dispatchClientsNonBlocking()
            try #require(pumpWaylandFixtureClient(client) >= 0)
        }
        try #require(barrier.result == .completed)
    }
}
