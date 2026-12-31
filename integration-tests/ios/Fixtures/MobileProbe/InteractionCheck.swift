import NucleusUI
import UIKit
import UIKitHost

/// The same controls remain available after a device reports its first drawable.
@MainActor
final class InteractionPage {
    let open = Button(title: "Open")
    let field = TextField()
    let secret = TextField(isSecure: true)
    let area = TextView()
    private(set) var opens = 0
    private var controls: [View] { [field, secret, area] }

    init(root: View) {
        open.accessibilityLabel = "Open"
        field.accessibilityLabel = "Title"
        field.placeholderString = "Title"
        secret.accessibilityLabel = "Password"
        secret.placeholderString = "Password"
        area.accessibilityLabel = "Notes"
        for (i, view) in ([open] + controls).enumerated() {
            view.frame = Rect(x: 20, y: Double(150 + i * 60), width: 240, height: 50)
            view.backgroundColor = Color(0.22, 0.24, 0.30, 1)
            view.isHidden = i > 0
            root.addSubview(view)
        }
    }

    func bind(_ surface: SceneSurface) {
        open.onPress { [weak self, weak surface] _ in
            guard let self, let surface else { return }
            opens += 1
            for view in controls { view.isHidden = false }
            surface.beginBack = { [weak self, weak surface] in
                { [weak self, weak surface] progress, commit in
                    guard let self, let surface else { return }
                    for view in controls {
                        view.frame.x = 20 + (commit == nil ? progress * surface.bounds.width : 0)
                        view.isHidden = commit == true
                    }
                    if commit == true { surface.beginBack = nil }
                }
            }
        }
    }
}

#if targetEnvironment(simulator)
private final class StrokeView: View {
    var received: [Event] = []
    override func handleEvent(_ event: Event) -> EventHandling {
        received.append(event)
        return .handled
    }
}

