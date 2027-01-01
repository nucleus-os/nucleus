#if os(Linux)
import Glibc
import BitmeadowPresentation
import BitmeadowSynchronization
import BitmeadowWindowClientWayland
import Testing
import WaylandClient
import WaylandClientDispatch

@MainActor
private final class BufferReceiver: WlBufferEvents {
    let use: BitmeadowSurfaceUse
    var releases = 0

    init(_ use: BitmeadowSurfaceUse) { self.use = use }

    func release(_ proxy: WaylandBorrowedProxy<WlBufferClient>) {
        if use.receiveRelease(bufferID: proxy.identity, point: use.releasePoint) {
            releases += 1
            use.finishRelease(.signalled)
        }
    }
}

@MainActor
@Suite struct SurfaceOutcomeTests {
    @Test(arguments: [false, true])
    func feedbackAndReleaseSettleOnlyTheirOwnAttachment(releaseFirst: Bool) throws {
        var sockets: [Int32] = [-1, -1]
        try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
        defer { close(sockets[0]) }
        let client = try #require(WaylandConnection(fd: sockets[1]))
        let registry = try client.getRegistry()
        let presentation = try registry.bind(name: 1, version: 1, as: WpPresentationClient.self)
        let compositor = try registry.bind(name: 2, version: 5, as: WlCompositorClient.self)

        let deliveries = Lock<[(UInt, WaylandRenderEvent)]>([])
        var clocks: [UInt: BitmeadowSurfaceFrameClock] = [:]
        func endpoint(_ surface: WaylandProxy<WlSurfaceClient>) -> WaylandRenderEndpoint {
            WaylandRenderEndpoint(surface: .init(surface)) { id, event in
                deliveries.withLock { $0.append((id, event)) }
            }
        }

        func readWords(_ count: Int) throws -> [UInt32] {
            var words = [UInt32](repeating: 0, count: count)
            var offset = 0
            while offset < count * 4 {
                var interest = pollfd(fd: sockets[0], events: Int16(POLLIN), revents: 0)
                try #require(unsafe poll(&interest, 1, 5000) > 0)
                let received = words.withUnsafeMutableBytes { buffer in
                    unsafe recv(
                        sockets[0], buffer.baseAddress!.advanced(by: offset), buffer.count - offset,
                        Int32(MSG_DONTWAIT))
                }
                try #require(received > 0)
                offset += received
            }
            return words
        }

        // Feed real libwayland events. The trailing sync proves delivery
        // without depending on how the socket split or combined reads.
        func exchange(_ events: [UInt32]) throws -> [[UInt32]] {
            let barrier = try client.synchronize()
            var requests: [[UInt32]] = []
            for _ in 0..<64 {
                let header = try readWords(2)
                let count = Int(header[1] >> 16) / 4
                try #require(count >= 2)
                let body = try readWords(count - 2)
                if header[0] == 1 && header[1] & 65535 == 0 {
                    let replies = events + [body[0], 12 << 16, 0]
                    let sent = replies.withUnsafeBytes {
                        unsafe write(sockets[0], $0.baseAddress, $0.count)
                    }
                    try #require(sent == replies.count * 4)
                    while barrier.result == .pending {
                        var interest = pollfd(fd: client.eventFD, events: Int16(POLLIN), revents: 0)
                        try #require(unsafe poll(&interest, 1, 5000) > 0)
                        try #require(client.dispatchEvents() >= 0)
                    }
                    try #require(barrier.result == .completed)
                    let batch = deliveries.withLock { current in
                        defer { current.removeAll() }
                        return current
                    }
                    for (id, event) in batch {
                        if case .submission = event {
                            clocks[id]?.receive(id, event)
                        } else {
                            for clock in clocks.values { clock.receive(id, event) }
                        }
                    }
                    return requests
                }
                requests.append([header[0], header[1] & 65535] + body)
            }
            throw WaylandProxyError.queueFull
        }

        let surface = try compositor.createSurface()
        let buffer = try registry.bind(name: 3, version: 1, as: WlBufferClient.self)
        let clockEndpoint = endpoint(surface)
        // A failed allocation must leave no partial object on the wire.
        let dmaBuf = try registry.bind(name: 4, version: 3, as: ZwpLinuxDmabufV1Client.self)
        let allocator = clockEndpoint.borrow(.init(dmaBuf))
        _ = try exchange([])
        do {
            try clockEndpoint.createBuffer { () throws(WaylandProxyError) -> Void in
                let params = try allocator.createParams()
                try params.destroy()
                throw .queueFull
            }
            Issue.record("aborted setup succeeded")
        } catch {
            #expect(error == .queueFull)
        }
        let aborted = try exchange([])
        #expect(aborted.isEmpty)
        try clockEndpoint.createBuffer { () throws(WaylandProxyError) -> Void in
            let params = try allocator.createParams()
            try params.destroy()
        }
        let setup = try exchange([])
        try #require(setup.count == 2)
        #expect(setup[0].first == dmaBuf.wireID)
        #expect(setup[1].first == setup[0].last)
        let clock = BitmeadowSurfaceFrameClock(
            surface: clockEndpoint.borrow(.init(surface)),
            presentation: clockEndpoint.borrow(.init(presentation)))
        clocks[surface.identity] = clock
        let use = BitmeadowSurfaceUse(bufferID: buffer.identity, releasePoint: 2)
        var heard: [(feedback: BitmeadowSurfaceUse.Feedback, presented: UInt64?)] = []
        use.onFeedback = { heard.append(($0, $1)) }
        let receiver = BufferReceiver(use)
        try buffer.installListener(receiver)
        var results: [WaylandCommitOutcome] = []
        try clock.commit(
            try #require(surface.renderState), use: use, target: FrameTarget.immediate(0),
            completion: { results.append($0) }
        ) { () throws(WaylandProxyError) in
            try clock.surface.attach(buffer: clockEndpoint.borrow(.init(buffer)), x: 0, y: 0)
        }
        let wire = try exchange([])
        let surfaceID = try #require(surface.wireID)
        let bufferID = try #require(buffer.wireID)
        let presentationID = try #require(presentation.wireID)
        let callback = try #require(wire.first { $0[0] == surfaceID && $0[1] == 3 }?.last)
        let feedback = try #require(wire.first { $0[0] == presentationID && $0[1] == 1 }?.last)
        #expect(results == [.committed])
        #expect(!clock.ready)
        _ = try exchange([callback, 12 << 16, 1])
        #expect(clock.ready)
        #expect(use.feedback == nil && use.release == nil)
        let released: [UInt32] = [bufferID, 8 << 16]
        let discarded: [UInt32] = [feedback, 8 << 16 | 2]
        let presented: [UInt32] = [feedback, 36 << 16 | 1, 0, 1, 0, 16_666_667, 0, 1, 1]
        _ = try exchange(releaseFirst ? released : discarded)
        #expect((use.release != nil) == releaseFirst)
        #expect((use.feedback != nil) != releaseFirst)

        // Replace the surface while the old use still has one obligation.
        surface.revokeSurface()
        let replacement = try compositor.createSurface()
        let nextEndpoint = endpoint(replacement)
        let next = BitmeadowSurfaceFrameClock(
            surface: nextEndpoint.borrow(.init(replacement)),
            presentation: nextEndpoint.borrow(.init(presentation)))
        clocks[replacement.identity] = next
        let nextBuffer = try registry.bind(name: 4, version: 1, as: WlBufferClient.self)
        let nextUse = BitmeadowSurfaceUse(bufferID: nextBuffer.identity, releasePoint: 4)
        let nextReceiver = BufferReceiver(nextUse)
        try nextBuffer.installListener(nextReceiver)
        var nextResults: [WaylandCommitOutcome] = []
        try next.commit(
            try #require(replacement.renderState), use: nextUse, target: FrameTarget.immediate(0),
            completion: { nextResults.append($0) }
        ) { () throws(WaylandProxyError) in
            try next.surface.attach(buffer: nextEndpoint.borrow(.init(nextBuffer)), x: 0, y: 0)
        }
        _ = try exchange([])
        #expect(nextResults == [.committed])
        #expect(!nextUse.receiveRelease(bufferID: nextBuffer.identity, point: 2))
        #expect(!nextUse.receiveRelease(bufferID: buffer.identity, point: 4))
        _ = try exchange(releaseFirst ? presented : released)
        #expect(use.feedback == (releaseFirst ? .presented : .discarded))
        #expect(use.release == .signalled)
        #expect(receiver.releases == 1)
        #expect(next.grid.lastPresentation == nil)
        #expect(nextUse.feedback == nil && nextUse.release == nil)
        #expect(results == [.committed])
        clock.disarm()
        #expect(use.feedback == (releaseFirst ? .presented : .discarded))
        // Its listener hears it once, with the compositor's time if it showed.
        #expect(heard.map(\.feedback) == [releaseFirst ? .presented : .discarded])
        #expect(heard.map(\.presented) == [releaseFirst ? 1_000_000_000 : nil])
        next.disarm()
        #expect(nextUse.feedback == .cancelled)
        #expect(nextUse.release == nil)
        let nextID = try #require(nextBuffer.wireID)
        _ = try exchange([nextID, 8 << 16])
        #expect(nextUse.release == .signalled)
        #expect(nextReceiver.releases == 1)
        #expect(!nextUse.receiveRelease(bufferID: nextBuffer.identity, point: 4))
        #expect(nextResults == [.committed])
    }
}
#endif
