internal import BitmeadowUI
internal import UIKit

@MainActor
private protocol Editor: TextInputClient where Self: View {
    var stringValue: String { get }
    var textInputLength: Int { get }
    func setSelectedRange(_ range: Range<Int>)
    func caretRect(atUTF16 offset: Int) -> Rect
    func offset(at point: Point) -> Int
}
extension TextField: Editor {}
extension TextView: Editor {}

// Positions from another scene or a previous focus cannot name this editor.
private final class EditingSession {}
private final class Position: UITextPosition {
    let index: Int
    let session: EditingSession
    init(_ index: Int, _ session: EditingSession) {
        self.index = index
        self.session = session
        super.init()
    }
}
private final class Span: UITextRange {
    let first: Position
    let last: Position
    override var start: UITextPosition { first }
    override var end: UITextPosition { last }
    override var isEmpty: Bool { first.index == last.index }
    init(_ range: Range<Int>, _ session: EditingSession) {
        first = Position(range.lowerBound, session)
        last = Position(range.upperBound, session)
        super.init()
    }
}

private final class SelectionBox: UITextSelectionRect {
    let box: CGRect
    let first: Bool
    let last: Bool
    override var rect: CGRect { box }
    override var writingDirection: NSWritingDirection { .natural }
    override var containsStart: Bool { first }
    override var containsEnd: Bool { last }
    override var isVertical: Bool { false }
    init(_ box: CGRect, first: Bool, last: Bool) {
        self.box = box
        self.first = first
        self.last = last
        super.init()
    }
}

