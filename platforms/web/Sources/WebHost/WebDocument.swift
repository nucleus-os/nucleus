import JavaScriptEventLoop
import JavaScriptKit
import BitmeadowUI

@MainActor
final class BrowserPasteboard: PasteboardAdapter {
    private var binding: JSObject?

    init(_ binding: JSObject) { self.binding = binding }

    func readString() async throws(PasteboardFailure) -> String? {
        try await perform("read", "")
    }

    func writeString(_ string: String) async throws(PasteboardFailure) {
        _ = try await perform("write", string)
    }

    // Browser clipboard writes cannot remove every representation.
    func clear() async throws(PasteboardFailure) { throw .unavailable }

    func shutdown() { binding = nil }

    private func perform(_ operation: String, _ text: String) async throws(PasteboardFailure)
        -> String?
    {
        guard !Task.isCancelled, let document = binding,
            let request = document.clipboard!(operation, text).object
        else { throw .cancelled }
        let response: JSValue
        do {
            response = try await JSPromise(unsafelyWrapping: request).value()
        } catch {
            throw .transport("Clipboard request failed")
        }
        guard binding != nil, !Task.isCancelled else { throw .cancelled }
        switch response.object?.status.string {
        case "ok": return response.object?.value.string
        case "unsupported": throw .unavailable
        case "cancelled": throw .cancelled
        case "denied": throw .transport("Clipboard permission denied")
        default: throw .transport("Clipboard request failed")
        }
    }
}

// Only the mutable semantic delta crosses into the document. Stable IDs
// address actions against the latest publication, including after resize.
@MainActor
final class WebDocument {
    let binding: JSObject
    private var targets: [String: AccessibilityID] = [:]
    private var roots: [AccessibilityID] = []

    init(_ binding: JSObject) { self.binding = binding }

    private static let positions: [String: PhysicalKey] = [
        "Enter": .return, "NumpadEnter": .return, "Escape": .escape, "Space": .space,
        "Backspace": .delete, "Delete": .forwardDelete, "Insert": .insert, "Tab": .tab,
        "ArrowLeft": .leftArrow, "ArrowRight": .rightArrow, "ArrowUp": .upArrow,
        "ArrowDown": .downArrow, "Home": .home, "End": .end, "PageUp": .pageUp,
        "PageDown": .pageDown, "Minus": .minus, "Equal": .equal, "Backquote": .grave,
        "BracketLeft": .leftBracket, "BracketRight": .rightBracket, "Backslash": .backslash,
        "Semicolon": .semicolon, "Quote": .quote, "Comma": .comma, "Period": .period,
        "Slash": .slash,
    ]

    static func position(_ code: String) -> PhysicalKey {
        if let key = positions[code] { return key }
        if code.hasPrefix("Key"), code.utf8.count == 4, let ascii = code.utf8.last,
            (65...90).contains(ascii)
        {
            return PhysicalKey(rawValue: PhysicalKey.letterA.rawValue + UInt32(ascii - 65))
        }
        if code.hasPrefix("Digit"), code.utf8.count == 6, let n = code.last?.wholeNumberValue {
            return .digit(n)
        }
        if code.hasPrefix("F"), let n = UInt32(code.dropFirst()), (1...12).contains(n) {
            return PhysicalKey(rawValue: PhysicalKey.f1.rawValue + n - 1)
        }
        return .unknown
    }

    func publish(_ scene: WindowScene) {
        let document = binding
        let tree = scene.accessibilityTree
        let update = tree.publish()
        var lists: Set<AccessibilityID> = []
        for id in update.removed {
            targets[id.pathComponent] = nil
            _ = document.removeNode!(id.pathComponent)
        }
        for node in update.inserted + update.updated {
            let id = node.id.pathComponent
            targets[id] = node.id
            if node.role == .listItem, let parent = node.parentID {
                lists.insert(parent)
                continue
            }
            if node.role == .list { lists.insert(node.id) }
            let frame = node.frameInScene
            let secure = node.state.contains(.secure)
            _ = document.project!(
                id, node.role.rawValue, secure ? "" : node.label ?? "",
                node.state.contains(.focused),
                node.state.contains(.enabled), secure, frame.origin.x, frame.origin.y,
                frame.size.width, frame.size.height)
            if node.liveRegion != .off { _ = document.live!(id, node.liveRegion.rawValue) }
            if node.role == .textField, !node.state.contains(.focused), !secure {
                _ = document.syncEditor!(id, node.value ?? "", 0, 0)
            }
        }
        // The snapshot holds a list's items around its viewport and the
        // focused one. Only intersecting options and the active selection
        // need mounted DOM descendants.
        for list in lists {
            guard let parent = tree.node(for: list), parent.role == .list else { continue }
            let bounds = parent.frameInScene
            let key = list.pathComponent
            var visible: [String] = []
            for child in parent.childIDs {
                guard let item = tree.node(for: child), item.role == .listItem,
                    let index = item.itemIndex,
                    !item.state.contains(.secure)
                else { continue }
                let selected = item.state.contains(.selected)
                let frame = item.frameInScene
                let top = frame.origin.y - bounds.origin.y
                guard selected || (top < bounds.size.height && top + frame.size.height > 0) else {
                    continue
                }
                visible.append(child.pathComponent)
                _ = document.option!(
                    key, child.pathComponent, item.label ?? "", selected,
                    index + 1, parent.itemCount ?? 0, top, frame.size.height)
            }
            _ = document.options!(key, visible.joined(separator: " "))
        }
        if roots != update.rootIDs || !update.inserted.isEmpty || !update.removed.isEmpty
            || update.notifications.contains(where: { $0.kind == .structure })
        {
            roots = update.rootIDs
            var order: [String] = []
            func visit(_ id: AccessibilityID) {
                guard let node = tree.node(for: id) else { return }
                order.append(id.pathComponent)
                if node.role == .list { return }
                for child in node.childIDs { visit(child) }
            }
            for root in roots { visit(root) }
            _ = document.order!(order.joined(separator: " "))
        }
        syncEditor(scene, focus: false)
    }

