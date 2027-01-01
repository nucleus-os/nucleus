import BitmeadowUI
import UIKit
import UIKitHost
#if !targetEnvironment(simulator)
import BitmeadowPresentation
#endif

/// The same controls remain available after a device reports its first drawable.
@MainActor
final class InteractionPage {
    let open = Button(title: "Open")
    let field = TextField()
    #if targetEnvironment(simulator)
    let secret = FocusCheckField(isSecure: true)
    #else
    let secret = TextField(isSecure: true)
    #endif
    let area = TextView()
    let load = Button(title: "Import text")
    let save = Button(title: "Export notes")
    private let paste = Button(title: "Paste notes")
    private var checking = false
    private var exported: Data?
    private(set) var opens = 0
    private var controls: [View] { [field, secret, area, load, save] + (checking ? [paste] : []) }

    init(root: View) {
        #if !targetEnvironment(simulator)
        checking = CommandLine.arguments.contains("--services")
        #endif
        open.accessibilityLabel = "Open"
        field.accessibilityLabel = "Title"
        field.placeholderString = "Title"
        secret.accessibilityLabel = "Password"
        secret.placeholderString = "Password"
        area.accessibilityLabel = "Notes"
        area.placeholderString = "Notes"
        for (i, view) in ([open] + controls).enumerated() {
            view.frame = Rect(x: 20, y: Double(150 + i * 60), width: 240, height: 50)
            view.backgroundColor = Color(0.22, 0.24, 0.30, 1)
            view.isHidden = i > 0
            root.addSubview(view)
        }
    }

