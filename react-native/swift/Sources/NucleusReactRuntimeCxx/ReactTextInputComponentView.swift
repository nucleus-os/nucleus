import CxxStdlib
import NucleusReactRuntimeCxxBridge
package import NucleusUI

/// What a `return` key does in a text input.
package enum ReactSubmitBehavior: Sendable, Equatable {
    case submit, blurAndSubmit, newline
}

/// A mounted `TextInput`'s props, and the text and event count its Fabric
/// state holds.
package struct ReactTextInputProps: Sendable, Equatable {
    package var text = ""
    package var mostRecentEventCount: Int64 = 0
    package var placeholder = ""
    package var placeholderColor: Color?
    package var selectionColor: Color?
    package var cursorColor: Color?
    package var textStyle = TextStyle(font: .systemFont(ofSize: 14), color: Color(0, 0, 0, 1))
    package var alignment: TextAlignment = .leading
    package var editable = true
    package var multiline = false
    package var secureTextEntry = false
    package var autoFocus = false
    package var clearTextOnFocus = false
    package var selectTextOnFocus = false
    /// The longest text the input accepts; `nil` when unlimited.
    package var maxLength: Int?
    /// The `selection` prop, in UTF-16 offsets.
    package var selection: Range<Int>?
    package var submitBehavior: ReactSubmitBehavior = .blurAndSubmit
    /// The padding and border that inset the text.
    package var insets: EdgeInsets = .zero

    package init() {}

    init(_ content: nucleus.react.TextInputContent) {
        text = String(content.text)
        mostRecentEventCount = content.mostRecentEventCount
        placeholder = String(content.placeholder)
        placeholderColor = content.placeholderColor.value.map { Color(react: $0) }
        selectionColor = content.selectionColor.value.map { Color(react: $0) }
        cursorColor = content.cursorColor.value.map { Color(react: $0) }
        textStyle = TextStyle(content.textStyle)
        alignment =
            switch content.alignment {
            case .Center: .center
            case .Right: .trailing
            default: .leading
            }
        editable = content.editable
        multiline = content.multiline
        secureTextEntry = content.secureTextEntry
        autoFocus = content.autoFocus
        clearTextOnFocus = content.clearTextOnFocus
        selectTextOnFocus = content.selectTextOnFocus
        maxLength = content.maxLength >= 0 ? Int(content.maxLength) : nil
        selection =
            content.hasSelection
            ? Int(
                min(content.selectionStart, content.selectionEnd))..<Int(
                    max(content.selectionStart, content.selectionEnd))
            : nil
        submitBehavior =
            switch content.submitBehavior {
            case .Submit: .submit
            case .Newline: .newline
            default: .blurAndSubmit
            }
        insets = EdgeInsets(
            top: content.insetTop, left: content.insetLeft, bottom: content.insetBottom,
            right: content.insetRight)
    }
}

@MainActor
final class ReactTextField: TextField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocusChange?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocusChange?(false)
        return true
    }
}

@MainActor
final class ReactTextView: TextView {
    var onFocusChange: ((Bool) -> Void)?
    /// Answers `true` when the component handled `return` in place of a
    /// newline.
    var onReturn: (() -> Bool)?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocusChange?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocusChange?(false)
        return true
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        if event.type == .keyDown, event.keyCode == .return, !hasMarkedText,
            onReturn?() == true
        {
            return .handled
        }
        return super.handleEvent(event)
    }
}

