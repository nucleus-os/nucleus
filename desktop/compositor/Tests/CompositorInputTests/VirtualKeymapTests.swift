import Glibc
import Testing
@testable import CompositorInput

@MainActor
struct VirtualKeymapTests {
    @Test func maximumVirtualKeymap() throws {
        let keyboard = try #require(XkbKeyboard())
        let size = PreparedKeymap.maximumSize
        guard let descriptor = keyboard.duplicateKeymapDescriptor(),
            let file = unsafe tmpfile()
        else {
            Issue.record("cannot prepare keymap file")
            return
        }
        defer { unsafe fclose(file) }
        let fd = unsafe fileno(file)
        let length = Int(keyboard.keymapSize) - 1
        var bytes = [UInt8](repeating: 0, count: length)
        let copied = descriptor.withBorrowedDescriptor { source in
            unsafe pread(source.rawValue, &bytes, length, 0)
        }
        try #require(copied == length)
        let written = unsafe write(fd, &bytes, length)
        try #require(written == length)
        // Pad the source in chunks so the fixture itself does not establish
        // a full-size high-water mark before measuring compilation.
        var padding = [UInt8](repeating: 32, count: 65536)
        var remaining = size - length - 1
        while remaining > 0 {
            let chunk = min(remaining, padding.count)
            let count = unsafe write(fd, &padding, chunk)
            try #require(count == chunk)
            remaining -= count
        }
        try #require(ftruncate(fd, size) == 0)
        var usage = rusage()
        _ = unsafe getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
        let before = usage.ru_maxrss
        let map = try #require(PreparedKeymap.read(descriptor: fd, size: UInt32(size)))
        #expect(keyboard.installKeymap(map))
        _ = unsafe getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
        print(
            "Keymap bytes=\(size) serialized=\(keyboard.keymapSize) peakKiB=\(before)/\(usage.ru_maxrss)"
        )
    }

    @Test func preparedMapInstallsOnceWithFreshState() throws {
        let keyboard = try #require(XkbKeyboard())
        let size = keyboard.keymapSize
        guard let descriptor = keyboard.duplicateKeymapDescriptor() else {
            Issue.record("no sealed keymap")
            return
        }
        let map = try descriptor.withBorrowedDescriptor { fd in
            let raw = fd.rawValue
            #expect(PreparedKeymap.read(descriptor: raw, size: size + 1) == nil)
            #expect(PreparedKeymap.read(descriptor: raw, size: size - 1) == nil)
            #expect(PreparedKeymap.read(descriptor: raw, size: UInt32.max) == nil)
            return try #require(PreparedKeymap.read(descriptor: raw, size: size))
        }
        keyboard.updateKey(evdevKeycode: 42, pressed: true, seatKeyCount: nil)
        #expect(!keyboard.pressedEvdevKeys().isEmpty)
        #expect(keyboard.installKeymap(map))
        #expect(keyboard.pressedEvdevKeys().isEmpty)
        #expect(!keyboard.installKeymap(map))
        #expect(keyboard.keymapSize > 0)
    }
}