    private func syncEditor(_ scene: WindowScene, focus: Bool) {
        if let field = scene.windows.first?.textInputContext.activeClient as? TextField,
            !field.isSecure, !field.hasMarkedText
        {
            let document = binding
            let selection = field.model.selection
            let range = selection.range
            _ = document.syncEditor!(
                field.accessibilityID.pathComponent, field.stringValue, range.lowerBound,
                range.upperBound, selection.head < selection.anchor, focus)
        }
    }
}

extension WebDocument {
    func receive(in scene: WindowScene) {
        guard let event = binding.current.object,
            let kind = event.kind.string
        else { return }
        if kind == "fullscreen" {
            scene.windows.first?.confirmFullScreen(event.active.boolean == true)
            return
        }
        if kind == "environment" {
            scene.uiContext.updateEnvironment(
                UIEnvironment(
                    reducesMotion: event.reduced.boolean == true,
                    textScale: event.scale.number ?? 1))
            return
        }
        if kind == "background" || kind == "active" {
            scene.transition(to: kind == "active" ? .active : .background)
            if kind == "active" { scene.windows.first?.makeKey() }
            return
        }
        if kind == "keydown" || kind == "keyup" {
            var flags: EventModifierFlags = []
            if event.shift.boolean == true { flags.insert(.shift) }
            if event.ctrl.boolean == true { flags.insert(.control) }
            if event.alt.boolean == true { flags.insert(.option) }
            if event.meta.boolean == true { flags.insert(.command) }
            let key = Event(
                type: kind == "keydown" ? .keyDown : .keyUp, modifierFlags: flags,
                timestampNanoseconds: UInt64(event.time.number! * 1_000_000),
                keyCode: WebDocument.position(event.code.string ?? ""),
                characters: event.key.string.flatMap { $0.count == 1 ? $0 : nil })
            event.handled = .boolean(scene.dispatchEvent(key) != .notHandled)
            return
        }
        if kind.hasPrefix("pointer") {
            let touch = event.tool.string == "touch"
            let pressed = event.pressed.boolean == true
            let type: EventType
            switch kind {
            case "pointerdown": type = touch ? .touchDown : .pointerDown
            case "pointermove":
                type = touch ? .touchMoved : (pressed ? .pointerDragged : .pointerMoved)
            case "pointerup": type = touch ? .touchUp : .pointerUp
            case "pointerleave": type = .pointerExited
            case "pointercancel": type = touch ? .touchCancelled : .pointerCancelled
            default: return
            }
            scene.receiveInput(
                Event(
                    type: type, location: Point(x: event.x.number!, y: event.y.number!),
                    timestampNanoseconds: UInt64(event.time.number! * 1_000_000),
                    sequenceID: touch ? .init(rawValue: UInt64(event.id.number!)) : .primaryPointer,
                    activeButtons: pressed ? .left : [], pressure: event.pressure.number!,
                    pointerTool: touch ? .finger : (event.tool.string == "pen" ? .stylus : .mouse),
                    clickCount: 1))
            // The browser can deliver text before the next render turn. Focus
            // the mounted editor during the gesture, with Swift's new selection.
            if kind == "pointerdown" || kind == "pointerup" {
                syncEditor(scene, focus: true)
            }
            return
        }
        if kind == "wheel" {
            scene.receiveInput(
                Event(
                    type: .scrollWheel, location: Point(x: event.x.number!, y: event.y.number!),
                    timestampNanoseconds: UInt64(event.time.number! * 1_000_000),
                    scrollDeltaX: event.dx.number!, scrollDeltaY: event.dy.number!,
                    scrollSource: event.lines.boolean! ? .wheel : .continuous))
            return
        }
        guard let id = event.target.string.flatMap({ targets[$0] }) else { return }
        if let action = AccessibilityAction(rawValue: kind) {
            scene.accessibilityTree.perform(.init(target: id, action: action))
            // Keyup can publish the DOM selection before the next frame.
            // Restore text and selection together before returning to JS.
            if action == .undo || action == .redo {
                syncEditor(scene, focus: false)
            }
            return
        }
        guard let field = scene.windows.first?.textInputContext.activeClient as? TextField,
            field.accessibilityID == id, !field.isSecure
        else { return }
        switch kind {
        case "selection":
            let start = Int(event.start.number!)
            let end = Int(event.end.number!)
            guard start >= 0, start <= end, end <= field.stringValue.utf16.count else { return }
            if event.composing.boolean == true {
                // Chromium publishes the preedit selection after compositionupdate.
                // Ignore offsets that do not fit the current marked text.
                guard let marked = field.markedRange, start >= marked.lowerBound,
                    end <= marked.upperBound,
                    event.length.number == Double(field.stringValue.utf16.count)
                else { return }
            }
            // A selection echo from projecting focus must not advance the
            // editor generation and invalidate a suspended paste.
            let backwards = event.backwards.boolean == true
            let anchor = backwards ? end : start
            let head = backwards ? start : end
            if field.model.selection.anchor != anchor || field.model.selection.head != head {
                field.model.setSelection(.init(anchor: anchor, head: head))
                field.editorDidChangeSelection()
            }
        case "commit": field.insertText(event.text.string!)
        case "mark": field.setMarkedText(event.text.string!, selectedRange: nil)
        case "cancel": field.unmarkText()
        default: break
        }
    }
}
