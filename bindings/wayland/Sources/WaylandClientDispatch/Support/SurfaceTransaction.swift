#if os(Linux)
import BitmeadowSynchronization

/// Identity, including when the compositor wraps its 32-bit serial.
final class SurfaceConfigure: Sendable {
    let serial: UInt32
    init(_ serial: UInt32) { self.serial = serial }
}

extension ClientRoute {
    func observeConfigure(_ serial: UInt32) -> SurfaceConfigure {
        let next = SurfaceConfigure(serial)
        latestConfigure.withLock { $0 = next }
        return next
    }
}

/// One surface generation. A new role cannot inherit an old decision.
final class SurfaceGeneration: Sendable {
    let surface: UInt
    let role: ClientRoute?
    let revoked = Lock(false)

    init(surface: UInt, role: ClientRoute?) {
        self.surface = surface
        self.role = role
    }
}

/// Taken before recording. New configure events invalidate an old permit
/// on the connection thread, even if UI delivery has not yet run.
package struct WaylandSurfacePermit: Sendable {
    fileprivate let generation: SurfaceGeneration
    fileprivate let configure: SurfaceConfigure?
    fileprivate var attachment: WaylandSurfaceAttachment?

    package func forAttachment(_ attachment: WaylandSurfaceAttachment) -> Self {
        var copy = self
        copy.attachment = attachment
        return copy
    }

    fileprivate var current: Bool {
        if let attachment, attachment.detached.withLock({ $0 }) { return false }
        guard !generation.revoked.withLock({ $0 }) else { return false }
        guard let role = generation.role else { return true }
        return role.latestConfigure.withLock { $0 === configure }
    }
}

/// Replacing the output on a live wl_surface revokes the old clock alone.
package final class WaylandSurfaceAttachment: Sendable {
    fileprivate let detached = Lock(false)
    package init() {}
    package func detach() { detached.withLock { $0 = true } }
}

package enum WaylandCommitOutcome: Sendable, Equatable {
    case committed
    case superseded
    case disconnected
}

/// Result storage belongs to the admitted use, independent of event capacity.
final class SurfaceReceipt: Sendable {
    let surface: UInt
    let result = Lock<WaylandCommitOutcome?>(nil)
    @MainActor private var completion: ((WaylandCommitOutcome) -> Void)?

    @MainActor init(_ surface: UInt, _ completion: @escaping (WaylandCommitOutcome) -> Void) {
        self.surface = surface
        self.completion = completion
    }

    @MainActor func deliver(_ outcome: WaylandCommitOutcome) {
        let handler = completion
        completion = nil
        handler?(outcome)
    }
}

struct SurfacePacket: Sendable {
    let surface: UInt
    var commands: [Request] = []
    var bytes = 0

    func run(_ native: NativeClient) throws(WaylandProxyError) {
        for request in commands { try request(native) }
    }
}

/// Retain state until the owner consumes it. If a frame is superseded the
/// next commit still has the viewport, coverage and role state it needs.
private final class PendingState: Sendable {
    let packet: SurfacePacket
    let applied = Lock(false)
    init(_ packet: SurfacePacket) { self.packet = packet }

    func apply(_ native: NativeClient) throws(WaylandProxyError) {
        guard !applied.withLock({ $0 }) else { return }
        try packet.run(native)
        applied.withLock { $0 = true }
    }
}

package enum WaylandSurfaceProperty: Equatable, Sendable {
    case viewport, opacity, coverage, geometry, layer, metadata
    case position(UInt)
    case stacking(UInt, UInt)
}

@MainActor
final class SurfaceState {
    let generation: SurfaceGeneration
    var decision: SurfaceConfigure?
    fileprivate var acknowledgement: PendingState?
    fileprivate var properties: [(WaylandSurfaceProperty, PendingState)] = []

    init(surface: UInt, role: ClientRoute? = nil) {
        generation = SurfaceGeneration(surface: surface, role: role)
    }

    func revoke() { generation.revoked.withLock { $0 = true } }

    var permit: WaylandSurfacePermit {
        WaylandSurfacePermit(generation: generation, configure: decision)
    }
}

extension ClientSession {
    func collect(surface: UInt, _ body: () throws(WaylandProxyError) -> Void)
        throws(WaylandProxyError) -> SurfacePacket
    {
        guard encoding == nil else { throw .nestedTransaction }
        encoding = SurfacePacket(surface: surface)
        defer { encoding = nil }
        try body()
        return encoding!
    }

    func settleReceipts() {
        var ready: [(SurfaceReceipt, WaylandCommitOutcome)] = []
        receipts.removeAll { receipt in
            let outcome = receipt.result.withLock { $0 }
            guard let outcome = outcome ?? (error == 0 ? nil : .disconnected) else { return false }
            ready.append((receipt, outcome))
            return true
        }
        for (receipt, outcome) in ready { receipt.deliver(outcome) }
    }
}

extension WaylandProxy where Interface == WlSurfaceClient {
    private var state: SurfaceState {
        if let surfaceState { return surfaceState }
        let value = SurfaceState(surface: identity)
        surfaceState = value
        return value
    }

    package func requireConfigure<I>(from role: WaylandProxy<I>) {
        precondition(session === role.session)
        surfaceState?.revoke()
        surfaceState = SurfaceState(surface: identity, role: role.route)
    }

    package func revokeSurface() { state.revoke() }

