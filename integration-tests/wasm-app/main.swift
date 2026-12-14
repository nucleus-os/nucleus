import NucleusApp
import NucleusUI

@MainActor
private final class Fixture: App {
    static weak var current: Fixture?

    init() { Self.current = self }

    var body: some Scene {
        WindowGroup("Portable") { TextField() }
    }
}

@MainActor
private final class Session {
    let host: InMemoryAppHost
    let scene: WindowScene
    let field: TextField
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
        print("detached", field.stringValue)
    }
}

@MainActor private var session: Session?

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
            session!.close()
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
        for turn: Int32 in 0...2 { applicationTurn(turn) }
    }
}
#endif
