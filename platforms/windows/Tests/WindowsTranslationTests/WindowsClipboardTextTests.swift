// Text between BitmeadowUI and the Windows clipboard's CF_UNICODETEXT.

import Testing
import WindowsTranslation

struct WindowsClipboardTextTests {
    private func units(_ text: String) -> [UInt16] { Array(text.utf16) }

    @Test("Written text ends lines CRLF and the clipboard's NUL")
    func encode() {
        #expect(WindowsClipboardText.encode("one\ntwo") == units("one\r\ntwo") + [0])
        #expect(WindowsClipboardText.encode("") == [0])
        // A line already ending CRLF keeps one carriage return.
        #expect(WindowsClipboardText.encode("a\r\nb") == units("a\r\nb") + [0])
        #expect(WindowsClipboardText.encode("\n\n") == units("\r\n\r\n") + [0])
    }

    @Test("Read text ends lines with LF and stops at the first NUL")
    func decode() {
        #expect(WindowsClipboardText.decode(units("one\r\ntwo") + [0]) == "one\ntwo")
        // The allocation may be larger than the text it holds.
        #expect(WindowsClipboardText.decode(units("text") + [0, 0x41, 0x42]) == "text")
        // Text without a NUL ends where the allocation does.
        #expect(WindowsClipboardText.decode(units("end")) == "end")
        // A carriage return alone is not a line ending, and stays.
        #expect(WindowsClipboardText.decode(units("a\rb\r")) == "a\rb\r")
        #expect(WindowsClipboardText.decode(units("\r\r\n")) == "\r\n")
    }

    @Test("Text outside the basic plane survives a round trip")
    func roundTrip() {
        let text = "héllo\nwörld 🙂\nend"
        #expect(WindowsClipboardText.decode(WindowsClipboardText.encode(text)) == text)
    }
}
