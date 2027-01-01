import Glibc
import ControlTransport
import BitmeadowSessionProtocol
import Testing

@testable import RenderServerRuntime

/// A compositor runtime whose bring-up failed tears down to its protocol
/// actions and releases everything it built, with nothing left to close.
@MainActor
@Suite struct RuntimeReleaseTests {
    @Test func aRuntimeWhoseDeviceDiscoveryFailedReleasesItsGraph() async throws {
        let pair = try Self.socketPair()
        defer { close(pair[1]) }
        let configuration = try SessionConfiguration(
            renderDevicePath: "/nonexistent/bitmeadow-test/renderD999")

        weak var releasedRuntime: CompositorRuntime?
        weak var releasedServer: AnyObject?
        do {
            let runtime = try #require(
                CompositorRuntime(
                    configuration: configuration,
                    controlChannel: CompositorControlChannel(owning: pair[0])))
            releasedRuntime = runtime
            releasedServer = runtime.desktop.server
            #expect(await !runtime.bringUp())
            #expect(await runtime.teardown())
        }

        #expect(releasedRuntime == nil)
        #expect(releasedServer == nil, "nothing outside the runtime retains its desktop")
        // The control channel closed with the runtime that owned it: the peer
        // reads end of stream rather than waiting.
        var byte: UInt8 = 0
        #expect(unsafe recv(pair[1], &byte, 1, Int32(MSG_DONTWAIT)) == 0)
    }

    @Test func aRuntimeReleasedBeforeBringUpReleasesItsGraph() async throws {
        let pair = try Self.socketPair()
        defer { close(pair[1]) }

        weak var releasedRuntime: CompositorRuntime?
        weak var releasedServer: AnyObject?
        do {
            let runtime = try #require(
                CompositorRuntime(
                    controlChannel: CompositorControlChannel(owning: pair[0])))
            releasedRuntime = runtime
            releasedServer = runtime.desktop.server
            #expect(await runtime.teardown())
        }

        #expect(releasedRuntime == nil)
        #expect(releasedServer == nil)
    }

    private static func socketPair() throws -> [Int32] {
        var pair: [Int32] = [-1, -1]
        let type = Int32(SOCK_SEQPACKET.rawValue | SOCK_CLOEXEC.rawValue)
        try #require(unsafe socketpair(AF_UNIX, type, 0, &pair) == 0)
        return pair
    }
}