    func bind(_ connection: UIKitConnection) {
        let surface = connection.surface
        // The empty fixture contains only public controls. Once edited,
        // keep the scene private even through undo or a pending redraw.
        connection.protectsSnapshot = false
        let protect: (View) -> Void = { [weak connection] _ in connection?.protectsSnapshot = true }
        field.onChange = protect
        secret.onChange = protect
        area.onChange = protect
        if checking {
            observeServices(connection)
            paste.onPress { [weak self, weak connection] _ in
                guard let self, let connection else { return }
                _ = connection.window.makeFirstResponder(nil)
                Task { @MainActor in
                    do {
                        guard
                            let text = try await connection.scene.uiContext.services.pasteboard
                                .readString()
                        else { paste.title = "Paste unavailable"; return }
                        area.stringValue = text
                        paste.title = "Pasted"
                    } catch { paste.title = "Paste failed" }
                }
            }
        }
        load.onPress { [weak self, weak connection] _ in
            guard let self, let connection else { return }
            _ = connection.window.makeFirstResponder(nil)
            Task { @MainActor in
                do {
                    guard let bytes = try await connection.documents.importDocument() else {
                        if checking { load.title = "Import cancelled" }
                        return
                    }
                    guard let value = String(data: bytes, encoding: .utf8) else {
                        throw Failure("UTF-8")
                    }
                    area.stringValue = value
                    if checking, let exported {
                        load.title = bytes == exported ? "Notes matched" : "Notes differ"
                    } else {
                        load.title = "Import text"
                    }
                } catch { load.title = "Import failed" }
            }
        }
        save.onPress { [weak self, weak connection] _ in
            guard let self, let connection else { return }
            _ = connection.window.makeFirstResponder(nil)
            Task { @MainActor in
                do {
                    let notes = Data(area.stringValue.utf8)
                    if try await connection.documents.exportDocument(
                        notes, name: checking ? "MobileProbe-\(UUID().uuidString).txt" : "Notes.txt"
                    ) {
                        if checking { exported = notes }
                        save.title = "Exported"
                    }
                } catch { save.title = "Export failed" }
            }
        }
        save.setDragSource(
            .init(payloadProviders: [
                "text/plain": { [weak self] in
                    guard let self else { throw CancellationError() }
                    return Array(area.stringValue.utf8)
                }
            ]))
        area.setDropDestination(
            .init(
                acceptedContentTypes: ["text/plain"],
                proposal: { _ in
                    .init(contentType: "text/plain", operation: .copy)
                },
                perform: { [weak self] _, payload in
                    guard let self, let text = String(bytes: payload.data, encoding: .utf8) else {
                        return false
                    }
                    area.stringValue = text
                    return true
                }))
        open.onPress { [weak self, weak surface] _ in
            guard let self, let surface else { return }
            opens += 1
            for view in controls { view.isHidden = false }
            open.postAccessibilityAnnouncement("Controls opened")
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

    private func observeServices(_ connection: UIKitConnection) {
        // Only the synthetic document's identity travels through NSUserActivity.
        // Never reconstruct it from saved fixture state on a new launch.
        let file = URL.documentsDirectory.appending(component: "ProbeMarker")
        if let id = connection.documentID,
            let saved = try? Data(contentsOf: file), saved == Data(id.uuidString.utf8)
        {
            open.title = "Open restored"
            print("MobileProbe restored synthetic document")
        } else {
            let id = UUID()
            do {
                try Data(id.uuidString.utf8).write(
                    to: file, options: [.atomic, .completeFileProtection])
                connection.documentID = id
                print("MobileProbe new synthetic document")
            } catch { print("MobileProbe failed synthetic document") }
        }
        connection.scene.onActivationChange = { [weak connection] state in
            guard let connection else { return }
            let enabled = connection.protectsSnapshot
            let covered = connection.obscured
            print("MobileProbe scene=\(state) private=\(enabled) covered=\(covered)")
            unsafe fflush(stdout)
        }
    }

    #if !targetEnvironment(simulator)
    private var retiredEdit = 0
    func checkRefocus(_ connection: UIKitConnection) async throws {
        let surface = connection.surface
        let input = surface.textInput
        let finger = NSObject()
        defer { WindowFrameProbe.capture = nil }
        func tap(_ x: CGFloat, _ y: CGFloat) {
            let point = CGPoint(x: x, y: y)
            let time = CACurrentMediaTime()
            surface.contact(finger, phase: .touchDown, tool: .finger, at: point, time: time)
            surface.dismissKeyboardIfOutsideEditor(at: point)
            surface.contact(finger, phase: .touchUp, tool: .finger, at: point, time: time + 0.01)
        }
        tap(60, 170)
        try await Task.sleep(for: .milliseconds(500))
        for i in 1...3 {
            tap(60, 230)
            try await Task.sleep(for: .milliseconds(650))
            guard field.isFocused, (input as? UIView)?.isFirstResponder == true else {
                throw Failure("refocus \(i)")
            }
            let before = field.stringValue.count
            input.insertText("x")
            guard field.stringValue.count == before + 1 else { throw Failure("insert \(i)") }
            WindowFrameProbe.capture = { [weak self, id = connection.id] window, _ in
                guard window == id else { return nil }
                return WindowFrameProbe { [weak self] _, event in
                    if case .retired(_, true, _) = event {
                        Task { @MainActor in
                            guard let self else { return }
                            self.retiredEdit = max(self.retiredEdit, i)
                        }
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(750))
            guard retiredEdit == i else { throw Failure("edit did not retire \(i)") }
            WindowFrameProbe.capture = nil
            tap(10, 210)
            try await Task.sleep(for: .milliseconds(800))
            guard surface.isFirstResponder, !field.isFocused else { throw Failure("dismiss \(i)") }
        }
    }
    #endif
}

#if targetEnvironment(simulator)
// Inspect UIKit between the previous field resigning and the new one
// activating. Checking only after the tap misses a dismiss/reopen cycle.
final class FocusCheckField: TextField {
    weak var keyboard: UIView?
    private(set) var keptFocus = false

    override func becomeFirstResponder() -> Bool {
        keptFocus = keyboard?.isFirstResponder == true
        return super.becomeFirstResponder()
    }
}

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
    page.bind(connection)
    let (field, secret, area) = (page.field, page.secret, page.area)
    connection.transition(to: .inactive)
    guard !connection.obscured else { throw Failure("public outgoing preview") }
    connection.transition(to: .background)
    guard !connection.obscured else { throw Failure("public snapshot") }
    connection.transition(to: .inactive)
    guard !connection.obscured else { throw Failure("public incoming preview") }
    connection.transition(to: .active)
    secret.stringValue = "fixture"
    try await connection.duringPasteRequest {
        connection.transition(to: .inactive)
        guard !connection.obscured else { throw Failure("paste authorization covered") }
    }
    area.stringValue = "pasted"
    guard !connection.obscured else { throw Failure("paste dismissal flash") }
    connection.transition(to: .active)
    area.stringValue = ""
    try await connection.duringPasteRequest {
        connection.transition(to: .inactive)
        connection.transition(to: .background)
        guard connection.obscured, connection.hasPrivacyImage else {
            throw Failure("paste background preview")
        }
        connection.transition(to: .inactive)
        guard connection.obscured else { throw Failure("paste unveiled background preview") }
        connection.transition(to: .active)
    }
    connection.transition(to: .inactive)
    guard connection.obscured, connection.hasPrivacyImage else {
        throw Failure("private outgoing preview")
    }
    connection.transition(to: .background)
    connection.transition(to: .inactive)
    guard connection.obscured else { throw Failure("private incoming preview") }
    connection.transition(to: .active)
    guard !connection.obscured, !connection.hasPrivacyImage else {
        throw Failure("private reactivation")
    }
    secret.stringValue = ""
    var count: Int { page.opens }
    func frame(_ i: UInt64) throws {
        _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: i * 16_666_667))
    }
    try frame(1)
    surface.refreshAccessibility()
    guard let initial = surface.accessibilityElements as? [UIAccessibilityElement],
        initial.map(\.accessibilityLabel) == ["Open"],
        initial.first?.accessibilityFrameInContainerSpace.contains(CGPoint(x: 60, y: 170)) == true
    else { throw Failure("window obscures initial accessibility target") }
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
    surface.refreshAccessibility()
    guard let revealed = surface.accessibilityElements as? [UIAccessibilityElement],
        revealed.prefix(4).map(\.accessibilityLabel) == ["Open", "Title", "Password", "Notes"],
        revealed.first === initial.first
    else { throw Failure("revealed reading order") }
    func element(_ name: String) throws -> UIAccessibilityElement {
        guard
            let e = (surface.accessibilityElements as? [UIAccessibilityElement])?.first(where: {
                $0.accessibilityLabel == name
            })
        else { throw Failure("missing element \(name)") }
        return e
    }
    let open = try element("Open")
    let title = try element("Title")
    guard surface.refreshAccessibility() == 0 else { throw Failure("clean element writes") }
    page.field.accessibilityLabel = "Edited title"
    guard surface.refreshAccessibility() == 1, try element("Edited title") === title,
        try element("Open") === open
    else {
        throw Failure("accessibility label edit changed identity")
    }
    page.field.postAccessibilityAnnouncement("Ready")
    guard surface.refreshAccessibility() == 0 else {
        throw Failure("announcement rewrote elements")
    }
    page.field.accessibilityLabel = "Title"
    surface.refreshAccessibility()
    guard try element("Title") === title else { throw Failure("restored accessibility label") }
    let (group, a, b) = scene.uiContext.construct {
        let group = View()
        group.isAccessibilityElement = true
        let a = Label("First item")
        let b = Label("Last item")
        group.addSubview(a)
        group.addSubview(b)
        root.addSubview(group)
        return (group, a, b)
    }
    surface.refreshAccessibility()
    let firstItem = try element("First item")
    let lastItem = try element("Last item")
    group.accessibilityLabel = "Named group"
    surface.refreshAccessibility()
    let named = try element("Named group")
    group.accessibilityChildren = [b, a]
    surface.refreshAccessibility()
    guard let ordered = surface.accessibilityElements as? [UIAccessibilityElement],
        ordered.suffix(3).map(\.accessibilityLabel) == ["Named group", "Last item", "First item"],
        try element("Named group") === named,
        try element("First item") === firstItem, try element("Last item") === lastItem
    else { throw Failure("exposure or reading order") }
    let priorX = firstItem.accessibilityFrameInContainerSpace.origin.x
    group.frame.x += 5
    surface.refreshAccessibility()
    guard firstItem.accessibilityFrameInContainerSpace.origin.x == priorX + 5 else {
        throw Failure("inherited accessible bounds")
    }
    group.accessibilityLabel = nil
    surface.refreshAccessibility()
    guard (try? element("Named group")) == nil else { throw Failure("stale group") }
    group.removeFromSuperview()
    surface.refreshAccessibility()
    guard (try? element("First item")) == nil else { throw Failure("stale descendant") }
    guard open.accessibilityActivate(), count == 3 else { throw Failure("accessibility press") }
    let originalScale = scene.uiContext.environment.textScale
    for style in [UIUserInterfaceStyle.light, .dark] {
        surface.traitOverrides.userInterfaceStyle = style
        surface.setNeedsLayout()
        surface.layoutIfNeeded()
        guard scene.uiContext.environment.appearance == (style == .light ? .light : .dark)
        else { throw Failure("scene appearance") }
    }
    surface.traitOverrides.remove(UITraitUserInterfaceStyle.self)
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
    secret.keyboard = input as? UIView
    guard try element("Password").accessibilityActivate(),
        connection.window.firstResponder === secret, secret.keptFocus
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
    touch(.touchDown, 350, 5)
    touch(.touchUp, 350, 5.01)
    await Task.yield()
    guard connection.window.firstResponder === area, input.isSecureTextEntry == false,
        (input as? UIView)?.isFirstResponder == true, input.text(in: all) == nil
    else { throw Failure("multiline focus or stale password range") }
    input.insertText("one")
    input.insertText("\n")
    input.insertText("two")
    guard area.stringValue == "one\ntwo" else { throw Failure("multiline") }
    area.selectAllText()
    guard await area.copySelection() else { throw Failure("copy") }
    area.stringValue = ""
    guard await area.paste(), area.stringValue == "one\ntwo" else { throw Failure("paste") }
    touch(.touchDown, 290, 6)
    touch(.touchUp, 290, 6.01)
    guard connection.window.firstResponder === secret, secret.keptFocus,
        input.isSecureTextEntry == true
    else { throw Failure("tap lost keyboard focus") }
    guard connection.window.makeFirstResponder(field), input.isSecureTextEntry == false else {
        throw Failure("return to plain editor")
    }
    surface.dismissKeyboardIfOutsideEditor(at: CGPoint(x: 60, y: 230))
    surface.dismissKeyboardIfOutsideEditor(at: CGPoint(x: 60, y: 290))
    guard connection.window.firstResponder === field else { throw Failure("editor tap dismissed") }
    surface.dismissKeyboardIfOutsideEditor(at: CGPoint(x: 10, y: 60))
    guard connection.window.firstResponder == nil else { throw Failure("outside tap kept focus") }
    for _ in 0..<20 where !surface.isFirstResponder {
        try await Task.sleep(for: .milliseconds(5))
    }
    guard surface.isFirstResponder else { throw Failure("keyboard stayed after leaving editors") }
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
    surface.refreshAccessibility()
    guard !title.accessibilityActivate(), open.accessibilityActivate(), count == 4 else {
        throw Failure("hidden action or reopen")
    }
    surface.refreshAccessibility()
    let reopened = try element("Title")
    for i in 1...2 {
        guard try element("Notes").accessibilityActivate(),
            connection.window.firstResponder === area,
            open.accessibilityActivate(), count == 4 + i, connection.window.firstResponder == nil
        else { throw Failure("activate Open while editing") }
        surface.refreshAccessibility()
        guard try element("Title") === reopened, reopened.accessibilityActivate(),
            connection.window.firstResponder === field, (input as? UIView)?.isFirstResponder == true
        else { throw Failure("activate Title after Open") }
        surface.refreshAccessibility()
    }
    let focusButton = scene.uiContext.construct { Button(title: "Focus notes") }
    focusButton.onPress { [weak connection, weak area] _ in
        _ = connection?.window.makeFirstResponder(area)
    }
    root.addSubview(focusButton)
    surface.refreshAccessibility()
    guard try element("Focus notes").accessibilityActivate(),
        connection.window.firstResponder === area
    else { throw Failure("button lost requested focus") }
    focusButton.removeFromSuperview()
    guard reopened.accessibilityActivate() else { throw Failure("restore editor focus") }
    let prior = input.selectedTextRange
    connection.replaceSurface()
    guard !open.accessibilityActivate(), !reopened.accessibilityActivate(), count == 6, let prior,
        connection.surface.textInput.text(in: prior) == nil,
        connection.surface.textInput.text(in: r) == nil
    else { throw Failure("retired action or range") }
    connection.surface.textInput.insertText("d")
    guard field.stringValue.contains("d") else { throw Failure("replacement focus") }
    _ = connection.window.makeFirstResponder(nil)
    try await checkDocuments(connection.documents)
}

@MainActor
private func checkDocuments(_ documents: SceneDocuments) async throws {
    func presented(_ phase: String) async throws -> UIDocumentPickerViewController {
        for _ in 0..<200 {
            if let picker = documents.picker, picker.viewIfLoaded?.window != nil,
                !picker.isBeingPresented
            {
                return picker
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(
            "picker \(phase) pending=\(documents.picker != nil) presenting=\(documents.picker?.isBeingPresented == true) attached=\(documents.picker?.viewIfLoaded?.window != nil)"
        )
    }
    func dismiss(_ picker: UIDocumentPickerViewController) async {
        await withCheckedContinuation { done in
            picker.dismiss(animated: false) { done.resume() }
        }
    }
    defer { documents.cancel() }
    let pending = Task { try await documents.importDocument() }
    let retired = try await presented("cancel")
    await dismiss(retired)
    documents.documentPickerWasCancelled(retired)
    guard try await pending.value == nil else { throw Failure("cancelled import") }
    let url = URL.documentsDirectory.appending(component: "Import.txt")
    let sample = Data("Hello, 世界".utf8)
    try sample.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let read = Task { try await documents.importDocument() }
    let picker = try await presented("open")
    documents.documentPickerWasCancelled(retired)
    await dismiss(picker)
    documents.documentPicker(picker, didPickDocumentsAt: [url])
    guard try await read.value == sample else { throw Failure("import bytes") }
    let write = Task { try await documents.exportDocument(sample, name: "Export.txt") }
    let export = try await presented("save")
    guard let staged = documents.stagedFile, try Data(contentsOf: staged) == sample else {
        throw Failure("staged bytes")
    }
    await dismiss(export)
    documents.documentPicker(export, didPickDocumentsAt: [url])
    guard try await write.value, !FileManager.default.fileExists(atPath: staged.path) else {
        throw Failure("export cleanup")
    }
    let cancelled = Task { try await documents.importDocument() }
    _ = try await presented("task cancellation")
    cancelled.cancel()
    do {
        _ = try await cancelled.value
        throw Failure("picker task cancellation")
    } catch is CancellationError {}
    guard documents.picker == nil else { throw Failure("retained picker") }
}
#endif