/// React Native's `TextInput`, mounted as NucleusUI's `TextField`, or its
/// `TextView` when multiline, the way React Native's iOS
/// `RCTTextInputComponentView` wraps `UITextField` and `UITextView`.
///
/// Edits reconcile with JavaScript through an event count, as on iOS: each
/// edit the reader makes advances the count and records the text in the Fabric
/// state, and text from JavaScript applies only when it answers the most
/// recent edit, so a slow handler never overwrites keystrokes typed after the
/// value it is answering. An input method's marked text shows in the control
/// but reaches JavaScript only once committed.
@MainActor
package final class ReactTextInputComponentView: ReactBaseComponentView {
    private enum Editor {
        case field(ReactTextField)
        case textView(ReactTextView)

        var view: Control {
            switch self {
            case .field(let field): field
            case .textView(let textView): textView
            }
        }
    }

    private weak var touchHandler: ReactSurfaceTouchHandler?
    private var editor: Editor
    private var props = ReactTextInputProps()
    private var hasAppliedProps = false
    private var mostRecentEventCount: Int64 = 0
    /// Set while text or a selection from JavaScript applies, so the change
    /// it causes is not reported back as an edit.
    private var comingFromJS = false
    private var lastText = ""
    private var lastContentSize: Size?

    init(
        tag: Int,
        componentName: String,
        nativeID: String,
        touchHandler: ReactSurfaceTouchHandler
    ) {
        self.touchHandler = touchHandler
        let hostView = ReactHostView(reactTag: tag)
        hostView.touchHandler = touchHandler
        editor = .field(ReactTextField())
        super.init(
            tag: tag, componentName: componentName, nativeID: nativeID, hostView: hostView)
        install(editor)
    }

    /// The control the input edits in.
    package var editingControl: Control { editor.view }

    package var text: String {
        switch editor {
        case .field(let field): field.stringValue
        case .textView(let textView): textView.stringValue
        }
    }

    private var selection: Range<Int> {
        switch editor {
        case .field(let field): field.selectedRange
        case .textView(let textView): textView.selectedRange
        }
    }

    private var isComposing: Bool {
        switch editor {
        case .field(let field): field.hasMarkedText
        case .textView(let textView): textView.hasMarkedText
        }
    }

    private func setText(_ text: String) {
        switch editor {
        case .field(let field): field.stringValue = text
        case .textView(let textView): textView.stringValue = text
        }
    }

    private func select(_ range: Range<Int>) {
        let count = text.utf16.count
        let bounded = min(max(0, range.lowerBound), count)..<min(max(0, range.upperBound), count)
        switch editor {
        case .field(let field): field.setSelectedRange(bounded)
        case .textView(let textView): textView.setSelectedRange(bounded)
        }
    }

    // MARK: Props

    package override func apply(_ snapshot: MountComponentSnapshot) {
        super.apply(snapshot)
        guard case .textInput(_, let next) = snapshot else { return }
        if next.multiline != props.multiline || !hasAppliedProps {
            let replacement: Editor =
                next.multiline ? .textView(ReactTextView()) : .field(ReactTextField())
            if hasAppliedProps || next.multiline {
                editor.view.removeFromSuperview()
                editor = replacement
                install(editor)
            }
        }
        configure(with: next)
        let first = !hasAppliedProps
        hasAppliedProps = true
        props = next

        // The state's text applies when it answers the most recent edit.
        if first { mostRecentEventCount = next.mostRecentEventCount }
        if mostRecentEventCount == next.mostRecentEventCount, next.text != text {
            fromJS { setText(next.text) }
        }
        lastText = text
        if let selection = next.selection, selection != self.selection {
            fromJS { select(selection) }
        }
        reportContentSizeIfChanged()
        if first, next.autoFocus {
            Task { @MainActor [weak self] in self?.focus() }
        }
    }

    private func install(_ editor: Editor) {
        let control = editor.view
        view.addSubview(control)
        switch editor {
        case .field(let field):
            field.onChange = { [weak self] _ in self?.textDidChange() }
            field.onSelectionChange = { [weak self] _ in self?.selectionDidChange() }
            field.onSubmit = { [weak self] _ in _ = self?.returnPressed() }
            field.onFocusChange = { [weak self] focused in self?.focusDidChange(focused) }
        case .textView(let textView):
            textView.onChange = { [weak self] _ in self?.textDidChange() }
            textView.onSelectionChange = { [weak self] _ in self?.selectionDidChange() }
            textView.onReturn = { [weak self] in self?.returnPressed() ?? false }
            textView.onFocusChange = { [weak self] focused in self?.focusDidChange(focused) }
        }
    }

    private func configure(with next: ReactTextInputProps) {
        let control = editor.view
        control.frame = Rect(origin: .zero, size: view.frame.size)
        control.isEnabled = next.editable
        let textColor = next.textStyle.color ?? Color(0, 0, 0, 1)
        let placeholderColor = next.placeholderColor ?? Color(0.24, 0.24, 0.26, 0.3)
        let selectionColor = next.selectionColor ?? Color(0.2, 0.45, 1, 0.3)
        let caretColor = next.cursorColor ?? textColor
        switch editor {
        case .field(let field):
            field.font = next.textStyle.font
            field.textColor = textColor
            field.placeholderString = next.placeholder
            field.placeholderColor = placeholderColor
            field.selectionColor = selectionColor
            field.caretColor = caretColor
            field.textInsets = next.insets
            field.isSecure = next.secureTextEntry
            field.maximumLength = next.maxLength
        case .textView(let textView):
            textView.font = next.textStyle.font
            textView.textColor = textColor
            textView.placeholderString = next.placeholder
            textView.placeholderColor = placeholderColor
            textView.selectionColor = selectionColor
            textView.caretColor = caretColor
            textView.textInsets = next.insets
            textView.maximumLength = next.maxLength
            textView.minimumVisibleLineCount = 1
        }
    }

    private func fromJS(_ body: () -> Void) {
        comingFromJS = true
        body()
        comingFromJS = false
    }

    // MARK: Commands

    /// `focus()`, `blur()`, and `setTextAndSelection(eventCount, value, start,
    /// end)`, as React Native's text input commands define them.
    package override func receiveCommand(_ name: String, arguments: ReactCommandArguments) {
        switch name {
        case "focus":
            focus()
        case "blur":
            blur()
        case "setTextAndSelection":
            guard let eventCount = arguments.number(at: 0),
                Int64(eventCount) == mostRecentEventCount
            else { return }
            fromJS {
                if let value = arguments.string(at: 1), value != text {
                    setText(value)
                    lastText = value
                    recordText()
                }
                if let start = arguments.number(at: 2), let end = arguments.number(at: 3),
                    start >= 0, end >= 0
                {
                    select(Int(min(start, end))..<Int(max(start, end)))
                }
            }
        default:
            break
        }
    }

    private func focus() {
        guard let window = view.window else { return }
        _ = window.makeFirstResponder(editor.view)
    }

    private func blur() {
        guard let window = view.window, editor.view.isFocused else { return }
        _ = window.makeFirstResponder(nil)
    }

    // MARK: Events

    private var sink: (any ReactSurfaceInputSink)? { touchHandler?.sink }

    private func textDidChange() {
        guard !comingFromJS, !isComposing else { return }
        let current = text
        guard current != lastText else { return }
        let key = Self.keyPressed(from: lastText, to: current)
        lastText = current
        if let key {
            sink?.dispatchTextInputKeyPress(
                tag: tag, key: key, eventCount: Int(mostRecentEventCount))
        }
        mostRecentEventCount += 1
        recordText()
        send(.change)
        reportContentSizeIfChanged()
    }

    private func selectionDidChange() {
        guard !comingFromJS, !isComposing else { return }
        send(.selectionChange)
    }

    private func focusDidChange(_ focused: Bool) {
        if focused {
            send(.focus)
            if props.clearTextOnFocus, !text.isEmpty {
                setText("")
            }
            if props.selectTextOnFocus {
                select(0..<text.utf16.count)
            }
        } else {
            send(.endEditing)
            send(.blur)
        }
    }

    /// A `return` key: submits, and blurs for `blurAndSubmit`, unless the
    /// input inserts a newline. Answers whether it was handled.
    private func returnPressed() -> Bool {
        guard props.submitBehavior != .newline else { return false }
        sink?.dispatchTextInputKeyPress(
            tag: tag, key: "Enter", eventCount: Int(mostRecentEventCount))
        send(.submitEditing)
        if props.submitBehavior == .blurAndSubmit { blur() }
        return true
    }

    private func recordText() {
        sink?.updateTextInputState(tag: tag, text: text, eventCount: Int(mostRecentEventCount))
    }

    private func send(_ type: ReactTextInputEventType) {
        sink?.dispatchTextInputEvent(type, tag: tag, metrics: metrics())
    }

    private func metrics() -> ReactTextInputMetrics {
        ReactTextInputMetrics(
            text: text,
            selection: selection,
            eventCount: Int(mostRecentEventCount),
            contentSize: contentSize(),
            containerSize: view.frame.size)
    }

    /// The size of the text the input holds, as React Native reports it in
    /// `onContentSizeChange`.
    private func contentSize() -> Size {
        switch editor {
        case .field(let field):
            let textSystem = field.uiContext.services.textSystem
            let width = textSystem.measureWidth(text, font: field.font)
            let metrics = textSystem.metrics(for: field.font.descriptor)
            return Size(width: width, height: Double(metrics.lineHeight))
        case .textView(let textView):
            return textView.contentSize
        }
    }

    private func reportContentSizeIfChanged() {
        let size = contentSize()
        guard size != lastContentSize else { return }
        lastContentSize = size
        send(.contentSizeChange)
    }

    /// The key React Native's `onKeyPress` names for an edit: `Backspace` for
    /// a deletion, `Enter` for a newline, and otherwise the text typed.
    static func keyPressed(from old: String, to new: String) -> String? {
        let oldUnits = Array(old.utf16)
        let newUnits = Array(new.utf16)
        var prefix = 0
        while prefix < oldUnits.count, prefix < newUnits.count,
            oldUnits[prefix] == newUnits[prefix]
        {
            prefix += 1
        }
        var suffix = 0
        while suffix < oldUnits.count - prefix, suffix < newUnits.count - prefix,
            oldUnits[oldUnits.count - 1 - suffix] == newUnits[newUnits.count - 1 - suffix]
        {
            suffix += 1
        }
        let inserted = String(
            decoding: newUnits[prefix..<(newUnits.count - suffix)], as: UTF16.self)
        if inserted.isEmpty { return oldUnits.count > newUnits.count ? "Backspace" : nil }
        return inserted == "\n" ? "Enter" : inserted
    }
}