@MainActor
func checkInteraction(_ connection: UIKitConnection) async throws {
    let surface = connection.surface
    let scene = connection.scene
    guard let root = connection.window.contentView else { throw Failure("root") }
    let page = scene.uiContext.construct { InteractionPage(root: root) }
    page.bind(surface)
    let (field, secret, area) = (page.field, page.secret, page.area)
    var count: Int { page.opens }
    func frame(_ i: UInt64) throws {
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: i * 16_666_667))
    }
    try frame(1)
    let finger = NSObject()
    let pencil = NSObject()
    let stroke = scene.uiContext.construct { StrokeView() }
    stroke.frame = Rect(x: 10, y: 60, width: 240, height: 34)
    root.addSubview(stroke)
    let start = CGPoint(x: 40, y: 70)
    surface.contact(finger, phase: .touchDown, tool: .finger, at: start, time: 0.1)
    surface.contact(pencil, phase: .touchDown, tool: .stylus, at: start, time: 0.2)
    stroke.setNeedsDisplay()
    for x in 41...43 {
        surface.contact(
            pencil, phase: .touchMoved, tool: .stylus, at: CGPoint(x: x, y: 70),
            time: Double(x) / 100, force: 0.6)
    }
    surface.contact(finger, phase: .touchCancelled, tool: .finger, at: start, time: 0.5)
    surface.contact(pencil, phase: .touchUp, tool: .stylus, at: start, time: 0.6)
    let events = stroke.received
    guard events.map(\.type) == [.touchDown, .touchDown, .touchMoved, .touchCancelled, .touchUp],
        events[0].sequenceID != events[1].sequenceID, events[3].sequenceID == events[0].sequenceID,
        events[1].sequenceID == events[2].sequenceID, events[4].sequenceID == events[1].sequenceID,
        events[2].coalescedEvents.map(\.location.x) == [31, 32],
        events[2].pointerTool == .stylus, events[2].pressure == 0.6
    else { throw Failure("contact sequence \(events.map(\.type))") }
    stroke.removeFromSuperview()
    func touch(_ phase: EventType, _ y: CGFloat, _ t: Double) {
        surface.contact(finger, phase: phase, tool: .finger, at: CGPoint(x: 60, y: y), time: t)
    }
    touch(.touchDown, 170, 1)
    touch(.touchCancelled, 170, 1.01)
    touch(.touchUp, 170, 1.02)
    guard count == 0 else { throw Failure("cancelled press") }
    touch(.touchDown, 170, 2)
    touch(.touchUp, 170, 2.01)
    guard count == 1 else { throw Failure("button touch") }
    let mouse = NSObject()
    for phase: EventType in [.touchDown, .touchUp] {
        surface.contact(mouse, phase: phase, tool: .mouse, at: CGPoint(x: 60, y: 170), time: 3)
    }
    guard count == 2 else { throw Failure("mouse press") }
    func element(_ name: String) throws -> UIAccessibilityElement {
        guard
            let e = (surface.accessibilityElements as? [UIAccessibilityElement])?.first(where: {
                $0.accessibilityLabel == name
            })
        else { throw Failure("missing element \(name)") }
        return e
    }
    let open = try element("Open")
    guard open.accessibilityActivate(), count == 3 else { throw Failure("accessibility press") }
    let originalScale = scene.uiContext.environment.textScale
    surface.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
    surface.setNeedsLayout()
    surface.layoutIfNeeded()
    guard scene.uiContext.environment.textScale > originalScale,
        scene.uiContext.environment.reducesMotion == (unsafe UIAccessibility.isReduceMotionEnabled)
    else { throw Failure("environment") }
    surface.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
    surface.setNeedsLayout()
    surface.layoutIfNeeded()
    touch(.touchDown, 230, 4)
    touch(.touchUp, 230, 4.01)
    try frame(2)
    let input = surface.textInput
    guard connection.window.firstResponder === field, (input as? UIView)?.isFirstResponder == true
    else {
        throw Failure("tap focus")
    }
    input.insertText("a🌱")
    input.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
    guard field.markedRange == 3..<4, input.markedTextRange != nil else {
        throw Failure("marked range")
    }
    let size = surface.bounds.size
    surface.bounds.size = CGSize(width: size.height, height: size.width)
    surface.layoutIfNeeded()
    input.setMarkedText("花", selectedRange: NSRange(location: 1, length: 0))
    input.unmarkText()
    guard field.stringValue == "a🌱花", !field.hasMarkedText,
        let p = input.position(from: input.beginningOfDocument, offset: 1),
        let r = input.characterRange(byExtending: p, in: .right),
        input.text(in: r) == "🌱", !input.firstRect(for: r).isEmpty
    else { throw Failure("composition across resize") }
    input.replace(r, withText: "b")
    guard field.stringValue == "ab花" else { throw Failure("replacement") }
    guard surface.key(.keyboardZ, flags: .command, text: "z", down: true),
        surface.key(.keyboardZ, flags: .command, text: "z", down: false),
        field.stringValue == "a🌱花"
    else { throw Failure("undo") }
    input.selectedTextRange = r
    input.insertText("c")
    guard field.stringValue == "ac花" else { throw Failure("selection") }
    input.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0))
    input.setMarkedText(nil, selectedRange: NSRange(location: 0, length: 0))
    guard field.stringValue == "ac花", !field.hasMarkedText else {
        throw Failure("composition cancellation")
    }
    guard try element("Password").accessibilityActivate(),
        connection.window.firstResponder === secret
    else { throw Failure("secure focus") }
    input.insertText("abc")
    input.replace(r, withText: "bad")
    guard input.isSecureTextEntry == true,
        let all = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument),
        input.text(in: all) == nil, input.offset(from: all.start, to: all.end) == 3
    else { throw Failure("secure context or stale range") }
    input.deleteBackward()
    guard input.offset(from: input.beginningOfDocument, to: input.endOfDocument) == 2 else {
        throw Failure("delete")
    }
    try frame(3)
    surface.refreshAccessibility()
    guard try element("Password").accessibilityValue == nil, try element("Open") === open else {
        throw Failure("secure semantics or unstable identity")
    }
    guard connection.window.makeFirstResponder(area) else { throw Failure("multiline focus") }
    input.insertText("one")
    input.insertText("\n")
    input.insertText("two")
    guard area.stringValue == "one\ntwo" else { throw Failure("multiline") }
    _ = connection.window.makeFirstResponder(nil)
    surface.bounds.size = size
    surface.layoutIfNeeded()
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 1000)
    guard SceneSurface.bottomInset(CGRect(x: 40, y: 420, width: 300, height: 260), in: bounds) == 0,
        SceneSurface.bottomInset(CGRect(x: 0, y: 700, width: 800, height: 400), in: bounds) == 300
    else { throw Failure("keyboard occlusion") }
    surface.updateBack(.began, progress: 0)
    surface.updateBack(.changed, progress: 0.7)
    guard field.frame.x > 20 else { throw Failure("back preview") }
    surface.bounds.size = CGSize(width: size.height, height: size.width)
    surface.layoutIfNeeded()
    surface.updateBack(.cancelled, progress: 0.7)
    surface.updateBack(.ended, progress: 1)
    guard !field.isHidden, field.frame.x == 20, field.stringValue == "ac花" else {
        throw Failure("cancelled back")
    }
    surface.updateBack(.began, progress: 0)
    surface.updateBack(.ended, progress: 1)
    guard field.isHidden, surface.beginBack == nil else { throw Failure("back commit") }
    guard open.accessibilityActivate(), count == 4, connection.window.makeFirstResponder(field)
    else { throw Failure("reopen") }
    let prior = input.selectedTextRange
    connection.replaceSurface()
    guard !open.accessibilityActivate(), count == 4, let prior,
        connection.surface.textInput.text(in: prior) == nil,
        connection.surface.textInput.text(in: r) == nil
    else { throw Failure("retired action or range") }
    connection.surface.textInput.insertText("d")
    guard field.stringValue.contains("d") else { throw Failure("replacement focus") }
}
#endif
