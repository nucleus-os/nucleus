// A window's text input through IMM32. The window holds an input context
// only while a text client is focused, so keys reach the input method only
// for text. Its composition shows inside the client as marked text: the
// host keeps the input method's own composition window hidden and places
// its candidates at the client's caret.

#if os(Windows)
import BitmeadowUI
import WindowsTranslation
import WinSDK

@MainActor
@safe final class WindowsTextInput: TextInputAdapter {
    private let window: HWND
    private weak var client: (any TextInputClient)?

    init(window: HWND) {
        unsafe self.window = window
        associate(false)
    }

    /// Whether a text client takes the window's composition.
    var isActive: Bool { client != nil }

    // MARK: TextInputAdapter

    func textInputDidActivate(_ client: any TextInputClient) {
        self.client = client
        associate(true)
        place(client)
    }

    func textInputDidDeactivate(_ client: any TextInputClient) {
        guard self.client === client else { return }
        notify(CPS_CANCEL)
        self.client = nil
        associate(false)
    }

    func textInputDidChangeState(_ client: any TextInputClient, cause: TextInputChangeCause) {
        guard self.client === client else { return }
        // The client dropped its marked text, as a click elsewhere in it
        // does: the input method's composition ends with it.
        if cause == .other && !client.hasMarkedText { notify(CPS_CANCEL) }
        place(client)
    }

    // MARK: Messages

    /// `WM_IME_COMPOSITION`: apply what the input method composed.
    func compose(_ flags: UInt32) {
        guard let client else { return }
        let composition = unsafe withContext { context in
            WindowsComposition(
                result: flags & WindowsComposition.resultString != 0
                    ? unsafe string(context, WindowsComposition.resultString) : nil,
                composition: flags & WindowsComposition.compositionString != 0
                    ? unsafe string(context, WindowsComposition.compositionString) : nil,
                cursor: flags & WindowsComposition.cursorPosition != 0
                    ? Int(unsafe ImmGetCompositionStringW(context, DWORD(GCS_CURSORPOS), nil, 0))
                    : nil,
                attributes: flags & WindowsComposition.compositionAttributes != 0
                    ? unsafe attributes(context) : [])
        }
        guard let composition else { return }
        for edit in WindowsCompositionTranslation.edits(composition, marked: client.hasMarkedText) {
            switch edit {
            case .unmark: client.unmarkText()
            case .insert(let text): client.insertText(text)
            case .mark(let text, let selectedRange, let styles):
                client.setMarkedText(text, selectedRange: selectedRange)
                client.setMarkedTextStyles(styles)
            }
        }
        place(client)
    }

    /// `WM_IME_ENDCOMPOSITION`: a composition the input method ends without
    /// a result leaves no marked text.
    func endComposition() {
        if let client, client.hasMarkedText { client.unmarkText() }
    }

    // MARK: IMM32

    /// Give the window its default input context, or none.
    private func associate(_ enabled: Bool) {
        // IACE_DEFAULT restores the default context; 0 with no context
        // removes it.
        _ = unsafe ImmAssociateContextEx(window, nil, enabled ? DWORD(IACE_DEFAULT) : 0)
    }

    private func notify(_ action: Int32) {
        _ = unsafe withContext { context in
            unsafe ImmNotifyIME(context, DWORD(NI_COMPOSITIONSTR), DWORD(action), 0)
        }
    }

    /// Show the input method's candidates below the client's caret.
    private func place(_ client: any TextInputClient) {
        guard let geometry = client.textInputCandidateGeometry else { return }
        let scale = Double(max(96, unsafe GetDpiForWindow(window))) / 96
        let area = WindowsCompositionTranslation.candidateArea(caret: geometry.rect, scale: scale)
        _ = unsafe withContext { context in
            var composition = COMPOSITIONFORM()
            composition.dwStyle = DWORD(CFS_POINT)
            composition.ptCurrentPos = POINT(x: area.left, y: area.top)
            _ = unsafe ImmSetCompositionWindow(context, &composition)
            var candidates = CANDIDATEFORM()
            candidates.dwIndex = 0
            candidates.dwStyle = DWORD(CFS_EXCLUDE)
            candidates.ptCurrentPos = POINT(x: area.left, y: area.bottom)
            candidates.rcArea = RECT(
                left: area.left, top: area.top, right: area.right, bottom: area.bottom)
            return unsafe ImmSetCandidateWindow(context, &candidates)
        }
    }

    private func withContext<Result>(_ body: (HIMC) -> Result) -> Result? {
        guard let context = unsafe ImmGetContext(window) else { return nil }
        defer { _ = unsafe ImmReleaseContext(window, context) }
        return unsafe body(context)
    }

    private func string(_ context: HIMC, _ index: UInt32) -> String {
        let bytes = unsafe ImmGetCompositionStringW(context, DWORD(index), nil, 0)
        guard bytes > 0 else { return "" }
        var units = [UInt16](repeating: 0, count: Int(bytes) / 2)
        _ = unsafe ImmGetCompositionStringW(context, DWORD(index), &units, DWORD(bytes))
        return String(decoding: units, as: UTF16.self)
    }

    private func attributes(_ context: HIMC) -> [UInt8] {
        let bytes = unsafe ImmGetCompositionStringW(
            context, DWORD(WindowsComposition.compositionAttributes), nil, 0)
        guard bytes > 0 else { return [] }
        var attributes = [UInt8](repeating: 0, count: Int(bytes))
        _ = unsafe ImmGetCompositionStringW(
            context, DWORD(WindowsComposition.compositionAttributes), &attributes, DWORD(bytes))
        return attributes
    }
}
#endif
