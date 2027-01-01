import Glibc
import LinuxReactor
import CompositorWaylandRuntime
import RenderServerRuntime
import RenderServerTestSupport

private let nonblockingSocket: Int32 = 0o4000

@main
struct BitmeadowRenderServerThreadSanitizerHarness {
    @MainActor
    static func main() {
        LinuxMainRunLoop.run {
            do {
                try await stressRenderWake()
            } catch {
                fatalError("the reactor failed under render wakes: \(error)")
            }
            stressWaylandClientAndRouterTeardown()
            return 0
        }
    }

    @MainActor
    private static func stressRenderWake() async throws {
        let reactor = try LinuxHostReactor(queueDepth: 16)
        let sink = CompositorRenderWakeSink { reactor.wake() }
        for _ in 0..<64 {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<8 {
                    group.addTask {
                        for _ in 0..<256 { sink.signalRenderWork() }
                    }
                }
            }
            let batch = try await reactor.wait(interests: [], timeoutNanoseconds: 1_000_000_000)
            precondition(batch.wasExplicitlyWoken && sink.drain())
            precondition(!sink.drain())
        }
        precondition(reactor.metrics.explicitWakeRequests == 64)

        // A turn already in progress can claim demand before the reactor
        // reads its wake. A publication during service must survive that read.
        sink.signalRenderWork()
        precondition(sink.drain())
        await Task.detached { sink.signalRenderWork() }.value
        let next = try await reactor.wait(interests: [], timeoutNanoseconds: 1_000_000_000)
        MainActor.preconditionIsolated()
        precondition(next.wasExplicitlyWoken && sink.drain())
        precondition(!sink.drain() && reactor.metrics.explicitWakeRequests == 66)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<2_048 { sink.signalRenderWork() }
                }
            }
            sink.shutdown()
            reactor.shutdown()
        }
        let requests = reactor.metrics.explicitWakeRequests
        sink.signalRenderWork()
        precondition(!sink.drain() && reactor.metrics.explicitWakeRequests == requests)
    }

    @MainActor
    private static func stressWaylandClientAndRouterTeardown() {
        for _ in 0..<256 {
            guard let fixture = WaylandRouterTestFixture() else {
                fatalError("failed to construct Wayland router fixture")
            }
            var sockets: [Int32] = [-1, -1]
            let socketPairCreated =
                unsafe socketpair(
                    AF_UNIX,
                    Int32(SOCK_STREAM.rawValue) | nonblockingSocket,
                    0,
                    &sockets) == 0
            precondition(socketPairCreated)
            guard
                fixture.runtime.attachClient(
                    fileDescriptor: sockets[0])
            else {
                close(sockets[1])
                fatalError("failed to attach in-process Wayland client")
            }

            // wl_display.get_registry(new_id=2). This creates a real wl_registry
            // resource, invokes every registered global's advertisement callback,
            // and then destroys the complete client resource graph on disconnect.
            var request: [UInt8] = []
            appendWord(1, to: &request)
            appendWord((12 << 16) | 1, to: &request)
            appendWord(2, to: &request)
            let written = request.withUnsafeBytes {
                unsafe write(sockets[1], $0.baseAddress, $0.count)
            }
            precondition(written == request.count)
            fixture.runtime.dispatchClientsNonBlocking()

            var events = [UInt8](repeating: 0, count: 32 * 1_024)
            _ = events.withUnsafeMutableBytes {
                unsafe read(sockets[1], $0.baseAddress, $0.count)
            }
            close(sockets[1])
            fixture.runtime.dispatchClientsNonBlocking()
        }
    }

    private static func appendWord(
        _ value: UInt32,
        to bytes: inout [UInt8]
    ) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