/// UIKit owns input methods. The retained editor owns the only document,
/// including its marked range and undo history. Positions are UTF-16.
@MainActor
final class EditorInput: UIView, UITextInput, TextInputAdapter {
    weak var surface: SceneSurface?
    private(set) weak var client: (any TextInputClient)?
    private var editor: (any Editor)? { client as? any Editor }
    private var session = EditingSession()
    private var editing = false
    weak var inputDelegate: (any UITextInputDelegate)?
    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?
    var keyboardType: UIKeyboardType = .default
    var autocorrectionType: UITextAutocorrectionType = .default
    var spellCheckingType: UITextSpellCheckingType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var isSecureTextEntry = false
    override var canBecomeFirstResponder: Bool { client != nil }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)), #selector(cut(_:)):
            return !isSecureTextEntry && editor?.selectedRange.isEmpty == false
        case #selector(paste(_:)):
            return editor != nil && UIPasteboard.general.hasStrings
        case #selector(selectAll(_:)):
            return hasText
        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }
    override func copy(_ sender: Any?) {
        if !isSecureTextEntry { _ = editor?.performAction(.copy, event: Event(type: .action)) }
    }
    override func cut(_ sender: Any?) {
        if !isSecureTextEntry { _ = editor?.performAction(.cut, event: Event(type: .action)) }
    }
    override func paste(_ sender: Any?) {
        _ = editor?.performAction(.paste, event: Event(type: .action))
    }
    override func selectAll(_ sender: Any?) {
        _ = editor?.performAction(.selectAll, event: Event(type: .action))
    }

    func textInputDidActivate(_ client: any TextInputClient) {
        // The native responder belongs to the surface. Only its document
        // changes when focus moves between retained editors.
        let continuing = isFirstResponder
        let delegate = continuing ? inputDelegate : nil
        delegate?.textWillChange(self)
        delegate?.selectionWillChange(self)
        session = EditingSession()
        self.client = client
        configure(client)
        delegate?.selectionDidChange(self)
        delegate?.textDidChange(self)
        if !continuing { surface?.syncFocus() }
    }
    private func configure(_ client: any TextInputClient) {
        let old = (
            keyboardType, isSecureTextEntry, autocorrectionType, spellCheckingType,
            autocapitalizationType
        )
        let hints = client.textInputHints
        let type = client.textInputContentType
        isSecureTextEntry = type == .password || type == .pin || hints.contains(.sensitiveData)
        keyboardType =
            switch type {
            case .phone: .phonePad
            case .number, .pin: .numberPad
            case .url: .URL
            case .email: .emailAddress
            case .search: .webSearch
            default: .default
            }
        autocorrectionType = !isSecureTextEntry && hints.contains(.autocorrect) ? .yes : .no
        spellCheckingType = !isSecureTextEntry && hints.contains(.spellcheck) ? .yes : .no
        autocapitalizationType =
            !isSecureTextEntry && hints.contains(.autocapitalize) ? .sentences : .none
        if isFirstResponder
            && old != (
                keyboardType, isSecureTextEntry, autocorrectionType, spellCheckingType,
                autocapitalizationType
            )
        {
            reloadInputViews()
        }
    }
    func textInputDidDeactivate(_ client: any TextInputClient) {
        guard self.client === client else { return }
        self.client = nil
        session = EditingSession()
        // Window resigns the previous client before asking its replacement
        // to accept focus. Invalidate old positions immediately, but only
        // return native focus to the surface if the handoff ends empty.
        guard isFirstResponder else { return }
        Task { @MainActor [weak self, session] in
            guard let self, self.session === session, self.isFirstResponder else { return }
            self.surface?.syncFocus()
        }
    }
    func textInputDidChangeState(_ client: any TextInputClient, cause: TextInputChangeCause) {
        guard self.client === client, !editing else { return }
        configure(client)
        guard cause == .other else { return }
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    private var length: Int { editor?.textInputLength ?? client?.selectedRange.upperBound ?? 0 }
    private var readable: NSString? {
        guard !isSecureTextEntry, let editor, editor.textInputContentType != .password,
            !editor.textInputHints.contains(.sensitiveData)
        else { return nil }
        return editor.stringValue as NSString
    }
    private func index(_ position: UITextPosition) -> Int? {
        guard let p = position as? Position, p.session === session, (0...length).contains(p.index)
        else { return nil }
        return p.index
    }
    private func valid(_ range: UITextRange) -> Range<Int>? {
        guard let a = index(range.start), let b = index(range.end), a <= b else { return nil }
        return a..<b
    }
    var hasText: Bool { length > 0 }
    func insertText(_ text: String) {
        guard let client else { return }
        if text == "\n" && !client.textInputHints.contains(.multiline) {
            client.performTextInputAction()
        } else {
            client.insertText(text)
        }
    }
    func deleteBackward() {
        if let client, client.hasMarkedText { client.unmarkText(); return }
        surface?.connection?.scene.receiveInput(Event(type: .keyDown, keyCode: .delete))
    }
    var selectedTextRange: UITextRange? {
        get { client.map { Span($0.selectedRange, session) } }
        set {
            guard let newValue, let r = valid(newValue), let editor, r != editor.selectedRange
            else { return }
            editing = true
            defer { editing = false }
            editor.setSelectedRange(r)
        }
    }
    var markedTextRange: UITextRange? { client?.markedRange.map { Span($0, session) } }
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        guard !isSecureTextEntry, let text = markedText else { client?.unmarkText(); return }
        let n = text.utf16.count
        let start = min(max(0, selectedRange.location), n)
        client?.setMarkedText(
            text, selectedRange: start..<(start + min(max(0, selectedRange.length), n - start)))
    }
    func unmarkText() {
        // UITextInput finalizes the preedit. The portable unmark operation cancels it.
        guard let client, let r = client.markedRange, let s = readable, r.upperBound <= s.length
        else { return }
        let selection = client.selectedRange
        client.insertText(s.substring(with: NSRange(r)))
        if self.client === client { editor?.setSelectedRange(selection) }
    }
    func text(in range: UITextRange) -> String? {
        guard let r = valid(range), let s = readable, r.upperBound <= s.length else { return nil }
        return s.substring(with: NSRange(r))
    }
    func replace(_ range: UITextRange, withText text: String) {
        guard let r = valid(range), let editor else { return }
        if r == editor.markedRange { editor.insertText(text); return }
        editing = true
        defer { editing = false }
        unmarkText()
        guard client === editor else { return }
        editor.setSelectedRange(r)
        if client === editor { editor.insertText(text) }
    }

    var beginningOfDocument: UITextPosition { Position(0, session) }
    var endOfDocument: UITextPosition { Position(length, session) }
    func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
        guard let a = index(from), let b = index(to) else { return nil }
        return Span(min(a, b)..<max(a, b), session)
    }
    func position(from: UITextPosition, offset: Int) -> UITextPosition? {
        guard let i = index(from), offset >= -i, offset <= length - i else { return nil }
        return Position(i + offset, session)
    }
    func position(from: UITextPosition, in direction: UITextLayoutDirection, offset: Int)
        -> UITextPosition?
    {
        guard offset != Int.min, index(from) != nil else { return nil }
        if direction == .up || direction == .down {
            let caret = caretRect(for: from)
            return closestPosition(
                to: CGPoint(
                    x: caret.midX,
                    y: caret.midY + CGFloat(direction == .up ? -offset : offset) * caret.height))
        }
        return position(from: from, offset: direction == .left ? -offset : offset)
    }
    func offset(from: UITextPosition, to: UITextPosition) -> Int {
        (index(to) ?? 0) - (index(from) ?? 0)
    }
    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let delta = offset(from: position, to: other)
        return delta == 0 ? .orderedSame : delta > 0 ? .orderedAscending : .orderedDescending
    }
    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection)
        -> UITextPosition?
    {
        guard valid(range) != nil else { return nil }
        return direction == .left || direction == .up ? range.start : range.end
    }
    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection)
        -> UITextRange?
    {
        guard let i = index(position), let text = readable else { return nil }
        let j = direction == .left || direction == .up ? i - 1 : i
        guard j >= 0, j < text.length else { return nil }
        let r = text.rangeOfComposedCharacterSequence(at: j)
        return Span(r.location..<NSMaxRange(r), session)
    }
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection)
        -> NSWritingDirection
    { .natural }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    private func box(_ rect: Rect, _ view: View) -> CGRect {
        let r = view.convert(rect, to: nil)
        return CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
    }
    func caretRect(for position: UITextPosition) -> CGRect {
        guard let editor, let i = index(position) else { return .zero }
        return box(editor.caretRect(atUTF16: i), editor)
    }
    private func boxes(_ range: UITextRange) -> [CGRect] {
        guard let r = valid(range) else { return [] }
        if !r.isEmpty, let view = editor as? TextView {
            return view.accessibilityRects(forUTF16Range: r).map { box($0, view) }
        }
        return [caretRect(for: range.start).union(caretRect(for: range.end))]
    }
    func firstRect(for range: UITextRange) -> CGRect { boxes(range).first ?? .zero }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        let rects = boxes(range)
        return rects.enumerated().map {
            SelectionBox($1, first: $0 == 0, last: $0 == rects.count - 1)
        }
    }
    func closestPosition(to point: CGPoint) -> UITextPosition? {
        guard let editor else { return nil }
        let local = editor.convert(Point(x: point.x, y: point.y), from: nil)
        return Position(editor.offset(at: local), session)
    }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        guard let p = closestPosition(to: point), let i = index(p), let r = valid(range) else {
            return nil
        }
        return Position(min(max(i, r.lowerBound), r.upperBound), session)
    }
    func characterRange(at point: CGPoint) -> UITextRange? {
        guard let p = closestPosition(to: point) else { return nil }
        return characterRange(byExtending: p, in: .right)
    }
}
