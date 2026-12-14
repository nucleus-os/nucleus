import NucleusApp
import NucleusSynchronization
import NucleusUI

@MainActor
private final class Fixture: App {
    static weak var current: Fixture?

    init() { Self.current = self }

    var body: some Scene {
        WindowGroup("Portable") { TextField() }
    }
}

/// Model a pending browser request on the same thread as the UI. The
/// transport has no cancellation primitive and delivers its bytes late.
private final class Transport: TaskExecutor {
    private let jobs = Lock<[UnownedJob]>([])
    private let reply = Lock<CheckedContinuation<[UInt8], Never>?>(nil)
    let cancelled = Lock(false)

    func enqueue(_ job: consuming ExecutorJob) {
        let next = UnownedJob(job)
        jobs.withLock { $0.append(next) }
    }

    func step() {
        let job = jobs.withLock { queue in
            precondition(queue.count == 1)
            return queue.removeFirst()
        }
        job.runSynchronously(on: asUnownedTaskExecutor())
    }

    func receive() async -> [UInt8] {
        await withCheckedContinuation { continuation in
            reply.withLock {
                precondition($0 == nil)
                $0 = continuation
            }
        }
    }

    func deliver() {
        let continuation = reply.withLock { value in
            defer { value = nil }
            return value!
        }
        continuation.resume(returning: [1, 2, 3])
    }

    func request(_ loader: RemoteImageLoader) -> Task<Void, Never> {
        Task(executorPreference: self) {
            do {
                _ = try await loader.fetch(.init(url: "https://images.invalid/late"))
                preconditionFailure("accepted late image")
            } catch is CancellationError {
                self.cancelled.withLock { $0 = true }
            } catch {
                preconditionFailure("unexpected transport error")
            }
        }
    }
}

@MainActor
private final class Session {
    let host: InMemoryAppHost
    let scene: WindowScene
    let field: TextField
    let transport = Transport()
    var denied = false
    var requests = 0
    var frames = 0

    init() throws {
        host = InMemoryAppHost(
            clock: UIClock(
                now: { .init(rawValue: 42) },
                sleepUntil: { _ in throw CancellationError() }))
        try NucleusAppRuntime.start(Fixture.self, on: host)
        scene = host.presentedScenes[0].scene
        let window = scene.windows[0]
        field = window.contentView as! TextField
        window.setFrame(Rect(x: 0, y: 0, width: 180, height: 32))
        window.orderFront()
        scene.transition(to: .active)
        scene.makeKey(window)
        precondition(window.makeFirstResponder(field))
        scene.setFrameRequestHandler { [weak self] in self?.requests += 1 }
        field.requestFrames { [weak self] time in
            precondition(time.targetPresentationNanoseconds == 900)
            self?.frames += 1
        }
        field.setNeedsLayout()
        field.setNeedsDisplay()
        precondition(requests == 1 && frames == 0)
    }

    func advance() throws {
        precondition(Fixture.current != nil && scene.uiContext.clock.now.rawValue == 42)
        scene.receiveInput(Event(type: .keyDown, keyCode: .unknown, characters: "é"))
        precondition(field.stringValue == "é")
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: 900))
        precondition(frames == 1 && requests == 2)
        precondition(field.frame.size.width == 180)
        let tree = scene.accessibilityTree
        tree.publish()
        let id = field.accessibilityID
        precondition(tree.snapshot.nodes[id]?.value == "é")
        precondition(tree.perform(.init(target: id, action: .focus)))
        let pasteboard = scene.uiContext.services.pasteboard
        pasteboard.replaceAdapter(UnavailablePasteboardAdapter())
        field.setSelectedRange(0..<1)
        Task.immediate {
            denied = !(await field.cutSelection(to: pasteboard))
        }
        precondition(denied && field.stringValue == "é")
        let loader = RemoteImageLoader { [transport] _ in await transport.receive() }
        scene.uiContext.imageRequests.remoteImageLoader = loader
        let request = transport.request(scene.uiContext.imageRequests.remoteImageLoader!)
        scene.onActivationChange = { state in
            if state == .disconnected { request.cancel() }
        }
        transport.step()
        field.setSelectedRange(1..<1)
        field.setMarkedText("に", selectedRange: nil)
        precondition(field.hasMarkedText)
        print("focused", field.isFocused, "frames", frames, "requests", requests)
    }

    func close() {
        host.detach()
        precondition(Fixture.current == nil && scene.windows.isEmpty)
        precondition(!field.hasMarkedText && !field.isFocused && field.stringValue == "é")
        let tree = scene.accessibilityTree
        precondition(!tree.perform(.init(target: field.accessibilityID, action: .focus)))
        precondition(tree.publish().removed.contains(field.accessibilityID))
        precondition(scene.uiContext.imageRequests.remoteImageLoader == nil)
        print("detached", field.stringValue)
    }
}

@MainActor private var session: Session?
@MainActor private var retired: Transport?

#if arch(wasm32)
@_expose(wasm, "applicationTurn")
@c(applicationTurn)
#endif
@MainActor
public func applicationTurn(_ turn: Int32) {
    do {
        switch turn {
        case 0: session = try Session()
        case 1: try session!.advance()
        case 2:
            let oldID = session!.host.presentedScenes[0].request.id
            retired = session!.transport
            session!.close()
            session = try Session()
            precondition(session!.host.presentedScenes[0].request.id == oldID)
        case 3:
            retired!.deliver()
            session!.scene.receiveInput(Event(type: .keyDown, keyCode: .unknown, characters: "new"))
        case 4:
            retired!.step()
            precondition(retired!.cancelled.withLock { $0 })
            retired = nil
            precondition(session!.field.stringValue == "new" && session!.field.isFocused)
            session!.host.detach()
            print("denied cut and cancelled late fetch")
            session = nil
        default: preconditionFailure("invalid turn")
        }
    } catch {
        preconditionFailure("application turn failed: \(error)")
    }
}

#if !arch(wasm32)
@main
enum NativeApplication {
    @MainActor static func main() {
        for turn: Int32 in 0...4 { applicationTurn(turn) }
    }
}
#endif
