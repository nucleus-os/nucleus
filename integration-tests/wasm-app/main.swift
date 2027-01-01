import BitmeadowApp
import BitmeadowSynchronization
import BitmeadowUI
#if arch(wasm32)
import JavaScriptEventLoop
import JavaScriptKit
#endif

@main
@MainActor
private final class Fixture: App {
    static weak var current: Fixture?

    init() { Self.current = self }

    var body: some Scene {
        WindowGroup("Portable") {
            let root = View(grid: LayoutGrid(columns: [.fraction(1)], rows: [.fraction(1)]))
            let row = View(flow: .row)
            row.addArrangedSubview(TextField().grow(1).basis(0))
            root.addArrangedSubview(row)
            return root
        }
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
private final class Clipboard: PasteboardAdapter {
    var reply: CheckedContinuation<String?, Never>?

    func readString() async throws(PasteboardFailure) -> String? {
        guard !Task.isCancelled else { throw .cancelled }
        return await withCheckedContinuation { continuation in
            precondition(reply == nil)
            reply = continuation
            #if arch(wasm32)
            let callback = JSOneshotClosure { [weak self] args in
                self?.deliver(args.first?.string)
                return .undefined
            }
            self.callback = callback
            _ = JSObject.global.fixtureHost.object!.beginRead!(callback)
            #endif
        }
    }

    func writeString(_ string: String) async throws(PasteboardFailure) { throw .unavailable }
    func clear() async throws(PasteboardFailure) { throw .unavailable }
    #if arch(wasm32)
    private var callback: JSOneshotClosure?
    #endif

    func shutdown() {
        #if arch(wasm32)
        if let callback {
            _ = JSObject.global.fixtureHost.object!.cancelRead!(callback)
            callback.release()
        }
        #endif
        deliver(nil)
    }

    func deliver(_ text: String?) {
        #if arch(wasm32)
        callback = nil
        #endif
        let pending = reply
        reply = nil
        pending?.resume(returning: text)
    }
}

@MainActor
private final class Session {
    private weak var application: Fixture?
    let clipboard = Clipboard()
    var pasted: Bool?
    var pasteTask: Task<Void, Never>?
    private var timestamp: UInt64?
    let host: InMemoryAppHost
    let scene: WindowScene
    let field: TextField
    let transport = Transport()
    var denied = false
    var requests = 0
    var frames = 0

    init<A: App>(_ app: A.Type, slot: Int = 0) throws {
        host = InMemoryAppHost(
            clock: UIClock(
                now: { .init(rawValue: 42) },
                sleepUntil: { _ in throw CancellationError() }))
        try BitmeadowAppRuntime.start(app, on: host)
        application = Fixture.current
        precondition(application != nil)
        scene = host.presentedScenes[0].scene
        scene.uiContext.construct {
            let row = View(flow: .row, gap: 0.5)
            let cell = View()
            cell.layoutStyle.width = .percent(0.5)
            let tail = View()
            row.replaceArrangedSubviews(with: [cell, tail])
            row.arrange(in: Rect(x: 0, y: 0, width: 101.5, height: 16))
            precondition(tail.frame.origin.x == 51.25)
            cell.layoutStyle.width = .percent(0.25)
            row.layoutIfNeeded()
            precondition(tail.layoutResult?.frame.x == 25.875)
            precondition(tail.frame.origin.x == 25.875)
        }
        let window = scene.windows[0]
        field = window.contentView!.arrangedSubviews[0].arrangedSubviews[0] as! TextField
        window.setFrame(Rect(x: 0, y: 0, width: 180, height: 32))
        window.orderFront()
        scene.transition(to: .active)
        scene.makeKey(window)
        precondition(window.makeFirstResponder(field))
        scene.setFrameRequestHandler { [weak self] in
            guard let self else { return }
            requests += 1
            #if arch(wasm32)
            _ = JSObject.global.fixtureHost.object!.requestFrame!(slot)
            #endif
        }
        field.requestFrames { [weak self] time in
            precondition(time.targetPresentationNanoseconds == self?.timestamp)
            self?.frames += 1
        }
        field.setNeedsLayout()
        field.setNeedsDisplay()
        precondition(requests == 1 && frames == 0)
    }

    func beginPaste() {
        scene.uiContext.services.pasteboard.replaceAdapter(clipboard)
        pasteTask = Task.immediate { pasted = await field.paste() }
        precondition(clipboard.reply != nil && pasted == nil)
    }

    func recordFrame(_ milliseconds: Double) throws {
        guard milliseconds.isFinite, milliseconds >= 0,
            let time = UInt64(exactly: (milliseconds * 1_000_000).rounded(.down))
        else { preconditionFailure("invalid animation timestamp") }
        timestamp = time
        let frame = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
        precondition(frame.published.visualContent.count == 1)
        precondition(frame.published.visualContent[0].visible)
        precondition(frames == 1 && requests == 2)
    }

    func advance(_ milliseconds: Double) throws {
        precondition(application != nil && scene.uiContext.clock.now.rawValue == 42)
        scene.receiveInput(Event(type: .keyDown, keyCode: .unknown, characters: "é"))
        precondition(field.stringValue == "é")
        try recordFrame(milliseconds)
        precondition(field.frame.size.width == 224)
        let root = scene.windows[0].contentView!
        precondition(root.hitTest(Point(x: 223.75, y: 16)) === field)
        precondition(root.hitTest(Point(x: 224.25, y: 16)) == nil)
        let tree = scene.accessibilityTree
        tree.publish()
        let id = field.accessibilityID
        let original = tree.snapshot
        precondition(original.nodes[id]?.value == "é")
        field.accessibilityLabel = "Edited title"
        let edit = tree.publish()
        precondition(
            edit.inserted.isEmpty && edit.removed.isEmpty && edit.updated.map(\.id) == [id])
        precondition(edit.updated.first?.label == "Edited title")
        precondition(original.nodes[id]?.label != "Edited title")
        field.postAccessibilityAnnouncement("Ready")
        let speech = tree.publish()
        precondition(speech.inserted.isEmpty && speech.updated.isEmpty && speech.removed.isEmpty)
        precondition(speech.notifications.map(\.announcement) == ["Ready"])
        precondition(tree.publish().isEmpty)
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
        beginPaste()
        field.setMarkedText("に", selectedRange: nil)
        precondition(field.hasMarkedText)
        print("focused", field.isFocused, "frames", frames, "requests", requests)
    }

    func close() {
        host.detach()
        precondition(application == nil && scene.windows.isEmpty)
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
@MainActor private weak var previous: Session?

#if arch(wasm32)
@MainActor private var peer: Session?
@MainActor private weak var lastPeer: Session?

// Each host owns an independent application, even when both allocate
// the same scene number. The browser adapter owns the DOM generation.
@_expose(wasm, "mountPeer")
@c(mountPeer)
@MainActor
func mountPeer() {
    precondition(peer == nil && lastPeer == nil)
    let other = try! Session(Fixture.self, slot: 1)
    precondition(other.scene !== session!.scene)
    precondition(
        other.host.presentedScenes[0].request.id == session!.host.presentedScenes[0].request.id)
    peer = other
}

@_expose(wasm, "peerInput")
@c(peerInput)
@MainActor
func peerInput() {
    peer!.scene.receiveInput(Event(type: .keyDown, keyCode: .unknown, characters: "x"))
}

@_expose(wasm, "peerFrame")
@c(peerFrame)
@MainActor
func peerFrame(_ time: Double) {
    precondition(peer!.field.stringValue == "x" && peer!.field.isFocused)
    precondition(session!.field.stringValue.isEmpty && session!.frames == 0)
    try! peer!.recordFrame(time)
}

@_expose(wasm, "detachPeer")
@c(detachPeer)
@MainActor
func detachPeer() {
    lastPeer = peer
    peer!.host.detach()
    peer = nil
    precondition(lastPeer == nil)
}

@_expose(wasm, "exerciseJobs")
@c(exerciseJobs)
@MainActor
func exerciseJobs() {
    let early = Task { try await Clipboard().readString() }
    early.cancel()
    Task {
        do {
            _ = try await early.value
            preconditionFailure("cancelled read ran")
        } catch {
            precondition(error as? PasteboardFailure == .cancelled)
        }
        let driver = JSObject.global.fixtureHost.object!
        // Reentry must see a fully installed continuation. Complete the
        // operation before the provider registration call itself returns.
        let result = await withCheckedContinuation { (reply: CheckedContinuation<Int, Never>) in
            let callback = JSOneshotClosure { arguments in
                precondition(arguments.first?.number == 17)
                reply.resume(returning: 17)
                return .undefined
            }
            _ = driver.reenter!(callback)
        }
        precondition(result == 17)
        do {
            _ = try await JSPromise.reject("denied").value()
            preconditionFailure("expected a rejected promise")
        } catch {
            precondition((error as? JSException)?.thrownValue.string == "denied")
        }
        // A promise chain can refill the microtask queue forever. Bound the
        // producer too, even when a virtual clock stands still during a drain.
        for batch in 0..<16 {
            for index in 0..<16 {
                let value = try! await JSPromise.resolve(index).value()
                precondition(value.number == Double(index))
            }
            let turn = driver.yieldTurn!(batch).object!
            _ = try! await JSPromise(unsafelyWrapping: turn).value()
        }
        _ = driver.finished!()
    }
}

#endif

#if arch(wasm32)
@_expose(wasm, "applicationTurn")
@c(applicationTurn)
#endif
@MainActor
public func applicationTurn(_ turn: Int32, _ milliseconds: Double) {
    do {
        switch turn {
        case 0:
            session!.scene.transition(to: .background)
            precondition(session!.scene.keyWindow == nil && session!.frames == 0)
        case 1:
            let current = session!
            precondition(current.frames == 0 && current.requests == 1)
            current.scene.transition(to: .active)
            let window = current.scene.windows[0]
            window.setFrame(Rect(x: 0, y: 0, width: 224, height: 32))
            current.scene.makeKey(window)
            precondition(window.makeFirstResponder(current.field))
            try current.advance(milliseconds)
        case 2:
            let oldID = session!.host.presentedScenes[0].request.id
            retired = session!.transport
            previous = session
            session!.close()
            session = try Session(Fixture.self)
            precondition(session!.host.presentedScenes[0].request.id == oldID)
        case 3:
            precondition(previous == nil)
            retired!.deliver()
            session!.scene.receiveInput(Event(type: .keyDown, keyCode: .unknown, characters: "new"))
            session!.beginPaste()
        case 4:
            retired!.step()
            precondition(retired!.cancelled.withLock { $0 })
            retired = nil
            precondition(session!.field.stringValue == "new" && session!.field.isFocused)
            #if !arch(wasm32)
            session!.clipboard.deliver("é")
            #endif
        case 5:
            precondition(session!.pasted == true, "main actor did not resume paste")
            precondition(session!.field.stringValue == "newé")
            try session!.recordFrame(milliseconds)
            let tree = session!.scene.accessibilityTree
            tree.publish()
            precondition(tree.snapshot.nodes[session!.field.accessibilityID]?.value == "newé")
            print("resumed", session!.field.stringValue)
            session!.host.detach()
            print("denied cut and cancelled late fetch")
            session = nil
        default: preconditionFailure("invalid turn")
        }
    } catch {
        preconditionFailure("application turn failed: \(error)")
    }
}

// Supply the entry from this fixture's assembly, keeping the App declaration
// independent of the platform and its event loop.
extension App {
    #if arch(wasm32)
    static func main() throws {
        JavaScriptEventLoop.installGlobalExecutor()
        JavaScriptEventLoop.shared.yieldInterval = .milliseconds(4)
        session = try Session(Self.self)
    }
    #else
    static func main() async throws {
        session = try Session(Self.self)
        for turn: Int32 in 0...2 { applicationTurn(turn, 16) }
        await previous?.pasteTask?.value
        applicationTurn(3, 0)
        applicationTurn(4, 0)
        await session!.pasteTask?.value
        applicationTurn(5, 32)
    }
    #endif
}
