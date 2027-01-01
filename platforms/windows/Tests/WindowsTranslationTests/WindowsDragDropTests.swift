// What an OLE drag carries, as BitmeadowUI's drag lifecycle names it.

import BitmeadowUI
import Testing
import WindowsTranslation

struct WindowsDragDropTests {
    @Test("Clipboard formats name the content types they carry")
    func contentTypes() {
        #expect(WindowsDragDrop.contentType(format: 13, name: nil) == "text/plain;charset=utf-8")
        #expect(WindowsDragDrop.contentType(format: 15, name: nil) == "text/uri-list")
        // A format registered under a content type's name carries it.
        #expect(WindowsDragDrop.contentType(format: 0xC100, name: "image/png") == "image/png")
        #expect(WindowsDragDrop.contentType(format: 0xC101, name: "HTML Format") == nil)
        #expect(WindowsDragDrop.contentType(format: 0xC102, name: nil) == nil)
        // ANSI text and bitmaps have no name the scene uses.
        #expect(WindowsDragDrop.contentType(format: 1, name: nil) == nil)
        #expect(WindowsDragDrop.contentType(format: 2, name: nil) == nil)
    }

    @Test("Drop effects name operations as OLE numbers them")
    func operations() {
        #expect(WindowsDragDrop.operations(effect: 0) == [])
        #expect(WindowsDragDrop.operations(effect: 1) == [.copy])
        #expect(WindowsDragDrop.operations(effect: 7) == [.copy, .move, .link])
        // DROPEFFECT_SCROLL is no operation.
        #expect(WindowsDragDrop.operations(effect: 0x8000_0002) == [.move])
    }

    @Test("The effect is the proposal's operation, when the source and the keys allow it")
    func effects() {
        #expect(WindowsDragDrop.effect(.copy, allowed: 7, keys: 0) == 1)
        #expect(WindowsDragDrop.effect(.move, allowed: 1, keys: 0) == 0)
        #expect(WindowsDragDrop.effect(nil, allowed: 7, keys: 0) == 0)
        // Control asks for a copy, Shift for a move, both for a link.
        #expect(WindowsDragDrop.effect(.copy, allowed: 7, keys: 0x8) == 1)
        #expect(WindowsDragDrop.effect(.move, allowed: 7, keys: 0x8) == 0)
        #expect(WindowsDragDrop.effect(.move, allowed: 7, keys: 0x4) == 2)
        #expect(WindowsDragDrop.effect(.link, allowed: 7, keys: 0xC) == 4)
        #expect(WindowsDragDrop.effect(.copy, allowed: 7, keys: 0xC) == 0)
        // Mouse buttons in the key state ask for nothing.
        #expect(WindowsDragDrop.effect(.move, allowed: 7, keys: 0x1) == 2)
    }

    @Test("Text transfers as UTF-8 with LF line endings")
    func text() {
        let units = Array("héllo\r\nwörld 🙂".utf16) + [0]
        let bytes = units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        #expect(
            WindowsDragDrop.payload(bytes, contentType: "text/plain;charset=utf-8")
                == Array("héllo\nwörld 🙂".utf8))
    }

    @Test("Files transfer as file URIs, one a line")
    func files() {
        // DROPFILES: offset 20, a point, not in the non-client area, wide.
        var block: [UInt8] = [20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0]
        for path in [#"C:\Users\me\a b.txt"#, #"\\server\share\ü.png"#] {
            block += (Array(path.utf16) + [0]).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        }
        block += [0, 0]
        #expect(
            WindowsDragDrop.files(block) == [#"C:\Users\me\a b.txt"#, #"\\server\share\ü.png"#])
        #expect(
            WindowsDragDrop.payload(block, contentType: "text/uri-list")
                == Array("file:///C:/Users/me/a%20b.txt\r\nfile://server/share/%C3%BC.png\r\n".utf8)
        )
    }

    @Test("A narrow file list reads as UTF-8; a block too short lists nothing")
    func narrowFiles() {
        var block: [UInt8] = [20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        block += Array(#"C:\a.txt"#.utf8) + [0] + Array(#"D:\b"#.utf8) + [0, 0]
        #expect(WindowsDragDrop.files(block) == [#"C:\a.txt"#, #"D:\b"#])
        #expect(WindowsDragDrop.files([20, 0, 0]).isEmpty)
        // An offset past the block lists nothing.
        #expect(WindowsDragDrop.files([200] + [UInt8](repeating: 0, count: 19)).isEmpty)
    }

    @Test("Other content transfers as the bytes the format held")
    func rawBytes() {
        #expect(WindowsDragDrop.payload([1, 2, 3], contentType: "image/png") == [1, 2, 3])
    }
}
