// A scene's pasteboard as the Windows clipboard, in CF_UNICODETEXT. The
// clipboard belongs to one window at a time: the host's message-only
// window owns what scenes write. Another application may hold it open, so
// opening waits a little for it before failing.

#if os(Windows)
import BitmeadowUI
import WindowsTranslation
import WinSDK

@MainActor
@safe final class WindowsClipboard: PasteboardAdapter {
    /// `CF_UNICODETEXT`.
    private static let format = UINT(13)
    private static let openAttempts = 10

    private let owner: HWND
    private var isShutdown = false

    init(owner: HWND) {
        unsafe self.owner = owner
    }

    func readString() async throws(PasteboardFailure) -> String? {
        try await open()
        defer { _ = CloseClipboard() }
        guard IsClipboardFormatAvailable(Self.format) else { return nil }
        guard let data = unsafe GetClipboardData(Self.format),
            let locked = unsafe GlobalLock(data)
        else { throw .transport("cannot read the clipboard's text: \(GetLastError())") }
        defer { _ = unsafe GlobalUnlock(data) }
        let units = unsafe UnsafeBufferPointer(
            start: locked.assumingMemoryBound(to: UInt16.self),
            count: Int(unsafe GlobalSize(data)) / MemoryLayout<UInt16>.size)
        return unsafe WindowsClipboardText.decode(units)
    }

    func writeString(_ string: String) async throws(PasteboardFailure) {
        let units = WindowsClipboardText.encode(string)
        let bytes = units.count * MemoryLayout<UInt16>.size
        // The clipboard takes the allocation once SetClipboardData succeeds.
        guard let data = unsafe GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(bytes)) else {
            throw .transport("cannot allocate the clipboard's text")
        }
        guard let locked = unsafe GlobalLock(data) else {
            _ = unsafe GlobalFree(data)
            throw .transport("cannot lock the clipboard's text")
        }
        units.withUnsafeBytes { unsafe locked.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        _ = unsafe GlobalUnlock(data)
        do {
            try await open()
        } catch {
            _ = unsafe GlobalFree(data)
            throw error
        }
        defer { _ = CloseClipboard() }
        guard EmptyClipboard(), unsafe SetClipboardData(Self.format, data) != nil else {
            _ = unsafe GlobalFree(data)
            throw .transport("cannot write the clipboard: \(GetLastError())")
        }
    }

    func clear() async throws(PasteboardFailure) {
        try await open()
        defer { _ = CloseClipboard() }
        guard EmptyClipboard() else {
            throw .transport("cannot clear the clipboard: \(GetLastError())")
        }
    }

    func shutdown() {
        isShutdown = true
    }

    /// Open the clipboard for the host's window, waiting a little while
    /// another application holds it.
    private func open() async throws(PasteboardFailure) {
        for attempt in 0..<Self.openAttempts {
            guard !isShutdown else { throw .cancelled }
            if unsafe OpenClipboard(owner) { return }
            if attempt + 1 < Self.openAttempts {
                do {
                    try await Task.sleep(for: .milliseconds(10))
                } catch {
                    throw .cancelled
                }
            }
        }
        throw .transport("another application holds the clipboard")
    }

    /// A window that receives no input and shows nothing, which owns what
    /// the application writes to the clipboard.
    static func makeOwner(_ instance: HINSTANCE) -> HWND? {
        "STATIC".withCString(encodedAs: UTF16.self) { name in
            // HWND_MESSAGE.
            unsafe CreateWindowExW(
                0, name, nil, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, instance, nil)
        }
    }
}
#endif
