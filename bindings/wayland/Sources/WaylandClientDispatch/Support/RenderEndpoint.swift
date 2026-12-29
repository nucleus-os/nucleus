#if os(Linux)
import Glibc
import WaylandClientC

/// Date the callback before handing it to the render thread.
func waylandCallbackTime() -> UInt64 {
    var time = timespec()
    guard unsafe clock_gettime(CLOCK_MONOTONIC, &time) == 0 else { return 0 }
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
}

package enum WaylandRenderEvent: Sendable {
    case tick(UInt64), released, discarded
    case output(UInt)
    case presented(UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32)
    case submission(WaylandCommitOutcome)
}

package typealias WaylandRenderReceiver = @Sendable (UInt, WaylandRenderEvent) -> Void

/// An immutable reference keeps the UI proxy alive. Only its route and
/// channel are read by the renderer. Destruction stays with its owner.
package struct WaylandRenderReference<I: WaylandClientInterface>: Sendable {
    fileprivate let owner: WaylandProxy<I>
    fileprivate let route: ClientRoute
    fileprivate let channel: ClientChannel

    @MainActor package init(_ proxy: WaylandProxy<I>) {
        owner = proxy
        route = proxy.route
        channel = proxy.session.channel
    }
}

/// A local request encoder confined to one render executor. The connection
/// thread still creates, uses and destroys every native object.
package final class WaylandRenderEndpoint {
    let channel: ClientChannel
    let receive: WaylandRenderReceiver
    var encoding: SurfacePacket?

    private struct Setup: Sendable {
        var requests: [Request] = []
        var bytes = 0
        var rights = 0
    }
    private var setup: Setup?

    /// Admit buffer creation, all plane descriptors and its synchronization
    /// timeline together. The connection owner flushes only after the batch.
    package func createBuffer<Result>(_ body: () throws(WaylandProxyError) -> Result)
        throws(WaylandProxyError) -> Result
    {
        guard setup == nil, encoding == nil else { throw .nestedTransaction }
        setup = Setup()
        defer { setup = nil }
        let result = try body()
        let batch = setup!
        let request: Request = { (native: NativeClient) throws(WaylandProxyError) in
            for command in batch.requests { try command(native) }
        }
        guard channel.requests.append(request, bytes: batch.bytes, rights: batch.rights)
        else { throw .queueFull }
        return result
    }

    package init(
        surface: WaylandRenderReference<WlSurfaceClient>, receive: @escaping WaylandRenderReceiver
    ) {
        channel = surface.channel
        self.receive = receive
    }

    package func borrow<I>(_ ref: WaylandRenderReference<I>) -> WaylandRenderProxy<I> {
        precondition(channel === ref.channel)
        return WaylandRenderProxy(
            session: self, route: ref.route, retaining: [ref.owner], owned: false)
    }

    func send(bytes: Int = 0, rights: Int = 0, _ request: @escaping Request)
        throws(WaylandProxyError)
    {
        guard channel.error.withLock({ $0 }) == 0 else { throw .destroyed }
        if setup != nil {
            // Up to four DMA-BUF planes and one explicit-sync timeline.
            guard setup!.requests.count < 16, bytes <= 65536 - setup!.bytes,
                rights <= 5 - setup!.rights
            else { throw .queueFull }
            setup!.requests.append(request)
            setup!.bytes += bytes
            setup!.rights += rights
            return
        }
        if encoding != nil {
            guard rights == 0, encoding!.commands.count < 64, bytes <= 65536 - encoding!.bytes
            else { throw .queueFull }
            encoding!.commands.append(request)
            encoding!.bytes += bytes
            return
        }
        guard channel.requests.append(request, bytes: bytes, rights: rights) else {
            channel.fail(ENOBUFS)
            throw .queueFull
        }
    }
}

package final class WaylandRenderProxy<Interface: WaylandClientInterface> {
    let session: WaylandRenderEndpoint
    let route: ClientRoute
    private let parents: [AnyObject]
    private let owned: Bool
    private var live = true
    package var identity: UInt { route.identity }
    package var version: UInt32 { route.version }

    init(
        session: WaylandRenderEndpoint, route: ClientRoute, retaining parents: [AnyObject],
        owned: Bool = true
    ) {
        self.session = session
        self.route = route
        self.parents = parents
        self.owned = owned
    }

    func invalidate() { live = false }

    func checkedID(in endpoint: WaylandRenderEndpoint) throws(WaylandProxyError) -> UInt {
        guard live, session === endpoint else { throw .destroyed }
        return identity
    }

    func requireSurfaceBatch() throws(WaylandProxyError) {
        guard session.encoding != nil else { throw .staleSurface }
    }

    deinit {
        guard owned, live else { return }
        let key = identity
        let bound = version
        try? session.send { (native: NativeClient) throws(WaylandProxyError) in
            guard native.contains(key) else { return }
            let proxy = try unsafe native.proxy(key)
            if let since = Interface.releaseDestructorSince, bound >= since {
                unsafe Interface.sendReleaseDestructor(proxy)
            } else {
                unsafe wl_proxy_destroy(proxy)
            }
            native.forget(key)
        }
    }
}
#endif