    /// Accept only the decision currently being delivered for this role.
    package func decide<I>(
        _ role: WaylandProxy<I>, serial: UInt32,
        acknowledge: () throws(WaylandProxyError) -> Void
    ) -> Bool {
        guard let event = role.route.deliveredConfigure, event.serial == serial,
            state.generation.role === role.route, role.isLive, state.decision !== event,
            role.route.latestConfigure.withLock({ $0 === event }),
            let packet = try? session.collect(surface: identity, acknowledge)
        else { return false }
        state.decision = event
        state.acknowledgement = PendingState(packet)
        return true
    }

    package var presentationPermit: WaylandSurfacePermit? {
        let permit = state.permit
        guard isLive, permit.current, permit.generation.role == nil || permit.configure != nil
        else { return nil }
        return permit
    }

    /// State setters coalesce before admission. Restacking is relative and
    /// retains every ordered operation until the parent commits.
    package func stage(_ key: WaylandSurfaceProperty, _ body: () throws(WaylandProxyError) -> Void)
        throws(WaylandProxyError)
    {
        _ = try checkedID(in: session)
        let packet = try session.collect(surface: identity, body)
        var next = state.properties.filter { !$0.1.applied.withLock { $0 } }
        switch key {
        case .stacking: break
        default: next.removeAll { $0.0 == key }
        }
        next.append((key, PendingState(packet)))
        guard next.count <= 64,
            next.reduce(0, { $0 + $1.1.packet.commands.count }) <= 64,
            next.reduce(0, { $0 + $1.1.packet.bytes }) <= 65536
        else { throw .queueFull }
        state.properties = next
    }

    package func commit() throws(WaylandProxyError) {
        try submit(state.permit, completion: { _ in }) {}
    }

    /// Encode all frame-specific work into one bounded request. The owner
    /// validates the generation and configure before the first native call.
    package func submit(
        _ permit: WaylandSurfacePermit,
        completion: @escaping @MainActor (WaylandCommitOutcome) -> Void,
        _ body: () throws(WaylandProxyError) -> Void
    ) throws(WaylandProxyError) {
        guard permit.generation === state.generation, permit.current else { throw .staleSurface }
        guard session.receipts.count < 128,
            session.receipts.count(where: { $0.surface == identity }) < 8
        else { throw .queueFull }
        let packet = try session.collect(surface: identity) { () throws(WaylandProxyError) in
            try body()
            try encodeCommit()
        }
        let batch = snapshot(permit)
        let receipt = SurfaceReceipt(identity, completion)
        let wake = session.notification
        try session.send(
            bytes: batch.bytes + packet.bytes, deferrable: true,
            batch.request(packet) { outcome in
                receipt.result.withLock { $0 = outcome }
                wake.signal()
            })
        session.receipts.append(receipt)
    }

    package var renderState: WaylandRenderState? {
        presentationPermit.map { snapshot($0) }
    }

    private func snapshot(_ permit: WaylandSurfacePermit) -> WaylandRenderState {
        state.properties.removeAll { $0.1.applied.withLock { $0 } }
        return WaylandRenderState(
            permit: permit, ack: state.acknowledgement, properties: state.properties)
    }
}

package struct WaylandRenderState: Sendable {
    fileprivate let permit: WaylandSurfacePermit
    fileprivate let ack: PendingState?
    fileprivate let properties: [(WaylandSurfaceProperty, PendingState)]
    fileprivate var bytes: Int { properties.reduce(0) { $0 + $1.1.packet.bytes } }
    package var current: Bool { permit.current }

    package func attached(_ attachment: WaylandSurfaceAttachment) -> Self {
        Self(permit: permit.forAttachment(attachment), ack: ack, properties: properties)
    }

    fileprivate func request(
        _ packet: SurfacePacket, finish: @escaping @Sendable (WaylandCommitOutcome) -> Void
    ) -> Request {
        { (native: NativeClient) throws(WaylandProxyError) in
            let generation = permit.generation
            var outcome = WaylandCommitOutcome.superseded
            defer { finish(outcome) }
            guard permit.current, native.contains(generation.surface),
                generation.role.map({ native.contains($0.identity) }) ?? true
            else { return }
            outcome = .disconnected
            try ack?.apply(native)
            for (key, property) in properties {
                switch key {
                case .position(let child) where !native.contains(child): continue
                case .stacking(let child, let sibling)
                where !native.contains(child) || !native.contains(sibling): continue
                default: try property.apply(native)
                }
            }
            try packet.run(native)
            outcome = .committed
        }
    }
}

extension WaylandRenderProxy where Interface == WlSurfaceClient {
    package func submit(
        _ state: WaylandRenderState, token: UInt,
        _ body: () throws(WaylandProxyError) -> Void
    ) throws(WaylandProxyError) {
        guard session.encoding == nil else { throw .nestedTransaction }
        guard state.current, state.permit.generation.surface == identity else {
            throw .staleSurface
        }
        session.encoding = SurfacePacket(surface: identity)
        defer { session.encoding = nil }
        try body()
        try encodeCommit()
        let packet = session.encoding!
        let receive = session.receive
        let request = state.request(packet) { receive(token, .submission($0)) }
        guard session.channel.requests.append(request, bytes: state.bytes + packet.bytes, rights: 0)
        else { throw .queueFull }
    }
}
#endif
