package import BitmeadowUI
package import UIKit

@MainActor
package final class SceneSurface: UIView {
    #if !targetEnvironment(simulator)
    override package class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    #endif
    weak var connection: UIKitConnection?
    let editor = EditorInput()
    let transfer = SceneTransfer()
    package func dragItem(at point: Point) -> NSItemProvider? { transfer.offer(at: point) }
    package func endDrag(_ result: DragCompletionOutcome) { transfer.finishSource(result) }
    package func receiveDrop(_ provider: NSItemProvider, at point: Point) async -> Bool {
        guard transfer.accept(provider, at: point) else { return false }
        return await transfer.perform(at: point)?.value == true
    }
    var elements: [AccessibilityID: SceneElement] = [:]
    var orderedElements: [SceneElement]?
    var accessibilityRoots: [AccessibilityID] = []
    var accessibilityRequested = false
    override package var accessibilityElements: [Any]? {
        get {
            if !accessibilityRequested {
                accessibilityRequested = true
                refreshAccessibility()
            }
            return orderedElements
        }
        set { super.accessibilityElements = newValue }
    }
    private var contacts: [ObjectIdentifier: (InputSequenceID, PointerButton)] = [:]
    private var routed = Set<UIKeyboardHIDUsage>()
    private let edge = UIScreenEdgePanGestureRecognizer()
    package typealias BackPreview = @MainActor (CGFloat, Bool?) -> Void
    private var back: BackPreview?
    /// The owner supplies one preview per accepted gesture. A terminal
    /// decision consumes it before invoking any application code.
    package var beginBack: (@MainActor () -> BackPreview?)? {
        didSet {
            finishBack(false)
            edge.isEnabled = beginBack != nil
        }
    }

    package var textInput: any UITextInput { editor }

    func bind() {
        guard let connection else { return }
        connection.scene.accessibilityTree.onNotificationsPending = { [weak self] in
            self?.refreshAccessibility()
        }
        isMultipleTouchEnabled = true
        transfer.attach(self)
        editor.frame = bounds
        editor.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        editor.surface = self
        addSubview(editor)
        connection.window.installTextInputAdapter(editor)
        // Let UIKit distinguish a completed tap from a pan, a cancelled
        // touch or a back gesture. The tapped control still gets its input.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutsideEditor))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        addGestureRecognizer(tap)
        keyboardLayoutGuide.followsUndockedKeyboard = true
        keyboardLayoutGuide.usesBottomSafeArea = false
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(scroll))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        addGestureRecognizer(wheel)
        edge.addTarget(self, action: #selector(edgeChanged))
        edge.edges = effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        edge.isEnabled = false
        addGestureRecognizer(edge)
        // UIKit notification constants are read on the main actor.
        for name in unsafe [
            UIAccessibility.reduceMotionStatusDidChangeNotification,
            UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            UIAccessibility.voiceOverStatusDidChangeNotification,
            UIResponder.keyboardDidChangeFrameNotification,
        ] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(environmentChanged), name: name, object: nil)
        }
    }

    @objc private func environmentChanged() {
        setNeedsLayout()
        refreshAccessibility()
    }

    package static func bottomInset(_ keyboard: CGRect, in bounds: CGRect) -> CGFloat {
        let overlap = keyboard.intersection(bounds)
        guard !overlap.isEmpty, overlap.maxY == bounds.maxY, overlap.width == bounds.width else {
            return 0
        }
        return overlap.height
    }
    var keyboardInset: CGFloat { Self.bottomInset(keyboardLayoutGuide.layoutFrame, in: bounds) }

    override package func layoutSubviews() {
        super.layoutSubviews()
        connection?.layout()
    }
    override package func didMoveToWindow() {
        super.didMoveToWindow()
        connection?.layout()
        syncFocus()
    }
    override package func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        connection?.layout()
    }

    func cancelInput() {
        finishBack(false)
        contacts.removeAll()
        routed.removeAll()
        connection?.scene.cancelInputSequences()
        editor.resignFirstResponder()
    }
    func detach() {
        transfer.detach()
        beginBack = nil
        NotificationCenter.default.removeObserver(self)
        cancelInput()
        editor.surface = nil
        connection?.window.installTextInputAdapter(nil)
        connection?.scene.accessibilityTree.onNotificationsPending = nil
        connection = nil
        elements.removeAll()
        accessibilityRoots.removeAll()
        orderedElements = nil
    }

    override package var canBecomeFirstResponder: Bool { true }
    @objc private func edgeChanged() {
        let distance = edge.translation(in: self).x * (edge.edges == .left ? 1 : -1)
        updateBack(edge.state, progress: distance / max(1, bounds.width))
    }
    package func updateBack(_ state: UIGestureRecognizer.State, progress: CGFloat) {
        guard let connection, connection.scene.activationState == .active else { return }
        switch state {
        case .began:
            guard back == nil else { return }
            if editor.client != nil {
                _ = connection.window.makeFirstResponder(nil)
                return
            }
            back = beginBack?()
        case .changed: back?(min(1, max(0, progress)), nil)
        case .ended: finishBack(progress >= 0.5)
        default: finishBack(false)
        }
    }
    private func finishBack(_ commit: Bool) {
        let operation = back
        back = nil
        operation?(commit ? 1 : 0, commit)
    }
    func syncFocus() {
        guard window != nil, connection?.scene.activationState == .active else { return }
        if editor.client != nil { editor.becomeFirstResponder() } else { becomeFirstResponder() }
    }

    @objc private func tappedOutsideEditor(_ tap: UITapGestureRecognizer) {
        dismissKeyboardIfOutsideEditor(at: tap.location(in: self))
    }

    package func dismissKeyboardIfOutsideEditor(at point: CGPoint) {
        guard let connection, connection.scene.activationState == .active,
            let client = editor.client, connection.window.firstResponder === client
        else { return }
        var view = connection.scene.hitTest(at: Point(x: point.x, y: point.y))?.view
        while let candidate = view {
            if candidate is any TextInputClient { return }
            view = candidate.superview
        }
        _ = connection.window.makeFirstResponder(nil)
    }

    override package func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, event, .touchDown)
    }
    override package func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, event, .touchMoved)
    }
    override package func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, event, .touchUp)
    }
    override package func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, event, .touchCancelled)
    }

    private func send(_ touches: Set<UITouch>, _ event: UIEvent?, _ phase: EventType) {
        for touch in touches {
            let tool: PointerTool =
                touch.type == .indirectPointer
                ? .mouse : (touch.type == .pencil ? .stylus : .finger)
            // Predicted points can change. Only confirmed samples enter gesture recognition.
            let samples = phase == .touchMoved ? event?.coalescedTouches(for: touch) ?? [] : []
            for sample in samples.isEmpty ? [touch] : samples {
                contact(
                    touch, phase: phase, tool: tool, at: sample.preciseLocation(in: self),
                    time: sample.timestamp, taps: touch.tapCount,
                    force: sample.maximumPossibleForce > 0
                        ? sample.force / sample.maximumPossibleForce : 0,
                    secondary: event?.buttonMask.contains(.secondary) == true,
                    flags: event?.modifierFlags ?? [])
            }
        }
    }

    package func contact(
        _ identity: AnyObject, phase: EventType, tool: PointerTool, at point: CGPoint,
        time: TimeInterval, taps: Int = 1, force: CGFloat = 0, secondary: Bool = false,
        flags: UIKeyModifierFlags = []
    ) {
        guard let connection, connection.scene.activationState == .active else { return }
        let key = ObjectIdentifier(identity)
        if phase == .touchDown {
            guard contacts[key] == nil else { return }
            contacts[key] = (
                InputSequenceID(rawValue: connection.nextContact), secondary ? .right : .left
            )
            connection.nextContact += 1
        }
        guard let (sequence, button) = contacts[key] else { return }
        let ending = phase == .touchUp || phase == .touchCancelled
        if ending { contacts[key] = nil }
        let type: EventType =
            switch phase {
            case _ where tool != .mouse: phase
            case .touchDown: .pointerDown
            case .touchMoved: .pointerDragged
            case .touchUp: .pointerUp
            default: .pointerCancelled
            }
        connection.scene.receiveInput(
            Event(
                type: type, modifierFlags: modifiers(flags),
                location: Point(x: point.x, y: point.y), timestampNanoseconds: UInt64(time * 1e9),
                sequenceID: sequence, button: button, activeButtons: ending ? [] : .button(button),
                pressure: force, pointerTool: tool, clickCount: taps))
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
        guard connection?.scene.activationState == .active else { return }
        let p = gesture.location(in: self)
        let type: EventType =
            switch gesture.state {
            case .began: .pointerEntered
            case .changed: .pointerMoved
            default: .pointerExited
            }
        connection?.scene.receiveInput(
            Event(type: type, location: Point(x: p.x, y: p.y), pointerTool: .mouse))
    }

    @objc private func scroll(_ gesture: UIPanGestureRecognizer) {
        guard connection?.scene.activationState == .active else { return }
        let p = gesture.location(in: self)
        let delta = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        let phase: ScrollPhase =
            switch gesture.state {
            case .began: .began
            case .changed: .changed
            case .ended: .ended
            default: .cancelled
            }
        connection?.scene.receiveInput(
            Event(
                type: .scrollWheel, location: Point(x: p.x, y: p.y),
                pointerTool: .mouse, scrollDeltaX: -delta.x, scrollDeltaY: -delta.y,
                scrollSource: .continuous, scrollPhase: phase))
    }

    private func modifiers(_ flags: UIKeyModifierFlags) -> EventModifierFlags {
        var result: EventModifierFlags = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.alternate) { result.insert(.option) }
        if flags.contains(.alphaShift) { result.insert(.capsLock) }
        if flags.contains(.numericPad) { result.insert(.numericPad) }
        return result
    }

    package func key(
        _ usage: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, text: String, down: Bool
    ) -> Bool {
        guard let scene = connection?.scene, scene.activationState == .active else { return false }
        let physical: PhysicalKey =
            switch usage.rawValue {
            case 4...29:
                PhysicalKey(rawValue: PhysicalKey.letterA.rawValue + UInt32(usage.rawValue - 4))
            case 30...39: .digit((usage.rawValue - 29) % 10)
            case 40, 88: .return
            case 41: .escape
            case 42: .delete
            case 43: .tab
            case 44: .space
            case 45: .minus
            case 46: .equal
            case 47: .leftBracket
            case 48: .rightBracket
            case 49: .backslash
            case 51: .semicolon
            case 52: .quote
            case 53: .grave
            case 54: .comma
            case 55: .period
            case 56: .slash
            case 58...69:
                PhysicalKey(rawValue: PhysicalKey.f1.rawValue + UInt32(usage.rawValue - 58))
            case 73: .insert
            case 74: .home
            case 75: .pageUp
            case 76: .forwardDelete
            case 77: .end
            case 78: .pageDown
            case 79: .rightArrow
            case 80: .leftArrow
            case 81: .downArrow
            case 82: .upArrow
            default: .unknown
            }
        if !down && routed.remove(usage) == nil { return false }
        if down, let client = editor.client, !flags.contains(.command),
            client.hasMarkedText
                || !text.isEmpty
                    && ![.tab, .escape, .leftArrow, .rightArrow, .upArrow, .downArrow].contains(
                        physical)
        {
            return false
        }
        let result = scene.receiveInput(
            Event(
                type: down ? .keyDown : .keyUp, modifierFlags: modifiers(flags),
                keyCode: physical, characters: text, isARepeat: routed.contains(usage)))
        if down && result != .notHandled { routed.insert(usage) }
        return !down || result != .notHandled
    }

    func unhandled(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        presses.filter {
            guard let k = $0.key else { return true }
            return !key(
                k.keyCode, flags: k.modifierFlags, text: k.charactersIgnoringModifiers, down: down)
        }
    }
    override package func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = unhandled(presses, down: true)
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }
    override package func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = unhandled(presses, down: false)
        if !remaining.isEmpty { super.pressesEnded(remaining, with: event) }
    }
    override package func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = unhandled(presses, down: false)
        if !remaining.isEmpty { super.pressesCancelled(remaining, with: event) }
    }
}
